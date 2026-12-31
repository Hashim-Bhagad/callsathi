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
  // Hindi / Hinglish, 1 to 20
  'ek': 1, 'do': 2, 'teen': 3, 'tin': 3, 'char': 4, 'chaar': 4, 'paanch': 5, 'panch': 5, 'chhe': 6, 'chhah': 6,
  'chhai': 6, 'saat': 7, 'aath': 8, 'nau': 9, 'das': 10, 'gyarah': 11, 'gyara': 11, 'barah': 12,
  'baarah': 12, 'bara': 12, 'baara': 12, 'terah': 13, 'chaudah': 14, 'pandrah': 15, 'solah': 16, 'satrah': 17,
  'atharah': 18, 'unnis': 19, 'bees': 20,
  // 21 to 99
  'ikkis': 21, 'ikkees': 21, 'bais': 22, 'baais': 22, 'baees': 22, 'teis': 23, 'chaubis': 24,
  'chaubees': 24, 'pachees': 25, 'pachchis': 25, 'pacchis': 25, 'chhabbis': 26, 'chabbis': 26, 'sattais': 27,
  'sattaees': 27, 'atthais': 28, 'athais': 28, 'untis': 29, 'unatees': 29, 'tees': 30, 'ikattis': 31,
  'iktees': 31, 'battis': 32, 'battees': 32, 'taintis': 33, 'tetis': 33, 'chautis': 34, 'chauntees': 34,
  'paintis': 35, 'pentees': 35, 'chhattis': 36, 'chattis': 36, 'saintis': 37, 'sentees': 37, 'adtis': 38,
  'artees': 38, 'untalis': 39, 'untaalees': 39, 'chalis': 40, 'chaalis': 40, 'chalees': 40, 'iktalis': 41,
  'bayalis': 42, 'tentalis': 43, 'taintalis': 43, 'chavalis': 44, 'chawalis': 44, 'paintalis': 45,
  'chhiyalis': 46, 'saintalis': 47, 'adtalis': 48, 'unchas': 49, 'pachas': 50, 'pachaas': 50, 'ikyavan': 51,
  'ikyaawan': 51, 'bavan': 52, 'baawan': 52, 'tirpan': 53, 'chauvan': 54, 'chauwan': 54, 'pachpan': 55,
  'chhappan': 56, 'chappan': 56, 'sattavan': 57, 'sattawan': 57, 'atthavan': 58, 'atthawan': 58, 'unsath': 59,
  'saath': 60, 'sath': 60, 'iksath': 61, 'basath': 62, 'tirsath': 63, 'chausath': 64, 'painsath': 65,
  'chhiyasath': 66, 'sadsath': 67, 'adsath': 68, 'unhattar': 69, 'sattar': 70, 'ikhattar': 71, 'bahattar': 72,
  'tihattar': 73, 'chauhattar': 74, 'pachattar': 75, 'pachhattar': 75, 'chhihattar': 76, 'sathattar': 77,
  'athattar': 78, 'unasi': 79, 'assi': 80, 'ikyasi': 81, 'bayasi': 82, 'tirasi': 83, 'chaurasi': 84,
  'pachasi': 85, 'chhiyasi': 86, 'sattasi': 87, 'athasi': 88, 'navasi': 89, 'nabbe': 90,
  'ikyanve': 91, 'banve': 92, 'tiranve': 93, 'chauranve': 94, 'pachanve': 95, 'chhiyanve': 96,
  'sattanve': 97, 'atthanve': 98, 'ninyanve': 99,
  // Fractions said as one word
  'dedh': 1.5, 'derh': 1.5, 'dhai': 2.5, 'adhai': 2.5, 'dhaai': 2.5,
  // English
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16, 'seventeen': 17,
  'eighteen': 18, 'nineteen': 19, 'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
  // Devanagari
  'एक': 1, 'दो': 2, 'तीन': 3, 'चार': 4, 'पांच': 5, 'पाँच': 5, 'दस': 10, 'बारह': 12, 'बीस': 20, 'पचास': 50,
  'साठ': 60, 'डेढ़': 1.5, 'डेढ': 1.5, 'ढाई': 2.5,
};

