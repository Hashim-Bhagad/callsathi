/// Live detail chips by regex on final segments (FINAL_PLAN 2.2 "Detail
/// chips"): rupee amounts, number words ("barah hazaar"), units, phone
/// numbers and relative dates ("kal", "parso", "5 tarikh").
library;

import '../dto/dtos.dart';
import '../dto/enums.dart';

abstract final class ChipExtractor {
  static const _ist = Duration(hours: 5, minutes: 30);

  static final _rupee = RegExp(
    r'(?:₹|\brs\.?|\binr)\s?(\d[\d,]*(?:\.\d+)?)\s*(k|lakh|lac|crore|cr|hazaar|hazar|हज़ार|हजार|लाख)?'
    r'|\b(\d[\d,]*(?:\.\d+)?)\s*(k|lakh|lac|crore|cr|hazaar|hazar|हज़ार|हजार|लाख)?\s*(?:rupees|rupaye|rupaiye|rupee|rs\b|रुपये|रुपए|रुपया|ரூபாய்)',
    caseSensitive: false,
    unicode: true,
  );

  static final _unit = RegExp(
    r'\b(\d+(?:\.\d+)?)\s*(kg|kilo|kilos|gram|grams|gm|litre|litres|liter|liters|ltr|ton|tons|tonne|boxes|box|pieces|piece|pcs|dozen|bags|bag|bori|peti|packets|packet|cartons|carton|feet|ft|sq\s?ft|metres|metre|meters|meter|mtr|units|unit|bundles|bundle)\b',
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

  static const _numberWords = <String, int>{
    'ek': 1,
    'do': 2,
    'teen': 3,
    'char': 4,
    'chaar': 4,
    'paanch': 5,
    'panch': 5,
    'chhe': 6,
    'che': 6,
    'saat': 7,
    'aath': 8,
    'nau': 9,
    'das': 10,
    'gyarah': 11,
    'barah': 12,
    'baarah': 12,
    'terah': 13,
    'chaudah': 14,
    'pandrah': 15,
    'solah': 16,
    'satrah': 17,
    'atharah': 18,
    'unnis': 19,
    'bees': 20,
    'pachees': 25,
    'pachis': 25,
    'tees': 30,
    'chalis': 40,
    'chaalis': 40,
    'pachas': 50,
    'pachaas': 50,
    'sattar': 70,
    'assi': 80,
    'nabbe': 90,
    'dedh': 1,
    'dhai': 2,
    'sau': 100,
    'एक': 1,
    'दो': 2,
    'तीन': 3,
    'चार': 4,
    'पांच': 5,
    'पाँच': 5,
    'छह': 6,
    'सात': 7,
    'आठ': 8,
    'नौ': 9,
    'दस': 10,
    'बारह': 12,
    'पंद्रह': 15,
    'बीस': 20,
    'पच्चीस': 25,
    'तीस': 30,
    'चालीस': 40,
    'पचास': 50,
    'सौ': 100,
  };

  static const _multipliers = <String, int>{
    'sau': 100,
    'सौ': 100,
    'hazaar': 1000,
    'hazar': 1000,
    'hajar': 1000,
    'हज़ार': 1000,
    'हजार': 1000,
    'lakh': 100000,
    'lac': 100000,
    'लाख': 100000,
    'crore': 10000000,
    'करोड़': 10000000,
  };

  static final _wordRe = RegExp(r'[\p{L}\p{M}]+', unicode: true);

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
      final digits = (m.group(1) ?? m.group(3))!.replaceAll(',', '');
      final mult = _multiplierOf(m.group(2) ?? m.group(4));
      final v = num.tryParse(digits);
      chips.add(
        DetailChip(
          kind: EntityKind.amount,
          rawText: m.group(0)!.trim(),
          valueNum: v == null ? null : _clean(v * mult),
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
          valueNum: num.tryParse(m.group(1)!),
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
    for (final m in _wordRe.allMatches(text)) {
      final w = m.group(0)!.toLowerCase();
      if (!_relativeDays.containsKey(w) || !free(m.start, m.end)) continue;
      take(m.start, m.end);
      final off = _relativeDays[w];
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

  /// "barah hazaar" -> 12,000; "dedh lakh" -> 150,000. Needs a multiplier
  /// word so plain counting words are not chips.
  static Iterable<DetailChip> _numberWordAmounts(
    String text,
    int nowMs,
    bool Function(int, int) free,
    void Function(int, int) take,
  ) sync* {
    final words = _wordRe.allMatches(text).toList();
    var i = 0;
    while (i < words.length) {
      final start = i;
      var total = 0;
      var current = 0;
      var sawMultiplier = false;
      var fraction = 0.0;
      while (i < words.length) {
        final w = words[i].group(0)!.toLowerCase();
        final mult = _multipliers[w];
        final n = _numberWords[w];
        if (w == 'dedh') {
          fraction = 1.5;
        } else if (w == 'dhai') {
          fraction = 2.5;
        } else if (mult != null && (current > 0 || fraction > 0)) {
          final base = fraction > 0 ? fraction : current.toDouble();
          if (mult == 100) {
            current = (base * 100).round();
          } else {
            total += (base * mult).round();
            current = 0;
          }
          fraction = 0;
          sawMultiplier = true;
        } else if (n != null && mult == null) {
          current += n;
        } else {
          break;
        }
        i++;
      }
      if (i == start) {
        i++;
        continue;
      }
      total += current;
      if (sawMultiplier && total > 0) {
        final s = words[start].start, e = words[i - 1].end;
        if (free(s, e)) {
          take(s, e);
          yield DetailChip(
            kind: EntityKind.amount,
            rawText: text.substring(s, e),
            valueNum: total,
            unit: 'INR',
            tsMs: nowMs,
          );
        }
      }
    }
  }

  static int _multiplierOf(String? w) => w == null
      ? 1
      : switch (w.toLowerCase()) {
          'k' || 'hazaar' || 'hazar' || 'हज़ार' || 'हजार' => 1000,
          'lakh' || 'lac' || 'लाख' => 100000,
          'crore' || 'cr' => 10000000,
          _ => 1,
        };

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
