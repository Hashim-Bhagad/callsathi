// Topics: calls about the same thing across People, worked out from what the
// digest already found. And WordRecord: were the dates kept?
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'memory_builders.dart';

typedef Bit = ({String text, List<String> items, List<String> places, String keywords, int? rupees});
Bit bit(String text, {List<String> items = const [], List<String> places = const [], String keywords = '', int? rupees}) =>
    (text: text, items: items, places: places, keywords: keywords, rupees: rupees);

void main() {
  late Mem mem;
  setUp(() => mem = Mem());
  tearDown(() => mem.m.close());

  int day(int d) => istMs(2026, 12, 1, 11) + d * 86400000;

  int talk(int person, int d, List<Bit> bits, {bool sample = false, bool replay = false}) {
    final call = mem.call(person, day(d), sample: sample, replay: replay);
    final db = mem.m.db;
    for (final (i, b) in bits.indexed) {
      db.execute("INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, 'other', ?, ?, ?)",
          [call, i, i * 5000, i * 5000 + 4000, b.text]);
      db.execute(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [call, person, i, i, i, i * 5000, i * 5000 + 4000, b.text, b.text, b.keywords],
      );
      final passage = db.lastInsertRowId;
      void entity(String kind, String raw, [int? paise]) => db.execute(
        'INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit) VALUES (?, ?, ?, ?, ?, ?, ?)',
        [passage, call, i, kind, raw, paise, paise == null ? null : 'paise'],
      );
      for (final x in b.items) {
        entity('item', x);
      }
      for (final x in b.places) {
        entity('place', x);
      }
      if (b.rupees case final r?) entity('amount', '$r rupaye', r * 100);
    }
    return call;
  }

  List<Topic> topics() => readTopics(mem.m);

  test('bits from three People become one topic with a title', () {
    final suresh = mem.person(name: 'Suresh'), priya = mem.person(name: 'Priya'), asad = mem.person(name: 'Asad');
    final a = talk(suresh, 1, [bit('TMT steel is ₹58 per kg.', items: ['TMT steel'], rupees: 58)]);
    final b = talk(priya, 4, [bit('The Baner site needs TMT by Friday.', items: ['TMT'], places: ['Baner'])]);
    final c = talk(asad, 6, [bit('The steel for Baner is unloaded.', items: ['steel'], places: ['Baner'])]);
    final t = topics().single;
    expect(t.title, contains('Baner'));
    expect(t.title.toLowerCase(), anyOf(contains('tmt'), contains('steel')));
    expect(t.callIds, [c, b, a], reason: 'newest first');
    expect(t.people, 3);
    expect(t.bits.last.person, 'Suresh');
    expect(t.bits.last.line, 'TMT steel is ₹58 per kg.');
    expect(t.hasQuotes, isFalse, reason: 'one price is nothing to compare');
  });

  test('a nickname like "tile guy" does not hide tiles, a real nickname still never names a topic', () {
    final ramesh = mem.person(name: 'Ramesh', role: 'tile supplier'), sunita = mem.person(name: 'Sunita');
    mem.m.db.execute("UPDATE person SET aliases_json = '[\"tile guy\", \"tiles\", \"Bunty bhai\"]' WHERE id = ?", [ramesh]);
    talk(ramesh, 1, [bit('The tiles came.', items: ['vitrified tiles'])]);
    talk(sunita, 2, [bit('When do my tiles come?', items: ['tiles'])]);
    expect(topics().single.title, 'Tiles');
    talk(ramesh, 3, [bit('Bunty here.', items: ['Bunty'])]);
    talk(sunita, 4, [bit('Bunty called.', items: ['Bunty'])]);
    expect(topics().map((t) => t.title), ['Tiles']);
  });

  test('one call can be in two topics, and talk without a subject stays with the one before', () {
    final suresh = mem.person(name: 'Suresh'), priya = mem.person(name: 'Priya');
    talk(priya, 0, [bit('Cement came.', items: ['cement'])]);
    talk(priya, 1, [bit('TMT is short.', items: ['TMT'])]);
    final both = talk(suresh, 2, [
      bit('TMT is ₹58.', items: ['TMT'], rupees: 58),
      bit('Yes, by Friday.'),
      bit('Cement is ₹380.', items: ['cement'], rupees: 380),
    ]);
    final all = topics();
    expect(all, hasLength(2));
    final tmt = all.singleWhere((t) => t.title == 'TMT');
    expect([for (final b in tmt.bits) if (b.callId == both) b.passageIdx], [0, 1]);
    expect(all.singleWhere((t) => t.title == 'Cement').callIds, contains(both));
  });

  test('a name, a business word or one weak keyword does not join calls', () {
    final suresh = mem.person(name: 'Suresh'), priya = mem.person(name: 'Priya');
    talk(suresh, 1, [bit('Payment update.', keywords: 'payment update suresh invoice')]);
    talk(priya, 2, [bit('Meeting update.', keywords: 'meeting update suresh drawings')]);
    talk(priya, 3, [bit('Order the item.', items: ['delivery'], keywords: 'delivery')]);
    talk(suresh, 4, [bit('Order the item.', items: ['delivery'], keywords: 'delivery')]);
    expect(topics(), isEmpty);
  });

  test('one shared item is not enough after 45 days, two shared terms are', () {
    final suresh = mem.person(name: 'Suresh'), priya = mem.person(name: 'Priya');
    talk(suresh, 0, [bit('Tiles.', items: ['tiles'])]);
    talk(priya, 60, [bit('Tiles.', items: ['tiles'])]);
    expect(topics(), isEmpty);
    talk(suresh, 100, [bit('Granite at Wakad.', items: ['granite'], places: ['Wakad'])]);
    talk(priya, 160, [bit('Granite at Wakad.', items: ['granite'], places: ['Wakad'])]);
    expect(topics().single.title, 'Granite · Wakad');
  });

  test('an item on one call that is only a keyword on another still joins them', () {
    final ramesh = mem.person(name: 'Ramesh'), priya = mem.person(name: 'Priya'), kumar = mem.person(name: 'Kumar');
    talk(ramesh, 1, [bit('Vitrified tiles are ready.', items: ['vitrified tiles'], keywords: 'tiles vitrified')]);
    talk(priya, 3, [bit('She wants to see tiles.', keywords: 'customer tiles marathi order')]);
    expect(topics().single.title, 'Vitrified tiles');
    // Keywords alone need the same Person, or a third one.
    talk(kumar, 4, [bit('The wiring is done.', keywords: 'electrician wiring')]);
    talk(priya, 5, [bit('Wiring?', keywords: 'electrician wiring')]);
    expect(topics(), hasLength(1));
    talk(kumar, 6, [bit('The wiring is ₹4,000.', keywords: 'electrician wiring', rupees: 4000)]);
    expect(topics(), hasLength(2));
  });

  test('an item said in most calls does not lump them together', () {
    for (var i = 0; i < 12; i++) {
      final p = mem.person(name: 'Buyer$i');
      talk(p, i, [bit('Tile talk.', items: ['tile'], places: [if (i < 2) 'Kothrud'])]);
    }
    final t = topics().single;
    expect(t.callIds, hasLength(2));
    expect(t.title, contains('Kothrud'));
  });

  test('quotes for the same thing are ready to compare, one call per Person', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Mahesh');
    final old = talk(a, 1, [bit('TMT is ₹60 per kg.', items: ['TMT'], rupees: 60)]);
    final now = talk(a, 5, [bit('TMT is ₹58 per kg.', items: ['TMT'], rupees: 58)]);
    final other = talk(b, 6, [bit('TMT is ₹61 per kg.', items: ['TMT'], rupees: 61)]);
    final t = topics().single;
    expect(t.quoteCallIds, [other, now]);
    expect(t.quoteCallIds, isNot(contains(old)));
    final table = compareQuotes(mem.m, t.quoteCallIds, isPrivate: (_) => false);
    expect(table.columns.map((c) => c.supplier), containsAll(['Suresh', 'Mahesh']));
  });

  test('a price for another item on the same call is not the quote for this topic', () {
    final ramesh = mem.person(name: 'Ramesh'), suresh = mem.person(name: 'Suresh');
    final both = talk(ramesh, 1, [
      bit('TMT 60 rupaye kilo.', items: ['TMT'], rupees: 60),
      bit('Binding wire 75 rupaye kilo.', items: ['binding wire'], rupees: 75),
      bit('Sab pe 18% GST extra hai.', items: ['binding wire']),
    ]);
    mem.m.db.execute("UPDATE call SET recap_draft = 'As discussed:\nRate: ₹60 per kg\nRate: ₹75 per kg' WHERE id = ?", [both]);
    final one = talk(suresh, 2, [bit('TMT 62 rupaye kilo, GST included.', items: ['TMT'], rupees: 62)]);
    final tmt = topics().singleWhere((t) => t.title == 'TMT');
    expect(tmt.quoteCallIds, [one, both]);

    final table = compareQuotes(mem.m, tmt.quoteCallIds, turnRanges: tmt.quoteTurnRanges);
    QuoteColumn of(int call) => table.columns.singleWhere((c) => c.callId == call);
    expect(of(both)[QuoteField.unitPrice]?.paise, 6000);
    expect(of(one)[QuoteField.unitPrice]?.paise, 6200);
    expect(of(both)[QuoteField.gst]?.taxRate, 18, reason: 'said once, for the whole call');
    expect(table.unitPrice.lowest, {one}, reason: '₹60 and 18% is ₹70.80');
    // The User picks whole calls on Compare quotes.
    expect(compareQuotes(mem.m, [both]).columns.single[QuoteField.unitPrice]?.paise, 7500);
  });

  test('a later advance does not hide the quote, and the User’s own price is no quote', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Mahesh'), buyer = mem.person(name: 'Priya');
    final quote = talk(a, 1, [bit('TMT is ₹58 per kg.', items: ['TMT'], rupees: 58)]);
    talk(a, 3, [bit('Send ₹5,000 advance for the TMT.', items: ['TMT'], rupees: 5000)]);
    final other = talk(b, 2, [bit('TMT is ₹61 per kg.', items: ['TMT'], rupees: 61)]);
    final sold = talk(buyer, 4, [bit('The User offers TMT at ₹70 per kg.', items: ['TMT'], rupees: 70)]);
    mem.m.db.execute("UPDATE turn SET speaker = 'user' WHERE call_id = ?", [sold]);
    expect(topics().single.quoteCallIds, [other, quote]);
  });

  test('Sample and real calls never mix, and replays are left out', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Mahesh');
    talk(a, 1, [bit('TMT.', items: ['TMT'])]);
    talk(b, 2, [bit('TMT.', items: ['TMT'])], sample: true);
    talk(b, 3, [bit('TMT.', items: ['TMT'])], replay: true);
    expect(topics(), isEmpty);
    talk(a, 4, [bit('TMT.', items: ['TMT'])], sample: true);
    expect(topics().single.isSample, isTrue);
  });

  test('rename, join by the same title, remove and undo', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Priya');
    talk(a, 1, [bit('Sariya.', items: ['sariya'])]);
    final last = talk(b, 2, [bit('Sariya.', items: ['sariya'])]);
    talk(a, 3, [bit('Cement.', items: ['cement'])]);
    talk(b, 4, [bit('Cement.', items: ['cement'])]);
    expect(topics(), hasLength(2));
    for (final t in topics()) {
      renameTopic(mem.m, t, '  Baner  slab ', nowMs: 1);
    }
    var one = topics().single;
    expect((one.title, one.byUser, one.callIds.length), ('Baner slab', true, 4));
    // A new call finds its way in by what it is about.
    talk(a, 5, [bit('Sariya again.', items: ['sariya'])]);
    one = topics().single;
    expect(one.callIds, hasLength(5));
    removeFromTopic(mem.m, one, last, nowMs: 2);
    expect(topics().single.callIds, isNot(contains(last)));
    restoreToTopic(mem.m, one, last, nowMs: 3);
    expect(topics().single.callIds, contains(last));
  });

  test('erasing a Person takes their bits, and the topic when little is left', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Priya');
    talk(a, 1, [bit('TMT.', items: ['TMT'])]);
    talk(b, 2, [bit('TMT.', items: ['TMT'])]);
    mem.m.db.execute('UPDATE call SET pinned = 0');
    renameTopic(mem.m, topics().single, 'Steel', nowMs: 1);
    mem.m.db.execute('DELETE FROM person WHERE id = ?', [a]);
    expect(topics().single.people, 1, reason: 'named by the User, so it stays');
    mem.m.db.execute('DELETE FROM person WHERE id = ?', [b]);
    expect(topics(), isEmpty);
    expect(mem.m.db.select('SELECT * FROM topic_edit'), isEmpty);
  });

  test('its link still finds it after the first call goes', () {
    final a = mem.person(name: 'Suresh'), b = mem.person(name: 'Priya');
    final first = talk(a, 1, [bit('TMT.', items: ['TMT'])]);
    talk(b, 2, [bit('TMT.', items: ['TMT'])]);
    talk(b, 3, [bit('TMT.', items: ['TMT'])]);
    final t = topics().single;
    expect(t.key, '$first-0');
    expect(topics().where((x) => x.holds(t.key)), hasLength(1));
  });

  group('were the dates kept', () {
    late MemoryStore store;
    late FakeClock clock;
    late int raju;
    setUp(() {
      clock = FakeClock(day(30));
      store = MemoryStore(mem.m, gate: PrivateGate.withKey(mem.m, Uint8List(32)), clock: clock);
      raju = mem.person(name: 'Raju');
    });

    int due(int d, {String owedBy = 'other'}) =>
        mem.promise(mem.call(raju, day(0)), raju, owedBy: owedBy, dueAt: endOfIstDayMs(istDate(day(d))));

    test('on time by itself, asked only when overdue', () {
      final kept = due(31), slipped = due(27), mine = due(20, owedBy: 'user');
      for (final p in [kept, slipped, mine]) {
        store.promises.markDone(p);
      }
      final rows = mem.m.db.select('SELECT promise_id, days_late, source FROM promise_outcome');
      expect([for (final r in rows) r.values], [[kept, 0, 'auto']]);
      expect(settleOutcome(mem.m, slipped, clock.nowMs()), isTrue);
      expect(settleOutcome(mem.m, mine, clock.nowMs()), isFalse);
      recordOutcome(mem.m, slipped, late: 3, nowMs: 1);
      expect(wordRecordFor(mem.m, raju)!.known, 2);
      mem.m.db.execute("UPDATE promise SET status = 'open' WHERE id = ?", [slipped]);
      expect(wordRecordFor(mem.m, raju)!.known, 1, reason: 'Undo drops the outcome');
    });

    test('says nothing under three, then counts the last five', () {
      void done(int d, int late) {
        final p = due(d);
        mem.m.db.execute("UPDATE promise SET status = 'done' WHERE id = ?", [p]);
        recordOutcome(mem.m, p, late: late, nowMs: 1);
      }

      done(1, 0);
      done(2, 0);
      expect(wordRecordFor(mem.m, raju)!.enough, isFalse);
      done(3, 3);
      expect(wordRecordFor(mem.m, raju)!.line, 'Kept 2 of the last 3 dates');
      done(4, 2);
      done(5, 9);
      done(6, 3);
      final r = wordRecordFor(mem.m, raju)!;
      expect((r.known, r.late, r.usualDaysLate, r.oftenLate), (5, 4, 3, true));
      expect(r.line, 'Late on 4 of the last 5 dates, usually by 3 days');
      expect(wordRecordFor(mem.m, mem.person(name: 'New')), isNull);
    });
  });
}
