/// "Did you say this?": which side of the call audio is the User.
///
/// Phones put the two voices on different sides, and nothing in the sound
/// says whose is whose. The User's own word settles it. What was said on the
/// call (names, who introduces themselves) only picks the line to ask about.
library;

import '../dto/enums.dart';
import '../memory/models.dart';
import '../memory/repositories.dart';
import 'call_sides.dart';
import 'commit.dart' show speakerConfidenceThreshold;

/// One line to ask the User about. [onSecond]: it was heard on the second
/// (right) side.
typedef SideQuestion = ({int callId, String text, bool onSecond});

/// What [SideQuestions.answer] settled, for [SideQuestions.undo].
class SideAnswer {
  const SideAnswer._(this.otherIsFirst, this._waiting, this._swaps);

  /// The Other party is on the first (left) side of this phone's call audio.
  final bool otherIsFirst;

  /// The unsure sides of each Call, as they were.
  final Map<int, String> _waiting;
  final List<SwapSpeakersUndo> _swaps;
}

class SideQuestions {
  const SideQuestions(this._s);
  final MemoryStore _s;

  static const _minWords = 3, _maxLength = 140;

  /// The text and its speakers are not final before these.
  static const _done = {IngestState.indexed, IngestState.needsReprocessing, IngestState.failed};

  /// The line to ask about on this Call, or null when its sides are known or
  /// no line was clearly said on one side.
  SideQuestion? forCall(int callId) {
    final json = _s.m.getMeta(unsureSidesKey(callId));
    final call = json == null ? null : _s.calls.byId(callId);
    if (json == null || call == null || call.audioSource != AudioSource.liveCapture || !_done.contains(call.ingestState)) {
      return null;
    }
    final sides = CallSides.decode(json);
    final turns = _s.calls.turns(callId);
    TurnRow? best;
    for (final t in turns) {
      final text = t.textOriginal.trim();
      if (text.length > _maxLength || text.split(RegExp(r'\s+')).length < _minWords) continue;
      final second = sides.clearlyUser(t.tStartMs, t.tEndMs);
      // The rest of that voice's lines must be on the same side: the times of
      // one line can be off.
      if (second == null || sides.isSpeakerUser(t.speakerId, turns) != second) continue;
      if (best == null || _rank(t) > _rank(best)) best = t;
    }
    return best == null
        ? null
        : (callId: callId, text: best.textOriginal.trim(), onSecond: sides.clearlyUser(best.tStartMs, best.tEndMs)!);
  }

  /// A line that is probably the User's own is the easiest to recognise, and
  /// a longer one says more.
  static int _rank(TurnRow t) => (t.speaker == 'user' ? 1000 : 0) + t.textOriginal.trim().length;

  /// The User's answer settles every Call that waits for it: who said what,
  /// and who owes each Promise.
  SideAnswer answer(SideQuestion q, {required bool saidByUser}) => _s.tx(() {
    final otherIsFirst = saidByUser == q.onSecond;
    final waiting = <int, String>{}, swaps = <SwapSpeakersUndo>[];
    for (final r in _s.m.db.select("SELECT key, value FROM meta WHERE key LIKE 'call_sides_unsure:%' AND value IS NOT NULL")) {
      final id = int.parse((r['key'] as String).split(':').last);
      waiting[id] = r['value'] as String;
      _s.m.setMeta(unsureSidesKey(id), null);
      final call = _s.calls.byId(id);
      if (call == null) continue;
      final heard = CallSides.decode(waiting[id]!), sides = otherIsFirst ? heard : heard.turned();
      final turns = _s.calls.turns(id);
      if (turns.isEmpty) {
        // Its text is still to come, and gets its names then.
        _s.m.setMeta(callSidesKey(id), sides.encode());
        continue;
      }
      if (call.audioSource != AudioSource.liveCapture) continue;
      final users = {
        for (final t in turns)
          if (sides.isSpeakerUser(t.speakerId, turns) == true) t.speakerId!,
      };
      if (users.length != 1) continue;
      if (call.userSpeakerId == users.single && (call.speakerConfidence ?? 0) >= speakerConfidenceThreshold) continue;
      if (_s.promises.swapSpeakers(id, to: users.single) case final before?) swaps.add(before);
    }
    return SideAnswer._(otherIsFirst, waiting, swaps);
  });

  void undo(SideAnswer a) => _s.tx(() {
    a._swaps.forEach(_s.promises.undoSwapSpeakers);
    for (final MapEntry(key: id, value: json) in a._waiting.entries) {
      if (_s.calls.byId(id) == null) continue;
      _s.m.setMeta(callSidesKey(id), null);
      _s.m.setMeta(unsureSidesKey(id), json);
    }
  });

  /// "Not sure": this Call does not ask again, the next one does.
  void skip(int callId) => _s.m.setMeta(unsureSidesKey(callId), null);
}
