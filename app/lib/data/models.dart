/// Read models for the screens. Built from schema v1 rows in
/// [MemoryRepo]; swap the SQL for the core's repositories later without
/// touching the screens.
library;

import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';

import '../ui/format.dart';

class PersonRow {
  const PersonRow({
    required this.id,
    required this.displayName,
    required this.nameSource,
    required this.role,
    required this.org,
    required this.contactLookupKey,
    required this.callCount,
    required this.lastCallAt,
    required this.isSample,
    required this.brief,
    required this.numbers,
    required this.nameEvidence,
  });

  final int id;
  final String? displayName;

  /// saved | inferred | user
  final String nameSource;
  final String? role;
  final String? org;
  final String? contactLookupKey;
  final int callCount;
  final int? lastCallAt;
  final bool isSample;
  final CallerBrief? brief;
  final List<String> numbers;
  final String? nameEvidence;

  bool get isSaved => nameSource == 'saved' || contactLookupKey != null;

  /// The name to show. An inferred name with no evidence (no self-introduction,
  /// no two agreeing Calls) is not shown: the number stands in for it.
  String get name {
    final unproven = nameSource == 'inferred' && nameEvidence == null;
    if (displayName == null || displayName!.isEmpty || unproven) {
      return numbers.isEmpty ? 'New number' : formatPhone(numbers.first);
    }
    return displayName!;
  }

  /// "Raju, courier (dakiya)"
  String get title => role == null || role!.isEmpty ? name : '$name, $role';

  /// An Unsaved person named from what was said ("Probably: Raju").
  bool get isProbable => nameSource == 'inferred' && displayName != null && nameEvidence != null;

  /// The title wherever it stands for who the person is: an inferred name
  /// always carries "Probably: " (SPEC: the truth rule).
  String get label => isProbable ? 'Probably: $title' : title;
}

class CallRow {
  const CallRow({
    required this.id,
    required this.person,
    required this.e164,
    required this.direction,
    required this.startedAt,
    required this.durationS,
    required this.trustLevel,
    required this.reasons,
    required this.trustMistake,
    required this.audioPath,
    required this.audioSource,
    required this.audioExpiresAt,
    required this.pinned,
    required this.summary,
    required this.summaryIsDraft,
    required this.recapDraft,
    required this.ingestState,
    required this.isSample,
    required this.isReplay,
    required this.speakerConfidence,
    required this.liveStreamed,
    required this.speakerOnS,
    required this.modelId,
    this.scamSignals = const [],
    this.inProgress = false,
    this.endedAt,
  });

  final int id;
  final PersonRow person;

  /// Still ringing or talking: the Guard's provisional row, not ended yet.
  final bool inProgress;
  final String e164;
  final CallDirection direction;
  final int startedAt;

  /// When the call ended (hang-up), or null while it is under way. With
  /// [durationS] it gives when the call was answered: [startedAt] is the ring.
  final int? endedAt;
  final int durationS;
  final TrustLevel trustLevel;
  final List<TrustReason> reasons;
  final bool trustMistake;
  final String? audioPath;
  final AudioSource audioSource;
  final int? audioExpiresAt;
  final bool pinned;

  /// Who, what, next.
  final List<String> summary;
  final bool summaryIsDraft;
  final String? recapDraft;
  final IngestState ingestState;
  final bool isSample;
  final bool isReplay;
  final double? speakerConfidence;
  final bool liveStreamed;
  final int speakerOnS;
  final String? modelId;

  /// Scam signs found in the transcript after the call (credential_request
  /// or a scam story code such as job_task; older Calls may hold fake_kyc),
  /// each at its turn.
  final List<({String category, int turnIdx})> scamSignals;

  TrustState get trustState => TrustState(level: trustLevel, reasons: reasons);

  /// Scam signs found after the call with no live result beside them (the
  /// speaker was off, or no check ran): listed with the risky calls.
  bool get scamSignsUnchecked =>
      scamSignals.isNotEmpty &&
      !trustMistake &&
      trustLevel != TrustLevel.looksReal &&
      trustLevel != TrustLevel.beCareful &&
      trustLevel != TrustLevel.likelyScam;

