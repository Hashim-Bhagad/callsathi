import 'package:callsathi/ui/format.dart';
import 'package:callsathi_core/callsathi_core.dart' show DetailChip, EntityKind;
import 'package:callsathi_core/memory.dart' show endOfIstDayMs;
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 15, 14, 30);
  int at(int day, [int hour = 18]) => DateTime(2026, 12, day, hour).millisecondsSinceEpoch;

  test('due days are said the way people say them', () {
    expect(formatDueDay(at(15), now: now), 'today');
    expect(formatDueDay(at(15, 9), now: now), 'today', reason: 'earlier today is still today');
    expect(formatDueDay(at(16), now: now), 'tomorrow');
    expect(formatDueDay(at(14), now: now), 'yesterday');
    expect(formatDueDay(at(18), now: now), 'Fri 18 Dec');
    expect(formatDueDay(at(1), now: now), 'Tue 1 Dec');
  });

  test('date-only IST due days keep their IST calendar day in every phone time zone', () {
    final dec30 = DateTime(2026, 12, 30, 20);
    final dec31 = endOfIstDayMs(DateTime.utc(2026, 12, 31));
    final jan2 = endOfIstDayMs(DateTime.utc(2027, 1, 2));
    expect(formatDueDay(dec31, now: dec30), 'tomorrow');
    expect(formatDueDay(dec31, now: DateTime(2026, 12, 31, 10)), 'today');
    expect(formatDueDay(jan2, now: dec30), 'Sat 2 Jan');
  });

  test('call times: today, yesterday, then the date', () {
    expect(formatWhen(at(15, 13), now: now), 'Today 13:00');
    expect(formatWhen(at(14, 9), now: now), 'Yesterday 09:00');
    expect(formatWhen(at(3, 18), now: now), '3 Dec 18:00');
  });

  test('a day of calls is headed Today, Yesterday, then its date', () {
    expect(formatDayHeading(at(15, 9), now: now), 'Today');
    expect(formatDayHeading(at(14, 23), now: now), 'Yesterday');
    expect(formatDayHeading(at(12), now: now), 'Sat 12 Dec');
    expect(formatDayHeading(DateTime(2025, 12, 31, 18).millisecondsSinceEpoch, now: now), 'Wed 31 Dec 2025');
  });

  // The days of this year whose local midnights are not 24 hours apart: none
  // on Indian time, so this runs only where clocks go forward and back.
  final changeDays = [
    for (var d = DateTime(2026); d.year == 2026; d = DateTime(d.year, d.month, d.day + 1))
      if (DateTime(d.year, d.month, d.day + 1).difference(d) != const Duration(hours: 24)) d,
  ];

  test(
    'day labels count calendar days when clocks go forward or back',
    skip: changeDays.isEmpty ? 'clocks never change in this time zone' : false,
    () {
      for (final change in changeDays) {
        int on(int days, int hour) => DateTime(change.year, change.month, change.day + days, hour).millisecondsSinceEpoch;
        final next = DateTime(change.year, change.month, change.day + 1, 12);
        expect(formatWhen(on(1, 9), now: next), 'Today 09:00', reason: '$change');
        expect(formatWhen(on(0, 18), now: next), 'Yesterday 18:00', reason: '$change');
        expect(formatWhen(on(-1, 18), now: next), '${formatDayMonth(on(-1, 18))} 18:00', reason: '$change');
        expect(formatDayHeading(on(0, 18), now: next), 'Yesterday', reason: '$change');
        expect(formatDayHeading(on(-1, 18), now: next), formatWeekday(on(-1, 18)), reason: '$change');

        final noon = DateTime(change.year, change.month, change.day, 12);
        expect(formatDueDay(on(0, 18), now: noon), 'today', reason: '$change');
        expect(formatDueDay(on(1, 9), now: noon), 'tomorrow', reason: '$change');
        expect(formatDueDay(on(0, 18), now: next), 'yesterday', reason: '$change');
        expect(formatDueDay(on(2, 9), now: noon), formatWeekday(on(2, 9)), reason: '$change');
      }
    },
  );

  test('offsets, durations and numbers', () {
    expect(formatOffset(134000), '02:14');
    expect(formatOffset(3734000), '1:02:14');
    expect(formatPhone('+919812345601'), '+91 98123 45601');
  });

  test('UI L4: amounts keep their paise, and whole rupees show none', () {
    expect(formatPaise(12050), '₹120.50');
    expect(formatPaise(12000), '₹120');
    expect(formatPaise(1200000), '₹12,000');
    expect(formatPaise(1250005), '₹12,500.05');
    expect(formatPaise(99), '₹0.99');
    expect(formatPaise(0), '₹0');
  });

  test('a relative date chip also says the day it means', () {
    expect(chipLabel(const DetailChip(kind: EntityKind.date, rawText: 'kal', valueDate: '2026-12-16')), 'kal · 16 Dec');
    expect(
      chipLabel(const DetailChip(kind: EntityKind.date, rawText: '5 tarikh', valueDate: '2027-01-05')),
      '5 tarikh · 5 Jan',
    );
    expect(chipLabel(const DetailChip(kind: EntityKind.date, rawText: '16 Dec', valueDate: '2026-12-16')), '16 Dec');
    expect(
      chipLabel(const DetailChip(kind: EntityKind.date, rawText: 'Friday')),
      'Friday',
      reason: 'unresolved',
    );
    expect(chipLabel(const DetailChip(kind: EntityKind.amount, rawText: '₹12,000', valueNum: 12000)), '₹12,000');
  });
}
