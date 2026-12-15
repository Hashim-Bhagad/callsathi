# CallSathi: agreed features and how many are built

Dec 15, 2026. This merges two audits; each lists every agreed item with code evidence:
- `audit/spec_status.md` covers `docs/SPEC.md`: 100 user stories, 112 implementation decisions and 21 testing decisions.
- `audit/plan_status.md` covers `docs/planning/FINAL_PLAN.md`, ADR-0001 to ADR-0009 and `docs/planning/DECISION_LOG.md`.

"Built" means the code exists, is wired into the app and is tested off-device. It does not mean it was checked on a real phone. The demo ran on an emulator against a local mock cloud.

## Counts after today's fixes

| Source | Built | Partial | Missing | Not code | Deferred by decision | Changed by decision | Total |
|---|---:|---:|---:|---:|---:|---:|---:|
| SPEC: user stories | 100 | 0 | 0 | 0 | 0 | 0 | 100 |
| SPEC: implementation decisions | 103 | 4 | 0 | 2 | 3 | 0 | 112 |
| SPEC: testing decisions | 19 | 0 | 0 | 2 | 0 | 0 | 21 |
| FINAL_PLAN | 147 | 1 | 0 | 13 | 6 | 4 | 171 |
| ADRs | 17 | 0 | 0 | 2 | 3 | 1 | 23 |
| Decision log | 53 | 1 | 0 | 10 | 1 | 12 | 77 |

**SPEC: 222 of 233 built (95%).** Every one of the 100 user stories is built.
**Plan, ADRs and decision log: 217 of 271 built (80%).** 52 of the 271 are not code, deferred or changed by decision. Of the other 219, 217 are built (99%) and 2 are partial: the NPU, measured but not yet in the app. None is missing.

The audits found these before today's fixes:
- SPEC: 214 built, 6 partial, 6 missing.
- Plan, ADRs and decision log: 206 built, 8 partial, 5 missing.

Some items appear in more than one source: NPU export, model download, AES-GCM audio and the logcat tag.

## Fixed today, after the audits

