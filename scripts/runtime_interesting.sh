#!/bin/bash
# Usage: cvise runtime_interesting.sh func.hip
# Set REDUCE_SUPPORT_DIR to the dir containing driver.hip and init.h.
[ -n "$REDUCE_SUPPORT_DIR" ] && cp "$REDUCE_SUPPORT_DIR"/driver.hip "$REDUCE_SUPPORT_DIR"/init.h . 2>/dev/null
cp "$1" func.hip
hipcc -fPIC -mcmodel=large -O0 driver.hip -o test_bin 2>/dev/null || exit 1
./test_bin 2>/dev/null
EXIT=$?
# Interesting if binary crashed (SIGSEGV=139, SIGABRT=134, SIGFPE=136)
[ $EXIT -eq 139 ] || [ $EXIT -eq 134 ] || [ $EXIT -eq 136 ]
