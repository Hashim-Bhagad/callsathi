// After-call and Memory: "Try again" on a failed call, Promises that need a
// check, editing an Ask message draft, sharing a Proof clip, voice scores.
import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/core_services.dart' show recordingPickHooks;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/promises/promise_tile.dart' show PromiseTile;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/memory.dart' show LiveLine, SkipPickResult, writeLiveTranscript;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The sample backend, recording the User's edit passed to confirm.
class _EditRecordingBackend extends SampleAskBackend {
  _EditRecordingBackend(super.repo) : super(stepDelay: Duration.zero);
  final edits = <String?>[];

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async {
    edits.add(editedBody);
    return ConfirmCheck.ok({'body': editedBody ?? draft.body});
  }
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

int _callId(ProviderContainer c, String key) =>
    c.read(memoryRepoProvider).memory.db.select('SELECT id FROM call WHERE source_key = ?', [key]).single['id'] as int;

Future<void> _openCall(WidgetTester tester, ProviderContainer c, int id) async {
  c.read(memoryActionsProvider).refresh();
  c.read(routerProvider).push(Routes.call(id));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a failed call offers Try again, and says so only when there is something to try again from', (
    tester,
  ) async {
    final tried = <int>[];
    await pumpApp(
      tester,
      overrides: [
        recordingPickHooksProvider.overrideWithValue(
          RecordingPickHooks(
            tryAgain: (id) async {
              tried.add(id);
              return true;
            },
          ),
        ),
      ],
    );
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final withWords = _callId(c, SampleKeys.ramesh);
    db.execute("UPDATE call SET ingest_state = 'failed' WHERE id = ?", [withWords]);
    await _openCall(tester, c, withWords);

    expect(find.text("Processing didn't finish. Tap Try again to start it over."), findsOneWidget);
    expect(find.textContaining('on its own'), findsNothing);
    await tester.tap(find.byKey(const Key('tryAgain')));
    await tester.pumpAndSettle();
    expect(tried, [withWords]);
    expect(find.text('Trying again now.'), findsOneWidget);
    expectNoFakeWord(tester);

    // No words saved and no audio: no button, and the card says why.
    final empty = _callId(c, SampleKeys.rameshPending);
    db.execute("UPDATE call SET ingest_state = 'failed', audio_path = NULL WHERE id = ?", [empty]);
    await _openCall(tester, c, empty);
    expect(find.byKey(const Key('tryAgain')), findsNothing);
    expect(find.text("Processing didn't finish, and there is no audio left to try again."), findsOneWidget);
  });

  testWidgets('with call audio off, a failed or retrying call offers no Try again, and the hook refuses one', (tester) async {
    final tried = <int>[];
    await pumpApp(
      tester,
      overrides: [
        recordingPickHooksProvider.overrideWithValue(
          RecordingPickHooks(
            tryAgain: (id) async {
              tried.add(id);
              return true;
            },
          ),
        ),
      ],
    );
    final c = _container(tester);
    expect(c.read(profileProvider).recordingOptIn, isFalse);
    final memory = c.read(memoryRepoProvider).memory;
    // The User's own call (not a Sample), with words saved.
    final failed = _callId(c, SampleKeys.ramesh);
    memory.db.execute("UPDATE call SET ingest_state = 'failed', is_sample = 0 WHERE id = ?", [failed]);
    await _openCall(tester, c, failed);
    expect(find.byKey(const Key('tryAgain')), findsNothing);
    expect(find.text("Processing didn't finish. Call audio is off in Settings, so it is not tried again."), findsOneWidget);
    expectNoFakeWord(tester);

    final waiting = _callId(c, SampleKeys.rameshPending);
    final now = DateTime.now().millisecondsSinceEpoch;
    memory.db.execute("UPDATE call SET ingest_state = 'digesting', is_sample = 0 WHERE id = ?", [waiting]);
    memory.db.execute(
      "INSERT INTO job(kind, call_id, state, attempts, next_run_at, payload_json, created_at, last_error) "
      "VALUES ('digest', ?, 'queued', 1, ?, '{}', ?, 'ApiTimeout')",
      [waiting, now + 60000, now],
    );
    await _openCall(tester, c, waiting);
    expect(find.byKey(const Key('tryNow')), findsNothing);
    expect(tried, isEmpty);

    // The real hook checks the setting at the moment of the tap, before it
    // touches the queue.
    final hooks = c.read(Provider((ref) => recordingPickHooks(ref)));
    expect(await hooks.tryAgain!(failed), isFalse);
  });

  testWidgets('a call whose summary is retrying says so, offers Try again now, and shows its live text', (tester) async {
    final tried = <int>[];
    await pumpApp(
      tester,
      overrides: [
        recordingPickHooksProvider.overrideWithValue(
          RecordingPickHooks(
            tryAgain: (id) async {
              tried.add(id);
              return true;
            },
          ),
        ),
      ],
    );
    final c = _container(tester);
    final memory = c.read(memoryRepoProvider).memory;
    final id = _callId(c, SampleKeys.rameshPending);
    final now = DateTime.now().millisecondsSinceEpoch;
    memory.db.execute("UPDATE call SET ingest_state = 'digesting' WHERE id = ?", [id]);
    memory.db.execute(
      "INSERT INTO job(kind, call_id, state, attempts, next_run_at, payload_json, created_at, last_error) "
      "VALUES ('digest', ?, 'queued', 1, ?, '{}', ?, 'ApiTimeout')",
      [id, now + 60000, now],
    );
    writeLiveTranscript(memory, id, const [
      LiveLine(startMs: 2000, endMs: 5000, text: 'Ramesh bol raha hoon'),
      LiveLine(startMs: 65000, endMs: 68000, text: 'kal tak bhej dunga'),
    ]);
    await _openCall(tester, c, id);

    expect(find.text('Trying again'), findsOneWidget);
    expect(find.textContaining('tries again on its own'), findsOneWidget);
    expect(find.byKey(const Key('liveText')), findsOneWidget);
    expect(find.text('Live text. A cleaner version is on its way.'), findsOneWidget);
    expect(find.text('kal tak bhej dunga'), findsOneWidget);
    expect(find.text('01:05'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.ensureVisible(find.byKey(const Key('tryNow')));
    await tester.tap(find.byKey(const Key('tryNow')));
    await tester.pumpAndSettle();
    expect(tried, [id]);

    // Once the batch transcript is in, the live text goes.
    memory.db.execute(
      "INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, 0, '0', 'user', 0, 3000, 'Namaste')",
      [id],
    );
    memory.db.execute("UPDATE job SET state = 'done' WHERE call_id = ?", [id]);
    await _openCall(tester, c, id);
    expect(find.byKey(const Key('liveText')), findsNothing);
    expect(find.text('Trying again'), findsNothing);
    expect(find.text('Summarizing'), findsOneWidget);
  });

  testWidgets('a call waiting for a pick offers No recording, which skips the pick through the core', (tester) async {
    final skipped = <int>[];
    await pumpApp(
      tester,
      overrides: [
        recordingPickHooksProvider.overrideWithValue(
          RecordingPickHooks(
            onSkip: (id) async {
              skipped.add(id);
              return SkipPickResult.detailsOnly;
            },
          ),
        ),
      ],
    );
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = _callId(c, SampleKeys.ramesh);
    db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [id]);
    await _openCall(tester, c, id);

    expect(find.text('Pick the recording'), findsWidgets);
    expect(find.textContaining("isn't sure which recording"), findsOneWidget);
    await tester.tap(find.byKey(const Key('skipPick')));
    await tester.pumpAndSettle();
    expect(skipped, [id]);
    expect(find.text('No recording attached. The call details are kept.'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('without a skip hook there is no No recording button', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final id = _callId(c, SampleKeys.ramesh);
    c.read(memoryRepoProvider).memory.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [
      id,
    ]);
    await _openCall(tester, c, id);
    expect(find.text('Pick the recording'), findsWidgets);
    expect(find.byKey(const Key('skipPick')), findsNothing);
  });

  testWidgets('"Needs reprocessing" says what is kept and when the summary comes', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final id = _callId(c, SampleKeys.ramesh);
    c.read(memoryRepoProvider).memory.db.execute("UPDATE call SET ingest_state = 'needs_reprocessing' WHERE id = ?", [
      id,
    ]);
    await _openCall(tester, c, id);
    expect(
      find.text('The words are saved and searchable. The summary is made again when CallSathi gets a newer model.'),
      findsOneWidget,
    );
  });

  testWidgets('a Promise from a call with unsure speakers is tagged "Check who owes" and can be confirmed', (
    tester,
  ) async {
    await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final call = _callId(c, SampleKeys.ramesh);
    final promise =
        db.select(
              "SELECT id FROM promise WHERE call_id = ? AND owed_by = 'other' AND confidence >= 0.6 ORDER BY id LIMIT 1",
              [call],
            ).single['id']
            as int;
    db.execute('UPDATE promise SET needs_review = 1 WHERE id = ?', [promise]);
    await _openCall(tester, c, call);

    final tile = find.byWidgetPredicate((w) => w is PromiseTile && w.promise.id == promise);
    await dragUntilFound(tester, tile, find.byType(Scrollable).first);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(find.descendant(of: tile, matching: find.text('CHECK WHO OWES')), findsOneWidget);
    // The other firm Promises carry no such tag.
    expect(find.text('CHECK WHO OWES'), findsOneWidget);
    await tester.tap(find.descendant(of: tile, matching: find.widgetWithText(OutlinedButton, 'Keep')));
    await tester.pumpAndSettle();
    expect(db.select('SELECT needs_review, user_confirmed FROM promise WHERE id = ?', [promise]).single, {
      'needs_review': 0,
      'user_confirmed': 1,
    });
    expect(find.text('CHECK WHO OWES'), findsNothing);
    expectNoFakeWord(tester);
  });

  testWidgets('an Ask message draft can be edited before Confirm, and the edit is what opens', (tester) async {
    late _EditRecordingBackend backend;
    final (_, api) = await pumpApp(
      tester,
      overrides: [
        askBackendProvider.overrideWith((ref) => backend = _EditRecordingBackend(ref.watch(memoryRepoProvider))),
      ],
    );
    await openTab(tester, 'Ask');
    await tester.enterText(find.byKey(const Key('askField')), 'Send Ramesh a message about the tile quote');
    await tester.pump();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pumpAndSettle();

    const original = 'As discussed: 20 boxes by Friday, ₹12,000 total.';
    const edited = 'As discussed: 20 boxes by Friday, ₹12,000 total. Advance today.';
    expect(find.text(original), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('draftEdit')));
    await tester.tap(find.byKey(const Key('draftEdit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('draftBodyField')), edited);
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text(edited), findsOneWidget);
    expect(find.text(original), findsNothing);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Confirm'));
    await tester.pumpAndSettle();
    // The confirm step shows the edited words again.
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.text(edited)), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Open WhatsApp'));
    await tester.pumpAndSettle();
    expect(backend.edits, [edited]);
    expect(api.messages.single.text, edited);
    expect(find.text('Opened. Finish it there.'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('sharing a Proof clip records when it was shared', (tester) async {
    final (_, api) = await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final callId = _callId(c, SampleKeys.raju);
    db.execute(
      "INSERT INTO proof_clip(call_id, t_start_ms, t_end_ms, quote_original, file_path, pinned, created_at) "
      "VALUES (?, 1000, 4000, 'Parcel aaya hai', '/sample/proof/clip.m4a', 1, 1)",
      [callId],
    );
    final clipId = db.lastInsertRowId;
    await _openCall(tester, c, callId);

    final share = find.byKey(ValueKey('clipShare-$clipId'));
    await dragUntilFound(tester, share, find.byType(Scrollable).first);
    await tester.ensureVisible(share);
    await tester.pumpAndSettle();
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(api.sharedFiles, ['/sample/proof/clip.m4a']);
    expect(api.shares.single.proofClip, isTrue);
    expect(api.shares.single.text, startsWith('"Parcel aaya hai" (Probably: Raju · '));
    expect(api.shares.single.text, endsWith(' · 00:01)'));
    expect(db.select('SELECT shared_at FROM proof_clip WHERE id = ?', [clipId]).single['shared_at'], isNotNull);
  });

  testWidgets('voice scores of the sample read like real calls: state word in value, p in detail_json', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final repo = c.read(memoryRepoProvider);
    final db = repo.memory.db;
    final rows = db.select(
      "SELECT value, detail_json FROM trust_event WHERE kind = 'voice' AND detail_json LIKE '%\"p\"%'",
    );
    expect(rows, isNotEmpty);
    expect(rows.every((r) => double.tryParse(r['value'] as String) == null), isTrue, reason: 'value is the state word');
    expect(rows.map((r) => r['value']).toSet(), everyElement(isIn(['unknown', 'human', 'unsure', 'ai'])));
    expect(repo.voiceScores(), hasLength(rows.length));

    final id = _callId(c, SampleKeys.ramesh);
    await _openCall(tester, c, id);
    final windows = repo.callDetail(id)!.events.where((e) => e.voiceScore != null).length;
    final line = find.textContaining('Voice checked in $windows parts of the call');
    // A safe call keeps the full trust check folded; open it first.
    final fold = find.byKey(const Key('trustFold'));
    await dragUntilFound(tester, fold, find.byType(Scrollable).first);
    await tester.ensureVisible(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, line, find.byType(Scrollable).first);
    expect(line, findsOneWidget);
    expect(find.textContaining('Highest AI-voice reading 0.12 out of 1.'), findsOneWidget);
  });

  testWidgets('multi-line recap shows lines, edits up to 8 lines, copies and opens WhatsApp with line breaks, fits 2x text', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final (_, api) = await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = _callId(c, SampleKeys.ramesh);
    const recap = 'As discussed:\n'
        'Item: floor tiles\n'
        'Rate: ₹68 per sq ft\n'
        'Quantity: 500 sq ft\n'
        'Delivery: Dec 20\n'
        'Payment: ₹10,000 advance by Dec 18';
    db.execute('UPDATE call SET recap_draft = ? WHERE id = ?', [recap, id]);
    await _openCall(tester, c, id);

    final scroll = find.byType(Scrollable).first;
    await dragUntilFound(tester, find.text('Send on WhatsApp'), scroll);
    await dragUntilFound(tester, find.text('WhatsApp recap'), scroll, dy: 200);
    await tester.pumpAndSettle();

    // Each line renders as its own Text line, and the single-line caption remains.
    for (final line in recap.split('\n')) {
      expect(find.text(line), findsOneWidget);
    }

    // Copy keeps line breaks.
    await tester.ensureVisible(find.byTooltip('Copy recap'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Copy recap'));
    await tester.pumpAndSettle();
    expect(copied, recap);

    // Edit dialog grows to 8 lines, scrolls, and keeps line breaks on save.
    await tester.tap(find.byTooltip('Edit recap'));
    await tester.pumpAndSettle();
    final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(dialog.scrollable, isTrue);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.maxLines, 8);
    expect(field.decoration?.helperMaxLines, greaterThanOrEqualTo(2));
    const edited = '$recap\nLoading included';
    await tester.enterText(find.byType(TextField), edited);
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('Loading included'), findsOneWidget);

    // Send on WhatsApp keeps line breaks.
    final send = find.text('Send on WhatsApp');
    await dragUntilFound(tester, send, scroll);
    await tester.ensureVisible(send);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(api.messages.single.channel, 'whatsapp');
    expect(api.messages.single.text, edited);
    expectNoFakeWord(tester);

    // 2x text size: both the 7-line card and its open edit dialog lay out cleanly.
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final errors = <String>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
    try {
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byTooltip('Edit recap'), scroll, dy: 250);
      await tester.ensureVisible(find.byTooltip('Edit recap'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit recap'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
    } finally {
      FlutterError.onError = previous;
    }
    expect(errors, isEmpty, reason: errors.join('\n'));
  });

  testWidgets('with call audio off, a queued_offline call explains call audio is off instead of blaming the network', (tester) async {
    await pumpApp(tester, overrides: [cloudKeysProvider.overrideWithValue(true)]);
    final c = _container(tester);
    expect(c.read(profileProvider).recordingOptIn, isFalse);
    final memory = c.read(memoryRepoProvider).memory;
    final id = _callId(c, SampleKeys.rameshPending);
    memory.db.execute("UPDATE call SET ingest_state = 'queued_offline', is_sample = 0 WHERE id = ?", [id]);
    await _openCall(tester, c, id);
    expect(find.text('Call audio is off in Settings, so this waits until you turn it on.'), findsOneWidget);
    expect(find.text('It is turned into text when you are back online.'), findsNothing);
    expectNoFakeWord(tester);

    // The same while the step it waits on is still named.
    memory.db.execute("UPDATE call SET ingest_state = 'transcribing' WHERE id = ?", [id]);
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(find.text('Call audio is off in Settings, so this waits until you turn it on.'), findsOneWidget);

    // Nearest cases that must not change: with call audio on.
    await c.read(profileProvider.notifier).setRecordingOptIn(true);
    await tester.pumpAndSettle();
    expect(find.text('The summary and Promises show up here when it is done.'), findsOneWidget);
    memory.db.execute("UPDATE call SET ingest_state = 'queued_offline' WHERE id = ?", [id]);
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(find.text('It is turned into text when you are back online.'), findsOneWidget);
  });

  testWidgets('a call that says only its details are kept shows no live text left from before', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final repo = c.read(memoryRepoProvider);
    final id = _callId(c, SampleKeys.rameshPending);
    writeLiveTranscript(repo.memory, id, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello there')]);
    expect(repo.callDetail(id)!.liveLines, isNotEmpty);
    repo.memory.db.execute("UPDATE call SET ingest_state = 'metadata_only' WHERE id = ?", [id]);
    expect(repo.callDetail(id)!.liveLines, isEmpty);
  });
}
