/// Missed-call triage (SPEC story 86): missed calls ranked by what is pending
/// with each Person, not by time. Query-only and plain Dart.
///
/// One item per Person with a missed Call in the window and no later answered
/// or outgoing Call (in or out) with that Person. Sample and replay Calls are
/// left out. Private people never have rows, so they need no special case.
///
/// Order: safe items by [missedTriageScore] (highest first), then by the most
/// recent missed Call; risky items (the latest missed Call was Be careful or
/// Likely scam) always come last, in the same order among themselves. Risk
/// never raises an item.
library;

import 'dart:convert';

import '../dto/dtos.dart' show TrustReason, TrustState;
import '../dto/enums.dart';
import '../trust/fusion.dart' show WarningStrength;
import 'database.dart';
import 'models.dart';
import 'tasks.dart' show firmPromiseConfidence;
import 'values.dart';

/// Score weights, per open firm Promise with the Person.
const int triageWeightYouOweOverdue = 40;
const int triageWeightYouOwe = 20;
const int triageWeightOwedToYouOverdue = 15;
const int triageWeightOwedToYou = 8;

/// Score per missed attempt, counted up to [triageMaxAttemptsScored]. The
/// cap (2 x 3 = 6) stays below the smallest Promise weight, so redialling
/// never outranks anything pending.
const int triageWeightAttempt = 2;
const int triageMaxAttemptsScored = 3;

/// The ranking score for one Person. Pure: an overdue Promise the User owes
/// weighs most, then one the User owes, then Promises owed to the User
/// (overdue first); each missed attempt adds a little, capped so a redialler
/// cannot outrank money owed. Trust is not part of the score (see
/// [compareTriage]).
int missedTriageScore({
  int youOweOverdue = 0,
  int youOweOpen = 0,
  int owedToYouOverdue = 0,
  int owedToYouOpen = 0,
  int missedCount = 0,
}) =>
    youOweOverdue * triageWeightYouOweOverdue +
    youOweOpen * triageWeightYouOwe +
    owedToYouOverdue * triageWeightOwedToYouOverdue +
    owedToYouOpen * triageWeightOwedToYou +
    (missedCount < triageMaxAttemptsScored ? missedCount : triageMaxAttemptsScored) * triageWeightAttempt;

/// One Person to call back.
class TriageItem {
  const TriageItem({
    required this.personId,
    required this.label,
    required this.displayName,
    required this.role,
    required this.e164,
    required this.missedCount,
    required this.lastMissedAt,
    required this.openPromiseCount,
    required this.trustLevel,
    required this.score,
    required this.reason,
    this.softVoice = false,
  });

  final int personId;

  /// "Raju (courier)" or "Unsaved number".
  final String label;

  /// The name when it may be shown, else null.
  final String? displayName;
  final String? role;

  /// The number of the latest missed Call.
  final String e164;

  /// Missed Calls in the window since the last answered or outgoing Call.
  final int missedCount;
  final int lastMissedAt;

  /// Open firm Promises with this Person, both ways.
  final int openPromiseCount;

  /// The Trust level of the latest missed Call.
  final TrustLevel trustLevel;
  final int score;

  /// "You owe ₹12,000, by Fri 18 Dec · called 3 times"
  final String reason;

  /// The latest missed Call was only the soft voice level ("Voice sounds
  /// unusual"): still [risky] (something to check), but never called Be
  /// careful.
  final bool softVoice;

  /// The latest missed Call was Be careful or Likely scam: shown last and
  /// flagged, never ranked up.
  bool get risky => trustLevel == TrustLevel.beCareful || trustLevel == TrustLevel.likelyScam;
}

/// Whether a stored Call's level and reasons are the soft voice level only.
/// A broken reasons column reads as not soft.
bool storedSoftVoice(String trustLevelWire, String? reasonsJson) {
  final level = TrustLevel.fromWire(trustLevelWire);
  if (level != TrustLevel.beCareful || reasonsJson == null) return false;
  try {
    final reasons = [
      for (final j in jsonDecode(reasonsJson) as List) TrustReason.fromJson((j as Map).cast<String, Object?>()),
    ];
    return WarningStrength.of(TrustState(level: level, reasons: reasons)) == WarningStrength.soft;
  } on Object {
    return false;
  }
}

/// Triage order: safe before risky, then higher score, then the more recent
/// missed Call, then person id (stable).
int compareTriage(TriageItem a, TriageItem b) {
  if (a.risky != b.risky) return a.risky ? 1 : -1;
  final s = b.score.compareTo(a.score);
  if (s != 0) return s;
  final t = b.lastMissedAt.compareTo(a.lastMissedAt);
  return t != 0 ? t : a.personId.compareTo(b.personId);
}

