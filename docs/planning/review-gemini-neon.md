# Review of CallSathi Plans (Gemini 4 Neon)

Review of `plan-gpt-sol.md` (GPT-6.2 Sol) and `plan-opus.md` (Claude Opus 5.5) against `plan-gemini-neon.md`, project sources (`BRIEF.md`, `BUILD_PLAN.md`, `IDEA.md`, `GLOSSARY.md`, `BRAND.md`, `HACKATHON.md`, ADRs `0001`–`0006`, VoiceGuard README/code), and live Dec 2026 docs.

---

## 1. Factual disagreements

1. **Gemini models and pricing (Dec 2026)**
   - **Plans:** Neon (`plan-gemini-neon.md:26–27, 203–205`) picks `gemini-2.5-flash` ($0.30/$2.50 per 1M), `gemini-2.5-flash-lite` (~$0.10/$0.40), and `gemini-embedding-001` ($0.15/1M). Sol (`plan-gpt-sol.md:125, 134`) picks `gemini-3.8-flash` ($0.75/$3.75 intro) and `gemini-embedding-2` ($0.20/1M). Opus (`plan-opus.md:35, 431–433`) picks `gemini-3.8-flash`, `gemini-3.5-flash-lite`, and `gemini-embedding-2`.
   - **Verdict:** **Sol and Opus are right.** Dec 2026 Google AI Studio docs (`https://aistudio.google.com/docs/pricing`, `https://aistudio.google.com/docs/models/gemini-3.8-flash`) confirm `gemini-3.8-flash` ($0.75/$3.75 intro through Dec 31, 2026; $1.50/$7.50 Jan 1, 2027), `gemini-3.5-flash-lite` ($0.30/$2.50), and `gemini-embedding-2` ($0.20/1M text). New projects face restrictions on older 2.5 variants, making Neon's defaults stale.

2. **Sarvam Saaras v4 WebSocket contract, timestamps, and pricing**
   - **WS contract:** Neon (`plan-gemini-neon.md:69, 201`) and Sol (`plan-gpt-sol.md:123`) use `wss://api.sarvam.ai/speech-to-text-realtime/ws`; Sol sends base64 JSON `audio_input` frames (`encoding=linear16`, `return_timestamps=true`), while Neon implies raw binary PCM16 frames. Opus (`plan-opus.md:5, 90–91, 429`) uses `wss://api.sarvam.ai/speech-to-text/ws`, `{audio:{data, sample_rate:"16000", encoding:"audio/wav"}}` (`input_audio_codec=pcm_s16le`), and claims *"Sarvam's WebSocket stream returns no diarization and no timestamps."*
   - **Verdict (WS):** **Sol is right.** Sarvam realtime docs (`https://docs.sarvam.ai/api/api-guides-tutorials/speech-to-text/realtime-streaming`) specify `wss://api.sarvam.ai/speech-to-text-realtime/ws`, JSON `{"event":"audio_input","audio":"<base64>"}` (~100 ms chunks), and `return_timestamps=true` on `transcript.final`. Opus mixed an older v3 WS schema with `saaras:v4` and wrongly claimed no WS timestamps; Neon missed the base64 JSON envelope. All three correctly note live WS has no diarization.
   - **Pricing:** Neon (`plan-gemini-neon.md:227–228`) uses ₹0.75/min diarized batch and ₹0.50/min live; Sol (`plan-gpt-sol.md:134`) and Opus (`plan-opus.md:237–238`) use **₹0.59/min** diarized batch and **₹0.49/min** live. **Sol and Opus are right**, matching `callsathi/docs/adr/0003-speech-to-text-via-sarvam-api.md:13` (₹0.49/min base) and `https://docs.sarvam.ai/api/getting-started/pricing` (₹0.59/min diarized).

