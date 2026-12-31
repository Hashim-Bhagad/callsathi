/// "That's not what they said last time": a date, GST, freight, payment terms
/// or a quantity that differs from what this Person said before about the same
/// thing.
///
/// On the phone only: plain SQLite reads and Dart, no model and no network.
/// Two facts side by side, never a judgement. A wrong "last time" is worse
/// than none, so every doubt ends in no result:
///
/// 1. The words must name the thing, in the same clause or the nearest talk
///    before it, and everything else they name must belong to it too ("floor
///    tiles" is not "wall tiles", "tiles ka photo" is not "tiles").
/// 2. A date is compared only with an open, firm Promise of theirs, and only
///    when it moved later. Two Promises that fit equally well mean silence.
/// 3. Every other word around the day must be known to be harmless. Questions,
///    requests, refusals, conditions, part deliveries, new orders and two
///    days in one clause say nothing.
/// 4. Terms (GST, freight, advance, credit) are read from their own past
///    words, never the User's.
library;

import 'package:intl/intl.dart';
import 'package:sqlite3/sqlite3.dart' show Row;

import '../dto/enums.dart' show EntityKind;
import '../memory/database.dart';
import '../memory/tasks.dart' show firmPromiseConfidence;
import '../memory/values.dart';
import '../retrieval/quote_words.dart';
import '../trust/chips.dart';
import 'assist.dart' show assistTokens, gradesConflict, gradesIn, isAssistQuestion, liveGrades;
import 'tips.dart' show promisedDay;

enum ChangedKind { date, gst, freight, advance, credit, quantity }

/// One term that is not what this Person said before.
class ChangedTerm {
  const ChangedTerm({
    required this.kind,
    required this.last,
    required this.now,
    required this.callId,
    required this.calledAtMs,
    required this.atMs,
    this.about,
    this.promiseId,
    this.daysLater,
  });

  final ChangedKind kind;

  /// "Friday 9 Jan", "freight included", "30% advance", "20 box".
  final String last;
  final String now;

  /// The past Call and the moment in it.
  final int callId;
  final int calledAtMs;
  final int atMs;

  /// What it is about, as the Promise says it: "Deliver 20 boxes of tiles".
  final String? about;
  final int? promiseId;

  /// For [ChangedKind.date].
  final int? daysLater;
}

Set<String> _w(String words) => {for (final w in words.split(RegExp(r'\s+'))) if (w.isNotEmpty) normaliseWord(w)};

// --- What a line is about ---------------------------------------------------

/// Goods in general. They fit a delivery Promise when there is only one.
final _goods = _w(
  'maal material materials saman saaman samaan goods consignment shipment delivery deliveries parcel lot '
  'माल मटेरियल सामान डिलीवरी डिलिवरी पार्सल',
);

/// Money in general, as [_goods] is for goods.
final _moneyWords = _w(
  'payment payments pay paid paying paise paisa money amount balance outstanding dues due bakaya '
  'पेमेंट भुगतान पैसे पैसा रकम बैलेंस बकाया',
);
final _rupee = _w('rupees rupaye rupaiye rs lakh lakhs hazaar hazar thousand k रुपये रुपए लाख हजार');
final _rest = _w('baaki baki बाकी');
final _order = _w('order orders ऑर्डर आर्डर');

/// "order" is the goods only when it moves: "order kal dispatch hoga".
final _moves = _w(
  'bhej bhejunga bhejungi bhejenge bhejega bhijwa bhijwaunga dispatch dispatched deliver delivered pahunch pahunchega pahunchegi niklega niklegi nikal aa aayega aayegi '
  'ayega mil milega milegi reach arrive ship shipped भेज भेजूंगा भेजूंगी भेजेंगे भेजेगा पहुंच पहुंचेगा आ आएगा आएगी मिल मिलेगा मिलेगी डिस्पैच डिलीवर',
);

/// Verbs, carriers and filler that name nothing. Added to the filler of
/// quote_words.dart for a promised day.
final _notNaming = {
  ..._w(
    // Doing it
    'bhej bhejunga bhejungi bhejenge bhejega bhijwa bhijwaunga bhijwa dunga dungi denge dega dedunga dedenge karunga karungi karenge karega '
    'jayega jayegi jayengi aayengi milengi jaega jaegi jaayega jayenge jaayenge aayega aayegi aayenge ayega ayegi pahunchega pahunchegi pahunchenge pahunch pahuncha pahuncha '
    'milega milegi milenge pakka deliver delivered delivering dispatch dispatched ready taiyar tayyar complete completed finish finished send sending '
    'reach reaching arrive arriving ship shipped shipping supply hojayega hojayegi hojayenge deta deti dete paunga paungi payenge paega payega sakta sakte '
    'mail email courier niklega niklegi nikal nikalega payega payegi lekin magar but be been being am are we ll shall sure confirmed promise definitely surely possible able sorry sirf only just hi '
    'भेज भेजूंगा भेजूंगी भेजेंगे भेजेगा भिजवा भिजवाऊंगा दूंगा दूंगी देंगे देगा करूंगा करूंगी करेंगे करेगा जाएगा जाएगी जायेगा जाएंगे आएगा आएगी आएंगे '
    'पहुंच पहुंचेगा पहुंचेगी पहुंचेंगे मिलेगा मिलेगी मिलेंगे पक्का तैयार डिलीवर डिस्पैच पाऊंगा पाएंगे सॉरी '
    // How it comes
    'truck gaadi gadi driver tempo lorry godown warehouse factory site ट्रक गाड़ी गाडी ड्राइवर टेम्पो गोदाम फैक्ट्री साइट '
    // Days
    'monday mon tuesday tue wednesday wed thursday thu friday fri saturday sat sunday sun somvar somwar mangalvar mangalwar budhvar budhwar '
    'guruvar guruwar shukravar shukrawar shukrvar shukrwar shanivar shaniwar ravivar raviwar itvaar itwar date day days tarikh tareekh tarik st nd rd th '
    'january february march april june july august september october november december jan feb mar apr jun jul aug sep sept oct nov dec '
    'सोमवार मंगलवार बुधवार गुरुवार शुक्रवार शनिवार रविवार इतवार तारीख tak by तक '
  ),
};

/// Why something is late. In earlier talk they do not make it another thing.
final _reasons = _w(
  'problem issue dikkat late delay delayed der deri baarish barish rain traffic chhutti chutti holiday labour mistake galti status update kahan '
  'aaye aayi aayenge aaya pahunche pahuncha hogaya समस्या दिक्कत लेट देरी देर बारिश छुट्टी',
);

