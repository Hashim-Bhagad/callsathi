import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'harness.dart';

DigestInput _input() {
  final turns = [
    for (final (i, t) in standardTurns.indexed)
      DigestTurn(idx: i, speakerId: t.speakerId, startMs: t.startMs, endMs: t.endMs, text: t.text),
  ];
  return DigestInput(
    callStartMs: 1765000000000,
    direction: CallDirection.outgoing,
    turns: turns,
    chunks: chunkTurns([
      for (final t in turns)
        ChunkTurn(idx: t.idx, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId),
    ]),
  );
}

List<String> _errors(Map<String, dynamic> digest) {
  try {
    validateDigest(jsonEncode(digest), _input());
    return const [];
  } on DigestInvalid catch (e) {
    return e.errors;
  }
}

void main() {
  group('digest validation', () {
    test('the standard digest is valid', () {
      expect(_errors(standardDigest()), isEmpty);
    });

    test('every Passage id exactly once', () {
      final missing = standardDigest()..['passages'] = [];
      expect(_errors(missing), contains(contains('Passage ids missing: 0')));

      final twice = standardDigest();
      twice['passages'] = [...twice['passages'] as List, ...twice['passages'] as List];
      expect(_errors(twice), contains(contains('appears more than once')));

      final unknown = standardDigest();
      (unknown['passages'] as List).add({'id': 7, 'rewrite_en': 'x', 'keywords_en': <String>[]});
      expect(_errors(unknown), contains(contains('7 is not a Passage id')));
    });

    test('every turn_idx exists', () {
      final d = standardDigest(
        promises: [
          {
            'owed_by': 'user',
            'what': 'Pay',
            'amount_paise': null,
            'due_date': null,
            'due_phrase': null,
            'turn_idx': 9,
            'confidence': 0.9,
          },
        ],
      );
      expect(_errors(d), contains(contains('9 is not a turn idx')));
      final e = standardDigest(
        entities: [
          {
            'passage_id': 0,
            'turn_idx': -1,
            'kind': 'amount',
            'raw_text': '5000',
            'value_num': 500000,
            'unit': 'paise',
            'value_date': null,
          },
        ],
      );
      expect(_errors(e), contains(contains('-1 is not a turn idx')));
    });

    test('a rewrite that drops a number is rejected', () {
      expect(
        _errors(standardDigest(rewrite: 'The User asks about tiles and an advance.')),
        contains(contains('drops the numbers')),
      );
    });

    test('not JSON at all is rejected', () {
      expect(() => validateDigest('no json here', _input()), throwsA(isA<DigestInvalid>()));
    });

    test('a list of the wrong type is a validation error, a missing one is not', () {
      for (final key in ['summary_en', 'passages', 'entities', 'promises', 'scam_signals']) {
        for (final wrong in <Object>['text', <String, Object>{}]) {
          expect(_errors(standardDigest()..[key] = wrong), contains('root.$key has the wrong type'));
        }
      }
      final keywords = standardDigest();
      (keywords['passages'] as List).first['keywords_en'] = 'tiles';
      expect(_errors(keywords), ['passages[0].keywords_en has the wrong type']);

      for (final key in ['entities', 'promises', 'scam_signals']) {
        expect(_errors(standardDigest()..[key] = null), isEmpty);
      }
    });

    test('the request uses DeepSeek Flash with the strict schema', () async {
      final h = Harness();
      await h.ingest(contact: rameshContact);
      final req = h.llm.requests.single;
      expect(req.model, FireworksModels.deepseekFlash);
      final schema = req.jsonSchema!;
      expect(schema['additionalProperties'], false);
      expect((schema['properties'] as Map)['user_speaker_id']['enum'], ['0', '1', 'unknown']);
      expect(schema['required'], containsAll(['passages', 'promises', 'scam_signals', 'other_party']));
    });
  });

  group('digest retry', () {
    test('one invalid answer gets one retry with the error text', () async {
      final h = Harness();
      final bad = standardDigest()..['passages'] = [];
      final id = await h.ingest(contact: rameshContact, digests: [bad, standardDigest()]);
      expect(h.llm.requests, hasLength(2));
      final retry = h.llm.requests[1].messages;
      expect(retry.last['role'], 'user');
      expect(retry.last['content'], contains('Passage ids missing: 0'));
      expect(retry[retry.length - 2]['role'], 'assistant');
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('a list of the wrong type gets the same retry', () async {
      final h = Harness();
      final bad = standardDigest()..['promises'] = 'none';
      final id = await h.ingest(contact: rameshContact, digests: [bad, standardDigest()]);
      expect(h.llm.requests, hasLength(2));
      expect(h.llm.requests.last.messages.last['content'], contains('root.promises has the wrong type'));
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('two invalid answers: transcript only, searchable, "Needs reprocessing"', () async {
      final h = Harness();
      final bad = standardDigest()..['passages'] = [];
      final id = await h.ingest(contact: rameshContact, digests: [bad, bad]);
      expect(h.llm.requests, hasLength(2));
      final c = h.call(id);
      expect(c.ingestState, IngestState.needsReprocessing);
      expect(c.summary, isEmpty);
      expect(h.count('turn'), 4);
      expect(h.count('passage'), 1);
      expect(h.count('promise'), 0);
      expect(h.count('task'), 0);
      final hits = h.m.db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'hazaar'");
      expect(hits, hasLength(1));
      expect(h.notifier.shown, isEmpty);
    });
  });

  group('honesty rules', () {
    test('speaker_confidence below 0.7: speakers unknown, Promises need review, no Task, Swap offered', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact, digests: [standardDigest(speakerConfidence: 0.6)]);
      final d = h.store.calls.detail(id)!;
      expect(d.turns.map((t) => t.speaker).toSet(), {'unknown'});
      expect(d.promises, hasLength(2));
      expect(d.promises.every((p) => p.needsReview), isTrue);
      expect(d.tasks, isEmpty);
      expect(d.offerSwapSpeakers, isTrue);
      // Who owes what is unsure: the widget counts and lists none of them.
      expect(h.widget.last!.youOwe, 0);
      expect(h.widget.last!.owedToYou, 0);
      expect(h.store.promises.nextThree(), isEmpty);
      // Swap speakers settles the labels: they count again.
      h.store.promises.swapSpeakers(id);
      await h.store.promises.refreshWidget(h.widget);
      expect(h.widget.last!.youOwe, 1);
      expect(h.widget.last!.owedToYou, 1);
    });

    test('Swap speakers flips owed_by in one update and rebuilds Tasks', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      var d = h.store.calls.detail(id)!;
      final userOwed = d.promises.firstWhere((p) => p.owedBy == OwedBy.user);
      final otherOwed = d.promises.firstWhere((p) => p.owedBy == OwedBy.other);
      expect(d.tasks.single.promiseId, userOwed.id);
      expect(d.turns.first.speaker, 'user');

      h.store.promises.swapSpeakers(id);

      d = h.store.calls.detail(id)!;
      expect(d.turns.first.speaker, 'other');
      expect(d.turns[1].speaker, 'user');
      expect(h.store.promises.byId(userOwed.id)!.owedBy, OwedBy.other);
      expect(h.store.promises.byId(otherOwed.id)!.owedBy, OwedBy.user);
      expect(d.tasks.single.promiseId, otherOwed.id);
      expect(h.store.promises.byId(otherOwed.id)!.extractionKey, extractionKey(id, 3, OwedBy.user));
      expect(d.offerSwapSpeakers, isFalse);
    });

    test('Swap speakers without diarization ids flips the labels themselves', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      h.m.db.execute('UPDATE turn SET speaker_id = NULL WHERE call_id = ?', [id]);
      final before = h.store.calls.detail(id)!.turns.map((t) => t.speaker).toList();

      h.store.promises.swapSpeakers(id);

      final d = h.store.calls.detail(id)!;
      expect(d.turns.map((t) => t.speaker).toList(), [
        for (final s in before)
          s == 'user'
              ? 'other'
              : s == 'other'
              ? 'user'
              : s,
      ]);
      expect(d.offerSwapSpeakers, isFalse);
    });

    test('Promise below 0.6 is Possible with no Task; a Task only for User-owed Promises', () async {
      final h = Harness();
      final id = await h.ingest(
        contact: rameshContact,
        digests: [
          standardDigest(
            promises: [
              {
                'owed_by': 'user',
                'what': 'Maybe visit the shop',
                'amount_paise': null,
                'due_date': null,
                'due_phrase': null,
                'turn_idx': 0,
                'confidence': 0.55,
              },
              {
                'owed_by': 'user',
                'what': 'Send advance',
                'amount_paise': 500000,
                'due_date': null,
                'due_phrase': null,
                'turn_idx': 2,
                'confidence': 0.6,
              },
              {
                'owed_by': 'other',
                'what': 'Send the quote',
                'amount_paise': null,
                'due_date': null,
                'due_phrase': null,
                'turn_idx': 3,
                'confidence': 0.95,
              },
            ],
          ),
        ],
      );
      final d = h.store.calls.detail(id)!;
      expect(d.possiblePromises.single.what, 'Maybe visit the shop');
      expect(d.firmPromises.map((p) => p.what), ['Send advance', 'Send the quote']);
      expect(d.tasks.single.title, 'Send advance');
      expect(d.tasks.single.state, 'draft');

      final lists = h.store.promises.openLists();
      expect(lists.possible.single.what, 'Maybe visit the shop');
      expect(lists.youOwe.single.what, 'Send advance');
      expect(lists.owedToYou.single.what, 'Send the quote');

      // Confirming a Possible Promise the User owes creates its Task.
      h.store.promises.confirm(d.possiblePromises.single.id);
      expect(h.store.tasks.forPromise(d.possiblePromises.single.id), isNotNull);
      // Marking the other side's Promise done never creates a Task.
      h.store.promises.markDone(d.firmPromises.last.id);
      expect(h.store.tasks.forPromise(d.firmPromises.last.id), isNull);
    });

    test('amounts in paise and due dates resolved against the call date', () async {
      final h = Harness();
      final id = await h.ingest(
        contact: rameshContact,
        digests: [
          standardDigest(
            entities: [
              {
                'passage_id': 0,
                'turn_idx': 1,
                'kind': 'amount',
                'raw_text': 'barah hazaar',
                'value_num': 12000,
                'unit': 'rupees',
                'value_date': null,
              },
              {
                'passage_id': 0,
                'turn_idx': 2,
                'kind': 'amount',
                'raw_text': '5000',
                'value_num': 500000,
                'unit': 'paise',
                'value_date': null,
              },
              {
                'passage_id': 0,
                'turn_idx': 3,
                'kind': 'date',
                'raw_text': 'kal',
                'value_num': null,
                'unit': null,
                'value_date': null,
              },
            ],
            promises: [
              // The model gave rupees; the same turn's amount says 5000 rupees.
              {
                'owed_by': 'user',
                'what': 'Send ₹5,000 advance',
                'amount_paise': 5000,
                'due_date': '2025-12-30',
                'due_phrase': 'shukravar tak',
                'turn_idx': 2,
                'confidence': 0.9,
              },
              {
                'owed_by': 'other',
                'what': 'Send the quote',
                'amount_paise': null,
                'due_date': null,
                'due_phrase': 'kal tak',
                'turn_idx': 3,
                'confidence': 0.9,
              },
            ],
          ),
        ],
      );
      final d = h.store.calls.detail(id)!;
      final amounts = d.entities.where((e) => e.kind == EntityKind.amount).toList();
      expect(amounts.map((e) => e.valueNum), [1200000, 500000]);
      expect(amounts.every((e) => e.unit == 'paise'), isTrue);
      expect(d.entities.firstWhere((e) => e.kind == EntityKind.date).valueDate, '2025-12-07');

      // The call is on Sat Dec 6 2025 (IST). "shukravar tak" is Friday Dec 12,
      // whatever date the model wrote; the words are kept.
      final advance = d.promises.firstWhere((p) => p.owedBy == OwedBy.user);
      expect(advance.amountPaise, 500000);
      expect(advance.duePhrase, 'shukravar tak');
      expect(advance.dueAt, endOfIstDayMs(DateTime.utc(2025, 12, 12)));
      expect(d.promises.firstWhere((p) => p.owedBy == OwedBy.other).dueAt, endOfIstDayMs(DateTime.utc(2025, 12, 7)));
      expect(d.tasks.single.dueAt, advance.dueAt);
    });

    test('Feat H1: an amount said with a fraction word is read right and the Promise stays firm', () async {
      final h = Harness();
      final turns = [
        const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Ramesh bhai, advance kitna?'),
        const SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: 'Saadhe teen hazaar bhej do'),
        const SttTurn(speakerId: '0', startMs: 6600, endMs: 10000, text: 'Theek hai, shukravar tak bhejta hoon'),
        const SttTurn(speakerId: '1', startMs: 10600, endMs: 13000, text: 'Ek lakh saath hazaar ka poora order hai'),
      ];
      final id = await h.ingest(
        contact: rameshContact,
        turns: turns,
        digests: [
          standardDigest(
            rewrite: 'The User asks the advance. Ramesh says ₹3,500 (saadhe teen hazaar). The User will send it by Friday. '
                'The full order is ₹1,60,000 (ek lakh saath hazaar).',
            entities: [
              {'passage_id': 0, 'turn_idx': 1, 'kind': 'amount', 'raw_text': 'saadhe teen hazaar', 'value_num': 350000, 'unit': 'paise', 'value_date': null},
              {'passage_id': 0, 'turn_idx': 3, 'kind': 'amount', 'raw_text': 'ek lakh saath hazaar', 'value_num': 16000000, 'unit': 'paise', 'value_date': null},
            ],
            promises: [
              {'owed_by': 'user', 'what': 'Send ₹3,500 advance', 'amount_paise': 350000, 'due_date': null, 'due_phrase': 'shukravar tak', 'turn_idx': 2, 'confidence': 0.9},
            ],
          ),
        ],
      );
      final d = h.store.calls.detail(id)!;
      expect(d.entities.where((e) => e.kind == EntityKind.amount).map((e) => e.valueNum), [350000, 16000000]);
      final p = d.promises.single;
      expect(p.amountPaise, 350000);
      expect(p.confidence, 0.9);
      expect(h.store.promises.openLists().youOwe.single.id, p.id);
    });

    test('a spoken amount keeps all its number groups in Memory and Promises', () async {
      final h = Harness();
      final id = await h.ingest(
        contact: rameshContact,
        turns: const [
          SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Ramesh bhai, advance kitna?'),
          SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: 'आठ हजार पांच सौ रुपये भेज दो'),
          SttTurn(speakerId: '0', startMs: 6600, endMs: 10000, text: 'Theek hai, shukravar tak bhejta hoon'),
          SttTurn(speakerId: '1', startMs: 10600, endMs: 13000, text: 'Delivery costs a thousand five hundred rupees'),
        ],
        digests: [
          standardDigest(
            rewrite: 'The advance is ₹8,500 and the User will send it by Friday. Delivery costs ₹1,500.',
            entities: [
              {
                'passage_id': 0,
                'turn_idx': 1,
                'kind': 'amount',
                'raw_text': 'आठ हजार पांच सौ',
                'value_num': 850000,
                'unit': 'paise',
                'value_date': null,
              },
              {
                'passage_id': 0,
                'turn_idx': 3,
                'kind': 'amount',
                'raw_text': 'a thousand five hundred rupees',
                'value_num': 150000,
                'unit': 'paise',
                'value_date': null,
              },
            ],
            promises: [
              {
                'owed_by': 'user',
                'what': 'Send ₹8,500 advance',
                'amount_paise': 850000,
                'due_date': null,
                'due_phrase': 'shukravar tak',
                'turn_idx': 2,
                'confidence': 0.9,
              },
            ],
          ),
        ],
      );
      final call = h.store.calls.detail(id)!;
      expect(call.entities.where((e) => e.kind == EntityKind.amount).map((e) => e.valueNum), [850000, 150000]);
      expect(call.firmPromises.single.amountPaise, 850000);
    });

    test('Feat L3: a time said in the due phrase is kept; a date alone is due at the end of the day', () async {
      final h = Harness();
      final turns = [
        const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Parcel kab aayega?'),
        const SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: 'Aaj dopahar 12 baje tak aa jaunga'),
        const SttTurn(speakerId: '0', startMs: 6600, endMs: 10000, text: 'Theek hai, main kal tak paise bhejta hoon'),
      ];
      final id = await h.ingest(
        contact: rameshContact,
        turns: turns,
        digests: [
          standardDigest(
            rewrite: 'The User asks when the parcel comes. Ramesh will bring it today by 12 noon. The User will pay tomorrow.',
            entities: const [],
            promises: [
              {'owed_by': 'other', 'what': 'Bring the parcel', 'amount_paise': null, 'due_date': null, 'due_phrase': 'aaj dopahar 12 baje tak', 'turn_idx': 1, 'confidence': 0.9},
              {'owed_by': 'user', 'what': 'Pay for the parcel', 'amount_paise': null, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 2, 'confidence': 0.9},
            ],
          ),
        ],
      );
      final d = h.store.calls.detail(id)!;
      // The call is on Sat Dec 6 2025 (IST).
      expect(d.promises.firstWhere((p) => p.owedBy == OwedBy.other).dueAt, istDayTimeMs(DateTime.utc(2025, 12, 6), 12 * 60));
      expect(d.promises.firstWhere((p) => p.owedBy == OwedBy.user).dueAt, endOfIstDayMs(DateTime.utc(2025, 12, 7)));
    });

    test('scam-signal quotes come from the original turn, and speaker-off calls get the warning', () async {
      final h = Harness();
      final turns = [
        const SttTurn(
          speakerId: '1',
          startMs: 0,
          endMs: 4000,
          text: 'Sir aapka account block ho jayega, OTP bata dijiye',
        ),
        const SttTurn(speakerId: '0', startMs: 4600, endMs: 7000, text: 'Kaunsa OTP?'),
        const SttTurn(speakerId: '1', startMs: 7600, endMs: 12000, text: 'Jo abhi SMS aaya hai woh code'),
      ];
      final id = await h.ingest(
        e164: raju,
        turns: turns,
        digests: [
          {
            'user_speaker_id': '0',
            'speaker_confidence': 0.9,
            'summary_en': ['An unsaved caller.', 'Asked for the OTP from an SMS.', 'Nothing to do.'],
            'passages': [
              {
                'id': 0,
                'rewrite_en':
                    'The caller says the account will be blocked and asks for the OTP. The User asks which OTP. The caller says the code in the SMS.',
                'keywords_en': ['otp', 'bank'],
              },
            ],
            'entities': <Object>[],
            'promises': <Object>[],
            'other_party': {'name_said': null, 'role': null, 'org': null, 'evidence_turn_idx': null, 'confidence': 0.2},
            'recap_draft': null,
            'scam_signals': [
              {'category': 'credential_request', 'turn_idx': 0},
              {'category': 'credential_request', 'turn_idx': 1}, // the User's own turn: dropped
            ],
          },
        ],
      );
      final c = h.call(id);
      expect(c.scamSignals.single.quote, 'Sir aapka account block ho jayega, OTP bata dijiye');
      expect(h.notifier.shown.map((n) => n.body), contains(scamAfterCallWarning));
    });
  });

  group('reprocessing', () {
    test('reprocessing is idempotent via extraction_key and keeps User confirmations', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final before = h.store.promises.forCall(id);
      h.store.promises.confirm(before.last.id);
      final llmCalls = h.llm.requests.length;

      h.llm.enqueueJson(standardDigest());
      h.pipeline.reprocess(id);
      await h.runUntilIdle();

      final after = h.store.promises.forCall(id);
      expect(h.llm.requests.length, llmCalls + 1);
      expect(after.map((p) => p.id), before.map((p) => p.id));
      expect(after.map((p) => p.extractionKey), before.map((p) => p.extractionKey));
      expect(after.last.userConfirmed, isTrue);
      expect(h.count('promise'), 2);
      expect(h.count('task'), 1);
      expect(h.count('passage'), 1);
      expect(h.count('passage_fts'), 1);
      expect(h.count('turn'), 4);
      expect(h.stt.created, isEmpty); // speech-to-text never runs twice
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('Feat M1: a re-digest that moves a done or cancelled Promise to another turn keeps it closed', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final before = h.store.promises.forCall(id);
      final advance = before.firstWhere((p) => p.owedBy == OwedBy.user);
      final quote = before.firstWhere((p) => p.owedBy == OwedBy.other);
      h.store.promises.markDone(advance.id);
      h.store.promises.cancel(quote.id);
      expect(h.store.promises.byId(advance.id)!.userConfirmed, isTrue);
      expect(h.store.promises.byId(quote.id)!.userConfirmed, isTrue);
      // A row closed before this fix has user_confirmed = 0: it is kept too.
      h.m.db.execute('UPDATE promise SET user_confirmed = 0 WHERE id = ?', [quote.id]);

      // The new digest ties each commitment to the turn before.
      h.llm.enqueueJson(standardDigest(promises: [
        {'owed_by': 'user', 'what': 'Send ₹5,000 advance to Ramesh', 'amount_paise': 500000, 'due_date': null, 'due_phrase': 'shukravar tak', 'turn_idx': 1, 'confidence': 0.9},
        {'owed_by': 'other', 'what': 'Send the tile quote.', 'amount_paise': null, 'due_date': null, 'due_phrase': 'kal tak', 'turn_idx': 2, 'confidence': 0.85},
      ]));
      h.pipeline.reprocess(id);
      await h.runUntilIdle();

      final after = h.store.promises.forCall(id);
      expect(after.map((p) => p.id).toSet(), {advance.id, quote.id});
      expect(h.store.promises.byId(advance.id)!.status, 'done');
      expect(h.store.promises.byId(advance.id)!.turnIdx, 1);
      expect(h.store.promises.byId(quote.id)!.status, 'cancelled');
      expect(h.store.promises.openLists().youOwe, isEmpty);
      expect(h.store.promises.openLists().owedToYou, isEmpty);
      expect(h.store.tasks.forPromise(advance.id)!.state, 'done');
      expect(h.count('task'), 1);

      // A digest that fails twice keeps only the transcript, and the closed rows.
      final bad = standardDigest()..['passages'] = [];
      h.llm.enqueueJson(bad);
      h.llm.enqueueJson(bad);
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      expect(h.store.promises.forCall(id).map((p) => p.status).toSet(), {'done', 'cancelled'});
    });

    test('Feat M1: after Swap speakers a repeated closed Promise stays closed on the chosen side', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final quote = h.store.promises.forCall(id).singleWhere((p) => p.owedBy == OwedBy.other);
      h.store.promises.markDone(quote.id);
      h.store.promises.swapSpeakers(id);
      final repeated = {'owed_by': 'other', 'what': 'Send   the TILE quote!', 'confidence': 0.85};
      h.llm.enqueueJson(standardDigest(promises: [
        {...repeated, 'turn_idx': 2},
        {...repeated, 'turn_idx': 3},
      ]));
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      final after = h.store.promises.forCall(id).single;
      expect(after.id, quote.id);
      expect(after.owedBy, OwedBy.user);
      expect(after.status, 'done');
      expect(h.store.tasks.forPromise(quote.id)!.state, 'done');
      expect(h.store.promises.nextThree(), isEmpty);
    });

    test('Feat M1: a done Promise and a draft can trade turns without trading status', () async {
      final h = Harness();
      const advance = {'owed_by': 'user', 'what': 'Send advance', 'confidence': 0.9};
      const quote = {'owed_by': 'user', 'what': 'Check quote', 'confidence': 0.9};
      final id = await h.ingest(digests: [
        standardDigest(promises: [
          {...advance, 'turn_idx': 0},
          {...quote, 'turn_idx': 2},
        ]),
      ]);
      final original = h.store.promises.forCall(id).first;
      h.store.promises.markDone(original.id);
      h.llm.enqueueJson(standardDigest(promises: [
        {...quote, 'turn_idx': 0},
        {...advance, 'turn_idx': 2},
      ]));
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      final after = h.store.promises.forCall(id);
      expect(after, hasLength(2));
      expect(after.last.id, original.id);
      expect(after.last.what, 'Send advance');
      expect(after.last.status, 'done');
      expect(h.store.promises.openLists().youOwe.single.what, 'Check quote');
      expect(h.store.tasks.forPromise(after.first.id)!.state, 'draft');
    });

    group('a new Promise in the turn of one the User settled', () {
      const advance = {'owed_by': 'user', 'what': 'Send the advance', 'turn_idx': 2, 'confidence': 0.9};
      const samples = {'owed_by': 'user', 'what': 'Return the samples', 'turn_idx': 2, 'confidence': 0.9};
      const address = {'owed_by': 'user', 'what': 'Share the site address', 'turn_idx': 2, 'confidence': 0.9};

      Future<(Harness, int, PromiseRow)> settled(List<Map<String, dynamic>> said) async {
        final h = Harness();
        final id = await h.ingest(digests: [standardDigest(promises: said)]);
        final row = h.store.promises.forCall(id).single;
        h.store.promises.markDone(row.id);
        return (h, id, h.store.promises.byId(row.id)!);
      }

      Future<List<(String, String)>> redo(Harness h, int id, List<Map<String, dynamic>> said, {String user = '0'}) async {
        h.llm.enqueueJson(standardDigest(userSpeakerId: user, promises: said));
        h.pipeline.reprocess(id, quiet: true);
        await h.runUntilIdle();
        return [for (final p in h.store.promises.forCall(id)) (p.what, p.status)];
      }

      test('gets an open row and Task of its own, whichever is listed first', () async {
        for (final said in [[advance, samples], [samples, advance]]) {
          final (h, id, done) = await settled([advance]);
          const want = [('Send the advance', 'done'), ('Return the samples', 'open')];
          expect(await redo(h, id, said), unorderedEquals(want));
          expect(h.store.promises.byId(done.id)!.what, 'Send the advance');
          final open = h.store.promises.openLists().youOwe.single;
          expect(h.store.tasks.forPromise(open.id)!.state, 'draft');

          // The same digest again changes nothing.
          expect(await redo(h, id, said), unorderedEquals(want));
          expect(h.store.promises.openLists().youOwe.single.id, open.id);
          // Nor does one that finds only the open one.
          expect(await redo(h, id, [samples]), unorderedEquals(want));
        }
      });

      test('a third one stays out of both settled rows, sides known or guessed', () async {
        for (final user in ['0', 'unknown']) {
          final (h, id, _) = await settled([advance]);
          await redo(h, id, [advance, samples]);
          h.store.promises.markDone(h.store.promises.openLists().youOwe.single.id);
          expect(
            await redo(h, id, [advance, samples, address], user: user),
            unorderedEquals([('Send the advance', 'done'), ('Return the samples', 'done'), ('Share the site address', 'open')]),
            reason: user,
          );
        }
      });

      test('two settled as one row stay closed, and only a third is new', () async {
        final (h, id, _) = await settled([advance, samples]);
        const both = ('Send the advance; Return the samples', 'done');
        expect(await redo(h, id, [advance, samples]), [both]);
        expect(await redo(h, id, [advance, samples, address]), unorderedEquals([both, ('Share the site address', 'open')]));
      });

      test('the settled one in other words is still settled', () async {
        final (h, id, done) = await settled([advance]);
        expect(await redo(h, id, [{...advance, 'what': 'Transfer money first'}]), [('Transfer money first', 'done')]);
        expect(h.store.promises.forCall(id).single.id, done.id);
      });

      test('in words close to the settled one is still a new one', () async {
        final quote = {...advance, 'what': 'Send the quote'};
        for (final said in [[advance, quote], [quote, advance]]) {
          final (h, id, _) = await settled([advance]);
          const want = [('Send the advance', 'done'), ('Send the quote', 'open')];
          expect(await redo(h, id, said), unorderedEquals(want));
          expect(await redo(h, id, [quote]), unorderedEquals(want));
        }
      });

      test('is told from the settled one put another way', () async {
        final (h, id, done) = await settled([advance]);
        final today = {...advance, 'what': 'Send the advance today'};
        expect(
          await redo(h, id, [samples, today]),
          unorderedEquals([('Send the advance today', 'done'), ('Return the samples', 'open')]),
        );
        expect(h.store.promises.byId(done.id)!.what, 'Send the advance today');
      });

      test('is listed with the other when neither can be told to be the settled one', () async {
        final (h, id, _) = await settled([advance]);
        expect(
          await redo(h, id, [{...advance, 'what': 'Transfer money first'}, samples]),
          unorderedEquals([('Send the advance', 'done'), ('Transfer money first; Return the samples', 'open')]),
        );
      });
    });

    test('a Promise said again on a later call is not listed twice while the first is open', () async {
      final h = Harness();
      final first = await h.ingest(contact: rameshContact);
      expect(h.store.promises.forCall(first), hasLength(2));

      h.clock.now = h.now + 600000; // ten minutes later, the same day
      final second = await h.ingest(contact: rameshContact);
      expect(second, isNot(first));
      expect(h.store.promises.forCall(second), isEmpty);
      expect(h.count('promise'), 2);
      expect(h.count('task'), 1);

      // Once the first is done, the same words make a new Promise.
      final quote = h.store.promises.forCall(first).firstWhere((p) => p.owedBy == OwedBy.other);
      h.store.promises.markDone(quote.id);
      h.clock.now = h.now + 600000;
      final third = await h.ingest(contact: rameshContact);
      expect(h.store.promises.forCall(third).map((p) => p.what), ['Send the tile quote']);
      expect(h.count('promise'), 3);
    });

    test('a Promise said twice in one call is listed once', () async {
      Map<String, dynamic> quote(int turn, {int? paise, String? phrase, double confidence = 0.9, String what = 'Send the quote'}) => {
            'owed_by': 'other', 'what': what, 'amount_paise': paise, 'due_date': null, 'due_phrase': phrase, //
            'turn_idx': turn, 'confidence': confidence,
          };
      Future<List<PromiseRow>> stored(List<Map<String, dynamic>> promises) async {
        final h = Harness();
        final id = await h.ingest(
          digests: [standardDigest(promises: promises, rewrite: 'The quote is 12000 for 20 boxes, 5000 advance, at 9.')],
          turns: const [
            SttTurn(speakerId: '1', startMs: 0, endMs: 2000, text: '12000 ka quote kal bhej dunga'),
            SttTurn(speakerId: '0', startMs: 2500, endMs: 4000, text: '20 box ka, 5000 advance'),
            SttTurn(speakerId: '1', startMs: 4500, endMs: 6000, text: 'Haan pakka, kal subah 9 baje'),
            SttTurn(speakerId: '1', startMs: 6500, endMs: 8000, text: 'parso bhi ek'),
          ],
        );
        return h.store.promises.forCall(id);
      }

      final again = await stored([quote(0, phrase: 'kal'), quote(2, phrase: 'kal', what: 'send the  quote.')]);
      expect(again.single.turnIdx, 0);
      final surer = await stored([quote(0, phrase: 'kal', confidence: 0.4), quote(2, phrase: 'kal')]);
      expect(surer.single.confidence, 0.9, reason: 'said for sure the second time');

      // Anything that differs is kept: losing an amount or a day is worse than one line too many.
      for (final (why, two) in [
        ('two days', [quote(0, phrase: 'kal'), quote(3, phrase: 'parso')]),
        ('two times', [quote(0, phrase: 'kal'), quote(2, phrase: 'kal subah 9 baje')]),
        ('two times of one day', [quote(0, phrase: 'kal'), quote(2, phrase: 'kal subah')]),
        ('two amounts', [quote(0, paise: 1200000), quote(2, paise: 500000)]),
        ('an amount and a day', [quote(0, paise: 1200000), quote(2, phrase: 'kal')]),
        ('two phrases with no date', [quote(0, phrase: 'kal bhej dunga'), quote(2, phrase: 'haan pakka')]),
        ('two things', [quote(0), quote(2, what: 'Send the samples')]),
        ('two sides', [quote(0), {...quote(2), 'owed_by': 'user'}]),
      ]) {
        expect(await stored(two), hasLength(2), reason: why);
      }
    });

    group('speakers nobody can tell apart', () {
      const turns = [
        SttTurn(speakerId: '0', startMs: 0, endMs: 1000, text: '5000 kal bhej dunga'),
        SttTurn(speakerId: '1', startMs: 1500, endMs: 2500, text: 'Theek hai'),
      ];
      Map<String, dynamic> digest(String user, String owedBy, {String what = 'Send the advance', List<Map<String, dynamic>> scam = const []}) =>
          standardDigest(
            userSpeakerId: user,
            rewrite: 'One side will send 5000 tomorrow.',
            entities: const [],
            scamSignals: scam,
            promises: [
              {
                'owed_by': owedBy, 'what': what, 'amount_paise': 500000, 'due_date': null, //
                'due_phrase': 'kal', 'turn_idx': 0, 'confidence': 0.9,
              },
            ],
          );
      Future<void> redo(Harness h, int id, Map<String, dynamic> d) async {
        h.llm.enqueueJson(d);
        h.pipeline.reprocess(id, quiet: true);
        await h.runUntilIdle();
      }

      test('unknown is never sure, whatever the model says', () async {
        final h = Harness();
        final id = await h.ingest(turns: turns, digests: [digest('unknown', 'user')]); // With confidence 0.9.
        expect(h.store.calls.detail(id)!.offerSwapSpeakers, isTrue);
        expect(h.store.promises.forCall(id).single.needsReview, isTrue);
      });

      test('a swap gives each Promise to whoever speaks in its turn, and settles it', () async {
        for (final guess in ['user', 'other']) {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [digest('unknown', guess)]);
          h.store.promises.swapSpeakers(id);
          var p = h.store.promises.forCall(id).single;
          expect((h.call(id).userSpeakerId, p.owedBy, p.needsReview), ('0', OwedBy.user, false));
          h.store.promises.swapSpeakers(id);
          p = h.store.promises.forCall(id).single;
          expect((h.call(id).userSpeakerId, p.owedBy, p.needsReview), ('1', OwedBy.other, false));
        }
      });

      test('a swap leaves alone what the User confirmed', () async {
        final h = Harness();
        final id = await h.ingest(turns: turns, digests: [digest('unknown', 'other')]);
        h.store.promises.confirm(h.store.promises.forCall(id).single.id);
        h.store.promises.swapSpeakers(id);
        expect(h.store.promises.forCall(id).single.owedBy, OwedBy.other);
      });

      group('Undo after a swap', () {
        /// The Call, its turns, Promises and Tasks, without the row ids of Tasks.
        Object state(Harness h, int id) => [
          h.m.getMeta(userSpeakersKey(id)),
          h.store.calls.detail(id)!.offerSwapSpeakers,
          for (final sql in [
            'SELECT user_speaker_id, speaker_confidence FROM call WHERE id = ?',
            'SELECT idx, speaker FROM turn WHERE call_id = ? ORDER BY idx',
            'SELECT * FROM promise WHERE call_id = ? ORDER BY id',
            'SELECT t.promise_id, t.title, t.due_at, t.state, t.target, t.external_ref FROM task t '
                'JOIN promise p ON p.id = t.promise_id WHERE p.call_id = ? ORDER BY p.id',
          ])
            [for (final r in h.m.db.select(sql, [id])) {...r}],
        ];

        Map<String, dynamic> two(String user) {
          final d = digest(user, 'user');
          final advance = (d['promises'] as List).single as Map<String, dynamic>;
          return {
            ...d,
            'promises': [advance, {...advance, 'owed_by': 'other', 'what': 'Say yes', 'turn_idx': 1}],
          };
        }

        void toCalendar(Harness h, int promiseId) =>
            h.store.tasks.confirm(h.store.tasks.forPromise(promiseId)!.id, target: 'calendar', externalRef: 'event-1');

        test('puts back unknown speakers, a confirmed Promise and the review flags', () async {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [two('unknown')]);
          final kept = h.store.promises.forCall(id).firstWhere((p) => p.owedBy == OwedBy.user);
          h.store.promises.confirm(kept.id);
          toCalendar(h, kept.id);
          final before = state(h, id);
          final undo = h.store.promises.swapSpeakers(id)!;
          expect(state(h, id), isNot(before));
          h.store.promises.undoSwapSpeakers(undo);
          expect(state(h, id), before);
        });

        test('puts back the third speaker as the User, and the Task on the calendar', () async {
          final h = Harness();
          final id = await h.ingest(
            turns: const [...turns, SttTurn(speakerId: '2', startMs: 3000, endMs: 4000, text: 'Haan')],
            digests: [two('2')],
          );
          toCalendar(h, h.store.promises.forCall(id).firstWhere((p) => p.owedBy == OwedBy.user).id);
          final before = state(h, id);
          final undo = h.store.promises.swapSpeakers(id)!;
          expect(h.call(id).userSpeakerId, '0');
          h.store.promises.undoSwapSpeakers(undo);
          expect(state(h, id), before);
        });

        test('keeps what the User did to a Promise in between', () async {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [two('0')]);
          final mine = h.store.promises.forCall(id).firstWhere((p) => p.owedBy == OwedBy.user);
          final undo = h.store.promises.swapSpeakers(id)!;
          h.store.promises.markDone(mine.id);
          h.store.promises.undoSwapSpeakers(undo);
          final p = h.store.promises.byId(mine.id)!;
          expect((p.owedBy, p.status, h.store.tasks.forPromise(p.id)!.state), (OwedBy.user, 'done', 'done'));
        });

        test('does nothing once the Call was digested again or deleted', () async {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [two('0')]);
          final undo = h.store.promises.swapSpeakers(id)!;
          await redo(h, id, two('1'));
          final now = state(h, id);
          h.store.promises.undoSwapSpeakers(undo);
          expect(state(h, id), now);
          await h.lifecycle.deletePerson(h.call(id).personId);
          h.store.promises.undoSwapSpeakers(undo);
          expect(h.m.getMeta(userSpeakersKey(id)), isNull);
        });
      });

      test('a swap with one speaker moves the words with the Promise, there and back, and a redo keeps it', () async {
        final h = Harness();
        final id = await h.ingest(
          turns: const [
            SttTurn(speakerId: '0', startMs: 0, endMs: 2000, text: '5000 kal bhej dunga'),
            SttTurn(speakerId: '0', startMs: 2500, endMs: 4000, text: 'Haan theek hai'),
          ],
          digests: [digest('0', 'user')],
        );
        (String, OwedBy) sides() =>
            ({for (final t in h.store.calls.turns(id)) t.speaker}.join(' '), h.store.promises.forCall(id).single.owedBy);
        expect(sides(), ('user', OwedBy.user));
        h.store.promises.swapSpeakers(id);
        expect(sides(), ('other', OwedBy.other));
        final chosen = h.m.getMeta(userSpeakersKey(id))!;
        await redo(h, id, digest(chosen, 'other'));
        expect(sides(), ('other', OwedBy.other));
        h.store.promises.swapSpeakers(id);
        expect(sides(), ('user', OwedBy.user));
      });

      test('the model is told who the User said they are, and a redo keeps the swap even if it answers unknown', () async {
        final h = Harness();
        final id = await h.ingest(turns: turns, digests: [digest('0', 'user')]);
        expect(h.llm.requests.last.messages.first['content'], contains('Decide which speaker id is the User'));
        h.store.promises.swapSpeakers(id);
        await redo(h, id, digest('unknown', 'user'));
        final system = h.llm.requests.last.messages.first['content'] as String;
        expect(system, contains('Speaker id "1" is the User'));
        expect(system, isNot(contains('Decide which speaker id')));
        final p = h.store.promises.forCall(id).single;
        expect((p.owedBy, p.needsReview), (OwedBy.other, false));
        expect(h.count('task'), 0);
      });

      test('a Promise the User settled does not come back on the other side', () async {
        for (final what in ['Send the advance', 'Send 5,000 rupees']) {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [digest('0', 'user')]);
          h.store.promises.markDone(h.store.promises.forCall(id).single.id);
          await redo(h, id, digest('unknown', 'other', what: what));
          final p = h.store.promises.forCall(id).single;
          expect((p.owedBy, p.status), (OwedBy.user, 'done'), reason: what);
        }
      });

      // Every way to settle some of three Promises, swap or not, and have the
      // next digest guess the sides: what the User settled is untouched, and
      // nothing is lost or listed twice.
      test('a redo that only guesses the sides loses nothing and adds nothing', () async {
        const said = [
          SttTurn(speakerId: '0', startMs: 0, endMs: 1000, text: '5000 kal bhej dunga, 20 box bhej dena'),
          SttTurn(speakerId: '1', startMs: 1500, endMs: 2500, text: 'Haan, 12000 parso bhej dunga'),
        ];
        const all = [('Send payment', 500000, 0), ('Deliver 20 boxes', null, 0), ('Send payment', 1200000, 1)];
        Map<String, dynamic> three(String user, int sides, {double confidence = 0.9, bool reversed = false}) {
          final promises = [
            for (final (i, (what, paise, turn)) in all.indexed)
              {
                'owed_by': sides >> i & 1 == 0 ? 'user' : 'other', 'what': what, 'amount_paise': paise, //
                'due_date': null, 'due_phrase': null, 'turn_idx': turn, 'confidence': 0.9,
              },
          ];
          return standardDigest(
            userSpeakerId: user,
            speakerConfidence: confidence,
            rewrite: '5000 tomorrow, 20 boxes, 12000 the day after.',
            entities: const [],
            promises: reversed ? promises.reversed.toList() : promises,
          );
        }

        (Object?, Object?, Object?, Object?, Object?, Object?) row(PromiseRow p) =>
            (p.status, p.userConfirmed, p.owedBy, p.what, p.amountPaise, p.turnIdx);
        bool settled(PromiseRow p) => p.userConfirmed || p.status != 'open';

        for (var n = 0; n < 2 * 3 * 7 * 8 * 2; n++) {
          final first = n.isEven ? '0' : 'unknown';
          final swap = n ~/ 2 % 3; // 0 never, 1 before settling, 2 after.
          final settle = n ~/ 6 % 7 + 1, guess = n ~/ 42 % 8;
          final sides = n ~/ 336 * 2; // 0: the first two are one side's, stored as one row.
          final why = 'first $first, sides $sides, swap $swap, settle $settle, guess $guess';
          final h = Harness();
          final id = await h.ingest(turns: said, digests: [three(first, sides)]);
          if (swap == 1) h.store.promises.swapSpeakers(id);
          for (final p in h.store.promises.forCall(id)) {
            final i = all.indexWhere((a) => p.what.startsWith(a.$1) && a.$2 == p.amountPaise);
            if (settle >> i & 1 == 0) continue;
            [h.store.promises.confirm, h.store.promises.markDone, h.store.promises.cancel][(n + i) % 3](p.id);
          }
          if (swap == 2) h.store.promises.swapSpeakers(id);
          final before = [for (final p in h.store.promises.forCall(id)) if (settled(p)) row(p)];

          for (final again in [
            three('unknown', guess, reversed: n % 5 == 0),
            three(h.call(id).userSpeakerId == '1' ? '1' : '0', guess, confidence: 0.6),
          ]) {
            await redo(h, id, again);
            final after = h.store.promises.forCall(id);
            expect([for (final p in after) if (settled(p)) row(p)], unorderedEquals(before), reason: why);
            for (final (what, paise, _) in all) {
              final found = after.where((p) => p.what.split('; ').contains(what) && (paise == null || p.amountPaise == paise));
              expect(found, hasLength(1), reason: '$why: $what $paise in ${after.map(row)}');
            }
          }
        }
      });

      test('after a swap the settled Promise of two in one turn is still found by the next digest', () async {
        Map<String, dynamic> promise(String what, String owedBy, int? paise) => {
              'owed_by': owedBy, 'what': what, 'amount_paise': paise, 'due_date': null, 'due_phrase': null, //
              'turn_idx': 0, 'confidence': 0.9,
            };
        Map<String, dynamic> two(String user, List<Map<String, dynamic>> promises) =>
            standardDigest(userSpeakerId: user, rewrite: '5000 tomorrow.', entities: const [], promises: promises);
        final h = Harness();
        final id = await h.ingest(
          turns: turns,
          digests: [two('unknown', [promise('Send tiles', 'other', null), promise('Send advance', 'user', 500000)])],
        );
        h.store.promises.markDone(h.store.promises.forCall(id).singleWhere((p) => p.what == 'Send advance').id);
        h.store.promises.swapSpeakers(id);
        await redo(h, id, two('0', [promise('Send 5,000 advance', 'user', 500000)]));
        expect(h.store.promises.forCall(id).single.status, 'done');
      });

      test('a redo warns of scam signs it finds for the first time, once', () async {
        const signs = [{'category': 'credential_request', 'turn_idx': 0}];
        final h = Harness();
        final id = await h.ingest(turns: turns, digests: [digest('0', 'user', scam: signs)]);
        h.notifier.shown.clear();
        await redo(h, id, digest('unknown', 'user', scam: signs));
        expect(h.notifier.shown.map((n) => n.body), [scamAfterCallWarning]);
        h.notifier.shown.clear();
        await redo(h, id, digest('unknown', 'user', scam: signs));
        expect(h.notifier.shown, isEmpty);
      });

      test('"Try again" does not warn about a call the User marked as a mistake', () async {
        const signs = [{'category': 'credential_request', 'turn_idx': 0}];
        for (final mistake in [true, false]) {
          final h = Harness();
          final id = await h.ingest(turns: turns, digests: [digest('1', 'other', scam: signs)]);
          h.store.calls.markTrustMistake(id, mistake: mistake);
          h.store.calls.setIngestState(id, IngestState.failed);
          h.notifier.shown.clear();
          h.llm.enqueueJson(digest('1', 'other', scam: signs));
          expect(h.pipeline.retryFailed(id), isTrue);
          await h.runUntilIdle();
          expect(h.call(id).scamSignals, isNotEmpty);
          final warnings = h.notifier.shown.where((n) => n.body == scamAfterCallWarning);
          expect(warnings, hasLength(mistake ? 0 : 1));
        }
      });
    });

    test('a proc_version change rebuilds from stored turns', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(h.pipeline.queueReprocessForVersionChange(), 0);
      h.m.db.execute("UPDATE call SET proc_version = 'digest:v0@old|embed:old' WHERE id = ?", [id]);
      h.llm.enqueueJson(standardDigest());
      expect(h.pipeline.queueReprocessForVersionChange(), 1);
      h.notifier.shown.clear();
      final refreshes = h.widget.refreshes.length;
      await h.runUntilIdle();
      expect(h.call(id).procVersion, h.pipeline.procVersion);
      expect(h.llm.requests, hasLength(2));
      expect(h.stt.created, isEmpty);
      expect(h.notifier.shown, isEmpty, reason: 'the User already had the notification for this Call');
      expect(h.widget.refreshes.length, greaterThan(refreshes));

      // Only the embedding model changed: re-embed, no digest.
      h.m.db.execute("UPDATE call SET proc_version = ? WHERE id = ?", ['${h.pipeline.digestVersion}|embed:old', id]);
      final embedsBefore = h.embeddings.calls;
      expect(h.pipeline.queueReprocessForVersionChange(), 1);
      await h.runUntilIdle();
      expect(h.llm.requests, hasLength(2));
      expect(h.embeddings.calls, embedsBefore + 1);
      expect(h.call(id).procVersion, h.pipeline.procVersion);
    });

    AfterCallPipeline restarted(Harness h) => AfterCallPipeline(
      store: h.store,
      recordings: h.recordings,
      stt: h.stt,
      llm: h.llm,
      embeddings: h.embeddings,
      vectors: h.vectors,
      connectivity: h.connectivity,
      notifier: h.notifier,
      widget: h.widget,
      files: h.files,
      log: h.log,
    );

    test(
      'the first drain after start rebuilds "Needs reprocessing" Calls only once the digest version changes',
      () async {
        final h = Harness();
        final bad = standardDigest()..['passages'] = [];
        final id = await h.ingest(contact: rameshContact, digests: [bad, bad]);
        expect(h.call(id).ingestState, IngestState.needsReprocessing);
        expect(h.call(id).procVersion, h.pipeline.digestVersion);

        // Same version: a restart does not ask the same model again.
        await restarted(h).drain();
        expect(h.llm.requests, hasLength(2));
        expect(h.call(id).ingestState, IngestState.needsReprocessing);

        // A newer digest version: the next start rebuilds it from stored turns.
        h.m.db.execute("UPDATE call SET proc_version = 'digest:v0@old' WHERE id = ?", [id]);
        h.llm.enqueueJson(standardDigest());
        final p = restarted(h);
        await p.drain();
        await p.drain();
        expect(h.llm.requests, hasLength(3));
        expect(h.stt.created, isEmpty);
        final c = h.call(id);
        expect(c.ingestState, IngestState.indexed);
        expect(c.procVersion, h.pipeline.procVersion);
        expect(c.summary, isNotEmpty);
      },
    );

    test('the first drain after start re-embeds a Call whose embedding failed for good', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      // As after a permanent embed failure: digest committed, no embedding.
      h.m.db.execute('UPDATE call SET proc_version = ? WHERE id = ?', [h.pipeline.digestVersion, id]);
      h.m.db.execute('UPDATE passage SET embedding = NULL WHERE call_id = ?', [id]);
      final embedsBefore = h.embeddings.calls;
      await restarted(h).drain();
      expect(h.embeddings.calls, embedsBefore + 1);
      expect(h.llm.requests, hasLength(1));
      expect(h.call(id).procVersion, h.pipeline.procVersion);
      expect(h.m.db.select('SELECT embedding FROM passage WHERE call_id = ?', [id]).single['embedding'], isNotNull);
    });

    test('"Try again" on a failed Call: the digest from stored turns, else a fresh speech-to-text job', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(h.pipeline.retryFailed(id), isFalse, reason: 'only a failed Call');
      h.m.db.execute("UPDATE call SET ingest_state = 'failed' WHERE id = ?", [id]);
      h.llm.enqueueJson(standardDigest());
      expect(h.pipeline.retryFailed(id), isTrue);
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(h.stt.created, isEmpty);

      // No turns: transcription starts again from the kept audio.
      final other = h.store.calls.insertLiveCall(
        LiveCallRecord(
          e164: raju,
          direction: CallDirection.incoming,
          startedAtMs: h.now - 60000,
          endedAtMs: h.now,
          answered: true,
          trust: const TrustState(level: TrustLevel.looksReal),
        ),
      )!;
      h.m.db.execute(
        "UPDATE call SET ingest_state = 'failed', audio_path = '/private/audio/x.m4a', stt_job_id = 'old' WHERE id = ?",
        [other],
      );
      expect(h.pipeline.retryFailed(other), isTrue);
      expect(h.call(other).ingestState, IngestState.transcribing);
      expect(h.call(other).sttJobId, isNull);
      expect(
        h.store.jobs.recent().where((j) => j.callId == other && j.kind == JobKind.sttSubmit && j.state == 'queued'),
        hasLength(1),
      );

      // No turns and no audio: nothing to try again from.
      h.m.db.execute("UPDATE call SET ingest_state = 'failed', audio_path = NULL WHERE id = ?", [other]);
      h.store.jobs.cancelForCall(other);
      expect(h.pipeline.retryFailed(other), isFalse);
    });

    test('one embeddings request per Call: its Passages and the Person profile', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(h.embeddings.batches, hasLength(1));
      final batch = h.embeddings.batches.single;
      expect(batch, hasLength(2));
      expect(batch.first, contains('Call with Ramesh Tiles'));
      final p = h.store.calls.passages(id).single;
      expect(p.embedVer, h.embeddings.modelId);
      expect(h.m.db.select('SELECT length(embedding) AS n FROM passage').first['n'], 64 * 4);
      expect(h.vectors.vectors[VectorKind.passage]!.keys, [p.id]);
    });
  });

  group('Promise evidence', () {
    test('phrase, date and amount must be in the words around the turn', () {
      const w = 'Theek hai, main shukravar tak 5000 advance bhejta hoon';
      bool holds({int? amount, String? date, String? phrase, Set<int> said = const {}}) => promiseEvidenceHolds(
        window: w,
        amountPaise: amount,
        saidAmountsPaise: said,
        dueDate: date,
        duePhrase: phrase,
      );
      expect(holds(phrase: 'Shukravar tak!', amount: 500000, date: '2025-12-19'), isTrue);
      expect(holds(phrase: 'somvar tak'), isFalse, reason: 'a phrase nobody said');
      expect(holds(phrase: 'shukra'), isFalse, reason: 'a word part is not the phrase');
      expect(holds(date: '2025-12-19'), isFalse, reason: 'a date with no phrase');
      expect(holds(amount: 900000), isFalse, reason: 'an amount nobody said');
      expect(holds(amount: 5000), isFalse, reason: 'rupees given as paise are put right before this check');
      expect(holds(amount: 1200000, said: {1200000}), isTrue, reason: 'an amount entity said in words');
      expect(
        promiseEvidenceHolds(
          window: 'मैं ५००० भेजूंगा',
          amountPaise: 500000,
          saidAmountsPaise: const {},
          dueDate: null,
          duePhrase: null,
        ),
        isTrue,
      );
    });

    test('rupees given as paise are put right, wherever the amount was said nearby', () {
      int paise(int given, {Set<int> own = const {}, Set<int> nearby = const {}, Set<int> said = const {}, String window = ''}) =>
          promiseAmountPaise(given, own: own, nearby: {...own, ...nearby}, said: {...own, ...nearby, ...said}, window: window);
      expect(paise(8000, own: {800000}), 800000);
      expect(paise(8000, nearby: {800000}), 800000);
      expect(paise(5000, own: {500000}, window: '50 box ka 5000 kal'), 500000, reason: 'the 50 is boxes');
      expect(paise(8000, own: {800000}, nearby: {8000}), 800000, reason: 'the own turn counts first');

      // Already in paise: nothing nearby may change it.
      expect(paise(800000, nearby: {800000}), 800000);
      expect(paise(50000, nearby: {5000000}, window: '50,000 ka kaam, 500 visit charge'), 50000);
      expect(paise(5000, own: {5000, 500000}), 5000);
      expect(paise(1200, nearby: {120000}, said: {1200}), 1200, reason: 'said earlier in the call');
      expect(paise(1200, window: 'Haan 600x1200 bhej dunga'), 1200, reason: 'a size is not an amount');
      expect(paise(250, window: '250 grams at ₹2.50'), 250);
      expect(paise(900000, nearby: {800000}, window: '8,000'), 900000, reason: 'nothing to go by');
      expect(paise(500, window: '9' * 400), 500, reason: 'no amount is that long');

      // ₹12,000 is said in turn 1, and the Promise is made in turn 2.
      final out = validateDigest(
        jsonEncode(standardDigest(promises: [
          {
            'owed_by': 'user', 'what': 'Send the money', 'amount_paise': 12000, 'due_date': null, //
            'due_phrase': 'shukravar tak', 'turn_idx': 2, 'confidence': 0.9,
          },
        ])),
        _input(),
      );
      expect((out.promises.single.amountPaise, out.promises.single.confidence), (1200000, 0.9));
    });

    test('a free thing has no amount, and stays a firm Promise', () {
      final out = validateDigest(
        jsonEncode(standardDigest(promises: [
          {
            'owed_by': 'other', 'what': 'Send the samples', 'amount_paise': 0, 'due_date': null, //
            'due_phrase': 'kal tak', 'turn_idx': 3, 'confidence': 0.9,
          },
        ])),
        _input(),
      );
      expect((out.promises.single.amountPaise, out.promises.single.confidence), (null, 0.9));
    });

    test('an unsupported Promise becomes Possible instead of rejecting the digest', () {
      final out = validateDigest(
        jsonEncode(
          standardDigest(
            promises: [
              {
                'owed_by': 'user',
                'what': 'Send ₹9,000 advance',
                'amount_paise': 900000,
                'due_date': null,
                'due_phrase': 'shukravar tak',
                'turn_idx': 2,
                'confidence': 0.9,
              },
              {
                'owed_by': 'other',
                'what': 'Send the quote',
                'amount_paise': null,
                'due_date': '2025-12-20',
                'due_phrase': 'parson',
                'turn_idx': 3,
                'confidence': 0.9,
              },
              {
                'owed_by': 'user',
                'what': 'Send ₹5,000 advance',
                'amount_paise': 500000,
                'due_date': null,
                'due_phrase': 'shukravar tak',
                'turn_idx': 2,
                'confidence': 0.9,
              },
            ],
          ),
        ),
        _input(),
      );
      expect(out.promises.map((p) => p.confidence), [unsupportedPromiseConfidence, unsupportedPromiseConfidence, 0.9]);
    });
  });

  group('recap draft', () {
    // Wednesday 16 Dec 2026, 11:00 IST.
    final wedDec16 = istDayTimeMs(DateTime.utc(2026, 12, 16), 11 * 60);

    DigestInput callInput(List<String> lines, {int? startMs, List<String?>? speakers}) {
      final turns = [
        for (final (i, text) in lines.indexed)
          DigestTurn(
            idx: i,
            speakerId: speakers == null ? (i.isEven ? '0' : '1') : speakers[i],
            startMs: i * 3000,
            endMs: i * 3000 + 2500,
            text: text,
          ),
      ];
      return DigestInput(
        callStartMs: startMs ?? wedDec16,
        direction: CallDirection.outgoing,
        turns: turns,
        chunks: [Chunk(idx: 0, turnFrom: 0, turnTo: turns.length - 1, startMs: 0, endMs: turns.last.endMs)],
      );
    }

    DigestOutput check({
      required List<String> turns,
      required String? recap,
      required String rewrite,
      List<String>? summary,
      List<Map<String, dynamic>> entities = const [],
      List<Map<String, dynamic>> promises = const [],
      String userSpeakerId = '0',
      double speakerConfidence = 0.9,
      int? startMs,
    }) {
      final d = {
        ...standardDigest(
          userSpeakerId: userSpeakerId,
          speakerConfidence: speakerConfidence,
          rewrite: rewrite,
          entities: entities,
          promises: promises,
          otherParty: const {'name_said': null, 'role': null, 'org': null, 'evidence_turn_idx': null, 'confidence': 0.5},
        ),
        'summary_en': ?summary,
        'recap_draft': recap,
      };
      return validateDigest(jsonEncode(d), callInput(turns, startMs: startMs));
    }

    test('prompt asks for the deal list and keeps the schema', () {
      final schema = digestJsonSchema(['0', '1']);
      expect((schema['properties'] as Map)['recap_draft'], {'type': ['string', 'null']});
      final system = buildDigestMessages(_input()).first['content'] as String;
      expect(system, contains('As discussed:'));
      expect(system, contains('Item, Rate, Quantity, Total, Delivery, Payment'));
      expect(system, contains('at most 7 lines'));
      expect(system, contains('no calculated sums'));
      expect(system, contains('no thanks or greetings'));
      expect(system, contains('put something off'));
      expect(system, contains('name neither side'));
    });

    test('keeps a full deal recap and caps output at 7 lines', () {
      const recap = 'As discussed:\n'
          'Item: floor tiles\n'
          'Rate: ₹68 per sq ft\n'
          'Quantity: 500 sq ft\n'
          'Total: ₹34,000\n'
          'Delivery: Dec 20\n'
          'Payment: ₹10,000 advance by Dec 18';
      final out = check(
        turns: const [
          'Floor tiles, 68 per sq ft, 500 sq ft, total 34000.',
          'Delivery 20 December, aur 10000 advance shukravar tak.',
        ],
        rewrite: 'Floor tiles at 68 per sq ft, 500 sq ft, total 34000. Delivery 20 December, 10000 advance by Friday.',
        recap: recap,
      );
      expect(out.recapDraft, recap);

      final tooLong = check(
        turns: const [
          'Floor tiles, 68 per sq ft, 500 sq ft, total 34000, delivery 20 Dec, 10000 advance by Dec 18, loading free.',
        ],
        rewrite: 'Floor tiles, 68, 500, 34000, 20 Dec, 10000 by Dec 18, loading free.',
        recap: '$recap\nLoading included',
      );
      expect(tooLong.recapDraft!.split('\n'), hasLength(7));
      expect(tooLong.recapDraft, recap);
    });

    test('keeps only the details present and accepts CRLF normalised to LF', () {
      final out = check(
        turns: const ['Floor tiles, 68 per sq ft.'],
        rewrite: 'Floor tiles at 68 per sq ft.',
        recap: 'As discussed:\r\nItem: floor tiles\r\nRate: ₹68 per sq ft\r\n',
      );
      expect(out.recapDraft, 'As discussed:\nItem: floor tiles\nRate: ₹68 per sq ft');
    });

    test('drops a line with a wrong or invented number while keeping the rest and passing validation', () {
      final out = check(
        turns: const [
          'Floor tiles 68 per sq ft, 500 sq ft chahiye.',
          '12 hazaar aur 5000 advance alag se.',
        ],
        rewrite: 'Floor tiles 68 per sq ft, 500 sq ft. 12 hazaar and 5000 advance.',
        // A hallucinated entity must not rescue an unsaid number.
        entities: const [
          {'passage_id': 0, 'turn_idx': 0, 'kind': 'amount', 'raw_text': '34000', 'value_num': 3400000, 'unit': 'paise', 'value_date': null},
        ],
        recap: 'As discussed:\n'
            'Item: floor tiles\n'
            'Rate: ₹68 per sq ft\n'
            'Quantity: 500 sq ft\n'
            'Total: ₹34,000\n'
            'Payment: ₹17,000 advance\n'
            'Balance: ₹12,000',
      );
      expect(
        out.recapDraft,
        'As discussed:\n'
        'Item: floor tiles\n'
        'Rate: ₹68 per sq ft\n'
        'Quantity: 500 sq ft\n'
        'Balance: ₹12,000',
      );
    });

    test('does not accept ₹12k when only 12 boxes was said, or ₹12 when only 12 hazaar was said', () {
      final inflated = check(
        turns: const ['12 boxes chahiye.'],
        rewrite: 'Needs 12 boxes.',
        recap: 'As discussed:\nItem: tiles\nTotal: ₹12k',
      );
      expect(inflated.recapDraft, 'As discussed:\nItem: tiles');

      final truncated = check(
        turns: const ['Total 12 hazaar hoga.'],
        rewrite: 'Total is 12 hazaar.',
        recap: 'As discussed:\nItem: tiles\nTotal: ₹12',
      );
      expect(truncated.recapDraft, 'As discussed:\nItem: tiles');
    });

    test('accepts Devanagari digits, hazaar, fraction words, lakh, and comma amounts', () {
      final out = check(
        turns: const [
          'Rate ६८ rupaye, quantity ५०० sq ft.',
          '१२ हजार advance aur saadhe teen hazaar delivery.',
          'Bada order 1.5 lakh ka aur purana balance barah hazaar.',
          'Ek lakh bees hazaar total.',
        ],
        rewrite: 'Rate 68, quantity 500. 12 hazaar advance, 3500 delivery. 1.5 lakh and 12000. 120000 total.',
        recap: 'As discussed:\n'
            'Rate: ₹68 per sq ft\n'
            'Quantity: 500 sq ft\n'
            'Payment: ₹12,000.00 advance\n'
            'Delivery: ₹3,500 charge\n'
            'Total: ₹1,50,000\n'
            'Balance: ₹12k',
      );
      expect(out.recapDraft!.split('\n'), hasLength(7));

      final indianCommas = check(
        turns: const ['Ek lakh bees hazaar hoga.'],
        rewrite: 'It will be 120000.',
        recap: 'As discussed:\nTotal: ₹1,20,000',
      );
      expect(indianCommas.recapDraft, 'As discussed:\nTotal: ₹1,20,000');
    });

    test('accepts resolved dates and times, rejects wrong or negated dates and bare date numbers as prices', () {
      final out = check(
        turns: const [
          'Aaj nahi, shukravar tak advance 10000 bhej dena aur parso sample.',
          'Delivery kal shaam saadhe 5 baje.',
        ],
        rewrite: 'Not today, send 10000 advance by Friday and sample day after tomorrow. Delivery tomorrow 5:30 pm.',
        recap: 'As discussed:\n'
            'Delivery: Dec 17 at 5:30 pm\n'
            'Payment: ₹10,000 advance by 18/12/2026\n'
            'Sample on 2026-12-18\n'
            'Wrong day: Dec 16\n'
            'Wrong month: Jan 17\n'
            'Rate: ₹17 per sq ft',
      );
      // Wed Dec 16 -> kal = Dec 17, parso = Dec 18, shukravar = Dec 18.
      // "Aaj nahi" keeps Dec 16 out; Jan 17 fails month; ₹17 is not a date.
      expect(
        out.recapDraft,
        'As discussed:\n'
        'Delivery: Dec 17 at 5:30 pm\n'
        'Payment: ₹10,000 advance by 18/12/2026\n'
        'Sample on 2026-12-18',
      );

      // Two relative dates in one clause resolved via verified date entities.
      final twoInClause = check(
        turns: const ['Kal advance somvar ko delivery.'],
        rewrite: 'Tomorrow advance Monday delivery.',
        entities: const [
          {'passage_id': 0, 'turn_idx': 0, 'kind': 'date', 'raw_text': 'kal', 'value_num': null, 'unit': null, 'value_date': null},
          {'passage_id': 0, 'turn_idx': 0, 'kind': 'date', 'raw_text': 'somvar', 'value_num': null, 'unit': null, 'value_date': null},
        ],
        recap: 'As discussed:\nPayment: Dec 17\nDelivery: Dec 21',
      );
      expect(twoInClause.recapDraft, 'As discussed:\nPayment: Dec 17\nDelivery: Dec 21');

      // Explicit month-day without year allows the resolved call year.
      final explicitWithYear = check(
        turns: const ['Delivery 20 December tak hogi.'],
        rewrite: 'Delivery by 20 December.',
        recap: 'As discussed:\nDelivery: 20 Dec 2026',
      );
      expect(explicitWithYear.recapDraft, 'As discussed:\nDelivery: 20 Dec 2026');

      final time = check(
        turns: const ['कल साढ़े दस बजे माल भेज दूंगा।'],
        rewrite: 'I will send the goods at 10:30 tomorrow.',
        recap: 'As discussed:\nDelivery: 10:30 am\nPickup: 11:30 am',
      );
      expect(time.recapDraft, 'As discussed:\nDelivery: 10:30 am');
    });

    test('no detail line left means no recap, and a dropped first line keeps the header', () {
      final none = check(
        turns: const ['20 box ka barah hazaar hoga.'],
        rewrite: '20 boxes cost 12000.',
        recap: 'As discussed:\nRate: ₹999 per sq ft\nTotal: ₹99,999',
      );
      expect(none.recapDraft, isNull);

      final bareHeader = check(
        turns: const ['20 box ka barah hazaar hoga.'],
        rewrite: '20 boxes cost 12000.',
        recap: 'As discussed:   ',
      );
      expect(bareHeader.recapDraft, isNull);

      final firstLineDropped = check(
        turns: const ['20 box ka barah hazaar hoga.'],
        rewrite: '20 boxes cost 12000.',
        recap: 'As discussed: 25 boxes\nTotal: ₹12,000',
      );
      expect(firstLineDropped.recapDraft, 'As discussed:\nTotal: ₹12,000');

      final blank = check(
        turns: const ['Hello.'],
        rewrite: 'Hello.',
        recap: '   \n  ',
      );
      expect(blank.recapDraft, isNull);

      final inlineHeaderKept = check(
        turns: const ['Floor tiles order.'],
        rewrite: 'Floor tiles order.',
        recap: 'As discussed: floor tiles order\nRate: ₹999',
      );
      expect(inlineHeaderKept.recapDraft, 'As discussed: floor tiles order');
    });

    test('old one-line recaps still work when backed, and drop to null when wrong', () {
      final ok = validateDigest(jsonEncode(standardDigest()), _input());
      expect(ok.recapDraft, 'As discussed: 20 boxes, ₹12,000 total.');

      final bad = validateDigest(
        jsonEncode({...standardDigest(), 'recap_draft': 'As discussed: 25 boxes, ₹12,000 total.'}),
        _input(),
      );
      expect(bad.recapDraft, isNull);

      final noNumbers = check(
        turns: const ['Will send the brochure tomorrow.'],
        rewrite: 'Will send the brochure tomorrow.',
        recap: 'As discussed: will do the inspection and share the brochure.',
      );
      expect(noNumbers.recapDraft, 'As discussed: will do the inspection and share the brochure.');
    });

    test('handles English/Hindi word collisions without dropping valid lines or inventing 60 from saath', () {
      final out = check(
        turns: const ['Raju ke saath paint tin bhej dena.'],
        rewrite: 'Send the paint tin with Raju.',
        recap: 'As discussed:\nItem: paint tin\nRate: ₹60\nWill do a one-time check',
      );
      expect(out.recapDraft, 'As discussed:\nItem: paint tin\nWill do a one-time check');
    });

    test('unknown speakers keep a valid side-neutral multi-line recap', () {
      final out = check(
        turns: const ['Floor tiles 68 per sq ft, 500 sq ft.'],
        rewrite: 'Floor tiles 68 per sq ft, 500 sq ft.',
        userSpeakerId: 'unknown',
        speakerConfidence: 0.4,
        recap: 'As discussed:\nItem: floor tiles\nRate: ₹68 per sq ft\nQuantity: 500 sq ft',
      );
      expect(out.userSpeakerId, 'unknown');
      expect(out.recapDraft, 'As discussed:\nItem: floor tiles\nRate: ₹68 per sq ft\nQuantity: 500 sq ft');
    });

    test('an amount in another currency is never stored or shown as rupees', () async {
      for (final (raw, second) in [
        (r'$500', '500 dollars'),
        ('500', 'Dollar 500'),
        ('500', '500 US dollars'),
        ('500', '500 डॉलर'),
        ('paanch sau', 'paanch sau dollar'),
      ]) {
        final h = Harness();
        final id = await h.ingest(
          contact: rameshContact,
          turns: [
            const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: r'Can we close the deal for $500?'),
            SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: 'Yes, $second by Friday.'),
          ],
          digests: [
            standardDigest(
              rewrite: r'The User asks about $500. The Other party will send 500 dollars by Friday.',
              entities: [
                {'passage_id': 0, 'turn_idx': raw.startsWith(r'$') ? 0 : 1, 'kind': 'amount', 'raw_text': raw, 'value_num': 50000, 'unit': 'paise', 'value_date': null},
              ],
              promises: [
                {'owed_by': 'other', 'what': 'Send the money', 'amount_paise': 50000, 'due_date': null, 'due_phrase': 'Friday', 'turn_idx': 1, 'confidence': 0.9},
              ],
            ),
          ],
        );
        final d = h.store.calls.detail(id)!;
        final amount = d.entities.singleWhere((e) => e.kind == EntityKind.amount);
        expect((amount.rawText, amount.unit, amount.valueNum), (raw, otherCurrencyUnit, null), reason: second);
        expect(d.promises.single.amountPaise, isNull, reason: second);
        expect(briefForNumber(h.m, ramesh, contact: rameshContact).lastAmountLine, isNull, reason: second);
      }
    });

    test('a rupee amount next to one in dollars is kept', () async {
      final h = Harness();
      final id = await h.ingest(
        contact: rameshContact,
        turns: const [
          SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: r'The license is $100, right?'),
          SttTurn(speakerId: '1', startMs: 3600, endMs: 6000, text: 'Haan, aur 8000 rupaye fitting ke Friday tak bhej dunga.'),
        ],
        digests: [
          standardDigest(
            rewrite: r'The license is $100. The Other party will send 8000 rupees for the fitting by Friday.',
            entities: [
              {'passage_id': 0, 'turn_idx': 1, 'kind': 'amount', 'raw_text': '8000 rupaye', 'value_num': 800000, 'unit': 'paise', 'value_date': null},
            ],
            promises: [
              {'owed_by': 'other', 'what': 'Send the money', 'amount_paise': 8000, 'due_date': null, 'due_phrase': 'Friday', 'turn_idx': 1, 'confidence': 0.9},
            ],
          ),
        ],
      );
      expect(h.store.calls.detail(id)!.promises.single.amountPaise, 800000);
      expect(briefForNumber(h.m, ramesh, contact: rameshContact).lastAmountLine, '₹8,000 on 6 Dec');
    });
  });

  group('rewrite number formats', () {
    DigestInput singleTurn(String text) => DigestInput(
          callStartMs: 1765000000000,
          direction: CallDirection.outgoing,
          turns: [DigestTurn(idx: 0, speakerId: '0', startMs: 0, endMs: 4000, text: text)],
          chunks: const [Chunk(idx: 0, turnFrom: 0, turnTo: 0, startMs: 0, endMs: 4000)],
        );

    Map<String, dynamic> rewriteDigest(String rewrite) => {
          'user_speaker_id': '0',
          'speaker_confidence': 0.9,
          'summary_en': const ['Line one.', 'Line two.', 'Line three.'],
          'passages': [
            {'id': 0, 'rewrite_en': rewrite, 'keywords_en': const ['call']},
          ],
          'entities': const [],
          'promises': const [],
          'other_party': {'name_said': null, 'role': null, 'org': null, 'evidence_turn_idx': null, 'confidence': 0},
          'recap_draft': null,
          'scam_signals': const [],
        };

    test('accepts phone spacing, clock time forms, and comma-separated spoken ranges', () {
      for (final (orig, rewrite) in [
        ('mera number 98765 43210 hai', 'The number is 9876543210.'),
        ('mera number 9876543210 hai', 'The number is 98765 43210.'),
        ('mera number 98765-43210 hai', 'The number is 9876543210.'),
        ('10:00 baje milte hain', 'We will meet at 10 am.'),
        ('09:00 baje aana', 'Come at 9 am.'),
        ('5.30 baje call karna', 'Call at 5:30.'),
        ('5:30 baje call karna', 'Call at 5.30.'),
        ('2,3 din mein bhej dunga', 'I will send it in 2 to 3 days.'),
        ('1,25,000 rupaye baki hain', '125000 rupees are due.'),
        ('mera number 98765,43210 hai', 'The number is 9876543210.'),
        ('9876543210 par 2 baje call karna', 'Call 98765 43210 at 2.'),
        ('1:30 ghanta lagega', 'It takes 1 hour 30 minutes.'),
        ('5 baje 30 minute par', 'At 5:30.'),
      ]) {
        expect(() => validateDigest(jsonEncode(rewriteDigest(rewrite)), singleTurn(orig)), returnsNormally,
            reason: '$orig -> $rewrite');
      }
    });

    test('still rejects wrong digits, dropped minutes, and merged spoken ranges', () {
      for (final (orig, rewrite) in [
        ('mera number 98765 43210 hai', 'The number is 9876543211.'),
        ('mera number 98765 43210 hai', 'The number is 98765.'),
        ('10:00 baje milte hain', 'We will meet at 10:15 am.'),
        ('10:30 baje milte hain', 'We will meet at 10 am.'),
        ('10:30 se 11:45', 'From 10:45 to 11:30.'),
        ('5000 3000 dono', 'Both 50003000.'),
        ('5.30 baje call karna', 'Call at 5 pm.'),
        ('2,3 din mein bhej dunga', 'I will send it in 23 days.'),
        ('100-200 box chahiye', 'Need 100200 boxes.'),
      ]) {
        expect(() => validateDigest(jsonEncode(rewriteDigest(rewrite)), singleTurn(orig)), throwsA(isA<DigestInvalid>()),
            reason: '$orig -> $rewrite');
      }
    });
  });

  group('reprocessing same-worded Promises', () {
    test('keeps an open Promise when another one with the same words was settled', () async {
      for (final settleFirst in [true, false]) {
        final h = Harness();
        final turns = const [
          SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Paanch hazaar advance dunga'),
          SttTurn(speakerId: '1', startMs: 3500, endMs: 6000, text: 'Theek hai'),
          SttTurn(speakerId: '0', startMs: 6500, endMs: 9000, text: 'Aur teen hazaar advance baad mein dunga'),
        ];
        Map<String, dynamic> digest({int t1 = 0, int t2 = 2}) => standardDigest(
              rewrite: 'User will pay 5000 advance and 3000 advance later.',
              entities: [
                {'passage_id': 0, 'turn_idx': t1, 'kind': 'amount', 'raw_text': '5000', 'value_num': 500000, 'unit': 'paise', 'value_date': null},
                {'passage_id': 0, 'turn_idx': t2, 'kind': 'amount', 'raw_text': '3000', 'value_num': 300000, 'unit': 'paise', 'value_date': null},
              ],
              promises: [
                {'owed_by': 'user', 'what': 'Pay the advance', 'amount_paise': 500000, 'due_date': null, 'due_phrase': null, 'turn_idx': t1, 'confidence': 0.9},
                {'owed_by': 'user', 'what': 'Pay the advance', 'amount_paise': 300000, 'due_date': null, 'due_phrase': null, 'turn_idx': t2, 'confidence': 0.9},
              ],
            );
        final id = await h.ingest(turns: turns, digests: [digest()]);
        final before = h.store.promises.forCall(id);
        expect(before, hasLength(2));
        final firstP = before.singleWhere((p) => p.amountPaise == 500000);
        final secondP = before.singleWhere((p) => p.amountPaise == 300000);
        h.store.promises.markDone(settleFirst ? firstP.id : secondP.id);

        // Reprocess the call: the settled Promise stays done, the open one stays open.
        h.llm.enqueueJson(digest());
        h.pipeline.reprocess(id, quiet: true);
        await h.runUntilIdle();
        final after = h.store.promises.forCall(id);
        expect(after, hasLength(2), reason: 'settleFirst=$settleFirst');
        final a1 = after.singleWhere((p) => p.amountPaise == 500000);
        final a2 = after.singleWhere((p) => p.amountPaise == 300000);
        expect(a1.status, settleFirst ? 'done' : 'open', reason: 'settleFirst=$settleFirst');
        expect(a2.status, settleFirst ? 'open' : 'done', reason: 'settleFirst=$settleFirst');
        expect(a1.turnIdx, 0);
        expect(a2.turnIdx, 2);
      }
    });

    test('a settled one never takes the place of an open one the digest moved to another turn', () async {
      Map<String, dynamic> pay(int turn, int? paise) => {
            'owed_by': 'user', 'what': 'Pay the advance', 'amount_paise': paise, 'due_date': null, 'due_phrase': null, //
            'turn_idx': turn, 'confidence': 0.9,
          };
      const turns = [
        SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: '5000 advance dunga'),
        SttTurn(speakerId: '1', startMs: 3500, endMs: 6000, text: 'Theek hai'),
        SttTurn(speakerId: '0', startMs: 6500, endMs: 9000, text: '3000 advance baad mein'),
        SttTurn(speakerId: '0', startMs: 9500, endMs: 12000, text: 'Haan 3000, 5000 dono'),
      ];
      Map<String, dynamic> digest(List<Map<String, dynamic>> said) =>
          standardDigest(rewrite: '5000 advance, 3000 later, 3000 and 5000.', entities: const [], promises: said);
      for (final settle in ['done', 'cancelled', 'confirmed']) {
        final h = Harness();
        final id = await h.ingest(turns: turns, digests: [digest([pay(0, 500000), pay(2, 300000)])]);
        final five = h.store.promises.forCall(id).singleWhere((p) => p.amountPaise == 500000);
        switch (settle) {
          case 'done':
            h.store.promises.markDone(five.id);
          case 'cancelled':
            h.store.promises.cancel(five.id);
          case 'confirmed':
            h.store.promises.confirm(five.id);
        }
        final status = settle == 'confirmed' ? 'open' : settle;
        for (final said in [
          [pay(3, 300000)],
          [pay(0, 500000), pay(3, 300000)],
          [pay(3, 500000), pay(2, 300000)],
          [pay(2, 300000), pay(3, 500000)],
        ]) {
          h.llm.enqueueJson(digest(said));
          h.pipeline.reprocess(id, quiet: true);
          await h.runUntilIdle();
          final after = h.store.promises.forCall(id);
          final why = '$settle ${[for (final s in said) (s['turn_idx'], s['amount_paise'])]}';
          expect([for (final p in after) (p.amountPaise, p.status)], unorderedEquals([(500000, status), (300000, 'open')]), reason: why);
          expect(h.store.promises.byId(five.id)?.amountPaise, 500000, reason: why);
          expect(h.store.promises.byId(five.id)?.userConfirmed, isTrue, reason: why);
        }
      }
      // Without its amount this time, the settled one is still the same Promise.
      final h = Harness();
      final one = await h.ingest(turns: turns, digests: [digest([pay(0, 500000)])]);
      h.store.promises.markDone(h.store.promises.forCall(one).single.id);
      h.llm.enqueueJson(digest([pay(3, null)]));
      h.pipeline.reprocess(one, quiet: true);
      await h.runUntilIdle();
      expect(h.store.promises.forCall(one).single.status, 'done');
    });
  });

  group('a Promise the User settled, said on another call that is read late', () {
    final promise = [
      {
        'owed_by': 'user', 'what': 'Send the quote', 'amount_paise': null, 'due_date': null, 'due_phrase': null, //
        'turn_idx': 0, 'confidence': 0.9,
      },
    ];

    test('does not come back as open, and one said after that is new', () async {
      for (final settle in <void Function(Harness, int)>[
        (h, id) => h.store.promises.markDone(id),
        (h, id) => h.store.promises.cancel(id),
      ]) {
        final h = Harness();
        final a = await h.ingest(digests: [standardDigest(promises: promise)]);
        // Call B says it again, but its summary fails.
        h.clock.now = h.now + 600000;
        h.llm.enqueueError(ApiError(400, 'bad request', retryable: false));
        final b = await h.ingest(digests: const []);
        expect(h.call(b).ingestState, IngestState.failed);

        h.clock.now = h.now + 600000;
        settle(h, h.store.promises.forCall(a).single.id);
        h.clock.now = h.now + 600000;
        h.llm.enqueueJson(standardDigest(promises: promise));
        expect(h.pipeline.retryFailed(b), isTrue);
        await h.runUntilIdle();
        expect(h.call(b).ingestState, IngestState.indexed);
        expect(h.store.promises.forCall(b), isEmpty);
        expect(h.store.promises.openLists().youOwe, isEmpty);

        // Said on a call after the tick: a new Promise.
        h.clock.now = h.now + 600000;
        final c = await h.ingest(digests: [standardDigest(promises: promise)]);
        expect(h.store.promises.forCall(c).single.status, 'open');
      }
    });

    test('another amount is another Promise, and Undo leaves the first one standing', () async {
      final h = Harness();
      final a = await h.ingest(digests: [standardDigest(promises: promise)]);
      final started = h.now;
      h.clock.now = h.now + 600000;
      final done = h.store.promises.forCall(a).single.id;
      h.store.promises.markDone(done);
      // A call from before the tick, read now.
      final b = h.store.calls.insertCall(
        personId: h.call(a).personId, sourceKey: 'b', e164: ramesh, direction: CallDirection.incoming, //
        startedAtMs: started + 1000, endedAtMs: started + 61000, durationS: 60,
      );
      h.llm.enqueueJson(standardDigest(promises: [{...promise.single, 'what': 'Send the samples'}]));
      await h.pipeline.processTranscript(b, standardTurns);
      await h.runUntilIdle();
      expect(h.store.promises.forCall(b).single.what, 'Send the samples');
      h.m.db.execute("UPDATE promise SET status = 'open' WHERE id = ?", [done]);
      h.llm.enqueueJson(standardDigest(promises: promise));
      h.pipeline.reprocess(b, quiet: true);
      await h.runUntilIdle();
      expect(h.store.promises.openLists().youOwe.map((p) => p.id), [done]);
      // The time goes with the Call.
      await h.lifecycle.deletePerson(h.call(a).personId);
      expect(h.m.getMeta(promisesSettledKey(a)), isNull);
    });
  });
}
