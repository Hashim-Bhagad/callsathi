/// Opens the one encrypted Memory file (SQLite3MultipleCiphers through the
/// sqlite3 package's build hooks; see `hooks.user_defines` in pubspec.yaml).
///
/// One connection per engine (Guard, app). WAL, busy_timeout 3000 ms,
/// foreign keys on, secure delete on.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'schema.dart';

class StartupCheckFailed implements Exception {
  StartupCheckFailed(this.message);
  final String message;
  @override
  String toString() => 'StartupCheckFailed: $message';
}

/// Facts the On-phone AI / Debug screens show about the store.
class StoreInfo {
  const StoreInfo({required this.sqliteVersion, required this.cipherVersion, required this.cipher, required this.fts5});
  final String sqliteVersion;

  /// e.g. "SQLite3 Multiple Ciphers 2.7.1". Null means NOT encrypted.
  final String? cipherVersion;
  final String? cipher;
  final bool fts5;
}

class MemoryDatabase {
  MemoryDatabase._(this.db, this.info);

  final Database db;
  final StoreInfo info;

  /// Opens (and creates, then migrates) the Memory file.
  ///
  /// [key] is the 32-byte key from Android Keystore. It is passed to
  /// SQLite3MultipleCiphers as a hex passphrase, which works the same way
  /// with the SQLCipher fallback. Pass `null` only in tests that opt out with
  /// [requireCipher] = false.
  ///
  /// If SQLite was built without FTS5 (or [fts5Available] is false for tests),
  /// Memory still opens using plain rowid tables for `*_fts` so search falls
  /// back to LIKE plus vectors. Opening an existing file that already holds
  /// `USING fts5` tables without FTS5 throws [StartupCheckFailed].
  static MemoryDatabase open(
    String path, {
    Uint8List? key,
    bool requireCipher = true,
    bool? fts5Available,
  }) {
    final db = sqlite3.open(path);
    try {
      if (key != null) {
        if (key.length != 32) throw ArgumentError('database key must be 32 bytes');
        db.execute("PRAGMA key = '${_hex(key)}'");
      }
      // Before the first read: another engine may hold the write lock (a
      // migration, a checkpoint), and SQLite's default is to fail at once.
      db.execute('PRAGMA busy_timeout = 3000');
      final probed = _checks();
      if (requireCipher && probed.cipherVersion == null) {
        // Dart can silently fall back to the system SQLite: refuse to store
        // calls unencrypted.
        throw StartupCheckFailed('SQLite3MultipleCiphers is not loaded; refusing to open Memory unencrypted');
      }
      try {
        db.select('SELECT count(*) FROM sqlite_master');
      } on SqliteException catch (e) {
        // Busy or locked is another engine at work, not a wrong key.
        if (e.resultCode == 5 || e.resultCode == 6) rethrow;
        throw StartupCheckFailed('Memory could not be opened with this key (wrong key, or not a Memory file)');
      }
      final compiledFts5 = (fts5Available ?? true) && probed.fts5;
      final schemaFts = _inspectFtsTables(db);
      if (!compiledFts5 && schemaFts.virtualTables.isNotEmpty) {
        throw StartupCheckFailed(
          'Memory file uses FTS5 tables (${schemaFts.virtualTables.join(', ')}), '
          'which cannot be opened without SQLite FTS5 support',
        );
      }
      // If an existing file already uses plain fallback *_fts tables, keep
      // using the LIKE path even on a SQLite build that has FTS5.
      final useFts5 = compiledFts5 && schemaFts.plainTables.isEmpty;
      final info = StoreInfo(
        sqliteVersion: probed.sqliteVersion,
        cipherVersion: probed.cipherVersion,
        cipher: probed.cipher,
        fts5: useFts5,
      );
      _configure(db);
      migrate(db, fts5: useFts5);
      return MemoryDatabase._(db, info);
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  /// In-memory database for tests (no cipher needed).
  ///
  /// Pass [fts5Available] = false to simulate a SQLite build without FTS5
  /// (migrates `*_fts` to plain rowid tables and sets `info.fts5` to false).
  static MemoryDatabase inMemory({bool fts5Available = true}) {
    final db = sqlite3.openInMemory();
    try {
      final probed = _checks();
      final useFts5 = fts5Available && probed.fts5;
      final info = StoreInfo(
        sqliteVersion: probed.sqliteVersion,
        cipherVersion: probed.cipherVersion,
        cipher: probed.cipher,
        fts5: useFts5,
      );
      _configure(db);
      migrate(db, fts5: useFts5);
      return MemoryDatabase._(db, info);
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  void close() => db.close();

  int get schemaVersion => db.select('PRAGMA user_version').first.columnAt(0) as int;

  /// Runs [body] in one transaction (BEGIN IMMEDIATE so two engines never
  /// deadlock on an upgrade from a read lock).
  T transaction<T>(T Function() body) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final r = body();
      db.execute('COMMIT');
      return r;
    } catch (_) {
      if (!db.autocommit) db.execute('ROLLBACK');
      rethrow;
    }
  }

  String? getMeta(String key) {
    final rows = db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  void setMeta(String key, String? value) {
    db.execute('INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [key, value]);
  }

  Map<String, Object?>? getMetaJson(String key) {
    final v = getMeta(key);
    return v == null ? null : (jsonDecode(v) as Map).cast<String, Object?>();
  }

  void setMetaJson(String key, Map<String, Object?> value) => setMeta(key, jsonEncode(value));

  /// Library-level checks on a throwaway in-memory connection, so a wrong key
  /// on the real file cannot be mistaken for a missing cipher.
  static StoreInfo _checks() {
    final db = sqlite3.openInMemory();
    try {
      return _probe(db);
    } finally {
      db.close();
    }
  }

  static StoreInfo _probe(Database db) {
    String? cipherVersion;
    String? cipher;
    try {
      cipherVersion = db.select('SELECT sqlite3mc_version()').first.columnAt(0) as String?;
      cipher = db.select('PRAGMA cipher').firstOrNull?.columnAt(0) as String?;
    } on SqliteException {
      // SQLCipher fallback reports itself through PRAGMA cipher_version.
      final rows = db.select('PRAGMA cipher_version');
      cipherVersion = rows.isEmpty ? null : rows.first.columnAt(0) as String?;
      cipher = cipherVersion == null ? null : 'sqlcipher';
    }
    final opts = db.select('PRAGMA compile_options').map((r) => r.columnAt(0) as String).toSet();
    return StoreInfo(
      sqliteVersion: sqlite3.version.libVersion,
      cipherVersion: cipherVersion,
      cipher: cipher,
      fts5: opts.contains('ENABLE_FTS5'),
    );
  }

  static void _configure(Database db) {
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA busy_timeout = 3000');
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('PRAGMA secure_delete = ON');
    db.execute('PRAGMA synchronous = NORMAL');
  }

  /// Applies every migration newer than `user_version`, each in a transaction.
  ///
  /// When [fts5] is false, `CREATE VIRTUAL TABLE <name> USING fts5(...)`
  /// statements are rewritten to plain rowid tables (`CREATE TABLE <name>(...)`)
  /// so existing writes and delete triggers work unchanged while search falls
  /// back to LIKE.
  static void migrate(Database db, {bool fts5 = true}) {
    int version() => db.select('PRAGMA user_version').first.columnAt(0) as int;
    while (version() < migrations.length) {
      db.execute('BEGIN IMMEDIATE');
      try {
        // Read again under the write lock: another engine may have applied
        // this step while this one waited.
        final current = version();
        if (current < migrations.length) {
          for (final stmt in migrations[current]) {
            db.execute(fts5 ? stmt : _rewriteFts5ToPlainTable(stmt));
          }
          db.execute('PRAGMA user_version = ${current + 1}');
        }
        db.execute('COMMIT');
      } catch (_) {
        if (!db.autocommit) db.execute('ROLLBACK');
        rethrow;
      }
    }
  }

  static final _usingFts5Re = RegExp(r'\bUSING\s+fts5\b', caseSensitive: false);
  static final _fts5CreateRe = RegExp(
    r'^\s*CREATE\s+VIRTUAL\s+TABLE\s+(IF\s+NOT\s+EXISTS\s+)?(\S+)\s+USING\s+fts5\s*\(([\s\S]*)\)\s*;?\s*$',
    caseSensitive: false,
  );
  static const _ftsTableNames = {'passage_fts', 'note_fts', 'person_fts'};

  static ({List<String> virtualTables, List<String> plainTables}) _inspectFtsTables(Database db) {
    final virtualTables = <String>[];
    final plainTables = <String>[];
    for (final row in db.select("SELECT name, sql FROM sqlite_master WHERE type = 'table' AND sql IS NOT NULL")) {
      final name = row['name'] as String;
      final sql = row['sql'] as String;
      if (_usingFts5Re.hasMatch(sql)) {
        virtualTables.add(name);
      } else if (_ftsTableNames.contains(name)) {
        plainTables.add(name);
      }
    }
    return (virtualTables: virtualTables, plainTables: plainTables);
  }

  static String _rewriteFts5ToPlainTable(String stmt) {
    final m = _fts5CreateRe.firstMatch(stmt);
    if (m == null) return stmt;
    final ifNotExists = m.group(1) ?? '';
    final name = m.group(2)!;
    final body = m.group(3)!;
    final cols = <String>[];
    for (final raw in _splitTopLevelComma(body)) {
      final part = raw.trim();
      if (part.isEmpty || part.contains('=')) continue;
      cols.add(part);
    }
    return 'CREATE TABLE $ifNotExists$name(${cols.join(', ')})';
  }

  static List<String> _splitTopLevelComma(String s) {
    final out = <String>[];
    var start = 0;
    var depth = 0;
    var quote = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (quote != 0) {
        if (c == quote) {
          if (i + 1 < s.length && s.codeUnitAt(i + 1) == quote) {
            i++;
          } else {
            quote = 0;
          }
        }
      } else if (c == 0x27 || c == 0x22) {
        quote = c;
      } else if (c == 0x28) {
        depth++;
      } else if (c == 0x29) {
        if (depth > 0) depth--;
      } else if (c == 0x2C && depth == 0) {
        out.add(s.substring(start, i));
        start = i + 1;
      }
    }
    out.add(s.substring(start));
    return out;
  }

  static String _hex(Uint8List bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// float32 vector <-> BLOB helpers (little-endian, as sqlite-vec expects).
Uint8List vectorToBlob(Float32List v) => v.buffer.asUint8List(v.offsetInBytes, v.lengthInBytes);

Float32List blobToVector(Uint8List blob) {
  final copy = Uint8List.fromList(blob);
  return copy.buffer.asFloat32List(0, copy.lengthInBytes ~/ 4);
}
