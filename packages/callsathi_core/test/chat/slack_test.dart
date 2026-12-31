import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/memory/people.dart' show PersonRefresher;
import 'package:callsathi_core/src/testing/fake_slack.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart';

const lakh = 100000 * 100;

const _nothing = ChatResult(message: {'role': 'assistant', 'content': '{"facts": []}'}, toolCalls: [], content: '{"facts": []}');

class Rig {
  Rig() {
    slack.addUser('UAMIT', 'Amit Shah', phone: '+91 98000 00000');
    slack.addDm('DAMIT', 'UAMIT');
    slack.addChannel('C1', 'website');
  }
  final mem = Mem();
  final slack = FakeSlack();
  final llm = FakeLlmClient();
  final clock = FakeClock(istMs(2026, 12, 17, 12));
  final tokens = FakeSlackTokenStore();
  List<SavedContactInfo> contacts = [];
  MemoryDatabase get m => mem.m;
  late final gate = PrivateGate.withKey(m, Uint8List(32));
  late final store = ChatStore(m, gate: gate, clock: clock);
  late final session = SlackSession(api: slack.api, store: tokens, memory: m, clock: clock, wait: Duration.zero);
  late final sync = SlackSync(
    store: store,
    session: session,
    extractor: ChatExtractor(llm),
    contacts: () async => contacts,
    clock: clock,
  );

  Future<void> connect() async {
    final req = SlackSignInRequest(clientId: '1.2');
    final done = await slack.api.finishSignIn(req, req.codeFrom(slack.approve(req.authorizeUrl)), nowMs: clock.nowMs());
    tokens.tokens = done.tokens;
    store.connect(
      SlackAccount(teamId: done.teamId, teamName: done.teamName, userId: done.userId, url: await session.run(slack.api.workspaceUrl)),
    );
  }

  void pick(String id, SlackChannelType type, {String? other}) =>
      store.addSource(SlackChannel(id: id, name: id, type: type, otherUserId: other), name: id);
  void pickDm() => pick('DAMIT', SlackChannelType.dm, other: 'UAMIT');

  /// Amit, who agreed on the 15th to pay 4.5 lakh by the 17th.
  ({int person, int promise}) amit({String? name = 'Amit Shah', int? amount = 45 * lakh ~/ 10, bool phone = true}) {
    final p = mem.person(name: name);
    if (phone) m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', ?)", [p]);
    final c = mem.call(p, istMs(2026, 12, 15, 18));
    m.db.execute("INSERT INTO turn(call_id, idx, t_start_ms, t_end_ms, text_original) VALUES (?, 3, 42000, 45000, 'saadhe chaar lakh de dunga kal tak')", [c]);
    final pr = mem.promise(c, p, owedBy: 'other', what: 'Pay 4.5 lakh for the website', amountPaise: amount, dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 17)));
    m.db.execute('UPDATE promise SET turn_idx = 3 WHERE id = ?', [pr]);
    PersonRefresher(m, clock).refresh(p);
    return (person: p, promise: pr);
  }

  Map<String, dynamic> fact(
    int m, {
    String kind = 'change',
    String owedBy = 'other',
    String quote = '',
    String? amount,
    int? paise,
    String? due,
    String? date,
    int? about,
    double confidence = 0.9,
    String with_ = 'P1',
  }) => {
    'm': m, 'kind': kind, 'owed_by': owedBy, 'with': with_, 'what': 'Pay for the website', 'quote': quote, //
    'amount_text': amount, 'amount_paise': paise, 'due_phrase': due, 'due_date': date, //
    'confidence': confidence, 'about': about, 'about_confidence': about == null ? 0 : 0.95,
  };
  void answer(List<Map<String, dynamic>> facts) => llm.enqueueJson({'facts': facts});
  Map<String, dynamic> asked([int i = -1]) =>
      jsonDecode(llm.requests[i < 0 ? llm.requests.length + i : i].messages.last['content'] as String) as Map<String, dynamic>;
  int count(String t) => m.db.select('SELECT count(*) AS n FROM $t').first['n'] as int;
  Map<String, Object?> promise(int id) => m.db.select('SELECT * FROM promise WHERE id = ?', [id]).first;
}

