// The pixel interaction language: every effect runs only while something is
// lit, stops on its own, never takes a tap, and holds still under reduced
// motion.
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/pixel/launch_intro.dart';
import 'package:callsathi/ui/pixel/pixel_field.dart';
import 'package:callsathi/ui/pixel/pixel_morph.dart';
import 'package:callsathi/ui/pixel/scroll_meter.dart';
import 'package:callsathi/ui/pixel/tap_burst.dart';
import 'package:callsathi/ui/pixel/verdict_stamp.dart';
import 'package:callsathi_core/callsathi_core.dart' show TrustLevel;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// One theme instance: a new one each pump would animate between them.
final _theme = buildCallSathiTheme();

/// The app's shape: the burst over every route, [body] on a Scaffold.
Widget _app(Widget body) => MaterialApp(
  theme: _theme,
  builder: (context, child) => TapBurst(child: child!),
  home: Scaffold(body: body),
);

void _reducedMotion(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

TapBurstState _burst(WidgetTester tester) => tester.state<TapBurstState>(find.byType(TapBurst));

void main() {
  group('Tap burst', () {
    testWidgets('a tap on a button bursts, the button still gets the tap, and the ticker stops', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _app(
          Center(
            child: FilledButton(onPressed: () => taps++, child: const Text('Go')),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(taps, 1, reason: 'the overlay never takes the tap');
      expect(_burst(tester).inFlight, isTrue);
      expect(tester.hasRunningAnimations, isTrue);

      await tester.pumpAndSettle();
      expect(_burst(tester).inFlight, isFalse);
      expect(tester.hasRunningAnimations, isFalse, reason: 'nothing animates once the pixels land');
    });

    testWidgets('a tap with the selection click haptic', (tester) async {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') calls.add(call.arguments as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(
        _app(
          Center(
            child: FilledButton(onPressed: () {}, child: const Text('Go')),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();
      expect(calls, contains('HapticFeedbackType.selectionClick'));
    });

    testWidgets('empty space, a disabled button and a drag throw nothing', (tester) async {
      await tester.pumpWidget(
        _app(
          ListView(
            children: [
              const SizedBox(height: 200),
              const Center(child: FilledButton(onPressed: null, child: Text('Off'))),
              for (var i = 0; i < 30; i++) ListTile(title: Text('Row $i'), onTap: () {}),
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

      await tester.drag(find.text('Row 2'), const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_burst(tester).inFlight, isFalse, reason: 'scrolling a list of rows is not a tap');
      await tester.pumpAndSettle();
    });

    testWidgets('a list row, a chip and a switch burst', (tester) async {
      var on = false;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, set) => Column(
              children: [
                ListTile(title: const Text('Row'), onTap: () {}),
                ActionChip(label: const Text('Chip'), onPressed: () {}),
                Switch(value: on, onChanged: (v) => set(() => on = v)),
              ],
            ),
          ),
        ),
      );
      for (final f in [find.text('Row'), find.text('Chip'), find.byType(Switch)]) {
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 16));
        expect(_burst(tester).inFlight, isTrue, reason: '$f');
        await tester.pumpAndSettle();
      }
      expect(on, isTrue);
    });

    testWidgets('reduced motion: no burst, no ticker, the tap still lands', (tester) async {
      _reducedMotion(tester);
      var taps = 0;
      await tester.pumpWidget(
        _app(
          Center(
            child: FilledButton(onPressed: () => taps++, child: const Text('Go')),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(taps, 1);
      expect(_burst(tester).inFlight, isFalse);
      expect(tester.hasRunningAnimations, isFalse);
    });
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

    testWidgets('reduced motion: the mark, still', (tester) async {
      _reducedMotion(tester);
      var done = 0;
      await tester.pumpWidget(_app(Center(child: PixelMorph(loop: true, onDone: () => done++))));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(done, 1);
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
    testWidgets('off unless main() turns it on', (tester) async {
      LaunchIntro.played = false;
      await tester.pumpWidget(_app(const LaunchIntro(enabled: false, child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
      expect(LaunchIntro.played, isFalse);
    });

    testWidgets('plays once, a tap skips it, then the app is there and nothing runs', (tester) async {
      LaunchIntro.played = false;
      await tester.pumpWidget(_app(const LaunchIntro(enabled: true, child: Text('App'))));
      expect(find.byType(PixelMorph), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(PixelMorph), findsNothing);
      expect(find.text('App'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);

      // Once per process.
      await tester.pumpWidget(_app(const LaunchIntro(enabled: true, key: Key('again'), child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
    });

    testWidgets('reduced motion never sees it', (tester) async {
      _reducedMotion(tester);
      LaunchIntro.played = false;
      await tester.pumpWidget(_app(const LaunchIntro(enabled: true, child: Text('App'))));
      expect(find.byType(PixelMorph), findsNothing);
      LaunchIntro.played = false;
    });
  });

  group('Pixel field and scroll meter', () {
    Widget field() => _app(
      PixelField(
        child: ScrollMeter(
          child: Scaffold(
            body: ListView(
              children: [
                const SizedBox(height: 300),
                FilledButton(onPressed: () {}, child: const Text('Go')),
                for (var i = 0; i < 60; i++) Text('Line $i'),
              ],
            ),
          ),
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

    testWidgets('scrolling shows the meter, which fades out and stops', (tester) async {
      await tester.pumpWidget(field());
      await tester.fling(find.text('Line 3'), const Offset(0, -400), 2000);
      await tester.pump(const Duration(milliseconds: 50));
      final meter = tester.state<ScrollMeterState>(find.byType(ScrollMeter));
      expect(meter.visible, isTrue);
      await tester.pumpAndSettle();
      expect(meter.visible, isFalse);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduced motion: no field, no meter', (tester) async {
      _reducedMotion(tester);
      await tester.pumpWidget(field());
      await tester.tapAt(const Offset(200, 120));
      await tester.fling(find.text('Line 3'), const Offset(0, -400), 2000);
      await tester.pump(const Duration(milliseconds: 50));
      expect(fieldState(tester).litCells, 0);
      expect(tester.state<ScrollMeterState>(find.byType(ScrollMeter)).visible, isFalse);
      await tester.pumpAndSettle();
    });
  });

  group('Verdict stamp', () {
    testWidgets('fills, stamps once and stops', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.likelyScam, seed: 3)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final s = tester.state<VerdictStampState>(find.byType(VerdictStamp));
      expect(s.done, isFalse);
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(s.done, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('no verdict: nothing drawn, nothing ticking', (tester) async {
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.checking)));
      await tester.pump();
      expect(tester.getSize(find.byType(VerdictStamp)).height, 0);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduced motion draws it stamped, still', (tester) async {
      _reducedMotion(tester);
      await tester.pumpWidget(_app(const VerdictStamp(level: TrustLevel.looksReal)));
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
