/// Today: one list of People to call back today (the Callback queue, Dec 20
/// demo slice). Query and plain Dart: no model calls, no reminders.
///
/// It merges four sources, one row per Person:
/// - a callback time the User confirmed ("Call back today", "Tomorrow"),
///   when it falls today or has passed;
/// - Promises the User owes that are due today or overdue;
/// - New inquiries from the last [todayInquiryWindow] nobody has called back;
/// - missed calls, ranked as in missed-call triage.
///
/// A callback time the User set for after today hides the Person until then
/// (a snooze is the same thing). Not a lead inquiries never show. Private
/// people never have rows, so they need no special case. Sample and replay
/// Calls are left out of the automatic sources; a callback time the User set
/// on a replay Call still shows, because the User asked for it.
///
/// Where the time is kept: one `meta` row per Call, `callback:<callId>`, with
/// `{"due": ms, "state": "open"|"done", "set": ms}`. It goes with the Call
/// ([deleteCallMeta]), so erasing a Person or marking them Private removes it,
/// and a reused Call id never inherits one. No schema change.
library;

import 'dart:convert';

import 'package:intl/intl.dart';

import '../dto/enums.dart';
import '../ingest/inquiry.dart';
import '../ports/ports.dart';
import 'database.dart';
import 'inquiries.dart';
import 'missed_triage.dart';
import 'models.dart';
import 'tasks.dart' show firmPromiseConfidence;
import 'tx.dart';
import 'values.dart';

/// New inquiries older than this are not put on Today on their own.
const Duration todayInquiryWindow = Duration(days: 14);

/// Missed calls older than this are not put on Today.
const Duration todayMissedWindow = Duration(days: 7);

/// `meta` key of the callback time the User set on a Call.
String callbackKey(int callId) => 'callback:$callId';

/// A callback time the User set on one Call.
class CallbackMark {
  const CallbackMark({
    required this.callId,
    required this.personId,
    required this.callStartedAt,
    required this.dueAt,
    required this.done,
    required this.setAt,
    required this.isSample,
    required this.isReplay,
    required this.direction,
  });
  final int callId;
  final int personId;
  final int callStartedAt;

  /// When to call back. For a done mark, when it was closed.
  final int dueAt;
  final bool done;

  /// When the User set or closed it.
  final int setAt;
  final bool isSample;
  final bool isReplay;

  /// `in`, `out` or `missed`.
  final String direction;

  bool get open => !done;
}

/// Why one Person is on Today.
enum CallbackKind {
  /// A callback time the User confirmed.
  callback,

  /// A Promise the User owes, due today or overdue.
  promise,

  /// A New inquiry nobody has called back yet.
  inquiry,

  /// A missed call to return.
  missed,
}

/// One reason a Person is on Today, with the call line it came from.
class CallbackItem {
  const CallbackItem({
    required this.kind,
    required this.callId,
    required this.reason,
    required this.order,
    required this.group,
    this.tStartMs,
    this.dueAt,
    this.promiseId,
    this.isReplay = false,
  });
  final CallbackKind kind;

  /// The Call it came from.
  final int callId;

  /// Where in that Call the source line starts, when there is one.
  final int? tStartMs;

  /// When it is due (callbacks and Promises).
  final int? dueAt;
  final int? promiseId;
  final bool isReplay;

  /// "Asked about a quote for 200 tiles on 18 Dec, you said you'd call back today at 16:00"
  final String reason;

  /// 0 overdue, 1 due later today, 2 New inquiry, 3 missed call, 4 risky missed call.
  final int group;

  /// Order inside the group: lower first.
  final int order;
}

/// One row on Today: a Person and every reason they are on it, the most
/// pressing first.
class CallbackRow {
  const CallbackRow({
    required this.personId,
    required this.label,
    required this.displayName,
    required this.items,
    required this.e164,
    required this.canDial,
    required this.trustLevel,
    required this.inquiryCallIds,
    this.softVoice = false,
  });
  final int personId;

  /// "Raju (courier)" or "Unsaved number".
  final String label;

  /// The name when it may be shown, else null.
  final String? displayName;

