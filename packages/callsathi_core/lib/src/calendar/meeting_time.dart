/// Meeting and callback times said on a call, in Hindi, Hinglish or
/// English: "kal 4 baje milte hain", "कल चार बजे", "parso subah 11 baje",
/// "Tuesday at 11", "Friday 3 to 4 pm", "kal 3 se 5 baje".
///
/// Days come from [resolveDuePhrase] (the Promise rules), so "kal" is
/// tomorrow. Times are read in IST.
library;

import '../memory/values.dart' show asciiDigits, calendarDate, devanagariMonths, istDate, istDayTimeMs, resolveDuePhrase, spellSlashDates;

/// One time found in what was said.
class MeetingTime {
  const MeetingTime({
    required this.startMs,
    this.endMs,
    required this.phrase,
    this.halfGuessed = false,
    this.dayGuessed = false,
  });

  final int startMs;

  /// Set only when a range was said ("3 se 4 baje").
  final int? endMs;

  /// The words the time was read from ("kal 4 baje"). Shown in the app only;
  /// never written to the calendar.
  final String phrase;

  /// The hour came with no am/pm or part of the day ("4 baje"), so it was
  /// read as a working hour: 1 to 7 as afternoon or evening, 8 to 11 as
  /// morning. The confirm card lets the User change it.
  final bool halfGuessed;

  /// The day needs a check: none was said for it, so this is the next time
  /// the clock time comes round, or a "nahi" in the turn may be about it.
  final bool dayGuessed;

  /// 30 minutes long unless a range was said.
  int get endOrDefault => endMs ?? startMs + const Duration(minutes: 30).inMilliseconds;

  @override
  String toString() => 'MeetingTime($startMs..$endMs, "$phrase")';
}

/// Devanagari words read as their romanised forms, so one set of rules
/// covers both scripts.
const Map<String, String> _devanagari = {
  'बजे': 'baje', 'बज': 'baje', 'कल': 'kal', 'परसों': 'parso', 'आज': 'aaj', 'सुबह': 'subah', 'सवेरे': 'savere',
  'शाम': 'shaam', 'दोपहर': 'dopahar', 'रात': 'raat', 'से': 'se', 'तक': 'tak', 'साढ़े': 'saadhe', 'साढे': 'saadhe',
  'सवा': 'sava', 'पौने': 'paune', 'मिलते': 'milte', 'मिलेंगे': 'milenge', 'मिलो': 'milo', 'मीटिंग': 'meeting',
  'आना': 'aana', 'आइए': 'aaiye', 'आऊंगा': 'aaunga', 'आऊँगा': 'aaunga', 'फोन': 'phone', 'कॉल': 'call',
  'बात': 'baat', 'एक': 'ek', 'दो': 'do', 'तीन': 'teen', 'चार': 'char', 'पांच': 'paanch', 'पाँच': 'paanch',
  'छह': 'chhe', 'सात': 'saat', 'आठ': 'aath', 'नौ': 'nau', 'दस': 'das', 'ग्यारह': 'gyarah', 'बारह': 'barah',
  'सोमवार': 'somvar', 'मंगलवार': 'mangalvar', 'बुधवार': 'budhvar', 'गुरुवार': 'guruvar', 'शुक्रवार': 'shukravar',
  'शनिवार': 'shanivar', 'रविवार': 'ravivar', 'नहीं': 'nahi',
  'अगले': 'agle', 'और': 'aur', 'या': 'ya', 'मत': 'mat', 'मैं': 'main', 'कोई': 'koi', 'भूलना': 'bhoolna',
  'लोग': 'log', 'आदमी': 'aadmi', 'मिनट': 'minute', 'घंटे': 'ghante', 'घंटा': 'ghanta', 'दिन': 'din',
  'हफ्ते': 'hafte', 'हफ़्ते': 'hafte', 'महीने': 'mahine', 'साल': 'saal', 'बार': 'baar', 'किलो': 'kilo',
  'सौ': 'sau', 'हजार': 'hazaar', 'हज़ार': 'hazaar', 'लाख': 'lakh', 'करोड़': 'crore', 'करोड': 'crore',
  'रुपये': 'rupaye', 'रुपए': 'rupaye', 'तारीख': 'tarikh', 'को': 'ko', 'की': 'ki',
  ...devanagariMonths,
};

