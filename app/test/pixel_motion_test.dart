// The pixel interaction language: every effect runs only while something is
// lit, stops on its own, never takes a tap, and holds still under the motion
// gate (reduced motion, a screen reader, battery saver, a call under way).
// The burst is for commitment actions only, no tap buzzes, the launch intro
// is full once and short after, the sonar lives on empty states, and the
// verdict stamp plays once per call.
import 'package:callsathi/data/providers.dart' show ProfileKeys;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/theme/tokens.dart';
import 'package:callsathi/ui/common.dart';
import 'package:callsathi/ui/motion_gate.dart';
import 'package:callsathi/ui/pixel/launch_intro.dart';
import 'package:callsathi/ui/pixel/pixel_field.dart';
import 'package:callsathi/ui/pixel/pixel_morph.dart';
import 'package:callsathi/ui/pixel/tap_burst.dart';
import 'package:callsathi/ui/pixel/verdict_stamp.dart';
import 'package:callsathi/ui/pixel_voice_bars.dart';
import 'package:callsathi_core/callsathi_core.dart' show TrustLevel;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// One theme instance: a new one each pump would animate between them.
final _theme = buildCallSathiTheme();

/// The app's shape: the burst over every route, [body] on a Scaffold.
/// [gate] closes the motion gate (battery saver or a call under way).
Widget _app(Widget body, {bool gate = false}) => MaterialApp(
  theme: _theme,
  builder: (context, child) => motionGateForTest(reduced: gate, child: TapBurst(child: child!)),
  home: Scaffold(body: body),
);

