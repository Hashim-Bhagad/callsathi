// The Private resync on app resume (UI re-check N7, after-call M14): an Ask
// session bound to someone it erased ends, and their call notifications go.
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_controller.dart' show askPersonProvider;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart' show contactsSourceProvider, privateGateProvider, secretStoreProvider;
import 'package:callsathi/app.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/chat.dart' show WhatsAppLine, WhatsAppNotice, WhatsAppStore;
import 'package:callsathi_core/memory.dart' show MemoryStore;
import 'package:callsathi_core/testing.dart' as fx;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show CheckboxListTile;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Mom's Saved contact also has the shop landline, which the Saved contact
/// "Shop" has too.
class _SharedNumberApi extends FakePlatformApi {
  _SharedNumberApi() {
    statuses[PermissionItem.contacts] = PermissionStatusView.granted;
  }
  @override
  Future<List<SavedContactInfo>> savedContacts() async => const [
    SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: ['+919811122222', '+912226000022']),
    SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: ['+912226000022', '+919811133333']),
  ];
}

/// A mutable fake PlatformApi so tests can delete or rename contacts.
class _MutableContactsApi extends FakePlatformApi {
  _MutableContactsApi(this.list) {
    statuses[PermissionItem.contacts] = PermissionStatusView.granted;
  }
  List<SavedContactInfo> list;
  @override
  Future<List<SavedContactInfo>> savedContacts() async => list;
}

