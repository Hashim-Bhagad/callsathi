# CallSathi pitch deck plan

Team daemon · iQOO Builders Cup 2026 · Round 1 (Idea) · Productivity track

## What the deck has to do

A Round 1 judge skims hundreds of entries and scores four things at 25 points each: innovation, mobile relevance, feasibility and real-world impact (`HACKATHON.md`). `RESEARCH.md` says shortlisted decks open with a story, cover problem, solution, tech stack, architecture and impact, show phone screens, name what runs on the device, and keep text light. So: 7 slides, one idea each, 16:9.

**Framing line (slide 2):** "Every unknown caller is a potential customer or a potential scam, and CallSathi tells you which before you waste the call or lose the money."

## Look

VoiceGuard's "Signal" theme, as in `BRAND.md` and `voice-guard-hashim/frontend/src/index.css`.

- True black `#050505`, one amber accent `#FFB224`. Mint, yellow and red appear only as Trust levels.
- **"Fluph matrix text"** is read as the site's LED-matrix headline type: Geist Pixel Grid ("each pixel split like an LED panel seen up close"), set like the hero: tight leading, the last line in amber. Every slide headline uses it.
- Supporting pixel language from the site: the pixel voice bars (title slide), Geist Pixel Square readouts for big numbers, Geist Mono uppercase labels, the ASCII block wordmark from the footer (closing slide), a faint dithered wave and film grain on the title only.
- Glass only on the live Trust check overlay inside the phone mock-up.
- **Fonts:** judges will not have Geist. Headlines, labels, readouts, mock-ups and diagrams are PNGs rendered in headless Chromium with the real fonts. Body text is live text in Arial, so it looks the same in PowerPoint and Google Slides.
- Brand logos (Flutter, Dart, Kotlin, ONNX Runtime, Qualcomm, Sarvam, Gemini, SQLite, Android) sit on white tiles and are never recoloured.

## Logo

Starts from the VoiceGuard mark (four pixel columns, heights 2, 4, 3, 5, last one amber). The CallSathi mark keeps the same cells and the same four columns, and lays an amber pixel handset over them, so the whole thing reads as a telephone whose body is a voice meter. Delivered as SVG, a square icon PNG and a horizontal lockup with the wordmark.

## Slides

### 1. Title
- **Headline:** Knows who's real. / Remembers / every call.
- **Content:** CallSathi lockup, "A call companion for people whose work runs on phone calls", label with event, track, team and "built for iQOO 16".
- **Visual:** pixel voice bars along the bottom, a phone mock-up with the live Trust check overlay on the right, faint dither and grain.
- **Notes:** We are team daemon. CallSathi is a call companion for people whose work runs on phone calls. It checks whether the voice on the line is real, and it turns every call into Memory you can search and act on.

### 2. The story (problem)
- **Headline:** One unknown number. / Customer, or scam?
- **Content:** One ring, two outcomes. Left: a supplier you never saved says "20 boxes, ₹12,000, deliver Friday" and tomorrow you can't find him or prove it. Right: "This is SBI, your KYC expires today" in a cloned voice. Then the framing line. Three pains in one quiet strip: everything lives in your head, disputes with no record, the phone is the front door for scams.
- **Visual:** a ringing number in pixel type between a mint card and a red card.
- **Notes:** Picture a tiles shop owner at 4 pm. The same ring is either an order or a fraud. Today he loses either way: the order's details vanish, or the money does. People who take dozens of calls a day all have this, and so do families with elderly parents.

### 3. The solution, shown on the phone
- **Headline:** It tells you who's real. / Then it remembers the call.
- **Content:** Four concept screens, one per moment: Caller brief (before), Trust check overlay (during), summary with Tasks and WhatsApp recap (after), Ask with a cited answer and Proof clip (Memory).
- **Visual:** four phone mock-ups, labelled as concept screens.
- **Notes:** Before the call you see who this is and what's pending. During it a live Trust check shows Looks real, Be careful or Likely scam, with reasons. After it you get the summary, Tasks and a recap. Later you just ask, and the answer cites the call.