void _reducedMotion(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

/// Records every haptic the app asks for.
List<String> _haptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') calls.add('${call.arguments}');
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

TapBurstState _burst(WidgetTester tester) => tester.state<TapBurstState>(find.byType(TapBurst));

Widget _commit(VoidCallback? onPressed, [String label = 'Save']) =>
    Center(child: CommitBurst(child: FilledButton(onPressed: onPressed, child: Text(label))));

void main() {
  group('Motion gate', () {
    testWidgets('reduced motion, a screen reader, or the gate (battery saver, a call) hold the effects', (tester) async {
      bool? reduced;
      Widget probe() => Builder(
        builder: (context) {
          reduced = reducedEffects(context);
          return const SizedBox();
        },
      );
      await tester.pumpWidget(_app(probe()));
      expect(reduced, isFalse);
      await tester.pumpWidget(_app(probe(), gate: true));
      expect(reduced, isTrue);

      tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpWidget(_app(probe()));
      expect(reduced, isTrue);
    });

    testWidgets('battery saver and a call under way close the gate; it reads false when the phone cannot say', (
      tester,
    ) async {
      bool? reduced;
      Future<void> pump(FakePlatformApi api, {bool call = false}) async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              platformApiProvider.overrideWithValue(api),
              callUnderWayProvider.overrideWithValue(call),
            ],
            child: MaterialApp(
              builder: (context, child) => MotionGate(child: child!),
              home: Builder(
                builder: (context) {
                  reduced = reducedEffects(context);
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
      }

      await pump(FakePlatformApi());
      expect(reduced, isFalse);
      await pump(FakePlatformApi()..powerSave = true);
      expect(reduced, isTrue, reason: 'battery saver');
      await pump(FakePlatformApi(), call: true);
      expect(reduced, isTrue, reason: 'a call under way');
      await pump(_ThrowingPowerApi());
      expect(reduced, isFalse, reason: 'unknown battery saver counts as off');
    });

    test('rows answer a press with the pressed colour, not a ripple or a scale', () {
      expect(_theme.highlightColor, Palette.pressed);
      expect(Palette.pressed, Palette.ink3);
    });
  });

  group('Tap burst', () {
    testWidgets('a commitment button bursts, still gets the tap, and the ticker stops', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_app(_commit(() => taps++)));
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(taps, 1, reason: 'the overlay never takes the tap');
      expect(_burst(tester).inFlight, isTrue);
      expect(tester.hasRunningAnimations, isTrue);

      await tester.pumpAndSettle();
      expect(_burst(tester).inFlight, isFalse);
      expect(tester.hasRunningAnimations, isFalse, reason: 'nothing animates once the pixels land');
    });

    testWidgets('the screen primary action is a commitment action', (tester) async {
      await tester.pumpWidget(_app(PrimaryAction(label: 'Start call protection', onPressed: () {})));
      await tester.tap(find.text('Start call protection'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_burst(tester).inFlight, isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('rows, chips, switches, tabs and plain buttons do not burst', (tester) async {
      var on = false;
      var rows = 0;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, set) => Column(
              children: [
                ListTile(title: const Text('Row'), onTap: () => rows++),
                ActionChip(label: const Text('Chip'), onPressed: () {}),
                Switch(value: on, onChanged: (v) => set(() => on = v)),
                OutlinedButton(onPressed: () {}, child: const Text('Plain')),
                NavigationBar(
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.call), label: 'Calls'),
                    NavigationDestination(icon: Icon(Icons.search), label: 'Memory'),
                  ],
                  onDestinationSelected: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      for (final f in [find.text('Row'), find.text('Chip'), find.byType(Switch), find.text('Plain'), find.text('Memory')]) {
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 16));
        expect(_burst(tester).inFlight, isFalse, reason: '$f');
        await tester.pumpAndSettle();
      }
      expect(on, isTrue);
      expect(rows, 1);
    });

    testWidgets('a row is not scaled when pressed', (tester) async {
      await tester.pumpWidget(_app(ListTile(title: const Text('Row'), onTap: () {})));
      final gesture = await tester.startGesture(tester.getCenter(find.text('Row')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.ancestor(of: find.text('Row'), matching: find.byType(PressScale)), findsNothing);
      expect(find.ancestor(of: find.text('Row'), matching: find.byType(AnimatedScale)), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('no tap buzzes, commitment or not', (tester) async {
      final haptics = _haptics(tester);
      await tester.pumpWidget(
        _app(
          Column(
            children: [
              _commit(() {}),
              ListTile(title: const Text('Row'), onTap: () {}),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Save'));
      await tester.tap(find.text('Row'));
      await tester.pumpAndSettle();
      expect(haptics, isEmpty);
    });

    testWidgets('empty space, a disabled commitment button and a drag throw nothing', (tester) async {
      await tester.pumpWidget(
        _app(
          ListView(
            children: [
              const SizedBox(height: 200),
              _commit(null, 'Off'),
              for (var i = 0; i < 30; i++) CommitBurst(child: TextButton(onPressed: () {}, child: Text('Save $i'))),
            ],
          ),
        ),
      );
      await tester.tapAt(const Offset(20, 40));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_burst(tester).inFlight, isFalse);

      await tester.tap(find.text('Off'), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_burst(tester).inFlight, isFalse);

      await tester.drag(find.text('Save 2'), const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_burst(tester).inFlight, isFalse, reason: 'scrolling is not a tap');
      await tester.pumpAndSettle();
    });

    for (final (name, setUp) in <(String, Future<void> Function(WidgetTester))>[
      ('reduced motion', (t) async => _reducedMotion(t)),
      ('the gate', (t) async {}),
    ]) {
      testWidgets('$name: no burst, no ticker, the tap still lands', (tester) async {
        await setUp(tester);
        var taps = 0;
        await tester.pumpWidget(_app(_commit(() => taps++), gate: name == 'the gate'));
        await tester.tap(find.text('Save'));
        await tester.pump(const Duration(milliseconds: 16));
        expect(taps, 1);
        expect(_burst(tester).inFlight, isFalse);
        expect(tester.hasRunningAnimations, isFalse);
      });
    }
  });

  group('Pixel morph', () {
    testWidgets('played once: meter, shield, mark, then onDone and it stops', (tester) async {
      final phases = <MorphPhase>[];
      var done = 0;
      await tester.pumpWidget(
        _app(
          Center(
            child: PixelMorph(size: 132, onPhase: phases.add, onDone: () => done++),
          ),
        ),
      );
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(phases, [MorphPhase.wave, MorphPhase.shield, MorphPhase.mark]);
      expect(done, 1);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a loader keeps going only while shown', (tester) async {
      await tester.pumpWidget(_app(const Center(child: PixelMorph(size: 72, loop: true))));
      await tester.pump(const Duration(seconds: 5));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(_app(const SizedBox()));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a loader holds still on the mark after a minute', (tester) async {
      await tester.pumpWidget(_app(const Center(child: PixelMorph(size: 72, loop: true))));
      for (var i = 0; i < 62; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduced motion, the gate, or still: the mark, still', (tester) async {
      _reducedMotion(tester);
      var done = 0;
      await tester.pumpWidget(_app(Center(child: PixelMorph(loop: true, onDone: () => done++))));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(done, 1);
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();

      await tester.pumpWidget(_app(const Center(child: PixelMorph(key: Key('gated'), loop: true)), gate: true));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pumpWidget(_app(const Center(child: PixelMorph(key: Key('still'), still: true))));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });

    test('the grids hold the three shapes', () {
      for (final n in [9, 21]) {
        final g = MorphGrid.of(n);
        expect(g.shield.where((v) => v == 1).length, greaterThan(n * n ~/ 3), reason: 'shield $n');
        expect(g.mark.where((v) => v == 5).length, n == 9 ? 10 : 40, reason: 'the amber arc, $n');
        expect(g.mark.where((v) => v >= 1 && v <= 4).length, n == 9 ? 10 : 40, reason: 'the four bars, $n');
      }
      expect(MorphGrid.of(21).shield.contains(2), isTrue, reason: 'the check mark is cut out');
    });
  });

  group('Launch intro', () {
    setUp(() => LaunchIntro.played = false);
    tearDown(() => LaunchIntro.played = false);

    testWidgets('off unless main() turns it on', (tester) async {
      await tester.pumpWidget(_app(const LaunchIntro(mode: LaunchIntroMode.none, child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
      expect(LaunchIntro.played, isFalse);
    });

    testWidgets('full: plays the morph, says it was shown, a tap skips it, then nothing runs', (tester) async {
      var shown = 0;
      await tester.pumpWidget(
        _app(LaunchIntro(mode: LaunchIntroMode.full, onFullShown: () => shown++, child: const Text('App'))),
      );
      expect(find.byType(PixelMorph), findsOneWidget);
      expect(shown, 1);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(PixelMorph), findsNothing);
      expect(find.text('App'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);

      // Once per process.
      await tester.pumpWidget(_app(const LaunchIntro(mode: LaunchIntroMode.full, key: Key('again'), child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
    });

    testWidgets('short: the still mark, then the app in under 700 ms', (tester) async {
      var shown = 0;
      await tester.pumpWidget(
        _app(LaunchIntro(mode: LaunchIntroMode.short, onFullShown: () => shown++, child: const Text('App'))),
      );
      expect(find.byType(PixelMorph), findsOneWidget);
      expect(tester.widget<PixelMorph>(find.byType(PixelMorph)).still, isTrue);
      var elapsed = Duration.zero;
      while (find.byType(PixelMorph).evaluate().isNotEmpty || tester.hasRunningAnimations) {
        await tester.pump(const Duration(milliseconds: 16));
        elapsed += const Duration(milliseconds: 16);
        if (elapsed > const Duration(seconds: 3)) break;
      }
      expect(elapsed, lessThanOrEqualTo(LaunchIntro.shortBudget));
      expect(find.text('App'), findsOneWidget);
      expect(shown, 0, reason: 'only the full intro counts as seen');
    });

    testWidgets('reduced motion and the gate never see it', (tester) async {
      await tester.pumpWidget(_app(const LaunchIntro(mode: LaunchIntroMode.full, child: Text('App')), gate: true));
      expect(find.byType(PixelMorph), findsNothing);
      LaunchIntro.played = false;
      _reducedMotion(tester);
      await tester.pumpWidget(_app(const LaunchIntro(mode: LaunchIntroMode.short, key: Key('r'), child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
    });

    test('cold start: full only the very first time, short after, none on a link or with battery saver', () async {
      Future<LaunchIntroMode> mode(Map<String, Object> values, {bool linked = false, bool saver = false}) async {
        SharedPreferences.setMockInitialValues(values);
        final prefs = await SharedPreferences.getInstance();
        return LaunchIntro.coldStartMode(prefs, linked: linked, powerSave: () async => saver);
      }

      expect(await mode({}), LaunchIntroMode.full);
      expect(await mode({LaunchIntro.seenKey: true}), LaunchIntroMode.short);
      expect(await mode({ProfileKeys.onboarded: true}), LaunchIntroMode.short);
      expect(await mode({}, linked: true), LaunchIntroMode.none, reason: 'a notification or widget tap');
      expect(await mode({ProfileKeys.onboarded: true}, linked: true), LaunchIntroMode.none);
      expect(await mode({}, saver: true), LaunchIntroMode.none, reason: 'battery saver');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(
        await LaunchIntro.coldStartMode(prefs, linked: false, powerSave: () async => throw PlatformException(code: 'x')),
        LaunchIntroMode.full,
        reason: 'battery saver unknown counts as off',
      );
    });
  });

  group('Pixel field (empty states only)', () {
    Widget field() => _app(
      PixelField(
        child: ListView(
          children: [
            const SizedBox(height: 300),
            FilledButton(onPressed: () {}, child: const Text('Go')),
            for (var i = 0; i < 60; i++) Text('Line $i'),
          ],
        ),
      ),
    );
    PixelFieldState fieldState(WidgetTester tester) => tester.state<PixelFieldState>(find.byType(PixelField));

    testWidgets('a tap on empty space pings, then the field goes dark and stops', (tester) async {
      await tester.pumpWidget(field());
      await tester.tapAt(const Offset(200, 120));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fieldState(tester).pings, 2, reason: 'a ping and its echo');
      expect(fieldState(tester).litCells, greaterThan(0));
      await tester.pumpAndSettle();
      expect(fieldState(tester).litCells, 0);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a tap on a control does not ping, and the control gets it', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _app(
          PixelField(
            child: Center(
              child: FilledButton(onPressed: () => taps++, child: const Text('Go')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(taps, 1);
      expect(fieldState(tester).pings, 0);
      await tester.pumpAndSettle();
    });

    testWidgets('only an empty state that asks for it carries the field, and it fits inside a list', (tester) async {
      await tester.pumpWidget(
        _app(
          ListView(
            children: const [
              EmptyState(title: 'No Notes yet', sonar: true),
              EmptyState(title: 'Could not load'),
            ],
          ),
        ),
      );
      expect(find.byType(PixelField), findsOneWidget);
      expect(find.ancestor(of: find.text('No Notes yet'), matching: find.byType(PixelField)), findsOneWidget);
      await tester.tapAt(tester.getCenter(find.text('No Notes yet')) + const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fieldState(tester).pings, 2);
      await tester.pumpAndSettle();
    });

    testWidgets('reduced motion or the gate: no field', (tester) async {
      await tester.pumpWidget(
        _app(const PixelField(child: SizedBox.expand()), gate: true),
      );
      await tester.tapAt(const Offset(200, 120));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fieldState(tester).litCells, 0);
      expect(fieldState(tester).pings, 0);
      _reducedMotion(tester);
      await tester.pumpWidget(field());
      await tester.tapAt(const Offset(200, 120));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fieldState(tester).litCells, 0);
      await tester.pumpAndSettle();
    });
  });

  group('Verdict stamp', () {
    setUp(VerdictStamp.resetPlayed);

    testWidgets('fills, stamps once and stops, with no haptic', (tester) async {
      final haptics = _haptics(tester);
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.likelyScam, seed: 3)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final s = tester.state<VerdictStampState>(find.byType(VerdictStamp));
      expect(s.done, isFalse);
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(s.done, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
      expect(haptics, isEmpty);
    });

    testWidgets('once per call: coming back to the call shows it stamped and still', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.likelyScam, callId: 42)));
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();

      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pumpWidget(_app(const VerdictStamp(key: Key('back'), level: TrustLevel.likelyScam, callId: 42)));
      await tester.pump();
      expect(tester.state<VerdictStampState>(find.byType(VerdictStamp)).done, isTrue);
      expect(tester.hasRunningAnimations, isFalse);

      // Another call still plays.
      await tester.pumpWidget(_app(const VerdictStamp(key: Key('other'), level: TrustLevel.looksReal, callId: 7)));
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('no verdict: nothing drawn, nothing ticking', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.checking)));
      await tester.pump();
      expect(tester.getSize(find.byType(VerdictStamp)).height, 0);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduced motion or the gate draws it stamped, still', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.looksReal), gate: true));
      await tester.pump();
      expect(tester.state<VerdictStampState>(find.byType(VerdictStamp)).done, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
      _reducedMotion(tester);
      await tester.pumpWidget(_app(const VerdictStamp(key: Key('r'), level: TrustLevel.looksReal)));
      await tester.pump();
      expect(tester.state<VerdictStampState>(find.byType(VerdictStamp)).done, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('waits until it is scrolled into view', (tester) async {
      await tester.pumpWidget(
        _app(
          ListView(
            children: const [
              SizedBox(height: 700),
              VerdictStamp(level: TrustLevel.beCareful),
              SizedBox(height: 900),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      final s = tester.state<VerdictStampState>(find.byType(VerdictStamp, skipOffstage: false));
      expect(s.done, isFalse, reason: 'off screen, it has not played');
      expect(tester.hasRunningAnimations, isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(s.done, isTrue);
    });

    testWidgets('interrupted mid-stamp by the motion gate finishes stamped once the gate opens', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.looksReal, callId: 99), gate: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final s = tester.state<VerdictStampState>(find.byType(VerdictStamp));
      expect(s.done, isFalse);

      // A call starts ringing (gate closes mid-animation), then ends (gate opens).
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.looksReal, callId: 99), gate: true));
      await tester.pump();
      expect(s.done, isTrue);
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.looksReal, callId: 99), gate: false));
      await tester.pump();
      expect(s.done, isTrue, reason: 'must not stay half-drawn in amber after the call');
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('Pixel voice bars', () {
    int tick(WidgetTester tester) =>
        (tester.widget<CustomPaint>(find.byType(CustomPaint).last).painter! as PixelBarsPainter).tick.value;

    testWidgets('step at 10 Hz on screen, and not at all under TickerMode(enabled: false)', (tester) async {
      Widget bars({required bool enabled}) => Directionality(
        textDirection: TextDirection.ltr,
        child: TickerMode(enabled: enabled, child: const Center(child: PixelVoiceBars())),
      );
      await tester.pumpWidget(bars(enabled: true));
      final start = tick(tester);
      await tester.pump(const Duration(milliseconds: 550));
      expect(tick(tester) - start, 5);

      await tester.pumpWidget(bars(enabled: false));
      final hidden = tick(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(tick(tester), hidden, reason: 'offstage (IndexedStack, a tab left): no steps, no frames');

      await tester.pumpWidget(bars(enabled: true));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tick(tester), greaterThan(hidden), reason: 'back on screen, it moves again');
      await tester.pumpWidget(const SizedBox());
    });

    test('a low reading keeps the one-cell listening floor; no reading uses the idle wave', () {
      int lit(double v) => PixelBarsPainter.litCells(levels: [v], i: 0, bars: 1, rows: 5, t: 0, rigid: true);
      expect(lit(0.02), 0);
      expect(PixelBarsPainter.listeningFloor(levels: const [0.02], lit: lit(0.02)), isTrue);
      expect(PixelBarsPainter.listeningFloor(levels: const [0.6], lit: lit(0.6)), isFalse);
      expect(PixelBarsPainter.listeningFloor(levels: const [], lit: 0), isFalse, reason: 'the idle wave lights its own');
    });
  });

  testWidgets('the effects are left out of semantics', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        const PixelField(
          child: Column(
            children: [
              VerdictStamp(level: TrustLevel.likelyScam),
              PixelMorph(size: 40, semanticLabel: 'Working'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Working'), findsOneWidget, reason: 'a loader says what it means');
    expectNoFakeWord(tester);
    handle.dispose();
  });
}

class _ThrowingPowerApi extends FakePlatformApi {
  @override
  Future<bool> isPowerSaveMode() async => throw PlatformException(code: 'unavailable');
}
