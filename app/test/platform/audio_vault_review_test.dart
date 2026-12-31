// The after-call review, app side of the vault: each test fails without its fix.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/audio_vault.dart';
import 'package:callsathi/platform/locked_audio.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory base;
  late Directory audio;
  late Directory cache;
  late AudioVault vault;

  Uint8List bytes(int length) => Uint8List.fromList(List.generate(length, (i) => (37 * i + 1) % 256));

  setUp(() async {
    base = await Directory.systemTemp.createTemp('vault_review_');
    audio = await Directory('${base.path}/audio').create();
    cache = await Directory('${base.path}/cache').create();
    vault = AudioVault(key: () async => bytes(32), directory: () async => audio, cache: () async => cache);
  });
  tearDown(() async => base.delete(recursive: true));

  Future<String> seal(String name, int length) async {
    final src = File('${base.path}/src_$name');
    await src.writeAsBytes(bytes(length));
    final dest = await vault.destination(name);
    return vault.importFile(src, dest);
  }

  test('H3: a dead engine of this process loses its plaintext; a live one keeps it', () async {
    final path = await seal('call_1.m4a', 40);
    final tag = AudioVault.processTag;
    final dead = await Directory('${cache.path}/cs_audio_${tag}_deadbeef_x').create();
    await File('${dead.path}/csa1_call_9.m4a').writeAsBytes(bytes(40));
    final old = DateTime.now().subtract(AudioVault.scratchAlive * 2);
    await File('${dead.path}/.alive').writeAsString('');
    await File('${dead.path}/.alive').setLastModified(old);
    final live = await Directory('${cache.path}/cs_audio_${tag}_cafecafe_y').create();
    await File('${live.path}/.alive').writeAsString('');
    // Another engine's first vault use sweeps.
    final guard = AudioVault(key: () async => bytes(32), directory: () async => audio, cache: () async => cache);
    expect(await guard.withPlaintext(path, (plain) => File(plain).readAsBytes()), bytes(40));
    expect(await dead.exists(), isFalse);
    expect(await live.exists(), isTrue);
  });

  test('H3: erasing a recording removes its decrypted copy still open in a player', () async {
    final path = await seal('call_2.m4a', 50);
    final opened = Completer<String>();
    final done = Completer<void>();
    final playing = vault.withPlaintext(path, (plain) async {
      opened.complete(plain);
      await done.future;
    });
    final plain = await opened.future;
    expect(await File(plain).exists(), isTrue);
    await vault.delete(path);
    expect(await File(plain).exists(), isFalse, reason: 'no plaintext outlives the erase');
    done.complete();
    await playing;
  });

  test('M1: a sealed file no row names is removed once old; one in use stays', () async {
    final used = await seal('call_3.m4a', 10);
    final orphan = await seal('call_4.m4a', 10);
    final fresh = await seal('call_5.m4a', 10);
    final old = DateTime.now().subtract(const Duration(hours: 2));
    await File(used).setLastModified(old);
    await File(orphan).setLastModified(old);
    final m = MemoryDatabase.inMemory();
    addTearDown(m.close);
    final seed = fx.AskSeed(m);
    final person = seed.person(name: 'Asha', embed: false);
    seed.call(personId: person, startedAt: 1000, audioPath: used);
    expect(await vault.sweepOrphans(knownAudioPaths(m)), 1);
    expect(await File(used).exists(), isTrue);
    expect(await File(orphan).exists(), isFalse);
    expect(await File(fresh).exists(), isTrue, reason: 'a copy still being committed is young');
  });

  test('L8: a picker copy placed straight in file_picker is released', () async {
    final picker = await Directory('${cache.path}/file_picker').create();
    final copy = await File('${picker.path}/call.m4a').writeAsBytes(bytes(5));
    await vault.releaseImport(copy.path);
    expect(await copy.exists(), isFalse);
  });

  test('M7: deleting locked recordings clears the rows that name them', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final m = MemoryDatabase.inMemory();
    addTearDown(m.close);
    final seed = fx.AskSeed(m);
    final person = seed.person(name: 'Asha', embed: false);
    final a = await seal('call_6.m4a', 10);
    final clip = await seal('proof_6.m4a', 10);
    final call = seed.call(personId: person, startedAt: 1000, audioPath: a);
    m.db.execute("UPDATE call SET ingest_state = 'transcribing' WHERE id = ?", [call]);
    m.db.execute(
      "INSERT INTO proof_clip(call_id, t_start_ms, t_end_ms, file_path, quote_original, created_at) VALUES (?, 0, 5, ?, 'q', 0)",
      [call, clip],
    );
    final jobs = JobQueue(m, FakeClock(0));
    jobs.enqueue(JobKind.sttSubmit, callId: call, payload: {'rev': 0});
    writeLiveTranscript(m, call, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]);
    final locked = LockedAudio(prefs, vault, memory: () => m);
    await locked.remember([a, clip]);
    expect(await locked.deleteAll(), 2);
    final row = m.db.select('SELECT audio_path, ingest_state FROM call WHERE id = ?', [call]).single;
    expect(row['audio_path'], isNull);
    expect(row['ingest_state'], 'metadata_only');
    expect(readLiveTranscript(m, call), isEmpty);
    expect(m.db.select('SELECT file_path FROM proof_clip').single['file_path'], isNull);
    expect(m.db.select("SELECT state FROM job WHERE kind = 'stt_submit'").single['state'], 'cancelled');
  });
}
