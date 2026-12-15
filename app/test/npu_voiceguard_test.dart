import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/adapters/npu_voiceguard_engine.dart';
import 'package:callsathi/platform/adapters/voiceguard_engine.dart' show WindowCounter;
import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart' show npuXlsrModelId;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferencesAsync in memory, so the tests need no platform.
class _Prefs implements SharedPreferencesAsync {
  final values = <String, Object>{};

  @override
  Future<bool?> getBool(String key) async => values[key] as bool?;
  @override
  Future<void> setBool(String key, bool value) async => values[key] = value;
  @override
  Future<int?> getInt(String key) async => values[key] as int?;
  @override
  Future<void> setInt(String key, int value) async => values[key] = value;
  @override
  Future<String?> getString(String key) async => values[key] as String?;
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  Future<void> remove(String key) async => values.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Kotlin host, played over the real MethodChannel.
class _Host {
  _Host({this.supported = true, this.loadOk = true});

  bool supported;
  bool loadOk;
  bool inferError = false;
  final String socModel = 'SM8975';
  final calls = <MethodCall>[];

  int count(String method) => calls.where((c) => c.method == method).length;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'probe':
        return {
          'supported': supported,
          'reason': supported ? 'ok' : 'the NPU model is built for SM8975, this chip is SM8650',
          'socModel': socModel,
          'providers': supported ? ['QNN', 'CPU'] : ['CPU'],
        };
      case 'load':
        return loadOk
            ? {'ok': true, 'loadMs': 288}
            : {'ok': false, 'error': 'OrtException: Failed to create context from binary. Error code: 5000'};
      case 'infer':
        if (inferError) throw PlatformException(code: 'npu_failed', message: 'SSR');
        return {'logit': 2.5, 'ms': 60};
      case 'unload':
        return null;
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(NpuChannel.name);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late _Prefs prefs;
  late NpuSettings settings;
  late Directory dir;
  late File npuOnnx;
  late List<FakeVoiceGuardEngine> cpuEngines;
  final window = Float32List(64600);

  setUp(() {
    prefs = _Prefs();
    settings = NpuSettings(prefs: prefs);
    dir = Directory.systemTemp.createTempSync('npu_test');
    npuOnnx = File('${dir.path}/model.onnx')..writeAsStringSync('x');
    cpuEngines = [];
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });

  _Host host([_Host? h]) {
    final x = h ?? _Host();
    messenger.setMockMethodCallHandler(channel, x.handle);
    return x;
  }

  VoiceGuardChooser chooser({bool npuOnPhone = true}) => VoiceGuardChooser(
    createCpu: () {
      final e = FakeVoiceGuardEngine(modelId: ModelFiles.xlsrId, defaultLogit: -3);
      cpuEngines.add(e);
      return e;
    },
    createNpu: (f, sha) => NpuVoiceGuardEngine(modelPath: f.path, sha256: sha, prefs: prefs),
    settings: settings,
    findNpu: () async => npuOnPhone ? npuOnnx : null,
  );

