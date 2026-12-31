import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/overlay/overlay_bus.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// In-call assist on the overlay: one automatic Quick answer slot, the
/// "Look this up?" research prompt and the verified changed quote.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const real = TrustState(level: TrustLevel.looksReal);
  final day = DateTime.now().subtract(const Duration(days: 7));
  final answer = LiveAssist(
    token: 't1',
    sequence: 2,
    kind: LiveAssistKind.answer,
    answer: AssistAnswer(
      source: AssistSource.quote,
      text: '₹62 per sq ft',
      detail: 'Ramesh quotes ₹62 per sq ft for vitrified tiles.',
      sourceAtMs: day.millisecondsSinceEpoch,
      callId: 7,
      atMs: 4000,
    ),
  );
  const suggestion = ResearchSuggestion(
    id: 'r1',
    sequence: 1,
    callToken: 't1',
    kind: ResearchKind.price,
    detectedAtMs: 0,
    item: 'TMT',
    location: 'Pune',
  );
  const research = LiveAssist(token: 't1', sequence: 3, kind: LiveAssistKind.research, research: suggestion);
  final quote = LastQuote(callId: 7, calledAtMs: day.millisecondsSinceEpoch, atMs: 0, amountPaise: 6000, unit: 'kg');

  group('bus', () {
    const overlayChannel = MethodChannel('x-slayer/overlay');
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        overlayChannel,
        (_) async => true,
      );
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, null);
    });

    // One controller per engine: the plugin's overlayListener allows one listener.
    test('applies assists for the call on screen only, newest first, and resets per call', () async {
      final c = OverlayController.start();
      addTearDown(c.dispose);
      final SendPort port = IsolateNameServer.lookupPortByName(overlayPortName)!;
      Future<void> send(Map<String, Object?> m) async {
        port.send(m);
        await pumpEventQueue();
      }

      Map<String, Object?> view(String token) => {
        OverlayMsg.type: OverlayMsg.view,
        'view': const LiveCallView(trust: real).toJson(),
        'token': token,
      };
      Map<String, Object?> assist(LiveAssist a) => {
        OverlayMsg.type: OverlayMsg.assist,
        'token': a.token,
        'assist': a.toJson(),
      };

      await send(view('t1'));
      await send(assist(answer));
      expect(c.frame.value.assist?.answer?.text, '₹62 per sq ft');
      await send(assist(LiveAssist(token: 't1', sequence: 1, kind: LiveAssistKind.clear)));
      expect(c.frame.value.assist, isNotNull, reason: 'a late clear is older than the answer');
      await send(assist(LiveAssist(token: 'other', sequence: 9, kind: LiveAssistKind.clear)));
      expect(c.frame.value.assist, isNotNull, reason: 'another call');
      await send(assist(LiveAssist(token: 't1', sequence: 4, kind: LiveAssistKind.quote, changedQuote: quote)));
      expect(c.frame.value.changedQuote, quote);
      await send(view('t1'));
      expect((c.frame.value.assist, c.frame.value.changedQuote), isNot((null, null)), reason: 'kept across frames');
      await send(assist(LiveAssist(token: 't1', sequence: 5, kind: LiveAssistKind.clear)));
      expect(c.frame.value.assist, isNull);
      expect(c.frame.value.changedQuote, quote, reason: 'the slot clear leaves the price flag');
      await send(assist(LiveAssist(token: 't1', sequence: 6, kind: LiveAssistKind.quote)));
      expect(c.frame.value.changedQuote, isNull);

      await send(assist(LiveAssist(token: 't1', sequence: 7, kind: LiveAssistKind.research, research: suggestion)));
      c.dismissAssist();
      expect(c.frame.value.assist, isNull, reason: 'the User hid it');

      // The open card shows what the collapsed overlay just showed, not a
      // Quick answer from before; while the User reads that, it stays.
      Future<void> quick(QuickAnswerState state) => send({
        OverlayMsg.type: OverlayMsg.quickAnswer,
        'token': 't1',
        'answer': QuickAnswerView(state).toJson(),
      });
      await quick(QuickAnswerState.notFound);
      await c.setExpanded(true);
      expect(c.frame.value.quickAnswer, isNotNull, reason: 'nothing newer to show');
      await send(assist(LiveAssist(token: 't1', sequence: 8, kind: LiveAssistKind.answer, answer: answer.answer)));
      expect(c.frame.value.quickAnswer, isNotNull, reason: 'they are reading it');
      await c.setExpanded(false);
      expect(c.frame.value.caption, isNotNull);
      await c.setExpanded(true);
      expect((c.frame.value.quickAnswer, c.frame.value.assist?.answer?.text), (null, '₹62 per sq ft'));
      await c.setExpanded(false);
      await quick(QuickAnswerState.working);
      await c.setExpanded(true);
      expect(c.frame.value.quickAnswer?.state, QuickAnswerState.working, reason: 'its answer is on the way');
      await c.setExpanded(false);

      await send(assist(LiveAssist(token: 't1', sequence: 9, kind: LiveAssistKind.quote, changedQuote: quote)));
      await send(view('t2'));
      expect((c.frame.value.assist, c.frame.value.changedQuote, c.frame.value.assistSequence), (null, null, 0));
      await send({OverlayMsg.type: OverlayMsg.assist, 'token': 't2', 'assist': {'kind': 'answer'}});
      expect(c.frame.value.assist, isNull, reason: 'malformed is dropped');
    });
  });

  group('card', () {
    Future<void> card(
      WidgetTester tester, {
      LiveCallView view = const LiveCallView(trust: real),
      LiveAssist? assist,
      LastQuote? changed,
      QuickAnswerView? quick,
      ValueChanged<AssistAnswer>? onSource,
      ValueChanged<ResearchSuggestion>? onResearch,
      VoidCallback? onDismiss,
    }) => tester.pumpWidget(
      themed(
        OverlayCard(
          view: view,
          haptics: false,
          assist: assist,
          changedQuote: changed,
          quickAnswer: quick,
          onQuickAnswer: quick == null ? null : () {},
          onAssistSource: onSource,
          onResearch: onResearch,
          onAssistDismiss: onDismiss,
        ),
      ),
    );

    testWidgets('an answer: two lines and its dated, tappable source', (tester) async {
      await usePhone(tester);
      final opened = <AssistAnswer>[];
      var hidden = 0;
      await card(tester, assist: answer, onSource: opened.add, onDismiss: () => hidden++);
      expect(find.text('POSSIBLE QUESTION'), findsOneWidget);
      expect(find.text('₹62 per sq ft'), findsOneWidget);
      expect(find.text('Ramesh quotes ₹62 per sq ft for vitrified tiles.'), findsOneWidget);
      expect(find.text(answer.answer!.label), findsOneWidget);
      expect(answer.answer!.label, startsWith('Memory · '));
      await tester.tap(find.byKey(const Key('assistSource')));
      expect(opened.single.callId, 7);
      await tester.tap(find.byKey(const Key('assistDismiss')));
      expect(hidden, 1);
      expectNoFakeWord(tester);
      expect(find.textContaining('—'), findsNothing);
    });

    testWidgets('a replay is labelled and does not open the real Memory', (tester) async {
      await usePhone(tester);
      final replay = LiveAssist(token: 't1', sequence: 2, kind: LiveAssistKind.answer, answer: answer.answer, replay: true);
      await card(tester, view: const LiveCallView(trust: real, replay: true), assist: replay, onSource: (_) {});
      expect(find.text('Replay · ${answer.answer!.label}'), findsOneWidget);
      expect(find.byKey(const Key('assistSource')), findsNothing);
    });

    testWidgets('never beside a warning, and a tapped Quick answer wins', (tester) async {
      await usePhone(tester);
      for (final level in [TrustLevel.beCareful, TrustLevel.likelyScam]) {
        await card(tester, view: LiveCallView(trust: TrustState(level: level)), assist: answer);
        expect(find.text('POSSIBLE QUESTION'), findsNothing);
      }
      await card(
        tester,
        view: const LiveCallView(trust: real, streaming: true),
        assist: answer,
        quick: const QuickAnswerView(QuickAnswerState.working),
      );
      expect(find.text('POSSIBLE QUESTION'), findsNothing);
      expect(find.text('QUICK ANSWER'), findsOneWidget);
    });

    testWidgets('the answer takes the Pitch highlight’s place until it goes', (tester) async {
      await usePhone(tester);
      const pitch = LiveCallView(trust: real, pitchSectionId: 3, pitchHeading: 'Delivery', pitchBody: 'Free delivery over 50 boxes');
      await card(tester, view: pitch, assist: answer);
      expect(find.text('FROM YOUR PITCH'), findsNothing);
      await card(tester, view: pitch);
      expect(find.text('FROM YOUR PITCH'), findsOneWidget);
    });

    testWidgets('Look this up: the typed fields, what is missing, one tap', (tester) async {
      await usePhone(tester);
      final asked = <ResearchSuggestion>[];
      await card(tester, assist: research, onResearch: asked.add);
      expect(find.text('LOOK THIS UP?'), findsOneWidget);
      expect(find.text('TMT rate · Pune'), findsOneWidget);
      expect(find.text('Needs grade and unit'), findsOneWidget);
      await tester.tap(find.byKey(const Key('assistResearch')));
      expect(asked.single.id, 'r1');
      expectNoFakeWord(tester);
    });

    testWidgets('a verified change says so; otherwise the dated prior quote alone', (tester) async {
      await usePhone(tester);
      await card(tester, view: LiveCallView(trust: real, lastQuote: quote), changed: quote);
      expect(find.text('RATE CHANGED'), findsOneWidget);
      await card(tester, view: LiveCallView(trust: real, lastQuote: quote));
      expect(find.text('LAST TIME'), findsOneWidget);
      expect(find.text('RATE CHANGED'), findsNothing);
    });
  });
}
