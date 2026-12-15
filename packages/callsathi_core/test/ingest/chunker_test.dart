import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

/// A turn [startS]..[endS] seconds with [words] words (or [text]).
ChunkTurn t(int idx, double startS, double endS, {int words = 5, String? text, String spk = '0'}) => ChunkTurn(
      idx: idx,
      startMs: (startS * 1000).round(),
      endMs: (endS * 1000).round(),
      text: text ?? List.filled(words, 'shabd').join(' '),
      speakerId: spk,
    );

List<(int, int)> ranges(List<Chunk> c) => [for (final x in c) (x.turnFrom, x.turnTo)];

void main() {
  test('a Passage closes at 20 s once the next turn starts after a 1.5 s gap', () {
    final turns = [t(0, 0, 9), t(1, 9.5, 20.5, spk: '1'), t(2, 22.0, 30), t(3, 30.2, 35, spk: '1')];
    expect(ranges(chunkTurns(turns)), [(0, 1), (2, 3)]);
  });

  test('no close without the 1.5 s gap, even past 20 s', () {
    final turns = [t(0, 0, 12), t(1, 12.5, 24, spk: '1'), t(2, 25.0, 30), t(3, 31.0, 34, spk: '1')];
    expect(ranges(chunkTurns(turns)), [(0, 3)]);
  });

  test('a Passage closes at 60 words once a gap follows', () {
    final turns = [t(0, 0, 4, words: 35), t(1, 4.2, 8, words: 30, spk: '1'), t(2, 10, 12)];
    expect(ranges(chunkTurns(turns)), [(0, 1), (2, 2)]);
  });

  test('hard cap: never past 45 s', () {
    // No gaps anywhere, so only the cap closes Passages.
    final turns = [for (var i = 0; i < 6; i++) t(i, i * 10.0, i * 10.0 + 10, spk: '${i % 2}')];
    final chunks = chunkTurns(turns);
    expect(ranges(chunks), [(0, 3), (4, 5)]);
    for (final c in chunks) {
      expect(c.endMs - c.startMs, lessThanOrEqualTo(45000));
    }
  });

  test('hard cap: never past 120 words', () {
    final turns = [for (var i = 0; i < 4; i++) t(i, i * 3.0, i * 3.0 + 3, words: 50, spk: '${i % 2}')];
    expect(ranges(chunkTurns(turns)), [(0, 1), (2, 3)]);
  });

  test('a question stays with its answer', () {
    final turns = [
      t(0, 0, 18),
      t(1, 18.2, 21, text: 'Aur 20 box ka kitna hoga?', spk: '0'),
      t(2, 23, 26, text: 'Barah hazaar', spk: '1'),
      t(3, 28, 30, spk: '0'),
    ];
    expect(ranges(chunkTurns(turns)), [(0, 2), (3, 3)]);
  });

  test('isQuestion knows Hindi, Marathi, Tamil and English question words', () {
    expect(isQuestion('Kitna hua'), isTrue);
    expect(isQuestion('kiti zhale'), isTrue);
    expect(isQuestion('evvalavu aagum'), isTrue);
    expect(isQuestion('When will it come'), isTrue);
    expect(isQuestion('Theek hai, kal bhejta hoon'), isFalse);
  });

  test('chunk times and ids follow the turns', () {
    final chunks = chunkTurns([t(0, 1, 2), t(1, 2.1, 3, spk: '1')]);
    expect(chunks.single.idx, 0);
    expect(chunks.single.startMs, 1000);
    expect(chunks.single.endMs, 3000);
    expect(chunkTurns(const []), isEmpty);
  });
}
