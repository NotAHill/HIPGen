#!/usr/bin/env bash
# reduce.sh — Delta-debugging reducer for HIP miscompilation bugs
# Merges func.hip + driver.hip + init.h into a single file, then
# iteratively removes lines/blocks while the bug still reproduces.
#
# Usage: reduce.sh <test_dir> [oracle]
#   test_dir: directory containing func.hip, driver.hip, init.h
#   oracle:   "o0_vs_o3" (default) or "isel" (GlobalISel vs SelectionDAG at O3)
#
# Outputs: <test_dir>/reduced.hip
set -euo pipefail

TEST_DIR="${1:?Usage: reduce.sh <test_dir> [oracle]}"
ORACLE="${2:-o0_vs_o3}"
HIPCC="${HIPCC:-hipcc}"
COMPILE_TIMEOUT=60
RUN_TIMEOUT=30

# Resolve to absolute path
TEST_DIR="$(cd "$TEST_DIR" && pwd)"
WORK="$TEST_DIR/reduce_work"
rm -rf "$WORK"
mkdir -p "$WORK"

# Step 1: Create a single self-contained .hip file
echo "[*] Merging into single file..."
{
    # Extract init.h content (extern declarations — not needed when inlined, skip)
    # Extract func.hip content (skip the #include "init.h" line)
    grep -v '#include "init.h"' "$TEST_DIR/func.hip"
    echo ""
    # Extract driver.hip content (skip includes of func.hip and init.h)
    grep -v '#include "func.hip"' "$TEST_DIR/driver.hip" | grep -v '#include "init.h"'
} > "$WORK/test.hip"

ORIG_LINES=$(wc -l < "$WORK/test.hip")
echo "[*] Merged file: $ORIG_LINES lines"

# Step 2: Interestingness test
cat > "$WORK/check.sh" << 'CHECKEOF'
#!/usr/bin/env bash
set -e
FILE="$1"
HIPCC="${HIPCC:-hipcc}"
CXX="${CXX:-clang++}"
UBSAN="${UBSAN:-true}"

# UBSan gate: reject candidates that introduce undefined behavior
if [ "$UBSAN" = "true" ]; then
    HTMP=$(mktemp -d)
    trap "rm -rf $HTMP" RETURN 2>/dev/null || true
    sed \
        -e 's/__global__//g' -e 's/__device__//g' -e 's/__host__//g' -e 's/__shared__//g' \
        -e '/#include.*hip\/hip_runtime.h/d' -e '/#include.*hip_runtime.h/d' \
        -e '/hipMalloc/d' -e '/hipMemcpy/d' -e '/hipFree/d' -e '/hipDeviceSynchronize/d' \
        -e '/HIP_CHECK/d' -e '/hipError_t/d' -e '/hipSuccess/d' \
        -e '/<<<.*>>>/s/<<<[^>]*>>>//' \
        -e 's/test_kernel<<<[^;]*/test_kernel(/' \
        -e '/d_scalars/d' -e '/h_scalars\./d' \
        -e '/ScalarData\*/d' -e '/ScalarData \*/d' \
        -e 's/d_scalars->//' -e '/num_threads/d' \
        -e '/#define HIP_CHECK/,/while(0)/d' \
        "$FILE" > "$HTMP/host.cpp"
    if $CXX -std=c++17 -O0 -fsanitize=undefined -fno-sanitize-recover=all \
        "$HTMP/host.cpp" -o "$HTMP/host_ubsan" 2>/dev/null; then
        if ! timeout 15 "$HTMP/host_ubsan" 2>/dev/null >/dev/null; then
            rm -rf "$HTMP"
            exit 1
        fi
    fi
    rm -rf "$HTMP"
fi

case "${ORACLE:-o0_vs_o3}" in
    o0_vs_o3)
        timeout 60 $HIPCC -O0 -fno-global-isel "$FILE" -o /tmp/reduce_o0 2>/dev/null || exit 1
        timeout 60 $HIPCC -O3 -fno-global-isel "$FILE" -o /tmp/reduce_o3 2>/dev/null || exit 1
        OUT_O0=$(timeout 30 /tmp/reduce_o0 2>/dev/null) || exit 1
        OUT_O3=$(timeout 30 /tmp/reduce_o3 2>/dev/null) || exit 1
        [ "$OUT_O0" != "$OUT_O3" ]
        ;;
    isel)
        timeout 60 $HIPCC -O3 -fglobal-isel -Wno-global-isel -Wno-backend-plugin "$FILE" -o /tmp/reduce_gisel 2>/dev/null || exit 1
        timeout 60 $HIPCC -O3 -fno-global-isel "$FILE" -o /tmp/reduce_sdag 2>/dev/null || exit 1
        OUT_GISEL=$(timeout 30 /tmp/reduce_gisel 2>/dev/null) || exit 1
        OUT_SDAG=$(timeout 30 /tmp/reduce_sdag 2>/dev/null) || exit 1
        [ "$OUT_GISEL" != "$OUT_SDAG" ]
        ;;
