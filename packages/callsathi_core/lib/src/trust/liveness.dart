/// The liveness challenge (FINAL_PLAN 6.4): four digits from
/// `Random.secure()` plus a colour word, repeated within 30 s.
library;

import 'dart:math' as math;

import '../dto/live.dart';
import '../retrieval/quote_words.dart' show cleanText;
import 'chips.dart';

/// Digit words in English, Hindi, Marathi and Tamil, in both scripts
/// (extends `challenge.py`'s DIGIT_WORD_MAP, which covers English and Hindi).
const digitWords = <String, int>{
  // English
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9,
  // Hindi / Hinglish (romanised, as challenge.py)
  'shunya': 0, 'ek': 1, 'do': 2, 'teen': 3, 'char': 4, 'chaar': 4, 'paanch': 5, 'panch': 5, 'chhe': 6, 'che': 6,
  'chhah': 6, 'saat': 7, 'sat': 7, 'aath': 8, 'ath': 8, 'nau': 9, 'no': 9,
  // Hindi (Devanagari)
  'शून्य': 0, 'एक': 1, 'दो': 2, 'तीन': 3, 'चार': 4, 'पांच': 5, 'पाँच': 5, 'छह': 6, 'छः': 6, 'छे': 6, 'सात': 7,
  'आठ': 8, 'नौ': 9,
  // Marathi (romanised and Devanagari)
  'don': 2, 'pach': 5, 'saha': 6, 'nava': 9,
  'दोन': 2, 'पाच': 5, 'सहा': 6, 'नऊ': 9,
  // Tamil (romanised)
  'poojyam': 0, 'pujyam': 0, 'onnu': 1, 'ondru': 1, 'onru': 1, 'rendu': 2, 'irandu': 2, 'moonu': 3, 'moondru': 3,
  'munru': 3, 'naalu': 4, 'nalu': 4, 'naangu': 4, 'nangu': 4, 'anju': 5, 'ainthu': 5, 'aindhu': 5, 'aaru': 6,
  'aru': 6, 'ezhu': 7, 'elu': 7, 'ettu': 8, 'onbathu': 9, 'ombodhu': 9, 'onpathu': 9,
  // Tamil (script)
  'பூஜ்ஜியம்': 0, 'ஒன்று': 1, 'ஒண்ணு': 1, 'இரண்டு': 2, 'ரெண்டு': 2, 'மூன்று': 3, 'மூணு': 3, 'நான்கு': 4,
  'நாலு': 4, 'ஐந்து': 5, 'அஞ்சு': 5, 'ஆறு': 6, 'ஏழு': 7, 'எட்டு': 8, 'ஒன்பது': 9,
};

/// Colour words: the English key, then every form we accept.
const colourForms = <String, List<String>>{
  'blue': ['blue', 'neela', 'nila', 'neeli', 'nili', 'nilaa', 'neelam', 'नीला', 'नीली', 'निळा', 'निळी', 'நீலம்'],
  'red': ['red', 'laal', 'lal', 'sivappu', 'shivappu', 'लाल', 'சிவப்பு'],
  'green': ['green', 'hara', 'hari', 'hirva', 'hirvi', 'pachai', 'pacchai', 'हरा', 'हरी', 'हिरवा', 'हिरवी', 'பச்சை'],
  'yellow': ['yellow', 'peela', 'pila', 'peeli', 'pivla', 'manjal', 'पीला', 'पीली', 'पिवळा', 'மஞ்சள்'],
  'white': ['white', 'safed', 'safaid', 'pandhra', 'vellai', 'सफ़ेद', 'सफेद', 'पांढरा', 'வெள்ளை'],
};

