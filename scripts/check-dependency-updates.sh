#!/usr/bin/env bash
# ==============================================================================
# LocalConvert — Read-Only Upstream Dependency Update Checker
# Reads scripts/dependencies.lock.json and queries official upstream release
# endpoints with short timeouts (<= 10s). NEVER mutates repository files.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCKFILE="${SCRIPT_DIR}/dependencies.lock.json"
TIMEOUT_SEC=10

usage() {
    cat <<'EOF'
Usage: scripts/check-dependency-updates.sh [--lockfile <path>] [--timeout <seconds>]

Read-only check comparing pinned versions in scripts/dependencies.lock.json against
official upstream release endpoints (never modifies repository files).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --lockfile)
            LOCKFILE="${2:-}"
            shift 2
            ;;
        --timeout)
            TIMEOUT_SEC="${2:-10}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "❌ Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ ! -f "${LOCKFILE}" ]]; then
    echo "❌ Lockfile not found: ${LOCKFILE}" >&2
    exit 1
fi

exec /usr/bin/python3 - "${LOCKFILE}" "${TIMEOUT_SEC}" <<'PY'
import json
import re
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import List, Optional, Tuple

LOCKFILE = Path(sys.argv[1])
TIMEOUT = min(max(int(sys.argv[2]), 1), 10)


def ver_tuple(v: str) -> Tuple[int, ...]:
    return tuple(int(p) for p in re.findall(r"\d+", v))


def same_branch(v: str, branch: str) -> bool:
    v_parts = ver_tuple(v)
    b_parts = ver_tuple(branch)
    return len(v_parts) >= len(b_parts) and v_parts[: len(b_parts)] == b_parts


def fetch_text(url: str) -> Tuple[Optional[str], Optional[str]]:
    """Fetch URL with strict <= 10s timeout using curl (uses macOS system trust store)."""
    try:
        res = subprocess.run(
            [
                "/usr/bin/curl",
                "-fsSL",
                "--proto",
                "=https",
                "--tlsv1.2",
                "--connect-timeout",
                str(min(TIMEOUT, 5)),
                "--max-time",
                str(TIMEOUT),
                "-H",
                "User-Agent: LocalConvert-DependencyAudit/1.0",
                url,
            ],
            capture_output=True,
            text=True,
            timeout=TIMEOUT + 2,
        )
        if res.returncode == 0:
            return res.stdout, None
        err = (res.stderr or f"curl exit {res.returncode}").strip().splitlines()[-1]
        return None, err
    except Exception as exc:
        return None, str(exc)


def classify_status(pinned: str, latest: Optional[str], maint: Optional[str], err: Optional[str]) -> str:
    if latest is None:
        return f"offline/unreachable ({err or 'timeout'})"
    pv = ver_tuple(pinned)
    lv = ver_tuple(latest)
    mv = ver_tuple(maint) if maint else None

    if mv is not None and mv > pv:
        if lv > mv:
            return f"patch available ({maint}) + minor/major ({latest})"
        return f"maintenance patch available ({maint})"
    if lv > pv:
        return f"minor/major branch available ({latest})"
    if lv == pv:
        return "up-to-date"
    return f"ahead of stable (pinned {pinned} > stable {latest})"


def check_ffmpeg(cfg: dict) -> Tuple[str, str, str, str, str]:
    pinned = cfg["version"]
    branch = cfg.get("branch", ".".join(pinned.split(".")[:2]))
    url = cfg["upstream"]["releasesIndexUrl"]
    body, err = fetch_text(url)
    if not body:
        return ("ffmpeg", pinned, "n/a", "n/a", classify_status(pinned, None, None, err))

    # Match strictly stable numeric tarballs ffmpeg-X.Y.Z.tar.xz or ffmpeg-X.Y.tar.xz
    raw_versions = set(re.findall(r'ffmpeg-(\d+\.\d+(?:\.\d+)?)\.tar\.xz', body))
    if not raw_versions:
        return ("ffmpeg", pinned, "n/a", "n/a", "parse error (no release tarballs found)")

    sorted_all = sorted(raw_versions, key=ver_tuple)
    latest = sorted_all[-1]
    branch_versions = [v for v in sorted_all if same_branch(v, branch)]
    maint = branch_versions[-1] if branch_versions else f"none ({branch}.x)"
    status = classify_status(pinned, latest, branch_versions[-1] if branch_versions else None, None)
    return ("ffmpeg", pinned, latest, maint, status)


