import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/promises/promise_tile.dart' show PromiseTile;
import 'package:callsathi/router/router.dart';
import 'package:callsathi/features/memory/ask_source_quote.dart' show AskSourceRow;
import 'package:callsathi/ui/common.dart' show PrimaryAction, SectionCard;
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi/ui/trust.dart' show TrustPanel;
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show scamAfterCallWarning;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// First a timed-out run (source cards and Retry), then a cited answer.
class _RetryBackend implements AskBackend {
  _RetryBackend({this.people = false});
  final bool people;
  int runs = 0;

  /// A cited moment. Saved Ask turns keep a citation only while its Passage
  /// still covers the moment and holds the quote, so tests point this at a
  /// real Sample Passage with [_sampleHit].
  Citation hit = const Citation(callId: 1, personName: 'Ramesh', callStartedAtMs: 0, tStartMs: 4000, quote: 'Friday tak');

  @override
  bool get isSample => false;

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) async* {
    runs++;
    if (people) {
      // The fast path with no network: keyword cards only.
      yield AskPeopleEvent(const [], passages: [hit], offline: true);
    } else if (runs == 1) {
      yield AskAnswerEvent(AskAnswer(
        text: 'That took too long. These calls matched your words.',
        citations: [hit],
        canRetry: true,
        asSources: true,
      ));
    } else {
      yield const AskAnswerEvent(AskAnswer(text: 'Ramesh delivers the tiles by Friday.'));
    }
  }

  @override
  Future<List<Citation>> sources(String question, {int? personId}) async => const [];

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async =>
      const ConfirmCheck.ok({});
}

Future<void> _ask(WidgetTester tester, String q) async {
  await openTab(tester, 'Ask');
  await tester.enterText(find.byKey(const Key('askField')), q);
  await tester.pump();
  await tester.tap(find.byKey(const Key('askSend')));
  await tester.pumpAndSettle();
}

