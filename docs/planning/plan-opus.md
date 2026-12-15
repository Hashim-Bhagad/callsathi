# CallSathi technical plan (Claude Opus 5.5)

Written Dec 14 for two developers who know JS/TS, building in Flutter. Terms follow `GLOSSARY.md`. **[verify]** marks anything not confirmed against a live source.

Model names, endpoints and prices were checked against Sarvam's, Google's and Android's docs today. Two facts matter most: **Sarvam's WebSocket stream returns no diarization and no timestamps** (only the Batch API does), and **Android 14+ won't create a mic foreground service from the background**.

**Three findings that shape this plan:**
1. **The int8 XLS-R is not the 2.97% model.** The VoiceGuard README reports the int8 export at 5.42% EER (fp32: 4.22%) on 332 clips, catching 13 of 16 team clones (fp32: 16 of 16). At the dev threshold, 13.8% of genuine test clips were flagged.
2. **The int8 file is almost certainly dynamically quantised** (MatMulInteger). Qualcomm's QNN HTP runs only static (QDQ) graphs, and NNAPI is deprecated. "VoiceGuard on the NPU" therefore needs a new static export.
3. **The test phones can't prove the NPU path.** The A56 is Exynos, and the Z3's Snapdragon 768G is old. Qualcomm AI Hub's hosted Snapdragon 8 Elite devices are the stand-in until Dec 26.

---

## 1. Architecture overview

```mermaid
flowchart TB
  subgraph PHONE["Phone"]
    CSS["CallScreeningService (Kotlin)<br/>number at ring, always ALLOW"]
    A11Y["AccessibilityService<br/>mic legitimacy, OTP notifications"]
    DIALER["Dialer recordings (MediaStore/SAF)"]
    SMS["SMS in/out (another_telephony)"]
    subgraph FGS["Guard foreground service (flutter_foreground_task, microphone)"]
      BRAIN["Brain isolate: phone_state, record stream,<br/>gating, fusion, job queue, ingestion"]
      VG["VoiceGuard isolate: ONNX Runtime<br/>CPU EP → QNN HTP"]
    end
    OVL["Overlay engine (flutter_overlay_window)"]
    UI["App engine (Riverpod, go_router)"]
    DB[("SQLite + SQLite3MultipleCiphers<br/>FTS5 + sqlite-vec, WAL")]
    FILES[("App-private audio, 30 days")]
    WIDGET["home_widget"]
  end
  SWS["Sarvam WS saaras:v4 codemix"]
  SB["Sarvam Batch saaras:v4 + diarization"]
  GEM["Gemini: 3.8-flash, 3.5-flash-lite, embedding-2"]
  HUB["Qualcomm AI Hub (build time)"]
  CSS -->|broadcast| BRAIN
  A11Y --> BRAIN
  SMS <--> BRAIN
  BRAIN <-->|SendPort| VG
  BRAIN -->|state ≤5 Hz| OVL
  BRAIN --> SWS
  DIALER --> BRAIN
  BRAIN --> SB & GEM
  UI --> GEM
  BRAIN & UI --> DB
  BRAIN --> FILES & WIDGET
  HUB -.QDQ model.-> VG
```

**Process model.** There is one Android process and one Dart VM, with three Flutter engines: the app, the foreground service and the overlay.
- **State:** SQLite in WAL mode is the only shared state. Each engine opens its own connection (`busy_timeout=3000`).
- **Live events:** these travel over `IsolateNameServer` SendPorts, which work across engines in one process.
- **Overlay:** a stateless renderer.

**Where things run:**
- **On the phone:** VoiceGuard, VAD and far-end gating, the lexicons, fusion, OTP detection, retrieval and storage.
- **Sarvam:** speech-to-text.
- **Gemini:** rewrites, digest, Promises, live scam check, the agent and embeddings.

There is no backend.

---

## 2. Call pipeline

### 2.1 Before the call (brief in ≤300 ms)

1. **Screening.** The CallScreeningService (holds `ROLE_CALL_SCREENING`) calls `respondToCall(allow)` immediately, so it never blocks a call. It then broadcasts `{e164, ts}` to the brain through a BroadcastReceiver → EventChannel, about 100 Kotlin lines in total. `phone_state` RINGING is a second trigger and also covers outgoing calls.
2. **Lookup** is one indexed query on `person_phone`:
   - **Private person:** stop. No overlay, no capture, nothing stored.
   - **Known Person:** read the precomputed `person.brief_json`. There is no LLM call at ring time.
   - **New number:** show "New number" plus any `call_log` history.
3. **Caller brief** overlay. It shows:
   - the name, or "Probably: Raju, courier (2 calls, last on Dec 3)";
   - the last call's one-line summary;
   - open Promises both ways;
   - the last amount mentioned.
4. **Pre-warm.** The VoiceGuard isolate loads its session while the phone rings (2–4 s **[verify]**).

### 2.2 During the call

**Capture.** The Guard service is started from the UI (at onboarding and on every app open) and keeps running with a quiet notification. This is the only reliable way round the Android 14+ rule against creating mic services from the background. On OFFHOOK (non-Private calls only), the brain starts `record` `startStream` at 16 kHz mono PCM16 in 100 ms chunks. The audio source is `voiceRecognition` or `unprocessed`, **never `voiceCommunication`**, whose echo cancellation would subtract the loudspeaker voice **[verify on OriginOS]**. For an Unsaved person, a banner asks the User to turn on the speaker, and hides once far-end speech is detected.

