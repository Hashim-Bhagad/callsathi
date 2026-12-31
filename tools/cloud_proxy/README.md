# CallSathi cloud proxy

Public APKs send one app token to this Worker. It checks the route, token, limits and Fireworks model, then sets the provider key. Anyone with the APK can extract the app token. Keep spending limits on both provider accounts.

The Worker handles Fireworks chat and embeddings, Sarvam batch control requests, voice Ask (speech-to-text in translate mode) and the realtime WebSocket. Sarvam gives the phone signed storage URLs for batch audio and results. Those files bypass the Worker, except for the backup below.

## Set up and deploy

1. [Create a Cloudflare account](https://dash.cloudflare.com/sign-up), verify your email and choose a workers.dev subdomain in Workers & Pages. Use a dedicated, quota-limited key from each provider.
2. Generate an app token with 32 random bytes. For example, pipe `openssl rand -base64 32` into your password manager's secure input. Keep the value for the app build. Never put credentials in shell arguments, source files, CI logs or Wrangler vars.
3. From this directory with Node.js 24, run the checks, sign in to the intended account and deploy. On the first deploy the Worker rejects cloud requests until secrets are set. The migration creates the SQLite-backed Durable Object.

```sh
npm ci
npm run typecheck
npm test
npx wrangler login
npx wrangler deploy
npx wrangler secret put FIREWORKS_API_KEY
npx wrangler secret put SARVAM_API_KEY
npx wrangler secret put APP_TOKENS
```

Enter each value at the hidden prompt. You can also redirect stdin from a private file outside the repo. Use the Fireworks key, Sarvam key and app token respectively. Each [secret update](https://developers.cloudflare.com/workers/configuration/secrets/) takes effect immediately. Open `/healthz` at the HTTPS origin printed by Wrangler and check for `ok`. This only checks that the Worker runs. Test the cloud features separately before sharing the APK.

## The prepaid gateway

While the secrets `GATEWAY_URL` (no slash at the end) and `GATEWAY_API_KEY` are set, chat and embeddings go there before Fireworks. It speaks OpenRouter's format. `GATEWAY_MODELS` maps each Fireworks model ID the app sends to the same model there, so the APK does not change.

- Every request asks for hosts that neither store nor train on the text, and for Fireworks first among them.
- On a 401, 402, 403 or 404 (key refused, credit used up, or no host that fits) the Worker asks Fireworks and tries the gateway again a minute later. Other errors go to the app, which retries.
- `GATEWAY_DAILY_CAP` allows 1,000 requests per UTC day. After that Fireworks is asked.
- To stop using it, run `npx wrangler secret delete GATEWAY_API_KEY`.

## When Sarvam cannot take a recording

The app sends it to `/speech-to-text/backup/1`, and to `/2` if that fails. The Worker adds the key and the model from `STT_BACKUP_MODELS`, and passes the recording to the gateway as it arrives, without keeping it. The app sends base64 because only the gateway's JSON format carries the request for hosts that don't store audio.

- A recording can be 24 MB (32 MB as base64). `STT_BACKUP_DAILY_CAP` allows 30 requests per UTC day, about $2 if all were 13 minutes long.
- Without the gateway secrets the route answers 503, and the Call waits for Sarvam as before.

## When Fireworks has no credit

Fireworks answers 402 or 412 when the account is out of credit or suspended. The Worker then sends chat requests to `BACKUP_CHAT_MODEL` (GPT-OSS 120B) on [Workers AI](https://developers.cloudflare.com/workers-ai/platform/pricing/). Cloudflare gives every account 10,000 Neurons a day for free, and says it neither [keeps nor trains on](https://developers.cloudflare.com/workers-ai/platform/data-usage/) the text. No key is needed. Fireworks is asked again after a minute, so adding credit is enough to switch back.

This is an emergency backup. Tried on made-up calls on Dec 16, 2026:

| Feature | On the backup |
|---|---|
| Ask | 3 of 3 questions answered with the right Call, in about 4 s |
| Live scam check | 2 scam calls caught, 1 normal call left alone; 2 of the 3 answers came within the app's 4 s |
| After-call summary | 3 of 9 calls passed every check, against more than 9 in 10 on DeepSeek. It misses Promises, gets some weekday dates wrong, and once read ₹3,500 as ₹1,500 |

- A summary uses roughly 200 Neurons, so expect about 50 a day. After that the app gets a 503 and tries again later.
- Embeddings have no backup: vectors from another model would not match the stored ones. New Calls are not searchable by meaning until Fireworks is back.
- Other Fireworks errors (429, 5xx) are passed on, because the app already retries them.
- `BACKUP_DAILY_CAP` limits backup requests. On the Workers Paid plan it also limits cost. An empty `BACKUP_CHAT_MODEL` turns the backup off.

## Research search

`POST /research/search` takes one structured public price question (item, size, grade, city, unit) from the app and asks [Tavily](https://docs.tavily.com/documentation/api-reference/endpoint/search) once: Basic depth, up to 5 results, India first, page text on, generated answer and automatic settings off. The Worker builds the query itself from checked fields, so no call text or personal detail can be sent, and no URL from the app is ever fetched. It returns at most 5 sources of 20 short price or date lines each, with links cleaned of tracking parameters. The app decides which prices count. The contract is at the top of `packages/callsathi_core/lib/src/research/evidence.dart`.

- The route is off (503) until the secret `TAVILY_API_KEY` is set: `npx wrangler secret put TAVILY_API_KEY`.
- `TAVILY_DAILY_CAP` allows 20 requests per UTC day across all clients, retries included, about 600 a month inside Tavily's 1,000 free credits. Zero pauses it.
- If Tavily refuses the key or the plan is used up (401, 403, 432, 433), search pauses until the next UTC day. The pause is kept in memory only: after an idle spell or a deploy (a new key, for example), the next search asks Tavily again, and that request counts towards the cap.
- Nothing is cached or logged beyond route, status, latency and provider. To stop it, run `npx wrangler secret delete TAVILY_API_KEY`.

## Build the APK

In `app/`, copy `dart_defines.example.json` to the ignored `dart_defines.json`. Set `CLOUD_BASE_URL` to the Worker's HTTPS origin, without a path. Put the **same single app token** in both `FIREWORKS_API_KEY` and `SARVAM_API_KEY`. Never put provider keys in the public APK. An empty origin selects the providers directly. Empty key fields turn cloud features off.

```sh
flutter pub get
flutter build apk --profile --target-platform android-arm64 --dart-define-from-file=dart_defines.json
```

## Rotate credentials

- To **rotate a provider key**, create a replacement, run the matching `wrangler secret put` command above, verify it works, then revoke the old key. The APK stays the same.
- To **rotate the app token**, set `APP_TOKENS` to the old and new values separated by a comma. Ship the next APK with the new value. Remove the old value once old builds can lose access. Removing a leaked token immediately cuts off every build that carries it.

## Limits and privacy

Edit [wrangler.jsonc](wrangler.jsonc) and run `npx wrangler deploy` to change limits or models.

- The two [rate limits](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/) allow 120 REST calls and 12 WebSocket connects per IP per minute. Cloudflare applies them locally at each location. Use distinct namespace IDs that are free in your account.
- `FIREWORKS_DAILY_CAP` and `SARVAM_DAILY_CAP` allow 2,000 and 5,000 upstream requests per UTC day across all clients. Set a cap to zero to pause that provider. Failed upstream attempts count. One socket counts once regardless of its length. These limits do not cap audio minutes or model tokens.
- `CHAT_MODELS` and `EMBEDDING_MODELS` list the allowed Fireworks IDs for each route. Keep them in sync with `FireworksModels` in the core.
- `maxBodyBytes` in [src/index.ts](src/index.ts) caps each POST at 2 MiB, including streamed bodies. A 30 s voice Ask clip at 32 kbit/s is about 120 KB before file and multipart overhead.
- SQLite stores only UTC dates and request counts per provider. Worker code logs only route class, status, latency and provider (`gateway` or `cloudflare` when one of those answered). Leave automatic request logs and traces off. Never capture raw requests or URLs in a live tail. The realtime query may include terms from Notes.

Tests run locally in the Workers pool with mocked providers and placeholder credentials. They need no account.
