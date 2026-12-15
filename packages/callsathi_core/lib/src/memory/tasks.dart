/// The one place Task rows are created (FINAL_PLAN 3: "enforced in the one
/// function that creates Tasks").
library;

import 'package:sqlite3/sqlite3.dart';

/// Lowest confidence at which a Promise is firm (below: "Possible Promises").
const double firmPromiseConfidence = 0.6;

/// Brings the Task of one Promise in line with the rules:
/// a Task exists only for an open Promise the User owes that is firm
/// (confidence >= 0.6 and not awaiting review) or confirmed by the User.
/// Otherwise any draft Task is removed. Confirmed or done Tasks are kept
/// unless the Promise is no longer owed by the User.
///
/// Call inside a transaction. Returns the Task id, or null when none exists.
int? syncTaskForPromise(Database db, int promiseId) {
  final rows = db.select(
      'SELECT owed_by, what, due_at, status, confidence, needs_review, user_confirmed FROM promise WHERE id = ?',
      [promiseId]);
  if (rows.isEmpty) return null;
  final p = rows.first;
  final userOwes = p['owed_by'] == 'user';
  final confirmed = (p['user_confirmed'] as int) != 0;
  final firm = (p['confidence'] as num) >= firmPromiseConfidence && (p['needs_review'] as int) == 0;
  final wantTask = userOwes && p['status'] != 'cancelled' && (confirmed || firm);

  final existing = db.select('SELECT id, state FROM task WHERE promise_id = ?', [promiseId]);
  if (!wantTask) {
    if (existing.isNotEmpty && (!userOwes || existing.first['state'] == 'draft' || p['status'] == 'cancelled')) {
      db.execute('DELETE FROM task WHERE promise_id = ?', [promiseId]);
      return null;
    }
    return existing.isEmpty ? null : existing.first['id'] as int;
  }
  final title = p['what'] as String;
  if (existing.isEmpty) {
    final state = p['status'] == 'done' ? 'done' : 'draft';
    db.execute('INSERT INTO task(promise_id, title, due_at, state, target) VALUES (?, ?, ?, ?, ?)',
        [promiseId, title, p['due_at'], state, 'local']);
    return db.lastInsertRowId;
  }
  final id = existing.first['id'] as int;
  if (existing.first['state'] == 'draft') {
    db.execute('UPDATE task SET title = ?, due_at = ? WHERE id = ?', [title, p['due_at'], id]);
  }
  if (p['status'] == 'done') db.execute("UPDATE task SET state = 'done' WHERE id = ?", [id]);
  return id;
}
