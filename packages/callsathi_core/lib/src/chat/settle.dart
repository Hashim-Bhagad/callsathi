/// What a Promise says now (ADR-0012): the latest word wins, from a call or
/// a message, but a message from someone else never changes money, and never
/// brings forward a date for something the User owes. Those are New terms,
/// which wait for the User.
///
/// The terms are always worked out again from what was said first and every
/// message about it, in the order they were sent. So an edited or deleted
/// message, and an Undo, need no code of their own.
library;

import 'package:sqlite3/sqlite3.dart' show Row;

import '../dto/enums.dart';
import '../memory/database.dart';
import '../memory/tasks.dart';
import '../memory/values.dart';

/// The Promise a message is about: one made on a call, or one made in a chat.
class DealRef {
  const DealRef.call(int id) : promiseId = id, rootId = null;
  const DealRef.chat(int id) : promiseId = null, rootId = id;
  final int? promiseId;

  /// `chat_fact.id` of the message that made it.
  final int? rootId;

  /// One number for the AI: chat Promises are negative.
  int get aiId => promiseId ?? -rootId!;
  static DealRef fromAiId(int id) => id < 0 ? DealRef.chat(-id) : DealRef.call(id);

  @override
  bool operator ==(Object other) => other is DealRef && other.promiseId == promiseId && other.rootId == rootId;
  @override
  int get hashCode => Object.hash(promiseId, rootId);
}

/// What one message did to the Promise.
class TermsStep {
  TermsStep({required this.factId, required this.sentAtMs});
  final int factId;
  final int sentAtMs;

  /// Details that changed the Promise.
  bool amountApplied = false, dueApplied = false;

  /// Details that differ but may not change it by themselves (New terms).
  bool amountOffered = false, dueOffered = false;

  /// Of those, the ones no newer message has replaced: they wait for the User.
  bool amountWaits = false, dueWaits = false;

  bool get offers => amountOffered || dueOffered;
  bool get waits => amountWaits || dueWaits;
}

class _Terms {
  _Terms(this.what, this.amount, this.due, this.phrase);
  _Terms.of(Row r) : this(r['what'] as String, r['amount_paise'] as int?, r['due_at'] as int?, r['due_phrase'] as String?);
  String what;
  int? amount;
  int? due;
  String? phrase;
}

bool _sameDay(int a, int b) => istDate(a) == istDate(b);

typedef _Table = ({String messages, String key});
_Table _table(DealRef d) =>
    d.promiseId != null ? (messages: 'fact_match', key: 'promise_id') : (messages: 'chat_follow', key: 'root_id');

