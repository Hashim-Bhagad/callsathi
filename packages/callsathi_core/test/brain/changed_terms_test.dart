// "That's not what they said last time": a later date or other terms than this
// Person gave before. The traps matter most: a wrong "last time" must never
// show, so every one of them has to stay silent.
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  late Script h;
  final assists = <LiveAssist>[];
  // Wednesday 7 Jan 2026, 11:30 IST. "Last time" was Friday 2 Jan.
  final wed = DateTime.utc(2026, 1, 7, 6).millisecondsSinceEpoch;
  final friday = DateTime.utc(2026, 1, 9);
  late int live;
  var n = 0;

  setUp(() async {
    h = Script();
    await h.init();
    assists.clear();
    h.brain.assists.listen(assists.add);
    final me = h.store.people.ensureForNumber(first);
    live = h.store.calls.insertCall(personId: me, sourceKey: 'live:${n++}', e164: first, direction: CallDirection.incoming,
        startedAtMs: wed, endedAtMs: wed, durationS: 0, ingestState: IngestState.indexed);
  });
  tearDown(() => h.close());

  /// A past call: `(speaker, words)` for each line.
  int past(List<(String, String)> lines, {String number = first, String keywords = '', List<String> items = const [], String rewrite = '',
      int? atMs, bool sample = false}) {
    final db = h.db.db, person = h.store.people.ensureForNumber(number);
    final at = atMs ?? wed - 5 * 86400000;
    final call = h.store.calls.insertCall(personId: person, sourceKey: 'c:${n++}', e164: number, direction: CallDirection.incoming,
        startedAtMs: at, endedAtMs: at + 60000, durationS: 60, ingestState: IngestState.indexed);
    if (sample) db.execute('UPDATE call SET is_sample = 1 WHERE id = ?', [call]);
    for (final (i, (who, text)) in lines.indexed) {
      db.execute('INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,?,?,?,?,?)',
          [call, i, who, 4000 * (i + 1), 4000 * (i + 1) + 3000, text]);
    }
    db.execute('INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
        'VALUES (?,?,0,0,?,4000,20000,?,?,?)', [call, person, lines.length - 1, lines.map((l) => l.$2).join('\n'), rewrite, keywords]);
    final passage = db.lastInsertRowId;
    for (final i in items) {
      db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item',?,4000)", [passage, call, i]);
    }
    return call;
  }

  int promise(String what, {DateTime? due, String by = 'other', String status = 'open', double confidence = 0.9, bool review = false,
      int? rupees, String number = first, int? atMs, bool sample = false}) {
    final call = past([('other', what)], number: number, atMs: atMs, sample: sample);
    h.db.db.execute(
      'INSERT INTO promise(call_id,person_id,turn_idx,owed_by,what,amount_paise,due_at,status,confidence,needs_review,extraction_key) VALUES (?,?,0,?,?,?,?,?,?,?,?)',
      [call, h.store.calls.byId(call)!.personId, by, what, rupees == null ? null : rupees * 100, endOfIstDayMs(due ?? friday), status, confidence, review ? 1 : 0, 'p${n++}'],
    );
    return h.db.db.lastInsertRowId;
  }

  /// Lines in one string are split on " / ": the last is the one just said.
  ChangedTerm? say(String talk) {
    final lines = talk.split(' / ');
    return ChangedTerms(h.db, personId: h.store.people.byNumber(first)!.id, callId: live)
        .check(lines.last, earlier: lines.take(lines.length - 1).toList(), nowMs: wed);
  }

  group('dates', () {
    test('a later day for the same thing', () {
      promise('Deliver 20 boxes of tiles');
      for (final (line, day, later) in [
        ('Tiles Monday tak bhej dunga', 'Monday 12 Jan', 3),
        ('Tiles Monday ko aayenge, pakka', 'Monday 12 Jan', 3),
        ('Friday ko nahi ho payega, tiles Monday ko bhej dunga', 'Monday 12 Jan', 3),
        ('Friday nahi, Monday ko tiles pahunch jayenge', 'Monday 12 Jan', 3),
        ('Sorry sir, gaadi late hai. Tiles Saturday ko deliver ho jayenge', 'Saturday 10 Jan', 1),
        ('The tiles will reach you on Tuesday', 'Tuesday 13 Jan', 4),
        ('We will deliver the tiles by Monday', 'Monday 12 Jan', 3),
        ('Your tiles will be delivered on Monday', 'Monday 12 Jan', 3),
        ('टाइल सोमवार तक भेज दूंगा', 'Monday 12 Jan', 3),
        ('टाइल्स सोमवार को पहुंच जाएगा', 'Monday 12 Jan', 3),
        ('Tiles kab tak aayenge? / Monday tak pahunch jayenge', 'Monday 12 Jan', 3),
        ('Tiles ka kya hua? / Baarish hai sir / Monday tak pakka', 'Monday 12 Jan', 3),
        ('Tiles 14 tarikh ko bhej dunga', 'Wednesday 14 Jan', 5),
        ('Tiles 5 din mein mil jayega', 'Monday 12 Jan', 3),
        ('Maal Monday ko dispatch ho jayega', 'Monday 12 Jan', 3),
        ('Aapka order Monday ko deliver hoga, bhej dunga', 'Monday 12 Jan', 3),
        ('Delivery Monday ko ho jayegi', 'Monday 12 Jan', 3),
        ('20 box tiles Monday ko bhej dunga', 'Monday 12 Jan', 3),
      ]) {
        final c = say(line);
        expect((c?.kind, c?.last, c?.now, c?.daysLater), (ChangedKind.date, 'Friday 9 Jan', day, later), reason: line);
      }
      expect(say('Tiles Monday tak bhej dunga')!.about, 'Deliver 20 boxes of tiles');
    });

    test('a day that a message set is not in the call, so it is no last time', () {
      final moved = promise('Deliver 20 boxes of tiles', due: DateTime.utc(2026, 1, 12));
      void start(int id, DateTime? due) => h.db.db.execute(
        'INSERT OR REPLACE INTO promise_start(promise_id, what, due_at) VALUES (?, ?, ?)',
        [id, 'Deliver 20 boxes of tiles', due == null ? null : endOfIstDayMs(due)],
      );
      expect(say('Tiles Wednesday tak bhej dunga')?.last, 'Monday 12 Jan');
      start(moved, friday);
      expect(say('Tiles Wednesday tak bhej dunga'), isNull);
      start(moved, null);
      expect(say('Tiles Wednesday tak bhej dunga'), isNull);
      // A message changed the amount only: the call still says the day.
      start(moved, DateTime.utc(2026, 1, 12));
      expect(say('Tiles Wednesday tak bhej dunga')?.last, 'Monday 12 Jan');
      // An older copy of it does not step in with a day that no longer holds.
      start(moved, friday);
      promise('Deliver 20 boxes of tiles', atMs: wed - 9 * 86400000);
      expect(say('Tiles Wednesday tak bhej dunga'), isNull);
    });

    test('papers, money and other names for the same thing', () {
      promise('Send the quotation');
      promise('Pay the balance', rupees: 50000);
      promise('Deliver TMT steel to the Baner site');
      for (final line in [
        'Quotation Monday tak bhej dunga',
        'I will send the quotation on Monday',
        'Payment Monday tak ho jayega',
        'Baaki payment Monday ko kar dunga',
        '50000 rupaye ka payment Monday tak kar dunga',
        'Sariya Monday ko pahunch jayega',
        'सरिया सोमवार को पहुंच जाएगा',
      ]) {
        expect(say(line)?.now, 'Monday 12 Jan', reason: line);
      }
      expect(say('Sariya Monday ko pahunch jayega')!.about, startsWith('Deliver TMT'));
      expect(say('Quotation Monday tak bhej dunga')!.about, 'Send the quotation');
    });

    test('traps: the same day, earlier, a question, a request, a doubt', () {
      promise('Deliver 20 boxes of tiles');
      for (final line in [
        // Same or earlier.
        'Tiles Friday tak bhej dunga',
        'Tiles kal bhej dunga',
        'Tiles aaj hi bhej dunga',
        // Questions and requests.
        'Tiles Monday chalega?',
        'Tiles Monday tak bhej doge kya?',
        'Tiles Monday tak bhej do',
        'Tiles Monday tak bhej dena',
        'Theek hai, tiles Monday tak bhej dijiye',
        'Mujhe tiles Monday tak chahiye',
        'I need the tiles by Monday',
        'Can you send the tiles by Monday',
        'Please send the tiles by Monday',
        'Aap tiles Monday tak bhej denge',
        // Refusals, conditions, maybes.
        'Tiles Monday ko nahi bhej paunga',
        'Agar payment aaya toh tiles Monday ko bhej dunga',
        'If you pay today, the tiles will reach on Monday',
        'Shayad tiles Monday tak aa jayenge',
        'Koshish karunga tiles Monday tak bhej dunga',
        'Tiles Monday se pehle bhej dunga',
        'Tiles Monday ke baad bhej dunga',
        'Tiles next week bhej denge',
        'Tiles agle hafte bhej dunga',
        // Two days, or a range.
        'Tiles Friday ya Monday tak bhej dunga',
        'Tiles 2-3 din mein bhej dunga',
        'Tiles do teen din mein mil jayega',
        // Already done.
        'Tiles Monday ko bheja tha',
      ]) {
        expect(say(line)?.now, isNull, reason: line);
      }
    });

    test('traps: another thing, a part of it, another order', () {
      promise('Deliver 20 boxes of wall tiles');
      for (final line in [
        'Cement Monday tak bhej dunga',
        'Tiles aur cement Monday ko aayenge',
        'Floor tiles Monday ko bhej dunga',
        'Tiles ka photo Monday ko bhej dunga',
        'Tile samples Monday ko bhej dunga',
        'Tiles ka bill Monday ko bhej dunga',
        'Tiles ka rate Monday tak bata dunga',
        'Tiles ka Monday tak bata dunga',
        'Tiles ki payment Monday tak kar dunga',
        'Tiles Monday ko laga dunga',
        'Tiles Monday ko return kar denge',
        'Aadhe tiles Monday ko bhej dunga',
        'Baaki tiles Monday ko bhej dunga',
        'Agla order Monday ko bhej dunga',
        'Naye tiles Monday ko aayenge, bhej dunga',
        '50 box tiles Monday ko bhej dunga',
        'Ramesh ka maal Monday ko jayega',
        'Suresh tiles Monday ko bhej dega',
        'Order Monday ko dunga',
        // Nothing named at all.
        'Monday tak bhej dunga',
        'Main Monday tak bahar hoon',
        'Tiles ka kya hua? / Main Monday tak bahar hoon',
        'Tiles ka kya hua? / Monday ko call karunga',
        'Tiles ka kya hua? / Offer Monday tak hai',
        'Tiles ka kya hua? / Cement bhi chahiye tha / Monday tak bhej dunga',
        'Photo kab bhejoge? / Monday tak bhej dunga',
        'Monday is a holiday, will not open',
        'Friday ko chhutti hai',
      ]) {
        expect(say(line)?.now, isNull, reason: line);
      }
    });

    test('only an open, firm Promise of theirs, from a real past call', () {
      void silent(String why) {
        expect(say('Tiles Monday tak bhej dunga'), isNull, reason: why);
        h.db.db.execute('DELETE FROM promise');
      }

      promise('Deliver tiles', status: 'done');
      silent('done');
      promise('Deliver tiles', status: 'cancelled');
      silent('cancelled');
      promise('Deliver tiles', review: true);
      silent('waiting for review');
      promise('Deliver tiles', confidence: 0.4);
      silent('not sure');
      promise('Deliver tiles', by: 'user');
      silent('the User owes it');
      promise('Deliver tiles', number: second);
      silent('someone else');
      promise('Deliver tiles', sample: true);
      silent('Sample Memory');
      promise('Deliver tiles', due: DateTime.utc(2025, 12, 1));
      silent('long past: probably another order');
    });

    test('two that fit equally well: silence. The same one said again: the later call', () {
      promise('Deliver wall tiles');
      promise('Deliver floor tiles');
      expect(say('Tiles Monday tak bhej dunga'), isNull);
      expect(say('Maal Monday tak bhej dunga'), isNull);
      expect(say('Floor tiles Monday tak bhej dunga')?.about, 'Deliver floor tiles');
      promise('Deliver floor tiles', due: DateTime.utc(2026, 1, 12), atMs: wed - 86400000);
      expect(say('Floor tiles Monday tak bhej dunga'), isNull, reason: 'already moved to Monday');
      expect(say('Floor tiles Tuesday tak bhej dunga')?.last, 'Monday 12 Jan');
    });
  });

  group('GST, freight, advance and credit', () {
    void tmt(String line, {String by = 'other', String rewrite = '', List<String> items = const ['TMT steel'], int? atMs}) =>
        past([('user', 'TMT ka rate kya hai'), (by, line)], keywords: 'tmt steel rate', items: items, rewrite: rewrite, atMs: atMs);

    test('included or extra, either way', () {
      tmt('TMT 62 rupaye kilo, GST included hai aur freight free hai');
      for (final (line, last, now) in [
        ('TMT 65 rupaye kilo, GST extra', 'GST included', 'GST extra'),
        ('TMT ka rate 65 hai / GST alag se lagega', 'GST included', 'GST extra'),
        ('TMT 65 plus GST', 'GST included', 'GST extra'),
        ('Sariya 65, GST not included', 'GST included', 'GST extra'),
        ('TMT 65, GST included hai lekin freight extra lagega', 'freight included', 'freight extra'),
        ('TMT 65 / transport alag se dena padega', 'freight included', 'freight extra'),
        ('TMT 65 / भाड़ा अलग से लगेगा', 'freight included', 'freight extra'),
        ('TMT 65 / delivery charges extra', 'freight included', 'freight extra'),
      ]) {
        final c = say(line);
        expect((c?.last, c?.now), (last, now), reason: line);
      }
    });

    test('English negation leaves GST or freight out of the price', () {
      for (final (line, kind, label) in [
        ("That price doesn't include GST", ChangedKind.gst, 'GST extra'),
        ('GST won’t be included', ChangedKind.gst, 'GST extra'),
        ("GST wasn't included", ChangedKind.gst, 'GST extra'),
        ('GST was not included', ChangedKind.gst, 'GST extra'),
        ('GST has not been included', ChangedKind.gst, 'GST extra'),
        ("We don't include freight", ChangedKind.freight, 'freight extra'),
        ('Freight is not included', ChangedKind.freight, 'freight extra'),
        ("Delivery charges aren't included", ChangedKind.freight, 'freight extra'),
      ]) {
        expect(ChangedTerms.termsIn(line)[kind], label, reason: line);
      }
      expect(ChangedTerms.termsIn('GST is included'), {ChangedKind.gst: 'GST included'});
      expect(ChangedTerms.termsIn("GST isn't included last time"), isEmpty);
      expect(ChangedTerms.termsIn("GST isn't always included"), isEmpty);
      expect(ChangedTerms.termsIn("We don't include the GST number on the bill"), isEmpty);
      expect(ChangedTerms.termsIn("GST isn't included?"), isEmpty);
    });

    test('advance and credit days', () {
      tmt('TMT ke liye 30% advance dena hoga, 30 din ka credit milega');
      expect((say('TMT ke liye 50% advance lagega')?.last, say('TMT ke liye 50% advance lagega')?.now), ('30% advance', '50% advance'));
      expect(say('TMT 65 / advance 50 percent chahiye')?.now, '50% advance');
      expect(say('TMT 65 / 15 din ka credit milega')?.now, '15 days credit');
      for (final line in [
        'TMT ke liye 30% advance lagega',
        'TMT 65 / 30 se 40 percent advance',
        'TMT 65 / 50% advance chalega?',
        'TMT 65 / agar 50% advance doge toh rate kam',
        'TMT 65 / 5% discount milega',
        'TMT 65 / 18% GST lagega',
        'Cement 380 / 50% advance lagega',
        'TMT 65 / pehle 50% advance tha',
      ]) {
        expect(say(line), isNull, reason: line);
      }
    });

    test('a percent or a day count of something else is not the advance or the credit', () {
      for (final line in [
        'Advance payment pe 2 percent discount milega',
        'Advance dene par 5% discount',
        '2% discount on advance payment',
        '2% advance payment discount',
        '5 percent TDS advance pe katega',
        'Advance pe 18 percent GST lagega',
        'Advance payment karoge toh 2 percent kam',
        'एडवांस पर 2 प्रतिशत छूट मिलेगी',
        '2 percent interest on advance',
        'Delivery 3 din mein credit pe',
        'Credit note 15 days mein milega',
        '15 days credit note',
        'Paise 2 din mein credit ho jayenge',
        'It will be credited, credit in 3 days',
        'Credit card se 3 din mein payment',
        '3 दिन में क्रेडिट होगा',
      ]) {
        expect(ChangedTerms.termsIn(line), isEmpty, reason: line);
      }
      for (final (line, percent) in [
        ('30% advance dena hoga', 30),
        ('Advance 50 percent chahiye', 50),
        ('The advance will be 30 percent', 30),
        ('30 percent payment advance mein', 30),
        ('Advance mein 40 percent dena hoga', 40),
        ('Aapko 25 percent advance dena padega', 25),
        ('We need an advance of 30%', 30),
        ('30 percent of the total in advance', 30),
        ('30% advance pe kaam shuru karenge', 30),
        ('एडवांस 30 प्रतिशत देना होगा', 30),
        ('50 परसेंट एडवांस लगेगा', 50),
        ('100% advance', 100),
        ('30% advance GST extra', 30),
      ]) {
        expect(ChangedTerms.termsIn(line)[ChangedKind.advance], '$percent% advance', reason: line);
      }
      for (final (line, days) in [
        ('30 din ka credit milega', 30),
        ('15 days credit', 15),
        ('Credit 45 days ka hai', 45),
        ('Credit period is 30 days', 30),
        ('30 days of credit', 30),
        ('Udhaar milega 15 din ka', 15),
        ('30 din tak udhaar de denge', 30),
        ('30 days interest free credit', 30),
        ('Payment terms 30 days credit', 30),
        ('30 दिन का उधार मिलेगा', 30),
        ('उधार 20 दिन का', 20),
        ('21 din ka credit hoga', 21),
      ]) {
        expect(ChangedTerms.termsIn(line)[ChangedKind.credit], '$days days credit', reason: line);
      }
    });

    test('traps: the same terms, other things that sound like them', () {
      tmt('TMT 62 rupaye kilo, GST included hai aur freight free hai');
      for (final line in [
        'TMT 65, GST included hai',
        'TMT 65 / freight free hai',
        'TMT 65 / GST extra hai kya?',
        'TMT 65 / GST alag nahi hai',
        'TMT 65 / GST number alag hai',
        'TMT 65 / GST bill alag se bhejunga',
        'TMT 65 / transport mein extra time lagega',
        'TMT 65 / transport wala alag hai',
        'TMT 65 / maal alag transport se bhejenge',
        'TMT 65 / 5 ton se zyada pe freight extra',
        'TMT 65 / agar Pune ke bahar hai toh freight extra',
        'TMT 65 / unka GST extra hai',
        'TMT 65 / pehle GST extra tha',
        'TMT 65 / delivery alag se hogi',
        'Cement 380 rupaye bag, GST extra',
        'TMT 65 / cement ka rate 380 / GST extra',
        'GST extra',
        'Extra box bhej dunga, tax bhar diya',
      ]) {
        expect(say(line), isNull, reason: line);
      }
    });

    test('never the User\'s own words, a mixed passage, a contradiction or old terms', () {
      void silent(String why) {
        expect(say('TMT 65 rupaye kilo, GST extra'), isNull, reason: why);
        h.db.db.execute('DELETE FROM passage');
      }

      tmt('TMT 62, GST included hai na', by: 'user');
      silent('the User said it');
      tmt('GST included hai', items: ['TMT steel', 'cement']);
      silent('which of the two?');
      tmt('GST included hai', rewrite: 'The GST is extra on TMT steel.');
      silent('the English says otherwise');
      tmt('GST included hai', atMs: wed - 200 * 86400000);
      silent('too old');
      tmt('GST included hai', atMs: wed - 9 * 86400000);
      tmt('GST extra hai', atMs: wed - 2 * 86400000);
      silent('it already changed in the last call');
    });
  });

  // Written after the rules, to find what they miss: one supplier with three
  // open Promises and one past quote.
  test('a mixed bag of lines', () {
    promise('Deliver 200 bags of cement to the site');
    promise('Send the drawings');
    promise('Complete the wiring work');
    past([('other', 'Cement 380 rupaye bag, GST extra, freight included')], keywords: 'cement rate', items: ['cement']);
    for (final line in [
        'Cement ab Monday ko hi aa payega',
        'Sir cement ki gaadi Monday ko niklegi',
        'Drawings Monday ko mail kar dunga',
        'Drawing Saturday tak ready ho jayegi',
        'Wiring ka kaam Tuesday tak complete ho jayega',
        'Cement Monday subah tak pahuncha denge',
        'The drawings will be ready by Monday',
        "We'll have the cement delivered on Tuesday",
        'I can only deliver the cement on Monday',
        'So the cement will come on Monday instead of Friday',
        'Cement Friday ko possible nahi hai, Monday ko bhej denge',
        'Cement 385, GST included hai',
        'Cement 385 / GST ke saath',
        'Cement 385 / freight aapka alag lagega',
        'सीमेंट सोमवार को भेज देंगे',
        'ड्रॉइंग सोमवार तक भेज दूंगा',
        'Friday ki jagah Monday ko cement aayega',
        'Wiring Monday tak ho jayegi',
        'Cement kab aayega? / It will come on Monday',
        'Cement kab aayega? / Monday ko aa jayega sir',
        'Cement kab aayega? / Monday tak ho jayega',
        'Cement kab aayega? / By Monday',
        'Aapka cement Monday ko pahunch jayega sir',
        'Saara cement Monday subah tak deliver kar denge',
        'All your cement will be delivered by Monday evening',
        'Drawings ready ho jayengi Monday tak',
        'Cement kab aayega? / Drawings Monday ko de dunga aur cement ka pata nahi, Friday',
        'Drawings kab milenge? / Monday tak mil jayenge',
        'Wiring kab hogi? / Monday tak ho jayegi',
    ]) {
      expect(say(line), isNotNull, reason: line);
    }
    for (final line in [
        'Cement ka naya rate Monday se lagega',
        'Cement Monday tak khatam ho jayega',
        'Cement ki price Monday ko badh jayegi',
        'Main cement ka Monday ko dekhta hoon',
        'Drawings Monday ko dekh lunga',
        'Drawings Monday ko approve ho jayengi',
        'Drawings Monday ko change kar denge',
        'Wiring wala Monday ko aayega',
        'Electrician Monday ko aayega',
        'Monday ko site pe milte hain',
        'Site pe Monday ko pahunch jaunga',
        'Main Monday ko site pe pahunch jaunga',
        'Drawings ka kya hua? / Main Monday ko site pe aaunga',
        'Cement kab aayega? / Main Monday ko aa jaunga',
        'Cement kab aayega? / Humara aadmi Monday ko aayega',
        'Cement kab aayega? / Woh Monday ko aayega',
        'Cement kab aayega? / Owner Monday ko aayenge',
        'Cement kab aayega? / Monday ko pata chalega',
        'Cement kab aayega? / Monday ko bata paunga',
        'Cement kab aayega? / Monday tak ruko',
        'Cement kab aayega? / Monday tak wait karna padega',
        'Cement kab aayega? / Payment Monday ko karna',
        'Cement kab aayega? / Aap Monday ko aa jao',
        'Cement kab aayega? / Shop Monday ko band rahega',
        'Cement kab aayega? / Shop Monday ko khulegi',
        'Cement kab aayega? / Factory Monday tak band hai',
        'Cement kab aayega? / Factory Monday ko khulegi',
        'Cement 385 / GST extra',
        'Cement 385 / freight included',
        'Cement 385 / tax ke saath bill milega',
        'Cement 385 / extra bag free milega',
        'Cement 385 / transport ke saath labour bhi chahiye',
        'Cement 385 / GST ke saath mein dikkat hai',
        'Cement 385 / delivery ke saath bill bhej dunga',
        'Doosre ka rate GST included hai',
        'Cement 385 / bina GST ke 380',
        'Cement 385 / with GST kitna',
        'Cement ke 100 bag Monday ko, 100 Friday ko bhejunga',
        'Cement ki doosri gaadi Monday ko aayegi',
        'Next cement Monday ko bhejunga',
        'Safed cement Monday ko aayega',
        'Cement sirf Monday ko bhej sakte hain agar advance mila',
        'Tell him the cement will come Monday',
        'He said the cement will come on Monday',
        'Cement Monday ko aayega bola tha maine',
        'Maine Monday bola cement ke liye',
        'I will pay for the cement on Monday',
        'Cement ka payment Monday ko dunga',
        'I will be out of town till Monday',
        'Send the drawings by Monday',
        'Drawings Monday tak mil jaye toh accha',
        'Drawings mujhe Monday tak mil jani chahiye',
        'Drawings Monday tak mil jayenge na',
        'Revised drawings Monday ko bhej dunga',
        'Drawings ka soft copy Monday ko bhej dunga',
        'Cement Monday ko utha lena',
        'Cement Monday ko le jana',
        'Cement Monday ko pick up kar lunga',
        'Cement Monday se dalna shuru karenge',
        'Cement Monday ko use karenge',
        'Slab Monday ko dalega, cement ready rakhna',
        'Cement Monday ko mangwa lenge',
        'Cement Monday ko mangwaunga',
        'Cement ka order Monday ko confirm kar dunga',
        'Cement ka hisaab Monday ko kar denge',
        'Cement test Monday ko karenge',
        'Drawings pe meeting Monday ko karenge',
        'Drawings Monday ko print karwa dunga',
        'Drawings Monday ko client ko dikha dunga',
        'Drawings Monday ko submit karenge',
        'Wiring Monday ko start karenge',
        'Wiring Monday se shuru ho jayegi',
        'Wiring ka saaman Monday ko aayega',
        'Wiring ka material Monday ko pahunchega',
        'Cement ki quality Monday ko check hogi',
        'Cement Monday ko sasta ho jayega',
        'Cement Monday ko mehenga ho jayega',
        'Cement Monday tak rakh dunga',
        'Cement Monday tak rok ke rakhunga',
        'Cement kab aayega? / Labour Monday ko aayegi',
        'Cement kab aayega? / Beta Monday ko aayega',
        'Cement kab aayega? / Main Monday ko free ho jaunga',
        'Cement kab aayega? / Monday ko shaadi hai',
        'Cement kab aayega? / Monday ko dekhte hain',
        'Cement kab aayega? / Bank Monday ko khulega, tab paisa dunga',
        'Cement kab aayega? / Monday ko milte hain',
        'Cement kab aayega? / Hum Monday ko milenge',
        'Cement kab aayega? / Main Monday ko milunga',
        'Cement kab aayega? / Monday ko mil jayenge hum log',
        'Cement kab aayega? / I will come on Monday',
        'Cement kab aayega? / I will be back on Monday',
        'Cement kab aayega? / Will see on Monday',
        'Cement kab aayega? / We are closed till Monday',
        'Cement kab aayega? / Let me check and tell you by Monday',
        'Cement kab aayega? / I will confirm by Monday',
        'Cement kab aayega? / Mera bhai Monday ko aayega',
        'Cement kab aayega? / Doctor Monday ko aayenge',
        'Cement kab aayega? / Mehmaan Monday ko aa rahe hain',
        'Cement kab aayega? / Results Monday tak aayenge',
        'Cement kab aayega? / Cheque Monday ko clear ho jayega',
        'Cement kab aayega? / Aapka paisa Monday ko mil jayega',
        'Cement kab aayega? / Report Monday tak aa jayegi',
        'Cement kab aayega? / Permission Monday tak mil jayegi',
        'Cement kab aayega? / Mausam Monday tak theek ho jayega',
        'Cement kab aayega? / Machine Monday tak ready ho jayegi',
        'Cement kab aayega? / Phone Monday ko aayega',
        'Cement kab aayega? / Boss se baat ho jayegi Monday tak',
        'Cement kab aayega? / Naya stock Monday ko aayega',
        'Cement ki light quality Monday ko aayegi',
        'Drawings Monday ko upload nahi ho payegi',
        'Drawings ka hard copy Monday ko milega',
        'Drawings 2D Monday ko milegi',
        'Drawings ke changes Monday tak ho jayenge',
        'Drawings ka first draft Monday ko bhej dunga',
        'Wiring check Monday ko hoga',
        'Wiring ka estimate Monday ko dunga',
        'Wiring ka bill Monday tak bhej dunga',
        'Wiring second floor ki Monday tak ho jayegi',
        'Cement 53 grade Monday ko aayega to batana',
        'Cement truck se Monday ko utar denge',
        'Cement godown mein Monday ko shift karenge',
        'Cement 100 bag Monday ko pahunch jayega',
        'Cement ka advance Monday tak dena',
        'Cement ke paise Monday ko de dunga',
        'Cement kab aayega? / Monday ko bhej sakta hoon kya',
        'Cement kab aayega? / Monday, pakka?',
        'Cement kab aayega? / Nahi nahi, Monday tak chahiye',
        'Cement kab aayega? / Itna late? Monday tak bhejo',
        'Cement kab aayega? / Not Monday, please',
        "Cement kab aayega? / Monday won't work",
        'Cement kab aayega? / Monday was fine',
        'Cement Monday ko aane wala hai kya',
        'Cement kab aayega? / Mil jayega Monday ko shop pe',
        'Cement kab aayega? / Aa jao Monday ko',
        'Cement kab aayega? / Mil lete hain Monday ko',
        'Cement kab aayega? / Main aa jaunga Monday tak',
        'Cement kab aayega? / Main Monday ko aa kar deta hoon',
        'Cement kab aayega? / Hum aa rahe hain Monday ko',
        'Cement kab aayega? / Aapko time Monday ko mil jayega',
        'Cement kab aayega? / Jawab Monday ko mil jayega',
        'Cement kab aayega? / Yahan Monday ko sab band rahega',
        'Cement kab aayega? / We will be available Monday',
        'Cement kab aayega? / Monday I will be there',
        'Cement kab aayega? / Monday ko main hoon yahan',
        'Cement kab aayega? / Monday ko sab theek ho jayega',
        'Cement kab aayega? / Monday tak sab de dena',
        'Cement kab aayega? / Monday ko paisa de dunga',
        'Bricks ka rate? / Woh Monday ko de dunga',
        'Wiring kab hogi? / Bricks bhi chahiye / Monday ko aa jayega',
        'Payment kab milega? / Monday tak kar dunga',
        'Payment Monday tak ho jayega',
        'Haan Monday',
        'Monday tak ho jayega',
    ]) {
      expect(say(line)?.now, isNull, reason: line);
    }
  });

  group('quantities', () {
    test('fewer, and only when that is all of it', () {
      promise('Deliver 20 boxes of tiles');
      final c = say('Tiles sirf 15 box hi bhej paunga');
      expect((c?.kind, c?.last, c?.now), (ChangedKind.quantity, '20 boxes', '15 boxes'));
      for (final line in [
        'Tiles 15 box bhej dunga',
        'Tiles sirf 20 box bhej paunga',
        'Tiles sirf 25 box bhej paunga',
        'Aaj sirf 15 box tiles bhej paunga',
        'Tiles sirf 15 box bhejunga, baaki kal',
        'Cement sirf 15 bag bhej paunga',
        'Tiles sirf 15 kilo bhej paunga',
        'Tiles sirf 15 box bhej doge?',
      ]) {
        expect(say(line), isNull, reason: line);
      }
    });
  });

  group('on the call', () {
    var at = 0.0;
    Future<void> hear(String text, {bool settle = true}) async {
      at += 3;
      h.sockets.last.emitFinal(text, startS: at);
      await flush();
      if (settle) await h.advance(CallBrain.assistDebounceMs);
    }

    List<AssistAnswer> tips() => [for (final a in assists) if (a.kind == LiveAssistKind.tip) a.answer!];

    test('first in the slot, once for each day, with the call to open', () async {
      final friday = resolveDuePhrase('friday', h.now)!;
      promise('Deliver tiles', due: friday, atMs: h.now - 3 * 86400000);
      final past = h.db.db.select('SELECT call_id FROM promise').single['call_id'];
      final next = resolveDuePhrase('friday', endOfIstDayMs(friday))!;
      await h.active();
      final days = next.difference(friday).inDays + 1;
      final said = 'Tiles ${days + friday.difference(istDate(h.now)).inDays - 1} din mein mil jayega';
      // The next line comes before the first has settled.
      await hear(said, settle: false);
      await hear('theek hai');
      final t = tips().single;
      expect(t.source, AssistSource.changed);
      expect(t.text, startsWith('Last time: Friday '));
      expect(t.detail, matches(RegExp(r'^Now: Friday \d+ \w+\. 7 days later\.$')));
      expect(t.callId, past);
      expect(t.label, matches(RegExp(r'^Their call · \d+ \w+ · Deliver tiles$')));
      expect(t.spoken, isNull, reason: 'who said it is not certain');
      expect(LiveAssist.fromJson(assists.last.toJson())!.answer!.label, t.label, reason: 'crosses the isolate');
      await hear('haan ji, $said');
      expect(tips(), hasLength(1), reason: 'said once');
      expect(h.llm.requests, isEmpty, reason: 'no model call');
    });

    test('the past call erased mid-call: nothing to compare with', () async {
      promise('Deliver tiles', due: resolveDuePhrase('friday', h.now), atMs: h.now - 3 * 86400000);
      await h.active();
      await hear('Tiles ka kya hua');
      h.db.db.execute('DELETE FROM promise');
      h.brain.onCommand(const PrivacyChanged());
      await flush();
      await hear('Tiles 12 din mein mil jayega');
      expect(tips(), isEmpty);
    });
  });

  test('who said it: theirs is spoken, the User\'s own is never a change', () {
    promise('Deliver tiles');
    final me = h.store.people.byNumber(first)!.id;
    AssistAnswer? tip(LiveSpeaker who) => (InCallTips(h.db, personId: me, callId: live)..hear('Tiles Monday tak bhej dunga', who: who))
        .next('Tiles Monday tak bhej dunga', nowMs: wed, slotEmpty: true, who: who);
    expect(tip(LiveSpeaker.them)!.spoken, 'Last time they said Friday 9 Jan. Now Monday 12 Jan.');
    expect((tip(LiveSpeaker.unsure)!.source, tip(LiveSpeaker.unsure)!.spoken), (AssistSource.changed, null));
    expect(tip(LiveSpeaker.user)?.source, isNot(AssistSource.changed));
  });
}
