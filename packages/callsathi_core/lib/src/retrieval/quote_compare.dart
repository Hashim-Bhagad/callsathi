/// "Compare quotes": the User picks 2 to 5 calls about one purchase and sees
/// one column per supplier: item, quantity, unit price, total, GST, freight,
/// delivery time, validity and payment terms.
///
/// On the phone only: plain SQLite reads and Dart, no model and no network.
/// Every value comes from what Memory already holds (the turns as said,
/// their English lines, the recap, entities and Promises), or from a stored
/// "Read quote details" answer (`ingest/quote_read.dart`), and keeps the turn
/// it came from, so a tap opens that line of the call.
///
/// The arithmetic is local and careful. A wrong "lowest" is worse than none:
///
/// 1. A total is worked out only from a unit price and a quantity in the same
///    unit (kg, quintal and ton convert; a bag is not a kg).
/// 2. "Lowest" shows only when every column has the value, every unit matches
///    and GST is on the same footing (all included, all extra at a known rate,
///    or none said). Otherwise the comparison says why not.
/// 3. A term nobody said is a question to ask, never a blank.
library;

import '../dto/enums.dart';
import '../ingest/quote_read.dart' show StoredQuoteDetails;
import '../memory/database.dart';
import '../memory/models.dart';
import '../memory/topics.dart';
import '../memory/values.dart';
import '../trust/chips.dart';
import 'quote_words.dart';

/// The rows of the table, in order.
enum QuoteField {
  item('item', 'Item', 'Item'),
  quantity('quantity', 'Quantity', 'Quantity'),
  unitPrice('unit_price', 'Unit price', 'Unit price'),
  total('total', 'Total', 'Total'),
  gst('gst', 'GST / tax', 'GST'),
  freight('freight', 'Freight', 'Freight'),
  delivery('delivery_time', 'Delivery time', 'Delivery time'),
  validity('validity', 'Validity', 'Validity'),
  payment('payment_terms', 'Payment terms', 'Payment terms');

  const QuoteField(this.wire, this.label, this._short);
  final String wire;

  /// The row label.
  final String label;
  final String _short;

  /// What a missing cell says: "Freight not mentioned: ask".
  String get question => '$_short not mentioned: ask';

  static QuoteField? fromWire(Object? w) => values.where((f) => f.wire == w).firstOrNull;
}

/// Where a value came from.
enum QuoteOrigin {
  /// Said on the call: a turn, or its English line.
  said,

  /// The call's recap ("As discussed: ..."), tied back to a turn when one
  /// says the same numbers or words.
  recap,

  /// Worked out on the phone from two values that were said.
  worked,

  /// Found by "Read quote details" (a model read the price lines).
  ai,
}

/// How GST stands in a quote.
enum TaxBasis { included, extra, unclear }

/// The exact line a value came from. [turnIdx] and [tMs] are null when only
/// the recap says it and no turn could be matched.
class QuoteSource {
  const QuoteSource({required this.callId, this.turnIdx, this.tMs});
  final int callId;
  final int? turnIdx;
  final int? tMs;
}

class QuoteCell {
  const QuoteCell({
    required this.field,
    required this.text,
    required this.origin,
    this.source,
    this.paise,
    this.perUnit,
    this.count,
    this.countUnit,
    this.tax,
    this.taxRate,
    this.note,
  });

  final QuoteField field;

  /// What the cell shows: "₹62 per kg", "18% GST extra", "by Friday".
  final String text;
  final QuoteOrigin origin;
  final QuoteSource? source;

  /// Unit price, total or freight in paise (0: free).
  final int? paise;

  /// The unit key (`unitLabels`) a unit price or freight is per; null when
  /// nobody said per what.
  final String? perUnit;

  /// A quantity, or the quantity a total is for.
  final num? count;
  final String? countUnit;

  final TaxBasis? tax;
  final double? taxRate;

  /// A short caveat: "Per what? Not said: ask", "₹12,000 ÷ 20 boxes".
  final String? note;

  QuoteCell _withOrigin(QuoteOrigin o, {QuoteSource? source}) => QuoteCell(
    field: field,
    text: text,
    origin: o,
    source: source ?? this.source,
    paise: paise,
    perUnit: perUnit,
    count: count,
    countUnit: countUnit,
    tax: tax,
    taxRate: taxRate,
    note: note,
  );
}

/// One supplier call.
class QuoteColumn {
  const QuoteColumn({
    required this.callId,
    required this.personId,
    required this.supplier,
    required this.role,
    required this.startedAt,
    required this.hasAudio,
    required this.isSample,
    required this.cells,
    required this.canRead,
    required this.wasRead,
  });

  final int callId;
  final int personId;

  /// The Person's name, or "Unsaved number".
  final String supplier;
  final String? role;
  final int startedAt;
  final bool hasAudio;
  final bool isSample;
  final Map<QuoteField, QuoteCell> cells;

  /// "Read quote details" may still help: a real call with words, a missing
  /// term, and no stored answer for its current words and prompt version.
  final bool canRead;

  /// A stored "Read quote details" answer was used.
  final bool wasRead;

  QuoteCell? operator [](QuoteField f) => cells[f];

  List<QuoteField> get missing => [for (final f in QuoteField.values) if (!cells.containsKey(f)) f];
}

/// Whether one row can name a lowest, and if not, why.
class RowVerdict {
  const RowVerdict({this.lowest = const {}, this.note});

  /// Call ids of the lowest value (more than one on a tie). Empty: none.
  final Set<int> lowest;

  /// Why there is no lowest, or a caveat beside it.
  final String? note;
}

class QuoteComparison {
  const QuoteComparison({
    required this.columns,
    required this.unitPrice,
    required this.total,
    this.leftOut = 0,
  });

  final List<QuoteColumn> columns;
  final RowVerdict unitPrice;
  final RowVerdict total;

  /// Calls that were asked for but cannot be shown: a Private person, a
  /// missed call, or a call no longer in Memory.
  final int leftOut;

  static const minCalls = 2;
  static const maxCalls = 5;
}

// ---------------------------------------------------------------- build

/// Builds the comparison for [callIds] (in that order, at most
/// [QuoteComparison.maxCalls]). [isPrivate] is the Private gate's check: a
/// Private person's call is never shown, even before its erase finishes.
/// [turnRanges]: the turns of a call that are about the item compared
/// ([Topic.quoteTurnRanges]). A price said elsewhere on it is for something else.
QuoteComparison compareQuotes(
  MemoryDatabase m,
  List<int> callIds, {
  bool Function(String e164)? isPrivate,
  Map<int, TurnRanges> turnRanges = const {},
}) {
  final columns = <QuoteColumn>[];
  var leftOut = 0;
  for (final id in {...callIds}.take(QuoteComparison.maxCalls)) {
    final col = _column(m, id, isPrivate, turnRanges[id]);
    if (col == null) {
      leftOut++;
    } else {
      columns.add(col);
    }
  }
  return QuoteComparison(
    columns: columns,
    unitPrice: _unitPriceVerdict(columns),
    total: _totalVerdict(columns),
    leftOut: leftOut,
  );
}

/// Whether [call] may be in a comparison at all.
bool quoteCallAllowed(CallRow? call, {bool Function(String e164)? isPrivate}) =>
    call != null && call.direction != CallDirection.missed && !(isPrivate?.call(call.e164) ?? false);

/// What a quote says about one item. The other terms can hold for the whole call.
const _itemFields = {QuoteField.item, QuoteField.quantity, QuoteField.unitPrice, QuoteField.total};

