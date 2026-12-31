/// Putting Promises, Tasks, meetings and callbacks on the User's calendar,
/// once each.
///
/// Each event CallSathi writes is remembered in Memory's `meta` table under
/// `calendar_link:<source>` (no schema change): the event id, its calendar,
/// the times written and the source's due time then. That is how an item is
/// never added twice, how a changed due date offers "Update the event?", and
/// how a done Promise offers "Remove it or keep it?".
///
/// Sources: `promise:<id>` (a Promise either way, or its Task),
/// `meeting:<callId>:<startMs>` (a time said on a call),
/// `callback:<personId>:<startMs>` (the callback list) and `gone:<eventId>`
/// (its row was deleted; the event still has to come off the calendar).
///
/// Nothing from a transcript goes into an event: the title is the
/// Promise's own short line or "Call back" and a name, and the description one
/// line plus "Added by CallSathi". A name guessed from a call never goes in.
library;

import 'dart:convert';

import '../memory/database.dart';
import '../memory/tasks.dart' show firmPromiseConfidence;
import '../memory/tx.dart' show inTx;
import '../memory/values.dart' show formatDay, istDate, istDayTimeMs, istWallClock;
import '../ports/ports.dart';
import 'device_calendar.dart';
import 'meeting_time.dart';
import 'slots.dart';

/// What [CalendarSync] remembers about one event it wrote.
class CalendarLink {
  const CalendarLink({
    required this.source,
    required this.eventId,
    required this.calendarId,
    required this.startMs,
    required this.endMs,
    required this.title,
    this.sourceDueAt,
    this.kept = false,
  });

  final String source;
  final String eventId;
  final String calendarId;
  final int startMs;
  final int endMs;
  final String title;

  /// The Promise's due time when the event was written or last updated.
  final int? sourceDueAt;

  /// The User chose to keep the event after its Promise was closed.
  final bool kept;

  static const keyPrefix = 'calendar_link:';
  static const gonePrefix = 'gone:';

  /// What it was written for is deleted. A blank title says the same: older
  /// versions blanked it and kept the row's id, which a new row may have now.
  bool get isGone => source.startsWith(gonePrefix) || title.isEmpty;

  String get key => '$keyPrefix$source';

  /// `promise:12` -> 12; null for other sources.
  int? get promiseId => source.startsWith('promise:') ? int.tryParse(source.substring(8)) : null;

  Map<String, Object?> toJson() => {
        'event_id': eventId,
        'calendar_id': calendarId,
        'start_ms': startMs,
        'end_ms': endMs,
        'title': title,
        'source_due_at': ?sourceDueAt,
        if (kept) 'kept': true,
      };

  factory CalendarLink.fromJson(String source, Map<String, Object?> j) => CalendarLink(
        source: source,
        eventId: '${j['event_id']}',
        calendarId: '${j['calendar_id']}',
        startMs: (j['start_ms'] as num).toInt(),
        endMs: (j['end_ms'] as num).toInt(),
        title: (j['title'] as String?) ?? '',
        sourceDueAt: (j['source_due_at'] as num?)?.toInt(),
        kept: j['kept'] == true,
      );

  CalendarLink copyWith({int? startMs, int? endMs, int? sourceDueAt, bool? kept, String? title}) => CalendarLink(
        source: source,
        eventId: eventId,
        calendarId: calendarId,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        title: title ?? this.title,
        sourceDueAt: sourceDueAt ?? this.sourceDueAt,
        kept: kept ?? this.kept,
      );
}

/// The User's calendar settings, in `meta.calendar_settings`.
class CalendarSettings {
  const CalendarSettings({this.calendarId, this.hours = const WorkHours()});

  /// "Calendar for CallSathi events". Null: the primary Google calendar.
  final String? calendarId;
  final WorkHours hours;

  static const key = 'calendar_settings';

  Map<String, Object?> toJson() => {'calendar_id': ?calendarId, 'hours': hours.toJson()};

  factory CalendarSettings.fromJson(Map<String, Object?>? j) => CalendarSettings(
        calendarId: j?['calendar_id'] as String?,
        hours: WorkHours.fromJson((j?['hours'] as Map?)?.cast<String, Object?>()),
      );
}

