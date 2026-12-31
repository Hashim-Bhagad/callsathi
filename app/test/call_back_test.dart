import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/features/calls/call_back_screen.dart';
import 'package:callsathi/guard/call_back.dart';
import 'package:callsathi/overlay/overlay_entry.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import 'helpers.dart';

const _ramesh = SavedContactInfo(lookupKey: 'r1', displayName: 'Ramesh Traders', numbersE164: ['+919800000011', '+919800000012']);

const _change = TrustReason(
  code: 'payment_change',
  text: 'Said their bank account or UPI ID has changed',
  quote: 'account number change ho gaya hai',
  strong: true,
);

LiveCallView _view(
  TrustLevel level, {
  List<TrustReason> reasons = const [_change],
  String? name,
  bool replay = false,
}) => LiveCallView(
  trust: TrustState(level: level, reasons: reasons),
  otherPartyName: name,
  replay: replay,
  speakerOn: true,
);

void main() {
  group('which call back: saved number or picker', () {
    test('a Saved contact: the dialer with the saved number that matched the call', () {
      expect(CallBackTrusted.choose(_ramesh, '+919800000012'), const DialSaved('+919800000012'));
      expect(CallBackTrusted.choose(_ramesh, '+919899999999'), const DialSaved('+919800000011'));
    });

    test('anyone else: the contact picker', () {
      expect(CallBackTrusted.choose(null, '+919812345678'), const PickTrusted());
      expect(CallBackTrusted.choose(null, null), const PickTrusted());
    });

    CallBackTrusted planner(List<String> dialled, List<String> picked) => CallBackTrusted(
      contacts: fx.FakeContactsSource([_ramesh]),
      dial: (n) async => dialled.add(n),
      pick: () async => picked.add('pick'),
    );

    test('tapped during a Saved contact\'s call: nothing opens until the User hangs up', () async {
      final dialled = <String>[], picked = <String>[];
      final p = planner(dialled, picked);
      p.onCallEvent(const CallEvent.detected(e164: '+919800000011', direction: CallDirection.incoming, tsMs: 1));
      p.onCallEvent(const CallEvent.offHook(tsMs: 2));
      await p.request();
      expect(dialled, isEmpty, reason: 'never during the call');
      expect(p.pending, const DialSaved('+919800000011'));
      p.onCallEvent(const CallEvent.hungUp(tsMs: 3));
      await Future<void>.delayed(Duration.zero);
      expect(dialled, ['+919800000011']);
      expect(picked, isEmpty);
    });

    test('a caller who is not saved: the picker opens after hang-up', () async {
      final dialled = <String>[], picked = <String>[];
      final p = planner(dialled, picked);
      p.onCallEvent(const CallEvent.detected(e164: '+919812345678', direction: CallDirection.incoming, tsMs: 1));
      await p.request();
      expect(picked, isEmpty);
      p.onCallEvent(const CallEvent.hungUp(tsMs: 3));
      await Future<void>.delayed(Duration.zero);
      expect(picked, ['pick']);
      expect(dialled, isEmpty);
    });

    test('a tap that lands after hang-up opens at once; a new call drops an old tap', () async {
      final dialled = <String>[], picked = <String>[];
      final p = planner(dialled, picked);
      p.onCallEvent(const CallEvent.detected(e164: '+919800000011', direction: CallDirection.incoming, tsMs: 1));
      p.onCallEvent(const CallEvent.hungUp(tsMs: 2));
      await p.request();
      expect(dialled, ['+919800000011']);

      p.onCallEvent(const CallEvent.detected(e164: '+919800000011', direction: CallDirection.incoming, tsMs: 3));
      await p.request();
      p.onCallEvent(const CallEvent.detected(e164: '+919812345678', direction: CallDirection.incoming, tsMs: 4));
      p.onCallEvent(const CallEvent.hungUp(tsMs: 5));
      await Future<void>.delayed(Duration.zero);
      expect(dialled, hasLength(1), reason: 'the tap was for the earlier call');
    });
  });

  test('another call ringing during the call keeps the promised call back', () async {
    final dialled = <String>[], picked = <String>[];
    final p = CallBackTrusted(
      contacts: fx.FakeContactsSource([_ramesh]),
      dial: (n) async => dialled.add(n),
      pick: () async => picked.add('pick'),
    );
    // The number can arrive after the call is picked up.
    p.onCallEvent(const CallEvent(kind: CallEventKind.detected, tsMs: 1));
    p.onCallEvent(const CallEvent.offHook(tsMs: 2));
    p.onCallEvent(const CallEvent.detected(e164: '+919800000011', direction: CallDirection.incoming, tsMs: 3));
    await p.request();
    p.onCallEvent(const CallEvent.detected(e164: '+919812345678', direction: CallDirection.incoming, tsMs: 4));
    p.onCallEvent(const CallEvent(kind: CallEventKind.detected, tsMs: 5));
    p.onCallEvent(const CallEvent.hungUp(tsMs: 6));
    await Future<void>.delayed(Duration.zero);
    expect(dialled, ['+919800000011']);
    expect(picked, isEmpty);

    // The next call starts clean.
    p.onCallEvent(const CallEvent.detected(e164: '+919812345678', direction: CallDirection.incoming, tsMs: 7));
    p.onCallEvent(const CallEvent.offHook(tsMs: 8));
    await p.request();
    expect(p.pending, const PickTrusted());
  });

  group('the overlay button', () {
    Future<void> phone(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
    }

    test('label: the saved name, or a number you already trust', () {
      expect(callBackTrustedLabel(_view(TrustLevel.beCareful, name: 'Ramesh')), 'Call Ramesh on the saved number');
      expect(callBackTrustedLabel(_view(TrustLevel.beCareful)), 'Call back on a number you already trust');
      expect(callBackTrustedLabel(_view(TrustLevel.beCareful, name: '  ')), 'Call back on a number you already trust');
    });

    test('shows on payment-change warnings only, never on Looks real or in a replay', () {
      expect(showsCallBackTrusted(_view(TrustLevel.beCareful)), isTrue);
      expect(showsCallBackTrusted(_view(TrustLevel.likelyScam)), isTrue);
      expect(
        showsCallBackTrusted(
          _view(TrustLevel.beCareful, reasons: const [TrustReason(code: 'overpayment_refund', text: 'x')]),
        ),
        isTrue,
      );
      expect(showsCallBackTrusted(_view(TrustLevel.looksReal)), isFalse);
      expect(showsCallBackTrusted(_view(TrustLevel.likelyScam, replay: true)), isFalse);
      expect(
        showsCallBackTrusted(
          _view(TrustLevel.likelyScam, reasons: const [TrustReason(code: 'credential_request', text: 'x')]),
        ),
        isFalse,
      );
    });

    testWidgets('a Saved contact\'s card: "Call Ramesh on the saved number" is the main action', (tester) async {
      await phone(tester);
      var taps = 0;
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: _view(TrustLevel.likelyScam, name: 'Ramesh'),
            haptics: false,
            onCallBackTrusted: () => taps++,
          ),
        ),
      );
      final button = find.byKey(const Key('callBackTrusted'));
      expect(button, findsOneWidget);
      expect(find.text('Call Ramesh on the saved number'), findsOneWidget);
      expect(find.textContaining('dialer opens with their saved number'), findsOneWidget);
      await tester.ensureVisible(button);
      await tester.tap(button);
      expect(taps, 1);
      expectNoFakeWord(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('anyone else: "Call back on a number you already trust"', (tester) async {
      await phone(tester);
      await tester.pumpWidget(
        themed(OverlayCard(view: _view(TrustLevel.beCareful), haptics: false, onCallBackTrusted: () {})),
      );
      expect(find.text('Call back on a number you already trust'), findsOneWidget);
      expect(find.textContaining('your contacts open'), findsOneWidget);
      expectNoFakeWord(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('voice-only Private call keeps call-back and hides "Check what they\'re saying"', (tester) async {
      await phone(tester);
      final sent = <Map<Object?, Object?>>[];
      final port = ReceivePort()..listen((dynamic m) {
        if (m is Map) sent.add(m);
      });
      IsolateNameServer.removePortNameMapping(guardPortName);
      IsolateNameServer.registerPortWithName(port.sendPort, guardPortName);
      addTearDown(() {
        IsolateNameServer.removePortNameMapping(guardPortName);
        port.close();
      });
      final controller = OverlayController.start(accessibility: true);
      addTearDown(controller.dispose);
      const voiceWarn = TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReason(code: 'saved_contact_voice', text: 'This may not be their real voice.')],
      );
      const view = LiveCallView(trust: voiceWarn, otherPartyName: 'Raju', speakerOn: true);

      // Voice-only Private contact: call-back shows and fires, Check what they're saying is hidden.
      await tester.pumpWidget(
        themed(
          Builder(
            builder: (context) => defaultOverlayBuilder(
              context,
              const OverlayFrame(view: view, token: 'priv', expanded: true, voiceOnly: true),
              controller,
            ),
          ),
        ),
      );
      expect(find.text("Check what they're saying"), findsNothing);
      final button = find.byKey(const Key('callBackTrusted'));
      expect(button, findsOneWidget);
      expect(find.text('Call Raju on the saved number'), findsOneWidget);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(sent.any((m) => m['action'] == OverlayActions.callBackTrusted && m['token'] == 'priv'), isTrue);

      // Non-Private Saved contact with the same view: both buttons show and work.
      sent.clear();
      await tester.pumpWidget(
        themed(
          Builder(
            builder: (context) => defaultOverlayBuilder(
              context,
              const OverlayFrame(view: view, token: 'saved', expanded: true),
              controller,
            ),
          ),
        ),
      );
      final checkWords = find.text("Check what they're saying");
      expect(checkWords, findsOneWidget);
      expect(find.byKey(const Key('callBackTrusted')), findsOneWidget);
      await tester.ensureVisible(checkWords);
      await tester.tap(checkWords);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(sent.any((m) => m['action'] == OverlayActions.checkWhatTheyAreSaying && m['token'] == 'saved'), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('the picker screen', () {
    test('the Guard\'s route is accepted as a deep link', () {
      expect(DeepLinks.route('/call-back'), '/call-back');
      expect(callBackPickRoute, '/call-back');
    });

    testWidgets('opens the picker at once, then the dialer with the picked number', (tester) async {
      final dialled = <String>[];
      final router = GoRouter(
        initialLocation: '/call-back',
        routes: [
          GoRoute(
            path: '/call-back',
            builder: (_, _) => CallBackScreen(pick: () async => '+919811112222', dial: (n) async => dialled.add(n)),
          ),
          GoRoute(path: '/calls', builder: (_, _) => const Text('calls')),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      expect(dialled, ['+919811112222']);
      expect(find.text('calls'), findsOneWidget);
    });

    testWidgets('cancelled: nothing is dialled and the screen stays', (tester) async {
      final dialled = <String>[];
      await tester.pumpWidget(
        MaterialApp(home: CallBackScreen(pick: () async => null, dial: (n) async => dialled.add(n))),
      );
      await tester.pumpAndSettle();
      expect(dialled, isEmpty);
      expect(find.text('Pick from contacts'), findsOneWidget);
      expect(find.textContaining('contact.'), findsNothing, reason: 'the User cancelled: nothing to explain');
      expectNoFakeWord(tester);
    });

    group('says why when there is nothing to dial:', () {
      testWidgets('Contacts is not allowed', (tester) async {
        const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          permissions,
          (_) async => {Permission.contacts.value: PermissionStatus.denied.index},
        );
        addTearDown(() => messenger.setMockMethodCallHandler(permissions, null));
        await tester.pumpWidget(const MaterialApp(home: CallBackScreen()));
        await tester.pumpAndSettle();
        expect(find.textContaining('CallSathi needs Contacts to read the number you pick.'), findsOneWidget);
        expectNoFakeWord(tester);
      });

      testWidgets('the contact has no number', (tester) async {
        const reason = 'That contact has no phone number. Pick another one.';
        await tester.pumpWidget(
          MaterialApp(home: CallBackScreen(pick: () async => throw const NoNumberPicked(reason))),
        );
        await tester.pumpAndSettle();
        expect(find.text(reason), findsOneWidget);
      });

      testWidgets('the picker fails', (tester) async {
        await tester.pumpWidget(MaterialApp(home: CallBackScreen(pick: () async => throw StateError('no picker'))));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't read that contact. Try again."), findsOneWidget);
      });
    });
  });
}
