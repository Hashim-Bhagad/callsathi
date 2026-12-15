/// Shared enums. Wire names (the `wire` getters) are what goes into SQLite
/// and across isolate ports, so they must never change once shipped.
library;

enum CallDirection {
  incoming('in'),
  outgoing('out'),
  missed('missed');

  const CallDirection(this.wire);
  final String wire;

  static CallDirection fromWire(String v) =>
      values.firstWhere((e) => e.wire == v, orElse: () => throw ArgumentError.value(v, 'CallDirection'));
}

/// The Trust level shown to the User.
///
/// `checking` is a display state only (not enough evidence yet). When a call
/// ends while still `checking` or `notChecked`, the stored level is `unchecked`.
enum TrustLevel {
  checking('checking', 0),
  notChecked('unchecked', 0),
  looksReal('looks_real', 1),
  beCareful('be_careful', 2),
  likelyScam('likely_scam', 3);

  const TrustLevel(this.wire, this.rank);
  final String wire;

  /// Severity rank. Within one call the level only rises (FINAL_PLAN 6.3),
  /// except for the two documented ways down.
  final int rank;

  /// What gets stored in `call.trust_level` (CHECK looks_real|be_careful|likely_scam|unchecked).
  String get dbValue => switch (this) {
        TrustLevel.checking || TrustLevel.notChecked => 'unchecked',
        _ => wire,
      };

  static TrustLevel fromWire(String v) => switch (v) {
        'checking' => TrustLevel.checking,
        'unchecked' => TrustLevel.notChecked,
        'looks_real' => TrustLevel.looksReal,
        'be_careful' => TrustLevel.beCareful,
        'likely_scam' => TrustLevel.likelyScam,
        _ => throw ArgumentError.value(v, 'TrustLevel'),
      };

  /// The words shown next to the icon. Never "fake".
  String get label => switch (this) {
        TrustLevel.checking => 'Checking',
        TrustLevel.notChecked => 'Not checked',
        TrustLevel.looksReal => 'Looks real',
        TrustLevel.beCareful => 'Be careful',
        TrustLevel.likelyScam => 'Likely scam',
      };
}

/// Per-call voice state from VoiceGuard windows (k of n, never one window).
enum VoiceState {
  unknown('unknown'),
  human('human'),
  unsure('unsure'),
  ai('ai');

  const VoiceState(this.wire);
  final String wire;

  static VoiceState fromWire(String v) =>
      values.firstWhere((e) => e.wire == v, orElse: () => VoiceState.unknown);
}

/// Who is on the other end, as far as the brain knows at ring time.
enum PartyKind {
  /// Has an address-book entry.
  savedContact('saved'),

  /// No address-book entry (seen before or brand new).
  unsavedPerson('unsaved'),

  /// Excluded by the User. The brain stops completely for these.
  privatePerson('private');

  const PartyKind(this.wire);
  final String wire;

  static PartyKind fromWire(String v) => values.firstWhere((e) => e.wire == v);
}

enum OwedBy {
  user('user'),
  other('other');

  const OwedBy(this.wire);
  final String wire;
  static OwedBy fromWire(String v) => values.firstWhere((e) => e.wire == v);
}

enum EntityKind {
  amount,
  quantity,
  date,
  place,
  phone,
  role,
  org,
  item,
  name;

  // `name` is also one of the values, so use the Enum extension explicitly.
  String get wire => EnumName(this).name;
  static EntityKind fromWire(String v) => values.firstWhere((e) => e.wire == v);
}

/// Call processing state shown on each Call (user story 51).
enum IngestState {
  awaitingRecording('awaiting_recording', 'Awaiting recording'),
  needsRecordingPick('needs_pick', 'Pick the recording'),
  queuedOffline('queued_offline', 'Queued offline'),
  transcribing('transcribing', 'Transcribing'),
  digesting('digesting', 'Transcribing'),
  indexed('indexed', 'Indexed'),
  metadataOnly('metadata_only', 'No recording'),
  needsReprocessing('needs_reprocessing', 'Needs reprocessing'),
  failed('failed', 'Failed');

  const IngestState(this.wire, this.label);
  final String wire;
  final String label;
  static IngestState fromWire(String v) =>
      values.firstWhere((e) => e.wire == v, orElse: () => IngestState.failed);
}

enum AudioSource {
  dialer('dialer'),
  liveCapture('live_capture'),
  none('none');

  const AudioSource(this.wire);
  final String wire;
  static AudioSource fromWire(String v) => values.firstWhere((e) => e.wire == v);
}
