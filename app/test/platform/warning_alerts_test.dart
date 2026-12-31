import 'package:callsathi/platform/adapters/buzzer.dart';
import 'package:callsathi/platform/adapters/warning_alerts.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _Buzzer implements Buzzer {
  final patterns = <List<int>>[];

  @override
  Future<void> buzz({List<int> pattern = BuzzPatterns.otpShield}) async => patterns.add(pattern);
}

class _Notices implements WarningNotices {
  final shown = <(String, String)>[];
  int cancels = 0;

  @override
  Future<void> show({required String title, required String body}) async => shown.add((title, body));

  @override
  Future<void> cancel() async => cancels++;
}

LiveCallView _at(TrustLevel level, [List<TrustReason> reasons = const []]) =>
    LiveCallView(trust: TrustState(level: level, reasons: reasons));

void main() {
  group('WarningRise: rise only', () {
    test('one alert per rise, none while the level holds', () {
      final r = WarningRise();
      expect(r.next('a', TrustLevel.checking), isNull);
      expect(r.next('a', TrustLevel.beCareful), WarningAlert.beCareful);
      expect(r.next('a', TrustLevel.beCareful), isNull);
      expect(r.next('a', TrustLevel.beCareful), isNull);
      expect(r.next('a', TrustLevel.likelyScam), WarningAlert.likelyScam);
      expect(r.next('a', TrustLevel.likelyScam), isNull);
    });

    test('a fall never alerts; a rise after it does', () {
      final r = WarningRise();
      expect(r.next('a', TrustLevel.likelyScam), WarningAlert.likelyScam);
      expect(r.next('a', TrustLevel.beCareful), isNull, reason: 'a fall');
      expect(r.next('a', TrustLevel.checking), isNull);
      expect(r.next('a', TrustLevel.beCareful), WarningAlert.beCareful, reason: 'a new rise');
    });

    test('never for Looks real, Checking or Not checked', () {
      final r = WarningRise();
      for (final l in [TrustLevel.checking, TrustLevel.notChecked, TrustLevel.looksReal, TrustLevel.checking]) {
        expect(r.next('a', l), isNull);
      }
    });

    test('a new call starts from nothing', () {
      final r = WarningRise();
      expect(r.next('a', TrustLevel.likelyScam), WarningAlert.likelyScam);
      expect(r.next('b', TrustLevel.likelyScam), WarningAlert.likelyScam);
    });

    test('the two patterns differ and Likely scam is the stronger', () {
      int onMs(List<int> p) => [for (var i = 1; i < p.length; i += 2) p[i]].fold(0, (a, b) => a + b);
      expect(WarningAlert.beCareful.pattern, isNot(WarningAlert.likelyScam.pattern));
      expect(onMs(WarningAlert.likelyScam.pattern), greaterThan(onMs(WarningAlert.beCareful.pattern) * 3));
      expect(WarningAlert.likelyScam.pattern, isNot(BuzzPatterns.otpShield));
    });
  });

  group('WarningAlerter', () {
    test('buzzes and notifies once per rise; nothing on a fall or a hold', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => true);
      for (final l in [
        TrustLevel.checking,
        TrustLevel.beCareful,
        TrustLevel.beCareful,
        TrustLevel.likelyScam,
        TrustLevel.likelyScam,
        TrustLevel.beCareful,
      ]) {
        a.onFrame('call-1', _at(l));
      }
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, [BuzzPatterns.beCareful, BuzzPatterns.likelyScam]);
      expect(notices.shown.map((n) => n.$1), ['Be careful on this call', 'Likely scam on this call']);
    });

    test('setting off: no buzz, the notice still shows', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => false);
      a.onFrame('call-1', _at(TrustLevel.likelyScam));
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, isEmpty);
      expect(notices.shown, hasLength(1));
    });

    test('an unreadable setting counts as on (the default)', () async {
      final buzzer = _Buzzer();
      final a = WarningAlerter(buzzer: buzzer, notices: _Notices(), vibrateOnWarnings: () async => throw StateError('x'));
      a.onFrame('call-1', _at(TrustLevel.beCareful));
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, [BuzzPatterns.beCareful]);
    });

    test('a replay never buzzes', () async {
      final buzzer = _Buzzer();
      final a = WarningAlerter(buzzer: buzzer, notices: _Notices(), vibrateOnWarnings: () async => true);
      expect(
        a.onFrame('call-1', const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam), replay: true)),
        isNull,
      );
    });

    test('cancels the notice when a warning clears on the same call or a new call starts', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => true);
      a.onFrame('call-1', _at(TrustLevel.beCareful));
      await Future<void>.delayed(Duration.zero);
      expect(notices.shown, hasLength(1));
      expect(notices.cancels, 0);

      // Live check passes: warning clears -> notice is cancelled.
      a.onFrame('call-1', _at(TrustLevel.looksReal));
      await Future<void>.delayed(Duration.zero);
      expect(notices.cancels, 1);

      // Repeated non-warning frames do not cancel again.
      a.onFrame('call-1', _at(TrustLevel.looksReal));
      await Future<void>.delayed(Duration.zero);
      expect(notices.cancels, 1);

      // Warning rises again, then a new unrelated call starts -> notice is cancelled.
      a.onFrame('call-1', _at(TrustLevel.likelyScam));
      await Future<void>.delayed(Duration.zero);
      expect(notices.shown, hasLength(2));
      a.onFrame('call-2', _at(TrustLevel.checking));
      await Future<void>.delayed(Duration.zero);
      expect(notices.cancels, 2);

      // A new call that starts straight on a warning replaces the notice without cancelling first.
      a.onFrame('call-2', _at(TrustLevel.likelyScam));
      await Future<void>.delayed(Duration.zero);
      a.onFrame('call-3', _at(TrustLevel.beCareful));
      await Future<void>.delayed(Duration.zero);
      expect(notices.cancels, 2);
      expect(notices.shown, hasLength(4));
    });
  });

  group('WarningNotice text: the level and one plain reason, nothing said on the call', () {
    test('fixed reason words, never the quote, the model line or a number', () {
      final reasons = [
        const TrustReason(
          code: 'credential_request',
          text: 'Asked for your OTP',
          quote: "OTP 4821 bata dijiye, 'jaldi'",
          strong: true,
        ),
      ];
      final text = warningNoticeText(WarningAlert.likelyScam, reasons);
      expect(text, 'Likely scam on this call\nAsked for your OTP, PIN or password');
      expect(text, isNot(contains('bata')));
      expect(text, isNot(contains('4821')));
      expect(RegExp(r'\d').hasMatch(text), isFalse);
      expect(RegExp('["\'‘’“”]').hasMatch(text), isFalse);
    });

    test('a model-written ask line is replaced by the fixed one', () {
      const r = TrustReason(code: 'ask_transfer_money', text: 'Wants ₹50,000 sent to account 99887766', quote: 'bhejo');
      expect(WarningNotice.body([r]), 'Asked you to send money');
    });

    test('a Saved contact\'s name stays off the notice', () {
      const r = TrustReason(code: 'saved_contact_voice', text: "This may not be Ramesh's real voice. Hang up and call them back.");
      final body = WarningNotice.body([r]);
      expect(body, isNot(contains('Ramesh')));
      expect(body, 'This may not be their real voice');
    });

    test('tactics and voice reasons have fixed words; unknown codes fall back', () {
      expect(WarningNotice.body([const TrustReason(code: 'tactic_urgency', text: 'x', quote: 'abhi')]), 'Rushed you');
      expect(WarningNotice.body([const TrustReason(code: 'ai_voice', text: 'x')]), 'The voice sounds AI-made');
      expect(
        WarningNotice.body([const TrustReason(code: 'something_new', text: 'Said 1234', quote: 'q')]),
        'Look at CallSathi before you pay or share anything',
      );
    });

    test('a reason without fixed words is skipped for the next one', () {
      final body = WarningNotice.body([
        const TrustReason(code: 'speaker_off', text: 'Speaker is off'),
        const TrustReason(code: 'urgency', text: 'Rushed you', quote: 'turant karo'),
      ]);
      expect(body, 'Rushed you');
    });

    test('no em dashes and never the word "fake"', () {
      for (final a in WarningAlert.values) {
        final t = warningNoticeText(a, const []);
        expect(t.contains('—'), isFalse);
        expect(t.toLowerCase().contains('fake'), isFalse);
      }
    });
  });
}
