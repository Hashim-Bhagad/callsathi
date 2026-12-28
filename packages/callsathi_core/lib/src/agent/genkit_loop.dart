part of 'agent.dart';

/// Shared by every turn in this isolate. It starts no dev server, reads no
/// prompt files and exports no traces. The dev lab brings its own Genkit, and
/// these spans join that trace.
final _genkit = genkit.Genkit(isDevEnv: false, promptDir: null);

/// Takes every call to a tool that does not exist. Genkit would fail the
/// turn on an unknown name; [AskTools.run] tells the model instead.
const _rejectAction = 'unknown_request';

/// The tool loop: one Genkit `generate` per question, with the model and the
/// tools made for this turn only.
///
/// [messages] is the one record of the conversation, and the only source of
/// the next request. Genkit's own history holds tool names and positions.
extension _AskLoop on _Turn {
  /// The model's final text ('' when it has none).
  Future<String> _generate(List<Map<String, dynamic>> messages) async {
    final maxRounds = a.budget.maxToolRounds;
    final base = heard ? AskTools.readOnlyDefinitions : AskTools.definitions;
    // search_messages reads only, so it stays for words heard on a call.
    final definitions = ctx.standIns == null ? base : [...base, AskTools.messagesDefinition];
    final cancel = genkit.CancellationController();
    var rounds = 0;
    var calls = const <ToolCall>[];
    var content = '';

    // The User's Stop also ends Genkit's own loop.
    unawaited(_stop.future.then((_) => cancel.cancel()));

    // After Stop or the deadline the turn is over, so a late reply must do nothing.
    void checkOpen() {
      if (_stopped) throw _Stopped();
      if (cancel.isCancelled) throw _HardLimit();
    }

    Duration timeLeft() {
      final left = a.budget.hardLimit - sw.elapsed;
      if (left <= Duration.zero) throw _HardLimit();
      return left;
    }

    // Genkit copies an error's text into its result and its trace, and an
    // API error can quote a call. So Genkit gets a fixed text, and the real
    // error is kept here and thrown again once Genkit is done.
    (Object, StackTrace)? failure;
    Future<T> guarded<T>(Future<T> Function() body) async {
      try {
        return await body();
      } catch (e, stack) {
        failure ??= (e, stack);
        throw StateError('Ask step failed');
      }
    }

    genkit.ModelResponse reply(List<genkit.Part> parts) => genkit.ModelResponse(
          finishReason: genkit.FinishReason.stop,
          message: genkit.Message(role: genkit.Role.model, content: parts),
        );

    final model = genkit.Model(
      name: 'ask',
      fn: (_, _) => guarded(() async {
        checkOpen();
        final allowTools = rounds < maxRounds;
        Future<ChatResult> ask() => a.llm.chat(
              model: a.model,
              // The last request has no tools. A model that is not told so
              // may ask for one more, and some services answer that with an
              // error instead of a reply.
              messages: allowTools ? messages : [...messages, {'role': 'user', 'content': answerNow}],
              tools: allowTools ? definitions : null,
              temperature: a.temperature,
              timeout: timeLeft(),
            );
        var res = await ask();
        checkOpen();
        // "What must I not eat any more?" sounds like general advice, yet a
        // doctor said it on a call. The model may not turn such a question
        // down before it has looked. If it still does not look, or this
        // second request fails, the mark stands.
        if (!heard && rounds == 0 && res.toolCalls.isEmpty && declineIn(res.content ?? '') == OffScope.general) {
          messages.addAll([res.message, {'role': 'user', 'content': searchFirst}]);
          ChatResult? second;
          try {
            second = await ask();
          } on Object {
            // Stop and the deadline are checked next.
          }
          checkOpen();
          if (second != null && second.toolCalls.isNotEmpty) {
            res = second;
          } else {
            messages.length -= 2;
          }
        }
        // History rule: the assistant message exactly as returned.
        messages.add(res.message);
        if (res.toolCalls.isEmpty) {
          content = res.content ?? '';
          return reply([genkit.TextPart(text: a.traceText ? content : 'done')]);
        }
        if (!allowTools) {
          emit(AgentStepKind.error, 'Used all $maxRounds search rounds');
          return reply([genkit.TextPart(text: 'done')]);
        }
        rounds++;
        calls = res.toolCalls;
        ctx.newRound();
        return reply([
          for (final (i, call) in calls.indexed)
            genkit.ToolRequestPart(
              toolRequest: genkit.ToolRequest(
                name: definitions.any((d) => (d['function'] as Map)['name'] == call.name) ? call.name : _rejectAction,
                ref: '$rounds-$i',
                // The position, not the arguments: they can be broken JSON,
                // and they hold the User's words.
                input: {'position': i, if (a.traceText) 'arguments': call.argumentsJson},
              ),
            ),
        ]);
      }),
    );

    genkit.Tool<Map<String, dynamic>, Map<String, dynamic>> tool(String name, String description) => genkit.Tool(
          name: name,
          description: description,
          fn: (input, _) => guarded(() async {
            checkOpen();
            final call = calls[input['position'] as int];
            emit(AgentStepKind.toolCall, AskTools.startLabel(call.name, _Turn._argsOrNull(call.argumentsJson)),
                tool: call.name);
            timeLeft();
            final out = await a.tools.run(call.name, call.argumentsJson, ctx);
            checkOpen();
            emit(AgentStepKind.toolResult, out.label,
                tool: call.name, detail: {'count': out.count, if (out.isError) 'error': true});
            messages.add({'role': 'tool', 'tool_call_id': call.id, 'content': out.content});
            return genkit.ToolResult.response({'ok': !out.isError, if (a.traceText) 'content': out.content});
          }),
        );

    final registry = genkit.Registry.childOf(_genkit.registry)..register(model);
    // One deadline for the whole turn: a slow model or tool cannot run past it.
    final left = timeLeft();
    final result = await _orStop(genkit.GenkitAI(registry).generate(
      model: model,
      prompt: a.traceText ? question : 'ask',
      tools: [
        for (final {'function': Map<String, dynamic> f} in definitions)
          tool(f['name'] as String, f['description'] as String),
        tool(_rejectAction, 'Answers a call to a tool that does not exist'),
      ],
      // One more than the tool rounds: the last request goes out without tools.
      maxTurns: maxRounds + 1,
      cancel: cancel.token,
    ).timeout(left, onTimeout: () {
      cancel.cancel();
      throw _HardLimit();
    }));
    if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
    if (result.finishReason != genkit.FinishReason.stop) {
      throw StateError('Ask loop ended early: ${result.finishReason.value}');
    }
    return content;
  }
}
