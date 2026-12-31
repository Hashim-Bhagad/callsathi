/// "Before you hang up": the terms said on this call, item by item, for one
/// short card when it is wrapping up.
///
/// On the phone only, kept for the length of the call and never stored: the
/// summary after the call does that job from the whole recording. The card
/// says "Said", never "Agreed": the app cannot know that both sides did.
library;

import 'dart:convert' show jsonEncode;

import '../dto/live.dart' show LastQuote;
import '../memory/database.dart';
import '../memory/values.dart' show formatRupees;
import '../retrieval/quote_matcher.dart';
import '../retrieval/quote_words.dart';
import 'assist.dart' show isAssistQuestion;
import 'changed_terms.dart';
import 'live_sides.dart';

/// Words that end a call.
final _bye = RegExp(
  r'\b(bye|rakhta hoon|rakhta hu|rakhta hun|rakhti hoon|rakhti hu|rakhte hain|baad mein baat|baat karte hain|talk to you later|call you later)\b'
  '|(रखता हूं|रखता हूँ|रखती हूं|रखती हूँ|बाद में बात|बात करते हैं)',
);

/// Said in the middle of a call too.
final _thanks = RegExp(r'\b(thank you|thanks|dhanyavaad|dhanyawad|shukriya)\b|धन्यवाद|शुक्रिया');

/// One term and who said it.
typedef _Said = ({String text, bool byUser});

/// [rate]: the words call it a rate. [sure]: no talk of a charge, a payment or
/// a change next to it.
typedef _Price = ({int paise, String? unit, bool rate, bool sure});

class _Item {
  final names = <Term>[];

  /// As it was said: "cement".
  String? label;
  int? paise;
  String? unit;
  var priceByUser = false;
  LastQuote? rateWas;
  final terms = <ChangedKind, _Said>{};

  bool get priced => paise != null;
  String get price => '${formatRupees(paise!)}${unit == null ? '' : ' per $unit'}';
}

/// The lines of the card. [lines] is what was said, what changed and what to
/// ask about, each only when there is one.
typedef ClosingCard = ({List<String> lines, List<String> missing, String state});

class CallTerms {
  CallTerms(this._m, {required this.personId});

  final MemoryDatabase _m;
  final int personId;

  /// "Thank you" ends a call only after this long with no new term.
  static const quietMs = 20000;

  /// A doubtful price this many times off the last one is another thing.
  static const _maxRatio = 2;

  final _items = <_Item>[];
  final _changed = <ChangedKind, ChangedTerm>{};
  int? _lastTermAtMs;
  LastQuote? _rateWas;

  late final List<Term> _names = [
    for (final r in _m.db.select('SELECT display_name, aliases_json FROM person WHERE id = ?', [personId]))
      for (final w in Talk(cleanText('${r['display_name'] ?? ''} ${r['aliases_json']}'), const []).words) w.term,
  ];

  /// What Memory knows as an item. Only a known one can start a second item:
  /// any other word near a price is just a word.
  late final List<Term> _known = {
    for (final r in _m.db.select("SELECT DISTINCT raw_text FROM entity WHERE kind = 'item' LIMIT 500"))
      for (final w in Talk(cleanText(r['raw_text'] as String), const []).words)
        if (w.isContent) w.term.stem: w.term,
  }.values.toList();

  bool _isName(Term t) => _names.any(t.same);
  bool _isItem(Term t) => !_isName(t) && (ChangedTerms.isTradeWord(t) || _known.any(t.same));

  bool get priced => _items.any((i) => i.priced);

  /// The verified last rate for the price in the next [hear].
  void rateWas(LastQuote quote) => _rateWas = quote;

  /// Something differs from what they said before.
  void changed(ChangedTerm c) => _changed[c.kind] = c;

  /// Every final segment, in order. True when it gave a day for delivery.
  bool hear(String text, {List<String> earlier = const [], required LiveSpeaker who, required int atMs, int? nowMs}) {
    final byUser = who == LiveSpeaker.user;
    final before = _state();
    final rateWas = _rateWas;
    _rateWas = null;
    var day = false;
    final words = Talk(cleanText(text), const []).words;
    if (_isOneItem(words)) {
      day = _hearItem(text, earlier: earlier, byUser: byUser, nowMs: nowMs, rateWas: rateWas);
    } else {
      // "Cement 380 rupaye bag aur TMT 65 rupaye kilo": each its own.
      for (final part in _clauses(text).expand((c) => c.split(_and))) {
        final talk = QuoteMatcher.talkOf(part);
        if (_isOneItem(talk.words)) {
          day |= _hearItem(part, earlier: earlier, byUser: byUser, nowMs: nowMs);
          continue;
        }
        for (final a in talk.amounts) {
          final own = talk.ownWords(a);
          if (_priceOf(talk, a, part) case final price? when _named(own).isNotEmpty && _isOneItem(own)) {
            _setPrice(_itemFor(_named(own)), price, byUser);
          }
        }
      }
    }
    if (_state() != before) _lastTermAtMs = atMs;
    return day;
  }

