/// Who said a line of the live text, from the two sides of the call.
///
/// The live text is one mixed stream with no speakers. Its times count the
/// audio sent on the open connection, so this keeps the same clock: [add]
/// takes exactly what was sent, and [reset] starts again with each connection.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../ingest/call_sides.dart';

/// [unsure]: both spoke, nobody was clearly heard, or the phone does not say
/// whose side is whose. Everything then works as if there were no label.
enum LiveSpeaker { them, user, unsure }

class LiveSides {
  /// A line comes back within seconds of its words.
  static const _keepMs = 120000;

  /// Louder than line noise and an echo of the User.
  static const _quietRms = 150;

  /// Sarvam's times can be off a little at both ends of a line.
  static const _slackMs = 400;

  /// More of the Other party than this, and a line is not the User's alone.
  static const _themMs = 100;

  /// More unknown sound than this, and a line has no label.
  static const _unknownMs = 200;

  var _sides = CallSides();

  /// Stretches where the Other party was heard at all, and where the phone
  /// did not give two known sides.
  final _them = <({int startMs, int endMs})>[], _unknown = <({int startMs, int endMs})>[];
  int _bytes = 0;

  void reset() {
    _sides = CallSides();
    _them.clear();
    _unknown.clear();
    _bytes = 0;
  }

  /// Sound just sent, PCM16 16 kHz. [caller] is the Other party alone, and
  /// null when the two voices are not [known] apart.
  void add(Uint8List mix, Uint8List? caller, {required bool known}) {
    final from = _bytes ~/ 32;
    _bytes += mix.length;
    final to = _bytes ~/ 32;
    if (caller == null || !known) {
      _extend(_unknown, from, to);
    } else {
      _sides.add(from, mix, caller);
      if (_rms(caller) >= _quietRms) _extend(_them, from, to);
    }
    final old = to - _keepMs;
    if (old <= 0) return;
    _sides.spans.removeWhere((s) => s.endMs < old);
    _them.removeWhere((s) => s.endMs < old);
    _unknown.removeWhere((s) => s.endMs < old);
  }

  /// Who said the line at these times of the connection.
  LiveSpeaker who(double startS, double endS) {
    final from = (startS * 1000).round(), to = (endS * 1000).round();
    if (_within(_unknown, from, to) > _unknownMs) return LiveSpeaker.unsure;
    return switch (_sides.isUser(from, to)) {
      true => LiveSpeaker.user,
      false => LiveSpeaker.them,
      null => LiveSpeaker.unsure,
    };
  }

  /// The User said it and the Other party was silent around it. Stricter than
  /// [who]: a scammer's three words inside the User's long line must count.
  bool onlyUser(double startS, double endS) {
    if (who(startS, endS) != LiveSpeaker.user) return false;
    final from = (startS * 1000).round() - _slackMs, to = (endS * 1000).round() + _slackMs;
    return _within(_them, from, to) <= _themMs && _within(_unknown, from, to) == 0;
  }

  static void _extend(List<({int startMs, int endMs})> spans, int from, int to) {
    if (spans.isNotEmpty && spans.last.endMs == from) {
      spans.last = (startMs: spans.last.startMs, endMs: to);
    } else {
      spans.add((startMs: from, endMs: to));
    }
  }

  static int _within(List<({int startMs, int endMs})> spans, int from, int to) => spans.fold(
    0,
    (sum, s) => sum + math.max(0, math.min(s.endMs, to) - math.max(s.startMs, from)),
  );

  static double _rms(Uint8List pcm) {
    final n = pcm.length ~/ 2;
    if (n == 0) return 0;
    final d = ByteData.sublistView(pcm);
    var power = 0;
    for (var i = 0; i < n; i++) {
      final s = d.getInt16(i * 2, Endian.little);
      power += s * s;
    }
    return math.sqrt(power / n);
  }
}