QuoteColumn? _column(MemoryDatabase m, int callId, bool Function(String)? isPrivate, TurnRanges? ranges) {
  final rows = m.db.select('SELECT * FROM call WHERE id = ?', [callId]);
  if (rows.isEmpty) return null;
  final call = CallRow.fromRow(rows.first);
  if (!quoteCallAllowed(call, isPrivate: isPrivate)) return null;
  final pRows = m.db.select('SELECT * FROM person WHERE id = ?', [call.personId]);
  if (pRows.isEmpty) return null;
  final person = PersonRow.fromRow(pRows.first);
  final turns = [
    for (final r in m.db.select('SELECT * FROM turn WHERE call_id = ? ORDER BY idx', [callId])) TurnRow.fromRow(r),
  ];
  final english = {
    for (final r in m.db.select('SELECT idx, text_en FROM turn_en WHERE call_id = ?', [callId]))
      r['idx'] as int: r['text_en'] as String,
  };
  final byIdx = {for (final t in turns) t.idx: t};
  QuoteSource src(int? idx) => QuoteSource(callId: callId, turnIdx: byIdx.containsKey(idx) ? idx : null, tMs: byIdx[idx]?.tStartMs);

  bool outside(int? idx) => !ranges!.any((r) => idx != null && idx >= r.from && idx <= r.to);
  final scoped = ranges != null && turns.any((t) => outside(t.idx));
  bool elsewhere(QuoteCell c) => scoped && outside(c.source?.turnIdx);

  final found = <_Found>[];
  void add(Iterable<QuoteCell> cells, {required int rank, required int order, bool byUser = false}) {
    for (final c in cells) {
      if (byUser && const {QuoteField.unitPrice, QuoteField.total, QuoteField.gst, QuoteField.freight}.contains(c.field)) {
        continue;
      }
      if (elsewhere(c)) {
        // Terms said about the item itself win.
        if (!_itemFields.contains(c.field)) found.add(_Found(c, rank - 3, order));
      } else {
        found.add(_Found(c, rank, order));
      }
    }
  }

  // Each turn as said, then its English line (which wins a tie).
  for (final t in turns) {
    final byUser = t.speaker == 'user';
    final rank = byUser ? 1 : 2;
    add(analyseQuoteLine(t.textOriginal, src(t.idx)), rank: rank, order: t.idx * 2, byUser: byUser);
    if (english[t.idx] case final en? when en != t.textOriginal) {
      add(analyseQuoteLine(en, src(t.idx)), rank: rank, order: t.idx * 2 + 1, byUser: byUser);
    }
  }

  // Items the digest marked, at their own turn.
  for (final r in m.db.select(
    "SELECT raw_text, turn_idx FROM entity WHERE call_id = ? AND kind = 'item' AND trim(raw_text) <> '' ORDER BY turn_idx, id",
    [callId],
  )) {
    final idx = r['turn_idx'] as int?;
    final rank = byIdx[idx]?.speaker == 'user' ? 1 : 2;
    add([QuoteCell(field: QuoteField.item, text: (r['raw_text'] as String).trim(), origin: QuoteOrigin.said, source: src(idx))],
        rank: rank, order: (idx ?? 0) * 2 + 1);
  }

  // A delivery the Other party promised, with the words used for the day.
  for (final r in m.db.select(
    "SELECT what, due_phrase, turn_idx FROM promise WHERE call_id = ? AND owed_by = 'other' AND status <> 'cancelled' "
    'AND due_phrase IS NOT NULL ORDER BY turn_idx, id',
    [callId],
  )) {
    final what = (r['what'] as String).toLowerCase();
    if (!_deliveryWords.hasMatch(what)) continue;
    final phrase = (r['due_phrase'] as String).trim();
    final when = _when(phrase.toLowerCase(), validity: false) ?? phrase;
    add([QuoteCell(field: QuoteField.delivery, text: when, origin: QuoteOrigin.said, source: src(r['turn_idx'] as int?))],
        rank: 2, order: ((r['turn_idx'] as int?) ?? 0) * 2);
  }

  // The recap says what both sides last agreed: it outranks any one turn.
  final recap = call.recapDraft;
  if (recap != null) {
    for (final (i, line) in _recapLines(recap).indexed) {
      final idx = _turnFor(line.value, turns, english);
      add(
        [for (final c in analyseQuoteLine(line.value, src(idx), label: line.label)) c._withOrigin(QuoteOrigin.recap)],
        rank: 3,
        order: i,
      );
    }
  }

  // Best per field: the recap, then the Other party, then the latest words.
  final cells = <QuoteField, QuoteCell>{};
  final best = <QuoteField, _Found>{};
  for (final f in found) {
    final b = best[f.cell.field];
    if (b == null || f.rank > b.rank || (f.rank == b.rank && f.order >= b.order)) best[f.cell.field] = f;
  }
  for (final e in best.entries) {
    cells[e.key] = e.value.cell;
  }

  // A stored "Read quote details" answer fills only what is still missing.
  final stored = StoredQuoteDetails.load(m, callId);
  final fresh = stored != null && stored.isFreshFor(call);
  if (fresh) {
    for (final c in stored.cells(src)) {
      if (!elsewhere(c) || !_itemFields.contains(c.field)) cells.putIfAbsent(c.field, () => c);
    }
  }

  _workOut(cells, callId);

  return QuoteColumn(
    callId: callId,
    personId: person.id,
    supplier: person.hasShowableName ? person.displayName! : 'Unsaved number',
    role: person.role,
    startedAt: call.startedAt,
    hasAudio: call.audioPath != null && call.audioPath!.isNotEmpty,
    isSample: call.isSample,
    cells: cells,
    canRead: !call.isSample && turns.isNotEmpty && !fresh && cells.length < QuoteField.values.length,
    wasRead: fresh,
  );
}

class _Found {
  _Found(this.cell, this.rank, this.order);
  final QuoteCell cell;
  final int rank;
  final int order;
}

/// The arithmetic: a total from a unit price and a quantity in the same
/// unit, or a unit price from a total and its quantity. Never both ways from
/// one guess, and never across units that do not convert.
void _workOut(Map<QuoteField, QuoteCell> cells, int callId) {
  final price = cells[QuoteField.unitPrice];
  final qty = cells[QuoteField.quantity];
  final total = cells[QuoteField.total];
  final count = total?.count ?? qty?.count;
  final countUnit = total?.count != null ? total?.countUnit : qty?.countUnit;
  if (total == null && price?.paise != null && price?.perUnit != null && qty?.count != null && qty?.countUnit != null) {
    final perBase = _perBase(price!.paise!, price.perUnit!);
    final inBase = _inBase(qty!.count!, qty.countUnit!);
    if (perBase != null && inBase != null && perBase.$2 == inBase.$2) {
      final paise = (perBase.$1 * inBase.$1).round();
      cells[QuoteField.total] = QuoteCell(
        field: QuoteField.total,
        text: formatRupees(paise),
        origin: QuoteOrigin.worked,
        source: price.source,
        paise: paise,
        count: qty.count,
        countUnit: qty.countUnit,
        note: '${formatRupees(price.paise!)} × ${quantityWords(qty.count!, qty.countUnit!)}',
      );
    }
  } else if (price == null && total?.paise != null && count != null && count > 0 && countUnit != null) {
    final paise = (total!.paise! / count).round();
    cells[QuoteField.unitPrice] = QuoteCell(
      field: QuoteField.unitPrice,
      text: '${formatRupees(paise)} per ${unitLabels[countUnit] ?? countUnit}',
      origin: QuoteOrigin.worked,
      source: total.source,
      paise: paise,
      perUnit: countUnit,
      note: '${formatRupees(total.paise!)} ÷ ${quantityWords(count, countUnit)}',
    );
  }
}

// ---------------------------------------------------------------- verdicts

const _toKg = {'g': 0.001, 'kg': 1.0, 'quintal': 100.0, 'ton': 1000.0};

/// A price per [unit] as a price per base unit (kg for weights).
(double, String)? _perBase(int paise, String unit) {
  final f = _toKg[unit];
  return f == null ? (paise.toDouble(), unit) : (paise / f, 'kg');
}

/// A quantity in base units.
(double, String)? _inBase(num count, String unit) {
  final f = _toKg[unit];
  return f == null ? (count.toDouble(), unit) : (count * f, 'kg');
}

/// What multiplies a price to put it on a GST-included footing: 1 when GST
/// is included, 1 + rate when it is extra at a known rate, null otherwise.
double? _gstFactor(QuoteCell? gst) => switch (gst?.tax) {
  TaxBasis.included => 1,
  TaxBasis.extra when gst!.taxRate != null => 1 + gst.taxRate! / 100,
  _ => null,
};

