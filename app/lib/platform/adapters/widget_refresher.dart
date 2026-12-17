import 'package:callsathi_core/memory.dart' show CallBackWidget, WidgetCallBack;
import 'package:home_widget/home_widget.dart';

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
class HomeScreenWidgetRefresher implements CallBackWidget {
  static const qualifiedAndroidName = 'com.callsathi.app.widget.PromisesWidgetProvider';

  /// How many midnights ahead are scheduled on each refresh.
  static const nights = 14;

  /// Set once data has been written, so the widget can tell "no Promises"
  /// from "not loaded yet" (a widget placed before the app first opened).
  static const loadedKey = 'cs_widget_loaded';

  /// Kept in the app's own storage, which is never backed up.
  @override
  Future<void> setCallBack(WidgetCallBack? callBack) async {
    await HomeWidget.saveWidgetData<String>('cs_widget_call_number', callBack?.e164 ?? '');
    await HomeWidget.saveWidgetData<String>('cs_widget_call_name', callBack?.name ?? '');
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
    await HomeWidget.scheduleWidgetUpdates(midnightsAfter(DateTime.now()), qualifiedAndroidName: qualifiedAndroidName);
  }

  /// The next [nights] local midnights after [now] (5 s past, so the day has
  /// turned when the widget redraws).
  static List<DateTime> midnightsAfter(DateTime now) => [
    for (var d = 1; d <= nights; d++) DateTime(now.year, now.month, now.day + d, 0, 0, 5),
  ];
}
