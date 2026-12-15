# CallSathi decision log

Decided Dec 14, 2026 by Claude Fable 5.2. This file records every point the three plans or their reviews disagreed on, what was chosen for `FINAL_PLAN.md`, and why.

- **Neon** = Gemini 4 Neon's plan. **Sol** = GPT-6.2 Sol's plan. **Opus** = Claude Opus 5.5's plan. "Review" means that architect's review file.
- **Evidence types:** *local* = I read the file or counted it myself. *docs* = fetched from the vendor's page on Dec 14. *summary* = the page was read through a tool summary, not verbatim, so treat it as likely but not certain.
- File paths under `voice-guard-hashim/` are relative to `/home/hashim/`.

## Contested points

### VoiceGuard and the on-phone model

| # | Point | Options (who) | Decision | Reason and evidence |
|---|---|---|---|---|
| 1 | Accuracy of the 356 MB int8 model | 2.97% EER (BRIEF.md:12). 5.42% (Neon, Opus). Unstated (Sol). | **5.42% EER, 13 of 16 team clones.** 2.97% is the fp32 model. | *local:* `voice-guard-hashim/README.md:92` (fp32, 3,733 clips) and `:198` (int8 5.42% vs fp32 4.22% on 332 clips; 13 of 16 vs 16 of 16). |
| 2 | "13.8% of genuine clips flagged" | Attached to int8 (Opus plan). Attached to fp32 (both other reviews). | **It is the fp32 model at the dev threshold.** | *local:* `README.md:104`; `voiceguard-runs/xlsr_aasist/metrics_test.json` has `eval_fpr_at_threshold: 0.1376`. Opus's review corrects itself. |
| 3 | Is the int8 file dynamically quantised? | Yes (Neon, Opus). [verify] (Sol). | **Yes.** | *local:* byte scan finds 213 `MatMulInteger`, 163 `DynamicQuantizeLinear`, 0 `DequantizeLinear`, 0 `QLinear*`. The model's JSON says "onnxruntime dynamic int8". |
| 4 | Does `xlsr-aasist-indic-v0.1-int8.json` exist? | "Invented source" (Opus review). Cited as real (Neon, Sol review). | **It exists.** Neon's source is real. | *local:* `voice-guard-hashim/backend/models/xlsr-aasist-indic-v0.1-int8.json`. It is absent only from `voiceguard-runs/`, where Opus looked. |
| 5 | Can the existing int8 file run on the NPU? | No, QNN needs static QDQ (Neon, Opus). Possibly: QNN 2.3.0 added a fusion, so measure first (Sol review). | **Do not use it on the NPU.** | *docs:* the QNN HTP operator table lists `MatMul` but not `MatMulInteger` or `DynamicQuantizeLinear`. *summary:* the onnxruntime-qnn 2.3.0 notes describe fusing these into a float MatMul. So Sol is right that "impossible" was too strong, but the result would be float execution with int8-damaged weights: the accuracy loss with no gain. |
| 6 | Which export for the NPU? | Static QDQ w8a16 (Opus plan, Neon review). QDQ or FP16 (Neon). FP16 first (Opus review). Only if parity can be checked (Sol). | **fp32 with fixed shape `[1,64600]` on HTP as FP16 first; static QDQ second; CPU int8 as the guaranteed fallback.** | *docs:* QNN does not support dynamic shapes. The newer QNN doc says HTP runs float models with FP16 math (the older onnxruntime.ai page says quantized only, so **[verify on device]**). FP16 needs no calibration set and would bring the 2.97% model onto the phone. |
| 7 | NNAPI as a fallback | Yes (Neon). No (Opus). Optional, if measured (Sol). | **Not used.** | It cannot help the dynamic int8 graph and adds a third path to test. The CPU provider is the fallback. Neon's review agrees. |
| 8 | QNN through `flutter_onnxruntime` | Enum exists (Sol). Swap in the QNN AAR (Neon, Opus). | **Unproven. 3-hour hard stop at the Final.** | *docs:* plugin 1.10.0 bundles ONNX Runtime 1.28.0 and documents no QNN provider. Maven's `onnxruntime-android-qnn` is at 1.29.0, not 1.24.x. |
| 9 | Does `onnxruntime_v2` offer `appendQNN`? | Yes (Opus plan). | **No.** Keep it only as an FFI fallback for CPU. | *docs:* v1.23.2+2, 10 months old; its listed methods include NNAPI and CPU but no QNN method. |
| 10 | Model for the Round 2 prototype | AASIST-L on CPU (Sol). int8 XLS-R on CPU (Neon, Opus). | **int8 XLS-R on CPU.** AASIST-L only as a bundled stand-in. | *local:* AASIST-L is 25.3% EER on 454 English clips (`README.md:91`). All three reviews agree, Sol's included. |
| 11 | Seed thresholds for the voice | Fixed 0.55 (Neon). Seeds 0.35 and 0.80 (Sol). Fit `T_lo`/`T_hi` on our own recordings (Opus). | **Seeds 0.50 and 0.80, replaced on Dec 17 by fitted values (1% and 5% genuine false positives).** | *local:* 0.55 is VoiceGuard's fusion weight (`fusion.py:9`), not a calibrated threshold. The README's dev threshold did not transfer (#2). |
| 12 | Separating the Other party's voice from the User's | RMS clustering plus a band ratio, with far-end frames stitched into windows (Opus; adopted by Neon review). Unreliable, and stitching changes the waveform (Sol review). | **No stitching. Contiguous windows, quality gates, idle when the speaker is off, and a post-call pass on diarized dialer audio.** | The model was trained on contiguous 4.04 s clips (`README.md:36`). Nobody has measured the gate. Opus's review withdrew the band ratio (VoLTE is wideband). Selection by level stays a 2-hour experiment for Dec 17. |
| 13 | 100 Hz high-pass filter before scoring | Yes (Neon). | **No.** | It is not in the training or serving pipeline (`preprocess.py`). Untested changes to the input are a false-alarm risk. |
| 14 | Pitch jitter and prosody as reasons | Drop them (Neon). Silent (Sol, Opus). | **Never shown.** | *local:* `explainability.py:154-159` measures AUC 0.06 and 0.51. |
| 15 | Post-call VoiceGuard pass on the dialer recording | Yes (Opus; adopted by Neon review). Too much for two people (Sol review). | **Final only, and only when the live state was unknown, unsure or ai.** | It needs an audio-decode plugin that no plan named. It is the only clean check for speaker-off calls. |
| 16 | Model delivery | `adb push` or Hugging Face download (Neon, Opus). Bundled asset (Sol). | **`adb push` for development and the Final; download with SHA-256 for a shared APK; AASIST-L bundled.** | A 356 MB asset slows every install loop. |

### Speech-to-text (Sarvam)

| # | Point | Options (who) | Decision | Reason and evidence |
|---|---|---|---|---|
| 17 | Live endpoint | `/speech-to-text/ws` (Opus). `/speech-to-text-realtime/ws` (Neon, Sol). | **Realtime endpoint.** | *docs:* the other is filed under "legacy" and "superseded by Realtime for new work". |
| 18 | Default model on the realtime endpoint | `saaras:v3-realtime` (Opus review). | **The default is `saaras:v4`.** Pass it explicitly anyway. | *docs:* realtime reference, `model` parameter. |
| 19 | Audio message format | `{audio:{data,…}}` (Opus). Raw PCM frames (Neon, implied). `{"event":"audio_input","audio":"<base64>"}` (Sol). | **Sol's format.** | *docs:* realtime reference. Opus's shape belongs to the legacy endpoint. |
| 20 | Timestamps on the live stream | None (Opus). `return_timestamps=true` (Sol). | **Segment-level `start_s` and `end_s` on final segments.** | *docs.* Opus was right about the legacy endpoint only ("always null"). Neither endpoint has speaker labels. |
| 21 | Language parameter | `language-code`, try `unknown` (Opus). `language_code`, required, `auto` (Sol review). | **`language_code` is required; `auto` is valid, `unknown` is not.** Start with the User's language, test `auto` on Dec 18. | *docs:* realtime reference enum. |
| 22 | Batch REST steps | Full sequence (Sol). Partly [verify] (Neon, Opus). | **Sol's sequence.** The upload and start paths keep a [verify]. | *docs:* I confirmed create, status and download, and the `job_parameters` fields. I could not fetch the upload and start pages. |
| 23 | Calls under 30 s through the sync API | Yes (Neon, Opus). No (Sol review). | **Batch for every Call with 10 s or more of talk.** | *docs:* the sync API has no diarization. One code path is simpler. |
| 24 | Prices | ₹0.50 and ₹0.75 a minute (Neon). ₹0.49 and ₹0.59 (Sol, Opus). | **₹0.49 (live or batch) and ₹0.59 with diarization.** | *docs:* both Sarvam pricing pages agree. A search snippet still shows ₹30 and ₹45 an hour, so check the dashboard once. |
| 25 | Signup credit | ₹100 (Neon, Opus plan). ₹1,000 (Opus review). | **₹100.** | *docs:* both pages. ₹1,000 appears only as a top-up example. |

### Gemini API

| # | Point | Options (who) | Decision | Reason and evidence |
|---|---|---|---|---|
| 26 | Model ids | `gemini-2.5-flash`, `2.5-flash-lite`, `embedding-001` (Neon). `gemini-3.8-flash`, `embedding-2` (Sol). The same plus `3.5-flash-lite` (Opus). | **`gemini-3.8-flash`, `gemini-3.5-flash-lite`, `gemini-embedding-2`.** | *docs:* `gemini-2.5-flash` shut down Dec 1, 2026 and reroutes to 3.5 Flash-Lite. Neon's review agrees. |
| 27 | Prices | $0.30/$2.50 for the main model (Neon). $0.75/$3.75 (Sol, Opus). | **3.8 Flash $0.75/$3.75 until Dec 31, 2026, then $1.50/$7.50. 3.5 Flash-Lite $0.30/$2.50. Embedding 2 $0.20 per million.** | *docs:* pricing page (embedding figure via *summary*). No plan mentioned the January doubling. |
| 28 | Task type for embeddings | `RETRIEVAL_DOCUMENT` (Neon). Text formats (Sol). [verify] (Opus). | **Text prefixes.** | *docs:* "You cannot use the `task_type` field for the `gemini-embedding-2` model." Formats: `task: search result | query: …` and `title: … | text: …`. Vectors are renormalised automatically. |
| 29 | Thought signatures and call ids | Keep them (Sol). Not mentioned (Neon, Opus). | **Append the model's content verbatim; never rebuild it.** | Gemini 3.x function calling needs them. The exact REST behaviour keeps a [verify]. |
| 30 | One model or two | 3.8 Flash for everything (Sol). Flash-Lite for live checks (Neon, Opus). | **Two.** | The live check must return in about a second, and Flash-Lite is under half the price. |
| 31 | Daily cost for 100 calls | ₹289 on retired prices (Neon). ₹290 (Sol). ₹330 (Opus). | **About ₹311 a day now, about ₹390 from Jan 1, 2027.** | Recomputed in FINAL_PLAN section 8 from the confirmed rates, with 30% of calls streamed. |

### Android and plugins

| # | Point | Options (who) | Decision | Reason and evidence |
|---|---|---|---|---|
| 32 | When the mic foreground service starts | On OFFHOOK (Neon). From the UI, always on (Opus). Visible-activity start (Sol). | **Started from the UI and kept running.** Restart by notification or widget tap. | *docs:* a while-in-use service cannot be created in the background "even if the app falls into one of the exemptions", and accessibility is not an exemption. Neon's review agrees. |
| 33 | What actually captures audio | The accessibility plugin (implied by the brief). `record`, legal because of the accessibility service (all three). | **`record` with source `voiceRecognition`, with our accessibility service enabled.** | *docs:* Android's audio-sharing page: during a call, "The app can capture audio if it is an accessibility service." The plugin exposes no audio API. **[verify on device]** |
| 34 | One-tap speaker button | `setCommunicationDevice` (Neon). Banner only (Sol, Opus). | **Banner only.** | Call routing belongs to the dialer. Both other reviews doubt it works. |
| 35 | Engines and isolates | Five isolates (Neon). Three engines sharing SQLite (Opus). One session owner (Sol). | **Three engines, one owner (the brain), overlay stateless.** | Three engines come with the two plugins. Single ownership answers Sol's and Neon's worry about concurrent writers. |
| 36 | Database engine | `sqflite_sqlcipher` with an FTS4 fallback (Neon). `sqlite3` with `sqlite3mc` (Sol, Opus). | **`sqlite3` ^3.9 with `source: sqlite3mc`.** | *docs:* the build hook needs no NDK code, which refutes Neon's premise. FTS5 in that build keeps a [verify on device]. |
| 37 | Vector search | `sqlite3_vec` (Opus). float32 BLOBs, exact scan (Sol). int8 BLOBs with SIMD (Neon). | **float32 BLOBs, scanned in Dart.** *Overridden Dec 14 by the team: `sqlite-vec`, with BLOBs as the fallback (ADR-0008).* | *docs:* `sqlite3_vec` 0.1.3 has under 500 downloads and is untested with sqlite3mc. At 5,000 Passages a scan takes milliseconds. int8 adds code for no need. All three reviews agree on BLOBs. |
| 38 | Keyword index | English FTS plus a trigram table on the original (Opus). One table (Neon). English only (Sol). | **One FTS5 table: rewrite, `keywords_en`, Person text, original text.** | Sol's review is right that trigrams do not transliterate: a typed "dakiya" will not match Devanagari. Romanised keywords from the digest do. |
| 39 | Proof clip cutting | Kotlin `MediaExtractor` and `MediaMuxer` (Neon, Opus). `native_audio_trimmer` (Sol). | **Plugin first; Kotlin only with the team's approval.** | ADR-0004 allows one Kotlin module, for screening. *docs:* the plugin is 1.0.0, 18 months old, 253 downloads, no AMR input, so test it on Dec 19. |
| 40 | Widget plugin | `flutter_android_widgets` (Sol). `home_widget` (Neon, Opus). | **`home_widget`.** | *docs:* 434k downloads against 51. Its small XML layout and provider class are plugin boilerplate. |
| 41 | Calendar and tasks | Intent or Google OAuth (Sol). `add_2_calendar` intent (Opus). | **`add_2_calendar` intent; Tasks also live in the app.** | No OAuth setup, and HackTracker rules say not to sign in to personal accounts on the loaner. |
| 42 | Overlay glass | Real glass (Neon). Faux glass (Opus). | **Faux glass on the overlay; real blur only in the app.** | A Flutter overlay cannot blur another app's window. Neon's review agrees. |
| 43 | Recording match rule | Newest file within ±15 s (Neon). Duration within ±3 s (Opus). Retries, max(5 s, 10%), stable size, unique match or ask (Sol). | **Sol's rule.** | The others can attach the wrong Person's recording, which is a privacy failure. |

### Product rules and data

| # | Point | Options (who) | Decision | Reason and evidence |
|---|---|---|---|---|
| 44 | Emergency-contact trigger | Likely scam only (Sol). Likely scam, plus an OTP during a Likely-scam call (Opus). Any OTP shield activation (Neon). | **Likely scam only** (an OTP during such a call is already covered). | `BUILD_PLAN.md:55` against `GLOSSARY.md:46`. All three reviews recommend this. **Team item 1.** |
| 45 | Failed liveness → Likely scam | Yes (Neon). No (Sol, Opus). | **No. It gives Be careful.** | `GLOSSARY.md:42`: Likely scam needs signs of a scam in what is said. |
| 46 | Lexicon hit → Likely scam directly | Yes, by category (Neon). Only after the model confirms the Other party said it (Opus). App policy on final segments (Sol). | **Opus's rule, with a lexicon fallback after a 4 s timeout.** | The stream has no speaker labels, and an SMS to the Emergency contact must not fire on the User's own words. |
| 47 | Periodic live Gemini checks | Every 15 s (Opus). Every 35 words (Neon). Not in the baseline (Sol review). | **On a strong hit only in Round 2; add a 20 s check shared with chips at the Final.** | Keeps Round 2 small and still catches paraphrased scams by the Final. |
| 48 | Liveness phrase and matching | Four digits, exact order (Sol). Digits plus a colour, 3 of 4 (Neon, Opus). | **Digits plus a colour, at least 3 of 4 in order.** | `IDEA.md:34` pitches "4-7-2-9 neela". `challenge.py:120` matches without order, which is too loose. |
| 49 | Response delay as a signal | Over 3.5 s flags a clone (Neon). Informational (Opus). Inconclusive (Sol). | **Informational only.** | `challenge.py` says 2.5 s in its docstring and uses 3,000 ms in code; without speaker labels the measure is noisy. |
| 50 | Liveness with a Saved contact | Open the stream for 20 s (Opus). Manual check (Sol). | **Manual buttons.** | The brief limits streaming to Unsaved people and pitch mode. |
| 51 | Streaming a Saved contact flagged as AI | Automatic (Opus plan). Never (Sol). One-tap opt-in (Opus and Neon reviews). | **Not in the plan.** | It changes a fixed decision. **Team item 5.** |
| 52 | When the OTP shield fires | At Be careful or above (Sol). Any Unsaved person or above Looks real (Opus). Similar, with a broad pattern (Neon). | **At Be careful or above; or with an Unsaved person when the SMS is financial. Never for delivery codes.** | Our main User reads delivery codes to couriers every day. A shield that fires on those gets switched off. |
| 53 | How Passages are formed | The model groups turns (Opus). Same-speaker runs (Neon). Per turn (Sol). | **Deterministic exchange windows in Dart; the model only fills in ids.** | Timings cannot be lost or invented, validation is one check, and a question stays with its answer. |
| 54 | Where synonyms go | Inside the rewrite (Neon). A separate field (Opus review). | **`keywords_en`.** | ADR-0002 wants a faithful rewrite. |
| 55 | Proof clip retention | Expire with the audio unless pinned (Sol, Neon plan, Opus review). Keep until deleted (Opus plan, Neon review). | **A Proof clip is pinned when created; the User can unpin it.** | The brief says audio lasts "longer if pinned". This satisfies both sides. **Team item 7.** |
| 56 | Audio encryption timing | AES-GCM from the start (Sol). At the Final (Opus). Optional (Neon). | **Late Final item.** | The database is encrypted from day one. The dialer keeps a plain original in shared storage, so encrypting our copy adds little until that changes. |
| 57 | Trace of a Private person | A row with the number (Neon). A keyed hash (Sol, Opus). | **`HMAC-SHA256` only.** | No readable data about someone the User excluded. |
| 58 | Late results after a deletion | Revision check, job cancel, watermark (Sol). Not covered (Neon, Opus). | **Sol's safeguards.** | Without them a Sarvam result can restore a deleted Person. |
| 59 | Tabs | Four (Opus). Three (Neon, Sol). | **Calls · Memory · Promises.** | Fewer screens for Round 2. |
| 60 | Crash reporting | Crashlytics (Neon). None (Sol, Opus). | **None.** | Risk of leaking transcript text. Neon's review withdrew it. |
| 61 | Key restriction headers | Yes (Opus). Capped separate keys (Sol). | **Capped separate keys, rotated after the event.** | The headers are fiddly from plain REST and buy little for a 2-week build. |
| 62 | Staged demo material | Unlabelled injector (Neon). Labelled replay (Sol, Opus). | **Always labelled, and run through the real pipeline.** | HackTracker verifies builds; tampering means disqualification (`HACKATHON.md:126`). |

## Decisions for the team

Each of these needs a human choice. My recommendation comes first.

**Later change, Dec 14 2026:** the language models and embeddings moved from Gemini to Fireworks AI (ADR-0009). Rows 26–29 and 47, and items 10 and 13, describe the Gemini plan. FINAL_PLAN and SPEC now use the Fireworks models, and the cost figure is about ₹250 a day for 100 calls.

**Later change, Dec 14 2026:** React Native with LangChain.js and LangGraph.js was reconsidered and rejected; Flutter stays (ADR-0004 amendment). Row 37's BLOBs are now the source of truth for vectors, with `sqlite-vec` as a derived index behind a `VectorIndex` port, and a fuller Dec 16 spike decides which one ships (ADR-0008 amendment).

**Status, Dec 14 2026: the team accepted all 13 recommendations.** They are applied to `GLOSSARY.md`, `BRAND.md`, ADR-0004 (amendment), ADR-0005, ADR-0006, the new ADR-0007, `IDEA.md`, `SUBMISSION.md` and `BUILD_PLAN.md`.

1. **What triggers the Emergency-contact alert?** `BUILD_PLAN.md` says Likely scam only. `GLOSSARY.md` adds "or when an OTP arrives during a risky call".
   *Recommendation:* Likely scam only, and edit the Glossary entry to match. An SMS sent on its own after a false alarm costs the User's trust and frightens their family. The OTP shield on the phone still covers the wider case. All three reviewers agree.

2. **Must the pitch's "2.97% EER" claim change?** The on-phone int8 build scores 5.42% and catches 13 of 16 team clones. `BRAND.md` lists "2.97% EER, 0.996 ROC-AUC, 16 of 16 team clones caught, 5 languages" as approved numbers.
   *Recommendation:* yes, change the wording now.
   - Say "our model: 2.97% EER on held-out test data" only as a statement about the trained model.
   - Say what runs on the phone separately: 5.42% for the int8 build, or 2.97% only if the FP16 export passes at the Final.
   - "5 languages" describes training. Clone detection is measured in English and Hindi only (`README.md:106`).

3. **May the pitch say "on the NPU"?** `IDEA.md` promises it in the feature table and in demo step 4.
   *Recommendation:* claim it only when the On-phone AI screen shows QNN HTP on the iQOO 16. Prepare the fallback line now: "runs on the phone". Do not rely on NNAPI or a provider name alone.

4. **May the Kotlin module grow beyond call screening?** ADR-0004 allows one small module for screening. Three things may need native code if a plugin fails:
   - mic capture with `AudioRecord` (about 60 lines), if `record` returns silence;
   - hosting VoiceGuard with the QNN provider (about 80 lines), if the Flutter plugin cannot load it;
   - cutting Proof clips with `MediaExtractor` and `MediaMuxer` (about 40 lines), if `native_audio_trimmer` fails.
   *Recommendation:* approve all three in advance, each only after its plugin test fails, all inside the same module. Amend ADR-0004 if any is used.

5. **A one-tap "Check what they're saying" for a Saved contact flagged as an AI voice?** It would stream that call to Sarvam after the User taps. It catches the cloned-boss scam, but the fixed decision limits streaming to Unsaved people and pitch mode.
   *Recommendation:* approve it as a User-initiated action, and build it at the Final only if time allows. Until then the manual liveness check covers this case.

6. **Stretch order at the Final.** BUILD_PLAN says: daily digest, clash check, Emergency-contact alert, hands-free questions, missed-call triage, pitch mode. The demo script in IDEA.md uses the Emergency-contact alert and a voice question, and neither of the first two.
   *Recommendation:* Emergency-contact alert and hands-free Ask first, then daily digest, clash check, triage, pitch mode. FINAL_PLAN section 10 is written this way.

7. **Is a Proof clip pinned when it is made?** The brief says audio lasts 30 days unless pinned.
   *Recommendation:* yes. Making a Proof clip is the User choosing to keep evidence. It stays within the rule and avoids deleting dispute evidence on day 31.

8. **Does urgency or secrecy alone make a call Likely scam?** BUILD_PLAN lists "urgency or secrecy" among the signs of scam talk.
   *Recommendation:* no. Treat them as weak signs: two weak signs give Be careful, and Likely scam needs a credential request, an arrest threat, a remote-access request, fake KYC, or urgency plus secrecy plus a money request. "Urgent delivery" is ordinary business talk for our Users.

9. **Who is Dev A and who is Dev B?** BUILD_PLAN leaves this open.
   *Recommendation:* Hashim takes Dev A (phone, audio, VoiceGuard and the model export), because the export needs the training repo. The other developer takes Dev B (Memory, APIs, screens).

10. **The privacy wording.** IDEA.md says call audio goes to Sarvam "only to be transcribed" and does not mention that transcript text goes to Google's Gemini API.
    *Recommendation:* add one sentence to IDEA.md, the deck and the first-run screen. Use a paid Gemini key for any real call, because free-tier data is used to improve Google's products.

11. **The model licence.** The VoiceGuard weights are CC-BY-NC-4.0, and part of the training data is non-commercial (`README.md:190`, `:219`). The pitch has a paid plan.
    *Recommendation:* keep using the weights for the hackathon with attribution, and add one line to the business slide: a commercial release needs a retrain on commercially licensed data.

12. **Questions to send the organisers by Dec 15.**
    - Can finalists get any system-level audio access on the iQOO 16?
    - Is work on Dec 21 to 25 inside the allowed build window?
    - Is a clearly labelled replay through the real pipeline acceptable in the demo?
    - What does HackTracker read as "AI agent steps"? Is there a log tag or interface?
    - Which provider are the USD 50 AI credits for?
    - Is a pre-trained model under CC-BY-NC acceptable with attribution, and may we bring pre-exported weights to the Final?

13. **Use the higher Gemini price on the business slide.** 3.8 Flash doubles on Jan 1, 2027, five days after the Final.
    *Recommendation:* quote about ₹390 a day for 100 calls (about ₹3.9 a call), and note that a Flash-Lite digest would bring it back down if the Dec 18 test passes.

## Credit

Ideas adopted in `FINAL_PLAN.md`, by the architect who proposed them.

**Claude Opus 5.5**
- The Guard foreground service started from the UI and kept running; the 1 pm go or no-go spike on Dec 16.
- The real int8 numbers driving k-of-n voice decisions, thresholds fitted on our own loudspeaker recordings, the Debug histogram screen and the on-phone `trust_policy.json`.
- Confirming that the Other party said it before Likely scam or any SMS.
- The precomputed caller brief with no model call at ring time; the fast path for short queries; the number check; quotes rendered only from original turns.
- The `turn` and `passage` split, `entity` and `trust_event` tables, amounts in paise, the keyed hash for Private people.
- Qualcomm AI Hub for the NPU export; faux glass on the overlay; `add_2_calendar`; the draft summary; the post-call voice pass; the On-phone AI screen; the model split between 3.8 Flash and 3.5 Flash-Lite.
- From its review: FP16 before QDQ, and vectors as BLOBs.

**GPT-6.2 Sol**
- The Sarvam realtime contract (`audio_input`, `return_timestamps`) and the full Batch sequence.
- Deletion safety: the revision check at commit, job cancellation, the call-log watermark.
- The recording match rule (retries, tolerance, stable size, unique match or ask).
- Vector BLOBs with an exact scan instead of a vector extension; `sqlite3` with `sqlite3mc`.
- Thought signatures and call ids kept in the agent loop; tool results treated as data; re-checking drafts at tap time.
- "Delivery unknown" with no automatic resend; manual liveness for Saved contacts; labelling every replay.
- Trying a plugin before writing more Kotlin; no stitched audio windows (from its review); `unknown` speakers and review flags.
- The cost method, which this plan's table follows.

**Gemini 4 Neon**
- Finding the dynamic-int8 problem in the model's own metadata file, and the FP16 export option.
- English synonyms at ingest so "mailman" finds "dakiya" (kept, moved to `keywords_en`).
- Dropping the jitter and prosody markers.
- One digest call per Call, including the recap draft and the profile update.
- The Model Diagnostics idea and the onboarding self-test; the seeded Memory fixture; the three-tab layout.
- The clash check as plain SQL; the cut-order mindset of early checks per risk.
- Reading Live Caption text through accessibility as a last-resort experiment (kept out of the plan, noted for the Final if the mic is silenced).

**Added by the decider**
- fp32 on HTP as FP16 as the first NPU attempt, because it would bring the 2.97% model to the phone.
- Speaker-state idling, the ringback gate, and the adaptive 2 s to 10 s cadence for battery and heat.
- Our own speaker-on capture as the second source of after-call audio.
- The financial versus delivery rule for the OTP shield.
- Deterministic exchange-window chunking; "Swap speakers"; scam signals in the digest for speaker-off calls.
- Node or curl contract tests before any Dart; the Dec 21 to 25 plan; pinning a Proof clip at creation.
