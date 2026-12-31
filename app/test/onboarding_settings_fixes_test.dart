// The UI review's onboarding, Settings, permissions, Private people and
// app-start findings (C1, C2, H1, H2, H4, H7, H9, M1, M6, M7, M8, M11, M12),
// plus the after-call review's app-side H2 and H11.

import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/calls_screen.dart' show overlayAvailableProvider;
import 'package:callsathi/features/home/home_screen.dart' show HomeScreen;
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart' show privateGateProvider;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show AfterCallPipeline, MemoryStore, PrivateGate;
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// Protection starts only with the Microphone, as on a phone.
class _MicApi extends FakePlatformApi {
  @override
  Future<bool> startProtection() async =>
      statuses[PermissionItem.microphone] == PermissionStatusView.granted && await super.startProtection();
}

/// Mehta ji's Saved contact has a second number Memory has never seen.
class _TwoNumberApi extends FakePlatformApi {
  @override
  Future<List<SavedContactInfo>> savedContacts() async => const [
    SavedContactInfo(lookupKey: 'mehta', displayName: 'Mehta ji', numbersE164: ['+919800000002', '+919800000099']),
  ];
}

/// The first status read fails, as if the phone did not answer.
class _FlakyStatusApi extends FakePlatformApi {
  var fail = true;
  @override
  Future<Map<PermissionItem, PermissionStatusView>> permissionStatuses() async {
    if (fail) throw StateError('no answer');
    return super.permissionStatuses();
  }
}

Future<(SharedPreferences, FakePlatformApi)> _pump(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  FakePlatformApi? api,
  MemoryDatabase? db,
}) async {
  await usePhone(tester);
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  final platform = api ?? FakePlatformApi();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(p),
        platformApiProvider.overrideWithValue(platform),
        if (db != null) memoryDatabaseProvider.overrideWithValue(db),
      ],
      child: const CallSathiApp(),
    ),
  );
  await tester.pumpAndSettle();
  return (p, platform);
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

Future<void> _tapFilled(WidgetTester tester, String label) async {
  final f = find.widgetWithText(FilledButton, label);
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
}

