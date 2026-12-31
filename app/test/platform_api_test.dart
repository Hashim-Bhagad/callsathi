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
import 'package:callsathi/router/router.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

class _UnusedPrefs implements SharedPreferencesAsync {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('No preferences expected');
}

class _MemoryPrefs implements SharedPreferencesAsync {
  final Map<String, Object?> _data = {};
  @override
  Future<bool?> getBool(String key) async => _data[key] as bool?;
  @override
  Future<void> setBool(String key, bool value) async => _data[key] = value;
  @override
  Future<void> remove(String key) async => _data.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Unexpected prefs call: ${invocation.memberName}');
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

  for (final (route, page) in [
    ('/debug', Routes.home),
    ('/settings', Routes.home),
    ('callsathi://app/debug', Routes.home),
    ('/', Routes.home),
  ]) {
    testWidgets('started with the platform route $route, the app opens on Home', (tester) async {
      tester.platformDispatcher.defaultRouteNameTestValue = route;
      addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
      await pumpApp(tester);
      final router = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).read(routerProvider);
      expect(router.routerDelegate.currentConfiguration.uri.path, page);
    });
  }

  test("the platform's first route is a link for DeepLinks, but not '/' or a widget's own link", () {
    expect(DeepLinks.fromPlatform('/memory?person=7'), '/memory?person=7');
    expect(DeepLinks.fromPlatform('/'), isNull);
    expect(DeepLinks.fromPlatform('callsathi://app/promises'), isNull);
  });

  group('SMS permission', () {
    late AndroidPlatformApi api;
    late _MemoryPrefs prefs;
    var granted = false, rationale = false, requests = 0, settings = 0;

    /// What the User does with Android's dialog.
    late void Function() onRequest;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      granted = rationale = false;
      requests = settings = 0;
      onRequest = () {};
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const sms = MethodChannel('callsathi/sms_permissions');
      const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
      messenger.setMockMethodCallHandler(sms, (call) async {
        if (call.method == 'request') {
          requests++;
          onRequest();
        }
        return {'granted': granted, 'rationale': rationale};
      });
      messenger.setMockMethodCallHandler(permissions, (call) async {
        if (call.method == 'openAppSettings') settings++;
        return call.method == 'checkPermissionStatus' ? 0 : true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(sms, null);
        messenger.setMockMethodCallHandler(permissions, null);
      });
      prefs = _MemoryPrefs();
      api = AndroidPlatformApi(prefs: prefs, recordings: DeviceRecordingSource(prefs: prefs));
    });

    test('a dialog closed with Back can be shown again', () async {
      expect(await api.request(PermissionItem.sms), PermissionStatusView.denied);
      onRequest = () => granted = true;
      expect(await api.request(PermissionItem.sms), PermissionStatusView.granted);
      expect((requests, settings), (2, 0));
    });

    test('refused twice: Android will not ask again', () async {
      onRequest = () => rationale = true;
      expect(await api.request(PermissionItem.sms), PermissionStatusView.denied);
      onRequest = () => rationale = false;
      expect(await api.request(PermissionItem.sms), PermissionStatusView.permanentlyDenied);
      await api.request(PermissionItem.sms);
      expect((requests, settings), (2, 1));
    });

    test('closed with Back, then refused once: it can still ask', () async {
      await api.request(PermissionItem.sms);
      onRequest = () => rationale = true;
      expect(await api.request(PermissionItem.sms), PermissionStatusView.denied);
    });

    test('no dialog at all (a sideloaded app): the second try leads to Settings', () async {
      await api.request(PermissionItem.sms);
      expect(await api.request(PermissionItem.sms), PermissionStatusView.permanentlyDenied);
      expect(await api.request(PermissionItem.smsSend), PermissionStatusView.denied, reason: 'counted by itself');
    });

    test('allowed in Settings, then taken away: it starts again', () async {
      await api.request(PermissionItem.sms);
      await api.request(PermissionItem.sms);
      granted = true;
      expect((await api.permissionStatuses())[PermissionItem.sms], PermissionStatusView.granted);
      granted = false;
      expect(await api.request(PermissionItem.sms), PermissionStatusView.denied);
    });
  });

  test('a picked file becomes a file: candidate even if it cannot be read', () {
    final c = pickedFileCandidate('/no/such/Call recording Raju.m4a');
    expect(c.uri, 'file:/no/such/Call recording Raju.m4a');
    expect(c.displayName, 'Call recording Raju.m4a');
    expect(c.sizeBytes, 0);
    expect(pickedFileCandidate('/cache/cs_pick_1765000000000_rec_7.m4a').displayName, 'rec_7.m4a');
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

  test('permanently denied runtime permission is remembered from request() and opens app settings on next tap', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var checkCode = 0; // denied (permission_handler_android never returns 4 from status)
    var requestCode = 0; // first refusal: denied
    var openedSettings = 0;
    var requestCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'checkPermissionStatus':
          return checkCode;
        case 'requestPermissions':
          requestCalls++;
          final ids = (call.arguments as List).cast<int>();
          return {for (final id in ids) id: requestCode};
        case 'openAppSettings':
          openedSettings++;
          return true;
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final prefs = _MemoryPrefs();
    final api = AndroidPlatformApi(prefs: prefs, recordings: DeviceRecordingSource(prefs: prefs));

    // First refusal: still denied, not permanently denied.
    expect(await api.request(PermissionItem.phone), PermissionStatusView.denied);
    expect(requestCalls, 1);
    expect(openedSettings, 0);

    // Second refusal: request() returns permanentlyDenied (4); remembered across status reads.
    requestCode = 4;
    expect(await api.request(PermissionItem.phone), PermissionStatusView.permanentlyDenied);
    expect(requestCalls, 2);
    final statuses = await api.permissionStatuses();
    expect(statuses[PermissionItem.phone], PermissionStatusView.permanentlyDenied);
    expect(statuses[PermissionItem.contacts], PermissionStatusView.denied, reason: 'other permissions stay denied');

    // Next tap opens Android app settings instead of a dead request() call.
    expect(await api.request(PermissionItem.phone), PermissionStatusView.permanentlyDenied);
    expect(openedSettings, 1);
    expect(requestCalls, 2);

    // Once granted in Settings, the remembered flag clears so a later revoke starts as denied.
    checkCode = 1;
    expect((await api.permissionStatuses())[PermissionItem.phone], PermissionStatusView.granted);
    checkCode = 0;
    expect((await api.permissionStatuses())[PermissionItem.phone], PermissionStatusView.denied);
  });

  for (final (sdk, status, requests, settings) in [
    (32, PermissionStatusView.permanentlyDenied, 0, 1),
    (33, PermissionStatusView.denied, 1, 0),
  ]) {
    test('notifications turned off on Android API $sdk: ${settings == 1 ? 'Settings opens' : 'the dialog is asked for'}', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
      const device = MethodChannel('dev.fluttercommunity.plus/device_info');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(permissions, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'checkPermissionStatus' => 0,
          'requestPermissions' => {for (final id in (call.arguments as List).cast<int>()) id: 0},
          _ => true,
        };
      });
      messenger.setMockMethodCallHandler(
        device,
        (_) async => {
          for (final k in [
            'board', 'bootloader', 'brand', 'device', 'display', 'fingerprint', 'hardware', 'host', 'id', //
            'manufacturer', 'model', 'product', 'tags', 'type',
          ])
            k: '',
          for (final k in ['time', 'freeDiskSize', 'totalDiskSize', 'physicalRamSize', 'availableRamSize']) k: 0,
          'isPhysicalDevice': true,
          'isLowRamDevice': false,
          'version': {'codename': '', 'incremental': '', 'release': '', 'sdkInt': sdk},
        },
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(permissions, null);
        messenger.setMockMethodCallHandler(device, null);
      });
      final prefs = _MemoryPrefs();
      final api = AndroidPlatformApi(prefs: prefs, recordings: DeviceRecordingSource(prefs: prefs));

      expect(await api.request(PermissionItem.notifications), status);
      expect(calls.where((m) => m == 'requestPermissions'), hasLength(requests));
      expect(calls.where((m) => m == 'openAppSettings'), hasLength(settings));
    });
  }
}