esac
CHECKEOF
chmod +x "$WORK/check.sh"

# Test that the bug reproduces with the merged file
echo "[*] Verifying bug reproduces with merged file..."
if ! ORACLE="$ORACLE" HIPCC="$HIPCC" "$WORK/check.sh" "$WORK/test.hip"; then
    echo "[!] Bug does not reproduce with merged file. Aborting."
    exit 1
fi
echo "[*] Bug confirmed. Starting reduction..."

cp "$WORK/test.hip" "$WORK/best.hip"
BEST_LINES=$ORIG_LINES

# Helper: try a candidate and update best if interesting
try_candidate() {
    local candidate="$1"
    local cand_lines
    cand_lines=$(wc -l < "$candidate")
    if ORACLE="$ORACLE" HIPCC="$HIPCC" "$WORK/check.sh" "$candidate" 2>/dev/null; then
        cp "$candidate" "$WORK/best.hip"
        BEST_LINES=$cand_lines
        return 0
    fi
    return 1
}

# Pass 1: Remove contiguous blocks (large chunks first, then smaller)
echo "[*] Pass 1: Block removal..."
for chunk_size in 64 32 16 8 4 2 1; do
    changed=true
    while $changed; do
        changed=false
        total=$(wc -l < "$WORK/best.hip")
        line=1
        while [ $line -le $((total - chunk_size + 1)) ]; do
            # Try removing lines $line to $line+chunk_size-1
            {
                head -n $((line - 1)) "$WORK/best.hip"
                tail -n +$((line + chunk_size)) "$WORK/best.hip"
            } > "$WORK/candidate.hip"

            if try_candidate "$WORK/candidate.hip"; then
                printf "\r  chunk=%d: %d -> %d lines   " "$chunk_size" "$total" "$BEST_LINES"
                changed=true
                total=$BEST_LINES
                # Don't advance line — the next chunk starts at the same position
            else
                line=$((line + 1))
            fi
        done
    done
    echo ""
done

# Pass 2: Try to simplify expressions (replace complex subexpressions with 0)
echo "[*] Pass 2: Expression simplification..."
# Try replacing each line's RHS with simpler versions
total=$(wc -l < "$WORK/best.hip")
for i in $(seq 1 "$total"); do
    line_content=$(sed -n "${i}p" "$WORK/best.hip")
    # Try replacing casts like (/* implicit */type) with nothing
    if echo "$line_content" | grep -q '/\* implicit \*/'; then
        simplified=$(echo "$line_content" | sed 's|(/\* implicit \*/[^)]*) ||g')
        {
            head -n $((i - 1)) "$WORK/best.hip"
            echo "$simplified"
            tail -n +$((i + 1)) "$WORK/best.hip"
        } > "$WORK/candidate.hip"
        try_candidate "$WORK/candidate.hip" && printf "\r  simplified line %d   " "$i" || true
    fi
done
echo ""

# Pass 3: One more round of single-line removal
echo "[*] Pass 3: Final line removal..."
changed=true
while $changed; do
    changed=false
    total=$(wc -l < "$WORK/best.hip")
    for i in $(seq 1 "$total"); do
        {
            head -n $((i - 1)) "$WORK/best.hip"
            tail -n +$((i + 1)) "$WORK/best.hip"
        } > "$WORK/candidate.hip"
        if try_candidate "$WORK/candidate.hip"; then
            printf "\r  %d -> %d lines   " "$total" "$BEST_LINES"
            changed=true
            break
        fi
    done
done
echo ""

# Final verification
echo "[*] Final verification..."
if ORACLE="$ORACLE" HIPCC="$HIPCC" "$WORK/check.sh" "$WORK/best.hip"; then
    cp "$WORK/best.hip" "$TEST_DIR/reduced.hip"
    FINAL_LINES=$(wc -l < "$TEST_DIR/reduced.hip")
    echo "[*] Reduction complete: $ORIG_LINES -> $FINAL_LINES lines"
    echo "[*] Output: $TEST_DIR/reduced.hip"
else
    echo "[!] Final verification failed!"
    exit 1
fi

# Cleanup
rm -rf "$WORK"
