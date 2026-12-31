/// In-call tips: what the assistant says without being asked. On the phone
/// only: no model, no network, no writes.
///
/// One tip at a time, the most useful first:
///
/// 0. **Not what they said last time** ([AssistSource.changed]): a later date,
///    or other terms, than this Person gave before ([ChangedTerms]).
/// 1. **Their word** ([AssistSource.word]): a day is promised, and this
///    Person's earlier dates were kept or slipped ([WordRecord]).
/// 2. **Your day** ([AssistSource.busy]): the User already promised something
///    for that day.
/// 3. **Another price** ([AssistSource.topic]): a price is said, and someone
///    else quoted for the same thing.
/// 4. **Not said yet** ([AssistSource.terms]): a rate was given, and GST,
///    freight, delivery or payment never came up.
///
/// When the call is wrapping up and a price was said, one card comes before
/// all of these ([AssistSource.closing], [CallTerms]).
///
/// Live finals do not always prove who spoke ([LiveSpeaker.unsure]), so every
/// line states a fact that is true whoever said the words. When it is known,
/// their word is for a day they promise, and the User's day for a day the User
/// promises. Each is given once per Call.
library;

import '../dto/live.dart' show LastQuote;
import '../memory/database.dart';
import '../memory/values.dart';
import '../memory/word_record.dart';
import '../retrieval/quote_matcher.dart';
import '../retrieval/quote_words.dart';
import 'assist.dart';
import 'call_terms.dart';
import 'changed_terms.dart';
import 'live_sides.dart';

Set<String> _w(String words) => {for (final w in words.split(RegExp(r'\s+'))) if (w.isNotEmpty) normaliseWord(w)};

/// Something will be done.
final _willDo = _w(
  'bhejunga bhejungi bhejenge bhejega bhejwa bhijwa dunga dungi denge dega dedunga dedenge karunga karungi karenge karega '
  'jayega jayegi jayenge jayengi aayengi milengi jaega jaegi jaayega jaayenge aayega aayegi aayenge ayega pahunchega pahunchenge pahunch pahuncha milega milegi milenge payega payegi payenge paunga niklega niklegi '
  'pakka deliver delivered dispatch ready taiyar tayyar complete finish send pay will '
  'भेजूंगा भेजूंगी भेजेंगे भेजेगा दूंगा दूंगी देंगे देगा करूंगा करूंगी करेंगे करेगा जाएगा जाएगी जाएंगे जायेगा आएगा आएगी आएंगे '
  'पहुंच पहुंचेगा मिलेगा मिलेगी पक्का तैयार डिलीवर',
);

/// "Friday tak", "by Monday": a deadline on its own.
final _deadline = _w('tak by तक');

/// It already happened: "kal" is yesterday.
final _didIt = _w('tha thi gaya gayi gaye hua hui kiya bheja diya aaya mila was were yesterday sent था थी थे गया गई गए हुआ हुई किया भेजा दिया आया मिला');

/// A rate, rather than any amount.
final _rate = _w('rate rates price bhav bhaav daam keemat kimat quote quotation रेट भाव दाम कीमत कोटेशन');

final _closing = RegExp(
  r'\b(bye|rakhta hoon|rakhta hu|rakhti hoon|rakhte hain|baad mein baat|baat karte hain|talk to you later|call you later|thank you|dhanyavaad)\b'
  '|(रखता हूं|रखता हूँ|रखती हूं|रखती हूँ|बाद में बात|बात करते हैं|धन्यवाद)',
);

const _smallNumbers = {
  'ek': 1, 'do': 2, 'teen': 3, 'char': 4, 'chaar': 4, 'paanch': 5, 'panch': 5, 'chhe': 6, 'saat': 7, 'aath': 8, 'das': 10,
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'ten': 10,
  'एक': 1, 'दो': 2, 'तीन': 3, 'चार': 4, 'पांच': 5, 'पाँच': 5, 'सात': 7, 'दस': 10, //
};
final _dayCount = RegExp('(?<![\\p{L}\\p{M}\\p{N}])(${_smallNumbers.keys.join('|')})\\s+(din|days?|दिन)(?![\\p{L}\\p{M}])', unicode: true);

/// "30 din ka credit", "credit 30 din ka", "7 din ki warranty".
final _runsFor = RegExp(
  r'\d+[ -]?(?:din|days?)[’\x27]?(?: (?:ka|ki|ke|of|tak|का|की|के|तक))*(?: free)? (?:credit|udhaa?r|warranty|guarantee|क्रेडिट|उधार|वारंटी|गारंटी)(?![\p{L}\p{M}])'
  r'|(?<![\p{L}\p{M}])(?:credit|udhaa?r|क्रेडिट|उधार)(?: [\p{L}\p{M}]+){0,2} \d+[ -]?(?:din|days?)(?! (?:mein|me|में|baad|tak))(?![\p{L}\p{M}])',
  unicode: true,
);

