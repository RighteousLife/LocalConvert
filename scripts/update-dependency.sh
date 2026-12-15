#!/usr/bin/env bash
# ==============================================================================
# LocalConvert — Staged Transactional Dependency Updater (Orchestrator)
# Wired directly to scripts/lib/dependency_tx.py, scripts/dependencies.lock.json,
# and scripts/verify-dependencies.sh.
#
# Safety Guarantees:
#   - No Unverified Source: requires explicit --sha256 (64-hex) or official
#     --checksum-file; refuses placeholders and non-HTTPS URLs.
#   - No Destructive Fallback: if the requested version fails download, build,
#     staging, swap, or verification, rolls back atomically via dependency_tx.py
#     and exits non-zero. NEVER silently switches to another version.
#   - Clean Dry-Run: --dry-run prints the full transaction plan without touching
#     a single file or creating any directory.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCKFILE="${SCRIPT_DIR}/dependencies.lock.json"
TX_ENGINE="${SCRIPT_DIR}/lib/dependency_tx.py"
VERIFIER="${SCRIPT_DIR}/verify-dependencies.sh"

DEP=""
TARGET_VERSION=""
EXPECTED_SHA256=""
CHECKSUM_FILE=""
APP_BUNDLE=""
DRY_RUN=0
ALLOW_DIRTY=0

usage() {
    cat <<'EOF'
Usage: scripts/update-dependency.sh --dep <name> --version <ver> (--sha256 <64-hex> | --checksum-file <path-or-https-url>) [options]

Required:
  --dep <name>                Dependency to update: ffmpeg | libreoffice | libjxl | libwebp
  --version <ver>             Exact target upstream version (e.g., 9.0.3, 9.1.0, 26.8.0.4)
  --sha256 <64-hex>           Verified 64-char SHA-256 hex digest of the official upstream source/archive
  --checksum-file <path|url>  Official upstream checksum file (local path or https:// URL)

Options:
  --app <path>                Optional LocalConvert.app bundle to audit after swap
  --lockfile <path>           Override lockfile path (default: scripts/dependencies.lock.json)
  --dry-run                   Print complete transaction plan without modifying any files or directories
  --allow-dirty               Allow live update on a dirty git working tree (refused by default)
  -h, --help                  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dep)
            DEP="${2:-}"
            shift 2
            ;;
        --version)
            TARGET_VERSION="${2:-}"
            shift 2
            ;;
        --sha256)
            EXPECTED_SHA256="${2:-}"
            shift 2
            ;;
        --checksum-file)
            CHECKSUM_FILE="${2:-}"
            shift 2
            ;;
        --app)
            APP_BUNDLE="${2:-}"
            shift 2
            ;;
        --lockfile)
            LOCKFILE="${2:-}"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --allow-dirty)
            ALLOW_DIRTY=1
            shift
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

# 1. Validate required arguments (No Unverified Source)
case "${DEP}" in
    ffmpeg|libreoffice|libjxl|libwebp) ;;
    *)
        echo "❌ Missing or unsupported --dep '${DEP}'. Must be one of: ffmpeg, libreoffice, libjxl, libwebp." >&2
        exit 2
        ;;
esac