/// The same thing by another name.
final _names = [
  for (final g in const [
    'sariya saria tmt steel rod rods bar bars rebar सरिया स्टील',
    'cement सीमेंट सिमेंट',
    'eent int brick bricks ईंट',
    'ret reti balu sand रेत बालू',
    'gitti aggregate गिट्टी',
    'tile tiles टाइल टाइल्स',
    'lakdi wood timber लकड़ी',
    'kapda fabric cloth कपड़ा',
    'darwaza darwaze door doors दरवाजा',
    'khidki window windows खिड़की',
    'aata atta flour आटा',
    'chawal rice चावल',
    'cheeni chini sugar चीनी',
    'doodh milk दूध',
    'sabzi vegetable vegetables सब्जी',
    'kagaz document documents paper papers कागज',
    'bill invoice बिल इनवॉइस',
    'quotation quote कोटेशन',
    'drawing drawings ड्रॉइंग ड्राइंग',
    'photo photos picture pictures pics फोटो',
  ])
    [for (final w in _w(g)) Term(w)],
];

bool _same(Term a, Term b) => a.same(b) || _names.any((g) => g.any(a.same) && g.any(b.same));

// --- Lines that change nothing ----------------------------------------------

/// Not all of it, or not that one: another delivery.
final _partOrNew = _w(
  'baaki baki bachha bacha bache remaining rest half aadha adha aadhe aadhi agla agli agle next another dusra dusri dusre doosra doosri doosre naya nayi naye '
  'new pehla pehli first second part thoda thode kuch some partial alag balance '
  'बाकी आधा आधे आधी अगला अगली अगले दूसरा दूसरी दूसरे नया नई नए पहला पहली थोड़ा थोड़े कुछ अलग',
);

/// Only maybe, or only if.
final _ifOrMaybe = _w(
  'agar if unless shayad maybe perhaps might koshish try trying provided jab when whenever depends probably lagbhag around approx almost roughly '
  'warna otherwise varna nahi nahin not wont cant dont mat never na cancel cancelled अगर शायद कोशिश जब वरना लगभग नहीं नही मत ना कैंसिल',
);

/// The words around the day are not the day itself.
final _aroundDay = RegExp(
  r'\b(se pehle|se pahle|ke baad|before|after|baad|next week|next month|agle (hafte|week|mahine)|is (hafte|week)|this week|week|hafte|month|mahine)\b'
  '|से पहले|के बाद|बाद|हफ्ते|महीने',
);
final _range = RegExp(
  r'\b\d+(?:\s*(?:-|–|to|se|ya|or)\s*|\s+)\d+\s*(?:din|days?)\b'
  '|\\b(?:ek|do|teen|char|chaar|paanch|panch|one|two|three|four|five)\\s*(?:-|–|to|se|ya|or)?\\s*(?:\\d+|do|teen|char|chaar|paanch|panch|two|three|four|five)\\s*(?:din|days?)\\b'
  '|(?:एक|दो|तीन|चार|पांच)\\s*(?:-|से|या)?\\s*(?:\\d+|दो|तीन|चार|पांच)\\s*दिन',
);

/// Asking for it, or doing something else about it.
final _notTheirs = _w(
  'bhejo bhejna bhejiye bhejiyega bhejdo dena dijiye dijiyega dedo do karo karna kariye kijiye chahiye chaiye chahie need needs want wants please '
  'aap tum you can could would '
  'bata batata batati bataunga bataungi batayenge bataenge batana baat call phone message laga lagaunga lagwa dekh dekhunga dekhenge soch puch pooch '
  'check confirm le lunga lungi lenge return wapas vapas uska uske uski unka unke unki inka iska koi dusron wo woh vo talk discuss '
  'he she they said says told tell bola bole kaha kehta kehte बोला बोले कहा '
  'भेजो भेजना भेजिए देना दीजिए दो करो करना कीजिए चाहिए आप तुम बता बताऊंगा बताएंगे बात कॉल फोन लगा देख ले लूंगा वापस उसका उनका',
);

/// "Send the drawings by Monday": an order, not a promise.
final _command = RegExp(
  r'^(?:please |just |ok |okay |then |and )*(?:send|deliver|bring|dispatch|ship|get|give|finish|complete|make|pay|transfer|supply) (?:the|me|us|it|them|your|my|all|that|this)\b',
);

/// English says "you will get it", "please expect it": that is them speaking.
final _youGet = RegExp(r'\byou(?: will|ll|’ll|\x27ll)? (?:get|have|receive)\b|\b(?:to|send|reach|give) you\b');

/// A deadline with no verb ("Monday tak") says nothing else.
final _bare = _w(
  'tak by ko on pakka sir madam ji haan han ok okay hai it so then bhai bas final sorry ab now to toh तक को पक्का जी हां हाँ सर है अब भाई',
);

// --- Terms ------------------------------------------------------------------

final _gstWord = RegExp(r'\b(gst|tax)\b|जीएसटी|टैक्स');
final _freightWord = RegExp(
  r'\b(freight|transport|transportation|bhada|bhaada|kiraya|delivery)\b|भाड़ा|भाडा|किराया|ट्रांसपोर्ट|फ्रेट|डिलीवरी',
);
final _freightOnly = RegExp(r'\b(freight|transport|transportation|bhada|bhaada|kiraya)\b|भाड़ा|भाडा|किराया|ट्रांसपोर्ट|फ्रेट');
const _negativeAux = r"(?:do|does|did|is|are|was|were|wo|ca|could|would|should|has|have|had)n['’]?t";
final _notIncluded = RegExp(
  r'\b(?:(?:(?:was|were)\s+)?not|' '$_negativeAux)'
  r'\s+(?:be(?:en)?\s+)?includ(?:e|ed|ing)\b'
  r'|\b(?:included nahi|include nahi|shamil nahi|shaamil nahi|excluded|excluding|exclusive)\b|शामिल नहीं',
);
final _included = RegExp(
  r'\b(included|including|inclusive|include|shamil|shaamil|samet|sahit|ke saath|ke sath|milake|milakar|mila ke|jodke|jod ke)\b|शामिल|सहित|समेत|के साथ|मिलाकर',
);
final _free = RegExp(r'\b(free|muft)\b|फ्री|मुफ्त');
final _extraWord = RegExp(r'\b(extra|alag|separate|separately|additional|upar se|plus)\b|अलग|एक्स्ट्रा|ऊपर से');

