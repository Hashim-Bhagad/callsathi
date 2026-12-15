# CallSathi: plan and decision status

Audit of Dec 15, 2026. Read-only: code was read with grep and by opening files. Nothing was built, run or tested.

**Sources audited:** `docs/planning/FINAL_PLAN.md`, `docs/adr/0001` to `0009`, `docs/planning/DECISION_LOG.md`.

**Path abbreviations in the Evidence column**
- `core/` = `packages/callsathi_core/lib/src/`
- `ctest/` = `packages/callsathi_core/test/`
- `app/` = `app/lib/`
- `atest/` = `app/test/`
- `kt/` = `app/android/app/src/main/kotlin/com/callsathi/app/`
- `manifest` = `app/android/app/src/main/AndroidManifest.xml`

**Statuses:** Built (implemented and wired into the running app), Partial, Missing, Not code (demo, team or judging work), Deferred by decision, Changed by decision.

**Device caveat.** The demo ran on an emulator against a local mock cloud (`CLOUD_BASE_URL`, `app/data/cloud_clients.dart:17`) with scripted calls. "Built" means the code exists and is wired. It does not mean it was checked on a real phone. The items that most need a phone are mic capture during a real call, the overlay over the OEM dialer, dialer recording discovery, the home-screen widget, notification grouping and Live check. `libsqlite_vec.so` ships for `arm64-v8a` only, so an x86_64 emulator runs on `BlobScanIndex` (unsure: depends on the emulator image).

---

## Part 1: FINAL_PLAN