3. **VoiceGuard int8 accuracy, size, quantization, and NPU compatibility**
   - **Accuracy & size:** `BRIEF.md:12` erroneously attaches `EER 2.97%` to `xlsr-aasist-indic-v0.1-int8.onnx` (356 MB). **Opus (`plan-opus.md:8`) and Neon (`plan-gemini-neon.md:213`) are right:** `voice-guard-hashim/README.md:92, 104, 198` proves 2.97% EER (0.996 ROC-AUC) is **fp32** on 3,733 clips; on the 332-clip comparison, int8 scored **5.42% EER vs 4.22% fp32**, caught **13/16 team clones vs 16/16**, and was no faster on CPU. At the dev threshold (`0.0539`, `metrics_test.json:6, 13`), **13.8% of genuine clips** were flagged. Size is `356,479,443` bytes = **356.5 MB decimal** (Sol/Opus) = **340.0 MiB** (`voice-guard-hashim/backend/models/xlsr-aasist-indic-v0.1-int8.json:12`, Neon).
   - **Quantization & NPU:** **Neon (`plan-gemini-neon.md:209`) and Opus (`plan-opus.md:9, 448`) are right.** `backend/models/xlsr-aasist-indic-v0.1-int8.json:13` states `"onnxruntime dynamic int8 (MatMul/Gemm weights); CNN feature encoder kept fp32"`, and inspecting the `.onnx` binary confirms `213 MatMulInteger`, `163 DynamicQuantizeLinear`, `0 DequantizeLinear`. Qualcomm QNN HTP requires static QDQ (or FP16) graphs and falls back to CPU on dynamic `MatMulInteger` (`https://onnxruntime.ai/docs/execution-providers/QNN-ExecutionProvider.html`). **Opus is right** that NNAPI is deprecated on Android 15+ and unusable for `MatMulInteger` (invalidating Neon's NNAPI fallback). Whether `flutter_onnxruntime`'s default Android AAR bundles `libQnnHtp.so` or needs `onnxruntime-android-qnn` Gradle override is **[unresolved]**.
   - **Explainability markers:** `voice-guard-hashim/backend/app/services/explainability.py:154–159, 214–219` proves `pitch_jitter` has AUC 0.06 (saturates at 4.0) and `prosody_flatness` AUC 0.51. Neon (`plan-gemini-neon.md:158`) explicitly drops them; Sol and Opus avoid `challenge.py:138`'s broken `jitter >= 0.35` gate without flagging why.

4. **Encrypted SQLite + vector search on Flutter Android**
   - **Plans:** Neon (`plan-gemini-neon.md:86`) claims `sqlite3_vec` lacks transparent Android DB encryption without manual NDK builds and picks `sqflite_sqlcipher` + Dart SIMD BLOBs. Sol (`plan-gpt-sol.md:58, 69`) uses `sqlite3` ^3 (`sqlite3mc` build hook) + BLOB dot-product (deferring `sqlite3_vec`). Opus (`plan-opus.md:130`) uses `sqlite3` ^3 (`sqlite3mc` hook) + `sqlite3_vec` (`vec0`) + FTS5.
   - **Verdict:** **Sol and Opus are right on `sqlite3mc`.** `package:sqlite3` ^3 natively supports `sqlite3mc` via Dart build hooks (`hooks.user_defines.sqlite3.source: sqlite3mc`, `https://pub.dev/documentation/sqlite3/latest/topics/hook-topic.html`) with no custom NDK build, refuting Neon. Whether `sqlite3_vec` loads cleanly inside the `sqlite3mc` Android hook binary is **[unresolved]** until tested on device.

5. **Android 14–17 microphone Foreground Service background start**
   - **Plans:** Neon (`plan-gemini-neon.md:67`) starts `flutter_foreground_task` (`foregroundServiceType="microphone"`) on `CALL_OFFHOOK` from the background. Sol (`plan-gpt-sol.md:32`) and Opus (`plan-opus.md:5, 83`) warn Android 14+ blocks background mic FGS starts.
   - **Verdict:** **Sol and Opus are right.** Android 14–16 throws `ForegroundServiceStartNotAllowedException` on background mic FGS starts, and an `AccessibilityService` grants no blanket exemption (`https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start`). Opus's pre-started Guard FGS (launched from foreground UI) avoids the crash; whether OriginOS 7 / Android 17 preserves its mic capture across calls—or accepts an active overlay exemption—is **[unresolved]** pending the Dec 16 spike.

6. **Fixed-decision, Glossary, and plugin divergences**
   - **Emergency-contact trigger (source conflict):** `GLOSSARY.md:46` includes *"when an OTP arrives during a risky call"*, whereas `BUILD_PLAN.md:55` says *"fires only on Likely scam."* Sol (`plan-gpt-sol.md:36`) and Opus (`plan-opus.md:101`) adopt `BUILD_PLAN.md:55`; Neon (`plan-gemini-neon.md:70`) fires on any OTP Shield activation (including `Be careful`), risking false alerts.
   - **Saved-contact live streaming:** `BRIEF.md:18` and `GLOSSARY.md:38` restrict Sarvam WS to Unsaved people and Pitch mode. Opus (`plan-opus.md:95`) proposes auto-opening Sarvam WS on Saved contacts when VoiceGuard flags `ai`—smart for cloned-boss scams, but bends the fixed decision without user opt-in.
   - **Overlay glass blur (`BRAND.md:29, 54`):** Opus (`plan-opus.md:410`) is right that Android `BackdropFilter` cannot blur another app's window behind an overlay; Neon (`plan-gemini-neon.md:190`) misses this.
   - **Proof clip trimming:** Neon (`plan-gemini-neon.md:14`) and Opus (`plan-opus.md:510`) write custom Kotlin `MediaExtractor`/`MediaMuxer`. Sol (`plan-gpt-sol.md:150`) uses pub.dev's `native_audio_trimmer` (verified to wrap Android's `MediaExtractor`/`MediaCodec`/`MediaMuxer`), honoring `ADR-0004`'s single-native-module rule.
   - **Liveness phrase & widget:** `IDEA.md:34` specifies digits + color (`"4-7-2-9 neela"`), kept by Neon/Opus but dropped to 4 digits by Sol (`plan-gpt-sol.md:107`). Neon/Opus use `home_widget` (`BRIEF.md:15`); Sol (`plan-gpt-sol.md:115`) swaps to `flutter_android_widgets`, whose OriginOS stability is **[unresolved]**.

