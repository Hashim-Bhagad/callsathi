# CallSathi: how much of docs/SPEC.md is built

Audit date: 2026-12-15. Read-only review of the code (grep and file reads). No tests, builds or analyzers were run.

Source of truth: `docs/SPEC.md` (all 100 numbered User Stories, the Implementation Decisions and the Testing Decisions). Where `docs/planning/FINAL_PLAN.md` disagrees, FINAL_PLAN wins and the row says so. SPEC has 100 user stories, not 103.

Path shorthands used in Evidence:

| Short | Path |
|---|---|
| `core/` | `packages/callsathi_core/lib/src/` |
| `ctest/` | `packages/callsathi_core/test/` |
| `app/` | `app/lib/` |
| `atest/` | `app/test/` |
| `kt/` | `app/android/app/src/main/kotlin/com/callsathi/app/` |

Statuses: Built (implemented and wired into the running app), Partial, Missing, Not code, Deferred by decision.

Demo context that applies to many rows: the demo was recorded on an emulator against the local mock cloud (`tools/mock_cloud`) with scripted calls. The final clips are in `recordings/` (00_onboarding, 01_business_call_live, 02a_notification_and_confirm, 02b_call_detail_and_promises, 03_second_call_quick_answer, 04_ask_memory, 05a_scam_call_live, 05b_scam_after_call_stills, and the cut `CallSathi_demo*.mp4`). `recordings/rehearsal/` also has rehearsal takes of 05b_scam_after_call and 06_live_check. The launch video is `brag-output/brag.mp4`. Not recorded in the final set: scam after-call, Live check, home-screen widget. The "2 calls ready" notification grouping has unit tests only. Nothing was checked on a real phone, so every SPEC `[verify on device]` item is still open.

## User stories