final _clauseEnd = RegExp(r'(?<=[;!?।\n]|[,.](?!\d))');
final _valid = _w('valid validity वैलिड वैध');
final _offer = _w('offer scheme ऑफर स्कीम');
final _paper = _w('quote quotation list कोटेशन लिस्ट');
final _does = _w('de bhej kar bata sakta sakti sakte confirm दे भेज कर बता सकता सकते');
final _stands = _w('hai hain rahega rahegi rahenge same fix fixed lock locked chalega chalegi lagu है हैं रहेगा रहेगी चलेगा लागू');

/// "Yeh rate Friday tak valid hai", "offer kal tak hai": until when a price
/// stands. "Rate list Friday tak" and "rate Friday tak bhej dunga" are not.
bool _isValidity(String clause) {
  final words = assistTokens(clause);
  if (words.any(_valid.contains)) return true;
  return words.any(_deadline.contains) &&
      words.any((w) => _rate.contains(w) || _offer.contains(w)) &&
      words.any(_stands.contains) &&
      !words.any((w) => _willDo.contains(w) || _does.contains(w) || _paper.contains(w));
}

/// The IST day a promise is made for in [text] ("Friday tak bhej dunga"), or
/// null: no day, a question, a refusal, or something already done.
DateTime? promisedDay(String text, {required int nowMs}) {
  // Numbers first: "do din mein" is two days, not the question word "do".
  final said = cleanText(text).toLowerCase().replaceAllMapped(_dayCount, (m) => '${_smallNumbers[m[1]]} din').replaceAll('दिन', 'din');
  if (isAssistQuestion(said)) return null;
  // How long a price or credit runs is not a day for anything.
  final rest = said.replaceAll(_runsFor, ' ').split(_clauseEnd).where((c) => !_isValidity(c)).join();
  final words = assistTokens(rest);
  if (words.any(_didIt.contains)) return null;
  // "kal rate badh jayega" promises nothing.
  final deadline = words.any(_deadline.contains);
  if (!deadline && (!words.any(_willDo.contains) || words.any(_rate.contains))) return null;
  // "Sun, main bhej dunga": listen, not Sunday.
  return resolveDuePhrase(rest.replaceAll(RegExp(r'\bsun\b'), ''), nowMs);
}

/// The terms a quote needs, and the words that show one came up.
const _terms = <(String, String)>[
  ('GST', r'\b(gst|tax)\b|जीएसटी|टैक्स'),
  ('freight', r'\b(freight|transport\w*|bhada|bhaada|kiraya|loading|free delivery|delivery charges?|delivery free|ex[- ]?factory)\b|भाड़ा|किराया|ट्रांसपोर्ट'),
  ('delivery time', r'\b(deliver\w*|dispatch\w*|pahunch\w*|lead time)\b|डिलीवरी|पहुंच|पहुँच'),
  ('payment terms', r'\b(advance|payment|credit|udhaa?r|cash|cheque|token)\b|एडवांस|पेमेंट|उधार|भुगतान'),
];

class InCallTips {
  InCallTips(this._m, {required this.personId, required this.callId});

  final MemoryDatabase _m;
  final int personId;
  final int callId;

  /// Finals after a rate before "not said yet" may show, unless the call is
  /// closing.
  static const termsAfterFinals = 4;

  final _given = <String>{};
  final _heard = <String>{};
  int? _finalsSinceRate;
  QuoteMatcher? _others;
  ChangedTerms? _changes;
  late final _said = CallTerms(_m, personId: personId);

  /// What the closing card said when it was shown.
  String? _closedWith;
  String? _closingState;

  /// How much earlier talk can name what a day or a term is for.
  static const topicMs = 30000;

  /// The last [topicMs] of finals, and whether [next] has looked at them:
  /// "Monday tak bhej dunga" and "theek hai" can come before one [next].
  final _recent = <({String text, LiveSpeaker who, int atMs})>[];
  var _unread = 0;

  /// Memory changed (a new commit, or a Person erased): read it again.
  void refresh() {
    _others = null;
    _changes = null;
  }

  /// The verified last rate for the price in the next [hear].
  void rateWas(LastQuote quote) => _said.rateWas(quote);