  /// Most pressing first. Never empty.
  final List<CallbackItem> items;

  /// The number to call: the one on the Call of the top reason.
  final String e164;

  /// False when a Call with this Person was a Likely scam (and the User did
  /// not mark it a mistake), or the number is not a phone number: no
  /// one-tap call back.
  final bool canDial;

  /// The worst Trust level on this Person's missed calls in the list, for the flag.
  final TrustLevel trustLevel;

  /// This Person's inquiries that are New or Followed up (for "Not a lead").
  final List<int> inquiryCallIds;

  /// [trustLevel] comes from a missed call that was only the soft voice
  /// level: shown as "Unusual voice on the last call", never Be careful.
  final bool softVoice;

  CallbackItem get primary => items.first;
  bool get overdue => primary.group == 0;
  bool get risky => trustLevel == TrustLevel.beCareful || trustLevel == TrustLevel.likelyScam;
}

/// Every callback mark whose Call is still in Memory. A mark set before its
/// Call started belongs to an older Call that had the same id: ignored.
List<CallbackMark> callbackMarks(MemoryDatabase m) {
  final out = <CallbackMark>[];
  for (final r in m.db.select("SELECT key, value FROM meta WHERE key LIKE 'callback:%'")) {
    final callId = int.tryParse((r['key'] as String).substring('callback:'.length));
    final json = m.getMetaJson(r['key'] as String);
    if (callId == null || json == null) continue;
    final due = json['due'], set = json['set'], state = json['state'];
    if (due is! int || set is! int || (state != 'open' && state != 'done')) continue;
    final c = m.db.select(
      'SELECT person_id, started_at, is_sample, is_replay, direction FROM call WHERE id = ?',
      [callId],
    ).firstOrNull;
    if (c == null || set < (c['started_at'] as int)) continue;
    out.add(CallbackMark(
      callId: callId,
      personId: c['person_id'] as int,
      callStartedAt: c['started_at'] as int,
      dueAt: due,
      done: state == 'done',
      setAt: set,
      isSample: (c['is_sample'] as int) != 0,
      isReplay: (c['is_replay'] as int) != 0,
      direction: c['direction'] as String,
    ));
  }
  return out;
}

