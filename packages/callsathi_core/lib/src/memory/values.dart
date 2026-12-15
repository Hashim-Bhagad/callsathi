/// Plain value helpers for Memory: Indian phone numbers, rupee amounts in
/// paise, and dates resolved against the call date (all in IST).
library;

import 'package:intl/intl.dart';

// ---------------------------------------------------------------------------
// Phone numbers
// ---------------------------------------------------------------------------

/// Normalises an Indian (or already international) number to E.164.
///
/// "098765 43210", "+91 98765-43210", "0091 9876543210", "919876543210" and
/// "9876543210" all become "+919876543210". A number that already starts with
/// "+" keeps its country code. Returns null for anything that is not a dialable
/// number (short codes, sender ids such as "VM-HDFCBK").
String? normaliseE164(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final hasPlus = trimmed.startsWith('+');
  if (RegExp(r'[A-Za-z]').hasMatch(trimmed)) return null;
  final digits = trimmed.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return null;
  if (hasPlus) {
    return digits.length >= 8 && digits.length <= 15 ? '+$digits' : null;
  }
  if (digits.startsWith('00') && digits.length > 10) {
    final rest = digits.substring(2);
    return rest.length >= 8 && rest.length <= 15 ? '+$rest' : null;
  }
  if (digits.length == 12 && digits.startsWith('91')) return '+$digits';
  if (digits.length == 11 && digits.startsWith('0')) return '+91${digits.substring(1)}';
  if (digits.length == 10) return '+91$digits';
  return null;
}

/// [normaliseE164], or the trimmed input when it cannot be normalised.
String normaliseOrRaw(String raw) => normaliseE164(raw) ?? raw.trim();

/// The last 10 digits of a number (used to match recording file names).
String nationalDigits(String e164) {
  final d = e164.replaceAll(RegExp(r'\D'), '');
  return d.length <= 10 ? d : d.substring(d.length - 10);
}

// ---------------------------------------------------------------------------
// Time in IST
// ---------------------------------------------------------------------------

const Duration istOffset = Duration(hours: 5, minutes: 30);

/// The IST wall-clock date and time for [ms], as a UTC DateTime whose fields
/// read as IST. Only use its fields (year, month, day, weekday).
DateTime istWallClock(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(istOffset);

/// The IST calendar date (time 00:00) for [ms].
DateTime istDate(int ms) {
  final w = istWallClock(ms);
  return DateTime.utc(w.year, w.month, w.day);
}

/// Unix ms of the last millisecond of [date] (an IST calendar date) in IST.
int endOfIstDayMs(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day, 23, 59, 59, 999).subtract(istOffset).millisecondsSinceEpoch;

/// "3 Dec": day first, as Indian users write it and as the app's screens show it.
String formatDay(int ms) => DateFormat('d MMM', 'en_US').format(istWallClock(ms));

/// "Thu 3 Dec"
String formatDayWithWeekday(int ms) => DateFormat('EEE d MMM', 'en_US').format(istWallClock(ms));

/// "2026-12-03 (Thursday)" for the digest prompt.
String formatPromptDate(int ms) {
  final w = istWallClock(ms);
  return '${DateFormat('yyyy-MM-dd', 'en_US').format(w)} (${DateFormat('EEEE', 'en_US').format(w)})';
}

/// "3 Dec 2026" for embedding titles.
String formatLongDate(int ms) => DateFormat('d MMM yyyy', 'en_US').format(istWallClock(ms));

/// "2026-12-03"
String isoDate(DateTime d) => DateFormat('yyyy-MM-dd', 'en_US').format(d);

/// Parses "yyyy-mm-dd" (strictly). Returns a UTC date or null.
DateTime? parseIsoDate(String? s) {
  if (s == null) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s.trim());
  if (m == null) return null;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final dt = DateTime.utc(y, mo, d);
  if (dt.year != y || dt.month != mo || dt.day != d) return null;
  return dt;
}

