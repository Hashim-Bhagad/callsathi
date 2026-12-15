# CallSathi cloud proxy

Public APKs send one app token to this Worker. It checks the route, token, limits and Fireworks model, then sets the provider key. Anyone with the APK can extract the app token. Keep spending limits on both provider accounts.

The Worker handles Fireworks chat and embeddings, Sarvam batch control requests, voice Ask (speech-to-text in translate mode) and the realtime WebSocket. Sarvam gives the phone signed storage URLs for batch audio and results. Those files bypass the Worker.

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
- SQLite stores only UTC dates and request counts per provider. Worker code logs only route class, status, latency and provider. Leave automatic request logs and traces off. Never capture raw requests or URLs in a live tail. The realtime query may include terms from Notes.

Tests run locally in the Workers pool with mocked providers and placeholder credentials. They need no account.