/// Today's list for the calendar day that holds [nowMs] in [utcOffset] (IST
/// by default), most pressing first. Sample rows only when [includeSample]
/// (the sample-only demo database).
List<CallbackRow> callbacksToday(
  MemoryDatabase m, {
  required int nowMs,
  bool includeSample = false,
  Duration utcOffset = istOffset,
}) {
  final nowWall = _wallClock(nowMs, utcOffset);
  final localDate = DateTime.utc(nowWall.year, nowWall.month, nowWall.day);
  final dayStart = localDate.subtract(utcOffset).millisecondsSinceEpoch;
  final dayEnd = dayStart + Duration.millisecondsPerDay - 1;
  final sample = includeSample ? '1' : '0';

  // The latest open mark per Person, and when each Person's latest mark of
  // any kind was set (a reason older than that was already handled).
  final marks = [
    for (final k in callbackMarks(m))
      if (includeSample || !k.isSample) k,
  ];
  final open = <int, CallbackMark>{};
  final lastSet = <int, int>{};
  for (final k in marks) {
    if (k.setAt > (lastSet[k.personId] ?? -1)) lastSet[k.personId] = k.setAt;
    if (k.open && (open[k.personId] == null || k.setAt > open[k.personId]!.setAt)) open[k.personId] = k;
  }
  final later = {
    for (final k in open.values)
      if (k.dueAt > dayEnd) k.personId,
  };
  bool handledSince(int personId, int at) => (lastSet[personId] ?? -1) >= at;

  final briefs = <int, InquiryBrief?>{};
  InquiryBrief? briefOf(int callId) => briefs.putIfAbsent(callId, () {
    final r = m.db.select('SELECT brief_json FROM inquiry WHERE call_id = ?', [callId]).firstOrNull;
    if (r == null) return null;
    return InquiryBrief.fromJson(_decode(r['brief_json'] as String));
  });
  int? lineStart(int callId, int? turnIdx) => turnIdx == null
      ? null
      : m.db.select('SELECT t_start_ms FROM turn WHERE call_id = ? AND idx = ?', [callId, turnIdx]).firstOrNull?['t_start_ms']
            as int?;
  String asked(InquiryBrief b, int startedAt) => 'Asked about ${_lcFirst(b.want.text)} ${_onDay(startedAt, dayStart, utcOffset)}';

  final items = <int, List<CallbackItem>>{};
  void add(int personId, CallbackItem it) => (items[personId] ??= []).add(it);

  // 1. Callback times the User set, due today or earlier.
  for (final k in open.values) {
    if (k.dueAt > dayEnd) continue;
    final brief = briefOf(k.callId);
    final lead = brief != null
        ? asked(brief, k.callStartedAt)
        : k.direction == 'missed'
            ? 'Missed call ${_onDay(k.callStartedAt, dayStart, utcOffset)}'
            : 'Call ${_onDay(k.callStartedAt, dayStart, utcOffset)}';
    final overdue = k.dueAt < nowMs;
    add(k.personId, CallbackItem(
      kind: CallbackKind.callback,
      callId: k.callId,
      tStartMs: brief == null ? null : lineStart(k.callId, (brief.nextStep ?? brief.want).turnIdx),
      dueAt: k.dueAt,
      isReplay: k.isReplay,
      reason: "$lead, you said you'd call back ${_dueWhen(k.dueAt, dayStart, dayEnd, utcOffset)}",
      group: overdue ? 0 : 1,
      order: k.dueAt,
    ));
  }

  // 2. Promises the User owes, due by the end of today. Firm and with a
  // known direction only, as on the widget and the daily digest.
  // Date-only Promises are stored at 23:59:59.999 IST, which falls past local
  // midnight east of India, so fetch up to whichever end-of-day is later.
  final istDayEnd = endOfIstDayMs(localDate);
  final promiseFetchEnd = istDayEnd > dayEnd ? istDayEnd : dayEnd;
  for (final r in m.db.select(
    'SELECT pr.*, c.started_at AS call_started_at FROM promise pr JOIN call c ON c.id = pr.call_id '
    "WHERE pr.status = 'open' AND pr.owed_by = 'user' "
    'AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) '
    'AND pr.due_at IS NOT NULL AND pr.due_at <= ? AND (c.is_sample = 0 OR $sample) AND c.is_replay = 0 '
    'ORDER BY pr.due_at, pr.id',
    [firmPromiseConfidence, promiseFetchEnd],
  )) {
    final p = PromiseRow.fromRow(r);
    final wIst = istWallClock(p.dueAt!);
    final dayOnly = wIst.hour == 23 && wIst.minute == 59;
    final String due;
    final bool overdue;
    if (dayOnly) {
      final dueDay = DateTime.utc(wIst.year, wIst.month, wIst.day);
      if (dueDay.isAfter(localDate)) continue;
      overdue = dueDay.isBefore(localDate);
      due = overdue ? 'overdue since ${formatDay(p.dueAt!)}' : 'due today';
    } else {
      if (p.dueAt! > dayEnd) continue;
      overdue = p.dueAt! < nowMs;
      due = p.dueAt! < dayStart
          ? 'overdue since ${_formatDayIn(p.dueAt!, utcOffset)}'
          : 'due ${_dueWhen(p.dueAt!, dayStart, dayEnd, utcOffset)}';
    }
    final brief = briefOf(p.callId);
    final what = p.amountPaise != null ? 'You owe ${formatRupees(p.amountPaise!)}' : 'You promised: ${p.what}';
    add(p.personId, CallbackItem(
      kind: CallbackKind.promise,
      callId: p.callId,
      promiseId: p.id,
      tStartMs: lineStart(p.callId, p.turnIdx),
      dueAt: p.dueAt,
      reason: '${brief == null ? '' : '${asked(brief, r['call_started_at'] as int)}. '}$what, $due',
      group: overdue ? 0 : 1,
      order: p.dueAt!,
    ));
  }

  // 3. New inquiries nobody has called back. Never one from a Likely scam
  // call: a scammer asking for a quote is not a lead.
  for (final r in m.db.select(
    'SELECT i.call_id, c.person_id, c.started_at, c.trust_level, c.trust_mistake, c.scam_signals_json '
    "FROM inquiry i JOIN call c ON c.id = i.call_id WHERE i.state = 'new' AND c.started_at >= ? "
    'AND (c.is_sample = 0 OR $sample) AND c.is_replay = 0 '
    // They have talked since.
    'AND NOT EXISTS (SELECT 1 FROM call l WHERE l.person_id = c.person_id AND l.started_at > c.started_at '
    "AND l.direction <> 'missed' AND l.duration_s > 0 AND (l.is_sample = 0 OR $sample) AND l.is_replay = 0) "
    'ORDER BY c.started_at DESC, c.id DESC',
    [nowMs - todayInquiryWindow.inMilliseconds],
  )) {
    final callId = r['call_id'] as int, personId = r['person_id'] as int, at = r['started_at'] as int;
    if (_scam(r)) continue;
    if (handledSince(personId, at)) continue;
    final brief = briefOf(callId);
    if (brief == null) continue;
    final next = brief.nextStep?.text;
    add(personId, CallbackItem(
      kind: CallbackKind.inquiry,
      callId: callId,
      tStartMs: lineStart(callId, (brief.nextStep ?? brief.want).turnIdx),
      reason: '${asked(brief, at)}. ${next == null ? 'Not called back yet' : 'Next step: $next'}',
      group: 2,
      order: -at,
    ));
  }

  // 4. Missed calls, in triage order.
  final triage = rankMissedCalls(m, nowMs: nowMs, window: todayMissedWindow, includeSample: includeSample);
  final trustOf = <int, TrustLevel>{};
  final softOf = <int, bool>{};
  for (final (i, t) in triage.indexed) {
    if (handledSince(t.personId, t.lastMissedAt)) continue;
    trustOf[t.personId] = t.trustLevel;
    softOf[t.personId] = t.softVoice;
    final last = m.db.select(
      "SELECT id FROM call WHERE person_id = ? AND direction = 'missed' AND started_at = ? ORDER BY id DESC LIMIT 1",
      [t.personId, t.lastMissedAt],
    ).firstOrNull;
    if (last == null) continue;
    add(t.personId, CallbackItem(
      kind: CallbackKind.missed,
      callId: last['id'] as int,
      reason: t.reason,
      group: t.risky ? 4 : 3,
      order: i,
    ));
  }

  final rows = <CallbackRow>[];
  for (final MapEntry(key: personId, value: list) in items.entries) {
    if (later.contains(personId)) continue;
    final personRow = m.db.select('SELECT * FROM person WHERE id = ?', [personId]).firstOrNull;
    if (personRow == null) continue;
    final person = PersonRow.fromRow(personRow);
    list.sort(_compareItems);
    final e164 = m.db.select('SELECT e164 FROM call WHERE id = ?', [list.first.callId]).firstOrNull?['e164'] as String? ?? '';
    final scamCall = m.db.select(
      "SELECT 1 FROM call WHERE person_id = ? AND trust_mistake = 0 AND (trust_level = 'likely_scam' "
      "OR (scam_signals_json IS NOT NULL AND scam_signals_json NOT IN ('', '[]'))) LIMIT 1",
      [personId],
    ).isNotEmpty;
    rows.add(CallbackRow(
      personId: personId,
      label: person.label,
      displayName: person.hasShowableName ? person.displayName : null,
      items: List.unmodifiable(list),
      e164: e164,
      canDial: !scamCall && RegExp(r'^\+?\d{3,15}$').hasMatch(e164),
      trustLevel: trustOf[personId] ?? TrustLevel.notChecked,
      softVoice: softOf[personId] ?? false,
      inquiryCallIds: [
        for (final r in m.db.select(
          'SELECT i.call_id FROM inquiry i JOIN call c ON c.id = i.call_id '
          "WHERE c.person_id = ? AND i.state IN ('new','followed_up') ORDER BY c.started_at DESC",
          [personId],
        ))
          r['call_id'] as int,
      ],
    ));
  }
  rows.sort((a, b) {
    final c = _compareItems(a.primary, b.primary);
    return c != 0 ? c : a.personId.compareTo(b.personId);
  });
  return rows;
}

