// The platform layer's new members: WAV slicing for Proof clips, Proof clip
// containers, deep-link routing, picked-file candidates, and the app
// re-reading Memory when the Guard says it changed. Host-only, offline.

import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/platform/adapters/recording_source.dart';
import 'package:callsathi/platform/android_platform_api.dart';
import 'package:callsathi/platform/audio_clip.dart';
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

class _UnusedPrefs implements SharedPreferencesAsync {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('No preferences expected');
}

/// PCM16 mono WAV at [rate] Hz where sample i has value i (mod 32768), with an
/// extra LIST chunk before `data` to check that other chunks are skipped.
Uint8List wav({int rate = 16000, int seconds = 2}) {
  final n = rate * seconds;
  final fmt = ByteData(16)
    ..setUint16(0, 1, Endian.little) // PCM
    ..setUint16(2, 1, Endian.little) // mono
    ..setUint32(4, rate, Endian.little)
    ..setUint32(8, rate * 2, Endian.little)
    ..setUint16(12, 2, Endian.little)
    ..setUint16(14, 16, Endian.little);
  final pcm = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    pcm.setInt16(i * 2, i % 32768, Endian.little);
  }
  final list = Uint8List.fromList('LIST'.codeUnits + [3, 0, 0, 0, 1, 2, 3, 0]); // odd size, padded
  final b = BytesBuilder()
    ..add('RIFF'.codeUnits)
    ..add(Uint8List(4))
    ..add('WAVE'.codeUnits)
    ..add('fmt '.codeUnits)
    ..add((ByteData(4)..setUint32(0, 16, Endian.little)).buffer.asUint8List())
    ..add(fmt.buffer.asUint8List())
    ..add(list)
    ..add('data'.codeUnits)
    ..add((ByteData(4)..setUint32(0, n * 2, Endian.little)).buffer.asUint8List())
    ..add(pcm.buffer.asUint8List());
  final out = b.takeBytes();
  ByteData.sublistView(out).setUint32(4, out.length - 8, Endian.little);
  return out;
}

void main() {
  group('sliceWav', () {
    test('keeps exactly [start, end) of the PCM and a valid header', () {
      final out = AudioClip.sliceWav(wav(), 500, 1500)!;
      final b = ByteData.sublistView(out);
      expect(String.fromCharCodes(out, 0, 4), 'RIFF');
      expect(String.fromCharCodes(out, 8, 12), 'WAVE');
      expect(b.getUint32(4, Endian.little), out.length - 8);
      expect(String.fromCharCodes(out, 36, 40), 'data');
      final dataLen = b.getUint32(40, Endian.little);
      expect(dataLen, 16000 * 2, reason: '1 s of 16 kHz PCM16 mono');
      expect(b.getInt16(44, Endian.little), 8000, reason: 'first sample is the one at 500 ms');
      expect(b.getInt16(44 + dataLen - 2, Endian.little), 23999);
    });

    test('clamps an end past the file and rejects empty or bad input', () {
      final out = AudioClip.sliceWav(wav(), 1500, 9000)!;
      expect(ByteData.sublistView(out).getUint32(40, Endian.little), 8000 * 2);
      expect(AudioClip.sliceWav(wav(), 3000, 4000), isNull);
      expect(AudioClip.sliceWav(Uint8List.fromList('not a wav file'.codeUnits), 0, 10), isNull);
    });

    test('a live stream that left the data size at 0 still cuts', () {
      final w = wav();
      final dataSizeAt = w.length - 2 * 32000 - 4;
      ByteData.sublistView(w).setUint32(dataSizeAt, 0, Endian.little);
      expect(ByteData.sublistView(AudioClip.sliceWav(w, 0, 1000)!).getUint32(40, Endian.little), 32000);
    });
  });

  test('Proof clips keep a container that needs no re-encoding', () {
    expect(proofClipExtension('/a/live.WAV'), '.wav');
    expect(proofClipExtension('/a/Call Raju.amr'), '.3gp');
    expect(proofClipExtension('/a/x.awb'), '.3gp');
    expect(proofClipExtension('/a/Call Raju.m4a'), '.m4a');
    expect(proofClipExtension('/a/x.aac'), '.m4a');
  });

  test('deep links route only /promises, /calls and /calls/<id>', () {
    expect(DeepLinks.route('/promises'), '/promises');
    expect(DeepLinks.route('calls'), '/calls');
    expect(DeepLinks.route('/calls/42'), '/calls/42');
    expect(DeepLinks.route('/calls/42?t=1000'), '/calls/42');
    expect(DeepLinks.route('/calls/abc'), isNull);
    expect(DeepLinks.route('/debug'), isNull);
    expect(DeepLinks.route('/settings'), isNull);
    expect(DeepLinks.route(''), isNull);
    expect(DeepLinks.route(null), isNull);
  });

  test('a picked file becomes a file: candidate even if it cannot be read', () {
    final c = pickedFileCandidate('/no/such/Call recording Raju.m4a');
    expect(c.uri, 'file:/no/such/Call recording Raju.m4a');
    expect(c.displayName, 'Call recording Raju.m4a');
    expect(c.sizeBytes, 0);
  });

  testWidgets('a memoryChanged message from the Guard makes the screens re-read Memory', (tester) async {
    final (_, api) = await pumpApp(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final before = container.read(memoryRevisionProvider);
    api.memoryChangedController.add(null);
    await tester.pump();
    expect(container.read(memoryRevisionProvider), before + 1);
  });

  test('Feat L6: the app rejects bad WAVs before contacting the Guard', () async {
    final prefs = _UnusedPrefs();
    final api = AndroidPlatformApi(prefs: prefs, recordings: DeviceRecordingSource(prefs: prefs));
    final dir = await Directory.systemTemp.createTemp('replay-check');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/sample.wav');
    expect(await api.replayCall(file.path), ReplayOutcome.unreadable);
    await file.writeAsBytes(wav(rate: 44100));
    expect(await api.replayCall(file.path), ReplayOutcome.badFormat);
    expect(file.existsSync(), isTrue, reason: 'leave the original alone');
  });

  test('the vivo and iQOO pages the app opens by name are visible to it', () {
    // canResolveActivity is false for a package Android hides from the app,
    // and the tap then opens the general page instead.
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final queries = manifest.substring(manifest.indexOf('<queries>'), manifest.indexOf('</queries>'));
    final api = File('lib/platform/android_platform_api.dart').readAsStringSync();
    for (final package in ['com.vivo.permissionmanager', 'com.iqoo.secure', 'com.android.incallui']) {
      expect(api, contains("('$package', "), reason: 'opened by name');
      expect(queries, contains('<package android:name="$package" />'), reason: package);
    }
  });

  test('FakePlatformApi records replay, contact and clip requests', () async {
    final api = FakePlatformApi();
    expect(await api.replayCall('/r.wav'), ReplayOutcome.started);
    expect(api.replays, ['/r.wav']);
    expect(await api.saveContact(name: 'Raju - Plumber', e164: '+919800000003'), isTrue);
    expect(api.savedContactRequests.single, ('Raju - Plumber', '+919800000003'));
    final out = await api.proofClipPath(callId: 1, clipId: 2, sourcePath: '/a/b.amr');
    expect(out, endsWith('.3gp'));
    expect(await api.cutProofClip(sourcePath: '/a/b.amr', startMs: 0, endMs: 1000, outPath: out), out);
  });
}
