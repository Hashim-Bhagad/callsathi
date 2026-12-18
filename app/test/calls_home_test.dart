import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/models.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/needs_you.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show TriageItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

FakePlatformApi _allowed({bool accessibility = false}) => FakePlatformApi()
  ..statuses[PermissionItem.microphone] = PermissionStatusView.granted
  ..statuses[PermissionItem.callScreening] = PermissionStatusView.granted
  ..statuses[PermissionItem.overlay] = PermissionStatusView.granted
  ..statuses[PermissionItem.accessibility] =
      accessibility ? PermissionStatusView.granted : PermissionStatusView.denied;

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

void main() {
  group('the status strip', () {
    testWidgets('with no call audio it never says voices are checked', (tester) async {
      // Everything allowed, protection running, but the User chose "no call audio" (the default).
      await pumpApp(tester, platform: _allowed(accessibility: true));
      expect(find.text("Showing who's calling"), findsOneWidget);
      expect(find.textContaining('Voice check off'), findsOneWidget);
      expect(find.text('Protecting your calls'), findsNothing);
      expect(find.textContaining('Voice and Trust checks'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Turn on'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('a missing permission is named, and voice check still says off', (tester) async {
      final api = _allowed()..statuses[PermissionItem.overlay] = PermissionStatusView.denied;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection is on'), findsOneWidget);
      expect(
        find.text('Allow "Display over other apps" to see the Trust check during calls. Voice check off.'),
        findsOneWidget,
      );
      expect(find.text('Protecting your calls'), findsNothing);

      // Fix opens the permissions; allowing it there updates the strip.
      await tester.tap(find.byKey(const Key('protectionFix')));
      await tester.pumpAndSettle();
      expect(find.text('Permissions'), findsWidgets);
      api.statuses[PermissionItem.overlay] = PermissionStatusView.granted;
      await tester.tapAt(const Offset(20, 20)); // Close the sheet.
      await tester.pumpAndSettle();
      expect(find.text("Showing who's calling"), findsOneWidget);
    });

    testWidgets('with call audio on and everything allowed, it says calls are protected', (tester) async {
      final (prefs, _) = await pumpApp(tester, platform: _allowed(accessibility: true));
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Protecting your calls'), findsOneWidget);
      expect(find.text('Voice and Trust checks run on every call.'), findsOneWidget);
      expect(find.byKey(const Key('protectionFix')), findsNothing);
    });

    testWidgets('call audio on without Accessibility: protection names it, not "Protecting"', (tester) async {
      final (prefs, _) = await pumpApp(tester, platform: _allowed());
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Call protection is on'), findsOneWidget);
      expect(find.text('Allow Accessibility to see the Trust check during calls.'), findsOneWidget);
    });

    testWidgets('stopped without the Microphone, and off when the User turned it off', (tester) async {
      final api = FakePlatformApi()..canStart = false;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection stopped'), findsOneWidget);
      expect(find.text('The Microphone is not allowed.'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Fix'), findsOneWidget);

      final off = FakePlatformApi()..wanted = false;
      await pumpApp(tester, platform: off);
      expect(find.text('Call protection is off'), findsOneWidget);
      expect(find.text('Calls are not checked.'), findsOneWidget);
    });
  });

  group('Needs you', () {
    testWidgets('one card; a Person due a Promise and to call back is shown once', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      final db = c.read(sampleDatabaseProvider).db;
      final sunita = c.read(memoryRepoProvider).calls().firstWhere((x) => x.person.name == 'Sunita').person.id;
      // Her delivery is due now: she is both a call back and a Promise due.
      db.execute("UPDATE promise SET due_at = ? WHERE person_id = ? AND owed_by = 'user'", [
        DateTime.now().millisecondsSinceEpoch,
        sunita,
      ]);
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();

      final card = find.byKey(const Key('needsYou'));
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Probably: Sunita, customer')), findsOneWidget);
      expect(find.byKey(Key('triage-$sunita')), findsOneWidget);
      // The old separate cards are gone.
      expect(find.text('CALL BACK FIRST'), findsNothing);
      expect(find.text('CALLER BRIEF'), findsNothing);
      // New inquiries stay one tap away.
      expect(find.descendant(of: card, matching: find.byKey(const Key('newInquiries'))), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('needsYouItems: most urgent first, one row per Person, People above it left out', (tester) async {
      await pumpApp(tester);
      final repo = _container(tester).read(memoryRepoProvider);
      final scam = repo.calls(filter: CallFilter.risky).firstWhere((x) => x.trustLevel == TrustLevel.likelyScam);
      final other = repo.calls().firstWhere((x) => x.person.id != scam.person.id).person.id;
      TriageItem missed(int personId) => TriageItem(
        personId: personId,
        label: 'x',
        displayName: null,
        role: null,
        e164: '+919800000009',
        missedCount: 1,
        lastMissedAt: 0,
        openPromiseCount: 0,
        trustLevel: TrustLevel.looksReal,
        score: 1,
        reason: 'called once',
      );
      PromiseRow owe(int id, int personId) => PromiseRow(
        id: id,
        callId: 1,
        personId: personId,
        personName: 'x',
        owedBy: OwedBy.user,
        what: 'Deliver tiles',
        amountPaise: null,
        dueAt: 0,
        duePhrase: null,
        status: 'open',
        confidence: 0.9,
        needsReview: false,
        userConfirmed: false,
        turnIdx: null,
        tStartMs: null,
        callStartedAt: 0,
        taskState: 'draft',
        isSample: true,
      );
      final items = needsYouItems(
        pickCount: 0,
        failedCount: 0,
        riskyWeek: 2,
        scamsToday: [scam],
        callBack: [missed(scam.person.id), missed(other)],
        due: [owe(1, scam.person.id), owe(2, other), owe(3, 999)],
        newInquiries: 1,
      );
      expect([for (final i in items) (i.kind, i.personId)], [
        (NeedKind.likelyScam, scam.person.id),
        (NeedKind.callBack, other),
        (NeedKind.promiseDue, 999),
        (NeedKind.inquiries, null),
      ]);

      // The Person in the Caller brief above is not repeated below it.
      final below = needsYouItems(
        pickCount: 0,
        failedCount: 0,
        riskyWeek: 0,
        callBack: [missed(other)],
        exclude: {other},
      );
      expect(below, isEmpty);
    });

    test('duePromises: only firm Tasks due by tonight, soonest first', () {
      final now = DateTime(2026, 12, 18, 10);
      PromiseRow p(int id, int? due, {OwedBy by = OwedBy.user, double conf = 0.9}) => PromiseRow(
        id: id,
        callId: 1,
        personId: id,
        personName: 'x',
        owedBy: by,
        what: 'w',
        amountPaise: null,
        dueAt: due,
        duePhrase: null,
        status: 'open',
        confidence: conf,
        needsReview: false,
        userConfirmed: false,
        turnIdx: null,
        tStartMs: null,
        callStartedAt: 0,
        taskState: 'draft',
        isSample: false,
      );
      final tonight = DateTime(2026, 12, 18, 21).millisecondsSinceEpoch;
      final yesterday = DateTime(2026, 12, 17, 9).millisecondsSinceEpoch;
      final tomorrow = DateTime(2026, 12, 19, 9).millisecondsSinceEpoch;
      final due = duePromises([
        p(1, tonight),
        p(2, yesterday),
        p(3, tomorrow),
        p(4, null),
        p(5, tonight, by: OwedBy.other),
        p(6, tonight, conf: 0.3), // Possible
      ], now: now);
      expect([for (final x in due) x.id], [2, 1]);
    });
  });
}
