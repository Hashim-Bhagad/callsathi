/// The research queue: the one path from an approved query to a Worker
/// request, shared by the workmanager engine and the app.
///
/// Rules (design section B, Dec 20 cut):
/// - Only [ResearchQueue.approve] creates a job, and only the confirm sheet's
///   "Search web" calls it. A Person on the Call cannot trigger spend.
/// - Persist before scheduling. One job slot: approving a new search deletes
///   the old one.
/// - Claim with a 60-second lease and a token; recheck the approved query
///   before the network and the claim before commit. A cancelled or deleted
///   job discards a late result. A request already sent cannot be recalled.
/// - Offline, busy (429) and 5xx retry at 1, 5 and 30 minutes, honouring
///   Retry-After. Quota, disabled, auth and refused stop at once.
/// - No query, result text or numbers in logs: opaque id prefix and state only.
library;

import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' show Log, LogLevel, NullLog;

import 'contract.dart';
import 'query.dart';
import 'store.dart';

/// Background scheduling seam (workmanager in background_jobs.dart).
abstract interface class ResearchScheduler {
  /// Throws when safe background work is not available; the job then runs
  /// while the app is open.
  Future<void> schedule(String jobId, {Duration delay = Duration.zero});
  Future<void> cancel(String jobId);
}

class ResearchQueue {
  ResearchQueue({
    required this.store,
    required this.client,
    required this.scheduler,
    this.log = const NullLog(),
    this.online,
    this.onFinished,
  });

  /// Called once a job is ready or has stopped. The background engine posts
  /// a generic notification here; nothing about the query goes in it.
  final Future<void> Function(ResearchJob job)? onFinished;

  static const lease = Duration(seconds: 60);
  static const backoff = [Duration(minutes: 1), Duration(minutes: 5), Duration(minutes: 30)];

  /// A scheduled job this late is run by the app when it opens.
  static const overdue = Duration(minutes: 2);

  final ResearchStore store;
  final ResearchSearchClient client;
  final ResearchScheduler scheduler;
  final Log log;

  /// Null means "try and see" (the background engine's work only runs when
  /// Android sees a network).
  final Future<bool> Function()? online;

  static String tag(String id) => id.length > 6 ? id.substring(0, 6) : id;

  /// The User tapped "Search web" on [fields]. Persists, then schedules.
  /// Throws [ArgumentError] when they fail [ResearchQueries.check].
  Future<ResearchJob> approve(ResearchFields fields) async {
    final request = ResearchQueries.check(fields).request;
    if (request == null) throw ArgumentError('research query not ready');
    // Stored as core's normalised body, so a re-read gives the same query.
    final normal = ResearchRequest.fromJson(request.toJson());
    final text = normal.query;
    for (final old in await store.all()) {
      await _forget(old.id);
    }
    final now = store.now();
    var job = ResearchJob(
      id: store.newId(),
      request: normal,
      publicText: text,
      consentAt: now,
      createdAt: now,
      expiresAt: now.add(ResearchStore.ttl),
    );
    await store.write(job);
    try {
      await scheduler.schedule(job.id);
    } on Object catch (e) {
      log.log('Research', LogLevel.warn, 'job ${tag(job.id)} runs in app: no background (${e.runtimeType})');
      job = job.copyWith(foreground: true);
      await store.write(job);
    }
    log.log('Research', LogLevel.info, 'job ${tag(job.id)} queued');
    return job;
  }

  /// Stores an earlier result for showing, with no search and no spend
  /// (the demo's fallback when live search is off). Always labelled with
  /// [origin] and its original check time on screen.
  Future<ResearchJob> keepEarlierResult(
    ResearchFields fields,
    ResearchSearchResponse response, {
    ResultOrigin origin = ResultOrigin.saved,
  }) async {
    assert(origin != ResultOrigin.live, 'a kept result is never shown as live');
    final request = ResearchQueries.check(fields).request;
    if (request == null) throw ArgumentError('research query not ready');
    evaluateEvidence(request, response); // throws if it answers another query
    for (final old in await store.all()) {
      await _forget(old.id);
    }
    final now = store.now();
    final job = ResearchJob(
      id: store.newId(),
      request: ResearchRequest.fromJson(request.toJson()),
      publicText: request.query,
      consentAt: now,
      createdAt: now,
      expiresAt: now.add(ResearchStore.ttl),
      state: ResearchJobState.ready,
      result: response,
      origin: origin,
    );
    await store.write(job);
    log.log('Research', LogLevel.info, 'job ${tag(job.id)} kept ${origin.name}');
    return job;
  }

  /// Cancel or dismiss: deletes the record and its scheduled work.
  Future<void> remove(String id) async {
    await _forget(id);
    log.log('Research', LogLevel.info, 'job ${tag(id)} removed');
  }

  Future<void> _forget(String id) async {
    await store.delete(id);
    try {
      await scheduler.cancel(id);
    } on Object {
      // Nothing scheduled, or no background access: the record is gone, so
      // a run that still starts finds nothing.
    }
  }

  Future<List<ResearchJob>> list() => store.all();

