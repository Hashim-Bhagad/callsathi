import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:test/test.dart';

void main() {
  test('encrypted file: cipher present, FTS5 present, unreadable without the key', () {
    final dir = Directory.systemTemp.createTempSync('cs_db');
    final path = '${dir.path}/callsathi.db';
    final key = Uint8List.fromList(List.generate(32, (i) => i * 7 % 256));
    final m = MemoryDatabase.open(path, key: key);
    expect(m.info.cipherVersion, contains('Multiple Ciphers'));
    expect(m.info.fts5, isTrue);
    expect(m.schemaVersion, latestSchemaVersion);
    m.setMeta('call_log_watermark', '123');
    m.close();

    expect(
      () => MemoryDatabase.open(path, key: Uint8List(32)),
      throwsA(isA<StartupCheckFailed>().having((e) => e.message, 'message', contains('wrong key'))),
    );
    final again = MemoryDatabase.open(path, key: key);
    expect(again.getMeta('call_log_watermark'), '123');
    again.close();
    dir.deleteSync(recursive: true);
  });

  test('deleting a passage clears its FTS row; deleting a person cascades', () {
    final m = MemoryDatabase.inMemory();
    final db = m.db;
    db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
    db.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+911', 'in', 0)");
    db.execute("INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) "
        "VALUES (5, 1, 1, 0, 0, 1, 0, 1000, 'dakiya aaya')");
    db.execute("INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) "
        "VALUES (5, 'The postman came', 'dakiya postman mailman', 'Raju', 'dakiya aaya')");
    expect(db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'mailman'"), hasLength(1));
    db.execute('DELETE FROM person WHERE id = 1');
    expect(db.select('SELECT * FROM call'), isEmpty);
    expect(db.select('SELECT * FROM passage'), isEmpty);
    expect(db.select('SELECT * FROM passage_fts'), isEmpty);
    m.close();
  });

  test('no-FTS5 in-memory database creates plain rowid tables and keeps triggers working', () {
    final m = MemoryDatabase.inMemory(fts5Available: false);
    addTearDown(m.close);
    expect(m.info.fts5, isFalse);
    expect(m.schemaVersion, latestSchemaVersion);

    final ftsTables = {
      for (final r in m.db.select(
        "SELECT name, sql FROM sqlite_master WHERE type = 'table' AND name LIKE '%_fts'",
      ))
        r['name'] as String: r['sql'] as String,
    };
    expect(ftsTables.keys, unorderedEquals(['passage_fts', 'note_fts', 'person_fts']));
    for (final entry in ftsTables.entries) {
      expect(entry.value.toUpperCase(), isNot(contains('USING FTS5')), reason: entry.key);
      expect(entry.value.toUpperCase(), startsWith('CREATE TABLE '), reason: entry.key);
    }

    final db = m.db;
    db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
    db.execute(
      "INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) "
      "VALUES (1, 'Raju', 'plumber', '', '', 'Raju plumber')",
    );
    db.execute(
      "INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+911', 'in', 0)",
    );
    db.execute(
      "INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) "
      "VALUES (5, 1, 1, 0, 0, 1, 0, 1000, 'dakiya aaya')",
    );
    db.execute(
      "INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) "
      "VALUES (5, 'The postman came', 'dakiya postman mailman', 'Raju', 'dakiya aaya')",
    );
    db.execute("INSERT INTO note(id, person_id, kind, title, body, updated_at) VALUES (1, 1, 'general', 'T', 'B', 0)");
    db.execute("INSERT INTO note_section(id, note_id, idx, heading, body) VALUES (7, 1, 0, 'H', 'Body')");
    db.execute("INSERT INTO note_fts(rowid, heading, body) VALUES (7, 'H', 'Body')");

    db.execute("UPDATE passage_fts SET person_text = 'Raju plumber' WHERE rowid = 5");
    expect(db.select('SELECT person_text FROM passage_fts WHERE rowid = 5').single['person_text'], 'Raju plumber');

    db.execute('DELETE FROM person WHERE id = 1');
    expect(db.select('SELECT * FROM passage_fts'), isEmpty);
    expect(db.select('SELECT * FROM person_fts'), isEmpty);
    expect(db.select('SELECT * FROM note_fts'), isEmpty);
  });

  test('opening an FTS5-made file without FTS5 throws StartupCheckFailed with a clear message', () {
    final dir = Directory.systemTemp.createTempSync('cs_db_fts_fail');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/callsathi.db';
    final key = Uint8List.fromList(List.generate(32, (i) => (i * 11 + 3) % 256));

    final created = MemoryDatabase.open(path, key: key);
    expect(created.info.fts5, isTrue);
    created.close();

    expect(
      () => MemoryDatabase.open(path, key: key, fts5Available: false),
      throwsA(
        isA<StartupCheckFailed>().having(
          (e) => e.message,
          'message',
          allOf(contains('FTS5'), contains('passage_fts'), contains('without SQLite FTS5')),
        ),
      ),
    );
  });

  test('no-FTS5 file persists and stays in LIKE mode even when reopened with FTS5 compiled in', () {
    final dir = Directory.systemTemp.createTempSync('cs_db_no_fts');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/callsathi.db';
    final key = Uint8List.fromList(List.generate(32, (i) => (i * 13 + 5) % 256));

    final first = MemoryDatabase.open(path, key: key, fts5Available: false);
    expect(first.info.fts5, isFalse);
    first.setMeta('call_log_watermark', '456');
    first.close();

    final reopenedNoFts = MemoryDatabase.open(path, key: key, fts5Available: false);
    expect(reopenedNoFts.info.fts5, isFalse);
    expect(reopenedNoFts.getMeta('call_log_watermark'), '456');
    reopenedNoFts.close();

    // Even if a later build has FTS5 compiled in, existing plain *_fts tables
    // keep info.fts5 == false so queries never fail with MATCH on a plain table.
    final reopenedDefault = MemoryDatabase.open(path, key: key);
    expect(reopenedDefault.info.fts5, isFalse);
    expect(reopenedDefault.getMeta('call_log_watermark'), '456');
    reopenedDefault.close();
  });
}
