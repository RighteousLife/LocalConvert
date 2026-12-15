#!/usr/bin/env bash
# ==============================================================================
# LocalConvert — Lockfile-Driven Dependency & Bundle Verification Script
# Reads scripts/dependencies.lock.json via macOS built-in python3 (zero external
# CLI dependencies such as jq) and audits workspace & .app bundle integrity.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCKFILE="${SCRIPT_DIR}/dependencies.lock.json"
APP_BUNDLE=""

usage() {
    cat <<'EOF'
Usage: scripts/verify-dependencies.sh [options] [app-bundle-path]

Options:
  --app <path>        Verify a built LocalConvert.app bundle in addition to workspace dependencies.
  --lockfile <path>   Path to dependencies.lock.json (default: scripts/dependencies.lock.json).
  -h, --help          Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "❌ --app requires an existing .app bundle directory" >&2
                exit 1
            fi
            APP_BUNDLE="$2"
            shift 2
            ;;
        --lockfile)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "❌ --lockfile requires a JSON file path" >&2
                exit 1
            fi
            LOCKFILE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "❌ Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            if [[ -z "${APP_BUNDLE}" ]]; then
                APP_BUNDLE="$1"
                shift
            else
                echo "❌ Unexpected argument: $1" >&2
                usage >&2
                exit 1
            fi
            ;;
    esac
done

if [[ ! -f "${LOCKFILE}" ]]; then
    echo "❌ Lockfile not found: ${LOCKFILE}" >&2
    exit 1
fi

exec /usr/bin/python3 - "${REPO_ROOT}" "${LOCKFILE}" "${APP_BUNDLE}" <<'PY'
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

REPO_ROOT = Path(sys.argv[1]).resolve()
LOCKFILE_PATH = Path(sys.argv[2]).resolve()
APP_BUNDLE_ARG = sys.argv[3]

MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}

failures = 0


def fail(msg: str) -> None:
    global failures
    failures += 1
    print(f"   ❌ {msg}")


def ok(msg: str) -> None:
    print(f"✅ {msg}")


def sub_ok(msg: str) -> None:
    print(f"   ↳ {msg}")


def warn(msg: str) -> None:
    print(f"⚠️  {msg}")


def run_cmd(cmd: Sequence[str], env: Optional[Dict[str, str]] = None, timeout: int = 30) -> subprocess.CompletedProcess:
    return subprocess.run(
        list(cmd),
        capture_output=True,
        text=True,
        env=env,
        timeout=timeout,
    )


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_sha256(path: Path, expected: str, label: str) -> None:
    actual = sha256_file(path)
    if actual.lower() == expected.lower():
        sub_ok(f"SHA-256 verified ({actual[:12]}…)")
    else:
        fail(f"{label} SHA-256 mismatch: expected {expected}, got {actual}")


def check_arch(path: Path, expected_arch: str, allow_universal: bool) -> None:
    if path.suffix == ".a":
        res = run_cmd(["lipo", "-info", str(path)])
        out = (res.stdout + res.stderr).strip()
        if expected_arch in out:
            sub_ok(f"Arch: {expected_arch} static archive verified")
        else:
            fail(f"{path} is not an {expected_arch} static archive ({out})")
        return

    res = run_cmd(["lipo", "-archs", str(path)])
    archs = res.stdout.strip().split()
    if archs == [expected_arch]:
        sub_ok(f"Arch: thin {expected_arch} verified")
    elif expected_arch in archs and allow_universal:
        sub_ok(f"Arch: universal ({' '.join(archs)}) with {expected_arch} slice verified")
    else:
        fail(f"{path} architecture policy violation: found {archs or ['unknown']} (expected thin {expected_arch}, allowUniversal={allow_universal})")


def check_no_forbidden_linkage(path: Path, forbidden_prefixes: Sequence[str]) -> None:
    res = run_cmd(["otool", "-L", str(path)])
    bad: List[str] = []
    for line in res.stdout.splitlines()[1:]:
        entry = line.strip()
        if any(prefix.lower() in entry.lower() for prefix in forbidden_prefixes):
            bad.append(entry)
    if bad:
        fail(f"{path} links to forbidden external paths: {bad}")
    else:
        sub_ok("Linkage: Zero Homebrew / /usr/local dynamic dependencies verified")


