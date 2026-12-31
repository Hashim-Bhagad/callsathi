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

/// True for a due time stored as the end of an IST calendar day
/// (23:59:59.999 IST, from [endOfIstDayMs]): no clock time was said.
bool isDateOnlyIst(int ms) {
  final w = istWallClock(ms);
  return w.hour == 23 && w.minute == 59 && w.second == 59 && w.millisecond == 999;
}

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

/// "2026-12-03": the IST calendar date of [ms]. A due day is India's,
/// whatever zone the phone is set to.
String istIsoDate(int ms) => isoDate(istDate(ms));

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
  'chhai': 6, 'saat': 7, 'aath': 8, 'nau': 9, 'das': 10, 'dus': 10, 'gyarah': 11, 'gyara': 11, 'barah': 12,
  'baarah': 12, 'bara': 12, 'baara': 12, 'terah': 13, 'chaudah': 14, 'chauda': 14, 'pandrah': 15, 'pandra': 15,
  'solah': 16, 'sola': 16, 'satrah': 17, 'satra': 17, 'atharah': 18, 'attharah': 18, 'unnis': 19, 'unnees': 19,
  'bees': 20,
  // 21 to 99
  'ikkis': 21, 'ikkees': 21, 'bais': 22, 'baais': 22, 'baees': 22, 'teis': 23, 'chaubis': 24, 'chaubees': 24,
  'pachees': 25, 'pachis': 25, 'pachchis': 25, 'pacchis': 25, 'pachchees': 25, 'chhabbis': 26, 'chabbis': 26,
  'chhabees': 26, 'sattais': 27, 'sattaees': 27, 'satais': 27, 'atthais': 28, 'athais': 28, 'untis': 29, 'untees': 29,
  'unatees': 29, 'tees': 30, 'ikattis': 31, 'iktees': 31, 'ikatees': 31, 'battis': 32, 'battees': 32, 'taintis': 33,
  'taintees': 33, 'tetis': 33, 'chautis': 34, 'chauntees': 34, 'paintis': 35, 'paintees': 35, 'pentees': 35,
  'chhattis': 36, 'chhattees': 36, 'chattis': 36, 'saintis': 37, 'saintees': 37, 'sentees': 37, 'adtis': 38,
  'adtees': 38, 'artees': 38, 'untalis': 39, 'untalees': 39, 'untaalees': 39, 'chalis': 40, 'chaalis': 40,
  'chalees': 40, 'iktalis': 41, 'iktalees': 41, 'bayalis': 42, 'bayalees': 42, 'tentalis': 43, 'taintalis': 43,
  'taintalees': 43, 'chavalis': 44, 'chawalis': 44, 'chawalees': 44, 'paintalis': 45, 'paintalees': 45,
  'chhiyalis': 46, 'chhiyalees': 46, 'saintalis': 47, 'saintalees': 47, 'adtalis': 48, 'adtalees': 48, 'unchas': 49,
  'unchaas': 49, 'pachas': 50, 'pachaas': 50, 'ikyavan': 51, 'ikyawan': 51, 'ikyaawan': 51, 'bavan': 52, 'bawan': 52,
  'baawan': 52, 'tirpan': 53, 'trepan': 53, 'chauvan': 54, 'chauwan': 54, 'pachpan': 55, 'chhappan': 56,
  'chappan': 56, 'sattavan': 57, 'sattawan': 57, 'satavan': 57, 'atthavan': 58, 'atthawan': 58, 'athavan': 58,
  'unsath': 59, 'unsaath': 59, 'saath': 60, 'sath': 60, 'iksath': 61, 'iksaath': 61, 'basath': 62, 'basaath': 62,
  'tirsath': 63, 'chausath': 64, 'chausaath': 64, 'painsath': 65, 'painsaath': 65, 'chhiyasath': 66, 'sadsath': 67,
  'sarsath': 67, 'adsath': 68, 'arsath': 68, 'unhattar': 69, 'unhatar': 69, 'sattar': 70, 'satar': 70, 'ikhattar': 71,
  'bahattar': 72, 'tihattar': 73, 'chauhattar': 74, 'pachattar': 75, 'pachhattar': 75, 'pachatar': 75, 'chhihattar': 76,
  'sathattar': 77, 'athattar': 78, 'atthattar': 78, 'unasi': 79, 'unnasi': 79, 'assi': 80, 'assee': 80, 'ikyasi': 81,
  'ikyaasi': 81, 'bayasi': 82, 'bayaasi': 82, 'tirasi': 83, 'chaurasi': 84, 'chauraasi': 84, 'pachasi': 85,
  'pachaasi': 85, 'chhiyasi': 86, 'sattasi': 87, 'sattaasi': 87, 'athasi': 88, 'atthasi': 88, 'navasi': 89,
  'nawasi': 89, 'nabbe': 90, 'nabbey': 90, 'ikyanve': 91, 'ikyanbe': 91, 'banve': 92, 'banbe': 92, 'tiranve': 93,
  'tiranbe': 93, 'chauranve': 94, 'chauranbe': 94, 'pachanve': 95, 'pachanbe': 95, 'chhiyanve': 96, 'chhiyanbe': 96,
  'sattanve': 97, 'sattanbe': 97, 'atthanve': 98, 'atthanbe': 98, 'ninyanve': 99, 'ninyanbe': 99, 'ninnanve': 99,
  'ninnanbe': 99,
  // Fractions said as one word
  'dedh': 1.5, 'derh': 1.5, 'dhedh': 1.5, 'dhai': 2.5, 'adhai': 2.5, 'dhaai': 2.5,
  // English
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16, 'seventeen': 17,
  'eighteen': 18, 'nineteen': 19, 'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
  // Devanagari, 1 to 99 (normalised: chandrabindu as anusvara, nukta off)
  'एक': 1, 'दो': 2, 'तीन': 3, 'चार': 4, 'पांच': 5, 'छह': 6, 'छः': 6, 'सात': 7, 'आठ': 8, 'नौ': 9,
  'दस': 10, 'ग्यारह': 11, 'ग्यारा': 11, 'बारह': 12, 'बारा': 12, 'तेरह': 13, 'चौदह': 14, 'चौदा': 14, 'पंद्रह': 15,
  'पन्द्रह': 15, 'पंदरा': 15, 'सोलह': 16, 'सोला': 16, 'सत्रह': 17, 'सतरा': 17, 'अठारह': 18, 'अट्ठारह': 18,
  'अठारा': 18, 'उन्नीस': 19, 'उनीस': 19, 'बीस': 20, 'इक्कीस': 21, 'इकीस': 21, 'बाईस': 22, 'बाइस': 22, 'तेईस': 23,
  'तेइस': 23, 'चौबीस': 24, 'चौबिस': 24, 'पच्चीस': 25, 'पचीस': 25, 'पच्चिस': 25, 'छब्बीस': 26, 'छबीस': 26,
  'छब्बिस': 26, 'सत्ताईस': 27, 'सत्ताइस': 27, 'सताईस': 27, 'सताइस': 27, 'अट्ठाईस': 28, 'अट्ठाइस': 28,
  'अठाईस': 28, 'अठाइस': 28, 'उनतीस': 29, 'उन्तीस': 29, 'तीस': 30, 'इकतीस': 31, 'इकत्तीस': 31, 'इक्तीस': 31,
  'एकतीस': 31, 'बत्तीस': 32, 'बतीस': 32, 'तैंतीस': 33, 'तैतीस': 33, 'तेतीस': 33, 'चौंतीस': 34, 'चौतिस': 34,
  'पैंतीस': 35, 'पैतीस': 35, 'पेंतीस': 35, 'छत्तीस': 36, 'छतीस': 36, 'सैंतीस': 37, 'सैतीस': 37, 'सेंतीस': 37,
  'अडतीस': 38, 'अडतिस': 38, 'अरतीस': 38, 'उनतालीस': 39, 'उन्तालीस': 39, 'उनचालीस': 39, 'उनचालिस': 39,
  'चालीस': 40, 'चालिस': 40, 'इकतालीस': 41, 'एकतालीस': 41, 'इकतालिस': 41, 'बयालीस': 42, 'ब्यालीस': 42,
  'बयालिस': 42, 'तैंतालीस': 43, 'तैतालीस': 43, 'तेतालीस': 43, 'तैंतालिस': 43, 'चौवालीस': 44, 'चवालीस': 44,
  'चौआलीस': 44, 'चवालिस': 44, 'पैंतालीस': 45, 'पैतालीस': 45, 'पेंतालीस': 45, 'पैंतालिस': 45, 'छियालीस': 46,
  'छयालीस': 46, 'छियालिस': 46, 'सैंतालीस': 47, 'सैतालीस': 47, 'सेंतालीस': 47, 'सैंतालिस': 47, 'अडतालीस': 48,
  'अडतालिस': 48, 'अरतालीस': 48, 'उनचास': 49, 'उन्चास': 49, 'पचास': 50, 'इक्यावन': 51, 'इक्याबन': 51,
  'एक्यावन': 51, 'इकावन': 51, 'बावन': 52, 'बाबन': 52, 'तिरपन': 53, 'तिरेपन': 53, 'त्रेपन': 53, 'चौवन': 54,
  'चौबन': 54, 'चव्वन': 54, 'पचपन': 55, 'पच्चपन': 55, 'छप्पन': 56, 'छपन': 56, 'सत्तावन': 57, 'सत्ताबन': 57,
  'सतावन': 57, 'सताबन': 57, 'अट्ठावन': 58, 'अट्ठाबन': 58, 'अठावन': 58, 'अठाबन': 58, 'उनसठ': 59, 'उन्सठ': 59,
  'उनसाठ': 59, 'साठ': 60, 'इकसठ': 61, 'एकसठ': 61, 'इकसाठ': 61, 'बासठ': 62, 'बासाठ': 62, 'तिरसठ': 63,
  'तिरेसठ': 63, 'त्रेसठ': 63, 'चौंसठ': 64, 'चौसठ': 64, 'पैंसठ': 65, 'पैसठ': 65, 'पेंसठ': 65, 'छियासठ': 66,
  'छयासठ': 66, 'सडसठ': 67, 'सरसठ': 67, 'सडसाठ': 67, 'अडसठ': 68, 'अरसठ': 68, 'अडसाठ': 68, 'उनहत्तर': 69,
  'उनहतर': 69, 'उन्हत्तर': 69, 'सत्तर': 70, 'सतर': 70, 'इकहत्तर': 71, 'एकहत्तर': 71, 'इकहतर': 71, 'बहत्तर': 72,
  'बहतर': 72, 'तिहत्तर': 73, 'तिहतर': 73, 'चौहत्तर': 74, 'चौहतर': 74, 'पचहत्तर': 75, 'पचत्तर': 75, 'पछत्तर': 75,
  'पचहतर': 75, 'छिहत्तर': 76, 'छियत्तर': 76, 'छिहतर': 76, 'सतहत्तर': 77, 'सतत्तर': 77, 'सत्तहत्तर': 77,
  'सतहतर': 77, 'अठहत्तर': 78, 'अठत्तर': 78, 'अट्ठहत्तर': 78, 'अठहतर': 78, 'उनासी': 79, 'उन्नासी': 79,
  'उन्यासी': 79, 'अस्सी': 80, 'असी': 80, 'इक्यासी': 81, 'एक्यासी': 81, 'इकासी': 81, 'बयासी': 82, 'ब्यासी': 82,
  'तिरासी': 83, 'त्रियासी': 83, 'चौरासी': 84, 'पचासी': 85, 'पिचासी': 85, 'पच्यासी': 85, 'छियासी': 86, 'छयासी': 86,
  'सत्तासी': 87, 'सतासी': 87, 'अट्ठासी': 88, 'अठासी': 88, 'नवासी': 89, 'नवासि': 89, 'नब्बे': 90, 'नबे': 90,
  'नव्वे': 90, 'इक्यानवे': 91, 'इक्यानबे': 91, 'एक्यानवे': 91, 'एक्यानबे': 91, 'इकानवे': 91, 'इकानबे': 91,
  'बानवे': 92, 'बानबे': 92, 'ब्यानवे': 92, 'ब्यानबे': 92, 'तिरानवे': 93, 'तिरानबे': 93, 'चौरानवे': 94,
  'चौरानबे': 94, 'पचानवे': 95, 'पचानबे': 95, 'पच्चानवे': 95, 'पच्चानबे': 95, 'पंचानवे': 95, 'पंचानबे': 95,
  'छियानवे': 96, 'छियानबे': 96, 'छयानवे': 96, 'छयानबे': 96, 'सत्तानवे': 97, 'सत्तानबे': 97, 'सतानवे': 97,
  'सतानबे': 97, 'अट्ठानवे': 98, 'अट्ठानबे': 98, 'अठानवे': 98, 'अठानबे': 98, 'निन्यानवे': 99, 'निन्यानबे': 99,
  'निनानवे': 99, 'निनानबे': 99, 'निन्यान्नवे': 99, 'निन्यान्नबे': 99,
  'डेढ': 1.5, 'ढाई': 2.5, 'अढाई': 2.5,
};

