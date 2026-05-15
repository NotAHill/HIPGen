#!/bin/bash
# Usage: cvise hang_interesting.sh func.hip
# Set REDUCE_SUPPORT_DIR to the dir containing driver.hip and init.h.
[ -n "$REDUCE_SUPPORT_DIR" ] && cp "$REDUCE_SUPPORT_DIR"/driver.hip "$REDUCE_SUPPORT_DIR"/init.h . 2>/dev/null
cp "$1" func.hip
hipcc -fPIC -mcmodel=large -O0 driver.hip -o test_bin 2>/dev/null || exit 1
timeout 10s ./test_bin >/dev/null 2>&1
[ $? -eq 124 ]
