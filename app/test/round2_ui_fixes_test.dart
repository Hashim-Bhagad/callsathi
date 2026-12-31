// Round 2 UI fixes: Settings storage counts (UI H11), On-phone AI "Check
// again" and model copy (UI L4, L5), the widget fill for a new User (UI N2)
// and Note undo (UI N5).
import 'dart:async';
import 'dart:io';

import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/home/home_screen.dart' show resetHomeWidgetFill;
import 'package:callsathi/features/settings/on_phone_ai_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart' show widgetRefresherProvider;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/testing.dart' show RecordingWidgetRefresher;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _now = 1765800000000;

/// Real Memory with one Person and [n] calls: every second one keeps audio,
/// every 50th is pinned.
MemoryDatabase _memoryWithCalls(int n) {
  final db = MemoryDatabase.inMemory();
  db.db.execute(
    "INSERT INTO person(id, display_name, name_source, contact_lookup_key, updated_at) VALUES (1, 'Mehta ji', 'saved', 'mehta', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  for (var i = 1; i <= n; i++) {
    final audio = i.isEven ? '/a$i.m4a' : null;
    db.db.execute(
      'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
      "audio_path, audio_source, pinned) VALUES (?, 1, ?, '+919800000002', 'in', ?, ?, 60, 'indexed', ?, ?, ?)",
      [i, 'k$i', _now - i * 60000, _now - i * 60000 + 60000, audio, audio == null ? 'none' : 'dialer', i % 50 == 0 ? 1 : 0],
    );
  }
  return db;
}

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

Future<void> _openOnPhoneAi(WidgetTester tester) async {
  _containerOf(tester).read(routerProvider).push(Routes.onPhoneAi);
  await tester.pumpAndSettle();
  expect(find.byType(OnPhoneAiScreen), findsOneWidget);
}

/// A model check that waits on [finish], and On-phone AI facts that count
/// their reads.
class _CheckApi extends FakePlatformApi {
  _CheckApi(this.result);
  ModelCheckResult result;
  Completer<void> finish = Completer<void>();
  int checks = 0;
  int factReads = 0;

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async {
    checks++;
    await finish.future;
    aiFacts = OnPhoneAiFacts(modelId: result.modelId, executionProvider: result.executionProvider, msPerWindow: result.msPerWindow);
    return result;
  }

  @override
  Future<OnPhoneAiFacts> onPhoneAiFacts() async {
    factReads++;
    return aiFacts;
  }
}

