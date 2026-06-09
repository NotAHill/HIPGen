#!/usr/bin/env bash
# test_differential.sh — 2-axis differential testing (opt level × ISel)
# Compiles each generated program 4 ways and compares checksums.
# Saves mismatched test cases to a bugs directory following yarpgen-hip-bugs layout.
#
# Usage: test_differential.sh [yarpgen] [hipcc] [num_tests] [mode_flags] [bugs_dir]
#
# Examples:
#   test_differential.sh ./build/yarpgen hipcc 300 "" /path/to/yarpgen-hip-bugs
#   test_differential.sh ./build/yarpgen hipcc 300 "--mode=basic" /path/to/yarpgen-hip-bugs
set -euo pipefail

YARPGEN="${1:-./build/yarpgen}"
HIPCC="${2:-hipcc}"
NUM_TESTS="${3:-20}"
MODE_FLAGS="${4:-}"
BUGS_DIR="${5:-}"
COMPILE_TIMEOUT=240
RUN_TIMEOUT=60
WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

# Map mode flag to bugs directory category
mode_to_category() {
    case "$1" in
        *simple-sync*)       echo "single-thread-sync" ;;
        *basic*)             echo "parallel-basic" ;;
        *barrier-block*)     echo "barrier" ;;
        *barrier-warp*)      echo "barrier" ;;
        *atomic-section*)    echo "atomic" ;;
        *atomic-reduction*)  echo "atomic" ;;
        *semaphore*)         echo "semaphore" ;;
        *)                   echo "simple" ;;
    esac
}

# Determine next runN for a category
next_run_number() {
    local cat_dir="$1"
    local max=0
    if [ -d "$cat_dir" ]; then
        for d in "$cat_dir"/run*; do
            [ -d "$d" ] || continue
            n=$(basename "$d" | sed 's/run//')
            [ "$n" -gt "$max" ] 2>/dev/null && max="$n"
        done
    fi
    echo $((max + 1))
}

# Setup bugs output directory if specified
RUN_DIR=""
LOG_FILE=""
if [ -n "$BUGS_DIR" ]; then
    CATEGORY=$(mode_to_category "$MODE_FLAGS")
    CAT_DIR="$BUGS_DIR/runs/raw/$CATEGORY"
    mkdir -p "$CAT_DIR"
    RUN_NUM=$(next_run_number "$CAT_DIR")
    RUN_DIR="$CAT_DIR/run${RUN_NUM}"
    mkdir -p "$RUN_DIR"
    LOG_FILE="$RUN_DIR/run_$(date +%Y%m%d_%H%M%S).log"
fi

# Tee output to log file if we have one
log() {
    if [ -n "$LOG_FILE" ]; then
        echo "$1" | tee -a "$LOG_FILE"
    else
        echo "$1"
    fi
}
logn() {
    if [ -n "$LOG_FILE" ]; then
        printf "%s" "$1" | tee -a "$LOG_FILE"
    else
        printf "%s" "$1"
    fi
}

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

log "=== Differential Test Run ==="
log "  Mode:       ${MODE_FLAGS:-simple (no mode)}"
log "  Tests:      $NUM_TESTS"
log "  Compile TO: ${COMPILE_TIMEOUT}s"
log "  Run TO:     ${RUN_TIMEOUT}s"
log "  Started:    $(date)"
[ -n "$RUN_DIR" ] && log "  Bugs dir:   $RUN_DIR"
log ""

for i in $(seq 1 "$NUM_TESTS"); do
    dir="$WORKDIR/test_$i"
    mkdir -p "$dir"

    # Generate
    seed_out=$("$YARPGEN" --std=hip $MODE_FLAGS -o "$dir" 2>&1)
    seed=$(echo "$seed_out" | grep -o 'SEED [0-9]*' | awk '{print $2}')
    logn "  [${i}/${NUM_TESTS}] seed=%-12s " "$seed"

    # Compile all 4 configs
    checksums=()
    compile_ok=true
    for j in "${!CONFIGS[@]}"; do
        flags="${CONFIGS[$j]}"
        bin="$dir/test_$j"
        compile_log="$dir/compile_${LABELS[$j]}.log"
        if ! timeout "$COMPILE_TIMEOUT" $HIPCC $flags "$dir/driver.hip" -o "$bin" 2>"$compile_log"; then
            log "SKIP (compile fail: ${LABELS[$j]})"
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
        run_log="$dir/run_${LABELS[$j]}.log"
        out=$(timeout "$RUN_TIMEOUT" "$bin" 2>&1) || {
            echo "$out" > "$run_log"
            log "SKIP (runtime fail: ${LABELS[$j]})"
            run_ok=false
            SKIP=$((SKIP + 1))
            break
        }
        echo "$out" > "$run_log"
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
        log "OK (checksum: ${checksums[0]})"
        PASS=$((PASS + 1))
    else
        log "MISMATCH!"
        for j in "${!CONFIGS[@]}"; do
            log "    ${LABELS[$j]}  = ${checksums[$j]}"
        done
        MISMATCH=$((MISMATCH + 1))

        # Save to bugs directory if specified
        if [ -n "$RUN_DIR" ]; then
            bug_dir="$RUN_DIR/test_${seed}"
            mkdir -p "$bug_dir"
            cp "$dir"/func.hip "$dir"/driver.hip "$dir"/init.h "$bug_dir/" 2>/dev/null || true
            # Save compile logs and run logs
            for j in "${!CONFIGS[@]}"; do
                cp "$dir/compile_${LABELS[$j]}.log" "$bug_dir/" 2>/dev/null || true
                cp "$dir/run_${LABELS[$j]}.log" "$bug_dir/" 2>/dev/null || true
                cp "$dir/test_$j" "$bug_dir/test_${LABELS[$j]}" 2>/dev/null || true
            done
            log "    -> Saved to $bug_dir"
        fi
    fi
done

log ""
log "=== Differential Testing Results ==="
log "  Passed:    $PASS / $NUM_TESTS"
log "  Mismatch:  $MISMATCH / $NUM_TESTS"
log "  Skipped:   $SKIP / $NUM_TESTS"
log "  Finished:  $(date)"

if [ "$MISMATCH" -gt 0 ]; then
    if [ -n "$RUN_DIR" ]; then
        log ""
        log "Mismatched test cases saved in: $RUN_DIR"
    fi
    exit 1
fi
