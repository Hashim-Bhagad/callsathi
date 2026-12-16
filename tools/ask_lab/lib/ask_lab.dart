/// The real Ask agent over the made-up Sample calls, with each answer as
/// JSON that a test can check. The after-call digest is in `digest_lab.dart`.
library;

import 'dart:io' show Platform;

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';

export 'cached_embeddings.dart';
export 'digest_lab.dart';

/// The lab's "now": 16 Dec 2026, 18:00 in India. The Sample calls are dated
/// back from it, so a question about "Friday" has one right answer.
final int labNowMs = DateTime.utc(2026, 12, 16, 12, 30).millisecondsSinceEpoch;

/// Which code answered, so two result files cannot be mixed up.
final String labBuild = Platform.environment['ASK_LAB_BUILD'] ?? 'not recorded';

class AskLab {
  AskLab._(this._db, this._index, this._embeddings, this._llm, this._people, this._sourceKeys, this._model);

  final MemoryDatabase _db;
  final VectorIndex _index;
  final EmbeddingApi _embeddings;
  final LlmClient _llm;

  /// Fixture key (ramesh, raju, ...) to Person id.
  final Map<String, int> _people;

  /// Call id to its source key, "sample:3".
  final Map<int, String> _sourceKeys;
  final String _model;

  static Future<AskLab> open({
    required LlmClient llm,
    required EmbeddingApi embeddings,
    String model = FireworksModels.deepseekFlash,
  }) async {
    final db = MemoryDatabase.inMemory();
    final index = BlobScanIndex(db);
    final sample = await seedSampleMemory(
      db,
      llm: FakeLlmClient(),
      embeddings: embeddings,
      vectors: index,
      clock: FakeClock(labNowMs),
    );
    // Seeding keeps going when embeddings fail (the app should too), but a
    // test run without meaning search would measure the wrong thing.
    final bare = db.db.select('SELECT count(*) AS n FROM passage WHERE embedding IS NULL').first['n'] as int;
    if (bare > 0) {
      db.close();
      throw StateError('$bare Sample passages have no embedding. Check the Fireworks key and the network.');
    }
    return AskLab._(db, index, embeddings, llm, sample.personIds, {
      for (final r in db.db.select('SELECT id, source_key FROM call')) r['id'] as int: r['source_key'] as String,
    }, model);
  }

  Iterable<String> get people => _people.keys;

  /// Asks one question. [person] is a fixture key: "Ask about this Person".
  Future<Map<String, Object?>> ask(String question, {String? person}) async {
    final personId = person == null ? null : _people[person];
    if (person != null && personId == null) {
      throw ArgumentError.value(person, 'person', 'use one of ${people.join(', ')}');
    }
    // One service per question, so the token count belongs to this question.
    final llm = MeteredLlm(_llm);
    final service = AskService(
      db: _db,
      index: _index,
      embeddings: _embeddings,
      llm: llm,
      clock: FakeClock(labNowMs),
      model: _model,
      // These calls are made up, so the Genkit page may show their text.
      traceText: true,
    );
    final sw = Stopwatch()..start();
    final a = await service.ask(question, personId: personId).answer;
    sw.stop();
    return {
      'outcome': a.outcome.name,
      'text': a.text,
      'citations': [for (final c in a.citations) _citation(c)],
      'unverifiedNumbers': a.unverifiedNumbers,
      'drafts': [for (final d in a.drafts) _draft(d)],
      'tools': [for (final s in a.steps) if (s.kind == AgentStepKind.toolCall) s.tool],
      'steps': [for (final s in a.steps) s.toJson()],
      'ms': sw.elapsedMilliseconds,
      'model': FireworksModels.short(_model),
      'build': labBuild,
      'usage': llm.usage,
    };
  }

  Map<String, Object?> _citation(CitationChip c) {
    final passage = c.kind == CitationKind.passage
        ? _db.db.select('SELECT rewrite_en FROM passage WHERE id = ?', [c.id]).firstOrNull
        : null;
    return {
      'call': c.callId == null ? null : _sourceKeys[c.callId],
      'who': _people.entries.where((e) => e.value == c.personId).firstOrNull?.key,
      'person': c.personName,
      'label': c.label,
      'quote': c.quoteOriginal,
      'rewrite': passage == null ? null : passage['rewrite_en'],
    };
  }

  static Map<String, Object?> _draft(DraftCard d) => {
        ...d.toToolJson(),
        'kind': switch (d) { TaskDraft() => 'task', EventDraft() => 'event', MessageDraft() => 'message' },
      };

  void close() {
    _index.evict();
    _db.close();
  }
}

/// Adds up the tokens of the model calls behind one answer. `calls` counts every
/// call; a call that times out reports no tokens, so compare token totals only
/// between runs with about the same number of timeouts.
class MeteredLlm implements LlmClient {
  MeteredLlm(this._inner);
  final LlmClient _inner;
  final usage = <String, int>{'calls': 0, 'prompt': 0, 'completion': 0, 'total': 0};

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
    usage['calls'] = usage['calls']! + 1;
    final r = await _inner.chat(
      model: model,
      messages: messages,
      tools: tools,
      jsonSchema: jsonSchema,
      schemaName: schemaName,
      temperature: temperature,
      maxTokens: maxTokens,
      reasoningEffort: reasoningEffort,
      timeout: timeout,
    );
    void add(String key, String from) => usage[key] = usage[key]! + ((r.usage?[from] as num?)?.toInt() ?? 0);
    add('prompt', 'prompt_tokens');
    add('completion', 'completion_tokens');
    add('total', 'total_tokens');
    return r;
  }
}
