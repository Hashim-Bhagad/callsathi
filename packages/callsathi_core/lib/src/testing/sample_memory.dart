/// Sample Memory: about 25 scripted calls with canned digest outputs, run
/// through the real digest commit and embedding path. Every Person and Call
/// row is tagged `is_sample = 1`, so the app labels them "Sample".
///
/// The cast: Ramesh (tile supplier, saved) with a quote of 20 boxes for
/// ₹12,000, Raju (an unsaved dakiya), Mehta's bathroom quote, Promises both
/// ways, and Hindi, Hinglish, Marathi and Tamil turns. The User is "Sunil",
/// who runs a tile shop.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../chat/chat_store.dart';
import '../chat/settle.dart';
import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../ingest/chunker.dart';
import '../ingest/digest.dart';
import '../ingest/pipeline.dart';
import '../ingest/stt.dart';
import '../memory/ask_history.dart';
import '../memory/jobs.dart';
import '../memory/lifecycle.dart';
import '../memory/database.dart';
import '../memory/private_gate.dart';
import '../memory/repositories.dart';
import '../memory/tx.dart';
import '../memory/values.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import 'fakes.dart';
import 'memory_fakes.dart';

class SampleMemory {
  const SampleMemory({required this.store, required this.personIds, required this.callIds});
  final MemoryStore store;

  /// By fixture key: ramesh, raju, mehta, priya, selvam, scam, anita, kumar,
  /// sharma, deepak, bluedart, wrong.
  final Map<String, int> personIds;

  /// In fixture order.
  final List<int> callIds;
}

/// Seeds [m] with Sample Memory and returns the ids. Uses [llm] and
/// [embeddings] as the digest and embedding services (the canned digests are
/// queued on [llm] one at a time). Calls are dated relative to [clock].
/// Pass the real embedding client when Ask will search these rows, so their
/// vectors share a space with real query vectors.
Future<SampleMemory> seedSampleMemory(
  MemoryDatabase m, {
  required FakeLlmClient llm,
  required EmbeddingApi embeddings,
  VectorIndex? vectors,
  Clock? clock,
  MemoryStore? store,
}) async {
  final s = store ??
      MemoryStore(m, gate: PrivateGate.withKey(m, await FakeSecretStore().privateNumberKey()), clock: clock ?? FakeClock());
  final pipeline = AfterCallPipeline(
    store: s,
    recordings: FakeRecordingSource(),
    stt: FakeSttBatch(),
    llm: llm,
    embeddings: embeddings,
    vectors: vectors ?? RecordingVectorIndex(),
    connectivity: FakeConnectivity(),
    notifier: RecordingNotifier(),
    widget: RecordingWidgetRefresher(),
    files: FakeAudioFiles(),
  );
  final now = s.clock.nowMs();
  final personIds = <String, int>{};
  final callIds = <int>[];
  for (final (i, sc) in _script.indexed) {
    final who = _people[sc.who]!;
    // Already seeded (a second tap), or the number belongs to a real Person:
    // the Sample never adds to, renames or leaves rows on someone real.
    if (s.calls.bySourceKey('sample:$i') != null) continue;
    final real = s.m.db.select(
      'SELECT 1 FROM person_phone pp JOIN person p ON p.id = pp.person_id WHERE pp.e164 = ? AND p.is_sample = 0',
      [normaliseOrRaw(who.e164)],
    );
    if (real.isNotEmpty) continue;
    final personId = s.people.ensureForNumber(who.e164, contact: who.contact, isSample: true);
    personIds[sc.who] = personId;
    final built = _build(sc);
    final startedAt = now - sc.daysAgo * 86400000 - (6 - i % 6) * 3600000 - i * 60000;
    final durationS = (built.turns.last.endMs / 1000).ceil() + 2;
    final callId = s.tx(() {
      final id = s.calls.insertCall(
        personId: personId,
        sourceKey: 'sample:$i',
        e164: who.e164,
        direction: sc.dir,
        startedAtMs: startedAt,
        endedAtMs: startedAt + durationS * 1000,
        durationS: durationS,
        speakerOnS: sc.speakerOn ? durationS : 0,
        trustLevel: sc.trust,
        trustReasons: sc.reasons,
        ingestState: IngestState.digesting,
        isSample: true,
      );
      s.refresher.refresh(personId);
      return id;
    });
    callIds.add(callId);
    final rev = s.calls.byId(callId)!.ingestRev;
    if (!pipeline.committer.storeTurns(callId, rev, built.turns)) throw StateError('sample call $i: turns not stored');

    // Check the canned digest against the same validation the model faces.
    final input = DigestInput(
      callStartMs: startedAt,
      direction: sc.dir,
      turns: [
        for (final (k, t) in built.turns.indexed) DigestTurn(idx: k, speakerId: t.speakerId, startMs: t.startMs, endMs: t.endMs, text: t.text)
      ],
      chunks: chunkTurns([
        for (final (k, t) in built.turns.indexed) ChunkTurn(idx: k, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId)
      ]),
    );
    final digestText = jsonEncode(built.digest(input.chunks));
    validateDigest(digestText, input);
    llm.enqueueText(digestText);
    if (!await pipeline.digestCall(callId, queueEmbed: false, notify: false)) {
      throw StateError('sample call $i: digest not committed');
    }
    try {
      await pipeline.embedCall(callId);
    } on Object {
      // A real embedding client can fail (network). The Call is still
      // committed and keyword search finds it; it just has no vectors.
    }
  }
  return SampleMemory(store: s, personIds: personIds, callIds: callIds);
}

