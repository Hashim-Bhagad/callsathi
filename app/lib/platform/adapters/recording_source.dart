import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../audio_vault.dart';

/// [RecordingSource] over MediaStore audio (photo_manager, READ_MEDIA_AUDIO),
/// plus the folder the User picked once (file_picker), read directly.
///
/// URIs: `mediastore:<asset id>` or `file:<absolute path>`.
class DeviceRecordingSource implements RecordingSource {
  DeviceRecordingSource({SharedPreferencesAsync? prefs, AudioVault? vault})
    : _prefs = prefs ?? SharedPreferencesAsync(),
      _vault = vault ?? AudioVault.device;

  final AudioVault _vault;

  /// Shared-preferences keys: the picked folder as a file path (read here)
  /// and as the SAF tree URI (shown to the User).
  static const folderPrefKey = 'recordings.folder';
  static const folderUriPrefKey = 'recordings.folderUri';

  static const _audioExt = {'.m4a', '.mp3', '.aac', '.amr', '.wav', '.ogg', '.opus', '.3gp', '.awb'};

  final SharedPreferencesAsync _prefs;

  static bool _permissionCheckDisabled = false;

  /// In the Guard and workmanager engines there is no Activity to request
  /// from; the permission was granted in the app, so only query.
  static Future<void> _noRequest() async {
    if (_permissionCheckDisabled) return;
    await PhotoManager.setIgnorePermissionCheck(true);
    _permissionCheckDisabled = true;
  }

  @override
  Future<List<RecordingCandidate>> query({required int fromMs, required int toMs}) async {
    final out = <RecordingCandidate>[];
    out.addAll(await _queryMediaStore(fromMs, toMs));
    final folder = await _prefs.getString(folderPrefKey);
    if (folder != null) {
      final known = out.map((c) => c.displayName).toSet();
      for (final c in await _queryFolder(folder, fromMs, toMs)) {
        if (!known.contains(c.displayName)) out.add(c);
      }
    }
    out.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return out;
  }

  /// The newest audio file in the last 30 days (for the onboarding "dialer
  /// recording check"): from the folder the User picked, when there is one,
  /// else preferring call-recording folders in MediaStore.
  Future<RecordingCandidate?> newest() async {
    await _noRequest();
    final now = DateTime.now().millisecondsSinceEpoch;
    // A picked folder wins: any song or voice note would be newer in MediaStore.
    final picked = await _prefs.getString(folderPrefKey);
    if (picked != null) {
      final files = await _queryFolder(picked, now - 30 * 86400000, now);
      if (files.isNotEmpty) return files.last;
    }
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.audio,
      filterOption: _filter(now - 30 * 86400000, now),
    );
    AssetPathEntity? callFolder;
    for (final p in paths) {
      if (!p.isAll && RegExp(r'call|record', caseSensitive: false).hasMatch(p.name)) {
        callFolder = p;
        break;
      }
    }
    final source = callFolder ?? paths.where((p) => p.isAll).firstOrNull ?? paths.firstOrNull;
    if (source != null) {
      final list = await source.getAssetListRange(start: 0, end: 1);
      if (list.isNotEmpty) return _fromAsset(list.first);
    }
    return null;
  }

  @override
  Future<RecordingCandidate?> refresh(String uri) async {
    if (uri.startsWith('mediastore:')) {
      await _noRequest();
      final asset = await AssetEntity.fromId(uri.substring('mediastore:'.length));
      return asset == null ? null : _fromAsset(asset);
    }
    if (uri.startsWith('file:')) {
      final f = File(uri.substring('file:'.length));
      return f.existsSync() ? _fromFile(f) : null;
    }
    return null;
  }

  @override
  Future<String> copyToPrivate(String uri, {required String fileName}) async {
    File? src;
    if (uri.startsWith('mediastore:')) {
      await _noRequest();
      final asset = await AssetEntity.fromId(uri.substring('mediastore:'.length));
      src = await asset?.originFile;
    } else if (uri.startsWith('file:')) {
      src = File(uri.substring('file:'.length));
    }
    if (src == null || !src.existsSync()) throw FileSystemException('recording not readable', uri);
    final safeName = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    try {
      return await _vault.importFile(src, await _vault.destination(safeName));
    } finally {
      await _vault.releaseImport(src.path);
    }
  }

  Future<List<RecordingCandidate>> _queryMediaStore(int fromMs, int toMs) async {
    await _noRequest();
    final filter = _filter(fromMs, toMs);
    final count = await PhotoManager.getAssetCount(type: RequestType.audio, filterOption: filter);
    if (count == 0) return const [];
    final assets = await PhotoManager.getAssetListRange(
      start: 0,
      end: count.clamp(1, 50),
      type: RequestType.audio,
      filterOption: filter,
    );
    return [for (final a in assets) await _fromAsset(a)];
  }

  static FilterOptionGroup _filter(int fromMs, int toMs) => FilterOptionGroup(
    createTimeCond: DateTimeCond(
      min: DateTime.fromMillisecondsSinceEpoch(fromMs),
      max: DateTime.fromMillisecondsSinceEpoch(toMs),
    ),
    orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
  );

  static Future<RecordingCandidate> _fromAsset(AssetEntity a) async => RecordingCandidate(
    uri: 'mediastore:${a.id}',
    displayName: a.title ?? await a.titleAsync,
    durationMs: a.duration * 1000,
    sizeBytes: await a.fileSize,
    createdAtMs: a.createDateTime.millisecondsSinceEpoch,
  );

  Future<List<RecordingCandidate>> _queryFolder(String folder, int fromMs, int toMs) async {
    final dir = Directory(folder);
    if (!dir.existsSync()) return const [];
    final out = <RecordingCandidate>[];
    try {
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        final dot = name.lastIndexOf('.');
        if (dot < 0 || !_audioExt.contains(name.substring(dot).toLowerCase())) continue;
        final c = _fromFile(e);
        if (c != null && c.createdAtMs >= fromMs && c.createdAtMs <= toMs) out.add(c);
      }
    } on FileSystemException {
      return const [];
    }
    out.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return out;
  }

  /// Direct files carry no duration; the core falls back to the call log
  /// duration check after it decodes the file. Duration 0 means unknown.
  static RecordingCandidate? _fromFile(File f) {
    try {
      final st = f.statSync();
      return RecordingCandidate(
        uri: 'file:${f.path}',
        displayName: f.uri.pathSegments.last,
        durationMs: 0,
        sizeBytes: st.size,
        createdAtMs: st.modified.millisecondsSinceEpoch,
      );
    } on FileSystemException {
      return null;
    }
  }
}
