#!/usr/bin/env bash
# test_struct_packing.sh — verify struct-packed memory transfer works across all modes
set -euo pipefail

YARPGEN="${1:-./build/yarpgen}"
HIPCC="${2:-hipcc}"
WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

PASS=0
FAIL=0

run_test() {
    local mode="$1"
    local label="$2"
    local dir="$WORKDIR/$label"
    mkdir -p "$dir"

    echo -n "  $label ... "

    # Generate
    if ! "$YARPGEN" --std=hip $mode -o "$dir" 2>/dev/null; then
        echo "FAIL (generation)"
        FAIL=$((FAIL + 1))
        return
    fi

    # Compile (120s timeout for large programs)
    if ! timeout 120 "$HIPCC" -O0 "$dir/driver.hip" -o "$dir/test" 2>/dev/null; then
        echo "FAIL (compilation)"
        FAIL=$((FAIL + 1))
        return
    fi

    # Run with timeout (30s) to catch hangs
    local out
    out=$(timeout 30 "$dir/test" 2>&1) || { echo "FAIL (runtime/timeout)"; FAIL=$((FAIL + 1)); return; }

    # Check no ERROR in output
    if echo "$out" | grep -q "ERROR"; then
        echo "FAIL (checksum mismatch)"
        FAIL=$((FAIL + 1))
        return
    fi

    echo "OK (checksum: $out)"
    PASS=$((PASS + 1))
}

echo "=== Struct-Packed Memory Transfer Tests ==="

# Single-thread modes (no --mode flag = default single-thread)
for i in $(seq 1 3); do
    run_test "" "single-thread-$i"
done

# Single-thread with EMI
for i in $(seq 1 2); do
    run_test "--mode=emi-dead" "single-emi-dead-$i"
done

# Parallel basic
for i in $(seq 1 3); do
    run_test "--mode=basic" "parallel-basic-$i"
done

# Barrier block
run_test "--mode=barrier-block" "barrier-block"

# Barrier warp
run_test "--mode=barrier-warp" "barrier-warp"

# Semaphore
run_test "--mode=semaphore" "semaphore"

# Atomic reduction
run_test "--mode=atomic-reduction" "atomic-reduction"

# Atomic section
run_test "--mode=atomic-section" "atomic-section"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ] || exit 1