/// Removes every Sample Person (and so every Sample Call and its rows),
/// every Sample Call (even one on a real Person), every stored Ask turn that
/// was asked of the Sample or cites it, their queued person and Note
/// embeddings, and the meta rows keyed by their Calls. Their audio and
/// Proof-clip files are queued as a `cleanup` job (run it with
/// [removeSampleMemory], `drainCleanupJobs`, or the next pipeline drain).
/// Returns how many Sample People went.
int clearSampleMemory(MemoryStore store, {VectorIndex? vectors}) {
  final m = store.m;
  final n = store.tx(() {
    AskHistory(m).forgetSample();
    const sampleCalls = 'SELECT id FROM call WHERE is_sample = 1 OR person_id IN (SELECT id FROM person WHERE is_sample = 1)';
    final paths = <String>{
      for (final r in m.db.select('SELECT audio_path FROM call WHERE audio_path IS NOT NULL AND id IN ($sampleCalls)'))
        r['audio_path'] as String,
      for (final r in m.db.select('SELECT file_path FROM proof_clip WHERE file_path IS NOT NULL AND call_id IN ($sampleCalls)'))
        r['file_path'] as String,
    };
    for (final r in m.db.select(sampleCalls)) {
      deleteCallMeta(m, r['id'] as int);
    }
    m.db.execute(
      "UPDATE job SET state = 'cancelled', lease_until = NULL, claim_token = NULL WHERE state IN ('queued','running') AND ("
      "(kind = 'embed_person' AND json_extract(payload_json, '\$.person_id') IN (SELECT id FROM person WHERE is_sample = 1)) OR "
      "(kind = 'embed_note' AND json_extract(payload_json, '\$.note_id') IN (SELECT n.id FROM note n "
      'LEFT JOIN person p ON p.id = n.person_id LEFT JOIN call c ON c.id = n.call_id '
      'WHERE p.is_sample = 1 OR c.is_sample = 1)))',
    );
    if (paths.isNotEmpty) store.jobs.enqueue(JobKind.cleanup, payload: {'paths': paths.toList()});
    m.db.execute('DELETE FROM call WHERE is_sample = 1');
    m.db.execute('DELETE FROM person WHERE is_sample = 1');
    final removed = m.db.updatedRows;
    // Before the fix, "Mark as Private" on a seeded Sample person put its
    // number and `sample:` key in the real gate. Those numbers are made up
    // for the fixture, so taking them out un-gates no real contact.
    m.db.execute("DELETE FROM private_contact WHERE lookup_key LIKE 'sample:%'");
    store.gate.removeNumbers([for (final w in _people.values) w.e164]);
    return removed;
  });
  vectors?.evict();
  return n;
}

/// [clearSampleMemory], then deletes the files it queued and refreshes the
/// home-screen widget so no Sample Promise stays on it. What the app's
/// "Remove sample" action should call.
Future<int> removeSampleMemory(
  MemoryStore store, {
  VectorIndex? vectors,
  AudioFiles files = const IoAudioFiles(),
  WidgetRefresher? widget,
}) async {
  final n = clearSampleMemory(store, vectors: vectors);
  await drainCleanupJobs(store.m, clock: store.clock, files: files);
  if (widget != null) await store.promises.refreshWidget(widget);
  return n;
}

// ---------------------------------------------------------------------------
// Demo workday (Debug only)
// ---------------------------------------------------------------------------

/// Source keys of the Debug demo workday's Calls. Nothing else uses them.
const demoWorkdaySourcePrefix = 'demo:workday:';

/// Contact lookup keys of its People.
const demoWorkdayContactPrefix = 'demo:';

/// What [seedDemoWorkday] did.
enum DemoWorkdayStatus {
  /// The Calls and confirmed Promises are in Memory.
  added,

  /// Every demo Call was already there. Nothing changed.
  alreadyThere,

  /// Memory has the User's own calls. Nothing was written.
  realCallsExist,
}

/// The demo People: fictional names and NANP 555 numbers.
const _demoPeople = {
  'vikram': _Who(
    '+12025550111',
    SavedContactInfo(lookupKey: '${demoWorkdayContactPrefix}vikram', displayName: 'Vikram', numbersE164: ['+12025550111']),
  ),
  'ramesh': _Who(
    '+12025550112',
    SavedContactInfo(lookupKey: '${demoWorkdayContactPrefix}ramesh', displayName: 'Ramesh', numbersE164: ['+12025550112']),
  ),
};

/// True when Memory holds a Call that is neither Sample, Replay nor part of
/// the demo workday: the User's own data, which the demo must never join.
bool hasRealCalls(MemoryDatabase m) => m.db.select(
  "SELECT 1 FROM call WHERE is_sample = 0 AND is_replay = 0 AND source_key NOT LIKE '$demoWorkdaySourcePrefix%' LIMIT 1",
).isNotEmpty;

