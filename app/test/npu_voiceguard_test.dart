import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi/platform/adapters/npu_voiceguard_engine.dart';
import 'package:callsathi/platform/adapters/voiceguard_engine.dart' show WindowCounter;
import 'package:callsathi/platform/model_check.dart';
import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi/platform/platform_api.dart' show ModelCheckResult, ModelDownloadProgress;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart'
    show PairVoiceGuardEngine, VoiceGuardRunner, VoiceLogits, VoiceScore, npuXlsrModelId;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferencesAsync in memory, so the tests need no platform.
/// [fail] holds "reads" and/or "writes" to make those calls throw.
class _Prefs implements SharedPreferencesAsync {
  final values = <String, Object>{};
  final fail = <String>{};

  void _check(String op) {
    if (fail.contains(op)) throw PlatformException(code: 'prefs', message: 'storage error');
  }

  @override
  Future<bool?> getBool(String key) async {
    _check('reads');
    return values[key] as bool?;
  }

  @override
  Future<void> setBool(String key, bool value) async {
    _check('writes');
    values[key] = value;
  }

  @override
  Future<int?> getInt(String key) async {
    _check('reads');
    return values[key] as int?;
  }

  @override
  Future<void> setInt(String key, int value) async {
    _check('writes');
    values[key] = value;
  }

  @override
  Future<String?> getString(String key) async {
    _check('reads');
    return values[key] as String?;
  }

  @override
  Future<void> setString(String key, String value) async {
    _check('writes');
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _build = 'vivo/iqoo16/fp:17|42';

/// The Kotlin host, played over the real MethodChannel. It reports facts;
/// the Dart side decides support.
class _Host {
  _Host({this.socModel = 'SM8975'});

  String socModel;
  String maker = 'QTI';

  /// `ok`, or a host code: `ort`, `busy`, `missing`, `host`.
  String loadCode = 'ok';
  bool loadHangs = false;

  /// What the next windows do: a logit, `'nan'`, `'inf'`, `'failed'`,
  /// `'busy'` or `'hang'`. Empty: logit 2.5.
  final script = <Object>[];
  int ms = 60;
  final calls = <MethodCall>[];

  int count(String method) => calls.where((c) => c.method == method).length;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'probe':
        return {
          'sdkInt': 36,
          'socManufacturer': maker,
          'socModel': socModel,
          'providers': ['QNN', 'CPU'],
          'buildKey': _build,
        };
      case 'load':
        if (loadHangs) return Completer<Object?>().future;
        if (loadCode == 'ok') return {'ok': true, 'loadMs': 288};
        return {'ok': false, 'code': loadCode, 'error': 'OrtException: Failed to create context from binary. 5000'};
      case 'infer':
        final next = script.isEmpty ? 2.5 : script.removeAt(0);
        switch (next) {
          case 'hang':
            return Completer<Object?>().future;
          case 'failed':
            throw PlatformException(code: 'npu_failed', message: 'IllegalStateException: SSR');
          case 'busy':
            throw PlatformException(code: 'npu_busy', message: 'the NPU is in use by the other engine');
          case 'nan':
            return {'logit': double.nan, 'ms': ms};
          case 'inf':
            return {'logit': double.infinity, 'ms': ms};
          case final Map<String, Object?> reply:
            return reply;
          case final num v:
            return {'logit': v.toDouble(), 'ms': ms};
        }
        return null;
      case 'abandon':
        // Answered at once on the main thread, like the host.
        loadHangs = false;
        return null;
      case 'unload':
        return null;
    }
    return null;
  }
}