int _compareItems(CallbackItem a, CallbackItem b) {
  final g = a.group.compareTo(b.group);
  if (g != 0) return g;
  final o = a.order.compareTo(b.order);
  return o != 0 ? o : a.kind.index.compareTo(b.kind.index);
}

bool _scam(Map<String, Object?> r) {
  if ((r['trust_mistake'] as int? ?? 0) != 0) return false;
  final signals = r['scam_signals_json'] as String?;
  return r['trust_level'] == 'likely_scam' || (signals != null && signals.isNotEmpty && signals != '[]');
}

Object? _decode(String s) {
  try {
    return jsonDecode(s);
  } on FormatException {
    return null;
  }
}

DateTime _wallClock(int ms, Duration utcOffset) =>
    DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(utcOffset);

String _formatDayIn(int ms, Duration utcOffset) => DateFormat('d MMM', 'en_US').format(_wallClock(ms, utcOffset));

String _formatClockIn(int ms, Duration utcOffset) => DateFormat('HH:mm', 'en_US').format(_wallClock(ms, utcOffset));

/// "today", "yesterday" or "on 17 Dec".
String _onDay(int ms, int dayStart, Duration utcOffset) {
  if (ms >= dayStart) return 'today';
  if (ms >= dayStart - Duration.millisecondsPerDay) return 'yesterday';
  return 'on ${_formatDayIn(ms, utcOffset)}';
}