**Far-end gating.** The mic hears both sides, so each 30 ms VAD frame is labelled *near* or *far*. One feature is its RMS against the User's near-field level, learned in the first 3 s and refined by a running 2-cluster split. The other is its 4–8 kHz to 0.3–3.4 kHz energy ratio, because loudspeaker telephony audio is band-limited. Far frames fill an 8 s ring buffer. With no far-end speech (speaker off), VoiceGuard **idles**, because it would only be scoring the User's genuine voice.

**VoiceGuard windows** are 64,600 samples built only from far-end frames. A gap over 1.5 s closes a window, which is then repeat-padded as in training. The stride is 2 s, or 4.04 s if inference takes over 1.5 s (as on the Z3). Inference runs in its own isolate on 4 threads.

**Sarvam streaming** runs only for Unsaved people, pitch mode or escalation.
- **Connection:** `wss://…/speech-to-text/ws?model=saaras:v4&mode=codemix&language-code=hi-IN&sample_rate=16000&input_audio_codec=pcm_s16le&vad_signals=true&flush_signal=true`. Auth is the `Api-Subscription-Key` header. The language code is the User's main language; try `unknown` for auto-detect if it handles codemix better **[verify]**.
- **Audio:** a JSON frame `{audio:{data, sample_rate:"16000", encoding:"audio/wav"}}` every 500 ms.
- **Keyterms:** up to 50, made of business terms, the names of the 30 most-called Persons, and "OTP, UPI, KYC".
- **Output:** final segments go into a 90 s text buffer, which feeds the lexicon, the chips and the Gemini check.

**Escalation (proposed small extension).** If VoiceGuard says `ai` on a call with a Saved contact, the brain opens the stream for the rest of the call. This catches the cloned-boss scam, and costs money only on suspicious calls.

**Fusion** runs on every new signal (section 6). The overlay gets `{level, reasons[], meter[], chips[]}` at up to 5 Hz.

**OTP shield.** It listens to `another_telephony` incoming SMS and to AccessibilityService notification text (which also catches RCS), matching `(?i)(otp|one.time|verification code|ओटीपी)` near `\b\d{4,8}\b`. It fires during a *risky call* (an Unsaved person, or a level above Looks real) or within 120 s after one. It shows a full-screen warning, "Don't read this code out. Banks never ask for it.", and vibrates `[0,400,200,400]`.

**Emergency-contact alert.** On the first Likely scam (held for 5 s), or on an OTP during a Likely-scam call, `sendSms` sends one SMS per call: "CallSathi: <User> is on a call that looks like a scam (<top reasons>) with <number>. Please call them now."

**Detail chips (Final).**
- Regex on the live text for ₹ amounts, Hindi number words, units, phone numbers and relative dates ("kal", "5 tarikh").
- `gemini-3.5-flash-lite` extraction every 20 s.
- One tap saves a chip as an `entity` row.

### 2.3 After the call

| t after hangup | Step |
|---|---|
| 0 s | ENDED: send `{"type":"flush"}`, wait ≤1.5 s, then close the WS and stop capture. Write the `call` row (duration from `call_log`). Unload VoiceGuard at +60 s. |
| 2–60 s | **Find the recording.** Query MediaStore audio (`photo_manager`, `READ_MEDIA_AUDIO`) for files created since the call started. Rank by the last 6 digits or the name in the filename, then by duration within ±3 s. Poll every 2 s, because dialers finalise files late. Known folders are `Recordings/Call/` (Samsung) and `Recordings/Record/Call/` (vivo) **[verify]**. Fallback: a one-time SAF folder pick. If there is no file but live capture ran, keep that PCM as the recording (`audio_source=live_capture`). |
| +3 s | Copy into app-private storage, hash it, set `audio_expires_at = ended + 30 d`. |
| +5 s | **Sarvam batch job** (`POST /speech-to-text/job/v1` → upload → start → poll every 5 s → `download-files`) with `saaras:v4`, `codemix`, `with_diarization`, `num_speakers=2` and keyterms. Calls under 30 s use sync `POST /speech-to-text`. Expect 20–60 s for a 3-minute call **[verify]**. |
| on result | **Post-call VoiceGuard pass:** up to 8 windows from the Other party's diarized segments on clean dialer audio. This gives Saved contacts a voice check even with the speaker off. |
| +5–10 s | **One Gemini digest call** (section 4), then one embedding batch. Everything is written in one transaction, which also refreshes `brief_json`, FTS, the vectors and the widget. |
| done | Notification: "Raju (courier): 2 Promises, recap ready". The p50 target is under 90 s. |

**Draft summary.** Live-streamed calls show a "Draft" summary from the live text within 10 s. It is replaced when the diarized result arrives.

**Threads.** The app engine runs screens only. The Guard engine runs the brain (event loop, WS, fusion, ingestion), with heavy JSON and AES in `Isolate.run`. The VoiceGuard isolate runs inference only, and the overlay engine only renders. `workmanager` handles retries and retention if the Guard has been killed.

**Network failure.** If the WS drops, it reconnects after 1, 2, 4 and 8 s, and the overlay says "Voice check only (offline)" while VoiceGuard keeps working. Every after-call remote step is a `job` row, retried after 30 s, 2 min and 10 min, then on a `connectivity_plus` change, with `workmanager` (network constraint) draining the queue. With no network, Ask falls back to FTS5-only search on the phone.

---

## 3. Memory data model

