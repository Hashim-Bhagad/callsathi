/// The words around a spoken price, for [QuoteMatcher]: clauses, units,
/// payment talk, and one comparison of words across Devanagari and romanised
/// Hindi. Plain Dart, no state.
library;

import '../memory/values.dart' show parseAmountPaise;
import 'fts_query.dart' show ftsStopWords;

/// Label for each unit key, as "per ..." shows it.
const unitLabels = {
  'sqft': 'sq ft', 'sqm': 'sq m', 'ft': 'ft', 'm': 'm', 'kg': 'kg', 'g': 'g', 'quintal': 'quintal', 'ton': 'ton',
  'litre': 'litre', 'box': 'box', 'carton': 'carton', 'piece': 'piece', 'bag': 'bag', 'packet': 'packet',
  'dozen': 'dozen', 'bundle': 'bundle', 'unit': 'unit', 'trip': 'trip', 'day': 'day', 'month': 'month', 'hour': 'hour',
};

const _unitWords = {
  'sqft': 'sqft sft', 'sqm': 'sqm', 'ft': 'ft foot feet फुट फीट फिट', 'm': 'metre meter metres meters mtr मीटर',
  'kg': 'kg kgs kilo kilos kilogram kilograms किलो केजी किलोग्राम', 'g': 'gram grams gm ग्राम',
  'quintal': 'quintal quintals kuntal क्विंटल कुंतल', 'ton': 'ton tons tonne tonnes टन',
  'litre': 'litre litres liter liters ltr लीटर', 'box': 'box boxes peti पेटी बॉक्स डिब्बा', 'carton': 'carton cartons कार्टन',
  'piece': 'piece pieces pcs pc nag adad पीस नग अदद', 'bag': 'bag bags bori boriyan katta बोरी बोरा बैग कट्टा',
  'packet': 'packet packets पैकेट', 'dozen': 'dozen dozens darjan दर्जन', 'bundle': 'bundle bundles बंडल',
  'unit': 'unit units यूनिट', 'trip': 'trip trips', 'day': 'day din दिन', 'month': 'month mahina mahine महीना महीने',
  'hour': 'hour ghanta ghante घंटा घंटे',
};

/// Only a price unit after "per", "har" or "ek": "62 rupaye din mein" is not.
const _needsPer = {'trip', 'day', 'month', 'hour'};

Set<String> _set(String words) => {for (final w in words.split(RegExp(r'\s+'))) if (w.isNotEmpty) normaliseWord(w)};

final Map<String, String> _units = {
  for (final e in _unitWords.entries)
    for (final w in _set(e.value)) w: e.key,
};
final _square = _set('sq square sqr स्क्वायर स्क्वेयर वर्ग');

/// Whether [text] starts with a unit that is counted, as [Talk] reads one:
/// "bag", "बैग", the "sq" of "sq ft". Not a time or a trip.
bool startsWithUnit(String text) {
  final next = _wordRe.matchAsPrefix(text.trimLeft())?[0];
  if (next == null) return false;
  final w = normaliseWord(next);
  return _square.contains(w) || (_units.containsKey(w) && !_needsPer.contains(_units[w]));
}

final _per = _set('per har prati a an ek ka ke ki प्रति हर एक पर का के की');
final _strongPer = _set('per har prati a an ek each प्रति हर एक पर');
final _each = _set('each apiece');

/// What "each" can count: "20 boxes at ₹600 each". Not "10 litre cans at ₹600
/// each".
const _countedUnits = {'box', 'carton', 'bag', 'packet', 'bundle', 'piece', 'unit'};

final _money = _set('rs inr rupee rupees rupaye rupaiye rupay rupaya rupiya paise paisa रुपये रुपए रुपया रुपयों पैसे पैसा ரூபாய் only');
final _price = _set(
  'rate rates price prices priced bhav bhaav daam keemat kimat qimat cost costs quote quotes quoted quotation '
  'kitna kitne kitni much charge charges रेट भाव दाम कीमत प्राइस कितना कितने कितनी कोटेशन चार्ज',
);
final _demand = _set('chahiye chaiye chahie need needs want wants lena order mangwana pahije venum चाहिए चाहिये लेना ऑर्डर पाहिजे');
final _joins = _set('aur and or ya और या');
final _newClause = _set('aur and lekin but magar और लेकिन मगर');
final _links = _set('ka ke ki wala wali wale of का के की वाला वाली वाले');
final _totalWords = _set('total kul altogether overall टोटल कुल');

