// The Call page's order: a risky call leads with the verdict and the advice,
// a safe call folds its Trust check into one quiet row, the actions sit in
// one row, and "Swap speakers" is beside the transcript. Compare quotes fits
// a phone without sideways scrolling.
import 'package:callsathi/data/clock.dart' show pinAppClock;
import 'package:callsathi/data/memory_repo.dart' show CallFilter;
import 'package:callsathi/data/models.dart' show PromiseRow;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/trust.dart' show TrustBadge;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

int _callId(ProviderContainer c, String key) =>
    c.read(memoryRepoProvider).memory.db.select('SELECT id FROM call WHERE source_key = ?', [key]).single['id'] as int;

Future<void> _open(WidgetTester tester, ProviderContainer c, int callId) async {
  c.read(routerProvider).push(Routes.call(callId));
  await tester.pumpAndSettle();
}

Finder get _page => find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first;

void main() {
  testWidgets('a Likely scam leads with the verdict and the advice, with nothing to open', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.scam));

    // Seen on arrival, above everything else on the page.
    final advice = find.text('If you need to check, call back on the official number, not this one.');
    expect(advice, findsOneWidget);
    expect(find.text('Likely scam'), findsOneWidget);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(tester.getRect(advice).bottom, lessThan(screen));
    expect(tester.getTopLeft(advice).dy, lessThan(tester.getTopLeft(find.byKey(const Key('callSummary'))).dy));
    // No one-tap way back to the number that called, and nothing to save.
    expect(find.byKey(const Key('callBackDial')), findsNothing);
    expect(find.byKey(const Key('callBackToday')), findsNothing);
    expect(find.byKey(const Key('saveContact')), findsNothing);
    // Not a quiet fold: the full check is open.
    expect(find.byKey(const Key('trustFold')), findsNothing);
    // The minute by minute record opens on a tap.
    expect(find.text('00:03'), findsNothing);
    await tester.tap(find.text('What happened, minute by minute'));
    await tester.pumpAndSettle();
    expect(find.text('00:03'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a safe call folds its Trust check into one row that opens to the full check', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final safe = c
        .read(callsProvider(CallFilter.all))
        .firstWhere((x) => x.recapDraft != null && x.summary.isNotEmpty && x.trustLevel == TrustLevel.looksReal);
    await _open(tester, c, safe.id);

    // The level is said quietly by the name, not as a pill.
    expect(find.text('Looks real'), findsOneWidget);
    expect(find.byType(TrustBadge), findsNothing);
    final fold = find.byKey(const Key('trustFold'));
    await dragUntilFound(tester, fold, _page);
    expect(find.text('This was a mistake'), findsNothing);
    await tester.ensureVisible(fold);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: fold, matching: find.textContaining('Trust check')));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('This was a mistake'), _page);
    expect(find.text('This was a mistake'), findsOneWidget);
    // Closes again.
    await tester.ensureVisible(find.descendant(of: fold, matching: find.textContaining('Trust check')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: fold, matching: find.textContaining('Trust check')));
    await tester.pumpAndSettle();
    expect(find.text('This was a mistake'), findsNothing);
  });

  testWidgets('the actions are one row; Remind me sets a call back today', (tester) async {
    // Late in the evening an hour from now is tomorrow.
    final day = DateTime.now();
    pinAppClock(() => DateTime(day.year, day.month, day.day, 12));
    addTearDown(() => pinAppClock(null));
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.inquiry));
    final dial = find.byKey(const Key('callBackDial'));
    final remind = find.byKey(const Key('callBackToday'));
    final save = find.byKey(const Key('saveContact'));
    for (final f in [dial, remind, save]) {
      expect(f, findsOneWidget);
    }
    // One row: the same top for all three.
    expect(tester.getTopLeft(remind).dy, tester.getTopLeft(dial).dy);
    expect(tester.getTopLeft(save).dy, tester.getTopLeft(dial).dy);

    await tester.tap(remind);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    // The state is clear: the button says so and the time shows under it.
    expect(find.byKey(const Key('callBackSet')), findsOneWidget);
    expect(find.text('Reminder on'), findsOneWidget);
    expect(find.textContaining('Added to To do'), findsOneWidget);
  });

  testWidgets('Swap speakers sits beside the transcript heading', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.ramesh));
    final swap = find.byKey(const Key('transcriptSwap'));
    await dragUntilFound(tester, swap, _page, dy: -300);
    expect((tester.getTopLeft(swap).dy - tester.getTopLeft(find.text('Transcript')).dy).abs(), lessThan(24));
    await tester.ensureVisible(swap);
    await tester.pumpAndSettle();
    await tester.tap(swap);
    await tester.pumpAndSettle();
    expect(find.text('Speakers swapped. Promises follow the new labels.'), findsOneWidget);
  });

  testWidgets('Undo after Swap speakers brings back the Task the swap took away', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final id = _callId(c, SampleKeys.ramesh);
    final repo = c.read(memoryRepoProvider);
    PromiseRow mine() => repo.callDetail(id)!.promises.firstWhere((p) => p.what.startsWith('Send ₹5,000'));
    repo.confirmTask(mine().id, toCalendar: false);
    await _open(tester, c, id);
    await dragUntilFound(tester, find.byKey(const Key('transcriptSwap')), _page, dy: -300);
    await tester.ensureVisible(find.byKey(const Key('transcriptSwap')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('transcriptSwap')));
    await tester.pumpAndSettle();
    expect((mine().owedBy, mine().taskState), (OwedBy.other, null));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect((mine().owedBy, mine().taskState), (OwedBy.user, 'confirmed'));
  });

  testWidgets('a call with a price offers Compare quotes on the page, not only in the menu', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.ramesh));
    expect(find.byKey(const Key('compareFromCall')), findsOneWidget);
  });

  testWidgets('three quotes fit a 360 dp phone with no sideways scrolling', (tester) async {
    await pumpApp(tester);
    tester.view.physicalSize = const Size(360, 800) * tester.view.devicePixelRatio;
    final c = _container(tester);
    final calls = c.read(callsProvider(CallFilter.all)).where((x) => x.direction != CallDirection.missed).take(3);
    c.read(routerProvider).push(Routes.compareQuotes([for (final x in calls) x.id]));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final table = find.byKey(const Key('quoteTable'));
    expect(table, findsOneWidget);
    expect(
      find.descendant(
        of: table,
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right),
      ),
      findsNothing,
    );
    expect(tester.getSize(table).width, lessThanOrEqualTo(360));
  });

  testWidgets('scam signs marked as a mistake clear the warning on Call detail and Calls', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final id = _callId(c, SampleKeys.ramesh);
    final repo = c.read(memoryRepoProvider);
    repo.memory.db.execute("UPDATE call SET trust_level = 'unchecked', scam_signals_json = ? WHERE id = ?", [
      '[{"category":"remote_access","turn_idx":0}]',
      id,
    ]);
    c.read(memoryActionsProvider).refresh();

    await _open(tester, c, id);
    expect(find.textContaining('This call had scam signs'), findsOneWidget);
    expect(find.text('This was a mistake'), findsOneWidget);

    await tester.tap(find.text('This was a mistake'));
    await tester.pumpAndSettle();
    expect(find.textContaining('This call had scam signs'), findsNothing);
    // Trust fold still lets the User unmark it.
    final fold = find.byKey(const Key('trustFold'));
    await dragUntilFound(tester, fold, _page);
    await tester.ensureVisible(fold);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: fold, matching: find.textContaining('Trust check')));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('Marked as a mistake'), _page);
    expect(find.text('Marked as a mistake'), findsOneWidget);

    // On Calls, the red "Scam signs" tag is gone too.
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    await openTab(tester, 'Calls');
    expect(find.text('Scam signs'), findsNothing);
  });

  testWidgets('the Trust timeline shows Unusual voice for a soft voice level', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final id = _callId(c, SampleKeys.ramesh);
    final db = c.read(memoryRepoProvider).memory.db;
    final startedAt = db.select('SELECT started_at FROM call WHERE id = ?', [id]).single['started_at'] as int;
    db.execute(
      "UPDATE call SET trust_level = 'be_careful', trust_reasons_json = ? WHERE id = ?",
      ['[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is."}]', id],
    );
    db.execute('DELETE FROM trust_event WHERE call_id = ?', [id]);
    db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) VALUES (?, ?, 'level', 'be_careful', ?)",
      [id, startedAt + 5000, '{"reasons":["voice_unsure"]}'],
    );
    c.read(memoryActionsProvider).refresh();

    await _open(tester, c, id);
    await tester.tap(find.text('What happened, minute by minute'));
    await tester.pumpAndSettle();
    expect(find.text('Unusual voice'), findsOneWidget);
    expect(find.text('Be careful'), findsNothing);
  });
}
