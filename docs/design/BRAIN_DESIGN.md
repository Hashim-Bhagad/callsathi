# CallSathi Guard brain design

**Build `CallBrain` as a single-owner, event-driven state machine with one active session, a separate post-call queue, and cancellable asynchronous operations.** Keep the Trust rules inside `TrustSession` and recording ingestion inside the Memory package. The brain owns their lifetimes, decides which inputs they receive, and controls when their outputs can cause side effects.

I reviewed the requested [SPEC.md](/home/hashim/iqoo-hackathon/callsathi/docs/SPEC.md), [FINAL_PLAN.md](/home/hashim/iqoo-hackathon/callsathi/docs/planning/FINAL_PLAN.md), [GLOSSARY.md](/home/hashim/iqoo-hackathon/callsathi/GLOSSARY.md), frozen DTOs, ports, schema, platform API, and the existing database implementation. I also checked [ADR-0007](/home/hashim/iqoo-hackathon/callsathi/docs/adr/0007-user-can-stream-a-saved-contact.md) and Android’s platform documentation.

No repository files were changed.

Three decisions matter most before implementation.

1. **Do not capture until the number has passed the Private gate.** An unidentified OFFHOOK is insufficient.
2. **Create a provisional Call at detection, then finalize it at hang-up.** Waiting until hang-up to create the first durable record makes crash recovery and once-only emergency alerts unnecessarily difficult.
3. **Every asynchronous result must carry its originating session identity.** A late inference, transcript, timer or overlay operation must never affect the next call.

There are limits to the guarantees possible with the frozen contracts. Android does not give this app an authoritative per-call identifier through its current event sources. Absolute identity recovery across arbitrary reordered events and conferences is impossible. Likewise, exactly-once delivery through an external SMS API is impossible without provider-side idempotency. The design below chooses privacy and at-most-once sending when certainty is unavailable.

---

## 1. Call-session state machine

### 1.1 States

Use seven states. Keep speaker, connectivity, model readiness and streaming eligibility as independent properties. Encoding those in the state enum would create unnecessary combinations.

| State | Meaning | Permitted work |
|---|---|---|
| `idle` | No current telephone call | Catch-up, post-call jobs, remaining OTP windows |
| `identifying` | Telephone activity exists, identity or Private check unresolved | Identity resolution only |
| `prepared` | Identified, non-Private incoming ring or outgoing attempt | Brief, provisional Call, model prewarm |
| `active` | OFFHOOK received for an allowed session | Capture, Trust, streaming, OTP, emergency alert |
| `suppressed` | Private or permanently unidentified call | Observe terminal phone state only |
| `ambiguous` | Multiple participants, uncertain identity or unsafe recovery | Stop live processing, await reconciliation |
| `closing` | Terminal transition has started | Seal resources and finalize persistent state |

`closing` should be short. A recording search lasting 45 seconds must never occupy the active-session slot.

```text
                         valid identity
idle ── detection ──► identifying ────────────► prepared
                          │                       │
                     Private / unsafe          OFFHOOK
                          │                       │
                          ▼                       ▼
                      suppressed               active
                          │                       │
                          │                  second call /
                          │                  uncertain party
                          │                       ▼
                          │                   ambiguous
                          │                       │
                          └──────── IDLE ─────────┘
                                    │
                                    ▼
                                 closing ──► idle
```

An OFFHOOK received before detection enters `identifying` with `offHookSeen = true`. Successful identification can transition directly into `active`.

### 1.2 Session identity and timestamps

Each accepted session should have:

```dart
final class SessionIdentity {
  final String token;       // Random 128-bit identifier.
  final int generation;     // Increasing within this brain instance.
  final int detectedAtMs;
  final String e164;
  final CallDirection direction;
}
```

Generate a session token only after the Private check passes. While identifying, use a temporary generation number and retain the candidate number only in RAM.

Maintain separately:

- `detectedAtMs` — first credible detection.
- `offHookAtMs` — first accepted OFFHOOK.
- `endedAtMs` — first accepted terminal event.
- `speakerOnSince` and accumulated speaker-on duration.
- `lastPhoneEventAtMs` and recent terminal-event history.
- `audioEpoch`, `streamEpoch` and `challengeId` for operations that can become stale within the same call.

Use epoch milliseconds for DB records, matching and DTOs. Use an injectable monotonic elapsed clock for the 4-second, 5-second, 30-second and 120-second deadlines.

A wall-clock adjustment must never send an emergency alert early.

### 1.3 Event transition rules

| Current state | Event | Action |
|---|---|---|
| `idle` | `detected(number)` | Normalize number, begin Private gate. |
| `idle` | Numberless RINGING or OFFHOOK | Enter `identifying`. Remember whether OFFHOOK was seen. No capture. |
| `idle` | IDLE | Ignore. |
| `identifying` | Number arrives | Resolve the Private gate before any further work. |
| `identifying` | OFFHOOK | Set `offHookSeen`. Continue waiting for identity. |
| `identifying` | IDLE | Drop pending identity work. Schedule call-log reconciliation. |
| `prepared` | Duplicate detection | Merge missing information. Keep the existing session. |
| `prepared` | OFFHOOK | Persist the transition and start capture exactly once. |
| `prepared` | IDLE | Finalize as an unanswered attempt, subject to call-log reconciliation. |
| `active` | Duplicate OFFHOOK | Ignore. |
| `active` | Duplicate detection for the same attempt | Ignore. |
| `active` | Credible second ring or different number | Enter `ambiguous` immediately. |
| `active` | Speaker change | Apply the audio rules below. |
| `active` | IDLE | Execute terminal transition immediately. |
| `suppressed` | Any nonterminal event | Ignore. Never promote it into a live session. |
| `ambiguous` | OFFHOOK | Remain ambiguous. The original participant cannot be established reliably. |
| `ambiguous` | All calls idle | Finalize any previously accepted session conservatively and reconcile the log. |
| `closing` | New legitimate call | Give it a fresh generation and independent resources after the old mic is stopped. |

