import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/chat/settle.dart' show resettleAfterCall;
import 'package:callsathi_core/src/memory/people.dart' show PersonRefresher;
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart';

const lakh = 100000 * 100;

SavedContactInfo contact(String name, String number, {String? key}) =>
    SavedContactInfo(lookupKey: key ?? 'lk:$name', displayName: name, numbersE164: [number]);

/// Made-up people. Amit agreed on a call on Tue 15 Dec to deliver by Thu 17 Dec
/// for 4.5 lakh.
class Rig {
  Rig({bool on = true}) {
    if (on) store.setOn(true);
  }
  final mem = Mem();
  final llm = FakeLlmClient();
  final clock = FakeClock(istMs(2026, 12, 16, 12));
  MemoryDatabase get m => mem.m;
  late final gate = PrivateGate.withKey(m, Uint8List(32));
  late final store = WhatsAppStore(m, gate: gate, clock: clock);
  late final chats = ChatStore(m, gate: gate, clock: clock);
  late final overviews = OverviewStore(m, clock: clock);
  List<SavedContactInfo> contacts = [contact('Amit Shah', '+919800000000'), contact('Kavita', '+919811111111')];
  late final sync = WhatsAppSync(
    store: store,
    chats: chats,
    extractor: ChatExtractor(llm),
    overviews: OverviewBuilder(m, llm, clock: clock),
    contacts: () async => contacts,
    clock: clock,
  );

  ({int person, int promise}) amit({String owedBy = 'other', String number = '+919800000000', String name = 'Amit Shah'}) {
    final p = mem.person(name: name);
    m.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [number, p]);
    final c = mem.call(p, istMs(2026, 12, 15, 18), e164: number);
    m.db.execute("UPDATE call SET ended_at = started_at + 60000, duration_s = 60, summary_en = ? WHERE id = ?", [
      jsonEncode(['Amit Shah, website', 'Delivery by Thursday for 4.5 lakh', 'Amit delivers']),
      c,
    ]);
    final pr = mem.promise(
      c,
      p,
      owedBy: owedBy,
      what: 'Deliver the website',
      amountPaise: 45 * lakh ~/ 10,
      dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 17)),
    );
    return (person: p, promise: pr);
  }

  int take(String title, List<(String, int)> lines, {String? id, bool group = false, bool me = false}) => store.take(
    WhatsAppNotice(title: title, chatId: id, isGroup: group, lines: [for (final (t, at) in lines) WhatsAppLine(text: t, sentAtMs: at, byUser: me)]),
    contacts,
  );

  Map<String, dynamic> fact(int m, String quote, {String kind = 'change', String owedBy = 'other', String? amount, int? paise, String? due, String? date, int? about}) => {
    'm': m, 'kind': kind, 'owed_by': owedBy, 'with': 'P1', 'what': 'Deliver the website', 'quote': quote, //
    'amount_text': amount, 'amount_paise': paise, 'due_phrase': due, 'due_date': date, //
    'confidence': 0.9, 'about': about, 'about_m': null, 'about_confidence': about == null ? 0 : 0.95,
  };

  void facts(List<Map<String, dynamic>> f) => llm.enqueueJson({'facts': f});
  void overview(List<(String, String, String)> lines) => llm.enqueueJson({
    'lines': [for (final (kind, text, source) in lines) {'kind': kind, 'text': text, 'source': source}],
  });
  void noFacts() => llm.responder = (q) => ChatResult(message: const {}, toolCalls: const [], content: jsonEncode({'facts': [], 'lines': [], 'links': []}));
  String get sent => llm.requests.map((q) => jsonEncode(q.messages)).join('\n');
  int count(String t) => m.db.select('SELECT count(*) AS n FROM $t').first['n'] as int;
  String terms(int id) {
    final p = m.db.select('SELECT * FROM promise WHERE id = ?', [id]).first;
    return '${formatRupees(p['amount_paise']! as int)} by ${formatDay(p['due_at']! as int)}';
  }
}

