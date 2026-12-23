# The user can choose to check what a Saved contact is saying

Live speech-to-text normally runs only on calls with an Unsaved person, or with pitch mode on. That misses the cloned-boss scam, where a cloned voice calls from or claims a saved number. When VoiceGuard flags a call with a Saved contact as an AI voice, the overlay offers a one-tap "Check what they're saying". Only that tap starts streaming the call to Sarvam, so the full Trust check runs. CallSathi never starts it on its own.

The same tap has a second use, "Compare with past prices". It shows on speaker when a past call with this contact has an amount. It starts the same streaming, so a price said now can be compared with the last one. The button says that the audio goes to Sarvam.

## Consequences

- Build it at the Final only if time allows. Until then, the manual liveness challenge covers this case.
- Audio from a saved contact's call leaves the phone live only after the user asks. The first-run screen already says call audio goes to Sarvam.