### Onboarding and consent

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-1 | First-run consent screen in plain words | Built | app/features/onboarding/onboarding_screen.dart:205-209 | Says Sarvam, Fireworks (doesn't store), encrypted, 30 days, DPDP. Recording is opt-in (FINAL_PLAN 7). atest/onboarding_test.dart |
| US-2 | Name, business, language, up to 20 business terms | Built | app/features/onboarding/onboarding_screen.dart:276-385; core/ingest/profile.dart:50 | Terms feed Sarvam keyterms |
| US-3 | Pick Private people first, starred pre-ticked | Built | app/features/onboarding/onboarding_screen.dart:395-586 | |
| US-4 | Permissions checklist with live status | Built | app/platform/platform_api.dart:16-34; app/features/settings/permissions_list.dart:74-88 | Auto-start is self-reported (no API on vivo/iQOO) |
| US-5 | Guided "Allow restricted settings" | Built | app/features/settings/permissions_list.dart:105-107, 222-250 | |
| US-6 | Dialer recording check or folder pick | Built | app/features/onboarding/onboarding_screen.dart:642-731; app/platform/adapters/recording_source.dart:9-19 | |
| US-7 | Optional Emergency contact, SMS asked only here | Built | app/features/onboarding/onboarding_screen.dart:742-850; app/platform/platform_api.dart:25-26 | |
| US-8 | Model check: one window, provider and ms | Built | app/features/onboarding/onboarding_screen.dart:860-1011; app/platform/android_platform_api.dart:373 | Runs AASIST-L until XLS-R is hosted (see ID-V-5) |
| US-9 | Protection starts at onboarding end and every app open | Built | app/features/onboarding/onboarding_screen.dart:889; app/features/shell.dart:30-44; app/guard/guard_service.dart:105 | Quiet MIN-importance notification |
| US-10 | "Tap to turn on call protection" after reboot | Built | kt/boot/BootReceiver.kt:50; app/platform/adapters/notifier.dart:119-123; app/guard/background_jobs.dart:87 | |

### Before the call

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-11 | See the number at once, never block the call | Built | kt/screening/CallSathiScreeningService.kt:14-33 | Allows first, then forwards |
| US-12 | Private people fully ignored | Built | core/brain/brain.dart:189-197, 277-280, 323-326; core/memory/private_gate.dart:31-35 | ctest/brain/guard_test.dart, ctest/memory/private_gate_test.dart |
| US-13 | Caller brief within 300 ms | Built | core/memory/people.dart:187-260, 272-281; core/brain/brain.dart:328 | Precomputed, one indexed read. 300 ms never measured on a phone |
| US-14 | "Probably: Raju, courier (2 calls, last on Dec 3)" | Built | core/memory/people.dart:196-209 | Needs self-intro or two agreeing Calls |
| US-15 | "New number" plus standby pill | Built | core/dto/live.dart:36; core/memory/people.dart:200-202 | |
| US-16 | Brief in Calls tab without role or overlay | Built | app/features/calls/calls_screen.dart:30-45, 236-302 | |
| US-17 | VoiceGuard pre-loaded while ringing | Built | core/brain/brain.dart:339; core/brain/model_lifecycle.dart:73 | |

### During the call: Trust check

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-18 | Turn-on-speaker banner, never switch it | Built | core/trust/session.dart:774-775; app/guard/speaker_watch.dart | Read-only speaker poll |
| US-19 | "Not checked: speaker is off" | Built | core/trust/fusion.dart:26, 188 | |
| US-20 | VoiceGuard on every non-Private call | Built | core/brain/live.dart:4-23 | Runs while the speaker is on |
| US-21 | Decision over several windows | Built | core/trust/voice_state.dart:61-124 | ctest/trust/voice_test.dart |
| US-22 | "Checking" until enough evidence | Built | core/trust/fusion.dart:182-190 | |
| US-23 | Reasons with quotes | Built | core/trust/fusion.dart:51-55; core/trust/lexicon.dart:13-23 | |
| US-24 | AI voice alone is Be careful with note | Built | core/trust/fusion.dart:15-20, 166-168 | |
| US-25 | Urgency or secrecy alone is weak | Built | core/trust/lexicon.dart:19-23; core/trust/fusion.dart:160 | |
| US-26 | Likely scam only on strong scam talk | Built | core/trust/fusion.dart:144-171 | ctest/trust/fusion_test.dart (42 tests) |
| US-27 | The User's own words never count | Built | core/trust/session.dart:560-582; core/trust/confirm.dart:145 | ctest/trust/attribution_test.dart |
| US-28 | "Checking what was said" | Built | core/trust/fusion.dart:42; core/trust/session.dart:776-777 | |
| US-29 | Saved contact capped at Be careful with Mehta wording | Built | core/trust/fusion.dart:44-49, 123, 173 | |
| US-30 | One-tap "Check what they're saying" (ADR-0007) | Built | app/ui/overlay/overlay_widgets.dart:442; core/brain/brain.dart:404-407; core/trust/session.dart:264 | |
| US-31 | Live check: 4 digits plus colour, 30 s | Built | core/trust/liveness.dart:1-33, 106; app/ui/overlay/overlay_widgets.dart:409-412 | Live check clip not in the final recordings (a rehearsal take exists) |
| US-32 | Passed, Failed or Inconclusive | Built | app/ui/overlay/overlay_widgets.dart:783-788; core/trust/liveness.dart:214-232 | ctest/trust/liveness_test.dart |
| US-33 | Pass clears voice-only Be careful | Built | core/trust/session.dart:667-672 | |
| US-34 | Fail raises at most Be careful | Built | core/trust/fusion.dart:169 | |
| US-35 | Call back on the official number on yellow and red | Built | core/dto/dtos.dart:240; core/trust/session.dart:772-773; app/ui/trust.dart:373 | |
| US-36 | Never "fake", never ends the call | Built | core/trust/fusion.dart:13 | No hang-up API is called anywhere |
| US-37 | Offline: voice only, capped at Be careful | Built | core/trust/session.dart:755-768; core/trust/fusion.dart:33 | |

### During the call: OTP shield, Emergency contact, chips and pitch

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-38 | Full-screen OTP shield | Built | app/ui/overlay/overlay_widgets.dart:950-961; app/platform/adapters/overlay_sink.dart:125; app/platform/adapters/buzzer.dart:15 | |
| US-39 | Shield fires only in the right conditions (incl. 120 s after) | Built | core/trust/otp_shield.dart:90-148; core/brain/live.dart:269-296 | ctest/trust/otp_test.dart |
| US-40 | Delivery codes never trigger it | Built | core/trust/otp_shield.dart:98, 114 | |
| US-41 | OTP code never stored or forwarded | Built | app/guard/sms_listener.dart:12-30 | Body classified then dropped |
| US-42 | One SMS after 5 s of Likely scam | Built | core/trust/emergency.dart:37-69; core/brain/store.dart:80-89 | Sends only when tier 2 attributed the words to the Other party (core/brain/ports.dart:103), as FINAL_PLAN 12 says. ctest/trust/emergency_test.dart |
| US-43 | No cancel, Likely scam only | Built | core/trust/emergency.dart:2, 68-69 | |
| US-44 | "Delivery unknown" logged, never resent | Built | core/trust/emergency.dart:89-97; app/platform/adapters/sms_gateway.dart:40 | |
| US-45 | Detail chips saved in one tap | Built | core/trust/chips.dart:1-33; app/guard/guard_brain.dart:327-349; app/ui/overlay/overlay_widgets.dart:471-493 | |
| US-46 | Pitch Notes follow the call | Built | core/retrieval/pitch_matcher.dart:40; core/brain/live.dart:195-212; app/ui/overlay/overlay_widgets.dart:341-381 | Plus Quick answer (app/guard/guard_brain.dart:354) |

### After the call

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-47 | Overlay gone and capture stopped at hang-up | Built | core/brain/live.dart:244-267; core/brain/after_call.dart:9-15 | |
| US-48 | Find the dialer recording automatically | Built | core/ingest/recording_match.dart:15-95 | ctest/ingest/pipeline_test.dart |
| US-49 | "Pick the recording" when ambiguous | Built | app/features/calls/call_detail_screen.dart:405, 665, 1111 | |
| US-50 | Own capture used when no dialer file | Built | core/ingest/pipeline.dart:474-489 | |
| US-51 | Processing state per Call | Built | app/features/calls/call_detail_screen.dart:194-202, 608-615 | |
| US-52 | Transcript with speakers, Original/English toggle | Built | app/features/calls/call_detail_screen.dart:944-1005 | |
| US-53 | Three-line summary | Built | core/ingest/digest.dart:178-245; app/features/calls/call_detail_screen.dart:213 | |
| US-54 | Promises both ways | Built | core/ingest/commit.dart:266-268 | |
| US-55 | Explicit only; "Possible Promises" | Built | core/ingest/digest.dart:245, 279; app/features/calls/call_detail_screen.dart:245 | |
| US-56 | Draft Task, calendar only on Confirm | Built | app/features/promises/promise_tile.dart:70-114; app/platform/android_platform_api.dart:448 | |
| US-57 | Swap speakers | Built | core/memory/repositories.dart:575-578; app/features/calls/call_detail_screen.dart:179, 969 | |
| US-58 | "Raju (courier): 2 Promises, recap ready" notification | Built | core/ingest/pipeline.dart:743; app/platform/adapters/notifier.dart:67-103 | "2 calls ready" grouping: unit tests only (atest/calls_notification_group_test.dart), no on-device check |
| US-59 | Editable WhatsApp recap | Built | app/features/calls/call_detail_screen.dart:1204-1278; app/platform/android_platform_api.dart:460 | |
| US-60 | Save Unsaved person as contact | Built | app/features/calls/call_detail_screen.dart:499-519; app/platform/android_platform_api.dart:488 | |
| US-61 | After-call scam warning for speaker-off calls | Built | core/ingest/pipeline.dart:54, 760-765 | Scam after-call clip not in the final recordings (stills folder and a rehearsal take only) |
| US-62 | Missed calls ingested from call log on next open | Built | core/brain/after_call.dart:127-150; core/brain/brain.dart:391-392; kt/calllog/CallLogReader.kt | ctest/ingest/missed_calls_test.dart |
| US-63 | Draft summary from live text | Built | core/ingest/live_draft.dart:18; core/brain/after_call.dart:94-107; app/guard/guard_brain.dart:63 | ctest/brain/live_draft_brain_test.dart |

### Memory: search and questions

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-64 | Type a role or topic, see People and Passages | Built | core/retrieval/call_search.dart:83-126 | ctest/retrieval/search_test.dart:235 ("mailman" finds the dakiya) |
| US-65 | English search finds other-language calls | Built | core/ingest/digest.dart (keywords_en); core/retrieval/call_search.dart:185 | |
| US-66 | Ask questions, get one answer | Built | core/agent/agent.dart:1-29; app/data/core_ask_backend.dart:13; app/data/providers.dart:399-404 | Sample backend when no key or sample Memory |
| US-67 | Citation chips that open and play the Call | Built | core/agent/guardrails.dart:22; app/router/router.dart:20-23 | |
| US-68 | "I couldn't find that" plus top hits | Built | core/agent/guardrails.dart | ctest/agent/agent_test.dart:438 |
| US-69 | Unverified numbers tagged | Built | core/agent/guardrails.dart:96-128 | ctest/agent/agent_test.dart:454 |
| US-70 | Dated options when ambiguous | Built | app/features/memory/ask_screen.dart:432, 484-488 | |
| US-71 | Visible agent steps | Built | core/agent/tools.dart:56, 159-163 | |
| US-72 | Source cards plus Retry after 6 s | Built | core/agent/agent.dart:28; app/features/memory/ask_screen.dart:325-338 | |
| US-73 | "What do I owe this week?" | Built | core/agent/tools.dart:109 | ctest/agent/agent_test.dart:158 |
| US-74 | Draft Task, event, WhatsApp or SMS card | Built | core/agent/tools.dart:125-130; core/agent/drafts.dart | |
| US-75 | Confirm re-checks recipient and content | Built | core/agent/drafts.dart:117-144; app/data/core_ask_backend.dart:53 | ctest/agent/agent_test.dart:583 |
| US-76 | Offline keyword results labelled | Built | app/features/memory/ask_screen.dart:478, 679 | ctest/retrieval/search_test.dart:198 |
| US-77 | Ask by voice, hear the answer | Built | app/platform/voice_ask.dart:32-128; app/features/memory/ask_controller.dart:155 | atest/voice_ask_test.dart |
| US-78 | Quotes from the original transcript | Built | core/ingest/commit.dart:301-313 | |

### Proof clips

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-79 | Make a Proof clip | Built | app/features/calls/call_detail_screen.dart:346-387; app/platform/audio_clip.dart:20-49; kt/audio/AudioClipper.kt | |
| US-80 | Making a clip pins it and its Call; unpin later | Built | app/features/calls/call_detail_screen.dart:92-111, 1163-1168 | FINAL_PLAN says the clip is pinned; SPEC and the glossary say the clip and its Call. Code pins both, so it meets FINAL_PLAN and SPEC. ctest/memory/lifecycle_test.dart:367, 403 |
| US-81 | Share a Proof clip | Built | app/features/calls/call_detail_screen.dart:1171-1185 | |

### Promises, widget and digests

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-82 | Promises screen: You owe / Owed to you | Built | app/features/promises/promises_screen.dart:66-67 | |
| US-83 | Home-screen widget | Built | kt/widget/PromisesWidgetProvider.kt:15-48; app/platform/adapters/widget_refresher.dart:19-20 | Widget clip not recorded |
| US-84 | Possible clash warning | Built | app/features/promises/promises_screen.dart:20, 50-78 | |
| US-85 | 8 pm daily digest | Built | app/guard/daily_digest_job.dart:1-30; app/guard/background_jobs.dart:76 | Rides on a 15-minute WorkManager watch, so it can post up to ~15 min late. ctest/memory/daily_digest_test.dart |
| US-86 | Missed calls ranked by what is pending | Built | core/memory/missed_triage.dart:110; app/features/calls/calls_screen.dart:430 | |

### People, privacy and retention

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-87 | Person profile page | Built | app/features/memory/person_screen.dart:103-135 | |
| US-88 | Edit name or role; edits outrank inferred | Built | app/features/memory/person_screen.dart:42, 156-163; core/memory/people.dart:163-168 | |
| US-89 | Mark as Private later | Built | app/features/memory/person_screen.dart:50, 279; core/memory/lifecycle.dart:129 | |
| US-90 | Delete erases everything, no late resurrection | Built | core/memory/lifecycle.dart:131-180 | ctest/memory/lifecycle_test.dart:192-328 |
| US-91 | Told about dialer copies, button to open folder | Built | app/features/memory/person_screen.dart:231-238; app/features/onboarding/onboarding_screen.dart:482-490 | |
| US-92 | Audio deleted after 30 days unless pinned | Built | core/memory/lifecycle.dart:190-215; app/guard/background_jobs.dart:32 | ctest/memory/lifecycle_test.dart:340 |
| US-93 | Encrypted Memory, Keystore key, backup off | Built | app/platform/adapters/secret_store.dart:8-18; app/android/app/src/main/AndroidManifest.xml:52 | ctest/database_test.dart:8 |
| US-94 | On-phone AI screen | Built | app/features/settings/on_phone_ai_screen.dart:94-98 | |
| US-95 | "This was a mistake" | Built | app/features/calls/call_detail_screen.dart:763; app/features/debug/debug_screen.dart:288-308 | No CSV export (FINAL_PLAN 6.5); marked Calls are listed in Debug |

### Team, demo and judging

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| US-96 | Hidden Debug screen | Built | app/features/debug/debug_screen.dart:20, 152-266; app/features/settings/settings_screen.dart:268 | Histograms, overrides, job queue, seed Memory, Replay call, vector index |
| US-97 | Per-model thresholds, Debug override | Built | core/trust/policy.dart:13-87; app/guard/guard_brain_binding.dart:134-147 | |
| US-98 | "Sample" and "REPLAY" labels | Built | app/ui/common.dart:95-106; core/brain/replay.dart:21 | |
| US-99 | Agent steps under one log tag | Partial | core/dto/dtos.dart:385; core/agent/agent.dart:189; app/platform/dev_log.dart:16-30 | Release builds write the CallSathiAgent lines only to the local log file and `dart:developer`, which does not reach logcat. Debug builds print `[CallSathiAgent]` under logcat tag `flutter`. Unsure how HackTracker reads it |
| US-100 | Model loaded ring to 30 s after; idle CPU near zero | Partial | core/brain/model_lifecycle.dart:73; core/brain/brain.dart:169-187; app/guard/guard_service.dart:65 | Model load/unload is built. But the brain ticks every 200 ms even with no call, the Guard holds a wake lock (`allowWakeLock: true`, FINAL_PLAN 10 says no wake locks), and idle CPU was never measured |

## Implementation decisions

### Platform and process model

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-P-1 | Flutter, Android, dark, M3, Riverpod without codegen, go_router | Built | app/app.dart; app/router/router.dart; app/pubspec.yaml | |
| ID-P-2 | One small Kotlin module for call screening | Built | kt/screening/CallSathiScreeningService.kt | Kotlin now also covers SMS, call log, accessibility, widget, boot, vibration and clip cutting (plugins removed) |
| ID-P-3 | Kotlin fallback: AudioRecord mic capture | Missing | app/guard/mic_capture.dart:61-67 (TODO) | Only needed if the `record` plugin gives silence during a real call. Never tested on a phone, so unsure whether it is needed |
| ID-P-4 | Kotlin fallback: host VoiceGuard on QNN | Missing | none | Tied to the NPU attempt (ID-V-4) |
| ID-P-5 | Kotlin fallback: Proof clip with MediaExtractor/MediaMuxer | Built | kt/audio/AudioClipper.kt; app/platform/audio_clip.dart:20-49 | |
| ID-P-6 | Guard engine owns session, ring, fusion, jobs, ingestion writes | Built | app/guard/guard_task_handler.dart:33-56; app/guard/guard_brain_binding.dart:30-104 | |
| ID-P-7 | App engine: screens, Ask, User edits only | Built | app/guard/guard_brain.dart:302-323 | Retention runs in the Guard; WorkManager also sweeps and drains when the Guard is off (FINAL_PLAN 2.4) |
| ID-P-8 | Overlay engine stateless, no DB, no PCM | Built | app/overlay/overlay_entry.dart; app/overlay/overlay_bus.dart | No DB imports in overlay code |
| ID-P-9 | SQLite WAL, 3 s busy timeout, one connection per engine | Built | core/memory/database.dart:150-153 | |
| ID-P-10 | Brain to overlay at 5 Hz or less over an isolate port | Built | core/brain/overlay_throttle.dart:16; app/overlay/overlay_bus.dart:76-80 | shareData fallback too |
| ID-P-11 | App to brain over foreground-task messaging | Built | app/guard/guard_service.dart (send); app/guard/guard_task_handler.dart:89-102 | |
| ID-P-12 | Guard started only from the UI | Built | app/guard/guard_service.dart:61-64, 105; app/features/shell.dart:30-44 | autoRunOnBoot and auto-restart off |
| ID-P-13 | Frozen DTOs incl. TrustState shape | Built | core/dto/dtos.dart; core/dto/enums.dart | |

### Call pipeline

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-C-1 | Screening allows at once, passes e164/direction/ts | Built | kt/screening/CallSathiScreeningService.kt:14-33 | |
| ID-C-2 | Phone-state events as second trigger and fallback | Built | app/guard/call_detector.dart:13-19 | |
| ID-C-3 | Private gate first: HMAC-SHA256 with Keystore key | Built | core/memory/private_gate.dart:25-35; core/brain/brain.dart:277 | |
| ID-C-4 | Brief: one indexed lookup, no model call | Built | core/memory/people.dart:272-281 | |
| ID-C-5 | 16 kHz mono PCM16, voiceRecognition source | Built | app/guard/mic_capture.dart:29-44 | |
| ID-C-6 | Accessibility service exemption for capture | Built | kt/a11y/CallMicService.kt:16-19 | Own service replaces flutter_accessibility_service. Not verified on a real phone |
| ID-C-7 | 8 s RAM ring plus temporary WAV | Built | core/trust/audio.dart:16, 44-48; core/brain/live.dart:72-81 | |
| ID-C-8 | Speaker state read, never set | Built | app/guard/speaker_watch.dart | |
| ID-C-9 | 64,600-sample windows and quality gates | Built | core/trust/audio.dart:13-34, 176-183 | ctest/trust/voice_test.dart |
| ID-C-10 | Window cadence and stride rules | Built | core/trust/voiceguard_runner.dart:15-46, 174-224 | |
| ID-C-11 | Sarvam live stream params and when it runs | Built | core/trust/sarvam_realtime.dart:4-10, 90-110; core/brain/live.dart:145 | |
| ID-C-12 | Keyterms up to 50 | Built | core/ingest/profile.dart:45-54 | |
| ID-C-13 | Finals feed buffer, lexicon, chips, check; reconnect 1/2/4 s | Built | core/brain/live.dart:170-187; core/trust/sarvam_realtime.dart:36, 191 | |
| ID-C-14 | Hang-up steps; unload VoiceGuard after 30 s | Built | core/brain/after_call.dart:9-60; core/brain/model_lifecycle.dart:73 | |
| ID-C-15 | Recording poll at 2/5/15/45 s with accept rules | Built | core/ingest/recording_match.dart:15-95 | |
| ID-C-16 | Fallbacks: SAF pick, live capture, metadata-only | Built | app/platform/adapters/recording_source.dart:9-19; core/ingest/pipeline.dart:474-489 | |
| ID-C-17 | Durable job chain | Built | core/memory/jobs.dart; core/ingest/pipeline.dart | |
| ID-C-18 | Retries 30 s, 2 min, 10 min, then on connectivity | Built | core/memory/jobs.dart:41; core/brain/brain.dart:128-131 | |
| ID-C-19 | Stored STT job id polled, never resubmitted | Built | core/ingest/pipeline.dart:551-603 | |
| ID-C-20 | WorkManager drains the queue if the Guard is killed | Built | app/guard/background_jobs.dart:83-93 | |
| ID-C-21 | Call-log watermark, never backward | Built | core/brain/after_call.dart:127-150; core/ingest/missed_calls.dart | |

### Trust check

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-T-1 | Pre-processing: RMS 0.1, gain cap 5x, repeat-pad | Built | core/trust/audio.dart:36-40, 277-290 | |
| ID-T-2 | p = sigmoid(logit - c) | Built | core/trust/policy.dart:21; core/trust/voice_state.dart:99 | |
| ID-T-3 | Seed thresholds 0.50 / 0.80 | Built | core/trust/policy.dart:13 | |
| ID-T-4 | Thresholds fitted on own loudspeaker recordings | Partial | core/trust/policy.dart:50-87; app/features/debug/debug_screen.dart:152-172 | Mechanism and Debug override exist; only seed values ship, no fitted policy in the repo |
| ID-T-5 | Voice state table (unknown/ai/unsure/human) | Built | core/trust/voice_state.dart:61-124 | |
| ID-T-6 | Meter is display only; no jitter/prosody reasons | Built | core/trust/voice_state.dart:67-72 | |
| ID-T-7 | Tier 1 lexicon, 5 languages, strong/weak | Built | core/trust/lexicon.dart:13-23, 102-133, 397 | ctest/trust/lexicon_test.dart |
| ID-T-8 | Tier 2 GLM 5.3 Flash, 60 s, output contract | Built | core/trust/confirm.dart:76-149 | ctest/trust/confirm_test.dart |
| ID-T-9 | Tier 2 on strong hit, plus every 20 s on Unsaved calls | Built | core/trust/session.dart:131, 452-460; app/guard/guard_brain_binding.dart:128 | ctest/trust/periodic_test.dart |
| ID-T-10 | 4 s timeout fallback | Built | core/trust/session.dart:445, 629-642 | |
| ID-T-11 | Fusion table | Built | core/trust/fusion.dart:139-191 | ctest/trust/fusion_test.dart |
| ID-T-12 | Level only rises; two ways down | Built | core/trust/session.dart:560-582, 667-672, 726-746 | |
| ID-T-13 | Saved-contact and offline caps | Built | core/trust/fusion.dart:123; core/trust/session.dart:755-758 | |
| ID-T-14 | AASIST-L ai never counts toward Likely scam | Built | core/trust/fusion.dart:99-100, 148 | |
| ID-T-15 | Liveness challenge rules | Built | core/trust/liveness.dart:9-45, 106-200 | ctest/trust/liveness_test.dart |
| ID-T-16 | Manual liveness for Saved contacts | Built | core/trust/liveness.dart:228; app/ui/overlay/overlay_widgets.dart:880-884 | |
| ID-T-17 | OTP shield detection, conditions, vibration, no storage | Built | core/trust/otp_shield.dart:90-148; app/platform/adapters/buzzer.dart:15 | |
| ID-T-18 | Emergency alert: once, after 5 s, no cancel | Built | core/trust/emergency.dart:37-97; core/brain/store.dart:80-89 | Requires tier-2 attribution (FINAL_PLAN 12) |
| ID-T-19 | Post-call VoiceGuard pass | Deferred by decision | none | G10 in earlier reviews; SPEC Out of Scope unless a decode plugin works |

### Memory store

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-M-1 | One encrypted SQLite file with FTS5 and vec0 | Built | app/pubspec.yaml (hooks: sqlite3mc); core/memory/schema.dart:140; app/platform/storage.dart:35-50 | libsqlite_vec.so in jniLibs/arm64-v8a |
| ID-M-2 | Startup checks: cipher version and FTS5 | Built | core/memory/database.dart:63, 135-145 | |
| ID-M-3 | Key in Keystore, secure delete, FKs, backup off | Built | app/platform/adapters/secret_store.dart:8-18; core/memory/database.dart:152-153; app/android/app/src/main/AndroidManifest.xml:52 | |
| ID-M-4 | Entities and key fields | Built | core/memory/schema.dart | |
| ID-M-5 | BLOB vectors are the truth; vec0 is a rebuilt index | Built | core/memory/schema.dart:10-13; core/retrieval/choose_index.dart:69 | |
| ID-M-6 | Cascades, AFTER DELETE triggers, indexes | Built | core/memory/schema.dart:106, 178, 250, 258-266 | ctest/database_test.dart:29 |
| ID-M-7 | One-transaction commit with ingest_rev check | Built | core/ingest/commit.dart:1-31 | |
| ID-M-8 | Schema migrations via user_version | Built | core/memory/database.dart:157-167 | ctest/memory/migration_upgrade_test.dart |
| ID-M-9 | Processing version and reprocess jobs | Built | core/ingest/pipeline.dart:245-283 | |
| ID-M-10 | Retention daily and on app open | Built | core/memory/lifecycle.dart:190-215; app/guard/background_jobs.dart:32-54; app/features/shell.dart:55 | |
| ID-M-11 | Delete a Person in 5 steps | Built | core/memory/lifecycle.dart:131-180 | |
| ID-M-12 | VectorIndex port, two adapters, auto choice, Debug shows it | Built | core/retrieval/choose_index.dart:14-69; app/features/debug/debug_screen.dart:218 | |
| ID-M-13 | BlobScanIndex candidate reads, cache, Isolate above 10k | Built | core/retrieval/blob_scan_index.dart:104-108, 342-350 | ctest/retrieval/vector_index_contract_test.dart:178 (20k) |
| ID-M-14 | SQLCipher fallback | Built | core/memory/database.dart:43, 135-138 | Code accepts SQLCipher; switching needs `source: sqlcipher` in pubspec hooks |
| ID-M-15 | FTS5 missing: LIKE search plus vectors | Missing | core/memory/database.dart:63 | The database refuses to open instead of falling back |

### Ingestion

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-I-1 | Sarvam Batch for Calls with audio and 10 s of talk | Built | core/ingest/stt.dart:94-160; core/ingest/pipeline.dart:34 | ctest/ingest/stt_test.dart |
| ID-I-2 | Each diarized entry becomes a turn | Built | core/ingest/stt.dart:46 | |
| ID-I-3 | Chunking rules | Built | core/ingest/chunker.dart:26-67 | ctest/ingest/chunker_test.dart |
| ID-I-4 | Digest with JSON schema and the output contract | Built | core/ingest/digest.dart:178-245, 516-535 | |
| ID-I-5 | Validation, one retry, "Needs reprocessing" | Built | core/ingest/digest.dart:314, 504-535; core/ingest/commit.dart:171-187 | ctest/ingest/digest_test.dart |
| ID-I-6 | Honesty rules (rewrite, quotes, 0.7, 0.6, paise, dates) | Built | core/ingest/commit.dart:22; core/ingest/digest.dart:237-279 | |
| ID-I-7 | Person merge | Built | core/memory/people.dart:55-168 | |
| ID-I-8 | Profile text and brief rebuilt after ingest | Built | core/memory/people.dart:172-260 | |
| ID-I-9 | Qwen3 Embedding 8B, 768-d, one request per Call | Built | core/llm/fireworks.dart:31-110 | |
| ID-I-10 | Never mix embedding models | Built | core/llm/fireworks.dart:68; core/ingest/pipeline.dart:259-283 | |
| ID-I-11 | FTS rows in the digest transaction | Built | core/ingest/commit.dart:301-313 | |

### Agentic RAG

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-A-1 | DeepSeek V4.1 Flash, temperature 0.2, tool calling | Built | core/agent/agent.dart:1-29, 121; core/llm/fireworks.dart:25 | Hand-written loop (ADR-0009) |
| ID-A-2 | 4 rounds, 8 s, cards and Retry at 6 s | Built | core/agent/agent.dart:27-29 | ctest/agent/agent_test.dart:309-337 |
| ID-A-3 | History rule | Built | core/agent/agent.dart:277 | ctest/agent/agent_test.dart:210 |
| ID-A-4 | Tool results are data | Built | core/agent/tools.dart | ctest/agent/agent_test.dart:251 |
| ID-A-5 | The nine tools | Built | core/agent/tools.dart:82-130 | |
| ID-A-6 | Draft-only actions; calendar intent, wa.me, sms link | Built | core/agent/drafts.dart:144; app/platform/android_platform_api.dart:448-465 | |
| ID-A-7 | Hybrid retrieval (filters, BM25, KNN, RRF, boosts) | Built | core/retrieval/call_search.dart:1-187 | ctest/retrieval/search_test.dart:53-185 |
| ID-A-8 | Citation guardrails | Built | core/agent/guardrails.dart:1-263 | |
| ID-A-9 | Fast path | Built | core/retrieval/call_search.dart:83-126; app/data/core_ask_backend.dart:14 | |
| ID-A-10 | Latency targets (p50/p95) | Partial | packages/callsathi_core/tool/bench/*.dart | Budgets are in code and laptop benches exist; no p50/p95 measured on a phone |
| ID-A-11 | AgentStep events, trace, one log tag | Built | core/dto/dtos.dart:385; core/agent/agent.dart:101, 189 | See US-99 for the logcat gap |

### VoiceGuard runtime

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-V-1 | flutter_onnxruntime, session from file path, loaded ring to 30 s after | Built | app/platform/adapters/voiceguard_engine.dart:11, 70-76; core/brain/model_lifecycle.dart:73 | 4 threads |
| ID-V-2 | Round 2: XLS-R int8 on CPU | Built | app/platform/adapters/model_switch.dart; app/platform/model_files.dart | The model reaches the phone only by adb push until ID-V-5 is switched on |
| ID-V-3 | Bundled AASIST-L fallback (download wait or over 4 s) | Built | app/platform/adapters/model_switch.dart:2-5, 82-83; app/pubspec.yaml (assets) | atest/model_switch_test.dart |
| ID-V-4 | Final target: FP16 on QNN HTP, QDQ second, 3-hour stop | Missing | app/platform/adapters/voiceguard_engine.dart:13-27 | Provider list is a dart-define, but no QNN AAR in app/android/app/build.gradle.kts and no fixed-shape export in the repo |
| ID-V-5 | Shared APK downloads the model with SHA-256 | Partial | app/platform/model_download.dart:8-71 | Off until the model is hosted (XLSR_URL and XLSR_SHA256 unset). Wi-Fi only by default, with "Use mobile data". atest/model_download_test.dart |

### Frontend

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-F-1 | Bottom nav Calls, Memory, Promises; Settings gear | Built | app/features/shell.dart:97-114 | |
| ID-F-2 | Routes incl. hidden debug | Built | app/router/router.dart:20-33 | |
| ID-F-3 | Call detail contents | Built | app/features/calls/call_detail_screen.dart:162-1278 | |
| ID-F-4 | Collapsed draggable pill | Built | app/platform/adapters/overlay_sink.dart:142-148; app/ui/overlay/overlay_widgets.dart | atest/screenshots/goldens/overlay_pill_*.png |
| ID-F-5 | Expanded overlay contents | Built | app/ui/overlay/overlay_widgets.dart:211-493 | |
| ID-F-6 | Bars at 10 Hz in a repaint boundary | Built | app/ui/pixel_voice_bars.dart:9, 84, 119 | |
| ID-F-7 | No blur; ink surface instead | Built | app/ui/overlay/overlay_widgets.dart:6-8, 47 | 98% opaque, the User's choice (SPEC says 92%) |
| ID-F-8 | Accessibility overlay fallback if OEM hides the overlay | Missing | none | No TYPE_ACCESSIBILITY_OVERLAY code; CallMicService.kt is empty apart from the mic exemption |
| ID-F-9 | Widget: counts, next 3, refresh after ingest and midnight, deep link | Built | kt/widget/PromisesWidgetProvider.kt:15-48; app/platform/adapters/widget_refresher.dart:19-20 | |
| ID-F-10 | BRAND theme (colours, fonts, radius, scale) | Built | app/theme/tokens.dart:8-90; app/theme/theme.dart | |

### Keys and services

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-K-1 | LlmClient port, OpenAI-compatible Fireworks adapter | Built | core/ports/ports.dart:109; core/llm/fireworks.dart | No LangChain, per ADR-0009 |
| ID-K-2 | Gemini fallback adapter | Deferred by decision | none | |
| ID-K-3 | Separate quota-capped keys at build time | Built | app/data/api_keys.dart:12-13 | Unsure whether keys were ever committed (no git check) |
| ID-K-4 | No crash reporting or remote config | Built | app/pubspec.yaml | |
| ID-K-5 | Qualcomm AI Hub at build time only | Not code | none | No export artefacts in this repo |
| ID-K-6 | Stateless key-proxy Worker | Deferred by decision | none | SPEC "Later" and Out of Scope |

### Cost envelope

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| ID-$-1 | Per-call and per-day cost figures | Not code | docs only | |

## Testing decisions

| ID | Feature | Status | Evidence | Note |
|---|---|---|---|---|
| TD-1 | Test behaviour through public seams | Built | ctest/, atest/ | |
| TD-2 | Deterministic offline fakes | Built | core/testing/fakes.dart, brain_fakes.dart, ask_fakes.dart, memory_fakes.dart, trust_fakes.dart | |
| TD-3 | Truth rules encoded as tests | Built | ctest/trust/fusion_test.dart; ctest/agent/agent_test.dart; ctest/ingest/digest_test.dart | |
| TD-4 | Brain seam: scripted call, same path as Replay | Built | ctest/brain/script.dart; core/brain/replay.dart:21 | ctest/brain/*_test.dart |
| TD-5 | Memory query seam on a seeded encrypted DB | Partial | ctest/agent/agent_test.dart:23; ctest/retrieval/search_test.dart:45 | Uses `MemoryDatabase.inMemory()`, not an encrypted file. Encryption is tested on its own in ctest/database_test.dart:8 |
| TD-6 | VectorIndex contract on both adapters | Built | ctest/retrieval/vector_index_contract_test.dart:41-167 | The sqlite-vec half skips if the laptop .so is missing |
| TD-7 | Dec 16 on-device spike checklist with results | Not code | packages/callsathi_core/tool/vec_spike.dart | Only the laptop vector spike exists; no recorded phone results |
| TD-8 | VoiceGuard timing and calibration on the 20 + 20 set | Not code | none | No calibration data or results in the repo |
| TD-9 | Fusion: every row, both ways down, caps, AASIST-L, liveness | Built | ctest/trust/fusion_test.dart; ctest/trust/attribution_test.dart; ctest/trust/liveness_test.dart | |
| TD-10 | Voice state k-of-n and quality gates | Built | ctest/trust/voice_test.dart | |
| TD-11 | Lexicon in 5 languages, word vs substring matching | Built | ctest/trust/lexicon_test.dart | |
| TD-12 | OTP shield fire and no-fire, delivery, 120 s | Built | ctest/trust/otp_test.dart; ctest/trust/sms_signal_test.dart | |
| TD-13 | Emergency alert: Likely scam 5 s, once, no resend | Built | ctest/trust/emergency_test.dart | |
| TD-14 | Private gate for live and missed calls | Built | ctest/brain/guard_test.dart; ctest/ingest/missed_calls_test.dart; ctest/memory/private_gate_test.dart | |
| TD-15 | Ingestion rules | Built | ctest/ingest/pipeline_test.dart; ctest/ingest/chunker_test.dart; ctest/ingest/digest_test.dart | |
| TD-16 | Deletion mid-ingest leaves nothing | Built | ctest/memory/lifecycle_test.dart:192-328 | |
| TD-17 | Retention and Proof-clip pinning | Built | ctest/memory/lifecycle_test.dart:340-403 | |
| TD-18 | Retrieval: RRF, boosts, filters, fast path, offline | Built | ctest/retrieval/search_test.dart:53-261 | |
| TD-19 | Agent guardrails and budgets | Built | ctest/agent/agent_test.dart:210-624 | |
| TD-20 | Migrations upgrade populated databases | Built | ctest/memory/migration_upgrade_test.dart:64-106 | |
| TD-21 | Smoke-script outputs become recorded fixtures for the fakes | Missing | none | Fakes are hand-scripted; no recorded Sarvam or Fireworks fixture files |

## Counts

| Group | Built | Partial | Missing | Not code | Deferred | Total |
|---|---:|---:|---:|---:|---:|---:|
| User stories | 98 | 2 | 0 | 0 | 0 | 100 |
| Implementation decisions | 99 | 3 | 5 | 2 | 3 | 112 |
| Testing decisions | 17 | 1 | 1 | 2 | 0 | 21 |
| **Overall** | **214** | **6** | **6** | **4** | **3** | **233** |
