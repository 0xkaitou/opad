#!/usr/bin/env bash
# Builds stock open-source Termux PRoot (arm64-v8a) and fetches its prebuilt Termux runtime
# libraries (libtalloc, libandroid-shmem), placing them in android/app/src/main/jniLibs/arm64-v8a/
# as lib*.so so Android extracts them into nativeLibraryDir for execution on API 31+.
#
#   scripts/fetch-android-proot.sh
#
# Requires: Android NDK (in $ANDROID_NDK_HOME or $ANDROID_HOME/ndk/*), curl, bsdtar, perl, make.
set -euo pipefail

export PATH="/opt/homebrew/bin:$PATH"

REPO="https://packages.termux.dev/apt/termux-main"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/android/app/src/main/jniLibs/arm64-v8a}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PROOT_VERSION="5.1.107.96"
PROOT_SHA256="75f654fe60dea92dabff2bf083ae8bfe4f91baa6a1a374786a6bf391015eebaa"
TALLOC_VERSION="2.5.0"
TALLOC_SHA256="556591f43bb773ad8777e1a29522640866a55f95dab71914418b94a8c58ad5a7"
SHMEM_VERSION="0.7"
SHMEM_SHA256="0da3a24d558b93c92bcf8d611e0826a99ff96e396b148e6cdf33b47c47c57ff6"

sha256_check() {
  local expected="$1" file="$2"
  if command -v shasum >/dev/null 2>&1; then
    echo "$expected  $file" | shasum -a 256 -c --status
  else
    echo "$expected  $file" | sha256sum -c --status
  fi
}

fetch_deb() {
  local pkg="$1" path="$2" sha="$3"
  echo "[proot] fetching $path"
  mkdir -p "$WORK/$pkg"
  curl -fsSL "$REPO/$path" -o "$WORK/$pkg/pkg.deb"
  sha256_check "$sha" "$WORK/$pkg/pkg.deb" || { echo "$path: SHA256 mismatch" >&2; exit 1; }
  (cd "$WORK/$pkg" && bsdtar xf pkg.deb && bsdtar xf data.tar.*)
}

# Locate Android NDK
NDK="${ANDROID_NDK_HOME:-}"
if [ -z "$NDK" ]; then
  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
  if [ -d "$SDK/ndk" ]; then
    NDK="$(ls -1d "$SDK/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)"
  fi
fi
[ -n "$NDK" ] && [ -d "$NDK" ] || { echo "Android NDK not found; set ANDROID_NDK_HOME or ANDROID_HOME" >&2; exit 1; }
TC="$(echo "$NDK"/toolchains/llvm/prebuilt/*/bin)"
echo "[proot] using NDK $NDK"

fetch_deb libtalloc "pool/main/libt/libtalloc/libtalloc_${TALLOC_VERSION}_aarch64.deb" "$TALLOC_SHA256"
fetch_deb libandroid-shmem "pool/main/liba/libandroid-shmem/libandroid-shmem_${SHMEM_VERSION}_aarch64.deb" "$SHMEM_SHA256"

echo "[proot] fetching Termux PRoot v$PROOT_VERSION source"
curl -fsSL "https://github.com/termux/proot/archive/v${PROOT_VERSION}.zip" -o "$WORK/proot.zip"
sha256_check "$PROOT_SHA256" "$WORK/proot.zip" || { echo "proot source SHA256 mismatch" >&2; exit 1; }
(cd "$WORK" && bsdtar xf proot.zip)
SRC="$WORK/proot-$PROOT_VERSION"

TERMUX_PREFIX="data/data/com.termux/files/usr"
DEPS="$WORK/deps"
mkdir -p "$DEPS/lib"
cp -R "$WORK/libtalloc/$TERMUX_PREFIX/include" "$WORK/libandroid-shmem/$TERMUX_PREFIX/include" "$DEPS/"
cp -L "$WORK/libtalloc/$TERMUX_PREFIX/lib/libtalloc.so.$TALLOC_VERSION" "$DEPS/lib/libtalloc.so"
cp "$WORK/libandroid-shmem/$TERMUX_PREFIX/lib/libandroid-shmem.so" "$DEPS/lib/"

build_proot() {
  CFLAGS="-fstack-protector-strong -Oz -Wno-error=implicit-function-declaration" \
    CPPFLAGS="-I$DEPS/include -DARG_MAX=131072 -DVERSION=\\\"$PROOT_VERSION\\\"" \
    LDFLAGS="-L$DEPS/lib -Wl,--as-needed -Wl,-z,relro,-z,now" \
    PROOT_UNBUNDLE_LOADER=/unused \
    make -C "$SRC/src" -j"$(getconf _NPROCESSORS_ONLN)" PROOT_WITH_LIBANDROID_SHMEM=true \
    CC="$TC/aarch64-linux-android29-clang" LD="$TC/aarch64-linux-android29-clang" \
    STRIP="$TC/llvm-strip" OBJCOPY="$TC/llvm-objcopy" OBJDUMP="$TC/llvm-objdump" \
    "$@" >>"$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log" >&2; exit 1; }
}

echo "[proot] building loader + proot (arm64-v8a)..."
build_proot loader/loader
sym() { "$TC/llvm-readelf" -s "$SRC/src/loader/loader" | awk -v name="$1" '$8 == name { print $2 }'; }
OFFSET=$(( 0x$(sym pokedata_workaround) - 0x$(sym _start) ))
[ "$OFFSET" -gt 0 ] || { echo "failed to locate pokedata_workaround in loader" >&2; exit 1; }
printf '#include <unistd.h>\nconst ssize_t offset_to_pokedata_workaround=%d;\n' "$OFFSET" >"$SRC/src/loader/loader-info.c"
build_proot proot

mkdir -p "$OUT"
cp "$SRC/src/proot" "$OUT/libproot.so"
cp "$SRC/src/loader/loader" "$OUT/libproot-loader.so"
"$TC/llvm-strip" "$OUT/libproot.so"
cp -L "$WORK/libtalloc/$TERMUX_PREFIX/lib/libtalloc.so.2" "$OUT/libtalloc.so"
cp "$WORK/libandroid-shmem/$TERMUX_PREFIX/lib/libandroid-shmem.so" "$OUT/libandroid-shmem.so"
perl -pi -e 's/libtalloc\.so\.2\0/libtalloc.so\0\0\0/g' "$OUT/libproot.so" "$OUT/libtalloc.so"
chmod 755 "$OUT/libproot.so" "$OUT/libproot-loader.so" "$OUT/libtalloc.so" "$OUT/libandroid-shmem.so"
echo "[proot] OK:"
file "$OUT/libproot.so" "$OUT/libproot-loader.so" "$OUT/libtalloc.so" "$OUT/libandroid-shmem.so"
