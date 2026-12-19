import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

double rms(Float32List x) => math.sqrt(x.fold<double>(0, (s, v) => s + v * v) / x.length);

void main() {
  group('PCM ring', () {
    test('keeps the newest 8 s, contiguous and in order', () {
      final ring = PcmRing();
      final a = Int16List.fromList(List.generate(100000, (i) => i % 30000));
      final b = Int16List.fromList(List.generate(50000, (i) => -(i % 30000)));
      ring.addBytes(bytesOf(a));
      ring.addBytes(bytesOf(b));
      expect(ring.length, VoiceAudio.ringSamples);
      final w = ring.latest(VoiceAudio.windowSamples);
      expect(w.length, 64600);
      expect(w.sublist(64600 - 50000), b);
      expect(w.sublist(0, 14600), a.sublist(100000 - 14600));
    });

    test('an odd byte carries to the next chunk', () {
      final ring = PcmRing();
      final s = bytesOf(Int16List.fromList([1000, -2000, 3000]));
      ring.addBytes(Uint8List.fromList(s.sublist(0, 3)));
      ring.addBytes(Uint8List.fromList(s.sublist(3)));
      expect(ring.latest(3), [1000, -2000, 3000]);
    });

    test('reset erases it', () {
      final ring = PcmRing()..addSamples(speech(32000));
      ring.reset();
      expect(ring.length, 0);
      expect(ring.latest(10), isEmpty);
    });
  });

  group('quality gates', () {
    test('ordinary speech passes', () {
      final g = WindowGates.check(speech(64600), checkRingback: true);
      expect(g.passed, isTrue, reason: '$g');
    });

    test('short windows are rejected', () {
      expect(WindowGates.check(speech(16000)).failure, GateFailure.tooShort);
    });

    test('under 1.5 s voiced is rejected', () {
      final s = Int16List(64600)..setAll(0, speech(16000)); // 1 s of voice, rest silence
      expect(WindowGates.check(s).failure, GateFailure.notEnoughVoice);
      final ok = Int16List(64600)..setAll(0, speech(32000)); // 2 s
      expect(WindowGates.check(ok).passed, isTrue);
    });

    test('2% or more clipped samples is rejected', () {
      final s = speech(64600);
      for (var i = 0; i < 64600; i += 40) {
        s[i] = 32767; // 2.5%
      }
      expect(WindowGates.check(s).failure, GateFailure.clipped);
      final light = speech(64600);
      for (var i = 0; i < 64600; i += 100) {
        light[i] = -32768; // 1%
      }
      expect(WindowGates.check(light).passed, isTrue);
    });

    test('ringback (400 Hz) is rejected on outgoing calls only', () {
      final ring = tone(64600, 400);
      expect(WindowGates.check(ring, checkRingback: true).failure, GateFailure.ringback);
      expect(WindowGates.check(ring, checkRingback: false).passed, isTrue);
      expect(WindowGates.check(tone(64600, 1000), checkRingback: true).passed, isTrue);
    });
  });

  group('pre-processing matches training', () {
    test('int16 / 32768, RMS-normalised to 0.1', () {
      final f = VoicePreprocess.toFloat(Int16List.fromList([-32768, 0, 16384]));
      expect(f, [-1.0, 0.0, 0.5]);
      final w = VoicePreprocess.window(speech(64600, amp: 0.3));
      expect(w.length, 64600);
      expect(rms(w), closeTo(0.1, 1e-3));
    });

    test('gain is capped at 5x', () {
      final quiet = speech(64600, amp: 0.005);
      final before = rms(VoicePreprocess.toFloat(quiet));
      final after = rms(VoicePreprocess.window(quiet));
      expect(after / before, closeTo(5, 1e-3));
    });

    test('short windows are repeat-padded, never zero-padded', () {
      final short = speech(40000);
      final w = VoicePreprocess.window(short);
      expect(w.length, 64600);
      expect(w.sublist(40000, 40100), w.sublist(0, 100));
      expect(w.sublist(40000).every((v) => v == 0), isFalse);
    });
  });

  group('voice state (k of n)', () {
    VoiceStateTracker tracker(List<double> logits, {List<bool>? weak}) {
      final t = VoiceStateTracker();
      for (var i = 0; i < logits.length; i++) {
        t.add(VoiceScore(logit: logits[i], modelId: xlsr, atMs: i, weakFallback: weak?[i] ?? false));
      }
      return t;
    }

    test('unknown with fewer than 3 valid windows', () {
      expect(tracker([aiLogit, aiLogit]).state, VoiceState.unknown);
    });

    test('unknown while the speaker is off', () {
      expect((tracker([humanLogit, humanLogit, humanLogit])..speakerOn = false).state, VoiceState.unknown);
    });

    test('ai needs 2 of the last 3 at or above T_hi', () {
      expect(tracker([humanLogit, aiLogit, aiLogit]).state, VoiceState.ai);
      expect(tracker([aiLogit, humanLogit, aiLogit]).state, VoiceState.ai);
      expect(tracker([aiLogit, aiLogit, humanLogit, humanLogit]).state, isNot(VoiceState.ai));
      expect(tracker([humanLogit, humanLogit, aiLogit]).state, VoiceState.human, reason: 'one window never decides');
    });

    test('unsure (the soft level) is the median of the last 5 at or above T_lo', () {
      expect(tracker([humanLogit, humanLogit, unsureLogit, unsureLogit, unsureLogit]).state, VoiceState.unsure);
      expect(tracker([humanLogit, humanLogit, humanLogit, unsureLogit, unsureLogit]).state, VoiceState.human);
      // 2 of the last 3 at T_lo is not enough on its own.
      expect(tracker([humanLogit, humanLogit, humanLogit, unsureLogit, humanLogit, unsureLogit]).state, VoiceState.human);
      // Only the last 5 count.
      expect(tracker([unsureLogit, unsureLogit, unsureLogit, humanLogit, humanLogit, humanLogit, unsureLogit, unsureLogit])
          .state, VoiceState.human);
      // A window above T_hi is above T_lo too.
      expect(tracker([humanLogit, unsureLogit, aiLogit]).state, VoiceState.unsure);
    });

    test('human otherwise', () {
      expect(tracker([humanLogit, humanLogit, humanLogit]).state, VoiceState.human);
    });

    test('ai from AASIST-L windows is marked weak', () {
      expect(tracker([aiLogit, aiLogit, aiLogit], weak: [true, true, true]).aiIsStrong, isFalse);
      expect(tracker([aiLogit, aiLogit, aiLogit]).aiIsStrong, isTrue);
    });

    test('the meter is an EMA (alpha 0.4) and history keeps every window', () {
      final t = tracker([humanLogit, aiLogit]);
      final p0 = t.history[0].p, p1 = t.history[1].p;
      expect(t.meter, [p0, closeTo(0.4 * p1 + 0.6 * p0, 1e-12)]);
      expect(t.maxP, p1);
    });

    test('thresholds and the offset come from the policy per model', () {
      final policy = TrustPolicy.seed.withModel(xlsr, const ModelThresholds(tLo: 0.3, tHi: 0.4, offset: 1.0));
      final t = VoiceStateTracker(policy: policy);
      for (var i = 0; i < 3; i++) {
        t.add(VoiceScore(logit: 0.8, modelId: xlsr, atMs: i)); // p = sigmoid(-0.2) = 0.45
      }
      expect(t.history.first.p, closeTo(1 / (1 + math.exp(0.2)), 1e-12));
      expect(t.state, VoiceState.ai);
    });
  });

  group('trust policy', () {
    test('JSON round trip', () {
      final p = TrustPolicy.seed
          .withModel(xlsr, const ModelThresholds(tLo: 0.42, tHi: 0.77, offset: -0.3))
          .withModel(aasistL, const ModelThresholds(tLo: 0.6, tHi: 0.9));
      final back = TrustPolicy.decode(p.encode());
      expect(back.forModel(xlsr), p.forModel(xlsr));
      expect(back.forModel(aasistL), p.forModel(aasistL));
      expect(back.forModel('other'), ModelThresholds.seed);
      expect(TrustPolicy.metaKey, 'trust_policy');
    });

    test('seeds are T_lo 0.50, T_hi 0.80, c 0; missing value gives the seed', () {
      final s = TrustPolicy.decode(null).forModel(xlsr);
      expect([s.tLo, s.tHi, s.offset], [0.5, 0.8, 0.0]);
      expect(s.probability(0), 0.5);
    });

    test('bad thresholds are refused', () {
      expect(() => TrustPolicy.decode('{"default":{"t_lo":0.9,"t_hi":0.5}}'), throwsFormatException);
    });
  });

  group('window cadence', () {
    List<VoiceWindow> ws(List<double> ps) => [
          for (final p in ps)
            VoiceWindow(score: VoiceScore(logit: 0, modelId: xlsr, atMs: 0), p: p, tLo: 0.5, tHi: 0.8),
        ];

    test('2 s in the first 30 s, 10 s once settled human, back to 2 s on a window at T_lo', () {
      final human = ws([0.1, 0.1, 0.1, 0.1, 0.1]);
      expect(WindowCadence.strideMs(sinceCallStartMs: 20000, recent: human, state: VoiceState.human, livenessActive: false), 2000);
      expect(WindowCadence.strideMs(sinceCallStartMs: 31000, recent: human, state: VoiceState.human, livenessActive: false), 10000);
      expect(
          WindowCadence.strideMs(
              sinceCallStartMs: 31000, recent: ws([0.1, 0.1, 0.1, 0.1, 0.1, 0.55]), state: VoiceState.human, livenessActive: false),
          2000);
      expect(WindowCadence.strideMs(sinceCallStartMs: 31000, recent: human, state: VoiceState.human, livenessActive: true), 2000);
    });

    test('slow inference stretches the stride to 1.25 x the measured time', () {
      expect(
          WindowCadence.strideMs(
              sinceCallStartMs: 0, recent: const [], state: VoiceState.unknown, livenessActive: false, lastLatencyMs: 2400),
          3000);
      expect(
          WindowCadence.strideMs(
              sinceCallStartMs: 0, recent: const [], state: VoiceState.unknown, livenessActive: false, lastLatencyMs: 1500),
          2000);
    });
  });

  group('VoiceGuard runner', () {
    late FakeClock clock;
    late FakeVoiceGuardEngine engine;
    late VoiceGuardRunner runner;
    late List<VoiceScore> scores;

    /// Feeds [seconds] of audio in 100 ms chunks, letting inferences finish.
    Future<void> feed(double seconds, {Int16List Function(int n)? audio}) async {
      final chunks = (seconds * 10).round();
      for (var i = 0; i < chunks; i++) {
        clock.advance(const Duration(milliseconds: 100));
        runner.addPcm(bytesOf((audio ?? speech)(1600)));
        await pumpEventQueue(times: 2);
      }
    }

    setUp(() async {
      clock = FakeClock();
      engine = FakeVoiceGuardEngine(clock: clock, defaultLogit: humanLogit);
      runner = VoiceGuardRunner(engine: engine, clock: clock);
      scores = [];
      runner.scores.listen(scores.add);
      expect(await runner.onRinging(), isTrue);
      runner.startCall(outgoing: false);
      runner.setSpeakerOn(true);
    });

    test('loads at ring and unloads 30 s after the call', () async {
      expect(engine.isLoaded, isTrue);
      runner.endCall();
      clock.advance(const Duration(seconds: 29));
      await runner.tick();
      expect(engine.isLoaded, isTrue);
      clock.advance(const Duration(seconds: 1));
      await runner.tick();
      expect(engine.isLoaded, isFalse);
      expect(engine.unloads, 1);
    });

    test('windows are exactly 64,600 pre-processed samples, every 2 s at first', () async {
      await feed(10);
      expect(engine.windows.length, inInclusiveRange(4, 5));
      expect(engine.windows.every((w) => w.length == 64600), isTrue);
      expect(rms(engine.windows.last), closeTo(0.1, 1e-3));
      expect(scores.every((s) => s.modelId == xlsr && s.latencyMs == 0), isTrue);
    });

    test('settles to one window per 10 s after 30 s of human windows', () async {
      await feed(32);
      final before = engine.windows.length;
      await feed(20);
      expect(engine.windows.length - before, inInclusiveRange(2, 3));
    });

    test('back to 2 s while a liveness challenge runs', () async {
      await feed(32);
      runner.setLivenessActive(true);
      final before = engine.windows.length;
      await feed(10);
      expect(engine.windows.length - before, greaterThanOrEqualTo(4));
    });

    test('one inference in flight', () async {
      engine.gate = Completer<void>();
      await feed(6);
      expect(engine.windows, hasLength(1), reason: 'nothing starts while one is in flight');
      engine.gate!.complete();
      engine.gate = null;
      await pumpEventQueue();
      // It was held for about 6 s, so the stride stretches to 1.25 x that.
      expect(runner.strideMs, (runner.lastLatencyMs! * 1.25).ceil());
      // First window at 2 s; now it is 6 s and the stride is 5 s.
      await feed(0.8);
      expect(engine.windows, hasLength(1));
      await feed(0.4);
      expect(engine.windows, hasLength(2), reason: 'then the newest window goes');
    });

    test('slow inference stretches the stride to 1.25 x the measured time', () async {
      engine.latency = const Duration(milliseconds: 3200);
      await feed(3);
      expect(runner.lastLatencyMs, 3200);
      expect(runner.strideMs, 4000);
    });

    test('rejected windows are not scored; speaker off idles and erases the ring', () async {
      await feed(4, audio: silence);
      expect(engine.windows, isEmpty);
      runner.setSpeakerOn(false);
      await feed(6);
      expect(engine.windows, isEmpty);
    });

    test('an outgoing call skips ringback windows', () async {
      runner.startCall(outgoing: true);
      await feed(6, audio: (n) => tone(n, 400));
      expect(engine.windows, isEmpty);
    });

    test('gate rejections are counted per call by reason and logged at the end, numbers only', () async {
      final log = MemoryLog();
      final r = VoiceGuardRunner(engine: engine, clock: clock, log: log, fullWindowsOnly: true);
      final rejected = <GateFailure>[];
      r.rejections.listen((w) => rejected.add(w.gate.failure!));
      r.startCall(outgoing: true);
      r.setSpeakerOn(true);
      Future<void> give(double seconds, Int16List Function(int n) audio) async {
        for (var i = 0; i < (seconds * 10).round(); i++) {
          clock.advance(const Duration(milliseconds: 100));
          r.addPcm(bytesOf(audio(1600)));
          await pumpEventQueue(times: 2);
        }
      }

      await give(6, silence);
      await give(5, (n) => tone(n, 400));
      await pumpEventQueue();
      final counts = r.rejectionCounts;
      expect(counts[GateFailure.notEnoughVoice], greaterThan(0));
      expect(counts[GateFailure.ringback], greaterThan(0));
      expect(counts[GateFailure.clipped], 0);
      expect(counts[GateFailure.tooShort], 0);
      expect(counts.values.fold<int>(0, (a, b) => a + b), rejected.length);
      expect(r.passedWindows, 0);
      expect(log.lines, isEmpty, reason: 'nothing per window');
      r.endCall();
      expect(log.withTag('voiceguard').single, matches(RegExp(r'info: call windows: 0 passed; gate rejections: '
          r'tooShort 0, notEnoughVoice \d+, clipped 0, ringback \d+$')));
      // A new call starts from zero, and an end without a call logs nothing.
      r.endCall();
      r.startCall(outgoing: false);
      expect(r.rejectionCounts.values.every((c) => c == 0), isTrue);
      expect(log.lines, hasLength(1));
      await r.dispose();
    });

    test('a load failure reports VoiceGuard could not run, and the session shows Not checked', () async {
      final bad = FakeVoiceGuardEngine(loadError: StateError('no model'));
      final r = VoiceGuardRunner(engine: bad, clock: clock);
      expect(await r.onRinging(), isFalse);
      final session = TrustSession(
        party: PartyKind.unsavedPerson,
        userName: 'Asha',
        clock: clock,
        voiceGuard: r,
        speakerOn: true,
      );
      expect(session.state.level, TrustLevel.notChecked);
      expect(session.state.reasons.single.code, 'model_unavailable');
    });

    test('a session composed with the runner turns PCM into a level', () async {
      final session = TrustSession(
        party: PartyKind.unsavedPerson,
        userName: 'Asha',
        clock: clock,
        voiceGuard: runner,
        speakerOn: true,
      );
      for (var i = 0; i < 100; i++) {
        clock.advance(const Duration(milliseconds: 100));
        session.addPcm(bytesOf(speech(1600)));
        await pumpEventQueue(times: 2);
      }
      expect(session.voiceHistory.length, greaterThanOrEqualTo(3));
      expect(session.state.level, TrustLevel.looksReal);
    });
  });
}
