#!/usr/bin/env bash
# Builds shared/opad-core for iOS (device + Apple Silicon simulator), generates Swift bindings +
# Frameworks/OPadCore.xcframework, and optionally builds Android (aarch64-linux-android .so + Kotlin bindings).
#
#   scripts/build-core.sh [--ios-only | --android]
#
# By default, builds iOS + XCFramework and also builds Android when cargo-ndk and an Android NDK are present.
# Pass --android to require the Android build (fail if NDK/cargo-ndk is missing), or --ios-only to skip Android.
set -euo pipefail

export PATH="/opt/homebrew/bin:$HOME/.cargo/bin:$PATH"

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/.." && pwd)"
crate="$repo/shared/opad-core"
generated_swift_dir="$repo/Core/Generated"
generated_kotlin_dir="$crate/generated/kotlin"
generated_android_jni="$crate/generated/android/jniLibs"
xcframework_out="$repo/Frameworks/OPadCore.xcframework"

mode="auto"
while [ $# -gt 0 ]; do
  case "$1" in
    --ios-only) mode="ios-only"; shift ;;
    --android) mode="require-android"; shift ;;
    -h|--help)
      echo "usage: $0 [--ios-only | --android]"
      exit 0
      ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v cargo >/dev/null || { echo "cargo is required" >&2; exit 1; }
command -v xcodebuild >/dev/null || { echo "xcodebuild is required" >&2; exit 1; }

# Strip local home/repo paths from compiled binaries so public artifacts contain zero machine-specific paths.
remap_flags="--remap-path-prefix=$HOME=/build --remap-path-prefix=$repo=/workspace"
export RUSTFLAGS="${RUSTFLAGS:-} $remap_flags"

echo "[opad-core] building host library for UniFFI metadata..."
( cd "$crate" && cargo build --release --lib )

host_lib=""
if [ -f "$crate/target/release/libopad_core.dylib" ]; then
  host_lib="$crate/target/release/libopad_core.dylib"
elif [ -f "$crate/target/release/libopad_core.so" ]; then
  host_lib="$crate/target/release/libopad_core.so"
else
  echo "host library not found under $crate/target/release" >&2
  exit 1
fi

echo "[opad-core] building iOS device (aarch64-apple-ios) staticlib..."
( cd "$crate" && cargo build --release --lib --target aarch64-apple-ios )

echo "[opad-core] building iOS simulator (aarch64-apple-ios-sim) staticlib..."
( cd "$crate" && cargo build --release --lib --target aarch64-apple-ios-sim )

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

echo "[opad-core] generating Swift bindings..."
( cd "$crate" && cargo run --release --features cli --bin uniffi-bindgen -- \
    generate --library "$host_lib" --language swift --out-dir "$stage/swift" )

mkdir -p "$generated_swift_dir"
cp "$stage/swift/opad_core.swift" "$generated_swift_dir/opad_core.swift"

headers_dir="$stage/headers"
mkdir -p "$headers_dir"
cp "$stage/swift/opad_coreFFI.h" "$headers_dir/opad_coreFFI.h"
cp "$stage/swift/opad_coreFFI.modulemap" "$headers_dir/module.modulemap"

echo "[opad-core] assembling Frameworks/OPadCore.xcframework..."
mkdir -p "$(dirname "$xcframework_out")"
rm -rf "$xcframework_out"
cp "$crate/target/aarch64-apple-ios/release/libopad_core.a" "$stage/libopad_core_ios.a"
cp "$crate/target/aarch64-apple-ios-sim/release/libopad_core.a" "$stage/libopad_core_sim.a"
strip -S "$stage/libopad_core_ios.a" "$stage/libopad_core_sim.a" 2>/dev/null || true
xcodebuild -create-xcframework \
  -library "$stage/libopad_core_ios.a" \
  -headers "$headers_dir" \
  -library "$stage/libopad_core_sim.a" \
  -headers "$headers_dir" \
  -output "$xcframework_out" >/dev/null

echo "[opad-core] iOS OK: $generated_swift_dir/opad_core.swift + $xcframework_out"

if [ "$mode" != "ios-only" ]; then
  if [ -z "${ANDROID_NDK_HOME:-}" ] && [ -d "$HOME/Library/Android/sdk/ndk" ]; then
    latest_ndk="$(ls -1d "$HOME/Library/Android/sdk/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$latest_ndk" ]; then
      export ANDROID_NDK_HOME="$latest_ndk"
    fi
  fi

  if command -v cargo-ndk >/dev/null && [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
    echo "[opad-core] building Android (aarch64-linux-android) .so with NDK $ANDROID_NDK_HOME..."
    mkdir -p "$generated_android_jni" "$generated_kotlin_dir"
    ( cd "$crate" && cargo ndk -t arm64-v8a -o "$generated_android_jni" build --release --lib )
    echo "[opad-core] generating Kotlin bindings..."
    rm -rf "$generated_kotlin_dir"
    mkdir -p "$generated_kotlin_dir"
    ( cd "$crate" && cargo run --release --features cli --bin uniffi-bindgen -- \
        generate --library "$host_lib" --language kotlin --out-dir "$generated_kotlin_dir" )
    echo "[opad-core] Android OK: $generated_android_jni/arm64-v8a/libopad_core.so + $generated_kotlin_dir"
    android_main="$repo/android/app/src/main"
    mkdir -p "$android_main/jniLibs/arm64-v8a" "$android_main/java/uniffi/opad_core"
    cp "$generated_android_jni/arm64-v8a/libopad_core.so" "$android_main/jniLibs/arm64-v8a/libopad_core.so"
    cp "$generated_kotlin_dir/uniffi/opad_core/opad_core.kt" "$android_main/java/uniffi/opad_core/opad_core.kt"
    echo "[opad-core] Synced Android app bindings -> $android_main"
  elif [ "$mode" = "require-android" ]; then
    echo "[opad-core] ERROR: --android requested but cargo-ndk or ANDROID_NDK_HOME is missing" >&2
    exit 1
  else
    echo "[opad-core] skipping Android (cargo-ndk or ANDROID_NDK_HOME not found)"
  fi
fi
