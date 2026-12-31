/// A private voice in the User's earbuds during a call.
///
/// When a tip or a local answer carries one short sentence
/// ([AssistAnswer.spoken]), it is spoken into the earbuds or headset only,
/// and the same tip shows on the overlay. The native side
/// (`EarVoice.kt`) checks the real audio route just before each sentence
/// and refuses on the loudspeaker, on the plain earpiece and on any doubt,
/// so the Other party never hears it. The voice runs on the phone (an
/// installed voice that needs no network), so the sentence never leaves it.
///
/// Rules, per call:
/// - Only with "Speak in my earbuds" on (off by default).
/// - At most one sentence every [EarVoice.gap]; a new one is dropped, never
///   queued.
/// - Never the same sentence twice.
/// - Tips and answers stay silent while the Trust level is Be careful or
///   higher (the overlay hides them then too). The first Likely scam says
///   [EarVoice.scamLine] once, whatever the gap.
/// - Nothing for a replay.
/// - Stops when the slot clears, when the call ends and on a privacy change.
///   The scam warning is said in full unless the call ends or privacy changes.
///
/// Errors never reach the call path. Never logs the sentence.
library;

import 'dart:async';

import 'package:callsathi_core/brain.dart' show LiveAssist, LiveAssistKind;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the native side did with one sentence.
enum EarVoiceResult {
  /// Started in the earbuds or headset.
  spoken,

  /// No call on earbuds or a headset right now: nothing was said.
  noHeadset,

  /// No speech engine, no bridge, or an error: nothing was said.
  unavailable,
}

/// The native voice. Tests use a stand-in.
abstract interface class EarVoicePort {
  Future<EarVoiceResult> speak(String text);
  Future<void> stop();
}

/// [EarVoicePort] over the app's native `EarVoice.kt`, attached to the
/// Guard engine.
class ChannelEarVoice implements EarVoicePort {
  const ChannelEarVoice();

  static const _channel = MethodChannel('com.callsathi.app/ear_voice');

  @override
  Future<EarVoiceResult> speak(String text) async {
    try {
      final r = await _channel.invokeMethod<String>('speak', {'text': text});
      return EarVoiceResult.values.where((v) => v.name == r).firstOrNull ?? EarVoiceResult.unavailable;
    } on Object {
      // An engine without the bridge, or the platform said no.
      return EarVoiceResult.unavailable;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object {
      // Nothing to stop.
    }
  }
}

/// Decides what is said, and when. One per Guard.
class EarVoice {
  EarVoice({
    this.port = const ChannelEarVoice(),
    Clock clock = const SystemClock(),
    Future<bool> Function()? enabled,
    Log log = const NullLog(),
  }) : _clock = clock, // ignore: prefer_initializing_formals
       _enabled = enabled ?? EarVoiceSettings.read,
       _log = log; // ignore: prefer_initializing_formals

  final EarVoicePort port;
  final Clock _clock;
  final Future<bool> Function() _enabled;
  final Log _log;

  /// At most one sentence in this long.
  static const gap = Duration(seconds: 15);

  /// Said once per call when it first reaches Likely scam.
  static const scamLine = 'Careful. This looks like a scam call.';

  /// The longest sentence sent to the speech engine.
  static const maxLength = 200;

  static const _tag = 'EarVoice';

  String? _token;
  TrustLevel _level = TrustLevel.checking;
  bool _scamSaid = false;
  final _said = <String>{};
  int? _lastAtMs;

  /// A sentence is on its way to the native side.
  bool _busy = false;

  /// Bumped on every stop, so a sentence still on its way is not said.
  int _epoch = 0;

  /// A frame of the call [token] (the trust view the overlay gets).
  void onView(String? token, LiveCallView view) {
    try {
      if (token == null || view.replay) return;
      _enter(token);
      final before = _level;
      _level = view.trust.level;
      // A tip being said when a warning comes up stops at once.
      if (before.rank < TrustLevel.beCareful.rank &&
          _level.rank >= TrustLevel.beCareful.rank &&
          (_busy || _lastAtMs != null)) {
        stop();
      }
      if (_level == TrustLevel.likelyScam && !_scamSaid) {
        _scamSaid = true;
        _say(scamLine, bypass: true);
      }
    } on Object catch (e) {
      _log.log(_tag, LogLevel.warn, 'view failed: ${e.runtimeType}');
    }
  }