/// Debug "Load demo workday": two fictional Calls from earlier today, run
/// through the same digest commit as a real Call, with ordinary rows
/// (`is_sample = 0`), so the Promises screen, the home-screen widget,
/// Calendar import and Slack matching treat them as the User's own. The
/// User (Suresh) owes Vikram the flooring quote today, a site visit
/// tomorrow, and Ramesh a ₹5,000 advance the day after; all three are
/// confirmed. Refuses when Memory has real Calls. [llm] and [embeddings]
/// are fakes: nothing leaves the phone.
Future<({DemoWorkdayStatus status, List<int> callIds, List<int> promiseIds})> seedDemoWorkday(
  MemoryStore s, {
  required FakeLlmClient llm,
  EmbeddingApi? embeddings,
}) async {
  const none = <int>[];
  if (hasRealCalls(s.m)) return (status: DemoWorkdayStatus.realCallsExist, callIds: none, promiseIds: none);
  final pipeline = AfterCallPipeline(
    store: s,
    recordings: FakeRecordingSource(),
    stt: FakeSttBatch(),
    llm: llm,
    embeddings: embeddings ?? FakeEmbeddingApi(),
    vectors: RecordingVectorIndex(),
    connectivity: FakeConnectivity(),
    notifier: RecordingNotifier(),
    widget: RecordingWidgetRefresher(),
    files: FakeAudioFiles(),
  );
  final now = s.clock.nowMs();
  // Earlier today in IST, so "aaj" is today and "kal" tomorrow.
  final dayStart = istDayTimeMs(istDate(now), 0);
  final firstStart = math.max(dayStart + 60000, now - 3 * 3600000);
  final callIds = <int>[];
  for (final (i, sc) in _demoWorkday.indexed) {
    final key = '$demoWorkdaySourcePrefix$i';
    if (s.calls.bySourceKey(key) != null) continue;
    final who = _demoPeople[sc.who]!;
    final personId = s.people.ensureForNumber(who.e164, contact: who.contact);
    final built = _build(sc);
    final startedAt = firstStart + i * ((now - firstStart) ~/ 3);
    final durationS = (built.turns.last.endMs / 1000).ceil() + 2;
    final callId = s.tx(() {
      final id = s.calls.insertCall(
        personId: personId,
        sourceKey: key,
        e164: who.e164,
        direction: sc.dir,
        startedAtMs: startedAt,
        endedAtMs: startedAt + durationS * 1000,
        durationS: durationS,
        speakerOnS: durationS,
        trustLevel: sc.trust,
        ingestState: IngestState.digesting,
      );
      s.refresher.refresh(personId);
      return id;
    });
    callIds.add(callId);
    final rev = s.calls.byId(callId)!.ingestRev;
    if (!pipeline.committer.storeTurns(callId, rev, built.turns)) throw StateError('demo call $i: turns not stored');
    final input = DigestInput(
      callStartMs: startedAt,
      direction: sc.dir,
      turns: [
        for (final (k, t) in built.turns.indexed) DigestTurn(idx: k, speakerId: t.speakerId, startMs: t.startMs, endMs: t.endMs, text: t.text)
      ],
      chunks: chunkTurns([
        for (final (k, t) in built.turns.indexed) ChunkTurn(idx: k, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId)
      ]),
    );
    final digestText = jsonEncode(built.digest(input.chunks));
    validateDigest(digestText, input);
    llm.enqueueText(digestText);
    if (!await pipeline.digestCall(callId, queueEmbed: false, notify: false)) {
      throw StateError('demo call $i: digest not committed');
    }
  }
  if (callIds.isEmpty) return (status: DemoWorkdayStatus.alreadyThere, callIds: none, promiseIds: none);
  // The User already said yes to these: confirmed, as after "Keep".
  final promiseIds = [
    for (final r in s.m.db.select(
      "SELECT id FROM promise WHERE owed_by = 'user' AND call_id IN (${callIds.join(',')}) ORDER BY due_at, id",
    ))
      r['id'] as int,
  ];
  for (final id in promiseIds) {
    s.promises.confirm(id);
  }
  return (status: DemoWorkdayStatus.added, callIds: callIds, promiseIds: promiseIds);
}

/// The chat source name that marks the local Slack sample. The Promises
/// screen labels any mismatch from it "Sample Slack comparison".
const sampleSlackSourceName = 'Sample Slack comparison';
const _sampleSlackAccount = 'sample';

/// Debug "Add sample Slack comparison": when no test Slack workspace is at
/// hand, a local message from the demo Ramesh says ₹6,000 for the advance
/// the call put at ₹5,000, on the same date. It goes through the same
/// match and compare as a read Slack message, so the New terms card shows both
/// amounts. Needs the demo workday. Returns false when its advance Promise
/// is not there; pressing it again changes nothing.
bool seedSampleSlackComparison(MemoryStore s) {
  final rows = s.m.db.select(
    'SELECT pr.id, pr.person_id, pr.due_at, pr.due_phrase FROM promise pr JOIN call c ON c.id = pr.call_id '
    "JOIN person p ON p.id = pr.person_id WHERE c.source_key LIKE '$demoWorkdaySourcePrefix%' AND p.contact_lookup_key = ? "
    "AND pr.owed_by = 'user' AND pr.amount_paise = 500000 AND pr.status = 'open' LIMIT 1",
    ['${demoWorkdayContactPrefix}ramesh'],
  );
  if (rows.isEmpty) return false;
  final p = rows.first;
  final chat = ChatStore(s.m, clock: s.clock);
  final now = s.clock.nowMs();
  final sourceId = s.tx(() {
    s.m.db.execute(
      'INSERT INTO chat_source(kind, account_id, external_id, name, type, created_at) VALUES (?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(kind, account_id, external_id) DO NOTHING',
      ['slack', _sampleSlackAccount, 'sample-channel', sampleSlackSourceName, 'channel', now],
    );
    s.m.db.execute(
      'INSERT INTO chat_person(kind, account_id, external_id, display_name, person_id, state, matched_by, updated_at) '
      "VALUES (?, ?, ?, ?, ?, 'linked', 'user', ?) ON CONFLICT(kind, account_id, external_id) DO NOTHING",
      ['slack', _sampleSlackAccount, 'sample-ramesh', 'Ramesh', p['person_id'], now],
    );
    return s.m.db.select(
      'SELECT id FROM chat_source WHERE kind = ? AND account_id = ? AND external_id = ?',
      ['slack', _sampleSlackAccount, 'sample-channel'],
    ).first['id'] as int;
  });
  final chatPerson = s.m.db.select(
    'SELECT id FROM chat_person WHERE kind = ? AND account_id = ? AND external_id = ?',
    ['slack', _sampleSlackAccount, 'sample-ramesh'],
  ).first['id'] as int;
  chat.commitRead(
    sourceId,
    facts: [
      NewChatFact(
        chatPersonId: chatPerson,
        messageId: 'sample-1',
        sentAtMs: now,
        byUser: false,
        kind: 'promise',
        owedBy: OwedBy.user,
        what: 'Send ₹6,000 advance to Ramesh',
        amountPaise: 600000,
        dueAt: p['due_at'] as int?,
        duePhrase: p['due_phrase'] as String?,
        quote: 'Suresh bhai, advance 6000 bhejna parso tak',
        confidence: 0.9,
        key: 'sample-slack:advance',
        about: DealRef.call(p['id'] as int),
      ),
    ],
    rereadIds: const {},
    readTo: null,
    comparedUpto: chat.newestPromiseId,
  );
  return true;
}

/// Takes the local Slack sample out: its channel, person and message.
void clearSampleSlackComparison(MemoryDatabase m) => inTx(m, () {
  m.db.execute('DELETE FROM chat_source WHERE kind = ? AND account_id = ?', ['slack', _sampleSlackAccount]);
  m.db.execute('DELETE FROM chat_person WHERE kind = ? AND account_id = ?', ['slack', _sampleSlackAccount]);
});