| Item | What changed |
|---|---|
| US-99, FP-5.1-5: agent steps on logcat under `CallSathiAgent` | `app/lib/platform/android_logcat.dart` writes info, warn and error lines straight to liblog under their own tag, in every build mode and every engine. Digit runs are masked. Test: `app/test/android_logcat_test.dart`. |
| US-100, FP-10-5: idle CPU near zero, no wake locks | The brain ticks at 1 Hz when idle and 5 Hz during a call (`core/brain/brain.dart`). The Guard has `allowWakeLock: false`. Test: `ctest/brain/idle_tick_test.dart`. It has not been measured on a phone yet. |
| FP-6.5-4: "This was a mistake" feeds the next fit through a CSV | Debug, then "Export all trust checks (CSV)". Each real Call's trust rows carry its mistake mark, keeping only numbers and flags with no text (`MemoryRepo.calibrationCsv`). Test: `app/test/data_test.dart`. |
| FP-10-3: Sample Memory through the real embedding path | Debug's "Seed sample Memory" uses Fireworks embeddings when there is a key, so Ask's vector search matches these rows. |
| ADR-0008-c: 12-month window above 20,000 Passages | `BlobScanIndex.fullScanMax`. The count reruns only when the vectors change. Candidate scans are never capped. Test: `ctest/retrieval/blob_scan_window_test.dart`. |
| ID-V-5, FP-8-10, DL-16: shared APK downloads the int8 model with SHA-256 | You approved the upload. The int8 file is now on Hugging Face (Hashim-Bhagad/voiceguard-xlsr-aasist-indic, commit ad9f1a07, 356,479,443 bytes). Its SHA-256 matches the local file. The URL and hash are now build defaults. Ranged resume works through Hugging Face's CDN redirect. A real download on a phone is still to be seen. |
| Accessibility checks (new; not in the audits) | `app/test/accessibility_test.dart` runs Android's 48 dp tap-target, labelled-button and text-contrast checks. It covers every main screen, onboarding, and the live call overlay (pill, card, and card with pitch and Quick answer). It found 40 dp touch areas on the Calls and Promises filters and on the call-link chips (Person, Promises, Ask): compact density had shrunk them. Fixed by using standard density. Labels and contrast already passed everywhere. 4 goldens updated and checked by eye. A second check runs every screen at 200% text, Android's largest font size, and scrolls each one through. It found 15 places where content spilled off the right edge: the small tags such as SAMPLE beside wide buttons, and the call detail's Transcript switch. Tags now end in "..." when they run out of room, and the switch moves under its heading. Onboarding and the overlay already fit. |
| Audio vault review (Kiro, read-only) and fixes | No flaw found in the encryption itself: nonces, record binding, truncation and splicing are all handled. Four recovery gaps are fixed. (1) A lost audio key with sealed files on disk: a new key keeps recording working, and Settings now says how many old recordings are locked and offers to delete them. (2) A damaged file now fails its transcription for good instead of retrying forever. (3) Plaintext left by a killed process is now swept by the first vault use in any engine, not only at the next UI start. Scratch folders are named by PID plus process start time, so a reused PID cannot hide them. (4) Each import or clip writes its own `.part` file, so one left by a crash cannot block a retry. Erasing a call now also removes its share copy, not only for Proof clips. Playback now says whether audio is damaged, deleted or out of space. 7 new tests. Left as is: a Keystore error still stops startup on purpose, so Memory is never opened with a new key. |
| ID-M-15: LIKE search when FTS5 is missing (you approved the frozen-file edit) | Built by Neon. Without FTS5, `database.dart` creates the three `*_fts` tables as plain tables. All seven keyword searches move to a ranked LIKE search: five in the core and two in `memory_repo.dart`. A file made with FTS5 still fails clearly if FTS5 later goes missing. The search and pitch tests run on both paths. |
| FP-3-8, DL-56: AES-256-GCM for audio and Proof clips at rest (you approved) | Built by Astra in `app/lib/platform/audio_vault.dart`. Dialer copies, live captures and Proof clips are encrypted in 64 KiB records, each authenticated with its position. The key lives in Keystore-backed secure storage. Files are decrypted to a temporary copy only for playback, cutting, sharing and the Sarvam upload, and only after every record checks out. Old plain files still play, and the dialer's own file is never touched. New packages: `cryptography` and `cryptography_flutter`. 14 tests. |
| TD-21: recorded Sarvam and Fireworks fixtures (you approved) | Built by Kiro. 12 real API calls on synthetic inputs, saved under `ctest/fixtures/recorded/` and replayed through the real adapters (10 tests). No key appears in any file. **It found a real bug:** GLM-5.3 Flash spent its whole token budget thinking, so the Live check's second stage never answered on a real call. On a phone, every check would have fallen back after 4 s, with no Emergency SMS. Fixed in `trust/confirm.dart` with low reasoning effort and room for 1,500 tokens: correct JSON in 1.9 s. |
| ADR-0004-d: record which native fallbacks were used | Done: a Dec 15 amendment in `docs/adr/0004-flutter.md` lists each Kotlin piece and why it exists. It also says no record shows the trimming plugin was tried first. |
| FP-2.4-2: heavy JSON off the Guard isolate through `Isolate.run` | `core/llm/off_thread.dart`, without touching the frozen `fireworks.dart`. Embedding batches of 8 or more texts run in a short-lived isolate with a fresh client. A long Call's vectors are close to 1 MB of JSON. Single queries (Ask, Quick answer, Pitch) stay on the warm connection. Sarvam transcripts of 64 KiB or more are decoded off-thread too. Errors keep their status and retry flag. 7 tests. |
| ID-P-3: Kotlin `AudioRecord` mic fallback, off by default | Built by Astra. `audio/MicBridge.kt` (112 lines) streams 16 kHz mono PCM16 in 50 ms frames and leaves audio effects, routing and focus alone. The `record` plugin stays the default. Settings, long-press the version line, then Debug, "Use Android AudioRecord": it applies from the next call without restarting the Guard. Debug shows the mic in use and the one the next call will use. It is written ahead of the phone test, so both paths can be tried on one phone. 35 tests across 4 files. |
| ID-F-8: accessibility overlay fallback, off by default (you approved) | Built by Astra. CallSathi's own accessibility service can draw the call overlay in a `TYPE_ACCESSIBILITY_OVERLAY` window. That window type sits above the dialer even if OriginOS hides normal overlays. The window runs the same overlay UI in its own engine: the pill, the card, pitch, Quick answer and the OTP shield, at 98% opacity, with dragging and expanding. Turn it on in Debug, "Use accessibility overlay". It applies from the next call. Debug shows the overlay in use, the next call's choice, and whether the accessibility service is off. If the service is off, the normal overlay is used and one warning is logged. The service still reads no screen content and takes no actions. 9 new tests; the smoke, accessibility and golden tests pass with no golden changed. |
| R8 keep rule for ONNX Runtime (new; not in the audits) | Release builds shrink code with R8, and ONNX Runtime looks up its Java classes from native code, so R8 would strip them and VoiceGuard would crash at load. Neither the ORT library nor `flutter_onnxruntime` ships a keep rule. Added `app/android/app/proguard-rules.pro`, per ORT's docs. The other plugins were checked and need none. Profile builds are not shrunk, so the demo APK was never affected. |
| FP-6.5: the threshold fit as one command (new tool) | `packages/callsathi_core/tool/fit_thresholds.dart` reads the Debug CSV export and a labels file (`12-31,genuine`, `32-51,clone`). It follows section 6.5: it holds out a quarter of the whole calls of each label, sets T_hi where at most 1% of genuine windows reach it and T_lo at 5%, and rounds both up to the Debug slider's 0.01 steps. XLS-R and AASIST-L are fitted apart. It then replays the held-out calls through the app's own k-of-n rules and reports false Be careful, the voice half of Likely scam, clones caught, time to detect, and VoiceGuard's p50 and p95 per window. It prints the exact values to set in Debug, "Threshold override". 16 tests, plus an app test that reads the app's real export. |
| Fireworks over `langchain_openai` (your choice) | Built by Kiro. Chat goes through `ChatOpenAI` and embeddings through `openai_dart`, the client underneath it. Callers and the ports did not change. A small transport wrapper keeps the old error mapping and stops the SDK's own retries, which would otherwise stretch the Live check past its 4 s budget. Checked against the real API (5 calls, synthetic text): the Live check's confirmation returns full JSON in 1.9 s; a two-round Ask with parallel tool calls answers; embeddings return 768 dimensions; and Fireworks enforces the token cap under its new name `max_completion_tokens`. The Ask, confirm and embedding fixtures were re-recorded with the new client. 21 new tests. |
| Ask history saved in encrypted Memory (your request) | Built by Kiro. Each Ask question and its guarded answer is saved in a new `ask_turn` table (migration `_v5`, appended) in the encrypted Memory file, with the cited passage and note ids and a SHA-256 prefix of each source instead of its text. No audio is saved. The newest 500 questions are kept. Ask reopens your last conversation if you used it in the last 10 minutes, and follow-ups keep working after a restart. "Past questions" in Ask lists older conversations, and Settings shows the count with "Clear Ask history". Deleting a Person or marking them Private deletes the saved answers about them. A review (Sol) found 8 problems, 1 of them critical: an answer that arrived after you marked a Person Private could still be saved. All 8 are fixed in PR #2, merged into `main` as `d5985c3`. Each saved answer now records which People its sources came from, a late answer is checked again before it is saved or shown, Sample questions can no longer reach the real Memory file, Note sources are matched by their text, and an answer hides any sentence whose source is gone. On GitHub CI, core passes 647 tests and app passes 308. |
| TD-5: Memory query seam on a seeded encrypted DB | The agent harness can open a SQLCipher file. A cited answer runs through the tools on it. The test also checks that the file is not plain SQLite and that a wrong key is refused (`ctest/agent/agent_test.dart`). |

