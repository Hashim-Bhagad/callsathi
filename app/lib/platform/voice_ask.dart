/// Hands-free Ask (SPEC story 77, FINAL_PLAN "Voice questions"): the User
/// holds the mic and speaks a question in any language; Sarvam returns it in
/// English (saaras:v4, translate mode, up to 30 s); the answer is read aloud
/// with the phone's own text-to-speech engine.
///
/// Uses the standard `record` (AAC in an .m4a file) and `flutter_tts`
/// packages. Nothing is kept: the cache file is removed before upload.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart' show SpeechToEnglish, VoiceQuestion, maxVoiceClip;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../data/api_keys.dart';
import '../data/cloud_clients.dart';

enum VoiceAskState { idle, listening, translating, speaking }

/// Why a voice question did not start or did not return a question.
class VoiceAskProblem implements Exception {
  const VoiceAskProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

class VoiceAsk {
  VoiceAsk({required this.stt, AudioRecorder? recorder, FlutterTts? tts, this.maxClip = maxVoiceClip})
    : _recorder = recorder ?? AudioRecorder(),
      _tts = tts ?? FlutterTts();

  final SpeechToEnglish stt;
  final AudioRecorder _recorder;
  final FlutterTts _tts;

  /// Sarvam's sync endpoint accepts at most 30 s; recording stops there.
  final Duration maxClip;

  final _state = StreamController<VoiceAskState>.broadcast();
  VoiceAskState _now = VoiceAskState.idle;
  Timer? _limit;
  String? _path;
  bool _ttsReady = false;

  /// Bumped by every [speak] and [stopSpeaking]: a [speak] still setting up
  /// the engine when a newer call came does not start talking.
  int _speech = 0;

  Stream<VoiceAskState> get states => _state.stream;
  VoiceAskState get state => _now;

  /// Fires when the 30 s limit stopped the recording, so the screen can
  /// send the clip as if the User had let go.
  final _autoStopped = StreamController<void>.broadcast();
  Stream<void> get autoStopped => _autoStopped.stream;

  void _set(VoiceAskState s) {
    _now = s;
    if (!_state.isClosed) _state.add(s);
  }

  /// The [start] still opening the microphone, and whether its recording is
  /// still wanted: a [cancel] in that gap closes the microphone once it is
  /// open, unless [start] was called again by then.
  Future<void>? _opening;
  bool _wanted = false;

  /// Starts listening. Throws [VoiceAskProblem] without microphone access.
  Future<void> start() async {
    _wanted = true;
    while (_wanted && _now != VoiceAskState.listening) {
      final pending = _opening;
      if (pending != null) {
        await pending;
        continue;
      }
      final run = _open();
      _opening = run;
      try {
        await run;
      } finally {
        if (identical(_opening, run)) _opening = null;
      }
      break;
    }
  }

  Future<void> _open() async {
    await stopSpeaking();
    if (!_wanted || _now == VoiceAskState.listening) return;
    if (!await _recorder.hasPermission()) {
      if (!_wanted) return;
      throw const VoiceAskProblem('CallSathi needs the microphone to hear your question.');
    }
    if (!_wanted) return;
    final dir = await getTemporaryDirectory();
    if (!_wanted) return;
    final path = '${dir.path}/ask_${DateTime.now().millisecondsSinceEpoch}.m4a';
    try {
      await _recorder.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 16000, numChannels: 1, bitRate: 32000),
        path: path,
      );
    } catch (_) {
      await _removeQuestion(path);
      rethrow;
    }
    if (!_wanted || _state.isClosed) {
      try {
        await _recorder.cancel();
      } finally {
        await _removeQuestion(path);
      }
      return;
    }
    _path = path;
    _set(VoiceAskState.listening);
    _limit = Timer(maxClip - const Duration(milliseconds: 300), () {
      if (_now == VoiceAskState.listening && !_autoStopped.isClosed) _autoStopped.add(null);
    });
  }

  /// Stops listening and returns the question in English. An empty
  /// question means nothing was heard.
  Future<VoiceQuestion> finish() async {
    _limit?.cancel();
    if (_now != VoiceAskState.listening) return const VoiceQuestion(english: '');
    final path = _path;
    _path = null;
    _set(VoiceAskState.translating);
    try {
      final Uint8List bytes;
      try {
        await _recorder.stop();
        if (path == null) return const VoiceQuestion(english: '');
        bytes = await File(path).readAsBytes();
      } finally {
        await _removeQuestion(path);
      }
      // Under ~0.3 s of AAC is a tap, not a question.
      if (bytes.length < 2500) return const VoiceQuestion(english: '');
      return await stt.translate(bytes, filename: 'question.m4a');
    } finally {
      _set(VoiceAskState.idle);
    }
  }

  Future<void> _removeQuestion(String? path) async {
    if (path == null) return;
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already removed by record, or retried by the startup sweep.
    }
  }

  /// Stops listening and throws the clip away.
  Future<void> cancel() async {
    _wanted = false;
    _limit?.cancel();
    if (_now == VoiceAskState.listening) {
      final path = _path;
      _path = null;
      try {
        await _recorder.cancel();
      } finally {
        await _removeQuestion(path);
        _set(VoiceAskState.idle);
      }
    }
  }

  /// Reads [text] aloud in Indian English. Returns when it is done or stopped.
  /// Anything still being read is stopped first, so the engine never keeps
  /// reading an older answer behind this one.
  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    final mine = ++_speech;
    if (!_ttsReady) {
      await _tts.awaitSpeakCompletion(true);
      if (await _tts.isLanguageAvailable('en-IN') == true) {
        await _tts.setLanguage('en-IN');
      }
      await _tts.setSpeechRate(0.5);
      _ttsReady = true;
    }
    // Stopped (or replaced) while the engine was being set up.
    if (mine != _speech) return;
    if (_talking > 0 || _now == VoiceAskState.speaking) {
      await _tts.stop();
      if (mine != _speech) return;
    }
    _set(VoiceAskState.speaking);
    _talking++;
    try {
      await _tts.speak(text);
    } finally {
      _talking--;
      if (mine == _speech && _talking == 0 && _now == VoiceAskState.speaking) _set(VoiceAskState.idle);
    }
  }

  /// [speak] calls the engine has not finished yet.
  int _talking = 0;

  /// Stops what is being read, and a [speak] that has not started talking
  /// yet. Reaches the engine whenever anything may be playing.
  Future<void> stopSpeaking() async {
    final stop = ++_speech;
    if (_now != VoiceAskState.speaking && _talking == 0) return;
    await _tts.stop();
    // A newer answer may have started while the engine stopped.
    if (stop == _speech && _now == VoiceAskState.speaking) _set(VoiceAskState.idle);
  }

  Future<void> dispose() async {
    _speech++;
    _limit?.cancel();
    await cancel();
    await _tts.stop();
    await _recorder.dispose();
    await _state.close();
    await _autoStopped.close();
  }
}

/// Hands-free Ask needs the Sarvam key; without it the mic button is hidden.
final voiceAskAvailableProvider = Provider<bool>((ref) => ApiKeys.hasSarvam);

final voiceAskProvider = Provider<VoiceAsk>((ref) {
  final client = CloudClients.sarvamTranslate();
  final v = VoiceAsk(stt: client);
  ref.onDispose(() {
    unawaited(v.dispose());
    client.close();
  });
  return v;
});
