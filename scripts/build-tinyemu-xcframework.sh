#!/usr/bin/env bash
# Builds static MIT/BSD TinyEMUCore.xcframework (riscv64 + virtio + 9p + slirp)
# for iOS (iphoneos arm64) and iOS Simulator (iphonesimulator arm64).
# Zero GPL dependencies; zero SDL/X11/OpenSSL/libcurl host dependencies.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_ROOT="$REPO_ROOT/Vendor/TinyEMU"
UPSTREAM="$SRC_ROOT/upstream"
OUT_XCFW="$REPO_ROOT/Frameworks/TinyEMUCore.xcframework"
BUILD_DIR="$(mktemp -d /tmp/opad-tinyemu-build.XXXXXX)"
trap 'rm -rf "$BUILD_DIR"' EXIT

VERSION="$(cat "$UPSTREAM/VERSION" | tr -d "\r\n")"

COMMON_SRCS=(
  "$UPSTREAM/virtio.c"
  "$UPSTREAM/pci.c"
  "$UPSTREAM/fs.c"
  "$UPSTREAM/fs_disk.c"
  "$UPSTREAM/cutils.c"
  "$UPSTREAM/iomem.c"
  "$UPSTREAM/simplefb.c"
  "$UPSTREAM/json.c"
  "$UPSTREAM/machine.c"
  "$UPSTREAM/riscv_machine.c"
  "$UPSTREAM/softfp.c"
  "$UPSTREAM/slirp/bootp.c"
  "$UPSTREAM/slirp/cksum.c"
  "$UPSTREAM/slirp/if.c"
  "$UPSTREAM/slirp/ip_icmp.c"
  "$UPSTREAM/slirp/ip_input.c"
  "$UPSTREAM/slirp/ip_output.c"
  "$UPSTREAM/slirp/mbuf.c"
  "$UPSTREAM/slirp/misc.c"
  "$UPSTREAM/slirp/sbuf.c"
  "$UPSTREAM/slirp/slirp.c"
  "$UPSTREAM/slirp/socket.c"
  "$UPSTREAM/slirp/tcp_input.c"
  "$UPSTREAM/slirp/tcp_output.c"
  "$UPSTREAM/slirp/tcp_subr.c"
  "$UPSTREAM/slirp/tcp_timer.c"
  "$UPSTREAM/slirp/udp.c"
  "$SRC_ROOT/opad_temu.c"
)

build_slice() {
  local sdk="$1"
  local min_flag="$2"
  local slice_dir="$BUILD_DIR/$sdk"
  mkdir -p "$slice_dir/obj"

  local cc sysroot
  cc="$(xcrun --sdk "$sdk" --find clang)"
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"

  local cflags=(
    -arch arm64
    -isysroot "$sysroot"
    "$min_flag"
    -O3
    -flto
    -fPIC
    -D_FILE_OFFSET_BITS=64
    -D_LARGEFILE_SOURCE
    -DCONFIG_SLIRP
    -DTCP_ACK_HACK
    -DCONFIG_RISCV_MAX_XLEN=64
    "-DCONFIG_VERSION=\"$VERSION\""
    -I"$SRC_ROOT"
    -I"$UPSTREAM"
    -I"$UPSTREAM/slirp"
    -Wno-deprecated-declarations
    -Wno-shorten-64-to-32
    -Wno-unused-function
    -Wno-unused-variable
    -Wno-unused-but-set-variable
    -Wno-sign-compare
  )
  if [ "$sdk" = "iphoneos" ]; then
    cflags+=(-mcpu=apple-m1)
  fi

  local objs=()
  for src in "${COMMON_SRCS[@]}"; do
    local base
    base="$(basename "$src" .c)"
    local prefix="core"
    case "$src" in
      */slirp/*) prefix="slirp" ;;
      */opad_temu.c) prefix="bridge" ;;
    esac
    local obj="$slice_dir/obj/${prefix}_${base}.o"
    "$cc" "${cflags[@]}" -c "$src" -o "$obj"
    objs+=("$obj")
  done

  # Compile riscv_cpu.c for 32-bit and 64-bit XLEN as expected by riscv_machine.c
  "$cc" "${cflags[@]}" -DMAX_XLEN=32 -c "$UPSTREAM/riscv_cpu.c" -o "$slice_dir/obj/riscv_cpu32.o"
  "$cc" "${cflags[@]}" -DMAX_XLEN=64 -c "$UPSTREAM/riscv_cpu.c" -o "$slice_dir/obj/riscv_cpu64.o"
  objs+=("$slice_dir/obj/riscv_cpu32.o" "$slice_dir/obj/riscv_cpu64.o")

  local fw="$slice_dir/TinyEMUCore.framework"
  mkdir -p "$fw/Headers" "$fw/Modules"

  local ld_platform="ios"
  if [ "$sdk" = "iphonesimulator" ]; then
    ld_platform="ios-simulator"
  fi
  local lto_bc="$slice_dir/tinyemu_lto.bc"
  local lto_obj="$slice_dir/tinyemu_lto.o"
  xcrun --sdk "$sdk" ld -r -arch arm64 -platform_version "$ld_platform" 18.0 18.0 -syslibroot "$sysroot" -o "$lto_bc" "${objs[@]}"
  local codegen_flags=(-arch arm64 -isysroot "$sysroot" "$min_flag" -O3 -fPIC)
  if [ "$sdk" = "iphoneos" ]; then
    codegen_flags+=(-mcpu=apple-m1)
  fi
  "$cc" "${codegen_flags[@]}" -x ir -c "$lto_bc" -o "$lto_obj"
  local lib="$fw/TinyEMUCore"
  xcrun --sdk "$sdk" libtool -static -o "$lib" "$lto_obj"
  cp "$SRC_ROOT/include/opad_temu.h" "$fw/Headers/opad_temu.h"
  cat > "$fw/Modules/module.modulemap" <<'EOF'
framework module TinyEMUCore {
    umbrella header "opad_temu.h"
    export *
    module * { export * }
}
EOF

  local platform="iPhoneOS"
  if [ "$sdk" = "iphonesimulator" ]; then
    platform="iPhoneSimulator"
  fi
  cat > "$fw/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>TinyEMUCore</string>
    <key>CFBundleIdentifier</key>
    <string>org.omarchypad.TinyEMUCore</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TinyEMUCore</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>18.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>${platform}</string>
    </array>
</dict>
</plist>
EOF

  echo "Built $sdk static framework: $(ls -lh "$lib" | awk '{print $5}')"
  lipo -info "$lib"
}

build_slice iphoneos -miphoneos-version-min=18.0
build_slice iphonesimulator -mios-simulator-version-min=18.0

rm -rf "$OUT_XCFW"
mkdir -p "$(dirname "$OUT_XCFW")"

xcodebuild -create-xcframework \
  -framework "$BUILD_DIR/iphoneos/TinyEMUCore.framework" \
  -framework "$BUILD_DIR/iphonesimulator/TinyEMUCore.framework" \
  -output "$OUT_XCFW"

echo "=== TinyEMUCore.xcframework ready ==="
du -sh "$OUT_XCFW"