String _names(Iterable<QuoteColumn> cols) {
  final n = [for (final c in cols) c.supplier];
  if (n.length <= 1) return n.join();
  return '${n.sublist(0, n.length - 1).join(', ')} and ${n.last}';
}

/// The GST footing of all [cols]: the factor per call, or why there is none.
({Map<int, double>? factors, String? note}) _gstFooting(List<QuoteColumn> cols, String what) {
  final said = [for (final c in cols) if (c[QuoteField.gst] != null) c];
  if (said.isEmpty) {
    return (factors: {for (final c in cols) c.callId: 1.0}, note: 'No quote says if GST is included. Ask before you decide.');
  }
  final unclear = [for (final c in cols) if (_gstFactor(c[QuoteField.gst]) == null) c];
  if (unclear.isNotEmpty) {
    return (factors: null, note: "GST is not clear for ${_names(unclear)}, so the $what can't be compared yet.");
  }
  final factors = {for (final c in cols) c.callId: _gstFactor(c[QuoteField.gst])!};
  final added = factors.values.any((f) => f != 1);
  return (factors: factors, note: added ? 'Compared with GST added to every quote.' : null);
}

Set<int> _lowest(Map<int, double> values) {
  if (values.length < QuoteComparison.minCalls) return const {};
  final min = values.values.reduce((a, b) => a < b ? a : b);
  // Paise-level ties count as the same price.
  return {for (final e in values.entries) if ((e.value - min).abs() < 0.5) e.key};
}

RowVerdict _unitPriceVerdict(List<QuoteColumn> cols) {
  if (cols.length < QuoteComparison.minCalls) return const RowVerdict();
  final none = [for (final c in cols) if (c[QuoteField.unitPrice]?.paise == null) c];
  if (none.isNotEmpty) return RowVerdict(note: 'No unit price from ${_names(none)} yet.');
  final noUnit = [for (final c in cols) if (c[QuoteField.unitPrice]!.perUnit == null) c];
  if (noUnit.isNotEmpty) return RowVerdict(note: "${_names(noUnit)} did not say what the price is per, so prices can't be compared.");
  final bases = {for (final c in cols) c.callId: _perBase(c[QuoteField.unitPrice]!.paise!, c[QuoteField.unitPrice]!.perUnit!)!};
  if ({for (final b in bases.values) b.$2}.length > 1) {
    final units = [for (final c in cols) unitLabels[c[QuoteField.unitPrice]!.perUnit] ?? c[QuoteField.unitPrice]!.perUnit!];
    final distinct = units.toSet().toList();
    final words = cols.length == 2 && distinct.length == 2
        ? 'one quote is per ${distinct[0]}, one per ${distinct[1]}'
        : 'the quotes are per ${distinct.sublist(0, distinct.length - 1).join(', ')} and per ${distinct.last}';
    return RowVerdict(note: "Prices can't be compared: $words.");
  }
  final gst = _gstFooting(cols, 'prices');
  if (gst.factors == null) return RowVerdict(note: gst.note);
  return RowVerdict(
    lowest: _lowest({for (final e in bases.entries) e.key: e.value.$1 * gst.factors![e.key]!}),
    note: gst.note,
  );
}

RowVerdict _totalVerdict(List<QuoteColumn> cols) {
  if (cols.length < QuoteComparison.minCalls) return const RowVerdict();
  final none = [for (final c in cols) if (c[QuoteField.total]?.paise == null) c];
  if (none.isNotEmpty) return RowVerdict(note: 'No total from ${_names(none)} yet.');
  final qty = <int, (double, String)?>{
    for (final c in cols)
      c.callId: switch ((c[QuoteField.total]!.count ?? c[QuoteField.quantity]?.count, c[QuoteField.total]!.countUnit ?? c[QuoteField.quantity]?.countUnit)) {
        (final num n, final String u) => _inBase(n, u),
        _ => null,
      },
  };
  final unknown = [for (final c in cols) if (qty[c.callId] == null) c];
  if (unknown.isNotEmpty) return RowVerdict(note: "The quantity for ${_names(unknown)} is not clear, so totals can't be compared.");
  final firstQ = qty.values.first!;
  if (qty.values.any((q) => q!.$2 != firstQ.$2 || (q.$1 - firstQ.$1).abs() > 1e-9)) {
    final words = [
      for (final c in cols)
        quantityWords(c[QuoteField.total]!.count ?? c[QuoteField.quantity]!.count!, c[QuoteField.total]!.countUnit ?? c[QuoteField.quantity]!.countUnit!),
    ];
    return RowVerdict(note: "Totals can't be compared: the quantities differ (${words.join(', ')}).");
  }
  final gst = _gstFooting(cols, 'totals');
  if (gst.factors == null) return RowVerdict(note: gst.note);
  final freightUnknown = [for (final c in cols) if (c[QuoteField.freight]?.paise == null) c];
  // Freight per unit counts for the whole quantity, when it is in that unit.
  double? freightOf(QuoteColumn c) {
    final f = c[QuoteField.freight]!;
    if (f.perUnit == null) return f.paise!.toDouble();
    final (perBase, unit) = _perBase(f.paise!, f.perUnit!)!;
    return unit == firstQ.$2 ? perBase * firstQ.$1 : null;
  }

  final freightOtherUnit = [for (final c in cols) if (!freightUnknown.contains(c) && freightOf(c) == null) c];
  final withFreight = freightUnknown.isEmpty && freightOtherUnit.isEmpty;
  final values = {
    for (final c in cols)
      c.callId: c[QuoteField.total]!.paise! * gst.factors![c.callId]! + (withFreight ? freightOf(c)! : 0),
  };
  final notes = [
    ?gst.note,
    if (withFreight) 'Freight is added to each total.',
    if (freightUnknown.isNotEmpty) 'Freight is not known for ${_names(freightUnknown)}: the totals may change.',
    if (freightOtherUnit.isNotEmpty)
      "Freight for ${_names(freightOtherUnit)} can't be worked out for this quantity: the totals may change.",
  ];
  return RowVerdict(lowest: _lowest(values), note: notes.join(' '));
}

// ---------------------------------------------------------------- one line

