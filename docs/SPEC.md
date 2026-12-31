---
title: CallSathi v1 build spec
labels: [ready-for-agent]
status: ready
date: 2026-12-14
sources: FINAL_PLAN.md (wins on conflicts), BUILD_PLAN.md, GLOSSARY.md, ADR-0002 to ADR-0009, DECISION_LOG.md (13 team decisions accepted Dec 14)
---

# CallSathi v1 build spec

Terms follow the glossary exactly: User, Other party, Caller, Person, Unsaved person, Saved contact, Private person, Trust check, Trust level, Emergency contact, Proof clip, Promise, Task, Memory, Note. "Call" means one phone call stored in Memory. "Passage" means one short exchange within a Call, the unit that search returns.

## Problem Statement

The User runs their work on phone calls: a shop owner, broker, contractor, recruiter, delivery coordinator or freelancer who takes dozens of calls a day.

- **Every unknown number is a gamble.** An Unsaved person might be a new customer or a scammer, and scammers now call with AI-cloned voices that sound like a known supplier or a bank.
- **Prices, quantities, dates, addresses and promises are said once and never written down.** Most numbers are never saved, so "the tile supplier" or "the dakiya" can't be found again a week later.
- **Disputes start with "I never said that."** The User has no record, so whoever remembers better wins.
- **Families also worry about elderly parents** who pick up every call and can be talked into reading out an OTP.

Today the User either ignores unknown calls and loses business, or answers them and risks money. They also forget much of what was agreed.

## Solution

CallSathi is an Android call companion. It tells the User who is real, and it remembers every call.

- **Before the call:** when the phone rings, a Caller brief shows who this is, what was said last time, and what is pending in both directions. For an Unsaved person seen before, it shows "Probably: Raju, courier".
- **During the call:**
  - our own VoiceGuard model runs on the phone and checks whether the Other party's voice is AI-generated;
  - for an Unsaved person, the live transcript is checked for scam talk;
  - the Trust check shows one Trust level (Looks real, Be careful or Likely scam) with its reasons on an overlay;
  - an OTP shield and an Emergency-contact SMS act on their own in dangerous moments. Everything else is a draft the User confirms.
- **After the call:**
  - the call is transcribed with speaker labels, summarised in English, and turned into Promises in both directions;
  - Promises the User owes become draft Tasks;
  - a WhatsApp recap is drafted.
- **Memory:** the User searches by role or topic ("mailman") or asks questions across all calls ("What did the tile guy quote?"). An agent answers with citations that jump to the exact moment in the call, and can make a Proof clip.

All Memory lives in one encrypted SQLite file on the phone. There is no backend of ours. Call audio goes to Sarvam for transcription (after a call, to Microsoft or ElevenLabs when Sarvam is down, ADR-0003), and transcript text goes to an online AI service, at hosts that say they don't store it (ADR-0009).

## User Stories

### Onboarding and consent

