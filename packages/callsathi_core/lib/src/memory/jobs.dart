/// The durable job queue (FINAL_PLAN 2.5): every after-call step is a `job`
/// row, so a killed Guard or a dead network never loses a Call.
library;

import 'dart:convert';

import '../ports/ports.dart';
import 'database.dart';
import 'models.dart';
import 'tx.dart';

abstract final class JobKind {
  static const findRecording = 'find_recording';
  static const sttSubmit = 'stt_submit';
  static const sttPoll = 'stt_poll';
  static const digest = 'digest';
  static const embed = 'embed';
  static const embedPerson = 'embed_person';
  static const embedNote = 'embed_note';
  static const cleanup = 'cleanup';

  /// The inquiry brief for an Unsaved person's early Call, after its digest.
  static const inquiry = 'inquiry';

  /// Jobs that need the network. They are not attempted while offline.
  static const remote = {sttSubmit, sttPoll, digest, embed, embedPerson, embedNote, inquiry};

  /// Jobs that work on a Call's audio or on what was made from it. Without
  /// the recording opt-in only Notes and Person edits are embedded (Jobs L5).
  static const fromCallAudio = {findRecording, sttSubmit, sttPoll, digest, embed, inquiry};

  /// Jobs that ask a language model. They run in a lane of their own
  /// ([JobLane.model]), so a slow digest never holds up a recording search,
  /// a speech-to-text upload or a status poll.
  static const modelLane = {digest, embed, embedPerson, embedNote, inquiry};
}

/// The after-call queue runs in lanes, side by side. Each lane runs its own
/// jobs one at a time; the lanes never wait for each other.
enum JobLane {
  /// The recording search, speech-to-text and file cleanup.
  audio,

  /// The digest, the inquiry brief and embeddings ([JobKind.modelLane]).
  model;

  static JobLane of(String kind) => JobKind.modelLane.contains(kind) ? model : audio;

  /// The kinds a drain of this lane leaves to the other lanes.
  Set<String> get otherKinds => this == model ? const {} : JobKind.modelLane;

  /// True when [kind] runs in this lane.
  bool runs(String kind) => of(kind) == this;
}

/// The payload and token returned by the same atomic claim. A previous
/// due() snapshot may already be stale when another engine reschedules.
final class JobClaim extends JobRow {
  JobClaim._(super.row) : token = row['claim_token'] as String, super.fromRow();
  final String token;
}

class JobQueue {
  JobQueue(this._m, this._clock);

  final MemoryDatabase _m;
  final Clock _clock;

