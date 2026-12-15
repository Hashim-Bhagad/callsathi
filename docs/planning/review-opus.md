# Review of the Gemini 4 Neon and GPT-6.2 Sol plans (Claude Opus 5.5)

Written Dec 14. I checked the VoiceGuard README, the model files, `explainability.py`, `preprocess.py`, `challenge.py`, `BUILD_PLAN.md`, `GLOSSARY.md` and `HACKATHON.md`, and searched Sarvam's, Google's and ONNX Runtime's docs. "Gemini" means the Gemini 4 Neon plan and "GPT" means the GPT-6.2 Sol plan. The Gemini API is always "the Gemini API" or a model id.

## 1. Factual disagreements

**1.1 VoiceGuard int8 accuracy. Gemini and I are right. The brief is wrong, and GPT is vague.**
The brief says the 356 MB int8 file has a 2.97% EER. That isn't true. 2.97% is the fp32 XLS-R on the 3,733-clip test split (`voice-guard-hashim/README.md:92`). On a separate 332-clip set, the int8 export scored **5.42% EER against fp32's 4.22%**. It caught 13 of 16 team clones against 16 of 16, and it was "no faster on CPU" (`README.md:198`). GPT says the 2.97% "is from the larger training run, with a separate quantized evaluation", which is true but never gives the int8 number. The final plan should quote 5.42%.
Correction to my own plan: I attached "13.8% of genuine clips flagged at the dev threshold" to the int8 model. That figure is for the **fp32** model (`README.md:104`).

**1.2 Model size. Both figures are right.**
`xlsr-aasist-indic-v0.1-int8.onnx` is 356,479,443 bytes (`ls -la /home/hashim/voiceguard-runs/xlsr_aasist/`). That is 356 MB (GPT, me) or 340 MiB (Gemini). The fp32 file is 1.26 GB, so Gemini's "FP16 ≈ 630 MB" is consistent.

**1.3 Dynamic vs static int8. Gemini and I are right, and it's now confirmed.**
Scanning the int8 file's graph header finds 213 `MatMulInteger` and 163 `DynamicQuantizeLinear` nodes, and no `DequantizeLinear`, `QLinearConv` or `QLinearMatMul`. It is dynamically quantised, with no QDQ. GPT leaves this as "[verify]".
Gemini cites `xlsr-aasist-indic-v0.1-int8.json` as its evidence, but that file doesn't exist. Only `xlsr-aasist-indic-v0.1.json` (fp32 metadata) does. The conclusion is right but the source is invented.
ORT's QNN docs also say the QNN EP **does not support dynamic shapes**, so the batch dimension must be fixed (<https://onnxruntime.ai/docs/execution-providers/QNN-ExecutionProvider.html>). My plan (static `[1,64600]`) and GPT ("fixed batch-one QDQ") cover this. Gemini doesn't.

