import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/src/brain/model_lifecycle.dart' show SerializedVoiceGuard;
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A pair engine whose pack gives both halves.
class FakePairEngine extends FakeVoiceGuardEngine implements PairVoiceGuardEngine {
  FakePairEngine({super.clock}) : super(modelId: voicePairModelId);

  double spectra = 4.0;
  double w2v = 2.0;

  @override
  Future<VoiceLogits> inferPair(Float32List window) async {
    await infer(window);
    return (logit: (spectra + w2v) / 2, spectra: spectra, w2v: w2v);
  }
}

/// Today's rule, written out by hand: p = sigmoid(logit - 2.5), ai when 2 of
/// the last 3 reach 0.92, unsure when the median of the last 5 of p - 0.50
/// is >= 0, unknown under 3 windows.
List<VoiceState> todaysPairStates(List<double> logits) {
  final ps = <double>[];
  final out = <VoiceState>[];
  for (final l in logits) {
    ps.add(1 / (1 + math.exp(-(l - 2.5))));
    if (ps.length < 3) {
      out.add(VoiceState.unknown);
      continue;
    }
    if (ps.sublist(ps.length - 3).where((p) => p >= 0.92).length >= 2) {
      out.add(VoiceState.ai);
      continue;
    }
    final last5 = [for (final p in ps.sublist(math.max(0, ps.length - 5))) p - 0.5]..sort();
    final m = last5.length ~/ 2;
    final median = last5.length.isOdd ? last5[m] : (last5[m - 1] + last5[m]) / 2;
    out.add(median >= 0 ? VoiceState.unsure : VoiceState.human);
  }
  return out;
}

const fixedLogits = [0.0, 1.0, 3.0, 5.5, 6.0, 2.0, 5.6, 5.7, 1.0, 0.0, -1.0, 2.6, 2.7, 2.4, 6.0, 5.0, -2.0];

