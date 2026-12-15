/// Turns become Passages, in Dart with no model (FINAL_PLAN 4.1).
library;

/// What the chunker needs from a turn.
class ChunkTurn {
  const ChunkTurn({required this.idx, required this.startMs, required this.endMs, required this.text, this.speakerId});
  final int idx;
  final int startMs;
  final int endMs;
  final String text;
  final String? speakerId;
}

/// A run of turns `[turnFrom, turnTo]` (inclusive, by turn idx).
class Chunk {
  const Chunk({required this.idx, required this.turnFrom, required this.turnTo, required this.startMs, required this.endMs});
  final int idx;
  final int turnFrom;
  final int turnTo;
  final int startMs;
  final int endMs;
}

class ChunkRules {
  const ChunkRules({
    this.softMs = 20000,
    this.softWords = 60,
    this.gapMs = 1500,
    this.capMs = 45000,
    this.capWords = 120,
  });
  final int softMs;
  final int softWords;
  final int gapMs;
  final int capMs;
  final int capWords;
}

int wordCount(String s) => s.trim().isEmpty ? 0 : s.trim().split(RegExp(r'\s+')).length;

const _questionWords = {
  // Hindi / Hinglish
  'kya', 'kitna', 'kitne', 'kitni', 'kab', 'kaun', 'kaunsa', 'kahan', 'kahaan', 'kaise', 'kyun', 'kyon', 'kidhar',
  // Marathi
  'kay', 'kaay', 'kiti', 'kuthe', 'kadhi', 'kasa', 'kashi',
  // Tamil
  'enna', 'evvalavu', 'eppo', 'eppadi', 'enga', 'yaar',
  // English
  'what', 'when', 'how', 'where', 'who', 'why', 'which',
  // Devanagari
  'क्या', 'कितना', 'कब', 'कौन', 'कहाँ', 'कैसे', 'क्यों',
};

/// A turn that asks something ("Kitna hua?"), so its answer stays with it.
bool isQuestion(String text) {
  final t = text.trim();
  if (t.endsWith('?') || t.endsWith('？')) return true;
  final words = t.toLowerCase().split(RegExp(r'[^\p{L}\p{M}]+', unicode: true)).where((w) => w.isNotEmpty);
  return words.any(_questionWords.contains);
}

/// Walks [turns] in order. A Passage closes once it reaches 20 s or 60 words
/// AND the next turn starts after a gap of at least 1.5 s, unless its last
/// turn is a question whose answer (the next turn, by the other speaker)
/// must stay with it. A Passage never grows past 45 s or 120 words: it closes
/// before a turn that would cross the cap (a single longer turn stands alone).
List<Chunk> chunkTurns(List<ChunkTurn> turns, {ChunkRules rules = const ChunkRules()}) {
  final out = <Chunk>[];
  var from = 0;
  var words = 0;

  void close(int to) {
    out.add(Chunk(
      idx: out.length,
      turnFrom: turns[from].idx,
      turnTo: turns[to].idx,
      startMs: turns[from].startMs,
      endMs: turns[to].endMs,
    ));
  }

  for (var i = 0; i < turns.length; i++) {
    final t = turns[i];
    words += wordCount(t.text);
    if (i == turns.length - 1) {
      close(i);
      break;
    }
    final next = turns[i + 1];
    final durMs = t.endMs - turns[from].startMs;
    final gap = next.startMs - t.endMs;
    final answerFollows = isQuestion(t.text) && next.speakerId != t.speakerId;

    final soft = (durMs >= rules.softMs || words >= rules.softWords) && gap >= rules.gapMs && !answerFollows;
    final wouldCross =
        next.endMs - turns[from].startMs > rules.capMs || words + wordCount(next.text) > rules.capWords;
    if (soft || wouldCross) {
      close(i);
      from = i + 1;
      words = 0;
    }
  }
  return out;
}
