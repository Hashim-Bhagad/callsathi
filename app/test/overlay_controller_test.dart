import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/overlay/overlay_bus.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// flutter_overlay_window 1.0.2 adds the window at showOverlay's size in
/// pixels, so the overlay engine sets the pill's dp size itself: whenever its
/// window reports a wrong size, and for each new call (the engine outlives
/// the window, and a call's first frame can come before its window).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const overlayChannel = MethodChannel('x-slayer/overlay');
  final resizes = <Map<Object?, Object?>>[];

  setUp(() {
    resizes.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, (
      call,
    ) async {
      if (call.method == 'resizeOverlay') resizes.add(call.arguments as Map<Object?, Object?>);
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, null);
  });

  Map<String, Object?> frameFor(String token) => {
    OverlayMsg.type: OverlayMsg.view,
    'view': const LiveCallView(trust: TrustState.initial).toJson(),
    'token': token,
  };

  // One controller per engine: the plugin's overlayListener allows one listener.
  test('sizes the pill in dp on start and per new call, never per frame or under the OTP shield', () async {
    final c = OverlayController.start();
    addTearDown(c.dispose);
    await pumpEventQueue();
    expect(resizes, [
      {'width': 260, 'height': 72, 'enableDrag': true},
    ]);

    final SendPort port = IsolateNameServer.lookupPortByName(overlayPortName)!;
    port.send(frameFor('call-1'));
    await pumpEventQueue();
    expect(resizes, hasLength(2), reason: 'first frame of a call');

    port.send(frameFor('call-1'));
    await pumpEventQueue();
    expect(resizes, hasLength(2), reason: 'same call: no resize per frame');

    // Expanded, then a new call arrives: the window goes back to the pill.
    await c.setExpanded(true);
    expect(resizes.last, {'width': -1, 'height': 440, 'enableDrag': true});
    port.send(frameFor('call-2'));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isFalse);
    expect(resizes.last, {'width': 260, 'height': 72, 'enableDrag': true});

    // The window itself arrives later, at the plugin's pixel size: 260 x 72 px
    // on a 420 dpi phone is 99 x 27 dp. Its first size report fixes it.
    final view = TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
    addTearDown(view.reset);
    view.devicePixelRatio = 2.625;
    resizes.clear();
    view.physicalSize = const Size(260, 72);
    await pumpEventQueue();
    expect(resizes, [
      {'width': 260, 'height': 72, 'enableDrag': true},
    ]);
    view.physicalSize = const Size(683, 189); // 260 x 72 dp: right already
    await pumpEventQueue();
    expect(resizes, hasLength(1));

    // The expanded card's window is not the pill's business.
    await c.setExpanded(true);
    view.physicalSize = const Size(1080, 1155);
    await pumpEventQueue();
    expect(resizes.last, {'width': -1, 'height': 440, 'enableDrag': true});
    await c.setExpanded(false);
    expect(resizes.last, {'width': 260, 'height': 72, 'enableDrag': true});

    // The expanded window fits the card: a Live check panel makes it taller.
    // A 1080 x 2400 px phone at 420 dpi: 914 dp tall.
    view.display.size = const Size(1080, 2400);
    addTearDown(view.display.reset);
    c.fitExpanded(500);
    expect(resizes.last, {'width': 260, 'height': 72, 'enableDrag': true}, reason: 'collapsed: not the card');
    await c.setExpanded(true);
    c.fitExpanded(611.4);
    await pumpEventQueue();
    expect(resizes.last, {'width': -1, 'height': 612, 'enableDrag': true});
    final count = resizes.length;
    c.fitExpanded(614); // a countdown tick, not a new size
    await pumpEventQueue();
    expect(resizes, hasLength(count));
    // Never past 80% of the screen; the card scrolls inside.
    final display = view.display;
    final cap = (display.size.height / display.devicePixelRatio * 0.8).floor();
    c.fitExpanded(5000);
    await pumpEventQueue();
    expect(resizes.last, {'width': -1, 'height': cap, 'enableDrag': true});
    // Collapse and expand again: it opens at the fitted size, no jump.
    await c.setExpanded(false);
    await c.setExpanded(true);
    expect(resizes.last, {'width': -1, 'height': cap, 'enableDrag': true});
    await c.setExpanded(false);

    // A new call never shrinks the window under the full screen OTP shield.
    port.send({OverlayMsg.type: OverlayMsg.otpShield});
    await pumpEventQueue();
    expect(resizes.last, {'width': -1, 'height': -1, 'enableDrag': false});

    port.send(frameFor('call-3'));
    await pumpEventQueue();
    expect(c.frame.value.otpShield, isTrue);
    expect(resizes.last, {'width': -1, 'height': -1, 'enableDrag': false});

    // After hang-up the shield can get a new window that comes up small (its
    // resize went out before the window existed): it is made full screen.
    resizes.clear();
    view.physicalSize = const Size(260, 72);
    await pumpEventQueue();
    expect(resizes, [
      {'width': -1, 'height': -1, 'enableDrag': false},
    ]);
    view.physicalSize = const Size(1080, 2400);
    await pumpEventQueue();
    expect(resizes, hasLength(1), reason: 'full screen already');

    // Likely scam opens the card by itself, once per call.
    port.send({OverlayMsg.type: OverlayMsg.dismiss});
    await pumpEventQueue();
    Map<String, Object?> at(String token, TrustLevel level) => {
      OverlayMsg.type: OverlayMsg.view,
      'view': LiveCallView(trust: TrustState(level: level)).toJson(),
      'token': token,
    };
    port.send(at('call-4', TrustLevel.checking));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isFalse);
    port.send(at('call-4', TrustLevel.beCareful));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isFalse, reason: 'Be careful stays a pill');
    port.send(at('call-4', TrustLevel.likelyScam));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isTrue);
    expect(c.frame.value.stampVerdict, isTrue, reason: 'the verdict stamps in as the card opens');
    expect(resizes.last['height'], greaterThan(72));
    await c.setExpanded(false); // the User closes it
    expect(c.frame.value.stampVerdict, isFalse, reason: 'the stamp plays once');
    port.send(at('call-4', TrustLevel.likelyScam));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isFalse, reason: 'once per call');
    expect(c.frame.value.stampVerdict, isFalse);
    await c.setExpanded(true); // the User opens it again: no second stamp
    expect(c.frame.value.stampVerdict, isFalse);
    await c.setExpanded(false);
    port.send(at('call-5', TrustLevel.likelyScam));
    await pumpEventQueue();
    expect(c.frame.value.expanded, isTrue, reason: 'a new call alerts again');
  });

  test('the vendored window follows a rotation: the new screen size, laid out from the size asked for', () {
    // Native only: the overlay engine hears nothing until its window changes
    // size, and its resizes are clamped to the screen size the service holds.
    final service = File(
      '../third_party/flutter_overlay_window/android/src/main/java/flutter/overlay/window/flutter_overlay_window/OverlayService.java',
    ).readAsStringSync();
    final at = service.indexOf('public void onConfigurationChanged(');
    expect(at, greaterThan(0), reason: 'the patch in third_party/README.md');
    final body = service.substring(at, service.indexOf('\n    }\n', at));
    final steps = [
      'readScreenSize();',
      'params.width = lastVisibleWidthPx;',
      'params.height = lastVisibleHeightPx;',
      'clampParamsToScreen(params);',
      'windowManager.updateViewLayout(flutterView, params);',
    ].map(body.indexOf).toList();
    expect(steps, everyElement(greaterThan(0)));
    expect(steps, orderedEquals([...steps]..sort()));
    // The size asked for (-1 fills the screen) is kept before it becomes pixels.
    final start = service.substring(service.indexOf('public int onStartCommand('), at);
    final remembered = start.indexOf('rememberVisibleDimensions(params);');
    expect(remembered, inInclusiveRange(1, start.indexOf('clampParamsToScreen(params);')));
  });
}