/// The word shown on screen per User language (`hi`, `mr`, `ta`, `en`).
const _displayColour = <String, Map<String, String>>{
  'hi': {'blue': 'neela', 'red': 'laal', 'green': 'hara', 'yellow': 'peela', 'white': 'safed'},
  'mr': {'blue': 'nila', 'red': 'laal', 'green': 'hirva', 'yellow': 'pivla', 'white': 'pandhra'},
  'ta': {'blue': 'neelam', 'red': 'sivappu', 'green': 'pachai', 'yellow': 'manjal', 'white': 'vellai'},
  'en': {'blue': 'blue', 'red': 'red', 'green': 'green', 'yellow': 'yellow', 'white': 'white'},
};

final _wordRe = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
const _devanagariDigits = '०१२३४५६७८९';

/// Spoken digits in order: digit words, numerals (Latin and Devanagari) and
/// glued numbers such as "4729" or "4-7-2-9".
List<int> extractDigits(String text) {
  final out = <int>[];
  for (final m in _wordRe.allMatches(text.toLowerCase())) {
    final w = m.group(0)!;
    final word = digitWords[w];
    if (word != null) {
      out.add(word);
      continue;
    }
    for (final ch in w.split('')) {
      final latin = int.tryParse(ch);
      if (latin != null) {
        out.add(latin);
      } else if (_devanagariDigits.contains(ch)) {
        out.add(_devanagariDigits.indexOf(ch));
      }
    }
  }
  return out;
}

/// Length of the longest common subsequence: how many expected digits were
/// heard in order.
int digitsInOrder(List<int> expected, List<int> heard) {
  final dp = List.generate(expected.length + 1, (_) => List<int>.filled(heard.length + 1, 0));
  for (var i = 1; i <= expected.length; i++) {
    for (var j = 1; j <= heard.length; j++) {
      dp[i][j] = expected[i - 1] == heard[j - 1] ? dp[i - 1][j - 1] + 1 : math.max(dp[i - 1][j], dp[i][j - 1]);
    }
  }
  return dp[expected.length][heard.length];
}

bool colourHeard(String colour, String text) {
  final forms = colourForms[colour] ?? const [];
  final words = {for (final m in _wordRe.allMatches(text.toLowerCase())) m.group(0)!};
  return forms.any((f) => words.contains(f) || (!_isAscii(f) && text.contains(f)));
}

bool _isAscii(String s) => s.codeUnits.every((c) => c < 128);

/// One challenge. It judges the transcript that follows it; the voice
/// condition comes from the caller (windows recorded during the response).
class LivenessChallenge {
  LivenessChallenge._({
    required this.digits,
    required this.colour,
    required this.colourWord,
    required this.startedAtMs,
    required this.manual,
  });

  static const timeoutMs = 30000;
  static const minDigitsInOrder = 3;

  /// Four digits 1-9 from [random] (default `Random.secure()`, never the
  /// seedable default generator) and a colour word in [language].
  factory LivenessChallenge.create({
    required int nowMs,
    math.Random? random,
    String language = 'hi',
    bool manual = false,
  }) {
    final r = random ?? math.Random.secure();
    final digits = List<int>.generate(4, (_) => 1 + r.nextInt(9));
    final colours = colourForms.keys.toList();
    final colour = colours[r.nextInt(colours.length)];
    final words = _displayColour[language] ?? _displayColour['hi']!;
    return LivenessChallenge._(
      digits: List.unmodifiable(digits),
      colour: colour,
      colourWord: words[colour]!,
      startedAtMs: nowMs,
      manual: manual,
    );
  }

  final List<int> digits;

  /// English key ("blue").
  final String colour;

  /// What the overlay shows ("neela").
  final String colourWord;
  final int startedAtMs;
  final bool manual;
  final List<int> _heardDigits = [];
  bool _heardColour = false;
  bool _userRead = false;
  int? _userReadAtMs;
  int? _responseDelayMs;
  LivenessStatus _status = LivenessStatus.pending;
  String? _detail;

  /// The first full match after the start has been heard. With no speaker
  /// labels it is taken as the User reading the challenge out.
  bool get userReadIt => _userRead;

  LivenessStatus get status => _status;
  bool get isPending => _status == LivenessStatus.pending;
  int get expiresAtMs => startedAtMs + timeoutMs;
  String? get detail => _detail;

