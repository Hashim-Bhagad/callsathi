#!/usr/bin/env python3
"""Generates the README's SVG graphics into docs/images/.

Run from anywhere:  python3 docs/images/gen_assets.py
Plain Python 3, no packages. Every graphic is a dark card in the Signal
theme (BRAND.md), so it reads the same on GitHub's light and dark pages.

Numbers come from the v0.4 retrain report ("Our internal test, not final")
and the AI Hub profile of the shipped pair. Change them here, not in the SVG.
"""
from html import escape
from pathlib import Path

OUT = Path(__file__).resolve().parent

BG = "#0B0B0C"
CARD = "#151517"
LINE = "#2A2A2E"
TEXT = "#EDEDED"
MUTED = "#8E8E93"
AMBER = "#FFB224"
MINT = "#7FD1B9"
YELLOW = "#F5E663"
RED = "#FF4D4D"
SANS = "-apple-system, 'Segoe UI', Inter, Helvetica, Arial, sans-serif"
MONO = "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace"


def svg(w, h, body, title):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" '
        f'role="img" aria-label="{escape(title)}">\n'
        f"<title>{escape(title)}</title>\n"
        f'<rect width="{w}" height="{h}" rx="20" fill="{BG}"/>\n{body}</svg>\n'
    )


def t(x, y, s, size=20, fill=TEXT, weight=400, anchor="start", mono=False, spacing=0):
    fam = MONO if mono else SANS
    ls = f' letter-spacing="{spacing}"' if spacing else ""
    return (
        f'<text x="{x}" y="{y}" font-family="{fam}" font-size="{size}" fill="{fill}" '
        f'font-weight="{weight}" text-anchor="{anchor}"{ls}>{escape(str(s))}</text>\n'
    )


def rect(x, y, w, h, fill=CARD, stroke=LINE, r=14, sw=1.5, extra=""):
    st = f' stroke="{stroke}" stroke-width="{sw}"' if stroke else ""
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}"{st}{extra}/>\n'


def write(name, content):
    (OUT / name).write_text(content, encoding="utf-8")
    print("wrote", name)


# ---------------------------------------------------------------- stats strip
def stats():
    tiles = [
        ("100 / 100", "user stories built", "from docs/SPEC.md", AMBER),
        ("21", "features across the call", "before, during, after", MINT),
        ("461 M", "weights in VoiceGuard Pair", "two detectors, one score", YELLOW),
        ("0.09%", "error on clean audio", "v0.4, down from 0.36%", MINT),
        ("73 ms", "per 4 s of voice on the NPU", "vs 376 ms on the CPU *", AMBER),
    ]
    w, h, gap, pad = 1280, 190, 16, 24
    tw = (w - 2 * pad - gap * (len(tiles) - 1)) / len(tiles)
    b = ""
    for i, (big, label, sub, col) in enumerate(tiles):
        x = pad + i * (tw + gap)
        b += rect(x, 24, tw, 118)
        b += f'<rect x="{x}" y="24" width="5" height="118" rx="2.5" fill="{col}"/>\n'
        b += t(x + 24, 80, big, 38, col, 700)
        b += t(x + 24, 108, label, 15, TEXT, 600)
        b += t(x + 24, 128, sub, 13, MUTED)
    b += t(pad, 172, "* Measured on a Qualcomm AI Hub hosted Snapdragon 8 Elite Extreme Gen 6 (the iQOO 16 chip), not yet on a real iQOO 16. Our internal test, not final.", 12.5, MUTED)
    write("stats.svg", svg(w, h, b, "CallSathi at a glance"))


