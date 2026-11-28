#!/bin/zsh
# Opens every tool's options/editor window in the real sandboxed app and checks it renders
# (snapshot written) within a time limit. Catches UI hangs like huge stepped sliders.
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
APP=build/FileOps.app/Contents/MacOS/FileOps
C=~/Library/Containers/local.fileops.FileOps/Data; S=$C/Documents/s
mkdir -p $S; cp Tests/samples/{photo.jpg,scan.png,report.pdf,speech.aiff} $S/ 2>/dev/null
[[ -f $S/long.mov ]] || cp Tests/samples/clip.mov $S/long.mov
CLI=.build/debug/fileops-cli
swift build --product fileops-cli >/dev/null 2>&1
pass=0; fail=0
for f in photo.jpg long.mov speech.aiff report.pdf; do
  for t in $($CLI list $S/$f | sed -n 's/^tools: *//p'); do
    rm -f $C/tmp/snap-*.png
    timeout 15 $APP --demo-tool $t $S/$f --snapshot 2 >/dev/null 2>&1
    code=$?
    if [[ $code -eq 0 ]] && ls $C/tmp/snap-*.png >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS $t ($f)"
    else fail=$((fail+1)); echo "FAIL $t ($f) exit $code"; pkill -9 -f "$APP" 2>/dev/null; fi
  done
done
finish "$S" $C/tmp/snap-*.png(N)
