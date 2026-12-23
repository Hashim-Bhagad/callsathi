# CallSathi final technical plan

Decided Dec 14, 2026 by Claude Fable 5.2, from the three architect plans and their three reviews. This is the plan the team builds from. The reasons behind each contested choice are in `DECISION_LOG.md`.

**Updated Dec 14, 2026 (ADR-0009):** the language models and embeddings run on Fireworks AI instead of Gemini. Sections 1, 2.3, 3, 4, 5, 6.2, 7, 8, 9 and 10 below reflect that.

**How to read the marks**
- **[verify]**: check against the live API or docs before relying on it (a 10-minute curl or Node script settles most of them).
- **[verify on device]**: only a real phone can settle it. Each one has a named day and a fallback.

Terms follow `GLOSSARY.md` exactly.

**Six facts this plan rests on (all checked on Dec 14):**
1. **The on-phone int8 model is not the 2.97% model.** 2.97% EER is the fp32 XLS-R on 3,733 test clips. On a paired 332-clip set the int8 export scored 5.42% against fp32's 4.22%, and caught 13 of 16 team clones against 16 of 16 (`voice-guard-hashim/README.md:92`, `:198`).
2. **The int8 file is dynamically quantised:** 213 `MatMulInteger` and 163 `DynamicQuantizeLinear` nodes, no QDQ nodes (byte scan; `backend/models/xlsr-aasist-indic-v0.1-int8.json` agrees). The QNN provider also rejects dynamic shapes. "VoiceGuard on the NPU" needs a new fixed-shape export, and neither test phone can prove it (Exynos A56, Snapdragon 768G Z3).
3. **Sarvam's live stream has no speaker labels.** It gives segment timestamps, and codemix applies to final segments only. Speaker separation exists only in the Batch API.
4. **Android will not create a microphone foreground service from the background**, and an accessibility service is not an exemption. The service must start while the app is visible and stay running.
5. **Language models run on Fireworks AI (ADR-0009).** Digest and agent: DeepSeek V4.1 Flash ($0.30 / $1.20 per million tokens). Live confirmation: GLM 5.3 Flash ($0.15 / $0.50). Embeddings: Qwen3 Embedding 8B at 768 dimensions ($0.10). Fireworks keeps no prompt or output data for open models by default. Gemini is the fallback if these fail the Dec 18 evaluation.
6. **Sarvam costs ₹0.49 a minute (live or batch) and ₹0.59 with diarization.** New accounts get ₹100 of credit.

---

## 1. Architecture overview

```mermaid
flowchart TB
  subgraph PHONE["Phone (one Android process)"]
    CSS["CallScreeningService (Kotlin, about 100 lines)<br/>number at ring, always allows the call"]
    A11Y["AccessibilityService (plugin)<br/>makes mic capture legal during calls"]
    subgraph GUARD["Guard foreground service, type microphone (flutter_foreground_task)"]
      BRAIN["Brain isolate: call session, PCM ring, quality gates,<br/>lexicon, fusion, OTP rule, job queue, ingestion"]
      VG["VoiceGuard: ONNX Runtime<br/>CPU now, QNN HTP at the Final"]
    end
    OVL["Overlay engine (flutter_overlay_window)<br/>renders state, owns nothing"]
    UI["App engine (Riverpod, go_router)<br/>screens, Ask agent loop, user edits"]
    DB[("SQLite via sqlite3 + SQLite3MultipleCiphers<br/>FTS5, sqlite-vec, WAL")]
    FILES[("App-private audio and Proof clips")]
    SYS["Dialer recordings, SMS, contacts,<br/>calendar, widget, TTS"]
  end
  SWS["Sarvam realtime WS<br/>saaras:v4 codemix"]
  SB["Sarvam Batch<br/>saaras:v4 + diarization"]
  GEM["Fireworks AI: DeepSeek V4.1 Flash, GLM 5.3 Flash,<br/>Qwen3 Embedding 8B"]
  HUB["Qualcomm AI Hub (build time only)"]
  CSS -->|number, direction| BRAIN
  A11Y -.same app UID.-> BRAIN
  BRAIN <--> VG
  BRAIN -->|state at 5 Hz or less| OVL
  BRAIN -->|PCM, eligible calls only| SWS
  SWS -->|partial and final text| BRAIN
  BRAIN -->|recording| SB
  BRAIN -->|text only| GEM
  UI -->|text only| GEM
  BRAIN --> DB
  UI --> DB
  BRAIN --> FILES
  BRAIN <--> SYS
  UI <--> SYS
  HUB -.exported model.-> VG
```

**Where things run**

| Place | What runs there |
|---|---|
| Phone | VoiceGuard, quality gates, scam lexicon, Trust level fusion, OTP rule, retrieval (FTS5 + sqlite-vec KNN), all storage |
| Sarvam | Speech-to-text only (audio leaves the phone, ADR-0003) |
| Fireworks AI | Digest (rewrites, summary, entities, Promises), live scam confirmation, the agent, embeddings (text only; not stored by Fireworks) |
| Qualcomm AI Hub | Build-time model export and profiling. No User data. |

There is no backend and no backend database (ADR-0006).

**Process model: three Flutter engines, strict ownership**
- **App engine:** screens, the Ask agent loop, User edits.
- **Guard engine (the brain):** owns the call session and every ingestion write. It lives in the foreground service, so it works with the app closed.
- **Overlay engine:** a stateless renderer. It never opens the database and never receives PCM.
- **Shared state is SQLite only** (WAL, `busy_timeout=3000`, one connection per engine). The brain writes call data. The app engine writes only User actions.
- **Live events:** brain → overlay over an `IsolateNameServer` SendPort (fallback `FlutterOverlayWindow.shareData`) **[verify on device, Dec 16]**. App ↔ brain: `FlutterForegroundTask.sendDataToTask` and `sendDataToMain`.
- **Shared DTOs, frozen in the first 90 minutes of Dec 16:** `CallEvent`, `TranscriptEvent`, `TrustState {level, reasons[], meter[], chips[], banner}`, `CallEnded`, `AgentStep`.

---

## 2. Call pipeline

### 2.1 Before the call (brief on screen within 300 ms of the event)

1. **Screening.** The Kotlin `CallScreeningService` holds `ROLE_CALL_SCREENING`. In `onScreenCall` it responds "allow" at once (deadline 5 s, our budget 100 ms) and broadcasts `{e164, direction, ts}` to the brain. It never blocks a call. With `READ_CONTACTS` it also sees calls from Saved contacts, and it sees outgoing calls. `phone_state` (RINGING, OFFHOOK, ENDED) is the second trigger, and the fallback if the role is refused.
2. **Private gate first.** The brain checks `HMAC-SHA256(e164)` against `private_number`. On a match it stops: no overlay, no mic, no row, no upload.
3. **Lookup.** One indexed read on `person_phone`:
   - **Known Person:** read the precomputed `person.brief_json`. No model call happens at ring time.
   - **Unsaved person seen before:** "Probably: Raju, courier (2 calls, last on Dec 3)".
   - **New number:** "New number", plus the standby Trust check pill.
4. **Caller brief card** (overlay): name, last call in one line, open Promises both ways, last amount with its date. Without the role or the overlay permission, the brief appears in the Calls tab.
5. **Pre-warm.** The VoiceGuard session loads while the phone rings (2 to 4 s **[verify on device]**).

### 2.2 During the call

**Capture.**
- The Guard service is started from the UI (end of onboarding, and every app open) and stays up with a quiet notification, "CallSathi is protecting your calls". After a reboot, a notification "Tap to turn on call protection" restarts it; a tap on a notification or on our widget is an allowed start.
- On OFFHOOK the brain starts `record.startStream`: 16 kHz, mono, PCM16, audio source **`voiceRecognition`**. Never `voiceCommunication` (its echo canceller removes the loudspeaker voice). Android lets the app of an enabled accessibility service keep capturing during a call, which is how third-party call recorders work **[verify on device, Dec 16: the gate for everything live]**.
- PCM goes to an 8 s RAM ring and, for the whole call, to a temporary WAV in app-private storage (see 2.3).