def read_minos(path: Path) -> Optional[str]:
    res = run_cmd(["otool", "-l", str(path)])
    lines = res.stdout.splitlines()
    for i, line in enumerate(lines):
        if "cmd LC_BUILD_VERSION" in line:
            for sub in lines[i : i + 12]:
                m = re.search(r"\bminos\s+([0-9]+(?:\.[0-9]+)*)", sub)
                if m:
                    return m.group(1)
        elif "cmd LC_VERSION_MIN_MACOSX" in line:
            for sub in lines[i : i + 8]:
                m = re.search(r"\bversion\s+([0-9]+(?:\.[0-9]+)*)", sub)
                if m:
                    return m.group(1)
    return None


def check_minos(path: Path, max_major: int) -> None:
    minos = read_minos(path)
    if not minos:
        warn(f"Could not read deployment target for {path}")
        return
    major_str = minos.split(".")[0]
    if major_str.isdigit() and int(major_str) <= max_major:
        sub_ok(f"MinOS: macOS {minos} (compatible with <= {max_major}.0)")
    else:
        fail(f"{path} targets macOS {minos} (> {max_major}.0 deployment target)")


def check_ffmpeg_contract(ffmpeg_bin: Path, cfg: Dict, context_label: str) -> None:
    ver_res = run_cmd([str(ffmpeg_bin), "-version"])
    if ver_res.returncode != 0:
        fail(f"{context_label}: ffmpeg -version failed (rc={ver_res.returncode})")
        return

    ver_out = ver_res.stdout + ver_res.stderr
    first_line = ver_out.splitlines()[0] if ver_out.splitlines() else ""
    expected_ver = cfg["version"]
    if f"version {expected_ver}" in first_line:
        sub_ok(f"Version: {first_line}")
    else:
        fail(f"{context_label}: expected FFmpeg {expected_ver}, got '{first_line}'")

    # Forbidden & required configure flags
    conf_line = ""
    for line in ver_out.splitlines():
        if line.strip().startswith("configuration:"):
            conf_line = line
            break
    if not conf_line:
        fail(f"{context_label}: could not find FFmpeg configuration line in -version output")
    else:
        found_forbidden = [f for f in cfg.get("forbiddenConfigFlags", []) if f in conf_line]
        if found_forbidden:
            fail(f"{context_label}: forbidden FFmpeg configure flags detected: {found_forbidden}")
        else:
            sub_ok(f"License Gate: zero forbidden flags ({', '.join(cfg.get('forbiddenConfigFlags', []))})")

        missing_req_flags = [f for f in cfg.get("requiredConfigFlags", []) if f not in conf_line]
        if missing_req_flags:
            fail(f"{context_label}: missing required FFmpeg configure flags: {missing_req_flags}")
        else:
            sub_ok(f"Config Gate: all {len(cfg.get('requiredConfigFlags', []))} required configure flags present")

    # Required encoders
    enc_res = run_cmd([str(ffmpeg_bin), "-hide_banner", "-encoders"])
    if enc_res.returncode != 0:
        fail(f"{context_label}: ffmpeg -encoders failed (rc={enc_res.returncode})")
    else:
        avail_enc = set()
        for line in enc_res.stdout.splitlines():
            m = re.match(r"^\s+[VASF\.XBD]{6}\s+([a-zA-Z0-9_\-]+)\s+", line)
            if m:
                avail_enc.add(m.group(1))
        req_enc = cfg.get("requiredEncoders", [])
        missing_enc = [e for e in req_enc if e not in avail_enc]
        if missing_enc:
            fail(f"{context_label}: missing required FFmpeg encoders: {missing_enc}")
        else:
            sub_ok(f"Encoder Gate: all {len(req_enc)}/{len(req_enc)} required encoders verified")

    # Required filters
    flt_res = run_cmd([str(ffmpeg_bin), "-hide_banner", "-filters"])
    if flt_res.returncode != 0:
        fail(f"{context_label}: ffmpeg -filters failed (rc={flt_res.returncode})")
    else:
        avail_flt = set()
        for line in flt_res.stdout.splitlines():
            m = re.match(r"^\s+[A-Za-z\.]{2,6}\s+([a-zA-Z0-9_]+)\s+[AVN|]+->[AVN|]+", line)
            if m:
                avail_flt.add(m.group(1))
        req_flt = cfg.get("requiredFilters", [])
        missing_flt = [f for f in req_flt if f not in avail_flt]
        if missing_flt:
            fail(f"{context_label}: missing required FFmpeg filters: {missing_flt}")
        else:
            sub_ok(f"Filter Gate: all {len(req_flt)}/{len(req_flt)} required filters verified")


