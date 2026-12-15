// "Pick the recording" and "No recording" on a Call (AC N5, UI N1): the
// screen says what the core did, and does not wait for the whole queue.
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' show RecordingCandidate;
import 'package:callsathi_core/memory.dart' show SkipPickResult;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

Future<int> _openWaitingCall(WidgetTester tester) async {
  final c = _container(tester);
  final db = c.read(memoryRepoProvider).memory.db;
  final id = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh]).single['id'] as int;
  db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [id]);
  c.read(memoryActionsProvider).refresh();
  c.read(routerProvider).push(Routes.call(id));
  await tester.pumpAndSettle();
  return id;
}

Future<void> _skipWith(WidgetTester tester, SkipPickResult result) async {
  await pumpApp(
    tester,
    overrides: [
      recordingPickHooksProvider.overrideWithValue(RecordingPickHooks(onSkip: (_) async => result)),
    ],
  );
  await _openWaitingCall(tester);
  await tester.tap(find.byKey(const Key('skipPick')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('"No recording" on a call with a live capture says CallSathi\'s own recording is used', (tester) async {
    await _skipWith(tester, SkipPickResult.usingLiveCapture);
    expect(find.textContaining("Using CallSathi's own recording of this call."), findsOneWidget);
    expect(find.text('No recording attached. The call details are kept.'), findsNothing);
    expectNoFakeWord(tester);
  });

  testWidgets('"No recording" on a call that is no longer waiting says so, not success', (tester) async {
    await _skipWith(tester, SkipPickResult.unchanged);
    expect(find.text('This call is no longer waiting for a recording.'), findsOneWidget);
    expect(find.text('No recording attached. The call details are kept.'), findsNothing);
  });

  testWidgets('a pick the core refuses is reported, never as attached', (tester) async {
    final picked = <RecordingCandidate>[];
    await pumpApp(
      tester,
      overrides: [
        recordingPickHooksProvider.overrideWithValue(
          RecordingPickHooks(
            onPicked: (_, chosen) async {
              picked.add(chosen);
              return false;
            },
          ),
        ),
      ],
    );
    await _openWaitingCall(tester);
    await tester.tap(find.text('Pick the recording').last);
    await tester.pumpAndSettle();
    expect(picked, hasLength(1));
    expect(find.text("That recording wasn't attached. It may be another call's. Pick another file."), findsOneWidget);
    expect(find.textContaining('Recording attached.'), findsNothing);
  });
}
