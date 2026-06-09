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
TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

# Build a host-only version: strip HIP-specific constructs
make_host_version() {
    local src="$1"
    local out="$2"
    sed \
        -e 's/__global__//g' \
        -e 's/__device__//g' \
        -e 's/__host__//g' \
        -e 's/__shared__//g' \
        -e '/#include.*hip\/hip_runtime.h/d' \
        -e '/#include.*hip_runtime.h/d' \
        -e '/hipMalloc/d' \
        -e '/hipMemcpy/d' \
        -e '/hipFree/d' \
        -e '/hipDeviceSynchronize/d' \
        -e '/HIP_CHECK/d' \
        -e '/hipError_t/d' \
        -e '/hipSuccess/d' \
        -e '/<<<.*>>>/s/<<<[^>]*>>>//' \
        -e 's/test_kernel<<<[^;]*/test_kernel(/' \
        -e '/d_scalars/d' \
        -e '/h_scalars\./d' \
        -e '/ScalarData\*/d' \
        -e '/ScalarData \*/d' \
        -e 's/d_scalars->//' \
        -e '/num_threads/d' \
        -e '/#define HIP_CHECK/,/while(0)/d' \
        "$src" > "$out"
}

if [ -d "$INPUT" ]; then
    # Directory with func.hip + driver.hip + init.h
    # Merge first
    {
        grep -v '#include "init.h"' "$INPUT/func.hip"
        echo ""
        grep -v '#include "func.hip"' "$INPUT/driver.hip" | grep -v '#include "init.h"'
    } > "$TMPDIR/merged.hip"
    make_host_version "$TMPDIR/merged.hip" "$TMPDIR/host.cpp"
elif [ -f "$INPUT" ]; then
    # Single merged file
    make_host_version "$INPUT" "$TMPDIR/host.cpp"
else
    echo "Error: $INPUT is not a file or directory"
    exit 1
fi

# Compile with UBSan + ASan
if ! $CXX -std=c++17 -O0 \
    -fsanitize=undefined,address \
    -fno-sanitize-recover=all \
    "$TMPDIR/host.cpp" -o "$TMPDIR/host_ubsan" 2>"$TMPDIR/compile.log"; then
    echo "COMPILE_FAIL: Host version doesn't compile with UBSan"
    cat "$TMPDIR/compile.log"
    exit 1
fi

# Run and check for UBSan reports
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
