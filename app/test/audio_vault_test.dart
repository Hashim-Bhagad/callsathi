import 'dart:async';
import 'dart:io';

import 'package:callsathi/data/core_services.dart';
import 'package:callsathi/platform/adapters/recording_source.dart';
import 'package:callsathi/platform/adapters/secret_store.dart';
import 'package:callsathi/platform/adapters/vault_stt.dart';
import 'package:callsathi/platform/audio_clip.dart';
import 'package:callsathi/platform/audio_vault.dart';
import 'package:callsathi/platform/locked_audio.dart';
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnusedPrefs implements SharedPreferencesAsync {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('No folder query expected');
}

class _InspectUpload extends fx.FakeSttBatch {
  _InspectUpload(this.expected);
  final Uint8List expected;

  @override
  Future<void> upload(String jobId, String filePath) async {
    expect(filePath, endsWith('.m4a'));
    expect(await File(filePath).readAsBytes(), expected);
    await super.upload(jobId, filePath);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory base;
  late Directory audio;
  late Directory cache;
  late AudioVault vault;
  late File dialer;
  late DeviceRecordingSource recordings;

  Uint8List bytes(int length) => Uint8List.fromList(List.generate(length, (i) => (37 * i + 1) % 256));

  setUp(() async {
    base = await Directory.systemTemp.createTemp('vault_test_');
    audio = await Directory('${base.path}/audio').create();
    cache = await Directory('${base.path}/cache').create();
    dialer = File('${base.path}/original.m4a');
    vault = AudioVault(key: () async => bytes(32), directory: () async => audio, cache: () async => cache);
    recordings = DeviceRecordingSource(vault: vault, prefs: _UnusedPrefs());
  });

  tearDown(() async => base.delete(recursive: true));

  Future<String> save(List<int> data, {String name = 'call_1.m4a'}) async {
    await dialer.writeAsBytes(data);
    return recordings.copyToPrivate('file:${dialer.path}', fileName: name);
  }

  Future<Uint8List> read(String path) => vault.withPlaintext(path, (plain) => File(plain).readAsBytes());

  test('bootstrap stores an independent 256-bit audio key for all engines', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final app = KeystoreSecretStore();
    await expectLater(KeystoreSecretStore().audioKey(), throwsStateError);
    await app.ensureKeys();
    final key = await app.audioKey();
    expect(key, hasLength(32));
    expect(key, isNot(equals(await app.databaseKey())));
    expect(key, isNot(equals(await app.privateNumberKey())));
    expect(await KeystoreSecretStore().audioKey(), key);
  });

  for (final length in [0, 13, AudioVault.chunkSize, 2 * AudioVault.chunkSize + 17]) {
    test('private copy round-trips $length bytes and leaves the original alone', () async {
      final data = bytes(length);
      final path = await save(data);
      final sealed = await File(path).readAsBytes();
      expect(sealed.take(4), 'CSA1'.codeUnits);
      expect(sealed, isNot(equals(data)));
      expect(await read(path), data);
      expect(cache.listSync(), isEmpty);
      expect(await dialer.readAsBytes(), data);
    });
  }

  test('each byte is protected including the magic, flags, file ID, nonce and tag', () async {
    final path = await save(bytes(11));
    final file = File(path);
    final sealed = await file.readAsBytes();
    for (var i = 0; i < sealed.length; i++) {
      sealed[i] ^= 1;
      await file.writeAsBytes(sealed);
      await expectLater(
        vault.withPlaintext(path, (_) async => fail('Released corrupt audio')),
        throwsA(isA<AudioIntegrityException>()),
        reason: 'byte $i',
      );
      sealed[i] ^= 1;
      expect(cache.listSync(), isEmpty);
    }
    await file.writeAsBytes(sealed);
    final wrongKey = AudioVault(key: () async => Uint8List(32), cache: () async => cache);
    await expectLater(wrongKey.withPlaintext(path, (_) async => fail('Wrong key')), throwsA(isA<AudioIntegrityException>()));
    expect(cache.listSync(), isEmpty);
  });