/// Words that change the next number: "saadhe teen" is 3.5, "sava do" is
/// 2.25, "paune do" is 1.75. With no number before the multiplier they
/// stand for 1: "sava sau" is 125, "paune sau" is 75.
const Map<String, double> _fractionWords = {
  'saadhe': 0.5, 'sadhe': 0.5, 'saade': 0.5, 'sade': 0.5, 'saarhe': 0.5, 'साढ़े': 0.5, 'साढे': 0.5,
  'sava': 0.25, 'sawa': 0.25, 'savaa': 0.25, 'sawaa': 0.25, 'सवा': 0.25,
  'paune': -0.25, 'pone': -0.25, 'paone': -0.25, 'पौने': -0.25,
};

/// English says 25 as two words ("twenty five"). Hindi has one word for it, so
/// "saath do" is never 62.
const Set<String> _englishTens = {'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'};
const Set<String> _englishUnits = {'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'};

/// 60, but also the everyday word for "with" ("Raju ke saath").
const Set<String> _sixtyOrWith = {'saath', 'sath'};

const Map<String, int> _multipliers = {
  'sau': 100, 'hundred': 100, 'सौ': 100,
  'k': 1000, 'thousand': 1000, 'hazaar': 1000, 'hazar': 1000, 'hajar': 1000, 'हज़ार': 1000, 'हजार': 1000,
  'lakh': 100000, 'lakhs': 100000, 'lac': 100000, 'lacs': 100000, 'लाख': 100000,
  'crore': 10000000, 'crores': 10000000, 'cr': 10000000, 'करोड़': 10000000, 'करोड': 10000000,
};

/// Devanagari digits (०-९) as ASCII.
String asciiDigits(String s) => s.replaceAllMapped(RegExp('[\u0966-\u096F]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0966}');

/// Parses a spoken or written rupee amount into paise.
///
/// "12 hazaar" -> 1,200,000; "barah hazaar paanch sau" -> 1,250,000;
/// "₹12,000" -> 1,200,000; "1.5 lakh" -> 15,000,000; "12k" -> 1,200,000;
/// "saadhe teen hazaar" -> 350,000; "ek lakh saath hazaar" -> 16,000,000.
///
/// Returns null when no number is found, and when the words do not read as
/// one amount: an unknown word between a number and its multiplier ("ek
/// lakh kuch hazaar"), or two numbers that do not combine ("das bees
/// hazaar"). "saath" after an unknown word means "with" ("Raju ke saath"), not
/// 60. The caller then uses the model's value, never a wrong partial
/// reading.
int? parseAmountPaise(String raw) {
  var s = asciiDigits(raw).toLowerCase().replaceAll(',', '').replaceAll('₹', ' ').replaceAll('/-', ' ');
  s = s.replaceAll(RegExp(r'\b(rs|inr|rupees?|rupaye|rupaiye|rupay|rupiya|रुपये|रुपए)\b\.?', unicode: true), ' ');
  final tokens = RegExp(r'\d+(?:\.\d+)?|[\p{L}\p{M}]+', unicode: true).allMatches(s).map((m) => m[0]!).toList();
  double total = 0, current = 0;
  var sawNumber = false;
  // A fraction word waiting for its number.
  double? fraction;
  // An unknown word came after the last number.
  var gap = false;
  // Whether "sau" came after the last number.
  var afterHundred = false;
  // Largest-to-smallest check across multipliers above 100 ("12 hazaar 5000"
  // is two separate amounts, not 17,000).
  int? lastMult;
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final before = i == 0 ? null : tokens[i - 1];
    final f = _fractionWords[t];
    if (f != null) {
      if (fraction != null || gap) return null;
      fraction = f;
      continue;
    }
    final isWith = _sixtyOrWith.contains(t) && before != null && !_isAmountWord(before);
    var n = isWith ? null : double.tryParse(t) ?? _numberWords[t];
    if (n != null) {
      if (gap || !n.isFinite) return null;
      if (fraction != null) {
        n += fraction;
        fraction = null;
      }
      if (current != 0) {
        // "teen sau pachas" (350) and "twenty five" (25) combine; any other
        // pair of numbers ("das bees") is a range or a mishearing.
        final tensThenUnit = _englishTens.contains(before) && _englishUnits.contains(t);
        if (!(afterHundred && n < 100) && !tensThenUnit) return null;
      }
      current += n;
      afterHundred = false;
      sawNumber = true;
      continue;
    }
    final mult = _multipliers[t];
    if (mult != null) {
      if (gap) return null;
      if (current == 0) {
        if (fraction != null) {
          current = 1 + fraction;
          fraction = null;
          sawNumber = true;
        } else if (sawNumber) {
          // "lakh hazaar": a multiplier with no number of its own.
          return null;
        } else {
          continue;
        }
      }
      if (mult == 100) {
        current *= 100;
        afterHundred = true;
      } else {
        final group = current * mult;
        if (lastMult != null && group >= lastMult) return null;
        total += group;
        lastMult = mult;
        current = 0;
        afterHundred = false;
      }
      continue;
    }
    // A connector can separate whole groups ("do hazaar aur paanch sau").
    if ((t == 'aur' || t == 'and') && (current == 0 || afterHundred) && fraction == null) continue;
    if (sawNumber || fraction != null) gap = true;
  }
  if (lastMult != null && current >= lastMult) return null;
  final paise = (total + current) * 100;
  if (!sawNumber || fraction != null || !paise.isFinite) return null;
  return paise.round();
}

