/// The app's real after-call digest on one made-up transcript, with what it
/// would store as JSON that a test can check.
library;

import 'dart:math' as math;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:genkit/genkit.dart' as genkit;

import 'ask_lab.dart';

/// Not a number anyone can have. Each call gets its own empty Memory, so all
/// can share it.
const _number = '+910000000000';

/// Runs the pipeline's digest step and its commit on the call in [input]
/// (`callDate`, `callTime`, `direction`, `contact`, `turns`).
Future<Map<String, Object?>> runDigest(Map<String, dynamic> input, {required LlmClient llm}) async {
  final call = _parse(input);
  final metered = MeteredLlm(llm);
  final traced = _TracedLlm(metered);
  final db = MemoryDatabase.inMemory();
  try {
    const UserProfile(name: 'Sunil', business: 'tile shop').save(db);
    final endedAt = call.startedAt + call.turns.last.endMs;
    final gate = PrivateGate.withKey(db, await FakeSecretStore().privateNumberKey());
    final store = MemoryStore(db, gate: gate, clock: FakeClock(endedAt));
    final pipeline = AfterCallPipeline(
      store: store,
      llm: traced,
      // The digest step uses none of these.
      recordings: FakeRecordingSource(), stt: FakeSttBatch(), files: FakeAudioFiles(), //
      embeddings: FakeEmbeddingApi(), vectors: RecordingVectorIndex(), connectivity: FakeConnectivity(),
      notifier: RecordingNotifier(), widget: RecordingWidgetRefresher(),
    );
    final saved = switch (call.contact) {
      final String name => SavedContactInfo(lookupKey: 'lab', displayName: name, numbersE164: const [_number]),
      null => null,
    };
    final callId = store.calls.insertCall(
      personId: store.people.ensureForNumber(_number, contact: saved),
      sourceKey: 'lab',
      e164: _number,
      direction: call.direction,
      startedAtMs: call.startedAt,
      endedAtMs: endedAt,
      durationS: (call.turns.last.endMs / 1000).ceil(),
      ingestState: IngestState.digesting,
    );
    pipeline.committer.storeTurns(callId, store.calls.byId(callId)!.ingestRev, call.turns);

    final sw = Stopwatch()..start();
    await pipeline.digestCall(callId, queueEmbed: false, notify: false);
    sw.stop();
    final detail = store.calls.detail(callId)!;
    return {
      ..._stored(detail),
      'attempts': traced.replies.length,
      'validationErrors': _lastErrors(detail, traced.replies),
      'ms': sw.elapsedMilliseconds,
      'model': FireworksModels.short(pipeline.digestModel),
      'build': labBuild,
      'usage': metered.usage,
    };
  } finally {
    db.close();
  }
}

({int startedAt, CallDirection direction, String? contact, List<SttTurn> turns}) _parse(Map<String, dynamic> input) {
  Never bad(String problem) => throw genkit.GenkitException(problem, status: genkit.StatusCode.invalidArgument);

  final date = switch (input['callDate']) { final String s => parseIsoDate(s), _ => null };
  if (date == null) bad('callDate must be "YYYY-MM-DD".');
  final time = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch('${input['callTime'] ?? '11:00'}');
  if (time == null) bad('callTime must be "HH:mm".');
  final direction = switch (input['direction']) {
    'in' => CallDirection.incoming,
    'out' => CallDirection.outgoing,
    _ => bad('direction must be "in" or "out".'),
  };
  final contact = input['contact'];
  if (contact is! String? || (contact != null && contact.trim().isEmpty)) bad('contact must be a name or null.');
  final rawTurns = input['turns'];
  if (rawTurns is! List || rawTurns.isEmpty) bad('turns must be a list with at least one turn.');

  final turns = <SttTurn>[];
  var t = 0;
  for (final (i, raw) in rawTurns.indexed) {
    if (raw is! Map) bad('turns[$i] must be an object.');
    final spk = raw['spk'], text = raw['text'], gap = raw['gapMs'] ?? 600;
    if (spk is! String?) bad('turns[$i].spk must be "0", "1" or null.');
    if (text is! String || text.trim().isEmpty) bad('turns[$i].text must be text.');
    if (gap is! int || gap < 0) bad('turns[$i].gapMs must be a whole number of milliseconds.');
    t += gap;
    // The speaking pace of the Sample calls.
    final end = t + math.max<int>(1500, wordCount(text) * 420);
    turns.add(SttTurn(speakerId: spk, startMs: t, endMs: end, text: text));
    t = end;
  }
  return (
    startedAt: istDayTimeMs(date, int.parse(time[1]!) * 60 + int.parse(time[2]!)),
    direction: direction,
    contact: contact,
    turns: turns,
  );
}

