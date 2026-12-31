/// Research with evidence: the contract with the cloud proxy's
/// `POST /research/search` route, and the pure checks that turn its source
/// rows into a cited price range or an honest gap.
///
/// No network here. The app sends the request through its own HTTP client
/// and hands the decoded body to [ResearchSearchResponse.fromJson], then to
/// [evaluateEvidence].
///
/// # Contract v1
///
/// ## Request
///
/// `POST {CLOUD_BASE_URL}/research/search`, headers
/// `Authorization: Bearer <app token>` and `Content-Type: application/json`.
/// Body (at most 4 KiB), built by [ResearchRequest.toJson]:
///
/// ```json
/// {
///   "v": 1,
///   "kind": "price",
///   "category": "steel",
///   "item": "TMT bar",
///   "size": "10 mm",
///   "grade": "Fe500",
///   "city": "Pune",
///   "unit": "kg"
/// }
/// ```
///
/// - `category`: `steel`, `produce` or `material`. Sets how old a dated
///   listing may be: same day for `produce`, 7 days otherwise.
/// - `item` (2 to 40 chars) and `city` (2 to 30 chars, letters only) are
///   required. `size` (up to 20) and `grade` (up to 30) are optional.
/// - `unit`: one of [ResearchUnit] names.
/// - Every slot: letters, digits, spaces and `. - /` only, no run of five or
///   more digits, none of the personal words in [ResearchRequest.validate].
///   The Worker repeats these checks. The app never sends transcript text.
///
/// The Worker builds the outbound query itself from the slots, exactly as
/// [ResearchRequest.query] does, so the app can show it before the tap:
/// `TMT bar 10 mm Fe500 price in Pune INR per kg`.
///
/// ## Response 200
///
/// ```json
/// {
///   "v": 1,
///   "status": "ok",
///   "query": "TMT bar 10 mm Fe500 price in Pune INR per kg",
///   "checkedAt": "2026-12-19T04:30:00.000Z",
///   "sources": [
///     {
///       "url": "https://pune-steel-rates.example/tmt-bar-price-pune",
///       "publisher": "pune-steel-rates.example",
///       "title": "TMT Bar Price in Pune Today",
///       "publishedDate": null,
///       "passages": ["Rates updated on 18 Dec 2026", "10 mm Fe500 TMT ₹62/kg plus GST"]
///     }
///   ]
/// }
/// ```
///
/// - At most 5 sources, 20 passages each, 300 characters a passage, 200 a
///   title. `sources` may be empty.
/// - Passages are lines copied from the fetched page text (never the search
///   snippet), with links, control and direction characters removed. They
///   are untrusted data. Nothing here follows instructions in them.
/// - `url` is http(s), without credentials, fragment or tracking parameters.
///   `publisher` is its host without `www.`. `publishedDate` is
///   `YYYY-MM-DD` or null.
/// - `checkedAt` is when the Worker asked the search provider (UTC).
///
/// ## Errors
///
/// Every error body is `{"error": "<text>", "code": "<code>"}`, read by
/// [ResearchFailure.fromHttp]:
///
/// | Status | code | App action |
/// |---|---|---|
/// | 400 | `invalid` (plus `"field"`) | Stop. Ask the User to fix the field. |
/// | 401 | `unauthorized` | Stop. |
/// | 413 | `too_large` | Stop. |
/// | 429 | `rate_limited` | Retry after `Retry-After`. |
/// | 429 | `daily_limit` | Stop for today. `Retry-After` is the next UTC midnight. |
/// | 503 | `disabled` | Stop. Search is off (no key, or the provider refused it). |
/// | 502, 504 | `upstream` | Retry with backoff. |
///
/// Each request that reaches the provider counts against a shared 20 a day
/// (UTC), retries included.
///
/// Fixture: `test/fixtures/research/tmt_pune.json` holds a request, a
/// Worker response and the expected evidence.
library;

import 'dart:convert';

/// Bounds the Worker applies, repeated here so a bad body cannot grow.
const researchMaxSources = 5;
const researchMaxPassages = 20;
const researchMaxPassageChars = 300;
const researchMaxTitleChars = 200;
const researchContractVersion = 1;

/// Sets how old a dated listing may be.
enum ResearchCategory {
  steel(7),
  produce(0),
  material(7);

  const ResearchCategory(this.maxAgeDays);

  /// Days between the listing's own date and the check date (India time).
  final int maxAgeDays;
}

/// Units a price may be quoted in. Never converted into one another.
enum ResearchUnit { kg, tonne, quintal, piece, bag, litre, metre, sqft }

/// One structured public price question. Only validated slots leave the
/// phone, never call text.
class ResearchRequest {
  const ResearchRequest({
    required this.item,
    required this.city,
    required this.unit,
    this.category = ResearchCategory.material,
    this.size,
    this.grade,
  });

  final ResearchCategory category;
  final String item;
  final String? size;
  final String? grade;
  final String city;
  final ResearchUnit unit;

  static final _slot = RegExp(r'^[\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N} .\-/]*$', unicode: true);
  static final _citySlot = RegExp(r'^[\p{L}\p{M}][\p{L}\p{M} .\-]*$', unicode: true);
  static final _longDigits = RegExp(r'\p{N}{5,}', unicode: true);

  /// Words that point at a person or an account, not a public price.
  static final _personal = RegExp(
    r'\b(?:phone|mobile|contact|whatsapp|email|e-mail|otp|pin|password|account|acct|aadhaar|aadhar|'
    r'address|upi|ifsc|pan card|bank|balance|name|number)\b',
    caseSensitive: false,
  );

  static String _clean(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// Field names that fail the slot rules. Empty means the request may go out.
  List<String> validate() {
    final problems = <String>[];
    bool bad(String? value, int min, int max, RegExp shape) {
      if (value == null) return false;
      final v = _clean(value);
      return v.length < min ||
          v.length > max ||
          !shape.hasMatch(v) ||
          _longDigits.hasMatch(v) ||
          _personal.hasMatch(v);
    }

    if (bad(item, 2, 40, _slot)) problems.add('item');
    if (bad(size, 1, 20, _slot)) problems.add('size');
    if (bad(grade, 1, 30, _slot)) problems.add('grade');
    if (bad(city, 2, 30, _citySlot)) problems.add('city');
    return problems;
  }

  /// The exact outbound search query. The Worker builds the same string.
  String get query => [
        _clean(item),
        if (size != null && _clean(size!).isNotEmpty) _clean(size!),
        if (grade != null && _clean(grade!).isNotEmpty) _clean(grade!),
        'price in',
        _clean(city),
        'INR per',
        unit.name,
      ].join(' ');

  /// What the item is called in a reply: "Fe500 TMT bar 10 mm".
  String get label => [
        if (grade != null && _clean(grade!).isNotEmpty) _clean(grade!),
        _clean(item),
        if (size != null && _clean(size!).isNotEmpty) _clean(size!),
      ].join(' ');

  Map<String, Object?> toJson() => {
        'v': researchContractVersion,
        'kind': 'price',
        'category': category.name,
        'item': _clean(item),
        if (size != null && _clean(size!).isNotEmpty) 'size': _clean(size!),
        if (grade != null && _clean(grade!).isNotEmpty) 'grade': _clean(grade!),
        'city': _clean(city),
        'unit': unit.name,
      };

  /// Throws [FormatException] on a wrong shape. Call [validate] afterwards.
  factory ResearchRequest.fromJson(Map<String, Object?> json) {
    if (json['v'] != researchContractVersion || json['kind'] != 'price') {
      throw const FormatException('Unsupported research request');
    }
    String? text(String key) {
      final v = json[key];
      if (v == null) return null;
      if (v is! String) throw FormatException('Bad $key');
      return v;
    }

    final category = ResearchCategory.values.asNameMap()[json['category'] ?? 'material'];
    final unit = ResearchUnit.values.asNameMap()[json['unit']];
    final item = text('item');
    final city = text('city');
    if (category == null || unit == null || item == null || city == null) {
      throw const FormatException('Missing research field');
    }
    return ResearchRequest(
      category: category,
      item: item,
      size: text('size'),
      grade: text('grade'),
      city: city,
      unit: unit,
    );
  }
}

/// One page the Worker fetched, cut down to price and date lines.
class ResearchSource {
  const ResearchSource({
    required this.url,
    required this.publisher,
    required this.title,
    required this.passages,
    this.publishedDate,
  });

