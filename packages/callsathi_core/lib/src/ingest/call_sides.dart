/// Who spoke when in a recording whose two voices came on separate sides.
/// Names the speakers of its text, so nobody has to guess who is who.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../memory/models.dart' show TurnRow;
import 'stt.dart';

/// One stretch of the recording where one side was clearly the louder one.
typedef SideSpan = ({int startMs, int endMs, bool user});

class CallSides {
  CallSides([List<SideSpan>? spans]) : spans = spans ?? [];

  factory CallSides.decode(String json) {
    final v = (jsonDecode(json) as List).cast<int>();
    return CallSides([for (var i = 0; i + 2 < v.length; i += 3) (startMs: v[i], endMs: v[i + 1], user: v[i + 2] == 1)]);
  }

  /// The speaker ids [name] gives.
  static const userId = 'user', otherId = 'other';

  /// A silent side of a call is nearly all zeros; speech is in the thousands.
  static const _quietRms = 150;

  /// Pauses up to this long do not split a stretch.
  static const _joinMs = 200;

  /// Less speech than this in a line says nothing about who said it.
  static const _minSpeechMs = 200;

  final List<SideSpan> spans;

  /// Each stretch as start, end and 1 for the User.
  String encode() => jsonEncode([for (final s in spans) ...[s.startMs, s.endMs, s.user ? 1 : 0]]);

  /// The sound at [atMs] of the recording, PCM16 16 kHz. [caller] is the
  /// Other party alone; the rest of [mix] is the User.
  void add(int atMs, Uint8List mix, Uint8List caller) {
    final n = math.min(mix.length, caller.length) ~/ 2;
    if (n == 0) return;
    final both = ByteData.sublistView(mix), other = ByteData.sublistView(caller);
    var userPower = 0, otherPower = 0;
    for (var i = 0; i < n; i++) {
      final o = other.getInt16(i * 2, Endian.little), u = both.getInt16(i * 2, Endian.little) - o;
      userPower += u * u;
      otherPower += o * o;
    }
    // Twice as loud is four times the power.
    if (math.max(userPower, otherPower) < n * _quietRms * _quietRms) return;
    final user = userPower > 4 * otherPower;
    if (!user && otherPower <= 4 * userPower) return;
    final end = atMs + n ~/ 16, last = spans.lastOrNull;
    if (last != null && last.user == user && atMs - last.endMs <= _joinMs) {
      spans.last = (startMs: last.startMs, endMs: end, user: user);
    } else {
      spans.add((startMs: atMs, endMs: end, user: user));
    }
  }

  /// [turns] with [userId] or [otherId] as each line's speaker, or null when
  /// a line cannot be told. A line too short to tell follows the other lines
  /// of the same speech-to-text speaker.
  List<SttTurn>? name(List<SttTurn> turns) {
    final heard = [for (final t in turns) _heard(t)];
    final bySpeaker = <String, (int, int)>{};
    for (final (i, t) in turns.indexed) {
      final id = t.speakerId;
      if (id == null) continue;
      final (u, o) = bySpeaker[id] ?? (0, 0);
      bySpeaker[id] = (u + heard[i].$1, o + heard[i].$2);
    }
    final out = <SttTurn>[];
    for (final (i, t) in turns.indexed) {
      final user = _isUser(heard[i]) ?? _isUser(bySpeaker[t.speakerId] ?? (0, 0));
      if (user == null) return null;
      out.add(SttTurn(speakerId: user ? userId : otherId, startMs: t.startMs, endMs: t.endMs, text: t.text));
    }
    return out;
  }

  /// Whether the User said what was heard between these times; null when it
  /// cannot be told.
  bool? isUser(int startMs, int endMs) => _isUser(_heardAt(startMs, endMs));

  /// [isUser], only when nearly all of at least 0.8 s was on one side.
  bool? clearlyUser(int startMs, int endMs) {
    final (user, other) = _heardAt(startMs, endMs);
    if (user + other < 800) return null;
    if (user >= 4 * other) return true;
    return other >= 4 * user ? false : null;
  }

  /// Whether the speech-to-text speaker [id] is the User, from all its lines.
  bool? isSpeakerUser(String? id, List<TurnRow> turns) {
    if (id == null) return null;
    var user = 0, other = 0;
    for (final t in turns.where((t) => t.speakerId == id)) {
      final (u, o) = _heardAt(t.tStartMs, t.tEndMs);
      user += u;
      other += o;
    }
    return _isUser((user, other));
  }

  /// The same stretches with the two sides the other way round.
  CallSides turned() => CallSides([for (final s in spans) (startMs: s.startMs, endMs: s.endMs, user: !s.user)]);

  /// Milliseconds of the User and of the Other party during [t].
  (int, int) _heard(SttTurn t) => _heardAt(t.startMs, t.endMs);

  (int, int) _heardAt(int startMs, int endMs) {
    var user = 0, other = 0;
    for (final s in spans) {
      final int ms = math.min(s.endMs, endMs) - math.max(s.startMs, startMs);
      if (ms <= 0) continue;
      s.user ? user += ms : other += ms;
    }
    return (user, other);
  }

  static bool? _isUser((int, int) heard) {
    final (user, other) = heard;
    if (user + other < _minSpeechMs) return null;
    if (user >= 2 * other) return true;
    return other >= 2 * user ? false : null;
  }
}