/// "today at 16:00", "yesterday" or "on Fri 18 Dec at 16:00".
String _dueWhen(int due, int dayStart, int dayEnd, Duration utcOffset) {
  if (due < dayStart) return _onDay(due, dayStart, utcOffset);
  final day = due > dayEnd ? 'on ${DateFormat('EEE d MMM', 'en_US').format(_wallClock(due, utcOffset))}' : 'today';
  return '$day at ${_formatClockIn(due, utcOffset)}';
}

/// "16:00", in IST: the 24-hour clock the app's screens use.
String formatIstClock(int ms) => DateFormat('HH:mm', 'en_US').format(istWallClock(ms));

/// Ordinary leading words that read better in lower case after "Asked about".
/// Anything else (a brand, company or person name, or an acronym) keeps its case.
const Set<String> _lcLeadWords = {
  'A', 'An', 'The', 'Some', 'New', 'Bulk', 'Urgent', 'Full', 'Complete', 'Custom',
  'Quote', 'Quotes', 'Price', 'Prices', 'Pricing', 'Rate', 'Rates', 'Estimate', 'Cost', 'Charges',
  'Information', 'Details', 'Availability', 'Stock', 'Delivery', 'Order', 'Booking', 'Supply',
  'Sample', 'Samples', 'Catalogue', 'Catalog', 'Brochure', 'Discount', 'Offer',
  'Service', 'Repair', 'Installation', 'Fitting', 'Work', 'Interior', 'Floor', 'Flooring',
  'Wall', 'Kitchen', 'Bathroom', 'Roof', 'Tile', 'Tiles', 'Cement', 'Steel', 'Paint', 'Plumbing',
  'Site', 'Visit', 'Inspection', 'Demo', 'Trial', 'Help', 'Support', 'Status', 'Update',
  'Buying', 'Ordering', 'Getting', 'Renting', 'Hiring', 'Checking', 'Confirming', 'Whether',
};

/// Lower-cases the first letter of an ordinary leading word ("A quote" -> "a quote"),
/// never of a name or an acronym ("GST bill", "iPhone" stay).
String _lcFirst(String s) {
  if (s.length < 2) return s;
  final m = RegExp(r'^([A-Z][a-z]*)(?:\s|$)').firstMatch(s);
  if (m == null || !_lcLeadWords.contains(m[1])) return s;
  return s[0].toLowerCase() + s.substring(1);
}

