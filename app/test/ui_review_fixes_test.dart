// Fixes from the UI review (Memory, Calls, Promises, Notes, widget) and the
// after-call review items in the app's data layer.
import 'dart:io';

import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/models.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart' show focusTurn, speakerLabel;
import 'package:callsathi/features/memory/person_screen.dart' show canSavePersonEdit;
import 'package:callsathi/features/promises/promise_tile.dart' show calendarSlot, isDateOnlyDue;
import 'package:callsathi/features/promises/promises_screen.dart' show findClashes;
import 'package:callsathi/platform/adapters/widget_refresher.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show endOfIstDayMs;
import 'package:callsathi_core/testing.dart' show RecordingWidgetRefresher;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _now = 1765800000000; // fixed "recent" time base for rows

/// A real (non-sample) Memory with Person [personId] and one call.
MemoryDatabase _realMemory({String? name = 'Mehta ji', String source = 'saved', String? lookup = 'mehta', String? evidence}) {
  final db = MemoryDatabase.inMemory();
  _person(db, 1, name: name, source: source, lookup: lookup, evidence: evidence, e164: '+919800000002');
  _call(db, 1, personId: 1, e164: '+919800000002', startedAt: _now);
  return db;
}

void _person(
  MemoryDatabase db,
  int id, {
  String? name,
  String source = 'saved',
  String? lookup,
  String? evidence,
  required String e164,
}) {
  db.db.execute(
    'INSERT INTO person(id, display_name, name_source, contact_lookup_key, name_evidence, updated_at) VALUES (?, ?, ?, ?, ?, 0)',
    [id, name, source, lookup, evidence],
  );
  db.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [e164, id]);
}

void _call(
  MemoryDatabase db,
  int id, {
  required int personId,
  required String e164,
  required int startedAt,
  String ingest = 'indexed',
  String? audio,
  int pinned = 0,
}) {
  db.db.execute(
    'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
    "audio_path, audio_source, pinned) VALUES (?, ?, ?, ?, 'in', ?, ?, 60, ?, ?, ?, ?)",
    [id, personId, 'k$id', e164, startedAt, startedAt + 60000, ingest, audio, audio == null ? 'none' : 'dialer', pinned],
  );
}

int _promise(
  MemoryDatabase db, {
  required int callId,
  required int personId,
  String owedBy = 'user',
  String what = 'Send the quote',
  int? dueAt,
  double confidence = 0.9,
  int needsReview = 0,
}) {
  db.db.execute(
    'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, confidence, needs_review, extraction_key) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    [callId, personId, owedBy, what, dueAt, confidence, needsReview, 'x${db.db.select('SELECT COUNT(*) n FROM promise').first['n']}$what'],
  );
  return db.db.lastInsertRowId;
}

/// A platform whose Proof-clip cut fails until [cutWorks] is set.
class _CutFails extends FakePlatformApi {
  bool cutWorks = false;
  @override
  Future<String?> cutProofClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String outPath,
  }) async {
    cuts.add((sourcePath, startMs, endMs, outPath));
    return cutWorks ? outPath : null;
  }
}

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

