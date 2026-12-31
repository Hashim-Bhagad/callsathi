/// "Last time: ₹62 per sq ft": when a live final segment says a price, finds
/// what this Person last quoted for the same thing.
///
/// On the phone only: plain SQLite reads and Dart, no model and no network.
/// The Person's past amounts are read once per Call, on the first segment that
/// says an amount. A wrong comparison is worse than none, so every doubt ends
/// in no result:
///
/// 1. The amount must be a price. Balances, advances, payments, bills and
///    discounts never match, live or past, unless they carry a "per X" unit.
/// 2. Its topic is the words of its own clause, else the nearest earlier
///    sentence that names something. A price or demand sentence that names
///    something else stops the search.
/// 3. One shared word is enough when it names the item (an item entity or a
///    keyword of the past Passage). Otherwise two distinct shared words.
/// 4. "per sq ft" never matches "per box", nor a rate a total. When the units
///    do not settle it, amounts over [maxRatio] apart are different things.
/// 5. A past Passage with several amounts or items counts only when the
///    words around the amount tie it to the item. If the best match is
///    unclear, nothing is shown, rather than an older price as "last time".
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../dto/enums.dart';
import '../dto/live.dart';
import '../memory/database.dart';
import '../trust/chips.dart';
import 'quote_words.dart';

/// What one final segment means for the quote on screen. [priced] is false
/// when it says no price at all: the quote on screen still stands. A price
/// without a [quote] is about something else, so the old quote must go.
/// [byUser]: only the User said that amount, so it is no rate of theirs.
typedef QuoteCheck = ({bool priced, LastQuote? quote, bool byUser});

/// The price just said, and what each other Person last quoted for the same
/// thing. [paise] is null when no price was said.
typedef OtherQuotes = ({int? paise, String? unit, List<LastQuote> quotes});

class QuoteMatcher {
  QuoteMatcher(this._m, {required this.personId, required this.callId}) : _others = false;

  /// Reads every Person but [personId], over the last [othersDays] days. A
  /// real call never meets Sample or replay Memory.
  QuoteMatcher.others(this._m, {required this.personId, required this.callId}) : _others = true;

  final bool _others;

  /// Another supplier's price older than this is not today's market.
  static const othersDays = 60;

  final MemoryDatabase _m;
  final int personId;

  /// The current Call, never compared with itself.
  final int callId;

  /// How much earlier talk can name what a bare price is for.
  static const topicSeconds = 30;

  /// Without matching units, prices further apart than this are a rate and a
  /// total, or two different things.
  static const maxRatio = 4;

  /// Past Passages with an amount, newest first. A cap for very long histories.
  static const maxPassages = 300;

  late final List<_PastPassage> _past = _load();
  late final List<Term> _knownItems = [for (final p in _past) ...p.items.expand((i) => i)];

  late final List<Term> _names = [
    for (final r in _m.db.select('SELECT display_name, aliases_json FROM person WHERE id = ?', [personId]))
      for (final w in Talk(cleanText('${r['display_name'] ?? ''} ${r['aliases_json']}'), const []).words) w.term,
  ];

  /// [text] is the new final segment, [earlier] the final segments of the last
  /// [topicSeconds] before it, oldest first.
  QuoteCheck onFinalSegment(String text, {List<String> earlier = const []}) {
    final talk = _talk(text, earlier);
    if (talk == null) return (priced: false, quote: null, byUser: false);
    var priced = false;
    // The last price said is the one on the table.
    for (final amount in talk.amounts.reversed) {
      final check = _check(talk, amount);
      if (check.quote != null) return check;
      priced |= check.priced;
    }
    return (priced: priced, quote: null, byUser: false);
  }

