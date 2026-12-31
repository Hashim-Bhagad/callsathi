/// Display formatting for dates, offsets, amounts and numbers. Visible copy
/// only; never log what these produce.
library;

import 'package:callsathi_core/callsathi_core.dart' show DetailChip, EntityKind, LastQuote, LiveStats;
import 'package:callsathi_core/memory.dart' show isDateOnlyIst, istWallClock;
import 'package:intl/intl.dart';

import '../data/clock.dart';

final _rupees = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
final _rupeesPaise = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
final _dayMonth = DateFormat('d MMM');
final _time = DateFormat('HH:mm');
final _weekday = DateFormat('EEE d MMM');

/// ₹12,000 from paise, or ₹120.50 when there are paise: the amount is never
/// rounded to the rupee.
String formatPaise(int paise) =>
    paise % 100 == 0 ? _rupees.format(paise ~/ 100) : _rupeesPaise.format(paise / 100);

/// "3 Dec"
String formatDayMonth(int ms) => _dayMonth.format(DateTime.fromMillisecondsSinceEpoch(ms));

/// "Last time: ₹62 per sq ft, 14 Nov". Never who said it, or whether the new
/// price is better. A call from long ago carries its year.
String quoteWords(LastQuote q, {DateTime? now}) {
  return '${q.same ? 'Same as last time' : 'Last time'}: ${quotePrice(q, now: now)}';
}

/// "₹62 per sq ft, 14 Nov".
String quotePrice(LastQuote q, {DateTime? now}) {
  final unit = q.unit == null ? '' : ' per ${q.unit}';
  return '${formatPaise(q.amountPaise)}$unit, ${_quoteDay(q, now)}';
}

/// The overlay pill's short form: "Last: ₹62, 14 Nov".
String quoteShort(LastQuote q, {DateTime? now}) => 'Last: ${formatPaise(q.amountPaise)}, ${_quoteDay(q, now)}';

String _quoteDay(LastQuote q, DateTime? now) {
  final d = DateTime.fromMillisecondsSinceEpoch(q.calledAtMs);
  return (now ?? appNow()).difference(d).inDays > 300 ? DateFormat('d MMM yyyy').format(d) : formatDayMonth(q.calledAtMs);
}

/// What a detail chip shows and saves: the words as said, plus the day a
/// relative date means ("kal · 16 Dec"), so a saved Note still makes sense
/// next week.
String chipLabel(DetailChip c) {
  final iso = c.valueDate;
  final d = c.kind == EntityKind.date && iso != null ? DateTime.tryParse(iso) : null;
  if (d == null) return c.rawText;
  final day = _dayMonth.format(d);
  return c.rawText.trim().toLowerCase() == day.toLowerCase() ? c.rawText : '${c.rawText} · $day';
}

/// "Fri 6 Dec"
String formatWeekday(int ms) => _weekday.format(DateTime.fromMillisecondsSinceEpoch(ms));

/// "14:05"
String formatClock(int ms) => _time.format(DateTime.fromMillisecondsSinceEpoch(ms));

/// Calendar days from [from] to [to]. Counted in UTC, where every day has 24
/// hours: local midnights are 23 or 25 hours apart on the days clocks change.
int _daysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// "Today 14:05", "Yesterday 09:12", "3 Dec 18:40"
String formatWhen(int ms, {DateTime? now}) {
  final n = now ?? appNow();
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final diff = _daysBetween(d, n);
  final clock = _time.format(d);
  if (diff == 0) return 'Today $clock';
  if (diff == 1) return 'Yesterday $clock';
  return '${_dayMonth.format(d)} $clock';
}

/// The heading a day of calls goes under: "Today", "Yesterday", "Sat 12 Dec".
String formatDayHeading(int ms, {DateTime? now}) {
  final n = now ?? appNow();
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return switch (_daysBetween(d, n)) {
    0 => 'Today',
    1 => 'Yesterday',
    _ when d.year != n.year => DateFormat('EEE d MMM yyyy').format(d),
    _ => _weekday.format(d),
  };
}

/// A due day as people say it: "today", "tomorrow", "yesterday", else
/// "Fri 18 Dec". Lower case: it follows "Due" or "Was due".
///
/// Date-only due times are stored as the end of an IST day, so their calendar
/// day is read in IST rather than the phone's zone.
String formatDueDay(int ms, {DateTime? now}) {
  final n = now ?? appNow();
  final d = isDateOnlyIst(ms) ? istWallClock(ms) : DateTime.fromMillisecondsSinceEpoch(ms);
  return switch (_daysBetween(n, d)) {
    0 => 'today',
    1 => 'tomorrow',
    -1 => 'yesterday',
    _ => _weekday.format(d),
  };
}

/// Offset inside a call: "02:14" (or "1:02:14" past an hour).
String formatOffset(int ms) {
  final s = (ms / 1000).floor();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// Says "on the NPU" only when the provider really is the NPU (QNN HTP).
bool isNpuProvider(String provider) => RegExp('qnn|htp|npu', caseSensitive: false).hasMatch(provider);

/// "NPU, 69 ms": what ran the last voice check, and how long it took.
String? voiceCheckWords(LiveStats? s) => switch (s) {
  LiveStats(:final provider?, :final windowMs?) => '${isNpuProvider(provider) ? 'NPU' : 'CPU'}, $windowMs ms',
  _ => null,
};

/// "Audio sent to Sarvam so far: 1:12", counted, or "none". A part of a
/// second counts as one.
String? audioSentWords(LiveStats? s) => switch (s?.audioSentMs) {
  null => null,
  0 => 'Audio sent so far: none',
  final ms => 'Audio sent to Sarvam so far: ${formatDuration((ms / 1000).ceil())}',
};

/// "4:12" for a duration in seconds.
String formatDuration(int seconds) {
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// "+91 90045 21132" for an Indian E.164 number; other numbers unchanged.
String formatPhone(String e164) {
  if (e164.startsWith('+91') && e164.length == 13) {
    return '+91 ${e164.substring(3, 8)} ${e164.substring(8)}';
  }
  return e164;
}

/// "Raju · 3 Dec · 02:14"
String citationLabel(String personName, int callStartedAtMs, int tStartMs) =>
    '$personName · ${formatDayMonth(callStartedAtMs)} · ${formatOffset(tStartMs)}';
