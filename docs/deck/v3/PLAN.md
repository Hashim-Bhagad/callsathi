# CallSathi v3 · Team daemon

[PowerPoint with speaker notes](CallSathi-daemon-v3.pptx) · [PDF](CallSathi-daemon-v3.pdf) · [Slide images](slides/)

The pitch follows a tile shopkeeper through two calls. A familiar voice asks for an urgent payment. A genuine supplier later disputes a delivery date. The dialogue, number, order and timestamp illustrate the [submitted idea](../../hackathon/IDEA.md). All app screens are labelled as concepts.

## Seven slides

| Slide | Headline | What to show |
|---|---|---|
| [1](slides/slide-1.png) | Customer or scam? | The incoming call could be an order. The masked number sits inside a tilted phone surrounded by amber rings. |
| [2](slides/slide-2.png) | “Pay my new UPI ID.” | The supplier’s profile faces a synthetic double across a waveform. |
| [3](slides/slide-3.png) | CallSathi checks the voice and remembers the deal | Four pixel icons connect the Caller brief, Trust check, Tasks and recap, and cited answers. |
| [4](slides/slide-4.png) | VoiceGuard checks live audio on your phone | The Trust check overlay highlights the demand for a payment that is both urgent and secret. An AI voice alone rates Be careful. |
| [5](slides/slide-5.png) | “I never said that.” | A quoted answer and Proof clip take the shopkeeper back to the promise at 02:14. |
| [6](slides/slide-6.png) | Two audio lanes. One Memory | Follow the live check and after-call processing, then trace the search loop. The bottom row identifies encrypted storage. The right column shows what each cloud API receives. |
| [7](slides/slide-7.png) | 13/16 team clones caught | Thirteen amber waveforms and three outlines show the int8 result. The full model, phone and cloud stack, forecast API spend and team share the closing slide. |

Slides 1–5 keep v2’s visuals and wording. The event credit on slide 1 now fits on one line. Only slides 6 and 7 use more than 27 words. The architecture uses editable labels and connectors, with 13.2 pt as the smallest label. Slide 7 uses the eight unaltered logo files from v1. The SQLite mark represents SQLite, with its sqlite-vec extension named alongside it.

## What to explain in the technical walkthrough

- **Live call.** The phone runs VoiceGuard on the CPU. Eligible live audio goes to Sarvam. Local rules and Gemini check the words. Only a strong scam sign can trigger Likely scam. The OTP shield acts locally. An Emergency contact SMS requires Likely scam for five seconds.
- **After the call.** A queued dialer recording goes to Sarvam Batch for speaker-labelled transcription. CallSathi groups speaker turns into passages. Gemini supplies the digest and embeddings.
- **Ask Memory.** The agent calls tools. Local retrieval combines FTS5 and sqlite-vec results by reciprocal rank fusion. CallSathi validates each `[[p:ID]]` against retrieved passages. A Proof clip requires retained audio. Draft actions require confirmation.
- **Data boundary.** The app calls the providers directly. Audio goes to Sarvam, and text goes to Gemini. SQLite3MultipleCiphers encrypts Memory on the phone. Android Keystore protects the database key. There is no backend of ours.

The [architecture diagram](../../architecture/callsathi-architecture-dark.png), [technical plan](../../planning/FINAL_PLAN.md), [glossary](../../../GLOSSARY.md) and decisions on [speech](../../adr/0003-speech-to-text-via-sarvam-api.md), [Flutter](../../adr/0004-flutter.md), [model placement](../../adr/0005-only-voiceguard-runs-on-device.md), [storage](../../adr/0006-memory-stored-only-on-phone.md), [saved contacts](../../adr/0007-user-can-stream-a-saved-contact.md) and [vector search](../../adr/0008-vector-search-with-sqlite-vec.md) document the proposed system.

## Evidence and limits

| Build | Test set | Reported results |
|---|---|---|
| VoiceGuard on-phone int8 | 332 paired clips | 5.42% EER and 13 of 16 team clones caught |
| Full trained fp32 on a computer | 3,733 held-out clips | 2.97% EER and 0.996 ROC-AUC |

The [brand guide](../../../BRAND.md#writing) and [VoiceGuard report](../../../../../voice-guard-hashim/README.md) document the two evaluations. The sample sets differ. Clone testing covers English and Hindi only. Live speakerphone performance, the encrypted database extension and the proposed Hexagon NPU path via Qualcomm QNN still need on-device testing. CPU is the current runtime.

The API budget of approximately ₹390 per day uses the January 2027 rates assumed in [section 8 of the technical plan](../../planning/FINAL_PLAN.md). The estimate covers 100 three-minute calls with 30 streamed live, plus 20 questions. Actual spend will depend on usage and provider rates.

## Rebuild and verification

Run `bash src/render.sh` from this directory with PptxGenJS 4 on `NODE_PATH`, the pptx skill directory in `PPTX_SKILL` and the Python interpreter in `PYTHON`. Dependencies are listed in [render.sh](src/render.sh). Use `--reuse-art` to build from the included artwork.

[build_deck.js](src/build_deck.js) contains slide geometry and speaker notes. [assets.py](src/assets.py) renders the local artwork and [art.js](src/art.js) draws the pixel illustrations. [Logo and icon sources](src/icons/sources.json) are recorded locally. [fonts.py](src/fonts.py) embeds Geist and Geist Mono. [check.py](src/check.py) checks slide count, bounds, headline notes, word budgets, minimum technical label sizes and intact logo bytes. LibreOffice exports the PDF, and Poppler renders seven 1920 × 1080 PNG files.
