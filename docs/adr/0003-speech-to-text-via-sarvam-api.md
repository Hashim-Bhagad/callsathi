# Speech-to-text runs on Sarvam's cloud API, so call audio leaves the phone

Calls mix Hindi, Marathi or Tamil with English inside a sentence, over 8 kHz phone audio. No open on-device model is built for that. Sarvam's Saaras v4 API is: it supports code-mixing, is tuned for telephony, has speaker diarization, streaming over WebSocket, and keyterm prompting. Sarvam Edge, their on-device version, is only offered to phone makers through a commercial partnership. So speech-to-text runs on the Saaras v4 API, live during calls and after them. This supersedes ADR-0001's promise that audio never leaves the device. The pitch can no longer claim fully offline operation or include an airplane-mode demo.

## Considered Options

- **Open on-device model (IndicConformer through sherpa-onnx):** rejected. It isn't streaming, isn't tuned for phone audio, and has no evidence of handling code-mixing.
- **Hybrid (on-device by default, Sarvam with opt-in):** rejected in favour of one pipeline with the best quality.
- **Sarvam Edge:** not available to us. Worth asking Sarvam about as a future partnership, which would restore on-device operation.

## Consequences

- Price is ₹0.49 per minute of audio on the pay-as-you-go plan, and new accounts get 100 free credits.
- With no network, there are no live transcripts. After-call transcription has to wait for the network.
- The first-run screen must tell the user that call audio is sent to Sarvam for transcription.
