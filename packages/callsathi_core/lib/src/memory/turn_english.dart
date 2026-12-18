/// English transcript lines (schema v8): one row per turn, made on demand
/// and kept, so a Call is translated at most once.
library;

import '../ports/ports.dart';
import 'database.dart';
import 'tx.dart';

class TurnEnglishRepository {
  TurnEnglishRepository(this._m, this._clock);
  final MemoryDatabase _m;
  final Clock _clock;

  /// The stored English line for each turn idx of [callId].
  Map<int, String> forCall(int callId) => {
    for (final r in _m.db.select('SELECT idx, text_en FROM turn_en WHERE call_id = ?', [callId]))
      r['idx'] as int: r['text_en'] as String,
  };

  /// Stores [lines] (turn idx to English). A line for a turn that no longer
  /// exists (the Call was erased or transcribed again meanwhile) is skipped.
  void save(int callId, Map<int, String> lines, {required String procVersion}) {
    if (lines.isEmpty) return;
    final now = _clock.nowMs();
    inTx(_m, () {
      final stmt = _m.db.prepare(
        'INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) '
        'SELECT ?1, ?2, ?3, ?4, ?5 WHERE EXISTS (SELECT 1 FROM turn WHERE call_id = ?1 AND idx = ?2) '
        'ON CONFLICT(call_id, idx) DO UPDATE SET text_en = excluded.text_en, proc_version = excluded.proc_version, '
        'created_at = excluded.created_at',
      );
      try {
        for (final e in lines.entries) {
          stmt.execute([callId, e.key, e.value, procVersion, now]);
        }
      } finally {
        stmt.close();
      }
    });
  }
}
