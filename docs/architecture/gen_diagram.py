#!/usr/bin/env python3
"""Generate the CallSathi architecture diagram source (pre-build HTML) from the skill template."""
import re, sys, pathlib

TPL = (pathlib.Path.home() / ".claude/skills/stack-diagram/assets/template.html").read_text()
W, H = 2070, 1480

L = 120
c = [None, 350, 500, 650, 800, 950, 1100, 1250, 1400, 1550]
k1, k2 = 1800, 1950
R1, R2, R3, R4, R5, R6, R7 = 150, 390, 530, 670, 904, 1138, 1278

# key: (cx, top, icon, name, role, tileclass)
N = {
  # people
  "caller": (L, R1, "caller", "Caller", "other party", ""),
  "user":   (L, R3, "user", "User", "business caller", ""),
  # Android system row
  "scr":    (c[1], R1, "kotlin", "Call screening", "Kotlin · native", ""),
  "clog":   (c[2], R1, "contacts", "Call log · contacts", "Kotlin · contacts", ""),
  "sms":    (c[3], R1, "sms", "SMS", "Kotlin in · SMS out", ""),
  "mic":    (c[4], R1, "mic", "Microphone", "speakerphone audio", ""),
  "a11y":   (c[5], R1, "a11y", "Accessibility", "Kotlin · mic in calls", ""),
  "ks":     (c[6], R1, "keystore", "Android Keystore", "DB + audio keys", ""),
  "wa":     (c[7], R1, "whatsapp", "WhatsApp", "wa.me recap link", ""),
  "cal":    (c[8], R1, "cal", "Calendar", "add_2_calendar", ""),
  "dialer": (c[9], R1, "dialer", "Dialer recordings", "MediaStore · M4A", ""),
  # Guard engine
  "brain":  (c[1], R2, "dart", "Guard brain", "Dart isolate", ""),
  "lookup": (c[2], R2, "lookup", "Private gate", "HMAC · brief lookup", ""),
  "otp":    (c[3], R2, "otp", "OTP shield", "full-screen warning", ""),
  "pcm":    (c[4], R2, "pcm", "record stream", "PCM16 · 16 kHz", ""),
  "ring":   (c[5], R2, "ring", "Ring + gates", "8 s · VAD · 4.04 s", ""),
  "live":   (c[6], R2, "live", "Live STT client", "Unsaved person only", ""),
  "overlay":(c[1], R3, "flutter", "Flutter overlay", "TrustState ≤ 5 Hz", ""),
  "fusion": (c[2], R3, "fusion", "Trust fusion", "3 levels + reasons", ""),
  "alert":  (c[3], R3, "siren", "Emergency alert", "SMS · Likely scam", ""),
  "npu":    (c[4], R3, "qualcomm", "Hexagon NPU", "QNN HTP · else CPU", "wide"),
  "vg":     (c[5], R3, "onnxruntime", "VoiceGuard", "ONNX Runtime · int8", ""),
  "scam":   (c[6], R3, "scam", "Scam-talk check", "lexicon · chips", ""),
  "digest": (c[7], R4, "digest", "Digest + validate", "1 LLM call / Call", ""),
  "chunk":  (c[8], R4, "chunk", "Chunker", "turns → Passages", ""),
  "jobs":   (c[9], R4, "jobs", "Job queue", "retry · resumable", ""),
  # App engine
  "ui":     (c[1], R5, "flutter", "Flutter app UI", "Riverpod · go_router", ""),
  "ask":    (c[2], R5, "ask", "Ask", "text or voice", ""),
  "agent":  (c[3], R5, "bot", "Agent loop", "≤ 4 rounds · 15 s", ""),
  "tools":  (c[4], R5, "tools", "Tool router", "11 tools · drafts", ""),
  "retr":   (c[6], R5, "search", "Hybrid retrieval", "FTS5 + sqlite-vec", ""),
  "confirm":(c[9], R5, "confirm", "Confirm cards", "user taps to act", ""),
  # Memory
  "person": (c[1], R6, "person", "person", "role · aliases", ""),
  "callt":  (c[2], R6, "call", "call · turn", "turns · trust level", ""),
  "passage":(c[3], R6, "passage", "passage", "English rewrite", ""),
  "promise":(c[4], R6, "promise", "promise · task", "owed_by · due_at", ""),
  "fts":    (c[6], R6, "fts", "SQLite FTS5 index", "keyword · BM25", ""),
  "db":     (c[7], R6, "sqlite", "SQLite database", "callsathi.db · AES", ""),
  "vec":    (c[8], R6, "vec", "sqlite-vec", "vec0 · KNN in SQLite", ""),
  "note":   (c[9], R6, "note", "note · section", "pitch notes", ""),
  "events": (c[1], R7, "events", "trust_event · job", "audit · queue state", ""),
  "clip":   (c[2], R7, "clip", "Proof clips", "10 s · AES-GCM", ""),
  "audio":  (c[3], R7, "audio", "Call audio", "AES-GCM · 30 days", ""),
  "ret":    (c[4], R7, "retention", "Retention job", "workmanager · daily", ""),
  "model":  (c[5], R7, "onnx", "VoiceGuard model", "int8 .onnx · 356 MB", "wide"),
  # Cloud APIs
  "srt":    (k1, R2, "sarvam", "Sarvam realtime", "saaras:v4 · codemix", ""),
  "lite":   (k1, R3, "fireworks", "GLM 5.3 Flash", "scam confirm", ""),
  "sb":     (k1, R4, "sarvam", "Sarvam Batch", "saaras:v4 · diarized", ""),
  "g38":    (k1, R5, "fireworks", "DeepSeek V4.1 Flash", "digest · agent tools", ""),
  "emb":    (k2, R5, "fireworks", "Qwen3 Embedding 8B", "embeddings · 768-d", ""),
  # Build time
  "torch":  (k1, R6, "pytorch", "VoiceGuard training", "XLS-R + AASIST", ""),
  "onnxx":  (k2, R6, "onnx", "ONNX export", "fixed shape · FP16", "wide"),
  "hub":    (k2, R7, "qualcomm", "Qualcomm AI Hub", "compile · profile", "wide"),
  "hf":     (k1, R7, "huggingface", "Hugging Face Hub", "weights download", ""),
}

