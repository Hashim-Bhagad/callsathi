// Live call path review fixes on the app side (H1, H2, H5, H7, H8, M2, M4,
// M7, L3). Mocked platform channels and fake streams only.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:another_telephony/telephony.dart' show SendStatus;
import 'package:callsathi/guard/call_detector.dart';
import 'package:callsathi/guard/mic_capture.dart';
import 'package:callsathi/overlay/overlay_bus.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/platform/adapters/connectivity.dart';
import 'package:callsathi/platform/adapters/contacts_source.dart';
import 'package:callsathi/platform/adapters/overlay_sink.dart';
import 'package:callsathi/platform/adapters/sms_gateway.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:callsathi_core/trust.dart' show EmergencyAlerter;
import 'package:connectivity_plus/connectivity_plus.dart' as plus;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phone_state/phone_state.dart';
import 'package:record/record.dart' show AudioRouteChangeMode;

class _PhoneState implements PhoneState {
  _PhoneState(this.status, [this.number]);
  @override
  PhoneStateStatus status;
  @override
  String? number;
  @override
  Duration? duration;
}

class _Plugin implements plus.Connectivity {
  final first = Completer<List<plus.ConnectivityResult>>();
  final changes = StreamController<List<plus.ConnectivityResult>>.broadcast();
  @override
  Future<List<plus.ConnectivityResult>> checkConnectivity() => first.future;
  @override
  Stream<List<plus.ConnectivityResult>> get onConnectivityChanged => changes.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const plugin = MethodChannel('x-slayer/overlay_channel');
  const renderer = MethodChannel('x-slayer/overlay');

  group('CallDetector', () {
    late StreamController<CallEvent> screening;
    late StreamController<PhoneState> phone;
    late PhoneStateStatus aggregate;
    late FakeClock clock;
    late CallDetector detector;
    late List<CallEvent> got;
    Future<void> flush() => Future<void>.delayed(Duration.zero);

    setUp(() {
      aggregate = PhoneStateStatus.CALL_ENDED;
      screening = StreamController<CallEvent>();
      phone = StreamController<PhoneState>.broadcast(onListen: () => phone.add(_PhoneState(aggregate)));
      clock = FakeClock();
      detector = CallDetector(screening: screening.stream, phoneState: phone.stream, clock: clock);
      got = [];
      detector.events.listen(got.add);
    });

    tearDown(() async {
      await detector.stop();
      await screening.close();
      await phone.close();
    });

    test('H1: the startup reading carries its time', () async {
      aggregate = PhoneStateStatus.CALL_STARTED;
      final at = clock.nowMs();
      final snapshot = await detector.start();
      expect(snapshot?.offHook, isTrue);
      expect(snapshot?.atMs, at);
    });

    test('M7 (not reproducible): two CALL_ENDED edges at once still leave one listener', () async {
      await detector.start();
      phone.add(_PhoneState(PhoneStateStatus.CALL_STARTED, '9876543210'));
      await flush();
      phone.add(_PhoneState(PhoneStateStatus.CALL_ENDED)); // dual SIM: both lines
      phone.add(_PhoneState(PhoneStateStatus.CALL_ENDED));
      await flush();
      await flush();
      expect(got.where((e) => e.kind == CallEventKind.hungUp), hasLength(1));
      got.clear();
      clock.advance(const Duration(seconds: 5));
      phone.add(_PhoneState(PhoneStateStatus.CALL_INCOMING, '9876543211'));
      await flush();
      expect(got.where((e) => e.kind == CallEventKind.detected), hasLength(1), reason: 'one listener, one event');
    });
  });

  group('H2 Emergency SMS', () {
    test('parts follow the real encoding', () {
      expect(SmsParts.count('a' * 160), 1);
      expect(SmsParts.count('a' * 161), 2);
      expect(SmsParts.count('€' * 80), 1, reason: 'GSM-7 extension: two septets each');
      expect(SmsParts.count('€' * 81), 2);
      expect(SmsParts.count('क' * 70), 1);
      expect(SmsParts.count('क' * 71), 2);
      expect(SmsParts.count('₹' * 135), 3, reason: 'UCS-2 parts hold 67');
      final hindi = EmergencyAlerter.message(userName: 'राज', topReason: 'asked for your OTP', number: '+919812345678');
      expect(hindi.length, lessThan(160));
      expect(SmsParts.count(hindi), greaterThan(1), reason: 'one Devanagari name makes it UCS-2');
    });

    test('a non-ASCII alert goes as multipart and reports delivery', () async {
      final sends = <bool>[];
      final gateway = TelephonySmsGateway(
        permitted: () async => true,
        sender: ({required to, required body, required multipart, required onStatus}) async {
          sends.add(multipart);
          onStatus(SendStatus.SENT);
          onStatus(SendStatus.DELIVERED);
        },
      );
      final body = EmergencyAlerter.message(userName: 'राज', topReason: 'asked for your OTP', number: null);
      expect(await gateway.send('+919800000001', body), SmsSendResult.sent);
      expect(sends, [true]);
    });

    test('a missing SMS permission fails at once and never waits on the plugin', () async {
      var called = false;
      final log = MemoryLog();
      final gateway = TelephonySmsGateway(
        permitted: () async => false,
        log: log,
        sender: ({required to, required body, required multipart, required onStatus}) async => called = true,
      );
      expect(await gateway.send('+919800000001', 'hi'), SmsSendResult.failed);
      expect(called, isFalse);
      expect(log.lines.single, contains('warn: SMS permission missing'));
    });

    test('a plugin that never answers is unknown, not a hang', () async {
      final gateway = TelephonySmsGateway(
        permitted: () async => true,
        invokeTimeout: const Duration(milliseconds: 20),
        sender: ({required to, required body, required multipart, required onStatus}) => Completer<void>().future,
      );
      expect(await gateway.send('+919800000001', 'hi').timeout(const Duration(seconds: 2)), SmsSendResult.unknown);
    });
  });

