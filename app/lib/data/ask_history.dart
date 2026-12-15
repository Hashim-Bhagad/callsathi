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

/// How many Ask questions are saved, in every store Clear erases: the one
/// the screens show, the Memory file, and the Sample store once it is open.
final askHistoryCountProvider = Provider<int>((ref) {
  ref.watch(askHistoryRevisionProvider);
  var n = 0;
  MemoryDatabase? shown;
  try {
    final history = ref.watch(askHistoryProvider);
    shown = history.m;
    n += history.count();
  } on Object {
    // Not open.
  }
  try {
    final file = ref.watch(memoryDatabaseProvider);
    if (!identical(file, shown)) n += AskHistory(file).count();
  } on Object {
    // Memory not open.
  }
  // The Sample store, only when it is already open.
  try {
    if (ref.read(sampleDatabaseProvider.exists)) {
      final sample = ref.read(sampleDatabaseProvider);
      if (!identical(sample, shown)) n += AskHistory(sample).count();
    }
  } on Object {
    // Closed.
  }
  return n;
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
/// the markers follow the text. Read when the answer arrives, so the
/// Persons and Note words it was built from are captured with it. Null when
/// a cited call or Note is no longer in [db] (deleted or marked Private
/// while the answer was on its way): the answer must not be shown.
AskTurnAnswer? askTurnAnswerFromCitations(AskAnswer a, MemoryDatabase db) {
  final cites = a.options.isNotEmpty ? a.options : a.citations;
  final hits = _passages(cites, db);
  if (hits == null) return null;
  final status = a.notFound
      ? AskTurnStatus.noAnswer
      : a.offline || a.asSources
          ? AskTurnStatus.sources
          : AskTurnStatus.answered;
  final notes = status == AskTurnStatus.answered ? [...{for (final n in a.notes) n.noteSectionId}] : const <int>[];
  final noteRows = noteEvidence(db, notes);
  if (noteRows.length != notes.length) return null;
  final markers = status == AskTurnStatus.answered
      ? [for (final h in hits.list) '[[p:${h.id}]]', for (final id in notes) '[[n:$id]]'].join()
      : '';
  return AskTurnAnswer(
    status: status,
    errorCode: status == AskTurnStatus.sources ? (a.offline ? AskErrorCode.offline : AskErrorCode.timeout) : null,
    offline: a.offline,
    canRetry: a.canRetry,
    answerText: markers.isEmpty ? a.text : '${a.text} $markers',
    passageIds: [for (final h in hits.list) h.id],
    noteSectionIds: notes,
    evidencePeople: [
      ...{...hits.people, for (final r in noteRows.values) ...r.people},
    ],
    fingerprints: {
      for (final h in hits.list) 'p:${h.id}': AskHistory.fingerprint(h.text),
      for (final e in noteRows.entries) 'n:${e.key}': AskHistory.fingerprint(e.value.text),
    },
    citeMs: {for (final h in hits.list) 'p:${h.id}': h.ms},
    unverified: a.unverified,
  );
}

/// The stored form of fast-path cards without a backend record. Null when
/// a card's Person or a cited call is no longer in [db].
AskTurnAnswer? askTurnAnswerFromPeople(AskPeopleEvent e, MemoryDatabase db) {
  final hits = _passages(e.passages, db);
  if (hits == null) return null;
  final people = [for (final p in e.people) p.id];
  return AskTurnAnswer(
    status: AskTurnStatus.people,
    offline: e.offline,
    peopleIds: people,
    passageIds: [for (final h in hits.list) h.id],
    evidencePeople: [
      ...{...people, ...hits.people},
    ],
    fingerprints: {for (final h in hits.list) 'p:${h.id}': AskHistory.fingerprint(h.text)},
    citeMs: {for (final h in hits.list) 'p:${h.id}': h.ms},
  );
}

/// The Passage holding each cited moment, once each, and the Persons of the
/// cited calls. Null when a cited call is gone, or the Passage that held the
/// moment is: a Passage must cover the moment and, when the citation has a
/// quote, hold it. A moment before the first Passage opens the first one
/// only when that Passage holds the quote.
({List<({int id, String text, int ms})> list, Set<int> people})? _passages(List<Citation> cites, MemoryDatabase db) {
  final out = <({int id, String text, int ms})>[];
  final people = <int>{};
  final seen = <int>{};
  for (final c in cites) {
    final call = db.db.select('SELECT person_id FROM call WHERE id = ?', [c.callId]).firstOrNull;
    if (call == null) return null;
    people.add(call['person_id'] as int);
    final quote = c.quote.trim();
    // Passages can touch or overlap: the one that covers the moment and
    // still holds the quote on screen.
    Map<String, Object?>? row;
    for (final r in db.db.select(
      'SELECT id, text_original FROM passage WHERE call_id = ? AND t_start_ms <= ? AND t_end_ms >= ? '
      'ORDER BY t_start_ms DESC, idx DESC',
      [c.callId, c.tStartMs, c.tStartMs],
    )) {
      if (quote.isEmpty || (r['text_original'] as String).contains(quote)) {
        row = r;
        break;
      }
    }
    if (row == null) {
      final first = db.db.select(
        'SELECT id, text_original, t_start_ms FROM passage WHERE call_id = ? ORDER BY t_start_ms, idx LIMIT 1',
        [c.callId],
      ).firstOrNull;
      final holds = first != null &&
          c.tStartMs < (first['t_start_ms'] as int) &&
          quote.isNotEmpty &&
          (first['text_original'] as String).contains(quote);
      // The quote on screen came from a Passage that is gone: never shown.
      if (!holds) return null;
      row = first;
    }
    final id = row['id'] as int;
    if (seen.add(id)) out.add((id: id, text: row['text_original'] as String, ms: c.tStartMs));
  }
  return (list: out, people: people);
}
