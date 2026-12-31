import 'dart:async';
import 'dart:io';

import 'package:add_2_calendar/add_2_calendar.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:app_settings/app_settings.dart';
import 'package:callsathi_core/brain.dart' show replayPcm;
import 'package:callsathi_core/calendar.dart' show DeviceCalendar;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../guard/background_jobs.dart';
import '../guard/call_audio.dart';
import '../guard/guard_protocol.dart';
import '../guard/guard_service.dart';
import 'audio_clip.dart';
import 'adapters/contacts_source.dart';
import 'adapters/device_calendar_channel.dart';
import 'adapters/recording_source.dart';
import 'accessibility_channel.dart';
import 'build_variant.dart';
import 'adapters/npu_voiceguard_engine.dart';
import 'adapters/voiceguard_engine.dart';
import 'local_log.dart';
import 'model_check.dart';
import 'model_download.dart';
import 'model_files.dart';
import 'phone_numbers.dart' show dialForm;
import 'platform_api.dart';
import 'screening_channel.dart';
import 'audio_vault.dart';

/// [PlatformApi] on Android, built from standard plugins. Runs in the app
/// engine only (several members need the Activity).
class AndroidPlatformApi implements PlatformApi {
  AndroidPlatformApi({
    DeviceContactsSource? contacts,
    DeviceRecordingSource? recordings,
    SharedPreferencesAsync? prefs,
    this.storeInfo,
    this.vectorIndexName,
  }) : _contacts = contacts ?? DeviceContactsSource(),
       _recordings = recordings ?? DeviceRecordingSource(),
       _prefs = prefs ?? SharedPreferencesAsync();

  final DeviceContactsSource _contacts;
  final DeviceRecordingSource _recordings;
  final SharedPreferencesAsync _prefs;

  /// Optional: the app engine's Memory facts, for the On-phone AI screen.
  final StoreInfo? Function()? storeInfo;

  /// Optional: `sqlite-vec` or `blob-scan`, whichever the core chose at startup.
  final String? Function()? vectorIndexName;

  // ---------------------------------------------------------------------------
  // Permissions checklist
  // ---------------------------------------------------------------------------

  @override
  Future<Map<PermissionItem, PermissionStatusView>> permissionStatuses() async => {
    for (final item in PermissionItem.values) item: await _status(item),
  };

  Future<PermissionStatusView> _status(PermissionItem item) async {
    // Not in the download APK's manifest: nothing to read or ask for.
    if (BuildVariant.current.missingPermissions.contains(item)) return PermissionStatusView.notApplicable;
    try {
      return switch (item) {
        PermissionItem.phone => await _runtimeStatus(item, Permission.phone),
        PermissionItem.contacts => await _runtimeStatus(item, Permission.contacts),
        PermissionItem.microphone => await _runtimeStatus(item, Permission.microphone),
        PermissionItem.notifications => await _runtimeStatus(item, Permission.notification),
        PermissionItem.sms => await _smsStatus('read'),
        PermissionItem.smsSend => await _smsStatus('send'),
        PermissionItem.audioFiles => await _runtimeStatus(item, await _audioPermission()),
        PermissionItem.callScreening => await _screeningStatus(),
        PermissionItem.overlay => _map(await Permission.systemAlertWindow.status),
        PermissionItem.accessibility =>
          await AccessibilityChannel.isEnabled() ? PermissionStatusView.granted : PermissionStatusView.denied,
        PermissionItem.battery => _map(await Permission.ignoreBatteryOptimizations.status),
        // No API reports OEM auto-start; on vivo and iQOO the User says it is on.
        PermissionItem.autoStart =>
          !await _isVivoFamily()
              ? PermissionStatusView.notApplicable
              : await _prefs.getBool(autoStartConfirmedPrefKey) == true
              ? PermissionStatusView.granted
              : PermissionStatusView.unknown,
      };
    } on Exception {
      return PermissionStatusView.unknown;
    }
  }

  /// Set once the User says auto-start is on (no API can read it back).
  static const autoStartConfirmedPrefKey = 'auto_start_confirmed';

  @override
  Future<void> confirmAutoStart() => _prefs.setBool(autoStartConfirmedPrefKey, true);

