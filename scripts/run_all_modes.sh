#!/usr/bin/env bash
# run_all_modes.sh — Run differential tests across all HIP modes
# Usage: run_all_modes.sh [yarpgen] [hipcc] [num_tests] [bugs_dir]
#
# Environment variables (passed through to test_differential.sh):
#   COMPILE_TIMEOUT  - seconds (default: 60)
#   RUN_TIMEOUT      - seconds (default: 60)
#   NO_ARRAYS        - "true" (default) or "false"
set -euo pipefail

YARPGEN="${1:-./build/yarpgen}"
HIPCC="${2:-hipcc}"
NUM_TESTS="${3:-300}"
BUGS_DIR="${4:-}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

MODES=(
    ""
    "--mode=simple-sync"
    "--mode=basic"
    "--mode=barrier-block"
    "--mode=barrier-warp"
    "--mode=atomic-section"
    "--mode=atomic-reduction"
    "--mode=semaphore"
)

MODE_NAMES=(
    "simple"
    "simple-sync"
    "basic"
    "barrier-block"
    "barrier-warp"
    "atomic-section"
    "atomic-reduction"
    "semaphore"
)

OVERALL_START=$(date +%s)

echo "========================================"
echo " Differential Testing: All Modes"
echo " Tests per mode: $NUM_TESTS"
echo " Total tests:    $((NUM_TESTS * ${#MODES[@]}))"
echo " No arrays:      ${NO_ARRAYS:-true}"
echo " Compile TO:     ${COMPILE_TIMEOUT:-60}s"
echo " Run TO:         ${RUN_TIMEOUT:-60}s"
echo " Started:        $(date)"
[ -n "$BUGS_DIR" ] && echo " Bugs dir:       $BUGS_DIR"
echo "========================================"
echo ""

# Track results per mode for final summary
declare -a MODE_PASS
declare -a MODE_SKIP
declare -a MODE_MISMATCH

for idx in "${!MODES[@]}"; do
    mode="${MODES[$idx]}"
    name="${MODE_NAMES[$idx]}"
    echo ""
    echo "========================================"
    echo " Mode: $name ($((idx + 1))/${#MODES[@]})"
    echo "========================================"

    # Capture the output to parse results
    output=$(bash "$SCRIPT_DIR/test_differential.sh" "$YARPGEN" "$HIPCC" "$NUM_TESTS" "$mode" "$BUGS_DIR" 2>&1) || true
    echo "$output"

    # Parse results from output
    p=$(echo "$output" | grep "Passed:" | tail -1 | awk '{print $2}')
    m=$(echo "$output" | grep "Mismatch:" | tail -1 | awk '{print $2}')
    s=$(echo "$output" | grep "Skipped:" | tail -1 | awk '{print $2}')
    MODE_PASS[$idx]="${p:-0}"
    MODE_MISMATCH[$idx]="${m:-0}"
    MODE_SKIP[$idx]="${s:-0}"
done

OVERALL_END=$(date +%s)
OVERALL_ELAPSED=$(( (OVERALL_END - OVERALL_START) / 60 ))

echo ""
echo "========================================"
echo " OVERALL SUMMARY"
echo "========================================"
echo ""
printf "  %-20s  %6s  %8s  %7s\n" "Mode" "Pass" "Mismatch" "Skip"
printf "  %-20s  %6s  %8s  %7s\n" "--------------------" "------" "--------" "-------"

TOTAL_PASS=0
TOTAL_MISMATCH=0
TOTAL_SKIP=0
for idx in "${!MODE_NAMES[@]}"; do
    p="${MODE_PASS[$idx]:-0}"
    m="${MODE_MISMATCH[$idx]:-0}"
    s="${MODE_SKIP[$idx]:-0}"
    printf "  %-20s  %6s  %8s  %7s\n" "${MODE_NAMES[$idx]}" "$p" "$m" "$s"
    TOTAL_PASS=$((TOTAL_PASS + p))
    TOTAL_MISMATCH=$((TOTAL_MISMATCH + m))
    TOTAL_SKIP=$((TOTAL_SKIP + s))
done
printf "  %-20s  %6s  %8s  %7s\n" "--------------------" "------" "--------" "-------"
printf "  %-20s  %6d  %8d  %7d\n" "TOTAL" "$TOTAL_PASS" "$TOTAL_MISMATCH" "$TOTAL_SKIP"
echo ""
echo "  Total tests:    $((NUM_TESTS * ${#MODES[@]}))"
echo "  Total duration: ~${OVERALL_ELAPSED} minutes"
echo "  Finished:       $(date)"
echo "========================================"
