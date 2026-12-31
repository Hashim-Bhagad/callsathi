/// Ask follow-ups (SPEC story 70): the last few exchanges of one Ask
/// session, so the User can answer the agent's "Which one do you mean?" with
/// "the one from 3 Dec", or ask "and what about the plumber?".
///
/// Privacy: the conversation object itself lives in memory. The app also
/// saves each finished turn in the encrypted Memory file (`ask_turn`, see
/// `AskHistory`), and [AskConversation.restore] rebuilds a conversation
/// from those rows after a restart (only while the last one is within
/// [AskConversation.idleReset]). Deleting a Person or marking them Private
/// deletes their stored turns, and the app starts a new session when the
/// Person it was bound to is erased. The conversation resets itself after
/// [AskConversation.idleReset].
/// Prior answers go back to the model with their citation markers, so a
/// follow-up may cite the same Passages; the guard reloads every cited
/// Passage from the database, so a deleted one is dropped, never shown.
library;

import '../chat/chat_search.dart' show isChatKey;
import 'agent.dart';
import 'guardrails.dart';

/// One question and its answer, as the model will see it again.
class AskExchange {
  const AskExchange({
    required this.question,
    required this.answerForModel,
    required this.passageIds,
    required this.noteSectionIds,
    required this.atMs,
    this.personId,
    this.fingerprints = const {},
    this.evidencePeople = const {},
  });

  final String question;

  /// The guarded answer with its citations as `[[p:ID]]` / `[[n:ID]]`
  /// markers and unverified numbers tagged, so the model keeps the evidence.
  final String answerForModel;
  final Set<int> passageIds;
  final Set<int> noteSectionIds;
  final int atMs;
  final int? personId;

  /// What each cited id pointed to when it was cited (`p:ID` -> the
  /// Passage's original text, `n:ID` -> the Note section's `noteEvidence`:
  /// its Note, title, heading and body). Row ids can be reused after a
  /// delete or a reprocess; a changed or missing fingerprint means the id
  /// may now name different evidence, so the exchange is dropped.
  final Map<String, String> fingerprints;

  /// Every Person the answer was built from ([AskAnswer.evidencePeople]),
  /// cited or not. The exchange is dropped when any of them is gone.
  final Set<int> evidencePeople;

  /// The chat messages it cites (`m:ID`, `f:ID`).
  Iterable<String> get chatKeys => fingerprints.keys.where(isChatKey);
}

/// What an id points to now: `p:ID` / `n:ID` -> fingerprint, for the ids
/// that still exist.
typedef LiveFingerprints = Map<String, String> Function({required Set<int> passages, required Set<int> notes});

class AskConversation {
  AskConversation({this.maxExchanges = 3, this.maxChars = 2400, this.idleReset = const Duration(minutes: 10)});

  /// How many earlier exchanges go back to the model.
  final int maxExchanges;

  /// A cap on the earlier exchanges' text, oldest dropped first, so a long
  /// session never slows the agent past its 6 s budget.
  final int maxChars;

  /// After this long without a question, the next one starts fresh.
  final Duration idleReset;

  final List<AskExchange> _exchanges = [];

  List<AskExchange> get exchanges => List.unmodifiable(_exchanges);

  /// Set by [unbind]: follow-ups are about everyone until a bound question
  /// is recorded.
  var _unbound = false;

  void clear() {
    _exchanges.clear();
    _unbound = false;
  }

  /// The User now asks about everyone ("Ask about everyone"): a follow-up
  /// no longer stays on the Person of an earlier exchange ([personId] is
  /// null) until a question about a Person is recorded again.
  void unbind() => _unbound = true;

  /// Replaces the exchanges with [exchanges] (oldest first), e.g. rebuilt
  /// from stored turns after a restart. Keeps the newest `maxExchanges * 2`.
  /// The session stays unbound when its last question was about everyone
  /// after an earlier one about a Person.
  void restore(Iterable<AskExchange> exchanges) {
    _exchanges
      ..clear()
      ..addAll(exchanges);
    if (_exchanges.length > maxExchanges * 2) _exchanges.removeRange(0, _exchanges.length - maxExchanges * 2);
    _unbound = _exchanges.isNotEmpty && _exchanges.last.personId == null && _exchanges.any((e) => e.personId != null);
  }

  /// Drops everything when the last exchange is older than [idleReset].
  void expireAt(int nowMs) {
    if (_exchanges.isNotEmpty && nowMs - _exchanges.last.atMs > idleReset.inMilliseconds) _exchanges.clear();
  }

  bool isFollowUpAt(int nowMs) {
    expireAt(nowMs);
    return _exchanges.isNotEmpty;
  }

  /// The Person the session is about: the latest exchange that was bound to
  /// one ("Ask about this Person"), so a follow-up stays on them.
  int? get personId {
    if (_unbound) return null;
    for (final e in _exchanges.reversed) {
      if (e.personId != null) return e.personId;
    }
    return null;
  }

  /// Earlier exchanges as chat messages, oldest first, within [maxChars].
  List<Map<String, dynamic>> priorMessages(int nowMs) {
    expireAt(nowMs);
    final kept = <AskExchange>[];
    var chars = 0;
    for (final e in _exchanges.reversed.take(maxExchanges)) {
      final n = e.question.length + e.answerForModel.length;
      if (kept.isNotEmpty && chars + n > maxChars) break;
      chars += n;
      kept.insert(0, e);
    }
    return [
      for (final e in kept) ...[
        {'role': 'user', 'content': e.question},
        {'role': 'assistant', 'content': e.answerForModel},
      ],
    ];
  }

