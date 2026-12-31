// The Private resync on app open and resume (after-call re-check N1, N2;
// UI re-check N3, N6, N7; after-call M14's call ids).
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show privatePersonCandidates;
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../ingest/harness.dart';

const _mom = '+919800000011';
const _shopLandline = '+912226000022'; // Y: later added to Mom's contact too
const _shopMobile = '+919800000033'; // Z: only the shop's

/// Counts how often the contacts list is read.
class _CountingContacts extends FakeContactsSource {
  _CountingContacts();
  var reads = 0;
  @override
  Future<List<SavedContactInfo>> all() {
    reads++;
    return super.all();
  }
}

void main() {
  int count(Harness h, String sql) => h.m.db.select(sql).first.values.first as int;

  test('AC N1: a Saved contact who shares one number with a Private contact is kept, and only that number is gated',
      () async {
    final h = Harness();
    const momBefore = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]);
    const shop = SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: [_shopLandline, _shopMobile]);
    h.gate.addContact(momBefore);
    final onY = await h.ingest(e164: _shopLandline, contact: shop);
    final onZ = await h.ingest(e164: _shopMobile, contact: shop);
    final person = h.call(onY).personId;
    expect(h.call(onZ).personId, person);
    expect(h.store.people.phones(person), unorderedEquals([_shopLandline, _shopMobile]));

    // The User adds the shop landline to Mom's contact.
    final contacts = FakeContactsSource([
      const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom, _shopLandline]),
      shop,
    ]);
    final r = await h.lifecycle.resyncPrivateContacts(contacts);

    expect(r.erasedPersonIds, isEmpty, reason: 'nobody the User did not make Private is erased');
    expect(r.erasedCallIds, isEmpty);
    expect(r.added, 1);
    expect(h.store.people.byId(person), isNotNull);
    expect(count(h, 'SELECT count(*) FROM call'), 2, reason: 'their past Calls stay');
    expect(h.gate.isPrivate(_shopLandline), isTrue, reason: 'the shared number is gated for later calls');
    expect(h.gate.isPrivate(_shopMobile), isFalse, reason: "the shop's other number stays out of the gate");
    expect(h.gate.isPrivateContact('lk:shop'), isFalse, reason: "the shop's contact stays out of the gate");

    // Later: the shared number is ignored, the shop's own mobile is not.
    expect(await h.hangUp(e164: _shopLandline, contact: shop), isNull);
    expect(await h.hangUp(e164: _shopMobile, contact: shop), isNotNull);

    final again = await h.lifecycle.resyncPrivateContacts(contacts);
    expect(again.changed, isFalse);
    expect(h.store.people.byId(person), isNotNull);
  });

  test('AC N1: an Unsaved person with a number outside the gate is kept', () async {
    final h = Harness();
    h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]));
    final id = await h.ingest(e164: _shopLandline);
    final person = h.call(id).personId;
    // A second number on the same Unsaved person (as a merge would leave it).
    h.m.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [_shopMobile, person]);
    final r = await h.lifecycle.resyncPrivateContacts(FakeContactsSource([
      const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom, _shopLandline]),
    ]));
    expect(r.erasedPersonIds, isEmpty);
    expect(h.store.people.byId(person), isNotNull);
    expect(h.gate.isPrivate(_shopMobile), isFalse);
  });

  test('AC N1: the Person of a Private contact is erased and their Calls are returned (N7, M14)', () async {
    final h = Harness();
    const mom = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]);
    final id = await h.ingest(e164: _mom, contact: mom);
    final person = h.call(id).personId;
    // Made Private elsewhere (another engine, or before an interrupted erase).
    h.m.db.execute("INSERT INTO private_contact(lookup_key) VALUES ('lk:mom')");
    final r = await h.lifecycle.resyncPrivateContacts(FakeContactsSource([mom]));
    expect(r.erasedPersonIds, [person]);
    expect(r.erasedCallIds, [id]);
    expect(h.store.people.byId(person), isNull);
    expect(h.gate.isPrivate(_mom), isTrue);
  });

  test('AC N2 / UI N6: with nobody Private, the resync reads no contacts and changes nothing', () async {
    final h = Harness();
    await h.ingest(e164: _shopLandline);
    final contacts = _CountingContacts();
    final r = await h.lifecycle.resyncPrivateContacts(contacts);
    expect(contacts.reads, 0);
    expect(r.changed, isFalse);
    expect(count(h, 'SELECT count(*) FROM person'), 1);
  });

  test('M14: deletePerson and markPrivate return the erased Call ids', () async {
    final h = Harness();
    final a = await h.ingest(e164: ramesh, contact: rameshContact);
    h.clock.advance(const Duration(hours: 1));
    final b = await h.ingest(e164: ramesh, contact: rameshContact);
    final c = await h.ingest(e164: raju);
    final del = await h.lifecycle.deletePerson(h.call(a).personId);
    expect(del.callIds, unorderedEquals([a, b]));
    expect((await h.lifecycle.markPrivate(h.call(c).personId)).callIds, [c]);
    expect((await h.lifecycle.deletePerson(999)).callIds, isEmpty);
  });

  group('UI N3: a Sample person made Private', () {
    test('leaves nothing in the real gate', () async {
      final h = Harness();
      final id = h.store.people.ensureForNumber(ramesh,
          contact: const SavedContactInfo(lookupKey: 'sample:ramesh', displayName: 'Ramesh Tiles', numbersE164: [ramesh]),
          isSample: true);
      final r = await h.lifecycle.markPrivate(id);
      expect(r.deleted, isTrue);
      expect(h.store.people.byId(id), isNull);
      expect(count(h, 'SELECT count(*) FROM private_number'), 0);
      expect(count(h, 'SELECT count(*) FROM private_contact'), 0);
    });

    test('"Remove sample Memory" clears gate rows an older build left, and keeps the real ones', () {
      final h = Harness();
      // What the old Mark as Private on a seeded Sample person wrote.
      h.gate.addNumbers(const ['+919820011111', '+919812345678']);
      h.m.db.execute("INSERT INTO private_contact(lookup_key) VALUES ('sample:ramesh')");
      h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]));
      clearSampleMemory(h.store);
      expect(h.gate.isPrivate('+919820011111'), isFalse);
      expect(h.gate.isPrivate('+919812345678'), isFalse);
      expect(h.gate.isPrivateContact('sample:ramesh'), isFalse);
      expect(h.gate.isPrivate(_mom), isTrue);
      expect(h.gate.isPrivateContact('lk:mom'), isTrue);
    });
  });

  test('picker rule: only the picked contact and fully covered Unsaved people are offered', () async {
    final h = Harness();
    const shop = SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: [_shopLandline, _shopMobile]);
    final shopPerson = h.store.people.ensureForNumber(_shopLandline, contact: shop);
    final momPerson = h.store.people.ensureForNumber(_mom,
        contact: const SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]));
    final unsavedOnMom = h.store.people.ensureForNumber('+919800000044');
    final unsavedHalf = h.store.people.ensureForNumber('+919800000055');
    h.m.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+919800000066', unsavedHalf]);
    final ids = privatePersonCandidates(h.m,
        lookupKeys: ['lk:mom'], numbers: [_mom, _shopLandline, '+919800000044', '+919800000055']);
    expect(ids, [momPerson, unsavedOnMom]);
    expect(ids, isNot(contains(shopPerson)));
    expect(ids, isNot(contains(unsavedHalf)));

    // Picked Mom: her contact and numbers go in the gate, then the erase checks again.
    h.gate.addContact(const SavedContactInfo(
        lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom, _shopLandline, '+919800000044']));
    expect((await h.lifecycle.markPrivateIfPrivate(shopPerson)).deleted, isFalse, reason: 'shares a number only');
    expect((await h.lifecycle.markPrivateIfPrivate(momPerson)).deleted, isTrue);
    expect((await h.lifecycle.markPrivateIfPrivate(unsavedOnMom)).deleted, isTrue);
    expect(h.gate.isPrivate(_shopMobile), isFalse);
    expect(h.gate.isPrivateContact('lk:shop'), isFalse);
  });

  test('making a Person Private removes their Slack DM source and keeps channels intact', () async {
    final h = Harness();
    const personContact = SavedContactInfo(lookupKey: 'lk:amit', displayName: 'Amit', numbersE164: [_mom]);
    final personId = h.store.people.ensureForNumber(_mom, contact: personContact);
    final chats = ChatStore(h.m, gate: h.gate, clock: h.clock);
    chats.connect(const SlackAccount(teamId: 'T1', teamName: 'Team', userId: 'U0'));
    chats.addSource(const SlackChannel(id: 'D1', name: 'U1', type: SlackChannelType.dm, otherUserId: 'U1'), name: 'Amit');
    chats.addSource(const SlackChannel(id: 'C1', name: 'general', type: SlackChannelType.channel), name: 'general');
    chats.savePerson(const SlackUser(id: 'U1', name: 'Amit'), e164: _mom);

    await h.lifecycle.markPrivate(personId);
    expect(chats.sources().map((s) => s.externalId), ['C1']);
    expect(h.m.db.select("SELECT 1 FROM chat_source WHERE other_user_id = 'U1'"), isEmpty);

    // forgetPrivate also removes a DM source even if no chat_person row exists yet.
    chats.addSource(const SlackChannel(id: 'D2', name: 'U2', type: SlackChannelType.dm, otherUserId: 'U2'), name: 'Other');
    chats.forgetPrivate('U2');
    expect(chats.sources().map((s) => s.externalId), ['C1']);
  });

  test('making a contact Private drops Waiting WhatsApp messages even while WhatsApp is off', () async {
    final h = Harness();
    const mom = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: [_mom]);
    const other = SavedContactInfo(lookupKey: 'lk:other', displayName: 'Other', numbersE164: [_shopMobile]);
    final wa = WhatsAppStore(h.m, gate: h.gate, clock: h.clock)..setOn(true);
    wa.take(
      WhatsAppNotice(title: 'Mom', lines: [WhatsAppLine(text: 'call me back', sentAtMs: h.now - 1000)]),
      const [mom, other],
    );
    wa.take(
      WhatsAppNotice(title: 'Other', lines: [WhatsAppLine(text: 'see you tomorrow', sentAtMs: h.now - 1000)]),
      const [mom, other],
    );
    expect(wa.waitingCount, 2);

    // Turn WhatsApp off before marking Mom Private via resync.
    wa.setOn(false);
    h.gate.addContact(mom);
    await h.lifecycle.resyncPrivateContacts(FakeContactsSource(const [mom, other]));
    expect(wa.waitingCount, 1);
    expect(h.m.db.select('SELECT text FROM chat_message').map((r) => r['text']), ['see you tomorrow']);
  });
}
