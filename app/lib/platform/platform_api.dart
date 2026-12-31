/// The contract between the app's screens (lib/features, lib/ui) and the
/// Android layer (lib/platform, lib/guard, lib/overlay, android/).
///
/// Screens only talk to [PlatformApi]. The Android implementation lives in
/// `android_platform_api.dart`; widget tests use [FakePlatformApi].
/// Add members only with a default implementation in [FakePlatformApi].
library;

import 'dart:async';
import 'dart:io';

import 'package:callsathi_core/calendar.dart' show CalendarAccess, DeviceCalendar, InMemoryCalendar;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show SkipPickResult;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../guard/call_audio.dart' show CallAudioState;
import '../guard/guard_protocol.dart' show GuardDemo, ReplayOutcome;

export '../guard/guard_protocol.dart' show GuardDemo, ReplayOutcome, replayReplyWait;

/// One row of the onboarding / settings permissions checklist (user story 4).
enum PermissionItem {
  phone('Phone and call log', 'See who is calling and fill gaps in Memory'),
  contacts('Contacts', 'Show names and pick Private people'),
  microphone('Microphone', 'Hear the other party on speaker during calls'),
  notifications('Notifications', 'Tell you when a call is ready'),

  /// Receive and read only: the OTP shield. Sending is [smsSend].
  sms('Read SMS', 'Warn you before you read out an OTP'),

  /// Asked only on the Emergency contact step.
  smsSend('Send SMS', 'Text your Emergency contact on a Likely scam'),
  audioFiles('Audio files', 'Find your dialer\'s call recordings'),
  callScreening('Call screening', 'See the number the moment a call starts'),
  overlay('Display over other apps', 'Show the Trust check during a call'),
  accessibility('Accessibility', 'Keep listening during calls (Android requires this)'),
  battery('Battery optimisation off', 'Keep protection running in the background'),

  /// No API reports it on vivo and iQOO: the User says it is on ([PlatformApi.confirmAutoStart]).
  autoStart('Auto-start', 'Remind you to turn it on after a restart (vivo, iQOO)');

  const PermissionItem(this.title, this.why);
  final String title;
  final String why;
}

enum PermissionStatusView { granted, denied, permanentlyDenied, restricted, unknown, notApplicable }

class ModelCheckResult {
  const ModelCheckResult({
    required this.modelId,
    required this.executionProvider,
    required this.msPerWindow,
    this.sha256,
    this.error,
    this.busy = false,
    this.downloadError,
    this.downloadNeedsWifi = false,
    this.downloadMegabytes = 356,
    this.xlsrTooSlowMs,
  });
  final String modelId;
  final String executionProvider;
  final int msPerWindow;
  final String? sha256;
  final String? error;

  /// True when the NPU was in use by a call, so the check did not run.
  final bool busy;

  /// The XLS-R download failed; the check ran on AASIST-L instead.
  final String? downloadError;

  /// XLS-R is waiting for Wi-Fi (the User has not allowed mobile data); the
  /// check ran on AASIST-L instead.
  final bool downloadNeedsWifi;

  /// Size of the model this phone downloads (`ModelDownload.megabytesFor`):
  /// 989 for the v0.4 NPU build, 635 for v0.4 int8.
  final int downloadMegabytes;

  /// XLS-R took this long a window (over 4 s), so AASIST-L runs.
  final int? xlsrTooSlowMs;
}

/// First-run model download progress (the model check step).
class ModelDownloadProgress {
  const ModelDownloadProgress({required this.receivedBytes, this.totalBytes});
  final int receivedBytes;
  final int? totalBytes;

  /// 0 to 1, or null when the server did not send a size.
  double? get fraction =>
      totalBytes == null || totalBytes == 0 ? null : (receivedBytes / totalBytes!).clamp(0.0, 1.0).toDouble();
}

/// What [PlatformApi.downloadVoiceModel] did: nothing was needed, it
/// downloaded, it waits for Wi-Fi, or it failed ([error], the download's own
/// message, shown through `modelDownloadProblem`).
class ModelFetchResult {
  const ModelFetchResult({required this.megabytes, this.needsWifi = false, this.error, this.downloaded = true});

