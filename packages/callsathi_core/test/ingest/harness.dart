// Shared set-up for Memory and ingestion tests: every port is a fake, time is
// a FakeClock, the database is in memory.
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';

const ramesh = '+919820011111';
const raju = '+919812345678';

final rameshContact = SavedContactInfo(lookupKey: 'lk:ramesh', displayName: 'Ramesh Tiles', numbersE164: const [ramesh]);

class Harness {
  Harness({bool online = true}) : connectivity = FakeConnectivity(online: online);

  final clock = FakeClock(1765000000000);
  final m = MemoryDatabase.inMemory();
  late final gate = PrivateGate.withKey(m, Uint8List.fromList(List.generate(32, (i) => 255 - i)));
  late final store = MemoryStore(m, gate: gate, clock: clock);
  final recordings = FakeRecordingSource();
  final stt = FakeSttBatch(turns: standardTurns);
  final llm = FakeLlmClient();
  final embeddings = FakeEmbeddingApi(dimensions: 64);
  final vectors = RecordingVectorIndex();
  final FakeConnectivity connectivity;
  final notifier = RecordingNotifier();
  final widget = RecordingWidgetRefresher();
  final files = FakeAudioFiles();
  final log = MemoryLog();

  late final pipeline = AfterCallPipeline(
    store: store,
    recordings: recordings,
    stt: stt,
    llm: llm,
    embeddings: embeddings,
    vectors: vectors,
    connectivity: connectivity,
    notifier: notifier,
    widget: widget,
    files: files,
    log: log,
  );
  late final lifecycle = PersonLifecycle(store: store, files: files, vectors: vectors, widget: widget);

  int get now => clock.nowMs();

  /// The brain's hang-up: writes the Call row, then hands it to the after-call lane.
  Future<int?> hangUp({
    String e164 = ramesh,
    int durationS = 60,
    int speakerOnS = 0,
    String? tempWav,
    SavedContactInfo? contact,
    bool answered = true,
    CallDirection direction = CallDirection.outgoing,
    TrustState trust = const TrustState(level: TrustLevel.looksReal),
  }) async {
    final started = now - durationS * 1000;
    final ended = now;
    final rec = LiveCallRecord(
      e164: e164,
      direction: direction,
      startedAtMs: started,
      endedAtMs: ended,
      answered: answered,
      trust: trust,
      speakerOnSeconds: speakerOnS,
      contact: contact,
      trustEvents: [TrustEventInput(tMs: started + 1000, kind: 'level', value: trust.level.wire)],
    );
    final id = store.calls.insertLiveCall(rec);
    await pipeline.onCallEnded(CallEnded(
      callId: id ?? -1,
      e164: e164,
      direction: direction,
      startedAtMs: started,
      endedAtMs: ended,
      answered: answered,
      speakerOnSeconds: speakerOnS,
      liveStreamed: false,
      finalTrust: trust,
      tempWavPath: tempWav,
    ));
    return id;
  }

  /// Writes a finished Call and runs [turns] through the digest and embedding
  /// jobs (no recording search, no speech-to-text). The digest answer(s) are
  /// queued on the fake model first.
  Future<int> ingest({
    String e164 = ramesh,
    SavedContactInfo? contact,
    List<Map<String, dynamic>>? digests,
    List<SttTurn>? turns,
    int durationS = 60,
    CallDirection direction = CallDirection.outgoing,
    int speakerOnS = 0,
    TrustState trust = const TrustState(level: TrustLevel.looksReal),
    bool replay = false,
  }) async {
    final started = now - durationS * 1000;
    final id = store.calls.insertLiveCall(LiveCallRecord(
      isReplay: replay,
      e164: e164,
      direction: direction,
      startedAtMs: started,
      endedAtMs: now,
      answered: true,
      trust: trust,
      speakerOnSeconds: speakerOnS,
      contact: contact,
    ))!;
    for (final d in digests ?? [standardDigest()]) {
      llm.enqueueJson(d);
    }
    await pipeline.processTranscript(id, turns ?? standardTurns);
    await runUntilIdle();
    return id;
  }

