#!/bin/bash
# Usage: cvise ice_interesting.sh func.hip
# Set REDUCE_SUPPORT_DIR to the dir containing driver.hip and init.h.
[ -n "$REDUCE_SUPPORT_DIR" ] && cp "$REDUCE_SUPPORT_DIR"/driver.hip "$REDUCE_SUPPORT_DIR"/init.h . 2>/dev/null
cp "$1" func.hip
hipcc -fPIC -mcmodel=large -O3 driver.hip 2>&1 | grep -q "internal compiler error"
