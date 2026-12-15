"""Renders every image the deck uses, with the real Geist fonts, in headless Chromium.

Each asset is an HTML page written to html/<name>.html and screenshotted to
assets/<name>.png. assets/manifest.json records pixel sizes for build_deck.js.

Run: python build_assets.py [name-prefix ...]   (needs playwright + chromium)"""
import json, pathlib, re, sys
import pyfiglet
from playwright.sync_api import sync_playwright

HERE = pathlib.Path(__file__).parent
HTML, OUT, ICONS = HERE / "html", HERE / "assets", HERE / "icons"
PAGES = {}   # name -> (body html, scale, transparent)


def page(name, body, scale=2, clear=True, extra_css=""):
    PAGES[name] = (f'<!doctype html><meta charset="utf-8"><link rel="stylesheet" href="base.css">'
                   f'<style>{extra_css}</style><body><div id="shot">{body}</div></body>', scale, clear)


def ic(name, size=None, color=None):
    """Inline a line icon (lucide) so it takes the text colour."""
    s = (ICONS / f"{name}.svg").read_text()
    s = re.sub(r"<!--.*?-->", "", s, flags=re.S)
    s = re.sub(r'\s(width|height|class)="[^"]*"', "", s, count=3)
    s = re.sub(r'stroke="#[0-9a-fA-F]+"', 'stroke="currentColor"', s)
    st = (f"font-size:{size}px;" if size else "") + (f"color:{color};" if color else "")
    return s.replace("<svg", f'<svg class="ic" style="{st}"', 1)


def logo(name, size=30, pad=5, bg="#fff"):
    """A brand logo on its own tile, never recoloured."""
    f = next(ICONS.glob(f"{name}.*"))
    return (f'<span class="lt" style="width:{size}px;height:{size}px;padding:{pad}px;background:{bg}">'
            f'<img src="../icons/{f.name}"></span>')


LT_CSS = ".lt{display:inline-flex;flex:none;border-radius:22%;align-items:center;justify-content:center}.lt img{max-width:100%;max-height:100%;display:block}"

# ---------------------------------------------------------------- headlines
HEADLINES = {
    "h1": ["Knows who's real.", "Remembers", "every call."],
    "h2": ["One unknown number.", "Customer, or scam?"],
    "h3": ["It tells you who's real.", "Then it remembers the call."],
    "h4": ["Before. During. After.", "And memory."],
    "h5": ["Two audio lanes.", "One memory. No backend."],
    "h6": ["What runs on the phone,", "and what doesn't"],
    "h7": ["Measured and costed.", "Honestly labelled."],
}
for n, lines in HEADLINES.items():
    spans = "".join(f'<span style="display:block;{"color:var(--amber)" if i == len(lines) - 1 else ""}">{t}</span>'
                    for i, t in enumerate(lines))
    page(n, f'<h1 style="font:400 96px/0.95 var(--display);letter-spacing:.005em;white-space:nowrap;padding:0 4px 6px 0">{spans}</h1>')

# ---------------------------------------------------------------- mono labels
LABELS = {
    "l_event": ("iQOO Builders Cup 2026 · Productivity track · Team daemon", "muted"),
    "l_built": ("Built for iQOO 16", "amber"),
    "l_concept": ("Concept screens", "muted"), "l_concept1": ("Concept screen", "muted"),
    "l_before": ("Before the call", "amber"), "l_during": ("During the call", "amber"),
    "l_after": ("After the call", "amber"), "l_memory": ("Memory", "amber"),
    "l_incoming": ("Incoming call · number not saved", "muted"),
    "l_customer": ("Could be a customer", "mint"), "l_scam": ("Could be a scam", "red"),
    "l_onphone": ("On the phone", "amber"), "l_cloud": ("Cloud APIs", "muted"),
    "l_android": ("Android on the iQOO 16", "muted"),
    "l_full": ("Full trained model", "muted"), "l_int8": ("On-phone build (int8)", "muted"),
    "l_cost": ("Running cost", "muted"),
    "l_impact": ("Who it helps", "amber"), "l_privacy": ("Privacy", "amber"), "l_limits": ("Honest limits", "amber"),
    "l_arch": ("Simplified from the full system diagram", "muted"),
}
for n, (t, c) in LABELS.items():
    page(n, f'<span class="label" style="font-size:22px;color:var(--{c});white-space:nowrap;display:block;padding:2px 0">{t}</span>')

