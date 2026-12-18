import 'dart:convert';
import 'dart:io';

import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' as core show UserProfile;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// A Memory with one real Person (Mehta ji's Saved contact), so the screens
/// leave the Sample.
MemoryDatabase _realMemory() {
  final db = MemoryDatabase.inMemory();
  db.db.execute(
    "INSERT INTO person(id, display_name, contact_lookup_key, updated_at) VALUES (1, 'Mehta ji', 'mehta', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  db.db.execute(
    "INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k1', '+919800000002', 'in', 0)",
  );
  return db;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  // First in the file: the shell asks at most once an hour per process.
  testWidgets('app open asks the Guard side to sweep retention; the app engine deletes nothing', (tester) async {
    final db = _realMemory();
    addTearDown(db.close);
    final (_, api) = await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    expect(api.retentionSweepRequests, 1);
  });

  group('profile keys for after-call transcription', () {
    test('About you is written under the keys the core reads', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = MemoryDatabase.inMemory();
      final c = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs), memoryDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() {
        c.dispose();
        db.close();
      });
      await c
          .read(profileProvider.notifier)
          .saveAboutYou(name: 'Asad', business: 'Tiles', language: 'Marathi', terms: ['Kajaria', 'GVT']);
      final p = core.UserProfile.load(db);
      expect(p.languageCode, 'mr-IN');
      expect(p.businessTerms, ['Kajaria', 'GVT']);
      expect(p.name, 'Asad');
    });

    test('an install with the old keys carries its language and terms over on start', () async {
      SharedPreferences.setMockInitialValues({
        ProfileKeys.language: 'Tamil',
        ProfileKeys.terms: ['Somany'],
        ProfileKeys.name: 'Asad',
      });
      final prefs = await SharedPreferences.getInstance();
      final db = MemoryDatabase.inMemory();
      db.setMeta(
        ProfileKeys.memoryMetaKey,
        jsonEncode({
          'name': 'Asad',
          'language': 'Tamil',
          'terms': ['Somany'],
        }),
      );
      expect(core.UserProfile.load(db).languageCode, 'hi-IN', reason: 'the old keys were never read');
      final c = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs), memoryDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() {
        c.dispose();
        db.close();
      });
      c.read(profileProvider.notifier).syncMemoryProfile();
      final p = core.UserProfile.load(db);
      expect(p.languageCode, 'ta-IN');
      expect(p.businessTerms, ['Somany']);
    });

    test('every language on the About you step has a Sarvam code', () {
      for (final (name, code) in const [
        ('Hindi', 'hi-IN'),
        ('English', 'en-IN'),
        ('Marathi', 'mr-IN'),
        ('Tamil', 'ta-IN'),
        ('Bengali', 'bn-IN'),
        ('Gujarati', 'gu-IN'),
        ('Telugu', 'te-IN'),
        ('Kannada', 'kn-IN'),
      ]) {
        expect(sarvamLanguageCode(name), code);
      }
    });
  });

  testWidgets('making a known Person Private offers to open the dialer recordings', (tester) async {
    final db = _realMemory();
    addTearDown(db.close);
    final (_, api) = await pumpApp(tester, onboarded: false, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    api.statuses[PermissionItem.contacts] = PermissionStatusView.granted;
    await _tap(tester, find.byKey(const Key('consentUseAudio')));
    await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
    // Permissions come first, so Private people follows Contacts.
    expect(find.text('Permissions'), findsOneWidget);
    await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
    expect(find.text('Private people'), findsOneWidget);
    await _tap(tester, find.widgetWithText(CheckboxListTile, 'Mehta ji'));
    await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
    expect(find.text('Erase what Memory has about them?'), findsOneWidget);
    expect(find.textContaining('Your dialer keeps its own copy'), findsOneWidget);
    await tester.tap(find.byKey(const Key('privateOpenDialerFolder')));
    await tester.pumpAndSettle();
    expect(api.dialerFolderOpens, 1);
    expectNoFakeWord(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Private people'), findsOneWidget, reason: 'nothing saved, still on the step');
  });

  testWidgets('auto-start on vivo / iQOO: the User marks it done after opening the page', (tester) async {
    final api = FakePlatformApi()
      ..statuses.updateAll((_, _) => PermissionStatusView.granted)
      ..statuses[PermissionItem.autoStart] = PermissionStatusView.unknown;
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(overrides: [platformApiProvider.overrideWithValue(api)], child: themed(const PermissionsList())),
    );
    await tester.pumpAndSettle();
    final total = PermissionItem.values.length;
    expect(find.text('${total - 1} of $total allowed'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('perm-autoStart')));
    expect(find.text('Is auto-start on?'), findsOneWidget);
    await tester.tap(find.text('Not yet'));
    await tester.pumpAndSettle();
    expect(api.statuses[PermissionItem.autoStart], PermissionStatusView.unknown);
    await _tap(tester, find.byKey(const ValueKey('perm-autoStart')));
    await tester.tap(find.byKey(const Key('autoStartConfirm')));
    await tester.pumpAndSettle();
    expect(api.statuses[PermissionItem.autoStart], PermissionStatusView.granted);
    expect(find.text('All $total allowed'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('the checklist says plainly when the OTP shield is off for lack of Read SMS', (tester) async {
    final api = FakePlatformApi()..statuses.updateAll((_, _) => PermissionStatusView.granted);
    api.statuses[PermissionItem.sms] = PermissionStatusView.permanentlyDenied;
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [platformApiProvider.overrideWithValue(api)],
        child: themed(const PermissionsList(exclude: {PermissionItem.smsSend})),
      ),
    );
    await tester.pumpAndSettle();
    // A plain grey line on the row, not a warning banner (amber is never a warning).
    expect(find.text('Without it, the OTP shield stays off.'), findsOneWidget);
    expect(find.byKey(const Key('otpShieldOff')), findsNothing);
    expect(find.text('Send SMS'), findsNothing);
  });

  group('Debug local log', () {
    Future<FakePlatformApi> openDebug(WidgetTester tester) async {
      final (_, api) = await pumpApp(tester);
      ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).read(routerProvider).push(Routes.debug);
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets('Export log shares the local log file', (tester) async {
      final api = await openDebug(tester);
      await dragUntilFound(tester, find.byKey(const Key('exportLog')), find.byType(Scrollable).first);
      await _tap(tester, find.byKey(const Key('exportLog')));
      expect(api.sharedFiles, ['/sample/callsathi-log.txt']);
    });

    testWidgets('an empty log says so and shares nothing', (tester) async {
      final api = FakePlatformApi()..exportedLogPath = null;
      await pumpApp(tester, platform: api);
      ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).read(routerProvider).push(Routes.debug);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('exportLog')), find.byType(Scrollable).first);
      await _tap(tester, find.byKey(const Key('exportLog')));
      expect(find.text('The log is empty.'), findsOneWidget);
      expect(api.sharedFiles, isEmpty);
    });
  });

  test('no warn or error log line carries exception text (app and core)', () {
    // `$e`, `${e}`, `e.message` and `e.toString()` can quote search text,
    // numbers or transcript words. Log the type (and a safe code) instead.
    final bad = RegExp(r"LogLevel\.(info|warn|error)[^;]*(\$e\b|\$\{e\}|\be\.message\b|\be\.toString\(\))");
    final offenders = <String>[];
    for (final root in ['lib', '../packages/callsathi_core/lib']) {
      for (final f in Directory(
        root,
      ).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final text = f.readAsStringSync().replaceAll('\n', ' ');
        for (final m in bad.allMatches(text)) {
          offenders.add('${f.path}: ${m.group(0)!.substring(0, m.group(0)!.length.clamp(0, 120))}');
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
