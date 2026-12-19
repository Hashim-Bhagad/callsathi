import 'dart:io';

import 'package:callsathi/platform/model_files.dart';

/// A file of [bytes] (sparse, so no disk is used) whose hash cache says
/// [sha256Hex]: [ModelFiles.sha256Of] trusts the cache while the size and
/// modification time match, so a test can stand in for a 635 MB model.
File fakeModel(String path, int bytes, String sha256Hex) {
  final f = File(path)..parent.createSync(recursive: true);
  f.openSync(mode: FileMode.write)
    ..truncateSync(bytes)
    ..closeSync();
  ModelFiles.rememberSha256(f.path, sha256Hex);
  return f;
}