  final String url;
  final String publisher;
  final String title;
  final String? publishedDate;
  final List<String> passages;

  Map<String, Object?> toJson() => {
        'url': url,
        'publisher': publisher,
        'title': title,
        'publishedDate': publishedDate,
        'passages': passages,
      };

  /// A safe link, or null. Only http(s), a dotted host, no credentials.
  static Uri? safeUrl(String value) {
    if (value.length > 500 || value.contains(RegExp(r'\s'))) return null;
    final uri = Uri.tryParse(value);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return null;
    if (uri.userInfo.isNotEmpty || !uri.host.contains('.') || uri.host.contains(RegExp(r'^[\d.]+$'))) {
      return null;
    }
    return uri.removeFragment();
  }

  /// Null when the row is unusable (bad link). Bounds are applied, not trusted.
  static ResearchSource? tryParse(Object? json) {
    if (json is! Map) return null;
    final url = json['url'];
    final uri = url is String ? safeUrl(url) : null;
    if (uri == null) return null;
    final title = json['title'];
    final published = json['publishedDate'];
    final passages = json['passages'];
    return ResearchSource(
      url: uri.toString(),
      // Recomputed from the link, never taken from the body.
      publisher: uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), ''),
      title: _bound(title is String ? title : '', researchMaxTitleChars),
      publishedDate: published is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(published) ? published : null,
      passages: [
        if (passages is List)
          for (final p in passages.take(researchMaxPassages))
            if (p is String && p.trim().isNotEmpty) _bound(p, researchMaxPassageChars),
      ],
    );
  }

  static final _link = RegExp(r'(?:https?://|www\.)\S*', caseSensitive: false);

  /// Removes links, control and direction characters, then caps the length.
  static String _bound(String value, int max) {
    final clean = value
        .replaceAll(_link, '')
        .replaceAll(RegExp(r'[\u0000-\u0008\u000B-\u001F\u007F\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return clean.length <= max ? clean : clean.substring(0, max);
  }
}

/// The Worker's 200 body.
class ResearchSearchResponse {
  const ResearchSearchResponse({required this.query, required this.checkedAt, required this.sources});

  final String query;
  final DateTime checkedAt;
  final List<ResearchSource> sources;

  Map<String, Object?> toJson() => {
        'v': researchContractVersion,
        'status': 'ok',
        'query': query,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        'sources': [for (final s in sources) s.toJson()],
      };

  /// Throws [FormatException] on a wrong shape. Drops unusable sources.
  factory ResearchSearchResponse.fromJson(Map<String, Object?> json) {
    final query = json['query'];
    final checked = json['checkedAt'];
    final sources = json['sources'];
    final checkedAt = checked is String ? DateTime.tryParse(checked) : null;
    if (json['v'] != researchContractVersion ||
        json['status'] != 'ok' ||
        query is! String ||
        checkedAt == null ||
        sources is! List) {
      throw const FormatException('Unsupported research response');
    }
    return ResearchSearchResponse(
      query: query,
      checkedAt: checkedAt.toUtc(),
      sources: [
        for (final s in sources.take(researchMaxSources)) ?ResearchSource.tryParse(s),
      ],
    );
  }

  factory ResearchSearchResponse.decode(String body) =>
      ResearchSearchResponse.fromJson((jsonDecode(body) as Map).cast<String, Object?>());
}

enum ResearchFailureCode { invalid, unauthorized, tooLarge, rateLimited, dailyLimit, disabled, upstream, unknown }

/// A non-200 answer from the route, and whether to try again.
class ResearchFailure {
  const ResearchFailure(this.code, {this.field, this.retryAfter});

  final ResearchFailureCode code;

  /// The slot the Worker refused, for `invalid`.
  final String? field;

  /// From the `Retry-After` header, when it had seconds.
  final Duration? retryAfter;

  /// Only a busy limiter or a failing provider is worth another request.
  /// Auth, quota, a switched-off route and bad input stop the task.
  bool get retryable =>
      code == ResearchFailureCode.rateLimited ||
      code == ResearchFailureCode.upstream ||
      code == ResearchFailureCode.unknown;

  static const _codes = {
    'invalid': ResearchFailureCode.invalid,
    'unauthorized': ResearchFailureCode.unauthorized,
    'too_large': ResearchFailureCode.tooLarge,
    'rate_limited': ResearchFailureCode.rateLimited,
    'daily_limit': ResearchFailureCode.dailyLimit,
    'disabled': ResearchFailureCode.disabled,
    'upstream': ResearchFailureCode.upstream,
  };

  factory ResearchFailure.fromHttp(int status, String body, {String? retryAfter}) {
    String? code;
    String? field;
    try {
      final json = jsonDecode(body);
      if (json is Map) {
        if (json['code'] is String) code = json['code'] as String;
        if (json['field'] is String) field = json['field'] as String;
      }
    } on FormatException {
      // A body we did not write: fall back to the status.
    }
    final seconds = int.tryParse(retryAfter ?? '');
    final known = _codes[code] ??
        switch (status) {
          400 => ResearchFailureCode.invalid,
          401 => ResearchFailureCode.unauthorized,
          413 => ResearchFailureCode.tooLarge,
          429 => ResearchFailureCode.rateLimited,
          503 => ResearchFailureCode.disabled,
          502 || 504 => ResearchFailureCode.upstream,
          _ => ResearchFailureCode.unknown,
        };
    return ResearchFailure(known, field: field, retryAfter: seconds == null ? null : Duration(seconds: seconds));
  }
}

// ---------------------------------------------------------------------------
// Evidence: which page lines may stand behind a number.
// ---------------------------------------------------------------------------

/// 3 publishers or more, 2, 1 or none.
enum EvidenceStrength { strong, fair, single, none }

/// Why a priced line was not used. Lines without a price are ignored.
enum RejectReason {
  conversion,
  ambiguousValue,
  unitMissing,
  unitMismatch,
  startingAt,
  bulkOnly,
  notExact,
  itemMissing,
  cityMismatch,
  cityMissing,
  gradeMismatch,
  gradeMissing,
  sizeMismatch,
  sizeMissing,
  undated,
  futureDate,
  stale,
  duplicatePublisher,
  copiedListing,
  termsDiffer,
}

enum TermBasis { included, extra, unknown }

/// Price terms read from the same line. Never assumed.
class EvidenceTerms {
  const EvidenceTerms({
    this.gst = TermBasis.unknown,
    this.freight = TermBasis.unknown,
    this.wholesale,
  });

  final TermBasis gst;
  final TermBasis freight;

  /// true wholesale, false retail, null not stated.
  final bool? wholesale;

  Map<String, Object?> toJson() => {'gst': gst.name, 'freight': freight.name, 'wholesale': wholesale};
}

/// Where a row's date came from.
enum DateSource { line, page, published }

/// One accepted price, tied to an exact span of fetched page text.
class EvidenceRow {
  const EvidenceRow({
    required this.url,
    required this.publisher,
    required this.title,
    required this.passageIndex,
    required this.start,
    required this.end,
    required this.span,
    required this.item,
    required this.unit,
    required this.amountPaise,
    required this.effectiveDate,
    required this.dateSource,
    required this.checkedAt,
    required this.terms,
  });

  final String url;
  final String publisher;
  final String title;

  /// `sources[i].passages[passageIndex].substring(start, end) == span`.
  final int passageIndex;
  final int start;
  final int end;
  final String span;
  final String item;
  final ResearchUnit unit;
  final int amountPaise;

  /// The listing's own date (a calendar date, at UTC midnight).
  final DateTime effectiveDate;
  final DateSource dateSource;

  /// When the Worker fetched the page. App metadata, not a page claim.
  final DateTime checkedAt;
  final EvidenceTerms terms;

  String get amount => formatRupees(amountPaise);

  Map<String, Object?> toJson() => {
        'url': url,
        'publisher': publisher,
        'title': title,
        'passageIndex': passageIndex,
        'start': start,
        'end': end,
        'span': span,
        'item': item,
        'unit': unit.name,
        'amountPaise': amountPaise,
        'amount': amount,
        'effectiveDate': _isoDate(effectiveDate),
        'dateSource': dateSource.name,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        'terms': terms.toJson(),
      };
}

/// A priced line that was not used, with the first rule it failed.
class RejectedRow {
  const RejectedRow({required this.url, required this.publisher, required this.span, required this.reason});

  final String url;
  final String publisher;
  final String span;
  final RejectReason reason;

  Map<String, Object?> toJson() => {'url': url, 'publisher': publisher, 'span': span, 'reason': reason.name};
}

/// What a research task shows: cited low and high, or an honest gap.
class ResearchEvidence {
  const ResearchEvidence({
    required this.request,
    required this.query,
    required this.checkedAt,
    required this.strength,
    required this.rows,
    required this.rejected,
    required this.summary,
    required this.draft,
    this.low,
    this.high,
  });

  final ResearchRequest request;
  final String query;
  final DateTime checkedAt;
  final EvidenceStrength strength;

  /// One per publisher, cheapest first.
  final List<EvidenceRow> rows;
  final List<RejectedRow> rejected;

  /// Cited ends of the range. Null when nothing was accepted.
  final EvidenceRow? low;
  final EvidenceRow? high;

  /// One line for Today: "₹59.50 to ₹63 per kg from 3 sources".
  final String summary;

  /// Editable reply with dated source links. The User picks who gets it.
  final String draft;

  int get publisherCount => rows.length;

  Map<String, Object?> toJson() => {
        'request': request.toJson(),
        'query': query,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        'strength': strength.name,
        'publishers': publisherCount,
        'low': low?.toJson(),
        'high': high?.toJson(),
        'rows': [for (final r in rows) r.toJson()],
        'rejected': [for (final r in rejected) r.toJson()],
        'summary': summary,
        'draft': draft,
      };
}

/// "₹59.50", "₹63", "₹1,25,000". Indian digit grouping.
String formatRupees(int paise) {
  final rupees = paise ~/ 100;
  final rest = paise % 100;
  final digits = rupees.toString();
  String grouped;
  if (digits.length <= 3) {
    grouped = digits;
  } else {
    final head = digits.substring(0, digits.length - 3);
    final pairs = <String>[];
    for (var i = head.length; i > 0; i -= 2) {
      pairs.insert(0, head.substring(i - 2 < 0 ? 0 : i - 2, i));
    }
    grouped = '${pairs.join(',')},${digits.substring(digits.length - 3)}';
  }
  return rest == 0 ? '₹$grouped' : '₹$grouped.${rest.toString().padLeft(2, '0')}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "17 Dec 2026".
String formatEvidenceDate(DateTime date) => '${date.day} ${_months[date.month - 1]} ${date.year}';

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The check date in India, where every listing is dated.
DateTime _indiaDate(DateTime instant) {
  final ist = instant.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateTime.utc(ist.year, ist.month, ist.day);
}

/// Turns the Worker's rows into evidence. Deterministic: the same response
/// always gives the same rows, range and draft. Page text is only matched
/// against patterns, never followed.
///
/// Throws [FormatException] when the response was not made for [request].
ResearchEvidence evaluateEvidence(ResearchRequest request, ResearchSearchResponse response) {
  if (response.query != request.query) {
    throw const FormatException('Research response is for another query');
  }
  final checkedDay = _indiaDate(response.checkedAt);
  final candidates = <EvidenceRow>[];
  final rejected = <RejectedRow>[];
  final matcher = _RowMatcher(request);

  for (final source in response.sources) {
    final pageDate = _pageDate(source);
    for (var p = 0; p < source.passages.length; p++) {
      final passage = source.passages[p];
      final segments = _segments(passage);
      final split = segments.length > 1;
      for (final segment in segments) {
        final outcome = matcher.check(
          source,
          passage,
          segment,
          p,
          pageDate,
          checkedDay,
          response.checkedAt,
          split: split,
        );
        if (outcome == null) continue;
        if (outcome.row != null) {
          candidates.add(outcome.row!);
        } else {
          rejected.add(RejectedRow(
            url: source.url,
            publisher: source.publisher,
            span: passage.substring(segment.start, segment.end),
            reason: outcome.reason!,
          ));
        }
      }
    }
  }

  // One row per publisher: the latest listing, then the first one seen.
  final byPublisher = <String, EvidenceRow>{};
  for (final row in candidates) {
    final key = publisherKey(row.publisher);
    final kept = byPublisher[key];
    if (kept == null) {
      byPublisher[key] = row;
    } else if (row.effectiveDate.isAfter(kept.effectiveDate)) {
      byPublisher[key] = row;
      rejected.add(_rejectedOf(kept, RejectReason.duplicatePublisher));
    } else {
      rejected.add(_rejectedOf(row, RejectReason.duplicatePublisher));
    }
  }

  // The same words on two sites is one listing copied, not two sellers.
  final seenText = <String>{};
  var rows = <EvidenceRow>[];
  for (final row in byPublisher.values) {
    final text = row.span.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}₹.]+', unicode: true), ' ').trim();
    if (seenText.add(text)) {
      rows.add(row);
    } else {
      rejected.add(_rejectedOf(row, RejectReason.copiedListing));
    }
  }

  // Never mix prices with and without GST, freight, or retail and wholesale.
  rows = _sameTerms(rows, (r) => r.terms.gst == TermBasis.unknown ? null : r.terms.gst, rejected);
  rows = _sameTerms(rows, (r) => r.terms.freight == TermBasis.unknown ? null : r.terms.freight, rejected);
  rows = _sameTerms(rows, (r) => r.terms.wholesale, rejected);

  rows.sort((a, b) => a.amountPaise.compareTo(b.amountPaise));
  final strength = switch (rows.length) {
    0 => EvidenceStrength.none,
    1 => EvidenceStrength.single,
    2 => EvidenceStrength.fair,
    _ => EvidenceStrength.strong,
  };
  final low = rows.isEmpty ? null : rows.first;
  final high = rows.isEmpty ? null : rows.last;
  return ResearchEvidence(
    request: request,
    query: response.query,
    checkedAt: response.checkedAt,
    strength: strength,
    rows: List.unmodifiable(rows),
    rejected: List.unmodifiable(rejected),
    low: low,
    high: high,
    summary: _summary(request, rows),
    draft: _draft(request, rows),
  );
}