final _plainDigits = RegExp(r'^\d+(?:\.\d+)?$');
final _numberScanToken = RegExp(r'\d+(?:\.\d+)?|[\p{L}\p{M}]+|[^\s\p{L}\p{M}\d]+', unicode: true);

/// Hindi number words (and "one") that double as ordinary English words in an
/// English recap line ("will do", "paint tin", "one-time"). Still read when
/// paired with a multiplier or another number word ("do hazaar", "twenty one").
const Set<String> _ambiguousStandalone = {'do', 'tin', 'teen', 'char', 'bees', 'tees', 'one'};

String _normNumber(String n) {
  var s = n.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s;
}

String _paiseToNumber(int paise) {
  final whole = paise ~/ 100;
  final rem = paise.remainder(100).abs();
  if (rem == 0) return '$whole';
  return '$whole.${rem.toString().padLeft(2, '0').replaceFirst(RegExp(r'0+$'), '')}';
}

/// Every number in [raw], parsed through [parseAmountPaise] so spoken words,
/// multipliers ("12 hazaar", "12k", "1.5 lakh"), Devanagari digits and commas
/// share one form ("12,000" == "12 hazaar" == "12000"). Plain standalone digit
/// tokens keep full precision without rounding through paise. With
/// [skipAmbiguousStandalone], single-word English/Hindi collisions such as
/// "do" or "tin" are skipped unless paired with another number word.
Set<String> extractNumbers(String raw, {bool skipAmbiguousStandalone = false}) {
  final s = asciiDigits(raw)
      .toLowerCase()
      .replaceAllMapped(RegExp(r'(\d),(?=\d)'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'(?<=[a-z])-(?=[a-z])'), (_) => ' ');
  final tokens = [for (final m in _numberScanToken.allMatches(s)) m[0]!];
  final out = <String>{};
  final span = <String>[];
  void flush() {
    if (span.isEmpty) return;
    _emitNumberSpan(span, out, skipAmbiguous: skipAmbiguousStandalone);
    span.clear();
  }

  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (span.isEmpty && (t == 'aur' || t == 'and')) continue;
    final isWith = _sixtyOrWith.contains(t) && i > 0 && span.isEmpty;
    if (!isWith && _isAmountWord(t)) {
      span.add(t);
    } else {
      flush();
    }
  }
  flush();
  return out;
}

