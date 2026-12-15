import 'dart:async';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/ask_history.dart';
import 'package:callsathi/data/core_ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_history_screen.dart';
import 'package:callsathi_core/ask.dart' as core show AskAnswer, AskOutcome, AskService, CitationChip, CitationKind, CitationPart, TextPart;
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The sample backend, plus a record of the session it was asked to resume.
class _ResumeBackend implements AskBackend, ResumableAskBackend {
  _ResumeBackend(this.inner);
  final SampleAskBackend inner;
  List<AskTurnRecord>? resumed;

  @override
  bool get isSample => inner.isSample;
  @override
  void newConversation() => inner.newConversation();
  @override
  Stream<AskEvent> ask(String question, {int? personId}) => inner.ask(question, personId: personId);
  @override
  Future<List<Citation>> sources(String question, {int? personId}) => inner.sources(question, personId: personId);
  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) => inner.confirm(draft);
  @override
  void resumeConversation(List<AskTurnRecord> turns) => resumed = turns;
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

Future<void> _openMemory(WidgetTester tester) async {
  await tester.tap(find.text('Memory'));
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester, String q) async {
  await tester.enterText(find.byKey(const Key('askField')), q);
  await tester.pump();
  await tester.tap(find.byKey(const Key('askSend')));
  await tester.pumpAndSettle();
}

