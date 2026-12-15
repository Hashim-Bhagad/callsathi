import 'dart:async';

import 'package:callsathi/platform/adapters/buzzer.dart';
import 'package:callsathi/platform/adapters/overlay_sink.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingBuzzer implements Buzzer {
  int count = 0;

  @override
  Future<void> buzz() async => count++;
}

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

  test('buzzes once per call on the first Likely scam, and when the OTP shield opens', () async {
    final buzzer = _CountingBuzzer();
    var token = 'call-1';
    final sink = OverlayWindowSink(minInterval: Duration.zero, buzzer: buzzer)
      ..scope = () => (token: token, challengeId: null, pitchMode: false);
    LiveCallView at(TrustLevel level) => LiveCallView(trust: TrustState(level: level));

    await sink.show(at(TrustLevel.checking));
    await sink.update(at(TrustLevel.beCareful));
    expect(buzzer.count, 0);
    await sink.update(at(TrustLevel.likelyScam));
    expect(buzzer.count, 1);
    await sink.update(at(TrustLevel.likelyScam));
    expect(buzzer.count, 1, reason: 'once per call');

    await sink.showOtpShield();
    expect(buzzer.count, 2);

    await sink.dismissShield();
    await sink.dismiss();
    token = 'call-2';
    await sink.show(at(TrustLevel.likelyScam));
    expect(buzzer.count, 3, reason: 'a new call buzzes again');
  });

  test('no Likely scam buzz while the OTP shield is up', () async {
    final buzzer = _CountingBuzzer();
    final sink = OverlayWindowSink(minInterval: Duration.zero, buzzer: buzzer)
      ..scope = () => (token: 'call-1', challengeId: null, pitchMode: false);
    await sink.showOtpShield();
    await sink.update(const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam)));
    expect(buzzer.count, 1);
    await sink.dismissShield();
    await sink.update(const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam)));
    expect(buzzer.count, 2, reason: 'after the shield, the scam still buzzes once');
  });
}