# ---------------------------------------------------------------- pixel readouts
READOUTS = {"r_eer": "2.97%", "r_auc": "0.996", "r_eer8": "5.42%", "r_clones": "13/16", "r_cost": "₹390",
            "r_ring": "+91 90045 ••132"}
for n, t in READOUTS.items():
    f = "var(--pixel)" if "₹" not in t else "var(--pixel), var(--mono)"
    page(n, f'<span style="font:400 120px/1 {f};color:var(--paper);white-space:nowrap;display:block;padding:4px 2px">{t}</span>')

# ---------------------------------------------------------------- ASCII wordmark (the site footer, respelled)
rows = [r for r in pyfiglet.figlet_format("CALLSATHI", font="ansi_shadow", width=200).split("\n") if r.strip()]
ascii_html = "".join('<span style="display:block">' + "".join(
    f'<span style="color:{"var(--amber)" if g == "█" else "var(--grey-700)"}">{g}</span>' if g != " " else " " for g in r) + "</span>" for r in rows)
page("ascii", f'<pre style="font:400 26px/1.05 var(--mono);letter-spacing:0">{ascii_html}</pre>')

# ---------------------------------------------------------------- title background: dither wave, glass panel, voice bars, grain
BARS_JS = r"""
function hash(n){const s=Math.sin(n*127.1)*43758.5453;return s-Math.floor(s)}
// VoiceBars.jsx, one still frame: the left half moves like a person, the right half like a clone.
(function(){const cv=document.getElementById('bars'),ctx=cv.getContext('2d'),w=cv.width,h=cv.height;
const cols=Math.floor(w/13),pitch=w/cols,gap=Math.max(1.5,pitch*.22),cell=pitch-gap,rows=Math.floor(h/pitch),time=1.7,px=.3,py=.4;
for(let c=0;c<cols;c++){const x=c/(cols-1),clone=x>=.5;const syl=.5+.5*Math.sin(time*2.1+Math.sin(time*.7)*2);let v;
 if(!clone){const a=Math.sin(time*(2.3+hash(c)*2.4)+hash(c+9)*6.28),b=Math.sin(time*(.9+hash(c+3))+c*.31),f=Math.exp(-((x-.18-.08*Math.sin(time*.6))**2)/.02);
  v=.16+.22*(.5+.5*a)*syl+.12*(.5+.5*b)+.28*f*syl}
 else{const beat=.5+.5*Math.sin(.62*3.2),shape=.55+.45*Math.cos((x-.75)*14);v=.18+.42*beat*shape}
 v+=(.35+.55*(1-py))*Math.exp(-((x-px)**2)/.006);v=Math.min(1,Math.max(.04,v));
 if(clone){const st=Math.max(4,Math.round(rows/4));v=Math.round(v*st)/st}
 const lit=Math.max(1,Math.round(v*rows));
 for(let r=0;r<lit;r++){ctx.globalAlpha=.28+.72*Math.min(1,(r+1)/Math.max(3,lit));ctx.fillStyle=r/rows>.68?'#FF7A1A':'#FFB224';ctx.fillRect(c*pitch,h-(r+1)*pitch+gap,cell,cell)}
 ctx.globalAlpha=.5;ctx.fillStyle='#EDEDED';ctx.fillRect(c*pitch,h-(lit+2)*pitch+gap,cell,cell)}
})();
// Hero.jsx's dithered wave: 4x4 ordered dither, two colours.
(function(){const cv=document.getElementById('dither'),ctx=cv.getContext('2d'),S=4,W=cv.width/S,H=cv.height/S;
const B=[0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5];ctx.fillStyle='#3a2400';
for(let y=0;y<H;y++)for(let x=0;x<W;x++){const u=x/W,v=y/H;const wave=.5+.28*Math.sin(u*7.5+1.2)+.12*Math.sin(u*17+.4);
 const d=1-Math.min(1,Math.abs(v-wave)*2.6);if(d>(B[(y%4)*4+x%4]+.5)/16)ctx.fillRect(x*S,y*S,S,S)}})();
"""
page("bg_title", f"""
<div style="position:relative;width:1920px;height:1080px;background:var(--ink-0);overflow:hidden">
  <canvas id="dither" width="1920" height="840" style="position:absolute;inset:0 0 auto 0;opacity:.6;-webkit-mask-image:linear-gradient(to bottom,black 10%,transparent 92%)"></canvas>
  <div style="position:absolute;left:8%;right:8%;bottom:-18%;height:52%;border-radius:50%;background:radial-gradient(closest-side,rgba(255,178,36,.34),transparent);filter:blur(60px)"></div>
  <div style="position:absolute;left:40px;right:40px;bottom:-24px;height:400px;border-radius:32px 32px 0 0;border:1px solid rgba(255,255,255,.1);border-bottom:0;
    background:repeating-linear-gradient(90deg,rgba(255,255,255,.035) 0 1px,transparent 1px 14px),linear-gradient(to bottom,rgba(255,255,255,.07),rgba(255,255,255,.02) 40%,transparent);
    box-shadow:inset 0 1px 0 rgba(255,255,255,.16)"></div>
  <canvas id="bars" width="1790" height="330" style="position:absolute;left:65px;bottom:0"></canvas>
  <div style="position:absolute;inset:0;opacity:.12;mix-blend-mode:overlay;background-image:url(&quot;data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='160' height='160'><filter id='n'><feTurbulence type='fractalNoise' baseFrequency='.9' numOctaves='2' stitchTiles='stitch'/></filter><rect width='100%' height='100%' filter='url(%23n)'/></svg>&quot;)"></div>
</div><script>{BARS_JS}</script>""", scale=1, clear=False)