/// Words that change the next number: "saadhe teen" is 3.5, "sava do" is
/// 2.25, "paune do" is 1.75. With no number before the multiplier they
/// stand for 1: "sava sau" is 125, "paune sau" is 75.
const Map<String, double> _fractionWords = {
  'saadhe': 0.5, 'sadhe': 0.5, 'saade': 0.5, 'sade': 0.5, 'saarhe': 0.5, 'साढे': 0.5,
  'sava': 0.25, 'sawa': 0.25, 'savaa': 0.25, 'sawaa': 0.25, 'सवा': 0.25,
  'paune': -0.25, 'pone': -0.25, 'paone': -0.25, 'पौने': -0.25,
};

/// English says 25 as two words ("twenty five"). Hindi has one word for it, so
/// "saath do" is never 62.
const Set<String> _englishTens = {'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'};
const Set<String> _englishUnits = {'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'};

/// 6, but also "is" in Gujarati and Rajasthani and "of" in Marathi: a number
/// only before a multiplier.
const Set<String> _sixOrIs = {'che', 'छे', 'छै'};

/// Marathi numbers the table does not have. An amount with one of them is not
/// read at all, never without it.
final _unreadNumber = RegExp(
  r'^(?:शंभर|दोन|पाच|सहा|दहा|पंधरा|वीस|पंचवीस|चाळीस|पन्नास|ऐंशी|नव्वद|साडे|अडीच|दीड|\p{L}[\p{L}\p{M}]*शे|shambhar|pannas|pannaas|\w{2,}she)$',
  unicode: true,
);

