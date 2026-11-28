#!/bin/zsh
# Runs every test suite and the offline check with one shared compile cache, then deletes the cache.
cd "${0:A:h}/.."
export FILEOPS_KEEP_BUILD=1
bad=0
for t in images media pdf docs slides archives tool_windows; do
  printf '%s: ' $t; scripts/test_$t.sh 2>&1 | tail -1; (( ${pipestatus[1]} == 0 )) || bad=1
done
printf 'offline: '; scripts/offline_check.sh 2>&1 | tail -1; (( ${pipestatus[1]} == 0 )) || bad=1
rm -rf -- .build
exit $bad