/// Money that moves or is owed, not a price.
final _payment = _set(
  'baaki baki bakaya balance advance payment payments pay pays paid paying due dues outstanding pending udhaar udhar '
  'karz loan emi kist installment deposit deposited jama token transfer transferred refund wapas vapas return upi gpay '
  'phonepe paytm cash cheque neft bill invoice hisaab hisab account khata penalty salary tankhwah discount chhoot '
  'commission owes owe owed बाकी बकाया बैलेंस एडवांस पेमेंट भुगतान उधार कर्ज लोन किस्त जमा ट्रांसफर वापस बिल हिसाब खाता '
  'छूट डिस्काउंट कैश पेंडिंग यूपीआई टोकन सैलरी',
);

/// Giving or sending: a payment unless the words say "at" or "for" ("62 mein").
final _giving = _set(
  'bhej bheja bheje bheji bhejo bhejna bhejunga bhejenge bhejta bhejdo send sends sent de dena diya diye dunga denge '
  'dedo give gives gave given mila mile milega receive receives received भेज भेजा भेजे भेजो भेजना भेजूंगा भेजेंगे दे देना '
  'दिया दिए दूंगा देंगे मिला मिले मिलेगा',
);
final _atBefore = _set('at for');
final _atAfter = _set('mein me main pe par में पे पर');

/// "50 rupaye kam": a change, not a price.
final _change = _set('kam less off zyada jyada extra more upar badha badhega कम ज्यादा ऊपर बढ़ा');

final _discount = _set('discount chhoot छूट डिस्काउंट');

/// Charges on top of an item. They compare only with each other.
final _extra = _set(
  'delivery transport transportation freight bhada bhaada kiraya loading unloading shipping courier fitting installation '
  'labour labor majdoori mazdoori gst tax डिलीवरी ट्रांसपोर्ट भाड़ा किराया लोडिंग फिटिंग लेबर मजदूरी जीएसटी टैक्स',
);

final _multiplier = _set(
  'sau hundred k thousand hazaar hazar hajar lakh lakhs lac crore crores saadhe sadhe sava sawa paune सौ हजार लाख करोड़ साढ़े सवा पौने',
);

/// Verbs a "do" (give, please) can follow, where it is not a number: "bata do
/// kilo ka rate".
final _beforeDo = _set(
  'bata bataa de bhej kar laga likh likha bol dikha dila bana rakh la bhijwa karwa '
  'बता दे भेज कर लगा लिख लिखा बोल दिखा दिला बना रख ला भिजवा करवा',
);

/// Number words that are more often everyday words before a price.
final _notNumbers = _set('do ek one saath sath');