/// Every quote term one line says. [label] is a recap label ("item", "rate",
/// "quantity", "total", "delivery", "payment", "validity", "gst",
/// "freight"): it says what the line is about.
List<QuoteCell> analyseQuoteLine(String text, QuoteSource? source, {String? label}) {
  final said = cleanText(text).trim();
  if (said.isEmpty) return const [];
  // The label's own word back: "GST: 18% extra", "Freight: free".
  final lower = '${label == 'gst' || label == 'freight' ? '$label ' : ''}${said.toLowerCase()}';
  final out = <QuoteCell>[];
  QuoteCell cell(
    QuoteField f,
    String value, {
    int? paise,
    String? perUnit,
    num? count,
    String? countUnit,
    TaxBasis? tax,
    double? taxRate,
    String? note,
  }) => QuoteCell(
    field: f,
    text: value,
    origin: QuoteOrigin.said,
    source: source,
    paise: paise,
    perUnit: perUnit,
    count: count,
    countUnit: countUnit,
    tax: tax,
    taxRate: taxRate,
    note: note,
  );

  // Amounts: rupees the chip reader sees, plus bare numbers that turn out
  // to be prices ("62 per kg", "rate 62 kilo"). "20 boxes" is a quantity.
  final spans = <AmountSpan>[];
  final bare = <AmountSpan>{};
  for (final c in ChipExtractor.extract(said, nowMs: 0)) {
    if (c.kind != EntityKind.amount || c.valueNum == null) continue;
    var at = said.indexOf(c.rawText);
    while (at >= 0 && spans.any((s) => s.start == at)) {
      at = said.indexOf(c.rawText, at + 1);
    }
    if (at >= 0) spans.add(AmountSpan(at, at + c.rawText.length, (c.valueNum! * 100).round()));
  }
  for (final mt in _bareNumber.allMatches(said)) {
    if (spans.any((s) => mt.start < s.end && mt.end > s.start)) continue;
    if (mt[0]!.replaceAll(RegExp(r'\D'), '').length > 8) continue;
    final paise = parseAmountPaise(mt[0]!);
    if (paise == null || paise == 0) continue;
    final rest = said.substring(mt.end);
    // "3 din", "3 se 4 din", "15 August", "5 baje", "15 tarikh": never an amount.
    if (_timeAhead.hasMatch(rest) || _sizeAhead.hasMatch(rest)) continue;
    if (paise <= 3100 && (_timeAfterNext.hasMatch(rest) || _monthAhead.hasMatch(rest))) continue;
    // "Fe500D", "3BHK": part of a name, unless it is a unit or money.
    final unitAhead = startsWithUnit(rest) || _boraAhead.hasMatch(rest);
    if (_letter.hasMatch(rest) && !unitAhead && !_gluedPrice.hasMatch(rest)) continue;
    if (unitAhead) {
      // "rate 62 kilo" is a price; "20 bori" is not.
      final before = said.substring(0, mt.start);
      var start = before.lastIndexOf(RegExp(r'[,.;!?।\n]')) + 1;
      for (final earlier in spans) {
        if (earlier.end <= mt.start && earlier.end > start) start = earlier.end;
      }
      final clause = before.substring(start);
      if (!_priceBefore.hasMatch(clause.toLowerCase())) continue;
    }
    final s = AmountSpan(mt.start, mt.end, paise);
    spans.add(s);
    bare.add(s);
  }
  final talk = Talk(said, spans, splitAdditions: true);

  final payments = <String>[];
  for (final a in talk.amounts) {
    if (!talk.isWhole(a)) continue;
    final own = talk.ownWords(a);
    final ownText = {for (final w in own) w.text};
    if (ownText.any(_changeWords.contains)) continue;
    var basis = talk.basis(a, own);
    if (basis.quantity case final q? when !ownText.any(_totalWords.contains)) {
      final rate = ownText.any(_rateWords.contains) || ownText.contains('hisaab');
      final at = talk.words.take(a.first).lastOrNull?.text == 'at';
      // "2 ton sariya 62 ke rate se" can be per kg: then it is per what, ask.
      if (rate || at || label == 'rate') basis = PriceBasis(perUnit: const {'ton', 'quintal'}.contains(q.unit) ? null : q.unit);
    }
    final next = a.last + 1 < talk.words.length ? talk.words[a.last + 1] : null;
    if (bare.contains(a) &&
        next != null &&
        next.unit != null &&
        !_timeUnits.contains(next.unit) &&
        basis.perUnit == null &&
        own.any((w) => w.isPrice)) {
      basis = PriceBasis(perUnit: next.unit);
    }
    final canReadExtra = label == null || ((label == 'rate' || label == 'total') && a != talk.amounts.first);
    final tax = label == 'gst' || (canReadExtra && _isExtraItself(talk, a, basis, isTax: true));
    final freight = label == 'freight' || (!tax && canReadExtra && _isExtraItself(talk, a, basis, isTax: false));
    final payWord = label == null ? own.map((w) => _payTerms[w.text]).nonNulls.firstOrNull : null;
    final per = basis.perUnit ?? (freight ? _perIn(own) : null);
    final isFreight =
        freight && (!bare.contains(a) || label == 'freight' || per != null || own.any((w) => _freightMoneyWords.contains(w.text)));
    final priced = own.any((w) => w.isPrice) || basis.perUnit != null || basis.total;
    if (bare.contains(a) && !(priced || isFreight || tax || payWord != null || label == 'rate' || label == 'total')) continue;
    final p = a.paise;
    if (isFreight) {
      final before = talk.words.take(a.first).lastWhere(
        (w) => !const {'rs', 'inr'}.contains(w.text),
        orElse: () => talk.words[a.first],
      );
      if (before.clause == talk.words[a.first].clause && const {'including', 'includes', 'incl'}.contains(before.text)) {
        out.add(cell(QuoteField.freight, 'Delivery included', paise: 0));
      } else {
        out.add(cell(QuoteField.freight, per == null ? formatRupees(p) : '${formatRupees(p)} per ${unitLabels[per]}', paise: p, perUnit: per));
      }
    } else if (tax) {
      out.add(cell(QuoteField.gst, '${formatRupees(p)} GST', tax: TaxBasis.extra));
    } else if (payWord != null || label == 'payment') {
      payments.add('${formatRupees(p)} ${payWord ?? 'payment'}');
    } else if (label == 'delivery' || label == 'validity' || label == 'quantity' || label == 'item') {
      continue;
    } else if (per != null && label != 'total' && !_timeUnits.contains(per)) {
      out.add(cell(QuoteField.unitPrice, '${formatRupees(p)} per ${unitLabels[per]}', paise: p, perUnit: per));
    } else if (basis.total || label == 'total') {
      final q = basis.quantity ?? switch (_quantity(talk)) { final x? => (count: x.count, unit: x.unit), null => null };
      out.add(cell(QuoteField.total, formatRupees(p), paise: p, count: q?.count, countUnit: q?.unit));
    } else if (priced || label == 'rate') {
      out.add(cell(QuoteField.unitPrice, formatRupees(p), paise: p, note: 'Per what? Not said: ask'));
    }
  }

  // Quantity and item.
  if (label == 'item') {
    out.add(cell(QuoteField.item, _value(said)));
  } else {
    final q = _quantity(talk, one: label == 'quantity');
    if (q != null) {
      out.add(cell(QuoteField.quantity, quantityWords(q.count, q.unit), count: q.count, countUnit: q.unit));
      if (label == null) {
        final item = _itemNear(talk, q.at);
        if (item != null) out.add(cell(QuoteField.item, item));
      }
    }
  }

  // GST.
  if (out.every((c) => c.field != QuoteField.gst)) {
    final rm = _gstRate.firstMatch(lower);
    final rate = double.tryParse(rm?[1] ?? rm?[2] ?? '');
    final notIncluded = _gstNotIncluded.hasMatch(lower);
    final explicitlyIncluded = _gstIncluded.hasMatch(lower);
    final extra = notIncluded || (!explicitlyIncluded && _gstExtra.hasMatch(lower) && !_gstNotExtra.hasMatch(lower));
    final included = !extra && (explicitlyIncluded || _allInclusivePattern.hasMatch(lower));
    final pct = rate == null ? '' : '${_num(rate)}% ';
    if (included) {
      out.add(cell(QuoteField.gst, '${pct}GST included', tax: TaxBasis.included, taxRate: rate));
    } else if (extra) {
      out.add(cell(QuoteField.gst, rate == null ? 'GST extra, rate not said' : '${pct}GST extra', tax: TaxBasis.extra, taxRate: rate));
    } else if (rate != null) {
      out.add(cell(QuoteField.gst, '${pct}GST', tax: TaxBasis.unclear, taxRate: rate, note: 'Included or extra? Ask'));
    } else if (label == 'gst') {
      out.add(cell(QuoteField.gst, _value(said), tax: TaxBasis.unclear));
    }
  }

  // Freight said in words.
  if (out.every((c) => c.field != QuoteField.freight)) {
    final notFree = _freightNotFree.hasMatch(lower);
    final free = notFree ? null : _freightFree.firstMatch(lower);
    if (free != null) {
      final loading = RegExp('loading|लोडिंग').hasMatch(free[0]!);
      out.add(cell(QuoteField.freight, loading ? 'Loading free' : 'Free delivery', paise: loading ? null : 0));
    } else if (notFree || _freightExtra.hasMatch(lower)) {
      out.add(cell(QuoteField.freight, 'Extra, amount not said'));
    }
  }

  if (label == 'delivery' || label == 'validity') {
    final validity = label == 'validity';
    out.add(cell(validity ? QuoteField.validity : QuoteField.delivery, _when(lower, validity: validity) ?? _value(said)));
  } else if (label != 'payment') {
    for (final clause in lower.split(_timeClause)) {
      if (_hedge.hasMatch(clause) || _afterDelivery.hasMatch(clause) || _paymentPatterns.any((p) => p.$1.hasMatch(clause))) continue;
      final validity = _validityWords.hasMatch(clause);
      if (validity || _deliveryWords.hasMatch(clause) || _sendWords.hasMatch(clause)) {
        final when = _when(clause, validity: validity);
        if (when != null) out.add(cell(validity ? QuoteField.validity : QuoteField.delivery, when));
      }
    }
  }

  // Payment terms said in words.
  if (label == 'payment') {
    out.add(cell(QuoteField.payment, _value(said)));
  } else {
    for (final (re, words) in _paymentPatterns) {
      final mt = re.firstMatch(lower);
      if (mt == null) continue;
      final w = words(mt);
      if (payments.any((p) => p.contains('advance')) && w.startsWith('advance')) continue;
      if (payments.any((p) => p.contains('credit')) && w.startsWith('credit')) continue;
      if (w == 'pay on delivery' && payments.contains('rest on delivery')) continue;
      if (!payments.contains(w)) payments.add(w);
    }
    if (payments.isNotEmpty) {
      final joined = payments.join(', ');
      out.add(cell(QuoteField.payment, joined[0].toUpperCase() + joined.substring(1)));
    }
  }
  return out;
}