RejectedRow _rejectedOf(EvidenceRow row, RejectReason reason) =>
    RejectedRow(url: row.url, publisher: row.publisher, span: row.span, reason: reason);

/// Keeps rows whose stated term agrees with the most publishers. Rows that
/// do not state it stay.
List<EvidenceRow> _sameTerms<T>(List<EvidenceRow> rows, T? Function(EvidenceRow) term, List<RejectedRow> rejected) {
  final counts = <T, int>{};
  for (final row in rows) {
    final t = term(row);
    if (t != null) counts[t] = (counts[t] ?? 0) + 1;
  }
  if (counts.length < 2) return rows;
  // Most rows wins; on a tie, the term seen first.
  T? best;
  for (final row in rows) {
    final t = term(row);
    if (t != null && (best == null || counts[t]! > counts[best]!)) best = t;
  }
  final kept = <EvidenceRow>[];
  for (final row in rows) {
    final t = term(row);
    if (t == null || t == best) {
      kept.add(row);
    } else {
      rejected.add(_rejectedOf(row, RejectReason.termsDiffer));
    }
  }
  return kept;
}

/// The registrable part of a host, so two pages of one site count once:
/// `pune.indiamart.example` and `indiamart.example` are one publisher.
String publisherKey(String host) {
  final labels = host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '').split('.');
  if (labels.length <= 2) return labels.join('.');
  const second = {'co', 'com', 'net', 'org', 'gov', 'ac', 'edu', 'nic', 'res', 'gen', 'firm', 'ind'};
  final take = second.contains(labels[labels.length - 2]) ? 3 : 2;
  return labels.sublist(labels.length - take).join('.');
}

