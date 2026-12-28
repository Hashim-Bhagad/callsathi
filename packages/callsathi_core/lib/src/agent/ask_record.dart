/// Turning Ask answers into stored history rows (`AskHistory`), and stored
/// rows back into an [AskConversation] after a restart.
library;

import '../memory/ask_history.dart';
import '../retrieval/models.dart';
import 'agent.dart';
import 'conversation.dart';
import 'scope.dart';

/// What [a] showed, ready for `AskHistory.add`. Fingerprints are hashed;
/// the words themselves stay in the Passage rows. Steps are added by the
/// caller ([AskTurnAnswer.withSteps]), which sees every visible step.
///
/// [AskTurnAnswer.evidencePeople] is every Person a cited chip or a
/// retrieved Passage belongs to, and every Person any tool returned during
/// the turn ([AskAnswer.evidencePeople]: a contact, a Promise, a call, a
/// Note), taken from the evidence itself (not read again), so an erase that
/// lands before the save is still noticed, even for a Person the answer
/// names without citing.
AskTurnAnswer askTurnAnswerOf(AskAnswer a) {
  final people = [
    ...{
      ...a.evidencePeople,
      for (final c in a.citations) ?c.personId,
      for (final h in a.sources) h.personId,
    },
  ];
  if (a.outcome == AskOutcome.answered) {
    final m = markedAnswer(a);
    return AskTurnAnswer(
      status: AskTurnStatus.answered,
      offline: a.offline,
      canRetry: a.canRetry,
      answerText: m.text,
      passageIds: m.passageIds.toList(),
      noteSectionIds: m.noteSectionIds.toList(),
      evidencePeople: people,
      fingerprints: {for (final e in m.fingerprints.entries) e.key: AskHistory.fingerprint(e.value)},
      citeMs: m.citeMs,
      unverified: a.unverifiedNumbers,
    );
  }
  // The screen shows the top 3 source cards.
  final hits = a.sources.take(3).toList();
  return AskTurnAnswer(
    // A declined question has no answer and no sources: its text says why.
    status: switch (a.outcome) {
      AskOutcome.notFound || AskOutcome.declined => AskTurnStatus.noAnswer,
      _ => AskTurnStatus.sources,
    },
    errorCode: switch (a.outcome) {
      AskOutcome.offline => AskErrorCode.offline,
      AskOutcome.fallback when a.text == AskAnswer.errorText => AskErrorCode.aiFailed,
      AskOutcome.fallback => AskErrorCode.timeout,
      _ => null,
    },
    offline: a.offline,
    canRetry: a.canRetry,
    answerText: a.text,
    passageIds: [for (final h in hits) h.passageId],
    evidencePeople: people,
    fingerprints: _prints(hits),
    citeMs: {for (final h in hits) 'p:${h.passageId}': h.tStartMs},
  );
}

/// The fast path's Person cards and moments, ready for `AskHistory.add`.
/// [alsoFrom] adds Persons the search returned but the screen does not show
/// (a card left out because its Person is already gone), so the check
/// still sees them.
AskTurnAnswer askTurnAnswerOfPeople(List<int> personIds, List<PassageHit> passages,
        {bool offline = false, Iterable<int> alsoFrom = const []}) =>
    AskTurnAnswer(
      status: AskTurnStatus.people,
      offline: offline,
      peopleIds: personIds,
      evidencePeople: [
        ...{...personIds, ...alsoFrom, for (final h in passages) h.personId},
      ],
      passageIds: [for (final h in passages) h.passageId],
      fingerprints: _prints(passages),
      citeMs: {for (final h in passages) 'p:${h.passageId}': h.tStartMs},
    );

Map<String, String> _prints(List<PassageHit> hits) =>
    {for (final h in hits) 'p:${h.passageId}': AskHistory.fingerprint(h.textOriginal)};

/// Rebuilds the session from stored [turns] (oldest first), the way
/// [AskConversation.record] would have kept them: answered and "not found"
/// turns only, and none whose evidence (cited rows, source cards, scope or
/// evidence Persons) is gone, changed or has no stored fingerprint
/// ([AskHistory.check]). Returns [into] (a new conversation when null).
AskConversation restoreAskConversation(AskHistory history, List<AskTurnRecord> turns, {AskConversation? into}) {
  final c = into ?? AskConversation();
  final exchanges = <AskExchange>[];
  for (final t in turns) {
    final a = t.answer;
    if (a.status != AskTurnStatus.answered && a.status != AskTurnStatus.noAnswer) continue;
    // As in [AskConversation.record]: a declined question is nothing to
    // follow up on.
    if (OffScope.values.any((w) => w.line == a.answerText)) continue;
    if (history.check(t) != AskEvidence.live) continue;
    final answered = a.status == AskTurnStatus.answered;
    final p = answered ? a.passageIds.toSet() : <int>{};
    final n = answered ? a.noteSectionIds.toSet() : <int>{};
    final chats = answered ? a.chatKeys.toList() : const <String>[];
    final now = {...history.liveText(passages: p, notes: n), ...history.liveChats(chats)};
    final keys = [for (final id in p) 'p:$id', for (final id in n) 'n:$id', ...chats];
    // A row deleted or changed between the check and this read: leave the
    // turn out.
    if (keys.any((k) => now[k] == null || AskHistory.fingerprint(now[k]!) != a.fingerprints[k])) continue;
    exchanges.add(AskExchange(
      question: t.question,
      answerForModel: a.answerText ?? '',
      passageIds: p,
      noteSectionIds: n,
      atMs: t.createdAt,
      personId: t.personId,
      evidencePeople: a.evidencePeople.toSet(),
      // The live words, so a later prune compares like with like.
      fingerprints: {for (final k in keys) k: now[k]!},
    ));
  }
  c.restore(exchanges);
  return c;
}
