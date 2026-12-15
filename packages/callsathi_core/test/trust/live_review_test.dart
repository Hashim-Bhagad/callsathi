// Trust check review fixes (H3, H4, H6, L1, L5, M6, N1, L-N2, L-N3). Fake clock
// and LLM only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart' show WebSocketChannelException;

import 'helpers.dart';

/// The JSON user message of tier-2 request [i].
Map<String, dynamic> _sent(Harness h, int i) =>
    jsonDecode(h.llm.requests[i].messages.last['content'] as String) as Map<String, dynamic>;

/// A periodic request is in flight (it never answers) from the returned time.
Future<Harness> _periodicInFlight() async {
  final h = Harness(periodic: true);
  h.llm.responder = (_) => Completer<ChatResult>().future;
  h.windows(humanLogit, 3);
  h.say('kal milte hain');
  h.advance(const Duration(seconds: 13));
  expect(h.llm.requests, hasLength(1), reason: 'the 20 s check started');
  return h;
}

void main() {
  group('H3 a hit that arrives while another request is in flight', () {
    test('a periodic timeout leaves it pending and sends it next', () async {
      final h = await _periodicInFlight();
      h.advance(const Duration(milliseconds: 1900));
      h.say('OTP bata dijiye'); // 3.9 s into the periodic request
      expect(h.llm.requests, hasLength(1), reason: 'queued behind the periodic check');
      h.advance(const Duration(milliseconds: 100)); // the periodic check times out
      expect(h.llm.requests, hasLength(2), reason: 'the new hit is sent, not swept');
      expect(_sent(h, 1)['hit'], {'category': 'credential_request', 'quote': 'OTP bata dijiye'});
      expect(h.session.checkingWhatWasSaid, isTrue);
      expect(h.level, isNot(TrustLevel.likelyScam));
    });

    test('an error on the earlier request does the same', () async {
      final h = Harness();
      final first = Completer<ChatResult>();
      var n = 0;
      h.llm.responder = (_) => n++ == 0 ? first.future : Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('AnyDesk install karo');
      h.say('OTP bata dijiye');
      first.completeError(const SocketException('down'));
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(2));
      expect(_sent(h, 1)['hit']['category'], 'credential_request');
      expect(h.level, isNot(TrustLevel.likelyScam), reason: 'no red before tier 2 saw the second hit');
    });

    test('a hit that has waited 4 s falls back with the request', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.likelyScam, reason: 'two strong segments, both past 4 s');
    });
  });

  group('H6 quote check and multi-hit requests', () {
    test('punctuation, apostrophes and case do not hide a real quote', () {
      final c = ScamConfirmer.parse(
        Harness.answer(signals: [
          Harness.signal('remote_access', 'anydesk install karo'),
          Harness.signal('secrecy', 'dont tell anyone'),
          Harness.signal('credential_request', 'ओटीपी बताइए'),
        ]),
        transcript: 'AnyDesk, install karo.\nDon’t tell anyone!\nओटीपी बताइए।',
      );
      expect(c.signals.map((s) => s.quoteFound), [true, true, true]);
    });

    test('a made-up quote is still rejected', () {
      final c = ScamConfirmer.parse(
        Harness.answer(signals: [Harness.signal('remote_access', 'install TeamViewer now')]),
        transcript: 'AnyDesk, install karo.',
      );
      expect(c.signals.single.quoteFound, isFalse);
    });

    test('every pending hit is sent, and an omitted one is not cancelled', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('remote_access', 'AnyDesk install karo')]));
      h.windows(humanLogit, 3);
      h.session.addTranscript(const TranscriptEvent(
        text: 'Main CBI se bol raha hoon, digital arrest hoga, AnyDesk install karo',
        startS: 8,
        endS: 12,
        isFinal: true,
        receivedAtMs: 0,
      ));
      expect(_sent(h, 0)['hits'], hasLength(2));
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, containsAll(['remote_access', 'digital_arrest']), reason: 'digital arrest stays, unconfirmed');
    });

    test('an unverified quote leaves the hit unconfirmed (Be careful)', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'something else')]));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
    });

    test('only "the User said it" cancels', () async {
      final h = Harness();
      h.llm.enqueueJson(
        Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye', byOther: false)]),
      );
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.looksReal);
    });
  });

  group('L1 the weak combo', () {
    test('a combo heard while a request is in flight is checked when it ends', () async {
      final h = Harness();
      final first = Completer<ChatResult>();
      var n = 0;
      h.llm.responder = (_) => n++ == 0 ? first.future : Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.say('turant paise bhejo, kisi ko mat batana');
      expect(h.llm.requests, hasLength(1));
      first.complete(ChatResult(message: const {}, toolCalls: const [], content: jsonEncode(Harness.answer())));
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(2), reason: 'the queued combo goes next');
    });

    test('weak words the User said do not block a later real combo', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('secrecy', 'kisi ko mat batana', byOther: false)]));
      h.windows(humanLogit, 3);
      h.say('turant paise bhejo');
      h.say('kisi ko mat batana');
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(1));
      expect(h.codes, isNot(contains('secrecy')));
      h.say('ye baat kisi ko mat batana');
      expect(h.llm.requests, hasLength(2), reason: 'the combo asks tier 2 again');
    });
  });

  group('N1 hits Tier 2 answered stay out of the fallback', () {
    /// A genuine bank officer: two strong hits in two segments, both warnings,
    /// and Tier 2 confirms neither.
    Future<Harness> declinedTwice({bool periodic = true}) async {
      final h = Harness(periodic: periodic);
      h.llm.enqueueJson(Harness.answer());
      h.llm.enqueueJson(Harness.answer());
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say("Please don't share your OTP with anyone");
      expect(h.llm.requests, hasLength(1), reason: 'a strong hit');
      await pumpEventQueue();
      h.say('Do not install AnyDesk if anyone asks');
      expect(h.llm.requests, hasLength(2), reason: 'a second strong hit');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful, reason: 'strong hits that were not confirmed');
      return h;
    }

    test('two declined hits, then a periodic timeout: the level stays', () async {
      final h = await declinedTwice();
      h.advance(const Duration(seconds: 12));
      expect(h.llm.requests, hasLength(3), reason: 'the 20 s check started');
      h.advance(const Duration(seconds: 4)); // and timed out
      expect(h.session.eventLog.map((e) => e.value), contains('timeout'));
      expect(h.level, TrustLevel.beCareful);
      expect(h.states.map((s) => s.level), isNot(contains(TrustLevel.likelyScam)));
    });

    test('a periodic error does the same', () async {
      final h = await declinedTwice();
      h.llm.responder = (_) => Future.error(const SocketException('down'));
      h.advance(const Duration(seconds: 12));
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(3));
      expect(h.level, TrustLevel.beCareful);
    });

    test('offline, a new strong hit does not sweep the declined ones', () async {
      final h = await declinedTwice(periodic: false);
      h.session.setOnline(false);
      h.say('OTP bata dijiye');
      h.session.setOnline(true);
      h.advance(const Duration(seconds: 1));
      expect(h.level, TrustLevel.beCareful, reason: 'one new hit, one segment');
      expect(h.states.map((s) => s.level), isNot(contains(TrustLevel.likelyScam)));
    });

    test('two hits that got no answer still fall back to Likely scam', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.likelyScam);
    });
  });

  group('L-N2 weak words the User said', () {
    test('do not lower the level (no third way down)', () async {
      final h = Harness(periodic: true);
      h.llm.responder = (_) async => ChatResult(
        message: const {},
        toolCalls: const [],
        content: jsonEncode(Harness.answer(signals: [Harness.signal('secrecy', 'kisi ko mat batana', byOther: false)])),
      );
      h.windows(humanLogit, 3);
      h.say('turant karo');
      h.say('kisi ko mat batana');
      expect(h.level, TrustLevel.beCareful, reason: 'two weak categories');
      h.advance(const Duration(seconds: 12));
      await pumpEventQueue();
      expect(h.llm.requests, hasLength(1), reason: 'the 20 s check ran');
      expect(h.level, TrustLevel.beCareful, reason: 'the level only rises');
    });
  });

  group('L5 detection gaps', () {
    test('"OTP de do" and a curly "Don’t tell anyone" are heard', () {
      expect(ScamLexicon.scan('OTP de do jaldi').map((h) => h.category), contains(ScamCategory.credentialRequest));
      expect(ScamLexicon.scan('OTP दे दो').map((h) => h.category), contains(ScamCategory.credentialRequest));
      expect(ScamLexicon.scan('Don’t tell anyone').map((h) => h.category), contains(ScamCategory.secrecy));
    });

    test('OTP and delivery words match as whole words only', () {
      expect(OtpShield.isOtp('Your footprint id 4829 is ready'), isFalse);
      expect(OtpShield.isOtp('Your OTP is 4829'), isTrue);
      expect(OtpShield.isDelivery('HDFC Bank OTP 4829. Card used at a recorder shop'), isFalse);
      expect(OtpShield.isDelivery('OTP 4829 for your order'), isTrue);
    });

    test('a card OTP that says "order" still fires on a risky call', () {
      const card = 'OTP 482913 for your order of Rs 49,999 on HDFC Bank Card XX12';
      expect(OtpShield.isDelivery(card), isFalse);
      expect(OtpShield.isDelivery('Bank OTP 4829 in order to verify your account'), isFalse);
      expect(OtpShield.isDelivery('Courier OTP 5521 for your bank card parcel'), isTrue, reason: 'a card delivery');
      final d = OtpShield.decide(
        sms: card,
        nowMs: 1000,
        callStartedAtMs: 0,
        callEndedAtMs: null,
        level: TrustLevel.likelyScam,
        party: PartyKind.unsavedPerson,
      );
      expect(d.fire, isTrue);
      final signal = SmsSignal.classify(card, eventId: 'c', receivedAtMs: 1000);
      expect(
        OtpShield.decideSignal(
          sms: signal,
          callStartedAtMs: 0,
          callEndedAtMs: null,
          level: TrustLevel.likelyScam,
          party: PartyKind.unsavedPerson,
        ).fire,
        isTrue,
      );
    });

    test('periodic checks also run on a Saved contact the User opted in', () {
      final h = Harness(party: PartyKind.savedContact, savedName: 'Mehta', periodic: true);
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.session.enableSavedStreaming();
      h.say('kal milte hain');
      h.advance(const Duration(seconds: 20));
      expect(h.llm.requests, hasLength(1));
    });
  });

  group('M6 Live check timing', () {
    test('a window captured before the tap does not fail the check', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      // An ai window captured before the tap, still in flight.
      final before = h.clock.nowMs();
      final v = h.session.startLiveness();
      h.session.addVoiceScore(VoiceScore(logit: aiLogit, modelId: xlsr, atMs: before));
      // And one that overlaps the tap (it ends 2 s after it).
      h.clock.advance(const Duration(seconds: 2));
      h.session.addVoiceScore(VoiceScore(logit: aiLogit, modelId: xlsr, atMs: h.clock.nowMs()));
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      expect(h.session.liveness!.detail, LivenessChallenge.waitForThem);
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // they repeat it
      expect(h.session.liveness!.status, LivenessStatus.passed);
    });
  });

  group('H4 Sarvam connection state', () {
    test('a failed first connect reports false, and giving up ends the stream', () async {
      final client = SarvamRealtimeTranscriber(
        apiKey: 'k',
        clock: FakeClock(),
        backoff: const [Duration(milliseconds: 5), Duration(milliseconds: 5)],
        connector: (uri, headers) async => throw const SocketException('unreachable'),
      );
      final connected = <bool>[];
      final done = Completer<void>();
      client.connected.listen(connected.add, onDone: done.complete);
      await client.start(languageCode: 'hi-IN', keyterms: const []);
      await done.future.timeout(const Duration(seconds: 2));
      expect(connected, isNotEmpty, reason: 'the failed first connect is reported');
      expect(client.gaveUp, isTrue);
      expect(connected.every((c) => !c), isTrue);
      await client.dispose();
    });

    test('a refused key (HTTP 401) is fatal and logged once, with no key', () async {
      final log = MemoryLog();
      var attempts = 0;
      final client = SarvamRealtimeTranscriber(
        apiKey: 'sk_secret_key',
        clock: FakeClock(),
        backoff: const [Duration(milliseconds: 5), Duration(milliseconds: 5)],
        log: log,
        connector: (uri, headers) async {
          attempts++;
          throw WebSocketChannelException.from(const WebSocketException('not upgraded', 401));
        },
      );
      final done = Completer<void>();
      client.connected.listen((_) {}, onDone: done.complete);
      await client.start(languageCode: 'hi-IN', keyterms: const []);
      await done.future.timeout(const Duration(seconds: 2));
      expect(attempts, 1, reason: 'no reconnect after a refused key');
      expect(client.fatal, isTrue);
      expect(client.gaveUp, isTrue);
      final warns = log.lines.where((l) => l.contains('warn:')).toList();
      expect(warns, hasLength(1));
      expect(warns.single, contains('401'));
      expect(log.lines.join('\n'), isNot(contains('sk_secret_key')));
      await client.dispose();
    });
  });
}