  test('reordered, spliced, shortened and extended records never reach an uploader', () async {
    const header = 21;
    const record = AudioVault.chunkSize + 28;
    final data = bytes(2 * AudioVault.chunkSize + 19);
    final path = await save(data);
    final file = File(path);
    final sealed = await file.readAsBytes();
    final other = await File(await save(data, name: 'call_2.m4a')).readAsBytes();
    final first = sealed.sublist(header, header + record);
    final second = sealed.sublist(header + record, header + 2 * record);
    final last = sealed.sublist(header + 2 * record);
    final fake = fx.FakeSttBatch();
    final stt = VaultStt(fake, vault);
    for (final corrupt in <List<int>>[
      [],
      sealed.sublist(0, 3),
      sealed.sublist(0, header),
      sealed.sublist(0, header + 2 * record),
      sealed.sublist(0, sealed.length - 1),
      [...sealed.take(header), ...second, ...first, ...last],
      [...sealed.take(header), ...first, ...other.sublist(header + record)],
      [...sealed, 0],
    ]) {
      await file.writeAsBytes(corrupt);
      // The vault rejects it; the adapter makes that a permanent job failure.
      await expectLater(vault.withPlaintext(path, (_) async => fail('Released')), throwsA(isA<AudioIntegrityException>()));
      await expectLater(
        stt.upload('job', path),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 422).having((e) => e.retryable, 'retryable', isFalse)),
      );
      expect(fake.uploads, isEmpty);
      expect(cache.listSync(), isEmpty);
    }
  });

  test('legacy paths and dialer content URIs pass through without rewrites', () async {
    final legacy = await File('${audio.path}/call_42.wav').writeAsBytes(bytes(80));
    for (final path in [legacy.path, 'content://media/external/audio/42']) {
      expect(await vault.withPlaintext(path, (plain) async => plain), path);
      expect(cache.listSync(), isEmpty);
    }
    expect(await legacy.readAsBytes(), bytes(80));
  });

  test('independent playback lifetimes, failed use and stale cache cleanup', () async {
    final path = await save(bytes(100));
    final finished = Completer<void>();
    final opened = Completer<String>();
    final playback = vault.withPlaintext(path, (plain) async {
      opened.complete(plain);
      await finished.future;
    });
    final first = File(await opened.future);
    expect(first.path, startsWith(cache.path));
    expect(first.path, endsWith('.m4a'));
    expect(await first.readAsBytes(), bytes(100));
    await expectLater(vault.withPlaintext<void>(path, (second) async {
      expect(second, isNot(first.path));
      throw StateError('Player failed');
    }), throwsStateError);
    final stale = await Directory('${cache.path}/cs_audio_0_abandoned').create();
    await File('${stale.path}/clip.wav').writeAsBytes(bytes(20));
    await vault.sweep();
    expect(await stale.exists(), isFalse);
    expect(await first.exists(), isTrue);
    finished.complete();
    await playback;
    expect(cache.listSync(), isEmpty);
  });

  test('Sarvam adapter exposes verified audio only during upload, including retries', () async {
    final data = bytes(AudioVault.chunkSize + 93);
    final path = await save(data);
    final batch = _InspectUpload(data);
    final stt = VaultStt(batch, vault);
    await stt.upload('one', path);
    final uploaded = batch.uploads.single.path;
    expect(uploaded, startsWith(cache.path));
    expect(await File(uploaded).exists(), isFalse);
    batch.failNext('upload', StateError('Offline'));
    await expectLater(stt.upload('two', path), throwsStateError);
    expect(cache.listSync(), isEmpty);
    expect(await read(path), data);
  });

  test('the backup reads a decrypted copy that is then deleted', () async {
    final data = bytes(AudioVault.chunkSize + 93);
    final path = await save(data);
    final backup = fx.FakeSttBackup(turns: const [SttTurn(speakerId: '0', startMs: 0, endMs: 1, text: 'Haan')]);
    final stt = VaultSttBackup(backup, vault);
    expect(await stt.transcribe(path, keyterms: []), hasLength(1));
    expect(backup.paths.single, startsWith(cache.path));
    expect(cache.listSync(), isEmpty);
    backup.error = ApiError(503, 'down');
    await expectLater(stt.transcribe(path, keyterms: []), throwsA(isA<ApiError>()));
    expect(cache.listSync(), isEmpty);
  });

  test('only picker cache inputs are removed on import and a failed write leaves no output', () async {
    final picker = await Directory('${cache.path}/file_picker/session').create(recursive: true);
    final copy = await File('${picker.path}/pick.wav').writeAsBytes(bytes(23));
    final path = await recordings.copyToPrivate('file:${copy.path}', fileName: 'call_8.wav');
    expect(await copy.exists(), isFalse);
    expect(await read(path), bytes(23));
    final dest = await vault.destination('call_9.wav');
    await expectLater(vault.importFile(copy, dest), throwsA(isA<FileSystemException>()));
    expect(await File(dest).exists(), isFalse);
    expect(audio.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('a .part left by a killed import never blocks the retry, and old ones are swept', () async {
    await dialer.writeAsBytes(bytes(300));
    final dest = await vault.destination('call_12.m4a');
    final legacy = await File('$dest.part').writeAsBytes(bytes(9));
    final killed = await File('$dest.0a1b2c3d4e5f.part').writeAsBytes(bytes(9));
    final old = DateTime.now().subtract(const Duration(minutes: 10));
    await legacy.setLastModified(old);
    await killed.setLastModified(old);
    final fresh = await File('${audio.path}/csa1_call_13.m4a.ffffffffffff.part').writeAsBytes(bytes(9));
    expect(await vault.importFile(dialer, dest), dest);
    expect(await read(dest), bytes(300));
    await vault.sweep();
    expect(await legacy.exists(), isFalse);
    expect(await killed.exists(), isFalse);
    expect(await fresh.exists(), isTrue, reason: 'a write in progress is never swept');
  });

  test('the first vault use in a background engine removes a dead process scratch only', () async {
    final path = await save(bytes(70));
    expect(AudioVault.processTag, startsWith('${pid}_'), reason: 'PID plus start time on Linux');
    final dead = await Directory('${cache.path}/cs_audio_${pid}_1_dead').create();
    await File('${dead.path}/csa1_call_1.m4a').writeAsBytes(bytes(70));
    final live = await Directory('${cache.path}/cs_audio_${AudioVault.processTag}_live').create();
    final picker = await Directory('${cache.path}/file_picker').create();
    // A new engine (the Guard or WorkManager) with its own vault instance.
    final guard = AudioVault(key: () async => bytes(32), directory: () async => audio, cache: () async => cache);
    expect(await guard.withPlaintext(path, (plain) => File(plain).readAsBytes()), bytes(70));
    expect(await dead.exists(), isFalse);
    expect(await live.exists(), isTrue);
    expect(await picker.exists(), isTrue, reason: 'picker and share copies wait for the UI-start sweep');
  });

  test('a damaged file fails the upload for good instead of retrying', () async {
    final path = await save(bytes(500));
    final sealed = await File(path).readAsBytes();
    sealed[sealed.length - 1] ^= 1;
    await File(path).writeAsBytes(sealed);
    final batch = _InspectUpload(bytes(500));
    await expectLater(
      VaultStt(batch, vault).upload('job', path),
      throwsA(isA<ApiError>().having((e) => e.status, 'status', 422).having((e) => e.retryable, 'retryable', isFalse)),
    );
    expect(batch.uploads, isEmpty);
    expect(cache.listSync(), isEmpty);
  });

  test('sealed files are listed for a lost key, and the store reports a missing key', () async {
    final first = await save(bytes(10));
    final second = await save(bytes(20), name: 'call_2.m4a');
    final sink = await VaultCaptureFiles(vault).open('live');
    sink.add(bytes(64));
    final capture = await sink.close();
    final open = await VaultCaptureFiles(vault).open('open');
    open.add(bytes(8));
    expect((await vault.sealedFiles())..sort(), ([first, second, capture]..sort()));
    await open.discard();
    FlutterSecureStorage.setMockInitialValues({});
    final store = KeystoreSecretStore();
    expect(await store.hasAudioKey(), isFalse);
    await store.ensureKeys();
    expect(await store.hasAudioKey(), isTrue);
    expect(await KeystoreSecretStore().hasAudioKey(), isTrue);
  });

  test('live PCM is sealed before hang-up, restored as WAV, clipped and swept', () async {
    final captures = VaultCaptureFiles(vault);
    final sink = await captures.open('first');
    final pcm = bytes(96000);
    sink.add(Uint8List.sublistView(pcm, 0, 48000));
    sink.add(Uint8List.sublistView(pcm, 48000));
    final part = Directory('${audio.path}/capture').listSync().single as File;
    expect(part.path, endsWith('.wav.part'));
    expect((await part.readAsBytes()).take(4), 'CSA1'.codeUnits);
    final path = await sink.close();
    final wav = await read(path);
    expect(wav.take(44), IoCaptureFiles.wavHeader(pcm.length));
    expect(wav.skip(44), pcm);
    final out = await vault.destination('proof_1.wav');
    expect(await AudioClip.cut(sourcePath: path, startMs: 1500, endMs: 2500, outPath: out, vault: vault), out);
    expect((await File(out).readAsBytes()).take(4), 'CSA1'.codeUnits);
    expect(await read(out), AudioClip.sliceWav(wav, 1500, 2500));
    expect(cache.listSync(), isEmpty);
    final cancelled = await captures.open('second');
    cancelled.add(pcm);
    await cancelled.discard();
    expect(await captures.sweep(keepPaths: {path}), 0);
    expect(await captures.sweep(keepPaths: {}), 1);
    expect(await File(path).exists(), isFalse);
  });

  test('a live capture dropped after a write stall is logged once, with no path', () async {
    final log = fx.MemoryLog();
    final sink = await VaultCaptureFiles(vault, log: log).open('stall');
    sink.add(bytes(9 * AudioVault.chunkSize));
    sink.add(bytes(10));
    await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
    expect(log.lines, ['[CallSathiVault] warn: live capture dropped: write stall']);
    expect(Directory('${audio.path}/capture').listSync(), isEmpty);
  });

  test('locked recordings are remembered, counted while on disk, and deleted', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final locked = LockedAudio(prefs, vault);
    expect(await locked.pending(), isEmpty);
    final a = await save(bytes(10));
    final b = await save(bytes(10), name: 'call_2.m4a');
    await locked.remember([a, b]);
    await locked.remember([a]);
    expect(await locked.pending(), [a, b]);
    await File(b).delete();
    expect(await locked.pending(), [a]);
    final kept = await save(bytes(10), name: 'call_3.m4a');
    expect(await locked.deleteAll(), 1);
    expect(await File(a).exists(), isFalse);
    expect(await File(kept).exists(), isTrue, reason: 'files sealed with the new key stay');
    expect(prefs.getStringList(LockedAudio.prefsKey), isNull);
    expect(await dialer.exists(), isTrue);
  });

  test('native clip bridge receives temporary paths and cleans up even on failure', () async {
    const channel = MethodChannel('callsathi/audio');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final path = await save(bytes(200));
    final out = await vault.destination('proof_1.m4a');
    var ok = true;
    var cuts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      cuts++;
      final args = call.arguments as Map;
      final source = File(args['source'] as String);
      final target = File(args['out'] as String);
      expect(call.method, 'cutClip');
      expect(source.path, startsWith(cache.path));
      expect(target.path, startsWith(cache.path));
      expect(await source.readAsBytes(), bytes(200));
      await target.writeAsBytes(bytes(60));
      return ok;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<String?> cut() => AudioClip.cut(sourcePath: path, startMs: 0, endMs: 10, outPath: out, vault: vault);
    expect(await cut(), out);
    expect((await File(out).readAsBytes()).take(4), 'CSA1'.codeUnits);
    expect(await read(out), bytes(60));
    expect(cache.listSync(), isEmpty);
    ok = false;
    expect(await cut(), isNull);
    expect(cuts, 2);
    expect(cache.listSync(), isEmpty);
  });

  test('Feat L5: a shared clip uses a neutral name and erase removes both copies across engines', () async {
    final path = await save(bytes(12), name: 'proof_12_7_1734000000000000.m4a');
    final other = AudioVault(key: () async => bytes(32), directory: () async => audio, cache: () async => cache);
    await vault.withPlaintext(path, (plain) async {
      final file = File(plain);
      final name = file.uri.pathSegments.last;
      expect(name, matches(r'^CallSathi clip [A-Za-z0-9_-]{12}\.m4a$'));
      expect(await file.readAsBytes(), bytes(12));
      final folder = await Directory('${cache.path}/share_plus').create();
      final copy = await file.copy('${folder.path}/$name');
      await other.delete(path);
      expect(await copy.exists(), isFalse);
      expect(await file.exists(), isFalse);
    }, forClipShare: true);
  });

  test('Feat L5: sharing a legacy clip leaves its original untouched and cleans up on failure', () async {
    final legacy = await File('${audio.path}/proof_12_7.wav').writeAsBytes(bytes(10));
    await expectLater(vault.withPlaintext<void>(legacy.path, (plain) async {
      expect(File(plain).uri.pathSegments.last, matches(r'^CallSathi clip [A-Za-z0-9_-]{12}\.wav$'));
      expect(await File(plain).readAsBytes(), bytes(10));
      throw StateError('Share failed');
    }, forClipShare: true), throwsStateError);
    expect(await legacy.readAsBytes(), bytes(10));
    expect(cache.listSync(), isEmpty);
  });

  test('a file shared again keeps its new share copy until its own handoff is over', () async {
    const handoff = Duration(milliseconds: 300);
    final copy = await File('${cache.path}/share_plus/clip.m4a').create(recursive: true);
    await vault.expireShare('${cache.path}/clip.m4a', handoff: handoff);
    // The second share: share_plus writes its copy again under the same name.
    await Future<void>.delayed(handoff ~/ 2);
    await copy.writeAsBytes(bytes(4));
    await Future<void>.delayed(handoff);
    expect(await copy.exists(), isTrue, reason: "the first share's handoff is over, the second's is not");
    await vault.expireShare('${cache.path}/clip.m4a', handoff: handoff);
    await Future<void>.delayed(handoff * 2);
    expect(await copy.exists(), isFalse);

    // Calling expireShare again before the first handoff finishes replaces the
    // earlier timer even if the filesystem timestamp did not advance.
    await copy.writeAsBytes(bytes(4));
    await vault.expireShare('${cache.path}/clip.m4a', handoff: const Duration(milliseconds: 120));
    await vault.expireShare('${cache.path}/clip.m4a', handoff: const Duration(milliseconds: 450));
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(await copy.exists(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(await copy.exists(), isFalse);
  });

  test('erase removes call, clip, pending capture and share copy, never dialer files', () async {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    final gate = PrivateGate.withKey(db, await fx.FakeSecretStore().privateNumberKey());
    final seed = fx.AskSeed(db);
    final person = seed.person(name: 'Test');
    final path = await save(bytes(12));
    final clip = await save(bytes(12), name: 'proof_1.m4a');
    final copy = await File('${cache.path}/share_plus/${File(clip).uri.pathSegments.last}').create(recursive: true);
    final callCopy = await File('${cache.path}/share_plus/${File(path).uri.pathSegments.last}').create(recursive: true);
    final capture = await VaultCaptureFiles(vault).open('third');
    capture.add(bytes(12));
    final pending = await capture.close();
    final id = seed.call(personId: person, startedAt: 1000, audioPath: path);
    seed.call(personId: person, startedAt: 2000, audioPath: dialer.path);
    seed.call(personId: person, startedAt: 3000, audioPath: 'content://media/3');
    db.db.execute(
      'INSERT INTO proof_clip(call_id, t_start_ms, t_end_ms, file_path, quote_original, created_at) '
      "VALUES (?, 0, 50, ?, 'test', 1000)",
      [id, clip],
    );
    final lifecycle = buildLifecycle(db, gate: gate, vectors: fx.RecordingVectorIndex(), files: vault);
    lifecycle.store.jobs.enqueue(JobKind.findRecording, callId: id, payload: {'temp_wav': pending});
    final erased = await lifecycle.deletePerson(person);
    expect(erased.deleted, isTrue);
    expect(erased.failedFiles, 0);
    for (final removed in [path, clip, pending, copy.path, callCopy.path]) {
      expect(await File(removed).exists(), isFalse);
    }
    expect(await dialer.readAsBytes(), bytes(12));
  });
}
