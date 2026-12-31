// Emergency SMS needs a Likely scam that tier 2 attributed to the Other
// party. A Likely scam from the timeout fallback alone shows on screen only.
import 'dart:async';
import 'dart:math' as math;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart' show Harness, humanLogit, xlsr;

class _H {
  _H({bool requireAttribution = true, bool periodic = false}) {
    session = TrustSession(
      party: PartyKind.unsavedPerson,
      userName: 'Asha',
      otherPartyNumber: '+919812345678',
      emergencyContactE164: '+919800000001',
      clock: clock,
      llm: llm,
      sms: sms,
      speakerOn: true,
      alertRequiresAttribution: requireAttribution,
      periodicConfirm: periodic,
      random: math.Random(3),
    );
  }

  final clock = FakeClock();
  final llm = FakeLlmClient();
  final sms = FakeSmsGateway();
  late final TrustSession session;
  double _t = 0;

  void windows(int n) {
    for (var i = 0; i < n; i++) {
      clock.advance(const Duration(seconds: 2));
      session.addVoiceScore(VoiceScore(logit: humanLogit, modelId: xlsr, atMs: clock.nowMs()));
    }
  }

  void say(String text) {
    clock.advance(const Duration(seconds: 2));
    session.addTranscript(TranscriptEvent(text: text, startS: _t, endS: _t + 2, isFinal: true, receivedAtMs: clock.nowMs()));
    _t += 2;
  }

  Future<void> advance(Duration d, {int steps = 1}) async {
    for (var i = 0; i < steps; i++) {
      clock.advance(d);
      session.tick();
      await pumpEventQueue();
    }
  }
}

void main() {
  test('timeout-fallback Likely scam shows red but sends no SMS', () async {
    final h = _H();
    h.llm.responder = (_) => Completer<ChatResult>().future;
    h.windows(3);
    h.say('OTP bata dijiye');
    h.say('AnyDesk install karo');
    await h.advance(const Duration(seconds: 5));
    expect(h.session.state.level, TrustLevel.likelyScam);
    expect(h.session.likelyScamAttributed, isFalse);
    await h.advance(const Duration(seconds: 1), steps: 20);
    expect(h.sms.sent, isEmpty);
  });

  test('with the flag off, the fallback Likely scam sends as before', () async {
    final h = _H(requireAttribution: false);
    h.llm.responder = (_) => Completer<ChatResult>().future;
    h.windows(3);
    h.say('OTP bata dijiye');
    h.say('AnyDesk install karo');
    await h.advance(const Duration(seconds: 5));
    await h.advance(const Duration(seconds: 1), steps: 6);
    expect(h.sms.sent, hasLength(1));
  });

  test('a tier-2 confirmed Likely scam is attributed and sends once after 5 s', () async {
    final h = _H();
    h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')]));
    h.windows(3);
    h.say('OTP bata dijiye');
    await pumpEventQueue();
    expect(h.session.state.level, TrustLevel.likelyScam);
    expect(h.session.likelyScamAttributed, isTrue);
    await h.advance(const Duration(milliseconds: 4900));
    expect(h.sms.sent, isEmpty);
    await h.advance(const Duration(milliseconds: 100));
    expect(h.sms.sent, hasLength(1));
  });

  test('a later tier-2 answer attributes a fallback hit, and the 5 s hold starts then', () async {
    final h = _H();
    h.llm.responder = (_) => Completer<ChatResult>().future;
    h.windows(3);
    h.say('OTP bata dijiye');
    h.say('AnyDesk install karo');
    await h.advance(const Duration(seconds: 5));
    expect(h.session.state.level, TrustLevel.likelyScam);
    expect(h.session.likelyScamAttributed, isFalse);
    // A fresh strong segment; tier 2 now answers that the Other party said it.
    h.llm.enqueueJson(Harness.answer(signals: [
      Harness.signal('credential_request', 'OTP bata dijiye'),
      Harness.signal('remote_access', 'AnyDesk install karo'),
    ]));
    h.say('OTP bata dijiye');
    await pumpEventQueue();
    await h.advance(const Duration(milliseconds: 100));
    expect(h.session.likelyScamAttributed, isTrue);
    await h.advance(const Duration(milliseconds: 4800));
    expect(h.sms.sent, isEmpty);
    await h.advance(const Duration(milliseconds: 300));
    expect(h.sms.sent, hasLength(1));
  });

  test('a later "the User said it" cancels fallback-promoted hits and lowers the level', () async {
    final h = _H(periodic: true);
    h.llm.responder = (_) => Completer<ChatResult>().future;
    h.windows(3);
    h.say('main OTP share nahi karungi');
    h.say('AnyDesk main install nahi karti');
    await h.advance(const Duration(seconds: 5));
    expect(h.session.state.level, TrustLevel.likelyScam);

    // Later periodic check answers that the User spoke both lines.
    h.llm.responder = null;
    h.llm.enqueueJson(Harness.answer(signals: [
      Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false),
      Harness.signal('remote_access', 'AnyDesk main install nahi karti', byOther: false),
    ]));
    h.say('aap apna naam bataiye');
    await h.advance(const Duration(seconds: 20));
    expect(h.session.state.level, TrustLevel.looksReal);
    expect(h.session.state.reasons.map((r) => r.code), isNot(contains('credential_request')));
  });

  test('cancelling one of two fallback hits demotes the remaining unconfirmed one to Be careful', () async {
    final h = _H(periodic: true);
    h.llm.responder = (_) => Completer<ChatResult>().future;
    h.windows(3);
    h.say('main OTP share nahi karungi');
    h.say('AnyDesk install karo');
    await h.advance(const Duration(seconds: 5));
    expect(h.session.state.level, TrustLevel.likelyScam);

    // Tier 2 says the User spoke the OTP line and omits the AnyDesk line.
    h.llm.responder = null;
    h.llm.enqueueJson(Harness.answer(signals: [
      Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false),
    ]));
    h.say('haan ji boliye');
    await h.advance(const Duration(seconds: 20));
    expect(h.session.state.level, TrustLevel.beCareful);
  });

  test('a tier-2 confirmed hit is never cancelled by a later "the User said it"', () async {
    final h = _H(periodic: true);
    h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')]));
    h.windows(3);
    h.say('OTP bata dijiye');
    await pumpEventQueue();
    expect(h.session.state.level, TrustLevel.likelyScam);

    h.llm.enqueueJson(Harness.answer(signals: [
      Harness.signal('credential_request', 'OTP bata dijiye', byOther: false),
    ]));
    h.say('haan ji');
    await h.advance(const Duration(seconds: 20));
    expect(h.session.state.level, TrustLevel.likelyScam);
  });
}
