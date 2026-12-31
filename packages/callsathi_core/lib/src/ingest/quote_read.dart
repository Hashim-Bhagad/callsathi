/// "Read quote details": on the User's tap, one small model call per
/// selected Call that reads only its price lines, for the terms the phone
/// could not find in what Memory already holds (`retrieval/quote_compare.dart`).
///
/// - Never automatic, never in bulk: only the Calls on the comparison, at most
///   [QuoteComparison.maxCalls], and only their turns about the quote (amounts,
///   rates, GST, freight, delivery, validity, payment), with one turn either
///   side. A Private person's Call, a Sample Call or a missed Call is never sent.
/// - Every value the model gives must point at a turn that was sent, and every
///   number in it must have been said in that turn or the turns next to it.
///   Anything else is dropped, never shown.
/// - The answer is kept in `meta` under [quoteDetailsKey] with
///   [quotePromptVersion] and the Call's `ingest_rev`, so the same Call is
///   never asked twice, and a Call transcribed again can be read again.
///   Erasing the Call (or its Person) removes it (`deleteCallMeta`).
///
/// Independent of `digestPromptVersion` and `inquiryPromptVersion`.
library;

import 'dart:async';
import 'dart:convert';

import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/database.dart';
import '../memory/models.dart';
import '../memory/repositories.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import '../retrieval/quote_compare.dart';
import '../retrieval/quote_words.dart' show unitLabels;

/// Bump when the prompt, schema or checks change. Stored answers from an
/// older version count as not read; nothing is re-read until the User taps.
const int quotePromptVersion = 1;

/// At most this many turns per request...
const int quoteMaxTurns = 36;

/// ...and this many characters of turn text.
const int quoteMaxChars = 3000;

/// A turn worth sending: it says a number or a quote word.
final _quoteTurn = RegExp(
  r'\d|rate|price|bhav|bhaav|daam|keemat|kimat|total|gst|tax|freight|transport|delivery|deliver|bhada|bhaada|kiraya|'
  r'loading|advance|credit|udhaar|udhar|payment|cash|valid|offer|din|days?|hafte|week|rupaye|rupees|rs|₹|hazaar|hazar|'
  r'lakh|sau|kilo|bori|peti|box|bag|quintal|ton|'
  r'रेट|भाव|दाम|कीमत|टोटल|जीएसटी|टैक्स|भाड़ा|डिलीवरी|एडवांस|उधार|पेमेंट|दिन|हफ्ते|रुपये|रुपए|हजार|हज़ार|लाख|सौ|किलो|बोरी',
  caseSensitive: false,
  unicode: true,
);

/// The turns of a Call to send: the quote turns and one turn either side,
/// within [quoteMaxTurns] and [quoteMaxChars]. When there are too many the
/// neighbours go first, then the oldest quote turns (the last word on a
/// price is the one that counts).
List<TurnRow> quoteTurnsToSend(List<TurnRow> turns, {int maxTurns = quoteMaxTurns, int maxChars = quoteMaxChars}) {
  final core = <int>{for (final (i, t) in turns.indexed) if (_quoteTurn.hasMatch(t.textOriginal)) i};
  if (core.isEmpty) return const [];
  final withNeighbours = <int>{for (final i in core) ...[i - 1, i, i + 1]}..removeWhere((i) => i < 0 || i >= turns.length);
  bool fits(Iterable<int> ix) =>
      ix.length <= maxTurns && ix.fold<int>(0, (n, i) => n + turns[i].textOriginal.length) <= maxChars;
  if (fits(withNeighbours)) return [for (final i in withNeighbours.toList()..sort()) turns[i]];
  final kept = core.toList()..sort();
  while (kept.length > 1 && !fits(kept)) {
    kept.removeAt(0);
  }
  return [for (final i in kept) turns[i]];
}

/// The strict output contract.
Map<String, dynamic> quoteJsonSchema() {
  Map<String, dynamic> nullable(Map<String, dynamic> t) => {
    ...t,
    'type': [t['type'], 'null'],
  };
  final units = unitLabels.keys.toList();
  return {
    'type': 'object',
    'additionalProperties': false,
    'required': ['fields'],
    'properties': {
      'fields': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['field', 'value', 'turn_idx', 'rupees', 'per_unit', 'quantity', 'quantity_unit', 'gst', 'gst_rate'],
          'properties': {
            'field': {
              'type': 'string',
              'enum': [for (final f in QuoteField.values) f.wire],
            },
            'value': {'type': 'string'},
            'turn_idx': {'type': 'integer'},
            'rupees': nullable({'type': 'number'}),
            'per_unit': nullable({'type': 'string', 'enum': [...units, null]}),
            'quantity': nullable({'type': 'number'}),
            'quantity_unit': nullable({'type': 'string', 'enum': [...units, null]}),
            'gst': nullable({'type': 'string', 'enum': ['included', 'extra', null]}),
            'gst_rate': nullable({'type': 'number'}),
          },
        },
      },
    },
  };
}

