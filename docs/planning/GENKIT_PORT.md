---
title: Port the Ask agent to Genkit Dart, with promptfoo evals
status: built and scored on Dec 16; brought up to date with main and merged on Dec 23 at the User's request
date: 2026-12-16
decided_by: the User, Dec 16 2026
replaces: the "Amendment, Dec 15 2026" of ADR-0009 (langchain_openai as the HTTP client), once merged
---

# Port the Ask agent to Genkit Dart

Terms follow the glossary: User, Person, Call, Passage, Note, Promise, Task, Memory, Trust check.

## Why

- **A maintained framework runs the agent loop.** Today `AskAgent` has its own loop. Genkit Dart 1.0 is stable, open source (Apache-2.0) and made by Google. It calls the model, runs the tools in order and stops at a limit.
- **We can see each step.** With Genkit's developer page, every Ask turn over the made-up Sample calls shows the model calls, the tools and the time each one took.
- **We can measure the answers.** promptfoo asks a fixed set of questions and scores the answers, so a change to a prompt, a model or the loop gets a number.
- **One dependency less to fight.** LangChain was only the HTTP client. It goes away.

## Scope

**In:**
1. Evals for the Ask agent, and a score for today's agent before anything changes.
2. `FireworksClient` without LangChain.
3. The Ask agent's loop on Genkit.
4. Tests, a CI job for the lab, and the docs that name LangChain.
5. The date bug in the number check (found by the lab, fixed after the port so the scores stay comparable).

**Out:**
- The Digest, the live Trust check, the live summary and the search embeddings keep calling the `LlmClient` and `EmbeddingApi` ports directly. Each is one request with no loop, so Genkit adds nothing there.
- Genkit's agents and sessions (still experimental), its retry step, and any code generation.
- Hiding private details before text goes to Fireworks. The design is at the end; it is a separate decision.

**`main` was not touched while this was built.** The User said yes to the merge on Dec 23.

## What must not change

The existing tests are the contract. None may be weakened or removed to make the port pass.

- Public API: `AskService`, `AskAgent`, `AskRun`, `AskAnswer`, `AskOutcome`, `AgentStep`. The app needs no change.
- The ports, the fakes, the DTOs, the schema and `third_party/`.
- The visible steps: same order, same words.
- The assistant message goes back to the model exactly as it came, with its reasoning fields and its raw argument strings.
- At most 4 tool rounds, then one last request without tools. Tools run one at a time, in order.
- A wrong tool name or broken arguments become an error the model can read. They never stop the turn.
- The closest matches after 6 s, and a final answer by 8 s.
- Offline, timeout and error wording, and Retry.
- Citations, number checks, draft-only actions and the erase rules stay our own Dart. Genkit does not replace them.
- No transcript text, quotes, codes or phone numbers in logs at info level or above.

## Design

```
AskService ─ AskAgent ─ one ai.generate per question (Genkit)
                          ├─ model "ask" ──► LlmClient port ──► FireworksClient ──► openai_dart ──► Fireworks
                          └─ nine tools  ──► AskTools ──► Memory on the phone
             AnswerGuard checks the final text (citations, numbers)
```

### 1. The Fireworks client

`packages/callsathi_core/lib/src/llm/fireworks.dart`, behind the unchanged ports.

- **`openai_dart` 14.0.0, pinned, for chat and embeddings.** One SDK client, the same injected HTTP client, the same error mapping, no SDK retries.
- **Why not Genkit's OpenAI plugin (`genkit_openai` 1.0.3).** We tested it. It sends `strict: false` with a fixed schema name, it drops reasoning fields when a message is sent back, and it throws on broken tool arguments. Each of these breaks a rule above.
- **Why 14.0.0 and not an older one.** Since version 13 the SDK takes extra body fields, so our message list is sent as it is. Older versions drop an empty `content: null`.
- **Two small changes on the wire,** both because a message now goes back exactly as Fireworks sent it. An assistant message that only calls tools carries `content: null`, where LangChain sent `content: ""`. Empty tool arguments stay `""`, where LangChain sent `"{}"`. The live eval confirmed that Fireworks accepts the first one.
- `langchain_core`, `langchain_openai` and what they bring leave both lock files.