# groups: (cls, left, top, width, height, icon, label, extra-label-style)
G = [
  ("gphone", 236, 20, 1428, 1432, "android", "Phone · iQOO 16 · Android 17 / OriginOS 7 · one Flutter app, three Flutter engines", ""),
  ("gsys", 260, 90, 1380, 210, "android", "Android system services and hardware", ""),
  ("gguard", 260, 330, 1380, 490, "dart", "Flutter Guard engine · Dart brain isolate in a microphone foreground service (works with the app closed)", "top:auto; bottom:10px;"),
  ("gapp", 260, 844, 1380, 210, "flutter", "Flutter app engine · UI isolate · agentic RAG", ""),
  ("gmem", 260, 1078, 1380, 350, "sqlite", "Memory · one encrypted SQLite database on the phone (SQLite3MultipleCiphers · FTS5 · sqlite-vec)", ""),
  ("gcloud", 1710, 330, 330, 724, "cloud", "Cloud APIs · public builds use our key proxy", ""),
  ("gbuild", 1710, 1078, 330, 350, "pytorch", "Build time · no user data", ""),
]

# edges: (class, d, markers) markers: "end" | "both"
E = []
T = []  # labels: (cls, x, y, anchor, text)
def e(cls, d, m="end"): E.append((cls, d, m))
def t(x, y, s, a="middle", cls="el"): T.append((cls, x, y, a, s))

