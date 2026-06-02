#!/bin/bash
# Cross-compiler differential test for yarpgen-hip.
# Compiles each generated test with AMD hipcc and NVIDIA hipcc, compares checksums.
# Skips NVIDIA compilation gracefully if --platform=nvidia is unavailable.
# Excludes barrier-warp and semaphore modes (warp size 32 vs 64 differ between vendors).

set -e

YARPGEN="${1:-./yarpgen}"
SEEDS="1 2 3 42 99"
MODES="basic barrier-block atomic-reduction atomic-section"
AMD_ARCH="${AMD_ARCH:-gfx1100}"
NVIDIA_ARCH="${NVIDIA_ARCH:-sm_80}"
OUTBASE=/tmp/yarpgen_cross_test

# Check if NVIDIA HIP path is available
NVIDIA_AVAILABLE=false
if hipcc --platform=nvidia --version &>/dev/null; then
    NVIDIA_AVAILABLE=true
    echo "NVIDIA HIP path available — running full cross-compiler test"
else
    echo "NVIDIA HIP path not available — running AMD-only compilation check"
fi

PASS=0
FAIL=0

for MODE in $MODES; do
    for SEED in $SEEDS; do
        OUTDIR="${OUTBASE}/${MODE}_${SEED}"
        mkdir -p "$OUTDIR"

        # Generate
        "$YARPGEN" --std=hip "--mode=${MODE}" "--seed=${SEED}" "--out-dir=${OUTDIR}"

        # Compile AMD path at O0 and O3
        hipcc "--offload-arch=${AMD_ARCH}" -O0 \
            "$OUTDIR/func.hip" "$OUTDIR/driver.hip" \
            -o "$OUTDIR/test_amd_O0" 2>"$OUTDIR/amd_compile.log"
        hipcc "--offload-arch=${AMD_ARCH}" -O3 \
            "$OUTDIR/func.hip" "$OUTDIR/driver.hip" \
            -o "$OUTDIR/test_amd_O3" 2>>"$OUTDIR/amd_compile.log"

        HASH_AMD_O0=$("$OUTDIR/test_amd_O0" | head -1)
        HASH_AMD_O3=$("$OUTDIR/test_amd_O3" | head -1)

        if [ "$HASH_AMD_O0" != "$HASH_AMD_O3" ]; then
            echo "MISMATCH_AMD mode=${MODE} seed=${SEED} O0=${HASH_AMD_O0} O3=${HASH_AMD_O3}"
            FAIL=$((FAIL+1))
            continue
        fi

        # Write AMD checksum for cross_check.py
        echo "$HASH_AMD_O3" > "$OUTDIR/checksum.txt"

        if $NVIDIA_AVAILABLE; then
            # Compile NVIDIA path at O3
            if hipcc --platform=nvidia "-arch=${NVIDIA_ARCH}" -O3 \
                "$OUTDIR/func.hip" "$OUTDIR/driver.hip" \
                -o "$OUTDIR/test_nvidia_O3" 2>"$OUTDIR/nvidia_compile.log"; then
                HASH_NV=$("$OUTDIR/test_nvidia_O3" | head -1)
                if [ "$HASH_AMD_O3" != "$HASH_NV" ]; then
                    echo "MISMATCH_CROSS mode=${MODE} seed=${SEED} AMD=${HASH_AMD_O3} NVIDIA=${HASH_NV}"
                    FAIL=$((FAIL+1))
                else
                    echo "OK_CROSS mode=${MODE} seed=${SEED} hash=${HASH_AMD_O3}"
                    PASS=$((PASS+1))
                fi
            else
                echo "COMPILE_FAIL_NVIDIA mode=${MODE} seed=${SEED}"
                FAIL=$((FAIL+1))
            fi
        else
            echo "OK_AMD mode=${MODE} seed=${SEED} hash=${HASH_AMD_O3}"
            PASS=$((PASS+1))
        fi
    done
done

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed (NVIDIA available: ${NVIDIA_AVAILABLE})"
if [ "$FAIL" -gt 0 ]; then
    echo "Cross-compiler test FAILED"
    exit 1
fi
echo "All cross-compiler tests passed."