# ---------------------------------------------------------------- phone mock-ups (concept screens)
STATUS = '<div class="cam"></div><div class="status"><span>4:02</span><span><i class="d"></i><i></i></span></div>'


def bars(hs, color, h=34):
    return f'<div class="bars" style="color:{color};height:{h}px">' + "".join(f'<span style="height:{x}px"></span>' for x in hs) + "</div>"


def phone(inner):
    return f'<div class="phone"><div class="screen">{STATUS}{inner}</div></div>'


NAV = (f'<div class="nav"><div>{ic("call")}Calls</div><div>{ic("promise")}Promises</div>'
       f'<div class="on">{ic("ask")}Ask</div><div>{ic("person")}People</div></div>')

# Before: caller brief over the ringing screen
page("phone_before", phone(f"""
<div style="position:absolute;inset:0;background:radial-gradient(120% 60% at 50% 100%,#1b1305,transparent 70%)"></div>
<div class="pad" style="position:relative">
  <div class="card" style="background:var(--ink-2)">
    <div class="row" style="justify-content:space-between"><span class="label">Caller brief</span><span class="label">3 calls</span></div>
    <div class="h" style="margin-top:9px">Mehta Tiles</div>
    <div class="mono m" style="font-size:12.5px;margin-top:2px">+91 98200 ••417 · supplier</div>
    <div class="p" style="margin-top:11px"><span class="m">Last call, Dec 3.</span> Quoted ₹12,000 for 20 boxes, delivery by Friday.</div>
    <div style="height:1px;background:var(--sep);margin:12px 0"></div>
    <div class="label" style="margin-bottom:8px">Open promises</div>
    <div class="row p" style="align-items:flex-start">{ic("promise", 16, "var(--amber)")}<span><b style="font-weight:600">You owe</b> a revised quote <span class="m">· due today</span></span></div>
    <div class="row p" style="align-items:flex-start;margin-top:7px">{ic("promise", 16, "var(--muted)")}<span><b style="font-weight:600">He owes</b> delivery <span class="m">· Friday</span></span></div>
    <div class="row" style="margin-top:12px"><span class="chip">₹12,000</span><span class="chip">20 boxes</span><span class="chip">Fri</span></div>
  </div>
  <div class="card" style="margin-top:10px;padding:11px 14px">
    <div class="label">Number you never saved</div>
    <div class="p" style="margin-top:6px"><b style="font-weight:600">Probably: Raju, courier</b><br><span class="m">2 calls, last on Dec 3</span></div>
  </div>
</div>
<div style="position:absolute;left:0;right:0;bottom:118px;text-align:center">
  <div class="label">Incoming call</div>
  <div class="pixel" style="font-size:25px;margin-top:8px">+91 98200 ••417</div>
</div>
<div style="position:absolute;left:0;right:0;bottom:38px;display:flex;justify-content:space-around;padding:0 54px">
  <div style="width:58px;height:58px;border-radius:50%;background:var(--red);display:flex;align-items:center;justify-content:center;font-size:24px;color:#200">{ic("call")}</div>
  <div style="width:58px;height:58px;border-radius:50%;background:var(--mint);display:flex;align-items:center;justify-content:center;font-size:24px;color:#032">{ic("call")}</div>
</div>"""), scale=3)

