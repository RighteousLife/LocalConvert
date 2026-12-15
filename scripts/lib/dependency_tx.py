#!/usr/bin/env python3
"""
LocalConvert — Transaction Journal & Same-Filesystem Atomic Rollback Engine.

Provides multi-artifact transactional updates (files and directories) with:
  - Per-run JSON transaction journal (tx-<run-id>.json)
  - Same-filesystem device ID verification (st_dev check) before atomic swap
  - Hidden sibling staging workspace (<repo>/.localconvert-tx-staging/<run-id>/)
  - Byte-for-byte SHA-256 verification on backup, staging, swap, and rollback
  - Full reverse-order rollback on any failure at any step

Standard library only (macOS built-in python3, zero external dependencies).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import stat
import sys
import tempfile
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional


STAGING_DIR_NAME = ".localconvert-tx-staging"
SCHEMA_VERSION = 1


class TransactionError(RuntimeError):
    """Raised when any transactional invariant, filesystem check, or digest check fails."""


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _nearest_existing_dir(path: Path) -> Path:
    cur = path.resolve(strict=False)
    while not cur.exists():
        parent = cur.parent
        if parent == cur:
            break
        cur = parent
    return cur if cur.is_dir() else cur.parent


def assert_same_filesystem(path_a: Path, path_b: Path) -> int:
    """Verify two paths live on the exact same filesystem (matching st_dev)."""
    dir_a = _nearest_existing_dir(path_a)
    dir_b = _nearest_existing_dir(path_b)
    dev_a = os.stat(dir_a).st_dev
    dev_b = os.stat(dir_b).st_dev
    if dev_a != dev_b:
        raise TransactionError(
            f"Cross-filesystem atomic swap refused: {path_a} (st_dev={dev_a}) "
            f"!= {path_b} (st_dev={dev_b}). Stage on the target filesystem first."
        )
    return dev_a


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def compute_digest(path: Path) -> str:
    """
    Compute deterministic SHA-256 digest for a file, symlink, or directory tree.
    - Regular file: raw byte SHA-256 hex.
    - Symlink: SHA-256 of 'symlink:<link_target>'.
    - Directory: deterministic tree digest over sorted relative paths, types,
      executable bits, symlink targets, and file byte SHA-256 digests.
    """
    if path.is_symlink():
        return hashlib.sha256(f"symlink:{os.readlink(path)}".encode("utf-8")).hexdigest()
    if path.is_file():
        return sha256_file(path)
    if path.is_dir():
        tree_hash = hashlib.sha256()
        tree_hash.update(b"dir-tree-v1\n")
        for root, dirs, files in os.walk(path, followlinks=False):
            dirs.sort()
            files.sort()
            rel_root = Path(root).relative_to(path).as_posix()
            if rel_root != ".":
                tree_hash.update(f"D:{rel_root}\n".encode("utf-8"))
            for dname in list(dirs):
                dp = Path(root) / dname
                if dp.is_symlink():
                    rel = dp.relative_to(path).as_posix()
                    tree_hash.update(
                        f"L:{rel}->{os.readlink(dp)}\n".encode("utf-8")
                    )
                    dirs.remove(dname)
            for fname in files:
                fp = Path(root) / fname
                rel = fp.relative_to(path).as_posix()
                if fp.is_symlink():
                    tree_hash.update(
                        f"L:{rel}->{os.readlink(fp)}\n".encode("utf-8")
                    )
                else:
                    mode_exec = 1 if (os.lstat(fp).st_mode & stat.S_IXUSR) else 0
                    fhash = sha256_file(fp)
                    tree_hash.update(
                        f"F:{rel}:x={mode_exec}:{fhash}\n".encode("utf-8")
                    )
        return tree_hash.hexdigest()
    raise TransactionError(f"Cannot compute digest for missing or unsupported path: {path}")


def _copy_entry(src: Path, dst: Path) -> None:
    """Copy a file, symlink, or directory tree preserving symlinks and permissions."""
    if dst.exists() or dst.is_symlink():
        if dst.is_dir() and not dst.is_symlink():
            shutil.rmtree(dst)
        else:
            dst.unlink()
    dst.parent.mkdir(parents=True, exist_ok=True)
    if src.is_symlink():
        os.symlink(os.readlink(src), dst)
    elif src.is_dir():
        shutil.copytree(src, dst, symlinks=True)
    elif src.is_file():
        shutil.copy2(src, dst)
    else:
        raise TransactionError(f"Source path does not exist or is unsupported: {src}")


def _remove_entry(path: Path) -> None:
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)


def _atomic_write_json(path: Path, payload: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.parent / f".{path.name}.{os.getpid()}.tmp"
    data = json.dumps(payload, indent=2, sort_keys=False) + "\n"
    with tmp_path.open("w", encoding="utf-8") as fh:
        fh.write(data)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, path)


def _load_journal(journal_path: Path) -> Dict[str, Any]:
    if not journal_path.is_file():
        raise TransactionError(f"Transaction journal not found: {journal_path}")
    with journal_path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict) or data.get("schemaVersion") != SCHEMA_VERSION:
        raise TransactionError(f"Invalid transaction journal schema in {journal_path}")
    return data


def _resolve_repo_target(repo_root: Path, target: str) -> Path:
    repo_resolved = repo_root.resolve()
    raw = Path(target)
    target_path = (repo_resolved / raw) if not raw.is_absolute() else raw
    # Normalize without requiring existence
    target_norm = Path(os.path.normpath(str(target_path)))
    try:
        target_norm.relative_to(repo_resolved)
    except ValueError as exc:
        raise TransactionError(
            f"Target path '{target_norm}' escapes repository root '{repo_resolved}'"
        ) from exc
    return target_norm


def _swap_on_same_fs(staged_path: Path, target_path: Path, displace_path: Path) -> None:
    """
    Atomically swap staged_path into target_path on the same filesystem.
    - Regular file / symlink: single atomic os.replace() (POSIX rename).
    - Directory: same-FS displace existing directory then rename staged into place,
      immediately restoring displaced directory if the second rename fails.
    """
    target_path.parent.mkdir(parents=True, exist_ok=True)
    assert_same_filesystem(staged_path, target_path)

    staged_is_dir = staged_path.is_dir() and not staged_path.is_symlink()
    target_exists = target_path.exists() or target_path.is_symlink()
    target_is_dir = target_path.is_dir() and not target_path.is_symlink()

    if not staged_is_dir and not target_is_dir:
        os.replace(staged_path, target_path)
        return

    displace_path.parent.mkdir(parents=True, exist_ok=True)
    if displace_path.exists() or displace_path.is_symlink():
        _remove_entry(displace_path)

    displaced = False
    try:
        if target_exists:
            assert_same_filesystem(target_path, displace_path)
            os.rename(target_path, displace_path)
            displaced = True
        os.rename(staged_path, target_path)
    except Exception:
        if displaced and displace_path.exists() and not target_path.exists():
            os.rename(displace_path, target_path)
        raise


def begin_transaction(
    repo_root: Path,
    run_id: Optional[str] = None,
    journal_path: Optional[Path] = None,
    note: str = "",
) -> Path:
    repo_resolved = repo_root.resolve()
    if not repo_resolved.is_dir():
        raise TransactionError(f"Repository root does not exist: {repo_resolved}")

    rid = run_id or f"{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{uuid.uuid4().hex[:8]}"
    staging_base = repo_resolved / STAGING_DIR_NAME
    staging_run_dir = staging_base / rid
    for sub in ("backups", "staged", "displaced", "restore"):
        (staging_run_dir / sub).mkdir(parents=True, exist_ok=True)

    dev_id = assert_same_filesystem(staging_run_dir, repo_resolved)

    if journal_path is None:
        jpath = staging_base / "journals" / f"tx-{rid}.json"
    else:
        jpath = journal_path.resolve(strict=False)

    journal: Dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "runId": rid,
        "repoRoot": str(repo_resolved),
        "stagingDir": str(staging_run_dir),
        "filesystemDeviceId": dev_id,
        "note": note,
        "status": "pending",
        "createdAtUTC": utc_now(),
        "updatedAtUTC": utc_now(),
        "completedAtUTC": None,
        "rollbackReason": None,
        "entries": [],
    }
    _atomic_write_json(jpath, journal)
    return jpath


def stage_entry(journal_path: Path, target: str, source: Path) -> Dict[str, Any]:
    journal = _load_journal(journal_path)
    if journal["status"] not in ("pending", "staged"):
        raise TransactionError(
            f"Cannot stage into transaction with status '{journal['status']}'"
        )

    repo_root = Path(journal["repoRoot"])
    staging_dir = Path(journal["stagingDir"])
    target_path = _resolve_repo_target(repo_root, target)
    source_path = source.resolve()
    if not source_path.exists() and not source_path.is_symlink():
        raise TransactionError(f"Replacement source does not exist: {source_path}")

    rel_target = target_path.relative_to(repo_root).as_posix()
    for existing in journal["entries"]:
        if existing["relativePath"] == rel_target:
            raise TransactionError(f"Duplicate target in transaction: {rel_target}")

    entry_index = len(journal["entries"]) + 1
    entry_id = f"{entry_index:03d}"
    kind = "dir" if (source_path.is_dir() and not source_path.is_symlink()) else "file"

    existed_before = target_path.exists() or target_path.is_symlink()
    old_kind: Optional[str] = None
    old_sha256: Optional[str] = None
    backup_path = staging_dir / "backups" / entry_id
    staged_path = staging_dir / "staged" / entry_id

    entry: Dict[str, Any] = {
        "index": entry_index,
        "entryId": entry_id,
        "relativePath": rel_target,
        "targetPath": str(target_path),
        "kind": kind,
        "oldKind": old_kind,
        "existedBefore": existed_before,
        "oldSha256": old_sha256,
        "newSha256": None,
        "restoredSha256": None,
        "backupPath": str(backup_path) if existed_before else None,
        "stagedPath": str(staged_path),
        "status": "pending",
        "updatedAtUTC": utc_now(),
    }
    journal["entries"].append(entry)
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)

    # 1. Verify same filesystem before touching backup/staging
    assert_same_filesystem(staging_dir, target_path)

    # 2. Backup existing target and verify backup SHA-256 == old_sha256
    if existed_before:
        entry["oldKind"] = "dir" if (target_path.is_dir() and not target_path.is_symlink()) else "file"
        entry["oldSha256"] = compute_digest(target_path)
        _copy_entry(target_path, backup_path)
        backup_digest = compute_digest(backup_path)
        if backup_digest != entry["oldSha256"]:
            raise TransactionError(
                f"Backup verification mismatch for {rel_target}: "
                f"expected {entry['oldSha256']}, got {backup_digest}"
            )
    entry["status"] = "backed_up"
    entry["updatedAtUTC"] = utc_now()
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)

    # 3. Stage replacement onto the target filesystem and verify digest
    source_digest = compute_digest(source_path)
    _copy_entry(source_path, staged_path)
    assert_same_filesystem(staged_path, target_path)
    staged_digest = compute_digest(staged_path)
    if staged_digest != source_digest:
        raise TransactionError(
            f"Staged replacement verification mismatch for {rel_target}: "
            f"expected {source_digest}, got {staged_digest}"
        )

    entry["newSha256"] = staged_digest
    entry["status"] = "staged_on_target_fs"
    entry["updatedAtUTC"] = utc_now()
    journal["status"] = "staged"
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)
    return entry


def swap_entries(journal_path: Path, fail_at_step: Optional[int] = None) -> None:
    journal = _load_journal(journal_path)
    if journal["status"] not in ("staged", "swapping"):
        raise TransactionError(
            f"Cannot swap entries for transaction with status '{journal['status']}'"
        )

    staging_dir = Path(journal["stagingDir"])
    journal["status"] = "swapping"
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)

    for entry in journal["entries"]:
        if entry["status"] == "swapped":
            continue
        if entry["status"] != "staged_on_target_fs":
            raise TransactionError(
                f"Entry {entry['entryId']} ({entry['relativePath']}) is not staged_on_target_fs "
                f"(status={entry['status']})"
            )

        if fail_at_step is not None and entry["index"] == fail_at_step:
            raise TransactionError(
                f"Injected mid-transaction failure at step {fail_at_step} "
                f"({entry['relativePath']})"
            )

        target_path = Path(entry["targetPath"])
        staged_path = Path(entry["stagedPath"])
        displace_path = staging_dir / "displaced" / entry["entryId"]

        _swap_on_same_fs(staged_path, target_path, displace_path)

        actual_digest = compute_digest(target_path)
        if actual_digest != entry["newSha256"]:
            raise TransactionError(
                f"Post-swap digest mismatch for {entry['relativePath']}: "
                f"expected {entry['newSha256']}, got {actual_digest}"
            )

        entry["status"] = "swapped"
        entry["updatedAtUTC"] = utc_now()
        journal["updatedAtUTC"] = utc_now()
        _atomic_write_json(journal_path, journal)


def _cleanup_staging_dir(staging_dir: Path) -> None:
    if staging_dir.exists():
        shutil.rmtree(staging_dir)


def commit_transaction(journal_path: Path) -> Dict[str, Any]:
    journal = _load_journal(journal_path)
    if journal["status"] == "committed":
        return journal
    if journal["status"] == "rolled_back":
        raise TransactionError("Cannot commit a transaction that has already been rolled back.")

    if any(e["status"] == "staged_on_target_fs" for e in journal["entries"]):
        swap_entries(journal_path)
        journal = _load_journal(journal_path)

    for entry in journal["entries"]:
        if entry["status"] != "swapped":
            raise TransactionError(
                f"Cannot commit: entry {entry['entryId']} ({entry['relativePath']}) "
                f"is in state '{entry['status']}'"
            )
        target_path = Path(entry["targetPath"])
        actual = compute_digest(target_path)
        if actual != entry["newSha256"]:
            raise TransactionError(
                f"Pre-commit digest mismatch for {entry['relativePath']}: "
                f"expected {entry['newSha256']}, got {actual}"
            )
        entry["status"] = "committed"
        entry["updatedAtUTC"] = utc_now()

    _cleanup_staging_dir(Path(journal["stagingDir"]))
    journal["status"] = "committed"
    journal["completedAtUTC"] = utc_now()
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)
    return journal


def rollback_transaction(journal_path: Path, reason: str = "") -> Dict[str, Any]:
    journal = _load_journal(journal_path)
    if journal["status"] == "rolled_back":
        return journal

    staging_dir = Path(journal["stagingDir"])
    restore_root = staging_dir / "restore"
    restore_root.mkdir(parents=True, exist_ok=True)

    # Restore all touched artifacts in reverse order
    for entry in reversed(journal["entries"]):
        target_path = Path(entry["targetPath"])
        existed_before = bool(entry["existedBefore"])
        old_sha = entry["oldSha256"]

        needs_restore = entry["status"] in ("swapped", "committed")
        if not needs_restore:
            # Defensively check on-disk state in case of crash mid-swap
            if existed_before:
                if not (target_path.exists() or target_path.is_symlink()):
                    needs_restore = True
                elif compute_digest(target_path) != old_sha:
                    needs_restore = True
            else:
                if target_path.exists() or target_path.is_symlink():
                    needs_restore = True

        if needs_restore:
            if not existed_before:
                _remove_entry(target_path)
                if target_path.exists() or target_path.is_symlink():
                    raise TransactionError(
                        f"Failed to remove newly created path during rollback: {target_path}"
                    )
                entry["restoredSha256"] = None
            else:
                backup_path_str = entry.get("backupPath")
                if not backup_path_str:
                    raise TransactionError(
                        f"Missing backup path for {entry['relativePath']} during rollback"
                    )
                backup_path = Path(backup_path_str)
                if not (backup_path.exists() or backup_path.is_symlink()):
                    raise TransactionError(
                        f"Backup artifact missing on disk: {backup_path}"
                    )

                # Copy backup to a restore staging slot on the target FS so backup stays intact
                restore_slot = restore_root / entry["entryId"]
                _copy_entry(backup_path, restore_slot)
                displace_slot = staging_dir / "displaced" / f"rb-{entry['entryId']}"
                _swap_on_same_fs(restore_slot, target_path, displace_slot)

                restored_digest = compute_digest(target_path)
                if restored_digest != old_sha:
                    raise TransactionError(
                        f"Rollback byte-for-byte SHA-256 verification failed for {entry['relativePath']}: "
                        f"expected {old_sha}, got {restored_digest}"
                    )
                entry["restoredSha256"] = restored_digest
        else:
            if existed_before:
                current_digest = compute_digest(target_path)
                if current_digest != old_sha:
                    raise TransactionError(
                        f"Untouched artifact digest drift for {entry['relativePath']}: "
                        f"expected {old_sha}, got {current_digest}"
                    )
                entry["restoredSha256"] = current_digest
            else:
                entry["restoredSha256"] = None

        entry["status"] = "rolled_back"
        entry["updatedAtUTC"] = utc_now()
        journal["updatedAtUTC"] = utc_now()
        _atomic_write_json(journal_path, journal)

    _cleanup_staging_dir(staging_dir)
    journal["status"] = "rolled_back"
    journal["rollbackReason"] = reason or "rollback requested"
    journal["completedAtUTC"] = utc_now()
    journal["updatedAtUTC"] = utc_now()
    _atomic_write_json(journal_path, journal)
    return journal


def verify_journal(journal_path: Path) -> Dict[str, Any]:
    journal = _load_journal(journal_path)
    status = journal["status"]
    staging_dir = Path(journal["stagingDir"])

    issues: List[str] = []
    if status in ("committed", "rolled_back") and staging_dir.exists():
        issues.append(f"Staging directory still exists after {status}: {staging_dir}")

    for entry in journal["entries"]:
        target_path = Path(entry["targetPath"])
        rel = entry["relativePath"]
        if status == "committed":
            if entry["status"] != "committed":
                issues.append(f"{rel}: expected entry status 'committed', got '{entry['status']}'")
            elif not (target_path.exists() or target_path.is_symlink()):
                issues.append(f"{rel}: committed target missing on disk")
            else:
                actual = compute_digest(target_path)
                if actual != entry["newSha256"]:
                    issues.append(
                        f"{rel}: committed digest mismatch (expected {entry['newSha256']}, got {actual})"
                    )
        elif status == "rolled_back":
            if entry["status"] != "rolled_back":
                issues.append(f"{rel}: expected entry status 'rolled_back', got '{entry['status']}'")
            elif entry["existedBefore"]:
                if not (target_path.exists() or target_path.is_symlink()):
                    issues.append(f"{rel}: rolled-back target missing on disk")
                else:
                    actual = compute_digest(target_path)
                    if actual != entry["oldSha256"]:
                        issues.append(
                            f"{rel}: rolled-back digest mismatch (expected {entry['oldSha256']}, got {actual})"
                        )
            else:
                if target_path.exists() or target_path.is_symlink():
                    issues.append(f"{rel}: newly created path still exists after rollback")

    if issues:
        raise TransactionError("Journal verification failed:\n  - " + "\n  - ".join(issues))

    return {
        "valid": True,
        "runId": journal["runId"],
        "status": status,
        "entryCount": len(journal["entries"]),
        "stagingCleaned": not staging_dir.exists(),
    }


def run_self_test(workdir: Optional[Path] = None) -> Dict[str, Any]:
    """
    Isolated multi-artifact rollback and commit self-test.
    Simulates a mid-transaction failure at step 3 (after steps 1 & 2 have already
    been swapped onto disk) and proves byte-for-byte SHA-256 restoration of all
    artifacts (executable binary, lockfile JSON, notices Markdown, and directory tree).
    """
    owned_tmp = False
    if workdir is None:
        base_dir = Path(tempfile.mkdtemp(prefix="LocalConvert-tx-selftest-"))
        owned_tmp = True
    else:
        base_dir = workdir.resolve()
        base_dir.mkdir(parents=True, exist_ok=True)

    try:
        # ------------------------------------------------------------------
        # Scenario A: Multi-artifact swap with deliberate failure at step 3
        # ------------------------------------------------------------------
        rb_repo = base_dir / "rollback-repo"
        rb_src = base_dir / "rollback-sources"
        rb_repo.mkdir(parents=True, exist_ok=True)
        rb_src.mkdir(parents=True, exist_ok=True)

        # Create initial baseline artifacts in mock repo
        mock_bin = rb_repo / "LocalConvert/Resources/ffmpeg/ffmpeg"
        mock_bin.parent.mkdir(parents=True, exist_ok=True)
        mock_bin.write_bytes(b"\xcf\xfa\xed\xfeMOCK-FFMPEG-9.0.2-ORIGINAL-BYTES" * 128)
        mock_bin.chmod(0o755)

        mock_lock = rb_repo / "scripts/dependencies.lock.json"
        mock_lock.parent.mkdir(parents=True, exist_ok=True)
        mock_lock.write_text('{"ffmpeg": {"version": "9.0.2"}}\n', encoding="utf-8")

        mock_notices = rb_repo / "THIRD_PARTY_NOTICES.md"
        mock_notices.write_text("# Notices\n- FFmpeg 9.0.2\n", encoding="utf-8")

        mock_dir = rb_repo / "LocalConvert/Resources/LibreOffice/sample-runtime"
        (mock_dir / "Contents/MacOS").mkdir(parents=True, exist_ok=True)
        (mock_dir / "Contents/MacOS/soffice").write_bytes(b"MOCK-LO-26.8.0.3-SOFFICE")
        (mock_dir / "Contents/MacOS/soffice").chmod(0o755)
        os.symlink("soffice", mock_dir / "Contents/MacOS/soffice-link")

        baseline_hashes = {
            "LocalConvert/Resources/ffmpeg/ffmpeg": compute_digest(mock_bin),
            "scripts/dependencies.lock.json": compute_digest(mock_lock),
            "THIRD_PARTY_NOTICES.md": compute_digest(mock_notices),
            "LocalConvert/Resources/LibreOffice/sample-runtime": compute_digest(mock_dir),
        }

        # Create replacement artifacts
        new_bin = rb_src / "ffmpeg"
        new_bin.write_bytes(b"\xcf\xfa\xed\xfeMOCK-FFMPEG-9.0.3-NEW-BYTES" * 128)
        new_bin.chmod(0o755)

        new_lock = rb_src / "dependencies.lock.json"
        new_lock.write_text('{"ffmpeg": {"version": "9.0.3"}}\n', encoding="utf-8")

        new_notices = rb_src / "THIRD_PARTY_NOTICES.md"
        new_notices.write_text("# Notices\n- FFmpeg 9.0.3\n", encoding="utf-8")

        new_dir = rb_src / "sample-runtime"
        (new_dir / "Contents/MacOS").mkdir(parents=True, exist_ok=True)
        (new_dir / "Contents/MacOS/soffice").write_bytes(b"MOCK-LO-26.8.0.4-SOFFICE")
        (new_dir / "Contents/MacOS/soffice").chmod(0o755)
        os.symlink("soffice", new_dir / "Contents/MacOS/soffice-link")

        journal_rb = begin_transaction(rb_repo, run_id="selftest-rollback", note="M48.0 rollback proof")
        stage_entry(journal_rb, "LocalConvert/Resources/ffmpeg/ffmpeg", new_bin)
        stage_entry(journal_rb, "scripts/dependencies.lock.json", new_lock)
        stage_entry(journal_rb, "THIRD_PARTY_NOTICES.md", new_notices)
        stage_entry(journal_rb, "LocalConvert/Resources/LibreOffice/sample-runtime", new_dir)

        injected_error = ""
        try:
            swap_entries(journal_rb, fail_at_step=3)
            raise TransactionError("Expected fail_at_step=3 to raise TransactionError!")
        except TransactionError as exc:
            injected_error = str(exc)

        # Prove steps 1 & 2 WERE actually swapped on disk before rollback
        if compute_digest(mock_bin) == baseline_hashes["LocalConvert/Resources/ffmpeg/ffmpeg"]:
            raise TransactionError("Step 1 mock binary was not mutated prior to rollback!")
        if compute_digest(mock_lock) == baseline_hashes["scripts/dependencies.lock.json"]:
            raise TransactionError("Step 2 mock lockfile was not mutated prior to rollback!")

        # Trigger full reverse-order rollback
        rb_result = rollback_transaction(journal_rb, reason=injected_error)
        rb_verify = verify_journal(journal_rb)

        restored_hashes = {
            "LocalConvert/Resources/ffmpeg/ffmpeg": compute_digest(mock_bin),
            "scripts/dependencies.lock.json": compute_digest(mock_lock),
            "THIRD_PARTY_NOTICES.md": compute_digest(mock_notices),
            "LocalConvert/Resources/LibreOffice/sample-runtime": compute_digest(mock_dir),
        }
        if restored_hashes != baseline_hashes:
            raise TransactionError(
                f"Restored hashes do not match baseline!\n"
                f"baseline={baseline_hashes}\nrestored={restored_hashes}"
            )
        if Path(rb_result["stagingDir"]).exists():
            raise TransactionError("Staging dir was not removed after rollback!")

        # ------------------------------------------------------------------
        # Scenario B: Clean multi-artifact commit + staging cleanup proof
        # ------------------------------------------------------------------
        cm_repo = base_dir / "commit-repo"
        cm_src = base_dir / "commit-sources"
        cm_repo.mkdir(parents=True, exist_ok=True)
        cm_src.mkdir(parents=True, exist_ok=True)

        c_lock = cm_repo / "scripts/dependencies.lock.json"
        c_lock.parent.mkdir(parents=True, exist_ok=True)
        c_lock.write_text('{"version": "1"}\n', encoding="utf-8")
        c_new_lock = cm_src / "dependencies.lock.json"
        c_new_lock.write_text('{"version": "2"}\n', encoding="utf-8")
        c_new_extra = cm_src / "provenance.json"
        c_new_extra.write_text('{"provenance": true}\n', encoding="utf-8")

        journal_cm = begin_transaction(cm_repo, run_id="selftest-commit", note="M48.0 commit proof")
        stage_entry(journal_cm, "scripts/dependencies.lock.json", c_new_lock)
        stage_entry(journal_cm, "scripts/provenance/provenance.json", c_new_extra)
        cm_result = commit_transaction(journal_cm)
        cm_verify = verify_journal(journal_cm)

        if compute_digest(c_lock) != compute_digest(c_new_lock):
            raise TransactionError("Committed lockfile hash mismatch!")
        if compute_digest(cm_repo / "scripts/provenance/provenance.json") != compute_digest(c_new_extra):
            raise TransactionError("Committed new file hash mismatch!")
        if Path(cm_result["stagingDir"]).exists():
            raise TransactionError("Staging dir was not removed after commit!")

        return {
            "selfTestPassed": True,
            "workdir": str(base_dir),
            "rollbackScenario": {
                "injectedError": injected_error,
                "journalPath": str(journal_rb),
                "journalStatus": rb_result["status"],
                "stagingCleaned": rb_verify["stagingCleaned"],
                "byteForByteMatch": restored_hashes == baseline_hashes,
                "restoredArtifacts": restored_hashes,
            },
            "commitScenario": {
                "journalPath": str(journal_cm),
                "journalStatus": cm_result["status"],
                "stagingCleaned": cm_verify["stagingCleaned"],
                "entryCount": cm_verify["entryCount"],
            },
        }
    finally:
        if owned_tmp:
            shutil.rmtree(base_dir, ignore_errors=True)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="LocalConvert transactional dependency update & atomic rollback engine."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_begin = sub.add_parser("begin", help="Begin a new dependency update transaction.")
    p_begin.add_argument("--repo", required=True, type=Path, help="Repository root directory.")
    p_begin.add_argument("--run-id", default=None, help="Optional transaction run identifier.")
    p_begin.add_argument("--journal", default=None, type=Path, help="Optional explicit journal file path.")
    p_begin.add_argument("--note", default="", help="Optional transaction note.")

    p_stage = sub.add_parser("stage", help="Backup target and stage replacement on target filesystem.")
    p_stage.add_argument("--journal", required=True, type=Path, help="Transaction journal JSON path.")
    p_stage.add_argument("--target", required=True, help="Target path (relative to repo root or absolute inside repo).")
    p_stage.add_argument("--source", required=True, type=Path, help="Replacement file or directory path.")

    p_swap = sub.add_parser("swap", help="Atomically swap staged entries into target paths.")
    p_swap.add_argument("--journal", required=True, type=Path, help="Transaction journal JSON path.")
    p_swap.add_argument("--fail-at-step", type=int, default=None, help="Test-only: inject failure at 1-based step N.")

    p_commit = sub.add_parser("commit", help="Swap any remaining staged entries, verify, and finalize commit.")
    p_commit.add_argument("--journal", required=True, type=Path, help="Transaction journal JSON path.")

    p_rb = sub.add_parser("rollback", help="Restore all touched artifacts in reverse order and verify SHA-256.")
    p_rb.add_argument("--journal", required=True, type=Path, help="Transaction journal JSON path.")
    p_rb.add_argument("--reason", default="", help="Reason for rollback.")

    p_ver = sub.add_parser("verify-journal", help="Verify journal state and on-disk SHA-256 digests.")
    p_ver.add_argument("--journal", required=True, type=Path, help="Transaction journal JSON path.")

    p_test = sub.add_parser("self-test", help="Run isolated multi-artifact rollback and commit self-tests.")
    p_test.add_argument("--workdir", default=None, type=Path, help="Isolated sandbox directory for self-test.")

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "begin":
            jpath = begin_transaction(args.repo, run_id=args.run_id, journal_path=args.journal, note=args.note)
            print(json.dumps({"journalPath": str(jpath)}, indent=2))
        elif args.command == "stage":
            entry = stage_entry(args.journal, args.target, args.source)
            print(json.dumps(entry, indent=2))
        elif args.command == "swap":
            swap_entries(args.journal, fail_at_step=args.fail_at_step)
            print(json.dumps({"swapped": True, "journalPath": str(args.journal)}, indent=2))
        elif args.command == "commit":
            res = commit_transaction(args.journal)
            print(json.dumps({"status": res["status"], "runId": res["runId"]}, indent=2))
        elif args.command == "rollback":
            res = rollback_transaction(args.journal, reason=args.reason)
            print(json.dumps({"status": res["status"], "runId": res["runId"], "reason": res["rollbackReason"]}, indent=2))
        elif args.command == "verify-journal":
            res = verify_journal(args.journal)
            print(json.dumps(res, indent=2))
        elif args.command == "self-test":
            res = run_self_test(args.workdir)
            print(json.dumps(res, indent=2))
        return 0
    except TransactionError as exc:
        print(f"❌ TransactionError: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
