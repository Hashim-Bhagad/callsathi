import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// The two voice warning levels: below T_lo no warning, the median of the
/// last 5 windows at or above T_lo the soft level ("Voice sounds unusual.
/// Check who this is."), 2 of the last 3 at or above T_hi the strong
/// warning. The v0.4 thresholds were fitted for exactly this pairing.
void main() {
  group('level mapping: soft on the median of 5, strong on 2 of 3', () {
    test('below the low bar: no warning (Looks real)', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      expect(h.session.voiceState, VoiceState.human);
      expect(h.level, TrustLevel.looksReal);
      expect(WarningStrength.of(h.state), WarningStrength.none);
    });

    test('between the bars: the soft level', () {
      final h = Harness();
      h.windows(unsureLogit, 3);
      expect(h.session.voiceState, VoiceState.unsure);
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.single, TrustReasons.voiceUnsure);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
      // Its own advice, not "Hang up and call back on the official number".
      expect(h.state.banner, isNull);
    });

    test('above the high bar: the strong warning', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      expect(h.session.voiceState, VoiceState.ai);
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, contains('ai_voice'));
      expect(WarningStrength.of(h.state), WarningStrength.strong);
      expect(h.state.banner, TrustBanner.callBack);
    });

    test('one window between the bars never gives the soft level', () {
      final h = Harness();
      h.windows(humanLogit, 2);
      h.windows(unsureLogit, 1);
      expect(h.level, TrustLevel.looksReal);
      h.windows(humanLogit, 1);
      expect(WarningStrength.of(h.state), WarningStrength.none);
    });

    test('2 of the last 3 between the bars is not enough: the median of 5 is still below', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.windows(unsureLogit, 1);
      h.windows(humanLogit, 1);
      h.windows(unsureLogit, 1);
      expect(h.session.voiceState, VoiceState.human);
      expect(WarningStrength.of(h.state), WarningStrength.none);
    });

    test('3 of the last 5 between the bars, not in a row, is the soft level', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.windows(unsureLogit, 1);
      h.windows(humanLogit, 1);
      h.windows(unsureLogit, 2);
      expect(h.session.voiceState, VoiceState.unsure);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
    });

    test('one window above the high bar with one between is the soft level, not strong', () {
      final h = Harness();
      h.windows(humanLogit, 1);
      h.windows(unsureLogit, 1);
      h.windows(aiLogit, 1);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
    });

    test('the soft level rises to strong when 2 of 3 reach the high bar', () {
      final h = Harness();
      h.windows(unsureLogit, 3);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
      h.windows(aiLogit, 2);
      expect(WarningStrength.of(h.state), WarningStrength.strong);
      expect(h.codes, isNot(contains('voice_unsure')));
    });

    test('the soft level stays for the call once seen, like the strong one', () {
      final h = Harness();
      h.windows(unsureLogit, 3);
      h.windows(humanLogit, 5);
      expect(h.session.voiceState, VoiceState.human);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
    });

    test('a passed Live check clears the soft level', () {
      final h = Harness();
      h.windows(unsureLogit, 3);
      final v = h.session.startLiveness();
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      h.windows(humanLogit, 3);
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // they say it back
      expect(h.session.liveness!.status, LivenessStatus.passed);
      expect(h.codes, isNot(contains('voice_unsure')));
      expect(WarningStrength.of(h.state), isNot(WarningStrength.soft));
    });
  });

  group('the soft level never accuses', () {
    test('a Saved contact gets no "may not be their real voice" line', () {
      final h = Harness(party: PartyKind.savedContact, savedName: 'Ravi');
      h.windows(unsureLogit, 3);
      expect(h.state.reasons, [TrustReasons.voiceUnsure]);
      expect(WarningStrength.of(h.state), WarningStrength.soft);
    });

    test('its words: no AI, no fake, no em dash', () {
      for (final w in [SoftVoice.words, SoftVoice.title, SoftVoice.short, SoftVoice.advice, TrustReasons.voiceUnsure.text]) {
        expect(w.toLowerCase(), isNot(contains('ai')), reason: w);
        expect(w.toLowerCase(), isNot(contains('fake')), reason: w);
        expect(w, isNot(contains('—')), reason: w);
      }
      expect(TrustReasons.voiceUnsure.text, 'Voice sounds unusual. Check who this is.');
      expect(TrustReasons.voiceUnsure.strong, isFalse);
    });

    test('the speaker going off keeps it soft', () {
      final h = Harness();
      h.windows(unsureLogit, 3);
      h.session.setSpeakerOn(false);
      expect(h.codes, contains('speaker_off'));
      expect(WarningStrength.of(h.state), WarningStrength.soft);
    });
  });

  group('WarningStrength.of on stored states', () {
    test('Be careful with the soft reason only is soft; with any other reason it is strong', () {
      const soft = TrustState(level: TrustLevel.beCareful, reasons: [TrustReasons.voiceUnsure]);
      expect(WarningStrength.of(soft), WarningStrength.soft);
      const both = TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReasons.voiceUnsure, TrustReason(code: 'money_request', text: 'Asked for money')],
      );
      expect(WarningStrength.of(both), WarningStrength.strong);
      expect(WarningStrength.of(const TrustState(level: TrustLevel.beCareful)), WarningStrength.strong);
      expect(WarningStrength.of(const TrustState(level: TrustLevel.likelyScam)), WarningStrength.strong);
      for (final l in [TrustLevel.checking, TrustLevel.notChecked, TrustLevel.looksReal]) {
        expect(WarningStrength.of(TrustState(level: l, reasons: const [TrustReasons.voiceUnsure])), WarningStrength.none);
      }
    });
  });

  group('the v0.4 model slot', () {
    test('has its own thresholds in the seed policy and v0.2 keeps its own', () {
      expect(voicePairV04ModelId, 'voiceguard-pair-v0.4-int8');
      expect(TrustPolicy.seed.forModel(voicePairV04ModelId), pairV04Seed);
      expect(TrustPolicy.seed.forModel(voicePairV04NpuModelId), pairV04NpuSeed);
      expect(TrustPolicy.seed.forModel(voicePairModelId), pairSeed);
      for (final t in [pairV04Seed, pairV04NpuSeed]) {
        expect(t.tLo > 0 && t.tLo <= t.tHi && t.tHi < 1, isTrue);
      }
    });

    test('round-trips through the stored policy JSON', () {
      final back = TrustPolicy.decode(TrustPolicy.seed.encode());
      expect(back.forModel(voicePairV04ModelId), pairV04Seed);
    });
  });
}