  bool get hasAudio => audioPath != null && audioPath!.isNotEmpty;
}

class TurnRow {
  const TurnRow({
    required this.idx,
    required this.speaker,
    required this.tStartMs,
    required this.tEndMs,
    required this.text,
    this.speakerId,
  });
  final int idx;

  /// user | other | unknown
  final String speaker;

  /// The diarization label ("0", "1") when there is one. On an "unknown"
  /// turn it still tells the two voices apart.
  final String? speakerId;
  final int tStartMs;
  final int tEndMs;

  /// Always the original text: quotes come only from here.
  final String text;
}

class PassageRow {
  const PassageRow({
    required this.id,
    required this.callId,
    required this.idx,
    required this.turnFrom,
    required this.turnTo,
    required this.tStartMs,
    required this.tEndMs,
    required this.textOriginal,
    required this.rewriteEn,
  });
  final int id;
  final int callId;
  final int idx;
  final int turnFrom;
  final int turnTo;
  final int tStartMs;
  final int tEndMs;
  final String textOriginal;
  final String? rewriteEn;
}

class PromiseRow {
  const PromiseRow({
    required this.id,
    required this.callId,
    required this.personId,
    required this.personName,
    required this.owedBy,
    required this.what,
    required this.amountPaise,
    required this.dueAt,
    required this.duePhrase,
    required this.status,
    required this.confidence,
    required this.needsReview,
    required this.userConfirmed,
    required this.turnIdx,
    required this.tStartMs,
    required this.callStartedAt,
    required this.taskState,
    required this.isSample,
    this.taskDueAt,
  });

  final int id;
  final int callId;
  final int personId;
  final String personName;
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final int? dueAt;
  final String? duePhrase;

  /// open | done | cancelled
  final String status;
  final double confidence;
  final bool needsReview;
  final bool userConfirmed;
  final int? turnIdx;

  /// Where it was said, for the citation (turn start).
  final int? tStartMs;
  final int callStartedAt;

  /// draft | confirmed | done, for Promises the User owes (Tasks).
  final String? taskState;
  final bool isSample;

  /// The day the User confirmed for its Task in Ask.
  final int? taskDueAt;

  /// When it is due: as agreed, else the User's own day for it.
  int? get due => dueAt ?? taskDueAt;

  /// Listed apart as "Possible Promises": below 0.6 and not confirmed by the
  /// User (the core's rule, so the widget and the screens agree).
  bool get isPossible => confidence < 0.6 && !userConfirmed;

  /// The speakers were unsure on its Call, so who owes it may be the wrong
  /// way round. No Task is made until the User confirms or swaps speakers.
  bool get needsCheck => needsReview && !userConfirmed;

  /// Counted in "You owe" and "Owed to you": not Possible and not waiting for
  /// the User to check who owes it. The one rule for the Promises screen,
  /// the nav badge and the home-screen widget (the core's widget lists leave
  /// out the same ones), so their numbers agree.
  bool get isFirm => !isPossible && !needsCheck;
  bool get isTask => owedBy == OwedBy.user;
  bool get isOpen => status == 'open';
}

class TrustEventRow {
  const TrustEventRow({required this.tMs, required this.kind, required this.value, required this.detail});
  final int tMs;

  /// voice | lexicon | llm | liveness | otp | alert | level
  final String kind;
  final String? value;
  final Map<String, Object?> detail;

  TrustReason? get reason {
    final text = detail['text'] as String?;
    if (text == null) return null;
    return TrustReason(
      code: (detail['code'] as String?) ?? value ?? kind,
      text: text,
      quote: detail['quote'] as String?,
      strong: (detail['strong'] as bool?) ?? false,
    );
  }

  /// The VoiceGuard p(AI) of a `voice` window, or null for other events.
  double? get voiceScore => kind == 'voice' ? voiceScoreOf(value, detail) : null;
}

/// p(AI) of one VoiceGuard window. The Guard stores the voice state word
/// ("human", "ai") in `value` and the score as `p` in `detail_json`; older
/// rows kept the score itself in `value`.
double? voiceScoreOf(String? value, Map<String, Object?> detail) {
  final p = detail['p'];
  if (p is num && p.isFinite) return p.toDouble();
  final v = double.tryParse(value ?? '');
  return v != null && v.isFinite ? v : null;
}