  List<Word> _named(List<Word> words) => [
    for (final w in words)
      if ((w.isContent || ChangedTerms.isTradeWord(w.term)) && _isItem(w.term)) w,
  ];

  /// "Floor tiles", "TMT sariya" and "cement ka paint" are one item.
  bool _isOneItem(List<Word> words) {
    final named = _named(words);
    for (var i = 1; i < named.length; i++) {
      final a = named[i - 1], b = named[i];
      final between = words.where((w) => w.index > a.index && w.index < b.index);
      if (!ChangedTerms.sameThing(a.term, b.term) && (a.clause != b.clause || !between.every((w) => w.links))) return false;
    }
    return true;
  }

  static final _clauseEnd = RegExp(r',(?!\d)|;|\b(?:lekin|but|magar)\b|लेकिन|मगर', caseSensitive: false);
  static final _and = RegExp(r'\b(?:aur|and)\b|(?<=\s)और(?=\s)', caseSensitive: false);

  /// The clauses of [text], without questions and what was refused or is about
  /// another time ("pehle 60 tha").
  static List<String> _clauses(String text) => [
    for (final sentence in cleanText(text).split(RegExp(r'(?<=[?!।\n])|(?<=\.)(?!\d)')))
      if (!isAssistQuestion(sentence))
        for (final clause in sentence.split(_clauseEnd))
          if (!ChangedTerms.isAside(clause)) clause,
  ];

  /// The item [named] is about, now the last one talked about.
  _Item _itemFor(List<Word> named) {
    // "Wall tiles" are not the "floor tiles", but "tiles" may be either.
    bool about(_Item i) =>
        i.names.every((n) => named.any((w) => ChangedTerms.sameThing(n, w.term))) ||
        named.every((w) => i.names.any((n) => ChangedTerms.sameThing(n, w.term)));
    final last = _items.firstOrNull;
    final item = _items.where((i) => i.names.isNotEmpty && about(i)).firstOrNull ?? (last != null && last.names.isEmpty ? last : _Item());
    for (final w in named) {
      if (!item.names.any(w.term.same)) item.names.add(w.term);
    }
    item.label ??= _label(named);
    _items
      ..remove(item)
      ..insert(0, item);
    return item;
  }

  /// What [text] says about the one item it names, or else the last one.
  bool _hearItem(String text, {required List<String> earlier, required bool byUser, int? nowMs, LastQuote? rateWas}) {
    final named = _named(Talk(cleanText(text), const []).words);
    final item = named.isNotEmpty ? _itemFor(named) : _items.firstOrNull ?? _Item();
    for (final price in _pricesIn(text)) {
      _setPrice(item, price, byUser, rateWas);
    }
    final amounts = QuoteMatcher.talkOf(text);
    if (ChangedTerms.quantityIn(amounts, text) case final q? when !isAssistQuestion(text)) {
      item.terms[ChangedKind.quantity] = (text: q, byUser: byUser);
    }
    for (final MapEntry(key: kind, value: v) in ChangedTerms.termsIn(text).entries) {
      item.terms[kind] = (text: v, byUser: byUser);
    }
    var day = false;
    if (nowMs != null) {
      final d = ChangedTerms.deliveryDay(text, earlier: earlier, nowMs: nowMs, isName: _isName);
      if (d != null && d.things.every((t) => item.names.any((n) => ChangedTerms.sameThing(n, t)))) {
        item.terms[ChangedKind.date] = (text: d.day, byUser: byUser);
        day = true;
      }
    }
    if (_items.isEmpty && (item.priced || item.terms.isNotEmpty)) _items.add(item);
    return day;
  }

  /// Whether [text] ends the call.
  bool closes(String text, int atMs) {
    final said = cleanText(text).toLowerCase();
    if (_bye.hasMatch(said)) return true;
    final last = _lastTermAtMs;
    return last != null && _thanks.hasMatch(said) && atMs - last >= quietMs;
  }

