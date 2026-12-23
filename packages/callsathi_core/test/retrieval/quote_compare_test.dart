// Compare quotes: values found in what Memory already holds, each with its
// source line; a total or a lowest only when units and GST match; missing
// terms as questions; Private people never shown or sent; "Read quote
// details" sends only the price lines, once per Call, and is versioned.
import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

class _Db {
  final m = MemoryDatabase.inMemory();
  late final gate = PrivateGate.withKey(m, Uint8List.fromList(List.generate(32, (i) => i + 7)));
  late final store = MemoryStore(m, gate: gate, clock: FakeClock(1765000000000));
  int _k = 0;

  int person(String name, {String? role}) {
    m.db.execute(
      "INSERT INTO person(display_name, name_source, contact_lookup_key, role, updated_at) VALUES (?, 'saved', ?, ?, 0)",
      [name, 'lk:$name', role],
    );
    return m.db.lastInsertRowId;
  }

  /// A Call with [turns] (speaker, text), 5 s apart.
  int call(
    int personId,
    List<(String, String)> turns, {
    String? e164,
    String? recap,
    String direction = 'out',
    bool sample = false,
    String? audio,
  }) {
    final n = _k++;
    m.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, recap_draft, is_sample, audio_path, ingest_state) '
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'indexed')",
      [personId, 'k$n', e164 ?? '+9198000000${n.toString().padLeft(2, '0')}', direction, 1765000000000 + n * 60000, recap, sample ? 1 : 0, audio],
    );
    final id = m.db.lastInsertRowId;
    for (final (i, t) in turns.indexed) {
      m.db.execute(
        'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, ?, ?, ?)',
        [id, i, t.$1, i * 5000, i * 5000 + 4000, t.$2],
      );
    }
    return id;
  }

  void item(int callId, int turnIdx, String text) => m.db.execute(
    "INSERT INTO entity(call_id, turn_idx, kind, raw_text) VALUES (?, ?, 'item', ?)",
    [callId, turnIdx, text],
  );

  QuoteComparison compare(List<int> ids) => compareQuotes(m, ids, isPrivate: gate.isPrivate);
}

/// Sharma: cement per bag, GST included, free transport, all terms said.
int _sharma(_Db d, {String? e164}) {
  final id = d.call(d.person('Sharma Traders', role: 'cement supplier'), [
    ('other', 'Cement ka rate 380 rupaye per bori hai, GST included.'),
    ('user', '50 bori chahiye. Delivery kab tak?'),
    ('other', 'Do din mein site pe delivery, transport free.'),
    ('other', 'Ye rate Sunday tak valid hai. 30% advance, baaki delivery pe.'),
  ], e164: e164, audio: '/a/sharma.m4a');
  d.item(id, 0, 'cement');
  return id;
}