**Speaker state.** Read `AudioManager.isSpeakerphoneOn` through `audio_session` **[verify on device]**. For an Unsaved person the overlay shows "Turn on the speaker so CallSathi can check this call" until it is on. We never switch it ourselves. With the speaker off, live VoiceGuard idles (it would only hear the User) and the level reads "Not checked: speaker is off".

**VoiceGuard windows** (every call except with a Private person, while the speaker is on).
- A window is 64,600 contiguous samples (4.04 s). Never stitch non-adjacent audio: the model was trained on contiguous clips.
- **Quality gates:** at least 1.5 s of voiced frames (energy VAD, RMS above 0.015), under 2% clipped samples, and no ringback tone (a Goertzel check at 400 Hz, for outgoing calls).
- **Cadence:** one inference in flight; the newest valid window wins. Stride is 2 s for the first 30 s. Once the voice state settles as `human` (5 windows), drop to one window every 10 s. Return to 2 s if a window reaches `T_lo` or a liveness challenge starts. If inference takes over 1.6 s, stride is 1.25 × the measured time.

**Sarvam live stream** (only for an Unsaved person, or with pitch mode on).
- Connect: `wss://api.sarvam.ai/speech-to-text-realtime/ws?model=saaras:v4&mode=codemix&language_code=<User's language, e.g. hi-IN>&encoding=linear16&sample_rate=16000&return_timestamps=true&keyterms=<URL-encoded JSON array>`, header `Api-Subscription-Key`.
- Send `{"event":"audio_input","audio":"<base64 PCM>"}` every 100 ms. Send `{"event":"end"}` at hang-up.
- Receive `transcript.partial` (display only) and `transcript.final` (`text`, `start_s`, `end_s`). Finals feed a 90 s text buffer, the lexicon, the chips and the scam confirmation.
- Keyterms (up to 50, each up to 64 characters): the User's business terms, the names of the 30 most-called Persons (never Private people), and "OTP, UPI, KYC".
- Test `language_code=auto` against the fixed code on Dec 18 and keep the better one **[verify]**.

**Trust check fusion** runs on every new signal (section 6). The overlay receives `TrustState` at 5 Hz or less.

**OTP shield (acts on its own).** `another_telephony` delivers incoming SMS to the brain. An SMS is an OTP if `(?i)(otp|one.time|verification code|ओटीपी)` appears within 40 characters of `\b\d{4,8}\b`. The shield fires when a call is active (or ended under 120 s ago) and either:
- the Trust level is Be careful or Likely scam; or
- the call is with an Unsaved person **and** the SMS is financial (`bank|upi|a/c|account|debit|credit|card|txn|net ?banking`).

Delivery codes (`delivery|order|parcel|courier`) never fire it: our users read those out all day. The shield is full screen: "Do not read this code out. Banks never ask for it.", vibration `[0,400,200,400]`, a large Dismiss button. The code is never stored or forwarded.

**Emergency-contact alert (acts on its own).** When the level has been Likely scam for 5 s, send one SMS per call: "CallSathi: <User> is on a call that looks like a scam (<top reason>) with <number>. Please call them now." There is no cancel button (a scammer would coach the User to press it). An uncertain send is logged "Delivery unknown" and never resent automatically. The trigger is Likely scam only (decision log, team item 1).

**Detail chips (Final).** Regex on each final segment finds ₹ amounts, number words ("barah hazaar"), units, phone numbers and relative dates ("kal", "5 tarikh"). The 20-second Flash-Lite check (6.2) adds places and quotes. One tap saves a chip as a Note linked to the Call.

**Pitch mode (only if time allows).** Each final segment is matched against the User's pitch Note sections (FTS first, vectors at most every 3 s) and the best section is highlighted. "Quick answer" runs the agent with `person_id` bound and a 5 s budget.

### 2.3 After the call

| Time after hang-up | Step |
|---|---|
| 0 s | Send `end` to Sarvam, stop capture, erase the RAM ring, dismiss the overlay. Write the `call` and `trust_event` rows. Unload VoiceGuard after 30 s. |
| 2, 5, 15, 45 s | **Find the dialer recording.** Query MediaStore audio (`photo_manager`, `READ_MEDIA_AUDIO`) for files created between call start − 5 s and call end + 90 s. Fallback: the folder the User picked once through SAF. Known folders: `Recordings/Call/` (Samsung), `Record/Call/` or `Recordings/Record/Call/` (vivo, iQOO) **[verify on device]**. |
| on a match | **Accept a file only if** its duration is within max(5 s, 10%) of the `call_log` duration, its size is stable across two polls, and it is the single best match (number digits or name in the filename break ties). Otherwise show "Pick the recording" on the Call. Copy the file into app-private storage, set `audio_expires_at = ended_at + 30 days`, delete the temporary WAV. |
| no file at 45 s | If the speaker was on, keep the temporary WAV as the recording (`audio_source=live_capture`). Otherwise the Call is metadata-only. |
| next | **Sarvam Batch** for every Call with audio and at least 10 s of talk (one code path; the sync API has no diarization). Steps in section 8. |
| on result | **One digest call** (Fireworks) (section 4), then **one embedding batch**. One transaction commits everything, after checking the Call still exists with the same `ingest_rev`, and refreshes `brief_json`, FTS and the widget data. |
| done | Notification: "Raju (courier): 2 Promises, recap ready". Target p50 under 90 s for a 3-minute call **[verify, Dec 17]**. |

**Draft summary (Final).** For streamed calls the digest runs once on the live text within 10 s of hang-up, shown as "Draft" until the diarized result replaces it. Pull this into Round 2 only if batch p50 measures above 60 s.

**Missed events.** On every app open and Guard start, the brain reads `call_log` entries newer than `meta.call_log_watermark`, applies the Private gate, and ingests any Call it did not see live. The after-call lane works even if the live lane fails completely.

### 2.4 Threads, isolates and services

- **One foreground service, one notification, one mic stream.** The Guard isolate runs the event loop, ring, socket, fusion and job queue; heavy JSON goes through `Isolate.run`.
- **VoiceGuard** only runs inference. If the plugin blocks the platform thread (test on Dec 17 with the overlay bars animating), move inference to an FFI isolate.
- **`workmanager`** runs the daily retention sweep, and drains the job queue if the Guard was killed.

### 2.5 When the network fails

- **During a call:** VoiceGuard keeps working. The stream reconnects after 1, 2 and 4 s with no audio replay. The overlay shows "Voice check only (offline)", and without text the level cannot go above Be careful.
- **After a call:** every remote step is a `job` row (`find_recording → stt_submit → stt_poll → digest → embed → done`), retried after 30 s, 2 min and 10 min, then on a `connectivity_plus` change. The Call shows Awaiting recording, Queued offline, Transcribing or Indexed. A stored `stt_job_id` is polled, never resubmitted.
- **Ask, offline:** FTS5-only search, labelled "Offline results".

---

## 3. Memory data model

**Store.** `sqlite3` ^3.9 with build hooks, source `sqlite3mc` (SQLite3MultipleCiphers):

```yaml
hooks:
  user_defines:
    sqlite3:
      source: sqlite3mc
```

Check at startup that `PRAGMA cipher_version` returns a value (Dart can silently fall back to the system SQLite) and that FTS5 is compiled in **[verify on device, Dec 16 morning]**. Vectors live in `sqlite-vec` `vec0` tables inside the same encrypted file (ADR-0008): `passage_vec`, `person_vec` and `note_vec`, each with rowid equal to the owning row's id and an `AFTER DELETE` trigger on the owner. The `BLOB` columns below hold every vector as normalised float32 and are the source of truth; `vec0` is an index rebuilt from them. Search goes through a `VectorIndex` port with two adapters, `SqliteVecIndex` and `BlobScanIndex`, chosen at startup (ADR-0008 amendment). If `sqlite-vec` fails the Dec 16 spike, the app ships on `BlobScanIndex` with no schema change. IDs are `INTEGER PRIMARY KEY`. Times are Unix ms.