/// A later call can say a Promise again: that one stands, and the calendar
/// event of the earlier one is its event now.
void carryCalendarLinks(MemoryDatabase m) => m.db.execute(
  "UPDATE meta SET key = '$_promiseLink' || (SELECT promise_id FROM promise_follow WHERE '$_promiseLink' || old_promise_id = key) "
  "WHERE key IN (SELECT '$_promiseLink' || old_promise_id FROM promise_follow pf WHERE old_promise_id IS NOT NULL "
  "AND NOT EXISTS (SELECT 1 FROM meta n WHERE n.key = '$_promiseLink' || pf.promise_id))",
);

const _promiseLink = '${CalendarLink.keyPrefix}promise:';

/// Links whose Promise, Call or Person was just deleted go under
/// `gone:<eventId>`: SQLite gives a deleted row's id to a later row, which
/// must not inherit the event. The stored title (it holds the name) is
/// blanked. Call in the transaction that deletes them.
void retireGoneCalendarLinks(MemoryDatabase m) {
  carryCalendarLinks(m);
  for (final l in _linksIn(m)) {
    if (l.source.startsWith(CalendarLink.gonePrefix) || _sourceExists(m, l)) continue;
    m.setMeta('${CalendarLink.keyPrefix}${CalendarLink.gonePrefix}${l.eventId}', jsonEncode(l.copyWith(title: '').toJson()));
    m.db.execute('DELETE FROM meta WHERE key = ?', [l.key]);
  }
}

List<CalendarLink> _linksIn(MemoryDatabase m) => [
      for (final r in m.db.select("SELECT key, value FROM meta WHERE key LIKE '${CalendarLink.keyPrefix}%' ORDER BY key"))
        if (r['value'] case final String v)
          CalendarLink.fromJson((r['key'] as String).substring(CalendarLink.keyPrefix.length),
              (jsonDecode(v) as Map).cast<String, Object?>()),
    ];

/// Whether the Promise, Call or Person a link was written for is still
/// in Memory. Erasing a Person or marking them Private deletes all three.
bool _sourceExists(MemoryDatabase m, CalendarLink l) {
  if (l.isGone) return false;
  final parts = l.source.split(':');
  final id = parts.length > 1 ? int.tryParse(parts[1]) : null;
  final table = switch (parts.first) {
    'promise' => 'promise',
    'meeting' => 'call',
    'callback' => 'person',
    _ => null,
  };
  if (table == null || id == null) return true;
  return m.db.select('SELECT 1 FROM $table WHERE id = ?', [id]).isNotEmpty;
}

enum CalendarAddStatus {
  added,

  /// Already on the calendar: nothing was written.
  alreadyAdded,

  /// No calendar permission, or no calendar to write to: open the
  /// prefilled draft in the calendar app instead.
  needsDraft,
  failed,
}

class CalendarAddResult {
  const CalendarAddResult(this.status, {this.eventId, this.spec});
  final CalendarAddStatus status;
  final String? eventId;

  /// What was (or would have been) written; the draft is opened with it.
  final CalendarEventSpec? spec;

  bool get onCalendar => status == CalendarAddStatus.added || status == CalendarAddStatus.alreadyAdded;
}

/// A dated open Promise or Task that is not on the calendar yet.
class CalendarCandidate {
  const CalendarCandidate({
    required this.promiseId,
    required this.userOwes,
    required this.what,
    required this.personName,
    required this.dueAt,
    required this.spec,
  });
  final int promiseId;

  /// A Promise the User owes (a Task); otherwise one owed to the User.
  final bool userOwes;
  final String what;
  final String personName;
  final int dueAt;
  final CalendarEventSpec spec;
  String get source => 'promise:$promiseId';
}

enum CalendarChangeKind {
  /// The Promise's due date changed: offer to update the event.
  moved,

  /// The Promise was marked done or cancelled: offer to remove or keep it.
  closed,
}

class CalendarChange {
  const CalendarChange({required this.kind, required this.link, this.newStartMs, this.newEndMs, this.status});
  final CalendarChangeKind kind;
  final CalendarLink link;
  final int? newStartMs;
  final int? newEndMs;

