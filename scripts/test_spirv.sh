#!/bin/bash
# SPIR-V compilation path validation for yarpgen-hip.
# Generates HIP tests and compiles to SPIR-V using clang's spirv64 target.
# Tests compilation only — execution requires ROCm SPIR-V ingestion runtime.
#
# Usage: test_spirv.sh [yarpgen_binary] [clang_binary]
# Default: ./yarpgen and clang++ from PATH

YARPGEN="${1:-./yarpgen}"
CLANG="${2:-clang++}"
SEEDS="1 2 3 42 99"
OUTBASE=/tmp/yarpgen_spirv_test
PASS=0
FAIL=0

# Check clang has SPIR-V target support
if ! "$CLANG" --print-targets 2>/dev/null | grep -q spirv; then
    echo "WARNING: $CLANG may not have spirv64 target support"
    echo "  Try: clang++ --print-targets | grep spirv"
    echo "  Proceeding anyway — compilation errors will be reported per seed"
fi

echo "Testing SPIR-V compilation path (compile-only, no execution)"
echo "Compiler: $CLANG"
echo ""

for SEED in $SEEDS; do
    OUTDIR="${OUTBASE}/spirv_${SEED}"
    mkdir -p "$OUTDIR"

    # Generate HIP test (no --mode flag — tests base single-thread kernel)
    "$YARPGEN" --std=hip "--seed=${SEED}" "--out-dir=${OUTDIR}"

    # Compile to SPIR-V
    if "$CLANG" -x hip -target spirv64 \
        "$OUTDIR/func.hip" \
        -o "$OUTDIR/func.spv" \
        2>"$OUTDIR/spirv_compile.log"; then
        SPV_SIZE=$(wc -c < "$OUTDIR/func.spv")
        echo "OK   seed=${SEED}: compiled to SPIR-V (${SPV_SIZE} bytes)"
        PASS=$((PASS+1))
    else
        echo "FAIL seed=${SEED}: SPIR-V compilation failed"
        # Show first 5 lines of compiler output
        head -5 "$OUTDIR/spirv_compile.log" | sed 's/^/     /'
        FAIL=$((FAIL+1))
    fi
done

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
if [ "$FAIL" -gt 0 ]; then
    echo "SPIR-V compilation test FAILED"
    exit 1
fi
echo "All SPIR-V compilations passed."