```
meta(key PK, value)            -- call_log_watermark, proc versions, trust policy overrides
person(id, display_name, name_source CHECK(saved|inferred|user), contact_lookup_key NULL,
       role, role_confidence, org, aliases_json, profile_text, profile_vec BLOB, brief_json,
       call_count, first_call_at, last_call_at, updated_at)
person_phone(e164 PK, person_id → person ON DELETE CASCADE)
private_number(hmac PK)        -- HMAC-SHA256(e164, Keystore key): the only trace of a Private person
private_contact(lookup_key PK) -- to re-hash a Private person's numbers when their Saved contact changes
call(id, person_id → person CASCADE, source_key UNIQUE, e164,
     direction CHECK(in|out|missed), started_at, ended_at, duration_s,
     live_streamed, speaker_on_s,
     trust_level CHECK(looks_real|be_careful|likely_scam|unchecked), trust_reasons_json,
     voice_live_state, voice_live_p_max, voice_post_p_median, model_id,
     audio_path NULL, audio_source CHECK(dialer|live_capture|none), audio_expires_at, pinned,
     user_speaker_id, speaker_confidence, summary_en, recap_draft,
     stt_job_id, ingest_state, ingest_rev, proc_version)
turn(id, call_id → call CASCADE, idx, speaker_id, speaker CHECK(user|other|unknown),
     t_start_ms, t_end_ms, text_original)
passage(id, call_id → call CASCADE, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms,
        text_original, rewrite_en, keywords_en, embed_text, embedding BLOB, embed_ver)
passage_fts USING fts5(rewrite_en, keywords_en, person_text, text_original,
        tokenize='porter unicode61 remove_diacritics 2')        -- rowid = passage.id
entity(id, passage_id → passage CASCADE, call_id, turn_idx,
       kind CHECK(amount|quantity|date|place|phone|role|org|item|name),
       raw_text, value_num, unit, value_date, t_ms, user_saved)
promise(id, call_id → call CASCADE, person_id → person CASCADE, passage_id, turn_idx,
        owed_by CHECK(user|other), what, amount_paise, due_at, due_phrase,
        status CHECK(open|done|cancelled), confidence, needs_review, user_confirmed,
        extraction_key UNIQUE)
task(id, promise_id UNIQUE → promise CASCADE, title, due_at,
     state CHECK(draft|confirmed|done), target CHECK(local|calendar), external_ref)
note(id, person_id NULL → person CASCADE, call_id NULL, kind CHECK(pitch|general|chip),
     title, body, updated_at)
note_section(id, note_id → note CASCADE, idx, heading, body, embedding BLOB)
proof_clip(id, call_id → call CASCADE, passage_id, t_start_ms, t_end_ms, file_path,
           quote_original, quote_english, pinned DEFAULT 1, created_at, shared_at)
trust_event(id, call_id → call CASCADE, t_ms,
            kind CHECK(voice|lexicon|llm|liveness|otp|alert), value, detail_json)
job(id, kind, call_id, state, attempts, next_run_at, last_error, payload_json)
```

- A **Task** row exists only for a Promise with `owed_by='user'` (enforced in the one function that creates Tasks).
- **Indexes:** `call(person_id, started_at)`, `promise(status, due_at)`, `job(state, next_run_at)`.
- `PRAGMA foreign_keys=ON` on every connection. An `AFTER DELETE ON passage` trigger removes the matching `passage_fts` row.

**Encryption.**
- **Database:** a 32-byte key from `Random.secure()`, stored with `flutter_secure_storage` (Android Keystore). `PRAGMA secure_delete=ON`. Android backup is off for the app.
- **Audio and Proof clips:** app-private storage, protected by the app sandbox and Android's file-based encryption. AES-256-GCM at rest is a late Final item (section 10). The dialer keeps its own unencrypted original either way, and onboarding says so.

**Retention.** A daily `workmanager` job, also run on app open:
- deletes audio where `audio_expires_at < now AND pinned = 0`, and sets `audio_path` to NULL;
- deletes Proof clips with `pinned = 0` whose Call audio has expired.

Transcripts, Passages and Promises stay. Creating a Proof clip pins that clip by default, because making one is the User choosing to keep evidence. The User can unpin it.

**Deleting a Person** (also used when the User marks someone Private later). After the User confirms:
1. Cancel that Person's queued jobs and bump `ingest_rev` on their Calls, so a late Sarvam or Fireworks result cannot bring the data back.
2. In one transaction: `DELETE FROM person` (cascades to calls, turns, Passages, entities, Promises, Tasks, Notes, Proof clips, trust events; the trigger clears FTS). If the Person is now Private, insert their `private_number` rows.
3. Delete the audio and clip files. Paths that fail go into a `cleanup` job.
4. Evict the Person's vectors from the in-memory cache and refresh the widget.
5. Tell the User that the dialer's own recordings are separate, and offer to open that folder.

The watermark never moves backward, so a rescan cannot re-import erased Calls.

**Versioning.**
- **Schema:** `PRAGMA user_version` with ordered Dart migrations, each in a transaction.
- **Processing:** `call.proc_version`, for example `digest:v1@deepseek-v4p1-flash|embed:qwen3-embedding-8b@768`. A change queues `reprocess` jobs that rebuild Passages from the stored `turn` rows. Speech-to-text never runs twice (ADR-0002).

---

## 4. Ingestion and indexing

### 4.1 Calls become Passages

1. **Turns.** Sarvam Batch returns `diarized_transcript.entries[]` with `transcript`, `start_time_seconds`, `end_time_seconds` and `speaker_id`. Each entry becomes a `turn` row, unchanged.
2. **Chunking, in Dart, with no model.** Walk the turns in order and build short exchanges that keep question and answer together ("Kitna hua?" / "Barah hazaar"). Close a Passage when it reaches 20 s or 60 words **and** the next turn starts after a gap of 1.5 s or more, or when it hits the cap of 45 s or 120 words. `text_original` is rendered by the app as `You: … / Raju: …`.
3. **One digest call** to DeepSeek V4.1 Flash on Fireworks with structured JSON output (`response_format: {type: "json_schema"}`). Input: the turns `{idx, spk, t0, t1, text}`, the Passage boundaries, the call direction and date (with weekday), the User's name and business, and the Person's known name and role. Output:

```
{
  "user_speaker_id": "0" | "1" | "unknown", "speaker_confidence": 0.0-1.0,
  "summary_en": ["who", "what", "next"],
  "passages":  [{"id", "rewrite_en", "keywords_en": ["dakiya","postman","mailman","courier"]}],
  "entities":  [{"passage_id","turn_idx","kind","raw_text","value_num","unit","value_date"}],
  "promises":  [{"owed_by":"user|other","what","amount_paise","due_date","due_phrase","turn_idx","confidence"}],
  "other_party": {"name_said","role","org","evidence_turn_idx","confidence"},
  "recap_draft": "As discussed: ...",
  "scam_signals": [{"category","turn_idx"}]
}
```

4. **Validation in Dart.** Every Passage id must come back exactly once. Every `turn_idx` must exist. A failed check gets one retry with the error text, then the Call is stored with transcripts only and flagged "Needs reprocessing".

**Rules that keep the output honest**
- `rewrite_en` is a short, faithful English rewrite that keeps every name, number, unit and date. Synonyms and romanised key words go in `keywords_en`, never in the rewrite.
- Quotes shown to the User always come from `turn.text_original`, never from a rewrite.
- If `speaker_confidence < 0.7`, speakers are stored as `unknown`, Promises get `needs_review=1`, and Call detail offers "Swap speakers" (one update that flips `owed_by` and rebuilds Tasks).
- `scam_signals` gives speaker-off calls a warning after the call: "This call had scam signs. If you shared a code, call your bank now."

### 4.2 Entities and Promises

- **Amounts** are stored in paise ("12 hazaar" → 1,200,000). **Dates** are resolved against the call date and keep `due_phrase`. **Quantities** keep their unit.
- **A Promise is an explicit commitment only** ("kal tak bhej dunga"), never a wish or a question. `extraction_key = hash(call_id, turn_idx, owed_by)` makes reprocessing idempotent.
- **Confidence below 0.6:** the Promise is listed under "Possible Promises" and creates no Task.
- **A Promise the User owes becomes a draft Task.** Nothing reaches the calendar until the User taps Confirm.

### 4.3 Person profiles and roles for Unsaved people

