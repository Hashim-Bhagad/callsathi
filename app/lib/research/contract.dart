/// Research with evidence: the shapes this app slice assumes (Dec 20 cut).
///
/// Builder 3 ("Tasks and UI") wrote these before the two other branches were
/// visible. Each type below is a local stand-in, kept small so the lead can
/// swap in the real one at merge time with a thin adapter:
///
/// 1. [ResearchSuggestion] stands in for the "research suggestion" that core
///    `src/brain/assist.dart` (feat/incall-assist) emits during a Call:
///    item, city, grade and unit as typed public fields, plus the Person's
///    own words. The words are shown to the User only, never searched,
///    stored or logged. Adapter: `ResearchSuggestion.fromAssist(...)`.
///
/// 2. [ResearchSearchClient] stands in for the Worker route
///    `POST /research/search` (feat/research-worker). Assumed wire shape:
///
///    Request (JSON, `Authorization: Bearer <app token>`):
///      {"item": "TMT 10 mm", "grade": "Fe500", "unit": "kg",
///       "city": "Pune", "query": "TMT 10 mm Fe500 Pune INR per kg"}
///
///    Response 200 (JSON):
///      {"status": "ok" | "limited" | "none",
///       "checkedAt": "2026-12-19T10:40:00Z",
///       "origin": "live" | "saved",        // optional, default live
///       "rows": [                          // at most 5 are kept
///         {"url": "https://...", "publisher": "...",
///          "effectiveDate": "2026-12-18",  // optional, from the page
///          "fetchedAt": "2026-12-19T10:39:58Z",
///          "span": "exact supporting text", // at most 400 chars kept
///          "item": "...", "unit": "kg", "amount": 54.5, // amount optional
///          "currency": "INR", "terms": "ex GST"}]}       // terms optional
///
///    Errors: 401/403 auth; 429 with `"code": "quota"` (or the error text
///    "Daily limit reached") means today's searches are used up; any other
///    429 or a 5xx retries (honouring Retry-After); 503 or 404 with
///    `"code": "disabled"` (or a 404 with no code: route not deployed) means
///    web search is off; 400/422 means the query was refused.
///
/// 3. [ResearchEvidence] stands in for the pure Dart evidence rules and reply
///    templates in core `lib/research.dart` + `src/research/evidence.dart`
///    (feat/research-worker). [LocalResearchEvidence] is the stand-in used
///    until then: it only reads numbers the rows carry, never invents one.
library;

/// One suggestion from a live Call. Typed fields only; [words] is what the
/// Person said, for the User's eyes on the confirm sheet and nowhere else.
class ResearchSuggestion {
  const ResearchSuggestion({this.item, this.city, this.grade, this.unit, this.words});

  final String? item;
  final String? city;
  final String? grade;
  final String? unit;

  /// Shown only. Never sent, stored or logged.
  final String? words;

  ResearchQuery toQuery() => ResearchQuery(item: item ?? '', grade: grade ?? '', unit: unit ?? '', city: city ?? '');
}

/// The structured public query the User reviews and approves.
class ResearchQuery {
  const ResearchQuery({required this.item, required this.grade, required this.unit, required this.city});

  final String item;
  final String grade;
  final String unit;
  final String city;

  ResearchQuery copyWith({String? item, String? grade, String? unit, String? city}) => ResearchQuery(
    item: item ?? this.item,
    grade: grade ?? this.grade,
    unit: unit ?? this.unit,
    city: city ?? this.city,
  );

  Map<String, String> toJson() => {'item': item, 'grade': grade, 'unit': unit, 'city': city};

  static ResearchQuery fromJson(Map<String, dynamic> j) => ResearchQuery(
    item: j['item'] as String? ?? '',
    grade: j['grade'] as String? ?? '',
    unit: j['unit'] as String? ?? '',
    city: j['city'] as String? ?? '',
  );

  @override
  bool operator ==(Object other) =>
      other is ResearchQuery &&
      other.item == item &&
      other.grade == grade &&
      other.unit == unit &&
      other.city == city;

  @override
  int get hashCode => Object.hash(item, grade, unit, city);
}

/// How the Worker graded the evidence.
enum ResearchStatus { ok, limited, none }

/// Where a result came from. Saved and sample results are always labelled.
enum ResultOrigin { live, saved, sample }

/// One bounded source row.
class ResearchSourceRow {
  const ResearchSourceRow({
    required this.url,
    required this.publisher,
    required this.fetchedAt,
    required this.span,
    this.effectiveDate,
    this.item,
    this.unit,
    this.amount,
    this.currency,
    this.terms,
  });

  final Uri url;
  final String publisher;
  final DateTime fetchedAt;

  /// The exact supporting text from the page.
  final String span;

  /// The date the page gives for the price, if any.
  final DateTime? effectiveDate;
  final String? item;
  final String? unit;
  final num? amount;
  final String? currency;
  final String? terms;

