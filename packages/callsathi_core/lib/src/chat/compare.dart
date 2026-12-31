/// Plain code, not the AI, reads the amounts and dates of a chat message and
/// compares them with a call's. When in doubt it says nothing.
library;

import '../memory/values.dart';

class FactDifference {
  const FactDifference({required this.amount, required this.due});
  final bool amount;
  final bool due;
  bool get any => amount || due;
}

/// Only details both sides state can differ. Due times compare by IST day.
FactDifference compareTerms({int? callAmountPaise, int? callDueAt, int? chatAmountPaise, int? chatDueAt}) => FactDifference(
  amount: callAmountPaise != null && chatAmountPaise != null && callAmountPaise != chatAmountPaise,
  due: callDueAt != null && chatDueAt != null && istDate(callDueAt) != istDate(chatDueAt),
);

final _foreign = RegExp(r'[$€£¥]|\b(usd|eur|gbp|aed|dollars?|euros?|pounds?|dirhams?)\b', caseSensitive: false);

/// Where [words] first stand in [message] as a whole number, not as a part of
/// a longer one ("5,000" in "15,000").
int? _wholeAt(String message, String words) {
  // The dot of "Rs.5000" is no decimal point; the one of " .5 lakh" is.
  final cutBefore = RegExp(r'(?:\d[.,]?|(?<![\p{L}\p{M}])\.)$', unicode: true), cutAfter = RegExp(r'^[.,]?\d');
  final startsInDigit = RegExp(r'^\d').hasMatch(words), endsInDigit = RegExp(r'\d$').hasMatch(words);
  for (final m in words.toLowerCase().allMatches(message.toLowerCase())) {
    if (startsInDigit && cutBefore.hasMatch(message.substring(0, m.start))) continue;
    if (endsInDigit && cutAfter.hasMatch(message.substring(m.end))) continue;
    return m.start;
  }
  return null;
}

/// The rupee amount in [said] (words copied from [message]), in paise, or
/// null when it is not surely that: not in the message, another currency,
/// not readable, or not what the AI read ([modelPaise], which some models
/// give in rupees).
int? chatAmountPaise({required String message, required String? said, required num? modelPaise}) {
  final words = said?.trim() ?? '';
  if (words.isEmpty || modelPaise == null) return null;
  final at = _wholeAt(message, words);
  if (at == null) return null;
  final end = at + words.length;
  // The currency sign can sit just outside the copied words.
  final around = message.substring(at < 4 ? 0 : at - 4, end + 8 > message.length ? message.length : end + 8);
  if (_foreign.hasMatch(words) || _foreign.hasMatch(around)) return null;
  // How people type it: "5.2L", "4lk".
  final typed = words.replaceAllMapped(RegExp(r'(\d)\s*(?:l|lk|lkh)\b', caseSensitive: false), (m) => '${m[1]} lakh');
  final paise = parseAmountPaise(typed);
  if (paise == null || paise <= 0) return null;
  final model = modelPaise.round();
  return model == paise || model * 100 == paise ? paise : null;
}

/// The due time of [phrase] (words copied from [message]) against the day it
/// was sent, or null when the message does not say it.
int? chatDueAt({required String message, required String? phrase, required String? modelDate, required int sentAtMs}) {
  final words = phrase?.trim() ?? '';
  if (words.isEmpty || !message.toLowerCase().contains(words.toLowerCase())) return null;
  return resolveDueAtMs(words, modelDate, sentAtMs);
}

/// "Amit Shah" for comparing: lower case, letters and digits only.
String normaliseName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ').trim();

/// Whether two names could be one person: the same name, or one is only the
/// first name of the other. Never used without asking the User.
bool namesCouldMatch(String a, String b) {
  final x = normaliseName(a), y = normaliseName(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  final p = x.split(' '), q = y.split(' ');
  return (p.length == 1 || q.length == 1) && p.first == q.first && p.first.length > 1;
}