def check_libreoffice_integrity(lo_dir: Path, lo_cfg: Dict, verify_sha256: bool, context_label: str) -> None:
    req_comps = lo_cfg.get("requiredComponents", {})
    for comp_name, meta in req_comps.items():
        comp_path = lo_dir / meta["relativePath"]
        kind = meta["kind"]
        if kind in ("directory", "framework"):
            if comp_path.is_dir():
                sub_ok(f"Component {comp_name}: {meta['relativePath']} verified")
            else:
                fail(f"{context_label}: missing LibreOffice {kind} component {meta['relativePath']}")
        else:
            if not comp_path.is_file():
                fail(f"{context_label}: missing LibreOffice {kind} component {meta['relativePath']}")
            else:
                if kind == "executable" and not os.access(comp_path, os.X_OK):
                    fail(f"{context_label}: LibreOffice executable not executable: {meta['relativePath']}")
                else:
                    sub_ok(f"Component {comp_name}: {meta['relativePath']} verified")
                if verify_sha256 and meta.get("sha256"):
                    check_sha256(comp_path, meta["sha256"], f"{context_label} {comp_name}")

    soffice_bin = lo_dir / req_comps["soffice"]["relativePath"]
    if not (soffice_bin.is_file() and os.access(soffice_bin, os.X_OK)):
        return

    tmp_profile = Path(tempfile.mkdtemp(prefix="LocalConvert-lo-verify-"))
    try:
        env = os.environ.copy()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        ver_res = run_cmd(
            [
                str(soffice_bin),
                f"-env:UserInstallation=file://{tmp_profile}",
                "--headless",
                "--version",
            ],
            env=env,
            timeout=30,
        )
        ver_line = (ver_res.stdout + ver_res.stderr).strip().splitlines()[0] if (ver_res.stdout + ver_res.stderr).strip() else ""
        expected_ver = lo_cfg["version"]
        expected_hash = lo_cfg.get("buildHash", "")
        if expected_ver in ver_line and (not expected_hash or expected_hash in ver_line):
            sub_ok(f"Headless Version (isolated profile): {ver_line}")
        else:
            fail(f"{context_label}: LibreOffice version mismatch (expected {expected_ver} {expected_hash}, got '{ver_line}')")
    finally:
        shutil.rmtree(tmp_profile, ignore_errors=True)