/// Any of these near GST or freight and the words are not about who pays.
final _notATerm = RegExp(
  r'\b' '$_negativeAux' r'\b|'
  r'\b(invoice|bill|number|no|certificate|registration|return|file|filing|office|company|wala|wale|vala|gaadi|gadi|truck|driver|bhej\w*|send\w*|'
  r'time|din|day|days|hour|ghante|if|agar|unless|shayad|maybe|toh|minimum|above|over|se zyada|se upar|unka|uska|unke|uske|unki|uski|nahi|nahin|not|mat|never|without|bina|'
  r'tha|thi|was|were|pehle|pahle|earlier|last time)\b|बिल|नंबर|कंपनी|वाला|गाड़ी|समय|अगर|शायद|नहीं|बिना|पहले|था|थी|उनका|उसका',
);
final _percent = _w('percent pratishat taka parcent प्रतिशत फीसदी परसेंट टका');
final _advance = _w('advance एडवांस');
final _credit = _w('credit udhaar udhar उधार क्रेडिट');

enum _Paid { included, extra }

/// Whether GST or freight ([word]) is in the price or on top, by the clause
/// that says it. Null when no clause does, or two disagree.
_Paid? _paid(String line, RegExp word) {
  final found = <_Paid>{};
  for (final sentence in _sentences(line)) {
    if (sentence.asks) continue;
    for (final clause in sentence.text.split(RegExp(r'[,;:]|\b(?:lekin|but|magar)\b|लेकिन|मगर'))) {
      if (!word.hasMatch(clause)) continue;
      var parts = [clause];
      if (_stateOf(clause, word) == null) parts = clause.split(RegExp(r'\b(?:aur|and)\b|(?<=\s)और(?=\s)'));
      for (final p in parts) {
        if (!word.hasMatch(p)) continue;
        final s = _stateOf(p, word);
        if (s != null) found.add(s);
      }
    }
  }
  return found.singleOrNull;
}

_Paid? _stateOf(String clause, RegExp word) {
  // "delivery Monday ko alag se": delivery is a term only as a charge.
  final charge = word != _freightWord ||
      _freightOnly.hasMatch(clause) ||
      RegExp(r'\b(free delivery|delivery (?:is |bhi )?(?:free|extra|included|alag se lagega)|delivery charges?)\b|डिलीवरी (?:फ्री|चार्ज)').hasMatch(clause);
  if (!charge) return null;
  final out = _notIncluded.hasMatch(clause);
  final rest = clause.replaceAll(_notIncluded, ' ');
  if (_notATerm.hasMatch(rest)) return null;
  final inside = _included.hasMatch(rest) || (word == _freightWord && _free.hasMatch(rest));
  final onTop = _extraWord.hasMatch(rest);
  if (out) return inside ? null : _Paid.extra;
  if (inside == onTop) return null;
  return inside ? _Paid.included : _Paid.extra;
}

/// "30% advance", or null.
int? _advanceIn(String line) => _countNear(line, unit: _percent, thing: _advance, max: 100);

/// "30 din ka credit", or null.
int? _creditIn(String line) => _countNear(
  line.replaceAll(RegExp(r'\binterest[- ]free\b', caseSensitive: false), ' '),
  unit: _w('din day days दिन'),
  thing: _credit,
  max: 365,
);

/// Words that can stand between a count and the advance or credit it is for:
/// "30 percent (payment) advance", "credit (milega) 30 din ka".
final _tie = _w(
  'ka ki ke ko tak to toh of in mein me as is are the a an will would be total full order bill amount value payment cash token paisa paise '
  'period terms term time facility free hai hain hi bhi sirf only just kam se minimum at least roop liye aap aapko humko hame hume hamein mujhe '
  'mera hamara humara apna your our you we i need needs want give get pay dena deni dijiye hoga hogi honge padega padegi lagega lagegi '
  'chahiye rahega rahegi milega milegi lenge lete leta denge dete deta '
  'का की के को तक में है हैं ही भी सिर्फ पेमेंट लिए आप आपको हमको हमें मुझे कम से देना होगा होगी पड़ेगा लगेगा चाहिए रहेगा मिलेगा मिलेगी लेंगे देंगे',
);

/// Money off or on top: "advance pe 2 percent discount".
final _takenOff = _w('discount chhoot rebate cashback tds byaj interest commission penalty डिस्काउंट छूट टीडीएस ब्याज कमीशन');

/// Right after the unit, these say what else the count is of: "15 din mein".
final _notOfIt = _w(
  'off kam less extra zyada jyada gst tax margin charge charges refund mein me mai within baad after delivery '
  'कम ज्यादा जीएसटी टैक्स में बाद',
);
final _otherThing = {..._takenOff, ..._w('note notes card cards limit score rating hone नोट कार्ड लिमिट होने')};
final _of = _w('ka ki ke का की के');

/// Whether the count before the unit at [unitAt] is said of [thing], and not
/// only in the same clause.
bool _belongs(List<Word> words, int unitAt, Set<String> thing) {
  bool isThing(Word w) => thing.contains(w.text);
  final after = words.skip(unitAt + 1), before = words.take(unitAt - 1).toList();
  for (final side in [after, before.reversed]) {
    if (side.takeWhile((w) => !isThing(w)).any((w) => _takenOff.contains(w.text))) return false;
  }
  if (after.where((w) => !_of.contains(w.text)).firstOrNull case final next? when _notOfIt.contains(next.text)) return false;
  return words.where(isThing).any((w) {
    final next = words.skip(w.index + 1).where((x) => x.text != 'payment').firstOrNull;
    if (next != null && _otherThing.contains(next.text)) return false;
    final first = w.index < unitAt;
    final between = first ? before.skip(w.index + 1) : after.take(w.index - unitAt - 1);
    // "Credit in 15 days" is when it comes.
    return between.every((b) => isThing(b) || (_tie.contains(b.text) && !(first && b.text == 'in')));
  });
}

