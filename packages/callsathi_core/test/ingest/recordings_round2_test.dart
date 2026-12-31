// Round 2 of the after-call review: recording matching (AC C1, N3, N4, N5)
// and the names on Ask source cards and the Caller brief (AC M12).
import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/memory/people.dart' show PersonRefresher;
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Runs [onTouch] when the search refreshes a file (a catch-up search) or
/// copies it: the moments another engine can attach the same file.
class _RacingRecordings extends FakeRecordingSource {
  _RacingRecordings(super.files);
  void Function()? onRefresh;
  void Function()? onCopy;

  @override
  Future<RecordingCandidate?> refresh(String uri) async {
    onRefresh?.call();
    return super.refresh(uri);
  }

  @override
  Future<String> copyToPrivate(String uri, {required String fileName}) async {
    final path = await super.copyToPrivate(uri, fileName: fileName);
    onCopy?.call();
    return path;
  }
}

AfterCallPipeline _pipeline(Harness h, RecordingSource recordings) => AfterCallPipeline(
  store: h.store,
  recordings: recordings,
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

/// Another Call that the file can be attached to.
Future<int> _otherCall(Harness h) async {
  final a = (await h.hangUp(e164: raju))!;
  h.store.jobs.cancelForCall(a);
  h.m.db.execute("UPDATE call SET ingest_state = 'metadata_only' WHERE id = ?", [a]);
  return a;
}

void main() {
  group('AC C1 (a) a file named for a contact', () {
    test('a lone file named for someone else goes to "Pick the recording", never attached', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile(name: 'Call recording Mom_201215_100116.m4a');
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.stt.uploads, isEmpty);
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
    });

    test("a lone file named for the Call's own contact, or for no one, is still attached", () async {
      for (final name in ['Call recording Ramesh Tiles_201215_100116.m4a', 'Call recording_201215_100116.m4a', 'Recording 2026-12-15 10-01-16.m4a']) {
        final h = Harness();
        final id = (await h.hangUp(contact: rameshContact))!;
        h.dialerFile(name: name);
        h.llm.enqueueJson(standardDigest());
        await h.runUntilIdle();
        expect(h.recordings.copied, hasLength(1), reason: name);
        expect(h.call(id).ingestState, IngestState.indexed, reason: name);
      }
    });

    test('the name words leave out dialer words, the extension and the Person\'s own name', () {
      expect(filenameNameWords('Call recording Mom_201215_100116.m4a'), ['mom']);
      expect(filenameNameWords('CallRecording_Incoming_15-Dec-2026.amr'), isEmpty);
      expect(filenameNameWords('Mehta_20261215.m4a', personName: 'Mehta ji'), isEmpty);
      expect(filenameNameWords('rec_a.m4a'), isEmpty);
    });

    test('a file named for another contact whose name contains the caller name is not attached', () async {
      final h = Harness();
      const ramContact = SavedContactInfo(lookupKey: 'ram', displayName: 'Ram', numbersE164: [ramesh]);
      final id = (await h.hangUp(contact: ramContact))!;
      h.dialerFile(name: 'Call recording Ramesh_201215_100116.m4a');
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);

      // The caller's name as one word of another contact's.
      final h1 = Harness();
      final id1 = (await h1.hangUp(contact: ramContact))!;
      h1.dialerFile(name: 'Call recording Ram Kumar_201215_100116.m4a');
      await h1.runUntilIdle();
      expect(h1.recordings.copied, isEmpty);
      expect(h1.call(id1).ingestState, IngestState.needsRecordingPick);

      // Nearest cases that must still attach: exact whole-word name, and joined multi-word name.
      for (final (contact, name) in [
        (ramContact, 'Call recording Ram_201215_100116.m4a'),
        (rameshContact, 'Call recording RameshTiles_201215_100116.m4a'),
        (rameshContact, 'Ramesh Tiles-201215.m4a'),
      ]) {
        final h2 = Harness();
        final id2 = (await h2.hangUp(contact: contact))!;
        h2.dialerFile(name: name);
        h2.llm.enqueueJson(standardDigest());
        await h2.runUntilIdle();
        expect(h2.recordings.copied, hasLength(1), reason: name);
        expect(h2.call(id2).ingestState, IngestState.indexed, reason: name);
      }
    });
  });

  group('AC C1 (b) a number joined to the date', () {
    const private = '+919812345678';
    for (final name in ['9812345678-20261215100116.m4a', '+91 98123 45678 2026-12-15 10-01-16.m4a']) {
      test('"$name" is read as the number, and a Private one is never attached or offered', () async {
        expect(filenamePhones(name), [private]);
        final h = Harness();
        h.gate.addNumbers([private]);
        final id = (await h.hangUp())!;
        h.dialerFile(name: name);
        await h.runUntilIdle();
        expect(h.recordings.copied, isEmpty);
        expect(h.stt.uploads, isEmpty);
        expect(h.call(id).ingestState, IngestState.metadataOnly);
        expect(await h.pipeline.candidatesForPick(id), isEmpty);
      });
    }

    test('a not-Private number joined to the date is someone else: "Pick the recording"', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.dialerFile(name: '9812345678-20261215100116.m4a');
      await h.runUntilIdle();
      expect(h.recordings.copied, isEmpty);
      expect(h.call(id).ingestState, IngestState.needsRecordingPick);
    });

    test('dates and times alone are still not numbers', () {
      expect(filenamePhones('Recording 2026-12-15 10-01-16.m4a'), isEmpty);
      expect(filenamePhones('20261215100116.m4a'), isEmpty);
      expect(filenamePhones('Call_+91 98123 45678_1.amr'), ['+919812345678']);
      expect(filenamePhones('+44 20 7946 0958.m4a'), ['+442079460958']);
    });

    test('the Private check reads every 10 digits in a row, across any separator', () {
      expect(filenamePhoneGuesses('x98123_45678_201215.m4a'), contains('+919812345678'));
    });

    test('a foreign number followed by a date is read as itself, gated when Private and attached for its caller', () async {
      for (final (num, name) in [
        ('+12025550100', '+1 202 555 0100 2026-12-15 10-01-16.m4a'),
        ('+12025550100', '+12025550100 2026-12-15 10-01-16.m4a'),
        ('+6591234567', '+6591234567 2026-12-15 10-01-16.m4a'),
      ]) {
        expect(filenamePhones(name), [num], reason: name);
        expect(filenamePhoneGuesses(name), contains(num), reason: name);
        expect(filenameNamesSomeoneElse(name, num), isFalse, reason: name);

        // Private foreign caller: never offered for a nearby call.
        final h = Harness();
        h.gate.addNumbers([num]);
        final other = (await h.hangUp())!;
        h.dialerFile(name: name);
        expect(await h.pipeline.candidatesForPick(other), isEmpty, reason: name);

        // Non-Private foreign caller: their own recording attaches on its own.
        final h2 = Harness();
        final own = (await h2.hangUp(e164: num))!;
        h2.dialerFile(name: name);
        h2.llm.enqueueJson(standardDigest());
        await h2.runUntilIdle();
        expect(h2.recordings.copied, hasLength(1), reason: name);
        expect(h2.call(own).ingestState, IngestState.indexed, reason: name);
      }
      // Nearest cases: a number whose own last 4 digits are 2026 still parses, and a 2-digit year date is guessed.
      expect(filenamePhones('+1 202 555 2026.m4a'), ['+12025552026']);
      expect(filenamePhoneGuesses('+65 9123 4567 26-12-15.m4a'), contains('+6591234567'));
    });
  });

  group('AC N3 and N4 a file another engine claims first', () {
    test('N3: claimed before the copy, a speaker call keeps its live capture', () async {
      final h = Harness();
      final rec = _RacingRecordings([]);
      final p = _pipeline(h, rec);
      final a = await _otherCall(h);
      final b = (await h.hangUp(speakerOnS: 30, tempWav: '/tmp/live_b.wav'))!;
      final file = RecordingCandidate(uri: 'content://media/x', displayName: 'Call_9820011111_rec.m4a', durationMs: 60000, sizeBytes: 480000, createdAtMs: h.now - 30000);
      rec.files.add(file);
      // A catch-up search refreshes the file after the usable check: the
      // other engine attaches it to A right then.
      h.store.jobs.cancelForCall(b);
      h.store.jobs.enqueue(JobKind.findRecording, callId: b, payload: {
        'rev': h.call(b).ingestRev,
        'catch_up': true,
        'temp_wav': '/tmp/live_b.wav',
        'speaker_on_s': 30,
      });
      rec.onRefresh = () => h.m.db.execute('UPDATE call SET recording_uri_hmac = ? WHERE id = ?', [p.recordingKey(file.uri), a]);
      await p.drain();
      expect(rec.copied, isEmpty);
      final call = h.call(b);
      expect(call.ingestState, IngestState.needsRecordingPick);
      expect(call.audioSource, AudioSource.liveCapture);
      expect(call.audioPath, '/tmp/live_b.wav');
      expect(h.files.deleted, isNot(contains('/tmp/live_b.wav')));
      h.llm.enqueueJson(standardDigest());
      expect(await p.skipPick(b), SkipPickResult.usingLiveCapture);
      for (var i = 0; i < 50 && h.call(b).ingestState != IngestState.indexed; i++) {
        final next = h.store.jobs.nextRunAt();
        if (next == null) break;
        if (next > h.now) h.clock.now = next;
        await p.drain();
      }
      expect(h.call(b).ingestState, IngestState.indexed, reason: 'the capture is turned into text');
    });

    test('N4: claimed during the copy, the search ends in "Pick the recording", not stuck waiting', () async {
      final h = Harness();
      final rec = _RacingRecordings([]);
      final p = _pipeline(h, rec);
      final a = await _otherCall(h);
      final b = (await h.hangUp(speakerOnS: 30, tempWav: '/tmp/live_b.wav'))!;
      final file = RecordingCandidate(uri: 'content://media/y', displayName: 'Call_9820011111_rec.m4a', durationMs: 60000, sizeBytes: 480000, createdAtMs: h.now + 1000);
      rec.files.add(file);
      rec.onCopy = () => h.m.db.execute('UPDATE call SET recording_uri_hmac = ? WHERE id = ?', [p.recordingKey(file.uri), a]);
      h.clock.advance(const Duration(seconds: 5));
      await p.drain();
      h.clock.advance(minRecordingPollGap);
      await p.drain();
      expect(rec.copied, hasLength(1), reason: 'the copy ran');
      final call = h.call(b);
      expect(call.ingestState, IngestState.needsRecordingPick);
      expect(call.audioSource, AudioSource.liveCapture, reason: 'N3: the capture is kept');
      expect(call.audioPath, '/tmp/live_b.wav');
      expect(h.files.deleted, contains(startsWith('/private/audio/call_$b')), reason: 'the lost copy is deleted');
      expect(h.count('job', "kind = 'find_recording' AND state IN ('queued','running')"), 0);
    });
  });

  group('AC N5 what a pick or a skip did', () {
    test('skipPick reports what it did, and a second tap changes nothing', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.store.jobs.cancelForCall(id);
      h.m.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [id]);
      expect(await h.pipeline.skipPick(id), SkipPickResult.detailsOnly);
      expect(h.call(id).ingestState, IngestState.metadataOnly);
      expect(await h.pipeline.skipPick(id), SkipPickResult.unchanged);
    });

    test('with waitForQueue false the choice is saved before the queue runs', () async {
      final h = Harness();
      final id = (await h.hangUp())!;
      h.store.jobs.cancelForCall(id);
      h.m.db.execute(
        "UPDATE call SET ingest_state = 'needs_pick', audio_path = '/a.wav', audio_source = 'live_capture' WHERE id = ?",
        [id],
      );
      h.llm.enqueueJson(standardDigest());
      expect(await h.pipeline.skipPick(id, waitForQueue: false), SkipPickResult.usingLiveCapture);
      expect(h.call(id).ingestState, IngestState.transcribing, reason: 'returned before the drain ran the job');
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('a file picked by hand that is another Call\'s recording is refused', () async {
      final h = Harness();
      const sons = SavedContactInfo(lookupKey: 'sons', displayName: 'Ramesh & Sons', numbersE164: [ramesh]);
      final a = (await h.hangUp(contact: sons))!;
      final file = h.dialerFile(name: 'Ramesh & Sons_20261215.m4a');
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      expect(h.call(a).audioPath, isNotNull);

      final b = (await h.hangUp(e164: raju))!;
      h.store.jobs.cancelForCall(b);
      h.m.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [b]);
      var picks = 0; // every pick is a new copy
      RecordingCandidate picked(String name, int size) => RecordingCandidate(
        uri: 'file:/cache/file_picker/${++picks}/$name', displayName: name, durationMs: 0, sizeBytes: size, createdAtMs: h.now);
      for (final name in [file.displayName, 'Ramesh___Sons_20261215.m4a']) {
        expect(await h.pipeline.pickRecording(b, picked(name, file.sizeBytes)), isFalse, reason: name);
      }
      expect(h.call(b).audioPath, isNull);
      expect(h.call(b).ingestState, IngestState.needsRecordingPick);
      expect(h.recordings.copied, hasLength(1));
      expect(h.m.getMeta(recordingFileKey(a)), isNot(contains('Ramesh')), reason: 'a hash, never the name');

      // Another file, or the same Call again, is taken.
      expect(await h.pipeline.pickRecording(a, picked(file.displayName, file.sizeBytes), waitForQueue: false), isTrue);
      h.llm.enqueueJson(standardDigest());
      expect(await h.pipeline.pickRecording(b, picked(file.displayName, file.sizeBytes + 1), waitForQueue: false), isTrue);
      await h.runUntilIdle();

      // Once the first Call is erased, its file is free again.
      await h.lifecycle.deletePerson(h.call(a).personId);
      expect(await h.pipeline.pickRecording(b, picked(file.displayName, file.sizeBytes), waitForQueue: false), isTrue);
    });

    test('a file picked by hand for one Call is not attached to the next by the search', () async {
      final h = Harness();
      final a = (await h.hangUp())!;
      h.store.jobs.cancelForCall(a);
      final file = h.dialerFile(name: 'rec_0007.m4a');
      expect(
        await h.pipeline.pickRecording(
          a,
          RecordingCandidate(uri: 'file:/cache/file_picker/1/rec_0007.m4a', displayName: file.displayName, durationMs: 0,
              sizeBytes: file.sizeBytes, createdAtMs: h.now),
          waitForQueue: false,
        ),
        isTrue,
      );
      final b = (await h.hangUp(e164: raju))!;
      expect(await h.pipeline.candidatesForPick(b), isEmpty);
    });

    test('pickRecording reports a refused file', () async {
      final h = Harness();
      final a = await _otherCall(h);
      final file = h.dialerFile(name: 'rec_0003.m4a');
      h.m.db.execute('UPDATE call SET recording_uri_hmac = ? WHERE id = ?', [h.pipeline.recordingKey(file.uri), a]);
      final b = (await h.hangUp())!;
      h.store.jobs.cancelForCall(b);
      h.m.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [b]);
      expect(await h.pipeline.pickRecording(b, file, waitForQueue: false), isFalse);
      expect(h.call(b).ingestState, IngestState.needsRecordingPick);
    });
  });

  group('AC M12 names and Promises shown as fact', () {
    test('(a) the Caller brief leaves out a Promise that waits for review', () async {
      final h = Harness();
      final person = h.store.people.ensureForNumber(ramesh, contact: rameshContact);
      final call = h.store.calls.insertCall(personId: person, sourceKey: 'k', e164: ramesh, direction: CallDirection.incoming, startedAtMs: h.now);
      for (final (what, confidence, review, confirmed) in [
        ('Firm one', 0.9, 0, 0),
        ('Waits for review', 0.9, 1, 0),
        ('Confirmed by the User', 0.4, 0, 1),
      ]) {
        h.m.db.execute(
          'INSERT INTO promise(call_id, person_id, owed_by, what, confidence, needs_review, user_confirmed, extraction_key) '
          "VALUES (?, ?, 'user', ?, ?, ?, ?, ?)",
          [call, person, what, confidence, review, confirmed, what],
        );
      }
      final refresher = PersonRefresher(h.m, h.clock);
      final brief = refresher.buildBrief(refresher.load(person)!);
      expect(brief.youOwe, unorderedEquals(['Firm one', 'Confirmed by the User']));
    });

    test('(b) Ask source cards show an unproven name never, a proven guess as "Probably: Raju"', () async {
      final h = Harness();
      final id = await h.ingest();
      final person = h.call(id).personId;
      final search = CallSearch(db: h.m, index: BlobScanIndex(h.m), embeddings: h.embeddings);
      final passages = [for (final r in h.m.db.select('SELECT id FROM passage WHERE call_id = ?', [id])) r['id'] as int];
      expect(passages, isNotEmpty);
      ({String passage, String card}) shown() =>
          (passage: search.loadPassages(passages).first.personName, card: search.loadPeople([person]).single.name);

      h.m.db.execute(
        "UPDATE person SET display_name = 'Raju', name_source = 'inferred', name_evidence = NULL, contact_lookup_key = NULL WHERE id = ?",
        [person],
      );
      expect(shown().passage, isNot(contains('Raju')));
      expect(shown().card, isNot(contains('Raju')));

      h.m.db.execute("UPDATE person SET name_evidence = 'self_intro' WHERE id = ?", [person]);
      expect(shown(), (passage: 'Probably: Raju', card: 'Probably: Raju'));

      h.m.db.execute("UPDATE person SET name_source = 'user' WHERE id = ?", [person]);
      expect(shown(), (passage: 'Raju', card: 'Raju'));
    });
  });
}
