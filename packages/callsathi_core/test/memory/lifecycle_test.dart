import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../ingest/harness.dart';

class _PausedFiles implements AudioFiles {
  final started = Completer<void>();
  final resume = Completer<void>();
  @override
  Future<void> delete(String path) async {
    if (!started.isCompleted) started.complete();
    await resume.future;
  }
}

/// An embeddings API that waits for [release] before answering.
class _GatedEmbeddings implements EmbeddingApi {
  final inner = FakeEmbeddingApi(dimensions: 64);
  final release = Completer<void>();
  final started = Completer<void>();
  @override
  String get modelId => inner.modelId;
  @override
  int get dimensions => inner.dimensions;
  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    return inner.embed(texts);
  }
}

ChatResult _answer(Map<String, dynamic> json) {
  final content = jsonEncode(json);
  return ChatResult(message: {'role': 'assistant', 'content': content}, toolCalls: const [], content: content);
}

const _memoryTables = [
  'call', 'person', 'person_phone', 'turn', 'passage', 'passage_fts', 'entity', 'promise', 'task', //
  'person_fts', 'trust_event', 'proof_clip', 'note', 'note_section', 'note_fts',
];

void expectNoMemory(Harness h) {
  for (final t in _memoryTables) {
    expect(h.count(t), 0, reason: t);
  }
}

/// A Call whose dialer recording is found and transcribed; the digest model
/// answers only when [digestGate] completes.
Future<({int id, Future<void> drain, Completer<void> digestGate, Completer<void> digestStarted})> _callWaitingOnDigest(
  Harness h,
) async {
  final gate = Completer<void>();
  final started = Completer<void>();
  h.llm.responder = (req) async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    return _answer(standardDigest());
  };
  final id = (await h.hangUp(contact: rameshContact, durationS: 60))!;
  h.dialerFile(durationS: 60);
  final ended = h.call(id).endedAt!;
  h.clock.now = ended + 2000;
  await h.pipeline.drain();
  h.clock.now = ended + 5000;
  final drain = () async {
    for (var i = 0; i < 20; i++) {
      await h.pipeline.drain();
      final next = h.store.jobs.nextRunAt();
      if (next == null) return;
      if (next > h.now) h.clock.now = next;
    }
  }();
  await started.future;
  return (id: id, drain: drain, digestGate: gate, digestStarted: started);
}