/// "paanch hazaar das din": the ten is days, not rupees.
final _timeUnit = RegExp(
  r'^(?:din|dino|days?|tarikh|tareekh|baje|bajkar|mahin\w*|months?|haft\w*|weeks?|ghant\w*|hours?|minutes?|saal|years?|percent|pratishat'
  r'|दिन|दिनों|दिवस|दिवसात|तारीख|तारखेला|बजे|महीने|महीना|महिने|हफ्ते|घंटे|मिनट|साल|प्रतिशत|परसेंट)$',
  unicode: true,
);

/// Words that can end a phrase after a finished amount. Any other last word
/// right after "sau" or "hazaar" can be a number that was not read.
final _afterAmount = RegExp(
  r'^(?:tak|takriban|ka|ke|ki|ko|se|me|mein|main|par|pe|hai|hain|h|hi|bhi|tha|thi|the|hoga|honge|to|toh|na|ji|bhai|sir|only|max|final|total|advance|cash|online'
  r'|per|each|for|in|at|on|by|is|was|as|a|of|from|plus|extra|approx|gst|baaki|baki|balance|deposit|token|rent|kiraya|udhaar|wala|wale|wali|vala|vale'
  r'|de|dena|dene|denge|dega|dunga|doonga|diya|diye|bhej\w*|chahiye|lagega|lagenge|kam|zyada|jyada|che|kg|kilo|box|bag|bori|piece|foot|sqft|mahina|month|monthly'
  r'|तक|का|के|की|को|से|में|पर|है|हैं|ही|भी|था|थे|थी|होगा|तो|ना|जी|भाई|कुल|एडवांस|बाकी|दे|देना|देंगे|दूंगा|दिया|दिए|भेज|भेजो|चाहिए|लगेगा|लगेंगे|कम|ज्यादा|वाला|वाले|किलो|महीना|छे|छै)$',
  unicode: true,
);