| ID | Feature or decision | Status | Evidence (file:line) | Note |
|---|---|---|---|---|
| FP-0-1 | The six facts the plan rests on | Not code | | Facts. The ones that drive code are audited in their own rows. |
| FP-1-1 | Kotlin CallScreeningService: allows the call at once, then sends {number, direction, ts} to the brain | Built | `kt/screening/CallSathiScreeningService.kt:14`, `kt/screening/ScreeningBridge.kt:59`, `app/platform/screening_channel.dart` | Never logs the number. |
| FP-1-2 | Accessibility service that makes mic capture legal during calls (planned as a plugin) | Changed by decision (User, 15 Dec) | `kt/a11y/CallMicService.kt:16`, `kt/a11y/AccessibilityBridge.kt`, `manifest:107` | flutter_accessibility_service removed; own no-op service. Test: `atest/platform/accessibility_channel_test.dart`. |
| FP-1-3 | Guard: microphone foreground service (flutter_foreground_task) that owns the call session | Built | `app/guard/guard_service.dart:114`, `app/guard/guard_task_handler.dart`, `app/guard/guard_brain_binding.dart:30` | |
| FP-1-4 | Three engines, one owner (the brain), overlay is a stateless renderer that never opens the database | Built | `core/brain/brain.dart:30`, `app/overlay/overlay_entry.dart` (no DB imports) | |
| FP-1-5 | Shared state is SQLite only: WAL, `busy_timeout=3000`, one connection per engine | Built | `core/memory/database.dart:150` | |
| FP-1-6 | Brain to overlay over an IsolateNameServer port, `shareData` fallback | Built | `app/platform/adapters/overlay_sink.dart:185`, `app/overlay/overlay_bus.dart:77` | Not checked on a real phone. |
| FP-1-7 | App and brain talk through `sendDataToTask` / `sendDataToMain` | Built | `app/guard/guard_service.dart`, `app/guard/guard_task_handler.dart` | |
| FP-1-8 | Frozen shared DTOs: CallEvent, TranscriptEvent, TrustState, CallEnded, AgentStep | Built | `core/dto/dtos.dart:31` | |
| FP-1-9 | No backend and no backend database | Built | `app/data/cloud_clients.dart` | Only Fireworks and Sarvam are called. |
| FP-2.1-1 | `phone_state` as the second trigger and the fallback without the screening role | Built | `app/guard/call_detector.dart:14` | |
| FP-2.1-2 | Private gate first: HMAC of the number, then stop with no overlay, mic, row or upload | Built | `core/brain/brain.dart:277`, `core/memory/private_gate.dart:18` | Tests: `ctest/memory/private_gate_test.dart`, `ctest/brain/guard_test.dart`. |
| FP-2.1-3 | Ring-time lookup reads the precomputed `brief_json`, no model call | Built | `core/memory/people.dart:272` | |
| FP-2.1-4 | Brief texts: Known Person, "Probably: Raju, courier (2 calls...)", "New number" | Built | `core/memory/people.dart:198` | |
| FP-2.1-5 | Caller brief card on the overlay; in the Calls tab when the overlay or screening role is missing | Built | `app/ui/overlay/overlay_widgets.dart:282`, `app/features/calls/calls_screen.dart:30` | |
| FP-2.1-6 | Pre-warm VoiceGuard while the phone rings | Built | `core/brain/brain.dart:339`, `core/brain/model_lifecycle.dart` | Load time not measured on a phone. |
| FP-2.2-1 | Guard started from the UI and on every app open, quiet notification, "Tap to turn on call protection" after reboot | Built | `app/guard/guard_service.dart:105`, `kt/boot/BootReceiver.kt:25`, `app/platform/adapters/notifier.dart:115` | |
| FP-2.2-2 | `record.startStream` 16 kHz mono PCM16, source `voiceRecognition`, no AGC/AEC | Built | `app/guard/mic_capture.dart:29` | Capture during a real call not yet proven on a phone. |
| FP-2.2-3 | 8 s RAM ring plus a temporary WAV for the whole call | Built | `core/trust/audio.dart:16`, `core/brain/capture_files.dart`, `core/brain/live.dart:116` | |
| FP-2.2-4 | Speaker state read only; "Turn on the speaker" banner for an Unsaved person; idle and "Not checked" when off | Built | `app/guard/speaker_watch.dart:8`, `core/dto/dtos.dart:218`, `core/trust/fusion.dart:14` | Polled once a second. |
| FP-2.2-5 | 64,600-sample contiguous windows, never stitched | Built | `core/trust/audio.dart:13`, `core/brain/live.dart:109` | A gap invalidates the window. |
| FP-2.2-6 | Quality gates: 1.5 s voiced at RMS 0.015, under 2% clipped, 400 Hz ringback check on outgoing calls | Built | `core/trust/audio.dart:176` | |
| FP-2.2-7 | Cadence: 2 s for 30 s, 10 s once human, back to 2 s on T_lo or liveness, 1.25 × slow inference | Built | `core/trust/voiceguard_runner.dart:30` | Test: `ctest/trust/voice_test.dart`. |
| FP-2.2-8 | Sarvam realtime URL and parameters, `Api-Subscription-Key` header | Built | `core/trust/sarvam_realtime.dart:90` | Test: `ctest/trust/sarvam_test.dart`. |
| FP-2.2-9 | `audio_input` every 100 ms, `end` at hang-up | Built | `core/trust/sarvam_realtime.dart:215` | |
| FP-2.2-10 | Finals feed a 90 s buffer, the lexicon, chips and confirmation; partials display only | Built | `core/brain/live.dart:170` | |
| FP-2.2-11 | Keyterms: business terms, top 30 Persons, OTP/UPI/KYC, max 50 × 64 chars | Built | `core/ingest/profile.dart:42` | Private people are never in the database. |
| FP-2.2-12 | Stream only for an Unsaved person, pitch mode, or the Saved-contact opt-in | Built | `core/brain/live.dart:145` | |
| FP-2.2-13 | Test `language_code=auto` against the fixed code | Not code | | Evaluation task. |
| FP-2.2-14 | Fusion on every signal; overlay updated at 5 Hz or less | Built | `core/brain/overlay_throttle.dart:13` | |
| FP-2.2-15 | OTP shield rule: keyword within 40 chars of a code, risky level or Unsaved + financial, never delivery codes, 120 s after the call | Built | `core/trust/otp_shield.dart:95`, `core/brain/live.dart:269` | Tests: `ctest/trust/otp_test.dart`, `ctest/trust/sms_signal_test.dart`. |
| FP-2.2-16 | Full-screen shield copy, `[0,400,200,400]` vibration, Dismiss, code never stored | Built | `app/ui/overlay/overlay_widgets.dart:896`, `kt/buzz/Buzzer.kt:21`, `app/guard/sms_listener.dart:22` | Golden: `atest/screenshots/goldens/otp_shield.png`. |
| FP-2.2-17 | Incoming SMS reaches the brain through `another_telephony` | Changed by decision (unsure which) | `kt/sms/SmsBridge.kt:28`, `app/guard/sms_listener.dart:22` | Own Kotlin receiver; the reason is only in a code comment (the plugin delivered to the wrong engine). No ADR or log entry found. `another_telephony` is still used to send. |
| FP-2.2-18 | Emergency-contact SMS after 5 s of Likely scam, once per call, no cancel, "Delivery unknown" never resent | Built | `core/trust/emergency.dart:37`, `:58`, `:69`, `app/platform/adapters/sms_gateway.dart` | Test: `ctest/trust/emergency_test.dart`. |
| FP-2.2-19 | Detail chips (amounts, number words, units, phones, relative dates); tap saves a chip Note | Built | `core/trust/chips.dart:9`, `app/guard/guard_brain.dart:327` | Test: `ctest/trust/chips_test.dart`. |
| FP-2.2-20 | Pitch mode: match pitch Note sections (FTS first, vectors every 3 s at most), Quick answer in 5 s | Built | `core/retrieval/pitch_matcher.dart:46`, `app/guard/guard_brain.dart:354` | Tests: `ctest/brain/pitch_test.dart`, `ctest/retrieval/pitch_matcher_test.dart`. |
| FP-2.3-1 | At hang-up: end the stream, stop capture, erase the ring, dismiss the overlay, write rows, unload the model after 30 s | Built | `core/brain/live.dart:244`, `core/brain/model_lifecycle.dart:73` | |
| FP-2.3-2 | Find the dialer recording at 2, 5, 15, 45 s through MediaStore, then the SAF folder | Built | `core/ingest/recording_match.dart:12`, `app/platform/adapters/recording_source.dart:13` | Known OEM folders not checked on a phone. |
| FP-2.3-3 | Accept rule: within max(5 s, 10%), stable size, unique best, else "Pick the recording"; copy, 30-day expiry | Built | `core/ingest/recording_match.dart:52`, `:93`, `app/features/calls/call_detail_screen.dart:665` | |
| FP-2.3-4 | No file at 45 s: keep the live WAV if the speaker was on, else metadata only | Built | `core/ingest/pipeline.dart:474` | |
| FP-2.3-5 | Sarvam Batch for every Call with audio and 10 s or more of talk | Built | `core/ingest/pipeline.dart:34` | |
| FP-2.3-6 | One digest call, one embedding batch, commits checked against `ingest_rev`; refresh brief, FTS, widget | Built | `core/ingest/commit.dart`, `core/ingest/pipeline.dart:781` | Test: `ctest/ingest/pipeline_test.dart`. |
| FP-2.3-7 | Done notification "Raju (courier): 2 Promises, recap ready" | Built | `core/ingest/pipeline.dart:743`, `app/platform/adapters/notifier.dart` | Grouping has a unit test (`atest/calls_notification_group_test.dart`), no device check. |
| FP-2.3-8 | p50 under 90 s for a 3-minute call | Not code | | Measurement. |
| FP-2.3-9 | Draft summary from the live text, replaced by the diarized one | Built | `core/ingest/live_draft.dart:18`, `core/brain/after_call.dart:101`, `app/features/calls/call_detail_screen.dart:213` | Test: `ctest/brain/live_draft_brain_test.dart`. |
| FP-2.3-10 | Missed events: read the call log past the watermark on app open and Guard start | Built | `core/ingest/missed_calls.dart:45`, `core/brain/brain.dart:137`, `kt/calllog/CallLogReader.kt:26` | Kotlin reader replaced the call_log plugin (User, 15 Dec). Tests: `ctest/ingest/missed_calls_test.dart`, `atest/call_log_source_test.dart`. |
| FP-2.4-1 | One foreground service, one notification, one mic stream | Built | `app/guard/guard_service.dart:114` | |
| FP-2.4-2 | Heavy JSON in the Guard goes through `Isolate.run` | Missing | | No `Isolate.run` in the core; digest JSON is decoded on the Guard isolate. Minor; unsure it is needed. |
| FP-2.4-3 | Move VoiceGuard to an FFI isolate if the plugin blocks the platform thread | Deferred by decision | | Conditional on a stall test that has not run on a phone. |
| FP-2.4-4 | workmanager: daily retention sweep, drains the queue if the Guard was killed | Built | `app/guard/background_jobs.dart:30` | |
| FP-2.5-1 | Offline during a call: voice keeps working, reconnect at 1/2/4 s, "Voice check only (offline)", capped at Be careful | Built | `core/trust/sarvam_realtime.dart:36`, `core/trust/fusion.dart:33` | |
| FP-2.5-2 | After-call jobs retried at 30 s, 2 min, 10 min, then on network change; states shown on the Call | Built | `core/memory/jobs.dart:41`, `core/brain/brain.dart:128`, `core/dto/enums.dart:118` | |
| FP-2.5-3 | Ask offline: FTS only, labelled "Offline results" | Built | `app/features/memory/ask_screen.dart:478` | |
| FP-3-1 | `sqlite3` with the `sqlite3mc` build hook | Built | `packages/callsathi_core/pubspec.yaml` (hooks) | |
| FP-3-2 | Startup check that `cipher_version` returns and FTS5 is compiled in | Built | `core/memory/database.dart:63`, `:135` | Test: `ctest/database_test.dart`. |
| FP-3-3 | `passage_vec`, `person_vec`, `note_vec` with delete triggers; BLOBs as truth; `VectorIndex` with two adapters chosen at startup | Built | `core/retrieval/sqlite_vec_index.dart:70`, `core/retrieval/choose_index.dart:26` | Test: `ctest/retrieval/vector_index_contract_test.dart`. |
| FP-3-4 | Schema v1 tables (person, call, turn, passage, FTS, entity, promise, task, note, clip, trust_event, job) | Built | `core/memory/schema.dart:34`, `:70` | Has extra columns and FTS tables beyond the plan. |
| FP-3-5 | A Task exists only for a Promise the User owes, enforced in one function | Built | `core/memory/tasks.dart:7` | |
| FP-3-6 | Indexes, `foreign_keys=ON`, FTS delete trigger | Built | `core/memory/schema.dart:106`, `:258`, `core/memory/database.dart:152` | |
| FP-3-7 | 32-byte key from `Random.secure()` in the Keystore, `secure_delete=ON`, Android backup off | Built | `app/platform/adapters/secret_store.dart:50`, `core/memory/database.dart:153`, `manifest:52` | |
| FP-3-8 | Audio and Proof clips AES-256-GCM at rest (late Final item) | Missing | | No AES code for audio files. |
| FP-3-9 | Retention: daily and on app open, deletes unpinned expired audio and clips | Built | `core/memory/lifecycle.dart:186`, `app/guard/guard_brain.dart:302` | Test: `ctest/memory/lifecycle_test.dart`. |
| FP-3-10 | Making a Proof clip pins it (and the call); the User can unpin | Built | `app/features/calls/call_detail_screen.dart:98`, `:382` | |
| FP-3-11 | Delete a Person: cancel jobs, bump `ingest_rev`, one-transaction delete, file cleanup job, evict vectors, refresh widget, mention dialer copies | Built | `core/memory/lifecycle.dart:124`, `:143`, `:176`, `app/features/memory/person_screen.dart:231` | Test: `ctest/memory/lifecycle_test.dart`. |
| FP-3-12 | Mark Private later uses the same path and adds `private_number` rows | Built | `core/memory/lifecycle.dart:129` | |
| FP-3-13 | The call-log watermark never moves backward | Built | `core/ingest/missed_calls.dart:22` | |
| FP-3-14 | `PRAGMA user_version` with ordered migrations, each in a transaction | Built | `core/memory/database.dart:157` | Test: `ctest/memory/migration_upgrade_test.dart`. |
| FP-3-15 | `proc_version` records digest and embedding model; a change queues reprocessing from stored turns | Built | `core/ingest/pipeline.dart:102`, `:245` | |
| FP-4.1-1 | Diarized Batch entries become `turn` rows unchanged | Built | `core/ingest/stt.dart:50` | Test: `ctest/ingest/stt_test.dart`. |
| FP-4.1-2 | Deterministic chunking: 20 s / 60 words plus a 1.5 s gap, cap 45 s / 120 words | Built | `core/ingest/chunker.dart:26` | Test: `ctest/ingest/chunker_test.dart`. |
| FP-4.1-3 | One DeepSeek digest call with a JSON schema | Built | `core/ingest/digest.dart:510` | Test: `ctest/ingest/digest_test.dart`. |
| FP-4.1-4 | Validation in Dart, one retry with the error, else transcripts only and "Needs reprocessing" | Built | `core/ingest/digest.dart:504` | |
| FP-4.1-5 | Faithful rewrite, synonyms only in `keywords_en`, quotes only from the original | Built | `core/ingest/digest.dart:168`, `app/features/calls/call_detail_screen.dart:1005` | |
| FP-4.1-6 | `speaker_confidence < 0.7`: speakers unknown, Promises need review, "Swap speakers" | Built | `core/ingest/commit.dart:22`, `app/features/calls/call_detail_screen.dart:179` | |
| FP-4.1-7 | `scam_signals` gives speaker-off calls an after-call warning | Built | `core/ingest/pipeline.dart:54` | |
| FP-4.2-1 | Amounts in paise, dates resolved against the call date with `due_phrase`, units kept | Built | `core/ingest/digest.dart:197`, `core/ingest/commit.dart` | |
| FP-4.2-2 | Explicit commitments only; `extraction_key` makes reprocessing idempotent | Built | `core/ingest/commit.dart:239` | |
| FP-4.2-3 | Confidence below 0.6: "Possible Promises", no Task | Built | `core/memory/tasks.dart:7`, `app/features/calls/call_detail_screen.dart:245` | |
| FP-4.2-4 | Promise the User owes becomes a draft Task; nothing reaches the calendar before Confirm | Built | `core/memory/tasks.dart`, `app/platform/android_platform_api.dart:448` | |
| FP-4.3-1 | Person merging in Dart: Saved name wins, most frequent `name_said`, role at 0.7, "Probably" evidence, User edits win | Built | `core/memory/people.dart:17`, `:134` | |
| FP-4.3-2 | `profile_text` template, embedded into `profile_vec`, searchable, brief rebuilt after each ingest | Built | `core/memory/people.dart:175`, `core/ingest/pipeline.dart:781` | Person text sits in its own `person_fts` as well as `passage_fts`. |
| FP-4.4-1 | Qwen3 Embedding 8B at 768 dims, normalised in Dart | Built | `core/llm/fireworks.dart:25`, `:188` | |
| FP-4.4-2 | Query instruction prefix; documents as plain title, rewrite, keywords | Built | `core/llm/fireworks.dart:40` | |
| FP-4.4-3 | Never mix embedding models; the model is in `proc_version` | Built | `core/ingest/pipeline.dart:102` | |
| FP-4.4-4 | Embed Passages, Person profiles, Note sections and the query | Built | `core/ingest/pipeline.dart:781`, `:823` | |
| FP-4.4-5 | One `/embeddings` request per Call | Built | `core/ingest/pipeline.dart:781` | |
| FP-4.4-6 | sqlite-vec KNN; `BlobScanIndex` fallback, worker isolate above 10,000, tested to 20,000 | Built | `core/retrieval/blob_scan_index.dart:108`, `ctest/retrieval/vector_index_contract_test.dart:172` | The 12-month cap is in ADR-0008-c. |
| FP-4.4-7 | Index first (FTS in the digest transaction), embed second | Built | `core/ingest/commit.dart`, `core/ingest/pipeline.dart:781` | |
| FP-4.5-1 | Cost per call | Not code | | |
| FP-5.1-1 | Agent on DeepSeek V4.1 Flash, temperature 0.2, OpenAI-style tool calling | Built | `core/agent/agent.dart:121` | |
| FP-5.1-2 | At most 4 tool rounds and 8 s; at 6 s source cards and Retry | Built | `core/agent/agent.dart:28`, `app/features/memory/ask_screen.dart:610` | |
| FP-5.1-3 | History: assistant `tool_calls` verbatim, one `tool` message per `tool_call_id` | Built | `core/agent/agent.dart:277` | Test: `ctest/agent/agent_test.dart`. |
| FP-5.1-4 | Tool results are data | Built | `core/agent/prompt.dart:22` | |
| FP-5.1-5 | Visible step trace, and steps logged to logcat under the tag `CallSathiAgent` | Partial | `app/features/memory/ask_screen.dart:397`, `core/agent/agent.dart:189`, `app/platform/dev_log.dart:20` | Trace is built. Logging goes through `dart:developer` as `CallSathi.CallSathiAgent`; that does not reach logcat in a release build, and `debugPrint` runs only in debug (unsure how HackTracker reads it). |
| FP-5.2-1 | Nine tools: search_calls, get_contact, get_promises, get_call, get_clip, search_notes, create_task, add_event, draft_message | Built | `core/agent/tools.dart:82` | |
| FP-5.2-2 | Last three tools only return drafts; confirm tap re-checks; calendar, WhatsApp and SMS intents | Built | `app/data/core_ask_backend.dart`, `app/platform/android_platform_api.dart:448` | |
| FP-5.3-1 | Hybrid search: SQL filter, FTS top 30, vector top 30, RRF (60), ×1.3 / ×1.2 boosts, neighbours attached | Built | `core/retrieval/call_search.dart:151`, `:190` | Test: `ctest/retrieval/search_test.dart`. |
| FP-5.4-1 | `[[p:ID]]` rendered as chips; tap opens the Call 1 s before | Built | `core/agent/guardrails.dart:22`, `app/ui/call_audio_player.dart:11` | |
| FP-5.4-2 | Unknown ids dropped, no citation no answer, number check "unverified", ambiguity | Built | `core/agent/guardrails.dart:178` | Ambiguity relies on the prompt. Test: `ctest/agent/agent_test.dart`. |
| FP-5.4-3 | Private people can never be retrieved | Built | `core/memory/private_gate.dart:18` | |
| FP-5.5-1 | Worked query plans in the system prompt | Built | `core/agent/prompt.dart:26` | |
| FP-5.5-2 | "mailman" fast path: short query, no agent, Person cards first, vectors merged later | Built | `core/retrieval/call_search.dart:89`, `app/data/core_ask_backend.dart:14` | |
| FP-5.6-1 | Latency targets | Not code | | Measurement. |
| FP-5.6-2 | Caller brief "Ask about this Person" opens Ask bound to the Person | Built | `app/guard/guard_task_handler.dart:74` | |
| FP-6.1-1 | Pre-processing: RMS to 0.1, gain at most 5×, repeat-pad | Built | `core/trust/audio.dart:38` | |
| FP-6.1-2 | Score `p = sigmoid(logit − c)` | Built | `core/trust/policy.dart:21` | |
| FP-6.1-3 | Seed thresholds 0.50 and 0.80 | Built | `core/trust/policy.dart:13` | Fitting them is FP-6.5-1. |
| FP-6.1-4 | Voice state by k of n: unknown, ai, unsure, human | Built | `core/trust/voice_state.dart:120` | Test: `ctest/trust/voice_test.dart`. |
| FP-6.1-5 | Meter EMA α 0.4, display only | Built | `core/trust/voice_state.dart:72` | |
| FP-6.1-6 | Never show pitch jitter or prosody as reasons | Built | | No such reasons anywhere in the code. |
| FP-6.1-7 | Post-call VoiceGuard pass on the dialer recording | Deferred by decision | | G10, left out on purpose. |
| FP-6.2-1 | Tier 1 lexicon in Dart, 5 languages, whole-word Latin, substring Indic | Built | `core/trust/lexicon.dart:13` | Test: `ctest/trust/lexicon_test.dart`. |
| FP-6.2-2 | Tier 2 GLM 5.3 Flash confirmation on a strong hit; "Checking what was said" | Built | `core/trust/confirm.dart:75` | Test: `ctest/trust/confirm_test.dart`. |
| FP-6.2-3 | Also every 20 s on an Unsaved call, returning chips | Built | `core/trust/session.dart:131`, `app/guard/guard_brain_binding.dart:128` | Test: `ctest/trust/periodic_test.dart`. |
| FP-6.2-4 | 4 s timeout: two strong hits confirm, one gives Be careful | Built | `core/trust/confirm.dart:75`, `core/trust/fusion.dart` | Test: `ctest/trust/fusion_test.dart`. |
| FP-6.3-1 | Fusion truth table (Likely scam, Be careful, Looks real, Not checked) | Built | `core/trust/fusion.dart:138` | Test: `ctest/trust/fusion_test.dart`. |
| FP-6.3-2 | Every level carries reasons with quotes | Built | `core/trust/fusion.dart:14` | |
| FP-6.3-3 | Level only rises, with two ways down | Built | `core/trust/session.dart:78` | |
| FP-6.3-4 | Saved contacts, failed liveness and offline cap at Be careful | Built | `core/trust/fusion.dart:138` | |
| FP-6.4-1 | "Live check": 4 digits from `Random.secure()` plus a colour, 30 s timer | Built | `core/trust/liveness.dart:106`, `app/ui/overlay/overlay_widgets.dart:797` | Unit tests (`atest/live_check_test.dart`), no device check. |
| FP-6.4-2 | Matching: 3 of 4 digits in order, digit maps for en/hi/mr/ta, colour word, voice not ai | Built | `core/trust/liveness.dart:187`, `:43` | Test: `ctest/trust/liveness_test.dart`. |
| FP-6.4-3 | Passed, Failed, Inconclusive with "Try again" and "Call back on the official number" | Built | `core/trust/liveness.dart:217` | |
| FP-6.4-4 | Saved contact: manual "They repeated it" / "They didn't" | Built | `core/brain/brain.dart:401` | |
| FP-6.4-5 | Response delay shown for information only | Built | `core/trust/liveness.dart:197` | |
| FP-6.5-1 | Calibration recordings and fitted thresholds | Not code | | Data work. |
| FP-6.5-2 | Debug per-window histograms; thresholds per model id, overridable on the phone | Built | `app/features/debug/debug_screen.dart:143` | Stored in Memory meta, not a `trust_policy.json` file. |
| FP-6.5-3 | Never "fake"; risky states offer "call back on the official number"; never ends a call | Built | `core/trust/fusion.dart:14` | |
| FP-6.5-4 | "This was a mistake" labels the Call's `trust_event` rows; CSV export feeds the next fit | Partial | `app/data/memory_repo.dart:506`, `app/features/debug/debug_screen.dart:290` | It sets `call.trust_mistake` and Debug lists the calls. No CSV export, and `trust_event` rows are not labelled. |
| FP-7-1 | Riverpod without codegen, go_router `StatefulShellRoute`, Material 3 dark | Built | `app/router/router.dart:53` | |
| FP-7-2 | `/calls`: feed with Trust badges, filters All/Unsaved/Risky/Pinned, missed-call triage | Built | `app/features/calls/calls_screen.dart:80`, `core/memory/missed_triage.dart:110` | |
| FP-7-3 | `/calls/:id`: state, summary, Trust timeline, Original/English, Promises, player, recap, Save contact, Proof clip, pin | Built | `app/features/calls/call_detail_screen.dart` | |
| FP-7-4 | `/memory`: Ask bar (text and mic), step trace, citation chips, draft cards, Person cards | Built | `app/features/memory/ask_screen.dart` | Test: `atest/ask_test.dart`. |
| FP-7-5 | People screens with Mark as Private and Delete | Built | `app/features/memory/person_screen.dart:50` | |
| FP-7-6 | Notes and pitch Notes | Built | `app/features/memory/notes_screen.dart` | |
| FP-7-7 | `/promises`: You owe / Owed to you, clash banner | Built | `app/features/promises/promises_screen.dart:20` | Clash check is in Dart, not SQL. |
| FP-7-8 | `/settings` and On-phone AI (model id, SHA-256, provider, ms per window, windows today) | Built | `app/features/settings/settings_screen.dart`, `app/features/settings/on_phone_ai_screen.dart:91` | |
| FP-7-9 | Hidden `/debug`: histograms, overrides, job queue, replay, seed Memory | Built | `app/features/debug/debug_screen.dart` | |
| FP-7-10 | Bottom navigation Calls · Memory · Promises, Settings as a gear | Built | `app/features/shell.dart:97` | |
| FP-7-11 | Overlay (flutter_overlay_window): draggable pill, expanded card, OTP shield | Built | `app/ui/overlay/overlay_widgets.dart:112`, `:213` | Not checked over a real OEM dialer. |
| FP-7-12 | Fallback: accessibility overlay if OriginOS hides the overlay over the dialer | Changed by decision (User, 15 Dec) | | flutter_accessibility_service was removed today, so this fallback no longer exists (unsure whether that was intended). |
| FP-7-13 | Voice bars at 10 Hz in a `RepaintBoundary`, static under reduced motion | Built | `app/ui/pixel_voice_bars.dart:84`, `:119` | |
| FP-7-14 | Overlay faux glass: `ink-2` at 92%; real blur only on the app's nav bar | Changed by decision (User, 15 Dec) | `app/ui/overlay/overlay_widgets.dart:47`, `app/features/shell.dart:87` | Fill is 98% opaque. |
| FP-7-15 | Home-screen widget (home_widget): counts and next 3 Promises, refresh after ingest and at midnight, opens `/promises` | Built | `app/platform/adapters/widget_refresher.dart:7`, `kt/widget/PromisesWidgetProvider.kt:48` | No device check. The midnight run redraws the saved strings; it does not recompute them (unsure if that matters). |
| FP-7-16 | Onboarding in order: hero and consent, You, Private people, permissions, dialer recording check, Emergency contact, model check | Built | `app/features/onboarding/onboarding_screen.dart:45` | Test: `atest/onboarding_test.dart`. |
| FP-7-17 | Theme from BRAND.md: colours, Trust colours, Geist fonts with ss01/cv11, radius, 0.97 press | Built | `app/theme/theme.dart:9`, `app/theme/tokens.dart:89` | Test: `atest/theme_test.dart`. |
| FP-8-1 | Hands-free Ask: Sarvam translate mode, answer read aloud | Built | `core/agent/voice.dart:67`, `app/platform/voice_ask.dart:25` | Test: `atest/voice_ask_test.dart`. |
| FP-8-2 | Fireworks endpoints and model ids | Built | `core/llm/fireworks.dart:25` | Test: `ctest/llm_test.dart`. |
| FP-8-3 | Sarvam Batch sequence: create, upload, start, poll, download | Built | `core/ingest/stt.dart:96`, `:127` | |
| FP-8-4 | `json_schema` output, tool calling, `reasoning_effort`, no Batch or Responses API | Built | `core/llm/fireworks.dart:96` | |
| FP-8-5 | Gemini adapter as fallback | Deferred by decision | | |
| FP-8-6 | flutter_onnxruntime, session from a file path | Built | `app/platform/adapters/voiceguard_engine.dart:70` | |
| FP-8-7 | int8 XLS-R on CPU; AASIST-L bundled for the download wait or windows over 4 s; its ai never counts to Likely scam | Built | `app/platform/adapters/model_switch.dart:64`, `app/platform/model_files.dart:28`, `core/trust/voice_state.dart:28` | Test: `atest/model_switch_test.dart`. |
| FP-8-8 | NPU plan: fixed-shape fp32 as FP16 on QNN HTP, QNN AAR override, 3-hour stop | Missing | `app/platform/adapters/voiceguard_engine.dart:13` | Only a `VOICEGUARD_PROVIDERS` define exists; no QNN AAR in Gradle. Final item; the export is outside this repo. |
| FP-8-9 | Model loaded only from ringing until 30 s after the call | Built | `core/brain/model_lifecycle.dart:73` | |
| FP-8-10 | Delivery: `adb push`, or first-run Hugging Face download with SHA-256 (also section 9) | Partial | `app/platform/model_files.dart:38`, `app/platform/model_download.dart:51`, `app/features/onboarding/onboarding_screen.dart:999` | Off until the model is hosted (XLSR_URL and XLSR_SHA256 unset). Wi-Fi only by default, "Use mobile data" button. Own downloader, not `background_downloader`. Test: `atest/model_download_test.dart`. |
| FP-8-11 | Prompt outlines for digest, live check and agent | Built | `core/ingest/digest.dart:168`, `core/trust/confirm.dart`, `core/agent/prompt.dart` | |
| FP-8-12 | Cost for 100 calls a day | Not code | | |
| FP-9-1 | Qualcomm AI Hub for the export | Not code | | |
| FP-9-2 | Separate keys through `--dart-define-from-file`, never committed | Built | `app/data/api_keys.dart:11`, `app/.gitignore:51` | Quota caps are set in the accounts, not code. |
| FP-9-3 | Key proxy (Cloudflare Worker) | Deferred by decision | | Plan says "Later". |
| FP-9-4 | No crash reporting; local exportable log | Built | `app/platform/local_log.dart:14`, `app/features/debug/debug_screen.dart:240` | |
| FP-10-1 | Roles, day plan, Dec 16 spikes, evaluations | Not code | | |
| FP-10-2 | Demo replay through the real brain, labelled REPLAY | Built | `core/brain/brain.dart:413`, `core/brain/replay.dart:21`, `app/ui/common.dart:106` | Replay writes to its own sandbox database. |
| FP-10-3 | Seeded Memory: 25 scripted calls through the real digest and embedding path, tagged Sample | Partial | `app/data/providers.dart:125`, `core/testing/sample_memory.dart` | Runs the real commit path, but with canned digests and fake embeddings (no Fireworks), so its vectors do not match real query embeddings. The 2 real recorded calls are demo material. |
| FP-10-4 | Clone call setup and demo script | Not code | | |
| FP-10-5 | HackTracker hygiene: model unloads, 4 threads, overlay 10 Hz, no wake locks, idle CPU near zero | Partial | `app/platform/adapters/voiceguard_engine.dart:72`, `app/guard/guard_service.dart:65`, `core/brain/brain.dart:169` | Unload and 4 threads are built. `allowWakeLock: true` holds a wake lock while the Guard runs. The brain ticks every 200 ms forever and checks the job queue every second while idle. Not measured. |
| FP-10-6 | Cut order if behind | Not code | | |
| FP-11-1 | Risk 1 fallback: Kotlin `AudioRecord` | Deferred by decision | `app/guard/mic_capture.dart:61` | Written only if `record` returns silence on a phone. |
| FP-11-2 | Risk 8 fallbacks: `sqlcipher` source, `LIKE` search | Deferred by decision | | Conditional; the startup check refuses to open unencrypted. |
| FP-11-3 | Other risks and their "found by" checks | Not code | | Risk 8b is FP-3-3. |
| FP-12-1 | What makes this plan better | Not code | | |

