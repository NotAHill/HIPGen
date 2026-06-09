#!/usr/bin/env bash
# test_differential.sh — 2-axis differential testing (opt level × ISel)
# Compiles each generated program 4 ways and compares checksums.
# Saves mismatched test cases to a bugs directory following yarpgen-hip-bugs layout.
# Produces per-config statistics suitable for report tables.
#
# Usage: test_differential.sh [yarpgen] [hipcc] [num_tests] [mode_flags] [bugs_dir]
#
# Environment variables:
#   COMPILE_TIMEOUT  - seconds (default: 60)
#   RUN_TIMEOUT      - seconds (default: 60)
#   NO_ARRAYS        - "true" (default) or "false"
#
# Examples:
#   test_differential.sh ./build/yarpgen hipcc 300 "" /path/to/yarpgen-hip-bugs
#   test_differential.sh ./build/yarpgen hipcc 300 "--mode=basic" /path/to/yarpgen-hip-bugs
#   NO_ARRAYS=false test_differential.sh ./build/yarpgen hipcc 300
set -euo pipefail

YARPGEN="${1:-./build/yarpgen}"
HIPCC="${2:-hipcc}"
NUM_TESTS="${3:-20}"
MODE_FLAGS="${4:-}"
BUGS_DIR="${5:-}"
COMPILE_TIMEOUT="${COMPILE_TIMEOUT:-60}"
RUN_TIMEOUT="${RUN_TIMEOUT:-60}"
NO_ARRAYS="${NO_ARRAYS:-true}"
WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

# Build generation flags
GEN_FLAGS="--std=hip"
if [ "$NO_ARRAYS" = "true" ]; then
    GEN_FLAGS="$GEN_FLAGS --no-arrays=true"
fi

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