Future<void> _tapText(WidgetTester tester, String text) async {
  final f = find.text(text);
  await dragUntilFound(tester, f, find.byType(Scrollable).first);
  await tester.ensureVisible(f.first);
  await tester.pumpAndSettle();
  await tester.tap(f.first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Settings reports when Send SMS access is revoked for an Emergency contact', (tester) async {
    final api = FakePlatformApi()
      ..statuses[PermissionItem.smsSend] = PermissionStatusView.granted;
    await _pump(
      tester,
      api: api,
      prefs: {
        ProfileKeys.onboarded: true,
        ProfileKeys.emergencyName: 'Raju',
        ProfileKeys.emergencyE164: '+919800000002',
      },
    );
    await _openSettings(tester);
    await dragUntilFound(tester, find.byKey(const Key('emergencyContactTile')), find.byType(Scrollable).first);
    expect(find.text('Raju gets an SMS only on Likely scam'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    api.statuses[PermissionItem.smsSend] = PermissionStatusView.denied;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Raju gets an SMS only on Likely scam'), findsNothing);
    expect(find.text("Raju can't get an SMS yet. Allow Send SMS in Permissions."), findsOneWidget);
  });

  group('C1 onboarding step 7 has a way forward when protection does not start', () {
    testWidgets('without the Microphone: Allow Microphone starts it and finishes onboarding', (tester) async {
      final (prefs, api) = await _pump(tester, prefs: {ProfileKeys.onboardingStep: 6, ProfileKeys.recordingOptIn: true}, api: _MicApi());
      expect(find.text('Voice check'), findsOneWidget, reason: 'M6: reopens on the step it was on');
      await _tapFilled(tester, 'Start call protection');
      expect(find.byKey(const Key('protectionStartError')), findsOneWidget);
      expect(find.textContaining('Microphone is not allowed'), findsOneWidget);
      expect(find.byKey(const Key('finishWithoutProtection')), findsOneWidget);
      expect(prefs.getBool(ProfileKeys.onboarded), isNull);

      await tester.ensureVisible(find.byKey(const Key('allowMicrophone')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('allowMicrophone')));
      await tester.pumpAndSettle();
      expect(api.running, isTrue);
      expect(prefs.getBool(ProfileKeys.onboarded), isTrue);
      expect(prefs.getInt(ProfileKeys.onboardingStep), isNull, reason: 'the saved step is cleared at the end');
      expect(find.byType(HomeScreen), findsOneWidget);
    });

    testWidgets('Finish without call protection ends onboarding, says so, and keeps it off', (tester) async {
      final (prefs, api) = await _pump(tester, prefs: {ProfileKeys.onboardingStep: 6, ProfileKeys.recordingOptIn: true}, api: _MicApi());
      await _tapFilled(tester, 'Start call protection');
      await tester.tap(find.byKey(const Key('finishWithoutProtection')));
      await tester.pumpAndSettle();
      expect(prefs.getBool(ProfileKeys.onboarded), isTrue);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byKey(const Key('protectionOffNotice')), findsOneWidget);
      expect(api.wanted, isFalse);
      // Allowing the Microphone later does not start it behind the User's back.
      api.statuses[PermissionItem.microphone] = PermissionStatusView.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.running, isFalse);
    });
  });

  group('C2 the Private people picker never saves a list it did not show', () {
    testWidgets('Settings: Save is off while Contacts is not allowed; the saved choice stays', (tester) async {
      final (prefs, _) = await _pump(
        tester,
        prefs: {
          'onboarded': true,
          ProfileKeys.privateKeys: ['mum', 'mehta'],
        },
      );
      await _openSettings(tester);
      await _tapText(tester, 'Private people');
      expect(find.text('Allow Contacts to pick them'), findsOneWidget);
      expect(tester.widget<TextButton>(find.byKey(const Key('privateSave'))).onPressed, isNull);
      expect(prefs.getStringList(ProfileKeys.privateKeys), ['mum', 'mehta']);

      // Allowed: the list shows with the saved ticks, and Save works.
      await tester.tap(find.byKey(const Key('privateAllowContacts')));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mehta ji')).value, isTrue);
      expect(tester.widget<TextButton>(find.byKey(const Key('privateSave'))).onPressed, isNotNull);
    });

    testWidgets('Onboarding: Continue without Contacts saves nothing, so starred stay pre-ticked', (tester) async {
      final (prefs, _) = await _pump(tester, prefs: {ProfileKeys.onboardingStep: 3, ProfileKeys.recordingOptIn: true});
      expect(find.text('Allow Contacts to pick them'), findsOneWidget);
      await _tapFilled(tester, 'Continue');
      expect(find.text('Dialer recordings'), findsOneWidget);
      expect(prefs.containsKey(ProfileKeys.privateKeys), isFalse);

      // Back, allow Contacts: the starred contact is still ticked for them.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('privateAllowContacts')));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mummy')).value, isTrue);
    });
  });

  group('H2 unticking a Private contact takes it out of the Private gate', () {
    test('lookup key and its own numbers go; a number another Private contact has stays', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs), memoryDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      const asha = SavedContactInfo(lookupKey: 'lk:asha', displayName: 'Asha', numbersE164: ['+919811100001', '+919811100002']);
      const bina = SavedContactInfo(lookupKey: 'lk:bina', displayName: 'Bina', numbersE164: ['+919811100002']);
      final profile = c.read(profileProvider.notifier);
      await profile.setPrivateKeys(['lk:asha', 'lk:bina'], contacts: [asha, bina]);
      final gate = await c.read(privateGateProvider.future);
      expect(gate.isPrivate('+919811100001'), isTrue);

      await profile.setPrivateKeys(['lk:bina'], contacts: [bina], known: [asha, bina]);
      expect(gate.isPrivateContact('lk:asha'), isFalse);
      expect(gate.isPrivate('+919811100001'), isFalse, reason: "Asha's own number is no longer ignored");
      expect(gate.isPrivate('+919811100002'), isTrue, reason: 'Bina still has this number');
      expect(gate.isPrivateContact('lk:bina'), isTrue);

      // Contact gone from the phone: the lookup key still goes.
      await profile.setPrivateKeys(const [], known: const []);
      expect(gate.isPrivateContact('lk:bina'), isFalse);
      expect(c.read(profileProvider).privateKeys, isEmpty);
    });
  });

  group('H1 the Call protection switch keeps the choice', () {
    testWidgets('off stays off across resume and a restart', (tester) async {
      final (_, api) = await _pump(tester, prefs: {'onboarded': true});
      expect(api.running, isTrue, reason: 'started on open');
      await _openSettings(tester);
      await tester.tap(find.byKey(const Key('protectionSwitch')));
      await tester.pumpAndSettle();
      expect(api.running, isFalse);
      expect(find.text('Call protection is off. It stays off until you turn it on here.'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.running, isFalse, reason: 'resume must not turn it back on');

      // A cold start with the same choice stored.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, prefs: {'onboarded': true}, api: api);
      expect(api.running, isFalse);
    });

    testWidgets('a failed stop says so, not that it did not start', (tester) async {
      final api = _FailingStopApi();
      await _pump(tester, prefs: {'onboarded': true}, api: api);
      await _openSettings(tester);
      await tester.tap(find.byKey(const Key('protectionSwitch')));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't turn off call protection. Try again."), findsOneWidget);
    });
  });

  group('H4, M15 and after-call H2: Mark as Private on a Person', () {
    testWidgets('a Sample person never reaches the real Private list or the real store', (tester) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      final (prefs, _) = await _pump(tester, prefs: {'onboarded': true}, db: real);
      final c = _container(tester);
      expect(c.read(usingSampleProvider), isTrue);
      final mehta = c.read(peopleProvider).firstWhere((p) => p.contactLookupKey != null);
      c.read(routerProvider).go(Routes.person(mehta.id));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as Private').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Mark as Private'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Sample person removed from the preview'), findsOneWidget);
      expect(prefs.containsKey(ProfileKeys.privateKeys), isFalse);
      expect(real.db.select('SELECT 1 FROM private_contact'), isEmpty);
      expect(real.db.select('SELECT 1 FROM private_number'), isEmpty);
    });

    testWidgets('a real Saved contact: every number of the contact is gated, and the Sample is untouched', (tester) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      final store = MemoryStore(real, gate: PrivateGate.withKey(real, Uint8List(32)));
      const contact = SavedContactInfo(lookupKey: 'mehta', displayName: 'Mehta ji', numbersE164: ['+919800000002']);
      final mehtaId = store.people.ensureForNumber('+919800000002', contact: contact);
      // Someone else in Memory on the contact's second number, still Unsaved there.
      final otherId = store.people.ensureForNumber('+919800000099');
      for (final (id, e164) in [(mehtaId, '+919800000002'), (otherId, '+919800000099')]) {
        real.db.execute("INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (?, ?, ?, 'in', 1)", [
          id,
          'test:$id',
          e164,
        ]);
      }
      final (prefs, _) = await _pump(tester, prefs: {'onboarded': true}, db: real, api: _TwoNumberApi());
      final c = _container(tester);
      final sampleBefore = MemoryStoreCount.people(c.read(sampleDatabaseProvider));
      c.read(routerProvider).go(Routes.person(mehtaId));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as Private').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Mark as Private'));
      await tester.pumpAndSettle();

      final gate = await tester.runAsync(() => c.read(privateGateProvider.future));
      expect(gate!.isPrivate('+919800000099'), isTrue, reason: "the contact's other number is gated too");
      expect(prefs.getStringList(ProfileKeys.privateKeys), ['mehta']);
      expect(real.db.select('SELECT 1 FROM person WHERE id IN (?, ?)', [mehtaId, otherId]), isEmpty);
      // Memory is empty now and the screens show the Sample: it kept everyone.
      expect(MemoryStoreCount.people(c.read(sampleDatabaseProvider)), sampleBefore);
    });

    testWidgets('deleting a Sample person does not erase a real Person id 1 arriving while the dialog is open', (
      tester,
    ) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      await _pump(tester, prefs: {'onboarded': true}, db: real);
      final c = _container(tester);
      expect(c.read(usingSampleProvider), isTrue);
      final samplePerson = c.read(peopleProvider).firstWhere((p) => p.id == 1);
      c.read(routerProvider).go(Routes.person(samplePerson.id));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete this Person'));
      await tester.pumpAndSettle();

      // First real call arrives while the confirm dialog is open: real person also gets id 1.
      real.db.execute(
        "INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Real Contact', 'saved', 1)",
      );
      real.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000011', 1)");
      real.db.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (1, 'real:1', '+919800000011', 'in', 1)",
      );
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(c.read(usingSampleProvider), isFalse);

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT display_name FROM person WHERE id = 1').single['display_name'], 'Real Contact');
      expect(real.db.select('SELECT 1 FROM call WHERE person_id = 1'), hasLength(1));
    });

    testWidgets('editing a Sample person does not overwrite a real Person id 1 arriving while the dialog is open', (
      tester,
    ) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      await _pump(tester, prefs: {'onboarded': true}, db: real);
      final c = _container(tester);
      expect(c.read(usingSampleProvider), isTrue);
      final samplePerson = c.read(peopleProvider).firstWhere((p) => p.id == 1);
      c.read(routerProvider).go(Routes.person(samplePerson.id));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit name or role'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Edited Sample');
      await tester.pump();

      // First real call arrives while the edit dialog is open.
      real.db.execute(
        "INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Real Contact', 'saved', 1)",
      );
      real.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000011', 1)");
      real.db.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (1, 'real:1', '+919800000011', 'in', 1)",
      );
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(c.read(usingSampleProvider), isFalse);

      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT display_name FROM person WHERE id = 1').single['display_name'], 'Real Contact');
    });
  });

  group('H7 the Emergency contact picker asks for Contacts', () {
    testWidgets('denied: Allow Contacts instead of "no contacts", then the list', (tester) async {
      await _pump(tester, prefs: {'onboarded': true});
      await _openSettings(tester);
      await _tapText(tester, 'Emergency contact');
      expect(find.text('Allow Contacts to pick one'), findsOneWidget);
      expect(find.text('No Saved contacts with a number yet'), findsNothing);
      await tester.tap(find.byKey(const Key('emergencyAllowContacts')));
      await tester.pumpAndSettle();
      expect(find.text('Mehta ji'), findsOneWidget);
    });

    testWidgets('allowed in system Settings: reloads on resume', (tester) async {
      final (_, api) = await _pump(tester, prefs: {'onboarded': true});
      await _openSettings(tester);
      await _tapText(tester, 'Emergency contact');
      api.statuses[PermissionItem.contacts] = PermissionStatusView.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Mehta ji'), findsOneWidget);
    });
  });

  group('H9 routes forwarded on a warm start', () {
    test('Ask about this Person keeps its person id; other queries are dropped', () {
      expect(DeepLinks.route('/memory?person=12'), '/memory?person=12');
      expect(DeepLinks.route('/memory'), '/memory');
      expect(DeepLinks.route('/memory?person=abc'), '/memory');
      expect(DeepLinks.route('/memory/people'), isNull);
    });

    test("MainActivity's route call goes on the deep-link stream", () async {
      final next = DeepLinks.stream.first;
      await DeepLinks.handleRouteCall(const MethodCall('route', '/memory?person=7'));
      expect(await next, '/memory?person=7');
    });
  });

  testWidgets('M1 the Calls tab re-reads the overlay permissions on resume', (tester) async {
    await _pump(tester, prefs: {'onboarded': true});
    final c = _container(tester);
    final api = c.read(platformApiProvider) as FakePlatformApi;
    expect(await tester.runAsync(() => c.read(overlayAvailableProvider.future)), isFalse);
    api.statuses[PermissionItem.overlay] = PermissionStatusView.granted;
    api.statuses[PermissionItem.callScreening] = PermissionStatusView.granted;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => c.read(overlayAvailableProvider.future)), isTrue);
  });

  group('M6 onboarding keeps what was entered', () {
    testWidgets('Back keeps the typed name; About you is editable from Settings', (tester) async {
      final (prefs, _) = await _pump(tester, prefs: {ProfileKeys.onboardingStep: 1});
      expect(find.text('About you'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Your name'), 'Asad');
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(prefs.getInt(ProfileKeys.onboardingStep), 0);
      final use = find.byKey(const Key('consentUseAudio'));
      await tester.ensureVisible(use);
      await tester.tap(use);
      await tester.pumpAndSettle();
      expect(find.text('Asad'), findsOneWidget, reason: 'the draft survives Back');
    });

    testWidgets('Settings opens About you and saves it', (tester) async {
      final (prefs, _) = await _pump(tester, prefs: {'onboarded': true, ProfileKeys.name: 'Asad'});
      await _openSettings(tester);
      final aboutYou = find.byKey(const Key('aboutYouTile'));
      await dragUntilFound(tester, aboutYou, find.byType(Scrollable).first);
      await tester.ensureVisible(aboutYou);
      await tester.pumpAndSettle();
      await tester.tap(aboutYou);
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Your business'), 'Tiles shop');
      await _tapFilled(tester, 'Save');
      expect(prefs.getString(ProfileKeys.business), 'Tiles shop');
      expect(find.textContaining('Asad · Tiles shop'), findsOneWidget);
    });
  });

  testWidgets('M7 the permissions list offers Try again when the phone does not answer', (tester) async {
    final api = _FlakyStatusApi();
    await _pump(tester, prefs: {'onboarded': true}, api: api);
    await _openSettings(tester);
    await tester.tap(find.text('Permissions'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't check what is allowed"), findsOneWidget);
    api.fail = false;
    await tester.tap(find.byKey(const Key('permissionsRetry')));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^\d+ of \d+ allowed$')), findsOneWidget);
  });

  testWidgets('M8 a blocked SMS permission highlights the restricted settings guide', (tester) async {
    final api = FakePlatformApi()..statuses[PermissionItem.sms] = PermissionStatusView.permanentlyDenied;
    await _pump(tester, prefs: {'onboarded': true}, api: api);
    await _openSettings(tester);
    await tester.tap(find.text('Permissions'));
    await tester.pumpAndSettle();
    final sheet = find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first;
    await dragUntilFound(tester, find.text('NEEDED ON THIS PHONE'), sheet);
    expect(find.text('NEEDED ON THIS PHONE'), findsOneWidget);
  });

  group('M11 the recording folder', () {
    testWidgets('shows which folder and can go back to automatic', (tester) async {
      final (prefs, api) = await _pump(
        tester,
        prefs: {
          'onboarded': true,
          ProfileKeys.recordingFolder:
              'content://com.android.externalstorage.documents/tree/primary%3ARecordings%2FCall',
        },
      );
      await _openSettings(tester);
      await dragUntilFound(tester, find.text('Recordings/Call'), find.byType(Scrollable).first);
      expect(find.text('Recordings/Call'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('resetRecordingFolder')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('resetRecordingFolder')));
      await tester.pumpAndSettle();
      expect(api.folderClears, 1);
      expect(prefs.containsKey(ProfileKeys.recordingFolder), isFalse);
      expect(find.text('Found automatically'), findsOneWidget);
    });

    testWidgets('a memory-card folder is refused in words and nothing is saved', (tester) async {
      final api = FakePlatformApi()..pickedFolder = null;
      final (prefs, _) = await _pump(tester, prefs: {'onboarded': true}, api: api);
      await _openSettings(tester);
      await _tapText(tester, 'Recording folder');
      expect(find.text(unreadableFolderText), findsOneWidget);
      expect(prefs.containsKey(ProfileKeys.recordingFolder), isFalse);
    });

    test('the label of a picked tree URI', () {
      expect(
        recordingFolderLabel('content://com.android.externalstorage.documents/tree/primary%3ARecordings%2FCall'),
        'Recordings/Call',
      );
      expect(recordingFolderLabel('content://sample/Recordings/Call'), 'Recordings/Call');
    });
  });

  testWidgets('M12 Unsaved people marked Private are counted in Settings', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    real.db.execute("INSERT INTO private_number(hmac) VALUES ('abc')");
    await _pump(tester, prefs: {'onboarded': true}, db: real);
    await _openSettings(tester);
    final line = find.text('Only Unsaved people you marked Private. Their calls never enter Memory.');
    await dragUntilFound(tester, line, find.byType(Scrollable).first);
    expect(line, findsOneWidget);
  });

  test('after-call H11: Sample Calls are stamped with the version the Guard pipeline writes', () {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    final embeddings = fx.FakeEmbeddingApi();
    final pipeline = AfterCallPipeline(
      store: MemoryStore(db, gate: PrivateGate.withKey(db, Uint8List(32))),
      recordings: fx.FakeRecordingSource(),
      stt: fx.FakeSttBatch(),
      llm: fx.FakeLlmClient(),
      embeddings: embeddings,
      vectors: fx.RecordingVectorIndex(),
      connectivity: fx.FakeConnectivity(),
      notifier: fx.RecordingNotifier(),
      widget: fx.RecordingWidgetRefresher(),
    );
    expect(MemoryActions.guardProcVersion(embeddings.modelId), pipeline.procVersion);
  });
}

class _FailingStopApi extends FakePlatformApi {
  @override
  Future<void> stopProtection() async => throw StateError('stop failed');
}

abstract final class MemoryStoreCount {
  static int people(MemoryDatabase db) => db.db.select('SELECT COUNT(*) AS n FROM person').first['n'] as int;
}
