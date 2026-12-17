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

## Amendment, December 17: two backups after a call

Sarvam stays first. When it refuses a Call, or a step fails twice (it answers 429 both when busy and when its credit is used up), public builds send the recording through the key proxy and the prepaid gateway of ADR-0009 to Microsoft MAI-Transcribe 2.5, then to ElevenLabs Scribe v2. Both label the speakers, and every request asks for hosts that neither keep nor train on the audio. What the gateway itself logs is not known.

We scored both on 40 public clips cut to 8 kHz phone quality, 10 for each language (FLEURS for Hindi, Marathi and Tamil, MonsoonASR for Hindi mixed with English). These are single speakers, not phone calls.

| Words wrong | Hindi | Marathi | Tamil | Mixed | Price an hour |
|---|---|---|---|---|---|
| MAI-Transcribe 2.5 | 5.2% | 17.2% | 17.2% | 4.8% | $0.10 |
| Scribe v2 | 11.3% | 15.1% | 20.0% | 5.8% | $0.27 |

Many of the Marathi and Tamil errors are spelling: 3 to 9% of letters are wrong. Sarvam was not run on these clips.

- One request takes 24 MB, about 13 minutes of the app's own WAV and much more of a dialer's m4a. Longer recordings, and dialers that save AMR or 3GP, still wait for Sarvam.
- The live transcript during a call has no backup.
- Microsoft's model cannot be told that there are two people, so it may find more.
- The first-run screen and Settings name both companies.
