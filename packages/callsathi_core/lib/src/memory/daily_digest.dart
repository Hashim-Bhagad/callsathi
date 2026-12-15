/// The 8 pm daily digest (SPEC story 85): who called today, what the User
/// owes that is overdue or due by tomorrow, and what is owed to the User by
/// tomorrow. Query-only and plain Dart; the app posts the notification.
///
/// "Today" is the local calendar day of `nowMs + utcOffset`. Sample and
/// replay Calls (and the Promises they produced) are left out. Private
/// people never have rows, so they need no special case.
library;

import 'package:intl/intl.dart';

import '../dto/enums.dart';
import 'database.dart';
import 'models.dart';
import 'tasks.dart' show firmPromiseConfidence;
import 'values.dart';

/// Names listed in the "Called:" line before "+N more".
const int digestMaxNames = 3;

/// Promise lines listed per side before a "+N more" line.
const int digestMaxPromiseLines = 3;

/// When a Promise falls due, relative to the digest's day.
enum DigestDue { overdue, today, tomorrow }

/// One Promise line in the digest.
class DigestPromiseLine {
  const DigestPromiseLine({required this.promise, required this.due, required this.line});
  final PromiseRow promise;
  final DigestDue due;

  /// "You owe Ramesh Tiles: Send the advance (₹5,000) · overdue, Dec 12"
  final String line;
}

/// An immutable digest. [body] is ready to show line by line.
class DailyDigest {
  const DailyDigest({
    required this.title,
    required this.body,
    required this.callCount,
    required this.peopleCount,
    required this.youOwe,
    required this.owedToYou,
    this.laterYouOwe = 0,
    this.laterOwedToYou = 0,
  });

  /// "Today: 4 calls · You owe 2 by tomorrow (1 overdue) · Owed to you 1"
  final String title;
  final List<String> body;

  /// Calls today (all directions, missed included).
  final int callCount;

  /// Distinct People who called or were called today.
  final int peopleCount;

  /// Open firm Promises the User owes: overdue, due today or due tomorrow.
  final List<DigestPromiseLine> youOwe;

  /// Open firm Promises owed to the User, due today or tomorrow.
  final List<DigestPromiseLine> owedToYou;

  /// Other open firm Promises: no due date, or due after tomorrow. Shown as
  /// one "Also open" line; they never trigger a digest on their own.
  final int laterYouOwe;
  final int laterOwedToYou;

  int get youOweCount => youOwe.length;
  int get overdueCount => youOwe.where((p) => p.due == DigestDue.overdue).length;
  int get owedToYouCount => owedToYou.length;
}

/// Unix ms of local midnight starting the calendar day that holds [nowMs].
int localDayStartMs(int nowMs, Duration utcOffset) {
  final w = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).add(utcOffset);
  return DateTime.utc(w.year, w.month, w.day).subtract(utcOffset).millisecondsSinceEpoch;
}

