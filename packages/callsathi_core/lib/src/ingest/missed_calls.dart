/// Missed events (FINAL_PLAN 2.3, BRAIN_DESIGN 3.3 and 3.4): on every app
/// open and Guard start, call-log entries newer than `meta.call_log_watermark`
/// (minus a small overlap) are ingested, after the Private gate.
///
/// - The watermark never moves backward.
/// - A provisional live Call (`source_key = live:<token>`) for the same number,
///   a compatible direction and an overlapping interval is canonicalised to
///   the log's key instead of inserting a duplicate. Ambiguous matches are
///   deferred, never duplicated.
/// - Deleting a Person stores a deletion cutoff per number (see
///   [deletionCutoffKey]); entries at or before it are skipped, so an overlap
///   re-scan cannot re-import erased Calls.
library;

import '../dto/enums.dart';
import '../memory/lifecycle.dart';
import '../memory/repositories.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'pipeline.dart';

const String callLogWatermarkKey = 'call_log_watermark';

/// Clock skew allowed between a live Call's timestamps and the call log's.
const Duration sameCallTolerance = Duration(seconds: 20);

/// What happened to one call-log entry.
enum CallLogOutcome {
  /// A new Call row was inserted.
  inserted,

  /// A provisional live Call was given the log's key and authoritative timing.
  reconciled,

  /// Already in Memory under the log's key.
  duplicate,

  /// Private person, or at or before a deletion cutoff.
  excluded,

  /// More than one live Call could be this entry; left for a later run.
  ambiguous,
}

class MissedCallIngestor {
  MissedCallIngestor({
    required this.store,
    required this.callLog,
    required this.contacts,
    this.pipeline,
    this.overlap = const Duration(minutes: 5),
  });

  final MemoryStore store;
  final CallLogSource callLog;
  final ContactsSource contacts;

  /// When set, answered Calls get one catch-up recording search.
  final AfterCallPipeline? pipeline;

  /// Re-reads this far behind the watermark, for entries Android writes late.
  /// Source keys and deletion cutoffs keep the re-read idempotent.
  final Duration overlap;

  /// Outcome counts of the last [run] (for the Debug screen and tests).
  final Map<CallLogOutcome, int> lastRun = {};

  int get watermark => int.tryParse(store.m.getMeta(callLogWatermarkKey) ?? '') ?? 0;

  /// Moves the watermark forward only.
  void advanceWatermark(int ms) {
    store.tx(() {
      if (ms > watermark) store.m.setMeta(callLogWatermarkKey, '$ms');
    });
  }

  /// The deletion cutoff for [e164], or null.
  int? deletionCutoff(String e164) => int.tryParse(store.m.getMeta(deletionCutoffKey(store.gate.hmacOf(e164))) ?? '');

