import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A phone-sized surface with animations disabled, so the pixel bars draw a
/// static frame and pumpAndSettle can settle.
Future<void> usePhone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.7;
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
  });
}

Future<(SharedPreferences, FakePlatformApi)> pumpApp(
  WidgetTester tester, {
  bool onboarded = true,
  FakePlatformApi? platform,
  List<Override> overrides = const [],
}) async {
  await usePhone(tester);
  SharedPreferences.setMockInitialValues({if (onboarded) 'onboarded': true});
  final prefs = await SharedPreferences.getInstance();
  final api = platform ?? FakePlatformApi();
  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      platformApiProvider.overrideWithValue(api),
      ...overrides,
    ],
    child: const CallSathiApp(),
  ));
  await tester.pumpAndSettle();
  return (prefs, api);
}

/// Wraps a single widget in the app theme.
Widget themed(Widget child) => MaterialApp(
      theme: buildCallSathiTheme(),
      home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: child)),
    );

/// Every string the tree shows (Text and RichText).
List<String> visibleStrings(WidgetTester tester) => [
      for (final w in tester.widgetList<RichText>(find.byType(RichText))) w.text.toPlainText(),
      for (final w in tester.widgetList<EditableText>(find.byType(EditableText))) w.controller.text,
    ];

void expectNoFakeWord(WidgetTester tester) {
  for (final s in visibleStrings(tester)) {
    expect(s.toLowerCase().contains('fake'), isFalse, reason: 'visible copy says "fake": $s');
    expect(s.contains('—'), isFalse, reason: 'visible copy has an em dash: $s');
  }
}

/// Drags [scrollable] until [finder] matches at least one widget. Unlike
/// `scrollUntilVisible`, it accepts several matches and never calls `.first`
/// on an empty finder. [dy] is negative to scroll down, positive to scroll up.
Future<void> dragUntilFound(WidgetTester tester, Finder finder, Finder scrollable, {double dy = -200}) async {
  for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
    await tester.drag(scrollable, Offset(0, dy));
    await tester.pump();
  }
}

/// Picks a tab in the bottom bar: Home, Calls, Ask or People.
Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)));
  await tester.pumpAndSettle();
}

/// The to-do count TalkBack reads on the Home tab, which shows it while
/// another tab is open.
Finder homeCount(int n) => find.descendant(
  of: find.byType(NavigationBar),
  matching: find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == '$n to do'),
);

/// Opens Promises, Inquiries or Notes from "Your lists" on Home.
Future<void> openList(WidgetTester tester, String name) async {
  await openTab(tester, 'Home');
  final row = find.byKey(Key('home$name'));
  await dragUntilFound(tester, row, find.byType(Scrollable).first);
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}