void main() {
  group('per-source thresholds', () {
    final mic = const ModelThresholds(tLo: 0.6, tHi: 0.95, offset: 3.0);
    final pack = ModelThresholds(tLo: 0.5, tHi: 0.92, offset: 2.5, bySource: {VoiceSource.mic: mic});

    test('a source with its own entry uses it; the rest use the model\'s', () {
      expect(pack.forSource(VoiceSource.mic), mic);
      expect(pack.forSource(VoiceSource.callAudio), pack);
      expect(pack.forSource(VoiceSource.other), pack);
      final policy = TrustPolicy.seed.withModel(voicePairModelId, pack);
      expect(policy.forWindow(voicePairModelId, VoiceSource.mic), mic);
      expect(policy.forWindow(voicePairModelId, VoiceSource.callAudio).offset, 2.5);
      // Another model is untouched.
      expect(policy.forWindow(xlsr, VoiceSource.mic), ModelThresholds.seed);
    });

    test('the tracker judges each window with its own source', () {
      final t = VoiceStateTracker(policy: TrustPolicy.seed.withModel(voicePairModelId, pack));
      final a = t.add(const VoiceScore(logit: 3.0, modelId: voicePairModelId, atMs: 0, source: VoiceSource.mic));
      final b = t.add(const VoiceScore(logit: 3.0, modelId: voicePairModelId, atMs: 1, source: VoiceSource.callAudio));
      expect([a.tLo, a.tHi, a.p], [0.6, 0.95, 0.5]); // sigmoid(3 - 3)
      expect([b.tLo, b.tHi], [0.5, 0.92]);
      expect(b.p, closeTo(1 / (1 + math.exp(-0.5)), 1e-12));
    });

    test('JSON: a partial source entry takes the rest from its model', () {
      final t = ModelThresholds.fromJson({
        't_lo': 0.5,
        't_hi': 0.92,
        'c': 2.5,
        'w': 0.7,
        'sources': {
          'mic': {'t_hi': 0.97},
          'call_audio': {'c': 2.0, 'w': 0.4},
        },
      });
      final m = t.forSource(VoiceSource.mic);
      expect([m.tLo, m.tHi, m.offset, m.spectraWeight], [0.5, 0.97, 2.5, 0.7]);
      final c = t.forSource(VoiceSource.callAudio);
      expect([c.tLo, c.tHi, c.offset, c.spectraWeight], [0.5, 0.92, 2.0, 0.4]);
      expect(t.forSource(VoiceSource.other), t);
      expect(ModelThresholds.fromJson(t.toJson()), t, reason: 'round trip');
      expect(TrustPolicy.decode(TrustPolicy.seed.withModel(voicePairModelId, t).encode()).forModel(voicePairModelId), t);
    });

    test('fallback: no sources, unknown names and missing fields give today\'s values', () {
      final t = ModelThresholds.fromJson({
        'sources': {'speaker': {'t_hi': 0.99}},
      });
      expect(t, ModelThresholds.seed);
      for (final s in VoiceSource.values) {
        expect(TrustPolicy.seed.forWindow(voicePairModelId, s), pairSeed);
        expect(TrustPolicy.seed.forWindow(xlsr, s), ModelThresholds.seed);
      }
      // A default entry serialises exactly as before.
      expect(pairSeed.toJson(), {'t_lo': 0.5, 't_hi': 0.92, 'c': 2.5});
    });

    test('a bad source entry or weight is refused', () {
      expect(
        () => ModelThresholds.fromJson({
          'sources': {'mic': {'t_lo': 0.9, 't_hi': 0.5}},
        }),
        throwsFormatException,
      );
      expect(() => ModelThresholds.fromJson({'w': 1.5}), throwsFormatException);
      expect(() => ModelThresholds.fromJson({'sources': 3}), throwsFormatException);
      expect(() => ModelThresholds.fromJson({'t_hi': '0.9'}), throwsFormatException);
    });

    test('the Debug override sets T_lo and T_hi for every source, keeping c and w', () {
      final o = pack.withLevels(tLo: 0.4, tHi: 0.85);
      expect([o.tLo, o.tHi, o.offset], [0.4, 0.85, 2.5]);
      final m = o.forSource(VoiceSource.mic);
      expect([m.tLo, m.tHi, m.offset], [0.4, 0.85, 3.0]);
    });
  });

  group('weighted halves', () {
    test('w * spectra + (1 - w) * w2v, w 0.5 by default', () {
      const t = ModelThresholds();
      expect(t.logit(joined: 9, spectra: 4, w2v: 2), 3.0);
      const heavy = ModelThresholds(spectraWeight: 0.8);
      expect(heavy.logit(joined: 9, spectra: 4, w2v: 2), closeTo(3.6, 1e-12));
      expect(const ModelThresholds(spectraWeight: 0).logit(joined: 9, spectra: 4, w2v: 2), 2.0);
    });

    test('without both halves the joined logit is used', () {
      const t = ModelThresholds(spectraWeight: 0.8);
      expect(t.logit(joined: 9), 9);
      expect(t.logit(joined: 9, spectra: 4), 9);
      expect(const VoiceScore(logit: 1.5, modelId: voicePairModelId, atMs: 0).logitFor(t), 1.5);
    });

    test('the tracker uses the weight of the window\'s source', () {
      final policy = TrustPolicy.seed.withModel(
        voicePairModelId,
        const ModelThresholds(offset: 0, bySource: {VoiceSource.mic: ModelThresholds(offset: 0, spectraWeight: 1)}),
      );
      final t = VoiceStateTracker(policy: policy);
      const halves = (spectra: 2.0, w2v: -2.0);
      final call = t.add(
        VoiceScore(
          logit: 0,
          modelId: voicePairModelId,
          atMs: 0,
          source: VoiceSource.callAudio,
          spectraLogit: halves.spectra,
          w2vLogit: halves.w2v,
        ),
      );
      final mic = t.add(
        VoiceScore(
          logit: 0,
          modelId: voicePairModelId,
          atMs: 1,
          source: VoiceSource.mic,
          spectraLogit: halves.spectra,
          w2vLogit: halves.w2v,
        ),
      );
      expect(call.p, 0.5);
      expect(mic.p, closeTo(1 / (1 + math.exp(-2)), 1e-12));
    });
  });

  group('defaults keep today\'s verdicts', () {
    final expected = todaysPairStates(fixedLogits);

    test('the reference sequence covers every state', () {
      expect(expected.toSet(), {VoiceState.unknown, VoiceState.human, VoiceState.unsure, VoiceState.ai});
    });

    List<VoiceState> run(VoiceScore Function(int i, double l) score) {
      final t = VoiceStateTracker();
      return [
        for (var i = 0; i < fixedLogits.length; i++) (t..add(score(i, fixedLogits[i]))).state,
      ];
    }

    test('a joined logit from any source', () {
      expect(run((i, l) => VoiceScore(logit: l, modelId: voicePairModelId, atMs: i)), expected);
      for (final s in VoiceSource.values) {
        expect(run((i, l) => VoiceScore(logit: l, modelId: voicePairModelId, atMs: i, source: s)), expected, reason: '$s');
      }
    });

    test('halves whose average is the joined logit, from any source', () {
      for (final s in VoiceSource.values) {
        expect(
          run(
            (i, l) => VoiceScore(
              logit: l,
              modelId: voicePairModelId,
              atMs: i,
              source: s,
              spectraLogit: l + 1.25 * (i.isEven ? 1 : -1),
              w2vLogit: l - 1.25 * (i.isEven ? 1 : -1),
            ),
          ),
          expected,
          reason: '$s',
        );
      }
    });

    test('the same p for every window as the seed formula', () {
      final t = VoiceStateTracker();
      for (var i = 0; i < fixedLogits.length; i++) {
        final w = t.add(VoiceScore(logit: fixedLogits[i], modelId: voicePairModelId, atMs: i, source: VoiceSource.mic));
        expect(w.p, 1 / (1 + math.exp(-(fixedLogits[i] - 2.5))));
        expect([w.tLo, w.tHi], [0.5, 0.92]);
      }
    });
  });

  group('runner', () {
    late FakeClock clock;

    Future<void> feed(VoiceGuardRunner runner, double seconds, VoiceSource source) async {
      for (var i = 0; i < (seconds * 10).round(); i++) {
        clock.advance(const Duration(milliseconds: 100));
        runner.addPcm(bytesOf(speech(1600)), source: source);
        await pumpEventQueue(times: 2);
      }
    }

    Future<(VoiceGuardRunner, List<VoiceScore>)> start(VoiceGuardEngine engine) async {
      final runner = VoiceGuardRunner(engine: engine, clock: clock, fullWindowsOnly: true);
      final scores = <VoiceScore>[];
      runner.scores.listen(scores.add);
      expect(await runner.onRinging(), isTrue);
      runner.startCall(outgoing: false);
      runner.setSpeakerOn(true);
      return (runner, scores);
    }

    setUp(() => clock = FakeClock());

    test('each window carries its source; one that spans a change is other', () async {
      final (runner, scores) = await start(FakeVoiceGuardEngine(clock: clock));
      await feed(runner, 6, VoiceSource.callAudio);
      final firstMic = scores.length;
      expect(scores, isNotEmpty);
      expect(scores.every((s) => s.source == VoiceSource.callAudio), isTrue);
      await feed(runner, 2, VoiceSource.mic);
      expect(scores.length, greaterThan(firstMic));
      expect(scores.skip(firstMic).map((s) => s.source).toSet(), {VoiceSource.other});
      await feed(runner, 6, VoiceSource.mic);
      expect(scores.last.source, VoiceSource.mic);
      expect(scores.every((s) => s.spectraLogit == null && s.w2vLogit == null), isTrue);
    });

    test('without a source the windows are other, as before', () async {
      final (runner, scores) = await start(FakeVoiceGuardEngine(clock: clock));
      for (var i = 0; i < 60; i++) {
        clock.advance(const Duration(milliseconds: 100));
        runner.addPcm(bytesOf(speech(1600)));
        await pumpEventQueue(times: 2);
      }
      expect(scores, isNotEmpty);
      expect(scores.every((s) => s.source == VoiceSource.other), isTrue);
    });

    test('a pair pack\'s halves reach the score, through the serialising wrapper', () async {
      final pair = FakePairEngine(clock: clock);
      final (runner, scores) = await start(SerializedVoiceGuard(pair));
      await feed(runner, 6, VoiceSource.mic);
      expect(scores, isNotEmpty);
      final s = scores.last;
      expect([s.logit, s.spectraLogit, s.w2vLogit], [3.0, 4.0, 2.0]);
      expect(s.modelId, voicePairModelId);
      expect(s.toJson(), containsPair('spectra', 4.0));
      expect(s.toJson(), containsPair('source', 'mic'));
    });

    test('a single-output engine behind the wrapper gives no halves', () async {
      final engine = FakeVoiceGuardEngine(defaultLogit: 1.25);
      await engine.load();
      final r = await PairVoiceGuardEngine.run(SerializedVoiceGuard(engine), Float32List(64600));
      expect([r.logit, r.spectra, r.w2v], [1.25, null, null]);
    });
  });

  group('trust-check rows', () {
    test('a voice row records the source and the halves; the fit reads them back', () {
      const score = VoiceScore(
        logit: 3.0,
        modelId: voicePairModelId,
        atMs: 2000,
        source: VoiceSource.callAudio,
        spectraLogit: 4.0,
        w2vLogit: 2.0,
      );
      final nums = jsonEncode(score.toJson()).replaceAll('"', '""');
      final csv = 'call_id,model_id,t_ms,kind,value,numbers_json\n1,$voicePairModelId,2000,voice,human,"$nums"\n';
      final w = parseTrustCsv(csv)[1]!.windows.single;
      expect(w.source, VoiceSource.callAudio);
      expect([w.logit, w.spectraLogit, w.w2vLogit], [3.0, 4.0, 2.0]);
      // An older row has no source.
      final old = parseTrustCsv('call_id,model_id,t_ms,kind,value,numbers_json\n1,x,0,voice,human,"{""logit"":1.0}"\n');
      expect(old[1]!.windows.single.source, VoiceSource.other);
    });
  });
}