  static const _smsChannel = MethodChannel('callsathi/sms_permissions');

  /// Android never says "refused for good". It is so when a request ends with
  /// no grant and no rationale, and Android had a rationale before it (the
  /// second "Don't allow") or the request before it ended the same way (a
  /// sideloaded app gets no dialog at all). Once only can be a dialog closed
  /// with Back: `asked` remembers that one, `refused` the rest.
  static String _smsAskedKey(String use) => 'sms_permission_asked_$use';
  static String _smsRefusedKey(String use) => 'sms_permission_refused_$use';

  /// `read` is RECEIVE_SMS + READ_SMS (OTP shield), `send` is SEND_SMS
  /// (Emergency contact). MainActivity answers both.
  Future<PermissionStatusView> _smsStatus(String use) async {
    final r = await _smsChannel.invokeMapMethod<String, bool>('status', {'use': use});
    if (r?['granted'] == true) {
      for (final key in [_smsAskedKey(use), _smsRefusedKey(use)]) {
        if (await _prefs.getBool(key) ?? false) await _prefs.remove(key);
      }
      return PermissionStatusView.granted;
    }
    final refused = await _prefs.getBool(_smsRefusedKey(use)) ?? false;
    return refused && r?['rationale'] != true ? PermissionStatusView.permanentlyDenied : PermissionStatusView.denied;
  }

  Future<PermissionStatusView> _requestSms(PermissionItem item, String use) async {
    if (await _status(item) == PermissionStatusView.permanentlyDenied) {
      await openAppSettings();
      return _status(item);
    }
    try {
      final before = await _smsChannel.invokeMapMethod<String, bool>('status', {'use': use});
      final after = await _smsChannel.invokeMapMethod<String, bool>('request', {'use': use});
      if (after?['rationale'] == true) {
        await _prefs.remove(_smsAskedKey(use));
      } else if (after != null && after['granted'] != true) {
        final again = before?['rationale'] == true || (await _prefs.getBool(_smsAskedKey(use)) ?? false);
        await _prefs.setBool(again ? _smsRefusedKey(use) : _smsAskedKey(use), true);
      }
    } on PlatformException {
      // Status below says what happened.
    }
    return _status(item);
  }

  Future<PermissionStatusView> _screeningStatus() async {
    if (!await ScreeningChannel.isRoleAvailable()) return PermissionStatusView.notApplicable;
    return await ScreeningChannel.isRoleHeld() ? PermissionStatusView.granted : PermissionStatusView.denied;
  }

  int? _sdkInt;
  Future<int> _sdk() async => _sdkInt ??= (await DeviceInfoPlugin().androidInfo).version.sdkInt;

  /// Audio files are READ_MEDIA_AUDIO on Android 13+, and READ_EXTERNAL_STORAGE
  /// (the storage group) on Android 10 to 12. The audio group is empty there:
  /// it reports denied and never shows a dialog.
  Future<Permission> _audioPermission() async => await _sdk() >= 33 ? Permission.audio : Permission.storage;

  static PermissionStatusView _map(PermissionStatus s) => switch (s) {
    PermissionStatus.granted ||
    PermissionStatus.limited ||
    PermissionStatus.provisional => PermissionStatusView.granted,
    PermissionStatus.denied => PermissionStatusView.denied,
    PermissionStatus.permanentlyDenied => PermissionStatusView.permanentlyDenied,
    PermissionStatus.restricted => PermissionStatusView.restricted,
  };

  static String _refusedKey(PermissionItem item) => 'permission_refused_${item.name}';

  /// On Android only a request can say "refused for good", never a status
  /// read, so [request] keeps that answer until the permission is granted.
  Future<PermissionStatusView> _runtimeStatus(PermissionItem item, Permission runtime) async {
    final s = _map(await runtime.status);
    final refused = await _prefs.getBool(_refusedKey(item)) ?? false;
    if (s == PermissionStatusView.granted && refused) await _prefs.remove(_refusedKey(item));
    if (s != PermissionStatusView.denied) return s;
    // Before Android 13 there is no dialog for notifications, only Settings.
    return refused || (item == PermissionItem.notifications && await _sdk() < 33) ? PermissionStatusView.permanentlyDenied : s;
  }

