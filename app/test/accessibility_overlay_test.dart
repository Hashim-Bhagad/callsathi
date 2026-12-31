import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/overlay/overlay_entry.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/platform/adapters/overlay_sink.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const window = MethodChannel('callsathi/accessibility_overlay');
  const service = MethodChannel('callsathi/accessibility');
  const plugin = MethodChannel('x-slayer/overlay_channel');
  const renderer = MethodChannel('x-slayer/overlay');
  const view = LiveCallView(trust: TrustState.initial);
  final native = <MethodCall>[];
  final normal = <String>[];
  final resizes = <Object?>[];
  final statuses = <OverlayPath?>[];
  late OverlayWindowSink sink;
  late SharedPreferences prefs;
  late MemoryLog log;
  late bool connected;
  late bool permission;

  setUp(() async {
    native.clear();
    normal.clear();
    resizes.clear();
    statuses.clear();
    connected = permission = true;
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    log = MemoryLog();
    sink = OverlayWindowSink(minInterval: Duration.zero, log: log, onChanged: statuses.add);
    sink.selection = () => OverlayPath.selected(prefs);
    sink.scope = () => (token: 'call', challengeId: 7, pitchMode: true);
    sink.helpOffer = () => true;
    sink.voiceOnly = () => true;
    binary.setMockMethodCallHandler(window, (call) async {
      native.add(call);
      return call.method == 'showOverlay' ? connected : null;
    });
    binary.setMockMethodCallHandler(service, (call) async => connected);
    binary.setMockMethodCallHandler(plugin, (call) async {
      normal.add(call.method);
      return switch (call.method) {
        'checkPermission' => permission,
        'isOverlayActive' => false,
        _ => true,
      };
    });
    binary.setMockMethodCallHandler(renderer, (call) async {
      if (call.method == 'resizeOverlay') resizes.add(call.arguments);
      return true;
    });
  });

  tearDown(() async {
    await sink.dismissAll();
    for (final channel in [window, service, plugin, renderer]) {
      binary.setMockMethodCallHandler(channel, null);
    }
  });

  test('off by default, switch in either direction applies only after dismiss', () async {
    await sink.show(view);
    expect(sink.active, OverlayPath.plugin);
    await prefs.setBool(OverlayPath.prefKey, true);
    await sink.update(view);
    expect(native, isEmpty);
    await sink.dismiss();
    expect(normal, ['checkPermission', 'isOverlayActive', 'showOverlay', 'closeOverlay']);

    permission = false;
    await sink.show(view);
    expect(native.single.arguments, {'width': 260, 'height': 72, 'enableDrag': true});
    await prefs.setBool(OverlayPath.prefKey, false);
    await sink.update(view);
    expect(sink.active, OverlayPath.accessibility);
    await sink.dismiss();
    expect(native.map((c) => c.method), ['showOverlay', 'closeOverlay']);
    expect(statuses, [OverlayPath.plugin, null, OverlayPath.accessibility, null]);
    expect(normal, hasLength(4), reason: 'the service does not need display over other apps');
    expect(log.lines, isEmpty);
  });

  test('a disconnected service warns once and stays on the plugin for this call', () async {
    connected = false;
    await prefs.setBool(OverlayPath.prefKey, true);
    await sink.show(view);
    connected = true;
    await sink.update(view);
    expect(native, hasLength(1));
    expect(normal, contains('showOverlay'));
    expect(sink.active, OverlayPath.plugin);
    expect(log.lines.single, contains('warn: Accessibility overlay unavailable'));
    await sink.dismiss();
    await sink.show(view);
    expect(sink.active, OverlayPath.accessibility);
  });

  test('no permission for either path: retries do not repeat the warning', () async {
    permission = connected = false;
    await prefs.setBool(OverlayPath.prefKey, true);
    await sink.show(view);
    await sink.update(view);
    expect(log.lines, hasLength(1));
    expect(native, hasLength(1));
    expect(sink.active, isNull);
    expect(normal, ['checkPermission', 'checkPermission']);
    await sink.dismiss();
    connected = true;
    await sink.show(view);
    expect(sink.active, OverlayPath.accessibility);
  });

  test('a new service renderer receives the latest frame, actions, answers and shield on its private port', () async {
    final guard = ReceivePort();
    final cached = ReceivePort();
    final actions = <Map>[];
    final stray = <Object?>[];
    expect(IsolateNameServer.registerPortWithName(guard.sendPort, guardPortName), isTrue);
    expect(IsolateNameServer.registerPortWithName(cached.sendPort, overlayPortName), isTrue);
    addTearDown(() {
      IsolateNameServer.removePortNameMapping(guardPortName);
      IsolateNameServer.removePortNameMapping(overlayPortName);
      guard.close();
      cached.close();
    });
    cached.listen(stray.add);
    guard.listen((dynamic message) {
      final action = message as Map;
      actions.add(action);
      if (action['action'] == OverlayActions.ready) {
        sink.resendLast(accessibilityPort: action['data']['port'] as SendPort);
      }
    });
    await prefs.setBool(OverlayPath.prefKey, true);
    await sink.show(view);
    await sink.update(const LiveCallView(trust: TrustState.initial, speakerOn: true));
    final controller = OverlayController.start(accessibility: true);
    addTearDown(controller.dispose);
    await pumpEventQueue();
    expect(controller.frame.value.view?.speakerOn, isTrue);
    expect(controller.frame.value.pitchMode, isTrue);
    expect(controller.frame.value.helpOffer, isTrue);
    expect(controller.frame.value.voiceOnly, isTrue);
    expect(controller.frame.value.challengeId, 7);
    expect(resizes.single, {'width': 260, 'height': 72, 'enableDrag': true});

    await controller.setExpanded(true);
    expect(resizes.last, {'width': -1, 'height': 440, 'enableDrag': true});
    controller.requestQuickAnswer();
    await pumpEventQueue();
    expect(actions.last['action'], OverlayActions.quickAnswer);
    expect(actions.last['token'], 'call');
    sink.sendExtra({
      OverlayMsg.type: OverlayMsg.quickAnswer,
      'token': 'call',
      'answer': const QuickAnswerView(QuickAnswerState.answered, text: 'Ready').toJson(),
    });
    await pumpEventQueue();
    expect(controller.frame.value.quickAnswer?.text, 'Ready');
    await sink.showOtpShield();
    await pumpEventQueue();
    expect(resizes.last, {'width': -1, 'height': -1, 'enableDrag': false});
    await controller.dismissOtpShield();
    expect(resizes.last, {'width': -1, 'height': 440, 'enableDrag': true});
    await controller.setExpanded(false);
    expect(resizes.last, {'width': 260, 'height': 72, 'enableDrag': true});
    await sink.dismiss();
    await pumpEventQueue();
    expect(controller.frame.value.view, isNull);
    expect(IsolateNameServer.lookupPortByName(overlayPortName), cached.sendPort);
    expect(stray, isEmpty);
    expect(normal, isEmpty);
  });

  test('a shield after hang-up starts full screen, replays on ready, and closes on dismiss', () async {
    await prefs.setBool(OverlayPath.prefKey, true);
    await sink.showOtpShield();
    expect(native.single.arguments, {'width': -1, 'height': -1, 'enableDrag': false});
    final port = ReceivePort();
    addTearDown(port.close);
    sink.resendLast(accessibilityPort: port.sendPort);
    expect(await port.first, {OverlayMsg.type: OverlayMsg.otpShield, OverlayMsg.shieldId: 1});
    await sink.dismissShield();
    expect(native.last.method, 'closeOverlay');
    expect(sink.active, isNull);
  });

  test('disconnect during a call restores the current view on the normal overlay', () async {
    await prefs.setBool(OverlayPath.prefKey, true);
    final cached = ReceivePort();
    addTearDown(() {
      IsolateNameServer.removePortNameMapping(overlayPortName);
      cached.close();
    });
    expect(IsolateNameServer.registerPortWithName(cached.sendPort, overlayPortName), isTrue);
    await sink.show(view);
    await binary.handlePlatformMessage(
      window.name,
      window.codec.encodeMethodCall(const MethodCall('disconnected')),
      null,
    );
    expect((await cached.first as Map)['token'], 'call');
    expect(sink.active, OverlayPath.plugin);
    expect(log.lines.single, contains('warn:'));
    await sink.dismiss();
    expect(normal.last, 'closeOverlay');
  });

  test('the shield and first frame share one opening; hang-up waits and leaves the shield up', () async {
    final opening = Completer<bool>();
    binary.setMockMethodCallHandler(window, (call) async {
      native.add(call);
      if (call.method == 'showOverlay') return opening.future;
      return null;
    });
    await prefs.setBool(OverlayPath.prefKey, true);
    final pending = [sink.show(view), sink.showOtpShield(), sink.dismiss()];
    opening.complete(true);
    await Future.wait(pending);
    // H5: a code that came just before hang-up keeps its warning.
    expect(native.map((c) => c.method), ['showOverlay']);
    expect(sink.active, OverlayPath.accessibility);
    await sink.dismissShield(id: sink.shieldId);
    expect(native.map((c) => c.method), ['showOverlay', 'closeOverlay']);
    expect(sink.active, isNull);
  });

  testWidgets('service renderer uses the same pill, pitch card, Quick answer and collapse button', (tester) async {
    await usePhone(tester);
    final controller = OverlayController.start(accessibility: true);
    addTearDown(controller.dispose);
    controller.frame.value = const OverlayFrame(
      token: 'call',
      pitchMode: true,
      view: LiveCallView(
        trust: TrustState.initial,
        streaming: true,
        speakerOn: true,
        pitchSectionId: 1,
        pitchBody: 'Delivery details',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCallSathiTheme(),
        home: Material(
          child: ValueListenableBuilder<OverlayFrame>(
            valueListenable: controller.frame,
            builder: (context, frame, _) => defaultOverlayBuilder(context, frame, controller),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(OverlayPill));
    await tester.pumpAndSettle();
    expect(find.byType(OverlayCard), findsOneWidget);
    expect(find.text('Delivery details'), findsOneWidget);
    await tester.tap(find.byKey(const Key('quickAnswer')));
    await tester.pump();
    expect(controller.frame.value.quickAnswer?.state, QuickAnswerState.working);
    await tester.tap(find.byTooltip('Make smaller'));
    await tester.pumpAndSettle();
    expect(find.byType(OverlayPill), findsOneWidget);
    expect(resizes.last, {'width': 260, 'height': 72, 'enableDrag': true});
  });

  testWidgets('Debug saves the switch and shows the next available window after returning from Settings', (
    tester,
  ) async {
    connected = false;
    final (settings, _) = await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    final version = find.byKey(const Key('versionLine'));
    await tester.scrollUntilVisible(version, 200, scrollable: find.byType(Scrollable).first);
    // Built is not on screen: bring it fully into view before the long-press.
    await tester.ensureVisible(version);
    await tester.pumpAndSettle();
    await tester.longPress(version);
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('accessibilityOverlaySwitch'));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.textContaining('Active overlay: off'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await settings.reload();
    expect(OverlayPath.selected(settings), OverlayPath.accessibility);
    expect(find.textContaining('Accessibility service is off.'), findsOneWidget);
    expect(find.textContaining('Next call: normal overlay'), findsOneWidget);
    connected = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('Next call: accessibility overlay'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(OverlayPath.selected(settings), OverlayPath.plugin);
    expectNoFakeWord(tester);
  });
}