1. As a User, I want a first-run screen in plain words, so that I know call audio goes to Sarvam (or a named backup), transcript text goes to an online AI service (at hosts that say they don't store it), Memory stays encrypted on my phone, and audio is deleted after 30 days unless pinned.
2. As a User, I want to give my name, my business, my main language and up to 20 business terms, so that transcripts spell my product names right and summaries know who I am.
3. As a User, I want to pick my Private people from my Saved contacts before anything is captured (with starred contacts pre-ticked), so that family and friends never enter Memory.
4. As a User, I want a permissions checklist with live status for each permission, so that I can see what is missing and fix it in one place. The checklist covers:
   - phone, call log and contacts;
   - microphone and notifications;
   - SMS and audio files;
   - the call-screening role and display over other apps;
   - accessibility;
   - battery optimisation and auto-start.
5. As a User who sideloaded the APK, I want a guided "Allow restricted settings" step, so that I can enable accessibility and SMS on Android 13 and later.
6. As a User, I want a dialer recording check that finds my newest call recording, or lets me pick the recordings folder once, so that after-call Memory gets clean audio.
7. As a User, I want to optionally choose one Emergency contact, so that someone I trust is told if I am on a Likely scam call. SMS permission is asked for only at this step.
8. As a User, I want a model check that runs one VoiceGuard window and shows the execution provider and milliseconds, so that I know the on-phone AI really works on my phone.
9. As a User, I want call protection to start at the end of onboarding and every time I open the app, with a quiet notification, so that it keeps working with the app closed.
10. As a User whose phone rebooted, I want a "Tap to turn on call protection" notification, so that I can restart protection in one tap.

### Before the call

11. As a User, I want CallSathi to see the incoming or outgoing number at once without ever blocking or delaying the call, so that my calls work exactly as before.
12. As a User, I want calls with Private people to keep nothing (no stored row, no recording, no transcript, no upload, no overlay unless the voice check warns), so that their privacy holds. Only the on-phone voice check runs, as in story 20.
13. As a User, I want a Caller brief within 300 ms of the call event, so that I know who it is before I answer. For a known Person it shows their name, last call in one line, open Promises both ways, and the last amount with its date.
14. As a User, when an Unsaved person I have spoken to before calls, I want "Probably: Raju, courier (2 calls, last on Dec 3)", so that I recognise numbers I never saved.
15. As a User, when a brand-new number calls, I want to see "New number" and a standby Trust check pill, so that I know protection is ready.
16. As a User without the call-screening role or overlay permission, I want the Caller brief on Home instead, so that the feature degrades rather than disappears.
17. As a User, I want VoiceGuard pre-loaded while the phone rings, so that the voice check starts as soon as I answer.

### During the call: Trust check

18. As a User on a call with an Unsaved person, I want a banner asking me to turn on the speaker until it is on, so that CallSathi can hear the Other party. CallSathi never switches the speaker itself.
19. As a User with the speaker off, I want the level to read "Not checked: speaker is off", so that I am never falsely reassured.
20. As a User, I want VoiceGuard to check the Other party's voice on every call, Private people's too, so that a cloned voice is caught even when it claims a Saved or Private number. On a Private person's call the check runs on the phone only and keeps nothing.
21. As a User, I want the voice decision made over several windows rather than one, so that a single noisy window doesn't raise a false alarm.
22. As a User, I want the overlay to show "Checking" until there is enough evidence, then Looks real, Be careful or Likely scam, so that I am not shown a level before it means anything.
23. As a User, I want every Trust level to show its reasons with quotes ("Asked for your OTP: 'OTP bata dijiye'"), so that I understand why and can judge for myself.
24. As a User, I want an AI voice on its own to show Be careful with the note "Many genuine businesses use AI voices", so that IVRs and genuine voice bots don't scare me.
25. As a User, I want urgency or secrecy on its own to count only as a weak sign, so that "urgent delivery" doesn't flag my normal business calls.
26. As a User, I want Likely scam shown only when the Other party says strong scam things, so that red means red. Strong things are:
    - a request for an OTP, PIN or password;
    - an arrest threat ("digital arrest", police or customs);
    - a remote-access app;
    - fake KYC expiry;
    - urgency plus secrecy plus a request for money;
    - or an AI voice plus a request for money or credentials.
27. As a User, I want things I say myself ("I will never share my OTP") never to count against the Other party, so that I am not flagged for refusing a scam.
28. As a User, I want "Checking what was said" shown while a strong word is being confirmed, so that I know a check is in progress.
29. As a User calling a Saved contact, I want the highest level to be Be careful ("This may not be Mehta's real voice. Hang up and call them back."), so that a cloned boss is flagged without overclaiming.
30. As a User whose Saved contact sounds like an AI voice, I want a one-tap "Check what they're saying" that streams that call for the full Trust check, so that I can verify on my own choice. CallSathi never starts this itself (ADR-0007, Final if time allows).
31. As a User, I want a "Live check" button that shows four random digits and a colour word for the Other party to repeat within 30 s, so that I can test whether a live human is on the line.
32. As a User, I want the liveness result shown as Passed, Failed or Inconclusive, so that a timeout or weak audio never counts against the Other party.
33. As a User, I want a passed liveness challenge to clear a Be careful that came only from the voice, so that a genuine person can be cleared.
34. As a User, I want a failed liveness challenge to raise at most Be careful, so that Likely scam always needs scam talk.
35. As a User, I want yellow and red states to always offer "Hang up and call back on the official number", so that I know the safe next step.
36. As a User, I want the overlay never to say "fake", and CallSathi never to end my call, so that I stay in control.
37. As a User with no network, I want the voice check to keep running and the overlay to say "Voice check only (offline)", with the level capped at Be careful, so that I still get protection.

### During the call: OTP shield, Emergency contact, chips and pitch

38. As a User on a risky call, I want a full-screen "Do not read this code out. Banks never ask for it." when an OTP SMS arrives, so that I don't hand over the code under pressure.
39. As a User, I want the OTP shield to fire only when it should, so that I'm protected without constant warnings. It fires only during a call (or within 120 s after one) where either:
    - the Trust level is Be careful or Likely scam; or
    - the call is with an Unsaved person and the SMS is financial.
40. As a User who reads out delivery codes all day, I want delivery, order, parcel and courier codes never to trigger the shield, so that it doesn't get in my way.
41. As a User, I want the OTP code never stored or forwarded, so that the shield itself is safe.
42. As an Emergency contact, I want one SMS when the User has been on a Likely scam call for 5 seconds, with the top reason and the number, so that I can call them at once.
43. As a User, I want the Emergency-contact SMS to have no cancel button and to fire only on Likely scam, so that a scammer can't coach me to stop it and false alarms don't frighten my family.
44. As a User, I want an uncertain SMS send logged "Delivery unknown" and never resent automatically, so that my contact isn't spammed.
45. As a User, I want amounts, dates, quantities, places and phone numbers from the call shown as chips I can save in one tap, so that details are captured while we talk (Final).
46. As a User pitching to a prospect, I want my pitch Notes to follow the conversation with the best section highlighted, so that I always have the right answer ready (if time allows).

### After the call

47. As a User, I want the overlay gone and capture stopped the moment I hang up, so that nothing records after the call.
48. As a User, I want CallSathi to find my dialer's recording of the call automatically, so that Memory gets the clean recording of both sides. It accepts a file only when its duration and timing match the call.
49. As a User, I want a "Pick the recording" button when the match is ambiguous, so that the wrong file is never attached.
50. As a User on speaker when no dialer recording appears, I want CallSathi's own capture used as the recording, so that the call still enters Memory.
51. As a User, I want each Call to show its processing state (Awaiting recording, Queued offline, Transcribing, Indexed), so that I know when it is ready.
52. As a User, I want the transcript with speaker labels, shown as spoken with an English toggle, so that I can read exactly what was said.
53. As a User, I want a three-line English summary (who, what, next), so that I get the call at a glance.
54. As a User, I want Promises extracted in both directions with who owes what, how much and by when, so that nothing agreed is lost.
55. As a User, I want only explicit commitments counted as Promises, never wishes or questions, and low-confidence ones listed as "Possible Promises", so that my list stays trustworthy.
56. As a User, I want each Promise I owe to become a draft Task that reaches my calendar only when I tap Confirm, so that nothing is added without my say.
57. As a User, I want "Swap speakers" on a Call when the speaker labels may be wrong, so that I can fix who owes what in one tap.
58. As a User, I want a notification like "Raju (courier): 2 Promises, recap ready" when a Call is processed, so that I know to look.
59. As a User, I want a one-line WhatsApp recap ("As discussed: 20 boxes by Friday, ₹12,000 total") that I can edit and send, so that both sides have it in writing (Final).
60. As a User, I want to save an Unsaved person as a contact with a suggested name like "Raju - courier", so that my address book becomes useful (Final).
61. As a User who had a speaker-off call with scam signs, I want an after-call warning ("This call had scam signs. If you shared a code, call your bank now."), so that I can act quickly.
62. As a User, I want calls I missed live (for example while protection was off) ingested from the call log on the next app open, so that Memory has no gaps.
63. As a User, I want a draft summary from the live text within seconds of hanging up, replaced by the full one later, so that I see something at once (Final).

### Memory: search and questions

64. As a User, I want to type a role or topic like "mailman" and see matching People and Passages at once, so that I find "the dakiya" even though I never saved his number.
65. As a User, I want searches in English to find calls held in Hindi, Marathi, Tamil or mixed speech, so that language never hides a call (ADR-0002).
66. As a User, I want to ask questions like "What did the tile guy quote?" and get one answer, so that I don't have to scroll through calls.
67. As a User, I want every fact in an answer cited with a chip ("Raju · 3 Dec · 02:14") that opens the Call and plays from that moment, so that I can check it myself.
68. As a User, I want "I couldn't find that in your calls" plus the top hits when nothing supports an answer, so that the agent never makes things up.
69. As a User, I want any number not found in a cited Passage tagged "unverified", so that wrong amounts are visible.
70. As a User, I want the agent to list dated options and ask which one I mean when two People or quotes fit, so that it doesn't guess.
71. As a User, I want to see the agent's steps ("Searching calls: 'tile quote', 3 found"), so that I can follow how it got the answer.
72. As a User, I want a source-cards fallback with Retry if the agent takes more than 6 s, so that I am never left waiting.
73. As a User, I want "What do I owe this week?" answered from my Promises, so that I can plan my week.
74. As a User, I want the agent to draft a Task, a calendar event or a WhatsApp or SMS message as a card I confirm, so that it saves me typing but never acts alone.
75. As a User, I want the confirm tap to re-check the recipient and content before anything is sent or added, so that a stale draft can't misfire.
76. As a User with no network, I want keyword search labelled "Offline results", so that Memory still works offline.
77. As a User, I want to ask questions by voice and hear the answer, so that I can use Memory while driving or working (Final if time allows).
78. As a User, I want quotes to always come from the original transcript, never from the English rewrite, so that evidence is exact.

### Proof clips

79. As a User in a dispute, I want to make a Proof clip (the few seconds where it was agreed, with its transcript line and timestamp), so that I can settle "I never said that" (Final).
80. As a User, I want making a Proof clip to pin it and its Call's audio, so that the evidence isn't deleted after 30 days. I can unpin it later.
81. As a User, I want to share a Proof clip, so that I can send the evidence to the Other party.

### Promises, widget and digests

82. As a User, I want a Promises screen split into "You owe" and "Owed to you", so that I see my commitments both ways (Final).
83. As a User, I want a home-screen widget showing "You owe 3 · Owed to you 2" and the next three Promises, so that I see what is due without opening the app (Final).
84. As a User, I want a "possible clash" warning when I've promised the same day to several customers, so that I don't overcommit (if time allows).
85. As a User, I want an 8 pm daily digest of who called, what is pending and what is due, so that I close the day with nothing forgotten (if time allows).
86. As a User, I want missed calls ranked by what is pending with each Person, not by time, so that I call back the right people first (if time allows).

### People, privacy and retention

87. As a User, I want a profile page for each Person, with their calls, Promises and Notes, so that I see our whole history in one place (Final).
88. As a User, I want to edit a Person's name or role and have my edit outrank anything inferred, so that I stay in control of names.
89. As a User, I want to mark a Person as Private later, so that I can exclude someone I forgot during onboarding.
90. As a User, I want deleting a Person (or marking them Private) to erase their data, so that deletion really means deletion. This covers:
    - all their audio, transcripts, rewrites, Promises, Tasks, Notes, Proof clips and vectors;
    - nothing coming back from a late processing result.
91. As a User, I want to be told that my dialer keeps its own copy of recordings, with a button to open that folder, so that I can delete those too.
92. As a User, I want audio deleted automatically after 30 days unless the Call is pinned, while transcripts and Promises stay, so that storage and privacy stay under control.
93. As a User, I want the whole Memory encrypted on the phone with a key held by Android Keystore, and Android backup turned off, so that a lost or backed-up phone doesn't leak my calls.
94. As a User, I want an "On-phone AI" settings screen that shows the facts below, so that claims about the phone's AI are verifiable:
    - the model id and its SHA-256;
    - the execution provider (CPU or NPU);
    - the milliseconds per window;
    - the windows checked today.
95. As a User, I want "This was a mistake" on a Call's Trust result, so that false alarms improve the next calibration.

### Team, demo and judging

96. As a developer, I want a hidden Debug screen so that we can tune and demo safely. It shows:
    - per-window score histograms and threshold overrides;
    - the job queue;
    - seeded Memory;
    - a "Replay call" that feeds a WAV through the real pipeline, labelled REPLAY.
97. As a developer, I want thresholds stored per model id in an on-phone policy that the Debug screen can override, so that we can re-fit at the venue without a rebuild.
98. As a judge, I want every replayed or seeded item clearly labelled "Sample" or "REPLAY", so that nothing staged is presented as live.
99. As a judge, I want each agent step logged under one log tag, so that agent activity is visible to HackTracker.
100. As a judge, I want the model loaded only from ringing until 30 s after a call, with idle CPU near zero, so that battery and thermal behaviour are good.

## Implementation Decisions

### Platform and process model
- **Stack:** Flutter for the whole app, Android only, dark theme only, Material 3 with the BRAND tokens. Riverpod (no code generation) and go_router.
- **Native code:** one small Kotlin module for the call-screening service. Three Kotlin fallbacks are pre-approved, each written only after its plugin fails (ADR-0004 amendment):
  - mic capture with AudioRecord;
  - hosting VoiceGuard with the QNN provider;
  - Proof-clip cutting with MediaExtractor and MediaMuxer.
- **Three Flutter engines with strict ownership:**
  - **Guard engine ("the brain"):** lives in a microphone-type foreground service. It owns the call session, the audio ring, fusion, the job queue and every ingestion write.
  - **App engine:** screens, the Ask agent loop and User edits only.
  - **Overlay engine:** a stateless renderer. It never opens the database and never receives PCM.
- **Shared state and messaging:**
  - Shared state between engines is SQLite only: WAL mode, a 3 s busy timeout, one connection per engine.
  - Brain to overlay: live state is pushed at 5 Hz or less over an isolate port.
  - App to brain: foreground-task messaging.
- **The Guard service is started only from the UI** (end of onboarding, every app open, a notification tap or the widget), because Android won't start a microphone foreground service from the background.
- **Notifications on the lock screen:**
  - A recap names people and quotes the call, so it never shows on a secure lock screen. The calls summary and the daily digest follow the same rule.
  - The after-call scam warning does show there, because it is a safety alert. Its text is fixed: no name, number, amount or words from the call.
  - A recap for a call that ended more than 30 minutes ago posts without sound.
- **Shared DTOs, frozen on day 1:** CallEvent, TranscriptEvent, CallEnded, AgentStep and TrustState. TrustState is { level, reasons[], meter[], chips[], banner }.

### Call pipeline
- **Call detection:**
  - The call-screening service always allows the call immediately (budget 100 ms) and passes { e164, direction, ts } to the brain.
  - Phone-state events (ringing, off-hook, ended) are the second trigger, and the fallback if the role is refused.
- **Private gate first:** HMAC-SHA256 of the number, keyed from Keystore, is checked before anything else. On a match the brain runs a voice-only session: the on-phone voice check and an overlay only for a warning. No Call row, file, transcript, Memory read, OTP shield or Emergency SMS. A call made Private mid-call still stops completely.
- **Caller brief:** one indexed lookup returns a precomputed brief. No model call happens at ring time.
- **Capture:**
  - On off-hook: 16 kHz mono PCM16 from the voice-recognition audio source, never the voice-communication source.
  - This relies on the enabled accessibility service exemption [verify on device, Dec 16; this gates everything live].
  - Audio goes to an 8 s RAM ring plus a temporary WAV in app-private storage.
  - Speakerphone state is read, never set.
- **VoiceGuard windows:**
  - Length and gates: 64,600 contiguous samples (4.04 s), never stitched. Gates: at least 1.5 s voiced, under 2% clipped, no ringback tone.
  - Cadence: one inference in flight, newest valid window wins. Stride 2 s for the first 30 s, then 10 s once settled human. Back to 2 s on a suspicious window or a liveness challenge. Stride stretches if inference is slow.
- **Sarvam live stream (Unsaved person, pitch mode, or the User's ADR-0007 tap):**
  - Model and parameters: the realtime WebSocket with saaras:v4, codemix mode and the User's language code. Audio is linear16 at 16 kHz, with timestamps on.
  - Keyterms: up to 50, from the User's business terms, top Person names (never Private people), and OTP, UPI and KYC.
  - Use and failure: final segments feed a 90 s text buffer, the lexicon, chips and confirmation. On a drop it reconnects after 1, 2 and 4 s with no audio replay.
  - The live stream has no speaker labels.
- **After the call:**
  - At hang-up: stop capture, erase the ring, write the Call and trust events, and unload VoiceGuard after 30 s.
  - Find the dialer recording via MediaStore at 2, 5, 15 and 45 s. Accept a file only if:
    - its duration is within max(5 s, 10%) of the call;
    - its size is stable across two polls;
    - it is the single best match.
  - Fallbacks: the SAF folder pick, then the live capture if the speaker was on, else a metadata-only Call.
- **Job queue:** each remote step is a durable job: find recording → speech-to-text submit → poll → digest → embed → done.
  - Retries at 30 s, 2 min and 10 min, then on a connectivity change.
  - A stored speech-to-text job id is polled, never resubmitted.
  - workmanager drains the queue if the Guard is killed.
- **Missed events:** on every app open and Guard start, call-log entries past a watermark are ingested. The watermark never moves backward.

### Trust check
- **VoiceGuard inference:**
  - Pre-processing matches training: RMS-normalise to 0.1, gain capped at 5×, repeat-pad short windows.
  - Score: p = sigmoid(spoof_logit − c).
  - Seed thresholds: T_lo 0.50 and T_hi 0.80. They are replaced by values fitted on our own loudspeaker recordings (at most 1% of genuine windows above T_hi, 5% above T_lo).
- **Voice state per call:**

  | Voice state | Rule |
  |---|---|
  | unknown | Fewer than 3 valid windows, or the speaker is off |
  | ai | 2 of the last 3 windows at or above T_hi |
  | unsure | The median of the last 5 windows at or above T_lo |
  | human | Anything else |

  The meter is a smoothed display only. Decisions use the table. Pitch jitter and prosody are never shown as reasons.
- **Scam-talk tier 1:** a lexicon in Dart covering English, Hindi, Marathi, Tamil and Hinglish. It is ported from VoiceGuard's linguistic rules and extended.
  - Strong signs:
    - a credential noun within 6 tokens of a request verb;
    - digital arrest, or police or customs with parcel or drugs;
    - a remote-access app;
    - KYC expiry or block;
    - "scan" or "collect request" to receive money.
  - Weak signs: urgency, secrecy, authority claims, account-block threats, a plain money request.
- **Scam-talk tier 2:** GLM 5.3 Flash on Fireworks confirms who said it, from the last 60 s of text.
  - Output contract: { signals[{category, quote, said_by_other_party}], money_request, credential_request, claimed_identity, chips[] }.
  - Trigger: any strong hit in Round 2, plus every 20 s on Unsaved calls at the Final.
  - On a 4 s timeout: two strong hits in separate segments count as confirmed; one hit gives Be careful.
- **Fusion:** plain Dart. Within a call the level only rises.

  | Trust level | When |
  |---|---|
  | Likely scam | A strong sign confirmed as said by the Other party. Or voice ai plus a confirmed money or credential request. Or urgency plus secrecy plus a confirmed money request. |
  | Be careful | Voice ai alone, with the "Many genuine businesses use AI voices" note. Or an unconfirmed strong hit. Or 2 or more weak categories. Or a failed liveness challenge. Or voice unsure plus a money request. |
  | Looks real | 3 or more human windows and no signals ("Checking" before that) |
  | Not checked | The speaker is off, or VoiceGuard could not run (with the reason) |

  - Two ways down: a passed liveness challenge clears a voice-only Be careful, and a tier-2 "the User said it" cancels that hit.
  - Saved contacts: voice rows only, capped at Be careful. Offline: voice only, capped at Be careful.
  - AASIST-L's ai state never counts toward Likely scam.
- **Liveness challenge:** four digits from a secure random source plus a colour word, with a 30 s timeout.
  - Pass needs at least 3 of the 4 digits in order (digit words in English, Hindi, Marathi and Tamil, both scripts), the colour heard or all 4 digits right, and no ai voice during the response.
  - For Saved contacts there is no stream, so the User judges by ear and taps a manual result.
- **OTP shield:** an SMS is an OTP when an OTP keyword is within 40 characters of a 4–8 digit code.
  - It fires under the conditions in user stories 39–40. Delivery codes are excluded.
  - It is full screen with a vibration pattern. The code is never stored.
- **Emergency-contact alert:** one SMS per Call after Likely scam has held for 5 s. There is no cancel. An uncertain send is logged and not resent.

### Memory store
- **One encrypted SQLite file** (SQLite3MultipleCiphers through the sqlite3 package's build hooks), with FTS5 and sqlite-vec vec0 tables in the same file (ADR-0006, ADR-0008).
  - Startup checks: the cipher version is present (to catch a silent fallback to system SQLite) and FTS5 is compiled in.
  - The key is 32 random bytes held by flutter_secure_storage (Android Keystore). Secure delete is on, foreign keys are on, and Android backup is off.
- **Entities and key fields:**
  - meta: call-log watermark, processing versions, trust-policy overrides.
  - person: display name, name source (saved, inferred or user), role and confidence, org, aliases, profile text, precomputed brief, call stats.
  - person_phone: e164 → person.
  - private_number: HMAC only.
  - private_contact: lookup key, used to re-hash numbers when the contact changes.
  - call: person, unique source key, e164, direction, times, streamed flag, speaker-on seconds.
    - Trust fields: level and reasons, live voice state and max p, post-call median p, model id.
    - Audio fields: audio path, source (dialer, live capture or none), expiry, pinned.
    - Speaker fields: User speaker id and confidence.
    - Output fields: English summary, recap draft.
    - Processing fields: speech-to-text job id, ingest state, ingest_rev, processing version.
  - turn: per-speaker segments with timestamps and the original text.
  - passage: turn range, timestamps, original text, English rewrite, keywords, embed text.
    - passage_fts: an FTS5 index over the rewrite, keywords, Person text and original text, with porter and unicode61 tokenizers and diacritics removed.
  - entity: kind (amount, quantity, date, place, phone, role, org, item, name), raw text, numeric value, unit, date, time offset, user-saved flag.
  - promise: owed_by (user or other), what, amount in paise, due date and phrase, status, confidence, needs_review, user_confirmed, and a unique extraction key = hash(call, turn, owed_by).
  - task: one per Promise owed by the User. State draft, confirmed or done. Target local or calendar.
  - note and note_section: pitch, general or chip Notes, split into sections for search.
  - proof_clip: call, passage, time range, file, original and English quote, pinned (default on), shared time.
  - trust_event: per-call voice, lexicon, llm, liveness, otp and alert events.
  - job: kind, call, state, attempts, next run, last error, payload.
  - Vectors: every Passage, Person profile and Note section keeps its normalised 768-d float32 embedding in a BLOB column, which is the source of truth. The vec0 tables passage_vec, person_vec and note_vec (cosine distance, rowid = owner id) are an index rebuilt from those BLOBs (ADR-0008 amendment).
- **Integrity:**
  - Cascading deletes from person and call.
  - AFTER DELETE triggers clear the FTS and vec0 rows, which cascades don't reach.
  - Indexes on call (person, started_at), promise (status, due_at) and job (state, next_run_at).
- **Ingest commit:** one transaction writes everything for a Call: turns, Passages, FTS, entities, Promises, Tasks, the person merge, the brief, and vectors when ready. It first checks that the Call still exists with the same ingest_rev, so a late result can't resurrect deleted data.
- **Versioning:**
  - Schema: the SQLite user version with ordered migrations, each in a transaction.
  - Processing: a version string such as "digest:v1@deepseek-v4p1-flash|embed:qwen3-embedding-8b@768". A change queues reprocess jobs that rebuild from stored turns. Speech-to-text never runs twice.
- **Retention:** a daily job (and on app open) deletes expired unpinned audio, and Proof clips whose Call audio has expired and that are unpinned. Transcripts, Passages and Promises are kept.
- **Delete a Person:**
  1. Cancel their jobs and bump ingest_rev on their Calls.
  2. In one transaction, cascade-delete their rows. If they are becoming Private, insert their HMACs.
  3. Delete their files; failures go to a cleanup job.
  4. Evict their vectors from any cache and refresh the widget.
  5. Tell the User about the dialer's own copies.
- **Fallbacks:**
  - Vector search goes through a VectorIndex port with two adapters: SqliteVecIndex (vec0) and BlobScanIndex (a Dart scan of the BLOBs). The app picks SqliteVecIndex if sqlite-vec loads and `SELECT vec_version()` works, otherwise BlobScanIndex. `--dart-define=VECTOR_INDEX=blob` forces the fallback. The Debug screen shows which is active. If vec0 is empty while BLOBs exist, it is rebuilt before the first search. Only search_calls touches vectors.
  - BlobScanIndex reads only the candidate rows when the SQL filter has narrowed them. Otherwise it caches one Float32List per kind, reloads when `count(*), max(id)` changes, and uses Isolate.run above 10,000 vectors. Tested to 20,000 Passages.
  - If SQLite3MultipleCiphers fails: SQLCipher.
  - If FTS5 is missing: LIKE search plus vectors.

### Ingestion
- **Speech-to-text:** Sarvam Batch for every Call with audio and at least 10 s of talk: saaras:v4, codemix, diarization with 2 speakers, keyterms. The flow is create job → upload → start → poll status every 5 s → download JSON [verify the upload and start steps]. When Sarvam refuses the Call, or fails twice, public builds use the backup models of ADR-0003.
- **Turns:** each diarized entry becomes a turn, unchanged.
- **Chunking (Dart, no model):**
  - A Passage normally closes once it reaches 20 s or 60 words and the next turn starts after a gap of at least 1.5 s.
  - Hard cap: 45 s or 120 words.
  - Question and answer stay together.
- **Digest:** one DeepSeek V4.1 Flash call per Call on Fireworks, with structured JSON output (response_format json_schema).
  - Input: the turns, the Passage boundaries, the direction, the date with weekday, the User's name and business, and the Person's known name and role.
  - Output contract:

    ```
    {
      "user_speaker_id": "0" | "1" | "unknown", "speaker_confidence": 0.0-1.0,
      "summary_en": ["who", "what", "next"],
      "passages":  [{"id", "rewrite_en", "keywords_en": [...]}],
      "entities":  [{"passage_id","turn_idx","kind","raw_text","value_num","unit","value_date"}],
      "promises":  [{"owed_by":"user|other","what","amount_paise","due_date","due_phrase","turn_idx","confidence"}],
      "other_party": {"name_said","role","org","evidence_turn_idx","confidence"},
      "recap_draft": "As discussed: ...",
      "scam_signals": [{"category","turn_idx"}]
    }
    ```
- **Validation in Dart:** every Passage id appears exactly once and every turn_idx exists. On failure: one retry with the error, then store transcripts only and flag "Needs reprocessing".
- **Honesty rules:**
  - The English rewrite keeps every name, number, unit and date. Synonyms go only in keywords (dakiya → postman, mailman, courier).
  - Quotes always come from the original turns.
  - If speaker confidence is below 0.7: speakers are stored as unknown, Promises need review, and "Swap speakers" is offered.
  - Promise confidence below 0.6 means "Possible Promises" and no Task.
  - Amounts are stored in paise. Dates are resolved against the call date and keep their phrase.
- **Person merge (Dart):**
  - A Saved contact's name always wins.
  - Unsaved name: the most frequent name said. Role: the latest one at 0.7 or above.
  - "Probably" is shown only with a self-introduction or two agreeing Calls.
  - User edits outrank everything.
  - The profile text comes from a template and is embedded and indexed. The brief is rebuilt after every ingest.
- **Embeddings:** Qwen3 Embedding 8B on Fireworks, asked for 768 dimensions and normalised in Dart. One embeddings request per Call. The task goes in the text:
  - documents: plain text "Call with … , <date> | <rewrite> Keywords: …";
  - queries: "Instruct: Given a question about the User's phone calls, retrieve the call passages that answer it\nQuery: …".
  - Vectors from different embedding models never share a table; the processing version records the model.
- **FTS rows are written in the digest transaction**, so a Call is searchable by keyword before its embeddings arrive.

### Agentic RAG
- **Model and loop:** DeepSeek V4.1 Flash on Fireworks (OpenAI-compatible chat completions), temperature 0.2, tool calling.
  - Budget: at most 4 tool rounds and 15 s. At 6 s, show source cards and Retry.
  - History rule: append the assistant message with its tool_calls exactly as returned, then one tool message per tool_call_id. Never rewrite earlier turns.
  - Tool results are data. They can't change the available tools.
- **Tools:**
  - search_calls(query in English, person_id?, role?, date range?, has_kind?, k=8 max 12): returns Passages with person, date, start time, rewrite and entities.
  - get_contact(person_id? or name_or_role? or number?): up to 5 Persons.
  - get_promises(person_id?, owed_by?, status=open, due_before?).
  - get_call(call_id): the summary plus all Passages.
  - get_clip(passage_id): audio availability and time range. Audio never leaves the phone.
  - search_notes(query, person_id?).
  - create_task(promise_id, title?, due_at?): refused unless the Promise is owed by the User.
  - add_event(task_id, start_at, end_at?).
  - draft_message(person_id, passage_ids, channel whatsapp|sms, body_en).
  - The last three return only draft cards. The UI confirm tap is the only path to an action:
    - calendar: a prefilled calendar intent, with no OAuth;
    - WhatsApp: a wa.me link;
    - SMS: an sms link.
- **Hybrid retrieval in search_calls:**
  1. SQL filters (Person, role, dates, entity kind).
  2. FTS5 BM25 top 30, searching both the English query and the raw words.
  3. VectorIndex KNN top 30 (sqlite-vec, or the BLOB scan), filtered via metadata columns or the candidate ids. Both adapters are exact, so results match.
  4. Reciprocal rank fusion, score = Σ 1/(60 + rank). Boosts: ×1.3 for the requested entity kind, ×1.2 for an exact role or alias. Recency only breaks ties, except for "last time" questions.
  5. Return the top 8 with their neighbouring Passages. There is no separate reranker.
- **Citations:**
  - The model cites [[p:ID]], and each citation renders as a chip.
  - Ids not in this turn's tool results are dropped.
  - No citation means no answer.
  - Numbers not found in the cited text or entities are tagged unverified.
  - Ambiguous answers list dated options.
- **Fast path:** a query of 3 words or fewer with no question word skips the agent. It runs FTS over People and Passages and shows Person cards at once; vector results merge in later.
- **Latency targets (p50 / p95):**

  | Path | p50 | p95 |
  |---|---:|---:|
  | Caller brief | 150 ms | 300 ms |
  | Fast-path keyword results | 100 ms | 250 ms |
  | Fast-path with vectors | 500 ms | 1 s |
  | Agent answer | 3 s | 6 s |

- **Agent steps** are emitted as AgentStep events, shown as a trace and logged under one log tag.

### VoiceGuard runtime
- **Runtime:** flutter_onnxruntime, with the session created from a file path. The model stays loaded only from ringing until 30 s after the call.
- **Round 2:** XLS-R int8 (dynamic quantisation, 356 MB) on the CPU: 5.42% EER and 13 of 16 team clones on 332 clips.
- **Bundled fallback:** AASIST-L (0.8 MB), used only while XLS-R downloads or if it is too slow.
- **Final target:**
  - The fp32 graph re-exported with a fixed shape and run as FP16 on QNN HTP. Static QDQ is the second choice, accepted only within 1 EER point of fp32.
  - The NPU attempt has a 3-hour hard stop. Accept it only if nodes are assigned to QNN, the cadence holds for 10 minutes, and thresholds are re-fitted.
  - The existing int8 file never goes on the NPU.
- **Delivery:** adb push for development and the Final. A shared APK downloads the model on first run with a SHA-256 check.

### Frontend
- **Bottom navigation:** Calls · Memory · Promises. Settings is a gear icon.
- **Routes:** onboarding, calls, call detail, memory (Ask), people and person detail, notes, promises, settings, and a hidden debug screen.
- **Call detail:**
  - processing state;
  - summary;
  - Trust timeline with reasons;
  - transcript with an Original / English toggle;
  - Promises with Confirm;
  - player;
  - later: recap, Save contact, Proof clip, pin, and "This was a mistake".
- **Overlay:**
  - Collapsed: a draggable pill (level icon, level word, pixel voice bars).
  - Expanded: the brief or reasons, the speaker banner, Live check, chips and pitch notes.
  - Bars repaint at 10 Hz inside a repaint boundary.
  - No blur over other apps; a 92% ink surface instead.
  - If the OEM hides the overlay over the dialer, fall back to the accessibility overlay [verify on device].
- **Widget:** the "You owe / Owed to you" counts plus the next 3 Promises. It refreshes after each ingest and at midnight, and deep-links to Promises.
- **Theme (BRAND):**
  - true black and ink surfaces;
  - amber #FFB224 as the single primary action per screen;
  - Trust colours: mint #7FD1B9, yellow #F5E663, red #FF4D4D. Always with an icon and words, never colour alone. Amber is never a warning.
  - Fonts: Geist, Geist Mono for numbers, and Geist Pixel for the meter, liveness digits and onboarding hero.
  - Radius 10; 1 px hairlines at 9% white; pressed scale 0.97; static bars when animations are disabled.
  - No gradient text, no glows.

### Keys and services
- **Language models through one port (ADR-0009).** The core defines an `LlmClient` port (chat with tools, JSON-schema output, embeddings). The adapter speaks the OpenAI-compatible API at Fireworks via openai_dart. A Gemini adapter is the fallback if a Fireworks model fails the Dec 18 evaluation. Genkit Dart runs the Ask agent's loop; LangChain and LangGraph are not used, and retrieval, Memory and guardrails stay our own Dart.
- **API keys:** separate, quota-capped Fireworks and Sarvam keys, passed in at build time and never committed. They ship in the APK for the hackathon only and are rotated after the event.
- **Not used:** no crash reporting and no remote config (breadcrumbs risk leaking transcripts).
- **Build time only:** Qualcomm AI Hub, for model export and profiling.
- **Later:** a stateless key-proxy Worker, before any public release.

### Cost envelope
- **Per call:** about ₹2.5 on average (Saved contact ₹2.00, Unsaved person ₹3.60), with Fireworks prices from Dec 14 and ₹90 per USD. Sarvam is about 90% of it.
- **Per day:** 100 calls a day ≈ ₹250 a day (Sarvam ₹221, Fireworks ≈ ₹31), ≈ ₹7,500 a month. Fireworks has no announced price rise, unlike Gemini 3.8 Flash on Jan 1, 2027.
- **Gemini fallback:** about ₹390 a day at its Jan 2027 prices.

## Testing Decisions

**What makes a good test here.**
- **Test behaviour through public seams only.** Feed events in, assert on what comes out: TrustState sequences, database contents, draft cards, answers with citations. Never assert on internal helpers, private state or call order.
- **Replace the outside world with deterministic fakes.** That means Sarvam, Fireworks, VoiceGuard inference, SMS, telephony, the overlay and files. Tests must be repeatable and offline.
- **Encode the truth rules as tests.** The Trust-level rules, the Promise and Task rules, and the citation guardrails are product promises; each needs explicit cases.

**Proposed seams (fewest possible).** The goal is one seam: a pure Dart core with no Flutter or platform dependencies. It owns the brain and Memory logic, and every platform and network dependency enters through a port. Tests drive it through its public API.
1. **Brain seam (primary).**
   - Input: a scripted call. That is a sequence of call events (ring, off-hook, speaker on or off, hang-up), PCM frames or a WAV, transcript segments, incoming SMS, and canned responses from fake Sarvam, Fireworks and VoiceGuard.
   - Output: the TrustState stream, the OTP-shield and Emergency-SMS requests, and the final database state after the after-call jobs run.
   - This is the same path as the Debug "Replay call" feature, so one harness serves both demo safety and tests.
2. **Memory query seam.**
   - Input: a seeded encrypted database plus a fake Fireworks client scripted with tool calls.
   - Output: the agent's answer, its citations, its draft cards and its AgentStep trace. search_calls and the fast path are tested at this seam too.
   - One VectorIndex contract test runs against both adapters on the same seeded data and expects identical ids and order. It runs on the laptop with sqlite3mc and sqlite-vec, so the fallback is tested every day and not just on demo day.
3. **On-device checks (manual, not automated).**
   - The Dec 16 go or no-go spike: mic audio during calls, app closed and phone locked, overlay over the dialer, SMS reaching the Guard, readable dialer recordings, and the sqlite3mc + FTS5 + sqlite-vec spike: load the extension in a release APK, 5,000 vectors, KNN ids matching a Dart scan in under 50 ms, the delete trigger, reopen with the key, and a wrong key failing (ADR-0008 amendment). Two-hour time box; on failure ship BlobScanIndex.
   - VoiceGuard timing and threshold calibration on the 20 + 20 loudspeaker set.
   - These are scripted checklists with recorded results, not unit tests.

**Please confirm these seams match your expectations.** The main trade-off: putting the brain behind ports costs some setup on Dec 16. In return, fusion, ingestion and the agent can be tested off-device all week.

**What gets tested.**
- **Fusion:**
  - every row of the Trust-level table, including both ways down;
  - the Saved-contact cap and the offline cap;
  - "the User said it";
  - AASIST-L never reaching Likely scam;
  - a failed liveness challenge never reaching Likely scam.
- **Voice state:** the k-of-n rules, and quality gates rejecting short, clipped or ringback windows.
- **Lexicon:** strong and weak categories in English, Hindi, Marathi, Tamil and Hinglish, with whole-word matching for Latin script and substring matching for Indic scripts.
- **OTP shield:** fires and does-not-fire cases, including delivery codes and the 120 s after-call window.
- **Emergency-contact alert:** only on Likely scam held for 5 s, once per call, never resent.
- **Private gate:** no row and no stream, for both live and missed-call ingestion, and an overlay only when the voice check warns.
- **Ingestion:**
  - recording-match acceptance and rejection;
  - chunking boundaries;
  - digest validation and retry;
  - low speaker confidence;
  - Promise thresholds, and Task creation only for User-owed Promises;
  - paise and date resolution;
  - idempotent reprocessing via the extraction key.
- **Deletion and resurrection:** deleting a Person mid-ingest leaves no rows, FTS rows or vectors after the late job completes.
- **Retention:** pinned and unpinned audio. A Proof clip pins its Call.
- **Retrieval:**
  - RRF ordering and boosts;
  - the filters;
  - the fast path ("mailman" finds the dakiya through keywords);
  - offline FTS-only results.
- **Agent:**
  - the history rule (assistant tool_calls and tool messages preserved exactly);
  - tool budget and timeout;
  - unknown citation ids dropped;
  - no citation means no answer;
  - unverified numbers tagged;
  - create_task refused for Promises the Other party owes;
  - draft-only actions.
- **Migrations:** each schema version upgrades a populated database in a transaction.

**Prior art.** There is no app code yet, so this spec sets the pattern. VoiceGuard's Python evaluation (the 332-clip paired set and the team clone set) is the reference for model numbers. Its liveness challenge and linguistic modules are the reference behaviour for the Dart ports. The Dec 15 Node and curl smoke scripts for Sarvam and Fireworks become the recorded fixtures that the fakes replay.

## Out of Scope

- The pitch deck, slides and submission text (covered elsewhere).
- iOS, other platforms, and Play Store publishing (an accessibility service would need a policy review).
- Any backend, cloud database or sync. Memory is phone-only, with no export or backup in v1.
- The key proxy. API keys ship in the APK for the hackathon only.
- LangChain.dart, LangGraph, and Genkit's experimental agents and sessions. Genkit Dart's stable API runs the Ask agent's loop; retrieval, Memory and guardrails stay our own Dart (ADR-0009).
- React Native, LangChain.js and LangGraph.js. Reconsidered Dec 14 and rejected; Flutter stays (ADR-0004 amendment).
- On-device speech-to-text or on-device language models (ADR-0005), and any offline-operation claim.
- Translating CallSathi's output into other languages. All output is in English (ADR-0002).
- Automatic actions beyond the OTP shield and the Emergency-contact alert.
- Caller identity verification against any database. The Trust check is a risk estimate, not identity.
- Audio AES-GCM encryption at rest (late Final item only).
- A post-call VoiceGuard pass unless an audio-decode plugin works.
- A commercial release with the current VoiceGuard weights (CC-BY-NC; a retrain is needed).

## Further Notes

- **Build order:**
  - Round 2 (Dec 16–20), best effort, in this order:
    1. Trust check;
    2. OTP shield;
    3. transcript and summary;
    4. Tasks;
    5. Memory search and questions;
    6. Caller brief and Unsaved-person lookup;
    7. everything else.
  - Final (Dec 26–27): detail chips, WhatsApp recap, Save the contact, Promise tracker and widget, Proof clip.
  - If time allows, in this order: Emergency-contact alert and hands-free questions, then daily digest, clash check, missed-call triage, pitch mode, and ADR-0007 streaming.
  - If behind, cut in this order: the Caller brief overlay (move it in-app), liveness on streamed calls, vector search (FTS only), then the fast path.
- **Team:** daemon is now three people (Hashim Bhagad, Asad Ali Khan, Ratnesh Gandhi), but FINAL_PLAN's split assumes two.
  - Dev A is Hashim: the phone, audio, VoiceGuard and the model export.
  - Dev B: Memory, APIs and screens.
  - Assign the third person. A natural split is to give Dev B's screens, onboarding, widget and theme to the third member, or to give them the calibration set, the demo harness and testing.
- **One wording conflict:**
  - FINAL_PLAN says creating a Proof clip "pins that clip".
  - The glossary and BUILD_PLAN say it "pins its call".
  - This spec follows the glossary: the clip and its Call's audio are both pinned. Update FINAL_PLAN to match.
- **Open [verify] items, mostly settled by the Dec 15 smoke scripts and the Dec 16 spike:**
  - mic capture during a call through the accessibility exemption on OriginOS and Android 17;
  - the overlay over the dialer, and the isolate port between Guard and overlay;
  - sqlite-vec loading on top of SQLite3MultipleCiphers, and its metadata-column support;
  - the Sarvam Batch upload and start steps;
  - auto vs fixed language code;
  - the Fireworks model ids, json_schema support on the chosen models, the embeddings dimensions parameter, and latency of the live check (under 4 s);
  - dialer recording folders on vivo and iQOO;
  - Geist Pixel availability as TTF;
  - VoiceGuard ms per window on each phone;
  - Qualcomm AI Hub chipset coverage and terms.
- **Ask the organisers by Dec 15:**
  - system audio access on the iQOO 16;
  - whether work on Dec 21–25 is allowed;
  - whether a labelled replay is acceptable in the demo;
  - what HackTracker counts as agent steps;
  - which provider the AI credits are for;
  - whether the CC-BY-NC weights and pre-exported models are allowed.
- **Biggest risks and their fallbacks:**

  | Risk | Fallback |
  |---|---|
  | No mic audio during calls | Kotlin AudioRecord, then after-call Memory plus the labelled replay |
  | Missing dialer recordings | SAF pick, then our own speaker capture |
  | False alarms on loudspeaker audio | k-of-n windows, own-data thresholds, the voice-only cap, liveness |
  | NPU fails | CPU int8, and say "on the phone" |
  | Wrong speaker attribution | Confirmation before any red state, unknown speakers, Swap speakers |
  | Sarvam outages | The two backup models after a call (ADR-0003), the job queue, the lexicon, seeded Memory |
  | sqlite-vec won't load on top of SQLite3MultipleCiphers | BlobScanIndex over the BLOB columns: automatic at startup, same schema and results |
