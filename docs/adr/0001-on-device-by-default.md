---
status: superseded by ADR-0003
---

# On-device by default; only text may go to the cloud, and only by opt-in

CallSathi handles people's phone calls, so the whole pipeline runs on the phone. That covers speech-to-text, the AI-voice model, embeddings and the language model that drives the memory agent. Call audio never leaves the device. A small on-device model is weaker than a cloud model on long calls and multi-step questions. So the user can opt in to sending **text only** (transcript passages and questions, never audio) to a cloud model for harder questions. The demo runs fully on device in airplane mode.

## Considered Options

- **Strictly offline:** rejected, because answers get noticeably worse on long calls with no way out.
- **Cloud-first during the prototype:** rejected, because the privacy claim is central to the pitch and to DPDP compliance, and the Final scores on-phone work.
