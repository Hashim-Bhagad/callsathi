/// Benchmarks the after-call digest commit transaction (`lib/src/ingest/commit.dart`)
/// for a 3-minute call (~60 turns, 10 Passages, entities, promises, tasks,
/// Person merge/refresh, and FTS updates) inside a 2,000-Call / 20,000-Passage /
/// 300-Person encrypted Memory database.
///
/// Usage:
///   dart run tool/bench/ingest_bench.dart [--with-v2-indexes]
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/ingest/commit.dart';
import 'package:callsathi_core/testing.dart';

import 'bench_harness.dart';
import 'memory_search_bench.dart' show proposedV2Indexes;

({List<SttTurn> turns, List<Chunk> chunks, DigestOutput digest}) _makeThreeMinuteCallPayload({
  required int iter,
  required String otherName,
  required String otherRole,
  required String otherOrg,
}) {
  final turns = <SttTurn>[];
  for (var i = 0; i < 60; i++) {
    final start = i * 3000;
    final end = start + 2700;
    final speaker = i.isEven ? 'SPEAKER_00' : 'SPEAKER_01';
    final text = i.isEven
        ? 'Hello $otherName, turn $i regarding ceramic tiles order #$iter for 12000 rupees delivery on Friday.'
        : 'Ji bilkul sir, turn $i main $otherName bol raha hoon $otherOrg se, 20 boxes tiles 12000 rupaye mein Friday ko bhej dunga.';
    turns.add(SttTurn(speakerId: speaker, startMs: start, endMs: end, text: text));
  }

  // 10 Passages, 6 turns each (matches 3-minute call / ~18 s per passage).
  final chunks = <Chunk>[
    for (var p = 0; p < 10; p++)
      Chunk(
        idx: p,
        turnFrom: p * 6,
        turnTo: p * 6 + 5,
        startMs: p * 18000,
        endMs: (p + 1) * 18000,
      ),
  ];

  final digest = DigestOutput(
    userSpeakerId: 'SPEAKER_00',
    speakerConfidence: 0.94,
    otherParty: DigestOtherParty(
      nameSaid: otherName,
      role: otherRole,
      org: otherOrg,
      confidence: 0.92,
      evidenceTurnIdx: 1,
    ),
    summary: [
      '$otherName ($otherRole, $otherOrg)',
      'Quoted ₹12,000 for 20 boxes of ceramic tiles, delivery on Friday.',
      'Pay ₹5,000 advance by Thursday; $otherName to deliver tiles on Friday.',
    ],
    passages: [
      for (var p = 0; p < 10; p++)
        DigestPassage(
          id: p,
          rewriteEn: 'Discussed ceramic tiles batch #$iter segment $p: 20 boxes at ₹12,000 with Friday delivery from $otherOrg.',
          keywordsEn: const ['tiles', 'ceramic', 'quote', 'delivery', 'boxes', 'advance'],
        ),
    ],
    entities: [
      for (var p = 0; p < 10; p++) ...[
        DigestEntity(passageId: p, turnIdx: p * 6 + 1, kind: EntityKind.amount, rawText: '₹12,000', valueNum: 1200000, unit: 'paise'),
        DigestEntity(passageId: p, turnIdx: p * 6, kind: EntityKind.item, rawText: 'ceramic tiles'),
      ],
      const DigestEntity(passageId: 0, turnIdx: 1, kind: EntityKind.date, rawText: 'Friday', valueDate: '2026-12-18'),
    ],
    promises: const [
      DigestPromise(
        owedBy: OwedBy.user,
        what: 'Transfer ₹5,000 tiles advance',
        turnIdx: 4,
        confidence: 0.92,
        amountPaise: 500000,
        dueDate: '2026-12-17',
        duePhrase: 'by Thursday',
      ),
      DigestPromise(
        owedBy: OwedBy.other,
        what: 'Deliver 20 boxes of ceramic tiles',
        turnIdx: 7,
        confidence: 0.90,
        dueDate: '2026-12-18',
        duePhrase: 'Friday',
      ),
    ],
    scamSignals: const [],
    recapDraft: 'Thanks $otherName, confirmed 20 boxes of ceramic tiles at ₹12,000 for Friday delivery.',
  );

  return (turns: turns, chunks: chunks, digest: digest);
}

