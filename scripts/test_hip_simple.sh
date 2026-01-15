#!/bin/bash
# Simple script to test HIP code generation and compilation
# Usage: ./test_hip_simple.sh [number_of_tests] [output_dir]

NUM_TESTS=${1:-5}
OUTPUT_DIR=${2:-hip_simple_tests}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
YARPGEN="$SCRIPT_DIR/yarpgen"

echo "Running $NUM_TESTS HIP tests in $OUTPUT_DIR"
echo "Using yarpgen: $YARPGEN"

mkdir -p "$OUTPUT_DIR"
cd "$OUTPUT_DIR" || exit 1

PASSED=0
FAILED=0
COMPILE_ERRORS=0

for i in $(seq 1 $NUM_TESTS); do
    SEED=$RANDOM
    TEST_DIR="test_$SEED"

    echo "----------------------------------------"
    echo "Test $i/$NUM_TESTS: Seed $SEED"

    mkdir -p "$TEST_DIR"
    cd "$TEST_DIR" || continue

    # Generate HIP test
    echo "  Generating..."
    if ! "$YARPGEN" --std=hip -s "$SEED" > /dev/null 2>&1; then
        echo "  FAILED: Generation failed"
        ((FAILED++))
        cd ..
        continue
    fi

    # Compile with -O0
    echo "  Compiling with -O0..."
    if ! hipcc -fPIC -mcmodel=large -O0 driver.hip -o test_o0 2>compile_o0.log; then
        echo "  COMPILE ERROR (-O0)"
        ((COMPILE_ERRORS++))
        cd ..
        continue
    fi

    # Run -O0 version
    echo "  Running -O0 version..."
    if ! RESULT_O0=$(./test_o0 2>&1); then
        echo "  FAILED: Runtime error (-O0)"
        ((FAILED++))
        cd ..
        continue
    fi

    # Compile with -O3
    echo "  Compiling with -O3..."
    if ! hipcc -fPIC -mcmodel=large -O3 driver.hip -o test_o3 2>compile_o3.log; then
        echo "  COMPILE ERROR (-O3)"
        ((COMPILE_ERRORS++))
        cd ..
        continue
    fi

    # Run -O3 version
    echo "  Running -O3 version..."
    if ! RESULT_O3=$(./test_o3 2>&1); then
        echo "  FAILED: Runtime error (-O3)"
        ((FAILED++))
        cd ..
        continue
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
        # Clean up successful tests
        cd ..
        rm -rf "$TEST_DIR"
        continue
    fi

    cd ..
done

echo "========================================"
echo "Summary:"
echo "  Total tests: $NUM_TESTS"
echo "  Passed: $PASSED"
echo "  Failed: $FAILED"
echo "  Compile errors: $COMPILE_ERRORS"
echo "========================================"
