// In-call assist (design 19 Dec, builder 1 "Live"): one automatic local
// answer in the Quick answer slot, a verified changed quote, and local
// research suggestions. Offline, no model calls.
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/brain/assist.dart' show spokenLine;
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  group('question words', () {
    test('Hindi, Hinglish, English, Marathi and Tamil questions', () {
      for (final q in [
        'TMT ka rate kya hai',
        'kitna lagega',
        'माल कब मिलेगा',
        'delivery by Friday?',
        'किती झाले',
        'எவ்வளவு ஆகும்',
        'What is the price of tiles',
        'tile ka rate batao',
      ]) {
        expect(isAssistQuestion(q), isTrue, reason: q);
      }
    });

    test('never acknowledgements, reported or quoted questions, or negation', () {
      for (final q in [
        'ok',
        'haan ji',
        'theek hai',
        'ठीक है',
        'usne pucha kitna lagega',
        '"kitna lagega?" he asked',
        'he asked if delivery is Friday',
        'koi sawaal nahi',
        'kitna bhi ho chalega',
        'माल आ गया',
      ]) {
        expect(isAssistQuestion(q), isFalse, reason: q);
      }
    });
  });

  group('research intent', () {
    test('the demo line: item and city, grade and unit still missing', () {
      final d = detectResearch('Main Pune ka TMT rate check karke batata hoon')!;
      expect((d.kind, d.item, d.location, d.grade, d.unit), (ResearchKind.price, 'TMT', 'Pune', null, null));
      expect(d.offer, isTrue);
    });

    test('English, Devanagari, grades, units and a subject said just before', () {
      final en = detectResearch('let me find out the price of 12 mm TMT bars in Mumbai')!;
      expect((en.item, en.grade, en.location), ('TMT bars', '12 mm', 'Mumbai'));
      final hi = detectResearch('सरिया का भाव पता करके बताता हूँ')!;
      expect(hi.item, 'सरिया');
      final graded = detectResearch('Fe500 TMT ka rate per kg check karke batata hoon')!;
      expect((graded.item, graded.grade, graded.unit), ('TMT', 'Fe500', 'kg'));
      final split = detectResearch('main check karke batata hoon', earlier: 'Pune mein cement ka rate kya chal raha hai')!;
      expect((split.item, split.location), ('cement', 'Pune'));
      expect(detectResearch('rate pata nahi, main TMT ka rate check karke batata hoon')?.item, 'TMT');
      expect(detectResearch('can you check the cement price in Pune')?.offer, isFalse, reason: 'a request, not an offer');
    });

    test('negation, done checks, private checks, reminders and no subject', () {
      for (final t in [
        'TMT rate check mat karo',
        'maine TMT rate already check kar liya',
        'I already checked the TMT price',
        "don't search the cement price",
        'TMT ka rate check nahi karunga',
        'भाव पता नहीं करना',
        'bank balance check karke batata hoon',
        'remind me to check the cement rate',
        'check karke batata hoon',
        'TMT ka rate 60 hai',
      ]) {
        expect(detectResearch(t), isNull, reason: t);
      }
      expect(detectResearch('Ramesh ka rate check karke batata hoon', names: ['Ramesh']), isNull, reason: 'a name is not an item');
    });

    test('the suggestion carries typed fields only, and round trips', () {
      const s = ResearchSuggestion(
        id: 'abc',
        sequence: 1,
        callToken: 'tok',
        kind: ResearchKind.price,
        detectedAtMs: 5,
        item: 'TMT',
        grade: '10 mm Fe500',
        location: 'Pune',
        unit: 'kg',
      );
      expect(s.query, 'TMT 10 mm Fe500 Pune INR per kg');
      expect(s.missing, isEmpty);
      final back = ResearchSuggestion.fromJson(s.toJson())!;
      expect((back.id, back.item, back.grade, back.location, back.unit, back.query), (
        'abc',
        'TMT',
        '10 mm Fe500',
        'Pune',
        'kg',
        s.query,
      ));
      expect(const ResearchSuggestion(id: 'x', sequence: 1, callToken: 't', kind: ResearchKind.price, detectedAtMs: 0).query, isNull);
      expect(ResearchSuggestion.fromJson({...s.toJson(), 'v': 99}), isNull);
      expect(ResearchSuggestion.fromJson({...s.toJson(), 'item': '9812345678'})?.item, isNull, reason: 'a number never passes');
      expect(safeResearchField('a@b.com'), isNull);
      expect(safeResearchField('x' * 41), isNull);
      expect(safeResearchField('TMT ९८७६५ ४३२१०'), isNull);
      expect(safeResearchField('TMT ५००'), 'TMT ५००');
      expect(safeResearchField(' TMT  bars '), 'TMT bars');
    });
  });

  group('changed quote rules', () {
    const past = LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 6000, unit: 'kg', line: 'TMT Fe500 is ₹60 per kg.');
    test('same item, unit and grade at another rate is a verified change', () {
      expect(quoteChange(past, 'TMT Fe500 65 rupaye kilo'), QuoteChangeKind.changed);
      expect(quoteChange(past, 'TMT 65 rupaye kilo'), QuoteChangeKind.changed, reason: 'no grade said: the item and unit decide');
    });
    test('another grade is another thing; a missing unit shows the prior quote alone', () {
      expect(quoteChange(past, 'TMT Fe550 65 rupaye kilo'), QuoteChangeKind.otherGrade);
      expect(quoteChange(past, '12 mm TMT 65 rupaye kilo', earlier: ['10 mm ka']), QuoteChangeKind.changed,
          reason: 'the past line names no size');
      expect(quoteChange(past, 'TMT Fe500 65 rupaye'), QuoteChangeKind.priorOnly);
      expect(quoteChange(const LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 6000, line: 'TMT is ₹60.'), 'TMT 65 rupaye kilo'),
          QuoteChangeKind.priorOnly);
      expect(quoteChange(const LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 6500, unit: 'kg', same: true), 'TMT 65 rupaye kilo'),
          QuoteChangeKind.same);
    });
    test('the same price said twice is read with the unit it was given', () {
      expect(liveUnit('TMT 62 rupaye, haan 62 rupaye kilo'), 'kg');
      expect(liveUnit('TMT 62 rupaye kilo, haan 62 rupaye'), 'kg');
      expect(liveUnit('₹500 per bag, nahi ₹500 per kg'), 'kg');
      expect(quoteChange(past, 'TMT 65 rupaye, haan 65 rupaye kilo'), QuoteChangeKind.changed);
    });
    test('a bar size said in sut is the mm size it is sold as', () {
      for (final (said, mm) in [
        ('4 sut sariya', '12 mm'),
        ('3 sut ka rod', '10 mm'),
        ('5 soot TMT', '16 mm'),
        ('6 सूत सरिया', '20 mm'),
        ('8 sut', '25 mm'),
        ('2.5 sut', '8 mm'),
        ('10 sut ka bar', '32 mm'),
      ]) {
        expect(gradesIn(said), [mm], reason: said);
      }
      final d = detectResearch('4 sut sariya ka rate check karke batata hoon')!;
      expect(d.grade, '12 mm');
      expect(gradesConflict(gradesIn('4 sut sariya'), gradesIn('12 mm TMT')), isFalse);
      expect(gradesConflict(gradesIn('3 sut sariya'), gradesIn('12 mm TMT')), isTrue);
      for (final (said, grades) in [
        ('12 mm TMT ka rate', ['12 mm']),
        ('4 mm ply chahiye', ['4 mm']),
        ('8mm sariya', ['8 mm']),
        ('6 एमएम सरिया', ['6 mm']),
        ('10 मिमी की छड़', ['10 mm']),
        ('Fe500 12 mm', ['12 mm', 'Fe500']),
        ('53 grade cement', ['53 grade']),
        ('OPC cement 380 rupaye', ['OPC']),
        ('5 suti saree bhejo', <String>[]),
        ('5 सूती साड़ी', <String>[]),
        ('4 bag cement', <String>[]),
        ('Charge 4 rupees per kg', <String>[]),
      ]) {
        expect(gradesIn(said), grades, reason: said);
      }
    });

    test('a line for the earbuds reads amounts and areas whole', () {
      for (final (text, spoken) in [
        ('Pay ₹1.5 lakh for 2.5 sq mm wire', 'Pay 1.5 lakh rupees for 2.5 square mm wire'),
        ('Pay ₹2 crore', 'Pay 2 crore rupees'),
        ('₹1 lakh 20 hazaar de dunga', '1 lakh 20 hazaar rupees de dunga'),
        ('₹50 हज़ार भेज दूंगा', '50 हज़ार rupees भेज दूंगा'),
        ('₹5 लाख का काम', '5 लाख rupees का काम'),
        ('₹5k advance', '5k rupees advance'),
        ('₹62 per sq metre', '62 rupees per square metre'),
        // As before.
        ('₹62 per sq ft', '62 rupees per square foot'),
        ('₹62 per sq m', '62 rupees per square metre'),
        ('₹62/sq ft.', '62 rupees/square foot.'),
        ('1200sq ft tiles', '1200square foot tiles'),
        ('₹ 1,25,000 on Friday', '125000 rupees on Friday'),
        ('₹65 kg ka rate', '65 rupees kg ka rate'),
        ('₹380 per bag', '380 rupees per bag'),
        ('₹99.50 crate', '99.50 rupees crate'),
        ('सरिया ₹60 किलो', 'सरिया 60 rupees किलो'),
        ('टाइल ₹62 लगेगा', 'टाइल 62 rupees लगेगा'),
        ('Ramesh · Friday', 'Ramesh, Friday'),
        ('Deliver the tiles', 'Deliver the tiles'),
      ]) {
        expect(spokenLine(text), spoken, reason: text);
      }
    });

    test('sizes of 100 mm and up and decimal sizes are kept distinct', () {
      expect(gradesIn('110 mm pipe'), ['110 mm']);
      expect(gradesIn('100 mm and 300 mm'), ['100 mm', '300 mm']);
      expect(gradesIn('1.5 mm sheet'), ['1.5 mm']);
      expect(gradesIn('2.5 mm sheet'), ['2.5 mm']);
      expect(gradesConflict(gradesIn('1.5 mm sheet'), gradesIn('2.5 mm sheet')), isTrue);
      expect(gradesConflict(gradesIn('100 mm pipe'), gradesIn('300 mm pipe')), isTrue);
      expect(gradesIn('1100 mm length'), isEmpty);
      const sheet = LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 8500, unit: 'kg', line: 'The 1.5 mm sheet is ₹85 per kg.');
      expect(quoteChange(sheet, '2.5 mm sheet 95 rupaye kilo'), QuoteChangeKind.otherGrade);
      expect(quoteChange(sheet, '1.5 mm sheet 95 rupaye kilo'), QuoteChangeKind.changed);
      final pipe = detectResearch('110 mm pipe ka rate check karke batata hoon')!;
      expect((pipe.item, pipe.grade), ('pipe', '110 mm'));
    });

    test('a newer size on the current line wins over an earlier size', () {
      const tenMm = LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 6200, unit: 'kg', line: 'TMT 10 mm is ₹62 per kg.');
      expect(quoteChange(tenMm, '12 mm TMT 60 rupaye kilo', earlier: ['10 mm TMT 62 rupaye kilo']), QuoteChangeKind.otherGrade);
      expect(quoteChange(tenMm, '10 mm TMT 60 rupaye kilo', earlier: ['12 mm TMT 62 rupaye kilo']), QuoteChangeKind.changed);
      // Earlier line still supplies a kind the current line did not name.
      const tenFe = LastQuote(callId: 1, calledAtMs: 0, atMs: 0, amountPaise: 6200, unit: 'kg', line: 'TMT 10 mm Fe500 is ₹62 per kg.');
      expect(quoteChange(tenFe, '10 mm TMT 60 rupaye kilo', earlier: ['Fe550 TMT ka rate']), QuoteChangeKind.otherGrade);
      expect(quoteChange(tenFe, '10 mm TMT 60 rupaye kilo', earlier: ['Fe500 TMT ka rate']), QuoteChangeKind.changed);
      // Two earlier sizes, none on current line: the newest earlier size wins.
      expect(quoteChange(tenMm, '60 rupaye kilo', earlier: ['10 mm TMT 62 rupaye kilo', '12 mm kitna hai?']), QuoteChangeKind.otherGrade);
    });

    test('another price never lends its unit', () {
      expect(liveUnit('TMT 62 rupaye kilo'), 'kg');
      expect(liveUnit('cement 400 rupaye bag, TMT 62 rupaye kilo'), 'kg');
      expect(liveUnit('cement 400 rupaye bag, TMT 62 rupaye'), isNull);
      expect(liveUnit('TMT 62 rupaye, haan 62 rupaye'), isNull);
      expect(liveUnit('TMT kilo mein milega'), isNull);
    });
  });

  group('live', () {
    late Script h;
    late MemoryLog log;
    final assists = <LiveAssist>[];
    final research = <ResearchSuggestion>[];
    setUp(() async {
      h = Script();
      log = MemoryLog();
      h.brainLog = log;
      await h.init();
      assists.clear();
      research.clear();
      h.brain.assists.listen(assists.add);
      h.brain.researchSuggestions.listen(research.add);
    });
    tearDown(() => h.close());

    var calls = 0;
    int past(String number, {required String original, required String rewrite, String keywords = '', List<String> items = const [],
        List<(String, num)> amounts = const [], int daysAgo = 7, MemoryStore? store}) {
      final s = store ?? h.store;
      final db = s.m.db;
      final person = s.people.ensureForNumber(number);
      final call = s.calls.insertCall(personId: person, sourceKey: 'assist:${calls++}', e164: number, direction: CallDirection.incoming,
          startedAtMs: h.now - daysAgo * 86400000, endedAtMs: h.now - daysAgo * 86400000 + 60000, durationS: 60,
          ingestState: IngestState.indexed);
      db.execute('INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,?,?,?,?,?)',
          [call, 0, 'other', 4000, 6000, original]);
      db.execute('INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
          'VALUES (?,?,?,?,?,?,?,?,?,?)', [call, person, 0, 0, 0, 4000, 6000, original, rewrite, keywords]);
      final passage = db.lastInsertRowId;
      for (final item in items) {
        db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item',?,4000)", [passage, call, item]);
      }
      for (final (raw, rupees) in amounts) {
        db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit,t_ms) VALUES (?,?,0,'amount',?,?,'paise',4000)",
            [passage, call, raw, (rupees * 100).round()]);
      }
      return call;
    }

    int tiles({String number = first, int rupees = 62, MemoryStore? store}) => past(number,
        original: '$rupees rupaye square foot padega', rewrite: 'Ramesh quotes ₹$rupees per sq ft for vitrified tiles.',
        keywords: 'tiles vitrified rate', items: ['Vitrified tile'], amounts: [('$rupees rupaye', rupees)], store: store);

    var at = 0.0;
    Future<void> say(String text, {double gap = 3, int wait = CallBrain.assistDebounceMs}) async {
      at += gap;
      h.sockets.last.emitFinal(text, startS: at);
      await flush();
      await h.advance(wait);
    }

    Iterable<LiveAssist> kind(LiveAssistKind k) => assists.where((x) => x.kind == k);

    test('a question gets one local answer with its source and date, then it goes', () async {
      final call = tiles();
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      final a = kind(LiveAssistKind.answer).single;
      expect(a.token, h.brain.token);
      expect(a.possible, isTrue, reason: 'live finals do not prove who asked');
      expect(a.answer!.source, AssistSource.quote);
      expect(a.answer!.text, '₹62 per sq ft');
      expect(a.answer!.detail, 'Ramesh quotes ₹62 per sq ft for vitrified tiles.');
      expect(a.answer!.callId, call);
      expect(a.answer!.label, startsWith('Memory · '));
      expect(LiveAssist.fromJson(a.toJson())!.answer!.text, '₹62 per sq ft', reason: 'crosses the isolate');
      expect(h.llm.requests, isEmpty, reason: 'no model call');
      await h.advance(CallBrain.assistShowMs);
      expect(assists.last.kind, LiveAssistKind.clear, reason: 'stale after 12 s');
    });

    // A call on 12 Dec in UTC and 13 Dec in India: the two dates can differ
    // only where the clock is not on India time.
    test('the spoken date is the date on the card', () async {
      final call = tiles();
      h.db.db.execute('UPDATE call SET started_at = ? WHERE id = ?', [DateTime.utc(2025, 12, 12, 20).millisecondsSinceEpoch, call]);
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      final a = kind(LiveAssistKind.answer).single.answer!;
      expect(a.spoken, startsWith('On ${a.label.split(' · ').last}: '));
    });

    test('waits for a split turn, and a repeated final changes nothing', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka', wait: 100);
      expect(assists, isEmpty);
      await say('rate kya hai?');
      expect(kind(LiveAssistKind.answer), hasLength(1));
      await say('rate kya hai?');
      await say('vitrified tile ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), hasLength(1), reason: 'the same evidence is already showing');
    });

    test('an open Promise comes before a quote', () async {
      final call = tiles();
      h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,due_phrase,confidence,extraction_key) VALUES (?,?,'other',?,?,0.9,'k1')",
          [call, h.store.calls.byId(call)!.personId, 'Deliver 200 boxes of vitrified tiles', 'by Friday']);
      await h.active();
      await say('tiles ki delivery kab hogi?');
      final a = kind(LiveAssistKind.answer).single.answer!;
      expect(a.source, AssistSource.promise);
      expect(a.text, 'Deliver 200 boxes of vitrified tiles');
      expect(a.detail, 'They promised this · by Friday');
      expect(a.label, startsWith('Promise · '));
    });

    test('Possible Promises (low confidence or needs review) are not stated as fact', () async {
      final call = tiles();
      final person = h.store.calls.byId(call)!.personId;
      h.db.db.execute(
        "INSERT INTO promise(call_id,person_id,owed_by,what,confidence,needs_review,user_confirmed,extraction_key) "
        "VALUES (?,?,'other','Deliver 200 boxes of tiles',0.4,0,0,'low1')",
        [call, person],
      );
      h.db.db.execute(
        "INSERT INTO promise(call_id,person_id,owed_by,what,confidence,needs_review,user_confirmed,extraction_key) "
        "VALUES (?,?,'user','Send tiles sample',0.9,1,0,'rev1')",
        [call, person],
      );
      await h.active();
      await say('tiles ki delivery kab hogi?');
      expect(kind(LiveAssistKind.answer).where((x) => x.answer!.source == AssistSource.promise), isEmpty);
      // Confirming a Possible Promise lets it answer as fact.
      h.db.db.execute("UPDATE promise SET user_confirmed = 1 WHERE extraction_key = 'low1'");
      await h.advance(CallBrain.assistWindowMs);
      await say('tiles ki delivery kab hogi?');
      final a = kind(LiveAssistKind.answer).last.answer!;
      expect(a.source, AssistSource.promise);
      expect(a.text, 'Deliver 200 boxes of tiles');
    });

    test('rate questions skip advances/payments and prefer the Other party quote over a User counter-offer', () async {
      // Older real rate from the Other party.
      past(first, original: 'tiles 62 rupaye square foot', rewrite: 'Tiles are ₹62 per sq ft.', keywords: 'tiles rate',
          items: ['tiles'], amounts: [('62 rupaye', 62)], daysAgo: 10);
      // Newer advance payment for the same item.
      past(first, original: 'tiles ka 50000 advance bhej diya', rewrite: 'He paid a ₹50,000 advance for the tiles.',
          keywords: 'tiles advance', items: ['tiles'], amounts: [('50000', 50000)], daysAgo: 2);
      // Newer counter-offer said by the User.
      final userCall = past(first, original: 'tiles 58 rupaye square foot mein de do',
          rewrite: 'User asked for tiles at ₹58 per sq ft.', keywords: 'tiles rate',
          items: ['tiles'], amounts: [('58 rupaye', 58)], daysAgo: 1);
      h.db.db.execute("UPDATE turn SET speaker = 'user' WHERE call_id = ?", [userCall]);
      await h.active();
      await say('tile ka rate kya hai?');
      final a = kind(LiveAssistKind.answer).single.answer!;
      expect(a.source, AssistSource.quote);
      expect(a.text, '₹62 per sq ft');
    });

    test('never another Person’s Memory', () async {
      tiles(number: second);
      h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,confidence,extraction_key) "
          "SELECT id,person_id,'other','Deliver vitrified tiles',0.9,'k2' FROM call");
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      await say('tiles ki delivery kab hogi?');
      expect(kind(LiveAssistKind.answer), isEmpty);
    });

    test('a past quote for another grade is not an answer', () async {
      past(first, original: 'Fe500 TMT 60 rupaye kilo', rewrite: 'TMT Fe500 is ₹60 per kg.', keywords: 'tmt steel', items: ['TMT'],
          amounts: [('60 rupaye', 60)]);
      await h.active();
      await say('Fe550 TMT ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), isEmpty);
      await say('Fe500 TMT ka rate kya hai?');
      expect(kind(LiveAssistKind.answer).single.answer!.text, '₹60 per kg');
    });

    test('speaker loss cancels pending work and empties the slot', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka rate kya hai?', wait: 100);
      h.speaker(false);
      await h.advance(1000);
      expect(kind(LiveAssistKind.answer), isEmpty, reason: 'the pending lookup is dropped');
      h.speaker(true);
      await flush();
      await say('vitrified tile ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), hasLength(1));
      h.speaker(false);
      await flush();
      expect(assists.last.kind, LiveAssistKind.clear);
    });

    test('a newer final makes an older pending lookup stale', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka rate kya hai?', wait: 200);
      await say('achha theek hai', gap: 1, wait: 400);
      // The last final is not a question: nothing shows.
      expect(kind(LiveAssistKind.answer), isEmpty);
    });

    test('a question asked just as the last answer expires is still answered', () async {
      tiles();
      past(first, original: 'cement 400 rupaye bag', rewrite: 'Cement is ₹400 per bag.', keywords: 'cement', items: ['cement'],
          amounts: [('400 rupaye', 400)]);
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      await h.advance(CallBrain.assistShowMs - 200);
      await say('cement ka rate kya hai?', gap: 20);
      expect([for (final x in assists) x.kind], [LiveAssistKind.answer, LiveAssistKind.clear, LiveAssistKind.answer]);
      expect(assists.last.answer!.text, '₹400 per bag');
      final order = [for (final x in assists) x.sequence];
      expect(order, [...order.toSet()]..sort(), reason: 'the overlay drops a sequence that is not higher than the last');
    });

    test('a Private change ends it, and a Private person never gets one', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), hasLength(1));
      await h.lifecycle.markPrivate(h.store.people.byNumber(first)!.id);
      h.brain.onCommand(const PrivacyChanged());
      await flush();
      expect(assists.last.kind, LiveAssistKind.clear);
      expect(h.brain.localAnswerFor('anything'), isNull);
      h.hang();
      await h.advance(10000);
      final sockets = h.sockets.length;
      assists.clear();
      await h.active();
      expect(h.sockets.length, sockets, reason: 'no stream for a Private person');
      expect(assists, isEmpty);
    });

    test('a replay answers from its own Memory, labelled', () async {
      tiles(rupees: 62);
      tiles(rupees: 59, store: h.sandbox.memory);
      h.brain.replayWav(Uint8List.fromList([...IoCaptureFiles.wavHeader(64000), ...Uint8List(64000)]), e164: first);
      h.simSockets.single.emitFinal('vitrified tile ka rate kya hai?', startS: 0);
      await flush();
      await h.advance(CallBrain.assistDebounceMs);
      final a = kind(LiveAssistKind.answer).single;
      expect(a.replay, isTrue);
      expect(a.answer!.text, '₹59 per sq ft');
      expect(h.brain.localAnswerFor(a.token), isNull, reason: 'the manual path skips replays');
    });

    test('a new Memory commit is read again, not served from the cache', () async {
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), isEmpty);
      tiles();
      // The same words within the window are a repeat: ask again later.
      await h.advance(CallBrain.assistWindowMs);
      await say('vitrified tile ka rate kya hai?');
      expect(kind(LiveAssistKind.answer), hasLength(1));
    });

    test('the manual tap reads the same local answer', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka rate');
      expect(kind(LiveAssistKind.answer), isEmpty, reason: 'not a question');
      expect(h.brain.localAnswerFor(h.brain.token!)?.text, '₹62 per sq ft');
      expect(h.brain.localAnswerFor('another'), isNull);
    });

    group('changed quote', () {
      void steel() => past(first, original: 'Fe500 TMT 60 rupaye kilo', rewrite: 'TMT Fe500 is ₹60 per kg.', keywords: 'tmt steel',
          items: ['TMT'], amounts: [('60 rupaye', 60)]);

      test('same item, unit and grade at a new rate: flagged, Trust unchanged', () async {
        steel();
        await h.active();
        final before = h.states.last.level;
        await say('Fe500 TMT 65 rupaye kilo');
        final q = h.views.last.lastQuote!;
        expect((q.amountPaise, q.unit, q.same), (6000, 'kg', false));
        final flag = kind(LiveAssistKind.quote).single;
        expect(flag.changedQuote, q);
        expect(h.states.last.level, before);
        expect(h.levels, isNot(contains(TrustLevel.beCareful)));
        // A privacy change re-reads Memory: the flag goes with the quote.
        h.brain.onCommand(const PrivacyChanged());
        await flush();
        expect(kind(LiveAssistKind.quote).last.changedQuote, isNull);
        await say('Fe500 TMT 66 rupaye kilo');
        expect(kind(LiveAssistKind.quote).last.changedQuote?.amountPaise, 6000);
        // A price for something else takes both down.
        await say('cement 400 rupaye bag');
        expect(h.views.last.lastQuote, isNull);
        expect(kind(LiveAssistKind.quote).last.changedQuote, isNull);
      });

      test('another grade shows nothing; no unit shows the prior quote alone', () async {
        steel();
        await h.active();
        await say('Fe550 TMT 65 rupaye kilo');
        expect(h.views.last.lastQuote, isNull);
        await say('Fe500 TMT 65 rupaye');
        expect(h.views.last.lastQuote?.amountPaise, 6000);
        expect(kind(LiveAssistKind.quote), isEmpty);
      });

      test('the unit said after the price: the quote on screen turns into a changed one, and stays so', () async {
        steel();
        await h.active();
        await say('Fe500 TMT 65 rupaye');
        expect(kind(LiveAssistKind.quote), isEmpty);
        await say('Fe500 TMT 65 rupaye kilo');
        expect(kind(LiveAssistKind.quote).single.changedQuote, h.views.last.lastQuote);
        await say('Fe500 TMT 65 rupaye final');
        await say('Fe500 TMT 66 rupaye kilo');
        expect(kind(LiveAssistKind.quote), hasLength(1), reason: 'already flagged');
        await say('Fe500 TMT 60 rupaye kilo');
        expect(kind(LiveAssistKind.quote).last.changedQuote, isNull, reason: 'back at the old rate');
      });

      test('speaker off and on: the new rate said again is flagged again', () async {
        steel();
        await h.active();
        await say('Fe500 TMT 65 rupaye kilo');
        h.speaker(false);
        await flush();
        expect(kind(LiveAssistKind.quote).last.changedQuote, isNull);
        h.speaker(true);
        await flush();
        await say('Fe500 TMT 65 rupaye kilo');
        expect(kind(LiveAssistKind.quote).last.changedQuote?.amountPaise, 6000);
      });

      test('a unit that differs is not compared', () async {
        steel();
        await h.active();
        await say('Fe500 TMT 650 rupaye bag');
        expect(h.views.last.lastQuote, isNull);
        expect(kind(LiveAssistKind.quote), isEmpty);
      });
    });

    test('a research need becomes one suggestion and asks in the slot', () async {
      await h.active();
      await say('Main Pune ka TMT rate check karke batata hoon');
      final s = research.single;
      expect((s.item, s.location, s.callToken, s.replay), ('TMT', 'Pune', h.brain.token, false));
      expect(s.initiator, ResearchInitiator.unknown);
      expect(s.missing, {ResearchField.grade, ResearchField.unit});
      expect(kind(LiveAssistKind.research).single.research!.id, s.id);
      await say('Main Pune ka TMT rate check karke batata hoon', gap: 1);
      await say('haan, Pune ka TMT rate check karke batata hoon');
      expect(research, hasLength(1), reason: 'once per call for the same fields');
      await say('TMT rate check mat karo');
      expect(research, hasLength(1));
    });

    test('logs nothing anyone said, no amount, no number', () async {
      tiles();
      await h.active();
      await say('vitrified tile ka rate kya hai?');
      await say('Main Pune ka TMT rate check karke batata hoon');
      h.db.db.execute('ALTER TABLE passage RENAME TO passage_gone');
      h.brain.onCommand(const PrivacyChanged());
      await say('tile ki delivery kab hogi?');
      h.db.db.execute('ALTER TABLE passage_gone RENAME TO passage');
      expect(h.brain.phase, BrainPhase.active, reason: 'a failed read never ends the call');
      for (final line in log.lines) {
        for (final secret in ['tile', 'TMT', 'Pune', '62', 'rate', first, '98123']) {
          expect(line.contains(secret), isFalse, reason: line);
        }
      }
      expect(log.lines.where((l) => l.contains('lookup unavailable')), isNotEmpty);
    });
  });

  test('a throw inside in-call assist never ends the Trust check', () async {
    late final _ThrowingSlotScheduler scheduler;
    final h = Script(scheduler: (clock) => scheduler = _ThrowingSlotScheduler(clock));
    final log = MemoryLog();
    h.brainLog = log;
    await h.init();
    addTearDown(h.close);
    final research = <ResearchSuggestion>[];
    h.brain.researchSuggestions.listen(research.add);
    await h.active();
    scheduler.armed = true;
    h.sockets.last.emitFinal('Main Pune ka TMT rate check karke batata hoon', startS: 3);
    await flush();
    await h.advance(CallBrain.assistDebounceMs);
    await flush();
    expect(h.brain.phase, BrainPhase.active, reason: 'the call is still checked');
    expect(research, hasLength(1), reason: 'the suggestion was made before the slot failed');
    final warned = log.lines.where((l) => l.contains('in-call assist unavailable')).toList();
    expect(warned.single, contains('StateError'));
    for (final secret in ['TMT', 'Pune', 'rate']) {
      expect(warned.single.contains(secret), isFalse);
    }
  });
}

/// Throws when the slot's hide timer is set, once armed.
class _ThrowingSlotScheduler extends FakeScheduler {
  _ThrowingSlotScheduler(super.clock);
  bool armed = false;

  @override
  void Function() schedule(Duration delay, void Function() callback) {
    if (armed && delay.inMilliseconds == CallBrain.assistShowMs) throw StateError('slot timer');
    return super.schedule(delay, callback);
  }
}