String _summary(ResearchRequest request, List<EvidenceRow> rows) {
  final unit = request.unit.name;
  if (rows.isEmpty) return 'No comparable local prices found';
  if (rows.length == 1) return 'One listing: ${rows.first.amount} per $unit';
  final low = rows.first.amount;
  final high = rows.last.amount;
  final range = low == high ? low : '$low to $high';
  return '$range per $unit from ${rows.length} sources';
}

String _draft(ResearchRequest request, List<EvidenceRow> rows) {
  final unit = request.unit.name;
  final city = ResearchRequest._clean(request.city);
  final label = request.label;
  if (rows.isEmpty) {
    return 'Hi, what is your current rate for $label per $unit in $city? '
        'Please share GST and delivery charges too.';
  }
  final String opening;
  if (rows.length == 1) {
    opening = 'I found one listing at ${rows.first.amount} per $unit in $city for $label.';
  } else {
    final low = rows.first.amount;
    final high = rows.last.amount;
    opening = low == high
        ? 'I found $low per $unit in $city for $label.'
        : 'I found $low to $high per $unit in $city for $label.';
  }
  final sources = [
    for (final r in rows) '- ${r.publisher}, ${formatEvidenceDate(r.effectiveDate)}: ${r.url}',
  ];
  final heading = rows.length == 1 ? 'Source:' : 'Sources (${rows.length}):';
  return '$opening Can you confirm GST and delivery?\n\n$heading\n${sources.join('\n')}';
}

// --- Matching -------------------------------------------------------------

class _Segment {
  const _Segment(this.start, this.end);
  final int start;
  final int end;
}

/// Splits a line only when every delimited piece carries its own price
/// (separate listings on one line). A table row like "Mumbai | ₹58/kg" or
/// "15 Oct 2026 | ₹55/kg" stays whole so its own city, size, grade, date and
/// terms are checked with the price.
List<_Segment> _segments(String passage) {
  final parts = <_Segment>[];
  for (final m in RegExp(r'[^|;•\t]+').allMatches(passage)) {
    var start = m.start;
    var end = m.end;
    while (start < end && passage.codeUnitAt(start) <= 32) {
      start++;
    }
    while (end > start && passage.codeUnitAt(end - 1) <= 32) {
      end--;
    }
    if (end > start) parts.add(_Segment(start, end));
  }
  if (parts.length <= 1) return parts;
  if (parts.every((p) => _money.hasMatch(passage.substring(p.start, p.end)))) return parts;
  return [_Segment(parts.first.start, parts.last.end)];
}

class _Outcome {
  const _Outcome.accept(EvidenceRow this.row) : reason = null;
  const _Outcome.reject(RejectReason this.reason) : row = null;
  final EvidenceRow? row;
  final RejectReason? reason;
}

// A rupee amount: "₹62", "Rs. 58,900", "INR 59.50", "62/-", "62 rupees".
final _money = RegExp(
  r'(?:₹|\brs\.?|\binr\b)\s*(\d{1,3}(?:,\d{2,3})+|\d+)(?:\.(\d{1,2}))?(?![\d,])'
  r'|\b(\d{1,3}(?:,\d{2,3})+|\d+)(?:\.(\d{1,2}))?\s*(?:/-|rupees\b)',
  caseSensitive: false,
);
final _multiplier = RegExp(r'^\s*(?:k|lakhs?|lacs?|cr|crores?|thousand)\b', caseSensitive: false);
final _rangeAfter = RegExp(r'^\s*(?:-|–|to)\s*(?:₹|rs\.?|inr)?\s*\d', caseSensitive: false);
final _rangeBefore = RegExp(
  r'(?<![\p{L}\d.,])(\d{1,3}(?:,\d{2,3})+|\d+)(?:\.\d+)?\s*(?:-|–|/|to\b|and\b|or\b)\s*$',
  caseSensitive: false,
  unicode: true,
);
final _unitAfter = RegExp(
  r'^\s*(?:/-)?\s*(?:/|per\b|a\b|each\b)\s*(?:1\s*)?'
  r'(metric\s+tonnes?|metric\s+tons?|tonnes?|tons?|mt|kilograms?|kilos?|kgs?|quintals?|qtls?|'
  r'pieces?|pcs?|nos|bags?|litres?|liters?|ltrs?|l|metres?|meters?|mtrs?|rmt|sq\.?\s?ft|sqft|sft|'
  r'square\s+(?:feet|foot))\b',
  caseSensitive: false,
);

