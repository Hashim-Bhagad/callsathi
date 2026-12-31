// In-call tips: said without being asked, from the phone alone. Their word,
// the User's day, another price, terms not said yet, and what someone else
// said when this Person never did.
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

const third = '+919800000003';

void main() {
  test('a promised day, not a question, a refusal, the past or a rate', () {
    final wed = DateTime.utc(2026, 12, 23, 6).millisecondsSinceEpoch;
    for (final (text, day) in [
      ('Friday tak bhej dunga', 25),
      ('kal pakka deliver ho jayega', 24),
      ('do din mein mil jayega', 25),
      ('शुक्रवार तक भेज दूंगा', 25),
      ('I will send it tomorrow', 24),
      ('by Friday', 25),
    ]) {
      expect(promisedDay(text, nowMs: wed)?.day, day, reason: text);
    }
    for (final text in [
      'kal tak ho jayega kya?',
      'kal bheja tha',
      'Friday tak nahi ho payega',
      'kal rate badh jayega',
      'main bhej dunga',
      'sun, main bhej dunga',
      'Friday ko chhutti hai',
    ]) {
      expect(promisedDay(text, nowMs: wed), isNull, reason: text);
    }
  });

  test('until when a price stands, or how long a credit runs, is no promised day', () {
    final wed = DateTime.utc(2026, 12, 23, 6).millisecondsSinceEpoch;
    for (final text in [
      'Yeh rate Friday tak valid hai',
      'Rate Friday tak hai',
      'Yeh bhav kal tak rahega',
      'Offer Friday tak hai',
      'The quotation will be valid by Friday',
      'यह रेट शुक्रवार तक है',
      'यह भाव शुक्रवार तक वैलिड है',
      'Hum 30 din ka credit denge',
      '15 din ki udhaar denge',
      'Credit 30 din ka milega',
      '30 days credit will be given',
      '30 दिन का उधार देंगे',
      '7 din ki warranty milegi',
    ]) {
      expect(promisedDay(text, nowMs: wed), isNull, reason: text);
    }
    for (final (text, day) in [
      ('Rate Friday tak bhej dunga', 25),
      ('Rate Friday tak confirm kar dunga', 25),
      ('Bhav woh Friday tak bhej raha hai', 25),
      ('Quotation Friday tak', 25),
      ('Price list by Friday', 25),
      ('Maal Friday tak, rate wahi hai', 25),
      ('Yeh rate Friday tak valid hai, maal kal pahunch jayega', 24),
      ('30 din ka credit denge, maal Friday tak pahunch jayega', 25),
      ('Payment 2 din mein karenge', 25),
      ('3 din mein credit ho jayega', 26),
      ('Credit 3 din mein ho jayega', 26),
      ('Maal Friday tak aapke paas hai', 25),
      ('शुक्रवार तक माल भेज देंगे', 25),
      ('2 दिन में मिल जाएगा', 25),
      ('We will deliver by Friday', 25),
    ]) {
      expect(promisedDay(text, nowMs: wed)?.day, day, reason: text);
    }
  });

  late Script h;
  final assists = <LiveAssist>[];
  setUp(() async {
    h = Script();
    await h.init();
    assists.clear();
    h.brain.assists.listen(assists.add);
  });
  tearDown(() => h.close());

  var n = 0;
  void name(String number, String display) => h.db.db.execute(
    "UPDATE person SET display_name = ?, name_source = 'saved', contact_lookup_key = ? WHERE id = ?",
    [display, 'lk:$display', h.store.people.ensureForNumber(number)],
  );

  int past(String number, String line, {String keywords = '', List<String> items = const [], int? rupees, int daysAgo = 7,
      bool sample = false}) {
    final db = h.db.db;
    final person = h.store.people.ensureForNumber(number);
    final call = h.store.calls.insertCall(personId: person, sourceKey: 'tip:${n++}', e164: number,
        direction: CallDirection.incoming, startedAtMs: h.now - daysAgo * 86400000, endedAtMs: h.now - daysAgo * 86400000 + 60000,
        durationS: 60, ingestState: IngestState.indexed);
    if (sample) db.execute('UPDATE call SET is_sample = 1 WHERE id = ?', [call]);
    db.execute("INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,0,'other',4000,6000,?)", [call, line]);
    db.execute('INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
        'VALUES (?,?,0,0,0,4000,6000,?,?,?)', [call, person, line, line, keywords]);
    final passage = db.lastInsertRowId;
    for (final i in items) {
      db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item',?,4000)", [passage, call, i]);
    }
    if (rupees != null) {
      db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit,t_ms) VALUES (?,?,0,'amount',?,?,'paise',4000)",
          [passage, call, '₹$rupees', rupees * 100]);
    }
    return call;
  }

  int tmt(String number, int rupees, {int daysAgo = 7, bool sample = false, String grade = ''}) => past(number,
      'TMT steel$grade is ₹$rupees per kg.', keywords: 'tmt steel rate', items: ['TMT steel'], rupees: rupees, daysAgo: daysAgo, sample: sample);

  /// A dated Promise from [number] that came [late] days after its day.
  void dated(String number, int late, {int daysAgo = 20}) {
    final call = past(number, 'I will send it.', daysAgo: daysAgo + 2);
    h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,due_at,status,confidence,extraction_key) VALUES (?,?,'other','Send it',?,'done',0.9,?)",
        [call, h.store.calls.byId(call)!.personId, h.now - daysAgo * 86400000, 'd${n++}']);
    recordOutcome(h.db, h.db.db.lastInsertRowId, late: late, nowMs: h.now);
  }

  var at = 0.0;
  Future<void> say(String text) async {
    at += 3;
    h.sockets.last.emitFinal(text, startS: at);
    await flush();
    await h.advance(CallBrain.assistDebounceMs);
  }

  List<AssistAnswer> tips([AssistSource? s]) => [
    for (final a in assists)
      if (a.kind == LiveAssistKind.tip && (s == null || a.answer!.source == s)) a.answer!,
  ];

  test('a day from someone whose dates slip: the count, the plan, once a call', () async {
    for (final late in [0, 3, 2, 3, 6]) {
      dated(first, late);
    }
    await h.active();
    await say('Friday tak bhej dunga');
    final t = tips().single;
    expect(t.source, AssistSource.word);
    expect(t.text, 'Late on 4 of the last 5 dates, usually by 3 days');
    expect(t.detail, matches(RegExp(r'^Plan for Mon .*, not Fri ')));
    expect(t.spoken, startsWith('Late 4 of the last 5 times'));
    expect(LiveAssist.fromJson(assists.last.toJson())!.answer!.spoken, t.spoken, reason: 'crosses the isolate');
    await say('Saturday tak bhej dunga');
    expect(tips(AssistSource.word), hasLength(1));
    expect(h.llm.requests, isEmpty, reason: 'no model call');
  });

  test('kept dates are shown, not spoken; two known dates say nothing', () async {
    dated(first, 0);
    dated(first, 0);
    await h.active();
    await say('Friday tak bhej dunga');
    expect(tips(), isEmpty);
    dated(first, 0);
    await say('Saturday tak bhej dunga');
    expect((tips().single.text, tips().single.spoken), ('Kept 3 of the last 3 dates', null));
  });

  test('what the User already promised for that day', () async {
    name(second, 'Priya');
    final call = past(second, 'Drawings.');
    final friday = resolveDuePhrase('friday', h.now)!;
    h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,due_at,confidence,extraction_key) VALUES (?,?,'user','Send the drawings',?,0.9,'u1')",
        [call, h.store.calls.byId(call)!.personId, endOfIstDayMs(friday)]);
    await h.active();
    await say('Saturday tak bhej dunga');
    expect(tips(), isEmpty);
    await say('Friday tak bhej dunga');
    final t = tips().single;
    expect(t.source, AssistSource.busy);
    expect(t.detail, 'Send the drawings (Priya)');
  });

  test('another supplier’s lower price for the same thing, with the gap', () async {
    name(second, 'Suresh');
    name(third, 'Mahesh');
    final call = tmt(second, 58);
    tmt(third, 60);
    // Another day in India than in UTC: the ear and the card give one date.
    h.db.db.execute('UPDATE call SET started_at = started_at / 86400000 * 86400000 + 20 * 3600000 WHERE id = ?', [call]);
    await h.active();
    await say('TMT steel ka rate 62 rupaye kilo hai');
    final t = tips().single;
    expect((t.source, t.text, t.callId), (AssistSource.topic, 'Suresh: ₹58 per kg', call));
    expect(t.detail, '₹4 per kg less. Check GST and freight.');
    expect(t.spoken, startsWith('Suresh quoted 58 rupees per kg'));
    expect(t.label, startsWith('Another call · '));
    expect(t.spoken, contains(' on ${t.label.split(' · ').last}.'));
    await say('TMT steel 62 rupaye kilo final');
    expect(tips(), hasLength(1), reason: 'said once');
  });

  test('a dearer price is shown, not spoken; other grades, units, old and Sample prices are left out', () async {
    name(second, 'Suresh');
    tmt(second, 50, daysAgo: 90);
    tmt(second, 51, sample: true);
    tmt(third, 52, grade: ' Fe550');
    await h.active();
    await say('TMT steel Fe500 ka rate 62 rupaye kilo hai');
    expect(tips(AssistSource.topic), isEmpty);
    tmt(second, 66);
    await say('TMT steel Fe500 ka bhav 62 rupaye kilo');
    final t = tips(AssistSource.topic).single;
    expect(t.text, 'Suresh: ₹66 per kg');
    expect(t.spoken, isNull);
  });

  test('a question this Person never answered: who did, by name', () async {
    name(second, 'Priya');
    past(second, 'The Baner slab casting is done.', keywords: 'baner slab casting');
    await h.active();
    await say('Baner slab casting ho gaya kya?');
    final t = tips().single;
    expect((t.source, t.text), (AssistSource.topic, 'Priya: The Baner slab casting is done.'));
    // Their own Memory still comes first.
    past(first, 'The Baner slab casting is on Friday.', keywords: 'baner slab casting', daysAgo: 1);
    await say('Baner slab casting kab hai?');
    final own = assists.lastWhere((a) => a.kind == LiveAssistKind.answer).answer!;
    expect(own.text, 'The Baner slab casting is on Friday.');
    expect(own.spoken, contains('The Baner slab casting is on Friday.'));
  });

  test('terms nobody said, at the end of the talk about a rate', () async {
    await h.active();
    await say('TMT ka rate 62 rupaye kilo hai');
    await say('GST alag se lagega');
    expect(tips(), isEmpty, reason: 'too soon to nag');
    await say('theek hai, baad mein baat karte hain');
    final t = tips().single;
    expect((t.source, t.text), (AssistSource.closing, 'Before you hang up'));
    expect(t.lines, ['Said: ₹62 per kg · GST extra', 'Ask about: freight, delivery time, payment terms']);
    expect(t.spoken, 'Ask about freight, delivery time and payment terms.');
    await say('ok bye');
    expect(tips(), hasLength(1));
  });

  test('a call with no rate gets no list of terms', () async {
    await h.active();
    await say('500 rupaye bhej do');
    await say('ok bye');
    expect(tips(), isEmpty);
  });

  test('erasing the other Person takes their price away mid-call', () async {
    name(second, 'Suresh');
    tmt(second, 58);
    await h.active();
    await say('TMT steel 62 rupaye kilo');
    expect(tips(AssistSource.topic), hasLength(1));
    await h.lifecycle.deletePerson(h.store.people.byNumber(second)!.id);
    h.brain.onCommand(const PrivacyChanged());
    await flush();
    expect(assists.last.kind, LiveAssistKind.clear);
    await say('TMT steel 63 rupaye kilo');
    expect(tips(AssistSource.topic), hasLength(1));
  });
}