# During: the live Trust check overlay (the one glass surface) over the dialer
CLONE = [14, 21, 28, 28, 21, 14, 14, 21, 28, 28, 21, 14, 14, 21, 28, 28, 21, 14, 14, 21, 28, 28, 21, 14, 14, 21, 28, 28, 21, 14, 14, 21, 28, 28, 21, 14, 14, 21, 28]
page("phone_during", phone(f"""
<div style="position:absolute;inset:0;background:radial-gradient(90% 50% at 50% 30%,#2a0d0d,transparent 75%)"></div>
<div style="position:relative;text-align:center;padding-top:26px">
  <div class="avatar" style="margin:0 auto">{ic("person")}</div>
  <div class="pixel" style="font-size:23px;margin-top:14px">+91 90045 ••132</div>
  <div class="mono m" style="font-size:12.5px;margin-top:5px">Unsaved person · 02:14 · speaker on</div>
</div>
<div class="glass" style="position:absolute;left:14px;right:14px;top:226px;padding:15px">
  <div class="row" style="justify-content:space-between"><span class="label">Trust check</span>
    <span class="label row" style="gap:6px;color:var(--amber)"><span style="width:6px;height:6px;background:var(--amber);display:block"></span>Live</span></div>
  <div class="row" style="margin-top:11px;justify-content:space-between">
    <span class="pill red">{ic("siren", 16)}Likely scam</span>
    <span class="mono m" style="font-size:11.5px">3 reasons</span></div>
  <div style="margin-top:13px;display:grid;gap:8px">
    <div class="row p">{ic("otp", 15, "var(--red)")}Asked for your OTP</div>
    <div class="row p">{ic("scam", 15, "var(--red)")}Claims to be your bank: "KYC expires today"</div>
    <div class="row p">{ic("audio", 15, "var(--yellow)")}Voice sounds AI-generated</div>
  </div>
  <div style="margin-top:13px;padding:10px 11px;border-radius:10px;background:rgba(0,0,0,.35);border:1px solid var(--hair)">
    <div class="row" style="justify-content:space-between;margin-bottom:8px"><span class="label">AI-voice meter</span><span class="label">On the phone</span></div>
    {bars(CLONE, "var(--red)", 28)}
  </div>
  <div class="btn amber" style="margin-top:13px">{ic("live", 16)}Liveness challenge</div>
  <div class="p m" style="text-align:center;margin-top:10px;font-size:12.5px">Banks never ask for your OTP.<br>Call back on the official number.</div>
</div>
<div style="position:absolute;left:0;right:0;bottom:34px;display:flex;justify-content:center">
  <div style="width:58px;height:58px;border-radius:50%;background:var(--red);display:flex;align-items:center;justify-content:center;font-size:24px;color:#200">{ic("call")}</div>
</div>"""), scale=3)

