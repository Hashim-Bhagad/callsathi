// Small raw-SQL builders for the digest and triage tests.
import 'package:callsathi_core/callsathi_core.dart';

const ist = Duration(hours: 5, minutes: 30);

/// Unix ms of an IST wall-clock time.
int istMs(int y, int mo, int d, [int h = 0, int mi = 0]) =>
    DateTime.utc(y, mo, d, h, mi).subtract(ist).millisecondsSinceEpoch;

class Mem {
  final m = MemoryDatabase.inMemory();
  int _keys = 0;

  int person({String? name, String? role, bool saved = true}) {
    m.db.execute(
      'INSERT INTO person(display_name, name_source, contact_lookup_key, role, updated_at) VALUES (?, ?, ?, ?, 0)',
      [name, saved ? 'saved' : 'inferred', saved && name != null ? 'lk:$name' : null, role],
    );
    return m.db.lastInsertRowId;
  }

  int call(int personId, int at,
      {String direction = 'in', String e164 = '+919800000000', String trust = 'unchecked', bool sample = false, bool replay = false}) {
    m.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level, is_sample, is_replay) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [personId, 'k${_keys++}', e164, direction, at, trust, sample ? 1 : 0, replay ? 1 : 0],
    );
    return m.db.lastInsertRowId;
  }

  int promise(int callId, int personId,
      {String owedBy = 'user', String what = 'Send the advance', int? amountPaise, int? dueAt, String status = 'open', double confidence = 0.9}) {
    m.db.execute(
      'INSERT INTO promise(call_id, person_id, owed_by, what, amount_paise, due_at, status, confidence, extraction_key) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [callId, personId, owedBy, what, amountPaise, dueAt, status, confidence, 'x${_keys++}'],
    );
    return m.db.lastInsertRowId;
  }
}