# ------------------------------------------------------------------ call flow
def flow():
    cols = [
        ("BEFORE THE CALL", "It rings", AMBER, [
            "Caller brief in under 300 ms",
            "Knows numbers you never saved",
            "Private people are skipped",
            "Missed calls ranked by what's pending",
            "New inquiries and today's call-backs",
        ]),
        ("DURING THE CALL", "You talk", RED, [
            "VoiceGuard checks the voice on the phone",
            "Scam-talk check with quoted reasons",
            "Looks real / Be careful / Likely scam",
            "Live check: repeat 4 digits and a colour",
            "OTP shield and Emergency contact",
            "Price chips and rate-change alerts",
            "Pitch mode and Quick answer",
        ]),
        ("AFTER THE CALL", "It's remembered", MINT, [
            "Speaker-separated transcript and summary",
            "Promises both ways, Tasks and Calendar",
            "Ask your calls, with sources",
            "Compare quotes from suppliers",
            "Slack vs call mismatch check",
            "WhatsApp recap, Notes, Proof clips",
            "Home screen widget",
        ]),
    ]
    w, h, pad, gap = 1280, 540, 24, 20
    cw = (w - 2 * pad - 2 * gap) / 3
    b = t(pad, 48, "One phone call, three moments", 26, TEXT, 700)
    b += t(pad, 74, "Everything below ships in the app. Memory stays on your phone, encrypted.", 15, MUTED)
    for i, (head, sub, col, items) in enumerate(cols):
        x = pad + i * (cw + gap)
        y = 96
        b += rect(x, y, cw, 420)
        b += f'<rect x="{x}" y="{y}" width="{cw}" height="6" rx="3" fill="{col}"/>\n'
        b += t(x + 24, y + 48, head, 13, col, 700, mono=True, spacing=2)
        b += t(x + 24, y + 82, sub, 28, TEXT, 700)
        for j, item in enumerate(items):
            yy = y + 130 + j * 41
            b += f'<circle cx="{x + 30}" cy="{yy - 5}" r="5" fill="{col}"/>\n'
            b += t(x + 48, yy, item, 16, TEXT)
        if i < 2:
            ax = x + cw + gap / 2
            b += f'<path d="M{ax - 6} 290 L{ax + 6} 306 L{ax - 6} 322" fill="none" stroke="{MUTED}" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>\n'
    write("call-flow.svg", svg(w, h, b, "What CallSathi does before, during and after a call"))


# --------------------------------------------------------------- trust levels
def trust():
    cards = [
        ("Looks real", MINT, "#7FD1B9", "Voice and talk show no scam signs so far. CallSathi keeps checking."),
        ("Be careful", YELLOW, "#F5E663", "An AI voice alone, urgency alone, or payment details that just changed."),
        ("Likely scam", RED, "#FF4D4D", "An OTP request, an arrest threat, a remote-access app, or an AI voice plus money."),
    ]
    w, h, pad, gap = 1280, 230, 24, 20
    cw = (w - 2 * pad - 2 * gap) / 3
    b = ""
    for i, (name, col, hexv, rule) in enumerate(cards):
        x = pad + i * (cw + gap)
        b += rect(x, 24, cw, 182, fill="#101012", stroke=col, sw=2)
        b += f'<circle cx="{x + 44}" cy="76" r="20" fill="{col}" fill-opacity="0.16" stroke="{col}" stroke-width="2"/>\n'
        glyph = {"Looks real": "M-8 0 L-2 7 L9 -7", "Be careful": "M0 -9 L0 3 M0 9 L0 9.5", "Likely scam": "M-8 -8 L8 8 M8 -8 L-8 8"}[name]
        b += f'<path transform="translate({x + 44} 76)" d="{glyph}" fill="none" stroke="{col}" stroke-width="3.4" stroke-linecap="round" stroke-linejoin="round"/>\n'
        b += t(x + 80, 84, name, 26, col, 700)
        b += t(x + 80, 108, hexv, 12.5, MUTED, mono=True)
        # wrap rule text at ~44 chars
        words, lines, cur = rule.split(), [], ""
        for wd in words:
            if len(cur) + len(wd) + 1 > 44:
                lines.append(cur)
                cur = wd
            else:
                cur = (cur + " " + wd).strip()
        lines.append(cur)
        for k, ln in enumerate(lines):
            b += t(x + 28, 146 + k * 24, ln, 16, TEXT)
    write("trust-levels.svg", svg(w, h, b, "The three Trust levels: Looks real, Be careful, Likely scam"))