/// Words that never name an item. Missing ones only cost a match: an unknown
/// word next to a price reads as another item, so nothing is shown.
final _filler = {
  ...ftsStopWords.map(normaliseWord),
  ..._set(
    // English
    'user users sir madam maam ok okay yes no not now then than so if just also too very only here there today tomorrow '
    'yesterday morning evening night week please thanks thank hello hi see look let lets go going come coming will wont '
    'dont cant its im ill give take make made keep know think want final fixed best good new old same different other '
    'another one more less still already again before after up down out as well fine sure right actually minimum maximum '
    'around approx about quality available ready stock customer customers supplier dealer seller buyer shop site office '
    'home house whatsapp message number name item items thing things product products material maal saman saaman currently '
    'per each every total around agreed agrees says asks offers confirms '
    // Romanised Hindi
    'haan han haanji ha ji nahi nahin na mat bhai bhaiya bhaisahab sahab saheb seth didi uncle aap aapka aapki aapke aapko '
    'tum tumhara tumko hum hume hamara hamare hamari hamein mera mere meri mujhe main mai mein me maine apna apne apni ye yeh '
    'woh wo vo is us iska iske iski uska uske uski isko usko isse usse inka unka yahan wahan idhar udhar ab abhi aaj kal '
    'parso parson subah shaam sham dopahar raat din hafte hafta mahina kya kyun kyon kaise kaisa kaisi kaun konsa kaunsa '
    'kaunsi jo jaisa jaise toh to bhi hi sirf bas bilkul matlab theek thik sahi accha acha achha achhe acchi badhiya chalo '
    'chaliye arre are suno suniye sunna dekho dekhiye dekhna dekhta dekh batao bataiye bata batana bataya bol bolo boliye '
    'bola bolna bolte raha rahe rahi rahega hoga hogi honge hota hoti hote hua hue hui ho hoon hu hun hain hai tha thi the '
    'gaya gaye gayi jayega jayegi jaega jaayega jata jaati ja aa aaya aayega aata kar karo karna karte karta kiya karenge '
    'karunga karke karega lag laga lagega lagegi lagta lagenge lo le lete liya lunga loge padega padegi pada padta '
    'chal chalega chalta milta milti mil jaldi pehle pahle pichhli pichli pichle baar waqt phir fir wala wali wale se tak '
    'liye ke ka ki ko par pe kuch koi sab sabhi thoda thodi bahut zyada jyada kam kaam itna itne itni utna aisa aise naya '
    'nayi purana purani dusra dusri doosra ek do wahi yahi waise minute second time final pakka seedha rakha rakho '
    'raho mehenga mehnga mehngi sasta saste sasti samajh samjho pata maloom dijiye dijiyega kijiye lijiye aahe ahe namaste namaskar shukriya '
    'dhanyavaad dhanyawad '
    // Devanagari
    'हां हाँ जी नहीं ना मत भाई भैया साहब सर मैडम आप आपका आपकी आपके आपको तुम हम हमारा हमारे हमें मेरा मेरे मेरी मुझे मैं '
    'मैंने अपना अपने अपनी ये यह वो वह इस उस इसका इसके इसकी उसका उसके उसकी इसको उसको यहां वहां यहाँ वहाँ अब अभी आज कल परसों '
    'सुबह शाम रात दिन हफ्ते महीना क्या क्यों कैसे कैसा कौन कौनसा जो तो भी ही सिर्फ बस बिल्कुल मतलब ठीक सही अच्छा अच्छे चलो '
    'चलिए अरे सुनो सुनिए देखो देखिए बताओ बताइए बता बताया बोल बोलो बोला रहा रहे रही रहेगा होगा होगी होता होती हुआ हुई हो हूं '
    'हूँ हैं है था थी थे गया गए गई जाएगा जाएगी जायेगा आ आया आएगा कर करो करना करते करता किया करेंगे करूंगा लग लगा लगेगा '
    'लगेगी लगता लो ले लिया पड़ेगा पड़ेगी पड़ता चल चलेगा मिलता मिल जल्दी पहले पिछली पिछले बार फिर से तक लिए को पर पे कुछ कोई '
    'सब थोड़ा बहुत ज्यादा कम काम इतना ऐसा नया नई पुराना दूसरा एक दो वही यही फाइनल पक्का माल सामान दीजिए कीजिए ने में और या '
    'नमस्ते शुक्रिया धन्यवाद आहे प्रति हर का की के वाला वाली वाले महंगा महंगी सस्ता सस्ती',
  ),
};

final _wordRe = RegExp(r'\d+(?:[.,]\d+)+|[\p{L}\p{M}\p{N}]+', unicode: true);
final _hasDeva = RegExp('[ऀ-ॿ]');
final _number = RegExp(r'^\d[\d.,]*$');

