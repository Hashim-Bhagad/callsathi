import 'package:callsathi/features/debug/debug_screen.dart';
import 'package:callsathi/features/memory/notes_screen.dart';
import 'package:callsathi/features/memory/people_screen.dart';
import 'package:callsathi/features/settings/on_phone_ai_screen.dart';
import 'package:callsathi/features/settings/settings_screen.dart';
import 'package:callsathi/guard/call_audio.dart';
import 'package:callsathi/guard/mic_capture.dart' show MicInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  testWidgets('Promises: You owe first, next due first, possible-clash banner', (tester) async {
    await pumpApp(tester);
    await openList(tester, 'Promises');
    expect(find.textContaining('Possible clash'), findsOneWidget);
    expect(find.textContaining('Mehta ji, Probably: Sunita'), findsOneWidget);
    expect(find.text('Send ₹5,000 advance to Ramesh'), findsOneWidget);
    await tester.tap(find.textContaining('Owed to you ('));
    await tester.pumpAndSettle();
    expect(find.text('Pay ₹8,000'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('People, Person and Notes', (tester) async {
    await pumpApp(tester);
    await openTab(tester, 'People');
    expect(find.byType(PeopleScreen), findsOneWidget);
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();
    expect(find.text('Saved contact'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Ramesh gives 5% off on 50 boxes or more.'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete this Person'));
    await tester.pumpAndSettle();
    expect(find.textContaining('dialer keeps its own copy'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Ramesh, tile supplier'), findsNothing);

    expect(find.byType(PeopleScreen), findsOneWidget);
    await openList(tester, 'Notes');
    expect(find.byType(NotesScreen), findsOneWidget);
    expect(find.text('Tile pitch'), findsOneWidget);
    expect(find.byKey(const Key('notesPitchModeSwitch')), findsOneWidget);
  });

  testWidgets('Settings, On-phone AI, and Debug behind a long-press', (tester) async {
    final (prefs, _) = await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Call protection'), findsWidgets);
    final onPhoneAi = find.widgetWithText(ListTile, 'On-phone AI');
    await tester.scrollUntilVisible(onPhoneAi, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(onPhoneAi);
    await tester.pumpAndSettle();
    await tester.tap(onPhoneAi);
    await tester.pumpAndSettle();
    expect(find.byType(OnPhoneAiScreen), findsOneWidget);
    expect(find.text('Runs on the CPU.'), findsOneWidget);
    // Ids and the cipher are folded under Technical details.
    await tester.scrollUntilVisible(find.byKey(const Key('technicalDetails')), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Technical details'));
    await tester.pumpAndSettle();
    expect(find.text('aasist-l-indic-v0.1'), findsOneWidget);
    expect(find.text('SQLite3 Multiple Ciphers 2.7.1'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    final version = find.byKey(const Key('versionLine'));
    await tester.scrollUntilVisible(version, 200, scrollable: find.byType(Scrollable).first);
    await tester.longPress(version);
    await tester.pumpAndSettle();
    expect(find.byType(DebugScreen), findsOneWidget);
    expect(find.textContaining('windows'), findsWidgets);
    final mic = find.byKey(const Key('nativeMicSwitch'));
    expect(find.textContaining('Next call: record plugin'), findsOneWidget);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    await prefs.reload();
    expect(prefs.getBool(MicInput.prefKey), isTrue);
    expect(find.textContaining('Next call: Android AudioRecord'), findsOneWidget);
    expect(find.textContaining('Active mic: off'), findsOneWidget);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    await prefs.reload();
    expect(prefs.getBool(MicInput.prefKey), isFalse);
    expect(find.textContaining('Next call: record plugin'), findsOneWidget);
    // Only with call audio on.
    final sides = find.byKey(const Key('callAudioSideButtons'));
    expect(sides, findsNothing);
    await prefs.setBool(CallAudio.prefKey, true);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    expect(find.textContaining('Next call: call audio if ready, else Android AudioRecord'), findsOneWidget);
    expect(find.textContaining('Last call: no clear sound check'), findsOneWidget);
    await tester.tap(find.descendant(of: sides, matching: find.text('Right')));
    await tester.pumpAndSettle();
    expect(CallAudio.side(prefs), CallerSide.right);
    // The labelled sample's job queue shows while Memory is empty.
    await tester.scrollUntilVisible(find.text('match_recording'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('match_recording'), findsOneWidget);
    final seed = find.text('Seed sample Memory');
    await tester.scrollUntilVisible(seed, -200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(seed);
    await tester.pumpAndSettle();
    await tester.tap(seed);
    await tester.pumpAndSettle();
    expect(find.textContaining('Every item is labelled Sample.'), findsOneWidget);
    expectNoFakeWord(tester);
  });
}