void main() {
  late Rig r;
  setUp(() => r = Rig());

  group('sign-in', () {
    test('PKCE: user scopes only, the secret half stays here', () {
      final q = SlackSignInRequest(clientId: '1.2').authorizeUrl.queryParameters;
      expect(q['code_challenge_method'], 'S256');
      expect(q['redirect_uri'], 'callsathislack://oauth');
      expect(q['scope'], '');
      expect(q['user_scope'], isNot(contains('write')));
      expect(q.containsKey('code_verifier'), isFalse);
      expect(SlackSignInRequest(clientId: '1').verifier.length, greaterThanOrEqualTo(43));
    });

    test('a "no", and a reply to some other request, are refused', () {
      final req = SlackSignInRequest(clientId: '1.2');
      expect(() => req.codeFrom(r.slack.approve(req.authorizeUrl, deny: true)), throwsA(isA<SlackError>()));
      final other = SlackSignInRequest(clientId: '1.2');
      expect(() => other.codeFrom(r.slack.approve(req.authorizeUrl)), throwsA(isA<SlackError>()));
    });

    test('connects, and the tokens are never in Memory or in text', () async {
      await r.connect();
      expect(r.store.account!.teamName, 'Demo');
      expect(r.store.account!.url, 'https://demo.slack.com/');
      expect('${r.tokens.tokens}', isNot(contains('xox')));
      for (final row in r.m.db.select('SELECT value FROM meta')) {
        expect('${row['value']}', isNot(contains('xox')));
      }
    });

    test('a token near its end is renewed once, even by two engines at once', () async {
      await r.connect();
      r.clock.advance(const Duration(hours: 11, minutes: 58));
      final second = SlackSession(api: r.slack.api, store: r.tokens, memory: r.m, clock: r.clock, wait: Duration.zero);
      await Future.wait([r.session.run(r.slack.api.channels), second.run(r.slack.api.channels)]);
      expect(r.slack.calls.where((c) => c.args['grant_type'] == 'refresh_token'), hasLength(1));
    });

    test('an expired answer renews and tries again; a revoked one does not', () async {
      await r.connect();
      r.slack.expired = true;
      expect(await r.session.run(r.slack.api.channels), hasLength(2));
      r.slack.revoked = true;
      expect(() => r.session.run(r.slack.api.channels), throwsA(predicate((e) => e is SlackError && e.signedOut)));
    });

    test('signing out forgets the tokens even offline', () async {
      await r.connect();
      r.slack.offline = true;
      expect(await r.session.signOut(), isFalse);
      expect(r.tokens.tokens, isNull);
    });
  });

  group('amounts and dates are read by code', () {
    int? amount(String message, String? said, num? model) => chatAmountPaise(message: message, said: said, modelPaise: model);
    test('how people type them', () {
      expect(amount('final is 5.2L ok?', '5.2L', 52 * lakh ~/ 10), 52 * lakh ~/ 10);
      expect(amount('final is 5.2 lk ok?', '5.2 lk', 52 * lakh ~/ 10), 52 * lakh ~/ 10);
      expect(amount('₹5,20,000 by Friday', '₹5,20,000', 520000), 52 * lakh ~/ 10, reason: 'a model that answered in rupees');
      expect(amount('45k tomorrow', '45k', 4500000), 4500000);
    });
    test('the number is found where it stands alone, not only the first time', () {
      expect(amount('invoice 15000, pay 5000 now', '5000', 500000), 500000);
      expect(amount('Bill 1,500 hai, 500 abhi', '500', 50000), 50000);
      expect(amount('Rs.5000 by Friday', '5000', 500000), 500000, reason: 'a dot after letters is no decimal point');
      expect(amount('Total rs.45,000', '45,000', 4500000), 4500000);
      expect(amount('It costs \$500. Pay 500 USD', '500', 50000), isNull);
      expect(amount('only .5 lakh', '5 lakh', 5 * lakh), isNull);
      expect(amount('₹.5 lakh', '5 lakh', 5 * lakh), isNull);
      expect(amount('1.5000', '5000', 500000), isNull);
    });
    test('anything not certain is dropped', () {
      expect(amount('final is 5.2L', '5.4L', 54 * lakh ~/ 10), isNull, reason: 'not in the message');
      expect(amount('final is 5.2L', '5.2L', 52000000000), isNull, reason: 'the AI read another number');
      expect(amount('send \$500 now', '500', 50000), isNull, reason: 'dollars');
      expect(amount('it is 500 USD', '500', 50000), isNull);
      expect(amount('total 15,000', '5,000', 500000), isNull, reason: 'cut out of a longer number');
      expect(amount('total 5,000', '5', 500), isNull);
      expect(amount('total 5,000', null, 500000), isNull);
    });
    test('terms differ only where both sides say something', () {
      final noon = istMs(2026, 12, 17, 12), end = endOfIstDayMs(DateTime.utc(2026, 12, 17));
      expect(compareTerms(callAmountPaise: 5, chatAmountPaise: null, callDueAt: noon, chatDueAt: end).any, isFalse);
      expect(compareTerms(callAmountPaise: 5, chatAmountPaise: 6).amount, isTrue);
      expect(compareTerms(callDueAt: noon, chatDueAt: istMs(2026, 12, 18)).due, isTrue);
    });
  });

  group('a message about a call Promise', () {
    late ({int person, int promise}) amit;
    setUp(() async {
      amit = r.amit();
      await r.connect();
      r.pickDm();
    });

    Future<SlackSyncResult> change([String text = 'Final is 5.2L, will pay tomorrow']) {
      r.slack.post('DAMIT', 'UAMIT', text, istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, quote: text, amount: '5.2L', paise: 52 * lakh ~/ 10, due: 'tomorrow', date: '2026-12-18', about: amit.promise)]);
      return r.sync.run();
    }

    String terms() {
      final p = r.promise(amit.promise);
      return '${formatRupees(p['amount_paise']! as int)} by ${formatDay(p['due_at']! as int)}';
    }

    test('moves their own date at once; the amount waits as New terms with both quotes', () async {
      final res = await change();
      expect((res.status, res.messages, res.facts, res.newTerms), (SlackCheck.done, 1, 1, 1));
      expect(terms(), '₹4,50,000 by 18 Dec');
      final x = r.store.newTerms().single;
      expect((x.amountPaise, x.fact.amountPaise), (45 * lakh ~/ 10, 52 * lakh ~/ 10));
      expect((x.difference.amount, x.difference.due), (true, false), reason: 'the date is not a question any more');
      expect(x.amountMovedAt, isNull, reason: 'the amount is still what the call said');
      expect(x.dueMovedAt, istMs(2026, 12, 17, 10), reason: 'the message moved the date');
      expect(x.quote, 'saadhe chaar lakh de dunga kal tak');
      expect(x.fact.quote, 'Final is 5.2L, will pay tomorrow');
      expect(x.fact.permalink, 'https://demo.slack.com/archives/DAMIT/p${msToSlackTs(istMs(2026, 12, 17, 10)).replaceAll('.', '')}');
      expect(x.fact.personName, 'Amit Shah');
      expect(r.store.openPromises(), isEmpty, reason: 'it is about the call Promise, not a second one');
    });

    test('has a history with every version, and an icon for the latest one', () async {
      await change();
      final h = r.store.history(DealRef.call(amit.promise));
      expect(h.map((v) => (v.app, v.effect, v.waits)), [(null, VersionEffect.first, false), (ChatApp.slack, VersionEffect.changed, true)]);
      expect((h.first.amountPaise, formatDay(h.first.dueAt!), h.first.quote), (45 * lakh ~/ 10, '17 Dec', 'saadhe chaar lakh de dunga kal tak'));
      expect((h.last.amountPaise, formatDay(h.last.dueAt!), h.last.quote), (52 * lakh ~/ 10, '18 Dec', 'Final is 5.2L, will pay tomorrow'));
      final o = r.store.origins()[amit.promise]!;
      expect((o.app, o.changed, o.versions), (ChatApp.slack, true, 2));
    });

    test('is on the caller card, and gone from it after "Keep"', () async {
      await change();
      List<String> card() => briefForNumber(r.m, '9800000000').owedToYou;
      expect(card().first, 'They say on Slack, 17 Dec: ₹5,20,000. It was ₹4,50,000');
      final id = r.store.newTerms().single.factId;
      r.store.keep(id);
      expect(r.store.newTerms(), isEmpty);
      expect(card().join(), isNot(contains('₹5,20,000')));
      expect(terms(), '₹4,50,000 by 18 Dec', reason: 'only the amount was asked about; the date is theirs to move');
      r.store.undo(id);
      expect(r.store.newTerms(), hasLength(1));
      r.store.decline(id);
      expect(terms(), '₹4,50,000 by 17 Dec', reason: 'the whole change is taken back');
    });

    test('accepting changes the Promise, and Undo puts every word back', () async {
      await change();
      final before = r.promise(amit.promise);
      final id = r.store.newTerms().single.factId;
      r.store.accept(id);
      final now = r.promise(amit.promise);
      expect((now['amount_paise'], now['user_confirmed']), (52 * lakh ~/ 10, 1));
      expect(formatDay(now['due_at']! as int), '18 Dec');
      expect(now['what'], 'Pay for the website, ₹5,20,000', reason: '"Pay 4.5 lakh" would be wrong now');
      expect(r.store.origins().keys, [amit.promise]);
      r.store.undo(id);
      expect(r.promise(amit.promise), before);
      expect(r.store.newTerms(), hasLength(1));
    });

    test('the same terms only add a version', () async {
      r.slack.post('DAMIT', 'UAMIT', '4.5L by today, yes', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, amount: '4.5L', paise: 45 * lakh ~/ 10, due: 'today', date: '2026-12-17', about: amit.promise)]);
      expect((await r.sync.run()).newTerms, 0);
      final o = r.store.origins()[amit.promise]!;
      expect((o.app, o.changed, o.versions), (null, false, 2));
    });

    test('the newest message wins, for the details it states', () async {
      await change();
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', 'ok 5L then', r.clock.nowMs() - 1000);
      r.answer([r.fact(1, amount: '5L', paise: 5 * lakh, about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms().map((x) => x.fact.amountPaise), [5 * lakh]);
      expect(terms(), '₹4,50,000 by 18 Dec');
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', '5L on Monday', r.clock.nowMs() - 1000);
      r.answer([r.fact(2, amount: '5L', paise: 5 * lakh, due: 'Monday', date: '2026-12-21', about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms().single.fact.quote, '5L on Monday');
      expect(terms(), '₹4,50,000 by 21 Dec');
    });

    test('the User writing yes to New terms settles them', () async {
      await change();
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UME', 'ok 5.2L done', r.clock.nowMs() - 1000);
      r.answer([r.fact(1, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty);
      expect(terms(), '₹5,20,000 by 18 Dec');
    });

    test('a price only the User wrote is not agreed', () async {
      r.slack.post('DAMIT', 'UME', 'make it 5.2L please', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms().single.fact.byUser, isTrue);
      expect(terms(), '₹4,50,000 by 17 Dec');
    });

    test('a later call changes a Promise made in a chat, money too', () async {
      r.slack.post('DAMIT', 'UAMIT', 'Will pay 5.2L', istMs(2026, 12, 15, 9));
      r.answer([r.fact(0, kind: 'promise', quote: 'Will pay 5.2L', amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      r.llm.responder = (q) {
        final asked = jsonDecode(q.messages.last['content'] as String) as Map;
        final chat = (asked['earlier_promises'] as List).single as Map;
        expect(chat['id'], isNegative, reason: 'a chat Promise');
        return ChatResult(message: const {}, toolCalls: const [], content: jsonEncode({'links': [{'fact': 0, 'about': chat['id'], 'about_confidence': 0.9}]}));
      };
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty);
      expect(r.store.openPromises(), isEmpty, reason: 'one Promise, not two');
      expect(terms(), '₹4,50,000 by 17 Dec');
      final h = r.store.history(DealRef.call(amit.promise));
      expect(h.map((v) => (v.app, v.effect, v.amountPaise)), [
        (ChatApp.slack, VersionEffect.first, 52 * lakh ~/ 10),
        (null, VersionEffect.changed, 45 * lakh ~/ 10),
      ]);
      await r.sync.run();
      expect(r.llm.requests, hasLength(2), reason: 'compared once');
    });

    test('a later call that agrees the New terms settles them', () async {
      await change();
      final call = r.mem.call(amit.person, istMs(2026, 12, 17, 11));
      final again = r.mem.promise(call, amit.person, owedBy: 'other', what: 'Pay for the website', amountPaise: 52 * lakh ~/ 10);
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': amit.promise, 'about_confidence': 0.9}]});
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty);
      expect((r.promise(amit.promise)['status'], r.promise(again)['status']), ('cancelled', 'open'));
      expect(formatDay(r.promise(again)['due_at']! as int), '18 Dec', reason: 'the call named no date, so the agreed one stays');
      expect(r.store.history(DealRef.call(again)).map((v) => v.app), [null, ChatApp.slack, null]);
      // The call is read again and that Promise is not in it: the first one is back.
      r.m.db.execute('DELETE FROM promise WHERE id = ?', [again]);
      expect(r.promise(amit.promise)['status'], 'open');
    });

    test('a later call repeating a Promise moves its calendar link and Task state instead of reporting Not agreed', () async {
      // User owes a dated Promise and adds it to Google Calendar.
      r.m.db.execute("UPDATE promise SET owed_by = 'user' WHERE id = ?", [amit.promise]);
      r.m.db.execute(
        "INSERT INTO task(promise_id, title, due_at, state, target) VALUES (?, 'Pay for the website', ?, 'draft', 'local')",
        [amit.promise, r.promise(amit.promise)['due_at']],
      );
      final cal = InMemoryCalendar(
        calendars: const [
          DeviceCalendarInfo(
            id: 'primary',
            name: 'Primary',
            accountName: 'owner@example.com',
            accountType: DeviceCalendarInfo.googleAccountType,
            isPrimary: true,
            writable: true,
          ),
        ],
      );
      final sync = CalendarSync(r.m, cal, clock: r.clock);
      final added = await sync.addPromise(amit.promise);
      expect(added.status, CalendarAddStatus.added);
      expect(sync.linkFor('promise:${amit.promise}'), isNotNull);

      // A Slack message mentions the Promise, then a later call repeats it with a new date.
      r.slack.post('DAMIT', 'UAMIT', 'send payment on Friday', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, owedBy: 'user', due: 'Friday', date: '2026-12-18', about: amit.promise)]);
      await r.sync.run();

      final laterCall = r.mem.call(amit.person, istMs(2026, 12, 17, 11));
      final movedDue = endOfIstDayMs(DateTime.utc(2026, 12, 20));
      final again = r.mem.promise(laterCall, amit.person, owedBy: 'user', what: 'Pay for the website', dueAt: movedDue);
      r.m.db.execute(
        "INSERT INTO task(promise_id, title, due_at, state, target) VALUES (?, 'Pay for the website', ?, 'draft', 'local')",
        [again, movedDue],
      );
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': amit.promise, 'about_confidence': 0.9}]});
      await r.sync.run();

      expect(sync.linkFor('promise:${amit.promise}'), isNull);
      expect(sync.linkFor('promise:$again')?.eventId, added.eventId);
      final changes = await sync.changes();
      expect(changes, hasLength(1));
      expect(changes.single.kind, CalendarChangeKind.moved);
      expect(changes.single.link.promiseId, again);
      final newTask = r.m.db.select('SELECT state, target, external_ref FROM task WHERE promise_id = ?', [again]).single;
      expect((newTask['state'], newTask['target'], newTask['external_ref']), ('confirmed', 'calendar', added.eventId));

      // The two were matched before links moved: the next look at the calendar moves it.
      r.m.db.execute("UPDATE meta SET key = 'calendar_link:promise:${amit.promise}' WHERE key = 'calendar_link:promise:$again'");
      expect((await sync.changes()).single.link.promiseId, again);

      // One the User says was not agreed still offers Remove.
      r.m.db.execute("UPDATE promise SET status = 'cancelled' WHERE id = ?", [again]);
      final afterCancel = await sync.changes();
      expect(afterCancel.single.kind, CalendarChangeKind.closed);
      expect(afterCancel.single.status, 'cancelled');
    });

    test('a Promise made in a chat is changed by later messages, in one read or two', () async {
      r.m.db.execute('DELETE FROM promise');
      r.slack.post('DAMIT', 'UAMIT', 'I will send the logo tomorrow', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', 'sorry, Saturday', istMs(2026, 12, 17, 10));
      r.answer([
        r.fact(0, kind: 'promise', due: 'tomorrow', date: '2026-12-18'),
        {...r.fact(1, due: 'Saturday', date: '2026-12-19'), 'about_m': 0, 'about_confidence': 0.9},
      ]);
      await r.sync.run();
      var p = r.store.openPromises().single;
      expect(formatDay(p.dueAt!), '19 Dec');
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', 'Monday, and 20k for it', r.clock.nowMs() - 1000);
      r.answer([r.fact(2, amount: '20k', paise: 2000000, due: 'Monday', date: '2026-12-21', about: -p.id)]);
      await r.sync.run();
      p = r.store.openPromises().single;
      expect((formatDay(p.dueAt!), p.amountPaise), ('21 Dec', null));
      expect(r.store.newTerms().single.fact.amountPaise, 2000000);
      expect(r.store.history(DealRef.chat(p.id)).map((v) => formatDay(v.dueAt!)), ['18 Dec', '19 Dec', '21 Dec']);
      r.slack.delete('DAMIT', r.slack.messages['DAMIT']!.last['ts']! as String);
      await r.sync.run();
      expect(formatDay(r.store.openPromises().single.dueAt!), '19 Dec', reason: 'taking the message away takes its change away');
    });

    test('less time for something the User owes waits; more time does not', () async {
      r.m.db.execute("UPDATE promise SET owed_by = 'user'");
      r.slack.post('DAMIT', 'UAMIT', 'need it today itself', istMs(2026, 12, 17, 9));
      r.m.db.execute('UPDATE promise SET due_at = ?', [endOfIstDayMs(DateTime.utc(2026, 12, 19))]);
      r.answer([r.fact(0, owedBy: 'user', due: 'today', date: '2026-12-17', about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms().single.difference.due, isTrue);
      expect(terms(), '₹4,50,000 by 19 Dec');
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', 'ok take till Monday', r.clock.nowMs() - 1000);
      r.answer([r.fact(1, owedBy: 'user', due: 'Monday', date: '2026-12-21', about: amit.promise)]);
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty);
      expect(terms(), '₹4,50,000 by 21 Dec');
    });

    test('New terms track when a message last moved each detail separately', () async {
      r.m.db.execute("UPDATE promise SET owed_by = 'user'");
      r.slack.post('DAMIT', 'UAMIT', 'ok take till Monday', istMs(2026, 12, 17, 9));
      r.answer([r.fact(0, owedBy: 'user', due: 'Monday', date: '2026-12-21', about: amit.promise)]);
      await r.sync.run();
      expect(terms(), '₹4,50,000 by 21 Dec');
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', 'need 5.2L by Saturday', r.clock.nowMs() - 1000);
      r.answer([
        r.fact(
          1,
          owedBy: 'user',
          quote: 'need 5.2L by Saturday',
          amount: '5.2L',
          paise: 52 * lakh ~/ 10,
          due: 'Saturday',
          date: '2026-12-19',
          about: amit.promise,
        ),
      ]);
      await r.sync.run();
      final x = r.store.newTerms().single;
      expect((x.difference.amount, x.difference.due), (true, true));
      expect((formatDay(x.dueAt!), formatDay(x.fact.dueAt!)), ('21 Dec', '19 Dec'));
      expect(x.amountMovedAt, isNull, reason: 'the amount is still from the call');
      expect(x.dueMovedAt, istMs(2026, 12, 17, 9), reason: 'the 21st is from that message, not from the call');
    });

    test('an unsure answer, an invented amount and another side are dropped', () async {
      r.slack.post('DAMIT', 'UAMIT', 'maybe 5.2L, let me think', istMs(2026, 12, 17, 10));
      r.answer([
        r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise, confidence: 0.5),
        r.fact(0, amount: '6L', paise: 6 * lakh, about: amit.promise),
        r.fact(0, kind: 'promise', owedBy: 'user', amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise),
        r.fact(9, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise),
      ]);
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty, reason: 'the User owing is not the Promise of Amit owing');
    });

    test('only new messages are read again, and an edit replaces what it said', () async {
      await change();
      expect((await r.sync.run()).messages, 0);
      expect(r.llm.requests, hasLength(1), reason: 'nothing new costs nothing');
      final ts = r.slack.messages['DAMIT']!.single['ts']! as String;
      r.clock.advance(const Duration(hours: 1));
      r.slack.edit('DAMIT', ts, 'Final is 4.5L', r.clock.nowMs() - 1000);
      r.answer([r.fact(0, amount: '4.5L', paise: 45 * lakh ~/ 10, about: amit.promise)]);
      await r.sync.run();
      expect(r.count('chat_fact'), 1);
      expect(r.store.newTerms(), isEmpty);
    });

    test('a message deleted in Slack is forgotten', () async {
      await change();
      r.slack.delete('DAMIT', r.slack.messages['DAMIT']!.single['ts']! as String);
      await r.sync.run();
      expect(r.count('chat_fact'), 0);
      expect(briefForNumber(r.m, '9800000000').owedToYou.join(), isNot(contains('Slack')));
    });

    test('an edited message keeps what it said after the check stops reading that far back', () async {
      await change();
      final ts = r.slack.messages['DAMIT']!.single['ts']! as String;
      r.clock.advance(const Duration(hours: 24));
      r.slack.edit('DAMIT', ts, 'Final is 5L', r.clock.nowMs() - 1000);
      r.answer([r.fact(0, amount: '5L', paise: 5 * lakh, about: amit.promise)]);
      await r.sync.run();
      // The message is more than 3 days old now, its edit is not.
      r.clock.advance(const Duration(hours: 60));
      await r.sync.run();
      expect(r.store.newTerms().single.fact.amountPaise, 5 * lakh);
    });

    test('an edited message deleted in Slack is forgotten', () async {
      await change();
      final ts = r.slack.messages['DAMIT']!.single['ts']! as String;
      r.clock.advance(const Duration(hours: 24));
      r.slack.edit('DAMIT', ts, 'Final is 5L', r.clock.nowMs() - 1000);
      r.answer([r.fact(0, amount: '5L', paise: 5 * lakh, about: amit.promise)]);
      await r.sync.run();
      r.slack.delete('DAMIT', ts);
      await r.sync.run();
      expect(r.count('chat_fact'), 0);
    });

    test('a failed AI request skips nothing', () async {
      r.slack.post('DAMIT', 'UAMIT', 'Final is 5.2L', istMs(2026, 12, 17, 10));
      r.llm.enqueueError(ApiError(412, 'no credit', retryable: false));
      expect((await r.sync.run()).status, SlackCheck.failed);
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      expect((await r.sync.run()).newTerms, 1);
    });

    test('a call that reaches Memory after the message is compared later', () async {
      r.m.db.execute('DELETE FROM promise');
      r.slack.post('DAMIT', 'UAMIT', 'Final is 5.2L', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10)]);
      await r.sync.run();
      final call = r.mem.call(amit.person, istMs(2026, 12, 16, 9));
      final late = r.mem.promise(call, amit.person, owedBy: 'other', what: 'Pay', amountPaise: 4 * lakh);
      // SQLite can give a new row the id of a deleted one.
      r.m.db.execute('UPDATE promise SET id = 50 WHERE id = ?', [late]);
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': 50, 'about_confidence': 0.9}]});
      expect((await r.sync.run()).newTerms, 1);
      await r.sync.run();
      expect(r.llm.requests, hasLength(2), reason: 'compared once');
    });

    test('unticking the channel, and disconnecting, delete everything from it', () async {
      await change();
      r.store.removeSource('DAMIT');
      expect((r.count('chat_source'), r.count('chat_fact'), r.count('fact_match')), (0, 0, 0));
      r.pickDm();
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      await r.sync.run();
      expect(r.count('fact_match'), 1);
      r.store.disconnect();
      for (final t in ['chat_source', 'chat_person', 'chat_fact', 'fact_match']) {
        expect(r.count(t), 0, reason: t);
      }
      expect(r.store.account, isNull);
      expect(briefForNumber(r.m, '9800000000').owedToYou.join(), isNot(contains('Slack')));
      expect(terms(), '₹4,50,000 by 17 Dec', reason: 'what a message changed by itself goes back');
    });
  });

  group('a Promise with messages after it', () {
    late ({int person, int promise}) amit;
    setUp(() async {
      amit = r.amit();
      await r.connect();
      r.pickDm();
    });

    String when(int? dueAt) => dueAt == null ? '' : formatDay(dueAt);
    List<String> open() => [for (final p in r.store.openPromises()) '${p.what} by ${when(p.dueAt)}'];
    Map<String, dynamic> said(int m, String what, String day, {String kind = 'promise', int? aboutM, int? about, String? amount, int? paise}) => {
      ...r.fact(m, kind: kind, due: day, date: '2026-12-$day', about: about, amount: amount, paise: paise), 'what': what, //
      if (aboutM != null) ...{'about_m': aboutM, 'about_confidence': 0.9},
    };

    /// The message says [text] from now on.
    void edit(String ts, String text) {
      r.clock.advance(const Duration(hours: 1));
      r.slack.edit('DAMIT', ts, text, r.clock.nowMs() - 1000);
    }

    /// "I will send the logo on 18", then "sorry, 19".
    Future<String> logo() async {
      final ts = r.slack.post('DAMIT', 'UAMIT', 'I wil send the logo on 18', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', 'sorry, 19', istMs(2026, 12, 17, 10));
      r.answer([said(0, 'Send logo', '18'), said(1, 'Send the logo', '19', kind: 'change', aboutM: 0)]);
      await r.sync.run();
      expect(open(), ['Send logo by 19 Dec']);
      return ts;
    }

    test('a follow-up changes the right one of two made in one message', () async {
      r.slack.post('DAMIT', 'UAMIT', 'logo on 18, invoice on 21', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', 'invoice on 22 now', istMs(2026, 12, 17, 10));
      r.answer([said(0, 'Send logo', '18'), said(0, 'Send invoice', '21'), said(1, 'Send the invoice', '22', kind: 'change', aboutM: 0)]);
      await r.sync.run();
      expect(open(), ['Send logo by 18 Dec', 'Send invoice by 22 Dec']);
    });

    test('a new time for one of two finds it though its words have the old time', () async {
      r.slack.post('DAMIT', 'UAMIT', 'will send 5 photos on 18, invoice on 21', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', '6 photos, on 22', istMs(2026, 12, 17, 10));
      r.answer([said(0, 'Send invoice', '21'), said(0, 'Send 5 photos', '18'), said(1, 'Send 6 photos', '22', kind: 'change', aboutM: 0)]);
      await r.sync.run();
      expect(open(), ['Send invoice by 21 Dec', 'Send 5 photos by 22 Dec']);
    });

    test('a follow-up that could be about either of two stays on its own', () async {
      r.slack.post('DAMIT', 'UAMIT', 'logo on 18, invoice on 21', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', '22 now', istMs(2026, 12, 17, 10));
      r.answer([said(0, 'Send logo', '18'), said(0, 'Send invoice', '21'), said(1, 'Finish work', '22', kind: 'change', aboutM: 0)]);
      await r.sync.run();
      expect(open(), ['Send logo by 18 Dec', 'Send invoice by 21 Dec', 'Finish work by 22 Dec']);
    });

    test('fixing a typo in the first message keeps the later ones on it', () async {
      final ts = await logo();
      edit(ts, 'I will send the logo on 18');
      r.answer([said(0, 'Send the logo', '18')]);
      await r.sync.run();
      expect(open(), ['Send the logo by 19 Dec']);
      final h = r.store.history(DealRef.chat(r.store.openPromises().single.id));
      expect(h.map((v) => (v.quote, when(v.dueAt))), [('I will send the logo on 18', '18 Dec'), ('sorry, 19', '19 Dec')]);
    });

    test('a new date in the edited first message is the latest word', () async {
      final ts = await logo();
      edit(ts, 'I will send the logo on 21');
      r.answer([said(0, 'Send the logo', '21')]);
      await r.sync.run();
      expect(open(), ['Send the logo by 21 Dec']);
    });

    test('an amount the User took on it outlives an edit of its date', () async {
      final ts = await logo();
      final id = r.store.openPromises().single.id;
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', '20k for it', r.clock.nowMs() - 1000);
      r.answer([{...r.fact(2, amount: '20k', paise: 2000000, about: -id), 'what': 'Send the logo'}]);
      await r.sync.run();
      r.store.accept(r.store.newTerms().single.factId);
      edit(ts, 'I will send the logo on 21');
      r.answer([said(0, 'Send the logo', '21')]);
      await r.sync.run();
      expect(r.store.newTerms(), isEmpty);
      expect(r.store.openPromises().single.amountPaise, 2000000);
    });

    test('one the User ticked done stays done when its message is edited', () async {
      final ts = await logo();
      r.store.setStatus(r.store.openPromises().single.id, 'done');
      edit(ts, 'I will send the logo on 18');
      r.answer([said(0, 'Send the logo', '18')]);
      await r.sync.run();
      expect(open(), isEmpty);
      edit(ts, 'I will send the logo on 18, and the invoice on 22');
      r.answer([said(0, 'Send the logo', '18'), said(0, 'Send the invoice', '22')]);
      await r.sync.run();
      expect(open(), ['Send the invoice by 22 Dec'], reason: 'only what is new in the message is open');
    });

    test('a Promise edited out of its message goes, the other one stays', () async {
      final ts = r.slack.post('DAMIT', 'UAMIT', 'logo on 18, invoice on 21', istMs(2026, 12, 17, 9));
      r.answer([said(0, 'Send logo', '18'), said(0, 'Send invoice', '21')]);
      await r.sync.run();
      r.store.setStatus(r.store.openPromises().first.id, 'done');
      edit(ts, 'invoice on 22');
      r.answer([said(0, 'Send invoice', '22')]);
      await r.sync.run();
      expect(open(), ['Send invoice by 22 Dec']);
      expect(r.count('chat_fact'), 1);
    });

    test('New terms the User refused are not asked again when a typo is fixed', () async {
      final ts = r.slack.post('DAMIT', 'UAMIT', 'Finl is 5.2L', istMs(2026, 12, 17, 9));
      Map<String, dynamic> price(String? text, int paise) => r.fact(0, amount: text, paise: paise, about: amit.promise);
      r.answer([price('5.2L', 52 * lakh ~/ 10)]);
      await r.sync.run();
      r.store.keep(r.store.newTerms().single.factId);
      edit(ts, 'Final is 5.2L');
      r.answer([price('5.2L', 52 * lakh ~/ 10)]);
      await r.sync.run();
      expect((r.store.newTerms().length, r.count('chat_fact')), (0, 1));
      edit(ts, 'Final is 5.5L');
      r.answer([price('5.5L', 55 * lakh ~/ 10)]);
      await r.sync.run();
      expect(r.store.newTerms().single.fact.amountPaise, 55 * lakh ~/ 10, reason: 'another price is a new question');
    });

    test('answers to New terms move with it to the call it turns out to be about', () async {
      r.m.db.execute('DELETE FROM promise');
      r.slack.post('DAMIT', 'UAMIT', 'website for 4.5L on 18', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', '5.2L now', istMs(2026, 12, 17, 10));
      r.slack.post('DAMIT', 'UAMIT', 'on 21', istMs(2026, 12, 17, 11));
      r.answer([
        said(0, 'Pay for the website', '18', amount: '4.5L', paise: 45 * lakh ~/ 10),
        {...r.fact(1, amount: '5.2L', paise: 52 * lakh ~/ 10), 'about_m': 0, 'about_confidence': 0.9},
        said(2, 'Pay for the website', '21', kind: 'change', aboutM: 0),
      ]);
      await r.sync.run();
      r.store.accept(r.store.newTerms().single.factId);
      r.store.decline(r.store.history(DealRef.chat(r.store.openPromises().single.id)).last.factId!);
      final call = r.mem.call(amit.person, istMs(2026, 12, 16, 9));
      final late = r.mem.promise(call, amit.person, owedBy: 'other', what: 'Pay for the website', amountPaise: 45 * lakh ~/ 10);
      r.m.db.execute('UPDATE promise SET id = 50 WHERE id = ?', [late]);
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': 50, 'about_confidence': 0.9}]});
      await r.sync.run();
      expect(r.store.openPromises(), isEmpty);
      expect(r.store.newTerms(), isEmpty);
      final p = r.promise(50);
      expect((p['amount_paise'], when(p['due_at'] as int?), p['user_confirmed']), (52 * lakh ~/ 10, '18 Dec', 1));
    });

    test('a message from after a second call counts on top of that call', () async {
      r.slack.post('DAMIT', 'UAMIT', '18 pakka', istMs(2026, 12, 17, 8));
      r.slack.post('DAMIT', 'UAMIT', '21 ho jayega, 5.2L', istMs(2026, 12, 17, 11));
      r.answer([
        said(0, 'Pay for the website', '18', kind: 'change', about: amit.promise),
        said(1, 'Pay for the website', '21', kind: 'change', about: amit.promise, amount: '5.2L', paise: 52 * lakh ~/ 10),
      ]);
      await r.sync.run();
      // The call was at 10, its summary only comes now.
      final call = r.mem.call(amit.person, istMs(2026, 12, 17, 10));
      final again = r.mem.promise(call, amit.person, owedBy: 'other', what: 'Pay for the website', amountPaise: 45 * lakh ~/ 10, dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 19)));
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': amit.promise, 'about_confidence': 0.9}]});
      await r.sync.run();
      expect((r.promise(amit.promise)['status'], when(r.promise(amit.promise)['due_at'] as int?)), ('cancelled', '18 Dec'));
      expect(when(r.promise(again)['due_at'] as int?), '21 Dec');
      final x = r.store.newTerms().single;
      expect((x.deal, x.fact.amountPaise), (DealRef.call(again), 52 * lakh ~/ 10));
    });

    test('another time on the same day is a change; the day said again is not', () async {
      r.slack.post('DAMIT', 'UAMIT', 'I will send the logo tomorrow at 5 pm', istMs(2026, 12, 17, 9));
      r.slack.post('DAMIT', 'UAMIT', '8 pm tomorrow', istMs(2026, 12, 17, 10));
      r.answer([
        {...r.fact(0, kind: 'promise', due: 'tomorrow at 5 pm', date: '2026-12-18')},
        {...r.fact(1, due: '8 pm tomorrow', date: '2026-12-18'), 'about_m': 0, 'about_confidence': 0.9},
      ]);
      await r.sync.run();
      expect(r.store.openPromises().single.dueAt, istMs(2026, 12, 18, 20));
      r.clock.advance(const Duration(hours: 1));
      r.slack.post('DAMIT', 'UAMIT', 'yes tomorrow', r.clock.nowMs() - 1000);
      r.answer([r.fact(2, due: 'tomorrow', date: '2026-12-18', about: -r.store.openPromises().single.id)]);
      await r.sync.run();
      expect(r.store.openPromises().single.dueAt, istMs(2026, 12, 18, 20));
    });

    test('an earlier time on the same day waits when the User owes it', () async {
      r.m.db.execute("UPDATE promise SET owed_by = 'user', due_at = ?, due_phrase = '8 pm'", [istMs(2026, 12, 18, 20)]);
      r.slack.post('DAMIT', 'UAMIT', 'need it by 5 pm tomorrow', istMs(2026, 12, 17, 9));
      r.answer([r.fact(0, owedBy: 'user', due: '5 pm tomorrow', date: '2026-12-18', about: amit.promise)]);
      await r.sync.run();
      expect(r.promise(amit.promise)['due_at'], istMs(2026, 12, 18, 20));
      expect(r.store.newTerms().single.difference.due, isTrue);
      expect(briefForNumber(r.m, '9800000000').youOwe.first, 'They say on Slack, 17 Dec: by 18 Dec, 17:00. It was by 18 Dec, 20:00');
    });

    test('only a message about a call Promise says so', () async {
      r.slack.post('DAMIT', 'UAMIT', 'paying on 18, logo on 19', istMs(2026, 12, 17, 9));
      r.answer([said(0, 'Pay for the website', '18', kind: 'change', about: amit.promise), said(0, 'Send logo', '19')]);
      await r.sync.run();
      expect({for (final f in r.store.forPerson(amit.person)) f.what: f.aboutCall}, {'Pay for the website': true, 'Send logo': false});
    });
  });

  group('who is who', () {
    setUp(() async => r.connect());

    test('a name alone is asked about, then compared', () async {
      final amit = r.amit(name: 'Amit', phone: false);
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'Final is 5.2L', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10)]);
      await r.sync.run();
      expect(r.asked().containsKey('earlier_promises'), isFalse, reason: 'not known to be him yet');
      final q = r.store.questions().single;
      expect((q.person.name, q.candidates.single.name), ('Amit Shah', 'Amit'));
      r.store.answerPerson(q.person.id, amit.person);
      r.llm.enqueueJson({'links': [{'fact': 0, 'about': amit.promise, 'about_confidence': 0.9}]});
      expect((await r.sync.run()).newTerms, 1);
      expect(r.store.questions(), isEmpty);
    });

    test('a "no" is remembered', () async {
      r.amit(name: 'Amit', phone: false);
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'I will send the logo tomorrow', istMs(2026, 12, 17, 10));
      r.answer([r.fact(0, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      await r.sync.run();
      r.store.answerPerson(r.store.questions().single.person.id, null);
      await r.sync.run();
      expect(r.store.questions(), isEmpty);
      expect(r.store.openPromises().single.personName, 'Amit Shah');
    });

    test('names', () {
      expect(namesCouldMatch('Amit', 'amit shah'), isTrue);
      expect(namesCouldMatch('Amit Shah', 'Amit Verma'), isFalse);
      expect(namesCouldMatch('Amit', 'Amita'), isFalse);
    });
  });

  group('Private people', () {
    setUp(() async {
      await r.connect();
      r.slack.addUser('UPRI', 'Priya', phone: '9811111111');
      r.slack.addDm('DPRI', 'UPRI');
      r.pick('DPRI', SlackChannelType.dm, other: 'UPRI');
      r.pick('C1', SlackChannelType.channel);
      r.slack.post('DPRI', 'UPRI', 'secret words 1', istMs(2026, 12, 17, 9));
      r.slack.post('C1', 'UPRI', 'secret words 2', istMs(2026, 12, 17, 9, 1));
      r.slack.post('C1', 'UME', '<@UPRI> secret words 3', istMs(2026, 12, 17, 9, 2));
      final t = r.slack.post('C1', 'UAMIT', 'logo tomorrow', istMs(2026, 12, 17, 9, 3));
      r.slack.post('C1', 'UPRI', 'secret words 4', istMs(2026, 12, 17, 9, 4), thread: t);
      r.slack.post('C1', 'UAMIT', 'for sure', istMs(2026, 12, 17, 9, 5), thread: t);
      r.llm.responder = (_) => _nothing;
    });
    void expectDropped() {
      final sent = r.llm.requests.map((q) => jsonEncode(q.messages)).join();
      expect(sent, contains('logo tomorrow'));
      expect(sent, isNot(contains('secret words')));
      expect(r.m.db.select("SELECT 1 FROM chat_person WHERE external_id = 'UPRI'"), isEmpty);
    }

    test('by phone number: dropped before the AI', () async {
      r.gate.addNumbers(['+919811111111']);
      await r.sync.run();
      expectDropped();
    });

    test('by the name of a Private contact', () async {
      const priya = SavedContactInfo(lookupKey: 'lk-priya', displayName: 'Priya', numbersE164: []);
      r.gate.addContact(priya);
      r.contacts = [priya];
      await r.sync.run();
      expectDropped();
    });

    test('waits, and skips nothing, while Contacts cannot be read', () async {
      const priya = SavedContactInfo(lookupKey: 'lk-priya', displayName: 'Priya', numbersE164: []);
      r.gate.addContact(priya);
      final callsBefore = r.slack.calls.length;
      expect((await r.sync.run()).status, SlackCheck.contactsNeeded);
      expect(r.slack.calls, hasLength(callsBefore));
      expect(r.store.sources().every((s) => s.readTo == null), isTrue);

      r.contacts = [priya];
      expect((await r.sync.run()).status, SlackCheck.done);
      expectDropped();
    });

    test('a Private contact deleted from the phone does not stop Slack', () async {
      r.gate.addContact(const SavedContactInfo(lookupKey: 'lk-gone', displayName: 'Gone', numbersE164: []));
      r.contacts = [const SavedContactInfo(lookupKey: 'lk-amit', displayName: 'Amit Shah', numbersE164: [])];
      r.llm.responder = (_) => _nothing;
      expect((await r.sync.run()).status, SlackCheck.done);
    });

    test('marked Private later: what was kept goes, and it stays so without a phone number', () async {
      await r.sync.run();
      final p = r.mem.person(name: 'Priya');
      r.store.answerPerson(r.store.person('UPRI')!.id, p);
      final life = PersonLifecycle(store: MemoryStore(r.m, gate: r.gate), files: const IoAudioFiles(), vectors: RecordingVectorIndex());
      await life.markPrivate(p);
      r.slack.addUser('UPRI', 'P.');
      r.contacts = [const SavedContactInfo(lookupKey: 'lk:Priya', displayName: 'Priya', numbersE164: [])];
      r.llm.requests.clear();
      r.m.db.execute('UPDATE chat_source SET read_to = NULL');
      await r.sync.run();
      expectDropped();
    });
  });

  group('channels', () {
    setUp(() async {
      await r.connect();
      r.pick('C1', SlackChannelType.channel);
      r.slack.addUser('UBOT', 'Deploy', bot: true);
    });

    test('threads are read with their first message; bots and join notices are not', () async {
      final t = r.slack.post('C1', 'UME', 'Can you do the logo, <@UAMIT>?', istMs(2026, 12, 17, 9));
      r.slack.post('C1', 'UBOT', 'deployed', istMs(2026, 12, 17, 9, 1));
      r.slack.post('C1', 'UAMIT', 'has joined', istMs(2026, 12, 17, 9, 2), subtype: 'channel_join');
      r.answer([]);
      await r.sync.run();
      expect((r.asked()['messages'] as List).map((m) => (m as Map)['text']), ['Can you do the logo, @Amit Shah?']);
      r.clock.advance(const Duration(hours: 1));
      final reply = r.slack.post('C1', 'UAMIT', 'yes, by tomorrow', r.clock.nowMs() - 1000, thread: t);
      r.answer([r.fact(1, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      await r.sync.run();
      final asked = (r.asked()['messages'] as List).cast<Map<String, dynamic>>();
      expect(asked.map((m) => m['new']), [null, true]);
      expect(asked.last['reply_to'], 0);
      final p = r.store.openPromises().single;
      expect((p.what, p.owedBy, p.personName), ('Pay for the website', OwedBy.other, 'Amit Shah'));
      expect(p.permalink, endsWith('p${reply.replaceAll('.', '')}?thread_ts=$t&cid=C1'));
    });

    test('someone Slack will not show does not stop the channel', () async {
      r.slack.post('C1', 'UAMIT', 'ask <@UGONE> about it', istMs(2026, 12, 17, 9));
      r.slack.post('C1', 'UGONE', 'hello from outside', istMs(2026, 12, 17, 9, 1));
      r.slack.post('C1', 'UAMIT', 'logo tomorrow', istMs(2026, 12, 17, 9, 2));
      r.answer([r.fact(1, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      final res = await r.sync.run();
      expect((res.status, res.messages, res.facts), (SlackCheck.done, 2, 1));
      expect(jsonEncode(r.asked()), isNot(contains('hello from outside')));
    });

    test('an edited thread reply is read again, once, and a deleted one is forgotten', () async {
      final t = r.slack.post('C1', 'UME', 'Can you do the logo, <@UAMIT>?', istMs(2026, 12, 17, 9));
      final reply = r.slack.post('C1', 'UAMIT', 'yes, tomorrow', istMs(2026, 12, 17, 10), thread: t);
      r.answer([r.fact(1, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      await r.sync.run();
      expect(formatDay(r.store.openPromises().single.dueAt!), '18 Dec');
      r.clock.advance(const Duration(hours: 1));
      r.slack.edit('C1', reply, 'yes, Saturday', r.clock.nowMs() - 1000);
      r.answer([r.fact(1, kind: 'promise', due: 'Saturday', date: '2026-12-19')]);
      expect((await r.sync.run()).messages, 1);
      expect(formatDay(r.store.openPromises().single.dueAt!), '19 Dec');
      expect((await r.sync.run()).messages, 0);
      expect(r.llm.requests, hasLength(2));
      r.slack.delete('C1', reply);
      await r.sync.run();
      expect(r.store.openPromises(), isEmpty);
    });

    test('a thread with nothing saved is not read again', () async {
      final t = r.slack.post('C1', 'UME', 'lunch, <@UAMIT>?', istMs(2026, 12, 17, 9));
      r.slack.post('C1', 'UAMIT', 'yes sure', istMs(2026, 12, 17, 10), thread: t);
      r.answer([]);
      await r.sync.run();
      final asked = r.slack.calls.where((c) => c.method == 'conversations.replies').length;
      await r.sync.run();
      expect(r.slack.calls.where((c) => c.method == 'conversations.replies'), hasLength(asked));
    });

    test('a promise from one colleague cannot be put on another', () async {
      r.slack.addUser('UBO', 'Bo');
      r.slack.post('C1', 'UAMIT', 'I will send the logo', istMs(2026, 12, 17, 9));
      r.slack.post('C1', 'UBO', 'ok', istMs(2026, 12, 17, 9, 1));
      r.answer([r.fact(0, kind: 'promise', with_: 'P2')]);
      await r.sync.run();
      expect(r.count('chat_fact'), 0);
    });

    test('many messages go in parts, each once', () async {
      for (var i = 0; i < 95; i++) {
        r.slack.post('C1', 'UAMIT', 'line $i', istMs(2026, 12, 16, 9) + i * 60000);
      }
      r.llm.responder = (_) => _nothing;
      expect((await r.sync.run()).messages, 95);
      final fresh = [
        for (var i = 0; i < r.llm.requests.length; i++)
          for (final m in (r.asked(i)['messages'] as List).cast<Map<String, dynamic>>())
            if (m['new'] == true) m['text'],
      ];
      expect(r.llm.requests, hasLength(3));
      expect(fresh, [for (var i = 0; i < 95; i++) 'line $i']);
    });

    test('a thread too long for one check is read to its newest reply, even 6 days old with another thread', () async {
      r.slack.replyPageSize = 8;
      final a = r.slack.post('C1', 'UAMIT', 'the logo', istMs(2026, 12, 11, 9));
      for (var i = 0; i < 450; i++) {
        r.slack.post('C1', 'UAMIT', 'reply $i', istMs(2026, 12, 11, 9, 1) + i * 60000, thread: a);
      }
      final b = r.slack.post('C1', 'UAMIT', 'the bill', istMs(2026, 12, 11, 10));
      r.slack.post('C1', 'UAMIT', 'I will pay 5 lakh', istMs(2026, 12, 12, 10), thread: b);
      r.llm.responder = (_) => _nothing;
      await r.sync.run();
      await r.sync.run();
      final fresh = [
        for (var i = 0; i < r.llm.requests.length; i++)
          for (final m in (r.asked(i)['messages'] as List).cast<Map<String, dynamic>>())
            if (m['new'] == true) m['text'],
      ];
      expect(fresh, [for (var i = 151; i < 450; i++) 'reply $i', 'I will pay 5 lakh']);
    });

    test('WhatsApp facts and promises are hidden with Stand-ins during a Slack check', () async {
      final amit = r.amit();
      r.m.db.execute('DELETE FROM promise');
      r.contacts = [
        const SavedContactInfo(lookupKey: 'lk-amit', displayName: 'Amit Shah', numbersE164: ['+919800000000']),
        const SavedContactInfo(lookupKey: 'lk-suresh', displayName: 'Suresh', numbersE164: ['+919811111111']),
      ];
      final waStore = WhatsAppStore(r.m, gate: r.gate, clock: r.clock)..setOn(true);
      const waText = 'A/c 123456789012 IFSC HDFC0001234 Suresh ke naam, kal tak 40,000 bhej dena';
      waStore.take(
        WhatsAppNotice(title: 'Amit Shah', lines: [WhatsAppLine(text: waText, sentAtMs: istMs(2026, 12, 16, 10))]),
        r.contacts,
      );
      final waSync = WhatsAppSync(
        store: waStore,
        chats: r.store,
        extractor: ChatExtractor(r.llm),
        overviews: OverviewBuilder(r.m, r.llm, clock: r.clock),
        contacts: () async => r.contacts,
        clock: r.clock,
      );
      r.llm
        ..enqueueJson({
          'facts': [
            {
              'm': 0,
              'kind': 'promise',
              'owed_by': 'other',
              'with': 'P1',
              'what': 'Pay [Person 1] [Account 1]',
              'summary': 'They will pay 40,000 to [Person 1].',
              'quote': 'A/c [Account 1] IFSC [ID 1] [Person 1] ke naam, kal tak 40,000 bhej dena',
              'amount_text': '40,000',
              'amount_paise': 40000 * 100,
              'due_phrase': 'kal',
              'due_date': '2026-12-17',
              'confidence': 0.9,
              'about': null,
              'about_m': null,
              'about_confidence': 0,
            },
          ],
        })
        ..enqueueJson({'lines': []});
      await waSync.run();
      final waFactId = r.store.openPromises().single.id;
      r.llm.requests.clear();

      // Call summary lands later (before WhatsApp message) -> factsToLink picks up the WhatsApp fact.
      final earlierCall = r.mem.call(amit.person, istMs(2026, 12, 16, 9));
      r.mem.promise(earlierCall, amit.person, owedBy: 'other', what: 'Pay 40,000', amountPaise: 40000 * 100);

      // A later call Promise -> laterCallPromises includes the WhatsApp Promise.
      final laterCall = r.mem.call(amit.person, istMs(2026, 12, 16, 18));
      r.mem.promise(laterCall, amit.person, owedBy: 'other', what: 'Pay 40,000', amountPaise: 40000 * 100);

      // Slack DM with the same Person -> earlier_promises includes the WhatsApp Promise.
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'make it 50,000', istMs(2026, 12, 17, 10));

      r.llm.responder = (q) {
        final content = q.messages.last['content'] as String;
        if (content.contains('"new_promises"') || !content.contains('"people"')) {
          return const ChatResult(message: {}, toolCalls: [], content: '{"links": []}');
        }
        // The AI copies Stand-ins from earlier_promises into what and summary.
        return ChatResult(
          message: const {},
          toolCalls: const [],
          content: jsonEncode({
            'facts': [
              {
                ...r.fact(0, quote: 'make it 50,000', amount: '50,000', paise: 50000 * 100, about: -waFactId),
                'what': 'Pay [Person 1] [Account 1]',
                'summary': 'They say 50,000 to [Person 1].',
              },
            ],
          }),
        );
      };
      await r.sync.run();

      expect(r.llm.requests, hasLength(3), reason: 'Slack facts, late link, and later-call again');
      final allSent = r.llm.requests.map((q) => jsonEncode(q.messages)).join('\n');
      expect(allSent, isNot(contains('123456789012')));
      expect(allSent, isNot(contains('HDFC0001234')));
      expect(allSent, isNot(contains('Suresh')));
      expect(allSent, contains('[Account 1]'));
      expect(allSent, contains('[ID 1]'));
      expect(allSent, contains('[Person 1]'));
      final slackRow = r.m.db.select("SELECT what, summary FROM chat_fact WHERE extraction_key LIKE 'slack:%'").single;
      expect(slackRow['what'], 'Pay Suresh 123456789012');
      expect(slackRow['summary'], 'They say 50,000 to Suresh.');
    });

    test('a channel that is gone does not stop the others; a pause and no network do, without losing anything', () async {
      r.pick('CGONE', SlackChannelType.channel);
      r.slack.post('C1', 'UAMIT', 'logo tomorrow', istMs(2026, 12, 17, 9));
      r.slack.rateLimits = 1;
      expect((await r.sync.run()).status, SlackCheck.paused);
      r.slack.offline = true;
      expect((await r.sync.run()).status, SlackCheck.failed);
      r.slack.offline = false;
      r.answer([r.fact(0, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      final res = await r.sync.run();
      expect((res.status, res.facts), (SlackCheck.done, 1));
    });

    test('when Slack ends the sign-in, what was found stays', () async {
      r.slack.post('C1', 'UAMIT', 'logo tomorrow', istMs(2026, 12, 17, 9));
      r.answer([r.fact(0, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      await r.sync.run();
      r.slack.revoked = true;
      expect((await r.sync.run()).status, SlackCheck.signedOut);
      expect(r.store.account!.signedOut, isTrue);
      expect(r.store.openPromises(), hasLength(1));
      expect((await r.sync.run()).status, SlackCheck.signedOut);
    });

    test('declining a pre-call chat change resettles the later call Promise that carried it over', () async {
      final amit = r.amit();
      r.m.db.execute('DELETE FROM promise');
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'I will send the logo on Wednesday', istMs(2026, 12, 14, 10));
      r.slack.post('DAMIT', 'UAMIT', 'actually Friday', istMs(2026, 12, 14, 12));
      r.answer([
        {...r.fact(0, kind: 'promise', due: 'Wednesday', date: '2026-12-16'), 'what': 'Send logo'},
        {...r.fact(1, due: 'Friday', date: '2026-12-18'), 'what': 'Send logo', 'about_m': 0, 'about_confidence': 0.9},
      ]);
      await r.sync.run();
      final rootId = r.store.openPromises().single.id;
      final followId = r.store.history(DealRef.chat(rootId)).last.factId!;

      // Later call repeats the Promise with no date: it carries Friday from the chat.
      final c = r.mem.call(amit.person, istMs(2026, 12, 15, 10));
      final callPromise = r.mem.promise(c, amit.person, owedBy: 'other', what: 'Send logo');
      r.llm.enqueueJson({
        'links': [
          {'fact': 0, 'about': -rootId, 'about_confidence': 0.95},
        ],
      });
      await r.sync.run();
      expect(formatDay(r.promise(callPromise)['due_at'] as int), '18 Dec');

      // Taking the pre-call change back settles both the chat root and the call Promise back to Wednesday.
      expect(r.store.decline(followId), isNull);
      expect(formatDay(r.promise(callPromise)['due_at'] as int), '16 Dec');
      r.store.undo(followId);
      expect(formatDay(r.promise(callPromise)['due_at'] as int), '18 Dec');
    });

    test('refused New terms are labelled offered in history and do not mark a repeated call as changed', () async {
      final amit = r.amit();
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'Final is 5.2L', istMs(2026, 12, 16, 10));
      r.answer([r.fact(0, amount: '5.2L', paise: 52 * lakh ~/ 10, about: amit.promise)]);
      await r.sync.run();
      final factId = r.store.newTerms().single.factId;

      // Accept then decline returns previous choice 'use_chat'; plain decline returns null.
      r.store.accept(factId);
      expect(r.store.decline(factId), 'use_chat');
      final hist = r.store.history(DealRef.call(amit.promise));
      expect(hist.last.effect, VersionEffect.offered);
      expect(hist.last.waits, isFalse);

      // A later call repeating the original 4.5L is 'same', not 'changed'.
      final c2 = r.mem.call(amit.person, istMs(2026, 12, 17, 10));
      final p2 = r.mem.promise(c2, amit.person, owedBy: 'other', what: 'Pay for the website', amountPaise: 45 * lakh ~/ 10);
      r.llm.enqueueJson({
        'links': [
          {'fact': 0, 'about': amit.promise, 'about_confidence': 0.95},
        ],
      });
      await r.sync.run();
      final h2 = r.store.history(DealRef.call(p2));
      expect(h2.map((v) => v.effect), [VersionEffect.first, VersionEffect.offered, VersionEffect.same]);
    });

    test('unusable AI answers do not advance Slack read_to or wipe edited Promises, and give up after 3 tries', () async {
      final ts = r.slack.post('C1', 'UAMIT', 'I will send the logo tomorrow', istMs(2026, 12, 17, 9));
      r.llm
        ..enqueueText('not json')
        ..enqueueText('still not json');
      expect((await r.sync.run()).status, SlackCheck.failed);
      expect(r.store.sources().single.readTo, isNull);
      expect(r.store.openPromises(), isEmpty);

      // Next run succeeds and picks up the message that was kept unread.
      r.answer([r.fact(0, kind: 'promise', due: 'tomorrow', date: '2026-12-18')]);
      expect((await r.sync.run()).status, SlackCheck.done);
      expect(r.store.openPromises(), hasLength(1));

      // Edit the message, then fail with unusable JSON 3 times: existing Promise stays and channel advances on try 3.
      r.clock.advance(const Duration(minutes: 5));
      r.slack.edit('C1', ts, 'I will send the logo Saturday', r.clock.nowMs() - 1000);
      for (var i = 0; i < 2; i++) {
        r.llm
          ..enqueueText('bad')
          ..enqueueText('bad');
        expect((await r.sync.run()).status, SlackCheck.failed);
        expect(r.store.openPromises(), hasLength(1));
        // More messages do not start the count again.
        r.clock.advance(const Duration(minutes: 5));
        r.slack.post('C1', 'UAMIT', 'Any news $i', r.clock.nowMs() - 1000);
      }
      r.llm
        ..enqueueText('bad')
        ..enqueueText('bad');
      expect((await r.sync.run()).status, SlackCheck.done);
      expect(r.store.openPromises(), hasLength(1), reason: 'existing Promise survives an unreadable edit');
    });

    test('unusable AI answers in late link and later-call checks retry instead of marking compared', () async {
      final amit = r.amit(phone: true);
      r.m.db.execute('DELETE FROM promise');
      r.pickDm();
      r.slack.post('DAMIT', 'UAMIT', 'Final is 5.2L', istMs(2026, 12, 16, 10));
      r.answer([r.fact(0, kind: 'promise', amount: '5.2L', paise: 52 * lakh ~/ 10)]);
      await r.sync.run();

      // An earlier call Promise arrives later -> factsToLink picks up the fact.
      final c1 = r.mem.call(amit.person, istMs(2026, 12, 15, 10));
      final p1 = r.mem.promise(c1, amit.person, owedBy: 'other', what: 'Pay for the website', amountPaise: 45 * lakh ~/ 10);
      r.llm
        ..enqueueText('bad')
        ..enqueueText('bad');
      expect((await r.sync.run()).status, SlackCheck.failed);
      expect(r.store.factsToLink(), hasLength(1));

      // Next run succeeds and links the fact to p1.
      r.llm.enqueueJson({
        'links': [
          {'fact': 0, 'about': p1, 'about_confidence': 0.95},
        ],
      });
      expect((await r.sync.run()).status, SlackCheck.done);
      expect(r.store.newTerms().single.deal, DealRef.call(p1));
    });

    test('a thread broadcast reply to an older thread is read instead of dropped', () async {
      // First sync advances readTo to 17 Dec 08:00, so the 3-day look-back starts 14 Dec 08:00.
      final oldParent = r.slack.post('C1', 'UAMIT', 'old thread start', istMs(2026, 12, 10, 9));
      r.slack.post('C1', 'UAMIT', 'nothing much', istMs(2026, 12, 17, 8));
      r.answer([]);
      await r.sync.run();
      r.llm.requests.clear();

      // Reply to the week-old thread with "Also send to channel" ticked.
      r.slack.post('C1', 'UAMIT', 'I will deliver on Monday', istMs(2026, 12, 17, 10), thread: oldParent, subtype: 'thread_broadcast');
      r.answer([r.fact(1, kind: 'promise', quote: 'I will deliver on Monday', due: 'Monday', date: '2026-12-21')]);
      final res = await r.sync.run();
      expect((res.status, res.messages, res.facts), (SlackCheck.done, 1, 1));
      expect(r.store.openPromises().single.quote, 'I will deliver on Monday');

      // A broadcast reply whose parent IS in the same page is read once in its thread, not duplicated.
      r.llm.requests.clear();
      final recentParent = r.slack.post('C1', 'UAMIT', 'recent thread start', istMs(2026, 12, 17, 11));
      r.slack.post('C1', 'UAMIT', 'will send invoice Friday', istMs(2026, 12, 17, 11) + 60000, thread: recentParent, subtype: 'thread_broadcast');
      r.answer([]);
      r.answer([]);
      final res2 = await r.sync.run();
      expect(res2.messages, 2, reason: 'parent once in channel, broadcast reply once in thread');

      // A broadcast reply to an old thread started by a Private person is still dropped.
      r.slack.addUser('UPRIV', 'Private Person', phone: '+91 98999 00000');
      r.gate.addNumbers(['+919899900000']);
      final privParent = r.slack.post('C1', 'UPRIV', 'private start', istMs(2026, 12, 10, 10));
      r.slack.post('C1', 'UAMIT', 'replying to private thread', istMs(2026, 12, 17, 11) + 120000, thread: privParent, subtype: 'thread_broadcast');
      r.llm.requests.clear();
      final res3 = await r.sync.run();
      expect(res3.messages, 0);
      expect(r.llm.requests, isEmpty);
    });
  });
}