// ---------------------------------------------------------------------------
// Money
// ---------------------------------------------------------------------------

final NumberFormat _inr = NumberFormat.decimalPattern('en_IN');

/// "₹12,000", "₹1,20,000", "₹12,000.50"
String formatRupees(int paise) {
  final rupees = paise ~/ 100;
  final rest = paise.remainder(100).abs();
  final whole = _inr.format(rupees);
  return rest == 0 ? '₹$whole' : '₹$whole.${rest.toString().padLeft(2, '0')}';
}

const Map<String, double> _numberWords = {
  // Hindi / Hinglish
  'ek': 1, 'do': 2, 'teen': 3, 'tin': 3, 'char': 4, 'chaar': 4, 'paanch': 5, 'panch': 5, 'chhe': 6, 'chhah': 6,
  'chhai': 6, 'saat': 7, 'aath': 8, 'nau': 9, 'das': 10, 'gyarah': 11, 'gyara': 11, 'barah': 12, 'baarah': 12,
  'bara': 12, 'baara': 12, 'terah': 13, 'chaudah': 14, 'pandrah': 15, 'solah': 16, 'satrah': 17, 'atharah': 18,
  'unnis': 19, 'bees': 20, 'pachees': 25, 'pachchis': 25, 'tees': 30, 'chalis': 40, 'chaalis': 40, 'pachas': 50,
  'pachaas': 50, 'sattar': 70, 'assi': 80, 'nabbe': 90, 'dedh': 1.5, 'dhai': 2.5, 'adhai': 2.5, 'dhaai': 2.5,
  // English
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12, 'fifteen': 15, 'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50,
  // Devanagari
  'एक': 1, 'दो': 2, 'तीन': 3, 'चार': 4, 'पांच': 5, 'पाँच': 5, 'दस': 10, 'बारह': 12, 'बीस': 20, 'पचास': 50,
};

const Map<String, int> _multipliers = {
  'sau': 100, 'hundred': 100, 'सौ': 100,
  'k': 1000, 'thousand': 1000, 'hazaar': 1000, 'hazar': 1000, 'hajar': 1000, 'हज़ार': 1000, 'हजार': 1000,
  'lakh': 100000, 'lakhs': 100000, 'lac': 100000, 'lacs': 100000, 'लाख': 100000,
  'crore': 10000000, 'crores': 10000000, 'cr': 10000000, 'करोड़': 10000000, 'करोड': 10000000,
};

/// Parses a spoken or written rupee amount into paise.
///
/// "12 hazaar" -> 1,200,000; "barah hazaar paanch sau" -> 1,250,000;
/// "₹12,000" -> 1,200,000; "1.5 lakh" -> 15,000,000; "12k" -> 1,200,000.
/// Returns null when no number is found.
int? parseAmountPaise(String raw) {
  var s = raw.toLowerCase().replaceAll(',', '').replaceAll('₹', ' ').replaceAll('/-', ' ');
  s = s.replaceAll(RegExp(r'\b(rs|inr|rupees?|rupaye|rupaiye|rupay|rupiya|रुपये|रुपए)\b\.?', unicode: true), ' ');
  final tokens = RegExp(r'\d+(?:\.\d+)?|[\p{L}\p{M}]+', unicode: true).allMatches(s).map((m) => m[0]!).toList();
  double total = 0, current = 0;
  var sawNumber = false;
  for (final t in tokens) {
    final n = double.tryParse(t) ?? _numberWords[t];
    if (n != null) {
      current += n;
      sawNumber = true;
      continue;
    }
    final mult = _multipliers[t];
    if (mult != null && sawNumber) {
      if (mult == 100) {
        current = (current == 0 ? 1 : current) * 100;
      } else {
        total += (current == 0 ? 1 : current) * mult;
        current = 0;
      }
    }
  }
  if (!sawNumber) return null;
  return ((total + current) * 100).round();
}