---

## 2. Best ideas in the other plans

**From Opus (`plan-opus.md`):**
- **Far-end acoustic gating (`plan-opus.md:85–87`):** Splitting 30 ms frames into *near* (User) vs *far* (loudspeaker) via RMS clustering + 4–8 kHz / 0.3–3.4 kHz band-ratio prevents User speech from diluting VoiceGuard windows and idles inference when speakerphone is off.
- **Qualcomm AI Hub pre-Final NPU validation (`plan-opus.md:10, 445, 479`):** Neither test phone (Exynos A56, SD 768G Z3) proves SD 8 Elite QNN HTP; profiling static QDQ w8a16 XLS-R on AI Hub during Dec 17–20 removes the biggest Final gamble at ₹0.
- **Post-call VoiceGuard on clean diarized audio (`plan-opus.md:116`):** Gives Saved contacts and speaker-off calls a distortion-free check.
- **LLM speaker-attribution before `Likely scam` (`plan-opus.md:349`):** On un-diarized live text, confirming the *Other party* (not the User) spoke the cue prevents false Emergency-contact texts.
- **Fast-path search, `passage_ofts` trigram FTS, and number verifier (`plan-opus.md:270, 282, 292`):** Sub-400 ms ≤3-word lookups, original-script `"dakiya"` matching, and flagging uncited numbers.
- **Venue-tunable `trust_policy.json` + hidden Debug histogram (`plan-opus.md:377, 408`):** Re-tunes thresholds on the loaner iQOO 16 without rebuilding.

**From Sol (`plan-gpt-sol.md`):**
- **Deletion race immunity (`plan-gpt-sol.md:60`):** Canceling queued jobs, checking a per-session revision before committing late cloud results, and advancing a call-log watermark stop deleted/Private People from resurrecting.
- **Keyed-hash Private exclusions (`plan-gpt-sol.md:56`, also Opus):** Zero plaintext PII for excluded numbers.
- **`sqlite3mc` + encrypted BLOB dot-product first (`plan-gpt-sol.md:58, 69`):** Native encryption + FTS5 without risking Day-1 `sqlite3_vec` C-extension issues.
- **`native_audio_trimmer` + strict commit idempotency (`plan-gpt-sol.md:36, 88, 150`):** Avoids extra custom Kotlin, dedupes Emergency SMS (`"Delivery unknown"` over double-sending), and revalidates drafts at tap time.

