import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'harness.dart';

class _FailingEffects implements Notifier, WidgetRefresher {
  _FailingEffects(this.h);
  final Harness h;
  String? digestState;
  int refreshes = 0;

  @override
  Future<void> show(NotificationSpec spec) async {
    digestState = h.store.jobs.recent().singleWhere((j) => j.kind == JobKind.digest).state;
    throw StateError('notifications disabled');
  }

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async {
    refreshes++;
    throw StateError('widget unavailable');
  }
}

class _InterruptedUpload extends FakeSttBatch {
  _InterruptedUpload(this.onUpload);
  final void Function() onUpload;

  @override
  Future<void> upload(String jobId, String filePath) async {
    await super.upload(jobId, filePath);
    onUpload();
  }
}

AfterCallPipeline _pipeline(Harness h, {SttBatch? stt, _FailingEffects? effects}) => AfterCallPipeline(
  store: h.store,
  recordings: h.recordings,
  stt: stt ?? h.stt,
  llm: h.llm,
  embeddings: h.embeddings,
  vectors: h.vectors,
  connectivity: h.connectivity,
  notifier: effects ?? h.notifier,
  widget: effects ?? h.widget,
  files: h.files,
  log: h.log,
);

void main() {
  group('recording match', () {
    test('a matching file, stable across two polls, is copied and the Call is indexed', () async {
      final h = Harness();
      final id = (await h.hangUp(contact: rameshContact, durationS: 60))!;
      final ended = h.call(id).endedAt!;
      h.dialerFile(durationS: 63);
      h.llm.enqueueJson(standardDigest());
      expect(h.call(id).ingestState, IngestState.awaitingRecording);

      await h.runUntilIdle();

      final c = h.call(id);
      expect(c.ingestState, IngestState.indexed);
      expect(c.audioSource, AudioSource.dialer);
      expect(c.audioPath, allOf(startsWith('/private/audio/call_${id}_'), endsWith('.m4a')));
      expect(c.audioExpiresAt, ended + const Duration(days: 30).inMilliseconds);
      expect(h.recordings.copied, ['content://media/Call_9820011111_rec.m4a']);
      expect(h.stt.created, hasLength(1));
      expect(h.stt.uploads.single.path, c.audioPath);
      expect(c.procVersion, 'digest:v2@deepseek-v4p1-flash|embed:fake-embedding@64');
      expect(h.count('turn'), 4);
      expect(h.count('passage'), 1);
      expect(h.notifier.shown.single.title, 'Ramesh Tiles (tile supplier): 2 Promises, recap ready');
      expect(h.widget.last!.youOwe, 1);
      expect(h.widget.last!.owedToYou, 1);
      expect(h.vectors.upserts.map((u) => u.kind), containsAll([VectorKind.passage, VectorKind.person]));
    });

    test('a replayed call is labelled REPLAY in its notification', () async {
      final h = Harness();
      await h.ingest(contact: rameshContact, replay: true);
      expect(h.notifier.shown.single.title, 'REPLAY · Ramesh Tiles (tile supplier): 2 Promises, recap ready');
    });

    test('a likely scam says so in its notification and offers no recap', () async {
      final h = Harness();
      await h.ingest(trust: const TrustState(level: TrustLevel.likelyScam));
      expect(h.notifier.shown.first.title, endsWith(': Likely scam, 2 Promises, summary ready'));
    });

    test('the first poll never accepts: the size must hold across two polls', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.clock.advance(const Duration(seconds: 2));
      await h.pipeline.drain();
      expect(h.recordings.copied, isEmpty);
      expect(h.call(id).ingestState, IngestState.awaitingRecording);
    });

    test('a file still growing is not accepted until its size settles', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      final f = h.dialerFile(size: 100);
      final ended = h.call(id).endedAt!;
      h.clock.now = ended + 2000;
      await h.pipeline.drain();
      h.recordings.update(f.uri, sizeBytes: 200);
      h.clock.now = ended + 5000;
      await h.pipeline.drain();
      expect(h.recordings.copied, isEmpty);
      h.clock.now = ended + 15000;
      h.llm.enqueueJson(standardDigest());
      await h.pipeline.drain();
      expect(h.recordings.copied, hasLength(1));
    });

    test('a file that never settles by 45 s asks the User to pick', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      final f = h.dialerFile(size: 100);
      final ended = h.call(id).endedAt!;
      for (final (i, s) in [2, 5, 15, 45].indexed) {
        h.recordings.update(f.uri, sizeBytes: 100 + i * 50);
        h.clock.now = ended + s * 1000;
        await h.pipeline.drain();
      }
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
      expect(h.recordings.copied, isEmpty);
    });

    test('duration outside max(5 s, 10%) is rejected; speaker off means metadata only', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60, tempWav: '/tmp/live_1.wav'))!;
      h.dialerFile(durationS: 67); // 7 s off a 60 s call: tolerance is 6 s
      await h.runUntilIdle();
      final c = h.call(id);
      expect(c.ingestState, IngestState.metadataOnly);
      expect(c.audioPath, isNull);
      expect(h.recordings.copied, isEmpty);
      expect(h.files.deleted, contains('/tmp/live_1.wav'));
      expect(h.stt.created, isEmpty);
    });

    test('a 5 s tolerance applies to short calls (10% would be less)', () {
      final c = RecordingCandidate(uri: 'u', displayName: 'a.m4a', durationMs: 25000, sizeBytes: 1, createdAtMs: 0);
      expect(durationMatches(c, 20), isTrue);
      expect(durationMatches(c, 19), isFalse);
      expect(
        durationMatches(
          RecordingCandidate(uri: 'u', displayName: 'a', durationMs: 330000, sizeBytes: 1, createdAtMs: 0),
          300,
        ),
        isTrue,
      );
    });

    test('a file created outside the window is ignored', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile(createdAt: h.call(id).endedAt! + 91000);
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.metadataOnly);
    });

    test('no dialer file and the speaker was on: the live capture is the recording', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60, speakerOnS: 40, tempWav: '/tmp/live_2.wav'))!;
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      final c = h.call(id);
      expect(c.audioSource, AudioSource.liveCapture);
      expect(c.audioPath, '/tmp/live_2.wav');
      expect(c.ingestState, IngestState.indexed);
      expect(h.files.deleted, isNot(contains('/tmp/live_2.wav')));
    });

    test('two equally good files ask the User to pick; the pick continues the pipeline', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile(name: 'rec_a.m4a');
      h.dialerFile(name: 'rec_b.m4a');
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
      expect(h.recordings.copied, isEmpty);

      final options = await h.pipeline.candidatesForPick(id);
      expect(options, hasLength(2));
      h.llm.enqueueJson(standardDigest());
      await h.pipeline.pickRecording(id, options.last);
      await h.runUntilIdle();
      expect(h.recordings.copied, ['content://media/rec_b.m4a']);
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('the number in a file name breaks a tie', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile(name: 'rec_a.m4a');
      h.dialerFile(name: 'Call recording 98200 11111.m4a');
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      expect(h.recordings.copied, ['content://media/Call recording 98200 11111.m4a']);
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('unanswered and very short calls are metadata only and never transcribed', () async {
      final h = Harness();
      final missed = (await h.hangUp(answered: false, direction: CallDirection.incoming, tempWav: '/tmp/m.wav'))!;
      final short = (await h.hangUp(durationS: 8))!;
      await h.runUntilIdle();
      expect(h.call(missed).direction, CallDirection.missed);
      expect(h.call(missed).ingestState, IngestState.metadataOnly);
      expect(h.call(short).ingestState, IngestState.metadataOnly);
      expect(h.count('job'), 0);
      expect(h.files.deleted, contains('/tmp/m.wav'));
    });
  });

  group('job queue', () {
    test('online, retries at 10 s, 30 s, 2 min, then every 10 min, and never says "Queued offline"', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.stt.failNext('create', ApiTimeout('stt create'), times: 6);
      final ended = h.call(id).endedAt!;
      h.clock.now = ended + 2000;
      await h.pipeline.drain();
      h.clock.now = ended + 5000;
      await h.pipeline.drain(); // accepted; stt_submit fails once

      JobRow submit() => h.store.jobs.recent().firstWhere((j) => j.kind == JobKind.sttSubmit);
      expect(submit().attempts, 1);
      expect(submit().nextRunAt, h.now + 10000);
      // The phone is online: the server was slow, so the Call keeps its step.
      expect(h.call(id).ingestState, IngestState.transcribing);
      expect(h.store.jobs.retrying(id)?.id, submit().id);

      for (final expected in [30000, 120000, 600000, 600000, 600000]) {
        h.clock.now = submit().nextRunAt;
        await h.pipeline.drain();
        expect(submit().nextRunAt, h.now + expected, reason: 'after try ${submit().attempts}');
        expect(h.call(id).ingestState, IngestState.transcribing);
      }
      expect(submit().attempts, 6);
      expect(h.stt.created, isEmpty);

      // "Try again now" runs the waiting step at once.
      h.llm.enqueueJson(standardDigest());
      expect(await h.pipeline.retryNow(id, waitForQueue: true), isTrue);
      expect(h.stt.created, hasLength(1));
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(h.store.jobs.retrying(id), isNull);
      expect(await h.pipeline.retryNow(id), isFalse, reason: 'nothing is waiting any more');
    });

    test('a step that fails for good marks the Call failed and tells the User', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.stt.failNext('create', ApiTimeout('stt create'), times: JobQueue.maxAttempts);
      await h.runUntilIdle(limit: const Duration(hours: 3));
      expect(h.call(id).ingestState, IngestState.failed);
      final notice = h.notifier.shown.whereType<CallNotificationSpec>().where((n) => n.kind == CallNotificationKind.failed);
      expect(notice, hasLength(1));
      // Fixed words only: no name, number or words from the call.
      expect(notice.single.title, "A call summary didn't finish");
      expect(notice.single.body, isNot(contains('Ramesh')));
      expect(notice.single.deepLink, '/calls/$id');
    });

    test('a stored stt_job_id is polled, never resubmitted', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.stt.failNext('upload', ApiError(503, 'busy', retryable: true));
      h.stt.statuses.addAll([SttJobState.pending, SttJobState.running]);
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();

      expect(h.stt.created, ['stt-1']);
      expect(h.call(id).sttJobId, 'stt-1');
      expect(h.stt.uploads.map((u) => u.jobId), ['stt-1']);
      expect(h.stt.started, ['stt-1']);
      expect(h.stt.polled, ['stt-1', 'stt-1', 'stt-1']);
      expect(h.call(id).ingestState, IngestState.indexed);

      // A re-pick is new audio: the stored job (the old file's) is cleared
      // and a new one made, never the old file's transcript polled again.
      h.stt.turns = standardTurns;
      h.llm.enqueueJson(standardDigest());
      expect(await h.pipeline.pickRecording(id, h.recordings.files.single), isTrue);
      await h.runUntilIdle();
      expect(h.stt.created, ['stt-1', 'stt-2']);
      expect(h.call(id).sttJobId, 'stt-2');
    });

    test('offline: local steps run, remote steps wait as "Queued offline"', () async {
      final h = Harness(online: false);
      final sub = h.pipeline.watchConnectivity();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      await h.runUntilIdle();
      expect(h.recordings.copied, hasLength(1));
      expect(h.call(id).ingestState, IngestState.queuedOffline);
      expect(h.stt.created, isEmpty);

      h.llm.enqueueJson(standardDigest());
      h.connectivity.online = true;
      await Future<void>.delayed(Duration.zero);
      await h.runUntilIdle();
      await sub.cancel();
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('a Sarvam job that fails marks the Call failed, and only an explicit retry makes a new one', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.stt.statuses.add(SttJobState.failed);
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.failed);
      expect(h.stt.created, hasLength(1));

      h.llm.enqueueJson(standardDigest());
      h.pipeline.retryTranscription(id);
      await h.runUntilIdle();
      expect(h.stt.created, hasLength(2));
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('renewal extends only a live lease and every stale mutation is fenced', () {
      final h = Harness();
      final jobs = h.store.jobs;
      final id = jobs.enqueue(JobKind.sttPoll, payload: {'polls': 1});
      final old = jobs.claim(id)!;
      h.clock.advance(const Duration(minutes: 10));
      expect(jobs.renew(old), isTrue);
      h.clock.advance(const Duration(minutes: 5));
      expect(jobs.recoverRunning(), 0);
      h.clock.advance(const Duration(minutes: 10));
      expect(jobs.renew(old), isFalse);
      expect(jobs.recoverRunning(), 1);
      final current = jobs.claim(id)!;
      expect(jobs.complete(old), isFalse);
      expect(jobs.reschedule(old, h.now), isFalse);
      expect(jobs.fail(old, 'retry'), isFalse);
      expect(jobs.failPermanently(old, 'error'), isFalse);
      expect(jobs.updatePayload(old, {'polls': 8}), isFalse);
      expect(jobs.byId(id)!.attempts, 1, reason: 'the lost lease counts as an attempt (Jobs M3); the stale fail does not');
      expect(jobs.byId(id)!.payload, {'polls': 1});
      expect(jobs.reschedule(current, h.now + 1, payload: {'polls': 2}), isTrue);
      expect(jobs.claim(id), isNull, reason: 'a stale due list must respect the new schedule');
      h.clock.advance(const Duration(milliseconds: 1));
      expect(jobs.claim(id)!.payload, {'polls': 2});
    });

    test('a deleted job cannot complete a reused id claimed at the same time', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.clock.advance(const Duration(seconds: 2));
      final jobs = h.store.jobs;
      final previous = jobs.claim(jobs.due().single.id)!;
      await h.lifecycle.deletePerson(h.call(id).personId);
      final replacement = jobs.claim(
        jobs.enqueue(
          JobKind.cleanup,
          payload: {
            'paths': ['/new'],
          },
        ),
      )!;
      expect(replacement.id, previous.id);
      expect(jobs.complete(previous), isFalse);
      expect(jobs.owns(replacement), isTrue);
    });

    test('a resumed upload cannot start Sarvam or advance the new claim', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile();
      late JobClaim replacement;
      final stt = _InterruptedUpload(() {
        h.clock.advance(JobQueue.lease);
        h.store.jobs.recoverRunning();
        replacement = h.store.jobs.claim(h.store.jobs.due().single.id)!;
      });
      final pipeline = _pipeline(h, stt: stt);
      h.clock.advance(const Duration(seconds: 5));
      await pipeline.drain();
      // A late poll waits minRecordingPollGap before the size check repeats.
      h.clock.advance(minRecordingPollGap);
      await pipeline.drain();
      expect(stt.started, isEmpty);
      expect(h.store.jobs.owns(replacement), isTrue);
      expect(h.store.jobs.byId(replacement.id)!.payload['phase'], 'created');
      expect(h.store.jobs.hasActive(id, kind: JobKind.sttPoll), isFalse);
    });

    for (final valid in [true, false]) {
      test('a reclaimed digest cannot commit or send a validation retry (valid=$valid)', () async {
        final h = Harness();
        late JobClaim replacement;
        h.llm.responder = (_) {
          h.clock.advance(JobQueue.lease);
          h.store.jobs.recoverRunning();
          replacement = h.store.jobs.claim(h.store.jobs.due().single.id)!;
          return ChatResult(
            message: const {},
            toolCalls: const [],
            content: valid ? jsonEncode(standardDigest()) : '{}',
          );
        };
        await h.ingest(digests: []);
        expect(h.llm.requests, hasLength(1));
        expect(h.store.jobs.owns(replacement), isTrue);
        expect(h.count('passage'), 0);
        expect(h.notifier.shown, isEmpty);
      });
    }

    for (final error in [ApiError(403, 'denied'), ApiTimeout('digest')]) {
      test('late ${error.runtimeType} cannot change a newer Call revision', () async {
        final h = Harness();
        h.llm.responder = (_) {
          h.m.db.execute("UPDATE call SET ingest_rev = ingest_rev + 1, ingest_state = 'transcribing'");
          throw error;
        };
        final id = await h.ingest(digests: []);
        expect(h.call(id).ingestState, IngestState.transcribing);
      });
    }

    test('digest completion and writes roll back together if enqueueing the embed fails', () async {
      final h = Harness();
      h.m.db.execute(
        "CREATE TRIGGER block_embed BEFORE INSERT ON job WHEN NEW.kind = 'embed' "
        "BEGIN SELECT RAISE(ABORT, 'interrupted'); END",
      );
      final id = (await h.hangUp())!;
      h.store.jobs.cancelForCall(id);
      h.llm.enqueueJson(standardDigest());
      await h.pipeline.processTranscript(id, standardTurns);
      expect(h.count('passage'), 0);
      expect(h.store.jobs.hasActive(id, kind: JobKind.digest), isTrue);
      expect(h.notifier.shown, isEmpty);
    });

    for (final rejected in [false, true]) {
      test('notification and widget failures never replay a committed digest (rejected=$rejected)', () async {
        final h = Harness();
        final effects = _FailingEffects(h);
        final pipeline = _pipeline(h, effects: effects);
        final id = (await h.hangUp())!;
        h.store.jobs.cancelForCall(id);
        if (rejected) {
          h.llm
            ..enqueueJson({})
            ..enqueueJson({});
        } else {
          h.llm.enqueueJson(standardDigest());
        }
        await pipeline.processTranscript(id, standardTurns);
        h.clock.advance(const Duration(hours: 1));
        await pipeline.drain();
        expect(h.store.jobs.recent().singleWhere((j) => j.kind == JobKind.digest).state, 'done');
        if (!rejected) expect(effects.digestState, 'done');
        expect(effects.refreshes, 1);
        expect(h.llm.requests, hasLength(rejected ? 2 : 1));
        expect(h.call(id).ingestState, rejected ? IngestState.needsReprocessing : IngestState.indexed);
        expect(h.count('passage'), 1);
      });
    }

    test('a job left running by a killed engine runs again once its lease passes', () async {
      final h = Harness();
      final id = h.store.jobs.enqueue(
        JobKind.cleanup,
        payload: {
          'paths': ['/x'],
        },
      );
      expect(h.store.jobs.claim(id), isNotNull);
      expect(h.store.jobs.claim(id), isNull);
      h.clock.now = h.now + JobQueue.lease.inMilliseconds;
      expect(h.store.jobs.recoverRunning(), 1);
      await h.pipeline.drain();
      expect(h.files.deleted, ['/x']);
      expect(h.store.jobs.byId(id)!.state, 'done');
    });

    test('old finished jobs are pruned; queued, running and recent ones stay', () {
      final h = Harness();
      final done = h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]});
      final failed = h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]});
      final queued = h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]});
      h.store.jobs.complete(h.store.jobs.claim(done)!);
      h.store.jobs.failPermanently(h.store.jobs.claim(failed)!, 'x');
      h.clock.advance(const Duration(days: 15));
      final recent = h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]});
      h.store.jobs.complete(h.store.jobs.claim(recent)!);
      expect(h.store.jobs.pruneFinished(), 1);
      expect(h.store.jobs.byId(done), isNull);
      expect(h.store.jobs.byId(failed), isNotNull, reason: 'failed jobs stay 30 days for Debug');
      expect(h.store.jobs.byId(queued), isNotNull);
      expect(h.store.jobs.byId(recent), isNotNull);
      h.clock.advance(const Duration(days: 16));
      expect(h.store.jobs.pruneFinished(), 2);
      expect(h.store.jobs.byId(queued), isNotNull);
    });

    test('a job another engine is still running is not taken (Guard and WorkManager share the queue)', () async {
      final h = Harness();
      final id = h.store.jobs.enqueue(
        JobKind.cleanup,
        payload: {
          'paths': ['/x'],
        },
      );
      expect(h.store.jobs.claim(id), isNotNull); // the other engine holds it
      expect(h.store.jobs.recoverRunning(), 0);
      expect(await h.pipeline.drain(), 0);
      expect(h.files.deleted, isEmpty);
      expect(h.store.jobs.byId(id)!.state, 'running');
      // The other engine was killed: after the lease, this engine finishes it.
      h.clock.now = h.now + JobQueue.lease.inMilliseconds + 1;
      expect(await h.pipeline.drain(), 1);
      expect(h.files.deleted, ['/x']);
      expect(h.store.jobs.byId(id)!.state, 'done');
    });

    test('a quiet background reprocess that fails permanently restores indexed with no failure notice', () async {
      // 1. Non-retryable 400
      final h1 = Harness();
      final id1 = await h1.ingest();
      h1.m.db.execute("UPDATE call SET proc_version = 'digest:v1@old|embed:old' WHERE id = ?", [id1]);
      h1.notifier.shown.clear();
      h1.llm.enqueueError(ApiError(400, 'bad request', retryable: false));
      expect(h1.pipeline.queueReprocessForVersionChange(), 1);
      await h1.runUntilIdle();
      expect(h1.call(id1).ingestState, IngestState.indexed);
      expect(h1.call(id1).procVersion, 'digest:v1@old|embed:old');
      expect(h1.notifier.shown, isEmpty);
      // Tried again on a later start, not on every one, and not for ever.
      expect(h1.pipeline.queueReprocessForVersionChange(), 0);
      final asked = h1.llm.requests.length;
      var runs = 1;
      for (var day = 0; day < 10; day++) {
        h1.clock.advance(const Duration(days: 1));
        h1.llm.enqueueError(ApiError(400, 'bad request', retryable: false));
        runs += h1.pipeline.queueReprocessForVersionChange();
        await h1.runUntilIdle();
      }
      expect(runs, AfterCallPipeline.maxQuietRebuilds);
      expect(h1.llm.requests.length - asked, AfterCallPipeline.maxQuietRebuilds - 1);
      expect(h1.call(id1).ingestState, IngestState.indexed);
      expect(h1.notifier.shown, isEmpty);

      // 2. Exhausted retries (8 timeouts)
      final h2 = Harness();
      final id2 = await h2.ingest();
      h2.m.db.execute("UPDATE call SET proc_version = 'digest:v1@old|embed:old' WHERE id = ?", [id2]);
      h2.notifier.shown.clear();
      h2.llm.responder = (_) => throw ApiTimeout('down');
      expect(h2.pipeline.queueReprocessForVersionChange(), 1);
      await h2.runUntilIdle();
      expect(h2.call(id2).ingestState, IngestState.indexed);
      expect(h2.notifier.shown, isEmpty);

      // 3. Lease expired on the final attempt in recoverRunning
      final h3 = Harness();
      final id3 = await h3.ingest();
      h3.m.db.execute("UPDATE call SET proc_version = 'digest:v1@old|embed:old' WHERE id = ?", [id3]);
      h3.pipeline.reprocess(id3, quiet: true);
      final job = h3.store.jobs.claim(h3.store.jobs.due().single.id)!;
      h3.m.db.execute('UPDATE job SET attempts = ? WHERE id = ?', [JobQueue.maxAttempts - 1, job.id]);
      h3.clock.now = h3.now + JobQueue.lease.inMilliseconds + 1;
      expect(h3.store.jobs.recoverRunning(), 1);
      expect(h3.call(id3).ingestState, IngestState.indexed);

      // Nearest case that must not change: a non-quiet reprocess (e.g. Try again) marks failed and notifies.
      final h4 = Harness();
      final id4 = await h4.ingest();
      h4.notifier.shown.clear();
      h4.llm.enqueueError(ApiError(400, 'bad request', retryable: false));
      h4.pipeline.reprocess(id4);
      await h4.runUntilIdle();
      expect(h4.call(id4).ingestState, IngestState.failed);
      expect(h4.notifier.shown, hasLength(1));
    });

    test('a leftover embed job keeps the stored digest version instead of stamping the new one', () async {
      final h = Harness();
      final id = await h.ingest();
      // Simulate a Call digested by an older digest version whose embed job was still waiting across an update.
      h.m.db.execute(
        "UPDATE call SET proc_version = 'digest:v1@old-model|made:glm-4p7-flash' WHERE id = ?",
        [id],
      );
      h.store.jobs.enqueue(JobKind.embed, callId: id, payload: {'rev': h.call(id).ingestRev});
      await h.pipeline.drain();
      expect(
        h.call(id).procVersion,
        'digest:v1@old-model|embed:${h.embeddings.modelId}|made:glm-4p7-flash',
      );
      // Because the old digest version stayed honest, the next start queues a rebuild.
      expect(h.pipeline.queueReprocessForVersionChange(), 1);
    });
  });
}
