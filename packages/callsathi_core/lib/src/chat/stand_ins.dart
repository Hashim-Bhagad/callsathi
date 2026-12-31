/// Hides who a message is about before the online AI reads it (ADR-0014):
/// names, phone numbers, addresses, and account and ID numbers become
/// Stand-ins such as "[Person 1]". Amounts, dates and cities stay.
///
/// Rules only: known formats, and every name in Contacts and People. A name
/// the rules do not know gets through, so never claim that nothing personal
/// leaves the phone.
library;

import '../memory/values.dart';
import 'compare.dart';

/// One text with its details hidden, and the way back.
class HiddenText {
  const HiddenText._(this.original, this.text, this._spans);
  final String original;
  final String text;
  final List<({int from, int to, int origFrom, int origTo})> _spans;

  /// The real words behind [piece], which was copied from [text]; null when
  /// it is not in there.
  String? originalOf(String piece) {
    final p = piece.trim();
    if (p.isEmpty) return null;
    final at = text.toLowerCase().indexOf(p.toLowerCase());
    if (at < 0) return null;
    return original.substring(_back(at, end: false), _back(at + p.length, end: true));
  }

  int _back(int at, {required bool end}) {
    var shift = 0;
    for (final s in _spans) {
      if (end ? at <= s.from : at < s.from) break;
      if (end ? at < s.to : at < s.to) return end ? s.origTo : s.origFrom;
      shift = s.origTo - s.to;
    }
    return at + shift;
  }
}

/// The Stand-ins of one request. The same detail gets the same Stand-in
/// throughout.
class StandIns {
  StandIns({Iterable<String> names = const []}) {
    for (final name in names) {
      final words = normaliseName(name).split(' ').where((w) => w.isNotEmpty).toList();
      if (words.isEmpty || (words.length == 1 && RegExp(r'^\d+$').hasMatch(words.first))) continue;
      final full = words.join(' ');
      if (!_full.add(full)) continue;
      if (words.length > 1) (_byFirst[words.first] ??= []).add(words);
      for (final w in words) {
        if (_hideable(w)) (_byWord[w] ??= {}).add(full);
      }
    }
    for (final l in _byFirst.values) {
      l.sort((a, b) => b.length - a.length);
    }
  }

  final _full = <String>{};
  final _byFirst = <String, List<List<String>>>{};

  /// One word of a name to the full names it is in.
  final _byWord = <String, Set<String>>{};

  final _numbers = <String, String>{}, _real = <String, String>{}, _count = <String, int>{};

  static bool _hideable(String w) =>
      w.length > 2 && !_common.contains(w) && !isAmountWord(w) && !isDayWord(w) && !_cities.contains(w) && !RegExp(r'^\d+$').hasMatch(w);

  String _standIn(String type, String key, String real) {
    final s = _numbers['$type|$key'] ??= '[$type ${_count[type] = (_count[type] ?? 0) + 1}]';
    // The fullest way it was written.
    if (real.length > (_real[s]?.length ?? 0)) _real[s] = real;
    return s;
  }

