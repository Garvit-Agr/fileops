#!/bin/zsh
# Runs real conversions in the sandboxed app and samples its sockets (and its ffmpeg children's)
# with lsof and nettop while they run.
cd "${0:A:h}/.."
APP=build/FileOps.app/Contents/MacOS/FileOps
C=~/Library/Containers/local.fileops.FileOps/Data
S=$C/Documents/s
source scripts/ensure_samples.sh
mkdir -p $S; cp Tests/samples/{photo.jpg,report.pdf,deck.pptx} $S/
[[ -f $S/long.mov ]] || vendor/out/bin/ffmpeg -loglevel error -y -stream_loop 20 -i Tests/samples/clip.mov -c copy $S/long.mov
LOG=Tests/out/offline-check.log; mkdir -p Tests/out
: > $LOG
samples=0; hits=0
run() {  # format file
  rm -f $C/tmp/demo-report.txt
  $APP --demo-convert $1 $2 >/dev/null 2>&1 &
  local pid=$!
  while kill -0 $pid 2>/dev/null; do
    local pids="$pid $(pgrep -P $pid | tr '\n' ' ')"
    for p in ${=pids}; do
      local l=$(lsof -nP -i -a -p $p 2>/dev/null | tail -n +2)
      local n=$(nettop -P -L 1 -p $p -J bytes_in,bytes_out 2>/dev/null | tail -n +2 | grep -v '^,' )
      samples=$((samples+1))
      if [[ -n $l || -n $n ]]; then hits=$((hits+1)); print -r -- "pid $p: $l $n" >> $LOG; fi
    done
    sleep 0.2
  done
  print -r -- "$1 $(basename $2): $(cat $C/tmp/demo-report.txt 2>/dev/null)" | tee -a $LOG
}
run webm $S/long.mov
run mp3  $S/long.mov
run heic $S/photo.jpg
run docx $S/report.pdf
run pdf  $S/deck.pptx
echo "socket samples: $samples, samples showing any connection: $hits" | tee -a $LOG
pass=$samples; fail=$hits
finish "$S" $C/tmp/demo-report.txt(N) "$LOG"
