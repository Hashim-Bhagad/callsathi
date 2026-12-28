// Screenshots of every main screen at phone size, for looking at the UI
// without a device. Not a regression gate: regenerate them with
//
//   flutter test --update-goldens test/screenshots
//
// The images land in test/screenshots/goldens/. They use the real Geist
// fonts and Material icons (loaded below), not the Ahem test font.
@Tags(['screenshots'])
library;

import 'package:callsathi/app.dart';
import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart' show CallFilter;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/clock.dart' show pinAppClock;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/brain.dart' show AssistAnswer, AssistSource, LiveAssist, LiveAssistKind;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_fonts.dart' show loadAppFonts;
import '../helpers.dart' show openList, openTab;

/// 412 x 915 logical at 2.625: a common 1080p Android phone.
const _logical = Size(412, 915);
const _dpr = 2.625;

/// The phone surface. Animations off, so the pixel bars draw a still frame
/// and pumpAndSettle settles.
void _usePhone(WidgetTester tester) {
  tester.view.physicalSize = _logical * _dpr;
  tester.view.devicePixelRatio = _dpr;
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
  });
}

/// The whole app on the sample Memory, with the fake platform, as the
/// other widget tests use it.
Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  bool onboarded = true,
  FakePlatformApi? platform,
  List<Override> overrides = const [],
}) async {
  _usePhone(tester);
  SharedPreferences.setMockInitialValues({if (onboarded) 'onboarded': true});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        platformApiProvider.overrideWithValue(platform ?? FakePlatformApi()),
        askBackendProvider.overrideWith(
          (ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero),
        ),
        ...overrides,
      ],
      child: const CallSathiApp(),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
}

Future<void> _go(WidgetTester tester, ProviderContainer c, String location) async {
  c.read(routerProvider).push(location);
  await tester.pumpAndSettle();
}

Future<void> _shoot(String name) => expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));

/// One overlay widget on the page background, the way it floats over a call.
Widget _overlayStage(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildCallSathiTheme(),
  home: Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Align(alignment: Alignment.topCenter, child: child),
      ),
    ),
  ),
);

const _otp = TrustReason(
  code: 'credential_request',
  text: 'Asked for your OTP',
  quote: 'OTP bata dijiye',
  strong: true,
);
const _urgency = TrustReason(code: 'urgency', text: 'Rushing you to act now');
const _ai = TrustReason(code: 'ai_voice', text: 'The voice sounds AI-made. Many genuine businesses use AI voices');
// On Likely scam fusion drops the note (TrustReasons.aiVoice(withNote: false)).
const _aiBare = TrustReason(code: 'ai_voice', text: 'The voice sounds AI-made');

const _levels = {
  'looks_real': TrustState(level: TrustLevel.looksReal, meter: [0.05, 0.08, 0.06, 0.1]),
  'be_careful': TrustState(level: TrustLevel.beCareful, reasons: [_ai, _urgency], meter: [0.4, 0.6, 0.55, 0.7]),
  'likely_scam': TrustState(level: TrustLevel.likelyScam, reasons: [_otp, _aiBare], meter: [0.2, 0.8, 0.9, 0.7]),
};

/// Advances onboarding with each step's main button until [title] shows.
/// Fills empty text fields on the way, since some steps need a name.
Future<void> _onboardTo(WidgetTester tester, String title) async {
  for (var i = 0; i < 6 && find.text(title).evaluate().isEmpty; i++) {
    for (final field in find.byType(TextField).evaluate().toList()) {
      final w = field.widget as TextField;
      if ((w.controller?.text ?? '').isEmpty) await tester.enterText(find.byWidget(w), 'Asad');
    }
    await tester.pumpAndSettle();
    final buttons = find.byWidgetPredicate((w) => w is FilledButton && w.onPressed != null);
    if (buttons.evaluate().isEmpty) {
      // A step that needs a switch first (consent).
      final toggle = find.byType(SwitchListTile);
      if (toggle.evaluate().isEmpty) break;
      await tester.ensureVisible(toggle.first);
      await tester.tap(toggle.first);
      await tester.pumpAndSettle();
      continue;
    }
    await tester.ensureVisible(buttons.last);
    await tester.tap(buttons.last);
    await tester.pumpAndSettle();
  }
}

