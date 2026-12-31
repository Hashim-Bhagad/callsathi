// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';

import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/call_audio_player.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

class _FakePlayer extends AudioPlayerPlatform {
  _FakePlayer(super.id);

  static const duration = Duration(minutes: 5);
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final seeks = <Duration>[];
  String? loadedUri;
  Duration position = Duration.zero;
  bool playing = false;
  bool disposed = false;

  void _emit(ProcessingStateMessage state) {
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: state,
        updateTime: DateTime.now(),
        updatePosition: position,
        bufferedPosition: duration,
        duration: duration,
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final msg = request.audioSourceMessage;
    if (msg is ConcatenatingAudioSourceMessage && msg.children.isNotEmpty) {
      final first = msg.children.first;
      if (first is UriAudioSourceMessage) loadedUri = first.uri;
    }
    _emit(ProcessingStateMessage.loading);
    _emit(ProcessingStateMessage.ready);
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    playing = true;
    _emit(ProcessingStateMessage.ready);
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    playing = false;
    _emit(ProcessingStateMessage.ready);
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    position = request.position ?? Duration.zero;
    seeks.add(position);
    _emit(ProcessingStateMessage.ready);
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async => SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async => SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async => SetShuffleModeResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    disposed = true;
    playing = false;
    await _events.close();
    return DisposeResponse();
  }
}

class _FakeJustAudio extends JustAudioPlatform {
  final players = <_FakePlayer>[];

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final p = _FakePlayer(request.id);
    players.add(p);
    return p;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    for (final p in players) {
      if (p.id == request.id && !p.disposed) {
        await p.dispose(DisposeRequest());
      }
    }
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async {
    for (final p in players) {
      if (!p.disposed) await p.dispose(DisposeRequest());
    }
    return DisposeAllPlayersResponse();
  }
}

MemoryDatabase _longCallDb({bool withInquiry = false, bool withProofClip = false}) {
  final db = MemoryDatabase.inMemory();
  db.db.execute(
    "INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Ramesh Tiles', 'saved', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919820011111', 1)");
  final summary = jsonEncode(
    withInquiry
        ? List.generate(8, (i) => 'Summary point $i about the kitchen tiles quote, quantities and delivery dates.')
        : ['Long call about tiles and delivery.'],
  );
  final recap = withInquiry
      ? List.generate(10, (i) => 'Recap line $i covering quantities, rates, and delivery schedule.').join('\n')
      : null;
  db.db.execute(
    'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, '
    "ingest_state, audio_path, summary_en, recap_draft, trust_level) "
    "VALUES (1, 1, 'k1', '+919820011111', 'in', 1766000000000, 1766000300000, 300, "
    "'indexed', 'content://callsathi/test/1', ?, ?, 'looks_real')",
    [summary, recap],
  );
  for (var i = 0; i < 45; i++) {
    db.db.execute(
      'INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) '
      'VALUES (1, ?, ?, ?, ?, ?, ?)',
      [
        i,
        i.isEven ? '1' : '0',
        i.isEven ? 'other' : 'user',
        i * 5000 + 2000,
        i * 5000 + 6000,
        'Transcript line $i discussing tiles rate and delivery schedule in detail.',
      ],
    );
  }
  if (withInquiry) {
    db.db.execute(
      'INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) VALUES (1, ?, ?, 0, 0)',
      [
        jsonEncode({
          'want': {'text': 'Kitchen floor tiles for 800 sq ft', 'turn_idx': 2},
          'budget': {'text': 'Around 45000 rupees', 'turn_idx': 5},
          'when': {'text': 'By next Tuesday afternoon', 'turn_idx': 8},
          'location': {'text': 'Indiranagar 12th Main', 'turn_idx': 10},
          'next_step': {'text': 'Send sample photos and final price today', 'turn_idx': 12},
        }),
        'inquiry:v1@test',
      ],
    );
    for (var i = 0; i < 6; i++) {
      db.db.execute(
        'INSERT INTO promise(call_id, person_id, owed_by, what, amount_paise, turn_idx, status, confidence, extraction_key) '
        "VALUES (1, 1, 'other', ?, ?, ?, 'open', 0.9, ?)",
        ['Deliver batch $i of tiles to the site on time', 1000000 + i * 100000, i, 'p$i'],
      );
    }
  }
  if (withProofClip) {
    db.db.execute(
      'INSERT INTO proof_clip(id, call_id, t_start_ms, t_end_ms, quote_original, file_path, pinned, created_at) '
      "VALUES (1, 1, 202000, 206000, 'Final rate locked at sixty two per sq ft', 'content://callsathi/clip/1', 1, 0)",
    );
  }
  return db;
}

void _stubAudioSession(WidgetTester tester) {
  const session = MethodChannel('com.ryanheise.audio_session');
  const android = MethodChannel('com.ryanheise.android_audio_manager');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(session, (call) async => null);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, (call) async => true);
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(session, null);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(android, null);
  });
}

