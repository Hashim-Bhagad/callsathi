/// Benchmarks the Trust check hot paths:
/// - Tier-1 scam lexicon (`ScamLexicon.scan`) per final segment
/// - Per-100ms-frame cost of `TrustSession.addPcm` + `tick()`
/// - `WindowGates.check` (incoming & outgoing w/ ringback) per 4.04 s window
/// - `VoicePreprocess.window` per 4.04 s (64,600) and short 2.5 s (40,000) window
///
/// Usage:
///   dart run tool/bench/trust_bench.dart
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart';

import 'bench_harness.dart';

/// Deterministic speech-like PCM16 signal (sum of inharmonic sines + modulation).
Int16List _makeSpeech(int samples, {double amp = 0.25}) {
  final out = Int16List(samples);
  for (var i = 0; i < samples; i++) {
    final t = i / VoiceAudio.sampleRate;
    final env = 0.5 + 0.5 * math.sin(2 * math.pi * 3.1 * t);
    final v = amp *
        env *
        (0.5 * math.sin(2 * math.pi * 230 * t) +
            0.3 * math.sin(2 * math.pi * 610 * t) +
            0.2 * math.sin(2 * math.pi * 1450 * t));
    out[i] = (v * 32767).round().clamp(-32768, 32767);
  }
  return out;
}

Uint8List _pcmBytes(Int16List samples) => Uint8List.sublistView(samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes));

const _lexiconSegments = <String>[
  // Clean English & Hinglish (worst-case: must check all rules, 0 hits)
  'Hi Ramesh, please send twenty boxes of bathroom ceramic tiles by Friday evening, I will transfer after inspection.',
  'Bhaiya kal subah das baje plumber ko bhej dena kitchen sink ka pipe leak check karna hai aur washer badalna padega.',
  'Good afternoon, calling from Shree Hardware regarding your order number 4821, the delivery truck left the warehouse.',
  // Clean Hindi, Marathi, Tamil
  'नमस्ते भैया, कल सुबह दस बजे दुकान पर आ जाना, सारा सामान तैयार रखा है और बिल भी बना दिया है।',
  'नमस्कार, तुमचा माल उद्या सकाळी अकरा वाजता पोहोचेल, कृपया गेटवर घ्या आणि पावती तपासा.',
  'வணக்கம் சார், உங்கள் ஆர்டர் நாளை காலை பத்து மணிக்கு வந்து சேரும், தயவுசெய்து ரசீதை சரிபார்க்கவும்.',
  // Realistic scam segments (strong + weak hits across scripts)
  'Namaste sir main Mumbai police cyber cell se bol raha hoon aapke parcel mein drugs mile hain aur aap digital arrest mein hain.',
  'Sir aapka KYC expire hone wala hai, turant AnyDesk download kijiye aur jo OTP aaya hai woh abhi bata dijiye, kisi ko mat batana.',
  'अपना ओटीपी तुरंत बताइए वरना आपका खाता ब्लॉक हो जाएगा, किसी को मत बताना।',
  'तुमचा ओटीपी लगेच सांगा आणि क्यूआर स्कैन करा म्हणजे पैसे मिळतील, कोणाला सांगू नका.',
  'உங்கள் ஓடிபி உடனே சொல்லுங்க, ஸ்கிரீன் ஷேர் பண்ணுங்க, யாருக்கும் சொல்லாதே.',
  'Please read out the six digit OTP immediately so I can stop your account from being suspended right away.',
];

