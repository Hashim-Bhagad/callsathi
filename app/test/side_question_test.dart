// "Did you say this?": the User's answer, not who talks more, tells the app
// which side of the call audio is theirs.
import 'package:callsathi/data/live_help.dart' show liveHelpChangedProvider;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/side_question.dart';
import 'package:callsathi/guard/call_audio.dart' show CallAudio, CallerSide;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Key, Scaffold, Scrollable;

import 'helpers.dart';

void main() {
  late MemoryDatabase m;
  setUp(() => m = MemoryDatabase.inMemory());
  tearDown(() => m.close());

  /// A finished call: the User on the second (right) side says the first line.
  int call() {
    final now = DateTime.now().millisecondsSinceEpoch;
    m.db.execute("INSERT INTO person(display_name, updated_at) VALUES ('Ramesh', 0)");
    final person = m.db.lastInsertRowId;
    m.db.execute(
      'INSERT INTO call(person_id, direction, started_at, ended_at, duration_s, audio_source, ingest_state, source_key, e164) '
      "VALUES (?, 'in', ?, ?, 60, 'live_capture', 'indexed', 'live:t', '+919812300001')",
      [person, now - 120000, now - 60000],
    );
    final id = m.db.lastInsertRowId;
    for (final (i, (speaker, text)) in [('0', 'Haan bhai, main Rohan bol raha hoon'), ('1', 'Tiles ka rate bata dijiye')].indexed) {
      m.db.execute(
        "INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, 'unknown', ?, ?, ?)",
        [id, i, speaker, i * 3000, i * 3000 + 2500, text],
      );
    }
    m.setMeta(
      unsureSidesKey(id),
      CallSides([(startMs: 0, endMs: 2500, user: true), (startMs: 3000, endMs: 5500, user: false)]).encode(),
    );
    return id;
  }

  Future<ProviderContainer> open(WidgetTester tester, int id) async {
    await pumpApp(
      tester,
      overrides: [memoryDatabaseProvider.overrideWithValue(m), liveHelpChangedProvider.overrideWithValue(() {})],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    c.read(routerProvider).push(Routes.call(id));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const Key('sideNotSure')), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.byKey(const Key('sideNotSure')));
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  List<Object?> speakers(int id) => [for (final r in m.db.select('SELECT speaker FROM turn WHERE call_id = ? ORDER BY idx', [id])) r['speaker']];

  testWidgets('Yes sets the side and names the speakers; Undo takes both back', (tester) async {
    final id = call();
    final c = await open(tester, id);
    CallerSide side() => CallAudio.side(c.read(sharedPrefsProvider));
    expect(find.text('“Haan bhai, main Rohan bol raha hoon”'), findsOneWidget);
    await tap(tester, find.byKey(const Key('sideMe')));
    expect([side(), ...speakers(id)], [CallerSide.left, 'user', 'other']);
    expect(find.byKey(const Key('sideQuestion')), findsNothing);
    await tap(tester, find.text('Undo'));
    expect([side(), ...speakers(id)], [CallerSide.auto, 'unknown', 'unknown']);
    expect(c.read(sideQuestionProvider(id)), isNotNull);
  });

  testWidgets('No means the other side, and Not sure stores nothing', (tester) async {
    final id = call();
    final c = await open(tester, id);
    CallerSide side() => CallAudio.side(c.read(sharedPrefsProvider));
    await tap(tester, find.byKey(const Key('sideNotSure')));
    expect((side(), c.read(sideQuestionProvider(id))), (CallerSide.auto, null));
    final q = (callId: id, text: 'x', onSecond: true);
    await c.read(callerSideActionsProvider).answer(q, saidByUser: false);
    expect(side(), CallerSide.right);
  });
}
