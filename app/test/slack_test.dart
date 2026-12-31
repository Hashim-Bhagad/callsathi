// The in-memory store for tests ships only in the platform package.
// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';

import 'package:callsathi/data/chats.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/slack/slack_screen.dart' show slackManifest;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart' show privateGateProvider, widgetRefresherProvider;
import 'package:callsathi/router/router.dart';
import 'package:callsathi/slack/slack_service.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show PromiseRowsWidget, WidgetPromise, endOfIstDayMs;
import 'package:callsathi_core/src/testing/fake_slack.dart';
import 'package:callsathi_core/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _lakh = 100000 * 100;
int _ms(int d, int h) => DateTime(2026, 12, d, h).millisecondsSinceEpoch;

class _FailingTokenStore extends FakeSlackTokenStore {
  @override
  Future<void> write(SlackTokens? t) async => throw StateError('keystore down');
}

class _WidgetRows extends RecordingWidgetRefresher implements PromiseRowsWidget {
  List<WidgetPromise> rows = [];

  @override
  Future<void> setRows(List<WidgetPromise> rows, {required int newInquiries}) async => this.rows = rows;
}

/// Simulates a workspace with >2,000 accounts where `users.list` omits some
/// users that `users.info` still returns.
class _TruncatedUsersSlackApi extends SlackApi {
  _TruncatedUsersSlackApi(this._inner, {required this.omitFromList});
  final SlackApi _inner;
  final Set<String> omitFromList;

  @override
  Future<SlackSignIn> finishSignIn(SlackSignInRequest request, String code, {required int nowMs}) =>
      _inner.finishSignIn(request, code, nowMs: nowMs);
  @override
  Future<SlackTokens> renew(SlackTokens old, {required int nowMs}) => _inner.renew(old, nowMs: nowMs);
  @override
  Future<void> revoke(String token) => _inner.revoke(token);
  @override
  Future<String?> workspaceUrl(String token) => _inner.workspaceUrl(token);
  @override
  Future<List<SlackChannel>> channels(String token) => _inner.channels(token);
  @override
  Future<SlackUser> user(String token, String id) => _inner.user(token, id);
  @override
  Future<Map<String, SlackUser>> users(String token) async {
    final all = await _inner.users(token);
    return {
      for (final e in all.entries)
        if (!omitFromList.contains(e.key)) e.key: e.value,
    };
  }

  @override
  Future<SlackPage> history(String token, String channel, {required String oldest, int maxPages = 5}) =>
      _inner.history(token, channel, oldest: oldest, maxPages: maxPages);
  @override
  Future<SlackPage> replies(String token, String channel, String threadTs, {required String oldest, int maxPages = 2}) =>
      _inner.replies(token, channel, threadTs, oldest: oldest, maxPages: maxPages);
}

/// Amit agreed on the 15th to 4.5 lakh by the 17th, then writes "5.2L" in a
/// direct message on the 17th.
class _Rig {
  _Rig({
    this.name = 'Amit Shah',
    this.phone = '+91 98000 00000',
    this.builtInId = '',
    String initialMessage = 'Final is 5.2L',
  }) {
    db.db.execute("INSERT INTO person(display_name, name_source, contact_lookup_key, updated_at) VALUES (?, 'saved', 'lk', 0)", [name]);
    db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', 1)");
    db.db.execute(
      "INSERT INTO call(person_id, source_key, e164, direction, started_at, ingest_state) VALUES (1, 'k', '+919800000000', 'in', ?, 'indexed')",
      [_ms(15, 18)],
    );
    db.db.execute("INSERT INTO turn(call_id, idx, t_start_ms, t_end_ms, text_original) VALUES (1, 0, 42000, 45000, 'saadhe chaar lakh de dunga')");
    db.db.execute(
      "INSERT INTO promise(call_id, person_id, owed_by, what, amount_paise, due_at, turn_idx, status, confidence, extraction_key) "
      "VALUES (1, 1, 'other', 'Pay for the website', ?, ?, 0, 'open', 0.9, 'x')",
      [45 * _lakh ~/ 10, endOfIstDayMs(DateTime.utc(2026, 12, 17))],
    );
    slack
      ..addUser('UAMIT', 'Amit Shah', phone: phone)
      ..addDm('DAMIT', 'UAMIT')
      ..addChannel('C1', 'website')
      ..post('DAMIT', 'UAMIT', initialMessage, _ms(17, 10));
  }
  final String name;
  final String? phone;