const Map<String, int> _hourWords = {
  'ek': 1, 'do': 2, 'teen': 3, 'char': 4, 'chaar': 4, 'paanch': 5, 'panch': 5, 'chhe': 6, 'chhah': 6, 'che': 6,
  'saat': 7, 'aath': 8, 'nau': 9, 'das': 10, 'gyarah': 11, 'gyaarah': 11, 'barah': 12, 'baarah': 12,
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12,
};

const Map<String, int> _fractionMinutes = {
  'saadhe': 30, 'sadhe': 30, 'saade': 30, 'sade': 30, 'sava': 15, 'sawa': 15, 'paune': -15,
};

/// Words that say the time is for meeting or talking again.
const List<String> _intentWords = [
  'milte', 'milenge', 'milo', 'milna', 'milta', 'milti', 'meeting', 'meet', 'visit', 'aaunga', 'aaungi', 'aaenge',
  'aayenge', 'aaiye', 'aana', 'aao', 'aa jaunga', 'aa jaana', 'call', 'phone', 'baat', 'appointment', 'site',
  'see you', 'come', 'pahunch', 'pahuch', 'demo', 'dikhane', 'dikhata', 'interview', 'callback', 'call back',
];

const List<String> _dayWords = [
  'aaj', 'kal', 'parso', 'parson', 'today', 'tomorrow', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday',
  'saturday', 'sunday', 'somvar', 'mangalvar', 'budhvar', 'guruvar', 'shukravar', 'shanivar', 'ravivar',
  'somwar', 'mangalwar', 'budhwar', 'guruwar', 'shukrawar', 'shaniwar', 'raviwar', 'tarikh',
];