# people & call entry
e("e", f"M154 {R1+30} H314"); t(234, R1+22, "rings", cls="el a")
e("e", f"M{L} {R1-4} V64 H800 V{R1-6}"); t(610, 57, "voice on loudspeaker", cls="el a")
e("e", f"M{L} {R1+106} V{R3-6}"); t(130, 392, "phone call", "start", "el a")
# Android -> Guard
e("e", f"M350 {R1+106} V{R2-6}"); t(360, 318, "number", "start", "el a")
e("n", f"M500 {R1+106} V{R2-6}"); t(510, 318, "history", "start")
e("n", f"M650 {R1+106} V{R2-6}"); t(660, 318, "SMS in", "start")
e("e", f"M800 {R1+106} V{R2-6}"); t(810, 318, "PCM", "start", "el a")
e("n", f"M916 {R1+30} H836")
e("n", f"M384 {R2+30} H464")
# live lane
e("e", f"M834 {R2+30} H914")
e("e", f"M984 {R2+30} H1064")
e("e", f"M1134 {R2+30} H{k1-36}", "both"); t(1330, R2+22, "PCM → text · WSS", cls="el a")
e("e", f"M950 {R2+106} V{R3-6}")
e("e", f"M1100 {R2+106} V{R3-6}")
e("n", f"M914 {R3+30} H836", "both")
e("e", f"M1134 {R3+30} H{k1-36}", "both"); t(1330, R3+22, "20 s of text → confirm", cls="el a")
e("e", f"M935 {R3+106} V648 H515 V{R3+106}"); t(725, 643, "p(spoof) · k-of-n", cls="el a")
e("e", f"M1085 {R3+106} V660 H485 V{R3+106}"); t(725, 674, "scam signs", cls="el a")
e("e", f"M464 {R3+30} H384")
e("n", f"M536 {R3+30} H614")
e("n", f"M686 {R3+30} H725 V{R1+30} H686"); t(735, 318, "SMS out", "start")
e("n", f"M350 {R2+106} V{R3-6}")
e("e", f"M316 {R3+30} H154"); t(235, R3+22, "pill · meter", cls="el a")
e("e", f"M{L} {R3+106} V{R5+30} H314"); t(130, 860, "ask · confirm", "start", "el a")
# after-call lane
e("e", f"M1550 {R1+106} V{R4-6}"); t(1560, 318, "M4A", "start", "el a")
e("e", f"M1584 {R4+30} H{k1-36}", "both"); t(1674, R4+22, "upload · poll", cls="el a")
e("e", f"M1514 {R4+30} H1436")
e("e", f"M1364 {R4+30} H1286")
e("e", f"M1265 {R4+106} V800 H{k1} V{R5-6}"); t(1420, 792, "digest", cls="el a")
e("e", f"M{k1} 800 H{k2} V{R5-6}"); t(1875, 792, "embed", cls="el a")
e("e", f"M1235 {R4+106} V{R6-6}"); t(1245, 1066, "commit 1 txn", "start", "el a")
# app engine
e("e", f"M384 {R5+30} H464")
e("e", f"M534 {R5+30} H614")
e("e", f"M684 {R5+30} H764")
e("e", f"M834 {R5+30} H1064"); t(1030, R5+22, "search_calls", cls="el a")
e("e", f"M650 {R5+106} V1030 H{k1} V{R5+106}", "both"); t(1560, 1022, "function calling", cls="el a")
e("n", f"M800 {R5-4} V872 H1550 V{R5-6}"); t(1100, 864, "create_task · draft_message", )
e("n", f"M1516 {R5+30} H1475 V275 H1250 V{R1+106}"); e("n", f"M1400 275 V{R1+106}"); t(1465, 640, "intents", "end")
e("e", f"M1100 {R5+106} V{R6-6}"); t(1110, 1066, "BM25 top 30", "start", "el a")
e("e", f"M1134 {R5+30} H1400 V{R6-6}"); t(1410, 1066, "KNN top 30", "start", "el a")
# memory
e("n", f"M1214 {R6+30} H1136")
e("n", f"M1286 {R6+30} H1364")
e("n", f"M1250 {R6+106} V1258 H350")
for x in (350, 500, 650, 800):
    e("n", f"M{x} 1258 V{R6+106}")
