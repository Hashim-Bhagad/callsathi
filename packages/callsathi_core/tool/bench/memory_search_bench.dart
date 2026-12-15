/// Benchmarks encrypted Memory startup, Caller brief lookup, Fast-path search
/// (keyword immediate & vector merged), filtered CallSearch, and key repository
/// queries against a 2,000-Call / 20,000-Passage / 300-Person encrypted DB.
///
/// Usage:
///   dart run tool/bench/memory_search_bench.dart [--vec=native/linux-x64/vec0.so] [--with-v2-indexes] [--plans]
library;

import 'dart:io';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';

import 'bench_harness.dart';

/// Proposed migration v2 indexes evaluated ad hoc without touching frozen schema.dart.
const proposedV2Indexes = <String>[
  'CREATE INDEX IF NOT EXISTS promise_call ON promise(call_id, turn_idx, id)',
  'CREATE INDEX IF NOT EXISTS person_contact_lookup ON person(contact_lookup_key) WHERE contact_lookup_key IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS note_person_updated ON note(person_id, updated_at DESC)',
  'CREATE INDEX IF NOT EXISTS note_section_note_idx ON note_section(note_id, idx)',
  'CREATE INDEX IF NOT EXISTS proof_clip_call_start ON proof_clip(call_id, t_start_ms)',
  'CREATE INDEX IF NOT EXISTS person_last_call ON person(last_call_at DESC, id DESC)',
  "CREATE INDEX IF NOT EXISTS call_risky_started ON call(started_at DESC, id DESC) WHERE trust_level IN ('be_careful', 'likely_scam')",
  'CREATE INDEX IF NOT EXISTS call_pinned_started ON call(started_at DESC, id DESC) WHERE pinned = 1',
];

