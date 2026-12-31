// The home-screen widget: the data the app saves for it, the ticks it sends
// back (Mark done and Undo, run in home_widget's background engine), and the
// links its taps open.
import 'dart:convert';
import 'dart:io';

import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/promises/promise_tile.dart' show PromiseTile;
import 'package:callsathi/platform/adapters/widget_refresher.dart';
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/platform/widget_actions.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/theme/tokens.dart' show Palette;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show endOfIstDayMs;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _now = 1765800000000;

/// A real (non-sample) Memory with one Saved contact and one call.
MemoryDatabase _memory() {
  final db = MemoryDatabase.inMemory();
  db.db.execute(
    "INSERT INTO person(id, display_name, name_source, contact_lookup_key, updated_at) VALUES (1, 'Ramesh', 'saved', 'r', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  db.db.execute(
    'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
    "audio_source) VALUES (1, 1, 'k1', '+919800000002', 'in', ?, ?, 60, 'indexed', 'none')",
    [_now, _now + 60000],
  );
  return db;
}

int _promise(MemoryDatabase db, {String owedBy = 'user', String what = 'Send the quote', int? dueAt}) {
  db.db.execute(
    'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, confidence, needs_review, extraction_key) '
    'VALUES (1, 1, ?, ?, ?, 0.9, 0, ?)',
    [owedBy, what, dueAt, 'x$what'],
  );
  return db.db.lastInsertRowId;
}

String _status(MemoryDatabase db, int id) => db.db.select('SELECT status FROM promise WHERE id = ?', [id]).single['status'] as String;

/// home_widget's channel, recording what is saved, as the widget reads it.
Map<String, Object?> _mockHomeWidget() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final saved = <String, Object?>{};
  const channel = MethodChannel('home_widget');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final args = call.arguments as Map;
    switch (call.method) {
      case 'saveWidgetData':
        final id = args['id'] as String;
        if (args['data'] == null) {
          saved.remove(id);
        } else {
          saved[id] = args['data'];
        }
        return true;
      case 'getWidgetData':
        return saved[args['id'] as String] ?? args['defaultValue'];
    }
    return true;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return saved;
}

List<Map<String, Object?>> _rows(Map<String, Object?> saved) =>
    (jsonDecode(saved[HomeScreenWidgetRefresher.rowsKey]! as String) as List).cast<Map<String, Object?>>();

final _kotlin = File('android/app/src/main/kotlin/com/callsathi/app/widget/PromisesWidgetProvider.kt').readAsStringSync();