int? _countNear(String line, {required Set<String> unit, required Set<String> thing, required int max}) {
  final found = <int>{};
  for (final s in _sentences(line)) {
    if (s.asks) continue;
    for (final clause in s.text.split(RegExp(r'[,;:]|\b(?:lekin|but|magar)\b|लेकिन|मगर'))) {
      final words = Talk(clause, const []).words;
      if (!words.any((w) => thing.contains(w.text))) continue;
      if (_isPast(clause) || words.any((w) => _ifOrMaybe.contains(w.text) || _partOrNew.contains(w.text) && w.text != 'balance')) return null;
      final units = [
        for (final (i, w) in words.indexed)
          if (i > 0 && unit.contains(w.text) && words[i - 1].count != null) i,
      ];
      // "30 se 40 percent": not certain.
      if (units.length != 1 || words.where((w) => w.count != null && w.count! > 1).length != 1) return null;
      if (!_belongs(words, units.single, thing)) return null;
      final n = words[units.single - 1].count!;
      if (n != n.truncate() || n < 1 || n > max) return null;
      found.add(n.toInt());
    }
  }
  return found.singleOrNull;
}

final _didSay = _w('tha thi was were pehle pahle earlier unka uska unke uske था थी थे पहले उनका उसका');

/// Hindi "the" ends its clause, follows a Hindi verb, or introduces a
/// Hindi clause: "60 rupaye the", "bol rahe the ki".
final _theWere = RegExp(
  r'\bthe\b(?!\s+[\p{L}\d₹])'
  r'|\b(?:rahe|bole|kahe|kehte|kahte|bolte|dete|lete|karte|rehte|rahte|hote|aate|jaate|jate|bechte|milte|lagte|chalte|bhejte|mangte|maangte|batate|bataate'
  r'|gaye|aaye|aye|diye|liye|kiye|huye|hue|bheje|mangwaye|mangaye|bataye|lagaye|chale|mile|rakhe|beche|kharide|khareede|bache|pade|laye|laaye|karwaye|karaye|bhejwaye)\s+the\b'
  r'|\bthe\s+(?:ki|lekin|magar|pichhle|pichle|pichhli|pichli|pichhla|pichla|kal|parso|parson|aaj|kyunki|kyonki|isliye|bhi|nahi|nahin|haan|han|yaar'
  r'|na|to|toh|bhai|bhaiya|ji|sir|ab|abhi|aur|par|phir|fir|jab|tab|hum|humne|humare|hamare|hume|humein|aap|aapne|maine|mujhe|mere|mera|tum|tumne|usne|unhone|unhe|unhein|wo|woh|vo|ye|yeh)\b',
  unicode: true,
);
bool _isPast(String text) => assistTokens(text).any(_didSay.contains) || _theWere.hasMatch(cleanText(text).toLowerCase());

// --- Sentences --------------------------------------------------------------

typedef _Sentence = ({String text, bool asks});

List<_Sentence> _sentences(String line) {
  final out = <_Sentence>[];
  final said = cleanText(line).toLowerCase().replaceAll('%', ' percent ');
  for (final m in RegExp(r'(?:[^.!?।\n]|\.(?=\d))+[.!?।\n]*').allMatches(said)) {
    final text = m[0]!.trim();
    if (text.isNotEmpty) out.add((text: text, asks: isAssistQuestion(text)));
  }
  return out;
}

/// The day a clause promises, by [promisedDay], when nothing makes it doubtful.
DateTime? _clearDay(String clause, int nowMs) {
  // "Friday nahi, Monday": the refused day is not one of them.
  final said = clause.replaceAll(_refusedDay, ' ').replaceAll(RegExp(r'\b(i|we) can (?:only )?(?=deliver|send|dispatch|ship|give|bring)'), 'we will ').trim();
  if (_command.hasMatch(said)) return null;
  if (_aroundDay.hasMatch(said) || _range.hasMatch(said)) return null;
  final tokens = assistTokens(said);
  if (tokens.any(_ifOrMaybe.contains)) return null;
  final asks = tokens.where(_notTheirs.contains).toSet();
  if (asks.isNotEmpty && !(asks.length == 1 && asks.single == 'you' && _youGet.hasMatch(said))) {
    // "do din mein": a number, not "give".
    if (!(asks.length == 1 && const {'do', 'दो'}.contains(asks.single) && RegExp(r'\bdo din\b|दो दिन').hasMatch(said))) return null;
  }
  final days = {for (final t in tokens) if (t != 'sun') ?resolveDuePhrase(t, nowMs)};
  if (days.length > 1) return null;
  // A quotation is a paper here, not a rate.
  final day = promisedDay(said.replaceAll(RegExp(r'\b(?:quotation|quote)\b|कोटेशन'), 'it'), nowMs: nowMs);
  if (day == null || (days.isNotEmpty && days.single != day)) return null;
  return day;
}

const _dayWords = r'(?:kal|parso|aaj|tomorrow|today|(?:mon|tues|wednes|thurs|fri|satur|sun)day|som[vw]aa?r|mangal[vw]aa?r|budh[vw]aa?r|guru[vw]aa?r|'
    r'shukra?[vw]aa?r|shani[vw]aa?r|ravi[vw]aa?r)';
final _refusedDay = RegExp(
  '\\b$_dayWords(?: ko| tak)? (?:nahi|nahin)\\b(?: ho payega| hoga| ho paega)?'
  '|\\bnot (?:on |by )?$_dayWords\\b|\\binstead of $_dayWords\\b|\\b$_dayWords ki jagah\\b'
  '|(?:कल|परसों|आज|सोमवार|मंगलवार|बुधवार|गुरुवार|शुक्रवार|शनिवार|रविवार)(?: को| तक)? नहीं(?: हो पाएगा| होगा)?',
);

/// Words around a promised day that change nothing about it. Any other word in
/// the clause ("sasta", "free", "wala") may, so it ends in silence.
final _harmless = {
  ..._bare,
  ..._w(
    'the a an of in at for from with your our my this that these its your u i we hum main mai me mein maine ka ke ki se pe par bhi hi ho hoga hogi honge '
    'hu hoon hain rahega aapka aapki aapke aapko aa mil de can ye yeh yahan wahan will raha rahi rahe kar kare ab ji it we they saara saare sara poora poori pura puri all '
    'subah shaam sham dopahar raat morning evening afternoon night noon pm am baje latest max maximum have get receive come coming you '
    'just actually achha accha acha okay right fine yes no arre are dekhiye suniye sahab saab sahib madam maam didi bhaiya thanks '
    'का के की से पे पर भी ही हो होगा होगी हूं हूँ हैं मैं हम में आपका आपकी आपके आपको ये यह सारा पूरा सुबह शाम दोपहर रात बजे',
  ),
};

