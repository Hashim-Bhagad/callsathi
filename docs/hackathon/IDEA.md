# CallSathi: knows who's real, remembers every call

**Track:** Productivity · **Built for:** iQOO 16 · **Team:** daemon

> A call companion for people whose work runs on phone calls. It checks whether the voice on the line is real, warns you about scams as they happen, and turns every call into searchable memory: tasks, recaps, promises and answers.

## The problem

A large share of India's work runs on phone calls. A tiles shop owner takes orders by phone. A property broker juggles buyers, sellers and site visits. A contractor calls plumbers, suppliers and clients all day. Delivery coordinators, recruiters, tutors and freelancers do the same.

They have three problems in common:

1. **Everything lives in their head.** Prices, quantities, dates, addresses and promises are said once on a call and never written down. Most numbers are never saved, so "the mailman" or "the guy who quoted for the tiles" can't be found again.
2. **Disputes and dropped balls.** "I said ₹500, not ₹700." "You promised Friday." Without a record, the one who remembers better wins.
3. **The phone is the front door for scams.** Fake bank, courier and police calls are common, and voice cloning now lets a scammer sound like a boss or a relative from a few seconds of audio.

Our complaint research for this hackathon kept finding the same pains: small businesses drowning in WhatsApp orders and calls, elderly parents falling for phone and UPI scams, and people losing track of documents, promises and deadlines.

## Who it is for

- **People whose income depends on many short calls:** shop owners, brokers, contractors, delivery and logistics coordinators, recruiters, field sales, freelancers.
- **Families:** protecting elderly parents from scam calls.

**Why the trust check belongs in a productivity tool:** every unknown caller is a potential customer or a potential scam, and CallSathi tells you which before you waste the call or lose the money.

## Features

### Before the call
- **Caller brief.** When a known number rings, a card shows the last conversation in one line, open promises both ways and any money mentioned.
- **Unknown-caller lookup.** A number that called before but was never saved shows as "Probably: Raju, courier (2 calls, last on Dec 3)".
- **Missed-call triage.** Missed calls are ranked by what's pending with each person, not by time.

### During the call
- **AI-voice check.** A live meter shows whether the voice is AI-generated, from our VoiceGuard anti-spoofing model, fine-tuned on Indian languages (Hindi, English, Marathi, Tamil, Bengali). It runs on the phone itself. The full model scores 2.97% EER and 0.996 ROC-AUC on held-out test data. The smaller build that runs on the phone scores 5.42% EER and caught 13 of 16 voice clones our team made. Clone detection has been tested in English and Hindi so far.
- **Scam check.** Flags scam talk in what the caller says: OTP or UPI PIN requests, "digital arrest", fake KYC, remote-access apps, and urgency or secrecy around a request for money. Urgency alone is normal in business, so it only raises a caution. It also checks their claims against known facts, such as "banks never ask for your OTP".
- **Liveness challenge.** One tap shows a random phrase ("4-7-2-9 neela") for the caller to repeat. Clone pipelines lag and mispronounce.
- **OTP shield.** If an OTP arrives during a risky call, a full-screen warning with haptics says not to read it out.
- **Emergency-contact alert.** When a call reaches Likely scam, the one person the user chose, such as a family member, gets an SMS asking them to call.
- **Detail chips.** Amounts, dates, phone numbers, addresses and quantities appear as chips during the call, and one tap saves them.
- **Pitch mode.** A teleprompter of your notes highlights the section that matches what's being discussed. You can also ask for a quick AI answer or a web search mid-call.

### After the call
- **Transcript and summary.** A transcript as spoken (Hindi, English, Marathi, Tamil, or any mix of them), a three-line English summary, and who promised what.
- **Tasks to calendar or to-do list.** Action items go to Google Calendar, Google Tasks or the phone's calendar, with the due date taken from the call.
- **WhatsApp recap.** A ready message ("As discussed: 20 boxes by Friday, ₹12,000 total") opens in WhatsApp with one tap.
- **Save the contact.** It suggests a name and role for unsaved numbers ("Raju – courier"), taken from the call.
- **Promise tracker.** Open promises both ways ("You owe Mehta a quote", "Supplier owes delivery by Friday") live on a home-screen widget.
- **Daily digest.** An evening notification lists who called, what's pending and what's due tomorrow.
- **Clash check.** It warns you when promises conflict, for example "You promised Friday delivery to 3 customers."

### Memory: an agent over all your calls
- **Search by role or topic.** Type "mailman" or "tiles" to find the person, their number and when you spoke, even if you never saved them.
- **Ask across calls.** "What rate did the tile supplier quote?" gives the answer, quotes the line and jumps to that moment in the recording.
- **Proof clip.** Share the exact 10-second audio clip where something was agreed, to settle disputes. Making a clip keeps that call's audio, so it isn't deleted after 30 days.
- **Hands-free.** Ask by voice while driving, and the answer is read back to you.

## How it works

### Two audio lanes
Android lets an accessibility service keep using the microphone during a call, while ordinary apps are muted. CallSathi uses this, along with the dialer's own recordings:

- **Live lane, during calls with numbers you haven't saved.** Our accessibility service captures the microphone with the speaker on. The phone runs the AI-voice model on that audio. The same audio streams to Sarvam's speech-to-text for the scam check and the detail chips. If a saved contact sounds like an AI voice, one tap on "Check what they're saying" turns on the same scam check for that call.
- **After-call lane.** The iQOO dialer's own recording gives clean audio from both sides. Sarvam transcribes it, separating the speakers and keeping the mixed language as spoken. From that we build the summary, tasks and recap, and add the call to memory.
- **Before the phone rings.** Android's call-screening role gives us the number in time for the caller brief and the unknown-caller lookup.