# After: summary, Promises, Task, WhatsApp recap, save the contact
page("phone_after", phone(f"""
<div class="pad">
  <div class="label">Call ended · 3 min · Hindi + English</div>
  <div class="h" style="margin-top:6px">Unsaved person</div>
  <div class="row" style="margin-top:9px;padding:9px 11px;border:1px dashed rgba(255,178,36,.5);border-radius:10px;justify-content:space-between">
    <span class="p">Save as <b style="font-weight:600">Raju, courier</b>?</span><span class="label" style="color:var(--amber)">Save</span></div>
  <div class="card" style="margin-top:10px">
    <div class="label">Summary</div>
    <div class="p" style="margin-top:7px">Raju will deliver 20 boxes of tiles on Friday. Total ₹12,000, paid on delivery. Site is Koramangala 5th block.</div>
    <div class="row" style="margin-top:10px;flex-wrap:wrap;gap:6px"><span class="chip">₹12,000</span><span class="chip">20 boxes</span><span class="chip">Fri</span><span class="chip">Koramangala</span></div>
  </div>
  <div class="card">
    <div class="label">Promises</div>
    <div class="row p" style="margin-top:8px;justify-content:space-between"><span><b style="font-weight:600">He owes</b> 20 boxes</span><span class="mono m" style="font-size:12px">Fri</span></div>
    <div class="row p" style="margin-top:7px;justify-content:space-between"><span><b style="font-weight:600">You owe</b> ₹12,000</span><span class="chip" style="color:var(--amber)">{ic("cal", 13)}Add task</span></div>
  </div>
  <div class="card">
    <div class="label">WhatsApp recap</div>
    <div class="p" style="margin-top:7px">"As discussed: 20 boxes by Friday, ₹12,000 total."</div>
    <div class="btn amber" style="margin-top:11px">Send recap</div>
  </div>
</div>{NAV.replace('<div class="on">', '<div>').replace('<div>' + ic("call"), '<div class="on">' + ic("call"), 1)}"""), scale=3)

# Memory: Ask, with a cited answer and a Proof clip
HUMAN = [8, 14, 22, 12, 26, 18, 9, 15, 28, 20, 11, 7, 16, 24, 13, 19, 27, 10, 14, 21, 8, 17, 25, 12, 9, 20, 15, 23, 11, 18, 26, 13, 8]
page("phone_ask", phone(f"""
<div class="pad">
  <div class="label">Ask</div>
  <div style="margin:10px 0 0 46px;padding:11px 13px;border-radius:14px 14px 4px 14px;background:var(--ink-3);border:1px solid var(--hair)" class="p">What rate did the tile supplier quote?</div>
  <div class="card" style="margin-top:12px">
    <div class="pixel" style="font-size:30px;line-height:1.1">₹12,000</div>
    <div class="p" style="margin-top:6px">for 20 boxes, delivery by Friday.</div>
    <div style="margin-top:11px;padding:9px 11px;border-radius:8px;background:var(--ink-0);border:1px solid var(--hair)">
      <div class="p m" style="font-size:12.5px;font-style:italic">"bees box ka barah hazaar lagega, Friday tak"</div></div>
    <div class="row" style="margin-top:10px"><span class="chip">{ic("call", 12)}Raju, courier</span><span class="chip">Dec 3 · 02:14</span></div>
  </div>
  <div class="card">
    <div class="row" style="justify-content:space-between"><span class="label">Proof clip · 10 s</span><span class="label" style="color:var(--amber)">Share</span></div>
    <div class="row" style="margin-top:10px;gap:11px">
      <div style="width:34px;height:34px;flex:none;border-radius:50%;background:var(--ink-3);border:1px solid var(--hair);display:flex;align-items:center;justify-content:center">
        <span style="border-left:10px solid var(--paper);border-top:6px solid transparent;border-bottom:6px solid transparent;margin-left:3px"></span></div>
      {bars(HUMAN, "var(--amber)", 28)}</div>
  </div>
  <div class="row" style="margin-top:12px;gap:6px;flex-wrap:wrap"><span class="chip">mailman</span><span class="chip">who owes me?</span><span class="chip">tiles</span></div>
</div>
<div style="position:absolute;left:18px;right:18px;bottom:76px;height:46px;border-radius:12px;background:var(--ink-2);border:1px solid var(--hair);display:flex;align-items:center;justify-content:space-between;padding:0 7px 0 14px">
  <span class="p m">Ask about any call</span>
  <span style="width:34px;height:34px;border-radius:9px;background:var(--amber);color:var(--amber-ink);display:flex;align-items:center;justify-content:center;font-size:17px">{ic("mic")}</span></div>
{NAV}"""), scale=3)

