import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart';

export 'package:callsathi_core/src/testing/trust_fakes.dart';

const xlsr = 'xlsr-aasist-indic-v0.1-int8';
const aasistL = 'aasist-l-indic-v0.1';

/// Logits that give p well below T_lo, between T_lo and T_hi, and above T_hi.
const humanLogit = -3.0; // p ~ 0.05
const unsureLogit = 0.8; // p ~ 0.69
const aiLogit = 3.0; // p ~ 0.95

/// Speech-like audio: a few harmonics at [amp] (float scale).
Int16List speech(int samples, {double amp = 0.1, int seed = 1}) {
  final r = math.Random(seed);
  final out = Int16List(samples);
  for (var i = 0; i < samples; i++) {
    final t = i / 16000;
    final v = amp *
        (0.6 * math.sin(2 * math.pi * 180 * t) +
            0.3 * math.sin(2 * math.pi * 540 * t) +
            0.2 * math.sin(2 * math.pi * 1250 * t) +
            0.1 * (r.nextDouble() - 0.5));
    out[i] = (v * 32767).round().clamp(-32768, 32767);
  }
  return out;
}

Int16List tone(int samples, double hz, {double amp = 0.3}) => Int16List.fromList([
      for (var i = 0; i < samples; i++) (amp * 32767 * math.sin(2 * math.pi * hz * i / 16000)).round(),
    ]);

Int16List silence(int samples) => Int16List(samples);

Uint8List bytesOf(Int16List s) => Uint8List.view(s.buffer, s.offsetInBytes, s.lengthInBytes);

/// A session on a call with an Unsaved person, speaker on, online.
class Harness {
  Harness({
    PartyKind party = PartyKind.unsavedPerson,
    String? savedName,
    bool speakerOn = true,
    bool online = true,
    this.contact = '+919800000001',
    bool periodic = false,
    int seed = 7,
    SmsSendResult smsResult = SmsSendResult.sent,
  })  : clock = FakeClock(),
        llm = FakeLlmClient(),
        connectivity = FakeConnectivity(online: online),
        log = MemoryLog() {
    sms = FakeSmsGateway(result: smsResult);
    session = TrustSession(
      party: party,
      savedName: savedName,
      userName: 'Asha',
      otherPartyNumber: '+919812345678',
      emergencyContactE164: contact,
      clock: clock,
      llm: llm,
      sms: sms,
      connectivity: connectivity,
      speakerOn: speakerOn,
      periodicConfirm: periodic,
      random: math.Random(seed),
      log: log,
    );
    session.states.listen(states.add);
  }

  final FakeClock clock;
  final FakeLlmClient llm;
  final FakeConnectivity connectivity;
  final MemoryLog log;
  final String? contact;
  late final FakeSmsGateway sms;
  late final TrustSession session;
  final List<TrustState> states = [];
  double _t = 0;

  TrustState get state => session.state;
  TrustLevel get level => session.state.level;
  List<String> get codes => [for (final r in session.state.reasons) r.code];

  void windows(double logit, int n, {String model = xlsr, bool weak = false}) {
    for (var i = 0; i < n; i++) {
      clock.advance(const Duration(seconds: 2));
      session.addVoiceScore(VoiceScore(logit: logit, modelId: model, atMs: clock.nowMs(), weakFallback: weak));
    }
  }

  void say(String text, {bool fromUser = false}) {
    clock.advance(const Duration(seconds: 2));
    session.addTranscript(
      TranscriptEvent(text: text, startS: _t, endS: _t + 2, isFinal: true, receivedAtMs: clock.nowMs()),
      fromUser: fromUser,
    );
    _t += 2;
  }

  void advance(Duration d) {
    clock.advance(d);
    session.tick();
  }

  static Map<String, dynamic> answer({
    List<Map<String, dynamic>> signals = const [],
    bool money = false,
    bool credential = false,
    String? identity,
    List<Map<String, dynamic>> chips = const [],
  }) =>
      {
        'signals': signals,
        'money_request': money,
        'credential_request': credential,
        'claimed_identity': identity,
        'chips': chips,
      };

  static Map<String, dynamic> signal(String category, String quote, {bool byOther = true}) =>
      {'category': category, 'quote': quote, 'said_by_other_party': byOther};
}