List<Map<String, dynamic>> buildQuoteMessages(List<TurnRow> turns) {
  final system = [
    'Read the price quote in one phone call between the User, who is buying, and a supplier. Input: JSON turns with '
        'idx, side (user, other or unknown) and text, as spoken: often Hindi in Devanagari or Latin letters mixed with '
        'English. Only the turns about the quote are sent.',
    'Give one entry for each of these fields that was actually said: item, quantity, unit_price, total, gst, freight, '
        'delivery_time, validity, payment_terms. When a value changed during the call, give the last one both sides '
        'agreed, from the supplier when possible. Leave out every field nobody said.',
    'Never guess, never calculate, never add a number nobody said. A total that was not said is not a total.',
    'value: a few plain English words for a table cell, numbers in digits exactly as said: "₹62 per kg", "18% GST '
        'extra", "in 3 days", "till Sunday", "30% advance, rest on delivery". turn_idx: the turn that says it.',
    'rupees: the amount in rupees for unit_price, total and freight (0 when freight is free), otherwise null. '
        'per_unit: what a unit price is per, or null if not said. quantity and quantity_unit: for quantity, and for a '
        'total said for a quantity. gst: included or extra when said, else null. gst_rate: the percent when said.',
    'Return JSON only: {"fields": [...]}.',
  ].join('\n');
  final body = {
    'turns': [
      for (final t in turns) {'idx': t.idx, 'side': t.speaker, 'text': t.textOriginal},
    ],
  };
  return [
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': jsonEncode(body)},
  ];
}

class QuoteReadInvalid implements Exception {
  QuoteReadInvalid(this.errors);
  final List<String> errors;
  @override
  String toString() => 'QuoteReadInvalid(${errors.join('; ')})';
}

/// One field the model read, after the checks.
class QuoteDetail {
  const QuoteDetail({
    required this.field,
    required this.value,
    required this.turnIdx,
    this.rupees,
    this.perUnit,
    this.quantity,
    this.quantityUnit,
    this.gst,
    this.gstRate,
  });

  final QuoteField field;
  final String value;
  final int turnIdx;
  final num? rupees;
  final String? perUnit;
  final num? quantity;
  final String? quantityUnit;
  final TaxBasis? gst;
  final double? gstRate;

  Map<String, Object?> toJson() => {
    'field': field.wire,
    'value': value,
    'turn_idx': turnIdx,
    'rupees': rupees,
    'per_unit': perUnit,
    'quantity': quantity,
    'quantity_unit': quantityUnit,
    'gst': gst?.name,
    'gst_rate': gstRate,
  };

  static QuoteDetail? fromJson(Object? j) {
    if (j is! Map) return null;
    final f = QuoteField.fromWire(j['field']);
    final value = j['value'], idx = j['turn_idx'];
    if (f == null || value is! String || idx is! int) return null;
    String? unit(Object? u) => u is String && unitLabels.containsKey(u) ? u : null;
    return QuoteDetail(
      field: f,
      value: value,
      turnIdx: idx,
      rupees: j['rupees'] is num ? j['rupees'] as num : null,
      perUnit: unit(j['per_unit']),
      quantity: j['quantity'] is num ? j['quantity'] as num : null,
      quantityUnit: unit(j['quantity_unit']),
      gst: switch (j['gst']) {
        'included' => TaxBasis.included,
        'extra' => TaxBasis.extra,
        _ => null,
      },
      gstRate: j['gst_rate'] is num ? (j['gst_rate'] as num).toDouble() : null,
    );
  }

  QuoteCell toCell(QuoteSource source) {
    final paise = rupees == null ? null : (rupees! * 100).round();
    return QuoteCell(
      field: field,
      text: value,
      origin: QuoteOrigin.ai,
      source: source,
      paise: field == QuoteField.unitPrice || field == QuoteField.total || field == QuoteField.freight ? paise : null,
      perUnit: switch (field) {
        QuoteField.unitPrice => perUnit,
        // The model is asked for a unit only for a unit price, so freight may
        // have it in its words alone: "₹20 per bag".
        QuoteField.freight =>
          perUnit ?? analyseQuoteLine(value, source, label: 'freight').where((c) => c.paise == paise).firstOrNull?.perUnit,
        _ => null,
      },
      count: quantity,
      countUnit: quantityUnit,
      tax: field == QuoteField.gst ? (gst ?? TaxBasis.unclear) : null,
      taxRate: field == QuoteField.gst ? gstRate : null,
      note: field == QuoteField.unitPrice && perUnit == null ? 'Per what? Not said: ask' : null,
    );
  }
}