Android can emit two phone-state broadcasts, one with a number and one without, in either order. OFFHOOK includes dialing and held calls. RINGING includes call waiting. These are documented platform behaviours that the normalization layer must expect. [Android TelephonyManager](https://developer.android.com/reference/android/telephony/TelephonyManager)

### 1.4 Duplicated, late and out-of-order events

Put a small event normalizer before the state machine.

- Normalize E.164 consistently across screening, phone state, contacts and call log.
- A numberless duplicate must never replace a known number.
- Coalesce repeated identical phone-state edges.
- Treat matching screening and phone-state detections as one attempt when number, direction and timing agree.
- Retain a small, RAM-only history of completed attempts to reject stale detections and callbacks.
- Reject events with a credible occurrence timestamp preceding the current attempt.
- An IDLE received while identifying invalidates all pending lookups immediately.
- Do not reopen a completed call because a delayed screening callback arrives. Require fresh phone activity or an authoritative current-state check.

I'd start with a **three-second correlation tolerance** for matching detection sources and a **five-second wait for late identity after an unidentified OFFHOOK**. These are configurable heuristics, not Android guarantees.

A fresh RINGING edge after an established active call must be treated as possible call waiting, even if the number matches. Distinguish it from the second copy of the original broadcast where possible.

**Important contract gap:** `CallEvent` lacks an explicit numberless RINGING constructor, subscription ID, native call identifier and current-state snapshot. The general `CallEvent(kind: CallEventKind.detected, ...)` constructor already allows a missing number. Use that for numberless ringing. Add optional subscription and native occurrence metadata later if available.

For dual-SIM devices, the adapter should aggregate state across subscriptions before emitting terminal IDLE. An idle SIM must not terminate another SIM's call.

### 1.5 Private gate

This is the first operation after normalization on every entry path, including call-log catch-up and recovery.

```text
valid E.164
    → HMAC-SHA256 using the existing Keystore-backed key
    → indexed private_number lookup
    → only if absent, continue
```

On a match:

- Drop the candidate number and any associated metadata from RAM.
- Enter `suppressed`.
- Create no Person, Call, job, trust event or audio file.
- Never start contact lookup, VoiceGuard prewarm, realtime transcription or overlay presentation.
- Suppress shield presentation during this Private call, including a prior call's still-open shield window.
- Do not log the number, even in Debug.

Preload the HMAC key when the Guard starts. If the key, encrypted database or privacy data cannot be read, fail closed. Never interpret an exception as an empty Private list.

The check must also occur inside the transaction that creates the provisional Call. This closes the race where the User marks a Person Private between the initial lookup and insertion.

For a mid-call **Mark Private** action:

1. Immediately invalidate the session, close audio and streaming, dismiss the overlay and cancel live timers.
2. Atomically insert the HMACs, invalidate ingestion and cascade-delete the Person.
3. Delete audio files, including temporary captures and staged recording copies.
4. Discard all late completions.

The app must notify the Guard of privacy edits through foreground-task messaging. The database remains authoritative. Revalidate before starting a new upload or committing a result.

Previously transmitted audio cannot be recalled. The privacy guarantee for a newly added Private person applies from the moment the change is enforced.

### 1.6 Outgoing calls and ringback

Screening supplies the outgoing number and direction. Prewarm immediately after the Private gate.

OFFHOOK means the outgoing attempt is underway. It does not establish that the Other party answered.

For outgoing calls:

- Begin eligible local capture on OFFHOOK.
- Keep `TrustState.checking` until usable speech exists.
- Reject ringback windows using the planned 400 Hz Goertzel detector, cadence and voiced-frame gates.
- Never count ringback, silence or automated connection tones as evidence of a human voice.
- Avoid sending pure ringback to realtime transcription where practical.
- Use call-log duration as the authoritative talk duration once available.

An outgoing attempt with zero talk duration becomes an outgoing metadata-only Call. It should never reach the Batch pipeline.

The current `CallEnded.durationS` uses elapsed wall-clock time. That can include ringing or dialing. **Do not use it as the authoritative ten-second Batch eligibility test.**

### 1.7 Missed and rejected calls

Preserve a metadata-only Call for a non-Private missed or rejected incoming call. The frozen `CallDirection` has no rejected variant, so map both to `missed` with zero talk duration.

No recording job, transcription, Trust assessment, emergency alert or new post-call OTP eligibility.

Android exposes missed and rejected as separate call-log types. Preserve that distinction in an optional field later if the UI needs it. [Android CallLog.Calls](https://developer.android.com/reference/android/provider/CallLog.Calls)

### 1.8 Call waiting and conferences

**Stop live capture as soon as a second participant becomes credible.**

One microphone stream and aggregate phone-state events cannot establish whose voice is being recorded. The new participant could be Private.

On entering `ambiguous`:

- Invalidate the audio and stream epochs.
- Stop the mic and socket.
- Erase the ring and discard pending windows.
- Cancel liveness, confirmation and unclaimed emergency timers.
- Dismiss the active overlay.
- Discard the temporary WAV, conservatively.
- Retain already committed evidence for the original non-Private Call.
- Do not automatically attach a potentially mixed conference recording.

Wait for all calls to become idle, then reconcile eligible numbers from the call log independently. Put uncertain recording matches into `needs_pick` or metadata-only.

This sacrifices live coverage when a second call is declined. With the current contracts, that is the safer tradeoff.

Conferences joined without an observable second-call signal remain an Android limitation. Do not promise absolute participant detection.

### 1.9 Speaker and network transitions

| Transition | Required behaviour |
|---|---|
| Speaker initially off | Show `notChecked` with `speaker_off`. Unsaved person gets the speaker banner. |
| Speaker turns on | Start a fresh contiguous audio epoch. Clear old window history and wait for sufficient new evidence. |
| Speaker turns off | Stop VoiceGuard scoring immediately. Invalidate pending inference results, clear the ring, suspend live speech analysis and mark an active challenge inconclusive. |
| Network lost | Keep local VoiceGuard running. Invalidate the socket generation. Show offline mode and cap new voice evidence at Be careful. |
| Network restored | Reconnect only if the session remains eligible. Resume with fresh audio. Never replay the gap. |
| Model unavailable | Show Not checked with an explicit reason. Do not synthesize a human result from missing scores. |

Follow FINAL_PLAN's whole-call temporary WAV policy. Use only speaker-on intervals for VoiceGuard and live speech analysis. Retain a fallback recording only when there is meaningful speaker-on coverage. Store the actual `speaker_on_s`.

Keep established risk evidence separate from the current availability of checks. If a confirmed Likely scam call loses its network, the existing evidence remains valid. Display the earlier warning with an offline explanation. The same principle applies when the speaker goes off, although the current voice assessment must explicitly say it cannot continue.

A previously confirmed scam should not appear safe because somebody persuaded the User to turn off the speaker.

### 1.10 Guard killed mid-call

On Guard startup:

1. Open and validate the encrypted database.
2. Recover incomplete Calls and expired job leases.
3. Reconcile current phone activity, if available.
4. Run call-log catch-up.
5. Sweep orphaned temporary files.

If an unfinished Call exists and Android reports OFFHOOK, resume live capture **only if current identity can be established unambiguously and passes the Private gate again**.

Otherwise enter `ambiguous` until IDLE. Keep the provisional row for reconciliation.

Never restore:

- A previous audio ring.
- An in-flight confirmation.
- A previous liveness challenge.
- A partially elapsed five-second emergency timer.
- A previous live-stream opt-in without sufficient session identity.

A durable emergency claim, if present, survives restart and prevents resending.

If no active telephone call exists, close the incomplete row using matching call-log timing. Without a match, retain a metadata-only interrupted Call with the best known timing. Never invent a recording or Trust result.

---

## 2. Concurrency inside the Guard isolate

### 2.1 One synchronous event reducer

Use a small event queue with a synchronous reducer.

```dart
void dispatch(BrainEvent event) {
  pending.add(event);
  if (draining) return;

  draining = true;
  try {
    while (pending.isNotEmpty) {
      reduce(pending.removeFirst());
    }
  } finally {
    draining = false;
  }
}
```

`reduce()` mutates session state and starts effects. It never awaits network calls, inference or long file operations.

Every asynchronous effect posts a typed completion event carrying its originating token.

```dart
final token = session.token;
final epoch = session.audioEpoch;

engine.infer(window).then(
  (score) => dispatch(InferenceFinished(token, epoch, score)),
  onError: (Object error) =>
      dispatch(InferenceFailed(token, epoch, error)),
);
```

The completion handler verifies the token and epoch before using the result.

This prevents the classic failure where an awaited cloud operation returns after hang-up and updates the next person's overlay.

### 2.2 What is serialized

| Work | Concurrency rule |
|---|---|
| Session transitions | One reducer, strictly serialized |
| TrustSession mutation | Reducer only |
| Ring-buffer writes | Synchronous, cheap, single owner |
| VoiceGuard inference | At most one globally, plus one replaceable pending window |
| VoiceGuard load/unload | Serialized against each other and inference |
| Realtime socket | One eligible stream generation per session |
| Tier-2 confirmation | One active request plus one coalesced pending batch |
| Overlay updates | Latest snapshot at most every 200 ms |
| SMS authorization | One durable claim transaction per Call |
| SQLite writes | Short synchronous transactions on the Guard connection |
| Recording and ingestion jobs | One claimed job at a time initially |
| Large JSON processing | `Isolate.run` where worthwhile |

Mic capture, socket I/O, inference, tier-2 HTTP and post-call remote requests can overlap.

Prefer deferring CPU-heavy post-call work when a new live call begins. A Batch status poll is cheap enough to continue.

### 2.3 PCM and VoiceGuard scheduling

At 16 kHz mono PCM16:

- Eight-second ring = **128,000 samples / 256,000 bytes**.
- Inference window = **64,600 samples / 129,200 bytes**.
- Float32 input = **258,400 bytes**.

Use a preallocated circular `Int16List`. Track an absolute sample counter.

For each frame:

1. Verify session token and capture epoch.
2. Append to the WAV writer.
3. Append eligible contiguous samples to the ring.
4. Feed the eligible open socket.
5. Ask `TrustSession` whether a scoring window is due.

A missed frame or unexplained timestamp gap breaks continuity. Clear the window history for that audio epoch. Never stitch across a gap.

For inference:

```text
valid window due
    ├── engine free → infer now
    └── engine busy → replace pending window with newest valid one

inference completes
    → release global busy flag
    → accept result only if token and epoch remain current
    → launch newest still-valid pending window, if any
```

Release the global busy flag even when the completed result belongs to a dead session.

The pending slot must own a copy. A view into the circular buffer will be overwritten before inference finishes.

Keep the specified cadence inside `TrustSession`:

- 2 seconds initially.
- 10 seconds after 30 seconds and five settled human windows.
- Return to 2 seconds on suspicious evidence or a challenge.
- Stretch to at least `1.25 × measuredInferenceTime` when inference exceeds 1.6 seconds.

The model receives only full contiguous, quality-approved windows. Repeat-padding belongs to preprocessing compatibility and dedicated model checks, never to fabricated live evidence.

### 2.4 Realtime WebSocket

Use a factory that returns a fresh `RealtimeTranscriber` for each new connection generation. The existing port is suitable for that.

Subscribe to `events` and `connected` before `start()`.

- Keep the last 90 seconds of final transcript segments in RAM.
- Build confirmation requests using the last 60 seconds.
- Partial transcripts are display-only.
- Deduplicate repeated final segments within each stream generation.
- Translate socket-relative timestamps into session-relative timestamps after reconnect.
- Drop queued PCM on disconnect.
- Reconnect after 1, 2 and 4 seconds, then wait for a connectivity change or a bounded later retry.

Choose one owner for reconnect behaviour. If the adapter retries internally, the brain should observe connection state without starting a second retry loop.

A network connection indicator does not prove Sarvam is reachable. Treat socket failure, service outage and exhausted quota as unavailable streaming, with appropriate retry classifications.

### 2.5 Tier-2 confirmation

On a strong final-segment hit:

- Assign a hit identity including the segment and category.
- Show `checkingWhatWasSaid` immediately.
- Preserve the existing Trust level during confirmation.
- Start a four-second deadline measured from the hit.
- Send a snapshot of the eligible final transcript context.

If another hit occurs during the request, coalesce it into the next request without extending the first deadline. Each relevant hit retains its own deadline.

Prevent the same final segment being counted twice because it was duplicated on the socket.

On timeout, apply FINAL_PLAN §6.2 through `TrustSession`:

- One unconfirmed strong segment → Be careful.
- Two distinct strong segments → fallback confirmation.

A late answer must not trigger an additional escalation or emergency alert after the operation has expired.

There is a safety conflict in this fallback, discussed in section 7.

### 2.6 SMS background handler

The background SMS handler should perform the minimum possible work:

1. Assemble multipart messages.
2. Classify OTP, financial and delivery properties using the shared pure Dart classifier.
3. Forward only those flags, the receipt timestamp and an opaque deduplication identifier to the Guard.
4. Drop the body immediately.

Example:

```dart
SmsSignal(
  eventId: 'opaque-platform-event-id',
  receivedAtMs: timestamp,
  isOtp: true,
  isFinancial: true,
  isDelivery: false,
)
```

The Guard decides whether the shield fires.

Do not put SMS bodies in foreground-task messages, SQLite, preferences, crash breadcrumbs, provider requests or overlay DTOs. Do not persist a hash of the OTP either.

If the Guard is unavailable, a background handler cannot reliably recreate the live session. Avoid queuing stale OTP bodies for later processing.

### 2.7 Overlay

Maintain a single latest `LiveCallView` snapshot and a dirty flag.

- `show()` once when the brief becomes available.
- Send subsequent snapshots no more frequently than every 200 ms.
- Use the latest snapshot when the timer fires.
- Cancel pending snapshots on termination.
- `dismiss()` and `showOtpShield()` are immediate control operations.
- Serialize asynchronous show/update/dismiss effects so a delayed show cannot reopen a closed overlay.
- Keep OTP presentation independent from ordinary call-view dismissal.

The overlay can animate its own meter between snapshots at 10 Hz.

The UI must derive the callback advice from the Trust level even when the single `TrustState.banner` slot contains an offline or confirmation banner.

### 2.8 Where `Isolate.run` helps

Use it for large Batch JSON decoding, substantial transcript processing and unusually large embedding transformations.

Do not use it for:

- Every PCM frame.
- Ordinary lexicon matching.
- Trust fusion.
- Small JSON messages.
- Individual SQLite statements.
- Every VoiceGuard inference.

The model session should remain loaded in one place. If ONNX inference stalls the platform thread, use a persistent inference isolate or native worker as FINAL_PLAN allows.

One significant risk in the existing [database.dart](/home/hashim/iqoo-hackathon/callsathi/packages/callsathi_core/lib/src/memory/database.dart) is that `sqlite3` operations are synchronous. A three-second busy timeout could freeze the entire Guard isolate.

Keep both engines' write transactions extremely short. Never perform HTTP, file copies or asynchronous operations inside `MemoryDatabase.transaction`. If lock contention appears in the device spike, move the Guard's single DB connection to a dedicated persistent database isolate. Do not add a new connection for each operation.

---

## 3. Persistence and recovery

### 3.1 Write schedule

The current [schema.dart](/home/hashim/iqoo-hackathon/callsathi/packages/callsathi_core/lib/src/memory/schema.dart) already supports provisional Calls through nullable `ended_at`. No new table is required for the first implementation.

| Moment | Durable operation |
|---|---|
| Ring, before Private gate | Nothing |
| Ring, after gate | Read the brief, then atomically resolve Person and insert provisional Call with `source_key = live:<randomToken>`, `ended_at = NULL`, `trust_level = unchecked`. |
| OFFHOOK | Record the answered transition and timestamp in a guarded session checkpoint. Associate an opaque temporary WAV path. |
| During | Persist meaningful Trust transitions and qualifying evidence. Update speaker/stream checkpoints periodically or on transitions. |
| Emergency threshold | Atomically claim the single alert before invoking `SmsGateway`. |
| Hang-up | Atomically finalize Call timing, Trust, speaker duration, model facts, remaining trust events and initial recording job. |
| Recording matched | Commit the chosen audio path, source and expiry together with the next job. Remove obsolete temporary audio. |
| STT submitted | Persist `stt_job_id` before scheduling any further submission attempts. |
| Digest available | Commit validated transcript, Passages, FTS, entities, Promises, Tasks and Person refresh under revision checks. |
| Embeddings available | Commit only against the same surviving Call and processing revision. |
| Completion | Notify once and refresh widget data. |

For the minimal implementation, use one `meta` entry such as `guard.active.v1` containing the Call ID, immutable session token, off-hook timestamp and checkpoint information. Keep no raw number there. The provisional Call already owns it.

Clear this checkpoint in the same transaction that finalizes or deletes the corresponding Call.

Use `TrustLevel.dbValue` for persistence. `checking` is a display state and violates the database CHECK constraint if stored verbatim.

Do not count provisional or unanswered rows as previous conversations in the Caller brief.

### 3.2 Hang-up ordering

The precise order matters.

**Immediately, without waiting for remote work:**

1. Freeze the session's end timestamp and final accepted Trust state.
2. Invalidate live callbacks and timers.
3. Stop accepting PCM.
4. Request native mic stop.
5. Cancel the pending scoring window and erase the RAM ring.
6. Dismiss the ordinary overlay.
7. Request realtime `stop()` to send the end event.
8. Close and finalize the WAV writer.
9. Finalize the database row and enqueue recording discovery.
10. Release the live-session slot.

The WAV close and DB finalization must retain their own immutable closing context. Never refer back to `currentSession` after an asynchronous wait.

If WAV finalization fails, still finalize the Call and search for the dialer's recording.

A hanging socket close must never delay capture shutdown.

### 3.3 Source keys and reconciliation

This is the most important persistence issue in the frozen contracts.

[`CallLogEntry.sourceKey`](/home/hashim/iqoo-hackathon/callsathi/packages/callsathi_core/lib/src/ports/ports.dart) is:

```dart
'log:$e164:$startedAtMs'
```

Live screening timestamps and Android call-log timestamps can differ. Constructing the same string from the live detection timestamp does not guarantee deduplication.

Use a provisional live source key, followed by canonicalization.

When processing a call-log entry:

1. Apply the Private gate.
2. Check for an exact existing `source_key`.
3. Otherwise find unmatched live rows with the same normalized number, compatible direction and overlapping call interval.
4. Prefer a single uniquely compatible row, using duration and timing together.
5. Replace its `source_key` with the canonical log key in the same transaction.
6. Update authoritative duration and direction.
7. Insert a new recovered Call only if no compatible live row exists.
8. If candidates are ambiguous, defer reconciliation. Do not start a duplicate Batch job.

Keep the session's internal immutable identity separate from the mutable source key.

Avoid matching solely by number and a broad time range. Back-to-back calls to the same Person are common.

### 3.4 Watermark

A strict timestamp-only watermark is insufficient for late Android call-log insertion, equal timestamps and deletion recovery.

Recommended minimal design:

- Call `entriesSince(watermark - overlap)` with a small overlap, initially five minutes.
- Process entries oldest first.
- Advance the watermark monotonically over completed or deliberately excluded entries.
- Use the unique canonical source key for deduplication.
- Process identical-timestamp groups together.
- Never advance the watermark on permission failures or an incomplete scan.
- Reconcile on Guard startup, app open and after live hang-up.

Run another reconciliation alongside the recording polls if the log entry was not visible initially.

**Deletion needs a tombstone or equivalent exclusion.** An overlap scan could otherwise re-import a deleted Person's old calls.

For a one-day implementation, store an HMAC-keyed deletion cutoff in `meta`, covering calls started at or before the deletion time. Future genuinely new calls from a deleted, non-Private number remain eligible.

For a Private person, `private_number` already provides the permanent exclusion.

Update deletion suppression in the same transaction as deleting the Person. A watermark alone cannot guarantee that delayed log entries will never resurrect erased data.

### 3.5 Job idempotency and `ingest_rev`

Every job should carry:

```dart
{
  "callId": 42,
  "ingestRev": 3,
  "sessionToken": "...",
  "step": "digest"
}
```

The stable token can be represented through an immutable creation identifier held by the ingestion repository. It protects against SQLite integer row-ID reuse after deletion.

Before costly work, check that:

- The Call still exists.
- Its revision and identity match.
- Its number remains eligible.
- The corresponding milestone is unfinished.

Repeat those checks **inside the commit transaction**.

If invalid, discard the result and remove any staged files. Never recreate a missing Person or Call from a late result.

Use a transactional conditional job claim so the Guard and WorkManager cannot run the same job concurrently. Include a lease expiry for abandoned `running` jobs.

The current job table lacks a unique `(call_id, kind, revision)` constraint. For day one, check and enqueue inside `BEGIN IMMEDIATE`. Add an appropriate unique index in a later migration if needed.

Once `stt_job_id` exists, always poll it. There is still a narrow failure interval between remote job creation and persisting the ID. Exact remote submission deduplication requires a provider idempotency mechanism. Without that, guarantee idempotent local ingestion and minimize the remote submission gap.

### 3.6 Temporary WAV lifecycle

Use opaque filenames:

```text
capture/<sessionToken>.wav.part
capture/<sessionToken>.wav
recordings/<sessionToken>.<extension>
```

Never include numbers or contact names in filenames.

- Start writing only after the Private gate and OFFHOOK.
- Write a placeholder WAV header, finalize it on close, then rename atomically.
- Do not expose an incomplete WAV to ingestion.
- Assign a single clear owner to each file.
- Delete temporary capture after a verified dialer copy is committed.
- Promote an eligible fallback WAV at 45 seconds if no recording was found.
- Delete unsatisfactory, speaker-off-only or ambiguous captures.
- On deletion, privacy revocation or failed capture, close and unlink immediately.
- On startup, sweep orphaned `.part` and completed temporary files after checking current Call/job references.

For failed deletion, create a cleanup job with `call_id = NULL` and an opaque path. Otherwise a cascading Call deletion can remove the cleanup job itself.

Use file staging before DB commit and orphan cleanup afterward. SQLite transactions cannot atomically include filesystem operations.

For the RAM ring, overwrite the backing buffer on terminal transitions, speaker discontinuities and privacy revocation. Also clear pending copies and release inference-owned input after completion. Do not mutate a buffer while native inference still owns it.

### 3.7 Recording selection

Use the planned absolute post-hang-up offsets of **2, 5, 15 and 45 seconds**.

- Search MediaStore, then the configured SAF folder.
- Require a time-compatible candidate.
- Require duration within `max(5 seconds, 10% of talk duration)`.
- Require stable file size across two observations.
- Require a single best match.

If multiple plausible files remain, set `needsRecordingPick`. Never silently choose the newest file.

Distinguish *ambiguous recording* from *no recording*. A genuinely absent recording allows the speaker-capture fallback. An ambiguous dialer match requires explicit resolution.

For calls without reliable recording eligibility, keep metadata. After-call scam signals from diarized audio can produce the story 61 warning, but must not send a retroactive emergency SMS.

---

## 4. Timing rules across hang-up

| Feature | Policy |
|---|---|
| OTP shield | Eligible during a qualifying active call and for `0 ≤ elapsed < 120s` after hang-up. |
| Emergency SMS | Require five continuous seconds at an eligible Likely scam level while the call remains active. |
| VoiceGuard | Unload 30 seconds after the last eligible call ends, unless another call needs it. |
| Liveness | Pending challenge becomes Inconclusive immediately at hang-up. |
| Tier-2 confirmation | Cancel on hang-up. Ignore future responses and timeout events. |
| Realtime stream | End immediately. Ignore late transcript finals for live Trust and automatic actions. |
| Recording discovery | Starts at hang-up independently of the live session. |
| Draft summary | Optional separate post-call task using the frozen eligible live text. |

### 4.1 OTP shield

Maintain small, expiring eligibility records independent of `currentSession`.

```dart
final class ShieldEligibility {
  final int callId;
  final int endedAtMs;
  final bool wasUnsaved;
  final bool hadQualifyingRisk;
}
```

Use the applicable established Trust evidence at hang-up, accounting for legitimate liveness or attribution corrections.

The simplified predicate is:

```dart
isOtp &&
!isDelivery &&
eligibleCalls.any((c) =>
    c.risky || (c.unsaved && isFinancial))
```

Keep multiple recent windows if calls happen close together. A new legitimate call should not accidentally erase a qualifying previous window.

Suppress automatic presentation during a Private or unresolved-identity call. Recheck the corresponding Call still exists before using reconstructed post-call eligibility.

Store only the eligibility snapshot needed to recover the window. A `trust_event` entry with `kind = 'level'` and a small final-state detail is sufficient. On restart, reconstruct only unexpired windows. Never create one from an unrelated historical call-log import.

For delayed SMS broadcasts, validate the original receipt time where available and reject messages whose useful protection window has already passed. Deduplicate repeated deliveries without retaining the code.

### 4.2 Emergency SMS

Use a monotonic deadline established on the transition into Likely scam.

```text
T + 0.0s    Likely scam established
T + 4.9s    hang-up → cancel, zero SMS
T + 5.0s    still active and eligible → claim and send
T + 5.1s    repeated red result → no second SMS
```

The eligible interval must be continuous. If qualifying evidence is legitimately withdrawn before the deadline, cancel the timer.

At the deadline:

1. Verify the current session, active status and current eligibility.
2. Verify an Emergency contact is configured and SMS capability exists.
3. In a transaction, check for an existing `trust_event(kind = 'alert')`.
4. If absent, insert an alert claim with value `unknown`.
5. Commit.
6. Invoke `SmsGateway.send()` once.
7. Change the same event to `sent`, `failed` or `unknown`.

Use the approved short reason text and the Other party's number. Never include raw transcript quotes, SMS contents or a code.

A crash after the claim but before sending may lose one alert. A crash after sending will not duplicate one. This is the appropriate implementation of **never resend automatically**.

Never enqueue SMS as a retryable ingestion job.

If hang-up and the deadline are simultaneously queued, process an already-observed terminal event first. A delayed timer must never authorize sending after the call has ended.

The existing [database configuration](/home/hashim/iqoo-hackathon/callsathi/packages/callsathi_core/lib/src/memory/database.dart) uses WAL with `synchronous=NORMAL`. Committed transactions survive an application-process crash, but a device power failure can lose a recent transaction. If once-only alerts must survive sudden power loss, use `synchronous=FULL` for the connection handling durable claims. [SQLite synchronous documentation](https://www.sqlite.org/pragma.html#pragma_synchronous)

### 4.3 VoiceGuard unload

Use one model lifecycle coordinator shared across sessions.

- On ring, cancel any pending unload.
- Reuse the existing compatible model if loaded.
- Coalesce concurrent load requests.
- At hang-up, schedule unload for 30 seconds later.
- When the timer fires, verify there is still no eligible session.
- If inference is still running, mark unload pending and release after inference completes.

If another call arrives during unload, finish unloading, then load again. Never invoke `load`, `infer` and `unload` concurrently on the same native session.

### 4.4 Liveness and confirmation

A liveness challenge is scoped to its session and challenge ID. On hang-up, timeout, insufficient audio or interrupted response, complete as Inconclusive. It must never become a failure because the conversation ended.

For a pending tier-2 request at hang-up:

- Cancel its deadline.
- Discard its response when it eventually arrives.
- Preserve only established Trust evidence.
- Record the unresolved lexicon hit as unconfirmed evidence if useful for Call detail.
- Let the diarized post-call digest evaluate the conversation independently.

No five-second alert timer can begin after hang-up.

---

## 5. Proposed pure Dart `CallBrain` API

Keep the frozen DTOs and existing ports unchanged. Add a small brain-owned adapter boundary for capture control and implement it in the foreground-service layer.

The following are proposed signatures, not existing repository classes.

```dart
import 'dart:async';
import 'dart:typed_data';

abstract interface class CaptureControl {
  Future<void> start({
    required String token,
    required int audioEpoch,
  });

  Future<void> stop({required String token});
}

abstract interface class BrainScheduler {
  int elapsedMs();

  void Function() schedule(
    Duration delay,
    void Function() callback,
  );
}

typedef RealtimeFactory = RealtimeTranscriber Function();

final class CallBrain {
  CallBrain({
    required Clock clock,
    required BrainScheduler scheduler,
    required MemoryDatabase database,
    required SecretStore secrets,
    required ContactsSource contacts,
    required CallLogSource callLog,
    required CaptureControl capture,
    required VoiceGuardEngine voiceGuard,
    required RealtimeFactory realtimeFactory,
    required LlmClient llm,
    required SmsGateway sms,
    required OverlaySink overlay,
    required Notifier notifier,
    required Connectivity connectivity,
    required BrainStore store,
    required AfterCallQueue afterCall,
    required CaptureFiles files,
    required TrustSessionFactory trustFactory,
    required BrainSettings settings,
    Log log = const NullLog(),
  });

  Future<void> start({
    PhoneSnapshot? currentPhoneState,
  });

  void onCallEvent(CallEvent event);

  void onPcm(
    Uint8List pcm16le, {
    required String token,
    required int audioEpoch,
    required int capturedAtMs,
  });

  void onSms(SmsSignal signal);

  void onCommand(BrainCommand command);

  Future<void> reconcileCallLog();

  Future<void> drainDueJobs();

  Stream<TrustState> get trustStates;

  Stream<LiveCallView> get liveViews;

  Stream<CallEnded> get endedCalls;

  Future<void> dispose();
}
```

`BrainStore`, `AfterCallQueue`, `CaptureFiles` and `TrustSessionFactory` are thin integration boundaries over the parallel agents' work. Avoid implementing another independent repository layer if their existing interfaces already provide these operations.

`endedCalls` is observational. Persist the initial after-call job in the finalization transaction. A stream listener must never be required for ingestion to happen.

### Commands

```dart
sealed class BrainCommand {
  const BrainCommand();
}

final class StartLiveCheck extends BrainCommand {
  const StartLiveCheck(this.token);
  final String token;
}

final class SubmitManualLiveness extends BrainCommand {
  const SubmitManualLiveness(
    this.token,
    this.challengeId,
    this.repeated,
  );

  final String token;
  final int challengeId;
  final bool repeated;
}

final class CheckWhatTheyAreSaying extends BrainCommand {
  const CheckWhatTheyAreSaying(this.token);
  final String token;
}

final class PrivacyChanged extends BrainCommand {
  const PrivacyChanged();
}

final class AppOpened extends BrainCommand {
  const AppOpened();
}

final class SettingsChanged extends BrainCommand {
  const SettingsChanged();
}
```

Include the session token in every call-specific UI command. A tap on an old overlay must not start streaming a different Saved contact's call.

Communicate it through the foreground-task or overlay message envelope. No frozen DTO change is necessary.

### TaskHandler responsibilities

The Flutter `TaskHandler` should do little more than:

- Open dependencies and construct the brain.
- Attach phone-state and screening subscriptions.
- Forward PCM with the token captured when starting that particular mic stream.
- Decode incoming app commands.
- Forward sanitized SMS signals.
- Provide the latest phone and speaker snapshots.
- Dispose subscriptions on destruction.

The current [PlatformApi](/home/hashim/iqoo-hackathon/callsathi/app/lib/platform/platform_api.dart) exposes protection start/stop but lacks a generic command and live-state channel. Add a separate Guard bridge or a typed platform extension, updating `FakePlatformApi` if the interface is extended.

Keep the pure Dart core completely independent of Flutter service APIs.

### Replay and scripted calls

Use the same brain with different dependencies and an event source.

```dart
abstract interface class CallScript {
  Future<void> play(
    CallBrain brain,
    BrainScheduler scheduler,
  );
}
```

A replay feeds:

```text
detected(source: replay)
offHook(source: replay)
speaker(on: true, source: replay)
PCM chunks from the WAV at simulated real-time cadence
optional synthetic SMS and UI commands
hungUp(source: replay)
```

Debug replay should use the real VoiceGuard and Trust path with controlled audio. Tests can inject canned VoiceGuard results, socket finals and LLM answers.

Safety requirements:

- `LiveCallView.replay = true` on every frame.
- `CallEnded.replay = true`.
- `call.is_replay = 1` if persisted.
- `replay:<randomToken>` source keys.
- A fake or recording `SmsGateway` is mandatory.
- No real microphone.
- No production call-log reconciliation for replay sessions.
- No production Person/profile merge.
- No real notifications that resemble live danger.
- Use the replay WAV as its explicit audio source.
- Abort replay immediately when real telephone activity arrives.

Prefer a separate in-memory replay database or a separate sample store. This keeps replay data out of real Caller briefs and retrieval without requiring every query to remember a filter.

Use the existing `FakeClock`, `FakeConnectivity`, `FakeLlmClient` and `RecordingNotifier` from [fakes.dart](/home/hashim/iqoo-hackathon/callsathi/packages/callsathi_core/lib/src/testing/fakes.dart).

**`FakeClock.advance()` alone is insufficient.** A deterministic scheduler must also execute due deadlines and permit fake asynchronous completions to be released in arbitrary order.

---

## 6. Twenty highest-value scripted-call tests

Assert through public inputs, TrustState observations, captured port effects, files and DB contents.

Use these abbreviations:

- **C** — Checking
- **N** — Not checked
- **G** — Looks real
- **Y** — Be careful
- **R** — Likely scam
- **Q** — Checking what was said banner, with the previous level unchanged
- **Ø** — No presented Trust state

The order reflects the product risk each test retires.

| # | Input script | Expected Trust and effects | Persistent result |
|---|---|---|---|
| **1** | Private number, duplicate screening and RINGING, OFFHOOK, PCM, OTP, hang-up, call-log rescan | Ø. Zero mic starts, sockets, overlays, shields, model prewarms and SMS. | No Person, Call, trust event, recording or job. |
| **2** | Numberless OFFHOOK, PCM arrives, delayed detection identifies Private person | Ø throughout. Drop all early PCM. | No stored data or files. |
| **3** | Active Unsaved call, streaming and recording, User marks Private, late inference and LLM complete, log rescan | C then immediate dismissal. No further processing or alert. | HMAC retained. Person data, jobs, audio, FTS and vector rows absent. |
| **4** | Unsaved call, strong OTP request confirmed as Other party, remain connected for 8 seconds, repeated strong segments | C → C+Q → R. One SMS at five continuous seconds. | One Call and one alert event marked sent. |
| **5** | Same confirmed scam, hang up at 4.9 seconds, advance time another minute | C → R → dismissed. Zero SMS. | Final R preserved. No alert claim. |
| **6** | Emergency send returns unknown, kill Guard before or after result, restart and rescan | R before death. Exactly one gateway invocation across recovery. | One durable alert claim or unknown result. Never queued for retry. |
| **7** | User says “I will never share my OTP”, LLM attributes it to User | G → G+Q → G, or C if insufficient voice evidence. Zero alert. | No confirmed credential reason. |
| **8** | Unsaved call, repeated financial OTP, delivery OTP, financial OTP at +119,999 ms and +120,000 ms | One shield per distinct valid SMS. Delivery and exact 120-second boundary excluded. | No SMS body or OTP anywhere. Sanitized shield events only. |
| **9** | Saved contact, human voice, financial OTP, then confirmed AI voice and non-delivery OTP | C → G → Y. First OTP ignored, second shield fires. No automatic stream or emergency SMS. | Saved call capped at Y. |
| **10** | Duplicate screening, numberless and numbered RINGING, repeated OFFHOOK, repeated IDLE, late original screening | One brief, one capture, one dismissal. | Exactly one Call and one recording job. |
| **11** | Live call ends, call-log start differs by 2 seconds, delayed identical-time log entries, repeated scans and restart | No duplicate live effects. | One canonical Call per actual call, monotonic watermark, one ingestion pipeline each. |
| **12** | Active call A, call waiting from Private B, OFFHOOK again, eventual all-IDLE | A's checks stop immediately. No B overlay, mixed audio, shield or alert. | A retained conservatively. B absent. No mixed recording uploaded. |
| **13** | Kill Guard during live capture before hang-up, restart while still OFFHOOK with uncertain identity, then matching log appears | No unsafe automatic recapture. No duplicate emergency action. | Original provisional row finalized once. Orphan `.part` cleaned. |
| **14** | Delete Person during Batch or digest, reuse a SQLite integer ID, complete obsolete job, replay old call-log entry | No notification or new live effects. | No resurrected Person, transcript, FTS, vector, job or file. New unrelated row unchanged. |
| **15** | Speaker off initially, speaker on, two valid windows, speaker off during inference, speaker on, three fresh human windows | N → C → N → C → G. Old inference ignored. | Correct speaker duration and contiguous evidence only. |
| **16** | Unsaved call, human evidence, socket drops, AI evidence offline, network returns, strong request confirmed | C → G → Y offline → R after fresh confirmation. No audio replay. | One Call. Socket reconnects without duplicate segments. One SMS only if R holds five seconds. |
| **17** | Outgoing screening, OFFHOOK, prolonged ringback and silence, IDLE, zero-duration log. Repeat with an answered call. | Unanswered remains C or N. Answered reaches G only after valid speech. | First Call outgoing metadata-only. Second ingested once using actual talk duration. |
| **18** | Slow inference, several replacement windows, late result after hang-up, immediately begin another call | One inference at a time. Newest eligible pending window wins. No old state on the next overlay. | Separate Call rows and timelines. Old unload timer cannot unload the new session's model. |
| **19** | Strong confirmation timeout with one hit, repeat with two distinct hits, then hang up with another confirmation and liveness pending | Single timeout → Y. Two distinct hits follow configured fallback. Pending challenge → Inconclusive. Late responses ignored. | Established final Trust only. No post-call emergency escalation. |
| **20** | Replay WAV containing confirmed scam, synthetic OTP and five seconds of R, then real incoming call interrupts replay | REPLAY on every frame. Simulated shield and SMS only. Real call takes priority. | Replay isolated and labelled. No production SMS, Person contamination or recording matcher invocation. |

Additional parameterized cases worth adding using the same scripts:

- Passed liveness clears voice-only Y.
- Failed liveness produces at most Y.
- AASIST-L AI plus plain money request cannot reach R through the voice path.
- A single weak category does not trigger Y.
- Two independent weak categories produce Y.
- Missed and rejected calls do not start audio.
- Overlay permission denied routes the brief into the Calls tab.
- Recording candidates unstable at 2 seconds and stable at 5 seconds.
- Ambiguous recording goes to `needsRecordingPick`.
- No dialer recording at 45 seconds promotes eligible capture.
- A new ring at model-unload time reuses or safely reloads the model.

For race tests, use `Completer`-controlled fakes. Release old operations after a newer session begins. Avoid real-time sleeps.

---

## 7. Specification gaps and recommended resolutions

### 7.1 Decisions that need explicit agreement

| Issue | Recommended resolution |
|---|---|
| Call written at hang-up versus crash recovery | Provisional row after Private gate, finalization at hang-up. |
| OFFHOOK described as answered | Treat it as call activity. Use call-log duration and speech evidence for actual conversation. |
| Saved contacts capped at Y versus ADR-0007 full Trust check | Default voice-only Y cap. Feature-flag explicit per-call opt-in for full streaming and fusion at the Final. Never auto-enable. |
| Offline cap versus monotonic Trust | Cap newly established offline evidence at Y. Retain previously confirmed danger. |
| Speaker off versus previously confirmed danger | Show current check availability explicitly while preserving established risk evidence and reasons. |
| All-call WAV versus speaker-off privacy | Follow the plan's local capture policy. Suspend voice and live speech analysis when the Other party cannot be heard. Require meaningful speaker-on coverage for fallback. |
| Two lexicon hits on timeout versus Other-party attribution | Follow the planned fallback for the Trust display. Strongly recommend requiring actual attribution before automatic emergency SMS. This would be an explicit policy amendment. |
| Pending tier-2 at hang-up | Freeze accepted evidence immediately. Let Batch provide later analysis. |
| Missed versus rejected direction | Both use `missed` until the DTO supports a separate disposition. |
| Call-log overlap versus deletion | Add HMAC-keyed deletion cutoffs. A timestamp watermark alone is insufficient. |
| Job queue and Guard ownership | Guard is primary. WorkManager uses the same ingestion runner with transactional claims when the Guard is unavailable. |
| Overlay at 5 Hz versus 10 Hz | State pushes ≤5 Hz, local animation up to 10 Hz. |
| SMS permission requested only during Emergency-contact setup | Separate RECEIVE_SMS consent for the shield and SEND_SMS consent for emergency alerts. Otherwise users without an Emergency contact lose shield coverage. |
| Replay and sample data | Isolate replay persistence and disable real external actions at dependency construction. |

The tier-2 timeout conflict deserves particular attention. The live stream has no speaker labels. Two strong segments spoken by the User can satisfy the timeout fallback. No deterministic brain implementation can infer speaker identity from repetition alone.

I would ship the display fallback exactly as planned and hold back the external SMS on attribution-unknown evidence until the team explicitly chooses otherwise. Keep that distinction behind one policy flag.

### 7.2 Android behaviour that changes the design

**Screening is an identity hint, not a complete call lifecycle.** Android supplies outgoing screening details, but requires the allow response for incoming calls. Restricted, unavailable and certain other number presentations are excluded from screening. Saved contacts require READ_CONTACTS. Return the incoming allow response immediately, without waiting for Dart. [Android CallScreeningService](https://developer.android.com/reference/android/telecom/CallScreeningService)

**Microphone capture is the primary hardware risk.** Android distinguishes accessibility-enabled microphone input sharing from privileged capture of telephony audio. A successful recording API call can still yield silence. Validate actual PCM and audible Other-party speech on each device. [Android audio-input sharing](https://developer.android.com/media/platform/sharing-audio-input)

Keep Guard startup tied to a visible User action. A microphone foreground service is subject to while-in-use restrictions and generally cannot be created from the background or a boot receiver. The reboot notification is the correct recovery path. [Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types)

**Speaker detection should use the current audio route.** `isSpeakerphoneOn()` was deprecated at API 34. Prefer `getCommunicationDevice()` and route-change callbacks where supported, with the older API as fallback. Treat Bluetooth, wired headset and unresolved routes as ineligible for loudspeaker inference. [Android AudioManager](https://developer.android.com/reference/android/media/AudioManager)

**Overlay permission does not guarantee overlay visibility.** Android permits applications to hide third-party overlays. Test presentation over the real dialer and lock screen. Maintain the Calls-tab fallback and an honest indication when immediate shield presentation is unavailable. [Android overlay restrictions](https://developer.android.com/security/fraud-prevention/activities)

### 7.3 Android 17 OTP protection is a material demo risk

This is the most important platform issue I found outside the existing plan.

The current [Android build configuration](/home/hashim/iqoo-hackathon/callsathi/app/android/app/build.gradle.kts:23) inherits Flutter's target SDK. The installed [Flutter SDK configuration](/home/hashim/development/flutter/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt:34) currently specifies API 36.

On Android 17:

- WebOTP-formatted SMS messages can be withheld for three hours from ordinary unrelated apps, regardless of target SDK.
- SMS Retriever-formatted messages already have similar protections.
- For most apps targeting API 37 or higher, the protection extends to ordinary OTP messages.

The delay applies to both SMS broadcasts and provider queries. A granted SMS permission alone does not establish real-time delivery. [Android 17 changes for all apps](https://developer.android.com/about/versions/17/behavior-changes-all) and [Android 17 targeting changes](https://developer.android.com/about/versions/17/behavior-changes-17).

Consequences:

- Test a teammate's ordinary synthetic OTP SMS and actual supported message formats separately.
- Reject stale deliveries.
- Make shield availability a measured device capability.
- Do not claim universal real-time OTP detection on Android 17.
- Keep the labelled replay harness capable of injecting sanitized OTP fixtures.

Do this during the first device spike, particularly on the iQOO 16. A basic SMS arriving successfully does not establish OTP coverage.

> **Checked on 2026-12-15 against developer.android.com.** Two rules apply on Android 17:
> - For all apps: messages in WebOTP and SMS Retriever format are held back for 3 hours, whatever the target SDK.
> - For apps that target API 37: plain OTP texts are held back for 3 hours as well.
>
> Action: pin `targetSdk = 36` explicitly in `app/android/app/build.gradle.kts`. Do not rely on Flutter's default, which may move to 37. Then measure on the iQOO which bank OTP formats still arrive in real time.

### 7.4 vivo/iQOO OriginOS and Samsung

For vivo/iQOO, verify auto-start, background power management, locked-screen behaviour and service survival after dismissing the app from recents. vivo documents per-app background power controls, but the precise OriginOS menus and behaviour must be checked on the loaner device. [vivo background power management guide](https://asia-exstatic-vivofs.vivo.com/PSee2l50xoirPK7y/1727431071157/fb56ca15e5ae5423a2189aeb59ec6359.pdf#page=83)

For Samsung, check Background usage limits and ensure CallSathi is not in Deep sleeping apps. Samsung explicitly documents that deep-sleeping applications cannot run in the background. [Samsung battery and background settings](https://www.samsung.com/us/support/answer/ANS10002534/)

Do not hardcode recording directories as the primary discovery mechanism. Use MediaStore and SAF, treating the planned Samsung and vivo paths as discovery hints.

On both phones, run this minimum manual matrix:

| Device condition | Verify |
|---|---|
| App visible and unlocked | Baseline identity, route, actual captured audio, inference and overlay |
| App closed, screen locked | Guard survival, brief visibility, usable PCM and SMS delivery |
| Speaker → Bluetooth → speaker | Immediate scoring suspension and fresh-window recovery |
| Outgoing ringback followed by answer | No ringback-derived assessment |
| Call waiting on same and second SIM | Capture termination and safe reconciliation |
| Wi-Fi → mobile data → offline | Local continuity, reconnect and no replayed PCM |
| Guard process killed | Recovery without duplicate Calls or alerts |
| Recording appears late | Stable-size matching and temporary WAV cleanup |
| Ten-minute active call | Inference cadence, heat, memory and overlay responsiveness |

If the microphone spike fails, preserve after-call Memory and labelled replay. Do not allow a silent capture to produce a reassuring Trust level.

---

## 8. What I would implement in one day

| Time | Deliverable |
|---|---|
| First 90 minutes | Event reducer, generation guards, Private gate, duplicate detection, provisional Call |
| Next 90 minutes | Capture ownership, ring buffer, speaker epochs, VoiceGuard scheduling and teardown |
| Next 75 minutes | Realtime lifecycle, transcript routing, TrustSession integration, overlay throttling |
| Next 60 minutes | OTP eligibility, emergency claim, liveness and hang-up deadlines |
| Next 90 minutes | Finalization transaction, call-log reconciliation, durable job handoff, orphan sweep |
| Remaining time | Deterministic replay and highest-risk scripted tests, especially 1–14 |

Keep the optional Final features behind capability flags. The brain needs the commands and lifecycle hooks now, while opt-in Saved streaming, draft summaries, pitch mode and post-call VoiceGuard can arrive later.

**The implementation invariant I would put at the top of `brain.dart` is that every live side effect requires a current, identified, non-Private session, and every persistent asynchronous result requires a surviving Call with the expected identity and revision.** Everything else in this design follows from those two checks.
