// Round 3 features review: app start (M3), People (L1), Debug (L4, L6),
// and the Sample briefs (L8).

import 'dart:convert';
import 'dart:io';

import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' as sample;
import 'package:callsathi/features/debug/debug_screen.dart';
import 'package:callsathi/features/start/keys_error_screen.dart';
import 'package:callsathi/guard/guard_brain_binding.dart' show guardSettings;
import 'package:callsathi/main.dart' show buildRoot;
import 'package:callsathi/platform/adapters/secret_store.dart';
import 'package:callsathi/platform/audio_vault.dart';
import 'package:callsathi/platform/local_log.dart';
import 'package:callsathi/platform/bootstrap.dart' show KeysUnavailable, openKeys, platformOverrides;
import 'package:callsathi/platform/model_check.dart' show mergeOnPhoneAiFacts;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/testing.dart' as fx;
import 'package:callsathi_core/trust.dart' show ModelThresholds, TrustPolicy;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// A Keystore that fails every read and write, as flutter_secure_storage
/// does with `resetOnError: false`.
class _BrokenKeystore implements FlutterSecureStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw PlatformException(code: 'KeyStoreException', message: 'secret key material');
}

class _FailsOnEnsure extends KeystoreSecretStore {
  _FailsOnEnsure() : super(storage: _BrokenKeystore());

