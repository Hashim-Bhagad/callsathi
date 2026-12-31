import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/settings/call_audio_tile.dart';
import 'package:callsathi/guard/call_audio.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

void main() {
  late FakePlatformApi api;
  late SharedPreferences prefs;

  Future<void> pump(WidgetTester tester, CallAudioState state, {bool on = false}) async {
    SharedPreferences.setMockInitialValues({if (on) CallAudio.prefKey: true});
    prefs = await SharedPreferences.getInstance();
    api = FakePlatformApi()..callAudio = state;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs), platformApiProvider.overrideWithValue(api)],
        child: themed(const CallAudioTile()),
      ),
    );
    await tester.pumpAndSettle();
    expectNoFakeWord(tester);
  }

  final row = find.text('Hear both voices without the speaker');
  bool isOn(WidgetTester tester) => tester.widget<Switch>(find.byKey(const Key('callAudioSwitch'))).value;

  testWidgets('off by default; the first tap turns it on and says what is missing', (tester) async {
    await pump(tester, CallAudioState.notInstalled);
    expect(isOn(tester), isFalse);
    expect(find.text('Needs the free Shizuku app'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(prefs.getBool(CallAudio.prefKey), isTrue);
    expect(isOn(tester), isTrue);
    expect(api.callAudioRequests, 0);
    expect(find.text('Install Shizuku to use this'), findsOneWidget);
  });

  for (final (state, text) in [
    (CallAudioState.notInstalled, 'Install Shizuku to use this'),
    (CallAudioState.notRunning, 'Open Shizuku and tap Start'),
    (CallAudioState.needsPermission, 'Allow CallSathi in Shizuku'),
  ]) {
    testWidgets('on and ${state.name}: a tap does the next step, and coming back reads it again', (tester) async {
      await pump(tester, state, on: true);
      expect(find.text(text), findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(api.callAudioRequests, 1);
      expect(isOn(tester), isTrue);

      api.callAudio = CallAudioState.ready;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Ready. After a call, CallSathi asks which voice is yours'), findsOneWidget);
    });
  }

  testWidgets('a known voice can be asked about again, with Undo', (tester) async {
    await pump(tester, CallAudioState.ready, on: true);
    final again = find.byKey(const Key('callSideTile'));
    expect(again, findsNothing);
    await CallAudio.setSide(prefs, CallerSide.right);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsOneWidget);
    await tester.tap(again);
    await tester.pumpAndSettle();
    expect(CallAudio.side(prefs), CallerSide.auto);
    expect(again, findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(CallAudio.side(prefs), CallerSide.right);
  });

  testWidgets('ready: a tap only flips the switch', (tester) async {
    await pump(tester, CallAudioState.ready, on: true);
    expect(find.text('Ready. After a call, CallSathi asks which voice is yours'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(isOn(tester), isFalse);
    expect(prefs.getBool(CallAudio.prefKey), isFalse);
    expect(api.callAudioRequests, 0);
  });

  testWidgets('not supported: it says so and cannot be turned on', (tester) async {
    await pump(tester, CallAudioState.unsupported);
    expect(find.text('Needs Android 12 or later'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(isOn(tester), isFalse);
    expect(prefs.getBool(CallAudio.prefKey), isNull);
  });
}