def scan_bundle_macho_and_coreml(app_bundle: Path, audit_cfg: Dict, deps_cfg: Dict) -> None:
    expected_arch = audit_cfg["expectedArch"]
    allow_universal = bool(audit_cfg.get("allowUniversalWithArm64Slice", False))
    forbidden_prefixes = audit_cfg.get("forbiddenDynamicLinkPrefixes", ["/opt/homebrew", "/usr/local/Cellar"])
    max_minos_major = int(audit_cfg.get("maxMinosMajor", 15))
    allow_coreml = bool(audit_cfg.get("allowCoreMLWeights", False))

    contents_dir = app_bundle / "Contents"
    macho_candidates: List[Path] = []
    non_macho_count = 0
    object_files_skipped = 0
    coreml_artifacts: List[str] = []

    for root, dirs, files in os.walk(contents_dir):
        for d in dirs:
            if d.endswith((".mlmodelc", ".mlpackage")):
                coreml_artifacts.append(str(Path(root, d).relative_to(app_bundle)))
        for fname in files:
            p = Path(root) / fname
            if fname.endswith((".mlmodel", ".espresso.weights")):
                coreml_artifacts.append(str(p.relative_to(app_bundle)))
            if p.is_symlink():
                continue
            if p.suffix == ".o":
                object_files_skipped += 1
                continue
            try:
                with p.open("rb") as fh:
                    magic = fh.read(4)
            except OSError:
                non_macho_count += 1
                continue
            if magic in MACHO_MAGICS:
                macho_candidates.append(p)
            else:
                non_macho_count += 1

    # Disambiguate Java .class (0xCAFEBABE) vs Mach-O via /usr/bin/file -b in batches
    real_machos: List[Path] = []
    batch_size = 200
    for i in range(0, len(macho_candidates), batch_size):
        batch = macho_candidates[i : i + batch_size]
        res = run_cmd(["/usr/bin/file", "-b", "--"] + [str(x) for x in batch], timeout=60)
        descs = res.stdout.splitlines()
        for p, desc in zip(batch, descs):
            if "Mach-O" in desc:
                real_machos.append(p)
            else:
                non_macho_count += 1

    thin_arm64 = 0
    universal_arm64 = 0
    arch_failures = 0
    linkage_failures = 0

    for p in real_machos:
        lipo_res = run_cmd(["lipo", "-archs", str(p)])
        archs = lipo_res.stdout.strip().split()
        rel = str(p.relative_to(app_bundle))
        if archs == [expected_arch]:
            thin_arm64 += 1
        elif expected_arch in archs:
            universal_arm64 += 1
            if not allow_universal:
                fail(f"Universal Mach-O disallowed by lockfile policy: {rel} ({' '.join(archs)})")
                arch_failures += 1
        else:
            fail(f"Non-{expected_arch} Mach-O in bundle: {rel} ({archs})")
            arch_failures += 1

        otool_res = run_cmd(["otool", "-L", str(p)])
        bad_links = [
            line.strip()
            for line in otool_res.stdout.splitlines()[1:]
            if any(pref.lower() in line.lower() for pref in forbidden_prefixes)
        ]
        if bad_links:
            fail(f"Forbidden dynamic linkage in bundle Mach-O {rel}: {bad_links}")
            linkage_failures += 1

    if arch_failures == 0 and linkage_failures == 0 and len(real_machos) > 0:
        ok(
            f"Audited all {len(real_machos)} bundled Mach-O binaries "
            f"(thin arm64={thin_arm64}, universal={universal_arm64}, non-Mach-O={non_macho_count}, "
            f".o skipped={object_files_skipped}): 100% compliant, zero Homebrew linkage"
        )
    else:
        fail(
            f"Bundled Mach-O audit failed (arch_failures={arch_failures}, "
            f"linkage_failures={linkage_failures}, total_macho={len(real_machos)})"
        )

    # Check minos <= 15.0 on app executable, FFmpeg binaries, and bundled dylibs
    minos_targets = [
        app_bundle / "Contents/MacOS/LocalConvert",
        app_bundle / deps_cfg["ffmpeg"]["binaries"]["ffmpeg"]["bundlePath"],
        app_bundle / deps_cfg["ffmpeg"]["binaries"]["ffprobe"]["bundlePath"],
        app_bundle / deps_cfg["libwebp"]["dylibs"]["libwebp.dylib"]["bundlePath"],
        app_bundle / deps_cfg["libwebp"]["dylibs"]["libsharpyuv.dylib"]["bundlePath"],
    ]
    for mt in minos_targets:
        if mt.is_file():
            check_minos(mt, max_minos_major)
        else:
            fail(f"Missing expected bundle Mach-O for minos check: {mt.relative_to(app_bundle)}")

    # CoreML weights gate
    print(f"COREML_WEIGHTS_COUNT={len(coreml_artifacts)}")
    if len(coreml_artifacts) == 0:
        ok("CoreML Weights Gate: COREML_WEIGHTS_COUNT=0 verified")
    elif not allow_coreml:
        fail(f"Unexpected CoreML weights found in bundle ({len(coreml_artifacts)}): {coreml_artifacts}")