  @override
  Future<PermissionStatusView> request(PermissionItem item) async {
    if (BuildVariant.current.missingPermissions.contains(item)) return PermissionStatusView.notApplicable;
    final Permission? runtime = switch (item) {
      PermissionItem.phone => Permission.phone,
      PermissionItem.contacts => Permission.contacts,
      PermissionItem.microphone => Permission.microphone,
      PermissionItem.notifications => Permission.notification,
      PermissionItem.audioFiles => await _audioPermission(),
      PermissionItem.overlay => Permission.systemAlertWindow,
      PermissionItem.battery => Permission.ignoreBatteryOptimizations,
      _ => null,
    };
    if (runtime != null) {
      if (await _runtimeStatus(item, runtime) == PermissionStatusView.permanentlyDenied) {
        await openAppSettings();
        return _status(item);
      }
      if (await runtime.request() == PermissionStatus.permanentlyDenied) await _prefs.setBool(_refusedKey(item), true);
      return _status(item);
    }
    switch (item) {
      case PermissionItem.sms:
        return _requestSms(item, 'read');
      case PermissionItem.smsSend:
        return _requestSms(item, 'send');
      case PermissionItem.callScreening:
        await ScreeningChannel.requestRole();
      case PermissionItem.accessibility:
        // Opens Settings > Accessibility. A sideloaded APK may first need
        // "Allow restricted settings" (openRestrictedSettingsGuide).
        await AccessibilityChannel.openSettings();
      case PermissionItem.autoStart:
        await _openAutoStartSettings();
      default:
        break;
    }
    return _status(item);
  }

  @override
  Future<void> openRestrictedSettingsGuide() =>
      // This app's App info page; "Allow restricted settings" is in its ⋮ menu (Android 13+).
      AppSettings.openAppSettings(type: AppSettingsType.settings);

  @override
  Future<CallAudioState> callAudioState() async => (await CallAudio.status()).state;

  @override
  Future<void> requestCallAudio() => CallAudio.requestAccess();

  /// vivo / iQOO auto-start pages [verify on device: OriginOS moves these].
  Future<void> _openAutoStartSettings() async {
    const candidates = [
      ('com.vivo.permissionmanager', 'com.vivo.permissionmanager.activity.BgStartUpManagerActivity'),
      ('com.iqoo.secure', 'com.iqoo.secure.ui.phoneoptimize.BgStartUpManager'),
      ('com.iqoo.secure', 'com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity'),
    ];
    for (final (pkg, cls) in candidates) {
      if (await _tryLaunch(AndroidIntent(package: pkg, componentName: cls))) return;
    }
    await AppSettings.openAppSettings(type: AppSettingsType.settings);
  }

  Future<bool> _isVivoFamily() async {
    final info = await DeviceInfoPlugin().androidInfo;
    final m = '${info.manufacturer} ${info.brand}'.toLowerCase();
    return m.contains('vivo') || m.contains('iqoo');
  }

  @override
  Future<void> requestRetentionSweep() async {
    if (await GuardService.isRunning()) {
      GuardService.send({GuardMsg.type: GuardMsg.sweepRetention});
    } else {
      await BackgroundJobs.sweepSoon();
    }
  }

  @override
  Future<String?> exportLog() => LocalLog.export();

  @override
  Future<void> openDialerRecordingSettings() async {
    // OEM dialer call-settings screens [verify on device]. Falls back to the
    // dialer itself, where the User opens Settings > Call recording.
    const candidates = [
      ('com.android.incallui', 'com.android.incallui.record.CallRecordSetting'), // vivo / iQOO (OriginOS)
      ('com.samsung.android.dialer', 'com.samsung.android.dialer.settings.CallRecordingSettingsActivity'),
      ('com.google.android.dialer', 'com.android.dialer.app.settings.DialerSettingsActivity'),
    ];
    for (final (pkg, cls) in candidates) {
      if (await _tryLaunch(AndroidIntent(package: pkg, componentName: cls))) return;
    }
    await _tryLaunch(const AndroidIntent(action: 'android.intent.action.DIAL'));
  }

  static const _storageRoot = '/storage/emulated/0';