/// 60, but also the everyday word for "with" ("Raju ke saath").
const Set<String> _sixtyOrWith = {'saath', 'sath'};

const Map<String, int> _multipliers = {
  'sau': 100, 'hundred': 100, 'सौ': 100,
  'k': 1000, 'thousand': 1000, 'hazaar': 1000, 'hazar': 1000, 'hajar': 1000, 'हजार': 1000,
  'lakh': 100000, 'lakhs': 100000, 'lac': 100000, 'lacs': 100000, 'लाख': 100000,
  'crore': 10000000, 'crores': 10000000, 'cr': 10000000, 'करोड': 10000000,
};

/// U+0958 to U+095F: the letters with their nukta built in, without it.
const _nuktaBase = 'कखगजडढफय';

String _normWord(String w) => w
    .toLowerCase()
    .replaceAll('\u093C', '')
    .replaceAllMapped(RegExp('[\u0958-\u095F]'), (m) => _nuktaBase[m[0]!.codeUnitAt(0) - 0x0958])
    .replaceAll('\u0901', '\u0902');

/// Devanagari digits (०-९) as ASCII.
String asciiDigits(String s) => s.replaceAllMapped(RegExp('[\u0966-\u096F]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0966}');

const _foreignMoney =
    r'(?:[$€£¥]|(?<![\p{L}\p{M}])(?:usd|eur|gbp|aed|dollars?|euros?|pounds?|dirhams?|riyals?|dinars?|डॉलर|डालर|यूरो|पाउंड|दिरहम|டாலர்)(?![\p{L}\p{M}]))';

/// A sign or word for money that is not rupees.
final foreignMoney = RegExp(_foreignMoney, caseSensitive: false, unicode: true);
final _foreignBefore = RegExp('$_foreignMoney\\s*\$', caseSensitive: false, unicode: true);
final _foreignAfter = RegExp('^\\s*(?:(?:us|american|canadian|australian|singapore)\\s+)?$_foreignMoney', caseSensitive: false, unicode: true);

/// Whether [amount], words copied from [text], is not in rupees. The sign or
/// the word can stand just outside the copied words ("500" of "500 dollars").
bool isForeignAmount(String amount, String text) {
  if (foreignMoney.hasMatch(amount)) return true;
  final at = text.toLowerCase().indexOf(amount.toLowerCase());
  return at >= 0 && (_foreignBefore.hasMatch(text.substring(0, at)) || _foreignAfter.hasMatch(text.substring(at + amount.length)));
}

/// Parses a spoken or written rupee amount into paise.
///
/// "12 hazaar" -> 1,200,000; "barah hazaar paanch sau" -> 1,250,000;
/// "₹12,000" -> 1,200,000; "1.5 lakh" -> 15,000,000; "12k" -> 1,200,000;
/// "saadhe teen hazaar" -> 350,000; "ek lakh saath hazaar" -> 16,000,000.
///
/// Returns null when no number is found, and when the words do not read as
/// one amount: an unknown word between a number and its multiplier ("ek
/// lakh kuch hazaar") or where a number can be ("aath sau pannas"), a
/// multiplier with no number before it ("a thousand five hundred"), two
/// numbers that do not combine ("das bees hazaar", "paanch sau chhe sau"), or
/// words with two readings ("ek lakh pachas", "paanch hazaar do": give).
/// "saath" after an unknown word means "with" ("Raju ke saath"), not 60. The
/// caller then uses the model's value, never a wrong partial reading.
int? parseAmountPaise(String raw) {
  var s = _normWord(asciiDigits(raw))
      .replaceAll(RegExp(r'(?<=\d),(?=\d{2,3}(?!\d))'), '')
      .replaceAll('/-', ' ₹ ');
  s = s.replaceAll(RegExp(r'(?<![\p{L}\p{M}])(rs|inr|rupees?|rupaye|rupaiye|rupay|rupiya|रुपये|रुपए|रुपया|रुपयों|ரூபாய்)(?![\p{L}\p{M}])\.?', unicode: true), ' ₹ ');
  // The rupee sign stays: it tells where the amount ends.
  final tokens = RegExp(r'\d+(?:\.\d+)?|[\p{L}\p{M}]+|₹', unicode: true).allMatches(s).map((m) => m[0]!).toList();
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
    final next = i + 1 < tokens.length ? tokens[i + 1] : null;
    if (t == '₹') {
      // "paanch sau pannas rupaye"
      if (gap && before != '₹') return null;
      continue;
    }
    if (_unreadNumber.hasMatch(t)) return null;
    final f = _fractionWords[t];
    if (f != null) {
      if (fraction != null || gap) return null;
      fraction = f;
      continue;
    }
    final isWith = _sixtyOrWith.contains(t) && before != null && !_isAmountWord(before);
    final beforeMultiplier = _multipliers.containsKey(next);
    var n = isWith
        ? null
        : _sixOrIs.contains(t)
        ? (beforeMultiplier ? 6.0 : null)
        : double.tryParse(t) ?? _numberWords[t];
    if (const {'do', 'दो'}.contains(t) && _multipliers.containsKey(before) && !beforeMultiplier && next != '₹') return null;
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
        } else {
          // A multiplier with no number before it ("lakh hazaar", "a thousand
          // five hundred", or an unread leading number): never drop it and
          // return only the tail.
          return null;
        }
      }
      if (mult == 100) {
        // "paanch sau chhe sau" is a range.
        if (current >= 100) return null;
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
    if (!sawNumber && fraction == null) continue;
    if (_timeUnit.hasMatch(t) && !gap && before != '₹' && !_multipliers.containsKey(before)) return null;
    if (next == null && _multipliers.containsKey(before) && !_afterAmount.hasMatch(t)) return null;
    gap = true;
  }
  if (lastMult != null && current >= lastMult) return null;
  // "ek lakh pachas" is mostly 1,50,000, and 1,00,050 word for word.
  if (lastMult != null && lastMult >= 100000 && current > 0 && current < 100) return null;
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
  final s = _normWord(asciiDigits(raw))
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
    final isSix = _sixOrIs.contains(t) && i + 1 < tokens.length && _multipliers.containsKey(tokens[i + 1]);
    if (!isWith && (_isAmountWord(t) || isSix)) {
      span.add(t);
    } else {
      flush();
    }
  }
  flush();
  return out;
}

