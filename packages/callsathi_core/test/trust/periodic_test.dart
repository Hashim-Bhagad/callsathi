import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Tier 2 every 20 s on Unsaved calls (FINAL_PLAN 6.2, SPEC "Scam-talk tier 2").
void main() {
  test('runs every 20 s on an Unsaved call with new speech, and its chips show', () async {
    final h = Harness(periodic: true);
    h.llm.enqueueJson(
      Harness.answer(
        chips: [
          {'kind': 'place', 'text': 'Andheri'},
        ],
      ),
    );
    h.windows(humanLogit, 3);
    h.say('parcel Andheri branch pe hai');
    h.advance(const Duration(seconds: 5));
    expect(h.llm.requests, isEmpty, reason: 'no strong hit and 20 s have not passed');
    h.advance(const Duration(seconds: 20));
    await pumpEventQueue();
    expect(h.llm.requests, hasLength(1));
    expect(h.state.chips.map((c) => c.rawText), contains('Andheri'));
    expect(h.session.eventLog.where((e) => e.kind == TrustEventKind.llm && e.detail?['periodic'] == true), isNotEmpty);
  });

  test('does not run again without new speech', () async {
    final h = Harness(periodic: true);
    h.llm.enqueueJson(Harness.answer());
    h.windows(humanLogit, 3);
    h.say('haan ji boliye');
    h.advance(const Duration(seconds: 20));
    await pumpEventQueue();
    h.advance(const Duration(seconds: 20));
    await pumpEventQueue();
    expect(h.llm.requests, hasLength(1));
  });

  test('never runs on a Saved contact call', () async {
    final h = Harness(periodic: true, party: PartyKind.savedContact, savedName: 'Mehta');
    h.windows(humanLogit, 3);
    h.say('haan ji boliye');
    h.advance(const Duration(seconds: 20));
    h.advance(const Duration(seconds: 20));
    await pumpEventQueue();
    expect(h.llm.requests, isEmpty);
  });

  test('call audio turned off: the words heard before it are not sent', () async {
    final h = Harness(periodic: true);
    h.windows(humanLogit, 3);
    h.say('haan ji boliye');
    h.session.setNoAudio(TrustReasons.audioOff);
    h.advance(const Duration(seconds: 40));
    await pumpEventQueue();
    expect(h.llm.requests, isEmpty);
  });

  test('stays off when the setting is off', () async {
    final h = Harness();
    h.windows(humanLogit, 3);
    h.say('haan ji boliye');
    h.advance(const Duration(seconds: 40));
    await pumpEventQueue();
    expect(h.llm.requests, isEmpty);
  });
}