/// Drops zero-width joiners and turns Devanagari digits into 0 to 9, so the
/// amount readers see them. Call before anything measures an offset.
String cleanText(String s) => s
    .replaceAll(RegExp('[​-‍﻿]'), '')
    .replaceAllMapped(RegExp('[०-९]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0966}');

const _nuktaLetters = {
  'क़': 'क', 'ख़': 'ख', 'ग़': 'ग', 'ज़': 'ज', 'ड़': 'ड', 'ढ़': 'ढ', 'फ़': 'फ', 'य़': 'य', //
};

/// Lower case, one spelling for nukta letters and nasal signs.
String normaliseWord(String w) => w
    .toLowerCase()
    .replaceAll('़', '')
    .replaceAllMapped(RegExp('[क़-य़]'), (m) => _nuktaLetters[m[0]]!)
    .replaceAll('ँ', 'ं');

/// A word to compare: plural endings off, and a sound key for comparing
/// Devanagari with romanised spelling ("सरिया" and "sariya").
class Term {
  Term(String normalised) : stem = _stem(normalised);

  final String stem;
  late final bool _deva = _hasDeva.hasMatch(stem);
  late final String _sound = _deva ? _loanwords[stem] ?? _soundOfDevanagari(stem) : _soundOfLatin(stem);

  /// Spelled the same, or the same sound in the other script. Short sounds
  /// ("til") collide too easily below three letters.
  bool same(Term o) => stem == o.stem || (_deva != o._deva && _sound.length >= 3 && _sound == o._sound);

  static String _stem(String w) {
    if (_hasDeva.hasMatch(w)) {
      for (final end in const ['्स', 'ों', 'ें']) {
        if (w.length > end.length + 2 && w.endsWith(end)) return w.substring(0, w.length - end.length);
      }
      return w;
    }
    if (w.length > 4 && RegExp(r'(?:x|s|ch|sh)es$').hasMatch(w)) return w.substring(0, w.length - 2);
    if (w.length > 3 && w.endsWith('s') && !w.endsWith('ss')) return w.substring(0, w.length - 1);
    return w;
  }
}

/// English trade words whose Hindi spelling does not sound like their English
/// letters.
final _loanwords = {
  for (final e in const {
    'सीमेंट': 'cement', 'सिमेंट': 'cement', 'पेंट': 'paint', 'प्लाईवुड': 'plywood', 'ग्रेनाइट': 'granite', //
  }.entries)
    e.key: _soundOfLatin(e.value),
};

const _letters = {
  'क': 'k', 'ख': 'kh', 'ग': 'g', 'घ': 'gh', 'ङ': 'n', 'च': 'ch', 'छ': 'ch', 'ज': 'j', 'झ': 'jh', 'ञ': 'n', 'ट': 't',
  'ठ': 'th', 'ड': 'd', 'ढ': 'dh', 'ण': 'n', 'त': 't', 'थ': 'th', 'द': 'd', 'ध': 'dh', 'न': 'n', 'प': 'p', 'फ': 'f',
  'ब': 'b', 'भ': 'bh', 'म': 'm', 'य': 'y', 'र': 'r', 'ल': 'l', 'ळ': 'l', 'व': 'v', 'श': 'sh', 'ष': 'sh', 'स': 's', 'ह': 'h',
  'इ': 'i', 'ई': 'i', 'ि': 'i', 'ी': 'i', 'उ': 'u', 'ऊ': 'u', 'ु': 'u', 'ू': 'u', 'ए': 'e', 'े': 'e', 'ऐ': 'i', 'ै': 'i',
  'ओ': 'o', 'ो': 'o', 'ऑ': 'o', 'ॉ': 'o', 'औ': 'u', 'ौ': 'u', 'ृ': 'ri', 'ं': 'n', //
};

/// Short and long "a" are left out on both sides: Hindi does not write the
/// short one, and romanised spelling mixes them.
String _soundOfDevanagari(String w) => _squeeze([for (final c in w.split('')) _letters[c] ?? ''].join());

String _soundOfLatin(String w) => _squeeze(
  w
      .replaceAll('chh', 'ch')
      .replaceAll('ph', 'f')
      .replaceAll('ck', 'k')
      .replaceAllMapped(RegExp('c(?!h)(?=([eiy])?)'), (m) => m[1] == null ? 'k' : 's')
      .replaceAll('q', 'k')
      .replaceAll('w', 'v')
      .replaceAll('z', 'j')
      .replaceAll('x', 'ks')
      .replaceAll('ee', 'i')
      .replaceAll('oo', 'u')
      .replaceFirst(RegExp(r'(?<=[b-df-hj-np-tv-z])e$'), '')
      .replaceAll('a', ''),
);

String _squeeze(String s) => s.replaceAll('iy', 'i').replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);

/// An amount in a text: character offsets and its value.
class AmountSpan {
  AmountSpan(this.start, this.end, this.paise);
  final int start;
  final int end;
  final int paise;

  /// Word indexes, set by [Talk].
  int first = -1;
  int last = -1;
}