def check_libreoffice(cfg: dict) -> Tuple[str, str, str, str, str]:
    pinned = cfg["version"]
    branch = cfg.get("branch", ".".join(pinned.split(".")[:2]))
    url = cfg["upstream"]["releasesIndexUrl"]
    body, err = fetch_text(url)
    if not body:
        return ("libreoffice", pinned, "n/a", "n/a", classify_status(pinned, None, None, err))

    raw_versions = set(re.findall(r'href="(\d+\.\d+\.\d+(?:\.\d+)?)/"', body))
    if not raw_versions:
        return ("libreoffice", pinned, "n/a", "n/a", "parse error (no stable dirs found)")

    sorted_all = sorted(raw_versions, key=ver_tuple)
    latest = sorted_all[-1]
    branch_versions = [v for v in sorted_all if same_branch(v, branch)]
    maint = branch_versions[-1] if branch_versions else f"not in stable ({branch}.x)"
    status = classify_status(pinned, latest, branch_versions[-1] if branch_versions else None, None)
    return ("libreoffice", pinned, latest, maint, status)


def check_libjxl(cfg: dict) -> Tuple[str, str, str, str, str]:
    pinned = cfg["version"]
    branch = cfg.get("branch", ".".join(pinned.split(".")[:2]))
    url = cfg["upstream"]["releasesApiUrl"]
    body, err = fetch_text(url)
    if not body:
        return ("libjxl", pinned, "n/a", "n/a", classify_status(pinned, None, None, err))

    try:
        releases = json.loads(body)
        stable_versions: List[str] = []
        for rel in releases:
            if not isinstance(rel, dict) or rel.get("prerelease") or rel.get("draft"):
                continue
            tag = str(rel.get("tag_name", "")).lstrip("v")
            if re.fullmatch(r"\d+\.\d+\.\d+", tag):
                stable_versions.append(tag)
        if not stable_versions:
            return ("libjxl", pinned, "n/a", "n/a", "no stable releases found")
        sorted_all = sorted(set(stable_versions), key=ver_tuple)
        latest = sorted_all[-1]
        branch_versions = [v for v in sorted_all if same_branch(v, branch)]
        maint = branch_versions[-1] if branch_versions else f"none ({branch}.x)"
        status = classify_status(pinned, latest, branch_versions[-1] if branch_versions else None, None)
        return ("libjxl", pinned, latest, maint, status)
    except Exception as exc:
        return ("libjxl", pinned, "n/a", "n/a", f"parse error ({exc})")


def check_libwebp(cfg: dict) -> Tuple[str, str, str, str, str]:
    pinned = cfg["version"]
    branch = cfg.get("branch", ".".join(pinned.split(".")[:2]))
    url = cfg["upstream"]["releasesIndexUrl"]
    body, err = fetch_text(url)
    raw_versions: List[str] = []
    if body:
        raw_versions = list(set(re.findall(r'libwebp-(\d+\.\d+\.\d+)\.tar\.gz', body)))
    if not raw_versions:
        # Fallback to official webmproject GitHub tags API
        tags_url = cfg["upstream"].get("tagsApiUrl", "")
        if tags_url:
            tbody, terr = fetch_text(tags_url)
            if tbody:
                try:
                    tags = json.loads(tbody)
                    for t in tags:
                        name = str(t.get("name", "")).lstrip("v")
                        if re.fullmatch(r"\d+\.\d+\.\d+", name):
                            raw_versions.append(name)
                except Exception:
                    pass
            elif not err:
                err = terr

    if not raw_versions:
        return ("libwebp", pinned, "n/a", "n/a", classify_status(pinned, None, None, err))

    sorted_all = sorted(set(raw_versions), key=ver_tuple)
    latest = sorted_all[-1]
    branch_versions = [v for v in sorted_all if same_branch(v, branch)]
    maint = branch_versions[-1] if branch_versions else f"none ({branch}.x)"
    status = classify_status(pinned, latest, branch_versions[-1] if branch_versions else None, None)
    return ("libwebp", pinned, latest, maint, status)


def main() -> int:
    with LOCKFILE.open("r", encoding="utf-8") as fh:
        lock = json.load(fh)
    deps = lock["dependencies"]

    rows = [
        check_ffmpeg(deps["ffmpeg"]),
        check_libreoffice(deps["libreoffice"]),
        check_libjxl(deps["libjxl"]),
        check_libwebp(deps["libwebp"]),
    ]

    headers = ("Dependency", "Pinned", "Latest Stable", "Maintenance Branch", "Status")
    widths = [
        max(len(headers[i]), *(len(r[i]) for r in rows))
        for i in range(len(headers))
    ]

    def fmt(row: Tuple[str, ...]) -> str:
        return " | ".join(row[i].ljust(widths[i]) for i in range(len(headers)))

    print("🔎 LocalConvert Upstream Dependency Update Check (Read-Only)")
    print(f"🔒 Lockfile: {LOCKFILE}")
    print("")
    print(fmt(headers))
    print("-+-".join("-" * w for w in widths))
    for r in rows:
        print(fmt(r))
    print("")
    print("ℹ️  Read-only report complete. No repository files were modified.")
    return 0


sys.exit(main())
PY
