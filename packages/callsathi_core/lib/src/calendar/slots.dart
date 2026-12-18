/// Free or busy, and free slots to suggest, read from the User's own
/// calendar on the phone. All times are IST wall-clock.
library;

import 'package:intl/intl.dart';

import '../memory/values.dart' show istDate, istDayTimeMs, istWallClock;
import 'device_calendar.dart';

/// The hours suggestions come from (a setting). Default 9:00 to 19:00,
/// Monday to Saturday, in 30-minute steps.
class WorkHours {
  const WorkHours({
    this.startMinutes = 9 * 60,
    this.endMinutes = 19 * 60,
    this.stepMinutes = 30,
    this.workDays = const {1, 2, 3, 4, 5, 6},
  });

  final int startMinutes;
  final int endMinutes;
  final int stepMinutes;

  /// DateTime.monday (1) to DateTime.sunday (7).
  final Set<int> workDays;

  bool get isValid => startMinutes >= 0 && endMinutes <= 24 * 60 && endMinutes > startMinutes && stepMinutes > 0;

  WorkHours copyWith({int? startMinutes, int? endMinutes}) => WorkHours(
        startMinutes: startMinutes ?? this.startMinutes,
        endMinutes: endMinutes ?? this.endMinutes,
        stepMinutes: stepMinutes,
        workDays: workDays,
      );

  Map<String, Object?> toJson() =>
      {'start': startMinutes, 'end': endMinutes, 'step': stepMinutes, 'days': workDays.toList()..sort()};

  factory WorkHours.fromJson(Map<String, Object?>? j) {
    if (j == null) return const WorkHours();
    final h = WorkHours(
      startMinutes: (j['start'] as num?)?.toInt() ?? 9 * 60,
      endMinutes: (j['end'] as num?)?.toInt() ?? 19 * 60,
      stepMinutes: (j['step'] as num?)?.toInt() ?? 30,
      workDays: {for (final d in (j['days'] as List?) ?? const [1, 2, 3, 4, 5, 6]) (d as num).toInt()},
    );
    return h.isValid ? h : const WorkHours();
  }
}

/// "Free", or "Busy: " and the first clashing event's title.
class SlotCheck {
  const SlotCheck(this.clashes);
  final List<BusyBlock> clashes;
  bool get free => clashes.isEmpty;

  String get label {
    if (free) return 'Free';
    final title = clashes.first.title?.trim();
    return title == null || title.isEmpty ? 'Busy' : 'Busy: $title';
  }
}

/// All-day events (birthdays, holidays) do not block a time.
List<BusyBlock> _timed(Iterable<BusyBlock> busy) => [for (final b in busy) if (!b.allDay) b];

SlotCheck checkSlot(Iterable<BusyBlock> busy, int startMs, int endMs) =>
    SlotCheck([for (final b in _timed(busy)) if (b.overlaps(startMs, endMs)) b]);

/// Free [length] slots on working days, from [afterMs] on, in [hours]
/// steps. Each slot starts at least [minGap] after the one before, with at
/// most [perDay] a day, so "Tue 11:00, Tue 16:30, Wed 10:00" rather than
/// three in a row. Looks at most [maxDays] days ahead.
List<int> freeSlots(
  Iterable<BusyBlock> busy, {
  required int afterMs,
  required WorkHours hours,
  Duration length = const Duration(minutes: 30),
  int count = 3,
  Duration minGap = const Duration(minutes: 90),
  int perDay = 2,
  int maxDays = 7,
}) {
  final blocks = _timed(busy);
  final out = <int>[];
  final step = hours.stepMinutes;
  var day = istDate(afterMs);
  for (var d = 0; d < maxDays && out.length < count; d++, day = DateTime.utc(day.year, day.month, day.day + 1)) {
    if (!hours.workDays.contains(day.weekday)) continue;
    var today = 0;
    for (var m = hours.startMinutes; m + length.inMinutes <= hours.endMinutes; m += step) {
      final start = istDayTimeMs(day, m);
      if (start < afterMs) continue;
      if (out.isNotEmpty && start - out.last < minGap.inMilliseconds) continue;
      final end = start + length.inMilliseconds;
      if (blocks.any((b) => b.overlaps(start, end))) continue;
      out.add(start);
      if (++today >= perDay || out.length >= count) break;
    }
  }
  return out;
}

/// When [startMs] is busy: the next free slots that day after it, then on
/// the next working day (2 or 3 in all).
List<int> alternativeSlots(
  Iterable<BusyBlock> busy, {
  required int startMs,
  required int endMs,
  required WorkHours hours,
  int nowMs = 0,
  int count = 3,
}) {
  final length = Duration(milliseconds: endMs - startMs);
  final from = startMs > nowMs ? startMs : nowMs;
  return freeSlots(
    busy,
    afterMs: from,
    hours: hours,
    length: length.inMinutes <= 0 ? const Duration(minutes: 30) : length,
    count: count,
    minGap: Duration(minutes: hours.stepMinutes),
    perDay: count,
    // That day and the next working day: at most a weekend between them.
    maxDays: 4,
  );
}

/// Free stretches inside [fromMs, toMs): what "Am I free Friday afternoon?"
/// answers with.
List<(int, int)> freeRanges(Iterable<BusyBlock> busy, int fromMs, int toMs) {
  final blocks = [for (final b in _timed(busy)) if (b.overlaps(fromMs, toMs)) b]
    ..sort((a, b) => a.startMs.compareTo(b.startMs));
  final out = <(int, int)>[];
  var cursor = fromMs;
  for (final b in blocks) {
    if (b.startMs > cursor) out.add((cursor, b.startMs));
    if (b.endMs > cursor) cursor = b.endMs;
  }
  if (cursor < toMs) out.add((cursor, toMs));
  return out;
}

/// "Tue 11:00"
String slotLabel(int ms) => '${DateFormat('EEE', 'en_US').format(istWallClock(ms))} ${clockLabel(ms)}';

/// "16:30"
String clockLabel(int ms) => DateFormat('HH:mm', 'en_US').format(istWallClock(ms));

/// The WhatsApp-ready line: "I'm free Tue 11:00, Tue 16:30 or Wed 10:00."
/// Null when there is no slot to offer.
String? freeTimesLine(List<int> slots) {
  if (slots.isEmpty) return null;
  final labels = [for (final s in slots) slotLabel(s)];
  final joined = labels.length == 1
      ? labels.single
      : '${labels.sublist(0, labels.length - 1).join(', ')} or ${labels.last}';
  return "I'm free $joined.";
}