void main() {
  late Rig r;
  setUp(() => r = Rig());
  final ten = istMs(2026, 12, 16, 10);

  group('taking messages in', () {
    test('a notification repeats the older messages; each is kept once', () {
      expect(r.take('Kavita', [('hello', ten), ('kal aaungi', ten + 60000)]), 2);
      expect(r.take('Kavita (3 messages)', [('hello', ten), ('kal aaungi', ten + 60000), ('5 baje', ten + 120000)]), 1);
      expect(r.count('chat_message'), 3);
      expect(r.count('chat_source'), 1);
    });

    test('two messages in one second are two', () {
      expect(r.take('Kavita', [('a1', ten), ('a2', ten)]), 2);
      expect(r.take('Kavita', [('a2', ten)]), 0, reason: 'the first one was cleared');
      expect(r.count('chat_message'), 2);
    });

    test('groups, WhatsApp itself and senders nothing is known about leave nothing', () {
      r.take('Family', [('hi all', ten)], group: true);
      r.take('Family', [('hi all', ten)], id: '12036300@g.us');
      r.take('WhatsApp', [('Checking for new messages', ten)]);
      r.take('~Stranger', [('buy now', ten)]);
      r.take('Kavita', [('Missed voice call', ten)]);
      expect((r.count('chat_message'), r.count('chat_source')), (0, 0));
    });

    test('real messages that start with call, backup or Hindi words are kept; system notices are not', () {
      final kept = [
        'Calling you at 6, I will pay 5000 on Friday',
        'Missed call from you, I will pay 5000 on Friday',
        'Ringing you in 5 minutes about the bill',
        'Backup plan: deliver on Saturday',
        'आपका missed call देखा, कल 5000 भेज दूंगा',
        'कल calling you about 5000',
        'यह मैसेज हटा दो, 5000 नहीं 6000 है',
      ];
      expect(
        r.take('Kavita', [for (final (i, t) in kept.indexed) (t, ten + i * 1000)]),
        kept.length,
      );
      expect(
        r.m.db.select('SELECT text FROM chat_message ORDER BY sent_at').map((x) => x['text']),
        kept,
      );
      final dropped = [
        'Calling…',
        'Ringing...',
        'Missed call',
        '📞 Missed voice call',
        'Backup in progress',
        'Backup paused',
        'Waiting for this message. This may take a while.',
      ];
      expect(
        r.take('Kavita', [for (final (i, t) in dropped.indexed) (t, ten + (kept.length + i) * 1000)]),
        0,
      );
      expect(r.count('chat_message'), kept.length);
      // Hindi deletion notice still erases the matching message.
      expect(r.take('Kavita', [('🚫 यह मैसेज मिटाया गया था', ten)]), 1);
      expect(r.m.db.select('SELECT text, deleted_at FROM chat_message WHERE sent_at = ?', [ten]).single['text'], isNull);
    });

    test('nothing is kept while it is turned off', () {
      final off = Rig(on: false);
      expect(off.take('Kavita', [('hello', ten)]), 0);
      expect(off.count('chat_source'), 0);
    });

    test('photos and voice notes are marked; a caption is text', () {
      r.take('Kavita', [('📷 Photo', ten), ('📷 the red tiles, 40 boxes', ten + 1000), ('🎤 Voice message (0:12)', ten + 2000)]);
      expect(
        r.m.db.select('SELECT media, text, state FROM chat_message ORDER BY id').map((x) => (x['media'], x['text'], x['state'])),
        [('photo', '', 'small_talk'), ('photo', 'the red tiles, 40 boxes', 'new'), ('voice', '', 'small_talk')],
      );
    });

    test('typed messages starting with GIF..., document or contact emoji keep their words; media labels stay blank', () {
      final kept = [
        'GIFT voucher bhej diya, 5000 ka',
        'GIFT CARD 5000 KAL BHEJ DUNGA',
        'GIF bhej diya, 5000 kal dunga',
        '📄 Invoice done, 18,000 baaki hai, Friday tak de dena',
        '📄 Final is 5.2L by Friday',
        '👤 Amit se 5000 kal lena hai',
      ];
      r.take('Kavita', [for (final (i, t) in kept.indexed) (t, ten + i * 1000)]);
      final rows = r.m.db.select('SELECT media, text, state FROM chat_message ORDER BY id');
      expect(rows.map((x) => x['text']), kept);
      expect(rows.map((x) => x['media']), everyElement(isNull));
      expect(rows.map((x) => x['state']), everyElement('new'));

      final mediaLabels = [
        ('GIF', 'gif'),
        ('GIF (0:03)', 'gif'),
        ('👾 GIF', 'gif'),
        ('📄 Document', 'document'),
        ('📄 invoice_2026.pdf', 'document'),
        ('📄 Final Bill.docx (2 pages)', 'document'),
        ('📄 Document (1 page)', 'document'),
        ('👤 Contact', 'contact'),
        ('👤 2 contacts', 'contact'),
      ];
      r.take('Kavita', [for (final (i, e) in mediaLabels.indexed) (e.$1, ten + (kept.length + i) * 1000)]);
      final labelRows = r.m.db.select('SELECT media, text, state FROM chat_message ORDER BY id LIMIT ? OFFSET ?', [mediaLabels.length, kept.length]);
      expect(labelRows.map((x) => (x['media'], x['text'], x['state'])), [for (final e in mediaLabels) (e.$2, '', 'small_talk')]);

      // Document or contact with non-text mime is still blanked as media.
      r.store.take(
        WhatsAppNotice(
          title: 'Kavita',
          lines: [WhatsAppLine(text: '📄 some attachment caption', sentAtMs: ten + 99000, mime: 'application/pdf')],
        ),
        r.contacts,
      );
      final mimeRow = r.m.db.select('SELECT media, text, state FROM chat_message ORDER BY id DESC LIMIT 1').single;
      expect((mimeRow['media'], mimeRow['text'], mimeRow['state']), ('document', '', 'small_talk'));
    });

    test('small talk and urgency', () {
      for (final s in ['ok', 'Good morning 🌞', '👍', 'haan ji theek hai', 'Thank you so much', 'ठीक है जी']) {
        expect(isSmallTalk(s), isTrue, reason: s);
      }
      for (final s in ['ok kal', 'yes 5 lakh', 'website kab milegi', 'ok Friday']) {
        expect(isSmallTalk(s), isFalse, reason: s);
      }
      expect(isUrgent('website kab milegi'), isFalse);
      expect(isUrgent('will do it'), isFalse);
      expect(isUrgent('paanch lakh dunga'), isTrue);
      expect(isUrgent('Monday ko'), isTrue);
    });
  });

  group('who is who', () {
    test('a Private person leaves no trace, by number, by name and later', () async {
      r.take('Kavita', [('secret one', ten)]);
      expect(r.count('chat_message'), 1);
      r.gate.addContact(r.contacts[1]);
      r.noFacts();
      await r.sync.run();
      expect((r.count('chat_message'), r.count('chat_person'), r.count('chat_source')), (0, 0, 0));
      expect(r.take('Kavita', [('secret two', ten)]), 0);
      expect(r.take('Unknown', [('secret three', ten)], id: '919811111111@s.whatsapp.net'), 0);
      expect(r.count('chat_source'), 0);
      expect(r.llm.requests, isEmpty);
    });

    test('a contact who shares a number with a Private person is read on their own number only', () async {
      const shared = '+912226000022', mobile = '+919822222222';
      const shop = SavedContactInfo(lookupKey: 'lk:Shop', displayName: 'Shop', numbersE164: [shared, mobile]);
      const mom = SavedContactInfo(lookupKey: 'mom', displayName: 'Mom', numbersE164: ['+919833333333', shared]);
      r.contacts = [shop, mom];
      r.mem.person(name: 'Shop');
      r.gate.addContact(mom);
      expect(r.take('Shop', [('from the shop', ten)], id: '919822222222@s.whatsapp.net'), 1);
      expect(r.take('Shop', [('from the shared number', ten)], id: '912226000022@s.whatsapp.net'), 0);
      expect(r.take('Mom', [('from Mom', ten)], id: '919833333333@s.whatsapp.net'), 0);
      expect(r.take('Shop', [('by name only, so it may be Mom', ten + 1000)]), 0);
      r.noFacts();
      await r.sync.run();
      expect(r.m.db.select('SELECT text FROM chat_message').map((x) => x['text']), ['from the shop']);
    });

    test('a contact with a Private number who is not in Memory: new messages are dropped, waiting ones stay unread', () async {
      const mobile = '+919822222222', private = '+919833333333', oldNumber = '+919844444444', newNumber = '+919855555555';
      expect(r.take(mobile, [('before they were saved', ten)]), 1);
      r.amit(number: private, name: 'Other');
      r.gate.addNumbers([private]);
      r.gate.addContact(contact('Before', oldNumber));
      r.contacts = const [
        SavedContactInfo(lookupKey: 'later', displayName: 'Later', numbersE164: [mobile, private]),
        SavedContactInfo(lookupKey: 'renamed', displayName: 'Renamed', numbersE164: [oldNumber, newNumber]),
      ];
      expect(r.take('Later', [('after', ten + 1000)], id: '919822222222@s.whatsapp.net'), 0);
      expect(r.take('Renamed', [('after', ten + 1000)], id: '919855555555@s.whatsapp.net'), 0);
      r.noFacts();
      await r.sync.run();
      expect(r.m.db.select('SELECT person_id, state FROM chat_person').map((x) => (x['person_id'], x['state'])), [(null, 'open')]);
      expect(r.m.db.select('SELECT text FROM chat_message').map((x) => x['text']), ['before they were saved']);
      expect(r.sent, isNot(contains('before they were saved')));
      expect(r.count('private_number'), 2);
    });

    test('messages wait until the first call, and are never sent before it', () async {
      r.noFacts();
      r.take('Kavita', [('5 lakh kal dungi', ten)]);
      await r.sync.run();
      expect((r.llm.requests.length, r.store.waitingCount), (0, 1));
      // A missed call is not a call yet.
      final p = r.mem.person(name: 'Kavita');
      r.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919811111111', ?)", [p]);
      r.mem.call(p, ten, direction: 'missed');
      await r.sync.run();
      expect(r.llm.requests, isEmpty);
      r.m.db.execute('UPDATE call SET duration_s = 0 WHERE id = ?', [r.mem.call(p, ten + 1000)]);
      await r.sync.run();
      expect(r.llm.requests, isEmpty, reason: 'nobody answered');
      r.m.db.execute('UPDATE call SET duration_s = 40 WHERE id = ?', [r.mem.call(p, ten + 2000)]);
      await r.sync.run();
      expect(r.sent, contains('5 lakh kal dungi'));
      expect(r.store.waitingCount, 0);
    });

    test('messages go after 30 days, a Promise and its words stay', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.take('Kavita', [('hello ji website', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      r.clock.advance(const Duration(days: 29));
      expect(r.store.sweep(), 0);
      r.clock.advance(const Duration(days: 2));
      expect(r.store.sweep(), 2);
      expect(r.m.db.select('SELECT display_name FROM chat_person').map((x) => x['display_name']), ['Amit Shah']);
      expect(r.chats.history(DealRef.call(a.promise)).last.quote, 'Friday now');
    });

    test('two contacts with exactly the same name: asked once, and the messages wait', () async {
      r.contacts = [contact('Amit Shah', '+919800000000', key: 'a'), contact('Amit Shah', '+919822222222', key: 'b')];
      final a = r.amit();
      r.noFacts();
      r.take('Amit Shah', [('5 lakh kal', ten)], id: 'x1');
      await r.sync.run();
      expect(r.llm.requests, isEmpty);
      final q = r.store.questions(r.contacts).single;
      expect((q.name, q.messages, q.candidates.single.id), ('Amit Shah', 1, a.person));
      r.store.answer(q.chatPersonId, a.person);
      expect(r.store.questions(r.contacts), isEmpty);
      await r.sync.run();
      expect(r.sent, contains('5 lakh kal'));
    });

    test('"someone else" drops the messages and the later ones', () {
      r.contacts = [contact('Amit Shah', '+919800000000', key: 'a'), contact('Amit Shah', '+919822222222', key: 'b')];
      r.amit();
      r.take('Amit Shah', [('one thing', ten)], id: 'x1');
      r.store.answer(r.store.questions(r.contacts).single.chatPersonId, null);
      expect(r.take('Amit Shah', [('two things', ten + 1000)], id: 'x1'), 0);
      expect(r.count('chat_message'), 0);
      expect(r.store.questions(r.contacts), isEmpty);
    });

    test('one contact saved twice is one person', () {
      r.contacts = [contact('Amit Shah', '+919800000000', key: 'a'), contact('Amit Shah', '+919800000000', key: 'b')];
      r.amit();
      r.take('Amit Shah', [('5 lakh', ten)]);
      expect(r.store.chatsToRead(), hasLength(1));
    });

    test('deleting the Person, or making them Private, takes the messages too', () async {
      for (final private in [true, false]) {
        final x = Rig();
        final a = x.amit();
        x.take('Amit Shah', [('5 lakh kal', ten)]);
        final life = PersonLifecycle(store: MemoryStore(x.m, gate: x.gate, clock: x.clock), files: const IoAudioFiles(), vectors: RecordingVectorIndex());
        await (private ? life.markPrivate(a.person) : life.deletePerson(a.person));
        for (final t in ['chat_message', 'chat_person', 'chat_source']) {
          expect(x.count(t), 0, reason: t);
        }
        // Messages from at or before the deletion never come back.
        expect(x.take('Amit Shah', [('5 lakh kal', ten), ('at cutoff', x.clock.nowMs())]), 0);
        for (final t in ['chat_message', 'chat_person', 'chat_source']) {
          expect(x.count(t), 0, reason: 'old messages after delete: $t');
        }
        // Only a genuinely newer message after a plain delete is kept.
        expect(x.take('Amit Shah', [('again', x.clock.nowMs() + 1000)]), private ? 0 : 1);
      }
    });

    test('a backup read after deleting a Person does not bring back messages from before the delete', () async {
      final a = r.amit();
      r.take('Amit Shah', [('old promise 5 lakh', ten)]);
      final life = PersonLifecycle(store: MemoryStore(r.m, gate: r.gate, clock: r.clock), files: const IoAudioFiles(), vectors: RecordingVectorIndex());
      await life.deletePerson(a.person);
      // A new answered call creates a fresh Person for the same number.
      r.clock.advance(const Duration(hours: 1));
      final p2 = r.mem.person(name: 'Amit Shah');
      r.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', ?)", [p2]);
      final c2 = r.mem.call(p2, r.clock.nowMs(), e164: '+919800000000');
      r.m.db.execute('UPDATE call SET ended_at = started_at + 60000, duration_s = 60 WHERE id = ?', [c2]);
      final afterDelete = r.clock.nowMs() + 1000;
      final added = r.store.takeBackup([
        WhatsAppNotice(
          title: 'Amit Shah',
          chatId: '919800000000@s.whatsapp.net',
          lines: [
            WhatsAppLine(text: 'old promise 5 lakh', sentAtMs: ten),
            WhatsAppLine(text: 'new message after call', sentAtMs: afterDelete, byUser: true),
          ],
        ),
      ], r.contacts);
      expect(added, 1);
      expect(r.m.db.select('SELECT text FROM chat_message').map((x) => x['text']), ['new message after call']);
    });

    test('notification reply edited or deleted later in backup updates or erases the existing row', () async {
      r.amit();
      final t1 = ten + 5000;
      final t2 = ten + 3000; // WhatsApp timestamp differs by 2 s.
      r.take('Amit Shah', [('I will pay 5 lakh by Friday', t1), ('unchanged reply 2 lakh', t1 + 120000)], me: true);
      expect(r.count('chat_message'), 2);

      // Edit the first reply in backup (within 60s), leave second unchanged, and add a new backup reply.
      final changed = r.store.takeBackup([
        WhatsAppNotice(
          title: '+919800000000',
          chatId: '919800000000@s.whatsapp.net',
          lines: [
            WhatsAppLine(text: 'I will pay 4 lakh by Friday', sentAtMs: t2, byUser: true),
            WhatsAppLine(text: 'unchanged reply 2 lakh', sentAtMs: t2 + 120000, byUser: true),
            WhatsAppLine(text: 'brand new reply 3 lakh', sentAtMs: t2 + 300000, byUser: true),
          ],
        ),
      ], r.contacts);
      expect(changed, 2);
      expect(
        r.m.db.select('SELECT text FROM chat_message ORDER BY sent_at').map((x) => x['text']),
        ['I will pay 4 lakh by Friday', 'unchanged reply 2 lakh', 'brand new reply 3 lakh'],
      );

      // Now a notification reply deleted for everyone in backup.
      final t3 = ten + 600000;
      final t4 = ten + 598000;
      r.take('Amit Shah', [('I will pay 9 lakh tomorrow', t3)], me: true);
      final delChanged = r.store.takeBackup([
        WhatsAppNotice(
          title: '+919800000000',
          chatId: '919800000000@s.whatsapp.net',
          lines: [
            WhatsAppLine(text: 'I will pay 4 lakh by Friday', sentAtMs: t2, byUser: true),
            WhatsAppLine(text: 'unchanged reply 2 lakh', sentAtMs: t2 + 120000, byUser: true),
            WhatsAppLine(text: 'brand new reply 3 lakh', sentAtMs: t2 + 300000, byUser: true),
            WhatsAppLine(text: 'This message was deleted', sentAtMs: t4, byUser: true),
          ],
        ),
      ], r.contacts);
      expect(delChanged, 1);
      final deletedRow = r.m.db.select('SELECT text, deleted_at FROM chat_message WHERE sent_at = ?', [t4]).single;
      expect(deletedRow['text'], isNull);
      expect(deletedRow['deleted_at'], isNotNull);
    });

    test('a duplicate-name chat linked by the User is reused by the backup without duplicating Promises', () async {
      r.contacts = [contact('Amit Shah', '+919800000000', key: 'a'), contact('Amit Shah', '+919822222222', key: 'b')];
      final a = r.amit();
      r.take('Amit Shah', [('I will send the logo on Friday', ten)], id: 'lid_1');
      final q = r.store.questions(r.contacts).single;
      r.store.answer(q.chatPersonId, a.person);
      r.facts([
        {...r.fact(0, 'I will send the logo on Friday', kind: 'promise', due: 'Friday', date: '2026-12-18'), 'what': 'Send the logo'},
      ]);
      r.overview([]);
      await r.sync.run();
      expect(r.chats.openPromises(personId: a.person), hasLength(1));

      // Backup brings the same message plus a reply from the User, under +number.
      final added = r.store.takeBackup([
        WhatsAppNotice(
          title: '+919800000000',
          chatId: '919800000000@s.whatsapp.net',
          lines: [
            WhatsAppLine(text: 'I will send the logo on Friday', sentAtMs: ten),
            WhatsAppLine(text: 'ok thanks, waiting for Friday', sentAtMs: ten + 60000, byUser: true),
          ],
        ),
      ], r.contacts);
      expect(added, 1, reason: 'only the new reply is added, not the notification message again');
      expect(r.count('chat_source'), 1);
      expect(r.count('chat_person'), 1);
      expect(r.m.db.select('SELECT text FROM chat_message ORDER BY sent_at').map((x) => x['text']), [
        'I will send the logo on Friday',
        'ok thanks, waiting for Friday',
      ]);
    });

    test('dropping a chat that became Private resettles Promises and clears its Overview quotes', () async {
      const shared = '+912226000022', mobile = '+919822222222';
      const shop = SavedContactInfo(lookupKey: 'lk:Shop', displayName: 'Shop', numbersE164: [shared, mobile]);
      const mom = SavedContactInfo(lookupKey: 'lk:Mom', displayName: 'Mom', numbersE164: ['+919833333333', shared]);
      r.contacts = [shop, mom];
      final a = r.amit(number: shared, name: 'Shop');
      r.m.db.execute("UPDATE person SET contact_lookup_key = 'lk:Shop' WHERE id = ?", [a.person]);
      r.take('Shop', [('Friday now', ten)], id: '912226000022@s.whatsapp.net');
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([('who', 'Runs the shop', 'C1'), ('change', 'They say Friday now', 'M1')]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
      expect(r.overviews.lines(a.person).map((l) => l.text), ['Runs the shop', 'They say Friday now']);

      // Now Mom becomes Private (sharing `shared`). Shop stays in Memory, but the chat on `shared` is dropped.
      r.gate.addContact(mom);
      r.store.refreshPeople(r.contacts);
      expect(r.count('chat_person'), 0);
      expect(r.count('chat_source'), 0);
      expect(r.terms(a.promise), '₹4,50,000 by 17 Dec', reason: 'the moved date went back to the call date');
      expect(r.overviews.lines(a.person).map((l) => l.text), ['Runs the shop'], reason: 'WhatsApp Overview line removed');
    });
  });

  group('Promises', () {
    test('terms for something never heard about are a Promise of their own, and saying it again adds none', () async {
      final a = r.amit();
      const rate = 'the fee we settled on was 4 lakhs', meet = 'ok we will do the review at 7', again = 'let us begin at 7';
      r.take('Amit Shah', [(rate, ten), (meet, ten + 60000), (again, ten + 120000)]);
      r.facts([
        {...r.fact(0, rate, owedBy: 'user', amount: '4 lakhs', paise: 4 * lakh), 'what': 'pay the agreed rate'},
        {...r.fact(1, meet, due: 'at 7', date: '2026-12-16'), 'what': 'Meet', 'owed_by': 'both'},
        {...r.fact(2, again, due: 'at 7', date: '2026-12-16'), 'what': 'Meet', 'about_m': 1, 'about_confidence': 0.9},
      ]);
      r.overview([]);
      await r.sync.run();
      final open = r.chats.openPromises(personId: a.person);
      expect([for (final f in open) (f.what, f.owedBy)], [('Pay the agreed rate', OwedBy.user)]);
      expect(r.chats.openPlans().single.what, 'Meet', reason: 'nobody owes it');
      expect(r.terms(a.promise), startsWith('₹4,50,000'), reason: 'the call Promise is not touched');
      expect(r.chats.newTerms(), isEmpty);
    });

    test('one Plan said twice is one, and a later message is in its history', () async {
      final a = r.amit();
      const one = 'ok we will do the review at 7', two = 'let us begin the review at 7';
      r.take('Amit Shah', [(one, ten), (two, ten + 60000)]);
      r.facts([
        {...r.fact(0, one, due: 'at 7', date: '2026-12-16', owedBy: 'both'), 'kind': 'promise', 'what': 'Hold the meeting', 'summary': 'They will meet at 7.'},
        {...r.fact(1, two, due: 'at 7', date: '2026-12-16', owedBy: 'both'), 'kind': 'promise', 'what': 'Start the meeting'},
      ]);
      r.overview([]);
      await r.sync.run();
      expect(r.chats.openPlans().single.what, 'Hold the meeting');
      expect(r.chats.openPlans().single.statement(), 'You and Amit Shah will meet at 7');
      expect(r.chats.forPerson(a.person), hasLength(1));
    });

    test('the summary is kept only when it adds nothing, and the whole message stays', () async {
      final a = r.amit();
      r.m.db.execute("UPDATE promise SET status = 'done' WHERE id = ?", [a.promise]);
      const texts = ['I will send the logo by Friday, all 3 sizes', 'send me the photos by Friday', 'I will send the bill by Friday'];
      r.take('Amit Shah', [for (final (i, t) in texts.indexed) (t, ten + i * 60000)]);
      Map<String, dynamic> f(int m, String what, String summary, {String by = 'other'}) => {
        ...r.fact(m, 'by Friday', kind: 'promise', owedBy: by, due: 'by Friday', date: '2026-12-18'), 'what': what, 'summary': summary,
      };
      r.facts([
        f(0, 'Send the logo', 'They will send you the logo by Friday.'),
        // Only their word, told as a fact; and a number nobody wrote.
        f(1, 'Send the photos', 'You will send them the photos by Friday.', by: 'user'),
        f(2, 'Send the bill', 'They will send a bill of 900 by Friday.'),
      ]);
      r.overview([]);
      await r.sync.run();
      final of = {for (final p in r.chats.openPromises()) p.what: p};
      expect(of['Send the logo']!.summary, 'They will send you the logo by Friday.');
      expect(of['Send the logo']!.message, texts[0]);
      expect([of['Send the photos']!.summary, of['Send the bill']!.summary], [null, null]);
      expect([for (final p in of.values) p.statement()], unorderedEquals([
        'Amit Shah will send you the logo by Friday', 'Amit Shah asks you to send the photos', 'Amit Shah will send the bill', //
      ]));
    });

    test('a Plan moves with the latest word, and goes once its day is over', () async {
      final a = r.amit();
      const meet = 'let us meet at 7', later = 'I will come at 8', friday = 'Friday ko milte hain';
      r.take('Amit Shah', [(meet, ten)]);
      r.facts([{...r.fact(0, meet, due: 'at 7', date: '2026-12-16', owedBy: 'both'), 'kind': 'promise', 'what': 'Meet'}]);
      r.overview([]);
      await r.sync.run();
      final plan = r.chats.openPlans(personId: a.person).single;
      r.take('Amit Shah', [(later, ten + 60000)]);
      // The AI says it is theirs, but it is about the Plan.
      r.facts([{...r.fact(1, later, due: 'at 8', date: '2026-12-16'), 'about': -plan.id, 'about_confidence': 0.9}]);
      r.overview([]);
      await r.sync.run(personId: a.person);
      expect(r.sent, contains(r'\"owed_by\":\"both\"'));
      expect((r.chats.openPlans().single.id, r.chats.openPlans().single.duePhrase), (plan.id, 'at 8'));
      r.take('Amit Shah', [(friday, ten + 120000)]);
      r.facts([{...r.fact(2, friday, due: 'Friday', date: '2026-12-18', owedBy: 'both'), 'about': -plan.id, 'about_confidence': 0.9}]);
      r.overview([]);
      await r.sync.run(personId: a.person);
      expect(formatDay(r.chats.openPlans().single.dueAt!), '18 Dec');
      expect([...r.chats.openPromises(), ...r.chats.newTerms()], isEmpty);
      expect(ChatStore(r.m, clock: FakeClock(istMs(2026, 12, 19, 9))).openPlans(), isEmpty);
    });

    test('what the User owes only by their word is said as their word', () async {
      final a = r.amit();
      r.m.db.execute("UPDATE promise SET status = 'done' WHERE id = ?", [a.promise]);
      const rate = 'the fee we settled on was 4 lakhs';
      r.take('Amit Shah', [(rate, ten)]);
      r.facts([{...r.fact(0, rate, owedBy: 'user', amount: '4 lakhs', paise: 4 * lakh), 'what': 'Pay the agreed rate'}]);
      r.overview([]);
      await r.sync.run();
      expect(briefForNumber(r.m, '9800000000').youOwe.join(), contains('WhatsApp, they say: Pay the agreed rate, ₹4,00,000'));
    });

    test('the demo: the date moves at once, the money waits in their words', () async {
      final a = r.amit();
      const text = 'Friday now, and it will be 5.2 lakh';
      r.take('Amit Shah', [(text, ten)]);
      r.facts([r.fact(0, text, amount: '5.2 lakh', paise: 52 * lakh ~/ 10, due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      final res = await r.sync.run();
      expect((res.status, res.messages, res.facts), (WhatsAppCheck.done, 1, 1));
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
      final n = r.chats.newTerms().single;
      expect((n.fact.app, n.fact.quote, n.difference.amount, n.difference.due), (ChatApp.whatsapp, text, true, false));
      final o = r.chats.origins()[a.promise]!;
      expect((o.app, o.changed), (ChatApp.whatsapp, true));
      expect(briefForNumber(r.m, '9800000000').owedToYou.first, 'They say on WhatsApp, 16 Dec: ₹5,20,000. It was ₹4,50,000');
      r.chats.accept(n.factId);
      expect(r.terms(a.promise), '₹5,20,000 by 18 Dec');
    });

    test('the online AI never sees a name, number or address; the quote has the real words', () async {
      final a = r.amit();
      const text = 'Amit Shah here, Kavita 9811111111 will collect at Station Road Friday, 5.2 lakh';
      r.take('Amit Shah', [(text, ten)]);
      r.llm.enqueueJson({
        'facts': [
          {
            ...r.fact(0, '[Person 2] [Phone 1] will collect at [Address 1] Friday', due: 'Friday', date: '2026-12-18', about: a.promise),
            'what': 'Give the website to [Person 2]',
          },
        ],
      });
      r.overview([('status', '[Person 1] delivers on Friday', 'M1')]);
      await r.sync.run();
      expect(r.llm.requests, hasLength(2));
      for (final secret in ['Amit', 'Shah', 'Kavita', '9811111111', 'Station']) {
        expect(r.sent, isNot(contains(secret)), reason: secret);
      }
      expect(r.sent, contains('5.2 lakh'));
      expect(r.sent, contains('Friday'));
      final v = r.chats.history(DealRef.call(a.promise)).last;
      expect(v.quote, 'Kavita 9811111111 will collect at Station Road Friday');
      expect(r.overviews.lines(a.person).single.text, 'Amit Shah delivers on Friday');
    });

    test('an edited message replaces what it said', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
      r.clock.advance(const Duration(minutes: 5));
      expect(r.take('Amit Shah', [('Saturday now', ten)]), 1);
      r.facts([r.fact(0, 'Saturday now', due: 'Saturday', date: '2026-12-19', about: a.promise)]);
      await r.sync.run();
      expect(r.count('chat_message'), 1);
      expect(r.count('chat_fact'), 1);
      expect(r.terms(a.promise), '₹4,50,000 by 19 Dec');
      expect(r.chats.history(DealRef.call(a.promise)).map((v) => v.quote), [null, 'Saturday now']);
    });

    test('an old edit discovered later in the backup does not override a genuinely later message', () async {
      final a = r.amit();
      final tue10 = istMs(2026, 12, 16, 10);
      final tue18 = istMs(2026, 12, 16, 18);
      r.take('Amit Shah', [('Sunday now', tue10)]);
      r.facts([r.fact(0, 'Sunday now', due: 'Sunday', date: '2026-12-20', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 20 Dec');

      r.clock.now = tue18 + 60000;
      r.take('Amit Shah', [('ok Friday itself', tue18)]);
      r.facts([r.fact(1, 'ok Friday itself', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');

      // Next morning, backup discovers the Tuesday 10:00 message had been edited to Saturday.
      r.clock.now = istMs(2026, 12, 17, 2);
      expect(
        r.store.takeBackup([
          WhatsAppNotice(
            title: '+919800000000',
            chatId: '919800000000@s.whatsapp.net',
            lines: [
              WhatsAppLine(text: 'Saturday now', sentAtMs: tue10),
              WhatsAppLine(text: 'ok Friday itself', sentAtMs: tue18),
            ],
          ),
        ], r.contacts),
        1,
      );
      final editedAt = r.m.db.select('SELECT edited_at FROM chat_message WHERE sent_at = ?', [tue10]).single['edited_at'] as int;
      expect(editedAt, lessThanOrEqualTo(tue10 + const Duration(minutes: 15).inMilliseconds));

      r.facts([r.fact(0, 'Saturday now', due: 'Saturday', date: '2026-12-19', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec', reason: 'Tuesday 18:00 still beats Tuesday 10:00 edit');
      final history = r.chats.history(DealRef.call(a.promise));
      expect(history.last.quote, 'ok Friday itself');
    });

    test('a message deleted or edited while the AI is reading it never saves deleted or stale words', () async {
      final a = r.amit();
      r.take('Amit Shah', [('I will pay 5 lakh by Friday', ten), ('I will send 2 lakh Monday', ten + 60000)]);
      var step = 0;
      r.llm.responder = (q) {
        if (step++ == 0) {
          // While AI is reading: first message is deleted for everyone, second is edited down to small talk.
          r.take('Amit Shah', [('This message was deleted', ten), ('ok', ten + 60000)]);
          return ChatResult(
            message: const {},
            toolCalls: const [],
            content: jsonEncode({
              'facts': [
                {
                  ...r.fact(0, 'I will pay 5 lakh by Friday', kind: 'promise', amount: '5 lakh', paise: 5 * lakh, due: 'Friday', date: '2026-12-18'),
                  'what': 'Pay 5 lakh',
                  'summary': 'They will pay 5 lakh by Friday.',
                },
                {
                  ...r.fact(1, 'I will send 2 lakh Monday', kind: 'promise', amount: '2 lakh', paise: 2 * lakh, due: 'Monday', date: '2026-12-21'),
                  'what': 'Send 2 lakh',
                },
              ],
            }),
          );
        }
        return const ChatResult(message: {}, toolCalls: [], content: '{"lines": []}');
      };
      await r.sync.run();
      final open = r.chats.openPromises(personId: a.person);
      expect(open, hasLength(1), reason: 'the message edited down to small talk must not create a Promise');
      expect(open.single.messageDeleted, isTrue, reason: 'deleted message keeps Promise without its deleted words');
      expect(open.single.quote, isEmpty);
      expect(open.single.summary, isNull);
    });

    test('a deleted message loses its words; the Promise says so', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([('change', 'They say Friday now', 'M1')]);
      await r.sync.run();
      expect(r.overviews.lines(a.person), hasLength(1));
      r.take('Amit Shah', [('🚫 This message was deleted', ten)]);
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
      expect(r.chats.history(DealRef.call(a.promise)).last.messageDeleted, isTrue);
      expect(r.overviews.lines(a.person), isEmpty);
      for (final t in ['chat_message', 'chat_fact', 'overview_line']) {
        expect(jsonEncode([for (final x in r.m.db.select('SELECT * FROM $t')) x.values]), isNot(contains('Friday now')), reason: t);
      }
      expect(r.take('Amit Shah', [('🚫 This message was deleted', ten)]), 0);
    });

    test('a reply sent from the notification is the User agreeing', () async {
      final a = r.amit();
      r.take('Amit Shah', [('5.2 lakh lagega', ten)]);
      r.facts([r.fact(0, '5.2 lakh lagega', amount: '5.2 lakh', paise: 52 * lakh ~/ 10, about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹4,50,000 by 17 Dec');
      r.take('Amit Shah', [('ok 5.2 lakh final', ten + 60000)], me: true);
      r.facts([r.fact(1, 'ok 5.2 lakh final', amount: '5.2 lakh', paise: 52 * lakh ~/ 10, about: a.promise)]);
      await r.sync.run();
      expect(r.terms(a.promise), '₹5,20,000 by 17 Dec');
      expect(r.chats.newTerms(), isEmpty);
    });

    test('"Delete everything" takes back what messages changed, and keeps what the User settled', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([('change', 'They say Friday now', 'M1'), ('who', '[Person 1] makes the website', 'C1')]);
      await r.sync.run();
      r.store.deleteAll();
      for (final t in ['chat_message', 'chat_person', 'chat_source', 'chat_fact']) {
        expect(r.count(t), 0, reason: t);
      }
      expect(r.terms(a.promise), '₹4,50,000 by 17 Dec');
      expect(r.overviews.lines(a.person).map((l) => l.kind), [OverviewKind.who]);
    });

    test('edited Overview lines lose deleted message words on message erase, delete all, and Slack disconnect', () async {
      final a = r.amit();
      r.take('Amit Shah', [('secret quote Friday', ten), ('second quote Saturday', ten + 60000)]);
      r.facts([]);
      r.overview([
        ('who', 'Makes the website', 'C1'),
        ('status', 'Says Friday', 'M1'),
        ('change', 'Says Saturday', 'M2'),
      ]);
      await r.sync.run();
      final lines = r.overviews.lines(a.person);
      r.overviews.edit(lines[0], 'Our web developer');
      r.overviews.edit(lines[1], 'Delivering Friday');
      r.overviews.edit(lines[2], 'Delivering Saturday');

      // Writer deletes the first message for everyone: edited text stays, quote goes.
      r.take('Amit Shah', [('🚫 This message was deleted', ten)]);
      final afterErase = r.overviews.lines(a.person);
      expect(afterErase[1].text, 'Delivering Friday');
      expect(afterErase[1].sourceQuote, isNull);
      expect(afterErase[1].app, ChatApp.whatsapp);
      expect(afterErase[2].sourceQuote, 'second quote Saturday');

      // Delete everything from WhatsApp: edited text stays, WhatsApp source and quote go; call source stays.
      r.store.deleteAll();
      final afterDeleteAll = r.overviews.lines(a.person);
      expect(afterDeleteAll.map((l) => l.text), ['Our web developer', 'Delivering Friday', 'Delivering Saturday']);
      expect(afterDeleteAll[0].callId, isNotNull);
      expect((afterDeleteAll[1].app, afterDeleteAll[1].sourceAtMs, afterDeleteAll[1].sourceQuote), (null, null, null));
      expect((afterDeleteAll[2].app, afterDeleteAll[2].sourceAtMs, afterDeleteAll[2].sourceQuote), (null, null, null));

      // Slack disconnect does the same for an edited Slack line.
      r.m.db.execute(
        "INSERT INTO overview_line(person_id, idx, kind, text, by_user, chat_kind, source_at, source_quote) VALUES (?, 3, 'change', 'My Slack note', 1, 'slack', ?, 'slack secret words')",
        [a.person, ten],
      );
      r.chats.disconnect();
      final slackEdited = r.overviews.lines(a.person).where((l) => l.text == 'My Slack note').single;
      expect((slackEdited.app, slackEdited.sourceAtMs, slackEdited.sourceQuote), (null, null, null));
    });

    test('unticking a Slack channel, making a Slack user Private, and deleting a Slack message clear their Overview lines', () async {
      final a = r.amit();
      r.chats.connect(const SlackAccount(teamId: 'T1', teamName: 'Team', userId: 'U0'));
      r.chats.addSource(const SlackChannel(id: 'C1', name: 'general', type: SlackChannelType.channel), name: 'general');
      final cp = r.chats.savePerson(const SlackUser(id: 'U1', name: 'Amit Shah'), e164: '+919800000000');
      final srcId = r.chats.sources().single.id;
      r.chats.commitRead(
        srcId,
        facts: [
          NewChatFact(
            chatPersonId: cp.id,
            messageId: '1700.1',
            sentAtMs: ten,
            byUser: false,
            kind: 'change',
            owedBy: OwedBy.other,
            what: 'Deliver the website',
            dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 18)),
            quote: 'Moving delivery to Friday on Slack',
            confidence: 0.9,
            about: DealRef.call(a.promise),
            key: 'slack:T1:C1:1700.1:0',
          ),
        ],
        rereadIds: const {},
        readTo: '1700.1',
        comparedUpto: 0,
      );
      r.overview([
        ('who', 'Makes the website', 'C1'),
        ('change', 'They moved delivery to Friday', 'P1'),
      ]);
      await OverviewBuilder(r.m, r.llm, clock: r.clock).build(a.person, StandIns(names: hiddenNames(r.m, r.contacts)));
      expect(r.overviews.lines(a.person).map((l) => (l.app, l.sourceQuote)), [
        (null, null),
        (ChatApp.slack, 'Moving delivery to Friday on Slack'),
      ]);
      expect(briefForNumber(r.m, '9800000000').lastCallLine, 'They moved delivery to Friday');

      // Untick the Slack channel.
      r.chats.removeSource('C1');
      expect(r.overviews.lines(a.person).map((l) => l.text), ['Makes the website']);
      expect(briefForNumber(r.m, '9800000000').lastCallLine, isNot('They moved delivery to Friday'));
      expect(r.m.db.select('SELECT 1 FROM person_overview WHERE person_id = ?', [a.person]), isEmpty);

      // Re-add and test forgetPrivate.
      r.chats.addSource(const SlackChannel(id: 'C1', name: 'general', type: SlackChannelType.channel), name: 'general');
      final cp2 = r.chats.savePerson(const SlackUser(id: 'U1', name: 'Amit Shah'), e164: '+919800000000');
      final srcId2 = r.chats.sources().single.id;
      r.chats.commitRead(
        srcId2,
        facts: [
          NewChatFact(
            chatPersonId: cp2.id,
            messageId: '1700.2',
            sentAtMs: ten + 1000,
            byUser: false,
            kind: 'change',
            owedBy: OwedBy.other,
            what: 'Deliver the website',
            dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 18)),
            quote: 'Private Slack quote',
            confidence: 0.9,
            about: DealRef.call(a.promise),
            key: 'slack:T1:C1:1700.2:0',
          ),
        ],
        rereadIds: const {},
        readTo: '1700.2',
        comparedUpto: 0,
      );
      r.overview([('who', 'Makes the website', 'C1'), ('change', 'Private Slack update', 'P1')]);
      await OverviewBuilder(r.m, r.llm, clock: r.clock).build(a.person, StandIns(names: hiddenNames(r.m, r.contacts)));
      expect(r.overviews.lines(a.person), hasLength(2));
      r.chats.forgetPrivate('U1');
      expect(r.overviews.lines(a.person).map((l) => l.text), ['Makes the website']);

      // Deleted Slack message via commitRead rereadIds.
      final cp3 = r.chats.savePerson(const SlackUser(id: 'U1', name: 'Amit Shah'), e164: '+919800000000');
      r.chats.commitRead(
        srcId2,
        facts: [
          NewChatFact(
            chatPersonId: cp3.id,
            messageId: '1700.3',
            sentAtMs: ten + 2000,
            byUser: false,
            kind: 'change',
            owedBy: OwedBy.other,
            what: 'Deliver the website',
            dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 18)),
            quote: 'Soon deleted Slack quote',
            confidence: 0.9,
            about: DealRef.call(a.promise),
            key: 'slack:T1:C1:1700.3:0',
          ),
        ],
        rereadIds: const {},
        readTo: '1700.3',
        comparedUpto: 0,
      );
      r.overview([('who', 'Makes the website', 'C1'), ('change', 'Soon deleted update', 'P1')]);
      await OverviewBuilder(r.m, r.llm, clock: r.clock).build(a.person, StandIns(names: hiddenNames(r.m, r.contacts)));
      expect(r.overviews.lines(a.person), hasLength(2));
      r.chats.commitRead(srcId2, facts: const [], rereadIds: {'1700.3'}, readTo: '1700.3', comparedUpto: 0);
      expect(r.overviews.lines(a.person).map((l) => l.text), ['Makes the website']);
    });

    test('the call read again keeps what a later message changed', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      await r.sync.run();
      // What the ingest commit does with a better reading of the call.
      r.m.db.execute('UPDATE promise SET amount_paise = ?, due_at = ? WHERE id = ?', [4 * lakh, endOfIstDayMs(DateTime.utc(2026, 12, 17)), a.promise]);
      resettleAfterCall(r.m, a.promise);
      expect(r.terms(a.promise), '₹4,00,000 by 18 Dec');
      expect(r.chats.history(DealRef.call(a.promise)).map((v) => formatDay(v.dueAt!)), ['17 Dec', '18 Dec']);
    });
  });

  group('when messages are read', () {
    test('an amount or a date at once; the rest in groups of 15 minutes, or when the page opens', () async {
      final a = r.amit();
      r.noFacts();
      await r.sync.run(); // Starts the 15 minutes.
      r.llm.requests.clear();
      r.take('Amit Shah', [('website ka kaam chal raha hai', ten)]);
      r.clock.advance(const Duration(minutes: 1));
      expect((await r.sync.run()).messages, 0);
      r.take('Amit Shah', [('website ka kaam chal raha hai', ten), ('kal milte hain', ten + 1000)]);
      expect((await r.sync.run()).messages, 2);
      r.take('Amit Shah', [('photo bhej do design ka', ten + 2000)]);
      expect((await r.sync.run()).messages, 0);
      expect((await r.sync.run(personId: a.person)).messages, 1);
      r.take('Amit Shah', [('logo bhi chahiye', ten + 3000)]);
      r.clock.advance(const Duration(minutes: 10));
      expect((await r.sync.run()).messages, 0, reason: 'still well before the 15-minute group');
      r.clock.advance(const Duration(minutes: 4, seconds: 30));
      expect((await r.sync.run()).messages, 1, reason: 'Guard periodic tick at 14:30 after startup read is not skipped');
      r.llm.requests.clear();
      r.take('Amit Shah', [('ok', ten + 4000), ('👍', ten + 5000)]);
      r.clock.advance(const Duration(minutes: 15));
      await r.sync.run();
      expect(r.llm.requests, isEmpty, reason: 'small talk costs nothing');
    });

    test('a failed AI request skips nothing', () async {
      r.amit();
      r.take('Amit Shah', [('kal 5 lakh', ten)]);
      r.llm.enqueueError(ApiError(500, 'x', retryable: true));
      expect((await r.sync.run()).status, WhatsAppCheck.failed);
      r.noFacts();
      expect((await r.sync.run()).messages, 1);
      expect((await r.sync.run()).messages, 0);
    });

    test('turning WhatsApp off during a check stops remaining chats, linkLate, Overviews and writes', () async {
      final a = r.amit();
      final kp = r.mem.person(name: 'Kavita');
      r.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919811111111', ?)", [kp]);
      final kc = r.mem.call(kp, istMs(2026, 12, 15, 19), e164: '+919811111111');
      r.m.db.execute('UPDATE call SET ended_at = started_at + 60000, duration_s = 60 WHERE id = ?', [kc]);

      r.take('Amit Shah', [('Friday now, 5.2 lakh', ten)]);
      r.take('Kavita', [('Monday 3 lakh', ten + 1000)]);

      var calls = 0;
      r.llm.responder = (q) {
        calls++;
        r.store.setOn(false);
        return ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode({
            'facts': [r.fact(0, 'Friday now, 5.2 lakh', due: 'Friday', date: '2026-12-18', about: a.promise)],
          }),
        );
      };
      final res = await r.sync.run();
      expect(res.status, WhatsAppCheck.off);
      expect(calls, 1, reason: 'second chat, linkLate and Overviews must not be sent');
      expect(r.count('chat_fact'), 0, reason: 'in-flight answer must not be committed after turn off');
      expect(r.overviews.lines(a.person), isEmpty);
      expect(r.store.chatsToRead(), hasLength(2), reason: 'messages were not marked read');
    });

    test('turning WhatsApp off during Overview build stops before the next Person and saves nothing', () async {
      final a = r.amit();
      final kp = r.mem.person(name: 'Kavita');
      r.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919811111111', ?)", [kp]);
      final kc = r.mem.call(kp, istMs(2026, 12, 15, 19), e164: '+919811111111');
      r.m.db.execute("UPDATE call SET ended_at = started_at + 60000, duration_s = 60, summary_en = ? WHERE id = ?", [
        jsonEncode(['Kavita, tiles', 'Red tiles', 'Send sample']),
        kc,
      ]);
      // Mark messages already read so sync goes straight to Overviews.
      r.take('Amit Shah', [('ok', ten)]);
      r.take('Kavita', [('ok', ten)]);

      var calls = 0;
      r.llm.responder = (q) {
        calls++;
        r.store.setOn(false);
        return ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode({
            'lines': [
              {'kind': 'who', 'text': 'Web designer', 'source': 'C1'},
            ],
          }),
        );
      };
      final res = await r.sync.run();
      expect(res.status, WhatsAppCheck.off);
      expect(calls, 1);
      expect(r.overviews.lines(a.person), isEmpty);
      expect(r.overviews.lines(kp), isEmpty);
    });
  });

  group('Overview', () {
    Future<void> build(List<(String, String, String)> lines, {String text = 'Friday now, 5.2 lakh'}) async {
      r.take('Amit Shah', [(text, ten)]);
      r.facts([]);
      r.overview(lines);
      await r.sync.run();
    }

    test('short lines in order, each with its source', () async {
      final a = r.amit();
      await build([
        ('change', 'They say 5.2 lakh now', 'M1'),
        ('who', '[Person 1] makes your website', 'C1'),
        ('status', 'Delivery is due 17 Dec for ₹4,50,000', 'P1'),
      ]);
      final l = r.overviews.lines(a.person);
      expect(l.map((x) => (x.kind, x.text)), [
        (OverviewKind.who, 'Amit Shah makes your website'),
        (OverviewKind.status, 'Delivery is due 17 Dec for ₹4,50,000'),
        (OverviewKind.change, 'They say 5.2 lakh now'),
      ]);
      expect((l[0].callId != null, l[0].app), (true, null));
      expect((l[2].app, l[2].sourceQuote), (ChatApp.whatsapp, 'Friday now, 5.2 lakh'));
    });

    test('made-up numbers, unknown sources, private subjects and "you agreed" are dropped', () async {
      final a = r.amit();
      await build([
        ('status', 'They owe 7 lakh', 'C1'),
        ('who', 'A friend', 'C9'),
        ('topics', 'His wife is in hospital', 'C1'),
        ('change', 'You agreed to 5.2 lakh', 'M1'),
        ('who', '[Person 7] is the boss', 'C1'),
        ('topics', 'You talk about the website', 'C1'),
      ]);
      expect(r.overviews.lines(a.person).map((l) => l.text), ['You talk about the website']);
    });

    test("the User's own words stay, and a removed line never comes back", () async {
      final a = r.amit();
      await build([('who', 'Web designer', 'C1'), ('topics', 'You talk about the website', 'C1')]);
      final l = r.overviews.lines(a.person);
      r.overviews.edit(l[0], 'Old school friend');
      r.overviews.remove(l[1]);
      r.clock.advance(const Duration(minutes: 20));
      r.take('Amit Shah', [('logo bhi bana dunga', ten + 1000)]);
      r.facts([]);
      r.overview([('who', 'Old school friend', 'C1'), ('topics', 'You talk about the website.', 'C1'), ('change', 'They will make the logo too', 'M2')]);
      await r.sync.run();
      expect(r.overviews.lines(a.person).map((x) => x.text), ['Old school friend', 'They will make the logo too']);
    });

    test('removing or editing a line while the Overview is being rebuilt still wins', () async {
      final a = r.amit();
      await build([('who', 'Web designer', 'C1'), ('topics', 'You talk about the website', 'C1')]);
      final before = r.overviews.lines(a.person);
      r.clock.advance(const Duration(minutes: 20));
      r.take('Amit Shah', [('logo bhi bana dunga', ten + 1000)]);
      // First AI call extracts facts; second builds the Overview while the User edits line 0 and removes line 1.
      var step = 0;
      r.llm.responder = (q) {
        if (step++ == 0) return ChatResult(message: const {}, toolCalls: const [], content: jsonEncode({'facts': <Object>[]}));
        r.overviews.edit(before[0], 'Old school friend');
        r.overviews.remove(before[1]);
        return ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode({
            'lines': [
              {'kind': 'who', 'text': 'Web designer', 'source': 'L1'},
              {'kind': 'topics', 'text': 'You talk about the website.', 'source': 'C1'},
              {'kind': 'change', 'text': 'They will make the logo too', 'source': 'M2'},
            ],
          }),
        );
      };
      await r.sync.run();
      expect(r.overviews.lines(a.person).map((x) => x.text), ['Old school friend', 'They will make the logo too']);
    });

    test('editing a line after a rebuild replaced its row id still saves the edit', () async {
      final a = r.amit();
      await build([('who', 'Web designer', 'C1'), ('topics', 'You talk about the website', 'C1')]);
      // Keep a user line so SQLite allocates fresh ids on the rebuild.
      final initial = r.overviews.lines(a.person);
      r.overviews.edit(initial[1], 'Website project');
      final staleLine = initial[0];
      // A rebuild finishes while the edit dialog is open, replacing the unedited row's id.
      r.clock.advance(const Duration(minutes: 20));
      r.take('Amit Shah', [('logo bhi bana dunga', ten + 1000)]);
      r.facts([]);
      r.overview([('who', 'Web designer', 'C1'), ('change', 'They will make the logo too', 'M2')]);
      await r.sync.run();
      expect(r.overviews.lines(a.person).where((l) => l.id == staleLine.id), isEmpty);
      // Saving the edit from the open dialog must still keep the User's words without duplicating the old line.
      r.overviews.edit(staleLine, 'Our web developer');
      final after = r.overviews.lines(a.person);
      expect(after.map((l) => l.text), ['Our web developer', 'Website project', 'They will make the logo too']);
      expect(after.first.byUser, isTrue);

      // Also when the rebuild removed the old wording completely (no matching AI line left).
      final third = after.last;
      r.clock.advance(const Duration(minutes: 20));
      r.take('Amit Shah', [('invoice bhej diya', ten + 2000)]);
      r.facts([]);
      r.overview([('status', 'Invoice sent', 'M3')]);
      await r.sync.run();
      r.overviews.edit(third, 'Will send the logo');
      expect(r.overviews.lines(a.person).map((l) => l.text), contains('Will send the logo'));
    });

    test('is built from saved call summaries alone, once', () async {
      final a = r.amit();
      r.overview([('who', 'Web designer', 'C1')]);
      final b = OverviewBuilder(r.m, r.llm, clock: r.clock);
      final names = StandIns(names: hiddenNames(r.m, r.contacts));
      expect(await b.build(a.person, names), isTrue);
      expect(await b.build(a.person, names), isFalse, reason: 'nothing new costs nothing');
      expect(r.sent, isNot(contains('Amit')));
    });

    group('an answer that cannot be used', () {
      late int amit;
      Future<bool> build() => OverviewBuilder(r.m, r.llm, clock: r.clock).build(amit, StandIns(names: hiddenNames(r.m, r.contacts)));
      Future<bool> unusable() {
        r.llm..enqueueText('sorry')..enqueueText('sorry');
        return build();
      }

      setUp(() => amit = r.amit().person);

      test('is tried again, and the old lines stay until then', () async {
        r.overview([('who', 'Web designer', 'C1')]);
        await build();
        r.mem.call(amit, ten);
        r.m.db.execute("UPDATE call SET summary_en = '[\"Logo\"]' WHERE started_at = ?", [ten]);
        expect(await unusable(), isFalse);
        expect(r.overviews.lines(amit).single.text, 'Web designer');
        r.overview([('topics', 'You talk about the logo', 'C1')]);
        expect(await build(), isTrue);
        expect(r.overviews.lines(amit).single.text, 'You talk about the logo');
        expect(await build(), isFalse);
      });

      test('is tried three times at most, until there is something new', () async {
        for (var i = 0; i < 3; i++) {
          await unusable();
        }
        expect(await build(), isFalse);
        expect(r.llm.requests, hasLength(6));
        r.mem.call(amit, ten);
        r.m.db.execute("UPDATE call SET summary_en = '[\"Logo\"]' WHERE started_at = ?", [ten]);
        await unusable();
        r.overview([('topics', 'You talk about the logo', 'C1')]);
        expect(await build(), isTrue);
      });

      test('something new starts a fresh set of three tries', () async {
        for (var i = 0; i < 2; i++) {
          await unusable();
        }
        r.mem.call(amit, ten);
        r.m.db.execute("UPDATE call SET summary_en = '[\"Logo\"]' WHERE started_at = ?", [ten]);
        for (var i = 0; i < 3; i++) {
          expect(await unusable(), isFalse);
        }
        expect(r.llm.requests, hasLength(10));
        expect(await build(), isFalse);
        expect(r.llm.requests, hasLength(10));
      });

      test('is not an empty answer, which is final', () async {
        r.overview([]);
        expect(await build(), isTrue);
        expect(await build(), isFalse);
        expect(r.llm.requests, hasLength(1));
      });
    });
  });

  group('beside the calls', () {
    /// Amit moves the date and names another price in one message.
    Future<({int person, int promise})> moved() async {
      final a = r.amit();
      const text = 'Friday now, and it will be 5.2 lakh. Kavita 9811111111 will collect';
      r.take('Amit Shah', [(text, ten)]);
      r.facts([r.fact(0, 'Friday now, and it will be 5.2 lakh', amount: '5.2 lakh', paise: 52 * lakh ~/ 10, due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([('status', 'Delivery moved to 18 Dec', 'M1')]);
      final res = await r.sync.run();
      expect((res.changed, res.newTerms), (1, 1), reason: 'the alert counts both');
      return a;
    }

    /// The User agrees on 4.9 lakh on a call two hours later.
    int agreed(int person) {
      final c = r.mem.call(person, ten + 7200000);
      r.m.db.execute('UPDATE call SET ended_at = started_at + 60000, duration_s = 60 WHERE id = ?', [c]);
      r.mem.promise(c, person, owedBy: 'other', what: 'Deliver the website', amountPaise: 49 * lakh ~/ 10, dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 18)));
      return c;
    }

    test('the ring card says where things stand and what moved, without the AI', () async {
      await moved();
      final asked = r.llm.requests.length;
      final b = briefForNumber(r.m, '9800000000');
      expect(b.lastCallLine, 'Delivery moved to 18 Dec');
      expect([...b.owedToYou, ...b.youOwe].join(' | '), contains('WhatsApp, 16 Dec'));
      expect(r.llm.requests.length, asked);
    });

    test('a call after the Overview was built is what the ring card says, but for the words of the User', () async {
      final a = await moved();
      final c = r.mem.call(a.person, ten + 7200000);
      r.m.db.execute('UPDATE call SET summary_en = ? WHERE id = ?', [jsonEncode(['Amit Shah', 'The website is cancelled', 'Nothing more']), c]);
      PersonRefresher(r.m, r.clock).refresh(a.person);
      expect(briefForNumber(r.m, '9800000000').lastCallLine, '16 Dec: The website is cancelled');

      final line = r.overviews.lines(a.person).single;
      r.overviews.edit(line, 'Waiting for the refund');
      expect(briefForNumber(r.m, '9800000000').lastCallLine, 'Waiting for the refund');
    });

    test('a moved Promise is news for a day, and a second check has none', () async {
      final a = await moved();
      expect(r.chats.movedSince(ten - 1).map((x) => (x.deal, x.what)), [(DealRef.call(a.promise), 'Deliver the website')]);
      expect(r.chats.movedSince(ten + 1), isEmpty);
      final again = await r.sync.run();
      expect((again.changed, again.newTerms), (0, 0));
    });

    test('what a later call changed from WhatsApp', () async {
      final a = await moved();
      final c = agreed(a.person);
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': a.promise, 'about_confidence': 0.95}]});
      r.noFacts();
      await r.sync.run();
      final x = callChanges(r.chats, c, day: formatDay).single;
      expect((x.app, x.before, x.after), (ChatApp.whatsapp, '₹5,20,000', '₹4,90,000'));
    });

    test('Ask reads and cites a message, and hides who and which number it names', () async {
      await moved();
      final llm = FakeLlmClient();
      final index = BlobScanIndex(r.m);
      final ask = AskService(
        db: r.m,
        index: index,
        embeddings: FakeEmbeddingApi(),
        llm: llm,
        connectivity: FakeConnectivity(),
        clock: r.clock,
        contacts: () async => r.contacts,
      );
      final key = ChatSearch(r.m).find(query: 'website').single.key;
      llm
        ..enqueueToolCalls([
          {'name': 'search_messages', 'args': {'query': 'website price'}},
        ])
        ..enqueueText('Amit now says 5.2 lakh, and [Person 1] will collect [[$key]].');
      final a = await ask.ask('what did Amit say about the price?').answer;
      expect(a.outcome, AskOutcome.answered);
      final cited = a.citations.single;
      expect((cited.kind, cited.message!.label), (CitationKind.message, 'Amit Shah · WhatsApp · 16 Dec'));
      expect(a.text, contains('Kavita will collect'));
      final sent = llm.requests.map((q) => jsonEncode(q.messages)).join();
      expect(sent, contains('5.2 lakh'));
      for (final secret in ['Kavita', '9811111111']) {
        expect(sent, isNot(contains(secret)), reason: secret);
      }

      // Kept in Ask history until WhatsApp is deleted.
      final history = AskHistory(r.m);
      history.add(AskTurnRecord(conversationId: 'c', question: 'q', createdAt: r.clock.nowMs(), answer: askTurnAnswerOf(a)));
      expect(history.resolve(history.conversation('c').single).messages.single.key, key);
      r.store.deleteAll();
      expect(history.conversation('c'), isEmpty);
    });

    test('a sentence from a message is not compared with a call that has the same number', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Paint the balcony cream, keep the kitchen cabinets white and buy brass handles from the market', ten)]);
      final id = int.parse(ChatSearch(r.m).find().single.key.substring(2));
      r.m.db.execute(
        'INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
        "SELECT ?, id, person_id, 0, 0, 0, 0, 1000, 'The website is ready by Thursday' FROM call WHERE person_id = ?",
        [id, a.person],
      );
      final llm = FakeLlmClient();
      final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
      Future<String> answer(String text) async {
        llm
          ..enqueueToolCalls([
            {'name': 'search_messages', 'args': {'query': 'balcony'}},
            {'name': 'get_last_calls', 'args': {'person_id': a.person}},
          ])
          ..enqueueText(text);
        return (await ask.ask('what did Amit say?').answer).text;
      }

      const website = 'The website is ready by Thursday';
      const paint = 'He wants the balcony painted cream, white kitchen cabinets kept, and brass handles bought from the local market nearby';
      expect(await answer('$website [[p:$id]]. $paint [[m:$id]].'), '$website. $paint.');
      expect(await answer('$website [[p:$id]]. $paint [[p:$id]][[m:$id]].'), '$website. $paint.');
      expect(await answer('$website [[p:$id]]. $paint [[p:$id]].'), '$website.');
      expect(await answer('$website [[p:$id]]. $paint [[p:$id]][[m:999]].'), '$website.');
    });

    test('Ask uses restored message details only in local keyword matching', () async {
      await moved();
      final embeddings = FakeEmbeddingApi();
      final seed = AskSeed(r.m, embeddings: embeddings);
      final callId = r.m.db.select('SELECT id FROM call').single['id'] as int;
      final passageId = seed.passage(callId: callId, idx: 0, textOriginal: 'Kavita', embed: false);
      final notes = seed.note(sections: [(null, '9811111111')]);
      final llm = FakeLlmClient();
      final ask = AskService(
        db: r.m,
        index: BlobScanIndex(r.m),
        embeddings: embeddings,
        llm: llm,
        connectivity: FakeConnectivity(),
        clock: r.clock,
        contacts: () async => r.contacts,
      );
      final key = ChatSearch(r.m).find(query: 'website').single.key;
      llm
        ..enqueueToolCalls([
          {'name': 'search_messages', 'args': {'query': 'website price'}},
        ])
        ..enqueueToolCalls([
          {'name': 'search_calls', 'args': {'query': '[Person 1] dispatch'}},
          {'name': 'search_notes', 'args': {'query': '[Phone 1] collection'}},
          {'name': 'search_notes', 'args': {'query': '[Phone 1]'}},
        ])
        ..enqueueText('The price is 5.2 lakh [[$key]].');
      final answer = await ask.ask('What did Amit say about the price?').answer;
      expect(answer.outcome, AskOutcome.answered);
      expect(answer.offline, isFalse);
      final message = llm.requests[1].messages.singleWhere((m) => m['role'] == 'tool')['content'] as String;
      expect(message, contains('[Person 1]'));
      expect(message, contains('[Phone 1]'));

      final results = [
        for (final m in llm.requests[2].messages.where((m) => m['role'] == 'tool').skip(1))
          jsonDecode(m['content'] as String) as Map<String, dynamic>,
      ];
      expect((results[0]['results'] as List).map((p) => p['passage_id']), contains(passageId));
      for (final result in results.skip(1)) {
        expect((result['notes'] as List).map((n) => n['note_section_id']), notes);
      }
      final sent = embeddings.batches.expand((batch) => batch);
      expect(sent, hasLength(2));
      expect(sent.first, endsWith('\nQuery: dispatch'));
      expect(sent.last, endsWith('\nQuery: collection'));
    });

    test('a draft holds the real words, and the AI never gets them back', () async {
      final a = await moved();
      final llm = FakeLlmClient();
      final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
      llm
        ..enqueueToolCalls([
          {'name': 'search_messages', 'args': {'query': 'website price'}},
        ])
        ..enqueueToolCalls([
          {'name': 'draft_message', 'args': {'person_id': a.person, 'channel': 'whatsapp', 'body_en': 'I will call [Person 1] on [Phone 1].'}},
          {'name': 'draft_message', 'args': {'person_id': a.person, 'channel': 'whatsapp', 'body_en': 'I will call [Person 1] on 9822222222.'}},
        ])
        ..enqueueText('Done.');
      final answer = await ask.ask('Send Amit a message that I will call who collects').answer;
      expect((answer.drafts.single as MessageDraft).body, 'I will call Kavita on 9811111111.');
      final sent = llm.requests.map((q) => jsonEncode(q.messages)).join();
      expect(sent, contains('an amount nobody said: 9822222222'));
      for (final secret in ['Kavita', '9811111111']) {
        expect(sent, isNot(contains(secret)), reason: secret);
      }
    });

    test('an amount from a message may be repeated in a draft, an invented one may not', () async {
      final a = await moved();
      for (final (tool, args) in [
        ('search_messages', {'query': 'website price'}),
        ('get_promises', {'person_id': a.person}),
      ]) {
        final llm = FakeLlmClient();
        final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
        Map<String, Object?> draft(String body) =>
            {'name': 'draft_message', 'args': {'person_id': a.person, 'channel': 'whatsapp', 'body_en': body}};
        llm
          ..enqueueToolCalls([
            {'name': tool, 'args': args},
          ])
          ..enqueueToolCalls([draft('You asked for ₹5,30,000.'), draft('You asked for ₹5,20,000.')])
          ..enqueueText('Done.');
        final answer = await ask.ask('Draft a message to Amit about the price he wrote').answer;
        expect([for (final d in answer.drafts) (d as MessageDraft).body], ['You asked for ₹5,20,000.'], reason: tool);
      }
    });

    test('an Overview line from messages stays off the online AI after the messages are gone', () async {
      final a = r.amit();
      Future<String> contact() async {
        final llm = FakeLlmClient()
          ..enqueueToolCalls([
            {'name': 'get_contact', 'args': {'person_id': a.person}},
          ])
          ..enqueueText('Done.');
        final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
        await ask.ask('Who is Amit?').answer;
        return llm.requests.last.messages.last['content'] as String;
      }

      PersonRefresher(r.m, r.clock).refresh(a.person);
      expect(await contact(), contains('Delivery by Thursday'), reason: 'a brief from calls alone is sent');

      // As the 30 day sweep leaves it: no message, no fact, and no message id.
      r.m.db.execute(
        "INSERT INTO overview_line(person_id, idx, kind, text, chat_kind, source_at) VALUES (?, 0, 'status', 'Kavita collects it, call 9811111111', 'whatsapp', ?)",
        [a.person, ten],
      );
      PersonRefresher(r.m, r.clock).refresh(a.person);
      expect(briefForNumber(r.m, '9800000000').lastCallLine, contains('Kavita'));
      final sent = await contact();
      expect(sent, contains('Amit Shah'));
      for (final secret in ['Kavita', '9811111111']) {
        expect(sent, isNot(contains(secret)), reason: secret);
      }
    });

    // Run with TZ=Asia/Singapore as well: the end of a day in India is past
    // midnight there.
    test("Ask gives the day a message set as India's, whatever the phone's zone", () async {
      final a = r.amit();
      r.take('Amit Shah', [('I will send the logo by Friday', ten)]);
      r.facts([
        {...r.fact(0, 'by Friday', kind: 'promise', due: 'by Friday', date: '2026-12-18'), 'what': 'Send the logo'},
      ]);
      r.overview([]);
      await r.sync.run();
      final llm = FakeLlmClient();
      final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
      llm
        ..enqueueToolCalls([
          {'name': 'get_promises', 'args': {'person_id': a.person, 'due_before': '2026-12-18'}},
          {'name': 'get_promises', 'args': {'person_id': a.person, 'due_before': '2026-12-17'}},
        ])
        ..enqueueText('Amit will send the logo by 18 December [[f:${r.chats.openPromises().single.id}]].');
      final answer = await ask.ask('What is Amit sending me?').answer;
      final dueDates = [
        for (final m in llm.requests[1].messages.where((m) => m['role'] == 'tool'))
          [for (final p in (jsonDecode(m['content'] as String) as Map)['promises'] as List) (p as Map)['due_date']],
      ];
      expect(dueDates, [
        ['2026-12-17', '2026-12-18'],
        ['2026-12-17'],
      ]);
      expect(answer.unverifiedNumbers, isEmpty);
    });

    test('with no messages, Ask works as before', () async {
      r.amit();
      final llm = FakeLlmClient()..enqueueText('I could not find that.');
      final ask = AskService(db: r.m, index: BlobScanIndex(r.m), embeddings: FakeEmbeddingApi(), llm: llm, clock: r.clock, contacts: () async => r.contacts);
      await ask.ask('what did Amit say about the price?').answer;
      expect(jsonEncode(llm.requests.first.tools), isNot(contains('search_messages')));
    });

    test('unusable AI answers leave WhatsApp messages unread, preserve edits, and give up after 3 tries', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.llm
        ..enqueueText('cut off')
        ..enqueueText('cut off');
      expect((await r.sync.run()).status, WhatsAppCheck.failed);
      expect(r.store.chatsToRead(), hasLength(1), reason: 'messages stayed unread');
      // Next run succeeds.
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      expect((await r.sync.run()).status, WhatsAppCheck.done);
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');

      // Edit the message, then fail 3 times with unusable JSON: Promise stays and batch is skipped on try 3.
      r.clock.advance(const Duration(minutes: 5));
      r.take('Amit Shah', [('Saturday now', ten)]);
      for (var i = 0; i < 2; i++) {
        r.llm
          ..enqueueText('cut off')
          ..enqueueText('cut off');
        expect((await r.sync.run()).status, WhatsAppCheck.failed);
        expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
        // More messages do not start the count again.
        r.take('Amit Shah', [('Any news $i', ten + (i + 1) * 60000)]);
      }
      r.llm
        ..enqueueText('cut off')
        ..enqueueText('cut off');
      r.overview([]);
      expect((await r.sync.run()).status, WhatsAppCheck.done);
      expect(r.store.chatsToRead(), isEmpty);
      expect(r.terms(a.promise), '₹4,50,000 by 18 Dec');
    });

    test('ChatSearch keeps original terms from promise_start for moved chat Promises', () async {
      final a = r.amit();
      r.m.db.execute("UPDATE promise SET status = 'done' WHERE id = ?", [a.promise]);
      r.take('Amit Shah', [('I will send the logo on Friday', ten), ('sorry, Monday now', ten + 60000)]);
      r.facts([
        {...r.fact(0, 'logo on Friday', kind: 'promise', due: 'Friday', date: '2026-12-18'), 'what': 'Send logo'},
        {...r.fact(1, 'Monday now', kind: 'change', due: 'Monday', date: '2026-12-21'), 'what': 'Send logo', 'about_m': 0, 'about_confidence': 0.95},
      ]);
      r.overview([]);
      await r.sync.run();
      final hits = ChatSearch(r.m).find(personId: a.person);
      expect(hits, hasLength(2));
      expect(hits[0].dates.map(formatDay), ['18 Dec']);
      expect(hits[1].dates.map(formatDay), ['21 Dec']);
    });

    test('removing a chat app reverts auto-moved dates even when another message was accepted on the same Promise', () async {
      final a = r.amit();
      // Message 1 moves date by itself (Thu 17 Dec -> Mon 21 Dec).
      // Message 2 offers 5.2 lakh, which the User accepts.
      r.take('Amit Shah', [('Monday now', ten), ('5.2 lakh lagega', ten + 60000)]);
      r.facts([
        r.fact(0, 'Monday now', due: 'Monday', date: '2026-12-21', about: a.promise),
        r.fact(1, '5.2 lakh lagega', amount: '5.2 lakh', paise: 52 * lakh ~/ 10, about: a.promise),
      ]);
      r.overview([]);
      await r.sync.run();
      r.chats.accept(r.chats.newTerms().single.factId);
      expect(r.terms(a.promise), '₹5,20,000 by 21 Dec');

      // Delete everything from WhatsApp: accepted ₹5,20,000 stays, auto-moved Monday goes back to Thursday.
      r.store.deleteAll();
      expect(r.terms(a.promise), '₹5,20,000 by 17 Dec');
    });

    test('confirming a Possible call Promise lets already-read messages link to it', () async {
      final a = r.amit();
      r.m.db.execute('UPDATE promise SET confidence = 0.4, user_confirmed = 0 WHERE id = ?', [a.promise]);
      r.take('Amit Shah', [('5.2 lakh now', ten)]);
      r.facts([r.fact(0, '5.2 lakh now', kind: 'promise', amount: '5.2 lakh', paise: 52 * lakh ~/ 10)]);
      r.overview([]);
      await r.sync.run();
      expect(r.chats.factsToLink(), isEmpty);

      // Confirming the Possible Promise resets linked_upto so linkLate compares it.
      MemoryStore(r.m, gate: r.gate, clock: r.clock).promises.confirm(a.promise);
      expect(r.chats.factsToLink(), hasLength(1));
      r.llm.enqueueJson({
        'links': [
          {'fact': 0, 'about': a.promise, 'about_confidence': 0.95},
        ],
      });
      await r.sync.run();
      expect(r.chats.newTerms().single.deal, DealRef.call(a.promise));
    });

    test('a later call Promise compared before an older message is read is compared again once that message is read', () async {
      final a = r.amit();
      // Give Amit an older chat fact so laterCallPromises considers his later call.
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([r.fact(0, 'Friday now', due: 'Friday', date: '2026-12-18', about: a.promise)]);
      r.overview([]);
      await r.sync.run();

      // At 10:05 Amit sends a non-urgent message (waits for the 15-min group).
      r.take('Amit Shah', [('I will send the design', ten + 5 * 60000)]);
      // At 10:10 Amit says the same on a call -> P2 is saved.
      final c2 = r.mem.call(a.person, ten + 10 * 60000, e164: '+919800000000');
      final p2 = r.mem.promise(c2, a.person, owedBy: 'other', what: 'Send the design');

      // A non-group run skips Amit's non-urgent message, runs linkLate, and records promise_follow(p2, NULL).
      r.llm.enqueueJson({'links': []});
      await r.sync.run();
      expect(r.chats.laterCallPromises(), isEmpty);

      // 15 minutes later the group run reads the 10:05 message: its insert clears promise_follow(p2, NULL),
      // so linkLate in the same run compares P2 with the new chat Promise and links them.
      r.clock.advance(const Duration(minutes: 15));
      r.facts([{...r.fact(1, 'I will send the design', kind: 'promise'), 'what': 'Send the design'}]);
      r.llm.enqueueJson({
        'links': [
          {'fact': 0, 'about': -(r.m.db.select('SELECT max(id) AS n FROM chat_fact').first['n'] as int) - 1, 'about_confidence': 0.95},
        ],
      });
      r.overview([]);
      await r.sync.run();
      expect(r.chats.openPromises(personId: a.person), isEmpty, reason: 'linked to P2 instead of staying listed twice');
      expect(r.chats.history(DealRef.call(p2)).length, 2);
    });

    test('Overview rebuilds when a draft summary is replaced or an older call summary arrives late', () async {
      final a = r.amit();
      r.m.db.execute('UPDATE call SET summary_is_draft = 1 WHERE person_id = ?', [a.person]);
      final builder = OverviewBuilder(r.m, r.llm, clock: r.clock);
      final names = StandIns(names: hiddenNames(r.m, r.contacts));

      r.overview([('who', 'Draft designer', 'C1')]);
      expect(await builder.build(a.person, names), isTrue);
      expect(builder.isStale(a.person), isFalse);

      // Final digest replaces the draft summary on the same call.
      r.m.db.execute("UPDATE call SET summary_en = '[\"Amit\",\"Final website\",\"Next\"]', summary_is_draft = 0 WHERE person_id = ?", [a.person]);
      expect(builder.isStale(a.person), isTrue);
      r.overview([('who', 'Final designer', 'C1')]);
      expect(await builder.build(a.person, names), isTrue);
      expect(r.overviews.lines(a.person).single.text, 'Final designer');
      expect(builder.isStale(a.person), isFalse);

      // An older call's summary arrives late (started_at earlier than existing call).
      final older = r.mem.call(a.person, istMs(2026, 12, 10, 10), e164: '+919800000000');
      r.m.db.execute("UPDATE call SET summary_en = '[\"Amit\",\"Older deal\",\"Done\"]', summary_is_draft = 0 WHERE id = ?", [older]);
      expect(builder.isStale(a.person), isTrue);
      r.overview([('who', 'Designer with history', 'C1')]);
      expect(await builder.build(a.person, names), isTrue);
      expect(builder.isStale(a.person), isFalse);

      // Legacy 3-part seen row from an older version is not spuriously marked stale.
      r.m.db.execute("UPDATE person_overview SET seen = '${istMs(2026, 12, 15, 18)}/0/0' WHERE person_id = ?", [a.person]);
      expect(builder.isStale(a.person), isFalse);
    });

    test('chat-only Ask answer says messages are gone after 30-day sweep, and deleting one chat app keeps the other', () async {
      final a = r.amit();
      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([]);
      r.overview([]);
      await r.sync.run();
      final waHit = ChatSearch(r.m).find(personId: a.person).single;

      // Also add a Slack channel fact and a second Slack channel fact.
      r.chats.connect(const SlackAccount(teamId: 'T1', teamName: 'Team', userId: 'U0'));
      r.chats.addSource(const SlackChannel(id: 'C1', name: 'general', type: SlackChannelType.channel), name: 'general');
      r.chats.addSource(const SlackChannel(id: 'C2', name: 'design', type: SlackChannelType.channel), name: 'design');
      final cp = r.chats.savePerson(const SlackUser(id: 'U1', name: 'Amit Shah'), e164: '+919800000000');
      final src1 = r.chats.sources().firstWhere((s) => s.externalId == 'C1').id;
      final src2 = r.chats.sources().firstWhere((s) => s.externalId == 'C2').id;
      r.chats.commitRead(
        src1,
        facts: [
          NewChatFact(
            chatPersonId: cp.id,
            messageId: '1700.1',
            sentAtMs: ten,
            byUser: false,
            kind: 'promise',
            owedBy: OwedBy.other,
            what: 'Send invoice',
            quote: 'Invoice from C1',
            confidence: 0.9,
            key: 'slack:T1:C1:1700.1:0',
          ),
        ],
        rereadIds: const {},
        readTo: '1700.1',
        comparedUpto: 0,
      );
      r.chats.commitRead(
        src2,
        facts: [
          NewChatFact(
            chatPersonId: cp.id,
            messageId: '1700.2',
            sentAtMs: ten + 1000,
            byUser: false,
            kind: 'promise',
            owedBy: OwedBy.other,
            what: 'Send mockup',
            quote: 'Mockup from C2',
            confidence: 0.9,
            key: 'slack:T1:C2:1700.2:0',
          ),
        ],
        rereadIds: const {},
        readTo: '1700.2',
        comparedUpto: 0,
      );
      final allHits = {for (final h in ChatSearch(r.m).find(personId: a.person)) h.text: h};
      final c1Hit = allHits['Invoice from C1']!;
      final c2Hit = allHits['Mockup from C2']!;

      final history = AskHistory(r.m);
      void saveTurn(String conv, ChatMessageHit h) => history.add(
        AskTurnRecord(
          conversationId: conv,
          question: 'q $conv',
          createdAt: r.clock.nowMs(),
          answer: AskTurnAnswer(
            status: AskTurnStatus.answered,
            answerText: 'He wrote it [[${h.key}]].',
            evidencePeople: [a.person],
            fingerprints: {h.key: AskHistory.fingerprint(h.evidence)},
          ),
        ),
      );
      saveTurn('wa', waHit);
      saveTurn('c1', c1Hit);
      saveTurn('c2', c2Hit);

      // Unticking C1 deletes only C1's Ask turn; WhatsApp and C2 stay.
      r.chats.removeSource('C1');
      expect(history.conversation('c1'), isEmpty);
      expect(history.conversation('c2'), hasLength(1));
      expect(history.conversation('wa'), hasLength(1));

      // Disconnecting Slack deletes C2's Ask turn; WhatsApp stays.
      r.chats.disconnect();
      expect(history.conversation('c2'), isEmpty);
      expect(history.conversation('wa'), hasLength(1));

      // After 30 days WhatsApp sweep deletes the message; chat-only Ask turn says messages are gone.
      r.clock.advance(const Duration(days: 31));
      r.store.sweep();
      expect(history.resolve(history.conversation('wa').single).text, ResolvedAskTurn.goneMessagesText);

      // Delete everything from WhatsApp still removes the swept WhatsApp Ask turn.
      r.store.deleteAll();
      expect(history.conversation('wa'), isEmpty);
    });

    test('sweep clears overview_line.message_id so a reused message id deleted by another person keeps the Overview line', () async {
      final a = r.amit();
      final kp = r.mem.person(name: 'Kavita');
      r.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919811111111', ?)", [kp]);
      final kc = r.mem.call(kp, istMs(2026, 12, 15, 19), e164: '+919811111111');
      r.m.db.execute('UPDATE call SET ended_at = started_at + 60000, duration_s = 60 WHERE id = ?', [kc]);

      r.take('Amit Shah', [('Friday now', ten)]);
      r.facts([]);
      r.overview([('change', 'They say Friday now', 'M1')]);
      await r.sync.run();
      final originalMsgId = r.overviews.lines(a.person).single.messageId;
      expect(originalMsgId, isNotNull);

      // 30-day sweep deletes Amit's message and clears message_id on his Overview line while keeping its quote.
      r.clock.advance(const Duration(days: 31));
      expect(r.store.sweep(), 1);
      final afterSweep = r.overviews.lines(a.person).single;
      expect(afterSweep.messageId, isNull);
      expect(afterSweep.sourceQuote, 'Friday now');

      // Kavita sends a new message that SQLite assigns the reused rowid, then deletes it for everyone.
      final now = r.clock.nowMs();
      r.take('Kavita', [('hello tiles', now)]);
      final kavitaId = r.m.db.select('SELECT id FROM chat_message').single['id'] as int;
      expect(kavitaId, originalMsgId, reason: 'SQLite reused the swept rowid');
      r.take('Kavita', [('🚫 This message was deleted', now)]);

      // Amit's Overview line is untouched.
      expect(r.overviews.lines(a.person).single.text, 'They say Friday now');
    });
  });
}
