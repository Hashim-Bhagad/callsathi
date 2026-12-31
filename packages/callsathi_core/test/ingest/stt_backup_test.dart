import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'harness.dart';

AfterCallPipeline _pipeline(Harness h, SttBackup backup) => AfterCallPipeline(
  store: h.store,
  recordings: h.recordings,
  stt: h.stt,
  sttBackup: backup,
  llm: h.llm,
  embeddings: h.embeddings,
  vectors: h.vectors,
  connectivity: h.connectivity,
  notifier: h.notifier,
  widget: h.widget,
  files: h.files,
  log: h.log,
);

void main() {
  group('verbose transcript', () {
    test('labelled segments become turns', () {
      final turns = parseVerboseTranscript({
        'text': 'a b',
        'segments': [
          {'start': 0.12, 'end': 1.5, 'text': ' Haan bolo ', 'speaker': 0},
          {'start': 1.5, 'end': 1.6, 'text': ' ', 'speaker': 0},
          {'start': 2, 'end': 3, 'text': 'Kal aaunga', 'speaker': 1},
        ],
        'words': [
          {'word': 'Haan', 'start': 0.12, 'end': 0.5, 'speaker': 0},
        ],
      });
      expect(turns.map((t) => (t.speakerId, t.startMs, t.endMs, t.text)), [
        ('0', 120, 1500, 'Haan bolo'),
        ('1', 2000, 3000, 'Kal aaunga'),
      ]);
    });

    test('labelled words become turns, split at a new speaker and at a long silence', () {
      Map<String, Object> word(String w, double start, double end, int speaker) => {
        'word': w,
        'start': start,
        'end': end,
        'speaker': speaker,
      };
      final turns = parseVerboseTranscript({
        'segments': [
          {'start': 0, 'end': 9, 'text': 'everything'},
        ],
        'words': [
          word('Haan', 0.1, 0.4, 0),
          word('bolo', 0.5, 0.9, 0),
          word('Kal', 1.0, 1.2, 1),
          word('aaunga', 1.3, 1.9, 1),
          word('pakka', 4.0, 4.5, 1),
        ],
      });
      expect(turns.map((t) => (t.speakerId, t.startMs, t.endMs, t.text)), [
        ('0', 100, 900, 'Haan bolo'),
        ('1', 1000, 1900, 'Kal aaunga'),
        ('1', 4000, 4500, 'pakka'),
      ]);
    });

    test('text alone is kept as one turn without a speaker', () {
      expect(parseVerboseTranscript({'text': 'Haan'}).single.speakerId, isNull);
      expect(parseVerboseTranscript({'text': ' '}), isEmpty);
    });
  });

  group('client', () {
    late Directory dir;
    late File audio;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('stt_backup');
      audio = File('${dir.path}/call_1.wav')..writeAsBytesSync(List.generate(100001, (i) => i % 251));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    SttBackupClient client(MockClientHandler answer) =>
        SttBackupClient(apiKey: 'app-token', baseUrl: 'https://proxy.example', client: MockClient(answer));

    test('sends the recording as base64 with the names in a header', () async {
      late http.Request sent;
      final turns = await client((r) async {
        sent = r;
        return http.Response(jsonEncode({'text': 'Haan'}), 200);
      }).transcribe(audio.path, keyterms: ['रमेश', 'Tiles']);
      expect(turns.single.text, 'Haan');
      expect(sent.url.toString(), 'https://proxy.example/speech-to-text/backup/1');
      expect(sent.headers['api-subscription-key'], 'app-token');
      expect(jsonDecode(Uri.decodeComponent(sent.headers['x-stt-options']!)), {
        'format': 'wav',
        'keyterms': ['रमेश', 'Tiles'],
      });
      expect(base64.decode(sent.body), audio.readAsBytesSync());
      expect(sent.contentLength, sent.body.length);
    });

    test('asks the second model when the first fails, then gives up', () async {
      final paths = <String>[];
      final ok = client((r) async {
        paths.add(r.url.path);
        return r.url.path.endsWith('1') ? http.Response('', 502) : http.Response(jsonEncode({'text': 'Haan'}), 200);
      });
      expect(await ok.transcribe(audio.path, keyterms: []), hasLength(1));
      expect(paths, ['/speech-to-text/backup/1', '/speech-to-text/backup/2']);
      final down = client((_) async => http.Response('', 503));
      await expectLater(
        down.transcribe(audio.path, keyterms: []),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 503)),
      );
    });

    test('a recording it cannot take is not sent', () async {
      final none = client((_) async => fail('sent'));
      final amr = File('${dir.path}/call_2.amr')..writeAsBytesSync([1]);
      await expectLater(none.transcribe(amr.path, keyterms: []), throwsA(isA<ApiError>()));
      final long = File('${dir.path}/call_3.wav');
      long.openSync(mode: FileMode.write)
        ..truncateSync(SttBackupClient.maxBytes + 1)
        ..closeSync();
      await expectLater(none.transcribe(long.path, keyterms: []), throwsA(isA<ApiError>()));
    });
  });

  group('pipeline', () {
    Future<(Harness, int)> call() async {
      final h = Harness();
      final id = (await h.hangUp(contact: rameshContact, durationS: 60))!;
      h.dialerFile(durationS: 63);
      h.llm.enqueueJson(standardDigest());
      return (h, id);
    }

    test('is not used while Sarvam works', () async {
      final (h, id) = await call();
      final backup = FakeSttBackup(turns: standardTurns);
      await h.runUntilIdle(on: _pipeline(h, backup));
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(backup.paths, isEmpty);
    });

    test('takes the Call at once when Sarvam refuses the key', () async {
      final (h, id) = await call();
      h.stt.failNext('create', ApiError(403, 'no'), times: 99);
      final backup = FakeSttBackup(turns: standardTurns);
      await h.runUntilIdle(on: _pipeline(h, backup));
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(backup.paths, [h.call(id).audioPath]);
      expect(h.count('turn'), standardTurns.length);
    });

    test('takes the Call on the second failure when Sarvam is busy or out of credit', () async {
      final (h, id) = await call();
      h.stt.failNext('create', ApiError(429, 'no', retryable: true), times: 1);
      final backup = FakeSttBackup(turns: standardTurns);
      final p = _pipeline(h, backup);
      await h.runUntilIdle(on: p);
      expect(backup.paths, isEmpty, reason: 'one failure is retried on Sarvam');
      expect(h.call(id).ingestState, IngestState.indexed);

      final (h2, id2) = await call();
      h2.stt.failNext('upload', ApiTimeout('upload'), times: 99);
      await h2.runUntilIdle(on: _pipeline(h2, backup));
      expect(backup.paths, hasLength(1));
      expect(h2.call(id2).ingestState, IngestState.indexed);
    });

    test('takes the Call when the Sarvam job fails', () async {
      final (h, id) = await call();
      h.stt.statuses.add(SttJobState.failed);
      final backup = FakeSttBackup(turns: standardTurns);
      await h.runUntilIdle(on: _pipeline(h, backup));
      expect(backup.paths, hasLength(1));
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('when it fails too, the Call ends as it does without a backup', () async {
      final (h, id) = await call();
      h.stt.failNext('create', ApiError(403, 'no'), times: 99);
      await h.runUntilIdle(on: _pipeline(h, FakeSttBackup(error: ApiError(503, 'no'))));
      expect(h.call(id).ingestState, IngestState.failed);
      expect(h.log.lines.join(), isNot(contains('bhai')));
    });

    test('two unrelated failures separated by a good poll do not trigger the backup', () async {
      final (h, id) = await call();
      // Poll 1 fails (timeout) -> retry succeeds (running) -> next poll fails once -> next retry completes.
      var statusCalls = 0;
      final flaky = _FlakyPollStt(
        turns: standardTurns,
        onStatus: () {
          statusCalls++;
          if (statusCalls == 1) throw ApiTimeout('blip 1');
          if (statusCalls == 2) return const SttJobStatus(SttJobState.running);
          if (statusCalls == 3) throw ApiTimeout('blip 2');
          return const SttJobStatus(SttJobState.completed);
        },
      );
      final backup = FakeSttBackup(turns: const [SttTurn(speakerId: '0', startMs: 0, endMs: 1000, text: 'from backup')]);
      final p = AfterCallPipeline(
        store: h.store,
        recordings: h.recordings,
        stt: flaky,
        sttBackup: backup,
        llm: h.llm,
        embeddings: h.embeddings,
        vectors: h.vectors,
        connectivity: h.connectivity,
        notifier: h.notifier,
        widget: h.widget,
        files: h.files,
        log: h.log,
      );
      await h.runUntilIdle(on: p);
      expect(backup.paths, isEmpty, reason: 'Sarvam worked between the two blips');
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(h.store.calls.turns(id).first.textOriginal, standardTurns.first.text);

      // A job that never finishes still ends, also when every other poll fails.
      final (h3, id3) = await call();
      var asked = 0;
      final stuck = _FlakyPollStt(
        turns: standardTurns,
        onStatus: () => (++asked).isOdd ? throw ApiTimeout('blip') : const SttJobStatus(SttJobState.running),
      );
      final p3 = AfterCallPipeline(
        store: h3.store, recordings: h3.recordings, stt: stuck, llm: h3.llm, embeddings: h3.embeddings, //
        vectors: h3.vectors, connectivity: h3.connectivity, notifier: h3.notifier, widget: h3.widget, files: h3.files,
      );
      for (var i = 0; i < 10; i++) {
        await h3.runUntilIdle(on: p3, limit: const Duration(days: 1));
      }
      expect(h3.call(id3).ingestState, IngestState.failed);
      expect(asked, lessThanOrEqualTo(2 * 720));
      expect(h3.store.jobs.nextRunAt(), isNull);

      // Nearest case that must not change: two consecutive poll failures still use the backup.
      final (h2, id2) = await call();
      h2.stt.failNext('status', ApiTimeout('down'), times: 99);
      final backup2 = FakeSttBackup(turns: standardTurns);
      await h2.runUntilIdle(on: _pipeline(h2, backup2));
      expect(backup2.paths, hasLength(1));
      expect(h2.call(id2).ingestState, IngestState.indexed);
    });
  });
}

class _FlakyPollStt extends FakeSttBatch {
  _FlakyPollStt({required super.turns, required this.onStatus});
  final SttJobStatus Function() onStatus;

  @override
  Future<SttJobStatus> status(String jobId) async => onStatus();
}
