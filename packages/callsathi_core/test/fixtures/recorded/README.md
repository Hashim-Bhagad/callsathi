# Recorded API responses (SPEC TD-21)

Real Fireworks AI and Sarvam responses, recorded once on **15 Dec 2026**
(07:30 UTC) through the real adapters. `test/recorded_fixtures_test.dart`
replays them offline through `FireworksClient`, `validateDigest`,
`ScamConfirmer` and `SarvamBatchClient` on an injected `MockClient`, so the
parsing code is tested against what the APIs actually return.

All inputs are synthetic (`scenarios.dart`): the demo tile-order call between
Suresh (the User) and Ramesh, and the demo "SBI head office" scam call. The
audio is 4 ElevenLabs demo lines (`brag-output/work/voice/lines/b3, b4, b6,
b7.wav`) joined into one 19.7 s, 16 kHz mono WAV. No real person, number or
user data.

| File | Endpoint | Model | What it shows |
|---|---|---|---|
| `ask_tool_call.json` | chat/completions with the 9 Ask tools | `accounts/fireworks/models/deepseek-v4p1-flash` | 2 parallel tool calls (`get_contact`, `search_calls`), `reasoning_content` on the message, `finish_reason: tool_calls` |
| `ask_final_answer.json` | chat/completions, second round, no tools | same | plain answer citing `[[p:88]]` |
| `digest.json` | chat/completions, `json_schema` `call_digest`, `reasoning_effort: low` | same | a digest that passes `validateDigest` (32.6 s) |
| `embeddings.json` | embeddings, 2 texts, `dimensions: 768` | `fireworks/qwen3-embedding-8b` (the response says `accounts/fireworks/models/qwen3-embedding-8b`) | two full 768-d vectors |
| `confirm.json` | chat/completions, `json_schema` `scam_confirmation`, `reasoning_effort: low`, `max_tokens: 1500` | `accounts/fireworks/models/glm-5p3-flash` | the Live check answer (1.9 s, 0 reasoning tokens) |
| `confirm_default_effort_truncated.json` | same, no `reasoning_effort`, `max_tokens: 600` (the code before this fix) | same | all 600 tokens spent in `reasoning_content`, `content: null`, `finish_reason: length` |
| `confirm_effort_none_rejected.json` | same, `reasoning_effort: none` | same | 400: "GLM-5.3 is a thinking-only model" |
| `sarvam_batch.json` | Batch STT: create, upload-files, S3 PUT, start, status, download-files, S3 GET | `saaras:v4`, `codemix`, diarization, 2 speakers, `hi-IN` | the 7 steps in order, ending with the diarized `0.json` |

Each file holds `recorded_at`, the model, and per exchange: `method`, `url`,
a short `request` summary (message roles and lengths, tool names, schema
name; never the prompt text or headers), `status`, `elapsed_ms` and the
response `body`. Signed storage URLs keep host and path only (`?REDACTED`).
No request or response headers are stored.

## Re-record

From `packages/callsathi_core`, with both keys in the environment (never on
the command line in plain text, never in a file here):

```
FIREWORKS_API_KEY=... SARVAM_API_KEY=... dart run tool/record_fixtures.dart /path/to/synthetic.wav
```

`RECORD_ONLY=ask,digest,embed,confirm,stt` limits the run to some steps. A
full run is about 12 calls (5 Fireworks, 5 Sarvam, 2 storage transfers).
The two `confirm_*` failure fixtures are kept by hand; the recorder only
writes `confirm.json`. After re-recording, check that no key leaked:

```
grep -rlE 'Bearer|api-subscription-key|X-Amz-' test/fixtures/recorded/ || echo clean
```

Model answers change between runs, so a re-record can need the replay test's
content assertions (tool names, amounts, the citation) updated.