  /// For [QuoteMatcher.others]: one quote per Person, their latest, for the
  /// last price in [text].
  OtherQuotes onPrice(String text, {List<String> earlier = const []}) {
    final talk = _talk(text, earlier);
    for (final amount in talk?.amounts.reversed ?? const <AmountSpan>[]) {
      final basis = talk!.basis(amount, talk.ownWords(amount));
      final unit = basis.perUnit == null ? null : unitLabels[basis.perUnit];
      final r = _findAll(talk, amount);
      if (!r.priced) continue;
      final byPerson = <int, _Found>{};
      for (final f in r.found) {
        final p = f.passage.personId, last = byPerson[p];
        if (last == null || f.passage.startedAt > last.passage.startedAt) byPerson[p] = f;
      }
      return (
        paise: amount.paise,
        unit: unit,
        quotes: [
          for (final f in byPerson.values)
            if (f.amount case final a? when !a.byUser) _quoteOf(f, a, amount.paise),
        ],
      );
    }
    return (paise: null, unit: null, quotes: const []);
  }

  /// [text] with its amounts marked, so "65 rupaye" is not a count.
  static Talk talkOf(String text) => _talk(text, const []) ?? Talk(cleanText(text), const []);

  static Talk? _talk(String text, List<String> earlier) {
    final said = cleanText(text);
    final chips = [
      for (final c in ChipExtractor.extract(said, nowMs: 0))
        if (c.kind == EntityKind.amount && c.valueNum != null) c,
    ];
    if (chips.isEmpty) return null;
    final before = [for (final s in earlier) cleanText(s)].join('\n');
    final offset = before.isEmpty ? 0 : before.length + 1;
    final spans = <AmountSpan>[];
    for (final c in chips) {
      final at = amountAt(said, c.rawText, taken: (start, end) => spans.any((s) => s.start < offset + end && offset + start < s.end));
      if (at >= 0) spans.add(AmountSpan(offset + at, offset + at + c.rawText.length, (c.valueNum! * 100).round()));
    }
    return Talk(before.isEmpty ? said : '$before\n$said', spans);
  }

