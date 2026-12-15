/// Row and view classes the repositories return. Read-only snapshots: change
/// data through the repositories, never by editing these.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../dto/live.dart';

List<String> _stringList(Object? json) {
  if (json == null) return const [];
  final v = json is String ? jsonDecode(json) : json;
  return [for (final s in (v as List)) s as String];
}

bool _b(Object? v) => (v as int? ?? 0) != 0;
double? _d(Object? v) => (v as num?)?.toDouble();

class PersonRow {
  PersonRow.fromRow(Row r)
      : id = r['id'] as int,
        displayName = r['display_name'] as String?,
        nameSource = r['name_source'] as String,
        nameConfidence = _d(r['name_confidence']),
        contactLookupKey = r['contact_lookup_key'] as String?,
        role = r['role'] as String?,
        roleConfidence = _d(r['role_confidence']),
        roleSource = r['role_source'] as String?,
        org = r['org'] as String?,
        aliases = _stringList(r['aliases_json']),
        nameEvidence = r['name_evidence'] as String?,
        profileText = r['profile_text'] as String?,
        brief = r['brief_json'] == null
            ? null
            : CallerBrief.fromJson((jsonDecode(r['brief_json'] as String) as Map).cast()),
        callCount = r['call_count'] as int,
        firstCallAt = r['first_call_at'] as int?,
        lastCallAt = r['last_call_at'] as int?,
        isSample = _b(r['is_sample']),
        updatedAt = r['updated_at'] as int;

  final int id;
  final String? displayName;

  /// `saved`, `inferred` or `user`.
  final String nameSource;
  final double? nameConfidence;
  final String? contactLookupKey;
  final String? role;
  final double? roleConfidence;
  final String? roleSource;
  final String? org;
  final List<String> aliases;

  /// `self_intro`, `agreeing_calls` or null.
  final String? nameEvidence;
  final String? profileText;
  final CallerBrief? brief;
  final int callCount;
  final int? firstCallAt;
  final int? lastCallAt;
  final bool isSample;
  final int updatedAt;

  /// Has an address-book entry.
  bool get isSavedContact => contactLookupKey != null;

  /// Whether the name may be shown: a Saved contact's, the User's own edit,
  /// or an inferred name with evidence (a self-introduction or two agreeing Calls).
  bool get hasShowableName =>
      displayName != null && displayName!.isNotEmpty && (isSavedContact || nameSource != 'inferred' || nameEvidence != null);

  /// "Raju (courier)", "Mehta", or "Unsaved number (courier)".
  String get label {
    final n = hasShowableName ? displayName! : 'Unsaved number';
    return role == null ? n : '$n ($role)';
  }
}

class ScamSignal {
  const ScamSignal({required this.category, required this.turnIdx, this.quote});
  final String category;
  final int turnIdx;

  /// Exact text of the turn (`turn.text_original`), never a rewrite.
  final String? quote;

  Map<String, Object?> toJson() => {'category': category, 'turn_idx': turnIdx, if (quote != null) 'quote': quote};
  factory ScamSignal.fromJson(Map<String, Object?> j) =>
      ScamSignal(category: j['category']! as String, turnIdx: j['turn_idx']! as int, quote: j['quote'] as String?);
}

