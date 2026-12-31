import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart' as ja;
import 'package:material_ui/material_ui.dart';

import '../platform/audio_vault.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'common.dart' show BusyMark;
import 'format.dart';

class _AudioSession {
  _AudioSession(this.source);
  final String source;
  final player = ja.AudioPlayer();
  final released = Completer<void>();
  bool closed = false;

  void close() {
    if (closed) return;
    closed = true;
    unawaited(player.dispose().catchError((Object _) {}).whenComplete(released.complete));
  }
}

/// Owns the just_audio player for a call page so playback and seeks survive
/// when [CallAudioPlayer] scrolls out of the list's viewport or has not been
/// built yet.
class CallAudioController extends ChangeNotifier {
  _AudioSession? _session;
  String? _error;

  /// Decrypting and opening the audio: Play waits, and a seek asked for in
  /// the meantime (a citation chip or tapped line) is kept for when it is ready.
  bool _loading = false;
  ({int ms, bool play})? _pendingSeek;

  bool get loading => _loading;
  String? get error => _error;
  ja.AudioPlayer? get _player => _session?.player;

  /// Opens [source] (a file path or a content:// URI). With [seekToMs]
  /// (opened from a citation chip) it seeks to that moment minus 1 s and
  /// starts playing (SPEC story 67), unless [autoplay] is off.
  void open(String source, {int? seekToMs, bool autoplay = true}) {
    _session?.close();
    final session = _AudioSession(source);
    _session = session;
    _loading = true;
    _error = null;
    _pendingSeek = seekToMs == null ? null : (ms: seekToMs, play: autoplay);
    notifyListeners();
    unawaited(_load(session));
  }

  /// Stops playback and releases any decrypted temporary file.
  void close() {
    if (_session == null) return;
    _session!.close();
    _session = null;
    _loading = false;
    _error = null;
    _pendingSeek = null;
    notifyListeners();
  }

  /// Jumps to 1 s before [ms] and plays unless [play] is false.
  Future<void> seekTo(int ms, {bool play = true}) async {
    final session = _session;
    if (session == null || _error != null) return;
    if (_loading) {
      _pendingSeek = (ms: ms, play: play);
      return;
    }
    await _seek(session, ms, play: play);
  }

  Future<void> _load(_AudioSession session) async {
    try {
      await AudioVault.device.withPlaintext(session.source, (plain) async {
        if (session.closed) return;
        final uri = plain.contains('://') ? Uri.parse(plain) : Uri.file(plain);
        await session.player.setAudioSource(ja.AudioSource.uri(uri));
        if (session.closed) return;
        _loading = false;
        notifyListeners();
        final pending = _pendingSeek;
        _pendingSeek = null;
        if (pending != null) await _seek(session, pending.ms, play: pending.play);
        await session.released.future;
      });
    } on AudioIntegrityException {
      _fail(session, "This call's audio can't be unlocked. The file is damaged or its key is gone.");
    } on PathNotFoundException {
      _fail(session, "This call's audio can't be played. It may have been deleted.");
    } on FileSystemException {
      _fail(session, "This call's audio can't be played. The phone may be out of space.");
    } on Object {
      _fail(session, "This call's audio can't be played.");
    }
  }

  void _fail(_AudioSession session, String message) {
    if (session.closed) return;
    _loading = false;
    _pendingSeek = null;
    _error = message;
    notifyListeners();
  }

  Future<void> _seek(_AudioSession session, int ms, {required bool play}) async {
    await session.player.seek(Duration(milliseconds: (ms - 1000).clamp(0, 1 << 31)));
    if (play && !session.closed) unawaited(session.player.play());
  }

  @override
  void dispose() {
    _session?.close();
    _session = null;
    super.dispose();
  }
}

/// Draws the controls for a [CallAudioController].
class CallAudioPlayer extends StatelessWidget {
  const CallAudioPlayer({super.key, required this.controller});
  final CallAudioController controller;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.error != null) return Text(controller.error!, style: Theme.of(context).textTheme.bodyMedium);
        final player = controller._player;
        if (player == null) return const SizedBox.shrink();
        return StreamBuilder<Duration?>(
          stream: player.durationStream,
          initialData: player.duration,
          builder: (context, durSnap) {
            final total = durSnap.data ?? Duration.zero;
            return StreamBuilder<Duration>(
              stream: player.positionStream,
              initialData: player.position,
              builder: (context, posSnap) {
                final pos = posSnap.data ?? Duration.zero;
                final max = total.inMilliseconds.toDouble();
                return Row(
                  children: [
                    StreamBuilder<ja.PlayerState>(
                      stream: player.playerStateStream,
                      initialData: player.playerState,
                      builder: (context, s) {
                        // At the end just_audio stays "playing" with nothing to
                        // play, so the button offers to play the call again.
                        final done = s.data?.processingState == ja.ProcessingState.completed;
                        final playing = (s.data?.playing ?? false) && !done;
                        if (controller.loading) {
                          return IconButton.filledTonal(
                            key: const Key('audioLoading'),
                            tooltip: 'Opening the audio',
                            onPressed: null,
                            icon: const BusyMark(size: 20),
                          );
                        }
                        return IconButton.filledTonal(
                          tooltip: done ? 'Play again' : (playing ? 'Pause' : 'Play'),
                          icon: Icon(done ? Icons.replay : (playing ? Icons.pause : Icons.play_arrow)),
                          onPressed: () {
                            if (playing) {
                              unawaited(player.pause());
                            } else {
                              if (done) unawaited(player.seek(Duration.zero));
                              unawaited(player.play());
                            }
                          },
                        );
                      },
                    ),
                    Expanded(
                      // TalkBack reads where in the call it is ("02:14 of 04:12"),
                      // not a percentage.
                      child: Semantics(
                        label: 'Audio position',
                        child: Slider(
                          value: max == 0 ? 0 : pos.inMilliseconds.clamp(0, max).toDouble(),
                          max: max == 0 ? 1 : max,
                          semanticFormatterCallback: (v) =>
                              '${formatOffset(v.round())} of ${formatOffset(total.inMilliseconds)}',
                          onChanged: max == 0 ? null : (v) => player.seek(Duration(milliseconds: v.round())),
                        ),
                      ),
                    ),
                    Text('${formatOffset(pos.inMilliseconds)} / ${formatOffset(total.inMilliseconds)}', style: mono),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
