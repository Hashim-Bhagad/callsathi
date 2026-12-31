// The after-call and Memory review: each test fails without its fix.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/ingest/live_draft.dart' show parseDraftLines;
import 'package:callsathi_core/testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// An embedding client that answers only when [gate] completes.
class _GatedEmbeddings implements EmbeddingApi {
  _GatedEmbeddings(this.inner);
  final FakeEmbeddingApi inner;
  final gate = Completer<void>();
  @override
  String get modelId => inner.modelId;
  @override
  int get dimensions => inner.dimensions;
  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    await gate.future;
    return inner.embed(texts, timeout: timeout);
  }
}

/// Another engine stores its Sarvam job id while this one creates its own.
class _RacingStt extends FakeSttBatch {
  _RacingStt(this.onCreate) : super(turns: standardTurns);
  final void Function() onCreate;
  @override
  Future<String> createJob({required String languageCode, required List<String> keyterms}) async {
    final id = await super.createJob(languageCode: languageCode, keyterms: keyterms);
    onCreate();
    return id;
  }
}

AfterCallPipeline _pipeline(Harness h, {SttBatch? stt}) => AfterCallPipeline(
  store: h.store,
  recordings: h.recordings,
  stt: stt ?? h.stt,
  llm: h.llm,
  embeddings: h.embeddings,
  vectors: h.vectors,
  connectivity: h.connectivity,
  notifier: h.notifier,
  widget: h.widget,
  files: h.files,
  log: h.log,
);

