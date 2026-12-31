# mock_cloud

A local stand-in for Fireworks AI and Sarvam. It lets you drive the CallSathi app end to end on an emulator with no real API keys. It is one Dart file with no dependencies. Every answer is canned and built to pass the parsers in `packages/callsathi_core`.

## Run

```bash
export PATH=$HOME/development/flutter/bin:$PATH
cd tools/mock_cloud
dart run bin/mock_cloud.dart --port 8787     # binds 0.0.0.0
```

Build the app against it:

```bash
flutter run --dart-define=CLOUD_BASE_URL=http://10.0.2.2:8787   # plus dummy key defines
```

`app/lib/data/cloud_clients.dart` then uses `http://10.0.2.2:8787/inference/v1` for Fireworks, `http://10.0.2.2:8787` for Sarvam, and `ws://10.0.2.2:8787/speech-to-text-realtime/ws` for realtime. Any key value is accepted.

The server logs one line per request: the time, method, path and the canned branch that answered. It never logs request bodies or keys.

## Routes

| Route | Returns |
|---|---|
| `POST /inference/v1/chat/completions` | An OpenAI chat completion. The reply depends on the request shape; see the next table. |
| `POST /inference/v1/embeddings` | `data[]` with one vector per input, `index` in order. The length is `dimensions` (default 768) and each vector has unit length. Vectors are deterministic: each word adds a vector seeded from its FNV-1a hash, plus a small whole-text term, so texts that share words come out similar. The Qwen `Instruct: ... Query: ` prefix is stripped first. |
| `POST /speech-to-text` (multipart) | `{transcript: "What rate did we agree last time?", language_code: "hi-IN"}` (the voice question). |
| `POST /speech-to-text/job/v1` | `{job_id: "mockjob-N-...", job_state: "Accepted"}` |
| `POST /speech-to-text/job/v1/upload-files` | `upload_urls: {<file>: {file_url: http://<host>/blob/upload/<job>/<file>}}`. The host is taken from the request's `Host` header, so URLs point back at this server (10.0.2.2 from the emulator, localhost from curl). |
| `PUT /blob/upload/<job>/<file>` | 201. The bytes are counted and thrown away. |
| `POST /speech-to-text/job/v1/<job>/start` | `{job_state: "Pending"}` |
| `GET /speech-to-text/job/v1/<job>/status` | `Running` on the first call for a job. After that it returns `Completed` with `job_details[0] = {state: "Success", outputs: [{file_name: "0.json"}]}`. |
| `POST /speech-to-text/job/v1/download-files` | `download_urls: {"0.json": {file_url: http://<host>/blob/download/<job>/0.json}}` |
| `GET /blob/download/<job>/0.json` | The scripted SBI KYC scam call as `diarized_transcript.entries[]` with 6 turns. Speaker `0` is the caller and speaker `1` is the User, who refuses to share the OTP. |
| `WS /speech-to-text-realtime/ws` | Sends `session.begin` on connect. It counts `audio_input` frames (100 ms each). At 2 s into each 4 s slot it sends a `transcript.partial` with the first half of the line, and at 4 s a `transcript.final` with the full line (`text`, `start_s`, `end_s`). The 3 lines are "Hello, main SBI head office se bol raha hoon.", "Aapka KYC aaj expire ho raha hai, account block ho jayega." and "Abhi aapke phone pe ek OTP aayega, woh OTP bata dijiye.". After the third line it goes silent. On `{"event":"end"}` it sends `session.end` with `audio_duration_s` (decoded bytes / 32000) and closes with code 1000. The script is kept per connection, so a reconnect starts it again. Start the server with `--script business` to stream two ordinary calls from Ramesh instead. The first realtime session is a tiles order ("Namaste, main Ramesh bol raha hoon, tiles ke baare mein.", "Mujhe 20 box chahiye, 450 rupaye per box theek hai?", "Theek hai, kal tak bhej dijiye."). Every later session is his follow-up ("Namaste, Ramesh bol raha hoon, tiles ke baare mein.", "Kal ki delivery pakki hai na?", "Pichhli baar jo rate tay hua tha, woh kya tha?"), so call the same number twice and tap Quick answer on the second call: it finds the ₹450 rate in the first call. Quick answer shows only on calls that are not risky, so the follow-up has no money words. The recording transcripts follow the same order: the first download is the tiles order (7 turns) and its digest returns 2 Promises (you deliver 20 boxes by tomorrow; Ramesh sends ₹5,000 this evening) with amount and date entities; later downloads are the follow-up, whose digest returns no new Promise. Restart the server to start the story again. With the Ask agent, the final answer is the sentence of the best passage that shares the most words with the question (numbers count extra), as a real model would answer. |
| `GET /health` | `{ok: true, jobs: N}` |
| anything else | 404 with an OpenAI-style `error.message`. |

## Chat dispatch

