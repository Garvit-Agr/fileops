#!/bin/zsh
# PPTX rendering (own sample deck + round trip through the PDF→PPTX writer).
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
swift build --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=.build/debug/fileops-cli; S=Tests/samples; O=Tests/out/slides
[[ -f $S/report.pdf ]] || swift scripts/make_pdf_sample.swift $S >/dev/null
python3 scripts/make_pptx_sample.py $S >/dev/null
rm -rf -- "$O"; mkdir -p "$O"
pass=0; fail=0
ok() { local name=$1; shift; if eval "$@" >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS $name"; else fail=$((fail+1)); echo "FAIL $name"; fi; }
pdftext() { swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.string ?? "")' "$1" 2>/dev/null; }
pages() { swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.pageCount ?? -1)' "$1" 2>/dev/null; }
ok "pptx→pdf"            "$CLI convert pdf $O $S/deck.pptx | grep -q '^OK' && [[ \$(pages $O/deck.pdf) == 2 ]]"
ok "pdf has slide text"  "pdftext $O/deck.pdf | grep -q 'Quarterly Review' && pdftext $O/deck.pdf | grep -q '1350'"
ok "pptx→png folder"     "$CLI convert png $O $S/deck.pptx | grep -q '^OK' && [[ \$(ls '$O/deck slides' | wc -l) -eq 2 ]]"
ok "pptx→jpg"            "$CLI convert jpg $O $S/deck.pptx | grep -q '^OK'"
ok "round trip pdf→pptx→pdf" "$CLI convert pptx $O $S/report.pdf | grep -q '^OK' && $CLI convert pdf $O $O/report.pptx | grep -q '^OK' && [[ \$(pages $O/report.pdf) == 2 ]]"
finish "$O"
