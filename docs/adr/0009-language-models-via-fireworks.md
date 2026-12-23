# Language models and embeddings run on Fireworks AI, behind an OpenAI-compatible client

The digest, the live scam confirmation, the memory agent and the search embeddings were planned on Google's Gemini API. The team is moving them to Fireworks AI's serverless open models. This record keeps four things from the earlier plan:
- speech-to-text still runs on Sarvam (ADR-0003);
- VoiceGuard still runs on the phone (ADR-0005);
- Memory is still stored only on the phone (ADR-0006);
- the agent design (tools, hybrid retrieval, citation checks, drafts that the User confirms) is unchanged.

## Why

- **Privacy.** Fireworks doesn't log or store prompts or outputs for open models unless the account opts in. This is its zero-data-retention default, checked Dec 14, 2026. With Gemini we needed a paid key to stop Google using call text. Exceptions:
  - Fireworks' Batch API and Responses API store data, so CallSathi uses neither.
  - Prompt caching may hold prompt data in volatile memory for a few minutes.
- **Cost.** At the plan's volume of 100 calls a day:
  - language models plus embeddings come to about ₹31 a day, against about ₹170 for Gemini 3.8 Flash at its Jan 1, 2027 prices;
  - the daily total including Sarvam drops from about ₹390 to about ₹250.
- **One interface.** Fireworks serves the OpenAI chat-completions API: tool calling with standard `tool_call_id`s, and JSON output through `response_format` `json_schema`. Gemini 3.x had a thought-signature replay rule; that rule goes away.

## Models (provisional until the Dec 18 evaluation)

| Job | Model on Fireworks | Price per 1M tokens, Dec 14 |
|---|---|---|
| Digest and memory agent | DeepSeek V4.1 Flash (`accounts/fireworks/models/deepseek-v4p1-flash` **[verify id]**) | $0.30 in, $1.20 out |
| Live scam confirmation and chips | GLM 5.3 Flash (`accounts/fireworks/models/glm-5p3-flash`, function calling supported) | $0.15 in, $0.50 out |
| Embeddings | Qwen3 Embedding 8B (`fireworks/qwen3-embedding-8b`), with `dimensions: 768` | $0.10 |

- Endpoints: `https://api.fireworks.ai/inference/v1/chat/completions` and `/embeddings`, with a bearer API key.
- Alternates to try if a model fails the evaluation: GPT OSS 120B ($0.15 / $0.60) for the live check, GLM 5.3 or Kimi K3.1 Pro for the agent.

## How it is used

- **One `LlmClient` port in the core, with an OpenAI-compatible adapter.** Use `openai_dart`, or LangChain.dart's `langchain_openai` pointed at the Fireworks base URL, as the HTTP client only. LangChain's vector stores, memory classes and agent executor are not used, and neither is LangGraph (no usable Dart port). The agent loop, retrieval and guardrails stay in our own Dart.
- **Embeddings:** Qwen3 Embedding takes its task as an instruction on the query side:
  - queries: `Instruct: Given a question about the User's phone calls, retrieve the call passages that answer it\nQuery: <English query>`;
  - documents: embedded as plain text (title line, rewrite, keywords).
  - Normalise the vectors before storing them, so cosine similarity is a dot product.
  - Vectors from different embedding models must never share a table: the processing version records the model, and a change re-embeds.

## Considered options

- **Stay on Gemini.** Its Indic-language quality is proven, but it costs more and keeps call text with Google unless the key is paid. It stays as the fallback: if a Fireworks model fails the Dec 18 evaluation, the same port takes a Gemini adapter, and the privacy wording reverts.
- **LangChain.dart or LangGraph as the agent framework.** Rejected. Our citation, number and confirm-before-action rules must stay plain, testable Dart. Our retrieval needs encrypted SQLite with FTS5 and sqlite-vec, which LangChain.dart has no store for. LangGraph has no usable Dart port.
- **Fireworks for speech-to-text too.** Not chosen. Sarvam is built for code-mixed Indian telephone audio and has speaker separation (ADR-0003).

## Consequences

- **Quality is the open risk.** Before committing, the Dec 18 evaluation must show that a Fireworks model, on the 15-call set:
  - writes faithful English rewrites that keep every name, amount and date;
  - extracts correct Promises;
  - returns valid JSON for the digest schema;
  - completes two-round tool calls with correct `[[p:ID]]` citations;
  - confirms live scam talk in under 4 s, with "who said it" right;
  - lets "mailman" retrieve the dakiya.