  /// Returns the ids of the Calls it inserted (reconciled live Calls are not
  /// included; see [lastRun]). A failing [CallLogSource] leaves the watermark
  /// where it was.
  Future<List<int>> run() async {
    lastRun.clear();
    pipeline?.repairRecordingSearches();
    final since = watermark == 0 ? 0 : watermark - overlap.inMilliseconds;
    final entries = await callLog.entriesSince(since < 0 ? 0 : since);
    final inserted = <int>[];
    // After an entry left for a later run, the watermark stays before it.
    var hold = false;
    for (final raw in entries) {
      final e164 = normaliseOrRaw(raw.e164);
      // The key is built from the normalised number, as the Guard builds it.
      final e = CallLogEntry(
        e164: e164,
        direction: raw.direction,
        startedAtMs: raw.startedAtMs,
        durationS: raw.durationS,
        cachedName: raw.cachedName,
      );
      final contact = await contacts.lookupByNumber(e164);
      final (outcome, id) = store.tx(() {
        // Every Private check runs inside the transaction, so a Person marked
        // Private meanwhile gets no row. A number of a Private Saved contact
        // that was not hashed yet (added to the contact later) is gated now.
        final deletedBefore = deletionCutoff(e164);
        final privateContact = contact != null &&
            (store.gate.isPrivateContact(contact.lookupKey) || contact.numbersE164.any(store.gate.isPrivate));
        if (privateContact) store.gate.addNumbers([e164]);
        if (privateContact || store.gate.isPrivate(e164) || (deletedBefore != null && e.startedAtMs <= deletedBefore)) {
          if (!hold) advanceWatermark(e.startedAtMs);
          return (CallLogOutcome.excluded, null);
        }
        if (store.calls.bySourceKey(e.sourceKey) != null) {
          if (!hold) advanceWatermark(e.startedAtMs);
          return (CallLogOutcome.duplicate, null);
        }
        final live = _liveCandidates(e, e164);
        if (live.length > 1) {
          hold = true;
          return (CallLogOutcome.ambiguous, null);
        }
        if (!hold) advanceWatermark(e.startedAtMs);
        if (live.length == 1) {
          _canonicalise(live.single, e);
          return (CallLogOutcome.reconciled, live.single.id);
        }
        final personId = store.people.ensureForNumber(e164, contact: contact);
        final answered = e.direction != CallDirection.missed && e.durationS > 0;
        final discover = answered && e.durationS >= minTalkSeconds && pipeline != null;
        final callId = store.calls.insertCall(
          personId: personId,
          sourceKey: e.sourceKey,
          e164: e164,
          direction: answered ? e.direction : (e.direction == CallDirection.outgoing ? e.direction : CallDirection.missed),
          startedAtMs: e.startedAtMs,
          endedAtMs: e.startedAtMs + e.durationS * 1000,
          durationS: answered ? e.durationS : 0,
          ingestState: discover ? IngestState.awaitingRecording : IngestState.metadataOnly,
        );
        if (discover) pipeline!.enqueueCatchUp(callId);
        store.refresher.refresh(personId);
        return (CallLogOutcome.inserted, callId);
      });
      _count(outcome);
      if (outcome != CallLogOutcome.inserted || id == null) continue;
      inserted.add(id);
    }
    return inserted;
  }

  void _count(CallLogOutcome o) => lastRun[o] = (lastRun[o] ?? 0) + 1;

  /// Unreconciled live rows (`live:` keys only; replays and samples never
  /// match) for the same number, a compatible direction and an overlapping
  /// interval. Back-to-back Calls are told apart by the interval, not by a
  /// broad time range.
  List<({int id, int personId, int? endedAt})> _liveCandidates(CallLogEntry e, String e164) {
    final tol = sameCallTolerance.inMilliseconds;
    final logStart = e.startedAtMs;
    final logEnd = e.startedAtMs + e.durationS * 1000;
    final dirs = switch (e.direction) {
      CallDirection.outgoing => const ['out'],
      CallDirection.incoming || CallDirection.missed => const ['in', 'missed'],
    };
    final rows = store.m.db.select(
      "SELECT id, person_id, started_at, ended_at, duration_s FROM call WHERE e164 = ? AND source_key LIKE 'live:%' "
      'AND direction IN (${List.filled(dirs.length, '?').join(', ')})',
      [e164, ...dirs],
    );
    return [
      for (final r in rows)
        if (() {
          final start = r['started_at'] as int;
          final end = (r['ended_at'] as int?) ?? start + (r['duration_s'] as int) * 1000;
          // Intervals overlap within the tolerance.
          return start - tol <= logEnd && logStart - tol <= end;
        }())
          (id: r['id'] as int, personId: r['person_id'] as int, endedAt: r['ended_at'] as int?)
    ];
  }

  /// Gives a live Call the log's key; the log's duration and direction are
  /// authoritative. A provisional Call without an end gets the log's.
  void _canonicalise(({int id, int personId, int? endedAt}) live, CallLogEntry e) {
    final answered = e.direction != CallDirection.missed && e.durationS > 0;
    final direction = answered ? e.direction : (e.direction == CallDirection.outgoing ? e.direction : CallDirection.missed);
    store.m.db.execute(
      'UPDATE call SET source_key = ?, direction = ?, duration_s = ?, ended_at = COALESCE(ended_at, ?) WHERE id = ?',
      [e.sourceKey, direction.wire, answered ? e.durationS : 0, e.startedAtMs + e.durationS * 1000, live.id],
    );
    store.refresher.refresh(live.personId);
  }
}