void main() {
  group('what the app saves for the widget', () {
    test('one row per open Promise: id, side, who, what, due and whether a time was said', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      final dateOnly = endOfIstDayMs(DateTime.fromMillisecondsSinceEpoch(_now + 86400000));
      final a = _promise(db, what: 'Deliver 20 boxes', dueAt: dateOnly);
      final b = _promise(db, owedBy: 'other', what: 'Send ₹5,000 advance', dueAt: _now + 3 * 3600000);
      final c = _promise(db, what: 'Share photos');
      await MemoryRepo(db).refreshWidget(HomeScreenWidgetRefresher());

      expect(_rows(saved), [
        // Soonest first, no date last.
        {'id': b, 'owe': false, 'who': 'Ramesh', 'what': 'Send ₹5,000 advance', 'due': _now + 3 * 3600000, 'dateOnly': false},
        {'id': a, 'owe': true, 'who': 'Ramesh', 'what': 'Deliver 20 boxes', 'due': dateOnly, 'dateOnly': true},
        {'id': c, 'owe': true, 'who': 'Ramesh', 'what': 'Share photos', 'due': null, 'dateOnly': false},
      ]);
      expect(saved[HomeScreenWidgetRefresher.newInquiriesKey], '0');
      expect(saved['cs_widget_you_owe'], '2');
      expect(saved['cs_widget_owed_to_you'], '1');
      final due = (jsonDecode(saved[HomeScreenWidgetRefresher.dueKey]! as String) as List).cast<Map<String, Object?>>();
      expect(due, [
        {'id': b, 'due': _now + 3 * 3600000, 'dateOnly': false},
        {'id': a, 'due': dateOnly, 'dateOnly': true},
      ]);
    });

    test('more than 12 dated Promises still save every due time for the header count', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      for (var i = 0; i < 15; i++) {
        _promise(db, what: 'Overdue $i', dueAt: _now - (i + 1) * 3600000);
      }
      _promise(db, what: 'No date');
      await MemoryRepo(db).refreshWidget(HomeScreenWidgetRefresher());

      expect(_rows(saved), hasLength(12));
      final due = (jsonDecode(saved[HomeScreenWidgetRefresher.dueKey]! as String) as List).cast<Map<String, Object?>>();
      expect(due, hasLength(15));
      expect(saved['cs_widget_you_owe'], '16');
      expect(_kotlin, contains('KEY_DUE = "${HomeScreenWidgetRefresher.dueKey}"'));
      expect(_kotlin, contains('ZoneOffset.ofHoursMinutes(5, 30)'));
    });

    test('the widget reads every key the app saves, and the same Undo window', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      _promise(db);
      final widget = HomeScreenWidgetRefresher();
      await MemoryRepo(db).refreshWidget(widget);
      await widget.setUndo(1, 'Send the quote', DateTime.fromMillisecondsSinceEpoch(_now));
      for (final key in [...saved.keys, HomeScreenWidgetRefresher.pendingDoneKey]) {
        // The three text lines are read by one prefix.
        expect(_kotlin, contains(key.startsWith('cs_widget_next_') ? '"cs_widget_next_"' : '"$key"'), reason: key);
      }
      expect(_kotlin, contains('UNDO_WINDOW_MS = ${HomeScreenWidgetRefresher.undoWindow.inMinutes} * 60_000L'));
    });

    test('a redraw is scheduled when Undo runs out, next to the midnights', () {
      final now = DateTime(2026, 12, 18, 22, 0);
      final undoAt = now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch;
      final times = HomeScreenWidgetRefresher.redrawTimes(now, undoAtMs: undoAt);
      expect(times.first, DateTime(2026, 12, 18, 22, 4, 1));
      expect(times, hasLength(HomeScreenWidgetRefresher.nights + 1));
      // One that already ran out adds nothing.
      final old = now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch;
      expect(HomeScreenWidgetRefresher.redrawTimes(now, undoAtMs: old), HomeScreenWidgetRefresher.midnightsAfter(now));
      expect(HomeScreenWidgetRefresher.redrawTimes(now), HomeScreenWidgetRefresher.midnightsAfter(now));
    });

    test('a saved tick is taken off the pending list, and only that one', () {
      expect(HomeScreenWidgetRefresher.withoutPending('42@1,43@2', 42), '43@2');
      expect(HomeScreenWidgetRefresher.withoutPending('42@1', 42), '');
      expect(HomeScreenWidgetRefresher.withoutPending('142@1,42@2', 42), '142@1');
    });
  });

  group('ticks from the widget', () {
    test('only callsathi://widget/done or /reopen with a numeric id', () {
      expect(WidgetAction.parse(Uri.parse('callsathi://widget/done?id=42'))?.promiseId, 42);
      expect(WidgetAction.parse(Uri.parse('callsathi://widget/reopen?id=7'))?.kind, WidgetActionKind.reopen);
      for (final bad in [
        'callsathi://widget/done',
        'callsathi://widget/done?id=x',
        'callsathi://widget/delete?id=1',
        'callsathi://app/done?id=1',
        'https://widget/done?id=1',
      ]) {
        expect(WidgetAction.parse(Uri.parse(bad)), isNull, reason: bad);
      }
      expect(WidgetAction.parse(null), isNull);
      const a = WidgetAction(WidgetActionKind.done, 9);
      expect(WidgetAction.parse(a.toUri())?.promiseId, 9);
    });

    test('Mark done goes the Promises screen way: Task done too, Undo offered, widget redrawn', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      final id = _promise(db, what: 'Deliver 20 boxes');
      final other = _promise(db, what: 'Visit the site');
      repo.confirmTask(id, toCalendar: false);
      saved[HomeScreenWidgetRefresher.pendingDoneKey] = '$id@1,$other@2';
      final at = DateTime.fromMillisecondsSinceEpoch(_now);
      final widget = HomeScreenWidgetRefresher(now: () => at);

      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.done, id), widget: widget, now: at), isTrue);
      expect(_status(db, id), 'done');
      expect(db.db.select('SELECT state FROM task WHERE promise_id = ?', [id]).single['state'], 'done');
      expect(saved[HomeScreenWidgetRefresher.undoIdKey], '$id');
      expect(saved[HomeScreenWidgetRefresher.undoWhatKey], 'Deliver 20 boxes');
      expect(saved[HomeScreenWidgetRefresher.undoAtKey], '$_now');
      expect(saved[HomeScreenWidgetRefresher.pendingDoneKey], '$other@2');
      expect(_rows(saved).map((r) => r['id']), [other]);
      expect(saved['cs_widget_you_owe'], '1');

      // Undo: open again, with its Task back as it was.
      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.reopen, id), widget: widget, now: at), isTrue);
      expect(_status(db, id), 'open');
      expect(db.db.select('SELECT state FROM task WHERE promise_id = ?', [id]).single['state'], 'confirmed');
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoIdKey), isFalse);
      expect(_rows(saved).map((r) => r['id']), containsAll([id, other]));
    });

    test('a widget that was out of date never brings back a cancelled Promise', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      final id = _promise(db);
      repo.setPromiseStatus(id, 'cancelled');
      saved[HomeScreenWidgetRefresher.pendingDoneKey] = '$id@1';
      final widget = HomeScreenWidgetRefresher();
      final at = DateTime.fromMillisecondsSinceEpoch(_now);

      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.done, id), widget: widget, now: at), isFalse);
      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.reopen, id), widget: widget, now: at), isFalse);
      expect(_status(db, id), 'cancelled');
      expect(saved.containsKey(HomeScreenWidgetRefresher.pendingDoneKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoIdKey), isFalse);
      // A Promise that is gone is no error either.
      expect(await applyWidgetAction(repo, const WidgetAction(WidgetActionKind.done, 999), widget: widget, now: at), isFalse);
    });

    test('refresh clears Undo when the Promise is reopened, its Person is deleted, or the window passed', () async {
      final saved = _mockHomeWidget();
      final db = _memory();
      addTearDown(db.close);
      final repo = MemoryRepo(db);
      final id = _promise(db, what: 'Deliver 20 boxes');
      final other = _promise(db, what: 'Visit the site');
      var clock = DateTime.fromMillisecondsSinceEpoch(_now);
      final widget = HomeScreenWidgetRefresher(now: () => clock);

      // Tick done on widget: Undo stays while the Promise is still done and within 5 min.
      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.done, id), widget: widget, now: clock), isTrue);
      clock = clock.add(const Duration(minutes: 2));
      // Unrelated refresh keeps valid Undo.
      repo.setPromiseStatus(other, 'done');
      await repo.refreshWidget(widget);
      expect(saved[HomeScreenWidgetRefresher.undoIdKey], '$id');
      expect(saved[HomeScreenWidgetRefresher.undoWhatKey], 'Deliver 20 boxes');

      // Reopened in the app: Undo keys are cleared on refresh.
      repo.setPromiseStatus(id, 'open');
      await repo.refreshWidget(widget);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoIdKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoWhatKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoAtKey), isFalse);

      // Mark done again, then delete the Person (or make Private): Undo keys are cleared.
      expect(await applyWidgetAction(repo, WidgetAction(WidgetActionKind.done, id), widget: widget, now: clock), isTrue);
      expect(saved[HomeScreenWidgetRefresher.undoWhatKey], 'Deliver 20 boxes');
      db.db.execute('DELETE FROM person WHERE id = 1');
      await repo.refreshWidget(widget);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoIdKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoWhatKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoAtKey), isFalse);

      // Expired window clears plain-text Undo keys on refresh even when the Promise is still done.
      final db2 = _memory();
      addTearDown(db2.close);
      final repo2 = MemoryRepo(db2);
      final p2 = _promise(db2, what: 'Send invoice');
      expect(await applyWidgetAction(repo2, WidgetAction(WidgetActionKind.done, p2), widget: widget, now: clock), isTrue);
      expect(saved[HomeScreenWidgetRefresher.undoWhatKey], 'Send invoice');
      clock = clock.add(HomeScreenWidgetRefresher.undoWindow);
      await repo2.refreshWidget(widget);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoIdKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoWhatKey), isFalse);
      expect(saved.containsKey(HomeScreenWidgetRefresher.undoAtKey), isFalse);
    });

    test('a tick that is never saved is drawn open again when its minute is over', () {
      // The save runs in background work that Android may kill, so the
      // receiver sets its own alarm for the redraw when it stores the tick.
      final receiver = File('android/app/src/main/kotlin/com/callsathi/app/widget/WidgetActionReceiver.kt').readAsStringSync();
      expect(receiver, contains(r'others + "$id@$now"'));
      expect(receiver, contains('.set(AlarmManager.RTC, now + PromisesWidgetProvider.PENDING_MS, '));
      expect(_kotlin, contains('now - at in 0 until PENDING_MS'), reason: 'the redraw then leaves the tick out');
    });

    test('the receivers are not exported, and the call button still never calls by itself', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      for (final name in ['.widget.WidgetActionReceiver', 'es.antonborri.home_widget.HomeWidgetBackgroundReceiver']) {
        final at = manifest.indexOf('android:name="$name"');
        expect(at, greaterThan(0), reason: name);
        expect(manifest.substring(at, manifest.indexOf('/>', at)), contains('android:exported="false"'), reason: name);
      }
      expect(_kotlin, contains('Intent.ACTION_DIAL'));
      expect(_kotlin, isNot(contains('ACTION_CALL')));
    });
  });

  group('links from widget taps', () {
    test('keep their query, and only the parts the app knows', () {
      expect(DeepLinks.fromWidget(Uri.parse('callsathi://app/promises?side=owe&promise=42')), '/promises?side=owe&promise=42');
      expect(DeepLinks.fromWidget(Uri.parse('callsathi://app')), '/promises');
      expect(DeepLinks.route('/promises?side=owe&promise=42'), '/promises?side=owe&promise=42');
      expect(DeepLinks.route('/promises?side=owed'), '/promises?side=owed');
      expect(DeepLinks.route('/promises?side=owed&promise=x'), '/promises?side=owed');
      expect(DeepLinks.route('/promises?side=other&promise=4'), '/promises');
      expect(DeepLinks.route('/calls/inquiries'), '/calls/inquiries');
      expect(DeepLinks.route('/memory'), '/memory');
      expect(Routes.promisesSide(youOwe: false, promiseId: 3), '/promises?side=owed&promise=3');
    });

    testWidgets('a row tap opens its side of Promises with that row pointed out', (tester) async {
      final db = _memory();
      addTearDown(db.close);
      _promise(db, what: 'Send the quote');
      final owed = _promise(db, owedBy: 'other', what: 'Pay the advance');
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
      c.read(routerProvider).go(Routes.promisesSide(youOwe: false, promiseId: owed));
      await tester.pumpAndSettle();
      expect(find.text('Pay the advance'), findsOneWidget);
      expect(find.text('Send the quote'), findsNothing);
      final tile = find.byKey(ValueKey('promise-$owed'));
      final tint = Palette.amber500.withValues(alpha: 0.08);
      bool pointedOut(Widget w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == tint;
      expect(find.ancestor(of: tile, matching: find.byWidgetPredicate(pointedOut)), findsOneWidget);
      // Only that row.
      expect(find.byWidgetPredicate(pointedOut), findsOneWidget);
      expect(tester.widget<PromiseTile>(tile).promise.id, owed);
    });
  });
}
