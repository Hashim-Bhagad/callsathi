import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

CitationChip _chip(String who, String date) =>
    CitationChip(kind: CitationKind.passage, id: 1, label: '$who · $date · 02:14', personName: who, dateLabel: date);

void main() {
  group('SarvamTranslateClient', () {
    test('sends saaras:v4 in translate mode as multipart and returns the English transcript', () async {
      late http.BaseRequest seen;
      late String body;
      final client = MockClient((req) async {
        seen = req;
        body = req.body;
        return http.Response(jsonEncode({'transcript': ' What did the tile guy quote? ', 'language_code': 'hi-IN'}), 200);
      });
      final sarvam = SarvamTranslateClient(apiKey: 'k', client: client);
      final q = await sarvam.translate(Uint8List.fromList([1, 2, 3]), filename: 'q.m4a');
      expect(seen.url.toString(), 'https://api.sarvam.ai/speech-to-text');
      expect(seen.headers['api-subscription-key'], 'k');
      expect(seen.headers['content-type'], startsWith('multipart/form-data'));
      expect(body, contains('name="model"'));
      expect(body, contains('saaras:v4'));
      expect(body, contains('name="mode"'));
      expect(body, contains('translate'));
      expect(body, contains('filename="q.m4a"'));
      expect(q.english, 'What did the tile guy quote?');
      expect(q.sourceLanguage, 'hi-IN');
    });

    test('an empty clip never reaches the network', () async {
      var calls = 0;
      final sarvam = SarvamTranslateClient(apiKey: 'k', client: MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      }));
      expect((await sarvam.translate(Uint8List(0), filename: 'q.wav')).isEmpty, isTrue);
      expect(calls, 0);
    });

    test('a 5xx is retryable, a 400 is not', () async {
      Future<Object?> err(int code) async {
        final s = SarvamTranslateClient(apiKey: 'k', client: MockClient((_) async => http.Response('{}', code)));
        try {
          await s.translate(Uint8List.fromList([1]), filename: 'q.wav');
          return null;
        } catch (e) {
          return e;
        }
      }

      expect(await err(503), isA<ApiError>().having((e) => e.retryable, 'retryable', isTrue));
      expect(await err(400), isA<ApiError>().having((e) => e.retryable, 'retryable', isFalse));
    });
  });

  group('spokenAnswer', () {
    test('reads the answer, tags unverified numbers and names the sources once at the end', () {
      final a = AskAnswer(
        outcome: AskOutcome.answered,
        text: 'Ramesh quoted ₹45 a square foot [unverified: ₹45].',
        parts: [
          const TextPart('Ramesh quoted '),
          const UnverifiedNumberPart('₹45'),
          const TextPart(' a square foot '),
          CitationPart(_chip('Ramesh Tiles', '3 Dec')),
          const TextPart('.'),
        ],
        citations: [_chip('Ramesh Tiles', '3 Dec'), _chip('Ramesh Tiles', '3 Dec')],
      );
      expect(spokenAnswer(a), "Ramesh quoted ₹45, unverified, a square foot. From Ramesh Tiles's call on 3 Dec.");
    });

    test('drafts are never confirmed by voice', () {
      final a = AskAnswer(
        outcome: AskOutcome.answered,
        text: 'You owe Raju 20 boxes by Friday.',
        drafts: const [TaskDraft(promiseId: 1, title: 'Send 20 boxes', personName: 'Raju')],
      );
      expect(spokenAnswer(a), 'You owe Raju 20 boxes by Friday. I drafted one. Check the screen to confirm.');
    });

    test('not found and offline answers point to the screen', () {
      expect(spokenAnswer(const AskAnswer(outcome: AskOutcome.notFound, text: '')), "I couldn't find that in your calls.");
      expect(spokenAnswer(const AskAnswer(outcome: AskOutcome.offline, text: '', offline: true)), contains('offline'));
    });

    test('long answers are cut at a sentence end and keep the source', () {
      final long = List.filled(40, 'The parcel is at the post office.').join(' ');
      final s = spokenAnswer(AskAnswer(outcome: AskOutcome.answered, text: long, citations: [_chip('Raju', '2 Dec')]));
      expect(s.length, lessThanOrEqualTo(420));
      expect(s, endsWith("From Raju's call on 2 Dec."));
      expect(s, contains('post office. From'));
    });
  });
}