Future<List<BenchStats>> runMemorySearchBench({
  String vecLibPath = defaultVecLibPath,
  bool withV2Indexes = false,
  bool printPlans = false,
  SeededScale? sharedSeed,
}) async {
  Directory? tmpDir;
  SeededScale seeded;
  if (sharedSeed != null) {
    seeded = sharedSeed;
  } else {
    tmpDir = Directory.systemTemp.createTempSync('callsathi_bench_mem');
    final dbPath = '${tmpDir.path}/memory_2k.db';
    stdout.writeln('Seeding encrypted Memory (300 people, 2,000 calls, 20,000 passages)...');
    seeded = seedScaledMemory(dbPath: dbPath, buildVec0: true, vecLibPath: vecLibPath);
    stdout.writeln('Seeded in ${seeded.seedMs} ms (${(File(dbPath).lengthSync() / (1024 * 1024)).toStringAsFixed(1)} MB)');
  }

  final hasVec = File(vecLibPath).existsSync();
  if (hasVec) registerSqliteVec(vecLibPath);

  final results = <BenchStats>[];
  try {
    // 1. Cold start: MemoryDatabase.open with cipher (re-opening existing encrypted file).
    results.add(measureSync(
      'MemoryDatabase.open (encrypted 2k/20k)',
      (_) {
        final db = MemoryDatabase.open(seeded.dbPath, key: seeded.key);
        db.close();
      },
      warmup: 2,
      iterations: 20,
      note: 'SQLite3MultipleCiphers + PRAGMA checks',
    ));

    final mdb = MemoryDatabase.open(seeded.dbPath, key: seeded.key);
    try {
      if (withV2Indexes) {
        mdb.transaction(() {
          for (final sql in proposedV2Indexes) {
            mdb.db.execute(sql);
          }
        });
      }

      if (hasVec && probeVecVersion(mdb).version != null) {
        results.add(measureSync(
          'SqliteVecIndex.open (existing vec0)',
          (_) {
            SqliteVecIndex.open(mdb);
          },
          warmup: 2,
          iterations: 20,
          note: 'DDL IF NOT EXISTS + triggers',
        ));
      }

      if (printPlans) {
        _printQueryPlans(mdb, seeded);
      }

      // 2. Caller brief (local read: briefForNumber)
      final knownCount = seeded.knownNumbers.length;
      results.add(measureSync(
        'Caller brief (briefForNumber, hit)',
        (i) {
          final b = briefForNumber(mdb, seeded.knownNumbers[i % knownCount]);
          if (b.personId == null) throw StateError('expected hit');
        },
        warmup: 10,
        iterations: 100,
        targetP50Ms: 150,
        targetP95Ms: 300,
        note: '2k calls / 300 people, encrypted',
      ));

      results.add(measureSync(
        'Caller brief (briefForNumber, miss)',
        (i) {
          final b = briefForNumber(mdb, '+9198765${(10000 + i).toString().padLeft(5, '0')}');
          if (b.kind != BriefKind.newNumber) throw StateError('expected miss');
        },
        warmup: 10,
        iterations: 100,
        targetP50Ms: 150,
        targetP95Ms: 300,
        note: 'unknown number lookup',
      ));

      final emb = FakeEmbeddingApi();
      final fastQueries = const [
        'mailman',
        'tiles',
        'plumber',
        'Ramesh',
        'invoice',
        'rent society',
        'brake oil',
        'fiber router',
        'dakiya',
        'ceramic tiles',
        'tablets pharmacy',
        'plywood wardrobe',
      ];

      // 3. Fast-path search with SqliteVecIndex (if available)
      if (hasVec && probeVecVersion(mdb).version != null) {
        final vecIndex = SqliteVecIndex.open(mdb);
        final searchVec = CallSearch(db: mdb, index: vecIndex, embeddings: emb);

        // Measure synchronous CallSearch.fast().immediate cleanly while draining
        // each merged future outside the stopwatch so microtasks do not pile up.
        final immSamples = <int>[];
        final immSw = Stopwatch();
        for (var i = 0; i < 5 + 48; i++) {
          immSw
            ..reset()
            ..start();
          final res = searchVec.fast(fastQueries[i % fastQueries.length]);
          immSw.stop();
          if (res.immediate.passages.isEmpty && res.immediate.people.isEmpty) {
            throw StateError('expected hits');
          }
          if (i >= 5) immSamples.add(immSw.elapsedMicroseconds);
          await res.merged;
        }
        results.add(BenchStats(
          name: 'Fast-path keyword (CallSearch.fast.immediate)',
          samplesUs: immSamples,
          targetP50Ms: 100,
          targetP95Ms: 250,
          note: '20k passages FTS5 + neighbours',
        ));

        results.add(await measureAsync(
          'Fast-path with vectors (sqlite-vec merged)',
          (i) async {
            final res = await searchVec.fast(fastQueries[i % fastQueries.length]).merged;
            if (!res.withVectors) throw StateError('expected vectors');
          },
          warmup: 4,
          iterations: 36,
          targetP50Ms: 500,
          targetP95Ms: 1000,
          note: 'local cost (FakeEmbeddingApi; excludes net RTT)',
        ));

        // Filtered CallSearch.search scenarios
        results.add(await measureAsync(
          'CallSearch.search (personId + hasKind=amount, vec0)',
          (i) async {
            final pid = (i % 2 == 0) ? seeded.frequentPersonId : seeded.sparsePersonId;
            await searchVec.search(SearchRequest(
              query: 'price quote rate',
              personId: pid,
              hasKind: 'amount',
            ));
          },
          warmup: 3,
          iterations: 24,
          note: 'filtered candidates + FTS + vec0',
        ));

        results.add(await measureAsync(
          'CallSearch.search (role=tile + date range, vec0)',
          (i) async {
            final from = DateTime.utc(2026, 3, 1).millisecondsSinceEpoch;
            final to = DateTime.utc(2026, 9, 1).millisecondsSinceEpoch;
            await searchVec.search(SearchRequest(
              query: 'tiles delivery boxes',
              role: 'tile',
              dateFrom: from,
              dateTo: to,
            ));
          },
          warmup: 3,
          iterations: 24,
          note: 'role LIKE + date range + vec0',
        ));
      }

      // 4. Fast-path merged with BlobScanIndex (warm cache, 20k passages -> isolate)
      final blobIndex = BlobScanIndex(mdb);
      final searchBlob = CallSearch(db: mdb, index: blobIndex, embeddings: emb);
      // Prime BlobScanIndex cache once so we measure steady-state search.
      await searchBlob.fast('tiles').merged;
      results.add(await measureAsync(
        'Fast-path with vectors (blob-scan warm, 20k)',
        (i) async {
          final res = await searchBlob.fast(fastQueries[i % fastQueries.length]).merged;
          if (!res.withVectors) throw StateError('expected vectors');
        },
        warmup: 2,
        iterations: 15,
        targetP50Ms: 500,
        targetP95Ms: 1000,
        note: 'fallback BlobScanIndex (isolate > 10k)',
      ));
      blobIndex.evict();

      // 5. Key MemoryStore repository reads (to test v2 index impact)
      final gate = await PrivateGate.open(mdb, FakeSecretStore());
      final store = MemoryStore(mdb, gate: gate);
      results.add(measureSync(
        'CallRepository.feed (risky, limit=50)',
        (_) {
          store.calls.feed(filter: CallFilter.risky, limit: 50);
        },
        warmup: 5,
        iterations: 40,
        note: withV2Indexes ? 'with v2 indexes' : 'v1 schema',
      ));

      results.add(measureSync(
        'CallRepository.detail (sample call)',
        (_) {
          store.calls.detail(seeded.sampleCallId);
        },
        warmup: 5,
        iterations: 40,
        note: withV2Indexes ? 'with v2 indexes' : 'v1 schema',
      ));

      results.add(measureSync(
        'PromiseRepository.forCall',
        (_) {
          store.promises.forCall(seeded.sampleCallId);
        },
        warmup: 5,
        iterations: 60,
        note: withV2Indexes ? 'with v2 indexes' : 'v1 schema',
      ));

      results.add(measureSync(
        'PersonRepository.detail (frequent person)',
        (_) {
          store.people.detail(seeded.frequentPersonId);
        },
        warmup: 5,
        iterations: 40,
        note: withV2Indexes ? 'with v2 indexes' : 'v1 schema',
      ));

      results.add(measureSync(
        'PersonRepository.list (limit=200)',
        (_) {
          store.people.list(limit: 200);
        },
        warmup: 5,
        iterations: 40,
        note: withV2Indexes ? 'with v2 indexes' : 'v1 schema',
      ));
    } finally {
      mdb.close();
    }
  } finally {
    tmpDir?.deleteSync(recursive: true);
  }
  return results;
}

