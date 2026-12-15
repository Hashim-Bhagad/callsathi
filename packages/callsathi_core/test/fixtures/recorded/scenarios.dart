/// The synthetic inputs behind the recorded fixtures (SPEC TD-21).
///
/// `tool/record_fixtures.dart` sends these to the real APIs once; the replay
/// tests in `test/recorded_fixtures_test.dart` rebuild the same inputs and
/// feed the recorded response bodies through the real adapters. Everything
/// here is made up: the demo tile-order call between Suresh (the User) and
/// Ramesh, and the demo "SBI head office" scam call from the launch video.
library;

import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/agent/prompt.dart';

/// Where the fixture JSON files live, relative to the package root.
const recordedDir = 'test/fixtures/recorded';

/// Fixed "now" for the Ask prompt: 15 Dec 2026, 10:00 local.
final int askNowMs = DateTime(2026, 12, 15, 10).millisecondsSinceEpoch;

const askQuestion = 'What rate per box did we agree for the 20 tile boxes?';

/// The first Ask round: system prompt, the question, the real tool list.
List<Map<String, dynamic>> askFirstMessages() => [
  {'role': 'system', 'content': askSystemPromptForFixtures()},
  {'role': 'user', 'content': askQuestion},
];

/// Kept in one place so the recorder and the tests send the same prompt.
String askSystemPromptForFixtures() => askSystemPrompt(nowMs: askNowMs);

/// A synthetic search_calls result (the shape of `CallHit.toToolJson`).
Map<String, Object?> askToolResult() => {
  'results': [
    {
      'passage_id': 88,
      'call_id': 12,
      'person': {'id': 7, 'name': 'Ramesh', 'role': 'tiles buyer'},
      'date': '2026-12-10',
      't_start_ms': 6400,
      'offset': '0:06',
      'rewrite_en': 'Ramesh wants 20 boxes at 450 rupees per box. Suresh confirms the order of 20 boxes at 450 rupees per box.',
      'text_original': 'Mujhe 20 box chahiye, 450 rupaye per box theek hai? Haan, rate 450 rupaye per box, 20 box ka order pakka.',
      'entities': [
        {'kind': 'quantity', 'raw_text': '20 box'},
        {'kind': 'amount', 'raw_text': '450 rupaye'},
      ],
    },
  ],
};

/// The second Ask round: the first round's assistant message exactly as
/// returned (history rule), one tool message per call, and no tools (as on
/// the agent's last round), so the model must answer.
List<Map<String, dynamic>> askSecondMessages(Map<String, dynamic> firstAssistant) {
  final calls = (firstAssistant['tool_calls'] as List?) ?? const [];
  return [
    ...askFirstMessages(),
    firstAssistant,
    for (final c in calls) {'role': 'tool', 'tool_call_id': (c as Map)['id'], 'content': jsonEncode(askToolResult())},
  ];
}

// --- Digest -----------------------------------------------------------------

/// 10 Dec 2026, 11:00 local.
final int digestCallStartMs = DateTime(2026, 12, 10, 11).millisecondsSinceEpoch;

const digestTurns = [
  DigestTurn(idx: 0, speakerId: 'SPEAKER_01', startMs: 0, endMs: 4880, text: 'Mujhe 20 box chahiye, 450 rupaye per box theek hai?'),
  DigestTurn(idx: 1, speakerId: 'SPEAKER_00', startMs: 5200, endMs: 11280, text: 'Haan, rate 450 rupaye per box, 20 box ka order pakka.'),
  DigestTurn(
    idx: 2,
    speakerId: 'SPEAKER_00',
    startMs: 11600,
    endMs: 17360,
    text: 'Haan, kal tak 20 box bhej dunga, aap 5000 advance bhej dena.',
  ),
  DigestTurn(idx: 3, speakerId: 'SPEAKER_01', startMs: 17700, endMs: 20660, text: 'Haan, main aaj shaam 5000 bhej dunga.'),
];

DigestInput digestInput() => DigestInput(
  callStartMs: digestCallStartMs,
  direction: CallDirection.incoming,
  turns: digestTurns,
  chunks: const [
    Chunk(idx: 0, turnFrom: 0, turnTo: 1, startMs: 0, endMs: 11280),
    Chunk(idx: 1, turnFrom: 2, turnTo: 3, startMs: 11600, endMs: 20660),
  ],
  userName: 'Suresh',
  userBusiness: 'tile shop',
  personName: 'Ramesh',
  personRole: 'tiles buyer',
  isSavedContact: true,
);

// --- Live check (scam confirmation) ------------------------------------------

const confirmUserName = 'Suresh';

const _scamLines = [
  'Hello, main SBI head office se bol raha hoon.',
  'Haan ji, boliye.',
  'Aapka KYC aaj expire ho raha hai, account block ho jayega.',
  'Accha, toh kya karna hoga?',
  'Abhi aapke phone pe ek OTP aayega, woh OTP bata dijiye.',
  'Main OTP kisi ko nahi batata. Main khud branch jaake baat karunga.',
];

List<TranscriptEvent> confirmSegments() => [
  for (final (i, t) in _scamLines.indexed)
    TranscriptEvent(text: t, startS: i * 4.0, endS: i * 4.0 + 3.5, isFinal: true, receivedAtMs: 1000 + i * 4000),
];

// --- Embeddings ---------------------------------------------------------------

final embedTexts = [
  EmbedText.query('What rate per box did we agree for the tiles?'),
  EmbedText.passage(
    callTitle: 'Call with Ramesh (tiles buyer, saved), 10 Dec 2026, incoming',
    rewriteEn: 'Ramesh wants 20 boxes at 450 rupees per box.',
    keywords: 'tiles, box, rate, price, order',
  ),
];

// --- Sarvam batch -----------------------------------------------------------

const sttLanguageCode = 'hi-IN';
const sttKeyterms = ['Ramesh', 'tiles', 'box'];

/// The upload file name the recorder used (also the key in `upload_urls`).
const sttFileName = 'call_fixture.wav';

// --- Files ------------------------------------------------------------------

/// Reads one recorded fixture: `{request, status, body}` (or a list of
/// those for multi-step flows).
Object? readFixture(String name) => jsonDecode(File('$recordedDir/$name').readAsStringSync());
