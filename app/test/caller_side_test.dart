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

/// 5 s of one voice while the other side is a quiet room.
void leftTalks(CallAudioPcmSource s, [double seconds = 5]) => feed(s, seconds, left: talk, right: room);
void rightTalks(CallAudioPcmSource s, [double seconds = 5]) => feed(s, seconds, left: room, right: talk);

void main() {
  test('who talks more never decides the side', () {
    final s = CallAudioPcmSource();
    PcmFrame? f;
    for (var i = 0; i < 600; i++) {
      f = s.split(stereo(room(i), talk(i)));
    }
    expect(f!.sidesKnown, isFalse);
    expect(Int16List.sublistView(f.caller!), room(599), reason: 'always the left side');
  });

  test('a stored side is used whatever the audio', () {
    final r = CallAudioPcmSource(side: CallerSide.right);
    expect(feed(r, 20, left: talk, right: room), room(199));
    final l = CallAudioPcmSource(side: CallerSide.left);
    expect(feed(l, 20, left: room, right: talk), room(199));
  });

  test('mono sent twice: no caller and the mix not doubled', () {
    final s = CallAudioPcmSource();
    PcmFrame? f;
    for (var i = 0; i < 100; i++) {
      f = s.split(stereo(talk(i), talk(i)));
    }
    expect(f!.caller, isNull);
    expect(Int16List.sublistView(f.mix), talk(99));
    expect(s.meter.sameChunks, s.meter.chunks);
  });

  group('sound check', () {
    test('one side alone, then the other: the first is named', () {
      final s = CallAudioPcmSource();
      rightTalks(s);
      expect(s.meter.firstVoice, isNull, reason: 'the other side has not spoken');
      leftTalks(s);
      expect(s.meter.firstVoice, CallerSide.right);
      expect(s.meter.firstVoice!.opposite, CallerSide.left);
    });

    test('a short hello before it does not count as first', () {
      final s = CallAudioPcmSource();
      leftTalks(s, 1);
      rightTalks(s);
      leftTalks(s);
      expect(s.meter.firstVoice, CallerSide.right);
    });

    test('both at once, one voice only, or silence: nothing', () {
      final both = CallAudioPcmSource(), one = CallAudioPcmSource(), none = CallAudioPcmSource();
      feed(both, 20, left: talk, right: talk);
      leftTalks(one, 20);
      feed(none, 20, left: zeros, right: room);
      expect([both, one, none].map((s) => s.meter.firstVoice), everyElement(isNull));
    });

    test('steady loud noise is not a voice', () {
      final s = CallAudioPcmSource();
      // Street noise: voiced by the gate rule (RMS about 0.035) but flat.
      feed(s, 20, left: (i) => noise(_chunk, amp: 2000, seed: i), right: talk);
      expect(s.meter.voicedL, greaterThan(900), reason: 'the gate would call this voice');
      expect(s.meter.speechL, lessThan(20));
      expect(s.meter.firstVoice, isNull);
    });
  });

  group('heardCaller, for the fall back to the mic', () {
    test('not known: both sides must have had sound', () {
      final s = CallAudioPcmSource();
      feed(s, 1, left: zeros, right: talk);
      expect((s.heard, s.heardCaller), (true, false));
      feed(s, 0.1, left: room, right: zeros);
      expect(s.heardCaller, isTrue);
      final t = CallAudioPcmSource();
      feed(t, 1, left: talk, right: zeros);
      expect((t.heard, t.heardCaller), (true, false), reason: 'one direction only, wherever it is');
    });

    test('known: that side must have had sound', () {
      final r = CallAudioPcmSource(side: CallerSide.right);
      feed(r, 0.1, left: zeros, right: room);
      expect(r.heardCaller, isTrue);
      final l = CallAudioPcmSource(side: CallerSide.left);
      feed(l, 0.1, left: zeros, right: room);
      expect(l.heardCaller, isFalse);
    });
  });

  test('the summary has only numbers and side names', () {
    final s = CallAudioPcmSource();
    rightTalks(s);
    expect(
      s.meter.summary(s.side),
      matches(
        RegExp(
          r'^call audio: Other party not known; voiced s L 0\.0 R [\d.]+; '
          r'speech s L 0\.0 R [\d.]+; rms L 0\.00\d\d R 0\.0\d\d\d; same chunks 0/50$',
        ),
      ),
    );
    expect(s.meter.summary(CallerSide.left), startsWith('call audio: Other party left;'));
  });
}