t(880, 1252, "tables in callsathi.db", "start")
e("n", f"M764 {R7+30} H686")
e("n", f"M614 {R7+30} H536");
# model + build time
e("n dash", f"M965 {R7-4} V{R3+106}"); t(975, 836, "loaded at ring", "start")
e("n dash", f"M{k1-36} {R7+30} H986"); t(1360, R7+22, "download once", )
e("n dash", f"M{k1+34} {R6+30} H{k2-34}")
e("n dash", f"M{k2} {R6+106} V{R7-6}")
e("n dash", f"M{k2-34} {R7+30} H{k1+36}")

def node_html(k, v):
    cx, top, icon, name, role, tc = v
    cls = "tile" + (" " + tc if tc else "")
    return (f'    <div class="node" style="left:{cx-66}px;top:{top}px">\n'
            f'      <div class="{cls}"><img src="%%ICON_{icon}%%" alt=""></div>\n'
            f'      <div class="name"><span>{name}</span></div><div class="role"><span>{role}</span></div>\n'
            f'    </div>')

groups = "\n".join(
    f'    <div class="group {cls}" style="left:{l}px; top:{tp}px; width:{w}px; height:{h}px;">\n'
    f'      <div class="g-label" style="{ls}"><img {'class="plate" ' if ic=='cloud' else ''}src="%%ICON_{ic}%%" alt="">{lab}</div>\n    </div>'
    for cls, l, tp, w, h, ic, lab, ls in G)

def mk(m):
    return ' marker-end="url(#ar)"' + (' marker-start="url(#ar)"' if m == "both" else "")
edges = "\n".join(f'      <path class="{cls}" d="{d}"{mk(m)}/>' for cls, d, m in E)
labels = "\n".join(f'      <text class="{cls}" x="{x}" y="{y}" text-anchor="{a}">{s}</text>' for cls, x, y, a, s in T)
nodes = "\n".join(node_html(k, v) for k, v in N.items())

h = TPL
h = h.replace('<title><!-- TITLE --></title>', '<title>CallSathi architecture</title>')
h = h.replace('<h1><!-- TITLE --></h1>', '<h1>CallSathi: how a call becomes trust and memory</h1>')
h = h.replace('<!-- KICKER: e.g. stack-diagram / author / 2026-08 -->', 'callsathi / architecture / FINAL_PLAN · Dec 2026')
h = h.replace('<!-- LEDE: 1-2 short sentences, or delete this <p> -->',
  'One Android app with three Flutter engines. VoiceGuard is the only model on the phone. Sarvam turns speech into text, open models on Fireworks AI write and answer (no data kept), and all memory stays in an encrypted SQLite file on the phone. Public builds reach Sarvam and the models through a Cloudflare Worker run by the project, which holds the provider keys and keeps no request content. After-call audio goes straight to Sarvam\'s storage.')
# canvas size
h = h.replace('.canvas { position: relative; width: 1000px; height: 540px;', f'.canvas {{ position: relative; width: {W}px; height: {H}px;')
h = h.replace('svg.edges { position:absolute; inset:0; width:1000px; height:540px;', f'svg.edges {{ position:absolute; inset:0; width:{W}px; height:{H}px;')
h = h.replace('viewBox="0 0 1000 540"', f'viewBox="0 0 {W} {H}"')
h = h.replace('.lede { max-width: 300px;', '.lede { max-width: 520px;')
# accent = CallSathi Signal amber
h = h.replace('--color-accent:  oklch(58% 0.20 256);     /* primary-flow edges, one signal color */',
              '--color-accent:  oklch(62% 0.16 62);      /* CallSathi amber, darkened for paper */')
