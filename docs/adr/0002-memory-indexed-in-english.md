# Memory is searched through English rewrites; original transcripts are kept as spoken

Calls are in mixed languages: Hindi, Tamil or Marathi with English, often within one sentence. Speech-to-text writes this in mixed or native script. So searching the raw transcript fails when the user types "mailman" and the caller said "dakiya" or "postman wala". Each stretch of a call is therefore rewritten into short English, and Memory search and the agent work on those rewrites. The original transcript is kept unchanged for quotes and Proof clips. All of CallSathi's output (answers, summaries, recaps) is in English for v1.

## Consequences

- Changing the rewrite prompt or model means re-processing every stored call.
- Quotes shown to the user come from the original transcript, never from the rewrite.
