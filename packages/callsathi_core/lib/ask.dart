/// Hybrid retrieval, the VectorIndex adapters and the Ask agent.
///
/// - `chooseVectorIndex` / `registerSqliteVec`: pick SqliteVecIndex or
///   BlobScanIndex at startup (ADR-0008 amendment).
/// - `CallSearch`: search_calls, the fast path, get_contact, search_notes.
/// - `AskService`: the facade the app calls (ask, fastSearch, confirm).
/// - `askTurnAnswerOf` / `restoreAskConversation`: Ask history rows to and
///   from answers and sessions (the table itself is `AskHistory`, in memory.dart).
library;

export 'src/agent/agent.dart';
export 'src/agent/ask_record.dart';
export 'src/agent/ask_service.dart';
export 'src/agent/conversation.dart';
export 'src/agent/drafts.dart';
export 'src/agent/guardrails.dart';
export 'src/agent/scope.dart' show OffScope, hasCode, offScope;
export 'src/agent/tools.dart';
export 'src/agent/voice.dart';
export 'src/retrieval/blob_scan_index.dart';
export 'src/retrieval/call_search.dart';
export 'src/retrieval/choose_index.dart';
export 'src/retrieval/fts_query.dart' show ftsOrQuery, ftsTokens;
export 'src/retrieval/like_search.dart';
export 'src/retrieval/models.dart';
export 'src/retrieval/pitch_matcher.dart';
export 'src/retrieval/quote_matcher.dart';
export 'src/retrieval/sqlite_vec_index.dart';
