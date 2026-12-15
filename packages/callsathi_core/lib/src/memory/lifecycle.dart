/// Deleting a Person, marking a Person Private later, and the retention sweep
/// (FINAL_PLAN 3 "Deleting a Person" and "Retention").
library;

import 'dart:io';

import '../ports/ports.dart';
import 'ask_history.dart';
import 'database.dart';
import 'jobs.dart';
import 'repositories.dart';
import 'tx.dart';
import 'vector_index.dart';

/// Deletes files in app-private storage. The real one uses dart:io; tests
/// record deletions and can make some fail.
abstract interface class AudioFiles {
  /// Deletes [path]. A missing file is not an error. Throws on failure.
  Future<void> delete(String path);
}

class IoAudioFiles implements AudioFiles {
  const IoAudioFiles();
  @override
  Future<void> delete(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }
}

/// Only local deletes. No contacts, recording permission, or remote clients
/// are needed to finish work left behind by a killed engine.
Future<int> drainCleanupJobs(MemoryDatabase m, {Clock clock = const SystemClock(),
    AudioFiles files = const IoAudioFiles(), Log log = const NullLog()}) async {
  final jobs = JobQueue(m, clock);
  jobs.recoverRunning(kind: JobKind.cleanup);
  final due = m.db.select("SELECT id FROM job WHERE kind = ? AND state = 'queued' AND next_run_at <= ?",
      [JobKind.cleanup, clock.nowMs()]);
  var ran = 0;
  for (final row in due) {
    final job = jobs.claim(row['id'] as int, kind: JobKind.cleanup);
    if (job == null) continue;
    await runCleanupJob(jobs, job, files, log);
    ran++;
  }
  return ran;
}

/// Leave the full list durable until the deletes finish. Replaying a missing
/// file is safe, and successful paths are removed from the retry payload.
Future<int> runCleanupJob(JobQueue jobs, JobClaim job, AudioFiles files, Log log) async {
  final paths = (job.payload['paths'] as List? ?? const []).cast<String>();
  final failed = await _deleteFiles(paths, files, log, stillOwned: () => jobs.owns(job));
  if (failed.isEmpty) {
    jobs.complete(job);
  } else {
    jobs.fail(job, '${failed.length} files still undeleted', payload: {'paths': failed});
  }
  return failed.length;
}

Future<List<String>> _deleteFiles(Iterable<String> paths, AudioFiles files, Log log, {bool Function()? stillOwned}) async {
  final failed = <String>[];
  for (final p in paths) {
    if (stillOwned != null && !stillOwned()) break;
    try {
      await files.delete(p);
    } catch (e) {
      failed.add(p);
      log.log('CallSathiMemory', LogLevel.warn, 'file delete failed: ${e.runtimeType}');
    }
  }
  return failed;
}

/// `meta` key holding the deletion cutoff (Unix ms) for one number, keyed by
/// its Private-gate HMAC so no raw number is stored. Call-log entries that
/// started at or before the cutoff are never imported again.
String deletionCutoffKey(String numberHmac) => 'deleted_before:$numberHmac';

class DeletionResult {
  const DeletionResult({required this.deleted, required this.mentionDialerCopies, this.failedFiles = 0});

  /// False when the Person did not exist.
  final bool deleted;

  /// Tell the User the dialer keeps its own copies, and offer to open that folder.
  final bool mentionDialerCopies;

  /// Files that could not be deleted now; a `cleanup` job retries them.
  final int failedFiles;
}

class RetentionResult {
  const RetentionResult({required this.audioDeleted, required this.clipsDeleted, required this.failedFiles, this.jobsPruned = 0});
  final int audioDeleted;
  final int clipsDeleted;
  final int failedFiles;

  /// Finished job rows deleted (see `JobQueue.pruneFinished`).
  final int jobsPruned;
}

class PersonLifecycle {
  PersonLifecycle({
    required this.store,
    required this.files,
    required this.vectors,
    this.widget,
    this.log = const NullLog(),
  });

