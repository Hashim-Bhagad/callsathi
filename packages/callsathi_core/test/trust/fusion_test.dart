import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  group('Trust-level table: Checking and Looks real', () {
    test('Checking until 3 valid windows, then Looks real with a reason', () {
      final h = Harness();
      expect(h.level, TrustLevel.checking);
      h.windows(humanLogit, 2);
      expect(h.level, TrustLevel.checking);
      h.windows(humanLogit, 1);
      expect(h.level, TrustLevel.looksReal);
      expect(h.codes, ['voice_human']);
      expect(h.state.banner, isNull);
    });

    // FINAL_PLAN 6.3 line 419: Looks real needs "3 or more human windows and
    // no signals". A weak sign heard first keeps the level at Checking.
    test('one weak sign before the human windows keeps Checking', () {
      final h = Harness();
      h.say('urgent delivery hai, kal aa jayega');
      h.windows(humanLogit, 3);
      expect(h.session.voiceState, VoiceState.human);
      expect(h.level, TrustLevel.checking);
      expect(h.state.reasons, isEmpty);
    });

    test('one weak sign after Looks real does not lower it (the level only rises)', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.say('urgent delivery hai, kal aa jayega');
      expect(h.level, TrustLevel.looksReal);
    });
  });

  group('bug 3: Looks real needs human windows and no signals (TrustFusion)', () {
    const weak = TrustReason(code: 'urgency', text: 'Rushing you', quote: 'jaldi');
    const strong = TrustReason(code: 'credential_request', text: 'Asked for your OTP', quote: 'OTP', strong: true);
    FusionResult eval(FusionInput i) => TrustFusion.evaluate(i);

    test('human voice and no signals: Looks real', () {
      final r = eval(const FusionInput(party: PartyKind.unsavedPerson, voiceState: VoiceState.human));
      expect(r.level, TrustLevel.looksReal);
      expect(r.reasons, [TrustReasons.voiceHuman]);
    });

    test('a passed liveness alone, without human windows, stays Checking', () {
      for (final party in PartyKind.values) {
        final r = eval(FusionInput(party: party, livenessPassed: true));
        expect(r.level, TrustLevel.checking, reason: party.name);
      }
    });

    test('a passed liveness with human windows adds its reason', () {
      final r = eval(
        const FusionInput(party: PartyKind.savedContact, voiceState: VoiceState.human, livenessPassed: true),
      );
      expect(r.level, TrustLevel.looksReal);
      expect(r.reasons, [TrustReasons.voiceHuman, TrustReasons.livenessPassed]);
    });

    test('one weak sign blocks Looks real but is not Be careful', () {
      final r = eval(
        const FusionInput(
          party: PartyKind.unsavedPerson,
          voiceState: VoiceState.human,
          weak: {ScamCategory.urgency: weak},
        ),
      );
      expect(r.level, TrustLevel.checking);
    });

    test('a confirmed money request alone blocks Looks real', () {
      final r = eval(
        const FusionInput(
          party: PartyKind.unsavedPerson,
          voiceState: VoiceState.human,
          confirmedMoney: TrustReason(code: 'money_request', text: 'Asked for money'),
        ),
      );
      expect(r.level, TrustLevel.checking);
    });

    test('strong signs still give Be careful or Likely scam, never Looks real', () {
      expect(
        eval(
          const FusionInput(party: PartyKind.unsavedPerson, voiceState: VoiceState.human, unconfirmedStrong: [strong]),
        ).level,
        TrustLevel.beCareful,
      );
      expect(
        eval(
          const FusionInput(party: PartyKind.unsavedPerson, voiceState: VoiceState.human, confirmedStrong: [strong]),
        ).level,
        TrustLevel.likelyScam,
      );
    });

    test('voice unknown or unsure never gives Looks real', () {
      for (final v in [VoiceState.unknown, VoiceState.unsure]) {
        final r = eval(FusionInput(party: PartyKind.unsavedPerson, voiceState: v, livenessPassed: true));
        expect(r.level, TrustLevel.checking, reason: v.name);
      }
    });
  });

  group('Trust-level table: Be careful', () {
    test('voice ai alone is Be careful with the AI-voices note and the call-back banner', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      final r = h.state.reasons.single;
      expect(r.code, 'ai_voice');
      expect(r.text, contains('Many genuine businesses use AI voices'));
      expect(h.state.banner, TrustBanner.callBack);
    });

    test('2 or more weak categories', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.say('turant karna padega');
      expect(h.level, TrustLevel.looksReal);
      h.say('kisi ko mat batana');
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, containsAll(['urgency', 'secrecy']));
      expect(h.state.reasons.firstWhere((r) => r.code == 'secrecy').quote, 'kisi ko mat batana');
    });

    test('a strong hit not confirmed in 4 s (one segment) gives Be careful', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future; // never answers
      h.windows(humanLogit, 3);
      h.say('sir OTP bata dijiye');
      expect(h.level, TrustLevel.looksReal);
      expect(h.state.banner, TrustBanner.checkingWhatWasSaid);
      h.advance(const Duration(milliseconds: 3900));
      expect(h.level, TrustLevel.looksReal, reason: 'the level does not change while pending');
      h.advance(const Duration(milliseconds: 200));
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.first.display, "Asked for your OTP: 'sir OTP bata dijiye'");
      expect(h.state.banner, TrustBanner.callBack);
    });

    // Tier 2's category list does not name these, so an answer leaves them
    // unconfirmed (Be careful), never cancelled.
    test('app install, job fee, guaranteed returns and power cut are strong hits', () async {
      for (final (line, code, text) in [
        ('download this APK I am sending', 'app_install', 'Asked you to install an app'),
        ('pay the registration fee for the internship', 'job_fee', 'Offered a job for a fee'),
        ('invest 10000 and get guaranteed returns', 'guaranteed_returns', 'Promised guaranteed returns'),
        ('bijli kat jayegi, is number pe call karo', 'power_cut', 'Threatened to cut your electricity'),
      ]) {
        final h = Harness();
        h.llm.enqueueJson(Harness.answer());
        h.windows(humanLogit, 3);
        h.say(line);
        await pumpEventQueue();
        expect(h.level, TrustLevel.beCareful, reason: line);
        final r = h.state.reasons.first;
        expect((r.code, r.text, r.strong), (code, text, true), reason: line);
        expect(ScamCategory.fromCode(code)?.reasonText, text);
      }
    });

    test('on a timeout a job fee is not promoted: job fee + app install stay Be careful', () async {
      // job_fee is kept out of ScamTaxonomy.fallbackCodes (broad scenario
      // words need the confirmer), so only narrow codes promote offline.
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('part time job hai, registration fee 500 jama karo');
      h.say('yeh app download karo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, containsAll(['job_fee', 'app_install']));
    });

    test('on a timeout two narrow new hits in separate segments count as confirmed', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('yeh app download karo');
      h.say('ab anydesk kholo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, containsAll(['app_install', 'remote_access']));
    });

    test('work from home alone is one weak sign; with a bill update, two give Be careful', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.say('we have a work from home role');
      expect(h.level, TrustLevel.looksReal);
      h.say('aapka bijli bill update nahi hua');
      expect(h.level, TrustLevel.beCareful, reason: 'two weak categories');
      expect(h.codes, containsAll(['job_offer', 'power_bill']));
    });

    test('voice unsure plus a money request', () {
      final h = Harness();
      h.windows(unsureLogit, 5);
      expect(h.session.voiceState, VoiceState.unsure);
      // The soft level on its own (two_levels_test covers it in full).
      expect(WarningStrength.of(h.state), WarningStrength.soft);
      h.say('aap paise bhejo');
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, containsAll(['voice_unsure', 'money_request']));
      expect(WarningStrength.of(h.state), WarningStrength.strong, reason: 'a money request makes it a strong warning');
      expect(h.state.banner, TrustBanner.callBack);
    });

    test('a failed liveness challenge gives Be careful', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      final v = h.session.startLiveness();
      final wrong = [for (final d in v.digits) (d % 9) + 1].join(' ');
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      h.say(wrong);
      expect(h.session.liveness!.status, LivenessStatus.failed);
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, contains('liveness_failed'));
    });
  });

  group('Trust-level table: Likely scam', () {
    test('a strong sign confirmed as said by the Other party', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')], credential: true),
      );
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      expect(h.state.banner, TrustBanner.checkingWhatWasSaid);
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.state.reasons.first.display, "Asked for your OTP: 'OTP bata dijiye'");
      expect(h.state.reasons.first.strong, isTrue);
      expect(h.state.banner, TrustBanner.callBack);
      final req = h.llm.requests.single;
      expect(req.model, FireworksModels.glmFlash);
      expect(req.jsonSchema!['required'], [
        'signals',
        'money_request',
        'credential_request',
        'claimed_identity',
        'chips',
        'scenario',
        'ask',
        'tactics',
        'confidence',
        'reason',
      ]);
      final user = jsonDecode(req.messages.last['content'] as String) as Map;
      expect(user['user_name'], 'Asha');
      expect((user['hit'] as Map)['category'], 'credential_request');
    });

    test('digital arrest, remote access, fake KYC and collect request are strong', () async {
      for (final line in [
        'aap digital arrest mein ho',
        'please install AnyDesk now',
        'aapka KYC expire ho gaya hai',
        'yeh QR code scan karo, refund aa jayega',
      ]) {
        final h = Harness();
        h.llm.responder = (req) {
          final hit = (jsonDecode(req.messages.last['content'] as String) as Map)['hit'] as Map;
          return parseChatResponse(
            FakeLlmClient.textResponse(
              jsonEncode(Harness.answer(signals: [Harness.signal(hit['category'] as String, line)])),
            ),
          );
        };
        h.windows(humanLogit, 3);
        h.say(line);
        await pumpEventQueue();
        expect(h.level, TrustLevel.likelyScam, reason: line);
      }
    });

    test('voice ai (XLS-R) plus a confirmed money request', () async {
      final h = Harness(periodic: true);
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('money_request', 'abhi 5000 bhej do')], money: true));
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      h.say('abhi 5000 bhej do');
      h.advance(const Duration(seconds: 20));
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, containsAll(['ai_voice', 'money_request']));
      expect(h.state.reasons.firstWhere((r) => r.code == 'ai_voice').text, isNot(contains('genuine businesses')));
    });

    test('the Other party expresses urgency, asks for secrecy and requests money', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(
          signals: [
            Harness.signal('urgency', 'turant'),
            Harness.signal('secrecy', 'kisi ko mat batana'),
            Harness.signal('money_request', 'paise bhejo'),
          ],
          money: true,
        ),
      );
      h.windows(humanLogit, 3);
      h.say('turant paise bhejo');
      h.say('kisi ko mat batana');
      expect(h.llm.requests, hasLength(1), reason: 'the combination asks tier 2');
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.session.likelyScamAttributed, isTrue);
      expect(h.codes, containsAll(['urgency', 'secrecy', 'money_request']));
      expect(h.state.reasons.singleWhere((r) => r.code == 'urgency').quote, 'turant');
    });

    test('a prior money confirmation still needs attribution for later urgency and secrecy', () async {
      final h = Harness(periodic: true);
      h.llm.enqueueJson(Harness.answer(money: true));
      h.say('Can you cover my bill?');
      h.advance(const Duration(seconds: 20));
      await pumpEventQueue();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('urgency', 'turant'), Harness.signal('secrecy', 'kisi ko mat batana')]),
      );
      h.say('turant karo');
      h.say('kisi ko mat batana');
      expect(h.level, TrustLevel.beCareful);
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(2));
      expect(h.level, TrustLevel.likelyScam);
    });

    for (final category in ['urgency', 'secrecy']) {
      for (final source in ['User', 'lexicon only']) {
        test('a confirmed money request stays below red with $category from the $source', () async {
          final h = Harness();
          final quotes = {'urgency': 'turant', 'secrecy': 'kisi ko mat batana'};
          h.llm.enqueueJson(
            Harness.answer(
              signals: [
                for (final entry in quotes.entries)
                  if (entry.key != category || source == 'User')
                    Harness.signal(entry.key, entry.value, byOther: entry.key != category),
                Harness.signal('money_request', 'paise bhejo'),
              ],
              money: true,
            ),
          );
          h.say('turant paise bhejo');
          h.say('kisi ko mat batana');
          await pumpEventQueue();
          expect(h.llm.requests, hasLength(1));
          expect(h.level, TrustLevel.beCareful);
          h.advance(const Duration(seconds: 5));
          expect(h.sms.sent, isEmpty);
        });
      }
    }

    test('two strong hits in separate segments count as confirmed on a timeout', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.likelyScam);
    });

    test('an API error falls back at once', () async {
      final h = Harness();
      h.llm.enqueueError(ApiError(503, 'down', retryable: true));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
    });
  });

  group('Trust-level table: Not checked', () {
    test('Unsaved person with the speaker off', () {
      final h = Harness(speakerOn: false);
      expect(h.level, TrustLevel.notChecked);
      expect(h.state.reasons.single.text, 'Speaker is off');
      expect('${h.level.label}: ${h.state.reasons.single.text.toLowerCase()}', 'Not checked: speaker is off');
      expect(h.state.banner, TrustBanner.turnOnSpeaker);
      h.session.setSpeakerOn(true);
      expect(h.level, TrustLevel.checking);
      expect(h.state.banner, isNull);
    });

    test('Looks real is not kept once the speaker goes off', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.session.setSpeakerOn(false);
      expect(h.level, TrustLevel.notChecked);
      expect(h.state.banner, TrustBanner.turnOnSpeaker);
    });

    test('VoiceGuard could not run', () {
      final h = Harness();
      h.session.setVoiceGuardAvailable(false);
      expect(h.level, TrustLevel.notChecked);
      expect(h.codes, ['model_unavailable']);
    });
  });

  group('the level only rises, with two ways down', () {
    test('Be careful from the voice stays when later windows are human', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      h.windows(humanLogit, 6);
      expect(h.session.voiceState, VoiceState.human);
      expect(h.level, TrustLevel.beCareful);
    });

    test('Likely scam stays Likely scam', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('remote_access', 'AnyDesk download karo')]));
      h.windows(humanLogit, 3);
      h.say('AnyDesk download karo');
      await pumpEventQueue();
      h.windows(humanLogit, 10);
      h.session.setSpeakerOn(false);
      expect(h.level, TrustLevel.likelyScam);
    });

    test('way down 1: a passed liveness challenge clears a voice-only Be careful', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      final v = h.session.startLiveness();
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      h.windows(humanLogit, 2);
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // they repeat it
      expect(h.session.liveness!.status, LivenessStatus.passed);
      // FINAL_PLAN 6.3 line 419: only 2 human windows since the challenge, so
      // the Be careful is cleared but Looks real waits for a third.
      expect(h.level, TrustLevel.checking);
      h.windows(humanLogit, 1);
      expect(h.level, TrustLevel.looksReal);
      expect(h.codes, ['voice_human', 'liveness_passed']);
    });

    test('a passed liveness challenge does not clear a Be careful from talk', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.say('turant karo');
      h.say('confidential hai');
      expect(h.level, TrustLevel.beCareful);
      final v = h.session.startLiveness();
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // they repeat it
      expect(h.session.liveness!.status, LivenessStatus.passed);
      expect(h.level, TrustLevel.beCareful);
    });

    test('a pending talk check cannot keep Looks real after the audio evidence is dropped', () {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      expect(h.level, TrustLevel.looksReal);
      h.session.interruptAudio(canReassure: false);
      h.session.tick();
      expect(h.level, TrustLevel.checking);
      expect(h.state.banner, TrustBanner.checkingWhatWasSaid);
    });

    test('way down 2: tier 2 "the User said it" cancels the pending hit', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(
          signals: [Harness.signal('credential_request', 'main kabhi OTP share nahi karungi', byOther: false)],
        ),
      );
      h.windows(humanLogit, 3);
      h.say('main kabhi OTP share nahi karungi');
      expect(h.state.banner, TrustBanner.checkingWhatWasSaid);
      await pumpEventQueue();
      expect(h.level, TrustLevel.looksReal);
      expect(h.state.banner, isNull);
      expect(h.states.map((s) => s.level), isNot(contains(TrustLevel.beCareful)));
      expect(h.states.map((s) => s.level), isNot(contains(TrustLevel.likelyScam)));
    });

    test('way down 2: a later "the User said it" brings an unconfirmed Be careful back down', () async {
      final h = Harness(periodic: true);
      final first = Completer<ChatResult>();
      h.llm.responder = (_) => first.future;
      h.windows(humanLogit, 3);
      h.say('main OTP share nahi karungi');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.beCareful);
      h.llm.responder = null;
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)]),
      );
      h.say('theek hai');
      h.advance(const Duration(seconds: 20));
      await pumpEventQueue();
      expect(h.level, TrustLevel.looksReal);
    });

    test('the User refusing an OTP does not cancel the caller\'s earlier unconfirmed OTP request', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.beCareful);

      h.llm.responder = null;
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)]),
      );
      h.say('main OTP share nahi karungi');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.map((r) => r.quote), contains('OTP bata dijiye'));
    });

    test('two pending hits in one request: User refusal cancels only the User\'s line', () async {
      final h = Harness();
      final first = Completer<ChatResult>();
      var calls = 0;
      h.llm.responder = (_) => calls++ == 0
          ? first.future
          : Future.value(
              ChatResult(
                message: const {},
                toolCalls: const [],
                content: jsonEncode(
                  Harness.answer(
                    signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)],
                  ),
                ),
              ),
            );
      h.windows(humanLogit, 3);
      h.say('AnyDesk install karo');
      // Both OTP hits arrive while the first request is in flight, so both go in the next request.
      h.say('OTP bata dijiye');
      h.say('main OTP share nahi karungi');
      first.complete(
        ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode(
            Harness.answer(signals: [Harness.signal('remote_access', 'AnyDesk install karo', byOther: false)]),
          ),
        ),
      );
      await pumpEventQueue();
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.map((r) => r.quote), contains('OTP bata dijiye'));
    });

    test('the User\'s refusal cannot cancel an OTP request in the same final segment', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)]),
      );
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye. main OTP share nahi karungi');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
    });

    test('a quote that covers the User\'s own hit still cancels it inside a final segment', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'main OTP share nahi karungi', byOther: false)]),
      );
      h.windows(humanLogit, 3);
      h.say('suniye. main OTP share nahi karungi. theek hai');
      await pumpEventQueue();
      expect(h.level, TrustLevel.looksReal);
    });

    for (final (gap, description) in [(0, 'also in the request'), (31, 'outside the request window')]) {
      test('a repeated OTP quote cannot cancel the earlier occurrence $description', () async {
        final h = Harness();
        h.llm.responder = (_) => Completer<ChatResult>().future;
        h.windows(humanLogit, 3);
        h.say('OTP bata dijiye');
        h.advance(const Duration(seconds: 5));
        expect(h.level, TrustLevel.beCareful);
        for (var i = 0; i < gap; i++) {
          h.say('theek hai');
        }

        h.llm.responder = null;
        h.llm.enqueueJson(
          Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye', byOther: false)]),
        );
        h.say('OTP bata dijiye', fromUser: true);
        await pumpEventQueue();
        expect(h.level, TrustLevel.beCareful);
        expect(h.state.reasons.map((r) => r.quote), contains('OTP bata dijiye'));
      });
    }

    test('a quote not found in the transcript never cancels a hit', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'I will never share my OTP', byOther: false)]),
      );
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
    });

    test('a long User refusal (>12 words) still cancels the User\'s own hit', () async {
      final h = Harness();
      const longLine =
          'dekhiye bhaiya maine pehle hi bola tha ki main apna OTP bilkul share nahi karungi chahe kuch bhi ho jaye';
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', longLine, byOther: false)]),
      );
      h.windows(humanLogit, 3);
      h.say(longLine);
      await pumpEventQueue();
      expect(h.level, TrustLevel.looksReal);
    });
  });

  group('caps', () {
    test('Saved contact: voice rows only, capped at Be careful, with the call-back line', () async {
      final h = Harness(party: PartyKind.savedContact, savedName: 'Mehta');
      h.windows(aiLogit, 3);
      h.say('OTP bata dijiye, AnyDesk install karo, digital arrest');
      await pumpEventQueue();
      h.advance(const Duration(seconds: 10));
      expect(h.llm.requests, isEmpty);
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.first.text, "This may not be Mehta's real voice. Hang up and call them back.");
      expect(h.state.banner, TrustBanner.callBack);
    });

    test('Saved contact with a human voice Looks real, and speaker off shows no speaker banner', () {
      final h = Harness(party: PartyKind.savedContact, savedName: 'Mehta');
      h.windows(humanLogit, 3);
      expect(h.level, TrustLevel.looksReal);
      h.session.setSpeakerOn(false);
      expect(h.level, TrustLevel.notChecked);
      expect(h.state.banner, isNull);
    });

    test('offline: voice only, capped at Be careful, with the offline banner', () async {
      final h = Harness(online: false);
      h.windows(humanLogit, 3);
      expect(h.level, TrustLevel.looksReal);
      expect(h.state.banner, TrustBanner.offline);
      expect(h.codes, contains('offline'));
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      h.advance(const Duration(seconds: 5));
      expect(h.llm.requests, isEmpty);
      expect(h.level, TrustLevel.looksReal);
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons.map((r) => r.text), contains('Voice check only (offline)'));
    });

    test('offline caps a latched warning, preserves its event and restores it on reconnect', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')]));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      h.connectivity.online = false;
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
      // L4: the cap lowers the level only; the confirmed quote stays in view.
      expect(h.codes, ['credential_request', 'offline']);
      expect(h.state.reasons.first.quote, 'OTP bata dijiye');
      expect(h.state.banner, TrustBanner.callBack);
      expect(h.session.likelyScamAttributed, isFalse);
      final levels = h.session.eventLog.where((e) => e.kind == TrustEventKind.level).map((e) => e.value);
      expect(levels, ['looks_real', 'likely_scam', 'be_careful']);
      h.advance(const Duration(seconds: 5));
      expect(h.sms.sent, isEmpty);
      h.connectivity.online = true;
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, ['credential_request']);
      expect(h.session.likelyScamAttributed, isTrue);
      expect(h.sms.sent, isEmpty);
      h.advance(const Duration(seconds: 5));
      expect(h.sms.sent, hasLength(1));
    });

    test('the offline cap also applies while a second strong hit is pending', () async {
      final h = Harness();
      h.windows(aiLogit, 3);
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP batao')]));
      h.say('OTP batao');
      await pumpEventQueue();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.say('AnyDesk install karo');
      expect(h.session.checkingWhatWasSaid, isTrue);
      expect(h.level, TrustLevel.likelyScam);
      h.session.setOnline(false);
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, ['credential_request', 'ai_voice', 'offline']);
      h.session.tick();
      expect(h.level, TrustLevel.beCareful);
      h.session.setOnline(true);
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, isNot(contains('offline')));
    });

    test('AASIST-L ai alone is Be careful', () {
      final h = Harness();
      h.windows(aiLogit, 3, model: aasistL, weak: true);
      expect(h.level, TrustLevel.beCareful);
    });

    test('AASIST-L ai never counts toward Likely scam', () async {
      final h = Harness(periodic: true);
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('money_request', 'paise bhej do')], money: true, credential: true),
      );
      h.windows(aiLogit, 3, model: aasistL, weak: true);
      h.say('paise bhej do');
      h.advance(const Duration(seconds: 20));
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(1));
      expect(h.level, TrustLevel.beCareful);
    });

    test('a failed liveness challenge never gives Likely scam, even with an ai voice', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      h.session.startLiveness();
      // Windows are 4.04 s long: only the last two of these start after the tap.
      h.windows(aiLogit, 4);
      h.say('haan ji');
      h.advance(const Duration(seconds: 31));
      expect(h.session.liveness!.status, LivenessStatus.failed);
      expect(h.level, TrustLevel.beCareful);
    });
  });

  group('wording', () {
    test('never "fake"; yellow and red always carry the call-back banner', () async {
      final scenarios = <Future<Harness> Function()>[
        () async => Harness()..windows(aiLogit, 3),
        () async {
          final h = Harness()
            ..llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP batao')]));
          h.windows(humanLogit, 3);
          h.say('OTP batao');
          await pumpEventQueue();
          return h;
        },
        () async => Harness(party: PartyKind.savedContact, savedName: 'Mehta')..windows(aiLogit, 3),
        () async => Harness(speakerOn: false),
        () async => Harness(online: false)..windows(aiLogit, 3),
      ];
      for (final make in scenarios) {
        final h = await make();
        for (final s in h.states) {
          expect(jsonEncode(s.toJson()).toLowerCase(), isNot(contains('fake')));
          expect(jsonEncode(s.toJson()), isNot(contains('\u2014')));
          if (s.level == TrustLevel.beCareful || s.level == TrustLevel.likelyScam) {
            expect(s.banner, TrustBanner.callBack);
            expect(s.reasons, isNotEmpty);
          }
        }
      }
    });

    test('trust events carry every signal for persistence', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP batao')]));
      h.windows(humanLogit, 3);
      h.say('OTP batao');
      await pumpEventQueue();
      final kinds = h.session.eventLog.map((e) => e.kind).toSet();
      expect(
        kinds,
        containsAll([TrustEventKind.voice, TrustEventKind.lexicon, TrustEventKind.llm, TrustEventKind.level]),
      );
      final level = h.session.eventLog.lastWhere((e) => e.kind == TrustEventKind.level);
      expect(level.value, 'likely_scam');
    });

    test('hang-up with a pending scam hit saves Be careful without Checking what was said', () {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      expect(h.level, TrustLevel.looksReal);
      h.say('OTP bataiye');
      expect(h.level, TrustLevel.looksReal);
      h.session.endCall(freeze: true);
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, contains('credential_request'));
      expect(h.codes, isNot(contains('checking_what_was_said')));
      expect(h.sms.sent, isEmpty);
    });

    test('hang-up with a pending hit from the User stays Looks real', () {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('main OTP nahi bataunga', fromUser: true);
      h.session.endCall(freeze: true);
      expect(h.level, TrustLevel.looksReal);
      expect(h.codes, isNot(contains('checking_what_was_said')));
    });

    test('confirmed Likely scam shows immediately while a newer strong hit is still pending', () async {
      final h = Harness();
      final first = Completer<ChatResult>();
      final second = Completer<ChatResult>();
      var calls = 0;
      h.llm.responder = (_) => calls++ == 0 ? first.future : second.future;
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      expect(h.level, TrustLevel.checking);
      first.complete(
        ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode(Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')])),
        ),
      );
      await pumpEventQueue();
      expect(h.session.checkingWhatWasSaid, isTrue, reason: 'second hit is still in flight');
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, contains('credential_request'));
      // The 5 s Emergency-alert hold starts right away even while hit 2 is pending.
      h.advance(const Duration(seconds: 5));
      expect(h.sms.sent, hasLength(1));
      // Hang-up while hit 2 is still pending keeps Likely scam and clears Checking what was said.
      h.session.endCall(freeze: true);
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, isNot(contains('checking_what_was_said')));
    });

    test('AI voice shows Be careful even while a strong hit is still pending', () {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(aiLogit, 2);
      h.say('OTP bata dijiye');
      expect(h.level, TrustLevel.checking);
      // One more window (2 s < 4 s timeout) reaches AI while the hit is still pending.
      h.windows(aiLogit, 1);
      expect(h.session.checkingWhatWasSaid, isTrue);
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, contains('ai_voice'));
      expect(h.codes, contains('checking_what_was_said'));
    });
  });
}