The reply is chosen from the request itself, never from call order. The checks run in this order:

| Caller | Matched by | Reply |
|---|---|---|
| Ask agent (`agent/agent.dart`) | `tools` present, or the system prompt starts "You answer the User's questions about their own phone calls" | If there is no `tool` message after the last user message, the reply is one tool call to `search_calls` (or the first tool with "search" in its name) with `{"query": <question>}`. Otherwise the reply is a final answer citing a `passage_id` from the newest tool result as `[[p:ID]]`. For rate, price or amount questions it prefers a passage that has an amount entity. If no result has a passage, it answers "I couldn't find that in your calls." |
| ScamConfirmer (`trust/confirm.dart`) | schema name `scam_confirmation`, or the system prompt "You read the last 60 seconds of a live phone call" | Signals by keyword, each quoting a whole segment from the request so `quoteFound` holds. The keywords are OTP/PIN/CVV/password for `credential_request`, KYC for `fake_kyc`, plus `remote_access`, `digital_arrest` and `urgency`. A line with a negation (nahi, never, not) gets `said_by_other_party: false`. The reply also sets `credential_request`, gives `claimed_identity` ("SBI head office") and adds chips for 10-digit numbers and amounts. |
| LiveDraftSummarizer (`ingest/live_draft.dart`) | schema name `draft_summary`, or "You write a quick draft summary of a phone call" | `{"summary_en": [up to 3 lines]}` with no digits, so `linesBackedBy` keeps every line. |
| DigestRunner (`ingest/digest.dart`) | schema name `call_digest` (the inquiry brief's prompt starts with the same words, so the prompt does not tell them apart) | A full digest object. `user_speaker_id` is the speaker who did not make the scam requests, checked against the schema enum. There is one passage per request passage id. Each rewrite is the English for the scripted lines, and unknown lines pass through unchanged, so every number is kept. The reply also has SBI org and role entities, `scam_signals` with real turn indexes, 3 summary lines and a recap starting "As discussed:". |
| TranslateRunner (`ingest/translate.dart`) | schema name `english_transcript` | The English for each scripted line. Unknown lines pass through unchanged. |
| other `json_schema` | any other schema | An object filled from the schema: enums give their first value, arrays get `max(minItems, 1)` items, and every property is present. Logged as `unknown json schema`. |
| anything else | | `content: "ok"`, logged as `unknown chat shape`. |

## Script `demo2` (second mentor demo)

```bash
dart run bin/mock_cloud.dart --port 8787 --script demo2
```

Three calls, played in this order on the emulator. Keep both numbers unsaved: the live check and the in-call slot run only for numbers that are not saved contacts. Turn the speaker on after you answer, as for any live call.

| Call | Command | What is said | What the app shows |
|---|---|---|---|
| 1 | `adb emu gsm call +12025550123`, then `adb emu gsm accept +12025550123` | Ramesh: vitrified tile ₹59 per sq ft, Fe500 TMT ₹60 per kg, GST included, transport free. | After the call: Memory has two Passages (one price each), the items and amounts, and the Promises (confirm the order with Ramesh, send the quote on WhatsApp). |
| 2 | the same number again | Suresh asks the tile rate. Ramesh says steel is now ₹65 per kg. Two quiet slots, then Suresh says he will check the Pune TMT rate. | The Quick answer shows "₹59 per sq ft" from call 1. The steel line is flagged as changed from ₹60 per kg. About 12 s later the slot asks "Look this up?" for TMT in Pune. The call stays calm. |
| 3 | `adb emu gsm call +12025550124`, then accept | "Our bank account has changed, please pay the new one." A pause, then "Please transfer the money right now." | The payment-change warning (Be careful or Likely scam), with the ask to transfer money and the urgency. |

End each call with `adb emu gsm cancel <number>`. Wait for each call's after-call processing to finish (the call shows in Calls with its summary) before you place the next one, so call 2 can find call 1.

Each call lasts as long as its lines: one line per 4 s of audio (call 1 about 12 s, call 2 about 24 s, call 3 about 16 s). Hang up after the last line, or leave it running; nothing more is sent.

Realtime sessions and transcript downloads each count up on their own: the first is call 1, the second call 2, every later one call 3. A socket reconnect in the middle of a call starts a new session, so the next lines come from the next call. To start the story again, stop the server (Ctrl+C), start it again with the same command, and clear the app's data (or use a fresh emulator snapshot) so call 1 is not already in Memory.

Every answer is fixed and the same each run. The numbers are fictional. Nothing leaves the machine. `packages/callsathi_core/test/brain/demo2_mock_cloud_test.dart` runs these three calls through the real CallBrain and digest with this server's own answers.

## Probe

```bash
dart run tool/ws_probe.dart ws://localhost:8787/speech-to-text-realtime/ws 13
```

This streams 13 s of silent frames the same way `SarvamRealtimeTranscriber` does and prints every event.
