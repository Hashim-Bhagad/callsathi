# Only the VoiceGuard model runs on the phone; all other AI goes through cloud APIs

Speech-to-text uses Sarvam's API (ADR-0003). The memory agent, the English rewrites and the search embeddings also use cloud APIs, not on-device models. The one model that runs on the phone is our fine-tuned VoiceGuard AI-voice detector, so the trust check still has a voice signal with no network. The team chose this for build speed and quality. On-device Indic language models and speech-to-text were weaker and much more work to integrate. This replaces the rest of ADR-0001.

## Consequences

- The Final scores "use of AI and the phone" and HackTracker's view of on-phone AI. Our on-phone AI story is one model (VoiceGuard, on the NPU if the iQOO 16 runs it there, otherwise on the CPU) plus heavy use of phone features: accessibility, overlays, SMS, telephony and the widget.
- Without a network, only the AI-voice part of the trust check works. Everything else waits until the network returns.
- The pitch must not claim offline operation or that audio stays on the phone.