/// Speech-like PCM16 that passes VoiceGuard's window gates.
Uint8List _speech(int samples, int offset) {
  final r = math.Random(offset);
  final out = Int16List(samples);
  for (var i = 0; i < samples; i++) {
    final t = (offset + i) / 16000;
    final v =
        0.1 *
        (0.6 * math.sin(2 * math.pi * 180 * t) +
            0.3 * math.sin(2 * math.pi * 540 * t) +
            0.2 * math.sin(2 * math.pi * 1250 * t) +
            0.1 * (r.nextDouble() - 0.5));
    out[i] = (v * 32767).round().clamp(-32768, 32767);
  }
  return Uint8List.view(out.buffer);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methodChannel = MethodChannel(NpuChannel.name);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  // Short limits, so the hang tests finish fast.
  const channel = NpuChannel(
    methodChannel,
    Duration(milliseconds: 200),
    Duration(milliseconds: 200),
    Duration(milliseconds: 200),
  );
  final key = NpuSettings.keyFor(_build);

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
    messenger.setMockMethodCallHandler(methodChannel, null);
    dir.deleteSync(recursive: true);
  });

  _Host host([_Host? h]) {
    final x = h ?? _Host();
    messenger.setMockMethodCallHandler(methodChannel, x.handle);
    return x;
  }

  VoiceGuardChooser chooser({
    bool npuOnPhone = true,
    Future<File?> Function()? findNpu,
    bool recordLastWindow = true,
    Object? cpuLoadError,
    FakeVoiceGuardEngine Function()? cpu,
  }) => VoiceGuardChooser(
    createCpu: () {
      final e = cpu?.call() ?? FakeVoiceGuardEngine(modelId: ModelFiles.xlsrId, defaultLogit: -3, loadError: cpuLoadError);
      cpuEngines.add(e);
      return e;
    },
    createNpu: (f, sha) => NpuVoiceGuardEngine(
      modelPath: f.path,
      sha256: sha,
      prefs: prefs,
      channel: channel,
      recordLastWindow: recordLastWindow,
    ),
    channel: channel,
    settings: settings,
    findNpu: findNpu ?? () async => npuOnPhone ? npuOnnx : null,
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
      expect((h.calls.firstWhere((c) => c.method == 'infer').arguments as Map)['window'], isA<Float32List>());
    });

    test('a failed NPU load falls back to the CPU and is remembered for this model and build', () async {
      final h = host()..loadCode = 'ort';
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(e.npuError, contains('5000'));
      expect(e.npuFailureRemembered, isTrue);
      expect(await settings.failureFor(key), contains('5000'));
      await e.unload();
      final next = chooser();
      await next.load();
      expect(next.onNpu, isFalse);
      expect(next.npuWanted, isFalse);
      expect(h.count('load'), 1, reason: 'no second NPU try on the same build');
    });

    test('an unsupported phone behaves as before: CPU, no NPU load', () async {
      final h = host(_Host(socModel: 'SM8650'));
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(e.npuSkipReason, contains('SM8975'));
      expect(h.count('load'), 0);
      expect(await settings.stored(), isNull);
    });

    test("the CPU pair pack's two halves pass through the chooser", () async {
      final e = chooser(npuOnPhone: false, cpu: _PairEngine.new);
      await e.load();
      expect(e.onNpu, isFalse);
      final out = await PairVoiceGuardEngine.run(e, window);
      expect([out.logit, out.spectra, out.w2v], [3.0, 4.0, 2.0]);
      expect(await e.infer(window), 3.0, reason: 'the port still gets the joined logit');
    });

    test('no NPU host at all (older APK) reads as unsupported', () async {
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
      expect(e.npuSkipReason, 'the NPU model is not on the phone');
      expect(h.count('load'), 0);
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

  // Finding 1: the failed window must be scored, not thrown.
  group('mid-call fallback', () {
    test('a failed NPU window is scored on the CPU and the CPU keeps the call', () async {
      final h = host()..script.add('failed');
      final e = chooser();
      await e.load();
      expect(await e.infer(window), -3, reason: 'the same window, scored on the CPU');
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(await e.infer(window), -3);
      expect(h.count('unload'), 1);
      expect(await settings.failureFor(key), contains('SSR'), reason: 'the code and message are kept');
    });

    test('through VoiceGuardRunner, VoiceGuard keeps scoring after the NPU fails', () async {
      final h = host()..script.addAll([2.5, 'failed']);
      final clock = FakeClock();
      final VoiceGuardEngine e = chooser();
      final runner = VoiceGuardRunner(engine: e, clock: clock);
      final scores = <VoiceScore>[];
      runner.scores.listen(scores.add);
      expect(await runner.onRinging(), isTrue);
      runner.startCall(outgoing: false);
      runner.setSpeakerOn(true);
      for (var i = 0; i < 100; i++) {
        clock.advance(const Duration(milliseconds: 100));
        runner.addPcm(_speech(1600, i * 1600));
        await pumpEventQueue(times: 5);
      }
      expect(runner.available, isTrue, reason: 'the old code rethrew, and the runner gave up for the call');
      expect(scores.length, greaterThanOrEqualTo(3));
      expect(scores.first.modelId, ModelFiles.npuId);
      expect(scores.skip(1).every((s) => s.modelId == ModelFiles.xlsrId), isTrue);
      expect(h.count('infer'), 2, reason: 'nothing more is sent to the NPU');
      await runner.dispose();
    });

    test('a window over 4 s after the warm-up keeps its NPU score, and the CPU takes the next one', () async {
      final h = host();
      final e = chooser();
      await e.load();
      expect(await e.infer(window), 2.5); // warm-up
      h.ms = 4500;
      expect(await e.infer(window), 2.5, reason: 'the slow score still counts');
      expect(e.modelId, ModelFiles.npuId, reason: 'the runner reads the model id after the window');
      expect(await settings.failureFor(key), contains('4500 ms'));
      expect(await e.infer(window), -3);
      expect(e.onNpu, isFalse);
      expect(h.count('unload'), 1, reason: 'the NPU is unloaded before the CPU model loads');
    });

    // Recheck M4.
    test('through VoiceGuardRunner, the slow window is labelled with the NPU model, not the CPU one', () async {
      host().script.addAll([
        {'logit': 2.5, 'ms': 60},
        {'logit': 2.0, 'ms': 4500},
      ]);
      final clock = FakeClock();
      final runner = VoiceGuardRunner(engine: chooser(), clock: clock);
      final scores = <VoiceScore>[];
      runner.scores.listen(scores.add);
      expect(await runner.onRinging(), isTrue);
      runner.startCall(outgoing: false);
      runner.setSpeakerOn(true);
      for (var i = 0; i < 100; i++) {
        clock.advance(const Duration(milliseconds: 100));
        runner.addPcm(_speech(1600, i * 1600));
        await pumpEventQueue(times: 5);
      }
      expect(scores.length, greaterThanOrEqualTo(3));
      expect(scores[0].modelId, ModelFiles.npuId);
      expect((scores[1].modelId, scores[1].logit), (ModelFiles.npuId, 2.0), reason: 'the slow NPU score');
      expect(scores.skip(2).every((s) => s.modelId == ModelFiles.xlsrId && s.logit == -3), isTrue);
      expect(runner.available, isTrue);
      await runner.dispose();
    });

    test('if the CPU model does not load after a slow window, the NPU keeps the call', () async {
      final h = host();
      final e = chooser(cpuLoadError: StateError('no int8 model'));
      await e.load();
      await e.infer(window); // warm-up
      h.ms = 4500;
      await e.infer(window); // slow
      h.ms = 60;
      expect(await e.infer(window), 2.5, reason: 'the old code lost VoiceGuard here');
      expect(e.onNpu, isTrue);
      expect(h.count('load'), 2, reason: 'unloaded, the CPU failed, the NPU loaded again');
    });
  });

  // Finding 3.
  group('timeouts', () {
    test('a hung window falls to the CPU without waiting on the blocked host', () async {
      final h = host()..script.add('hang');
      final e = chooser();
      await e.load();
      expect(await e.infer(window), -3);
      expect(e.onNpu, isFalse);
      expect(h.count('abandon'), 1, reason: 'the host closes the session when the call ends');
      expect(h.count('unload'), 0, reason: 'unload would queue behind the hung call');
      expect(await settings.failureFor(key), contains('took over'));
    });

    // Recheck H2.
    test('a hung load falls to the CPU and abandons the load; "Try the NPU again" works with no restart', () async {
      final h = host()..loadHangs = true;
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(h.count('abandon'), 1);
      expect(await settings.failureFor(key), contains('took over'));
      // Debug: "Try the NPU again". The slow load has ended on the host.
      await settings.clearFailure();
      final next = chooser();
      await next.load();
      expect(next.onNpu, isTrue, reason: 'the old code kept a process-wide "hung" latch');
      expect(h.count('load'), 2);
    });

    test('while the host is still busy with the timed-out call, a load answers busy and is not remembered', () async {
      final h = host()..loadCode = 'busy';
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(await settings.stored(), isNull);
      h.loadCode = 'ok';
      final next = chooser();
      await next.load();
      expect(next.onNpu, isTrue, reason: 'once the host is free, the NPU is used again');
    });

    test("a probe the host itself failed is not read as the phone's facts", () async {
      messenger.setMockMethodCallHandler(
        methodChannel,
        (c) async => {'ok': false, 'code': 'host', 'error': 'DeadObjectException: '},
      );
      final p = await channel.probe();
      expect(p.supported, isFalse);
      expect(p.reason, contains('DeadObjectException'));
      expect(p.reason, isNot(contains('Android is older')));
    });

    test('a probe that does not answer reads as unsupported', () async {
      messenger.setMockMethodCallHandler(methodChannel, (c) => Completer<Object?>().future);
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isFalse);
    });
  });

  // Finding 4.
  group('what is remembered', () {
    test('a busy NPU (the other engine holds it) uses the CPU and is not remembered', () async {
      host().loadCode = 'busy';
      final e = chooser();
      await e.load();
      expect(e.onNpu, isFalse);
      expect(e.npuFailureRemembered, isFalse);
      expect(await settings.stored(), isNull);
    });

    test('missing files and host errors are not remembered', () async {
      for (final code in ['missing', 'host']) {
        host().loadCode = code;
        final e = chooser();
        await e.load();
        expect(e.onNpu, isFalse, reason: code);
        expect(await settings.stored(), isNull, reason: code);
      }
    });

    test('a busy window uses the CPU and is not remembered', () async {
      host().script.add('busy');
      final e = chooser();
      await e.load();
      expect(await e.infer(window), -3);
      expect(await settings.stored(), isNull);
    });

    test('a storage error while counting never fails the window or blocks the NPU', () async {
      host();
      final e = chooser();
      await e.load();
      prefs.fail.add('writes');
      for (var i = 0; i < 12; i++) {
        expect(await e.infer(window), 2.5);
      }
      expect(e.onNpu, isTrue);
      prefs.fail.remove('writes');
      expect(await settings.stored(), isNull);
    });

    test('a new app or system build gets a new try', () async {
      host();
      await settings.rememberFailure(NpuSettings.keyFor('older/build|41'), 'failed on the old build');
      final e = chooser();
      await e.load();
      expect(e.onNpu, isTrue);
    });

    test('a record from before the build key gets a new try', () async {
      host();
      prefs.values[NpuSettings.failedKey] = '{"sha256":"${ModelFiles.expectedNpuBinSha256}","error":"old","at":1}';
      final e = chooser();
      await e.load();
      expect(e.onNpu, isTrue);
    });

    test('the key holds both model hashes and the build', () {
      expect(key, contains(ModelFiles.expectedNpuBinSha256));
      expect(key, contains(ModelFiles.expectedNpuOnnxSha256));
      expect(key, endsWith(_build));
    });
  });

  // Finding 5.
  group('support rule', () {
    Map<String, Object?> facts({String maker = 'QTI', String soc = 'SM8975', int sdk = 36}) => {
      'sdkInt': sdk,
      'socManufacturer': maker,
      'socModel': soc,
      'providers': ['QNN', 'CPU'],
    };

    test('manufacturer without case, chip by prefix', () {
      for (final maker in ['QTI', 'qti', 'Qualcomm', ' QUALCOMM ']) {
        expect(NpuProbe.fromFacts(facts(maker: maker)).supported, isTrue, reason: maker);
      }
      for (final soc in ['SM8975', 'SM8975P', 'sm8975-ab', 'SM8975-AC']) {
        expect(NpuProbe.fromFacts(facts(soc: soc)).supported, isTrue, reason: soc);
      }
    });

    test('other chips, makers, old Android and no QNN are not supported', () {
      expect(NpuProbe.fromFacts(facts(soc: 'SM8650')).supported, isFalse);
      expect(NpuProbe.fromFacts(facts(soc: 'SM8650'), anySnapdragon: true).supported, isTrue);
      expect(NpuProbe.fromFacts(facts(maker: 'Samsung', soc: 's5e9945'), anySnapdragon: true).supported, isFalse);
      expect(NpuProbe.fromFacts(facts(sdk: 30)).supported, isFalse);
      expect(
        NpuProbe.fromFacts({
          ...facts(),
          'providers': ['CPU'],
        }).supported,
        isFalse,
      );
    });

    test('Debug "any Snapdragon" applies on the Dart side', () async {
      host(_Host(socModel: 'SM8650'));
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isFalse);
      await settings.setAnySnapdragon(true);
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isTrue);
    });
  });

  // Finding 8.
  group('a failing check never costs VoiceGuard', () {
    test('an unreadable model folder falls to the CPU', () async {
      host();
      final e = chooser(findNpu: () async => throw const FileSystemException('gone', '/models'));
      await e.load();
      expect(e.isLoaded, isTrue);
      expect(e.modelId, ModelFiles.xlsrId);
      expect(await settings.stored(), isNull);
    });

    test('unreadable preferences fall to the CPU', () async {
      host();
      prefs.fail.add('reads');
      final e = chooser();
      await e.load();
      expect(e.isLoaded, isTrue);
      expect(e.modelId, ModelFiles.xlsrId);
    });
  });

  // Finding 9.
  test('a non-finite NPU score is never returned: the CPU scores that window', () async {
    for (final bad in ['nan', 'inf']) {
      host().script.add(bad);
      final e = chooser();
      await e.load();
      final logit = await e.infer(window);
      expect(logit, -3, reason: bad);
      expect(logit.isFinite, isTrue);
      expect(await settings.failureFor(key), contains('finite'));
      await settings.clearFailure();
    }
  });

  // Finding 11.
  group('On-phone AI facts', () {
    test('the model check does not write "Last window"', () async {
      host();
      final e = chooser(recordLastWindow: false);
      await e.load();
      await e.infer(window);
      await e.unload();
      expect(await WindowCounter.lastWindow(prefs: prefs), isNull);
      expect(await WindowCounter.windowsToday(prefs: prefs), 1);
    });

    test("a newer call window from another model hides the check's time, hash and note", () {
      final f = mergeOnPhoneAiFacts(
        last: {
          'modelId': ModelFiles.aasistId,
          'provider': 'CPU',
          'ms': 42,
          'sha256': 'abc',
          'xlsrTooSlowMs': 5210,
          'at': 1,
        },
        window: {'modelId': ModelFiles.npuId, 'provider': 'QNN_HTP', 'ms': 61, 'at': 2},
      );
      expect(f.modelId, ModelFiles.npuId);
      expect(f.executionProvider, 'QNN_HTP');
      expect(f.msPerWindow, 61);
      expect(f.sha256, isNull);
      expect(f.xlsrTooSlowMs, isNull);
      expect(f.lastWindowMs, 61);
    });

    test('a newer window from the same model keeps the check facts', () {
      final f = mergeOnPhoneAiFacts(
        last: {'modelId': ModelFiles.npuId, 'provider': 'QNN_HTP', 'ms': 63, 'sha256': 'abc', 'at': 1},
        window: {'modelId': ModelFiles.npuId, 'provider': 'QNN_HTP', 'ms': 58, 'at': 2},
      );
      expect(f.msPerWindow, 63);
      expect(f.sha256, 'abc');
      expect(f.lastWindowMs, 58);
    });
  });

  // Findings 1 and 6, in the model check.
  group('model check', () {
    final fetches = <({bool npu, bool mobile})>[];
    final events = <String>[];
    Object? int8Error;
    Object? npuError;
    setUp(() {
      fetches.clear();
      events.clear();
      int8Error = null;
      npuError = null;
    });

    Future<void> fetch({
      required bool npu,
      required bool allowMobileData,
      void Function(ModelDownloadProgress)? onProgress,
    }) async {
      fetches.add((npu: npu, mobile: allowMobileData));
      events.add(npu ? 'fetch npu' : 'fetch int8');
      if (npu && npuError != null) throw npuError!;
      if (!npu && int8Error != null) throw int8Error!;
    }

    Future<ModelCheckResult> run({required bool mobile, Future<NpuPlan> Function()? plan}) async {
      final r = await runVoiceModelCheck(
        plan: plan ?? () => NpuPlan.decide(channel: channel, settings: settings),
        fetch: fetch,
        createEngine: chooser,
        allowMobileData: mobile,
        deleteNpuModel: () async => events.add('delete npu'),
      );
      return r;
    }

    // Recheck M5.
    test('after an NPU failure the NPU model is deleted before the int8 download', () async {
      host().loadCode = 'ort';
      await run(mobile: false);
      expect(events, ['fetch npu', 'delete npu', 'fetch int8']);
    });

    test('a download error keeps its plain message for the screen', () async {
      host();
      npuError = ModelDownloadNoSpace(neededBytes: 795000000, freeBytes: 400000000);
      final r = await run(mobile: false);
      expect(r.downloadError, 'The voice model needs 795 MB free, and the phone has 400 MB');
      expect(r.downloadNeedsWifi, isFalse);
    });

    test('a slow NPU window during the check fetches int8 too', () async {
      host().script.addAll([
        {'logit': 2.5, 'ms': 60},
        {'logit': 2.5, 'ms': 4500},
      ]);
      final r = await run(mobile: false);
      expect(events, ['fetch npu', 'delete npu', 'fetch int8']);
      expect(r.modelId, ModelFiles.xlsrId);
      expect(r.error, isNull);
    });

    // Recheck L7.
    test('a plan that throws still checks the model, on the CPU', () async {
      host();
      final r = await run(mobile: false, plan: () async => throw PlatformException(code: 'prefs'));
      expect(r.error, isNull);
      expect(fetches, [(npu: false, mobile: false)]);
    });

    // Recheck L9.
    test('a Wi-Fi wait after a failed first download shows only the Wi-Fi note', () async {
      host().loadCode = 'ort';
      npuError = const ModelDownloadException('Download failed: HTTP 500');
      int8Error = const ModelDownloadNeedsWifi();
      final r = await run(mobile: false);
      expect(r.downloadNeedsWifi, isTrue);
      expect(r.downloadError, isNull);
    });

    test('an NPU load failure fetches int8 on Wi-Fi only, even after the User allowed mobile data', () async {
      host().loadCode = 'ort';
      int8Error = const ModelDownloadNeedsWifi();
      final r = await run(mobile: true);
      expect(fetches, [(npu: true, mobile: true), (npu: false, mobile: false)]);
      expect(r.downloadNeedsWifi, isTrue, reason: 'the User is asked again');
      expect(r.downloadMegabytes, 356, reason: 'with the int8 size');
      expect(r.error, isNull);
    });

    test('an NPU window failure during the check still passes, on the CPU', () async {
      host().script.add('failed');
      final r = await run(mobile: false);
      expect(r.error, isNull, reason: 'the old code reported "Model check failed"');
      expect(r.modelId, ModelFiles.xlsrId);
      expect(fetches.last, (npu: false, mobile: false), reason: 'int8 is fetched for the CPU');
    });

    test('a check on the NPU fetches only the NPU model', () async {
      host();
      final r = await run(mobile: false);
      expect(r.modelId, ModelFiles.npuId);
      expect(r.executionProvider, 'QNN_HTP');
      expect(fetches, [(npu: true, mobile: false)]);
      expect(r.downloadMegabytes, 645);
    });
  });

  group('download choice', () {
    test('a supported phone downloads the NPU model instead of int8, and shows its size', () async {
      host();
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isTrue);
      expect(ModelDownload.megabytesFor(npu: true), 645);
      expect(ModelDownload.megabytesFor(npu: false), 356);
    });

    test('an unsupported phone, or the switch off, downloads int8', () async {
      host(_Host(socModel: 'SM8650'));
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isFalse);
      host();
      await settings.setUseNpu(false);
      expect((await NpuPlan.decide(channel: channel, settings: settings)).wanted, isFalse);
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

/// A CPU engine whose pack gives both halves of the pair.
class _PairEngine extends FakeVoiceGuardEngine implements PairVoiceGuardEngine {
  _PairEngine() : super(modelId: ModelFiles.pairId, defaultLogit: 3.0);

  @override
  Future<VoiceLogits> inferPair(Float32List window) async =>
      (logit: await infer(window), spectra: 4.0, w2v: 2.0);
}