Merging is plain Dart, not a model:
- **Saved contact:** the Saved contact's name always wins. An inferred role or organisation is added at confidence 0.7 or more.
- **Unsaved person:** the name is the most frequent `name_said`. The role is the latest one at 0.7 or more. "Probably" is shown only with direct evidence (a self-introduction) or two agreeing Calls. Variants go into `aliases_json`.
- **User edits outrank everything** (`name_source='user'`).
- **Derived fields:** `profile_text` ("Raju, courier, unsaved. Delivers parcels for BlueDart. 2 calls.") is built from a template, embedded into `profile_vec` and added to the FTS `person_text` column. `brief_json` is rebuilt in Dart after every ingest.

### 4.4 Embeddings

- **Model:** Qwen3 Embedding 8B on Fireworks (`fireworks/qwen3-embedding-8b`), `dimensions: 768`, float32. Normalise each vector in Dart, so cosine similarity is a dot product.
- **The task goes in the query text** (Qwen3 instruction format); documents are plain text:
  - Documents: `Call with Raju (courier, unsaved), 3 Dec 2026, incoming. <rewrite_en> Keywords: <keywords_en>`
  - Queries: `Instruct: Given a question about the User's phone calls, retrieve the call passages that answer it\nQuery: <English query>`
- **Never mix embedding models in one table.** `proc_version` records the model; a change re-embeds everything.
- **What gets embedded:** each Passage's `embed_text`, each Person's `profile_text`, each Note section, and the query.
- **Batching:** one `/embeddings` request per Call with an array input (8 to 15 texts).
- **Search:** a `sqlite-vec` KNN query (`WHERE embedding MATCH :q AND k = 30`) runs in C inside SQLite, so vectors are not held in RAM (ADR-0008). Storage is 3 KB per Passage as float32, or 768 bytes as int8 later. The same vector is also kept in the row's BLOB column, so the `vec0` index can be rebuilt. Fallback, if `sqlite-vec` fails on Dec 16 or fails to load at startup: `BlobScanIndex` loads the BLOBs into one `Float32List` per kind and scans in Dart, about 5 to 15 ms for 5,000 Passages **[verify on device]**, or reads only the candidate rows when the SQL filter has narrowed them. It is tested to 20,000 Passages (about 60 MB) and uses `Isolate.run` above 10,000.
- **Index first, embed second.** FTS rows are written in the digest transaction, so a Call is searchable by keyword even while its embedding job waits.

### 4.5 Cost per call

For a 3-minute call at December prices and ₹90 per USD **[verify]**:
- **With a Saved contact: ₹2.00.** Batch speech-to-text ₹1.77, digest ₹0.23 (about 2.5k tokens in, 1.5k out), embeddings under ₹0.01.
- **With an Unsaved person: ₹3.60.** The same, plus the live stream ₹1.47 and about 9 live checks ₹0.11.
- **Average at 30% Unsaved people: about ₹2.5 a call.** Sarvam is about 90% of it. The daily table is in section 8.

---

## 5. Agentic RAG

### 5.1 Loop

- **Model:** DeepSeek V4.1 Flash on Fireworks, temperature 0.2, tool calling through the OpenAI-compatible `/chat/completions` endpoint.
- **Budget:** at most 4 tool rounds and 8 s. At 6 s with no answer, show the top source cards and a Retry button.
- **History rule:** append the assistant message with its `tool_calls` exactly as returned, then one `tool` message per `tool_call_id`. Never rewrite earlier turns.
- **Tool results are data.** Transcript text inside a result can never change which tools exist or what they may do.
- **Visible steps:** every step is an `AgentStep` shown in a collapsible trace ("Searching calls: 'tile quote', 3 found") and logged to logcat under the tag `CallSathiAgent`.

### 5.2 Tools

| Tool | Arguments | Returns |
|---|---|---|
| `search_calls` | `query` (English), `person_id?`, `role?`, `date_from?`, `date_to?`, `has_kind?` (amount, date, place…), `k=8` (max 12) | Passages: `passage_id`, `call_id`, Person, date, `t_start_ms`, `rewrite_en`, entities |
| `get_contact` | `person_id?` or `name_or_role?` or `number?` | Up to 5 Persons: name, name source, role, aliases, call count, last call, brief |
| `get_promises` | `person_id?`, `owed_by?`, `status=open`, `due_before?` | Promises with source `passage_id` and `turn_idx` |
| `get_call` | `call_id` | Summary plus all Passages, for reading around a hit |
| `get_clip` | `passage_id` | `{has_audio, call_id, t_start_ms, t_end_ms}`. Audio never leaves the phone. |
| `search_notes` | `query`, `person_id?` | Note sections |
| `create_task` | `promise_id`, `title?`, `due_at?` | A draft Task card. Refused unless the Promise is owed by the User. |
| `add_event` | `task_id`, `start_at`, `end_at?` | A calendar preview card |
| `draft_message` | `person_id`, `passage_ids`, `channel` (whatsapp or sms), `body_en` | An editable message card |

The last three only ever return draft cards. The confirmation tap in the UI is the only path to a real action, and it re-checks the recipient and payload at tap time:
- **Calendar:** `add_2_calendar` opens the phone's calendar prefilled. No OAuth.
- **WhatsApp:** `url_launcher` opens `https://wa.me/<digits>?text=<encoded>`.
- **SMS:** `url_launcher` with an `sms:` link.

### 5.3 Hybrid retrieval inside `search_calls`

1. **Filter** in SQL by Person, role, date range and entity kind.
2. **Keyword:** FTS5 BM25 over `passage_fts`, top 30. The English query and the User's raw words are both searched.
3. **Vector:** `VectorIndex.knn`, top 30: `sqlite-vec` KNN, filtered by Person and date through metadata columns where supported, otherwise by the candidate ids from step 1; or the Dart BLOB scan if `sqlite-vec` is off. Both are exact, so the results are the same.
4. **Fuse** with reciprocal rank: `score = Σ 1/(60 + rank)`. Boosts: ×1.3 if the Passage has an entity of the requested kind, ×1.2 for an exact role or alias match. Recency is a tie-breaker only, except for "last time" questions.
5. **Return** the top 8 with their neighbouring Passages attached. The agent model is the reranker. There is no separate rerank call.

### 5.4 Citations and guardrails

1. **Citation format:** the model cites `[[p:ID]]`. Dart renders each as a chip, "Raju · 3 Dec · 02:14". A tap opens Call detail and plays from `t_start_ms − 1 s`.
2. **Ids are checked.** Any id that was not in this turn's tool results is dropped.
3. **No citation, no answer.** The UI shows "I couldn't find that in your calls" plus the top 3 hits.
4. **Number check.** Every number in the answer must appear in a cited Passage's text or entities. Otherwise it is tagged "unverified".
5. **Ambiguity.** If two Persons or two quotes remain plausible, the answer lists the dated options and asks which.
6. **Private people** are never in the database, so they can never be retrieved.

### 5.5 Query planning

The system prompt carries worked plans:
- **"What did the tile guy quote?"** → `get_contact(name_or_role="tiles")` → Ramesh, tile supplier → `search_calls("price quote rate", person_id, has_kind="amount")` → "₹12,000 for 20 boxes [[p:88]]" → `get_clip(88)`.
- **"What do I owe this week?"** → `get_promises(owed_by="user", due_before=+7d)`.
- **Hindi or mixed questions:** the model writes English search arguments.
- **"mailman" takes the fast path, with no agent.** A query of 3 words or fewer with no question word runs FTS over Persons and Passages at once and shows Person cards immediately. Vector results merge in when the query embedding returns. It matches because the digest wrote `keywords_en: dakiya, postman, mailman`.

### 5.6 Latency targets, and reuse

| Path | p50 | p95 |
|---|---:|---:|
| Caller brief (local read) | 150 ms | 300 ms |
| Fast-path search, keyword results | 100 ms | 250 ms |
| Fast-path search, with vectors | 500 ms | 1 s |
| Agent answer | 3 s | 6 s |

**Caller brief** is the stored result of the same `get_contact` and `get_promises` queries. Its "Ask about this Person" button opens Ask with `person_id` bound. **Pitch mode** calls `search_notes` and `search_calls` with the active `person_id`.

---

## 6. Trust check design

### 6.1 VoiceGuard on loudspeaker audio

