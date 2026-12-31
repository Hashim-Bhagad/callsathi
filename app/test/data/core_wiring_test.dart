// The app's data layer over the core: CoreAskBackend, PersonLifecycle through
// MemoryRepo, the Debug seeder, the providers and the background hooks.
// Offline and deterministic: core fakes only, no network.
import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi/data/api_keys.dart';
import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/core_ask_backend.dart';
import 'package:callsathi/data/core_services.dart' show recordingPickHooks;
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/guard/background_hooks.dart';
import 'package:callsathi/platform/platform_api.dart' show recordingPickHooksProvider;
import 'package:callsathi/platform/providers.dart';
import 'package:callsathi_core/ask.dart' as core;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show JobKind, MemoryStore, PersonLifecycle, PrivateGate;
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Embeddings that wait for [go].
class _HeldEmbeddings extends fx.FakeEmbeddingApi {
  final asked = Completer<void>();
  final go = Completer<void>();

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    if (!asked.isCompleted) asked.complete();
    await go.future;
    return super.embed(texts, timeout: timeout);
  }
}

void main() {
  late MemoryDatabase db;
  late core.BlobScanIndex index;
  late fx.SampleMemory sample;
  late PrivateGate gate;

  setUp(() async {
    db = MemoryDatabase.inMemory();
    index = core.BlobScanIndex(db, reason: 'test');
    gate = PrivateGate.withKey(db, await fx.FakeSecretStore().privateNumberKey());
    sample = await fx.seedSampleMemory(
      db,
      llm: fx.FakeLlmClient(),
      embeddings: fx.FakeEmbeddingApi(),
      vectors: index,
      store: MemoryStore(db, gate: gate),
    );
  });
  tearDown(() => db.close());

  core.AskService service({bool online = true}) => core.AskService(
    db: db,
    index: index,
    embeddings: fx.FakeEmbeddingApi(),
    llm: fx.FakeLlmClient(),
    connectivity: fx.FakeConnectivity(online: online),
  );

  group('CoreAskBackend', () {
    test('a short name takes the fast path: Person cards, no model call', () async {
      final backend = CoreAskBackend(MemoryRepo(db), Future.value(service()));
      expect(backend.isSample, isFalse);
      final events = await backend.ask('Ramesh').toList();
      // Keyword cards come at once; vector matches may replace them.
      final cards = events.whereType<AskPeopleEvent>().toList();
      expect(cards, isNotEmpty);
      expect(cards.length, lessThanOrEqualTo(2));
      expect(cards.first.people.map((p) => p.id), contains(sample.personIds['ramesh']));
      expect(cards.last.people.map((p) => p.id), contains(sample.personIds['ramesh']));
      expect(events.whereType<AskAnswerEvent>(), isEmpty);
    });

    test('offline: keyword source cards, labelled offline, steps first and one answer last', () async {
      final backend = CoreAskBackend(MemoryRepo(db), Future.value(service(online: false)));
      final events = await backend.ask('what did Ramesh quote for the tiles?').toList();
      expect(events.last, isA<AskAnswerEvent>());
      expect(events.whereType<AskAnswerEvent>(), hasLength(1));
      expect(events.whereType<AskStepEvent>(), isNotEmpty);
      final a = (events.last as AskAnswerEvent).answer;
      expect(a.offline, isTrue);
      expect(a.citations, isNotEmpty);
      expect(a.citations.every((c) => c.callId > 0 && c.quote.isNotEmpty), isTrue);
    });

    test('maps citation chips, unverified numbers, drafts and Retry onto the app answer', () async {
      final search = core.CallSearch(db: db, index: index, embeddings: fx.FakeEmbeddingApi()).fast('tiles');
      // Let the vector merge finish before tearDown closes the database.
      await search.merged;
      final hit = search.immediate.passages.first;
      final chip = core.CitationChip.fromPassage(hit);
      final backend = CoreAskBackend(MemoryRepo(db), Future.value(service()));
      final mapped = backend.mapAnswer(
        core.AskAnswer(
          outcome: core.AskOutcome.answered,
          text: 'Ramesh quoted ₹12,000 and ₹2,000 more.',
          citations: [
            chip,
            const core.CitationChip(kind: core.CitationKind.note, id: 9, label: 'Note'),
          ],
          unverifiedNumbers: const ['₹2,000'],
          sources: [hit],
          drafts: [
            const core.TaskDraft(promiseId: 7, title: 'Deliver 20 boxes', dueAt: 1000, personName: 'Ramesh'),
            const core.MessageDraft(
              personId: 1,
              personName: 'Ramesh',
              channel: core.MessageChannel.whatsapp,
              body: '20 boxes by Friday',
              passageIds: [1],
              e164AtDraft: '+919820011111',
            ),
          ],
        ),
      );
      // Note citations have no Call to open, so only the Passage chip stays.
      expect(mapped.citations, hasLength(1));
      expect(mapped.citations.single.callId, hit.callId);
      expect(mapped.citations.single.callStartedAtMs, hit.callStartedAt);
      expect(mapped.citations.single.quote, hit.textOriginal);
      expect(mapped.unverified, ['₹2,000']);
      expect(mapped.drafts.map((d) => d.kind), [DraftKind.task, DraftKind.whatsapp]);
      expect(mapped.drafts.first.promiseId, 7);
      expect(mapped.drafts.last.e164, '+919820011111');
      expect(mapped.notFound, isFalse);
      // The seeded Sample calls in real Memory keep their label (story 98).
      expect(mapped.fromSample, isTrue);
      db.db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [hit.callId]);
      expect(
        backend
            .mapAnswer(core.AskAnswer(outcome: core.AskOutcome.answered, text: 'x', citations: [chip], sources: [hit]))
            .fromSample,
        isFalse,
      );

      final slow = backend.mapAnswer(
        core.AskAnswer(
          outcome: core.AskOutcome.fallback,
          text: core.AskAnswer.timedOutText,
          sources: [hit],
          canRetry: true,
        ),
      );
      expect(slow.canRetry, isTrue);
      expect(slow.citations.single.callId, hit.callId);

      final none = backend.mapAnswer(
        const core.AskAnswer(outcome: core.AskOutcome.notFound, text: core.AskAnswer.notFoundText),
      );
      expect(none.notFound, isTrue);

      // "Which one do you mean?" with two cited moments: options to tap, no chips.
      final two = search.immediate.passages.take(2).map(core.CitationChip.fromPassage).toList();
      expect(two, hasLength(2));
      final ask = backend.mapAnswer(
        core.AskAnswer(
          outcome: core.AskOutcome.answered,
          text: 'Two calls fit. Which one do you mean?',
          citations: two,
          sources: search.immediate.passages.take(2).toList(),
        ),
      );
      expect(ask.options, hasLength(2));
      expect(ask.citations, isEmpty);
    });

    test('the 6 s cards are the moments the agent found (its last call read), else keyword matches', () async {
      final llm = fx.FakeLlmClient()
        ..enqueueToolCalls([
          {'name': 'get_last_calls', 'args': {'person_id': sample.personIds['ramesh']}}
        ])
        ..enqueueDelayedText(const Duration(milliseconds: 400), 'late');
      final svc = core.AskService(
        db: db,
        index: index,
        embeddings: fx.FakeEmbeddingApi(),
        llm: llm,
        connectivity: fx.FakeConnectivity(online: true),
      );
      final repo = MemoryRepo(db);
      final backend = CoreAskBackend(repo, Future.value(svc));
      const q = 'What did he say last time?';
      final keyword = [for (final h in repo.searchPassages(q, limit: 4)) '${h.passage.callId}@${h.tStartMs}'];
      String ids(List<Citation> cs) => cs.map((c) => '${c.callId}@${c.tStartMs}').join(',');
      expect(ids(await backend.sources(q)), keyword.join(','), reason: 'nothing asked yet: keyword matches');

      final toolDone = Completer<void>();
      final finished = Completer<void>();
      backend.ask(q).listen((e) {
        if (e is AskStepEvent && e.step.kind == AgentStepKind.toolResult && !toolDone.isCompleted) toolDone.complete();
      }, onDone: finished.complete);
      await toolDone.future;
      final newest = db.db.select('SELECT id FROM call WHERE person_id = ? ORDER BY started_at DESC LIMIT 1',
          [sample.personIds['ramesh']]).first['id'] as int;
      final moments = db.db.select('SELECT t_start_ms FROM passage WHERE call_id = ? ORDER BY idx LIMIT 4', [newest]);
      final interim = await backend.sources(q);
      expect(ids(interim), [for (final m in moments) '$newest@${m['t_start_ms']}'].join(','),
          reason: "the cards are Ramesh's last call, not keyword matches on the question");
      expect(interim.first.personName, startsWith('Ramesh'));
      expect(ids(await backend.sources('Something else?')), isNot(ids(interim)), reason: 'only for the question asked');

      await finished.future;
      expect(ids(await backend.sources(q)), keyword.join(','), reason: 'the run is over: keyword matches again');
    });

    test('a question stopped before its run starts never reaches the AI or the next session', () async {
      final llm = fx.FakeLlmClient();
      core.AskService over(fx.FakeEmbeddingApi embeddings) =>
          core.AskService(db: db, index: index, embeddings: embeddings, llm: llm, connectivity: fx.FakeConnectivity(online: true));

      // While the service opens.
      final opening = Completer<core.AskService>();
      final first = CoreAskBackend(MemoryRepo(db), opening.future);
      final early = first.ask('What did Ramesh quote for the tiles?').listen((_) {});
      await pumpEventQueue();
      unawaited(early.cancel());
      first.newConversation();
      opening.complete(over(fx.FakeEmbeddingApi()));
      await pumpEventQueue(times: 200);
      expect(llm.requests, isEmpty);

      // While a short query waits for matches by meaning.
      final slow = _HeldEmbeddings();
      final second = CoreAskBackend(MemoryRepo(db), Future.value(over(slow)));
      final short = second.ask('zebra pipe rate').listen((_) {});
      await slow.asked.future;
      unawaited(short.cancel());
      second.newConversation();
      slow.go.complete();
      await pumpEventQueue(times: 200);
      expect(llm.requests, isEmpty);

      // One nobody stopped still goes.
      llm.enqueueText('Nothing.');
      await second.ask('What did Ramesh quote for the tiles?').toList();
      expect(llm.requests, isNotEmpty);
    });

    test('confirm re-checks the core draft: a changed number is blocked, the stored one passes', () async {
      final backend = CoreAskBackend(MemoryRepo(db), Future.value(service()));
      core.MessageDraft draft(String e164) => core.MessageDraft(
        personId: sample.personIds['ramesh']!,
        personName: 'Ramesh',
        channel: core.MessageChannel.sms,
        body: '20 boxes by Friday',
        passageIds: const [1],
        e164AtDraft: e164,
      );
      final ok = await backend.confirm(CoreAskBackend.draftOf(draft('+919820011111')));
      expect(ok.ok, isTrue);
      expect(ok.payload?['e164'], '+919820011111');
      expect(ok.payload?['body'], '20 boxes by Friday');

      final changed = await backend.confirm(CoreAskBackend.draftOf(draft('+919800000000')));
      expect(changed.ok, isFalse);
      expect(changed.problem, isNotEmpty);

      final empty = await backend.confirm(CoreAskBackend.draftOf(draft('+919820011111')), editedBody: '  ');
      expect(empty.ok, isFalse);

      // A draft without a core card cannot be checked, so it never sends.
      final bare = await backend.confirm(const DraftAction(kind: DraftKind.sms, title: 'SMS', e164: '+919820011111'));
      expect(bare.ok, isFalse);
    });

    test('the sample backend has nothing to re-check', () async {
      final r = await SampleAskBackend(MemoryRepo(db))
          .confirm(const DraftAction(kind: DraftKind.task, title: 'Remind'));
      expect(r.ok, isTrue);
    });
  });

  test('a Proof clip goes through the core: Passage and English quote linked, shared time set', () {
    final repo = MemoryRepo(db);
    final callId = sample.callIds.first;
    db.db.execute("UPDATE call SET audio_path = '/private/audio/a.m4a', pinned = 0 WHERE id = ?", [callId]);
    final turn = repo.callDetail(callId)!.turns.first;
    final clipId = repo.makeProofClip(callId, turn);
    repo.setProofClipFile(clipId, '/clips/1.m4a');
    expect(repo.callDetail(callId)!.proofClips.singleWhere((p) => p.id == clipId).filePath, '/clips/1.m4a');
    var row = db.db.select('SELECT * FROM proof_clip WHERE id = ?', [clipId]).single;
    expect(row['passage_id'], isNotNull);
    expect(row['quote_english'], isNotNull);
    expect(row['quote_original'], turn.text);
    expect(row['shared_at'], isNull);
    expect(repo.call(callId)!.pinned, isTrue);

    repo.markProofClipShared(clipId);
    row = db.db.select('SELECT * FROM proof_clip WHERE id = ?', [clipId]).single;
    expect(row['shared_at'], isNotNull);

    // Unpinning the only clip unpins the call it pinned, so both expire.
    repo.setProofClipPinned(clipId, false);
    expect(repo.call(callId)!.pinned, isFalse);
  });

  test('voice scores come from detail_json p, and older rows with a number in value still count', () {
    final repo = MemoryRepo(db);
    final callId = sample.callIds.first;
    db.db.execute('DELETE FROM trust_event');
    db.db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) VALUES (?, 1, 'voice', 'human', ?), "
      "(?, 2, 'voice', '0.420', NULL), (?, 3, 'voice', 'ai', '{\"code\":\"ai_voice\",\"text\":\"Voice\"}')",
      [callId, '{"logit":-2.0,"model":"m","t":1,"p":0.12,"t_lo":0.5,"t_hi":0.8}', callId, callId],
    );
    expect(repo.voiceScores(), [0.12, 0.42]);
    final events = repo.callDetail(callId)!.events;
    expect([for (final e in events) e.voiceScore], [0.12, 0.42, null]);
  });

  group('PersonLifecycle through MemoryRepo', () {
    late fx.FakeAudioFiles files;
    late fx.RecordingVectorIndex vectors;
    late fx.RecordingWidgetRefresher widget;
    late MemoryRepo repo;

    setUp(() {
      files = fx.FakeAudioFiles();
      vectors = fx.RecordingVectorIndex();
      widget = fx.RecordingWidgetRefresher();
      repo = MemoryRepo(
        db,
        lifecycle: () async => PersonLifecycle(
          store: MemoryStore(db, gate: gate),
          files: files,
          vectors: vectors,
          widget: widget,
        ),
      );
    });

    test('delete erases the Person, evicts vectors and refreshes the widget', () async {
      final id = sample.personIds['ramesh']!;
      final r = await repo.deletePerson(id);
      expect(r.deleted, isTrue);
      expect(repo.person(id), isNull);
      expect(repo.calls().where((c) => c.person.id == id), isEmpty);
      expect(vectors.evictions, 1);
      expect(widget.refreshes, isNotEmpty);
      // A deleted (not Private) number is still ingested later.
      expect(gate.isPrivate('+919820011111'), isFalse);
    });

    test('Mark as Private stores the HMAC of each number and the contact key', () async {
      final id = sample.personIds['mehta']!;
      // A real Person: a Sample one leaves nothing in the gate (UI re-check N3).
      db.db.execute('UPDATE person SET is_sample = 0 WHERE id = ?', [id]);
      final r = await repo.markPrivate(id);
      expect(r.deleted, isTrue);
      expect(repo.person(id), isNull);
      expect(gate.isPrivate('+919822033333'), isTrue);
      expect(gate.isPrivateContact('sample:mehta'), isTrue);
      // No raw number is stored.
      expect(db.db.select('SELECT hmac FROM private_number').map((r) => r['hmac']), isNot(contains('+919822033333')));
    });

    test('deleting a Person that does not exist reports it', () async {
      expect((await repo.deletePerson(999999)).deleted, isFalse);
    });
  });

  group('background hooks', () {
    test('without API keys the drain skips the cloud steps and leaves jobs queued', () async {
      expect(ApiKeys.hasFireworks && ApiKeys.hasSarvam, isFalse, reason: 'tests run without keys');
      final store = MemoryStore(db, gate: gate);
      store.jobs.enqueue(JobKind.digest, callId: sample.callIds.first);
      final before = db.db.select("SELECT COUNT(*) n FROM job WHERE state = 'queued'").first['n'];
      await drainJobQueue(db, log: const NullLog(), secrets: fx.FakeSecretStore());
      expect(db.db.select("SELECT COUNT(*) n FROM job WHERE state = 'queued'").first['n'], before);
    });

    test('the retention sweep deletes expired unpinned audio and keeps transcripts', () async {
      final callId = sample.callIds.first;
      db.db.execute('UPDATE call SET audio_path = ?, audio_expires_at = 1, pinned = 0 WHERE id = ?', [
        '/nonexistent/a.m4a',
        callId,
      ]);
      final widget = fx.RecordingWidgetRefresher();
      await runRetentionSweep(db, widget: widget, log: const NullLog(), secrets: fx.FakeSecretStore());
      final row = db.db.select('SELECT audio_path FROM call WHERE id = ?', [callId]).first;
      expect(row['audio_path'], isNull);
      expect(db.db.select('SELECT COUNT(*) n FROM turn WHERE call_id = ?', [callId]).first['n'], greaterThan(0));
      expect(widget.refreshes, isNotEmpty);
    });
  });

  group('providers', () {
    late ProviderContainer c;
    late MemoryDatabase real;
    late SharedPreferences prefs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      real = MemoryDatabase.inMemory();
      c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          memoryDatabaseProvider.overrideWithValue(real),
          secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
        ],
      );
    });

    /// [c] with call notifications recorded in [cancelled] (and more overrides).
    ProviderContainer recording(List<int> cancelled, {ContactsSource? contacts}) {
      final x = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          memoryDatabaseProvider.overrideWithValue(real),
          secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
          cancelCallNotificationsProvider.overrideWithValue((ids) async => cancelled.addAll(ids)),
          if (contacts != null) contactsSourceProvider.overrideWithValue(contacts),
        ],
      );
      addTearDown(x.dispose);
      return x;
    }
    tearDown(() {
      c.dispose();
      real.close();
    });

    test('the VectorIndex is chosen once and its name and reason are exposed', () async {
      final idx = await c.read(vectorIndexProvider.future);
      expect(['sqlite-vec', 'blob-scan'], contains(idx.name));
      final status = c.read(vectorIndexStatusProvider)!;
      expect(status.name, idx.name);
      expect(status.reason, isNotEmpty);
      expect(VectorIndexStatus.current?.name, idx.name);
    });

    test('without a Fireworks key Ask stays on the labelled sample, even with real calls', () async {
      expect(c.read(askBackendProvider).isSample, isTrue);
      expect(await c.read(memoryActionsProvider).seedSampleIntoMemory(), greaterThan(0));
      expect(c.read(usingSampleProvider), isFalse);
      expect(c.read(askBackendProvider), isA<SampleAskBackend>());
    });

    test('Debug seeding runs the core sample once, every row tagged Sample', () async {
      final actions = c.read(memoryActionsProvider);
      final added = await actions.seedSampleIntoMemory();
      expect(added, greaterThan(0));
      expect(await actions.seedSampleIntoMemory(), 0);
      expect(real.db.select('SELECT COUNT(*) n FROM call WHERE is_sample = 0').first['n'], 0);
      expect(real.db.select('SELECT COUNT(*) n FROM call').first['n'], added);
    });

    test('Private picks store each number HMAC through the Private gate, and the lookup keys', () async {
      await c
          .read(profileProvider.notifier)
          .setPrivateKeys(
            ['lk:asha'],
            contacts: const [
              SavedContactInfo(
                lookupKey: 'lk:asha',
                displayName: 'Asha',
                numbersE164: ['+919811122222', '+919811133333'],
              ),
            ],
          );
      final gate = await c.read(privateGateProvider.future);
      expect(gate.isPrivate('+919811122222'), isTrue);
      expect(gate.isPrivate('+919811133333'), isTrue);
      expect(gate.isPrivateContact('lk:asha'), isTrue);
      expect(c.read(profileProvider).privateKeys, ['lk:asha']);
      expect(real.db.select('SELECT hmac FROM private_number').map((r) => r['hmac']), isNot(contains('+919811122222')));
    });

    test('without API keys, picking a recording attaches it and leaves transcription queued', () async {
      expect(ApiKeys.hasFireworks && ApiKeys.hasSarvam, isFalse, reason: 'tests run without keys');
      await c.read(memoryActionsProvider).seedSampleIntoMemory();
      final call = c.read(realMemoryRepoProvider).calls().first;
      final file = RecordingCandidate(
        uri: 'content://recordings/1',
        displayName: 'Call recording.m4a',
        durationMs: 60000,
        sizeBytes: 1000,
        createdAtMs: call.startedAt + 1000,
      );
      // Call audio allowed: the pick and Try again read the opt-in when tapped.
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      final picks = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          memoryDatabaseProvider.overrideWithValue(real),
          secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
          recordingSourceProvider.overrideWithValue(fx.FakeRecordingSource([file])),
          notifierProvider.overrideWithValue(fx.RecordingNotifier()),
          widgetRefresherProvider.overrideWithValue(fx.RecordingWidgetRefresher()),
          recordingPickHooksProvider.overrideWith(recordingPickHooks),
        ],
      );
      addTearDown(picks.dispose);
      final hooks = picks.read(recordingPickHooksProvider);

      final candidates = await hooks.candidates!(call.id);
      expect(candidates.map((f) => f.uri), [file.uri]);
      expect(await hooks.onPicked!(call.id, candidates.single), isTrue);

      final row = real.db.select('SELECT audio_path, ingest_state FROM call WHERE id = ?', [call.id]).first;
      // Every copy has a name of its own, so two picks never share a file.
      expect(row['audio_path'], matches(RegExp('^/private/audio/call_${call.id}_[0-9A-F]{32}\\.m4a\$')));
      expect(row['ingest_state'], 'queued_offline');
      final jobs = real.db.select("SELECT state FROM job WHERE call_id = ? AND kind = 'stt_submit'", [call.id]);
      expect(jobs.map((r) => r['state']), contains('queued'));
    });

    test('"Try again" on a failed call queues the digest from its saved words, never speech-to-text', () async {
      await c.read(memoryActionsProvider).seedSampleIntoMemory();
      final call = c.read(realMemoryRepoProvider).calls().firstWhere((x) => x.ingestState == IngestState.indexed);
      real.db.execute("UPDATE call SET ingest_state = 'failed' WHERE id = ?", [call.id]);
      // Call audio allowed: the pick and Try again read the opt-in when tapped.
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      final retries = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          memoryDatabaseProvider.overrideWithValue(real),
          secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
          recordingSourceProvider.overrideWithValue(fx.FakeRecordingSource()),
          notifierProvider.overrideWithValue(fx.RecordingNotifier()),
          widgetRefresherProvider.overrideWithValue(fx.RecordingWidgetRefresher()),
          recordingPickHooksProvider.overrideWith(recordingPickHooks),
        ],
      );
      addTearDown(retries.dispose);
      final hooks = retries.read(recordingPickHooksProvider);

      expect(await hooks.tryAgain!(call.id), isTrue);
      final jobs = real.db.select("SELECT kind, state FROM job WHERE call_id = ? AND state = 'queued'", [call.id]);
      expect(jobs.map((r) => r['kind']), contains(JobKind.digest));
      expect(jobs.map((r) => r['kind']), isNot(contains(JobKind.sttSubmit)));
      final state = real.db.select('SELECT ingest_state FROM call WHERE id = ?', [call.id]).single['ingest_state'];
      expect(state, anyOf('digesting', 'queued_offline'));
      // Not failed any more: a second tap has nothing to do.
      expect(await hooks.tryAgain!(call.id), isFalse);
    });

    test('Delete on the real store goes through the core lifecycle, and their notifications go', () async {
      final cancelled = <int>[];
      final calls = recording(cancelled);
      await calls.read(memoryActionsProvider).seedSampleIntoMemory();
      final repo = calls.read(memoryRepoProvider);
      final ramesh = repo.people().firstWhere((p) => p.numbers.contains('+919820011111'));
      // A real Person: a Sample one leaves nothing in the gate (UI re-check N3).
      real.db.execute('UPDATE person SET is_sample = 0 WHERE id = ?', [ramesh.id]);
      final callIds = [
        for (final r in real.db.select('SELECT id FROM call WHERE person_id = ?', [ramesh.id])) r['id'] as int,
      ];
      expect(callIds, isNotEmpty);
      final r = await calls.read(memoryActionsProvider).runAsync((r) => r.markPrivate(ramesh.id));
      expect(r.deleted, isTrue);
      final gate = await calls.read(privateGateProvider.future);
      expect(gate.isPrivate('+919820011111'), isTrue);
      expect(cancelled, unorderedEquals(callIds));
    });

    test('Mark as Private on a Debug-seeded Sample person writes no real gate rows (UI re-check N3)', () async {
      await c.read(memoryActionsProvider).seedSampleIntoMemory();
      final ramesh = c.read(memoryRepoProvider).people().firstWhere((p) => p.numbers.contains('+919820011111'));
      expect(ramesh.isSample, isTrue);
      await c.read(memoryActionsProvider).runAsync((r) => r.markPrivate(ramesh.id));
      expect(real.db.select('SELECT 1 FROM private_number'), isEmpty);
      expect(real.db.select('SELECT 1 FROM private_contact'), isEmpty);
      expect(c.read(privateNumberCountProvider), 0);
    });

    test('the resume resync keeps a Saved contact who shares a number, and returns whom it erased (AC N1, N7, M14)', () async {
      final cancelled = <int>[];
      const mom = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: ['+919811122222']);
      const shop = SavedContactInfo(
        lookupKey: 'lk:shop',
        displayName: 'Shop',
        numbersE164: ['+912226000022', '+919811133333'],
      );
      final contacts = fx.FakeContactsSource([mom, shop]);
      final r = recording(cancelled, contacts: contacts);
      await r.read(profileProvider.notifier).setPrivateKeys(['lk:mom'], contacts: const [mom]);
      final gate = await r.read(privateGateProvider.future);
      final store = MemoryStore(real, gate: gate);
      final shopPerson = store.people.ensureForNumber('+912226000022', contact: shop);
      final momPerson = store.people.ensureForNumber('+919811144444');
      final momCall = store.calls.insertCall(
        personId: momPerson,
        sourceKey: 'k1',
        e164: '+919811144444',
        direction: CallDirection.incoming,
        startedAtMs: 1765000000000,
      );
      // The User adds the shop landline, and Mom's new number, to Mom's contact.
      contacts.contacts[0] = const SavedContactInfo(
        lookupKey: 'lk:mom',
        displayName: 'Mom',
        numbersE164: ['+919811122222', '+912226000022', '+919811144444'],
      );
      final erased = await r.read(profileProvider.notifier).resyncPrivateContacts();
      expect(erased, [momPerson], reason: 'only the Unsaved person on Mom\'s new number');
      expect(real.db.select('SELECT 1 FROM person WHERE id = ?', [shopPerson]), isNotEmpty);
      expect(gate.isPrivate('+919811133333'), isFalse);
      expect(gate.isPrivateContact('lk:shop'), isFalse);
      expect(cancelled, [momCall], reason: "the erased Call's notifications go");
    });
  });
}