## Still partial

| Item | What is missing | Needs |
|---|---|---|
| ID-T-4, FP-6.5-1: thresholds fitted on our own loudspeaker recordings | Everything up to the fit is built: the mechanism, the Debug override, the CSV export and now the fit tool. Only seed values ship until the Dec 17 calls are recorded. | Recordings on a phone |
| ID-V-4, ID-P-4, FP-8-8, DL-6: VoiceGuard on the NPU (QNN HTP) | Measured, not yet in the app. On Qualcomm AI Hub's hosted Snapdragon 8 Elite Extreme Gen 6, the iQOO 16's chip, the fixed-shape model compiled to FP16 runs all 1,265 of its layers on the NPU: 60 ms per 4 s window and 139 MB peak with the QAIRT 2.53 build, against 274 ms and 580 MB for the shipping int8 model on the same chip's CPU. On 27 windows (8 AI voices, 17 real people from FLEURS Hindi and LibriSpeech, noise, a tone) it marks all 8 AI voices at 0.8 or above and none of the 17 people at 0.5. It reads about 0.9 logit higher than the fp32 model, so it needs its own fitted thresholds. The iQOO 16's NPU (Hexagon v85) needs QNN 2.52 or newer, so the model was compiled again with QAIRT 2.53; its scores match the 2.51 build. The compiled model (644,726,784 bytes) is on Hugging Face, pinned by commit and SHA-256. Being built: the QNN runtime in the app, the model download and the Kotlin host. | A phone |
| ID-A-10: p50 and p95 latency | Budgets are in code and laptop benches exist. The fit tool reports VoiceGuard's p50 and p95 per window from the phone's CSV. Nothing is measured on a phone yet. | A phone |