  /// The past Passages that price the same thing, best match first.
  ({bool priced, List<_Found> found}) _findAll(Talk talk, AmountSpan amount) {
    final own = talk.ownWords(amount);
    final basis = talk.basis(amount, own);
    if (basis.perUnit == null && talk.isPayment(amount, own)) return (priced: false, found: const []);
    // "1 lakh 20 hazaar" read as 20,000: compare nothing.
    if (!talk.isWhole(amount)) return (priced: true, found: const []);
    final found = <_Found>[];
    var payment = false;
    for (final p in _past) {
      final topic = _topic(talk, amount, own, p, rate: basis.perUnit != null);
      if (topic == null) continue;
      if (topic.payment) {
        payment = true;
        continue;
      }
      final hit = _compare(p, amount.paise, basis, talk.quantityIn(topic.words), topic);
      if (hit != null) found.add(hit);
    }
    if (found.isEmpty) return (priced: !payment, found: const []);
    // Best match, then the most recent call, then the latest words in it.
    found.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byCall = b.passage.startedAt.compareTo(a.passage.startedAt);
      return byCall != 0 ? byCall : b.atMs.compareTo(a.atMs);
    });
    return (priced: true, found: found);
  }

  QuoteCheck _check(Talk talk, AmountSpan amount) {
    final (:priced, :found) = _findAll(talk, amount);
    if (found.isEmpty) return (priced: priced, quote: null, byUser: false);
    const miss = (priced: true, quote: null, byUser: false);
    final best = found.first, past = best.amount;
    if (past == null) return miss;
    // The User's own counter-offer is not what this Person quoted.
    final theirs = [
      for (final f in found)
        if (f.passage.callId == best.passage.callId && f.amount?.byUser == false) f.amount!.paise,
    ];
    if (past.byUser && (past.refused || theirs.any((p) => p != past.paise))) return miss;
    return (priced: true, quote: _quoteOf(best, past, amount.paise), byUser: past.byUser && theirs.isEmpty);
  }

  static LastQuote _quoteOf(_Found f, _PastAmount past, int paise) => LastQuote(
    callId: f.passage.callId,
    calledAtMs: f.passage.startedAt,
    atMs: f.atMs,
    amountPaise: past.paise,
    unit: past.basis.perUnit == null ? null : unitLabels[past.basis.perUnit],
    line: f.passage.lineFor(past.paise),
    same: past.paise == paise,
  );

  /// What [amount] is about, as far as [p] goes: the words it shares with
  /// [p], found in the amount's own clause or the nearest sentence before it.
  _Topic? _topic(Talk talk, AmountSpan amount, List<Word> own, _PastPassage p, {required bool rate}) {
    final weak = <String>{};
    for (final (i, words) in [own, ...talk.sentencesBefore(amount)].indexed) {
      if (i > 0 && !rate && words.any((w) => w.isPayment)) return const _Topic(payment: true);
      // "Ramesh bhai, 68 rupaye": a name is not an item, unless it is
      // ("Ramesh Tiles").
      final content = [
        for (final w in words)
          if (w.isContent && (p.names(w.term) || !_names.any(w.term.same))) w,
      ];
      if (content.isEmpty) continue;
      final naming = [for (final w in content) if (p.names(w.term)) w];
      if (naming.isNotEmpty) {
        // "tile aur cement ka rate?" then one price: whose is it?
        if (i > 0 && _isList(words)) return null;
        if (_otherThing(words, naming, p)) return null;
        return _Topic(words: {...own, ...words}.toList(), naming: {for (final w in naming) w.term.stem: w.term}.values.toList());
      }
      final shared = {for (final w in content) if (p.mentions(w.term)) w.term.stem};
      weak.addAll(shared);
      if (weak.length >= 2) return _Topic(words: {...own, ...words}.toList());
      // It names something else, with a price or an order: not this item.
      final aboutThis = i == 0 || words.any((w) => w.isPrice || w.isDemand || w.amount != null);
      if (shared.isEmpty && (aboutThis || content.any((w) => _knownItems.any(w.term.same)))) return null;
    }
    return null;
  }

  static bool _isList(List<Word> words) => {for (final w in words) if (w.isContent) w.clause}.length > 1 && words.any((w) => w.joins);

  /// "wall tile" is not "floor tiles", and "bathroom tile" is not "bathroom
  /// renovation": the phrase around the shared word says something the past
  /// Passage never does, and no item of it is named in full.
  static bool _otherThing(List<Word> words, List<Word> naming, _PastPassage p) {
    for (final hit in naming) {
      final phrase = <Term>[hit.term];
      final at = words.indexOf(hit);
      for (final step in const [-1, 1]) {
        for (var i = at + step; i >= 0 && i < words.length; i += step) {
          final w = words[i];
          if (w.index != words[i - step].index + step || w.clause != hit.clause || !(w.isContent || w.links)) break;
          if (w.isContent) phrase.add(w.term);
        }
      }
      if (phrase.every(p.mentions)) continue;
      final items = [for (final item in p.items) if (item.any(hit.term.same)) item];
      if (items.every((item) => item.any((t) => !phrase.any(t.same)))) return true;
    }
    return false;
  }

  /// The amount of [p] to compare, a [_Found] without one when it is unclear
  /// which amount is meant, or null when [p] is about something else.
  _Found? _compare(_PastPassage p, int paise, PriceBasis basis, ({num count, String unit})? asked, _Topic topic) {
    final live = basis.perUnit == null && basis.quantity == null && asked != null
        ? PriceBasis(quantity: asked, total: true)
        : basis;
    final extras = {for (final w in topic.words) if (w.isExtra) w.term.stem};
    final amounts = <_PastAmount>[];
    var unclear = false;
    for (final a in p.amounts) {
      if (!_comparable(live, paise, a)) continue;
      // Delivery or fitting charges compare only with each other.
      if (extras.isEmpty != a.extras.isEmpty || (extras.isNotEmpty && extras.intersection(a.extras).isEmpty)) continue;
      final owns = topic.naming.isEmpty ? (p.isSimple ? true : null) : p.belongs(a, topic.naming);
      if (owns == false) continue;
      unclear |= owns == null;
      amounts.add(a);
    }
    if (amounts.isEmpty) return null;
    unclear |= {for (final a in amounts) a.paise}.length > 1;
    return _Found(p, unclear ? null : amounts.last, amounts.last.tMs ?? p.startMs, topic.naming.length);
  }

  static bool _comparable(PriceBasis live, int paise, _PastAmount past) {
    final a = live.perUnit, b = past.basis.perUnit;
    if (a != null && b != null) return a == b;
    if ((a != null && past.basis.total) || (b != null && live.total)) return false;
    // "₹12,000 for 20 boxes" says nothing about another number of boxes.
    final q = past.basis.quantity;
    if (q != null && q != live.quantity) return false;
    return paise <= past.paise * maxRatio && past.paise <= paise * maxRatio;
  }

  List<_PastPassage> _load() {
    final rows = _m.db.select(
      'SELECT p.id, p.call_id, c.person_id, p.turn_from, p.t_start_ms, p.text_original, p.rewrite_en, p.keywords_en, c.started_at '
      'FROM passage p JOIN call c ON c.id = p.call_id '
      'WHERE ${_others ? othersCalls(othersDays) : 'c.person_id = ?1'} AND c.id <> ?2 AND EXISTS '
      "(SELECT 1 FROM entity e WHERE e.passage_id = p.id AND e.kind = 'amount' AND e.unit = 'paise' AND e.value_num > 0) "
      'ORDER BY c.started_at DESC, p.id DESC LIMIT ?3',
      [personId, callId, maxPassages],
    );
    if (rows.isEmpty) return const [];
    final entities = <int, List<Row>>{};
    for (final e in _m.db.select(
      'SELECT e.passage_id, e.kind, e.raw_text, e.value_num, e.turn_idx, e.t_ms, t.speaker, '
      "(SELECT n.text_original FROM turn n WHERE n.call_id = e.call_id AND n.idx > e.turn_idx AND n.speaker = 'other' "
      'ORDER BY n.idx LIMIT 1) AS reply FROM entity e '
      'LEFT JOIN turn t ON t.call_id = e.call_id AND t.idx = e.turn_idx '
      "WHERE e.passage_id IN (SELECT value FROM json_each(?)) AND (e.kind = 'item' OR "
      "(e.kind = 'amount' AND e.unit = 'paise' AND e.value_num > 0)) ORDER BY e.t_ms, e.id",
      [jsonEncode([for (final r in rows) r['id']])],
    )) {
      entities.putIfAbsent(e['passage_id'] as int, () => []).add(e);
    }
    return [for (final r in rows) _PastPassage(r, entities[r['id']] ?? const [])];
  }
}

