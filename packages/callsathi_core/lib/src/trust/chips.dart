/// Live detail chips by regex on final segments (FINAL_PLAN 2.2 "Detail
/// chips"): rupee amounts, number words ("barah hazaar"), units, phone
/// numbers and relative dates ("kal", "parso", "5 tarikh").
library;

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../memory/values.dart'
    show amountScale, foreignMoney, isAmountWord, isFractionWord, isSixOrIs, isTimeUnit, isUnreadNumber, parseAmountPaise;
import '../retrieval/quote_words.dart' show startsWithUnit;

abstract final class ChipExtractor {
  static const _ist = Duration(hours: 5, minutes: 30);

  static const _scale =
      r'(?:k|lakhs?|lacs?|crores?|cr|hazaar|hazar|hajar|thousand|hundred|sau|ह(?:ज\u093C?|\u095B)ार|लाख|करो(?:ड\u093C?|\u095C)|सौ)(?![\p{L}\p{M}\p{N}])';

  /// "1 lakh 20 hazaar" is one amount.
  static const _sum = '\\d[\\d,]*(?:\\.\\d+)?(?:\\s*$_scale(?:\\s+\\d{1,2}\\s*$_scale)*)?';
  static final _rupee = RegExp(
    '(?:₹|\\brs\\.?|\\binr)\\s?($_sum)'
    '|\\b($_sum)\\s*(?:rupees|rupaye|rupaiye|rupee|rs\\b|रुपये|रुपए|रुपया|ரூபாய்)',
    caseSensitive: false,
    unicode: true,
  );
  static final _afterScale = RegExp('(?<![\\p{L}\\p{M}])$_scale\\s+\$', caseSensitive: false, unicode: true);
  static final _rangeAhead = RegExp('^\\s*(?:-|–|se\\b|to\\b)\\s*\\d[\\d.]*\\s*$_scale', caseSensitive: false, unicode: true);
  static final _hundredsAhead = RegExp(
    r'^\s+[1-9]\d\d(?=\s*(?:$|[.,!?;।](?!\d)|(?:ka|ke|ki|mein|hai|hoga|lagega|total|only|rs|rupees|rupaye|rupaiye)\b|रुपये|रुपए))',
    caseSensitive: false,
  );
  static final _nextTwoWords = RegExp(r'^\s+([\p{L}\p{M}]+)\s+([\p{L}\p{M}]+)', unicode: true);

  /// Whether the match is one piece of a longer amount: "paanch hazaar | 500
  /// rupaye", "₹5 lakh | pachas hazaar", "₹12 hazaar | 500", "₹2 | -3 lakh".
  static bool _isPiece(String text, RegExpMatch m) {
    if (m[1] == null) return _afterScale.hasMatch(text.substring(0, m.start));
    if (!RegExp(r'\D$').hasMatch(m[1]!)) return _rangeAhead.hasMatch(text.substring(m.end));
    if (_hundredsAhead.hasMatch(text.substring(m.end))) return true;
    final next = _nextTwoWords.firstMatch(text.substring(m.end));
    return next != null &&
        (isAmountWord(next[1]!) || isUnreadNumber(next[1]!)) &&
        !const {'aur', 'and'}.contains(next[1]!.toLowerCase()) &&
        amountScale(next[2]!) > 0;
  }

  static final _unit = RegExp(
    r'\b(?<!\d[.,])((?:\d{1,3}(?:,\d\d)*,\d{3}|\d+)(?:\.\d+)?)\s*(kg|kilo|kilos|gram|grams|gm|litre|litres|liter|liters|ltr|ton|tons|tonne|boxes|box|pieces|piece|pcs|dozen|bags|bag|bori|peti|packets|packet|cartons|carton|feet|ft|sq\s?ft|metres|metre|meters|meter|mtr|units|unit|bundles|bundle)\b',
    caseSensitive: false,
  );

  static final _phone = RegExp(r'(?<![\d+])(?:\+91[\s-]?|0)?[6-9]\d{4}[\s-]?\d{5}(?!\d)');

  static final _tarikh = RegExp(
    r'\b(\d{1,2})\s*(?:tarikh|tareekh|tarik|तारीख|तारिख|tarkhela|तारखेला|ஆம் தேதி|thethi)',
    caseSensitive: false,
    unicode: true,
  );

  /// Romanised and native words for relative days, with day offsets
  /// (null when the word is ambiguous, such as "kal": yesterday or tomorrow).
  static const _relativeDays = <String, int?>{
    'aaj': 0,
    'today': 0,
    'आज': 0,
    'இன்று': 0,
    'indru': 0,
    'tomorrow': 1,
    'udya': 1,
    'उद्या': 1,
    'naalai': 1,
    'nalaikku': 1,
    'நாளை': 1,
    'kal': null,
    'कल': null,
    'parso': null,
    'parson': null,
    'परसों': null,
    'parva': null,
    'परवा': null,
  };

  static const _englishNumbers = {
    'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten',
    'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen',
    'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety',
  };

