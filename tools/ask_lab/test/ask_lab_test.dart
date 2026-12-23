import 'dart:io';

import 'package:ask_lab/ask_lab.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

void main() {
  late FakeLlmClient llm;
  late AskLab lab;

  setUp(() async {
    llm = FakeLlmClient();
    lab = await AskLab.open(llm: llm, embeddings: FakeEmbeddingApi());
  });
  tearDown(() => lab.close());

  test('an answer names its source call, its tools and its tokens', () async {
    llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tiles quote rate', 'has_kind': 'amount'}}
      ])
      ..responder = (req) {
        // Cite the first Passage the search returned.
        final id = RegExp(r'"passage_id":(\d+)').firstMatch(req.messages.last['content'] as String)!.group(1);
        return parseChatResponse(FakeLlmClient.textResponse('Ramesh quoted 12,000 rupees [[p:$id]].'));
      };
    final a = await lab.ask('What did the tile guy quote?');
    expect(a['outcome'], 'answered');
    expect(a['tools'], ['search_calls']);
    final cited = (a['citations'] as List).single as Map;
    expect(cited['call'], startsWith('sample:'));
    expect(cited['who'], isIn(lab.people));
    expect(cited['quote'], isNotEmpty);
    expect((a['usage'] as Map)['calls'], 2);
  });

  test('an answer with no source is "not found"', () async {
    llm.enqueueText('Your electricity bill was 900 rupees.');
    final a = await lab.ask('How much was my electricity bill?');
    expect(a['outcome'], 'notFound');
    expect(a['citations'], isEmpty);
  });

  test('a person-bound question tells the model who it is about', () async {
    llm.enqueueText('Nothing.');
    await lab.ask('What did we agree?', person: 'mehta');
    expect(llm.requests.single.messages.first['content'], contains('Mehta Contractor'));
    expect(() => lab.ask('What?', person: 'nobody'), throwsArgumentError);
  });

  test('saved vectors are reused, and questions are always embedded again', () async {
    final dir = Directory.systemTemp.createTempSync('ask_lab');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/v.json');
    final api = FakeEmbeddingApi();
    final first = await CachedEmbeddings(api, file).embed(['tiles', 'truck']);
    final again = CachedEmbeddings(api, file);
    expect(await again.embed(['truck', 'tiles']), [first[1], first[0]]);
    expect(api.calls, 1);
    await again.embed(['Instruct: find it\nQuery: tiles']);
    expect(api.calls, 2);
  });
}