/// SQL for the calls `c` of every Person but ?1 that the live Call ?2 may be
/// compared with: recent ones, and never Sample or replay Memory on a real call.
String othersCalls(int days) =>
    'c.person_id <> ?1 AND EXISTS (SELECT 1 FROM call now WHERE now.id = ?2 '
    'AND c.started_at >= now.started_at - ${days * 86400000} '
    'AND (now.is_replay = 1 OR (c.is_sample = now.is_sample AND c.is_replay = 0)))';

class _Topic {
  const _Topic({this.words = const [], this.naming = const [], this.payment = false});
  final List<Word> words;

  /// Shared words that name the item. Empty: two weaker shared words.
  final List<Term> naming;
  final bool payment;
}

class _Found {
  _Found(this.passage, this.amount, this.atMs, this.score);
  final _PastPassage passage;

  /// Null when the Passage fits but not which of its amounts.
  final _PastAmount? amount;
  final int atMs;
  final int score;
}

final _no = RegExp(
  r'^\W*(?:(?:are|arre|sorry|sir|ji|bhai|bhaiya|sahab)\W+)*(?:nahi|nahin|no)\b(?! (?:problem|issue|worries))'
  r'|\b(?:nahi|nahin) (?:ho|hoga|hogi|payega|paega|banega|chalega|padta|padega|parta|milega|de|kar|bech|possible|sakta|sakte)\b'
  r'|\b(?:hoga|ho|padta|chalega|milega|banega) (?:nahi|nahin)\b'
  r"|\b(?:not possible|too low|cannot|can['’]?t|won['’]?t|no way|impossible|mushkil)\b"
  r'|^[^\p{L}\p{N}]*(?:(?:अरे|सर|जी|भाई|सॉरी)[^\p{L}\p{N}]+)*(?:नहीं|नही)(?![\p{L}\p{M}])'
  r'|(?:नहीं|नही) (?:हो|होगा|होगी|पाएगा|बनेगा|चलेगा|पड़ता|पड़ेगा|मिलेगा|दे|कर|सकता|सकते)(?![\p{L}\p{M}])|मुश्किल',
  unicode: true,
);
final _yes = RegExp(
  r'\b(?:theek hai|thik hai|theek h|ok|okay|done|final|pakka|agreed|deal|fine|chalega|chalo|le lo|le jao|le lijiye|kar denge|de denge|kar dunga|de dunga)\b'
  r'|\bkoi (?:\w+ )?(?:nahi|nahin)\b|ठीक है|ओके|पक्का|फाइनल|चलेगा|चलो|ले लो|ले जाओ|कर देंगे|दे देंगे|कर दूंगा|दे दूंगा|कोई (?:[\p{L}\p{M}]+ )?नहीं',
  unicode: true,
);

