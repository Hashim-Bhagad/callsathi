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

  /// A unit price's unit key (`unitLabels`); null when nobody said per what.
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
QuoteComparison compareQuotes(MemoryDatabase m, List<int> callIds, {bool Function(String e164)? isPrivate}) {
  final columns = <QuoteColumn>[];
  var leftOut = 0;
  for (final id in {...callIds}.take(QuoteComparison.maxCalls)) {
    final col = _column(m, id, isPrivate);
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

QuoteColumn? _column(MemoryDatabase m, int callId, bool Function(String)? isPrivate) {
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

  final found = <_Found>[];
  void add(Iterable<QuoteCell> cells, {required int rank, required int order}) {
    for (final c in cells) {
      found.add(_Found(c, rank, order));
    }
  }

  // Each turn as said, then its English line (which wins a tie).
  for (final t in turns) {
    final rank = t.speaker == 'user' ? 1 : 2;
    add(analyseQuoteLine(t.textOriginal, src(t.idx)), rank: rank, order: t.idx * 2);
    if (english[t.idx] case final en? when en != t.textOriginal) {
      add(analyseQuoteLine(en, src(t.idx)), rank: rank, order: t.idx * 2 + 1);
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
      cells.putIfAbsent(c.field, () => c);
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
  final withFreight = freightUnknown.isEmpty;
  final values = {
    for (final c in cols)
      c.callId: c[QuoteField.total]!.paise! * gst.factors![c.callId]! + (withFreight ? c[QuoteField.freight]!.paise! : 0),
  };
  final notes = [
    ?gst.note,
    if (withFreight)
      'Freight is added to each total.'
    else
      'Freight is not known for ${_names(freightUnknown)}: the totals may change.',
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
  final lower = said.toLowerCase();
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
    // "3 din", "5 baje", "15 tarikh": a time, never an amount.
    if (_timeAhead.hasMatch(rest) || _sizeAhead.hasMatch(rest)) continue;
    // "Fe500D", "3BHK": part of a name, unless it is a unit or money.
    if (_letter.hasMatch(rest) && !_unitAhead.hasMatch(rest) && !_gluedPrice.hasMatch(rest)) continue;
    if (_unitAhead.hasMatch(rest)) {
      // "rate 62 kilo" is a price; "20 bori" is not.
      final before = said.substring(0, mt.start);
      final clause = before.substring(before.lastIndexOf(RegExp(r'[,.;!?।\n]')) + 1);
      if (!_priceBefore.hasMatch(clause.toLowerCase())) continue;
    }
    final s = AmountSpan(mt.start, mt.end, paise);
    spans.add(s);
    bare.add(s);
  }
  final talk = Talk(said, spans);

  final payments = <String>[];
  for (final a in talk.amounts) {
    if (!talk.isWhole(a)) continue;
    final own = talk.ownWords(a);
    final ownText = {for (final w in own) w.text};
    if (ownText.any(_changeWords.contains)) continue;
    var basis = talk.basis(a, own);
    final next = a.last + 1 < talk.words.length ? talk.words[a.last + 1] : null;
    if (bare.contains(a) &&
        next != null &&
        next.unit != null &&
        !_timeUnits.contains(next.unit) &&
        basis.perUnit == null &&
        own.any((w) => w.isPrice)) {
      basis = PriceBasis(perUnit: next.unit);
    }
    final tax = ownText.any(_taxWordSet.contains);
    final freight = !tax && own.any((w) => w.isExtra && !_labourWords.contains(w.text));
    final payWord = own.map((w) => _payTerms[w.text]).nonNulls.firstOrNull;
    final priced = own.any((w) => w.isPrice) || basis.perUnit != null || basis.total;
    if (bare.contains(a) && !(priced || freight || tax || payWord != null || label == 'rate' || label == 'total')) continue;
    final p = a.paise;
    final per = basis.perUnit;
    if (freight || label == 'freight') {
      out.add(cell(QuoteField.freight, per == null ? formatRupees(p) : '${formatRupees(p)} per ${unitLabels[per]}', paise: p));
    } else if (tax || label == 'gst') {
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
    final q = _quantity(talk);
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
    final included = _gstIncluded.hasMatch(lower);
    final extra = !included && _gstExtra.hasMatch(lower);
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
    final free = _freightFree.firstMatch(lower) ?? _freeFreight.firstMatch(lower);
    if (free != null) {
      final loading = RegExp('loading|लोडिंग').hasMatch(free[0]!);
      out.add(cell(QuoteField.freight, loading ? 'Loading free' : 'Free delivery', paise: loading ? null : 0));
    } else if (_freightExtra.hasMatch(lower)) {
      out.add(cell(QuoteField.freight, 'Extra, amount not said'));
    }
  }

  // Validity, then delivery time.
  final hedged = label == null && _hedge.hasMatch(lower);
  final paid = payments.isNotEmpty || _paymentPatterns.any((p) => p.$1.hasMatch(lower));
  if (hedged) {
    // Nothing firm about time in a maybe.
  } else if (label == 'validity' || _validityWords.hasMatch(lower)) {
    final w = _when(lower, validity: true);
    if (w != null) {
      out.add(cell(QuoteField.validity, w));
    } else if (label == 'validity') {
      out.add(cell(QuoteField.validity, _value(said)));
    }
  } else if (label == 'delivery' || _deliveryWords.hasMatch(lower) || (!paid && _sendWords.hasMatch(lower))) {
    final w = _when(lower, validity: false);
    if (w != null) {
      out.add(cell(QuoteField.delivery, w));
    } else if (label == 'delivery') {
      out.add(cell(QuoteField.delivery, _value(said)));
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

/// The first "count unit" pair in [talk] that is not a price or a time.
({num count, String unit, int at})? _quantity(Talk talk) {
  final words = talk.words;
  for (final w in words) {
    if (w.unit == null || w.index == 0 || _timeUnits.contains(w.unit)) continue;
    final n = words[w.index - 1];
    if (n.amount == null && n.clause == w.clause && n.count != null && n.count! > 0) {
      return (count: n.count!, unit: w.unit!, at: w.index);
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
  r'(?<![\d.,:/\-x₹])\d[\d,]*(?:\.\d+)?(?:\s*(?:k|hazaar|hazar|hajar|lakh|lac|हज़ार|हजार|लाख)(?![\p{L}]))?(?![\d:x%])',
  caseSensitive: false,
  unicode: true,
);

final _unitAhead = RegExp(
  r'^\s*(?:kg|kgs|kilo|kilos|kilogram|kilograms|gram|grams|gm|quintal|quintals|kuntal|ton|tons|tonne|tonnes|litre|litres|'
  r'liter|liters|ltr|boxes|box|peti|pieces|piece|pcs|nag|dozen|bags|bag|bori|bora|boriyan|katta|packets|packet|cartons|'
  r'carton|feet|foot|ft|sq\.?\s?ft|sqft|square|metres|metre|meters|meter|mtr|units|unit|bundles|bundle|'
  r'किलो|बोरी|बोरा|पेटी|टन|क्विंटल|पीस|बॉक्स|फुट|मीटर)(?![\p{L}])',
  caseSensitive: false,
  unicode: true,
);

final _timeAhead = RegExp(
  r'^\s*(?:din|dino|days?|hafte|hafta|weeks?|ghante|ghanta|hours?|hrs?|mahine|mahina|months?|baje|bje|minutes?|mins?|'
  r'tarikh|tareekh|tarik|st|nd|rd|th|am|pm|a\.m|p\.m|दिन|हफ्ते|घंटे|बजे|महीने|तारीख)(?![\p{L}])',
  caseSensitive: false,
  unicode: true,
);

/// "3BHK", "12mm", "2 HP": a size or a model, never a price.
final _sizeAhead = RegExp(
  r'^\s*(?:bhk|rk|mm|cm|inch|inches|hp|gsm|watt|watts|bedroom|bedrooms|बीएचके)(?![\p{L}])',
  caseSensitive: false,
  unicode: true,
);

/// Letters stuck to a number that still leave it a price: "62rs", "62ka".
final _gluedPrice = RegExp(r'^(?:rs|rupay\p{L}*|rupee\p{L}*|ka|ke|ki|में|का|के|की|रु\p{L}*)(?![\p{L}])', caseSensitive: false, unicode: true);
final _letter = RegExp(r'^\p{L}', unicode: true);

final _priceBefore = RegExp(r'(?:rate|rates|bhav|bhaav|price|daam|keemat|kimat|रेट|भाव|दाम|कीमत)(?![\p{L}])', unicode: true);

const _changeWords = {'kam', 'less', 'off', 'discount', 'chhoot', 'commission', 'zyada', 'jyada', 'कम', 'छूट', 'डिस्काउंट'};

/// Charges on top that are not freight: they are left out of the table.
const _labourWords = {'fitting', 'installation', 'labour', 'labor', 'majdoori', 'mazdoori', 'फिटिंग', 'लेबर', 'मजदूरी'};
const _taxWordSet = {'gst', 'tax', 'जीएसटी', 'टैक्स'};

/// Payment words in an amount's own clause, in English.
const _payTerms = {
  'advance': 'advance', 'एडवांस': 'advance', 'credit': 'credit', 'udhaar': 'credit', 'udhar': 'credit', 'उधार': 'credit',
  'token': 'token', 'टोकन': 'token', 'balance': 'balance', 'baaki': 'balance', 'baki': 'balance', 'बाकी': 'balance',
  'deposit': 'deposit', 'jama': 'deposit', 'payment': 'payment', 'पेमेंट': 'payment',
};

const _gstWord = r'(?:gst|tax|जीएसटी|टैक्स)';
const _pct = r'(?:%|percent|pratishat|प्रतिशत)';
final _gstRate = RegExp(
  '(\\d{1,2}(?:\\.\\d+)?)\\s*$_pct\\s*(?:ka\\s+|ki\\s+|का\\s+)?$_gstWord|$_gstWord\\s*(?:[\\p{L}]+\\s+){0,2}?(?:@\\s*)?(\\d{1,2}(?:\\.\\d+)?)\\s*$_pct',
  unicode: true,
);

/// GST with its rate on either side: "18% GST", "GST 18%".
const _gstAny = '(?:$_gstWord\\s*(?:@\\s*)?(?:\\d{1,2}(?:\\.\\d+)?\\s*$_pct\\s*)?)';
final _gstIncluded = RegExp(
  '$_gstAny(?:is\\s+)?(?:included|inclusive|incl|including|ke saath|ke sath|sahit|shamil|mila ke|milake|jod ke|सहित|शामिल|मिला के|के साथ)'
  '|(?:including|incl\\.?|inclusive of|with|sahit|ke saath|ke sath)\\s*(?:\\d{1,2}(?:\\.\\d+)?\\s*%\\s*)?$_gstWord'
  '|(?:all|sab)[ -]?(?:inclusive|inclusive rate|mila ke)',
  unicode: true,
);
final _gstExtra = RegExp(
  '$_gstAny(?:is\\s+|will be\\s+)?(?:extra|alag|alag se|additional|upar|separate|plus|lagega|lagegi|lagta|lagti|अलग|ऊपर|उपर|एक्स्ट्रा|लगेगा|लगेगी)'
  '|(?:plus|\\+|excluding|excl\\.?|exclusive of)\\s*(?:\\d{1,2}(?:\\.\\d+)?\\s*%\\s*)?$_gstWord',
  unicode: true,
);

const _freightWord =
    r'(?:loading|unloading|delivery|transport(?:ation)?|freight|bhada|bhaada|kiraya|shipping|डिलीवरी|ट्रांसपोर्ट|भाड़ा|किराया|लोडिंग)';
final _freightFree = RegExp(
  '$_freightWord\\s*(?:charges?|ka|ki|का|की)?\\s*(?:is\\s+)?(?:free|muft|fri|फ्री|मुफ्त|included|inclusive|nahi lagega|nahin lagega|नहीं लगेगा)',
  unicode: true,
);
final _freeFreight = RegExp(r'free\s*(?:home\s*|site\s*)?(?:delivery|loading|transport|shipping)');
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
  r'एक|दो|तीन|चार|पांच|सात|दस)(?:\s*(?:se|-|to|से)\s*(\d+|do|teen|char|paanch|दो|तीन|चार|पांच))?\s*'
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
    final unit = switch (d[3]!) {
      'din' || 'dino' || 'day' || 'days' || 'दिन' => 'day',
      'hafte' || 'hafton' || 'hafta' || 'week' || 'weeks' || 'हफ्ते' || 'हफ़्ते' => 'week',
      'ghante' || 'ghanton' || 'hour' || 'hours' || 'घंटे' => 'hour',
      _ => 'month',
    };
    final n = to == null ? from : '$from to $to';
    final plural = to != null || from != '1';
    return '${validity ? 'for' : 'in'} $n $unit${plural ? 's' : ''}';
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
  (RegExp(r'(\d{1,3})\s*(?:%|percent)\s*(?:advance|एडवांस)', unicode: true), (m) => '${m[1]}% advance'),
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