  HiddenText hide(String text) {
    final found = <({int from, int to, String type, String key})>[];
    bool free(int from, int to) => found.every((f) => to <= f.from || from >= f.to);
    void add(int from, int to, String type, [String? key]) {
      if (to > from && free(from, to)) found.add((from: from, to: to, type: type, key: key ?? text.substring(from, to).toLowerCase()));
    }

    // Hindi digits too; every position stays the same.
    final t = asciiDigits(text);
    for (final (type, rule) in _formats) {
      for (final m in rule.allMatches(t)) {
        // A named part is the detail; the words around it only point at it.
        final part = m.groupNames.contains('d') ? m.namedGroup('d')! : m[0]!;
        final from = m.groupNames.contains('d') ? m.start + m[0]!.lastIndexOf(part) : m.start;
        if ((type == 'Account' || type == 'Code') && _money(t, from, from + part.length)) continue;
        add(from, from + part.length, type);
      }
    }
    for (final rule in [_mobile, _landline]) {
      for (final m in rule.allMatches(t)) {
        if (!m[0]!.startsWith('+') && _afterPlus.hasMatch(t.substring(0, m.start))) continue;
        if (!_money(t, m.start, m.end)) add(m.start, m.end, 'Phone', normaliseOrRaw(m[0]!));
      }
    }
    for (final m in _international.allMatches(t)) {
      // Its last group can be the start of the next, already recognised identifier.
      var end = m.end;
      for (final f in found) {
        if (f.from > m.start && f.from < end) end = f.from;
      }
      var phone = t.substring(m.start, end).trimRight();
      // Or an amount: "+971 50 123 4567 500 rs".
      final last = phone.lastIndexOf(' ');
      if (last > 0 && _moneySuffix.hasMatch(t.substring(m.start + phone.length)) && _digitsIn(phone.substring(0, last)).length >= 10) {
        phone = phone.substring(0, last).trimRight();
      }
      final to = m.start + phone.length;
      final number = normaliseE164(phone);
      if (number != null && !_money(t, m.start, to)) add(m.start, to, 'Phone', number);
    }
    for (final m in _account.allMatches(t)) {
      if (!_money(t, m.start, m.end)) add(m.start, m.end, 'Account');
    }
    _addresses(t, add);
    _names(text, add);

    found.sort((a, b) => a.from - b.from);
    final out = StringBuffer();
    final spans = <({int from, int to, int origFrom, int origTo})>[];
    var at = 0;
    for (final f in found) {
      out.write(text.substring(at, f.from));
      final from = out.length;
      out.write(_standIn(f.type, f.key, text.substring(f.from, f.to)));
      spans.add((from: from, to: out.length, origFrom: f.from, origTo: f.to));
      at = f.to;
    }
    out.write(text.substring(at));
    return HiddenText._(text, out.toString(), spans);
  }

  /// [answer] with the real words back in place.
  String restore(String answer) =>
      answer.replaceAllMapped(_standInRule, (m) => _real['[${m[1]} ${m[2]}]'] ?? m[0]!);

  /// The real words behind every Stand-in given out so far.
  Iterable<String> get realWords => _real.values;

  /// Whether a Stand-in is still in [text] (the AI made one up).
  static bool isIn(String text) => _standInRule.hasMatch(text);

