/// Serves the Ask agent over the made-up Sample calls, and the after-call
/// digest of any made-up call sent to it, on this laptop only.
///
///     FIREWORKS_API_KEY=... TZ=Asia/Kolkata dart run bin/serve.dart
///
/// Under `genkit start -- dart run bin/serve.dart` the same flows also show
/// up in the Genkit page, with a trace of every step.
library;

import 'dart:io';

import 'package:ask_lab/ask_lab.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:genkit/genkit.dart';
import 'package:genkit/io.dart';

const _port = 3401;

Future<void> main() async {
  final key = Platform.environment['FIREWORKS_API_KEY'] ?? '';
  if (key.isEmpty) {
    stderr.writeln('Set FIREWORKS_API_KEY first (run_evals.sh can read it from FIREWORKS_KEY_FILE).');
    exit(64);
  }
  final indiaOffset = DateTime.fromMillisecondsSinceEpoch(labNowMs).timeZoneOffset;
  if (indiaOffset != const Duration(hours: 5, minutes: 30)) {
    stderr.writeln('Set TZ=Asia/Kolkata: the Sample calls and their due dates use Indian time.');
    exit(64);
  }
  final fireworks = FireworksClient(apiKey: key);
  final lab = await AskLab.open(
    llm: fireworks,
    embeddings: CachedEmbeddings(fireworks, File('.dart_tool/ask_lab/embeddings.json')),
  );

  final ai = Genkit(promptDir: null);
  final ask = ai.defineFlow(
    name: 'ask',
    inputSchema: .map(.string(), .dynamicSchema()),
    outputSchema: .map(.string(), .dynamicSchema()),
    fn: (input, _) async {
      final question = input['question'];
      if (question is! String || question.trim().isEmpty) {
        throw GenkitException('Send {"question": "..."}.', status: StatusCode.invalidArgument);
      }
      return lab.ask(question, person: input['person'] as String?);
    },
  );

  final digest = ai.defineFlow(
    name: 'digest',
    inputSchema: .map(.string(), .dynamicSchema()),
    outputSchema: .map(.string(), .dynamicSchema()),
    fn: (input, _) async {
      try {
        return await runDigest(input, llm: fireworks);
      } catch (e) {
        // The HTTP reply says only "Internal server error".
        stderr.writeln('digest ${input['id']} failed: $e');
        rethrow;
      }
    },
  );

  // Loopback only: nothing else on the network can reach it.
  await (GenkitRouter()
        ..addAction(ask)
        ..addAction(digest))
      .serve(host: InternetAddress.loopbackIPv4, port: _port);
  stdout.writeln('ask_lab ready on http://127.0.0.1:$_port');
}