  /// App open or resume: runs jobs that are due and have no live runner:
  /// in-app jobs, expired leases and scheduled work Android has held back.
  Future<void> resumeDue() async {
    final now = store.now();
    for (final job in await store.all()) {
      if (!job.active) continue;
      final due = job.nextRunAt == null || !now.isBefore(job.nextRunAt!);
      if (!due) continue;
      final leaseLive = job.leaseUntil != null && now.isBefore(job.leaseUntil!);
      if (leaseLive) continue;
      final deadLease = job.state == ResearchJobState.running;
      final late = !now.isBefore((job.nextRunAt ?? job.createdAt).add(overdue));
      if (job.foreground || deadLease || late) await run(job.id);
    }
  }

  /// Runs one job if it is due and unclaimed. Returns its state after.
  Future<ResearchJob?> run(String id) async {
    await store.sweepExpired();
    final job = await store.read(id);
    if (job == null || !job.active) return job;
    final now = store.now();
    if (job.leaseUntil != null && now.isBefore(job.leaseUntil!)) return job;
    if (job.nextRunAt != null && now.isBefore(job.nextRunAt!)) return job;

    // The approved text must still be exactly what these fields produce.
    final text = job.request.validate().isEmpty ? job.request.query : null;
    if (text == null || text != job.publicText) return _stop(job, ResearchProblem.refused);

    if (online != null && !await online!()) return _retry(job, ResearchProblem.offline, null, countAttempt: false);

    final token = store.newId();
    await store.write(
      job.copyWith(
        state: ResearchJobState.running,
        attempts: job.attempts + 1,
        leaseUntil: () => now.add(lease),
        claimToken: () => token,
        nextRunAt: () => null,
      ),
    );
    final claimed = await store.read(id);
    if (claimed == null || claimed.claimToken != token) return claimed;

    ResearchSearchResponse? response;
    ResearchException? failure;
    try {
      response = await client.search(claimed.request);
      // An answer for another query is never shown (core checks the same).
      evaluateEvidence(claimed.request, response);
    } on FormatException {
      response = null;
      failure = const ResearchException(ResearchProblem.badAnswer);
    } on ResearchException catch (e) {
      failure = e;
    } on Object catch (e) {
      log.log('Research', LogLevel.warn, 'job ${tag(id)} error ${e.runtimeType}');
      failure = const ResearchException(ResearchProblem.busy);
    }

    // Commit only if the job is still ours: cancel, dismiss, expiry or a
    // newer approval deletes it and the late result is dropped.
    final current = await store.read(id);
    if (current == null || current.claimToken != token) {
      log.log('Research', LogLevel.info, 'job ${tag(id)} late result discarded');
      return current;
    }
    if (response != null) {
      final ready = current.copyWith(
        state: ResearchJobState.ready,
        result: response,
        problem: () => null,
        leaseUntil: () => null,
        claimToken: () => null,
        expiresAt: store.now().add(ResearchStore.ttl),
      );
      await store.write(ready);
      log.log('Research', LogLevel.info, 'job ${tag(id)} ready');
      await _finished(ready);
      return ready;
    }
    if (failure!.problem.transient) return _retry(current, failure.problem, failure.retryAfter);
    return _stop(current, failure.problem);
  }

  Future<ResearchJob> _stop(ResearchJob job, ResearchProblem why) async {
    final stopped = job.copyWith(
      state: ResearchJobState.failed,
      problem: () => why,
      leaseUntil: () => null,
      claimToken: () => null,
      nextRunAt: () => null,
    );
    await store.write(stopped);
    log.log('Research', LogLevel.info, 'job ${tag(job.id)} stopped ${why.name}');
    await _finished(stopped);
    return stopped;
  }

  Future<void> _finished(ResearchJob job) async {
    try {
      await onFinished?.call(job);
    } on Object catch (e) {
      log.log('Research', LogLevel.warn, 'job ${tag(job.id)} notice failed ${e.runtimeType}');
    }
  }

  Future<ResearchJob> _retry(
    ResearchJob job,
    ResearchProblem why,
    Duration? retryAfter, {
    bool countAttempt = true,
  }) async {
    // [job.attempts] already counts the request that just failed.
    final used = countAttempt ? job.attempts : job.attempts.clamp(0, backoff.length);
    if (countAttempt && used > backoff.length) return _stop(job, ResearchProblem.gaveUp);
    var delay = backoff[(used == 0 ? 1 : used) - 1];
    if (retryAfter != null && retryAfter > delay) delay = retryAfter;
    var next = job.copyWith(
      state: ResearchJobState.retrying,
      problem: () => why,
      nextRunAt: () => store.now().add(delay),
      leaseUntil: () => null,
      claimToken: () => null,
    );
    await store.write(next);
    if (!next.foreground) {
      try {
        await scheduler.schedule(job.id, delay: delay);
      } on Object {
        next = next.copyWith(foreground: true);
        await store.write(next);
      }
    }
    log.log('Research', LogLevel.info, 'job ${tag(job.id)} retry ${why.name} in ${delay.inMinutes} min');
    return next;
  }
}