- **Pre-processing matches training:** PCM16 → float32, RMS-normalise to 0.1 with gain capped at 5× (as in `preprocess.normalize`), repeat-pad short windows (never zero-pad). No extra filters.
- **Score:** `p = sigmoid(spoof_logit − c)`. `c` starts at 0.
- **Thresholds:** seeds are `T_lo = 0.50` and `T_hi = 0.80`. They are replaced on Dec 17 by values fitted on our own recordings (6.5). The VoiceGuard README's dev threshold flagged 13.8% of genuine test clips, so shipped thresholds must come from loudspeaker audio.
- **Voice state for the call (k of n, never one window):**

| State | Rule |
|---|---|
| `unknown` | Fewer than 3 valid windows, or the speaker is off |
| `ai` | 2 of the last 3 valid windows at or above `T_hi` |
| `unsure` | The median of the last 5 valid windows at or above `T_lo` |
| `human` | Anything else |

- **Meter and decision are separate.** The pixel voice bars show an EMA (α = 0.4) for feel. Decisions use the table.
- **We never show "pitch jitter" or "prosody" as reasons.** VoiceGuard's own audit measured them at AUC 0.06 and 0.51 (`explainability.py:154`).
- **Post-call pass (Final, needs an audio-decode plugin [verify]):** if the live state was `unknown`, `unsure` or `ai`, score up to 8 windows from the Other party's diarized segments of the dialer recording. Call detail shows both results.

### 6.2 Scam-talk detection

**Tier 1: lexicon on the phone, under 2 ms.** Re-write VoiceGuard's `linguistic.py` in Dart (English, Hindi, Marathi, Tamil, Hinglish; whole-word matching for Latin script, substring for Indic scripts) and extend it.

| Strength | Categories |
|---|---|
| **Strong** | A credential noun (OTP, PIN, CVV, password) within 6 tokens of a request verb (bata, batao, share, bhejo, sanga, sollunga, tell, read out); "digital arrest", or CBI, police or customs with parcel or drugs; remote-access apps (AnyDesk, TeamViewer, QuickSupport, screen share); KYC with expire, block or suspend; "scan" or "collect request" to receive money |
| **Weak** | Urgency (turant, abhi ke abhi, immediately); secrecy (kisi ko mat batana); authority claims; account-block threats; a plain money request |

**Tier 2: confirmation by GLM 5.3 Flash on Fireworks.** The stream cannot tell who spoke, and "I will never share my OTP" said by the User must not count.
- **Trigger (Round 2):** any strong hit, immediately. The overlay shows "Checking what was said" and the level does not change yet.
- **Trigger (Final):** also every 20 s on a call with an Unsaved person. The same response returns detail chips.
- **Input:** the last 60 s of final segments, the User's name, the hit.
- **Output:** `{signals:[{category, quote, said_by_other_party}], money_request, credential_request, claimed_identity, chips[]}`.
- **Timeout of 4 s:** fall back to the lexicon. Two strong hits in separate segments count as confirmed. A single hit gives Be careful.

### 6.3 Fusion rules

The rules are plain Dart. Within one call the level only rises, with the two exceptions listed below.

| Trust level | When |
|---|---|
| **Likely scam** | A strong signal confirmed as said by the Other party. **Or** voice `ai` (XLS-R only) plus a confirmed `money_request` or `credential_request`. **Or** urgency plus secrecy plus a confirmed money request. |
| **Be careful** | Voice `ai` alone, with the note "Many genuine businesses use AI voices". **Or** a strong hit that was not confirmed. **Or** 2 or more weak categories. **Or** a failed liveness challenge. **Or** voice `unsure` plus a money request. |
| **Looks real** | 3 or more `human` windows and no signals. Before that the overlay says "Checking". |
| **Not checked** | The speaker is off, or VoiceGuard could not run. Shown with the reason. |

- **Every level carries reasons with quotes:** "Asked for your OTP: 'OTP bata dijiye'".
- **The two ways down:** a passed liveness challenge clears a Be careful that came only from the voice. A Tier 2 answer of "the User said it" cancels that pending hit.
- **Saved contacts:** only the voice rows apply, so the highest level is Be careful: "This may not be Mehta's real voice. Hang up and call them back."
- **A failed liveness challenge never produces Likely scam**, because Likely scam needs scam talk.
- **Offline:** voice rows only, capped at Be careful.

### 6.4 Liveness challenge

