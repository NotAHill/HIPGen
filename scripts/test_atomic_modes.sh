#!/bin/bash
set -e

YARPGEN="${1:-./yarpgen}"
SEEDS="1 2 3 42 99"
MODES="atomic-section atomic-reduction"
OUTBASE=/tmp/yarpgen_atomic_test

for MODE in $MODES; do
    for SEED in $SEEDS; do
        OUTDIR="${OUTBASE}/${MODE}_${SEED}"
        mkdir -p "$OUTDIR"

        "$YARPGEN" --std=hip "--mode=${MODE}" "--seed=${SEED}" \
                   "--out-dir=${OUTDIR}"

        hipcc -O0 "$OUTDIR/func.hip" "$OUTDIR/driver.hip" -o "$OUTDIR/test_O0"
        hipcc -O3 "$OUTDIR/func.hip" "$OUTDIR/driver.hip" -o "$OUTDIR/test_O3"

        HASH_O0=$("$OUTDIR/test_O0" | head -1)
        HASH_O3=$("$OUTDIR/test_O3" | head -1)

        if [ "$HASH_O0" != "$HASH_O3" ]; then
            echo "MISMATCH mode=${MODE} seed=${SEED} O0=${HASH_O0} O3=${HASH_O3}"
            exit 1
        fi
        echo "OK mode=${MODE} seed=${SEED} hash=${HASH_O0}"
    done
done

echo "All atomic mode seeds passed."
