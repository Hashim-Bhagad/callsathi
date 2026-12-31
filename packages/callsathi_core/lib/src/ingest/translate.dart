/// The English transcript: one small model call (per chunk of turns) that
/// turns a Call's turns, as spoken (Hindi in Devanagari, English words in
/// Latin script, often mixed in one line), into natural English, one line per
/// turn. It runs on demand, the first time the User reads a Call's transcript
/// in English, and the result is kept (schema v8), so it is never paid for
/// twice.
///
/// The model's lines are checked here: every number in an English line must
/// have been said in that turn ("1.5 lakh" == "dedh lakh"), and every number
/// written in digits in the turn must still be there. A line that fails
/// keeps the turn's original words; it is never dropped.
library;

import 'dart:async';
import 'dart:convert';

import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/repositories.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'digest.dart' show DigestTurn;

/// Bump when the translation prompt, schema or check changes. Independent of
/// `digestPromptVersion` and `inquiryPromptVersion`; stored lines are kept.
const int translatePromptVersion = 2;

/// One request holds at most this many turns...
const int translateMaxTurns = 40;

/// ...and at most this many characters of transcript, so it stays small.
const int translateMaxChars = 2400;

/// Splits [turns] into requests of at most [maxTurns] turns and [maxChars]
/// characters (a single longer turn still goes alone).
List<List<DigestTurn>> chunkForTranslation(
  List<DigestTurn> turns, {
  int maxTurns = translateMaxTurns,
  int maxChars = translateMaxChars,
}) {
  final out = <List<DigestTurn>>[];
  var cur = <DigestTurn>[];
  var chars = 0;
  for (final t in turns) {
    if (cur.isNotEmpty && (cur.length >= maxTurns || chars + t.text.length > maxChars)) {
      out.add(cur);
      cur = <DigestTurn>[];
      chars = 0;
    }
    cur.add(t);
    chars += t.text.length;
  }
  if (cur.isNotEmpty) out.add(cur);
  return out;
}

/// The strict output contract: `{turns: [{idx, en}]}`.
Map<String, dynamic> translateJsonSchema() => {
  'type': 'object',
  'additionalProperties': false,
  'required': ['turns'],
  'properties': {
    'turns': {
      'type': 'array',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['idx', 'en'],
        'properties': {
          'idx': {'type': 'integer'},
          'en': {'type': 'string'},
        },
      },
    },
  },
};

List<Map<String, dynamic>> buildTranslateMessages(List<DigestTurn> turns) {
  final system = [
    'Translate one phone call transcript into natural English for reading. Input: JSON turns with idx, spk (speaker '
        'id) and text, as spoken: often Hindi in Devanagari or Latin letters, with English words mixed into the same '
        'line, sometimes another Indian language.',
    'Rules:',
    '- Give every turn exactly one English line with the same idx. Never merge, split, skip or reorder turns.',
    '- Translate the meaning naturally, the way an Indian English speaker would say it, not word by word. Keep the '
        'tone: a question stays a question. Short fillers (hmm, haan, achha) become short English (Hmm, Yes, Okay).',
    '- A line that is already fully in English stays exactly as it is.',
    '- Keep names of people, shops, companies and places exactly as said, in English letters. Never translate a name.',
    '- Keep every number, amount, quantity, date and time exactly. Write numbers in digits ("dedh lakh" is "1.5 '
        'lakh", "barah hazaar" is "12,000"). Keep lakh and crore as they are. Never add a number nobody said.',
    '- Never add facts, explanations or notes. A word you cannot understand stays as said.',
    'Return JSON only: {"turns": [{"idx": 0, "en": "..."}]}.',
  ].join('\n');
  final body = {
    'turns': [
      for (final t in turns) {'idx': t.idx, 'spk': t.speakerId, 'text': t.text},
    ],
  };
  return [
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': jsonEncode(body)},
  ];
}

