#!/usr/bin/env bash
# ubsan_check.sh — Verify a HIP test case is free of undefined behavior
# Converts the program to a host-only version and runs with UBSan.
#
# Usage: ubsan_check.sh <test_dir>           (func.hip + driver.hip + init.h)
#        ubsan_check.sh <single_file.hip>    (merged single file)
#
# Exit 0 = UB-free, Exit 1 = UB detected or compilation failure
set -euo pipefail

INPUT="$1"
CXX="${CXX:-clang++}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

python3 "$SCRIPT_DIR/hip_to_host.py" "$INPUT" "$TMPDIR/host.cpp"

if ! $CXX -std=c++17 -O0 \
    -fsanitize=undefined \
    -fno-sanitize-recover=all \
    "$TMPDIR/host.cpp" -o "$TMPDIR/host_ubsan" 2>"$TMPDIR/compile.log"; then
    echo "COMPILE_FAIL: Host version doesn't compile with UBSan"
    cat "$TMPDIR/compile.log"
    exit 1
fi

if ! timeout 30 "$TMPDIR/host_ubsan" 2>"$TMPDIR/ubsan.log"; then
    echo "UBSAN_TRIGGERED: Undefined behavior detected"
    cat "$TMPDIR/ubsan.log"
    exit 1
fi

if [ -s "$TMPDIR/ubsan.log" ]; then
    echo "UBSAN_WARNING: Sanitizer output detected"
    cat "$TMPDIR/ubsan.log"
    exit 1
fi

echo "UB_FREE: No undefined behavior detected"
exit 0
