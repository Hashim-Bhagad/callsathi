import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// SPEC: each schema version upgrades a populated database in a transaction.
/// For every older version, a Memory file is built at exactly that version,
/// filled with rows, then opened (which migrates it to the latest).
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('cs_migrate'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// Applies migrations 1..[version] the way `MemoryDatabase.migrate` does.
  String buildAt(int version) {
    final path = '${dir.path}/v$version.db';
    final db = sqlite3.open(path);
    db.execute('PRAGMA foreign_keys = ON');
    for (var v = 0; v < version; v++) {
      db.execute('BEGIN IMMEDIATE');
      for (final stmt in migrations[v]) {
        db.execute(stmt);
      }
      db.execute('PRAGMA user_version = ${v + 1}');
      db.execute('COMMIT');
    }
    expect(db.select('PRAGMA user_version').first.columnAt(0), version);

    db.execute("INSERT INTO meta(key, value) VALUES ('call_log_watermark', '123')");
    db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
    db.execute("INSERT INTO person_fts(rowid, display_name) VALUES (1, 'Raju')");
    db.execute(
      "INSERT INTO call(id, person_id, source_key, e164, direction, started_at, duration_s, pinned) "
      "VALUES (1, 1, 'k1', '+919800000002', 'in', 1000, 95, 1)",
    );
    db.execute(
      'INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
      "VALUES (5, 1, 1, 0, 0, 1, 0, 1000, 'dakiya aaya')",
    );
    db.execute(
      'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) '
      "VALUES (5, 'The postman came', 'dakiya postman', 'Raju', 'dakiya aaya')",
    );
    // A queued cleanup job parked at "never" (v3 moves it to now) and a done
    // one with a payload (v3 clears it).
    db.execute(
      "INSERT INTO job(id, kind, state, next_run_at, payload_json, created_at) "
      "VALUES (1, 'cleanup', 'queued', 8640000000000000, '{\"paths\":[]}', 0)",
    );
    db.execute(
      "INSERT INTO job(id, kind, state, next_run_at, payload_json, created_at) "
      "VALUES (2, 'cleanup', 'done', 0, '{\"paths\":[]}', 0)",
    );
    db.execute(
      "INSERT INTO job(id, kind, call_id, state, next_run_at, payload_json, created_at) "
      "VALUES (3, 'digest', 1, 'queued', 5000, '{\"x\":1}', 0)",
    );
    db.close();
    return path;
  }

  for (var version = 1; version < latestSchemaVersion; version++) {
    test('a populated v$version database upgrades to v$latestSchemaVersion with its data', () {
      final m = MemoryDatabase.open(buildAt(version), requireCipher: false);
      try {
        final db = m.db;
        expect(m.schemaVersion, latestSchemaVersion);
        expect(m.getMeta('call_log_watermark'), '123');
        expect(db.select('SELECT display_name FROM person WHERE id = 1').single['display_name'], 'Raju');
        final call = db.select('SELECT e164, duration_s, pinned FROM call WHERE id = 1').single;
        expect([call['e164'], call['duration_s'], call['pinned']], ['+919800000002', 95, 1]);
        expect(db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'postman'"), hasLength(1));
        expect(db.select("SELECT rowid FROM person_fts WHERE person_fts MATCH 'raju'"), hasLength(1));

        // v2 and v3 columns exist on old rows.
        final jobs = {
          for (final r in db.select('SELECT id, next_run_at, payload_json, lease_until, claim_token FROM job'))
            r['id']: r,
        };
        expect(jobs.keys, unorderedEquals([1, 2, 3]));
        expect(jobs[3]!['payload_json'], '{"x":1}');
        expect(jobs[3]!['next_run_at'], 5000);
        expect(jobs[3]!['lease_until'], isNull);
        expect(jobs[3]!['claim_token'], isNull);
        if (version < 3) {
          expect(jobs[1]!['next_run_at'], 0, reason: 'v3 runs parked cleanup now');
          expect(jobs[2]!['payload_json'], isNull, reason: 'v3 drops finished cleanup payloads');
        }

        // v2 indexes and v4 triggers are in place.
        final names = {for (final r in db.select('SELECT name FROM sqlite_master')) r['name'] as String};
        expect(names, containsAll(['job_call_state', 'person_last_call', 'vector_gen_passage_ai']));

        // The upgraded file still works: cascades and FTS cleanup.
        db.execute('DELETE FROM person WHERE id = 1');
        expect(db.select('SELECT * FROM call'), isEmpty);
        expect(db.select('SELECT * FROM job WHERE id = 3'), isEmpty);
        expect(db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'postman'"), isEmpty);
      } finally {
        m.close();
      }
    });
  }

  test('a failing step rolls back to the old version with the data intact', () {
    final path = buildAt(1);
    // Block v2: an index with the same name as one v2 creates.
    final raw = sqlite3.open(path);
    raw.execute('CREATE INDEX promise_call ON promise(call_id)');
    raw.close();
    expect(() => MemoryDatabase.open(path, requireCipher: false), throwsA(isA<SqliteException>()));
    final after = sqlite3.open(path);
    try {
      expect(after.select('PRAGMA user_version').first.columnAt(0), 1);
      expect(after.select('SELECT name FROM sqlite_master WHERE name = ?', ['person_last_call']), isEmpty);
      expect(after.select("SELECT value FROM meta WHERE key = 'call_log_watermark'").single['value'], '123');
      expect(after.select('PRAGMA table_info(job)').map((r) => r['name']), isNot(contains('lease_until')));
    } finally {
      after.close();
    }
  });
}
