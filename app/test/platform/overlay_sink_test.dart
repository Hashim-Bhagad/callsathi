import 'dart:async';

import 'package:callsathi/platform/adapters/buzzer.dart';
import 'package:callsathi/platform/adapters/overlay_sink.dart';
import 'package:callsathi/platform/adapters/warning_alerts.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingBuzzer implements Buzzer {
  final patterns = <List<int>>[];
  int get count => patterns.length;

  @override
  Future<void> buzz({List<int> pattern = BuzzPatterns.otpShield}) async => patterns.add(pattern);
}

class _Notices implements WarningNotices {
  final shown = <String>[];
  int cancels = 0;

  @override
  Future<void> show({required String title, required String body}) async => shown.add(title);

  @override
  Future<void> cancel() async => cancels++;
}

/// A sink whose warning buzz shares [buzzer], with the setting on.
OverlayWindowSink _sink(_CountingBuzzer buzzer, {_Notices? notices, bool vibrate = true}) => OverlayWindowSink(
  minInterval: Duration.zero,
  buzzer: buzzer,
  warnings: WarningAlerter(buzzer: buzzer, notices: notices ?? _Notices(), vibrateOnWarnings: () async => vibrate),
);

/// How [OverlayWindowSink] opens the window, seen at the plugin channel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('x-slayer/overlay_channel');
  const messenger = BasicMessageChannel<Object?>('x-slayer/overlay_messenger', JSONMessageCodec());
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binary.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'checkPermission' => true,
        'isOverlayActive' => false,
        _ => true,
      };
    });
    binary.setMockDecodedMessageHandler<Object?>(messenger, (m) async => m);
  });

  tearDown(() {
    final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binary.setMockMethodCallHandler(channel, null);
    binary.setMockDecodedMessageHandler<Object?>(messenger, null);
  });

  test('N3 a shield that opens while Dismiss closes the window waits for it', () async {
    final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var active = false;
    final closing = Completer<void>();
    binary.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'isOverlayActive':
          return active;
        case 'showOverlay':
          active = true;
          return true;
        case 'closeOverlay':
          await closing.future;
          // The old service stops a moment after the call returns.
          Future<void>.delayed(const Duration(milliseconds: 20), () => active = false);
          return true;
        default:
          return true;
      }
    });
    final sink = OverlayWindowSink();
    await sink.showOtpShield();
    final dismissing = sink.dismissShield(id: sink.shieldId);
    final second = sink.showOtpShield();
    await Future<void>.delayed(Duration.zero);
    closing.complete();
    await dismissing;
    await second;
    expect(calls.where((c) => c.method == 'showOverlay'), hasLength(2), reason: 'a new window, not the dying one');
  });

  Map<Object?, Object?> shown() =>
      calls.singleWhere((c) => c.method == 'showOverlay').arguments as Map<Object?, Object?>;

  test('OTP shield with no window open: opens full screen and fixed in place', () async {
    final sink = OverlayWindowSink();
    await sink.showOtpShield();
    final args = shown();
    expect(args['width'], -1);
    expect(args['height'], -1);
    expect(args['enableDrag'], isFalse);
  });

  test('a call opens the small pill, which can be dragged; dismiss closes it', () async {
    final sink = OverlayWindowSink();
    await sink.show(const LiveCallView(trust: TrustState.initial));
    final args = shown();
    expect(args['width'], OverlayWindowSink.pillWidthDp);
    expect(args['height'], OverlayWindowSink.pillHeightDp);
    expect(args['enableDrag'], isTrue);
    await sink.dismiss();
    expect(calls.map((c) => c.method), contains('closeOverlay'));
  });

  test('buzzes once per rise in each level\'s pattern, and when the OTP shield opens', () async {
    final buzzer = _CountingBuzzer();
    final notices = _Notices();
    var token = 'call-1';
    final sink = _sink(buzzer, notices: notices)..scope = () => (token: token, challengeId: null, pitchMode: false);
    LiveCallView at(TrustLevel level) => LiveCallView(trust: TrustState(level: level));
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    await sink.show(at(TrustLevel.checking));
    await sink.update(at(TrustLevel.beCareful));
    await settle();
    expect(buzzer.patterns, [BuzzPatterns.beCareful]);
    await sink.update(at(TrustLevel.beCareful));
    await sink.update(at(TrustLevel.likelyScam));
    await settle();
    expect(buzzer.patterns, [BuzzPatterns.beCareful, BuzzPatterns.likelyScam]);
    await sink.update(at(TrustLevel.likelyScam));
    await settle();
    expect(buzzer.count, 2, reason: 'never while the level holds');
    expect(notices.shown, ['Be careful on this call', 'Likely scam on this call']);

    await sink.showOtpShield();
    expect(buzzer.patterns.last, BuzzPatterns.otpShield);

    await sink.dismissShield();
    await sink.dismiss();
    token = 'call-2';
    await sink.show(at(TrustLevel.likelyScam));
    await settle();
    expect(buzzer.patterns.last, BuzzPatterns.likelyScam, reason: 'a new call buzzes again');
  });

  test('no warning buzz while the OTP shield is up, but the notice still goes out', () async {
    final buzzer = _CountingBuzzer();
    final notices = _Notices();
    final sink = _sink(buzzer, notices: notices)
      ..scope = () => (token: 'call-1', challengeId: null, pitchMode: false);
    await sink.showOtpShield();
    await sink.update(const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam)));
    await Future<void>.delayed(Duration.zero);
    expect(buzzer.count, 1);
    expect(notices.shown, ['Likely scam on this call']);
  });

  test('"Vibrate on warnings" off: no warning buzz, the notice still shows, the OTP shield still buzzes', () async {
    final buzzer = _CountingBuzzer();
    final notices = _Notices();
    final sink = _sink(buzzer, notices: notices, vibrate: false)
      ..scope = () => (token: 'call-1', challengeId: null, pitchMode: false);
    await sink.show(const LiveCallView(trust: TrustState(level: TrustLevel.beCareful)));
    await sink.update(const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam)));
    await Future<void>.delayed(Duration.zero);
    expect(buzzer.count, 0);
    expect(notices.shown, hasLength(2));
    await sink.showOtpShield();
    expect(buzzer.patterns, [BuzzPatterns.otpShield]);
  });

  test('the warning goes out even when the window cannot open', () async {
    final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binary.setMockMethodCallHandler(channel, (call) async => call.method == 'checkPermission' ? false : true);
    final buzzer = _CountingBuzzer();
    final sink = _sink(buzzer)..scope = () => (token: 'call-1', challengeId: null, pitchMode: false);
    await sink.update(const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam)));
    await Future<void>.delayed(Duration.zero);
    expect(buzzer.patterns, [BuzzPatterns.likelyScam]);
  });

  test('OTP shield without overlay permission fails, but still buzzes and posts a notice', () async {
    final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binary.setMockMethodCallHandler(channel, (call) async => call.method == 'checkPermission' ? false : true);
    final buzzer = _CountingBuzzer();
    final notices = _Notices();
    final sink = _sink(buzzer, notices: notices);
    await expectLater(sink.showOtpShield(), throwsStateError);
    expect(buzzer.patterns, [BuzzPatterns.otpShield]);
    expect(notices.shown, hasLength(1));
  });
}
