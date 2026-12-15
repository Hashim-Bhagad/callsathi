/// Heavy JSON off the calling isolate (FINAL_PLAN 2.4: "heavy JSON goes
/// through `Isolate.run`").
///
/// A Call's Passages are embedded in one request. 100 Passages at 768
/// dimensions is close to 1 MB of JSON. Decoding that on the Guard isolate
/// can stall the 5 Hz brain during the next call. On the UI isolate (the
/// app's own pipeline, the Sample Memory seed) it drops frames. So large
/// batches run in a short-lived isolate with their own client. Small ones
/// (an Ask query, a Pitch match, a Person profile) stay on the warm
/// connection of the direct client.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../ports/ports.dart';
import 'fireworks.dart';

/// Builds a fresh [FireworksClient] inside a worker isolate.
///
/// The factory is sent to that isolate, so it must be a static or top-level
/// function, or a tear-off of an object that holds only plain values. A
/// closure that captures an open client or socket cannot be sent.
typedef FireworksFactory = FireworksClient Function();

/// An [EmbeddingApi] that runs batches of [minTexts] or more in
/// `Isolate.run`. Results, errors and their `retryable` flag come back
/// unchanged. Every result is checked: one vector per text, each with
/// [dimensions] values. A vector of another length (a model or setting
/// changed on the server) would be stored and then fail every search, so it
/// throws a non-retryable [ApiError] instead.
class OffThreadEmbeddings implements EmbeddingApi {
  OffThreadEmbeddings(this.direct, {required this.spawn, this.minTexts = 8});

  /// Used for small batches, and for [modelId] and [dimensions].
  final EmbeddingApi direct;

  /// Builds the worker's client. It must match [direct]'s model and size.
  final FireworksFactory spawn;

  /// Batches smaller than this run on [direct].
  final int minTexts;

  @override
  String get modelId => direct.modelId;

  @override
  int get dimensions => direct.dimensions;

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    final vectors = texts.length < minTexts
        ? await direct.embed(texts, timeout: timeout)
        : await Isolate.run(_EmbedJob(spawn, List.of(texts), timeout).run, debugName: 'callsathi_embed');
    _checkEmbeddings(vectors, count: texts.length, dimensions: dimensions);
    return vectors;
  }
}

/// Throws a non-retryable [ApiError] unless [vectors] holds [count] vectors
/// of [dimensions] values each.
void _checkEmbeddings(List<Float32List> vectors, {required int count, required int dimensions}) {
  if (vectors.length != count) {
    throw ApiError(200, 'embedding count ${vectors.length} != $count');
  }
  for (final v in vectors) {
    if (v.length != dimensions) throw ApiError(200, 'embedding size ${v.length} != $dimensions');
  }
}

/// Only plain values, so its `run` tear-off can be sent to the isolate.
final class _EmbedJob {
  _EmbedJob(this.spawn, this.texts, this.timeout);
  final FireworksFactory spawn;
  final List<String> texts;
  final Duration? timeout;

  Future<List<Float32List>> run() async {
    final client = spawn();
    try {
      return await client.embed(texts, timeout: timeout);
    } finally {
      client.close();
    }
  }
}

/// JSON bodies of this many bytes or more are decoded off the calling isolate.
const offThreadJsonBytes = 64 * 1024;

/// Decodes a UTF-8 JSON body and hands it to [parse]: inline when small, in
/// `Isolate.run` when at least [threshold] bytes. An empty body decodes to
/// null. [parse] must be static or top-level, and its result must be
/// sendable (plain data).
Future<T> decodeJsonOffThread<T>(
  Uint8List bytes,
  T Function(Object? json) parse, {
  int threshold = offThreadJsonBytes,
}) {
  final job = _JsonJob<T>(bytes, parse);
  if (bytes.length < threshold) return Future.sync(job.run);
  return Isolate.run(job.run, debugName: 'callsathi_json');
}

final class _JsonJob<T> {
  _JsonJob(this.bytes, this.parse);
  final Uint8List bytes;
  final T Function(Object? json) parse;

  T run() => parse(bytes.isEmpty ? null : jsonDecode(utf8.decode(bytes)));
}