### 2. The agent loop

`packages/callsathi_core/lib/src/agent/`: `agent.dart` keeps everything around the loop. A new `genkit_loop.dart` replaces the loop itself.

- **One `ai.generate` per question,** with `maxTurns` set to the tool rounds plus one, so the last request can go out without tools.
- **A Genkit model wraps the `LlmClient` port.** It works with the fakes in tests, with the cloud proxy, and with any wrapper added later.
- **Nine Genkit tools wrap `AskTools`.** The definitions sent to Fireworks still come from `AskTools.definitions`.
- **Our own message list stays the record.** Genkit gets the tool's name and a position number. The raw arguments and results stay in our list, so nothing is parsed and written again on the way.
- **A name that is not one of the nine** goes to one internal "reject" action, which returns today's error text. Genkit never looks up a name that the model made up.
- **Everything is made per question.** Two questions at the same time share nothing.
- **Errors keep their type.** The first error is kept aside and thrown again outside Genkit, so offline, timeout and other errors still lead to the right screen. Genkit itself sees only a fixed text.
- **The 8 s limit stays ours.** Genkit's cancel stops the next step; our own timer ends the turn.
- **`traceText`, off by default.** The lab turns it on, so the developer page shows the made-up questions, arguments and results. With it off, traces hold names, positions and times only. The app never turns it on.

### 3. Safe in a release build

- `Genkit(isDevEnv: false, promptDir: null)`: no local server, no prompt files, no trace export.
- Only `package:genkit/genkit.dart` in the core. The server import (`io.dart`) is in `tools/ask_lab` only, bound to 127.0.0.1.
- A test fails if the core imports an experimental Genkit library, `io.dart` or LangChain, or creates Genkit without those two settings.
- Versions are pinned. Upgrading Genkit or `openai_dart` means running the request tests and the evals again.

### 4. The evals

`tools/ask_lab` runs the real agent, search and guardrails over the app's Sample calls. Those calls are made up, so no User data is ever sent. It is not part of the app.

- `bin/serve.dart` serves the agent on this machine as a Genkit flow.
- promptfoo asks the questions and checks facts first: the outcome, the cited Call, the amounts and dates, the drafts and the time. A second model (GLM 5.3 Flash, on Fireworks) scores only what a fixed check cannot.
- promptfoo's telemetry, sharing, update check and remote generation are off.
- Needs a Fireworks key, so it runs by hand, not in CI. CI runs the lab's offline tests.

**The port passes when, on the same questions and the same models:**

| Measure | Rule |
|---|---|
| Questions passed | not lower than before by more than 1 |
| A wrong amount, date or Person stated as fact | none that was not there before |
| Middle time per answer | at most 10% slower |
| Tokens per answer | at most 5% more |
| Existing core and app tests | all pass, unchanged |
| APK size | measured in CI and reported |

**How the first rule is counted.** Written down on Dec 16, after the first scores (77 of 102 answers before, 74 after) showed that three repeats are too few to tell a real change from chance, and before the second scores were in. Both builds are scored twice, so each question has six answers. The port may be lower by at most one question's worth: 6 of 204 answers.

### Scores, 16 December 2026

Every answer was graded with the same checks. "Only the mark" means a right answer in which the app put "(unverified)" next to a right number.

| | Agent on `main` | Port | Port with the date fix |
|---|---|---|---|
| Answers | 204 | 204 | 102 |
| Fully right | 152 (75%) | 149 (73%) | 86 (84%) |
| Only the mark | 40 | 45 | 11 |
| Stopped by the 8 s limit | 12 | 9 | 4 |
| Middle time per answer | 4.16 s | 4.10 s | 3.85 s |
| Tokens per answer | 7,944 | 8,079 | 8,144 |