  @override
  Future<bool> hasAudioKey() async => true;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

void main() {
  group('Feat M3: a Keystore error at start', () {
    test('openKeys logs only the error type and throws KeysUnavailable', () async {
      final log = fx.MemoryLog();
      final secrets = KeystoreSecretStore(storage: _BrokenKeystore());
      await expectLater(
        openKeys(secrets, log: log),
        throwsA(isA<KeysUnavailable>().having((e) => e.cause, 'cause', 'PlatformException')),
      );
      expect(log.lines, ['[Bootstrap] error: Keys did not open: PlatformException']);
    });

    test('a failure in ensureKeys after the audio key check also blocks startup', () async {
      final dir = await Directory.systemTemp.createTemp('key-error-log');
      LocalLog.useDirectory(dir);
      addTearDown(() async {
        LocalLog.useDirectory(null);
        await dir.delete(recursive: true);
      });
      final secrets = _FailsOnEnsure();
      await expectLater(platformOverrides(keyStore: secrets), throwsA(isA<KeysUnavailable>()));
      final path = await LocalLog.export();
      final vault = AudioVault(key: () => fail('sharing the log must never ask for an audio key'));
      final text = await vault.withPlaintext(path!, (plain) => File(plain).readAsString());
      expect(text, contains('Keys did not open: PlatformException'));
      expect(text, isNot(contains('secret key material')));
    });

    testWidgets('the app still starts, on the key error screen, and the log can be shared', (tester) async {
      await usePhone(tester);
      SharedPreferences.setMockInitialValues({'onboarded': true});
      final prefs = await SharedPreferences.getInstance();
      final api = FakePlatformApi();
      final root = await buildRoot(
        prefs,
        platform: () => platformOverrides(keyStore: KeystoreSecretStore(storage: _BrokenKeystore())),
        onKeysFailed: () => [platformApiProvider.overrideWithValue(api)],
      );
      await tester.pumpWidget(root);
      await tester.pumpAndSettle();
      expect(find.byType(CallSathiApp), findsNothing);
      expect(find.text("CallSathi can't open its keys on this phone. Your data is untouched."), findsOneWidget);
      expectNoFakeWord(tester);
      final scope = ProviderScope.containerOf(tester.element(find.byType(KeysErrorScreen)));
      expect(scope.read(memoryDatabaseProvider).db.select('SELECT 1 FROM call'), isEmpty);

      await tester.tap(find.byKey(const Key('keysErrorExportLog')));
      await tester.pumpAndSettle();
      expect(api.shares.single.path, '/sample/callsathi-log.txt');
      expect(api.shares.single.text, 'CallSathi log');

      api.exportedLogPath = null;
      await tester.tap(find.byKey(const Key('keysErrorExportLog')));
      await tester.pumpAndSettle();
      expect(find.text('The log is empty.'), findsOneWidget);
    });

    testWidgets('with working keys the app starts as before', (tester) async {
      await usePhone(tester);
      SharedPreferences.setMockInitialValues({'onboarded': true});
      final prefs = await SharedPreferences.getInstance();
      final root = await buildRoot(
        prefs,
        platform: () async => [platformApiProvider.overrideWithValue(FakePlatformApi())],
        onKeysFailed: () => fail('keys did not fail'),
      );
      await tester.pumpWidget(root);
      await tester.pumpAndSettle();
      expect(find.byType(CallSathiApp), findsOneWidget);
      expect(find.byType(KeysErrorScreen), findsNothing);
    });
  });

  testWidgets('Feat L1: Mark as Private on a Debug-seeded Sample person never reaches the real Private gate', (
    tester,
  ) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    // Use the same core seed as Debug, always with offline embeddings.
    await tester.runAsync(() => fx.seedSampleMemory(real, llm: fx.FakeLlmClient(), embeddings: fx.FakeEmbeddingApi()));
    final (prefs, _) = await pumpApp(
      tester,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(real),
        cancelCallNotificationsProvider.overrideWithValue((_) async {}),
      ],
    );
    final c = _container(tester);
    expect(c.read(usingSampleProvider), isFalse, reason: 'the seed is in the real store');
    final person = c.read(peopleProvider).firstWhere((p) => p.isSample && p.contactLookupKey == 'sample:ramesh');
    c.read(routerProvider).go(Routes.person(person.id));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as Private').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('This removes the Sample person.'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Mark as Private'));
    await tester.pumpAndSettle();

    expect(find.text('Sample person removed. Your real Private people are unchanged.'), findsOneWidget);
    expect(real.db.select('SELECT 1 FROM private_number'), isEmpty);
    expect(real.db.select('SELECT 1 FROM private_contact'), isEmpty);
    expect(real.db.select('SELECT 1 FROM person WHERE id = ?', [person.id]), isEmpty);
    expect(prefs.containsKey(ProfileKeys.privateKeys), isFalse);
  });

  group('Feat L4: Debug threshold overrides', () {
    test('an override at 0 or 1 is skipped alone, and an override keeps the fitted offset', () async {
      SharedPreferences.setMockInitialValues({});
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      db.setMeta(
        TrustPolicy.metaKey,
        jsonEncode(const TrustPolicy(byModel: {'fitted': ModelThresholds(tLo: 0.4, tHi: 0.7, offset: 0.9)}).toJson()),
      );
      final repo = MemoryRepo(db);
      // An old override saved before the slider was limited.
      repo.setPolicyOverride('broken', tLo: 0.0, tHi: 1.0);
      repo.setPolicyOverride('fitted', tLo: 0.3, tHi: 0.9);
      repo.setPolicyOverride('later', tLo: 0.2, tHi: 0.6);
      final policy = guardSettings(await SharedPreferences.getInstance(), db).brain.policy;
      expect(policy.forModel('fitted'), const ModelThresholds(tLo: 0.3, tHi: 0.9, offset: 0.9));
      expect(policy.forModel('later'), const ModelThresholds(tLo: 0.2, tHi: 0.6));
      expect(policy.forModel('broken'), ModelThresholds.seed);
    });

    test('the slider ends are values the Trust policy accepts', () {
      expect(validThresholds(thresholdMin, thresholdMax), isTrue);
      expect(ModelThresholds.fromJson({'t_lo': thresholdMin, 't_hi': thresholdMax}).tHi, thresholdMax);
      expect(validThresholds(0, 0.8), isFalse);
      expect(validThresholds(0.5, 1), isFalse);
      expect(validThresholds(0.7, 0.6), isFalse);
    });

    testWidgets('the slider runs from 0.01 to 0.99 and a saved value outside is shown clamped', (tester) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      MemoryRepo(real).setPolicyOverride('aasist-l-indic-v0.1', tLo: 0.0, tHi: 1.0);
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      _container(tester).read(routerProvider).go(Routes.debug);
      await tester.pumpAndSettle();
      final slider = find.byKey(const Key('thresholdSlider'));
      await tester.scrollUntilVisible(slider, 200, scrollable: find.byType(Scrollable).first);
      final s = tester.widget<RangeSlider>(slider);
      expect((s.min, s.max), (thresholdMin, thresholdMax));
      expect((s.values.start, s.values.end), (thresholdMin, thresholdMax));
      await tester.ensureVisible(find.byKey(const Key('saveOverride')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saveOverride')));
      await tester.pumpAndSettle();
      final policy = guardSettings(await SharedPreferences.getInstance(), real).brain.policy;
      expect(policy.forModel('aasist-l-indic-v0.1'), const ModelThresholds(tLo: 0.01, tHi: 0.99));
    });

    testWidgets('no override is saved before the phone knows its voice model', (tester) async {
      final real = MemoryDatabase.inMemory();
      addTearDown(real.close);
      await pumpApp(
        tester,
        platform: FakePlatformApi()..aiFacts = mergeOnPhoneAiFacts(),
        overrides: [memoryDatabaseProvider.overrideWithValue(real)],
      );
      _container(tester).read(routerProvider).go(Routes.debug);
      await tester.pumpAndSettle();
      final save = find.byKey(const Key('saveOverride'));
      await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      expect(find.text('Not checked yet'), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(MemoryRepo(real).policyOverrides(), isEmpty);
      expect(find.textContaining('Override saved'), findsNothing);
    });
  });

  group('Feat L6: Debug says what the replay did', () {
    test('Guard replies map to outcomes, and anything unknown is a failure', () {
      expect(ReplayOutcome.fromGuard('started'), ReplayOutcome.started);
      expect(ReplayOutcome.fromGuard('busy'), ReplayOutcome.busy);
      expect(ReplayOutcome.fromGuard('badFormat'), ReplayOutcome.badFormat);
      expect(ReplayOutcome.fromGuard('noReply'), ReplayOutcome.failed, reason: 'only the app times out');
      expect(ReplayOutcome.fromGuard(null), ReplayOutcome.failed);
      for (final o in ReplayOutcome.values) {
        final text = replayOutcomeText(o);
        expect(text.contains('—'), isFalse);
        expect(text.toLowerCase().contains('fake'), isFalse);
        expect(text.toLowerCase().contains('sent'), isFalse, reason: 'never "sent" when it may not play');
      }
    });

    testWidgets('a busy Guard shows busy, not "sent"', (tester) async {
      final api = FakePlatformApi()..replayOutcome = ReplayOutcome.busy;
      await pumpApp(tester, platform: api);
      _container(tester).read(routerProvider).go(Routes.debug);
      await tester.pumpAndSettle();
      final replay = find.text('Replay call');
      await tester.scrollUntilVisible(replay, 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(replay);
      await tester.pumpAndSettle();
      await tester.tap(replay);
      await tester.pumpAndSettle();
      expect(api.replays, ['/sample/replay.wav']);
      expect(find.text(replayOutcomeText(ReplayOutcome.busy)), findsOneWidget);
    });
  });

  group('Feat L8: Sample briefs follow the moved timeline', () {
    CallerBrief brief(MemoryDatabase db, String name) => CallerBrief.fromJson(
      (jsonDecode(
        db.db.select('SELECT brief_json FROM person WHERE display_name = ?', [name]).single['brief_json'] as String,
      ) as Map).cast(),
    );

    test('before 13:15 the latest calls are yesterday, and the briefs say so', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      sample.seedSampleMemory(db, now: DateTime(2026, 12, 15, 13, 14, 59));
      expect(brief(db, 'Raju').subtitle, '2 calls, last yesterday');
      expect(brief(db, 'Raju').lastCallLine, startsWith('Yesterday: '));
      final ramesh = brief(db, 'Ramesh');
      expect(ramesh.lastCallLine, startsWith('13 Dec: '));
      expect(ramesh.lastAmountLine, '₹12,000 on 13 Dec');
      expect(brief(db, 'Sunita').lastCallLine, startsWith('13 Dec: '));
    });

    test('in the afternoon the words stay as before', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      sample.seedSampleMemory(db, now: DateTime(2026, 12, 15, 13, 15));
      expect(brief(db, 'Raju').subtitle, '2 calls, last today');
      expect(brief(db, 'Raju').lastCallLine, startsWith('Today: '));
      final ramesh = brief(db, 'Ramesh');
      expect(ramesh.lastCallLine, startsWith('Yesterday: '));
      expect(ramesh.lastAmountLine, '₹12,000 yesterday');
    });
  });
}
