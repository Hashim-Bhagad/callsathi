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

  /// A price with no unit this many times off the last one is another thing.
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
    final said = cleanText(text);
    // What this line is about. No item named: still the last one.
    final named = <Word>[
      for (final w in Talk(said, const []).words)
        if ((w.isContent || ChangedTerms.isTradeWord(w.term)) && _isItem(w.term)) w,
    ];
    var item = _items.firstOrNull;
    if (named.isNotEmpty) {
      bool about(_Item i) => i.names.any((n) => named.any((w) => ChangedTerms.sameThing(n, w.term)));
      final match = _items.where(about).firstOrNull;
      if (match != null) {
        item = match;
      } else if (item == null || item.names.isNotEmpty) {
        item = _Item();
      }
      for (final w in named) {
        if (!item.names.any(w.term.same)) item.names.add(w.term);
      }
      item.label ??= _label(named.first.text);
    }
    item ??= _Item();

    final price = _priceIn(text);
    if (price != null && _takes(item, price)) {
      if (price.unit != null || item.unit == null) item.unit = price.unit;
      item
        ..paise = price.paise
        ..priceByUser = byUser;
      if (rateWas != null) item.rateWas = rateWas;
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
      if (d != null && d.things.every((t) => item!.names.any((n) => ChangedTerms.sameThing(n, t)))) {
        item.terms[ChangedKind.date] = (text: d.day, byUser: byUser);
        day = true;
      }
    }
    // The one just talked about comes first.
    if (named.isNotEmpty || item.priced || item.terms.isNotEmpty) {
      _items
        ..remove(item)
        ..insert(0, item);
    }
    if (_state() != before) _lastTermAtMs = atMs;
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

  /// The last price said in [text], with its unit label. [rate] is true when
  /// the words call it one. Null for a payment, a question, a refused price,
  /// or one from another time ("pehle 60 tha").
  static ({int paise, String? unit, bool rate})? _priceIn(String text) {
    for (final sentence in cleanText(text).split(RegExp(r'(?<=[?!।\n])|(?<=\.)(?!\d)')).reversed) {
      if (isAssistQuestion(sentence)) continue;
      for (final clause in sentence.split(RegExp(r',(?!\d)|;|\b(?:lekin|but|magar)\b|लेकिन|मगर', caseSensitive: false)).reversed) {
        if (ChangedTerms.isAside(clause)) continue;
        final talk = QuoteMatcher.talkOf(clause);
        for (final a in talk.amounts.reversed) {
          final own = talk.ownWords(a), basis = talk.basis(a, own);
          if (basis.quantity != null || basis.total || !talk.isWhole(a)) continue;
          if (basis.perUnit == null && (talk.isPayment(a, own) || own.any((w) => w.isExtra))) continue;
          return (
            paise: a.paise,
            unit: basis.perUnit == null ? null : unitLabels[basis.perUnit],
            rate: basis.perUnit != null || own.any((w) => w.isPrice),
          );
        }
      }
    }
    return null;
  }

  /// A price without a unit ("65 final") needs a price to follow, and one near
  /// it. "Rate 65" can start one.
  static bool _takes(_Item item, ({int paise, String? unit, bool rate}) p) {
    if (p.unit != null) return true;
    final last = item.paise;
    if (last == null) return p.rate;
    return p.paise <= last * _maxRatio && last <= p.paise * _maxRatio;
  }

  static String _label(String word) => word == 'tmt' ? 'TMT' : '${word[0].toUpperCase()}${word.substring(1)}';

  String _state() => [
    for (final i in _items) '${i.label}|${i.paise}|${i.unit}|${[for (final e in i.terms.entries) '${e.key.name}:${e.value.text}'].join(',')}',
  ].join(';');
}