void _printQueryPlans(MemoryDatabase mdb, SeededScale seeded) {
  stdout.writeln('\n### EXPLAIN QUERY PLAN (2k calls / 20k passages / 300 people)');
  final queries = <(String, String, List<Object?>)>[
    (
      'briefForNumber',
      'SELECT p.brief_json FROM person_phone pp JOIN person p ON p.id = pp.person_id WHERE pp.e164 = ?',
      [seeded.knownNumbers.first],
    ),
    (
      'promise.forCall',
      'SELECT pr.*, p.display_name FROM promise pr JOIN person p ON p.id = pr.person_id WHERE pr.call_id = ? ORDER BY pr.turn_idx, pr.id',
      [seeded.sampleCallId],
    ),
    (
      'call.feed (risky)',
      "SELECT c.* FROM call c JOIN person p ON p.id = c.person_id WHERE c.trust_level IN ('be_careful','likely_scam') ORDER BY c.started_at DESC, c.id DESC LIMIT 50",
      const [],
    ),
    (
      'call.feed (pinned)',
      'SELECT c.* FROM call c JOIN person p ON p.id = c.person_id WHERE c.pinned = 1 ORDER BY c.started_at DESC, c.id DESC LIMIT 50',
      const [],
    ),
    (
      'person.ensureForNumber lookup_key',
      'SELECT id FROM person WHERE contact_lookup_key = ?',
      ['lookup_0'],
    ),
    (
      'person.list',
      'SELECT * FROM person ORDER BY last_call_at DESC, id DESC LIMIT 200',
      const [],
    ),
    (
      'note.forPerson',
      'SELECT * FROM note WHERE person_id = ? ORDER BY updated_at DESC',
      [seeded.frequentPersonId],
    ),
    (
      'note.sections',
      'SELECT * FROM note_section WHERE note_id = ? ORDER BY idx',
      [1],
    ),
    (
      'proofClip.forCall',
      'SELECT * FROM proof_clip WHERE call_id = ? ORDER BY t_start_ms',
      [seeded.sampleCallId],
    ),
    (
      'PersonRefresher._said',
      "SELECT e.raw_text, e.value_num, e.unit, c.id, c.started_at FROM entity e JOIN call c ON c.id = e.call_id WHERE c.person_id = ? AND e.kind = 'name' AND e.unit IN ('other_party', 'other_party_self') ORDER BY c.started_at, e.id",
      [seeded.frequentPersonId],
    ),
    (
      'PersonRefresher.buildBrief lastAmount',
      "SELECT e.value_num, c.started_at FROM entity e JOIN call c ON c.id = e.call_id WHERE c.person_id = ? AND e.kind = 'amount' AND e.unit = 'paise' AND e.value_num IS NOT NULL ORDER BY c.started_at DESC, e.id DESC LIMIT 1",
      [seeded.frequentPersonId],
    ),
    (
      'CallSearch._candidates (person + hasKind)',
      "SELECT p.id FROM passage p JOIN call c ON c.id = p.call_id JOIN person pe ON pe.id = c.person_id WHERE c.person_id = ? AND EXISTS (SELECT 1 FROM entity e WHERE e.call_id = p.call_id AND e.kind = 'amount')",
      [seeded.frequentPersonId],
    ),
    (
      'CallSearch._attachNeighbours',
      'SELECT id, idx, t_start_ms, rewrite_en, text_original FROM passage WHERE call_id = ? AND idx IN (?, ?) ORDER BY idx',
      [seeded.sampleCallId, 2, 4],
    ),
  ];
  for (final (label, sql, args) in queries) {
    stdout.writeln('- **$label**:');
    for (final row in mdb.db.select('EXPLAIN QUERY PLAN $sql', args)) {
      stdout.writeln('    ${row['detail']}');
    }
  }
}

Future<void> main(List<String> args) async {
  var vecPath = defaultVecLibPath;
  var withV2 = false;
  var plans = false;
  for (final a in args) {
    if (a.startsWith('--vec=')) vecPath = a.substring('--vec='.length);
    if (a == '--with-v2-indexes') withV2 = true;
    if (a == '--plans') plans = true;
  }
  final rows = await runMemorySearchBench(vecLibPath: vecPath, withV2Indexes: withV2, printPlans: plans);
  printTable('Memory & Search Benchmarks${withV2 ? ' (with proposed v2 indexes)' : ''}', rows);
}