# ---------------------------------------------------------------- logo tiles for the tech-stack slide
for n in ["flutter", "dart", "kotlin", "onnxruntime", "qualcomm", "sqlite", "sarvam", "gemini", "fireworks", "android"]:
    f = next(ICONS.glob(f"{n}.*"))
    page(f"logo_{n}", f'<div style="width:128px;height:128px;border-radius:26px;background:#fff;display:flex;align-items:center;justify-content:center;padding:{10 if n == "qualcomm" else 24}px"><img src="../icons/{f.name}" style="max-width:100%;max-height:100%"></div>')
page("logo_voiceguard", '<div style="width:128px;height:128px;border-radius:26px;overflow:hidden;border:1px solid #333"><img src="../icons/voiceguard.svg" style="width:100%;height:100%;display:block"></div>')
for n, i in {"t_a11y": "a11y", "t_overlay": "overlay", "t_sms": "sms", "t_screen": "caller", "t_widget": "widget", "t_fts": "fts", "t_vec": "vec", "t_lock": "keystore"}.items():
    page(n, f'<div style="width:128px;height:128px;border-radius:26px;background:var(--ink-2);border:2px solid rgba(255,255,255,.12);display:flex;align-items:center;justify-content:center;font-size:62px;color:var(--paper)">{ic(i)}</div>')

# ---------------------------------------------------------------- architecture, simplified from docs/architecture
ARCH_CSS = LT_CSS + """
.a{width:1460px;display:grid;grid-template-columns:1fr 96px 272px;gap:0;font-size:15.5px}
.ph{grid-column:1;border:1px solid rgba(255,255,255,.22);border-radius:14px;padding:12px 12px 12px;display:grid;gap:9px}
.cl{grid-column:3;border:1px solid rgba(255,255,255,.22);border-radius:14px;padding:12px 10px;display:grid;gap:9px}
.mid{grid-column:2;display:grid;gap:9px;padding:12px 0}
.t{font:500 13px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--paper);display:flex;align-items:center;gap:8px;height:22px}
.lane{border:1px solid var(--hair);background:#0b0b0b;border-radius:10px;padding:9px 10px 10px}
.lane>.label{font-size:12.5px;color:var(--amber);display:block;margin-bottom:8px}
.lane>.label b{color:var(--muted);font-weight:400}
.f{display:flex;align-items:stretch;gap:0}
.n{flex:1 1 0;background:var(--ink-1);border:1px solid rgba(255,255,255,.12);border-radius:9px;padding:8px 9px;display:flex;gap:8px;align-items:center;min-width:0}
.n b{font-weight:600;font-size:15.5px;letter-spacing:-.01em;display:block;line-height:1.2;white-space:nowrap}
.n small{font:400 12px/1.3 var(--mono);color:var(--muted);display:block;margin-top:2px;white-space:nowrap}
.n .i{flex:none;width:30px;height:30px;border-radius:7px;background:var(--ink-3);display:flex;align-items:center;justify-content:center;font-size:17px;color:var(--paper)}
.n.hot{border-color:rgba(255,178,36,.65)}
.ar{flex:none;width:26px;position:relative}
.ar:before{content:"";position:absolute;left:3px;right:5px;top:50%;height:2px;margin-top:-1px;background:var(--amber)}
.ar:after{content:"";position:absolute;right:3px;top:50%;margin-top:-5px;border-left:7px solid var(--amber);border-top:5px solid transparent;border-bottom:5px solid transparent}
.st{flex:1.15 1 0;display:grid;gap:6px;min-width:0}
.chips{display:flex;gap:7px;flex-wrap:nowrap}
.c{flex:1 1 auto;display:flex;align-items:center;justify-content:center;gap:7px;font-size:14px;font-weight:500;padding:7px 6px;border-radius:8px;background:var(--ink-1);border:1px solid rgba(255,255,255,.12);white-space:nowrap}
.c svg{font-size:15px;color:var(--muted)}
.x{display:flex;flex-direction:column;justify-content:center;gap:12px}
.x div{position:relative;text-align:center;font:500 11.5px var(--mono);letter-spacing:.04em;text-transform:uppercase;color:var(--amber);padding-bottom:7px}
.x div:before{content:"";position:absolute;left:5px;right:5px;bottom:2px;height:2px;background:repeating-linear-gradient(90deg,var(--amber) 0 6px,transparent 6px 10px)}
.x div:after{content:"";position:absolute;right:0;bottom:-2px;border-left:7px solid var(--amber);border-top:5px solid transparent;border-bottom:5px solid transparent}
.x div.two i{position:absolute;left:0;bottom:-2px;border-right:7px solid var(--amber);border-top:5px solid transparent;border-bottom:5px solid transparent}
.x.none div{color:var(--muted)}.x.none div:before,.x.none div:after{display:none}
.cg{display:flex;flex-direction:column;justify-content:center;gap:6px}
.cg .n{flex:none}
.cg.e{border:1px dashed rgba(255,255,255,.18);border-radius:9px;align-items:center;text-align:center;font:400 12.5px/1.45 var(--mono);color:var(--muted);padding:6px}
"""


