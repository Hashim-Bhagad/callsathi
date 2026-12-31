<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/deck/logo/callsathi-lockup.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/deck/logo/callsathi-lockup-on-black.svg">
  <img alt="CallSathi" src="docs/deck/logo/callsathi-lockup-on-black.svg" width="280">
</picture>

<h3>Knows who's real. Remembers every call.</h3>

<p>
  An Android call companion that checks whether the voice on a call is real<br>
  and turns every call into encrypted, searchable Memory.
</p>

<p>
  <a href="https://github.com/Hashim-Bhagad/callsathi/actions/workflows/ci.yml"><img src="https://github.com/Hashim-Bhagad/callsathi/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/Flutter-3.50.3-FFB224?style=flat&labelColor=111111" alt="Flutter 3.50.3">
  <img src="https://img.shields.io/badge/Dart-3.14.3-FFB224?style=flat&labelColor=111111" alt="Dart 3.14.3">
  <img src="https://img.shields.io/badge/Android-10%2B%20(API%2029%2B)-7FD1B9?style=flat&labelColor=111111" alt="Android 10+">
  <img src="https://img.shields.io/badge/iQOO%20Builders%20Cup%202026-Productivity-EDEDED?style=flat&labelColor=111111" alt="iQOO Builders Cup 2026 · Productivity">
</p>

<p>
  <a href="#demo-and-screens">Demo &amp; Screens</a> &middot;
  <a href="#features">Features</a> &middot;
  <a href="#architecture">Architecture</a> &middot;
  <a href="#models-and-measurements">Models</a> &middot;
  <a href="#status">Status</a> &middot;
  <a href="#build-and-test">Build &amp; Test</a> &middot;
  <a href="#documentation">Docs</a>
</p>

<p>
  <a href="https://github.com/Hashim-Bhagad/callsathi/releases/download/v0.2.100/callsathi-v0.2.100-arm64-download.apk"><img src="https://img.shields.io/badge/Download%20APK-v0.2.100-FFB224?style=for-the-badge&labelColor=111111" alt="Download the APK, v0.2.100"></a>
  <a href="https://github.com/Hashim-Bhagad/callsathi/releases/tag/v0.2.100"><img src="https://img.shields.io/badge/Release%20notes-both%20APKs-7FD1B9?style=for-the-badge&labelColor=111111" alt="Release page with both APKs"></a>
</p>

<img src="docs/images/stats.svg" alt="CallSathi at a glance: 100 of 100 user stories, 21 features, a 461 million weight voice model, 0.09 percent error on clean audio, 73 ms on the NPU" width="100%">

</div>

---

## Why CallSathi

Across India, shop owners, brokers, contractors, delivery coordinators, recruiters, and freelancers run their business on phone calls. Two daily problems collide on the same phone line:

1. **Voice-clone and OTP scams.** Every Unsaved person calling could be a new customer or a scammer using an AI voice clone, an arrest threat, or a KYC expiry script. Families face the same risk with elderly parents.
2. **Forgotten rates, dates, and Promises.** Prices, quantities, and delivery Promises are said once on a call and never written down. Numbers go unsaved, so *"the tile supplier"* or *"the dakiya"* cannot be found a week later, and disputes end in *"I never said that."*

**CallSathi handles both halves in one Android app.** While you talk, a live **Trust check** scores the Other party's voice on the phone and flags scam talk with quoted reasons. After the call, every conversation becomes encrypted **Memory** on your phone: searchable by role or topic, with Promises both ways, draft Tasks, WhatsApp recaps, Proof clips, and cited answers.

<div align="center">
  <img src="docs/images/call-flow.svg" alt="What CallSathi does before, during and after a call" width="100%">
</div>

---

## Demo and Screens

<div align="center">
  <a href="https://github.com/Hashim-Bhagad/callsathi/releases/download/v0.1.0-demo/CallSathi_demo_final.mp4"><img src="docs/images/demo/poster.jpg" alt="Watch the full CallSathi demo, 8 minutes 9 seconds" width="720"></a>
</div>

