/// The draft summary from live text (SPEC story 63, FINAL_PLAN "Draft
/// summary"). For a streamed call, one fast request on the live text right
/// after hang-up gives the User up to three lines within seconds. The call is
/// marked `summary_is_draft = 1` until the diarized digest replaces it
/// (`commit.dart` writes the full summary and clears the flag).
///
/// Live text has no speaker labels and may mishear, so a line is kept only
/// when every number in it appears in the live text.
library;

import 'dart:convert';

import '../dto/enums.dart';
import '../llm/fireworks.dart' show FireworksModels, decodeJsonContent;
import '../memory/database.dart';
import '../ports/ports.dart';

class LiveDraftSummarizer {
  LiveDraftSummarizer(this.llm, {this.model = FireworksModels.deepseekFlash, this.timeout = const Duration(seconds: 10), this.log = const NullLog()});
  final LlmClient llm;
  final String model;

  /// The whole draft must land within 10 s of hang-up.
  final Duration timeout;
  final Log log;

  static const maxLines = 3;
  static const maxLineChars = 160;

  /// Live text sent to the model, from the start of the call.
  static const maxInputChars = 6000;

  /// Up to [maxLines] lines, or null when there is nothing safe to show
  /// (no text, offline, a timeout or an answer that fails the checks).
  Future<List<String>?> run({
    required List<String> segments,
    required CallDirection direction,
    String? personName,
    String? userName,
  }) async {
    final text = segments.map((s) => s.trim()).where((s) => s.isNotEmpty).join('\n');
    if (text.isEmpty) return null;
    final input = text.length > maxInputChars ? text.substring(0, maxInputChars) : text;
    try {
      final res = await llm.chat(
        model: model,
        messages: [
          {'role': 'system', 'content': _system(userName)},
          {
            'role': 'user',
            'content': jsonEncode({
              'direction': direction.wire,
              'other_party': ?personName,
              'live_text': input,
            }),
          },
        ],
        jsonSchema: _schema,
        schemaName: 'draft_summary',
        temperature: 0.1,
        reasoningEffort: 'low',
        timeout: timeout,
      ).timeout(timeout);
      final lines = parseDraftLines(res.content);
      final kept = linesBackedBy(lines, input);
      log.log('CallSathiDraft', LogLevel.debug, 'live draft: ${lines.length} lines, ${kept.length} kept');
      return kept.isEmpty ? null : kept;
    } on Object catch (e) {
      log.log('CallSathiDraft', LogLevel.debug, 'live draft skipped: ${e.runtimeType}');
      return null;
    }
  }

  static String _system(String? userName) => [
        'You write a quick draft summary of a phone call for the User${userName == null || userName.trim().isEmpty ? '' : ' (${userName.trim()})'}.',
        'The input is live speech-to-text. It has no speaker labels, may have errors, and may mix Hindi and English.',
        'Write at most three short plain English lines: who and what, any amount or date as said, and what happens next.',
        'Write a number in digits only if the text has it in digits; otherwise use the words from the text.',
        'If it is unclear who said something, do not say who. Never add anything that is not in the text.',
        'Return JSON: {"summary_en": ["line", ...]}.',
      ].join('\n');

  static const Map<String, dynamic> _schema = {
    'type': 'object',
    'properties': {
      'summary_en': {
        'type': 'array',
        'items': {'type': 'string'},
        'maxItems': maxLines,
      },
    },
    'required': ['summary_en'],
    'additionalProperties': false,
  };
}

/// The model's lines, trimmed, at most [LiveDraftSummarizer.maxLines], each
/// cut at a word to [LiveDraftSummarizer.maxLineChars].
List<String> parseDraftLines(String? content) {
  if (content == null) return const [];
  final Object? j;
  try {
    // Tolerates a ```json fence, as the digest does.
    j = decodeJsonContent(content);
  } on Object {
    return const [];
  }
  final raw = j is Map ? j['summary_en'] : null;
  if (raw is! List) return const [];
  final out = <String>[];
  for (final l in raw) {
    if (l is! String) continue;
    var s = l.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (s.isEmpty) continue;
    if (s.length > LiveDraftSummarizer.maxLineChars) {
      final cut = s.lastIndexOf(' ', LiveDraftSummarizer.maxLineChars - 1);
      s = '${s.substring(0, cut > 40 ? cut : LiveDraftSummarizer.maxLineChars - 1)}…';
    }
    out.add(s);
    if (out.length == LiveDraftSummarizer.maxLines) break;
  }
  return out;
}

/// The [lines] whose every number appears in [source] (commas ignored,
/// Devanagari digits read as ASCII).
List<String> linesBackedBy(List<String> lines, String source) {
  final known = _numbers(source);
  return [for (final l in lines) if (_numbers(l).every(known.contains)) l];
}

final _number = RegExp(r'\d[\d,]*(?:\.\d+)?');

Set<String> _numbers(String s) {
  final ascii = s.replaceAllMapped(RegExp('[०-९]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0966}');
  return {
    for (final m in _number.allMatches(ascii))
      m[0]!.replaceAll(',', '').replaceFirst(RegExp(r'\.0+$'), ''),
  };
}

/// Writes the draft unless a summary is already there (the diarized digest
/// won the race, or the call was reprocessed). Returns whether it wrote.
bool writeDraftSummary(MemoryDatabase m, int callId, List<String> lines) {
  if (lines.isEmpty) return false;
  m.db.execute(
    'UPDATE call SET summary_en = ?, summary_is_draft = 1 WHERE id = ? AND summary_en IS NULL',
    [jsonEncode(lines), callId],
  );
  return m.db.updatedRows > 0;
}
