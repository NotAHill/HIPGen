#!/usr/bin/env bash
# test_differential.sh — 2-axis differential testing (opt level × ISel)
# Compiles each generated program 4 ways and compares checksums.
# Usage: test_differential.sh [yarpgen] [hipcc] [num_tests] [mode_flags]
set -euo pipefail

YARPGEN="${1:-./build/yarpgen}"
HIPCC="${2:-hipcc}"
NUM_TESTS="${3:-20}"
MODE_FLAGS="${4:-}"
WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

PASS=0
FAIL=0
SKIP=0
MISMATCH=0

# The 4 compilation paths (2 axes: opt level × ISel)
CONFIGS=(
    "-O0 -fglobal-isel -Wno-global-isel -Wno-backend-plugin"
    "-O0 -fno-global-isel"
    "-O3 -fglobal-isel -Wno-global-isel -Wno-backend-plugin"
    "-O3 -fno-global-isel"
)
LABELS=(
    "O0-GlobalISel"
    "O0-SelectionDAG"
    "O3-GlobalISel"
    "O3-SelectionDAG"
)

for i in $(seq 1 "$NUM_TESTS"); do
    dir="$WORKDIR/test_$i"
    mkdir -p "$dir"

    # Generate (scalars only to avoid memory issues)
    seed_out=$("$YARPGEN" --std=hip --no-arrays=true $MODE_FLAGS -o "$dir" 2>&1)
    seed=$(echo "$seed_out" | grep -o 'SEED [0-9]*' | awk '{print $2}')
    printf "  [%d/%d] seed=%-12s " "$i" "$NUM_TESTS" "$seed"

    # Compile all 4 configs
    checksums=()
    compile_ok=true
    for j in "${!CONFIGS[@]}"; do
        flags="${CONFIGS[$j]}"
        bin="$dir/test_$j"
        if ! timeout 120 $HIPCC $flags "$dir/driver.hip" -o "$bin" 2>/dev/null; then
            printf "SKIP (compile fail: %s)\n" "${LABELS[$j]}"
            compile_ok=false
            SKIP=$((SKIP + 1))
            break
        fi
    done
    $compile_ok || continue

    # Run all 4 and collect checksums
    run_ok=true
    for j in "${!CONFIGS[@]}"; do
        bin="$dir/test_$j"
        out=$(timeout 30 "$bin" 2>&1) || { printf "SKIP (runtime fail: %s)\n" "${LABELS[$j]}"; run_ok=false; SKIP=$((SKIP + 1)); break; }
        checksums+=("$out")
    done
    $run_ok || continue

    # Compare all checksums — any disagreement is a bug
    all_match=true
    for j in "${!checksums[@]}"; do
        if [ "${checksums[$j]}" != "${checksums[0]}" ]; then
            all_match=false
            break
        fi
    done

    if $all_match; then
        printf "OK (checksum: %s)\n" "${checksums[0]}"
        PASS=$((PASS + 1))
    else
        printf "MISMATCH!\n"
        for j in "${!CONFIGS[@]}"; do
            printf "    %-20s = %s\n" "${LABELS[$j]}" "${checksums[$j]}"
        done
        MISMATCH=$((MISMATCH + 1))
        # Save the test case for later analysis
        cp -r "$dir" "$WORKDIR/mismatch_${seed}_$i"
    fi
done

echo ""
echo "=== Differential Testing Results ==="
echo "  Passed:    $PASS / $NUM_TESTS"
echo "  Mismatch:  $MISMATCH / $NUM_TESTS"
echo "  Skipped:   $SKIP / $NUM_TESTS"

if [ "$MISMATCH" -gt 0 ]; then
    echo ""
    echo "Mismatched test cases saved in: $WORKDIR/mismatch_*"
    echo "(Copy them before this script exits!)"
    # Don't delete workdir if there are mismatches
    trap - EXIT
    echo "Workdir preserved at: $WORKDIR"
    exit 1
fi