class NoteRow {
  const NoteRow({
    required this.id,
    required this.personId,
    required this.kind,
    required this.title,
    required this.body,
    required this.updatedAt,
    this.callId,
    this.isSample = false,
  });
  final int id;
  final int? personId;

  /// The call the Note was made during (a chip saved on a live call), if any.
  final int? callId;
  final String kind;
  final String? title;
  final String body;
  final int updatedAt;

  /// From the labelled sample, not the User's own Memory: shown with a
  /// Sample tag and never edited or deleted.
  final bool isSample;

  NoteRow asSample() =>
      NoteRow(
        id: id,
        personId: personId,
        callId: callId,
        kind: kind,
        title: title,
        body: body,
        updatedAt: updatedAt,
        isSample: true,
      );
}

class JobRow {
  const JobRow({
    required this.id,
    required this.kind,
    required this.callId,
    required this.state,
    required this.attempts,
    required this.nextRunAt,
    required this.lastError,
  });
  final int id;
  final String kind;
  final int? callId;
  final String state;
  final int attempts;
  final int nextRunAt;
  final String? lastError;
}

class ProofClipRow {
  const ProofClipRow({
    required this.id,
    required this.tStartMs,
    required this.tEndMs,
    required this.quote,
    required this.filePath,
    this.pinned = true,
    this.cutting = false,
  });
  final int id;
  final int tStartMs;
  final int tEndMs;
  final String quote;
  final String? filePath;

  /// The audio is being cut right now. With no [filePath] and not cutting,
  /// the cut failed (or the app was closed during it): see [failed].
  final bool cutting;

  bool get failed => filePath == null && !cutting;

  /// Kept past the 30-day audio limit (story 80). Made pinned; unpinned by the User.
  final bool pinned;
}

class CallDetail {
  const CallDetail({
    required this.call,
    required this.turns,
    required this.passages,
    required this.promises,
    required this.events,
    required this.proofClips,
    this.liveLines = const [],
    this.retry,
  });
  final CallRow call;
  final List<TurnRow> turns;
  final List<PassageRow> passages;
  final List<PromiseRow> promises;
  final List<TrustEventRow> events;
  final List<ProofClipRow> proofClips;

  /// The live text heard during a streamed call, shown until the batch
  /// transcript ([turns]) replaces it.
  final List<LiveTextLine> liveLines;

  /// A step of this call failed and is waiting to try again; null otherwise.
  final RetryInfo? retry;
}

/// One line of a call's live text, in ms from the start of talk.
class LiveTextLine {
  const LiveTextLine({required this.startMs, required this.text});
  final int startMs;
  final String text;
}

/// A call's after-call step that failed and waits to run again.
class RetryInfo {
  const RetryInfo({required this.tries, required this.nextRunAt, required this.parked});

  /// Failed tries so far.
  final int tries;

  /// When it runs again on its own (ms since epoch); meaningless when [parked].
  final int nextRunAt;

  /// Waiting for the network to come back, not for a time.
  final bool parked;
}

class PersonDetail {
  const PersonDetail({required this.person, required this.calls, required this.promises, required this.notes});
  final PersonRow person;
  final List<CallRow> calls;
  final List<PromiseRow> promises;
  final List<NoteRow> notes;
}

/// A search hit for the Ask fallback and offline results.
class PassageHit {
  const PassageHit({
    required this.passage,
    required this.personName,
    required this.callStartedAt,
    required this.quote,
    required this.tStartMs,
  });
  final PassageRow passage;
  final String personName;
  final int callStartedAt;
  final String quote;
  final int tStartMs;
}

List<String> decodeStringList(Object? json) {
  if (json is! String || json.isEmpty) return const [];
  try {
    final v = jsonDecode(json);
    if (v is List) return [for (final s in v) s.toString()];
  } on FormatException {
    // A plain-text summary: one line per line.
    return json.split('\n').where((s) => s.trim().isNotEmpty).toList();
  }
  return const [];
}
