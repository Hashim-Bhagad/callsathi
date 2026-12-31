import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/adapters/model_switch.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:flutter_test/flutter_test.dart';

import 'platform/fake_model_file.dart';

/// FINAL_PLAN 8: AASIST-L "if XLS-R exceeds 4 s a window".
class _Memory implements SlowModelMemory {
  int? ms;
  @override
  Future<int?> xlsrTooSlowMs() async => ms;
  @override
  Future<void> rememberXlsrTooSlow(int ms) async => this.ms = ms;
}

class _BrokenMemory implements SlowModelMemory {
  @override
  Future<int?> xlsrTooSlowMs() async => throw StateError('prefs unreadable');
  @override
  Future<void> rememberXlsrTooSlow(int ms) async {}
}

class _Rig {
  _Rig({Duration xlsrLatency = const Duration(seconds: 5), this.fallbackLoadError, String bigId = ModelFiles.xlsrId}) {
    engine = SlowModelSwitch(
      create: ({required skipXlsr}) {
        final e = skipXlsr
            ? FakeVoiceGuardEngine(
                modelId: ModelFiles.aasistId,
                isWeakFallback: true,
                clock: clock,
                latency: const Duration(milliseconds: 90),
                defaultLogit: -1,
                loadError: fallbackLoadError,
              )
            : FakeVoiceGuardEngine(modelId: bigId, clock: clock, latency: xlsrLatency);
        created.add(e);
        return e;
      },
      memory: memory,
      clock: clock,
      saveFacts: (f) async => facts.add(f),
    );
  }

  final clock = FakeClock();
  final memory = _Memory();
  final Object? fallbackLoadError;
  final created = <FakeVoiceGuardEngine>[];
  final facts = <Map<String, Object?>>[];
  late final SlowModelSwitch engine;
  final window = Float32List(64600);

  FakeVoiceGuardEngine get xlsr => created.firstWhere((e) => e.modelId == ModelFiles.xlsrId);
}

