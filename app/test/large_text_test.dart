// The smallest phone width with the text doubled: every main screen fits,
// and a name or a price is never cut.
import 'package:callsathi/data/memory_repo.dart' show CallFilter;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/topics.dart' show topicsProvider;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' show TrustLevel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'app_fonts.dart';
import 'helpers.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('320 dp and 200% text: no screen overflows, names stay whole', (tester) async {
    await pumpApp(tester);
    final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    tester.view.physicalSize = const Size(320, 700) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();

    await openTab(tester, 'People');
    final ramesh = find.text('Ramesh, tile supplier');
    await dragUntilFound(tester, ramesh, find.byType(ListView).last, dy: -100);
    final name = tester.widget<Text>(ramesh);
    expect(name.maxLines, greaterThan(1), reason: 'a long name wraps instead of being cut');

    final calls = c.read(callsProvider(CallFilter.all));
    int of(String who) => calls.firstWhere((x) => x.person.name == who && x.summary.isNotEmpty).id;
    for (final to in [
      Routes.toDo,
      Routes.call(of('Ramesh')),
      Routes.call(of('Vikram')),
      Routes.call(calls.firstWhere((x) => x.trustLevel == TrustLevel.likelyScam).id),
      Routes.inquiries,
      Routes.compareQuotes([of('Ramesh'), of('Vikram')]),
      Routes.topic(c.read(topicsProvider).last.key),
      Routes.person(calls.firstWhere((x) => x.person.name == 'Ramesh').person.id),
      Routes.notes,
      Routes.promises,
      Routes.settings,
      Routes.onPhoneAi,
      Routes.voiceModels,
    ]) {
      c.read(routerProvider).push(to);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: to);
      for (var i = 0; i < 14; i++) {
        final list = find.byType(Scrollable).hitTestable();
        if (list.evaluate().isEmpty) break;
        await tester.drag(list.last, const Offset(0, -500), warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull, reason: '$to, scrolled $i');
      }
      c.read(routerProvider).pop();
      await tester.pumpAndSettle();
    }
  });
}
