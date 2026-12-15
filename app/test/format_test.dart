import 'package:callsathi/ui/format.dart';
import 'package:callsathi_core/callsathi_core.dart' show DetailChip, EntityKind;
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

  test('call times: today, yesterday, then the date', () {
    expect(formatWhen(at(15, 13), now: now), 'Today 13:00');
    expect(formatWhen(at(14, 9), now: now), 'Yesterday 09:00');
    expect(formatWhen(at(3, 18), now: now), '3 Dec 18:00');
  });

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