void _emitNumberSpan(List<String> rawSpan, Set<String> out, {required bool skipAmbiguous}) {
  var start = 0;
  var end = rawSpan.length;
  while (start < end && (rawSpan[start] == 'aur' || rawSpan[start] == 'and')) {
    start++;
  }
  while (end > start && (rawSpan[end - 1] == 'aur' || rawSpan[end - 1] == 'and')) {
    end--;
  }
  while (start < end && _multipliers.containsKey(rawSpan[start])) {
    start++;
  }
  if (start >= end) return;
  final span = rawSpan.sublist(start, end);
  if (span.length == 1) {
    final t = span.single;
    if (_plainDigits.hasMatch(t)) {
      out.add(_normNumber(t));
      return;
    }
    if (skipAmbiguous && _ambiguousStandalone.contains(t)) return;
    final p = parseAmountPaise(t);
    if (p != null) out.add(_paiseToNumber(p));
    return;
  }
  final whole = parseAmountPaise(span.join(' '));
  if (whole != null) {
    out.add(_paiseToNumber(whole));
    return;
  }
  if (span.contains('aur') || span.contains('and')) {
    var partStart = 0;
    for (var i = 0; i <= span.length; i++) {
      if (i == span.length || span[i] == 'aur' || span[i] == 'and') {
        if (i > partStart) _emitNumberSpan(span.sublist(partStart, i), out, skipAmbiguous: skipAmbiguous);
        partStart = i + 1;
      }
    }
    return;
  }
  const maxPhrase = 10;
  var i = 0;
  while (i < span.length) {
    final limit = i == 0 ? span.length - 1 : span.length;
    final top = i + maxPhrase < limit ? i + maxPhrase : limit;
    var matched = false;
    for (var j = top; j > i + 1; j--) {
      final slice = span.sublist(i, j);
      if (parseAmountPaise(slice.join(' ')) != null) {
        _emitNumberSpan(slice, out, skipAmbiguous: skipAmbiguous);
        i = j;
        matched = true;
        break;
      }
    }
    if (!matched) {
      _emitNumberSpan([span[i]], out, skipAmbiguous: skipAmbiguous);
      i++;
    }
  }
}

bool _isAmountWord(String t) =>
    double.tryParse(t) != null ||
    _numberWords.containsKey(t) ||
    _fractionWords.containsKey(t) ||
    _multipliers.containsKey(t) ||
    t == 'aur' ||
    t == 'and';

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
  'सोमवार': DateTime.monday, 'मंगलवार': DateTime.tuesday, 'बुधवार': DateTime.wednesday, 'गुरुवार': DateTime.thursday,
  'शुक्रवार': DateTime.friday, 'शनिवार': DateTime.saturday, 'रविवार': DateTime.sunday, 'इतवार': DateTime.sunday,
};

/// English month names and their short forms, lower case.
const Map<String, int> monthNumbers = {
  'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3, 'apr': 4, 'april': 4, 'may': 5,
  'jun': 6, 'june': 6, 'jul': 7, 'july': 7, 'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9,
  'oct': 10, 'october': 10, 'nov': 11, 'november': 11, 'dec': 12, 'december': 12,
};

const _dayWords = {
  'today', 'tomorrow', 'tonight', 'aaj', 'kal', 'parso', 'parson', 'parsoon', 'week', 'month', 'hafte', 'hafta', 'mahine', 'mahina', //
  'tarikh', 'tareekh', 'tarik', 'date', 'day', 'days', 'din', 'baje', 'subah', 'shaam', 'sham', 'raat', 'dopahar', 'morning', 'evening', //
  'january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december', //
  'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec', //
  'आज', 'कल', 'परसों', 'हफ्ते', 'महीने', 'तारीख', 'दिन', 'बजे', 'सुबह', 'शाम', 'रात', //
};

/// Whether this one word can be part of an amount ("lakh", "paanch") or of a
/// date ("kal", "Friday", "June").
bool isAmountWord(String word) => _isAmountWord(word.toLowerCase());
bool isDayWord(String word) => _dayWords.contains(word.toLowerCase()) || _weekdays.containsKey(word.toLowerCase());

