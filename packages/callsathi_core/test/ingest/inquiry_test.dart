// The inquiry brief: a small model step after the digest for an Unsaved
// person's first calls. Every field must point to a turn that backs it.
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// The Harness with inquiry briefs turned on, as the app runs it.
class InquiryHarness extends Harness {
  AfterCallPipeline? _withInquiries;

  @override
  AfterCallPipeline get pipeline => _withInquiries ??= AfterCallPipeline(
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
    inquiryBriefs: true,
  );
}

/// A new client asks about the User's interiors work. Speaker "0" is the User.
final inquiryTurns = [
  const SttTurn(speakerId: '1', startMs: 0, endMs: 4000, text: 'Hello, main Priya bol rahi hoon, Sharma Interiors se. Instagram pe aapka kaam dekha.'),
  const SttTurn(speakerId: '0', startMs: 4500, endMs: 5500, text: 'Ji bataiye'),
  const SttTurn(speakerId: '1', startMs: 6000, endMs: 11000, text: 'Mujhe 2BHK ka interior karwana hai, budget dedh lakh hai, Diwali se pehle chahiye'),
  const SttTurn(speakerId: '0', startMs: 11500, endMs: 14000, text: 'Theek hai, main kal site visit karta hoon'),
  const SttTurn(speakerId: '1', startMs: 14500, endMs: 16000, text: 'Haan kal aa jaiye'),
];

/// A valid digest for [turns], whatever Passages the chunker makes.
Map<String, dynamic> digestFor(List<SttTurn> turns) {
  final chunks = chunkTurns([
    for (final (i, t) in turns.indexed)
      ChunkTurn(idx: i, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId),
  ]);
  return {
    ...standardDigest(promises: const [], entities: const []),
    'passages': [
      for (final c in chunks)
        {
          'id': c.idx,
          'rewrite_en': [for (var i = c.turnFrom; i <= c.turnTo; i++) turns[i].text].join(' '),
          'keywords_en': ['interior'],
        },
    ],
    'recap_draft': null,
    'other_party': {'name_said': null, 'role': null, 'org': null, 'evidence_turn_idx': null, 'confidence': 0.1},
  };
}

Map<String, dynamic> f(String? text, int? idx) => {'text': text, 'turn_idx': idx};

Map<String, dynamic> inquiryAnswer({
  bool isInquiry = true,
  Map<String, dynamic>? want,
  Map<String, dynamic>? budget,
  Map<String, dynamic>? timing,
  Map<String, dynamic>? source,
  Map<String, dynamic>? nextStep,
  Map<String, dynamic>? callerName,
  Map<String, dynamic>? company,
}) => {
  'is_inquiry': isInquiry,
  'want': want ?? f('Interior work for a 2BHK flat', 2),
  'budget': budget ?? f('Rs 1.5 lakh', 2),
  'timing': timing ?? f('Before Diwali', 2),
  'source': source ?? f('Saw the work on Instagram', 0),
  'next_step': nextStep ?? f('The User visits the site tomorrow', 3),
  'caller_name': callerName ?? f('Priya', 0),
  'company': company ?? f('Sharma Interiors', 0),
};

final none = f(null, null);

Map<String, dynamic> notInquiry() => {
  'is_inquiry': false,
  for (final k in InquiryBrief.keys) k: none,
};

/// Ingests [turns] from [e164] with the digest, then [inquiry] (if any) queued.
Future<int> ingestWith(
  Harness h, {
  String e164 = raju,
  SavedContactInfo? contact,
  Map<String, dynamic>? inquiry,
  List<SttTurn>? turns,
}) {
  final t = turns ?? inquiryTurns;
  h.llm.enqueueJson(digestFor(t));
  if (inquiry != null) h.llm.enqueueJson(inquiry);
  return h.ingest(e164: e164, contact: contact, digests: const [], turns: t);
}

InquiryInput inputFor(List<SttTurn> turns, {String? userSpeakerId = '0'}) => InquiryInput(
  callStartMs: 1765000000000,
  userSpeakerId: userSpeakerId,
  turns: [
    for (final (i, t) in turns.indexed)
      DigestTurn(idx: i, speakerId: t.speakerId, startMs: t.startMs, endMs: t.endMs, text: t.text),
  ],
);

