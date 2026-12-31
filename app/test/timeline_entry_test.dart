import 'package:callsathi/data/models.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:flutter_test/flutter_test.dart';

/// The call timeline in words, from events as the Guard stores them: codes
/// and check steps, never shown raw.
void main() {
  TrustEventRow ev(String kind, String? value, [Map<String, Object?> detail = const {}]) =>
      TrustEventRow(tMs: 0, kind: kind, value: value, detail: detail);

  test('a heard phrase names the scam sign in words', () {
    final e = timelineEntry(ev('lexicon', 'credential_request', {'category': 'credential_request', 'phrase': 'otp'}));
    expect(e?.text, 'Heard: asked for your OTP, PIN or password');
    expect(timelineEntry(ev('lexicon', 'fake_kyc'))!.text, startsWith('Heard: '));
    expect(timelineEntry(ev('lexicon', 'not_a_category')), isNull);
  });

  test('only the answer of the check shows, and says who said it', () {
    for (final step in ['requested', 'late', 'timeout', 'skipped', 'error', 'fallback']) {
      expect(timelineEntry(ev('llm', step, {'request': 1})), isNull, reason: step);
    }
    Map<String, Object?> answer(List<bool> byThem) => {
      'request': 1,
      'signals': [
        for (final b in byThem)
          {'category': 'credential_request', 'quote': 'OTP bata dijiye', 'said_by_other_party': b},
      ],
    };
    expect(timelineEntry(ev('llm', 'answered', answer([true])))!.text, 'Checked: they said it');
    expect(timelineEntry(ev('llm', 'answered', answer([false])))!.text, 'Checked: you said it, not them');
    expect(timelineEntry(ev('llm', 'answered', answer([])))!.text, 'Checked: no scam signs in what was said');
  });

  test('live check, OTP shield and the emergency SMS in words; unknown events are left out', () {
    expect(timelineEntry(ev('liveness', 'started'))!.text, 'Live check started');
    expect(timelineEntry(ev('liveness', 'passed'))!.text, 'Live check passed');
    expect(timelineEntry(ev('liveness', 'pending')), isNull);
    expect(timelineEntry(ev('otp', 'fired'))!.text, 'OTP shield shown');
    expect(timelineEntry(ev('otp', 'not_shown'))!.text, "OTP arrived, but the OTP shield couldn't open");
    expect(timelineEntry(ev('otp', 'not_fired')), isNull);
    expect(timelineEntry(ev('alert', 'sent'))!.text, 'SMS sent to your Emergency contact');
    expect(timelineEntry(ev('alert', 'failed'))!.text, "SMS to your Emergency contact didn't send");
    expect(timelineEntry(ev('alert', 'requested')), isNull);
    expect(timelineEntry(ev('voice', 'human', {'score': 0.1})), isNull);
    expect(timelineEntry(ev('something_new', 'x')), isNull);
  });

  test('an event that carries its own words keeps them', () {
    final e = timelineEntry(
      ev('llm', 'confirmed', {'text': 'What was said confirmed: a request for your OTP', 'code': 'credential_request'}),
    );
    expect(e?.text, contains('What was said confirmed'));
  });

  group('timeline times count from the answer, as the transcript does', () {
    const ring = 1765790000000;
    CallRow call({int? ended, int durationS = 39}) => CallRow(
      id: 1,
      person: const PersonRow(
        id: 1,
        displayName: 'Ramesh',
        nameSource: 'inferred',
        role: null,
        org: null,
        contactLookupKey: null,
        callCount: 1,
        lastCallAt: null,
        isSample: false,
        brief: null,
        numbers: ['+919811122233'],
        nameEvidence: null,
      ),
      e164: '+919811122233',
      direction: CallDirection.incoming,
      startedAt: ring,
      endedAt: ended,
      durationS: durationS,
      trustLevel: TrustLevel.notChecked,
      reasons: const [],
      trustMistake: false,
      audioPath: null,
      audioSource: AudioSource.none,
      audioExpiresAt: null,
      pinned: false,
      summary: const [],
      summaryIsDraft: false,
      recapDraft: null,
      ingestState: IngestState.indexed,
      isSample: false,
      isReplay: false,
      speakerConfidence: null,
      liveStreamed: true,
      speakerOnS: 39,
      modelId: null,
    );

    test('5 s of ringing are not counted, and nothing shows past the call', () {
      // Rang 5 s, talked 39 s, hung up 44 s after the first ring.
      final c = call(ended: ring + 44000);
      expect(timelineOffsetMs(ring + 5000, c), 0, reason: 'checking starts at the answer');
      expect(timelineOffsetMs(ring + 25000, c), 20000);
      expect(timelineOffsetMs(ring + 44800, c), 39000, reason: 'the level stamped after hang-up');
      expect(timelineOffsetMs(ring + 2000, c), 0, reason: 'before the answer');
    });

    test('a call with no end yet, or no talk time, counts from its start', () {
      expect(timelineOffsetMs(ring + 7000, call()), 7000);
      expect(timelineOffsetMs(ring + 7000, call(ended: ring + 9000, durationS: 0)), 7000);
      // A sample call is stored with no ring: the end is the start plus the talk.
      expect(timelineOffsetMs(ring + 7000, call(ended: ring + 39000)), 7000);
    });
  });
}