final List<_Call> _demoWorkday = [
  // 0. Vikram wants the flooring quote today and a site visit tomorrow.
  _Call('vikram', 0, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Suresh bhai, flooring ka quote aaj shaam tak bhej doge?'),
          ('u', 'Haan Vikram ji, aaj shaam tak quote bhej dunga'),
          ('o', 'Aur kal subah site pe aa jaana, naap le lena'),
          ('u', 'Theek hai, kal subah site pe aata hoon'),
        ]
      ],
      summary: [
        'Vikram, a customer, wants a flooring quote.',
        'Suresh sends the quote this evening.',
        "Suresh visits Vikram's site tomorrow morning to measure.",
      ],
      rewrites: [
        (
          "Vikram asks Suresh to send the flooring quote by this evening (aaj shaam tak). Suresh agrees. Vikram asks him to come to the site tomorrow morning (kal subah) to take measurements; Suresh will come.",
          ['flooring', 'quote', 'site visit', 'measurement', 'aaj shaam', 'kal subah', 'customer']
        )
      ],
      entities: [(0, 'item', 'flooring', null, null), (2, 'place', 'site', null, null)],
      promises: [
        ('user', 'Send Vikram the flooring quote', 1, null, 'aaj shaam tak', 0.92),
        ('user', "Visit Vikram's site", 3, null, 'kal subah', 0.9),
      ],
      name: 'Vikram',
      role: 'customer',
      evidence: 1,
      otherConf: 0.85,
      recap: 'As discussed: flooring quote this evening, site visit tomorrow morning.'),
  // 1. Suresh owes Ramesh a ₹5,000 advance the day after tomorrow.
  _Call('ramesh', 0, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Ramesh bhai, tiles ka order pakka. Parso tak 5000 advance bhej dunga'),
          ('o', 'Theek hai, advance aate hi dispatch kar dunga'),
        ]
      ],
      summary: [
        'Ramesh, the tile supplier.',
        'Suresh confirmed the tile order and sends ₹5,000 advance by the day after tomorrow.',
        'Ramesh dispatches once the advance arrives.',
      ],
      rewrites: [
        (
          'Suresh confirms the tile order with Ramesh and will send ₹5,000 advance by the day after tomorrow (parso tak). Ramesh will dispatch once the advance arrives.',
          ['advance', 'payment', 'tiles', 'order', 'dispatch', 'parso', 'supplier']
        )
      ],
      entities: [(0, 'amount', '5000', 500000, 'paise'), (0, 'item', 'tiles', null, null)],
      promises: [('user', 'Send ₹5,000 advance to Ramesh', 0, 500000, 'parso tak', 0.92)],
      name: 'Ramesh',
      role: 'tile supplier',
      evidence: 0,
      otherConf: 0.8,
      recap: 'As discussed: ₹5,000 advance by the day after tomorrow, dispatch after that.'),
];

// ---------------------------------------------------------------------------
// Fixture
// ---------------------------------------------------------------------------

class _Who {
  const _Who(this.e164, [this.contact]);
  final String e164;
  final SavedContactInfo? contact;
}

const _people = {
  'ramesh': _Who('+919820011111', SavedContactInfo(lookupKey: 'sample:ramesh', displayName: 'Ramesh Tiles', numbersE164: ['+919820011111'])),
  'raju': _Who('+919812345678'),
  'mehta': _Who('+919822033333', SavedContactInfo(lookupKey: 'sample:mehta', displayName: 'Mehta Contractor', numbersE164: ['+919822033333'])),
  'priya': _Who('+919765400001'),
  'selvam': _Who('+919840055555'),
  'scam': _Who('+918800099999'),
  'anita': _Who('+919811066666', SavedContactInfo(lookupKey: 'sample:anita', displayName: 'Anita Architect', numbersE164: ['+919811066666'])),
  'kumar': _Who('+919900077777'),
  'sharma': _Who('+919811088888', SavedContactInfo(lookupKey: 'sample:sharma', displayName: 'Sharma ji', numbersE164: ['+919811088888'])),
  'deepak': _Who('+919711122222'),
  'bluedart': _Who('+919700011223'),
  'wrong': _Who('+917700012345'),
};

/// A turn: 'u' (the User) or 'o' (the Other party).
typedef _T = (String, String);

/// An entity: (turn, kind, raw text, value, unit).
typedef _E = (int, String, String, num?, String?);

/// A Promise: (owed_by, what, turn, amount in paise, due phrase, confidence).
typedef _P = (String, String, int, int?, String?, double);

class _Call {
  const _Call(
    this.who,
    this.daysAgo,
    this.dir, {
    required this.blocks,
    required this.summary,
    required this.rewrites,
    this.entities = const [],
    this.promises = const [],
    this.name,
    this.role,
    this.org,
    this.evidence,
    this.otherConf = 0.9,
    this.recap,
    this.scam = const [],
    this.speakerConf = 0.92,
    this.trust = TrustLevel.looksReal,
    this.reasons = const [],
    this.speakerOn = true,
  });
  final String who;
  final int daysAgo;
  final CallDirection dir;

  /// Passages as spoken: each block becomes one Passage.
  final List<List<_T>> blocks;
  final List<String> summary;

  /// (rewrite, keywords) per block.
  final List<(String, List<String>)> rewrites;
  final List<_E> entities;
  final List<_P> promises;
  final String? name;
  final String? role;
  final String? org;
  final int? evidence;
  final double otherConf;
  final String? recap;
  final List<(String, int)> scam;
  final double speakerConf;
  final TrustLevel trust;
  final List<TrustReason> reasons;
  final bool speakerOn;
}

class _Built {
  _Built(this.turns, this.userId, this.call);
  final List<SttTurn> turns;
  final String userId;
  final _Call call;

  Map<String, dynamic> digest(List<Chunk> chunks) {
    final c = call;
    if (chunks.length != c.rewrites.length) {
      throw StateError('sample fixture: ${chunks.length} Passages but ${c.rewrites.length} rewrites');
    }
    int passageOf(int turn) => chunks.firstWhere((ch) => turn >= ch.turnFrom && turn <= ch.turnTo).idx;
    return {
      'user_speaker_id': userId,
      'speaker_confidence': c.speakerConf,
      'summary_en': c.summary,
      'passages': [
        for (final (i, r) in c.rewrites.indexed) {'id': i, 'rewrite_en': r.$1, 'keywords_en': r.$2}
      ],
      'entities': [
        for (final e in c.entities)
          {
            'passage_id': passageOf(e.$1),
            'turn_idx': e.$1,
            'kind': e.$2,
            'raw_text': e.$3,
            'value_num': e.$4,
            'unit': e.$5,
            'value_date': null,
          }
      ],
      'promises': [
        for (final p in c.promises)
          {
            'owed_by': p.$1,
            'what': p.$2,
            'amount_paise': p.$4,
            'due_date': null,
            'due_phrase': p.$5,
            'turn_idx': p.$3,
            'confidence': p.$6,
          }
      ],
      'other_party': {
        'name_said': c.name,
        'role': c.role,
        'org': c.org,
        'evidence_turn_idx': c.evidence,
        'confidence': c.otherConf,
      },
      'recap_draft': c.recap,
      'scam_signals': [
        for (final s in c.scam) {'category': s.$1, 'turn_idx': s.$2}
      ],
    };
  }
}

