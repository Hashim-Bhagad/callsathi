/// Hands-free Ask (SPEC story 77, FINAL_PLAN section 8 "Voice questions"):
/// the User speaks a question in any language, Sarvam returns it in English
/// (`saaras:v4`, `mode=translate`, clips up to 30 s), the Ask agent answers,
/// and [spokenAnswer] turns the answer into a short line for text-to-speech.
///
/// Voice never confirms anything: drafts are read out as "check the screen",
/// because every draft needs the confirm tap (SPEC story 75).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../ports/ports.dart';
import 'agent.dart';
import 'guardrails.dart';

/// A spoken question, already in English.
class VoiceQuestion {
  const VoiceQuestion({required this.english, this.sourceLanguage});

  /// The question in English (Sarvam's translate output).
  final String english;

  /// BCP-47 code Sarvam detected for the speech, such as `hi-IN`.
  final String? sourceLanguage;

  bool get isEmpty => english.trim().isEmpty;
}

/// Speech in any supported Indian language (or English) to English text.
abstract interface class SpeechToEnglish {
  /// [audio] is a complete file (WAV or M4A) of at most [maxClip].
  Future<VoiceQuestion> translate(Uint8List audio, {required String filename});
}

/// The longest clip the sync REST endpoint accepts.
const Duration maxVoiceClip = Duration(seconds: 30);

/// Sarvam's sync speech-to-text in translate mode:
/// `POST https://api.sarvam.ai/speech-to-text` (multipart: `file`, `model`,
/// `mode`), response `{transcript, language_code}`. Checked against
/// docs.sarvam.ai (REST API guide) on 2026-12-15.
class SarvamTranslateClient implements SpeechToEnglish {
  SarvamTranslateClient({
    required this._apiKey,
    http.Client? client,
    this.baseUrl = 'https://api.sarvam.ai',
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client();

  final String _apiKey;
  final http.Client _client;
  final String baseUrl;
  final Duration timeout;

  static const model = 'saaras:v4';

  @override
  Future<VoiceQuestion> translate(Uint8List audio, {required String filename}) async {
    if (audio.isEmpty) return const VoiceQuestion(english: '');
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl/speech-to-text'))
      ..headers['api-subscription-key'] = _apiKey
      ..fields['model'] = model
      ..fields['mode'] = 'translate'
      ..files.add(http.MultipartFile.fromBytes('file', audio, filename: filename));
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(req).timeout(timeout)).timeout(timeout);
    } on TimeoutException {
      throw ApiTimeout('voice question');
    } on http.ClientException catch (e) {
      throw ApiError(0, 'voice question: ${e.message}', retryable: true);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiError(res.statusCode, 'voice question failed', retryable: res.statusCode == 429 || res.statusCode >= 500);
    }
    final j = (jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast<String, dynamic>();
    return VoiceQuestion(english: ((j['transcript'] as String?) ?? '').trim(), sourceLanguage: j['language_code'] as String?);
  }

  void close() => _client.close();
}

/// The answer as one short line for text-to-speech.
///
/// - Citations are spoken once at the end as "From Raju's call on 3 Dec."
///   rather than inline, so the answer itself stays easy to follow.
/// - A number no Passage supports is followed by "unverified".
/// - Drafts are never confirmed by voice: "I drafted a task. Check the screen
///   to confirm."
/// - Not found, offline and fallback answers say so plainly and point to the
///   screen, because their content is a list of cards.
String spokenAnswer(AskAnswer a, {int maxChars = 420}) {
  switch (a.outcome) {
    case AskOutcome.notFound:
      final who = _names(a.sources.map((s) => s.personName));
      final none = a.text == AskAnswer.notFoundAnywhereText ? a.text : AskAnswer.notFoundText;
      return who.isEmpty
          ? '$none.'
          : "$none. The closest matches are calls with $who, on the screen.";
    case AskOutcome.offline:
      return "You're offline. I've put keyword matches on the screen.";
    case AskOutcome.fallback:
      return 'That took too long. The closest matches are on the screen.';
    case AskOutcome.declined:
      return a.text;
    case AskOutcome.answered:
      break;
  }
  final body = StringBuffer();
  if (a.parts.isEmpty) {
    body.write(a.text);
  } else {
    for (final p in a.parts) {
      switch (p) {
        case TextPart(:final text):
          body.write(text);
        case UnverifiedNumberPart(:final text):
          body.write('$text, unverified,');
        case CitationPart():
          break; // Spoken once at the end.
      }
    }
  }
  var line = _tidy(body.toString());
  final cited = <String>[];
  for (final c in a.citations) {
    final who = c.personName;
    if (who == null || who.isEmpty) continue;
    final what = c.message == null ? 'call' : '${c.message!.app.label} message';
    final s = c.dateLabel == null ? "$who's $what" : "$who's $what on ${c.dateLabel}";
    if (!cited.contains(s)) cited.add(s);
    if (cited.length == 2) break;
  }
  final tail = <String>[
    if (cited.isNotEmpty) 'From ${cited.join(' and ')}.',
    if (a.drafts.isNotEmpty) a.drafts.length == 1 ? 'I drafted one. Check the screen to confirm.' : 'I drafted ${a.drafts.length}. Check the screen to confirm.',
  ].join(' ');
  final room = maxChars - (tail.isEmpty ? 0 : tail.length + 1);
  if (line.length > room) line = _clip(line, room);
  return tail.isEmpty ? line : '$line $tail';
}

String _names(Iterable<String?> names) {
  final seen = <String>[];
  for (final n in names) {
    if (n == null || n.isEmpty || seen.contains(n)) continue;
    seen.add(n);
    if (seen.length == 2) break;
  }
  return seen.join(' and ');
}

/// Collapses whitespace, drops markdown marks and fixes ", ." left by tags.
String _tidy(String s) => s
    .replaceAll(RegExp(r'[*_`#>\[\]]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAllMapped(RegExp(r',\s*([.?!])'), (m) => m[1]!)
    .replaceAll(RegExp(r',\s*$'), '')
    .replaceAllMapped(RegExp(r'\s+([,.?!])'), (m) => m[1]!)
    .trim();

/// Cuts at the last sentence end before [max], else at a word boundary.
String _clip(String s, int max) {
  if (max <= 0) return '';
  final cut = s.substring(0, max);
  final end = cut.lastIndexOf(RegExp(r'[.?!]\s'));
  if (end > max ~/ 2) return cut.substring(0, end + 1);
  final space = cut.lastIndexOf(' ');
  return '${(space > 0 ? cut.substring(0, space) : cut).trimRight()}…';
}