  /// Every final segment, in order, before [next]. [atMs] is any steady clock.
  void hear(String text, {LiveSpeaker who = LiveSpeaker.unsure, int atMs = 0, int? nowMs}) {
    _recent.removeWhere((r) => atMs - r.atMs > topicMs);
    if (_said.hear(text, earlier: [for (final r in _recent) r.text], who: who, atMs: atMs, nowMs: nowMs)) _heard.add('delivery time');
    _recent.add((text: text, who: who, atMs: atMs));
    _unread++;
    final said = cleanText(text).toLowerCase();
    for (final (name, words) in _terms) {
      if (RegExp(words).hasMatch(said)) _heard.add(name);
    }
    if (_finalsSinceRate case final n?) _finalsSinceRate = n + 1;
    if (liveUnit(text) != null || (assistTokens(said).any(_rate.contains) && _hasPrice(text))) _finalsSinceRate ??= 0;
  }

  static bool _hasPrice(String text) => RegExp(r'\d').hasMatch(cleanText(text)) || extractNumbers(text).isNotEmpty;

  /// The tip for the latest final, or null. [slotEmpty] is false while an
  /// answer is showing: only a fact about the words just said replaces it.
  /// The caller shows it, then calls [given].
  AssistAnswer? next(String text, {List<String> earlier = const [], required int nowMs, required bool slotEmpty,
      LiveSpeaker who = LiveSpeaker.unsure}) {
    final unread = _recent.sublist((_recent.length - _unread).clamp(0, _recent.length));
    final changed = _changed(nowMs);
    if (unread.any((r) => _said.closes(r.text, r.atMs))) {
      final card = _closingCard();
      if (card != null) return card;
    }
    if (changed != null) return changed;
    final day = promisedDay(text, nowMs: nowMs);
    for (final find in [
      if (day != null && who != LiveSpeaker.user) () => _word(day),
      if (day != null && who != LiveSpeaker.them) () => _busy(day),
      () => _otherPrice(text, earlier),
      if (slotEmpty) () => _notSaid(text),
    ]) {
      final tip = find();
      if (tip != null && !_given.contains(_keyOf(tip))) return tip;
    }
    return null;
  }

  void given(AssistAnswer tip) {
    _given.add(_keyOf(tip));
    if (tip.source == AssistSource.closing) {
      _closedWith = _closingState;
      // The card asked about them.
      _given.add(AssistSource.terms.name);
    }
  }

  List<String> get _missing => [
    for (final (name, _) in _terms)
      if (!_heard.contains(name)) name,
  ];

  /// Once, and again only when something it says has changed since.
  AssistAnswer? _closingCard() {
    final card = _said.card(_missing);
    if (card == null || card.state == _closedWith) return null;
    _closingState = card.state;
    return AssistAnswer(
      source: AssistSource.closing,
      text: 'Before you hang up',
      lines: card.lines,
      spoken: card.missing.isEmpty ? null : 'Ask about ${_list(card.missing)}.',
    );
  }

  static String _list(List<String> names) =>
      names.length == 1 ? names.single : '${names.take(names.length - 1).join(', ')} and ${names.last}';

  /// Their word and the missing terms once per Call; a day or a price once
  /// for each different one.
  static String _keyOf(AssistAnswer a) => switch (a.source) {
    AssistSource.word || AssistSource.terms => a.source.name,
    _ => a.key,
  };

  /// The newest unread line of theirs that changes something. The User's own
  /// words never do.
  AssistAnswer? _changed(int nowMs) {
    final from = _recent.length - _unread;
    _unread = 0;
    for (var i = _recent.length - 1; i >= 0 && i >= from; i--) {
      final line = _recent[i];
      if (line.who == LiveSpeaker.user) continue;
      final c = (_changes ??= ChangedTerms(_m, personId: personId, callId: callId))
          .check(line.text, earlier: [for (final r in _recent.take(i)) r.text], nowMs: nowMs);
      if (c == null) continue;
      _said.changed(c);
      final later = c.daysLater == null ? '' : ' ${WordRecord.days(c.daysLater!)} later.';
      final tip = AssistAnswer(
        source: AssistSource.changed,
        text: 'Last time: ${c.last}',
        detail: 'Now: ${c.now}.$later',
        sourceAtMs: c.calledAtMs,
        callId: c.callId,
        atMs: c.atMs,
        heading: c.about,
        promiseId: c.promiseId,
        // In the ear only when it is certain that they said it.
        spoken: line.who == LiveSpeaker.them ? spokenLine('Last time they said ${c.last}. Now ${c.now}.') : null,
      );
      if (!_given.contains(_keyOf(tip))) return tip;
    }
    return null;
  }

