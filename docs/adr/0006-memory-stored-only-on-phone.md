# Call memory is stored only on the phone, though cloud APIs process it

Transcripts, English rewrites, embeddings, People and Promises are kept in an encrypted database on the phone. There is no backend database. Cloud APIs (Sarvam for speech, Gemini for the agent and embeddings) process data in transit but don't store it on our side. This keeps the privacy story honest now that processing happens in the cloud, and a team of two doesn't have to run a backend. The trade-off: memory doesn't sync between devices, and losing the phone loses the memory. Export or backup is future work.

## Consequences

- Transcript text goes to Google's Gemini API for summaries, rewrites, embeddings and the agent. IDEA.md, the deck and the first-run screen must say so, next to the Sarvam line.
- Use a paid Gemini key for any real call. Free-tier data may be used to improve Google's products.

## Amendment, Dec 14 2026: language models moved to Fireworks AI (ADR-0009)

- Transcript text now goes to Fireworks AI, not Gemini, for rewrites, summaries, embeddings and the agent.
- Fireworks doesn't log or store prompts or outputs for open models by default. CallSathi uses neither the Batch API nor the Responses API, which do store data.
- IDEA.md, the deck and the first-run screen must say "transcript text goes to Fireworks AI, which doesn't store it", next to the Sarvam line.
- The paid-key rule above applies again only if the team falls back to Gemini.
