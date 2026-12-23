# Ask lab

Runs two parts of the app on a laptop, over made-up calls: the Ask agent, and the summary the app writes after a call. A change to a prompt, a model or the agent loop can be scored before it reaches the app. It is for development only and is not part of the APK.

- **Genkit page:** ask a question and see each model call and tool, with the time it took.
- **promptfoo:** asks 34 fixed questions in English, Hindi, Marathi, Tamil and mixed language, and scores the answers. A second set of 32 calls scores the after-call summary.

The Sample calls are invented (`packages/callsathi_core/lib/src/testing/sample_memory.dart`). So are the 32 calls in `evals/calls.yaml`. They are sent to Fireworks AI with your key. No real call is ever used here.

## Set up once

Needs Flutter (for Dart) and Node 24.15 or newer.

```bash
cd tools/ask_lab
dart pub get
npm ci --ignore-scripts
```

You also need a Fireworks key, in `FIREWORKS_API_KEY` or in a file that `FIREWORKS_KEY_FILE` names. Keep that file outside the repo.

## Score the agent

```bash
FIREWORKS_KEY_FILE=/path/to/key ./run_evals.sh
```

It starts the agent, asks every question, prints a pass table and keeps the details in `out/ask.json`. `npm run view` opens them in a browser.

| Option | What it does |
|---|---|
| `--repeat 3` | Asks every question three times. The model does not answer the same way twice, so use this to compare two versions. |
| `--filter-pattern '^hi-'` | Only some questions |
| `--filter-metadata category=date` | Only one category |

An answer passes when all of these hold:
1. **Fixed checks** (`evals/checks.cjs`): the outcome, the cited Call, the amounts and dates, any draft, no "(unverified)" mark on a right number, and under 8 seconds.
2. **A second model** (GLM 5.3 Flash) agrees that it matches the written answer. The agent itself runs on DeepSeek, so it never grades its own work.

## Score the after-call summary

```bash
FIREWORKS_KEY_FILE=/path/to/key npm run eval:digest
```

Each of the 32 calls goes through the app's own summary step and is saved in an empty Memory. The fixed checks (`evals/digest_checks.cjs`) compare the Promises (who owes, how much, by when), amounts, dates, speakers and scam signals with the truth written next to each call. The second model reads the summary and the English text. The options above work here too.

First score, 16 December 2026, on the first 20 calls, three times each: 50 of 60 summaries fully right, 40 of 44 Promises right and 8 wrong or extra, about 24 seconds each. The app was not changed for it, so later changes compare with this.

## Watch one question

```bash
export FIREWORKS_API_KEY="$(cat /path/to/key)"
npm run dev
```

Open the page it prints and run the `ask` flow with `{"question": "What did the tile guy quote?"}`.

For a summary, run the `digest` flow with the `vars` of any call in `evals/calls.yaml`, as JSON. Its trace holds the whole prompt and reply, so never send it a real call.

## Good to know

- "Now" is always Wednesday, 16 December 2026, 18:00 in India, so "yesterday" means the same thing on every run.
- The server listens on this computer only (`127.0.0.1:3401`).
- promptfoo's usage reports, sharing, update checks and cloud features are off. The Genkit command line has its own switch: `npx genkit config set analyticsOptOut true`.
- CI runs `dart test` and the test of the summary checks, which need no key. The scoring needs a key, so it is run by hand.
