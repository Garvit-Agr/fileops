#!/bin/zsh
# Documents, spreadsheets, subtitles and Office metadata through the dev CLI.
set -u
cd "${0:A:h}/.."
source scripts/ensure_samples.sh
swift build --product fileops-cli >/dev/null 2>&1 || { echo "build failed"; exit 1; }
CLI=$PWD/.build/debug/fileops-cli
S=Tests/samples/docs; O=Tests/out/docs
mkdir -p $S; rm -rf -- "$O"; mkdir -p "$O"

# --- inputs -------------------------------------------------------------
cat > $S/notes.md <<'MD'
# Project Notes

Some **bold** text, some *italic* text and `inline code`, plus a [link](https://example.com).

## Tasks

- Write the converter
- Test every format
- Ship it

1. First
2. Second

> A quoted line.

| Name | Score |
| --- | --- |
| Ana | 91 |
| Ben | 78 |

```
let x = 42
```
MD
cat > $S/page.html <<'HTML'
<!DOCTYPE html><html><head><title>Web Page</title><script>alert(1)</script></head>
<body><h1>Hello &amp; welcome</h1><p>A paragraph with <b>bold</b> and <a href="https://example.com">a link</a>.<br>
New line&nbsp;here.</p><ul><li>One</li><li>Two</li></ul>
<img src="https://example.com/tracker.png"><table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table></body></html>
HTML
textutil -convert rtf -output $S/letter.rtf $S/page.html 2>/dev/null
textutil -convert docx -output $S/letter.docx $S/page.html 2>/dev/null
textutil -convert odt -output $S/letter.odt $S/page.html 2>/dev/null
printf 'Region,Q2,Q3,Note\nNorth,1200,1350,"has, comma"\nSouth,980,1105,"has ""quotes"""\nWest,1530,1610,007\n' > $S/data.csv
printf '1\n00:00:01,000 --> 00:00:03,500\nHello there.\n\n2\n00:00:04,000 --> 00:00:06,250\nSecond line\nwith two rows.\n' > $S/subs.srt

pass=0; fail=0
ok() { local name=$1; shift; if eval "$@" >/dev/null 2>&1; then pass=$((pass+1)); echo "PASS $name"; else fail=$((fail+1)); echo "FAIL $name"; fi; }
conv() { $CLI convert $2 $O $1 | grep -q '^OK'; }

for f in docx pdf html txt epub rtf odt; do ok "md→$f" conv $S/notes.md $f; done
for f in docx pdf md txt epub; do ok "html→$f" conv $S/page.html $f; done
for f in docx pdf md txt epub html odt; do ok "rtf→$f" conv $S/letter.rtf $f; done
for f in pdf md odt rtf txt; do ok "docx→$f" conv $S/letter.docx $f; done
for f in docx pdf md; do ok "odt→$f" conv $S/letter.odt $f; done
ok "epub→docx (round trip)" conv $O/notes.epub docx
ok "epub→md"                conv $O/notes.epub md
for f in xlsx ods tsv pdf html; do ok "csv→$f" conv $S/data.csv $f; done
ok "xlsx→csv"  conv $O/data.xlsx csv
ok "ods→xlsx"  conv $O/data.ods xlsx
ok "srt→vtt"   conv $S/subs.srt vtt
ok "vtt→srt"   conv $O/subs.vtt srt
ok "srt→txt"   conv $S/subs.srt txt

# --- content checks -----------------------------------------------------
ok "md→docx keeps structure (textutil)" "textutil -convert txt -stdout $O/notes.docx | grep -q 'Test every format' && textutil -convert txt -stdout $O/notes.docx | grep -q 'Ana'"
ok "md→html has table + list"           "grep -q '<td>Ana</td>' $O/notes.html && grep -q '<li>Ship it</li>' $O/notes.html"
ok "html→md: heading, bold, link"       "grep -q '^# Hello & welcome' $O/page.md && grep -q '\*\*bold\*\*' $O/page.md && grep -q '(https://example.com)' $O/page.md"
ok "html: script dropped"               "! grep -q 'alert' $O/page.md"
ok "html: remote image not embedded"    "! grep -q 'tracker' $O/page.md"
ok "md→pdf has text"                    "swift -e 'import PDFKit; print(PDFDocument(url: URL(fileURLWithPath: \"$O/notes.pdf\"))!.string!)' | grep -q 'Write the converter'"
ok "epub round trip keeps tasks"        "grep -q 'Ship it' '$O/notes 2.md' || grep -rq 'Ship it' $O/*.md"
ok "csv→xlsx numbers + text"            "unzip -p $O/data.xlsx xl/worksheets/sheet1.xml | grep -q '<v>1350</v>' && unzip -p $O/data.xlsx xl/worksheets/sheet1.xml | grep -q '>007<'"
ok "xlsx→csv round trip exact"          "diff <(tr -d '\r' < $S/data.csv) <(tr -d '\r' < '$O/data 2.csv' 2>/dev/null || tr -d '\r' < $O/data.csv)"
ok "ods round trip"                     "unzip -p '$O/data 2.xlsx' xl/worksheets/sheet1.xml | grep -q 'has, comma'"
ok "vtt timing"                         "grep -q '00:00:04.000 --> 00:00:06.250' $O/subs.vtt && head -1 $O/subs.vtt | grep -q WEBVTT"
ok "srt round trip"                     "diff <(grep -- '-->' $S/subs.srt) <(grep -- '-->' $O/subs.srt)"

# Office metadata
ok "docx meta strip" "$CLI tool meta.strip $O $O/notes.docx | grep -q '^OK' && unzip -p $O/notes-clean.docx docProps/core.xml | grep -vq 'dc:title' && textutil -convert txt -stdout $O/notes-clean.docx | grep -q 'Ship it'"
ok "docx meta edit"  "$CLI tool meta.edit $O $O/notes.docx 'changes={\"core:dc:creator\":\"Someone Else\"}' | grep -q '^OK' && unzip -p $O/notes-edited.docx docProps/core.xml | grep -q 'Someone Else'"
ok "odt meta strip"  "$CLI tool meta.strip $O $S/letter.odt | grep -q '^OK' && [[ \$(unzip -Z1 $O/letter-clean.odt | head -1) == mimetype ]]"
finish "$O"