  /// Time from the User's reading to the Other party's repeat, measured
  /// between the two final segments. Shown for information only (FINAL_PLAN
  /// 6.4 step 5): it is too noisy to decide on.
  int? get responseDelayMs => _responseDelayMs;

  LivenessView view() => LivenessView(
    digits: digits,
    colourWord: colourWord,
    status: _status,
    expiresAtMs: expiresAtMs,
    manual: manual,
    // Once the User's reading is heard, tell them to stop and listen: a
    // second reading by the User would count as the Other party's (M6).
    detail: _detail ?? (isPending && _userRead ? waitForThem : null),
  );

  static const waitForThem = 'Wait for them. Do not repeat it.';

  /// Feeds one final segment heard during the challenge. [aiVoice] is true
  /// when the windows recorded during the response read as `ai`.
  ///
  /// The stream has no speaker labels and the phone's mic hears both sides,
  /// so the first full match is the User reading it out. Only a second full
  /// match, in a later segment, is the Other party repeating it.
  LivenessStatus hear(String text, {required int nowMs, required bool aiVoice}) {
    if (!isPending || manual) return _status;
    if (nowMs >= expiresAtMs) return timeout(nowMs: nowMs, aiVoice: aiVoice);
    final seg = _Segment.parse(text, colour);
    _heardDigits.addAll(seg.digits);
    // One reading fits in twice the challenge; older digits are stale talk.
    if (_heardDigits.length > 2 * digits.length) {
      _heardDigits.removeRange(0, _heardDigits.length - 2 * digits.length);
    }
    _heardColour = _heardColour || seg.colour;
    final inOrder = digitsInOrder(digits, _heardDigits);
    final match = inOrder >= minDigitsInOrder && (_heardColour || inOrder == digits.length);
    if (match) {
      // Start over for the next reading; the rest of this segment is not used.
      _heardDigits.clear();
      _heardColour = false;
      if (!_userRead) {
        _userRead = true;
        _userReadAtMs = nowMs;
      } else {
        final delay = _responseDelayMs = math.max(0, nowMs - _userReadAtMs!);
        final after = 'Repeated it after ${_formatDelay(delay)}';
        _finish(
          aiVoice ? LivenessStatus.failed : LivenessStatus.passed,
          aiVoice ? '$after, but the voice sounds AI-made' : after,
        );
      }
    } else if (_userRead && seg.attempt) {
      // A real attempt after the User's reading that does not match.
      _finish(LivenessStatus.failed, 'Said different numbers');
    }
    return _status;
  }

  /// Call on every tick. Past 30 s: an `ai` voice fails it. Anything else
  /// (silence, weak audio, ordinary talk, only the User's reading) is
  /// Inconclusive. A wrong attempt has already failed in [hear].
  LivenessStatus timeout({required int nowMs, required bool aiVoice}) {
    if (!isPending || nowMs < expiresAtMs) return _status;
    if (manual) {
      _finish(LivenessStatus.inconclusive, 'No answer');
    } else if (aiVoice) {
      _finish(LivenessStatus.failed, 'The voice sounds AI-made');
    } else {
      _finish(LivenessStatus.inconclusive, _userRead ? 'Did not hear them repeat it' : 'Could not hear an answer');
    }
    return _status;
  }

  /// Saved contacts: the User taps "They repeated it" or "They didn't".
  /// An `ai` voice during the response still fails it.
  LivenessStatus manualResult({required bool repeated, required bool aiVoice}) {
    if (!isPending) return _status;
    if (!repeated) {
      _finish(LivenessStatus.failed, "They didn't repeat it");
    } else if (aiVoice) {
      _finish(LivenessStatus.failed, 'Repeated it, but the voice sounds AI-made');
    } else {
      _finish(LivenessStatus.passed, 'They repeated it');
    }
    return _status;
  }

  void cancel() {
    if (isPending) _finish(LivenessStatus.inconclusive, 'Stopped');
  }