  /// The dialer's recordings folder under [root], as a path below it: the one
  /// the User picked, else the first usual place that is there. Android opens
  /// the Files app for a folder that does not exist too, so look first. Null
  /// when none is there.
  @visibleForTesting
  static String? dialerFolder(String? picked, {String root = _storageRoot}) {
    const usual = ['Recordings/Call', 'Record/Call', 'Recordings/Record/Call', 'Music/Recordings/Call Recordings'];
    final own = picked != null && picked.startsWith('$root/') ? picked.substring(root.length + 1) : null;
    for (final f in [?own, ...usual]) {
      if (Directory('$root/$f').existsSync()) return f;
    }
    return null;
  }

  @override
  Future<void> openDialerRecordingsFolder() async {
    final f = dialerFolder(await _prefs.getString(DeviceRecordingSource.folderPrefKey));
    if (f != null) {
      final uri = 'content://com.android.externalstorage.documents/document/primary%3A${Uri.encodeComponent(f)}';
      if (await _tryLaunch(
        AndroidIntent(action: 'android.intent.action.VIEW', data: uri, type: 'vnd.android.document/directory'),
      )) {
        return;
      }
    }
    await _tryLaunch(
      const AndroidIntent(
        action: 'android.intent.action.VIEW',
        data: 'content://com.android.externalstorage.documents/root/primary',
        type: 'vnd.android.document/root',
      ),
    );
  }

