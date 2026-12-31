import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/platform/voice_ask.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/ask.dart' show SpeechToEnglish, VoiceQuestion;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import 'helpers.dart';

/// Hands-free Ask (story 77) without a microphone, Sarvam or a speech engine.
class _ScriptedVoice extends VoiceAsk {
  _ScriptedVoice() : super(stt: _NoStt(), recorder: _NoRecorder(), tts: _NoTts());

  final _states = StreamController<VoiceAskState>.broadcast();
  final _auto = StreamController<void>.broadcast();
  VoiceAskState _now = VoiceAskState.idle;

  /// What the next [finish] hears.
  VoiceQuestion heard = const VoiceQuestion(english: '');

  /// Thrown by the next [start], for a missing microphone.
  Object? startProblem;
  final spoken = <String>[];

  void _set(VoiceAskState s) {
    _now = s;
    _states.add(s);
  }

  void hitTimeLimit() => _auto.add(null);

  @override
  Stream<VoiceAskState> get states => _states.stream;
  @override
  VoiceAskState get state => _now;
  @override
  Stream<void> get autoStopped => _auto.stream;

  @override
  Future<void> start() async {
    final p = startProblem;
    if (p != null) throw p;
    _set(VoiceAskState.listening);
  }

  Future<void>? finishGate;

  @override
  Future<VoiceQuestion> finish() async {
    if (_now != VoiceAskState.listening) return const VoiceQuestion(english: '');
    _set(VoiceAskState.translating);
    await (finishGate ?? Future<void>.delayed(Duration.zero));
    _set(VoiceAskState.idle);
    return heard;
  }

  @override
  Future<void> cancel() async {
    if (_now == VoiceAskState.listening) _set(VoiceAskState.idle);
  }

  @override
  Future<void> speak(String text) async {
    spoken.add(text);
    _set(VoiceAskState.speaking);
  }

  @override
  Future<void> stopSpeaking() async {
    if (_now == VoiceAskState.speaking) _set(VoiceAskState.idle);
  }

  @override
  Future<void> dispose() async {}
}

class _NoStt implements SpeechToEnglish {
  @override
  Future<VoiceQuestion> translate(Uint8List audio, {required String filename}) => throw UnimplementedError();
}

class _NoRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoTts implements FlutterTts {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A microphone that takes until [open] to start recording.
class _SlowMic implements AudioRecorder {
  final open = Completer<void>();
  final asked = Completer<void>();
  Future<bool>? permission;
  var starts = 0;
  var recording = false;

  @override
  Future<bool> hasPermission({bool request = true}) => permission ?? Future.value(true);

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    starts++;
    if (!asked.isCompleted) asked.complete();
    await open.future;
    recording = true;
  }

  @override
  Future<void> cancel() async => recording = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _ScriptedVoice voice;

  setUp(() => voice = _ScriptedVoice());

  Future<ProviderContainer> openAsk(WidgetTester tester) async {
    await pumpApp(
      tester,
      overrides: [
        askBackendProvider.overrideWith(
          (ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero),
        ),
        voiceAskAvailableProvider.overrideWithValue(true),
        voiceAskProvider.overrideWithValue(voice),
      ],
    );
    await openTab(tester, 'Ask');
    return ProviderScope.containerOf(tester.element(find.byKey(const Key('askVoice'))));
  }

