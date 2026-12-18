/// The no-frozen-file fallback store: one short-lived, detached,
/// User-approved public query and its result, in flutter_secure_storage
/// under an opaque job id. No Call links, Person ids, transcript or the
/// Person's words. Deleted on dismissal, cancellation or expiry.
///
/// Not atomic across engines: the lease below is best effort (a read after
/// the write confirms the claim). Durable linked tasks need the Memory
/// migration the design defers.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'contract.dart';

enum ResearchJobState {
  /// Approved and waiting for the scheduler or the app.
  queued,

  /// Claimed by a runner (see [ResearchJob.leaseUntil]).
  running,

  /// A transient failure; runs again at [ResearchJob.nextRunAt].
  retrying,

  /// Finished with a result (which may hold zero sources).
  ready,

  /// Stopped for good; see [ResearchJob.problem].
  failed,
}

class ResearchJob {
  const ResearchJob({
    required this.id,
    required this.request,
    required this.publicText,
    required this.consentAt,
    required this.createdAt,
    required this.expiresAt,
    this.state = ResearchJobState.queued,
    this.attempts = 0,
    this.nextRunAt,
    this.leaseUntil,
    this.claimToken,
    this.problem,
    this.result,
    this.origin = ResultOrigin.live,
    this.foreground = false,
  });

  /// Opaque random id. Says nothing about the query.
  final String id;

  /// The approved public slots (core's contract v1 request).
  final ResearchRequest request;

  /// The exact query the User approved ([ResearchRequest.query]).
  /// Re-checked before every send and against the Worker's answer.
  final String publicText;
  final DateTime consentAt;
  final DateTime createdAt;
  final DateTime expiresAt;
  final ResearchJobState state;
  final int attempts;
  final DateTime? nextRunAt;
  final DateTime? leaseUntil;
  final String? claimToken;
  final ResearchProblem? problem;

  /// The Worker's 200 body. Evidence is computed from it on display
  /// ([evaluateEvidence] is deterministic), so nothing derived is stored.
  final ResearchSearchResponse? result;
  final ResultOrigin origin;

  /// No safe background access: runs while the app is open.
  final bool foreground;

  bool get active =>
      state == ResearchJobState.queued || state == ResearchJobState.retrying || state == ResearchJobState.running;

  ResearchJob copyWith({
    ResearchJobState? state,
    int? attempts,
    DateTime? Function()? nextRunAt,
    DateTime? Function()? leaseUntil,
    String? Function()? claimToken,
    ResearchProblem? Function()? problem,
    ResearchSearchResponse? result,
    ResultOrigin? origin,
    DateTime? expiresAt,
    bool? foreground,
  }) => ResearchJob(
    id: id,
    request: request,
    publicText: publicText,
    consentAt: consentAt,
    createdAt: createdAt,
    expiresAt: expiresAt ?? this.expiresAt,
    state: state ?? this.state,
    attempts: attempts ?? this.attempts,
    nextRunAt: nextRunAt == null ? this.nextRunAt : nextRunAt(),
    leaseUntil: leaseUntil == null ? this.leaseUntil : leaseUntil(),
    claimToken: claimToken == null ? this.claimToken : claimToken(),
    problem: problem == null ? this.problem : problem(),
    result: result ?? this.result,
    origin: origin ?? this.origin,
    foreground: foreground ?? this.foreground,
  );

  Map<String, dynamic> toJson() => {
    'v': 1,
    'id': id,
    'request': request.toJson(),
    'publicText': publicText,
    'consentAt': consentAt.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'state': state.name,
    'attempts': attempts,
    if (nextRunAt != null) 'nextRunAt': nextRunAt!.toUtc().toIso8601String(),
    if (leaseUntil != null) 'leaseUntil': leaseUntil!.toUtc().toIso8601String(),
    if (claimToken != null) 'claimToken': claimToken,
    if (problem != null) 'problem': problem!.name,
    if (result != null) 'result': result!.toJson(),
    'origin': origin.name,
    if (foreground) 'foreground': true,
  };

  static ResearchJob fromJson(Map<String, dynamic> j) {
    DateTime? at(String k) => DateTime.tryParse(j[k] as String? ?? '');
    return ResearchJob(
      id: j['id'] as String,
      request: ResearchRequest.fromJson((j['request'] as Map).cast<String, Object?>()),
      publicText: j['publicText'] as String,
      consentAt: at('consentAt')!,
      createdAt: at('createdAt')!,
      expiresAt: at('expiresAt')!,
      state: ResearchJobState.values.byName(j['state'] as String),
      attempts: j['attempts'] as int? ?? 0,
      nextRunAt: at('nextRunAt'),
      leaseUntil: at('leaseUntil'),
      claimToken: j['claimToken'] as String?,
      problem: ResearchProblem.values.asNameMap()[j['problem']],
      result: j['result'] == null
          ? null
          : ResearchSearchResponse.fromJson((j['result'] as Map).cast<String, Object?>()),
      origin: ResultOrigin.values.asNameMap()[j['origin']] ?? ResultOrigin.live,
      foreground: j['foreground'] as bool? ?? false,
    );
  }
}

/// The key-value seam under [ResearchStore]. Tests use a map.
abstract interface class ResearchKeyValue {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<Map<String, String>> readAll();
}

/// flutter_secure_storage in its own namespace, so research keys never mix
/// with the Memory keys and a wipe here cannot touch them.
class SecureResearchKeyValue implements ResearchKeyValue {
  SecureResearchKeyValue({FlutterSecureStorage? storage})
    : _s =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: false, storageNamespace: 'callsathi_research'),
          );

  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
  @override
  Future<Map<String, String>> readAll() => _s.readAll();
}

class MemoryResearchKeyValue implements ResearchKeyValue {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<Map<String, String>> readAll() async => Map.of(values);
}

class ResearchStore {
  ResearchStore(this._kv, {DateTime Function()? now, Random? random})
    : _now = now ?? DateTime.now,
      _random = random ?? Random.secure();

  /// How long an approved query and its result live on the phone.
  static const ttl = Duration(hours: 24);
  static const _prefix = 'research.job.';

  final ResearchKeyValue _kv;
  final DateTime Function() _now;
  final Random _random;

  DateTime now() => _now();

  String newId() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  Future<ResearchJob?> read(String id) async {
    final raw = await _kv.read('$_prefix$id');
    if (raw == null) return null;
    try {
      return ResearchJob.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
    } on Object {
      // A record this build cannot read is dropped, never shown half-parsed.
      await _kv.delete('$_prefix$id');
      return null;
    }
  }

  Future<void> write(ResearchJob job) => _kv.write('$_prefix${job.id}', jsonEncode(job.toJson()));

  Future<void> delete(String id) => _kv.delete('$_prefix$id');

  /// Every stored job, newest first, after expired ones are deleted.
  Future<List<ResearchJob>> all() async {
    await sweepExpired();
    final jobs = <ResearchJob>[];
    for (final key in (await _kv.readAll()).keys.where((k) => k.startsWith(_prefix))) {
      final job = await read(key.substring(_prefix.length));
      if (job != null) jobs.add(job);
    }
    jobs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return jobs;
  }

  /// Deletes every job past [ResearchJob.expiresAt]. Returns their ids.
  Future<List<String>> sweepExpired() async {
    final gone = <String>[];
    final now = _now();
    for (final key in (await _kv.readAll()).keys.where((k) => k.startsWith(_prefix))) {
      final id = key.substring(_prefix.length);
      final job = await read(id);
      if (job != null && !now.isBefore(job.expiresAt)) {
        await delete(id);
        gone.add(id);
      }
    }
    return gone;
  }
}