  /// Drops Stand-ins and their local indices from a query sent for embedding.
  static String withoutStandIns(String text) =>
      text.replaceAll(_standInRule, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  static final _standInRule = RegExp(r'\[(Person|Phone|Address|Account|ID|Code|Link) (\d+)\]');

  // ---------------------------------------------------------------- formats

  static final _formats = <(String, RegExp)>[
    ('Link', RegExp(r'\b(?:https?://|www\.)\S+', caseSensitive: false)),
    // E-mail and UPI addresses.
    ('ID', RegExp(r'[\w.\-+]{2,}@[\w\-]{2,}(?:\.[\w\-]+)*')),
    // GSTIN, PAN, IFSC, passport, vehicle.
    ('ID', RegExp(r'\b\d{2}[A-Z]{5}\d{4}[A-Z][A-Z\d]Z[A-Z\d]\b', caseSensitive: false)),
    ('ID', RegExp(r'\b[A-Z]{5}\d{4}[A-Z]\b', caseSensitive: false)),
    ('ID', RegExp(r'\b[A-Z]{4}0[A-Z\d]{6}\b', caseSensitive: false)),
    ('ID', RegExp(r'\b[A-PR-WY][1-9]\d{6}\b')),
    (
      'ID',
      RegExp(
        r'\b(?:AN|AP|AR|AS|BR|CG|CH|DD|DL|GA|GJ|HP|HR|JH|JK|KA|KL|LA|LD|MH|ML|MN|MP|MZ|NL|OD|OR|PB|PY|RJ|SK|TN|TR|TS|UK|UP|WB)[ -]?\d{1,2}[ -]?[A-Z]{1,3}[ -]?\d{4}\b',
      ),
    ),
    // An account number in groups, not the amount after it. Ten digits from 6
    // to 9 are left to the phone rule.
    (
      'Account',
      RegExp(
        r'\b(?:a/c|acc(?:ount|t)?|khata)\b[^\d\n₹]{0,20}(?=(?:\d[ \-]?){11}|[0-5](?:[ \-]?\d){8})'
        r'(?<d>\d{3,}(?:[ \-]\d{3,})*[ \-]\d{2,})(?!-?\d)(?!\s*(?:/-|(?:rs|rupees?|rupaye|k|lakhs?|lacs?|crores?|hazaa?r)\b))',
        caseSensitive: false,
      ),
    ),
    // Aadhaar and card numbers in fours.
    ('ID', RegExp(r'(?<!\d)\d{4}[ -]\d{4}[ -]\d{4}(?:[ -]\d{4})?(?!\d)')),
    ('Code', RegExp(r'\b(?:otp|pin|mpin|password|passcode|cvv)\b[^\d\n]{0,15}(?<d>\d{3,8})(?!\d)', caseSensitive: false)),
    // In "code bhej do, 5000 dunga" the round number after the comma is a sum.
    ('Code', RegExp(r'\bcode\b(?:[^,\d\n]{0,15}|[^\d\n]{0,15}(?!\d{1,6}00(?!\d)))(?<d>\d{3,8})(?!\d)', caseSensitive: false)),
    ('Code', RegExp(r'(?<!\d)(?<d>\d{4,8}) (?:is|hai)\b[^.\n]{0,30}\b(?:otp|code)\b', caseSensitive: false)),
    (
      'Account',
      RegExp(
        r'\b(?:a/?c|acc(?:ount|t)?|khata|policy|customer|consumer|ref(?:erence)?|txn|transaction|booking|pnr|tracking|awb)\b\.?\s*'
        r'(?:(?:no|number|num|id|ending)\b\.?|#|:|-)+\s*(?:(?:is|hai|with|in)\b|:)?\s*(?<d>[A-Z\d][A-Z\d/\-]*\d[A-Z\d/\-]{2,})',
        caseSensitive: false,
      ),
    ),
    (
      'Account',
      RegExp(
        r'\b(?:order|invoice|bill)\b\.?\s*(?:(?:no|number|num|id|ending)\b\.?|#)(?:\s*[:\-])*\s*(?:(?:is|hai|with|in)\b|:)?\s*(?<d>[A-Z\d][A-Z\d/\-]*\d[A-Z\d/\-]{2,})',
        caseSensitive: false,
      ),
    ),
    (
      'Account',
      RegExp(
        r'\b(?:order|invoice|bill)\b\.?\s*[:\-]+\s*(?:(?:is|hai|with|in)\b|:)?\s*(?<d>(?!rs\d|inr\d)(?=[A-Z\d/\-]*[A-Z])[A-Z\d][A-Z\d/\-]*\d[A-Z\d/\-]{2,})',
        caseSensitive: false,
      ),
    ),
  ];

  static const _gap = r'[ \-()\u00a0\u2010-\u2015]{0,3}';

  /// "60000-70000" is a range, and in "60000 98765 43210" the phone comes second.
  static const _notMobile = r'(?![6-9]\d000 ?[\-,\u2010-\u2015] ?[1-9]\d000(?!\d))(?![6-9]\d\d00 [6-9]\d{4} \d{5}(?!\d))';
  static final _mobile = RegExp(
    '(?<!\\d)(?:(?:\\+?91|0091|0)\\.?$_gap)?$_notMobile'
    '(?:[6-9](?:$_gap\\d){9}|[6-9]\\d{4}[.,]\\d{5}|[6-9]\\d\\d\\.\\d{3}\\.\\d{4})(?!\\d)',
  );
  static final _landline = RegExp('(?<!\\d)0(?:$_gap\\d){10}(?!\\d)');
  static final _international = RegExp('(?<!\\d)\\+\\d(?:$_gap\\d){7,14}(?!\\d)');
  static final _afterPlus = RegExp('\\+\\d{1,3}(?!\\d)$_gap\$');

  /// Not a sum with paise.
  static const _numAfter = r'(?!\d|\.\d\d(?!\d))';
  static final _account = RegExp('(?<!\\d)\\d{9,}$_numAfter');

  static String _digitsIn(String s) => s.replaceAll(RegExp(r'\D'), '');

  /// In "500 rs 98765 43210" the "rs" belongs to the 500.
  static final _moneyPrefix = RegExp(
    r'(?<!(?:\d[kl]?|\b(?:k|lakhs?|lacs?|crores?|hazaa?r|thousand|hundred|sau))[ /\-]*)(?:₹|\brs\.?|\binr)\s*$',
    caseSensitive: false,
  );

  /// "Rs. 500" after an identifier starts a new amount.
  static final _moneySuffix = RegExp(
    r'^(?:k\b|\s*(?:/-|(?:rs|rupees?|rupaye)\b(?!\.?\s*[:\-]?\s*\d)|lakhs?\b|lacs?\b|crores?\b|hazaa?r\b))',
    caseSensitive: false,
  );

  /// Nobody writes a sum of ten digits without zeros at its end: in
  /// "9876543210 rs bhej do" it is a phone number.
  static bool _money(String text, int from, int to) {
    if (_moneyPrefix.hasMatch(text.substring(0, from))) return true;
    final digits = _digitsIn(text.substring(from, to));
    return (digits.length < 10 || digits.endsWith('000')) && _moneySuffix.hasMatch(text.substring(to));
  }

  // -------------------------------------------------------------- addresses

  static const _place =
      r'(?:road|rd|street|marg|nagar|colony|society|soc|apartments?|apts?|chowk|gali|lane|layout|enclave|residency|heights|towers?|vihar|puram|bhavan|bhawan|complex|chawl|villa|sector|phase|wing|floor|block|building|bldg)';
  static final _unit = RegExp(
    r'\b(?:flat|house|h\.? ?no|plot|shop|room|bungalow|door|makaan|makan|quarter)\b\.?\s*(?:(?:no|number)\b\.?|#|-)?\s*[A-Z]{0,2}[-/]?\d+(?:[-/]\d+)?[A-Z]?\b',
    caseSensitive: false,
  );
  static final _street = RegExp(
    "\\b(?:(?:[A-Z][\\w'.]*|\\d+\\w*)[ -]){1,4}(?:$_place|${_place.replaceAllMapped(RegExp(r'(?<=[:|])[a-z]'), (m) => m[0]!.toUpperCase())})\\b(?: \\d+\\w?)?",
  );
  static final _smallStreet = RegExp(r'\b(?<w>[a-z]{2,}) (?:road|nagar|colony|marg|chowk|vihar|gali|society|apartments?)\b');
  static final _sector = RegExp(r'\b(?:sector|phase|wing|block)[ -]?(?:\d+[A-Z]?|[A-Z])\b', caseSensitive: false);

  static void _addresses(String text, void Function(int from, int to, String type, [String? key]) add) {
    for (final m in _unit.allMatches(text)) {
      add(m.start, _restOfAddress(text, m.end), 'Address');
    }
    for (final m in _street.allMatches(text)) {
      // "Kal Station Road": the day before it stays.
      var from = m.start;
      while (true) {
        final w = RegExp(r"^([\w'.]+)[ -]").firstMatch(text.substring(from, m.end));
        if (w == null || !(isDayWord(w[1]!) || isAmountWord(w[1]!) || _common.contains(w[1]!.toLowerCase()))) break;
        from += w.end;
      }
      if (RegExp('^$_place\\b', caseSensitive: false).hasMatch(text.substring(from, m.end))) continue;
      add(from, _restOfAddress(text, m.end), 'Address');
    }
    for (final m in _smallStreet.allMatches(text)) {
      final w = m.namedGroup('w')!;
      if (!_common.contains(w) && !isDayWord(w)) add(m.start, _restOfAddress(text, m.end), 'Address');
    }
    for (final m in _sector.allMatches(text)) {
      add(m.start, m.end, 'Address');
    }
    // A PIN code after a city.
    for (final m in RegExp(r'\b([A-Za-z]+)[ ,-]{1,3}([1-9]\d{5})' '$_numAfter').allMatches(text)) {
      if (_cities.contains(m[1]!.toLowerCase()) && !_money(text, m.start + m[0]!.length - 6, m.end)) add(m.end - 6, m.end, 'Address');
    }
  }

  /// The parts after a comma that still read as an address. A city, a date
  /// or an amount ends it.
  static int _restOfAddress(String text, int at) {
    var end = at;
    while (true) {
      final m = RegExp(r'^\s*,\s*([^,.\n]{2,40})').firstMatch(text.substring(end));
      if (m == null) return end;
      final part = m[1]!.trim();
      final words = part.split(RegExp(r'\s+'));
      if (words.any((w) => isDayWord(w) || (isAmountWord(w) && !RegExp(r'^\d+$').hasMatch(w)) || _cities.contains(w.toLowerCase()))) return end;
      final isPlace = RegExp('\\b$_place\\b', caseSensitive: false).hasMatch(part) && words.length <= 5;
      if (!isPlace && !(words.length <= 4 && words.every((w) => RegExp(r'^[A-Z\d]').hasMatch(w)) && !words.every((w) => RegExp(r'^\d+$').hasMatch(w)))) return end;
      end += m.end;
    }
  }

  // ------------------------------------------------------------------ names

  static final _word = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
  static const _titles = {'mr', 'mrs', 'ms', 'dr', 'shri', 'smt', 'adv', 'prof'};
  static const _honours = {'bhai', 'bhaiya', 'bhaiyya', 'ji', 'sir', 'madam', 'maam', 'didi', 'uncle', 'aunty', 'saab', 'sahab', 'seth', 'dada', 'ben', 'anna', 'akka'};
  static final _joined = RegExp('^(.{3,}?)(${_honours.join('|')})\$');

  void _names(String text, void Function(int from, int to, String type, [String? key]) add) {
    final words = _word.allMatches(text).toList();
    final low = [for (final w in words) w[0]!.toLowerCase()];
    bool capital(int i) => RegExp(r'^\p{Lu}', unicode: true).hasMatch(words[i][0]!);
    bool next(int i) => i + 1 < words.length && RegExp(r'^[ .]{1,2}$').hasMatch(text.substring(words[i].end, words[i + 1].start));
    for (var i = 0; i < words.length; i++) {
      // A whole name first.
      final whole = (_byFirst[low[i]] ?? const <List<String>>[]).where((n) {
        if (i + n.length > words.length) return false;
        for (var j = 0; j < n.length; j++) {
          if (low[i + j] != n[j] || (j > 0 && !next(i + j - 1))) return false;
        }
        return true;
      }).firstOrNull;
      if (whole != null) {
        add(words[i].start, words[i + whole.length - 1].end, 'Person', whole.join(' '));
        i += whole.length - 1;
        continue;
      }
      var w = low[i];
      var end = words[i].end;
      if (!_byWord.containsKey(w)) {
        // "Amitbhai"
        final m = _joined.firstMatch(w);
        if (m != null && _byWord.containsKey(m[1])) {
          w = m[1]!;
          end = words[i].start + w.length;
        }
      }
      final of = _byWord[w];
      // "will", "mark": a name only when written like one.
      if (of != null && (!_alsoWords.contains(w) || capital(i))) {
        add(words[i].start, end, 'Person', of.length == 1 ? of.first : w);
        continue;
      }
      // Not in Contacts, but written as a name: "Ramesh bhai", "Dr. Mehta".
      if (!capital(i) || !_hideable(w) || _honours.contains(w) || _titles.contains(w)) continue;
      final titled = i > 0 && _titles.contains(low[i - 1]) && next(i - 1);
      final honoured = next(i) && _honours.contains(low[i + 1]);
      if (titled || honoured) add(words[i].start, words[i].end, 'Person', w);
    }
  }

  /// Names that are everyday words too.
  static const _alsoWords = {
    'will', 'mark', 'bill', 'rose', 'hope', 'grace', 'joy', 'art', 'jack', 'dev', 'sky', 'star', 'king', 'prince', 'lucky', 'happy', 'sunny', //
    'asha', 'kiran', 'jyoti', 'shanti', 'prem', 'dil', 'man', 'mani', 'hari', 'jay', 'jai', 'ram', 'baby', 'sweety', 'gold', 'diamond', 'angel', //
  };

  /// Words in Contacts names that say nothing about who it is, and everyday
  /// words that can stand before "bhai" or "ji".
  static const _common = {
    'papa', 'mummy', 'mom', 'mum', 'dad', 'maa', 'bhai', 'bhaiya', 'didi', 'uncle', 'aunty', 'chacha', 'chachi', 'mama', 'mami', 'dada', 'dadi', 'nana', 'nani', //
    'wife', 'husband', 'home', 'office', 'work', 'school', 'college', 'shop', 'store', 'bank', 'hospital', 'clinic', 'doctor', 'driver', 'plumber', 'electrician', //
    'carpenter', 'painter', 'courier', 'delivery', 'boy', 'maid', 'cook', 'milk', 'gas', 'water', 'internet', 'wifi', 'cable', 'tailor', 'salon', 'gym', 'hotel', //
    'restaurant', 'travels', 'traders', 'enterprises', 'services', 'service', 'customer', 'care', 'support', 'helpline', 'emergency', 'police', 'ambulance', //
    'site', 'supplier', 'contractor', 'builder', 'broker', 'agent', 'client', 'vendor', 'manager', 'owner', 'sales', 'team', 'group', 'new', 'old', 'personal', //
    'number', 'mobile', 'phone', 'whatsapp', 'airtel', 'jio', 'india', 'the', 'and', 'for', 'from', 'with', 'his', 'her', 'friend', 'sir', 'madam', 'maam', 'website', //
    'tiles', 'cement', 'steel', 'bags', 'paint', 'glass', 'furniture', 'marble', 'flooring', 'logo', 'design', 'advance', 'payment', 'cash', 'cheque', //
    'haan', 'han', 'haanji', 'nahi', 'nahin', 'okay', 'thanks', 'thank', 'hello', 'hii', 'hey', 'good', 'yes', 'sorry', 'arey', 'are', 'arre', 'theek', 'thik', //
    'accha', 'acha', 'achha', 'kya', 'namaste', 'please', 'dear', 'you', 'your', 'aap', 'hum', 'main', 'mai', 'mein', 'mera', 'meri', 'apna', 'apne', 'woh', 'yeh', //
    'koi', 'sab', 'har', 'kis', 'jis', 'uss', 'iss', 'phir', 'fir', 'abhi', 'bas', 'aur', 'lekin', 'par', 'pe', 'se', 'ki', 'ka', 'ke', 'ko', 'on', 'is', 'us', 'this', //
    'that', 'our', 'their', 'near', 'opposite', 'behind', 'same', 'wali', 'wala', 'wale', 'by', 'in', 'at', 'to', 'of', 'a', 'an', //
  };

  static const _cities = {
    'mumbai', 'delhi', 'bengaluru', 'bangalore', 'hyderabad', 'ahmedabad', 'chennai', 'kolkata', 'surat', 'pune', 'jaipur', 'lucknow', 'kanpur', 'nagpur', //
    'indore', 'thane', 'bhopal', 'visakhapatnam', 'patna', 'vadodara', 'ghaziabad', 'ludhiana', 'agra', 'nashik', 'faridabad', 'meerut', 'rajkot', 'varanasi', //
    'srinagar', 'aurangabad', 'dhanbad', 'amritsar', 'allahabad', 'prayagraj', 'ranchi', 'howrah', 'coimbatore', 'jabalpur', 'gwalior', 'vijayawada', 'jodhpur', //
    'madurai', 'raipur', 'kota', 'guwahati', 'chandigarh', 'solapur', 'mysore', 'mysuru', 'gurgaon', 'gurugram', 'noida', 'kochi', 'goa', 'dehradun', //
    'मुंबई', 'दिल्ली', 'पुणे', //
  };
}