**VoiceGuard int8 reads differently on x86.** On the phone chip's CPU, the int8 model stays close to the fp32 model (largest gap 0.13 in probability; 8 of 8 AI voices at 0.5 or above, 6 of 8 at 0.8). On x86 (Colab, and so the emulator) the same file reads much lower: 4 of 8 AI voices at 0.5, 1 of 8 at 0.8. Fit thresholds only on phone recordings, and do not judge VoiceGuard's accuracy from the emulator. The earlier "int8 catches 13 of 16 clones" figure may have been measured on x86.

## Still missing

| Item | Why it is not built | Needs |
|---|---|---|
| None | | |

## Deferred or changed by decision (not gaps)

- **Deferred:**
  - G10, the post-call VoiceGuard pass.
  - The Gemini fallback adapter.
  - The Cloudflare key proxy.
  - Export and backup.
  - Moving VoiceGuard to an FFI isolate, only if the plugin stalls.
  - The `sqlcipher` source fallback.
- **Changed:**
  - Gemini became Fireworks (ADR-0009).
  - Float32 BLOB scans became sqlite-vec with BLOBs as the source of truth (ADR-0008).
  - The overlay is 98% opaque instead of 92%, your choice today.
  - The accessibility plugin became our own small service, your choice today.
  - Incoming SMS uses our own receiver instead of `another_telephony`. That plugin delivered to the wrong engine. No ADR records this yet.
- **LangChain.dart:** by your choice today, `langchain_openai` is now the HTTP client for Fireworks, which ADR-0009 allows. LangChain's agents, chains, memory and vector stores are still not used, and neither is LangGraph. The agent loop, tools, retrieval and guardrails stay plain Dart.

## Needs a phone before the Final