class CallRow {
  CallRow.fromRow(Row r)
      : id = r['id'] as int,
        personId = r['person_id'] as int,
        sourceKey = r['source_key'] as String,
        e164 = r['e164'] as String,
        direction = CallDirection.fromWire(r['direction'] as String),
        startedAt = r['started_at'] as int,
        endedAt = r['ended_at'] as int?,
        durationS = r['duration_s'] as int,
        liveStreamed = _b(r['live_streamed']),
        speakerOnS = r['speaker_on_s'] as int,
        trustLevel = TrustLevel.fromWire(r['trust_level'] as String),
        trustReasons = [
          for (final j in (jsonDecode(r['trust_reasons_json'] as String) as List))
            TrustReason.fromJson((j as Map).cast())
        ],
        trustMistake = _b(r['trust_mistake']),
        voiceLiveState = r['voice_live_state'] as String?,
        voiceLivePMax = _d(r['voice_live_p_max']),
        voicePostPMedian = _d(r['voice_post_p_median']),
        modelId = r['model_id'] as String?,
        audioPath = r['audio_path'] as String?,
        audioSource = AudioSource.fromWire(r['audio_source'] as String),
        audioExpiresAt = r['audio_expires_at'] as int?,
        pinned = _b(r['pinned']),
        userSpeakerId = r['user_speaker_id'] as String?,
        speakerConfidence = _d(r['speaker_confidence']),
        summary = _stringList(r['summary_en']),
        summaryIsDraft = _b(r['summary_is_draft']),
        recapDraft = r['recap_draft'] as String?,
        scamSignals = r['scam_signals_json'] == null
            ? const []
            : [
                for (final j in (jsonDecode(r['scam_signals_json'] as String) as List))
                  ScamSignal.fromJson((j as Map).cast())
              ],
        sttJobId = r['stt_job_id'] as String?,
        ingestState = IngestState.fromWire(r['ingest_state'] as String),
        ingestRev = r['ingest_rev'] as int,
        procVersion = r['proc_version'] as String?,
        isSample = _b(r['is_sample']),
        isReplay = _b(r['is_replay']);

  final int id;
  final int personId;
  final String sourceKey;
  final String e164;
  final CallDirection direction;
  final int startedAt;
  final int? endedAt;
  final int durationS;
  final bool liveStreamed;
  final int speakerOnS;
  final TrustLevel trustLevel;
  final List<TrustReason> trustReasons;
  final bool trustMistake;
  final String? voiceLiveState;
  final double? voiceLivePMax;
  final double? voicePostPMedian;
  final String? modelId;
  final String? audioPath;
  final AudioSource audioSource;
  final int? audioExpiresAt;
  final bool pinned;
  final String? userSpeakerId;
  final double? speakerConfidence;

  /// Three English lines: who, what, next. Empty until digested.
  final List<String> summary;
  final bool summaryIsDraft;
  final String? recapDraft;
  final List<ScamSignal> scamSignals;
  final String? sttJobId;
  final IngestState ingestState;
  final int ingestRev;
  final String? procVersion;
  final bool isSample;
  final bool isReplay;

  bool get hasAudio => audioPath != null;
}

class TurnRow {
  TurnRow.fromRow(Row r)
      : id = r['id'] as int,
        callId = r['call_id'] as int,
        idx = r['idx'] as int,
        speakerId = r['speaker_id'] as String?,
        speaker = r['speaker'] as String,
        tStartMs = r['t_start_ms'] as int,
        tEndMs = r['t_end_ms'] as int,
        textOriginal = r['text_original'] as String;

  final int id;
  final int callId;
  final int idx;
  final String? speakerId;

  /// `user`, `other` or `unknown`.
  final String speaker;
  final int tStartMs;
  final int tEndMs;

  /// Exactly as Sarvam returned it. The only source of quotes.
  final String textOriginal;
}

class PassageRow {
  PassageRow.fromRow(Row r)
      : id = r['id'] as int,
        callId = r['call_id'] as int,
        personId = r['person_id'] as int?,
        idx = r['idx'] as int,
        turnFrom = r['turn_from'] as int,
        turnTo = r['turn_to'] as int,
        tStartMs = r['t_start_ms'] as int,
        tEndMs = r['t_end_ms'] as int,
        textOriginal = r['text_original'] as String,
        rewriteEn = r['rewrite_en'] as String?,
        keywordsEn = r['keywords_en'] as String?,
        embedText = r['embed_text'] as String?,
        embedVer = r['embed_ver'] as String?;

  final int id;
  final int callId;
  final int? personId;
  final int idx;
  final int turnFrom;
  final int turnTo;
  final int tStartMs;
  final int tEndMs;
  final String textOriginal;
  final String? rewriteEn;

  /// Space-separated.
  final String? keywordsEn;
  final String? embedText;
  final String? embedVer;
}