The store is `sqlite3` (^3, build hooks) with the **SQLite3MultipleCiphers** source (`PRAGMA key`) **[verify hook option]**, plus `sqlite3_vec` and FTS5. IDs are `INTEGER PRIMARY KEY`, because vec0 joins on rowids. Times are Unix ms.

```
person(id, display_name, name_source CHECK(contact|inferred|user), contact_id, role, org,
       aliases_json, is_emergency, profile_text, brief_json, call_count, first_call_at, last_call_at)
person_phone(e164 PK, person_id → person ON DELETE CASCADE)
private_number(hmac PK)        -- HMAC-SHA256(e164): the only trace of a Private person
call(id, person_id → person CASCADE, e164, direction CHECK(in|out|missed), started_at, ended_at,
     duration_s, live_streamed, far_end_detected, trust_level CHECK(looks_real|be_careful|likely_scam|unchecked),
     trust_reasons_json, voice_live_p_max, voice_post_p_median, audio_path NULL,
     audio_source CHECK(dialer|live_capture), audio_expires_at, pinned, stt_status, stt_job_id,
     summary, recap_draft, proc_version)
turn(id, call_id → call CASCADE, idx, speaker CHECK(user|other), t_start_ms, t_end_ms, text_original, lang)
passage(id, call_id → call CASCADE, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms,
        text_english, text_original, embed_text)
passage_fts  USING fts5(text_english, person_name, role, content='passage', tokenize='porter unicode61')
passage_ofts USING fts5(text_original, content='passage', tokenize='trigram')
passage_vec  USING vec0(passage_id INTEGER PRIMARY KEY, person_id INTEGER, embedding float[768] distance_metric=cosine)
person_vec   USING vec0(person_id INTEGER PRIMARY KEY, embedding float[768] distance_metric=cosine)
entity(id, passage_id → passage CASCADE, call_id, kind CHECK(amount|quantity|date|place|phone|role|org|item),
       raw_text, value_num, unit, value_date, t_ms, user_saved)
promise(id, call_id → call CASCADE, person_id → person CASCADE, passage_id, owed_by CHECK(user|other),
        what, amount_paise, due_at, due_phrase, status CHECK(open|done|cancelled), confidence, user_confirmed)
task(id, promise_id → promise CASCADE, title, due_at, state CHECK(draft|confirmed|done), external_ref)
note(id, person_id NULL → person CASCADE, kind CHECK(pitch|general), title, body, updated_at)
note_section(id, note_id → note CASCADE, idx, heading, body)   + note_vec vec0
proof_clip(id, call_id → call CASCADE, passage_id, t_start_ms, t_end_ms, file_path, quote_original, quote_english, shared_at)
trust_event(id, call_id → call CASCADE, t_ms, kind CHECK(voice|lexicon|llm|liveness|otp|alert), value, detail_json)
job(id, kind, call_id, state, attempts, next_run_at, last_error)
```

**Encryption.**
- **Database:** the key is 32 bytes from `Random.secure()`, kept in `flutter_secure_storage` (Keystore-backed). Set `PRAGMA secure_delete=ON`.
- **Audio:** stored app-private.
  - For Round 2, it relies on Android file-based encryption and the app sandbox.
  - For the Final, add AES-256-GCM in 64 KB chunks (`cryptography_flutter`), played through a decrypting `just_audio` `StreamAudioSource`.

**Retention.** A daily `workmanager` job deletes audio where `audio_expires_at < now AND pinned = 0` and nulls `audio_path`. Transcripts stay. Proof clips are the User's evidence: they outlive the audio's 30 days and are removed only with their call or Person.

**Deleting a Person** (also used when someone is marked Private later). It is one transaction after the User confirms:
1. Delete the Person's rows from the vec0 and FTS tables, via triggers, because virtual tables don't cascade.
2. `DELETE FROM person`, which cascades to calls, turns, Passages, entities, Promises, Tasks, Notes, Proof clips and trust events.
3. Delete the audio and clip files.
4. Offer to delete the dialer's own copies through `MediaStore.createDeleteRequest`, a system sheet of about 15 Kotlin lines.
5. If the Person is now Private, insert their `private_number`.
6. Refresh the widget.

**Versioning.**
- **Schema:** `PRAGMA user_version` with ordered Dart migrations, each in a transaction.
- **Processing:** `call.proc_version` (for example `"digest:v3|embed:gemini-embedding-2@768"`). A change queues `reprocess` jobs. These rebuild from the stored `turn` rows, so no speech-to-text runs again (ADR-0002).

---

## 4. Ingestion and indexing

### 4.1 Calls become Passages

One **digest** call to `gemini-3.8-flash` (low thinking **[verify param]**) uses structured JSON output.

**Input:** the diarized entries `{i, spk, t0, t1, text}`, the call direction, the User's name, the Person's known name and role, and the call date.

**Output:**
- **`speaker_map`:** which speaker is the User. Hint: on incoming calls the User usually says "Hello?" first.
- **`passages`:** consecutive turns grouped into **40–120 English words or 20–45 s**. A turn is split only if it runs over 60 s, and boundaries fall on topic shifts.
- **`text_english`** for each Passage: a short, faithful English rewrite that keeps names, numbers, units and dates exactly.

`text_original` is assembled by the app from the turns and never generated. **Quotes always come from `turn.text_original`.**

**Embed text.** Each Passage is embedded with a context header, so role queries match:
`[Call with Raju (courier, unsaved) · 3 Dec 2026 · incoming] Raju: … / You: …`
The previous Passage's last sentence is added for continuity.

