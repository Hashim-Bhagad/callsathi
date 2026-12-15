# CallSathi · Team daemon

**iQOO Builders Cup 2026 · Productivity.** The pitch follows a tile shopkeeper through two calls. A familiar voice asks for a payment. A genuine supplier later disputes a Promise. The onscreen dialogue, masked number, order and timestamp are fictional examples based on [the submitted idea](../../hackathon/IDEA.md). All screens are labelled concepts.

| Slide | Headline | Purpose and visual | Words |
|---|---|---|---:|
| [1](slides/slide-1.png) | Customer or scam? | Put a sale at stake with an incoming call from an unsaved number. | 25 |
| [2](slides/slide-2.png) | “Pay my new UPI ID.” | Show how a familiar voice can mislead. A human profile faces a digital double across a waveform. | 16 |
| [3](slides/slide-3.png) | CallSathi checks the voice and remembers the deal | Follow one illustrated path from Caller brief to Trust check, Tasks and recap, then cited answers in Memory. | 20 |
| [4](slides/slide-4.png) | VoiceGuard checks live audio on your phone | Show the Trust check overlay and the two reasons for Likely scam. | 25 |
| [5](slides/slide-5.png) | “I never said that.” | Resolve the dispute with a quoted answer, the call timestamp and a Proof clip. | 25 |
| [6](slides/slide-6.png) | Inside CallSathi | Trace the audio and text paths across the phone and cloud with stack logos. | 31 |
| [7](slides/slide-7.png) | 13/16 team clones caught | Show the phone build’s test result with thirteen filled and three outlined waveforms. Credit all three team members. | 25 |

Counts include the wordmark, concept screens, readouts and diagram labels. A masked number, timestamp or fraction counts as one word. Standalone punctuation and symbols do not count.

## Evidence and scope

- **Slide 7, on-phone int8 build.** VoiceGuard caught 13 of 16 team voice clones and measured 5.42% EER on a paired 332-clip set. These tests used clips. Live speakerphone performance still needs testing.
- **Slide 7 notes, full trained fp32 model.** The computer model scored 2.97% EER and 0.996 ROC-AUC on 3,733 held-out clips. Training covered five languages. Clone tests cover English and Hindi only.
- Both results come from the [brand guide](../../../BRAND.md#writing), [technical plan](../../planning/FINAL_PLAN.md) and [VoiceGuard evaluation](https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic). The underlying team report is in [the VoiceGuard README](../../../../../voice-guard-hashim/README.md) at lines 86–106 and 198.
- The [glossary](../../../GLOSSARY.md) and [architecture decisions](../../adr/) govern slides 3–6. VoiceGuard runs on CPU today. The team is aiming for the Hexagon NPU. Sarvam receives audio and Gemini receives text. Memory is encrypted on the phone.

## Rebuild

Run `bash src/render.sh` with `NODE_PATH` pointing to PptxGenJS 4, `PPTX_SKILL` to the pptx skill and `PYTHON` to the environment described in the script. Add `--reuse-art` to keep existing artwork. [Deck source](src/build_deck.js) contains the speaker notes. [Artwork](src/art.js) and [screen renderer](src/assets.py) use local Geist fonts, the CallSathi logo and [stack and UI icons](src/icons/sources.json). The build embeds Geist and Geist Mono, validates the PowerPoint, checks the counts and exports PDF and PNGs.