  /// Numbers that are more often other words ("Raju ke saath", "paint tin").
  static const _everydayWords = {'saath', 'sath', 'tin'};
  static const _rupeeWords = {'rupees', 'rupaye', 'rupaiye', 'rupee', 'rs', 'रुपये', 'रुपए', 'रुपया'};

  static final _wordRe = RegExp(r'[\p{L}\p{M}]+', unicode: true);

  /// A word, or the words for the day after tomorrow as one.
  static final _dayRe = RegExp(
    r'(day[\s-]+after[\s-]+tomorrow(?!\p{L})|நாளை\s+மறு[\p{L}\p{M}]+)|[\p{L}\p{M}]+',
    caseSensitive: false,
    unicode: true,
  );
  static final _digitsOnly = RegExp(r'^\s*[\d\u0966-\u096F]+(?:\.[\d\u0966-\u096F]+)?\s*$');

  /// The "k" of "12k" is not a word.
  static int _scaleOf(String w) => const {'k', 'cr'}.contains(w) ? 0 : amountScale(w);

  /// Chips found in one final segment. [nowMs] resolves dates (IST).
  static List<DetailChip> extract(String text, {required int nowMs}) {
    final chips = <DetailChip>[];
    final taken = <(int, int)>[];
    bool free(int s, int e) => !taken.any((t) => s < t.$2 && t.$1 < e);
    void take(int s, int e) => taken.add((s, e));

    for (final m in _phone.allMatches(text)) {
      take(m.start, m.end);
      chips.add(DetailChip(kind: EntityKind.phone, rawText: m.group(0)!, tsMs: nowMs));
    }
    for (final m in _rupee.allMatches(text)) {
      if (!free(m.start, m.end)) continue;
      take(m.start, m.end);
      final paise = _isPiece(text, m) ? null : parseAmountPaise((m[1] ?? m[2])!);
      if (paise == null) continue;
      chips.add(
        DetailChip(
          kind: EntityKind.amount,
          rawText: m.group(0)!.trim(),
          valueNum: _clean(paise / 100),
          unit: 'INR',
          tsMs: nowMs,
        ),
      );
    }
    for (final m in _unit.allMatches(text)) {
      if (!free(m.start, m.end)) continue;
      take(m.start, m.end);
      chips.add(
        DetailChip(
          kind: EntityKind.quantity,
          rawText: m.group(0)!,
          valueNum: num.tryParse(m.group(1)!.replaceAll(',', '')),
          unit: m.group(2)!.toLowerCase(),
          tsMs: nowMs,
        ),
      );
    }
    chips.addAll(_numberWordAmounts(text, nowMs, free, take));

    final today = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).add(_ist);
    for (final m in _tarikh.allMatches(text)) {
      if (!free(m.start, m.end)) continue;
      take(m.start, m.end);
      final day = int.parse(m.group(1)!);
      chips.add(
        DetailChip(kind: EntityKind.date, rawText: m.group(0)!, valueDate: _nextDayOfMonth(today, day), tsMs: nowMs),
      );
    }
    for (final m in _dayRe.allMatches(text)) {
      final w = m.group(0)!.toLowerCase();
      if (m[1] == null && !_relativeDays.containsKey(w) || !free(m.start, m.end)) continue;
      take(m.start, m.end);
      final off = m[1] != null ? 2 : _relativeDays[w];
      chips.add(
        DetailChip(
          kind: EntityKind.date,
          rawText: m.group(0)!,
          valueDate: off == null ? null : _iso(today.add(Duration(days: off))),
          tsMs: nowMs,
        ),
      );
    }
    return chips;
  }

  /// "barah hazaar" -> 12,000; "saadhe teen hazaar" -> 3,500. Needs a
  /// multiplier word so plain counting words are not chips. Words that do not
  /// read as one amount ("das bees hazaar") give none.
  static Iterable<DetailChip> _numberWordAmounts(
    String text,
    int nowMs,
    bool Function(int, int) free,
    void Function(int, int) take,
  ) sync* {
    final matches = _wordRe.allMatches(text).toList();
    final words = [for (final m in matches) m.group(0)!.toLowerCase()];
    bool isMult(int i) => i < words.length && _scaleOf(words[i]) > 0;
    bool isRupee(int i) => i < words.length && _rupeeWords.contains(words[i]);
    bool hasPause(int i) => text.substring(matches[i - 1].end, matches[i].start).trim().isNotEmpty;

    // "aur" starts the next amount. English numbers join only when tied to a
    // multiplier or rupee word: "do hazaar two boxes" stays 2,000.
    bool isNumber(int i) {
      if (i >= words.length) return false;
      final w = words[i];
      if (isSixOrIs(w)) return isMult(i + 1) && !hasPause(i + 1);
      if (!isAmountWord(w) || const {'aur', 'and', 'k', 'cr'}.contains(w)) return false;
      if (_englishNumbers.contains(w)) {
        if (isMult(i + 1) && !hasPause(i + 1)) return true;
        if (i + 2 < words.length && _englishNumbers.contains(words[i + 1]) && isMult(i + 2) && !hasPause(i + 2)) {
          return true;
        }
        return isRupee(i + 1) && !hasPause(i + 1);
      }
      return !_everydayWords.contains(w) ||
          (isMult(i + 1) && !hasPause(i + 1)) ||
          isRupee(i + 1);
    }

    // "do hazaar saadhe gyarah baje" and "do hazaar. Bais tarikh ko": a
    // fraction or comma goes on with the amount only into a multiplier; a
    // sentence break ends it.
    bool goesOn(int i) {
      if (!isNumber(i)) return false;
      final gap = text.substring(matches[i - 1].end, matches[i].start).trim();
      if (gap.isNotEmpty && gap != ',') return false;
      if (isMult(i)) return gap.isEmpty;
      // "paanch hazaar do" (give), "paanch hazaar das din mein".
      if (const {'do', 'दो'}.contains(words[i]) && isMult(i - 1) && !isMult(i + 1) && !isRupee(i + 1)) return false;
      // "teen sau ek kilo", "paanch hazaar ek baar mein".
      if (const {'ek', 'एक'}.contains(words[i]) &&
          isMult(i - 1) &&
          i + 1 < words.length &&
          !hasPause(i + 1) &&
          !isMult(i + 1) &&
          !isRupee(i + 1) &&
          !const {'mein', 'me', 'में'}.contains(words[i + 1])) {
        return false;
      }
      if (i + 1 < words.length && isTimeUnit(words[i + 1]) && !hasPause(i + 1)) return false;
      return (gap.isEmpty && !isFractionWord(words[i])) || isMult(i + 1) || isMult(i + 2);
    }

    var i = 0;
    while (i < words.length) {
      final start = i++;
      if (isMult(start)) {
        // A bare multiplier ("total saath hazaar paanch sau", "kuch hazaar
        // paanch sau"): drop its connected tail instead of reading the tail
        // alone. "hazaar baar paanch sau" stops at "baar".
        while (i < words.length && goesOn(i)) {
          i++;
        }
        continue;
      }
      // "Raju ke saath hazaar baar": first in a run, "saath" is "with".
      if (!isNumber(start) || const {'saath', 'sath'}.contains(words[start])) continue;
      while (i < words.length && goesOn(i)) {
        i++;
      }
      // Digits or a word that was not read, then the rest of the same amount
      // ("do lakh 50 hazaar", "ek lakh pannas hazaar", "aath sau pannas
      // rupaye"): no chip rather than a part of it.
      final lastScale = _scaleOf(words[i - 1]);
      if (lastScale > 0 && i < words.length) {
        final digitTail = (isRupee(i) || isMult(i) && _scaleOf(words[i]) < lastScale) &&
            _digitsOnly.hasMatch(text.substring(matches[i - 1].end, matches[i].start));
        final unknownTail = !hasPause(i) &&
            !isRupee(i) &&
            (isUnreadNumber(words[i]) ||
                i + 1 < words.length && !hasPause(i + 1) && (isRupee(i + 1) || isMult(i + 1) && _scaleOf(words[i + 1]) < lastScale));
        if (digitTail || unknownTail) {
          i += digitTail ? 1 : 2;
          while (i < words.length && goesOn(i)) {
            i++;
          }
          continue;
        }
      }
      // "barah hazaar das bori ka": the ten is bags, not rupees.
      if (i < words.length &&
          i - start > 1 &&
          !isMult(i - 1) &&
          _scaleOf(words[i - 2]) >= 1000 &&
          !hasPause(i) &&
          startsWithUnit(words[i])) {
        continue;
      }
      if (i < words.length && !hasPause(i) && foreignMoney.hasMatch(words[i])) continue;
      // "one hundred percent", "two thousand pieces" are not money.
      if (!words.getRange(start, i).any((w) => _scaleOf(w) > 0 && !const {'hundred', 'thousand'}.contains(w))) continue;
      final s = matches[start].start, e = matches[i - 1].end;
      final paise = parseAmountPaise(text.substring(s, isRupee(i) ? matches[i].end : e));
      if (paise == null || !free(s, e)) continue;
      take(s, e);
      yield DetailChip(
        kind: EntityKind.amount,
        rawText: text.substring(s, e),
        valueNum: _clean(paise / 100),
        unit: 'INR',
        tsMs: nowMs,
      );
    }
  }

  static num _clean(num v) => v == v.roundToDouble() ? v.round() : v;

  static String? _nextDayOfMonth(DateTime today, int day) {
    if (day < 1 || day > 31) return null;
    var y = today.year, m = today.month;
    if (day < today.day) {
      m++;
      if (m > 12) {
        m = 1;
        y++;
      }
    }
    final last = DateTime.utc(y, m + 1, 0).day;
    return _iso(DateTime.utc(y, m, day > last ? last : day));
  }

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The same chip heard twice is shown once.
  static String key(DetailChip c) => '${c.kind.wire}|${c.valueNum ?? ''}|${c.valueDate ?? c.rawText.toLowerCase()}';
}
