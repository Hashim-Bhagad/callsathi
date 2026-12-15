// The ADR-0008 amendment spike, steps 1 to 7, on the laptop against an
// encrypted Memory file (SQLite3MultipleCiphers + sqlite-vec).
//
//   dart run tool/vec_spike.dart [path/to/vec0.so]
//
// Prints a pass/fail table and exits 1 if any step fails.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/src/testing/ask_fakes.dart';

final rows = <(String, bool, String)>[];

void record(String step, bool ok, String detail) {
  rows.add((step, ok, detail));
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $step: $detail');
}

List<int> bruteForce(Map<int, Float32List> vecs, Float32List q, int k, {bool Function(int id)? where}) {
  final scored = <(int, double)>[];
  vecs.forEach((id, v) {
    if (where != null && !where(id)) return;
    var s = 0.0;
    for (var i = 0; i < v.length; i++) {
      s += v[i] * q[i];
    }
    scored.add((id, s));
  });
  scored.sort((a, b) {
    final c = b.$2.compareTo(a.$2);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final x in scored.take(k)) x.$1];
}

Future<void> main(List<String> args) async {
  final libPath = args.isNotEmpty ? args.first : 'native/linux-x64/vec0.so';
  final dir = Directory.systemTemp.createTempSync('callsathi_spike');
  final path = '${dir.path}/callsathi.db';
  final key = Uint8List.fromList(List.generate(32, (i) => (i * 7 + 3) & 0xff));
  const n = 5000, k = 30, dims = 768;
  final rnd = math.Random(2026);

  try {
    // sqlite-vec is an auto extension: register it before opening.
    try {
      registerSqliteVec(libPath);
    } catch (e) {
      record('2 load sqlite-vec', false, 'could not load $libPath: $e');
      return;
    }

    // 1. Encrypted file, cipher version, FTS5.
    var mdb = MemoryDatabase.open(path, key: key);
    {
      mdb.db.execute('CREATE VIRTUAL TABLE spike_fts USING fts5(body)');
      final cipher = mdb.db.select('PRAGMA cipher_version').firstOrNull?.columnAt(0);
      record('1 encrypted open', mdb.info.cipherVersion != null && mdb.info.fts5,
          '${mdb.info.cipherVersion} (cipher ${mdb.info.cipher}, PRAGMA cipher_version=$cipher), SQLite ${mdb.info.sqliteVersion}, FTS5 table created');
    }

    // 2. vec_version().
    final probe = probeVecVersion(mdb);
    record('2 load sqlite-vec', probe.version != null, 'vec_version() = ${probe.version ?? probe.error}, via SqliteExtension.inLibrary(sqlite3_vec_init)');
    if (probe.version == null) return;

    // 3. vec0 tables with float[768] cosine, person_id metadata.
    final index = SqliteVecIndex.open(mdb);
    record('3 create passage_vec', true,
        'float[$dims] distance_metric=cosine; person_id metadata column: ${index.personMetadata ? 'works' : 'not supported'}');

    // 4. Insert 5,000 normalised vectors in one transaction (owner BLOB + vec0).
    final seed = AskSeed(mdb);
    final personA = seed.person(name: 'A', embed: false);
    final personB = seed.person(name: 'B', embed: false);
    final callA = seed.call(personId: personA, startedAt: AskSeed.at(12, 1));
    final callB = seed.call(personId: personB, startedAt: AskSeed.at(12, 2));
    final vecs = <int, Float32List>{};
    final personOf = <int, int>{};
    final sw = Stopwatch()..start();
    final stmt = mdb.db.prepare(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
        'VALUES (?, ?, ?, 0, 0, 0, 1000, ?, ?)');
    mdb.transaction(() {
      for (var i = 0; i < n; i++) {
        final v = randomUnitVector(rnd, dims);
        final p = i.isEven ? personA : personB;
        stmt.execute([i.isEven ? callA : callB, p, i ~/ 2, 'spike $i', vectorToBlob(v)]);
        final id = mdb.db.lastInsertRowId;
        index.upsert(VectorKind.passage, id, v);
        vecs[id] = v;
        personOf[id] = p;
      }
    });
    stmt.close();
    final insertMs = sw.elapsedMilliseconds;
    final count = mdb.db.select('SELECT count(*) AS c FROM passage_vec').first['c'];
    record('4 insert $n vectors', count == n, '$count rows in ${insertMs}ms (one transaction, BLOB + vec0)');

    // 5. KNN k=30 matches a Dart brute-force scan; time it.
    final q = randomUnitVector(rnd, dims);
    final want = bruteForce(vecs, q, k);
    final raw = mdb.db.prepare('SELECT rowid FROM passage_vec WHERE embedding MATCH ? AND k = ?');
    raw.select([vectorToBlob(q), k]); // warm-up
    final times = <int>[];
    List<int> got = const [];
    for (var i = 0; i < 5; i++) {
      final t = Stopwatch()..start();
      got = [for (final r in raw.select([vectorToBlob(q), k])) r['rowid'] as int];
      times.add(t.elapsedMicroseconds);
    }
    raw.close();
    times.sort();
    final medianMs = times[times.length ~/ 2] / 1000;
    final viaPort = [for (final h in await index.knn(VectorKind.passage, q, k)) h.id];
    final blob = BlobScanIndex(mdb);
    await blob.knn(VectorKind.passage, q, k); // load cache
    final bt = Stopwatch()..start();
    final viaBlob = [for (final h in await blob.knn(VectorKind.passage, q, k)) h.id];
    final blobMs = bt.elapsedMicroseconds / 1000;
    final match = _same(got, want) && _same(viaPort, want) && _same(viaBlob, want);
    record('5 KNN k=$k vs brute force', match && medianMs < 50,
        'raw vec0 ids ${_same(got, want) ? 'match' : 'DIFFER'}, port ${_same(viaPort, want) ? 'match' : 'DIFFER'}, '
        'blob-scan ${_same(viaBlob, want) ? 'match' : 'DIFFER'}; vec0 median ${medianMs.toStringAsFixed(2)}ms (target < 50), blob-scan ${blobMs.toStringAsFixed(2)}ms');

    if (index.personMetadata) {
      final f = [
        for (final r in mdb.db.select(
            'SELECT rowid FROM passage_vec WHERE embedding MATCH ? AND k = ? AND person_id = ?', [vectorToBlob(q), k, personB]))
          r['rowid'] as int
      ];
      final fw = bruteForce(vecs, q, k, where: (id) => personOf[id] == personB);
      record('3b metadata filter', _same(f, fw), 'KNN with person_id = B ${_same(f, fw) ? 'matches' : 'DIFFERS from'} a filtered brute force');
    }

    // 6. Delete an owner row; the trigger removes its vec0 row.
    final victim = want.first;
    mdb.db.execute('DELETE FROM passage WHERE id = ?', [victim]);
    final left = mdb.db.select('SELECT count(*) AS c FROM passage_vec WHERE rowid = ?', [victim]).first['c'];
    final after = [for (final r in mdb.db.select('SELECT rowid FROM passage_vec WHERE embedding MATCH ? AND k = ?', [vectorToBlob(q), k])) r['rowid'] as int];
    vecs.remove(victim);
    record('6 delete trigger', left == 0 && !after.contains(victim) && _same(after, bruteForce(vecs, q, k)),
        'vec0 rows for deleted passage $victim: $left; KNN no longer returns it');
    mdb.close();

    // 7. Reopen with the key and query again; a wrong key fails; the file is
    //    not plaintext SQLite.
    mdb = MemoryDatabase.open(path, key: key);
    final again = [for (final r in mdb.db.select('SELECT rowid FROM passage_vec WHERE embedding MATCH ? AND k = ?', [vectorToBlob(q), k])) r['rowid'] as int];
    mdb.close();
    String wrong;
    try {
      MemoryDatabase.open(path, key: Uint8List.fromList(List.filled(32, 9))).close();
      wrong = 'OPENED (bad)';
    } catch (e) {
      wrong = 'refused (${e.runtimeType})';
    }
    final head = File(path).openSync()..setPositionSync(0);
    final bytes = head.readSync(16);
    head.closeSync();
    final plaintext = String.fromCharCodes(bytes).startsWith('SQLite format 3');
    record('7 reopen / wrong key / header', _same(again, bruteForce(vecs, q, k)) && wrong.startsWith('refused') && !plaintext,
        'reopen KNN ${_same(again, bruteForce(vecs, q, k)) ? 'matches' : 'DIFFERS'}; wrong key $wrong; '
        'file starts with "SQLite format 3": ${plaintext ? 'yes (bad)' : 'no'}');
  } catch (e, st) {
    record('error', false, '$e\n$st');
  } finally {
    dir.deleteSync(recursive: true);
    _table();
  }
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void _table() {
  stdout.writeln('\n| Step | Result | Detail |\n|---|---|---|');
  for (final (s, ok, d) in rows) {
    stdout.writeln('| $s | ${ok ? 'PASS' : 'FAIL'} | ${d.replaceAll('|', '/')} |');
  }
  final allOk = rows.isNotEmpty && rows.every((r) => r.$2);
  stdout.writeln('\n${allOk ? 'GO' : 'NO-GO'}: ${rows.where((r) => r.$2).length}/${rows.length} steps passed');
  exitCode = allOk ? 0 : 1;
}
