/// The after-call lane (FINAL_PLAN 2.3, 2.5): find_recording -> stt_submit ->
/// stt_poll -> digest -> embed, each a durable `job` row.
///
/// The Guard's hang-up transaction queues the first job with
/// [enqueueRecordingSearch] (callers without a live Guard use
/// [AfterCallPipeline.onCallEnded]); the Guard calls [AfterCallPipeline.drain]
/// whenever it has a moment, and workmanager calls it if the Guard was
/// killed. Every write that a late result could make goes through an
/// `ingest_rev` check, so deleting a Person mid-ingest leaves nothing behind.
library;

import 'dart:async';
import 'dart:typed_data';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/database.dart';
import '../memory/jobs.dart';
import '../memory/lifecycle.dart';
import '../memory/models.dart';
import '../memory/repositories.dart';
import '../memory/tx.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import 'call_notification.dart';
import 'call_sides.dart';
import 'chunker.dart';
import 'commit.dart';
import 'digest.dart';
import 'inquiry.dart';
import 'profile.dart';
import 'recording_match.dart';
import 'stt.dart';
import 'stt_backup.dart';

/// Calls shorter than this are not transcribed.
const int minTalkSeconds = 10;

/// Queues the first recording search for a Call that just ended. The Guard's
/// hang-up transaction and [AfterCallPipeline.onCallEnded] both use it, so the
/// job's shape lives in one place. Call it inside the caller's transaction.
int enqueueRecordingSearch(
  JobQueue jobs, {
  required int callId,
  required int rev,
  required int endedAtMs,
  String? tempWavPath,
  int speakerOnSeconds = 0,
}) => jobs.enqueue(
  JobKind.findRecording,
  callId: callId,
  runAtMs: endedAtMs + recordingPollOffsets.first.inMilliseconds,
  payload: {'rev': rev, 'poll': 0, 'sizes': <String, int>{}, 'temp_wav': tempWavPath, 'speaker_on_s': speakerOnSeconds},
);

class _ObsoleteJob implements Exception {}

/// What "No recording" ([AfterCallPipeline.skipPick]) did.
enum SkipPickResult {
  /// The Call's own live capture is turned into text.
  usingLiveCapture,

  /// No audio: the Call keeps its details only.
  detailsOnly,

  /// The Call was not waiting for a pick (already handled, or gone).
  unchanged,
}

class AfterCallPipeline {
  AfterCallPipeline({
    required this.store,
    required this.recordings,
    required this.stt,
    required this.llm,
    required this.embeddings,
    required this.vectors,
    required this.connectivity,
    required this.notifier,
    required this.widget,
    this.sttBackup,
    this.files = const IoAudioFiles(),
    this.log = const NullLog(),
    this.digestModel = FireworksModels.deepseekFlash,
    this.inquiryBriefs = false,
    this.laneRecheck = const Duration(seconds: 2),
    this.skipKindsNow,
  }) : committer = IngestCommitter(store),
       digestRunner = DigestRunner(llm, model: digestModel, log: log),
       inquiryRunner = InquiryRunner(llm, model: digestModel);

  final MemoryStore store;
  final RecordingSource recordings;
  final SttBatch stt;

  /// Takes a Call that [stt] could not. Null in builds without the key proxy.
  final SttBackup? sttBackup;
  final LlmClient llm;
  final EmbeddingApi embeddings;
  final VectorIndex vectors;
  final Connectivity connectivity;
  final Notifier notifier;
  final WidgetRefresher widget;
  final AudioFiles files;
  final Log log;
  final String digestModel;
  final IngestCommitter committer;
  final DigestRunner digestRunner;

  /// Whether an Unsaved person's first Calls get an inquiry brief after the
  /// digest (one more small model call each). Off unless the app turns it on.
  final bool inquiryBriefs;
  final InquiryRunner inquiryRunner;

  static const _tag = 'CallSathiIngest';
  static const _sttPollEvery = Duration(seconds: 5);
  static const _maxSttPolls = 720;

  MemoryDatabase get _m => store.m;
  JobQueue get _jobs => store.jobs;
  Clock get _clock => store.clock;

  /// "digest:v2@deepseek-v4p1-flash"
  String get digestVersion => 'digest:v$digestPromptVersion@${FireworksModels.short(digestModel)}';

  /// "digest:v2@deepseek-v4p1-flash|embed:qwen3-embedding-8b@768"
  String get procVersion => '$digestVersion|embed:${embeddings.modelId}';

  /// The processing policy of a stored `proc_version`: what the startup
  /// check compares with [procVersion]. The models that actually answered
  /// (a `made:` part) are kept for the record but never queue a rebuild.
  static String? policyOf(String? pv) => pv?.split('|').where((s) => !s.startsWith('made:')).join('|');

  /// The `made:` part of a stored `proc_version`, if any.
  static String? madeOf(String? pv) => pv?.split('|').where((s) => s.startsWith('made:')).firstOrNull;

  /// [version] plus the models that made the digest, when any is not the
  /// default [digestModel] ("...|made:deepseek-v4p1-flash+glm-...").
  String withMade(String version, Set<String> models) {
    if (models.isEmpty || (models.length == 1 && models.single == digestModel)) return version;
    final names = [for (final m in models) FireworksModels.short(m)]..sort();
    return '$version|made:${names.join('+')}';
  }

  // -------------------------------------------------------------------------
  // Entry points
  // -------------------------------------------------------------------------

  /// At hang-up, after the brain wrote the Call row. Private people and
  /// unknown Call ids get nothing. Short or unanswered Calls stay metadata-only.
  Future<void> onCallEnded(CallEnded e) async {
    // The Private check, the read and the write are one transaction, so a
    // Person marked Private meanwhile gets no recording job.
    final queued = store.tx(() {
      if (store.gate.isPrivate(e.e164)) return false;
      final call = store.calls.byId(e.callId);
      if (call == null) return false;
      if (!e.answered || call.durationS < minTalkSeconds) {
        store.calls.setIngestState(call.id, IngestState.metadataOnly);
        return false;
      }
      enqueueRecordingSearch(
        _jobs,
        callId: call.id,
        rev: call.ingestRev,
        endedAtMs: e.endedAtMs,
        tempWavPath: e.tempWavPath,
        speakerOnSeconds: e.speakerOnSeconds,
      );
      store.calls.setIngestState(call.id, IngestState.awaitingRecording);
      return true;
    });
    if (!queued) await _deleteQuietly(e.tempWavPath);
  }

  /// Enqueues the catch-up recording search for a Call found in the call log
  /// (one poll, no live capture).
  void enqueueCatchUp(int callId) {
    final call = store.calls.byId(callId);
    if (call == null) return;
    _jobs.enqueue(JobKind.findRecording, callId: callId, payload: {'rev': call.ingestRev, 'poll': 0, 'catch_up': true});
  }

  /// Recover Calls stranded by older versions, even outside the log overlap.
  /// A provisional live Call also starts in awaiting_recording, but has no end.
  void repairRecordingSearches() => store.tx(() {
    final rows = _m.db.select(
      "SELECT id, e164, started_at FROM call WHERE ingest_state = 'awaiting_recording' "
      "AND ended_at IS NOT NULL AND direction != 'missed' AND duration_s >= ? AND is_sample = 0 AND is_replay = 0 "
      "AND NOT EXISTS (SELECT 1 FROM job WHERE call_id = call.id AND state IN ('queued','running'))",
      [minTalkSeconds],
    );
    for (final row in rows) {
      final number = row['e164'] as String;
      final cutoff = int.tryParse(_m.getMeta(deletionCutoffKey(store.gate.hmacOf(number))) ?? '');
      if (store.gate.isPrivate(number) || (cutoff != null && (row['started_at'] as int) <= cutoff)) continue;
      enqueueCatchUp(row['id'] as int);
    }
  });