/// "I will come on Monday", "hum Monday ko milenge": them, not the goods.
final _themselves = RegExp(
  r"\b(?:i|we)(?: will|'ll| shall| am| are)? (?:come|coming|reach|reaching|arrive|arriving|be|meet|see|visit|go|going)\b"
  r'|\b(?:main|mai|hum|ham|hum log)\b.*\b(?:milenge|aayenge|pahunchenge|pahunch|jayenge|aa)\b'
  '|(?:मैं|हम).*(?:मिलेंगे|आएंगे|पहुंचेंगे|पहुंच|आ )',
);

/// What a clause or a sentence names.
class _Named {
  _Named(List<Word> words, bool Function(Term) isName, {bool earlier = false}) {
    final moves = words.any((w) => _moves.contains(w.text));
    final rest = words.any((w) => _moneyWords.contains(w.text));
    for (final w in words) {
      final t = w.text;
      if (_moneyWords.contains(t) || (rest && _rest.contains(t))) {
        money = true;
      } else if (_goods.contains(t) || (_order.contains(t) && moves)) {
        goods = true;
      } else if (_work.contains(t) || w.count != null || w.inUnit || w.amount != null || _notNaming.contains(t) || _harmless.contains(t) || (earlier && _reasons.contains(t))) {
        continue;
      } else if ((w.isContent || w.isPayment || w.isExtra || _order.contains(t) || _papers.contains(t)) && !isName(w.term)) {
        // "advance", "refund": money, and which money.
        if (w.isPayment && !_papers.contains(t)) money = true;
        if (!things.any(w.term.same)) things.add(w.term);
      }
    }
  }

  final things = <Term>[];
  var goods = false;
  var money = false;
  bool get isEmpty => things.isEmpty && !goods && !money;
}

final _papers = _w('quotation quote rate rates price list bill invoice कोटेशन रेट भाव बिल');

// --- The Promise ------------------------------------------------------------

final _payVerbs = _w('pay transfer clear settle refund');
final _carryVerbs = _w('deliver dispatch supply ship');
final _whatVerbs = {
  ..._payVerbs,
  ..._carryVerbs,
  ..._w('send bring share give provide arrange get make finish complete do start confirm return submit prepare install fix repair collect pick will to the a an'),
};
/// "the wiring work" is the wiring.
final _work = _w('work job task kaam');
final _stops = _w('for to by at from with on in into about before after via through near');

class _Promise {
  _Promise(Row r)
    : id = r['id'] as int,
      what = (r['what'] as String).trim(),
      amountPaise = r['amount_paise'] as int?,
      dueAt = r['due_at'] as int,
      movedInChat = r['start_id'] != null && (r['start_due'] == null || istDate(r['start_due'] as int) != istDate(r['due_at'] as int)),
      callId = r['call_id'] as int,
      calledAt = r['started_at'] as int,
      atMs = r['t_start_ms'] as int? ?? 0 {
    final talk = Talk(cleanText(what), const []);
    quantity = talk.quantityIn(talk.words);
    verb = talk.words.firstOrNull?.text ?? '';
    var headDone = false;
    for (final (i, w) in talk.words.indexed) {
      final t = w.text;
      if (i == 0 && _whatVerbs.contains(t)) continue;
      if (_stops.contains(t)) {
        headDone = true;
        continue;
      }
      if (t == 'of' && (head != null || goodsHead || moneyHead)) headDone = true;
      if (_moneyWords.contains(t)) {
        if (!headDone) _head(money: true);
        continue;
      }
      if (_goods.contains(t) || _order.contains(t)) {
        if (!headDone) _head(goods: !_order.contains(t) || _carryVerbs.contains(verb));
        continue;
      }
      if (w.count != null || w.inUnit || _work.contains(t) || !(w.isContent || w.isPayment || w.isExtra || _papers.contains(t))) continue;
      vocabulary.add(w.term);
      if (!headDone) _head(thing: w.term);
    }
  }

  final int id;
  final String what;
  final int? amountPaise;
  final int dueAt;

  /// A message set the day, so the call does not say it.
  final bool movedInChat;
  final int callId;
  final int calledAt;
  final int atMs;
  late final ({num count, String unit})? quantity;
  late final String verb;

  /// What is promised: "tiles" in "Deliver 20 boxes of wall tiles for Baner".
  Term? head;
  var goodsHead = false;
  var moneyHead = false;
  final vocabulary = <Term>[];

  void _head({bool money = false, bool goods = false, Term? thing}) {
    moneyHead = money;
    goodsHead = goods;
    head = thing;
  }

  bool get isMoney => moneyHead || _payVerbs.contains(verb);
  bool get isGoods => !isMoney && (goodsHead || _carryVerbs.contains(verb));

  DateTime get day => istDate(dueAt);

  bool fits(_Named n) {
    if (n.money != isMoney) return false;
    // "wiring ka saaman" is not the wiring.
    if (n.goods && !isGoods) return false;
    if (n.things.any((t) => !vocabulary.any((v) => _same(v, t)))) return false;
    if (isMoney) return true;
    if (n.things.isEmpty) return n.goods && isGoods;
    final h = head;
    return h != null && n.things.any((t) => _same(h, t));
  }

  /// Said again in a later call, not a second thing.
  bool sameThingAs(_Promise o) =>
      isMoney == o.isMoney &&
      vocabulary.length == o.vocabulary.length &&
      vocabulary.every((t) => o.vocabulary.any((v) => _same(v, t))) &&
      (quantity == null || o.quantity == null || quantity == o.quantity) &&
      (amountPaise == null || o.amountPaise == null || amountPaise == o.amountPaise);
}

/// One past line of theirs that says a term.
class _PastTerm {
  _PastTerm(this.kind, this.value, this.callId, this.calledAt, this.atMs, this.passage);
  final ChangedKind kind;
  final Object value;
  final int callId;
  final int calledAt;
  final int atMs;
  final _PastTalk passage;
}

class _PastTalk {
  _PastTalk(this.items, String keywords, String text, this.grades)
    : keywords = [for (final w in Talk(cleanText(keywords), const []).words) if (w.isContent) w.term],
      all = [for (final w in Talk(cleanText(text), const []).words) if (w.isContent) w.term];
  final List<List<Term>> items;
  final List<Term> keywords;
  final List<Term> all;
  final List<String> grades;