// ---------------------------------------------------------------------------
// Dates
// ---------------------------------------------------------------------------

const Map<String, int> _weekdays = {
  'monday': DateTime.monday, 'mon': DateTime.monday, 'somvar': DateTime.monday, 'somwar': DateTime.monday,
  'tuesday': DateTime.tuesday, 'tue': DateTime.tuesday, 'mangalvar': DateTime.tuesday, 'mangalwar': DateTime.tuesday,
  'wednesday': DateTime.wednesday, 'wed': DateTime.wednesday, 'budhvar': DateTime.wednesday,
  'budhwar': DateTime.wednesday,
  'thursday': DateTime.thursday, 'thu': DateTime.thursday, 'guruvar': DateTime.thursday, 'guruwar': DateTime.thursday,
  'brihaspativar': DateTime.thursday,
  'friday': DateTime.friday, 'fri': DateTime.friday, 'shukravar': DateTime.friday, 'shukrawar': DateTime.friday,
  'saturday': DateTime.saturday, 'sat': DateTime.saturday, 'shanivar': DateTime.saturday,
  'shaniwar': DateTime.saturday,
  'sunday': DateTime.sunday, 'sun': DateTime.sunday, 'ravivar': DateTime.sunday, 'raviwar': DateTime.sunday,
  'itvaar': DateTime.sunday, 'itwar': DateTime.sunday,
};

/// Resolves a due phrase ("kal tak", "Friday", "5 tarikh", "agle hafte",
/// "3 din mein") against the call's IST date. Returns the IST calendar date,
/// or null when the phrase is not recognised. Phrases are read as future
/// (they come from Promises), so "kal" means tomorrow.
DateTime? resolveDuePhrase(String? phrase, int callStartMs) {
  if (phrase == null) return null;
  final p = ' ${phrase.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N} ]', unicode: true), ' ')} ';
  final base = istDate(callStartMs);
  DateTime plus(int days) => DateTime.utc(base.year, base.month, base.day + days);
  bool has(String w) => p.contains(' $w ');
  // "aaj nahi, Friday": a negated phrase is not read here; the caller falls
  // back to the date the model resolved.
  if (has('nahi') || has('nahin') || has('नहीं') || has('not') || has('mat')) return null;

  if (has('day after tomorrow') || has('parso') || has('parson') || has('parsoon') || has('परसों')) return plus(2);
  if (has('tomorrow') || has('kal') || has('कल') || has('udya') || has('naalai') || has('nalai')) return plus(1);
  if (has('today') || has('aaj') || has('आज')) return plus(0);
  if (has('next week') || has('agle hafte') || has('agle week') || has('next hafte')) return plus(7);

  final inDays = RegExp(r' (?:in )?(\d{1,2}) (?:days?|din) ').firstMatch(p);
  if (inDays != null) return plus(int.parse(inDays[1]!));

  final dayOfMonth = RegExp(r' (\d{1,2})(?:st|nd|rd|th)? (?:tarikh|tareekh|tarik|tarikh ko|date) ').firstMatch(p) ??
      RegExp(r' (?:on the |the )(\d{1,2})(?:st|nd|rd|th) ').firstMatch(p);
  if (dayOfMonth != null) {
    final n = int.parse(dayOfMonth[1]!);
    if (n >= 1 && n <= 31) {
      // This month when it is still ahead, else the next month that has
      // that day ("30 tarikh" on 31 Jan is 30 March, never 2 March).
      var month = n < base.day ? base.month + 1 : base.month;
      for (var tries = 0; tries < 12; tries++, month++) {
        final d = DateTime.utc(base.year, month, n);
        if (d.day == n) return d;
      }
    }
  }

  for (final e in _weekdays.entries) {
    if (has(e.key)) {
      var delta = (e.value - base.weekday) % 7;
      if (delta == 0) delta = 7;
      return plus(delta);
    }
  }
  return null;
}