ResearchUnit _unitOf(String word) {
  final w = word.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  if (RegExp(r'^(?:metric |)(?:tonnes?|tons?)$|^mt$').hasMatch(w)) return ResearchUnit.tonne;
  if (RegExp(r'^(?:kilograms?|kilos?|kgs?)$').hasMatch(w)) return ResearchUnit.kg;
  if (RegExp(r'^(?:quintals?|qtls?)$').hasMatch(w)) return ResearchUnit.quintal;
  if (RegExp(r'^(?:pieces?|pcs?|nos)$').hasMatch(w)) return ResearchUnit.piece;
  if (RegExp(r'^bags?$').hasMatch(w)) return ResearchUnit.bag;
  if (RegExp(r'^(?:litres?|liters?|ltrs?|l)$').hasMatch(w)) return ResearchUnit.litre;
  if (RegExp(r'^(?:metres?|meters?|mtrs?|rmt)$').hasMatch(w)) return ResearchUnit.metre;
  return ResearchUnit.sqft;
}

final _startingAt = RegExp(
  r'\b(?:starting\s+(?:at|from)|starts?\s+(?:at|from)|onwards|up\s?to|as\s+low\s+as)\b|\bfrom\s*(?:₹|rs\.?|inr)',
  caseSensitive: false,
);
final _bulk = RegExp(r'\b(?:moq|min(?:imum)?\.?\s*(?:order|qty|quantity)|bulk)\b', caseSensitive: false);
final _notExact = RegExp(
  r'\b(?:average|avg|approx(?:\.|imately)?|around|about|estimated|expected|forecast)\b',
  caseSensitive: false,
);
final _deltaBefore = RegExp(
  r'(?:(?:\b(?:rose|risen|rises?|rising|increased?|increasing|decreased?|decreasing|jumped|jumps?|jumping|'
  r'surged?|surging|climbed|climbs?|climbing|hiked|hikes?|hiking|raised|raises?|raising|gained|gains?|gaining|'
  r'fell|fallen|falls?|falling|dropped|drops?|dropping|declined|declines?|declining|dipped|dips?|dipping|'
  r'slipped|slips?|slipping|reduced|reduces?|reducing|slashed|slashes?|slashing|cut|cuts?|cutting|'
  r'lost|loses?|losing|changed|changes?|changing|moved|moves?|moving|up|down|higher|lower|cheaper|'
  r'costlier|dearer|more|less)\s+(?:[a-z]+\s+){0,2}by|'
  r'\b(?:rose|increased?|decreased?|jumped|surged?|climbed|hiked|raised|gained|fell|dropped|declined|'
  r'dipped|slipped|reduced|slashed|cut|lost|up|down|save|saves?|saving|savings|discount|rebate|cashback|'
  r'off|extra|surcharge|hike|rise|increase|fall|drop|decline|dip|reduction|difference|margin)(?:\s+(?:of|by))?|'
  r'\b(?:delivery|freight|transport|transportation|shipping|loading|unloading|handling|cutting|bending|'
  r'packing|making)\s+(?:charges?|costs?|fees?)(?:\s+(?:of|is|at))?)\s*(?:[:\-]\s*)?|[+-])$',
  caseSensitive: false,
);
final _deltaAfter = RegExp(
  r'^\s*(?:hike|increase|rise|jump|surge|gain|fall|drop|decline|dip|cut|reduction|discount|rebate|'
  r'cashback|off|up|down|higher|lower|cheaper|costlier|dearer|more|less|extra|surcharge|difference|margin|'
  r'(?:delivery|freight|transport|loading|unloading|cutting)\s+(?:charges?|costs?|fees?))\b',
  caseSensitive: false,
);
final _deltaSpan = RegExp(
  r'\b(?:rose|risen|fell|fallen|increased?|decreased?|jumped|dropped|declined|slipped|dipped|surged|'
  r'climbed|hiked|reduced|slashed|cut|up|down|cheaper|costlier|dearer|higher|lower)\s+by\b|'
  r'\b(?:price\s+)?(?:hike|increase|rise|jump|surge|drop|fall|decline|dip|cut|reduction|discount|rebate|'
  r'cashback|surcharge)\s+of\b',
  caseSensitive: false,
);
final _gstIncluded = RegExp(
  r'(?<!\b(?:not|no|non)[-\s]+)\b(?:incl(?:\.|uding|usive)?\s*(?:of\s+)?gst|gst\s+(?:incl(?:\.|uded|usive)?)|with\s+gst)\b',
  caseSensitive: false,
);
final _gstExtra = RegExp(
  r'(?:\+\s*(?:\d+\s*%\s*)?gst|\bplus\s+gst|\bgst\s+(?:@\s*\d+\s*%\s*)?extra|'
  r'\bexcl(?:\.|uding|usive)?\s*(?:of\s+)?gst|\bgst\s+excl(?:\.|uded|usive)?\b|'
  r'\bwithout\s+gst|\bnot\s+incl(?:\.|uding|usive|uded)?\s*(?:of\s+)?gst\b|'
  r'\bgst\s+not\s+incl(?:\.|uded|usive)\b|\b(?:do|does)\s+not\s+include\s+gst\b|'
  r"\b(?:don't|doesn't)\s+include\s+gst\b|\bnon[-\s]?inclusive\s+of\s+gst\b)",
  caseSensitive: false,
);
final _freightIncluded = RegExp(
  r'(?<!\b(?:not|no|non)[-\s]+)\b(?:incl(?:\.|uding|usive)?\s*(?:of\s+)?(?:freight|delivery|transport)|free\s+delivery|delivered\s+price)\b',
  caseSensitive: false,
);
final _freightExtra = RegExp(
  r'(?:\b(?:freight|delivery|transport)(?:\s+charges?)?\s+(?:extra|separate(?:ly)?|charged\s+separately|'
  r'not\s+incl(?:\.|uded|usive)|excl(?:\.|uded|usive)?)\b'
  r'|\b(?:not\s+incl(?:\.|uding|usive|uded)?|excl(?:\.|uding|usive)?)\s*(?:of\s+)?(?:freight|delivery|transport)\b'
  r'|\b(?:without\s+(?:freight|delivery|transport)|(?:no|not)\s+free\s+delivery|'
  r"(?:do|does)\s+not\s+include\s+(?:freight|delivery|transport)|(?:don't|doesn't)\s+include\s+(?:freight|delivery|transport))\b"
  r'|\bex[- ]?(?:works|godown|factory|warehouse|yard)\b|\+\s*freight|\bplus\s+freight)',
  caseSensitive: false,
);

