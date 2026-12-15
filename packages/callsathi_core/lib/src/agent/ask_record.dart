/// Turning Ask answers into stored history rows (`AskHistory`), and stored
/// rows back into an [AskConversation] after a restart.
library;

import '../memory/ask_history.dart';
import '../retrieval/models.dart';
import 'agent.dart';
import 'conversation.dart';

/// What [a] showed, ready for `AskHistory.add`. Fingerprints are hashed;
/// the words themselves stay in the Passage rows. Steps are added by the
/// caller ([AskTurnAnswer.withSteps]), which sees every visible step.
AskTurnAnswer askTurnAnswerOf(AskAnswer a) {
  if (a.outcome == AskOutcome.answered) {
    final m = markedAnswer(a);
    return AskTurnAnswer(
      status: AskTurnStatus.answered,
      offline: a.offline,
      canRetry: a.canRetry,
      answerText: m.text,
      passageIds: m.passageIds.toList(),
      noteSectionIds: m.noteSectionIds.toList(),
      fingerprints: {for (final e in m.fingerprints.entries) e.key: AskHistory.fingerprint(e.value)},
      citeMs: m.citeMs,
      unverified: a.unverifiedNumbers,
    );
  }
  // The screen shows the top 3 source cards.
  final hits = a.sources.take(3).toList();
  return AskTurnAnswer(
    status: a.outcome == AskOutcome.notFound ? AskTurnStatus.noAnswer : AskTurnStatus.sources,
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
    fingerprints: _prints(hits),
    citeMs: {for (final h in hits) 'p:${h.passageId}': h.tStartMs},
  );
}

/// The fast path's Person cards and moments, ready for `AskHistory.add`.
AskTurnAnswer askTurnAnswerOfPeople(List<int> personIds, List<PassageHit> passages, {bool offline = false}) =>
    AskTurnAnswer(
      status: AskTurnStatus.people,
      offline: offline,
      peopleIds: personIds,
      passageIds: [for (final h in passages) h.passageId],
      fingerprints: _prints(passages),
      citeMs: {for (final h in passages) 'p:${h.passageId}': h.tStartMs},
    );

Map<String, String> _prints(List<PassageHit> hits) =>
    {for (final h in hits) 'p:${h.passageId}': AskHistory.fingerprint(h.textOriginal)};

/// Rebuilds the session from stored [turns] (oldest first), the way
/// [AskConversation.record] would have kept them: answered and "not found"
/// turns only, and none whose cited evidence is gone or now names something
/// else. Returns [into] (a new conversation when null).
AskConversation restoreAskConversation(AskHistory history, List<AskTurnRecord> turns, {AskConversation? into}) {
  final c = into ?? AskConversation();
  final exchanges = <AskExchange>[];
  for (final t in turns) {
    final a = t.answer;
    if (a.status != AskTurnStatus.answered && a.status != AskTurnStatus.noAnswer) continue;
    final answered = a.status == AskTurnStatus.answered;
    final p = answered ? a.passageIds.toSet() : <int>{};
    final n = answered ? a.noteSectionIds.toSet() : <int>{};
    final now = history.liveText(passages: p, notes: n);
    final keys = [for (final id in p) 'p:$id', for (final id in n) 'n:$id'];
    final stale = keys.any((k) {
      final text = now[k];
      if (text == null) return true;
      final then = a.fingerprints[k];
      return then != null && then != AskHistory.fingerprint(text);
    });
    if (stale) continue;
    exchanges.add(AskExchange(
      question: t.question,
      answerForModel: a.answerText ?? '',
      passageIds: p,
      noteSectionIds: n,
      atMs: t.createdAt,
      personId: t.personId,
      // The live words, so a later prune compares like with like.
      fingerprints: {for (final k in keys) k: now[k]!},
    ));
  }
  c.restore(exchanges);
  return c;
}