/// Whether [reply] turns down the price just offered: "nahi bhai, nahi hoga".
/// With a yes in it too ("koi baat nahi, theek hai") it does not.
bool refusesOffer(String reply) {
  final said = cleanText(reply).toLowerCase();
  return _no.hasMatch(said) && !_yes.hasMatch(said.replaceAll(RegExp(r'(?:nahi|nahin) chalega|chalega (?:nahi|nahin)|नहीं चलेगा'), ''));
}

class _PastAmount {
  _PastAmount(this.paise, this.tMs, this.byUser, this.refused, this.basis, this.extras, this.places);
  final int paise;
  final int? tMs;
  final bool byUser;

  /// The User offered it and the Other party's next words say no.
  final bool refused;
  final PriceBasis basis;
  final Set<String> extras;

  /// Where it was said: in the original words and in the English rewrite.
  final List<(Talk, AmountSpan)> places;
}

/// One past Passage that holds at least one amount.
class _PastPassage {
  _PastPassage(Row r, List<Row> entities)
    : callId = r['call_id'] as int,
      personId = r['person_id'] as int,
      startedAt = r['started_at'] as int,
      startMs = r['t_start_ms'] as int,
      rewrite = cleanText(r['rewrite_en'] as String? ?? '') {
    for (final e in entities) {
      if (e['kind'] != 'item') continue;
      final item = [for (final w in Talk(cleanText(e['raw_text'] as String), const []).words) if (w.isContent) w.term];
      // "tiles" and "vitrified tiles" in one Passage are the same item.
      if (item.isEmpty || items.any((i) => i.every((t) => item.any(t.same)) || item.every((t) => i.any(t.same)))) {
        final i = items.indexWhere((i) => i.length < item.length && i.every((t) => item.any(t.same)));
        if (i >= 0) items[i] = item;
        continue;
      }
      items.add(item);
    }
    _keywords = [
      for (final w in Talk(cleanText(r['keywords_en'] as String? ?? ''), const []).words)
        if (w.isContent) w.term,
    ];
    final original = cleanText(r['text_original'] as String);
    final lines = original.split('\n');
    final found = [for (final e in entities) if (e['kind'] == 'amount') e];
    final saidAt = <AmountSpan?>[];
    for (final e in found) {
      final raw = cleanText(e['raw_text'] as String);
      final line = (e['turn_idx'] as int? ?? -1) - (r['turn_from'] as int);
      var from = 0;
      for (var i = 0; i < line && i < lines.length; i++) {
        from += lines[i].length + 1;
      }
      var at = amountAt(original, raw, from: line < 0 || from > original.length ? 0 : from);
      if (at < 0) at = amountAt(original, raw);
      saidAt.add(at < 0 ? null : AmountSpan(at, at + raw.length, (e['value_num'] as num).round()));
    }
    final spoken = Talk(original, [for (final s in saidAt) ?s]);
    // The same amount stored twice is one place in the words. Words with no
    // number the reader knows ("पन्नास रुपये") are no place.
    AmountSpan? marked(AmountSpan? s) =>
        s == null || s.first >= 0
        ? s
        : spoken.amounts.where((a) => a.paise == s.paise && a.start < s.end && s.start < a.end).firstOrNull;
    final english = Talk(rewrite, rupeesIn(rewrite, {for (final e in found) (e['value_num'] as num).round()}));
    _all = {for (final w in [...spoken.words, ...english.words]) if (w.isContent) w.term.stem: w.term}.values.toList();
    for (final (i, e) in found.indexed) {
      final paise = (e['value_num'] as num).round();
      final places = [
        if (marked(saidAt[i]) case final s?) (spoken, s),
        for (final s in english.amounts)
          if (s.paise == paise) (english, s),
      ];
      final bases = <PriceBasis>[], extras = <String>{};
      var payment = false;
      for (final (talk, span) in places) {
        final own = talk.ownWords(span);
        final basis = talk.basis(span, own);
        bases.add(basis);
        extras.addAll([for (final w in own) if (w.isExtra) w.term.stem]);
        payment |= talk.followsPayment(span, own);
      }
      final basis = PriceBasis.agreed(bases);
      if (payment && basis.perUnit == null) continue;
      final byUser = e['speaker'] == 'user';
      amounts.add(_PastAmount(paise, e['t_ms'] as int?, byUser, byUser && refusesOffer(e['reply'] as String? ?? ''), basis, extras, places));
    }
  }