### The memory agent (agentic RAG)
Every call becomes a set of searchable passages, each tagged with the contact, speaker, time, amounts, dates and places. Each passage also gets a short English rewrite, so a search for "mailman" finds a call where someone said "dakiya". An AI agent plans each question and uses these tools:

| Tool | What it does |
|---|---|
| `search_calls` | Searches transcript passages by meaning and by keyword, filtered by contact, date or role |
| `get_contact` | Looks up a person and their inferred role, including numbers you never saved |
| `get_promises` | Lists open commitments, both ways |
| `get_clip` | Returns the audio moment behind an answer |
| `create_task` / `add_event` | Adds a task to the to-do list or an event to the calendar |
| `draft_message` | Writes a WhatsApp or SMS recap |

Every answer cites the call and the timestamp it came from, so the user can check it. During a call, the same agent retrieves from your notes and your past calls with that person, to drive pitch mode and the caller brief.

## What the phone does

Our own AI-voice model runs on the iQOO 16. Speech is transcribed by Sarvam, India's own speech AI, which is built for mixed-language phone audio.

| Phone capability | Used for |
|---|---|
| **On-device AI** | The VoiceGuard AI-voice model, run on rolling 4-second windows of live call audio. We aim to run it on the iQOO 16's NPU, with the CPU as the fallback. |
| **Telephony** | The call-screening role, call state and the call log |
| **Audio** | During the call, the mic on speakerphone through our accessibility service; after the call, the dialer's recordings |
| **Accessibility service** | Keeping the mic open during a call, and drawing the live overlay |
| **SMS and notifications** | OTP shield, emergency-contact alert, daily digest |
| **Overlays and haptics** | Live meters and the OTP warning |
| **Calendar and contacts** | Tasks, events and saving contacts |
| **Voice in and out** | Hands-free questions, with answers read aloud |
| **Widget** | Pending promises on the home screen |
| **Storage** | Call memory, kept encrypted on the phone |

**Planned stack:**

- **App:** Flutter, with one small native module for call screening.
- **Speech-to-text:** Sarvam Saaras v4 API, covering Hindi, English, Marathi and Tamil, mixed languages and 8 kHz phone audio. It streams live and also transcribes after the call.
- **AI-voice model:** VoiceGuard XLS-R + AASIST, exported to ONNX and run on the phone: int8 on the CPU now, and on the NPU if the iQOO 16 supports it.
- **Memory agent:** an open language model (DeepSeek V4.1 Flash) on Fireworks AI with tool calling, which also writes the English rewrites.
- **Memory search:** Qwen3 embeddings on Fireworks AI, searched with sqlite-vec plus SQLite's built-in keyword search, all inside one encrypted SQLite database on the phone.

## Privacy

- The AI-voice check runs on the phone, so it works even without network.
- Call audio is sent to Sarvam only to be transcribed. The transcript text is sent to Fireworks AI to write summaries, tasks and search data, and to answer questions. Fireworks doesn't log or store prompts or outputs for open models by default. The first-run screen tells the user both.
- Call memory is kept encrypted on the phone. Audio is deleted after 30 days unless the user pins the call.
- Recording is opt-in, and the first-run screen explains it, in line with India's DPDP Act 2023.
- **The trust check is a risk check, not an identity check.** We show a confidence level, never a flat "fake", and we always suggest calling back on the official number.

## Why it's different

- No consumer app we know of detects AI-cloned voices on regular phone calls in Indian languages.
- No consumer app we know of lets you search past calls by role or topic and ask questions with cited answers.
- Truecaller and the phone makers summarise calls. CallSathi does that and also acts on the call: tasks, recaps, a promise tracker and proof clips.

## Business model

- **Free:** The trust check and scam protection, for personal safety.
- **Paid:** business memory, meaning search, recaps, the promise tracker and the daily digest. The target is India's tens of millions of small businesses and freelancers. Truecaller's paid plans show that people pay for call tools.
- **Running cost:** about ₹250 a day for a heavy user with 100 calls a day, or about ₹2.5 a call. Speech-to-text is most of it; the Fireworks language models cost about ₹31 a day.
- **Licence:** the VoiceGuard weights are licensed for non-commercial use (CC-BY-NC). A commercial release needs the model retrained on commercially licensed data.
- **Partnership:** a pre-installed version on a phone maker's software gets direct access to call audio, with no speakerphone needed, and becomes a selling point for the phone.

## Demo (3 minutes)
1. **Scam call.** An unknown number calls with an AI-cloned voice: "This is SBI, your KYC expires today…". The AI-voice meter goes red and the scam flags light up. The caller fails the liveness challenge, an OTP arrives and the shield blocks it, and the emergency contact gets an alert.
2. **Business call.** A teammate calls as a supplier: "20 boxes, ₹12,000, deliver Friday, site at Koramangala 5th block." Chips appear live. When the call ends, the summary, a Friday task, a WhatsApp recap and a new promise on the widget are ready.
3. **Memory.** We search "tiles" and the supplier appears. We ask by voice, "What did he quote?", and hear "₹12,000 for 20 boxes", with the proof clip.
4. **On-phone proof.** HackTracker shows our AI-voice model running on the phone during the call, on the NPU if the iQOO 16 runs it there.

## Credits
The AI-voice model is our VoiceGuard model, which we fine-tuned before the hackathon from open-source checkpoints: XLS-R by Meta, and AASIST by Clova AI. We use it as a pre-trained model with attribution. Its weights are CC-BY-NC-4.0. All app code is written during the hackathon.