void main() {
  testWidgets('UI H11: Settings, Storage counts every call in Memory, past the 200-call page', (tester) async {
    final db = _memoryWithCalls(250);
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    _containerOf(tester).read(routerProvider).push(Routes.settings);
    await tester.pumpAndSettle();
    final count = find.text('250 calls in Memory');
    await tester.scrollUntilVisible(count, 300, scrollable: find.byType(Scrollable).first);
    expect(count, findsOneWidget);
    expect(find.text('125 with audio · 5 pinned'), findsOneWidget);
    expect(find.text('200 calls in Memory'), findsNothing);
  });

  testWidgets('Settings, Storage counts 0 when real Memory is empty and refreshes when a real call arrives', (
    tester,
  ) async {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    expect(_containerOf(tester).read(usingSampleProvider), isTrue);
    _containerOf(tester).read(routerProvider).push(Routes.settings);
    await tester.pumpAndSettle();
    final zero = find.text('0 calls in Memory');
    await tester.scrollUntilVisible(zero, 300, scrollable: find.byType(Scrollable).first);
    expect(zero, findsOneWidget);
    expect(find.text('0 with audio · 0 pinned'), findsOneWidget);

    db.db.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Caller', 'saved', 0)");
    db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
    db.db.execute(
      "INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state) "
      "VALUES (1, 1, 'k1', '+919800000002', 'in', $_now, ${_now + 60000}, 60, 'indexed')",
    );
    _containerOf(tester).read(memoryRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(find.text('1 call in Memory'), findsOneWidget);
  });

  group('UI L4: On-phone AI, Check again', () {
    testWidgets('runs the model check, is off while it runs, then shows the new facts', (tester) async {
      final api = _CheckApi(
        const ModelCheckResult(modelId: 'xlsr-aasist-indic-v0.1-int8', executionProvider: 'CPU', msPerWindow: 610),
      );
      await pumpApp(tester, platform: api);
      await _openOnPhoneAi(tester);
      expect(find.text('42'), findsOneWidget);
      final reads = api.factReads;

      final again = find.byKey(const Key('modelCheckAgain'));
      expect(find.descendant(of: again, matching: find.text('Check again')), findsOneWidget);
      await tester.tap(again);
      await tester.pump();
      expect(api.checks, 1);
      expect(find.descendant(of: again, matching: find.text('Checking')), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(again).onPressed, isNull, reason: 'off while the check runs');
      await tester.tap(again, warnIfMissed: false);
      await tester.pump();
      expect(api.checks, 1, reason: 'a second tap does not start a second check');

      api.finish.complete();
      await tester.pumpAndSettle();
      expect(api.factReads, greaterThan(reads), reason: 'the facts are read again');
      expect(find.text('610'), findsOneWidget);
      expect(find.text('MODEL CHECK PASSED'), findsOneWidget);
      expect(find.text('610 ms per window, just now. The facts on this screen are from this check.'), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(again).onPressed, isNotNull);
      expectNoFakeWord(tester);
    });

    testWidgets('a failed check says so in plain words, with Check again as the way forward', (tester) async {
      final api = _CheckApi(
        const ModelCheckResult(
          modelId: 'aasist-l-indic-v0.1',
          executionProvider: 'CPU',
          msPerWindow: 0,
          error: 'OrtException: bad model',
          downloadError: 'Download stopped at 120000000 of 356000000 bytes',
        ),
      )..finish.complete();
      await pumpApp(tester, platform: api);
      await _openOnPhoneAi(tester);
      await tester.tap(find.byKey(const Key('modelCheckAgain')));
      await tester.pumpAndSettle();
      expect(find.text('MODEL CHECK FAILED'), findsOneWidget);
      expect(find.text('Tap Check again. If it still fails, the voice check will not run on calls.'), findsOneWidget);
      expect(
        find.text(
          'The voice model download also failed. It stopped at 120 of 356 MB. '
          'Check your internet connection, then tap Check again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('bytes'), findsNothing);
      expect(find.textContaining('OrtException'), findsNothing);
      expect(find.textContaining('this check used'), findsNothing);
      expectNoFakeWord(tester);
    });

    testWidgets('a check that throws shows a failed card, not the exception', (tester) async {
      final api = _ThrowingCheckApi();
      await pumpApp(tester, platform: api);
      await _openOnPhoneAi(tester);
      await tester.tap(find.byKey(const Key('modelCheckAgain')));
      await tester.pumpAndSettle();
      expect(find.text('MODEL CHECK FAILED'), findsOneWidget);
      expect(find.textContaining('StateError'), findsNothing);
    });
  });

  group('UI L5: model copy', () {
    testWidgets('(b) the EER numbers name XLS-R, and the AASIST-L numbers show when it runs', (tester) async {
      await pumpApp(tester);
      await _openOnPhoneAi(tester);
      await tester.scrollUntilVisible(find.byKey(const Key('aasistNumbers')), 300, scrollable: find.byType(Scrollable).first);
      final xlsr = tester.widget<Text>(find.byKey(const Key('xlsrNumbers'))).data!;
      expect(xlsr, startsWith('XLS-R, the trained model (fp32, on a computer): 2.97% EER'));
      expect(xlsr, contains('XLS-R, the phone build (int8): 5.42% EER'));
      expect(
        find.text('This phone runs AASIST-L, the smaller built-in model: 25.3% EER on 454 English clips.'),
        findsOneWidget,
      );
    });

    testWidgets('(b) no AASIST-L line when the phone runs XLS-R', (tester) async {
      final api = FakePlatformApi()
        ..aiFacts = const OnPhoneAiFacts(modelId: 'xlsr-aasist-indic-v0.1-int8', executionProvider: 'CPU', msPerWindow: 610);
      await pumpApp(tester, platform: api);
      await _openOnPhoneAi(tester);
      await tester.scrollUntilVisible(find.byKey(const Key('xlsrNumbers')), 300, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('aasistNumbers')), findsNothing);
    });

    test('(a) the Android Accessibility description does not mention the Debug screen', () {
      final xml = File('android/app/src/main/res/values/strings.xml').readAsStringSync();
      final description = RegExp(r'<string name="accessibility_description">([^<]*)</string>').firstMatch(xml)![1]!;
      expect(description, isNot(contains('Debug')));
      expect(description, contains('It does not read your screen or tap anything.'));
      expect(description, isNot(contains('\u2014')));
    });
  });

  testWidgets('UI N2: a new User with no calls gets 0, 0 and no lines on the widget when the app opens', (tester) async {
    resetHomeWidgetFill();
    addTearDown(resetHomeWidgetFill);
    final widget = RecordingWidgetRefresher();
    await pumpApp(tester, overrides: [widgetRefresherProvider.overrideWithValue(widget)]);
    expect(_containerOf(tester).read(usingSampleProvider), isTrue, reason: 'the screens show the sample');
    expect(widget.refreshes, hasLength(1));
    expect((widget.last!.youOwe, widget.last!.owedToYou), (0, 0));
    expect(widget.last!.nextThree, isEmpty, reason: 'the widget then shows "No open Promises"');
  });

  testWidgets('UI N5: Undo after deleting a Note made during a call keeps it tied to that call', (tester) async {
    final db = _memoryWithCalls(1);
    addTearDown(db.close);
    final id = MemoryRepo(db).addNote(body: 'Rate ₹48 per sq ft', title: 'From the call', personId: 1, callId: 1);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    _containerOf(tester).read(routerProvider).go(Routes.notes);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ValueKey('noteMenu-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(db.db.select('SELECT 1 FROM note'), isEmpty);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    final row = db.db.select('SELECT person_id, call_id, title FROM note').single;
    expect((row['person_id'], row['call_id'], row['title']), (1, 1, 'From the call'));
  });
}

class _ThrowingCheckApi extends FakePlatformApi {
  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async => throw StateError('engine gone');
}
