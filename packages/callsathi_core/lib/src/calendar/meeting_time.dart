/// Meeting and callback times said on a call, in Hindi, Hinglish or
/// English: "kal 4 baje milte hain", "कल चार बजे", "parso subah 11 baje",
/// "Tuesday at 11", "Friday 3 to 4 pm", "kal 3 se 5 baje".
///
/// Days come from [resolveDuePhrase] (the Promise rules), so "kal" is
/// tomorrow. Times are read in IST.
library;

import '../memory/values.dart' show asciiDigits, istDate, istDayTimeMs, resolveDuePhrase;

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

  /// No day was said: the next time this clock time comes round.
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
  var s = asciiDigits(text).replaceAllMapped(
    RegExp(r'[\p{L}\p{M}]+', unicode: true),
    (m) => _devanagari[m[0]!] ?? m[0]!.toLowerCase(),
  );
  // "4.30 pm" is a time; "12.50 rupees" is not.
  s = s.replaceAllMapped(
    RegExp(r'(\d)\.(\d\d)(?=\s*(?:am|pm|a\.m|p\.m|baje|bje))'),
    (m) => '${m[1]}:${m[2]}',
  );
  s = s.replaceAll(RegExp(r'(?<=\d)\s*[-–]\s*(?=\d)'), ' to ');
  s = s.replaceAll(RegExp(r'a\.m\.?'), 'am').replaceAll(RegExp(r'p\.m\.?'), 'pm');
  s = s.replaceAll(RegExp(r"o'clock"), 'oclock');
  s = s.replaceAll(RegExp(r'[^a-z0-9: ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  // "4pm", "11am": the unit as its own word.
  s = s.replaceAllMapped(RegExp(r'(\d)(am|pm)\b'), (m) => '${m[1]} ${m[2]}');
  return ' $s ';
}

const _hourAlt =
    r'\d{1,2}|ek|do|teen|chaar|char|paanch|panch|chhah|chhe|che|saat|aath|nau|das|gyaarah|gyarah|baarah|barah|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve';
const _units = r'baje|bje|bajey|baj|oclock|o clock|am|pm';

final _range = RegExp(
  ' (?:between |from )?($_hourAlt)(?::(\\d\\d))? ?(am|pm)? (?:se|to|till|until|and) ($_hourAlt)(?::(\\d\\d))? ?($_units)?(?= )',
);
final _single = RegExp(' (?:(saadhe|sadhe|saade|sade|sava|sawa|paune) )?($_hourAlt)(?::(\\d\\d))? ?($_units)(?= )');
final _at = RegExp(r' at (\d{1,2})(?::(\d\d))?(?= )');
final _clock24 = RegExp(r' (\d{1,2}):(\d\d)(?= )');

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
        if (h >= 7 && h != 12) h += 12;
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
  final p = _normalise(text);
  final half = _halfOf(p);
  int? startMin, endMin;
  var guessed = false;
  RegExpMatch? used;

  final r = _range.firstMatch(p);
  if (r != null && (r[6] != null || r[3] != null || half != _Half.none || p.contains(' between ') || p.contains(' from '))) {
    final sh = _hourValue(r[1]!), eh = _hourValue(r[4]!);
    final unit = r[6] == 'am' || r[6] == 'pm' ? r[6] : null;
    if (sh != null && eh != null) {
      final e = _minutes(eh, int.tryParse(r[5] ?? '') ?? 0, unit, half);
      final s = _minutes(sh, int.tryParse(r[2] ?? '') ?? 0, r[3] ?? unit, half);
      if (s != null && e != null) {
        var sm = s.$1, em = e.$1;
        // "11 se 1 baje": the end is after noon; "3 to 4 pm": the start is too.
        if (r[3] == null && unit != null && sm > em && sm - 12 * 60 < em && sm >= 12 * 60) sm -= 12 * 60;
        if (em <= sm && em + 12 * 60 < 24 * 60 && em + 12 * 60 > sm) em += 12 * 60;
        if (em > sm) {
          startMin = sm;
          endMin = em;
          guessed = s.$2 || e.$2;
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
        final v = _minutes(h, int.tryParse(m[3] ?? '') ?? 0, unit, half);
        if (v != null) {
          startMin = (v.$1 + frac) % (24 * 60);
          guessed = v.$2;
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
      final v = _minutes(int.parse(m[1]!), int.tryParse(m[2] ?? '') ?? 0, null, half);
      if (v != null) {
        startMin = v.$1;
        guessed = v.$2;
        used = m;
      }
    }
  }
  if (startMin == null || used == null) return null;

  final day = resolveDuePhrase(p, nowMs);
  var start = 0;
  var dayGuessed = false;
  if (day != null) {
    start = istDayTimeMs(day, startMin);
  } else {
    final today = istDayTimeMs(istDate(nowMs), startMin);
    start = today <= nowMs ? today + Duration.millisecondsPerDay : today;
    dayGuessed = true;
  }
  final end = endMin == null ? null : start + (endMin - startMin) * Duration.millisecondsPerMinute;
  return MeetingTime(
    startMs: start,
    endMs: end,
    phrase: _phrase(p, used),
    halfGuessed: guessed,
    dayGuessed: dayGuessed,
  );
}

/// A few words around the time ("kal 4 baje milte"), for the chip.
String _phrase(String p, RegExpMatch m) {
  final before = p.substring(0, m.start).trim().split(' ');
  final after = p.substring(m.end).trim().split(' ');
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
  final intent = _intentWords.any((w) => p.contains(' $w ')) || _dayWords.any((w) => p.contains(' $w '));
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