  /// Retries after the 1st to 4th failure; later failures wait the last
  /// delay. The first tries come fast: most failures are a slow or busy
  /// server, not a dead network. A remote job that keeps failing while
  /// offline waits for a Connectivity change instead ([unparkAll]).
  static const retryDelays = [
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 10),
  ];

  /// `next_run_at` of a job waiting for a Connectivity change. The time it
  /// was parked goes in its payload as `parked_at`.
  static const parkedAt = 8640000000000000;

  /// A job that failed this many times fails for good (Jobs M3). A lease left
  /// behind by a killed engine counts as a failure.
  static const maxAttempts = 8;

  /// True when the next failure of [job] is its last. Erasure cleanup never
  /// gives up: it is local, and the files of an erased Person must go.
  static bool isLastAttempt(JobRow job) => job.kind != JobKind.cleanup && job.attempts + 1 >= maxAttempts;

  int enqueue(String kind, {int? callId, Map<String, Object?>? payload, int? runAtMs}) {
    final now = _clock.nowMs();
    _m.db.execute(
      'INSERT INTO job(kind, call_id, state, attempts, next_run_at, payload_json, created_at) VALUES (?, ?, ?, 0, ?, ?, ?)',
      [kind, callId, 'queued', runAtMs ?? now, payload == null ? null : jsonEncode(payload), now],
    );
    return _m.db.lastInsertRowId;
  }

  JobRow? byId(int id) {
    final rows = _m.db.select('SELECT * FROM job WHERE id = ?', [id]);
    return rows.isEmpty ? null : JobRow.fromRow(rows.first);
  }

  /// Queued jobs due now, oldest first. With [lane], only that lane's jobs.
  List<JobRow> due({Set<String>? skipKinds, JobLane? lane}) {
    final rows = _m.db.select(
        "SELECT * FROM job WHERE state = 'queued' AND next_run_at <= ? ORDER BY next_run_at, id", [_clock.nowMs()]);
    return [
      for (final r in rows)
        if ((skipKinds == null || !skipKinds.contains(r['kind'])) && (lane == null || lane.runs(r['kind'] as String)))
          JobRow.fromRow(r)
    ];
  }

  /// The earliest `next_run_at` of a queued, unparked job (for scheduling a
  /// wake-up). Pass the kinds the drain skips (remote ones while offline):
  /// a job it never claims stays due and would wake it on every tick (Jobs M4).
  int? nextRunAt({Set<String>? skipKinds, JobLane? lane}) {
    final skip = {...?skipKinds, ...?lane?.otherKinds}.toList();
    final only = lane == JobLane.model ? JobKind.modelLane.toList() : const <String>[];
    final inLane = only.isEmpty ? '' : ' AND kind IN (${List.filled(only.length, '?').join(', ')})';
    final notIn = skip.isEmpty ? '' : ' AND kind NOT IN (${List.filled(skip.length, '?').join(', ')})';
    final v = _m.db.select("SELECT min(next_run_at) AS t FROM job WHERE state = 'queued' AND next_run_at < ?$notIn$inLane",
        [parkedAt, ...skip, ...only]).first['t'];
    return v as int?;
  }

  static const lease = Duration(minutes: 15);

  /// Only claim a still-due job. Return its current payload, never an
  /// earlier snapshot from the drain's list of candidates.
  JobClaim? claim(int id, {String? kind}) {
    final now = _clock.nowMs();
    final rows = _m.db.select(
      "UPDATE job SET state = 'running', lease_until = ?, claim_token = hex(randomblob(16)) "
      "WHERE id = ? AND state = 'queued' AND next_run_at <= ? ${kind == null ? '' : 'AND kind = ?'} RETURNING *",
      [now + lease.inMilliseconds, id, now, ?kind],
    );
    return rows.isEmpty ? null : JobClaim._(rows.single);
  }

  static const _owned = "id = ? AND state = 'running' AND claim_token = ? AND lease_until > ?";

  bool owns(JobClaim job) => _m.db.select(
        'SELECT 1 FROM job WHERE $_owned', [job.id, job.token, _clock.nowMs()],
      ).isNotEmpty;

  bool _update(JobClaim job, String assignments, List<Object?> args) {
    _m.db.execute('UPDATE job SET $assignments WHERE $_owned', [...args, job.id, job.token, _clock.nowMs()]);
    return _m.db.updatedRows == 1;
  }

  bool renew(JobClaim job) => _update(job, 'lease_until = ?', [_clock.nowMs() + lease.inMilliseconds]);

  static const _release = 'lease_until = NULL, claim_token = NULL';

  bool complete(JobClaim job) => _update(job,
      "state = 'done', last_error = NULL, $_release, payload_json = CASE WHEN kind = 'cleanup' THEN NULL ELSE payload_json END", []);

  /// Runs the job again at [runAtMs] without counting a failure (e.g.
  /// polling). The step worked this time, so it no longer waits after a
  /// failure: no "Trying again", and "Try again now" leaves its poll time
  /// alone ([retrying], [runNow]).
  bool reschedule(JobClaim job, int runAtMs, {Map<String, Object?>? payload}) => _update(job,
      "state = 'queued', $_release, attempts = 0, next_run_at = ?, last_error = NULL, payload_json = COALESCE(?, payload_json)",
      [runAtMs, payload == null ? null : jsonEncode(payload)]);

  bool updatePayload(JobClaim job, Map<String, Object?> payload) =>
      _update(job, 'payload_json = ?', [jsonEncode(payload)]);

  /// Local jobs (file cleanup, the recording search) keep retrying at the
  /// longest delay, even offline: no Connectivity change would wake them.
  /// A remote job does too with [keepTrying] (the phone is online, so the
  /// failure was the server's and no Connectivity change will come); without
  /// it, it waits for one. After [maxAttempts] failures the job fails for good
  /// ([isLastAttempt]); the caller marks its Call.
  bool fail(JobClaim job, String error, {Map<String, Object?>? payload, bool keepTrying = false}) {
    final p = payload == null ? null : jsonEncode(payload);
    if (isLastAttempt(job)) {
      return _update(job,
          "state = 'failed', $_release, attempts = attempts + 1, last_error = ?, payload_json = COALESCE(?, payload_json)",
          [_short(error), p]);
    }
    final delay = job.attempts < retryDelays.length
        ? retryDelays[job.attempts]
        : keepTrying || !JobKind.remote.contains(job.kind) ? retryDelays.last : null;
    if (delay == null) {
      return _update(job,
          "state = 'queued', $_release, attempts = attempts + 1, next_run_at = ?, last_error = ?, "
          "payload_json = json_set(COALESCE(?, payload_json, '{}'), '\$.parked_at', ?)",
          [parkedAt, _short(error), p, _clock.nowMs()]);
    }
    return _update(job,
        "state = 'queued', $_release, attempts = attempts + 1, next_run_at = ?, last_error = ?, "
        "payload_json = COALESCE(?, payload_json)",
        [_clock.nowMs() + delay.inMilliseconds, _short(error), p]);
  }

  bool failPermanently(JobClaim job, String error) =>
      _update(job, "state = 'failed', $_release, last_error = ?", [_short(error)]);

  /// After a Connectivity change: every parked job runs now. With
  /// [parkedFor], only jobs parked at least that long ago: WorkManager starts
  /// a fresh engine every 15 minutes, and a failing job must not rerun on
  /// each one (Jobs M3).
  int unparkAll({Duration? parkedFor}) {
    final now = _clock.nowMs();
    final older = parkedFor == null ? '' : " AND COALESCE(json_extract(payload_json, '\$.parked_at'), 0) <= ?";
    final where = "state = 'queued' AND next_run_at >= ?$older";
    final args = [parkedAt, if (parkedFor != null) now - parkedFor.inMilliseconds];
    // Read first: an UPDATE that matches nothing still commits, and each
    // commit wakes the Guard's queue check and the open app (Jobs M4).
    if (_m.db.select('SELECT 1 FROM job WHERE $where LIMIT 1', args).isEmpty) return 0;
    _m.db.execute('UPDATE job SET next_run_at = ? WHERE $where', [now, ...args]);
    return _m.db.updatedRows;
  }

  /// Jobs left `running` by a killed engine run again. A job whose lease has
  /// not passed belongs to a live engine (the Guard and WorkManager share the
  /// queue) and is left alone, so no step runs twice at once.
  ///
  /// A lost lease counts as an attempt (Jobs M3): a job that kills its engine
  /// every time, such as an upload stopped at WorkManager's 10-minute limit,
  /// fails for good after [maxAttempts], and so does its Call ("Try again").
  int recoverRunning({String? kind}) {
    final now = _clock.nowMs();
    final expired = "job.state = 'running' AND (job.lease_until IS NULL OR job.lease_until <= ?)"
        "${kind == null ? '' : ' AND job.kind = ?'}";
    // Read first, as in [unparkAll]: this runs on every drain.
    if (_m.db.select('SELECT 1 FROM job WHERE $expired LIMIT 1', [now, ?kind]).isEmpty) return 0;
    const last = "job.kind != 'cleanup' AND job.attempts + 1 >= ?";
    return inTx(_m, () {
      // An embed or inquiry failure leaves the Call readable, as in the pipeline.
      // A quiet background re-summary goes back to indexed instead of failed.
      _m.db.execute(
        "UPDATE call SET ingest_state = CASE WHEN EXISTS (SELECT 1 FROM job WHERE job.call_id = call.id AND "
        "$expired AND $last AND job.kind = 'digest' AND json_extract(job.payload_json, '\$.quiet') = 1 "
        "AND json_extract(job.payload_json, '\$.rev') = call.ingest_rev) THEN 'indexed' ELSE 'failed' END "
        "WHERE EXISTS (SELECT 1 FROM job WHERE job.call_id = call.id AND "
        "$expired AND $last AND job.kind NOT IN ('embed', 'inquiry') "
        "AND json_extract(job.payload_json, '\$.rev') = call.ingest_rev)",
        [now, ?kind, maxAttempts, now, ?kind, maxAttempts],
      );
      _m.db.execute(
        "UPDATE job SET state = CASE WHEN $last THEN 'failed' ELSE 'queued' END, attempts = attempts + 1, "
        "last_error = 'lease expired', $_release WHERE $expired",
        [maxAttempts, now, ?kind],
      );
      return _m.db.updatedRows;
    });
  }

  /// "Try again now": every queued job of a Call that waits or is parked
  /// after a failure is due now, if it was not already. A job that is only
  /// polling (a recording still growing, speech-to-text still working) keeps
  /// its time, so the size check still compares two reads some time apart.
  /// Returns how many.
  int runNow(int callId) {
    const where = "call_id = ? AND state = 'queued' AND last_error IS NOT NULL";
    if (_m.db.select('SELECT 1 FROM job WHERE $where LIMIT 1', [callId]).isEmpty) return 0;
    _m.db.execute('UPDATE job SET next_run_at = min(next_run_at, ?) WHERE $where', [_clock.nowMs(), callId]);
    return _m.db.updatedRows;
  }

  /// The queued job of [callId] that failed on its last run and waits to run
  /// again, if any: the Call shows "Trying again" with when. A job that
  /// failed once and then polled fine is not retrying.
  JobRow? retrying(int callId) {
    final rows = _m.db.select(
      "SELECT * FROM job WHERE call_id = ? AND state = 'queued' AND last_error IS NOT NULL ORDER BY id DESC LIMIT 1",
      [callId],
    );
    return rows.isEmpty ? null : JobRow.fromRow(rows.first);
  }

  int cancelForCall(int callId) {
    _m.db.execute("UPDATE job SET state = 'cancelled', $_release WHERE call_id = ? AND state IN ('queued','running')", [callId]);
    return _m.db.updatedRows;
  }

  /// Cancels every job of a Person's Calls, plus their person-level jobs and
  /// the embedding of their Notes (their own, and those of their Calls).
  int cancelForPerson(int personId) => inTx(_m, () {
        _m.db.execute(
          "UPDATE job SET state = 'cancelled', $_release WHERE state IN ('queued','running') AND "
          '(call_id IN (SELECT id FROM call WHERE person_id = ?1) OR '
          "(kind = 'embed_person' AND json_extract(payload_json, '\$.person_id') = ?1) OR "
          "(kind = 'embed_note' AND json_extract(payload_json, '\$.note_id') IN "
          '(SELECT n.id FROM note n LEFT JOIN call c ON c.id = n.call_id WHERE n.person_id = ?1 OR c.person_id = ?1)))',
          [personId],
        );
        return _m.db.updatedRows;
      });

  bool hasActive(int callId, {String? kind}) => _m.db.select(
        "SELECT 1 FROM job WHERE call_id = ? AND state IN ('queued','running') ${kind == null ? '' : 'AND kind = ?'}",
        [callId, ?kind],
      ).isNotEmpty;

  /// Deletes finished jobs so the queue table stays small: done and
  /// cancelled ones after [finishedAfter], failed ones (kept longer for the
  /// Debug screen) after [failedAfter]. Queued and running jobs are never
  /// touched. Returns how many rows went.
  int pruneFinished({Duration finishedAfter = const Duration(days: 14), Duration failedAfter = const Duration(days: 30)}) {
    final now = _clock.nowMs();
    _m.db.execute(
      "DELETE FROM job WHERE (state IN ('done','cancelled') AND created_at < ?) OR (state = 'failed' AND created_at < ?)",
      [now - finishedAfter.inMilliseconds, now - failedAfter.inMilliseconds],
    );
    return _m.db.updatedRows;
  }

  /// For the Debug screen: the newest [limit] jobs.
  List<JobRow> recent({int limit = 100}) =>
      [for (final r in _m.db.select('SELECT * FROM job ORDER BY id DESC LIMIT ?', [limit])) JobRow.fromRow(r)];

  // Never store transcript text in an error: keep the type and a short message.
  static String _short(String e) => e.length > 300 ? e.substring(0, 300) : e;
}
