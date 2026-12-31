// Round 3 job-queue fixes: Jobs M3 (poison jobs), M4 (offline drain writes)
// and L5 (a drain that skips call-audio kinds).
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// A recording search that throws every time, like photo_manager after
/// READ_MEDIA_AUDIO was revoked.
class _BrokenRecordings implements RecordingSource {
  @override
  Future<List<RecordingCandidate>> query({required int fromMs, required int toMs}) async =>
      throw StateError('no media permission');
  @override
  Future<RecordingCandidate?> refresh(String uri) async => null;
  @override
  Future<String> copyToPrivate(String uri, {required String fileName}) async => throw StateError('unused');
}

/// A new engine (WorkManager starts one per task) on the same database.
AfterCallPipeline _engine(Harness h, {RecordingSource? recordings}) => AfterCallPipeline(
      store: h.store,
      recordings: recordings ?? h.recordings,
      stt: h.stt,
      llm: h.llm,
      embeddings: h.embeddings,
      vectors: h.vectors,
      connectivity: h.connectivity,
      notifier: h.notifier,
      widget: h.widget,
      files: h.files,
      log: h.log,
    );

JobRow _only(Harness h, String kind) => h.store.jobs.recent().singleWhere((j) => j.kind == kind);

/// Fails a claimed job [n] times, unparking it whenever it parks.
void _failTimes(Harness h, int id, int n) {
  final jobs = h.store.jobs;
  for (var i = 0; i < n; i++) {
    h.clock.now = jobs.byId(id)!.nextRunAt == JobQueue.parkedAt ? h.now : jobs.byId(id)!.nextRunAt;
    jobs.unparkAll();
    expect(jobs.fail(jobs.claim(id)!, 'ApiError 503'), isTrue);
  }
}