h = h.replace('--color-accent:  oklch(70% 0.16 256);', '--color-accent:  oklch(82% 0.16 75);')
extra_css = """
/* CallSathi groups: one hue per runtime */
.group.gphone { border:1.5px solid var(--color-ink-2); }
.group.gphone > .g-label { color: var(--color-ink); font-size:13px; }
.group.gsys { border:1.5px dashed var(--color-rule-2); background: oklch(96% 0.005 252 / .55); }
.group.gguard { border:1.5px solid oklch(62% 0.15 25 / .55); background: oklch(97% 0.014 25 / .5); }
.group.gguard > .g-label { color: oklch(50% 0.15 25); }
.group.gapp { border:1.5px solid oklch(58% 0.13 250 / .5); background: oklch(97% 0.012 250 / .5); }
.group.gapp > .g-label { color: oklch(48% 0.13 250); }
.group.gmem { border:1.5px solid oklch(55% 0.14 300 / .5); background: oklch(97% 0.013 300 / .5); }
.group.gmem > .g-label { color: oklch(46% 0.14 300); }
.group.gcloud { border:1.5px solid oklch(60% 0.10 190 / .6); background: oklch(97% 0.012 190 / .5); }
.group.gcloud > .g-label { color: oklch(45% 0.10 190); }
.group.gbuild { border:1.5px dashed var(--color-rule-2); }
[data-theme="dark"] .group.gsys { background: oklch(22% 0.012 255 / .5); }
[data-theme="dark"] .group.gguard { background: oklch(25% 0.03 25 / .35); border-color: oklch(62% 0.13 25 / .6); }
[data-theme="dark"] .group.gguard > .g-label { color: oklch(78% 0.11 25); }
[data-theme="dark"] .group.gapp { background: oklch(25% 0.03 250 / .35); }
[data-theme="dark"] .group.gapp > .g-label { color: oklch(78% 0.10 250); }
[data-theme="dark"] .group.gmem { background: oklch(25% 0.03 300 / .35); }
[data-theme="dark"] .group.gmem > .g-label { color: oklch(78% 0.10 300); }
[data-theme="dark"] .group.gcloud { background: oklch(25% 0.03 190 / .35); }
[data-theme="dark"] .group.gcloud > .g-label { color: oklch(80% 0.08 190); }
.tile.wide img { width:50px; }
.notes { display:grid; grid-template-columns: repeat(4, minmax(0,1fr)); gap: var(--space-md) var(--space-lg); margin-top: var(--space-lg);
  font-size:11.5px; line-height:1.6; color: var(--color-ink-2); max-width: 2070px; }
.notes h3 { font-family: var(--font-display); font-size:12px; font-weight:600; color: var(--color-ink); margin-bottom:4px; }
.notes code { font-family: var(--font-mono); font-size:10.5px; color: var(--color-ink); }
@media (max-width: 900px) { .notes { grid-template-columns: 1fr 1fr; } }
"""
h = h.replace('</style>', extra_css + '</style>', 1)

h = re.sub(r'    <!-- GROUPS =+ -->.*?(?=\n    <!-- EDGES)', '    <!-- GROUPS -->\n' + groups, h, flags=re.S)
h = re.sub(r'(      </defs>\n).*?(\n    </svg>)', lambda m: m.group(1) + edges + "\n" + labels + m.group(2), h, flags=re.S)
h = re.sub(r'    <!-- NODES =+ -->.*?(?=\n  </div>\n  </div>)', '    <!-- NODES -->\n' + nodes + "\n", h, flags=re.S)

