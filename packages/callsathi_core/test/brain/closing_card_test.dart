// "Before you hang up": what was said on this call, what changed since last
// time and what nobody said, on one card when the call is wrapping up.
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  late Script h;
  // Wednesday 7 Jan 2026, 11:30 IST.
  final wed = DateTime.utc(2026, 1, 7, 6).millisecondsSinceEpoch;
  late int me, live;
  setUp(() async {
    h = Script();
    await h.init();
    me = h.store.people.ensureForNumber(first);
    live = h.store.calls.insertCall(personId: me, sourceKey: 'live', e164: first, direction: CallDirection.incoming,
        startedAtMs: wed, endedAtMs: wed, durationS: 0, ingestState: IngestState.indexed);
  });
  tearDown(() => h.close());

  /// The cards a call gives: one line every [gapS] seconds. "U:" is the User,
  /// "T:" the other side, neither is not sure. "+30 " waits first.
  List<List<String>> cards(List<String> lines, {int gapS = 4, List<AssistAnswer>? all}) {
    final tips = InCallTips(h.db, personId: me, callId: live);
    final out = <List<String>>[];
    var at = 0;
    for (var l in lines) {
      at += gapS * 1000;
      if (RegExp(r'^\+(\d+) ').firstMatch(l) case final m?) {
        at += int.parse(m[1]!) * 1000;
        l = l.substring(m.end);
      }
      final who = l.startsWith('U:') ? LiveSpeaker.user : l.startsWith('T:') ? LiveSpeaker.them : LiveSpeaker.unsure;
      if (who != LiveSpeaker.unsure) l = l.substring(2).trim();
      tips.hear(l, who: who, atMs: at, nowMs: wed);
      final t = tips.next(l, nowMs: wed, slotEmpty: true, who: who);
      if (t == null) continue;
      tips.given(t);
      all?.add(t);
      if (t.source == AssistSource.closing) out.add(t.lines);
    }
    return out;
  }

  test('said, and what nobody said', () {
    final all = <AssistAnswer>[];
    expect(
      cards(['TMT ka rate 65 rupaye kilo hai', '200 kilo chahiye', 'Maal Monday tak bhej dunga', 'theek hai, rakhta hoon'], all: all),
      [['Said: ₹65 per kg · 200 kg · Monday 12 Jan', 'Ask about: GST, freight, payment terms']],
    );
    expect(all.last.spoken, 'Ask about GST, freight and payment terms.');
    expect(all.last.label, 'This call');
    expect(AssistAnswer.fromJson(all.last.toJson())!.lines, all.last.lines, reason: 'crosses the isolate');
  });

  test('nothing missing: nothing to ask, nothing to say aloud', () {
    final all = <AssistAnswer>[];
    expect(
      cards(['TMT 65 rupaye kilo, GST extra, freight included', '30% advance dena hoga', 'TMT Monday tak deliver ho jayega', 'ok bye'], all: all),
      [['Said: ₹65 per kg · Monday 12 Jan · GST extra · freight included · 30% advance']],
    );
    expect(all.last.spoken, isNull);
  });

  test('negated GST and freight are extra on the card', () {
    expect(
      cards(['TMT 65 rupaye kilo', "That price doesn't include GST", 'Freight won’t be included', 'ok bye']).single.first,
      'Said: ₹65 per kg · GST extra · freight extra',
    );
  });

  test('no price: no card', () {
    expect(cards(['Kal milte hain', 'Maal Monday tak bhej dunga', '20 box chahiye', 'ok bye']), isEmpty);
    expect(cards(['500 rupaye bhej do', 'Advance 5000 de dena', 'bye']), isEmpty);
    expect(cards(['Cement 380 rupaye bag milega kya?', 'bye']), isEmpty, reason: 'only asked');
  });

  test('"thank you" ends a call only after a quiet while', () {
    expect(cards(['TMT ka rate 65 rupaye kilo hai', 'thank you']), isEmpty);
    expect(cards(['TMT ka rate 65 rupaye kilo hai', 'thank you', 'aur batao', '+30 thank you sir']), hasLength(1));
  });

  test('a goodbye that carries on: again only when something changed', () {
    expect(cards(['TMT ka rate 65 rupaye kilo hai', 'ok bye', 'haan bye bye']), hasLength(1));
    final twice = cards(['TMT ka rate 65 rupaye kilo hai', 'ok bye', 'arre suno, TMT 63 rupaye kilo final', 'ok bye']);
    expect([for (final c in twice) c.first], ['Said: ₹65 per kg', 'Said: ₹63 per kg']);
  });

  test('the last price stands; a refused, asked or old one does not', () {
    String said(List<String> lines) => cards([...lines, 'ok bye']).single.first;
    expect(said(['TMT 68 rupaye kilo', 'TMT 66 rupaye kilo', '65 rupaye final']), 'Said: ₹65 per kg');
    expect(said(['TMT 68 rupaye kilo', '60 rupaye mein doge kya?']), 'Said: ₹68 per kg');
    expect(said(['TMT 68 rupaye kilo', '60 rupaye kilo nahi ho payega']), 'Said: ₹68 per kg');
    expect(said(['TMT 68 rupaye kilo', 'pehle 60 rupaye kilo tha']), 'Said: ₹68 per kg');
    expect(said(['TMT 68 rupaye kilo', '5000 rupaye advance de dena']), 'Said: ₹68 per kg');
    expect(said(['TMT 68 rupaye kilo', 'U: 64 rupaye kilo final karo']), 'Said: ₹64 per kg (you)');
  });

  test('English "the" says nothing about the past; Hindi "the" (were) does', () {
    String said(List<String> lines) => cards([...lines, 'ok bye']).single.first;
    expect(said(['The rate is Rs 62 per kg']), 'Said: ₹62 per kg');
    expect(said(['TMT at the ₹62 per kg rate']), 'Said: ₹62 per kg');
    expect(said(['The रेट ₹62 per kg']), 'Said: ₹62 per kg');
    expect(ChangedTerms.isAside('For a 20 kg box the rate is ₹62 per kg'), isFalse);
    expect(ChangedTerms.isAside('65 rupaye kilo the rate includes delivery'), isFalse);
    expect(said(['TMT 68 rupaye kilo', 'the भाव is ₹62']), 'Said: ₹62 per kg');
    expect(said(['TMT 68 rupaye kilo', 'We will send the 200 kg']), 'Said: ₹68 per kg · 200 kg');
    expect(said(['TMT 68 rupaye kilo', 'The advance will be 30 percent']), 'Said: ₹68 per kg · 30% advance');
    expect(said(['TMT 68 rupaye kilo', '60 rupaye kilo the, 66 rupaye kilo final']), 'Said: ₹66 per kg');
    expect(said(['TMT 68 rupaye kilo', 'aap 60 rupaye de rahe the lekin 65 rupaye kilo final']), 'Said: ₹65 per kg');
    expect(ChangedTerms.isAside('aap 60 de rahe the lekin 65 lunga'), isTrue);
    for (final old in [
      '60 rupaye kilo the',
      '60 rupaye kilo bole the.',
      '60 rupaye kilo the na',
      '60 rupaye the humare paas',
      '60 rupaye kilo थे',
      'The old rate was 60 rupaye kilo',
      '200 kilo mangwaye the',
      '30 percent advance the bhai',
      'aap bol rahe the ki 64 rupaye kilo',
      'wo log bole the 64 rupaye kilo',
      '64 rupaye kilo the pichhle hafte',
      'hum le rahe the 60 rupaye mein',
    ]) {
      expect(said(['TMT 68 rupaye kilo', old]), 'Said: ₹68 per kg', reason: old);
    }
  });

  test('two items: the last one by name, and how many more', () {
    expect(
      cards(['TMT 65 rupaye kilo, GST extra', 'Cement 380 rupaye bag', '50 bag chahiye', 'ok bye']).single.first,
      'Said: Cement ₹380 per bag · 50 bags · +1 more item',
    );
    expect(
      cards(['TMT 65 rupaye kilo', 'Cement 380 rupaye bag', 'TMT 200 kilo bhej dena', 'ok bye']).single.first,
      'Said: TMT ₹65 per kg · 200 kg · +1 more item',
    );
    expect(cards(['TMT 65 rupaye kilo', 'tension mat lo, 64 rupaye kilo', 'ok bye']).single.first, 'Said: ₹64 per kg', reason: 'not an item');
  });

  test('two items in one line each keep their own price, and floor tiles are not wall tiles', () {
    expect(
      cards(['Tiles 45 rupaye box', 'Cement 380 rupaye bag aur TMT 65 rupaye kilo', 'ok bye']).single.first,
      'Said: TMT ₹65 per kg · +2 more items',
    );
    expect(
      cards(['Cement 380 rupaye bag aur TMT 65 rupaye kilo', 'Cement 50 bag chahiye', 'ok bye']).single.first,
      'Said: Cement ₹380 per bag · 50 bags · +1 more item',
    );
    expect(
      cards(['Cement 380 rupaye bag and TMT 65 rupaye kilo', 'ok bye']).single.first,
      'Said: TMT ₹65 per kg · +1 more item',
    );
    expect(
      cards(['Cement 380 rupaye bag TMT 65 rupaye kilo', 'ok bye']).single.first,
      'Said: TMT ₹65 per kg · +1 more item',
    );
    expect(cards(['Cement aur TMT 65 rupaye kilo', 'ok bye']).single.first, 'Said: ₹65 per kg', reason: 'the TMT one');
    final db = h.db.db;
    final pastCall = h.store.calls.insertCall(personId: me, sourceKey: 'tiles-past', e164: first,
        direction: CallDirection.incoming, startedAtMs: wed - 86400000, endedAtMs: wed - 86400000 + 60000,
        durationS: 60, ingestState: IngestState.indexed);
    db.execute("INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) "
        "VALUES (?,?,0,0,0,0,1000,'wall tiles and floor tiles','','tiles')", [pastCall, me]);
    final pId = db.lastInsertRowId;
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item','wall tiles',0)", [pId, pastCall]);
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item','floor tiles',0)", [pId, pastCall]);
    expect(
      cards(['wall tiles 62 rupaye box', 'floor tiles 45 rupaye box', 'ok bye']).single.first,
      'Said: Floor tiles ₹45 per box · +1 more item',
    );
  });

  test('loading charges and per-unit discounts do not replace the item price', () {
    String said(List<String> lines) => cards([...lines, 'ok bye']).single.first;
    expect(said(['Cement 380 rupaye bag', 'loading 5 rupaye bag extra lagega']), 'Said: ₹380 per bag');
    expect(said(['Cement 380 rupaye bag', '5 rupaye bag loading lagega']), 'Said: ₹380 per bag');
    expect(said(['TMT 62 rupaye kilo', '2 rupaye kilo kam kar dunga']), 'Said: ₹62 per kg');
    expect(said(['Cement 380 rupaye bag', '5 rupees per bag less']), 'Said: ₹380 per bag');
    expect(said(['Cement 380 rupaye bag', '5 rupaye bag discount dunga']), 'Said: ₹380 per bag');
    expect(said(['Cement 380 rupaye bag, loading 5 rupaye bag extra']), 'Said: ₹380 per bag');
    expect(cards(['loading 5 rupaye bag extra lagega', 'ok bye']), isEmpty);
    expect(cards(['2 rupaye kilo kam kar dunga', 'ok bye']), isEmpty);
    // These words do not make a price any less of one.
    expect(said(['GST included 62 rupaye kilo']), 'Said: ₹62 per kg · GST included');
    expect(said(['62 rupaye kilo kam se kam 100 kilo']), startsWith('Said: ₹62 per kg'));
    expect(said(['62 rupaye kilo, isse kam nahi hoga']), 'Said: ₹62 per kg');
    expect(said(['TMT 62 rupaye kilo cash']), 'Said: ₹62 per kg');
    expect(said(['Cement 380 rupaye bag GST extra']), 'Said: ₹380 per bag · GST extra');
    expect(said(['Cement 380 rupaye bag GST included']), 'Said: ₹380 per bag · GST included');
    expect(said(['Cement 380 rupaye bag delivery free']), 'Said: ₹380 per bag · freight included');
  });

  test('counts that are not how many', () {
    String said(String line) => cards(['Cement 380 rupaye bag', line, 'ok bye']).single.first;
    for (final line in [
      '50 kilo ka bag aata hai',
      '5 din lagega',
      '100 bag se zyada pe discount, agar loge',
      'pehle 40 bag liya tha',
      'kitne chahiye, 50 bag?',
      'aadha maal, 25 bag',
    ]) {
      expect(said(line), 'Said: ₹380 per bag', reason: line);
    }
    expect(said('100 bag chahiye'), 'Said: ₹380 per bag · 100 bags');
  });

  test('what changed since last time, only while it stands', () {
    final db = h.db.db;
    final call = h.store.calls.insertCall(personId: me, sourceKey: 'past', e164: first, direction: CallDirection.incoming,
        startedAtMs: wed - 5 * 86400000, endedAtMs: wed - 5 * 86400000 + 60000, durationS: 60, ingestState: IngestState.indexed);
    db.execute("INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,0,'other',4000,6000,'TMT 60, GST included')", [call]);
    db.execute("INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) "
        "VALUES (?,?,0,0,0,4000,6000,'TMT 60, GST included','','tmt rate')", [call, me]);
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item','TMT',4000)", [db.lastInsertRowId, call]);
    db.execute("INSERT INTO promise(call_id,person_id,turn_idx,owed_by,what,due_at,confidence,extraction_key) VALUES (?,?,0,'other','Deliver TMT',?,0.9,'k')",
        [call, me, endOfIstDayMs(DateTime.utc(2026, 1, 9))]);
    final lines = ['TMT 65 rupaye kilo, GST extra', 'TMT Monday tak bhej dunga'];
    expect(cards([...lines, 'ok bye']).single.sublist(0, 2), [
      'Said: ₹65 per kg · Monday 12 Jan · GST extra',
      'Changed: date was Friday 9 Jan, GST was included',
    ]);
    expect(cards([...lines, 'GST included hai chalo', 'ok bye']).single[1], 'Changed: date was Friday 9 Jan');
  });

  test('a whole supplier call: the rate, the date, then the card', () async {
    final assists = <LiveAssist>[];
    h.brain.assists.listen(assists.add);
    final db = h.db.db;
    final call = h.store.calls.insertCall(personId: me, sourceKey: 'past', e164: first, direction: CallDirection.incoming,
        startedAtMs: h.now - 5 * 86400000, endedAtMs: h.now - 5 * 86400000 + 60000, durationS: 60, ingestState: IngestState.indexed);
    const line = 'TMT steel is ₹60 per kg.';
    db.execute("INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,0,'other',4000,6000,?)", [call, line]);
    db.execute("INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) "
        "VALUES (?,?,0,0,0,4000,6000,?,?,'tmt steel rate')", [call, me, line, line]);
    final passage = db.lastInsertRowId;
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item','TMT steel',4000)", [passage, call]);
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit,t_ms) VALUES (?,?,0,'amount','₹60',6000,'paise',4000)", [passage, call]);
    final friday = resolveDuePhrase('friday', h.now)!, days = friday.difference(istDate(h.now)).inDays + 3;
    db.execute("INSERT INTO promise(call_id,person_id,turn_idx,owed_by,what,due_at,confidence,extraction_key) VALUES (?,?,0,'other','Deliver TMT steel',?,0.9,'k')",
        [call, me, endOfIstDayMs(friday)]);
    await h.active();
    var at = 0.0;
    Future<void> say(String text) async {
      at += 3;
      h.sockets.last.emitFinal(text, startS: at);
      await flush();
      await h.advance(CallBrain.assistDebounceMs);
    }

    await say('TMT steel ka rate 65 rupaye kilo hai');
    await say('200 kilo chahiye');
    await say('TMT $days din mein bhej denge');
    await say('theek hai, bye');
    // The rate, then the date, then the card.
    expect([for (final a in assists) if (a.kind != LiveAssistKind.clear) a.changedQuote?.amountPaise ?? a.answer?.source],
        [6000, AssistSource.changed, AssistSource.closing]);
    final card = assists.lastWhere((a) => a.kind == LiveAssistKind.tip).answer!;
    expect(card.source, AssistSource.closing);
    expect(card.lines, [
      matches(r'^Said: ₹65 per kg · 200 kg · Monday \d+ \w+$'),
      matches(r'^Changed: rate was ₹60, date was Friday \d+ \w+$'),
      'Ask about: GST, freight, payment terms',
    ]);
    expect(h.llm.requests, isEmpty, reason: 'no model call');
  });
}
