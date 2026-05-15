#!/bin/bash
# Simple script to test HIP code generation and compilation
# Usage: ./test_hip_simple.sh [number_of_tests] [output_dir]
#        ./test_hip_simple.sh --rerun-failed [output_dir]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
YARPGEN="$SCRIPT_DIR/yarpgen"

RERUN_FAILED=0
if [[ "${1}" == "--rerun-failed" ]]; then
    RERUN_FAILED=1
    OUTPUT_DIR=${2:-hip_simple_tests}
else
    NUM_TESTS=${1:-5}
    OUTPUT_DIR=${2:-hip_simple_tests}
fi

mkdir -p "$OUTPUT_DIR"
LOG_FILE="$(cd "$OUTPUT_DIR" && pwd)/run_$(date +%Y%m%d_%H%M%S).log"

# Tee all output to log file
exec > >(tee -a "$LOG_FILE") 2>&1

echo "Using yarpgen: $YARPGEN"
echo "Log file: $LOG_FILE"

cd "$OUTPUT_DIR" || exit 1

PASSED=0
FAILED=0
COMPILE_ERRORS=0

run_test() {
    local SEED=$1
    local TEST_DIR="test_$SEED"

    mkdir -p "$TEST_DIR"
    cd "$TEST_DIR" || return

    # Generate HIP test
    echo "  Generating..."
    if ! "$YARPGEN" --std=hip -s "$SEED" > /dev/null 2>&1; then
        echo "  FAILED: Generation failed"
        ((FAILED++))
        cd ..
        return
    fi

    # Compile with -O0
    echo "  Compiling with -O0..."
    if ! hipcc -fPIC -mcmodel=large -O0 driver.hip -o test_o0 2>compile_o0.log; then
        echo "  COMPILE ERROR (-O0)"
        ((COMPILE_ERRORS++))
        cd ..
        return
    fi

    # Run -O0 version
    echo "  Running -O0 version..."
    if ! RESULT_O0=$(./test_o0 2>&1); then
        echo "  FAILED: Runtime error (-O0)"
        ((FAILED++))
        cd ..
        return
    fi

    # Compile with -O3
    echo "  Compiling with -O3..."
    if ! hipcc -fPIC -mcmodel=large -O3 driver.hip -o test_o3 2>compile_o3.log; then
        echo "  COMPILE ERROR (-O3)"
        ((COMPILE_ERRORS++))
        cd ..
        return
    fi

    # Run -O3 version
    echo "  Running -O3 version..."
    if ! RESULT_O3=$(./test_o3 2>&1); then
        echo "  FAILED: Runtime error (-O3)"
        ((FAILED++))
        cd ..
        return
    fi

    # Compare results
    if [ "$RESULT_O0" != "$RESULT_O3" ]; then
        echo "  MISCOMPARE FOUND!"
        echo "    -O0 result: $RESULT_O0"
        echo "    -O3 result: $RESULT_O3"
        echo "$RESULT_O0" > result_o0.txt
        echo "$RESULT_O3" > result_o3.txt
        ((FAILED++))
    else
        echo "  PASSED (checksum: $RESULT_O0)"
        ((PASSED++))
        cd ..
        rm -rf "$TEST_DIR"
        return
    fi

    cd ..
}

if [[ $RERUN_FAILED -eq 1 ]]; then
    FAILED_DIRS=(test_*)
    if [[ ! -d "${FAILED_DIRS[0]}" ]]; then
        echo "No failed test directories found in $OUTPUT_DIR"
        exit 0
    fi
    echo "Rerunning ${#FAILED_DIRS[@]} failed test(s) in $OUTPUT_DIR"
    for TEST_DIR in "${FAILED_DIRS[@]}"; do
        SEED="${TEST_DIR#test_}"
        echo "----------------------------------------"
        echo "Rerunning: Seed $SEED"
        rm -f "$TEST_DIR/test_o0" "$TEST_DIR/test_o3"
        run_test "$SEED"
    done
    NUM_TESTS=${#FAILED_DIRS[@]}
else
    echo "Running $NUM_TESTS HIP tests in $OUTPUT_DIR"
    for i in $(seq 1 $NUM_TESTS); do
        SEED=$RANDOM
        echo "----------------------------------------"
        echo "Test $i/$NUM_TESTS: Seed $SEED"
        run_test "$SEED"
    done
fi

echo "========================================"
echo "Summary:"
echo "  Total tests: $NUM_TESTS"
echo "  Passed: $PASSED"
echo "  Failed: $FAILED"
echo "  Compile errors: $COMPILE_ERRORS"
echo "========================================"