  group('engine choice', () {
    test('a supported phone with the NPU model runs VoiceGuard on the NPU', () async {
      final h = host();
      final e = chooser();
      await e.load();
      expect(e.onNpu, isTrue);
      expect(e.modelId, ModelFiles.npuId);
      expect(e.modelId, npuXlsrModelId, reason: 'the app id and the threshold entry are one id');
      expect(e.executionProvider, 'QNN_HTP');
      expect(e.modelSha256, ModelFiles.expectedNpuBinSha256);
      expect(e.isWeakFallback, isFalse);
      expect(await e.infer(window), 2.5);
      expect(e.lastMs, 60);
      expect(cpuEngines, isEmpty, reason: 'the CPU model is never loaded');
      final load = h.calls.firstWhere((c) => c.method == 'load');
      expect((load.arguments as Map)['path'], npuOnnx.path, reason: 'opened from the path, so model.bin is found');
      final sent = h.calls.firstWhere((c) => c.method == 'infer');
      expect((sent.arguments as Map)['window'], isA<Float32List>());
    });

    test('a failed NPU load falls back to the CPU and is remembered for that model', () async {
      final h = host(_Host(loadOk: false));
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(e.executionProvider, 'CPU');
      expect(e.npuError, contains('5000'));
      expect(await settings.failureFor(ModelFiles.expectedNpuBinSha256), contains('5000'));
      expect(h.count('load'), 1);

      // The next call goes straight to the CPU: no second NPU try.
      await e.unload();
      final next = chooser();
      await next.load();
      expect(next.onNpu, isFalse);
      expect(next.npuWanted, isFalse);
      expect(h.count('load'), 1);
      expect((await NpuPlan.decide(settings: settings)).wanted, isFalse);
    });

    test('a different model hash gets a new try', () async {
      host();
      await settings.rememberFailure('0' * 64, 'old build failed');
      final e = chooser();
      await e.load();
      expect(e.onNpu, isTrue);
    });

    test('an unsupported phone behaves as before: CPU, no NPU load', () async {
      final h = host(_Host(supported: false));
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(e.npuSkipReason, contains('SM8975'));
      expect(h.count('load'), 0);
      expect(await settings.failureFor(ModelFiles.expectedNpuBinSha256), isNull);
    });

    test('no NPU host at all (emulator build, older APK) reads as unsupported', () async {
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
    });

    test('the Debug switch off forces the CPU without asking the phone', () async {
      final h = host();
      await settings.setUseNpu(false);
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(h.calls, isEmpty);
    });

    test('a supported phone without the NPU model file uses the CPU', () async {
      final h = host();
      final e = chooser(npuOnPhone: false);
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.npuSkipReason, 'the NPU model is not on the phone');
      expect(h.count('load'), 0);
    });

    test('a failed NPU window hands the rest of the call to the CPU', () async {
      final h = host();
      final e = chooser();
      await e.load();
      h.inferError = true;
      await expectLater(e.infer(window), throwsA(isA<PlatformException>()));
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(await e.infer(window), -3);
      expect(h.count('unload'), 1);
      expect(await settings.failureFor(ModelFiles.expectedNpuBinSha256), isNotNull);
    });

    test('Debug "any Snapdragon" reaches the probe', () async {
      final h = host();
      await settings.setAnySnapdragon(true);
      await NpuPlan.decide(settings: settings);
      expect((h.calls.single.arguments as Map)['anySnapdragon'], isTrue);
    });

    test('NPU windows are counted for the On-phone AI screen, with the last window', () async {
      host();
      final e = chooser();
      await e.load();
      for (var i = 0; i < 3; i++) {
        await e.infer(window);
      }
      await e.unload();
      expect(await WindowCounter.windowsToday(prefs: prefs), 3);
      final last = await WindowCounter.lastWindow(prefs: prefs);
      expect(last, containsPair('modelId', ModelFiles.npuId));
      expect(last, containsPair('provider', 'QNN_HTP'));
      expect(last, containsPair('ms', 60));
    });
  });

  group('download choice', () {
    test('a supported phone downloads the NPU model instead of int8, and shows its size', () async {
      host();
      expect((await NpuPlan.decide(settings: settings)).wanted, isTrue);
      expect(ModelDownload.megabytesFor(npu: true), 645);
      expect(ModelDownload.megabytesFor(npu: false), 356);
    });

    test('an unsupported phone, or the switch off, downloads int8', () async {
      host(_Host(supported: false));
      expect((await NpuPlan.decide(settings: settings)).wanted, isFalse);
      host();
      await settings.setUseNpu(false);
      expect((await NpuPlan.decide(settings: settings)).wanted, isFalse);
    });

    test('the NPU model is pinned to a commit and both hashes', () {
      expect(ModelDownload.npuConfigured, isTrue);
      expect(
        ModelDownload.npuUrlBase,
        'https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic/resolve/'
        '74e4e2f103f2ecb1d7b46e80453a4c648644ba7f/npu/sm8975-qairt2.53-fp16',
      );
      expect(ModelFiles.expectedNpuOnnxSha256, 'daa639a5633cc409b02d5e5a829bb54c4f4d2afdf2bbcc1299deb8d42ead99b5');
      expect(ModelFiles.expectedNpuBinSha256, '2cd8b24b767c2d5d97e7fc2a0ecbede06598730b45d99aaf8313ccefc7a9c5e8');
      expect(ModelFiles.npuOnnxBytes + ModelFiles.npuBinBytes, 644727098);
    });

    test('files that are not the pinned ones are rejected by size, before any hash', () async {
      final d = Directory('${dir.path}/${ModelFiles.npuDirName}')..createSync();
      File('${d.path}/model.onnx').writeAsStringSync('not it');
      File('${d.path}/model.bin').writeAsStringSync('not it either');
      expect(await ModelFiles.findNpu(dirs: [d]), isNull);
      expect(File('${d.path}/model.bin.sha256.json').existsSync(), isFalse, reason: 'no hash was computed');
    });
  });
}
