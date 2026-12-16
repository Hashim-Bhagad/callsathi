/// Keeps the Sample calls' vectors on disk, so starting the lab again costs
/// nothing and every run searches the same vectors.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';

class CachedEmbeddings implements EmbeddingApi {
  CachedEmbeddings(this._inner, this._file) {
    if (!_file.existsSync()) return;
    try {
      final saved = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      if (saved['model'] != modelId) return;
      for (final e in (saved['vectors'] as Map<String, dynamic>).entries) {
        _vectors[e.key] = base64Decode(e.value as String).buffer.asFloat32List();
      }
    } on FormatException {
      // A half-written file: embed again.
    }
  }

  final EmbeddingApi _inner;
  final File _file;
  final _vectors = <String, Float32List>{};

  @override
  String get modelId => _inner.modelId;
  @override
  int get dimensions => _inner.dimensions;

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    // Questions always go to the API, so a timed run is honest.
    if (texts.any((t) => t.startsWith('Instruct:'))) return _inner.embed(texts, timeout: timeout);
    final missing = {for (final t in texts) if (!_vectors.containsKey(t)) t}.toList();
    if (missing.isNotEmpty) {
      final fresh = await _inner.embed(missing, timeout: timeout);
      for (final (i, t) in missing.indexed) {
        _vectors[t] = fresh[i];
      }
      _save();
    }
    return [for (final t in texts) _vectors[t]!];
  }

  void _save() {
    _file.parent.createSync(recursive: true);
    _file.writeAsStringSync(jsonEncode({
      'model': modelId,
      'vectors': {
        for (final e in _vectors.entries)
          e.key: base64Encode(e.value.buffer.asUint8List(e.value.offsetInBytes, e.value.lengthInBytes)),
      },
    }));
  }
}