/// The terms of [deal] now, and what each message about it did.
({_Terms now, List<TermsStep> steps, List<Row> rows}) _replay(MemoryDatabase m, DealRef deal, {Row? current}) {
  final row = current ?? _dealRow(m, deal)!;
  final owedBy = OwedBy.fromWire(row['owed_by'] as String);
  // Nobody owes a Plan, so either side moves it.
  final plan = deal.rootId != null && m.db.select('SELECT 1 FROM chat_plan WHERE fact_id = ?', [deal.rootId]).isNotEmpty;
  final start = m.db.select('SELECT * FROM promise_start WHERE promise_id IS ? AND fact_id IS ?', [deal.promiseId, deal.rootId]);
  final now = _Terms.of(start.isEmpty ? row : start.first);
  _carryOver(m, deal, now, row['said_at'] as int);
  final firstWhat = now.what, firstAmount = now.amount;
  final t = _table(deal);
  final rows = m.db.select(
    'SELECT x.state, x.decided_at, f.* FROM ${t.messages} x JOIN chat_fact f ON f.id = x.fact_id '
    'WHERE x.${t.key} = ? AND f.sent_at > ? ORDER BY f.sent_at, f.id',
    [deal.promiseId ?? deal.rootId, row['said_at']],
  );
  final steps = <TermsStep>[];
  for (final f in rows) {
    final step = TermsStep(factId: f['id'] as int, sentAtMs: f['sent_at'] as int);
    final amount = f['amount_paise'] as int?, due = f['due_at'] as int?;
    final byUser = f['by_user'] == 1;
    final decided = f['decided_at'] != null;
    final kept = decided && f['state'] == 'use_call', taken = decided && f['state'] == 'use_chat';
    // The User said no to what waited; what it changed by itself stays.
    final refused = decided && f['state'] == 'superseded';
    // What waited before this message, and is said again or replaced here.
    final waiting = [for (final (i, s) in steps.indexed) if (s.waits) rows[i]];
    final old = now.due;
    final phrase = f['due_phrase'] as String?;
    // "8 pm" is a new time on the same day; "tomorrow" only says the day
    // again. "Make it 8" moves a Plan, though it is no clear time.
    final newTime = old != due && dueTimeOfDayMinutes(phrase) != null;
    final amountDiffers = amount != null && amount != now.amount;
    final dueDiffers = due != null && (old == null || !_sameDay(old, due) || newTime || (plan && phrase != now.phrase));
    if (kept) {
      step.amountOffered = amountDiffers;
      step.dueOffered = dueDiffers;
    } else {
      final byOwer = byUser == (owedBy == OwedBy.user);
      if (amountDiffers) {
        // The User's own word: what they will pay, or a yes to New terms.
        final agreed = byUser && (byOwer || waiting.any((w) => w['by_user'] == 0 && w['amount_paise'] == amount));
        if (taken || agreed) {
          now.amount = amount;
          step.amountApplied = true;
          // A wording that repeats the old amount ("Pay 4.5 lakh") would now be wrong.
          if (firstAmount != null && amount != firstAmount && RegExp(r'\d').hasMatch(firstWhat)) now.what = '${f['what']}, ${formatRupees(amount)}';
        } else {
          step.amountOffered = true;
          step.amountWaits = !refused;
        }
      }
      if (dueDiffers) {
        // Whoever owes it moves their own date. The other side can only give
        // more time; less time is a demand, so it waits.
        final agreed = byUser && waiting.any((w) => w['by_user'] == 0 && w['due_at'] != null && _sameDay(w['due_at'] as int, due));
        if (taken || plan || byOwer || agreed || (old != null && due > old)) {
          now.due = due;
          now.phrase = phrase;
          step.dueApplied = true;
        } else {
          step.dueOffered = true;
          step.dueWaits = !refused;
        }
      }
      if (now.amount == firstAmount) now.what = firstWhat;
    }
    // The newest message about each detail is the one that counts.
    for (final s in steps) {
      if (amount != null) s.amountWaits = false;
      if (due != null) s.dueWaits = false;
    }
    steps.add(step);
  }
  return (now: now, steps: steps, rows: rows);
}

/// A later call that says a Promise again without a detail ("theek hai, 5.2
/// lakh") keeps the one agreed before.
void _carryOver(MemoryDatabase m, DealRef deal, _Terms now, int saidAt) {
  if (deal.promiseId == null || (now.amount != null && now.due != null)) return;
  for (final r in m.db.select(
    'SELECT o.amount_paise, o.due_at, o.due_phrase, c.started_at AS at FROM promise_follow pf JOIN promise o ON o.id = pf.old_promise_id '
    'JOIN call c ON c.id = o.call_id WHERE pf.promise_id = ?1 '
    'UNION ALL SELECT f.amount_paise, f.due_at, f.due_phrase, f.sent_at FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id '
    'WHERE fm.promise_id = ?1 AND f.sent_at <= ?2 ORDER BY at DESC',
    [deal.promiseId, saidAt],
  )) {
    now.amount ??= r['amount_paise'] as int?;
    if (now.due == null && r['due_at'] != null) {
      now.due = r['due_at'] as int;
      now.phrase = r['due_phrase'] as String?;
    }
  }
}

Row? _dealRow(MemoryDatabase m, DealRef deal) {
  final rows = deal.promiseId != null
      ? m.db.select('SELECT pr.*, c.started_at AS said_at FROM promise pr JOIN call c ON c.id = pr.call_id WHERE pr.id = ?', [deal.promiseId])
      : m.db.select('SELECT f.*, f.sent_at AS said_at FROM chat_fact f WHERE f.id = ?', [deal.rootId]);
  return rows.isEmpty ? null : rows.first;
}

/// What each message about [deal] did, oldest first.
List<TermsStep> stepsOf(MemoryDatabase m, DealRef deal) => _dealRow(m, deal) == null ? const [] : _replay(m, deal).steps;