/// People to call back for missed Calls in the [window] before [nowMs], in
/// triage order. Sample rows are left out unless [includeSample] (the
/// sample-only demo database, where every row is a sample).
List<TriageItem> rankMissedCalls(MemoryDatabase m,
    {required int nowMs, Duration window = const Duration(days: 7), bool includeSample = false}) {
  final since = nowMs - window.inMilliseconds;
  // A constant SQL literal, never user input.
  final sample = includeSample ? '1' : '0';
  // Per Person: missed Calls in the window after their last answered or
  // outgoing Call (any time). Only People whose latest missed Call has no
  // later in/out Call qualify.
  final groups = m.db.select(
    'SELECT mc.person_id, COUNT(*) AS n, MAX(mc.started_at) AS last_at FROM call mc '
    "WHERE mc.direction = 'missed' AND (mc.is_sample = 0 OR $sample) AND mc.is_replay = 0 "
    'AND mc.started_at >= ? AND mc.started_at <= ? '
    'AND NOT EXISTS (SELECT 1 FROM call c WHERE c.person_id = mc.person_id '
    "  AND c.direction IN ('in','out') AND (c.is_sample = 0 OR $sample) AND c.is_replay = 0 AND c.started_at > mc.started_at) "
    'GROUP BY mc.person_id',
    [since, nowMs],
  );

  final items = <TriageItem>[];
  for (final g in groups) {
    final personId = g['person_id'] as int;
    final missedCount = g['n'] as int;
    final lastAt = g['last_at'] as int;
    final last = m.db.select(
      "SELECT e164, trust_level, trust_reasons_json FROM call WHERE person_id = ? AND direction = 'missed' AND started_at = ? "
      'AND (is_sample = 0 OR $sample) AND is_replay = 0 ORDER BY id DESC LIMIT 1',
      [personId, lastAt],
    ).firstOrNull;
    // Erased by another engine between the reads.
    if (last == null) continue;
    final personRows = m.db.select('SELECT * FROM person WHERE id = ?', [personId]);
    if (personRows.isEmpty) continue;
    final person = PersonRow.fromRow(personRows.first);
    final promises = [
      for (final r in m.db.select(
        'SELECT pr.* FROM promise pr JOIN call c ON c.id = pr.call_id '
        "WHERE pr.person_id = ? AND pr.status = 'open' "
        'AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) '
        'AND (c.is_sample = 0 OR $sample) AND c.is_replay = 0 ORDER BY pr.due_at IS NULL, pr.due_at, pr.id',
        [personId, firmPromiseConfidence],
      ))
        PromiseRow.fromRow(r)
    ];
    bool overdue(PromiseRow p) => p.dueAt != null && p.dueAt! < nowMs;
    final youOwe = [for (final p in promises) if (p.owedBy == OwedBy.user) p];
    final owedToYou = [for (final p in promises) if (p.owedBy == OwedBy.other) p];
    final youOweOverdue = youOwe.where(overdue).length;
    final owedToYouOverdue = owedToYou.where(overdue).length;
    final trust = TrustLevel.fromWire(last['trust_level'] as String);
    final soft = storedSoftVoice(last['trust_level'] as String, last['trust_reasons_json'] as String?);
    final score = missedTriageScore(
      youOweOverdue: youOweOverdue,
      youOweOpen: youOwe.length - youOweOverdue,
      owedToYouOverdue: owedToYouOverdue,
      owedToYouOpen: owedToYou.length - owedToYouOverdue,
      missedCount: missedCount,
    );
    items.add(TriageItem(
      personId: personId,
      label: person.label,
      displayName: person.hasShowableName ? person.displayName : null,
      role: person.role,
      e164: last['e164'] as String,
      missedCount: missedCount,
      lastMissedAt: lastAt,
      openPromiseCount: promises.length,
      trustLevel: trust,
      score: score,
      reason: _reason(
        youOwe: youOwe,
        owedToYou: owedToYou,
        missedCount: missedCount,
        trust: trust,
        softVoice: soft,
        nowMs: nowMs,
      ),
      softVoice: soft,
    ));
  }
  items.sort(compareTriage);
  return items;
}

/// The short English reason line, most pressing thing first.
String _reason({
  required List<PromiseRow> youOwe,
  required List<PromiseRow> owedToYou,
  required int missedCount,
  required TrustLevel trust,
  required int nowMs,
  bool softVoice = false,
}) {
  final parts = <String>[];
  if (trust == TrustLevel.likelyScam) parts.add('Likely scam call');
  // The soft voice level's own line ("Unusual voice on the last call") is
  // shown beside the reason, so it adds nothing here and never "Be careful".
  if (trust == TrustLevel.beCareful && !softVoice) parts.add('Be careful: flagged call');
  // The most pressing Promise: overdue first, then the soonest due (lists are
  // already sorted by due date, undated last).
  PromiseRow? pick(List<PromiseRow> ps) =>
      ps.where((p) => p.dueAt != null && p.dueAt! < nowMs).firstOrNull ?? ps.firstOrNull;
  final top = pick(youOwe);
  final topOther = top == null ? pick(owedToYou) : null;
  // "You owe ₹5,000" for money; "You owe: Deliver tiles" for anything else.
  String owe(String lead, PromiseRow p) => '$lead${p.amountPaise != null ? ' ' : ': '}${_promiseText(p, nowMs)}';
  if (top != null) parts.add(owe('You owe', top));
  if (topOther != null) parts.add(owe('Owes you', topOther));
  final more = youOwe.length + owedToYou.length - 1;
  if (more > 0) parts.add('+$more more ${more == 1 ? 'Promise' : 'Promises'}');
  final calls = missedCount == 1 ? 'once' : '$missedCount times';
  parts.add(parts.isEmpty ? 'Called $calls' : 'called $calls');
  return parts.join(' · ');
}

String _promiseText(PromiseRow p, int nowMs) {
  final what = p.amountPaise != null ? formatRupees(p.amountPaise!) : p.what;
  if (p.dueAt == null) return what;
  return p.dueAt! < nowMs ? '$what, overdue since ${formatDay(p.dueAt!)}' : '$what, by ${formatDayWithWeekday(p.dueAt!)}';
}