/// "20 boxes", "1 bag", "2.5 quintals".
String quantityWords(num count, String unit) {
  final label = unitLabels[unit] ?? unit;
  final plural = count == 1 ? label : (_plurals[unit] ?? label);
  return '${_num(count)} $plural';
}

const _plurals = {
  'box': 'boxes', 'bag': 'bags', 'piece': 'pieces', 'packet': 'packets', 'carton': 'cartons', 'bundle': 'bundles',
  'unit': 'units', 'trip': 'trips', 'litre': 'litres', 'ton': 'tons', 'quintal': 'quintals', 'm': 'm',
};

String _num(num n) => n == n.roundToDouble() ? n.round().toString() : n.toString();

/// A recap value without the trailing full stop.
String _value(String s) => s.trim().replaceFirst(RegExp(r'[.।]+$'), '');

const _timeUnits = {'day', 'month', 'hour', 'trip'};

const _sendIt = {'bhej', 'bhejo', 'bhejna', 'de', 'dena', 'भेज', 'भेजो', 'भेजना', 'दे', 'देना'};

/// The first "count unit" pair in [talk] that is not a price or a time. A
/// count of 1 is "per" ("ek bori 380 ki hai") unless [one] or it is asked for
/// or to be sent ("ek bori cement chahiye", "ek ton sariya bhej do").
({num count, String unit, int at})? _quantity(Talk talk, {bool one = false}) {
  final words = talk.words;
  for (final w in words) {
    if (w.unit == null || w.index == 0 || _timeUnits.contains(w.unit)) continue;
    final n = words[w.index - 1];
    final count = talk.countAt(n.index);
    if (n.amount != null || n.clause != w.clause || count == null || count <= 0) continue;
    final then = words.skip(w.index + 1).where((x) => !x.inUnit && !x.isContent).firstOrNull;
    if (count != 1 || one || (then != null && then.clause == w.clause && (then.isDemand || _sendIt.contains(then.text)))) {
      return (count: count, unit: w.unit!, at: w.index);
    }
  }
  return null;
}

/// The item a quantity is of: the content words after its unit ("20 bori
/// cement"), else the ones before its number ("cement ki 50 bori").
String? _itemNear(Talk talk, int unitAt) {
  final words = talk.words;
  final clause = words[unitAt].clause;
  bool usable(Word w) => w.isContent || RegExp(r'^\d+x\d+$').hasMatch(w.text);
  final after = <String>[];
  var i = unitAt + 1;
  while (i < words.length && words[i].inUnit) {
    i++;
  }
  for (; i < words.length && words[i].clause == clause && after.length < 4; i++) {
    final w = words[i];
    if (usable(w)) {
      after.add(w.text);
    } else if (!(w.links && after.isEmpty)) {
      break;
    }
  }
  if (after.isNotEmpty) return after.join(' ');
  final before = <String>[];
  for (var j = unitAt - 2; j >= 0 && words[j].clause == clause && before.length < 3; j--) {
    final w = words[j];
    if (usable(w)) {
      before.insert(0, w.text);
    } else if (!(w.links && before.isEmpty)) {
      break;
    }
  }
  return before.isEmpty ? null : before.join(' ');
}

// ---------------------------------------------------------------- recap

typedef _RecapLine = ({String? label, String value});

final _recapLabel = RegExp(
  r'^\s*(item|items|rate|price|unit price|quantity|qty|total|delivery|payment|validity|valid|gst|tax|freight|transport)\s*:\s*(.+)$',
  caseSensitive: false,
);

List<_RecapLine> _recapLines(String recap) {
  final out = <_RecapLine>[];
  for (var line in recap.split('\n')) {
    line = line.trim();
    if (line.isEmpty) continue;
    line = line.replaceFirst(RegExp(r'^as discussed:?\s*', caseSensitive: false), '');
    if (line.isEmpty) continue;
    final mt = _recapLabel.firstMatch(line);
    if (mt == null) {
      out.add((label: null, value: line));
      continue;
    }
    final label = switch (mt[1]!.toLowerCase()) {
      'item' || 'items' => 'item',
      'rate' || 'price' || 'unit price' => 'rate',
      'quantity' || 'qty' => 'quantity',
      'total' => 'total',
      'delivery' => 'delivery',
      'payment' => 'payment',
      'validity' || 'valid' => 'validity',
      'gst' || 'tax' => 'gst',
      _ => 'freight',
    };
    // "Total: ₹12,000, loading free": the total, then the rest as plain words.
    final value = mt[2]!.trim();
    out.add((label: label, value: value));
  }
  return out;
}

/// The latest turn that says the numbers of [value], or failing that shares
/// the most words with it.
int? _turnFor(String value, List<TurnRow> turns, Map<int, String> english) {
  final numbers = extractNumbers(value, skipAmbiguousStandalone: true);
  String both(TurnRow t) => '${t.textOriginal}\n${english[t.idx] ?? ''}';
  if (numbers.isNotEmpty) {
    for (final t in turns.reversed) {
      if (extractNumbers(both(t)).containsAll(numbers)) return t.idx;
    }
    for (final t in turns.reversed) {
      if (extractNumbers(both(t)).intersection(numbers).isNotEmpty) return t.idx;
    }
  }
  final terms = [for (final w in Talk(cleanText(value), const []).words) if (w.isContent) w.term];
  if (terms.isEmpty) return null;
  int? best;
  var bestScore = 0;
  for (final t in turns) {
    final theirs = [for (final w in Talk(cleanText(both(t)), const []).words) if (w.isContent) w.term];
    final score = terms.where((a) => theirs.any(a.same)).length;
    if (score > 0 && score >= bestScore) {
      best = t.idx;
      bestScore = score;
    }
  }
  return best;
}

// ---------------------------------------------------------------- words

final _bareNumber = RegExp(
  r'(?<![\d.,:/\-x₹$€£¥])\d[\d,]*(?:\.\d+)?(?:\s*(?:k|hazaar|hazar|hajar|lakh|lac|हज़ार|हजार|लाख)(?![\p{L}]))?(?![\d:x%])',
  caseSensitive: false,
  unicode: true,
);

/// "20 bora": [Talk] does not count these sacks, and they are still not a price.
final _boraAhead = RegExp(r'^\s*bora(?![\p{L}])', caseSensitive: false, unicode: true);

const _timeWord =
    r'(?:din|dino|days?|hafte|hafton|hafta|weeks?|ghante|ghanton|ghanta|hours?|hrs?|mahine|mahina|months?|'
    r'baje|bje|minutes?|mins?|tarikh|tareekh|tarik|st|nd|rd|th|am|pm|a\.m|p\.m|दिन|हफ्ते|हफ़्ते|घंटे|बजे|महीने|तारीख)';
const _rangePart =
    r'(?:\s*(?:se|to|or|ya|से|या|[-–/])\s*(?:\d+(?:\.\d+)?|do|teen|char|chaar|paanch|panch|saat|das|दो|तीन|चार|पांच|सात|दस))?';

