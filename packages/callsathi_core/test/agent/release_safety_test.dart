/// Reads the shipped source as text and checks how it uses Genkit. A wrong
/// setting here would still pass every other test, and send call text out.
library;

import 'dart:io';

import 'package:test/test.dart';

/// A rule: what must never match in shipped code, and why.
typedef Rule = ({String why, Iterable<String> Function(String code) find});

final _import = RegExp(
  r'''(?:import|export)\s+['"]package:(genkit/(?:io|telemetry|client|experimental\w*)\.dart|langchain\w*/[^'"]+)''',
);
final _genkitCall = RegExp(r'\bGenkit\(');
final _traceText = RegExp(r'\btraceText\s*[:=]\s*true\b');

final rules = <String, Rule>{
  'imports only the part of Genkit that stays on the phone': (
    why: 'The others start a server, export traces, call a remote flow or are experimental. LangChain was removed.',
    find: (code) => _import.allMatches(code).map((m) => m[1]!),
  ),
  'Genkit is made with isDevEnv: false and promptDir: null': (
    why: 'Otherwise GENKIT_ENV=dev makes it send every question and quote to a developer tool.',
    find: (code) => [
      for (final m in _genkitCall.allMatches(code))
        if (_call(code, m.end) case final call
            when !call.contains('isDevEnv: false') || !call.contains('promptDir: null'))
          'Genkit($call',
    ],
  ),
  'traceText is never turned on': (
    why: 'It puts questions and quotes in the traces. Only tools/ask_lab may use it, on made-up calls.',
    find: (code) => _traceText.allMatches(code).map((m) => m[0]!),
  ),
};

/// The arguments of a call, from just after its opening bracket.
String _call(String code, int start) {
  var depth = 1;
  var end = start;
  while (depth > 0 && end < code.length) {
    if (code[end] == '(') depth++;
    if (code[end] == ')') depth--;
    end++;
  }
  return code.substring(start, end);
}

String _withoutComments(String code) => code.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');

void main() {
  // app/ is there in a normal checkout, and in CI.
  final sources = {
    for (final dir in [Directory('lib'), Directory('../../app/lib')])
      if (dir.existsSync())
        for (final f in dir.listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart')) f.path: _withoutComments(f.readAsStringSync()),
  };

  for (final MapEntry(key: name, value: rule) in rules.entries) {
    test(name, () {
      expect([for (final s in sources.entries) for (final bad in rule.find(s.value)) '${s.key}: $bad'], isEmpty,
          reason: rule.why);
    });
  }

  test('the shipped code does make a Genkit, so the rules have something to check', () {
    expect(sources.values.where(_genkitCall.hasMatch), isNotEmpty);
  });

  test('each rule catches what it is for', () {
    List<int> hits(List<String> code) => [for (final r in rules.values) r.find(code.join('\n')).length];
    expect(
      hits([
        "import 'package:genkit/io.dart';",
        "import 'package:genkit/telemetry.dart';",
        "export 'package:genkit/experimental_io.dart';",
        "import 'package:langchain_openai/langchain_openai.dart';",
        'final a = Genkit();',
        'final b = g.Genkit(isDevEnv: false);',
        'final c = Genkit(isDevEnv: dev(), promptDir: null);',
        'AskService(traceText: true);',
      ]),
      [4, 3, 1],
    );
    expect(
      hits([
        "import 'package:genkit/genkit.dart' as genkit;",
        'final a = genkit.Genkit(\n  promptDir: null,\n  isDevEnv: false,\n);',
        'final b = genkit.GenkitAI(registry);',
        'AskService(traceText: traceText);',
      ]),
      [0, 0, 0],
    );
  });
}
