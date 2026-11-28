#!/bin/zsh
# Runs audio/video conversions and tools through the dev CLI; verifies each output by re-probing it.
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
CFG=${FILEOPS_CLI_CONFIG:-debug}   # check_updates.sh uses release, sharing the app's compile cache
swift build -c $CFG --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=.build/$CFG/fileops-cli
FF=${FILEOPS_FFMPEG:-vendor/out/bin/ffmpeg}   # check_updates.sh points this at a freshly built helper
S=Tests/samples; O=Tests/out/media
rm -rf -- "$O"; mkdir -p "$O"
pass=0; fail=0
probe() { # file → "codecs duration"
  local h; h=$($FF -hide_banner -i "$1" 2>&1)
  local d=$(print -r -- "$h" | sed -nE 's/.*Duration: ([0-9:.]+).*/\1/p' | head -1)
  local v=$(print -r -- "$h" | sed -nE 's/.*Video: ([a-z0-9_]+).*/\1/p' | head -1)
  local a=$(print -r -- "$h" | sed -nE 's/.*Audio: ([a-z0-9_]+).*/\1/p' | head -1)
  print -r -- "v=${v:--} a=${a:--} d=$d"
}
check() {
  local name=$1; shift
  local r; r=$("$@" 2>/dev/null | sed -n 's/^OK  //p' | head -1)
  if [[ -n $r && -e $r ]]; then
    local info; if [[ -d $r ]]; then info="$(ls "$r" | wc -l | tr -d ' ') files"; else info="$(stat -f%z "$r")B $(probe "$r")"; fi
    pass=$((pass+1)); print -r -- "PASS $name  $(basename "$r")  $info"
  else fail=$((fail+1)); print -r -- "FAIL $name"; fi
}
c() { $CLI convert "$2" "$O" "$1" "${@:3}"; }
t() { $CLI tool "$@"; }

for f in mp4 mkv webm avi wmv gif mp3 m4a wav; do check "mov→$f" c $S/clip.mov $f; done
for f in mp3 m4a wav flac ogg opus wma; do check "aiff→$f" c $S/speech.aiff $f; done
check "mkv→mp4 (stream copy)" c $O/clip.mkv mp4
check "webm→mov"              c $O/clip.webm mov
check "wma→mp3"               c $O/speech.wma mp3
check "gif→mp4"               c $O/clip.gif mp4

check "trim 1-3s"          t media.trim $O $S/clip.mov start=1 end=3
check "trim audio"         t media.trim $O $S/speech.aiff start=0.5 end=2
check "split 2 parts"      t media.split $O $S/clip.mov mode=parts parts=2
check "join 2 clips"       t media.join $O $S/clip.mov $O/clip.mp4
check "join audio"         t media.join $O $S/speech.aiff $O/speech.mp3
check "speed 2x"           t media.speed $O $S/clip.mov factor=2
check "speed 0.5x audio"   t media.speed $O $S/speech.aiff factor=0.5
check "video crop"         t video.crop $O $S/clip.mov rect=100,50,320,240
check "snapshot"           t video.snapshot $O $S/clip.mov at=2
check "snapshots every 1s" t video.snapshot $O $S/clip.mov mode=every every=1
check "redact black"       t video.redact $O $S/clip.mov rects=10,10,200,100
check "redact pixelate"        t video.redact $O $S/clip.mov rects=200,100,200,150 style=pixelate from=1 to=3
check "mute"               t video.mute $O $S/clip.mov
check "normalize loudness" t audio.normalize $O $S/speech.aiff
check "normalize peak"     t audio.normalize $O $S/clip.mov mode=peak peak=-3
check "bleep"              t audio.bleep $O $S/speech.aiff 'ranges=0.5-1.0; 2-2.4'
check "bleep video"        t audio.bleep $O $S/clip.mov 'ranges=1-2'
check "mono"               t audio.channels $O $S/clip.mov to=mono
check "compress video 50%" t media.compress $O $S/clip.mov percent=50
check "compress audio 1MB" t media.compress $O $S/speech.aiff mode=target target_mb=0.05
check "meta strip video"   t meta.strip $O $S/clip.mov
check "meta edit audio"    t meta.edit $O $O/speech.mp3 'changes={"media:title":"New Title","media:artist":"Someone"}'

# Content checks.
x() { local name=$1; shift; if eval "$@"; then pass=$((pass+1)); echo "PASS $name"; else fail=$((fail+1)); echo "FAIL $name"; fi; }
x "stripped mov has no title/location" "! $FF -hide_banner -i $O/clip-clean.mov 2>&1 | grep -Eiq 'Sample Clip|location|ISO6709'"
x "original mov had them"             "$FF -hide_banner -i $S/clip.mov 2>&1 | grep -Eiq 'Sample Clip'"
x "edited mp3 title"                  "$FF -hide_banner -i $O/speech-edited.mp3 2>&1 | grep -q 'New Title'"
x "trim duration ≈ 2s"                "$FF -hide_banner -i $O/clip-trimmed.mov 2>&1 | grep -q 'Duration: 00:00:0[12]\\.[0-9]'"
x "2x speed ≈ 2s"                     "$FF -hide_banner -i $O/clip-2x.mov 2>&1 | grep -q 'Duration: 00:00:0[12]\\.'"
x "mono has 1 channel"                "$FF -hide_banner -i $O/clip-mono.mov 2>&1 | grep -q 'mono'"
x "cropped is 320x240"                "$FF -hide_banner -i $O/clip-cropped.mov 2>&1 | grep -q '320x240'"
x "compressed smaller"                "(( \$(stat -f%z $O/clip-compressed.mov) < \$(stat -f%z $S/clip.mov) ))"
finish "$O"
