# CallSathi Technical Architecture Plan (Gemini 4 Neon)

> Built for a 2-developer JS/TS-native team shipping in Flutter for Android (Round 2: Samsung A56, iQOO Z3; Final: iQOO 16, OriginOS 7, Android 17, Snapdragon 8 Elite Extreme Gen 6). Domain vocabulary follows `callsathi/GLOSSARY.md`. Unverified specifics are marked `[verify]`.

---

## 1. Architecture overview

CallSathi runs **two audio lanes** (live speakerphone mic + after-call dialer recording), stores **all Memory encrypted on-device** (ADR-0006), runs **only VoiceGuard on the phone** (ADR-0005), and calls **Sarvam Saaras v4** and **Gemini** statelessly over HTTPS/WSS (ADR-0003).

```mermaid
flowchart TB
    subgraph PHONE["Android Phone (iQOO 16 / Samsung A56 / iQOO Z3)"]
        NATIVE["Thin Kotlin Module (~250 LOC)\nCallScreeningService · AudioHelper · MediaExtractor/Muxer"]
        UI["Main UI Isolate (Riverpod · go_router · Signal Theme)"]
        OVL["Overlay Isolate (overlayMain)\nflutter_overlay_window: Brief · Trust check · OTP · Pitch"]
        FGS["Foreground Service Isolate\nflutter_foreground_task · flutter_accessibility_service\nphone_state · another_telephony · record"]
        VG["VoiceGuard ONNX Isolate\nflutter_onnxruntime / ORT-QNN -> QNN HTP / NNAPI / CPU"]
        DBI["Memory & Vector Isolate\nsqflite_sqlcipher AES-256 · FTS5/FTS4 · Float32x4List SIMD"]
        STOR[("Encrypted DB + App-Private Audio/Clips")]
        SYS["Android OS (SAF Dialer Audio · Contacts · Calendar · SMS · Widget)"]
    end
    subgraph CLOUD["Cloud APIs (Stateless)"]
        SAR_WS["Sarvam Saaras v4 WS (Live codemix: Unsaved/Pitch only)"]
        SAR_B["Sarvam Saaras v4 Batch (After-call codemix + diarization)"]
        GEM_F["Gemini 2.5 Flash & Flash-Lite (Ingest · Agent · Live scam check)"]
        GEM_E["gemini-embedding-001 (768-dim MRL)"]
    end
    CRASH["Optional: Firebase Crashlytics (Crash traces only, ₹0)"]

    NATIVE <--> FGS
    FGS <--> OVL
    FGS -->|16kHz PCM16| VG
    VG -->|spoof_prob + EP| FGS
    FGS -->|PCM16 stream| SAR_WS
    SAR_WS -->|codemix text| FGS
    FGS <--> DBI
    UI <--> DBI
    DBI <--> STOR
    FGS -->|dialer audio| SAR_B
    SAR_B -->|diarized JSON| FGS
    FGS --> GEM_F
    UI --> GEM_F
    FGS --> GEM_E
    UI --> GEM_E
    FGS <--> SYS
    UI <--> SYS
    NATIVE <--> SYS
    UI -.-> CRASH
```

**HackTracker fit (60/100 Final points):** VoiceGuard runs neural inference on the iQOO 16 Hexagon NPU (`QNNExecutionProvider`), coordinating 9 phone subsystems (CallScreeningService, AccessibilityService, Overlay, Foreground Mic Service, SMS BroadcastReceiver, SAF Storage, Contacts, Calendar, Home Widget) with observable Agent traces.

---

## 2. Call pipeline