  final MemoryStore store;
  final AudioFiles files;
  final VectorIndex vectors;
  final WidgetRefresher? widget;
  final Log log;

  static const _tag = 'CallSathiMemory';

  /// On app open and when contacts change: re-hashes every Private Saved
  /// contact's numbers ([PrivateGate.resyncContacts]), then erases, as "Mark
  /// as Private" does, every Person already in Memory under one of those
  /// numbers or that contact (a number added to the contact after it was
  /// made Private, or one that was on a separate Unsaved Person).
  ///
  /// Safe against an ingest running at the same time: the new HMACs are
  /// committed first, and every ingest checks the gate inside its own write
  /// transaction, so a Call either lands before them (and is found here) or
  /// is refused. Returns how many People were erased.
  Future<int> resyncPrivateContacts(ContactsSource contacts) async {
    await store.gate.resyncContacts(contacts);
    final ids = store.tx(() => <int>{
          for (final r in store.m.db.select(
              'SELECT p.id FROM person p JOIN private_contact pc ON pc.lookup_key = p.contact_lookup_key'))
            r['id'] as int,
          for (final r in store.m.db.select('SELECT e164, person_id FROM person_phone'))
            if (store.gate.isPrivate(r['e164'] as String)) r['person_id'] as int,
        });
    var n = 0;
    for (final id in ids) {
      if ((await markPrivate(id)).deleted) n++;
    }
    return n;
  }

  /// Erases a Person: audio, transcripts, rewrites, Promises, Tasks, Notes,
  /// Proof clips, vectors and the stored Ask turns about them. A late processing result cannot bring any of it
  /// back (jobs are cancelled and `ingest_rev` is bumped first; every commit
  /// checks the Call still exists with the same rev).
  Future<DeletionResult> deletePerson(int personId) => _erase(personId, makePrivate: false);

  /// "Mark as Private" later: erases the Person as [deletePerson] does, then
  /// keeps only the HMACs of their numbers (and their Saved contact's lookup
  /// key) so their calls are ignored from now on.
  Future<DeletionResult> markPrivate(int personId) => _erase(personId, makePrivate: true);

  Future<DeletionResult> _erase(int personId, {required bool makePrivate}) async {
    final m = store.m;
    final erase = store.tx(() {
      final person = store.people.byId(personId);
      if (person == null) return null;
      final phones = store.people.phones(personId);
      // Discovery may be the only owner of a capture until it is promoted.
      final captures = m.db.select(
        "SELECT json_extract(j.payload_json, '\$.temp_wav') AS path FROM job j JOIN call c ON j.call_id = c.id "
        "WHERE c.person_id = ? AND j.kind = ? AND j.state IN ('queued','running')",
        [personId, JobKind.findRecording],
      );
      store.jobs.cancelForPerson(personId);
      m.db.execute('UPDATE call SET ingest_rev = ? WHERE person_id = ?', [nextIngestRev(m), personId]);
      final paths = <String>{
        for (final r in captures) ?r['path'] as String?,
        for (final r in m.db.select('SELECT audio_path FROM call WHERE person_id = ? AND audio_path IS NOT NULL', [personId]))
          r['audio_path'] as String,
        for (final r in m.db.select(
            'SELECT pc.file_path FROM proof_clip pc JOIN call c ON c.id = pc.call_id WHERE c.person_id = ? AND pc.file_path IS NOT NULL',
            [personId]))
          r['file_path'] as String,
      };
      final dialer = m.db
          .select("SELECT 1 FROM call WHERE person_id = ? AND audio_source = 'dialer' LIMIT 1", [personId]).isNotEmpty;
      // Stored Ask turns that cite them or were about them go too. This runs
      // first, while their Passages and Notes still say whose they are.
      final askTurns = AskHistory(m).forgetPerson(personId);
      // Meta rows keyed by their Call ids: a reused id must not inherit one.
      for (final r in m.db.select('SELECT id FROM call WHERE person_id = ?', [personId])) {
        final id = r['id'] as int;
        m.db.execute('DELETE FROM meta WHERE key IN (?, ?)', [ProofClipRepository.clipPinKey(id), userSpeakersKey(id)]);
      }
      m.db.execute('DELETE FROM person WHERE id = ?', [personId]);
      // An overlapping call-log re-scan must not re-import their old Calls
      // (BRAIN_DESIGN 3.4). Later Calls from a deleted (not Private) number
      // are still ingested.
      final cutoff = store.clock.nowMs();
      for (final n in phones) {
        final key = deletionCutoffKey(store.gate.hmacOf(n));
        final prev = int.tryParse(m.getMeta(key) ?? '') ?? 0;
        if (cutoff > prev) m.setMeta(key, '$cutoff');
      }
      if (makePrivate) {
        store.gate.addNumbers(phones);
        if (person.contactLookupKey != null) {
          m.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [person.contactLookupKey]);
        }
      }
      return (cleanup: _queueCleanup(paths), dialer: dialer, count: paths.length, askTurns: askTurns);
    });