// Major cities, to catch a line about another city on a page that names
// ours in its title. Each group is one city.
const _cityGroups = [
  ['pune', 'poona'], ['mumbai', 'bombay'], ['delhi', 'new delhi'], ['bengaluru', 'bangalore'],
  ['chennai', 'madras'], ['hyderabad'], ['kolkata', 'calcutta'], ['ahmedabad'], ['surat'], ['nagpur'],
  ['nashik', 'nasik'], ['thane'], ['jaipur'], ['lucknow'], ['kanpur'], ['indore'], ['bhopal'], ['patna'],
  ['raipur'], ['coimbatore'], ['kochi', 'cochin'], ['visakhapatnam', 'vizag'], ['vadodara', 'baroda'],
  ['rajkot'], ['ludhiana'], ['chandigarh'], ['aurangabad'], ['kolhapur'], ['solapur'], ['noida'],
  ['gurugram', 'gurgaon'], ['ghaziabad'], ['faridabad'], ['madurai'], ['mysuru', 'mysore'], ['guwahati'],
  ['bhubaneswar'], ['ranchi'], ['jamshedpur'], ['dehradun'], ['goa'],
];

final _dateKeyword = RegExp(
  r'\b(?:updated|update|as\s+on|as\s+of|dated|w\.?e\.?f\.?|effective|price\s+list|rates?\s+(?:for|on)|today)\b',
  caseSensitive: false,
);
final _dateDayMonth = RegExp(
  r'\b(\d{1,2})(?:st|nd|rd|th)?[\s\-]+([a-z]{3,9})\.?,?[\s\-]+(\d{4})\b',
  caseSensitive: false,
);
final _dateMonthDay = RegExp(r'\b([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b', caseSensitive: false);
final _dateNumeric = RegExp(r'\b(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{4})\b');
final _dateIso = RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b');
final _partialNumericDate = RegExp(r'(?<![\d/.\-])(\d{1,2})([/.\-])(\d{1,2})\2(\d{2})(?![\d/.\-])');
final _partialDayMonth = RegExp(r'\b(\d{1,2})(?:st|nd|rd|th)?[\s\-/]+([a-z]{3,9})\b', caseSensitive: false);
final _partialMonthDay = RegExp(
  r'\b([a-z]{3,9})\.?[\s\-/]+(\d{1,2})(?:st|nd|rd|th)?\b(?!\s*(?:mm|cm|kg|kgs|ft|inch|inches|mt|tonnes?|tons?|bags?|%|₹))',
  caseSensitive: false,
);
final _partialMonthYear = RegExp(r"\b([a-z]{3,9})\.?[\s\-/']+(?:20\d{2}|'\d{2})\b", caseSensitive: false);
final _partialKeywordDayMonth = RegExp(
  r'\b(?:on|dated|as\s+on|as\s+of|updated|since|w\.?e\.?f\.?)\s+(\d{1,2})[/.\-](\d{1,2})(?![\d/.\-])',
  caseSensitive: false,
);

DateTime? _date(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31 || year < 2000 || year > 2100) return null;
  final d = DateTime.utc(year, month, day);
  return d.month == month && d.day == day ? d : null;
}

const _fullMonths = [
  'january', 'february', 'march', 'april', 'may', 'june',
  'july', 'august', 'september', 'october', 'november', 'december',
];

/// "Dec", "December" and "Sept" are months. "Decimal" is not.
int? _month(String word) {
  final w = word.toLowerCase();
  if (w.length < 3) return null;
  for (var i = 0; i < 12; i++) {
    if (_fullMonths[i].startsWith(w)) return i + 1;
  }
  return null;
}