  /// The card, or null when no price was said. [missing] are the terms nobody
  /// has said yet.
  ClosingCard? card(List<String> missing) {
    final priced = [for (final i in _items) if (i.priced) i];
    if (priced.isEmpty) return null;
    final item = priced.first, more = priced.length - 1;
    String mark(String s, bool byUser) => byUser ? '$s (you)' : s;
    final said = [
      '${more > 0 && item.label != null ? '${item.label} ' : ''}${mark(item.price, item.priceByUser)}',
      for (final k in const [ChangedKind.quantity, ChangedKind.date, ChangedKind.gst, ChangedKind.freight, ChangedKind.advance, ChangedKind.credit])
        if (item.terms[k] case final t?) mark(t.text, t.byUser),
      if (more > 0) '+$more more ${more == 1 ? 'item' : 'items'}',
    ];
    final rate = item.rateWas;
    final was = [
      if (rate != null && rate.amountPaise != item.paise && rate.unit == item.unit) 'rate was ${formatRupees(rate.amountPaise)}',
      for (final k in const [ChangedKind.date, ChangedKind.quantity, ChangedKind.gst, ChangedKind.freight, ChangedKind.advance, ChangedKind.credit])
        // Only while the new one still stands.
        if (_changed[k] case final c? when item.terms[k]?.text == c.now) _was(c),
    ];
    final facts = ['Said: ${said.join(' · ')}', if (was.isNotEmpty) 'Changed: ${was.join(', ')}'];
    return (
      lines: [...facts, if (missing.isNotEmpty) 'Ask about: ${missing.join(', ')}'],
      missing: missing,
      state: jsonEncode(facts),
    );
  }

  /// "GST was included", "advance was 30%", "date was Friday 9 Jan".
  static String _was(ChangedTerm c) => switch (c.kind) {
    ChangedKind.date => 'date was ${c.last}',
    ChangedKind.gst || ChangedKind.freight => c.last.replaceFirst(' ', ' was '),
    ChangedKind.advance => 'advance was ${c.last.replaceFirst(' advance', '')}',
    ChangedKind.credit => 'credit was ${c.last.replaceFirst(' credit', '')}',
    ChangedKind.quantity => 'quantity was ${c.last}',
  };

  /// The prices said in [text], in order.
  static List<_Price> _pricesIn(String text) => [
    for (final clause in _clauses(text))
      if (QuoteMatcher.talkOf(clause) case final talk)
        for (final a in talk.amounts) ?_priceOf(talk, a, clause),
  ];

  /// [a] of [clause] as a price, or null for a payment, a total, a charge or a
  /// change ("2 rupaye kilo kam").
  static _Price? _priceOf(Talk talk, AmountSpan a, String clause) {
    final own = talk.ownWords(a), basis = talk.basis(a, own);
    if (basis.quantity != null || basis.total || !talk.isWhole(a) || talk.isChange(a)) return null;
    final extra = own.any((w) => w.isExtra), payment = own.any((w) => w.isPayment);
    if (basis.perUnit == null && (extra || talk.isPayment(a, own))) return null;
    // "Loading 5 rupaye bag", but not "GST included 62 rupaye kilo".
    if (own.any((w) => w.isExtra && w.index < a.first) &&
        !own.any((w) => w.isContent && !w.isExtra && !w.isChange) &&
        ChangedTerms.termsIn(clause).isEmpty) {
      return null;
    }
    return (
      paise: a.paise,
      unit: basis.perUnit == null ? null : unitLabels[basis.perUnit],
      rate: basis.perUnit != null || own.any((w) => w.isPrice),
      sure: !extra && !payment && !own.any((w) => w.isChange),
    );
  }

  static void _setPrice(_Item item, _Price p, bool byUser, [LastQuote? rateWas]) {
    if (!_takes(item, p)) return;
    if (p.unit != null || item.unit == null) item.unit = p.unit;
    item
      ..paise = p.paise
      ..priceByUser = byUser;
    if (rateWas != null) item.rateWas = rateWas;
  }

  /// A price without a unit ("65 final") needs a price to follow, and one near
  /// it. "Rate 65" can start one. One that is not sure has to be near it too:
  /// "5 rupaye bag loading" is not the new price of the bag.
  static bool _takes(_Item item, _Price p) {
    final last = item.paise;
    if (last == null) return p.rate;
    if (p.unit != null && p.sure) return true;
    if (p.unit != null && item.unit != null && p.unit != item.unit) return false;
    return p.paise <= last * _maxRatio && last <= p.paise * _maxRatio;
  }

  static String _label(List<Word> named) {
    final words = <String>[];
    for (final (i, w) in named.indexed) {
      if (!named.take(i).any((o) => ChangedTerms.sameThing(o.term, w.term))) words.add(w.text == 'tmt' ? 'TMT' : w.text);
    }
    final label = words.join(' ');
    return '${label[0].toUpperCase()}${label.substring(1)}';
  }

  String _state() => [
    for (final i in _items) '${i.label}|${i.paise}|${i.unit}|${[for (final e in i.terms.entries) '${e.key.name}:${e.value.text}'].join(',')}',
  ].join(';');
}