void main() {
  group('Jobs M3 poison jobs', () {
    test('a remote job fails for good on its 8th failure', () {
      final h = Harness();
      final id = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 1});
      _failTimes(h, id, JobQueue.maxAttempts - 1);
      expect(h.store.jobs.byId(id)!.state, 'queued');
      _failTimes(h, id, 1);
      final job = h.store.jobs.byId(id)!;
      expect(job.state, 'failed');
      expect(job.attempts, JobQueue.maxAttempts);
    });

    test('erasure cleanup never gives up', () {
      final h = Harness();
      final id = h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': ['a.m4a']});
      _failTimes(h, id, JobQueue.maxAttempts + 2);
      expect(h.store.jobs.byId(id)!.state, 'queued');
    });

    test('a recording search that throws every run ends with the Call failed, not "finding recording" for ever',
        () async {
      final h = Harness();
      final callId = (await h.hangUp())!;
      final p = _engine(h, recordings: _BrokenRecordings());
      for (var i = 0; i < 20 && _only(h, JobKind.findRecording).state == 'queued'; i++) {
        h.clock.now = _only(h, JobKind.findRecording).nextRunAt;
        await p.drain();
      }
      final job = _only(h, JobKind.findRecording);
      expect(job.state, 'failed');
      expect(job.attempts, JobQueue.maxAttempts);
      expect(h.call(callId).ingestState, IngestState.failed);
    });

    test('a lost lease counts as an attempt, and the 8th fails the job and its Call', () async {
      final h = Harness();
      final callId = (await h.hangUp())!;
      final jobs = h.store.jobs;
      final id = _only(h, JobKind.findRecording).id;
      for (var i = 1; i <= JobQueue.maxAttempts; i++) {
        h.clock.now = jobs.byId(id)!.nextRunAt;
        expect(jobs.claim(id), isNotNull, reason: 'attempt $i');
        // The engine dies with the job running; its lease passes.
        h.clock.advance(JobQueue.lease + const Duration(seconds: 1));
        expect(jobs.recoverRunning(), 1);
        final job = jobs.byId(id)!;
        expect(job.attempts, i);
        expect(job.lastError, 'lease expired');
        expect(job.state, i < JobQueue.maxAttempts ? 'queued' : 'failed');
      }
      expect(h.call(callId).ingestState, IngestState.failed);
      expect(jobs.recoverRunning(), 0);
    });

    test('an optional step that loses its last lease fails alone: the Call keeps its summary', () async {
      for (final kind in [JobKind.inquiry, JobKind.embed]) {
        final h = Harness();
        final callId = await h.ingest(contact: rameshContact);
        final jobs = h.store.jobs;
        final id = jobs.enqueue(kind, callId: callId, payload: {'rev': h.call(callId).ingestRev});
        for (var i = 0; i < JobQueue.maxAttempts; i++) {
          h.clock.now = jobs.byId(id)!.nextRunAt;
          expect(jobs.claim(id), isNotNull);
          h.clock.advance(JobQueue.lease + const Duration(seconds: 1));
          expect(jobs.recoverRunning(), 1);
        }
        expect(jobs.byId(id)!.state, 'failed');
        expect(h.call(callId).ingestState, IngestState.indexed, reason: kind);
      }
    });

    test('a live lease is left alone and recovery with nothing to do writes nothing', () {
      final h = Harness();
      final id = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 1});
      h.store.jobs.claim(id);
      var commits = 0;
      final sub = h.m.db.commits.listen((_) => commits++);
      addTearDown(sub.cancel);
      expect(h.store.jobs.recoverRunning(), 0);
      expect(h.store.jobs.byId(id)!.attempts, 0);
      expect(commits, 0);
    });

    test('a fresh engine runs a parked job again only an hour after it parked', () async {
      final h = Harness();
      final id = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 999});
      _failTimes(h, id, JobQueue.retryDelays.length + 1);
      expect(h.store.jobs.byId(id)!.nextRunAt, JobQueue.parkedAt);
      final parked = h.now;

      // WorkManager's 15-minute engines before the hour: still parked.
      for (final m in [15, 30, 45, 59]) {
        h.clock.now = parked + Duration(minutes: m).inMilliseconds;
        await _engine(h).drain();
        expect(h.store.jobs.byId(id)!.nextRunAt, JobQueue.parkedAt, reason: 'engine at $m min');
      }
      h.clock.now = parked + const Duration(minutes: 61).inMilliseconds;
      await _engine(h).drain();
      expect(h.store.jobs.byId(id)!.state, 'done', reason: 'the Person is gone, so the job finishes');
    });

    test('a Connectivity change still runs a parked job at once', () {
      final h = Harness();
      final id = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 1});
      _failTimes(h, id, JobQueue.retryDelays.length + 1);
      expect(h.store.jobs.unparkAll(), 1);
      expect(h.store.jobs.byId(id)!.nextRunAt, h.now);
    });
  });

  group('Jobs M4 offline drain', () {
    test('nextRunAt skips the kinds the drain would skip', () {
      final h = Harness();
      h.store.jobs.enqueue(JobKind.sttSubmit, payload: {'rev': 0}, runAtMs: h.now - 1000);
      h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]}, runAtMs: h.now + 60000);
      expect(h.store.jobs.nextRunAt(), h.now - 1000);
      expect(h.store.jobs.nextRunAt(skipKinds: JobKind.remote), h.now + 60000);
    });

    test('an offline drain with a due remote job commits nothing', () async {
      final h = Harness(online: false);
      h.store.jobs.enqueue(JobKind.sttSubmit, payload: {'rev': 0});
      // The first drain of an engine repairs old recording searches once.
      await h.pipeline.drain();
      var commits = 0;
      final sub = h.m.db.commits.listen((_) => commits++);
      addTearDown(sub.cancel);
      for (var i = 0; i < 5; i++) {
        expect(await h.pipeline.drain(), 0);
      }
      expect(commits, 0, reason: 'each commit re-reads every list in the open app');
    });

    test('a Call waiting on a remote step is still marked queued offline', () async {
      final h = Harness(online: false);
      final callId = (await h.hangUp())!;
      final rev = h.call(callId).ingestRev;
      h.m.db.execute("UPDATE call SET ingest_state = 'transcribing' WHERE id = ?", [callId]);
      h.store.jobs.enqueue(JobKind.sttSubmit, callId: callId, payload: {'rev': rev});
      await h.pipeline.drain();
      expect(h.call(callId).ingestState, IngestState.queuedOffline);
    });
  });

  group('Jobs L5 drain without the recording opt-in', () {
    test('Notes and Person edits are embedded, call-audio jobs stay queued', () async {
      final h = Harness();
      final search = h.store.jobs.enqueue(JobKind.findRecording, callId: null, payload: {'rev': 0});
      final person = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 999});
      final note = h.store.jobs.enqueue(JobKind.embedNote, payload: {'note_id': 999});
      await _engine(h).drain(skipKinds: JobKind.fromCallAudio);
      expect(h.store.jobs.byId(person)!.state, 'done');
      expect(h.store.jobs.byId(note)!.state, 'done');
      expect(h.store.jobs.byId(search)!.state, 'queued');
      expect(h.store.jobs.byId(search)!.attempts, 0);
    });
  });
}