---

## Part 2: ADRs

| ID | Feature or decision | Status | Evidence (file:line) | Note |
|---|---|---|---|---|
| ADR-0001 | On-device by default, text to the cloud by opt-in | Changed by decision (ADR-0003, ADR-0005) | | Superseded. |
| ADR-0002 | Memory searched through English rewrites; originals kept for quotes; output in English | Built | `core/ingest/digest.dart:168`, `app/features/calls/call_detail_screen.dart:1005` | |
| ADR-0003 | Speech-to-text on Sarvam Saaras v4 (live and batch); first-run screen says audio goes to Sarvam | Built | `core/trust/sarvam_realtime.dart:90`, `core/ingest/stt.dart:96`, `app/features/onboarding/onboarding_screen.dart:205` | |
| ADR-0004-a | Flutter app with one small Kotlin call-screening module | Built | `kt/screening/CallSathiScreeningService.kt:14` | |
| ADR-0004-b | Pre-approved fallback: Proof clips with `MediaExtractor` / `MediaMuxer` | Built | `kt/audio/AudioClipper.kt:24`, `app/platform/audio_clip.dart` | Used. WAV slicing in Dart for live captures. |
| ADR-0004-c | Pre-approved fallbacks: `AudioRecord` mic and QNN host in Kotlin | Deferred by decision | `app/guard/mic_capture.dart:61` | Written only after the plugin fails on a phone. |
| ADR-0004-d | Nothing else native without a new decision; record which fallbacks were used | Partial | `kt/sms/SmsBridge.kt:28`, `kt/buzz/Buzzer.kt:21`, `kt/boot/BootReceiver.kt:25` | Also `CallMicService.kt` and `CallLogReader.kt` (User, 15 Dec). No recorded decision found for SmsBridge, Buzzer or BootReceiver, and the ADR does not yet record that AudioClipper was used. |
| ADR-0004-e | React Native reconsidered, Flutter kept | Built | | |
| ADR-0005 | Only VoiceGuard runs on the phone; all other AI in the cloud; On-phone AI screen tells the truth | Built | `app/platform/adapters/voiceguard_engine.dart:70`, `app/features/settings/on_phone_ai_screen.dart:73` | |
| ADR-0006-a | Memory stored only on the phone, no backend | Built | `app/platform/storage.dart:38` | |
| ADR-0006-b | First-run wording: "transcript text goes to Fireworks AI, which doesn't store it" | Built | `app/features/onboarding/onboarding_screen.dart:206` | IDEA.md and deck wording are Not code. |
| ADR-0006-c | Export or backup | Deferred by decision | | Future work. |
| ADR-0007 | One tap "Check what they're saying" streams a Saved contact flagged as AI, only on the User's tap | Built | `core/brain/brain.dart:404`, `app/ui/overlay/overlay_widgets.dart:442`, `app/guard/guard_brain_binding.dart:125` | |
| ADR-0008-a | sqlite-vec `vec0` tables inside the encrypted file, delete triggers, writes checked against `ingest_rev` | Built | `core/retrieval/sqlite_vec_index.dart:70`, `:58`, `core/ingest/pipeline.dart:781` | `.so` is arm64 only. |
| ADR-0008-b | BLOBs as truth, `VectorIndex` port with two adapters, chosen at startup, `VECTOR_INDEX=blob`, rebuild, Debug shows the index | Built | `core/retrieval/choose_index.dart:26`, `app/features/debug/debug_screen.dart:218` | Test: `ctest/retrieval/vector_index_contract_test.dart`. |
| ADR-0008-c | `BlobScanIndex`: isolate above 10,000, tested to 20,000; beyond that, scan only the last 12 months | Partial | `core/retrieval/blob_scan_index.dart:108` | The 12-month cap is not implemented. |
| ADR-0008-d | Dec 16 spike on phones | Not code | | |
| ADR-0009-a | DeepSeek, GLM and Qwen3 on Fireworks behind an OpenAI-compatible client; hand-written agent loop | Built | `core/llm/fireworks.dart:25`, `:49`, `core/agent/agent.dart` | Own `http` client, not `openai_dart`. No LangChain. |
| ADR-0009-b | Query instruction, normalised vectors, model recorded in the processing version | Built | `core/llm/fireworks.dart:40`, `core/ingest/pipeline.dart:102` | |
| ADR-0009-c | No Batch or Responses API; privacy wording | Built | `core/llm/fireworks.dart:96` | Only `/chat/completions` and `/embeddings`. |
| ADR-0009-d | API key in the APK through dart-define, quota-capped, rotated | Built | `app/data/api_keys.dart:11` | |
| ADR-0009-e | Gemini fallback through the same port | Deferred by decision | | |
| ADR-0009-f | Dec 18 evaluation; ask organisers about credits | Not code | | |

