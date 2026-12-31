// The English transcript: an on-demand model step that turns each spoken
// turn into an English line. Numbers must hold, a failed line keeps the
// original words, Private people and Sample Calls are never sent, and a
// Call is translated at most once.
import 'dart:collection';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// A scripted model: each request takes the next answer (a String body or
/// an exception to throw) and is recorded.
class _Llm implements LlmClient {
  final Queue<Object> answers = Queue();
  final List<List<Map<String, dynamic>>> requests = [];

  void answer(Map<int, String> lines) => answers.add(jsonEncode({
    'turns': [
      for (final e in lines.entries) {'idx': e.key, 'en': e.value},
    ],
  }));

  @override
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  }) async {
    requests.add([...messages]);
    if (answers.isEmpty) throw StateError('no answer queued');
    final next = answers.removeFirst();
    if (next is Exception) throw next;
    final content = next as String;
    return ChatResult(message: {'role': 'assistant', 'content': content}, toolCalls: const [], content: content);
  }

  /// The turns sent in request [i].
  List<int> sentIdx(int i) => [
    for (final t in (jsonDecode(requests[i].last['content'] as String) as Map)['turns'] as List) (t as Map)['idx'] as int,
  ];
}

/// The standard call in English, one line per turn.
const _english = {
  0: 'Ramesh, tell me the rate for 20 boxes of tiles.',
  1: '20 boxes will be 12,000.',
  2: "Okay, I'll send 5000 advance by Friday.",
  3: "I'll send the quote by tomorrow.",
};

DigestTurn _t(int idx, String text) => DigestTurn(idx: idx, speakerId: '0', startMs: idx * 1000, endMs: idx * 1000 + 900, text: text);

