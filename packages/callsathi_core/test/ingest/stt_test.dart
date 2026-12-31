import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _output = {
  'diarized_transcript': {
    'entries': [
      {
        'transcript': 'Ramesh bhai, rate batao',
        'start_time_seconds': 0.0,
        'end_time_seconds': 2.5,
        'speaker_id': 'SPEAKER_00',
      },
      {'transcript': '   ', 'start_time_seconds': 2.5, 'end_time_seconds': 3.0, 'speaker_id': 'SPEAKER_01'},
      {
        'transcript': 'Barah hazaar, 20 box',
        'start_time_seconds': 3.1,
        'end_time_seconds': 5.25,
        'speaker_id': 'SPEAKER_01',
      },
    ],
  },
};

void main() {
  test('diarized entries become turns unchanged', () {
    final turns = parseDiarizedTranscript(_output);
    expect(turns, hasLength(2));
    expect(turns.first.text, 'Ramesh bhai, rate batao');
    expect(turns.first.speakerId, 'SPEAKER_00');
    expect(turns.last.startMs, 3100);
    expect(turns.last.endMs, 5250);
    expect(turns.last.text, 'Barah hazaar, 20 box');
  });

  test('create, upload through the signed URL, start, poll and download', () async {
    final seen = <http.Request>[];
    final client = MockClient((req) async {
      seen.add(req);
      final path = req.url.path;
      if (req.url.host == 'blob.example') {
        if (req.method == 'PUT') return http.Response('', 201);
        return http.Response(jsonEncode(_output), 200);
      }
      return switch (path) {
        '/speech-to-text/job/v1' => http.Response(jsonEncode({'job_id': 'job-9'}), 200),
        '/speech-to-text/job/v1/upload-files' => http.Response(
          jsonEncode({
            'upload_urls': {
              'call_1.m4a': {'file_url': 'https://blob.example/up/call_1.m4a?sig=1'},
            },
          }),
          200,
        ),
        '/speech-to-text/job/v1/job-9/start' => http.Response('{}', 200),
        '/speech-to-text/job/v1/job-9/status' => http.Response(jsonEncode({'job_state': 'Completed'}), 200),
        '/speech-to-text/job/v1/download-files' => http.Response(
          jsonEncode({
            'download_urls': {
              '0.json': {'file_url': 'https://blob.example/down/0.json?sig=2'},
            },
          }),
          200,
        ),
        _ => http.Response('not found', 404),
      };
    });
    final stt = SarvamBatchClient(
      apiKey: 'test-key',
      client: client,
      readFile: (path) async => Uint8List.fromList([1, 2, 3]),
    );

    final id = await stt.createJob(languageCode: 'hi-IN', keyterms: ['Ramesh', 'OTP']);
    expect(id, 'job-9');
    final create = seen.first;
    expect(create.headers['api-subscription-key'], 'test-key');
    final params = (jsonDecode(create.body) as Map)['job_parameters'] as Map;
    expect(params['model'], 'saaras:v4');
    expect(params['mode'], 'codemix');
    expect(params['with_diarization'], true);
    expect(params['num_speakers'], 2);
    expect(params['keyterms'], ['Ramesh', 'OTP']);

    await stt.upload(id, '/private/audio/call_1.m4a');
    final put = seen.firstWhere((r) => r.method == 'PUT');
    expect(put.url.toString(), 'https://blob.example/up/call_1.m4a?sig=1');
    expect(put.bodyBytes, [1, 2, 3]);
    expect(put.headers.containsKey('api-subscription-key'), isFalse); // the key never goes to the blob host
    expect(put.headers['x-ms-blob-type'], 'BlockBlob');
    expect(put.headers['content-type'], 'audio/mp4');

    await stt.start(id);
    expect((await stt.status(id)).state, SttJobState.completed);
    final turns = await stt.download(id);
    expect(turns.map((t) => t.text), ['Ramesh bhai, rate batao', 'Barah hazaar, 20 box']);
  });

  test('status values map to job states; 429 and 5xx are retryable, 401 is not', () async {
    var body = <String, Object?>{'job_state': 'Running'};
    var code = 200;
    final stt = SarvamBatchClient(apiKey: 'k', client: MockClient((_) async => http.Response(jsonEncode(body), code)));
    expect((await stt.status('j')).state, SttJobState.running);
    body = {'job_state': 'Accepted'};
    expect((await stt.status('j')).state, SttJobState.pending);
    body = {'job_state': 'Failed', 'error_message': 'bad audio'};
    final failed = await stt.status('j');
    expect(failed.state, SttJobState.failed);
    expect(failed.error, 'bad audio');

    code = 429;
    await expectLater(stt.status('j'), throwsA(isA<ApiError>().having((e) => e.retryable, 'retryable', isTrue)));
    code = 503;
    await expectLater(stt.status('j'), throwsA(isA<ApiError>().having((e) => e.retryable, 'retryable', isTrue)));
    code = 401;
    await expectLater(stt.status('j'), throwsA(isA<ApiError>().having((e) => e.retryable, 'retryable', isFalse)));
  });

  test('the output file named by status is the one downloaded', () async {
    final asked = <Object?>[];
    final stt = SarvamBatchClient(
      apiKey: 'k',
      client: MockClient((req) async {
        if (req.url.host == 'blob.example') return http.Response(jsonEncode(_output), 200);
        if (req.url.path.endsWith('/status')) {
          return http.Response(
            jsonEncode({
              'job_state': 'Completed',
              'job_details': [
                {
                  'inputs': [
                    {'file_name': 'call_1.m4a', 'file_id': 'f1'},
                  ],
                  'outputs': [
                    {'file_name': 'call_1.json', 'file_id': 'o1'},
                  ],
                  'state': 'Success',
                },
              ],
            }),
            200,
          );
        }
        final files = (jsonDecode(req.body) as Map)['files'];
        asked.add(files);
        return http.Response(
          jsonEncode({
            'download_urls': {
              'call_1.json': {'file_url': 'https://blob.example/down/call_1.json?sig=3'},
            },
          }),
          200,
        );
      }),
    );
    expect((await stt.status('job-1')).state, SttJobState.completed);
    expect(await stt.download('job-1'), hasLength(2));
    expect(asked, [
      ['call_1.json'],
    ]);
  });

  test('a job that completes with its only file failed is a failure, with the file error', () async {
    final stt = SarvamBatchClient(
      apiKey: 'k',
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'job_state': 'Completed',
            'error_message': '',
            'successful_files_count': 0,
            'failed_files_count': 1,
            'job_details': [
              {
                'inputs': [
                  {'file_name': 'call_1.m4a', 'file_id': 'f1'},
                ],
                'outputs': <Object>[],
                'state': 'API Error',
                'error_message': 'audio too short',
              },
            ],
          }),
          200,
        ),
      ),
    );
    final s = await stt.status('job-2');
    expect(s.state, SttJobState.failed);
    expect(s.error, 'audio too short');
  });

  test('a transcript with no diarized entries is kept as one turn', () {
    final turns = parseDiarizedTranscript({'transcript': ' Haan ji, kal milte hain. ', 'language_code': 'hi-IN'});
    expect(turns, hasLength(1));
    expect(turns.single.text, 'Haan ji, kal milte hain.');
    expect(turns.single.speakerId, isNull);
    expect(parseDiarizedTranscript({'transcript': '  '}), isEmpty);
  });

  group('a slow uplink', () {
    /// Answers the upload after [upload]; the rest at once.
    (SarvamBatchClient, List<http.Abortable>) slow(Duration upload, {required Duration limit}) {
      final sent = <http.Abortable>[];
      final client = MockClient.streaming((req, body) async {
        if (req.method == 'PUT') {
          sent.add(req as http.Abortable);
          await body.drain<void>();
          await Future<void>.delayed(upload);
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({'upload_urls': {'a.wav': {'file_url': 'https://blob.example/a.wav'}}}))),
          200,
        );
      });
      return (SarvamBatchClient(apiKey: 'k', client: client, timeout: const Duration(milliseconds: 50), uploadTimeout: limit), sent);
    }

    late String wav;
    setUp(() {
      final dir = Directory.systemTemp.createTempSync('stt_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      wav = '${dir.path}/a.wav';
      File(wav).writeAsBytesSync([1, 2, 3]);
    });

    test('the audio may take longer than the other requests', () async {
      final (stt, _) = slow(const Duration(milliseconds: 200), limit: const Duration(seconds: 10));
      await stt.upload('j', wav);
    });

    test('an upload that is too late is stopped, so the next try has the uplink', () async {
      final (stt, sent) = slow(const Duration(milliseconds: 200), limit: const Duration(milliseconds: 50));
      await expectLater(stt.upload('j', wav), throwsA(isA<ApiTimeout>()));
      await sent.single.abortTrigger!.timeout(const Duration(seconds: 1));
    });
  });
}