# ---------------------------------------------------------- VoiceGuard pair
def pair():
    w, h = 1280, 490
    cy, y1, y2 = 220, 140, 300
    b = t(24, 44, "VoiceGuard Pair v0.4: two detectors, one score", 26, TEXT, 700)
    b += t(24, 70, "Runs on the phone. Scores every 4.04 s of voice (64,600 samples at 16 kHz). Works offline.", 15, MUTED)

    b += rect(24, cy - 75, 190, 150, fill="#101012")
    b += t(119, cy - 25, "Call audio", 18, TEXT, 700, "middle")
    b += t(119, cy + 1, "4.04 s window", 14, MUTED, anchor="middle")
    for i in range(14):
        hh = [10, 22, 34, 18, 44, 28, 14, 38, 24, 46, 20, 32, 16, 8][i]
        b += f'<rect x="{46 + i * 10}" y="{cy + 40 - hh / 2}" width="5" height="{hh}" rx="2.5" fill="{AMBER}"/>\n'

    for yy in (y1, y2):
        b += f'<path d="M214 {cy} C 260 {cy}, 250 {yy}, 300 {yy}" fill="none" stroke="{MUTED}" stroke-width="2"/>\n'

    def model(y, name, l1, l2, l3, col):
        s_ = rect(300, y - 62, 430, 124, fill="#101012", stroke=col, sw=2)
        s_ += t(324, y - 28, name, 20, col, 700)
        s_ += t(324, y - 2, l1, 15, TEXT)
        s_ += t(324, y + 22, l2, 15, MUTED)
        s_ += t(324, y + 46, l3, 14, MUTED, mono=True)
        return s_

    b += model(y1, "Spectra-AASIST", "XLS-R 300M speech encoder, 24 layers", "+ AASIST classifier head", "spectra_logit", MINT)
    b += model(y2, "w2v-BERT 2.0 (cut to 6 layers)", "Mel features, 6 transformer layers", "+ classifier head", "w2v_logit", YELLOW)

    for yy in (y1, y2):
        b += f'<path d="M730 {yy} C 790 {yy}, 770 {cy}, 830 {cy}" fill="none" stroke="{MUTED}" stroke-width="2"/>\n'

    b += rect(830, cy - 55, 190, 110, fill="#101012", stroke=AMBER, sw=2)
    b += t(925, cy - 11, "Average", 20, AMBER, 700, "middle")
    b += t(925, cy + 15, "0.5 x spectra", 14, MUTED, anchor="middle", mono=True)
    b += t(925, cy + 35, "+ 0.5 x w2v", 14, MUTED, anchor="middle", mono=True)
    b += f'<path d="M1020 {cy} L1070 {cy}" stroke="{MUTED}" stroke-width="2"/>\n<path d="M1062 {cy - 8} L1072 {cy} L1062 {cy + 8}" fill="none" stroke="{MUTED}" stroke-width="2"/>\n'

    b += rect(1070, cy - 75, 186, 150, fill="#101012")
    b += t(1163, cy - 38, "Trust check", 18, TEXT, 700, "middle")
    b += t(1163, cy - 16, "2 of the last 3", 13.5, MUTED, anchor="middle")
    b += t(1163, cy + 2, "windows over the bar", 13.5, MUTED, anchor="middle")
    b += rect(1090, cy + 18, 146, 20, fill=YELLOW, stroke=None, r=10, extra=' fill-opacity="0.18"')
    b += t(1163, cy + 33, "Be careful", 13, YELLOW, 700, "middle")
    b += rect(1090, cy + 44, 146, 20, fill=RED, stroke=None, r=10, extra=' fill-opacity="0.18"')
    b += t(1163, cy + 59, "Likely scam (with talk)", 12.5, RED, 700, "middle")

    chips = [("461 M weights", AMBER), ("int8 CPU file: 635 MB", MUTED), ("FP16 NPU file: 989 MB", MUTED), ("Hexagon NPU (QNN) on iQOO 16 class chips", MINT)]
    x = 24
    for label, col in chips:
        wd = 28 + len(label) * 8.4
        b += rect(x, 392, wd, 40, fill="#101012", stroke=col, r=20)
        b += t(x + wd / 2, 418, label, 14.5, col if col != MUTED else TEXT, 600, "middle")
        x += wd + 14
    b += t(24, 464, "Our internal test, not final. Weights are CC-BY-NC-4.0: trained partly on non-commercial datasets.", 12.5, MUTED)
    write("voiceguard-pair.svg", svg(w, h, b, "How VoiceGuard Pair v0.4 scores a call"))


