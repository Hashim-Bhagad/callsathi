import 'dart:math' as math;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _hi = ['', 'एक', 'दो', 'तीन', 'चार', 'पांच', 'छह', 'सात', 'आठ', 'नौ'];
const _mr = ['', 'ek', 'don', 'teen', 'chaar', 'pach', 'saha', 'saat', 'aath', 'nau'];
const _ta = ['', 'ஒன்று', 'இரண்டு', 'மூன்று', 'நான்கு', 'ஐந்து', 'ஆறு', 'ஏழு', 'எட்டு', 'ஒன்பது'];
const _taRoman = ['', 'onnu', 'rendu', 'moonu', 'naalu', 'anju', 'aaru', 'ezhu', 'ettu', 'onbathu'];
const _en = ['', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'];

void main() {
  group('challenge', () {
    test('four digits 1-9 and a colour word, 30 s to answer', () {
      final c = LivenessChallenge.create(nowMs: 1000, random: math.Random(3));
      expect(c.digits, hasLength(4));
      expect(c.digits.every((d) => d >= 1 && d <= 9), isTrue);
      expect(colourForms[c.colour], contains(c.colourWord));
      expect(c.expiresAtMs, 31000);
      expect(c.view().display, '${c.digits.join('-')} ${c.colourWord}');
    });

    test('defaults to Random.secure() (no seed, so challenges differ)', () {
      final seen = {for (var i = 0; i < 20; i++) LivenessChallenge.create(nowMs: 0).view().display};
      expect(seen.length, greaterThan(1));
    });

    test('the colour word follows the User language', () {
      final mr = LivenessChallenge.create(nowMs: 0, random: math.Random(1), language: 'mr');
      final ta = LivenessChallenge.create(nowMs: 0, random: math.Random(1), language: 'ta');
      expect(mr.colour, ta.colour);
      expect(colourForms[ta.colour], containsAll([mr.colourWord, ta.colourWord]));
    });
  });

  group('digit words in English, Hindi, Marathi and Tamil, both scripts', () {
    for (final entry in {'en': _en, 'hi': _hi, 'mr': _mr, 'ta': _ta, 'ta-roman': _taRoman}.entries) {
      test(entry.key, () {
        expect(extractDigits([for (var d = 1; d <= 9; d++) entry.value[d]].join(' ')), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
      });
    }

    test('numerals, glued and dashed', () {
      expect(extractDigits('4729'), [4, 7, 2, 9]);
      expect(extractDigits('4-7-2-9 neela'), [4, 7, 2, 9]);
      expect(extractDigits('४७२९'), [4, 7, 2, 9]);
    });
  });

  group('judging', () {
    LivenessChallenge make() => LivenessChallenge.create(nowMs: 0, random: math.Random(11));

    /// The User reads the challenge aloud for the caller (FINAL_PLAN 6.4 step 1).
    LivenessChallenge read(LivenessChallenge c) {
      expect(
        c.hear('boliye ${c.digits.join('-')} ${c.colourWord}', nowMs: 2000, aiVoice: false),
        LivenessStatus.pending,
      );
      expect(c.userReadIt, isTrue);
      return c;
    }

    // Each pass below needs the User's reading first: the stream has no
    // speaker labels, so one full match is the User (FINAL_PLAN 6.4 step 2,
    // "the next final segments are checked" for the response).
    test('a pass shows the response delay, for information only', () {
      final c = read(make());
      expect(c.responseDelayMs, isNull);
      expect(c.hear('${c.digits.join(' ')} ${c.colourWord}', nowMs: 4400, aiVoice: false), LivenessStatus.passed);
      expect(c.responseDelayMs, 2400);
      expect(c.detail, 'Repeated it after 2.4 s');
      expect(c.view().detail, 'Repeated it after 2.4 s');
    });

    test('an AI voice that repeats it fails, and the delay is still shown', () {
      final c = read(make());
      expect(c.hear('${c.digits.join(' ')} ${c.colourWord}', nowMs: 3000, aiVoice: true), LivenessStatus.failed);
      expect(c.detail, 'Repeated it after 1.0 s, but the voice sounds AI-made');
    });

    test('pass: 3 of 4 in order plus the colour', () {
      final c = read(make());
      final d = c.digits;
      final text = '${_hi[d[0]]} ${_hi[d[1]]} ${_hi[d[2]]} ${c.colourWord}';
      expect(c.hear(text, nowMs: 5000, aiVoice: false), LivenessStatus.passed);
    });

    test('pass: all 4 digits right without the colour', () {
      final c = read(make());
      expect(c.hear(c.digits.map((d) => _en[d]).join(' '), nowMs: 5000, aiVoice: false), LivenessStatus.passed);
    });

    test('3 of 4 without the colour is not enough', () {
      final c = read(make());
      final d = c.digits;
      final wrongLast = (d[3] % 9) + 1;
      expect(c.hear('${d[0]} ${d[1]} ${d[2]} $wrongLast', nowMs: 5000, aiVoice: false), LivenessStatus.failed);
    });

    test('digits out of order fail', () {
      final c = read(make());
      final reversed = c.digits.reversed.toList();
      if (digitsInOrder(c.digits, reversed) < 3) {
        expect(c.hear('${reversed.join(' ')} ${c.colourWord}', nowMs: 5000, aiVoice: false), LivenessStatus.failed);
      }
      expect(digitsInOrder([1, 2, 3, 4], [4, 3, 2, 1]), 1);
      expect(digitsInOrder([1, 2, 3, 4], [9, 1, 2, 5, 4]), 3);
    });

    test('the answer can arrive over several segments', () {
      final c = read(make());
      expect(c.hear('haan ${c.digits[0]} ${c.digits[1]}', nowMs: 3000, aiVoice: false), LivenessStatus.pending);
      expect(c.hear('${c.digits[2]} ${c.digits[3]}', nowMs: 5000, aiVoice: false), LivenessStatus.passed);
    });

    test('an ai voice during the response fails it', () {
      final c = read(make());
      expect(c.hear('${c.digits.join(' ')} ${c.colourWord}', nowMs: 5000, aiVoice: true), LivenessStatus.failed);
    });

    test('timeout or weak audio is Inconclusive', () {
      final c = make();
      c.hear('hello? sunai nahi de raha', nowMs: 5000, aiVoice: false);
      expect(c.timeout(nowMs: 29999, aiVoice: false), LivenessStatus.pending);
      expect(c.timeout(nowMs: 30000, aiVoice: false), LivenessStatus.inconclusive);
    });

    group('bug 1: the User reading it out is not a pass', () {
      test('one full match is the User reading it, and stays pending', () {
        final c = make();
        expect(c.hear('${c.digits.join(' ')} ${c.colourWord}', nowMs: 2000, aiVoice: false), LivenessStatus.pending);
        expect(c.timeout(nowMs: 30000, aiVoice: false), LivenessStatus.inconclusive);
      });

      test('the challenge said twice in one segment is still only the User', () {
        final c = make();
        final once = '${c.digits.join(' ')} ${c.colourWord}';
        expect(c.hear('$once, phir se, $once', nowMs: 2000, aiVoice: false), LivenessStatus.pending);
      });

      test('a second full match in a later segment passes', () {
        final c = make();
        expect(c.hear('${c.digits.join('-')} ${c.colourWord}', nowMs: 2000, aiVoice: false), LivenessStatus.pending);
        expect(
          c.hear('${c.digits.map((d) => _hi[d]).join(' ')} ${c.colourWord}', nowMs: 6000, aiVoice: false),
          LivenessStatus.passed,
        );
      });
    });

    group('bug 2: timeouts and ordinary talk are Inconclusive', () {
      // FINAL_PLAN 6.4 step 3: Inconclusive is a timeout or weak audio;
      // Failed is wrong digits or an ai voice.
      test('Hinglish talk full of "do", "no", "ek" never fails it', () {
        final c = LivenessChallenge.create(nowMs: 0, random: math.Random(11));
        expect(
          c.hear('ek minute, main do baar bol raha hoon, no problem', nowMs: 2000, aiVoice: false),
          LivenessStatus.pending,
        );
        read(c);
        expect(
          c.hear('arre ek kaam karo, mujhe do din do, no no', nowMs: 6000, aiVoice: false),
          LivenessStatus.pending,
        );
        expect(c.hear('sat baje milte hain, char log aayenge', nowMs: 9000, aiVoice: false), LivenessStatus.pending);
        expect(c.timeout(nowMs: 30000, aiVoice: false), LivenessStatus.inconclusive);
      });

      test('timeout after only the User reading it is Inconclusive', () {
        final c = read(make());
        expect(c.timeout(nowMs: 30000, aiVoice: false), LivenessStatus.inconclusive);
      });

      test('ambiguous words outside a run do not count toward a match', () {
        // Challenge 2-9-1-7: "do", "no", "ek", "sat" spread through talk.
        final c = LivenessChallenge.create(nowMs: 0, random: _Fixed([1, 8, 0, 6, 0]));
        expect(c.digits, [2, 9, 1, 7]);
        expect(
          c.hear('mujhe do, haan bilkul no, ek baat aur, kal sat', nowMs: 2000, aiVoice: false),
          LivenessStatus.pending,
        );
        expect(c.userReadIt, isFalse);
      });

      test('a real wrong attempt after the reading fails it', () {
        final c = read(make());
        final wrong = [for (final d in c.digits) (d % 9) + 1];
        expect(c.hear(wrong.map((d) => _hi[d]).join(' '), nowMs: 6000, aiVoice: false), LivenessStatus.failed);
        expect(c.detail, 'Said different numbers');
      });

      test('the colour word plus 3 wrong digits is a real attempt', () {
        final c = read(make());
        final wrong = [for (final d in c.digits.take(3)) (d % 9) + 1];
        expect(c.hear('${wrong.join(' ')} ${c.colourWord}', nowMs: 6000, aiVoice: false), LivenessStatus.failed);
      });

      test('a wrong attempt before the User reads it changes nothing', () {
        final c = make();
        final wrong = [for (final d in c.digits) (d % 9) + 1];
        expect(c.hear(wrong.join(' '), nowMs: 1000, aiVoice: false), LivenessStatus.pending);
      });

      test('amounts, times, years and phone numbers during a challenge stay pending', () {
        final c = read(make());
        for (final talk in [
          'pehle 5,000 rupaye bhejo',
          '₹15000 dena hai',
          '10:30 baje milte hain',
          '12:45 pm pe aana',
          '₹1255 dena hai',
          '1255 rupaye lagte hain',
          '1,255 rupaye bhejo',
          '2026 mein shuru hua',
          '1998 se chal raha hai',
          '9876543210 pe call karna',
          '1245 baje aana',
          'mera number hai nau aath saat chhe paanch chaar teen do ek paanch',
          'invoice number 48213579642 hai',
          '5 box, 7 bag aur 3 kilo bhejo',
        ]) {
          expect(c.hear(talk, nowMs: 6000, aiVoice: false), LivenessStatus.pending, reason: talk);
        }
        expect(c.timeout(nowMs: 30000, aiVoice: false), LivenessStatus.inconclusive);
      });

      test('a real 4-digit numeral wrong attempt still fails', () {
        final c = read(make());
        final wrong = [for (final d in c.digits) (d % 9) + 1];
        expect(c.hear(wrong.join(), nowMs: 6000, aiVoice: false), LivenessStatus.failed);
        expect(c.detail, 'Said different numbers');
      });
    });

    test('manual mode: "They repeated it" / "They didn\'t"', () {
      final a = LivenessChallenge.create(nowMs: 0, random: math.Random(1), manual: true);
      expect(a.manualResult(repeated: true, aiVoice: false), LivenessStatus.passed);
      final b = LivenessChallenge.create(nowMs: 0, random: math.Random(1), manual: true);
      expect(b.manualResult(repeated: false, aiVoice: false), LivenessStatus.failed);
      final c = LivenessChallenge.create(nowMs: 0, random: math.Random(1), manual: true);
      expect(c.manualResult(repeated: true, aiVoice: true), LivenessStatus.failed);
    });
  });

  group('in a session', () {
    test('Inconclusive changes nothing', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      final before = h.state.reasons;
      h.session.startLiveness();
      h.advance(const Duration(seconds: 31));
      expect(h.session.liveness!.status, LivenessStatus.inconclusive);
      expect(h.level, TrustLevel.beCareful);
      expect(h.state.reasons, before);
    });

    test('Saved contacts get the manual mode; a pass clears a voice-only Be careful', () {
      final h = Harness(party: PartyKind.savedContact, savedName: 'Mehta');
      h.windows(aiLogit, 3);
      expect(h.level, TrustLevel.beCareful);
      final v = h.session.startLiveness();
      expect(v.manual, isTrue);
      h.windows(humanLogit, 2);
      h.session.reportManualLiveness(repeated: true);
      expect(h.session.liveness!.status, LivenessStatus.passed);
      // FINAL_PLAN 6.3 line 419: Looks real needs 3 or more human windows;
      // the tap alone (2 windows since the challenge) leaves Checking.
      expect(h.level, TrustLevel.checking);
      h.windows(humanLogit, 1);
      expect(h.level, TrustLevel.looksReal);
      expect(h.codes, containsAll(['voice_human', 'liveness_passed']));
    });

    test('ai windows during the response fail it even when the digits match', () {
      final h = Harness();
      h.windows(humanLogit, 3);
      final v = h.session.startLiveness();
      // A window is 4.04 s of audio ending at atMs: with a 2 s stride, the
      // windows ending 6 s and 8 s after the tap are the first two that hold
      // only audio from after it.
      h.windows(aiLogit, 4);
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // the User reads it out
      h.say('${v.digits.join(' ')} ${v.colourWord}'); // they repeat it
      expect(h.session.liveness!.status, LivenessStatus.failed);
      expect(h.level, TrustLevel.beCareful);
    });

    test('the User reading it twice is not the Other party repeating it', () {
      final h = Harness();
      h.windows(aiLogit, 3);
      final v = h.session.startLiveness();
      final right = '${v.digits.join(' ')} ${v.colourWord}';
      h.say(right, fromUser: true);
      h.say(right, fromUser: true);
      h.say([for (final d in v.digits) (d % 9) + 1].join(' '), fromUser: true);
      expect(h.session.liveness!.status, LivenessStatus.pending);
      expect(h.level, TrustLevel.beCareful);
      h.say(right); // now they repeat it
      expect(h.session.liveness!.status, LivenessStatus.passed);
    });

    test('a wrong answer that is not known to be the User still fails it', () {
      final h = Harness();
      final v = h.session.startLiveness();
      h.say('${v.digits.join(' ')} ${v.colourWord}', fromUser: true);
      h.say([for (final d in v.digits) (d % 9) + 1].join(' '));
      expect(h.session.liveness!.status, LivenessStatus.failed);
    });

    test('one challenge at a time; events are recorded', () {
      final h = Harness();
      final a = h.session.startLiveness();
      final b = h.session.startLiveness();
      expect(b.display, a.display);
      h.say(a.digits.join(' ')); // the User reads it out
      h.say(a.digits.join(' ')); // they repeat it
      final values = h.session.eventLog.where((e) => e.kind == TrustEventKind.liveness).map((e) => e.value);
      expect(values, ['started', 'passed']);
    });
  });
}

/// Returns the given values from nextInt, in order.
class _Fixed implements math.Random {
  _Fixed(this.values);
  final List<int> values;
  var _i = 0;

  @override
  int nextInt(int max) => values[_i++] % max;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}