const _dayType = r'working|business';
final _timeAhead = RegExp('^$_rangePart\\s*(?:(?:$_dayType)\\s+)?$_timeWord(?![\\p{L}])', caseSensitive: false, unicode: true);

/// "3 4 din": a range with nothing between its numbers.
final _timeAfterNext = RegExp('^\\s+\\d{1,2}\\s*$_timeWord(?![\\p{L}])', caseSensitive: false, unicode: true);

final _monthAhead = RegExp(
  '^$_rangePart\\s*(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|'
  r'may(?!\s+(?:be|not|have|change|vary|increase|decrease|go|come|take|cost|add|apply))|'
  r'june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|'
  r'जनवरी|फरवरी|फ़रवरी|मार्च|अप्रैल|मई|जून|जुलाई|अगस्त|सितंबर|सितम्बर|अक्टूबर|नवंबर|नवम्बर|दिसंबर|दिसम्बर)(?![\p{L}])',
  caseSensitive: false,
  unicode: true,
);

/// "3BHK", "12mm", "2 HP", "18 percent", "5 dollars": a size, model, percent or
/// other money, never a price in rupees.
final _sizeAhead = RegExp(
  '^\\s*(?:bhk|rk|mm|cm|inch|inches|hp|gsm|watt|watts|bedrooms?|बीएचके|$_pct|usd|dollars?|euros?|pounds?|dirhams?|डॉलर)(?![\\p{L}])',
  caseSensitive: false,
  unicode: true,
);

/// Letters stuck to a number that still leave it a price: "62rs", "62ka".
final _gluedPrice = RegExp(r'^(?:rs|rupay\p{L}*|rupee\p{L}*|ka|ke|ki|में|का|के|की|रु\p{L}*)(?![\p{L}])', caseSensitive: false, unicode: true);
final _letter = RegExp(r'^\p{L}', unicode: true);

final _priceBefore = RegExp(r'(?:rate|rates|bhav|bhaav|price|prices|daam|keemat|kimat|qimat|रेट|भाव|दाम|कीमत|प्राइस)(?![\p{L}])', unicode: true);

const _changeWords = {'kam', 'less', 'off', 'discount', 'chhoot', 'commission', 'zyada', 'jyada', 'कम', 'छूट', 'डिस्काउंट'};

/// Charges on top that are not freight: they are left out of the table.
const _labourWords = {'fitting', 'installation', 'labour', 'labor', 'majdoori', 'mazdoori', 'फिटिंग', 'लेबर', 'मजदूरी'};
const _taxWordSet = {'gst', 'tax', 'जीएसटी', 'टैक्स'};

const _perWords = {'per', 'har', 'prati', 'प्रति', 'हर', 'each'};
const _linkWords = {'ka', 'ke', 'ki', 'of', 'का', 'के', 'की'};
const _apartWords = {'extra', 'alag', 'se', 'एक्स्ट्रा', 'अलग', 'से'};
const _chargeWords = {'charge', 'charges', 'cost', 'चार्ज', 'lagega', 'lagegi', 'lagta', 'padega', 'लगेगा', 'लगेगी', 'पडेगा'};
const _isWords = {'is', 'will', 'be', 'amount', 'around', 'approx', 'about', 'hai', 'hoga', 'है', 'होगा'};
const _totalWords = {'total', 'kul', 'altogether', 'overall', 'टोटल', 'कुल'};
const _rateWords = {'rate', 'rates', 'bhav', 'bhaav', 'रेट', 'भाव'};
const _itemPriceWords = {
  ..._totalWords, ..._rateWords,
  'price', 'prices', 'priced', 'daam', 'keemat', 'kimat', 'qimat', 'दाम', 'कीमत', 'प्राइस',
};

/// Freight words that name only the charge: "transport" and "delivery" can
/// also be the service.
const _pureFreightWords = {'freight', 'bhada', 'bhaada', 'kiraya', 'भाडा', 'किराया'};

/// With one of these a bare number near a freight word is money. Not
/// "delivery": "delivery sector 45 mein".
const _freightMoneyWords = {
  ..._pureFreightWords, ..._linkWords, ..._apartWords, ..._chargeWords, ..._rateWords,
  'transport', 'transportation', 'loading', 'unloading', 'ट्रांसपोर्ट', 'लोडिंग',
};

bool _isTaxWord(Word w) => _taxWordSet.contains(w.text);
bool _isFreightWord(Word w) => w.isExtra && !_labourWords.contains(w.text) && !_isTaxWord(w);

/// The unit in a freight amount's own words, when the freight word stands
/// between the two: "20 rupaye freight per bag", "har bori pe 20 rupaye bhada".
String? _perIn(List<Word> own) {
  for (var i = 1; i < own.length; i++) {
    final w = own[i], prev = own[i - 1];
    if (w.unit == null || prev.index != w.index - 1) continue;
    if (_perWords.contains(prev.text) && (!_timeUnits.contains(w.unit) || w.unit == 'trip')) return w.unit;
    if ((prev.text == 'ek' || prev.text == 'एक') && !_timeUnits.contains(w.unit)) return w.unit;
  }
  return null;
}

/// Whether [a] is the GST or the freight itself ("freight ₹20 per bag",
/// "transport ka 500", "20 rupaye bhada"), not a price with GST or freight
/// said in the same breath ("₹380 per bag plus GST", "₹12,000 for 20 boxes
/// including delivery").
bool _isExtraItself(Talk talk, AmountSpan a, PriceBasis basis, {required bool isTax}) {
  final words = talk.words, clause = words[a.first].clause;
  final isExtra = isTax ? _isTaxWord : _isFreightWord;
  Word? at(int i) => i >= 0 && i < words.length && words[i].clause == clause ? words[i] : null;

  // The word first, with only small words up to the amount.
  for (var i = a.first - 1; at(i) != null && words[i].amount == null; i--) {
    final w = words[i];
    if (isExtra(w)) return !_beforeIncluded.contains(at(i - 1)?.text);
    if (_linkWords.contains(w.text) || _isWords.contains(w.text) || const {'charge', 'charges', 'चार्ज', 'rs', 'inr'}.contains(w.text)) {
      continue;
    }
    if (isTax) break;
    final count = at(i - 1)?.count ?? 1;
    if (!(_apartWords.contains(w.text) || _chargeWords.contains(w.text) || _rateWords.contains(w.text) || _perWords.contains(w.text) || w.inUnit && count == 1)) {
      break;
    }
  }

  // The amount first. An item, a price word or a total makes it the price.
  final before = [for (var i = a.first - 1; at(i) != null && words[i].amount == null; i--) words[i]];
  if (basis.total || (isTax && basis.perUnit != null) || before.any((w) => _itemPriceWords.contains(w.text))) return false;
  var perUnit = false;
  for (var i = a.last + 1; at(i) != null && words[i].amount == null; i++) {
    final w = words[i];
    if (isExtra(w)) {
      final next = at(i + 1)?.text;
      if (perUnit && !_pureFreightWords.contains(w.text) && !const {'charge', 'charges', 'चार्ज'}.contains(next)) return false;
      if (const {'saath', 'sath', 'साथ', 'bina', 'बिना'}.contains(at(i + 2)?.text)) return false;
      // "380 rupaye GST lagega" is a price, and "delivery free", "GST extra" say nothing of the amount.
      return next == null ||
          _linkWords.contains(next) ||
          _isWords.contains(next) ||
          (!isTax && (_chargeWords.contains(next) || _perWords.contains(next)));
    }
    if (_linkWords.contains(w.text) || _apartWords.contains(w.text) || w.text == 'for') continue;
    if (isTax || !(_perWords.contains(w.text) || w.inUnit) || before.any((w) => w.isContent)) return false;
    perUnit = true;
  }
  return false;
}

const _beforeIncluded = {
  'including', 'incl', 'with', 'excluding', 'excl', 'without', 'bina', 'बिना', 'free', 'muft', 'fri', 'फ्री', 'मुफ्त',
};