class TranslateInvalid implements Exception {
  TranslateInvalid(this.errors);
  final List<String> errors;
  @override
  String toString() => 'TranslateInvalid(${errors.join('; ')})';
}

final _digitRun = RegExp(r'\d+(?:\.\d+)?');
final _letter = RegExp(r'\p{L}', unicode: true);

/// "paune 10 baje" is 9:45: there is no 10 to look for in the English.
final _quarterTo = RegExp(r'(?:paune|pone|paone|पौने)\s+(\d+)(?=\s*(?:baje|bje|बजे))', caseSensitive: false);

String _plainDigits(String s) => asciiDigits(s).replaceAllMapped(RegExp(r'(\d),(?=\d)'), (m) => m[1]!);

/// Whether [en] may stand for [original]: every number in [en] was said in
/// [original] ("1.5 lakh" == "dedh lakh"), every number written in digits
/// in [original] is still written in [en], and [en] is not wildly longer
/// than what was said.
bool englishLineHolds(String original, String en) {
  final said = extractNumbers(original);
  final line = clockTimesAsSaid(en, said);
  if (!extractNumbers(line, skipAmbiguousStandalone: true).every(said.contains)) return false;
  // Each number needs digits of its own: exact tokens first so "500" does not
  // eat out of "25,000", then longest remaining so "5" is not found in "15"
  // while "20 hazaar" may still read "20,000".
  final spoken = _plainDigits(original).replaceAllMapped(_quarterTo, (m) => '${int.parse(m[1]!) - 0.25}');
  final written = {for (final m in _digitRun.allMatches(spoken)) m[0]!}.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final enRuns = [for (final m in _digitRun.allMatches(_plainDigits(line))) m[0]!];
  final rest = <String>[];
  for (final digits in written) {
    if (!enRuns.remove(digits)) rest.add(digits);
  }
  var english = enRuns.join(' ');
  for (final digits in rest) {
    final at = english.indexOf(digits);
    if (at < 0) return false;
    english = english.replaceRange(at, at + digits.length, ' ');
  }
  return en.length <= 80 + original.length * 4;
}

/// Parses one answer for [turns]. Throws [TranslateInvalid] when it is not
/// the contract at all (not JSON, no `turns` list, no usable line). Returns
/// an English line for every turn in [turns]: a turn the model left out, or
/// whose line fails [englishLineHolds], keeps its original words.
Map<int, String> validateTranslation(String? content, List<DigestTurn> turns) {
  Map<String, dynamic> j;
  try {
    j = decodeJsonContent(content);
  } catch (_) {
    throw TranslateInvalid(['the answer is not valid JSON']);
  }
  final list = j['turns'];
  if (list is! List) throw TranslateInvalid(['turns must be a list']);
  final original = {for (final t in turns) t.idx: t.text};
  final given = <int, String>{};
  for (final item in list) {
    if (item is! Map) continue;
    final idx = item['idx'], en = item['en'];
    if (idx is! int || en is! String || !original.containsKey(idx) || given.containsKey(idx)) continue;
    final line = en.trim();
    if (line.isEmpty) continue;
    given[idx] = line;
  }
  if (given.isEmpty) throw TranslateInvalid(['no turn has an English line; give one per idx']);
  return {
    for (final t in turns)
      t.idx: switch (given[t.idx]) {
        final en? when englishLineHolds(t.text, en) => en,
        _ => t.text,
      },
  };
}

class TranslateRunner {
  TranslateRunner(this.llm, {this.model = FireworksModels.deepseekFlash, this.timeout = const Duration(seconds: 45)});
  final LlmClient llm;
  final String model;
  final Duration timeout;

  /// "translate:v2@deepseek-v4p1-flash"
  String get version => 'translate:v$translatePromptVersion@${FireworksModels.short(model)}';