if [[ -z "${TARGET_VERSION}" || ! "${TARGET_VERSION}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; then
    echo "❌ Invalid or missing --version '${TARGET_VERSION}'. Expected numeric version (e.g., 9.0.3)." >&2
    exit 2
fi

if [[ -z "${EXPECTED_SHA256}" && -z "${CHECKSUM_FILE}" ]]; then
    echo "❌ Refusing unverified update: supply --sha256 <64-hex> or --checksum-file <path-or-https-url>." >&2
    exit 2
fi

if [[ -n "${EXPECTED_SHA256}" ]]; then
    if [[ "${EXPECTED_SHA256}" == *"<"* || "${EXPECTED_SHA256}" == *">"* ]]; then
        if [[ "${DRY_RUN}" -ne 1 ]]; then
            echo "❌ Refusing placeholder --sha256 '${EXPECTED_SHA256}' in live mode." >&2
            exit 2
        fi
    elif [[ ! "${EXPECTED_SHA256}" =~ ^[0-9a-fA-F]{64}$ ]]; then
        if [[ "${DRY_RUN}" -ne 1 ]]; then
            echo "❌ Invalid --sha256 '${EXPECTED_SHA256}': expected a 64-character hexadecimal SHA-256 digest." >&2
            exit 2
        fi
    fi
fi

if [[ -n "${CHECKSUM_FILE}" ]]; then
    if [[ "${CHECKSUM_FILE}" =~ ^http:// ]]; then
        echo "❌ Refusing insecure http:// --checksum-file URL: ${CHECKSUM_FILE}" >&2
        exit 2
    fi
    if [[ ! "${CHECKSUM_FILE}" =~ ^https:// && ! -f "${CHECKSUM_FILE}" ]]; then
        if [[ "${DRY_RUN}" -ne 1 ]]; then
            echo "❌ Local --checksum-file does not exist: ${CHECKSUM_FILE}" >&2
            exit 2
        fi
    fi
fi

if [[ ! -f "${LOCKFILE}" ]]; then
    echo "❌ Lockfile not found: ${LOCKFILE}" >&2
    exit 1
fi

if [[ ! -f "${TX_ENGINE}" ]]; then
    echo "❌ Transaction engine not found: ${TX_ENGINE}" >&2
    exit 1
fi

# 2. Extract authoritative plan metadata from dependencies.lock.json via python3
PLAN_JSON="$(/usr/bin/python3 - "${LOCKFILE}" "${DEP}" "${TARGET_VERSION}" <<'PY'
import json, sys
from pathlib import Path

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
dep = sys.argv[2]
target_ver = sys.argv[3]
cfg = lock["dependencies"][dep]
upstream = cfg["upstream"]

url_tmpl = (
    upstream.get("tarballUrlTemplate")
    or upstream.get("dmgUrlTemplate")
    or ""
)
upstream_url = url_tmpl.replace("{version}", target_ver)
sig_tmpl = upstream.get("signatureUrlTemplate") or upstream.get("sha256UrlTemplate") or ""
verify_url = sig_tmpl.replace("{version}", target_ver)

targets = []
if dep == "ffmpeg":
    for b in cfg["binaries"].values():
        targets.append(b["repoPath"])
    targets.extend(cfg.get("requiredNoticeFiles", []))
    if cfg.get("provenancePath"):
        targets.append(cfg["provenancePath"])
elif dep == "libreoffice":
    targets.append(cfg["repoRootPath"])
elif dep == "libjxl":
    for a in cfg["staticArchives"].values():
        targets.append(a["repoPath"])
    targets.extend(cfg.get("requiredNoticeFiles", []))
elif dep == "libwebp":
    for d in cfg["dylibs"].values():
        targets.append(d["repoPath"])
    targets.extend(cfg.get("requiredNoticeFiles", []))

targets.extend([
    "scripts/dependencies.lock.json",
    "THIRD_PARTY_NOTICES.md",
    "LocalConvert/Resources/THIRD_PARTY_NOTICES.md",
])

# Deduplicate preserving order
dedup_targets = list(dict.fromkeys(targets))

print(json.dumps({
    "dep": dep,
    "pinnedVersion": cfg["version"],
    "pinnedBranch": cfg.get("branch", ""),
    "targetVersion": target_ver,
    "license": cfg["license"],
    "upstreamUrl": upstream_url,
    "upstreamVerifyUrl": verify_url,
    "managedTargets": dedup_targets,
}))
PY
)"

PINNED_VERSION="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["pinnedVersion"])' "${PLAN_JSON}")"
UPSTREAM_URL="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["upstreamUrl"])' "${PLAN_JSON}")"
UPSTREAM_VERIFY_URL="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["upstreamVerifyUrl"])' "${PLAN_JSON}")"
LICENSE_SPDX="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["license"])' "${PLAN_JSON}")"
MANAGED_TARGETS_LIST="$(/usr/bin/python3 -c 'import json,sys; print("\n".join("    - " + t for t in json.loads(sys.argv[1])["managedTargets"]))' "${PLAN_JSON}")"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    SHA_NOTE="${EXPECTED_SHA256:-<from checksum-file>}"
    if [[ -n "${EXPECTED_SHA256}" && ! "${EXPECTED_SHA256}" =~ ^[0-9a-fA-F]{64}$ ]]; then
        SHA_NOTE="${EXPECTED_SHA256} (WARNING: non-64-hex placeholder — would be REJECTED in live mode)"
    fi
    cat <<EOF
[DRY RUN] LocalConvert Transactional Dependency Update Plan
  Dependency:          ${DEP} (${LICENSE_SPDX})
  Version Transition:  ${PINNED_VERSION} -> ${TARGET_VERSION}
  Official Source URL: ${UPSTREAM_URL}
  Official Checksum:   ${UPSTREAM_VERIFY_URL:-<none>}
  Supplied SHA-256:    ${SHA_NOTE}
  Checksum File:       ${CHECKSUM_FILE:-<none>}
  Same-FS Staging Dir: ${REPO_ROOT}/.localconvert-tx-staging/<run-id>/
  Transaction Engine:  ${TX_ENGINE}
  Post-Swap Verifier:  ${VERIFIER}$([[ -n "${APP_BUNDLE}" ]] && echo " --app ${APP_BUNDLE}" || true)
  Fallback Policy:     NO DESTRUCTIVE FALLBACK (any failure triggers full reverse-order rollback & non-zero exit)
  Journaled Targets:
${MANAGED_TARGETS_LIST}

✅ Dry-run complete. Zero files or directories were created or modified.
EOF
    exit 0
fi

# 3. Live Mode Safety Preconditions
if [[ "${ALLOW_DIRTY}" -ne 1 ]]; then
    DIRTY_STATUS="$(git -C "${REPO_ROOT}" status --porcelain 2>/dev/null || true)"
    if [[ -n "${DIRTY_STATUS}" ]]; then
        echo "❌ Refusing live dependency update on a dirty git working tree. Commit/clean first or pass --allow-dirty." >&2
        exit 1
    fi
fi

# 4. Begin Transaction with Guaranteed Rollback Trap (No Destructive Fallback)
RUN_ID="update-${DEP}-${TARGET_VERSION}-$(date -u +%Y%m%dT%H%M%SZ)-$$"
JOURNAL_JSON="$(/usr/bin/python3 "${TX_ENGINE}" begin --repo "${REPO_ROOT}" --run-id "${RUN_ID}" --note "Update ${DEP} ${PINNED_VERSION} -> ${TARGET_VERSION}")"
JOURNAL_PATH="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["journalPath"])' "${JOURNAL_JSON}")"
TX_COMMITTED=0

rollback_on_error() {
    local exit_code=$?
    if [[ "${TX_COMMITTED}" -eq 0 && -n "${JOURNAL_PATH:-}" && -f "${JOURNAL_PATH}" ]]; then
        echo "⚠️  Update failed (exit=${exit_code}); executing full atomic rollback via dependency_tx.py..." >&2
        /usr/bin/python3 "${TX_ENGINE}" rollback --journal "${JOURNAL_PATH}" --reason "update-dependency.sh aborted with exit ${exit_code}" >&2 || true
    fi
    exit "${exit_code}"
}
trap rollback_on_error EXIT INT TERM

# 5. Dispatch to Dependency-Specific Verified Builder (Implemented in M48.1/M48.2)
BUILDER_SCRIPT="${SCRIPT_DIR}/builders/build-${DEP}.sh"
if [[ ! -x "${BUILDER_SCRIPT}" ]]; then
    echo "❌ Verified builder not yet installed for '${DEP}' (${BUILDER_SCRIPT})." >&2
    echo "   Per Milestone 48.0 scope, binary compilation/mutation is deferred to M48.1/M48.2." >&2
    echo "   No destructive fallback will occur; rolling back transaction cleanly." >&2
    exit 1
fi

echo "🚀 Running verified builder ${BUILDER_SCRIPT} for ${DEP} ${TARGET_VERSION}..."
"${BUILDER_SCRIPT}" \
    --repo "${REPO_ROOT}" \
    --journal "${JOURNAL_PATH}" \
    --version "${TARGET_VERSION}" \
    --url "${UPSTREAM_URL}" \
    ${EXPECTED_SHA256:+--sha256 "${EXPECTED_SHA256}"} \
    ${CHECKSUM_FILE:+--checksum-file "${CHECKSUM_FILE}"}

echo "▶ Executing atomic same-filesystem swap..."
/usr/bin/python3 "${TX_ENGINE}" swap --journal "${JOURNAL_PATH}"

echo "▶ Running lockfile-driven verification gate..."
if [[ -n "${APP_BUNDLE}" ]]; then
    bash "${VERIFIER}" --lockfile "${LOCKFILE}" --app "${APP_BUNDLE}"
else
    bash "${VERIFIER}" --lockfile "${LOCKFILE}"
fi

echo "▶ Committing verified transaction..."
/usr/bin/python3 "${TX_ENGINE}" commit --journal "${JOURNAL_PATH}"
/usr/bin/python3 "${TX_ENGINE}" verify-journal --journal "${JOURNAL_PATH}"
TX_COMMITTED=1

echo "🎉 Successfully updated ${DEP} (${PINNED_VERSION} -> ${TARGET_VERSION}) and committed transaction ${RUN_ID}."