def node(icon, title, sub, brand=False, hot=False):
    i = logo(icon, 30, 0 if icon == "voiceguard" else 4, "#050505" if icon == "voiceguard" else "#fff") if brand else f'<span class="i">{ic(icon)}</span>'
    return f'<div class="n{" hot" if hot else ""}">{i}<span><b>{title}</b><small>{sub}</small></span></div>'


AR = '<span class="ar"></span>'
live = AR.join([
    node("mic", "Mic on speaker", "PCM 16 kHz"),
    '<div class="st" style="flex:1.65 1 0">' + node("voiceguard", "VoiceGuard AI-voice check", "ONNX Runtime · CPU, aiming for NPU", brand=True, hot=True)
    + node("scam", "Scam-talk check", "live text · word list, then GLM") + "</div>",
    node("fusion", "Trust level", "3 levels + reasons"),
    '<div class="st" style="flex:1.1 1 0">' + node("overlay", "Live overlay", "meter · chips") + node("siren", "OTP shield · SMS", "emergency contact") + "</div>",
])
after = AR.join([
    node("dialer", "Dialer recording", "both sides, clean"),
    node("jobs", "Job queue", "retry · resume"),
    node("chunk", "Passages", "speaker turns"),
    node("digest", "Digest", "summary · Promises"),
    node("vec", "Embeddings", "768-d vectors"),
])
ask = AR.join([
    node("ask", "Ask", "text or voice"),
    node("bot", "Agent loop", "tool calling"),
    node("search", "Hybrid retrieval", "FTS5 + sqlite-vec"),
    node("clip", "Cited answer", "quote + Proof clip"),
    node("confirm", "Confirm cards", "Task · recap"),
])
memory = "".join([
    node("sqlite", "Encrypted SQLite", "one file · AES", brand=True),
    '<span style="width:8px"></span>', node("passage", "Calls · Promises", "people · Passages"),
    '<span style="width:8px"></span>', node("fts", "FTS5 keyword", "BM25"),
    '<span style="width:8px"></span>', node("vec", "sqlite-vec", "vector KNN"),
    '<span style="width:8px"></span>', node("keystore", "Android Keystore", "holds the DB key"),
])
android = "".join(f'<span class="c">{ic(i)}{t}</span>' for i, t in [
    ("caller", "Call screening (Kotlin)"), ("a11y", "Accessibility service"), ("overlay", "Overlay"), ("sms", "SMS"),
    ("dialer", "Dialer recordings"), ("cal", "Calendar"), ("widget", "Home widget")])