  group('H7 Contacts access', () {
    test('without it, callers read as not saved and it warns once', () async {
      final log = MemoryLog();
      final contacts = DeviceContactsSource(permitted: () async => false, log: log);
      expect(await contacts.lookupByNumber('+919812345678'), isNull);
      expect(await contacts.lookupByNumber('+919812345679'), isNull);
      expect(await contacts.all(), isEmpty);
      expect(log.lines, hasLength(1));
      expect(log.lines.single, isNot(contains('+91')));
    });
  });

  test('L6: no Kotlin log line passes the exception object (its message can hold a number)', () {
    final files = Directory('android/app/src/main/kotlin').listSync(recursive: true).whereType<File>();
    final bad = RegExp(r'Log\.[iwe]\([^\n]*,\s*e\)');
    for (final f in files.where((f) => f.path.endsWith('.kt'))) {
      expect(bad.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
  });

  test('M2: capture follows a new input when a headset goes away', () {
    expect(RecordPcmSource.config.audioRouteChange, AudioRouteChangeMode.follow);
  });

  test('L3: a reading that lands after dispose does not throw', () async {
    final p = _Plugin();
    final c = DeviceConnectivity(plugin: p);
    await c.dispose();
    p.first.complete([plus.ConnectivityResult.none]);
    await c.ready;
    await p.changes.close();
  });

  group('H5 overlay window', () {
    late List<String> calls;
    late int activeAfterClose;
    late bool active;

    setUp(() {
      calls = [];
      active = false;
      activeAfterClose = 0;
      binary.setMockMethodCallHandler(plugin, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'checkPermission':
            return true;
          case 'isOverlayActive':
            if (activeAfterClose > 0) {
              activeAfterClose--;
              return true;
            }
            return active;
          case 'showOverlay':
            active = true;
            return true;
          case 'closeOverlay':
            // The plugin stops its service later: isActive stays true a bit.
            active = false;
            activeAfterClose = 2;
            return true;
        }
        return true;
      });
      binary.setMockDecodedMessageHandler<Object?>(
        const BasicMessageChannel<Object?>('x-slayer/overlay_messenger', JSONMessageCodec()),
        (m) async => m,
      );
    });

    tearDown(() {
      binary.setMockMethodCallHandler(plugin, null);
      binary.setMockDecodedMessageHandler<Object?>(
        const BasicMessageChannel<Object?>('x-slayer/overlay_messenger', JSONMessageCodec()),
        null,
      );
    });

    test('a new call right after a close waits for the old window to go', () async {
      final sink = OverlayWindowSink(minInterval: Duration.zero);
      await sink.show(const LiveCallView(trust: TrustState.initial));
      await sink.dismiss();
      await sink.show(const LiveCallView(trust: TrustState.initial));
      expect(calls.where((c) => c == 'showOverlay'), hasLength(2), reason: 'not skipped on a stale isActive');
      await sink.dismissAll();
    });

    test('hang-up keeps a shield up; its Dismiss closes the window; an old id does not', () async {
      final sink = OverlayWindowSink(minInterval: Duration.zero);
      await sink.show(const LiveCallView(trust: TrustState.initial));
      await sink.showOtpShield();
      await sink.dismiss();
      expect(calls, isNot(contains('closeOverlay')));
      expect(sink.active, OverlayPath.plugin);
      await sink.dismissShield(id: sink.shieldId - 1);
      expect(sink.active, OverlayPath.plugin, reason: 'a Dismiss for an older shield');
      await sink.dismissShield(id: sink.shieldId);
      expect(calls.last, 'closeOverlay');
      expect(sink.active, isNull);
    });

    test('L2: a window a dead Guard left is closed at start', () async {
      active = true;
      await OverlayWindowSink().closeOrphan();
      expect(calls, containsAllInOrder(['isOverlayActive', 'closeOverlay']));
    });
  });

