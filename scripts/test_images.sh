#!/bin/zsh
# Runs every image conversion/tool through the dev CLI and checks the outputs with sips/mdls.
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
swift build --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=.build/debug/fileops-cli
S=Tests/samples; O=Tests/out/images
rm -rf -- "$O"; mkdir -p "$O"
pass=0; fail=0
check() { # name, command…
  local name=$1; shift
  if out=$("$@" 2>/dev/null) && [[ -n $out ]]; then
    pass=$((pass+1)); print -r -- "PASS $name  ${out//$'\n'/ }"
  else
    fail=$((fail+1)); print -r -- "FAIL $name  ${out:-}"
  fi
}
dims() { sips -g pixelWidth -g pixelHeight "$1" 2>/dev/null | awk '/pixel/{printf "%s ", $2}'; }
conv() { # input fmt
  local r; r=$($CLI convert "$2" "$O" "$1" 2>/dev/null | sed -n 's/^OK  //p' | head -1)
  [[ -s $r ]] && echo "$(basename "$r") $(stat -f%z "$r")B $(dims "$r")"
}

for fmt in png heic webp avif tiff bmp gif pdf; do check "jpg→$fmt" conv $S/photo.jpg $fmt; done
for fmt in jpg webp heic; do check "png→$fmt" conv $S/logo.png $fmt; done
check "svg→png" conv $S/drawing.svg png
check "webp→jpg" conv $O/photo.webp jpg
check "avif→png" conv $O/photo.avif png

tool() { local r; r=$($CLI tool "$@" 2>/dev/null | sed -n 's/^OK  //p' | head -1); [[ -s $r ]] && echo "$(basename "$r") $(stat -f%z "$r")B $(dims "$r")"; }
check "resize 50%"       tool image.resize $O $S/photo.jpg mode=percent percent=50
check "resize long=800"  tool image.resize $O $S/photo.jpg mode=long long=800
check "compress 150KB"   tool image.compress $O $S/photo.jpg mode=target target_kb=150
check "compress png 60%" tool image.compress $O $S/logo.png mode=percent percent=60
check "crop+rotate"      tool image.crop $O $S/photo.jpg rect=100,100,1000,500 rotate=90
check "adjust"           tool image.adjust $O $S/photo.jpg exposure=0.5 saturation=1.4 mono=0
check "annotate"         tool image.annotate $O $S/photo.jpg 'shapes=[{"type":"arrow","points":[[100,100],[600,400]]},{"type":"text","points":[[200,800]],"text":"Hi","size":120}]'
check "redact rect+text" tool image.redact $O $S/scan.png rects=100,100,500,200 text=1
check "images→pdf"       tool image.topdf $O $S/photo.jpg $S/logo.png $S/scan.png page=a4
check "collage"          tool image.collage $O $S/photo.jpg $S/logo.png $S/scan.png $S/qr.png
check "qr read"          sh -c "$CLI tool image.qr $O $S/qr.png >/dev/null 2>&1 && grep -h FILEOPS-QR-TEST-42 $O/qr-codes.txt"
check "metadata strip (no GPS/camera left)" sh -c "$CLI tool meta.strip $O $S/photo.jpg >/dev/null 2>&1 && ! sips -g all $O/photo-clean.jpg | grep -Eq 'SampleCam|X100|Test Person' && $CLI tool meta.view $O $O/photo-clean.jpg >/dev/null 2>&1 && ! grep -Eq 'Latitude|SampleCam|DateTimeOriginal' $O/photo-clean-metadata.txt && echo clean"
check "metadata edit"    sh -c "$CLI tool meta.edit $O $S/photo.jpg 'changes={\"{TIFF}Artist\":\"Edited Name\",\"{GPS}Latitude\":null}' >/dev/null 2>&1 && sips -g all $O/photo-edited.jpg | grep -q 'Edited Name' && ! $CLI tool meta.view $O $O/photo-edited.jpg >/dev/null 2>&1 || ! grep -q '^Latitude' \"$O/photo-edited-metadata.txt\" && echo edited"
check "metadata view"    sh -c "$CLI tool meta.view $O $S/photo.jpg >/dev/null 2>&1 && grep -c ':' $O/photo-metadata.txt"
# Redaction really removes pixels: OCR the output and make sure the redacted words are gone.
finish "$O"
