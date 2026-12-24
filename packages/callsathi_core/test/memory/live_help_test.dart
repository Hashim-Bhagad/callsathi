// "Help me on calls with Ramesh": who the User is asked about, how often, and
// that a yes ends with the Person.
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

const _day = 24 * 60 * 60 * 1000;

void main() {
  final clock = FakeClock();
  late MemoryDatabase db;
  late MemoryStore store;
  late LiveHelp help;
  setUp(() async {
    db = MemoryDatabase.inMemory();
    store = MemoryStore(db, gate: await PrivateGate.open(db, FakeSecretStore()), clock: clock);
    help = LiveHelp(db);
  });
  tearDown(() => db.close());

  var n = 0;
  int person({bool saved = true, String? role, bool sample = false}) {
    n++;
    db.db.execute(
      'INSERT INTO person(display_name, name_source, contact_lookup_key, role, last_call_at, is_sample, updated_at) '
      "VALUES (?, 'saved', ?, ?, ?, ?, 0)",
      ['Person $n', saved ? 'key$n' : null, role, n, sample ? 1 : 0],
    );
    return db.db.lastInsertRowId;
  }

  int call(int personId, {bool priced = true, bool promise = false, bool replay = false, String trust = 'looks_real'}) {
    n++;
    db.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level, is_replay) '
      "VALUES (?, ?, '+919812345678', 'in', ?, ?, ?)",
      [personId, 'k$n', n, trust, replay ? 1 : 0],
    );
    final id = db.db.lastInsertRowId;
    void entity(int? passage, String kind, String raw, [num? value]) => db.db.execute(
      'INSERT INTO entity(passage_id, call_id, kind, raw_text, value_num) VALUES (?, ?, ?, ?, ?)',
      [passage, id, kind, raw, value],
    );
    if (priced) {
      db.db.execute(
        'INSERT INTO passage(call_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) VALUES (?, 0, 0, 0, 0, 1000, ?)',
        [id, 'x'],
      );
      final p = db.db.lastInsertRowId;
      entity(p, 'amount', '65', 6500);
      entity(p, 'item', 'steel');
    }
    if (promise) {
      db.db.execute(
        'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, confidence, extraction_key) '
        "VALUES (?, ?, 'other', 'send it', 5, 0.9, ?)",
        [id, personId, 'x$n'],
      );
    }
    return id;
  }

  bool asks(int callId, [int at = 0]) => help.shouldAsk(callId, nowMs: at);

  test('asks after business with a Saved contact, and never turns it on', () {
    final p = person();
    expect(asks(call(p)), isTrue);
    expect(help.isOn(p), isFalse);
    expect(help.candidates().single.on, isFalse);
  });

  test('a dated Promise counts only beside something that is business', () {
    expect(asks(call(person(), priced: false, promise: true)), isFalse, reason: '"I will come by Friday"');
    final c = call(person(), priced: false, promise: true);
    db.db.execute("INSERT INTO entity(call_id, kind, raw_text) VALUES (?, 'quantity', '20 boxes')", [c]);
    expect(asks(c), isTrue);
  });

  test('never asks about these', () {
    expect(asks(call(person(saved: false))), isFalse, reason: 'an Unsaved person is read already');
    expect(asks(call(person(), priced: false)), isFalse, reason: 'no business');
    expect(asks(call(person(role: 'brother'))), isFalse, reason: 'family');
    expect(asks(call(person(role: 'School friend'))), isFalse, reason: 'a friend');
    expect(asks(call(person(sample: true))), isFalse, reason: 'a Sample');
    expect(asks(call(person(), replay: true)), isFalse, reason: 'a replay');
    expect(asks(call(person(), trust: 'likely_scam')), isFalse, reason: 'a Likely scam');
    expect(help.candidates(), isEmpty);
    expect(asks(call(person(role: 'business partner'))), isTrue);
  });

  test('"Not now" waits 30 days, a second one ends the asking', () {
    final p = person(), c = call(p);
    help.notNow(p, nowMs: 0);
    expect(asks(c, 29 * _day), isFalse);
    expect(asks(c, 30 * _day), isTrue);
    help.notNow(p, nowMs: 30 * _day);
    expect(asks(c, 4000 * _day), isFalse);
    expect(help.candidates(), hasLength(1), reason: 'Settings still offers them');
  });

  test('a choice ends the asking, and Undo brings it back', () {
    final p = person(), c = call(p);
    final before = help.stored(p);
    expect(help.set(p, on: true), isTrue);
    expect(help.isOn(p), isTrue);
    expect(asks(c), isFalse);
    help.restore(p, before);
    expect(help.isOn(p), isFalse);
    expect(asks(c), isTrue);
    help.set(p, on: false);
    expect(asks(c), isFalse, reason: 'turned off is an answer');
  });

  test('the list: on first, then the latest call', () {
    final a = person(), b = person(), friend = person(role: 'friend');
    call(a);
    call(b);
    help
      ..set(a, on: true)
      ..set(friend, on: true);
    expect([for (final p in help.candidates()) (p.personId, p.on)], [(friend, true), (a, true), (b, false)]);
  });

  test('only a Saved contact can have it on; an unreadable answer is not a yes', () {
    final unsaved = person(saved: false);
    expect(help.set(unsaved, on: true), isFalse);
    expect(help.set(999, on: true), isFalse);
    expect(db.getMeta(liveHelpKey(999)), isNull);
    final p = person();
    for (final bad in ['', 'yes', '[]', '{"on":"true"}']) {
      db.setMeta(liveHelpKey(p), bad);
      expect(help.isOn(p), isFalse, reason: bad);
    }
  });

  test('an erase or Private takes the yes with it: a reused id starts at no', () async {
    final life = PersonLifecycle(store: store, files: FakeCaptureFiles(), vectors: RecordingVectorIndex());
    for (final erase in [life.deletePerson, life.markPrivate]) {
      final p = person();
      help.set(p, on: true);
      await erase(p);
      expect(db.getMeta(liveHelpKey(p)), isNull);
      expect(help.isOn(p), isFalse);
      expect(person(), p, reason: 'the id is reused');
      expect(help.isOn(p), isFalse);
      db.db.execute('DELETE FROM person');
    }
  });

  test('a contact made Private is off even before their Memory is erased', () {
    final p = person();
    help.set(p, on: true);
    final key = db.db.select('SELECT contact_lookup_key AS k FROM person WHERE id = ?', [p]).single['k'];
    db.db.execute('INSERT INTO private_contact(lookup_key) VALUES (?)', [key]);
    expect(help.isOn(p), isFalse);
    expect(help.candidates(), isEmpty);
  });
}
