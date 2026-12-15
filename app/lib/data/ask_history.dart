/// Ask history in Memory (core `AskHistory`, table `ask_turn`): the
/// providers the Ask screen, its History view and Settings read, and the
/// stored form of answers that did not come from the core agent.
///
/// History lives in the store the screens show: the encrypted Memory file,
/// or, while the app shows the Sample, the in-memory Sample store (so Sample
/// questions never reach the file).
library;

import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:callsathi_core/memory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ask_backend.dart';
import 'providers.dart';

final askHistoryProvider = Provider<AskHistory>((ref) => AskHistory(ref.watch(memoryRepoProvider).memory));

/// Bumped after every save or delete, so the History list and the Settings
/// count read again. (Memory's own revision would rebuild the Ask backend.)
class AskHistoryRevision extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final askHistoryRevisionProvider = NotifierProvider<AskHistoryRevision, int>(AskHistoryRevision.new);

/// How many Ask questions are saved.
final askHistoryCountProvider = Provider<int>((ref) {
  ref.watch(askHistoryRevisionProvider);
  try {
    return ref.watch(askHistoryProvider).count();
  } on Object {
    return 0;
  }
});

/// Past conversations, newest first.
final askConversationsProvider = Provider<List<AskConversationSummary>>((ref) {
  ref.watch(askHistoryRevisionProvider);
  try {
    return ref.watch(askHistoryProvider).conversations();
  } on Object {
    return const [];
  }
});

/// The stored form of [a] when the backend gave none (the sample's canned
/// answers): each cited moment is matched to the Passage that holds it, and
/// the markers follow the text.
AskTurnAnswer askTurnAnswerFromCitations(AskAnswer a, MemoryDatabase db) {
  final cites = a.options.isNotEmpty ? a.options : a.citations;
  final hits = _passages(cites, db);
  final status = a.notFound
      ? AskTurnStatus.noAnswer
      : a.offline || a.asSources
          ? AskTurnStatus.sources
          : AskTurnStatus.answered;
  final markers = status == AskTurnStatus.answered
      ? [for (final h in hits) '[[p:${h.id}]]', for (final n in a.notes) '[[n:${n.noteSectionId}]]'].join()
      : '';
  return AskTurnAnswer(
    status: status,
    errorCode: status == AskTurnStatus.sources ? (a.offline ? AskErrorCode.offline : AskErrorCode.timeout) : null,
    offline: a.offline,
    canRetry: a.canRetry,
    answerText: markers.isEmpty ? a.text : '${a.text} $markers',
    passageIds: [for (final h in hits) h.id],
    noteSectionIds: status == AskTurnStatus.answered ? [for (final n in a.notes) n.noteSectionId] : const [],
    fingerprints: {
      for (final h in hits) 'p:${h.id}': AskHistory.fingerprint(h.text),
      if (status == AskTurnStatus.answered)
        for (final n in a.notes) 'n:${n.noteSectionId}': AskHistory.fingerprint(n.label),
    },
    citeMs: {for (final h in hits) 'p:${h.id}': h.ms},
    unverified: a.unverified,
  );
}

/// The stored form of fast-path cards without a backend record.
AskTurnAnswer askTurnAnswerFromPeople(AskPeopleEvent e, MemoryDatabase db) {
  final hits = _passages(e.passages, db);
  return AskTurnAnswer(
    status: AskTurnStatus.people,
    offline: e.offline,
    peopleIds: [for (final p in e.people) p.id],
    passageIds: [for (final h in hits) h.id],
    fingerprints: {for (final h in hits) 'p:${h.id}': AskHistory.fingerprint(h.text)},
    citeMs: {for (final h in hits) 'p:${h.id}': h.ms},
  );
}

/// The Passage holding each cited moment, once each.
List<({int id, String text, int ms})> _passages(List<Citation> cites, MemoryDatabase db) {
  final out = <({int id, String text, int ms})>[];
  final seen = <int>{};
  for (final c in cites) {
    final rows = db.db.select(
      'SELECT id, text_original FROM passage WHERE call_id = ? AND t_start_ms <= ? ORDER BY t_start_ms DESC, idx DESC LIMIT 1',
      [c.callId, c.tStartMs],
    );
    if (rows.isEmpty) continue;
    final id = rows.first['id'] as int;
    if (seen.add(id)) out.add((id: id, text: rows.first['text_original'] as String, ms: c.tStartMs));
  }
  return out;
}