  Map<String, dynamic> toJson() => {
    'url': url.toString(),
    'publisher': publisher,
    'fetchedAt': fetchedAt.toUtc().toIso8601String(),
    'span': span,
    if (effectiveDate != null) 'effectiveDate': effectiveDate!.toIso8601String(),
    if (item != null) 'item': item,
    if (unit != null) 'unit': unit,
    if (amount != null) 'amount': amount,
    if (currency != null) 'currency': currency,
    if (terms != null) 'terms': terms,
  };

  /// Null when the row is not safe to show (no https link, no text).
  static ResearchSourceRow? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final url = Uri.tryParse(raw['url'] as String? ?? '');
    if (url == null || url.scheme != 'https' || url.host.isEmpty) return null;
    final fetched = DateTime.tryParse(raw['fetchedAt'] as String? ?? '');
    final span = (raw['span'] as String? ?? '').trim();
    if (fetched == null || span.isEmpty) return null;
    final amount = raw['amount'];
    String? text(String k, int max) {
      final v = raw[k];
      if (v is! String || v.trim().isEmpty) return null;
      final t = v.trim();
      return t.length > max ? t.substring(0, max) : t;
    }

    return ResearchSourceRow(
      url: url,
      publisher: text('publisher', 80) ?? url.host,
      fetchedAt: fetched,
      span: span.length > 400 ? span.substring(0, 400) : span,
      effectiveDate: DateTime.tryParse(raw['effectiveDate'] as String? ?? ''),
      item: text('item', 80),
      unit: text('unit', 20),
      amount: amount is num && amount.isFinite && amount > 0 ? amount : null,
      currency: text('currency', 8),
      terms: text('terms', 80),
    );
  }
}

/// What one search returned.
class ResearchResponse {
  const ResearchResponse({required this.status, required this.checkedAt, required this.rows, this.origin = ResultOrigin.live});

  /// Rows past this are dropped.
  static const maxRows = 5;

  final ResearchStatus status;
  final DateTime checkedAt;
  final List<ResearchSourceRow> rows;
  final ResultOrigin origin;

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'checkedAt': checkedAt.toUtc().toIso8601String(),
    'origin': origin.name,
    'rows': [for (final r in rows) r.toJson()],
  };

  /// Throws [FormatException] on a body that is not this shape.
  static ResearchResponse parse(Map<String, dynamic> j) {
    final status = ResearchStatus.values.asNameMap()[j['status']];
    final checked = DateTime.tryParse(j['checkedAt'] as String? ?? '');
    if (status == null || checked == null) throw const FormatException('research response');
    final raw = j['rows'];
    final rows = <ResearchSourceRow>[
      if (raw is List)
        for (final r in raw.take(maxRows)) ?ResearchSourceRow.tryParse(r),
    ];
    return ResearchResponse(
      status: status,
      checkedAt: checked,
      rows: rows,
      origin: ResultOrigin.values.asNameMap()[j['origin']] ?? ResultOrigin.live,
    );
  }
}

/// Why a search did not finish. [transient] ones retry with backoff.
enum ResearchFailure {
  offline(transient: true),
  busy(transient: true),
  quota(transient: false),
  disabled(transient: false),
  auth(transient: false),
  refused(transient: false),
  gaveUp(transient: false);

  const ResearchFailure({required this.transient});
  final bool transient;
}

class ResearchException implements Exception {
  const ResearchException(this.failure, {this.retryAfter});
  final ResearchFailure failure;
  final Duration? retryAfter;

  @override
  String toString() => 'ResearchException(${failure.name})';
}

/// The Worker adapter seam. Real one: `WorkerResearchClient`.
abstract interface class ResearchSearchClient {
  /// Throws [ResearchException].
  Future<ResearchResponse> search(ResearchQuery query, String publicText);
}

/// A min/max range with the rows that set each end.
class ResearchRange {
  const ResearchRange({required this.low, required this.high, required this.lowRow, required this.highRow, required this.count});
  final num low;
  final num high;
  final ResearchSourceRow lowRow;
  final ResearchSourceRow highRow;

  /// Independent publishers behind the range.
  final int count;
}

/// What the result screen shows, from the rows alone.
class ResearchSummary {
  const ResearchSummary({required this.comparable, required this.range, required this.draft});

  /// Rows that tie a price to this item, unit and city.
  final List<ResearchSourceRow> comparable;

  /// Only when two or more independent publishers agree on the unit.
  final ResearchRange? range;

  /// The reply the User can copy or share. Never sent by the app.
  final String draft;
}

/// The evidence rules seam (core `lib/research.dart` at merge time).
abstract interface class ResearchEvidence {
  ResearchSummary summarize(ResearchQuery query, ResearchResponse response);
}