final _monthAlt = monthNumbers.keys.join('|');
final _dayNumber = RegExp(r'\d(?:st|nd|rd|th)\b|\b(?:tarikh|tareekh|tarik|date)\b', caseSensitive: false);
final _month = RegExp('\\b(?:$_monthAlt)\\b', caseSensitive: false);

/// A month said right before the day number ("March ki 5 tarikh").
final _monthBefore = '(?:($_monthAlt) +(?:(?:ki|ke|ka|mein) +)?)?';

/// A month said right after it. In "the 5th may be late" "may" is not the
/// month.
final _monthAfter = '(?:(?: +of +| +(?!may +(?!ko |tak |\\d)\\S))($_monthAlt)(?= ))?';

final _dayOfMonth = RegExp(' $_monthBefore(\\d{1,2})(?:st|nd|rd|th)? (?:tarikh|tareekh|tarik|date)(?= )$_monthAfter');
final _theDayOfMonth = RegExp(' $_monthBefore(?:on the |the )(\\d{1,2})(?:st|nd|rd|th)(?= )$_monthAfter');

/// Resolves a due phrase ("kal tak", "Friday", "5 tarikh", "the 5th of
/// March", "agle hafte", "agle hafte Friday", "3 din mein") against the
/// call's IST date. Returns the IST calendar date, or null when the phrase
/// is not recognised. Phrases are read as future (they come from Promises),
/// so "kal" means tomorrow.
DateTime? resolveDuePhrase(String? phrase, int callStartMs) {
  if (phrase == null) return null;
  final p = ' ${asciiDigits(phrase).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N} ]', unicode: true), ' ')} ';
  final base = istDate(callStartMs);
  DateTime plus(int days) => DateTime.utc(base.year, base.month, base.day + days);
  bool has(String w) => p.contains(' $w ');
  // "aaj nahi, Friday": a negated phrase is not read here; the caller falls
  // back to the date the model resolved.
  if (has('nahi') || has('nahin') || has('नहीं') || has('not') || has('mat')) return null;

  if (has('day after tomorrow') || has('parso') || has('parson') || has('parsoon') || has('परसों')) return plus(2);
  if (has('tomorrow') || has('kal') || has('कल') || has('udya') || has('naalai') || has('nalai')) return plus(1);
  if (has('today') || has('aaj') || has('आज')) return plus(0);
  if (has('next week') || has('agle hafte') || has('agle week') || has('next hafte') || has('अगले हफ्ते')) {
    // "sun, agle hafte": listen, not Sunday.
    final weekday = _weekdays.entries.where((e) => e.key != 'sun' && has(e.key)).firstOrNull?.value;
    return plus(weekday == null ? 7 : 7 - base.weekday + weekday);
  }

  final inDays = RegExp(r' (?:in )?(\d{1,2}) (?:days?|din) ').firstMatch(p);
  if (inDays != null) return plus(int.parse(inDays[1]!));

  final dayOfMonth = _dayOfMonth.firstMatch(p) ?? _theDayOfMonth.firstMatch(p);
  if (dayOfMonth != null) {
    final n = int.parse(dayOfMonth[2]!);
    final named = monthNumbers[dayOfMonth[1] ?? dayOfMonth[3]];
    if (n >= 1 && n <= 31) {
      // This month, or the one named, when it is still ahead, else the next
      // month (or year) that has that day ("30 tarikh" on 31 Jan is 30
      // March, never 2 March).
      final step = named == null ? 1 : 12;
      var month = named ?? base.month;
      if (DateTime.utc(base.year, month, n).isBefore(base)) month += step;
      for (var tries = 0; tries < 12; tries++, month += step) {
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

/// Prefer the spoken day, then the model's resolved date. A day number with
/// a month in the phrase goes the other way, unless the model's date has
/// passed: [resolveDuePhrase] does not read "5 tarikh ko March mein" or "the
/// 5th of March 2028" in full. A clear time on its own means the next
/// occurrence of that time after the Call began.
int? resolveDueAtMs(String? phrase, String? modelDate, int callStartMs) {
  final spoken = resolveDuePhrase(phrase, callStartMs);
  final model = parseIsoDate(modelDate);
  final modelFirst = phrase != null &&
      _dayNumber.hasMatch(phrase) &&
      _month.hasMatch(phrase) &&
      model != null &&
      !model.isBefore(istDate(callStartMs));
  final day = modelFirst ? model : spoken ?? model;
  final minutes = dueTimeOfDayMinutes(phrase);
  if (minutes == null) return day == null ? null : endOfIstDayMs(day);
  if (day != null) return istDayTimeMs(day, minutes);
  final today = istDayTimeMs(istDate(callStartMs), minutes);
  return today < callStartMs ? today + Duration.millisecondsPerDay : today;
}

/// The time of day a due phrase says, as minutes after midnight IST, or
/// null when it says none clearly.
///
/// "12 baje" is noon. "subah 9 baje" is 09:00, "dopahar 2 baje" 14:00,
/// "shaam 7 baje" 19:00, "raat 9 baje" 21:00, "5 pm" 17:00, and "saadhe 5
/// baje shaam" 17:30. A bare hour other than 12 ("5 baje") could be
/// morning or evening, so it gives null, and so do "raat 12 baje" (the end
/// of the day, already the default), a night hour after midnight, and a
/// negated phrase.
int? dueTimeOfDayMinutes(String? phrase) {
  if (phrase == null) return null;
  final p = ' ${asciiDigits(phrase).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}: ]', unicode: true), ' ')} ';
  bool has(String w) => p.contains(' $w ');
  if (has('nahi') || has('nahin') || has('नहीं') || has('not') || has('mat')) return null;
  // An hour in digits may touch its unit ("5pm"); a word needs a space
  // ("shaam" is not "sha" + "am").
  final times = RegExp(
    r' (?:(saadhe|sadhe|saade|sava|sawa|paune) )?(?:(\d{1,2})(?::(\d{2}))? ?|([a-z]+) )(baje|bje|bajey|baj|o clock|oclock|am|pm|a m|p m)(?= )',
  ).allMatches(p).where((m) => m[2] != null || _numberWords.containsKey(m[4]));
  final m = times.singleOrNull;
  if (m == null) return null;
  final hour = m[2] != null ? int.parse(m[2]!) : _numberWords[m[4]!]!;
  if (hour < 1 || hour > 12 || hour != hour.truncate()) return null;
  var minute = m[3] == null ? 0 : int.parse(m[3]!);
  if (minute > 59) return null;
  if (m[1] != null && m[3] != null) return null; // "saadhe 5:30" is not a time
  var h = hour.toInt();
  if (m[1] != null) minute += (_fractionWords[m[1]]! * 60).round();
  final unit = m[5]!;
  final pm = unit == 'pm' || unit == 'p m';
  final am = unit == 'am' || unit == 'a m';
  final morning = has('subah') || has('subha') || has('savere') || has('sawere') || has('morning');
  final afternoon = has('dopahar') || has('dopehar') || has('dupahar') || has('dopaher') || has('afternoon');
  final evening = has('shaam') || has('sham') || has('evening');
  final night = has('raat') || has('rat') || has('night');
  if ([morning, afternoon, evening, night].where((b) => b).length > 1 && !(am || pm)) return null;
  if (am) {
    if (h == 12) h = 0;
  } else if (pm) {
    if (h != 12) h += 12;
  } else if (evening) {
    if (h < 4 || h == 12) return null;
    h += 12;
  } else if (afternoon) {
    if (h > 6 && h != 12) return null;
    if (h != 12) h += 12;
  } else if (night) {
    if (h == 12 || h < 7) return null;
    h += 12;
  } else if (morning) {
    if (h == 12) return null;
  } else if (h != 12) {
    return null;
  }
  final total = h * 60 + minute;
  return total >= 0 && total < 24 * 60 ? total : null;
}

/// Unix ms of [minutes] after midnight IST on [date] (an IST calendar date).
int istDayTimeMs(DateTime date, int minutes) =>
    DateTime.utc(date.year, date.month, date.day).add(Duration(minutes: minutes)).subtract(istOffset).millisecondsSinceEpoch;
