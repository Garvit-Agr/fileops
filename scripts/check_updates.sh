#!/bin/zsh
# Check for Updates: compares the libraries inside FileOps' ffmpeg helper (scripts/vendor-packages.txt)
# with their latest upstream releases and upgrades the ones you pick.
#
#   scripts/check_updates.sh                         list old → new and ask (ignore / some / all)
#   scripts/check_updates.sh --apply [--yes] name=version …   upgrade exactly these, no questions with --yes
#
# The app's "Check for Updates…" window runs the second form in the background (through its updater
# XPC service) and shows the progress this script writes to vendor/update-status.txt.
#
# Afterwards nothing is left behind: sources, build folders, the Swift compile cache (.build), the staging
# and backup folders and the logs are all deleted. Only after a failure, vendor/update.log stays until
# the result has been shown in the app (which takes it over) or the next upgrade starts.
#
# How an upgrade stays safe: the new helper is downloaded and built in vendor/.staging and tested there.
# Until that passes, nothing FileOps uses is touched and the app keeps running. Only then are the files
# swapped, the app rebuilt and checked again; if that last part fails, the previous versions go back.
set -u
cd "${0:A:h}/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
M=scripts/vendor-packages.txt
STAGE=vendor/.staging; B=vendor/.update-backup; PIDFILE=vendor/update.pid; LOG=vendor/build.log
export FILEOPS_KEEP_BUILD=1   # the steps below share one compile cache; tidy() deletes it at the end
tidy() { rm -rf -- $STAGE $B .build $LOG; rm -f $PIDFILE; }
BUILT=$PWD/build/FileOps.app
INSTALLED=${FILEOPS_INSTALLED_APP:-$BUILT}   # the copy you actually run (e.g. in /Applications), if not build/
UA="fileops-dev-update-check"   # generic client name; nothing about you or your Mac is sent

status() {   # state fraction message; state: run (can be cancelled) | swap | ok | fail
  echo "== $3"
  if [[ -n ${FILEOPS_STATUS_FILE:-} ]]; then
    print -r -- "$1|$2|$3" > "$FILEOPS_STATUS_FILE.tmp" && mv -f "$FILEOPS_STATUS_FILE.tmp" "$FILEOPS_STATUS_FILE"
  fi
}

newer() { [[ $1 != $2 && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1) == $2 ]]; }   # is $2 newer than $1?