void main() {
  group('C1 one recording, one Call', () {
    test('a lone file named for a Private number is never attached or uploaded', () async {
      final h = Harness();
      h.gate.addNumbers(['+919999999999']);
      final id = (await h.hangUp())!;
      h.dialerFile(name: 'Call_+919999999999_100116.m4a');
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.stt.uploads, isEmpty);
      expect(h.call(id).ingestState, IngestState.metadataOnly);
      expect(await h.pipeline.candidatesForPick(id), isEmpty, reason: 'not offered to pick either');
    });

    test('a lone file named for another number goes to "Pick the recording"', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile(name: 'Call_9811122222_rec.m4a');
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
    });

    test('a date or a time in the name is not a phone number', () {
      expect(filenamePhones('Ramesh_20261215_100116.m4a'), isEmpty);
      expect(filenamePhones('Call_+91 98123 45678_1.amr'), ['+919812345678']);
      expect(filenamePhones('09812345678.m4a'), ['+919812345678']);
    });

    test('a recording attached to one Call is never attached to another', () async {
      final h = Harness();
      final a = (await h.hangUp())!;
      final file = h.dialerFile(name: 'rec_0001.m4a');
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      expect(h.recordings.copied, hasLength(1));
      expect(h.call(a).audioPath, isNotNull);
      final b = (await h.hangUp(e164: raju))!;
      expect(await h.pipeline.candidatesForPick(b), isNot(contains(file)));
      expect(await h.pipeline.pickRecording(b, file), isFalse);
      expect(h.call(b).audioPath, isNull);
      expect(h.recordings.copied, hasLength(1));
      final key = h.pipeline.recordingKey(file.uri);
      expect(h.m.db.select('SELECT id FROM call WHERE recording_uri_hmac = ?', [key]).single['id'], a);
      expect(key, isNot(contains('rec_0001')), reason: 'a hash, never the name');
      expect(
        () => h.m.db.execute('UPDATE call SET recording_uri_hmac = ? WHERE id = ?', [key, b]),
        throwsA(isA<SqliteException>()),
        reason: 'the unique index holds even for a direct write',
      );
    });
  });

  group('H6 unknown duration', () {
    test('a file with no duration is not dropped: it is attached when its name names the caller', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile(name: 'Call_9820011111.m4a', durationS: 0);
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      expect(h.recordings.copied, hasLength(1));
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('and goes to the User to pick when nothing ties it to the Call', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile(name: 'rec_0002.m4a', durationS: 0);
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
      expect(await h.pipeline.candidatesForPick(id), hasLength(1));
    });
  });

  group('H8 parked jobs', () {
    test('a fresh engine that starts online runs parked jobs', () async {
      final h = Harness();
      final job = h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': 999});
      h.m.db.execute('UPDATE job SET next_run_at = ?, attempts = 4 WHERE id = ?', [JobQueue.parkedAt, job]);
      await _pipeline(h).drain();
      expect(h.store.jobs.byId(job)!.state, 'done');
    });

    test('a local job (the recording search) keeps retrying instead of parking', () {
      final h = Harness();
      final jobs = h.store.jobs;
      final id = jobs.enqueue(JobKind.findRecording, callId: null, payload: {'rev': 0});
      h.m.db.execute('UPDATE job SET attempts = 4 WHERE id = ?', [id]);
      final claim = jobs.claim(id)!;
      expect(jobs.fail(claim, 'FileSystemException'), isTrue);
      expect(jobs.byId(id)!.nextRunAt, lessThan(JobQueue.parkedAt));
    });
  });

  group('H9 picks and submits', () {
    test('a submit loses to the job another engine stored first: one Sarvam job per Call', () async {
      final h = Harness();
      late int id;
      final stt = _RacingStt(() => h.m.db.execute("UPDATE call SET stt_job_id = 'other' WHERE id = ?", [id]));
      final p = _pipeline(h, stt: stt);
      id = (await h.hangUp())!;
      h.dialerFile();
      h.clock.advance(const Duration(seconds: 5));
      await p.drain();
      h.clock.advance(minRecordingPollGap);
      await p.drain();
      expect(stt.created, ['stt-1']);
      expect(h.call(id).sttJobId, 'other');
      expect(stt.uploads, isEmpty, reason: 'its own job is never uploaded to');
    });

    test('"skip" twice queues one transcription', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.m.db.execute(
        "UPDATE call SET ingest_state = 'needs_pick', audio_path = '/a.wav', audio_source = 'live_capture' WHERE id = ?",
        [id],
      );
      h.store.jobs.cancelForCall(id);
      h.llm.enqueueJson(standardDigest());
      await h.pipeline.skipPick(id);
      await h.pipeline.skipPick(id);
      expect(h.count('job', "kind = 'stt_submit'"), 1);
    });

    test('a second pick replaces the first: its copy is queued for cleanup, its rev is spent', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.m.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [id]);
      h.store.jobs.cancelForCall(id);
      final one = h.dialerFile(name: 'rec_a.m4a');
      final two = h.dialerFile(name: 'rec_b.m4a');
      final p = _pipeline(h, stt: FakeSttBatch(turns: standardTurns)..failNext('create', StateError('slow'), times: 9));
      expect(await p.pickRecording(id, one), isTrue);
      final first = h.call(id).audioPath!;
      expect(await p.pickRecording(id, two), isTrue);
      expect(h.files.deleted, contains(first), reason: 'the first copy is cleaned up');
      expect(h.call(id).audioPath, isNot(first));
      expect(h.count('job', "kind = 'stt_submit' AND state IN ('queued','running')"), 1);
    });
  });

  test('M2: a start whose reply was lost is not started again, and a 409 is checked', () async {
    final h = Harness();
    final id = (await h.hangUp())!;
    h.dialerFile();
    h.stt.failNext('start', ApiError(409, 'already running'));
    h.stt.statuses.add(SttJobState.running);
    h.llm.enqueueJson(standardDigest());
    await h.runUntilIdle();
    expect(h.call(id).ingestState, IngestState.indexed);
    expect(h.stt.created, hasLength(1));
  });

  test('M4: a late poll still waits before the next size check', () async {
    final h = Harness();
    await h.hangUp();
    h.dialerFile();
    h.clock.advance(const Duration(seconds: 60));
    await h.pipeline.drain();
    final job = h.store.jobs.due();
    expect(job, isEmpty, reason: 'the next poll is not due at once');
    expect(h.store.jobs.nextRunAt(), greaterThanOrEqualTo(h.now + minRecordingPollGap.inMilliseconds));
  });

  test('H10: a Person erased while the query embedding runs is not in the merged result', () async {
    for (final fail in [false, true]) {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final emb = FakeEmbeddingApi();
      final index = BlobScanIndex(mdb);
      final demo = DemoMemory.build(mdb, embeddings: emb, index: index);
      final gated = _GatedEmbeddings(emb);
      final search = CallSearch(db: mdb, index: index, embeddings: gated);
      final fast = search.fast('mailman');
      expect(fast.immediate.passages.map((p) => p.personId), contains(demo.dakiya));
      mdb.db.execute('DELETE FROM person WHERE id = ?', [demo.dakiya]);
      index.evict();
      if (!fail) {
        gated.gate.complete();
      } else {
        gated.gate.completeError(StateError('offline'));
      }
      final merged = await fast.merged;
      expect(merged.passages.map((p) => p.personId), isNot(contains(demo.dakiya)), reason: 'fail=$fail');
      expect(merged.people.map((p) => p.personId), isNot(contains(demo.dakiya)), reason: 'fail=$fail');
    }
  });

  test('H11: a Sample Call is never queued for reprocessing', () async {
    final h = Harness();
    final id = await h.ingest();
    h.m.db.execute("UPDATE call SET proc_version = 'old', is_sample = 1 WHERE id = ?", [id]);
    expect(h.pipeline.queueReprocessForVersionChange(), 0);
    h.m.db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [id]);
    expect(h.pipeline.queueReprocessForVersionChange(), 1);
  });

  test('H2: a call-log entry from a Private Saved contact is excluded by its lookup key, and its number gated', () async {
    final h = Harness();
    h.m.db.execute("INSERT INTO private_contact(lookup_key) VALUES ('lk:ramesh')");
    final contact = SavedContactInfo(lookupKey: 'lk:ramesh', displayName: 'Ramesh Tiles', numbersE164: const [ramesh, raju]);
    final ingestor = MissedCallIngestor(
      store: h.store,
      callLog: FakeCallLogSource([CallLogEntry(e164: raju, direction: CallDirection.incoming, startedAtMs: h.now, durationS: 30)]),
      contacts: FakeContactsSource([contact]),
    );
    expect(await ingestor.run(), isEmpty);
    expect(ingestor.lastRun[CallLogOutcome.excluded], 1);
    expect(h.count('call'), 0);
    expect(h.gate.isPrivate(raju), isTrue, reason: 'the new number is gated from now on');
  });

  test('L6: an ambiguous entry holds the watermark, and the key uses the normalised number', () async {
    final h = Harness();
    for (final t in ['a', 'b']) {
      h.store.calls.insertProvisionalCall(e164: ramesh, direction: CallDirection.incoming, startedAtMs: h.now, sessionToken: t);
    }
    final later = h.now + 60000;
    final ingestor = MissedCallIngestor(
      store: h.store,
      callLog: FakeCallLogSource([
        CallLogEntry(e164: ramesh, direction: CallDirection.incoming, startedAtMs: h.now, durationS: 30),
        CallLogEntry(e164: '098123 45678', direction: CallDirection.missed, startedAtMs: later, durationS: 0),
      ]),
      contacts: FakeContactsSource(),
    );
    await ingestor.run();
    expect(ingestor.lastRun[CallLogOutcome.ambiguous], 1);
    expect(ingestor.watermark, lessThan(h.now));
    expect(h.store.calls.bySourceKey('log:$raju:$later'), isNotNull);
  });

  test('H4: another engine holding the lock is not reported as a wrong key', () {
    final dir = Directory.systemTemp.createTempSync('cs_busy');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/m.db';
    MemoryDatabase.open(path, requireCipher: false).close();
    final other = sqlite3.open(path);
    addTearDown(other.close);
    other.execute('PRAGMA locking_mode = EXCLUSIVE');
    other.execute('BEGIN EXCLUSIVE');
    final sw = Stopwatch()..start();
    expect(
      () => MemoryDatabase.open(path, requireCipher: false),
      throwsA(isA<SqliteException>().having((e) => e.resultCode, 'code', anyOf(5, 6))),
    );
    expect(sw.elapsed, greaterThan(const Duration(seconds: 2)), reason: 'it waited for the lock');
    other.execute('COMMIT');
  });

  group('M5 reprocessing keeps the User\'s rows linked', () {
    test('a saved detail and a Proof clip follow their Passage; a Promise is never left dangling', () async {
      final h = Harness();
      final id = await h.ingest();
      final p = h.m.db.select('SELECT id FROM passage WHERE call_id = ?', [id]).single['id'] as int;
      h.m.db.execute(
        "INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, user_saved) VALUES (?, ?, 1, 'amount', 'barah hazaar', 1)",
        [p, id],
      );
      h.m.db.execute(
        "INSERT INTO proof_clip(call_id, passage_id, t_start_ms, t_end_ms, quote_original, created_at) VALUES (?, ?, 3600, 6000, 'x', 0)",
        [id, p],
      );
      h.llm.enqueueJson(standardDigest());
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      final now = h.m.db.select('SELECT id FROM passage WHERE call_id = ?', [id]).single['id'] as int;
      expect(h.m.db.select('SELECT passage_id FROM entity WHERE user_saved = 1').single['passage_id'], now);
      expect(h.m.db.select('SELECT passage_id FROM proof_clip').single['passage_id'], now);
      expect(h.count('promise', 'passage_id IS NOT NULL AND passage_id NOT IN (SELECT id FROM passage)'), 0);
    });

    test('a transcript-only commit clears what the earlier digest said', () async {
      final h = Harness();
      final id = await h.ingest();
      final rev = h.call(id).ingestRev;
      final chunks = chunkTurns([
        for (final t in h.store.calls.turns(id))
          ChunkTurn(idx: t.idx, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal, speakerId: t.speakerId),
      ]);
      expect(h.pipeline.committer.commitTranscriptOnly(callId: id, rev: rev, chunks: chunks), isTrue);
      final c = h.call(id);
      expect(c.summary, isEmpty);
      expect(c.userSpeakerId, isNull);
      expect(h.count('promise', 'call_id = $id AND user_confirmed = 0'), 0);
      expect(h.count('entity', 'call_id = $id AND user_saved = 0'), 0);
    });
  });

  group('M10 Promises', () {
    test('a Possible Promise on an older call does not hide a firm one', () async {
      final h = Harness();
      final quote = [
        {'owed_by': 'other', 'what': 'Send the tile quote', 'amount_paise': null, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 3, 'confidence': 0.3},
      ];
      await h.ingest(digests: [standardDigest(promises: quote)]);
      h.clock.advance(const Duration(hours: 1));
      await h.ingest(digests: [standardDigest(promises: [{...quote.single, 'confidence': 0.9}])]);
      expect(h.count('promise', "what = 'Send the tile quote'"), 2);
    });

    test('two commitments merged in one turn keep the less sure confidence', () async {
      final h = Harness();
      final base = {'owed_by': 'other', 'amount_paise': null, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 3};
      await h.ingest(digests: [
        standardDigest(promises: [
          {...base, 'what': 'Send the quote', 'confidence': 0.9},
          {...base, 'what': 'Maybe visit', 'confidence': 0.3},
        ]),
      ]);
      expect(h.m.db.select('SELECT confidence FROM promise').single['confidence'], 0.3);
    });

    test('an amount said in another part of the call does not back a Promise', () async {
      final h = Harness();
      await h.ingest(digests: [
        standardDigest(promises: [
          {'owed_by': 'other', 'what': 'Send the quote', 'amount_paise': 1200000, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 3, 'confidence': 0.9},
        ]),
      ]);
      expect(h.m.db.select('SELECT confidence FROM promise').single['confidence'], lessThan(firmPromiseConfidence));
    });

    test('a day of the month past the month end, and a negated phrase', () {
      final jan31 = DateTime.utc(2026, 1, 31, 6).millisecondsSinceEpoch;
      expect(resolveDuePhrase('30 tarikh', jan31), DateTime.utc(2026, 3, 30));
      expect(resolveDuePhrase('aaj nahi, Friday', jan31), isNull);
      expect(resolveDuePhrase('5 tarikh', jan31), DateTime.utc(2026, 2, 5));
    });
  });

  group('M11 Swap speakers', () {
    test('a reprocess keeps the swap and does not duplicate Promises', () async {
      final h = Harness();
      final id = await h.ingest();
      final before = {for (final p in h.store.promises.forCall(id)) p.what: p.owedBy};
      h.store.promises.swapSpeakers(id);
      final swapped = {for (final p in h.store.promises.forCall(id)) p.what: p.owedBy};
      expect(swapped, isNot(before));
      h.llm.enqueueJson(standardDigest());
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      expect(h.call(id).userSpeakerId, '1');
      expect({for (final p in h.store.promises.forCall(id)) p.what: p.owedBy}, swapped);
    });

    test('with three speakers, what the third one promised stays theirs', () async {
      final h = Harness();
      final id = await h.ingest();
      final promises = h.store.promises.forCall(id);
      final theirs = promises.firstWhere((p) => p.owedBy == OwedBy.other);
      final mine = promises.firstWhere((p) => p.owedBy == OwedBy.user);
      h.m.db.execute("UPDATE turn SET speaker_id = '2' WHERE call_id = ? AND idx = ?", [id, theirs.turnIdx]);
      expect({for (final t in h.store.calls.turns(id)) t.speakerId}, {'0', '1', '2'});
      Map<int, OwedBy> sides() => {for (final p in h.store.promises.forCall(id)) p.id: p.owedBy};

      h.store.promises.swapSpeakers(id);
      expect(sides(), {mine.id: OwedBy.other, theirs.id: OwedBy.other});
      expect(h.store.tasks.forPromise(theirs.id), isNull);
      h.store.promises.swapSpeakers(id);
      expect(sides(), {mine.id: OwedBy.user, theirs.id: OwedBy.other});
    });

    test('with no User speaker known, a swap does not flip who owes', () async {
      final h = Harness();
      final id = await h.ingest(digests: [standardDigest(userSpeakerId: 'unknown', speakerConfidence: 0.3)]);
      final before = {for (final p in h.store.promises.forCall(id)) p.what: p.owedBy};
      h.store.promises.swapSpeakers(id);
      expect({for (final p in h.store.promises.forCall(id)) p.what: p.owedBy}, before);
    });
  });

  test('M13: a Person gone between two reads leaves no crash', () async {
    final h = Harness();
    final id = await h.ingest();
    h.m.db.execute('PRAGMA foreign_keys = OFF');
    h.m.db.execute('DELETE FROM person');
    h.m.db.execute('PRAGMA foreign_keys = ON');
    expect(h.store.calls.feed(), isEmpty);
    expect(h.store.calls.detail(id), isNull);
    expect(await h.pipeline.digestCall(id), isFalse);
    expect(await h.pipeline.embedCall(id), isFalse);
  });

  test('M14: erasing a Person cancels their Notes\' embedding and drops meta keyed by their Calls', () async {
    final h = Harness();
    final id = await h.ingest();
    final person = h.call(id).personId;
    h.store.notes.create(kind: 'general', body: 'Prefers matte grey', personId: person);
    h.m.setMeta(ProofClipRepository.clipPinKey(id), '1');
    h.m.setMeta(userSpeakersKey(id), '1');
    await h.lifecycle.deletePerson(person);
    expect(h.count('job', "kind = 'embed_note' AND state IN ('queued','running')"), 0);
    expect(h.count('meta', "key LIKE 'proof_clip_pinned_call:%' OR key LIKE 'user_speaker_by_user:%'"), 0);
  });

  test('M14: deleting a Note cancels its queued embedding', () {
    final h = Harness();
    final note = h.store.notes.create(kind: 'general', body: 'x');
    h.store.notes.delete(note);
    expect(h.count('job', "kind = 'embed_note' AND state = 'queued'"), 0);
  });

  test('M6: the Sample never touches a real Person with a fixture number, and removal takes every Sample row', () async {
    final h = Harness();
    final real = h.store.people.ensureForNumber('+919820011111');
    h.m.db.execute("UPDATE person SET display_name = 'Asha' WHERE id = ?", [real]);
    await seedSampleMemory(h.m, llm: FakeLlmClient(), embeddings: FakeEmbeddingApi(), store: h.store);
    expect(h.store.people.byId(real)!.displayName, 'Asha');
    expect(h.count('call', 'person_id = $real'), 0);
    // A Sample Call left on a real Person, a queued Sample embedding, a file.
    final sample = h.m.db.select('SELECT id FROM call WHERE is_sample = 1 LIMIT 1').single['id'] as int;
    h.m.db.execute("UPDATE call SET person_id = ?, audio_path = '/vault/csa1_s.m4a' WHERE id = ?", [real, sample]);
    final samplePerson = h.m.db.select('SELECT id FROM person WHERE is_sample = 1 LIMIT 1').single['id'] as int;
    h.store.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': samplePerson});
    final removed = await removeSampleMemory(h.store, files: h.files, widget: h.widget);
    expect(removed, greaterThan(0));
    expect(h.count('call', 'is_sample = 1'), 0);
    expect(h.count('job', "kind = 'embed_person' AND state = 'queued'"), 0);
    expect(h.files.deleted, contains('/vault/csa1_s.m4a'));
    expect(h.widget.refreshes, isNotEmpty);
  });

  test('L3: OTP, UPI and KYC survive the cap; Sample and unproven names are not taught', () {
    final h = Harness();
    h.m.db.execute("INSERT INTO person(display_name, is_sample, updated_at) VALUES ('Samplename', 1, 0)");
    h.m.db.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES ('Guessname', 'inferred', 0)");
    final terms = buildKeyterms(h.m, UserProfile(businessTerms: [for (var i = 0; i < 60; i++) 'term$i']));
    expect(terms.take(3), ['OTP', 'UPI', 'KYC']);
    expect(terms, isNot(contains('Samplename')));
    expect(terms, isNot(contains('Guessname')));
  });

  test('L4: a Note is found by its title', () {
    final h = Harness();
    h.store.notes.create(kind: 'general', title: 'Tile rates', body: '42 per sq ft');
    expect(h.m.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'tile'"), hasLength(1));
  });

  test('L5: a fenced draft is read; a wrongly typed recap is a validation error', () {
    expect(parseDraftLines('```json\n{"summary_en": ["Ramesh, tiles."]}\n```'), ['Ramesh, tiles.']);
    final input = DigestInput(
      callStartMs: 0,
      direction: CallDirection.incoming,
      turns: const [DigestTurn(idx: 0, speakerId: 'unknown', startMs: 0, endMs: 1, text: 'x')],
      chunks: chunkTurns(const [ChunkTurn(idx: 0, startMs: 0, endMs: 1, text: 'x', speakerId: 'unknown')]),
    );
    final bad = {...standardDigest(), 'recap_draft': 5};
    expect(() => validateDigest(jsonEncode(bad), input), throwsA(isA<DigestInvalid>()));
    final schema = digestJsonSchema(['0', 'unknown']);
    final ids = ((schema['properties'] as Map)['user_speaker_id'] as Map)['enum'] as List;
    expect(ids.where((i) => i == 'unknown'), hasLength(1));
  });

  test('L9: a reprocess that finds no name drops the old guess; linking a contact adds its numbers', () {
    final h = Harness();
    final p = h.store.people.ensureForNumber(raju);
    h.m.db.execute("UPDATE person SET display_name = 'Raju', role = 'courier', role_source = 'inferred' WHERE id = ?", [p]);
    h.store.refresher.refresh(p);
    final row = h.store.people.byId(p)!;
    expect(row.displayName, isNull);
    expect(row.role, isNull);
    h.store.people.linkSavedContact(p, SavedContactInfo(lookupKey: 'lk:r', displayName: 'Raju', numbersE164: const [raju, '+919800000077']));
    expect(h.count('person_phone', "e164 = '+919800000077' AND person_id = $p"), 1);
  });

  test('L10: a blank query is not reported as offline', () async {
    final mdb = MemoryDatabase.inMemory();
    addTearDown(mdb.close);
    final search = CallSearch(db: mdb, index: BlobScanIndex(mdb), embeddings: FakeEmbeddingApi());
    expect((await search.search(const SearchRequest(query: '  '))).offline, isFalse);
    expect((await search.searchNotes('  ')).offline, isFalse);
  });

  test('M9: a full scan loads at most scanRowsMax vectors, the newest', () async {
    final mdb = MemoryDatabase.inMemory();
    addTearDown(mdb.close);
    final seed = AskSeed(mdb);
    final person = seed.person(name: 'R', embed: false);
    final q = Float32List(768)..[0] = 1;
    final ids = <int>[];
    for (var i = 0; i < 5; i++) {
      final c = seed.call(personId: person, startedAt: 1000 + i);
      mdb.db.execute(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
        'VALUES (?, ?, 0, 0, 0, 0, 1, ?, ?)',
        [c, person, 'p$i', vectorToBlob(q)],
      );
      ids.add(mdb.db.lastInsertRowId);
    }
    final idx = BlobScanIndex(mdb, scanRowsMax: 2);
    final hits = await idx.knn(VectorKind.passage, q, 5);
    expect(hits.map((h) => h.id).toSet(), ids.sublist(3).toSet());
  });

  test('L2: a job error keeps only the type and status, never the message', () async {
    final h = Harness();
    await h.hangUp();
    h.dialerFile();
    h.stt.failNext('create', ApiError(503, 'echo +919820011111 and a quote'));
    h.clock.advance(const Duration(seconds: 5));
    await h.pipeline.drain();
    h.clock.advance(minRecordingPollGap);
    await h.pipeline.drain();
    final errors = [for (final r in h.m.db.select('SELECT last_error FROM job WHERE last_error IS NOT NULL')) r['last_error']];
    expect(errors, ['ApiError 503']);
  });

  test('UI M3: the widget never shows a guessed name as fact, nor "Unsaved number"', () async {
    final h = Harness();
    final guess = h.store.people.ensureForNumber(raju);
    h.m.db.execute("UPDATE person SET display_name = 'Raju' WHERE id = ?", [guess]);
    final proven = h.store.people.ensureForNumber('+919800000055');
    h.m.db.execute("UPDATE person SET display_name = 'Sunil', name_evidence = 'self_intro' WHERE id = ?", [proven]);
    final saved = h.store.people.ensureForNumber(ramesh, contact: rameshContact);
    for (final (i, p) in [guess, proven, saved].indexed) {
      final call = h.store.calls.insertCall(personId: p, sourceKey: 'k$i', e164: '+9198000000$i$i', direction: CallDirection.incoming, startedAtMs: h.now);
      h.m.db.execute(
        "INSERT INTO promise(call_id, person_id, owed_by, what, due_at, confidence, extraction_key) VALUES (?, ?, 'other', 'Pay', ?, 0.9, ?)",
        [call, p, h.now + i, 'x$i'],
      );
    }
    expect(h.store.promises.nextThree(), [
      'Unsaved person owes you: Pay, ${formatDay(h.now)}',
      'Probably: Sunil owes you: Pay, ${formatDay(h.now + 1)}',
      'Ramesh Tiles owes you: Pay, ${formatDay(h.now + 2)}',
    ]);
  });

  test('H11: a Sample Call that is digested again posts no notification', () async {
    final h = Harness();
    final id = await h.ingest();
    expect(h.notifier.shown, isNotEmpty, reason: 'a real call notifies');
    h.notifier.shown.clear();
    h.m.db.execute('UPDATE call SET is_sample = 1 WHERE id = ?', [id]);
    h.llm.enqueueJson(standardDigest());
    h.pipeline.reprocess(id);
    await h.runUntilIdle();
    expect(h.call(id).ingestState, IngestState.indexed);
    expect(h.notifier.shown, isEmpty);
  });

  test('H2: a number added to a Private contact erases the Memory already under it', () async {
    final h = Harness();
    final id = await h.ingest(e164: raju);
    final person = h.call(id).personId;
    h.store.gate.addContact(SavedContactInfo(lookupKey: 'lk:asha', displayName: 'Asha', numbersE164: const ['+919800000066']));
    final contacts = FakeContactsSource([
      SavedContactInfo(lookupKey: 'lk:asha', displayName: 'Asha', numbersE164: const ['+919800000066', raju]),
      rameshContact,
    ]);
    final r = await h.lifecycle.resyncPrivateContacts(contacts);
    expect(r.erasedPersonIds, [person]);
    expect(r.erasedCallIds, [id]);
    expect(h.store.people.byId(person), isNull);
    expect(h.count('call'), 0);
    expect(h.gate.isPrivate(raju), isTrue);
    // A later call from that number is refused at the gate.
    expect(await h.hangUp(e164: raju), isNull);
    expect((await h.lifecycle.resyncPrivateContacts(contacts)).erasedPersonIds, isEmpty, reason: 'nothing left to erase');
  });
}
