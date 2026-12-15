import 'package:callsathi_core/ask.dart';
import 'package:test/test.dart';

import 'agent_test.dart' show Harness;

void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.close());

  test('a follow-up sends the earlier exchange with its citation markers', () async {
    final d = h.demo;
    final convo = AskConversation();
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}}
      ])
      ..enqueueText('Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].')
      ..enqueueText('Yes, delivery is in 20 boxes [[p:${d.pTileQuote}]].');
    await h.service.ask('What did the tile guy quote?', conversation: convo).answer;
    expect(convo.exchanges, hasLength(1));
    expect(convo.exchanges.single.answerForModel, 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].');

    final second = await h.service.ask('Was that for 20 boxes?', conversation: convo).answer;
    final msgs = h.llm.requests.last.messages;
    expect(msgs[1], {'role': 'user', 'content': 'What did the tile guy quote?'});
    expect(msgs[2], {'role': 'assistant', 'content': 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].'});
    expect(msgs[3], {'role': 'user', 'content': 'Was that for 20 boxes?'});
    expect(msgs.first['content'], contains('Follow-ups:'));
    // Re-citing the earlier Passage without a new search is accepted.
    expect(second.outcome, AskOutcome.answered);
    expect(second.citations.single.id, d.pTileQuote);
    expect(second.steps.map((s) => s.label), contains('Following up on 1 earlier question'));
  });

  test('without a conversation, or after the idle reset, a question starts fresh', () async {
    final d = h.demo;
    final convo = AskConversation(idleReset: const Duration(minutes: 10));
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}}
      ])
      ..enqueueText('Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].')
      ..enqueueText('Ramesh again [[p:${d.pTileQuote}]].');
    await h.service.ask('tile quote?', conversation: convo).answer;
    h.clock.advance(const Duration(minutes: 11));
    final a = await h.service.ask('and the delivery?', conversation: convo).answer;
    final msgs = h.llm.requests.last.messages;
    expect(msgs, hasLength(2), reason: 'system + this question only');
    expect(msgs.first['content'], isNot(contains('Follow-ups:')));
    // The old citation is no longer carried: unknown ids are dropped.
    expect(a.outcome, AskOutcome.notFound);
  });

  test('a follow-up stays on the Person the session was bound to', () async {
    final convo = AskConversation();
    h.llm
      ..enqueueText("I couldn't find that.")
      ..enqueueText("I couldn't find that either.");
    await h.service.ask('What did he quote?', personId: h.demo.ramesh, conversation: convo).answer;
    await h.service.ask('and last month?', conversation: convo).answer;
    expect(h.llm.requests.last.messages.first['content'], contains('Person ${h.demo.ramesh} (Ramesh'));
  });

  test('offline and slow turns are not recorded; clear() forgets everything', () {
    final convo = AskConversation();
    convo.record('q', const AskAnswer(outcome: AskOutcome.offline, text: 'x', offline: true), atMs: 1);
    convo.record('q', const AskAnswer(outcome: AskOutcome.fallback, text: 'x'), atMs: 1);
    expect(convo.exchanges, isEmpty);
    convo.record('q', const AskAnswer(outcome: AskOutcome.notFound, text: "I couldn't find that in your calls"), atMs: 1);
    expect(convo.exchanges, hasLength(1));
    convo.clear();
    expect(convo.isFollowUpAt(2), isFalse);
  });

  test('earlier exchanges are capped by count and by size, oldest dropped first', () {
    final convo = AskConversation(maxExchanges: 2, maxChars: 60);
    for (var i = 0; i < 5; i++) {
      convo.record('question $i', AskAnswer(outcome: AskOutcome.answered, text: 'answer number $i is here'), atMs: i);
    }
    final msgs = convo.priorMessages(5);
    expect(msgs.map((m) => m['content']), ['question 4', 'answer number 4 is here']);
    expect(convo.exchanges.length, lessThanOrEqualTo(4));
  });

  test('deleting a Person drops their earlier exchanges before the next question', () async {
    final d = h.demo;
    final convo = AskConversation();
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}}
      ])
      ..enqueueText('Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].')
      ..enqueueText('Nothing.');
    await h.service.ask('tile quote?', conversation: convo).answer;
    expect(convo.exchanges, hasLength(1));
    h.mdb.db.execute('DELETE FROM person WHERE id = ?', [d.ramesh]);
    await h.service.ask('and the delivery?', conversation: convo).answer;
    // The system prompt's worked example quotes 12,000 too: check only the
    // conversation turns.
    final sent = h.llm.requests.last.messages.skip(1).map((m) => m['content']).join('\n');
    expect(sent, isNot(contains('12,000')));
    expect(sent, isNot(contains('tile quote?')));
  });

  test('an id that now names different evidence (reused after a reprocess) drops the earlier exchange', () async {
    final d = h.demo;
    final convo = AskConversation();
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}}
      ])
      ..enqueueText('Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].')
      ..enqueueText('Nothing.');
    await h.service.ask('tile quote?', conversation: convo).answer;
    expect(convo.exchanges.single.fingerprints, contains('p:${d.pTileQuote}'));
    // Same row id, different words: it is not the Passage that was cited.
    h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', d.pTileQuote]);
    await h.service.ask('and the delivery?', conversation: convo).answer;
    expect(convo.exchanges.map((e) => e.question), ['and the delivery?']);
    final sent = h.llm.requests.last.messages.skip(1).map((m) => m['content']).join('\n');
    expect(sent, isNot(contains('12,000')));
  });
}
