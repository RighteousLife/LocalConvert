#!/usr/bin/env bash
# ==============================================================================
# LocalConvert — Setup Bundled Runtimes
# Deterministic dependency setup and verification for source checkouts.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RESOURCES_DIR="${LOCALCONVERT_RESOURCES_DIR:-${REPO_ROOT}/LocalConvert/Resources}"
LIBREOFFICE_DIR="${RESOURCES_DIR}/LibreOffice"
FFMPEG_DIR="${RESOURCES_DIR}/ffmpeg"

# Pinned default v2.2.0 LibreOffice 26.8.3 Apple Silicon runtime archive (caller env vars may override,
# provided both *_RELEASE_URL and *_SHA256 are valid concrete https:// URL + 64-hex SHA-256):
DEFAULT_LIBREOFFICE_RELEASE_URL="https://github.com/RighteousLife/LocalConvert/releases/download/v2.2.0/LibreOffice-26.8.3-runtime-arm64.tar.gz"
DEFAULT_LIBREOFFICE_SHA256="39cfb4d603ef5f3a060055c6e48eb4203c8384593d97f5ead12981ca71bc3b2a"
LIBREOFFICE_EXPECTED_VERSION="26.8.3"
LIBREOFFICE_EXPECTED_BUILD="082986e0cae7a351ff1aec9515dba3c453aec5c0"

LIBREOFFICE_RELEASE_URL="${LIBREOFFICE_RELEASE_URL:-${DEFAULT_LIBREOFFICE_RELEASE_URL}}"
LIBREOFFICE_SHA256="${LIBREOFFICE_SHA256:-${DEFAULT_LIBREOFFICE_SHA256}}"
FFMPEG_RELEASE_URL="${FFMPEG_RELEASE_URL:-}"
FFMPEG_SHA256="${FFMPEG_SHA256:-}"

CLEANUP_DIRS=()
cleanup() {
    for d in "${CLEANUP_DIRS[@]:-}"; do
        rm -rf "${d}" 2>/dev/null || true
    done
}
trap cleanup EXIT INT TERM

MISSING_RUNTIMES=0

