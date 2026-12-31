import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

TranscriptEvent seg(String text, double start) =>
    TranscriptEvent(text: text, startS: start, endS: start + 2, isFinal: true, receivedAtMs: 0);

void main() {
  test('input is the last 60 s of final segments, the User name and the hit', () async {
    final h = Harness();
    h.llm.enqueueJson(Harness.answer());
    h.say('pehli baat bahut pehle ki');
    for (var i = 0; i < 31; i++) {
      h.say('haan ji theek hai $i');
    }
    h.say('OTP batao');
    await pumpEventQueue();
    final user = jsonDecode(h.llm.requests.single.messages.last['content'] as String) as Map;
    final texts = [for (final t in user['transcript'] as List) (t as Map)['text']];
    expect(texts, isNot(contains('pehli baat bahut pehle ki')));
    expect(texts.last, 'OTP batao');
    expect(user['user_name'], 'Asha');
    expect(user['hit'], {'category': 'credential_request', 'quote': 'OTP batao'});
    final system = h.llm.requests.single.messages.first['content'] as String;
    expect(system, contains('The User is Asha'));
    expect(system, contains('Ordinary talk about payment or delivery is not a signal'));
  });

  test('partials are display only: they never reach the lexicon', () {
    final h = Harness();
    h.windows(humanLogit, 3);
    h.session.addTranscript(const TranscriptEvent(text: 'OTP batao', startS: 0, endS: 1, isFinal: false, receivedAtMs: 0));
    expect(h.llm.requests, isEmpty);
    expect(h.state.banner, isNull);
  });

  test('a quote the model made up is not used', () {
    final c = ScamConfirmer.parse(Harness.answer(signals: [
      Harness.signal('remote_access', 'install AnyDesk now'),
      Harness.signal('credential_request', 'OTP batao'),
    ]), transcript: 'sir   otp BATAO jaldi');
    expect(c.byOtherParty.map((s) => s.categoryCode), ['credential_request']);
  });

  test('a strong sign only tier 2 heard (every-20-s mode) still needs a real quote', () async {
    final h = Harness(periodic: true);
    h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('digital_arrest', 'aapke khilaf warrant hai')]));
    h.windows(humanLogit, 3);
    h.say('aapke khilaf warrant hai');
    h.advance(const Duration(seconds: 20));
    await pumpEventQueue();
    expect(h.level, TrustLevel.likelyScam);
    expect(h.state.reasons.first.display, "Threatened you with arrest: 'aapke khilaf warrant hai'");
  });

  test('a late answer after the 4 s timeout is ignored', () async {
    final h = Harness();
    h.llm.enqueueDelayedText(const Duration(milliseconds: 50),
        jsonEncode(Harness.answer(signals: [Harness.signal('credential_request', 'OTP batao', byOther: false)])));
    h.windows(humanLogit, 3);
    h.say('OTP batao');
    h.advance(const Duration(seconds: 4));
    expect(h.level, TrustLevel.beCareful);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.level, TrustLevel.beCareful);
    expect(h.session.eventLog.map((e) => e.value), contains('late'));
  });

  test('the schema is strict and lists the contract', () {
    final s = ScamConfirmer.schema;
    expect(s['additionalProperties'], false);
    final signal = ((s['properties'] as Map)['signals'] as Map)['items'] as Map;
    expect(signal['required'], ['category', 'quote', 'said_by_other_party']);
  });

  test('saidByUser matches only the hit whose quote or segment was quoted and found', () {
    final callerHit = ScamLexicon.scan('OTP bata dijiye').single;
    final userHit = ScamLexicon.scan('main OTP share nahi karungi').single;
    const transcript = 'OTP bata dijiye\nmain OTP share nahi karungi';

    final bySignal = ScamConfirmer.parse(
      Harness.answer(signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)]),
      transcript: transcript,
    );
    expect(bySignal.saidByUser(userHit, segmentText: 'main OTP share nahi karungi'), isTrue);
    expect(bySignal.saidByUser(callerHit, segmentText: 'OTP bata dijiye'), isFalse);

    // An unverified quote never cancels even its own category.
    final unverified = ScamConfirmer.parse(
      Harness.answer(signals: [Harness.signal('credential_request', 'made up line', byOther: false)]),
      transcript: transcript,
    );
    expect(unverified.saidByUser(userHit, segmentText: 'main OTP share nahi karungi'), isFalse);

    // The ask branch also matches only the quoted line.
    final byAsk = ScamConfirmer.parse(
      {
        ...Harness.answer(),
        'ask': {'code': 'share_credential', 'quote': 'main OTP share nahi karungi', 'said_by_other_party': false},
      },
      transcript: transcript,
    );
    expect(byAsk.saidByUser(userHit, segmentText: 'main OTP share nahi karungi'), isTrue);
    expect(byAsk.saidByUser(callerHit, segmentText: 'OTP bata dijiye'), isFalse);

    // A masked number in the User's line still matches the User's hit.
    const maskedLine = 'mera 123456 OTP main share nahi karungi';
    final maskedHit = ScamLexicon.scan(maskedLine).single;
    final maskedConfirm = ScamConfirmer.parse(
      Harness.answer(signals: [Harness.signal('credential_request', 'mera ###### OTP main share nahi karungi', byOther: false)]),
      transcript: DigitMask.apply(maskedLine),
    );
    expect(maskedConfirm.saidByUser(maskedHit, segmentText: maskedLine), isTrue);
    expect(maskedConfirm.saidByUser(callerHit, segmentText: 'OTP bata dijiye'), isFalse);
  });
}
