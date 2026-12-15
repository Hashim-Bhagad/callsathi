# CallSathi brand guide

CallSathi uses VoiceGuard's **"Signal"** theme, which is true black with a single amber accent. The source is `/home/hashim/voice-guard-hashim/frontend/src/index.css` and `frontend/design/BRIEF.md`. Use this guide for both the Flutter app and the presentation.

## Feel
A **precision instrument**, not a minimal app. It's dark and technical: dense where the data is real, generous with space everywhere else. VoiceGuard's references were a studio VU meter in a dark control room, an oscilloscope trace, Nothing-phone dot-matrix glyphs, and the title card of a heist film.

## Colours

| Token | Hex | OKLCH | Use |
|---|---|---|---|
| `ink-0` | #050505 | 0.115 0 0 | Page background |
| `ink-1` | #111111 (approx.) | 0.150 0 0 | Raised surface: cards, sheets |
| `ink-2` | #1A1A1A (approx.) | 0.183 0 0 | Overlays and fields |
| `ink-3` | #222222 (approx.) | 0.219 0 0 | Control fill |
| `ink-4` | #2B2B2B (approx.) | 0.262 0 0 | Control hover, segmented controls |
| `ink-line` | #262626 (approx.) | 0.241 0 0 | Field borders |
| `paper` | #EDEDED | 0.946 0 0 | Primary text |
| `grey-500` | #8F8F8F (approx.) | 0.648 0 0 | Secondary text (6.2:1 contrast on the page) |
| `grey-700` | #5E5E5E (approx.) | 0.477 0 0 | Decorative only, **never text** |
| `amber-500` | **#FFB224** | 0.817 0.164 75.8 | **The accent**: the main action, focus, links, live meters |
| `amber-600` | #FF7A1A | 0.724 0.187 48.9 | The hot top of a meter only |
| `amber-ink` | #2A2108 (approx.) | 0.184 0.038 85.8 | Text on amber (10.4:1) |
| `red-500` | #FF4D4D | 0.673 0.215 25 | Danger: **Likely scam** |
| `yellow-400` | #F5E663 | 0.913 0.151 102.8 | Warning: **Be careful** |
| `mint-400` | #7FD1B9 | 0.801 0.088 173.3 | Success: **Looks real** |

- **Borders:** white at 9% opacity. **Separators:** white at 7%.
- **Glass:** white at 4.5% fill, 10% edge, 9% top highlight, with a 20px blur and 140% saturation.
- Values marked "approx." are hex conversions of the OKLCH originals. The OKLCH values are the source of truth.

**Colour rules**
- **Amber is never a warning.** It means "act here" or "live". Status colours are kept at least 27° of hue away from amber, so it never reads as caution.
- **Trust levels:** mint for Looks real, yellow for Be careful, red for Likely scam. Each always comes with its words and an icon, never colour alone.
- **One filled amber action per screen.**
- **No gradient text and no neon glows.**

## Type

| Role | Font | Where |
|---|---|---|
| Text | **Geist** (variable, 100–900) | Body, buttons, everything by default |
| Data | **Geist Mono** | Numbers, phone numbers, timestamps, amounts, labels |
| Readouts | **Geist Pixel** (Square) | Big live numbers: the trust meter readout, liveness digits |
| Headlines | **Geist Pixel Grid** | Display headlines only (deck titles, onboarding hero) |

- The font files are in `/home/hashim/voice-guard-hashim/frontend/public/fonts/` (woff2). For Flutter, use TTF or OTF versions from the Geist release. Geist is under the SIL Open Font License.
- Turn on the stylistic sets `ss01` and `cv11`. Use tabular figures for anything numeric.
- **Label style:** Geist Mono, 11px, 0.08em letter-spacing, uppercase, in `grey-500`. Use it for small captions like "TRUST CHECK" or "LIVE".

## Shape and surfaces
- **Corner radius:** 10px (0.625rem) for cards and fields.
- **Borders:** 1px hairlines.
- **Glass is used on two surfaces only.** In VoiceGuard those were the navigation and the verdict card. In CallSathi they are **the live trust-check overlay during a call** and **the navigation bar**.
- **Film grain:** subtle noise at about 12% overlay opacity, on large hero surfaces only (onboarding, deck title slides).
- **Overlay shadow:** `0 24px 48px -12px black/70%`, `0 2px 8px black/50%`.

## Motion
- **Signature element: the pixel voice bars.** These are stacked square cells that rise and fall. Human speech moves them loosely; a synthetic voice makes them snap rigid. Use them for the live trust meter, the "listening" indicator and the deck's title slide.
- **Stepped animation** (`steps(4–6)`) gives the meters their LED feel.
- Animate only transform, opacity, clip-path and filter.
- **Reduced motion:** fades only, with a static frame of the bars.
- **Touch:** pressed buttons shrink to 0.97.

## Writing
- No em dashes in visible copy. No "01 / 06" counters. At most one small eyebrow label every three sections.
- Use only real numbers, and say which model each one belongs to:
  - **The trained model (fp32, on a computer):** 2.97% EER and 0.996 ROC-AUC on 3,733 held-out test clips.
  - **The phone build (int8):** 5.42% EER, and 13 of 16 team clones caught, on a paired 332-clip set. Quote 2.97% for the phone only if a full-precision export passes on the iQOO 16.
  - **Languages:** trained on 5 (Hindi, English, Marathi, Tamil, Bengali). Clone detection has been tested in English and Hindi only.
- Say "on the NPU" only when the On-phone AI screen shows the model on the iQOO 16's NPU (QNN HTP). Otherwise say "runs on the phone".
- Plain, short, direct.

## Flutter mapping (starting point)
- `ColorScheme.dark` mapping:
  - `surface` = `ink-1`
  - `onSurface` = `paper`
  - `primary` = `amber-500`
  - `onPrimary` = `amber-ink`
  - `error` = `red-500`
  - `outline` = white at 9%
  - the scaffold background is `ink-0`
- **Custom extension:** `TrustColors(looksReal: mint-400, beCareful: yellow-400, likelyScam: red-500)`.
- **Fonts:** `fontFamily: 'Geist'`, plus `Geist Mono` for numbers and `GeistPixel` for readouts.
- **Theme:** dark only.

## Logo
VoiceGuard's logo isn't reused. CallSathi needs its own mark, ideally built from the pixel voice bars (for example, bars that form a speech bubble or a "C"), in amber on black.
