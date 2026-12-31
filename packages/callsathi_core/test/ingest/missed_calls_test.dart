import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/testing/memory_fakes.dart';
import 'package:test/test.dart';

import 'harness.dart';

class _ThrowingCallLog implements CallLogSource {
  @override
  Future<List<CallLogEntry>> entriesSince(int watermarkMs) async => throw StateError('READ_CALL_LOG denied');
}

/// Returns whatever it holds, ignoring the watermark (an OEM that misbehaves).
class _UnorderedCallLog implements CallLogSource {
  _UnorderedCallLog(this.entries);
  final List<CallLogEntry> entries;
  @override
  Future<List<CallLogEntry>> entriesSince(int watermarkMs) async => entries;
}

class _DeletingContacts extends FakeContactsSource {
  _DeletingContacts(this.h);
  final Harness h;

  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async {
    await h.lifecycle.deletePerson(h.store.people.byNumber(e164)!.id);
    return null;
  }
}

void main() {
  late Harness h;
  late FakeCallLogSource log;
  late MissedCallIngestor ingestor;

  setUp(() {
    h = Harness();
    log = FakeCallLogSource();
    ingestor = MissedCallIngestor(store: h.store, callLog: log, contacts: FakeContactsSource([rameshContact]), pipeline: h.pipeline);
  });

  CallLogEntry entry(String e164, int startedAt, {int durationS = 0, CallDirection direction = CallDirection.missed}) =>
      CallLogEntry(e164: e164, direction: direction, startedAtMs: startedAt, durationS: durationS);

  test('missed calls become metadata-only Calls; the Saved contact name is used', () async {
    final t = h.now - 3600000;
    log.entries.addAll([entry(raju, t), entry(ramesh, t + 1000, durationS: 5, direction: CallDirection.incoming)]);
    final ids = await ingestor.run();
    expect(ids, hasLength(2));
    expect(h.call(ids.first).direction, CallDirection.missed);
    expect(h.call(ids.first).ingestState, IngestState.metadataOnly);
    expect(h.call(ids.first).sourceKey, 'log:$raju:$t');
    expect(h.store.people.byNumber(ramesh)!.displayName, 'Ramesh Tiles');
    expect(h.count('job'), 0);

    // A second run reads the overlap again but adds nothing.
    expect(await ingestor.run(), isEmpty);
    expect(ingestor.lastRun[CallLogOutcome.duplicate], 2);
    expect(h.count('call'), 2);
  });

  test('an answered call from the log gets one catch-up recording search', () async {
    final t = h.now - 600000;
    log.entries.add(entry(ramesh, t, durationS: 60, direction: CallDirection.incoming));
    final id = (await ingestor.run()).single;
    h.dialerFile(createdAt: t + 61000);
    h.llm.enqueueJson(standardDigest());
    await h.runUntilIdle();
    expect(h.call(id).ingestState, IngestState.indexed);
    expect(h.call(id).audioSource, AudioSource.dialer);
  });

  test('a discovery enqueue failure rolls back the catch-up Call and watermark', () async {
    log.entries.add(entry(ramesh, h.now - 60000, durationS: 60, direction: CallDirection.incoming));
    h.m.db.execute("CREATE TRIGGER interrupt BEFORE INSERT ON job WHEN NEW.kind = 'find_recording' "
        "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    await expectLater(ingestor.run(), throwsA(isA<Exception>()));
    expect(ingestor.watermark, 0);
    expect(h.count('call'), 0);
    expect(h.count('person'), 0);
    h.m.db.execute('DROP TRIGGER interrupt');
    expect(await ingestor.run(), hasLength(1));
    expect(h.store.jobs.due().single.kind, JobKind.findRecording);
  });

  test('repairs stranded Calls outside the overlap exactly once and skips live provisional Calls', () async {
    final start = h.now - const Duration(days: 2).inMilliseconds;
    log.entries.add(entry(ramesh, start, durationS: 60, direction: CallDirection.incoming));
    final id = (await ingestor.run()).single;
    h.store.jobs.cancelForCall(id);
    h.store.calls.insertProvisionalCall(
        e164: raju, direction: CallDirection.incoming, startedAtMs: h.now, sessionToken: 'open');
    ingestor.advanceWatermark(h.now);
    expect(await ingestor.run(), isEmpty);
    final job = h.store.jobs.due().single;
    expect(job.callId, id);
    expect(job.payload['rev'], h.call(id).ingestRev);
    expect(job.payload['catch_up'], isTrue);
    h.store.jobs.claim(job.id);
    expect(await ingestor.run(), isEmpty);
    expect(h.count('job', "state IN ('queued','running')"), 1);
  });

  test('a deletion during contact lookup excludes the entry at commit time', () async {
    h.store.people.ensureForNumber(ramesh);
    final start = h.now - 60000;
    log.entries.add(entry(ramesh, start, durationS: 60, direction: CallDirection.incoming));
    final scan = MissedCallIngestor(store: h.store, callLog: log, contacts: _DeletingContacts(h), pipeline: h.pipeline);
    expect(await scan.run(), isEmpty);
    expect(scan.watermark, start);
    expect(scan.lastRun[CallLogOutcome.excluded], 1);
    expect(h.count('person'), 0);
    expect(h.count('call'), 0);
    expect(h.count('job'), 0);
  });

  test('Private gate: a Private number leaves no rows, and the watermark still moves', () async {
    h.gate.addNumbers([raju]);
    final t = h.now - 3600000;
    log.entries.addAll([entry(raju, t), entry('098123 45678', t + 5000, durationS: 40, direction: CallDirection.incoming)]);
    expect(await ingestor.run(), isEmpty);
    expect(h.count('call'), 0);
    expect(h.count('person'), 0);
    expect(h.count('job'), 0);
    expect(ingestor.watermark, t + 5000);
    expect(ingestor.lastRun[CallLogOutcome.excluded], 2);
  });

  test('Private gate: a contact sharing one number with a Private contact is kept on their other number', () async {
    const momMobile = '+919800000011';
    const shopLandline = '+912226000022';
    const shopMobile = '+919800000033';
    const momNew = '+919800000044';
    const mom = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [momMobile, shopLandline, momNew]);
    const shop = SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: [shopLandline, shopMobile]);
    h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [momMobile, shopLandline]));
    h.store.people.ensureForNumber(shopMobile, contact: shop);
    final scan = MissedCallIngestor(
      store: h.store,
      callLog: log,
      contacts: FakeContactsSource([mom, shop]),
      pipeline: h.pipeline,
    );
    final t = h.now - 3600000;
    log.entries.addAll([
      entry(shopLandline, t, durationS: 20, direction: CallDirection.incoming),
      entry(shopMobile, t + 1000, durationS: 20, direction: CallDirection.incoming),
      entry(momNew, t + 2000, durationS: 20, direction: CallDirection.incoming),
    ]);
    final ids = await scan.run();
    expect(ids, hasLength(1));
    expect(h.call(ids.single).e164, shopMobile);
    expect(h.gate.isPrivate(shopMobile), isFalse, reason: 'non-Private contact number must not be added to the gate');
    expect(h.gate.isPrivate(shopLandline), isTrue);
    expect(h.gate.isPrivate(momNew), isTrue, reason: 'new number on a Private contact is gated');
  });

  test('Private gate: a contact with a Private number who is not in Memory is left out, and nothing is added to the gate', () async {
    const savedLater = SavedContactInfo(lookupKey: 'lk:later', displayName: 'Later', numbersE164: [ramesh, '+919800000044']);
    const renamed = SavedContactInfo(lookupKey: 'lk:renamed', displayName: 'Renamed', numbersE164: [raju, '+919800000055']);
    h.gate.addNumbers([ramesh]);
    h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:before', displayName: 'Before', numbersE164: [raju]));
    final scan = MissedCallIngestor(
      store: h.store,
      callLog: log,
      contacts: FakeContactsSource([savedLater, renamed]),
      pipeline: h.pipeline,
    );
    log.entries.addAll([entry('+919800000044', h.now - 60000), entry('+919800000055', h.now - 50000)]);
    expect(await scan.run(), isEmpty);
    expect((h.count('call'), h.count('person'), h.count('private_number')), (0, 0, 2));
  });

  group('watermark', () {
    test('never moves backward', () async {
      final t = h.now - 3600000;
      log.entries.add(entry(raju, t));
      await ingestor.run();
      expect(ingestor.watermark, t);
      ingestor.advanceWatermark(t - 1000);
      expect(ingestor.watermark, t);

      final odd = MissedCallIngestor(
        store: h.store,
        callLog: _UnorderedCallLog([entry(ramesh, t - 86400000), entry(raju, t - 7200000)]),
        contacts: FakeContactsSource(),
      );
      await odd.run();
      expect(odd.watermark, t);
    });

    test('reads from the watermark minus the overlap', () async {
      final t = h.now - 3600000;
      log.entries.add(entry(raju, t));
      await ingestor.run();
      await ingestor.run();
      expect(log.asked, [0, t - const Duration(minutes: 5).inMilliseconds]);
    });

    test('a failing call log leaves the watermark where it was', () async {
      final t = h.now - 3600000;
      log.entries.add(entry(raju, t));
      await ingestor.run();
      final broken = MissedCallIngestor(store: h.store, callLog: _ThrowingCallLog(), contacts: FakeContactsSource());
      await expectLater(broken.run(), throwsStateError);
      expect(broken.watermark, t);
    });
  });

  group('reconciliation with live Calls', () {
    test('a provisional live Call is canonicalised to the log key, not duplicated', () async {
      final start = h.now - 120000;
      final id = h.store.calls.insertProvisionalCall(
          e164: ramesh, direction: CallDirection.incoming, startedAtMs: start, sessionToken: 'tok-1', contact: rameshContact)!;
      expect(h.call(id).sourceKey, 'live:tok-1');
      expect(h.call(id).endedAt, isNull);

      // The log's start is 3 s later and the call lasted 62 s.
      log.entries.add(entry(ramesh, start + 3000, durationS: 62, direction: CallDirection.incoming));
      expect(await ingestor.run(), isEmpty);
      expect(ingestor.lastRun[CallLogOutcome.reconciled], 1);
      final c = h.call(id);
      expect(c.sourceKey, 'log:$ramesh:${start + 3000}');
      expect(c.durationS, 62);
      expect(c.endedAt, start + 3000 + 62000);
      expect(h.count('call'), 1);

      // A re-scan sees the canonical key.
      await ingestor.run();
      expect(h.count('call'), 1);
    });

    test('a finalised live Call matches by overlapping interval; a back-to-back Call stays separate', () async {
      final start = h.now - 600000;
      final first = h.store.calls.insertProvisionalCall(
          e164: ramesh, direction: CallDirection.outgoing, startedAtMs: start, sessionToken: 'a')!;
      expect(
        h.store.calls.finalizeLiveCall(
            first,
            LiveCallRecord(
              e164: ramesh,
              direction: CallDirection.outgoing,
              startedAtMs: start,
              endedAtMs: start + 60000,
              answered: true,
              trust: const TrustState(level: TrustLevel.looksReal),
              trustEvents: const [TrustEventInput(tMs: 1, kind: 'level', value: 'looks_real')],
            )),
        isTrue,
      );
      expect(h.call(first).trustLevel, TrustLevel.looksReal);
      expect(h.store.trustEvents.forCall(first), hasLength(1));

      log.entries.addAll([
        entry(ramesh, start + 1000, durationS: 59, direction: CallDirection.outgoing),
        entry(ramesh, start + 120000, durationS: 30, direction: CallDirection.outgoing), // two minutes later
      ]);
      final inserted = await ingestor.run();
      expect(inserted, hasLength(1));
      expect(h.call(first).sourceKey, 'log:$ramesh:${start + 1000}');
      expect(h.call(inserted.single).startedAt, start + 120000);
      expect(h.count('call'), 2);
    });

    test('direction must be compatible: an incoming log entry never matches an outgoing live Call', () async {
      final start = h.now - 600000;
      h.store.calls.insertProvisionalCall(e164: ramesh, direction: CallDirection.outgoing, startedAtMs: start, sessionToken: 'x');
      log.entries.add(entry(ramesh, start + 1000, durationS: 0, direction: CallDirection.missed));
      expect(await ingestor.run(), hasLength(1));
      expect(h.count('call'), 2);
    });

    test('two live Calls that both fit are ambiguous: nothing is inserted or rewritten', () async {
      final start = h.now - 600000;
      final a = h.store.calls.insertProvisionalCall(
          e164: ramesh, direction: CallDirection.incoming, startedAtMs: start, sessionToken: 'a')!;
      final b = h.store.calls.insertProvisionalCall(
          e164: ramesh, direction: CallDirection.incoming, startedAtMs: start + 2000, sessionToken: 'b')!;
      log.entries.add(entry(ramesh, start + 1000, durationS: 30, direction: CallDirection.incoming));
      expect(await ingestor.run(), isEmpty);
      expect(ingestor.lastRun[CallLogOutcome.ambiguous], 1);
      expect(h.count('call'), 2);
      expect(h.call(a).sourceKey, 'live:a');
      expect(h.call(b).sourceKey, 'live:b');
    });
  });

  group('deletion cutoff', () {
    test('an overlap re-scan never re-imports a deleted Person\'s old Calls; new Calls still come in', () async {
      final t = h.now - 60000;
      log.entries.add(entry(raju, t, durationS: 0));
      final id = (await ingestor.run()).single;
      final personId = h.call(id).personId;

      await h.lifecycle.deletePerson(personId);
      expect(h.count('call'), 0);
      expect(h.m.db.select("SELECT value FROM meta WHERE key LIKE 'deleted_before:%'"), hasLength(1));
      expect(h.m.db.select("SELECT 1 FROM meta WHERE value LIKE '%9812345678%' OR key LIKE '%9812345678%'"), isEmpty);

      expect(await ingestor.run(), isEmpty); // the overlap reads t again
      expect(h.count('call'), 0);
      expect(h.count('person'), 0);

      h.clock.advance(const Duration(minutes: 1));
      log.entries.add(entry(raju, h.now, durationS: 0));
      expect(await ingestor.run(), hasLength(1));
      expect(h.count('person'), 1);
    });

    test('covers a number they called from that is saved as someone else now', () async {
      const before = SavedContactInfo(lookupKey: 'lk:before', displayName: 'Before', numbersE164: [ramesh, raju]);
      const now = SavedContactInfo(lookupKey: 'lk:now', displayName: 'Now', numbersE164: [ramesh]);
      final contacts = FakeContactsSource([before]);
      final scan = MissedCallIngestor(store: h.store, callLog: log, contacts: contacts, pipeline: h.pipeline);
      log.entries.add(entry(ramesh, h.now - 60000, durationS: 0));
      final person = h.call((await scan.run()).single).personId;
      contacts.contacts
        ..clear()
        ..add(now);
      expect(h.store.people.ensureForNumber(ramesh, contact: now), isNot(person));
      await h.lifecycle.deletePerson(person);
      expect(await scan.run(), isEmpty);
    });
  });
}
