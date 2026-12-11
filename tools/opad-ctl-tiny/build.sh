#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 OPad Contributors
#
# Reproducible builder for opad-ctl-tiny:
#   ./build.sh native [OUT_PATH]     Compile native host binary with -Os -Wall -Wextra -Werror
#   ./build.sh riscv64 [OUT_PATH]    Cross-compile static riscv64-linux-musl binary (<= 80 KB stripped)
#   ./build.sh both [OUT_DIR]        Build both native and static riscv64 binaries
#
# Environment overrides:
#   CC         Native C compiler (default: cc)
#   ZIG        Path to zig binary (default: auto-detected from $PATH, or $ZIG_BIN)
#   RISCV_CC   Explicit riscv64-linux-musl C compiler (used if zig is absent)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$SCRIPT_DIR/opad-ctl.c"
MODE="${1:-both}"
OUT_ARG="${2:-}"

CFLAGS_COMMON=(-std=c11 -Os -Wall -Wextra -Werror -ffunction-sections -fdata-sections)

build_native() {
  local out="${1:-$SCRIPT_DIR/opad-ctl-native}"
  local cc_bin="${CC:-cc}"
  mkdir -p "$(dirname "$out")"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    "$cc_bin" "${CFLAGS_COMMON[@]}" -Wl,-dead_strip "$SRC" -o "$out"
    strip -x "$out" 2>/dev/null || true
  else
    "$cc_bin" "${CFLAGS_COMMON[@]}" -Wl,--gc-sections -s "$SRC" -o "$out"
  fi
  echo "built native: $out ($(wc -c < "$out" | tr -d ' ') bytes)"
}

build_riscv64() {
  local out="${1:-$SCRIPT_DIR/opad-ctl-riscv64}"
  mkdir -p "$(dirname "$out")"
  local zig_bin="${ZIG:-${ZIG_BIN:-$(command -v zig 2>/dev/null || true)}}"
  if [[ -n "$zig_bin" && -x "$zig_bin" ]]; then
    "$zig_bin" cc -target riscv64-linux-musl -static -std=c11 -Oz -Wall -Wextra -Werror -ffunction-sections -fdata-sections -fno-asynchronous-unwind-tables -Wl,--gc-sections -Wl,--build-id=none -s "$SRC" -o "$out"
  elif [[ -n "${RISCV_CC:-}" && -x "${RISCV_CC}" ]]; then
    "$RISCV_CC" -static "${CFLAGS_COMMON[@]}" -Wl,--gc-sections -s "$SRC" -o "$out"
  elif command -v riscv64-linux-musl-gcc >/dev/null 2>&1; then
    riscv64-linux-musl-gcc -static "${CFLAGS_COMMON[@]}" -Wl,--gc-sections -s "$SRC" -o "$out"
  else
    echo "ERROR: need 'zig' (zig cc -target riscv64-linux-musl) or RISCV_CC / riscv64-linux-musl-gcc" >&2
    exit 1
  fi
  echo "built riscv64: $out ($(wc -c < "$out" | tr -d ' ') bytes)"
}

case "$MODE" in
  native)
    build_native "${OUT_ARG:-$SCRIPT_DIR/opad-ctl-native}"
    ;;
  riscv64)
    build_riscv64 "${OUT_ARG:-$SCRIPT_DIR/opad-ctl-riscv64}"
    ;;
  both)
    out_dir="${OUT_ARG:-$SCRIPT_DIR/build}"
    build_native "$out_dir/opad-ctl-native"
    build_riscv64 "$out_dir/opad-ctl-riscv64"
    ;;
  -h|--help)
    sed -n '2,14p' "$0"
    ;;
  *)
    echo "Usage: $0 {native|riscv64|both} [OUT_PATH_OR_DIR]" >&2
    exit 2
    ;;
esac
