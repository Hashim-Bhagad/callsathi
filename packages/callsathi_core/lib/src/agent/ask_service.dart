/// The facade the app calls for Ask (SPEC stories 64 to 78).
library;

import 'dart:convert';

import '../calendar/device_calendar.dart';
import '../chat/chat_search.dart';
import '../llm/fireworks.dart';
import '../memory/database.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import '../retrieval/call_search.dart';
import '../retrieval/call_search.dart' as retrieval show isFastQuery;
import '../retrieval/models.dart';
import 'agent.dart';
import 'conversation.dart';
import 'drafts.dart';
import 'guardrails.dart';
import 'tools.dart';

class AskService {
  /// [traceText]: see [AskAgent.traceText]. The app leaves it off.
  /// [contacts]: see [AskTools.contacts].
  AskService({
    required this.db,
    required this.index,
    required EmbeddingApi embeddings,
    required LlmClient llm,
    Connectivity? connectivity,
    this.clock = const SystemClock(),
    Log log = const NullLog(),
    AgentBudget budget = const AgentBudget(),
    String model = FireworksModels.deepseekFlash,
    Duration embedTimeout = const Duration(seconds: 3),
    bool traceText = false,
    DeviceCalendar? calendar,
    Future<List<SavedContactInfo>> Function()? contacts,
  })  : search = CallSearch(
          db: db,
          index: index,
          embeddings: embeddings,
          connectivity: connectivity,
          log: log,
          embedTimeout: embedTimeout,
        ),
        confirmer = DraftConfirmer(db, clock: clock) {
    agent = AskAgent(
      llm: llm,
      tools: AskTools(db: db, search: search, clock: clock, calendar: calendar, contacts: contacts),
      search: search,
      guard: AnswerGuard(db: db, search: search),
      connectivity: connectivity,
      clock: clock,
      log: log,
      model: model,
      budget: budget,
      traceText: traceText,
    );
  }

  final MemoryDatabase db;
  final VectorIndex index;
  final Clock clock;
  final CallSearch search;
  final DraftConfirmer confirmer;
  late final AskAgent agent;

  /// True while [conversation] has an earlier exchange that has not gone
  /// idle: the next question is a follow-up (and skips the fast path).
  bool isFollowUp(AskConversation conversation) => conversation.isFollowUpAt(clock.nowMs());

  /// `sqlite-vec` or `blob-scan`, and why (Debug screen).
  String get vectorIndexName => index.name;
  String get vectorIndexReason => index.reason;

  /// True when [query] should take the fast path instead of the agent.
  bool isFastQuery(String query) => retrieval.isFastQuery(query);

  /// Asks the agent. [personId] binds the question to one Person ("Ask about
  /// this Person").
  ///
  /// Pass the Ask screen's [conversation] so follow-ups ("the one from 3
  /// Dec") are understood. Clear it when Memory's privacy changes.
  ///
  /// [heard]: [question] is what the Other party said on a live call, not
  /// the User's own words (Quick answer).
  AskRun ask(String question, {int? personId, AskConversation? conversation, bool heard = false}) {
    conversation?.prune(
      live: ({required passages, required notes}) => {
        for (final r in db.db.select('SELECT id, text_original FROM passage WHERE id IN (SELECT value FROM json_each(?))',
            [jsonEncode(passages.toList())]))
          'p:${r['id']}': r['text_original'] as String,
        for (final e in noteEvidence(db, notes.toList()).entries) 'n:${e.key}': e.value.text,
      },
      livePeople: (ids) => _live('person', ids),
      liveChats: (keys) => {for (final e in ChatSearch(db).byKeys(keys).entries) e.key: e.value.evidence},
    );
    return agent.run(question, personId: personId, conversation: conversation, heard: heard);
  }

  Set<int> _live(String table, Set<int> ids) => {
        for (final r in db.db.select('SELECT id FROM $table WHERE id IN (SELECT value FROM json_each(?))', [jsonEncode(ids.toList())]))
          r['id'] as int,
      };

  /// Fast path: Person cards and Passages from keywords at once, merged with
  /// vector results when the query embedding returns.
  FastSearch fastSearch(String query) => search.fast(query);

  /// search_calls directly (Pitch mode, Call detail "related").
  Future<SearchResult> searchCalls(SearchRequest request) => search.search(request);

  /// The confirm-time re-check. Act only when the result is ok, and only on
  /// its payload.
  ConfirmCheck confirm(DraftCard card, {String? editedBody, String? editedTitle}) =>
      confirmer.recheck(card, editedBody: editedBody, editedTitle: editedTitle);
}