  /// The release build's SLACK_CLIENT_ID; '' is a build without one.
  final String builtInId;
  final authorizeUrls = <Uri>[];
  final db = MemoryDatabase.inMemory();
  final slack = FakeSlack();
  final llm = FakeLlmClient();
  FakeSlackTokenStore tokens = FakeSlackTokenStore();
  final opened = <String>[];
  bool deny = false;

  void answer({int? about = 1, String kind = 'change', String owedBy = 'other'}) => llm.enqueueJson({
    'facts': [
      {
        'm': 0, 'kind': kind, 'owed_by': owedBy, 'with': 'P1', 'what': 'Pay for the website', 'quote': 'Final is 5.2L', //
        'amount_text': '5.2L', 'amount_paise': 52 * _lakh ~/ 10, 'due_phrase': null, 'due_date': null, //
        'confidence': 0.9, 'about': about, 'about_confidence': 0.9,
      },
    ],
  });

  Future<ProviderContainer> pump(WidgetTester tester, {WidgetRefresher? widget, SlackApi? apiOverride}) async {
    pinAppClock(() => DateTime(2026, 12, 17, 12));
    addTearDown(() => pinAppClock(null));
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    await pumpApp(
      tester,
      overrides: [
        memoryDatabaseProvider.overrideWithValue(db),
        if (widget != null) widgetRefresherProvider.overrideWithValue(widget),
        slackApiProvider.overrideWithValue(apiOverride ?? slack.api),
        slackTokenStoreProvider.overrideWithValue(tokens),
        slackBuiltInClientIdProvider.overrideWithValue(builtInId),
        slackBrowserProvider.overrideWithValue((url) async {
          authorizeUrls.add(url);
          return '${slack.approve(url, deny: deny)}';
        }),
        slackLlmProvider.overrideWithValue(llm),
        openLinkProvider.overrideWithValue((url) async {
          opened.add(url);
          return true;
        }),
      ],
    );
    return ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<ProviderContainer> connected(WidgetTester tester, {bool check = true, WidgetRefresher? widget}) async {
    final c = await pump(tester, widget: widget);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('slackClientId')), '1.2');
    await tester.pump();
    await tap(tester, find.byKey(const Key('connectSlack')));
    await tap(tester, find.byKey(const Key('slack-DAMIT')));
    if (check) await tap(tester, find.byKey(const Key('slackCheckNow')));
    return c;
  }

  Map<String, Object?> get promise => db.db.select('SELECT * FROM promise').first;
}

