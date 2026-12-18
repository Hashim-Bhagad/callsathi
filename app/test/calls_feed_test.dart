import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/calls/calls_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/ui/trust.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  testWidgets('Calls feed shows the labelled sample with Trust badges and ingest states', (tester) async {
    await pumpApp(tester);
    expect(find.textContaining('Sample calls'), findsOneWidget);
    // Overlay permission is missing under FakePlatformApi, but the Sample's
    // calls are not going on now: no Caller brief on top of the feed.
    expect(find.text('CALLER BRIEF'), findsNothing);
    // The status strip names what is missing.
    expect(find.text('Call protection is on'), findsOneWidget);

    final list = find.byType(Scrollable).first;
    // Raju's row may start below the fold (the triage card sits on top).
    // He said his name on a call (an inferred name), so "Probably: ".
    final raju = find.text('Probably: Raju, courier (dakiya)');
    await dragUntilFound(tester, raju, list);
    expect(raju, findsWidgets);
    expect(find.text('SAMPLE'), findsWidgets);
    expect(find.text('Looks real'), findsWidgets);

    await tester.scrollUntilVisible(find.text('Likely scam'), 200, scrollable: list);
    // On its call row (the Needs you card above names the same call).
    expect(find.descendant(of: find.byType(CallTile), matching: find.byIcon(trustIcon(TrustLevel.likelyScam))), findsOneWidget);
    // The Caller brief above the list shows the newest call, which is the
    // replay, with its own REPLAY tag. Whether that card is still built when
    // the replay row is depends on the clock (the triage card's height), so
    // look for the tag inside a call row only.
    final replayRow = find.descendant(of: find.byType(CallTile), matching: find.text('REPLAY'));
    await dragUntilFound(tester, replayRow, list);
    expect(replayRow, findsOneWidget);
    expect(find.text(IngestState.transcribing.label), findsOneWidget);
    await tester.scrollUntilVisible(find.text(IngestState.awaitingRecording.label), 200, scrollable: list);
    expectNoFakeWord(tester);
  });

  testWidgets('feed status: a call still going on is not counted; missing cloud keys are named', (tester) async {
    await pumpApp(tester, overrides: [cloudKeysProvider.overrideWithValue(false)]);
    // Waiting for a recording is on the call's own row, not above the feed.
    expect(find.text('1 call waits for the dialer recording'), findsNothing);
    expect(find.textContaining('no cloud keys'), findsNothing);

    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final db = container.read(sampleDatabaseProvider).db;
    final now = DateTime.now().millisecondsSinceEpoch;
    // That call is on now (the Guard's live row), and another one is queued.
    db.execute("UPDATE call SET source_key = 'live:t', ended_at = NULL, started_at = ? WHERE source_key = ?", [
      now,
      SampleKeys.rameshPending,
    ]);
    db.execute("UPDATE call SET ingest_state = 'queued_offline' WHERE source_key = ?", [SampleKeys.mehta]);
    container.read(memoryRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();

    expect(find.text('1 call waits for the network'), findsNothing);
    expect(find.text('1 call waits: this build has no cloud keys'), findsOneWidget);
  });

  testWidgets('Risky and Pinned filters', (tester) async {
    await pumpApp(tester);
    await tester.ensureVisible(find.text('Risky'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Risky'));
    await tester.pumpAndSettle();
    expect(find.text('Looks real'), findsNothing);
    expect(find.text('Likely scam'), findsOneWidget);
    expect(find.text('Be careful'), findsOneWidget);

    await tester.ensureVisible(find.text('Pinned'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Pinned'));
    await tester.pumpAndSettle();
    expect(find.text('Ramesh, tile supplier'), findsOneWidget);
    expect(find.text('Likely scam'), findsNothing);
  });

  testWidgets('no Caller brief card when the overlay can show', (tester) async {
    final api = FakePlatformApi()
      ..statuses[PermissionItem.overlay] = PermissionStatusView.granted
      ..statuses[PermissionItem.callScreening] = PermissionStatusView.granted;
    await pumpApp(tester, platform: api);
    expect(find.text('CALLER BRIEF'), findsNothing);
  });

  testWidgets('scam call detail: reasons with quotes, call-back step, timeline, mistake toggle', (tester) async {
    await pumpApp(tester);
    await tester.ensureVisible(find.text('Risky'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Risky'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Likely scam'));
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);
    // No name: the app bar has the number, so the header says what it is.
    expect(find.text('+91 90045 21132'), findsOneWidget);
    expect(find.text('Unsaved person'), findsOneWidget);
    expect(find.text("Asked for your OTP: 'OTP bata dijiye'"), findsWidgets);
    expect(find.text('If you need to check, call back on the official number, not this one.'), findsOneWidget);
    // No one-tap call back to the same number and no recap to send them.
    expect(find.text('Call back'), findsNothing);
    expect(find.text('Send on WhatsApp'), findsNothing);
    expect(find.text('TIMELINE'), findsOneWidget);
    // Events are stored with clock time; the timeline shows time into the call.
    expect(find.text('00:03'), findsOneWidget);
    expect(find.text('00:16'), findsNWidgets(2));
    expect(find.text('01:14'), findsNothing, reason: 'the final stamp repeats Likely scam');
    final mistake = find.text('This was a mistake');
    await tester.ensureVisible(mistake);
    await tester.pumpAndSettle();
    await tester.tap(mistake);
    await tester.pumpAndSettle();
    // The call-back step goes once it is a mistake, so the card is shorter.
    final marked = find.text('Marked as a mistake');
    await dragUntilFound(tester, marked, find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first, dy: 200);
    expect(marked, findsOneWidget);
    expect(find.textContaining('call back on the official number'), findsNothing);
    // Marked as a mistake: both come back.
    final page = find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first;
    await dragUntilFound(tester, find.text('Send on WhatsApp'), page);
    expect(find.text('Send on WhatsApp'), findsOneWidget);
    await dragUntilFound(tester, find.text('Call back'), page, dy: 200);
    expect(find.text('Call back'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a call that was never checked has no "This was a mistake"', (tester) async {
    await pumpApp(tester);
    // Newest first: today's call waits for its recording and was not checked.
    // His call row, not his Promise in Needs you.
    final ramesh = find.descendant(of: find.byType(CallTile), matching: find.text('Ramesh, tile supplier'));
    await dragUntilFound(tester, ramesh, find.byType(Scrollable).first);
    await tester.ensureVisible(ramesh.first);
    await tester.pumpAndSettle();
    await tester.tap(ramesh.first);
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);
    expect(find.text('Awaiting recording'), findsOneWidget);
    expect(find.text('TRUST CHECK'), findsOneWidget);
    expect(find.text('This was a mistake'), findsNothing);
  });

  testWidgets('Ramesh call: summary, Promises with Add to calendar, Possible Promises, transcript toggle, swap', (
    tester,
  ) async {
    final (_, api) = await pumpApp(tester);
    await tester.ensureVisible(find.text('Pinned'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pinned'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();

    expect(find.textContaining('₹12,000 in total'), findsOneWidget);
    final scroll = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Send ₹5,000 advance to Ramesh'), 200, scrollable: scroll);
    expect(find.textContaining('Possible Promises (1)'), findsOneWidget);

    // Add the draft Task to the calendar: re-check dialog, then the calendar draft.
    final add = find.widgetWithText(OutlinedButton, 'Add to calendar');
    expect(add, findsOneWidget);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text('Add to your calendar?'), findsOneWidget);
    // The dialog's button names what happens next.
    await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Add to calendar'), findsNothing);
    expect(api.running, isTrue, reason: 'protection restarts while the app is visible');

    // Transcript: English by default (a Sample call shows its own English
    // rewrite and is never sent), the words as said on Original.
    await tester.scrollUntilVisible(find.textContaining('English rewrite'), 200, scrollable: scroll);
    await tester.pumpAndSettle();
    expect(find.text('20 boxes ka total 12,000 rupaye padega, loading free.'), findsNothing);
    await tester.ensureVisible(find.text('Original'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    expect(find.textContaining('English rewrite'), findsNothing);
    expect(find.text('20 boxes ka total 12,000 rupaye padega, loading free.'), findsWidgets);
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.textContaining('English rewrite'), findsOneWidget);

    // Swap speakers from the menu: the advance becomes owed to the User.
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Swap speakers'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('Ramesh owes you'), scroll, dy: 200);
    expect(find.text('Ramesh owes you'), findsWidgets);
  });

  testWidgets('a citation opens Call detail at that moment', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Promises'));
    await tester.pumpAndSettle();
    // The row names Ramesh, so the chip says only when; the tooltip says who.
    final chip = find.byTooltip(RegExp(r'^Open the call with Ramesh at \d\d:\d\d$')).first;
    expect(
      find.descendant(of: chip, matching: find.textContaining(RegExp(r'^\d+ [A-Z][a-z]{2} · \d\d:\d\d$'))),
      findsOneWidget,
    );
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    final detail = tester.widget<CallDetailScreen>(find.byType(CallDetailScreen));
    expect(detail.seekToMs, isNotNull);
    // The cited turn sits below the lazily built part of the list: the screen
    // steps down until it is built, then scrolls it into view.
    final list = tester.state<ScrollableState>(
      find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first,
    );
    expect(list.position.pixels, greaterThan(0));
    final transcript = tester.getRect(find.text('TRANSCRIPT'));
    expect(transcript.top, lessThan(tester.view.physicalSize.height / tester.view.devicePixelRatio));
  });

  testWidgets('a missed call shows no Trust check, no duration and no "No recording"', (tester) async {
    await pumpApp(tester);
    final row = find.textContaining(' · Missed', findRichText: true);
    await dragUntilFound(tester, row, find.byType(Scrollable).first);
    await tester.ensureVisible(row.first);
    await tester.pumpAndSettle();
    await tester.tap(row.first);
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Missed · ')), findsOneWidget);
    expect(find.textContaining('0:00'), findsNothing);
    expect(find.text('TRUST CHECK'), findsNothing);
    expect(find.text('No recording'), findsNothing);
    expect(find.byTooltip('Pin: keep the audio past 30 days'), findsNothing, reason: 'no audio to keep');
    expectNoFakeWord(tester);
  });
}