def main() -> int:
    with LOCKFILE_PATH.open("r", encoding="utf-8") as fh:
        lock = json.load(fh)

    deps = lock["dependencies"]
    audit_cfg = lock["audit"]
    notices_cfg = lock["notices"]
    expected_arch = audit_cfg["expectedArch"]
    allow_universal = bool(audit_cfg.get("allowUniversalWithArm64Slice", False))
    forbidden_prefixes = audit_cfg.get("forbiddenDynamicLinkPrefixes", ["/opt/homebrew", "/usr/local/Cellar"])
    max_minos_major = int(audit_cfg.get("maxMinosMajor", 15))

    print("🔍 Verifying LocalConvert dependencies & bundle contract (lockfile-driven)...")
    print(f"📂 Project root: {REPO_ROOT}")
    print(f"🔒 Lockfile:     {LOCKFILE_PATH.relative_to(REPO_ROOT) if LOCKFILE_PATH.is_relative_to(REPO_ROOT) else LOCKFILE_PATH}")
    print("")

    # 1. Build Prerequisites
    print("▶ Checking Build Prerequisites...")
    xcodegen_path = shutil.which("xcodegen")
    if xcodegen_path:
        xg_ver = run_cmd([xcodegen_path, "--version"]).stdout.splitlines()[0]
        ok(f"XcodeGen installed: {xg_ver}")
    else:
        fail("XcodeGen is missing! Install via: brew install xcodegen")

    # 2. Bundled libwebp & libsharpyuv
    print("")
    print(f"▶ Checking libwebp {deps['libwebp']['version']} & libsharpyuv {deps['libwebp']['libsharpyuvVersion']}...")
    for name, meta in deps["libwebp"]["dylibs"].items():
        p = REPO_ROOT / meta["repoPath"]
        if p.is_file():
            ok(f"{name} present at {meta['repoPath']}")
            check_arch(p, expected_arch, allow_universal)
            check_no_forbidden_linkage(p, forbidden_prefixes)
            check_minos(p, deps["libwebp"].get("maxAllowedMinosMajor", max_minos_major))
            check_sha256(p, meta["sha256"], name)
        else:
            fail(f"Missing bundled dylib: {meta['repoPath']}")

    # 2b. Bundled libjxl static archives & headers
    print("")
    print(f"▶ Checking libjxl {deps['libjxl']['version']} static archives & headers...")
    jxl_header = REPO_ROOT / deps["libjxl"]["requiredHeader"]
    jxl_ok = True
    if not jxl_header.is_file():
        fail(f"Missing libjxl header: {deps['libjxl']['requiredHeader']}")
        jxl_ok = False
    for name, meta in deps["libjxl"]["staticArchives"].items():
        p = REPO_ROOT / meta["repoPath"]
        if not p.is_file():
            fail(f"Missing static archive: {meta['repoPath']}")
            jxl_ok = False
        else:
            check_arch(p, expected_arch, allow_universal)
            check_sha256(p, meta["sha256"], name)
    if jxl_ok:
        check_minos(REPO_ROOT / deps["libjxl"]["staticArchives"]["libjxl.a"]["repoPath"], deps["libjxl"].get("maxAllowedMinosMajor", max_minos_major))
        ok(f"libjxl v{deps['libjxl']['version']} static {expected_arch} archives & headers verified")

    # 3. Bundled FFmpeg & ffprobe (Contract & License Gate)
    print("")
    print(f"▶ Checking FFmpeg & ffprobe {deps['ffmpeg']['version']} (Contract & License Gate)...")
    ff_bins = deps["ffmpeg"]["binaries"]
    ffmpeg_path = REPO_ROOT / ff_bins["ffmpeg"]["repoPath"]
    ffprobe_path = REPO_ROOT / ff_bins["ffprobe"]["repoPath"]
    if ffmpeg_path.is_file() and os.access(ffmpeg_path, os.X_OK) and ffprobe_path.is_file() and os.access(ffprobe_path, os.X_OK):
        ok(f"Bundled FFmpeg static binaries present in LocalConvert/Resources/ffmpeg/")
        for bname, meta in ff_bins.items():
            bp = REPO_ROOT / meta["repoPath"]
            check_arch(bp, expected_arch, allow_universal)
            check_no_forbidden_linkage(bp, forbidden_prefixes)
            check_minos(bp, deps["ffmpeg"].get("maxAllowedMinosMajor", max_minos_major))
            check_sha256(bp, meta["sha256"], bname)
        check_ffmpeg_contract(ffmpeg_path, deps["ffmpeg"], "Workspace FFmpeg")
    else:
        fail("Bundled FFmpeg / ffprobe missing or not executable in LocalConvert/Resources/ffmpeg/")

    # 4. Bundled LibreOffice (Integrity Gate)
    print("")
    lo_cfg = deps["libreoffice"]
    print(f"▶ Checking LibreOffice {lo_cfg['version']} runtime (Integrity Gate)...")
    lo_dir = REPO_ROOT / lo_cfg["repoRootPath"]
    soffice_bin = lo_dir / lo_cfg["requiredComponents"]["soffice"]["relativePath"]
    if soffice_bin.is_file() and os.access(soffice_bin, os.X_OK):
        ok(f"Bundled LibreOffice runtime present at {lo_cfg['repoRootPath']}")
        check_arch(soffice_bin, expected_arch, allow_universal)
        check_no_forbidden_linkage(soffice_bin, forbidden_prefixes)
        check_minos(soffice_bin, lo_cfg.get("maxAllowedMinosMajor", max_minos_major))
        check_libreoffice_integrity(lo_dir, lo_cfg, verify_sha256=True, context_label="Workspace LibreOffice")

        py_fw = lo_dir / lo_cfg["requiredComponents"]["pythonFramework"]["relativePath"]
        if run_cmd(["codesign", "--verify", "--deep", "--strict", str(py_fw)]).returncode == 0:
            ok("LibreOfficePython.framework passed codesign --verify --deep --strict")
        else:
            fail("LibreOfficePython.framework failed codesign --verify --deep --strict")

        if run_cmd(["codesign", "--verify", "--deep", "--strict", str(lo_dir)]).returncode == 0:
            ok("Bundled LibreOffice passed codesign --verify --deep --strict")
        else:
            fail("Bundled LibreOffice failed codesign --verify --deep --strict")
    else:
        warn(f"Bundled LibreOffice missing in {lo_cfg['repoRootPath']} (Distributed via GitHub Releases)")

    # 5. Third-Party Notices & License Files
    print("")
    print("▶ Checking Third-Party Notices & License Files...")
    for rel in notices_cfg["repoRequired"]:
        p = REPO_ROOT / rel
        if p.is_file():
            ok(f"Found {rel}")
        else:
            fail(f"Missing notice/license file: {rel}")

    for rel, snippets in notices_cfg.get("requiredNoticeSnippets", {}).items():
        p = REPO_ROOT / rel
        if p.is_file():
            content = p.read_text(encoding="utf-8", errors="ignore")
            for snippet in snippets:
                if snippet in content:
                    ok(f"{rel} contains required notice snippet '{snippet}'")
                else:
                    fail(f"{rel} missing required notice snippet '{snippet}'")

    # 6. Optional built .app verification (--app <path>)
    if APP_BUNDLE_ARG:
        app_bundle = Path(APP_BUNDLE_ARG)
        if not app_bundle.is_absolute():
            app_bundle = (REPO_ROOT / app_bundle).resolve()
        print("")
        if not app_bundle.is_dir():
            fail(f"Specified app bundle path does not exist: {APP_BUNDLE_ARG}")
        else:
            print(f"▶ Auditing App Bundle ({APP_BUNDLE_ARG})...")
            cs_res = run_cmd(["codesign", "--verify", "--deep", "--strict", str(app_bundle)], timeout=60)
            if cs_res.returncode == 0:
                ok("App bundle passed codesign --verify --deep --strict")
            else:
                fail(f"App bundle failed codesign --verify --deep --strict: {(cs_res.stderr or cs_res.stdout).strip()}")

            app_exec = app_bundle / "Contents/MacOS/LocalConvert"
            if app_exec.is_file() and os.access(app_exec, os.X_OK):
                check_arch(app_exec, expected_arch, allow_universal)
                check_no_forbidden_linkage(app_exec, forbidden_prefixes)
            else:
                fail(f"Missing main executable: {app_exec}")

            scan_bundle_macho_and_coreml(app_bundle, audit_cfg, deps)

            # Bundle FFmpeg Contract & License Gate
            bundle_ffmpeg = app_bundle / deps["ffmpeg"]["binaries"]["ffmpeg"]["bundlePath"]
            if bundle_ffmpeg.is_file() and os.access(bundle_ffmpeg, os.X_OK):
                ok(f"Auditing bundled FFmpeg contract ({deps['ffmpeg']['binaries']['ffmpeg']['bundlePath']})")
                check_ffmpeg_contract(bundle_ffmpeg, deps["ffmpeg"], "Bundle FFmpeg")
            else:
                fail(f"Missing bundled FFmpeg executable in app bundle: {bundle_ffmpeg}")

            # Bundle LibreOffice Integrity Gate
            bundle_lo = app_bundle / lo_cfg["bundleRootPath"]
            if bundle_lo.is_dir():
                ok(f"Auditing bundled LibreOffice integrity ({lo_cfg['bundleRootPath']})")
                check_libreoffice_integrity(bundle_lo, lo_cfg, verify_sha256=False, context_label="Bundle LibreOffice")
            else:
                fail(f"Missing bundled LibreOffice directory in app bundle: {bundle_lo}")

            # Bundle Required Notices & Licenses
            for res_rel in notices_cfg["bundleResourcesRequired"]:
                rp = app_bundle / "Contents/Resources" / res_rel
                if rp.is_file():
                    ok(f"Bundled resource: Contents/Resources/{res_rel}")
                else:
                    fail(f"Missing bundled resource: Contents/Resources/{res_rel}")

            # CFBundleShortVersionString match
            exp_ver = run_cmd(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString", str(REPO_ROOT / "LocalConvert/Info.plist")]).stdout.strip()
            app_ver = run_cmd(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString", str(app_bundle / "Contents/Info.plist")]).stdout.strip()
            if exp_ver and app_ver == exp_ver:
                ok(f"App CFBundleShortVersionString is {app_ver}")
            else:
                fail(f"Expected CFBundleShortVersionString {exp_ver}, found '{app_ver}'")

    # 7. App Icon Metadata
    print("")
    print("▶ Checking App Icon Metadata...")
    info_plist = REPO_ROOT / "LocalConvert/Info.plist"
    if info_plist.is_file():
        plist_text = info_plist.read_text(encoding="utf-8", errors="ignore")
        if "CFBundleIconName" in plist_text and "AppIcon" in plist_text:
            ok("CFBundleIconName is configured correctly in Info.plist")
        else:
            fail("CFBundleIconName missing or incorrect in Info.plist!")
    else:
        fail(f"Info.plist not found at {info_plist}")

    app_icon_set = REPO_ROOT / "LocalConvert/Assets.xcassets/AppIcon.appiconset/Contents.json"
    if app_icon_set.is_file():
        ok("AppIcon asset directory and Contents.json found")
    else:
        fail("AppIcon asset directory or Contents.json missing!")

    print("")
    if failures == 0:
        print("🎉 All checked dependencies, contracts, and binary requirements passed audit!")
        return 0
    print(f"❌ Found {failures} issue(s) during verification.")
    return 1


sys.exit(main())
PY