void main() {
  group('the number check', () {
    test('a number said in Hindi words may be written in digits', () {
      expect(englishLineHolds('budget dedh lakh hai', 'The budget is 1.5 lakh'), isTrue);
      expect(englishLineHolds('बजट डेढ़ लाख है', 'The budget is 1.5 lakh'), isTrue);
      expect(englishLineHolds('20 box ka barah hazaar hoga', '20 boxes will be 12,000.'), isTrue);
      expect(englishLineHolds('mujhe paanch hazaar do', 'Give me 5,000'), isTrue);
      expect(englishLineHolds('मुझे पांच हजार दो', 'Give me 5,000'), isTrue);
      expect(englishLineHolds('₹12,000 bhej do', 'Send 12000'), isTrue);
    });

    test('a time said in words may be written as a clock time', () {
      expect(englishLineHolds('कल साढ़े दस बजे मिलते हैं', "Let's meet at 10:30 tomorrow"), isTrue);
      expect(englishLineHolds('kal saadhe 10 baje milte hain', "Let's meet at 10:30 tomorrow"), isTrue);
      expect(englishLineHolds('sava das baje aana', 'Come at 10:15 am.'), isTrue);
      expect(englishLineHolds('पौने 10 बजे आना', 'Come at 9:45'), isTrue);
      expect(englishLineHolds('dedh baje aana', 'Come at 1:30 pm'), isTrue);
      expect(englishLineHolds('सात बजे आऊंगा', "I'll come at 7"), isTrue);
      expect(englishLineHolds('saat baje aaunga', "I'll come at 7:00"), isTrue);
      expect(englishLineHolds('10:30 baje aana', 'Come at 10:30'), isTrue);
    });

    test('another clock time than the one said fails', () {
      expect(englishLineHolds('कल साढ़े दस बजे मिलते हैं', "Let's meet at 10:15 tomorrow"), isFalse);
      expect(englishLineHolds('saadhe das baje aana', 'Come at 11:30'), isFalse);
      expect(englishLineHolds('saat baje aaunga', "I'll come at 7:30"), isFalse);
      expect(englishLineHolds('paune 10 baje aana', 'Come soon'), isFalse);
      expect(englishLineHolds('paune 5 lakh lagenge', 'It will cost 4,75,000'), isTrue);
    });

    test('a number nobody said fails', () {
      expect(englishLineHolds('budget dedh lakh hai', 'The budget is 2 lakh'), isFalse);
      expect(englishLineHolds('kal aa jaiye', 'Come tomorrow at 5'), isFalse);
    });

    test('a number written in digits must stay', () {
      expect(englishLineHolds('20 box chahiye', 'I need boxes'), isFalse);
      expect(englishLineHolds('main 5000 advance bhejta hoon', "I'll send the advance"), isFalse);
    });

    test('a number inside another one is not that number', () {
      expect(englishLineHolds('5 box, 15 rupaye each', '15 rupees each'), isFalse);
      expect(englishLineHolds('2 din mein 20 box bhejo', 'Send 20 boxes soon'), isFalse);
      expect(englishLineHolds('5 lakh lagenge, 15 box', '15 boxes'), isFalse);
      expect(englishLineHolds('2 din mein 20 hazaar bhejo', 'Send 20,000 soon'), isFalse);
      expect(englishLineHolds('500 rupaye, 25 hazaar advance', '25,000 advance'), isFalse);
      expect(englishLineHolds('5 box, 1.5 lakh', '1.5 lakh'), isFalse);
      expect(englishLineHolds('5 box, 15 rupaye each', '5 boxes, 15 rupees each'), isTrue);
      expect(englishLineHolds('5 box, 15 rupaye each', '15 rupees each for 5 boxes'), isTrue);
      expect(englishLineHolds('2 din mein 20 hazaar bhejo', 'Send 20,000 in 2 days'), isTrue);
      expect(englishLineHolds('500 rupaye, 25 hazaar advance', '25,000 advance, 500 rupees'), isTrue);
      expect(englishLineHolds('200 box, 12 hazaar rupaye', '12,000 rupees for 200 boxes'), isTrue);
      expect(englishLineHolds('5-15 box', '5 to 15 boxes'), isTrue);
    });

    test('digits said with a multiplier may be written out', () {
      expect(englishLineHolds('20 hazaar bhej do', 'Send 20,000'), isTrue);
      expect(englishLineHolds('5 lakh 20 hazaar lagega', 'It will cost 5,20,000'), isTrue);
      expect(englishLineHolds('teen sau 50 rupaye', '350 rupees'), isTrue);
      expect(englishLineHolds('२० हज़ार भेज दो', 'Send 20 thousand'), isTrue);
      expect(englishLineHolds('3 तारखेला 15 हजार रुपये पाठवतो', 'I will send 15,000 rupees on the 3rd'), isTrue);
      expect(englishLineHolds('10 box-க்கு 2500 ரூபாய், 2 நாள்ல delivery', '2,500 rupees for 10 boxes, delivery in 2 days'), isTrue);
      expect(englishLineHolds('1.5 lakh', '1.50 lakh'), isTrue);
    });

    test('a number said twice may be written once', () {
      expect(englishLineHolds('20, haan 20 box chahiye', 'Yes, I need 20 boxes'), isTrue);
    });

    test('a line far longer than what was said fails', () {
      expect(englishLineHolds('haan', 'Yes. ${'And then a long story nobody told. ' * 5}'), isFalse);
    });
  });

  group('validateTranslation', () {
    final turns = [
      _t(0, 'हम्म हम्म okay ठीक है done तेरी माँ को यहाँ वहाँ से collect कर लेना।'),
      _t(1, 'budget dedh lakh hai'),
      _t(2, 'Okay, see you tomorrow'),
    ];

    test('every turn gets a line; one that fails the check keeps its original words', () {
      final out = validateTranslation(
        jsonEncode({
          'turns': [
            {'idx': 0, 'en': 'Hmm, okay, fine, done. Collect your mother from here and there.'},
            {'idx': 1, 'en': 'The budget is 2 lakh'},
            {'idx': 2, 'en': 'Okay, see you tomorrow'},
          ],
        }),
        turns,
      );
      expect(out[0], 'Hmm, okay, fine, done. Collect your mother from here and there.');
      expect(out[1], 'budget dedh lakh hai', reason: '2 lakh was never said');
      expect(out[2], 'Okay, see you tomorrow');
    });

    test('a turn the model left out keeps its original words; unknown idx are ignored', () {
      final out = validateTranslation(
        jsonEncode({
          'turns': [
            {'idx': 1, 'en': 'The budget is 1.5 lakh'},
            {'idx': 9, 'en': 'Invented'},
          ],
        }),
        turns,
      );
      expect(out.keys, [0, 1, 2]);
      expect(out[0], turns[0].text);
      expect(out[1], 'The budget is 1.5 lakh');
    });

    test('not the contract throws', () {
      expect(() => validateTranslation('not json', turns), throwsA(isA<TranslateInvalid>()));
      expect(() => validateTranslation('{"lines": []}', turns), throwsA(isA<TranslateInvalid>()));
      expect(() => validateTranslation('{"turns": []}', turns), throwsA(isA<TranslateInvalid>()));
    });
  });

  test('long calls are split into small requests', () {
    final many = [for (var i = 0; i < 95; i++) _t(i, 'haan theek hai')];
    expect(chunkForTranslation(many).map((c) => c.length), [40, 40, 15]);
    final long = [for (var i = 0; i < 6; i++) _t(i, 'x' * 1000)];
    expect(chunkForTranslation(long).map((c) => c.length), [2, 2, 2]);
    expect(chunkForTranslation(const []), isEmpty);
  });

  group('TranscriptTranslator', () {
    late Harness h;
    late _Llm llm;
    late TranscriptTranslator tr;
    setUp(() {
      h = Harness();
      llm = _Llm();
      tr = TranscriptTranslator(store: h.store, llm: llm, connectivity: h.connectivity, log: h.log);
    });

    test('translates once and keeps it: opening again sends nothing', () async {
      final id = await h.ingest();
      llm.answer(_english);
      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
      expect(llm.requests, hasLength(1));
      expect(h.store.turnsEn.forCall(id), _english);
      expect(
        h.m.db.select('SELECT DISTINCT proc_version FROM turn_en').single['proc_version'],
        startsWith('translate:v$translatePromptVersion@'),
      );

      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
      expect(llm.requests, hasLength(1), reason: 'never paid for twice');
    });

    test('two opens at once share one request', () async {
      final id = await h.ingest();
      llm.answer(_english);
      final both = await Future.wait([tr.ensureEnglish(id), tr.ensureEnglish(id)]);
      expect(both, [EnglishStatus.ready, EnglishStatus.ready]);
      expect(llm.requests, hasLength(1));
    });

    test('a line with a wrong number is stored as the original words', () async {
      final id = await h.ingest();
      llm.answer({..._english, 1: '20 boxes will be 15,000.'});
      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
      expect(h.store.turnsEn.forCall(id)[1], '20 box ka barah hazaar hoga');
    });

    test('bad JSON gets one retry, then gives up quietly with nothing stored', () async {
      final id = await h.ingest();
      llm.answers
        ..add('not json')
        ..add('{"nope": 1}');
      expect(await tr.ensureEnglish(id), EnglishStatus.failed);
      expect(llm.requests, hasLength(2));
      expect(h.store.turnsEn.forCall(id), isEmpty);

      // Try again works.
      llm.answer(_english);
      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
    });

    test('a bad first answer then a good one is stored', () async {
      final id = await h.ingest();
      llm.answers.add('not json');
      llm.answer(_english);
      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
      expect(llm.requests, hasLength(2));
      expect(h.store.turnsEn.forCall(id), _english);
    });

    test('a network error fails without storing or logging any words', () async {
      final id = await h.ingest();
      llm.answers.add(ApiError(503, 'down'));
      expect(await tr.ensureEnglish(id), EnglishStatus.failed);
      expect(h.store.turnsEn.forCall(id), isEmpty);
      final logged = h.log.lines.join('\n');
      for (final t in standardTurns) {
        expect(logged.contains(t.text), isFalse);
      }
    });

    test('offline sends nothing', () async {
      final id = await h.ingest();
      h.connectivity.online = false;
      expect(await tr.ensureEnglish(id), EnglishStatus.offline);
      expect(llm.requests, isEmpty);
    });

    test('a Private person is never sent', () async {
      final id = await h.ingest();
      h.gate.addNumbers([ramesh]);
      expect(tr.eligible(id), isFalse);
      expect(await tr.ensureEnglish(id), EnglishStatus.notEligible);
      expect(llm.requests, isEmpty);
    });

    test('a Sample Call, a missed Call and a Call without turns are never sent', () async {
      final sample = await h.ingest();
      h.m.db.execute('UPDATE call SET is_sample = 1 WHERE id = ?', [sample]);
      expect(await tr.ensureEnglish(sample), EnglishStatus.notEligible);

      final noTurns = await h.ingest(e164: raju);
      h.m.db.execute('DELETE FROM turn WHERE call_id = ?', [noTurns]);
      expect(await tr.ensureEnglish(noTurns), EnglishStatus.notEligible);

      final missed = await h.ingest(e164: '+919800000077');
      h.m.db.execute("UPDATE call SET direction = 'missed' WHERE id = ?", [missed]);
      expect(await tr.ensureEnglish(missed), EnglishStatus.notEligible);

      expect(await tr.ensureEnglish(424242), EnglishStatus.notEligible);
      expect(llm.requests, isEmpty);
    });

    test('a long call is sent in chunks; only the missing turns go again after a failure', () async {
      final turns = [
        for (var i = 0; i < 50; i++) SttTurn(speakerId: '${i % 2}', startMs: i * 2000, endMs: i * 2000 + 1500, text: 'haan theek hai $i'),
      ];
      final id = await h.ingest(turns: turns);
      llm.answer({for (var i = 0; i < 40; i++) i: 'Yes, okay $i'});
      llm.answers
        ..add('bad')
        ..add('bad');
      expect(await tr.ensureEnglish(id), EnglishStatus.failed);
      expect(llm.sentIdx(0), hasLength(40));
      expect(h.store.turnsEn.forCall(id), hasLength(40));

      llm.answer({for (var i = 40; i < 50; i++) i: 'Yes, okay $i'});
      expect(await tr.ensureEnglish(id), EnglishStatus.ready);
      expect(llm.sentIdx(3), [for (var i = 40; i < 50; i++) i]);
      expect(h.store.turnsEn.forCall(id), hasLength(50));
    });

    test('erasing a Person or marking them Private removes their English lines', () async {
      final a = await h.ingest();
      final b = await h.ingest(e164: raju);
      llm
        ..answer(_english)
        ..answer(_english);
      await tr.ensureEnglish(a);
      await tr.ensureEnglish(b);
      expect(h.m.db.select('SELECT 1 FROM turn_en'), hasLength(8));

      await h.lifecycle.deletePerson(h.call(a).personId);
      expect(h.store.turnsEn.forCall(a), isEmpty);
      await h.lifecycle.markPrivate(h.call(b).personId);
      expect(h.m.db.select('SELECT 1 FROM turn_en'), isEmpty);
    });

    test('a fresh transcription drops the old English lines', () async {
      final id = await h.ingest();
      llm.answer(_english);
      await tr.ensureEnglish(id);
      expect(h.pipeline.committer.storeTurns(id, h.call(id).ingestRev, standardTurns.take(2).toList()), isTrue);
      expect(h.store.turnsEn.forCall(id), isEmpty);
    });

    test('marked Private while the model answered: nothing is kept', () async {
      final id = await h.ingest();
      final slow = _HookLlm(() => h.gate.addNumbers([ramesh]), jsonEncode({
        'turns': [
          for (final e in _english.entries) {'idx': e.key, 'en': e.value},
        ],
      }));
      final t2 = TranscriptTranslator(store: h.store, llm: slow);
      expect(await t2.ensureEnglish(id), EnglishStatus.notEligible);
      expect(h.store.turnsEn.forCall(id), isEmpty);
    });
  });

  test('migration: a v7 Memory upgrades with turn_en; deleting a Call or its turns removes the lines', () {
    final raw = sqlite3.openInMemory();
    raw.execute('PRAGMA foreign_keys = ON');
    for (var v = 0; v < 7; v++) {
      for (final stmt in migrations[v]) {
        raw.execute(stmt);
      }
      raw.execute('PRAGMA user_version = ${v + 1}');
    }
    raw.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Priya', 0)");
    for (final id in [1, 2]) {
      raw.execute(
        "INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (?, 1, 'k$id', '+919800000002', 'in', 1000)",
        [id],
      );
      raw.execute("INSERT INTO turn(call_id, idx, t_start_ms, t_end_ms, text_original) VALUES (?, 0, 0, 900, 'haan')", [id]);
    }
    expect(raw.select("SELECT 1 FROM sqlite_master WHERE name = 'turn_en'"), isEmpty);
    // The same steps MemoryDatabase.migrate runs for v8.
    for (final stmt in migrations[7]) {
      raw.execute(stmt);
    }
    for (final id in [1, 2]) {
      raw.execute("INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) VALUES (?, 0, 'Yes', 'translate:v1@x', 1)", [id]);
    }
    // A line for a turn that does not exist is refused.
    expect(
      () => raw.execute("INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) VALUES (1, 5, 'x', 'v', 1)"),
      throwsA(isA<SqliteException>()),
    );
    raw.execute('DELETE FROM call WHERE id = 1');
    raw.execute('DELETE FROM turn WHERE call_id = 2');
    expect(raw.select('SELECT 1 FROM turn_en'), isEmpty);
    raw.close();
    expect(latestSchemaVersion, greaterThanOrEqualTo(8));
  });
}

/// Runs [during] while the request is out, then answers [content].
class _HookLlm implements LlmClient {
  _HookLlm(this.during, this.content);
  final void Function() during;
  final String content;

  @override
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  }) async {
    during();
    return ChatResult(message: {'role': 'assistant', 'content': content}, toolCalls: const [], content: content);
  }
}
