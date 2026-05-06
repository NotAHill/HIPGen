#!/bin/bash
# Generate HIP tests with yarpgen, detect failures, and auto-reduce with cvise.
# Usage: ./test_hip_reduce.sh [num_tests] [output_dir]
# Env:   CVISE_JOBS=N  (default 4)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
YARPGEN="$SCRIPT_DIR/yarpgen"
HIPCC_FLAGS="-fPIC -mcmodel=large"
CVISE_JOBS="${CVISE_JOBS:-4}"
NUM_TESTS="${1:-5}"
OUTPUT_DIR="${2:-hip_reduce_tests}"

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
LOG_FILE="$OUTPUT_DIR/run_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

PASSED=0
FAILED=0
SKIPPED=0

# ---------------------------------------------------------------------------
# detect_failure DIR
# Prints one of: pass | ice | miscompile | runtime | compile_error
# ---------------------------------------------------------------------------
detect_failure() {
    local DIR="$1"

    # ICE: O3 compilation crashes the compiler
    local ICE_OUT
    ICE_OUT=$(hipcc $HIPCC_FLAGS -O3 "$DIR/driver.hip" -o /dev/null 2>&1)
    if echo "$ICE_OUT" | grep -qi "internal compiler error"; then
        echo "ice"; return
    fi

    # O0 compile required for both remaining checks
    if ! hipcc $HIPCC_FLAGS -O0 "$DIR/driver.hip" -o "$DIR/test_o0" >/dev/null 2>"$DIR/compile_o0.err"; then
        echo "compile_error"; return
    fi

    # Runtime crash on O0
    "$DIR/test_o0" >/dev/null 2>&1
    local RC=$?
    if [ $RC -eq 139 ] || [ $RC -eq 134 ] || [ $RC -eq 136 ]; then
        echo "runtime"; return
    fi

    # Miscompilation: O0 vs O3 output differ
    if ! hipcc $HIPCC_FLAGS -O3 "$DIR/driver.hip" -o "$DIR/test_o3" >/dev/null 2>"$DIR/compile_o3.err"; then
        echo "compile_error"; return
    fi
    local O0_OUT O3_OUT
    O0_OUT=$("$DIR/test_o0" 2>/dev/null)
    O3_OUT=$("$DIR/test_o3" 2>/dev/null)
    if [ "$O0_OUT" != "$O3_OUT" ]; then
        echo "miscompile"; return
    fi

    echo "pass"
}

# ---------------------------------------------------------------------------
# run_reduction TYPE TEST_DIR
# Sets up a self-contained reduction dir and invokes cvise.
# ---------------------------------------------------------------------------
run_reduction() {
    local TYPE="$1"
    local TEST_DIR="$2"

    local REDUCE_DIR="$TEST_DIR/reduction"
    mkdir -p "$REDUCE_DIR"

    # Copy the fixed support files (driver.hip, init.h) into the reduction dir.
    # These stay constant; cvise reduces func.hip against them.
    cp "$TEST_DIR/driver.hip" "$REDUCE_DIR/driver.hip"
    cp "$TEST_DIR/init.h"     "$REDUCE_DIR/init.h" 2>/dev/null
    cp "$TEST_DIR/func.hip"   "$REDUCE_DIR/func.hip"

    local INTERESTING
    case "$TYPE" in
        ice)        INTERESTING="$SCRIPT_DIR/ice_interesting.sh" ;;
        miscompile) INTERESTING="$SCRIPT_DIR/miscompile_interesting.sh" ;;
        runtime)    INTERESTING="$SCRIPT_DIR/runtime_interesting.sh" ;;
    esac

    echo "  Starting cvise reduction ($TYPE, $CVISE_JOBS workers)..."
    echo "  Reduction dir: $REDUCE_DIR"

    # REDUCE_SUPPORT_DIR tells the interestingness scripts where to find
    # driver.hip and init.h when cvise runs them from a temp directory.
    export REDUCE_SUPPORT_DIR="$REDUCE_DIR"
    (cd "$REDUCE_DIR" && cvise --n "$CVISE_JOBS" "$INTERESTING" func.hip \
        >"$REDUCE_DIR/cvise.log" 2>&1)
    local RC=$?
    unset REDUCE_SUPPORT_DIR

    if [ $RC -eq 0 ]; then
        echo "  Reduction complete → $REDUCE_DIR/func.hip"
    else
        echo "  cvise exited $RC — partial result in $REDUCE_DIR/func.hip"
    fi
}

# ---------------------------------------------------------------------------
# run_test SEED
# ---------------------------------------------------------------------------
run_test() {
    local SEED="$1"
    local TEST_DIR="$OUTPUT_DIR/test_$SEED"
    mkdir -p "$TEST_DIR"

    echo "  Generating (seed $SEED)..."
    if ! (cd "$TEST_DIR" && "$YARPGEN" --std=hip -s "$SEED" >/dev/null 2>&1); then
        echo "  ERROR: yarpgen failed"
        ((SKIPPED++))
        return
    fi

    local FAILURE_TYPE
    FAILURE_TYPE=$(detect_failure "$TEST_DIR")

    case "$FAILURE_TYPE" in
        pass)
            echo "  PASSED"
            ((PASSED++))
            rm -rf "$TEST_DIR"
            ;;
        compile_error)
            echo "  COMPILE ERROR (non-ICE, skipping)"
            ((SKIPPED++))
            ;;
        ice)
            echo "  ICE FOUND"
            ((FAILED++))
            run_reduction "ice" "$TEST_DIR"
            ;;
        miscompile)
            echo "  MISCOMPILATION FOUND"
            ((FAILED++))
            run_reduction "miscompile" "$TEST_DIR"
            ;;
        runtime)
            echo "  RUNTIME CRASH FOUND"
            ((FAILED++))
            run_reduction "runtime" "$TEST_DIR"
            ;;
    esac
}

# ---------------------------------------------------------------------------
echo "Running $NUM_TESTS HIP tests with auto-reduction"
echo "Output dir : $OUTPUT_DIR"
echo "Log        : $LOG_FILE"
echo "cvise jobs : $CVISE_JOBS"

for i in $(seq 1 "$NUM_TESTS"); do
    SEED=$RANDOM
    echo "----------------------------------------"
    echo "Test $i/$NUM_TESTS  seed=$SEED"
    run_test "$SEED"
done

echo "========================================"
echo "Summary: total=$NUM_TESTS passed=$PASSED failed=$FAILED skipped=$SKIPPED"
echo "========================================"