  /// Size of the model this phone downloads (`ModelDownload.megabytesFor`):
  /// 989 for the v0.4 NPU build, 635 for v0.4 int8.
  final int megabytes;
  final bool needsWifi;
  final String? error;

  /// False when the model was already on the phone (or no download is
  /// configured) and nothing was fetched.
  final bool downloaded;
  bool get ok => !needsWifi && error == null;
}

class OnPhoneAiFacts {
  const OnPhoneAiFacts({
    required this.modelId,
    required this.executionProvider,
    this.sha256,
    this.msPerWindow,
    this.lastWindowMs,
    this.windowsToday = 0,
    this.vectorIndex,
    this.cipherVersion,
    this.xlsrTooSlowMs,
  });

  /// [modelId] and [executionProvider] before any model check or call window.
  static const notChecked = 'Not checked yet';

  final String modelId;
  final String executionProvider;
  final String? sha256;

  /// From the last model check.
  final int? msPerWindow;

  /// The last window a call ran (null before the first call).
  final int? lastWindowMs;
  final int windowsToday;

  /// XLS-R took this long a window (over 4 s), so AASIST-L runs.
  final int? xlsrTooSlowMs;

  /// `sqlite-vec` or `blob-scan` (Debug).
  final String? vectorIndex;
  final String? cipherVersion;
}

class RecordingCheckResult {
  const RecordingCheckResult({this.newestFileName, this.newestCreatedAtMs, this.folderUri, this.error});
  final String? newestFileName;
  final int? newestCreatedAtMs;
  final String? folderUri;
  final String? error;
}

/// The picked folder is on a volume CallSathi cannot read directly (a memory
/// card), so nothing was saved.
class RecordingFolderUnreadable implements Exception {
  const RecordingFolderUnreadable();
}

/// What the screens say when [RecordingFolderUnreadable] is thrown.
const unreadableFolderText =
    "CallSathi can't read folders on a memory card yet. Pick a folder on the phone's own storage.";

/// A short name for a picked recordings folder, from its SAF tree URI:
/// `.../tree/primary%3ARecordings%2FCall` -> `Recordings/Call`.
String recordingFolderLabel(String uri) {
  final u = Uri.tryParse(uri);
  if (u == null) return uri;
  final segs = u.pathSegments;
  final i = segs.indexOf('tree');
  if (i >= 0 && i + 1 < segs.length) {
    final docId = segs[i + 1];
    final colon = docId.indexOf(':');
    final rel = colon < 0 ? docId : docId.substring(colon + 1);
    return rel.isEmpty ? 'Phone storage' : rel;
  }
  return segs.isEmpty ? uri : segs.join('/');
}

abstract interface class PlatformApi {
  // --- Permissions checklist (live status) ---
  Future<Map<PermissionItem, PermissionStatusView>> permissionStatuses();
  Future<PermissionStatusView> request(PermissionItem item);

  /// Opens the guided "Allow restricted settings" screen for sideloaded APKs
  /// (Android 13+), i.e. this app's system settings page.
  Future<void> openRestrictedSettingsGuide();

  /// The User turned on auto-start on its settings page. Stored, since no
  /// API can read it back; [PermissionItem.autoStart] then shows as allowed.
  Future<void> confirmAutoStart();

  /// Whether the phone can give both voices with the speaker off.
  Future<CallAudioState> callAudioState();

  /// Opens the next step towards [CallAudioState.ready] and returns at once.
  Future<void> requestCallAudio();

  /// Opens the dialer's auto-record setting if the OEM exposes one.
  Future<void> openDialerRecordingSettings();

  // --- Retention ---
  /// On app open: asks the Guard to delete audio past its 30 days (the
  /// Guard writes call data, not the app). When the Guard is not running,
  /// a one-off background job does it.
  Future<void> requestRetentionSweep();

  // --- Local log (Debug) ---
  /// Writes the rotating local log into one file and returns its path, or
  /// null when nothing is logged yet.
  Future<String?> exportLog();

  // --- Call protection (the Guard foreground service) ---
  /// Starts the Guard service. Only callable while the app is visible.
  Future<bool> startProtection();
  Future<void> stopProtection();
  Stream<bool> get protectionRunning;