### 4. Every feature
- **Headline:** Before. During. After. / And memory.
- **Content:** All 21 features in four columns. Before (3): Caller brief, Unsaved-person lookup, Missed-call triage. During (7): AI-voice check, Scam check, Liveness challenge, OTP shield, Emergency-contact alert, Detail chips, Pitch mode. After (7): Transcript and summary, Tasks to calendar, WhatsApp recap, Save the contact, Promise tracker, Daily digest, Clash check. Memory (4): Search by role or topic, Ask across calls, Proof clip, Hands-free.
- **Visual:** four cards with a pixel label each, feature name plus a few words.
- **Notes:** Everything is grouped by the moment it helps. The free half is safety: the Trust check. The paid half is business Memory. Truecaller and phone makers summarise calls; we also act on them.

### 5. Architecture
- **Headline:** Two audio lanes. / One memory. No backend.
- **Content:** A simplified, accurate version of `docs/architecture/callsathi-architecture.html`: Android services, the live lane (mic on speaker → VoiceGuard on the phone and Sarvam realtime → scam-talk check → Trust level → overlay, OTP shield, SMS), the after-call lane (dialer recording → Sarvam Batch → Passages → Gemini digest → embeddings), Ask (agent loop → FTS5 + sqlite-vec → cited answer), and the encrypted SQLite Memory. Cloud column: Sarvam gets audio, Gemini gets text only.
- **Visual:** the diagram, full width.
- **Notes:** An accessibility service keeps the mic open during a call, so the live lane can run our model on the phone and stream audio to Sarvam for text. After the call, the dialer's own recording gives clean audio for the transcript. Everything lands in one encrypted database on the phone. There is no server of ours.

### 6. Tech stack and what runs where
- **Headline:** What runs on the phone, / and what doesn't
- **Content:** On the phone: Flutter and Dart; one small Kotlin module for call screening; VoiceGuard (XLS-R + AASIST) on ONNX Runtime, aiming for the Snapdragon Hexagon NPU through QNN with the CPU as fallback; SQLite with SQLite3MultipleCiphers, FTS5 and sqlite-vec. Cloud: Sarvam Saaras v4 (realtime, and batch with speaker separation); Gemini 3.8 Flash (agent and digest), Gemini 3.5 Flash-Lite (live scam confirmation), Gemini Embedding 2. Android strip: accessibility service, overlay, SMS, call screening, home widget.
- **Visual:** official logos on white tiles, two columns plus an Android strip.
- **Notes:** This is the mobile-relevance slide. Our own anti-spoofing model runs on the phone today on the CPU, and we are aiming for the NPU. We only say "on the NPU" once the phone shows it. Speech-to-text and language models are APIs; search and storage are on the phone.

### 7. Proof, cost and honest limits (impact and feasibility)
- **Headline:** Measured and costed. / Honestly labelled.
- **Content:** Three readouts: 2.97% EER and 0.996 ROC-AUC (full trained model, 3,733 held-out clips); 5.42% EER and 13 of 16 team clones caught (on-phone int8 build); about ₹390 a day for 100 calls (Gemini prices from Jan 1, 2027). Three short columns: who it helps and the business model; privacy (audio to Sarvam, transcript text to Gemini, Memory encrypted on the phone, no backend); limits (clone detection tested in English and Hindi only, trained on 5 languages; CC-BY-NC weights, so a commercial release needs a retrain; a risk check, not an identity check).
- **Visual:** pixel readouts, ASCII CallSathi wordmark as the sign-off.
- **Notes:** The model exists and is measured: we say which number belongs to which build. A heavy user costs about ₹390 a day. The Trust check is free; business Memory is paid. We are clear about what leaves the phone and about what we have not proven yet.

## Honesty rules applied

- Each accuracy number names its model. No number is attached to the NPU.
- "Runs on the phone, aiming for the NPU" everywhere.
- No user counts, testimonials or market sizes.
- Mock-ups are labelled "concept screens".

## Build

1. `src/build_logo.py` writes the logo SVGs and PNGs into `logo/`.
2. `src/build_assets.py` renders headlines, labels, readouts, phone mock-ups, the architecture diagram and logo tiles to `src/assets/` with Playwright (HTML kept in `src/html/`).
3. `src/build_deck.js` (pptxgenjs) writes `CallSathi-daemon.pptx`.
4. LibreOffice converts to PDF; `pdftoppm` renders `slides/`.

## Rebuild

```
NODE_PATH=<folder with pptxgenjs in node_modules> PPTX_SKILL=~/.agents/skills/pptx PYTHON=<python with the skill's deps> bash src/render.sh
```
Slide text and speaker notes live in `src/build_deck.js`. Headlines and labels are PNGs made by `src/build_assets.py`.