  bool _repaired = false;
  bool _versionsChecked = false;
  bool _unparked = false;
  Future<int>? _draining;

  /// Runs every due job until none is due now. Safe to call often; concurrent
  /// calls share one run (the first caller's [skipKinds] apply). Remote jobs
  /// wait while offline, and [skipKinds] are left queued. Returns jobs run.
  ///
  /// The jobs run in lanes ([JobLane]) side by side: a digest that takes
  /// minutes never holds up another Call's speech-to-text. While one lane is
  /// still busy, the others keep running their jobs as they fall due (a
  /// speech-to-text status poll every few seconds), so a caller that waits
  /// for this run never leaves a poll waiting behind a digest.
  /// A drain started without [skipKinds] (after a pick, "Try again now",
  /// back online) skips [skipKindsNow]'s kinds.
  Future<int> drain({Set<String>? skipKinds}) =>
      _draining ??= _drain(skipKinds ?? skipKindsNow?.call()).whenComplete(() => _draining = null);

  /// The kinds every drain leaves queued right now, read as it starts: the
  /// app passes [JobKind.fromCallAudio] while call audio is off, so no drain
  /// the screens start (a pick, "Try again", back online) runs a step made
  /// from call audio, the same filter WorkManager uses.
  final Set<String>? Function()? skipKindsNow;

  /// A fresh engine runs a parked job again only if it was parked this long
  /// ago, so a job that keeps failing runs at most once an hour (Jobs M3).
  static const unparkAfter = Duration(hours: 1);

  /// While another lane is busy, an idle lane looks for due jobs at least
  /// this often (sooner when one of its jobs falls due, or a job ends).
  final Duration laneRecheck;

  /// While this says true (the Guard sets it: a call is on), a running drain
  /// starts no new job; the one in hand finishes. The Guard drains again
  /// after the call.
  bool Function()? holdNewJobs;

  Future<int> _drain(Set<String>? skipKinds) async {
    // Jobs a killed engine left running come back once their lease passes.
    _jobs.recoverRunning();
    // A drain that skips kinds (no recording opt-in) queues no new searches.
    if (!_repaired && skipKinds == null) {
      repairRecordingSearches();
      _repaired = true;
    }
    // Parked jobs wait for a Connectivity change, which a fresh engine (a
    // restarted Guard, WorkManager) never sees when it starts online: run
    // them once per engine, if parked at least [unparkAfter] ago.
    if (!_unparked && connectivity.isOnline) {
      _unparked = true;
      final n = _jobs.unparkAll(parkedFor: unparkAfter);
      if (n > 0) log.log(_tag, LogLevel.info, 'unparked $n jobs');
    }
    // A Call left "Queued offline" by an engine that never saw the network
    // come back resumes now (a no-op read when there is none). Not in a drain
    // that skips kinds: it would mark Calls it cannot finish.
    if (skipKinds == null) resumeOffline();
    // A new digest or embedding version rebuilds older Calls from their
    // stored turns, once per process (FINAL_PLAN 3, "Versioning"). Only
    // online: a build without cloud keys reports offline and has no models.
    // Not in a drain that skips kinds: it would mark Calls it cannot finish.
    if (!_versionsChecked && connectivity.isOnline && skipKinds == null) {
      _versionsChecked = true;
      final queued = queueReprocessForVersionChange();
      if (queued > 0) log.log(_tag, LogLevel.info, 'reprocess queued for $queued calls');
    }
    // Lanes running a job or about to look for one. A lane with nothing due
    // stays while another lane works (that lane may queue a job here, or one
    // of its own polls falls due), and stops once no lane works.
    final working = <JobLane>{...JobLane.values};
    var wake = Completer<void>();
    void signal() {
      final woken = wake;
      wake = Completer<void>();
      woken.complete();
    }

    // A call started: this lane stops at once (the Guard drains again after
    // the call), checked before every claim, not once per batch of due jobs.
    bool held() => holdNewJobs?.call() ?? false;

    Future<int> lane(JobLane lane) async {
      var ran = 0;
      try {
        for (var round = 0; round < 1000;) {
          if (held()) break;
          working.add(lane);
          final online = connectivity.isOnline;
          if (!online) _markOffline();
          final skip = {...?skipKinds, if (!online) ...JobKind.remote};
          final due = _jobs.due(skipKinds: skip.isEmpty ? null : skip, lane: lane);
          if (due.isEmpty) {
            working.remove(lane);
            if (working.isEmpty) break;
            // Another lane is still at work: run this lane's jobs as they
            // fall due, or the moment that lane queues one here.
            final next = _jobs.nextRunAt(skipKinds: skip, lane: lane);
            final gap = next == null ? laneRecheck.inMilliseconds : (next - _clock.nowMs()).clamp(0, laneRecheck.inMilliseconds);
            await _waitFor(wake.future, Duration(milliseconds: gap));
            continue;
          }
          round++;
          for (final candidate in due) {
            if (held()) break;
            final job = _jobs.claim(candidate.id, kind: candidate.kind);
            if (job == null) continue;
            await _run(job);
            ran++;
            signal();
          }
        }
      } finally {
        working.remove(lane);
        signal();
      }
      return ran;
    }

    final ran = await Future.wait([for (final l in JobLane.values) lane(l)]);
    return ran.fold<int>(0, (a, b) => a + b);
  }

