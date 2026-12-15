import 'package:callsathi_core/callsathi_core.dart';
import 'package:home_widget/home_widget.dart';

/// [WidgetRefresher] over home_widget. Writes strings that
/// `PromisesWidgetProvider.kt` reads, then redraws the widget and schedules a
/// redraw at the next midnight.
class HomeScreenWidgetRefresher implements WidgetRefresher {
  static const qualifiedAndroidName = 'com.callsathi.app.widget.PromisesWidgetProvider';

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async {
    await HomeWidget.saveWidgetData<String>('cs_widget_you_owe', '$youOwe');
    await HomeWidget.saveWidgetData<String>('cs_widget_owed_to_you', '$owedToYou');
    for (var i = 0; i < 3; i++) {
      await HomeWidget.saveWidgetData<String>('cs_widget_next_${i + 1}', i < nextThree.length ? nextThree[i] : '');
    }
    await HomeWidget.updateWidget(qualifiedAndroidName: qualifiedAndroidName);
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day + 1, 0, 0, 5);
    await HomeWidget.scheduleWidgetUpdates([midnight], qualifiedAndroidName: qualifiedAndroidName);
  }
}