---

## 3. Weaknesses and risks in the other plans

**In Sol (`plan-gpt-sol.md`):**
- **AASIST-L CPU for Round 2 (`plan-gpt-sol.md:130, 145`) weakens the demo:** Fine-tuned AASIST-L scored **25.3% EER** on English (`voice-guard-hashim/README.md:91`) and is unvalidated on Indic clones. Shipping it for Round 2 risks demo misses and pushes XLS-R/QDQ/QNN debugging into the 30-hour Final.
- **No far-end gating (`plan-gpt-sol.md:94`):** Asking the User to pause fails in natural calls; near-field User voice will bias VoiceGuard.
- **Single-model `gemini-3.8-flash` everywhere (`plan-gpt-sol.md:125, 134`):** Slower live checks and higher Gemini spend (~₹53/day) than pairing `gemini-3.5-flash-lite`.
- **Over-built media crypto & unproven plugins for 2 devs:** Chunked AES-GCM streaming + decrypted `just_audio` (`plan-gpt-sol.md:58`) during Round 2 adds bugs when Android FBE suffices until Final; `photo_manager` is awkward for dialer audio; `flutter_android_widgets` is unproven on OriginOS.
- **Purging Proof clips at 30 days (`plan-gpt-sol.md:60`):** Deletes user-saved dispute evidence unless the whole call was pinned.