final _clockTime = RegExp(r'(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])');

/// [english] with each clock time in [said] ([extractNumbers] of the words
/// spoken) written as that number: "10:30" is the 10.5 of "saadhe das baje",
/// "7:00" the 7 of "saat baje".
String clockTimesAsSaid(String english, Set<String> said) => english.replaceAllMapped(_clockTime, (m) {
  final n = _normNumber('${int.parse(m[1]!) + int.parse(m[2]!) / 60}');
  return said.contains(n) ? n : m[0]!;
});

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

/// Month names in Devanagari, as the English names.
const Map<String, String> devanagariMonths = {
  'जनवरी': 'january', 'फरवरी': 'february', 'मार्च': 'march', 'अप्रैल': 'april', 'मई': 'may', 'जून': 'june',
  'जुलाई': 'july', 'अगस्त': 'august', 'सितंबर': 'september', 'सितम्बर': 'september', 'अक्टूबर': 'october',
  'अक्तूबर': 'october', 'नवंबर': 'november', 'नवम्बर': 'november', 'दिसंबर': 'december', 'दिसम्बर': 'december',
};

/// Date and time words in Devanagari and Tamil script as romanised words, so
/// one set of rules covers them.
const Map<String, String> _romanWords = {
  ...devanagariMonths,
  'आज': 'aaj', 'कल': 'kal', 'परसों': 'parso', 'उद्या': 'udya', 'तारीख': 'tarikh', 'दिन': 'din', 'दिनों': 'din',
  'हफ्ते': 'hafte', 'महीने': 'mahine', 'अगले': 'agle', 'को': 'ko', 'की': 'ki', 'के': 'ke', 'से': 'se', 'तक': 'tak',
  'में': 'mein', 'बाद': 'baad', 'अंदर': 'andar', 'पहले': 'pehle', 'नहीं': 'nahi', 'नही': 'nahi', 'नाही': 'nahi', 'नको': 'nahi',
  'मत': 'mat', 'या': 'ya',
  'सुबह': 'subah', 'सवेरे': 'savere', 'दोपहर': 'dopahar', 'शाम': 'shaam', 'रात': 'raat', 'बजे': 'baje',
  'साढे': 'saadhe', 'सवा': 'sava', 'पौने': 'paune',
  'இன்று': 'aaj', 'நாளை': 'kal', 'நாளைக்கு': 'kal', 'காலை': 'subah', 'மதியம்': 'dopahar', 'மாலை': 'shaam', 'இரவு': 'raat',
  'மணிக்கு': 'baje', 'இல்லை': 'nahi', 'வேண்டாம்': 'nahi', 'முடியாது': 'nahi',
};

