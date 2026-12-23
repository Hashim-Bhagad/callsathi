/// Inquiry briefs (schema v7): new business inquiries from Unsaved people,
/// with the state the User sets on each (New, Followed up, Not a lead).
library;

import 'dart:convert';

import '../ingest/inquiry.dart';
import '../ports/ports.dart';
import 'database.dart';
import 'tx.dart';

enum InquiryState {
  newLead('new', 'New'),
  followedUp('followed_up', 'Followed up'),
  notLead('not_lead', 'Not a lead');

  const InquiryState(this.wire, this.label);
  final String wire;
  final String label;

  static InquiryState fromWire(String? s) => values.firstWhere((v) => v.wire == s, orElse: () => newLead);
}

class InquiryRow {
  const InquiryRow({
    required this.callId,
    required this.personId,
    required this.startedAt,
    required this.brief,
    required this.state,
    required this.updatedAt,
  });
  final int callId;
  final int personId;

  /// When the Call started.
  final int startedAt;
  final InquiryBrief brief;
  final InquiryState state;
  final int updatedAt;
}

class InquiryRepository {
  InquiryRepository(this._m, this._clock);
  final MemoryDatabase _m;
  final Clock _clock;

  static const _select =
      'SELECT i.call_id, i.brief_json, i.state, i.updated_at, c.person_id, c.started_at '
      'FROM inquiry i JOIN call c ON c.id = i.call_id';

  InquiryRow? _row(Map<String, Object?> r) {
    final Object? json;
    try {
      json = jsonDecode(r['brief_json'] as String);
    } on FormatException {
      return null;
    }
    final brief = InquiryBrief.fromJson(json);
    if (brief == null) return null;
    return InquiryRow(
      callId: r['call_id'] as int,
      personId: r['person_id'] as int,
      startedAt: r['started_at'] as int,
      brief: brief,
      state: InquiryState.fromWire(r['state'] as String?),
      updatedAt: r['updated_at'] as int,
    );
  }

  /// Stores the card for a Call, keeping the state the User already gave it.
  void save(int callId, InquiryBrief brief, {required String procVersion}) {
    final now = _clock.nowMs();
    _m.db.execute(
      'INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) VALUES (?, ?, ?, ?, ?) '
      'ON CONFLICT(call_id) DO UPDATE SET brief_json = excluded.brief_json, proc_version = excluded.proc_version, '
      'updated_at = excluded.updated_at',
      [callId, brief.encode(), procVersion, now, now],
    );
  }

  /// A fresh read found no inquiry: the card goes, unless the User already
  /// acted on it.
  void clear(int callId) =>
      _m.db.execute("DELETE FROM inquiry WHERE call_id = ? AND state = 'new'", [callId]);

  InquiryRow? byCall(int callId) {
    final rows = _m.db.select('$_select WHERE i.call_id = ?', [callId]);
    return rows.isEmpty ? null : _row(rows.first);
  }

  /// Newest Call first. "Not a lead" is left out unless [includeNotLead].
  List<InquiryRow> list({bool includeNotLead = false, int limit = 200}) => [
    for (final r in _m.db.select(
      '$_select ${includeNotLead ? '' : "WHERE i.state <> 'not_lead' "}ORDER BY c.started_at DESC, i.call_id DESC LIMIT ?',
      [limit],
    ))
      ?_row(r),
  ];

  int countNew() => _m.db.select("SELECT count(*) AS n FROM inquiry WHERE state = 'new'").first['n'] as int;

  /// Returns false when the Call has no inquiry.
  bool setState(int callId, InquiryState state) => inTx(_m, () {
    _m.db.execute('UPDATE inquiry SET state = ?, updated_at = ? WHERE call_id = ?', [
      state.wire,
      _clock.nowMs(),
      callId,
    ]);
    return _m.db.updatedRows > 0;
  });
}