  /// The same item: one of [things] names it, and the past talk says the rest.
  bool isAbout(List<Term> things) {
    bool has(Iterable<Term> among, Term t) => among.any((x) => _same(x, t));
    if (things.isEmpty || !things.every((t) => has(items.expand((i) => i), t) || has(keywords, t) || has(all, t))) return false;
    // More than one item in one passage: whose terms were they?
    if (items.length > 1) return false;
    return items.length == 1 ? things.any((t) => has(items.single, t)) : things.any((t) => has(keywords, t));
  }
}

class ChangedTerms {
  ChangedTerms(this._m, {required this.personId, required this.callId});

  final MemoryDatabase _m;
  final int personId;

  /// The current Call, never compared with itself.
  final int callId;

  /// How much older than now a promised day may be. After that it is probably
  /// another order.
  static const maxOverdueDays = 14;

  /// A day further off than this is probably another order too.
  static const maxLaterDays = 45;

  /// Terms older than this are not "last time" any more.
  static const maxTermDays = 90;

  /// Past Passages read for terms, newest first.
  static const maxPassages = 300;

  late final List<_Promise> _promises = _loadPromises();
  late final List<_PastTerm> _terms = _loadTerms();
  late final List<Term> _personNames = [
    for (final r in _m.db.select('SELECT display_name, aliases_json FROM person WHERE id = ?', [personId]))
      for (final w in Talk(cleanText('${r['display_name'] ?? ''} ${r['aliases_json']}'), const []).words) w.term,
  ];

  bool _isName(Term t) => _personNames.any(t.same);

  /// SQL: never the live Call, nor Sample or replay Memory on a real one.
  static const _comparable = 'c.person_id = ?1 AND c.id <> ?2 AND EXISTS (SELECT 1 FROM call now WHERE now.id = ?2 '
      'AND (now.is_replay = 1 OR (c.is_sample = now.is_sample AND c.is_replay = 0)))';

  /// What changed in [text], the line just said. [earlier] is the talk before
  /// it, oldest first.
  ChangedTerm? check(String text, {List<String> earlier = const [], required int nowMs}) =>
      _date(text, earlier, nowMs) ?? _term(text, earlier, nowMs) ?? _quantity(text, earlier);

  // Dates.

  ChangedTerm? _date(String text, List<String> earlier, int nowMs) {
    if (_promises.isEmpty) return null;
    final said = _dayClause(text, earlier, nowMs, _isName);
    return said == null ? null : _dateFor(said.clause, said.day, said.before, liveGrades(text, earlier), nowMs);
  }

  /// The day [text] promises for all of one thing, the clause that says it and
  /// the clauses before it, nearest first. Null when anything is doubtful.
  static ({String clause, DateTime day, List<String> before})? _dayClause(
      String text, List<String> earlier, int nowMs, bool Function(Term) isName) {
    final sentences = _sentences(text);
    if (_isPartial(text)) return null;
    // The last day said is the one that stands.
    for (var s = sentences.length - 1; s >= 0; s--) {
      if (sentences[s].asks || assistTokens(sentences[s].text).any(_conditions.contains)) continue;
      final clauses = _clauses(sentences[s].text);
      for (var c = clauses.length - 1; c >= 0; c--) {
        final day = _clearDay(clauses[c], nowMs);
        if (day == null) continue;
        final clause = clauses[c].replaceAll(_refusedDay, ' ').trim();
        if (!_isPlain(clause, isName)) return null;
        return (
          clause: clause,
          day: day,
          before: [
            ...clauses.take(c).toList().reversed,
            for (var i = s - 1; i >= 0; i--) ..._clauses(sentences[i].text).reversed,
            for (final e in earlier.reversed)
              for (final x in _sentences(e).reversed) ..._clauses(x.text).reversed,
          ],
        );
      }
    }
    return null;
  }

  /// Whether [clause] says the day and nothing else that matters.
  static bool _isPlain(String clause, bool Function(Term) isName) {
    final talk = Talk(clause, const []);
    if (!talk.words.any((w) => _acts(w.text)) && !talk.words.every((w) => _bare.contains(w.text) || w.count != null || _isDay(w.text))) {
      return false;
    }
    if (_themselves.hasMatch(clause)) return false;
    for (final w in talk.words) {
      final names = w.isContent || w.isPayment || w.isExtra || w.isDemand || _papers.contains(w.text) || _goods.contains(w.text) || _moneyWords.contains(w.text);
      // "2D", "1st floor": not simply how many.
      if (RegExp(r'^\d+[a-z]+$').hasMatch(w.text) && !RegExp(r'^\d+(st|nd|rd|th|pm|am)$').hasMatch(w.text)) return false;
      if (!names && w.count == null && !w.inUnit && !_notNaming.contains(w.text) && !_harmless.contains(w.text) && !_isDay(w.text) && !_work.contains(w.text) &&
          !_rupee.contains(w.text) && !isName(w.term)) {
        return false;
      }
    }
    return true;
  }

  static _Named _namedIn(String clause, List<String> before, bool Function(Term) isName) {
    var named = _Named(Talk(clause, const []).words, isName);
    for (final b in before) {
      if (!named.isEmpty) break;
      named = _Named(Talk(b, const []).words, isName, earlier: true);
    }
    return named;
  }

  /// The delivery day [text] gives, and what it names: [things] empty for
  /// goods in general. Null for a payment, or when nothing is named.
  static ({String day, List<Term> things})? deliveryDay(String text,
      {List<String> earlier = const [], required int nowMs, required bool Function(Term) isName}) {
    final said = _dayClause(text, earlier, nowMs, isName);
    if (said == null) return null;
    final named = _namedIn(said.clause, said.before, isName);
    return named.isEmpty || named.money ? null : (day: _dayName(said.day), things: named.things);
  }

  /// GST, freight, advance and credit as [text] says them: "GST extra".
  static Map<ChangedKind, String> termsIn(String text) => {
    for (final MapEntry(key: kind, value: read) in _readers.entries)
      if (read(text) case final v?) kind: _say(kind, v),
  };