/// "நாளை மறுநாள்": the day after tomorrow.
final _tamilDayAfter = RegExp(r'நாளை\s+மறு[\p{L}\p{M}]+', unicode: true);

/// [s] in lower case with ASCII digits, [_romanWords] and written-out dates.
String _romanDates(String s) => spellSlashDates(asciiDigits(s))
    .replaceAll(_tamilDayAfter, 'parso')
    .replaceAllMapped(RegExp(r'[\p{L}\p{M}]+', unicode: true), (m) => _romanWords[_normWord(m[0]!)] ?? _normWord(m[0]!));

const _dayWords = {
  'today', 'tomorrow', 'tonight', 'aaj', 'kal', 'parso', 'parson', 'parsoon', 'week', 'month', 'hafte', 'hafta', 'mahine', 'mahina', //
  'tarikh', 'tareekh', 'tarik', 'date', 'day', 'days', 'din', 'baje', 'subah', 'shaam', 'sham', 'raat', 'dopahar', 'morning', 'evening', //
  'january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december', //
  'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec', //
  'आज', 'कल', 'परसों', 'हफ्ते', 'महीने', 'तारीख', 'दिन', 'बजे', 'सुबह', 'शाम', 'रात', //
};

/// Whether this one word can be part of an amount ("lakh", "paanch") or of a
/// date ("kal", "Friday", "June").
bool isAmountWord(String word) => _isAmountWord(_normWord(word));
bool isDayWord(String word) => _dayWords.contains(word.toLowerCase()) || _weekdays.containsKey(word.toLowerCase());

/// Whether this word changes the number after it ("saadhe", "sava", "paune").
bool isFractionWord(String word) => _fractionWords.containsKey(_normWord(word));

/// 100 for "sau", 100,000 for "lakh"; 0 for a word that multiplies nothing.
int amountScale(String word) => _multipliers[_normWord(word)] ?? 0;

/// "che": 6 only before a multiplier.
bool isSixOrIs(String word) => _sixOrIs.contains(_normWord(word));

/// Whether this word is a number that no amount is read with ("पन्नास").
bool isUnreadNumber(String word) => _unreadNumber.hasMatch(_normWord(word));

/// "din", "baje", "percent": the number before it counts these, not rupees.
bool isTimeUnit(String word) => _timeUnit.hasMatch(_normWord(word));

final _monthAlt = monthNumbers.keys.join('|');
final _dayNumber = RegExp('\\d(?:st|nd|rd|th)\\b|\\b(?:tarikh|tareekh|tarik|date)\\b|\\d (?:$_monthAlt)\\b|\\b(?:$_monthAlt) \\d');
final _month = RegExp('\\b(?:$_monthAlt)\\b');

/// "25/12" is a date on its own, with a year, before "ko" or "tak", or after
/// "on" or "by". "24/7", "2/3 log" and "1/2 inch" are not.
final _slashDate = RegExp(
  r'(?<![\d/.₹])(?!24/7)(0?[1-9]|[12]\d|3[01])/(0?[1-9]|1[0-2])(?:/(?:20)?(\d\d))?(?![\d/])',
);
final _afterSlashDate = RegExp(r'^\s*(?:ko|tak|को|तक)(?![\p{L}\p{M}])', caseSensitive: false, unicode: true);
final _beforeSlashDate = RegExp(r'\b(?:on|by|till|until)\s+$', caseSensitive: false);
final _endsSlashDate = RegExp(r'^\s*(?:$|[,.;!?)]|at\b|around\b|\d)', caseSensitive: false);

/// "25/12 ko" as "25 december ko".
String spellSlashDates(String s) => s.replaceAllMapped(_slashDate, (m) {
  final before = s.substring(0, m.start), after = s.substring(m.end);
  final isDate = m[3] != null ||
      _afterSlashDate.hasMatch(after) ||
      _beforeSlashDate.hasMatch(before) && _endsSlashDate.hasMatch(after) ||
      s.trim() == m[0];
  if (!isDate) return m[0]!;
  final month = monthNumbers.entries.lastWhere((e) => e.value == int.parse(m[2]!)).key;
  return '${m[1]} $month${m[3] == null ? '' : ' 20${m[3]}'}';
});

/// "25 December", "25th of December 2027". Not "3 ya 4 March", "5 may be" or
/// "5 mar gaye".
final _dayThenMonth = RegExp(
  '(?<! \\d{1,2}(?:st|nd|rd|th)?(?: (?:or|ya|to|se|and|aur))?) (\\d{1,2})(?:st|nd|rd|th)? (?:of )?'
  '(?!(?:may|mar) +(?!ko |tak |\\d)\\S)($_monthAlt)(?: +(20[23]\\d))?(?= )',
);