page("arch", f"""
<div class="a">
  <div class="ph">
    <div class="t">{logo("android", 22, 2, "transparent")}Phone · iQOO 16 · one Flutter app · no backend</div>
    <div class="chips" style="height:36px">{android}</div>
    <div class="lane" style="height:158px"><span class="label">Live lane <b>· during calls with unsaved people</b></span><div class="f" style="height:112px">{live}</div></div>
    <div class="lane" style="height:98px"><span class="label">After-call lane <b>· every recorded call</b></span><div class="f" style="height:52px">{after}</div></div>
    <div class="lane" style="height:98px"><span class="label">Ask <b>· the memory agent (agentic RAG)</b></span><div class="f" style="height:52px">{ask}</div></div>
    <div class="lane" style="height:98px;border-color:rgba(255,178,36,.45)"><span class="label">Memory <b>· SQLite3MultipleCiphers + FTS5 + sqlite-vec · stays on the phone</b></span><div class="f" style="height:52px">{memory}</div></div>
  </div>
  <div class="mid">
    <div style="height:22px"></div><div style="height:36px"></div>
    <div class="x" style="height:158px"><div class="two"><i></i>audio / text</div><div class="two"><i></i>text only</div></div>
    <div class="x" style="height:98px"><div class="two"><i></i>audio / text</div><div class="two"><i></i>text only</div></div>
    <div class="x" style="height:98px"><div class="two"><i></i>text only</div></div>
    <div class="x none" style="height:98px"><div>nothing leaves</div></div>
  </div>
  <div class="cl">
    <div class="t">{ic("cloud", 16)}Cloud APIs</div>
    <div style="height:36px;font:400 12px/1.4 var(--mono);color:var(--muted)">Sarvam speech-to-text,<br>Fireworks open models</div>
    <div class="cg" style="height:158px">{node("sarvam", "Sarvam realtime", "Saaras v4 · streaming", brand=True)}{node("fireworks", "GLM 5.3 Flash", "live scam confirmation", brand=True)}</div>
    <div class="cg" style="height:98px">{node("sarvam", "Sarvam Batch", "speaker separation", brand=True)}{node("fireworks", "DeepSeek V4.1 Flash", "digest · Qwen3 vectors", brand=True)}</div>
    <div class="cg" style="height:98px">{node("fireworks", "DeepSeek V4.1 Flash", "agent · tool calling", brand=True)}</div>
    <div class="cg e" style="height:98px">No server of ours.<br>No backend database.</div>
  </div>
</div>""", extra_css=ARCH_CSS)


def main():
    HTML.mkdir(exist_ok=True); OUT.mkdir(exist_ok=True)
    want = sys.argv[1:]
    mf = OUT / "manifest.json"
    sizes = json.loads(mf.read_text()) if mf.exists() else {}
    with sync_playwright() as p:
        b = p.chromium.launch()
        for name, (html, scale, clear) in PAGES.items():
            (HTML / f"{name}.html").write_text(html)
            if want and not any(name.startswith(w) for w in want):
                continue
            ctx = b.new_context(viewport={"width": 2200, "height": 1300}, device_scale_factor=scale)
            pg = ctx.new_page()
            pg.goto((HTML / f"{name}.html").as_uri())
            pg.evaluate("document.fonts.ready")
            pg.wait_for_timeout(150)
            el = pg.locator("#shot")
            el.screenshot(path=str(OUT / f"{name}.png"), omit_background=clear)
            bb = el.bounding_box()
            sizes[name] = [round(bb["width"] * scale), round(bb["height"] * scale)]
            ctx.close()
        b.close()
    mf.write_text(json.dumps(sizes, indent=1))
    print(len(sizes), "assets")


main()