- **Wording everywhere:** "transcript text goes to Fireworks AI, which doesn't store it". This applies to IDEA.md, the deck and the first-run screen. Do not claim that Fireworks runs on the phone.
- **The API key ships in the APK** for the hackathon, quota-capped and rotated after the event. A key proxy is needed before any public release.
- **Ask the organisers** whether the hackathon's AI credits are Fireworks credits.

## Amendment, Dec 15 2026: the HTTP client

The User chose `langchain_openai` as the HTTP client, which the decision above allows.
- **Chat:** `FireworksClient` sends every request through `ChatOpenAI`.
- **Embeddings:** `openai_dart`, the client underneath `langchain_openai`, sends them. `OpenAIEmbeddings` drops each vector's index, so it cannot keep the order.
- **Not changed:** the `LlmClient` and `EmbeddingApi` ports, the agent loop, retrieval and guardrails stay plain Dart. No LangChain chains, memory, vector stores or agents are used.
- **Errors:** a small transport wrapper keeps the old error mapping. It also stops the SDK's own retries, so the Live check's 4 s budget is not stretched.
- **Two request changes,** both confirmed against the real API on Dec 15:
  - The token cap is sent as `max_completion_tokens`. Fireworks enforced a 16-token cap.
  - An assistant message with tool calls carries `content: ""`. A two-round Ask with parallel tool calls answered.

## Update, Dec 15 2026

Public APKs use a [Cloudflare Worker](../../tools/cloud_proxy/README.md) for Fireworks and Sarvam. The APK carries a revocable app token. Provider keys stay in Worker secrets. The Worker stores only daily request counts per provider.

## Amendment, Dec 16 2026: Genkit runs the agent loop

The User decided to move the Ask agent's loop to Genkit Dart and remove LangChain. See [GENKIT_PORT.md](../planning/GENKIT_PORT.md) for the full design.
- **Agent loop:** Genkit Dart 1.0.3 (stable API only) runs the Ask agent's loop through the unchanged `LlmClient` port. The Digest, live Trust check, live summary and embeddings still call `LlmClient` and `EmbeddingApi` directly.
- **HTTP client:** `openai_dart` 14.0.0 is the HTTP client for chat and embeddings. `langchain_core` and `langchain_openai` are removed.
- **Why not `genkit_openai`:** version 1.0.3 sends `strict: false`, uses a fixed schema name, drops reasoning fields and fails on broken tool arguments.
- **What stays ours:** retrieval, guardrails and draft-only actions stay our own Dart, along with the Private person gate.
- **Not used:** Genkit's experimental agents and sessions are not used, and neither is code generation.
- **Release settings:** shipped code constructs `Genkit(isDevEnv: false, promptDir: null)` with literal values, so it starts no dev server, reads no prompt files and exports no traces. It keeps `traceText` off, never calls `.shutdown()` on a Genkit instance and avoids `io.dart`, `telemetry.dart`, `client.dart` and `experimental*.dart`.
- **Evals:** `tools/ask_lab` serves the Ask agent locally as a Genkit flow and runs promptfoo evals over made-up Sample calls. It never ships in the app.

## Amendment, Dec 17 2026: the hackathon credit comes first

The Round 2 credit is a gateway run by Reskilll in front of OpenRouter. It has the same three models, so prompts and stored vectors stay valid (Qwen3 Embedding 8B at 768 dimensions).
- **Order in the Worker:** the gateway while the `GATEWAY_API_KEY` secret is set, then Fireworks, then the free Workers AI model for chat only.
- **Privacy:** every gateway request asks for hosts that neither store nor train on the text (`provider: {data_collection: "deny", zdr: true}`), Fireworks first. Reskilll and OpenRouter also handle the request on the way. What Reskilll logs is not known, so use made-up calls only until it is.
- **Wording:** the "Wording everywhere" line above no longer holds. The first-run screen says transcript text goes to online AI hosts that say they don't store it. Go back to the old line only if Fireworks is the only provider again.
- **Spending:** the Worker stops asking the gateway after `GATEWAY_DAILY_CAP` requests in a UTC day.