/// "December 25". Not "March 5 log" or "March 5 to 7".
final _monthThenDay = RegExp(
  ' ($_monthAlt) (\\d{1,2})(?:st|nd|rd|th)?(?: +(20[23]\\d))?(?= (?: |\$|(?:ko|tak|at|by|\\d{1,2}|subah|dopahar|shaam|sham|raat|morning|afternoon|evening) ))',
);

/// The day of a "25 December" in [words], or null when there is none, or two.
/// With no year said it is the next one, but one of the last two months is
/// that day, not next year's: then it is before [base]. [words] are lower case
/// with a space at each end.
DateTime? calendarDate(String words, DateTime base) {
  final said = {
    for (final m in _dayThenMonth.allMatches(words)) (m[1]!, m[2]!, m[3]),
    for (final m in _monthThenDay.allMatches(words)) (m[2]!, m[1]!, m[3]),
  }.singleOrNull;
  if (said == null) return null;
  final (d, name, year) = said;
  final day = int.parse(d), month = monthNumbers[name]!;
  if (year != null) return _validDay(int.parse(year), month, day);
  final next = _dayFrom(base, month, day, step: 12);
  return next != null && next.difference(base).inDays > 300 ? _validDay(next.year - 1, month, day) : next;
}

DateTime? _validDay(int year, int month, int day) {
  final d = DateTime.utc(year, month, day);
  return d.day == day ? d : null;
}

/// [day] of [month] in [base]'s year when it is still ahead, else the next
/// one, [step] months apart, that has that day ("30 tarikh" on 31 Jan is 30
/// March, never 2 March).
DateTime? _dayFrom(DateTime base, int month, int day, {required int step}) {
  if (day < 1 || day > 31) return null;
  if (DateTime.utc(base.year, month, day).isBefore(base)) month += step;
  for (var tries = 0; tries < 12; tries++, month += step) {
    final d = _validDay(base.year, month, day);
    if (d != null) return d;
  }
  return null;
}

/// A month said right before the day number ("March ki 5 tarikh").
final _monthBefore = '(?:($_monthAlt) +(?:(?:mahine|month) +)?(?:(?:ki|ke|ka|mein) +)?)?';

/// A month said right after it. In "the 5th may be late" "may" is not the
/// month.
final _monthAfter = '(?:(?: +of +| +(?!may +(?!ko |tak |\\d)\\S))($_monthAlt)(?= )(?: +(20[23]\\d)(?= ))?)?';

final _dayOfMonth = RegExp(' $_monthBefore(\\d{1,2})(?:st|nd|rd|th)? (?:tarikh|tareekh|tarik|date)(?= )$_monthAfter');
final _theDayOfMonth = RegExp(' $_monthBefore(?:on the |the )(\\d{1,2})(?:st|nd|rd|th)(?= )$_monthAfter');

/// "aaj se 10 din mein", "10 days from today": counted from that day. "Kal se
/// 5 din chutti hai" starts then, and "kal se 5 din tak" can be either.
const _span = r'(\S+)( (?:working|business))? (din|days?|hafte|hafton|hafta|weeks?|mahine|mahina|months?)';
final _spanFrom = RegExp(' (aaj|kal|parso) se $_span(?= (?: |\$|(?:mein|me|main|baad|ke (?:andar|baad)|(tak|pehle|pahle)) ))');
final _spanFromEnglish = RegExp(' $_span from (today|tomorrow)(?= )');

/// "agle mahine", and "next to next month", which is not read.
final _nextMonth = RegExp(' (next to |agle ke |agle se )?(?:next|agle) (?:month|mahine|mahina)(?= )');

