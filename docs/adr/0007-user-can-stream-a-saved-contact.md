# The user can choose to check what a Saved contact is saying

Live speech-to-text normally runs only on calls with an Unsaved person, or with pitch mode on. That misses the cloned-boss scam, where a cloned voice calls from or claims a saved number. When VoiceGuard flags a call with a Saved contact as an AI voice, the overlay offers a one-tap "Check what they're saying". Only that tap starts streaming the call to Sarvam, so the full Trust check runs. CallSathi never starts it on its own.

The same tap has a second use, "Compare with past prices". It shows on speaker when a past call with this contact has an amount. It starts the same streaming, so a price said now can be compared with the last one. The button says that the audio goes to Sarvam.

## Update, December 2026: a standing yes per person

A tap on every call is too late for the price that is said in the first minute. The user can now say yes once for a person, and every later call with them streams from the start. CallSathi still never starts it on its own: with no answer, a Saved contact's call streams nothing.

- The yes is given in one of four places: the call card after a tap ("Do this on every call with Ramesh"), the page of a call where business was talked ("Help me on calls with Ramesh?"), the person's own page, or Settings > Help during calls. Each says that the audio goes to Sarvam.
- CallSathi asks only about Saved contacts with a price and an item, or a promised day, on a real call. It never asks about family and friends by role, after a warning, or about a Private person. After "Not now" it waits 30 days, and after two it stops asking.
- Turning it off during a call stops the live text at once. A warning already given stays.
- The answer is one row in `meta`, `live_help:<person id>`. It is deleted with the person, since ids can be reused. A Private person is never streamed, whatever is stored.
- "Check words on every call" still covers everyone.

## Consequences

- Build it at the Final only if time allows. Until then, the manual liveness challenge covers this case.
- Audio from a saved contact's call leaves the phone live only after the user asks, for that call or for that person. The first-run screen already says call audio goes to Sarvam.