void main() {
  test('a measured XLS-R window over 4 s switches to AASIST-L on the next window', () async {
    final r = _Rig(xlsrLatency: const Duration(milliseconds: 4500));
    await r.engine.load();
    expect(r.engine.modelId, ModelFiles.xlsrId);
    await r.engine.infer(r.window); // warm-up, not measured
    expect(r.engine.modelId, ModelFiles.xlsrId);
    // The slow window itself still carries XLS-R's id and thresholds.
    await r.engine.infer(r.window); // 4.5 s
    expect(r.engine.modelId, ModelFiles.xlsrId);
    expect(r.engine.isWeakFallback, isFalse);
    expect(r.engine.switchPending, isTrue);

    // The next window switches to AASIST-L before running.
    expect(await r.engine.infer(r.window), -1, reason: 'AASIST-L answers now');
    expect(r.engine.modelId, ModelFiles.aasistId);
    expect(r.engine.isWeakFallback, isTrue, reason: "AASIST-L's ai state never counts toward Likely scam");
    expect(r.engine.isLoaded, isTrue);
    expect(r.xlsr.unloads, 1, reason: 'XLS-R leaves memory');
    expect(r.memory.ms, 4500);
    expect(r.engine.xlsrTooSlowMs, 4500);
    expect(r.facts, isEmpty, reason: "AASIST-L's first window is its warm-up");
    await r.engine.infer(r.window);
    expect(r.facts.single, containsPair('modelId', ModelFiles.aasistId));
    expect(r.facts.single, containsPair('ms', 90));
    expect(r.facts.single, containsPair('xlsrTooSlowMs', 4500));

    // Unload after the call and load for the next one: still AASIST-L.
    await r.engine.unload();
    await r.engine.load();
    expect(r.engine.modelId, ModelFiles.aasistId);
    expect(r.created.where((e) => e.modelId == ModelFiles.xlsrId), hasLength(1));
  });

  test('4 s exactly and a slow warm-up window keep XLS-R', () async {
    final r = _Rig(xlsrLatency: const Duration(seconds: 6));
    await r.engine.load();
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.xlsrId, reason: 'the first window warms the session');
    r.xlsr.latency = const Duration(seconds: 4);
    await r.engine.infer(r.window);
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.xlsrId);
    expect(r.memory.ms, isNull);
  });

  test('a remembered slow XLS-R loads AASIST-L straight away (model check and later calls)', () async {
    final r = _Rig()..memory.ms = 5200;
    await r.engine.load();
    expect(r.engine.modelId, ModelFiles.aasistId);
    expect(r.engine.isLoaded, isTrue);
    expect(r.engine.xlsrTooSlowMs, 5200);
    expect(r.created.where((e) => e.modelId == ModelFiles.xlsrId).single.loads, 0, reason: 'XLS-R never loads');
  });

  test('if AASIST-L cannot load, XLS-R keeps running', () async {
    final r = _Rig(fallbackLoadError: StateError('no asset'));
    await r.engine.load();
    await r.engine.infer(r.window);
    await r.engine.infer(r.window);
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.xlsrId);
    expect(r.engine.isLoaded, isTrue);
    expect(r.memory.ms, isNull);
  });

  // Recheck L7.
  test('an unreadable slow-model fact still loads XLS-R', () async {
    final e = SlowModelSwitch(
      create: ({required skipXlsr}) =>
          FakeVoiceGuardEngine(modelId: skipXlsr ? ModelFiles.aasistId : ModelFiles.xlsrId),
      memory: _BrokenMemory(),
    );
    await e.load();
    expect(e.isLoaded, isTrue);
    expect(e.modelId, ModelFiles.xlsrId);
  });

  test('the pair keeps running at 8 s a window, and leaves over 15 s', () async {
    final r = _Rig(xlsrLatency: const Duration(seconds: 8), bigId: ModelFiles.pairId);
    await r.engine.load();
    await r.engine.infer(r.window);
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.pairId);
    r.created.first.latency = const Duration(seconds: 16);
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.pairId, reason: 'slow window keeps pair id and thresholds');
    expect(r.engine.isWeakFallback, isFalse);
    await r.engine.infer(r.window);
    expect(r.engine.modelId, ModelFiles.aasistId);
  });

  test('a pair file with the wrong hash is not used', () async {
    final dir = Directory.systemTemp.createTempSync('pair');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(await ModelFiles.findPair(dirs: [dir]), isNull);
    File('${dir.path}/${ModelFiles.pairId}.onnx').writeAsStringSync('not the model');
    final warnings = <String>[];
    expect(await ModelFiles.findPair(dirs: [dir], onWarning: warnings.add), isNull);
    expect(warnings, hasLength(1));
  });

  group('the default order: v0.4 first, older models only without it', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('order'));
    tearDown(() => dir.deleteSync(recursive: true));

    void xlsr() => fakeModel('${dir.path}/${ModelFiles.xlsrId}.onnx', 16, ModelFiles.expectedXlsrSha256);
    void pairV02() => fakeModel('${dir.path}/${ModelFiles.pairId}.onnx', 16, ModelFiles.expectedPairSha256);
    void pairV04() =>
        fakeModel('${dir.path}/${ModelFiles.pairV04FileName}', ModelFiles.pairV04Bytes, ModelFiles.expectedPairV04Sha256);
    void xlsrNpu() {
      fakeModel('${dir.path}/${ModelFiles.npuDirName}/model.onnx', ModelFiles.npuOnnxBytes, ModelFiles.expectedNpuOnnxSha256);
      fakeModel('${dir.path}/${ModelFiles.npuDirName}/model.bin', ModelFiles.npuBinBytes, ModelFiles.expectedNpuBinSha256);
    }

    void pairV04Npu() {
      final d = '${dir.path}/${ModelFiles.pairV04NpuDirName}';
      fakeModel('$d/model.onnx', ModelFiles.pairV04NpuOnnxBytes, ModelFiles.expectedPairV04NpuOnnxSha256);
      fakeModel('$d/model.bin', ModelFiles.pairV04NpuBinBytes, ModelFiles.expectedPairV04NpuBinSha256);
    }

    Future<String?> cpu() async => (await ModelFiles.bigCpuModel(dirs: [dir]))?.modelId;
    Future<String?> npu() async => switch (await ModelFiles.findPreferredNpu(dirs: [dir])) {
      final f? => ModelFiles.npuModelOf(f).modelId,
      null => null,
    };

    test('CPU: v0.4, else the v0.2 pair, else XLS-R, else none (AASIST-L)', () async {
      expect(await cpu(), isNull);
      xlsr();
      expect(await cpu(), ModelFiles.xlsrId);
      pairV02();
      expect(await cpu(), ModelFiles.pairId, reason: 'exactly as before v0.4');
      pairV04();
      expect(await cpu(), ModelFiles.pairV04Id);
    });

    test('a v0.4 file that does not match its pin keeps the phone on its old model', () async {
      pairV02();
      fakeModel('${dir.path}/${ModelFiles.pairV04FileName}', ModelFiles.pairV04Bytes, 'c' * 64);
      expect(await cpu(), ModelFiles.pairId);
    });

    test('a half-downloaded v0.4 (the part file) is never used', () async {
      pairV02();
      File('${dir.path}/${ModelFiles.pairV04FileName}.part').writeAsStringSync('partial');
      expect(await cpu(), ModelFiles.pairId);
    });

    test('NPU: the v0.4 build first, with its own model id', () async {
      xlsrNpu();
      pairV04Npu();
      expect(await npu(), ModelFiles.pairV04NpuId);
    });

    test('NPU: with v0.4 int8 here and no v0.4 NPU build, the CPU runs v0.4 instead of the XLS-R NPU model', () async {
      xlsrNpu();
      pairV04();
      expect(await npu(), isNull);
      expect(await cpu(), ModelFiles.pairV04Id);
    });

    test('NPU: without any v0.4 file, the XLS-R NPU model as before', () async {
      xlsrNpu();
      pairV02();
      expect(await npu(), ModelFiles.npuId);
    });

    test('NPU: a v0.4 build missing model.bin falls back like it was not there', () async {
      xlsrNpu();
      fakeModel(
        '${dir.path}/${ModelFiles.pairV04NpuDirName}/model.onnx',
        ModelFiles.pairV04NpuOnnxBytes,
        ModelFiles.expectedPairV04NpuOnnxSha256,
      );
      expect(await npu(), ModelFiles.npuId);
    });
  });
}