  /// One chunk: one call, one retry when the answer is not the contract, then
  /// null. [ApiError] and [ApiTimeout] propagate.
  Future<Map<int, String>?> run(List<DigestTurn> turns) async {
    // A turn with no letters (a number, a sound) needs no model.
    final words = [for (final t in turns) if (_letter.hasMatch(t.text)) t];
    final out = {for (final t in turns) if (!_letter.hasMatch(t.text)) t.idx: t.text};
    if (words.isEmpty) return out;
    final messages = buildTranslateMessages(words);
    final schema = translateJsonSchema();
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await llm.chat(
        model: model,
        messages: messages,
        jsonSchema: schema,
        schemaName: 'english_transcript',
        temperature: 0.1,
        reasoningEffort: 'low',
        timeout: timeout,
      );
      try {
        return {...out, ...validateTranslation(res.content, words)};
      } on TranslateInvalid catch (e) {
        messages
          ..add(res.message)
          ..add({
            'role': 'user',
            'content': 'Your answer failed validation:\n- ${e.errors.join('\n- ')}\nReturn the corrected JSON only.',
          });
      }
    }
    return null;
  }
}

/// What [TranscriptTranslator.ensureEnglish] ended with.
enum EnglishStatus {
  /// Every turn has its English line (stored before, or just now).
  ready,

  /// Not translated, by rule: a Sample Call, a missed Call, a Private
  /// person, a Call with no turns, or a Call that is gone.
  notEligible,

  /// No network (or no cloud key). Nothing was sent.
  offline,

  /// The model failed or gave no usable answer. Lines that did come back
  /// are kept; trying again only sends the rest.
  failed,
}

/// The on-demand step: reads a Call's turns, sends the ones without an
/// English line, and stores the answer.
class TranscriptTranslator {
  TranscriptTranslator({
    required this.store,
    required LlmClient llm,
    this.connectivity,
    this.log = const NullLog(),
    String model = FireworksModels.deepseekFlash,
  }) : runner = TranslateRunner(llm, model: model);

  final MemoryStore store;
  final TranslateRunner runner;

  /// Null means always online (tests, the Guard).
  final Connectivity? connectivity;
  final Log log;

  static const _tag = 'CallSathiEnglish';
  final _running = <int, Future<EnglishStatus>>{};

  /// Whether [callId] may be translated at all.
  bool eligible(int callId) {
    final call = store.calls.byId(callId);
    if (call == null || call.isSample || call.direction == CallDirection.missed) return false;
    if (store.gate.isPrivate(call.e164)) return false;
    return store.calls.turns(callId).isNotEmpty;
  }

  /// Makes sure every turn of [callId] has an English line. Two calls for
  /// the same Call share one run.
  Future<EnglishStatus> ensureEnglish(int callId) =>
      _running[callId] ??= _ensure(callId).whenComplete(() {
        _running.remove(callId);
      });

  Future<EnglishStatus> _ensure(int callId) async {
    if (!eligible(callId)) return EnglishStatus.notEligible;
    final have = store.turnsEn.forCall(callId);
    final missing = [
      for (final t in store.calls.turns(callId))
        if (!have.containsKey(t.idx))
          DigestTurn(idx: t.idx, speakerId: t.speakerId, startMs: t.tStartMs, endMs: t.tEndMs, text: t.textOriginal),
    ];
    if (missing.isEmpty) return EnglishStatus.ready;
    if (connectivity?.isOnline == false) return EnglishStatus.offline;
    var ok = true;
    for (final chunk in chunkForTranslation(missing)) {
      Map<int, String>? lines;
      try {
        lines = await runner.run(chunk);
      } catch (e) {
        log.log(_tag, LogLevel.warn, 'English transcript failed: ${e.runtimeType}');
        return EnglishStatus.failed;
      }
      if (lines == null) {
        log.log(_tag, LogLevel.warn, 'English transcript: no usable answer');
        ok = false;
        continue;
      }
      // Marked Private or erased while the model answered: nothing is kept.
      if (!eligible(callId)) return EnglishStatus.notEligible;
      store.turnsEn.save(callId, lines, procVersion: runner.version);
    }
    return ok ? EnglishStatus.ready : EnglishStatus.failed;
  }
}
