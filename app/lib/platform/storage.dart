/// Where things live on the phone. Every engine (app, Guard, workmanager)
/// uses these helpers so they open the same files.
library;

import 'dart:io';

import 'package:callsathi_core/ask.dart' show registerSqliteVec;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:path_provider/path_provider.dart';

/// `/data/data/com.callsathi.app/files`: app-private, excluded from backup.
Future<Directory> appFilesDir() => getApplicationSupportDirectory();

/// The one encrypted Memory file.
Future<String> memoryDatabasePath() async => '${(await appFilesDir()).path}/memory.db';

/// App-private copies of call recordings, temporary WAVs and Proof clips.
Future<Directory> audioDir() => _ensure('audio');

/// On-phone models (AASIST-L copied from assets, XLS-R pushed over adb).
Future<Directory> modelsDir() => _ensure('models');

/// `/sdcard/Android/data/com.callsathi.app/files/models`: the place
/// `adb push` can write to without `run-as`. Checked after [modelsDir].
Future<Directory?> externalModelsDir() async {
  final ext = await getExternalStorageDirectory();
  if (ext == null) return null;
  final dir = Directory('${ext.path}/models');
  return dir;
}

/// Opens this engine's connection to Memory (WAL, key from Android Keystore).
/// One connection per engine; close it when the engine stops.
///
/// sqlite-vec (jniLibs/arm64-v8a/libsqlite_vec.so) is registered first,
/// because only connections opened after registration get the extension. If
/// it fails to load, `chooseVectorIndex` falls back to the blob scan and says why.
Future<MemoryDatabase> openMemoryDatabase(SecretStore secrets) async {
  tryRegisterSqliteVec();
  final key = await secrets.databaseKey();
  return MemoryDatabase.open(await memoryDatabasePath(), key: key);
}

/// Null when sqlite-vec registered; otherwise the reason (shown in Debug).
String? sqliteVecLoadError;

void tryRegisterSqliteVec() {
  if (!Platform.isAndroid) return;
  try {
    registerSqliteVec('libsqlite_vec.so');
    sqliteVecLoadError = null;
  } catch (e) {
    sqliteVecLoadError = e.toString();
  }
}

Future<Directory> _ensure(String name) async {
  final dir = Directory('${(await appFilesDir()).path}/$name');
  if (!dir.existsSync()) await dir.create(recursive: true);
  return dir;
}