### 4.2 Entities and Promises

The same call returns:
- **`entities[]`.**
  - Amounts are stored in paise ("12 hazaar" → 1,200,000).
  - Dates are resolved against the call date, keeping `due_phrase`.
  - Quantities keep their units.
  - Places, roles and organisations are free text.
- **`promises[]`** `{owed_by, what, amount_paise, due_at, due_phrase, passage_idx, confidence}`.
  - **Rule:** only explicit commitments ("kal tak bhej dunga"), never wishes or questions.
  - **Low confidence:** below 0.6, a Promise goes under "Possible Promises".
  - **Tasks:** Promises the User owes become **draft Tasks**. Confirming one opens `add_2_calendar` prefilled, which needs no OAuth.

### 4.3 Person profiles and roles for Unsaved people

The digest returns `other_party {name_said, role, org, evidence_passage_idx, confidence}`. Merging is deterministic Dart:
- **Saved contacts:** the contact's name always wins. An inferred role or organisation is added if confidence ≥ 0.7.
- **Unsaved people:** the name is the most frequent `name_said`; the role is the latest one with confidence ≥ 0.7. Variants ("dakiya", "courier wala") go into `aliases_json`.
- **Derived fields:** `profile_text` is built from a template, embedded into `person_vec` and indexed in FTS. `brief_json` is rebuilt in Dart without an LLM.
- **Save the contact (Final):** `flutter_contacts` opens the system insert screen prefilled with "Raju – courier".

### 4.4 Embeddings

- **Model:** `gemini-embedding-2` at **768 dimensions**. The fallback is `gemini-embedding-001` at 768; their vectors are not interchangeable, so `proc_version` records which model built them.
- **Task types:** document embeddings for storage, query embeddings for search **[verify embedding-2 still takes `task_type`]**.
- **What gets embedded:** Passage `embed_text`, Person `profile_text`, Note sections, and the agent's English query.
- **Batching:** one `batchEmbedContents` request per call (10–20 texts).
- **Size:** about 138 MB per month at 100 calls a day in float32. sqlite-vec `int8[768]` is available if storage becomes a problem.

### 4.5 Cost per call

Assumptions: a 3-minute call, ₹88/USD **[verify]**, and 30% of calls with an Unsaved person.

| Item | ₹ |
|---|---|
| Sarvam batch with diarization (3 × ₹0.59) | 1.77 |
| Sarvam live stream (30% × 3 × ₹0.49) | 0.44 |
| Gemini digest (~4.5k tokens in, 1.5k out, on 3.8-flash) | 0.80 |
| Live scam checks (12 × ~1.1k tokens, flash-lite, 30% of calls) | 0.17 |
| Embeddings | 0.03 |
| **Total** | **≈ 3.2** |

- **Sarvam** is about 70% of the cost.
- **Cheaper digest:** running it on `flash-lite` costs ₹0.45 instead, if codemix quality holds. Test this on Dec 18.

---

## 5. Agentic RAG

### 5.1 Loop and tools

The agent runs on `gemini-3.8-flash` (temperature 0.2) with function calling.
- **Budget:** at most 4 tool rounds and 8 s.
- **Visibility:** every step shows in a visible trace ("Searching calls: 'tile quote'… 3 found"). It is also logged under the logcat tag `CallSathiAgent`, for HackTracker's agent view **[ask the organisers what HackTracker reads]**.

| Tool | Arguments → returns |
|---|---|
| `search_calls` | `query` (English), `person_id?`, `role?`, `date_from/to?`, `direction?`, `has_kind?`, `k=8` → Passages with `call_id`, `t_start_ms`, speaker, English text, entities |
| `get_contact` | `person_id?` \| `name?` \| `role?` \| `number?` → ≤5 Persons with role, aliases, numbers, stats and brief |
| `get_promises` | `person_id?`, `owed_by?`, `status=open`, `due_before?` → Promises with their source Passage |
| `get_call` | `call_id` → summary and Passages, for reading around a hit |
| `get_clip` | `call_id`, `t_start_ms`, `t_end_ms` → `{clip_ref, has_audio}`; the app renders the player |
| `search_notes` | `query`, `person_id?` → Note sections |
| `create_task`, `add_event`, `draft_message` | return **draft cards only**. Execution (calendar, `wa.me/<e164>?text=`) happens in the UI after a tap. |

### 5.2 Hybrid retrieval in `search_calls`

1. **Vector:** a vec0 KNN for the top 40, filtered by `person_id` when given.
2. **Keyword:** FTS5 BM25 over `passage_fts` for the English query, **plus** `passage_ofts` (trigram) for the User's raw words, so "dakiya" also matches the original script. Top 40 each.
3. **Filters:** SQL joins on `call` and `entity`.
4. **Fusion:** RRF, `Σ 1/(60+rank)`. Boosts:
   - ×1.3 when the Passage has an entity of the requested kind;
   - ×1.2 when the Person matches;
   - `0.5^(age_days/45)` for "last time" queries.
5. **Context:** take the top 8 and attach their neighbouring Passages. The agent model itself acts as the reranker, which saves about 700 ms over a separate rerank call.

### 5.3 Citations and guardrails