void main() {
  testWidgets('UI N7: the resume resync ends an Ask session about a Person it erased', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    const mom = SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: ['+919811122222']);
    final contacts = fx.FakeContactsSource([mom]);
    final cancelled = <int>[];
    final api = FakePlatformApi()..statuses[PermissionItem.contacts] = PermissionStatusView.granted;
    await pumpApp(
      tester,
      platform: api,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(real),
        secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
        contactsSourceProvider.overrideWithValue(contacts),
        cancelCallNotificationsProvider.overrideWithValue((ids) async => cancelled.addAll(ids)),
      ],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final gate = await tester.runAsync(() => c.read(privateGateProvider.future));
    gate!.addContact(mom);
    final store = MemoryStore(real, gate: gate);
    // An Unsaved person on the number the User then adds to Mom's contact.
    final person = store.people.ensureForNumber('+919811144444');
    final call = store.calls.insertCall(
      personId: person,
      sourceKey: 'k1',
      e164: '+919811144444',
      direction: CallDirection.incoming,
      startedAtMs: 1765000000000,
    );
    c.read(askPersonProvider.notifier).set(person);
    contacts.contacts[0] = const SavedContactInfo(
      lookupKey: 'lk:mom',
      displayName: 'Mom',
      numbersE164: ['+919811122222', '+919811144444'],
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // The resync mixes fake-time and real async work: step both until it ends.
    for (var i = 0; i < 100 && (cancelled.isEmpty || c.read(askPersonProvider) != null); i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pumpAndSettle();

    expect(real.db.select('SELECT 1 FROM person WHERE id = ?', [person]), isEmpty);
    expect(c.read(askPersonProvider), isNull, reason: 'the session about them ended');
    expect(cancelled, [call]);
  });

  testWidgets('UI N4: one Saved contact picked says just that, with no Unsaved clause', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    await pumpApp(tester, overrides: [
      memoryDatabaseProvider.overrideWithValue(real),
      secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
    ]);
    final c = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    await tester.runAsync(() => c.read(profileProvider.notifier).setPrivateKeys(['lk:mom'], contacts: const [
          SavedContactInfo(lookupKey: 'lk:mom', displayName: 'Mom', numbersE164: ['+919811122222']),
        ]));
    expect(c.read(privateNumberCountProvider), 1, reason: 'the Saved contact\'s own number');
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final line = find.text('1 Saved contact. Their calls never enter Memory.');
    await dragUntilFound(tester, line, find.byType(Scrollable).first);
    expect(line, findsOneWidget);
    expect(find.textContaining('plus any Unsaved'), findsNothing);
  });

  testWidgets('picker: picking Mom, who shares the shop number, does not offer Shop for erase', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    final cancelled = <int>[];
    await pumpApp(
      tester,
      platform: _SharedNumberApi(),
      overrides: [
        memoryDatabaseProvider.overrideWithValue(real),
        secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
        cancelCallNotificationsProvider.overrideWithValue((ids) async => cancelled.addAll(ids)),
      ],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final gate = (await tester.runAsync(() => c.read(privateGateProvider.future)))!;
    final store = MemoryStore(real, gate: gate);
    const shop = SavedContactInfo(lookupKey: 'lk:shop', displayName: 'Shop', numbersE164: ['+912226000022', '+919811133333']);
    final shopPerson = store.people.ensureForNumber('+912226000022', contact: shop);
    final shopCall = store.calls.insertCall(
      personId: shopPerson,
      sourceKey: 'k1',
      e164: '+912226000022',
      direction: CallDirection.incoming,
      startedAtMs: 1765000000000,
    );
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    // Below the fold in Settings.
    await dragUntilFound(tester, find.text('Private people'), find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Private people'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private people'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Mom'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('privateSave')));
    // Saving mixes fake-time and real async work: step both until it ends.
    bool done() =>
        find.text('Erase what Memory has about them?').evaluate().isNotEmpty || find.text('Private people saved').evaluate().isNotEmpty;
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(find.text('Erase what Memory has about them?'), findsNothing, reason: 'Shop is not offered for erase');
    expect(c.read(profileProvider).privateKeys, ['lk:mom']);
    expect(real.db.select('SELECT 1 FROM person WHERE id = ?', [shopPerson]), isNotEmpty);
    expect(real.db.select('SELECT 1 FROM call WHERE id = ?', [shopCall]), isNotEmpty, reason: 'Shop keeps their calls');
    expect(gate.isPrivate('+912226000022'), isTrue, reason: 'the shared number is gated');
    expect(gate.isPrivate('+919811133333'), isFalse);
    expect(gate.isPrivateContact('lk:shop'), isFalse);
    expect(cancelled, isEmpty);
  });

  testWidgets('picker shows deleted Private contacts and remaps renamed ones so both can be unticked', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    final api = _MutableContactsApi(const [
      SavedContactInfo(lookupKey: 'lk:del', displayName: 'Old Friend', numbersE164: ['+919811100001']),
      SavedContactInfo(lookupKey: 'lk:mom-old', displayName: 'Mom', numbersE164: ['+919811100002']),
      SavedContactInfo(lookupKey: 'lk:other', displayName: 'Other', numbersE164: ['+919811100003']),
    ]);
    await pumpApp(
      tester,
      platform: api,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(real),
        secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
      ],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final gate = (await tester.runAsync(() => c.read(privateGateProvider.future)))!;

    // Mark both Private while they exist under their original keys.
    await tester.runAsync(() => c.read(profileProvider.notifier).setPrivateKeys(
      ['lk:del', 'lk:mom-old'],
      contacts: api.list.take(2),
      known: api.list,
    ));
    expect(gate.isPrivate('+919811100001'), isTrue);
    expect(gate.isPrivate('+919811100002'), isTrue);

    // Delete Old Friend and rename Mom (Android changes her lookup key).
    api.list = const [
      SavedContactInfo(lookupKey: 'lk:mummy-new', displayName: 'Mummy', numbersE164: ['+919811100002']),
      SavedContactInfo(lookupKey: 'lk:other', displayName: 'Other', numbersE164: ['+919811100003']),
    ];

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('Private people'), find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Private people'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private people'));
    await tester.pumpAndSettle();

    // Deleted contact shows a row so it can be unticked; renamed contact shows ticked under its new name.
    expect(find.text('No longer in your contacts'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mummy')).value, isTrue);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Other')).value, isFalse);

    // Untick both and save.
    await tester.tap(find.text('No longer in your contacts'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Mummy'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('privateSave')));
    for (var i = 0; i < 100 && find.text('Private people saved').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(c.read(profileProvider).privateKeys, isEmpty);
    expect(gate.isPrivate('+919811100001'), isFalse);
    expect(gate.isPrivate('+919811100002'), isFalse);
    expect(gate.isPrivateContact('lk:del'), isFalse);
    expect(gate.isPrivateContact('lk:mom-old'), isFalse);
    expect(gate.isPrivateContact('lk:mummy-new'), isFalse);
  });

  testWidgets('resume resync updates saved privateKeys when a Private contact is renamed and drops Waiting WhatsApp chats while off', (tester) async {
    final real = MemoryDatabase.inMemory();
    addTearDown(real.close);
    const momOld = SavedContactInfo(lookupKey: 'lk:mom-old', displayName: 'Mom', numbersE164: ['+919811100010']);
    const momRenamed = SavedContactInfo(lookupKey: 'lk:mummy-new', displayName: 'Mummy', numbersE164: ['+919811100010', '+919811100011']);
    final contacts = fx.FakeContactsSource([momOld]);
    await pumpApp(
      tester,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(real),
        secretStoreProvider.overrideWithValue(fx.FakeSecretStore()),
        contactsSourceProvider.overrideWithValue(contacts),
      ],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    final gate = (await tester.runAsync(() => c.read(privateGateProvider.future)))!;
    final wa = WhatsAppStore(real, gate: gate)..setOn(true);
    wa.take(
      WhatsAppNotice(
        title: '+919811100011',
        chatId: '919811100011@s.whatsapp.net',
        lines: [WhatsAppLine(text: 'waiting text', sentAtMs: DateTime.now().millisecondsSinceEpoch - 1000)],
      ),
      const [momOld],
    );
    wa.setOn(false);
    expect(wa.waitingCount, 1);

    await tester.runAsync(() => c.read(profileProvider.notifier).setPrivateKeys(['lk:mom-old'], contacts: const [momOld]));
    // Rename Mom and add the second number on the phone.
    contacts.contacts[0] = momRenamed;
    await tester.runAsync(() => c.read(profileProvider.notifier).resyncPrivateContacts());
    await tester.pumpAndSettle();

    expect(c.read(profileProvider).privateKeys, ['lk:mummy-new']);
    expect(gate.isPrivate('+919811100011'), isTrue);
    expect(wa.waitingCount, 0, reason: 'Waiting WhatsApp message dropped even while WhatsApp is off');
  });
}