  /// done or cancelled, for [CalendarChangeKind.closed].
  final String? status;
}

class CalendarSync {
  CalendarSync(this.memory, this.calendar, {this.clock = const SystemClock()});

  final MemoryDatabase memory;
  final DeviceCalendar calendar;
  final Clock clock;

  // ------------------------------------------------------------ settings

  CalendarSettings get settings => CalendarSettings.fromJson(memory.getMetaJson(CalendarSettings.key));

  void saveSettings(CalendarSettings s) => memory.setMeta(CalendarSettings.key, jsonEncode(s.toJson()));

  /// The chosen calendar when it is still writable, else the default (the
  /// primary Google calendar). Null with no permission or no calendar.
  Future<DeviceCalendarInfo?> targetCalendar() async {
    final all = await calendar.calendars();
    final chosen = settings.calendarId;
    for (final c in all) {
      if (c.id == chosen && c.writable) return c;
    }
    return defaultCalendar(all);
  }

  // --------------------------------------------------------------- links

  CalendarLink? linkFor(String source) {
    final j = memory.getMetaJson('${CalendarLink.keyPrefix}$source');
    return j == null ? null : CalendarLink.fromJson(source, j);
  }

  List<CalendarLink> links() => _linksIn(memory);

  void _save(CalendarLink l) => memory.setMeta(l.key, jsonEncode(l.toJson()));
  void _forget(String source) => memory.db.execute('DELETE FROM meta WHERE key = ?', ['${CalendarLink.keyPrefix}$source']);

  // -------------------------------------------------------------- events

  /// The calendar slot for a due time: the time that was said, or for a
  /// date-only due (23:59:59.999 IST) the start of the working day (or the
  /// next half hour when today's working day has already started).
  ({int startMs, int endMs}) slotForDue(int dueAt) {
    final w = istWallClock(dueAt);
    final dateOnly = w.hour == 23 && w.minute == 59 && w.second == 59 && w.millisecond == 999;
    final day = istDate(dueAt);
    final now = clock.nowMs();
    var start = dateOnly ? istDayTimeMs(day, settings.hours.startMinutes) : dueAt;
    if (dateOnly && day == istDate(now) && start <= now) {
      const halfHour = 30 * 60 * 1000;
      start = ((now ~/ halfHour) + 1) * halfHour;
    }
    return (startMs: start, endMs: start + CalendarEventSpec.defaultLength.inMilliseconds);
  }

  static const _promiseCols =
      'pr.id, pr.owed_by, pr.what, pr.due_at, pr.status, pr.call_id, c.started_at, '
      'pe.display_name, pe.name_source, pe.contact_lookup_key, pe.role';

  /// The event for a Promise, or null when it is gone or has no due date.
  CalendarEventSpec? specForPromise(int promiseId) {
    final r = memory.db.select(
      'SELECT $_promiseCols FROM promise pr JOIN person pe ON pe.id = pr.person_id '
      'JOIN call c ON c.id = pr.call_id WHERE pr.id = ?',
      [promiseId],
    ).firstOrNull;
    if (r == null || r['due_at'] == null) return null;
    return _promiseSpec(r);
  }

  CalendarEventSpec _promiseSpec(Map<String, Object?> r) {
    final slot = slotForDue(r['due_at'] as int);
    final name = calendarName(r);
    final userOwes = r['owed_by'] == 'user';
    final day = formatDay(r['started_at'] as int);
    final line = userOwes
        ? (name == null ? 'You promised this on a call on $day.' : 'You promised this to $name on a call on $day.')
        : (name == null ? 'Promised to you on a call on $day.' : '$name promised this on a call on $day.');
    return CalendarEventSpec(
      title: eventTitle(r['what'] as String, name, userOwes: userOwes),
      startMs: slot.startMs,
      endMs: slot.endMs,
      description: '$line\n${CalendarEventSpec.addedByCallSathi}',
    );
  }