/// Timings: 420 ms a word (at least 1.5 s a turn), 0.6 s between turns and
/// 2 s between blocks. Every block but the last is stretched to 21 s so the
/// chunker closes it there.
_Built _build(_Call c) {
  final ids = <String, String>{};
  final turns = <SttTurn>[];
  var t = 300;
  for (final (bi, block) in c.blocks.indexed) {
    final last = bi == c.blocks.length - 1;
    final natural = [for (final turn in block) math.max(1500, wordCount(turn.$2) * 420)];
    final speech = natural.fold<int>(0, (a, b) => a + b);
    final gaps = (block.length - 1) * 600;
    final stretch = last || speech + gaps >= 21000 ? 1.0 : (21000 - gaps) / speech;
    for (final (ti, turn) in block.indexed) {
      final spk = ids.putIfAbsent(turn.$1, () => '${ids.length}');
      final dur = (natural[ti] * stretch).ceil();
      turns.add(SttTurn(speakerId: spk, startMs: t, endMs: t + dur, text: turn.$2));
      t += dur + (ti == block.length - 1 ? 2000 : 600);
    }
  }
  return _Built(turns, ids['u'] ?? 'unknown', c);
}

const _otp = TrustReason(code: 'credential_request', text: 'Asked for your OTP', quote: 'jo OTP aaya hai woh batao', strong: true);
const _kyc = TrustReason(code: 'fake_kyc', text: 'Said your KYC is expiring', quote: 'aapka KYC aaj expire ho raha hai', strong: true);

