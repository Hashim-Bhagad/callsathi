// Finding a Saved contact by the number of a call.

import 'package:callsathi/platform/adapters/contacts_source.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_contacts');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Each contact's number as typed, and Android's E.164 form of it if it has one.
  const saved = [
    ('Ramesh', '98765 43210', null),
    ('Suresh', '98000 00011', '+919800000011'),
  ];
  var fullReads = 0;

  setUp(() {
    fullReads = 0;
    // As the plugin does it: the filter compares text.
    messenger.setMockMethodCallHandler(channel, (call) async {
      final wanted = ((call.arguments as Map)['filter'] as Map?)?['phone'] as String?;
      if (wanted == null) fullReads++;
      return [
        for (final (name, typed, e164) in saved)
          if (wanted == null || typed.contains(wanted) || (e164?.contains(wanted) ?? false))
            {
              'id': name,
              'displayName': name,
              'phones': [
                {'number': typed, 'normalizedNumber': e164, 'label': {'label': 'mobile'}},
              ],
            },
      ];
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('a number Android has no E.164 form of is still their Saved contact', () async {
    final contacts = DeviceContactsSource(permitted: () async => true);
    expect((await contacts.lookupByNumber('+919876543210'))?.displayName, 'Ramesh');
  });

  test('the full list is read only when the quick look finds nobody, and once for many numbers', () async {
    final contacts = DeviceContactsSource(permitted: () async => true);
    expect((await contacts.lookupByNumber('+919800000011'))?.displayName, 'Suresh');
    expect(fullReads, 0);
    for (final unknown in ['+919812345678', '+919812345679']) {
      expect(await contacts.lookupByNumber(unknown), isNull);
    }
    expect(fullReads, 1);
  });
}