void main() {
  group('validateInquiry', () {
    test('keeps every field a turn backs, with its turn idx', () {
      final b = validateInquiry(jsonEncode(inquiryAnswer()), inputFor(inquiryTurns))!;
      expect(b.want.text, 'Interior work for a 2BHK flat');
      expect(b.want.turnIdx, 2);
      expect(b.budget?.turnIdx, 2);
      expect(b.timing?.text, 'Before Diwali');
      expect(b.source?.turnIdx, 0);
      expect(b.nextStep?.turnIdx, 3);
      expect(b.callerName?.text, 'Priya');
      expect(b.company?.text, 'Sharma Interiors');
    });

    test('drops a field with no turn, a turn that does not exist, or a number nobody said', () {
      final b = validateInquiry(
        jsonEncode(inquiryAnswer(
          budget: f('Rs 2 lakh', 2), // dedh lakh was said, not 2 lakh
          timing: f('Before Diwali', 99),
          source: f('A friend', null),
          nextStep: f('Visit on 25 December', 3), // no date was said
        )),
        inputFor(inquiryTurns),
      )!;
      expect(b.budget, isNull);
      expect(b.timing, isNull);
      expect(b.source, isNull);
      expect(b.nextStep, isNull);
      expect(b.want.text, 'Interior work for a 2BHK flat');
      expect(b.callerName?.text, 'Priya');
    });

    test('a name must be the caller\'s and said in that turn', () {
      final fromUser = validateInquiry(jsonEncode(inquiryAnswer(callerName: f('Bataiye', 1))), inputFor(inquiryTurns))!;
      expect(fromUser.callerName, isNull);
      final notSaid = validateInquiry(jsonEncode(inquiryAnswer(callerName: f('Neha', 0))), inputFor(inquiryTurns))!;
      expect(notSaid.callerName, isNull);
      final company = validateInquiry(jsonEncode(inquiryAnswer(company: f('Gupta Traders', 0))), inputFor(inquiryTurns))!;
      expect(company.company, isNull);
    });

    test('not an inquiry, or no backed "what they want": nothing', () {
      expect(validateInquiry(jsonEncode(notInquiry()), inputFor(inquiryTurns)), isNull);
      expect(validateInquiry(jsonEncode(inquiryAnswer(want: f('A 3BHK', 2))), inputFor(inquiryTurns)), isNull);
      expect(validateInquiry(jsonEncode(inquiryAnswer(want: none)), inputFor(inquiryTurns)), isNull);
    });

    test('an answer that is not the contract is invalid', () {
      expect(() => validateInquiry('not json', inputFor(inquiryTurns)), throwsA(isA<InquiryInvalid>()));
      expect(() => validateInquiry('{"want": null}', inputFor(inquiryTurns)), throwsA(isA<InquiryInvalid>()));
    });

    test('the brief survives a round trip through its stored JSON', () {
      final b = validateInquiry(jsonEncode(inquiryAnswer()), inputFor(inquiryTurns))!;
      final back = InquiryBrief.fromJson(jsonDecode(b.encode()))!;
      expect(back.toJson(), b.toJson());
    });
  });

  group('pipeline', () {
    test("an Unsaved person's inquiry gets a card after the digest", () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: inquiryAnswer());
      expect(h.llm.requests, hasLength(2));
      expect(h.llm.requests.last.jsonSchema, isNotNull);
      final row = h.store.inquiries.byCall(id)!;
      expect(row.state, InquiryState.newLead);
      expect(row.brief.want.turnIdx, 2);
      expect(row.brief.callerName?.text, 'Priya');
      expect(row.personId, h.call(id).personId);
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('not an inquiry: nothing is stored', () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: notInquiry());
      expect(h.llm.requests, hasLength(2));
      expect(h.store.inquiries.byCall(id), isNull);
      expect(h.count('inquiry'), 0);
    });

    test('a Saved contact is never checked', () async {
      final h = InquiryHarness();
      await ingestWith(h, e164: ramesh, contact: rameshContact);
      expect(h.llm.requests, hasLength(1));
      expect(h.count('inquiry'), 0);
      expect(h.count('job', "kind = 'inquiry'"), 0);
    });

    test('off unless the pipeline turns it on', () async {
      final h = Harness();
      await ingestWith(h);
      expect(h.llm.requests, hasLength(1));
      expect(h.count('inquiry'), 0);
    });

    test('a Person marked Private while the model answers: nothing stored', () async {
      final h = InquiryHarness();
      h.llm.responder = (req) {
        h.gate.addNumbers([raju]);
        return parseChatResponse(FakeLlmClient.textResponse(jsonEncode(inquiryAnswer())));
      };
      await ingestWith(h);
      expect(h.llm.requests, hasLength(2));
      expect(h.count('inquiry'), 0);
    });

    test('a Private number is never sent for an inquiry check', () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: notInquiry());
      expect(h.llm.requests, hasLength(2));
      h.gate.addNumbers([raju]);
      expect(await h.pipeline.inquiryCall(id), isFalse);
      expect(h.llm.requests, hasLength(2));
    });

    test('marking a Person Private erases their cards', () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: inquiryAnswer());
      expect(h.count('inquiry'), 1);
      await h.lifecycle.markPrivate(h.call(id).personId);
      expect(h.count('inquiry'), 0);
    });

    test("only an Unsaved person's first two calls are checked", () async {
      final h = InquiryHarness();
      await ingestWith(h, inquiry: inquiryAnswer());
      h.clock.advance(const Duration(hours: 1));
      await ingestWith(h, inquiry: notInquiry());
      h.clock.advance(const Duration(hours: 1));
      await ingestWith(h);
      expect(h.llm.requests, hasLength(5)); // 3 digests + 2 inquiry checks
      expect(h.count('job', "kind = 'inquiry'"), 2);
    });

    test('calls back that nobody answered are not among the first two', () async {
      final h = InquiryHarness();
      for (var i = 0; i < 2; i++) {
        await h.hangUp(e164: raju, durationS: 0, answered: false);
        h.clock.advance(const Duration(hours: 1));
      }
      expect(h.count('call', "direction = 'out' AND duration_s = 0"), 2);
      final id = await ingestWith(h, inquiry: inquiryAnswer());
      expect(h.count('inquiry', 'call_id = $id'), 1);
    });

    test('a call with scam signs is never checked', () async {
      final h = InquiryHarness();
      final digest = digestFor(inquiryTurns)
        ..['scam_signals'] = [
          {'category': 'credential_request', 'turn_idx': 2},
        ];
      h.llm.enqueueJson(digest);
      await h.ingest(e164: raju, digests: const [], turns: inquiryTurns);
      expect(h.llm.requests, hasLength(1));
      expect(h.count('inquiry'), 0);
    });

    test('a failed step never marks the Call failed', () async {
      final h = InquiryHarness();
      h.llm.enqueueJson(digestFor(inquiryTurns));
      h.llm.enqueueError(ApiError(400, 'bad request'));
      final id = await h.ingest(e164: raju, digests: const [], turns: inquiryTurns);
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(h.count('inquiry'), 0);
    });
  });

  group('state', () {
    test('New, Followed up, Not a lead: Not a lead leaves the list', () async {
      final h = InquiryHarness();
      final a = await ingestWith(h, inquiry: inquiryAnswer());
      h.clock.advance(const Duration(minutes: 1));
      final b = await ingestWith(h, inquiry: inquiryAnswer(want: f('A quote for a 2BHK interior', 2)));
      final repo = h.store.inquiries;
      expect([for (final r in repo.list()) r.callId], [b, a]); // newest first
      expect(repo.countNew(), 2);

      expect(repo.setState(a, InquiryState.followedUp), isTrue);
      expect(repo.byCall(a)!.state, InquiryState.followedUp);
      expect(repo.countNew(), 1);

      repo.setState(b, InquiryState.notLead);
      expect([for (final r in repo.list()) r.callId], [a]);
      expect([for (final r in repo.list(includeNotLead: true)) r.callId], [b, a]);
      expect(repo.countNew(), 0);
      expect(repo.setState(9999, InquiryState.followedUp), isFalse);
    });

    test('a fresh read keeps the User\'s state, and never clears a card they acted on', () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: inquiryAnswer());
      final repo = h.store.inquiries;
      repo.setState(id, InquiryState.followedUp);
      final brief = repo.byCall(id)!.brief;
      repo.save(id, brief, procVersion: 'inquiry:v2@x');
      expect(repo.byCall(id)!.state, InquiryState.followedUp);
      repo.clear(id);
      expect(repo.byCall(id), isNotNull);
      repo.setState(id, InquiryState.newLead);
      repo.clear(id);
      expect(repo.byCall(id), isNull);
    });

    test('the table rejects an unknown state and a non-object brief', () async {
      final h = InquiryHarness();
      final id = await ingestWith(h, inquiry: inquiryAnswer());
      expect(
        () => h.m.db.execute("UPDATE inquiry SET state = 'maybe' WHERE call_id = ?", [id]),
        throwsA(isA<SqliteException>()),
      );
      expect(
        () => h.m.db.execute("UPDATE inquiry SET brief_json = '[]' WHERE call_id = ?", [id]),
        throwsA(isA<SqliteException>()),
      );
    });
  });

  test('migration: a v6 Memory upgrades with the inquiry table, and deleting a Call removes its card', () {
    final raw = sqlite3.openInMemory();
    raw.execute('PRAGMA foreign_keys = ON');
    for (var v = 0; v < 6; v++) {
      for (final stmt in migrations[v]) {
        raw.execute(stmt);
      }
      raw.execute('PRAGMA user_version = ${v + 1}');
    }
    raw.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Priya', 0)");
    raw.execute(
      "INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k1', '+919800000002', 'in', 1000)",
    );
    expect(raw.select("SELECT 1 FROM sqlite_master WHERE name = 'inquiry'"), isEmpty);
    // The same steps MemoryDatabase.migrate runs for v7.
    for (final stmt in migrations[6]) {
      raw.execute(stmt);
    }
    raw.execute(
      "INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) "
      "VALUES (1, '{\"want\":{\"text\":\"A quote\",\"turn_idx\":0}}', 'inquiry:v1@x', 1, 1)",
    );
    expect(raw.select('SELECT state FROM inquiry').single['state'], 'new');
    raw.execute('DELETE FROM call WHERE id = 1');
    expect(raw.select('SELECT 1 FROM inquiry'), isEmpty);
    raw.close();
    expect(latestSchemaVersion, greaterThanOrEqualTo(7));
  });
}