  void _finish(LivenessStatus s, String detail) {
    _status = s;
    _detail = detail;
  }
}

/// "2.4 s": one decimal, for the response delay.
String _formatDelay(int ms) => '${(ms / 1000).toStringAsFixed(1)} s';

/// Romanised digit words that are also everyday Hinglish or English words
/// ("do" = give, "no", "ek" = a, "sat", "char", ...). They count as digits
/// only inside a run (see [_Segment]).
const ambiguousDigitWords = {
  'one',
  'ek',
  'do',
  'no',
  'sat',
  'che',
  'char',
  'ath',
  'don',
  'aru',
  'elu',
  'nava',
  'saha',
  'pach',
  'nalu',
};

/// One final segment, read for the challenge.
class _Segment {
  _Segment(this.digits, {required this.colour, required this.attempt});

  /// Digits that count: every digit inside a run, plus clear digits
  /// (numerals, unambiguous words) outside one.
  final List<int> digits;
  final bool colour;

  /// A real attempt: 4 digit-words close together, or the colour word plus
  /// at least 3. A run needs the colour word or one clear digit to count.
  final bool attempt;

  /// Digit words count as close together with at most this many other words
  /// between them.
  static const maxGap = 1;

  /// Numbers of ordinary talk. A challenge has four digits from 1 to 9, never
  /// "5,000", "10:30", "1245 baje", a year, a longer number or one with a 0.
  static final _ordinaryNumber = RegExp(
    r'\d{1,3}(?:,\d{2,3})+|\d{1,2}[:.]\d{2}(?!\d)|\d{3,4}(?=\s*(?:baje|बजे|[ap]m\b))|(?<!\d)(?:19|20)\d{2}(?!\d)|\d*0\d*|\d{5,}',
    caseSensitive: false,
  );

  factory _Segment.parse(String text, String colour) {
    final hasColour = colourHeard(colour, text);
    final need = hasColour ? LivenessChallenge.minDigitsInOrder : 4;
    final digits = [
      for (final run in _runs(text))
        for (final t in run)
          if (run.length >= need || !t.$2) t.$1,
    ];
    // Amounts, quantities, phone numbers and times are no attempt. Two words
    // in their place keep the numbers around them apart.
    var talk = cleanText(text);
    for (final c in ChipExtractor.extract(talk, nowMs: 0)) {
      talk = talk.replaceFirst(c.rawText, ' x x ');
    }
    // A run of only everyday words ("mujhe do din do, no no") is talk, not
    // an attempt: it may still match, but it never fails the challenge. More
    // than twice the digits is a phone number read out.
    final attempt = _runs(
      talk.replaceAll(_ordinaryNumber, ' x x '),
    ).any((run) => run.length >= need && run.length <= 8 && (hasColour || run.any((t) => !t.$2)));
    return _Segment(digits, colour: hasColour, attempt: attempt);
  }

  /// The digits of [text] that stand close together, each as (digit,
  /// ambiguous, word index).
  static List<List<(int, bool, int)>> _runs(String text) {
    final tokens = <(int, bool, int)>[];
    var index = 0;
    for (final m in _wordRe.allMatches(text.toLowerCase())) {
      final w = m.group(0)!;
      final word = digitWords[w];
      if (word != null) {
        tokens.add((word, ambiguousDigitWords.contains(w), index));
      } else {
        for (final ch in w.split('')) {
          final latin = int.tryParse(ch);
          if (latin != null) {
            tokens.add((latin, false, index));
          } else if (_devanagariDigits.contains(ch)) {
            tokens.add((_devanagariDigits.indexOf(ch), false, index));
          }
        }
      }
      index++;
    }
    final runs = <List<(int, bool, int)>>[];
    for (final t in tokens) {
      if (runs.isNotEmpty && t.$3 - runs.last.last.$3 - 1 <= maxGap) {
        runs.last.add(t);
      } else {
        runs.add([t]);
      }
    }
    return runs;
  }
}