/// Where [raw], an amount read from [text], is said: never inside a longer
/// number ("62 rupaye" in "162 rupaye", "₹62" in "₹62.50") nor at a place
/// [taken] already has. -1 when it is nowhere else.
int amountAt(String text, String raw, {int from = 0, bool Function(int start, int end)? taken}) {
  if (raw.isEmpty) return -1;
  for (final m in RegExp('(?<!\\d)(?<!\\d[.,])${RegExp.escape(raw)}(?![.,]?\\d)').allMatches(text, from)) {
    if (taken == null || !taken(m.start, m.end)) return m.start;
  }
  return -1;
}

class Word {
  Word(this.text, this.index, this.clause, this.sentence) : term = Term(text);

  /// Normalised.
  final String text;
  final int index;
  final int clause;
  final int sentence;
  final Term term;

  /// The amount this word is part of.
  AmountSpan? amount;

  /// A unit key when a unit starts here; [inUnit] for every word of it.
  String? unit;
  bool inUnit = false;

  bool get isPrice => _price.contains(text);
  bool get isDemand => _demand.contains(text);
  bool get isPayment => _payment.contains(text);
  bool get isExtra => _extra.contains(text);
  bool get isChange => _change.contains(text) || _discount.contains(text);
  bool get joins => _joins.contains(text);
  bool get links => _links.contains(text);

  /// How many, for a number or a number word.
  late final num? count = _number.hasMatch(text)
      ? num.tryParse(text.replaceAll(',', ''))
      : switch (parseAmountPaise(text)) {
          final p? => p / 100,
          null => null,
        };

  /// May name an item.
  late final bool isContent =
      amount == null &&
      !inUnit &&
      text.length > 1 &&
      count == null &&
      !(isPrice || isDemand || isPayment || _money.contains(text) || _giving.contains(text)) &&
      !(_filler.contains(text) || _square.contains(text) || _totalWords.contains(text) || _multiplier.contains(text));
}

/// What a price is for: one unit, a number of units together, or not said.
class PriceBasis {
  const PriceBasis({this.perUnit, this.quantity, this._total = false});
  final String? perUnit;
  final ({num count, String unit})? quantity;
  final bool _total;
  bool get total => _total || quantity != null;

  /// One price said in two texts (as spoken and in English). Two different
  /// units mean the unit is not certain.
  static PriceBasis agreed(List<PriceBasis> all) {
    final units = {for (final b in all) ?b.perUnit};
    if (units.isNotEmpty) return PriceBasis(perUnit: units.length == 1 ? units.single : null);
    return PriceBasis(
      quantity: {for (final b in all) ?b.quantity}.singleOrNull,
      total: all.any((b) => b.total),
    );
  }
}