  /// How many, as [text] says it: "200 kg". Null in a question, a condition, a
  /// refusal, a part of it, or with two of them.
  static String? quantityIn(Talk talk, String text) {
    final tokens = assistTokens(text);
    if (_isPartial(text) || _isPast(text) || tokens.any(_ifOrMaybe.contains)) return null;
    final found = <String>{};
    for (final (i, w) in talk.words.indexed) {
      if (w.unit == null || i == 0 || const {'day', 'month', 'hour', 'ft', 'm', 'trip', 'unit'}.contains(w.unit)) continue;
      // "50 kg bag": the size of a bag.
      if (i + 1 < talk.words.length && talk.words[i + 1].unit != null) continue;
      if (talk.quantityIn([w]) case final q?) found.add(_amount(q));
    }
    return found.singleOrNull;
  }

  /// Said about another time or another person, or refused: not on the table.
  static bool isAside(String clause) => _isPast(clause) || assistTokens(clause).any(_ifOrMaybe.contains);

  /// Trade goods known by more than one name: "sariya" and "TMT".
  static bool sameThing(Term a, Term b) => _same(a, b);
  static bool isTradeWord(Term t) => _goodsNames.any((g) => g.any(t.same));
  static final _goodsNames = _names.take(_names.length - 5).toList();

  ChangedTerm? _dateFor(String clause, DateTime day, List<String> before, Set<String> grades, int nowMs) {
    final talk = Talk(clause, const []);
    final p = _promiseFor(clause, before);
    if (p == null || p.movedInChat) return null;
    // "5 din mein" is when, not how much.
    final asked = talk.quantityIn([for (final w in talk.words) if (!const {'day', 'month', 'hour'}.contains(w.unit)) w]);
    if (asked != null && asked != p.quantity) return null;
    final amounts = [
      for (final c in ChipExtractor.extract(clause, nowMs: 0))
        if (c.kind == EntityKind.amount && c.valueNum != null) (c.valueNum! * 100).round(),
    ];
    if (amounts.isNotEmpty && (p.amountPaise == null || amounts.any((a) => a != p.amountPaise))) return null;
    if (gradesConflict(grades, gradesIn(p.what))) return null;
    final later = day.difference(p.day).inDays;
    if (later <= 0 || later > maxLaterDays) return null;
    if (istDate(nowMs).difference(p.day).inDays > maxOverdueDays) return null;
    return ChangedTerm(
      kind: ChangedKind.date,
      last: _dayName(p.day),
      now: _dayName(day),
      daysLater: later,
      callId: p.callId,
      calledAtMs: p.calledAt,
      atMs: p.atMs,
      promiseId: p.id,
      about: p.what,
    );
  }

  /// The one open Promise [clause] is about, by its own words or the nearest
  /// words before it that name anything.
  _Promise? _promiseFor(String clause, List<String> before) {
    final named = _namedIn(clause, before, _isName);
    if (named.isEmpty) return null;
    final fits = [for (final p in _promises) if (p.fits(named)) p];
    if (fits.isEmpty) return null;
    // Newest call first. An older copy of the same Promise was already moved.
    final latest = fits.first;
    return fits.every(latest.sameThingAs) ? latest : null;
  }

  static final _didAct = _w('will pakka ready ll');
  static bool _acts(String w) => _moves.contains(w) || _didAct.contains(w) || (_notNaming.contains(w) && !_bare.contains(w) && !_isDay(w));
  static bool _isDay(String w) => resolveDuePhrase(w, 0) != null || const {'tarikh', 'tareekh', 'date', 'din', 'th', 'st', 'nd', 'rd'}.contains(w);
  static final _conditions = _w('agar if unless shayad maybe perhaps might provided depends अगर शायद');

  /// "aadha maal", "baaki tiles", "agla order": not the whole of it. A
  /// "baaki payment" is the payment.
  static bool _isPartial(String text) {
    final tokens = assistTokens(text);
    final money = tokens.any(_moneyWords.contains);
    return tokens.any((t) => _partOrNew.contains(t) && !(money && (_rest.contains(t) || t == 'balance')));
  }

  static List<String> _clauses(String sentence) => [
    for (final c in sentence.split(RegExp(r'[,;:()]|\b(?:lekin|but|magar|aur|and|isliye|so)\b|लेकिन|मगर|(?<=\s)और(?=\s)|इसलिए')))
      if (c.trim().isNotEmpty) c.trim(),
  ];

  static String _dayName(DateTime day) => DateFormat('EEEE d MMM', 'en_US').format(day);

  // GST, freight, advance, credit.

  static final _readers = <ChangedKind, Object? Function(String)>{
    ChangedKind.gst: (s) => _paid(s, _gstWord),
    ChangedKind.freight: (s) => _paid(s, _freightWord),
    ChangedKind.advance: _advanceIn,
    ChangedKind.credit: _creditIn,
  };

  ChangedTerm? _term(String text, List<String> earlier, int nowMs) {
    for (final MapEntry(key: kind, value: read) in _readers.entries) {
      final now = read(text);
      if (now == null || _terms.isEmpty) continue;
      final things = _topicOf(text, earlier);
      if (things.isEmpty) continue;
      final grades = liveGrades(text, earlier);
      final past = _terms.where((t) => t.kind == kind && t.passage.isAbout(things) && !gradesConflict(grades, t.passage.grades)).firstOrNull;
      if (past == null || past.value == now) continue;
      if (nowMs - past.calledAt > maxTermDays * 86400000) continue;
      return ChangedTerm(kind: kind, last: _say(kind, past.value), now: _say(kind, now),
          callId: past.callId, calledAtMs: past.calledAt, atMs: past.atMs);
    }
    return null;
  }

  /// The item the talk is about: the last sentence that names one.
  List<Term> _topicOf(String text, List<String> earlier) {
    for (final (i, line) in [text, ...earlier.reversed].indexed) {
      for (final s in _sentences(line).reversed) {
        final things = [
          for (final w in Talk(s.text, const []).words)
            if (w.isContent && !_notNaming.contains(w.text) && !_termTalk.contains(w.text) && !(i > 0 && _reasons.contains(w.text)) &&
                !_isName(w.term) && !RegExp(r'\d').hasMatch(w.text))
              w.term,
        ];
        if (things.isNotEmpty) return things;
      }
    }
    return const [];
  }

  static final _termTalk = _w(
    'lekin magar but लेकिन मगर delivery डिलीवरी gst tax freight transport transportation bhada bhaada kiraya separate separately excluded excluding exclusive included including inclusive include shamil '
    'shaamil samet sahit saath sath milake milakar jodke free muft additional extra plus charge charges alag percent days credit advance dena padega lagega '
    'जीएसटी टैक्स भाड़ा किराया ट्रांसपोर्ट शामिल सहित समेत साथ मिलाकर फ्री मुफ्त अलग एक्स्ट्रा एडवांस उधार क्रेडिट परसेंट प्रतिशत देना लगेगा',
  );

