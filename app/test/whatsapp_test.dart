// WhatsApp in the app: setting it up, a message that moves a Promise, New
// terms, the Overview on the Person page, and the Guard's timing.
// The in-memory store for tests ships only in the platform package.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/data/chats.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/chats/chat_cards.dart' show ChatFactTile;
import 'package:callsathi/features/home/to_do.dart';
import 'package:callsathi/features/memory/ask_source_quote.dart';
import 'package:callsathi/platform/build_variant.dart';
import 'package:callsathi/platform/chat_notice.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart';
import 'package:callsathi/platform/whatsapp_inbox.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/whatsapp/whatsapp_backup.dart';
import 'package:callsathi/whatsapp/whatsapp_service.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show endOfIstDayMs;
import 'package:callsathi_core/testing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _lakh = 100000 * 100;
int _ms(int d, int h) => DateTime(2026, 12, d, h).millisecondsSinceEpoch;

/// The phone's side: what the listener read, and the access switch.
class _Inbox implements WhatsAppInbox {
  bool enabled = false, on = false;
  int opened = 0, _next = 0;
  final waiting = <(int, WhatsAppNotice)>[];

  void post(String title, String text, int at, {bool me = false}) => waiting.add((
    ++_next,
    WhatsAppNotice(title: title, lines: [WhatsAppLine(text: text, sentAtMs: at, byUser: me)]),
  ));

  @override
  Future<bool> isEnabled() async => enabled;
  @override
  Future<void> openSettings() async => opened++;
  @override
  Future<void> setOn(bool v) async {
    on = v;
    if (!v) waiting.clear();
  }

  @override
  Future<({int upTo, List<WhatsAppNotice> notices})> pending() async =>
      (upTo: waiting.lastOrNull?.$1 ?? 0, notices: [for (final (_, n) in waiting) n]);
  @override
  Future<void> done(int upTo) async => waiting.removeWhere((w) => w.$1 <= upTo);
  @override
  Stream<void> get arrivals => const Stream.empty();
}

/// The phone's side of the backup: the core's made-up file.
class _BackupAccess implements WhatsAppBackupAccess {
  _BackupAccess() {
    addTearDown(() => dir.deleteSync(recursive: true));
  }
  final dir = Directory.systemTemp.createTempSync('cs_wa');
  Uint8List? saved;
  bool allowed = false, exists = true;
  int opened = 0;
  Object? fileError;

  @override
  Future<Uint8List?> key() async => saved;
  @override
  Future<void> setKey(Uint8List? key) async => saved = key;
  @override
  Future<bool> isAllowed() async => allowed;
  @override
  Future<void> openSettings() async => opened++;
  @override
  Future<File?> file() async {
    if (fileError != null) throw fileError!;
    return exists ? File('../packages/callsathi_core/test/chat/fixtures/made_up.db.crypt15') : null;
  }
  @override
  Future<Directory> workFolder() async => dir;

  /// Every opened database is gone again.
  bool get clean => dir.listSync(recursive: true).whereType<File>().isEmpty;
}

/// Holds the next AI call on [release] so tests can run actions mid-check.
class _SlowLlm implements LlmClient {
  final entered = Completer<void>();
  final release = Completer<ChatResult>();
  int calls = 0;

  @override
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  }) {
    calls++;
    if (!entered.isCompleted) entered.complete();
    return release.future;
  }
}