  /// The name an event may carry: a Saved contact's or one the User typed,
  /// else the role. A name only guessed from a call never goes into an
  /// event that syncs to the cloud. [r] has display_name, name_source,
  /// contact_lookup_key and role.
  static String? calendarName(Map<String, Object?> r) {
    final name = (r['display_name'] as String?)?.trim();
    if (name != null && name.isNotEmpty && (r['contact_lookup_key'] != null || r['name_source'] != 'inferred')) {
      return name;
    }
    final role = (r['role'] as String?)?.trim();
    if (role == null || role.isEmpty) return null;
    return role[0].toUpperCase() + role.substring(1);
  }

  /// "Deliver 200 bags · Sharma" for one the User owes,
  /// "Follow up: Pay ₹8,000 · Mehta" for one owed to the User.
  static String eventTitle(String what, String? name, {required bool userOwes}) {
    var w = what.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (w.endsWith('.')) w = w.substring(0, w.length - 1);
    final named = name == null || w.toLowerCase().contains(name.toLowerCase()) ? w : '$w · $name';
    final t = userOwes ? named : 'Follow up: $named';
    return t.length <= 90 ? t : '${t.substring(0, 89)}…';
  }

  /// Writes [spec] to the chosen calendar, once per [source].
  ///
  /// - Already on the calendar (and the User has not deleted it there):
  ///   [CalendarAddStatus.alreadyAdded], nothing written.
  /// - No permission or no writable calendar: [CalendarAddStatus.needsDraft];
  ///   the app opens the calendar app's own draft with [CalendarAddResult.spec].
  Future<CalendarAddResult> add(String source, CalendarEventSpec spec, {int? sourceDueAt}) async {
    final existing = linkFor(source);
    if (existing != null && await calendar.exists(existing.eventId)) {
      return CalendarAddResult(CalendarAddStatus.alreadyAdded, eventId: existing.eventId, spec: spec);
    }
    if (await calendar.access() != CalendarAccess.granted) {
      return CalendarAddResult(CalendarAddStatus.needsDraft, spec: spec);
    }
    final target = await targetCalendar();
    if (target == null) return CalendarAddResult(CalendarAddStatus.needsDraft, spec: spec);
    final id = await calendar.insert(target.id, spec);
    if (id == null) return CalendarAddResult(CalendarAddStatus.failed, spec: spec);
    memory.transaction(() {
      _save(CalendarLink(
        source: source,
        eventId: id,
        calendarId: target.id,
        startMs: spec.startMs,
        endMs: spec.endMs,
        title: spec.title,
        sourceDueAt: sourceDueAt,
      ));
      final pid = source.startsWith('promise:') ? int.tryParse(source.substring(8)) : null;
      if (pid != null) _markTask(pid, id);
    });
    return CalendarAddResult(CalendarAddStatus.added, eventId: id, spec: spec);
  }

  /// A Task that reached the calendar is confirmed and remembers its event.
  void _markTask(int promiseId, String eventId) => memory.db.execute(
        "UPDATE task SET target = 'calendar', external_ref = ?, "
        "state = CASE WHEN state = 'done' THEN state ELSE 'confirmed' END WHERE promise_id = ?",
        [eventId, promiseId],
      );

  /// "Add to Google Calendar" on a Promise or Task. [title], [startMs] and
  /// [endMs] are the User's edits on the confirm card.
  Future<CalendarAddResult> addPromise(int promiseId, {String? title, int? startMs, int? endMs}) async {
    final row = memory.db.select('SELECT due_at, status FROM promise WHERE id = ?', [promiseId]).firstOrNull;
    final spec = specForPromise(promiseId);
    if (row == null || spec == null || row['status'] != 'open') {
      return const CalendarAddResult(CalendarAddStatus.failed);
    }
    final s = startMs ?? spec.startMs;
    final e = endMs ?? (startMs == null ? spec.endMs : s + CalendarEventSpec.defaultLength.inMilliseconds);
    final t = title?.trim();
    return add(
      'promise:$promiseId',
      spec.copyWith(title: t == null || t.isEmpty ? null : t, startMs: s, endMs: e),
      sourceDueAt: row['due_at'] as int?,
    );
  }

  /// The Promise behind a Task (add_event drafts carry the Task id).
  int? promiseIdForTask(int taskId) =>
      memory.db.select('SELECT promise_id FROM task WHERE id = ?', [taskId]).firstOrNull?['promise_id'] as int?;

