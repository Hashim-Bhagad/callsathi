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

    test('a delivery time range, date or address is not read as freight', () {
      final d = _Db();
      for (final (said, delivery) in [
        ('Delivery 3 se 4 din mein ho jayegi.', 'in 3 to 4 days'),
        ('Delivery in 3-4 days.', 'in 3 to 4 days'),
        ('Delivery 3 to 4 days.', 'in 3 to 4 days'),
        ('Delivery 3 से 4 दिन में हो जाएगी।', 'in 3 to 4 days'),
        ('Delivery teen se chaar din mein.', 'in 3 to 4 days'),
        ('Delivery 2 ya 3 hafte mein.', 'in 2 to 3 weeks'),
        ('Delivery 3 4 din mein.', 'in 4 days'),
        ('Delivery sector 45 mein.', null),
        ('Delivery 15 August ko.', null),
        ('Delivery 15 अगस्त को।', null),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.freight], isNull, reason: said);
        expect(col[QuoteField.delivery]?.text, delivery, reason: said);
      }
      // End to end: a delivery range does not add ₹3 to the total.
      final a = d.call(d.person('A'), [
        ('other', 'Cement 400 rupaye per bori, GST included.'),
        ('user', '50 bori chahiye.'),
        ('other', 'Delivery 3 se 4 din mein ho jayegi.'),
      ]);
      final b = d.call(d.person('B'), [
        ('other', 'Cement 400 rupaye per bori, GST included.'),
        ('user', '50 bori chahiye.'),
        ('other', 'Transport free.'),
      ]);
      final c = d.compare([a, b]);
      expect(c.columns.first[QuoteField.freight], isNull);
      expect(c.total.lowest, {a, b});
      expect(c.total.note, contains('Freight is not known for A'));

      // Real freight amounts and non-date uses of "may" still work.
      for (final said in [
        'Delivery charge 500.',
        'Delivery ka 500.',
        'Delivery 500 lagega.',
        'Delivery ₹500.',
        'Freight 500.',
        '500 rupaye delivery charge.',
        '500 rupaye ka bhada.',
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.freight]?.paise, 50000, reason: said);
      }
      final may = d.call(d.person('May'), [('other', 'Rate 380 may change.')]);
      expect(d.compare([may]).columns.single[QuoteField.unitPrice]?.paise, 38000);
    });

    test('a price said in one breath with GST or delivery keeps the price and reads GST or freight', () {
      final d = _Db();
      for (final (said, unitPrice, total, gstText, taxRate, freightText, freightPaise) in [
        ('Cement 380 rupaye bori plus GST', '₹380 per bag', null, 'GST extra, rate not said', null, null, null),
        ('₹380 per bag + 18% GST', '₹380 per bag', null, '18% GST extra', 18.0, null, null),
        ('₹380 per bag + 18 percent GST', '₹380 per bag', null, '18% GST extra', 18.0, null, null),
        ('Rate 380 rupaye plus GST', '₹380', null, 'GST extra, rate not said', null, null, null),
        ('₹12,000 for 20 boxes including delivery', '₹600 per box', '₹12,000', null, null, 'Free delivery', 0),
        ('₹62 per kg delivery ke saath', '₹62 per kg', null, null, null, 'Free delivery', 0),
        ('Cement 380 rupaye per bori transport free', '₹380 per bag', null, null, null, 'Free delivery', 0),
        ('Total 12,000 rupaye loading free', null, '₹12,000', null, null, 'Loading free', null),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]?.text, unitPrice, reason: said);
        expect(col[QuoteField.total]?.text, total, reason: said);
        expect(col[QuoteField.gst]?.text, gstText, reason: said);
        expect(col[QuoteField.gst]?.taxRate, taxRate, reason: said);
        expect(col[QuoteField.freight]?.text, freightText, reason: said);
        expect(col[QuoteField.freight]?.paise, freightPaise, reason: said);
      }

      // Recap lines with no comma keep the price and GST/freight too.
      final recapRate = d.call(
        d.person('RecapRate'),
        [('other', 'Cement 380 rupaye per bag.')],
        recap: 'As discussed:\nRate: ₹380 per bag plus GST',
      );
      final colRate = d.compare([recapRate]).columns.single;
      expect(colRate[QuoteField.unitPrice]?.text, '₹380 per bag');
      expect(colRate[QuoteField.gst]?.text, 'GST extra, rate not said');

      final recapTotal = d.call(
        d.person('RecapTotal'),
        [('other', 'Total 12,000.')],
        recap: 'As discussed:\nTotal: ₹12,000 including delivery',
      );
      final colTotal = d.compare([recapTotal]).columns.single;
      expect(colTotal[QuoteField.total]?.text, '₹12,000');
      expect(colTotal[QuoteField.freight]?.text, 'Free delivery');

      final charged = d.call(
        d.person('Charges in recap'),
        [('other', 'Cement 380 rupaye per bag.')],
        recap: 'As discussed:\nRate: ₹380 per bag + GST ₹68\nTotal: ₹12,000 + freight ₹500',
      );
      final colCharged = d.compare([charged]).columns.single;
      expect(colCharged[QuoteField.unitPrice]?.text, '₹380 per bag');
      expect(colCharged[QuoteField.gst]?.text, '₹68 GST');
      expect(colCharged[QuoteField.total]?.text, '₹12,000');
      expect(colCharged[QuoteField.freight]?.text, '₹500');

      // End-to-end comparison with "+ 18% GST" in one breath.
      final a = d.call(d.person('A'), [('other', '₹380 per bag + 18% GST')]); // ₹448.40
      final b = d.call(d.person('B'), [('other', '₹450 per bag, GST included')]); // ₹450
      expect(d.compare([a, b]).unitPrice.lowest, {a});

      // Actual GST rupee amounts stay GST.
      for (final said in ['GST ₹500', 'GST ka 500 rupaye', '500 rupaye ka GST', '500 ka GST', '₹500 GST']) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.gst]?.text, '₹500 GST', reason: said);
        expect(col[QuoteField.unitPrice], isNull, reason: said);
      }
    });

    test('price, GST and freight in one breath each keep their own amount', () {
      final d = _Db();
      for (final (said, price, gst, freight) in [
        ('Cement 380 rupaye bori GST extra bhada 20 rupaye bori', '₹380 per bag', 'GST extra, rate not said', '₹20 per bag'),
        ('380 rupaye bori plus GST plus 500 rupaye bhada', '₹380 per bag', 'GST extra, rate not said', '₹500'),
        ('62 per kg plus GST plus transport 500', '₹62 per kg', 'GST extra, rate not said', '₹500'),
        ('Rs 380/bag, GST 18% extra, transport Rs 20/bag', '₹380 per bag', '18% GST extra', '₹20 per bag'),
        ('₹380 per bag GST included, ₹500 for delivery', '₹380 per bag', 'GST included', '₹500'),
        ('380 रुपये बोरी प्लस जीएसटी, भाड़ा 500 रुपये', '₹380 per bag', 'GST extra, rate not said', '₹500'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]?.text, price, reason: said);
        expect(col[QuoteField.gst]?.text, gst, reason: said);
        expect(col[QuoteField.freight]?.text, freight, reason: said);
      }
      // The GST itself, never a price of ₹68 a bag.
      final tax = d.call(d.person('Tax'), [('other', 'GST 68 rupaye bori')]);
      final col = d.compare([tax]).columns.single;
      expect(col[QuoteField.unitPrice], isNull);
      expect(col[QuoteField.gst]?.text, '₹68 GST');
      // "plus" is not the item.
      final boxes = d.call(d.person('Boxes'), [('other', '₹12,000 for 20 boxes plus GST')]);
      expect(d.compare([boxes]).columns.single[QuoteField.item], isNull);
    });

    test('freight said as a bare amount next to its word', () {
      final d = _Db();
      final id = d.call(d.person('Gupta'), [('other', 'Transport ka 500 alag lagega.')]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.freight]!.text, '₹500');
      expect(col[QuoteField.freight]!.paise, 50000);
    });

    test('a separate freight charge is not priced per the item unit', () {
      final d = _Db();
      for (final said in [
        '₹380 per bag plus freight ₹500',
        '₹380 per bag plus ₹500 freight',
        '₹380 per bag + ₹500 freight',
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]?.text, '₹380 per bag', reason: said);
        expect(col[QuoteField.freight]?.text, '₹500', reason: said);
      }
      final included = d.call(d.person('Delivery included'), [
        ('other', '₹380 per bag including ₹20 freight'),
      ]);
      final col = d.compare([included]).columns.single;
      expect(col[QuoteField.unitPrice]?.text, '₹380 per bag');
      expect(col[QuoteField.freight]?.text, 'Delivery included');
      expect(col[QuoteField.freight]?.paise, 0);
    });

    test('business-day ranges do not become freight charges', () {
      final d = _Db();
      for (final (said, delivery) in [
        ('Freight 3-4 working days', null),
        ('Delivery in 3–4 business days', 'in 3 to 4 business days'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.freight], isNull, reason: said);
        expect(col[QuoteField.delivery]?.text, delivery, reason: said);
      }
    });

    test('a written percentage is neither an amount of GST nor a cash advance', () {
      final d = _Db();
      for (final unit in ['percent', 'per cent', 'pratishat', 'प्रतिशत', 'परसेंट']) {
        final id = d.call(d.person(unit), [('other', 'GST 18 $unit extra, 30 $unit advance.')]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.gst]?.text, '18% GST extra', reason: unit);
        expect(col[QuoteField.payment]?.text, '30% advance', reason: unit);
      }
    });

    test('explicit extra GST takes precedence over generic inclusive words', () {
      final d = _Db();
      for (final said in ['Sab mila ke 380 rupaye hai, GST extra hai', 'All-inclusive rate, plus 18% GST']) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.gst]?.tax, TaxBasis.extra, reason: said);
      }
    });

    test('a buyer offer and tax question do not fill supplier terms', () {
      final d = _Db();
      final id = d.call(d.person('Verma'), [
        ('user', 'Cement 350 rupaye bori mein doge?'),
        ('other', 'Nahi, itne mein nahi hoga.'),
        ('user', 'GST included hai kya?'),
        ('other', 'Nahi, alag se 18%.'),
        ('user', '50 bags chahiye.'),
      ]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.unitPrice], isNull);
      expect(col[QuoteField.total], isNull);
      expect(col[QuoteField.gst], isNull);
      expect(col[QuoteField.quantity]?.text, '50 bags');
    });

    test('a price whose digits end an earlier one keeps its own place', () {
      List<(QuoteField, int?)> amounts(String line) => [
        for (final c in analyseQuoteLine(line, null))
          if (c.paise != null) (c.field, c.paise),
      ];
      expect(amounts('Tile 2500 rupaye box, delivery 500 rupaye'), [(QuoteField.unitPrice, 250000), (QuoteField.freight, 50000)]);
      expect(amounts('Tile 500 rupaye box, delivery 2500 rupaye'), [(QuoteField.unitPrice, 50000), (QuoteField.freight, 250000)]);
    });

    test('the quantity after a rate stays a quantity', () {
      final d = _Db();
      for (final said in ['The rate is ₹380 per bag for 50 bags.', 'Cement ka rate 380 rupaye hai 50 bori ke liye.']) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]?.paise, 38000, reason: said);
        expect(col[QuoteField.quantity]?.text, '50 bags', reason: said);
      }
    });

    test('validity, delivery and payment keep their own dates', () {
      final d = _Db();
      final id = d.call(d.person('Verma'), [
        ('other', 'Ye rate Friday tak valid hai, delivery 3 din mein ho jayegi.'),
        ('other', 'Delivery ke baad 15 din ka credit.'),
      ], recap: 'Payment: ₹5,000 advance today, rest on delivery');
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.validity]?.text, 'till Friday');
      expect(col[QuoteField.delivery]?.text, 'in 3 days');
      expect(col[QuoteField.payment]?.text, '₹5,000 advance today, rest on delivery');

      final creditTurn = d.call(d.person('Kapoor'), [
        ('other', 'Delivery Friday tak hogi.'),
        ('other', '50% advance, rest within 7 days of delivery.'),
      ]);
      expect(d.compare([creditTurn]).columns.single[QuoteField.delivery]?.text, 'by Friday');
      for (final (said, delivery) in [
        ('Delivery ke 15 din baad payment', null),
        ('Delivery Friday ke baad hogi', 'by Friday'),
        ('Delivery 3 din baad hogi', 'in 3 days'),
        ('Delivery ke liye 3 din lagenge', 'in 3 days'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.delivery]?.text, delivery, reason: said);
        expect(col[QuoteField.freight], isNull, reason: said);
      }
    });

    test('a price in another currency is not shown in rupees', () {
      final d = _Db();
      for (final said in [r'Rate $5 per kg', 'rate 5 dollar per kg', '500 dollars per piece', 'rate paanch sau dollar']) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.unitPrice], isNull, reason: said);
      }
    });

    test('a per-unit phrase or verb "do" does not overwrite the order quantity', () {
      final d = _Db();
      final id = d.call(d.person('Verma'), [
        ('user', '50 bori chahiye.'),
        ('other', 'Ek bori 380 rupaye ki hai.'),
      ]);
      final col = d.compare([id]).columns.single;
      expect(col[QuoteField.unitPrice]?.text, '₹380 per bag');
      expect(col[QuoteField.quantity]?.text, '50 bags');
      expect(col[QuoteField.total]?.text, '₹19,000');

      final verb = d.call(d.person('Gupta'), [('other', 'Bata do kilo ka rate kya hai?')]);
      expect(d.compare([verb]).columns.single[QuoteField.quantity], isNull);
      for (final (said, quantity) in [
        ('Do bori bhej do', '2 bags'),
        ('Bhej do 50 bori', '50 bags'),
        ('Ek bori cement chahiye', '1 bag'),
        ('Ek ton sariya bhej do', '1 ton'),
        ('Ek bori ka rate chahiye', null),
        ('Ek box mein 4 piece aate hain', '4 pieces'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.quantity]?.text, quantity, reason: said);
      }

      final singleOrder = d.call(d.person('One'), [('other', 'Rate 380 rupaye per bori.')], recap: 'Quantity: 1 bag');
      expect(d.compare([singleOrder]).columns.single[QuoteField.quantity]?.text, '1 bag');
    });

    test('a rate said after a quantity is a unit price, not a total to divide', () {
      final d = _Db();
      for (final (said, unitPrice, quantity, total) in [
        ('100 bori ka rate 370 lagega', '₹370 per bag', '100 bags', '₹37,000'),
        ('50 bags at ₹380', '₹380 per bag', '50 bags', '₹19,000'),
        ('50 bori 380 ke hisaab se', '₹380 per bag', '50 bags', '₹19,000'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]?.text, unitPrice, reason: said);
        expect(col[QuoteField.quantity]?.text, quantity, reason: said);
        expect(col[QuoteField.total]?.text, total, reason: said);
      }
      // ₹62 a kg or a ton: not said, so no total either.
      final steel = d.call(d.person('Steel'), [('other', '2 ton sariya 62 ke rate se')]);
      final col = d.compare([steel]).columns.single;
      expect((col[QuoteField.unitPrice]?.text, col[QuoteField.unitPrice]?.perUnit), ('₹62', null));
      expect(col[QuoteField.total], isNull);
    });

    test('a number of a unit is a quantity, whatever the script or the unit', () {
      final d = _Db();
      for (final (said, quantity) in [
        ('50 बैग सीमेंट चाहिए', '50 bags'),
        ('50 कट्टा सीमेंट चाहिए', '50 bags'),
        ('20 लीटर पेंट चाहिए', '20 litres'),
        ('5 दर्जन चाहिए', '5 dozen'),
        ('10 पैकेट चाहिए', '10 packets'),
        ('200 केजी चाहिए', '200 kg'),
        ('500 ग्राम चाहिए', '500 g'),
        ('8 कार्टन चाहिए', '8 cartons'),
        ('6 बंडल चाहिए', '6 bundles'),
        ('30 यूनिट चाहिए', '30 units'),
        ('100 वर्ग फुट चाहिए', '100 sq ft'),
        ('100 फ़ुट चाहिए', '100 ft'),
        ('12 pc chahiye', '12 pieces'),
        ('5 darjan chahiye', '5 dozen'),
        ('50 bag cement chahiye', '50 bags'),
      ]) {
        final id = d.call(d.person(said), [('other', 'Cement 380 rupaye per bori.'), ('other', said)]);
        final col = d.compare([id]).columns.single;
        expect(col[QuoteField.unitPrice]!.text, '₹380 per bag', reason: said);
        expect(col[QuoteField.quantity]?.text, quantity, reason: said);
      }
      final bora = d.call(d.person('Bora'), [('other', '50 bora ka rate kya hai?')]);
      expect(d.compare([bora]).columns.single[QuoteField.unitPrice], isNull);
    });

    test('a number before a unit is still a price after a price word, or with "per"', () {
      final d = _Db();
      for (final (said, price) in [
        ('रेट 380 बैग', '₹380 per bag'),
        ('प्राइस 380 बैग', '₹380 per bag'),
        ('भाव 62 केजी', '₹62 per kg'),
        ('380 प्रति बैग', '₹380 per bag'),
        ('380 रुपये बैग', '₹380 per bag'),
        ('rate 62 kilo', '₹62 per kg'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.unitPrice]?.text, price, reason: said);
      }
    });

    test('GST said to be not included is extra', () {
      final d = _Db();
      for (final (said, text) in [
        ('GST included nahi hai', 'GST extra, rate not said'),
        ('GST include nahi hai', 'GST extra, rate not said'),
        ('GST included toh nahi hai', 'GST extra, rate not said'),
        ('GST included hi nahi hai', 'GST extra, rate not said'),
        ('GST not included', 'GST extra, rate not said'),
        ('GST included नहीं है', 'GST extra, rate not said'),
        ('GST included नाही', 'GST extra, rate not said'),
        ('GST shamil nahi', 'GST extra, rate not said'),
        ('GST ke saath nahi hai', 'GST extra, rate not said'),
        ('जीएसटी शामिल नहीं है', 'GST extra, rate not said'),
        ('जीएसटी सहित नाही', 'GST extra, rate not said'),
        ('Rate is not inclusive of GST', 'GST extra, rate not said'),
        ('This rate is not GST inclusive.', 'GST extra, rate not said'),
        ('The price is not GST included', 'GST extra, rate not said'),
        ("The rate isn't GST inclusive", 'GST extra, rate not said'),
        ('This is not a GST inclusive price', 'GST extra, rate not said'),
        ('Ye GST included rate nahi hai', 'GST extra, rate not said'),
        ('Yeh GST included price nahi hai, alag se lagega', 'GST extra, rate not said'),
        ('Ye rate GST ke saath wala nahi hai', 'GST extra, rate not said'),
        ('GST included abhi nahi hai', 'GST extra, rate not said'),
        ('GST include kiya nahi hai', 'GST extra, rate not said'),
        ('GST incl. nahi hai', 'GST extra, rate not said'),
        ('GST isme shamil nahi hai', 'GST extra, rate not said'),
        ('जीएसटी इसमें शामिल नहीं है', 'GST extra, rate not said'),
        ('GST toh included nahi hai', 'GST extra, rate not said'),
        ('Included nahi hai GST', 'GST extra, rate not said'),
        ('Nahi hai GST included', 'GST extra, rate not said'),
        ('GST included hai nahi', 'GST extra, rate not said'),
        ("Price doesn't include GST", 'GST extra, rate not said'),
        ('Price does not include GST', 'GST extra, rate not said'),
        ('GST will not be included', 'GST extra, rate not said'),
        ("GST hasn't been included", 'GST extra, rate not said'),
        ('Rate excludes GST', 'GST extra, rate not said'),
        ('Bina GST ke 380 rupaye bori', 'GST extra, rate not said'),
        ('380 rupaye bori without GST', 'GST extra, rate not said'),
        ('GST aapko alag se dena padega', 'GST extra, rate not said'),
        ('380 रुपये बोरी प्लस जीएसटी', 'GST extra, rate not said'),
        ('Not including GST', 'GST extra, rate not said'),
        ('Ye rate with GST nahi hai', 'GST extra, rate not said'),
        ('GST is not included', 'GST extra, rate not said'),
        ("GST isn't included", 'GST extra, rate not said'),
        ('Rate all inclusive nahi hai', 'GST extra, rate not said'),
        ('GST included nahi hai, alag lagega', 'GST extra, rate not said'),
        ('GST 18% included nahi hai', '18% GST extra'),
        ('Not including 18% GST', '18% GST extra'),
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final gst = d.compare([id]).columns.single[QuoteField.gst];
        expect(gst?.text, text, reason: said);
        expect(gst?.tax, TaxBasis.extra, reason: said);
      }
    });

    test('a GST or freight recap line keeps the meaning of its label', () {
      final d = _Db();
      final p = d.person('Sharma Traders');
      QuoteCell? cell(String line, QuoteField f) =>
          d.compare([d.call(p, [('other', 'Theek hai.')], recap: 'As discussed:\n$line')]).columns.single[f];
      for (final (line, tax, rate, text) in [
        ('GST: 18% extra', TaxBasis.extra, 18.0, '18% GST extra'),
        ('GST: extra', TaxBasis.extra, null, 'GST extra, rate not said'),
        ('GST: included', TaxBasis.included, null, 'GST included'),
        ('GST: 18% included', TaxBasis.included, 18.0, '18% GST included'),
        ('GST: not included', TaxBasis.extra, null, 'GST extra, rate not said'),
        ('Tax: 5% extra', TaxBasis.extra, 5.0, '5% GST extra'),
        ('GST: 18%', TaxBasis.unclear, 18.0, '18% GST'),
        ('GST: 18% GST extra', TaxBasis.extra, 18.0, '18% GST extra'),
        ('GST: to be confirmed', TaxBasis.unclear, null, 'to be confirmed'),
      ]) {
        final c = cell(line, QuoteField.gst);
        expect((c?.tax, c?.taxRate, c?.text), (tax, rate, text), reason: line);
        expect(cell(line, QuoteField.freight), isNull, reason: line);
      }
      for (final (line, text, paise) in [
        ('Freight: free', 'Free delivery', 0),
        ('Transport: included', 'Free delivery', 0),
        ('Transport: extra', 'Extra, amount not said', null),
        ('Freight: not included', 'Extra, amount not said', null),
        ('Freight: ₹500', '₹500', 50000),
        ('Freight: ₹20 per bag', '₹20 per bag', 2000),
      ]) {
        final c = cell(line, QuoteField.freight);
        expect((c?.text, c?.paise), (text, paise), reason: line);
        expect(cell(line, QuoteField.gst), isNull, reason: line);
      }
      expect(cell('Rate: ₹62 per kg extra', QuoteField.gst), isNull);
      expect(cell('Delivery: 3 days', QuoteField.freight), isNull);
    });

    test('"each" is per the thing counted beside the price', () {
      final d = _Db();
      final p = d.person('Sharma Traders');
      QuoteColumn quote(String s) => d.compare([d.call(p, [('other', s)])]).columns.single;
      final boxes = quote('I can give 20 boxes at ₹600 each.');
      expect(boxes[QuoteField.unitPrice]?.perUnit, 'box');
      expect(boxes[QuoteField.total]?.paise, 1200000);
      for (final (said, unit) in [
        ('₹350 each bag', 'bag'),
        ('50 bags of cement at ₹350 each', 'bag'),
        ('20 bags of 50 kg at ₹350 each', 'bag'),
        ('5 bori ₹350 each', 'bag'),
        ('Tiles are ₹600 each', 'piece'),
        ('Tile ₹45 each padega', 'piece'),
        ('20 pieces at ₹45 each', 'piece'),
        ('2 boxes of 12 pieces at ₹45 each', 'piece'),
        ('10 litre cans at ₹600 each', 'piece'),
        ('50 kg bags at ₹350 each', 'piece'),
        ('₹45 apiece', 'piece'),
        ('₹600 per box', 'box'),
        ('₹62 per kg', 'kg'),
        ('रेट ₹380 प्रति बोरी', 'bag'),
        ('62 rupaye kilo', 'kg'),
      ]) {
        expect(quote(said)[QuoteField.unitPrice]?.perUnit, unit, reason: said);
      }
    });

    test('freight said to be not included or not free is extra, not free', () {
      final d = _Db();
      for (final said in [
        'Transport included nahi hai',
        'Transport free nahi hai',
        'Free delivery nahi hai',
        'Delivery free nahin hai',
        'Delivery free नहीं है',
        'Delivery is not free',
        'Delivery is not included',
        'Not including delivery',
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final f = d.compare([id]).columns.single[QuoteField.freight];
        expect(f?.text, 'Extra, amount not said', reason: said);
        expect(f?.paise, isNull, reason: said);
      }
      for (final said in [
        'Transport free hai, loading nahi',
        'Transport ka charge nahi lagega',
        'Delivery charges nahi lagenge',
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        final f = d.compare([id]).columns.single[QuoteField.freight];
        expect(f?.text, 'Free delivery', reason: said);
        expect(f?.paise, 0, reason: said);
      }
    });

    test('a "nahi" or "not" about something else leaves GST included', () {
      final d = _Db();
      for (final said in [
        'GST included hai, transport nahi',
        'Nahi, GST included hai',
        'Nahi with GST hai',
        'GST included, nahi toh main bata deta',
        'Loading not included, GST included',
        'Total amount including GST',
        'GST include hai',
        'GST included hai na',
        'जीएसटी शामिल है',
        'GST included not extra',
        'GST included hai ya nahi?',
        'GST included hai, nahi to 400 hota',
        'Rate includes GST',
        '380 rupaye bori GST samet',
        'No GST extra, all inclusive',
        'All inclusive rate',
      ]) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.gst]?.tax, TaxBasis.included, reason: said);
      }
    });

    test('GST said to be not on top is not shown as extra, or as included', () {
      final d = _Db();
      for (final said in ['GST alag nahi lagega', 'GST alag se nahi lagega', 'GST nahi lagega', 'GST ka bill nahi milega']) {
        final id = d.call(d.person(said), [('other', said)]);
        expect(d.compare([id]).columns.single[QuoteField.gst], isNull, reason: said);
      }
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

    test('a quote without GST is not the lowest over one with it', () {
      final d = _Db();
      final a = _sharma(d);
      final b = d.call(d.person('Verma'), [('other', 'Cement 370 rupaye per bori, GST included nahi hai.')]);
      d.m.db.execute(
        "INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) VALUES (?, 0, 'Cement is 370 rupees per bag, not GST inclusive.', 'translate:v1@x', 0)",
        [b],
      );
      final c = d.compare([a, b]);
      expect(c.columns[1][QuoteField.gst]?.tax, TaxBasis.extra);
      expect(c.unitPrice.lowest, isEmpty);
      expect(c.unitPrice.note, "GST is not clear for Verma, so the prices can't be compared yet.");
    });

    /// 50 bags at [rate] a bag, with what is said about freight.
    int fifty(_Db d, String name, int rate, String freight, {String? recap}) => d.call(
      d.person(name),
      [('other', 'Cement $rate rupaye per bori, GST included.'), ('user', '50 bori chahiye.'), ('other', freight)],
      recap: recap,
    );

    test('freight per unit is added for the whole quantity', () {
      final d = _Db();
      final b = fifty(d, 'B', 410, 'Transport free.'); // 20,500
      for (final (freight, lowest) in [
        ('Freight 20 rupaye per bag.', false), // 20,000 + 1,000
        ('Per bag freight 20 rupaye.', false), // 20,000 + 1,000
        ('20 rupaye freight per bag.', false), // 20,000 + 1,000
        ('Har bori pe 20 rupaye bhada.', false), // 20,000 + 1,000
        ('Transport charge 20 rupaye lagega per bag.', false), // 20,000 + 1,000
        ('Freight 5 rupaye per bag.', true), // 20,000 + 250
        ('Freight 20 rupaye.', true), // 20,000 + 20
      ]) {
        final a = fifty(d, freight, 400, freight);
        final c = d.compare([a, b]);
        expect(c.total.lowest, {lowest ? a : b}, reason: freight);
        expect(c.total.note, 'Freight is added to each total.', reason: freight);
      }
      // Flat freight for a whole quantity stays flat, not per bag.
      final flat = fifty(d, 'Flat', 400, '50 bori ka bhada 500 rupaye.'); // 20,000 + 500 = 20,500
      expect(d.compare([flat, b]).columns.first[QuoteField.freight]!.perUnit, isNull);
      expect(d.compare([flat, b]).total.lowest, {flat, b});

      final recap = fifty(d, 'Recap', 400, 'Theek hai.', recap: 'As discussed:\nFreight: ₹20 per bag');
      expect(d.compare([recap, b]).total.lowest, {b});
    });

    test('freight per ton is worked out for a quantity in kg', () {
      final d = _Db();
      int steel(String name, int rate, String freight) => d.call(d.person(name), [
        ('other', 'Sariya $rate rupaye per kg, GST included.'),
        ('user', '2000 kg chahiye.'),
        ('other', freight),
      ]);
      final a = steel('A', 60, 'Freight 1500 rupaye per ton.'); // 1,20,000 + 3,000
      final b = steel('B', 61, 'Transport free.'); // 1,22,000
      expect(d.compare([a, b]).total.lowest, {b});
    });

    test('freight per something the quantity is not in is left out, and it says so', () {
      final d = _Db();
      final a = fifty(d, 'A', 400, 'Freight 1500 rupaye per ton.');
      final b = fifty(d, 'B', 410, 'Transport free.');
      final c = d.compare([a, b]);
      expect(c.columns.first[QuoteField.freight]!.text, '₹1,500 per ton');
      expect(c.total.lowest, {a});
      expect(c.total.note, "Freight for A can't be worked out for this quantity: the totals may change.");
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

    test('freight per unit read by the model is added for the whole quantity', () async {
      int fifty(String name, int rate, String freight) => d.call(d.person(name), [
        ('other', 'Cement $rate rupaye per bori, GST included.'),
        ('user', '50 bori chahiye.'),
        ('other', freight),
      ]);
      final b = fifty('B', 410, 'Transport free.'); // 20,500
      for (final (value, perUnit, lowest) in [
        ('₹20 per bag', 'bag', false),
        ('₹20 per bag', null, false),
        ('₹20 freight per bag', null, false),
        ('₹20', null, true),
      ]) {
        final a = fifty('A $value $perUnit', 400, 'Gaadi ka 20 lagega.');
        llm.enqueueJson(answer([
          {'field': 'freight', 'value': value, 'turn_idx': 2, 'rupees': 20, 'per_unit': perUnit},
        ]));
        await reader.read([a]);
        final c = d.compare([a, b]);
        expect(c.columns.first[QuoteField.freight]!.origin, QuoteOrigin.ai);
        expect(c.total.lowest, {lowest ? a : b}, reason: '$value, $perUnit');
      }
      // The unit goes with the amount it was said for.
      QuoteCell cell(num rupees) => QuoteDetail(
        field: QuoteField.freight,
        value: '₹20 per bag, at least ₹500',
        turnIdx: 2,
        rupees: rupees,
      ).toCell(QuoteSource(callId: b));
      expect(cell(20).perUnit, 'bag');
      expect(cell(500).perUnit, isNull);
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