/// A text split into words, clauses and sentences, with its amounts marked.
class Talk {
  Talk(String text, List<AmountSpan> spans, {bool splitAdditions = false}) {
    var clause = 0, sentence = 0, end = 0;
    for (final m in _wordRe.allMatches(text)) {
      final w = normaliseWord(m[0]!);
      final gap = text.substring(end, m.start);
      final abbreviated = gap.startsWith('.') && words.isNotEmpty && const {'rs', 'sq'}.contains(words.last.text);
      if (gap.contains(RegExp(r'[!?।;\n]')) || (gap.contains('.') && !abbreviated)) {
        sentence++;
        clause++;
      } else if (gap.contains(RegExp('[,:()]')) ||
          _newClause.contains(w) ||
          (splitAdditions && (gap.contains('+') || w == 'plus' || w == 'प्लस'))) {
        clause++;
      }
      if (gap.contains('/')) _slashes.add(words.length);
      words.add(Word(w, words.length, clause, sentence));
      _starts.add(m.start);
      end = m.end;
    }
    for (final s in spans) {
      _mark(s);
    }
    amounts.sort((a, b) => a.first.compareTo(b.first));
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w.amount != null || w.inUnit) continue;
      final next = i + 1 < words.length ? words[i + 1] : null;
      final twoWords = _square.contains(w.text) && next != null && next.amount == null ? _units[next.text] : null;
      if (twoWords == 'ft' || twoWords == 'm') {
        w.unit = twoWords == 'ft' ? 'sqft' : 'sqm';
        w.inUnit = next!.inUnit = true;
      } else if (_units[w.text] case final u?) {
        w.unit = u;
        w.inUnit = true;
      }
    }
  }

  final words = <Word>[];
  final amounts = <AmountSpan>[];
  final _starts = <int>[];

  /// Words with a "/" before them: "₹62/sq ft".
  final _slashes = <int>{};

  /// The number words of [s] only: "total 4000" and "8500 each" keep the rest
  /// of their words as ordinary ones.
  void _mark(AmountSpan s) {
    bool isNumber(Word w) => w.count != null || _multiplier.contains(w.text);
    final inside = [
      for (final w in words)
        if (_starts[w.index] >= s.start && _starts[w.index] < s.end) w,
    ];
    final from = inside.indexWhere(isNumber);
    if (from < 0 || inside[from].amount != null) return;
    var to = from;
    while (to + 1 < inside.length && (isNumber(inside[to + 1]) || _money.contains(inside[to + 1].text))) {
      to++;
    }
    s.first = inside[from].index;
    s.last = inside[to].index;
    for (final w in inside.sublist(from, to + 1)) {
      w.amount = s;
    }
    amounts.add(s);
  }

  /// The words that go with [a] in its clause. When the clause has another
  /// amount, the words before [a] belong to it ("tile 62, cement 380"), or
  /// the ones after "for" ("₹62 for tiles").
  List<Word> ownWords(AmountSpan a) {
    if (a.first < 0) return const [];
    final clause = words[a.first].clause;
    var shared = false;
    final before = <Word>[], after = <Word>[];
    for (var i = a.first - 1; i >= 0 && words[i].clause == clause; i--) {
      if (words[i].amount != null) {
        shared = true;
        break;
      }
      before.insert(0, words[i]);
    }
    for (var i = a.last + 1; i < words.length && words[i].clause == clause; i++) {
      if (words[i].amount != null) {
        shared = true;
        break;
      }
      after.add(words[i]);
    }
    if (!shared) return [...before, ...after];
    final next = after.where((w) => !w.inUnit && !_per.contains(w.text)).firstOrNull;
    if (next != null && const {'for', 'of'}.contains(next.text)) return after;
    // Its unit follows it even when its item comes first.
    if (before.any((w) => w.isContent)) return [...before, ...after.takeWhile((w) => w.inUnit || _per.contains(w.text))];
    return after;
  }

  /// Earlier talk, nearest first: the rest of the same sentence, then each
  /// sentence before it.
  List<List<Word>> sentencesBefore(AmountSpan a) {
    if (a.first < 0) return const [];
    final own = words[a.first];
    final out = <int, List<Word>>{};
    for (final w in words) {
      if (w.clause >= own.clause) break;
      out.putIfAbsent(w.sentence, () => []).add(w);
    }
    return out.values.toList().reversed.toList();
  }

  PriceBasis basis(AmountSpan a, List<Word> own) {
    if (a.first < 0) return const PriceBasis();
    final per = _perAfter(a, own) ?? _perBefore(a);
    if (per != null) return PriceBasis(perUnit: per);
    return PriceBasis(quantity: quantityIn(own), total: own.any((w) => _totalWords.contains(w.text)));
  }

  String? _perAfter(AmountSpan a, List<Word> own) {
    final clause = words[a.first].clause;
    var strong = false;
    for (var i = a.last + 1; i < words.length; i++) {
      final w = words[i];
      if (w.clause != clause) return null;
      strong |= _slashes.contains(i) || _strongPer.contains(w.text);
      if (_each.contains(w.text)) {
        final next = i + 1 < words.length && words[i + 1].clause == clause ? words[i + 1].unit : null;
        return next ?? _countedIn(own) ?? 'piece';
      }
      if (w.unit case final u?) return strong || !_needsPer.contains(u) ? u : null;
      if (!_per.contains(w.text) && !_money.contains(w.text)) return null;
    }
    return null;
  }

  /// The one unit [among] counts things in.
  String? _countedIn(List<Word> among) => {
    for (final w in among)
      if (_countedUnits.contains(w.unit) && w.index > 0 && words[w.index - 1].amount == null && countAt(w.index - 1) != null)
        w.unit!,
  }.singleOrNull;

  /// "kilo ka 62 rupaye", "per box 600", "square foot ka rate 62".
  String? _perBefore(AmountSpan a) {
    final clause = words[a.first].clause;
    for (var i = a.first - 1; i >= 0 && words[i].clause == clause; i--) {
      final w = words[i];
      if (w.amount != null) return null;
      if (w.unit case final u?) {
        final before = i == 0 ? null : words[i - 1];
        // "20 box ka 12000" is a total.
        if (before != null && (countAt(i - 1) ?? 1) != 1) return null;
        final strong = before != null && _strongPer.contains(before.text);
        return strong || !_needsPer.contains(u) ? u : null;
      }
      if (!w.inUnit && !w.links && !w.isPrice && !_money.contains(w.text)) return null;
    }
    return null;
  }

  /// The number at word [i], not the "do" of "bata do".
  num? countAt(int i) =>
      i > 0 && const {'do', 'दो'}.contains(words[i].text) && _beforeDo.contains(words[i - 1].text) ? null : words[i].count;

  ({num count, String unit})? quantityIn(List<Word> among) {
    for (final w in among) {
      if (w.unit == null || w.index == 0) continue;
      final n = words[w.index - 1];
      final count = countAt(n.index);
      if (n.amount == null && n.clause == w.clause && count != null && count != 1) return (count: count, unit: w.unit!);
    }
    return null;
  }

  bool isPayment(AmountSpan a, List<Word> own) {
    if (own.any((w) => w.isPayment)) return true;
    var next = a.last + 1;
    while (next < words.length && _money.contains(words[next].text)) {
      next++;
    }
    final after = next < words.length && words[next].clause == words[a.first].clause ? words[next].text : null;
    if (_change.contains(after)) return true;
    final before = a.first == 0 ? null : words[a.first - 1].text;
    return own.any((w) => _giving.contains(w.text)) && !_atBefore.contains(before) && !_atAfter.contains(after);
  }

  /// [isPayment], or a bare amount right after a sentence about one.
  bool followsPayment(AmountSpan a, List<Word> own) =>
      isPayment(a, own) ||
      (!own.any((w) => w.isContent || w.isPrice) && (sentencesBefore(a).firstOrNull?.any((w) => w.isPayment) ?? false));

  /// "2 rupaye kilo kam", "5 rupaye bag discount": how much a price moves, not
  /// the price. Not "62 rupaye kilo kam se kam 100 kilo".
  bool isChange(AmountSpan a) {
    final next = words.skip(a.last + 1).skipWhile((w) => w.inUnit || w.joins || _per.contains(w.text) || _money.contains(w.text)).take(2).toList();
    if (next.isEmpty || !next.first.isChange) return false;
    return next.length == 1 || !const {'se', 'से'}.contains(next.last.text);
  }

  /// False when the number just before [a] was not read as part of it ("1 lakh
  /// 20 hazaar rupaye", "65 se 70 rupaye"), so its value is not certain.
  bool isWhole(AmountSpan a) {
    var i = a.first - 1;
    if (i >= 0 && const {'se', 'to', 'से'}.contains(words[i].text)) i--;
    if (i < 0 || words[i].clause != words[a.first].clause) return true;
    final w = words[i];
    return _notNumbers.contains(w.text) || (w.count == null && !_multiplier.contains(w.text));
  }
}