  AssistAnswer? _word(DateTime day) {
    final r = wordRecordFor(_m, personId);
    if (r == null || !r.enough) return null;
    if (!r.oftenLate) return AssistAnswer(source: AssistSource.word, text: r.line);
    final plan = endOfIstDayMs(day.add(Duration(days: r.usualDaysLate)));
    return AssistAnswer(
      source: AssistSource.word,
      text: r.line,
      detail: 'Plan for ${formatDayWithWeekday(plan)}, not ${formatDayWithWeekday(endOfIstDayMs(day))}.',
      spoken: 'Late ${r.late} of the last ${r.known} times, usually by ${WordRecord.days(r.usualDaysLate)}. '
          'Plan for ${formatDayWithWeekday(plan)}.',
    );
  }

  AssistAnswer? _busy(DateTime day) {
    final end = endOfIstDayMs(day);
    final rows = _m.db.select(
      'SELECT p.id, p.what, p.call_id FROM promise p JOIN call c ON c.id = p.call_id '
      "WHERE p.owed_by = 'user' AND p.status = 'open' AND p.call_id <> ?1 AND p.due_at > ?2 AND p.due_at <= ?3 "
      'AND (p.user_confirmed = 1 OR (p.confidence >= 0.6 AND p.needs_review = 0)) '
      'AND EXISTS (SELECT 1 FROM call now WHERE now.id = ?1 '
      'AND (now.is_replay = 1 OR (c.is_sample = now.is_sample AND c.is_replay = 0))) ORDER BY p.due_at, p.id',
      [callId, end - 86400000, end],
    );
    if (rows.isEmpty) return null;
    final n = rows.length, when = formatDayWithWeekday(end);
    final things = [
      for (final r in rows.take(2)) '${r['what']} (${personOfCall(_m, r['call_id'] as int) ?? 'Unsaved person'})',
    ];
    return AssistAnswer(
      source: AssistSource.busy,
      text: n == 1 ? 'You already promised something for $when' : 'You already promised $n things for $when',
      detail: '${things.join(' · ')}${n > 2 ? ' · ${n - 2} more' : ''}',
      spoken: 'You already have ${n == 1 ? 'a promise' : '$n promises'} for $when.',
    );
  }

  AssistAnswer? _otherPrice(String text, List<String> earlier) {
    final matcher = _others ??= QuoteMatcher.others(_m, personId: personId, callId: callId);
    final r = matcher.onPrice(text, earlier: earlier);
    if (r.paise == null) return null;
    final live = liveGrades(text, earlier);
    final fits = [
      for (final q in r.quotes)
        // Another size or grade, or another unit, is another thing.
        if (!gradesConflict(live, gradesIn(q.line ?? '')) && (r.unit == null || q.unit == null || r.unit == q.unit)) q,
    ]..sort((a, b) => a.amountPaise.compareTo(b.amountPaise));
    if (fits.isEmpty) return null;
    // Prices per different things have no lowest: take the latest instead.
    final sameUnit = {for (final q in fits) q.unit}.length == 1 && fits.first.unit != null;
    if (!sameUnit) fits.sort((a, b) => b.calledAtMs.compareTo(a.calledAtMs));
    final best = fits.first;
    final who = personOfCall(_m, best.callId);
    if (who == null) return null;
    final per = best.unit == null ? '' : ' per ${best.unit}';
    final price = '${formatRupees(best.amountPaise)}$per';
    String? gap;
    if (best.unit != null && best.unit == r.unit) {
      final d = r.paise! - best.amountPaise;
      gap = d == 0 ? 'The same price.' : '${formatRupees(d.abs())}$per ${d > 0 ? 'less' : 'more'}.';
    }
    final lower = gap != null && best.amountPaise < r.paise!;
    return AssistAnswer(
      source: AssistSource.topic,
      text: '$who: $price',
      detail: gap == null ? 'Check the unit and GST.' : '$gap Check GST and freight.',
      sourceAtMs: best.calledAtMs,
      callId: best.callId,
      atMs: best.atMs,
      // In the ear only when it helps right now: someone is cheaper.
      spoken: lower ? spokenLine('$who quoted $price on ${AssistAnswer.dayOf(best.calledAtMs)}. That is less.') : null,
    );
  }

  AssistAnswer? _notSaid(String text) {
    final since = _finalsSinceRate;
    if (since == null) return null;
    // With a price, the closing card asks instead.
    final closing = !_said.priced && _closing.hasMatch(cleanText(text).toLowerCase());
    if (!closing && since < termsAfterFinals) return null;
    final missing = _missing;
    if (missing.isEmpty) return null;
    return AssistAnswer(
      source: AssistSource.terms,
      text: 'Not said yet: ${missing.join(', ')}',
      detail: 'Ask before you hang up.',
      spoken: 'Ask about ${_list(missing)}.',
    );
  }
}