/// The User's choices on Today and on a Call: set a callback time, close it,
/// snooze, or mark the inquiry Not a lead. Every write is one transaction.
class CallbackRepository {
  CallbackRepository(this._m, this._clock);
  final MemoryDatabase _m;
  final Clock _clock;

  late final InquiryRepository _inquiries = InquiryRepository(_m, _clock);

  /// The open callback time on [callId], if any.
  CallbackMark? openOnCall(int callId) =>
      callbackMarks(_m).where((k) => k.callId == callId && k.open).firstOrNull;

  /// The open callback time for [personId], if any (the latest set).
  CallbackMark? openFor(int personId) {
    CallbackMark? best;
    for (final k in callbackMarks(_m)) {
      if (k.personId == personId && k.open && (best == null || k.setAt > best.setAt)) best = k;
    }
    return best;
  }

  /// "Call back today" on a Call: call this Person back at [dueAtMs], and
  /// show where it came from with this Call. Any other open callback time
  /// for the Person is replaced. Returns false when the Call is gone.
  bool schedule(int callId, int dueAtMs) => inTx(_m, () {
    final personId = _personOf(callId);
    if (personId == null) return false;
    for (final k in callbackMarks(_m)) {
      if (k.personId == personId && k.open && k.callId != callId) _m.setMeta(callbackKey(k.callId), null);
    }
    _write(callId, dueAtMs, done: false);
    return true;
  });

  /// "Call back later", "Tomorrow" or "Snooze" on a Today row: the Person's
  /// open callback time moves to [dueAtMs] (and keeps its Call); without
  /// one, it is set on [callId]. With [talked], New inquiries become
  /// Followed up.
  void reschedule(int personId, {required int callId, required int dueAtMs, bool talked = false}) => inTx(_m, () {
    final current = openFor(personId);
    if (current != null) {
      _write(current.callId, dueAtMs, done: false);
    } else if (_personOf(callId) == personId) {
      _write(callId, dueAtMs, done: false);
    }
    if (talked) _setInquiries(personId, from: const ['new'], to: InquiryState.followedUp);
  });

  /// "Done": the callback happened. Closes the Person's callback time (or
  /// leaves a closed one on [callId], which takes their missed calls and
  /// inquiries off Today until they call again), and New inquiries become
  /// Followed up. Promises stay as they are: they are marked done on their own.
  void done(int personId, {required int callId}) => inTx(_m, () {
    _close(personId, callId);
    _setInquiries(personId, from: const ['new'], to: InquiryState.followedUp);
  });

  /// "Not a lead": closes the callback and marks the Person's inquiries Not a lead.
  void notALead(int personId, {required int callId}) => inTx(_m, () {
    _close(personId, callId);
    _setInquiries(personId, from: const ['new', 'followed_up'], to: InquiryState.notLead);
  });

  /// Takes back a callback time on [callId] (Undo after "Call back today").
  void clear(int callId) => _m.setMeta(callbackKey(callId), null);

  void _close(int personId, int callId) {
    final now = _clock.nowMs();
    var closed = false;
    for (final k in callbackMarks(_m)) {
      if (k.personId == personId && k.open) {
        _write(k.callId, now, done: true);
        closed = true;
      }
    }
    if (!closed && _personOf(callId) == personId) _write(callId, now, done: true);
  }

  void _setInquiries(int personId, {required List<String> from, required InquiryState to}) {
    for (final r in _m.db.select(
      'SELECT i.call_id, i.state FROM inquiry i JOIN call c ON c.id = i.call_id WHERE c.person_id = ?',
      [personId],
    )) {
      if (from.contains(r['state'])) _inquiries.setState(r['call_id'] as int, to);
    }
  }

  int? _personOf(int callId) => _m.db.select('SELECT person_id FROM call WHERE id = ?', [callId]).firstOrNull?['person_id'] as int?;

  void _write(int callId, int dueAtMs, {required bool done}) => _m.setMetaJson(callbackKey(callId), {
    'due': dueAtMs,
    'state': done ? 'done' : 'open',
    'set': _clock.nowMs(),
  });
}