  /// The event for a meeting time said on a call, or null when the call is gone.
  CalendarEventSpec? meetingSpec({required int callId, required MeetingTime time}) {
    final r = memory.db.select(
      'SELECT pe.display_name, pe.name_source, pe.contact_lookup_key, pe.role, c.started_at '
      'FROM call c JOIN person pe ON pe.id = c.person_id WHERE c.id = ?',
      [callId],
    ).firstOrNull;
    if (r == null) return null;
    final name = calendarName(r);
    return CalendarEventSpec(
      title: name == null ? 'Meeting' : 'Meet $name',
      startMs: time.startMs,
      endMs: time.endOrDefault,
      description: 'Agreed on a call on ${formatDay(r['started_at'] as int)}.\n${CalendarEventSpec.addedByCallSathi}',
    );
  }

  /// A meeting time said on a call ("kal 4 baje milte hain"). [title],
  /// [startMs] and [endMs] are the User's edits on the confirm card; the
  /// time as said keeps it from being added twice.
  Future<CalendarAddResult> addMeeting({
    required int callId,
    required MeetingTime time,
    String? title,
    int? startMs,
    int? endMs,
  }) async {
    final spec = meetingSpec(callId: callId, time: time);
    if (spec == null) return const CalendarAddResult(CalendarAddStatus.failed);
    return add('meeting:$callId:${time.startMs}', _edited(spec, title, startMs, endMs));
  }

  /// The User's edits on the confirm card, over [spec]. A new start with no
  /// end keeps the length.
  static CalendarEventSpec _edited(CalendarEventSpec spec, String? title, int? startMs, int? endMs) {
    final t = title?.trim();
    final s = startMs ?? spec.startMs;
    return spec.copyWith(
      title: t == null || t.isEmpty ? null : t,
      startMs: s,
      endMs: endMs ?? s + (spec.endMs - spec.startMs),
    );
  }

  /// The "Call back Mehta" event at [atMs], or null when the Person is not
  /// in Memory (deleted, or a Private person). [about] is a short plain line
  /// the User sees ("about tile rates"), never transcript text.
  CalendarEventSpec? callbackSpec({required int personId, required int atMs, String? about}) {
    final r = memory.db.select(
      'SELECT display_name, name_source, contact_lookup_key, role FROM person WHERE id = ?',
      [personId],
    ).firstOrNull;
    if (r == null) return null;
    final name = calendarName(r);
    final a = about?.trim();
    final base = name == null ? 'Call back' : 'Call back $name';
    return CalendarEventSpec(
      title: a == null || a.isEmpty ? base : '$base $a',
      startMs: atMs,
      endMs: atMs + CalendarEventSpec.defaultLength.inMilliseconds,
    );
  }

  /// "Add callback to calendar" for the Today callback list, once per
  /// Person and time. [title] and [startMs] are the User's edits.
  Future<CalendarAddResult> addCallback({
    required int personId,
    required int atMs,
    String? about,
    String? title,
    int? startMs,
  }) async {
    final spec = callbackSpec(personId: personId, atMs: atMs, about: about);
    if (spec == null) return const CalendarAddResult(CalendarAddStatus.failed);
    return add('callback:$personId:$atMs', _edited(spec, title, startMs, null));
  }

  // ---------------------------------------------------------------- bulk

  /// Dated open Promises and Tasks not yet on the calendar, soonest first:
  /// the "Add upcoming to Google Calendar" list. Possible Promises are left
  /// out until the User keeps them.
  List<CalendarCandidate> upcoming({int limit = 50}) {
    final today = istDayTimeMs(istDate(clock.nowMs()), 0);
    final rows = memory.db.select(
      'SELECT $_promiseCols FROM promise pr JOIN person pe ON pe.id = pr.person_id JOIN call c ON c.id = pr.call_id '
      "WHERE pr.status = 'open' AND pr.due_at IS NOT NULL AND pr.due_at >= ? AND c.is_sample = 0 "
      'AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) '
      "AND NOT EXISTS (SELECT 1 FROM meta m WHERE m.key = '${CalendarLink.keyPrefix}promise:' || pr.id) "
      'ORDER BY pr.due_at, pr.id LIMIT ?',
      [today, firmPromiseConfidence, limit],
    );
    return [
      for (final r in rows)
        CalendarCandidate(
          promiseId: r['id'] as int,
          userOwes: r['owed_by'] == 'user',
          what: r['what'] as String,
          personName: calendarName(r) ?? 'Unsaved person',
          dueAt: r['due_at'] as int,
          spec: _promiseSpec(r),
        ),
    ];
  }

