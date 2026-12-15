"""CallSathi logo: the VoiceGuard pixel voice bars (same cells, same 2-4-3-5 columns)
with an amber pixel handset laid over them, so the mark reads as a telephone whose
body is a voice meter. Writes SVGs and PNGs into ../logo/.

Run: python build_logo.py   (needs fonttools, brotli, playwright)"""
import asyncio, pathlib
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

HERE = pathlib.Path(__file__).parent
OUT = HERE.parent / "logo"
INK, PAPER, AMBER = "#050505", "#EDEDED", "#FFB224"
BARS = [2, 4, 3, 5]            # VoiceGuard's four columns, unchanged
CW, CH, PX, PY, RX = 4, 3, 6, 4, 0.6
ROWS = 8


def cells(ox, oy, paper=PAPER):
    """Mark drawn in a 34 x 31 box whose top-left is (ox, oy)."""
    out = []
    def rect(c, r, fill, op=1):
        o = "" if op == 1 else f' opacity="{op:.2f}"'
        out.append(f'<rect x="{ox + c*PX:g}" y="{oy + (ROWS-1-r)*PY:g}" width="{CW}" height="{CH}" rx="{RX}" fill="{fill}"{o}/>')
    for i, h in enumerate(BARS):                       # the voice meter, columns 1..4
        for r in range(h):
            rect(i + 1, r, paper, min(1, 0.4 + r * 0.15))
    for c in (1, 2, 3, 4):                             # the handset: an arc across the top
        rect(c, 7, AMBER)
    for c in (0, 1, 4, 5):                             # its rounded shoulders
        rect(c, 6, AMBER)
    for c in (0, 5):                                   # and the earpiece and mouthpiece
        rect(c, 5, AMBER)
    return "".join(out)


def wordmark_path(text="CallSathi", size=20, tracking=-0.02):
    f = instantiateVariableFont(TTFont(HERE / "fonts/Geist-Variable.woff2"), {"wght": 600})
    gs, cmap, upm = f.getGlyphSet(), f.getBestCmap(), f["head"].unitsPerEm
    s, x, d = size / upm, 0.0, []
    for ch in text:
        g = cmap[ord(ch)]
        pen = SVGPathPen(gs)
        gs[g].draw(TransformPen(pen, (s, 0, 0, -s, x, 0)))
        d.append(pen.getCommands())
        x += f["hmtx"][g][0] * s + tracking * size
    return " ".join(d), x - tracking * size, f["OS/2"].sCapHeight * s


def svgs():
    mark = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40" role="img" aria-label="CallSathi">{cells(3, 4.5)}</svg>'
    icon = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48" role="img" aria-label="CallSathi">'
            f'<rect width="48" height="48" rx="10" fill="{INK}"/>{cells(7, 8.5)}</svg>')
    d, w, cap = wordmark_path(size=19)
    H, mh = 40, 31
    tx, base = 34 + 9, 4.5 + mh - (mh - cap) / 2      # cap height centred on the mark
    W = tx + w + 3
    def lock(bg, fg):
        back = f'<rect width="{W:.2f}" height="{H}" fill="{bg}"/>' if bg else ""
        return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W:.2f} {H}" role="img" aria-label="CallSathi">{back}'
                f'<g transform="translate(-3 0)">{cells(3, 4.5, fg)}</g>'
                f'<path transform="translate({tx - 3:.2f} {base:.2f})" d="{d}" fill="{fg}"/></svg>')
    return {"callsathi-mark.svg": mark, "callsathi-icon.svg": icon,
            "callsathi-lockup.svg": lock(None, PAPER), "callsathi-lockup-on-black.svg": lock(INK, PAPER)}, W / H


async def main():
    from playwright.async_api import async_playwright
    OUT.mkdir(exist_ok=True)
    files, ratio = svgs()
    for n, s in files.items():
        (OUT / n).write_text(s)
    jobs = [("callsathi-icon.svg", "callsathi-icon-1024.png", 1024, 1024, False),
            ("callsathi-icon.svg", "callsathi-icon-192.png", 192, 192, False),
            ("callsathi-mark.svg", "callsathi-mark-transparent.png", 1024, 1024, True),
            ("callsathi-lockup.svg", "callsathi-lockup-transparent.png", round(400 * ratio), 400, True),
            ("callsathi-lockup-on-black.svg", "callsathi-lockup-on-black.png", round(400 * ratio), 400, False)]
    async with async_playwright() as p:
        b = await p.chromium.launch()
        for src, dst, w, h, clear in jobs:
            pg = await b.new_page(viewport={"width": w, "height": h})
            await pg.set_content(f'<body style="margin:0;background:transparent">{files[src].replace("<svg ", f"<svg width={w} height={h} ", 1)}</body>')
            await pg.screenshot(path=str(OUT / dst), omit_background=clear)
            await pg.close()
        await b.close()

asyncio.run(main())