/// Every date written in [text], in Indian day-first order for numbers.
List<DateTime> _datesIn(String text) {
  final found = <DateTime>[];
  for (final m in _dateIso.allMatches(text)) {
    final d = _date(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    if (d != null) found.add(d);
  }
  for (final m in _dateNumeric.allMatches(text)) {
    final d = _date(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
    if (d != null) found.add(d);
  }
  for (final m in _dateDayMonth.allMatches(text)) {
    final month = _month(m[2]!);
    final d = month == null ? null : _date(int.parse(m[3]!), month, int.parse(m[1]!));
    if (d != null) found.add(d);
  }
  for (final m in _dateMonthDay.allMatches(text)) {
    final month = _month(m[1]!);
    final d = month == null ? null : _date(int.parse(m[3]!), month, int.parse(m[2]!));
    if (d != null) found.add(d);
  }
  return found;
}

/// True when [text] carries a two-digit year or a date without a year, so
/// we never fall back to the page's newer date.
bool _hasPartialDate(String text) {
  for (final m in _partialNumericDate.allMatches(text)) {
    final a = int.parse(m[1]!), b = int.parse(m[3]!);
    if ((a >= 1 && a <= 31 && b >= 1 && b <= 12) || (a >= 1 && a <= 12 && b >= 1 && b <= 31)) return true;
  }
  for (final m in _partialDayMonth.allMatches(text)) {
    final day = int.parse(m[1]!);
    if (day >= 1 && day <= 31 && _month(m[2]!) != null) return true;
  }
  for (final m in _partialMonthDay.allMatches(text)) {
    final day = int.parse(m[2]!);
    if (day >= 1 && day <= 31 && _month(m[1]!) != null) return true;
  }
  for (final m in _partialMonthYear.allMatches(text)) {
    if (_month(m[1]!) != null) return true;
  }
  for (final m in _partialKeywordDayMonth.allMatches(text)) {
    final a = int.parse(m[1]!), b = int.parse(m[2]!);
    if ((a >= 1 && a <= 31 && b >= 1 && b <= 12) || (a >= 1 && a <= 12 && b >= 1 && b <= 31)) return true;
  }
  return false;
}

String _stripDates(String text) {
  var s = text;
  for (final r in [_dateIso, _dateNumeric, _dateDayMonth, _dateMonthDay]) {
    s = s.replaceAll(r, ' ');
  }
  return s;
}

DateTime? _latest(Iterable<DateTime> dates) =>
    dates.isEmpty ? null : dates.reduce((a, b) => a.isAfter(b) ? a : b);

/// The page's own "updated on" date, from lines that say so.
DateTime? _pageDate(ResearchSource source) =>
    _latest([for (final p in source.passages) if (_dateKeyword.hasMatch(p)) ..._datesIn(p)]);

/// 10.0 is written 10, as the User would type it.
num _plain(num n) => n == n.truncate() ? n.truncate() : n;

String _squash(String text) => text.toLowerCase().replaceAll(RegExp(r'[\s\-_]+'), '');

RegExp _word(String word) =>
    RegExp('(?<![\\p{L}\\p{N}])${RegExp.escape(word)}s?(?![\\p{L}\\p{N}])', caseSensitive: false, unicode: true);

bool _hasWord(String text, String word) => _word(word).hasMatch(text);

final _neutralSpanWords = RegExp(
  r'(?<![\p{L}\p{N}])(?:updated|update|as|on|of|dated|effective|price|prices|rate|rates|cost|costs|'
  r'today|current|latest|local|market|mandi|apmc|depot|dealer|dealers|wholesale|retail|mrp|'
  r'for|in|at|by|from|to|per|the|a|an|and|or|is|are|only|net|list|daily|grade|size|gst|freight|'
  r'delivery|transport|plus|extra|incl|excl|included|including|inclusive|excluded|excluding|'
  r'without|with|charges|charge|free|delivered|separately|ex|works|godown|factory|warehouse|yard|'
  r'w|e|f|rs|inr|rupees|bar|bars|rod|rods)(?![\p{L}\p{N}])',
  caseSensitive: false,
  unicode: true,
);

class _RowMatcher {
  _RowMatcher(this.request)
      : _itemTokens = _tokens(request.item),
        _cities = _cityGroups.firstWhere(
          (g) => g.contains(ResearchRequest._clean(request.city).toLowerCase()),
          orElse: () => [ResearchRequest._clean(request.city).toLowerCase()],
        );

  final ResearchRequest request;
  final List<String> _itemTokens;
  final List<String> _cities;

  static const _generic = {'bar', 'bars', 'rod', 'rods', 'price', 'rate', 'rates'};

  static List<String> _tokens(String item) {
    final all = ResearchRequest._clean(item).toLowerCase().split(' ').where((t) => t.length >= 2).toList();
    final specific = all.where((t) => !_generic.contains(t)).toList();
    return specific.isEmpty ? all : specific;
  }

  static final _feGrade = RegExp(r'\bfe\s*-?\s*(\d{3})\s*(d|sd|crs)?\b', caseSensitive: false);
  static final _otherGrade = RegExp(
    r'\b(?:grade\s*-?\s*(\d{2,3})|(\d{2,3})\s*-?\s*grade|(?:opc|ppc|psc)\s*-?\s*(\d{2,3}))\b',
    caseSensitive: false,
  );
  static final _mmSize = RegExp(r'(?<![\d.])(\d+(?:\.\d+)?)\s?mm\b', caseSensitive: false);
  static final _unitSize = RegExp(
    r'(?<![\p{L}\p{N}.])(\d+(?:\.\d+)?)\s*(mm|cm|inches|inch|ft|feet|foot|kilograms?|kilos?|kgs?|grams?|gms?|g|ml|litres?|liters?|ltrs?|metres?|meters?|mtrs?)(?![\p{L}\p{N}])',
    caseSensitive: false,
    unicode: true,
  );
  static final _bareGrade = RegExp(r'^\d{3}(?:d|sd|crs)?$');
  static final _plainSize = RegExp(r'^(\d+(?:\.\d+)?)(?:mm)?$');
  static final _specPart = RegExp(r'\d+(?:\.\d+)?|[\p{L}]+|[^\p{L}\p{N}\s\-_]+', unicode: true);

  bool _hasOtherCity(String text) {
    final elsewhere = _cities.fold(text, (t, c) => t.replaceAll(_word(c), ''));
    return _cityGroups.any((g) => g.any((c) => _hasWord(elsewhere, c)));
  }

  static Set<String> _feGradesIn(String text) =>
      {for (final m in _feGrade.allMatches(text)) 'fe${m[1]}${(m[2] ?? '').toLowerCase()}'};

  static Set<String> _mmSizesIn(String text) =>
      {for (final m in _mmSize.allMatches(text)) '${_plain(num.parse(m[1]!))}mm'};

  static String? _sizeUnitFamily(String raw) {
    final u = raw.toLowerCase();
    if (u == 'mm') return 'mm';
    if (u == 'cm') return 'cm';
    if (u == 'inch' || u == 'inches') return 'inch';
    if (u == 'ft' || u == 'feet' || u == 'foot') return 'ft';
    if (RegExp(r'^(?:kgs?|kilos?|kilograms?)$').hasMatch(u)) return 'kg';
    if (RegExp(r'^(?:g|gms?|grams?)$').hasMatch(u)) return 'g';
    if (u == 'ml') return 'ml';
    if (RegExp(r'^(?:litres?|liters?|ltrs?)$').hasMatch(u)) return 'litre';
    if (RegExp(r'^(?:metres?|meters?|mtrs?)$').hasMatch(u)) return 'metre';
    return null;
  }

  static Set<String> _sizesForFamily(String text, String family) => {
        for (final m in _unitSize.allMatches(text))
          if (_sizeUnitFamily(m[2]!) == family) '${_plain(num.parse(m[1]!))}$family',
      };

  static bool _hasSpec(String text, String spec) {
    final parts = [for (final m in _specPart.allMatches(spec)) RegExp.escape(m[0]!)];
    if (parts.isEmpty) return false;
    final body = parts.join(r'[\s\-_]*');
    return RegExp(
      '(?<![\\p{L}\\p{N}.])$body(?![\\p{L}\\p{N}]|\\.\\d)',
      caseSensitive: false,
      unicode: true,
    ).hasMatch(text);
  }

  bool _hasOtherWords(String span, int priceStart, int priceUnitEnd) {
    var rest = '${span.substring(0, priceStart)} ${span.substring(priceUnitEnd)}';
    rest = _stripDates(rest);
    for (final r in [_gstExtra, _gstIncluded, _freightExtra, _freightIncluded, _feGrade, _unitSize]) {
      rest = rest.replaceAll(r, ' ');
    }
    for (final c in _cities) {
      rest = rest.replaceAll(_word(c), ' ');
    }
    for (final field in [request.item, request.size, request.grade]) {
      if (field == null) continue;
      for (final part in field.split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) {
        if (part.isNotEmpty) rest = rest.replaceAll(_word(part), ' ');
      }
    }
    rest = rest.replaceAll(_neutralSpanWords, ' ');
    return RegExp(r'\p{L}', unicode: true).hasMatch(rest);
  }

  /// "62-65 rupees", "60 and 65 rupees": the lower price stands just before.
  /// Not a date, the size or grade asked for ("Fe 500 - 620 rupees"), or a
  /// number far below the price ("OPC 53 - 380 rupees").
  bool _endsRange(String before, String price) {
    final low = _rangeBefore.firstMatch(_stripDates(before))?[1];
    if (low == null) return false;
    final from = int.parse(low.replaceAll(',', '')), to = int.parse(price.replaceAll(',', ''));
    if (from > to || from * 3 < to) return false;
    return ![request.item, request.size, request.grade].nonNulls.any((f) => RegExp('(?<!\\d)$low(?!\\d)').hasMatch(f));
  }

  _Outcome? check(
    ResearchSource source,
    String passage,
    _Segment segment,
    int passageIndex,
    DateTime? pageDate,
    DateTime checkedDay,
    DateTime checkedAt, {
    required bool split,
  }) {
    final span = passage.substring(segment.start, segment.end);
    final prices = _money.allMatches(span).toList();
    if (prices.isEmpty) return null;
    final price = prices.first;
    final before = span.substring(0, price.start);
    final after = span.substring(price.end);

    if (_multiplier.hasMatch(after)) return const _Outcome.reject(RejectReason.conversion);
    if (prices.length > 1 || _rangeAfter.hasMatch(after) || (price[3] != null && _endsRange(before, price[3]!))) {
      return const _Outcome.reject(RejectReason.ambiguousValue);
    }
    final unitMatch = _unitAfter.firstMatch(after);
    if (unitMatch == null) return const _Outcome.reject(RejectReason.unitMissing);
    if (_unitOf(unitMatch[1]!) != request.unit) return const _Outcome.reject(RejectReason.unitMismatch);
    if (_startingAt.hasMatch(span)) return const _Outcome.reject(RejectReason.startingAt);
    if (_bulk.hasMatch(span)) return const _Outcome.reject(RejectReason.bulkOnly);
    final afterUnit = after.substring(unitMatch.end);
    if (_notExact.hasMatch(span) ||
        _deltaBefore.hasMatch(before) ||
        _deltaAfter.hasMatch(afterUnit) ||
        _deltaSpan.hasMatch(before)) {
      return const _Outcome.reject(RejectReason.notExact);
    }

    final title = source.title;
    var itemFromTitle = false;
    for (final token in _itemTokens) {
      if (_hasWord(span, token)) continue;
      if (!_hasWord(title, token)) return const _Outcome.reject(RejectReason.itemMissing);
      itemFromTitle = true;
    }

    // Without our own city's name: "Navi Mumbai" does not name Mumbai.
    if (_hasOtherCity(span)) return const _Outcome.reject(RejectReason.cityMismatch);
    if (!_cities.any((c) => _hasWord(span, c))) {
      if (split && _hasOtherCity(passage)) return const _Outcome.reject(RejectReason.cityMismatch);
      if (!_cities.any((c) => _hasWord(title, c))) return const _Outcome.reject(RejectReason.cityMissing);
    }

    final specSpan = _stripDates('$before $afterUnit');

    final grade = request.grade == null ? null : _squash(ResearchRequest._clean(request.grade!));
    if (grade != null && grade.isNotEmpty) {
      // "500D" is Fe500D.
      final grades = {grade, if (_bareGrade.hasMatch(grade)) 'fe$grade'};
      final stated = _feGradesIn(span);
      if (stated.isNotEmpty && (stated.length > 1 || !grades.contains(stated.first))) {
        return const _Outcome.reject(RejectReason.gradeMismatch);
      }
      if (stated.isEmpty && !grades.any((g) => _hasSpec(specSpan, g))) {
        if (split && _feGradesIn(passage).any((g) => !grades.contains(g))) {
          return const _Outcome.reject(RejectReason.gradeMismatch);
        }
        if (!grades.any((g) => _hasSpec(title, g))) return const _Outcome.reject(RejectReason.gradeMissing);
        if (_otherGrade.allMatches(specSpan).any((m) => !grades.contains(m[1] ?? m[2] ?? m[3]))) {
          return const _Outcome.reject(RejectReason.gradeMismatch);
        }
      }
    }

    final size = request.size == null ? null : _squash(ResearchRequest._clean(request.size!));
    if (size != null && size.isNotEmpty) {
      // "10" and "10.0 mm" are 10 mm; unit-bearing sizes like "6 inch" check
      // all sizes in the same unit family so "16 inch" never passes for "6 inch".
      final number = _plainSize.firstMatch(size)?[1];
      final rawSize = ResearchRequest._clean(request.size!);
      final unitSizeMatch = _unitSize.firstMatch(rawSize);
      final unitFamily = unitSizeMatch != null && unitSizeMatch.start == 0 && unitSizeMatch.end == rawSize.length
          ? _sizeUnitFamily(unitSizeMatch[2]!)
          : null;
      final sizes = {
        size,
        if (number != null) '${_plain(num.parse(number))}mm',
        if (unitFamily != null) '${_plain(num.parse(unitSizeMatch![1]!))}$unitFamily',
      };
      final stated = unitFamily != null ? _sizesForFamily(specSpan, unitFamily) : _mmSizesIn(span);
      if (stated.isNotEmpty && (stated.length > 1 || !sizes.contains(stated.first))) {
        return const _Outcome.reject(RejectReason.sizeMismatch);
      }
      if (stated.isEmpty && !sizes.any((s) => _hasSpec(specSpan, s))) {
        final passageStated = unitFamily != null ? _sizesForFamily(passage, unitFamily) : _mmSizesIn(passage);
        if (split && passageStated.any((s) => !sizes.contains(s))) {
          return const _Outcome.reject(RejectReason.sizeMismatch);
        }
        if (!sizes.any((s) => _hasSpec(title, s))) return const _Outcome.reject(RejectReason.sizeMissing);
      }
    }

    // The listing's own date: on the line, then the page's "updated" line,
    // then the date the search provider read. Never the check date.
    DateTime? date = _latest(_datesIn(span));
    var from = DateSource.line;
    if (date == null && _hasPartialDate(span)) {
      return const _Outcome.reject(RejectReason.undated);
    }
    if (date == null && split) {
      final lineDates = _datesIn(passage).toSet();
      if (lineDates.length > 1) return const _Outcome.reject(RejectReason.undated);
      if (lineDates.length == 1) {
        date = lineDates.single;
      } else if (_hasPartialDate(passage)) {
        return const _Outcome.reject(RejectReason.undated);
      }
    }
    if (date == null) {
      date = pageDate;
      from = DateSource.page;
    }
    if (date == null && source.publishedDate != null) {
      final p = DateTime.tryParse(source.publishedDate!);
      date = p == null ? null : DateTime.utc(p.year, p.month, p.day);
      from = DateSource.published;
    }
    if (date == null) return const _Outcome.reject(RejectReason.undated);
    final age = checkedDay.difference(date).inDays;
    if (age < 0) return const _Outcome.reject(RejectReason.futureDate);
    if (age > request.category.maxAgeDays) return const _Outcome.reject(RejectReason.stale);

    if (itemFromTitle && _hasOtherWords(span, price.start, price.end + unitMatch.end)) {
      return const _Outcome.reject(RejectReason.itemMissing);
    }

    final whole = (price[1] ?? price[3])!.replaceAll(',', '');
    final fraction = (price[2] ?? price[4] ?? '').padRight(2, '0');
    final paise = int.parse(whole) * 100 + (fraction.isEmpty ? 0 : int.parse(fraction));
    if (paise <= 0) return const _Outcome.reject(RejectReason.ambiguousValue);

    return _Outcome.accept(EvidenceRow(
      url: source.url,
      publisher: source.publisher,
      title: source.title,
      passageIndex: passageIndex,
      start: segment.start,
      end: segment.end,
      span: span,
      item: ResearchRequest._clean(request.item),
      unit: request.unit,
      amountPaise: paise,
      effectiveDate: date,
      dateSource: from,
      checkedAt: checkedAt,
      terms: EvidenceTerms(
        gst: _gstExtra.hasMatch(span)
            ? TermBasis.extra
            : _gstIncluded.hasMatch(span)
                ? TermBasis.included
                : TermBasis.unknown,
        freight: _freightExtra.hasMatch(span)
            ? TermBasis.extra
            : _freightIncluded.hasMatch(span)
                ? TermBasis.included
                : TermBasis.unknown,
        wholesale: RegExp(r'\bwholesale\b', caseSensitive: false).hasMatch(span)
            ? true
            : RegExp(r'\b(?:retail|mrp)\b', caseSensitive: false).hasMatch(span)
                ? false
                : null,
      ),
    ));
  }
}