/// The digest for the local day of [nowMs], or null when there is nothing to
/// report (no Calls today and nothing pending or due), so no empty
/// notification is posted.
DailyDigest? composeDailyDigest(MemoryDatabase m, {required int nowMs, required Duration utcOffset}) {
  const dayMs = Duration.millisecondsPerDay;
  final dayStart = localDayStartMs(nowMs, utcOffset);
  final tomorrowStart = dayStart + dayMs;
  final tomorrowEnd = tomorrowStart + dayMs;

  // Calls today, newest first, with their Person.
  final calls = m.db.select(
    'SELECT c.person_id, c.e164, p.* FROM call c JOIN person p ON p.id = c.person_id '
    'WHERE c.started_at >= ? AND c.started_at < ? AND c.is_sample = 0 AND c.is_replay = 0 '
    'ORDER BY c.started_at DESC, c.id DESC',
    [dayStart, tomorrowStart],
  );
  final names = <String>[];
  final seen = <int>{};
  for (final r in calls) {
    if (!seen.add(r['person_id'] as int)) continue;
    final p = PersonRow.fromRow(r);
    names.add(!p.hasShowableName && p.role == null ? r['e164'] as String : p.label);
  }

  // Open firm Promises from real Calls, due before the end of tomorrow.
  final rows = m.db.select(
    'SELECT pr.* FROM promise pr JOIN call c ON c.id = pr.call_id '
    "WHERE pr.status = 'open' AND (pr.confidence >= ? OR pr.user_confirmed = 1) "
    'AND pr.due_at IS NOT NULL AND pr.due_at < ? AND c.is_sample = 0 AND c.is_replay = 0 '
    'ORDER BY pr.due_at, pr.id',
    [firmPromiseConfidence, tomorrowEnd],
  );
  final youOwe = <DigestPromiseLine>[];
  final owedToYou = <DigestPromiseLine>[];
  for (final r in rows) {
    final pr = PromiseRow.fromRow(r);
    final due = pr.dueAt! < dayStart
        ? DigestDue.overdue
        : pr.dueAt! < tomorrowStart
            ? DigestDue.today
            : DigestDue.tomorrow;
    final who = _personLabel(m, pr.personId);
    if (pr.owedBy == OwedBy.user) {
      youOwe.add(DigestPromiseLine(promise: pr, due: due, line: 'You owe $who: ${_what(pr)} · ${_dueText(due, pr.dueAt!, utcOffset)}'));
    } else if (due != DigestDue.overdue) {
      owedToYou.add(DigestPromiseLine(promise: pr, due: due, line: '$who owes you: ${_what(pr)} · ${_dueText(due, pr.dueAt!, utcOffset)}'));
    }
  }

  if (calls.isEmpty && youOwe.isEmpty && owedToYou.isEmpty) return null;

  // Everything else still open (undated, or due later): counted, not listed.
  final later = m.db.select(
    'SELECT pr.owed_by AS owed_by, COUNT(*) AS n FROM promise pr JOIN call c ON c.id = pr.call_id '
    "WHERE pr.status = 'open' AND (pr.confidence >= ? OR pr.user_confirmed = 1) "
    'AND (pr.due_at IS NULL OR pr.due_at >= ?) AND c.is_sample = 0 AND c.is_replay = 0 '
    'GROUP BY pr.owed_by',
    [firmPromiseConfidence, tomorrowEnd],
  );
  var laterYouOwe = 0;
  var laterOwedToYou = 0;
  for (final r in later) {
    if (r['owed_by'] == OwedBy.user.wire) {
      laterYouOwe = r['n'] as int;
    } else {
      laterOwedToYou = r['n'] as int;
    }
  }

  final callCount = calls.length;
  final overdue = youOwe.where((p) => p.due == DigestDue.overdue).length;
  final title = [
    callCount == 0 ? 'Today: no calls' : 'Today: $callCount ${callCount == 1 ? 'call' : 'calls'}',
    if (youOwe.isNotEmpty) 'You owe ${youOwe.length} by tomorrow${overdue == 0 ? '' : ' ($overdue overdue)'}',
    if (owedToYou.isNotEmpty) 'Owed to you ${owedToYou.length}',
  ].join(' · ');

  final body = <String>[
    if (names.isNotEmpty)
      'Called: ${names.take(digestMaxNames).join(', ')}'
          '${names.length > digestMaxNames ? ' +${names.length - digestMaxNames} more' : ''}',
    ..._capped(youOwe),
    ..._capped(owedToYou),
    if (laterYouOwe + laterOwedToYou > 0)
      'Also open, no date or later: ${[
        if (laterYouOwe > 0) '$laterYouOwe you owe',
        if (laterOwedToYou > 0) '$laterOwedToYou owed to you',
      ].join(', ')}',
  ];

  return DailyDigest(
    title: title,
    body: List.unmodifiable(body),
    callCount: callCount,
    peopleCount: names.length,
    youOwe: List.unmodifiable(youOwe),
    owedToYou: List.unmodifiable(owedToYou),
    laterYouOwe: laterYouOwe,
    laterOwedToYou: laterOwedToYou,
  );
}

List<String> _capped(List<DigestPromiseLine> ps) => [
      for (final p in ps.take(digestMaxPromiseLines)) p.line,
      if (ps.length > digestMaxPromiseLines) '+${ps.length - digestMaxPromiseLines} more',
    ];

String _personLabel(MemoryDatabase m, int personId) {
  final r = m.db.select('SELECT * FROM person WHERE id = ?', [personId]);
  if (r.isEmpty) return 'Unsaved number';
  return PersonRow.fromRow(r.first).label;
}

/// The Promise text, with its amount when the text does not already say it.
String _what(PromiseRow p) {
  if (p.amountPaise == null) return p.what;
  final amount = formatRupees(p.amountPaise!);
  return p.what.contains(amount) ? p.what : '${p.what} ($amount)';
}

String _dueText(DigestDue due, int dueAt, Duration utcOffset) => switch (due) {
      DigestDue.overdue =>
        'overdue, ${DateFormat('d MMM', 'en_US').format(DateTime.fromMillisecondsSinceEpoch(dueAt, isUtc: true).add(utcOffset))}',
      DigestDue.today => 'today',
      DigestDue.tomorrow => 'tomorrow',
    };