/// Amit agreed on the 15th to deliver the website by Thu 17 Dec for 4.5 lakh.
class _Rig {
  _Rig() {
    db.db.execute("INSERT INTO person(display_name, name_source, contact_lookup_key, updated_at) VALUES ('Amit Shah', 'saved', 'lk', 0)");
    db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', 1)");
    db.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, summary_en) '
      "VALUES (1, 'k', '+919800000000', 'in', ?, ?, 60, 'indexed', ?)",
      [_ms(15, 18), _ms(15, 18) + 60000, jsonEncode(['Amit Shah, website', 'Delivery by Thursday', 'Amit delivers'])],
    );
    db.db.execute("INSERT INTO turn(call_id, idx, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 42000, 45000, 'Thursday tak de dunga')");
    db.db.execute(
      'INSERT INTO promise(call_id, person_id, owed_by, what, amount_paise, due_at, turn_idx, status, confidence, extraction_key) '
      "VALUES (1, 1, 'other', 'Deliver the website', ?, ?, 0, 'open', 0.9, 'x')",
      [45 * _lakh ~/ 10, endOfIstDayMs(DateTime.utc(2026, 12, 17))],
    );
  }
  final db = MemoryDatabase.inMemory();
  final llm = FakeLlmClient();
  final inbox = _Inbox();
  late final backup = _BackupAccess();
  final contacts = FakeContactsSource([
    const SavedContactInfo(lookupKey: 'lk', displayName: 'Amit Shah', numbersE164: ['+919800000000']),
  ]);
  BuildVariant variant = BuildVariant.full;
  late FakePlatformApi platform;

  LlmClient? llmOverride;

  Future<ProviderContainer> pump(WidgetTester tester) async {
    pinAppClock(() => DateTime(2026, 12, 16, 12));
    addTearDown(() => pinAppClock(null));
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    final (_, api) = await pumpApp(
      tester,
      platform: FakePlatformApi()..statuses[PermissionItem.contacts] = PermissionStatusView.granted,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(db),
        buildVariantProvider.overrideWithValue(variant),
        contactsSourceProvider.overrideWithValue(contacts),
        whatsAppInboxProvider.overrideWithValue(inbox),
        whatsAppBackupAccessProvider.overrideWithValue(backup),
        whatsAppLlmProvider.overrideWithValue(llmOverride ?? llm),
      ],
    );
    platform = api;
    return ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
  }

  Future<ProviderContainer> on(WidgetTester tester) async {
    inbox.enabled = true;
    final c = await pump(tester);
    await c.read(whatsAppProvider.notifier).turnOn();
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  /// What the AI finds in the next message, about the call Promise.
  void finds(String quote, {String? amount, int? paise, String? due, String? date}) => llm.enqueueJson({
    'facts': [
      {
        'm': 0, 'kind': 'change', 'owed_by': 'other', 'with': 'P1', 'what': 'Deliver the website', 'quote': quote, //
        'amount_text': amount, 'amount_paise': paise, 'due_phrase': due, 'due_date': date, //
        'confidence': 0.9, 'about': 1, 'about_m': null, 'about_confidence': 0.95,
      },
    ],
  });
  void overview(List<(String, String, String)> lines) => llm.enqueueJson({
    'lines': [for (final (kind, text, source) in lines) {'kind': kind, 'text': text, 'source': source}],
  });

  Map<String, Object?> get promise => db.db.select('SELECT * FROM promise').first;
  int count(String table) => db.db.select('SELECT count(*) AS n FROM $table').first['n']! as int;
}

