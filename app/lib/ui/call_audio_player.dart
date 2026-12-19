import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart' as ja;
import 'package:material_ui/material_ui.dart';

import '../platform/audio_vault.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'common.dart' show BusyMark;
import 'format.dart';

/// Plays a call's audio (a file path or a content:// URI) with just_audio.
/// With [seekToMs] (opened from a citation chip) it seeks to that moment
/// minus 1 s and starts playing (SPEC story 67: "plays from that moment"),
/// unless [autoplay] is off.
class CallAudioPlayer extends StatefulWidget {
  const CallAudioPlayer({super.key, required this.source, this.seekToMs, this.autoplay = true, this.controller});
  final String source;
  final int? seekToMs;
  final bool autoplay;
  final CallAudioController? controller;

  @override
  State<CallAudioPlayer> createState() => _CallAudioPlayerState();
}

/// Lets the transcript jump the player to a turn.
class CallAudioController {
  _CallAudioPlayerState? _state;
  Future<void> seekTo(int ms, {bool play = true}) async => _state?._seek(ms, play: play);
}

class _CallAudioPlayerState extends State<CallAudioPlayer> {
  final _player = ja.AudioPlayer();
  final _released = Completer<void>();
  String? _error;

  /// Decrypting and opening the audio: Play waits, and a seek asked for in
  /// the meantime (a tapped transcript line) is kept for when it is ready.
  bool _loading = true;
  ({int ms, bool play})? _pendingSeek;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    if (widget.seekToMs != null) _pendingSeek = (ms: widget.seekToMs!, play: widget.autoplay);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CallAudioPlayer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._state == this) old.controller?._state = null;
      widget.controller?._state = this;
    }
    if (widget.seekToMs != null && widget.seekToMs != old.seekToMs) {
      unawaited(_seek(widget.seekToMs!, play: widget.autoplay));
    }
  }

  Future<void> _load() async {
    try {
      await AudioVault.device.withPlaintext(widget.source, (plain) async {
        if (!mounted) return;
        final uri = plain.contains('://') ? Uri.parse(plain) : Uri.file(plain);
        await _player.setAudioSource(ja.AudioSource.uri(uri));
        if (!mounted) return;
        setState(() => _loading = false);
        final pending = _pendingSeek;
        _pendingSeek = null;
        if (pending != null) await _seek(pending.ms, play: pending.play);
        await _released.future;
      });
    } on AudioIntegrityException {
      if (mounted) setState(() => _error = "This call's audio can't be unlocked. The file is damaged or its key is gone.");
    } on PathNotFoundException {
      if (mounted) setState(() => _error = "This call's audio can't be played. It may have been deleted.");
    } on FileSystemException {
      if (mounted) setState(() => _error = "This call's audio can't be played. The phone may be out of space.");
    } on Object {
      if (mounted) setState(() => _error = "This call's audio can't be played.");
    }
  }

  Future<void> _seek(int ms, {required bool play}) async {
    if (_loading) {
      _pendingSeek = (ms: ms, play: play);
      return;
    }
    await _player.seek(Duration(milliseconds: (ms - 1000).clamp(0, 1 << 31)));
    if (play) unawaited(_player.play());
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    unawaited(_player.dispose().whenComplete(_released.complete));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    if (_error != null) return Text(_error!, style: Theme.of(context).textTheme.bodyMedium);
    return StreamBuilder<Duration?>(
      stream: _player.durationStream,
      builder: (context, durSnap) {
        final total = durSnap.data ?? Duration.zero;
        return StreamBuilder<Duration>(
          stream: _player.positionStream,
          builder: (context, posSnap) {
            final pos = posSnap.data ?? Duration.zero;
            final max = total.inMilliseconds.toDouble();
            return Row(
              children: [
                StreamBuilder<ja.PlayerState>(
                  stream: _player.playerStateStream,
                  builder: (context, s) {
                    // At the end just_audio stays "playing" with nothing to
                    // play, so the button offers to play the call again.
                    final done = s.data?.processingState == ja.ProcessingState.completed;
                    final playing = (s.data?.playing ?? false) && !done;
                    if (_loading) {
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
                          unawaited(_player.pause());
                        } else {
                          if (done) unawaited(_player.seek(Duration.zero));
                          unawaited(_player.play());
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
                      onChanged: max == 0 ? null : (v) => _player.seek(Duration(milliseconds: v.round())),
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
  }
}