# ---------------------------------------------------------------- EER chart
def fmt(v):
    return f"{v:.2f}%" if v < 1 else f"{v:.1f}%"


def eer():
    rows = [
        ("Clean audio", 0.36, 0.09, False),
        ("Phone codec (AMR, G.711, Opus)", 1.78, 0.96, False),
        ("Real loudspeaker re-recording (ReplayDF)", 7.0, 3.3, False),
        ("Real loudspeaker (EchoFake)", 3.9, 3.3, False),
        ("Simulated speakerphone", 9.1, 6.4, False),
        ("Simulated mobile call", 14.4, 8.5, False),
        ("ElevenLabs v4, unseen voices, speaker then call", 33.1, 7.6, False),
        ("Real app calls (RTCFake)", 3.8, 3.7, False),
        ("Real phone-to-phone, speakerphone (RealComm)", 39.7, 35.3, True),
    ]
    w = 1280
    x0, bw, top, rh = 440, 700, 128, 58
    h = top + len(rows) * rh + 70
    mx = 40.0
    b = t(24, 44, "Error rate on our test sets: v0.2 vs v0.4", 26, TEXT, 700)
    b += t(24, 70, "EER, lower is better. Every test uses AI tools, datasets and speakers the model never trained on.", 15, MUTED)
    # legend
    b += f'<rect x="24" y="92" width="16" height="16" rx="4" fill="#5A5A60"/>\n' + t(48, 105, "v0.2 (first pair)", 14.5, MUTED)
    b += f'<rect x="200" y="92" width="16" height="16" rx="4" fill="{AMBER}"/>\n' + t(224, 105, "v0.4 (in the app now)", 14.5, TEXT, 600)
    # grid
    for g in (0, 10, 20, 30, 40):
        gx = x0 + g / mx * bw
        b += f'<line x1="{gx}" y1="{top - 8}" x2="{gx}" y2="{top + len(rows) * rh - 6}" stroke="{LINE}" stroke-width="1"/>\n'
        b += t(gx, top - 16, f"{g}%", 12.5, MUTED, anchor="middle", mono=True)
    for i, (name, old, new, open_) in enumerate(rows):
        y = top + i * rh
        b += t(24, y + 25, name, 15.5, RED if open_ else TEXT, 600 if open_ else 400)
        if open_:
            b += t(24, y + 44, "test only, not trained on. Still the open problem.", 12.5, MUTED)
        b += f'<rect x="{x0}" y="{y + 4}" width="{max(old / mx * bw, 3)}" height="17" rx="5" fill="#5A5A60"/>\n'
        b += f'<rect x="{x0}" y="{y + 25}" width="{max(new / mx * bw, 3)}" height="17" rx="5" fill="{RED if open_ else AMBER}"/>\n'
        b += t(x0 + max(old / mx * bw, 3) + 8, y + 18, fmt(old), 13, MUTED, mono=True)
        b += t(x0 + max(new / mx * bw, 3) + 8, y + 39, fmt(new), 13.5, RED if open_ else AMBER, 700, mono=True)
    b += t(24, h - 26, "Our internal test, not final. The app captures call audio directly (Shizuku, speaker off) to avoid the hardest over-the-air path.", 12.5, MUTED)
    write("voiceguard-eer.svg", svg(w, h, b, "VoiceGuard error rate, v0.2 against v0.4"))