validate_pinned_download() {
    local label="$1"
    local url_var="$2"
    local sha_var="$3"
    local url_val="$4"
    local sha_val="$5"

    if [[ -z "${url_val}" ]]; then
        echo "❌ Missing required ${label} download configuration: ${url_var} is unset." >&2
        if [[ -z "${sha_val}" ]]; then
            echo "   Also unset: ${sha_var} (must be a 64-character SHA-256 hex digest matching the pinned archive)." >&2
        else
            echo "   Note: ${sha_var} is set, but ${url_var} is missing." >&2
        fi
        return 1
    fi

    if [[ ! "${url_val}" =~ ^https:// ]] || [[ "${url_val}" == *"<"* || "${url_val}" == *">"* ]]; then
        echo "❌ Invalid ${url_var}: '${url_val}'. Must be a concrete https:// URL without placeholders." >&2
        return 1
    fi

    if [[ -z "${sha_val}" ]]; then
        echo "❌ Error: ${url_var} is set, but ${sha_var} is unset. Refusing to download unverified archive." >&2
        return 1
    fi

    if [[ ! "${sha_val}" =~ ^[0-9a-fA-F]{64}$ ]]; then
        echo "❌ Invalid ${sha_var}: expected a 64-character hexadecimal SHA-256 digest." >&2
        return 1
    fi

    return 0
}

echo "📦 LocalConvert Runtime Setup"
echo "=============================="

# 1. Target Environment Check
OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"

if [[ "${OS_NAME}" != "Darwin" || "${ARCH_NAME}" != "arm64" ]]; then
    echo "⚠️  Unsupported platform: ${OS_NAME} ${ARCH_NAME}."
    echo "   LocalConvert bundled runtimes currently target macOS Apple Silicon (arm64)."
fi

# 2. LibreOffice Setup
echo ""
echo "▶ Checking LibreOffice runtime..."
if [[ -x "${LIBREOFFICE_DIR}/Contents/MacOS/soffice" ]]; then
    echo "✅ LibreOffice headless runtime is already installed at:"
    echo "   ${LIBREOFFICE_DIR}"
else
    echo "ℹ️  LibreOffice runtime not found in ${LIBREOFFICE_DIR}."
    if ! validate_pinned_download "LibreOffice" "LIBREOFFICE_RELEASE_URL" "LIBREOFFICE_SHA256" "${LIBREOFFICE_RELEASE_URL}" "${LIBREOFFICE_SHA256}"; then
        echo "   Set LIBREOFFICE_RELEASE_URL and LIBREOFFICE_SHA256 (or place LibreOffice.app into ${LIBREOFFICE_DIR})." >&2
        MISSING_RUNTIMES=1
    else
        TEMP_LO_DIR="$(mktemp -d "${TMPDIR:-/tmp}/localconvert-lo.XXXXXX")"
        CLEANUP_DIRS+=("${TEMP_LO_DIR}")

        ARCHIVE_PATH="${TEMP_LO_DIR}/LibreOffice-26.8.3-runtime-arm64.tar.gz"
        echo "⬇️  Downloading LibreOffice from: ${LIBREOFFICE_RELEASE_URL}..."
        curl -fSL --proto "=https" --tlsv1.2 "${LIBREOFFICE_RELEASE_URL}" -o "${ARCHIVE_PATH}"

        echo "🔒 Verifying SHA-256 checksum..."
        CALCULATED_HASH="$(shasum -a 256 "${ARCHIVE_PATH}" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')"
        EXPECTED_HASH="$(printf '%s' "${LIBREOFFICE_SHA256}" | tr '[:upper:]' '[:lower:]')"
        if [[ "${CALCULATED_HASH}" != "${EXPECTED_HASH}" ]]; then
            echo "❌ Checksum verification failed for LibreOffice!" >&2
            echo "   Expected: ${EXPECTED_HASH}" >&2
            echo "   Got:      ${CALCULATED_HASH}" >&2
            exit 1
        fi
        echo "✅ Checksum verified."

        echo "📂 Extracting LibreOffice runtime..."
        mkdir -p "${RESOURCES_DIR}"
        tar -xzf "${ARCHIVE_PATH}" -C "${RESOURCES_DIR}"

        for LO_REQ in \
            "${LIBREOFFICE_DIR}/Contents/MacOS/soffice" \
            "${LIBREOFFICE_DIR}/Contents/Frameworks/libmergedlo.dylib" \
            "${LIBREOFFICE_DIR}/Contents/MacOS/xpdfimport" \
            "${LIBREOFFICE_DIR}/Contents/Resources/xpdfimport/poppler_data"; do
            if [[ ! -e "${LO_REQ}" ]]; then
                echo "❌ Post-extraction error: Required LibreOffice component missing at ${LO_REQ}" >&2
                exit 1
            fi
        done
        if [[ ! -x "${LIBREOFFICE_DIR}/Contents/MacOS/soffice" ]]; then
            echo "❌ Post-extraction error: soffice is not executable at ${LIBREOFFICE_DIR}/Contents/MacOS/soffice" >&2
            exit 1
        fi
        LO_VERIFY_PROFILE="${TEMP_LO_DIR}/lo-profile"
        mkdir -p "${LO_VERIFY_PROFILE}"
        LO_VER_OUT="$(PYTHONDONTWRITEBYTECODE=1 "${LIBREOFFICE_DIR}/Contents/MacOS/soffice" "-env:UserInstallation=file://${LO_VERIFY_PROFILE}" --headless --version 2>&1 | head -n 1 || true)"
        echo "   ↳ Extracted version: ${LO_VER_OUT}"
        if [[ "${LIBREOFFICE_RELEASE_URL}" == "${DEFAULT_LIBREOFFICE_RELEASE_URL}" ]]; then
            if [[ "${LO_VER_OUT}" != *"${LIBREOFFICE_EXPECTED_VERSION}"* || "${LO_VER_OUT}" != *"${LIBREOFFICE_EXPECTED_BUILD}"* ]]; then
                echo "❌ Post-extraction version mismatch: expected ${LIBREOFFICE_EXPECTED_VERSION} (${LIBREOFFICE_EXPECTED_BUILD}), got '${LO_VER_OUT}'" >&2
                exit 1
            fi
        fi
        echo "✅ LibreOffice extraction complete and verified."
    fi
fi

# 3. FFmpeg Setup
echo ""
echo "▶ Checking FFmpeg binaries..."
if [[ -x "${FFMPEG_DIR}/ffmpeg" && -x "${FFMPEG_DIR}/ffprobe" ]]; then
    echo "✅ FFmpeg & ffprobe binaries are present at:"
    echo "   ${FFMPEG_DIR}"
else
    echo "ℹ️  FFmpeg or ffprobe binaries not found in ${FFMPEG_DIR}."
    if ! validate_pinned_download "FFmpeg" "FFMPEG_RELEASE_URL" "FFMPEG_SHA256" "${FFMPEG_RELEASE_URL}" "${FFMPEG_SHA256}"; then
        echo "   Set FFMPEG_RELEASE_URL and FFMPEG_SHA256 (or place ffmpeg & ffprobe binaries into ${FFMPEG_DIR})." >&2
        MISSING_RUNTIMES=1
    else
        TEMP_FF_DIR="$(mktemp -d "${TMPDIR:-/tmp}/localconvert-ffmpeg.XXXXXX")"
        CLEANUP_DIRS+=("${TEMP_FF_DIR}")

        ARCHIVE_PATH="${TEMP_FF_DIR}/ffmpeg-runtime.tar.gz"
        echo "⬇️  Downloading FFmpeg from: ${FFMPEG_RELEASE_URL}..."
        curl -fSL --proto "=https" --tlsv1.2 "${FFMPEG_RELEASE_URL}" -o "${ARCHIVE_PATH}"

        echo "🔒 Verifying SHA-256 checksum..."
        CALCULATED_HASH="$(shasum -a 256 "${ARCHIVE_PATH}" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')"
        EXPECTED_HASH="$(printf '%s' "${FFMPEG_SHA256}" | tr '[:upper:]' '[:lower:]')"
        if [[ "${CALCULATED_HASH}" != "${EXPECTED_HASH}" ]]; then
            echo "❌ Checksum verification failed for FFmpeg!" >&2
            echo "   Expected: ${EXPECTED_HASH}" >&2
            echo "   Got:      ${CALCULATED_HASH}" >&2
            exit 1
        fi
        echo "✅ Checksum verified."

        mkdir -p "${FFMPEG_DIR}"
        tar -xzf "${ARCHIVE_PATH}" -C "${FFMPEG_DIR}"
        if [[ ! -x "${FFMPEG_DIR}/ffmpeg" || ! -x "${FFMPEG_DIR}/ffprobe" ]]; then
            echo "❌ Post-extraction error: Expected ffmpeg and ffprobe executables not found in ${FFMPEG_DIR}" >&2
            exit 1
        fi
        echo "✅ FFmpeg extraction complete."
    fi
fi

if [[ "${MISSING_RUNTIMES}" -ne 0 ]]; then
    echo "" >&2
    echo "❌ Runtime setup incomplete: provide valid pinned *_RELEASE_URL and *_SHA256 environment variables." >&2
    exit 1
fi

echo ""
echo "🎉 Runtime setup check complete. Run './scripts/verify-dependencies.sh' to audit."