/// Payment words in an amount's own clause, in English.
const _payTerms = {
  'advance': 'advance', 'एडवांस': 'advance', 'credit': 'credit', 'udhaar': 'credit', 'udhar': 'credit', 'उधार': 'credit',
  'token': 'token', 'टोकन': 'token', 'balance': 'balance', 'baaki': 'balance', 'baki': 'balance', 'बाकी': 'balance',
  'deposit': 'deposit', 'jama': 'deposit', 'payment': 'payment', 'पेमेंट': 'payment',
};

const _gstWord = r'(?:gst|tax|जीएसटी|टैक्स)';
const _pct = r'(?:%|per\s*cent|pratishat|प्रतिशत|परसेंट)';
final _gstRate = RegExp(
  '(\\d{1,2}(?:\\.\\d+)?)\\s*$_pct\\s*(?:ka\\s+|ki\\s+|का\\s+)?$_gstWord|$_gstWord\\s*(?:[\\p{L}]+\\s+){0,2}?(?:@\\s*)?(\\d{1,2}(?:\\.\\d+)?)\\s*$_pct',
  unicode: true,
);

const _no = '(?:nahi|nhi|नही|नाही)';

/// "nahi" after a phrase, with at most two small words between them, never
/// across "hai" or punctuation: "GST included rate nahi hai".
const _thenNo =
    r'(?:(?:toh|to|bhi|hi|abhi|kiya|ki|kar|hua|hota|wala|wali|wale|rate|rates|price|bhav|bhaav|daam|quote|total|amount|bill|charge|charges|'
    'तो|भी|ही|अभी|किया|हुआ|वाला|वाली|वाले|रेट|प्राइस|भाव|दाम|टोटल|चार्ज)\\s+){0,2}$_no';

/// "not" before a phrase: "isn't a GST inclusive".
const _notBefore = "(?:(?<![\\p{L}])not|n['’]t)\\s+(?:an?\\s+)?";

/// "will not be", "hasn't been", "not".
const _auxNot = "(?:(?:is|are|was|will|has)\\s+)?(?:not|\\p{L}+n['’]t)\\s+(?:be(?:en)?\\s+)?";

/// GST with its rate on either side, and "in this" after it: "18% GST", "GST
/// 18%", "GST isme".
const _rateOfGst = '(?:\\d{1,2}(?:\\.\\d+)?\\s*$_pct\\s*)?';
const _gstAny = '(?:$_gstWord\\s*(?:@\\s*)?$_rateOfGst(?:(?:isme|ismein|aapko|apko|toh|to|bhi|इसमें|इसमे|तो|भी)\\s+){0,2})';
const _gstThenIncluded =
    '$_gstAny(?:is\\s+)?(?:incl\\p{L}*\\.?|ke saath|ke sath|sahit|samet|shamil|mila ke|milake|jod ke|सहित|समेत|शामिल|मिला के|के साथ)';
const _includingGst = '(?:incl\\p{L}*\\.?(?:\\s+of)?|with|sahit|ke saath|ke sath)\\s*(?:the\\s+)?$_rateOfGst$_gstWord';
const _allInclusive = '(?:all|sab)[ -]?(?:inclusive|mila ke)';
final _gstIncluded = RegExp('$_gstThenIncluded|$_includingGst', unicode: true);
final _allInclusivePattern = RegExp(_allInclusive, unicode: true);

/// "GST included nahi hai", "not GST inclusive", "GST isn't included".
final _gstNotIncluded = RegExp(
  '(?:$_gstThenIncluded|$_includingGst|$_allInclusive)\\s+$_thenNo'
  // "GST included hai nahi", but not "GST included hai, nahi to..." or a question.
  '|(?:$_gstThenIncluded|$_includingGst)\\s+(?:hai|है)\\s+$_no\\p{M}*\\p{L}*\\s*(?:\$|[.,!।])'
  '|$_notBefore$_rateOfGst(?:$_gstThenIncluded|$_includingGst|$_allInclusive)'
  '|$_gstAny${_auxNot}incl'
  // "Included nahi hai GST", "nahi hai GST included".
  '|(?:incl\\p{L}*|shamil|शामिल)\\s+$_no\\p{M}*\\p{L}*\\s+(?:(?:hai|है)\\s+)?$_gstWord'
  '|$_no\\p{M}*\\p{L}*\\s+(?:hai|है)\\s+$_gstThenIncluded(?!\\p{L}|\\s*(?:hai|है))',
  unicode: true,
);
const _gstThenExtra =
    '$_gstAny(?:is\\s+|will be\\s+)?(?:(?:ka|ki|का|की)\\s+)?(?:extra|alag|additional|upar|separate|plus|lagega|lagegi|lagta|lagti|अलग|ऊपर|उपर|एक्स्ट्रा|लगेगा|लगेगी)';
final _gstExtra = RegExp(
  '$_gstThenExtra|$_gstWord\\s+(?:ke|के)\\s+(?:bina|बिना)'
  '|(?:plus|\\+|प्लस|exclu\\p{L}*\\.?(?:\\s+of)?|excl\\.?|without|bina|बिना)\\s*$_rateOfGst$_gstWord',
  unicode: true,
);

/// "GST alag se nahi lagega", "no GST extra": not on top, and not said to be
/// included.
final _gstNotExtra = RegExp('(?<![\\p{L}])no\\s+$_gstThenExtra|$_gstThenExtra(?:\\s+(?:se|से))?\\s+$_no', unicode: true);

const _freightWord =
    r'(?:loading|unloading|delivery|transport(?:ation)?|freight|bhada|bhaada|kiraya|shipping|डिलीवरी|ट्रांसपोर्ट|भाड़ा|किराया|लोडिंग)';
const _freightMod = r'(?:(?:ka|ki|का|की)\s+)?(?:(?:charges?|चार्ज)\s+)?';
const _freightThenIncluded =
    '$_freightWord\\s+$_freightMod(?:is\\s+)?(?:free|muft|fri(?!\\p{L})|फ्री|मुफ्त|included|inclusive|include|incl\\.?|ke saath|ke sath|sahit|shamil|सहित|शामिल|के साथ)';
const _freightNoCharge =
    '$_freightWord\\s+$_freightMod(?:nahi|nahin|नहीं|नही)\\s*(?:lagega|lagegi|lagenge|लगेगा|लगेगी|लगेंगे)';
const _includingFreight =
    '(?:free\\s*(?:home\\s*|site\\s*)?|including|incl\\.?|inclusive of)\\s*(?:home\\s*|site\\s*)?$_freightWord';
final _freightFree = RegExp('$_freightThenIncluded|$_freightNoCharge|$_includingFreight', unicode: true);
final _freightNotFree = RegExp(
  '(?:$_freightThenIncluded|$_includingFreight)\\s+$_thenNo'
  '|$_notBefore(?:$_freightThenIncluded|$_includingFreight)'
  '|$_freightWord\\s*(?:charges?\\s+)?$_auxNot(?:free|incl)',
  unicode: true,
);
final _freightExtra = RegExp(
  '(?:delivery|transport|freight|bhada|bhaada|kiraya|भाड़ा|किराया)\\s*(?:charges?)?\\s*(?:is\\s+|will be\\s+)?'
  '(?:extra|alag|aapka|apka|aapki taraf|your side|separate|अलग|आपका)',
  unicode: true,
);

/// Words that make a time a delivery time.
final _deliveryWords = RegExp(
  r'deliver|dispatch|pahunch|pohoch|supply|site pe|site par|maal aa|maal mil|डिलीवरी|पहुं|पहुँच',
  unicode: true,
);

/// Weaker ones ("bhej", "mil jayega"): also said of money, so they count only
/// in a line with no payment in it.
final _sendWords = RegExp(r'bhej|mil jayega|aa jayega|ready|भेज|मिल जाएगा|आ जाएगा', unicode: true);
final _timeClause = RegExp(
  r'(?<!\d)[,.]|[,.](?!\d)|[;!?।\n]|\b(?:and|but|aur|lekin)\b',
);