/// Brings [deal] up to date with the messages about it. True when its terms
/// changed. Call inside a transaction.
bool settleDeal(MemoryDatabase m, DealRef deal) {
  final row = _dealRow(m, deal);
  if (row == null) return false;
  final r = _replay(m, deal, current: row);
  final t = _table(deal);
  for (final (i, s) in r.steps.indexed) {
    final f = r.rows[i];
    if (f['decided_at'] != null) continue;
    final state = s.offers
        ? (s.waits ? 'differs' : 'superseded')
        : (s.amountApplied || s.dueApplied ? 'use_chat' : 'agrees');
    if (state != f['state']) m.db.execute('UPDATE ${t.messages} SET state = ? WHERE fact_id = ?', [state, s.factId]);
  }
  final before = _Terms.of(row), now = r.now;
  if (before.what == now.what && before.amount == now.amount && before.due == now.due && before.phrase == now.phrase) return false;
  m.db.execute(
    'INSERT INTO promise_start(promise_id, fact_id, what, amount_paise, due_at, due_phrase, user_confirmed) SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7 '
    'WHERE NOT EXISTS (SELECT 1 FROM promise_start WHERE promise_id IS ?1 AND fact_id IS ?2)',
    [
      deal.promiseId, deal.rootId, before.what, before.amount, before.due, before.phrase, //
      deal.promiseId == null ? 0 : row['user_confirmed'],
    ],
  );
  m.db.execute(
    'UPDATE ${deal.promiseId != null ? 'promise' : 'chat_fact'} SET what = ?, amount_paise = ?, due_at = ?, due_phrase = ? WHERE id = ?',
    [now.what, now.amount, now.due, now.phrase, deal.promiseId ?? deal.rootId],
  );
  if (deal.promiseId case final id?) syncTaskForPromise(m.db, id);
  return true;
}

/// A call was read again, so its Promise has the call's own terms once more:
/// those are the start now, and the messages apply on top.
void resettleAfterCall(MemoryDatabase m, int promiseId) {
  m.db.execute('DELETE FROM promise_start WHERE promise_id = ?', [promiseId]);
  settleDeal(m, DealRef.call(promiseId));
}

/// Before removing messages matching [where], folds only the ones the User
/// accepted into the Promise row and drops `promise_start`, so anything
/// changed by itself goes back when [settleDeal] runs afterwards.
void bakeAccepted(MemoryDatabase m, int promiseId, String where, List<Object?> args) {
  final row = _dealRow(m, DealRef.call(promiseId));
  if (row == null) return;
  final start = m.db.select('SELECT * FROM promise_start WHERE promise_id = ?', [promiseId]);
  final now = _Terms.of(start.isEmpty ? row : start.first);
  final firstWhat = now.what, firstAmount = now.amount;
  final accepted = m.db.select(
    'SELECT f.* FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id '
    "WHERE fm.promise_id = ? AND fm.state = 'use_chat' AND fm.decided_at IS NOT NULL AND f.sent_at > ? AND ($where) "
    'ORDER BY f.sent_at, f.id',
    [promiseId, row['said_at'], ...args],
  );
  for (final f in accepted) {
    final amount = f['amount_paise'] as int?, due = f['due_at'] as int?;
    if (amount != null && amount != now.amount) {
      now.amount = amount;
      if (firstAmount != null && amount != firstAmount && RegExp(r'\d').hasMatch(firstWhat)) now.what = '${f['what']}, ${formatRupees(amount)}';
    }
    final old = now.due;
    final phrase = f['due_phrase'] as String?;
    final newTime = old != due && dueTimeOfDayMinutes(phrase) != null;
    if (due != null && (old == null || !_sameDay(old, due) || newTime)) {
      now.due = due;
      now.phrase = phrase;
    }
    if (now.amount == firstAmount) now.what = firstWhat;
  }
  m.db.execute(
    'UPDATE promise SET what = ?, amount_paise = ?, due_at = ?, due_phrase = ? WHERE id = ?',
    [now.what, now.amount, now.due, now.phrase, promiseId],
  );
  m.db.execute('DELETE FROM promise_start WHERE promise_id = ?', [promiseId]);
  syncTaskForPromise(m.db, promiseId);
}

/// The Promises that messages matching [where] (on `chat_fact f`) are about.
/// Read before those messages are deleted, then settle each.
Set<DealRef> dealsOf(MemoryDatabase m, String where, List<Object?> args) => {
  for (final r in m.db.select(
    'SELECT fm.promise_id, NULL AS root_id FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id WHERE $where '
    'UNION SELECT NULL, cf.root_id FROM chat_follow cf JOIN chat_fact f ON f.id = cf.fact_id WHERE $where',
    [...args, ...args],
  ))
    r['promise_id'] == null ? DealRef.chat(r['root_id'] as int) : DealRef.call(r['promise_id'] as int),
};
