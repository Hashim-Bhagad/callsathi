/// Deterministic fakes for Memory and ingestion tests (and the Debug screen).
library;

import 'dart:typed_data';

import '../ingest/stt.dart';
import '../ingest/stt_backup.dart';
import '../memory/lifecycle.dart';
import '../memory/values.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import 'fakes.dart' show dot;

/// MediaStore / SAF stand-in. Edit [files] between polls to simulate a dialer
/// still writing its file.
class FakeRecordingSource implements RecordingSource {
  FakeRecordingSource([List<RecordingCandidate>? files]) : files = files ?? [];

  final List<RecordingCandidate> files;
  final List<({int fromMs, int toMs})> queries = [];
  final List<String> copied = [];

  @override
  Future<List<RecordingCandidate>> query({required int fromMs, required int toMs}) async {
    queries.add((fromMs: fromMs, toMs: toMs));
    return [for (final f in files) if (f.createdAtMs >= fromMs && f.createdAtMs <= toMs) f];
  }

  @override
  Future<RecordingCandidate?> refresh(String uri) async => files.where((f) => f.uri == uri).firstOrNull;

  @override
  Future<String> copyToPrivate(String uri, {required String fileName}) async {
    copied.add(uri);
    return '/private/audio/$fileName';
  }

  /// Replaces the file with [uri] (e.g. a bigger size while still recording).
  void update(String uri, {int? sizeBytes, int? durationMs}) {
    final i = files.indexWhere((f) => f.uri == uri);
    final f = files[i];
    files[i] = RecordingCandidate(
      uri: f.uri,
      displayName: f.displayName,
      durationMs: durationMs ?? f.durationMs,
      sizeBytes: sizeBytes ?? f.sizeBytes,
      createdAtMs: f.createdAtMs,
    );
  }
}

class FakeCallLogSource implements CallLogSource {
  FakeCallLogSource([List<CallLogEntry>? entries]) : entries = entries ?? [];
  final List<CallLogEntry> entries;
  final List<int> asked = [];

  @override
  Future<List<CallLogEntry>> entriesSince(int watermarkMs) async {
    asked.add(watermarkMs);
    return [for (final e in entries) if (e.startedAtMs > watermarkMs) e]..sort((a, b) => a.startedAtMs.compareTo(b.startedAtMs));
  }
}

class FakeContactsSource implements ContactsSource {
  FakeContactsSource([List<SavedContactInfo>? contacts]) : contacts = contacts ?? [];
  final List<SavedContactInfo> contacts;

  @override
  Future<List<SavedContactInfo>> all() async => List.of(contacts);

  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async {
    final n = normaliseOrRaw(e164);
    return contacts.where((c) => c.numbersE164.map(normaliseOrRaw).contains(n)).firstOrNull;
  }
}

/// A scripted Sarvam Batch. Every call is recorded. [statuses] are returned in
/// order (then `completed`). [failNext] makes a step (`create`, `upload`,
/// `start`, `status`, `download`) throw the next [times] calls.
class FakeSttBatch implements SttBatch {
  FakeSttBatch({List<SttTurn>? turns}) : turns = turns ?? [];

  List<SttTurn> turns;
  final List<SttJobState> statuses = [];
  final Map<String, List<Object>> _failures = {};
  final List<String> created = [];
  final List<({String jobId, String path})> uploads = [];
  final List<String> started = [];
  final List<String> polled = [];
  final List<({String languageCode, List<String> keyterms})> createRequests = [];
  int _ids = 0;

  void failNext(String step, Object error, {int times = 1}) =>
      _failures.putIfAbsent(step, () => []).addAll(List.filled(times, error));

  void _maybeFail(String step) {
    final q = _failures[step];
    if (q != null && q.isNotEmpty) throw q.removeAt(0);
  }

  @override
  Future<String> createJob({required String languageCode, required List<String> keyterms}) async {
    _maybeFail('create');
    createRequests.add((languageCode: languageCode, keyterms: keyterms));
    final id = 'stt-${++_ids}';
    created.add(id);
    return id;
  }

  @override
  Future<void> upload(String jobId, String filePath) async {
    _maybeFail('upload');
    uploads.add((jobId: jobId, path: filePath));
  }

  @override
  Future<void> start(String jobId) async {
    _maybeFail('start');
    started.add(jobId);
  }

  @override
  Future<SttJobStatus> status(String jobId) async {
    _maybeFail('status');
    polled.add(jobId);
    final s = statuses.isEmpty ? SttJobState.completed : statuses.removeAt(0);
    return SttJobStatus(s);
  }

  @override
  Future<List<SttTurn>> download(String jobId) async {
    _maybeFail('download');
    return List.of(turns);
  }
}

/// A scripted backup speech-to-text.
class FakeSttBackup implements SttBackup {
  FakeSttBackup({this.turns = const [], this.error});
  List<SttTurn> turns;
  Object? error;
  final List<String> paths = [];

  @override
  Future<List<SttTurn>> transcribe(String filePath, {required List<String> keyterms}) async {
    paths.add(filePath);
    if (error case final e?) throw e;
    return List.of(turns);
  }
}

/// An exact in-memory [VectorIndex] that records every upsert and eviction.
class RecordingVectorIndex implements VectorIndex {
  final Map<VectorKind, Map<int, Float32List>> vectors = {for (final k in VectorKind.values) k: {}};
  final List<({VectorKind kind, int id})> upserts = [];
  int evictions = 0;

  @override
  String get name => 'recording';

  @override
  String get reason => 'test double';

  @override
  void upsert(VectorKind kind, int id, Float32List vector) {
    upserts.add((kind: kind, id: id));
    vectors[kind]![id] = Float32List.fromList(vector);
  }

  @override
  Future<List<VectorHit>> knn(VectorKind kind, Float32List query, int k, {Iterable<int>? candidateIds}) async {
    final ids = candidateIds?.toSet();
    final hits = [
      for (final e in vectors[kind]!.entries)
        if (ids == null || ids.contains(e.key)) VectorHit(e.key, dot(query, e.value))
    ]..sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : a.id.compareTo(b.id));
    return hits.take(k).toList();
  }

  @override
  Future<void> rebuild(VectorKind kind) async {}

  @override
  void evict() => evictions++;
}

class FakeAudioFiles implements AudioFiles {
  final List<String> deleted = [];

  /// Paths whose deletion throws (until removed from the set).
  final Set<String> failing = {};

  @override
  Future<void> delete(String path) async {
    if (failing.contains(path)) throw StateError('cannot delete');
    deleted.add(path);
  }
}

class RecordingWidgetRefresher implements WidgetRefresher {
  final List<({int youOwe, int owedToYou, List<String> nextThree})> refreshes = [];

  ({int youOwe, int owedToYou, List<String> nextThree})? get last => refreshes.isEmpty ? null : refreshes.last;

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async =>
      refreshes.add((youOwe: youOwe, owedToYou: owedToYou, nextThree: List.of(nextThree)));
}