  /// What the User last chose: true after protection started, false after
  /// they turned it off, null before either. The app does not start it again
  /// by itself once the User turned it off.
  Future<bool?> protectionWanted();

  // --- Device ---
  /// Battery saver is on (PowerManager.isPowerSaveMode). False when it
  /// cannot be read. The pixel effects hold still while it is on.
  Future<bool> isPowerSaveMode();

  // --- Contacts (Private people picker) ---
  Future<List<SavedContactInfo>> savedContacts();

  /// The saved contact with this number, or null (no contact, or no
  /// Contacts permission). Read after "Save contact" to name the Person.
  Future<SavedContactInfo?> contactFor(String e164);

  // --- Recordings ---
  Future<RecordingCheckResult> findNewestRecording();

  /// One-time SAF folder pick for dialer recordings. Null if the User backed
  /// out. Throws [RecordingFolderUnreadable] for a folder CallSathi cannot
  /// read (a memory card); the earlier choice is kept then.
  Future<String?> pickRecordingsFolder();

  /// Forgets the picked folder: recordings are found automatically again.
  Future<void> clearRecordingsFolder();

  // --- On-phone AI ---
  /// Runs one VoiceGuard window on silence/noise and reports provider and ms.
  /// Downloads XLS-R first when a shared APK is configured for it and the
  /// file is missing, reporting [onDownloadProgress]; then times one window.
  /// The download waits for Wi-Fi unless [allowMobileData].
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  });
  Future<OnPhoneAiFacts> onPhoneAiFacts();

  /// Times one window on the model already on the phone, without any
  /// download: VoiceGuard Lite on a new phone, about a second (onboarding).
  Future<ModelCheckResult> runQuickModelCheck();

  /// Downloads the bigger voice model this phone uses (the NPU model or
  /// XLS-R int8) without running a check, so it can run in the background.
  /// Waits for Wi-Fi unless [allowMobileData]. Nothing to do when it is on
  /// the phone already or the build has no download configured.
  Future<ModelFetchResult> downloadVoiceModel({
    void Function(ModelDownloadProgress progress)? onProgress,
    bool allowMobileData = false,
  });

  // --- The phone's calendar ---
  /// The calendar provider on the phone (CalendarContract): "Add to Google
  /// Calendar" writes here and Google Calendar syncs it. Without the
  /// permission, [openCalendarDraft] is the fallback.
  DeviceCalendar get calendar;

  // --- Actions the User confirms (draft cards) ---
  Future<bool> openCalendarDraft({required String title, required DateTime start, DateTime? end, String? description});
  Future<bool> openWhatsApp({required String e164, required String text});
  Future<bool> openSms({required String e164, required String text});
  Future<bool> dial(String e164);

  /// A [proofClip] gets a neutral file name before the receiver sees it.
  Future<void> shareFile(String path, {String? text, bool proofClip = false});

  /// Opens the folder where the dialer keeps its own recordings (deletion notice).
  Future<void> openDialerRecordingsFolder();

  // --- Contacts the User saves ---
  /// Opens the system "new contact" screen with this name and number. The
  /// User saves it there; CallSathi never writes contacts itself.
  Future<bool> saveContact({required String name, required String e164});

  // --- "Pick the recording" ---
  /// The file-picker fallback for a Call in the "Pick the recording" state:
  /// the User picks an audio file by hand. Returns its path, or null if the
  /// User backed out. The screen offers [RecordingPickHooks.candidates] first.
  Future<String?> pickRecordingForCall(int callId);

  // --- Proof clips ---
  /// Cuts [startMs, endMs) of [sourcePath] into [outPath] without
  /// re-encoding. WAV is sliced in Dart; m4a/AAC and AMR/3gp go through
  /// Android's MediaExtractor + MediaMuxer. Use [proofClipExtension] for
  /// [outPath]. Returns [outPath], or null if the format cannot be cut.
  Future<String?> cutProofClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String outPath,
  });

  /// Where a Proof clip for [callId] goes (app-private audio folder).
  Future<String> proofClipPath({required int callId, required int clipId, required String sourcePath});

  // --- Guard messaging ---
  /// Debug: picks a WAV and asks the Guard to replay it as a call.
  Future<String?> pickReplayWav();

  /// Checks the WAV, sends `{type: replay, path, replayId}` to the Guard and
  /// waits for its `replayResult`.
  Future<ReplayOutcome> replayCall(String wavPath);

  /// Debug demo tools: asks the Guard to prepare or play a demo in its
  /// replay sandbox. [ReplayOutcome.started] means done.
  Future<ReplayOutcome> guardDemo(GuardDemo action);

  /// One event each time the Guard wrote to Memory (`memoryChanged`). The
  /// app re-reads its providers on each event.
  Stream<void> get memoryChanged;

  /// Every message the Guard sent to the app engine (`{type: ...}`), e.g.
  /// the in-call research suggestions (`researchSuggestion`, `researchOpen`).
  Stream<Map<String, Object?>> get guardMessages;
}