Future<List<BenchStats>> runIngestBench({
  bool withV2Indexes = false,
  SeededScale? sharedSeed,
}) async {
  Directory? tmpDir;
  String dbPath;
  Uint8List key;
  int frequentPersonId;
  int sparsePersonId;

  if (sharedSeed != null) {
    // Work on a copy so we don't mutate a shared DB used by other benchmarks.
    tmpDir = Directory.systemTemp.createTempSync('callsathi_bench_ingest');
    dbPath = '${tmpDir.path}/memory_ingest.db';
    File(sharedSeed.dbPath).copySync(dbPath);
    key = sharedSeed.key;
    frequentPersonId = sharedSeed.frequentPersonId;
    sparsePersonId = sharedSeed.sparsePersonId;
  } else {
    tmpDir = Directory.systemTemp.createTempSync('callsathi_bench_ingest');
    dbPath = '${tmpDir.path}/memory_ingest.db';
    final seeded = seedScaledMemory(dbPath: dbPath, buildVec0: false);
    key = seeded.key;
    frequentPersonId = seeded.frequentPersonId;
    sparsePersonId = seeded.sparsePersonId;
  }

  final results = <BenchStats>[];
  final mdb = MemoryDatabase.open(dbPath, key: key);
  try {
    if (withV2Indexes) {
      mdb.transaction(() {
        for (final sql in proposedV2Indexes) {
          mdb.db.execute(sql);
        }
      });
    }

    final clock = FakeClock(DateTime.utc(2026, 12, 14, 15, 0).millisecondsSinceEpoch);
    final gate = await PrivateGate.open(mdb, FakeSecretStore());
    final store = MemoryStore(mdb, gate: gate, clock: clock);
    final committer = IngestCommitter(store);

    final sparsePerson = store.people.byId(sparsePersonId)!;
    final frequentPerson = store.people.byId(frequentPersonId)!;

    // Pre-create calls and turns for measuring storeTurns + commitDigest cleanly.
    int makePendingCall(int personId, String tag, int offset) {
      final phone = store.people.phones(personId).first;
      return store.calls.insertCall(
        personId: personId,
        sourceKey: 'bench:ingest:$tag:$offset',
        e164: phone,
        direction: CallDirection.incoming,
        startedAtMs: clock.nowMs() + offset * 60000,
        endedAtMs: clock.nowMs() + offset * 60000 + 180000,
        durationS: 180,
      );
    }

    // 1. storeTurns (60 turns)
    final turnCallIds = [for (var i = 0; i < 25; i++) makePendingCall(sparsePersonId, 'turns', i)];
    final samplePayload = _makeThreeMinuteCallPayload(
      iter: 0,
      otherName: sparsePerson.displayName ?? 'Raju',
      otherRole: sparsePerson.role ?? 'courier',
      otherOrg: sparsePerson.org ?? 'BlueDart',
    );
    results.add(measureSync(
      'IngestCommitter.storeTurns (60 turns)',
      (i) {
        final cid = turnCallIds[i];
        final rev = store.calls.byId(cid)!.ingestRev;
        if (!committer.storeTurns(cid, rev, samplePayload.turns)) {
          throw StateError('storeTurns failed');
        }
      },
      warmup: 3,
      iterations: 22,
      note: 'single tx in 2k/20k encrypted DB',
    ));

    // 2. commitDigest on a sparse contact (~6 prior calls, 60 prior passages)
    final sparseCalls = <({int callId, int rev})>[];
    for (var i = 0; i < 23; i++) {
      final cid = makePendingCall(sparsePersonId, 'sparse', i);
      final rev = store.calls.byId(cid)!.ingestRev;
      committer.storeTurns(cid, rev, samplePayload.turns);
      sparseCalls.add((callId: cid, rev: rev));
    }
    results.add(measureSync(
      'IngestCommitter.commitDigest (3-min, sparse person)',
      (i) {
        final c = sparseCalls[i];
        final p = _makeThreeMinuteCallPayload(
          iter: i,
          otherName: sparsePerson.displayName ?? 'Raju',
          otherRole: sparsePerson.role ?? 'courier',
          otherOrg: sparsePerson.org ?? 'BlueDart',
        );
        if (!committer.commitDigest(callId: c.callId, rev: c.rev, chunks: p.chunks, out: p.digest, procVersion: 'bench-1')) {
          throw StateError('commitDigest failed');
        }
      },
      warmup: 3,
      iterations: 20,
      note: '60 turns, 10 passages, ~10 prior calls',
    ));

    // 3. commitDigest on a frequent contact (80+ prior calls, 800+ prior passages), unchanged identity
    final freqCalls = <({int callId, int rev})>[];
    for (var i = 0; i < 23; i++) {
      final cid = makePendingCall(frequentPersonId, 'freq', i);
      final rev = store.calls.byId(cid)!.ingestRev;
      committer.storeTurns(cid, rev, samplePayload.turns);
      freqCalls.add((callId: cid, rev: rev));
    }
    results.add(measureSync(
      'IngestCommitter.commitDigest (3-min, frequent person)',
      (i) {
        final c = freqCalls[i];
        final p = _makeThreeMinuteCallPayload(
          iter: i,
          otherName: frequentPerson.displayName ?? 'Ramesh',
          otherRole: frequentPerson.role ?? 'tile supplier',
          otherOrg: frequentPerson.org ?? 'Shree Tiles',
        );
        if (!committer.commitDigest(callId: c.callId, rev: c.rev, chunks: p.chunks, out: p.digest, procVersion: 'bench-1')) {
          throw StateError('commitDigest failed');
        }
      },
      warmup: 3,
      iterations: 20,
      note: '60 turns, 10 passages, 80+ prior calls (800+ FTS rows)',
    ));

    // 4. commitDigest on a frequent contact when identity (org) changes -> must rewrite older passage_fts
    final freqChangeCalls = <({int callId, int rev})>[];
    for (var i = 0; i < 12; i++) {
      final cid = makePendingCall(frequentPersonId, 'freq_chg', i);
      final rev = store.calls.byId(cid)!.ingestRev;
      committer.storeTurns(cid, rev, samplePayload.turns);
      freqChangeCalls.add((callId: cid, rev: rev));
    }
    results.add(measureSync(
      'IngestCommitter.commitDigest (3-min, freq + org change)',
      (i) {
        final c = freqChangeCalls[i];
        final p = _makeThreeMinuteCallPayload(
          iter: i,
          otherName: frequentPerson.displayName ?? 'Ramesh',
          otherRole: frequentPerson.role ?? 'tile supplier',
          otherOrg: 'Shree Tiles Branch $i',
        );
        if (!committer.commitDigest(callId: c.callId, rev: c.rev, chunks: p.chunks, out: p.digest, procVersion: 'bench-1')) {
          throw StateError('commitDigest failed');
        }
      },
      warmup: 2,
      iterations: 10,
      note: 'person_text changed -> updates 800+ older FTS rows',
    ));
  } finally {
    mdb.close();
    tmpDir.deleteSync(recursive: true);
  }
  return results;
}

Future<void> main(List<String> args) async {
  final withV2 = args.contains('--with-v2-indexes');
  final rows = await runIngestBench(withV2Indexes: withV2);
  printTable('After-Call Digest Commit Benchmarks${withV2 ? ' (with proposed v2 indexes)' : ''}', rows);
}