  Future<bool> _tryLaunch(AndroidIntent intent) async {
    try {
      if (await intent.canResolveActivity() != true) return false;
      await intent.launch();
      return true;
    } on Exception {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Call protection
  // ---------------------------------------------------------------------------

  @override
  Future<bool> startProtection() => GuardService.start();

  @override
  Future<void> stopProtection() => GuardService.stop();

  @override
  Stream<bool> get protectionRunning => GuardService.watch();

  @override
  Future<bool?> protectionWanted() => _prefs.getBool(GuardService.wantedPrefKey);

  /// MainActivity answers `isPowerSaveMode` (app engine only).
  static const _deviceChannel = MethodChannel('callsathi/device');

  @override
  Future<bool> isPowerSaveMode() => readPowerSaveMode();

  /// [isPowerSaveMode] before the app is built (the launch intro decides
  /// before the first frame).
  static Future<bool> readPowerSaveMode() async {
    try {
      return await _deviceChannel.invokeMethod<bool>('isPowerSaveMode') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Contacts and recordings
  // ---------------------------------------------------------------------------

  @override
  Future<List<SavedContactInfo>> savedContacts() async {
    if (!await Permission.contacts.isGranted) return const [];
    final all = await _contacts.all();
    all.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    return all;
  }

  @override
  Future<SavedContactInfo?> contactFor(String e164) async {
    if (!await Permission.contacts.isGranted) return null;
    try {
      return await _contacts.lookupByNumber(e164);
    } on Object {
      return null;
    }
  }

  @override
  Future<RecordingCheckResult> findNewestRecording() async {
    final folder =
        await _prefs.getString(DeviceRecordingSource.folderUriPrefKey) ??
        await _prefs.getString(DeviceRecordingSource.folderPrefKey);
    try {
      final newest = await _recordings.newest();
      if (newest == null) {
        return RecordingCheckResult(folderUri: folder, error: 'No call recordings found in the last 30 days');
      }
      return RecordingCheckResult(
        newestFileName: newest.displayName,
        newestCreatedAtMs: newest.createdAtMs,
        folderUri: folder,
      );
    } on Exception {
      return RecordingCheckResult(
        folderUri: folder,
        error: "Couldn't check your recordings. Allow Audio files in Permissions, or pick the folder.",
      );
    }
  }

  /// SAF folder pick. Returns the tree URI and stores it with the matching
  /// file path, which RecordingSource reads directly (audio files are
  /// readable with READ_MEDIA_AUDIO). Other volumes (a memory card) have no
  /// such path, so they are refused with [RecordingFolderUnreadable] until
  /// SAF document listing exists.
  @override
  Future<String?> pickRecordingsFolder() async {
    final uri = await FilePicker.pickDirectory(dialogTitle: 'Pick your call recordings folder');
    if (uri == null) return null;
    // Only folders on the phone's own storage can be read directly; saving a
    // memory-card pick would claim a folder that is never searched.
    final path = treeUriToPath(uri);
    if (path == null) throw const RecordingFolderUnreadable();
    await _prefs.setString(DeviceRecordingSource.folderUriPrefKey, uri.toString());
    await _prefs.setString(DeviceRecordingSource.folderPrefKey, path);
    return uri.toString();
  }

  @override
  Future<void> clearRecordingsFolder() async {
    await _prefs.remove(DeviceRecordingSource.folderUriPrefKey);
    await _prefs.remove(DeviceRecordingSource.folderPrefKey);
  }

  /// `content://com.android.externalstorage.documents/tree/primary%3ARecordings%2FCall`
  /// -> `/storage/emulated/0/Recordings/Call`. Null for other volumes.
  static String? treeUriToPath(Uri uri) {
    if (uri.scheme == 'file') return uri.toFilePath();
    if (uri.authority != 'com.android.externalstorage.documents') return null;
    final segs = uri.pathSegments;
    final i = segs.indexOf('tree');
    if (i < 0 || i + 1 >= segs.length) return null;
    final docId = segs[i + 1]; // already decoded: "primary:Recordings/Call"
    final colon = docId.indexOf(':');
    if (colon < 0 || docId.substring(0, colon) != 'primary') return null;
    final rel = docId.substring(colon + 1);
    return rel.isEmpty ? '/storage/emulated/0' : '/storage/emulated/0/$rel';
  }

  // ---------------------------------------------------------------------------
  // On-phone AI
  // ---------------------------------------------------------------------------

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) => runVoiceModelCheck(
    plan: NpuPlan.decide,
    fetch: ({required npu, required allowMobileData, onProgress}) async {
      await ModelDownload.ensureDefault(npu: npu, onProgress: onProgress, allowMobileData: allowMobileData);
    },
    // Its noise windows are counted but are not a call's "Last window".
    createEngine: () => VoiceGuardChooser.device(recordLastWindow: false),
    allowMobileData: allowMobileData,
    onProgress: onDownloadProgress,
    saveFacts: OnnxVoiceGuardEngine.saveLastCheck,
    // App-private copies only; a model pushed to external storage stays.
    // Both NPU models: a remembered failure turns off the NPU for both.
    deleteNpuModel: () async {
      for (final dir in [await ModelFiles.pairV04NpuDir(), await ModelFiles.npuDir()]) {
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    },
  );

  @override
  Future<ModelCheckResult> runQuickModelCheck() => runVoiceModelCheck(
    plan: NpuPlan.decide,
    // No download: the check runs on what is on the phone (Lite on a new one).
    fetch: ({required npu, required allowMobileData, onProgress}) async {},
    createEngine: () => VoiceGuardChooser.device(recordLastWindow: false),
    allowMobileData: false,
    saveFacts: OnnxVoiceGuardEngine.saveLastCheck,
  );

  @override
  Future<ModelFetchResult> downloadVoiceModel({
    void Function(ModelDownloadProgress progress)? onProgress,
    bool allowMobileData = false,
  }) => fetchVoiceModel(
    plan: NpuPlan.decide,
    fetch: ({required npu, required allowMobileData, onProgress}) async =>
        (await ModelDownload.ensureDefault(npu: npu, onProgress: onProgress, allowMobileData: allowMobileData)) != null,
    allowMobileData: allowMobileData,
    onProgress: onProgress,
  );

  @override
  Future<OnPhoneAiFacts> onPhoneAiFacts() async => mergeOnPhoneAiFacts(
    last: await OnnxVoiceGuardEngine.lastCheck(),
    window: await WindowCounter.lastWindow(),
    windowsToday: await OnnxVoiceGuardEngine.windowsToday(),
    vectorIndex: vectorIndexName?.call(),
    cipherVersion: storeInfo?.call()?.cipherVersion,
  );

  // ---------------------------------------------------------------------------
  // Draft actions the User confirms
  // ---------------------------------------------------------------------------

  @override
  final DeviceCalendar calendar = const ChannelDeviceCalendar();

  @override
  Future<bool> openCalendarDraft({
    required String title,
    required DateTime start,
    DateTime? end,
    String? description,
  }) => Add2Calendar.addEvent2Cal(
    Event(
      title: title,
      description: description,
      startDate: start,
      endDate: end ?? start.add(const Duration(minutes: 30)),
    ),
  );

  /// The `wa.me` link for [e164] with [text] percent-encoded and line breaks
  /// normalised to LF (`%0A`).
  static Uri whatsAppUri({required String e164, required String text}) {
    final digits = e164.replaceAll(RegExp(r'\D'), '');
    final body = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return Uri.parse('https://wa.me/$digits?text=${Uri.encodeComponent(body)}');
  }

  @override
  Future<bool> openWhatsApp({required String e164, required String text}) =>
      _launch(whatsAppUri(e164: e164, text: text));

  @override
  Future<bool> openSms({required String e164, required String text}) =>
      _launch(Uri.parse('sms:${Uri.encodeComponent(e164)}?body=${Uri.encodeComponent(text)}'));

  @override
  Future<bool> dial(String e164) => _launch(Uri(scheme: 'tel', path: dialForm(e164)));

  @override
  Future<void> shareFile(String path, {String? text, bool proofClip = false}) async {
    final vault = AudioVault.device;
    await vault.withPlaintext(path, (plain) async {
      try {
        await SharePlus.instance.share(ShareParams(files: [XFile(plain)], text: text));
      } finally {
        await vault.expireShare(plain);
      }
    }, forClipShare: proofClip);
  }

  Future<bool> _launch(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Save contact, Pick the recording, Proof clips, Guard messaging
  // ---------------------------------------------------------------------------

  @override
  Future<bool> saveContact({required String name, required String e164}) async {
    try {
      await AndroidIntent(
        action: 'android.intent.action.INSERT',
        type: 'vnd.android.cursor.dir/contact',
        arguments: {'name': name, 'phone': e164},
      ).launch();
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<String?> pickRecordingForCall(int callId) => _pickAudio('Pick the recording of this call');

  @override
  Future<String?> pickReplayWav() => _pickAudio('Pick a WAV to replay', extensions: const ['wav']);

  /// A local path for the picked file. When the picker hands back a
  /// `content://` URI, only a temporary input for import or replay is needed.
  Future<String?> _pickAudio(String title, {List<String>? extensions}) async {
    final files = await FilePicker.pickFiles(
      dialogTitle: title,
      type: extensions == null ? FileType.audio : FileType.custom,
      allowedExtensions: extensions,
    );
    if (files.isEmpty) return null;
    final f = files.first;
    if (f.path != null) return f.path;
    final safe = f.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final dest = '${(await AudioVault.device.cache()).path}/cs_pick_${DateTime.now().microsecondsSinceEpoch}_$safe';
    await f.xFile.saveTo(dest);
    return dest;
  }

  @override
  Future<String?> cutProofClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String outPath,
  }) => AudioClip.cut(sourcePath: sourcePath, startMs: startMs, endMs: endMs, outPath: outPath);

  @override
  Future<String> proofClipPath({required int callId, required int clipId, required String sourcePath}) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    return AudioVault.device.destination('proof_${callId}_${clipId}_$stamp${proofClipExtension(sourcePath)}');
  }

  @override
  Future<ReplayOutcome> replayCall(String wavPath) async {
    ReplayOutcome? outcome;
    try {
      // Use the brain's parser before sending, even if protection is off.
      replayPcm(await File(wavPath).readAsBytes());
      outcome = await GuardService.replay(wavPath);
      return outcome;
    } on FormatException {
      return ReplayOutcome.badFormat;
    } on FileSystemException {
      return ReplayOutcome.unreadable;
    } on PlatformException {
      return ReplayOutcome.failed;
    } finally {
      // A dropped message has no Guard to clean up the picker copy.
      if (outcome == null || outcome == ReplayOutcome.notRunning || outcome == ReplayOutcome.noReply) {
        await AudioVault.device.releaseImport(wavPath);
      }
    }
  }

  @override
  Future<ReplayOutcome> guardDemo(GuardDemo action) async {
    try {
      return await GuardService.demo(action);
    } on PlatformException {
      return ReplayOutcome.failed;
    }
  }

  @override
  Stream<void> get memoryChanged => GuardService.memoryChanged;

  @override
  Stream<Map<String, Object?>> get guardMessages => GuardService.messages;
}