1. **Citations:** the model cites `[[p:ID]]`. Dart turns each into a chip ("Raju · 3 Dec · 02:14") that opens Call detail and plays from `t_start_ms − 1 s`. IDs that weren't in this turn's tool results are dropped.
2. **No citation, no answer:** the UI shows "I couldn't find that in your calls" plus the top 3 hits.
3. **Number check:** any number not found in a cited Passage's text or entities is tagged "unverified".
4. **Quotes** are rendered by the app from `turn.text_original`. Private people are never stored, and action tools only draft.

### 5.4 Query planning

The system prompt includes worked plans:
- **"What did the tile guy quote?"**
  1. `get_contact(role="tiles")` → Ramesh, the tile supplier.
  2. `search_calls("price quote rate tiles", person_id, has_kind=amount)`.
  3. Answer "₹12,000 for 20 boxes [[p:88]]", then `get_clip`.
- **"mailman"** takes a **fast path** with no agent. Queries of three words or fewer, with no question word, run hybrid search over `person_vec`, FTS and Passages directly and return Person cards in under 400 ms.
- **"What do I owe this week?"** → `get_promises(owed_by=user, due_before=+7d)`.
- **Hindi or mixed questions:** the model turns them into English search arguments.

### 5.5 Latency, and reuse by the brief and pitch mode

| Path | p50 / p95 |
|---|---|
| Fast-path search | 250 / 400 ms |
| Agent answer | 3 / 6 s |
| Caller brief | 150 / 300 ms |

**Caller brief.** It is the precomputed output of the same `get_contact` and `get_promises` queries. Its "Ask about this Person" button opens Ask with `person_id` bound.

**Pitch mode (if time allows).**
- **Setup:** at call start, the pitch Note sections and their vectors are loaded into memory.
- **Highlight:** each final transcript segment embeds the last 30 s of text. The best-matching Note section is highlighted, with 0.15 hysteresis.
- **Quick answer:** runs the agent with `person_id` bound and a 5 s budget.

---

## 6. Trust check design

### 6.1 VoiceGuard on loudspeaker audio

- **Input:** far-end-gated windows (2.2), RMS-normalised to 0.1 as in `preprocess.normalize`, and repeat-padded.
- **Calibrated score:** `p = sigmoid(logit − c)`. `c` starts at `logit(0.054)`, the dev threshold, and is **re-fit on Dec 17** on our own loudspeaker set:
  - 20 genuine calls and 20 clone calls (ElevenLabs and IndicF5 Hindi, played from a laptop into a phone that calls the test phone);
  - recorded on the A56 and the Z3, in a quiet room and a noisy one.
- **Thresholds:** per-window `T_lo` gives about 5% false positives on genuine calls, and `T_hi` about 1%. Both are tuned on a hidden Debug histogram screen.
- **Call-level voice state:**

  | State | Rule |
  |---|---|
  | `unknown` | fewer than 3 far-end windows |
  | `ai` | 2 of the last 3 windows ≥ `T_hi`, or the median ≥ `T_hi` |
  | `unsure` | median ≥ `T_lo` |
  | `human` | anything else |

- **Meter vs decision:** the meter shows an EMA (α = 0.4) for feel. Decisions never rest on one window.
- **Post-call:** the post-call pass uses thresholds re-fit on dialer audio. If it disagrees with the live state, Call detail shows both.

### 6.2 Scam-talk detection

**Lexicon (on the phone, instant).** Port `linguistic.py` to Dart and extend it.

- **Strong signals:**
  - a credential request: OTP, PIN, CVV or password *plus* a request verb (bata, batao, share, bhejo, sollunga, sanga);
  - "digital arrest", or CBI or customs with parcel or drugs;
  - remote-access apps (AnyDesk, TeamViewer, QuickSupport);
  - KYC with expire or block;
  - UPI collect, or "scan to receive".
- **Weak signals:** urgency, secrecy, authority, account block.
- **Matching:** whole words for Latin script, substring for Indic scripts.

**Gemini check.** `gemini-3.5-flash-lite` reads the last 60 s of text every 15 s, and **immediately on a strong lexicon hit**. It returns `{scam_signals:[{category, quote, said_by_other_party}], money_request, credential_request, claimed_identity, confidence}`.

This step exists because the stream has no diarization. "I'll never share my OTP", said by the User, must not count.

### 6.3 Fusion rules (deterministic; within a call the level only goes up)

| Trust level | When |
|---|---|
| **Likely scam** | A strong signal the LLM confirms as said by the Other party, **or** voice `ai` + (`money_request` or `credential_request`) |
| **Be careful** | Voice `ai` alone ("Many genuine businesses use AI voices"), **or** an unconfirmed strong lexicon hit, **or** 2 or more weak categories, **or** a failed liveness challenge, **or** voice `unsure` + a money request |
| **Looks real** | 3 or more `human` windows and no signals. Before that, the overlay shows "Checking". |

- **Reasons:** every level shows its reasons with quotes, for example "Asked for your OTP: 'OTP bata dijiye'".
- **The one way down:** a passed liveness challenge clears a Be careful that came *only* from the voice.
- **Saved contacts:** without escalation, only the voice rows apply.

### 6.4 Liveness challenge

1. **Challenge.** The User taps "Live check". The overlay shows "4-7-2-9 neela" (digits from `Random.secure()`) in Geist Pixel, with "Ask them to repeat this". If streaming is off, it opens the Sarvam WS for 20 s.
2. **Pass** needs all three:
   - at least 3 of 4 digits heard within 20 s, using a digit map extended to Marathi (don, pach, saha) and Tamil (ondru…onbathu), in both scripts;
   - the colour word heard;
   - a median `p` below `T_lo` on the response windows.
