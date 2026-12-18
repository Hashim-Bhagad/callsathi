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
  static final _longDigits = RegExp(r'\d{5,}');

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

  static String _bound(String value, int max) {
    final clean = value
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
