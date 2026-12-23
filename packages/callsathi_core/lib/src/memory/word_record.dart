/// "Zubaan": whether the dates a Person gave were kept. Counted only from
/// dated Promises owed to the User that the User has marked done, so every
/// number can be traced to a call. A count, never a rating.
library;

import 'database.dart';
import 'values.dart';

/// A Person's last few dated Promises to the User.
class WordRecord {
  const WordRecord({required this.known, required this.late, required this.usualDaysLate});

  /// How many of the latest dated Promises have a known outcome (at most [window]).
  final int known;
  final int late;

  /// The middle value of the late ones, in days. 0 when none was late.
  final int usualDaysLate;

  int get onTime => known - late;

  /// Fewer than this says nothing about anyone.
  static const minKnown = 3;
  static const window = 5;

  bool get enough => known >= minKnown;

  /// Late at least twice, and at least half the time.
  bool get oftenLate => enough && late >= 2 && late * 2 >= known;

  /// "Late on 4 of the last 5 dates, usually by 3 days" or "Kept 5 of the
  /// last 5 dates".
  String get line => late == 0 || !oftenLate
      ? 'Kept $onTime of the last $known dates'
      : 'Late on $late of the last $known dates, usually by ${days(usualDaysLate)}';

  static String days(int n) => n == 1 ? '1 day' : '$n days';
}

/// Null when no outcome is known yet.
WordRecord? wordRecordFor(MemoryDatabase m, int personId) {
  final rows = m.db.select(
    'SELECT o.days_late FROM promise_outcome o JOIN promise p ON p.id = o.promise_id JOIN call c ON c.id = p.call_id '
    "WHERE p.person_id = ? AND p.owed_by = 'other' AND p.status = 'done' AND p.due_at IS NOT NULL AND c.is_replay = 0 "
    'ORDER BY p.due_at DESC, p.id DESC LIMIT ?',
    [personId, WordRecord.window],
  );
  if (rows.isEmpty) return null;
  final late = [
    for (final r in rows)
      if (r['days_late'] as int > 0) r['days_late'] as int,
  ]..sort();
  return WordRecord(
    known: rows.length,
    late: late.length,
    usualDaysLate: late.isEmpty ? 0 : late[(late.length - 1) ~/ 2],
  );
}

/// How many days after [dueAt] (an IST day) [atMs] falls; 0 on or before it.
int daysLate(int dueAt, int atMs) {
  final d = istDate(atMs).difference(istDate(dueAt)).inDays;
  return d < 0 ? 0 : d;
}

/// Called when the User marks a Promise done. One owed to the User and not
/// yet past its due day was kept: nothing to ask. Returns true when it was
/// overdue, so the app asks "Did it come on time?".
bool settleOutcome(MemoryDatabase m, int promiseId, int nowMs) {
  final rows = m.db.select("SELECT due_at FROM promise WHERE id = ? AND owed_by = 'other' AND status = 'done'", [promiseId]);
  final due = rows.isEmpty ? null : rows.first['due_at'] as int?;
  if (due == null) return false;
  if (daysLate(due, nowMs) > 0) return true;
  _write(m, promiseId, 0, 'auto', nowMs);
  return false;
}

/// The User's answer to "Did it come on time?".
void recordOutcome(MemoryDatabase m, int promiseId, {required int late, required int nowMs}) {
  final ok = m.db.select("SELECT 1 FROM promise WHERE id = ? AND status = 'done'", [promiseId]);
  if (ok.isNotEmpty) _write(m, promiseId, late < 0 ? 0 : late, 'user', nowMs);
}

void _write(MemoryDatabase m, int id, int late, String source, int nowMs) => m.db.execute(
  'INSERT INTO promise_outcome(promise_id, days_late, source, decided_at) VALUES (?, ?, ?, ?) '
  'ON CONFLICT(promise_id) DO UPDATE SET days_late = excluded.days_late, source = excluded.source, '
  'decided_at = excluded.decided_at',
  [id, late, source, nowMs],
);