  group('M4 shield Dismiss in the overlay engine', () {
    late List<Object?> rendererCalls;
    late Completer<void>? resizeGate;
    late List<String> pluginCalls;

    setUp(() {
      rendererCalls = [];
      resizeGate = null;
      pluginCalls = [];
      binary.setMockMethodCallHandler(renderer, (call) async {
        rendererCalls.add(call.method);
        if (call.method == 'resizeOverlay') await resizeGate?.future;
        return true;
      });
      binary.setMockMethodCallHandler(plugin, (call) async {
        pluginCalls.add(call.method);
        return true;
      });
    });

    tearDown(() {
      binary.setMockMethodCallHandler(renderer, null);
      binary.setMockMethodCallHandler(plugin, null);
      IsolateNameServer.removePortNameMapping(guardPortName);
    });

    test('a second shield that arrives while the first closes stays up', () async {
      final guard = ReceivePort();
      addTearDown(guard.close);
      final actions = <Map>[];
      final ready = Completer<SendPort>();
      guard.listen((dynamic m) {
        final a = m as Map;
        actions.add(a);
        if (a['action'] == OverlayActions.ready) ready.complete(a['data']['port'] as SendPort);
      });
      IsolateNameServer.registerPortWithName(guard.sendPort, guardPortName);
      final c = OverlayController.start(accessibility: true);
      addTearDown(c.dispose);
      final port = await ready.future;
      port.send({OverlayMsg.type: OverlayMsg.otpShield, OverlayMsg.shieldId: 1});
      await pumpEventQueue();
      expect(c.frame.value.otpShield, isTrue);

      resizeGate = Completer<void>();
      final closing = c.dismissOtpShield();
      port.send({OverlayMsg.type: OverlayMsg.otpShield, OverlayMsg.shieldId: 2});
      await pumpEventQueue();
      resizeGate!.complete();
      await closing;
      await pumpEventQueue();
      expect(c.frame.value.otpShield, isTrue);
      expect(actions.where((a) => a['action'] == OverlayActions.otpShieldDismissed), isEmpty);

      await c.dismissOtpShield();
      await pumpEventQueue();
      final dismissed = actions.singleWhere((a) => a['action'] == OverlayActions.otpShieldDismissed);
      expect(dismissed['data'], {OverlayMsg.shieldId: 2});
      expect(rendererCalls, contains('updateFlag'), reason: 'focus for Back, then given back');
    });

    test('with no Guard listening, Dismiss closes the empty window itself', () async {
      final c = OverlayController.start(accessibility: true);
      addTearDown(c.dispose);
      c.frame.value = const OverlayFrame(otpShield: true, shieldId: 1);
      await c.dismissOtpShield();
      expect(pluginCalls, contains('closeOverlay'));
    });
  });

  group('H8 OTP shield layout', () {
    Future<bool Function()> pump(WidgetTester tester, Size size, {double scale = 1}) async {
      tester.view.physicalSize = size * 2.7;
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
      var dismissed = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCallSathiTheme(),
          home: MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
            child: OtpShield(onDismiss: () => dismissed = true, haptics: false),
          ),
        ),
      );
      await tester.pump();
      return () => dismissed;
    }

    for (final (name, size, scale) in [
      ('200% font, portrait', const Size(400, 800), 2.0),
      ('landscape', const Size(800, 360), 1.0),
      ('200% font, landscape', const Size(800, 360), 2.0),
    ]) {
      testWidgets('Dismiss stays reachable: $name', (tester) async {
        final dismissed = await pump(tester, size, scale: scale);
        expect(tester.takeException(), isNull, reason: 'no overflow');
        final button = find.byKey(const Key('otpShieldDismiss'));
        final box = tester.getRect(button);
        expect(box.bottom, lessThanOrEqualTo(size.height));
        expect(box.height, greaterThanOrEqualTo(48));
        await tester.pumpAndSettle(); // past OtpShield.armAfter
        await tester.tap(button);
        expect(dismissed(), isTrue);
      });
    }

    testWidgets('the warning scrolls when it does not fit', (tester) async {
      await pump(tester, const Size(800, 360), scale: 2.0);
      await tester.drag(find.byKey(const Key('otpShieldScroll')), const Offset(0, -400));
      await tester.pump();
      expect(find.textContaining('official number'), findsOneWidget);
    });

    testWidgets('Back dismisses it, once', (tester) async {
      var count = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCallSathiTheme(),
          home: OtpShield(onDismiss: () => count++, haptics: false),
        ),
      );
      await tester.pumpAndSettle(); // past OtpShield.armAfter
      await tester.binding.handlePopRoute();
      await _back(tester);
      await tester.tap(find.byKey(const Key('otpShieldDismiss')));
      expect(count, 1);
    });

    testWidgets('the hardware Back key dismisses it', (tester) async {
      var count = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCallSathiTheme(),
          home: OtpShield(onDismiss: () => count++, haptics: false),
        ),
      );
      await tester.pumpAndSettle(); // past OtpShield.armAfter
      await _back(tester);
      expect(count, 1);
    });
  });
}

Future<void> _back(WidgetTester tester) async {
  await tester.sendKeyDownEvent(
    LogicalKeyboardKey.goBack,
    platform: 'web',
    physicalKey: PhysicalKeyboardKey.browserBack,
  );
  await tester.sendKeyUpEvent(LogicalKeyboardKey.goBack, platform: 'web', physicalKey: PhysicalKeyboardKey.browserBack);
}