### Before the call
1. **Incoming (`CallScreeningService`, Kotlin):** `onScreenCall` normalizes `handle` to E.164 (`+91XXXXXXXXXX`), calls `respondToCall(..., allow)` in **<20 ms** (avoiding Android's 5 s timeout or ring delay), and dispatches `{phone_e164, direction: 'incoming', ts}` to the Foreground Service.
2. **Outgoing (`phone_state` + `call_log`):** Resolves dialled number on `CALL_STARTED` (fallback: latest `call_log` row `[verify Android 14–17 outgoing number access]`).
3. **Local lookup (<120 ms, offline):** Queries `persons`, latest `calls.summary_en`, and open `promises`:
   - **`Private person` (`is_private = 1`):** Aborts pipeline (no overlay, mic, VoiceGuard, or ingestion).
   - **`Saved contact`:** Shows **Caller brief** overlay (1-line last summary, open Promises both ways, last amount).
   - **`Unsaved person`:** Shows **Unknown-caller lookup** (`"Probably: Raju, courier · 2 calls, last Dec 3"`) or standby Trust check pill on first call.

### During the call
1. **Live audio:** On `CALL_OFFHOOK` (non-Private), `flutter_foreground_task` (`foregroundServiceType="microphone"` `[verify Android 17 specialUse]`) captures **16 kHz mono PCM16** (20 ms frames). *Caveat:* `flutter_accessibility_service` only exposes UI nodes—it does not stream audio; enabling it exempts our UID so `record` (`VOICE_RECOGNITION`) captures during calls, with a 40-line Kotlin `AudioRecord` inside `AccessibilityService` if an OEM returns silence. For Unsaved person calls and Pitch mode, a banner prompts speakerphone with a 1-tap `AudioManager.setCommunicationDevice(TYPE_BUILTIN_SPEAKER)` button (never forced silently).
2. **VoiceGuard (all non-Private calls):** Feeds an **8 s in-RAM ring buffer** (`Float32List`). Every **2.0 s** (50% overlap), transfers a **4.04 s (64,600-sample)** voiced slice via `TransferableTypedData` to the VoiceGuard Isolate (Section 6).
3. **Sarvam live WS (`Unsaved person` OR `Pitch mode` only):** Streams 100 ms PCM16 chunks to `wss://api.sarvam.ai/speech-to-text-realtime/ws` (`model=saaras:v4`, `mode=codemix`, top-50 `keyterms`). Live WS has **no diarization** (verified); treat as a mixed stream.
4. **Trust check, OTP shield & Emergency-contact alert:** Fusion runs every 2 s and on final Sarvam utterances, pushing diffs via `FlutterOverlayWindow.shareData()`. `another_telephony` intercepts `SMS_RECEIVED` (plus `NotificationListenerService` fallback for RCS/app OTPs `[verify]`); if an active call is `Be careful`/`Likely scam` (or Unsaved with risk flag) and SMS matches `(?i)(otp|pin|code|cvv|upi|bank)` + `\b\d{4,8}\b`, fires full-screen **OTP Shield** + heavy haptics autonomously. On `Likely scam` or OTP Shield activation, a 5 s cancelable toast precedes an autonomous silent SMS to **Emergency contact** (User name, Other party number, timestamp, top 2 reasons; no audio; max 1/call).
5. **Detail chips & Pitch mode:** Local regexes (<2 ms) extract INR amounts, phone numbers, dates, and quantities from final utterances; async Gemini 2.5 Flash-Lite every 15 s adds addresses/quotes (1-tap pin). Pitch mode enables Sarvam WS, matches trailing 20 s against `notes` (<15 ms FTS5 + local vectors) to highlight the relevant Note section, and offers `"Quick ask"` via Gemini 2.5 Flash (+ Search grounding).

### After the call
1. **Flush & recording discovery (`T + 0–6 s`):** On `CALL_ENDED`, stops mic/WS/VoiceGuard, writes Trust check metadata (`pending_audio`), waits 2.5 s for `call_log`/file flush, then scans the SAF folder (auto-probing Samsung `/Recordings/Call/`, `/Call/`; vivo/iQOO `/Record/Call/`, `/Recordings/Record/Call/`; fallback: user picks once). Matches newest `.m4a`/`.mp3`/`.wav`/`.amr` within `±15 s` of `ended_at` and `±10 s` of duration, copying to `filesDir/audio/<call_id>.<ext>` (fallback: saved live-mic WAV or `audio_source = 'none'`).
2. **Batch STT & post-processing (`T + 6–38 s`):** Uploads to Sarvam Batch (`saaras:v4`, `codemix`, `with_diarization=true`, `num_speakers=2`, top-50 `keyterms`; backoff `2s→4s→8s→15s`; optional sync REST for <30 s). Runs single Gemini 2.5 Flash JSON extraction → single `gemini-embedding-001` batch → atomic SQLCipher write → Clash check → `home_widget` refresh → notification.

### Isolates & network failure
- **5 Isolates:** Main UI (60/120 FPS), `overlayMain` (<40 MB RAM), Foreground Service (call state, mic, WS, SMS), VoiceGuard ONNX Worker (<150 ms QNN / <800 ms CPU per 2 s stride), Memory & Vector Worker (<120 ms Caller brief, <15 ms hybrid scan).
- **Offline:** During calls, VoiceGuard runs 100% locally (`Be careful` cap + `"Offline — voice check only"` chip). After calls, SQLite `ingestion_queue` tracks state (`pending_audio → pending_stt → stt_polling → pending_extract → pending_embed → indexed`) and auto-drains via `connectivity_plus` + `workmanager`.

---

## 3. Memory data model

### Storage engine (solving the SQLCipher + Vector conflict)
Neither `sqlite3_vec` nor `objectbox` supports transparent full-DB encryption on Flutter Android without custom C/NDK builds, and unencrypted vectors leak speech via inversion attacks.

**Choice:** Single AES-256 **`sqflite_sqlcipher`** database + **FTS5** (runtime probe falls back to **FTS4** if the Android SQLCipher `.so` omits FTS5) + **in-Isolate Dart SIMD (`Float32x4List`) cosine scan** over L2-normalized `int8`-quantized 768-dim BLOBs stored inside the encrypted DB. At 10,000 Passages (~1,500 calls), `int8` vectors take **7.68 MB RAM** and SIMD dot-product finishes in **~6 ms** on Snapdragon 8 Elite—zero NDK builds, 100% encrypted at rest.

### Tables and fields (all FKs use `ON DELETE CASCADE` from `persons`/`calls` except nullable `SET NULL` refs)

- **`persons`**: `id` (PK), `phone_e164` (UNIQUE), `contact_lookup_key`, `display_name` (Saved contact), `is_saved_contact`, `is_private` (1 = excluded), `inferred_name`, `inferred_role`, `role_confidence`, `profile_summary`, `call_count`, `last_call_at`, `created_at`, `updated_at`.
- **`calls`**: `id` (PK), `person_id` (FK), `direction` (`incoming|outgoing|missed`), `started_at`, `ended_at`, `duration_sec`, `audio_path` (NULL after purge), `audio_source` (`dialer|live_mic|none`), `audio_expires_at` (`started_at + 30d`), `is_pinned`, `trust_level` (`looks_real|be_careful|likely_scam|not_checked`), `trust_reasons_json`, `max_spoof_prob`, `liveness_result` (`pass|fail|skipped|NULL`), `summary_en`, `whatsapp_recap_draft`, `user_speaker_label`, `raw_transcript_json`, `ingestion_status`, `sarvam_job_id`, `rewrite_prompt_ver`, `created_at`.
- **`passages`**: `id` (PK), `call_id` (FK), `person_id` (FK), `seq_idx`, `speaker` (`user|other_party|unknown`), `start_ms`, `end_ms`, `original_text`, `english_rewrite`, `entities_json`, `embedding_int8` (768-byte BLOB), `embedding_scale` (REAL), `embedding_model`, `created_at`. Paired with **`passages_fts`** (`USING fts5(passage_id UNINDEXED, english_rewrite, original_text, entities_text, person_text, tokenize='unicode61 remove_diacritics 2')`, auto-falling back to `fts4`).
- **`promises`**: `id` (PK), `call_id` (FK), `person_id` (FK), `passage_id` (FK), `owed_by` (`user|other_party`), `description`, `amount_inr`, `due_at`, `due_text`, `status` (`open|done|cancelled|snoozed`), `clash_group_id`, `created_at`, `updated_at`.
- **`tasks`** *(strictly User-owed Promises per Glossary)*: `id` (PK), `promise_id` (FK UNIQUE), `title`, `due_at`, `external_provider` (`local|device_calendar|google_tasks`), `external_event_id`, `sync_status` (`draft|confirmed|synced`), `completed_at`, `created_at`.
- **`notes`**: `id` (PK), `title`, `body`, `tags_json`, `is_pitch_note`, `person_id` (nullable FK), `embedding_int8`, `embedding_scale`, `created_at`, `updated_at`. Paired with **`notes_fts`** (`note_id, title, body, tags_text`).
- **`proof_clips`**: `id` (PK), `call_id` (FK), `passage_id` (FK), `person_id` (FK), `start_ms`, `end_ms`, `quote_original`, `quote_english`, `clip_path`, `is_pinned`, `created_at`.
- **Support:** `ingestion_queue` (`id, call_id, stage, attempts, next_retry_at, last_error`) and `app_meta` (settings, Emergency contact).

### Encryption, retention, deletion & versioning
- **Encryption:** SQLCipher v4 (AES-256-CBC + HMAC-SHA512); random 256-bit passphrase stored in Android Keystore via `flutter_secure_storage`. Audio files live in app-private `filesDir/audio/` (Android File-Based Encryption + sandbox; AES-256-CTR streaming file encryption is optional Final polish).
- **30-day retention & pins:** Daily `workmanager` sweep deletes `calls.audio_path` files where `audio_expires_at < now AND is_pinned = 0`, nulls `audio_path`, and deletes unpinned `proof_clips` referencing expired audio. Pinned calls/clips survive indefinitely; transcripts and Promises remain searchable.
- **Deleting a Person (or marking Private later):** After User confirmation: (1) unlink every audio/Proof clip file for `person_id`, (2) `DELETE FROM persons WHERE id = ?` with `PRAGMA foreign_keys = ON` (cascading all child tables; `AFTER DELETE` triggers clean FTS), (3) evict `person_id` from RAM vector cache + `PRAGMA incremental_vacuum`. Marking `Private person` re-inserts a bare `(id, phone_e164, is_private=1)` stub with zero personal data.
- **Schema versioning:** `PRAGMA user_version` with ordered transactional Dart migrations (`v1..vN`). `embedding_model` and `rewrite_prompt_ver` enable safe background re-indexing (ADR-0002).

---

## 4. Ingestion and indexing

1. **Passage chunking & speaker turns:** Group consecutive same-speaker Sarvam Batch turns (`SPEAKER_00`/`SPEAKER_01`) into **25–45 s Passages (~60–140 words)**, splitting on speaker changes or >2.5 s pauses while preserving exact `start_ms`/`end_ms`.
2. **Single-pass English rewrite, entities & Promise extraction:** Send the full diarized transcript in **one Gemini 2.5 Flash JSON call** to output:
   - `user_speaker_label` (inferred from User's onboarding name/trade + call direction, else `unknown`);
   - `summary_en` (3 concise English lines);
   - `passages[]`: plain-English `english_rewrite` with explicit vernacular synonym expansion (`"dakiya" → "mailman (postman)"`, `"mistri" → "mason / contractor"`, `"kirana" → "grocery shop"`), plus `entities` (`amounts_inr`, `dates_iso`, `places`, `quantities`, `roles`, `phone_numbers`);
   - `promises[]`: `owed_by` (`user`|`other_party`), `description`, `amount_inr`, `due_iso`, `due_text`, `source_passage_idx`;
   - `other_party_profile`: `inferred_name`, `inferred_role`, `confidence`, `one_line_update`;
   - `whatsapp_recap_draft` (1-sentence recap).
   - `original_text` is kept verbatim for quotes and Proof clips (ADR-0002).
3. **Person profiles, role inference & Clash check:** Update `persons.inferred_name`/`inferred_role` when `confidence >= role_confidence` (keeping Saved contact `display_name` authoritative) and roll `profile_summary` (≤200 chars). Run deterministic SQL **Clash check**: if `owed_by = 'user'` and ≥2 open Promises share the same local date, assign a `clash_group_id`.
4. **Embedding strategy:** `gemini-embedding-001` with MRL **`outputDimensionality: 768`** (~99% of 3072-dim recall at 1/4 RAM). Embed composite text per Passage: `"Person: {name} ({role}) | Speaker: {speaker} | Date: {YYYY-MM-DD} | Entities: {amounts, places, dates} | {english_rewrite}"` in **one** `batchEmbedContents` call (`RETRIEVAL_DOCUMENT`), L2-normalize, quantize `float32 → int8` (`scale = max(|v|)/127`), store in `passages`, and append to RAM cache.
5. **Cost per 3-minute call (₹86/USD `[verify]`):** Sarvam Batch + diarization (`3 × ₹0.75` = **₹2.25**; ₹1.47 without diarization) + Sarvam Live WS (`3 × ₹0.50` = **₹1.50** on ~25% Unsaved/Pitch calls, **₹0.38** amortized) + Gemini 2.5 Flash single-pass (~1,600 in / ~650 out = **₹0.18**) + `gemini-embedding-001` (~800 tokens = **₹0.01**) = **₹2.44** (Saved contact) / **₹3.94** (Unsaved person) / **~₹2.82 blended**.

---

## 5. Agentic RAG

### Agent loop & tool definitions
Bounded **Gemini 2.5 Flash function-calling loop (max 4 tool turns)** emitting every tool call and latency to an observable `AgentTrace` stream (shown in UI and clean for HackTracker).

| Tool | Arguments | Behavior / Return |
|---|---|---|
| `search_calls` | `query`, `person_id?`, `role_filter?`, `date_from?`, `date_to?`, `speaker?`, `limit=8` | Hybrid RRF Passages (`call_id`, `person`, `timestamp`, `start_ms`, `end_ms`, `original_text`, `english_rewrite`, `entities`) |
| `get_contact` | `query` (name, role, or phone) | Matching `persons` rows (Saved + Unsaved), `inferred_role`, `profile_summary`, `call_count`, `last_call_at` |
| `get_promises` | `person_id?`, `owed_by?`, `status='open'`, `due_before?` | Open/clashing Promises with `call_id` and `start_ms` |
| `get_clip` | `call_id`, `start_ms`, `end_ms` | Slices 10–15 s Proof clip (±2 s pad) via Kotlin `MediaExtractor/MediaMuxer`; returns `{clip_path, quote_original}` or `{available: false}` |
| `create_task` | `title`, `due_iso`, `promise_id?`, `person_id?` | Emits **`PendingAction` draft card** (Calendar/Tasks write requires User confirmation) |
| `add_event` | `title`, `start_iso`, `end_iso?`, `location?`, `notes?` | Emits **`PendingAction` draft card** (User confirms) |
| `draft_message` | `person_id`, `channel` (`whatsapp`\|`sms`), `body` | Emits **`PendingAction` draft card** opening WhatsApp/SMS intent on tap |
| `search_notes` *(added)* | `query`, `pitch_only?` | Hybrid search over `notes` (Pitch mode + price sheet lookup) |
| `get_call_context` *(added)* | `call_id`, `center_seq_idx`, `radius=2` | Fetches neighboring Passages for extra quote context |

### Hybrid retrieval, citations, planning & guardrails
- **Hybrid retrieval:** (1) SQLite pre-filters by `person_id`, `role_filter`, `speaker`, date range; (2) Dense lane embeds query (`RETRIEVAL_QUERY`, 768-dim) + SIMD `Float32x4List` dot product → Top-25; (3) Sparse lane runs `passages_fts` BM25 → Top-25; (4) **RRF fusion** (`0.60/(60+rank_vec) + 0.40/(60+rank_fts) + 0.05*exp(-age_days/30)` if undated + `0.08` exact INR/number bonus) returns Top-8; Gemini 2.5 Flash performs listwise reranking + synthesis in one turn.
- **Citations:** Every factual claim carries `[call:<call_id>@<start_ms>]`, rendered as clickable chips (`Dec 12 · 00:48 · Clip`). Quotes always come verbatim from `passages.original_text`.
- **Query planning:** *"What did the tile guy quote?"* → `get_contact("tile")` resolves Unsaved person `p_42` (`tile supplier`) → `search_calls("quote rate price", person_id="p_42")` returns `₹12,000 for 20 boxes` at `00:48` → `get_clip(call_id, 46000, 56000)` attaches Proof clip. *"mailman"* → `get_contact("mailman")` + `search_calls("mailman")` hits the rewrite `"mailman (postman)"` of `"dakiya"` → returns Unsaved person's number and summary.
- **Anti-hallucination:** System prompt restricts claims strictly to tool outputs (otherwise replies *"I couldn't find that in your calls"*); Dart post-validator verifies every `[call:ID@MS]` against turn tool outputs and strips ungrounded tags; mutating tools only emit Draft cards.
- **Latency & reuse:** Caller brief / Unknown-caller lookup reuses `get_contact` + `get_promises` SQL directly (**<120 ms**, offline); Pitch mode reuses `search_notes` (**<50 ms local**); single-tool Q&A **~1.2 s first token / <2.2 s full**; multi-step **<3.2 s**; hands-free voice (`speech_to_text` + agent + `flutter_tts`) **~2.2 s to first spoken word**.

---

## 6. Trust check design

### VoiceGuard windowing on loudspeaker-re-recorded audio
Contract: `waveform float32[1, 64600]` (4.0375 s @ 16 kHz) → `spoof_logit float32[1]`.
- **Pre-processing:** 1st-order **100 Hz high-pass filter** (strips handset/desk resonance) → RMS normalization (`target_rms = 0.1`, max gain `5.0×`, matching `preprocess.py`) → energy VAD (`rms > 0.015`) + clipping gate (reject >2% samples at `±0.99`) → require ≥1.5 s voiced speech; `_repeat_pad` (never zero-pad) only if <4.04 s.
- **Cadence & smoothing:** Score every **2.0 s** (50% overlap), map `p = sigmoid(logit - calibration_offset)`, apply **EMA ($\alpha = 0.35$)**, require **3 consecutive valid windows** (~8 s) before acoustics alone raise `Be careful`.
- **Audit fix:** VoiceGuard's `explainability.py` measured `pitch_jitter` AUC at **0.06** (saturates at 4.0) and `prosody_flatness` at **0.51**. CallSathi **drops both** from Trust check explanations and liveness gating, relying only on calibrated acoustic probability, scam-talk signals, and liveness digit/latency checks.

### Scam-talk detection (2-tier)
- **Tier 1 — On-device lexicons (<2 ms):** Port VoiceGuard's `linguistic.py` (EN/HI/MR/TA/Hinglish; ASCII whole-word vs Indic substring match), expanded for India-2026 scams: `Credential/OTP` (*otp, upi pin, cvv, anydesk, teamviewer, screen share, ओटीपी*), `Digital Arrest / Impersonation` (*digital arrest, cbi, cyber crime, customs parcel, trai, sim block, kyc expire, rbi, पुलिस*), `Financial Coercion` (*transfer now, account block, collect request, paise bhej, खाता ब्लॉक*), `Urgency` (*immediately, turant, abhi ke abhi, तुरंत, तात्काळ, உடனே*), `Secrecy` (*don't tell anyone, kisi ko mat batana, किसी को मत बताना*).
- **Tier 2 — Gemini 2.5 Flash-Lite verifier (~300 ms, async):** Fires on any Tier-1 hit or every ~35 new words on Unsaved person calls. Catches paraphrased scams (*"read the 6 digits from SMS"*), suppresses benign business urgency (*"urgent tile delivery"*), and attaches short fact-checks (*"Banks and police never ask for OTPs or conduct digital arrests"*).

### Policy-gated fusion → Trust level

| Trust level | Color + Icon | Exact Rule | Required Reason / Action |
|---|---|---|---|
| **`Looks real`** | Mint `#7FD1B9` + Shield | `ema_spoof < 0.55` AND no verified scam-talk AND no liveness fail | `"Voice sounds natural; no scam signs detected"` |
| **`Be careful`** | Yellow `#F5E663` + Triangle | (`ema_spoof >= 0.55` **alone**) OR mild Urgency alone OR Saved contact with `ema_spoof >= 0.55` | Voice-only **must show:** `"AI-like voice detected. Many genuine businesses use AI voices."` Offers Liveness challenge. |
| **`Likely scam`** | Red `#FF4D4D` + Octagon | (Verified `Credential/OTP` OR `Digital Arrest/Impersonation` OR `Urgency + Secrecy/Financial Coercion`) OR (`ema_spoof >= 0.55` **AND** money/credential ask) OR liveness fail while `Be careful` | Exact phrases + fact-check + `"Call back on the official number"`. Arms OTP Shield + Emergency-contact alert. |

- **Saved contacts:** Only VoiceGuard runs (no live Sarvam WS). Max automatic level is `Be careful` (*"Possible voice clone of [Saved contact]"*), with 1-tap Liveness challenge or opt-in live scam check.

### Liveness challenge & calibration
- **Liveness:** `"Challenge"` generates a cryptographic 4-digit + 1-color phrase (`"4 - 7 - 2 - 9 neela"`, `Geist Pixel` Square, 30 s timer). User reads it aloud and taps `"Listening"`. Live Sarvam WS + extended `DIGIT_WORD_MAP` (EN/HI/MR/TA + colors) checks `match_ratio >= 0.75`, VoiceGuard checks `response_spoof < 0.55`, and latency >3.5 s flags clone-pipeline lag. Pass clears voice-only `Be careful`; fail escalates to `Likely scam`.
- **Calibration & false alarms:** Calibrate `calibration_offset` on 20 genuine speakerphone calls + 20 speakerphone-replayed clones (Dec 16–17 on A56/Z3; Dec 26 on iQOO 16) targeting **<5% genuine FPR**. Enforce 3-window entry hysteresis and 15 s hold on `Likely scam`. `"This person is real"` mutes voice-only warnings for that call and logs anonymized logit metadata locally.

---

## 7. Frontend (Flutter)

### Screens & navigation (`go_router`)
Bottom nav bar uses one of the **only two Glass surfaces** in `BRAND.md` (`white 4.5%`, `10%` edge, `20px` blur), with 3 tabs:
1. **`/calls`:** Call feed with Trust level pills, filter chips (`All`, `Unsaved`, `Risky`, `Pinned`), and **Missed-call triage** toggle sorting by open Promises. Push **`/calls/:id`**: Trust check breakdown, 3-line summary, Promises, single filled-amber CTA (`WhatsApp recap` or `Save as Saved contact`), audio player with original-script transcript + 1-tap **Proof clip** slicer/share.
2. **`/memory`:** Search/Ask bar (text + voice mic) opening Agent chat with collapsible `AgentTrace` steps, clickable `[Dec 12 · 00:48]` citations, inline Proof clip player, and Draft confirmation cards. Sub-tabs: **People** (`/memory/people`, `/memory/people/:id` with delete & mark-Private actions) and **Notes** (`/memory/notes`).
3. **`/promises`:** Segmented control (`You owe (Tasks)` | `Owed to you`), top **Clash check** banner, swipe-to-complete, 1-tap Calendar sync.
4. **Utility:** `/onboarding` and `/settings` (Emergency contact, Private people, SAF dialer folder, 30-day retention stats, **Model Diagnostics** showing live EP, ms/window, SHA-256).

### Overlay, widget, onboarding & theme
- **In-call overlay (`flutter_overlay_window`, `overlayMain`):** Second Glass surface. Collapsed draggable top pill (Pixel Voice Bars + Trust level icon/word) ↔ expanded card (Caller brief / live Trust check readout in `Geist Pixel` Square + reasons + Speakerphone banner + Liveness challenge + Detail chips + Pitch mode drawer) ↔ full-screen `ink-0`/`red-500` **OTP Shield**.
- **Home-screen widget (`home_widget`):** Native Android `AppWidgetProvider` (`ink-0`/`ink-1`/`amber-500`) showing top 4 open Promises (`YOU OWE` / `OWED TO YOU`) + Clash badge; deep-links to `/promises`.
- **Onboarding (4 steps):** (1) Film-grain hero + DPDP Act 2023 plain-English disclosure (audio → Sarvam STT, Memory encrypted on-device) + User name/trade; (2) `flutter_contacts` multi-select **Private people** + single **Emergency contact**; (3) Guided Android permissions checklist (`Phone/Call Log`, `Mic`, `Contacts`, `SMS`, `Call Screening Role`, `Overlay`, `Accessibility`, `SAF Dialer Folder`) with live status pills; (4) On-device VoiceGuard self-test printing EP + ms.
- **State & `BRAND.md` mapping:** **`flutter_riverpod`** (`AsyncNotifier` / `StreamProvider`, React-hooks mental model for JS/TS devs). Dark-only `ThemeData.dark(useMaterial3: true)`: `scaffoldBackgroundColor: #050505`, `ColorScheme.dark(surface: #111111, onSurface: #EDEDED, primary: #FFB224, onPrimary: #2A2108, error: #FF4D4D, outline: white@9%)`, `ThemeExtension<TrustColors>` (`#7FD1B9`, `#F5E663`, `#FF4D4D`), bundled TTF/OTF `Geist`, `GeistMono` (`tabularFigures`, `ss01`, `cv11`), `GeistPixelSquare`, `GeistPixelGrid`. Custom `PixelVoiceBars` `CustomPainter` with quantized 5-step ticks (low GPU load) + `MediaQuery.disableAnimations` static fallback; press scale `0.97`; max one filled amber CTA per screen; no gradient text or neon glows.

---

## 8. Models and APIs

| Component | Model | Endpoint / Runtime | Key Parameters |
|---|---|---|---|
| **Live STT** | `saaras:v4` | `wss://api.sarvam.ai/speech-to-text-realtime/ws` | `Api-Subscription-Key`, `model=saaras:v4`, `mode=codemix`, 16 kHz PCM16, ≤50 `keyterms` |
| **Batch STT** | `saaras:v4` | `POST https://api.sarvam.ai/speech-to-text/job/v1` `[verify poll/download paths]` (sync ≤30 s: `POST .../speech-to-text`) | `model=saaras:v4`, `mode=codemix`, `with_diarization=true`, `num_speakers=2`, `timestamp_granularity=word`, `keyterms` |
| **Ingest & Agent** | `gemini-2.5-flash` *(or `gemini-3.8-flash`)* | `POST https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent` (`dio`) | JSON schema for ingest; native `functionDeclarations` for agent; `temperature=0.1` |
| **Live Scam/Chips** | `gemini-2.5-flash-lite` `[verify]` | `.../models/gemini-2.5-flash-lite:generateContent` | Low-latency (~300 ms) JSON output |
| **Embeddings** | `gemini-embedding-001` | `.../models/gemini-embedding-001:batchEmbedContents` | `outputDimensionality: 768`, `RETRIEVAL_DOCUMENT` / `RETRIEVAL_QUERY` |
| **On-Device Voice** | XLS-R+AASIST (340 MB) / AASIST-L (0.77 MB) | `flutter_onnxruntime` (or `onnxruntime-android-qnn` Maven AAR via Kotlin `[verify]`) | `waveform float32[1, 64600]` → `spoof_logit float32[1]` |

### VoiceGuard on-device execution (critical quantization finding)
`xlsr-aasist-indic-v0.1-int8.json` reveals the 340 MB export uses **dynamic int8 (`MatMulInteger`/`DynamicQuantizeLinear`)**. On Qualcomm **QNN HTP NPU** and **NNAPI**, dynamic int8 ops typically fall back to CPU, whereas **static INT8 (QDQ)** or **FP16** runs natively on the Hexagon NPU.

- **EP priority:** `QNNExecutionProvider` (HTP on iQOO 16) → `NnapiExecutionProvider` (`NNAPI_FLAG_USE_FP16` on A56/Z3) → `XnnpackExecutionProvider` / `CPUExecutionProvider` (4 threads).
- **Models & latency (per 4.04 s window):**
  - *Round 2 baseline:* Existing `xlsr-aasist-indic-v0.1-int8.onnx` (340 MB, 5.42% EER, 13/16 team clones) on XNNPACK/NNAPI (~400–900 ms on A56/Z3 `[verify]`).
  - *Final NPU target (Dec 26):* Re-quantize `xlsr-aasist-indic-v0.1.onnx` to **static INT8 QDQ (~340 MB)** (200 IndicVoices+spoof calibration clips) or **FP16 (~630 MB)** so QNN HTP runs in **~50–150 ms/window** `[verify]`, cutting heat/battery on HackTracker.
  - *Thermal/RAM fallback:* Bundled `aasist-l-indic-v0.1.onnx` (0.77 MB, ~25% test EER, **<15 ms**) if XLS-R exceeds 1,500 ms or thermal throttling triggers.
- **Delivery:** Sideload the 340 MB ONNX via `adb push` (or SHA-256 verified Hugging Face download on first run) to keep APK <45 MB.

### Prompt outlines
- **Post-call extraction (Gemini 2.5 Flash JSON):** *"Analyze this Indian codemix call for `{user_name}` (`{user_trade}`). Return JSON: `user_speaker_label`, 3-line `summary_en`, per-passage `english_rewrite` (add English synonyms for Indian roles like dakiya→mailman) + `entities`, explicit `promises` (`owed_by`, `description`, `amount_inr`, `due_iso`), `other_party_profile`, and 1-line `whatsapp_recap_draft`. Never invent facts."*
- **Live scam check (Gemini 2.5 Flash-Lite JSON):** *"Classify this 20 s Unsaved person snippet: distinguish scam coercion (OTP/UPI PIN/screen-share/digital-arrest/fake-KYC/secrecy+transfer) from benign business urgency. Output `{scam_categories, money_or_credential_ask, confidence, fact_check_note}`."*
- **Memory agent (Gemini 2.5 Flash):** *"Answer strictly from tool outputs. Resolve roles via `get_contact` before `search_calls`. Cite inline as `[call:<id>@<start_ms>]` and quote `original_text` verbatim. Mutating tools only create drafts for User confirmation. If absent, say so."*

### Cost estimate: 100 calls/day (3 min avg, 25% Unsaved/Pitch, 20 agent Q&As/day, ₹86/USD `[verify]`)

| Item | Daily Volume | Rate | ₹ / Day |
|---|---:|---|---:|
| Sarvam Batch STT + Diarization | 300 min | ₹0.75/min (`₹45/hr`) | ₹225.00 |
| Sarvam Live WS (25% calls) | 75 min | ₹0.50/min (`₹30/hr`) | ₹37.50 |
| Gemini 2.5 Flash (Ingest) | 160K in / 65K out | $0.30 / $2.50 per 1M | ₹18.10 |
| Gemini 2.5 Flash-Lite (Live checks) | 60K in / 15K out | ~$0.10 / $0.40 per 1M `[verify]` | ₹1.03 |
| `gemini-embedding-001` | 85K tokens | $0.15 per 1M | ₹1.10 |
| Gemini 2.5 Flash (20 Agent Q&As) | 120K in / 16K out | $0.30 / $2.50 per 1M | ₹6.54 |
| **Total** | | | **~₹289 / day (~₹8,670 / mo)** |

*Hackathon burn:* ~150 test/demo calls cost ~₹435 (~$5), comfortably inside Sarvam's ₹100 free credits + the hackathon's $50 AI credits.

---

## 9. Managed services and infrastructure

Honoring ADR-0006, **zero backend database or server** is added.

| Service | Decision | Cost | Rationale |
|---|---|---:|---|
| **Firebase Crashlytics** | **Add (optional, 15 min)** | **₹0** | Captures native JNI/ONNX/CallScreening crashes on the unfamiliar iQOO 16 (Android 17) during the Final without staying USB-tethered. Analytics/AdID disabled; zero PII/transcripts logged. |
| **Hugging Face Hub** (existing repo) | **ONNX download fallback** | **₹0** | SHA-256 verified model fetch if not pushed via `adb push`. |
| **Cloudflare Workers Key Proxy / Remote Config** | **Defer post-hackathon** | ₹0 | Adds network failure surface for no demo gain; use `--dart-define` keys + hidden local Calibration Settings screen. |

---

## 10. Build order for two people

**Split:** **Dev A** owns Android native (`CallScreeningService`, `AudioRecord`/SAF, `MediaExtractor` clip slicer), Accessibility, Overlay, Foreground Service, OTP Shield, and VoiceGuard ONNX. **Dev B** owns Flutter UI (Signal theme), SQLCipher + FTS + SIMD vector store, Sarvam/Gemini APIs, Agentic RAG, and `home_widget`. First 90 min of Dec 16: freeze 5 shared Dart models (`CallEvent`, `TrustState`, `Passage`, `Promise`, `AgentMessage`).

### Round 2 prototype (Dec 16–20)
- **Dec 16:** *Dev A:* **Test #0**—verify Accessibility mic capture & dialer folders on Samsung A56 and iQOO Z3; build Kotlin `CallScreeningService`, `phone_state`, `flutter_foreground_task`, `flutter_accessibility_service`. *Dev B:* Scaffold Flutter (`go_router`, `flutter_riverpod`, Signal theme + Geist fonts), `sqflite_sqlcipher` schema + FTS5/FTS4 probe + SIMD vector isolate.
- **Dec 17:** *Dev A:* Integrate `flutter_onnxruntime` Worker Isolate (`xlsr-aasist-indic-v0.1-int8.onnx` + AASIST-L fallback), 4.04 s ring buffer + VAD, benchmark ms/window. *Dev B:* Build Sarvam Batch + WS clients, Gemini 2.5 Flash single-pass extraction, `gemini-embedding-001` batch indexing.
- **Dec 18:** *Dev A:* Build `overlayMain` (`PixelVoiceBars`, Trust check card, Speakerphone banner, Liveness challenge) + **OTP Shield** (`another_telephony`). *Dev B:* Build Agentic RAG (`search_calls`, `get_contact`, `get_promises`, `create_task`, `add_event`), Calls/Call Detail/Memory Chat screens with citations & Calendar sync.
- **Dec 19:** *Dev A:* Wire `CallScreeningService` → Caller brief & Unknown-caller lookup; calibrate speakerphone threshold (20 real + 20 clone clips); connect live Sarvam WS + Tier-1/Tier-2 scam check. *Dev B:* Build Onboarding (DPDP, Private people, permissions, Model self-test), Promises screen, Settings/Diagnostics.
- **Dec 20:** *Both:* Offline queue & battery/FPS stress test, build **Demo Call Injector** safety harness, polish UI, record 3-min demo video & submit.

### Final 30-hour build on iQOO 16 (Dec 26–27)
- **Hours 0–4:** Verify OriginOS 7 / Android 17 mic & dialer folder; deploy **static INT8 QDQ / FP16 XLS-R** on **QNN HTP NPU**; re-calibrate speakerphone threshold.
- **Hours 4–14 (Core Final):** *Dev A:* Kotlin `MediaExtractor/MediaMuxer` 10 s **Proof clip** slicer, live **Detail chips**, **Emergency-contact alert** SMS. *Dev B:* **WhatsApp recap**, **Save as Saved contact**, **Promise tracker + `home_widget`**, **Clash check** banner.
- **Hours 14–22 (Stretch, `BUILD_PLAN.md` order):** Daily digest → Hands-free voice Q&A (`speech_to_text` + `flutter_tts`) → Missed-call triage → Pitch mode teleprompter.
- **Hours 22–30:** HackTracker profile (idle CPU <1%, zero leaked wake locks, 60+ FPS, verified NPU EP badge), stage rehearsal, build freeze & pitch.

### Demo safety stubs
- **Demo Call Injector (Dev Mode):** Streams pre-recorded scam/supplier WAV through the **exact same live VoiceGuard ONNX + Sarvam WS + Overlay pipeline** if cellular signal or venue acoustics glitch on stage.
- **OTP Shield trigger:** Local debug button simulating a bank OTP SMS during an active risky call.
- **Seeded Memory snapshot:** 1-tap encrypted fixture of 12 Indian business calls (tile supplier, dakiya/courier, broker, plumber) ready immediately on the loaner iQOO 16.

---

## 11. Top risks and fallbacks

| # | Risk | Early Check | Concrete Fallback |
|---|---|---|---|
| 1 | **Android 17 / OriginOS 7 silences mic during call** despite AccessibilityService | Dec 16 on iQOO Z3; Hr 1 on iQOO 16 | Move `AudioRecord(VOICE_RECOGNITION)` directly inside Kotlin `AccessibilityService`; if still muted, read Android Live Captions accessibility nodes for live scam-talk + run VoiceGuard on post-call dialer audio (and ask organizers about system access). |
| 2 | **Loudspeaker re-recording inflates VoiceGuard false alarms** (earlier 16/20 WhatsApp test) | Dec 16–17 speakerphone calibration | Shift `calibration_offset` to <5% genuine FPR, enforce 3-window EMA hysteresis, cap voice-only level at `Be careful`, use Liveness + scam-talk for `Likely scam`. |
| 3 | **Dynamic int8 XLS-R falls back to CPU instead of QNN HTP NPU**, hurting latency/heat | Dec 17 EP diagnostics; Hr 2 on iQOO 16 | Export static INT8 (QDQ) or FP16 ONNX + link `onnxruntime-android-qnn` AAR; auto-fallback to bundled 0.77 MB `aasist-l-indic-v0.1.onnx` (<15 ms) if >1.5 s or throttled. |
| 4 | **Dialer recording disabled, hidden, or `.amr`** on Samsung/iQOO | Dec 16 OEM folder test | Onboarding SAF folder picker + 1-tap guide to enable auto-record; fall back to saved live-mic WAV (Unsaved/Pitch) or metadata-only entry. |
| 5 | **`CallScreeningService` role rejected or delayed** by OEM dialer | Dec 16 role test | Fall back to `phone_state` (`RINGING`) + `call_log` lookup (~400 ms later, still pre-answer). |
| 6 | **`sqflite_sqlcipher` Android `.so` omits FTS5** | Dec 16 DB init test | Automatic runtime probe creates `USING fts4` tables (universally compiled into Android SQLCipher) behind the same repository interface. |
| 7 | **Venue Wi-Fi drops or Sarvam WS stalls** during live calls/demo | WS heartbeat + connectivity monitor | VoiceGuard stays 100% offline (`Be careful` cap + offline chip); `ingestion_queue` auto-retries; Demo Call Injector available on stage. |
| 8 | **Android 15–17 "Restricted Settings" blocks sideloaded APK** from Accessibility/SMS | Dec 16 sideload on A56 | Onboarding includes 2-step visual guide ("App Info → Allow restricted settings"); `adb shell appops` during dev; `NotificationListenerService` fallback for OTPs. |
| 9 | **Gemini Flash hallucinates quotes/amounts or lags >4 s** | 15-call eval suite (Dec 19) | Dart citation validator strips invalid `[call:ID@MS]` tags, `temperature=0.1`, max 4 tool turns, `gemini-2.5-flash` + `flash-lite` split. |

---

## 12. What makes this plan better

1. **Spots the `dynamic int8` vs QNN HTP NPU trap before Day 1:** Reading `xlsr-aasist-indic-v0.1-int8.json` exposed dynamic int8 (`MatMulInteger`), which falls back to CPU on Qualcomm QNN/NNAPI. Planning a quick static INT8 (QDQ) / FP16 re-export + `onnxruntime-android-qnn` + live EP diagnostics directly protects HackTracker's 60 on-phone points on iQOO 16.
2. **Solves the SQLCipher + Vector Search encryption conflict with zero NDK pain:** Neither `sqlite3_vec` nor `objectbox` offers transparent full-DB encryption on Flutter Android without custom C builds. Single-file AES-256 `sqflite_sqlcipher` + FTS5 (auto FTS4 fallback) + in-Isolate Dart SIMD `Float32x4List` scan over `int8`-quantized 768-dim vectors delivers ~6 ms search, zero unencrypted vector leaks, and zero NDK risk.
3. **Audits VoiceGuard's real services and Sarvam's real limits:** Drops VoiceGuard's broken `pitch_jitter` (AUC 0.06) and `prosody_flatness` (AUC 0.51) gates from `explainability.py`, designs around Sarvam v4's batch-only diarization boundary, and flags that `flutter_accessibility_service` does not stream audio itself.
4. **Minimizes cost and latency via two-tier design:** Collapses post-call rewrite, summary, entities, Promises, role inference, and WhatsApp recap into **one** Gemini 2.5 Flash JSON call (~₹0.18/call), keeps Caller brief 100% local SQL (<120 ms, offline), and delegates live scam-talk checks to `gemini-2.5-flash-lite` (~300 ms).
5. **Replaces bloated/retired FFmpeg with 60 lines of Android `MediaExtractor`/`MediaMuxer`:** Produces lossless 10 s `.m4a` Proof clips in milliseconds with zero extra APK bloat for fast `adb install` loops during the Final.
