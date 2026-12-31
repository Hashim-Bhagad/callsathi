/// Memory and after-call ingestion: repositories, the Private gate, the
/// Caller brief, the job queue and the after-call pipeline, Person merge,
/// deletion and retention, and the stored Ask history.
library;

export 'src/ingest/call_notification.dart';
export 'src/ingest/call_sides.dart';
export 'src/ingest/chunker.dart';
export 'src/ingest/commit.dart' show callTitle, speakerConfidenceThreshold;
export 'src/ingest/digest.dart';
export 'src/ingest/inquiry.dart';
export 'src/ingest/live_transcript.dart';
export 'src/ingest/missed_calls.dart';
export 'src/ingest/pipeline.dart';
export 'src/ingest/profile.dart';
export 'src/ingest/quote_read.dart';
export 'src/ingest/recording_match.dart';
export 'src/ingest/side_question.dart';
export 'src/ingest/stt.dart';
export 'src/ingest/stt_backup.dart';
export 'src/ingest/translate.dart';
export 'src/llm/off_thread.dart' show OffThreadEmbeddings, FireworksFactory;
export 'src/memory/ask_history.dart';
export 'src/memory/callbacks.dart';
export 'src/memory/daily_digest.dart';
export 'src/memory/inquiries.dart';
export 'src/memory/jobs.dart';
export 'src/memory/keys.dart';
export 'src/memory/lifecycle.dart';
export 'src/memory/live_help.dart';
export 'src/memory/missed_triage.dart';
export 'src/memory/models.dart';
export 'src/memory/people.dart' show briefForNumber, roleConfidenceThreshold, OtherPartyUnit;
export 'src/memory/private_gate.dart';
export 'src/memory/repositories.dart';
export 'src/memory/tasks.dart' show firmPromiseConfidence;
export 'src/memory/topics.dart';
export 'src/memory/turn_english.dart';
export 'src/memory/values.dart';
export 'src/memory/word_record.dart';
export 'src/retrieval/quote_compare.dart';
