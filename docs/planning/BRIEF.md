# Planning brief: CallSathi technical architecture

You are one of three architects (Gemini 4 Neon, GPT-6.2 Sol, Claude Opus 5.5). Each of you writes an independent technical plan for CallSathi. Next, you will each critique the other two plans. Claude Fable 5.2 then picks the best ideas and writes the final plan. Write for a team of **two developers** who know JS/TS best and are building in **Flutter**.

## Read these first (all under /home/hashim/iqoo-hackathon)
- `IDEA.md`: the product and every feature we pitch.
- `BUILD_PLAN.md`: the feature build order, the "Decisions so far" section, risks, and prototype days.
- `callsathi/GLOSSARY.md`: the domain language. **Use these terms exactly:** Person, Unsaved person, Saved contact, Private person, User, Other party, Promise, Task, Trust check, Trust level, Emergency contact, Proof clip, Memory, Note.
- `callsathi/docs/adr/0001`–`0006`: design decisions already made. 0001 is superseded.
- `callsathi/BRAND.md`: the visual language for the app (VoiceGuard's "Signal" theme).
- `HACKATHON.md`: the rules and judging criteria. 60 of 100 Final points are for what runs on the phone. HackTracker measures battery, heat, memory, CPU/GPU, which phone features are used, and how AI agents behave.
- VoiceGuard (our fine-tuned AI-voice model): `/home/hashim/voice-guard-hashim/README.md`, plus its backend services in `/home/hashim/voice-guard-hashim/backend/app/services/`. These include the linguistic scam lexicons (`linguistic.py`), the liveness challenge (`challenge.py`), fusion and the model contract. The model is ONNX with input `waveform float32[batch, 64600]` (4.04 s at 16 kHz) and output `spoof_logit`. Files: `/home/hashim/voiceguard-runs/xlsr_aasist/xlsr-aasist-indic-v0.1-int8.onnx` (356 MB int8, EER 2.97%) and AASIST-L (0.8 MB, weaker).

## Fixed decisions (don't relitigate; flag a risk if you see one)
- **App:** Flutter, using plugins. The only native code is one small Kotlin module for CallScreeningService. Useful plugins: flutter_accessibility_service, flutter_overlay_window, record + flutter_foreground_task, phone_state, call_log, photo_manager, another_telephony (SMS), home_widget, flutter_onnxruntime, sqlite3 + sqlite3_vec (or objectbox).
- **Live audio:** our app's AccessibilityService captures the mic during a call (Android silences other apps' mic). The speaker must be on to hear the other party, and a banner asks the user to switch it on.
- **After-call audio:** read the system dialer's own recording files. Try known folders (Samsung and vivo), and fall back to the user picking the folder once.
- **Speech-to-text:** Sarvam Saaras v4 API (`model="saaras:v4"`, `mode="codemix"`, diarization). It streams live over WebSocket only during calls with an Unsaved person or with pitch mode on. All other calls are sent in batch after they end. Keyterm prompting takes up to 50 names.
- **On the phone:** only VoiceGuard. It runs live on every call except calls with a Private person.
- **Agent, English rewrites, summaries, Promise extraction:** Gemini Flash with tool calling. **Search embeddings:** Gemini embeddings.
- **Memory** lives only on the phone, encrypted, with no backend database. API keys ship inside the app for the hackathon; a key proxy is future work.
- **Languages:** Hindi, English, Marathi and Tamil, including mixed speech. Everything CallSathi writes is in English. Memory search runs over English rewrites, and the original transcripts are kept for quotes and Proof clips.
- **Audio retention:** 30 days, longer if pinned. Deleting a Person erases everything about them.
- **The agent** drafts and the user confirms. Only the OTP shield and the Emergency-contact alert act on their own.
- **Trust levels:** an AI voice on its own means "Be careful". "Likely scam" requires scam talk, or an AI voice plus a money or credential request.
- **Test phones:** Samsung A56 and iQOO Z3. The Final runs on the iQOO 16 (OriginOS 7, Android 17, Snapdragon 8 Elite Extreme Gen 6).
- **Dates:** Round 2 prototype Dec 16–20. Final build Dec 26–27 (30 hours, on site).

You **may** propose managed services (for example a key proxy, crash reporting, or remote config) if they clearly pay off. Say what each costs and why it's worth it, given that we decided against a backend database.

## What your plan must cover (use exactly these headings, in this order)
1. **Architecture overview:** a diagram in text or Mermaid of every component and where it runs (phone, Sarvam, Gemini, any managed service).
2. **Call pipeline:**
   - Before the call: screening, the caller brief and the lookup.
   - During the call: live audio, the VoiceGuard windows, Sarvam streaming, the trust check fusion, the OTP shield, Emergency-contact alerts, detail chips and pitch mode.
   - After the call: finding the recording, batch speech-to-text, and post-processing.
   - Include timings, threading and isolates, foreground services, and what happens when the network fails.
3. **Memory data model:** tables and fields for Person, Call, Passage, Promise, Task, Note and Proof clip. Cover encryption, retention and deletion (30 days, pins, deleting a Person), and schema versioning.
4. **Ingestion and indexing:**
   - how calls become Passages: chunking, speaker turns and English rewrites;
   - entity extraction (amounts, dates, places, roles) and Promise extraction;
   - building Person profiles and inferring roles for Unsaved people;
   - the embedding strategy: model, dimensions, what text gets embedded, and batching;
   - the cost per call.
5. **Agentic RAG:**
   - the agent loop and its tool definitions (`search_calls`, `get_contact`, `get_promises`, `get_clip`, `create_task`, `add_event`, `draft_message`, plus any you add);
   - hybrid retrieval: vector plus keyword (FTS5), filters and reranking;
   - citations to a Call and timestamp;
   - query planning for questions like "what did the tile guy quote?" or "mailman";
   - guardrails against hallucinated answers;
   - latency targets;
   - how the caller brief and pitch mode reuse the same retrieval.
6. **Trust check design:** windowing and scoring for VoiceGuard on loudspeaker-re-recorded audio; scam-talk detection (lexicons and/or Gemini); the fusion rules that produce a Trust level; the liveness challenge flow; calibration and false-alarm handling.
7. **Frontend (Flutter):** a screen list with navigation, the in-call overlay, the widget, onboarding (permissions and Private-people selection), state management choice, and how BRAND.md maps to the Flutter theme.
8. **Models and APIs:** exact models and endpoints for Sarvam, Gemini and VoiceGuard. How VoiceGuard runs on device: runtime, the NNAPI or QNN execution provider, the choice between int8 XLS-R and AASIST-L, and the expected latency. Prompts or prompt outlines for the rewrite, summary, Promise extraction and agent steps. Cost estimates in ₹ for 100 calls a day.
9. **Managed services and infrastructure:** what you would add, if anything, and why.
10. **Build order for two people:** day by day for Dec 16–20, and what is left for the Dec 26–27 Final. Include who does what (Dev A / Dev B) and how to fake or stub anything risky for the demo.
11. **Top risks and fallbacks:** the 8–10 biggest, each with a concrete fallback.
12. **What makes this plan better:** 3–5 bullets on your most important design choices that another plan might miss.

## Rules
- Be concrete: name packages, endpoints, table fields, thresholds and numbers. Mark anything you're unsure about as **[verify]**.
- Keep it under about 5,000 words.
- Don't write application code beyond short snippets. Don't change any existing file. Write only your own output file.
