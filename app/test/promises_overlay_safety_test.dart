import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys, seedSampleMemory;
import 'package:callsathi/features/promises/promise_tile.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

MemoryRepo _repo(ProviderContainer c) => c.read(memoryRepoProvider);

int _callId(ProviderContainer c, String key) =>
    _repo(c).memory.db.select('SELECT id FROM call WHERE source_key = ?', [key]).single['id'] as int;

int _promiseId(ProviderContainer c, String what) =>
    _repo(c).memory.db.select('SELECT id FROM promise WHERE what = ?', [what]).single['id'] as int;

Map<String, Object?> _state(MemoryRepo repo, int promiseId) {
  final p = repo.memory.db.select('SELECT status, user_confirmed, needs_review FROM promise WHERE id = ?', [promiseId]);
  final t = repo.memory.db.select('SELECT state, target FROM task WHERE promise_id = ?', [promiseId]);
  return {...p.single, 'task': t.isEmpty ? null : '${t.single['state']}/${t.single['target']}'};
}

Future<void> _openPromises(WidgetTester tester) async {
  await openList(tester, 'Promises');
}

Finder _tileOf(String what) => find.ancestor(of: find.text(what), matching: find.byType(PromiseTile));

void main() {
  group('Promise actions', () {
    testWidgets('a draft Task has a direct Mark done, and Undo brings it back as a draft', (tester) async {
      await pumpApp(tester);
      await _openPromises(tester);
      final c = _container(tester);
      const what = 'Send ₹5,000 advance to Ramesh';
      final tile = _tileOf(what);
      final id = tester.widget<PromiseTile>(tile).promise.id;
      expect(_state(_repo(c), id)['task'], 'draft/local');
      // No "Confirm" anywhere: each button says what it does.
      expect(find.widgetWithText(OutlinedButton, 'Confirm'), findsNothing);
      expect(find.descendant(of: tile, matching: find.widgetWithText(ActionChip, 'Add to calendar')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('done-$id')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing, reason: 'Mark done stays in the app: no re-check');
      expect(find.text('Marked done.'), findsOneWidget);
      expect(_state(_repo(c), id), containsPair('status', 'done'));
      expect(_state(_repo(c), id)['task'], 'done/local');

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id), containsPair('status', 'open'));
      expect(_state(_repo(c), id)['task'], 'draft/local');
      expect(find.text(what), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.widgetWithText(ActionChip, 'Add to calendar')), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('Undo after Mark done on a confirmed Task does not offer Add to calendar again', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      final id = _promiseId(c, 'Send ₹5,000 advance to Ramesh');
      _repo(c).confirmTask(id, toCalendar: true);
      c.read(memoryActionsProvider).refresh();
      await _openPromises(tester);
      expect(find.byKey(ValueKey('addToCalendar-$id')), findsNothing);

      await tester.tap(find.byKey(ValueKey('done-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id)['task'], 'confirmed/calendar');
      expect(find.byKey(ValueKey('addToCalendar-$id')), findsNothing);
    });

    testWidgets('Keep on a Possible Promise the User owes then offers Add to calendar', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      final db = _repo(c).memory.db;
      final id = _promiseId(c, 'Send ₹5,000 advance to Ramesh');
      db.execute('UPDATE promise SET confidence = 0.4, user_confirmed = 0 WHERE id = ?', [id]);
      db.execute('DELETE FROM task WHERE promise_id = ?', [id]);
      c.read(memoryActionsProvider).refresh();
      c.read(routerProvider).push(Routes.call(_callId(c, SampleKeys.ramesh)));
      await tester.pumpAndSettle();
      final possible = find.textContaining('Possible Promises (2)');
      await dragUntilFound(tester, possible, find.byType(Scrollable).first);
      await tester.ensureVisible(possible);
      await tester.pumpAndSettle();
      await tester.tap(possible);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(ValueKey('keep-$id')));
      await tester.tap(find.byKey(ValueKey('keep-$id')));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id)['task'], 'draft/local');
      expect(find.byKey(ValueKey('addToCalendar-$id'), skipOffstage: false), findsOneWidget);
    });

    testWidgets('Add to calendar keeps the re-check: Cancel changes nothing', (tester) async {
      final (_, api) = await pumpApp(tester);
      await _openPromises(tester);
      final c = _container(tester);
      const what = 'Send ₹5,000 advance to Ramesh';
      final id = tester.widget<PromiseTile>(_tileOf(what)).promise.id;
      final before = _state(_repo(c), id);

      await tester.tap(find.byKey(ValueKey('addToCalendar-$id')));
      await tester.pumpAndSettle();
      expect(find.text('Add to your calendar?'), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text(what)), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id), before);
      expect(api.calendarDrafts, isEmpty);

      await tester.tap(find.byKey(ValueKey('addToCalendar-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
      await tester.pumpAndSettle();
      expect(api.calendarDrafts.map((d) => d.title), [what]);
      expect(_state(_repo(c), id)['task'], 'confirmed/calendar');
    });

    testWidgets('an undated Task is added to Tasks in one tap, and Undo puts it back', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      const what = 'Send ₹5,000 advance to Ramesh';
      final db = _repo(c).memory.db;
      db.execute('UPDATE promise SET due_at = NULL, due_phrase = NULL WHERE what = ?', [what]);
      db.execute('UPDATE task SET due_at = NULL WHERE promise_id = (SELECT id FROM promise WHERE what = ?)', [what]);
      c.read(memoryActionsProvider).refresh();
      await _openPromises(tester);
      final id = tester.widget<PromiseTile>(_tileOf(what)).promise.id;
      final before = _state(_repo(c), id);

      await tester.ensureVisible(find.byKey(ValueKey('addToTasks-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('addToTasks-$id')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing, reason: 'nothing leaves the phone, so no re-check');
      expect(find.text('Added to your Tasks.'), findsOneWidget);
      expect(_state(_repo(c), id)['task'], 'confirmed/local');
      expect(find.byKey(ValueKey('addToTasks-$id')), findsNothing);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id), before);
      expect(find.byKey(ValueKey('addToTasks-$id')), findsOneWidget);
    });

    testWidgets('a Possible Promise offers Keep and Not agreed; Undo restores it exactly', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      c.read(memoryActionsProvider).refresh();
      c.read(routerProvider).push(Routes.call(_callId(c, SampleKeys.ramesh)));
      await tester.pumpAndSettle();
      final scroll = find.byType(Scrollable).first;
      final possible = find.textContaining('Possible Promises (1)');
      await dragUntilFound(tester, possible, scroll);
      await tester.ensureVisible(possible);
      await tester.pumpAndSettle();
      await tester.tap(possible);
      await tester.pumpAndSettle();

      const what = 'Send the remaining cement';
      final id = tester.widget<PromiseTile>(_tileOf(what)).promise.id;
      final before = _state(_repo(c), id);
      expect(find.byKey(ValueKey('done-$id')), findsNothing, reason: 'nothing to tick off before it is agreed');

      await tester.ensureVisible(find.byKey(ValueKey('notAgreed-$id')));
      await tester.tap(find.byKey(ValueKey('notAgreed-$id')));
      await tester.pumpAndSettle();
      expect(find.text('Removed. It was not agreed.'), findsOneWidget);
      expect(_state(_repo(c), id), containsPair('status', 'cancelled'));

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(_state(_repo(c), id), before, reason: 'still Possible, not quietly confirmed');
    });

    test('Undo after Keep on a Task the User owes removes the Task it made', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      seedSampleMemory(db);
      final repo = MemoryRepo(db);
      final mine = db.db.select(
        "SELECT id FROM promise WHERE owed_by = 'user' AND status = 'open' ORDER BY id LIMIT 1",
      ).single['id'] as int;
      db.db.execute('UPDATE promise SET confidence = 0.4, user_confirmed = 0 WHERE id = ?', [mine]);
      db.db.execute('DELETE FROM task WHERE promise_id = ?', [mine]);
      final before = _state(repo, mine);
      final undo = repo.promiseUndo(mine)!;
      repo.confirmPromise(mine);
      expect(_state(repo, mine)['task'], 'draft/local');
      repo.undoPromise(undo);
      expect(_state(repo, mine), before);
    });
  });

  group('OTP shield', () {
    testWidgets('Dismiss and Back do nothing for the first 1.2 s', (tester) async {
      var count = 0;
      await tester.pumpWidget(MaterialApp(home: OtpShield(onDismiss: () => count++, haptics: false)));
      await tester.pump(); // the fill's first tick: the 1.2 s count from here
      final button = find.byKey(const Key('otpShieldDismiss'));
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
      expect(find.byKey(const Key('otpShieldArming')), findsOneWidget);
      await tester.tap(button, warnIfMissed: false);
      await tester.tap(button, warnIfMissed: false); // a double tap is no way round it
      await tester.binding.handlePopRoute();
      await tester.pump(OtpShield.armAfter - const Duration(milliseconds: 50));
      await tester.tap(button, warnIfMissed: false);
      expect(count, 0);

      // Armed one frame after the full 1.2 s.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(const Key('otpShieldArming')), findsNothing);
      await tester.tap(button);
      expect(count, 1);
    });

    testWidgets('with TalkBack on it is ready at once', (tester) async {
      var count = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(accessibleNavigation: true),
            child: OtpShield(onDismiss: () => count++, haptics: false),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('otpShieldDismiss')));
      expect(count, 1);
    });

    testWidgets('removing animations keeps the full dismissal delay', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      var count = 0;
      await tester.pumpWidget(MaterialApp(home: OtpShield(onDismiss: () => count++, haptics: false)));
      await tester.pump();
      final button = find.byKey(const Key('otpShieldDismiss'));

      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
      await tester.binding.handlePopRoute();
      expect(count, 0);

      await tester.pump(OtpShield.armAfter - const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(button);
      expect(count, 1);
    });
  });

  group('Overlay escalation', () {
    LiveCallView at(TrustLevel level) => LiveCallView(
      trust: TrustState(
        level: level,
        reasons: [if (level == TrustLevel.likelyScam) const TrustReason(code: 'otp_request', text: 'They asked for an OTP')],
      ),
    );

    Future<void> phone(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.7;
      addTearDown(tester.view.reset);
    }

    double scaleOf(WidgetTester tester) =>
        tester.widget<Transform>(find.byKey(const Key('verdictStamp'))).transform.getMaxScaleOnAxis();

    testWidgets('the verdict stamps in once, then rests', (tester) async {
      await phone(tester);
      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.likelyScam), haptics: false, stampVerdict: true)));
      expect(scaleOf(tester), greaterThan(1.0));
      await tester.pump(const Duration(milliseconds: 260));
      expect(scaleOf(tester), 1.0);
      // A later frame without the flag does not replay it.
      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.likelyScam), haptics: false)));
      await tester.pump();
      expect(scaleOf(tester), 1.0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Likely scam adds no vibration of its own; Be careful buzzes once', (tester) async {
      await phone(tester);
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.checking))));
      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.beCareful))));
      expect(haptics, ['HapticFeedbackType.mediumImpact']);
      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.likelyScam))));
      expect(haptics, hasLength(1), reason: "the Guard's buzz is the one vibration for Likely scam");
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the call-back step reads as advice, not a button', (tester) async {
      await phone(tester);
      await tester.pumpWidget(themed(OverlayCard(view: at(TrustLevel.likelyScam), haptics: false)));
      final step = find.textContaining('call back on the official number');
      expect(step, findsOneWidget);
      expect(find.ancestor(of: step, matching: find.byType(InkWell)), findsNothing);
      expect(find.ancestor(of: step, matching: find.byType(ButtonStyleButton)), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Scam call safety', () {
    testWidgets('a Likely scam call does not offer Save contact; an ordinary Unsaved caller does', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      c.read(routerProvider).push(Routes.call(_callId(c, SampleKeys.scam)));
      await tester.pumpAndSettle();
      expect(find.text('Save contact'), findsNothing);
      expect(find.textContaining('call back on the official number'), findsOneWidget);

      c.read(routerProvider).pop();
      await tester.pumpAndSettle();
      c.read(routerProvider).push(Routes.call(_callId(c, SampleKeys.inquiry)));
      await tester.pumpAndSettle();
      expect(find.text('Save contact'), findsOneWidget);
    });
  });
}
