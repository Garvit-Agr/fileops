#!/bin/zsh
# PDF conversions and tools through the dev CLI, with content checks.
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
swift build --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=.build/debug/fileops-cli
S=Tests/samples; O=Tests/out/pdf
[[ -f $S/report.pdf ]] || swift scripts/make_pdf_sample.swift $S >/dev/null
rm -rf -- "$O"; mkdir -p "$O"
pass=0; fail=0
ok() { local name=$1; shift; if eval "$@" >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS $name"; else fail=$((fail+1)); echo "FAIL $name"; fi; }
# Text of a PDF via PDFKit (textutil can't read PDFs), using a tiny inline Swift script.
pdftext() { swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.string ?? "")' "$1" 2>/dev/null; }
pages() { swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.pageCount ?? -1)' "$1" 2>/dev/null; }

for f in txt md html docx epub pptx xlsx jpg png svg pdfa; do ok "pdf→$f" "$CLI convert $f $O $S/report.pdf | grep -q '^OK'"; done
ok "txt has body text"        "grep -q 'Revenue grew steadily' $O/report.txt"
ok "md has headings + table"  "grep -q '^## Highlights' $O/report.md && grep -q '| North | 1200 | 1350 |' $O/report.md"
ok "docx readable by macOS"   "textutil -convert txt -stdout $O/report.docx | grep -q 'Customer satisfaction'"
ok "xlsx numbers numeric"     "unzip -p $O/report.xlsx xl/worksheets/sheet1.xml | grep -q '<v>1350</v>'"
ok "epub mimetype first"      "[[ \$(unzip -Z1 $O/report.epub | head -1) == mimetype ]]"
ok "pptx has 2 slides"        "[[ \$(unzip -Z1 $O/report.pptx | grep -c 'slides/slide[0-9]*.xml\$') == 2 ]]"
ok "png pages folder"         "[[ \$(ls '$O/report pages' | wc -l) -eq 2 ]]"
ok "pdfa has PDF/A id + intent" "grep -aq 'pdfaid:part>2' $O/report-PDFA.pdf && grep -aq 'GTS_PDFA1' $O/report-PDFA.pdf && [[ \$(pages $O/report-PDFA.pdf) == 2 ]]"

ok "merge"        "$CLI tool pdf.merge $O $S/report.pdf $S/report.pdf $S/photo.jpg | grep -q '^OK' && [[ \$(pages '$O/report merged.pdf') == 5 ]]"
ok "split each"   "$CLI tool pdf.split $O $S/report.pdf | grep -q '^OK' && [[ \$(ls '$O/report split' | wc -l) -eq 2 ]]"
ok "organize"     "$CLI tool pdf.pages $O $S/report.pdf order=2,1 rotate=1:90 | grep -q '^OK' && pdftext $O/report-organized.pdf | head -1 | grep -q Appendix"
ok "compress"     "$CLI tool pdf.compress $O $S/report.pdf mode=target target_mb=0.1 | grep -q '^OK' && (( \$(stat -f%z $O/report-compressed.pdf) < \$(stat -f%z $S/report.pdf) ))"
ok "redact terms" "$CLI tool pdf.redact $O $S/report.pdf 'terms=1234 5678 9012, Sample Person' | grep -q '^OK'"
ok "redacted text gone (text layer)" "! pdftext $O/report-redacted.pdf | grep -Eq '1234|Sample Person'"
ok "redacted text gone (raw bytes)"  "! grep -aq '1234 5678' $O/report-redacted.pdf"
ok "rest still searchable (OCR)"     "pdftext $O/report-redacted.pdf | grep -q 'quick brown fox'"
ok "unredacted page keeps real text" "pdftext $O/report-redacted.pdf | grep -q 'Revenue grew steadily'"
ok "meta strip"   "$CLI tool meta.strip $O $S/report.pdf | grep -q '^OK' && ! grep -aq 'Sample Author' $O/report-clean.pdf"
ok "meta edit"    "$CLI tool meta.edit $O $S/report.pdf 'changes={\"pdf:Author\":\"New Author\",\"pdf:Keywords\":null}' | grep -q '^OK' && $CLI tool meta.view $O $O/report-edited.pdf && grep -q 'New Author' $O/report-edited-metadata.txt"
finish "$O"