> **Try the app:** the [**v0.2.100 release**](https://github.com/Hashim-Bhagad/callsathi/releases/tag/v0.2.100) has two arm64 APKs for phones with Android 10 or newer. The release page lists what to allow on first run. [**Download the link-install APK**](https://github.com/Hashim-Bhagad/callsathi/releases/download/v0.2.100/callsathi-v0.2.100-arm64-download.apk) straight from your phone.
>
> - **From a link: `callsathi-v<version>-arm64-download.apk`.** Download it in the browser or a chat and open it. In India, Google Play Protect blocks any app installed this way that asks to read SMS or runs an accessibility service, so this version leaves those out. It has no OTP shield, does not text your Emergency contact by itself, and has no accessibility service. To hear calls, turn on "Hear both voices without the speaker" in Settings (needs the free Shizuku app), or put the call on speaker. Settings says what is left out, in place.
> - **Over USB: `callsathi-v<version>-arm64.apk`, the full version.** Everything, including the OTP shield and the SMS to your Emergency contact. Play Protect blocks it when it is opened from a download, so install it from a computer: `adb install callsathi-v<version>-arm64.apk`.
>
> Both are the same app with the same signing key: install one over the other to switch, and Memory stays.

<div align="center">
  <img src="docs/images/apk-choice.svg" alt="Two APKs: install from a link, or over USB" width="100%">
</div>

> **Watch the demo:** the full 8-minute demo is [**`CallSathi_demo_final.mp4`**](https://github.com/Hashim-Bhagad/callsathi/releases/download/v0.1.0-demo/CallSathi_demo_final.mp4). The first demo, `CallSathi_demo.mp4`, and the individual clips are on the [**`v0.1.0-demo` GitHub Release**](https://github.com/Hashim-Bhagad/callsathi/releases/tag/v0.1.0-demo).
> *Note: the demo was recorded on an Android x86_64 emulator against the local [`tools/mock_cloud`](tools/mock_cloud/README.md) stand-in. Live calls have since run on two real phones (see [Status](#status)). The iQOO 16 itself is not tested yet.*

### Demo walkthrough

Frames from the full demo video: one shop owner, one working day. Every shot is labelled *"Recorded on an Android emulator. Sample data and scripted test calls."*

<table align="center">
  <tr>
    <td align="center" width="33%"><img src="docs/images/demo/inquiry-brief.jpg" alt="A new inquiry with a brief and a call-back time"><br><sub><b>New inquiry</b><br>Brief, budget and a call-back at 3:30</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/ask-with-sources.jpg" alt="Ask: 12,000 rupees for 20 boxes, with sources"><br><sub><b>Ask, with sources</b><br>"₹12,000 for 20 boxes", linked to the call</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/rate-change.jpg" alt="Rate-change card: earlier rate 60 rupees per kg"><br><sub><b>Rate-change alert</b><br>"Earlier ₹60/kg" on the live card</sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><img src="docs/images/demo/compare-quotes.jpg" alt="Compare quotes: two steel suppliers 4,000 rupees apart"><br><sub><b>Compare quotes</b><br>Two suppliers, ₹4,000 apart, freight flagged</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/why-flagged.jpg" alt="Why was this call flagged: quoted scam reasons"><br><sub><b>Why was this call flagged?</b><br>Likely scam, with the caller's own words</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/voice-models.jpg" alt="Voice models screen showing VoiceGuard Pair v0.4"><br><sub><b>VoiceGuard Pair v0.4</b><br>Pick the model, see its numbers</sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><img src="docs/images/demo/slack-mismatch.jpg" alt="Slack says 6,000 rupees, the call said 5,000"><br><sub><b>₹5,000 or ₹6,000?</b><br>Slack vs the call, with an Ask Ramesh draft</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/calendar-review.jpg" alt="Three dates to review before adding to Google Calendar"><br><sub><b>Google Calendar</b><br>You review the dates before anything is added</sub></td>
    <td align="center" width="33%"><img src="docs/images/demo/home-widget.jpg" alt="Home screen widget: one promise due today, Call Vikram"><br><sub><b>Home screen widget</b><br>One promise due, Call Vikram in one tap</sub></td>
  </tr>
</table>

<details>
<summary><b>Two more frames:</b> two prices in one call, and the first voice warning</summary>
<br>
<table align="center">
  <tr>
    <td align="center" width="50%"><img src="docs/images/demo/two-prices-one-call.jpg" alt="Two prices picked out of one call"><br><sub><b>Two prices in one call</b><br>Tiles ₹59/sq ft and steel ₹60/kg</sub></td>
    <td align="center" width="50%"><img src="docs/images/demo/unusual-voice.jpg" alt="Unusual voice warning preview"><br><sub><b>Unusual voice</b><br>The first, softer warning level (simulated state)</sub></td>
  </tr>
</table>
</details>

### During the call: live Trust check and safety

<table align="center">
  <tr>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/overlay_card_quick_answer.png" alt="Live overlay: Looks real with Pitch mode and Quick answer" width="210"><br>
      <sub><b>Looks real + Pitch &amp; Quick answer</b><br>Live overlay on a business call</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/overlay_card_be_careful.png" alt="Live overlay: Be careful with AI-voice meter" width="210"><br>
      <sub><b>Be careful</b><br>AI-voice meter + plain reasons</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/overlay_card_likely_scam.png" alt="Live overlay: Likely scam with quoted OTP request" width="210"><br>
      <sub><b>Likely scam</b><br>Quoted scam talk + Live check</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/otp_shield.png" alt="OTP shield full-screen warning" width="210"><br>
      <sub><b>OTP shield</b><br>Full-screen warning on risky calls</sub>
    </td>
  </tr>
</table>

### Before and after the call: Memory, Promises, and Ask

<table align="center">
  <tr>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/home.png" alt="Home with one To do list, a Likely scam on top, and Your lists" width="210"><br>
      <sub><b>Home</b><br>One To do list: who to call back &amp; why</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/call_detail_business.png" alt="Call detail with English summary, Promises, and WhatsApp recap" width="210"><br>
      <sub><b>Call detail</b><br>Summary, Promises &amp; WhatsApp recap</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/ask_answer.png" alt="Ask Memory screen with cited answer and timestamp chips" width="210"><br>
      <sub><b>Ask Memory</b><br>Cited answers with call timestamps</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/promises.png" alt="Promises tracker showing You owe, Owed to you, and clash warning" width="210"><br>
      <sub><b>Promises &amp; clashes</b><br>Both ways + schedule conflict alerts</sub>
    </td>
  </tr>
</table>

<details>
<summary><b>More screens:</b> scam call timeline, Person profile, On-phone AI readout, and first-run consent</summary>
<br>
<table align="center">
  <tr>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/call_detail_scam.png" alt="Scam call detail with Trust check timeline" width="210"><br>
      <sub><b>Scam call timeline</b><br>Every reason &amp; action logged</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/person.png" alt="Person profile for Ramesh, tile supplier" width="210"><br>
      <sub><b>Person profile</b><br>Role, open Promises &amp; past Calls</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/on_phone_ai.png" alt="On-phone AI screen showing model ID, latency, and SQLite cipher" width="210"><br>
      <sub><b>On-phone AI</b><br>Model, provider, ms &amp; cipher</sub>
    </td>
    <td align="center" width="25%">
      <img src="app/test/screenshots/goldens/onboarding_1.png" alt="Onboarding first-run disclosure screen" width="210"><br>
      <sub><b>First-run consent</b><br>Plain disclosure &amp; opt-in toggle</sub>
    </td>
  </tr>
</table>
</details>

---

## Features

### Before the call
- **Caller brief in under 300 ms.** Kotlin `CallScreeningService` reads the incoming or outgoing number without blocking or delaying the call. Known People show their last talk in one line, open Promises both ways, and the last amount mentioned from precomputed `person.brief_json` (zero model calls at ring time).
- **Unsaved person recognition.** Numbers you never saved still surface as *"Probably: Raju, courier (2 calls, last on Dec 3)"*.
- **Private person gate first.** Family and friends chosen as Private people are checked by `HMAC-SHA256` before anything starts. On their calls only the on-phone voice check runs: no database row, no recording, no transcript, and no upload, and the overlay appears only if that check warns.
- **Missed-call triage.** Missed calls are ranked by what is pending with each Person, not just by timestamp.
- **New inquiries and call-backs.** A first call from someone new becomes an inquiry: live text shows while the summary is still on its way, then a brief, a call-back time, and a place on today's call-back list.

### During the call: the Trust check

<div align="center">
  <img src="docs/images/trust-levels.svg" alt="The three Trust levels: Looks real, Be careful, Likely scam" width="100%">
</div>

- **VoiceGuard on the phone.** Scores contiguous 4.04 s (64,600-sample) windows of loudspeaker audio on the phone using ONNX Runtime, behind energy VAD, clipping, and 400 Hz ringback gates with k-of-n smoothing. Runs on every call, including Saved contacts and Private people, and keeps running offline.
- **Scam-talk check.** On calls with an Unsaved person (or on a Saved contact when you tap *"Check what they're saying"*, or turned on *Help during calls* for them, per [ADR-0007](docs/adr/0007-user-can-stream-a-saved-contact.md)), live codemix speech-to-text from Sarvam passes through a local lexicon and a second-stage Fireworks GLM 5.3 Flash check (4 s budget). Things you say yourself (*"I will never share my OTP"*) never count against the Other party.
- **16 scam scenarios in the live check.** App install, job fee, investment, power bill, digital arrest, KYC and more.
- **"Payment details changed" pattern.** A caller who says their bank account or UPI ID has changed gets *Be careful*. With urgency, secrecy, pressure to pay today, or a new number claiming to be someone you know, it becomes *Likely scam*. A first-time share of payment details, such as a supplier sending their UPI ID for an invoice, does not count.
- **Call back on a number you already trust.** On these warnings the overlay offers *"Call Ramesh on the saved number"* for a Saved contact, or *"Call back on a number you already trust"* otherwise. After you hang up it opens your dialer with the saved number, or your contacts to pick from. CallSathi never dials for you and never ends your call.
- **Feel it at your ear.** Two short taps when the level rises to *Be careful*, three long ones for *Likely scam*, once per rise. A heads-up notification shows the level and one short plain reason, never words from the call. Turn the taps off with *Vibrate on warnings* in Settings.
- **Three Trust levels on the overlay:**

| Trust level | Colour | Rule |
|---|---|---|
| **Looks real** | Mint (`#7FD1B9`) | Voice and talk show no scam signs so far. CallSathi keeps checking. |
| **Be careful** | Yellow (`#F5E663`) | AI voice alone (*"Many genuine businesses use AI voices"*), urgency or secrecy alone, or a Saved contact whose voice sounds AI-made. |
| **Likely scam** | Red (`#FF4D4D`) | Strong scam talk from the Other party: an OTP/PIN/password request, an arrest threat, a remote-access app, a KYC expiry scam, urgency + secrecy + money, changed payment details + urgency, secrecy or a new number, or an AI voice + money/credentials. |

  Every Trust level is shown with its words, an icon, and quoted reasons (never colour alone). CallSathi never ends your call and always suggests hanging up and calling back on the official number on yellow and red states.
- **Live check.** One tap shows 4 random digits and a colour word for the Other party to repeat within 30 s, returning *Passed*, *Failed*, or *Inconclusive*. Passing clears a voice-only *Be careful*; failing raises at most *Be careful*.
- **OTP shield and Emergency contact.** When an OTP SMS arrives during a risky call (or a financial OTP arrives on a call with an Unsaved person), a full-screen warning with strong alarm-usage vibration tells you not to read it out. Delivery and parcel OTPs are ignored, and OTP codes are never stored or forwarded. If *Likely scam* holds for 5 s, CallSathi sends one SMS to your chosen Emergency contact.
- **Detail chips and Pitch mode.** Amounts, dates, quantities, and phone numbers appear as one-tap save chips during the call. With Pitch mode on, your pitch Notes highlight the section matching the conversation, alongside one-tap **Quick answer** from Memory.
- **Two voice warning levels.** A soft *Unusual voice* prompt asks you to check who is calling; the stronger *Be careful* level follows when the voice evidence is firmer. Each shows why in plain words.
- **Rate-change alert and rate lookup.** When a price differs from an earlier call, the live card shows it (*"Earlier ₹60/kg"*). For a public rate (for example TMT steel in Pune), CallSathi suggests a lookup and runs it only if you say yes. The result is a cited price range, or an honest *no answer*.
- **Hear both voices without the speaker.** An optional Settings switch ("Hear both voices without the speaker") uses the free Shizuku app; without it, put the call on speaker.

### After the call: Memory, Promises, Tasks, Notes, and Ask
- **Diarized transcript and digest.** CallSathi finds the dialer's recording (or falls back to live capture), sends it to Sarvam Batch for speaker-separated turns in Hindi, English, Marathi, Tamil, or mixed language, chunks it into 20 to 45 s Passages, and runs one Fireworks DeepSeek V4.1 Flash call for English rewrites, a 3-line summary, entities, Promises, and a ready-to-send WhatsApp recap. Original transcripts stay verbatim for quotes ([ADR-0002](docs/adr/0002-memory-indexed-in-english.md)).
- **Promises, Tasks, and clash checks.** Tracks Promises both ways (*You owe* vs *Owed to you*), warns when Promises clash on the same day, powers a home-screen Promises widget, and turns Promises you owe into draft **Tasks** for your calendar or to-do list only when you tap confirm.
- **Notes and Proof clips.** Write Notes directly into Memory (and mark them as Pitch Notes). From any Call that still has audio, cut a lossless 10 s **Proof clip** (`MediaExtractor` + `MediaMuxer`) with its transcript quote; creating a Proof clip pins that Call so its audio is kept past 30 days.
- **Ask with citations.** Ask across all calls and Notes by text or voice (*"What did the tile guy quote?"*). A Genkit agent loop (up to 4 rounds, 15 s, 11 tools) runs hybrid search (SQLite FTS5 BM25 + `sqlite-vec` KNN fused with RRF, `k = 60`). Every answer cites `[[p:ID]]` or `[[n:ID]]` from tool results; made-up citation ids are dropped, and a number no cited source supports is marked "(unverified)". Every action tool (`create_task`, `add_event`, `draft_message`) produces a preview card the User confirms.
- **Topics.** Calls about the same thing are grouped across People under one title, on the phone and without a model: who said what, newest first. When two suppliers quoted for it, their quotes are compared right there.
- **In-call tips.** Without being asked, and from the phone's own Memory: a later date than they promised before, or different GST, freight, advance or credit terms, as two facts side by side (*"Last time: Friday 9 Jan. Now: Monday 12 Jan."*); whether the dates this Person gave before were kept, what you already promised for that day, a lower price from someone else, and the terms nobody has said yet. When the call is wrapping up and a price was said, one card, **Before you hang up**, lists what was said, what changed since last time, and what to ask about. Each tip opens as text on the call overlay by itself, even when the overlay is small, and can also be spoken in the User's earbuds (off by default).
- **Compare quotes.** Two suppliers side by side: price per kg, the total for the quantity, and what each one did not mention (freight, GST). *"₹4,000 apart. What about freight?"*
- **Slack check.** When Slack is connected, CallSathi compares what was said in chat with what was said on the call. A mismatch (₹5,000 on the call, ₹6,000 in Slack) shows a card and an *Ask Ramesh* draft that you copy and send yourself. The demo uses a clearly labelled sample.
- **Google Calendar.** *Add upcoming to Google Calendar* lists dated Promises and Tasks for review. Only the ones you tick are added, after you grant calendar permission.

### Privacy and data boundaries

| Data | Where it lives / goes | How it is protected |
|---|---|---|
| **Memory** (calls, transcripts, rewrites, vectors, People, Promises, Notes, Ask history) | **On the phone only.** There is no cloud database ([ADR-0006](docs/adr/0006-memory-stored-only-on-phone.md)). | One encrypted SQLite file (`SQLite3MultipleCiphers`); key stored in Android Keystore. |
| **Call audio & Proof clips** | **On the phone only** (except speech-to-text below). | Encrypted at rest in an AES-256-GCM audio vault (64 KiB authenticated records; key in Android Keystore). Auto-deleted after 30 days unless pinned. |
| **VoiceGuard AI-voice check** | **On the phone** ([ADR-0005](docs/adr/0005-only-voiceguard-runs-on-device.md)). | Runs locally via ONNX Runtime; works offline (capped at *Be careful*). |
| **Speech-to-text** | **Sarvam API** (`saaras:v4`, [ADR-0003](docs/adr/0003-speech-to-text-via-sarvam-api.md)). | Live audio only for Unsaved persons (or Pitch mode / a tap or *Help during calls* on Saved contacts); after-call audio for diarized transcription. Disclosed on first run. When Sarvam is down or out of credit, public builds send after-call audio through the key proxy and the gateway below to Microsoft `mai-transcribe-2.5`, then ElevenLabs `scribe-v2`, asking for hosts that don't keep it. |
| **Summaries, scam confirmation, Ask & embeddings** | **Open models online** (text only, [ADR-0009](docs/adr/0009-language-models-via-fireworks.md)): the hackathon's AI gateway (Reskilll, OpenRouter) first, then Fireworks AI, then Cloudflare Workers AI for chat. | Gateway requests only go to hosts that say they neither store nor train on the text. Fireworks stores nothing for open models by default. What the gateway itself logs is not known. |
| **The key proxy in public builds** | **A Cloudflare Worker** ([`tools/cloud_proxy`](tools/cloud_proxy/README.md)) passes the two kinds of request above to Sarvam and the AI services, so the APK holds no provider keys. | It keeps no request content: it stores only a daily request count per provider, and logs only the route type, status and time taken. After-call audio goes straight to Sarvam's storage. Only a recording for the backup speech-to-text passes through the Worker, which does not store it. |
| **Consent & Private people** | **Opt-in on first run** (aligned with India's DPDP Act 2023). | Private people (starred contacts pre-ticked) are matched by `HMAC-SHA256` first: their calls get only the on-phone voice check, and nothing is stored or sent. Deleting a Person cascades across SQLite, FTS5, `vec0`, and Ask history. |

---

## Architecture

<a href="docs/architecture/callsathi-architecture.html">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/architecture/callsathi-architecture-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/architecture/callsathi-architecture.png">
    <img alt="CallSathi system architecture diagram" src="docs/architecture/callsathi-architecture.png" width="100%">
  </picture>
</a>

<sub>Open the interactive diagram in <a href="docs/architecture/callsathi-architecture.html"><code>docs/architecture/callsathi-architecture.html</code></a>.</sub>

### One Android app, three Flutter engines
- **Guard engine (Dart brain isolate in a microphone foreground service):** owns active call sessions, audio capture, VoiceGuard, live Trust check fusion, OTP shield, Emergency-contact alert, and the resumable post-call ingestion job queue. Keeps running with the app closed.
- **Overlay engine:** stateless renderer (`flutter_overlay_window`, with an opt-in Kotlin `TYPE_ACCESSIBILITY_OVERLAY` fallback). Receives `TrustState` at 5 Hz or less; never opens SQLite or handles raw audio.
- **App engine:** screens (Riverpod + `go_router`), Ask agent loop, and User edits. Shared state with the Guard engine is encrypted SQLite in WAL mode only.

### How a call flows

```mermaid
sequenceDiagram
    autonumber
    participant Other as Other party
    participant Android as Android / Kotlin
    participant Guard as Guard brain + VoiceGuard
    participant Cloud as Sarvam & Fireworks AI
    participant Mem as Encrypted Memory (SQLite + Vault)
    participant App as App UI / Ask Agent

    Other->>Android: Rings / answers call
    Android->>Guard: CallScreeningService (number < 100 ms)
    Guard->>Mem: Private gate (HMAC-SHA256) + brief_json lookup
    Guard-->>App: Caller brief (< 300 ms) & pre-load VoiceGuard

    rect rgba(255, 178, 36, 0.08)
    Note over Other,Cloud: During the call (live lane, speaker on)
    Android->>Guard: 16 kHz PCM16 stream (Accessibility mic exemption)
    Guard->>Guard: 4.04 s windows -> VoiceGuard (ONNX on phone)
    opt Unsaved person or Pitch mode
        Guard->>Cloud: Stream PCM -> Sarvam realtime (saaras:v4 codemix)
        Cloud-->>Guard: Partial & final transcript segments
        Guard->>Cloud: 20 s text window -> Fireworks GLM 5.3 Flash confirm
        Cloud-->>Guard: Confirmed scam signals & detail chips
    end
    Guard-->>App: Trust level + quoted reasons -> Overlay (<= 5 Hz)
    end

    rect rgba(127, 209, 185, 0.08)
    Note over Android,Mem: After the call (resumable job queue)
    Android->>Guard: Dialer M4A recording (or live WAV fallback)
    Guard->>Mem: Seal audio in AES-256-GCM vault (30 d expiry)
    Guard->>Cloud: Sarvam Batch (diarized turns) -> DeepSeek V4.1 Flash digest -> Qwen3 embeddings
    Cloud-->>Guard: Passages, English rewrites, Promises, recap, 768-d vectors
    Guard->>Mem: Single transaction (SQLite3MultipleCiphers + FTS5 + sqlite-vec)
    end

    App->>Mem: Ask question -> Hybrid search (FTS5 BM25 + sqlite-vec KNN, RRF)
    App->>Cloud: DeepSeek V4.1 Flash tool loop (<= 4 rounds, 15 s, 11 tools)
    Cloud-->>App: Answer with [[p:ID]] citations & draft cards
```

---

## Models and Measurements

### VoiceGuard Pair v0.4 (on-phone AI-voice detector)

<div align="center">
  <img src="docs/images/voiceguard-pair.svg" alt="How VoiceGuard Pair v0.4 scores a call: Spectra-AASIST and w2v-BERT, averaged" width="100%">
</div>

VoiceGuard Pair is two detectors that score the same 4.04 s window, with their scores averaged. **Spectra-AASIST** is an XLS-R 300M speech encoder (24 transformer layers) with an AASIST classifier head. **w2v-BERT 2.0**, cut down to 6 layers, has its own classifier head. Together they hold about **461 M weights**.

- **Shipping model (default):** `voiceguard-pair-v0.4-int8.onnx` (`635,151,801 bytes`, ~635 MB), downloaded once on Wi-Fi from [Hugging Face (`Hashim-Bhagad/voiceguard-xlsr-aasist-indic`)](https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic), pinned to commit `e4f829c9b4fbd8236738197ce26ef47312a01808` and SHA-256 `e300d14264ba23187c010d63d039a471ca098db9434d66a3120c837ac11dce14`, with ranged resume. It runs on the phone CPU.
- **NPU build:** the same pair compiled to FP16 for the Hexagon NPU (QAIRT 2.53, `model.bin` `989,261,824 bytes`). It is on by default on the iQOO 16's SM8975, with fallback to the int8 CPU file. It reads the same as the CPU model (no offset), so both use the same thresholds.
- **Earlier models stay as fallbacks:** XLS-R + AASIST int8 (356 MB) and the bundled `aasist-l-indic-v0.1` (0.77 MB). Settings has a *Voice models* screen to switch between them.
- **Licence:** CC-BY-NC-4.0 (trained partly on non-commercial datasets). A commercial release needs retraining on commercially licensed data.

*Our internal test, not final.* These numbers come from our own held-out test sets and hosted chips. Whole AI tools, whole datasets and whole speakers were kept out of training and used only for testing. Team voices and our own voice clones are test only.

#### How we trained it

<div align="center">
  <img src="docs/images/voiceguard-training.svg" alt="Training data grew from 6,646 clips in v0.1 to 78,573 in v0.4" width="100%">
</div>

v0.4 fine-tunes the v0.2 pair on **78,573 clips (59,940 for training)**, adding real loudspeaker re-recordings (ReplayDF and EchoFake) and real call-app audio (RTCFake). We simulate the phone line (AMR, G.711 and Opus codecs, packet loss, WebRTC noise suppression) and the loudspeaker. Five rounds ran on Google Colab (L4 and T4) and Kaggle GPUs, about 58 Colab units for v0.4. The model sees 4 s of each clip, which is about **67 hours** of audio as the model sees it (we did not measure the full length of the source clips; ReplayDF alone is 132 h and EchoFake 126 h).

#### How well it works

<div align="center">
  <img src="docs/images/voiceguard-eer.svg" alt="Error rate on eight test sets for v0.2 and v0.4" width="100%">
</div>

| Test (EER, lower is better) | v0.2 | **v0.4** |
|---|---:|---:|
| Clean audio | 0.36% | **0.09%** |
| Phone codec | 1.78% | **0.96%** |
| Real loudspeaker re-recording (ReplayDF) | 7.0% | **3.3%** |
| Real loudspeaker (EchoFake) | 3.9% | **3.3%** |
| Simulated speakerphone | 9.1% | **6.4%** |
| Simulated mobile call | 14.4% | **8.5%** |
| ElevenLabs v4, unseen voices, speaker then call | 33.1% | **7.6%** |
| Real app calls (RTCFake) | 3.8% | **3.7%** |

<div align="center">
  <img src="docs/images/voiceguard-results.svg" alt="With the app rule, 96 percent of AI calls caught on real loudspeaker recordings and 0 percent of real callers flagged; 73 ms on the NPU against 376 ms on the CPU" width="100%">
</div>

- **With the app's rule** (2 of the last 3 windows over the bar), v0.4 catches **96%** of AI calls on real loudspeaker recordings and flags **0%** of 630 real callers. On simulated speakerphone it catches 88%. On real app calls, 2.2% of real people are flagged.
- **Speed (Qualcomm AI Hub, Snapdragon 8 Elite Extreme Gen 6, the iQOO 16 chip):** **73 ms** per window on the NPU against **376 ms** on the CPU. This was measured on a hosted chip, not on a real iQOO 16 yet.
- **Still to do:** v0.4 is the retrain that followed our Dec 18 phone test, where cloned voices played through a loudspeaker into a real call were rated as human. It has not been re-run on a live call yet.

<details>
<summary><b>Earlier builds:</b> XLS-R + AASIST v0.1 measurements</summary>
<br>

The first model, `xlsr-aasist-indic-v0.1`, is an XLS-R + AASIST anti-spoofing model fine-tuned on 5 languages: **Hindi, English, Marathi, Tamil, and Bengali** (voice-clone detection was tested in **English and Hindi only**). Its int8 build is `356,479,443 bytes` (~356 MB), pinned to commit `ad9f1a070b0a9c75579e74c425c75f037b088594` and SHA-256 `b2bc16f41eee06a4a345bdd549d6ec85f3945695f28660447181668ba2511f65`.

| Build | Where measured | Result | Notes |
|---|---|---|---|
| **VoiceGuard fp32** (trained model) | Computer (held-out set) | **2.97% EER**, **0.996 ROC-AUC** | 3,733 held-out test clips |
| **VoiceGuard int8** (shipping phone build) | Paired evaluation set | **5.42% EER**, **13 / 16** team clones | 332-clip paired set; runs on phone CPU now. Note: int8 reads lower on x86 (emulator/Colab) than on ARM phone CPU, so final thresholds must be fitted on real phone recordings. |
| **VoiceGuard int8 (CPU baseline)** | Qualcomm AI Hub hosted Snapdragon 8 Elite Extreme Gen 6 | **274 ms** / 4 s window, **580 MB** peak | Measured on hosted chip, not on a phone yet |
| **VoiceGuard FP16 (NPU, QNN HTP)** | Qualcomm AI Hub hosted Snapdragon 8 Elite Extreme Gen 6 | **60 ms** / 4 s window, **139 MB** peak (QAIRT 2.53 build) | **In the app, not yet run on a phone.** On by default on the SM8975, with fallback to int8 on the CPU. All 1,265 layers run on the NPU; scored 8/8 AI voices &ge; 0.8 and 0/17 real speakers &ge; 0.5 on a 27-window check; ~0.9 logit offset vs fp32 so it needs its own fitted thresholds. |

</details>

### Speech and language models (cloud APIs)

| Role | Provider & Model | Notes |
|---|---|---|
| Live & after-call STT | **Sarvam** `saaras:v4` | Codemix realtime WebSocket + Batch with speaker diarization ([ADR-0003](docs/adr/0003-speech-to-text-via-sarvam-api.md)). After-call backups: Microsoft `mai-transcribe-2.5`, ElevenLabs `scribe-v2` |
| Post-call digest & Ask agent | **Fireworks AI** `DeepSeek V4.1 Flash` | OpenAI-compatible chat via `openai_dart`; Genkit Dart Ask agent loop, plain-Dart digest & guardrails ([ADR-0009](docs/adr/0009-language-models-via-fireworks.md)) |
| Live scam confirmation & chips | **Fireworks AI** `GLM 5.3 Flash` | Structured JSON within 4 s budget (1.9 s in recorded API check with low reasoning effort) |
| Semantic search embeddings | **Fireworks AI** `Qwen3 Embedding 8B` | 768-d normalised vectors via `openai_dart` (task instruction on queries only) |

---

## Tech Stack

| Layer | Technology |
|---|---|
| **App & UI** | Flutter `3.50.3`, Dart `3.14.3`, Riverpod 3 (no codegen), `go_router`, Geist / Geist Mono / Geist Pixel fonts ([`BRAND.md`](BRAND.md)) |
| **Pure Dart core** | [`packages/callsathi_core`](packages/callsathi_core/pubspec.yaml): brain, Trust check, Memory, ingestion, hybrid retrieval, Ask agent (zero `package:flutter` imports) |
| **Android native (Kotlin)** | `CallScreeningService`, `CallMicService` (accessibility mic exemption), `AccessibilityOverlay` (opt-in fallback), `AudioClipper` (`MediaExtractor`/`MediaMuxer`), `MicBridge` (opt-in `AudioRecord`), `SmsBridge`, `CallLogReader`, `Buzzer`, `BootReceiver`, `PromisesWidgetProvider` ([ADR-0004](docs/adr/0004-flutter.md)) |
| **On-phone AI** | ONNX Runtime with the QNN execution provider (`onnxruntime-android-qnn` 1.29.0, `qnn-runtime` 2.53.0): VoiceGuard Pair v0.4 in FP16 on the Hexagon NPU through a Kotlin host, and as int8 on the CPU (with the earlier XLS-R + AASIST and AASIST-L as fallbacks) through `flutter_onnxruntime` |
| **Encrypted Memory & audio** | `sqlite3` + `SQLite3MultipleCiphers`, FTS5 (with LIKE fallback), `sqlite-vec` (`vec0` KNN with `BlobScanIndex` fallback, [ADR-0008](docs/adr/0008-vector-search-with-sqlite-vec.md)), AES-256-GCM audio vault (`cryptography_flutter`), Android Keystore |
| **Cloud APIs** | Sarvam Saaras v4 (realtime WS + Batch), Fireworks AI (`openai_dart`), Genkit Dart (Ask agent loop) |
| **Testing & CI** | GitHub Actions ([`ci.yml`](.github/workflows/ci.yml)), offline deterministic test doubles, recorded Sarvam/Fireworks fixtures, accessibility & 200% font-scale tests, golden screenshots, [`tools/mock_cloud`](tools/mock_cloud/README.md) |

---

## Status

> **Honest status check (Dec 19, 2026):** "Built" in the table below means coded, wired into the app, and tested off-device. **Real phones so far:** on Dec 16, 2026, a real call on a vivo phone (Android 13) captured call audio with the speaker off through Shizuku. On Dec 18, 2026, real calls on a OnePlus phone (Android 16) ran the full live flow, and the on-phone AI-voice check scored windows on real call audio. Cloned voices played through a loudspeaker into a call were rated as human, so a retrain on real loudspeaker recordings is in progress. **New since then:** 16 scam scenarios in the live check, automatic detection of which audio channel carries the caller, and the "payment details changed" pattern. **Release v0.2.100** ships two APKs (link-install and full USB). **VoiceGuard Pair v0.4** is the default model. **The iQOO 16 itself is not tested yet.** The demo video ran on an x86_64 emulator against `tools/mock_cloud`. Full line-by-line evidence is in [`audit/FEATURE_STATUS.md`](audit/FEATURE_STATUS.md).

### Audit counts

| Source | Built | Partial | Missing | Not code / Deferred / Changed | Total |
|---|---:|---:|---:|---:|---:|
| **SPEC: user stories** | **100** | 0 | 0 | 0 | 100 |
| **SPEC: implementation decisions** | **105** | 2 | 0 | 5 | 112 |
| **SPEC: testing decisions** | **19** | 0 | 0 | 2 | 21 |
| **FINAL_PLAN** | **148** | 0 | 0 | 23 | 171 |
| **ADRs (0001 to 0009)** | **17** | 0 | 0 | 6 | 23 |
| **Decision log** | **54** | 0 | 0 | 23 | 77 |

- **SPEC:** 224 of 233 built (**96%**), including all **100 / 100** user stories.
- **Plan, ADRs, and Decision log:** all **219** active items built, 0 partial, 0 missing.
- **Verified on GitHub CI:** `callsathi_core` passes `dart analyze` and **822 tests**; `app` passes `flutter analyze` and **567 tests** (including tap-target, contrast, 200% text-scale, and golden screenshot checks). The arm64 profile APK with the NPU runtime builds on every merge. The public APK is a signed release build that holds no Fireworks or Sarvam keys: it calls them through the [Cloudflare Worker](tools/cloud_proxy/README.md). Live calls have run on a vivo phone (Android 13) and a OnePlus phone (Android 16), not yet on the iQOO 16.
- **Reviewed and fixed:** three read-only area reviews (screens, live call, after-call and Memory) found 4 Critical and 30 High problems. All of them are fixed in PRs #11 to #15, each with a test. The few items left open need a frozen file, a decision or a phone; [`audit/FEATURE_STATUS.md`](audit/FEATURE_STATUS.md) lists them.

### Still partial or waiting on a real phone
- **VoiceGuard on the NPU (QNN HTP):** built into the app and on by default on the iQOO 16's chip, with fallback to the CPU. For Pair v0.4, Qualcomm AI Hub measured 73 ms per window on the NPU against 376 ms on the CPU. It has not run on a phone yet.
- **Loudspeaker threshold calibration:** the mechanism, Debug override, CSV export, and [`fit_thresholds.dart`](packages/callsathi_core/tool/fit_thresholds.dart) are built; seed thresholds ship for now. On Dec 18, cloned voices played through a loudspeaker into a real call were rated as human; Pair v0.4 is the retrain on real loudspeaker recordings, and it still needs a live-call re-test.
- **On-device checks still to run on the iQOO 16:** live mic capture during a real call (`record` vs Kotlin `AudioRecord`), overlay over the OEM dialer (normal vs accessibility overlay), dialer recording discovery, Keystore + audio vault + Wi-Fi model download, p50/p95 latency, idle CPU (`dumpsys batterystats`), and the Live check second stage against the real API on a device.

---

## Build and Test

You need **Flutter 3.50.3** (**Dart 3.14.3**) and the **Android SDK** (`minSdk 29`, `targetSdk 36`, `compileSdk 37`).

```sh
# Core (pure Dart, runs offline)
cd packages/callsathi_core
dart pub get
tool/fetch_sqlite_vec.sh        # optional: sqlite-vec for vector tests on desktop
dart analyze && dart test

# App (Flutter Android)
cd ../../app
flutter pub get
flutter analyze && flutter test
cp dart_defines.example.json dart_defines.json   # set the Worker origin and app token as below
flutter build apk --profile --dart-define-from-file=dart_defines.json
# The download version (no SMS permissions, no accessibility service): add one define
flutter build apk --profile --dart-define-from-file=dart_defines.json --dart-define=CALLSATHI_DOWNLOAD_BUILD=true
```

For a public APK, [set up the Cloudflare Worker](tools/cloud_proxy/README.md). In `app/dart_defines.json`, set `CLOUD_BASE_URL` to its HTTPS origin and use the same app token in both key fields. Provider keys stay in Worker secrets. For a private build on your own phone, leave `CLOUD_BASE_URL` empty and use your own Fireworks and Sarvam keys. Leave all three fields empty to turn cloud features off. `app/dart_defines.json` is ignored by git. Never commit it, and never share an APK built with provider keys.

To run end to end on an x86_64 Android emulator with no API keys, follow [`tools/mock_cloud/README.md`](tools/mock_cloud/README.md) (build with `CALLSATHI_EMULATOR=1` and `--dart-define=CLOUD_BASE_URL=http://10.0.2.2:8787`).

### Repository layout

```text
callsathi/
  app/                      Flutter app (Android only), screens, platform adapters, Kotlin native modules
  packages/callsathi_core/  Pure Dart core: brain, Trust check, Memory, ingestion, retrieval, Ask agent
  tools/ask_lab/            Dev-only Genkit flow runner and promptfoo evals for Ask (never in the APK)
  tools/cloud_proxy/        Cloudflare Worker for public APKs
  tools/mock_cloud/         Local stand-in for Fireworks AI and Sarvam, for emulator demos without keys
  audit/                    Feature audit against docs/SPEC.md, FINAL_PLAN.md, and ADRs
  docs/                     Spec, plan, ADRs (0001 to 0009), architecture diagram, pitch deck, hackathon docs
  .github/workflows/ci.yml  CI: core and app analyze + tests, Android APK build
  AGENTS.md                 Rules for coding agents working in this repo
  BRAND.md  GLOSSARY.md     Signal theme, writing rules, and exact product terminology
```

---

## How We Work

- **`main` stays green.** Every change goes on its own branch (`feat/...`, `fix/...`, `docs/...`, `chore/...`) and lands via a pull request. No direct pushes to `main`.
- **CI on GitHub Actions.** [`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs `dart analyze --fatal-infos`, `dart test`, `flutter analyze`, and `flutter test` offline, and builds the Android profile APK. Each job runs only when its files change: a PR builds the APK only when the Android host, Gradle setup or dependencies change, and `main` builds it after every code change. Gradle's downloads and build cache are kept between runs.
- **No binaries or secrets in git.** API keys (`dart_defines.json`, `.env`), keystores, large model weights, demo videos, and APKs are never committed. Videos and APKs live in [GitHub Releases](https://github.com/Hashim-Bhagad/callsathi/releases).

---

## Documentation

| Document | Purpose |
|---|---|
| [`docs/SPEC.md`](docs/SPEC.md) | Full v1 build specification (100 user stories, implementation and testing decisions) |
| [`docs/planning/FINAL_PLAN.md`](docs/planning/FINAL_PLAN.md) | Technical plan (wins on any conflict) |
| [`docs/planning/GENKIT_PORT.md`](docs/planning/GENKIT_PORT.md) | Design for the Genkit Dart Ask agent port and promptfoo evals |
| [`docs/hackathon/IDEA.md`](docs/hackathon/IDEA.md) | Product pitch, problem research, and demo script |
| [`audit/FEATURE_STATUS.md`](audit/FEATURE_STATUS.md) | Verified counts of what is built, partial, and awaiting a real phone |
| [`GLOSSARY.md`](GLOSSARY.md) | Exact terms used across the UI, code, and docs |
| [`BRAND.md`](BRAND.md) | Signal theme colours, Geist typography, motion, and writing rules |
| [`AGENTS.md`](AGENTS.md) | Engineering rules and frozen contracts |
| [`docs/adr/`](docs/adr/0009-language-models-via-fireworks.md) | Architecture Decision Records ([0001](docs/adr/0001-on-device-by-default.md), [0002](docs/adr/0002-memory-indexed-in-english.md), [0003](docs/adr/0003-speech-to-text-via-sarvam-api.md), [0004](docs/adr/0004-flutter.md), [0005](docs/adr/0005-only-voiceguard-runs-on-device.md), [0006](docs/adr/0006-memory-stored-only-on-phone.md), [0007](docs/adr/0007-user-can-stream-a-saved-contact.md), [0008](docs/adr/0008-vector-search-with-sqlite-vec.md), [0009](docs/adr/0009-language-models-via-fireworks.md)) |

---

## Credits and Licences

- **VoiceGuard** was fine-tuned by team `daemon` before the hackathon from open-source checkpoints: **XLS-R** (Meta) and **AASIST** (Jung et al. / Clova AI), used as a pre-trained model with attribution.
- **VoiceGuard weights** are licensed under **CC-BY-NC-4.0** (non-commercial). A commercial release requires retraining on commercially licensed data. See the [VoiceGuard model card on Hugging Face](https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic) for training data and licence details.
- **Typography:** the Geist font family is used under the [SIL Open Font License 1.1](app/assets/fonts/OFL-Geist.txt).
- Built by team **daemon** for the **iQOO Builders Cup 2026** (Productivity track). All CallSathi app and core code was written during the hackathon.
