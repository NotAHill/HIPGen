#!/bin/bash
# Usage: cvise miscompile_interesting.sh func.hip
# Set REDUCE_SUPPORT_DIR to the dir containing driver.hip and init.h.
[ -n "$REDUCE_SUPPORT_DIR" ] && cp "$REDUCE_SUPPORT_DIR"/driver.hip "$REDUCE_SUPPORT_DIR"/init.h . 2>/dev/null
cp "$1" func.hip
hipcc -fPIC -mcmodel=large -O0 driver.hip -o test_o0 2>/dev/null || exit 1
hipcc -fPIC -mcmodel=large -O3 driver.hip -o test_o3 2>/dev/null || exit 1
[ "$(./test_o0 2>/dev/null)" != "$(./test_o3 2>/dev/null)" ]