**In Opus (`plan-opus.md`):**
- **Broken Sarvam Saaras v4 WS contract (`plan-opus.md:5, 90–91, 429`):** Wrong endpoint (`/speech-to-text/ws`), wrong frame envelope (`encoding:"audio/wav"`, 500 ms chunks), and false "no timestamps" claim will break on Dec 18.
- **Day-1 lock-in to `sqlite3_vec` inside `sqlite3mc` (`plan-opus.md:130, 147–148`):** Three `vec0` tables risk a half-day rewrite if `sqlite-vec` fails to load into `sqlite3mc` on Android.
- **Three-engine SQLite contention + always-on mic FGS (`plan-opus.md:51–52, 83`):** Concurrent engine connections and an always-on mic FGS risk OriginOS kills, write locks, and HackTracker idle drain.
- **Scope creep for two JS/TS devs:** Five search indexes, three Kotlin escape hatches (`CallScreeningService`, `MediaExtractor/MediaMuxer`, `MediaStore.createDeleteRequest`, plus possible `AccessibilityService` mic), `background_downloader`, and a histogram UI crowd a 5-day sprint; `±3 s` duration matching (`plan-opus.md:113`) is also too tight (Sol's `max(5 s, 10%)` is safer).
- **Unilateral Saved-contact WS escalation (`plan-opus.md:95`):** Silently streaming Saved contacts contradicts `BRIEF.md:18` and `GLOSSARY.md:38`.

---

## 4. What I'd change in my own plan

1. **Fix models, Sarvam WS framing, and costs:** Upgrade to `gemini-3.8-flash`, `gemini-3.5-flash-lite`, and `gemini-embedding-2` (768-dim); adopt Sol's base64 `audio_input` WS schema with `return_timestamps=true`; fix Sarvam diarized batch cost from ₹0.75 to ₹0.59/min.
2. **Fix the Android 14–17 mic FGS bug:** Replace background `CALL_OFFHOOK` FGS launch with Opus's pre-started Guard FGS (launched from foreground UI, idle between calls).
3. **Adopt Opus's far-end gating, post-call VoiceGuard pass, and AI Hub path:** Gate near/far frames before VoiceGuard, score clean diarized audio post-call, validate static QDQ w8a16 on AI Hub during Dec 17–20, and drop deprecated NNAPI.
4. **Move to `sqlite3` ^3 (`sqlite3mc` hook) + Sol's deletion safeguards:** Replaces `sqflite_sqlcipher` (guaranteed FTS5, `secure_delete=ON`, keyed-hash Private numbers) and adds commit-time revision checks + watermark, keeping Dart SIMD BLOB scan initially.
5. **Adopt Opus's fast-path search, trigram FTS, speaker-attributed scam check, and faux-glass overlay:** Add ≤3-word lookup, `passage_ofts`, number verification, and `ink-2` 92% faux-glass on the system overlay.
6. **Tighten scope and privacy:** Use Sol's `native_audio_trimmer`, Sol/Opus's `Likely scam`-only Emergency-contact gate (`BUILD_PLAN.md:55`), and drop Firebase Crashlytics.

---

## 5. Recommended merged position

1. **Architecture overview:** Single-process Flutter app (`flutter_riverpod`, `go_router`), one Kotlin module (`CallScreeningService`), pre-started Guard FGS, stateless overlay, VoiceGuard isolate (QNN HTP → CPU), encrypted `sqlite3mc` + FTS5 + SIMD BLOB store, and stateless Sarvam/Gemini calls; zero backend.
2. **Call pipeline:** `CallScreeningService` allows (<100 ms) and shows a cached Caller brief (<300 ms); Guard FGS captures 16 kHz PCM (`voiceRecognition`) with far-end gating for VoiceGuard (all non-Private) and Sarvam WS (Unsaved/Pitch); post-call SAF/MediaStore discovery (`max(5 s, 10%)`) drives Sarvam Batch, post-call VoiceGuard, single-pass Gemini digest, and an offline queue.
3. **Memory data model:** `sqlite3` ^3 (`sqlite3mc` hook, Keystore key, `secure_delete=ON`) with `person`, `person_phone`, keyed-hash `private_number`, `call`, `turn`, `passage` (+ English FTS5, trigram `passage_ofts`, encrypted 768-dim BLOBs), `entity`, `promise`, `task`, `note`, `proof_clip`, and `ingestion_queue`; 30-day audio sweep (retaining pinned calls and Proof clips), atomic Person deletion with revision-checked commits and watermark.
4. **Ingestion and indexing:** Group diarized turns into 20–45 s Passages, run one `gemini-3.8-flash` JSON digest (speaker map, English rewrites with role synonyms, paise/ISO entities, explicit Promises, role inference, recap draft; original text verbatim), batch-embed via `gemini-embedding-2` (768-dim), and run SQL Clash check (~₹2.90–₹3.20/call blended).
5. **Agentic RAG:** Fast-path local hybrid lookup (<400 ms) for ≤3-word queries; bounded `gemini-3.8-flash` loop (≤4 tool calls, visible trace + `CallSathiAgent` logcat) over `search_calls`, `get_contact`, `get_promises`, `get_call`, `get_clip`, `search_notes`, and draft-only action tools; RRF over FTS5 + trigram + SIMD cosine, `[[p:ID]]` citation + number verifier, reused by Caller brief and Pitch mode.
6. **Trust check design:** Far-end-gated 4.04 s windows (RMS-normalized, repeat-padded, `pitch_jitter`/`prosody_flatness` dropped), k-of-n voting (3 windows before `Be careful`) with venue-tunable `trust_policy.json` calibrated on 20+20 loudspeaker calls; Tier-1 Dart lexicons + Tier-2 `gemini-3.5-flash-lite` speaker-attribution check; deterministic fusion (`Be careful` for AI voice alone; `Likely scam` for corroborated scam talk or AI voice + money/credential ask); `"4-7-2-9 neela"` liveness challenge.
7. **Frontend (Flutter):** Dark-only Signal theme (`#050505`/`#111111`/`#FFB224`, `TrustColors`, Geist/Mono/Pixel TTFs, 10 Hz `RepaintBoundary` stepped pixel bars), 3 tabs (**Calls · Memory · Promises**), Settings/On-phone AI diagnostics, hidden Debug calibration screen, `ink-2` 92% faux-glass overlay (real blur only on nav bar), `home_widget`, and 4-step DPDP/Private-people onboarding.
8. **Models and APIs:** Sarvam `saaras:v4` (`wss://api.sarvam.ai/speech-to-text-realtime/ws` base64 `audio_input` + `return_timestamps=true`; Batch `/speech-to-text/job/v1` diarized), `gemini-3.8-flash`, `gemini-3.5-flash-lite`, `gemini-embedding-2` (768-dim) via REST `x-goog-api-key`; VoiceGuard `xlsr-aasist-indic-v0.1` via `flutter_onnxruntime` (CPU dynamic int8 in Round 2; static QDQ w8a16 via Qualcomm AI Hub → QNN HTP on iQOO 16; AASIST-L fallback); ~₹290–₹320/day for 100 calls/day.
9. **Managed services and infrastructure:** Zero runtime backend or crash SDK; free build-time **Qualcomm AI Hub** for Snapdragon 8 Elite QDQ profiling, package/SHA-1 restricted Gemini key, capped Sarvam key, and Hugging Face SHA-256 fallback if ONNX isn't `adb push`-ed.
10. **Build order for two people:** Freeze 5 DTOs Dec 16 morning; **1 pm Go/No-Go** on Accessibility + pre-started mic FGS + dialer folders (Dev A) and `sqlite3mc` + FTS5 + Sarvam batch smoke test (Dev B). Dec 17–19: XLS-R CPU + 20+20 calibration + WS/fusion/OTP/overlay (Dev A), Hashim QDQ + AI Hub in parallel, ingestion/RAG/Caller brief/onboarding (Dev B). Dec 20: Demo Replay, seeded Memory, dry runs, video. Final (Dec 26–27): OriginOS 7 spike + QNN HTP (Hrs 0–4), `native_audio_trimmer` Proof clips + chips + recap + Save contact + `home_widget` (Hrs 4–14), stretch items + HackTracker profiling (Hrs 14–30).
11. **Top risks and fallbacks:** OriginOS 7/Android 17 mic capture (Kotlin `AudioRecord` in `AccessibilityService` → post-call VoiceGuard + Live Captions), loudspeaker false alarms (20+20 calibration + k-of-n + `Be careful` cap), QNN/dynamic-int8 mismatch (QDQ via AI Hub → CPU int8 → AASIST-L), missing dialer files (SAF pick → live WAV), network drops (offline VoiceGuard + FTS5 + durable queue + labelled Demo Replay).
12. **What makes this plan better:** Pairs VoiceGuard's real metrics with a pre-validated Qualcomm AI Hub → QNN HTP NPU path, far-end gating + clean post-call scoring, zero-NDK `sqlite3mc` + SIMD encryption with deletion-race immunity, speaker-attributed scam confirmation on un-diarized live text, and a HackTracker-ready demo harness.

---

## 6. Open questions for the decider

1. **Emergency-contact trigger (`GLOSSARY.md:46` vs `BUILD_PLAN.md:55`):** Fire silent SMS on OTP during `Be careful`, or only on `Likely scam`? **Recommendation:** `Likely scam` only (Sol/Opus) to avoid scaring families on benign AI IVRs, while keeping the on-screen OTP Shield active on both `Be careful` and `Likely scam`.
2. **Saved-contact live streaming on AI voice:** Keep Saved contacts strictly voice-only (`BRIEF.md:18`) or auto-open Sarvam WS when VoiceGuard flags `ai` (Opus)? **Recommendation:** Show `Be careful` with a 1-tap **"Turn on live scam check"** button—honors ADR-0003/Glossary while still catching cloned-boss scams.
3. **Vector engine (`sqlite3mc` + BLOB SIMD vs `sqlite3_vec`):** Timebox `sqlite3_vec` + `sqlite3mc` testing to 60 minutes on Dec 16 morning; if it doesn't load cleanly on both phones, lock in Dart SIMD BLOB scan (~6 ms at 10k Passages).
4. **Proof clip retention past 30 days:** Expire unpinned clips with audio (Sol/Neon) or keep them until their Call/Person is deleted (Opus)? **Recommendation:** Retain Proof clips (Opus)—they are explicit dispute evidence and tiny (~80 KB each).
5. **Round 2 VoiceGuard model:** XLS-R dynamic int8 on CPU (Neon/Opus, 4 s stride on Z3) vs AASIST-L CPU (Sol)? **Recommendation:** Run XLS-R int8 on CPU in Round 2 (AASIST-L emergency fallback only) so accuracy holds in the Round 2 video and XLS-R integration is proven before the Final.
6. **Digest model (`gemini-3.8-flash` vs `gemini-3.5-flash-lite`):** Prototype on `gemini-3.8-flash`, then A/B test `gemini-3.5-flash-lite` on 15 codemix calls Dec 18; switch only if Promise/rewrite quality matches (cuts digest cost ~45%).