Future<List<BenchStats>> runTrustBench() async {
  final results = <BenchStats>[];

  // 1. Tier-1 scam lexicon per final segment (target: < 2 ms on phone)
  results.add(measureSync(
    'ScamLexicon.scan (mixed multilingual)',
    (i) {
      ScamLexicon.scan(_lexiconSegments[i % _lexiconSegments.length], segmentIndex: i);
    },
    warmup: 50,
    iterations: 600,
    targetP50Ms: 2.0,
    targetP95Ms: 2.0,
    note: '12 EN/HI/MR/TA/Hinglish segments',
  ));

  final cleanLong = _lexiconSegments[0];
  results.add(measureSync(
    'ScamLexicon.scan (clean long English, worst case)',
    (i) {
      ScamLexicon.scan(cleanLong, segmentIndex: i);
    },
    warmup: 50,
    iterations: 400,
    targetP50Ms: 2.0,
    targetP95Ms: 2.0,
    note: 'all rules evaluated, 0 hits',
  ));

  final scamLong = _lexiconSegments[7];
  results.add(measureSync(
    'ScamLexicon.scan (multi-hit Hinglish scam)',
    (i) {
      ScamLexicon.scan(scamLong, segmentIndex: i);
    },
    warmup: 50,
    iterations: 400,
    targetP50Ms: 2.0,
    targetP95Ms: 2.0,
    note: 'strong + weak hits',
  ));

  // 2. WindowGates.check & VoicePreprocess.window per 4.04 s window
  final fullWindow = _makeSpeech(VoiceAudio.windowSamples); // 64,600 samples
  final shortWindow = _makeSpeech(40000); // 2.5 s -> repeat-padded

  results.add(measureSync(
    'WindowGates.check (4.04s, incoming)',
    (_) {
      final g = WindowGates.check(fullWindow, checkRingback: false);
      if (!g.passed) throw StateError('expected pass');
    },
    warmup: 10,
    iterations: 100,
    note: '64,600 samples (no ringback)',
  ));

  results.add(measureSync(
    'WindowGates.check (4.04s, outgoing+ringback)',
    (_) {
      final g = WindowGates.check(fullWindow, checkRingback: true);
      if (!g.passed) throw StateError('expected pass');
    },
    warmup: 10,
    iterations: 100,
    note: '64,600 samples + Goertzel 400 Hz',
  ));

  results.add(measureSync(
    'VoicePreprocess.window (4.04s full)',
    (_) {
      final w = VoicePreprocess.window(fullWindow);
      if (w.length != VoiceAudio.windowSamples) throw StateError('bad len');
    },
    warmup: 10,
    iterations: 100,
    note: 'toFloat + normalise + repeatPad',
  ));

  results.add(measureSync(
    'VoicePreprocess.window (2.5s repeat-pad)',
    (_) {
      final w = VoicePreprocess.window(shortWindow);
      if (w.length != VoiceAudio.windowSamples) throw StateError('bad len');
    },
    warmup: 10,
    iterations: 100,
    note: '40,000 -> 64,600 samples',
  ));

  // 3. Per-100ms-frame cost of TrustSession.addPcm + tick()
  final frameSamples = _makeSpeech(1600); // 100 ms at 16 kHz
  final frameBytes = _pcmBytes(frameSamples);

  final clock = FakeClock();
  // Keep engine idle (loaded, instant infer) to measure realistic cadence across 30s (300 frames).
  final engine = FakeVoiceGuardEngine(clock: clock, defaultLogit: -3.0);
  final runner = VoiceGuardRunner(engine: engine, clock: clock);
  await runner.onRinging();
  final session = TrustSession(
    party: PartyKind.unsavedPerson,
    userName: 'Asha',
    clock: clock,
    voiceGuard: runner,
    direction: CallDirection.outgoing,
    speakerOn: true,
  );

  // Warmup: fill ring past 4.04 s and let a few windows run.
  for (var i = 0; i < 60; i++) {
    clock.advance(const Duration(milliseconds: 100));
    session.addPcm(frameBytes);
    session.tick();
    await Future<void>.delayed(Duration.zero);
  }

  final steadySamplesUs = <int>[];
  final triggerSamplesUs = <int>[];
  final allSamplesUs = <int>[];
  final sw = Stopwatch();

  // Simulate 40 seconds of 100 ms frames (400 frames).
  // Use a fast-completing engine and drain microtasks between frames so inference triggers on cadence.
  for (var i = 0; i < 400; i++) {
    final beforeWindows = engine.windows.length;
    clock.advance(const Duration(milliseconds: 100));
    sw
      ..reset()
      ..start();
    session.addPcm(frameBytes);
    session.tick();
    sw.stop();
    final us = sw.elapsedMicroseconds;
    allSamplesUs.add(us);
    if (engine.windows.length > beforeWindows) {
      triggerSamplesUs.add(us);
    } else {
      steadySamplesUs.add(us);
    }
    await Future<void>.delayed(Duration.zero);
  }

  await session.close();
  await runner.dispose();

  results.add(BenchStats(
    name: 'TrustSession.addPcm + tick (all 100ms frames)',
    samplesUs: allSamplesUs,
    note: '40s call (outgoing, includes window triggers)',
  ));
  results.add(BenchStats(
    name: 'TrustSession.addPcm + tick (non-window frame)',
    samplesUs: steadySamplesUs,
    note: 'ring append + session.tick()',
  ));
  if (triggerSamplesUs.isNotEmpty) {
    results.add(BenchStats(
      name: 'TrustSession.addPcm + tick (window-trigger frame)',
      samplesUs: triggerSamplesUs,
      note: 'ring.latest + WindowGates + VoicePreprocess',
    ));
  }

  return results;
}

Future<void> main() async {
  final rows = await runTrustBench();
  printTable('Trust Check Benchmarks', rows);
}