# Logging helpers — write to both stdout and log file
log() {
    if [ -n "$LOG_FILE" ]; then
        printf "%s\n" "$1" | tee -a "$LOG_FILE"
    else
        printf "%s\n" "$1"
    fi
}
logf() {
    # printf-style: logf "format" args...
    local fmt="$1"; shift
    if [ -n "$LOG_FILE" ]; then
        printf "$fmt" "$@" | tee -a "$LOG_FILE"
    else
        printf "$fmt" "$@"
    fi
}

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
NUM_CONFIGS=${#CONFIGS[@]}

# Per-config statistics
PASS=0
SKIP=0
MISMATCH=0
# Per-config failure counters (bash associative arrays)
declare -a COMPILE_FAIL
declare -a RUNTIME_FAIL
declare -a MISMATCH_INVOLVED
for j in $(seq 0 $((NUM_CONFIGS - 1))); do
    COMPILE_FAIL[$j]=0
    RUNTIME_FAIL[$j]=0
    MISMATCH_INVOLVED[$j]=0
done

log "=== Differential Test Run ==="
log "  Mode:       ${MODE_FLAGS:-simple (no mode)}"
log "  Tests:      $NUM_TESTS"
log "  No arrays:  $NO_ARRAYS"
log "  Compile TO: ${COMPILE_TIMEOUT}s"
log "  Run TO:     ${RUN_TIMEOUT}s"
log "  Configs:    ${NUM_CONFIGS}"
for j in "${!LABELS[@]}"; do
    log "    [$j] ${LABELS[$j]}: ${CONFIGS[$j]}"
done
log "  Started:    $(date)"
[ -n "$RUN_DIR" ] && log "  Bugs dir:   $RUN_DIR"
log ""

START_TIME=$(date +%s)

for i in $(seq 1 "$NUM_TESTS"); do
    dir="$WORKDIR/test_$i"
    mkdir -p "$dir"

    # Generate
    seed_out=$("$YARPGEN" $GEN_FLAGS $MODE_FLAGS -o "$dir" 2>&1)
    seed=$(echo "$seed_out" | grep -o 'SEED [0-9]*' | awk '{print $2}')
    logf "  [%d/%d] seed=%-12s " "$i" "$NUM_TESTS" "$seed"

    # Compile all configs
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
            COMPILE_FAIL[$j]=$((${COMPILE_FAIL[$j]} + 1))
            break
        fi
    done
    $compile_ok || continue

    # Run all configs and collect checksums
    run_ok=true
    for j in "${!CONFIGS[@]}"; do
        bin="$dir/test_$j"
        run_log="$dir/run_${LABELS[$j]}.log"
        out=$(timeout "$RUN_TIMEOUT" "$bin" 2>&1) || {
            echo "$out" > "$run_log"
            log "SKIP (runtime fail: ${LABELS[$j]})"
            run_ok=false
            SKIP=$((SKIP + 1))
            RUNTIME_FAIL[$j]=$((${RUNTIME_FAIL[$j]} + 1))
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
        # UBSan gate: verify the program is UB-free before reporting mismatch
        ubsan_ok=true
        if [ "${UBSAN_CHECK:-true}" = "true" ]; then
            ubsan_tmp=$(mktemp -d)
            {
                grep -v '#include "init.h"' "$dir/func.hip"
                echo ""
                grep -v '#include "func.hip"' "$dir/driver.hip" | grep -v '#include "init.h"'
            } > "$ubsan_tmp/merged.hip"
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
                "$ubsan_tmp/merged.hip" > "$ubsan_tmp/host.cpp"
            if clang++ -std=c++17 -O0 -fsanitize=undefined -fno-sanitize-recover=all \
                "$ubsan_tmp/host.cpp" -o "$ubsan_tmp/host_ubsan" 2>/dev/null; then
                if ! timeout 15 "$ubsan_tmp/host_ubsan" 2>/dev/null >/dev/null; then
                    ubsan_ok=false
                fi
            fi
            rm -rf "$ubsan_tmp"
        fi

        if ! $ubsan_ok; then
            log "SKIP (UB detected, mismatch not a compiler bug)"
            SKIP=$((SKIP + 1))
        else
            log "MISMATCH! (UBSan clean)"
            for j in "${!CONFIGS[@]}"; do
                log "    ${LABELS[$j]}  = ${checksums[$j]}"
            done
            MISMATCH=$((MISMATCH + 1))

        # Track which configs were involved in disagreement
        for j in "${!checksums[@]}"; do
            if [ "${checksums[$j]}" != "${checksums[0]}" ]; then
                MISMATCH_INVOLVED[$j]=$((${MISMATCH_INVOLVED[$j]} + 1))
                MISMATCH_INVOLVED[0]=$((${MISMATCH_INVOLVED[0]} + 1))
            fi
        done

        # Save to bugs directory if specified
        if [ -n "$RUN_DIR" ]; then
            bug_dir="$RUN_DIR/test_${seed}"
            mkdir -p "$bug_dir"
            cp "$dir"/func.hip "$dir"/driver.hip "$dir"/init.h "$bug_dir/" 2>/dev/null || true
            for j in "${!CONFIGS[@]}"; do
                cp "$dir/compile_${LABELS[$j]}.log" "$bug_dir/" 2>/dev/null || true
                cp "$dir/run_${LABELS[$j]}.log" "$bug_dir/" 2>/dev/null || true
                cp "$dir/test_$j" "$bug_dir/test_${LABELS[$j]}" 2>/dev/null || true
            done
            log "    -> Saved to $bug_dir"
        fi
        fi
    fi
done

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
ELAPSED_MIN=$((ELAPSED / 60))
ELAPSED_SEC=$((ELAPSED % 60))

log ""
log "=== Differential Testing Results ==="
log "  Mode:      ${MODE_FLAGS:-simple (no mode)}"
log "  Passed:    $PASS / $NUM_TESTS"
log "  Mismatch:  $MISMATCH / $NUM_TESTS"
log "  Skipped:   $SKIP / $NUM_TESTS"
log "  Duration:  ${ELAPSED_MIN}m ${ELAPSED_SEC}s"
log "  Finished:  $(date)"
log ""
log "=== Per-Config Statistics ==="
logf "  %-20s  %10s  %12s  %10s\n" "Config" "CompileFail" "RuntimeFail" "InMismatch"
logf "  %-20s  %10s  %12s  %10s\n" "--------------------" "----------" "-----------" "----------"
for j in "${!LABELS[@]}"; do
    logf "  %-20s  %10d  %12d  %10d\n" "${LABELS[$j]}" "${COMPILE_FAIL[$j]}" "${RUNTIME_FAIL[$j]}" "${MISMATCH_INVOLVED[$j]}"
done
log ""

if [ "$MISMATCH" -gt 0 ]; then
    if [ -n "$RUN_DIR" ]; then
        log "Mismatched test cases saved in: $RUN_DIR"
    fi
    exit 1
fi
