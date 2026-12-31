import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/models.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart';
import 'package:callsathi/features/promises/promise_tile.dart' show calendarDescription, calendarSlot, dueLabel;
import 'package:callsathi/features/promises/promises_screen.dart';
import 'package:callsathi/ui/pixel_voice_bars.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show endOfIstDayMs, istDayTimeMs, promisesSettledKey;
import 'package:callsathi_core/trust.dart' show parseTrustCsv;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late MemoryDatabase db;
  late MemoryRepo repo;
  setUp(() {
    db = MemoryDatabase.inMemory();
    seedSampleMemory(db);
    repo = MemoryRepo(db);
  });
  tearDown(() => db.close());

  int callId(String key) => db.db.select('SELECT id FROM call WHERE source_key = ?', [key]).first['id'] as int;

  test('every sample row is labelled is_sample; seeding twice adds nothing', () {
    expect(db.db.select('SELECT COUNT(*) n FROM call WHERE is_sample = 0').first['n'], 0);
    expect(db.db.select('SELECT COUNT(*) n FROM person WHERE is_sample = 0').first['n'], 0);
    final before = db.db.select('SELECT COUNT(*) n FROM call').first['n'];
    seedSampleMemory(db);
    expect(db.db.select('SELECT COUNT(*) n FROM call').first['n'], before);
    expect(repo.calls().where((c) => c.isReplay).single.isSample, isTrue);
  });

  test('no sample call starts in the future, at any time of day', () {
    for (final hour in [0, 7, 9, 12, 13, 14, 20, 23]) {
      final now = DateTime(2026, 12, 15, hour, 5);
      final m = MemoryDatabase.inMemory();
      addTearDown(m.close);
      seedSampleMemory(m, now: now);
      final latest = m.db.select('SELECT MAX(ended_at) AS t FROM call').first['t'] as int;
      expect(latest, lessThanOrEqualTo(now.millisecondsSinceEpoch), reason: 'seeded at $now');
    }
  });

  test('only Promises the User owes become Tasks, and only on Confirm', () {
    final ramesh = repo.promises(callId: callId(SampleKeys.ramesh));
    final mine = ramesh.singleWhere((p) => p.owedBy == OwedBy.user);
    final theirs = ramesh.firstWhere((p) => p.owedBy == OwedBy.other && !p.isPossible);
    expect(mine.taskState, 'draft');
    expect(theirs.taskState, isNull);

    repo.confirmTask(theirs.id, toCalendar: true);
    expect(repo.promises(callId: callId(SampleKeys.ramesh)).firstWhere((p) => p.id == theirs.id).taskState, isNull);

    repo.confirmTask(mine.id, toCalendar: true);
    final after = repo.promises(callId: callId(SampleKeys.ramesh)).firstWhere((p) => p.id == mine.id);
    expect(after.taskState, 'confirmed');
    expect(after.userConfirmed, isTrue);
  });

  group('a Task confirmed in Ask', () {
    PromiseRow mine() => repo
        .promises(callId: callId(SampleKeys.ramesh), includeClosed: true)
        .singleWhere((p) => p.owedBy == OwedBy.user);
    Map<String, Object?> saved() =>
        db.db.select('SELECT title, due_at, state FROM task WHERE promise_id = ?', [mine().id]).single;
    final friday = endOfIstDayMs(DateTime.utc(2026, 12, 18));

    for (final existing in [true, false]) {
      test('is saved as shown, ${existing ? 'over its draft' : 'with no Task yet'}', () {
        db.db.execute('UPDATE promise SET due_at = NULL WHERE id = ?', [mine().id]);
        if (!existing) db.db.execute('DELETE FROM task WHERE promise_id = ?', [mine().id]);
        repo.confirmTask(mine().id, toCalendar: false, task: (title: 'Send the advance', dueAt: friday));
        expect(saved(), {'title': 'Send the advance', 'due_at': friday, 'state': 'confirmed'});
        expect(mine().due, friday);
        expect(mine().dueAt, isNull, reason: 'no day was agreed on the call');
      });
    }

    test('one with no day clears the old one; any other confirm keeps what is there', () {
      repo.confirmTask(mine().id, toCalendar: false, task: (title: 'Send it', dueAt: null));
      expect(saved(), {'title': 'Send it', 'due_at': null, 'state': 'confirmed'});
      repo.confirmTask(mine().id, toCalendar: true);
      expect(saved()['title'], 'Send it');
    });

    test('the day agreed on the call stays the one the lists show', () {
      db.db.execute('UPDATE promise SET due_at = ? WHERE id = ?', [friday, mine().id]);
      repo.confirmTask(mine().id, toCalendar: false, task: (title: 'Send it', dueAt: friday + 86400000));
      expect(mine().due, friday);
    });

    test('its day puts it in order among the others', () {
      db.db.execute('UPDATE promise SET due_at = NULL WHERE id = ?', [mine().id]);
      repo.confirmTask(mine().id, toCalendar: false, task: (title: 'Send it', dueAt: 1000));
      expect(repo.promises().first.id, mine().id);
    });
  });

  test('Undo after "Mark done" reopens the Promise and restores its Task', () {
    PromiseRow mine() => repo
        .promises(callId: callId(SampleKeys.ramesh), includeClosed: true)
        .singleWhere((p) => p.owedBy == OwedBy.user);
    expect(mine().taskState, 'draft');
    repo.setPromiseStatus(mine().id, 'done');
    expect(mine().taskState, 'done');
    repo.setPromiseStatus(mine().id, 'open');
    expect(mine().taskState, 'draft');

    repo.confirmTask(mine().id, toCalendar: true);
    repo.setPromiseStatus(mine().id, 'done');
    // A fresh repo (the provider rebuilds on refresh) still restores it.
    MemoryRepo(db).setPromiseStatus(mine().id, 'open');
    expect(mine().taskState, 'confirmed');
  });

  test('Feat M1: Mark done also marks the Promise as the User\'s, so a later digest keeps it', () {
    final theirs = repo
        .promises(callId: callId(SampleKeys.ramesh))
        .firstWhere((p) => p.owedBy == OwedBy.other && !p.isPossible && !p.userConfirmed);
    repo.setPromiseStatus(theirs.id, 'done');
    // When, so the same words on a call read later do not bring it back.
    expect(db.getMetaJson(promisesSettledKey(theirs.callId)), contains('${theirs.id}'));
    final row = db.db.select('SELECT status, user_confirmed FROM promise WHERE id = ?', [theirs.id]).first;
    expect(row['status'], 'done');
    expect(row['user_confirmed'], 1);
  });

  test('Feat L7: the calendar text never puts "Probably:" mid-sentence', () {
    final call = DateTime(2026, 12, 3, 10).millisecondsSinceEpoch;
    expect(
      calendarDescription('Probably: Raju', call, owedBy: OwedBy.user),
      'Promised on a call with Raju (not confirmed) on 3 Dec.',
    );
    expect(calendarDescription('Mehta ji', call, owedBy: OwedBy.user), 'Promised to Mehta ji on a call on 3 Dec.');
    // One the Other party made is never worded as the User's.
    expect(calendarDescription('Mehta ji', call, owedBy: OwedBy.other), 'Promised by Mehta ji on a call on 3 Dec.');
    expect(
      calendarDescription('Probably: Raju', call, owedBy: OwedBy.other),
      'Promised on a call with Raju (not confirmed) on 3 Dec.',
    );
  });

  test('Feat L3: the tile shows the words said next to the date, and a time only when one was said', () {
    final dateOnly = endOfIstDayMs(DateTime.utc(2026, 12, 18));
    final timed = istDayTimeMs(DateTime.utc(2026, 12, 18), 12 * 60);
    expect(calendarSlot(timed).start.millisecondsSinceEpoch, timed);
    expect(calendarSlot(dateOnly).start, DateTime(2026, 12, 18, 9));
    expect(calendarSlot(dateOnly).end, DateTime(2026, 12, 18, 9, 30));
    final clock = RegExp(r'\d\d:\d\d');
    final a = dueLabel(dateOnly, 'kal tak', overdue: false);
    expect(a, startsWith('Due '));
    expect(a, endsWith(' · "kal tak"'));
    expect(a, isNot(contains(clock)));
    final b = dueLabel(timed, 'kal dopahar 12 baje tak', overdue: true);
    expect(b, startsWith('Was due '));
    expect(b, contains(clock));
    expect(b, endsWith(' · "kal dopahar 12 baje tak"'));
    expect(dueLabel(dateOnly, null, overdue: false), isNot(contains('"')));
  });

  test('the calibration CSV labels each real Call\'s trust rows with its mistake mark and keeps no text', () {
    final id = callId(SampleKeys.scam);
    // Sample rows stay out of the export.
    db.db.execute('DELETE FROM trust_event');
    expect(repo.calibrationCsv(), isNull);
    db.db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [id]);
    db.db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + 4200, 'lexicon', 'kyc', ? FROM call WHERE id = ?",
      ['{"phrase":"share the code, sir","weight":0.6,"strong":true}', id],
    );
    db.db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + 9000, 'voice', 'synthetic', ? FROM call WHERE id = ?",
      ['{"p":0.91,"windows":5}', id],
    );
    repo.setTrustMistake(id, true);
    final lines = repo.calibrationCsv()!.trim().split('\n');
    expect(lines.first, startsWith('call_id,mistake,final_level,'));
    expect(lines, hasLength(3));
    expect(lines[1], startsWith('$id,1,'));
    expect(lines[1], contains(',4200,lexicon,kyc,'));
    expect(lines[1], contains('weight'));
    expect(lines[1], isNot(contains('share the code')));
    expect(lines[2], contains(',9000,voice,synthetic,'));
    repo.setTrustMistake(id, false);
    expect(repo.calibrationCsv()!.split('\n')[1], startsWith('$id,0,'));
  });

  test('the threshold fit tool reads the calibration CSV this app exports', () {
    final id = callId(SampleKeys.scam);
    db.db.execute('DELETE FROM trust_event');
    db.db.execute("UPDATE call SET is_sample = 0, model_id = 'xlsr-indic-int8-v1' WHERE id = ?", [id]);
    // Shaped as TrustSession writes them: VoiceWindow.toJson plus thresholds.
    final events = [
      (2000, 'voice', 'unknown', '{"logit":-2.5,"model":"aasist-l-indic-v0.1","t":1,"weak":true,"latency_ms":612,"p":0.08,"t_lo":0.5,"t_hi":0.8}'),
      (3000, 'lexicon', 'kyc', '{"phrase":"share the code, sir","weight":0.6,"strong":true}'),
      (4000, 'voice', 'human', '{"logit":1.25,"model":"xlsr-indic-int8-v1","t":2,"latency_ms":540,"p":0.78,"t_lo":0.5,"t_hi":0.8}'),
      (5000, 'liveness', 'passed', '{"challenge":"4-7-2-9 neela","manual":false}'),
    ];
    for (final (t, kind, value, detail) in events) {
      db.db.execute(
        'INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + ?, ?, ?, ? FROM call WHERE id = ?',
        [t, kind, value, detail, id],
      );
    }
    final calls = parseTrustCsv(repo.calibrationCsv()!);
    final c = calls[id]!;
    expect(c.modelId, 'xlsr-indic-int8-v1');
    expect(c.livenessPassed, isTrue);
    expect(c.windows.map((w) => (w.logit, w.tMs, w.weak, w.latencyMs)), [
      (-2.5, 2000, true, 612),
      (1.25, 4000, false, 540),
    ]);
  });

  test('the exported CSV keeps each voice window\'s model, so NPU windows fit on their own', () {
    final id = callId(SampleKeys.scam);
    db.db.execute('DELETE FROM trust_event');
    // A call that started on the NPU and fell to int8: call.model_id is the last window's.
    db.db.execute("UPDATE call SET is_sample = 0, model_id = 'xlsr-aasist-indic-v0.1-int8' WHERE id = ?", [id]);
    final events = [
      (2000, '{"logit":-1.0,"model":"xlsr-aasist-indic-v0.1-fp16-npu","t":1,"latency_ms":61,"p":0.27}'),
      (4000, '{"logit":-0.5,"model":"xlsr-aasist-indic-v0.1-fp16-npu","t":2,"latency_ms":59,"p":0.38}'),
      (6000, '{"logit":-2.0,"model":"xlsr-aasist-indic-v0.1-int8","t":3,"latency_ms":280,"p":0.12}'),
    ];
    for (final (t, detail) in events) {
      db.db.execute(
        "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + ?, 'voice', 'human', ? FROM call WHERE id = ?",
        [t, detail, id],
      );
    }
    final c = parseTrustCsv(repo.calibrationCsv()!)[id]!;
    expect(c.windows.map((w) => w.modelId), [
      'xlsr-aasist-indic-v0.1-fp16-npu',
      'xlsr-aasist-indic-v0.1-fp16-npu',
      'xlsr-aasist-indic-v0.1-int8',
    ]);
  });

  test('low-confidence Promises are Possible Promises', () {
    final possible = repo.promises(callId: callId(SampleKeys.ramesh)).where((p) => p.isPossible).toList();
    expect(possible.map((p) => p.what), ['Send the remaining cement']);
  });

  test('"This was a mistake" puts a call in the calibration list, and unmarking takes it out', () {
    final id = callId(SampleKeys.scam);
    expect(repo.trustMistakes(), isEmpty);
    repo.setTrustMistake(id, true);
    expect(repo.trustMistakes().map((c) => c.id), [id]);
    repo.setTrustMistake(id, false);
    expect(repo.trustMistakes(), isEmpty);
  });

  test('scam signs after a call: read from Memory, risky only without a live result', () {
    final id = callId(SampleKeys.ramesh);
    db.db.execute("UPDATE call SET trust_level = 'unchecked', scam_signals_json = ? WHERE id = ?", [
      '[{"category":"remote_access","turn_idx":2},{"bad":1}]',
      id,
    ]);
    final call = repo.call(id)!;
    expect(call.scamSignals, [(category: 'remote_access', turnIdx: 2)]);
    expect(call.scamSignsUnchecked, isTrue);
    expect(repo.calls(filter: CallFilter.risky).map((c) => c.id), contains(id));
    // Marking the call a mistake clears the unchecked scam warning.
    repo.setTrustMistake(id, true);
    expect(repo.call(id)!.scamSignsUnchecked, isFalse);
    repo.setTrustMistake(id, false);
    expect(repo.call(id)!.scamSignsUnchecked, isTrue);
    // A live "Looks real" stands: the signs alone do not make it risky.
    db.db.execute("UPDATE call SET trust_level = 'looks_real' WHERE id = ?", [id]);
    expect(repo.call(id)!.scamSignsUnchecked, isFalse);
    expect(repo.calls(filter: CallFilter.risky).map((c) => c.id), isNot(contains(id)));
  });

  test('a call the Guard is still on reads as in progress, for 3 hours at most', () {
    final id = callId(SampleKeys.ramesh);
    final now = DateTime.now().millisecondsSinceEpoch;
    db.db.execute("UPDATE call SET source_key = 'live:abc', ended_at = NULL, started_at = ? WHERE id = ?", [now, id]);
    expect(repo.call(id)!.inProgress, isTrue);
    // A row the Guard never closed (it was killed) stops counting.
    db.db.execute('UPDATE call SET started_at = ? WHERE id = ?', [now - const Duration(hours: 4).inMilliseconds, id]);
    expect(repo.call(id)!.inProgress, isFalse);
    db.db.execute('UPDATE call SET started_at = ?, ended_at = ? WHERE id = ?', [now, now + 1000, id]);
    expect(repo.call(id)!.inProgress, isFalse);
  });

  test('a call still under way reads Checking, not Not checked, while the check runs', () {
    final id = callId(SampleKeys.ramesh);
    final now = DateTime.now().millisecondsSinceEpoch;
    db.db.execute(
      "UPDATE call SET source_key = 'live:abc', ended_at = NULL, started_at = ?, trust_level = 'unchecked' WHERE id = ?",
      [now, id],
    );
    void level(int t, String wire) => db.db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value) VALUES (?, ?, 'level', ?)",
      [id, now + t, wire],
    );
    level(500, 'checking');
    expect(repo.call(id)!.trustLevel, TrustLevel.checking);
    // The speaker went off: the live level is Not checked, and stays so.
    level(9000, 'unchecked');
    expect(repo.call(id)!.trustLevel, TrustLevel.notChecked);
    // After hang-up the stored level stands.
    level(12000, 'checking');
    db.db.execute('UPDATE call SET ended_at = ? WHERE id = ?', [now + 20000, id]);
    expect(repo.call(id)!.trustLevel, TrustLevel.notChecked);
  });

  test('Swap speakers flips labels, who owes what, and the draft Tasks', () {
    final id = callId(SampleKeys.ramesh);
    final before = repo.callDetail(id)!;
    repo.swapSpeakers(id);
    final after = repo.callDetail(id)!;
    for (var i = 0; i < before.turns.length; i++) {
      expect(after.turns[i].speaker, before.turns[i].speaker == 'user' ? 'other' : 'user');
    }
    final advance = after.promises.firstWhere((p) => p.what.startsWith('Send ₹5,000'));
    expect(advance.owedBy, OwedBy.other);
    expect(advance.taskState, isNull);
    final delivery = after.promises.firstWhere((p) => p.what.startsWith('Deliver 20 boxes'));
    expect(delivery.owedBy, OwedBy.user);
    expect(delivery.taskState, 'draft');
  });

  test('a possible clash: one day promised to two different People', () {
    final clashes = findClashes(repo.promises());
    expect(clashes.values.single, ['Mehta ji', 'Probably: Sunita']);
  });

  test('a User edit outranks the inferred name', () {
    final raju = repo.people().firstWhere((p) => p.displayName == 'Raju');
    repo.editPerson(raju.id, name: 'Raju Postman', role: 'dakiya');
    final p = repo.person(raju.id)!;
    expect(p.nameSource, 'user');
    expect(p.title, 'Raju Postman, dakiya');
    expect(repo.searchPeople('postman').map((x) => x.id), contains(raju.id));
  });

  test('deleting a Person erases their calls, Promises, Tasks, Notes and search rows', () async {
    final ramesh = repo.people().firstWhere((p) => p.displayName == 'Ramesh');
    final r = await repo.deletePerson(ramesh.id);
    expect(r.deleted, isTrue);
    expect(repo.person(ramesh.id), isNull);
    expect(repo.calls().where((c) => c.person.id == ramesh.id), isEmpty);
    expect(repo.promises().where((p) => p.personId == ramesh.id), isEmpty);
    expect(
      db.db
          .select('SELECT COUNT(*) n FROM task t LEFT JOIN promise p ON p.id = t.promise_id WHERE p.id IS NULL')
          .first['n'],
      0,
    );
    expect(repo.notes().where((n) => n.personId == ramesh.id), isEmpty);
    expect(repo.searchPassages('vitrified'), isEmpty);
    expect(db.db.select('SELECT COUNT(*) n FROM passage_fts WHERE passage_fts MATCH ?', ['vitrified']).first['n'], 0);
  });

  test('Mark as Private keeps the contact key and erases the data', () async {
    final mehta = repo.people().firstWhere((p) => p.displayName == 'Mehta ji');
    // A real Person: a Sample one leaves nothing in the gate (UI re-check N3).
    db.db.execute('UPDATE person SET is_sample = 0 WHERE id = ?', [mehta.id]);
    final r = await repo.markPrivate(mehta.id);
    expect(r.deleted, isTrue);
    expect(db.db.select('SELECT lookup_key FROM private_contact').map((r) => r['lookup_key']), ['mehta']);
    // The core lifecycle keeps one HMAC per number, never the number itself.
    final hmacs = db.db.select('SELECT hmac FROM private_number').map((r) => r['hmac'] as String).toList();
    expect(hmacs, hasLength(mehta.numbers.length));
    expect(hmacs.any(mehta.numbers.contains), isFalse);
    expect(repo.person(mehta.id), isNull);
  });

  test('FTS queries are built from words only', () {
    expect(MemoryRepo.ftsQuery('What did the "tile" guy quote?*'), '"tile" OR "guy" OR "quote"');
    expect(MemoryRepo.ftsQuery('?? ""'), isNull);
    expect(repo.searchPassages('mailman').first.personName, 'Probably: Raju');
    // English words find a Hindi call through the rewrite.
    expect(repo.searchPassages('tile price').first.quote, contains('Ramesh bol raha hoon'));
  });

  test('screens use the sample only while Memory has no calls of its own', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    final c = ProviderContainer(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs), memoryDatabaseProvider.overrideWithValue(real)],
    );
    addTearDown(c.dispose);
    expect(c.read(usingSampleProvider), isTrue);
    expect(c.read(callsProvider(CallFilter.all)), isNotEmpty);
    await c.read(memoryActionsProvider).seedSampleIntoMemory();
    expect(c.read(usingSampleProvider), isFalse);
    expect(c.read(callsProvider(CallFilter.all)).every((x) => x.isSample), isTrue);
  });

  test('adding a Saved contact to Private people erases what Memory already has about them', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    final c = ProviderContainer(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs), memoryDatabaseProvider.overrideWithValue(real)],
    );
    addTearDown(c.dispose);
    await c.read(memoryActionsProvider).seedSampleIntoMemory();
    final row = real.db
        .select(
          // An Unsaved person with one number: a picked contact with that
          // number is them. A Saved contact who only shares it is kept.
          'SELECT pp.person_id AS id, pp.e164 AS e164 FROM person_phone pp '
          'JOIN person p ON p.id = pp.person_id AND p.contact_lookup_key IS NULL '
          'JOIN call ON call.person_id = pp.person_id '
          'WHERE (SELECT count(*) FROM person_phone x WHERE x.person_id = pp.person_id) = 1 LIMIT 1',
        )
        .first;
    final personId = row['id'] as int;
    final e164 = row['e164'] as String;
    int calls() => real.db.select('SELECT COUNT(*) AS n FROM call WHERE person_id = ?', [personId]).first['n'] as int;
    expect(calls(), greaterThan(0));

    final contact = SavedContactInfo(lookupKey: 'lk-test', displayName: 'Someone', numbersE164: [e164]);
    final profile = c.read(profileProvider.notifier);
    expect(profile.newlyPrivatePeople(['lk-test'], contacts: [contact]), [personId]);
    expect(await profile.setPrivateKeys(['lk-test'], contacts: [contact]), [personId]);
    expect(calls(), 0);
    expect(real.db.select('SELECT 1 FROM person WHERE id = ?', [personId]), isEmpty);
    // Saving the same list again erases nothing more.
    expect(profile.newlyPrivatePeople(['lk-test'], contacts: [contact]), isEmpty);
  });

  test('pixel bars: stepped levels, rigid frames do not move, idle never empty', () {
    int lit(double v, {int t = 3, bool rigid = false}) =>
        PixelBarsPainter.litCells(levels: [v], i: 0, bars: 1, rows: 5, t: t, rigid: rigid);
    expect(lit(0.0, rigid: true), 0);
    expect(lit(1.0, rigid: true), 5);
    expect(lit(0.5, rigid: true), 3);
    expect({for (var t = 1; t < 30; t++) lit(0.5, t: t, rigid: true)}, {3});
    expect({for (var t = 1; t < 30; t++) lit(0.5, t: t)}.length, greaterThan(1));
    // Static frame (t = 0) equals the rigid value.
    expect(lit(0.5, t: 0), 3);
    expect(
      PixelBarsPainter.litCells(levels: const [], i: 0, bars: 8, rows: 5, t: 0, rigid: false),
      greaterThanOrEqualTo(1),
    );
  });

  test('pixel bars: fewer readings than bars spread across the width, oldest on the left', () {
    List<int> row(List<double> levels, int bars) => [
      for (var i = 0; i < bars; i++)
        PixelBarsPainter.litCells(levels: levels, i: i, bars: bars, rows: 5, t: 0, rigid: true),
    ];
    expect(row(const [0.0, 1.0], 4), [0, 0, 5, 5], reason: 'no run of repeats of the last reading');
    expect(row(const [0.0, 0.2, 0.6, 1.0], 2), [3, 5], reason: 'more readings than bars: the newest');
  });

  testWidgets('pixel bars fill the width they are given', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: SizedBox(width: 300, child: PixelVoiceBars(fill: true, cell: 5, gap: 2, live: false))),
      ),
    );
    expect(tester.getSize(find.byType(CustomPaint).last).width, 300);
    final painter = tester.widget<CustomPaint>(find.byType(CustomPaint).last).painter! as PixelBarsPainter;
    expect(painter.bars, 43, reason: '(300 + 2) / (5 + 2)');
    expect(painter.spread, isTrue);
  });

  test('MemoryRepo passage and people search work via LIKE fallback when FTS5 is unavailable', () {
    final noFts = MemoryDatabase.inMemory(fts5Available: false);
    addTearDown(noFts.close);
    expect(noFts.info.fts5, isFalse);
    seedSampleMemory(noFts);
    final noFtsRepo = MemoryRepo(noFts);

    final people = noFtsRepo.searchPeople('mailman');
    expect(people, isNotEmpty);
    expect(people.first.displayName, 'Raju');

    final passages = noFtsRepo.searchPassages('vitrified tiles');
    expect(passages, isNotEmpty);
    expect(passages.first.personName, 'Ramesh');

    final rajuId = people.first.id;
    expect(noFtsRepo.searchPassages('vitrified tiles', personId: rajuId), isEmpty);
    expect(noFtsRepo.searchPassages('parcel jaipur', personId: rajuId), isNotEmpty);
  });

  test('a blank name or business reaches the core as null, never an empty string', () {
    final blank = const UserProfile(name: '  ', business: '').toJson();
    expect(blank['name'], isNull);
    expect(blank['business'], isNull);
    final filled = const UserProfile(name: ' Ramesh ', business: 'Tiles').toJson();
    expect(filled['name'], 'Ramesh');
    expect(filled['business'], 'Tiles');
  });
}