/// Container extension a Proof clip keeps, so it is cut without re-encoding:
/// WAV stays WAV, AMR goes into 3GPP, AAC and everything else into MPEG-4.
String proofClipExtension(String sourcePath) {
  final lower = sourcePath.toLowerCase();
  if (lower.endsWith('.wav')) return '.wav';
  if (lower.endsWith('.amr') || lower.endsWith('.awb') || lower.endsWith('.3gp')) return '.3gp';
  return '.m4a';
}

/// The core's "Pick the recording" steps (`AfterCallPipeline.candidatesForPick`,
/// `pickRecording` and `skipPick`) and "Try again" on a failed Call
/// (`AfterCallPipeline.retryFailed`). Defaults do nothing; the data layer
/// overrides [recordingPickHooksProvider] to connect them.
class RecordingPickHooks {
  const RecordingPickHooks({this.candidates, this.onPicked, this.onSkip, this.tryAgain});

  /// Files that could be this Call's recording. Null or empty: file picker only.
  final Future<List<RecordingCandidate>> Function(int callId)? candidates;

  /// The User chose [chosen] (a candidate, or `file:<path>` from the picker).
  /// False when the core refused it (the file is another Call's, or another
  /// pick won). Returns once the pick is saved, not after the queue ran.
  final Future<bool> Function(int callId, RecordingCandidate chosen)? onPicked;

  /// The User has no recording to pick: the Call keeps its own live capture
  /// if it has one, else only its details (`AfterCallPipeline.skipPick`).
  /// Returns what the core did, once it is saved.
  final Future<SkipPickResult> Function(int callId)? onSkip;

  /// "Try again" on a failed Call, or "Try again now" on one waiting to try
  /// a step again. False when there is nothing to try again from (no
  /// transcript and no audio).
  final Future<bool> Function(int callId)? tryAgain;
}

/// A file the User picked by hand, as a candidate for [RecordingPickHooks.onPicked].
RecordingCandidate pickedFileCandidate(String path) {
  var size = 0;
  var modified = DateTime.now().millisecondsSinceEpoch;
  try {
    final st = File(path).statSync();
    if (st.type != FileSystemEntityType.notFound) {
      size = st.size;
      modified = st.modified.millisecondsSinceEpoch;
    }
  } on FileSystemException {
    // Keep the defaults; the core checks the file when it attaches it.
  }
  return RecordingCandidate(
    uri: 'file:$path',
    // Without the prefix a copied pick gets, so its own name is compared.
    displayName: path.split('/').last.replaceFirst(RegExp(r'^cs_pick_\d+_'), ''),
    durationMs: 0,
    sizeBytes: size,
    createdAtMs: modified,
  );
}

final recordingPickHooksProvider = Provider<RecordingPickHooks>((ref) => const RecordingPickHooks());

/// Overridden in `main()` with the Android implementation.
final platformApiProvider = Provider<PlatformApi>((ref) => FakePlatformApi());

/// In-memory implementation for widget tests and desktop previews.
class FakePlatformApi implements PlatformApi {
  final Map<PermissionItem, PermissionStatusView> statuses = {
    for (final p in PermissionItem.values) p: PermissionStatusView.denied,
  };
  bool running = false;

  /// Numbers passed to [dial], oldest first.
  final List<String> dialed = [];