  /// An assist for the overlay slot.
  void onAssist(LiveAssist a) {
    try {
      if (a.replay) return;
      if (a.kind == LiveAssistKind.clear) {
        // Under a warning the slot has nothing playing (its tip stopped when
        // the warning came up), so only the scam warning could be cut off.
        if (a.token == _token && _level.rank < TrustLevel.beCareful.rank) stop();
        return;
      }
      if (a.kind != LiveAssistKind.tip && a.kind != LiveAssistKind.answer) return;
      _enter(a.token);
      // The overlay hides tips and answers under a warning: so does the voice.
      if (_level.rank >= TrustLevel.beCareful.rank) return;
      final text = _clean(a.answer?.spoken);
      if (text == null) return;
      _say(text);
    } on Object catch (e) {
      _log.log(_tag, LogLevel.warn, 'assist failed: ${e.runtimeType}');
    }
  }

  /// The call ended, or a privacy change: stop at once.
  void stop() {
    _epoch++;
    _busy = false;
    unawaited(_safe(port.stop));
  }

  /// A new call token starts from nothing.
  void _enter(String token) {
    if (token == _token) return;
    if (_token != null) stop();
    _token = token;
    _level = TrustLevel.checking;
    _scamSaid = false;
    _said.clear();
    _lastAtMs = null;
  }

  static String? _clean(String? s) {
    if (s == null) return null;
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty || t.length > maxLength) return null;
    return t;
  }

  void _say(String text, {bool bypass = false}) {
    if (!bypass) {
      if (_busy || _said.contains(text)) return;
      final last = _lastAtMs;
      if (last != null && _clock.nowMs() - last < gap.inMilliseconds) return;
    }
    _busy = true;
    final epoch = ++_epoch;
    final token = _token;
    unawaited(_speak(text, epoch, token));
  }

  Future<void> _speak(String text, int epoch, String? token) async {
    try {
      var on = false;
      try {
        on = await _enabled();
      } on Object {
        // Unreadable setting: keep the default (off).
      }
      if (!on || epoch != _epoch || token != _token) return;
      final at = _clock.nowMs();
      final result = await port.speak(text);
      if (token != _token) return;
      if (result == EarVoiceResult.spoken) {
        _said.add(text);
        _lastAtMs = at;
      }
      _log.log(_tag, LogLevel.debug, 'result: ${result.name}');
    } on Object catch (e) {
      _log.log(_tag, LogLevel.warn, 'speak failed: ${e.runtimeType}');
    } finally {
      if (epoch == _epoch) _busy = false;
    }
  }

  Future<void> _safe(Future<void> Function() op) async {
    try {
      await op();
    } on Object catch (e) {
      _log.log(_tag, LogLevel.warn, 'stop failed: ${e.runtimeType}');
    }
  }
}

/// "Speak in my earbuds" (Settings, During calls). Off by default: it has
/// not been tried on a real call yet. The app writes it; the Guard reads it
/// before each sentence.
abstract final class EarVoiceSettings {
  static const prefKey = 'ear_voice_enabled';

  static Future<bool> read() async => await SharedPreferencesAsync().getBool(prefKey) ?? false;
}

/// The Settings switch for [EarVoiceSettings].
class SpeakInEarbudsSetting extends AsyncNotifier<bool> {
  @override
  Future<bool> build() => EarVoiceSettings.read();

  Future<void> set(bool on) async {
    state = AsyncData(on);
    await SharedPreferencesAsync().setBool(EarVoiceSettings.prefKey, on);
  }
}

final speakInEarbudsProvider = AsyncNotifierProvider<SpeakInEarbudsSetting, bool>(SpeakInEarbudsSetting.new);