void main() {
  final instant = [
    askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
  ];

  testWidgets('a finished question is saved and listed in History; it opens read-only and can be deleted', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final history = c.read(askHistoryProvider);
    expect(history.count(), 1);
    final saved = history.conversation(c.read(askControllerProvider.notifier).conversationId).single;
    expect(saved.question, 'What did the tile guy quote?');
    expect(saved.isSample, isTrue);
    expect(saved.answer.status, AskTurnStatus.answered);
    expect(saved.answer.passageIds, hasLength(2));
    expect(saved.answer.steps.map((s) => s.label), contains('Answer with 2 citations'));

    await tester.tap(find.byKey(const Key('askHistory')));
    await tester.pumpAndSettle();
    expect(find.byType(AskHistoryScreen), findsOneWidget);
    expect(find.text('What did the tile guy quote?'), findsOneWidget);
    expect(find.textContaining('1 question'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.text('What did the tile guy quote?'));
    await tester.pumpAndSettle();
    expect(find.byType(AskConversationScreen), findsOneWidget);
    expect(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes'), findsOneWidget);
    expect(find.textContaining('Ramesh ·'), findsWidgets);
    expect(find.text('Retry'), findsNothing);

    await tester.tap(find.byKey(const Key('deleteAskConversation')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this conversation?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirmDeleteAskConversation')));
    await tester.pumpAndSettle();
    expect(history.count(), 0);
    expect(find.byType(AskHistoryScreen), findsOneWidget);
    expect(find.textContaining('No saved questions yet'), findsOneWidget);
    // It was the session on screen: Ask starts fresh.
    expect(c.read(askControllerProvider), isEmpty);
  });

  testWidgets('New conversation starts a new id; History lists both, newest first', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final first = c.read(askControllerProvider.notifier).conversationId;
    await tester.tap(find.byKey(const Key('askNewConversation')));
    await tester.pumpAndSettle();
    expect(c.read(askControllerProvider.notifier).conversationId, isNot(first));
    await _ask(tester, 'When does Mehta ji pay?');
    final list = c.read(askHistoryProvider).conversations();
    expect(list.map((x) => x.firstQuestion), ['When does Mehta ji pay?', 'What did the tile guy quote?']);
  });

  testWidgets('Ask opens on the latest session when it is recent, and the backend resumes it', (tester) async {
    late _ResumeBackend backend;
    await pumpApp(tester, overrides: [
      askBackendProvider.overrideWith((ref) {
        return backend = _ResumeBackend(SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero));
      }),
    ]);
    final c = _container(tester);
    final history = c.read(askHistoryProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    history.add(AskTurnRecord(
      conversationId: 'old',
      question: 'An old question',
      createdAt: now - const Duration(hours: 3).inMilliseconds,
      answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
    ));
    history.add(AskTurnRecord(
      conversationId: 'recent',
      question: 'A recent question',
      createdAt: now - 60000,
      byVoice: true,
      answer: const AskTurnAnswer(
        status: AskTurnStatus.noAnswer,
        answerText: "I couldn't find that in your calls.",
        steps: [AskStepRecord(kind: 'toolCall', label: 'Searching calls', elapsedMs: 40)],
      ),
    ));
    await _openMemory(tester);
    expect(find.text('A recent question'), findsOneWidget);
    expect(find.text('An old question'), findsNothing);
    expect(find.textContaining("I couldn't find that in your calls"), findsOneWidget);
    expect(find.text('1 STEP · 0.0 s'), findsOneWidget);
    expect(c.read(askControllerProvider.notifier).conversationId, 'recent');
    expect(backend.resumed?.map((t) => t.question), ['A recent question']);

    // A follow-up is saved into the same conversation.
    await _ask(tester, 'What did the tile guy quote?');
    expect(history.conversation('recent').map((t) => t.question), ['A recent question', 'What did the tile guy quote?']);
  });

  testWidgets('Settings shows the count; Clear asks first, then empties History and the Ask screen', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    await _ask(tester, 'When does Mehta ji pay?');
    final c = _container(tester);

    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('askHistoryCount'));
    await dragUntilFound(tester, tile, find.byType(Scrollable).first);
    await tester.ensureVisible(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    expect(find.text('2 Ask questions saved'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    expect(find.text('Clear Ask history?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.read(askHistoryProvider).count(), 2);

    await tester.tap(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirmClearAskHistory')));
    await tester.pumpAndSettle();
    expect(c.read(askHistoryProvider).count(), 0);
    expect(find.text('0 Ask questions saved'), findsOneWidget);
    expect(find.text('Ask history cleared'), findsOneWidget);
    expect(c.read(askControllerProvider), isEmpty);
  });

  testWidgets('deleting a Person removes the saved turns that cite them, and the screen drops them', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    await _ask(tester, 'When does Mehta ji pay?');
    final c = _container(tester);
    expect(c.read(askHistoryProvider).count(), 2);
    final ramesh = c.read(peopleProvider).firstWhere((p) => p.title.startsWith('Ramesh'));
    await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(ramesh.id));
    await tester.pumpAndSettle();
    final left = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId);
    expect(left.map((t) => t.question), ['When does Mehta ji pay?']);
    expect(find.text('What did the tile guy quote?'), findsNothing);
    expect(find.textContaining('Ramesh quoted'), findsNothing);
    expect(find.text('When does Mehta ji pay?'), findsOneWidget);
  });

  testWidgets('a reprocessed call never shows stale evidence: the answer is checked again', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final saved = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId).single;
    final db = c.read(askHistoryProvider).m;
    for (final id in saved.answer.passageIds) {
      db.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal baat karte hain.', id]);
    }
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(find.textContaining('Ramesh quoted'), findsNothing);
    expect(find.text(ResolvedAskTurn.goneText), findsOneWidget);
    expect(find.textContaining('Kal baat karte hain'), findsNothing, reason: 'changed rows are not shown as its source');
  });

  test('the core backend stores the guarded text with its markers and a hashed fingerprint', () {
    final repo = MemoryRepo(MemoryDatabase.inMemory());
    addTearDown(repo.memory.close);
    final backend = CoreAskBackend(repo, Completer<core.AskService>().future);
    const chip = core.CitationChip(
      kind: core.CitationKind.passage,
      id: 7,
      label: 'Raju · 3 Dec · 02:14',
      callId: 1,
      tStartMs: 134000,
      quoteOriginal: 'Parcel kal aayega.',
    );
    final mapped = backend.mapAnswer(const core.AskAnswer(
      outcome: core.AskOutcome.answered,
      text: 'The parcel comes tomorrow.',
      parts: [core.TextPart('The parcel comes tomorrow '), core.CitationPart(chip), core.TextPart('.')],
      citations: [chip],
    ));
    final r = mapped.record!;
    expect(r.status, AskTurnStatus.answered);
    expect(r.answerText, 'The parcel comes tomorrow [[p:7]].');
    expect(r.passageIds, [7]);
    expect(r.fingerprints, {'p:7': AskHistory.fingerprint('Parcel kal aayega.')});
    expect(r.citeMs, {'p:7': 134000});
  });
}
