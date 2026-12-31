// The English transcript on a call's page: English by default, made once on
// demand, the original while it loads or when it cannot be made, and an
// "English / Original" switch remembered for the whole app.
import 'dart:async';

import 'package:callsathi/data/core_services.dart' show ensureEnglishProvider;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/memory.dart' show EnglishStatus;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

/// The sample Ramesh call, turned into a real (not Sample) call.
int _realRameshCall(ProviderContainer c) {
  final db = c.read(memoryRepoProvider).memory.db;
  final id = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh]).single['id'] as int;
  db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [id]);
  return id;
}

const _spoken = '20 boxes ka total 12,000 rupaye padega, loading free.';

/// The test's translator: each request waits for the next result the test
/// gives, and on ready writes "EN" and the idx for every turn.
class _Translator {
  final requests = <int>[];
  final _results = <Completer<EnglishStatus>>[];

  void finish(EnglishStatus s) => _results.removeAt(0).complete(s);

  Override get override => ensureEnglishProvider.overrideWith(
    (ref) => (callId) async {
      requests.add(callId);
      final done = Completer<EnglishStatus>();
      _results.add(done);
      final status = await done.future;
      if (status == EnglishStatus.ready) {
        final db = ref.read(memoryRepoProvider).memory.db;
        db.execute(
          "INSERT INTO turn_en(call_id, idx, text_en, proc_version, created_at) "
          "SELECT call_id, idx, 'EN ' || idx, 'translate:v1@test', 0 FROM turn WHERE call_id = ?",
          [callId],
        );
      }
      return status;
    },
  );
}

Future<void> _open(WidgetTester tester, ProviderContainer c, int id) async {
  c.read(memoryActionsProvider).refresh();
  c.read(routerProvider).push(Routes.call(id));
  await tester.pumpAndSettle();
}

Future<void> _toTranscript(WidgetTester tester) async {
  final scroll = find.byType(Scrollable).first;
  await tester.scrollUntilVisible(find.text('Transcript'), 200, scrollable: scroll);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('English by default: the original shows while it is made, then English; Original shows the words as said', (
    tester,
  ) async {
    final tr = _Translator();
    final (prefs, _) = await pumpApp(tester, overrides: [tr.override]);
    final c = _container(tester);
    final id = _realRameshCall(c);
    await _open(tester, c, id);
    await _toTranscript(tester);

    expect(tr.requests, [id]);
    expect(find.textContaining('Translating'), findsOneWidget);
    // The original stands in until the English lines come.
    expect(find.text(_spoken), findsWidgets);

    tr.finish(EnglishStatus.ready);
    await tester.pumpAndSettle();
    expect(find.textContaining('Translating'), findsNothing);
    expect(find.text('EN 0'), findsOneWidget);
    expect(find.textContaining('Quotes always come from the original'), findsOneWidget);

    await tester.ensureVisible(find.text('Original'));
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    expect(find.text('EN 0'), findsNothing);
    expect(prefs.getBool('transcript_english'), isFalse);

    // Back to English: already made, so nothing is sent again.
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('EN 0'), findsOneWidget);
    expect(tr.requests, [id]);
    expect(prefs.getBool('transcript_english'), isTrue);
    expectNoFakeWord(tester);
  });

  testWidgets('when English cannot be made, the original shows with a note and Try again', (tester) async {
    final tr = _Translator();
    await pumpApp(tester, overrides: [tr.override]);
    final c = _container(tester);
    final id = _realRameshCall(c);
    await _open(tester, c, id);
    await _toTranscript(tester);

    tr.finish(EnglishStatus.offline);
    await tester.pumpAndSettle();
    expect(find.text('English not available right now.'), findsOneWidget);
    expect(find.text('EN 0'), findsNothing);
    expect(find.text(_spoken), findsWidgets);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(tr.requests, [id, id]);
    tr.finish(EnglishStatus.ready);
    await tester.pumpAndSettle();
    expect(find.text('English not available right now.'), findsNothing);
    expect(find.text('EN 0'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a Sample call shows its own English and is never sent', (tester) async {
    final tr = _Translator();
    await pumpApp(tester, overrides: [tr.override]);
    final c = _container(tester);
    final id = c.read(memoryRepoProvider).memory.db
        .select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh]).single['id'] as int;
    await _open(tester, c, id);
    await _toTranscript(tester);
    expect(find.textContaining('English rewrite'), findsOneWidget);
    expect(find.textContaining('Translating'), findsNothing);
    expect(tr.requests, isEmpty);
  });

  testWidgets('opening a second call starts its own English transcript', (tester) async {
    final tr = _Translator();
    await pumpApp(tester, overrides: [tr.override]);
    final c = _container(tester);
    final first = _realRameshCall(c);
    final db = c.read(memoryRepoProvider).memory.db;
    final second = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.raju]).single['id'] as int;
    db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [second]);
    c.read(memoryActionsProvider).refresh();
    final router = c.read(routerProvider);

    router.go(Routes.call(first));
    await tester.pumpAndSettle();
    expect(tr.requests, [first]);
    tr.finish(EnglishStatus.offline);
    await tester.pumpAndSettle();

    router.go(Routes.call(second));
    await tester.pumpAndSettle();
    expect(tr.requests, [first, second]);
    tr.finish(EnglishStatus.ready);
    await tester.pumpAndSettle();
    await _toTranscript(tester);
    expect(find.text('EN 0'), findsOneWidget);
    expect(find.text('English not available right now.'), findsNothing);
  });

  testWidgets('a User who chose Original keeps it, and nothing is sent', (tester) async {
    final tr = _Translator();
    final (prefs, _) = await pumpApp(tester, overrides: [tr.override]);
    await prefs.setBool('transcript_english', false);
    final c = _container(tester);
    c.invalidate(transcriptEnglishProvider);
    final id = _realRameshCall(c);
    await _open(tester, c, id);
    await _toTranscript(tester);
    expect(find.textContaining('Translating'), findsNothing);
    expect(tr.requests, isEmpty);
  });
}
