import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  testWidgets('People search finds a number however it is written, spaces and dashes included', (tester) async {
    await pumpApp(tester);
    await openTab(tester, 'People');
    Future<void> search(String q) async {
      await tester.enterText(find.byType(SearchBar), q);
      await tester.pumpAndSettle();
    }

    final ramesh = find.text('Ramesh, tile supplier');
    final raju = find.text('Probably: Raju, courier (dakiya)');
    expect(raju, findsOneWidget);

    // As the app prints it, as people write it, and as it is stored.
    for (final q in ['+91 98123 45602', '98123-45602', '98123 45602 ', '9812345602']) {
      await search(q);
      expect(ramesh, findsOneWidget, reason: q);
      expect(raju, findsNothing, reason: q);
    }

    await search('+91 98123 45609');
    expect(find.text('No one matches "+91 98123 45609"'), findsOneWidget);
    // A sign alone is not a number.
    await search('-');
    expect(find.text('No one matches "-"'), findsOneWidget);
    // Words are still matched as words: the 2 is not looked up in numbers.
    await search('tile 2');
    expect(find.text('No one matches "tile 2"'), findsOneWidget);
    await search('tile');
    expect(ramesh, findsOneWidget);
    expect(raju, findsNothing);
  });
}