# ------------------------------------------------------------ training story
def training():
    versions = [
        ("v0.1", "XLS-R + AASIST", 6646, "#5A5A60", "2.97% error on 3,733 held-out clips", False),
        ("v0.2", "The pair is born", 32646, "#5A5A60", "Added the newest AI voice tools (MLAAD), real app calls (RTCFake) and real voices (FLEURS, VoxPopuli)", False),
        ("v0.3", "Tried and dropped", 32846, "#3C3C41", "Added 200 ElevenLabs v4 clips. It was worse, so it never shipped", False),
        ("v0.4", "In the app now", 78573, AMBER, "Added real loudspeaker re-recordings (ReplayDF, EchoFake), a simulated phone line and speaker, 5 training rounds", True),
    ]
    w, h = 1280, 520
    b = t(24, 44, "How we trained it", 26, TEXT, 700)
    b += t(24, 70, "Four versions of fine-tuning. Each bar is the number of clips in that version's data set.", 15, MUTED)
    x0, bw, top, rh = 170, 560, 100, 92
    mx = 80000
    for i, (v, tag, n, col, note, cur) in enumerate(versions):
        y = top + i * rh
        b += t(24, y + 34, v, 30, AMBER if cur else TEXT, 700)
        b += t(24, y + 56, tag, 13, MUTED)
        b += f'<rect x="{x0}" y="{y + 10}" width="{n / mx * bw}" height="34" rx="8" fill="{col}"/>\n'
        label = f"{n:,} clips" + ("  (59,940 for training)" if cur else "")
        b += t(x0 + n / mx * bw + 14, y + 33, label, 16, AMBER if cur else TEXT, 700 if cur else 500, mono=True)
        b += t(x0, y + 70, note, 14, TEXT if cur else MUTED)
    b += rect(24, 472, 1232, 1, fill=LINE, stroke=None, r=0)
    b += t(24, 498, "About 67 hours of audio as the model sees it (4 s of each of ~60k clips). Colab L4 and T4 plus Kaggle GPUs, about 58 Colab units for v0.4.", 13.5, TEXT)
    write("voiceguard-training.svg", svg(w, h, b, "How VoiceGuard was trained across four versions"))