  /// Passage and Note section ids the earlier answers cited (and the guard
  /// therefore accepts again in a follow-up).
  /// Also the Persons those answers were about or built from ([people]),
  /// so a follow-up's result is found when one of them is erased.
  ({Set<int> passages, Set<int> notes, Set<String> chats, Set<int> people}) carriedIds(int nowMs) {
    expireAt(nowMs);
    final p = <int>{}, n = <int>{}, chats = <String>{}, people = <int>{};
    for (final e in _exchanges.reversed.take(maxExchanges)) {
      chats.addAll(e.chatKeys);
      p.addAll(e.passageIds);
      n.addAll(e.noteSectionIds);
      people.addAll(e.evidencePeople);
      if (e.personId != null) people.add(e.personId!);
    }
    return (passages: p, notes: n, chats: chats, people: people);
  }

  /// Drops every exchange that cites a Passage or Note section that no longer
  /// exists or whose id now names different evidence (ids can be reused
  /// after a delete or reprocess), or that was about or built from a Person
  /// who no longer exists ([AskExchange.evidencePeople]). A Person deleted or
  /// marked Private loses their rows, so nothing they said goes back to the
  /// model in a later follow-up.
  void prune({
    required LiveFingerprints live,
    required Set<int> Function(Set<int> ids) livePeople,
    Map<String, String> Function(Set<String> keys)? liveChats,
  }) {
    if (_exchanges.isEmpty) return;
    final p = <int>{}, n = <int>{}, people = <int>{};
    for (final e in _exchanges) {
      p.addAll(e.passageIds);
      n.addAll(e.noteSectionIds);
      if (e.personId != null) people.add(e.personId!);
      people.addAll(e.evidencePeople);
    }
    final now = p.isEmpty && n.isEmpty ? const <String, String>{} : live(passages: p, notes: n);
    final chats = {for (final e in _exchanges) ...e.chatKeys};
    final nowChats = chats.isEmpty ? const <String, String>{} : liveChats?.call(chats) ?? const {};
    final lpe = people.isEmpty ? const <int>{} : livePeople(people);
    bool stale(AskExchange e) {
      for (final key in [for (final id in e.passageIds) 'p:$id', for (final id in e.noteSectionIds) 'n:$id']) {
        final current = now[key];
        if (current == null) return true;
        if (e.fingerprints[key] != current) return true;
      }
      if (e.chatKeys.any((k) => nowChats[k] != e.fingerprints[k])) return true;
      if (e.personId != null && !lpe.contains(e.personId)) return true;
      return !lpe.containsAll(e.evidencePeople);
    }

    _exchanges.removeWhere(stale);
  }

  /// Records a finished turn. Answers and "not found" are kept; slow,
  /// offline and failed turns are not, because they hold no answer to
  /// follow up on (the User usually retries the same question).
  void record(String question, AskAnswer answer, {required int atMs, int? personId}) {
    if (answer.outcome != AskOutcome.answered && answer.outcome != AskOutcome.notFound) return;
    final m = markedAnswer(answer);
    if (personId != null) _unbound = false;
    _exchanges.add(AskExchange(
      question: question,
      answerForModel: m.text,
      passageIds: m.passageIds,
      noteSectionIds: m.noteSectionIds,
      atMs: atMs,
      personId: personId,
      fingerprints: m.fingerprints,
      evidencePeople: answer.evidencePeople.toSet(),
    ));
    if (_exchanges.length > maxExchanges * 2) _exchanges.removeRange(0, _exchanges.length - maxExchanges * 2);
  }
}

/// [answer] as the model will see it again: the guarded text with its
/// citations as `[[p:ID]]` / `[[n:ID]]` markers and unverified numbers
/// tagged, plus the cited ids and what each named (`p:ID` -> the Passage's
/// original text, `n:ID` -> the Note section's `noteEvidence`).
({String text, Set<int> passageIds, Set<int> noteSectionIds, Map<String, String> fingerprints, Map<String, int> citeMs})
    markedAnswer(AskAnswer answer) {
  final p = <int>{}, n = <int>{};
  final prints = <String, String>{};
  final ms = <String, int>{};
  final buf = StringBuffer();
  if (answer.textForModel case final safe?) {
    buf.write(safe);
  } else if (answer.outcome != AskOutcome.answered || answer.parts.isEmpty) {
    buf.write(answer.text);
  } else {
    for (final part in answer.parts) {
      switch (part) {
        case TextPart(:final text):
          buf.write(text);
        case UnverifiedNumberPart(:final text):
          buf.write('$text (unverified)');
        case CitationPart(:final chip):
          final key = chip.key;
          if (chip.kind == CitationKind.passage) p.add(chip.id);
          if (chip.kind == CitationKind.note) n.add(chip.id);
          if (chip.evidence case final print?) prints[key] = print;
          if (chip.kind == CitationKind.passage && chip.tStartMs != null) ms[key] = chip.tStartMs!;
          buf.write('[[$key]]');
      }
    }
  }
  return (text: buf.toString().trim(), passageIds: p, noteSectionIds: n, fingerprints: prints, citeMs: ms);
}