void main() {
  // ------------------------------------------------------------------ C3, H3, M9

  group('Notes', () {
    test('H3: addNote goes through the core: sections, search and an embedding job', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      final id = repo.addNote(body: 'Kajaria GVT 2x2: ₹48 per sq ft.', title: 'Tile pitch', kind: 'pitch');
      final sections = db.db.select('SELECT id FROM note_section WHERE note_id = ?', [id]);
      expect(sections, hasLength(1));
      final hit = db.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'kajaria'");
      expect(hit.single['rowid'], sections.single['id']);
      expect(db.db.select("SELECT 1 FROM job WHERE kind = 'embed_note'"), isNotEmpty);

      repo.updateNote(id, body: 'Somany Duragres: ₹42 per sq ft.', title: 'Tile pitch');
      expect(db.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'kajaria'"), isEmpty);
      expect(db.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'somany'"), hasLength(1));

      repo.deleteNote(id);
      expect(db.db.select('SELECT 1 FROM note_section'), isEmpty);
      expect(db.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'somany'"), isEmpty);
    });

    test('H3: the sample Notes are searchable too', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final db = c.read(sampleDatabaseProvider);
      expect(db.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'kajaria'"), hasLength(1));
    });

    testWidgets('C3: a Note written before the first call is saved in real Memory and outlives the sample',
        (tester) async {
      final real = MemoryDatabase.inMemory(); // no calls yet: the screens show the sample
      addTearDown(real.close);
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      final c = _containerOf(tester);
      expect(c.read(usingSampleProvider), isTrue);
      c.read(routerProvider).go(Routes.notes);
      await tester.pumpAndSettle();
      // The sample Notes are tagged and cannot be edited.
      expect(find.text('Tile pitch'), findsOneWidget);
      expect(find.text('SAMPLE'), findsWidgets);
      expect(find.textContaining('Notes you write are saved in your own Memory'), findsOneWidget);

      await tester.tap(find.text('New Note'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('noteBody')), 'Fitter charges ₹500 a day');
      await tester.tap(find.text('Pitch Note'));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final rows = real.db.select('SELECT id, kind FROM note');
      expect(rows.single['kind'], 'pitch');
      expect(real.db.select("SELECT 1 FROM note_fts WHERE note_fts MATCH 'fitter'"), isNotEmpty);
      expect(find.text('Fitter charges ₹500 a day'), findsOneWidget);

      // The first real call arrives: the sample goes, the User's Note stays.
      _person(real, 1, name: 'Mehta ji', lookup: 'mehta', e164: '+919800000002');
      _call(real, 1, personId: 1, e164: '+919800000002', startedAt: _now);
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(c.read(usingSampleProvider), isFalse);
      expect(find.text('Fitter charges ₹500 a day'), findsOneWidget);
      expect(find.text('Tile pitch'), findsNothing);
      expectNoFakeWord(tester);
    });

    testWidgets('M9: a Note can be edited and deleted, with Undo', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      final id = MemoryRepo(real).addNote(body: 'Old text', title: 'Rates');
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      final c = _containerOf(tester);
      c.read(routerProvider).go(Routes.notes);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ValueKey('noteMenu-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Note'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('noteBody')), 'New text');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT body FROM note WHERE id = ?', [id]).single['body'], 'New text');
      expect(find.text('New text'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('noteMenu-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT 1 FROM note'), isEmpty);
      expect(find.text('Note deleted.'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT body FROM note').single['body'], 'New text');
      expectNoFakeWord(tester);
    });

    testWidgets('M9: a cited Note far down the list is scrolled to', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      final repo = MemoryRepo(real);
      final ids = [for (var i = 0; i < 30; i++) repo.addNote(body: 'Note number $i\n\nwith a second paragraph\n\nand a third')];
      // The oldest Note is listed last.
      real.db.execute('UPDATE note SET updated_at = id');
      final section = real.db.select('SELECT id FROM note_section WHERE note_id = ? LIMIT 1', [ids.first]).single['id'] as int;
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      _containerOf(tester).read(routerProvider).push(Routes.noteSection(section));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('notesFocused')), findsOneWidget);
      expect(find.text('Note number 0\n\nwith a second paragraph\n\nand a third'), findsOneWidget);
    });
  });

  // ------------------------------------------------------------------ H5

  group('Proof clips', () {
    testWidgets('H5: a failed cut is marked failed with Retry and Delete, never "Cutting" forever', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      real.db.execute("UPDATE call SET audio_path = '/private/audio/a.m4a', audio_source = 'dialer' WHERE id = 1");
      real.db.execute("INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 'other', 1000, 4000, 'Kal aa jayenge')");
      final api = _CutFails();
      await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      final c = _containerOf(tester);
      c.read(routerProvider).push(Routes.call(1));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('Kal aa jayenge'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Make a Proof clip'));
      await tester.pumpAndSettle();

      final clip = real.db.select('SELECT id, file_path FROM proof_clip').single;
      final id = clip['id'] as int;
      expect(clip['file_path'], isNull);
      expect(find.textContaining("Couldn't cut the audio"), findsWidgets);
      final retry = find.byKey(ValueKey('clipRetry-$id'));
      await dragUntilFound(tester, retry, find.byType(Scrollable).first);
      expect(retry, findsOneWidget);
      expect(find.byKey(ValueKey('clipDelete-$id')), findsOneWidget);
      expect(find.text('Cutting the audio'), findsNothing);

      // Retry works once the cut does.
      api.cutWorks = true;
      ScaffoldMessenger.of(tester.element(retry)).removeCurrentSnackBar();
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT file_path FROM proof_clip WHERE id = ?', [id]).single['file_path'], isNotNull);
      expect(find.byKey(ValueKey('clipShare-$id')), findsOneWidget);
      expectNoFakeWord(tester);
    });

    test('H5: a clip with no file from an earlier run reads as failed, not cutting', () {
      final db = _realMemory();
      addTearDown(db.close);
      db.db.execute("UPDATE call SET audio_path = '/a.m4a', audio_source = 'dialer' WHERE id = 1");
      db.db.execute("INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 'other', 1000, 4000, 'x')");
      final repo = MemoryRepo(db);
      final id = repo.makeProofClip(1, repo.callDetail(1)!.turns.single);
      // The process that started the cut is gone: nothing marks it as cutting.
      final fresh = MemoryRepo(db).callDetail(1)!.proofClips.single;
      expect(fresh.failed, isTrue);
      repo.startCuttingProofClip(id);
      expect(MemoryRepo(db).callDetail(1)!.proofClips.single.cutting, isTrue);
      repo.endCuttingProofClip(id);

      // Delete removes it and unpins the call it pinned.
      expect(repo.call(1)!.pinned, isTrue);
      expect(repo.deleteProofClip(id), isNull);
      expect(db.db.select('SELECT 1 FROM proof_clip'), isEmpty);
      expect(repo.call(1)!.pinned, isFalse);
    });
  });

  // ------------------------------------------------------------------ H6, M13

  group('home-screen widget', () {
    test('H6: each refresh schedules the next 14 midnights, in order', () {
      final m = HomeScreenWidgetRefresher.midnightsAfter(DateTime(2026, 12, 31, 22, 15));
      expect(m, hasLength(HomeScreenWidgetRefresher.nights));
      expect(m.first, DateTime(2027, 1, 1, 0, 0, 5));
      for (var i = 1; i < m.length; i++) {
        expect(m[i].isAfter(m[i - 1]), isTrue);
      }
    });

    test('H6: the manifest registers the scheduled-update receiver with its re-arm actions', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final at = manifest.indexOf('es.antonborri.home_widget.HomeWidgetScheduledUpdateReceiver');
      expect(at, greaterThan(0));
      final entry = manifest.substring(at, manifest.indexOf('</receiver>', at));
      for (final a in [
        'android.intent.action.BOOT_COMPLETED',
        'android.intent.action.MY_PACKAGE_REPLACED',
        'android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED',
      ]) {
        expect(entry, contains(a));
      }
    });

    test('M13: the widget fits its rows by default and TalkBack hears every row', () {
      final info = File('android/app/src/main/res/xml/promises_widget_info.xml').readAsStringSync();
      expect(info, contains('android:minHeight="180dp"'));
      final kt = File('android/app/src/main/kotlin/com/callsathi/app/widget/PromisesWidgetProvider.kt').readAsStringSync();
      // Each row, count and line is its own tap target with its own words
      // (who, what, when), so none hides another.
      for (final words in ['R.string.widget_row_description', 'R.string.widget_count_description', 'R.string.widget_mark_done']) {
        expect(kt, contains(words));
      }
    });

    test('the call button fills in the number in the phone app and never calls by itself', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final saved = <String, Object?>{};
      const channel = MethodChannel('home_widget');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        if (call.method == 'saveWidgetData') saved[args['id'] as String] = args['data'];
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final kt = File('android/app/src/main/kotlin/com/callsathi/app/widget/PromisesWidgetProvider.kt').readAsStringSync();
      await HomeScreenWidgetRefresher().setCallBack((e164: '+919812345602', name: 'Ramesh'));
      expect(saved.values, ['+919812345602', 'Ramesh']);
      for (final key in saved.keys) {
        expect(kt, contains('"$key"'), reason: 'the widget reads what the app saves');
      }
      await HomeScreenWidgetRefresher().setCallBack(null);
      expect(saved.values, ['', '']);

      expect(kt, contains('Intent.ACTION_DIAL'));
      expect(kt, isNot(contains('ACTION_CALL')));
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), isNot(contains('permission.CALL_PHONE')));
    });
  });

  // ------------------------------------------------------------------ H10, M3, L2

  group('Promise counts', () {
    testWidgets('H10: screen, Home and widget agree; Check who owes is listed apart', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      _promise(real, callId: 1, personId: 1, what: 'Send the quote');
      _promise(real, callId: 1, personId: 1, what: 'Fitter on Friday', needsReview: 1);
      _promise(real, callId: 1, personId: 1, owedBy: 'other', what: 'Pay ₹8,000', needsReview: 1);
      final widget = RecordingWidgetRefresher();
      await MemoryRepo(real).refreshWidget(widget);

      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      // The Promises row on Home counts the same Tasks.
      expect(find.text('You owe 1 · Owed to you 0'), findsOneWidget);
      await openList(tester, 'Promises');
      final screen = (youOwe: find.text('You owe (1)'), owed: find.text('Owed to you (0)'));
      expect(screen.youOwe, findsOneWidget);
      expect(screen.owed, findsOneWidget);
      expect(widget.last!.youOwe, 1);
      expect(widget.last!.owedToYou, 0);
      expect(find.text('Check who owes\u20022', findRichText: true), findsOneWidget);
      expect(find.text('Fitter on Friday'), findsOneWidget);
      expect(find.text('Pay ₹8,000'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    test('M3: an unproven guessed name never names a Promise; a proven one says Probably', () {
      final db = _realMemory(name: 'Raju', source: 'inferred', lookup: null);
      addTearDown(db.close);
      _promise(db, callId: 1, personId: 1);
      expect(MemoryRepo(db).promises().single.personName, '+91 98000 00002');
      db.db.execute("UPDATE person SET name_evidence = 'self_intro' WHERE id = 1");
      expect(MemoryRepo(db).promises().single.personName, 'Probably: Raju');
    });

    test('M3, L2: clashes are told apart by Person, and past days are not clashes', () {
      PromiseRow p(int personId, String name, int dueAt) => PromiseRow(
        id: personId * 10 + dueAt % 7,
        callId: 1,
        personId: personId,
        personName: name,
        owedBy: OwedBy.user,
        what: 'x',
        amountPaise: null,
        dueAt: dueAt,
        duePhrase: null,
        status: 'open',
        confidence: 0.9,
        needsReview: false,
        userConfirmed: false,
        turnIdx: null,
        tStartMs: null,
        callStartedAt: 0,
        taskState: null,
        isSample: false,
      );
      final now = DateTime(2026, 12, 15, 10);
      final tomorrow = DateTime(2026, 12, 16, 11).millisecondsSinceEpoch;
      final yesterday = DateTime(2026, 12, 14, 11).millisecondsSinceEpoch;
      // Two different Unsaved people shown by the same words.
      expect(findClashes([p(1, 'Unsaved person', tomorrow), p(2, 'Unsaved person', tomorrow)], now: now), hasLength(1));
      expect(findClashes([p(1, 'A', yesterday), p(2, 'B', yesterday)], now: now), isEmpty);
    });
  });

  // ------------------------------------------------------------------ H11

  group('Calls paging and true counts', () {
    MemoryDatabase many(int n) {
      final db = _realMemory();
      for (var i = 2; i <= n; i++) {
        _call(db, i, personId: 1, e164: '+919800000002', startedAt: _now - i * 60000, audio: i.isEven ? '/a$i.m4a' : null, pinned: i % 50 == 0 ? 1 : 0);
      }
      return db;
    }

    test('H11: storageCounts and callCount count every call, past any page', () {
      final db = many(250);
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      expect(repo.calls(), hasLength(200));
      expect(repo.callCount(), 250);
      final s = repo.storageCounts();
      expect(s.calls, 250);
      expect(s.withAudio, 125);
      expect(s.pinned, 5);
      expect(repo.callCount(filter: CallFilter.pinned), 5);
      final older = repo.calls(limit: 100, offset: 200);
      expect(older, hasLength(50));
      expect(older.last.id, 250);
    });

    testWidgets('H11: the Calls feed shows older calls a page at a time', (tester) async {
      final db = many(150);
      addTearDown(db.close);
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      await openTab(tester, 'Calls');
      final more = find.byKey(const Key('showOlderCalls'));
      await dragUntilFound(tester, more, find.byType(Scrollable).first, dy: -3000);
      expect(find.text('Showing the newest 100 of 150 calls'), findsOneWidget);
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(more, findsNothing);
      await dragUntilFound(tester, find.byKey(const ValueKey('call-150')), find.byType(Scrollable).first, dy: -3000);
      expect(find.byKey(const ValueKey('call-150')), findsOneWidget);
    });
  });

  // ------------------------------------------------------------------ M2

  group('date-only due times', () {
    test('M2: a date-only Promise is due that day, and its calendar slot is 09:00 to 09:30', () {
      final due = endOfIstDayMs(DateTime.utc(2026, 12, 18));
      expect(isDateOnlyDue(due), isTrue);
      expect(isDateOnlyDue(DateTime(2026, 12, 18, 18).millisecondsSinceEpoch), isFalse);
      final slot = calendarSlot(due);
      expect(slot.start.hour, 9);
      expect(slot.end.difference(slot.start), const Duration(minutes: 30));
      expect(slot.start.day, DateTime.fromMillisecondsSinceEpoch(due).day);
    });

    testWidgets('M2: Add to calendar on a date-only Promise does not say 23:59', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      final due = endOfIstDayMs(DateTime.now().toUtc().add(const Duration(days: 3)));
      _promise(real, callId: 1, personId: 1, what: 'Send the quote', dueAt: due, confidence: 0.9);
      final api = FakePlatformApi();
      await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      await openList(tester, 'Promises');
      await tester.tap(find.widgetWithText(ActionChip, 'Add to calendar'));
      await tester.pumpAndSettle();
      expect(find.textContaining('23:59'), findsNothing);
      expect(find.textContaining(RegExp(r'^Due ')), findsWidgets);
    });
  });

  // ------------------------------------------------------------------ M4, M10, M14, L1

  group('Calls and Call detail', () {
    testWidgets('M4: scam signs found after the call can be marked a mistake', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      real.db.execute("INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 'other', 1000, 4000, 'OTP batao')");
      real.db.execute('''UPDATE call SET scam_signals_json = '[{"category":"credential_request","turn_idx":0}]' WHERE id = 1''');
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      _containerOf(tester).read(routerProvider).push(Routes.call(1));
      await tester.pumpAndSettle();
      final mistake = find.text('This was a mistake');
      await dragUntilFound(tester, mistake, find.byType(Scrollable).first);
      expect(mistake, findsOneWidget);
      await tester.tap(mistake);
      await tester.pumpAndSettle();
      expect(real.db.select('SELECT trust_mistake FROM call WHERE id = 1').single['trust_mistake'], 1);
    });

    testWidgets('M10: the feed says which calls wait for a newer summary and which need Try again', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      _call(real, 2, personId: 1, e164: '+919800000002', startedAt: _now - 60000, ingest: 'needs_reprocessing');
      _call(real, 3, personId: 1, e164: '+919800000002', startedAt: _now - 120000, ingest: 'failed');
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      expect(find.text('1 call waits for a newer summary. The words are saved.'), findsOneWidget);
      expect(find.textContaining('still being turned into text'), findsNothing);
      expect(find.text("1 call didn't finish. Open to try again."), findsOneWidget);
      await tester.tap(find.byKey(const Key('toDoFailed')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tryAgain')), findsNothing); // no audio or words: nothing to try from
      expect(find.text('Failed'), findsWidgets);
    });

    testWidgets('M14: Call rows say the direction and the pin to TalkBack; the logo is read once', (tester) async {
      final real = _realMemory();
      addTearDown(real.close);
      real.db.execute('UPDATE call SET pinned = 1 WHERE id = 1');
      final handle = tester.ensureSemantics();
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
      expect(find.bySemanticsLabel(RegExp(r'CallSathi.*CallSathi')), findsNothing);
      await openTab(tester, 'Calls');
      expect(find.bySemanticsLabel(RegExp('Incoming call')), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('Pinned')), findsWidgets);
      expect(find.bySemanticsLabel(RegExp(r'CallSathi.*CallSathi')), findsNothing);
      handle.dispose();
    });

    test('L1: the cited line, and the two unsure voices told apart', () {
      TurnRow t(int idx, int ms, String speaker, [String? id]) =>
          TurnRow(idx: idx, speaker: speaker, tStartMs: ms, tEndMs: ms + 900, text: 'x', speakerId: id);
      final turns = [t(0, 2000, 'unknown', '0'), t(1, 4000, 'unknown', '1')];
      expect(focusTurn(turns, 500), isNull); // before the first line: nothing to scroll to
      expect(focusTurn(const [], 3000), isNull);
      expect(focusTurn(turns, 4200)!.idx, 1);
      // Exact start time wins even when the next line begins within 500 ms.
      final tight = [t(12, 62000, 'other'), t(13, 62300, 'user')];
      expect(focusTurn(tight, 62000)!.idx, 12);
      expect(focusTurn(tight, 62200)!.idx, 12);
      expect(focusTurn(tight, 62300)!.idx, 13);
      const p = PersonRow(
        id: 1,
        displayName: 'Raju',
        nameSource: 'inferred',
        role: null,
        org: null,
        contactLookupKey: null,
        callCount: 1,
        lastCallAt: null,
        isSample: false,
        brief: null,
        numbers: ['+919800000002'],
        nameEvidence: null,
      );
      expect(speakerLabel(turns[0], p, turns), 'Speaker 1');
      expect(speakerLabel(turns[1], p, turns), 'Speaker 2');
      // An unproven guessed name is not put on the Other party's lines.
      expect(speakerLabel(t(2, 5000, 'other'), p, turns), 'Other party');
    });
  });

  // ------------------------------------------------------------------ M5

  test('M5: a role alone can be saved for an Unsaved person; a name is never cleared', () {
    const unnamed = PersonRow(
      id: 1,
      displayName: null,
      nameSource: 'inferred',
      role: null,
      org: null,
      contactLookupKey: null,
      callCount: 1,
      lastCallAt: null,
      isSample: false,
      brief: null,
      numbers: ['+919800000002'],
      nameEvidence: null,
    );
    expect(canSavePersonEdit(unnamed, '', 'courier'), isTrue);
    expect(canSavePersonEdit(unnamed, '', ''), isFalse);
    const named = PersonRow(
      id: 2,
      displayName: 'Raju',
      nameSource: 'user',
      role: 'courier',
      org: null,
      contactLookupKey: null,
      callCount: 1,
      lastCallAt: null,
      isSample: false,
      brief: null,
      numbers: ['+919800000003'],
      nameEvidence: null,
    );
    expect(canSavePersonEdit(named, '', 'courier'), isFalse);
    expect(canSavePersonEdit(named, 'Raju', 'courier'), isFalse);
    expect(canSavePersonEdit(named, 'Raju', 'dakiya'), isTrue);
  });

  // ------------------------------------------------------------------ after-call H7, L1

  group('after-call review', () {
    test('H7: Hindi words keep their vowel signs, and a one-letter Indic word is kept', () {
      expect(MemoryRepo.ftsQuery('पैसे कब'), '"पैसे" OR "कब"');
      expect(MemoryRepo.ftsQuery('a 5 क'), '"क"');
      expect(MemoryRepo.ftsQuery('the what'), isNull);
    });

    test('H7: searchPassages finds a Hindi passage', () {
      final db = _realMemory();
      addTearDown(db.close);
      db.db.execute("INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 'other', 0, 3000, 'पैसे कल भेज दूंगा')");
      db.db.execute(
        "INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) "
        "VALUES (7, 1, 1, 0, 0, 0, 0, 3000, 'पैसे कल भेज दूंगा')",
      );
      db.db.execute("INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (7, '', '', '', 'पैसे कल भेज दूंगा')");
      final hits = MemoryRepo(db).searchPassages('पैसे');
      expect(hits.single.passage.id, 7);
      expect(hits.single.personName, 'Mehta ji');
    });

    test('L1: cancelling removes the Task, and confirming a Task cannot reopen a closed Promise', () {
      final db = _realMemory();
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      final a = _promise(db, callId: 1, personId: 1, what: 'A');
      repo.confirmTask(a, toCalendar: false);
      expect(db.db.select('SELECT state FROM task WHERE promise_id = ?', [a]).single['state'], 'confirmed');
      repo.setPromiseStatus(a, 'cancelled');
      expect(db.db.select('SELECT 1 FROM task WHERE promise_id = ?', [a]), isEmpty);
      repo.confirmTask(a, toCalendar: true);
      expect(db.db.select('SELECT 1 FROM task WHERE promise_id = ?', [a]), isEmpty);

      final b = _promise(db, callId: 1, personId: 1, what: 'B');
      repo.setPromiseStatus(b, 'done');
      expect(db.db.select('SELECT user_confirmed FROM promise WHERE id = ?', [b]).single['user_confirmed'], 1);
      // A Promise closed before Mark done started recording the User's
      // confirmation must also be left alone by confirmTask.
      db.db.execute('UPDATE promise SET user_confirmed = 0 WHERE id = ?', [b]);
      repo.confirmTask(b, toCalendar: true);
      expect(db.db.select('SELECT 1 FROM task WHERE promise_id = ?', [b]), isEmpty);
      expect(db.db.select('SELECT user_confirmed FROM promise WHERE id = ?', [b]).single['user_confirmed'], 0);
    });
  });
}