---

## Part 3: Decision log

DL-1 to DL-62 are the numbered rows. DL-T1 to DL-T13 are "Decisions for the team". DL-L1 and DL-L2 are the two "Later change" entries. Where a later entry replaced a row, only the final decision is judged.

| ID | Feature or decision | Status | Evidence (file:line) | Note |
|---|---|---|---|---|
| DL-1 | int8 build is 5.42% EER and 13 of 16 clones | Built | `app/features/settings/on_phone_ai_screen.dart:110` | App wording; deck is Not code. |
| DL-2 | 13.8% belongs to fp32 at the dev threshold | Not code | | |
| DL-3 | The int8 file is dynamically quantised | Not code | | |
| DL-4 | The int8 JSON file exists | Not code | | |
| DL-5 | Do not put the int8 file on the NPU | Built | `app/platform/adapters/voiceguard_engine.dart:13` | CPU by default; the define could still request QNN. |
| DL-6 | NPU export: fp32 fixed shape as FP16 first, QDQ second | Missing | | Same as FP-8-8. |
| DL-7 | NNAPI not used | Built | | No NNAPI anywhere. |
| DL-8 | QNN through the plugin unproven; 3-hour stop | Not code | | Process rule for the Final. |
| DL-9 | `onnxruntime_v2` not used for QNN | Built | | Not a dependency. |
| DL-10 | int8 XLS-R on CPU for Round 2; AASIST-L only as a stand-in | Built | `app/platform/adapters/model_switch.dart:64` | |
| DL-11 | Seed thresholds 0.50 / 0.80, then fitted values | Built | `core/trust/policy.dart:13` | Fitting is Not code. |
| DL-12 | No stitching; contiguous windows; gates; idle with the speaker off | Built | `core/trust/audio.dart:13`, `core/brain/live.dart:93` | Its post-call pass is DL-15. |
| DL-13 | No 100 Hz high-pass | Built | `core/trust/audio.dart` | |
| DL-14 | Never show jitter or prosody | Built | | |
| DL-15 | Post-call VoiceGuard pass at the Final | Deferred by decision | | G10. |
| DL-16 | Model delivery: adb push, download with SHA-256, AASIST-L bundled | Partial | `app/platform/model_download.dart:51` | Download off until the model is hosted. |
| DL-17 | Realtime endpoint, not the legacy one | Built | `core/trust/sarvam_realtime.dart:33` | |
| DL-18 | Pass `saaras:v4` explicitly | Built | `core/trust/sarvam_realtime.dart:34` | |
| DL-19 | `{"event":"audio_input","audio":...}` format | Built | `core/trust/sarvam_realtime.dart:215` | |
| DL-20 | Segment timestamps on finals | Built | `core/trust/sarvam_realtime.dart:90` | |
| DL-21 | `language_code` required, from the User's language | Built | `app/guard/guard_brain_binding.dart:110` | |
| DL-22 | Sol's Batch sequence | Built | `core/ingest/stt.dart:96` | |
| DL-23 | Batch for every Call with 10 s or more of talk | Built | `core/ingest/pipeline.dart:34` | |
| DL-24 | Sarvam prices | Not code | | |
| DL-25 | Signup credit ₹100 | Not code | | |
| DL-26 | Gemini model ids | Changed by decision (ADR-0009) | `core/llm/fireworks.dart:25` | Fireworks models. |
| DL-27 | Gemini prices | Changed by decision (ADR-0009) | | |
| DL-28 | Embedding text prefixes (Gemini) | Changed by decision (ADR-0009) | `core/llm/fireworks.dart:40` | Qwen3 instruction format. |
| DL-29 | Append the model's content verbatim (thought signatures) | Changed by decision (ADR-0009) | `core/agent/agent.dart:277` | Verbatim append is kept. |
| DL-30 | Two models: main plus a fast one for live checks | Changed by decision (ADR-0009) | `core/trust/confirm.dart:75` | DeepSeek plus GLM 5.3 Flash. |
| DL-31 | Daily cost for 100 calls | Changed by decision (ADR-0009) | | About ₹250 a day now. |
| DL-32 | Guard started from the UI and kept running | Built | `app/guard/guard_service.dart:105` | |
| DL-33 | `record` with `voiceRecognition`, legal through our accessibility service | Built | `app/guard/mic_capture.dart:29`, `kt/a11y/CallMicService.kt:16` | Not proven on a phone. |
| DL-34 | Speaker banner only, no switching | Built | `app/guard/speaker_watch.dart:8` | |
| DL-35 | Three engines, one owner, stateless overlay | Built | `core/brain/brain.dart:30` | |
| DL-36 | `sqlite3` with `sqlite3mc` | Built | `packages/callsathi_core/pubspec.yaml` | |
| DL-37 | float32 BLOBs scanned in Dart | Changed by decision (ADR-0008) | `core/retrieval/choose_index.dart:26` | sqlite-vec with BLOBs as truth and fallback. |
| DL-38 | One FTS5 table: rewrite, keywords, Person text, original | Built | `core/memory/schema.dart:140` | `person_fts` and `note_fts` added. |
| DL-39 | Proof clips: plugin first, Kotlin only with approval | Changed by decision (ADR-0004 amendment) | `kt/audio/AudioClipper.kt:24` | Pre-approved Kotlin used. Unsure whether `native_audio_trimmer` was tried first. |
| DL-40 | `home_widget` | Built | `app/platform/adapters/widget_refresher.dart:7` | |
| DL-41 | `add_2_calendar` intent; Tasks also in the app | Built | `app/platform/android_platform_api.dart:448` | |
| DL-42 | Faux glass on the overlay, real blur only in the app | Built | `app/ui/overlay/overlay_widgets.dart:47`, `app/features/shell.dart:87` | Opacity changed by the User (FP-7-14). |
| DL-43 | Sol's recording match rule | Built | `core/ingest/recording_match.dart:52` | |
| DL-44 | Emergency-contact alert on Likely scam only | Built | `core/trust/emergency.dart:37` | |
| DL-45 | Failed liveness gives Be careful | Built | `core/trust/fusion.dart:138` | |
| DL-46 | Lexicon hit needs model confirmation; 4 s fallback | Built | `core/trust/confirm.dart:75` | |
| DL-47 | Live checks on a strong hit, plus every 20 s at the Final | Changed by decision (ADR-0009) | `core/trust/session.dart:131` | Built on GLM 5.3 Flash. |
| DL-48 | Digits plus a colour, 3 of 4 in order | Built | `core/trust/liveness.dart:187` | |
| DL-49 | Response delay informational only | Built | `core/trust/liveness.dart:197` | |
| DL-50 | Manual liveness buttons for Saved contacts | Built | `core/brain/brain.dart:401` | |
| DL-51 | No streaming of Saved contacts | Changed by decision (DL-T5, ADR-0007) | `core/brain/brain.dart:404` | One-tap opt-in built. |
| DL-52 | OTP shield at Be careful or above, or Unsaved + financial; never delivery codes | Built | `core/trust/otp_shield.dart:95` | |
| DL-53 | Deterministic exchange-window Passages | Built | `core/ingest/chunker.dart:26` | |
| DL-54 | Synonyms in `keywords_en` | Built | `core/ingest/digest.dart:168` | |
| DL-55 | Proof clip pinned when created | Built | `app/features/calls/call_detail_screen.dart:382` | |
| DL-56 | Audio AES-GCM as a late Final item | Missing | | Same as FP-3-8. |
| DL-57 | Private person kept only as an HMAC | Built | `core/memory/private_gate.dart:18` | |
| DL-58 | Revision check, job cancel and watermark against late results | Built | `core/memory/lifecycle.dart:143`, `core/ingest/missed_calls.dart:22` | |
| DL-59 | Tabs: Calls · Memory · Promises | Built | `app/features/shell.dart:97` | |
| DL-60 | No crash reporting | Built | | No crash SDK in `app/pubspec.yaml`. |
| DL-61 | Capped separate keys, rotated | Built | `app/data/api_keys.dart:11` | Capping is account-side. |
| DL-62 | Staged demo material always labelled, through the real pipeline | Built | `app/ui/common.dart:103`, `:106` | |
| DL-T1 | Emergency alert on Likely scam only | Built | `core/trust/emergency.dart:37` | |
| DL-T2 | Pitch numbers: 2.97% for the trained model, 5.42% for the phone build | Built | `app/features/settings/on_phone_ai_screen.dart:110` | Deck wording is Not code. |
| DL-T3 | Say "on the NPU" only when QNN HTP shows on the screen | Built | `app/features/settings/on_phone_ai_screen.dart:23` | |
| DL-T4 | Three Kotlin fallbacks approved in advance | Built | `kt/audio/AudioClipper.kt:24` | Scope growth is ADR-0004-d. |
| DL-T5 | One-tap "Check what they're saying" | Built | `core/brain/brain.dart:404` | |
| DL-T6 | Stretch order at the Final | Not code | | |
| DL-T7 | Proof clip pinned when made | Built | `app/features/calls/call_detail_screen.dart:382` | |
| DL-T8 | Urgency or secrecy alone is not Likely scam | Built | `core/trust/fusion.dart:138` | Test: `ctest/trust/fusion_test.dart`. |
| DL-T9 | Dev A and Dev B roles | Not code | | |
| DL-T10 | Privacy wording for the Gemini API | Changed by decision (ADR-0009) | `app/features/onboarding/onboarding_screen.dart:206` | Fireworks wording built. |
| DL-T11 | Model licence line on the business slide | Not code | | |
| DL-T12 | Questions for the organisers | Not code | | |
| DL-T13 | Higher Gemini price on the business slide | Changed by decision (ADR-0009) | | |
| DL-L1 | Language models and embeddings moved to Fireworks | Built | `core/llm/fireworks.dart:49` | See ADR-0009. |
| DL-L2 | React Native rejected; BLOBs as truth, vec0 derived, behind `VectorIndex` | Built | `core/retrieval/choose_index.dart:26` | See ADR-0008. |

---

## Counts

| Part | Built | Partial | Missing | Not code | Deferred by decision | Changed by decision | Total |
|---|---:|---:|---:|---:|---:|---:|---:|
| FINAL_PLAN | 140 | 5 | 3 | 13 | 6 | 4 | 171 |
| ADRs | 15 | 2 | 0 | 2 | 3 | 1 | 23 |
| Decision log | 51 | 1 | 2 | 10 | 1 | 12 | 77 |
| **Total** | **206** | **8** | **5** | **25** | **10** | **17** | **271** |

Some items appear in more than one part: AES-GCM audio (FP-3-8, DL-56), the NPU export (FP-8-8, DL-6) and the model download (FP-8-10, DL-16).