  /// Adds each chosen Promise once. Returns how many were added; stops with
  /// [CalendarAddStatus.needsDraft] when there is no permission (a bulk add
  /// cannot open one draft each).
  Future<({int added, CalendarAddStatus? stoppedBy})> addAll(Iterable<int> promiseIds) async {
    var added = 0;
    for (final id in promiseIds) {
      final r = await addPromise(id);
      if (r.status == CalendarAddStatus.added) added++;
      if (r.status == CalendarAddStatus.needsDraft) return (added: added, stoppedBy: CalendarAddStatus.needsDraft);
    }
    return (added: added, stoppedBy: null);
  }

  // ------------------------------------------------------------- changes

  /// Events whose Promise moved or closed since they were written. Events
  /// whose Promise is gone (its Person deleted or made Private) are removed
  /// from the calendar here: a Private person never stays in an event.
  Future<List<CalendarChange>> changes() async {
    await removeOrphans();
    await dropMissing();
    final out = <CalendarChange>[];
    for (final l in links()) {
      final pid = l.promiseId;
      if (pid == null) continue;
      final p = memory.db.select('SELECT due_at, status FROM promise WHERE id = ?', [pid]).firstOrNull;
      if (p == null) continue;
      final status = p['status'] as String;
      if (status != 'open') {
        if (!l.kept) out.add(CalendarChange(kind: CalendarChangeKind.closed, link: l, status: status));
        continue;
      }
      final due = p['due_at'] as int?;
      if (due != null && due != l.sourceDueAt) {
        final slot = slotForDue(due);
        out.add(CalendarChange(kind: CalendarChangeKind.moved, link: l, newStartMs: slot.startMs, newEndMs: slot.endMs));
      }
    }
    return out;
  }

  /// The change for one Promise, if any (the Promise tile asks).
  Future<CalendarChange?> changeFor(int promiseId) async {
    for (final c in await changes()) {
      if (c.link.promiseId == promiseId) return c;
    }
    return null;
  }

  /// Events whose Promise, meeting Call or callback Person is gone (erased
  /// or made Private) come off the calendar, and their links out of Memory:
  /// a Private person never stays in an event. Without calendar permission
  /// the event id is kept to try again, but the stored title (it holds the
  /// name) is blanked now. Returns how many events were removed.
  Future<int> removeOrphans() async {
    if (links().isEmpty) return 0;
    inTx(memory, () => retireGoneCalendarLinks(memory));
    final gone = [
      for (final l in links())
        if (l.isGone) l,
    ];
    if (gone.isEmpty || await calendar.access() != CalendarAccess.granted) return 0;
    var removed = 0;
    for (final l in gone) {
      if (await calendar.exists(l.eventId) && !await calendar.delete(l.eventId)) continue;
      _forget(l.source);
      removed++;
    }
    return removed;
  }

  /// Drops stored links whose event was deleted in the calendar app, so
  /// "On calendar" clears and the item can be added again. No-op without
  /// calendar permission (without it [DeviceCalendar.exists] reads false).
  Future<int> dropMissing() async {
    final all = links();
    if (all.isEmpty) return 0;
    if (await calendar.access() != CalendarAccess.granted) return 0;
    var dropped = 0;
    for (final l in all) {
      if (await calendar.exists(l.eventId)) continue;
      memory.transaction(() {
        _forget(l.source);
        if (l.promiseId case final pid?) {
          memory.db.execute(
            "UPDATE task SET external_ref = NULL, target = 'local', "
            "state = CASE WHEN state = 'done' THEN state ELSE 'draft' END "
            "WHERE promise_id = ? AND (external_ref = ? OR target = 'calendar')",
            [pid, l.eventId],
          );
        }
      });
      dropped++;
    }
    return dropped;
  }