/// "Rest within 7 days of delivery", "delivery ke 15 din baad": counted from
/// the delivery, not the time of it.
final _afterDelivery = RegExp(
  r'(?:days?|weeks?|months?)\s+(?:of|after|from)\s+(?:the\s+)?(?:delivery|dispatch)|after\s+(?:the\s+)?(?:delivery|dispatch)|'
  r'(?:delivery|dispatch|डिलीवरी)\s+(?:hone\s+|होने\s+)?(?:ke|के)\s+(?:\S+\s+(?:din|hafte|mahine|दिन|हफ्ते|महीने)\s+)?(?:baad|ke\s+andar|बाद|के\s+अंदर)',
  unicode: true,
);

/// "Shayad Saturday ko": a maybe is not a delivery time or a validity.
final _hedge = RegExp(r'(?<![\p{L}])(?:shayad|maybe|perhaps|ho sakta|शायद)(?![\p{L}])', unicode: true);
final _validityWords = RegExp(
  r'valid|validity|offer|(?:ye|yeh|is|this|ये|यह|इस)\s+(?:rate|price|bhav|daam|रेट|भाव)|rate\s+\w+\s+tak|'
  r'price\s+(?:holds?|stays?)|वैलिड|लागू',
  unicode: true,
);

const _numberWords = {
  'ek': '1', 'one': '1', 'do': '2', 'two': '2', 'teen': '3', 'three': '3', 'char': '4', 'chaar': '4', 'four': '4',
  'paanch': '5', 'panch': '5', 'five': '5', 'saat': '7', 'seven': '7', 'das': '10', 'ten': '10', 'pandrah': '15',
  'fifteen': '15', 'dedh': '1.5', 'एक': '1', 'दो': '2', 'तीन': '3', 'चार': '4', 'पांच': '5', 'सात': '7', 'दस': '10',
};
final _duration = RegExp(
  r'(?<![\p{L}\d.])(\d+(?:\.\d+)?|ek|one|do|two|teen|three|char|chaar|four|paanch|panch|five|saat|seven|das|ten|pandrah|fifteen|dedh|'
  r'एक|दो|तीन|चार|पांच|सात|दस)(?:\s*(?:se|[-–]|to|or|ya|से|या)\s*(\d+|do|teen|char|chaar|paanch|panch|saat|das|दो|तीन|चार|पांच|सात|दस))?\s*'
  '(?:(?<dayType>$_dayType)\\s+)?'
  r'(din|dino|days?|hafte|hafton|hafta|weeks?|ghante|ghanton|hours?|mahine|months?|दिन|हफ्ते|हफ़्ते|घंटे|महीने)(?![\p{L}])',
  unicode: true,
);
const _weekdays = {
  'monday': 'Monday', 'somvar': 'Monday', 'सोमवार': 'Monday', 'tuesday': 'Tuesday', 'mangalvar': 'Tuesday',
  'मंगलवार': 'Tuesday', 'wednesday': 'Wednesday', 'budhvar': 'Wednesday', 'बुधवार': 'Wednesday', 'thursday': 'Thursday',
  'guruvar': 'Thursday', 'गुरुवार': 'Thursday', 'friday': 'Friday', 'shukravar': 'Friday', 'शुक्रवार': 'Friday',
  'saturday': 'Saturday', 'shanivar': 'Saturday', 'शनिवार': 'Saturday', 'sunday': 'Sunday', 'ravivar': 'Sunday',
  'रविवार': 'Sunday',
};
final _weekday = RegExp('(?<![\\p{L}])(${_weekdays.keys.join('|')})(?![\\p{L}])', unicode: true);
final _dayOfMonth = RegExp(r'(?<![\d])(\d{1,2})\s*(?:tarikh|tareekh|tarik|तारीख|st|nd|rd|th)(?![\p{L}])', unicode: true);
final _today = RegExp(r'(?<![\p{L}])(?:aaj|today|आज)(?![\p{L}])', unicode: true);
final _tomorrow = RegExp(r'(?<![\p{L}])(?:kal|tomorrow|कल)(?![\p{L}])', unicode: true);
final _dayAfter = RegExp(r'(?<![\p{L}])(?:parso|parson|परसों)(?![\p{L}])|day after tomorrow', unicode: true);
final _thisWeek = RegExp(r'this week|is hafte|isi hafte|इस हफ्ते', unicode: true);

/// A time said in [lower], in English: "in 3 days" / "for 7 days" (a
/// validity), "by Friday" / "till Friday", "tomorrow", "by the 15th".
String? _when(String lower, {required bool validity}) {
  final d = _duration.firstMatch(lower);
  if (d != null) {
    final from = _numberWords[d[1]] ?? d[1]!;
    final to = d[2] == null ? null : (_numberWords[d[2]] ?? d[2]!);
    final unit = switch (d[4]!) {
      'din' || 'dino' || 'day' || 'days' || 'दिन' => 'day',
      'hafte' || 'hafton' || 'hafta' || 'week' || 'weeks' || 'हफ्ते' || 'हफ़्ते' => 'week',
      'ghante' || 'ghanton' || 'hour' || 'hours' || 'घंटे' => 'hour',
      _ => 'month',
    };
    final n = to == null ? from : '$from to $to';
    final plural = to != null || from != '1';
    final dayType = d.namedGroup('dayType');
    return '${validity ? 'for' : 'in'} $n ${dayType == null ? '' : '$dayType '}$unit${plural ? 's' : ''}';
  }
  final w = _weekday.firstMatch(lower);
  if (w != null) return '${validity ? 'till' : 'by'} ${_weekdays[w[1]]}';
  final dm = _dayOfMonth.firstMatch(lower);
  if (dm != null) {
    final n = int.parse(dm[1]!);
    final suffix = (n % 100 >= 11 && n % 100 <= 13) ? 'th' : switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' };
    return '${validity ? 'till' : 'by'} the $n$suffix';
  }
  if (_thisWeek.hasMatch(lower)) return 'this week';
  if (_dayAfter.hasMatch(lower)) return validity ? 'till the day after tomorrow' : 'day after tomorrow';
  if (_tomorrow.hasMatch(lower)) return validity ? 'till tomorrow' : 'tomorrow';
  if (_today.hasMatch(lower)) return validity ? 'today only' : 'today';
  return null;
}

final List<(RegExp, String Function(RegExpMatch))> _paymentPatterns = [
  (RegExp('(\\d{1,3})\\s*$_pct\\s*(?:advance|एडवांस)', unicode: true), (m) => '${m[1]}% advance'),
  (
    RegExp(r'(?:full|pura|poora|pure|100\s*%)\s*(?:advance|एडवांस)|advance\s*(?:me|mein|में)\s*(?:full|pura|poora)', unicode: true),
    (_) => 'full advance',
  ),
  (
    RegExp(
      r'(\d+)\s*(?:din|days?|दिन)\s*(?:ka|ki|ke|of|का|की)?\s*(?:credit|udhaar|udhar|उधार)|(?:credit|udhaar|udhar|उधार)\s*(?:of|for)?\s*(\d+)\s*(?:din|days?|दिन)',
      unicode: true,
    ),
    (m) => '${m[1] ?? m[2]} days credit',
  ),
  (
    RegExp(
      r'(?:baaki|baki|rest|balance|remaining|बाकी)\s*(?:payment\s*|paisa\s*|paise\s*)?(?:on\s+|after\s+)?(?:delivery|maal milne)',
      unicode: true,
    ),
    (_) => 'rest on delivery',
  ),
  (
    RegExp(
      r'cash on delivery|(?<![\p{L}])cod(?![\p{L}])|delivery\s*(?:pe|par|ke baad|ke time|पे|पर)\s*(?:payment|paisa|paise|pay|पेमेंट|पैसे)|'
      r'(?:payment|paisa|paise|पेमेंट|पैसे)\s*delivery\s*(?:pe|par|पे|पर)|maal milne\s*(?:pe|par|ke baad)|payment on delivery|pay on delivery',
      unicode: true,
    ),
    (_) => 'pay on delivery',
  ),
  (RegExp(r'(?<![\p{L}])(?:advance|एडवांस)(?![\p{L}])', unicode: true), (_) => 'advance, amount not said'),
  (RegExp(r'(?<![\p{L}])(?:credit|udhaar|udhar|उधार)(?![\p{L}])', unicode: true), (_) => 'credit, days not said'),
];
