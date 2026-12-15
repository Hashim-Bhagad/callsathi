#!/usr/bin/env bash
# Requires PptxGenJS 4, the pptx skill, Python with Playwright Chromium,
# Pillow, python-pptx, fonttools[woff], lxml, defusedxml and system LibreOffice/Poppler.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PPTX_SKILL:=$HOME/.agents/skills/pptx}" "${PYTHON:=python3}"
mkdir -p .work slides
export PPTX_SKILL PYTHONDONTWRITEBYTECODE=1 TMPDIR=$PWD/.work
if [[ "${1:-}" != '--reuse-art' ]]; then "$PYTHON" src/assets.py; fi
"$PYTHON" src/fonts.py
export FONTCONFIG_FILE=$PWD/.work/fonts.conf
name=CallSathi-daemon-v3
node src/build_deck.js
"$PYTHON" src/fonts.py "$name.pptx"
"$PYTHON" "$PPTX_SKILL/scripts/office/validate.py" "$name.pptx" --original ../v2/CallSathi-daemon-v2.pptx
"$PYTHON" src/check.py
"$PYTHON" "$PPTX_SKILL/scripts/slide_text.py" "$name.pptx" > .work/extracted.md
"$PYTHON" "$PPTX_SKILL/scripts/office/soffice.py" --headless --convert-to pdf "$name.pptx"
pdftoppm -png -r 144 -W 1920 -H 1080 "$name.pdf" slides/slide
pdffonts "$name.pdf"