  /// "Update the event" after the due date changed.
  Future<bool> applyMove(CalendarChange c) async {
    if (c.kind != CalendarChangeKind.moved || c.newStartMs == null) return false;
    final pid = c.link.promiseId!;
    final spec = specForPromise(pid);
    if (spec == null) return false;
    final next = CalendarEventSpec(
      title: c.link.title,
      description: spec.description,
      startMs: c.newStartMs!,
      endMs: c.newEndMs ?? c.newStartMs! + CalendarEventSpec.defaultLength.inMilliseconds,
    );
    final due = memory.db.select('SELECT due_at FROM promise WHERE id = ?', [pid]).firstOrNull?['due_at'] as int?;
    if (!await calendar.update(c.link.eventId, next)) return false;
    _save(c.link.copyWith(startMs: next.startMs, endMs: next.endMs, sourceDueAt: due));
    return true;
  }

  /// "Keep the event as it is" after a date change: not asked again for
  /// this due date.
  void dismissMove(CalendarChange c) {
    final due =
        memory.db.select('SELECT due_at FROM promise WHERE id = ?', [c.link.promiseId]).firstOrNull?['due_at'] as int?;
    _save(c.link.copyWith(sourceDueAt: due));
  }

  /// "Remove from calendar". False when it could not be deleted (no
  /// permission); the link is kept so it can be tried again.
  Future<bool> remove(String source) async {
    final l = linkFor(source);
    if (l == null) return true;
    // Without permission `exists` reads as false: the event would stay on
    // the calendar while CallSathi forgot it.
    if (await calendar.access() != CalendarAccess.granted) return false;
    if (await calendar.exists(l.eventId)) {
      if (!await calendar.delete(l.eventId)) return false;
    }
    _forget(source);
    memory.db.execute(
      "UPDATE task SET external_ref = NULL WHERE external_ref = ? AND promise_id = ?",
      [l.eventId, l.promiseId],
    );
    return true;
  }

  /// "Keep it" on a closed Promise's event: not asked again.
  void keep(String source) {
    final l = linkFor(source);
    if (l != null) _save(l.copyWith(kept: true));
  }

  // ------------------------------------------------------ free and busy

  /// Free or busy for a slot; null without calendar permission (never asks).
  /// The event CallSathi wrote for [source] does not clash with itself.
  Future<SlotCheck?> check(int startMs, int endMs, {String? source}) async {
    if (await calendar.access() != CalendarAccess.granted) return null;
    final busy = [...await calendar.busy(startMs, endMs)];
    final own = source == null ? null : linkFor(source);
    if (own != null) {
      final i = busy.indexWhere((b) => b.startMs == own.startMs && b.endMs == own.endMs && b.title == own.title);
      if (i >= 0) busy.removeAt(i);
    }
    return checkSlot(busy, startMs, endMs);
  }

  /// When [startMs] is busy: 2 or 3 free slots that day and the next working
  /// day. For a time that has passed, from now on.
  Future<List<int>> alternatives(int startMs, int endMs) async {
    if (await calendar.access() != CalendarAccess.granted) return const [];
    final now = clock.nowMs();
    // The days [alternativeSlots] searches.
    final from = istDayTimeMs(istDate(startMs > now ? startMs : now), 0);
    final busy = await calendar.busy(from, from + const Duration(days: 5).inMilliseconds);
    return alternativeSlots(busy, startMs: startMs, endMs: endMs, hours: settings.hours, nowMs: now);
  }

  /// "Suggest a time": 3 free slots from an hour from now, spread out.
  Future<List<int>> suggestTimes({int count = 3}) async {
    if (await calendar.access() != CalendarAccess.granted) return const [];
    final now = clock.nowMs();
    final from = now + const Duration(hours: 1).inMilliseconds;
    final busy = await calendar.busy(now, now + const Duration(days: 8).inMilliseconds);
    return freeSlots(busy, afterMs: from, hours: settings.hours, count: count);
  }
}