  testWidgets('tap to listen, tap to send: the question is asked and the answer is read aloud', (tester) async {
    final container = await openAsk(tester);
    expect(find.byTooltip('Ask by voice'), findsOneWidget);

    await tester.tap(find.byKey(const Key('askVoice')));
    // Mid cross-fade the key still names one widget.
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const Key('askVoice')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(voice.state, VoiceAskState.listening);
    expect(find.byTooltip('Listening. Tap to send'), findsOneWidget);
    expect(find.text('Listening. Tap the mic to send'), findsOneWidget);

    voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?', sourceLanguage: 'hi-IN');
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();

    final turns = container.read(askControllerProvider);
    expect(turns, hasLength(1));
    expect(turns.single.question, 'What did the tile guy quote?');
    expect(turns.single.byVoice, isTrue);
    expect(turns.single.answer, isNotNull);
    expect(voice.spoken, [turns.single.answer!.speakable]);
    expect(find.byTooltip('Stop reading the answer'), findsOneWidget);

    // Tapping while it reads stops the reading.
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    expect(voice.state, VoiceAskState.idle);
    expect(find.byTooltip('Ask by voice'), findsOneWidget);
    expect(find.text('Raju ne kya promise kiya?'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('nothing heard, no microphone, and the 30 second limit', (tester) async {
    final container = await openAsk(tester);

    // Nothing heard: no question is asked, and the User is told plainly.
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider), isEmpty);
    expect(find.text("I didn't catch that. Tap the mic and try again."), findsOneWidget);
    // The message floats above the composer, so the mic it points at stays in reach.
    expect(
      tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first).bottom,
      lessThanOrEqualTo(tester.getRect(find.byKey(const Key('askField'))).top),
    );

    // No microphone permission.
    voice.startProblem = const VoiceAskProblem('CallSathi needs the microphone to hear your question.');
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    expect(voice.state, VoiceAskState.idle);
    expect(find.text('CallSathi needs the microphone to hear your question.'), findsOneWidget);

    // At the time limit the clip is sent as if the User had tapped.
    voice.startProblem = null;
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    voice.heard = const VoiceQuestion(english: 'When is Mehta ji paying?');
    voice.hitTimeLimit();
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider).map((t) => t.question), ['When is Mehta ji paying?']);
  });

  testWidgets('the 30 second limit on "Ask about this Person" sends the clip once, with the Ask tab open under it', (
    tester,
  ) async {
    final container = await openAsk(tester);
    await openTab(tester, 'People');
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();
    final askAbout = find.byKey(const Key('askAboutPerson'));
    await tester.ensureVisible(askAbout);
    await tester.pumpAndSettle();
    await tester.tap(askAbout);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('askVoice'), skipOffstage: false), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    expect(voice.state, VoiceAskState.listening);
    voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?');
    voice.hitTimeLimit();
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider).map((t) => t.question), ['What did the tile guy quote?']);
    expect(find.text("I didn't catch that. Tap the mic and try again."), findsNothing);
    expect(find.textContaining('Ramesh quoted ₹12,000'), findsOneWidget);
  });

  for (final (where, leave) in [
    ('another tab', (WidgetTester t) => openTab(t, 'Home')),
    (
      'Past questions',
      (WidgetTester t) async {
        await t.tap(find.byKey(const Key('askHistory')));
        await t.pumpAndSettle();
      },
    ),
  ]) {
    testWidgets('leaving Ask for $where stops listening, and nothing is asked', (tester) async {
      final container = await openAsk(tester);
      await tester.tap(find.byKey(const Key('askVoice')));
      await tester.pumpAndSettle();
      expect(voice.state, VoiceAskState.listening);
      voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?');
      await leave(tester);
      expect(voice.state, VoiceAskState.idle);
      voice.hitTimeLimit();
      await tester.pumpAndSettle();
      expect(container.read(askControllerProvider), isEmpty);
      expect(voice.spoken, isEmpty);
    });
  }

  testWidgets('the Ask tab stopped by leaving it does not send the clip of "Ask about this Person"', (tester) async {
    final container = await openAsk(tester);
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    final person = container.read(peopleProvider).firstWhere((p) => p.title.startsWith('Ramesh')).id;
    unawaited(container.read(routerProvider).push(Routes.askAbout(person)));
    await tester.pumpAndSettle();
    expect(voice.state, VoiceAskState.idle);

    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?');
    voice.hitTimeLimit();
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider).map((t) => t.question), ['What did the tile guy quote?']);
    expect(find.text("I didn't catch that. Tap the mic and try again."), findsNothing);
  });

  testWidgets('an answer being read aloud goes on after leaving Ask', (tester) async {
    await openAsk(tester);
    unawaited(voice.speak('Ramesh quoted 450.'));
    await tester.pumpAndSettle();
    await openTab(tester, 'Home');
    expect(voice.state, VoiceAskState.speaking);
  });

  testWidgets('leaving "Ask about this Person" while the 30 second clip is translating does not ask on the tab under it', (
    tester,
  ) async {
    final container = await openAsk(tester);
    await openTab(tester, 'People');
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();
    final askAbout = find.byKey(const Key('askAboutPerson'));
    await tester.ensureVisible(askAbout);
    await tester.pumpAndSettle();
    await tester.tap(askAbout);
    await tester.pumpAndSettle();

    final translating = Completer<void>();
    voice.finishGate = translating.future;
    voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?');
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    voice.hitTimeLimit();
    await tester.pump();
    expect(voice.state, VoiceAskState.translating);

    // Go Back while Sarvam is still translating: the pushed Ask screen leaves.
    await tester.pageBack();
    await tester.pumpAndSettle();
    translating.complete();
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider), isEmpty);
    expect(voice.spoken, isEmpty);
  });

  testWidgets('a question typed while the spoken one is worked out stays, and the spoken one is dropped', (tester) async {
    final container = await openAsk(tester);
    final translating = Completer<void>();
    voice.finishGate = translating.future;
    voice.heard = const VoiceQuestion(english: 'What did the tile guy quote?');
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('askVoice')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('askField')), 'When does the paint come?');
    await tester.pump();
    translating.complete();
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider), isEmpty);
    expect(find.text('When does the paint come?'), findsOneWidget);
    expect(voice.spoken, isEmpty);
  });

  group('the microphone', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    });

    test('leaving Ask while the microphone is still opening closes it again', () async {
      final mic = _SlowMic();
      final v = VoiceAsk(stt: _NoStt(), recorder: mic, tts: _NoTts());
      final starting = v.start();
      await mic.asked.future;
      // The mic button left the screen: Back, or a typed letter.
      await v.cancel();
      mic.open.complete();
      await starting;
      expect(mic.recording, isFalse);
      expect(v.state, VoiceAskState.idle);

      // The next tap listens as before, and leaving then stops it.
      await v.start();
      expect(mic.recording, isTrue);
      expect(v.state, VoiceAskState.listening);
      await v.cancel();
      expect(mic.recording, isFalse);
      expect(v.state, VoiceAskState.idle);
    });

    test('a tap while the microphone is opening does not open it twice, and listens', () async {
      final mic = _SlowMic();
      final v = VoiceAsk(stt: _NoStt(), recorder: mic, tts: _NoTts());
      final starting = v.start();
      await mic.asked.future;
      await v.cancel();
      final again = v.start();
      mic.open.complete();
      await Future.wait([starting, again]);
      expect(mic.starts, 1);
      expect(mic.recording, isTrue);
      expect(v.state, VoiceAskState.listening);
      await v.cancel();
    });

    test('leaving before the permission check returns never starts the recorder', () async {
      final gate = Completer<bool>();
      final mic = _SlowMic()..permission = gate.future;
      final v = VoiceAsk(stt: _NoStt(), recorder: mic, tts: _NoTts());
      final starting = v.start();
      await v.cancel();
      gate.complete(true);
      await starting;
      expect(mic.starts, 0);
      expect(mic.recording, isFalse);
      expect(v.state, VoiceAskState.idle);
    });
  });
}
