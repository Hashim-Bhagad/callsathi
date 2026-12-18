// Per-capture-source VoiceGuard thresholds and the pair's weighted halves,
// on the app side: which source a call uses, the pack's calibration file,
// the Debug override on top, and the ONNX outputs a pair pack may give.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/debug/debug_screen.dart';
import 'package:callsathi/guard/call_audio.dart' show CallAudioVia;
import 'package:callsathi/guard/guard_brain.dart' show voiceSourceOf;
import 'package:callsathi/guard/guard_brain_binding.dart' show guardSettings;
import 'package:callsathi/guard/mic_capture.dart';
import 'package:callsathi/guard/voice_policy.dart';
import 'package:callsathi/platform/adapters/model_switch.dart';
import 'package:callsathi/platform/adapters/voiceguard_engine.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart';
import 'package:material_ui/material_ui.dart' show Key, Scrollable, Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

class _Mic implements PcmSource {
  @override
  Future<Stream<Uint8List>> start() async => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

class _Memory implements SlowModelMemory {
  @override
  Future<int?> xlsrTooSlowMs() async => null;
  @override
  Future<void> rememberXlsrTooSlow(int ms) async {}
}

class _PairEngine extends FakeVoiceGuardEngine implements PairVoiceGuardEngine {
  _PairEngine() : super(modelId: ModelFiles.pairId, defaultLogit: 3.0);

  @override
  Future<VoiceLogits> inferPair(Float32List window) async => (logit: await infer(window), spectra: 4.0, w2v: 2.0);
}

void main() {
  group('which source a call uses', () {
    test('call audio labels read as call audio, any mic as mic, nothing as no call', () {
      for (final v in CallAudioVia.values) {
        expect(voiceSourceOfLabel(v.label), VoiceSource.callAudio);
      }
      for (final m in MicInput.values) {
        expect(voiceSourceOfLabel(m.label), VoiceSource.mic);
      }
      expect(voiceSourceOfLabel(null), isNull);
    });

    test('a plain mic source is the mic; the Guard source is the mic until call audio runs', () async {
      expect(voiceSourceOf(_Mic()), VoiceSource.mic);
      SharedPreferences.setMockInitialValues({});
      final guard = GuardPcmSource(await SharedPreferences.getInstance());
      expect(guard.usesCallAudio, isFalse);
      expect(voiceSourceOf(guard), VoiceSource.mic);
    });
  });

  group('pack calibration file', () {
    late Directory a, b;
    setUp(() {
      a = Directory.systemTemp.createTempSync('pack_a');
      b = Directory.systemTemp.createTempSync('pack_b');
    });
    tearDown(() {
      a.deleteSync(recursive: true);
      b.deleteSync(recursive: true);
    });

    void write(Directory d, String modelId, Object json) =>
        File('${d.path}/${PackCalibration.fileName(modelId)}').writeAsStringSync(jsonEncode(json));

    test('read from next to the model; the first folder wins; a bad file is skipped', () {
      write(a, ModelFiles.pairId, {
        't_lo': 0.5,
        't_hi': 0.92,
        'c': 2.5,
        'w': 0.6,
        'sources': {
          'mic': {'t_lo': 0.6, 't_hi': 0.96, 'c': 3.0},
        },
      });
      write(b, ModelFiles.pairId, {'t_hi': 0.99});
      write(b, ModelFiles.xlsrId, {'t_lo': 0.9, 't_hi': 0.1});
      File('${a.path}/${ModelFiles.pairId}.onnx').writeAsStringSync('not json');
      final warnings = <String>[];
      final packs = PackCalibration.read([a, b, Directory('${a.path}/missing')], onWarning: warnings.add);
      expect(packs.keys, [ModelFiles.pairId]);
      final pair = packs[ModelFiles.pairId]!;
      expect(pair.spectraWeight, 0.6);
      expect(pair.forSource(VoiceSource.mic).tHi, 0.96);
      expect(pair.forSource(VoiceSource.callAudio).tHi, 0.92);
      expect(warnings.single, contains(ModelFiles.xlsrId));
    });

    test('no file: the policy is the seed for every source', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      final policy = effectiveTrustPolicy(db, packs: PackCalibration.read([a, b]));
      for (final s in VoiceSource.values) {
        expect(policy.forWindow(ModelFiles.pairId, s), pairSeed);
        expect(policy.forWindow(ModelFiles.xlsrId, s), ModelThresholds.seed);
        expect(policy.forWindow(ModelFiles.npuId, s), ModelThresholds.seed);
      }
    });
  });

