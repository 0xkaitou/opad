#!/usr/bin/env bash
# Builds native host opad-pty-mux and (when zig is available) static riscv64-linux-musl binary.
# SPDX-License-Identifier: MIT
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/opad-pty-mux.c"
OUT_DIR="${OUT_DIR:-$DIR/build}"
mkdir -p "$OUT_DIR"

HOST_CC="${CC:-cc}"
"$HOST_CC" -std=c11 -O2 -Wall -Wextra -Werror "$SRC" -o "$OUT_DIR/opad-pty-mux-host"
echo "Built native host binary: $OUT_DIR/opad-pty-mux-host ($(wc -c < "$OUT_DIR/opad-pty-mux-host" | tr -d ' ') bytes)"

ZIG_BIN="${ZIG_BIN:-$(command -v zig || true)}"
if [ -n "$ZIG_BIN" ]; then
    "$ZIG_BIN" cc -std=c11 -target riscv64-linux-musl -static -Oz -flto -s -ffunction-sections -fdata-sections -Wall -Wextra -Werror \
        -Wl,--gc-sections "$SRC" -o "$OUT_DIR/opad-pty-mux-riscv64"
    echo "Built static riscv64 binary: $OUT_DIR/opad-pty-mux-riscv64 ($(wc -c < "$OUT_DIR/opad-pty-mux-riscv64" | tr -d ' ') bytes)"
fi