/// Lowercase ASCII words and digits with single spaces, padded with one
/// space at each end. ":" and "." between digits are kept ("4:30").
String _normalise(String text) {
  var s = spellSlashDates(asciiDigits(text)).replaceAllMapped(
    RegExp(r'[\p{L}\p{M}]+', unicode: true),
    (m) => _devanagari[m[0]!] ?? m[0]!.toLowerCase(),
  );
  // "4.30 pm" is a time; "12.50 rupees" is not.
  s = s.replaceAllMapped(
    RegExp(r'(\d)\.(\d\d)(?=\s*(?:am|pm|a\.m|p\.m|baje|bje))'),
    (m) => '${m[1]}:${m[2]}',
  );
  s = s.replaceAll(RegExp(r'(?<=\d)\s*[-–]\s*(?=\d)'), ' to ');
  s = s.replaceAll(_atPrice, '');
  s = s.replaceAll(RegExp(r'a\.m\.?'), 'am').replaceAll(RegExp(r'p\.m\.?'), 'pm');
  s = s.replaceAll(RegExp(r"o'clock"), 'oclock');
  s = s.replaceAll(RegExp(r'[^a-z0-9: ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  // "4pm", "11am": the unit as its own word.
  s = s.replaceAllMapped(RegExp(r'(\d)(am|pm)\b'), (m) => '${m[1]} ${m[2]}');
  return ' $s ';
}

/// The "at" of a price or a percentage: "at ₹10", "at 5%", "at 8.50 per
/// piece", "at 10/kg".
final _atPrice = RegExp(
  r'\bat(?=\s+(?:₹|\d+(?:[.,]\d+)*(?:\s*(?:to|se)\s*\d+(?:[.,]\d+)*)?\s*(?:%|/(?!\s*\d)|'
  r'(?:(?:per|a)\s+(?:piece|kg|kilo|bag|box|packet|ton|tonne|quintal|litre|metre|meter|sq|square)|'
  r'per\s+(?:cent|unit|foot|day|month|hour|person|head)|'
  r'rs|inr|rupees?|rupaye|paise|percent|each|apiece|sau|hundred|hazaar|hazar|thousand|lakhs?|crores?)\b)))',
);

const _hourAlt =
    r'\d{1,2}|ek|do|teen|chaar|char|paanch|panch|chhah|chhe|che|saat|aath|nau|das|gyaarah|gyarah|baarah|barah|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve';
const _units = r'baje|bje|bajey|baj|oclock|o clock|am|pm';

/// Words after two numbers that make them a count ("2 se 3 log"), not hours.
const _counted =
    r'log|logon|aadmi|people|persons|guests|din|days|ghante|ghanta|hours|minute|minutes|hafte|weeks|mahine|months|saal|years|baar|times|bag|bags|box|boxes|piece|pieces|pcs|packet|packets|kilo|kg|ton|sau|hundred|hazaar|hazar|thousand|lakh|crore|percent|rupaye|rupees';

final _range = RegExp(
  ' (?:between |from )?$_fraction($_hourAlt)(?::(\\d\\d))? ?(am|pm)? (?:se|to|till|until|and) $_fraction($_hourAlt)(?::(\\d\\d))?'
  '(?: ?($_units)(?= )|(?= )(?! (?:$_counted) ))',
);
final _single = RegExp(' (?:($_fractions) )?($_hourAlt)(?::(\\d\\d))? ?($_units)(?= )');
final _at = RegExp(r' at (\d{1,2})(?::(\d\d))?(?= )');
final _clock24 = RegExp(r' (\d{1,2}):(\d\d)(?= )');

final _fractions = _fractionMinutes.keys.join('|');

/// "saadhe " before an hour with no minutes of its own.
final _fraction = '(?:($_fractions) (?!\\d+:))?';
const _partOfDay =
    'subah|subha|savere|sawere|morning|dopahar|dopehar|dupahar|afternoon|shaam|sham|evening|raat|night';
final _partOfDayBefore = RegExp(' (?:$_partOfDay)(?: ko)?\$');

/// "4 se 5 shaam ko", not "2 se 3 shaam 5 baje".
final _partOfDayAfter = RegExp('^ (?:$_partOfDay)(?= )(?!(?: ko)?${_single.pattern})');

final _nightBefore = RegExp(r' (?:raat|night)(?: (?:ko|ke|mein|main|around|about|karib|kareeb|lagbhag))*$');
final _nightAfter = RegExp(r'^ (?:ko |at |ki )?(?:raat|night) ');

/// Words that turn nothing down, and greetings that say nothing about the
/// hour.
final _aside = RegExp(
  ' (?:koi (?:baat|dikkat|problem) nahin?|bh(?:oo|u)l[a-z]* (?:mat|nahin?)|(?:mat|nahin?) bh(?:oo|u)l[a-z]*|not forget|'
  'why not|good (?:morning|afternoon|evening|night))(?= )',
);

/// A time turned down: "4 baje nahi", "3 se 5 baje tak nahi", "not 4 pm".
final _timeOff = () {
  final time = '(?:(?:$_fractions) )?(?:$_hourAlt)(?::\\d\\d)?';
  final clock = '(?:$time ?(?:$_units)|at \\d{1,2}(?::\\d\\d)?|\\d{1,2}:\\d\\d)';
  final range = '$time(?: ?(?:$_units))? (?:se|to|till|until|and) $time(?: ?(?:$_units))?';
  return RegExp(
    ' (?:at |between |from )?(?:$range|$clock)(?: (?:tak|ko|to|toh|bhi|main|pe|par|is))? '
    '(?:nahin?|mat|not(?! (?:at )?(?:$_hourAlt)[ :]))(?= )'
    '| not $clock(?= )',
  );
}();

/// Days turned down: "aaj nahi", "kal aur parso nahi", "not on Friday".
final _dayOff = () {
  final day = '(?:\\d{1,2} )?(?:${_dayWords.join('|')})';
  final days = '$day(?: ko)?(?: (?:aur|ya|and|or) $day(?: ko)?)*';
  return RegExp(' $days (?:(?!$day )[a-z]+ )?(?:nahin?|mat|not(?! (?:on )?$day ))(?= )| not (?:on )?$days(?= )');
}();

final _negation = RegExp(' (?:nahin?|not|mat)(?= )');

int? _hourValue(String raw) => int.tryParse(raw) ?? _hourWords[raw];

enum _Half { none, morning, afternoon, evening, night }

_Half _halfOf(String p) {
  bool has(String w) => p.contains(' $w ');
  final halves = <_Half>[
    if (has('subah') || has('subha') || has('savere') || has('sawere') || has('morning')) _Half.morning,
    if (has('dopahar') || has('dopehar') || has('dupahar') || has('afternoon')) _Half.afternoon,
    if (has('shaam') || has('sham') || has('evening')) _Half.evening,
    if (has('raat') || has('night')) _Half.night,
  ];
  return halves.length == 1 ? halves.single : _Half.none;
}

/// Minutes after midnight, and whether am or pm was guessed. Null when the
/// numbers are not a time.
(int, bool)? _minutes(int hour, int minute, String? unit, _Half half) {
  if (minute < 0 || minute > 59 || hour < 0 || hour > 23) return null;
  if (hour >= 13) return unit == 'am' ? null : (hour * 60 + minute, false);
  if (hour == 0) return unit == 'pm' ? null : (minute, false);
  var h = hour;
  var guessed = false;
  if (unit == 'pm') {
    if (h != 12) h += 12;
  } else if (unit == 'am') {
    if (h == 12) h = 0;
  } else {
    switch (half) {
      case _Half.morning:
        if (h == 12) return null;
      case _Half.afternoon:
        if (h <= 6) h += 12;
      case _Half.evening:
        if (h != 12) h += 12;
      case _Half.night:
        // "raat 12 baje" is the midnight that ends the day.
        if (h >= 7) h += 12;
      case _Half.none:
        // A working hour: "4 baje" is 16:00, "10 baje" is 10:00.
        if (h <= 7) h += 12;
        guessed = h != 12;
    }
  }
  return (h * 60 + minute, guessed);
}

/// The first meeting or callback time in [text], read against [nowMs]
/// (IST). Null when no clock time is said: a day on its own ("kal tak")
/// is a due date, not a meeting.
MeetingTime? parseMeetingTime(String text, {required int nowMs}) {
  final p = _normalise(text)
      .replaceAll(_aside, ' /')
      .replaceAll(RegExp(' nahin? toh?(?= )'), ' |')
      .replaceAll(_timeOff, ' |')
      .replaceAll(_dayOff, ' |');
  final half = _halfOf(p);
  int? startMin, endMin;
  var guessed = false;
  RegExpMatch? used;

  // 12 is midnight only when "raat" is said with it: "raat ko flight hai,
  // kal 12 baje milte hain" is noon. Unless "raat" leads into it, the User
  // is asked to check.
  var twelveGuessed = false;
  _Half halfAt(RegExpMatch m, Set<int?> hours) {
    if (half != _Half.night || !hours.contains(12)) return half;
    if (_nightBefore.hasMatch(p.substring(0, m.start))) return half;
    twelveGuessed = true;
    return _nightAfter.hasMatch(p.substring(m.end)) ? half : _Half.none;
  }

  final r = _range.firstMatch(p);
  // With no "baje" or pm the two numbers can be a count ("2 se 3 carpenter
  // shaam 5 baje"), so a clock time said in the turn comes first, unless
  // "between", "from" or a part of the day is said right with the numbers.
  final bareRange = r != null &&
      (half != _Half.none || p.contains(' between ') || p.contains(' from ')) &&
      (r[0]!.startsWith(' between ') ||
          r[0]!.startsWith(' from ') ||
          _partOfDayBefore.hasMatch(p.substring(0, r.start)) ||
          _partOfDayAfter.hasMatch(p.substring(r.end)) ||
          !_single.hasMatch(p));
  if (r != null && (r[8] != null || r[4] != null || bareRange)) {
    final sh = _hourValue(r[2]!), eh = _hourValue(r[6]!);
    final unit = r[8] == 'am' || r[8] == 'pm' ? r[8] : null;
    if (sh != null && eh != null) {
      final said = unit == null ? halfAt(r, {sh, eh}) : half;
      // "subah 10 se 12 baje" ends at noon.
      final till = said == _Half.morning && eh == 12 ? _Half.none : said;
      final e = _minutes(eh, int.tryParse(r[7] ?? '') ?? 0, unit, till);
      final s = _minutes(sh, int.tryParse(r[3] ?? '') ?? 0, r[4] ?? unit, said);
      if (s != null && e != null) {
        var sm = s.$1 + (_fractionMinutes[r[1]] ?? 0), em = e.$1 + (_fractionMinutes[r[5]] ?? 0);
        // "11 se 1 baje": the end is after noon; "3 to 4 pm": the start is too.
        if (r[4] == null && unit != null && sm > em && sm - 12 * 60 < em && sm >= 12 * 60) sm -= 12 * 60;
        // "raat 11 se 1 baje" runs past midnight.
        if (said == _Half.night && em <= sm && em + 12 * 60 <= sm) em += 24 * 60;
        if (em <= sm && em + 12 * 60 < 24 * 60 && em + 12 * 60 > sm) em += 12 * 60;
        if (em > sm) {
          startMin = sm;
          endMin = em;
          guessed = s.$2 || e.$2 || twelveGuessed;
          used = r;
        }
      }
    }
  }
  if (startMin == null) {
    final m = _single.firstMatch(p);
    if (m != null) {
      final h = _hourValue(m[2]!);
      final unit = m[4] == 'am' || m[4] == 'pm' ? m[4] : null;
      final frac = m[1] == null ? 0 : _fractionMinutes[m[1]]!;
      if (h != null && !(m[1] != null && m[3] != null)) {
        final v = _minutes(h, int.tryParse(m[3] ?? '') ?? 0, unit, unit == null ? halfAt(m, {h}) : half);
        if (v != null) {
          startMin = v.$1 + frac;
          if (startMin < 0) startMin += 24 * 60;
          guessed = v.$2 || twelveGuessed;
          used = m;
        }
      }
    }
  }
  if (startMin == null) {
    // "at 11" or "14:30"; "at 20 bags" is not a time.
    final at = _at.firstMatch(p);
    final m = at != null && (at[2] != null || int.parse(at[1]!) <= 12) ? at : _clock24.firstMatch(p);
    if (m != null) {
      final h = int.parse(m[1]!);
      final v = _minutes(h, int.tryParse(m[2] ?? '') ?? 0, null, halfAt(m, {h}));
      if (v != null) {
        startMin = v.$1;
        guessed = v.$2 || twelveGuessed;
        used = m;
      }
    }
  }
  if (startMin == null || used == null) return null;

  // "aaj nahi, kal 4 baje": the day comes from the words around the time.
  // Check it when it was said further off, or when a "nahi" is left that
  // could be about this time ("main nahi aa paunga kal 4 baje").
  String cut(String s) => s.replaceAll(_negation, ' |');
  final near = cut(p.substring(0, used.start)).split('|').last + cut(p.substring(used.end)).split('|').first;
  // "Sun, 4 baje milte hain": listen, not Sunday.
  DateTime? dayIn(String s) => resolveDuePhrase(s.replaceAll(RegExp(r'\bsun\b'), ''), nowMs);
  final nearDay = dayIn(near);
  final day = nearDay ?? dayIn(p);
  // "15 December ko 4 baje mile the": a day that is over.
  if (day == null && (calendarDate(p, istDate(nowMs))?.isBefore(istDate(nowMs)) ?? false)) return null;
  final int start;
  if (day != null) {
    start = istDayTimeMs(day, startMin);
  } else {
    final today = istDayTimeMs(istDate(nowMs), startMin);
    start = today <= nowMs ? today + Duration.millisecondsPerDay : today;
  }
  final end = endMin == null ? null : start + (endMin - startMin) * Duration.millisecondsPerMinute;
  return MeetingTime(
    startMs: start,
    endMs: end,
    phrase: _phrase(p, used),
    halfGuessed: guessed,
    dayGuessed: nearDay == null || p.contains(_negation),
  );
}

/// A few words around the time ("kal 4 baje milte"), for the chip.
String _phrase(String p, RegExpMatch m) {
  final cut = RegExp('[|/]');
  final before = p.substring(0, m.start).split(cut).last.trim().split(' ');
  final after = p.substring(m.end).split(cut).first.trim().split(' ');
  final words = [
    ...before.skip(before.length > 2 ? before.length - 2 : 0),
    p.substring(m.start, m.end).trim(),
    ...after.take(2),
  ].where((w) => w.isNotEmpty);
  return words.join(' ');
}

/// Like [parseMeetingTime], but only when the words are about meeting or
/// talking again, or name a day: "kal 4 baje milte hain" and "Tuesday at
/// 11" count, "the 4 o'clock batch was late" does not.
MeetingTime? detectMeetingTime(String text, {required int nowMs}) {
  final p = _normalise(text);
  final intent = _intentWords.any((w) => p.contains(' $w ')) ||
      _dayWords.any((w) => p.contains(' $w ')) ||
      calendarDate(p, istDate(nowMs)) != null;
  if (!intent) return null;
  return parseMeetingTime(text, nowMs: nowMs);
}

/// Every meeting time in a call's turns, one per distinct start, in the
/// order they were said.
List<MeetingTime> meetingTimesIn(Iterable<String> turns, {required int nowMs}) {
  final out = <MeetingTime>[];
  for (final t in turns) {
    final m = detectMeetingTime(t, nowMs: nowMs);
    if (m != null && !out.any((x) => x.startMs == m.startMs)) out.add(m);
  }
  return out;
}