  @override
  Future<Map<PermissionItem, PermissionStatusView>> permissionStatuses() async => Map.of(statuses);

  @override
  Future<PermissionStatusView> request(PermissionItem item) async {
    // As on vivo and iQOO: opening the auto-start page tells nothing back.
    if (item == PermissionItem.autoStart && statuses[item] == PermissionStatusView.unknown) {
      return PermissionStatusView.unknown;
    }
    return statuses[item] = PermissionStatusView.granted;
  }

  @override
  Future<void> confirmAutoStart() async => statuses[PermissionItem.autoStart] = PermissionStatusView.granted;

  @override
  Future<void> openRestrictedSettingsGuide() async {}

  CallAudioState callAudio = CallAudioState.notInstalled;

  /// Times [requestCallAudio] was called.
  int callAudioRequests = 0;

  @override
  Future<CallAudioState> callAudioState() async => callAudio;

  @override
  Future<void> requestCallAudio() async => callAudioRequests++;

  /// Times [requestRetentionSweep] was called.
  int retentionSweepRequests = 0;

  @override
  Future<void> requestRetentionSweep() async => retentionSweepRequests++;

  /// What [exportLog] returns.
  String? exportedLogPath = '/sample/callsathi-log.txt';

  @override
  Future<String?> exportLog() async => exportedLogPath;

  @override
  Future<void> openDialerRecordingSettings() async {}

  /// The User's last on or off choice ([protectionWanted]).
  bool? wanted;

  /// False plays a phone where protection cannot start (no Microphone).
  bool canStart = true;

  @override
  Future<bool> startProtection() async {
    if (!canStart) return false;
    wanted = true;
    return running = true;
  }

  @override
  Future<void> stopProtection() async {
    wanted = false;
    running = false;
  }

  @override
  Future<bool?> protectionWanted() async => wanted;

  /// Battery saver, for tests of the motion gate.
  bool powerSave = false;

  @override
  Future<bool> isPowerSaveMode() async => powerSave;

  @override
  Stream<bool> get protectionRunning => Stream.value(running);

  @override
  Future<List<SavedContactInfo>> savedContacts() async => const [
    SavedContactInfo(lookupKey: 'mum', displayName: 'Mummy', numbersE164: ['+919800000001'], starred: true),
    SavedContactInfo(lookupKey: 'mehta', displayName: 'Mehta ji', numbersE164: ['+919800000002']),
  ];

  @override
  Future<RecordingCheckResult> findNewestRecording() async =>
      const RecordingCheckResult(newestFileName: 'Call recording Raju_241203.m4a');

  /// What [pickRecordingsFolder] returns; null plays a folder on a memory card.
  String? pickedFolder = 'content://sample/Recordings/Call';

  @override
  Future<String?> pickRecordingsFolder() async => pickedFolder ?? (throw const RecordingFolderUnreadable());

  /// Times [clearRecordingsFolder] was called.
  int folderClears = 0;

  @override
  Future<void> clearRecordingsFolder() async => folderClears++;

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async => const ModelCheckResult(modelId: 'aasist-l-indic-v0.1', executionProvider: 'CPU', msPerWindow: 42);

  /// What the On-phone AI screen reads.
  OnPhoneAiFacts aiFacts = const OnPhoneAiFacts(
    modelId: 'aasist-l-indic-v0.1',
    executionProvider: 'CPU',
    msPerWindow: 42,
  );

  @override
  Future<OnPhoneAiFacts> onPhoneAiFacts() async => aiFacts;

  /// Times [runQuickModelCheck] was called.
  int quickChecks = 0;

  /// The same result as [runModelCheck], so a test that overrides it sees it here too.
  @override
  Future<ModelCheckResult> runQuickModelCheck() {
    quickChecks++;
    return runModelCheck();
  }

  /// What [downloadVoiceModel] returns; each call is counted in [downloads]
  /// with the mobile-data choice it was given.
  ModelFetchResult fetchResult = const ModelFetchResult(megabytes: 356);
  final List<bool> downloads = [];

  @override
  Future<ModelFetchResult> downloadVoiceModel({
    void Function(ModelDownloadProgress progress)? onProgress,
    bool allowMobileData = false,
  }) async {
    downloads.add(allowMobileData);
    return fetchResult;
  }