void main() {
  testWidgets('connect: says what happens first, needs an ID, and nothing is picked', (tester) async {
    final r = _Rig();
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.settings);
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.byKey(const Key('slackTile')), find.byType(Scrollable).last);
    await r.tap(tester, find.byKey(const Key('slackTile')));
    expect(find.textContaining('go to online AI hosts'), findsOneWidget);
    expect(find.textContaining('Fireworks AI'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expectNoFakeWord(tester);
    await r.tap(tester, find.byKey(const Key('slackHelp')));
    expectNoFakeWord(tester);

    await tester.enterText(find.byKey(const Key('slackClientId')), ' 1.2 ');
    await tester.pump();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text('Demo'), findsOneWidget);
    expect(find.text('Amit Shah'), findsOneWidget);
    expect(find.text('website'), findsOneWidget);
    expect(tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).map((t) => t.value), everyElement(isFalse));
    expect(r.llm.requests, isEmpty, reason: 'nothing is read before a choice');
    expectNoFakeWord(tester);
  });

  testWidgets('a build with its own client ID connects in one tap, and disconnects', (tester) async {
    final r = _Rig(builtInId: '111.222')..answer();
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    expect(find.textContaining('go to online AI hosts'), findsOneWidget);
    expect(find.textContaining('Fireworks AI'), findsNothing);
    expect(find.byKey(const Key('slackClientId')), findsNothing);
    expect(find.byKey(const Key('slackHelp')), findsNothing);
    expect(find.byKey(const Key('copyManifest')), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    expectNoFakeWord(tester);

    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(r.authorizeUrls.single.queryParameters['client_id'], '111.222');
    expect(r.tokens.tokens?.clientId, '111.222');
    expect(c.read(sharedPrefsProvider).getString(SlackPrefs.clientId), isNull, reason: 'nothing to remember');
    expect(find.text('Demo'), findsOneWidget);
    await r.tap(tester, find.byKey(const Key('slack-DAMIT')));
    await r.tap(tester, find.byKey(const Key('slackCheckNow')));
    expect(c.read(newTermsProvider), hasLength(1));

    await r.tap(tester, find.byKey(const Key('slackDisconnect')));
    await r.tap(tester, find.text('Disconnect and delete').last);
    expect(r.slack.revoked, isTrue);
    expect(r.tokens.tokens, isNull);
    expect(find.byKey(const Key('connectSlack')), findsOneWidget);
    expect(find.byKey(const Key('slackClientId')), findsNothing);
  });

  testWidgets('a "no" in Slack connects nothing and says so', (tester) async {
    final r = _Rig()..deny = true;
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('slackClientId')), '1.2');
    await tester.pump();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text('You said no in Slack, so nothing is connected.'), findsOneWidget);
    expect(r.tokens.tokens, isNull);
  });

  testWidgets('a sign-in that fails half way leaves nothing behind, here or in Slack', (tester) async {
    final r = _Rig(builtInId: '111.222')..slack.down = 'auth.test';
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text("Couldn't reach Slack. Check your internet and try again."), findsOneWidget);
    expect(r.tokens.tokens, isNull);
    expect(r.slack.revoked, isTrue);

    r.slack.down = null;
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text('Demo'), findsOneWidget);
    expect(ChatStore(r.db).account!.url, 'https://demo.slack.com/');
  });

  testWidgets('a Keystore write failure during sign-in revokes the token at Slack', (tester) async {
    final r = _Rig(builtInId: '111.222')..tokens = _FailingTokenStore();
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text("The sign-in didn't work. Try again."), findsOneWidget);
    expect(r.tokens.tokens, isNull);
    expect(r.slack.revoked, isTrue);
    expect(ChatStore(r.db).account, isNull);
  });

  testWidgets('New terms: nothing changes until the User says so, and Undo', (tester) async {
    final r = _Rig()..answer();
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    expect(find.text('NEW TERMS'), findsOneWidget);
    expect(find.text('Amit says on Slack, 17 Dec'), findsOneWidget);
    expect(find.text('Now, from the call on 15 Dec'), findsOneWidget);
    expect(find.text('"saadhe chaar lakh de dunga"'), findsOneWidget);
    expect(find.text('"Final is 5.2L"'), findsOneWidget);
    expect(find.text('₹4,50,000'), findsWidgets);
    expect(find.text('₹5,20,000'), findsOneWidget);
    expect(r.promise['amount_paise'], 45 * _lakh ~/ 10, reason: 'a message never changes money');
    expectNoFakeWord(tester);

    await r.tap(tester, find.text('Open in Slack'));
    expect(r.opened.single, startsWith('https://demo.slack.com/archives/DAMIT/p'));

    await r.tap(tester, find.text('Use ₹5,20,000'));
    expect(find.text('NEW TERMS'), findsNothing);
    expect(r.promise['amount_paise'], 52 * _lakh ~/ 10);
    await r.tap(tester, find.text('Undo'));
    expect(r.promise['amount_paise'], 45 * _lakh ~/ 10);
    expect(find.text('NEW TERMS'), findsOneWidget);

    await r.tap(tester, find.text('Keep ₹4,50,000'));
    expect(find.text('NEW TERMS'), findsNothing);
    expect(r.promise['amount_paise'], 45 * _lakh ~/ 10);
  });

  testWidgets('a changed Promise says so, and a tap shows every version', (tester) async {
    final r = _Rig()..answer();
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await r.tap(tester, find.text('Use ₹5,20,000'));
    await r.tap(tester, find.textContaining('Owed to you ('));
    await r.tap(tester, find.text('Changed · Slack 17 Dec'));
    expect(find.text('CHANGED'), findsOneWidget);
    expect(find.text('FIRST SAID'), findsOneWidget);
    expect(find.text('"Final is 5.2L"'), findsOneWidget);
    expect(find.text('"saadhe chaar lakh de dunga"'), findsOneWidget);
    expectNoFakeWord(tester);

    await r.tap(tester, find.byKey(const Key('takeBack')));
    expect(r.promise['amount_paise'], 45 * _lakh ~/ 10);

    // Undo after taking back accepted New terms restores the accepted amount without bringing back New terms.
    await r.tap(tester, find.text('Undo'));
    expect(r.promise['amount_paise'], 52 * _lakh ~/ 10);
    expect(find.text('NEW TERMS'), findsNothing);
  });

  testWidgets('Take this change back is hidden when a later call stated the same date itself', (tester) async {
    final r = _Rig();
    r.db.db.execute('DELETE FROM promise');
    r.slack
      ..post('DAMIT', 'UAMIT', 'I will send the logo Wednesday', _ms(14, 10))
      ..post('DAMIT', 'UAMIT', 'actually Friday', _ms(14, 12));
    r.llm.enqueueJson({
      'facts': [
        {
          'm': 0, 'kind': 'promise', 'owed_by': 'other', 'with': 'P1', 'what': 'Send logo', 'quote': 'logo Wednesday', //
          'amount_text': null, 'amount_paise': null, 'due_phrase': 'Wednesday', 'due_date': '2026-12-16', //
          'confidence': 0.9, 'about': null, 'about_m': null, 'about_confidence': 0,
        },
        {
          'm': 1, 'kind': 'change', 'owed_by': 'other', 'with': 'P1', 'what': 'Send logo', 'quote': 'actually Friday', //
          'amount_text': null, 'amount_paise': null, 'due_phrase': 'Friday', 'due_date': '2026-12-18', //
          'confidence': 0.9, 'about': null, 'about_m': 0, 'about_confidence': 0.95,
        },
      ],
    });
    final c = await r.connected(tester);
    final rootId = ChatStore(r.db).openPromises().single.id;

    // A later call states Friday explicitly on the call itself.
    final laterCall = r.db.db.select('SELECT id FROM call').first['id'] as int;
    r.db.db.execute(
      "INSERT INTO promise(call_id, person_id, owed_by, what, due_at, due_phrase, confidence, extraction_key) "
      "VALUES (?, 1, 'other', 'Send logo', ?, 'Friday', 0.95, 'k-friday')",
      [laterCall, endOfIstDayMs(DateTime.utc(2026, 12, 18))],
    );
    final callPromiseId = r.db.db.lastInsertRowId;
    ChatStore(r.db).commitLaterCalls({callPromiseId: DealRef.chat(rootId)});
    c.read(memoryRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();

    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await r.tap(tester, find.textContaining('Owed to you ('));
    await r.tap(tester, find.text('Changed · Slack 14 Dec'));
    expect(find.text('CHANGED'), findsOneWidget);
    expect(find.byKey(const Key('takeBack')), findsNothing);
  });

  testWidgets('Call and Message: a draft the User sends', (tester) async {
    final r = _Rig()..answer();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await r.tap(tester, find.text('Call'));
    expect((c.read(platformApiProvider) as FakePlatformApi).dialed, ['+919800000000']);
    await r.tap(tester, find.text('Message'));
    expectNoFakeWord(tester);
    await r.tap(tester, find.text('Copy and open Slack'));
    expect(
      copied,
      'Hi Amit, on our call on 15 Dec we said ₹4,50,000. Your Slack message on 17 Dec says ₹5,20,000. Which one is right?',
    );
    expect(r.opened, hasLength(1));
  });

  testWidgets('the draft does not put a date from a later message on the call', (tester) async {
    // The User owes it by the 17th. Amit gives till Monday the 21st, then
    // asks for Saturday the 19th.
    final r = _Rig();
    r.db.db.execute("UPDATE promise SET owed_by = 'user'");
    r.slack
      ..post('DAMIT', 'UAMIT', 'ok take till Monday', _ms(16, 9))
      ..post('DAMIT', 'UAMIT', 'need it by Saturday', _ms(17, 11));
    Map<String, Object?> fact(int m, String quote, String phrase, String date) => {
      'm': m, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'Pay for the website', 'quote': quote, //
      'amount_text': null, 'amount_paise': null, 'due_phrase': phrase, 'due_date': date, //
      'confidence': 0.9, 'about': 1, 'about_confidence': 0.9,
    };
    r.llm.enqueueJson({
      'facts': [fact(0, 'ok take till Monday', 'Monday', '2026-12-21'), fact(2, 'need it by Saturday', 'Saturday', '2026-12-19')],
    });
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    expect(find.text('Now, from Slack on 16 Dec'), findsOneWidget);
    await r.tap(tester, find.text('Message'));
    await r.tap(tester, find.text('Copy and open Slack'));
    expect(
      copied,
      'Hi Amit, in our chat on 16 Dec it was by 21 Dec. Your Slack message on 17 Dec says by 19 Dec. Which one is right?',
    );
    expectNoFakeWord(tester);
  });

  testWidgets('the draft does not name one source when amount is from the call and date is from a message', (tester) async {
    final r = _Rig();
    r.db.db.execute("UPDATE promise SET owed_by = 'user'");
    r.slack
      ..post('DAMIT', 'UAMIT', 'ok take till Monday', _ms(16, 9))
      ..post('DAMIT', 'UAMIT', 'need 5.2L by Saturday', _ms(17, 11));
    r.llm.enqueueJson({
      'facts': [
        {
          'm': 0, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'Pay for the website',
          'quote': 'ok take till Monday', 'amount_text': null, 'amount_paise': null,
          'due_phrase': 'Monday', 'due_date': '2026-12-21', 'confidence': 0.9, 'about': 1, 'about_confidence': 0.9,
        },
        {
          'm': 2, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'Pay for the website',
          'quote': 'need 5.2L by Saturday', 'amount_text': '5.2L', 'amount_paise': 52 * _lakh ~/ 10,
          'due_phrase': 'Saturday', 'due_date': '2026-12-19', 'confidence': 0.9, 'about': 1, 'about_confidence': 0.9,
        },
      ],
    });
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await r.tap(tester, find.text('Message'));
    await r.tap(tester, find.text('Copy and open Slack'));
    expect(
      copied,
      'Hi Amit, earlier we had ₹4,50,000 by 21 Dec. Your Slack message on 17 Dec says ₹5,20,000 by 19 Dec. Which one is right?',
    );
    expectNoFakeWord(tester);
  });

  testWidgets('the draft keeps the call wording when both waiting details are still from the call', (tester) async {
    final r = _Rig();
    r.db.db.execute(
      "UPDATE promise SET owed_by = 'user', due_at = ?",
      [endOfIstDayMs(DateTime.utc(2026, 12, 21))],
    );
    r.slack.post('DAMIT', 'UAMIT', 'need 5.2L by Saturday', _ms(17, 11));
    r.llm.enqueueJson({
      'facts': [
        {
          'm': 1, 'kind': 'change', 'owed_by': 'user', 'with': 'P1', 'what': 'Pay for the website',
          'quote': 'need 5.2L by Saturday', 'amount_text': '5.2L', 'amount_paise': 52 * _lakh ~/ 10,
          'due_phrase': 'Saturday', 'due_date': '2026-12-19', 'confidence': 0.9, 'about': 1, 'about_confidence': 0.9,
        },
      ],
    });
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await r.tap(tester, find.text('Message'));
    await r.tap(tester, find.text('Copy and open Slack'));
    expect(
      copied,
      'Hi Amit, on our call on 15 Dec we said ₹4,50,000 by 21 Dec. Your Slack message on 17 Dec says ₹5,20,000 by 19 Dec. Which one is right?',
    );
    expectNoFakeWord(tester);
  });

  testWidgets('a Slack promise has its own group and counts with the calls', (tester) async {
    final r = _Rig()..answer(about: null, kind: 'promise', owedBy: 'user');
    final c = await r.connected(tester);
    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    expect(find.text('You owe (1)'), findsOneWidget);
    expect(find.text('From messages\u20021'), findsOneWidget);
    await r.tap(tester, find.byTooltip('Mark done'));
    expect(find.text('From messages\u20021'), findsNothing);

    c.read(routerProvider).push(Routes.person(1));
    await tester.pumpAndSettle();
    expect(find.text('Messages\u20021'), findsOneWidget);
  });

  testWidgets('a name alone is asked about, then compared', (tester) async {
    final r = _Rig(name: 'Amit', phone: null)..answer(about: null);
    await r.connected(tester);
    expect(find.text('Is Amit Shah on Slack someone you talk to on calls?'), findsOneWidget);
    expectNoFakeWord(tester);
    r.llm.enqueueJson({
      'links': [
        {'fact': 0, 'about': 1, 'about_confidence': 0.9},
      ],
    });
    await r.tap(tester, find.textContaining('Yes, Amit'));
    expect(ChatStore(r.db).newTerms(), hasLength(1));
    expect(find.textContaining('someone you talk to'), findsNothing);
  });

  testWidgets('disconnect deletes it all and ends the sign-in at Slack', (tester) async {
    final r = _Rig()..answer();
    await r.connected(tester);
    await r.tap(tester, find.byKey(const Key('slackDisconnect')));
    await r.tap(tester, find.text('Disconnect and delete').last);
    expect(find.text('Disconnected. Everything from Slack is deleted.'), findsOneWidget);
    expect(r.slack.revoked, isTrue);
    expect(r.tokens.tokens, isNull);
    for (final t in ['chat_source', 'chat_person', 'chat_fact', 'fact_match']) {
      expect(r.db.db.select('SELECT * FROM $t'), isEmpty, reason: t);
    }
    expect(find.byKey(const Key('connectSlack')), findsOneWidget);
  });

  testWidgets('opening the app checks by itself, at most every 2 minutes', (tester) async {
    final r = _Rig();
    final c = await r.connected(tester, check: false);
    r.answer();
    for (var i = 0; i < 2; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }
    expect(r.llm.requests, hasLength(1));
    expect(c.read(newTermsProvider), hasLength(1));
    expect(r.slack.calls.where((c) => c.method == 'conversations.history'), hasLength(1));
  });

  testWidgets('Slack waits for Contacts access when it cannot read a Private contact', (tester) async {
    final r = _Rig(phone: null);
    final c = await r.connected(tester, check: false);
    final gate = await c.read(privateGateProvider.future);
    gate.addContact(const SavedContactInfo(lookupKey: 'lk', displayName: 'Amit Shah', numbersE164: []));

    await r.tap(tester, find.byKey(const Key('slackCheckNow')));

    expect(find.text('Allow Contacts access to check Slack and leave out Private people.'), findsOneWidget);
    expect(r.llm.requests, isEmpty);
    expect(r.slack.calls.where((call) => call.method == 'conversations.history'), isEmpty);
  });

  testWidgets('checking Slack and unticking a source both update the widget due date', (tester) async {
    final r = _Rig(initialMessage: 'I will pay on Monday');
    final widget = _WidgetRows();
    await r.connected(tester, check: false, widget: widget);
    final initialDue = r.promise['due_at'];
    r.llm.enqueueJson({
      'facts': [
        {
          'm': 0, 'kind': 'change', 'owed_by': 'other', 'with': 'P1', 'what': 'Pay for the website',
          'quote': 'I will pay on Monday', 'due_phrase': 'Monday', 'due_date': '2026-12-21',
          'confidence': 0.9, 'about': 1, 'about_confidence': 0.9,
        },
      ],
    });

    await r.tap(tester, find.byKey(const Key('slackCheckNow')));
    expect(r.promise['due_at'], endOfIstDayMs(DateTime.utc(2026, 12, 21)));
    expect(widget.rows.single.dueAt, r.promise['due_at']);

    await r.tap(tester, find.byKey(const Key('slack-DAMIT')));
    expect(r.promise['due_at'], initialDue);
    expect(widget.rows.single.dueAt, initialDue);
  });

  test('the setup text asks for reading only, and PKCE', () {
    expect(slackManifest, contains('pkce_enabled: true'));
    expect(slackManifest, contains('- callsathislack://oauth'));
    expect(slackManifest, isNot(contains(':write')));
    expect(jsonEncode(slackManifest), isNot(contains('secret')));
  });

  testWidgets('before the first call, real Slack Promises do not mix into Sample counts or the Sample page', (tester) async {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    // Real Memory has no calls (Sample is showing), but Slack already found a Promise and a Plan.
    db.db.execute("INSERT INTO chat_source(kind, account_id, external_id, name, type, created_at) VALUES ('slack', 'T1', 'D1', 'Priya', 'dm', 0)");
    final src = db.db.lastInsertRowId;
    db.db.execute("INSERT INTO chat_person(kind, account_id, external_id, display_name, updated_at) VALUES ('slack', 'T1', 'U1', 'Priya', 0)");
    final cp = db.db.lastInsertRowId;
    db.db.execute(
      "INSERT INTO chat_fact(source_id, chat_person_id, message_id, sent_at, by_user, kind, owed_by, what, quote, confidence, status, extraction_key) "
      "VALUES (?, ?, 'm1', ?, 1, 'promise', 'user', 'Send the invoice on Friday', 'I will send the invoice on Friday', 0.9, 'open', 'slack:m1')",
      [src, cp, _ms(17, 10)],
    );
    final futureDue = DateTime.now().add(const Duration(days: 2)).millisecondsSinceEpoch;
    db.db.execute(
      "INSERT INTO chat_fact(source_id, chat_person_id, message_id, sent_at, by_user, kind, owed_by, what, due_at, quote, confidence, status, extraction_key) "
      "VALUES (?, ?, 'm2', ?, 0, 'promise', 'other', 'Meet at site', ?, 'Let us meet at site', 0.9, 'open', 'slack:m2')",
      [src, cp, _ms(17, 11), futureDue],
    );
    db.db.execute('INSERT INTO chat_plan(fact_id) VALUES (?)', [db.db.lastInsertRowId]);

    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    expect(c.read(usingSampleProvider), isTrue);
    expect(c.read(chatPromisesProvider), isEmpty);
    expect(c.read(chatPlansProvider), isEmpty);
    expect(c.read(newTermsProvider), isEmpty);

    final sampleFirm = c.read(openPromisesProvider).where((p) => p.isFirm).toList();
    final sampleOwe = sampleFirm.where((p) => p.owedBy == OwedBy.user).length;
    final sampleOwed = sampleFirm.length - sampleOwe;
    expect(find.text('You owe $sampleOwe · Owed to you $sampleOwed'), findsOneWidget);

    c.read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    expect(find.text('You owe ($sampleOwe)'), findsOneWidget);
    expect(find.text('Owed to you ($sampleOwed)'), findsOneWidget);
    expect(find.byKey(const Key('fromMessages')), findsNothing);
    expect(find.byKey(const Key('plans')), findsNothing);

    // Once a real call exists, the real Slack Promise and Plan appear.
    db.db.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES ('Priya', 'saved', 0)");
    final pid = db.db.lastInsertRowId;
    db.db.execute(
      "INSERT INTO call(person_id, source_key, e164, direction, started_at, ingest_state) VALUES (?, 'k1', '+919800000001', 'in', ?, 'indexed')",
      [pid, _ms(17, 12)],
    );
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(c.read(usingSampleProvider), isFalse);
    expect(c.read(chatPromisesProvider), hasLength(1));
    expect(c.read(chatPlansProvider), hasLength(1));
    expect(find.text('You owe (1)'), findsOneWidget);
    expect(find.byKey(const Key('fromMessages')), findsOneWidget);
    expect(find.byKey(const Key('plans')), findsOneWidget);
  });

  testWidgets('revoked Slack sign-in with no picked channels switches to Connect again', (tester) async {
    final r = _Rig(builtInId: '111.222');
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    expect(find.text('Connected. Pick what to read below.'), findsOneWidget);

    // Sign-in ends on Slack's side while nothing is ticked.
    r.slack.revoked = true;
    c.invalidate(slackChoicesProvider);
    await tester.pumpAndSettle();

    expect(ChatStore(r.db).account!.signedOut, isTrue);
    expect(find.text('Connect again'), findsOneWidget);
    expect(find.textContaining('Slack ended the sign-in to Demo.'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a picked channel that was archived or left stays visible to untick and delete its data', (tester) async {
    final r = _Rig(builtInId: '111.222')..answer();
    final c = await r.pump(tester);
    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await r.tap(tester, find.byKey(const Key('connectSlack')));
    await r.tap(tester, find.byKey(const Key('slack-DAMIT')));
    await r.tap(tester, find.byKey(const Key('slack-C1')));
    await r.tap(tester, find.byKey(const Key('slackCheckNow')));
    expect(c.read(newTermsProvider), hasLength(1));

    // User leaves or archives channel C1 and DM DAMIT disappears from users.conversations.
    r.slack.channels.remove('C1');
    c.invalidate(slackChoicesProvider);
    await tester.pumpAndSettle();

    expect(find.text('WHAT TO READ (2)'), findsOneWidget);
    expect(find.byKey(const Key('slack-C1')), findsOneWidget);
    expect(find.text('No longer in Slack'), findsOneWidget);
    expectNoFakeWord(tester);

    // Unticking the archived channel deletes it and lowers the count.
    await r.tap(tester, find.byKey(const Key('slack-C1')));
    expect(find.text('WHAT TO READ (1)'), findsOneWidget);
    expect(find.byKey(const Key('slack-C1')), findsNothing);
    expect(ChatStore(r.db).sources().map((s) => s.externalId), ['DAMIT']);
  });

  testWidgets('direct messages missing from users.list fall back to users.info and still respect Private', (tester) async {
    final r = _Rig(builtInId: '111.222');
    r.slack
      ..addUser('UEXTRA', 'Neha Gupta', phone: '+91 98222 00000')
      ..addDm('DEXTRA', 'UEXTRA')
      ..addUser('UPRIV', 'Secret Colleague', phone: '+91 98333 00000')
      ..addDm('DPRIV', 'UPRIV');
    final api = _TruncatedUsersSlackApi(r.slack.api, omitFromList: {'UEXTRA', 'UPRIV'});
    final c = await r.pump(tester, apiOverride: api);
    final gate = await c.read(privateGateProvider.future);
    gate.addNumbers(['+919833300000']);

    c.read(routerProvider).push(Routes.slack);
    await tester.pumpAndSettle();
    await r.tap(tester, find.byKey(const Key('connectSlack')));

    expect(find.text('Amit Shah'), findsOneWidget);
    expect(find.text('Neha Gupta'), findsOneWidget, reason: 'fetched via users.info when omitted from users.list');
    expect(find.text('Secret Colleague'), findsNothing, reason: 'Private user still hidden after users.info lookup');
  });
}
