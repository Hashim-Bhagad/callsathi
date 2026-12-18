/// The exact public query and the checks that keep personal data out of it.
///
/// Only four validated slots reach the web: item, grade, unit, city. No
/// free text, no transcript, no names, numbers that look like phone numbers,
/// OTPs, emails, links or account words. The Worker applies its own checks too.
library;

import 'contract.dart';

/// A field the User still needs to fill or fix.
enum ResearchField { item, grade, unit, city }

class QueryCheck {
  const QueryCheck(this.problems);

  /// Field to plain-words problem. Empty means ready to search.
  final Map<ResearchField, String> problems;
  bool get ok => problems.isEmpty;
}

abstract final class ResearchQueries {
  /// Units the form offers. Others are refused (ambiguous free text).
  static const units = ['kg', 'tonne', 'quintal', 'piece', 'bag', 'litre', 'metre', 'sq ft', 'box', 'dozen'];

  static final _slot = RegExp(r"^[A-Za-z0-9][A-Za-z0-9 .\-/+&']*$");
  static final _city = RegExp(r"^[A-Za-z][A-Za-z .\-']*$");
  static final _longDigits = RegExp(r'\d{5,}');
  static final _email = RegExp(r'@');
  static final _link = RegExp(r'(https?:|www\.|\.com\b|\.in\b)', caseSensitive: false);
  static final _private = RegExp(
    r'\b(otp|pin|password|passcode|account|a/c|ifsc|upi|aadhaar|aadhar|pan|cvv|kyc|phone|mobile|number|address|my|mera|meri|his|her)\b',
    caseSensitive: false,
  );

  static String _clean(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// Trims and collapses spaces in every slot.
  static ResearchQuery normalise(ResearchQuery q) => ResearchQuery(
    item: _clean(q.item),
    grade: _clean(q.grade),
    unit: _clean(q.unit).toLowerCase(),
    city: _clean(q.city),
  );

  static QueryCheck check(ResearchQuery raw) {
    final q = normalise(raw);
    final problems = <ResearchField, String>{};

    String? slot(String v, {required int max, required RegExp shape, required String missing, bool optional = false}) {
      if (v.isEmpty) return optional ? null : missing;
      if (v.length > max) return 'Keep it under $max letters';
      if (_longDigits.hasMatch(v) || _email.hasMatch(v) || _link.hasMatch(v) || _private.hasMatch(v)) {
        return 'Only the item, grade, unit and city can be searched';
      }
      if (!shape.hasMatch(v)) return 'Use letters, numbers and spaces only';
      return null;
    }

    final item = slot(q.item, max: 40, shape: _slot, missing: 'Add the item');
    if (item != null) problems[ResearchField.item] = item;
    // Grade is optional only when the User clears it on purpose: suggestions
    // ask for it first ("Add the grade"), the form allows "Any".
    final grade = slot(q.grade, max: 20, shape: _slot, missing: 'Add the grade, or type Any');
    if (grade != null) problems[ResearchField.grade] = grade;
    if (q.unit.isEmpty) {
      problems[ResearchField.unit] = 'Pick a unit';
    } else if (!units.contains(q.unit)) {
      problems[ResearchField.unit] = 'Pick a unit from the list';
    }
    final city = slot(q.city, max: 30, shape: _city, missing: 'Add the city');
    if (city != null) problems[ResearchField.city] = city;
    return QueryCheck(problems);
  }

  /// The exact text sent to the web search, e.g.
  /// "TMT 10 mm Fe500 Pune INR per kg". Null until [check] passes.
  static String? publicText(ResearchQuery raw) {
    if (!check(raw).ok) return null;
    final q = normalise(raw);
    final grade = q.grade.toLowerCase() == 'any' ? '' : ' ${q.grade}';
    return '${q.item}$grade ${q.city} INR per ${q.unit}';
  }
}