  group('the policy a call uses', () {
    final pack = ModelThresholds.fromJson({
      't_lo': 0.55,
      't_hi': 0.9,
      'c': 2.0,
      'w': 0.7,
      'sources': {
        'mic': {'t_hi': 0.97, 'c': 3.0},
      },
    });

    test('the pack beats the seed and a stored fit', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      db.setMeta(TrustPolicy.metaKey, TrustPolicy.seed.withModel(ModelFiles.pairId, const ModelThresholds()).encode());
      final policy = effectiveTrustPolicy(db, packs: {ModelFiles.pairId: pack});
      expect(policy.forModel(ModelFiles.pairId), pack);
      expect(policy.forWindow(ModelFiles.pairId, VoiceSource.mic).offset, 3.0);
    });

    test('the Debug override beats the pack for every source, keeping c and w', () async {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      MemoryRepo(db).setPolicyOverride(ModelFiles.pairId, tLo: 0.4, tHi: 0.8);
      final policy = effectiveTrustPolicy(db, packs: {ModelFiles.pairId: pack});
      final call = policy.forWindow(ModelFiles.pairId, VoiceSource.callAudio);
      final mic = policy.forWindow(ModelFiles.pairId, VoiceSource.mic);
      expect([call.tLo, call.tHi, call.offset, call.spectraWeight], [0.4, 0.8, 2.0, 0.7]);
      expect([mic.tLo, mic.tHi, mic.offset, mic.spectraWeight], [0.4, 0.8, 3.0, 0.7]);
    });

    test('guardSettings with no packs is exactly the seed policy', () async {
      SharedPreferences.setMockInitialValues({});
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      final policy = guardSettings(await SharedPreferences.getInstance(), db).brain.policy;
      expect(policy.forModel(ModelFiles.pairId), TrustPolicy.seed.forModel(ModelFiles.pairId));
      expect(policy.forModel(ModelFiles.pairId), const ModelThresholds(tLo: 0.5, tHi: 0.92, offset: 2.5));
      final withPack = guardSettings(await SharedPreferences.getInstance(), db, packs: {ModelFiles.pairId: pack});
      expect(withPack.brain.policy.forModel(ModelFiles.pairId), pack);
    });
  });

  group('pair outputs', () {
    test('a single-output model reads its first output, as before', () {
      final out = OnnxVoiceGuardEngine.pickLogits(['output'], {'output': 1.5});
      expect([out.logit, out.spectra, out.w2v], [1.5, null, null]);
      // One half alone is not enough to weigh.
      final half = OnnxVoiceGuardEngine.pickLogits(['logit', 'spectra_logit'], {'logit': 1.5, 'spectra_logit': 9.0});
      expect([half.logit, half.spectra, half.w2v], [1.5, null, null]);
    });

    test('both halves come out; the joined logit is "logit", else another output, else their average', () {
      final named = OnnxVoiceGuardEngine.pickLogits(
        ['spectra_logit', 'w2v_logit', 'logit'],
        {'spectra_logit': 4.0, 'w2v_logit': 2.0, 'logit': 3.5},
      );
      expect([named.logit, named.spectra, named.w2v], [3.5, 4.0, 2.0]);
      final other = OnnxVoiceGuardEngine.pickLogits(
        ['spectra_logit', 'joined', 'w2v_logit'],
        {'spectra_logit': 4.0, 'w2v_logit': 2.0, 'joined': 3.25},
      );
      expect(other.logit, 3.25);
      final only = OnnxVoiceGuardEngine.pickLogits(
        ['spectra_logit', 'w2v_logit'],
        {'spectra_logit': 4.0, 'w2v_logit': 2.0},
      );
      expect([only.logit, only.spectra, only.w2v], [3.0, 4.0, 2.0]);
    });

    test('the slow-model switch passes the halves through', () async {
      final e = SlowModelSwitch(create: ({required skipXlsr}) => _PairEngine(), memory: _Memory());
      await e.load();
      final out = await PairVoiceGuardEngine.run(e, Float32List(64600));
      expect([out.logit, out.spectra, out.w2v], [3.0, 4.0, 2.0]);
      expect(await e.infer(Float32List(64600)), 3.0);
    });
  });

  group('Debug screen', () {
    testWidgets('shows the thresholds and weight in use for each source, read-only', (tester) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      await pumpApp(
        tester,
        overrides: [
          memoryDatabaseProvider.overrideWithValue(real),
          packCalibrationProvider.overrideWith(
            (ref) async => {
              ModelFiles.aasistId: ModelThresholds.fromJson({
                't_lo': 0.5,
                't_hi': 0.92,
                'c': 2.5,
                'sources': {
                  'mic': {'t_lo': 0.6, 't_hi': 0.96, 'w': 0.7},
                },
              }),
            },
          ),
        ],
      );
      ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).read(routerProvider).go(Routes.debug);
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('sourceThresholds'));
      await tester.scrollUntilVisible(card, 200, scrollable: find.byType(Scrollable).first);
      String line(VoiceSource s) => tester.widget<Text>(find.byKey(Key('sourceThresholds.${s.wire}'))).data!;
      expect(line(VoiceSource.callAudio), 'Call audio T_lo 0.50  T_hi 0.92  c 2.50  w 0.50');
      expect(line(VoiceSource.mic), 'Mic        T_lo 0.60  T_hi 0.96  c 2.50  w 0.70');
      expect(line(VoiceSource.other), 'Other      T_lo 0.50  T_hi 0.92  c 2.50  w 0.50');
      expect(find.text('In use by source. No call now.'), findsOneWidget);
      for (final w in tester.widgetList<Text>(find.descendant(of: card, matching: find.byType(Text)))) {
        expect(w.data!.contains('\u2014'), isFalse);
        expect(w.data!.toLowerCase().contains('fake'), isFalse);
      }
    });
  });
}