void main() {
  setUpAll(loadAppFonts);
  // Tue 15 Dec 2026, 14:30: the sample, the feed and the Promises all read
  // this clock, so the shots are the same on every run.
  setUpAll(() => pinAppClock(() => DateTime(2026, 12, 15, 14, 30)));
  tearDownAll(() => pinAppClock(null));

  group('onboarding', () {
    testWidgets('step 1', (tester) async {
      await _pumpApp(tester, onboarded: false);
      await _shoot('onboarding_1');
    });

    testWidgets('permissions step', (tester) async {
      await _pumpApp(tester, onboarded: false);
      await _onboardTo(tester, 'Permissions');
      await _shoot('onboarding_permissions');
    });
  });

  testWidgets('Home', (tester) async {
    await _pumpApp(tester);
    await _shoot('home');
  });

  testWidgets('To do', (tester) async {
    final c = await _pumpApp(tester);
    await _go(tester, c, Routes.toDo);
    await _shoot('to_do');
  });

  testWidgets('Calls feed', (tester) async {
    await _pumpApp(tester);
    await openTab(tester, 'Calls');
    await _shoot('calls_feed');
  });

  testWidgets('Call detail: the scam sample call', (tester) async {
    final c = await _pumpApp(tester);
    final scam = c.read(callsProvider(CallFilter.risky)).firstWhere((x) => x.trustLevel == TrustLevel.likelyScam);
    await _go(tester, c, Routes.call(scam.id));
    await _shoot('call_detail_scam');
  });

  testWidgets('Call detail: a business call', (tester) async {
    final c = await _pumpApp(tester);
    final business = c
        .read(callsProvider(CallFilter.all))
        .firstWhere((x) => x.recapDraft != null && x.summary.isNotEmpty && x.trustLevel == TrustLevel.looksReal);
    await _go(tester, c, Routes.call(business.id));
    await _shoot('call_detail_business');
  });

  testWidgets('Ask before a question', (tester) async {
    await _pumpApp(tester);
    await openTab(tester, 'Ask');
    await _shoot('ask_empty');
  });

  testWidgets('Ask with an answer', (tester) async {
    await _pumpApp(tester);
    await openTab(tester, 'Ask');
    await tester.enterText(find.byKey(const Key('askField')), 'What did the tile guy quote?');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pumpAndSettle();
    await _shoot('ask_answer');
  });

  testWidgets('Ask: "Which one do you mean?" with options', (tester) async {
    await _pumpApp(tester);
    await openTab(tester, 'Ask');
    await tester.enterText(find.byKey(const Key('askField')), 'What did the courier say?');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pumpAndSettle();
    await _shoot('ask_options');
  });

  testWidgets('Promises', (tester) async {
    await _pumpApp(tester);
    await openList(tester, 'Promises');
    await _shoot('promises');
  });

  testWidgets('People', (tester) async {
    await _pumpApp(tester);
    await openTab(tester, 'People');
    await _shoot('people');
  });

  testWidgets('Person', (tester) async {
    final c = await _pumpApp(tester);
    final people = c.read(peopleProvider);
    final person = people.firstWhere((p) => p.title.startsWith('Ramesh'), orElse: () => people.first);
    await _go(tester, c, Routes.person(person.id));
    await _shoot('person');
  });

  testWidgets('Notes', (tester) async {
    await _pumpApp(tester);
    await openList(tester, 'Notes');
    await _shoot('notes');
  });

  testWidgets('Notes: a Pitch Note as it shows on a call', (tester) async {
    await _pumpApp(tester);
    await openList(tester, 'Notes');
    await tester.tap(find.text('See it on a call').first);
    await tester.pumpAndSettle();
    await _shoot('notes_preview');
  });

  testWidgets('Settings', (tester) async {
    final c = await _pumpApp(tester);
    await _go(tester, c, Routes.settings);
    await _shoot('settings');
  });

  testWidgets('On-phone AI', (tester) async {
    final c = await _pumpApp(tester);
    await _go(tester, c, Routes.onPhoneAi);
    await _shoot('on_phone_ai');
  });

  group('Voice models', () {
    // The pair in use, measured on this phone.
    FakePlatformApi pairPhone() => FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(
        modelId: 'voiceguard-pair-v0.2-int8',
        executionProvider: 'CPU',
        msPerWindow: 3400,
      );

    testWidgets('the cards', (tester) async {
      final c = await _pumpApp(tester, platform: pairPhone());
      await _go(tester, c, Routes.voiceModels);
      await _shoot('voice_models');
    });

    testWidgets('the pair open, at its test bars', (tester) async {
      final c = await _pumpApp(tester, platform: pairPhone());
      await _go(tester, c, Routes.voiceModel('voiceguard-pair-v0.2-int8'));
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -560));
      await tester.pumpAndSettle();
      await _shoot('voice_models_pair_open');
    });

    testWidgets('the pair open, noise and parts', (tester) async {
      final c = await _pumpApp(tester, platform: pairPhone());
      await _go(tester, c, Routes.voiceModel('voiceguard-pair-v0.2-int8'));
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1450));
      await tester.pumpAndSettle();
      await _shoot('voice_models_pair_more');
    });
  });

  group('overlay', () {
    testWidgets('caption', (tester) async {
      _usePhone(tester);
      await tester.pumpWidget(
        _overlayStage(
          OverlayCaption(
            view: LiveCallView(trust: _levels['looks_real']!, streaming: true, speakerOn: true),
            assist: const LiveAssist(
              token: 't1',
              sequence: 1,
              kind: LiveAssistKind.tip,
              answer: AssistAnswer(
                source: AssistSource.word,
                text: 'Late 4 of the last 5 times',
                detail: 'Usually by 3 days',
              ),
            ),
            onDismiss: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shoot('overlay_caption');
    });

    testWidgets('a changed date, small and open', (tester) async {
      _usePhone(tester);
      final view = LiveCallView(trust: _levels['looks_real']!, streaming: true, speakerOn: true);
      final assist = LiveAssist(
        token: 't1',
        sequence: 1,
        kind: LiveAssistKind.tip,
        answer: AssistAnswer(
          source: AssistSource.changed,
          text: 'Last time: Friday 9 Jan',
          detail: 'Now: Monday 12 Jan. 3 days later.',
          heading: 'Deliver 20 boxes of tiles',
          sourceAtMs: DateTime(2026, 1, 2, 12).millisecondsSinceEpoch,
          callId: 9,
          atMs: 100,
        ),
      );
      await tester.pumpWidget(_overlayStage(OverlayCaption(view: view, assist: assist, onDismiss: () {})));
      await tester.pumpAndSettle();
      await _shoot('overlay_caption_changed');
      await tester.pumpWidget(
        _overlayStage(
          OverlayCard(
            view: view,
            now: () => DateTime(2026, 1, 7, 12),
            haptics: false,
            assist: assist,
            onAssistSource: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shoot('overlay_card_changed');
    });

    testWidgets('before you hang up, small and open', (tester) async {
      _usePhone(tester);
      final view = LiveCallView(trust: _levels['looks_real']!, streaming: true, speakerOn: true);
      const assist = LiveAssist(
        token: 't1',
        sequence: 1,
        kind: LiveAssistKind.tip,
        answer: AssistAnswer(
          source: AssistSource.closing,
          text: 'Before you hang up',
          lines: [
            'Said: ₹65 per kg · 200 kg · Monday 12 Jan',
            'Changed: rate was ₹60, date was Friday 9 Jan',
            'Ask about: GST, freight',
          ],
        ),
      );
      await tester.pumpWidget(_overlayStage(OverlayCaption(view: view, assist: assist, onDismiss: () {})));
      await tester.pumpAndSettle();
      await _shoot('overlay_caption_closing');
      await tester.pumpWidget(
        _overlayStage(OverlayCard(view: view, now: () => DateTime(2026, 1, 7, 12), haptics: false, assist: assist)),
      );
      await tester.pumpAndSettle();
      await _shoot('overlay_card_closing');
    });

    for (final MapEntry(key: name, value: trust) in _levels.entries) {
      testWidgets('pill at $name', (tester) async {
        _usePhone(tester);
        await tester.pumpWidget(
          _overlayStage(
            OverlayPill(view: LiveCallView(trust: trust, streaming: true, speakerOn: true), haptics: false),
          ),
        );
        await tester.pumpAndSettle();
        await _shoot('overlay_pill_$name');
      });

      testWidgets('card at $name', (tester) async {
        _usePhone(tester);
        final now = DateTime(2026, 12, 15, 12);
        await tester.pumpWidget(
          _overlayStage(
            OverlayCard(
              view: LiveCallView(trust: trust, streaming: true, speakerOn: true),
              now: () => now,
              haptics: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _shoot('overlay_card_$name');
      });
    }

    testWidgets('card with a pitch section and a Quick answer', (tester) async {
      _usePhone(tester);
      final now = DateTime(2026, 12, 15, 12);
      await tester.pumpWidget(
        _overlayStage(
          OverlayCard(
            view: const LiveCallView(
              trust: TrustState(level: TrustLevel.looksReal),
              streaming: true,
              speakerOn: true,
              pitchSectionId: 1,
              pitchHeading: 'Rates',
              pitchBody: 'Kajaria GVT 2x2: ₹48 per sq ft. Somany Duragres: ₹42 per sq ft, 10 year warranty.',
            ),
            now: () => now,
            haptics: false,
            quickAnswer: const QuickAnswerView(
              QuickAnswerState.answered,
              text: 'You told Ramesh ₹12,000 for 20 boxes, delivery by Friday.',
              source: 'Ramesh · 13 Dec · 00:09',
            ),
            onQuickAnswer: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _shoot('overlay_card_quick_answer');
    });
  });

  testWidgets('OTP shield', (tester) async {
    _usePhone(tester);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildCallSathiTheme(),
        home: OtpShield(onDismiss: () {}, haptics: false),
      ),
    );
    await tester.pumpAndSettle();
    await _shoot('otp_shield');
  });
}
