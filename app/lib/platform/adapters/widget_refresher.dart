import 'dart:convert';

import 'package:callsathi_core/memory.dart'
    show CallBackWidget, PromiseDueWidget, PromiseRowsWidget, PromiseUndoWidget, WidgetCallBack, WidgetDue, WidgetPromise;
import 'package:home_widget/home_widget.dart';

import '../../features/promises/promise_tile.dart' show isDateOnlyDue;

/// [WidgetRefresher] over home_widget. Writes strings that
/// `PromisesWidgetProvider.kt` reads, then redraws the widget and schedules
/// redraws at the coming midnights.
///
/// The redraw at midnight needs `HomeWidgetScheduledUpdateReceiver` in
/// AndroidManifest.xml (the plugin does not declare it). It re-arms itself
/// after each alarm, and after a reboot or an app update, until the
/// scheduled nights run out; every refresh (each ingest, each User action on
/// Promises, the daily retention job, the app opening) schedules the next
/// [nights] again, so it never stops while the app is in use.
///
/// The rows carry their due time, not a "Today" label: the widget works out
/// Today, Tomorrow and Late itself at each redraw, so the midnight redraw
/// moves them on without the app.
class HomeScreenWidgetRefresher implements CallBackWidget, PromiseRowsWidget, PromiseDueWidget, PromiseUndoWidget {
  HomeScreenWidgetRefresher({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  static const qualifiedAndroidName = 'com.callsathi.app.widget.PromisesWidgetProvider';

  /// How many midnights ahead are scheduled on each refresh.
  static const nights = 14;

  /// Set once data has been written, so the widget can tell "no Promises"
  /// from "not loaded yet" (a widget placed before the app first opened).
  static const loadedKey = 'cs_widget_loaded';

  /// JSON list of the open Promises, soonest first (see [encodeRows]).
  static const rowsKey = 'cs_widget_rows';

  /// JSON list of every open dated Promise's id, due time and date-only flag,
  /// so the header counts all late and due-today Promises past [PromiseRowsWidget.maxRows].
  static const dueKey = 'cs_widget_due';

  /// How many inquiries from Unsaved people are New.
  static const newInquiriesKey = 'cs_widget_new_inquiries';

  /// `42@<ms>,43@<ms>`: rows the User ticked on the widget that are still
  /// being saved. The widget writes it; the app clears an id once saved.
  static const pendingDoneKey = 'cs_widget_pending_done';

  /// The last Promise ticked off on the widget, for its "Undo".
  static const undoIdKey = 'cs_widget_undo_id';
  static const undoWhatKey = 'cs_widget_undo_what';
  static const undoAtKey = 'cs_widget_undo_at';

  /// How long the widget offers "Undo" after a tick. Must match
  /// `UNDO_WINDOW_MS` in PromisesWidgetProvider.kt.
  static const undoWindow = Duration(minutes: 5);

  /// Kept in the app's own storage, which is never backed up.
  @override
  Future<void> setCallBack(WidgetCallBack? callBack) async {
    await HomeWidget.saveWidgetData<String>('cs_widget_call_number', callBack?.e164 ?? '');
    await HomeWidget.saveWidgetData<String>('cs_widget_call_name', callBack?.name ?? '');
  }

  @override
  Future<void> setRows(List<WidgetPromise> rows, {required int newInquiries}) async {
    await HomeWidget.saveWidgetData<String>(rowsKey, encodeRows(rows));
    await HomeWidget.saveWidgetData<String>(newInquiriesKey, '$newInquiries');
  }

  @override
  Future<void> setDueTimes(List<WidgetDue> dueTimes) async {
    await HomeWidget.saveWidgetData<String>(dueKey, encodeDueTimes(dueTimes));
  }

  @override
  Future<void> syncUndo(bool Function(int promiseId) isStillDone) async {
    final id = int.tryParse(await HomeWidget.getWidgetData<String>(undoIdKey) ?? '');
    if (id == null) return;
    final at = int.tryParse(await HomeWidget.getWidgetData<String>(undoAtKey) ?? '') ?? 0;
    final over = _now().millisecondsSinceEpoch - at >= undoWindow.inMilliseconds;
    if (over || !isStillDone(id)) await clearUndo();
  }

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async {
    await HomeWidget.saveWidgetData<String>('cs_widget_you_owe', '$youOwe');
    await HomeWidget.saveWidgetData<String>('cs_widget_owed_to_you', '$owedToYou');
    for (var i = 0; i < 3; i++) {
      await HomeWidget.saveWidgetData<String>('cs_widget_next_${i + 1}', i < nextThree.length ? nextThree[i] : '');
    }
    await HomeWidget.saveWidgetData<String>(loadedKey, '1');
    await HomeWidget.updateWidget(qualifiedAndroidName: qualifiedAndroidName);
    final undoAt = int.tryParse(await HomeWidget.getWidgetData<String>(undoAtKey) ?? '');
    await HomeWidget.scheduleWidgetUpdates(
      redrawTimes(_now(), undoAtMs: undoAt),
      qualifiedAndroidName: qualifiedAndroidName,
    );
  }

  /// "Marked done" on the widget: its "Undo" shows until [undoWindow] ends.
  Future<void> setUndo(int promiseId, String what, DateTime at) async {
    await HomeWidget.saveWidgetData<String>(undoIdKey, '$promiseId');
    await HomeWidget.saveWidgetData<String>(undoWhatKey, what);
    await HomeWidget.saveWidgetData<String>(undoAtKey, '${at.millisecondsSinceEpoch}');
  }

  Future<void> clearUndo() async {
    for (final k in [undoIdKey, undoWhatKey, undoAtKey]) {
      await HomeWidget.saveWidgetData<String>(k, null);
    }
  }

  /// The tick for [promiseId] is saved (or failed): the row stops showing
  /// as being saved.
  Future<void> clearPending(int promiseId) async {
    final raw = await HomeWidget.getWidgetData<String>(pendingDoneKey) ?? '';
    final left = withoutPending(raw, promiseId);
    await HomeWidget.saveWidgetData<String>(pendingDoneKey, left.isEmpty ? null : left);
  }

  /// Redraws the widget from what is saved, without new data.
  Future<void> redraw() => HomeWidget.updateWidget(qualifiedAndroidName: qualifiedAndroidName);

  /// The rows as the widget reads them: `id`, `owe` (the User owes it),
  /// `who`, `what`, `due` (ms, or null) and `dateOnly` (no time was said, so
  /// the widget shows the day only).
  static String encodeRows(List<WidgetPromise> rows) => jsonEncode([
    for (final r in rows)
      {
        'id': r.id,
        'owe': r.youOwe,
        'who': r.who,
        'what': r.what,
        'due': r.dueAt,
        'dateOnly': r.dueAt != null && isDateOnlyDue(r.dueAt!),
      },
  ]);

  /// All open dated Promises as the widget counts late and due-today totals.
  static String encodeDueTimes(List<WidgetDue> dueTimes) => jsonEncode([
    for (final d in dueTimes)
      {
        'id': d.id,
        'due': d.dueAt,
        'dateOnly': isDateOnlyDue(d.dueAt),
      },
  ]);

  /// [raw] (`42@<ms>,43@<ms>`) without the entry for [promiseId].
  static String withoutPending(String raw, int promiseId) => raw
      .split(',')
      .where((e) => e.isNotEmpty && e.split('@').first != '$promiseId')
      .join(',');

  /// The next [nights] local midnights after [now] (5 s past, so the day has
  /// turned when the widget redraws).
  static List<DateTime> midnightsAfter(DateTime now) => [
    for (var d = 1; d <= nights; d++) DateTime(now.year, now.month, now.day + d, 0, 0, 5),
  ];

  /// The midnights, plus the moment a widget "Undo" runs out, so it goes
  /// away on time. Scheduling replaces the earlier list, so both go in.
  static List<DateTime> redrawTimes(DateTime now, {int? undoAtMs}) {
    final times = midnightsAfter(now);
    if (undoAtMs == null) return times;
    final expiry = DateTime.fromMillisecondsSinceEpoch(undoAtMs).add(undoWindow + const Duration(seconds: 1));
    if (!expiry.isAfter(now)) return times;
    return [expiry, ...times]..sort();
  }
}
