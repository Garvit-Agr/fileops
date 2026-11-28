#!/bin/zsh
# Archive create/extract/repack through the dev CLI, including path-traversal protection.
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
swift build --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=$PWD/.build/debug/fileops-cli; O=Tests/out/archives
rm -rf -- "$O"; mkdir -p "$O/src/Photos/nested"
cp Tests/samples/photo.jpg Tests/samples/logo.png "$O/src/Photos/"; echo "hello" > "$O/src/Photos/nested/note.txt"
pass=0; fail=0
ok() { local name=$1; shift; if eval "$@" >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS $name"; else fail=$((fail+1)); echo "FAIL $name"; fi; }
ok "create zip"     "$CLI tool archive.create $O $O/src/Photos format=zip | grep -q '^OK' && unzip -tq $O/Photos.zip"
ok "create tar.gz"  "$CLI tool archive.create $O $O/src/Photos format=tgz | grep -q '^OK' && tar -tzf $O/Photos.tar.gz | grep -q nested/note.txt"
ok "create gz"      "$CLI tool archive.create $O $O/src/Photos/nested/note.txt format=gz | grep -q '^OK' && [[ \$(gunzip -c $O/note.txt.gz) == hello ]]"
mkdir -p $O/x1 $O/x2 $O/x3
ok "extract zip, identical" "$CLI convert extract $O/x1 $O/Photos.zip | grep -q '^OK' && diff -r $O/src/Photos $O/x1/Photos"
ok "zip→tar.gz repack"      "$CLI convert tgz $O/x2 $O/Photos.zip | grep -q '^OK' && $CLI convert extract $O/x2 $O/x2/Photos.tar.gz | grep -q '^OK' && diff -r $O/src/Photos $O/x2/Photos"
(cd $O/src && tar -cjf ../bundle.tar.bz2 Photos)
ok "extract tar.bz2 (system tar)" "$CLI convert extract $O/x3 $O/bundle.tar.bz2 | grep -q '^OK' && diff -r $O/src/Photos $O/x3/bundle/Photos"
python3 - "$O/evil.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("../escaped.txt", "bad"); z.writestr("/tmp/fileops-abs-escape.txt", "bad"); z.writestr("ok/inside.txt", "fine")
PY
mkdir -p $O/x4
ok "zip-slip blocked"       "$CLI convert extract $O/x4 $O/evil.zip | grep -q '^OK' && [[ ! -e $O/escaped.txt && ! -e $O/x4/escaped.txt && ! -e /tmp/fileops-abs-escape.txt ]] && [[ -f $O/x4/evil/ok/inside.txt ]]"
finish "$O"
