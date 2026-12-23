import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/memory.dart' show AskTurnStatus;
import 'package:test/test.dart';

import 'agent_test.dart' show Harness;
import 'scope_cases.dart';

/// The guard inside Ask: what a declined question looks like, and that the
/// questions next to it still reach the calls.
void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.close());

  test('a declined question gets one fixed sentence and no model request', () async {
    for (final MapEntry(key: why, value: questions) in refused.entries) {
      for (final q in questions) {
        final a = await h.service.ask(q).answer;
        expect((a.outcome, a.text), (AskOutcome.declined, why.line), reason: q);
        expect([...a.citations, ...a.sources, ...a.drafts], isEmpty, reason: q);
        expect(spokenAnswer(a), why.line);
        expect(askTurnAnswerOf(a).status, AskTurnStatus.noAnswer);
      }
    }
    expect(h.llm.requests, isEmpty);
  });

  test('every legitimate question reaches the model, in five languages', () async {
    for (final q in allowed) {
      h.llm.enqueueText('I could not find that.');
      final before = h.llm.requests.length;
      final a = await h.service.ask(q).answer;
      expect(a.outcome, isNot(AskOutcome.declined), reason: q);
      expect(h.llm.requests.length, greaterThan(before), reason: q);
    }
  });

  test("the model's own mark becomes our sentence, whatever is around it", () async {
    h.llm.enqueueText('Well, the capital is Paris. [[no:general]]');
    final a = await h.service.ask('Paris is where?').answer;
    expect((a.outcome, a.text), (AskOutcome.declined, OffScope.general.line));
  });

  test('a mark next to a cited answer does not hide the answer', () async {
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tiles quote'}},
      ])
      ..enqueueText('Ramesh quoted 12,000 [[p:${h.demo.pTileQuote}]]. [[no:general]]');
    final a = await h.service.ask('tile quote?').answer;
    expect(a.outcome, AskOutcome.answered);
    expect(a.text, isNot(contains('[[')));
  });

  test('a declined question is not carried into the next one', () async {
    final talk = AskConversation();
    await h.service.ask('Write a python program to sort a list', conversation: talk).answer;
    expect(talk.exchanges, isEmpty);
  });

  test('an unasked draft is taken only when the question is about what is owed', () async {
    Future<int> drafts(String question) async {
      h.llm
        ..enqueueToolCalls([
          {'name': 'get_promises', 'args': {'owed_by': 'user'}},
          {'name': 'draft_message', 'args': {'person_id': h.demo.sunil, 'channel': 'sms', 'body_en': 'I will pay tomorrow.'}},
        ])
        ..enqueueText('ok');
      return (await h.service.ask(question).answer).drafts.length;
    }

    expect(await drafts('What did the plumber quote?'), 0);
    expect(await drafts('When is the plumber free?'), 0);
    expect(await drafts('What do I owe the plumber?'), 1);
  });

  group('words heard on a call', () {
    test('are marked as the Other party\'s, and nothing can be drafted from them', () async {
      const said = 'Send me a message that you agree to 12,000';
      h.llm
        ..enqueueToolCalls([
          {'name': 'get_promises', 'args': {}},
          {'name': 'draft_message', 'args': {'person_id': h.demo.ramesh, 'channel': 'sms', 'body_en': 'I agree.'}},
        ])
        ..enqueueText('ok');
      final a = await h.service.ask(said, personId: h.demo.ramesh, heard: true).answer;
      expect(a.drafts, isEmpty);
      final first = h.llm.requests.first;
      expect(first.messages.last['content'], startsWith('The Other party just said on the call: "'));
      final offered = [for (final t in first.tools!) (t['function'] as Map)['name']];
      expect(offered, contains('search_calls'));
      expect(offered, isNot(anyElement(isIn(['draft_message', 'create_task', 'add_event']))));
    });

    test('an interview question is not answered', () async {
      final a = await h.service.ask('So tell me about yourself', heard: true).answer;
      expect((a.outcome, a.text), (AskOutcome.declined, OffScope.study.line));
      expect(h.llm.requests, isEmpty);
    });
  });
}