legend = """  <div class="legend">
    <span><span class="sw"></span>call, trust and memory data path</span>
    <span><span class="sw n"></span>internal / user action</span>
    <span><span class="sw n dash"></span>build time · model load</span>
    <span>⇄ arrowheads at both ends = request and response</span>
  </div>

  <section class="notes">
    <div><h3>1 · Before the call</h3>The Kotlin <code>CallScreeningService</code> passes the number to the Guard brain within 100 ms. The Private gate checks <code>HMAC-SHA256(number)</code> first: on a Private person's call only the on-phone voice check runs, with no row, no recording, no transcript and no upload, and the overlay appears only if that check warns. Otherwise the stored <code>person.brief_json</code> becomes the caller brief, with no model call at ring time.</div>
    <div><h3>2 · During the call</h3>With accessibility on, <code>record</code> (or Kotlin <code>AudioRecord</code>) streams 16 kHz PCM. Quality gates feed 4.04 s windows (64,600 samples) to VoiceGuard, which runs on the NPU through QNN HTP on the iQOO 16's chip (measured on a hosted chip, not yet on a phone) and on the CPU otherwise. For an Unsaved person, audio also streams to Sarvam realtime; final segments go through the lexicon and a GLM 5.3 Flash check on Fireworks. An AI voice alone caps at Be careful. Likely scam needs strong scam talk from the other party.</div>
    <div><h3>3 · After the call</h3>The job queue finds the dialer's recording, sends it to Sarvam Batch for diarized turns, and chunks them into Passages of 20 to 45 s. One DeepSeek V4.1 Flash call on Fireworks writes the English rewrites, summary, entities and Promises. One Qwen3 embedding batch follows, and everything commits in one transaction checked against <code>ingest_rev</code>, so a deleted Person stays deleted.</div>
    <div><h3>4 · Memory and the agent</h3>Ask runs DeepSeek V4.1 Flash on Fireworks with tool calling: at most 4 rounds and 15 s. <code>search_calls</code> filters in SQL, takes the FTS5 BM25 top 30 and the sqlite-vec KNN top 30, and fuses them with RRF (k = 60). Answers cite <code>[[p:ID]]</code>, and uncited ids and numbers are rejected. Tools only draft. A user tap opens the calendar or WhatsApp.</div>
  </section>"""
h = re.sub(r'  <div class="legend">.*?</div>\n', legend + "\n", h, count=1, flags=re.S)
h = h.replace('<!-- FOOT-LEFT: author / one-liner -->', 'CallSathi · iQOO Builders Cup 2026 · source: callsathi/docs/planning/FINAL_PLAN.md')
h = h.replace('<!-- FOOT-RIGHT: icon sources actually used, from manifest.json, e.g. "icons: svgl / devicon / Lucide" -->',
              'icons: svgl / devicon / gilbarbara logos / Lucide / ONNX, ONNX Runtime and Sarvam official files · logos are trademarks of their owners')
fit = """<script>{const s=document.querySelector('.scroller'),c=document.querySelector('.canvas'),b=document.getElementById('zoom');let full=false;
function fit(){c.style.zoom=full?1:Math.min(1,(s.clientWidth-2)/%d);b.textContent=full?'Fit to width':'Actual size'}
b.addEventListener('click',()=>{full=!full;fit()});new ResizeObserver(fit).observe(document.body);fit();}</script>""" % W
h = h.replace('</body>', fit + '\n</body>')
h = h.replace('<p class="lede">', '<p class="lede"><button id="zoom" type="button" class="zoom">Actual size</button><br>')
h = h.replace('</style>', '.zoom{font:11px var(--font-mono);color:var(--color-ink);background:var(--color-paper-2);border:1px solid var(--color-rule-2);border-radius:6px;padding:6px 10px;margin-bottom:8px;cursor:pointer}.zoom:focus-visible{outline:2px solid var(--color-accent)}\n</style>', 1)
h = h.replace('<title>CallSathi architecture</title>', '<title>CallSathi architecture</title>\n<meta name="claude:search" content="An engineering-style architecture diagram of CallSathi, an Android call companion app built in Flutter. It traces a phone call from the caller through on-phone AI-voice detection, live and after-call speech-to-text, an agentic RAG memory loop and an encrypted SQLite database, with official logos on a graph-paper canvas. Also called a system diagram or stack diagram.">', 1)
pathlib.Path(sys.argv[1]).write_text(h)
print("nodes", len(N), "edges", len(E))
