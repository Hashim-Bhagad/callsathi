import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/adapters/model_switch.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:flutter_test/flutter_test.dart';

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
  test('a measured XLS-R window over 4 s switches to AASIST-L for the rest of the session', () async {
    final r = _Rig(xlsrLatency: const Duration(milliseconds: 4500));
    await r.engine.load();
    expect(r.engine.modelId, ModelFiles.xlsrId);
    await r.engine.infer(r.window); // warm-up, not measured
    expect(r.engine.modelId, ModelFiles.xlsrId);
    await r.engine.infer(r.window); // 4.5 s
    expect(r.engine.modelId, ModelFiles.aasistId);
    expect(r.engine.isWeakFallback, isTrue, reason: "AASIST-L's ai state never counts toward Likely scam");
    expect(r.engine.isLoaded, isTrue);
    expect(r.xlsr.unloads, 1, reason: 'XLS-R leaves memory');
    expect(r.memory.ms, 4500);
    expect(r.engine.xlsrTooSlowMs, 4500);
    expect(await r.engine.infer(r.window), -1, reason: 'AASIST-L answers now');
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
}