3. **Fail:** anything else, including a timeout.
4. **Latency:** response latency is shown for information only. Without diarization it's too noisy to decide on.

### 6.5 False alarms

- **Wording:** the overlay never says "fake". Red and yellow states always offer "Hang up and call back on the official number".
- **Mistake button:** "This was a mistake" on Call detail labels that call's window scores in `trust_event`. A CSV export feeds re-calibration before the Final.
- **Thresholds:** they live in `trust_policy.json`, which the Debug screen can override on the phone. This lets us tune at the venue without a rebuild.

---

## 7. Frontend (Flutter)

**State and navigation.** State uses `flutter_riverpod` 3 without codegen; it feels like hooks or Zustand and avoids `build_runner`. Navigation uses `go_router` `StatefulShellRoute` with four tabs.

**Screens.**
1. **Onboarding** (Geist Pixel Grid hero, film grain).
   - **Consent:** DPDP consent ("Call audio goes to Sarvam for transcription; memory stays on this phone").
   - **Personalisation:** language and business terms.
   - **Permissions,** in order: phone, call log and contacts; mic and notifications; SMS; the call-screening role (`RoleManager.createRequestRoleIntent`); display over apps; **accessibility**, with a guided "Allow restricted settings" step for sideloaded APKs (`adb install` is usually exempt **[verify on OriginOS 7]**); battery optimisation off; vivo auto-start.
   - **Dialer auto-record check:** a deep link to dialer settings, then a test that finds the newest recording.
   - **Private people:** a multi-select over Saved contacts, pre-ticking starred contacts and the Family and Friends groups.
   - **Emergency contact** picker.
   - **Model download:** 356 MB from Hugging Face via `background_downloader`, SHA-256 checked. Use `adb push` for demos.
2. **Home:** Ask bar, Promises due, recent calls with Trust badges, missed-call triage (if time allows).
3. **Calls → Call detail:**
   - summary and recap;
   - a Trust timeline;
   - the transcript, with an "Original / English" toggle;
   - Promises with confirm buttons;
   - a player with "Make Proof clip" (a 10 s range) and a pin toggle.
4. **People → Person detail:** profile, calls, Promises, Notes, Private toggle, delete.
5. **Ask:**
   - chat with a step trace, citation chips and draft cards;
   - hands-free mode: speech goes through Sarvam sync REST, and `flutter_tts` reads the answer back.
6. **Promises:** two lists, "You owe" and "Owed to you", with clash warnings.
7. **Notes.**
8. **Settings,** including **"On-phone AI"**: model, execution provider, ms per window and windows today, for the judges.
9. **Debug** (hidden): threshold histograms, demo replay, job queue.

**In-call overlay** (`flutter_overlay_window`; switch to the accessibility overlay if OriginOS hides it during calls). Collapsed, it's a draggable 64 dp pill with the level icon, word and pixel voice bars. Expanded, it adds reasons, "Live check", chips and pitch notes. The OTP shield is full screen. The bars repaint at 10 Hz in a `RepaintBoundary` with stepped animation, which suits the LED look and saves GPU. `BackdropFilter` can't blur another app's window, so the overlay's "glass" is `ink-2` at 92% with the 10% edge and top highlight. Real blur is only on the in-app nav bar.

**Widget** (`home_widget`, an XML layout): "You owe 3 · Owed to you 2" plus the next 3 Promises. It refreshes after ingestion and at midnight.

**BRAND.md → theme.**
- **Colours:** `ColorScheme.dark(surface: ink1, onSurface: paper, primary: amber500, onPrimary: amberInk, error: red500, outline: white9%)`, with an `ink0` scaffold.
- **Trust colours:** `ThemeExtension<TrustColors>(looksReal: mint400, beCareful: yellow400, likelyScam: red500)`.
- **Fonts:** Geist, Geist Mono and Geist Pixel as TTFs **[verify that Geist Pixel ships as TTF; otherwise convert the woff2]**.
- **Number features:** `FontFeature.tabularFigures()`, `stylisticSet(1)` and `FontFeature('cv11')`.
- **Labels:** Mono 11, letter-spacing 0.88, uppercase, grey-500.
- **Shape and motion:** radius 10; 1 px borders at white 9%; pressed buttons scale to 0.97; static bars under `disableAnimations`.
- **Rules:** one filled amber action per screen. Trust levels always show an icon plus the word.

---

## 8. Models and APIs

| Use | Model / endpoint |
|---|---|
| Live speech-to-text | `wss://api.sarvam.ai/speech-to-text/ws`, `saaras:v4`, `codemix`, `Api-Subscription-Key` |
| After-call speech-to-text | Sarvam Batch: `POST /speech-to-text/job/v1`, `GET …/{job_id}/status`, `POST …/download-files`, with `with_diarization` and `num_speakers=2`. The REST paths for upload and start, and where the diarization flags go, are **[verify]**; the docs show them only through the SDK. Calls under 30 s use `POST /speech-to-text`. |
| Digest, agent | `gemini-3.8-flash` via REST `…/v1beta/models/gemini-3.8-flash:generateContent`, header `x-goog-api-key`. Plain `http`, because the old Dart SDK is deprecated. |
| Live scam check, chips | `gemini-3.5-flash-lite` |
| Embeddings | `gemini-embedding-2:batchEmbedContents`, 768 dimensions |
| AI voice | VoiceGuard XLS-R + AASIST ONNX, `waveform[1,64600]` → `spoof_logit` |

