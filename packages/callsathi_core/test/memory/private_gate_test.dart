import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../ingest/harness.dart';

void main() {
  test('the HMAC is keyed hex SHA-256 of the normalised number; no number is stored', () async {
    final h = Harness();
    expect(h.gate.hmacOf(raju), hasLength(64));
    expect(h.gate.hmacOf('098123 45678'), h.gate.hmacOf(raju));
    final other = PrivateGate.withKey(h.m, Uint8List(32));
    expect(other.hmacOf(raju), isNot(h.gate.hmacOf(raju)));

    final opened = await PrivateGate.open(h.m, FakeSecretStore());
    expect(opened.hmacOf(raju), h.gate.hmacOf(raju)); // same key as the harness

    h.gate.addNumbers([raju]);
    final stored = h.m.db.select('SELECT hmac FROM private_number').single['hmac'] as String;
    expect(stored, isNot(contains('9812345678')));
    expect(h.gate.isPrivate('+91 98123 45678'), isTrue);
    h.gate.removeNumbers([raju]);
    expect(h.gate.isPrivate(raju), isFalse);
  });

  test('live: a Private person gets no row, no job, nothing; the temp WAV is deleted', () async {
    final h = Harness();
    h.gate.addNumbers([raju]);
    final id = await h.hangUp(e164: raju, durationS: 60, speakerOnS: 60, tempWav: '/tmp/private.wav');
    expect(id, isNull);
    expect(h.store.calls.insertProvisionalCall(
        e164: raju, direction: CallDirection.incoming, startedAtMs: h.now, sessionToken: 't'), isNull);
    await h.runUntilIdle();
    for (final table in ['call', 'person', 'person_phone', 'job', 'turn', 'passage', 'passage_fts', 'person_fts', 'trust_event']) {
      expect(h.count(table), 0, reason: table);
    }
    expect(h.files.deleted, ['/tmp/private.wav']);
    expect(h.stt.created, isEmpty);
    expect(h.llm.requests, isEmpty);
  });

  test('missed: Private call-log entries leave no rows', () async {
    final h = Harness();
    h.gate.addContact(SavedContactInfo(lookupKey: 'lk:doc', displayName: 'Doctor', numbersE164: const [raju]));
    final ingestor = MissedCallIngestor(
      store: h.store,
      callLog: FakeCallLogSource([
        CallLogEntry(e164: raju, direction: CallDirection.incoming, startedAtMs: h.now - 50000, durationS: 40),
        CallLogEntry(e164: raju, direction: CallDirection.missed, startedAtMs: h.now - 10000, durationS: 0),
      ]),
      contacts: FakeContactsSource(),
      pipeline: h.pipeline,
    );
    expect(await ingestor.run(), isEmpty);
    expect(h.count('call'), 0);
    expect(h.count('person'), 0);
    expect(h.count('job'), 0);
  });

  test('a new number added to a Private Saved contact is gated after a re-sync', () async {
    final h = Harness();
    const second = '+919812300000';
    h.gate.addContact(SavedContactInfo(lookupKey: 'lk:doc', displayName: 'Doctor', numbersE164: const [raju]));
    expect(h.gate.isPrivate(second), isFalse);
    final contacts = FakeContactsSource([
      SavedContactInfo(lookupKey: 'lk:doc', displayName: 'Doctor', numbersE164: const [raju, second]),
      rameshContact,
    ]);
    expect(await h.gate.resyncContacts(contacts), 1);
    expect(h.gate.isPrivate(second), isTrue);
    expect(h.gate.isPrivate(ramesh), isFalse);
    expect(h.gate.isPrivateContact('lk:doc'), isTrue);

    h.gate.removeContact(contacts.contacts.first);
    expect(h.gate.isPrivate(raju), isFalse);
    expect(h.gate.isPrivate(second), isFalse);
    expect(h.gate.isPrivateContact('lk:doc'), isFalse);
  });

  test('unticking a Saved contact removes its chat-key and old-number gate entries unless another Private contact owns them', () async {
    final h = Harness();
    const oldNum = '+919800001111';
    const currentNum = '+919800002222';
    const sharedNum = '+919800003333';
    const contactA = SavedContactInfo(lookupKey: 'lk:a', displayName: 'Person A', numbersE164: [currentNum, sharedNum]);
    const contactB = SavedContactInfo(lookupKey: 'lk:b', displayName: 'Person B', numbersE164: [sharedNum]);
    final personId = h.store.people.ensureForNumber(oldNum, contact: contactA);
    h.m.db.execute(
      "INSERT INTO chat_person(kind, account_id, external_id, display_name, person_id, state, updated_at) "
      "VALUES ('slack', 'T1', 'U1', 'Person A', ?, 'linked', 0)",
      [personId],
    );

    h.gate.addContact(contactB);
    h.gate.addContact(contactA);
    await h.lifecycle.markPrivate(personId);
    final slackKey = chatUserKey('slack', 'T1', 'U1');
    expect(h.gate.isPrivate(slackKey), isTrue);
    expect(h.gate.isPrivate(oldNum), isTrue);
    expect(h.gate.isPrivate(currentNum), isTrue);
    expect(h.gate.isPrivate(sharedNum), isTrue);

    // Unticking A with only its current phone list still clears the Slack key and old number,
    // while keeping the number shared with B.
    h.gate.removeContact(const SavedContactInfo(lookupKey: 'lk:a', displayName: 'Person A', numbersE164: [currentNum]));
    expect(h.gate.isPrivateContact('lk:a'), isFalse);
    expect(h.gate.isPrivate(slackKey), isFalse);
    expect(h.gate.isPrivate(oldNum), isFalse);
    expect(h.gate.isPrivate(currentNum), isFalse);
    expect(h.gate.isPrivate(sharedNum), isTrue, reason: 'still owned by Private contact B');

    // Removing a deleted contact (empty numbersE164) also clears its recorded numbers.
    h.gate.removeContact(const SavedContactInfo(lookupKey: 'lk:b', displayName: '', numbersE164: []));
    expect(h.gate.isPrivateContact('lk:b'), isFalse);
    expect(h.gate.isPrivate(sharedNum), isFalse);
  });

  test('renaming a Private contact remaps its lookup key on resync without marking a non-Private Memory contact Private', () async {
    final h = Harness();
    const momNum = '+919800004444';
    const momNewNum = '+919800005555';
    const sharedNum = '+912226004444';
    const shopNum = '+919800006666';
    const shop = SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: [sharedNum, shopNum]);
    h.store.people.ensureForNumber(sharedNum, contact: shop);

    h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:old-mom', displayName: 'Mom', numbersE164: [momNum, sharedNum]));
    // Renamed on phone: lookup key changed to lk:new-mummy and a new number was added.
    final contacts = FakeContactsSource(const [
      SavedContactInfo(lookupKey: 'lk:new-mummy', displayName: 'Mummy', numbersE164: [momNum, momNewNum]),
      shop,
    ]);
    final r = await h.gate.resyncContactNumbers(contacts);
    expect(r.added, 1);
    expect(h.gate.isPrivateContact('lk:old-mom'), isFalse);
    expect(h.gate.isPrivateContact('lk:new-mummy'), isTrue);
    expect(h.gate.isPrivate(momNewNum), isTrue);
    expect(h.gate.isPrivateContact('lk:shop'), isFalse, reason: 'Shop is in Memory and only shares a number');
    expect(h.gate.isPrivate(shopNum), isFalse);
  });

  test('the Caller brief is never built for a Private number (the gate runs first)', () async {
    final h = Harness();
    await h.ingest(e164: raju);
    expect(briefForNumber(h.m, raju).kind, isNot(BriefKind.newNumber));
    final personId = h.store.people.byNumber(raju)!.id;
    await h.lifecycle.markPrivate(personId);
    expect(h.gate.isPrivate(raju), isTrue);
    expect(briefForNumber(h.m, raju), same(CallerBrief.newNumber)); // nothing left to show
  });
}