const _multiple = r'(?:\s*(?:k|lakhs?|lac|crores?|thousand|hundred|hazaar|hazar)\b)?';
final _rupees = RegExp(
  '(₹|\\brs\\.?|\\binr\\b)\\s*(\\d[\\d,]*(?:\\.\\d+)?$_multiple)'
  '|(?<![\\w.,])(\\d[\\d,]*(?:\\.\\d+)?$_multiple)(\\s*(?:rupees?|rupaye|rs)\\b)?',
  caseSensitive: false,
);

/// The rupee amounts written in an English rewrite. A bare number counts only
/// when it is one of the [known] amounts and is not a number of units.
List<AmountSpan> rupeesIn(String text, Set<int> known) {
  final marked = <AmountSpan>[], bare = <AmountSpan>[];
  for (final m in _rupees.allMatches(text)) {
    final paise = parseAmountPaise(m[2] ?? m[3]!);
    if (paise == null) continue;
    final span = AmountSpan(m.start, m.end, paise);
    if (m[1] != null || m[4] != null) {
      marked.add(span);
    } else if (known.contains(paise)) {
      final next = _wordRe.matchAsPrefix(text.substring(m.end).trimLeft())?[0];
      if (next == null || !_units.containsKey(normaliseWord(next))) bare.add(span);
    }
  }
  return [
    ...marked,
    for (final b in bare)
      if (!marked.any((s) => s.paise == b.paise)) b,
  ];
}