  /// The phone's calendar, held in memory. Unavailable by default, as on a
  /// phone with no calendar provider: "Add to calendar" opens the draft.
  /// Tests set [InMemoryCalendar.state] to granted or denied.
  @override
  final InMemoryCalendar calendar = InMemoryCalendar(state: CalendarAccess.unavailable, grantOnRequest: false);

  /// Calendar composers opened, oldest first.
  final List<({String title, DateTime start, DateTime? end})> calendarDrafts = [];

  /// False plays a phone with no calendar app.
  bool calendarOpens = true;

  @override
  Future<bool> openCalendarDraft({
    required String title,
    required DateTime start,
    DateTime? end,
    String? description,
  }) async {
    if (!calendarOpens) return false;
    calendarDrafts.add((title: title, start: start, end: end));
    return true;
  }

  /// Messages opened in WhatsApp or SMS, oldest first.
  final List<({String channel, String e164, String text})> messages = [];

  @override
  Future<bool> openWhatsApp({required String e164, required String text}) async {
    messages.add((channel: 'whatsapp', e164: e164, text: text));
    return true;
  }

  @override
  Future<bool> openSms({required String e164, required String text}) async {
    messages.add((channel: 'sms', e164: e164, text: text));
    return true;
  }

  @override
  Future<bool> dial(String e164) async {
    dialed.add(e164);
    return true;
  }

  /// Paths passed to [shareFile], oldest first.
  List<String> get sharedFiles => [for (final share in shares) share.path];

  /// Every [shareFile] call, oldest first.
  final List<({String path, String? text, bool proofClip})> shares = [];

  @override
  Future<void> shareFile(String path, {String? text, bool proofClip = false}) async {
    shares.add((path: path, text: text, proofClip: proofClip));
  }

  /// Times [openDialerRecordingsFolder] was called.
  int dialerFolderOpens = 0;

  @override
  Future<void> openDialerRecordingsFolder() async => dialerFolderOpens++;

  final List<(String, String)> savedContactRequests = [];

  @override
  Future<bool> saveContact({required String name, required String e164}) async {
    savedContactRequests.add((name, e164));
    return true;
  }

  @override
  Future<SavedContactInfo?> contactFor(String e164) async {
    for (final c in await savedContacts()) {
      if (c.numbersE164.contains(e164)) return c;
    }
    // As if the User pressed Save in Contacts.
    for (final (name, number) in savedContactRequests.reversed) {
      if (number == e164) return SavedContactInfo(lookupKey: 'saved-$number', displayName: name, numbersE164: [number]);
    }
    return null;
  }

  String? pickedRecordingPath = '/sample/Call recording Raju_241203.m4a';

  @override
  Future<String?> pickRecordingForCall(int callId) async => pickedRecordingPath;

  final List<(String, int, int, String)> cuts = [];

  @override
  Future<String?> cutProofClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String outPath,
  }) async {
    cuts.add((sourcePath, startMs, endMs, outPath));
    return outPath;
  }

  @override
  Future<String> proofClipPath({required int callId, required int clipId, required String sourcePath}) async =>
      '/sample/proof/call${callId}_clip$clipId${proofClipExtension(sourcePath)}';

  @override
  Future<String?> pickReplayWav() async => '/sample/replay.wav';

  final List<String> replays = [];

  /// What [replayCall] answers.
  ReplayOutcome replayOutcome = ReplayOutcome.started;

  @override
  Future<ReplayOutcome> replayCall(String wavPath) async {
    replays.add(wavPath);
    return replayOutcome;
  }

  final List<GuardDemo> demos = [];

  @override
  Future<ReplayOutcome> guardDemo(GuardDemo action) async {
    demos.add(action);
    return replayOutcome;
  }

  /// Tests add to this to simulate the Guard writing to Memory.
  final StreamController<void> memoryChangedController = StreamController<void>.broadcast();

  @override
  Stream<void> get memoryChanged => memoryChangedController.stream;

  final StreamController<Map<String, Object?>> guardMessagesController =
      StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<Map<String, Object?>> get guardMessages => guardMessagesController.stream;
}