  /// A dialer file that matches a call that just ended [durationS] long.
  RecordingCandidate dialerFile({String name = 'Call_9820011111_rec.m4a', int durationS = 60, int size = 480000, int? createdAt}) {
    final f = RecordingCandidate(
      uri: 'content://media/$name',
      displayName: name,
      durationMs: durationS * 1000,
      sizeBytes: size,
      createdAtMs: createdAt ?? now + 1000,
    );
    recordings.files.add(f);
    return f;
  }

  /// Drains, then jumps the clock to the next due job, until nothing is
  /// queued before [limit] from now.
  Future<void> runUntilIdle({Duration limit = const Duration(hours: 1), AfterCallPipeline? on}) async {
    final stop = now + limit.inMilliseconds;
    for (var i = 0; i < 500; i++) {
      await (on ?? pipeline).drain();
      final next = store.jobs.nextRunAt();
      if (next == null || next > stop) return;
      if (next > now) clock.now = next;
    }
  }

  int count(String table, [String where = '1']) => m.db.select('SELECT count(*) AS n FROM $table WHERE $where').first['n'] as int;

  CallRow call(int id) => store.calls.byId(id)!;
}

/// Four turns, speaker "0" is the User, one Passage.
final standardTurns = [
  const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Ramesh bhai, 20 box tiles ka rate batao'),
  const SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: '20 box ka barah hazaar hoga'),
  const SttTurn(speakerId: '0', startMs: 6600, endMs: 10000, text: 'Theek hai, main shukravar tak 5000 advance bhejta hoon'),
  const SttTurn(speakerId: '1', startMs: 10600, endMs: 13000, text: 'Main kal tak quote bhej dunga'),
];

/// A valid digest for [standardTurns]. Override parts per test.
Map<String, dynamic> standardDigest({
  String userSpeakerId = '0',
  double speakerConfidence = 0.9,
  List<Map<String, dynamic>>? promises,
  List<Map<String, dynamic>>? entities,
  Map<String, dynamic>? otherParty,
  List<Map<String, dynamic>> scamSignals = const [],
  String rewrite = 'The User asks Ramesh the rate for 20 boxes of tiles. Ramesh says ₹12,000 (barah hazaar) for 20 boxes. '
      'The User will send ₹5,000 advance by Friday. Ramesh will send the quote by tomorrow.',
}) =>
    {
      'user_speaker_id': userSpeakerId,
      'speaker_confidence': speakerConfidence,
      'summary_en': ['Ramesh, the tile supplier.', '20 boxes of tiles quoted at ₹12,000.', 'Advance by Friday.'],
      'passages': [
        {
          'id': 0,
          'rewrite_en': rewrite,
          'keywords_en': ['tiles', 'quote', 'barah hazaar', 'supplier'],
        }
      ],
      'entities': entities ??
          [
            {'passage_id': 0, 'turn_idx': 1, 'kind': 'amount', 'raw_text': 'barah hazaar', 'value_num': 1200000, 'unit': 'paise', 'value_date': null},
            {'passage_id': 0, 'turn_idx': 0, 'kind': 'quantity', 'raw_text': '20 box', 'value_num': 20, 'unit': 'boxes', 'value_date': null},
          ],
      'promises': promises ??
          [
            {'owed_by': 'user', 'what': 'Send ₹5,000 advance to Ramesh', 'amount_paise': 500000, 'due_date': null, 'due_phrase': 'shukravar tak', 'turn_idx': 2, 'confidence': 0.9},
            {'owed_by': 'other', 'what': 'Send the tile quote', 'amount_paise': null, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 3, 'confidence': 0.85},
          ],
      'other_party': otherParty ?? {'name_said': null, 'role': 'tile supplier', 'org': null, 'evidence_turn_idx': 1, 'confidence': 0.8},
      'recap_draft': 'As discussed: 20 boxes, ₹12,000 total.',
      'scam_signals': scamSignals,
    };