**1.4 Gemini API model ids. GPT and I are right, and Gemini is out of date.**
- `gemini-3.8-flash` is GA, at $0.75/$3.75 per million input/output tokens through Dec 31, 2026. It **doubles to $1.50/$7.50 on Jan 1, 2027** (<https://ai.google.dev/gemini-api/docs/latest-model>). GPT's rates are exact. None of us mentions the January price rise.
- Gemini builds on `gemini-2.5-flash`, `gemini-2.5-flash-lite` and `gemini-embedding-001`. The deprecations page lists a **2.5 Flash shutdown of Oct 16, 2026**, with `gemini-3.5-flash` as the replacement (<https://ai.google.dev/gemini-api/docs/deprecations>). Snapshots of that page conflict, so I mark this [unresolved]. Either way, it's the wrong base for a December build.
- `gemini-3.5-flash-lite` exists (released Jul 21, 2026), so my live-check model is valid.

**1.5 Embeddings. GPT is right, and I had a [verify] open.**
`gemini-embedding-2` is GA (Apr 22, 2026). It **does not accept `task_type`**: you put the task as a prefix in the text instead, such as `task: … | query: …` or `title: … | text: …`. It supports MRL `output_dimensionality` (<https://ai.google.dev/gemini-api/docs/embeddings>). GPT's "use Google's document and query formats" is correct. Gemini's `RETRIEVAL_DOCUMENT` works only on the older `-001` model.

**1.6 Sarvam live endpoint. GPT and Gemini are right, and I was wrong.**
Sarvam recommends `wss://api.sarvam.ai/speech-to-text-realtime/ws` for new integrations. The `/speech-to-text/ws` endpoint I used is now "legacy". The realtime endpoint **defaults to `saaras:v3-realtime`**, so `model=saaras:v4` must be passed explicitly. `keyterms` is v4-only (<https://docs.sarvam.ai/api-reference/speech-to-text/transcribe/realtime/ws>).
The message format is [unresolved]: GPT has `encoding=linear16` and `audio_input` events, while I had `{audio:{data…}}`. A one-hour smoke test against the realtime docs settles it.
All three plans agree there's **no diarization on the stream**. GPT's `return_timestamps=true` conflicts with my "no timestamps" [unresolved].

**1.7 Sarvam prices and credits. [Unresolved]: Sarvam's own pages disagree.**
- **Speech-to-text rates:** the pricing page says ₹30/h, or ₹45/h with diarization (₹0.50 and ₹0.75 a minute, which is what Gemini used). The per-minute credit table says ₹0.49 and ₹0.59 (GPT and I used these) (<https://docs.sarvam.ai/api/getting-started/pricing>, <https://sarvam.ai/api-pricing>). Budget at ₹0.75 a minute to be safe.
- **Free credits:** Gemini and I both said ₹100. Sarvam's page now says **₹1,000** of free credit. Check the dashboard.
- **Daily totals:** GPT's ₹290/day is the best-derived figure, Gemini's ₹289 rests on retired prices, and mine is ₹330. After Jan 1, the Gemini API's share doubles.

**1.8 Emergency-contact trigger. The sources contradict each other.**
`BUILD_PLAN.md:55` says the alert "fires only on Likely scam". `GLOSSARY.md:46` adds "or when an OTP arrives during a risky call".
- GPT follows BUILD_PLAN.
- I follow BUILD_PLAN, and also count an OTP during a Likely-scam call.
- Gemini also fires on **OTP shield activation**, which can happen at Be careful. That breaks BUILD_PLAN, and it makes an autonomous SMS more likely on a false alarm. See question 1 in section 6.

**1.9 Liveness failure → Likely scam (Gemini). This is wrong under the fixed rules.**
The glossary says "Likely scam needs signs of a scam in what is said" (`GLOSSARY.md:42`). A failed challenge plus an AI voice is acoustic evidence, not scam talk. GPT and I cap it at Be careful.
Gemini's "latency > 3.5 s flags clone lag" also disagrees with `challenge.py:3` (2.5 s), and on a stream without diarization the latency is too noisy to use anyway.

**1.10 Saved-contact streaming (mine). It breaks a fixed decision.**
My "escalation" opens Sarvam streaming on a Saved-contact call when VoiceGuard says `ai`. The brief limits streaming to Unsaved people and pitch mode, and the glossary says only the AI-voice part runs for Saved contacts. GPT handles this correctly. I've moved it to section 6.

**1.11 Proof clip retention. GPT and Gemini are right, and I was wrong.**
The brief sets audio retention at 30 days, longer only if pinned. A Proof clip is audio. Keeping unpinned clips forever, as my plan does, breaks that rule.

**1.12 Encrypted vectors. Gemini overstates the problem.**
Gemini says sqlite3_vec and encryption "need custom C/NDK builds". In fact `sqlite3` ^3 picks SQLite3MultipleCiphers with a pubspec user define (`hooks: user_defines: sqlite3: source: sqlite3mc`). The build hook compiles it and the team writes no NDK code (<https://pub.dev/documentation/sqlite3/latest/topics/hook-topic.html>).
Two things are [unresolved]: whether FTS5 is in the sqlite3mc build, and whether `sqlite3_vec` loads into it. Gemini's FTS4 fallback for `sqflite_sqlcipher` is a sensible hedge for its own stack.

**1.13 QNN through `flutter_onnxruntime`. [Unresolved].**
GPT links an `OrtProvider` page, but the plugin's pub.dev docs don't mention QNN, and the stock ORT AAR has no QNN. Gemini and I both plan to swap in the `onnxruntime-android-qnn` AAR (1.24.1 on Maven Central). Treat it as unproven until a device test lists the QNN EP.

**1.14 Speaker routing button (Gemini). Probably won't work [verify].**
`AudioManager.setCommunicationDevice(TYPE_BUILTIN_SPEAKER)` routes *our app's* communication audio. Telecom call routing belongs to the InCallService (the dialer). Keep the banner and drop the button unless a device test proves it works.

**1.15 Starting a mic foreground service from the background. [Unresolved].**
Gemini starts the microphone service on OFFHOOK. I start it from the UI and keep it running. GPT asks for a "visible-activity start". Android lists a bound AccessibilityService as an exemption for some background starts, but I couldn't confirm the exemption covers while-in-use microphone access on Android 14–17. The Dec 16 spike should test both approaches.

## 2. Best ideas in the other plans

From GPT:
- **Protect deletions against late results.** Recheck a per-session revision at commit so that a provider result arriving late can't restore deleted data. Scan the call log from an ingestion watermark so a rescan can't re-import erased Calls. My plan has neither, and a re-imported deleted Person breaks the privacy promise.
- **Keep Gemini thought signatures and function-call IDs** in the REST transcript. Multi-turn function calling on Gemini 3.x needs them, and my plan omits it.
- **Every Sarvam batch REST step listed:** `upload-files`, then a signed PUT, then `start`, `status` and `download-files`. My plan marked these [verify].
- **Recording matching:** retries at 2, 5, 15 and 45 s; a stable file size; a unique match or else the User picks. The rule is clear and testable.
- **"Delivery unknown" without an automatic resend** for the Emergency-contact SMS, plus idempotency keys on confirmed actions.
- **Proof clips through a plugin (`native_audio_trimmer` [verify])** instead of a second Kotlin module. That respects the "one Kotlin module" rule, which Gemini and I both stretch.
- **Label every replay or stub on stage.** HackTracker checks builds and tampering disqualifies, so this is a rule, not a courtesy.

From Gemini:
- **FP16 export for QNN HTP** as an alternative to static QDQ. It needs no calibration set and loses no accuracy, at about 630 MB. It removes my "EER within 1 point" acceptance risk. Try it first on AI Hub.
- **English synonym expansion at ingest** ("dakiya" → "mailman (postman)"). This is the cheapest fix for the "mailman" query. Store the synonyms in a separate `keywords_en` field so the rewrite itself stays faithful.
- **int8-quantised vectors brute-forced in an isolate.** At hackathon scale (under 5k Passages) it's fast enough, and it removes the sqlite3_vec dependency risk.
- **Drop `pitch_jitter` (AUC 0.06) and `prosody_flatness`** from any explanation. Confirmed at `explainability.py:154`.
- **A Model Diagnostics screen and an onboarding self-test** that print the live EP and ms per window. Both are good evidence for judges.
- **Live Caption accessibility text** as a last-resort source of live text if the mic is silenced. It's untested, but worth a 30-minute check on the iQOO 16.

## 3. Weaknesses and risks in the other plans

**Gemini**
- It builds on Gemini API models that are retired or near shutdown (1.4). The whole cost table and latency claims rest on them.
- It invents a source file for its key finding (1.3).
- It breaks two fixed rules: Emergency-contact SMS at Be careful (1.8) and liveness failure → Likely scam (1.9).
- **Fusion without speaker attribution.** "Urgency + Secrecy → Likely scam" fires on lexicon hits with no check of who said them. The User saying "turant bhejo, kisi ko mat batana" to their own staff could trigger an autonomous SMS. Tier 2 attribution is said to be async, but nothing stops the level going up before Tier 2 answers.
- **Unjustified thresholds.** `ema_spoof ≥ 0.55` looks borrowed from VoiceGuard's 0.55 fusion *weight* (`README.md:26`), not from calibration. A "<5% genuine FPR" target from 20 calls has a very wide confidence interval.
- **Raw mic audio.** Every window mixes the User's genuine voice with the Other party, and nothing gates for the far end. That dilutes detection and wastes inference when the speaker is off.
- **Storage gaps.** The Private-person stub stores the phone number in plain text. Audio encryption is "optional".
- **Five isolates and a 250-line Kotlin module** that bundles screening, audio and muxing. That's a lot for two people, and it strains the one-module rule.
- **No labelling of the Demo Call Injector** (see the HackTracker note in section 2).

**GPT**
- **Weak detector on the prototype.** It starts with AASIST-L on CPU (25.3% EER, English-only test, `README.md:91`), so the Round 2 prototype would demo a weak detector. The int8 XLS-R on CPU is affordable on the A56.
- **No NPU commitment.** QNN and XLS-R are "promote only after measuring", with a QDQ export "only if the team can check parity". That gives away the most visible on-phone AI story when 60 of 100 points are on-phone.
- **Thin speaker handling.** "Reject User-dominated windows where detectable" plus asking the User to pause isn't a mechanism.
- **Narrow OTP shield.** It fires only at Be careful or above, so an OTP during a Checking-state call with an Unsaved person gets no shield, though the glossary calls that call risky.
- **Too dense for two developers.** The decisions are buried in long paragraphs: few thresholds, no live-check prompt, no overlay update rate, no draft-summary step. Strong on edge cases, weak on build-ready specifics.
- **`flutter_android_widgets`** replaces the brief's `home_widget` without testing it on OriginOS. It's a fair way to avoid writing Kotlin, but it adds risk.

## 4. What I'd change in my own plan

1. Switch to Sarvam's realtime endpoint with an explicit `model=saaras:v4`, and smoke-test the message format.
2. Make Proof clips follow audio retention: 30 days unless pinned.
3. Take the Saved-contact streaming escalation out of the pipeline and make it an open question.
4. Correct the 13.8% attribution, and quote 5.42% vs 4.22% for int8.
5. Use `gemini-embedding-2` with text task prefixes and no `task_type`.
6. Make vectors int8 BLOBs scanned in an isolate by default, with sqlite3_vec optional. This removes my riskiest build dependency.
7. Add GPT's deletion revision check, call-log watermark, thought-signature handling and full batch REST flow.
8. Try FP16 before QDQ w8a16 for HTP.
9. Use GPT's cost method, budget Sarvam at ₹0.75 a minute, and note the Gemini API price doubling on Jan 1.
10. Cut Proof clips through a plugin if one works, so the Kotlin footprint stays at one module.
11. Fix my far-end gating. The band-ratio feature assumes narrowband audio, but VoLTE HD/EVS carries up to 7 kHz. Lead with near-field RMS clustering, and fall back to energy-only gating if the split is unreliable.

## 5. Recommended merged position

1. **Architecture overview:** One process with three Flutter engines (app, Guard FGS, overlay). SQLite WAL is the only shared state, the overlay only renders, and VoiceGuard runs in its own isolate. Cloud calls go to Sarvam (realtime WS and batch) and the Gemini API (3.8 Flash, 3.5 Flash-Lite, Embedding 2), with no backend.
2. **Call pipeline:**
   - **Live:** screening always allows the call, and the precomputed brief shows in ≤300 ms. Live capture uses `voiceRecognition` or `unprocessed`, with far-end gating.
   - **After the call:** the dialer recording goes to Sarvam batch for every call and is the only authoritative source. GPT's matching rules find the file. A post-call VoiceGuard pass runs on clean audio.
   - **Durability:** a durable job queue, and the offline state is "Voice check only".
3. **Memory data model:** My table set (turn and passage split, entity, trust_event, HMAC'd Private numbers), plus GPT's ingest revision and watermark. Proof clips expire with audio unless pinned, and `user_version` migrations handle schema changes.
4. **Ingestion and indexing:**
   - **One structured `gemini-3.8-flash` digest per call** returns Passages, rewrites, entities, Promises, the profile and the recap.
   - **Storage:** amounts in paise, plus Gemini's synonym keywords in a separate field.
   - **Embeddings:** `gemini-embedding-2` at 768 dimensions with text task prefixes.
5. **Agentic RAG:** The seven brief tools plus `get_call` and `search_notes`, with at most 4 tool rounds and thought signatures kept. Retrieval is RRF over English FTS5, trigram FTS on the original text and vectors, with a no-agent fast path for short queries. A cite-or-abstain rule, local number checks and a visible trace guard the answers.
6. **Trust check design:**
   - **Voice:** k-of-n windows on far-end windows, calibrated on our own loudspeaker set, with thresholds kept on the phone.
   - **Scam talk:** a lexicon hit gives Be careful, and Likely scam needs a Flash-Lite check that the Other party said it. AI voice plus a money or credential request also gives Likely scam.
   - **Liveness:** it can clear a voice-only Be careful but never raises the level to Likely scam.
7. **Frontend (Flutter):** Riverpod without codegen and `go_router` with 3–4 tabs. The overlay is a pill that expands into a card, and the OTP shield is full screen. Onboarding covers Private people first, then permissions, restricted settings and a model self-test. Signal maps to a dark ColorScheme plus a TrustColors extension. Real blur only in the app, not in the overlay.
8. **Models and APIs:**
   - **Speech and language models:** Sarvam realtime with `saaras:v4` and codemix; Sarvam batch with diarization; `gemini-3.8-flash`, `gemini-3.5-flash-lite` and `gemini-embedding-2`.
   - **VoiceGuard:** int8 XLS-R on CPU for Round 2, then FP16 or QDQ via AI Hub on the QNN EP with a fixed shape for the Final. AASIST-L is a capped fallback only.
   - **Budget:** about ₹290–330 a day for 100 calls until Dec 31.
9. **Managed services and infrastructure:** Qualcomm AI Hub (build time only), API-key restrictions and a low-balance Sarvam key. No Crashlytics or remote config; a key proxy later.
10. **Build order for two people:** Dec 16 starts with the mic, FGS and recording-folder spike (go/no-go by 1 pm) and the DB build-risk test. The prototype has XLS-R on CPU and the after-call lane by Dec 17. Demo replay and seeded Memory are built on Dec 19 and **labelled**. The Final opens with a 3-hour re-spike on the iQOO 16.
11. **Top risks and fallbacks:** Silenced mic, restricted settings, false alarms, QNN rejecting the graph, missing recordings, Sarvam outage or credits, the DB build, bad JSON from the Gemini API, deletion races and HackTracker penalties. Each gets a fallback as in my plan, with GPT's deletion-race fix added.
12. **What makes this plan better:** Far-end gating plus a post-call check on clean audio; honest model numbers driving the k-of-n rule and the NPU export; one LLM call per call; Other-party attribution before any autonomous action; a demo that runs the real pipeline and is labelled honestly.

## 6. Open questions for the decider

1. **What triggers the Emergency-contact alert?** BUILD_PLAN says Likely scam only; the Glossary also counts an OTP during a risky call. *Recommendation:* Likely scam only, plus an OTP during a Likely-scam call. Update the Glossary to match, because an autonomous SMS on a false alarm costs the User trust.
2. **Should a Saved contact flagged as AI voice open the stream?** It catches the cloned-boss scam but breaks a fixed decision. *Recommendation:* no automatic streaming. Offer a one-tap "Check what they're saying" in the overlay, which keeps the User in control.
3. **Which model on the prototype phones?** *Recommendation:* int8 XLS-R on CPU on the A56. AASIST-L only on the Z3, and never above Be careful.
4. **Which NPU export: FP16 or static QDQ?** *Recommendation:* FP16 first on AI Hub (no calibration, no accuracy loss), and QDQ w8a16 only if RAM or latency is too high. Decide by Dec 22 using AI Hub numbers.
5. **When does the Guard service start?** Always-on from the UI, or on call start relying on the accessibility exemption? *Recommendation:* test both on Dec 16. Prefer starting on call if it works on all three phones, because it idles better under HackTracker.
6. **sqlite3_vec, or a BLOB scan?** *Recommendation:* BLOB scan. The scale is tiny and it removes a native build risk.
7. **Demo replay at the Final:** ask the organisers whether a clearly labelled replay through the real pipeline is acceptable, and what HackTracker reads for "agent behaviour".
8. **Licence:** the VoiceGuard weights are CC-BY-NC-4.0 (`README.md:190`), and some training clones are non-commercial. Confirm that using them in the hackathon is fine.