void main() {
  group('values from what Memory already holds', () {
    test('every term of a full quote, each with the turn it came from', () {
      final d = _Db();
      final id = _sharma(d);
      final col = d.compare([id]).columns.single;
      String? text(QuoteField f) => col[f]?.text;
      int? turn(QuoteField f) => col[f]?.source?.turnIdx;

      expect(text(QuoteField.item), 'cement');
      expect(text(QuoteField.unitPrice), '₹380 per bag');
      expect(col[QuoteField.unitPrice]!.paise, 38000);
      expect(turn(QuoteField.unitPrice), 0);
      expect(col[QuoteField.unitPrice]!.source!.tMs, 0);
      expect(text(QuoteField.quantity), '50 bags');
      expect(turn(QuoteField.quantity), 1);
      expect(text(QuoteField.gst), 'GST included');
      expect(col[QuoteField.gst]!.tax, TaxBasis.included);
      expect(text(QuoteField.freight), 'Free delivery');
      expect(col[QuoteField.freight]!.paise, 0);
      expect(text(QuoteField.delivery), 'in 2 days');
      expect(turn(QuoteField.delivery), 2);
      expect(col[QuoteField.delivery]!.source!.tMs, 10000);
      expect(text(QuoteField.validity), 'till Sunday');
      expect(text(QuoteField.payment), '30% advance, rest on delivery');
      expect(turn(QuoteField.payment), 3);
      expect(col.hasAudio, isTrue);
    });

    test('a total is worked out from a unit price and a quantity in the same unit', () {
      final d = _Db();
      final col = d.compare([_sharma(d)]).columns.single;
      final total = col[QuoteField.total]!;
      expect(total.origin, QuoteOrigin.worked);
      expect(total.text, '₹19,000');
      expect(total.paise, 1900000);
      expect(total.note, '₹380 × 50 bags');
    });

    test('kg and quintal convert; a price per bag and a quantity in kg do not', () {
      final d = _Db();
      final p = d.person('Gupta');
      final q = d.call(p, [('other', 'Chana 6,500 rupaye per quintal.'), ('user', '200 kg chahiye.')]);
      expect(d.compare([q]).columns.single[QuoteField.total]!.text, '₹13,000');

      final b = d.call(p, [('other', 'Cement 380 rupaye per bori.'), ('user', '200 kg chahiye.')]);
      expect(d.compare([b]).columns.single[QuoteField.total], isNull);
    });

    test('a size or a model number is not a price: "3BHK", "12mm", "Fe500D"', () {
      final d = _Db();
      for (final said in [
        'Main 3BHK flooring ka quote bhej deta hoon.',
        'I will send the quote for the 3 BHK flooring.',
        'Fe500D 12mm ka rate bhej deta hoon.',
      ]) {
        final id = d.call(d.person(said), [('other', said)], recap: said);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice], isNull, reason: said);
        expect(col[QuoteField.total], isNull, reason: said);
      }
      // Stuck to a unit or to money it is still a price.
      final id = d.call(d.person('Verma'), [('other', 'Fe500 ka rate 62kg hai.')]);
      expect(d.compare([id]).columns.single[QuoteField.unitPrice]!.paise, 6200);
    });

    test('the English line of a turn is read too', () {
      final d = _Db();
      final id = d.call(d.person('Verma'), [('other', 'सीमेंट का भाव तीन सौ सत्तर है'), ('other', 'theek hai')]);
      d.m.db.execute(
        "INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) VALUES (?, 0, 'Cement is ₹370 per bag, GST extra at 18%.', 'translate:v1@x', 0)",
        [id],
      );
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.unitPrice]!.text, '₹370 per bag');
      expect(col[QuoteField.unitPrice]!.source!.turnIdx, 0);
      expect(col[QuoteField.gst]!.text, '18% GST extra');
      expect(col[QuoteField.gst]!.taxRate, 18);
    });

    test("the recap outranks a turn, is tied back to the turn that says it, and gives a unit price from a total", () {
      final d = _Db();
      final id = d.call(
        d.person('Ramesh', role: 'tile supplier'),
        [
          ('other', 'Aapne jo 2x2 vitrified tiles maange the, woh aa gaye.'),
          ('user', 'Achha. 20 boxes ka kitna hoga?'),
          ('other', '20 boxes ka total 12,000 rupaye padega, loading free.'),
          ('user', 'Theek hai. Delivery kab tak?'),
          ('other', 'Friday tak site pe delivery kar dunga.'),
          ('user', 'Done. Main kal 5,000 advance bhej deta hoon.'),
          ('other', 'Haan, bhej dena. Shayad Saturday ko baaki cement bhi bhej doon.'),
        ],
        recap: 'As discussed:\nItem: 2x2 vitrified tiles\nQuantity: 20 boxes\nTotal: ₹12,000, loading free\n'
            'Delivery: by Friday\nPayment: ₹5,000 advance today',
      );
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.item]!.text, '2x2 vitrified tiles');
      expect(col[QuoteField.item]!.origin, QuoteOrigin.recap);
      expect(col[QuoteField.item]!.source!.turnIdx, 0);
      expect(col[QuoteField.total]!.text, '₹12,000');
      expect(col[QuoteField.total]!.source!.turnIdx, 2);
      expect(col[QuoteField.delivery]!.text, 'by Friday');
      expect(col[QuoteField.delivery]!.source!.turnIdx, 4);
      expect(col[QuoteField.payment]!.text, '₹5,000 advance today');
      expect(col[QuoteField.payment]!.source!.turnIdx, 5);
      expect(col[QuoteField.freight]!.text, 'Loading free');
      final unit = col[QuoteField.unitPrice]!;
      expect(unit.origin, QuoteOrigin.worked);
      expect(unit.text, '₹600 per box');
      expect(unit.note, '₹12,000 ÷ 20 boxes');
    });

    test('a maybe is not a delivery time, and money sent is not a delivery', () {
      final d = _Db();
      final id = d.call(d.person('Raju'), [
        ('other', 'Shayad Saturday ko maal bhej doon.'),
        ('user', 'Main kal 5,000 advance bhej deta hoon.'),
      ]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.delivery], isNull);
      expect(col[QuoteField.payment]!.text, '₹5,000 advance');
    });

    test("a discount, a phone number or a time of day is never a price", () {
      final d = _Db();
      final id = d.call(d.person('Mehta'), [
        ('other', '50 rupaye kam kar dunga.'),
        ('other', 'Mera number 9876543210 hai, 5 baje call karna.'),
      ]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.unitPrice], isNull);
      expect(col[QuoteField.total], isNull);
      expect(col[QuoteField.payment], isNull);
    });

    test('"3 din" is a delivery time, not ₹3 of freight', () {
      final d = _Db();
      final id = d.call(d.person('Patel'), [('other', 'Delivery 3 din mein, transport free.')]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.delivery]!.text, 'in 3 days');
      expect(col[QuoteField.freight]!.text, 'Free delivery');
    });

    test('freight said as a bare amount next to its word', () {
      final d = _Db();
      final id = d.call(d.person('Gupta'), [('other', 'Transport ka 500 alag lagega.')]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.freight]!.text, '₹500');
      expect(col[QuoteField.freight]!.paise, 50000);
    });
  });

  group('missing terms are questions', () {
    test('each missing row asks for it', () {
      expect(QuoteField.freight.question, 'Freight not mentioned: ask');
      expect(QuoteField.gst.question, 'GST not mentioned: ask');
      expect(QuoteField.validity.question, 'Validity not mentioned: ask');
      for (final f in QuoteField.values) {
        expect(f.question, endsWith('not mentioned: ask'));
        expect(f.question.contains('—'), isFalse);
      }
    });

    test('a column lists what was not said', () {
      final d = _Db();
      final id = d.call(d.person('Gupta'), [('other', 'Cement 52 rupaye kilo padega.')]);
      final col = d.compare([id]).columns.single;
      expect(col.missing, containsAll([QuoteField.gst, QuoteField.freight, QuoteField.validity, QuoteField.payment]));
      expect(col.missing, isNot(contains(QuoteField.unitPrice)));
    });

    test('a price with no unit says to ask what it is per', () {
      final d = _Db();
      final id = d.call(d.person('Gupta'), [('other', 'Rate 380 rupaye hai.')]);
      final cell = d.compare([id]).columns.single[QuoteField.unitPrice]!;
      expect(cell.perUnit, isNull);
      expect(cell.note, 'Per what? Not said: ask');
    });
  });

  group('lowest only when it can be compared', () {
    test('per bag and per kg: no lowest, and it says why', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Gupta'), [('other', 'Cement 7 rupaye kilo, GST included.')]);
      final c = d.compare([a, b]);
      expect(c.unitPrice.lowest, isEmpty);
      expect(c.unitPrice.note, "Prices can't be compared: one quote is per bag, one per kg.");
    });

    test('same unit and GST included in both: the lowest price and total, with the freight caveat', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Verma'), [('other', 'Cement 370 rupaye per bori, GST ke saath. 50 bori ka total 18,500.')]);
      final c = d.compare([a, b]);
      expect(c.columns[1][QuoteField.total]!.origin, QuoteOrigin.said);
      expect(c.unitPrice.lowest, {b});
      expect(c.unitPrice.note, isNull);
      expect(c.total.lowest, {b});
      expect(c.total.note, contains('Freight is not known for Verma'));
    });

    test('GST included in one and not said in the other: no lowest', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Verma'), [('other', 'Cement 370 rupaye per bori.')]);
      final c = d.compare([a, b]);
      expect(c.unitPrice.lowest, isEmpty);
      expect(c.unitPrice.note, "GST is not clear for Verma, so the prices can't be compared yet.");
      expect(c.total.lowest, isEmpty);
    });

    test('GST extra at a known rate is added before comparing', () {
      final d = _Db();
      final a = _sharma(d); // ₹380 included
      final b = d.call(d.person('Verma'), [('other', 'Cement 340 rupaye per bori, GST 18% extra.')]); // ₹401.20
      final c = d.compare([a, b]);
      expect(c.columns[1][QuoteField.gst]!.text, '18% GST extra');
      expect(c.unitPrice.lowest, {a});
      expect(c.unitPrice.note, 'Compared with GST added to every quote.');
    });

    test('GST extra with no rate is not clear', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Verma'), [('other', 'Cement 340 rupaye per bori, GST extra.')]);
      expect(d.compare([a, b]).unitPrice.lowest, isEmpty);
    });

    test('nobody said GST: compared, with a caveat', () {
      final d = _Db();
      final p = d.person('A');
      final a = d.call(p, [('other', 'Cement 380 rupaye per bori.')]);
      final b = d.call(d.person('B'), [('other', 'Cement 375 rupaye per bori.')]);
      final c = d.compare([a, b]);
      expect(c.unitPrice.lowest, {b});
      expect(c.unitPrice.note, 'No quote says if GST is included. Ask before you decide.');
    });

    test('totals for different quantities are not compared', () {
      final d = _Db();
      final a = d.call(d.person('A'), [('other', 'Cement 380 rupaye per bori, GST included.'), ('user', '50 bori chahiye.')]);
      final b = d.call(d.person('B'), [('other', 'Cement 370 rupaye per bori, GST included.'), ('user', '40 bori chahiye.')]);
      final c = d.compare([a, b]);
      expect(c.unitPrice.lowest, {b});
      expect(c.total.lowest, isEmpty);
      expect(c.total.note, "Totals can't be compared: the quantities differ (50 bags, 40 bags).");
    });

    test('a missing price on one side: no lowest', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Verma'), [('other', 'Kal baat karte hain.')]);
      final c = d.compare([a, b]);
      expect(c.unitPrice.lowest, isEmpty);
      expect(c.unitPrice.note, 'No unit price from Verma yet.');
    });

    test('kg against quintal compares', () {
      final d = _Db();
      final a = d.call(d.person('A'), [('other', 'Chana 64 rupaye kilo.')]);
      final b = d.call(d.person('B'), [('other', 'Chana 6,500 rupaye per quintal.')]);
      expect(d.compare([a, b]).unitPrice.lowest, {a});
    });
  });

  group('who may be compared', () {
    test('a Private person and a missed call are left out', () {
      final d = _Db();
      final a = _sharma(d, e164: '+919811100001');
      final b = d.call(d.person('Mom'), [('other', 'Cement 300 rupaye per bori.')], e164: '+919811100002');
      final missed = d.call(d.person('C'), const [], direction: 'missed');
      d.gate.addNumbers(['+919811100002']);
      final c = d.compare([a, b, missed]);
      expect([for (final col in c.columns) col.callId], [a]);
      expect(c.leftOut, 2);
    });

    test('at most five calls, each once', () {
      final d = _Db();
      final ids = [for (var i = 0; i < 7; i++) d.call(d.person('S$i'), [('other', 'Rate $i rupaye per kg.')])];
      expect(d.compare([...ids, ids.first]).columns, hasLength(5));
    });
  });

  group('Read quote details', () {
    late _Db d;
    late FakeLlmClient llm;
    late FakeConnectivity net;
    late QuoteDetailsReader reader;
    setUp(() {
      d = _Db();
      llm = FakeLlmClient();
      net = FakeConnectivity();
      reader = QuoteDetailsReader(store: d.store, llm: llm, connectivity: net);
    });

    /// A call where the phone finds the price but not the validity.
    int messy() => d.call(d.person('Kumar'), [
      ('other', 'Namaste ji, ghar pe sab theek?'),
      ('user', 'Haan sab badhiya. Cement ka kya chal raha hai?'),
      ('other', 'Cement 365 rupaye per bori. Ye bhav hafte bhar chalega bas.'),
      ('user', 'Achha theek hai.'),
      ('other', 'Aur bachche kaise hain?'),
      ('user', 'Sab mast.'),
    ]);

    Map<String, dynamic> answer(List<Map<String, dynamic>> fields) => {
      'fields': [
        for (final f in fields)
          {
            'rupees': null,
            'per_unit': null,
            'quantity': null,
            'quantity_unit': null,
            'gst': null,
            'gst_rate': null,
            ...f,
          },
      ],
    };

    test('sends only the price lines, keeps checked fields, and never asks twice', () async {
      final id = messy();
      expect(d.compare([id]).columns.single.canRead, isTrue);
      llm.enqueueJson(answer([
        {'field': 'validity', 'value': 'for a week', 'turn_idx': 2},
        // A number nobody said: dropped.
        {'field': 'freight', 'value': '₹500 transport', 'turn_idx': 2, 'rupees': 500},
        // A turn that was not sent: dropped.
        {'field': 'item', 'value': 'kids', 'turn_idx': 4},
        // A second answer for a field: dropped.
        {'field': 'validity', 'value': 'for 2 weeks', 'turn_idx': 2},
      ]));
      final r = await reader.read([id]);
      expect(r.read, 1);
      expect(llm.requests, hasLength(1));
      final sent = [
        for (final t in (jsonDecode(llm.requests.single.messages.last['content'] as String) as Map)['turns'] as List)
          (t as Map)['idx'] as int,
      ];
      expect(sent, [1, 2, 3], reason: 'the price turn and one turn either side, no chit-chat');

      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.validity]!.text, 'for a week');
      expect(col[QuoteField.validity]!.origin, QuoteOrigin.ai);
      expect(col[QuoteField.validity]!.source!.turnIdx, 2);
      expect(col[QuoteField.freight], isNull);
      expect(col[QuoteField.item], isNull);
      // What the phone found itself is kept, not replaced.
      expect(col[QuoteField.unitPrice]!.origin, QuoteOrigin.said);
      expect(col.canRead, isFalse);
      expect(col.wasRead, isTrue);

      final again = await reader.read([id]);
      expect(again.alreadyRead, 1);
      expect(llm.requests, hasLength(1), reason: 'never asked twice');
    });

    test('stored with its prompt version and the call words; either changing allows a new read', () async {
      final id = messy();
      llm.enqueueJson(answer([]));
      await reader.read([id]);
      final stored = jsonDecode(d.m.getMeta(quoteDetailsKey(id))!) as Map;
      expect(stored['v'], quotePromptVersion);
      expect(stored['model'], startsWith('quote:v$quotePromptVersion@'));
      expect(d.compare([id]).columns.single.canRead, isFalse, reason: 'an empty answer is still an answer');

      d.m.db.execute('UPDATE call SET ingest_rev = ingest_rev + 1 WHERE id = ?', [id]);
      expect(d.compare([id]).columns.single.canRead, isTrue);

      d.m.setMeta(quoteDetailsKey(id), jsonEncode({...stored, 'v': quotePromptVersion - 1, 'rev': d.store.calls.byId(id)!.ingestRev}));
      expect(d.compare([id]).columns.single.canRead, isTrue);
    });

    test('a Private person, a Sample call and a missed call are never sent', () async {
      final private = d.call(d.person('Mom'), [('other', 'Cement 300 rupaye per bori.')], e164: '+919822200001');
      d.gate.addNumbers(['+919822200001']);
      final sample = d.call(d.person('Sample'), [('other', 'Cement 300 rupaye per bori.')], sample: true);
      final missed = d.call(d.person('M'), const [], direction: 'missed');
      final r = await reader.read([private, sample, missed]);
      expect(r.notAllowed, 3);
      expect(llm.requests, isEmpty);
      expect(d.compare([sample]).columns.single.canRead, isFalse);
    });

    test('offline: nothing is sent or stored', () async {
      final id = messy();
      net.online = false;
      final r = await reader.read([id]);
      expect(r.offline, isTrue);
      expect(llm.requests, isEmpty);
      expect(d.m.getMeta(quoteDetailsKey(id)), isNull);
    });

    test('marked Private while the model answered: nothing is kept', () async {
      final id = d.call(d.person('Kumar'), [('other', 'Cement 365 rupaye per bori.')], e164: '+919833300001');
      llm.responder = (_) {
        d.gate.addNumbers(['+919833300001']);
        return ChatResult(
          message: const {'role': 'assistant', 'content': '{"fields": []}'},
          toolCalls: const [],
          content: '{"fields": []}',
        );
      };
      final r = await reader.read([id]);
      expect(r.read, 0);
      expect(d.m.getMeta(quoteDetailsKey(id)), isNull);
    });

    test('a model error stores nothing, so the User can try again', () async {
      final id = messy();
      llm.responder = (_) => throw ApiError(500, 'boom');
      final r = await reader.read([id]);
      expect(r.failed, 1);
      expect(d.m.getMeta(quoteDetailsKey(id)), isNull);
      expect(d.compare([id]).columns.single.canRead, isTrue);
    });

    test('erasing the call removes the stored answer', () async {
      final id = messy();
      llm.enqueueJson(answer([]));
      await reader.read([id]);
      deleteCallMeta(d.m, id);
      expect(d.m.getMeta(quoteDetailsKey(id)), isNull);
    });
  });

  test('quoteTurnsToSend keeps the latest quote turns when there are too many', () {
    final d = _Db();
    final id = d.call(d.person('X'), [for (var i = 0; i < 60; i++) ('other', 'Rate ${300 + i} rupaye per bori')]);
    final sent = quoteTurnsToSend(d.store.calls.turns(id));
    expect(sent.length, lessThanOrEqualTo(quoteMaxTurns));
    expect(sent.last.idx, 59);
    expect(sent.fold<int>(0, (n, t) => n + t.textOriginal.length), lessThanOrEqualTo(quoteMaxChars));
  });
}
