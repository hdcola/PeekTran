#!/bin/bash
# Makes the EPUB samples in Tests/PeekTranCoreTests/Fixtures/Epub/ with pandoc (a real EPUB writer), not hand-written XML:
#   pandoc-book.epub   EPUB 3: two chapters, a picture, a cover, footnotes, links, a table, a list, a table of contents (nav + NCX)
#   pandoc-book2.epub  EPUB 2: XHTML 1.1 with a DOCTYPE (and `&nbsp;`) and an NCX
# Needs: pandoc, python3 (for the small PNG).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../Tests/PeekTranCoreTests/Fixtures/Epub"
work="$(mktemp -d)"
mkdir -p "$out"
python3 -I - "$work/figure.png" <<'PY'
import struct, sys, zlib
def chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
rows = b"".join(b"\x00" + b"\x20\x80\xd0" * 8 for _ in range(8))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
cat > "$work/book.md" <<'MD'
---
title: A Small Book
author: Jane Doe
lang: en
---

# The First Chapter

The journey began on a quiet morning. The *old captain* looked at the sea.[^1]

See [the project page](https://example.com/project) for details.

![A blue square](figure.png)

1. Pack the bags
2. Check the map

# The Second Chapter

| Place | Weather |
|-------|---------|
| North | Cold and windy |
| South | Warm and sunny |

She said: "It is time to go home."

[^1]: The sea was calm that day.
MD
cd "$work"
pandoc book.md -o "$out/pandoc-book.epub" --toc --epub-cover-image=figure.png --split-level=1
pandoc book.md -t epub2 -o "$out/pandoc-book2.epub" --toc --split-level=1