  final int callId;
  final int personId;
  final int startedAt;
  final int startMs;
  final String rewrite;

  /// The content words of each distinct item entity.
  final items = <List<Term>>[];
  final amounts = <_PastAmount>[];
  late final List<Term> _keywords;
  late final List<Term> _all;

  /// One price and at most one item: they belong together.
  bool get isSimple => items.length <= 1 && {for (final a in amounts) a.paise}.length <= 1;

  bool names(Term t) => _keywords.any(t.same) || items.any((i) => i.any(t.same));
  bool mentions(Term t) => names(t) || _all.any(t.same);

  /// Whether [a] is the price of what [topic] names: null when the words
  /// around it do not say.
  bool? belongs(_PastAmount a, List<Term> topic) {
    if (isSimple) return true;
    var yes = false, no = false;
    for (final (talk, span) in a.places) {
      final own = [for (final w in talk.ownWords(span)) if (w.isContent && names(w.term)) w.term];
      var near = own;
      if (near.isEmpty) {
        // With several amounts, only its own clause can tell them apart.
        if ({for (final x in amounts) x.paise}.length > 1 && items.length > 1) continue;
        for (final words in talk.sentencesBefore(span)) {
          near = [for (final w in words) if (w.isContent && names(w.term)) w.term];
          if (near.isNotEmpty) break;
        }
      }
      if (near.isEmpty || items.where((i) => i.any((t) => near.any(t.same))).length > 1) continue;
      // Another name for the item (a keyword, or the other script) is not
      // proof of another item.
      if (near.any((n) => topic.any(n.same))) {
        yes = true;
      } else if (items.any((i) => i.any((t) => near.any(t.same))) && items.any((i) => i.any((t) => topic.any(t.same)))) {
        no = items.where((i) => i.any((t) => near.any(t.same) || topic.any(t.same))).length > 1 || no;
      }
    }
    return yes == no ? null : yes;
  }

  /// The sentence of the English rewrite that says [paise], at most 120
  /// characters.
  String? lineFor(int paise) {
    if (rewrite.trim().isEmpty) return null;
    final line = rewrite
        .split(RegExp(r'(?<=[.!?])\s+(?=[A-Z₹"])'))
        .where((s) => rupeesIn(s, {paise}).any((a) => a.paise == paise))
        .firstOrNull;
    if (line == null) return null;
    final runes = line.trim().runes;
    return runes.length <= 120 ? line.trim() : '${String.fromCharCodes(runes.take(117)).trimRight()}...';
  }
}