  static String _say(ChangedKind kind, Object value) => switch (kind) {
    ChangedKind.gst => 'GST ${(value as _Paid).name}',
    ChangedKind.freight => 'freight ${(value as _Paid).name}',
    ChangedKind.advance => '$value% advance',
    _ => '$value days credit',
  };

  // Quantities.

  static final _limits = _w('hi only sirf bas ही सिर्फ बस');

  /// "Sirf 15 box bhej paunga" against an open Promise of 20. Fewer only, and
  /// only when the words say that is all of it.
  ChangedTerm? _quantity(String text, List<String> earlier) {
    if (_promises.isEmpty || _isPartial(text)) return null;
    for (final s in _sentences(text).reversed) {
      final tokens = assistTokens(s.text);
      if (s.asks || !tokens.any(_limits.contains) || !tokens.any(_moves.contains)) continue;
      if (_isPast(s.text) || tokens.any((t) => _ifOrMaybe.contains(t) || _notTheirs.contains(t) || _isDay(t))) continue;
      final talk = Talk(s.text, const []);
      final now = talk.quantityIn(talk.words);
      if (now == null || talk.words.where((w) => w.count != null && w.count! > 1).length != 1) continue;
      final p = _promiseFor(s.text, [
        for (final e in earlier.reversed)
          for (final x in _sentences(e).reversed) x.text,
      ]);
      final last = p?.quantity;
      if (p == null || last == null || last.unit != now.unit || now.count >= last.count) continue;
      if (gradesConflict(liveGrades(text, earlier), gradesIn(p.what))) continue;
      return ChangedTerm(kind: ChangedKind.quantity, last: _amount(last), now: _amount(now), callId: p.callId,
          calledAtMs: p.calledAt, atMs: p.atMs, promiseId: p.id, about: p.what);
    }
    return null;
  }

  static const _plural = {'box': 'boxes', 'carton': 'cartons', 'piece': 'pieces', 'bag': 'bags', 'packet': 'packets', 'bundle': 'bundles', 'unit': 'units',
    'ton': 'tons', 'trip': 'trips', 'litre': 'litres', 'quintal': 'quintals'};
  static String _amount(({num count, String unit}) q) {
    final n = q.count == q.count.truncate() ? q.count.toInt() : q.count;
    return '$n ${q.count == 1 ? unitLabels[q.unit] : _plural[q.unit] ?? unitLabels[q.unit]}';
  }

  // Memory.

  List<_Promise> _loadPromises() => [
    for (final r in _m.db.select(
      'SELECT p.id, p.what, p.amount_paise, p.due_at, p.call_id, c.started_at, t.t_start_ms, s.id AS start_id, s.due_at AS start_due FROM promise p '
      'JOIN call c ON c.id = p.call_id LEFT JOIN promise_start s ON s.promise_id = p.id LEFT JOIN turn t ON t.call_id = p.call_id AND t.idx = p.turn_idx '
      "WHERE p.owed_by = 'other' AND p.status = 'open' AND p.due_at IS NOT NULL AND p.person_id = ?1 AND $_comparable "
      'AND (p.user_confirmed = 1 OR (p.confidence >= ?3 AND p.needs_review = 0)) '
      'ORDER BY c.started_at DESC, p.id DESC LIMIT 50',
      [personId, callId, firmPromiseConfidence],
    ))
      _Promise(r),
  ];

  List<_PastTerm> _loadTerms() {
    final out = <_PastTerm>[];
    for (final p in _m.db.select(
      'SELECT p.id, p.call_id, p.turn_from, p.turn_to, p.t_start_ms, p.text_original, p.rewrite_en, p.keywords_en, c.started_at FROM passage p '
      'JOIN call c ON c.id = p.call_id WHERE $_comparable ORDER BY c.started_at DESC, p.idx DESC LIMIT ?3',
      [personId, callId, maxPassages],
    )) {
      final original = p['text_original'] as String, rewrite = p['rewrite_en'] as String? ?? '';
      if (!_mayHaveTerms.hasMatch('$original $rewrite'.toLowerCase())) continue;
      final turns = _m.db.select(
        'SELECT text_original, speaker, t_start_ms FROM turn WHERE call_id = ? AND idx BETWEEN ? AND ? ORDER BY idx DESC',
        [p['call_id'], p['turn_from'], p['turn_to']],
      );
      _PastTalk? talk;
      final done = <ChangedKind>{};
      for (final t in turns) {
        for (final MapEntry(key: kind, value: read) in _readers.entries) {
          if (done.contains(kind)) continue;
          final value = read(t['text_original'] as String);
          if (value == null) continue;
          // Whoever said it last in that call settled it. The User's own
          // words are not what they said.
          done.add(kind);
          if (t['speaker'] == 'user') continue;
          // The English reading of the same talk says otherwise: not certain.
          final english = read(rewrite);
          if (english != null && english != value) continue;
          talk ??= _PastTalk(_itemsOf(p['id'] as int), p['keywords_en'] as String? ?? '', '$original $rewrite', gradesIn('$original $rewrite'));
          out.add(_PastTerm(kind, value, p['call_id'] as int, p['started_at'] as int, t['t_start_ms'] as int, talk));
        }
      }
    }
    return out;
  }

  static final _mayHaveTerms = RegExp('${_gstWord.pattern}|${_freightWord.pattern}|advance|credit|udhaa?r|एडवांस|उधार|क्रेडिट');

  /// The distinct items of a Passage: "tiles" and "wall tiles" are one.
  List<List<Term>> _itemsOf(int passageId) {
    final items = <List<Term>>[];
    for (final e in _m.db.select("SELECT raw_text FROM entity WHERE passage_id = ? AND kind = 'item' ORDER BY id", [passageId])) {
      final item = [for (final w in Talk(cleanText(e['raw_text'] as String), const []).words) if (w.isContent) w.term];
      if (item.isEmpty) continue;
      final i = items.indexWhere((x) => x.every((t) => item.any((o) => _same(o, t))) || item.every((t) => x.any((o) => _same(o, t))));
      if (i < 0) {
        items.add(item);
      } else if (items[i].length < item.length) {
        items[i] = item;
      }
    }
    return items;
  }
}