class EntityRow {
  EntityRow.fromRow(Row r)
      : id = r['id'] as int,
        passageId = r['passage_id'] as int?,
        callId = r['call_id'] as int,
        turnIdx = r['turn_idx'] as int?,
        kind = EntityKind.fromWire(r['kind'] as String),
        rawText = r['raw_text'] as String,
        valueNum = r['value_num'] as num?,
        unit = r['unit'] as String?,
        valueDate = r['value_date'] as String?,
        tMs = r['t_ms'] as int?,
        userSaved = _b(r['user_saved']);

  final int id;
  final int? passageId;
  final int callId;
  final int? turnIdx;
  final EntityKind kind;
  final String rawText;

  /// Amounts are in paise (unit `paise`).
  final num? valueNum;
  final String? unit;
  final String? valueDate;
  final int? tMs;
  final bool userSaved;
}

class PromiseRow {
  PromiseRow.fromRow(Row r)
      : id = r['id'] as int,
        callId = r['call_id'] as int,
        personId = r['person_id'] as int,
        passageId = r['passage_id'] as int?,
        turnIdx = r['turn_idx'] as int?,
        owedBy = OwedBy.fromWire(r['owed_by'] as String),
        what = r['what'] as String,
        amountPaise = r['amount_paise'] as int?,
        dueAt = r['due_at'] as int?,
        duePhrase = r['due_phrase'] as String?,
        status = r['status'] as String,
        confidence = (r['confidence'] as num).toDouble(),
        needsReview = _b(r['needs_review']),
        userConfirmed = _b(r['user_confirmed']),
        extractionKey = r['extraction_key'] as String,
        personLabel = r.containsKey('person_label') ? r['person_label'] as String? : null;

  final int id;
  final int callId;
  final int personId;
  final int? passageId;
  final int? turnIdx;
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final int? dueAt;
  final String? duePhrase;

  /// `open`, `done` or `cancelled`.
  final String status;
  final double confidence;
  final bool needsReview;
  final bool userConfirmed;
  final String extractionKey;

  /// The Person's display name, when the query joined it.
  final String? personLabel;

  /// Listed under "Possible Promises": below 0.6 and not confirmed by the User.
  bool get isPossible => confidence < 0.6 && !userConfirmed;
}

class TaskRow {
  TaskRow.fromRow(Row r)
      : id = r['id'] as int,
        promiseId = r['promise_id'] as int,
        title = r['title'] as String,
        dueAt = r['due_at'] as int?,
        state = r['state'] as String,
        target = r['target'] as String,
        externalRef = r['external_ref'] as String?;

  final int id;
  final int promiseId;
  final String title;
  final int? dueAt;

  /// `draft`, `confirmed` or `done`.
  final String state;

  /// `local` or `calendar`.
  final String target;
  final String? externalRef;
}

class NoteSectionRow {
  NoteSectionRow.fromRow(Row r)
      : id = r['id'] as int,
        noteId = r['note_id'] as int,
        idx = r['idx'] as int,
        heading = r['heading'] as String?,
        body = r['body'] as String;
  final int id;
  final int noteId;
  final int idx;
  final String? heading;
  final String body;
}

class NoteRow {
  NoteRow(Row r, this.sections)
      : id = r['id'] as int,
        personId = r['person_id'] as int?,
        callId = r['call_id'] as int?,
        kind = r['kind'] as String,
        title = r['title'] as String?,
        body = r['body'] as String,
        updatedAt = r['updated_at'] as int;
  final int id;
  final int? personId;
  final int? callId;

  /// `pitch`, `general` or `chip`.
  final String kind;
  final String? title;
  final String body;
  final int updatedAt;
  final List<NoteSectionRow> sections;
}

class TrustEventRow {
  TrustEventRow.fromRow(Row r)
      : id = r['id'] as int,
        callId = r['call_id'] as int,
        tMs = r['t_ms'] as int,
        kind = r['kind'] as String,
        value = r['value'] as String?,
        detail = r['detail_json'] == null ? null : (jsonDecode(r['detail_json'] as String) as Map).cast();
  final int id;
  final int callId;
  final int tMs;
  final String kind;
  final String? value;
  final Map<String, Object?>? detail;
}