**VoiceGuard runtime.**
- **Plugin:** `flutter_onnxruntime` (v1.10, ORT 1.28), loading the model **from a file path** so a 356 MB asset isn't copied twice **[verify path loading]**.
- **Plugin fallback:** if inference blocks the main thread (overlay jank), switch to `onnxruntime_v2`. It uses `dart:ffi` and `runAsync`, runs in our own isolate and exposes `appendQNN`.

**Execution provider plan.**
1. **Round 2: CPU EP with 4 threads,** on the existing dynamic int8 model. Measure ms per window and RSS on the A56 and Z3. The `.ort` format with `use_ort_model_bytes_for_initializers` may cut peak RAM **[verify]**.
2. **Final: NPU** (Hashim, from Dec 17, in parallel).
   - Export fp32 with a static shape `[1,64600]`.
   - Make a **static QDQ w8a16** model, with 200 dev windows for calibration.
   - Compile and profile it on a hosted **Snapdragon 8 Elite in Qualcomm AI Hub**.
   - Accept it only if test EER is within 1 point of fp32.
   - On the phone, run it with ORT's **QNN EP** (`backend_path=libQnnHtp.so`, from the `onnxruntime-android-qnn` 1.24.x AAR, overriding the plugin's Gradle dependency **[verify]**) and `ep.context_enable=1` so loads after the first are fast.
   - NNAPI is not used: it's deprecated and can't run MatMulInteger graphs.
3. **AASIST-L (about 25% EER):** only a fallback for the Z3, and never able to raise the level above Be careful.

**Expected latency per window** (about 150 GFLOP), all **[verify]**: iQOO 16 CPU int8 about 0.5–0.9 s; iQOO 16 HTP QDQ about 60–150 ms; A56 CPU about 1.5–2.5 s; Z3 CPU about 3–4 s. RSS is 0.5–0.7 GB while loaded, so the model is loaded only from ringing until 60 s after the call.

**Prompt outlines.**
- **Digest:**
  - "You process one call between the User (<name>, <business>) and <person>. Input: diarized codemix turns. Output: JSON per schema."
  - "Rewrite each Passage in short plain English, keeping every name, number, unit and date exactly; never add facts."
  - "Summary: 3 English lines (who, what, next)."
  - "A Promise is an explicit commitment; record who owes it, what, amount, due date, resolving relative dates against <date, weekday>."
  - "other_party: name and role only if stated or clearly implied, with the evidence passage."
  - "Recap: one line starting 'As discussed:'."
- **Live scam check:**
  - "60 s of a live call transcript, no speaker labels; the User is <name>."
  - "Report only signals plausibly said by the other party, with exact quotes, from these categories: …"
  - "Ordinary business payment talk is not a signal unless it comes with urgency or secrecy."
- **Agent:**
  - "Answer only from tool results; translate the question into English search terms; resolve people with get_contact first."
  - "Cite every fact as [[p:ID]]; if nothing relevant is found, say so."
  - "Never invent numbers; actions are drafts the User confirms."
  - Plus the worked plans in 5.4.

**Cost for 100 calls a day:** Sarvam about ₹221, Gemini (digest, checks, embeddings) about ₹100, and the agent (about 10 questions) about ₹10, for **about ₹330 a day, or ₹10k a month**. For the hackathon, Sarvam's ₹100 signup credit covers about 55 diarized minutes, so top up about ₹1,000. Gemini's free tier covers development.

---

## 9. Managed services and infrastructure

| Service | Cost | Verdict |
|---|---|---|
| **Qualcomm AI Hub** | Free **[verify terms]** | **Yes.** It's the only way to prove the NPU path before Dec 26, and it gives real latency numbers for the pitch. It's used at build time only, with no User data. |
| **API key restrictions** | ₹0 | **Yes.** Restrict the Gemini key to our package and SHA-1, sending `X-Android-Package` and `X-Android-Cert` from REST **[verify]**. Use a separate low-balance Sarvam key in the APK we share. |
| Key proxy (Cloudflare Worker) | Free tier | **Later.** It's stateless, so it fits "no backend database", and takes about 2 hours. Not worth it before the Final. |
| Crash reporting, remote config | — | **No.** Breadcrumbs risk leaking transcripts. `adb logcat`, an exportable local log and the `trust_policy.json` override on the phone are enough. |

---

## 10. Build order for two people

- **Dev A, "Phone":** platform, audio, VoiceGuard, overlay.
- **Dev B, "Memory":** DB, Sarvam batch, Gemini, RAG, screens.
- **Hashim:** the model export, in parallel with whichever role he takes.

| Day | Dev A | Dev B |
|---|---|---|
| **Dec 16** | **Spike, go/no-go by 1 pm:** AccessibilityService + Guard service + `record` stream. Calls on the A56 and Z3 with the speaker on and off, trying the `voiceRecognition`, `unprocessed` and `mic` sources, logging `isClientSilenced` and levels. Find the recording folders. **Afternoon:** the Kotlin CallScreeningService, role request and EventChannel; `phone_state`; the brain skeleton. | App skeleton, theme and fonts. **sqlite3mc + sqlite3_vec + FTS5 in one build on a device** (risk test). Schema v1. Sarvam batch client on a saved recording. Gemini structured-output test. |
| **Dec 17** | VoiceGuard on CPU: ms per window, RSS, far-end gating. Record the 20+20 loudspeaker set; Debug histograms. *(Hashim: QDQ export and AI Hub.)* | After-call lane end to end: recording → Sarvam → digest → Passages, Promises, summary → embeddings → Call detail. `job` queue. |
| **Dec 18** | Sarvam WS, lexicon port, fusion, overlay v1, speaker banner. | Hybrid search, `get_contact`, `get_promises`, `create_task`, the agent loop with its trace, Ask with citations and guardrails, the fast path. Test flash-lite against 3.8-flash for the digest. |
| **Dec 19** | Gemini scam check, liveness challenge, OTP shield, post-call VoiceGuard. | Caller brief and lookup, onboarding (Private people, Emergency contact), Home and People screens, retention job. |
| **Dec 20** | Fixes on both phones and 3 demo dry runs in the morning. Video by 4 pm, then submit. | Same. |

