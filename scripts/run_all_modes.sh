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

# Temp files for capturing each mode's results
TMPDIR_MODES=$(mktemp -d)
trap "rm -rf $TMPDIR_MODES" EXIT

for idx in "${!MODES[@]}"; do
    mode="${MODES[$idx]}"
    name="${MODE_NAMES[$idx]}"
    echo ""
    echo "========================================"
    echo " Mode: $name ($((idx + 1))/${#MODES[@]})"
    echo "========================================"

    # Stream output live via tee, also capture to temp file for parsing
    mode_log="$TMPDIR_MODES/mode_${idx}.log"
    stdbuf -oL bash "$SCRIPT_DIR/test_differential.sh" "$YARPGEN" "$HIPCC" "$NUM_TESTS" "$mode" "$BUGS_DIR" 2>&1 | tee "$mode_log" || true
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
    mode_log="$TMPDIR_MODES/mode_${idx}.log"
    p=$(grep "Passed:" "$mode_log" 2>/dev/null | tail -1 | awk '{print $2}')
    m=$(grep "Mismatch:" "$mode_log" 2>/dev/null | tail -1 | awk '{print $2}')
    s=$(grep "Skipped:" "$mode_log" 2>/dev/null | tail -1 | awk '{print $2}')
    p="${p:-0}"; m="${m:-0}"; s="${s:-0}"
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
