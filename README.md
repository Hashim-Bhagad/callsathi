# CallSathi

CallSathi is an Android call companion. While you talk, it checks whether the voice on the call is a real person or an AI clone. After the call, it turns the call into Memory you can search and ask questions of: who said what, what was promised, and what you need to do.

Built for the iQOO Builders Cup 2026, Productivity track.

## What is in this repo

```
app/                      Flutter app (Android only): screens, platform adapters, Kotlin call screening
packages/callsathi_core/  Pure Dart core: Trust check, Memory, ingestion, retrieval, Ask agent
tools/mock_cloud/         Local stand-in for the cloud APIs, for emulator demos without keys
audit/                    What is built, checked against the spec and the plan
docs/                     Spec, plan, decisions (ADRs), architecture, pitch deck, hackathon rules
AGENTS.md                 Rules for coding agents working in this repo
BRAND.md  GLOSSARY.md     Brand and writing rules; the exact terms the app uses
```

Start with [docs/SPEC.md](docs/SPEC.md) and [docs/planning/FINAL_PLAN.md](docs/planning/FINAL_PLAN.md). The plan wins on any conflict. [audit/FEATURE_STATUS.md](audit/FEATURE_STATUS.md) says what is built and what is still open.

## How it works, briefly

- **Trust check, on the phone.** VoiceGuard, an XLS-R + AASIST model fine-tuned for Indian languages, scores 4 second windows of the other party's voice. Its output is combined with what is said (money or OTP requests) and an optional liveness challenge. The int8 model is downloaded once from [Hugging Face](https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic), pinned by commit and SHA-256. The small AASIST-L fallback ships in `app/assets/models`.
- **Memory, on the phone.** Calls, people, promises and tasks are stored in an encrypted SQLite file (SQLite3MultipleCiphers), with full-text and vector search (sqlite-vec).
- **Cloud, only for language.** Speech to text uses the Sarvam API. Language models and embeddings use Fireworks AI. See [ADR-0003](docs/adr/0003-speech-to-text-via-sarvam-api.md) and [ADR-0009](docs/adr/0009-language-models-via-fireworks.md).

## Build and test

You need Flutter 3.50.3 (Dart 3.14.3) and the Android SDK.

```sh
# Core
cd packages/callsathi_core
dart pub get
tool/fetch_sqlite_vec.sh        # optional: sqlite-vec for the vector tests on desktop
dart analyze && dart test

# App
cd app
flutter pub get
flutter analyze && flutter test
cp dart_defines.example.json dart_defines.json   # then add your Fireworks and Sarvam keys
flutter build apk --profile --dart-define-from-file=dart_defines.json
```

`dart_defines.json` holds API keys and is ignored by git. Never commit it.

To run on an x86_64 emulator without keys, see [tools/mock_cloud/README.md](tools/mock_cloud/README.md).

## Working in this repo

- `main` always passes CI. Every change goes on its own branch and reaches `main` through a pull request.
- GitHub Actions runs `analyze` and the core and app tests on every pull request and on every push to `main`.
- Demo videos, the launch video and APKs are attached to [GitHub Releases](../../releases), not committed.

## Credits

VoiceGuard builds on XLS-R (Meta) and AASIST (Jung et al.). See the model card on Hugging Face for training data and licence.