**Demo fakes** (built on Dec 19 and kept for the Final):
- **Demo replay.** "Replay call" in Debug feeds a WAV file through the *same* brain pipeline in place of the mic. It is labelled as a replay in Debug and never shown as live.
- **Seeded Memory.** 25 scripted calls (tile supplier, the "dakiya", Mehta's quote) go through the real digest path. One or two real recorded calls are included for Proof clips.
- **Clone call.** An IndicF5 or ElevenLabs "SBI KYC" script plays from a laptop into a second phone that calls the demo phone. A teammate sends the OTP SMS.

**Final, Dec 26–27 (30 hours):**

| Hours | Work |
|---|---|
| 0–3 | Repeat the Dec 16 spike on the iQOO 16 (Android 17). Find the recording folder. Run the QNN EP with the QDQ model. Re-fit `c`, `T_lo` and `T_hi` on that phone. |
| 3–12 | Detail chips, WhatsApp recap, Save the contact, Promise tracker and widget, Proof clip. Cutting AAC needs `MediaExtractor` + `MediaMuxer`, about 40 Kotlin lines; this is a second native exception, since `ffmpeg_kit_flutter` was retired. WAV is sliced in Dart. |
| 12–18 | Emergency-contact alert; daily digest (`flutter_local_notifications` at 8 pm); clash check (SQL group by due day, plus one Gemini sentence); audio AES. |
| 18–24 | HackTracker hygiene: `dumpsys batterystats`, Android Studio Profiler, check the model unloads, cap threads, check overlay FPS. |
| 24–30 | Hands-free Ask, polish, freeze, pitch. |

---

## 11. Top risks and fallbacks

| # | Risk | Fallback |
|---|---|---|
| 1 | No mic audio during calls on OriginOS 7 / Android 17 | Capture natively inside the AccessibilityService (about 60 Kotlin lines, `AudioRecord` → EventChannel). Last resort: post-call voice check plus demo replay. Ask the organisers now about system access on the iQOO 16. |
| 2 | Accessibility blocked by restricted settings or Enhanced Confirmation Mode | `adb install`, plus a guided "Allow restricted settings" step. |
| 3 | False alarms on loudspeaker audio (the int8 model is weaker than 2.97%) | k-of-n windows; an AI voice alone stops at Be careful; ~1% false-positive thresholds from our own data; post-call check on clean audio; liveness challenge. |
| 4 | Too slow or hot on CPU, or QNN rejects the dynamic int8 graph | Longer stride; far-end-only inference; static QDQ via AI Hub; CPU int8 on the 8 Elite (likely under 1 s). |
| 5 | No dialer recordings | SAF folder pick; live capture as the recording; metadata-only call plus the User's Note. |
| 6 | Sarvam outage, latency or credits | Lexicon on whatever text arrived; batch retry queue; sync REST for short audio; demo replay. |
| 7 | sqlite3mc and sqlite-vec won't build together | `sqlcipher_flutter_libs`, vectors as BLOBs, brute-force cosine in an isolate (about 30 ms at 50k Passages). |
| 8 | Bad Gemini JSON or invented Promises | Schema validation, one retry with the error, then flash-lite. Promises below 0.6 confidence are hidden, and the User confirms every Task. |
| 9 | State bugs across Flutter engines | SQLite is the only state; one brain owns the call; the overlay only renders. |
| 10 | HackTracker penalties for battery, heat or RAM | Model loaded only for non-Private calls with far-end speech, unloaded after 60 s; 10 Hz overlay; one Gemini call per call. |

---

## 12. What makes this plan better

- **Far-end gating.** VoiceGuard scores only the Other party and idles when the speaker is off. Otherwise the User's own genuine voice dilutes every window. A **post-call pass on the clean dialer recording** gives every call a voice check, Saved contacts included.
- **Built on the model's real numbers.** The int8 model has 5.42% EER, and the dev threshold flagged 14% of genuine clips. Hence k-of-n decisions, re-fitting on loudspeaker audio, on-phone thresholds, and a real NPU path (static QDQ → AI Hub → QNN EP) instead of NNAPI.
- **One LLM call per call; everything else deterministic.** A single structured digest produces Passages, rewrites, entities, Promises and the profile. Briefs, merges, fusion and citation and number checks are plain Dart. That means about ₹3.2 per call, no LLM at ring time, quotes only from the original transcript, and no uncited numbers.
- **Event-triggered scam confirmation.** The stream can't tell speakers apart. A strong lexicon hit gives Be careful at once, and an LLM check attributes the words before Likely scam. A User saying "OTP" never texts the Emergency contact.
- **A demo that can't fail.** Replay through the real pipeline, Memory seeded through the real digest, on-phone thresholds, and the foreground-service strategy proven in the first four hours of Dec 16.
