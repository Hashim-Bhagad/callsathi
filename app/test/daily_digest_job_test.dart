import 'package:callsathi/guard/daily_digest_job.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DailyDigestJob.isDue', () {
    test('not before 8 pm', () {
      expect(DailyDigestJob.isDue(DateTime(2026, 12, 15, 19, 59), null), isFalse);
    });

    test('from 8 pm until midnight, once a day', () {
      final eight = DateTime(2026, 12, 15, 20, 0);
      expect(DailyDigestJob.isDue(eight, null), isTrue);
      expect(DailyDigestJob.isDue(DateTime(2026, 12, 15, 23, 50), '2026-12-14'), isTrue);
      expect(DailyDigestJob.isDue(DateTime(2026, 12, 15, 21, 15), DailyDigestJob.dayKey(eight)), isFalse);
    });

    test('a late run after midnight does not post the next day early', () {
      expect(DailyDigestJob.isDue(DateTime(2026, 12, 16, 0, 20), '2026-12-15'), isFalse);
    });

    test('day keys are zero padded', () {
      expect(DailyDigestJob.dayKey(DateTime(2026, 1, 5)), '2026-01-05');
    });
  });
}
