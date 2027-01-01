#!/bin/bash
# Makes the Word samples in Tests/PeekTranCoreTests/Fixtures/Docx/ with real tools, not hand-written XML:
#   python-docx-contract.docx  python-docx (default template: styles, numbering, table, section break, header/footer, link, bookmark)
#   textutil-report.docx       macOS textutil (HTML -> docx)
#   pandoc-paper.docx          pandoc (Markdown -> docx: footnotes, bookmarks, links, numbered lists; only when pandoc is installed)
# Needs: python3 (a venv with python-docx is made in a temp folder), textutil; pandoc is optional.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../Tests/PeekTranCoreTests/Fixtures/Docx"
work="$(mktemp -d)"
mkdir -p "$out"
python3 -m venv "$work/venv"
"$work/venv/bin/pip" install -q python-docx
"$work/venv/bin/python" -I "$here/make_docx_fixtures.py" "$out"
cat > "$work/report.html" <<'HTML'
<html><body>
<h1>Quarterly Report</h1>
<p>Revenue grew <b>twelve percent</b> compared with the previous quarter.</p>
<ol><li>Open the ledger</li><li>Check the totals</li></ol>
<p>Read the <a href="https://example.com/notes">full notes</a> online.</p>
<table border="1"><tr><td>Region</td><td>Result</td></tr><tr><td>North</td><td>Strong growth</td></tr></table>
</body></html>
HTML
textutil -convert docx "$work/report.html" -output "$out/textutil-report.docx"
if command -v pandoc >/dev/null; then
  cat > "$work/paper.md" <<'MD'
---
title: A Short Paper
author: Jane Doe
---

# Introduction

This paper studies translation.[^1] See the [project site](https://example.com) and section [Method](#method).

1. First step of the procedure
2. Second step of the procedure

# Method {#method}

| Name | Meaning |
|------|---------|
| Alpha | The first letter |

[^1]: A footnote that explains the claim.
MD
  pandoc "$work/paper.md" -o "$out/pandoc-paper.docx"
fi
rm -rf "$work"
ls -l "$out"
