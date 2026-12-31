import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi/guard/call_audio.dart';
import 'package:flutter_test/flutter_test.dart';

/// 16 kHz samples per 100 ms chunk.
const _chunk = 1600;

/// Speech-like audio: 160 ms syllables of a 220 Hz tone at [amp] full scale,
/// with 80 ms near-silent gaps between them.
Int16List speech(int n, {double amp = 0.1, int from = 0}) => Int16List.fromList([
  for (var i = from; i < from + n; i++)
    i % 3840 < 2560 ? (amp * 32767 * math.sin(2 * math.pi * 220 * i / 16000)).round() : (i * 7919 % 41) - 20,
]);

/// Steady noise of about [amp] peak (in samples).
Int16List noise(int n, {int amp = 40, int seed = 3}) {
  final r = math.Random(seed);
  return Int16List.fromList([for (var i = 0; i < n; i++) r.nextInt(2 * amp + 1) - amp]);
}

/// Digital silence for chunk [i].
Int16List zeros(int i) => Int16List(_chunk);

/// One stereo chunk from the two sides.
Uint8List stereo(Int16List left, Int16List right) {
  final b = ByteData(left.length * 4);
  for (var i = 0; i < left.length; i++) {
    b.setInt16(i * 4, left[i], Endian.little);
    b.setInt16(i * 4 + 2, right[i], Endian.little);
  }
  return b.buffer.asUint8List();
}

/// Feeds [seconds] of 100 ms chunks. [left] and [right] make one chunk from
/// its index. Returns the caller samples of the last chunk.
Int16List? feed(
  CallAudioPcmSource source,
  double seconds, {
  required Int16List Function(int i) left,
  required Int16List Function(int i) right,
}) {
  PcmFrame? last;
  for (var i = 0; i < (seconds * 10).round(); i++) {
    last = source.split(stereo(left(i), right(i)));
  }
  final c = last?.caller;
  return c == null ? null : Int16List.sublistView(c);
}

Int16List talk(int i) => speech(_chunk, from: i * _chunk);
Int16List room(int i) => noise(_chunk, seed: i);

