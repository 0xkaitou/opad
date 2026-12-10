#!/usr/bin/env bash
# Reproducibly build Vendor/libtailscale.xcframework from pinned tailscale/libtailscale
# source for optional embedded userspace Tailscale support (OPAD_TSNET=YES).
#
# Output slices:
#   - ios-arm64           (iOS / iPadOS devices)
#   - ios-arm64-simulator (Apple Silicon iOS Simulator)
#
# Default open-source OPad builds do NOT require Go or this XCFramework.
set -euo pipefail

readonly LIBTAILSCALE_REPO="https://github.com/tailscale/libtailscale"
readonly LIBTAILSCALE_COMMIT="dacde75057ff350e146505829beff446e6823966"
readonly LIBTAILSCALE_TARBALL_URL="${LIBTAILSCALE_REPO}/archive/${LIBTAILSCALE_COMMIT}.tar.gz"
readonly LIBTAILSCALE_TARBALL_SHA256="d1f63819f16818c53c8e6be6e33a976ef977a9a492bc3d6723321beb5c11ad12"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUTPUT_PATH="${REPO_ROOT}/Vendor/libtailscale.xcframework"
MIN_IOS_VERSION="18.0"
DRY_RUN=0
VERIFY_ONLY=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Build Vendor/libtailscale.xcframework reproducibly from pinned upstream source:
  Repository : ${LIBTAILSCALE_REPO}
  Commit     : ${LIBTAILSCALE_COMMIT}
  SHA-256    : ${LIBTAILSCALE_TARBALL_SHA256}

Options:
  --output <path>     Output XCFramework path (default: Vendor/libtailscale.xcframework)
  --min-ios <version> Minimum iOS deployment target (default: ${MIN_IOS_VERSION})
  --verify-only       Download and verify the pinned source tarball SHA-256 without compiling
  --dry-run           Print planned build steps and pinned metadata without writing files
  -h, --help          Show this help text

After building, enable embedded userspace Tailscale in Local.xcconfig:
  OPAD_TSNET = YES
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      [[ $# -ge 2 ]] || { echo "error: --output requires a path" >&2; exit 2; }
      OUTPUT_PATH="$2"
      shift 2
      ;;
    --min-ios)
      [[ $# -ge 2 ]] || { echo "error: --min-ios requires a version" >&2; exit 2; }
      MIN_IOS_VERSION="$2"
      shift 2
      ;;
    --verify-only)
      VERIFY_ONLY=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "error: required tool '$1' not found in PATH" >&2
    exit 1
  fi
}

if [[ "${DRY_RUN}" -eq 1 ]]; then
  cat <<EOF
[dry-run] Pinned tailscale/libtailscale build plan:
  Source URL : ${LIBTAILSCALE_TARBALL_URL}
  Commit     : ${LIBTAILSCALE_COMMIT}
  SHA-256    : ${LIBTAILSCALE_TARBALL_SHA256}
  Min iOS    : ${MIN_IOS_VERSION}
  Slices     : ios-arm64 (iphoneos), ios-arm64-simulator (iphonesimulator)
  Build mode : CGO_ENABLED=1 go build -trimpath -buildmode=c-archive
  Module map : LibTailscale (header "tailscale.h")
  Output     : ${OUTPUT_PATH}
  Next step  : Add 'OPAD_TSNET = YES' to Local.xcconfig
EOF
  exit 0
fi

require_cmd curl
require_cmd shasum
require_cmd tar

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opad-libtailscale.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

TARBALL="${WORK_DIR}/libtailscale-${LIBTAILSCALE_COMMIT}.tar.gz"
echo "==> Downloading pinned tailscale/libtailscale (${LIBTAILSCALE_COMMIT:0:12})..."
curl --fail --silent --show-error --location "${LIBTAILSCALE_TARBALL_URL}" -o "${TARBALL}"

ACTUAL_SHA256="$(shasum -a 256 "${TARBALL}" | awk '{print $1}')"
if [[ "${ACTUAL_SHA256}" != "${LIBTAILSCALE_TARBALL_SHA256}" ]]; then
  echo "error: SHA-256 mismatch for ${LIBTAILSCALE_TARBALL_URL}" >&2
  echo "  expected: ${LIBTAILSCALE_TARBALL_SHA256}" >&2
  echo "  actual  : ${ACTUAL_SHA256}" >&2
  exit 1
fi
echo "==> Verified source tarball SHA-256: ${ACTUAL_SHA256}"

if [[ "${VERIFY_ONLY}" -eq 1 ]]; then
  echo "==> Verification complete (--verify-only)."
  exit 0
fi

require_cmd go
require_cmd xcrun
require_cmd xcodebuild

SRC_DIR="${WORK_DIR}/src"
mkdir -p "${SRC_DIR}"
tar -xzf "${TARBALL}" -C "${SRC_DIR}" --strip-components=1

build_slice() {
  local sdk="$1"
  local target_triple="$2"
  local slice_dir="$3"

  local sdk_path
  sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  local clang_bin
  clang_bin="$(xcrun --sdk "${sdk}" --find clang)"
  local cflags="-isysroot ${sdk_path} -target ${target_triple} -fembed-bitcode-marker"

  mkdir -p "${slice_dir}/Headers"
  echo "==> Building libtailscale static archive for ${sdk} (${target_triple})..."
  (
    cd "${SRC_DIR}"
    CGO_ENABLED=1 \
    GOOS=ios \
    GOARCH=arm64 \
    CC="${clang_bin}" \
    CGO_CFLAGS="${cflags}" \
    CGO_LDFLAGS="${cflags}" \
    go build -trimpath -buildmode=c-archive -o "${slice_dir}/libtailscale.a" .
  )

  # Preserve upstream hand-written C API header alongside a Swift modulemap.
  cp "${SRC_DIR}/tailscale.h" "${slice_dir}/Headers/tailscale.h"
  cat > "${slice_dir}/Headers/module.modulemap" <<'MODULEMAP'
module LibTailscale {
    header "tailscale.h"
    export *
}
MODULEMAP
  rm -f "${slice_dir}/libtailscale.h"
}

DEVICE_DIR="${WORK_DIR}/ios-arm64"
SIM_DIR="${WORK_DIR}/ios-arm64-simulator"

build_slice "iphoneos" "arm64-apple-ios${MIN_IOS_VERSION}" "${DEVICE_DIR}"
build_slice "iphonesimulator" "arm64-apple-ios${MIN_IOS_VERSION}-simulator" "${SIM_DIR}"

mkdir -p "$(dirname "${OUTPUT_PATH}")"
rm -rf "${OUTPUT_PATH}"

echo "==> Packaging ${OUTPUT_PATH}..."
xcodebuild -create-xcframework \
  -library "${DEVICE_DIR}/libtailscale.a" -headers "${DEVICE_DIR}/Headers" \
  -library "${SIM_DIR}/libtailscale.a" -headers "${SIM_DIR}/Headers" \
  -output "${OUTPUT_PATH}"

echo "==> Built ${OUTPUT_PATH} successfully."
shasum -a 256 \
  "${OUTPUT_PATH}/ios-arm64/libtailscale.a" \
  "${OUTPUT_PATH}/ios-arm64-simulator/libtailscale.a"

echo ""
echo "Enable in Local.xcconfig:"
echo "  OPAD_TSNET = YES"
