# CallSathi: guide for coding agents

CallSathi is an Android call companion (Flutter) that checks whether the voice on a call is real and turns every call into searchable Memory. Read these before you write code:

1. `docs/SPEC.md`: the build spec (user stories, implementation and testing decisions).
2. `docs/planning/FINAL_PLAN.md`: the technical plan. **It wins on any conflict.**
3. `GLOSSARY.md`: use these terms exactly (User, Other party, Person, Unsaved person, Saved contact, Private person, Trust check, Trust level, Promise, Task, Memory, Proof clip...).
4. `BRAND.md`: colours, type, motion and writing rules for anything the User sees.
5. `docs/adr/`: decisions. ADR-0009 moved every language model to Fireworks AI (OpenAI-compatible); ADR-0008 (amendment) defines the `VectorIndex` port.

Ignore `~/AGENTS.md` (HeroUI is a React library and does not apply here).

## Layout

```
callsathi/
  packages/callsathi_core/   pure Dart: brain, Trust check, Memory, ingestion, retrieval, Ask agent
  app/                       Flutter app (Android only), platform adapters, Kotlin call screening
  docs/                      spec, plan, ADRs (read-only for coding agents)
```

## Toolchain

```
export PATH=$HOME/development/flutter/bin:$PATH   # Flutter 3.50.3, Dart 3.14.3
# Android SDK: ~/Android/Sdk
cd packages/callsathi_core && dart test && dart analyze
cd app && flutter analyze && flutter test
```

## Rules

- **The core is pure Dart.** No `package:flutter` imports in `packages/callsathi_core`. Every platform or network dependency enters through a port in `lib/src/ports/ports.dart`.
- **Frozen contracts.** Do not edit these without asking: `lib/src/dto/*`, `lib/src/ports/ports.dart`, `lib/src/memory/schema.dart`, `lib/src/memory/database.dart`, `lib/src/memory/vector_index.dart`, `lib/src/llm/fireworks.dart`, `lib/src/testing/fakes.dart`, `lib/callsathi_core.dart`, both `pubspec.yaml` files, and the vendored plugins in `third_party/` (each patch is listed in `third_party/README.md`). Propose changes in your report instead. A new schema change is a new migration appended to `migrations`, never an edit to v1.
- **Use standard, ready-made packages and components.** Material 3 widgets, Riverpod, go_router, and the plugins already in `app/pubspec.yaml`. Do not hand-roll what a maintained package or a stock Flutter widget already does.
- **Search before you build a layer.** Before writing any platform layer (call screening, overlay, audio capture, SMS, contacts, recordings, widget, background service), spend a few minutes searching for a maintained package or the standard approach:
  - `curl -s "https://pub.dev/api/search?q=<words>"` then `curl -s https://pub.dev/api/packages/<name>` (check the latest version date and that it supports Dart 3.14 / Flutter 3.50);
  - from the repo root, `set -a; . ../.env; set +a; npx -y firecrawl-cli search "<query>" --limit 5` (and `npx -y firecrawl-cli scrape <url>` to read a README or issue). The key lives in the `.env` one folder above this repo;
  - Playwright is installed (`~/.local/bin/playwright`) if a page needs a real browser.
  Record what you found and why you chose it in your report.
- **The plan wins over generic advice.** No code generation (FINAL_PLAN uses Riverpod without codegen, so no build_runner, freezed or json_serializable). Memory uses raw `sqlite3` + SQLite3MultipleCiphers, not drift. The core uses the Dart team's `http` package.
- **Tests go through public seams** with the deterministic fakes in `lib/testing.dart`. Encode the product's truth rules (Trust levels, Promise and Task rules, citation guardrails) as explicit test cases. Tests must run offline.
- **Never log** transcript text, quotes, OTP codes or phone numbers at info level or above.
- **User-visible copy:** no em dashes, never the word "fake", plain short words, real numbers only (see BRAND.md "Writing").
- **No git operations** unless the User or the lead agent asks. The lead agent handles commits, branches and pull requests.

## Git and GitHub

- Repo: `Hashim-Bhagad/callsathi` (private). `main` must always pass CI.
- Every change goes on its own branch (`feat/...`, `fix/...`, `docs/...`, `chore/...`) and reaches `main` through a pull request. Do not push to `main` directly.
- CI (`.github/workflows/ci.yml`) runs analyze, the core and app tests, and the Android profile APK build on GitHub's machines. Each job runs only when its files change. On a PR the APK is built only when `app/android/`, a pubspec or the example dart defines change; on `main` it is built after every app or core change. To build an APK for any branch, run `gh workflow run ci.yml --ref <branch>`. Prefer pushing a branch and letting CI do it. Before any `flutter build`, Gradle build or full app suite on the laptop, ask the User first so they can pause their own work. Other local checks are one file at a time, wrapped in `systemd-run --user --scope -p MemoryMax=4G -p MemorySwapMax=0 -p CPUQuota=200% nice -n 19`.
- Never commit `app/dart_defines.json`, `.env` files, keystores, models over a few MB, videos or APKs. Videos and APKs go in GitHub Releases.
- History must be honest: no rewritten dates and no force-push to `main`. The hackathon checks repos against its HackTracker record.