void main() {
  group('durable cleanup', () {
    for (final private in [false, true]) {
      test('erase recovers a discovery WAV after the deleting engine stops (private=$private)', () async {
        final h = Harness();
        const wav = '/tmp/discovery.wav';
        final id = (await h.hangUp(tempWav: wav, speakerOnS: 32))!;
        if (private) {
          h.clock.advance(const Duration(seconds: 2));
          h.store.jobs.claim(h.store.jobs.due().single.id);
        }
        final files = _PausedFiles();
        final lifecycle = PersonLifecycle(store: h.store, files: files, vectors: h.vectors);
        final personId = h.call(id).personId;
        final pending = private ? lifecycle.markPrivate(personId) : lifecycle.deletePerson(personId);
        await files.started.future;
        expectNoMemory(h);
        expect(h.gate.isPrivate(ramesh), private);
        final job = h.store.jobs.recent().single;
        expect(job.kind, JobKind.cleanup);
        expect(job.callId, isNull);
        expect(job.payload['paths'], [wav]);
        final remote = h.store.jobs.enqueue(JobKind.digest);
        final discovery = h.store.jobs.enqueue(JobKind.findRecording);
        h.clock.advance(JobQueue.lease);
        expect(await drainCleanupJobs(h.m, files: h.files, clock: h.clock), 1);
        expect(h.files.deleted, [wav]);
        expect(h.store.jobs.byId(job.id)!.payload, isEmpty);
        expect(h.store.jobs.byId(remote)!.state, 'queued');
        expect(h.store.jobs.byId(discovery)!.state, 'queued');
        files.resume.complete();
        await pending;
        expect(h.store.jobs.byId(job.id)!.state, 'done');
      });
    }

    test('cleanup of a previous manual pick never deletes a new Call with the same id', () async {
      final h = Harness(online: false);
      final old = (await h.hangUp())!;
      h.store.jobs.cancelForCall(old);
      await h.pipeline.pickRecording(old, h.dialerFile());
      final path = h.call(old).audioPath!;
      h.files.failing.add(path);
      await h.lifecycle.deletePerson(h.call(old).personId);
      final fresh = (await h.hangUp(e164: raju))!;
      expect(fresh, old);
      h.store.jobs.cancelForCall(fresh);
      await h.pipeline.pickRecording(fresh, h.dialerFile());
      h.files.failing.clear();
      h.clock.advance(const Duration(minutes: 1));
      await drainCleanupJobs(h.m, clock: h.clock, files: h.files);
      expect(h.files.deleted, contains(path));
      expect(h.files.deleted, isNot(contains(h.call(fresh).audioPath)));
    });

    test('a failed cleanup insert rolls back erasure and retention', () async {
      final h = Harness();
      final id = await h.ingest();
      h.m.db.execute("UPDATE call SET audio_path = '/expired', audio_expires_at = 1 WHERE id = ?", [id]);
      h.m.db.execute(
        "CREATE TRIGGER interrupt BEFORE INSERT ON job WHEN NEW.kind = 'cleanup' "
        "BEGIN SELECT RAISE(ABORT, 'interrupted'); END",
      );
      await expectLater(h.lifecycle.markPrivate(h.call(id).personId), throwsA(isA<Exception>()));
      expect(h.gate.isPrivate(ramesh), isFalse);
      await expectLater(h.lifecycle.sweepRetention(), throwsA(isA<Exception>()));
      expect(h.call(id).audioPath, '/expired');
      expect(h.files.deleted, isEmpty);
    });

    test('retention recovers both paths and retries only remaining failures without connectivity', () async {
      final h = Harness(online: false);
      final id = h.store.calls.insertCall(
        personId: h.store.people.ensureForNumber(ramesh),
        sourceKey: 'expired',
        e164: ramesh,
        direction: CallDirection.incoming,
        startedAtMs: 0,
      );
      h.m.db.execute("UPDATE call SET audio_path = '/audio', audio_expires_at = 1 WHERE id = ?", [id]);
      final clip = h.store.proofClips.create(callId: id, tStartMs: 0, tEndMs: 6000, filePath: '/clip');
      h.store.proofClips.setPinned(clip.id, false);
      h.store.calls.setPinned(id, false);
      final files = _PausedFiles();
      final pending = PersonLifecycle(store: h.store, files: files, vectors: h.vectors).sweepRetention();
      await files.started.future;
      expect(h.call(id).audioPath, isNull);
      expect(h.count('proof_clip'), 0);
      h.clock.advance(JobQueue.lease);
      h.files.failing.add('/clip');
      for (var attempt = 0; attempt < 4; attempt++) {
        await drainCleanupJobs(h.m, clock: h.clock, files: h.files);
        final job = h.store.jobs.recent().single;
        expect(job.payload['paths'], ['/clip']);
        expect(job.nextRunAt, lessThan(JobQueue.parkedAt));
        h.clock.now = job.nextRunAt;
      }
      h.files.failing.clear();
      await drainCleanupJobs(h.m, clock: h.clock, files: h.files);
      expect(h.files.deleted, ['/audio', '/clip']);
      files.resume.complete();
      await pending;
      expect(h.store.jobs.recent().single.state, 'done');
    });
  });

  group('deleting a Person', () {
    test('mid-digest: the late digest finds nothing and leaves no rows, FTS rows or vectors', () async {
      final h = Harness();
      final w = await _callWaitingOnDigest(h);
      final personId = h.call(w.id).personId;
      final recorded = h.call(w.id).audioPath!;
      expect(h.count('turn'), 4);

      final r = await h.lifecycle.deletePerson(personId);
      expect(r.deleted, isTrue);
      expect(r.mentionDialerCopies, isTrue);
      expect(h.files.deleted, contains(recorded));

      w.digestGate.complete();
      await w.drain;
      await h.runUntilIdle();

      expectNoMemory(h);
      expect(h.vectors.upserts, isEmpty);
      expect(h.vectors.evictions, greaterThanOrEqualTo(1));
      expect(h.notifier.shown, isEmpty);
      expect(h.m.db.select("SELECT 1 FROM job WHERE state IN ('queued','running')"), isEmpty);
    });

    test('mid-embedding: the late vectors are never written', () async {
      final h = Harness();
      final emb = _GatedEmbeddings();
      final pipeline = AfterCallPipeline(
        store: h.store,
        recordings: h.recordings,
        stt: h.stt,
        llm: h.llm,
        embeddings: emb,
        vectors: h.vectors,
        connectivity: h.connectivity,
        notifier: h.notifier,
        widget: h.widget,
        files: h.files,
      );
      final id = h.store.calls.insertLiveCall(
        LiveCallRecord(
          e164: ramesh,
          direction: CallDirection.outgoing,
          startedAtMs: h.now - 60000,
          endedAtMs: h.now,
          answered: true,
          trust: const TrustState(level: TrustLevel.looksReal),
          contact: rameshContact,
        ),
      )!;
      h.llm.enqueueJson(standardDigest());
      final running = pipeline.processTranscript(id, standardTurns);
      await emb.started.future;
      expect(h.count('passage_fts'), 1); // searchable before embeddings

      await h.lifecycle.deletePerson(h.call(id).personId);
      emb.release.complete();
      await running;

      expectNoMemory(h);
      expect(h.vectors.upserts, isEmpty);
    });

    test('a new Call that reuses a deleted Call\'s row id never takes its late result', () async {
      final h = Harness();
      final w = await _callWaitingOnDigest(h);
      final old = h.call(w.id);
      await h.lifecycle.deletePerson(old.personId);

      // SQLite hands out the same id again.
      final fresh = h.store.calls.insertLiveCall(
        LiveCallRecord(
          e164: raju,
          direction: CallDirection.incoming,
          startedAtMs: h.now,
          endedAtMs: h.now + 30000,
          answered: true,
          trust: const TrustState(level: TrustLevel.notChecked),
        ),
      )!;
      expect(fresh, w.id);
      expect(h.call(fresh).ingestRev, isNot(old.ingestRev));

      w.digestGate.complete();
      await w.drain;
      expect(h.count('turn'), 0);
      expect(h.count('promise'), 0);
      expect(h.call(fresh).summary, isEmpty);
    });

    test('files that cannot be deleted go to a cleanup job that outlives the Call', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      h.m.db.execute("UPDATE call SET audio_path = '/private/audio/x.m4a', audio_source = 'dialer' WHERE id = ?", [id]);
      h.files.failing.add('/private/audio/x.m4a');
      final r = await h.lifecycle.deletePerson(h.call(id).personId);
      expect(r.failedFiles, 1);
      final job = h.store.jobs.recent().firstWhere((j) => j.kind == JobKind.cleanup);
      expect(job.callId, isNull);

      h.files.failing.clear();
      h.clock.advance(const Duration(minutes: 1));
      await h.pipeline.drain();
      expect(h.files.deleted, contains('/private/audio/x.m4a'));
      expect(h.store.jobs.byId(job.id)!.state, 'done');
    });

    test('the widget is refreshed after a deletion', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(h.widget.last!.youOwe, 1);
      await h.lifecycle.deletePerson(h.call(id).personId);
      expect(h.widget.last!.youOwe, 0);
      expect(h.widget.last!.nextThree, isEmpty);
    });

    test('a Person that does not exist is reported, not an error', () async {
      final h = Harness();
      final r = await h.lifecycle.deletePerson(999);
      expect(r.deleted, isFalse);
    });
  });

  group('Mark Private later', () {
    test('erases the Person, keeps only HMACs and the lookup key, and gates later calls', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final r = await h.lifecycle.markPrivate(h.call(id).personId);
      expect(r.deleted, isTrue);
      expectNoMemory(h);
      expect(h.gate.isPrivate(ramesh), isTrue);
      expect(h.gate.isPrivateContact('lk:ramesh'), isTrue);

      expect(await h.hangUp(contact: rameshContact), isNull);
      expect(h.count('call'), 0);
    });

    test('mid-ingest: the late result is dropped', () async {
      final h = Harness();
      final w = await _callWaitingOnDigest(h);
      await h.lifecycle.markPrivate(h.call(w.id).personId);
      w.digestGate.complete();
      await w.drain;
      expectNoMemory(h);
      expect(h.vectors.upserts, isEmpty);
    });
  });

  group('retention', () {
    test('expired unpinned audio is deleted; pinned audio and every transcript stay', () async {
      final h = Harness();
      final a = await h.ingest(contact: rameshContact);
      final b = await h.ingest(e164: raju);
      for (final (id, path) in [(a, '/private/audio/a.m4a'), (b, '/private/audio/b.m4a')]) {
        h.m.db.execute("UPDATE call SET audio_path = ?, audio_source = 'dialer', audio_expires_at = ? WHERE id = ?", [
          path,
          h.now + const Duration(days: 30).inMilliseconds,
          id,
        ]);
      }
      h.store.calls.setPinned(b, true);

      h.clock.advance(const Duration(days: 29));
      expect((await h.lifecycle.sweepRetention()).audioDeleted, 0);

      h.clock.advance(const Duration(days: 2));
      final r = await h.lifecycle.sweepRetention();
      expect(r.audioDeleted, 1);
      expect(h.call(a).audioPath, isNull);
      expect(h.call(b).audioPath, '/private/audio/b.m4a');
      expect(h.files.deleted, contains('/private/audio/a.m4a'));
      expect(h.files.deleted, isNot(contains('/private/audio/b.m4a')));
      expect(h.store.calls.turns(a), hasLength(4));
      expect(h.store.promises.forCall(a), hasLength(2));
    });

    test('a Proof clip pins itself and its Call; unpinned clips of expired Calls are swept', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(() => h.store.proofClips.create(callId: id, tStartMs: 0, tEndMs: 6000), throwsA(isA<NoAudioForClip>()));

      h.m.db.execute(
        "UPDATE call SET audio_path = '/private/audio/c.m4a', audio_source = 'dialer', audio_expires_at = ? WHERE id = ?",
        [h.now + const Duration(days: 30).inMilliseconds, id],
      );
      final clip = h.store.proofClips.create(
        callId: id,
        tStartMs: 3600,
        tEndMs: 6000,
        filePath: '/private/clips/1.m4a',
      );
      expect(clip.pinned, isTrue);
      expect(clip.quoteOriginal, '20 box ka barah hazaar hoga'); // from the turn, never the rewrite
      expect(clip.quoteEnglish, isNotNull);
      expect(h.call(id).pinned, isTrue);

      h.clock.advance(const Duration(days: 31));
      var r = await h.lifecycle.sweepRetention();
      expect(r.audioDeleted, 0);
      expect(r.clipsDeleted, 0);
      expect(h.call(id).audioPath, '/private/audio/c.m4a');

      // The User unpins both: the next sweep removes the audio and the clip.
      h.store.proofClips.setPinned(clip.id, false);
      h.store.calls.setPinned(id, false);
      r = await h.lifecycle.sweepRetention();
      expect(r.audioDeleted, 1);
      expect(r.clipsDeleted, 1);
      expect(h.store.proofClips.forCall(id), isEmpty);
      expect(h.files.deleted, containsAll(['/private/audio/c.m4a', '/private/clips/1.m4a']));
    });

    test('Undo of an unpin gives the pin back to the clip, or to the User who had it', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      h.m.db.execute("UPDATE call SET audio_path = '/private/audio/c.m4a', audio_source = 'dialer' WHERE id = ?", [id]);
      final clip = h.store.proofClips.create(callId: id, tStartMs: 0, tEndMs: 3000);
      final byClip = h.store.calls.setPinned(id, false);
      expect((byClip, h.call(id).pinned), (true, false));
      h.store.calls.setPinned(id, true, byClip: byClip);
      expect(h.call(id).pinned, isTrue);
      h.store.proofClips.setPinned(clip.id, false);
      expect(h.call(id).pinned, isFalse, reason: 'the clip pinned it, so it goes with the clip');

      // The User's own pin comes back as theirs.
      h.store.calls.setPinned(id, true);
      h.store.proofClips.setPinned(clip.id, true);
      final own = h.store.calls.setPinned(id, false);
      expect(own, isFalse);
      h.store.calls.setPinned(id, true, byClip: own);
      h.store.proofClips.setPinned(clip.id, false);
      expect(h.call(id).pinned, isTrue);

      // No pinned clip is left to unpin it: a plain pin.
      h.store.calls.setPinned(id, true, byClip: true);
      expect(h.m.getMeta(ProofClipRepository.clipPinKey(id)), isNull);
    });

    test('unpinning the last Proof clip unpins the Call it pinned, never a Call the User pinned', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      h.m.db.execute(
        "UPDATE call SET audio_path = '/private/audio/c.m4a', audio_source = 'dialer', audio_expires_at = ? WHERE id = ?",
        [h.now + const Duration(days: 30).inMilliseconds, id],
      );
      final a = h.store.proofClips.create(callId: id, tStartMs: 0, tEndMs: 3000);
      final b = h.store.proofClips.create(callId: id, tStartMs: 3600, tEndMs: 6000);
      expect(a.passageId, isNotNull);
      expect(h.call(id).pinned, isTrue);

      h.store.proofClips.setPinned(a.id, false);
      expect(h.call(id).pinned, isTrue, reason: 'clip b still pins the call');
      h.store.proofClips.setPinned(b.id, false);
      expect(h.call(id).pinned, isFalse);

      // Pinning a clip again pins the call again (story 80).
      h.store.proofClips.setPinned(b.id, true);
      expect(h.call(id).pinned, isTrue);
      h.store.proofClips.setPinned(b.id, false);
      expect(h.call(id).pinned, isFalse);

      // The User pins the Call: unpinning a clip leaves that pin alone.
      h.store.calls.setPinned(id, true);
      h.store.proofClips.setPinned(b.id, true);
      h.store.proofClips.setPinned(b.id, false);
      expect(h.call(id).pinned, isTrue);

      // The sweep then removes the unpinned clips only, and keeps the audio.
      h.clock.advance(const Duration(days: 31));
      final r = await h.lifecycle.sweepRetention();
      expect(r.clipsDeleted, 2);
      expect(r.audioDeleted, 0);

      final c = h.store.proofClips.create(callId: id, tStartMs: 0, tEndMs: 3000);
      expect(h.store.proofClips.byId(c.id)!.sharedAt, isNull);
      h.store.proofClips.markShared(c.id);
      expect(h.store.proofClips.byId(c.id)!.sharedAt, h.now);
    });
  });

  test('"This was a mistake" flags the Call for calibration', () async {
    final h = Harness();
    final id = await h.ingest(
      contact: rameshContact,
      trust: const TrustState(level: TrustLevel.beCareful),
    );
    h.store.calls.markTrustMistake(id);
    expect(h.store.calls.trustMistakes().single.id, id);
    h.store.calls.markTrustMistake(id, mistake: false);
    expect(h.store.calls.trustMistakes(), isEmpty);
  });
}
