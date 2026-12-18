/// Research with evidence: the app side of the contract (Dec 20 cut).
///
/// The wire contract and evidence rules are core's (feat/research-worker,
/// `package:callsathi_core/research.dart`, contract v1 at the top of
/// `src/research/evidence.dart`): [ResearchRequest], [ResearchSearchResponse],
/// [ResearchFailure] and [evaluateEvidence]. This file adds only the small
/// app-side seams around them:
///
/// 1. [ResearchPrefill] is what the form and confirm sheet open with. Core's
///    in-call `ResearchSuggestion` (`package:callsathi_core/brain.dart`,
///    `src/brain/assist.dart`) is a different type with the same job; it is
///    mapped onto this one in one place, `prefillFromSuggestion` in
///    `handoff.dart`. Core carries no words, so a mapped prefill has none.
///
/// 2. [ResearchFields] is the editable, possibly incomplete form state; a
///    complete one becomes a core [ResearchRequest].
///
/// 3. [ResearchSearchClient] is the seam over `POST /research/search`
///    (`WorkerResearchClient`), throwing [ResearchException] with a
///    [ResearchProblem]: core's failure codes folded into what the app does.
library;

import 'package:callsathi_core/research.dart';

export 'package:callsathi_core/research.dart';

/// What a research form or confirm sheet opens with: typed fields only.
/// [words] is what the Person said, for the User's eyes on the confirm sheet
/// and nowhere else. [replay] marks a suggestion from a replayed call: the
/// sheet labels it, and Today never lists it.
class ResearchPrefill {
  const ResearchPrefill({
    this.item,
    this.size,
    this.grade,
    this.unit,
    this.city,
    this.words,
    this.category = ResearchCategory.material,
    this.replay = false,
  });

  final String? item;
  final String? size;
  final String? grade;

  /// A [ResearchUnit] name, or a common spelling ("kilo", "sq ft").
  final String? unit;
  final String? city;

  /// Shown only. Never sent, stored or logged.
  final String? words;
  final ResearchCategory category;
  final bool replay;

  ResearchFields toFields() => ResearchFields(
    item: item ?? '',
    size: size ?? '',
    grade: grade ?? '',
    unit: ResearchFields.unitFrom(unit),
    city: city ?? '',
    category: category,
  );
}

/// The form's state: what the User has typed so far.
class ResearchFields {
  const ResearchFields({
    this.item = '',
    this.size = '',
    this.grade = '',
    this.unit,
    this.city = '',
    this.category = ResearchCategory.material,
  });

  factory ResearchFields.of(ResearchRequest r) => ResearchFields(
    item: r.item,
    size: r.size ?? '',
    grade: r.grade ?? '',
    unit: r.unit,
    city: r.city,
    category: r.category,
  );

  final String item;
  final String size;
  final String grade;
  final ResearchUnit? unit;
  final String city;
  final ResearchCategory category;

  static ResearchUnit? unitFrom(String? word) {
    final w = word?.trim().toLowerCase().replaceAll(RegExp(r'[\s.]'), '');
    return switch (w) {
      null || '' => null,
      'kg' || 'kilo' || 'kilogram' || 'kgs' => ResearchUnit.kg,
      'tonne' || 'ton' || 'tons' || 'tonnes' || 'mt' => ResearchUnit.tonne,
      'quintal' || 'qtl' => ResearchUnit.quintal,
      'piece' || 'pc' || 'pcs' || 'nos' => ResearchUnit.piece,
      'bag' || 'bags' => ResearchUnit.bag,
      'litre' || 'liter' || 'l' || 'ltr' => ResearchUnit.litre,
      'metre' || 'meter' || 'm' => ResearchUnit.metre,
      'sqft' || 'squarefeet' || 'squarefoot' => ResearchUnit.sqft,
      _ => ResearchUnit.values.asNameMap()[w],
    };
  }

  static String unitWords(ResearchUnit u) => u == ResearchUnit.sqft ? 'sq ft' : u.name;

  static String categoryWords(ResearchCategory c) => switch (c) {
    ResearchCategory.steel => 'Steel',
    ResearchCategory.produce => 'Farm produce',
    ResearchCategory.material => 'Other material',
  };

  /// Null until item, unit and city are present (shape is checked separately).
  ResearchRequest? toRequest() {
    if (item.trim().isEmpty || city.trim().isEmpty || unit == null) return null;
    String? opt(String v) => v.trim().isEmpty ? null : v;
    return ResearchRequest(category: category, item: item, size: opt(size), grade: opt(grade), city: city, unit: unit!);
  }
}

/// Where a result came from. Saved and sample results are always labelled.
enum ResultOrigin { live, saved, sample }

/// What the app does about a failed search. [transient] ones retry with
/// backoff (1, 5, 30 minutes); the rest stop the job.
enum ResearchProblem {
  offline(transient: true),
  busy(transient: true),
  quota(transient: false),
  disabled(transient: false),
  auth(transient: false),
  refused(transient: false),
  badAnswer(transient: false),
  gaveUp(transient: false);

  const ResearchProblem({required this.transient});
  final bool transient;

  /// Core's failure codes, folded. A 404 with no code means the route is
  /// not deployed on this Worker: search is off, not busy.
  static ResearchProblem fromFailure(ResearchFailure f, {int? status}) => switch (f.code) {
    ResearchFailureCode.rateLimited || ResearchFailureCode.upstream => busy,
    ResearchFailureCode.unknown => status == 404 ? disabled : busy,
    ResearchFailureCode.dailyLimit => quota,
    ResearchFailureCode.disabled => disabled,
    ResearchFailureCode.unauthorized => auth,
    ResearchFailureCode.invalid || ResearchFailureCode.tooLarge => refused,
  };
}

class ResearchException implements Exception {
  const ResearchException(this.problem, {this.retryAfter});
  final ResearchProblem problem;
  final Duration? retryAfter;

  @override
  String toString() => 'ResearchException(${problem.name})';
}

/// The Worker adapter seam. Real one: `WorkerResearchClient`.
abstract interface class ResearchSearchClient {
  /// Throws [ResearchException].
  Future<ResearchSearchResponse> search(ResearchRequest request);
}