# -------------------------------------------------------------------- results
def results():
    w, h = 1280, 360
    b = t(24, 44, "What it means in the app", 26, TEXT, 700)
    b += t(24, 70, "The app's rule: 2 of the last 3 pieces over the bar. Held-out test, our internal test, not final.", 15, MUTED)

    def ring(cx, cy, r, pct, col, big, l1, l2):
        circ = 2 * 3.14159265 * r
        s = f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="none" stroke="{LINE}" stroke-width="14"/>\n'
        if pct > 0:
            s += f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="none" stroke="{col}" stroke-width="14" stroke-linecap="round" stroke-dasharray="{circ * pct / 100:.1f} {circ:.1f}" transform="rotate(-90 {cx} {cy})"/>\n'
        s += t(cx, cy + 12, big, 34, col, 700, "middle")
        s += t(cx, cy + r + 38, l1, 15, TEXT, 600, "middle")
        s += t(cx, cy + r + 58, l2, 13, MUTED, anchor="middle")
        return s

    b += ring(130, 170, 62, 96, AMBER, "96%", "AI calls caught", "real loudspeaker recordings")
    b += ring(340, 170, 62, 0, MINT, "0%", "Real callers flagged", "same recordings, 630 calls")
    b += ring(550, 170, 62, 88.4, YELLOW, "88%", "AI calls caught", "simulated speakerphone and speaker-then-call")

    # speed bars
    x0, bw = 780, 330
    b += t(x0, 118, "Speed per 4-second window", 18, TEXT, 700)
    b += t(x0, 140, "Qualcomm AI Hub, Snapdragon 8 Elite Extreme Gen 6 (iQOO 16 chip)", 13, MUTED)
    for i, (lab, ms, col) in enumerate([("CPU, int8", 376, "#5A5A60"), ("Hexagon NPU, FP16", 73, AMBER)]):
        y = 168 + i * 66
        b += t(x0, y + 4, lab, 15, TEXT)
        b += f'<rect x="{x0}" y="{y + 14}" width="{ms / 376 * bw}" height="26" rx="7" fill="{col}"/>\n'
        b += t(x0 + ms / 376 * bw + 10, y + 34, f"{ms} ms", 16, col if col != "#5A5A60" else TEXT, 700, mono=True)
    b += rect(x0, 300, 5.1 * 86, 36, fill="#101012", stroke=AMBER, r=18)
    b += t(x0 + 5.1 * 43, 324, "5x faster on the NPU", 15, AMBER, 700, "middle")
    write("voiceguard-results.svg", svg(w, h, b, "What VoiceGuard catches in the app, and how fast"))


# ------------------------------------------------------------------ APK choice
def apk():
    w, h, pad, gap = 1280, 410, 24, 24
    cw = (w - 2 * pad - gap) / 2
    cards = [
        ("DOWNLOAD APK", "Install from a link", MINT, "callsathi-v0.2.100-arm64-download.apk", [
            ("Open it in the browser or a chat", True),
            ("No SMS or accessibility permission, so Play Protect has nothing to block *", True),
            ("AI voice check, scam talk, Memory, Ask, widget", True),
            ("Hear both voices: Shizuku, or put the call on speaker", True),
            ("OTP shield", False),
            ("Texting your Emergency contact by itself", False),
        ]),
        ("FULL APK", "Install over USB", AMBER, "callsathi-v0.2.100-arm64.apk", [
            ("adb install callsathi-v0.2.100-arm64.apk", True),
            ("Everything in the download version", True),
            ("OTP shield on risky calls", True),
            ("SMS to your Emergency contact", True),
            ("Accessibility mic and overlay route", True),
            ("Blocked by Play Protect if opened from a download", False),
        ]),
    ]
    b = ""
    for i, (head, sub, col, fname, items) in enumerate(cards):
        x = pad + i * (cw + gap)
        b += rect(x, 24, cw, 330)
        b += f'<rect x="{x}" y="24" width="{cw}" height="6" rx="3" fill="{col}"/>\n'
        b += t(x + 24, 66, head, 13, col, 700, mono=True, spacing=2)
        b += t(x + 24, 98, sub, 27, TEXT, 700)
        b += t(x + 24, 122, fname, 13, MUTED, mono=True)
        for j, (txt, ok) in enumerate(items):
            y = 160 + j * 30
            if ok:
                b += f'<path d="M{x + 28} {y - 6} l5 6 l10 -12" fill="none" stroke="{MINT}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>\n'
            else:
                b += f'<path d="M{x + 28} {y - 12} l12 12 M{x + 40} {y - 12} l-12 12" fill="none" stroke="{RED}" stroke-width="3" stroke-linecap="round"/>\n'
            b += t(x + 54, y, txt, 16, TEXT if ok else MUTED)
    b += t(pad, 384, "Same app, same signing key: install one over the other to switch, and Memory stays.  * Permissions checked in the build. Install on a real phone is the last test.", 13, MUTED)
    write("apk-choice.svg", svg(w, h, b, "Two APKs: install from a link, or over USB"))


if __name__ == "__main__":
    stats()
    flow()
    trust()
    pair()
    eer()
    training()
    results()
    apk()
