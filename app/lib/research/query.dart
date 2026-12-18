/// The exact public query and the checks that keep personal data out of it.
///
/// Only validated slots reach the web: item, size, grade, unit, city and a
/// category. Core's [ResearchRequest.validate] holds the shape rules (the
/// Worker repeats them); this adds "missing" and plain-words messages.
library;

import 'contract.dart';

/// A field the User still needs to fill or fix.
enum ResearchField { item, size, grade, unit, city }

class QueryCheck {
  const QueryCheck(this.problems, this.request);

  /// Field to plain-words problem. Empty means ready to search.
  final Map<ResearchField, String> problems;

  /// The request, when [ok].
  final ResearchRequest? request;
  bool get ok => problems.isEmpty && request != null;
}

abstract final class ResearchQueries {
  static const _notAllowed = 'Only the item, size, grade, unit and city can be searched';

  // Core's personal-word list, plus words that point at a person in Hindi.
  static final _personal = RegExp(r'\b(?:my|mera|meri|mere|uska|uski|his|her|cvv|kyc)\b', caseSensitive: false);

  static QueryCheck check(ResearchFields f) {
    final problems = <ResearchField, String>{};
    if (f.item.trim().isEmpty) problems[ResearchField.item] = 'Add the item';
    if (f.unit == null) problems[ResearchField.unit] = 'Pick a unit';
    if (f.city.trim().isEmpty) problems[ResearchField.city] = 'Add the city';

    for (final (field, value) in [
      (ResearchField.item, f.item),
      (ResearchField.size, f.size),
      (ResearchField.grade, f.grade),
      (ResearchField.city, f.city),
    ]) {
      if (_personal.hasMatch(value)) problems.putIfAbsent(field, () => _notAllowed);
    }

    // Core's shape rules on every slot typed so far, even before the form is
    // complete: blanks get a harmless stand-in that core accepts.
    String? opt(String v) => v.trim().isEmpty ? null : v;
    final probe = ResearchRequest(
      category: f.category,
      item: f.item.trim().isEmpty ? 'ok' : f.item,
      size: opt(f.size),
      grade: opt(f.grade),
      city: f.city.trim().isEmpty ? 'ok' : f.city,
      unit: f.unit ?? ResearchUnit.kg,
    );
    for (final name in probe.validate()) {
      final field = ResearchField.values.asNameMap()[name];
      if (field != null) problems.putIfAbsent(field, () => _messageFor(field, f));
    }
    final request = f.toRequest();
    return QueryCheck(problems, problems.isEmpty ? request : null);
  }

  static String _messageFor(ResearchField field, ResearchFields f) {
    final value = switch (field) {
      ResearchField.item => f.item,
      ResearchField.size => f.size,
      ResearchField.grade => f.grade,
      ResearchField.city => f.city,
      ResearchField.unit => '',
    }.trim();
    if (field == ResearchField.item && value.length < 2) return 'Add the item';
    if (field == ResearchField.city && value.length < 2) return 'Add the city';
    final max = switch (field) {
      ResearchField.item => 40,
      ResearchField.size => 20,
      ResearchField.grade => 30,
      _ => 30,
    };
    if (value.length > max) return 'Keep it under $max letters';
    if (RegExp(r'\d{5,}').hasMatch(value) || value.contains('@') || value.contains(':')) return _notAllowed;
    if (field == ResearchField.city && RegExp(r'\d').hasMatch(value)) return 'Use letters only';
    if (!RegExp(r'^[\p{L}\p{M}\p{N} .\-/]*$', unicode: true).hasMatch(value)) {
      return 'Use letters, numbers and spaces only';
    }
    return _notAllowed;
  }

  /// The exact text the Worker sends to the web search, e.g.
  /// "TMT bar 10 mm Fe500 price in Pune INR per kg". Null until [check] passes.
  static String? publicText(ResearchFields f) => check(f).request?.query;
}
