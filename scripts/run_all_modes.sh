#!/usr/bin/env bash
# run_all_modes.sh — Run differential tests across all HIP modes
# Usage: run_all_modes.sh [yarpgen] [hipcc] [num_tests] [bugs_dir]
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

echo "========================================"
echo " Running differential tests: all modes"
echo " Tests per mode: $NUM_TESTS"
echo " Started: $(date)"
echo "========================================"
echo ""

for idx in "${!MODES[@]}"; do
    mode="${MODES[$idx]}"
    name="${MODE_NAMES[$idx]}"
    echo "========================================"
    echo " Mode: $name"
    echo "========================================"
    bash "$SCRIPT_DIR/test_differential.sh" "$YARPGEN" "$HIPCC" "$NUM_TESTS" "$mode" "$BUGS_DIR" || true
    echo ""
done

echo "========================================"
echo " All modes complete: $(date)"
echo "========================================"