/// The Sample Passage where Ramesh says "Friday tak", as a citation.
Citation _sampleHit(ProviderContainer c) {
  final r = c.read(memoryRepoProvider).memory.db.select(
    "SELECT call_id, t_start_ms FROM passage WHERE text_original LIKE '%Friday tak%' ORDER BY call_id, t_start_ms LIMIT 1",
  ).single;
  return Citation(
    callId: r['call_id'] as int,
    personName: 'Ramesh',
    callStartedAtMs: 0,
    tStartMs: r['t_start_ms'] as int,
    quote: 'Friday tak',
  );
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

int _callId(ProviderContainer c, String key) =>
    c.read(memoryRepoProvider).memory.db.select('SELECT id FROM call WHERE source_key = ?', [key]).single['id'] as int;

Future<void> _open(WidgetTester tester, ProviderContainer c, int callId) async {
  c.read(memoryActionsProvider).refresh();
  c.read(routerProvider).push(Routes.call(callId));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a Possible Promise they owe you can be confirmed: it joins the firm ones', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.ramesh));
    final scroll = find.byType(Scrollable).first;
    final possible = find.textContaining('Possible Promises (1)');
    await dragUntilFound(tester, possible, scroll);
    await tester.ensureVisible(possible);
    await tester.pumpAndSettle();
    await tester.tap(possible);
    await tester.pumpAndSettle();

    final cement = find.text('Send the remaining cement');
    expect(cement, findsOneWidget);
    final row = find.ancestor(of: cement, matching: find.byType(PromiseTile));
    await tester.tap(find.descendant(of: row, matching: find.widgetWithText(OutlinedButton, 'Keep')));
    await tester.pumpAndSettle();

    expect(find.text('Kept. It is in Owed to you.'), findsOneWidget);
    expect(find.textContaining('Possible Promises'), findsNothing);
    expect(find.text('Send the remaining cement'), findsOneWidget);
    final confirmed = c.read(memoryRepoProvider).memory.db.select(
      "SELECT user_confirmed FROM promise WHERE what = 'Send the remaining cement'",
    );
    expect(confirmed.single['user_confirmed'], 1);
  });

  testWidgets('every Promise row says who owes, in words, on a call page too', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    await _open(tester, c, _callId(c, SampleKeys.ramesh));
    await dragUntilFound(tester, find.text('Send ₹5,000 advance to Ramesh'), find.byType(Scrollable).first);
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text('Ramesh owes you'), findsOneWidget);
  });

  testWidgets('scam signs found after a call with the speaker off lead its page and mark it in Calls', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = _callId(c, SampleKeys.ramesh);
    db.execute(
      "UPDATE call SET trust_level = 'unchecked', trust_reasons_json = '[]', speaker_on_s = 0, "
      "scam_signals_json = '[{\"category\":\"credential_request\",\"turn_idx\":1}]' WHERE id = ?",
      [id],
    );
    await _open(tester, c, id);

    expect(find.text(scamAfterCallWarning), findsOneWidget);
    expect(find.text('Scam signs in what was said'), findsOneWidget);
    expect(find.text('Asked for your OTP, PIN or password'), findsOneWidget);
    final turn = db.select('SELECT text_original FROM turn WHERE call_id = ? AND idx = 1', [id]).single;
    expect(find.text('"${turn['text_original']}"'), findsOneWidget);
    expectNoFakeWord(tester);

    // The Calls list counts it with the risky calls and tags it.
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    await openTab(tester, 'Calls');
    await tester.ensureVisible(find.text('Risky'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Risky'));
    await tester.pumpAndSettle();
    expect(find.text('SCAM SIGNS'), findsOneWidget);
  });

  testWidgets('the alert row says what the SMS send returned', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = _callId(c, SampleKeys.scam);
    // A real alert row carries no text, only the send result.
    db.execute("DELETE FROM trust_event WHERE call_id = ? AND kind = 'alert'", [id]);
    db.execute(
      "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) "
      "SELECT id, started_at + 21500, 'alert', 'failed', '{\"claimed\":true}' FROM call WHERE id = ?",
      [id],
    );
    await _open(tester, c, id);
    // The minute by minute record is folded under the verdict.
    await tester.tap(find.text('What happened, minute by minute'));
    await tester.pumpAndSettle();
    final row = find.text("SMS to your Emergency contact didn't send");
    await dragUntilFound(tester, row, find.byType(Scrollable).first);
    expect(row, findsOneWidget);
    expect(find.textContaining('told'), findsNothing);
  });

  testWidgets('Save contact names the Person when the User comes back from Contacts', (tester) async {
    final (_, api) = await pumpApp(tester);
    final c = _container(tester);
    // An Unsaved caller who is not a Likely scam (that one offers no Save contact).
    await _open(tester, c, _callId(c, SampleKeys.inquiry));
    final save = find.text('Save contact');
    await dragUntilFound(tester, save, find.byType(Scrollable).first);
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Vikram designer');
    await tester.pump();
    await tester.tap(find.text('Open Contacts'));
    await tester.pumpAndSettle();
    expect(api.savedContactRequests.single, ('Vikram designer', '+919812345605'));

    // Contacts covers the app, then the User comes back.
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pumpAndSettle();
    // The name leads the page: back to the top to read it.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.text('Vikram designer'), findsWidgets);
    final person = c.read(memoryRepoProvider).memory.db.select(
      "SELECT p.name_source, p.contact_lookup_key FROM person p JOIN person_phone pp ON pp.person_id = p.id "
      "WHERE pp.e164 = '+919812345605'",
    ).single;
    expect(person['name_source'], 'saved');
    expect(person['contact_lookup_key'], isNotNull);
  });

  testWidgets('a timed-out answer shows its source calls with their words, and Retry runs it again', (tester) async {
    final backend = _RetryBackend();
    await pumpApp(tester, overrides: [askBackendProvider.overrideWithValue(backend)]);
    backend.hit = _sampleHit(_container(tester));
    await _ask(tester, 'Ramesh kab deliver karega?');
    // The card shows the English first; "Show original" gives the exact words.
    final original = find.text('Show original');
    expect(original, findsOneWidget);
    await tester.ensureVisible(original);
    await tester.tap(original);
    await tester.pumpAndSettle();
    expect(find.text('"Friday tak"'), findsOneWidget);
    final retry = find.widgetWithText(OutlinedButton, 'Retry');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(backend.runs, 2);
    expect(find.text('Ramesh delivers the tiles by Friday.', findRichText: true), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Retry'), findsNothing);
  });

  testWidgets('keyword cards without the network say "Offline results"', (tester) async {
    final backend = _RetryBackend(people: true);
    await pumpApp(tester, overrides: [askBackendProvider.overrideWithValue(backend)]);
    backend.hit = _sampleHit(_container(tester));
    await _ask(tester, 'Ramesh');
    expect(find.text('OFFLINE RESULTS'), findsOneWidget);
  });

  testWidgets('"Which one do you mean?" lists the calls as options, and a tap picks one', (tester) async {
    await pumpApp(tester, overrides: [
      askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
    ]);
    await _ask(tester, 'What did the courier say?');
    expect(find.text('Tap the one you mean.'), findsOneWidget);
    final play = find.byTooltip('Open the call');
    expect(play, findsNWidgets(2));
    final options = find.ancestor(of: play, matching: find.byType(SectionCard));
    await tester.ensureVisible(options.last);
    await tester.tap(options.last, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.textContaining('The one with Raju on'), findsOneWidget);
    expect(find.textContaining('Raju said:', findRichText: true), findsOneWidget);
    // The picked call is cited as a source row; the options stay on the old turn only.
    expect(find.byType(AskSourceRow), findsOneWidget);
    expect(play, findsNWidgets(2));
  });

  testWidgets('an option still answers after Memory was read again, under a new name too', (tester) async {
    await pumpApp(tester, overrides: [
      askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
    ]);
    await _ask(tester, 'What did the courier say?');
    final c = _container(tester);
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    Future<void> pick(int i) async {
      final options = find.ancestor(of: find.byTooltip('Open the call'), matching: find.byType(SectionCard));
      await tester.ensureVisible(options.at(i));
      await tester.pumpAndSettle();
      await tester.tap(options.at(i), warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    await pick(1);
    expect(find.textContaining('Raju said:', findRichText: true), findsOneWidget);
    final raju = c.read(peopleProvider).firstWhere((p) => p.displayName == 'Raju');
    await c.read(memoryActionsProvider).runAsync((r) async => r.editPerson(raju.id, name: 'Suresh'));
    await tester.pumpAndSettle();
    await pick(0);
    expect(find.textContaining('Suresh said:', findRichText: true), findsOneWidget);
    expect(find.textContaining("I couldn't find that"), findsNothing);
  });

  test('an answer that asks back lists two or more different cited moments as options', () {
    const a = Citation(callId: 1, personName: 'Raju', callStartedAtMs: 0, tStartMs: 1000, quote: 'parcel');
    const b = Citation(callId: 2, personName: 'Raju', callStartedAtMs: 0, tStartMs: 0, quote: 'kal aaunga');
    expect(optionsOf('Raju called twice. Which one do you mean?', [a, b, a]), [a, b]);
    expect(optionsOf('Raju called twice.', [a, b]), isEmpty);
    expect(optionsOf('Which one?', [a, a]), isEmpty);
  });

  group('overlay', () {
    testWidgets('Live check offers Try again after Inconclusive and Failed, not while it runs', (tester) async {
      var retried = 0;
      Future<void> show(LivenessStatus status) => tester.pumpWidget(themed(LivenessPanel(
            liveness: LivenessView(
              digits: const [4, 7, 2, 9],
              colourWord: 'neela',
              expiresAtMs: DateTime(2026, 12, 15, 14, 31).millisecondsSinceEpoch,
              status: status,
            ),
            onRetry: () => retried++,
            now: () => DateTime(2026, 12, 15, 14, 30, 40),
          )));
      await show(LivenessStatus.pending);
      expect(find.text('Try again'), findsNothing);
      await show(LivenessStatus.inconclusive);
      await tester.tap(find.text('Try again'));
      expect(retried, 1);
      await show(LivenessStatus.failed);
      expect(find.text('Try again'), findsOneWidget);
      await show(LivenessStatus.passed);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('a saved chip shows as saved and is sent once', (tester) async {
      await usePhone(tester);
      final sent = <String>[];
      const chip = DetailChip(kind: EntityKind.amount, rawText: '₹12,000');
      await tester.pumpWidget(themed(OverlayCard(
        view: const LiveCallView(trust: TrustState(level: TrustLevel.looksReal, chips: [chip]), speakerOn: true),
        onChip: (c) => sent.add(c.rawText),
        haptics: false,
      )));
      await tester.ensureVisible(find.byTooltip('Save ₹12,000'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save ₹12,000'));
      await tester.pump();
      expect(find.byTooltip('Saved to Notes'), findsOneWidget);
      await tester.tap(find.text('₹12,000'));
      await tester.pump();
      expect(sent, ['₹12,000']);
    });

    testWidgets('a replay shows its chips, with nothing to save', (tester) async {
      await usePhone(tester);
      final sent = <String>[];
      const chip = DetailChip(kind: EntityKind.amount, rawText: '₹12,000');
      await tester.pumpWidget(themed(OverlayCard(
        view: const LiveCallView(trust: TrustState(level: TrustLevel.looksReal, chips: [chip]), speakerOn: true, replay: true),
        onChip: (c) => sent.add(c.rawText),
        haptics: false,
      )));
      await tester.ensureVisible(find.text('₹12,000'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Save ₹12,000'), findsNothing);
      await tester.tap(find.text('₹12,000'));
      await tester.pump();
      expect(find.byTooltip('Saved to Notes'), findsNothing);
      expect(sent, isEmpty);
    });

    testWidgets('"Check what they\'re saying" only for a Saved contact whose voice raised doubt, before streaming',
        (tester) async {
      await usePhone(tester);
      var taps = 0;
      const doubt = TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReason(code: 'saved_contact_voice', text: 'This may not be Mummy\'s real voice.')],
      );
      Future<void> show(LiveCallView view) => tester.pumpWidget(themed(OverlayCard(
            view: view,
            onCheckWhatTheySay: () => taps++,
            haptics: false,
          )));
      final button = find.text("Check what they're saying");

      await show(const LiveCallView(trust: doubt, otherPartyName: 'Mummy', speakerOn: true));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      expect(taps, 1);
      // Already streaming, an Unsaved person, or no doubt about the voice: no button.
      await show(const LiveCallView(trust: doubt, otherPartyName: 'Mummy', speakerOn: true, streaming: true));
      expect(button, findsNothing);
      await show(const LiveCallView(trust: doubt, speakerOn: true));
      expect(button, findsNothing);
      await show(const LiveCallView(
        trust: TrustState(level: TrustLevel.looksReal),
        otherPartyName: 'Mummy',
        speakerOn: true,
      ));
      expect(button, findsNothing);
    });

    testWidgets('a warning with the speaker off still asks to turn it on', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(OverlayCard(
        view: const LiveCallView(
          trust: TrustState(
            level: TrustLevel.beCareful,
            reasons: [
              TrustReason(code: 'urgency', text: 'Rushed you'),
              TrustReason(code: 'speaker_off', text: 'Speaker is off'),
            ],
            banner: TrustBanner.callBack,
          ),
        ),
        onLiveCheck: () {},
        haptics: false,
      )));
      expect(find.text(TrustBanner.callBack.text), findsOneWidget);
      expect(find.text(TrustBanner.turnOnSpeaker.text), findsOneWidget);
      // The Live check cannot hear them yet: no button to tap mid call, and
      // the panel's "Turn on the speaker" line says why, once.
      expect(find.widgetWithText(PrimaryAction, 'Live check'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Live check'), findsNothing);
      expect(find.byKey(const Key('liveCheckWaits')), findsNothing);
    });

    testWidgets('with call audio off it says so and points to Settings, never "Turn on the speaker"', (tester) async {
      await usePhone(tester);
      const quiet = TrustState(
        level: TrustLevel.notChecked,
        reasons: [TrustReason(code: 'audio_off', text: 'Call audio is off')],
      );
      await tester.pumpWidget(themed(OverlayCard(
        view: const LiveCallView(trust: quiet, speakerOn: true),
        onLiveCheck: () {},
        haptics: false,
      )));
      expect(find.text('Not checked: call audio is off'), findsOneWidget);
      expect(find.text('To check voices, turn on "Use call audio" in CallSathi Settings.'), findsOneWidget);
      expect(find.text(TrustBanner.turnOnSpeaker.text), findsNothing);
      // Even with the speaker on there is nothing to hear: no Live check on
      // this call at all, and the Settings line above says what to change.
      expect(find.widgetWithText(PrimaryAction, 'Live check'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Live check'), findsNothing);
      expect(find.text('VOICE METER'), findsNothing);

      await tester.pumpWidget(themed(const Center(child: OverlayPill(view: LiveCallView(trust: quiet), haptics: false))));
      expect(find.text('Call audio is off'), findsOneWidget);

      await tester.pumpWidget(themed(const TrustPanel(TrustState(
        level: TrustLevel.notChecked,
        reasons: [TrustReason(code: 'mic_unavailable', text: 'The microphone could not start')],
      ))));
      expect(find.text('Not checked: mic did not start'), findsOneWidget);
      expect(find.textContaining('Another app may be using the microphone'), findsOneWidget);
    });
  });
}