latest_of() {   # index-url pattern → newest stable version listed there
  local re=${2//@V@/([0-9]+(\\.[0-9]+)+)}
  local pre=${2%%@V@*} post=${2#*@V@}
  curl -fsSL --max-time 20 -A "$UA" "$1" 2>/dev/null | grep -oE "$re" | sed -E "s#^$pre##; s#$post\$##" | sort -uV | tail -1
}

APPLY=0; YES=0
[[ ${1:-} == --apply ]] && { APPLY=1; shift; }
[[ ${1:-} == --yes ]] && { YES=1; shift; }

typeset -a NAME CUR URL NEW
while IFS='|' read -r name ver url index pat; do
  [[ -z $name || $name == \#* ]] && continue
  NAME+=$name; CUR+=$ver; URL+=$url
  (( APPLY )) && NEW+=("") || NEW+=$(latest_of "$index" "$pat")
done < $M

typeset -A TARGET
if (( APPLY )); then
  for arg in "$@"; do   # only names from the manifest and plain version numbers are accepted
    n=${arg%%=*} v=${arg#*=}
    if (( ${NAME[(Ie)$n]} )) && [[ $v =~ '^[0-9]+(\.[0-9]+)+$' ]]; then TARGET[$n]=$v
    else echo "  ignoring '$arg'"; fi
  done
  (( ${#TARGET} )) || { status fail 0 "Nothing to upgrade."; exit 0; }
else

echo "Installed → latest available"
typeset -a OUTDATED
typeset n c l note
for i in {1..$#NAME}; do
  n=$NAME[i] c=$CUR[i] l=$NEW[i]
  if [[ -z $l ]]; then note="couldn't check (offline, or the release page changed)"
  elif newer $c $l; then
    OUTDATED+=$i; note="→ $l"
    [[ ${c%%.*} != ${l%%.*} ]] && note+="   (major version: more likely to need build changes)"
  else note="up to date"; fi
  printf '  %s %-10s %-8s %s\n' "$( (( ${OUTDATED[(Ie)$i]} )) && printf '%2d)' $#OUTDATED || printf '   ')" $n $c "$note"
done
(( $#OUTDATED )) || { echo "Everything is up to date."; exit 0; }

echo
read "ans?[a] upgrade all   [s] select some   [i] ignore for now (default): "
typeset -a PICK
case ${ans:l} in
  a|all) PICK=($OUTDATED) ;;
  s|select)
    read "nums?Numbers to upgrade, separated by spaces (e.g. 1 3): "
    for k in ${=nums}; do
      [[ $k == <-> ]] && (( k >= 1 && k <= $#OUTDATED )) && PICK+=$OUTDATED[k] || echo "  skipping '$k' (not on the list)"
    done ;;
  *) echo "Ignored. Nothing changed."; exit 0 ;;
esac
PICK=(${(u)PICK})
(( $#PICK )) || { echo "Nothing selected. Nothing changed."; exit 0; }

for i in $PICK; do TARGET[$NAME[i]]=$NEW[i]; done
fi

# One upgrade at a time.
if [[ -f $PIDFILE ]] && other=$(<$PIDFILE) && [[ $other == <-> && $other != $$ ]] && kill -0 $other 2>/dev/null; then
  echo "Another upgrade is already running (process $other)."; exit 1
fi
mkdir -p vendor; print $$ > $PIDFILE

bundle() { scripts/bundle.sh > /dev/null 2>&1; }
install_app() {   # copy the fresh build over the copy you run, when that isn't build/FileOps.app itself
  [[ $INSTALLED == $BUILT ]] && return 0
  [[ $INSTALLED == */FileOps.app && $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALLED/Contents/Info.plist" 2>/dev/null) == local.fileops.FileOps ]] || return 0
  rm -rf -- "$INSTALLED" && ditto "$BUILT" "$INSTALLED"
}
put_back() {   # previous helper, licences and versions from the backup
  cp $B/${M:t} $M
  rm -rf -- vendor/out vendor/licenses
  mv $B/out vendor/out; mv $B/licenses vendor/licenses; mv $B/sha256.txt vendor/ 2>/dev/null
  rm -rf -- $B
}
# Leftovers of an upgrade that was cut off (power loss, force quit): undo it before starting again.
if [[ -d $B/out ]]; then
  echo "An earlier upgrade was interrupted; putting the previous versions back first."
  put_back; bundle; install_app
fi
rm -rf -- $STAGE $B $LOG
# Leftovers of an earlier failed run (when the app starts us, our own output is vendor/update.log).
[[ -n ${FILEOPS_STATUS_FILE:-} ]] || rm -f vendor/update-status.txt vendor/update.log

# Make sure each chosen release really has a downloadable tarball, and add up what will be fetched:
# the chosen libraries plus ffmpeg, which is rebuilt to link them in (unchanged libraries are reused).
status run 0.01 "Checking the downloads"
total=0
for i in {1..$#NAME}; do
  [[ -n ${TARGET[$NAME[i]]:-} ]] || { (( ! YES )) && [[ $NAME[i] == ffmpeg ]]; } || continue   # only what will be fetched
  v=${TARGET[$NAME[i]]:-$CUR[i]}; u=${URL[i]//\{v\}/$v}
  len=$(curl -fsSIL --max-time 60 -A "$UA" "$u" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="content-length:"{l=$2} END{print l+0}')
  if [[ -n ${TARGET[$NAME[i]]:-} && $len -eq 0 ]] && ! curl -fsSIL --max-time 60 -A "$UA" -o /dev/null "$u"; then
    echo "  $NAME[i] $v: no download found at $u, leaving it at $CUR[i]"; unset "TARGET[$NAME[i]]"
  fi
  [[ -n ${TARGET[$NAME[i]]:-} || $NAME[i] == ffmpeg ]] && (( total += len ))
done
(( ${#TARGET} )) || { tidy; status fail 0 "None of the chosen versions has a download yet. Nothing changed."; exit 0; }
WHAT=$(for n v in ${(kv)TARGET}; do printf '%s %s, ' $n $v; done); WHAT=${WHAT%, }

echo
echo "Upgrading: $WHAT"
if (( ! YES )); then
  printf 'This downloads about %d MB of source code, uses up to 1 GB of temporary space (deleted afterwards)\nand takes a few minutes. ' $(( (total + 999999) / 1000000 ))
  read "go?Continue? [y/N] "
  [[ ${go:l} == y* ]] || { tidy; echo "Cancelled. Nothing changed."; exit 0; }
fi

# ---- Stage 1: download, build and test in vendor/.staging. FileOps keeps running, nothing is replaced.
stop() {   # message: give up before anything was replaced
  trap - TERM INT HUP
  tidy
  status fail 0 "$1 Nothing was changed."
  exit 1
}
trap 'stop "The upgrade was cancelled."' TERM INT HUP

mkdir -p $STAGE
# Start from the libraries built last time, so only what changed is downloaded and compiled.
cp -R vendor/out $STAGE/out; cp -R vendor/licenses $STAGE/licenses; cp vendor/sha256.txt $STAGE/ 2>/dev/null
cp $M $STAGE/${M:t}
for n v in ${(kv)TARGET}; do
  awk -F'|' -v OFS='|' -v n=$n -v v=$v '$1==n{$2=v} {print}' $STAGE/${M:t} > $STAGE/m.tmp && mv $STAGE/m.tmp $STAGE/${M:t}
done
if ! VENDOR_DIR=$PWD/$STAGE MANIFEST=$PWD/$STAGE/${M:t} scripts/build_vendor.sh > $LOG 2>&1; then
  echo "---- last lines of the build log"; tail -60 $LOG
  step=$(grep '^== ' $LOG | tail -1 | sed 's/^== //')
  stop "The upgrade failed at this step: ${step:-start}."
fi
status run 0.84 "Testing audio and video conversions with the new helper"
FILEOPS_FFMPEG=$PWD/$STAGE/out/bin/ffmpeg FILEOPS_CLI_CONFIG=release scripts/test_media.sh > $STAGE/test.log 2>&1 || {
  cat $STAGE/test.log
  stop "The new helper failed $(grep -c '^FAIL' $STAGE/test.log) of the audio/video tests."
}
tail -1 $STAGE/test.log

# ---- Stage 2: swap the files in and rebuild the app. Short, and not interruptible.
trap '' TERM INT HUP
undo() {
  echo "!! $1"
  put_back; bundle; install_app
  tidy
  status fail 0 "$1 The previous versions were put back."
  (( WAS_RUNNING )) && open "$INSTALLED" --args --update-finished
  exit 1
}
status swap 0.90 "Installing: FileOps closes for a moment and reopens by itself"
mkdir -p $B
cp $M $B/; mv vendor/out $B/out; mv vendor/licenses $B/licenses; mv vendor/sha256.txt $B/ 2>/dev/null
mv $STAGE/out vendor/out; mv $STAGE/licenses vendor/licenses; mv $STAGE/sha256.txt vendor/
cp $STAGE/${M:t} $M
pgrep -x FileOps >/dev/null && WAS_RUNNING=1 || WAS_RUNNING=0
pkill -x FileOps; sleep 1   # the app bundle is rebuilt in place
bundle || undo "Rebuilding the app failed."
status swap 0.95 "Checking that FileOps still makes no network connections"
scripts/offline_check.sh | tail -1; (( ${pipestatus[1]} == 0 )) || undo "The offline check failed."
install_app

tidy; rm -f vendor/update.log(N)
status ok 1 "Updated: $WHAT."
(( WAS_RUNNING )) && open "$INSTALLED" --args --update-finished
echo "The version change is in $M (git diff shows it)."