- Mic capture during a real call, with the `record` plugin and then with the AudioRecord switch.
- The overlay over the OEM dialer, then the accessibility overlay switch if it is hidden.
- Finding the dialer's recordings.
- The home-screen widget.
- Notification grouping.
- Live check.
- Idle CPU (`dumpsys batterystats`).
- Latency.
- VoiceGuard calibration on the 20 + 20 loudspeaker set.
- The model download from Hugging Face over Wi-Fi, with resume.
- The audio vault: the Keystore-backed key, then playback, Proof clip sharing and the Sarvam upload from a decrypted temporary copy.
- The Live check's second stage against the real API on a phone, now that the token budget is fixed.

## Checks run after all of today's changes

GitHub CI on `main` after PR #2 (`d5985c3`): core analyze and 647 tests pass, app analyze and 308 tests pass. The local runs below came before that fix.

The second run went from 14:21 to 14:33. It covers the accessibility overlay (ID-F-8), the threshold fit tool and Fireworks over langchain_openai, and ran one check at a time, each in a memory cap. The first run, at 13:30 to 13:51, had 586 core tests, 283 app tests and the APKs `81e7bb3639e5694a` and `cea3b7f6a8fa8af9`.
- Core: `dart analyze` shows no issues. 623 tests pass.
- App: `flutter analyze` shows no issues. 293 tests pass.
- Profile APK, the build used for the demo: `app/build/app/outputs/flutter-apk/app-profile.apk`, 110,358,466 bytes, SHA-256 starting `be8274f275ad1e0f`.
- Release APK: `app/build/app/outputs/flutter-apk/app-release.apk`, 58,683,107 bytes, SHA-256 starting `116d62e7a19c429a`. R8 reported no missing classes. The R8 mapping notes below come from the first run's mapping; the keep rules have not changed since. The R8 mapping shows that ONNX Runtime's 67 classes, the JNI classes that `shared_preferences` calls by name, and the Android components in the manifest all keep their names. It is about half the size of the profile APK: shrunk code (3.5 MB of dex instead of about 30 MB) and the release engine. Both APKs are signed with the debug key, so either can be installed over the other.
- Not yet run on a phone: neither APK has been opened on a device since these changes. The plan's Dec 16 sqlite-vec spike asks for a release APK; this one is ready for it.

## Frozen files changed today, with your approval

- `packages/callsathi_core/lib/src/memory/database.dart`: the FTS5 fallback (Neon).
- `docs/adr/0004-flutter.md`: the Dec 15 amendment (me).
- `app/pubspec.yaml` and `pubspec.lock`: two packages removed, `cryptography` and `cryptography_flutter` added for the audio vault (Astra).
- `packages/callsathi_core/lib/src/llm/fireworks.dart`, `pubspec.yaml` and `pubspec.lock`: the `langchain_openai` client (Kiro).
- `packages/callsathi_core/lib/src/ports/ports.dart`: only the comment on `ChatResult.message` (you approved). The comment now says the adapter builds the message and keeps the role, content, tool calls and reasoning fields. The agent still appends it unchanged. Its code did not change.
- `packages/callsathi_core/lib/src/memory/schema.dart`: migration `_v5` appended for Ask history (your request). `_v1` to `_v4` are unchanged.
- Earlier sessions also changed `lib/src/testing/fakes.dart` and `lib/src/dto/live.dart`.

## Pitch mode (the "teleprompter")

Built: SPEC US-46 and FINAL_PLAN 2.2.
- **Setup.** Settings has a "Pitch mode" switch. Under Memory, then Notes, tick "Pitch Note" when writing a note.
- **During a call.** The call goes to Sarvam for live text. Each final segment is matched to the pitch Note sections: keywords first, vectors at most every 3 s. The overlay shows "FROM YOUR PITCH" with the best section's heading and text, plus "Quick answer" from Memory.
- **Tests.** The core test is `ctest/brain/pitch_test.dart`. The golden is `app/test/screenshots/goldens/overlay_card_quick_answer.png`.
- **Demo.** The demo video's second call shows Quick answer. Its Memory had no pitch Note, though, so the "FROM YOUR PITCH" card never appears on screen.

