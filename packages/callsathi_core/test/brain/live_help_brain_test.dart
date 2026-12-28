// A standing yes for one Saved contact: their calls get live text with no
// tap, nobody else's do, and turning it off ends it during the call.
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

const _other = SavedContactInfo(lookupKey: 'other', displayName: 'Vikram', numbersE164: [second]);

void main() {
  late Script h;
  setUp(() async {
    h = Script();
    await h.init();
    h.contacts.contacts.addAll([saved, _other]);
  });
  tearDown(() => h.close());

  late final settings = const BrainSettings(userName: 'Asha', allowSavedOptIn: true);
  LiveHelp help() => LiveHelp(h.db);
  int personOf(SavedContactInfo c) => h.store.people.ensureForNumber(c.numbersE164.single, contact: c);
  Future<void> changed([BrainSettings? s]) async {
    h.brain.onCommand(SettingsChanged(s ?? settings));
    await flush();
  }

  test('only the chosen Saved contact is heard without a tap', () async {
    help().set(personOf(saved), on: true);
    await h.active();
    expect(h.sockets, hasLength(1));
    h.sockets.single.setConnected(true);
    await flush();
    h.pcm();
    await flush();
    expect(h.sockets.single.audioBytes, greaterThan(0));
    await h.confirm();
    expect(h.states.last.level, r, reason: 'the full Trust check runs');
    h.hang();
    await h.advance(1);
    await h.active(number: second);
    await h.audio(2);
    expect(h.sockets, hasLength(1), reason: 'nobody else is heard');
  });

  test('off sends nothing', () async {
    help().set(personOf(saved), on: false);
    await h.active();
    await h.audio(3);
    expect(h.sockets, isEmpty);
    expect(h.brain.canOfferHelp(h.brain.token!), isFalse, reason: 'no tap, no offer');
  });

  test('a changed rate from a Saved contact shows with no tap', () async {
    final p = personOf(saved);
    help().set(p, on: true);
    h.db.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, is_replay) VALUES (?, ?, ?, ?, ?, 0)',
      [p, 'old', first, 'in', h.now - 86400000],
    );
    final call = h.db.db.lastInsertRowId;
    h.db.db.execute(
      'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, 0, ?, 0, 1500, ?)',
      [call, 'other', 'Steel ka rate 60 rupaye kilo hai'],
    );
    h.db.db.execute(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
      'VALUES (?, ?, 0, 0, 0, 0, 9000, ?, ?, ?)',
      [call, p, 'Steel ka rate 60 rupaye kilo hai', 'Steel is ₹60 per kg.', 'steel rate'],
    );
    final passage = h.db.db.lastInsertRowId;
    for (final (kind, raw, value, unit) in [
      ('amount', '60 rupaye kilo', 6000, 'paise'),
      ('item', 'steel', null, null),
    ]) {
      h.db.db.execute(
        'INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit) VALUES (?, ?, 0, ?, ?, ?, ?)',
        [passage, call, kind, raw, value, unit],
      );
    }
    final assists = <LiveAssist>[];
    h.brain.assists.listen(assists.add);
    await h.active();
    h.sockets.single.setConnected(true);
    await flush();
    h.sockets.single.emitFinal('Steel ka rate 65 rupaye kilo hai', startS: 1);
    await flush();
    expect(h.views.last.lastQuote?.amountPaise, 6000);
    expect(assists.where((x) => x.kind == LiveAssistKind.quote).last.changedQuote?.amountPaise, 6000);
  });

  test('turned off during the call: the live text stops, what was heard stays', () async {
    final p = personOf(saved);
    help().set(p, on: true);
    await h.active();
    h.sockets.single.setConnected(true);
    await flush();
    await h.confirm();
    help().set(p, on: false);
    await changed();
    expect(h.views.last.streaming, isFalse);
    final sent = h.sockets.single.audioBytes;
    await h.audio(2);
    expect(h.sockets, hasLength(1));
    expect(h.sockets.single.audioBytes, sent);
    expect(h.states.last.level, r, reason: 'a warning is never cleared by it');
  });

  test('turned on during the call starts it', () async {
    final p = personOf(saved);
    await h.active();
    expect(h.sockets, isEmpty);
    help().set(p, on: true);
    await changed();
    expect(h.sockets, hasLength(1));
  });

  test('"Check words on every call" still works, and off ends it for people with no yes', () async {
    final all = settings.copyWith(liveCheckAllCalls: true);
    await changed(all);
    await h.active();
    expect(h.sockets, hasLength(1));
    await changed();
    await h.audio(1);
    expect(h.views.last.streaming, isFalse);
    expect(h.sockets, hasLength(1));
  });

  test('a tap offers it once; the yes is kept, and settings never end a tapped call', () async {
    await h.active();
    final token = h.brain.token!;
    h.brain.onCommand(HelpOnEveryCall(token));
    expect(help().isOn(personOf(saved)), isFalse, reason: 'not before the tap for this call');
    h.brain.onCommand(CheckWhatTheyAreSaying(token));
    await flush();
    expect(h.brain.canOfferHelp(token), isTrue);
    expect(h.brain.canOfferHelp('stale'), isFalse);
    await changed();
    h.sockets.single.setConnected(true);
    await flush();
    expect(h.views.last.streaming, isTrue);
    h.brain.onCommand(HelpOnEveryCall(token));
    await flush();
    expect(help().isOn(personOf(saved)), isTrue);
    expect(h.brain.canOfferHelp(token), isFalse);
  });

  test('a Private person: never, whatever is stored', () async {
    final p = personOf(saved);
    help().set(p, on: true);
    h.store.gate.addContact(saved);
    await h.active();
    await h.audio(2);
    await changed(settings.copyWith(liveCheckAllCalls: true));
    expect(h.sockets, isEmpty);
    h.brain.onCommand(CheckWhatTheyAreSaying(h.brain.token!));
    expect(h.brain.canOfferHelp(h.brain.token!), isFalse);
  });

  test('a replay is never helped by a real yes', () async {
    help().set(personOf(saved), on: true);
    await changed(settings.copyWith(liveCheckAllCalls: true));
    h.brain.replayWav(Uint8List.fromList([...IoCaptureFiles.wavHeader(64000), ...Uint8List(64000)]), e164: first);
    await flush();
    await h.advance(1000);
    // The demo uses its own simulated text, never the paid live text.
    expect(h.sockets, isEmpty);
    expect(h.brain.canOfferHelp(h.brain.token!), isFalse);
  });
}