void main() {
  group('auto picks the Other party side', () {
    test('caller on the left: stays left', () {
      final s = CallAudioPcmSource();
      final caller = feed(s, 20, left: talk, right: room)!;
      expect(s.chooser.side, CallerSide.left);
      expect(s.chooser.moves, 0);
      expect(caller, talk(199));
    });

    test('caller on the right: moves right once there is enough speech, and stays', () {
      final s = CallAudioPcmSource();
      feed(s, 1, left: room, right: talk);
      expect(s.chooser.side, CallerSide.left, reason: 'not enough evidence yet');
      final caller = feed(s, 19, left: room, right: talk)!;
      expect(s.chooser.side, CallerSide.right);
      expect(s.chooser.moves, 1);
      expect(caller, talk(189), reason: 'the last chunk of the second feed');
    });

    test('the frame crossing an auto move is unverified', () {
      final source = CallAudioPcmSource(start: CallerSide.left);
      var frame = source.split(stereo(room(0), talk(0)));
      expect(frame.sidesKnown, isTrue);
      for (var i = 1; i < 100 && source.chooser.side == CallerSide.left; i++) {
        frame = source.split(stereo(room(i), talk(i)));
      }
      expect(source.chooser.side, CallerSide.right);
      expect(frame.sidesKnown, isFalse);
    });

    test('moves within about 2 s of speech', () {
      final s = CallAudioPcmSource();
      feed(s, 2.5, left: room, right: talk);
      expect(s.chooser.side, CallerSide.right);
    });

    test('both silent: left, as before', () {
      for (final quiet in [zeros, room]) {
        final s = CallAudioPcmSource();
        feed(s, 30, left: quiet, right: quiet);
        expect((s.chooser.side, s.chooser.moves, s.chooser.learned), (CallerSide.left, 0, null));
      }
    });

    test('both talking, the right side clearly more: right', () {
      final s = CallAudioPcmSource();
      // 10 s turns: the right talks 7 s, the left 2.5 s, then a pause.
      bool rightTalks(int i) => i % 100 < 70;
      bool leftTalks(int i) => i % 100 >= 70 && i % 100 < 95;
      feed(s, 60, left: (i) => leftTalks(i) ? talk(i) : room(i), right: (i) => rightTalks(i) ? talk(i) : room(i));
      expect((s.chooser.side, s.chooser.moves), (CallerSide.right, 1));
    });

    test('the User talking for a while does not flip it back', () {
      final s = CallAudioPcmSource();
      feed(s, 15, left: talk, right: room);
      feed(s, 8, left: room, right: talk);
      feed(s, 5, left: talk, right: room);
      expect((s.chooser.side, s.chooser.moves), (CallerSide.left, 0));
    });

    test('steady loud noise on one side never beats speech on the other', () {
      final s = CallAudioPcmSource();
      // Street noise: voiced by the gate rule (RMS about 0.035) but flat.
      feed(s, 20, left: (i) => noise(_chunk, amp: 2000, seed: i), right: talk);
      expect(s.chooser.voicedL, greaterThan(900), reason: 'the gate would call this voice');
      expect(s.chooser.speechL, lessThan(20));
      expect(s.chooser.side, CallerSide.right);
    });

    test('mono sent twice: no caller, the mix not doubled, and no move', () {
      final s = CallAudioPcmSource();
      PcmFrame? f;
      for (var i = 0; i < 100; i++) {
        f = s.split(stereo(talk(i), talk(i)));
      }
      expect(f!.caller, isNull);
      expect(Int16List.sublistView(f.mix), talk(99));
      expect((s.chooser.side, s.chooser.moves, s.chooser.learned), (CallerSide.left, 0, null));
      expect(s.chooser.sameChunks, s.chooser.chunks);
    });

    test('starts from the side learned on this phone', () {
      final s = CallAudioPcmSource(start: CallerSide.right);
      expect(s.chooser.side, CallerSide.right);
      feed(s, 10, left: room, right: talk);
      expect((s.chooser.side, s.chooser.moves), (CallerSide.right, 0));
      // And it still follows the audio.
      final t = CallAudioPcmSource(start: CallerSide.right);
      feed(t, 5, left: talk, right: room);
      expect(t.chooser.side, CallerSide.left);
    });
  });

  group('forced sides', () {
    test('right: the right side whatever the audio', () {
      final s = CallAudioPcmSource(side: CallerSide.right);
      final caller = feed(s, 20, left: talk, right: room)!;
      expect((s.chooser.side, s.chooser.moves, s.chooser.learned), (CallerSide.right, 0, null));
      expect(caller, room(199));
    });

    test('left: the left side whatever the audio', () {
      final s = CallAudioPcmSource(side: CallerSide.left);
      feed(s, 20, left: room, right: talk);
      expect((s.chooser.side, s.chooser.moves), (CallerSide.left, 0));
    });
  });

  group('heardCaller, for the fall back to the mic', () {
    test('auto: both sides must have had sound', () {
      final s = CallAudioPcmSource();
      feed(s, 1, left: zeros, right: talk);
      expect((s.heard, s.heardCaller), (true, false));
      feed(s, 0.1, left: room, right: zeros);
      expect(s.heardCaller, isTrue);
      final t = CallAudioPcmSource();
      feed(t, 1, left: talk, right: zeros);
      expect((t.heard, t.heardCaller), (true, false), reason: 'one direction only, wherever it is');
    });

    test('forced: the forced side must have had sound', () {
      final r = CallAudioPcmSource(side: CallerSide.right);
      feed(r, 0.1, left: zeros, right: room);
      expect(r.heardCaller, isTrue);
      final l = CallAudioPcmSource(side: CallerSide.left);
      feed(l, 0.1, left: zeros, right: room);
      expect(l.heardCaller, isFalse);
    });
  });

  group('learning and the log', () {
    test('a long clear call teaches its side; a short one does not', () {
      final long = CallAudioPcmSource();
      feed(long, 40, left: room, right: talk);
      expect(long.chooser.learned, CallerSide.right);
      final short = CallAudioPcmSource();
      feed(short, 10, left: room, right: talk);
      expect(short.chooser.learned, isNull);
      final mixed = CallAudioPcmSource();
      feed(mixed, 40, left: talk, right: talk);
      expect(mixed.chooser.learned, isNull, reason: 'equal speech on both sides');
    });

    test('votes: two agreeing calls learn a side, one odd call does not undo it', () {
      var votes = 0;
      votes = LearnedSide.vote(votes, CallerSide.right);
      expect(LearnedSide.of(votes), isNull);
      votes = LearnedSide.vote(votes, CallerSide.right);
      expect(LearnedSide.of(votes), CallerSide.right);
      votes = LearnedSide.vote(LearnedSide.vote(votes, CallerSide.right), CallerSide.right);
      expect(votes, LearnedSide.cap);
      votes = LearnedSide.vote(votes, CallerSide.left);
      expect(LearnedSide.of(votes), CallerSide.right);
      for (var i = 0; i < 3; i++) {
        votes = LearnedSide.vote(votes, CallerSide.left);
      }
      expect(LearnedSide.of(votes), isNull);
      votes = LearnedSide.vote(votes, CallerSide.left);
      expect(LearnedSide.of(votes), CallerSide.left);
    });

    test('the summary has only numbers and side names', () {
      final s = CallAudioPcmSource();
      feed(s, 5, left: room, right: talk);
      expect(
        s.chooser.summary(),
        matches(
          RegExp(
            r'^call audio: Other party right \(auto, start left, 1 moves\); voiced s L 0\.0 R [\d.]+; '
            r'speech s L 0\.0 R [\d.]+; rms L 0\.00\d\d R 0\.0\d\d\d; same chunks 0/50$',
          ),
        ),
      );
      expect(CallAudioPcmSource(side: CallerSide.left).chooser.summary(), contains('(forced'));
    });
  });
}