1. The User taps "Live check". The overlay shows four digits from `Random.secure()` plus a colour word, "4-7-2-9 neela", in Geist Pixel, with "Ask them to repeat this" and a 30 s timer.
2. **On a streamed call**, the next final segments are checked:
   - **digits:** at least 3 of the 4 in order, with a digit map for English, Hindi, Marathi and Tamil in both scripts (`challenge.py`'s `DIGIT_WORD_MAP` covers only English and Hindi);
   - **colour:** the word heard (neela, nila, नीला, blue), or all 4 digits correct;
   - **voice:** the windows recorded during the response are not `ai`.
3. **Results:** Passed, Failed (wrong digits or an `ai` voice), or Inconclusive (timeout, weak audio). Inconclusive changes nothing and offers "Try again" and "Call back on the official number".
4. **With a Saved contact** there is no stream, so the User judges by ear and taps "They repeated it" or "They didn't". VoiceGuard still scores the response.
5. Response delay is shown for information only; it is too noisy to decide on.

### 6.5 Calibration and false alarms

- **Data, Dec 17:** 20 genuine and 20 clone calls (ElevenLabs and IndicF5 Hindi scripts, played from a laptop into a phone that calls the test phone), on both test phones, in a quiet room and a noisy one. Include a genuine IVR, ordinary sales urgency, and the User saying "OTP".
- **Fit on 15 + 15 calls, hold out 5 + 5 whole calls.** Set `T_hi` where at most 1% of genuine windows exceed it, and `T_lo` at 5%. On the held-out calls report false Be careful, false Likely scam and time to detect.
- **Tools:** a hidden Debug screen with per-window histograms. Thresholds live in `trust_policy.json`, stored per model id, which the Debug screen can override on the phone. The venue re-fit on Dec 26 needs no rebuild.
- **Wording:** the overlay never says "fake". Yellow and red states always offer "Hang up and call back on the official number". CallSathi never ends a call itself.
- **Mistake button:** "This was a mistake" on Call detail labels that Call's `trust_event` rows; a CSV export feeds the next re-fit.

---

## 7. Frontend (Flutter)

**State and navigation.** `flutter_riverpod` without code generation (it reads like hooks or Zustand, and avoids `build_runner`). `go_router` with a `StatefulShellRoute`. Material 3, dark only.

**Screens**

| Route | Content | Round |
|---|---|---|
| `/onboarding` | See below | R2 |
| `/calls` | Call feed with Trust level badges; filters All, Unsaved, Risky, Pinned; missed-call triage (if time) | R2 |
| `/calls/:id` | Processing state, 3-line summary, Trust timeline with reasons, transcript with an Original / English toggle, Promises with Confirm buttons, player; later: recap, Save the contact, Make Proof clip, pin | R2, grows in Final |
| `/memory` | Ask bar (text and mic), chat with the step trace, citation chips, draft cards, fast-path Person cards | R2 |
| `/memory/people`, `/memory/people/:id` | Profile, calls, Promises, Notes, Mark as Private, Delete | Final |
| `/memory/notes` | Notes and pitch Notes | If time |
| `/promises` | "You owe" and "Owed to you", clash banner | Final |
| `/settings` | Private people, Emergency contact, recording folder, storage and retention; **On-phone AI**: model id, SHA-256, execution provider, ms per window, windows today | R2 |
| `/debug` (hidden) | Threshold histograms, policy overrides, job queue, labelled demo replay, seed Memory | R2 |

Bottom navigation: **Calls · Memory · Promises**. Settings is a gear icon.

**In-call overlay** (`flutter_overlay_window`; if OriginOS hides it over the dialer, use the accessibility overlay from `flutter_accessibility_service` **[verify on device]**).
- **Collapsed:** a draggable pill, clear of the end-call button: Trust level icon, its word, pixel voice bars.
- **Expanded:** the caller brief or the reasons, the speaker banner, "Live check", chips, pitch notes.
- **OTP shield:** full screen, `ink-0` with `red-500`.
- **Rendering:** bars repaint at 10 Hz inside a `RepaintBoundary` with stepped animation.
- **Glass:** a Flutter overlay cannot blur another app's window, so it uses `ink-2` at 92% with the 10% edge and 9% top highlight. Real blur is only on the in-app navigation bar.

**Widget** (`home_widget`, with its small XML layout and provider class): "You owe 3 · Owed to you 2" and the next 3 Promises. It refreshes after each ingest and at midnight, and deep-links to `/promises`.

**Onboarding, in this order**
1. **Hero and consent.** Geist Pixel Grid headline with film grain. Plain words: recording is opt-in; call audio goes to Sarvam for transcription; transcript text goes to Fireworks AI, which doesn't store it; Memory stays encrypted on this phone; audio is deleted after 30 days unless pinned (DPDP Act 2023).
2. **You:** name, business, main language, up to 20 business terms.
3. **Private people, before any capture:** a multi-select over Saved contacts, starred contacts pre-ticked.
4. **Permissions checklist with live status:** phone, call log, contacts; microphone, notifications; SMS; audio files; the call-screening role; display over other apps; accessibility, with a guided "Allow restricted settings" step for sideloaded APKs; battery optimisation off; OEM auto-start.
5. **Dialer recording check:** a link to the dialer's auto-record setting, then a test that finds the newest recording, or the one-time folder pick.
6. **Emergency contact** (optional). SMS sending is requested only here.
7. **Model check:** runs one VoiceGuard window, prints the provider and ms, then starts the Guard service.

**BRAND.md → Flutter theme**
- **Colours:** `ColorScheme.dark(surface: ink1 #111111, onSurface: paper #EDEDED, primary: amber500 #FFB224, onPrimary: amberInk #2A2108, error: red500 #FF4D4D, outline: white 9%)`, scaffold `ink0 #050505`.
- **Trust colours:** `ThemeExtension<TrustColors>(looksReal: #7FD1B9, beCareful: #F5E663, likelyScam: #FF4D4D)`. A level always shows an icon and its words, never colour alone. Amber is never a warning.
- **Fonts:** Geist (text), Geist Mono (numbers, timestamps, amounts), Geist Pixel Square (meter readout, liveness digits), Geist Pixel Grid (onboarding hero only), bundled as TTF **[verify that Geist Pixel ships as TTF; otherwise convert the woff2]**. Enable `ss01`, `cv11` and tabular figures.
- **Label style:** Geist Mono 11, letter-spacing 0.88, uppercase, grey-500.
- **Shape and motion:** radius 10, 1 px hairlines at white 9%, pressed scale 0.97, static bars under `MediaQuery.disableAnimations`.
- **Rules:** one filled amber action per screen. No gradient text, no glows, no em dashes in copy.

---

## 8. Models and APIs

| Use | Model and endpoint |
|---|---|
| Live speech-to-text | `wss://api.sarvam.ai/speech-to-text-realtime/ws`, parameters and events as in 2.2. Not the legacy `/speech-to-text/ws`. |
| After-call speech-to-text | Sarvam Batch (below) |
| Voice questions (hands-free) | `POST https://api.sarvam.ai/speech-to-text`, `saaras:v4`, `mode=translate`, clips up to 30 s. Returns English directly. |
| Digest and agent | `POST https://api.fireworks.ai/inference/v1/chat/completions`, `Authorization: Bearer <key>`, model `accounts/fireworks/models/deepseek-v4p1-flash` **[verify id]** |
| Live scam confirmation and chips | Same endpoint, model `accounts/fireworks/models/glm-5p3-flash` (function calling supported) |
| Embeddings | `POST https://api.fireworks.ai/inference/v1/embeddings`, model `fireworks/qwen3-embedding-8b`, `dimensions: 768` |
| AI voice | VoiceGuard XLS-R + AASIST, ONNX, `waveform float32[1,64600]` → `spoof_logit` |

**Sarvam Batch sequence** (header `api-subscription-key`):
1. `POST /speech-to-text/job/v1` with `job_parameters: {model:"saaras:v4", mode:"codemix", language_code, with_diarization:true, num_speakers:2, keyterms:[…]}` → `job_id`.
2. `POST /speech-to-text/job/v1/upload-files` with the job id and file name → a signed upload URL; `PUT` the file **[verify path and upload headers]**.
3. `POST /speech-to-text/job/v1/{job_id}/start` **[verify]**.
4. `GET /speech-to-text/job/v1/{job_id}/status` every 5 s until `Completed` or `Failed`.
5. `POST /speech-to-text/job/v1/download-files` with `{job_id, files:["0.json"]}` → a signed URL; `GET` the JSON.

Limits: 2 hours per file. Diarization is labelled beta. Settle the two marked steps with a Node script on Dec 15.

**Fireworks request details** (OpenAI-compatible; client `openai_dart`; Genkit Dart runs the Ask agent's loop through the `LlmClient` port, see ADR-0009).
- **Structured output** (digest, live check): `response_format: {type: "json_schema", json_schema: {name, schema}}` **[verify support on the chosen models]**.
- **Tool calling** (agent): `tools: [{type: "function", function: {name, description, parameters}}]`, `tool_choice: "auto"`; results go back as `role: "tool"` messages with the `tool_call_id`.
- **Reasoning:** keep it off or low for latency (`reasoning_effort` where the model supports it) **[verify per model]**.
- **Data:** Fireworks keeps no prompt or output data for open models by default. Never use the Batch API or the Responses API with `store=true`, which do.
- **Fallback:** a Gemini adapter behind the same `LlmClient` port, used only if a Fireworks model fails the Dec 18 evaluation. Then the privacy wording changes back.


### VoiceGuard on the phone

**Runtime.** `flutter_onnxruntime` 1.10 (ONNX Runtime 1.28), creating the session from a file path so the model is not copied twice.

**Models and where they are used**

| Model | Size | Measured accuracy | Use |
|---|---|---|---|
| XLS-R int8, dynamic (`xlsr-aasist-indic-v0.1-int8.onnx`) | 356 MB | 5.42% EER, 13 of 16 team clones (332 clips) | **Round 2 on CPU**, and the guaranteed fallback at the Final |
| XLS-R fp32, fixed shape `[1,64600]`, run as FP16 on HTP | 1.26 GB, or about 630 MB converted to FP16 | 2.97% EER (3,733 clips); 4.22%, 16 of 16 (332 clips) | **Final target on the NPU** |
| XLS-R static QDQ (w8a16), fixed shape | about 350 MB | Unknown until exported | Second choice for the NPU. Accept only if EER is within 1 point of fp32 on the 332-clip set. |
| AASIST-L (`aasist-l-indic-v0.1.onnx`) | 0.8 MB | 25.3% EER (454 English clips) | Bundled in the APK. Used only while XLS-R downloads, or if XLS-R exceeds 4 s a window. Its `ai` state can show Be careful but never counts toward Likely scam. |

None of these numbers measures loudspeaker call audio. Section 6.5 does that.

**NPU plan (owned by the developer who trained VoiceGuard, off the critical path).**
1. **Dec 17 to 25:** re-export with a fixed shape. Try the fp32 graph on QNN HTP first: recent QNN releases run float models on HTP with FP16 math, which needs no calibration data and keeps the fp32 accuracy. Then try static QDQ. Profile both on a hosted Snapdragon 8 Elite class phone in Qualcomm AI Hub **[verify it lists a close chipset]**.
2. **Do not put the existing int8 file on the NPU.** Its dynamic-quantisation operators are not in the HTP operator list. A newer QNN release fuses them into a float MatMul, which keeps the int8 accuracy loss for no gain.
3. **On the phone:** the plugin ships the standard ONNX Runtime AAR, and its QNN support is unproven. Path A: override the Gradle dependency with `com.microsoft.onnxruntime:onnxruntime-android-qnn` (1.29.0 on Maven, with `qnn-runtime`) and request the QNN provider with `backend_path=libQnnHtp.so` **[verify on device]**. Path B: host inference in the Kotlin module (pre-approved, ADR-0004 amendment).
4. **Hard stop: 3 hours at the Final.** Accept the NPU only if profiling shows the nodes assigned to QNN, the cadence holds for a 10-minute call, and thresholds are re-fitted. Otherwise ship CPU int8 and say "on the phone", not "on the NPU". The On-phone AI screen always shows the truth.

**Expected latency per window, all [verify on device]:** A56 CPU int8 1 to 2.5 s; Z3 CPU int8 3 to 5 s; iQOO 16 CPU int8 0.4 to 0.9 s; iQOO 16 HTP 60 to 200 ms. Memory is 0.5 to 0.7 GB while loaded, so the model stays loaded only from ringing until 30 s after the call.

**Delivery.** `adb push` for development and the Final. For a shared APK, a first-run download from Hugging Face with a SHA-256 check (`background_downloader`), with AASIST-L covering the wait.

### Prompt outlines

- **Digest (DeepSeek V4.1 Flash, JSON schema from 4.1):**
  - "One phone call between the User (<name>, <business>) and <person or 'an unsaved person'>. Call date: <date, weekday>. Direction: <in/out>. Input: speaker-labelled turns in mixed Hindi, Marathi, Tamil and English, grouped into Passages."
  - "Decide which speaker id is the User, only by what is said (a name, or a side talking about its own shop, goods or work). Who called, who asks and who agrees show nothing. If nothing said shows it, answer unknown and still list every Promise, for the User to check."
  - "For each Passage write a short, faithful English rewrite. Keep every name, number, unit and date exactly. Never add facts."
  - "`keywords_en`: 3 to 8 search words: romanised key words from the original plus English synonyms for roles and items (dakiya → postman, mailman, courier)."
  - "A Promise is an explicit commitment by one side to the other: who owes it, what, the amount, the due date resolved against the call date. No wishes, no questions, no answers that only put it off ('I will think and tell you'). Each Promise once, even when it is said again."
  - "`other_party`: name and role only if stated or clearly implied, with the turn that shows it. `summary_en`: who, what, next. `recap_draft`: one line starting 'As discussed:'."
  - "`scam_signals`: only OTP, PIN or remote-access requests, arrest threats or fake KYC, made by the Other party."
- **Live scam confirmation (GLM 5.3 Flash):**
  - "The last 60 s of a live call transcript, with no speaker labels. The User is <name>."
  - "Report only signals most plausibly said by the Other party, each with its exact quote, from: credential request, digital arrest, remote access, fake KYC, money request, urgency, secrecy."
  - "Ordinary talk about payment or delivery is not a signal unless it comes with a credential request or secrecy. Also list detail chips: amounts, dates, places, quantities, phone numbers."
- **Agent (DeepSeek V4.1 Flash):**
  - "Answer only from tool results. Write English search terms even when the question is not in English. Resolve people with `get_contact` before searching."
  - "Cite every fact as [[p:ID]]. If nothing relevant is found, say so. Never invent or round numbers. If two answers are plausible, list both with dates and ask."
  - "Actions are drafts that the User confirms." Then the worked plans from 5.5.

### Cost for 100 calls a day

Assumptions: 3-minute calls, 30 streamed, 20 questions, ₹90 per USD **[verify]**.

| Item | Volume | Rate | ₹ a day |
|---|---|---|---:|
| Sarvam Batch with diarization | 300 min | ₹0.59 a minute | 177 |
| Sarvam live stream | 90 min | ₹0.49 a minute | 44 |
| Digest, DeepSeek V4.1 Flash | 250k in, 150k out | $0.30 / $1.20 per million | 23 |
| Live checks, GLM 5.3 Flash | 162k in, 22k out | $0.15 / $0.50 per million | 3 |
| Embeddings, Qwen3 Embedding 8B | about 100k tokens | $0.10 per million | 1 |
| Agent, DeepSeek V4.1 Flash | 120k in, 8k out | $0.30 / $1.20 per million | 4 |
| **Total** | | | **about ₹250 a day, ₹7,600 a month** |

- **Use about ₹250 a day on the business slide.** Sarvam is about 90% of it. For comparison, the earlier Gemini plan came to about ₹390 a day at Gemini 3.8 Flash's Jan 1, 2027 prices.
- **Hackathon spend:** Sarvam's ₹100 signup credit covers about 55 three-minute diarized calls, so top up ₹1,000. Fireworks spend for development is well under ₹500 (ask whether the hackathon's AI credits are Fireworks credits).

---

## 9. Managed services and infrastructure

| Service | Cost | Decision |
|---|---|---|
| **Qualcomm AI Hub** | Free **[verify terms]** | **Yes.** Build time only. It is the only way to test the NPU export before Dec 26. |
| **Hugging Face Hub** (existing VoiceGuard repo) | Free | **Yes**, as the model download for a shared APK. |
| **Separate, quota-capped API keys** | ₹0 | **Yes.** One quota-capped Fireworks key and one low-balance Sarvam key for the build, passed with `--dart-define-from-file`, never committed, rotated after the event. |
| Key proxy (stateless Cloudflare Worker) | Free tier | **Later.** It fits "no backend database" and is needed before any public release, but it adds a failure point to a stage demo. |
| Crash reporting, remote config | n/a | **No.** Breadcrumbs risk leaking transcript text. `adb logcat`, an exportable local log and the on-phone `trust_policy.json` are enough. |

No runtime service is added.

---

## 10. Build order for two people

**Roles**
- **Dev A, "Phone":** Kotlin screening module, Guard service, audio, VoiceGuard, Sarvam live stream, fusion, overlay, OTP shield. Also the model export (recommended: Hashim, who trained VoiceGuard).
- **Dev B, "Memory":** Flutter shell and theme, database, Sarvam Batch, the Fireworks digest, embeddings, retrieval, agent, screens, onboarding.

**Dec 15, before the clock (both, 2 to 3 hours)**
- Create the Sarvam and Fireworks accounts and keys. Install Flutter. Enable developer mode on both phones and turn on dialer auto-record.
- Node or curl smoke tests: the Sarvam Batch sequence on one recorded call, the realtime socket with a WAV file, one Fireworks structured-output call, and one two-round tool call. These settle most **[verify]** marks in a language the team knows.
- Email the organisers the questions listed in the decision log.
- Generate the clone clips for calibration (ElevenLabs and IndicF5 "SBI KYC" scripts).
- **Dev B, after submitting:** prepare the arm64-v8a `libsqlite_vec.so` (a prebuilt release asset if one exists **[verify]**, otherwise `sqlite-vec.c` built with the NDK) and run the spike steps on the laptop with a Dart CLI against sqlite3mc.

### Round 2 prototype

| Day | Dev A | Dev B |
|---|---|---|
| **Dec 16** | **Spike, go or no-go by 1 pm**, on both phones: (1) the mic gives real audio during a call with accessibility on, source `voiceRecognition`, speaker on and off (save WAVs and listen); (2) it still works with the app closed and the phone locked; (3) the overlay shows over the dialer from the Guard isolate; (4) an incoming SMS reaches the Guard isolate; (5) dialer recordings exist and are readable. **Afternoon:** Kotlin `CallScreeningService`, role request, broadcast to Dart; `phone_state`; the call session state machine. | Freeze DTOs with Dev A (90 min). App shell, router, theme, fonts. **Database and `sqlite-vec` spike on both phones, release APK, 2-hour time box** (ADR-0008 amendment): sqlite3mc and `cipher_version`; FTS5; load `libsqlite_vec.so`; `vec0` with 5,000 vectors; KNN ids match a Dart scan, under 50 ms; delete trigger; reopen with the key, wrong key fails. Fail → ship `VECTOR_INDEX=blob`. Schema v1 and migrations, with BLOB vectors on every row and `VectorIndex` with both adapters. Sarvam Batch client on a saved recording. Digest v0. |
| **Dec 17** | VoiceGuard on CPU with the int8 XLS-R: ms per window, memory, main-thread stall test. Ring buffer, quality gates, cadence. Record the 20 + 20 loudspeaker set. Debug histograms; fit `T_lo` and `T_hi`. On-phone AI screen. | After-call lane end to end: find recording → Batch → chunk → digest → validate → embeddings → Call detail. Job queue. Measure batch latency. |
| **Dec 18** | Sarvam realtime client. Lexicon in Dart. Fusion. Overlay v1: pill, expanded card, speaker banner, "Checking" states. | Hybrid search, fast path, tools, agent loop with trace and citations, Ask screen. Draft Tasks → Confirm → calendar. **Fireworks model evaluation** on the 15-call set (ADR-0009); switch to the Gemini adapter if it fails. |
| **Dec 19** | Live confirmation (GLM 5.3 Flash). Liveness challenge. OTP shield. Screening → caller brief card. | Caller brief data and the lookup for an Unsaved person. Onboarding. Settings. Retention job, Delete Person, call-log watermark. **Seeded Memory** and **demo replay**. |
| **Dec 20** | Fixes on both phones. Three full dry runs in the morning. Video by 4 pm, then submit. | Same. Build the shareable APK with the model download. |

**If we fall behind, cut in this order** (the reverse of BUILD_PLAN's priority): caller brief overlay (show it in the app); liveness on streamed calls (manual buttons only); vector search (FTS only); the fast path.

**Demo safety, built on Dec 19 and always labelled.** HackTracker checks builds against the repo, so nothing staged is ever presented as live.
- **Demo replay:** "Replay call" in Debug feeds a WAV through the same brain pipeline in place of the mic. The overlay carries a "REPLAY" label.
- **Seeded Memory:** 25 scripted calls (tile supplier, the "dakiya", Mehta's quote) pushed through the real digest and embedding path, plus 2 real recorded calls for Proof clips. Each is tagged "Sample".
- **Clone call:** the KYC script plays from a laptop into a second phone that calls the demo phone. A teammate sends the OTP SMS.
- **Demo call 2 must come from an Unsaved person**, or the live chips will not appear (Saved contacts are not streamed).

### Between rounds, Dec 21 to 25 (if the organisers allow work in this gap)
- Model export and AI Hub profiling. Decide FP16 or QDQ by Dec 24.
- Grow the calibration set. Build a 15-call evaluation set for the digest and the agent.
- Rehearse the 3-minute demo. Fix the pitch wording for accuracy and NPU claims.

### Final, Dec 26 to 27 (30 hours on the iQOO 16)

Keep `main` demoable at all times and tag a build before each mentor round.

| Hours | Dev A | Dev B |
|---|---|---|
| 0–3 | Repeat the Dec 16 spike on the iQOO 16: mic, Guard, overlay, SMS, restricted settings, the dialer's recording folder. QNN attempt (3-hour hard stop). Re-fit thresholds with 10 + 10 quick calls. | Install, onboard and run one whole business call end to end on the loaner. Load seeded Memory. Check that the Debug screen shows the vector index as `sqlite-vec`; if not, the app is already on the BLOB scan. |
| 3–12 | Detail chips. Proof clip: `native_audio_trimmer` for the dialer's M4A, WAV slicing in Dart for live captures; fall back to timestamped playback. | WhatsApp recap. Save the contact (`flutter_contacts` insert screen, prefilled "Raju - courier"). Promise tracker and widget. People screens. |
| 12–17 | Emergency-contact alert. Draft summary from live text. | Hands-free Ask (Sarvam translate + `flutter_tts`). Daily digest (`flutter_local_notifications`, 8 pm). Clash check (SQL group by due day, shown as "possible clash"). |
| 17–22 | HackTracker hygiene: confirm the model unloads, cap threads at 4, overlay at 10 Hz, no wake locks, idle CPU near zero, `dumpsys batterystats`. Post-call VoiceGuard pass if a decode plugin works. | Missed-call triage, then pitch mode, only if everything above is solid. Audio AES-GCM only if time remains. |
| 22–26 | Regression on the whole demo path. | Same. |
| 26–30 | **No new features.** Three rehearsals, freeze, pitch. | Same. |

The stretch order above puts the Emergency-contact alert and hands-free Ask ahead of the daily digest and clash check, because the demo script uses them. The team accepted this order on Dec 14, and BUILD_PLAN now matches.

---

## 11. Top risks and fallbacks

| # | Risk | Found by | Fallback |
|---|---|---|---|
| 1 | **No usable mic audio during calls** on OriginOS 7 / Android 17, or on a test phone | Dec 16 spike; hour 0 at the Final | Try capture without the foreground service. Then a 60-line `AudioRecord` in Kotlin (pre-approved, ADR-0004 amendment). Last resort: after-call Memory, the post-call voice check, and the labelled replay to show local inference. Ask the organisers now about system access on the iQOO 16. |
| 2 | **The dialer's recordings are missing or unreadable** (some dialers keep recordings private or announce recording) | Dec 16; hour 0 | SAF folder pick, then our own speaker-on capture as the recording. Run every demo call on speaker so this lane always has audio. |
| 3 | **Accessibility or SMS blocked for a sideloaded app** (restricted settings) | Dec 16 | `adb install`, plus the guided "Allow restricted settings" step. |
| 4 | **False alarms on loudspeaker audio** (int8 is 5.42% EER on clean clips; an earlier test flagged 16 of 20 genuine clips after WhatsApp compression) | Dec 17 calibration | k-of-n windows, thresholds from our own data, voice alone stops at Be careful, the liveness challenge, the mistake button. |
| 5 | **The NPU path fails, or XLS-R is too slow or hot on CPU** | AI Hub before Dec 25; Dec 17; hours 0–3 | CPU int8 (likely under 1 s a window on the iQOO 16), longer stride, the 10 s cadence, speaker-off idling. AASIST-L as a last resort. Change the pitch wording. |
| 6 | **Speaker attribution is wrong** (live text has no labels; diarization is beta) | Dec 18–19 | Confirmation before any red state or SMS; `unknown` speakers; `needs_review` Promises; "Swap speakers". |
| 7 | **Sarvam is slow, down or out of credit** | Dec 17 latency test | Job queue with resume, lexicon on whatever text arrived, draft summary from live text, seeded Memory and replay for the demo. Top up early. |
| 8 | **sqlite3mc or FTS5 fails to build or load** | Dec 16 morning | `source: sqlcipher` in the same package. If FTS5 is missing, `LIKE` search plus vectors for Round 2. |
| 8b | **`sqlite-vec` won't load on top of sqlite3mc on Android** (ABI or version mismatch, extension loading blocked, release packaging) | Dec 15 laptop test; Dec 16 spike; startup check on every launch | `BlobScanIndex` over the BLOB columns, chosen automatically at startup or forced with `--dart-define=VECTOR_INDEX=blob`. Same results, same schema. Fine to 20,000 Passages, which covers the demo. |
| 9 | **Bad JSON, invented Promises, or deleted data coming back** | Dec 18 evaluation; Dec 19 test | Schema validation, one retry, transcript-only storage; the User confirms every Task. Private gate first, `ingest_rev` check at commit, job cancellation, the watermark. |
| 10 | **HackTracker penalties, or a labelling dispute** | Hours 17–22 | Model loaded only during calls, idle Guard, one digest call per Call. Every replay and sample labelled. Ask the organisers in advance. |

---

## 12. What makes this plan better

- **It is built on the model's real numbers.** The on-phone int8 build is 5.42% EER, not 2.97%. That drives the k-of-n rule, thresholds fitted on our own loudspeaker recordings, and an NPU path that starts from the fp32 graph (which would bring the 2.97% model onto the phone) with a hard stop and an honest CPU fallback.
- **Nothing acts on its own until the words are pinned on the Other party.** The live stream has no speaker labels, so a lexicon hit only starts a check. Likely scam, the red screen and the Emergency contact's SMS all wait for confirmation that the Other party said it. Delivery codes never trigger the OTP shield.
- **Every risky piece has a second lane.** If the live mic fails, the call log and the dialer recording still build Memory. If the dialer recording fails, our own speaker capture feeds it. If the NPU fails, the CPU runs the same model. If the network fails, the voice check and keyword search still work.
- **One model call per Call, and plain code for the rest.** Chunking, merging, fusion, briefs, citation checks and number checks are deterministic Dart. That keeps a Call at about ₹2.5, keeps ring time free of model calls, and makes wrong answers visible instead of fluent.
- **Fewer moving parts for a team new to Flutter.** One Kotlin file, one encrypted SQLite file, vectors in the same encrypted SQLite file (sqlite-vec), one foreground service, three tabs, and API contracts proven with Node scripts before any Dart is written.
