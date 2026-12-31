// "Last time: ₹62 per sq ft" during a live call: what this Person last quoted
// for the same thing (words only, on the phone only).
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/retrieval/quote_matcher.dart' show refusesOffer;
import 'package:test/test.dart';

import 'script.dart';

/// An amount as the digest stores it: raw text, rupees, and its turn.
typedef Amount=(String,num,int);

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  var calls=0;
  /// One past Passage with its digest rows. [turns] are "user: ..." or
  /// "other: ...". Returns the Call id.
  int past(List<String> turns,{String rewrite='',String keywords='',List<String> items=const [],
      required List<Amount> amounts,String number=first,int daysAgo=30,MemoryStore? store,int? inCall,int atMs=0}) {
    final s=store??h.store;
    final db=s.m.db;
    final call=inCall??s.calls.insertCall(personId:s.people.ensureForNumber(number),sourceKey:'past:${calls++}',e164:number,
        direction:CallDirection.incoming,startedAtMs:h.now-daysAgo*86400000,endedAtMs:h.now-daysAgo*86400000+60000,
        durationS:60,ingestState:IngestState.indexed);
    final from=db.select('SELECT count(*) AS n FROM turn WHERE call_id=?',[call]).single['n'] as int;
    final words=[for(final t in turns) t.substring(t.indexOf(': ')+2)];
    for(final (i,t) in turns.indexed) {
      db.execute('INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,?,?,?,?,?)',
          [call,from+i,t.split(':').first,atMs+i*2000,atMs+i*2000+1500,words[i]]);
    }
    db.execute('INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
        'VALUES (?,?,?,?,?,?,?,?,?,?)',[call,s.calls.byId(call)!.personId,from,from,from+turns.length-1,atMs,atMs+9000,
        words.join('\n'),rewrite,keywords]);
    final passage=db.lastInsertRowId;
    void entity(String kind,String raw,num? value,int turn)=>db.execute(
        'INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit,t_ms) VALUES (?,?,?,?,?,?,?,?)',
        [passage,call,from+turn,kind,raw,value,value==null ? null : 'paise',atMs+turn*2000]);
    for(final item in items) {
      entity('item',item,null,0);
    }
    for(final (raw,rupees,turn) in amounts) {
      entity('amount',raw,(rupees*100).round(),turn);
    }
    return call;
  }

  int tiles({int rupees=62,int daysAgo=30,String number=first,MemoryStore? store})=>past(
      ['user: Vitrified tile ka kya rate hai?','other: $rupees rupaye square foot padega'],
      rewrite:'The User asks for the rate of vitrified tiles. Ramesh quotes ₹$rupees per sq ft.',
      keywords:'tiles vitrified rate quote supplier',items:['Vitrified tile'],
      amounts:[('$rupees rupaye',rupees,1)],daysAgo:daysAgo,number:number,store:store);

  var at=0.0;
  Future<LastQuote?> say(String text,{double gap=3}) async {
    at+=gap;
    h.sockets.last.emitFinal(text,startS:at);
    await flush();
    return h.views.last.lastQuote;
  }
  Future<LastQuote?> hear(String text) async {
    await h.active();
    return say(text);
  }

  group('shows the last price', () {
    test('with its unit, day, moment and English line',() async {
      final call=tiles();
      final q=(await hear('tile ka rate 68 rupaye square foot'))!;
      expect(q.amountPaise,6200);
      expect(q.unit,'sq ft');
      expect(q.same,isFalse);
      expect(q.callId,call);
      expect(q.calledAtMs,h.store.calls.byId(call)!.startedAt);
      expect(q.atMs,2000);
      expect(q.line,'Ramesh quotes ₹62 per sq ft.');
      expect(LiveCallView.fromJson(h.views.last.toJson()).lastQuote,q,reason:'DTO round trip');
      await h.advance(200);
      expect(h.overlay.updates.last.lastQuote,q);
    });

    test('marks the same price',() async {
      tiles();
      expect((await hear('tile 62 rupaye square foot'))!.same,isTrue);
      expect((await say('nahi, tile 64 rupaye square foot'))!.same,isFalse);
    });

    test('when the item was named up to 30 s earlier, not longer ago',() async {
      tiles();
      await hear('vitrified tile ka rate batao');
      await say('haan ji, ek minute');
      expect((await say('68 rupaye lagega'))!.amountPaise,6200);
      expect(await say('69 rupaye lagega',gap:40),isNull);
    });

    test('from the most recent call among equal matches',() async {
      tiles(rupees:55,daysAgo:90);
      tiles(rupees:62,daysAgo:20);
      tiles(rupees:58,daysAgo:60);
      expect((await hear('tile 68 rupaye'))!.amountPaise,6200);
    });

    test('against the last price said, also when its digits end an earlier one',() async {
      past(['other: sariya 62 rupaye kilo'],rewrite:'Steel rod is ₹62 per kg.',keywords:'sariya steel',items:['sariya'],amounts:[('62 rupaye',62,0)]);
      expect((await hear('Sariya 162 rupaye kilo tha, ab 62 rupaye kilo'))!.same,isTrue);
      expect(h.views.last.lastQuote?.unit,'kg');
      expect((await say('सरिया 162 रुपये किलो था, अब 62 रुपये किलो'))?.same,isTrue);
      expect((await say('sariya 62 rupaye kilo, pehle 162 rupaye kilo'))?.amountPaise,6200);
      expect((await say('sariya 65 rupaye kilo'))!.same,isFalse);
    });

    test('from a past line where one price ends another',() async {
      past(['other: sariya 162 rupaye kilo tha, ab 62 rupaye kilo'],keywords:'sariya',items:['sariya'],amounts:[('62 rupaye',62,0)]);
      past(['other: cement ₹62.50 bag tha, ab ₹62 kilo'],keywords:'cement',items:['cement'],amounts:[('₹62',62,0)]);
      final q=(await hear('sariya 65 rupaye kilo'))!;
      expect((q.amountPaise,q.unit),(6200,'kg'));
      expect((await say('cement 65 rupaye kilo'))?.unit,'kg');
    });

    test('in romanised Hindi, Devanagari and English, also across scripts',() async {
      past(['user: सरिया का क्या भाव है?','other: 60 रुपये किलो'],rewrite:'The User asks for the steel rod price. The supplier says ₹60 per kg.',
          keywords:'sariya steel rod bhav price',items:['सरिया'],amounts:[('60 रुपये',60,1)]);
      final dev=(await hear('सरिया का भाव 65 रुपये किलो है'))!;
      expect((dev.amountPaise,dev.unit),(6000,'kg'));
      expect((await say('सरिया ६५ रुपये किलो'))?.amountPaise,6000,reason:'Devanagari digits');
      expect((await say('sariya 65 rupaye kilo'))?.amountPaise,6000,reason:'romanised, through the keywords');
      expect((await say('The steel rod price is ₹65 per kg'))?.amountPaise,6000,reason:'English synonym');
      expect((await say('cement ka bhav 65 rupaye kilo')),isNull);
    });

    test('for a live Devanagari word when Memory has only the romanised one',() async {
      tiles();
      expect((await hear('टाइल का रेट 68 रुपये स्क्वायर फुट'))?.amountPaise,6200);
    });

    test('through two weaker shared words when no item or keyword names it',() async {
      past(['other: polish ka kaam 900 rupaye'],rewrite:'The marble polish work is ₹900.',amounts:[('900 rupaye',900,0)]);
      expect(await hear('marble 950 rupaye'),isNull);
      expect((await say('marble polish 950 rupaye'))?.amountPaise,90000);
    });

    test('when the past amount was stored twice',() async {
      past(['other: tile 62 rupaye square foot'],keywords:'tiles',items:['tile'],amounts:[('62 rupaye',62,0),('62 rupaye',62,0)]);
      final q=(await hear('tile 68 rupaye square foot'))!;
      expect((q.amountPaise,q.unit),(6200,'sq ft'));
    });

    test('when another past amount is in words that cannot be read',() async {
      past(['other: सरिया का भाव पन्नास रुपये किलो'],keywords:'sariya',items:['सरिया'],amounts:[('पन्नास रुपये',50,0)]);
      tiles();
      expect((await hear('tile 68 rupaye square foot'))?.amountPaise,6200);
    });

    test('leaves the unit out when the two texts disagree',() async {
      past(['other: tile 62 rupaye foot'],rewrite:'Tiles are ₹62 per sq ft.',keywords:'tiles',items:['tile'],amounts:[('62 rupaye',62,0)]);
      final q=(await hear('tile 68 rupaye'))!;
      expect(q.unit,isNull);
    });

    test('a total for the same number of boxes',() async {
      past(['user: 20 box tile ka rate batao','other: 20 box ka barah hazaar hoga'],rewrite:'Ramesh quotes ₹12,000 for 20 boxes of tiles.',
          keywords:'tiles',items:['tile'],amounts:[('barah hazaar',12000,1)]);
      final q=(await hear('20 box tile ka 12500 rupaye'))!;
      expect((q.amountPaise,q.unit),(1200000,null));
      expect(await say('50 box tile ka 28000 rupaye'),isNull);
      expect(await say('tile 650 rupaye box'),isNull,reason:'a rate is not a total');
    });
  });

  group('shows nothing', () {
    test('without a price, or for another item',() async {
      tiles();
      expect(await hear('tile kab aayega'),isNull);
      expect(await say('cement 68 rupaye'),isNull);
      expect(await say('tile dikhao. Cement ka kya rate hai?'),isNull);
      expect(await say('68 rupaye'),isNull,reason:'the nearest topic is cement');
    });

    test('for another kind of the same thing',() async {
      past(['other: floor tile 62 rupaye'],rewrite:'Floor tiles are ₹62.',keywords:'floor tiles',items:['floor tile'],amounts:[('62 rupaye',62,0)]);
      expect(await hear('wall tile 68 rupaye'),isNull);
      expect((await say('floor tile 68 rupaye'))?.amountPaise,6200);
    });

    test('for another thing in the same room, when only a keyword is shared',() async {
      past(['user: 42000 mein karo toh final'],rewrite:'The User offers ₹42,000 as final.',keywords:'quote bathroom contractor',
          amounts:[('42000',42000,0)]);
      expect(await hear('bathroom tile 40000 rupaye'),isNull);
      expect((await say('bathroom ka kaam 45000 rupaye mein hoga'))?.amountPaise,4200000);
    });

    test('when the units differ',() async {
      tiles();
      expect(await hear('tile 68 rupaye box'),isNull);
      expect(await say('tile 680 rupaye per piece'),isNull);
    });

    test('for a balance, advance or payment, live or past',() async {
      tiles();
      for(final text in ['tile ka 70 rupaye baaki hai','tile ke 60 rupaye advance bhej do','tile ka payment 65 rupaye kar diya',
          'टाइल के 65 रुपये बाकी हैं','the balance for tiles is ₹65','tile ke 65 rupaye bhej diye','tile pe 5 rupaye kam karo']) {
        expect(h.sockets.isEmpty ? await hear(text) : await say(text),isNull,reason:text);
      }
      await say('kitna balance hai?');
      expect(await say('60 rupaye'),isNull);
    });

    test('for a past balance on the same item',() async {
      past(['other: tile ka 12000 baaki hai'],rewrite:'Ramesh says ₹12,000 is the balance for the tiles.',
          keywords:'tiles balance',items:['tile'],amounts:[('12000',12000,0)]);
      expect(await hear('tile 12500 rupaye'),isNull);
    });

    test('for a past balance stored twice',() async {
      past(['other: tile ka 5000 rupaye baaki hai'],keywords:'tiles',items:['tile'],amounts:[('5000 rupaye',5000,0),('5000',5000,0)]);
      expect(await hear('tile 4000 rupaye'),isNull);
    });

    test('a payment in the same passage does not hide the price',() async {
      past(['other: tile 62 rupaye square foot','user: theek hai, 5000 advance bhejta hoon'],
          rewrite:'Tiles are ₹62 per sq ft. The User will send ₹5,000 advance.',keywords:'tiles advance',items:['tile'],
          amounts:[('62 rupaye',62,0),('5000',5000,1)]);
      expect((await hear('tile 68 rupaye square foot'))?.amountPaise,6200);
      expect((await say('tile ka advance 5000 rupaye'))?.amountPaise,6200,reason:'not a price: the quote on screen stands');
    });

    test('for a delivery charge against the item price',() async {
      past(['other: tile 62 rupaye, delivery Monday ko'],rewrite:'Tiles are ₹62. Tile delivery is on Monday.',
          keywords:'tiles delivery',items:['tile'],amounts:[('62 rupaye',62,0)]);
      expect(await hear('tile ki delivery 70 rupaye'),isNull);
      expect((await say('tile 70 rupaye'))?.amountPaise,6200);
    });

    test('for a rate against a total, when no unit says which is which',() async {
      past(['other: tile 62 rupaye'],rewrite:'Tiles are ₹62.',keywords:'tiles',items:['tile'],amounts:[('62 rupaye',62,0)]);
      expect(await hear('tile 12000 rupaye'),isNull);
      expect((await say('tile 70 rupaye'))?.amountPaise,6200);
    });

    test('for another Person, and for the current call itself',() async {
      tiles(number:second);
      await h.active();
      past(['other: tile 62 rupaye'],keywords:'tiles',items:['tile'],rewrite:'Tiles are ₹62.',amounts:[('62 rupaye',62,0)],
          inCall:h.brain.liveCallFor(h.brain.token!)!.callId);
      expect(await say('tile 68 rupaye'),isNull);
    });

    test('when a passage has two prices for the item, rather than an older one',() async {
      tiles(rupees:55,daysAgo:90);
      past(['other: tile 62 rupaye, achha wala tile 66 rupaye'],rewrite:'Tiles are ₹62, and the better tiles are ₹66.',
          keywords:'tiles',items:['tile'],amounts:[('62 rupaye',62,0),('66 rupaye',66,0)],daysAgo:10);
      expect(await hear('tile 68 rupaye'),isNull);
    });

    test('two items in one passage: only the price tied to the item',() async {
      past(['other: tile 62 rupaye, cement 70 rupaye'],rewrite:'Tiles are ₹62 and cement is ₹70.',
          keywords:'tiles cement',items:['tile','cement'],amounts:[('62 rupaye',62,0),('70 rupaye',70,0)]);
      expect((await hear('cement 75 rupaye'))?.amountPaise,7000);
      expect((await say('tile 68 rupaye'))?.amountPaise,6200);
    });

    test('two items and no words that tie them to a price',() async {
      past(['user: tile aur cement ka rate?','other: 62 rupaye aur 70 rupaye'],rewrite:'The prices are ₹62 and ₹70.',
          keywords:'tiles cement',items:['tile','cement'],amounts:[('62 rupaye',62,1),('70 rupaye',70,1)]);
      expect(await hear('tile 68 rupaye'),isNull);
    });

    test('when the latest figure was the User’s own counter-offer',() async {
      final call=tiles();
      past(['user: tile 55 rupaye mein do'],rewrite:'The User offers ₹55 for the tiles.',keywords:'tiles',items:['tile'],
          amounts:[('55 rupaye',55,0)],inCall:call,atMs:20000);
      expect(await hear('tile 68 rupaye'),isNull);
    });

    test('when the User’s only offer was refused',() async {
      final replies={'marble':'nahi bhai, nahi hoga','granite':'Not possible','plywood':'नहीं, इतने में नहीं होगा','cement':'theek hai'};
      for(final MapEntry(key:item,value:reply) in replies.entries) {
        past(['user: $item 55 rupaye mein doge?','other: $reply'],rewrite:'The User asks for $item at ₹55.',
            keywords:item,items:[item],amounts:[('55 rupaye',55,0)]);
      }
      await h.active();
      for(final item in replies.keys) {
        expect((await say('$item 68 rupaye'))?.amountPaise,item=='cement' ? 5500 : null,reason:replies[item]);
      }
    });

    test('a price for something else takes the old quote down',() async {
      tiles();
      expect(await hear('tile 68 rupaye'),isNotNull);
      expect(await say('theek hai, dekhte hain'),isNotNull,reason:'talk without a price leaves it');
      expect(await say('cement 400 rupaye bori'),isNull);
    });

    test('an amount that was only half read',() async {
      past(['other: machine 21000 rupaye'],rewrite:'The machine is ₹21,000.',keywords:'machine',items:['machine'],amounts:[('21000 rupaye',21000,0)]);
      expect(await hear('machine 1 lakh 20 hazaar rupaye'),isNull);
      expect((await say('machine 22000 rupaye'))?.amountPaise,2100000);
    });
  });

  test('the User’s own agreed offer shows as the last price, never as a changed rate',() async {
    final assists=<LiveAssist>[];
    h.brain.assists.listen(assists.add);
    past(['user: tile 55 rupaye square foot mein karo','other: chalo theek hai'],rewrite:'The User offers ₹55 per sq ft for tiles. Ramesh agrees.',
        keywords:'tiles',items:['tile'],amounts:[('55 rupaye',55,0)]);
    final q=(await hear('tile 68 rupaye square foot'))!;
    expect((q.amountPaise,q.unit),(5500,'sq ft'));
    expect(assists.where((a)=>a.kind==LiveAssistKind.quote),isEmpty);
  });

  test('a no to an offer is told from a yes and from other talk',() {
    for(final reply in ['nahi bhai, nahi hoga','No, sorry','Nahi sir','itne mein nahi ho payega','55 mein nahi padta','itne mein hoga nahi',
        "We can't do that",'That is not possible','mushkil hai','नहीं भाई','इतने में नहीं होगा','nahi chalega']) {
      expect(refusesOffer(reply),isTrue,reason:reply);
    }
    for(final reply in ['theek hai','Chalo theek hai, Monday se kaam shuru','koi baat nahi, kar denge','koi dikkat nahi hogi','No problem, sir',
        'nahi nahi, 55 chalega','Okay, done','haan le lo','mushkil hai par kar denge','ठीक है','कोई बात नहीं, भेज दूंगा','कर देंगे',
        'dekhte hain','main puch ke batata hoon','GST alag se','']) {
      expect(refusesOffer(reply),isFalse,reason:reply);
    }
  });

  group('safety', () {
    test('hidden at Be careful and at Likely scam',() async {
      tiles();
      h.voice.defaultLogit=3;
      expect(await hear('tile 68 rupaye square foot'),isNotNull);
      await h.audio(12);
      expect(h.states.last.level,y);
      expect(h.views.last.lastQuote,isNull);
      expect(await say('tile 69 rupaye square foot'),isNull);
      await h.confirm(at:at+=3);
      await h.advance(1000);
      expect(h.states.last.level,r);
      expect(await say('tile 70 rupaye square foot'),isNull);
      expect(h.overlay.updates.where((v)=>v.trust.level.rank>=y.rank).every((v)=>v.lastQuote==null),isTrue);
    });

    test('a new call starts empty',() async {
      tiles();
      expect(await hear('tile 68 rupaye'),isNotNull);
      h.hang();
      await h.advance(1000);
      h.views.clear();
      await h.active();
      expect(h.views,isNotEmpty);
      expect(h.views.every((v)=>v.lastQuote==null),isTrue);
      expect(await say('68 rupaye'),isNull,reason:'the last call’s topic is gone too');
    });

    test('a Saved contact is compared only after the tap',() async {
      h.contacts.contacts.add(saved);
      tiles();
      await h.active();
      expect(h.sockets,isEmpty);
      h.brain.onCommand(CheckWhatTheyAreSaying(h.brain.token!));
      await flush();
      expect((await say('tile 68 rupaye'))?.amountPaise,6200);
    });

    test('deleting the past call takes its quote off the screen',() async {
      final call=tiles();
      expect(await hear('tile 68 rupaye'),isNotNull);
      h.db.db.execute('DELETE FROM call WHERE id=?',[call]);
      h.brain.onCommand(const PrivacyChanged());
      await flush();
      expect(h.views.last.lastQuote,isNull);
      expect(await say('tile 68 rupaye'),isNull);
    });

    test('no model call, and a failed read never ends the call',() async {
      tiles();
      await h.active();
      final asked=h.llm.requests.length;
      h.db.db.execute('ALTER TABLE entity RENAME TO entity_gone');
      expect(await say('tile 68 rupaye'),isNull);
      expect(h.brain.phase,BrainPhase.active);
      h.db.db.execute('ALTER TABLE entity_gone RENAME TO entity');
      expect((await say('tile 68 rupaye'))?.amountPaise,6200);
      expect(h.llm.requests.length,asked);
    });

    test('a replay uses the same path over its own Memory',() async {
      tiles();
      tiles(rupees:59,store:h.sandbox.memory);
      h.brain.replayWav(Uint8List.fromList([...IoCaptureFiles.wavHeader(3200),...Uint8List(3200)]),e164:first);
      h.simSockets.single.emitFinal('tile 68 rupaye',startS:0);
      await flush();
      expect(h.views.last.replay,isTrue);
      expect(h.views.last.lastQuote?.amountPaise,5900);
    });
  });

  test('a view without a quote round trips, and old frames still parse',() {
    const view=LiveCallView(trust:TrustState.initial);
    expect(view.toJson().containsKey('lastQuote'),isFalse);
    expect(LiveCallView.fromJson(view.toJson()).lastQuote,isNull);
    const q=LastQuote(callId:1,calledAtMs:2,atMs:3,amountPaise:4);
    expect(LastQuote.fromJson(q.toJson()),q);
    expect(q.toJson().containsKey('unit'),isFalse);
  });
}
