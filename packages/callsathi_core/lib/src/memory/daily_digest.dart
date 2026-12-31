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
import 'repositories.dart' show PromiseRepository;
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
  final nowWall = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true).add(utcOffset);
  final today = DateTime.utc(nowWall.year, nowWall.month, nowWall.day);
  final tomorrow = DateTime.utc(nowWall.year, nowWall.month, nowWall.day + 1);
  final dayStart = today.subtract(utcOffset).millisecondsSinceEpoch;
  final tomorrowStart = dayStart + dayMs;
  final tomorrowEnd = tomorrowStart + dayMs;

  // Calls today, newest first, with their Person.
  final calls = m.db.select(
    'SELECT c.person_id, p.* FROM call c JOIN person p ON p.id = c.person_id '
    'WHERE c.started_at >= ? AND c.started_at < ? AND c.is_sample = 0 AND c.is_replay = 0 '
    'ORDER BY c.started_at DESC, c.id DESC',
    [dayStart, tomorrowStart],
  );
  final names = <String>[];
  var unnamed = 0;
  final seen = <int>{};
  for (final r in calls) {
    if (!seen.add(r['person_id'] as int)) continue;
    final name = _name(PersonRow.fromRow(r));
    if (name == _unnamed) {
      unnamed++;
    } else {
      names.add(name);
    }
  }
  final people = names.length + unnamed;
  // Callers without a name go last, on one entry: repeating "Unsaved person"
  // says nothing and can push real names into "+2 more".
  if (unnamed > 0) names.add(unnamed == 1 ? _unnamed : '$unnamed unsaved people');

  // Open firm Promises from real Calls. One that waits for the User to check
  // who owes it (speakers unsure) is left out, as on the widget: "You owe"
  // could be the wrong way round. Date-only Promises are stored at the end of
  // their IST day, so their calendar day is read in IST and compared with the
  // phone's local today and tomorrow; timed Promises use the phone's zone.
  final rows = m.db.select(
    'SELECT pr.* FROM promise pr JOIN call c ON c.id = pr.call_id '
    "WHERE pr.status = 'open' AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) "
    'AND c.is_sample = 0 AND c.is_replay = 0 '
    'ORDER BY pr.due_at IS NULL, pr.due_at, pr.id',
    [firmPromiseConfidence],
  );
  final youOwe = <DigestPromiseLine>[];
  final owedToYou = <DigestPromiseLine>[];
  var laterYouOwe = 0;
  var laterOwedToYou = 0;
  void countLater(OwedBy owedBy) {
    if (owedBy == OwedBy.user) {
      laterYouOwe++;
    } else {
      laterOwedToYou++;
    }
  }

  for (final r in rows) {
    final pr = PromiseRow.fromRow(r);
    final dueAt = pr.dueAt;
    if (dueAt == null) {
      countLater(pr.owedBy);
      continue;
    }
    final wIst = istWallClock(dueAt);
    final dateOnly = wIst.hour == 23 && wIst.minute == 59;
    final DigestDue due;
    final bool pastDay;
    if (dateOnly) {
      final dueDay = DateTime.utc(wIst.year, wIst.month, wIst.day);
      if (dueDay.isAfter(tomorrow)) {
        countLater(pr.owedBy);
        continue;
      }
      pastDay = dueDay.isBefore(today);
      due = pastDay
          ? DigestDue.overdue
          : dueDay == today
              ? DigestDue.today
              : DigestDue.tomorrow;
    } else {
      if (dueAt >= tomorrowEnd) {
        countLater(pr.owedBy);
        continue;
      }
      // A time that was said ("dopahar 12 baje") is overdue once it passes.
      pastDay = dueAt < dayStart;
      due = dueAt < nowMs
          ? DigestDue.overdue
          : dueAt < tomorrowStart
              ? DigestDue.today
              : DigestDue.tomorrow;
    }
    final who = _personLabel(m, pr.personId);
    final when = _dueText(due, dueAt, dayStart, utcOffset, dateOnly: dateOnly);
    if (pr.owedBy == OwedBy.user) {
      youOwe.add(DigestPromiseLine(promise: pr, due: due, line: 'You owe $who: ${_what(pr)} · $when'));
    } else if (!pastDay) {
      owedToYou.add(DigestPromiseLine(promise: pr, due: due, line: '$who owes you: ${_what(pr)} · $when'));
    }
  }

  if (calls.isEmpty && youOwe.isEmpty && owedToYou.isEmpty) return null;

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
          '${names.length > digestMaxNames ? ' +${people - digestMaxNames} more' : ''}',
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
    peopleCount: people,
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

/// What [PromiseRepository.widgetPersonName] gives when there is no name.
const String _unnamed = 'Unsaved person';

String _personLabel(MemoryDatabase m, int personId) {
  final r = m.db.select('SELECT * FROM person WHERE id = ?', [personId]);
  if (r.isEmpty) return _unnamed;
  return _name(PersonRow.fromRow(r.first));
}

/// The widget's rule, so both say the same: a Saved contact's name as it is,
/// an inferred name as "Probably: Raju", "Unsaved person" when there is no
/// name to show, never the number. A role is added: "Unsaved person (tile
/// supplier)".
String _name(PersonRow p) {
  final n = PromiseRepository.widgetPersonName(p);
  return p.role == null || p.role!.isEmpty ? n : '$n (${p.role})';
}

/// The Promise text, with its amount when the text does not already say it.
String _what(PromiseRow p) {
  if (p.amountPaise == null) return p.what;
  final amount = formatRupees(p.amountPaise!);
  return p.what.contains(amount) ? p.what : '${p.what} ($amount)';
}

String _dueText(DigestDue due, int dueAt, int dayStart, Duration utcOffset, {required bool dateOnly}) => switch (due) {
      DigestDue.overdue when dateOnly => 'overdue, ${formatDay(dueAt)}',
      // A time today that has passed: "overdue, today 12:00".
      DigestDue.overdue when dueAt >= dayStart =>
        'overdue, today ${DateFormat('HH:mm', 'en_US').format(DateTime.fromMillisecondsSinceEpoch(dueAt, isUtc: true).add(utcOffset))}',
      DigestDue.overdue =>
        'overdue, ${DateFormat('d MMM', 'en_US').format(DateTime.fromMillisecondsSinceEpoch(dueAt, isUtc: true).add(utcOffset))}',
      DigestDue.today => 'today',
      DigestDue.tomorrow => 'tomorrow',
    };