/// What Memory holds after the commit.
Map<String, Object?> _stored(CallDetail d) {
  final speakers = {for (final t in d.turns) t.idx: t.speaker};
  final withTask = {for (final t in d.tasks) t.promiseId};
  bool aboutOther(EntityRow e) => e.unit == OtherPartyUnit.said || e.unit == OtherPartyUnit.selfIntro;
  final other = d.entities.where(aboutOther);
  String? said(EntityKind kind) => other.where((e) => e.kind == kind).firstOrNull?.rawText;
  return {
    'text': d.call.ingestState == IngestState.indexed ? d.call.summary.join('\n') : '[rejected]',
    'ingestState': d.call.ingestState.wire,
    'speakersKnown': speakers.values.any((s) => s != 'unknown'),
    'userSpeakerId': d.call.userSpeakerId,
    'offerSwapSpeakers': d.offerSwapSpeakers,
    'summary': d.call.summary,
    'recapDraft': d.call.recapDraft,
    'passages': [for (final p in d.passages) {'text': p.textOriginal, 'rewriteEn': p.rewriteEn}],
    'entities': [
      for (final e in d.entities)
        if (!aboutOther(e))
          {
            'kind': e.kind.wire, 'rawText': e.rawText, 'valueDate': e.valueDate, //
            'amountPaise': e.kind == EntityKind.amount ? e.valueNum?.round() : null,
          },
    ],
    'otherParty': other.isEmpty
        ? null
        : {
            'name': said(EntityKind.name),
            'role': said(EntityKind.role),
            'org': said(EntityKind.org),
            'selfIntro': other.first.unit == OtherPartyUnit.selfIntro,
          },
    'person': {'displayName': d.person.displayName, 'showableName': d.person.hasShowableName},
    'promises': [for (final p in d.promises) _promise(p, hasTask: withTask.contains(p.id))],
    'scamSignals': [
      for (final s in d.call.scamSignals) {'category': s.category, 'quote': s.quote, 'speaker': speakers[s.turnIdx]},
    ],
  };
}

Map<String, Object?> _promise(PromiseRow p, {required bool hasTask}) {
  final due = p.dueAt;
  // With no time said, the app stores the last millisecond of the day.
  final timed = due != null && due != endOfIstDayMs(istDate(due));
  return {
    'owedBy': p.owedBy.wire,
    'what': p.what,
    'amountPaise': p.amountPaise,
    'dueDate': due == null ? null : isoDate(istDate(due)),
    'dueTime': timed ? istWallClock(due).toIso8601String().substring(11, 16) : null,
    'confidence': p.confidence,
    'firm': !p.isPossible,
    'needsReview': p.needsReview,
    'hasTask': hasTask,
  };
}

/// Why the app last turned a reply down, or nothing if the first was good.
/// The pipeline logs only how many problems there were, so the same check
/// runs again on the stored turns and Passages.
List<String> _lastErrors(CallDetail d, List<String?> replies) {
  final input = DigestInput(
    callStartMs: d.call.startedAt,
    direction: d.call.direction,
    turns: [
      for (final t in d.turns)
        DigestTurn(idx: t.idx, speakerId: t.speakerId, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal),
    ],
    chunks: [
      for (final p in d.passages)
        Chunk(idx: p.idx, turnFrom: p.turnFrom, turnTo: p.turnTo, startMs: p.tStartMs, endMs: p.tEndMs),
    ],
  );
  var errors = const <String>[];
  for (final reply in replies) {
    try {
      validateDigest(reply, input);
    } on DigestInvalid catch (e) {
      errors = e.errors;
    }
  }
  return errors;
}

/// Shows each model call on Genkit's page. The page gets a copy in Genkit's
/// own types; the request goes on as the app made it.
class _TracedLlm implements LlmClient {
  _TracedLlm(this._inner);
  final LlmClient _inner;

  /// The text of every reply, in order.
  final replies = <String?>[];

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
    late final ChatResult res;
    final span = genkit.Model(
      name: 'digest',
      fn: (_, _) async {
        res = await _inner.chat(
          model: model, messages: messages, tools: tools, jsonSchema: jsonSchema, schemaName: schemaName, //
          temperature: temperature, maxTokens: maxTokens, reasoningEffort: reasoningEffort, timeout: timeout,
        );
        return genkit.ModelResponse(
          finishReason: genkit.FinishReason(res.finishReason ?? 'unknown'),
          message: _message(res.message),
          usage: genkit.GenerationUsage(
            inputTokens: res.usage?['prompt_tokens'] as int?,
            outputTokens: res.usage?['completion_tokens'] as int?,
          ),
        );
      },
    );
    await span(genkit.ModelRequest(
      messages: [for (final m in messages) _message(m)],
      config: {'model': model, 'temperature': temperature, 'reasoningEffort': ?reasoningEffort},
      output: genkit.OutputConfig(format: 'json', schema: jsonSchema, constrained: true),
    ));
    replies.add(res.content);
    return res;
  }

  static genkit.Message _message(Map<String, dynamic> m) => genkit.Message(
        role: m['role'] == 'assistant' ? genkit.Role.model : genkit.Role(m['role'] as String),
        content: [
          if (m['reasoning_content'] case final String reasoning) genkit.ReasoningPart(reasoning: reasoning),
          genkit.TextPart(text: m['content'] as String? ?? ''),
        ],
      );
}