- **The port passes every rule.** It is 3 answers lower, and 6 were allowed.
- **One answer about a payment to Selvam** ("due today") was rejected by the judge in the port's second run and again in the date-fix run. The judge passed the same words in other runs. Asked 12 more times each, the agent on `main` added that due date 6 times and the port 2 times, so it is not new.
- **The APK** grows by about 0.15 MB (87.3 to 87.5 MB, profile build).
- **Scored code:** the date-fix column is commit `0dd2b0b`. After it, the date check was rewritten to be faster, with the same rules and more tests, and not scored again.
- **Not tested:** on a phone.

### Since the scores, 23 December 2026

`main` moved on after the scores above, and the port took these over:

- **The limit is 15 s,** not 8 s, because requests go through the credit gateway. "8 s" in this document is the value at the time.
- **Stop.** The User can stop a question. The turn ends at once, and a late reply from the model or a tool starts nothing.
- **Eleven tools:** `get_last_calls` and `check_calendar` are new.
- **The date check** is the later version from `main`.

The evals were not run again after this.

## Order of work

1. ✅ `tools/ask_lab`: the agent as a Genkit flow.
2. ✅ Question set and checks. Score today's agent. Today's agent is frozen as its own build first, so the port cannot change the "before" score.
3. ✅ In parallel: the Fireworks client (part 1) and the loop (part 2).
4. ✅ Release test, CI job, docs and ADR.
5. ✅ Score again and compare. Review by two other models. Both stopped at the date check; it was fixed. A second look at the fix was cut short and is still open.
6. ✅ Fix the date bug in the number check, then score once more.
7. ✅ Pull request. The User decided on the merge.

## Found while planning, not part of the port

These exist on `main` today. The port neither fixes them nor makes them worse.

- **A search can finish after the 8 s limit.** The answer is already shown, but a late result can still touch the database once. The plan has a fix (checks after each wait in the search and the vector index). It touches search code, so it waits.
- **If Memory closes in the middle of a question,** an error in the fallback search could leave that question without an answer.
- **The date bug.** The number check reads English month names and slashes only. "7 दिसंबर" and "2026-12-14" get an "(unverified)" mark although the Call says so. Step 6 fixes it.

## Next decision: hiding private details from Fireworks

The User's idea: swap account numbers, addresses and the like for placeholders before text leaves the phone, and fill in the real values on the phone afterwards.

**What it can do**
- Cover all text that goes to Fireworks (Digest, Trust check, Ask, embeddings), because every request passes through the two ports.
- Need no new table. The original text is already in the encrypted Memory, so the real value is looked up there for the one question or Call at hand.

**What it cannot do**
- Protect the audio. Sarvam hears the Call before any text exists. Marking a Person as Private before the call is the only full protection today.
  - Sarvam keeps a workspace's data [until its Owner sets a period](https://docs.sarvam.ai/api/platform/data-retention). "No retention" (0 days) is offered for the Model APIs, which we use. Set it before real calls; it does not delete what is already stored.
- Catch everything. A first test with 128 made-up lines in English, Hindi, Marathi and Tamil found 69 of 88 details (78%), with 5 false alarms. Account and card numbers: 7 of 8 each. Addresses: 5 of 8, and real calls will be harder.

**What makes it risky now**
- The Trust check needs to see that a code was asked for. A placeholder in the wrong place could hide a scam.
- The Digest compares every number with the original words, so the real values must be back before that check.
- Search vectors change, so old Calls need new vectors.

**Recommendation:** not in this port, and not before the prototype on Dec 20. After that, start with the details that have a fixed shape (account, card, Aadhaar, PAN, GSTIN, IFSC, UPI), in the Digest and Ask only, and measure with the evals. Until then, the app and the pitch must not say that these details stay on the phone.