String _plain(num n) => n == n.roundToDouble() ? n.round().toString() : n.toString();

/// Parses one answer for the [sent] turns of a Call whose turns are [all].
/// Throws [QuoteReadInvalid] when it is not the contract at all. A field that
/// fails a check is dropped: a turn that was not sent, a value with a number
/// not said in its turn or the ones next to it, or a second answer for a field.
List<QuoteDetail> validateQuoteRead(String? content, List<TurnRow> sent, List<TurnRow> all) {
  Map<String, dynamic> j;
  try {
    j = decodeJsonContent(content);
  } catch (_) {
    throw QuoteReadInvalid(['the answer is not valid JSON']);
  }
  final list = j['fields'];
  if (list is! List) throw QuoteReadInvalid(['fields must be a list']);
  final sentIdx = {for (final t in sent) t.idx};
  final text = {for (final t in all) t.idx: t.textOriginal};
  final out = <QuoteDetail>[];
  for (final raw in list) {
    final d = QuoteDetail.fromJson(raw);
    if (d == null || !sentIdx.contains(d.turnIdx) || out.any((o) => o.field == d.field)) continue;
    final value = d.value.trim();
    if (value.isEmpty || value.length > 80) continue;
    final window = [text[d.turnIdx - 1], text[d.turnIdx], text[d.turnIdx + 1]].nonNulls.join('\n');
    final said = extractNumbers(window);
    // Numbers in the words shown, and the ones the table works with.
    if (!extractNumbers(value, skipAmbiguousStandalone: true).every(said.contains)) continue;
    final nums = [d.rupees, d.quantity, d.gstRate].nonNulls.where((n) => n != 0);
    if (!nums.every((n) => said.contains(_plain(n)))) continue;
    out.add(QuoteDetail(
      field: d.field,
      value: value,
      turnIdx: d.turnIdx,
      rupees: d.rupees,
      perUnit: d.perUnit,
      quantity: d.quantity,
      quantityUnit: d.quantityUnit,
      gst: d.gst,
      gstRate: d.gstRate,
    ));
  }
  return out;
}

/// A stored answer for one Call.
class StoredQuoteDetails {
  const StoredQuoteDetails({required this.version, required this.ingestRev, required this.model, required this.fields});

  final int version;
  final int ingestRev;
  final String model;
  final List<QuoteDetail> fields;

  static StoredQuoteDetails? load(MemoryDatabase m, int callId) {
    final raw = m.getMeta(quoteDetailsKey(callId));
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['v'] is! int || j['rev'] is! int) return null;
      return StoredQuoteDetails(
        version: j['v'] as int,
        ingestRev: j['rev'] as int,
        model: j['model'] is String ? j['model'] as String : '',
        fields: [for (final f in (j['fields'] as List?) ?? const []) ?QuoteDetail.fromJson(f)],
      );
    } on FormatException {
      return null;
    }
  }

  void save(MemoryDatabase m, int callId) => m.setMeta(
    quoteDetailsKey(callId),
    jsonEncode({'v': version, 'rev': ingestRev, 'model': model, 'fields': [for (final f in fields) f.toJson()]}),
  );

  /// Made by this prompt version from the Call's current words.
  bool isFreshFor(CallRow call) => version == quotePromptVersion && ingestRev == call.ingestRev;

  List<QuoteCell> cells(QuoteSource Function(int? turnIdx) source) => [for (final f in fields) f.toCell(source(f.turnIdx))];
}

class QuoteReadRunner {
  QuoteReadRunner(this.llm, {this.model = FireworksModels.deepseekFlash, this.timeout = const Duration(seconds: 45)});
  final LlmClient llm;
  final String model;
  final Duration timeout;

  /// "quote:v1@deepseek-v4p1-flash"
  String get version => 'quote:v$quotePromptVersion@${FireworksModels.short(model)}';

  /// One Call: one request, one retry when the answer is not the contract,
  /// then null. [ApiError] and [ApiTimeout] propagate.
  Future<List<QuoteDetail>?> run(List<TurnRow> sent, List<TurnRow> all) async {
    final messages = buildQuoteMessages(sent);
    final schema = quoteJsonSchema();
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await llm.chat(
        model: model,
        messages: messages,
        jsonSchema: schema,
        schemaName: 'quote_details',
        temperature: 0.1,
        maxTokens: 900,
        reasoningEffort: 'low',
        timeout: timeout,
      );
      try {
        return validateQuoteRead(res.content, sent, all);
      } on QuoteReadInvalid catch (e) {
        messages
          ..add(res.message)
          ..add({
            'role': 'user',
            'content': 'Your answer failed validation:\n- ${e.errors.join('\n- ')}\nReturn the corrected JSON only.',
          });
      }
    }
    return null;
  }
}