/// One trust event to write at hang-up.
class TrustEventInput {
  const TrustEventInput({required this.tMs, required this.kind, this.value, this.detail});

  /// `voice`, `lexicon`, `llm`, `liveness`, `otp`, `alert` or `level`.
  final String kind;
  final int tMs;
  final String? value;
  final Map<String, Object?>? detail;
}

class ProofClipRow {
  ProofClipRow.fromRow(Row r)
      : id = r['id'] as int,
        callId = r['call_id'] as int,
        passageId = r['passage_id'] as int?,
        tStartMs = r['t_start_ms'] as int,
        tEndMs = r['t_end_ms'] as int,
        filePath = r['file_path'] as String?,
        quoteOriginal = r['quote_original'] as String,
        quoteEnglish = r['quote_english'] as String?,
        pinned = _b(r['pinned']),
        createdAt = r['created_at'] as int,
        sharedAt = r['shared_at'] as int?;
  final int id;
  final int callId;
  final int? passageId;
  final int tStartMs;
  final int tEndMs;
  final String? filePath;
  final String quoteOriginal;
  final String? quoteEnglish;
  final bool pinned;
  final int createdAt;
  final int? sharedAt;
}

class JobRow {
  JobRow.fromRow(Row r)
      : id = r['id'] as int,
        kind = r['kind'] as String,
        callId = r['call_id'] as int?,
        state = r['state'] as String,
        attempts = r['attempts'] as int,
        nextRunAt = r['next_run_at'] as int,
        lastError = r['last_error'] as String?,
        payload = r['payload_json'] == null
            ? <String, Object?>{}
            : (jsonDecode(r['payload_json'] as String) as Map).cast<String, Object?>(),
        createdAt = r['created_at'] as int;
  final int id;
  final String kind;
  final int? callId;

  /// `queued`, `running`, `done`, `failed` or `cancelled`.
  final String state;
  final int attempts;
  final int nextRunAt;
  final String? lastError;
  final Map<String, Object?> payload;
  final int createdAt;
}

/// One row of the Calls tab.
class CallListItem {
  const CallListItem({required this.call, required this.person});
  final CallRow call;
  final PersonRow person;
}

enum CallFilter { all, unsaved, risky, pinned }

class CallDetail {
  const CallDetail({
    required this.call,
    required this.person,
    required this.turns,
    required this.passages,
    required this.entities,
    required this.promises,
    required this.tasks,
    required this.trustEvents,
    required this.proofClips,
  });
  final CallRow call;
  final PersonRow person;
  final List<TurnRow> turns;
  final List<PassageRow> passages;
  final List<EntityRow> entities;

  /// Every Promise of the Call, Possible ones included (see [possiblePromises]).
  final List<PromiseRow> promises;
  final List<TaskRow> tasks;
  final List<TrustEventRow> trustEvents;
  final List<ProofClipRow> proofClips;

  List<PromiseRow> get firmPromises => [for (final p in promises) if (!p.isPossible) p];
  List<PromiseRow> get possiblePromises => [for (final p in promises) if (p.isPossible) p];

  /// "Swap speakers" is offered when the labels may be wrong.
  bool get offerSwapSpeakers =>
      turns.isNotEmpty && (call.speakerConfidence == null || call.speakerConfidence! < 0.7);
}

class PersonDetail {
  const PersonDetail({required this.person, required this.phones, required this.calls, required this.promises, required this.notes});
  final PersonRow person;
  final List<String> phones;
  final List<CallRow> calls;
  final List<PromiseRow> promises;
  final List<NoteRow> notes;
}

/// The Promises screen.
class PromiseLists {
  const PromiseLists({required this.youOwe, required this.owedToYou, required this.possible});
  final List<PromiseRow> youOwe;
  final List<PromiseRow> owedToYou;
  final List<PromiseRow> possible;
}