/// Flushes both just_audio's real-zone plugin futures and FakeAsync stream updates.
Future<void> _settleAudio(WidgetTester tester) async {
  await tester.pumpAndSettle();
  for (var i = 0; i < 6; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  await tester.pumpAndSettle();
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

Finder get _page => find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first;

void main() {
  late JustAudioPlatform previousPlatform;
  late _FakeJustAudio audio;

  setUp(() {
    previousPlatform = JustAudioPlatform.instance;
    audio = _FakeJustAudio();
    JustAudioPlatform.instance = audio;
  });

  tearDown(() {
    JustAudioPlatform.instance = previousPlatform;
  });

  testWidgets('opening a citation far down a long transcript seeks and plays even after the player scrolls off screen', (
    tester,
  ) async {
    _stubAudioSession(tester);
    final db = _longCallDb();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = _container(tester);

    // Turn 40 starts at 202000 ms (far below the Audio section).
    c.read(routerProvider).push(Routes.call(1, atMs: 202000));
    await _settleAudio(tester);

    expect(find.textContaining('Transcript line 40'), findsOneWidget);
    expect(find.byType(CallAudioPlayer), findsNothing, reason: 'player widget scrolled off the top of the list');
    expect(audio.players, hasLength(1));
    final p = audio.players.single;
    expect(p.disposed, isFalse);
    expect(p.loadedUri, 'content://callsathi/test/1');
    expect(p.seeks, contains(const Duration(milliseconds: 201000)));
    expect(p.playing, isTrue);

    // Leaving the call page disposes the player cleanly.
    c.read(routerProvider).pop();
    await _settleAudio(tester);
    expect(p.disposed, isTrue);
  });

  testWidgets('citation opened with autoplay off seeks without playing', (tester) async {
    _stubAudioSession(tester);
    final db = _longCallDb();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = _container(tester);

    c.read(routerProvider).push('/calls/1?at=202000');
    await _settleAudio(tester);

    final p = audio.players.single;
    expect(p.disposed, isFalse);
    expect(p.seeks, contains(const Duration(milliseconds: 201000)));
    expect(p.playing, isFalse);
  });

  testWidgets('audio keeps playing when scrolled off screen, and transcript lines and Proof clips still play', (
    tester,
  ) async {
    _stubAudioSession(tester);
    final db = _longCallDb(withProofClip: true);
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = _container(tester);

    c.read(routerProvider).push(Routes.call(1));
    await _settleAudio(tester);

    // Start playback from the player widget.
    await dragUntilFound(tester, find.byType(CallAudioPlayer), _page);
    await tester.ensureVisible(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play'));
    await _settleAudio(tester);

    final p = audio.players.single;
    expect(p.playing, isTrue);

    // Scroll far down so CallAudioPlayer is unmounted from the viewport.
    final line35 = find.textContaining('Transcript line 35');
    await dragUntilFound(tester, line35, _page, dy: -400);
    await tester.ensureVisible(line35);
    await tester.pumpAndSettle();
    expect(find.byType(CallAudioPlayer), findsNothing);
    expect(p.disposed, isFalse);
    expect(p.playing, isTrue, reason: 'scrolling down must not stop playback');

    // Tapping a transcript line while the player widget is off screen seeks and plays.
    await tester.tap(line35);
    await _settleAudio(tester);
    // Turn 35 starts at 35 * 5000 + 2000 = 177000 ms.
    expect(p.seeks.last, const Duration(milliseconds: 177000));
    expect(p.playing, isTrue);

    // Long-pressing a line and choosing "Play from here" also works off screen.
    final line36 = find.textContaining('Transcript line 36');
    await tester.ensureVisible(line36);
    await tester.pumpAndSettle();
    await tester.longPress(line36);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play from here'));
    await _settleAudio(tester);
    // Turn 36 starts at 36 * 5000 + 2000 = 182000 ms.
    expect(p.seeks.last, const Duration(milliseconds: 182000));
    expect(p.playing, isTrue);

    // Tapping a Proof clip below the whole transcript seeks and plays.
    final clip = find.text('"Final rate locked at sixty two per sq ft"');
    await dragUntilFound(tester, clip, _page, dy: -400);
    expect(find.byType(CallAudioPlayer), findsNothing);
    await tester.ensureVisible(clip);
    await tester.pumpAndSettle();
    await tester.tap(clip);
    await _settleAudio(tester);
    expect(p.seeks.last, const Duration(milliseconds: 202000));
    expect(p.playing, isTrue);

    // Scrolling back up shows the live playing state (Pause button, not Play).
    await dragUntilFound(tester, find.byType(CallAudioPlayer), _page, dy: 500);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('audio deleted while the page is open stops the player', (tester) async {
    _stubAudioSession(tester);
    final db = _longCallDb();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = _container(tester);
    c.read(routerProvider).push(Routes.call(1));
    await _settleAudio(tester);
    await dragUntilFound(tester, find.byType(CallAudioPlayer), _page);
    expect(audio.players.single.disposed, isFalse);

    db.db.execute('UPDATE call SET audio_path = NULL WHERE id = 1');
    c.read(memoryActionsProvider).refresh();
    await _settleAudio(tester);
    expect(audio.players.single.disposed, isTrue);
    expect(find.text('No audio kept for this call.'), findsOneWidget);
  });

  testWidgets('tapping an inquiry evidence line plays even when the Audio section has not been built yet', (
    tester,
  ) async {
    _stubAudioSession(tester);
    final db = _longCallDb(withInquiry: true);
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = _container(tester);

    c.read(routerProvider).push(Routes.call(1));
    await _settleAudio(tester);

    // The inquiry card, long summary, promises and recap push Audio far below
    // the initial viewport and cache extent, so CallAudioPlayer is never built.
    expect(find.byType(CallAudioPlayer), findsNothing);

    // Turn 2 starts at 2 * 5000 + 2000 = 12000 ms; inquiry seeks 1 s earlier.
    await tester.tap(find.text('Kitchen floor tiles for 800 sq ft'));
    await _settleAudio(tester);

    expect(audio.players, hasLength(1));
    final p = audio.players.single;
    expect(p.disposed, isFalse);
    expect(p.seeks, contains(const Duration(milliseconds: 11000)));
    expect(p.playing, isTrue);
  });
}