/// How a "Read quote details" tap ended.
class QuoteReadResult {
  const QuoteReadResult({this.read = 0, this.alreadyRead = 0, this.notAllowed = 0, this.failed = 0, this.offline = false});

  /// Calls read just now (their answer is stored, even when it found nothing).
  final int read;

  /// Calls with a stored answer already: nothing was sent for them.
  final int alreadyRead;

  /// Calls that may not be sent: Sample, missed, Private, no words, or gone.
  final int notAllowed;
  final int failed;

  /// No network: nothing was sent.
  final bool offline;
}

/// The on-demand step over Memory: checks each Call, sends only what it
/// may, and stores what comes back.
class QuoteDetailsReader {
  QuoteDetailsReader({
    required this.store,
    required LlmClient llm,
    this.connectivity,
    this.log = const NullLog(),
    String model = FireworksModels.deepseekFlash,
  }) : runner = QuoteReadRunner(llm, model: model);

  final MemoryStore store;
  final QuoteReadRunner runner;

  /// Null means always online (tests).
  final Connectivity? connectivity;
  final Log log;

  static const _tag = 'CallSathiQuotes';
  final _running = <int, Future<bool?>>{};

  /// Whether [callId] may be sent at all.
  bool eligible(int callId) {
    final call = store.calls.byId(callId);
    if (call == null || call.isSample || call.direction == CallDirection.missed) return false;
    if (store.gate.isPrivate(call.e164)) return false;
    return store.calls.turns(callId).isNotEmpty;
  }

  /// Whether [callId] has a stored answer for its current words.
  bool alreadyRead(int callId) {
    final call = store.calls.byId(callId);
    if (call == null) return false;
    return StoredQuoteDetails.load(store.m, callId)?.isFreshFor(call) ?? false;
  }

  /// Reads the quote details of [callIds] (the Calls on the comparison, at
  /// most [QuoteComparison.maxCalls]). Each Call is sent at most once.
  Future<QuoteReadResult> read(List<int> callIds) async {
    final ids = {...callIds}.take(QuoteComparison.maxCalls).toList();
    var notAllowed = 0, already = 0;
    final todo = <int>[];
    for (final id in ids) {
      if (!eligible(id)) {
        notAllowed++;
      } else if (alreadyRead(id)) {
        already++;
      } else {
        todo.add(id);
      }
    }
    if (todo.isEmpty) return QuoteReadResult(alreadyRead: already, notAllowed: notAllowed);
    if (connectivity?.isOnline == false) {
      return QuoteReadResult(alreadyRead: already, notAllowed: notAllowed, offline: true);
    }
    var read = 0, failed = 0;
    final results = await Future.wait([for (final id in todo) _readOne(id)]);
    for (final r in results) {
      switch (r) {
        case true:
          read++;
        case false:
          failed++;
        case null:
          notAllowed++;
      }
    }
    log.log(_tag, LogLevel.info, 'Quote details: read $read, failed $failed, skipped ${notAllowed + already}');
    return QuoteReadResult(read: read, alreadyRead: already, notAllowed: notAllowed, failed: failed);
  }

  /// True when stored, false when it failed, null when the Call may no
  /// longer be sent. Two taps at once share one request.
  Future<bool?> _readOne(int callId) => _running[callId] ??= _read(callId).whenComplete(() {
    _running.remove(callId);
  });

  Future<bool?> _read(int callId) async {
    final call = store.calls.byId(callId);
    if (call == null) return null;
    final all = store.calls.turns(callId);
    final sent = quoteTurnsToSend(all);
    List<QuoteDetail>? fields;
    if (sent.isEmpty) {
      // Nothing about a quote was said: nothing to send, and nothing to ask again.
      fields = const [];
    } else {
      try {
        fields = await runner.run(sent, all);
      } catch (e) {
        log.log(_tag, LogLevel.warn, 'Quote details failed: ${e.runtimeType}');
        return false;
      }
      if (fields == null) {
        log.log(_tag, LogLevel.warn, 'Quote details: no usable answer');
        return false;
      }
    }
    // Marked Private, erased or transcribed again while the model answered.
    final now = store.calls.byId(callId);
    if (now == null || !eligible(callId) || now.ingestRev != call.ingestRev) return null;
    StoredQuoteDetails(version: quotePromptVersion, ingestRev: call.ingestRev, model: runner.version, fields: fields)
        .save(store.m, callId);
    return true;
  }
}