void main() {
  group('setting it up', () {
    testWidgets('says what is read, checks the Private list, then opens the access page', (tester) async {
      final r = _Rig();
      final c = await r.pump(tester);
      c.read(routerProvider).push(Routes.settings);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('whatsAppTile')), find.byType(Scrollable).last);
      await r.tap(tester, find.byKey(const Key('whatsAppTile')));
      expect(find.textContaining('go to online AI hosts'), findsOneWidget);
      expect(find.textContaining('Fireworks AI'), findsNothing);
      expect(find.textContaining('Groups are left out'), findsOneWidget);
      expectNoFakeWord(tester);

      await r.tap(tester, find.byKey(const Key('whatsAppTurnOn')));
      expect(find.text('Who is Private?'), findsOneWidget);
      expect(r.inbox.on, isFalse, reason: 'not before the list is checked');
      expectNoFakeWord(tester);
      await r.tap(tester, find.byKey(const Key('whatsAppPrivateDone')));
      expect((r.inbox.on, r.inbox.opened), (true, 1));
      expect(find.byKey(const Key('whatsAppNoAccess')), findsOneWidget);
      expectNoFakeWord(tester);

      // Back from the phone's page, with it allowed.
      r.inbox.enabled = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('whatsAppNoAccess')), findsNothing);
      expect(find.text('WhatsApp is on'), findsOneWidget);
    });

    testWidgets('the download APK has no WhatsApp row', (tester) async {
      final r = _Rig()..variant = BuildVariant.download;
      final c = await r.pump(tester);
      c.read(routerProvider).push(Routes.settings);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('slackTile')), find.byType(Scrollable).last);
      expect(find.byKey(const Key('slackTile')), findsOneWidget);
      expect(find.byKey(const Key('whatsAppTile')), findsNothing);
    });

    testWidgets('turn off keeps what was found; delete takes it all', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      r.finds('Friday ko dunga', due: 'Friday', date: '2026-12-18');
      await c.read(whatsAppProvider.notifier).check();
      await tester.pumpAndSettle();
      expect(r.promise['due_at'], endOfIstDayMs(DateTime.utc(2026, 12, 18)));

      c.read(routerProvider).push(Routes.whatsApp);
      await tester.pumpAndSettle();
      await r.tap(tester, find.byKey(const Key('whatsAppTurnOff')));
      expect(r.inbox.on, isFalse);
      expect(r.count('chat_message'), 1);
      // Setup page still shows the Delete button while WhatsApp data remains.
      expect(find.byKey(const Key('whatsAppDelete')), findsOneWidget);

      await c.read(whatsAppProvider.notifier).turnOn();
      await tester.pumpAndSettle();
      await r.tap(tester, find.byKey(const Key('whatsAppDelete')));
      expectNoFakeWord(tester);
      await r.tap(tester, find.byKey(const Key('whatsAppDeleteConfirm')));
      for (final t in ['chat_message', 'chat_source', 'chat_person', 'chat_fact']) {
        expect(r.count(t), 0, reason: t);
      }
      expect(r.promise['due_at'], endOfIstDayMs(DateTime.utc(2026, 12, 17)), reason: 'only a message had moved it');
      expect(find.byKey(const Key('whatsAppTurnOn')), findsOneWidget);
      expect(find.byKey(const Key('whatsAppDelete')), findsNothing);
    });

    testWidgets('delete everything erases rows and backup key immediately without waiting for a running check', (tester) async {
      final slow = _SlowLlm();
      addTearDown(() {
        if (!slow.release.isCompleted) {
          slow.release.complete(const ChatResult(message: {}, toolCalls: [], content: '{"facts":[]}'));
        }
      });
      final r = _Rig()..llmOverride = slow;
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      r.backup.saved = Uint8List(32);
      r.db.setMeta('chat:whatsapp_backup_on', '1');
      final orphan = File('${r.backup.dir.path}/wa_backup/leftover.db')..createSync(recursive: true)..writeAsStringSync('plain');

      final checking = c.read(whatsAppProvider.notifier).check();
      await tester.pump();
      expect(slow.entered.isCompleted, isTrue);
      expect(r.count('chat_message'), 1);

      // Start delete while the AI call is still in flight.
      final deleting = c.read(whatsAppProvider.notifier).deleteAll();
      await tester.pump();
      // Even before the AI call returns, rows, backup key and temp file must already be gone.
      expect(r.count('chat_message'), 0);
      expect(r.count('chat_source'), 0);
      expect(r.backup.saved, isNull);
      expect(orphan.existsSync(), isFalse);

      // Finish the in-flight AI call: nothing may be saved and no second call may start.
      slow.release.complete(
        ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode({
            'facts': [
              {
                'm': 0, 'kind': 'change', 'owed_by': 'other', 'with': 'P1', 'what': 'Deliver the website', 'quote': 'Friday ko dunga', //
                'amount_text': null, 'amount_paise': null, 'due_phrase': 'Friday', 'due_date': '2026-12-18', //
                'confidence': 0.9, 'about': 1, 'about_m': null, 'about_confidence': 0.95,
              },
            ],
          }),
        ),
      );
      await tester.pump();
      await Future.wait([checking, deleting]);
      await tester.pumpAndSettle();
      expect(slow.calls, 1);
      expect(r.count('chat_fact'), 0);
      expect(r.count('chat_message'), 0);
      expect(WhatsAppStore.isDeletePendingIn(r.db), isFalse);
    });

    testWidgets('an interrupted delete finishes on next app open even with WhatsApp off', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      r.finds('Friday ko dunga', due: 'Friday', date: '2026-12-18');
      await c.read(whatsAppProvider.notifier).check();
      r.backup.saved = Uint8List(32);
      r.db.setMeta('chat:whatsapp_backup_on', '1');
      // Simulate process kill after setting delete pending + off.
      WhatsAppStore.setDeletePendingIn(r.db, true);
      WhatsAppStore.setOnIn(r.db, false);

      await tester.runAsync(() => c.read(whatsAppProvider.notifier).checkOnOpen());
      await tester.pumpAndSettle();
      expect(r.count('chat_message'), 0);
      expect(r.count('chat_fact'), 0);
      expect(r.backup.saved, isNull);
      expect(WhatsAppStore.isDeletePendingIn(r.db), isFalse);
    });

    testWidgets('an edited WhatsApp Overview line stops showing its quote after delete everything', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko secret quote', _ms(16, 10));
      r.llm.enqueueJson({'facts': <Object>[]});
      r.overview([('change', 'They say Friday', 'M1')]);
      await c.read(whatsAppProvider.notifier).check();

      c.read(routerProvider).push(Routes.person(1));
      await tester.pumpAndSettle();
      await r.tap(tester, find.byTooltip('Edit or remove this line').first);
      await r.tap(tester, find.text('Edit'));
      await tester.enterText(find.byKey(const Key('overviewEdit')), 'My edited note');
      await r.tap(tester, find.text('Save'));

      await c.read(whatsAppProvider.notifier).deleteAll();
      await tester.pumpAndSettle();
      expect(find.text('My edited note'), findsOneWidget);
      await r.tap(tester, find.text('My edited note'));
      expect(find.textContaining('Friday ko secret quote'), findsNothing);
    });
  });

  group('messages', () {
    testWidgets('their own new date changes the Promise at once; a tap shows both versions', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      r.finds('Friday ko dunga', due: 'Friday', date: '2026-12-18');
      await c.read(whatsAppProvider.notifier).check();
      expect(r.inbox.waiting, isEmpty);
      expect(jsonEncode([for (final q in r.llm.requests) q.messages]), isNot(contains('Amit')), reason: 'names are hidden from the AI');

      c.read(routerProvider).go('${Routes.promises}?side=owed');
      await tester.pumpAndSettle();
      expect(find.text('NEW TERMS'), findsNothing);
      await r.tap(tester, find.text('Changed · WhatsApp 16 Dec'));
      expect(find.text('"Friday ko dunga"'), findsOneWidget);
      expect(find.text('"Thursday tak de dunga"'), findsOneWidget);
      expect(find.text('by 18 Dec'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('a Promise made only in a message is counted and listed, in the words of who said it', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      const text = 'the fee we settled on was 4 lakhs';
      r.inbox.post('Amit Shah', text, _ms(16, 10));
      r.llm.enqueueJson({
        'facts': [
          {
            'm': 0, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'pay the agreed rate', 'quote': text, //
            'amount_text': '4 lakhs', 'amount_paise': 4 * _lakh, 'due_phrase': null, 'due_date': null, //
            'confidence': 0.9, 'about': null, 'about_m': null, 'about_confidence': 0,
          },
        ],
      });
      await c.read(whatsAppProvider.notifier).check();

      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      expect(find.text('You owe (1)'), findsOneWidget);
      expect(find.text('Owed to you (1)'), findsOneWidget, reason: 'the one from the call');
      expect(find.text('You owe nothing right now'), findsNothing);
      expect(find.text('Amit Shah asks you to pay the agreed rate'), findsOneWidget);
      expect(find.text('They say you owe this'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('a Plan has its own section and is in no count', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      const text = 'let us meet on Friday';
      r.inbox.post('Amit Shah', text, _ms(16, 10));
      r.llm.enqueueJson({
        'facts': [
          {
            'm': 0, 'kind': 'promise', 'owed_by': 'both', 'with': 'P1', 'what': 'Meet about the website', 'summary': 'You both meet on Friday.', 'quote': 'meet on Friday', //
            'amount_text': null, 'amount_paise': null, 'due_phrase': 'on Friday', 'due_date': '2026-12-18', //
            'confidence': 0.9, 'about': null, 'about_m': null, 'about_confidence': 0,
          },
        ],
      });
      await c.read(whatsAppProvider.notifier).check();

      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      expect(find.text('You owe (0)'), findsOneWidget);
      expect(find.text('Owed to you (1)'), findsOneWidget, reason: 'the one from the call');
      expect(find.text('Plans\u20021'), findsOneWidget);
      expect(find.text('You and Amit Shah will meet on Friday'), findsOneWidget);
      expect(find.text('Amit Shah'), findsWidgets, reason: 'who sent it');
      expect(find.text('"$text"'), findsOneWidget);
      expect(find.text('Open WhatsApp'), findsNothing);
      await r.tap(tester, find.byIcon(Icons.expand_more));
      expect(find.text('Open WhatsApp'), findsOneWidget, reason: 'the card opens for the rest');
      expect(find.textContaining('Due'), findsNothing);
      expectNoFakeWord(tester);
    });

    testWidgets('another amount waits, with Call and a WhatsApp draft', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', '5.2 lakh lagega', _ms(16, 10));
      r.finds('5.2 lakh lagega', amount: '5.2 lakh', paise: 52 * _lakh ~/ 10);
      await c.read(whatsAppProvider.notifier).check();
      expect(r.promise['amount_paise'], 45 * _lakh ~/ 10);

      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      expect(find.text('Amit says on WhatsApp, 16 Dec'), findsOneWidget);
      expectNoFakeWord(tester);
      await r.tap(tester, find.text('Message'));
      await r.tap(tester, find.text('Open in WhatsApp').last);
      expect(c.read(newTermsProvider), hasLength(1), reason: 'opening a draft settles nothing');
      expect(find.byKey(const Key('termsDraft')), findsNothing);
    });

    testWidgets('without Contacts nothing is taken over or sent', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.contacts.contacts.clear();
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      await c.read(whatsAppProvider.notifier).check();
      expect(r.inbox.waiting, hasLength(1));
      expect(r.llm.requests, isEmpty);
      expect(c.read(whatsAppProvider).problem, contains('Allow Contacts'));
    });

    testWidgets('two contacts with one name: asked once, then read', (tester) async {
      final r = _Rig();
      r.contacts.contacts.add(const SavedContactInfo(lookupKey: 'lk2', displayName: 'Amit Shah', numbersE164: ['+919822222222']));
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'website ka kaam chal raha hai', _ms(16, 10));
      await c.read(whatsAppProvider.notifier).check();
      expect(r.llm.requests, isEmpty, reason: 'it waits for the answer');
      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      expect(find.text('Which Amit Shah is writing to you on WhatsApp?'), findsOneWidget);
      expectNoFakeWord(tester);
      r.llm.enqueueJson({'facts': <Object>[]});
      r.overview([('topics', 'You talk about the website', 'M1')]);
      await r.tap(tester, find.textContaining('+91 98000'));
      expect(find.textContaining('Which Amit Shah'), findsNothing);
      expect(r.llm.requests, isNotEmpty);
    });
  });

  testWidgets('the Overview is written when their page opens; each line opens its source, edits win', (tester) async {
    final r = _Rig();
    final c = await r.on(tester);
    r.overview([('who', 'They are making your website', 'C1'), ('status', 'Delivery is due 17 Dec', 'C1')]);
    c.read(routerProvider).push(Routes.person(1));
    await tester.pumpAndSettle();
    expect(find.text('Overview'), findsOneWidget, reason: jsonEncode([for (final q in r.llm.requests) q.messages]));
    expect(find.text('They are making your website'), findsOneWidget);
    expect(r.llm.requests, hasLength(1));
    expectNoFakeWord(tester);

    await r.tap(tester, find.byTooltip('Edit or remove this line').first);
    await r.tap(tester, find.text('Edit'));
    await tester.enterText(find.byKey(const Key('overviewEdit')), 'Our web developer');
    await r.tap(tester, find.text('Save'));
    expect(find.text('Our web developer'), findsOneWidget);
    expect(find.text('Edited by you'), findsWidgets);

    await r.tap(tester, find.byTooltip('Edit or remove this line').last);
    await r.tap(tester, find.text('Remove'));
    expect(find.text('Delivery is due 17 Dec'), findsNothing);
    await r.tap(tester, find.text('Undo'));
    expect(find.text('Delivery is due 17 Dec'), findsOneWidget);

    await r.tap(tester, find.text('Our web developer'));
    expect(c.read(routerProvider).state.uri.path, Routes.call(1));
  });

  group('beside the calls', () {
    /// Amit moves the date and names another price.
    Future<ProviderContainer> moved(WidgetTester tester, _Rig r) async {
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga, 5.2 lakh lagega', _ms(16, 10));
      r.finds('Friday ko dunga, 5.2 lakh lagega', amount: '5.2 lakh', paise: 52 * _lakh ~/ 10, due: 'Friday', date: '2026-12-18');
      await c.read(whatsAppProvider.notifier).check();
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('Home has one row for Amit, and it opens their page', (tester) async {
      final r = _Rig();
      final c = await moved(tester, r);
      expect([for (final it in c.read(toDoProvider)) if (it.chat != null) (it.kind, it.personId)], [(ToDoKind.newTerms, 1)]);
      c.read(routerProvider).go(Routes.home);
      await tester.pumpAndSettle();
      expect(find.textContaining('New terms on WhatsApp', findRichText: true), findsOneWidget);
      expect(find.textContaining('₹5,20,000', findRichText: true), findsOneWidget);
      expectNoFakeWord(tester);

      c.read(chatActionsProvider).decline(c.read(newTermsProvider).single.factId);
      await tester.pumpAndSettle();
      expect(c.read(newTermsProvider), isEmpty);
    });

    testWidgets('"Keep" is only about the amount on the card; their new date stays', (tester) async {
      final r = _Rig();
      final c = await moved(tester, r);
      int due() => r.db.db.select('SELECT due_at FROM promise').single['due_at'] as int;
      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      await r.tap(tester, find.text('Keep ₹4,50,000'));
      expect(c.read(newTermsProvider), isEmpty);
      expect(due(), endOfIstDayMs(DateTime.utc(2026, 12, 18)));
    });

    testWidgets('a message about a call Promise has no tick and is never late; a chat Promise has both', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga, logo bhi', _ms(16, 10));
      r.llm.enqueueJson({
        'facts': [
          for (final (what, about) in [('Deliver the website', 1), ('Send the logo', null)])
            {
              'm': 0, 'kind': 'promise', 'owed_by': 'other', 'with': 'P1', 'what': what, 'quote': 'Friday ko dunga, logo bhi', //
              'amount_text': null, 'amount_paise': null, 'due_phrase': 'Friday', 'due_date': '2026-12-18', //
              'confidence': 0.9, 'about': about, 'about_m': null, 'about_confidence': about == null ? 0 : 0.95,
            },
        ],
      });
      r.overview([]);
      await c.read(whatsAppProvider.notifier).check();
      pinAppClock(() => DateTime(2026, 12, 20, 11));
      Finder tile(String what) => find.ancestor(of: find.text('Amit Shah will $what'), matching: find.byType(ChatFactTile));
      Finder inTile(String what, Finder f) => find.descendant(of: tile(what), matching: f);
      final facts = c.read(chatStoreProvider).forPerson(1);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: Scaffold(body: ListView(children: [for (final f in facts) ChatFactTile(fact: f)]))),
        ),
      );
      await tester.pumpAndSettle();
      expect(inTile('send the logo', find.byTooltip('Mark done')), findsOneWidget);
      expect(inTile('send the logo', find.textContaining('Was due')), findsOneWidget);
      expect(tile('deliver the website'), findsOneWidget);
      expect(inTile('deliver the website', find.byTooltip('Mark done')), findsNothing);
      expect(inTile('deliver the website', find.textContaining('ue ')), findsNothing);
    });

    testWidgets('New terms for another time on the same day show both times', (tester) async {
      final r = _Rig();
      r.db.db.execute("UPDATE promise SET owed_by = 'user', due_at = ?, due_phrase = '8 pm'", [_ms(17, 20)]);
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Thursday 5 pm tak chahiye', _ms(16, 10));
      r.llm.enqueueJson({
        'facts': [
          {
            'm': 0, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'Deliver the website', 'quote': 'Thursday 5 pm tak chahiye', //
            'amount_text': null, 'amount_paise': null, 'due_phrase': 'Thursday 5 pm', 'due_date': '2026-12-17', //
            'confidence': 0.9, 'about': 1, 'about_m': null, 'about_confidence': 0.95,
          },
        ],
      });
      await c.read(whatsAppProvider.notifier).check();
      c.read(routerProvider).go(Routes.promises);
      await tester.pumpAndSettle();
      expect(find.text('by 17 Dec, 17:00'), findsOneWidget);
      expect(find.text('Keep 17 Dec, 20:00'), findsOneWidget);
    });

    testWidgets('a moved date alone is on Home for a day', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      r.inbox.post('Amit Shah', 'Friday ko dunga', _ms(16, 10));
      r.finds('Friday ko dunga', due: 'Friday', date: '2026-12-18');
      await c.read(whatsAppProvider.notifier).check();
      await tester.pumpAndSettle();
      expect([for (final it in c.read(toDoProvider)) if (it.chat != null) it.kind], [ToDoKind.moved]);
      expect(find.textContaining('Moved on WhatsApp', findRichText: true), findsOneWidget);
      pinAppClock(() => DateTime(2026, 12, 17, 11));
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect([for (final it in c.read(toDoProvider)) if (it.chat != null) it.kind], isEmpty);
    });

    testWidgets('the call page says what the call changed from WhatsApp', (tester) async {
      final r = _Rig();
      final c = await moved(tester, r);
      r.db.db.execute(
        'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state) '
        "VALUES (1, 'k2', '+919800000000', 'in', ?, ?, 60, 'indexed')",
        [_ms(16, 11), _ms(16, 11) + 60000],
      );
      r.db.db.execute(
        'INSERT INTO promise(call_id, person_id, owed_by, what, amount_paise, due_at, status, confidence, extraction_key) '
        "VALUES (2, 1, 'other', 'Deliver the website', ?, ?, 'open', 0.9, 'y')",
        [49 * _lakh ~/ 10, endOfIstDayMs(DateTime.utc(2026, 12, 18))],
      );
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': 1, 'about_confidence': 0.95}]});
      r.overview([]);
      c.read(routerProvider).push(Routes.call(2));
      await tester.pumpAndSettle();
      expect(find.text('On WhatsApp, 16 Dec: ₹5,20,000. On this call: ₹4,90,000.'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('Ask shows a cited message with its icon, and a tap shows the exact words', (tester) async {
      final r = _Rig();
      await moved(tester, r);
      final hit = ChatSearch(r.db).find(query: 'website').single;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: MaterialApp(home: Scaffold(body: AskSourceRow.message(hit))),
        ),
      );
      expect(find.text('Amit Shah · WhatsApp · 16 Dec'), findsOneWidget);
      expect(find.byIcon(Icons.chat_outlined), findsOneWidget);
      await tester.tap(find.byType(AskSourceRow));
      await tester.pumpAndSettle();
      expect(find.text('"Friday ko dunga, 5.2 lakh lagega"'), findsOneWidget);
      expect(find.text("Open Amit Shah's page"), findsOneWidget);
      expectNoFakeWord(tester);
    });

    test('the alert has counts only', () {
      expect(chatNoticeText(changed: 1, newTerms: 0), '1 promise moved');
      expect(chatNoticeText(changed: 2, newTerms: 1), '2 promises moved · 1 with new terms to check');
    });
  });

  group("the User's side, from the backup", () {
    final key = List.generate(32, (i) => i.toRadixString(16).padLeft(2, '0')).join();

    testWidgets('set up with the key; both sides are kept, the opened backup is not', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      c.read(routerProvider).go(Routes.whatsApp);
      await tester.pumpAndSettle();
      await r.tap(tester, find.byKey(const Key('whatsAppYourSide')));
      expectNoFakeWord(tester);
      await r.tap(tester, find.byKey(const Key('backupAllow')));
      expect(r.backup.opened, 1);
      r.backup.allowed = true;
      c.invalidate(whatsAppFilesAllowedProvider);
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('backupKey')), 'my password');
      await r.tap(tester, find.byKey(const Key('backupConnect')));
      expect(find.text('The key has 64 digits and letters from a to f.'), findsOneWidget);

      Future<void> connect(String text) async {
        await tester.enterText(find.byKey(const Key('backupKey')), text);
        await tester.ensureVisible(find.byKey(const Key('backupConnect')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('backupConnect')));
        // Real files and a real isolate, step by step with the test's clock.
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
          if (i > 5 && find.text('Opening the backup').evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
      }

      await connect('0' * 64);
      expect(find.text(BackupTrouble.wrongKey.text), findsOneWidget);
      expect(r.backup.saved, isNull);

      r.llm.enqueueJson({'facts': <Object>[]});
      r.overview([]);
      await connect(key);
      expect(find.text('Your own replies are included'), findsOneWidget);
      expect(r.backup.saved, hasLength(32));
      expect(r.backup.clean, isTrue, reason: 'it holds every chat');
      expect(r.db.db.select('SELECT text FROM chat_message WHERE by_user = 1').map((x) => x['text']), ['Ok, 5.2 lakh is fine']);
      expect(r.count('chat_source'), 1, reason: 'only Amit had a call');
      expectNoFakeWord(tester);

      await r.tap(tester, find.byKey(const Key('whatsAppYourSideOff')));
      expect(r.backup.saved, isNull);
      expect(find.text('Add your own replies'), findsOneWidget);
    });

    testWidgets('says plainly when access is taken away; the same backup is not read twice', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      final store = c.read(whatsAppStoreProvider)!, backup = c.read(whatsAppBackupProvider);
      await tester.runAsync(() async {
        r.backup.allowed = true;
        final saved = await r.contacts.all();
        expect(await backup.connect(parseBackupKey(key)!, store, saved), isNull);
        final at = backup.readAtMs;
        expect(await backup.check(store, saved), 0);
        expect(backup.readAtMs, at);
        r.backup.allowed = false;
        await backup.check(store, saved);
        expect(backup.trouble, BackupTrouble.noAccess);
        r.backup
          ..allowed = true
          ..exists = false;
        await backup.check(store, saved);
        expect(backup.trouble, BackupTrouble.noFile);
      });
      expect(r.backup.clean, isTrue);
    });

    testWidgets('the warning goes when the same backup can be opened again', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      final store = c.read(whatsAppStoreProvider)!, backup = c.read(whatsAppBackupProvider);
      await tester.runAsync(() async {
        r.backup.allowed = true;
        final saved = await r.contacts.all();
        await backup.connect(parseBackupKey(key)!, store, saved);
        final at = backup.readAtMs;
        for (final (allowed, exists) in [(false, true), (true, false)]) {
          r.backup
            ..allowed = allowed
            ..exists = exists;
          await backup.check(store, saved);
          expect(backup.trouble, isNotNull);
          r.backup
            ..allowed = true
            ..exists = true;
          expect(await backup.check(store, saved), 0);
          expect((backup.trouble, backup.readAtMs), (null, at));
        }
      });
    });

    testWidgets('delete everything takes the key too, while the backup is still opening', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      final whatsApp = c.read(whatsAppProvider.notifier);
      r.backup.allowed = true;
      var done = false;
      unawaited(Future.wait([whatsApp.connectBackup(parseBackupKey(key)!), whatsApp.deleteAll()]).whenComplete(() => done = true));
      // Real files and a real isolate, step by step with the test's clock.
      for (var i = 0; i < 100 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(done, isTrue);
      expect(r.backup.saved, isNull);
      expect(c.read(whatsAppBackupProvider).isOn, isFalse);
      expect(r.count('chat_message'), 0);
    });

    testWidgets('an opened backup left by a kill is swept on app open even when backup is off, and on disconnect', (tester) async {
      final r = _Rig();
      final c = await r.pump(tester);
      final orphan = File('${r.backup.dir.path}/wa_backup/killed.db')..createSync(recursive: true)..writeAsStringSync('plain chat copy');
      final opening = File('${r.backup.dir.path}/wa_backup/opening.db')..writeAsStringSync('being opened');
      orphan.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 6)));
      expect(r.backup.clean, isFalse);

      // App opens with WhatsApp and backup both off: leftover file must still be deleted.
      await tester.runAsync(() => c.read(whatsAppProvider.notifier).checkOnOpen());
      expect(orphan.existsSync(), isFalse);
      // A backup that is being opened for the first time is not touched.
      expect(opening.existsSync(), isTrue);

      // Disconnect also sweeps any file in wa_backup immediately.
      final orphan2 = File('${r.backup.dir.path}/wa_backup/killed2.db')..createSync(recursive: true)..writeAsStringSync('plain chat copy');
      r.backup.saved = Uint8List(32);
      await tester.runAsync(() => c.read(whatsAppBackupProvider).disconnect());
      expect(orphan2.existsSync(), isFalse);
      expect(r.backup.clean, isTrue);
      expect(r.backup.saved, isNull);
    });

    testWidgets('full phone storage (ENOSPC) reports noSpace while other file errors report damaged', (tester) async {
      final r = _Rig();
      final c = await r.on(tester);
      final store = c.read(whatsAppStoreProvider)!, backup = c.read(whatsAppBackupProvider);
      await tester.runAsync(() async {
        r.backup.allowed = true;
        final saved = await r.contacts.all();
        r.backup.fileError = const FileSystemException('write failed', '', OSError('No space left on device', 28));
        expect(await backup.connect(parseBackupKey(key)!, store, saved), BackupTrouble.noSpace);
        expect(BackupTrouble.noSpace.text.contains('—'), isFalse);

        r.backup.fileError = const FileSystemException('read failed', '', OSError('I/O error', 5));
        expect(await backup.connect(parseBackupKey(key)!, store, saved), BackupTrouble.damaged);
      });
    });
  });

  group('the Guard', () {
    ({WhatsAppWatch watch, StreamController<void> arrivals, List<bool> checks, List<int> changed, void Function(bool) call}) rig({int stored = 1}) {
      final arrivals = StreamController<void>();
      final checks = <bool>[], changed = <int>[];
      var onCall = false;
      final w = WhatsAppWatch(
        arrivals: arrivals.stream,
        check: ({required read}) async {
          checks.add(read);
          return (stored: read ? 0 : stored, changed: true);
        },
        onCall: () => onCall,
        onChanged: () => changed.add(1),
      );
      return (watch: w, arrivals: arrivals, checks: checks, changed: changed, call: (v) => onCall = v);
    }

    test('stores within seconds, sends within a minute', () => fakeAsync((t) {
      final r = rig();
      r.watch.start();
      t.elapse(const Duration(seconds: 40));
      expect(r.checks, [true], reason: 'what came while it was off');
      r.arrivals..add(null)..add(null)..add(null);
      t.elapse(const Duration(seconds: 3));
      expect(r.checks, [true, false], reason: 'one look for all three');
      t.elapse(const Duration(seconds: 57));
      expect(r.checks, [true, false, true]);
      t.elapse(const Duration(minutes: 15));
      expect(r.checks, [true, false, true, true]);
      r.watch.stop();
      t.elapse(const Duration(hours: 1));
      expect(r.checks, hasLength(4));
    }));

    test('sends nothing during a call', () => fakeAsync((t) {
      final r = rig()..call(true);
      r.watch.start();
      r.arrivals.add(null);
      t.elapse(const Duration(minutes: 5));
      expect(r.checks, [false], reason: 'only stored');
      r.call(false);
      t.elapse(const Duration(minutes: 1));
      expect(r.checks, [false, true]);
      r.watch.stop();
    }));
  });
}
