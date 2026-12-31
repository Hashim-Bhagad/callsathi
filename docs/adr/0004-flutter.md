# Flutter for the whole app, with one small native module for call screening

The team knows JS/TS best, but on Dec 14 2026 Flutter's plugins for the Android-only pieces were much more mature than React Native's: the accessibility service, overlays over other apps, call state, mic streaming in a foreground service, and home-screen widgets. React Native's equivalents were weeks old with tens of downloads a week. Neither had a usable CallScreeningService plugin, so that one piece is written as a small native module. A full native Kotlin app was rejected as too much for a team of two. Almost all the AI runs through cloud APIs (ADR-0005), so the main thing we need from the framework is plugins for these phone features.

## Amendment, Dec 14 2026: three pre-approved Kotlin fallbacks

The team approved three more pieces of native code in advance. Each one goes in the same Kotlin module and is written only after its Flutter plugin has been tested and failed:

- **Mic capture with `AudioRecord`** (about 60 lines), if the `record` plugin returns silence during a call.
- **Hosting VoiceGuard with ONNX Runtime's QNN provider** (about 80 lines), if the Flutter ONNX plugin can't load the model on the NPU.
- **Cutting Proof clips with `MediaExtractor` and `MediaMuxer`** (about 40 lines), if the audio-trimming plugin fails.

Anything beyond these still needs a new decision. Record here which fallbacks were actually used.

## Amendment, Dec 14 2026: React Native reconsidered, Flutter kept

The team asked whether React Native with LangChain.js and LangGraph.js would give real gains for memory, RAG and vector search. It would not:

- **Memory.** LangGraph.js persists state through checkpointers and stores. The built-in ones keep data in RAM and lose it on restart. The durable ones (Postgres, SQLite, MongoDB, Redis) are server-side database clients, so on the phone we would still write our own storage adapter.
- **Vector search.** LangChain.js has no official vector store that runs on-device in React Native. Its libSQL store targets Node.
- **RAG and the agent.** Speaker-turn Passages, FTS5 + vector fusion, the `[[p:ID]]` citation check, draft-only actions and the 4-round cap are our own code in any framework (ADR-0009).

The one real gain is `op-sqlite`, which offers SQLCipher and `sqlite-vec` as build options. Their combination is unconfirmed, and it doesn't offset more Kotlin for the overlay, accessibility, call screening and the mic service, or re-planning the day before submission. The `sqlite-vec` risk is handled in Flutter instead: a Dec 16 spike with a BLOB-scan fallback behind one port (ADR-0008 amendment). **Flutter stays.** This decision is final for the hackathon.

## Amendment, Dec 15 2026: the native code actually written

The first amendment asked us to record which fallbacks were used. The User approved this note on Dec 15. The Kotlin module is in `app/android/app/src/main/kotlin/com/callsathi/app/`.

**Pre-approved fallbacks**
- **Cutting Proof clips:** used. `audio/AudioClipper.kt` (122 lines) uses `MediaExtractor` and `MediaMuxer` and does not re-encode. AAC goes to .m4a and AMR to .3gp. There is no record that the `native_audio_trimmer` plugin was tried first, as Decision log row 39 asked.
- **Mic capture with `AudioRecord`:** written, off by default. `audio/MicBridge.kt` (112 lines) streams 16 kHz mono PCM16 in 50 ms frames over the `callsathi/mic_pcm` channel. It leaves audio effects, routing and focus alone. The `record` plugin stays the default. Debug has a "Use Android AudioRecord" switch, which applies from the next call (`app/lib/guard/mic_capture.dart`). It was written before the phone test, so both paths can be tried on the same phone. Neither path has been tested during a real call yet.
- **Hosting VoiceGuard on QNN:** not written. VoiceGuard runs on the CPU through `flutter_onnxruntime`.

**The original module**
- **Call screening:** `screening/CallSathiScreeningService.kt` and `screening/ScreeningBridge.kt`.
  - The bridge hands each screened call to every engine that listens: the Guard and, when open, the app.
  - If no engine listens yet, it keeps the newest event for a short time.

**Native pieces beyond the approved set**
Each replaces a plugin that failed in testing, or fills a gap no plugin covers.
- **Incoming SMS for the OTP shield, and the Emergency-contact SMS:** `sms/SmsBridge.kt`.
  - **Why:** `another_telephony` delivers incoming SMS to whichever Flutter engine attached last. CallSathi runs several engines, so the shield missed messages while the app was open.
  - **What it does:** the receiver is registered only while the Guard listens, and each message goes to every listener. The body is classified in Dart and never stored.
  - The Emergency-contact SMS goes out through `SmsManager` here too. `another_telephony` refuses to send without READ_SMS and RECEIVE_SMS, so a User who allowed only Send SMS could never alert anyone.
- **The mic exemption:** `a11y/CallMicService.kt` and `a11y/AccessibilityBridge.kt`, the User's decision on Dec 15.
  - **Why:** this replaces `flutter_accessibility_service`. Android binds an accessibility service at boot, before any Flutter engine exists, and the plugin's service crashed the app on every restart.
  - **What it does:** the service reads no screen content and takes no actions. It exists only so Android keeps the mic open during a call.
  - **What was lost, then rebuilt:** the plugin's accessibility overlay was the planned fallback if OriginOS hides the normal overlay over the dialer (FINAL_PLAN 7). The User approved rebuilding it on Dec 15. `a11y/AccessibilityOverlay.kt` (136 lines) and `a11y/OverlayBridge.kt` (41 lines) add a `TYPE_ACCESSIBILITY_OVERLAY` window. The window holds its own Flutter engine, which runs the same overlay UI. It is off by default and turned on in Debug, "Use accessibility overlay", from the next call. If the service is off, the normal overlay is used. The service still reads no screen content and takes no actions.
- **Reading the call log:** `calllog/CallLogReader.kt`, the User's decision on Dec 15.
  - **Why:** this replaces the `call_log` plugin, which refuses every query without WRITE_CALL_LOG. CallSathi only reads the call log and removes that permission in the manifest.
- **A strong vibration:** `buzz/Buzzer.kt`, one vibration pattern for the OTP shield and the first Likely scam of a call.
  - **Why:** Flutter's `HapticFeedback` gives only a short tick, which the User does not feel with the phone at their ear.
  - **What it does:** it uses alarm usage, so it still works on silent.
- **After a restart:** `boot/BootReceiver.kt` tells the User that call protection is off.
  - **Why:** Android 14 does not let a microphone service start from BOOT_COMPLETED, so the Guard starts when the User opens the app.
  - The 15-minute WorkManager check posts the same notice if this one is missed.
- **Home-screen widget:** `widget/PromisesWidgetProvider.kt`.
  - **Why:** `home_widget` needs an Android `AppWidgetProvider` for every widget.
  - **What it does:** it only draws the strings that the Dart side writes.
- **Activity glue:** `MainActivity.kt` and `CallSathiApplication.kt` set up the method channels, the call-screening role request and the SMS permission request.

On Dec 15 the User also approved storing audio encrypted (AES-256-GCM) and a LIKE search fallback for a SQLite without FTS5. Both are built in Dart, not Kotlin.
