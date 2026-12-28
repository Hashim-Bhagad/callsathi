/// "Help me on calls with Ramesh": the User's yes, per Saved contact, for live
/// text on their calls (ADR-0007). With it, a changed price is caught while
/// they talk, with no tap on each call.
///
/// Nothing here ever turns help on by itself. [LiveHelp.candidates] only finds
/// who is worth asking about.
library;

import 'dart:convert';

import 'database.dart';
import 'tasks.dart' show firmPromiseConfidence;
import 'tx.dart';

/// `meta` key of the User's answer for one Person. Deleted with the Person: a
/// reused id must not inherit a yes.
String liveHelpKey(int personId) => 'live_help:$personId';

/// Someone the Settings list shows.
typedef LiveHelpPerson = ({int personId, String name, String? role, bool on});

class LiveHelp {
  const LiveHelp(this._m);

  final MemoryDatabase _m;

  /// After one "Not now", the same Person may come up again this much later.
  static const askAgainMs = 30 * 24 * 60 * 60 * 1000;

  /// This many "Not now" and the User is not asked about them again.
  static const maxNotNow = 2;

  /// Family and friends promise and lend too. Someone with one of these roles
  /// is never suggested; the User can still turn help on for them.
  static const _personalRoles = {
    'mother', 'mom', 'mum', 'mummy', 'maa', 'father', 'dad', 'papa', 'parent', 'brother', 'bhai', 'sister', 'didi', //
    'behen', 'wife', 'husband', 'spouse', 'son', 'daughter', 'beta', 'beti', 'uncle', 'aunt', 'aunty', //
    'chacha', 'chachi', 'mama', 'mami', 'cousin', 'nephew', 'niece', 'grandfather', 'grandmother', 'dada', 'dadi',
    'nana', 'nani', 'friend', 'dost', 'relative', 'roommate', 'girlfriend', 'boyfriend', 'fiance',
  };

  /// Saved, still in Memory, not Private and not a Sample.
  static const _eligible =
      'p.contact_lookup_key IS NOT NULL AND p.is_sample = 0 '
      'AND NOT EXISTS (SELECT 1 FROM private_contact pc WHERE pc.lookup_key = p.contact_lookup_key)';

  /// Business was talked on call `c`: an amount said for an item or a
  /// quantity, or a firm Promise with a day on a call that names one of the
  /// three. Never a replay, or a call that ended as a Likely scam.
  static const _business =
      "c.is_replay = 0 AND NOT (c.trust_level = 'likely_scam' AND c.trust_mistake = 0) AND ("
      "EXISTS (SELECT 1 FROM entity a JOIN entity b ON b.passage_id = a.passage_id AND b.kind IN ('item','quantity') "
      "WHERE a.call_id = c.id AND a.kind = 'amount' AND a.value_num IS NOT NULL) "
      'OR EXISTS (SELECT 1 FROM promise pr WHERE pr.call_id = c.id AND pr.due_at IS NOT NULL '
      'AND (pr.user_confirmed = 1 OR (pr.confidence >= $firmPromiseConfidence AND pr.needs_review = 0)) '
      "AND EXISTS (SELECT 1 FROM entity e WHERE e.call_id = c.id AND e.kind IN ('amount','quantity','item'))))";

  Map<String, Object?> _read(int personId) {
    final raw = _m.getMeta(liveHelpKey(personId));
    if (raw == null) return const {};
    try {
      return (jsonDecode(raw) as Map).cast<String, Object?>();
    } on Object {
      // Unreadable is not a yes.
      return const {};
    }
  }

  void _write(int personId, Map<String, Object?> v) => _m.setMetaJson(liveHelpKey(personId), v);

  bool _isEligible(int personId) =>
      _m.db.select('SELECT 1 FROM person p WHERE p.id = ? AND $_eligible', [personId]).isNotEmpty;

  /// The User said yes for this Person, and they are still someone it can be
  /// on for.
  bool isOn(int personId) => _read(personId)['on'] == true && _isEligible(personId);

  /// The User's own choice. Turning it off also ends the asking. Does nothing
  /// for someone who is not a Saved contact in Memory (an erase may have won).
  /// Returns whether it was stored.
  bool set(int personId, {required bool on}) => inTx(_m, () {
    if (!_isEligible(personId)) return false;
    _write(personId, {'on': on});
    return true;
  });

  void notNow(int personId, {required int nowMs}) => inTx(_m, () {
    if (!_isEligible(personId)) return;
    final n = _read(personId)['notNow'];
    _write(personId, {'notNow': (n is int ? n : 0) + 1, 'at': nowMs});
  });

  /// Undo of [set] or [notNow] right after it: the answer as [stored] gave it.
  void restore(int personId, String? answer) => inTx(_m, () {
    if (!_isEligible(personId)) return;
    if (answer == null) {
      _m.db.execute('DELETE FROM meta WHERE key = ?', [liveHelpKey(personId)]);
    } else {
      _m.setMeta(liveHelpKey(personId), answer);
    }
  });

  String? stored(int personId) => _m.getMeta(liveHelpKey(personId));

  /// Whether to ask "Help me on calls with ...?" on the page of [callId]:
  /// business was talked on that call, with a Saved contact the User has not
  /// answered for.
  bool shouldAsk(int callId, {required int nowMs}) {
    final rows = _m.db.select(
      'SELECT p.id, p.role FROM call c JOIN person p ON p.id = c.person_id WHERE c.id = ? AND $_eligible AND $_business',
      [callId],
    );
    if (rows.isEmpty || _personal(rows.first['role'] as String?)) return false;
    final v = _read(rows.first['id'] as int);
    if (v.containsKey('on')) return false;
    final n = v['notNow'], at = v['at'];
    if (n is! int || at is! int) return true;
    return n < maxNotNow && nowMs - at >= askAgainMs;
  }

  /// Who the Settings list shows: everyone help is on for, then the Saved
  /// contacts business was talked with, the latest call first.
  List<LiveHelpPerson> candidates() {
    final rows = _m.db.select(
      'SELECT p.id, p.display_name, p.role, '
      'EXISTS (SELECT 1 FROM call c WHERE c.person_id = p.id AND $_business) AS business '
      'FROM person p WHERE $_eligible ORDER BY p.last_call_at IS NULL, p.last_call_at DESC, p.id',
    );
    final all = <LiveHelpPerson>[
      for (final r in rows)
        if (_read(r['id'] as int)['on'] == true || (r['business'] == 1 && !_personal(r['role'] as String?)))
          (
            personId: r['id'] as int,
            name: r['display_name'] as String? ?? 'Saved contact',
            role: r['role'] as String?,
            on: _read(r['id'] as int)['on'] == true,
          ),
    ];
    return [...all.where((p) => p.on), ...all.where((p) => !p.on)];
  }

  static bool _personal(String? role) =>
      role != null &&
      role.toLowerCase().split(RegExp(r'[^\p{L}\p{M}]+', unicode: true)).any((w) => _personalRoles.contains(w));
}