  /// Completes when [woken] does or [timeout] passes, and leaves no timer.
  Future<void> _waitFor(Future<void> woken, Duration timeout) {
    final done = Completer<void>();
    final timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete();
    });
    woken.then((_) {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  /// Retries after a Connectivity change: parked jobs run now, and so does
  /// every Call waiting offline ([resumeOffline]).
  StreamSubscription<bool> watchConnectivity() => connectivity.changes.listen((online) {
    if (!online) return;
    _jobs.unparkAll();
    if (skipKindsNow?.call() == null) resumeOffline();
    unawaited(drain());
  });

  /// Back online: a Call that reads "Queued offline" goes back to the step it
  /// waits on, and a step that failed while offline runs now instead of
  /// after its back-off (it may have been given 10 minutes). Returns how
  /// many Calls moved.
  int resumeOffline() {
    if (!connectivity.isOnline) return 0;
    const where = "ingest_state = 'queued_offline'";
    if (_m.db.select('SELECT 1 FROM call WHERE $where LIMIT 1').isEmpty) return 0;
    return store.tx(() {
      var moved = 0;
      for (final row in _m.db.select('SELECT id, ingest_rev FROM call WHERE $where')) {
        final callId = row['id'] as int;
        _jobs.runNow(callId);
        final jobs = _m.db.select(
          "SELECT kind FROM job WHERE call_id = ? AND state IN ('queued','running') AND kind IN ('stt_submit','stt_poll','digest') "
          "AND json_extract(payload_json, '\$.rev') = ? ORDER BY id DESC LIMIT 1",
          [callId, row['ingest_rev']],
        );
        if (jobs.isEmpty) continue;
        store.calls.setIngestState(
          callId,
          jobs.first['kind'] == JobKind.digest ? IngestState.digesting : IngestState.transcribing,
        );
        moved++;
      }
      if (moved > 0) log.log(_tag, LogLevel.info, 'back online: $moved calls resume');
      return moved;
    });
  }

  /// The files the User can choose from for "Pick the recording": never one
  /// already attached to another Call, nor one whose name holds a Private
  /// person's number.
  Future<List<RecordingCandidate>> candidatesForPick(int callId) async {
    final call = store.calls.byId(callId);
    if (call == null) return const [];
    final end = call.endedAt ?? call.startedAt + call.durationS * 1000;
    return _usable(
      call.id,
      await recordings.query(
        fromMs: call.startedAt - recordingWindowBefore.inMilliseconds,
        toMs: end + recordingWindowAfter.inMilliseconds,
      ),
    );
  }

  /// A keyed hash of a recording's source URI (never the URI itself: a
  /// dialer file name can hold a phone number), stored on the Call it was
  /// attached to.
  String recordingKey(String uri) => store.gate.hmacOf('recording:$uri');

  /// A keyed hash of [c]'s name and size. A file picked by hand is a fresh
  /// copy with a path of its own, but it keeps both. Picking can replace other
  /// characters in the name, so they do not count.
  String _fileKey(RecordingCandidate c) => store.gate.hmacOf(
    'recording_file:${c.displayName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}:${c.sizeBytes}',
  );

  /// [c] is already attached to a Call other than [callId], under this URI or
  /// another one.
  bool _claimedElsewhere(int callId, RecordingCandidate c) =>
      _m.db
          .select('SELECT 1 FROM call WHERE recording_uri_hmac = ? AND id != ?', [recordingKey(c.uri), callId])
          .isNotEmpty ||
      (c.sizeBytes > 0 &&
          _m.db.select("SELECT 1 FROM meta WHERE key GLOB ? AND key != ? AND value = ?", [
            recordingFileKey('*'),
            recordingFileKey(callId),
            _fileKey(c),
          ]).isNotEmpty);

  /// [candidates] that may become [callId]'s recording: not another Call's,
  /// and not named after a Private person's number.
  List<RecordingCandidate> _usable(int callId, List<RecordingCandidate> candidates) => [
    for (final c in candidates)
      if (!_claimedElsewhere(callId, c) && !filenamePhoneGuesses(c.displayName).any(store.gate.isPrivate)) c,
  ];

  /// The User picked the recording. Returns false when the Call is gone,
  /// changed meanwhile (another pick won), or the file belongs to another
  /// Call. With [waitForQueue] false it returns once the pick is saved and
  /// the queue runs on in the background (a screen should not wait for
  /// every queued job).
  Future<bool> pickRecording(int callId, RecordingCandidate candidate, {bool waitForQueue = true}) async {
    final call = store.calls.byId(callId);
    if (call == null) return false;
    final ok = await _attach(call, call.ingestRev, candidate, tempWav: null);
    await _drainAfterChoice(waitForQueue);
    return ok;
  }

  /// The User declined to pick: use the live capture if there is one, else
  /// keep the Call as metadata only. Only for a Call that is waiting for a
  /// pick, so a second tap queues nothing more. Returns what was done.
  /// [waitForQueue] as in [pickRecording].
  Future<SkipPickResult> skipPick(int callId, {bool waitForQueue = true}) async {
    final result = store.tx(() {
      final call = store.calls.byId(callId);
      if (call == null || call.ingestState != IngestState.needsRecordingPick || _jobs.hasActive(callId)) {
        return SkipPickResult.unchanged;
      }
      if (call.audioSource == AudioSource.liveCapture && call.hasAudio) {
        _jobs.enqueue(JobKind.sttSubmit, callId: callId, payload: {'rev': call.ingestRev});
        store.calls.setIngestState(callId, IngestState.transcribing);
        return SkipPickResult.usingLiveCapture;
      }
      store.calls.setIngestState(callId, IngestState.metadataOnly);
      return SkipPickResult.detailsOnly;
    });
    await _drainAfterChoice(waitForQueue);
    return result;
  }

  Future<void> _drainAfterChoice(bool wait) async {
    if (wait) {
      await drain();
    } else {
      // The choice is saved; a failing job is retried by the queue.
      unawaited(drain().then((_) {}, onError: (Object e) => log.log(_tag, LogLevel.warn, 'drain after a pick failed: ${e.runtimeType}')));
    }
  }

  /// Rebuilds a Call from its stored turns (speech-to-text never runs twice).
  /// [quiet] posts no second recap, and a scam warning only if the Call had
  /// no scam signs before.
  void reprocess(int callId, {bool quiet = false}) => store.tx(() {
    if (_m.db.select('SELECT 1 FROM turn WHERE call_id = ? LIMIT 1', [callId]).isEmpty) return;
    _jobs.cancelForCall(callId);
    _m.db.execute('UPDATE call SET ingest_rev = ? WHERE id = ?', [nextIngestRev(_m), callId]);
    final rev = store.calls.byId(callId)!.ingestRev;
    _jobs.enqueue(JobKind.digest, callId: callId, payload: {'rev': rev, if (quiet) ...{'quiet': true, 'version': digestVersion}});
    store.calls.setIngestState(callId, IngestState.digesting);
  });

  /// At startup: Calls processed under another digest version are rebuilt
  /// from stored turns; Calls with only another embedding model (or whose
  /// embedding failed for good) are re-embedded. A "Needs reprocessing" Call
  /// waits until the digest version differs from the one that failed on it.
  /// Returns how many jobs were queued.
  /// A rebuild that failed for good waits [quietRebuildGap] and is given up
  /// after [maxQuietRebuilds], so a request the model always refuses is not
  /// paid for on every start.
  int queueReprocessForVersionChange() => store.tx(() {
    var queued = 0;
    final rows = _m.db.select(
      "SELECT id, proc_version, ingest_rev, ingest_state FROM call WHERE ingest_state IN ('indexed','needs_reprocessing') "
      // Sample Calls keep the version they were seeded with: reprocessing
      // them would spend model calls and post their notifications as real.
      'AND is_sample = 0 AND EXISTS (SELECT 1 FROM turn WHERE turn.call_id = call.id)',
    );
    for (final r in rows) {
      final id = r['id'] as int;
      final pv = r['proc_version'] as String?;
      if (policyOf(pv) == procVersion || _jobs.hasActive(id)) continue;
      final digestPart = pv?.split('|').first;
      if (r['ingest_state'] == IngestState.needsReprocessing.wire) {
        if (digestPart == digestVersion) continue;
        reprocess(id);
      } else if (digestPart == digestVersion) {
        _jobs.enqueue(JobKind.embed, callId: id, payload: {'rev': r['ingest_rev']});
      } else if (_mayRebuild(id)) {
        reprocess(id, quiet: true);
      } else {
        continue;
      }
      queued++;
    }
    return queued;
  });

  static const maxQuietRebuilds = 3;
  static const quietRebuildGap = Duration(days: 1);

  bool _mayRebuild(int callId) {
    final failed = _m.db.select(
      "SELECT count(*) AS n, max(created_at) AS last FROM job WHERE call_id = ? AND kind = 'digest' AND state = 'failed' "
      "AND json_extract(payload_json, '\$.version') = ?",
      [callId, digestVersion],
    ).first;
    final last = failed['last'] as int?;
    return last == null ||
        (failed['n'] as int < maxQuietRebuilds && _clock.nowMs() - last >= quietRebuildGap.inMilliseconds);
  }

  /// "Try again" on a Call whose processing failed. With stored turns the
  /// digest runs again from them (speech-to-text never runs twice);
  /// otherwise, with the audio still kept, a fresh speech-to-text job starts.
  /// Returns false when there is nothing to try again from.
  bool retryFailed(int callId) => store.tx(() {
    final call = store.calls.byId(callId);
    if (call == null || call.ingestState != IngestState.failed) return false;
    if (_m.db.select('SELECT 1 FROM turn WHERE call_id = ? LIMIT 1', [callId]).isNotEmpty) {
      reprocess(callId);
      return true;
    }
    if (!call.hasAudio) return false;
    retryTranscription(callId);
    return true;
  });

  /// After Sarvam reported the job Failed, the User may ask for a fresh job.
  void retryTranscription(int callId) => store.tx(() {
    final call = store.calls.byId(callId);
    if (call == null || !call.hasAudio) return;
    _jobs.cancelForCall(callId);
    _m.db.execute('UPDATE call SET stt_job_id = NULL WHERE id = ?', [callId]);
    _jobs.enqueue(JobKind.sttSubmit, callId: callId, payload: {'rev': call.ingestRev});
    store.calls.setIngestState(callId, IngestState.transcribing);
  });

  /// Stores [turns] for a Call and runs the digest and embedding through the
  /// same jobs as a real Call (Sample Memory and the Debug "Replay call").
  Future<bool> processTranscript(int callId, List<SttTurn> turns) async {
    final call = store.calls.byId(callId);
    if (call == null) return false;
    final ok = store.tx(() {
      if (!committer.storeTurns(callId, call.ingestRev, turns)) return false;
      _jobs.enqueue(JobKind.digest, callId: callId, payload: {'rev': call.ingestRev});
      store.calls.setIngestState(callId, IngestState.digesting);
      return true;
    });
    if (ok) await drain();
    return ok;
  }

  // -------------------------------------------------------------------------
  // Job runner
  // -------------------------------------------------------------------------

  Future<void> _run(JobClaim job) async {
    // Polls normally release their lease between status requests. Keep a
    // slow upload, download or model request leased while this isolate runs.
    final heartbeat = Timer.periodic(JobQueue.lease ~/ 3, (timer) {
      try {
        if (!_jobs.renew(job)) timer.cancel();
      } catch (e) {
        log.log(_tag, LogLevel.warn, 'lease renewal failed: ${e.runtimeType}');
      }
    });
    try {
      switch (job.kind) {
        case JobKind.findRecording:
          await _findRecording(job);
        case JobKind.sttSubmit:
          await _orBackup(job, _sttSubmit);
        case JobKind.sttPoll:
          await _orBackup(job, _sttPoll);
        case JobKind.digest:
          await _digest(job);
        case JobKind.embed:
          await _embed(job);
        case JobKind.embedPerson:
          await _embedPerson(job);
        case JobKind.embedNote:
          await _embedNote(job);
        case JobKind.inquiry:
          await _inquiry(job);
        case JobKind.cleanup:
          await runCleanupJob(_jobs, job, files, log);
        default:
          _jobs.failPermanently(job, 'unknown job kind');
          return;
      }
      // Empty or obsolete jobs have no result transaction of their own.
      if (_jobs.owns(job)) _jobs.complete(job);
    } on _ObsoleteJob {
      _jobs.complete(job);
    } on ApiError catch (e) {
      if (!e.retryable && e.status >= 400 && e.status != 408) {
        _permanentFailure(job, 'ApiError ${e.status}');
        log.log(_tag, LogLevel.warn, '${job.kind} failed: ${e.status}');
      } else {
        _retry(job, e);
      }
    } catch (e) {
      _retry(job, e);
    } finally {
      heartbeat.cancel();
    }
  }

  /// Steps whose failure leaves the Call readable: never marked failed.
  static const _optional = {JobKind.embed, JobKind.inquiry};

  /// A quiet background re-summary (version change) that fails for good goes
  /// back to indexed with its old proc_version and posts no failure notice: a
  /// later start tries again ([queueReprocessForVersionChange]).
  bool _restoreQuietDigest(JobClaim job) {
    if (job.kind != JobKind.digest || job.payload['quiet'] != true) return false;
    _setJobState(job, IngestState.indexed);
    return true;
  }

  void _permanentFailure(JobClaim job, String error) {
    final failed = store.tx(() {
      if (!_jobs.failPermanently(job, error) || _optional.contains(job.kind)) return false;
      if (_restoreQuietDigest(job)) return false;
      _setJobState(job, IngestState.failed);
      return true;
    });
    final callId = job.callId;
    if (failed && callId != null) unawaited(_bestEffort('failure notice', () => _notifyFailed(callId)));
  }

  void _retry(JobClaim job, Object e) {
    final online = connectivity.isOnline;
    final last = JobQueue.isLastAttempt(job);
    final gaveUp = store.tx(() {
      // Only the type and status: a message can echo a file name with a
      // number, or text the model was sent.
      final error = e is ApiError ? 'ApiError ${e.status}' : '${e.runtimeType}';
      // A digest that timed out tries smaller parts next time
      // ([DigestRunner.planFor]).
      final payload = job.kind == JobKind.digest && e is ApiTimeout
          ? {...job.payload, 'timeouts': ((job.payload['timeouts'] as int?) ?? 0) + 1}
          : null;
      // Online, a failure is the server's: no Connectivity change will come
      // to wake a parked job, so it keeps trying on its own.
      if (!_jobs.fail(job, error, payload: payload, keepTrying: online)) return false;
      if (last) {
        // The queue gave up (Jobs M3): the Call shows "Try again" instead of
        // a step that never ends. An embed failure leaves the Call readable.
        log.log(_tag, LogLevel.warn, '${job.kind} failed after ${JobQueue.maxAttempts} tries: ${e.runtimeType}');
        if (_optional.contains(job.kind)) return false;
        if (_restoreQuietDigest(job)) return false;
        _setJobState(job, IngestState.failed);
        return true;
      }
      final wait = _jobs.byId(job.id)?.nextRunAt;
      log.log(
        _tag,
        LogLevel.info,
        '${job.kind} try ${job.attempts + 1} failed (${e is ApiError ? e.status : e.runtimeType}); '
        '${wait == null || wait >= JobQueue.parkedAt ? 'waits for the network' : 'next try in ${((wait - _clock.nowMs()) / 1000).round()} s'}',
      );
      // "Queued offline" only when the phone is offline. Online, the Call
      // keeps its step and shows that it is trying again ([JobQueue.retrying]).
      if (!online && const {JobKind.sttSubmit, JobKind.sttPoll, JobKind.digest}.contains(job.kind)) {
        _setJobState(job, IngestState.queuedOffline);
      }
      return false;
    });
    final callId = job.callId;
    if (gaveUp && callId != null) {
      unawaited(_bestEffort('failure notice', () => _notifyFailed(callId)));
    }
  }

  /// Tells the User a Call's processing stopped for good, so it is never
  /// stuck in silence. The text names no one: it may show on a lock screen.
  Future<void> _notifyFailed(int callId) async {
    final call = store.calls.byId(callId);
    if (call == null || call.isSample || call.ingestState != IngestState.failed) return;
    final hasWords = _m.db.select('SELECT 1 FROM turn WHERE call_id = ? LIMIT 1', [callId]).isNotEmpty;
    await notifier.show(CallNotificationSpec.failed(
      callId: callId,
      replay: call.isReplay,
      canTryAgain: call.hasAudio || hasWords,
    ));
  }

  /// "Try again now" on a Call that is waiting to try a step again: the
  /// waiting job runs now, also one that is already due. Returns false when the
  /// Call has nothing waiting (use [retryFailed] for a Call that failed).
  Future<bool> retryNow(int callId, {bool waitForQueue = false}) async {
    final n = store.tx(() {
      final call = store.calls.byId(callId);
      if (call == null) return 0;
      final moved = _jobs.runNow(callId);
      if (moved > 0 && call.ingestState == IngestState.queuedOffline && connectivity.isOnline) {
        // Back to the step it waits on; the job sets it again as it runs.
        final kind = _jobs.retrying(callId)?.kind;
        store.calls.setIngestState(callId, kind == JobKind.digest ? IngestState.digesting : IngestState.transcribing);
      }
      return moved;
    });
    if (n == 0) return false;
    log.log(_tag, LogLevel.info, 'try again now: $n jobs');
    await _drainAfterChoice(waitForQueue);
    return true;
  }

  void _setJobState(JobClaim job, IngestState state) {
    final callId = job.callId, rev = job.payload['rev'] as int?;
    if (callId != null && rev != null && committer.isCurrent(callId, rev)) store.calls.setIngestState(callId, state);
  }

  static const _waitingOffline = "ingest_state IN ('transcribing','digesting') AND EXISTS "
      "(SELECT 1 FROM job WHERE state = 'queued' AND kind IN ('stt_submit','stt_poll','digest') "
      "AND call_id = call.id AND json_extract(payload_json, '\$.rev') = call.ingest_rev)";

  void _markOffline() {
    // Read first: an UPDATE that matches nothing still commits, and each
    // commit wakes the Guard's queue check and re-reads every list in the
    // open app (Jobs M4). This runs on every drain while offline.
    if (_m.db.select('SELECT 1 FROM call WHERE $_waitingOffline LIMIT 1').isEmpty) return;
    _m.db.execute("UPDATE call SET ingest_state = 'queued_offline' WHERE $_waitingOffline");
  }

  /// Re-check after every await before starting a subsequent remote step.
  CallRow? _current(JobClaim job) {
    final id = job.callId;
    if (id == null || !_jobs.owns(job)) return null;
    final call = store.calls.byId(id);
    return call != null && job.payload['rev'] == call.ingestRev ? call : null;
  }

  /// Called first inside the result transaction. If any write throws, the
  /// completion rolls back with it. Manual picks and sample imports have no job.
  bool _finish(JobClaim? job, int callId, int rev) =>
      (job == null || _jobs.complete(job)) && committer.isCurrent(callId, rev);

  int _endedAt(CallRow c) => c.endedAt ?? c.startedAt + c.durationS * 1000;

  // -------------------------------------------------------------------------
  // find_recording
  // -------------------------------------------------------------------------

  Future<void> _findRecording(JobClaim job) async {
    final call = _current(job);
    if (call == null) return;
    final rev = call.ingestRev;
    final poll = (job.payload['poll'] as int?) ?? 0;
    final catchUp = job.payload['catch_up'] == true;
    final tempWav = job.payload['temp_wav'] as String?;
    final speakerOnS = (job.payload['speaker_on_s'] as int?) ?? 0;
    final isLast = catchUp || poll >= recordingPollOffsets.length - 1;
    final ended = _endedAt(call);

    var candidates = _usable(
      call.id,
      await recordings.query(
        fromMs: call.startedAt - recordingWindowBefore.inMilliseconds,
        toMs: ended + recordingWindowAfter.inMilliseconds,
      ),
    );
    var previous = {
      for (final e in ((job.payload['sizes'] as Map?) ?? const {}).entries) e.key as String: e.value as int,
    };
    if (catchUp) {
      // Old files: the second size read is a refresh now.
      previous = {for (final c in candidates) c.uri: c.sizeBytes};
      candidates = [for (final c in candidates) ?await recordings.refresh(c.uri)];
    }
    final decision = decideRecording(
      callStartMs: call.startedAt,
      callEndMs: ended,
      callDurationS: call.durationS,
      e164: call.e164,
      candidates: candidates,
      previousSizes: previous,
      isLastPoll: isLast,
      personName: store.people.byId(call.personId)?.displayName,
    );
    switch (decision) {
      case AcceptRecording(:final candidate):
        await _attach(call, rev, candidate, tempWav: tempWav, job: job);
      case WaitForRecording(:final sizes):
        // A late poll (Doze, a busy engine) still waits before the next one,
        // so the size check compares two reads some time apart.
        final planned = ended + recordingPollOffsets[poll + 1].inMilliseconds;
        final soonest = _clock.nowMs() + minRecordingPollGap.inMilliseconds;
        _jobs.reschedule(
          job,
          planned > soonest ? planned : soonest,
          payload: {...job.payload, 'poll': poll + 1, 'sizes': sizes},
        );
      case PickRecording() || NoRecording():
        store.tx(() {
          if (!_finish(job, call.id, rev)) return;
          final useLive = tempWav != null && speakerOnS > 0;
          if (useLive) {
            _setAudio(call, tempWav, AudioSource.liveCapture);
          } else if (tempWav != null) {
            _jobs.enqueue(
              JobKind.cleanup,
              payload: {
                'paths': [tempWav],
              },
            );
          }
          if (decision is PickRecording) {
            store.calls.setIngestState(call.id, IngestState.needsRecordingPick);
          } else if (useLive) {
            _jobs.enqueue(JobKind.sttSubmit, callId: call.id, payload: {'rev': rev});
            store.calls.setIngestState(call.id, IngestState.transcribing);
          } else {
            store.calls.setIngestState(call.id, IngestState.metadataOnly);
          }
        });
    }
  }

  void _setAudio(CallRow call, String path, AudioSource source, {RecordingCandidate? recording}) {
    _m.db.execute(
      'UPDATE call SET audio_path = ?, audio_source = ?, audio_expires_at = ?, recording_uri_hmac = ? WHERE id = ?',
      [path, source.wire, _endedAt(call) + audioRetention.inMilliseconds, recording == null ? null : recordingKey(recording.uri), call.id],
    );
    _m.setMeta(recordingFileKey(call.id), recording == null ? null : _fileKey(recording));
  }

  /// Copies [c] into the vault and makes it the Call's audio. A recording
  /// is attached to one Call only (`call.recording_uri_hmac`). A manual pick
  /// ([job] null) replaces whatever the Call had: its jobs are cancelled,
  /// its speech-to-text job id is cleared and its rev moves on, so an
  /// earlier pick or search can no longer write. Returns whether it was
  /// attached.
  Future<bool> _attach(CallRow call, int rev, RecordingCandidate c, {required String? tempWav, JobClaim? job}) async {
    if (job != null && _current(job) == null) return false;
    if (_claimedElsewhere(call.id, c)) {
      if (job != null) store.tx(() => _toPick(job, call, rev, tempWav));
      return false;
    }
    final dot = c.displayName.lastIndexOf('.');
    final ext = dot > 0 ? c.displayName.substring(dot) : '.m4a';
    // Concurrent copies and deferred cleanup must not share a destination
    // when a claim expires or SQLite reuses the deleted Call's row id:
    // every copy has a name of its own.
    final copyId = job?.token ?? _m.db.select('SELECT hex(randomblob(16)) AS token').first['token'];
    final path = await recordings.copyToPrivate(c.uri, fileName: 'call_${call.id}_$copyId$ext');
    final ok = store.tx(() {
      // Another engine attached the same file during the copy: the search
      // ends in "Pick the recording", never in a completed job that left
      // the Call waiting.
      if (job != null && _claimedElsewhere(call.id, c)) {
        _toPick(job, call, rev, tempWav);
        return false;
      }
      if (!_finish(job, call.id, rev)) return false;
      // Read again: another pick or engine may have changed it meanwhile.
      final now = store.calls.byId(call.id);
      if (now == null || _claimedElsewhere(call.id, c)) return false;
      var current = rev;
      if (job == null) {
        _jobs.cancelForCall(call.id);
        current = nextIngestRev(_m);
        _m.db.execute('UPDATE call SET ingest_rev = ?, stt_job_id = NULL WHERE id = ?', [current, call.id]);
      }
      _setAudio(now, path, AudioSource.dialer, recording: c);
      _jobs.enqueue(JobKind.sttSubmit, callId: call.id, payload: {'rev': current});
      store.calls.setIngestState(call.id, IngestState.transcribing);
      final discard = <String>{?now.audioPath, ?tempWav}..remove(path);
      if (discard.isNotEmpty) _jobs.enqueue(JobKind.cleanup, payload: {'paths': discard.toList()});
      return true;
    });
    if (!ok) await _deleteQuietly(path);
    return ok;
  }

  /// The search found a file another Call already has: the User picks.
  /// As in the search's own "Pick the recording" result, a live capture of
  /// a speaker call is kept as the Call's audio, so "No recording" can
  /// still turn it into text. Runs inside a transaction.
  void _toPick(JobClaim job, CallRow call, int rev, String? tempWav) {
    if (!_finish(job, call.id, rev)) return;
    final speakerOnS = (job.payload['speaker_on_s'] as int?) ?? 0;
    if (tempWav != null && speakerOnS > 0) {
      _setAudio(call, tempWav, AudioSource.liveCapture);
    } else if (tempWav != null) {
      _jobs.enqueue(JobKind.cleanup, payload: {'paths': [tempWav]});
    }
    store.calls.setIngestState(call.id, IngestState.needsRecordingPick);
  }

  // -------------------------------------------------------------------------
  // Speech-to-text
  // -------------------------------------------------------------------------

  Future<void> _sttSubmit(JobClaim job) async {
    final call = store.tx(() {
      final call = _current(job);
      if (call == null) return null;
      if (!call.hasAudio || call.durationS < minTalkSeconds) {
        if (_jobs.complete(job)) _setJobState(job, IngestState.metadataOnly);
        return null;
      }
      _setJobState(job, IngestState.transcribing);
      return call;
    });
    if (call == null) return;
    final rev = call.ingestRev;
    var phase = job.payload['phase'] as String?;
    var jobId = call.sttJobId;
    if (jobId == null) {
      final profile = UserProfile.load(_m);
      final keyterms = buildKeyterms(_m, profile);
      if (_current(job) == null) return;
      final created = await stt.createJob(languageCode: profile.languageCode, keyterms: keyterms);
      final stored = store.tx(() {
        if (!committer.isCurrent(call.id, rev) || !_jobs.owns(job)) return false;
        // Another engine's submit for this Call stored its job first: that
        // one is transcribing, this one stops (never two Sarvam jobs).
        _m.db.execute('UPDATE call SET stt_job_id = ? WHERE id = ? AND stt_job_id IS NULL', [created, call.id]);
        if (_m.db.updatedRows != 1) return false;
        return _jobs.updatePayload(job, {...job.payload, 'phase': 'created'});
      });
      if (!stored) return;
      jobId = created;
      phase = 'created';
    }
    if (phase == 'created') {
      if (_current(job) == null) return;
      final upload = Stopwatch()..start();
      await stt.upload(jobId, call.audioPath!);
      log.log(_tag, LogLevel.info, 'speech-to-text upload: ${_secs(upload)} s');
      if (!_jobs.updatePayload(job, {...job.payload, 'phase': 'uploaded'})) return;
      phase = 'uploaded';
    }
    if (phase == 'uploaded') {
      if (_current(job) == null) return;
      // A retry may follow a start that reached Sarvam but whose reply was
      // lost: a job already running or done is polled, not started again.
      var started = false;
      if (job.attempts > 0) {
        final s = await stt.status(jobId);
        started = s.state == SttJobState.running || s.state == SttJobState.completed;
      }
      if (!started) {
        try {
          await stt.start(jobId);
        } on ApiError catch (e) {
          if (e.status != 400 && e.status != 409) rethrow;
          final s = await stt.status(jobId);
          if (s.state != SttJobState.running && s.state != SttJobState.completed) rethrow;
        }
      }
    }
    // A stored id without a pending upload/start is polled, never resubmitted.
    final queued = store.tx(() {
      if (!_finish(job, call.id, rev)) return false;
      _jobs.enqueue(
        JobKind.sttPoll,
        callId: call.id,
        runAtMs: _clock.nowMs() + _sttPollEvery.inMilliseconds,
        payload: {'rev': rev, 'polls': 0, 'submitted_at': _clock.nowMs()},
      );
      return true;
    });
    if (queued) log.log(_tag, LogLevel.info, 'speech-to-text started, ${_secsSince(job.createdAt)} s after it was queued');
  }

  String _secs(Stopwatch watch) => (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);

  /// Seconds since [ms] on the store's clock.
  String _secsSince(int ms) => ((_clock.nowMs() - ms) / 1000).toStringAsFixed(1);

  /// Who spoke when in the Call's audio. Only its own capture has that: a
  /// dialer recording starts at another moment.
  CallSides? _takeSides(CallRow call) {
    final json = _m.getMeta(callSidesKey(call.id));
    if (json == null) return null;
    _m.db.execute('DELETE FROM meta WHERE key = ?', [callSidesKey(call.id)]);
    return call.audioSource == AudioSource.liveCapture ? CallSides.decode(json) : null;
  }

  Future<void> _sttPoll(JobClaim job) async {
    final call = store.tx(() {
      final call = _current(job);
      if (call == null) return null;
      if (call.sttJobId == null) {
        if (_jobs.complete(job)) _jobs.enqueue(JobKind.sttSubmit, callId: call.id, payload: {'rev': call.ingestRev});
        return null;
      }
      _setJobState(job, IngestState.transcribing);
      return call;
    });
    if (call == null) return;
    final jobId = call.sttJobId!;
    final status = await stt.status(jobId);
    if (_current(job) == null) return;
    switch (status.state) {
      case SttJobState.completed:
        final turns = await stt.download(jobId);
        final since = job.payload['submitted_at'] as int?;
        log.log(_tag, LogLevel.info, 'speech-to-text done: ${turns.length} turns, '
            '${since == null ? '?' : _secsSince(since)} s after start, ${job.payload['polls'] ?? 0} polls');
        _storeTranscript(job, call, turns);
      case SttJobState.failed:
        if (await _useBackup(job)) return;
        _permanentFailure(job, 'speech-to-text job failed');
      case SttJobState.pending || SttJobState.running:
        final polls = ((job.payload['polls'] as int?) ?? 0) + 1;
        if (polls >= _maxSttPolls) {
          if (await _useBackup(job)) return;
          _permanentFailure(job, 'speech-to-text job did not finish');
          return;
        }
        _jobs.reschedule(job, _clock.nowMs() + _sttPollEvery.inMilliseconds, payload: {...job.payload, 'polls': polls});
    }
  }

  void _storeTranscript(JobClaim job, CallRow call, List<SttTurn> turns) => store.tx(() {
    final rev = call.ingestRev;
    if (!_finish(job, call.id, rev)) return;
    if (turns.isEmpty) {
      // Nothing usable was heard: the Call keeps only its details (and
      // setIngestState clears its live text too).
      store.calls.setIngestState(call.id, IngestState.metadataOnly);
      return;
    }
    if (!committer.storeTurns(call.id, rev, turns, sides: _takeSides(call))) return;
    _jobs.enqueue(JobKind.digest, callId: call.id, payload: {'rev': rev});
    store.calls.setIngestState(call.id, IngestState.digesting);
  });

  /// Runs a Sarvam [step], and gives the Call to [sttBackup] when Sarvam
  /// refuses it for good, or failed on the step's last try too. The proxy
  /// answers 429 both when Sarvam is busy and when its credit is used up, so
  /// the first failure waits for the usual retry.
  Future<void> _orBackup(JobClaim job, Future<void> Function(JobClaim) step) async {
    try {
      await step(job);
    } on Object catch (e) {
      final refused = e is ApiError && !e.retryable && e.status >= 400 && e.status != 408;
      final failedBefore = (e is ApiError || e is ApiTimeout) && job.attempts > 0;
      if (!(refused || failedBefore) || !await _useBackup(job)) rethrow;
    }
  }

  /// False when there is no backup, or it could not do it either.
  Future<bool> _useBackup(JobClaim job) async {
    final backup = sttBackup;
    final call = _current(job);
    if (backup == null || call == null || !call.hasAudio) return false;
    final List<SttTurn> turns;
    try {
      turns = await backup.transcribe(call.audioPath!, keyterms: buildKeyterms(_m, UserProfile.load(_m)));
    } catch (e) {
      log.log(_tag, LogLevel.warn, 'backup speech-to-text failed: ${e is ApiError ? e.status : e.runtimeType}');
      return false;
    }
    if (_current(job) == null) return true;
    log.log(_tag, LogLevel.info, 'backup speech-to-text used');
    _storeTranscript(job, call, turns);
    return true;
  }

  // -------------------------------------------------------------------------
  // Digest and embeddings
  // -------------------------------------------------------------------------

  Future<void> _digest(JobClaim job) async {
    final call = _current(job);
    if (call == null) return;
    await _digestCall(call.id, rev: call.ingestRev, job: job);
  }

  /// Runs the digest for a Call from its stored turns and commits it (one
  /// transaction with the rev check). Returns false when nothing was committed
  /// (Call gone, rev changed, no turns) or the digest was rejected twice.
  /// [ApiError] and [ApiTimeout] propagate.
  Future<bool> digestCall(int callId, {int? rev, bool queueEmbed = true, bool notify = true}) =>
      _digestCall(callId, rev: rev, queueEmbed: queueEmbed, notify: notify);

  Future<bool> _digestCall(int callId, {int? rev, bool queueEmbed = true, bool notify = true, JobClaim? job}) async {
    final call = store.calls.byId(callId);
    if (call == null || (rev != null && rev != call.ingestRev)) return false;
    final r = call.ingestRev;
    final turns = store.calls.turns(call.id);
    final ready = store.tx(() {
      if ((job != null && !_jobs.owns(job)) || !committer.isCurrent(call.id, r)) return false;
      store.calls.setIngestState(call.id, turns.isEmpty ? IngestState.metadataOnly : IngestState.digesting);
      return turns.isNotEmpty;
    });
    if (!ready) return false;
    final chunks = chunkTurns([
      for (final t in turns)
        ChunkTurn(idx: t.idx, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal, speakerId: t.speakerId),
    ]);
    // The Person may be erased between the reads above and this one.
    final person = store.people.byId(call.personId);
    if (person == null) return false;
    final profile = UserProfile.load(_m);
    final input = DigestInput(
      callStartMs: call.startedAt,
      direction: call.direction,
      turns: [
        for (final t in turns)
          DigestTurn(idx: t.idx, speakerId: t.speakerId, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal),
      ],
      chunks: chunks,
      userName: profile.name,
      userBusiness: profile.business,
      personName: person.hasShowableName ? person.displayName : null,
      personRole: person.role,
      isSavedContact: person.isSavedContact,
      userSpeakerId: _m.getMeta(userSpeakersKey(call.id)),
    );
    final result = await digestRunner.run(
      input,
      beforeRequest: () {
        if (job != null && _current(job) == null) throw _ObsoleteJob();
      },
      // A digest that timed out before starts with smaller parts.
      timeouts: (job?.payload['timeouts'] as int?) ?? 0,
    );
    switch (result) {
      case DigestOk(:final output, :final models):
        final ok = store.tx(() {
          if (!_finish(job, call.id, r)) return false;
          if (!committer.commitDigest(
            callId: call.id,
            rev: r,
            chunks: chunks,
            out: output,
            procVersion: withMade(digestVersion, models),
          )) {
            return false;
          }
          if (queueEmbed) _jobs.enqueue(JobKind.embed, callId: call.id, payload: {'rev': r});
          if (inquiryBriefs && _inquiryEligible(store.calls.byId(call.id))) {
            _jobs.enqueue(JobKind.inquiry, callId: call.id, payload: {'rev': r});
          }
          return true;
        });
        if (ok && notify) {
          final before = job?.payload['quiet'] == true ? call : null;
          await _bestEffort('notifications', () => _afterIngest(call.id, r, before: before));
          await _bestEffort('widget', () => store.promises.refreshWidget(widget));
        }
        return ok;
      case DigestRejected(:final errors):
        log.log(_tag, LogLevel.warn, 'digest rejected twice (${errors.length} problems); stored transcript only');
        final ok = store.tx(
          () =>
              _finish(job, call.id, r) &&
              committer.commitTranscriptOnly(
                callId: call.id,
                rev: r,
                chunks: chunks,
                failedDigestVersion: digestVersion,
              ),
        );
        if (ok && notify) await _bestEffort('widget', () => store.promises.refreshWidget(widget));
        return false;
    }
  }

  // -------------------------------------------------------------------------
  // Inquiry brief
  // -------------------------------------------------------------------------

  /// An Unsaved person's (never a Saved contact's, never a Private person's)
  /// first [inquiryFirstCalls] answered Calls, not the Sample, and never a
  /// likely scam or a Call with scam signs (unless the User said the check
  /// was a mistake).
  bool _inquiryEligible(CallRow? call) {
    if (call == null || call.isSample || call.direction == CallDirection.missed) return false;
    if (!call.trustMistake && (call.trustLevel == TrustLevel.likelyScam || call.scamSignals.isNotEmpty)) return false;
    if (store.gate.isPrivate(call.e164)) return false;
    final person = store.people.byId(call.personId);
    if (person == null || person.isSavedContact || person.nameSource == 'saved') return false;
    final earlier = _m.db.select(
      "SELECT count(*) AS n FROM call WHERE person_id = ? AND direction <> 'missed' AND duration_s > 0 AND id <> ? "
      'AND (started_at < ? OR (started_at = ? AND id < ?))',
      [call.personId, call.id, call.startedAt, call.startedAt, call.id],
    ).first['n'] as int;
    return earlier < inquiryFirstCalls;
  }

  Future<void> _inquiry(JobClaim job) async {
    final call = _current(job);
    if (call == null) return;
    await inquiryCall(call.id, rev: call.ingestRev, job: job);
  }

  /// Reads the inquiry brief for a digested Call and stores it, or clears a
  /// card the User has not acted on when the Call is not an inquiry. Returns
  /// true when a card was stored. [ApiError] and [ApiTimeout] propagate.
  Future<bool> inquiryCall(int callId, {int? rev, JobClaim? job}) async {
    final call = store.calls.byId(callId);
    if (call == null || (rev != null && rev != call.ingestRev)) return false;
    final r = call.ingestRev;
    if (!_inquiryEligible(call)) return false;
    final turns = store.calls.turns(call.id);
    if (turns.isEmpty) return false;
    final profile = UserProfile.load(_m);
    final confident = (call.speakerConfidence ?? 0) >= speakerConfidenceThreshold;
    final input = InquiryInput(
      callStartMs: call.startedAt,
      turns: [
        for (final t in turns)
          DigestTurn(idx: t.idx, speakerId: t.speakerId, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal),
      ],
      userName: profile.name,
      userBusiness: profile.business,
      userSpeakerId: _m.getMeta(userSpeakersKey(call.id)) ??
          (confident && call.userSpeakerId != 'unknown' ? call.userSpeakerId : null),
    );
    final brief = await inquiryRunner.run(
      input,
      beforeRequest: () {
        if (job != null && _current(job) == null) throw _ObsoleteJob();
      },
    );
    return store.tx(() {
      // Marked Private, saved or erased while the model answered: nothing.
      if (!_finish(job, call.id, r) || !_inquiryEligible(store.calls.byId(call.id))) return false;
      if (brief == null) {
        store.inquiries.clear(call.id);
        return false;
      }
      store.inquiries.save(call.id, brief, procVersion: inquiryRunner.version);
      return true;
    });
  }

  Future<void> _bestEffort(String effect, Future<void> Function() run) async {
    try {
      await run();
    } catch (e) {
      log.log(_tag, LogLevel.warn, '$effect failed: ${e.runtimeType}');
    }
  }

  /// [before] is the Call as it was, when a quiet reprocess rebuilt it.
  Future<void> _afterIngest(int callId, int rev, {CallRow? before}) async {
    final detail = store.calls.detail(callId);
    if (detail == null || detail.call.ingestRev != rev) return;
    final call = detail.call;
    // The Sample is never presented as a real call: no notification, and
    // above all no scam warning (SPEC story 98).
    if (call.isSample) return;
    final n = detail.firmPromises.length;
    // Call detail hides the recap on a likely scam and on scam signs found
    // after an unchecked call, so the notification does not offer one.
    final scam = !call.trustMistake && call.trustLevel == TrustLevel.likelyScam;
    final hideRecap = !call.trustMistake && (scam || (call.scamSignals.isNotEmpty && call.trustLevel.rank == 0));
    final parts = [
      if (scam) 'Likely scam',
      if (n > 0) '$n ${n == 1 ? 'Promise' : 'Promises'}',
      call.recapDraft != null && !hideRecap ? 'recap ready' : 'summary ready',
    ];
    // A replayed call is never presented as live (SPEC story 98).
    final tag = call.isReplay ? 'REPLAY · ' : '';
    // A backlog processed long after the calls (offline all day, then home
    // Wi-Fi at night) posts without a sound per call.
    final late = _clock.nowMs() - _endedAt(call) > lateRecapAfter.inMilliseconds;
    if (before == null) {
      await _bestEffort(
        'recap',
        () => notifier.show(
          CallNotificationSpec.recap(
            callId: callId,
            title: '$tag${detail.person.label}: ${parts.join(', ')}',
            body: call.summary.length > 1 ? call.summary[1] : (call.summary.firstOrNull ?? ''),
            late: late,
          ),
        ),
      );
    }
    final warned = before != null && before.scamSignals.isNotEmpty;
    // "This was a mistake" stands: a call the User cleared gets no warning.
    final signs = call.scamSignals.isNotEmpty && !call.trustMistake;
    if (!warned && call.speakerOnS == 0 && signs && committer.isCurrent(callId, rev)) {
      // Shown on the lock screen: fixed text only, never the Person or the call.
      await notifier.show(CallNotificationSpec.scamWarning(callId: callId, replay: call.isReplay));
    }
  }

  Future<void> _embed(JobClaim job) async {
    final call = _current(job);
    if (call == null) return;
    await _embedCall(call.id, rev: call.ingestRev, job: job);
  }

  /// One embeddings request per Call: its Passages and the Person's profile.
  /// Writes each BLOB and the VectorIndex in one transaction with the rev
  /// check. Returns false when nothing was written.
  Future<bool> embedCall(int callId, {int? rev}) => _embedCall(callId, rev: rev);

  Future<bool> _embedCall(int callId, {int? rev, JobClaim? job}) async {
    final call = store.calls.byId(callId);
    if (call == null || (rev != null && rev != call.ingestRev)) return false;
    final r = call.ingestRev;
    final passages = [
      for (final p in store.calls.passages(call.id))
        if (p.embedText != null) p,
    ];
    final person = store.people.byId(call.personId);
    if (person == null) return false;
    final profileText = person.profileText;
    final texts = [for (final p in passages) p.embedText!, ?profileText];
    if (texts.isEmpty) return false;
    if (job != null && _current(job) == null) return false;
    final vecs = await embeddings.embed(texts);
    if (vecs.length != texts.length) {
      throw ApiError(200, 'embedding count ${vecs.length} != ${texts.length}', retryable: true);
    }
    return store.tx(() {
      if (!_finish(job, call.id, r)) return false;
      for (final (i, p) in passages.indexed) {
        _writeVector(VectorKind.passage, p.id, vecs[i], extraSql: ', embed_ver = ?', extra: [embeddings.modelId]);
      }
      // Not when the profile changed while the embedding ran: a newer job
      // embeds the new text.
      if (profileText != null && store.people.byId(person.id)?.profileText == profileText) {
        _writeVector(VectorKind.person, person.id, vecs.last);
      }
      // Keep the stored digest version and which models made it: embedding
      // never stamps a newer digest version onto an older digest.
      final stored = store.calls.byId(call.id)?.procVersion;
      final digestPart = stored?.split('|').first ?? digestVersion;
      final version = [digestPart, 'embed:${embeddings.modelId}', ?madeOf(stored)].join('|');
      _m.db.execute('UPDATE call SET proc_version = ? WHERE id = ?', [version, call.id]);
      return true;
    });
  }

  Future<void> _embedPerson(JobClaim job) async {
    final id = job.payload['person_id'] as int?;
    final person = id == null ? null : store.people.byId(id);
    final text = person?.profileText;
    if (person == null || text == null || !_jobs.owns(job)) return;
    final vecs = await embeddings.embed([text]);
    if (vecs.length != 1) throw ApiError(200, 'embedding count ${vecs.length} != 1', retryable: true);
    store.tx(() {
      if (!_jobs.complete(job)) return;
      final now = store.people.byId(person.id);
      if (now == null || now.profileText != text) return; // deleted or changed again: a newer job follows
      _writeVector(VectorKind.person, person.id, vecs.single);
    });
  }

  Future<void> _embedNote(JobClaim job) async {
    final noteId = job.payload['note_id'] as int?;
    final note = noteId == null ? null : store.notes.byId(noteId);
    if (note == null || note.sections.isEmpty || !_jobs.owns(job)) return;
    // The Note's title goes with each section, so "tile rates" finds a
    // Note titled that way.
    final title = note.title?.trim();
    final texts = [
      for (final s in note.sections)
        [if (title != null && title.isNotEmpty) title, ?s.heading, s.body].join('. '),
    ];
    final vecs = await embeddings.embed(texts);
    if (vecs.length != texts.length) {
      throw ApiError(200, 'embedding count ${vecs.length} != ${texts.length}', retryable: true);
    }
    store.tx(() {
      if (!_jobs.complete(job)) return;
      for (final (i, s) in note.sections.indexed) {
        // Only while the section still says what was embedded.
        final exists = _m.db.select(
          'SELECT 1 FROM note_section ns JOIN note n ON n.id = ns.note_id WHERE ns.id = ? AND ns.body = ? AND ns.heading IS ? AND n.title IS ?',
          [s.id, s.body, s.heading, note.title],
        ).isNotEmpty;
        if (exists) _writeVector(VectorKind.noteSection, s.id, vecs[i]);
      }
    });
  }

  /// Writes the BLOB on the owner row (the source of truth), then the index.
  void _writeVector(VectorKind kind, int id, Float32List vec, {String extraSql = '', List<Object?> extra = const []}) {
    _m.db.execute('UPDATE ${kind.ownerTable} SET ${kind.blobColumn} = ?$extraSql WHERE id = ?', [
      vectorToBlob(vec),
      ...extra,
      id,
    ]);
    vectors.upsert(kind, id, vec);
  }

  Future<void> _deleteQuietly(String? path) async {
    if (path == null) return;
    try {
      await files.delete(path);
    } catch (e) {
      _jobs.enqueue(
        JobKind.cleanup,
        payload: {
          'paths': [path],
        },
      );
    }
  }
}