/// Resolves a due phrase ("kal tak", "Friday", "5 tarikh", "the 5th of
/// March", "25 December", "agle hafte", "agle hafte Friday", "agle mahine ki
/// 10 tarikh", "3 din mein", "aaj se 10 din mein") against the call's IST
/// date. Returns the IST calendar date, or null when the phrase is not
/// recognised. Phrases are read as future (they come from Promises), so "kal"
/// means tomorrow.
DateTime? resolveDuePhrase(String? phrase, int callStartMs) {
  if (phrase == null) return null;
  final p = ' ${_romanDates(phrase).replaceAll(RegExp(r'[^\p{L}\p{M}\p{N} ]', unicode: true), ' ')} ';
  final base = istDate(callStartMs);
  DateTime plus(int days) => DateTime.utc(base.year, base.month, base.day + days);
  bool has(String w) => p.contains(' $w ');
  // "aaj nahi, Friday": a negated phrase is not read here; the caller falls
  // back to the date the model resolved.
  if (has('nahi') || has('nahin') || has('not') || has('mat')) return null;

  final from = _spanFrom.firstMatch(p), fromEnglish = from == null ? _spanFromEnglish.firstMatch(p) : null;
  if ((from ?? fromEnglish) != null) {
    final (day, count, working, unit) = from != null
        ? (from[1]!, from[2]!, from[3], from[4]!)
        : (fromEnglish![4]!, fromEnglish[1]!, fromEnglish[2], fromEnglish[3]!);
    final n = double.tryParse(count) ?? _numberWords[count];
    if (n == null || n != n.truncate() || working != null || from?[5] != null || unit.startsWith('m')) return null;
    final start = switch (day) { 'parso' => 2, 'kal' || 'tomorrow' => 1, _ => 0 };
    return plus(start + n.toInt() * (unit.startsWith('d') ? 1 : 7));
  }

  if (has('day after tomorrow') || has('parso') || has('parson') || has('parsoon')) return plus(2);
  if (has('tomorrow') || has('kal') || has('udya') || has('naalai') || has('nalai')) return plus(1);
  if (has('today') || has('aaj')) return plus(0);
  if (has('next week') || has('agle hafte') || has('agle week') || has('next hafte')) {
    // "sun, agle hafte": listen, not Sunday.
    final weekday = _weekdays.entries.where((e) => e.key != 'sun' && has(e.key)).firstOrNull?.value;
    return plus(weekday == null ? 7 : 7 - base.weekday + weekday);
  }

  final inDays = RegExp(r' (?:in )?(\d{1,2}) (?:days?|din) (?!pehle |pahle |ago )').firstMatch(p);
  if (inDays != null) return plus(int.parse(inDays[1]!));

  final nextMonth = _nextMonth.firstMatch(p);
  final dayOfMonth = _dayOfMonth.firstMatch(p) ?? _theDayOfMonth.firstMatch(p);
  if (dayOfMonth != null) {
    final n = int.parse(dayOfMonth[2]!);
    final named = monthNumbers[dayOfMonth[1] ?? dayOfMonth[3]];
    if (named == null && nextMonth != null) return nextMonth[1] == null ? _validDay(base.year, base.month + 1, n) : null;
    if (dayOfMonth[4] case final year?) {
      final date = _validDay(int.parse(year), named!, n);
      return date == null || date.isBefore(base) ? null : date;
    }
    final date = _dayFrom(base, named ?? base.month, n, step: named == null ? 1 : 12);
    if (date != null) return date;
  }
  if (_dayThenMonth.hasMatch(p) || _monthThenDay.hasMatch(p)) {
    final date = calendarDate(p, base);
    return date == null || date.isBefore(base) ? null : date;
  }
  // "next month Monday ko": which Monday is not said.
  if (nextMonth != null) return null;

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
/// passed: [resolveDuePhrase] does not read "5 tarikh ko March mein" in full.
/// A clear time on its own means the next occurrence of that time after the
/// Call began.
int? resolveDueAtMs(String? phrase, String? modelDate, int callStartMs) {
  final spoken = resolveDuePhrase(phrase, callStartMs);
  final model = parseIsoDate(modelDate);
  final words = _romanDates(phrase ?? '');
  final modelFirst = _dayNumber.hasMatch(words) &&
      _month.hasMatch(words) &&
      model != null &&
      !model.isBefore(istDate(callStartMs));
  final day = modelFirst ? model : spoken ?? model;
  final minutes = dueTimeOfDayMinutes(phrase);
  if (minutes == null) return day == null ? null : endOfIstDayMs(day);
  if (day != null) return istDayTimeMs(day, minutes);
  // A word in another script that was not read can be the day.
  if (words.contains(RegExp(r'(?![a-z])\p{L}', unicode: true))) return null;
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
  // "4.10 pm" is 4:10 pm, not 10 pm.
  final said = _romanDates(phrase).replaceAllMapped(RegExp(r'(\d)\.(?=\d)'), (m) => '${m[1]}:');
  final p = ' ${said.replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}: ]', unicode: true), ' ')} ';
  bool has(String w) => p.contains(' $w ');
  if (has('nahi') || has('nahin') || has('not') || has('mat')) return null;
  // An hour in digits may touch its unit ("5pm"); a word needs a space
  // ("shaam" is not "sha" + "am").
  final times = RegExp(
    r' (?:(saadhe|sadhe|saade|sava|sawa|paune) )?(?:(\d{1,2})(?::(\d{2}))? ?|([\p{L}\p{M}]+) )(baje|bje|bajey|baj|o clock|oclock|am|pm|a m|p m)(?= )',
    unicode: true,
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
    // "subah 10 se 2 baje": two in the afternoon.
    final from = RegExp(r' (\S+) (?:se|to) $').firstMatch(p.substring(0, m.start + 1))?[1];
    if (from != null && (double.tryParse(from.split(':').first) ?? _numberWords[from] ?? 0) > h) return null;
  } else if (h != 12) {
    return null;
  }
  final total = h * 60 + minute;
  return total >= 0 && total < 24 * 60 ? total : null;
}

/// Unix ms of [minutes] after midnight IST on [date] (an IST calendar date).
int istDayTimeMs(DateTime date, int minutes) =>
    DateTime.utc(date.year, date.month, date.day).add(Duration(minutes: minutes)).subtract(istOffset).millisecondsSinceEpoch;
