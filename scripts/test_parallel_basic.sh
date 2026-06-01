#!/bin/bash
set -e

YARPGEN="${1:-./yarpgen}"
SEEDS="1 2 3 42 99"
OUTBASE=/tmp/yarpgen_parallel_test

for SEED in $SEEDS; do
    OUTDIR="${OUTBASE}/basic_${SEED}"
    mkdir -p "$OUTDIR"

    "$YARPGEN" --std=hip "--mode=basic" "--seed=${SEED}" "--out-dir=${OUTDIR}"

    hipcc -O0 "$OUTDIR/func.hip" "$OUTDIR/driver.hip" -o "$OUTDIR/test_O0"
    hipcc -O3 "$OUTDIR/func.hip" "$OUTDIR/driver.hip" -o "$OUTDIR/test_O3"

    HASH_O0=$("$OUTDIR/test_O0" | head -1)
    HASH_O3=$("$OUTDIR/test_O3" | head -1)

    if [ "$HASH_O0" != "$HASH_O3" ]; then
        echo "MISMATCH seed=${SEED} O0=${HASH_O0} O3=${HASH_O3}"
        exit 1
    fi
    echo "OK seed=${SEED} hash=${HASH_O0}"
done

echo "All BASIC mode seeds passed."
