#!/usr/bin/env bash
# Build the deck, validate it, convert to PDF and render slide PNGs.
set -e
cd "$(dirname "$0")"
: "${NODE_PATH:?set NODE_PATH to a node_modules folder with pptxgenjs}" "${PPTX_SKILL:?set PPTX_SKILL to the pptx skill directory}"
node build_deck.js
"${PYTHON:-python3}" "$PPTX_SKILL/scripts/office/validate.py" ../CallSathi-daemon.pptx
(cd .. && "${PYTHON:-python3}" "$PPTX_SKILL/scripts/office/soffice.py" --headless --convert-to pdf CallSathi-daemon.pptx >/dev/null)
rm -f ../slides/slide-*.png
pdftoppm -png -r 110 ../CallSathi-daemon.pdf ../slides/slide
ls ../slides
