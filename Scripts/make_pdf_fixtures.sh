#!/bin/bash
# Makes the PDFs used by the document translation tests (Tests/PeekTranCoreTests/Fixtures/PDF) with real tools,
# not by hand-writing PDF syntax:
#   chrome-paper.pdf    Google Chrome (Skia): headings, justified paragraphs, a list, two columns, running header/footer
#   chrome-chinese.pdf  Google Chrome: Chinese text set in two fonts, first-line indent
#   cups-text.pdf       CUPS texttopdf: a plain text file
#   cups-scan.pdf       CUPS imagetopdf: a picture of a page of text, no text layer (a scan)
#   quartz-*.pdf        macOS Core Graphics: see make_pdf_fixtures.swift
# The fixtures are committed; run this only to change them.
set -euo pipefail
OUT="${1:?usage: make_pdf_fixtures.sh <output folder>}"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
WORK="$(mktemp -d)"
mkdir -p "$OUT"

python3 - "$WORK" <<'PY'
import random, sys
random.seed(3)
words = "the system translates documents by extracting text from each page and rebuilding paragraphs so that a reader can follow the argument without the original layout".split()
def para(n):
    s = " ".join(random.choice(words) for _ in range(n)); return s[0].upper() + s[1:] + "."
out = ["<html><head><meta charset=utf-8><title>Reading Order Study</title><style>body{font-family:Times;font-size:12pt;line-height:1.3} p{margin:0 0 10pt 0;text-align:justify} h1{font-size:20pt} h2{font-size:15pt}</style></head><body><h1>A Study of Reading Order</h1><p><i>Jane Doe, John Roe</i></p><h2>1. Introduction</h2>"]
for i in range(6): out.append("<p>" + " ".join(para(22) for _ in range(3)) + "</p>")
out.append("<h2>2. Method</h2><ul><li>First item of the list, which is a little longer than one line of text so that it wraps around onto a second line here.</li><li>Second item</li></ul>")
for i in range(8): out.append("<p>" + " ".join(para(22) for _ in range(3)) + "</p>")
out.append("<div style='column-count:2;column-gap:24pt'>")
for i in range(8): out.append("<p>" + " ".join(para(22) for _ in range(3)) + "</p>")
out.append("</div><p>See https://example.com/paper for details. E-mail: a@b.org</p></body></html>")
open(sys.argv[1] + "/paper.html", "w").write("\n".join(out))
PY
cat > "$WORK/chinese.html" <<'HTML'
<html><head><meta charset=utf-8><title>文档</title><style>body{font-family:"PingFang SC";font-size:12pt;line-height:1.6}p{margin:0 0 10pt;text-indent:2em}</style></head><body><h1>机器翻译简介</h1>
<p>机器翻译是利用计算机把一种自然语言转换成另一种自然语言的过程，它是计算语言学的一个重要分支，也是人工智能领域里最早被研究的问题之一。早期的系统依靠人工编写的规则，后来逐渐转向统计方法，近年来则主要使用神经网络模型。</p>
<p>与逐词替换不同，现代系统会把整个句子作为一个整体来理解，因此译文通常更加流畅自然，但在专有名词和长句结构上仍然可能出错，所以重要文件需要人工校对。</p></body></html>
HTML
cat > "$WORK/scan.html" <<'HTML'
<html><body style="font-family:Times;font-size:26px;width:600px;margin:40px"><h1>Scanned letter</h1><p>Dear Sir, this page is only a picture. There is no text inside the file, so a program that reads the text layer finds nothing at all.</p></body></html>
HTML
printf 'Quarterly report\n\nThis is a short plain text file that was turned into a PDF by the CUPS text filter. It has a few lines of ordinary prose so that the reader can find them.\n\nSecond paragraph of the file.\n' > "$WORK/text.txt"

"$CHROME" --headless=new --disable-gpu --print-to-pdf="$OUT/chrome-paper.pdf" "$WORK/paper.html" 2>/dev/null
"$CHROME" --headless=new --disable-gpu --no-pdf-header-footer --print-to-pdf="$OUT/chrome-chinese.pdf" "$WORK/chinese.html" 2>/dev/null
"$CHROME" --headless=new --disable-gpu --window-size=700,400 --screenshot="$WORK/scan.png" "$WORK/scan.html" 2>/dev/null
cupsfilter "$WORK/text.txt" > "$OUT/cups-text.pdf" 2>/dev/null
cupsfilter -m application/pdf "$WORK/scan.png" > "$OUT/cups-scan.pdf" 2>/dev/null
swift "$(dirname "$0")/make_pdf_fixtures.swift" "$OUT"
rm -rf "$WORK"