final List<_Call> _script = [
  // 0. Ramesh quotes 20 boxes for ₹12,000.
  _Call('ramesh', 12, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Ramesh bhai, woh 2x2 vitrified tiles ka rate batao, 20 box chahiye'),
          ('o', '20 box ka barah hazaar hoga, matlab 12000 total'),
          ('u', 'Theek hai, quote WhatsApp pe bhej do'),
          ('o', 'Haan kal subah bhej dunga'),
        ]
      ],
      summary: ['Ramesh, the tile supplier.', 'Quoted ₹12,000 for 20 boxes of 2x2 vitrified tiles.', 'Ramesh sends the quote on WhatsApp tomorrow morning.'],
      rewrites: [
        (
          'The User asks Ramesh the rate for 2x2 vitrified tiles and needs 20 boxes. Ramesh quotes ₹12,000 total (barah hazaar) for 20 boxes. The User asks for the quote on WhatsApp; Ramesh will send it tomorrow morning.',
          ['tiles', 'vitrified', 'quote', 'rate', 'boxes', 'barah hazaar', 'supplier']
        )
      ],
      entities: [(0, 'quantity', '20 box', 20, 'boxes'), (0, 'item', '2x2 vitrified tiles', null, null), (1, 'amount', 'barah hazaar', 1200000, 'paise')],
      promises: [('other', 'Send the tile quote on WhatsApp', 3, null, 'kal subah', 0.9)],
      role: 'tile supplier',
      evidence: 1,
      otherConf: 0.85,
      recap: 'As discussed: 20 boxes of 2x2 vitrified tiles, ₹12,000 total.'),
  // 1. Ramesh settles at ₹11,500; the User owes a ₹5,000 advance by Friday.
  _Call('ramesh', 10, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Quote bheja hai, dekh liya?'),
          ('u', 'Haan dekha, thoda kam karo'),
          ('o', '11500 final, isse kam nahi hoga'),
        ],
        [
          ('u', 'Theek hai, main shukravar tak 5000 advance bhej dunga'),
          ('o', 'Done, advance aate hi dispatch karta hoon'),
        ],
      ],
      summary: ['Ramesh, the tile supplier.', 'Agreed ₹11,500 for the tiles; the User pays ₹5,000 advance by Friday.', 'Ramesh dispatches once the advance arrives.'],
      rewrites: [
        ('Ramesh asks if the User saw the quote. The User asks for a lower price. Ramesh says ₹11,500 is final.', ['quote', 'price', 'discount', 'tiles', 'final']),
        ('The User will send ₹5,000 advance by Friday (shukravar). Ramesh will dispatch once the advance arrives.', ['advance', 'payment', 'dispatch', 'shukravar', 'friday']),
      ],
      entities: [(2, 'amount', '11500', 1150000, 'paise'), (3, 'amount', '5000', 500000, 'paise'), (3, 'date', 'shukravar tak', null, null)],
      promises: [
        ('user', 'Send ₹5,000 advance to Ramesh', 3, 500000, 'shukravar tak', 0.92),
        ('other', 'Dispatch the tiles after the advance', 4, null, null, 0.55),
      ],
      role: 'tile supplier',
      evidence: 0,
      otherConf: 0.8,
      recap: 'As discussed: ₹11,500 final, ₹5,000 advance by Friday.'),
  // 2. Delivery the day after tomorrow.
  _Call('ramesh', 6, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Advance mil gaya, 20 box parso deliver ho jayega'),
          ('u', 'Theek hai, site pe Ganesh rahega'),
        ]
      ],
      summary: ['Ramesh, the tile supplier.', 'Got the advance; 20 boxes arrive the day after tomorrow.', 'Ganesh receives them at the site.'],
      rewrites: [('Ramesh got the advance and will deliver 20 boxes the day after tomorrow (parso). The User says Ganesh will be at the site.', ['delivery', 'boxes', 'tiles', 'parso', 'site'])],
      entities: [(0, 'quantity', '20 box', 20, 'boxes'), (1, 'name', 'Ganesh', null, null), (1, 'place', 'site', null, null)],
      promises: [('other', 'Deliver 20 boxes of tiles', 0, null, 'parso', 0.9)],
      role: 'tile supplier',
      evidence: 0,
      otherConf: 0.75),
  // 3. Raju the dakiya introduces himself.
  _Call('raju', 14, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Namaste, main Raju bol raha hoon, dakiya. Aapka speed post aaya hai'),
          ('u', 'Achha, ghar pe koi nahi hai abhi'),
          ('o', 'Koi baat nahi, kal phir aaunga'),
        ]
      ],
      summary: ['Raju, the postman (dakiya).', 'A speed post came while nobody was home.', 'Raju comes again tomorrow.'],
      rewrites: [('Raju, the postman (dakiya), says a speed post has arrived for the User. The User says nobody is home. Raju will come again tomorrow.', ['dakiya', 'postman', 'mailman', 'courier', 'speed post', 'india post'])],
      entities: [(0, 'item', 'speed post', null, null)],
      promises: [('other', 'Bring the speed post again', 2, null, 'kal', 0.8)],
      name: 'Raju',
      role: 'postman',
      evidence: 0),
  // 4. Raju with an Amazon parcel.
  _Call('raju', 4, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Raju bol raha hoon, ek parcel hai Amazon ka, 3 baje tak ghar pe rahoge?'),
          ('u', 'Haan rahunga'),
        ]
      ],
      summary: ['Raju, the postman.', 'An Amazon parcel is coming by 3 pm.', 'The User stays home to receive it.'],
      rewrites: [('Raju has an Amazon parcel and asks if the User will be home by 3. The User says yes.', ['dakiya', 'postman', 'parcel', 'amazon', 'delivery'])],
      entities: [(0, 'item', 'parcel', null, null), (0, 'org', 'Amazon', null, null)],
      promises: [('user', 'Be home by 3 pm for the Amazon parcel', 1, null, 'aaj', 0.65)],
      name: 'Raju',
      role: 'postman',
      evidence: 0),
  // 5. Mehta's quote.
  _Call('mehta', 9, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Mehta ji, bathroom renovation ka quote ready hai?'),
          ('o', 'Haan, total 45000 lagega, labour aur material milake'),
          ('u', 'Thoda zyada hai, main soch ke batata hoon'),
        ]
      ],
      summary: ['Mehta, the contractor.', "Mehta's quote for the bathroom renovation is ₹45,000 with labour and material.", 'The User gets back to him.'],
      rewrites: [("The User asks Mehta for the bathroom renovation quote. Mehta quotes ₹45,000 total, labour and material together. The User finds it high and will get back to him.", ['quote', 'bathroom', 'renovation', 'contractor', 'labour', 'material'])],
      entities: [(1, 'amount', '45000', 4500000, 'paise'), (0, 'item', 'bathroom renovation', null, null)],
      promises: [('user', 'Get back to Mehta on the bathroom quote', 2, null, null, 0.7)],
      role: 'contractor',
      evidence: 1,
      otherConf: 0.8),
  // 6. Mehta agrees ₹42,000, work from Monday.
  _Call('mehta', 3, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Kya socha quote ke baare mein?'),
          ('u', '42000 mein karo toh final'),
          ('o', 'Chalo theek hai, Monday se kaam shuru'),
        ]
      ],
      summary: ['Mehta, the contractor.', 'Bathroom work agreed at ₹42,000.', 'Work starts Monday.'],
      rewrites: [('Mehta asks about the quote. The User offers ₹42,000 as final. Mehta agrees and will start work on Monday.', ['quote', 'bathroom', 'contractor', 'monday', 'start'])],
      entities: [(1, 'amount', '42000', 4200000, 'paise'), (2, 'date', 'Monday', null, null)],
      promises: [('other', 'Start the bathroom work', 2, null, 'Monday', 0.85)],
      role: 'contractor',
      evidence: 2,
      otherConf: 0.75),
  // 7. Priya, a customer, in Marathi.
  _Call('priya', 8, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Namaskar, mi Priya boltey, mala 50 box tiles pahije, kiti hoil?'),
          ('u', '50 box la 28000 hoil'),
          ('o', 'Theek aahe, sample pathva 5 tarikh paryant'),
          ('u', 'Ho, pathavto'),
        ]
      ],
      summary: ['Priya, a customer.', '50 boxes of tiles at ₹28,000.', 'The User sends samples by the 5th.'],
      rewrites: [('Priya, a customer, wants 50 boxes of tiles and asks the price. The User says ₹28,000 for 50 boxes. Priya asks for samples by the 5th (5 tarikh); the User agrees.', ['customer', 'tiles', 'sample', 'price', 'order', 'marathi'])],
      entities: [(0, 'quantity', '50 box', 50, 'boxes'), (1, 'amount', '28000', 2800000, 'paise'), (2, 'date', '5 tarikh', null, null)],
      promises: [('user', 'Send tile samples to Priya', 3, null, '5 tarikh', 0.88)],
      name: 'Priya',
      role: 'customer',
      evidence: 0),
  // 8. Selvam, a transporter, in Tamil (name said by the User).
  _Call('selvam', 7, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Selvam, truck venum, naalai Chennai ku'),
          ('o', 'Seri sir, 3500 rupees aagum'),
          ('u', 'Okay, book pannunga'),
          ('o', 'Naalai kaalai 8 mani ku truck varum'),
        ]
      ],
      summary: ['Selvam, the transporter.', 'A truck to Chennai for ₹3,500.', 'The truck comes tomorrow at 8 am.'],
      rewrites: [('The User asks Selvam for a truck to Chennai tomorrow. Selvam says ₹3,500. The User books it; the truck comes tomorrow at 8 am.', ['truck', 'transport', 'chennai', 'booking', 'tempo', 'tamil'])],
      entities: [(1, 'amount', '3500 rupees', 350000, 'paise'), (0, 'place', 'Chennai', null, null)],
      promises: [('other', 'Send the truck for Chennai', 3, null, 'naalai', 0.85)],
      name: 'Selvam',
      role: 'transporter',
      evidence: 0,
      otherConf: 0.8),
  // 9. A KYC scam with the speaker off.
  _Call('scam', 5, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Main SBI se bol raha hoon, aapka KYC aaj expire ho raha hai'),
          ('u', 'Kya? Kaise?'),
          ('o', 'Account block ho jayega, jo OTP aaya hai woh batao'),
          ('u', 'Main OTP nahi bataunga'),
        ]
      ],
      summary: ['A caller claiming to be from SBI.', 'Said the KYC expires today and asked for the OTP.', 'The User refused. Do not share codes.'],
      rewrites: [("A caller says he is from SBI and that the User's KYC expires today. He says the account will be blocked and asks for the OTP. The User refuses.", ['kyc', 'otp', 'bank', 'sbi', 'scam', 'account block'])],
      scam: [('fake_kyc', 0), ('credential_request', 2)],
      org: 'SBI',
      evidence: 0,
      otherConf: 0.4,
      trust: TrustLevel.likelyScam,
      reasons: [_otp, _kyc],
      speakerOn: false),
  // 10. Anita, the architect.
  _Call('anita', 11, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Sunil ji, client ko matte finish chahiye, 600x1200 size'),
          ('u', 'Stock mein hai, 40 box ready hai'),
          ('o', 'Perfect, kal site visit karte hain 11 baje'),
        ]
      ],
      summary: ['Anita, the architect.', 'Her client wants matte 600x1200 tiles; 40 boxes are in stock.', 'Site visit tomorrow at 11.'],
      rewrites: [('Anita says her client wants a matte finish in 600x1200 size. The User has 40 boxes in stock. They will visit the site tomorrow at 11.', ['architect', 'matte', 'tiles', 'stock', 'site visit'])],
      entities: [(0, 'item', 'matte finish 600x1200', null, null), (1, 'quantity', '40 box', 40, 'boxes')],
      promises: [('other', 'Site visit with the User', 2, null, 'kal', 0.7)],
      role: 'architect',
      evidence: 0),
  // 11. Kumar the electrician introduces himself.
  _Call('kumar', 13, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Bhaiya main Kumar, electrician, shop ki wiring ka kaam kal karunga'),
          ('u', 'Theek hai, 10 baje aa jao'),
        ]
      ],
      summary: ['Kumar, the electrician.', 'Shop wiring planned.', 'Kumar comes tomorrow at 10.'],
      rewrites: [('Kumar, an electrician, will do the shop wiring tomorrow. The User asks him to come at 10.', ['electrician', 'wiring', 'shop', 'bijli'])],
      promises: [('other', 'Do the shop wiring', 0, null, 'kal', 0.85)],
      name: 'Kumar',
      role: 'electrician',
      evidence: 0),
  // 12. Kumar's bill: the User owes ₹4,000 today.
  _Call('kumar', 2, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Kumar, wiring ka bill kitna hua?'),
          ('o', '2800 labour, 1200 saman, total 4000'),
          ('u', 'Theek hai, aaj shaam ko UPI kar dunga'),
        ]
      ],
      summary: ['Kumar, the electrician.', 'The wiring bill is ₹4,000.', 'The User pays by UPI this evening.'],
      rewrites: [('The User asks Kumar for the wiring bill. Kumar says ₹2,800 labour and ₹1,200 material, ₹4,000 total. The User will pay by UPI this evening.', ['electrician', 'bill', 'wiring', 'upi', 'payment'])],
      entities: [(1, 'amount', 'total 4000', 400000, 'paise')],
      promises: [('user', 'Pay Kumar ₹4,000 by UPI', 2, 400000, 'aaj shaam', 0.9)],
      name: 'Kumar',
      role: 'electrician',
      evidence: 1,
      otherConf: 0.7),
  // 13. Sharma ji orders 30 boxes.
  _Call('sharma', 1, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Mere ghar ke liye 30 box floor tiles bhejna hai'),
          ('u', 'Kal tak bhej deta hoon, 16500 ka bill banega'),
        ]
      ],
      summary: ['Sharma ji, a customer.', '30 boxes of floor tiles for his house, ₹16,500.', 'The User delivers by tomorrow.'],
      rewrites: [('Sharma ji wants 30 boxes of floor tiles for his house. The User will send them by tomorrow; the bill is ₹16,500.', ['customer', 'floor tiles', 'order', 'delivery', 'bill'])],
      entities: [(0, 'quantity', '30 box', 30, 'boxes'), (1, 'amount', '16500', 1650000, 'paise')],
      promises: [('user', 'Deliver 30 boxes of floor tiles to Sharma ji', 1, 1650000, 'kal tak', 0.9)],
      role: 'customer',
      evidence: 0,
      otherConf: 0.7),
  // 14. Deepak the plumber.
  _Call('deepak', 9, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Deepak bol raha hoon plumber, aapke yahan se 2 commode chahiye'),
          ('u', 'Ho jayega, 8500 each'),
        ]
      ],
      summary: ['Deepak, a plumber.', 'Wants 2 commodes at ₹8,500 each.', 'No date fixed.'],
      rewrites: [('Deepak, a plumber, wants 2 commodes. The User says ₹8,500 each.', ['plumber', 'commode', 'sanitary', 'toilet'])],
      entities: [(0, 'quantity', '2 commode', 2, 'commodes'), (1, 'amount', '8500 each', 850000, 'paise')],
      name: 'Deepak',
      role: 'plumber',
      evidence: 0),
  // 15. A BlueDart courier.
  _Call('bluedart', 6, CallDirection.incoming,
      blocks: [
        [
          ('o', 'BlueDart se Sanjay, aapka courier deliver karna hai, address confirm karo'),
          ('u', 'Shop 12, MG Road'),
        ]
      ],
      summary: ['Sanjay from BlueDart.', 'Confirmed the delivery address.', 'The courier arrives at the shop.'],
      rewrites: [('Sanjay from BlueDart has a courier for the User and asks to confirm the address. The User says Shop 12, MG Road.', ['courier', 'bluedart', 'delivery', 'address', 'parcel'])],
      entities: [(1, 'place', 'Shop 12, MG Road', null, null)],
      name: 'Sanjay',
      role: 'courier',
      org: 'BlueDart',
      evidence: 0),
  // 16. Raju again: a registry to sign.
  _Call('raju', 1, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Raju hoon, aaj aapki registry aayi hai, sign karna padega'),
          ('u', 'Theek hai, 5 baje ke baad aana'),
        ]
      ],
      summary: ['Raju, the postman.', 'A registered letter needs a signature.', 'Raju comes after 5 pm.'],
      rewrites: [('Raju says a registered letter (registry) came today and needs a signature. The User asks him to come after 5.', ['dakiya', 'postman', 'registry', 'registered post', 'signature'])],
      entities: [(0, 'item', 'registry', null, null)],
      promises: [('other', 'Bring the registered letter after 5 pm', 1, null, 'aaj', 0.62)],
      name: 'Raju',
      role: 'postman',
      evidence: 0),
  // 17. Selvam introduces himself: payment pending.
  _Call('selvam', 2, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Sir, Selvam pesaren, truck reach aachu, payment 3500 pending'),
          ('u', 'Ippo anuppuren'),
        ]
      ],
      summary: ['Selvam, the transporter.', 'The truck reached; ₹3,500 is pending.', 'The User pays now.'],
      rewrites: [('Selvam says the truck reached and ₹3,500 payment is pending. The User says he is sending it now.', ['transporter', 'truck', 'payment', 'pending', 'tamil'])],
      entities: [(0, 'amount', 'payment 3500', 350000, 'paise')],
      promises: [('user', 'Pay Selvam ₹3,500 for the truck', 1, 350000, 'ippo', 0.85)],
      name: 'Selvam',
      role: 'transporter',
      evidence: 0),
  // 18. Anita: samples arrived.
  _Call('anita', 4, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Anita ji, sample tiles bhej diye hain, mil gaye?'),
          ('o', 'Haan mil gaye, client ko pasand aaye'),
        ]
      ],
      summary: ['Anita, the architect.', 'The sample tiles arrived and the client liked them.', 'No next step yet.'],
      rewrites: [('The User asks Anita if the sample tiles arrived. Anita says yes and the client liked them.', ['architect', 'samples', 'tiles', 'client'])],
      role: 'architect',
      evidence: 1,
      otherConf: 0.7),
  // 19. Mehta wants a ₹10,000 advance today.
  _Call('mehta', 1, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Kal se kaam shuru, 10000 advance chahiye'),
          ('u', 'Aaj shaam tak bhejta hoon'),
        ]
      ],
      summary: ['Mehta, the contractor.', 'Work starts tomorrow; he wants ₹10,000 advance.', 'The User sends it this evening.'],
      rewrites: [('Mehta says work starts tomorrow and he needs ₹10,000 advance. The User will send it by this evening.', ['contractor', 'advance', 'payment', 'bathroom'])],
      entities: [(0, 'amount', '10000 advance', 1000000, 'paise')],
      promises: [('user', 'Send ₹10,000 advance to Mehta', 1, 1000000, 'aaj shaam tak', 0.9)],
      role: 'contractor',
      evidence: 0,
      otherConf: 0.75),
  // 20. Priya will order tomorrow (Marathi).
  _Call('priya', 2, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Priya tai, sample milale ka?'),
          ('o', 'Ho milale, mi udya order deil'),
        ]
      ],
      summary: ['Priya, a customer.', 'She got the samples.', 'She places the order tomorrow.'],
      rewrites: [('The User asks Priya if she got the samples. Priya says yes and will place the order tomorrow (udya).', ['customer', 'samples', 'order', 'marathi'])],
      promises: [('other', 'Place the tile order', 1, null, 'udya', 0.8)],
      name: 'Priya',
      role: 'customer',
      evidence: 1,
      otherConf: 0.8),
  // 21. Ramesh: 10 more boxes, speakers unsure.
  _Call('ramesh', 1, CallDirection.outgoing,
      blocks: [
        [
          ('u', 'Ramesh bhai, 10 box aur chahiye same design'),
          ('o', 'Ho jayega, 6000 extra, kal bhej dunga'),
        ]
      ],
      summary: ['Ramesh, the tile supplier.', '10 more boxes of the same design for ₹6,000.', 'Ramesh sends them tomorrow.'],
      rewrites: [('The User needs 10 more boxes of the same design. Ramesh says ₹6,000 extra and will send them tomorrow.', ['tiles', 'boxes', 'reorder', 'supplier'])],
      entities: [(0, 'quantity', '10 box', 10, 'boxes'), (1, 'amount', '6000 extra', 600000, 'paise')],
      promises: [('other', 'Send 10 more boxes', 1, 600000, 'kal', 0.8)],
      role: 'tile supplier',
      evidence: 1,
      otherConf: 0.7,
      speakerConf: 0.6),
  // 22. A wrong number.
  _Call('wrong', 0, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Hello, kaun? Pinky hai kya?'),
          ('u', 'Nahi, wrong number'),
        ]
      ],
      summary: ['An unsaved number.', 'Asked for Pinky; wrong number.', 'Nothing to do.'],
      rewrites: [('The caller asks for Pinky. The User says it is a wrong number.', ['wrong number'])],
      otherConf: 0.3),
  // 23. Sharma ji got the tiles.
  _Call('sharma', 0, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Tiles mil gaye, bahut badhiya hain'),
          ('u', 'Dhanyavaad, bill WhatsApp kar diya hai'),
        ]
      ],
      summary: ['Sharma ji, a customer.', 'He got the tiles and likes them.', 'The bill is on WhatsApp.'],
      rewrites: [('Sharma ji received the tiles and likes them. The User has sent the bill on WhatsApp.', ['customer', 'delivery', 'bill', 'whatsapp'])],
      role: 'customer',
      evidence: 0,
      otherConf: 0.7),
  // 24. Kumar got paid.
  _Call('kumar', 0, CallDirection.incoming,
      blocks: [
        [
          ('o', 'Payment mil gaya, thank you bhaiya'),
          ('u', 'Welcome, aur kaam ho toh batana'),
        ]
      ],
      summary: ['Kumar, the electrician.', 'He got the payment.', 'The User may call for more work.'],
      rewrites: [('Kumar says he received the payment and thanks the User. The User says he will call if there is more work.', ['electrician', 'payment', 'received'])],
      name: 'Kumar',
      role: 'electrician',
      evidence: 0),
];