    if (erase == null) return const DeletionResult(deleted: false, mentionDialerCopies: false);
    vectors.evict();
    final failed = await _finishCleanup(erase.cleanup);
    final w = widget;
    if (w != null) await store.promises.refreshWidget(w);
    log.log(_tag, LogLevel.info,
        'person ${makePrivate ? 'made private' : 'deleted'}, ${erase.count} files, ${erase.askTurns} Ask turns');

    // The UI tells the User about the dialer's own copies.
    return DeletionResult(deleted: true, mentionDialerCopies: erase.dialer, failedFiles: failed);
  }

  /// Daily (workmanager) and on app open: deletes expired unpinned audio
  /// (`audio_path` becomes NULL), and unpinned Proof clips whose Call audio
  /// has expired, and prunes old finished jobs. Transcripts, Passages and
  /// Promises stay.
  Future<RetentionResult> sweepRetention() async {
    final m = store.m;
    final now = store.clock.nowMs();
    final sweep = store.tx(() {
      final audio = [
        for (final r in m.db.select(
            'SELECT id, audio_path FROM call WHERE audio_path IS NOT NULL AND audio_expires_at < ? AND pinned = 0', [now]))
          (id: r['id'] as int, path: r['audio_path'] as String)
      ];
      final clips = [
        for (final r in m.db.select(
            'SELECT pc.id, pc.file_path FROM proof_clip pc JOIN call c ON c.id = pc.call_id '
            'WHERE pc.pinned = 0 AND c.audio_expires_at IS NOT NULL AND c.audio_expires_at < ?',
            [now]))
          (id: r['id'] as int, path: r['file_path'] as String?)
      ];
      for (final a in audio) {
        m.db.execute('UPDATE call SET audio_path = NULL WHERE id = ?', [a.id]);
      }
      for (final c in clips) {
        m.db.execute('DELETE FROM proof_clip WHERE id = ?', [c.id]);
      }
      final paths = {for (final a in audio) a.path, for (final c in clips) ?c.path};
      return (audio: audio.length, clips: clips.length, cleanup: _queueCleanup(paths));
    });
    final failed = await _finishCleanup(sweep.cleanup);
    final pruned = store.jobs.pruneFinished();
    return RetentionResult(
        audioDeleted: sweep.audio, clipsDeleted: sweep.clips, failedFiles: failed, jobsPruned: pruned);
  }

  /// Claim inside the same transaction so we can attempt deletion immediately.
  /// A crash at any point leaves a recoverable job without a Call foreign key.
  JobClaim? _queueCleanup(Set<String> paths) {
    if (paths.isEmpty) return null;
    final id = store.jobs.enqueue(JobKind.cleanup, payload: {'paths': paths.toList()});
    return store.jobs.claim(id);
  }

  Future<int> _finishCleanup(JobClaim? job) async =>
      job == null ? 0 : runCleanupJob(store.jobs, job, files, log);

  /// Runs a `cleanup` job's deletions. Returns the paths that still fail.
  Future<List<String>> retryCleanup(List<String> paths) => _deleteFiles(paths, files, log);
}
