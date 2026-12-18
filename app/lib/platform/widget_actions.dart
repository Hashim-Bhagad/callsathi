/// Ticks on the home-screen widget that change Memory without opening the
/// app: "Mark done" on a Promise row and its "Undo".
///
/// The widget (PromisesWidgetProvider.kt, WidgetActionReceiver.kt) shows the
/// tick at once and sends `callsathi://widget/done?id=42` (or `/reopen`) to
/// home_widget, which runs [onWidgetInteraction] in its own background
/// engine. That engine opens its own Memory connection, the same way the
/// workmanager jobs do, and marks the Promise done through
/// [MemoryRepo.setPromiseStatus], the path the Promises screen uses (Task
/// done too, Caller brief rebuilt). Then the widget is redrawn from Memory.
library;

import 'dart:ui' show DartPluginRegistrant;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:home_widget/home_widget.dart';

import '../data/memory_repo.dart';
import 'adapters/secret_store.dart';
import 'adapters/widget_refresher.dart';
import 'dev_log.dart';
import 'storage.dart';

enum WidgetActionKind { done, reopen }

/// One widget tick, read from the Uri the widget sent.
class WidgetAction {
  const WidgetAction(this.kind, this.promiseId);
  final WidgetActionKind kind;
  final int promiseId;

  /// `callsathi://widget/done?id=42` or `callsathi://widget/reopen?id=42`.
  /// Anything else is null.
  static WidgetAction? parse(Uri? uri) {
    if (uri == null || uri.scheme != 'callsathi' || uri.host != 'widget') return null;
    final kind = switch (uri.path) {
      '/done' => WidgetActionKind.done,
      '/reopen' => WidgetActionKind.reopen,
      _ => null,
    };
    final id = uri.queryParameters['id'] ?? '';
    if (kind == null || !RegExp(r'^\d{1,18}$').hasMatch(id)) return null;
    return WidgetAction(kind, int.parse(id));
  }

  Uri toUri() => Uri(scheme: 'callsathi', host: 'widget', path: '/${kind.name}', queryParameters: {'id': '$promiseId'});
}

/// The app engine registers [onWidgetInteraction] so home_widget can find it
/// in its background engine. Call once per app start.
Future<void> registerWidgetActions() => HomeWidget.registerInteractivityCallback(onWidgetInteraction);

/// home_widget's background entry point for widget ticks.
@pragma('vm:entry-point')
Future<void> onWidgetInteraction(Uri? uri) async {
  final action = WidgetAction.parse(uri);
  if (action == null) return;
  DartPluginRegistrant.ensureInitialized();
  const log = DevLog();
  final widget = HomeScreenWidgetRefresher();
  MemoryDatabase? db;
  try {
    db = await openMemoryDatabase(KeystoreSecretStore());
    await applyWidgetAction(MemoryRepo(db), action, widget: widget, now: DateTime.now());
  } on Object catch (e) {
    // The row unticks, so it never looks done when it is not.
    log.log('Widget', LogLevel.warn, 'widget ${action.kind.name} failed: ${e.runtimeType}');
    try {
      await widget.clearPending(action.promiseId);
      await widget.redraw();
    } on Object {
      // Nothing more to do; the tick expires on the widget by itself.
    }
  } finally {
    db?.close();
  }
}

/// Applies [action] to Memory and redraws the widget. Done only applies to
/// an open Promise, and Undo only to a done one, so a tick on a widget that
/// was out of date never brings back a cancelled Promise. Returns whether
/// Memory changed.
@visibleForTesting
Future<bool> applyWidgetAction(
  MemoryRepo repo,
  WidgetAction action, {
  required HomeScreenWidgetRefresher widget,
  required DateTime now,
}) async {
  final id = action.promiseId;
  final rows = repo.memory.db.select('SELECT status, what FROM promise WHERE id = ?', [id]);
  final status = rows.isEmpty ? null : rows.first['status'] as String;
  var changed = false;
  switch (action.kind) {
    case WidgetActionKind.done when status == 'open':
      repo.setPromiseStatus(id, 'done');
      await widget.setUndo(id, rows.first['what'] as String, now);
      changed = true;
    case WidgetActionKind.reopen when status == 'done':
      repo.setPromiseStatus(id, 'open');
      await widget.clearUndo();
      changed = true;
    case WidgetActionKind.reopen:
      await widget.clearUndo();
    case WidgetActionKind.done:
      break;
  }
  await widget.clearPending(id);
  // Always redraw from Memory: the widget may be out of date.
  await repo.refreshWidget(widget);
  return changed;
}
