/// Deleting a Person, marking a Person Private later, and the retention sweep
/// (FINAL_PLAN 3 "Deleting a Person" and "Retention").
library;

import 'dart:convert';
import 'dart:io';

import '../calendar/calendar_sync.dart' show retireGoneCalendarLinks;
import '../chat/chat_store.dart';
import '../chat/whatsapp.dart';
import '../ports/ports.dart';
import 'ask_history.dart';
import 'database.dart';
import 'jobs.dart';
import 'live_help.dart';
import 'models.dart';
import 'private_gate.dart';
import 'repositories.dart';
import 'tx.dart';
import 'values.dart';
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
  const DeletionResult(
      {required this.deleted, required this.mentionDialerCopies, this.failedFiles = 0, this.callIds = const []});

  /// False when the Person did not exist.
  final bool deleted;

  /// Tell the User the dialer keeps its own copies, and offer to open that folder.
  final bool mentionDialerCopies;

  /// Files that could not be deleted now; a `cleanup` job retries them.
  final int failedFiles;

  /// The erased Calls. The app takes their notifications (`id * 10 + 1`
  /// and `+ 2`) off the screen.
  final List<int> callIds;
}

/// What [PersonLifecycle.resyncPrivateContacts] did.
class PrivateResync {
  const PrivateResync({
    this.added = 0,
    this.erasedPersonIds = const [],
    this.erasedCallIds = const [],
    this.replacedKeys = const {},
    this.droppedChats = 0,
  });

  /// New number HMACs written to the gate.
  final int added;

  /// The People erased as Private (an Ask session about one of them ends).
  final List<int> erasedPersonIds;

  /// Their Calls (their notifications are taken off the screen).
  final List<int> erasedCallIds;

  /// Missing Private lookup keys remapped to renamed contacts on the phone.
  final Map<String, List<String>> replacedKeys;

  /// Waiting or linked WhatsApp chats dropped as Private.
  final int droppedChats;

  /// True when the gate or Memory changed.
  bool get changed => added > 0 || erasedPersonIds.isNotEmpty || replacedKeys.isNotEmpty || droppedChats > 0;
}

class RetentionResult {
  const RetentionResult({required this.audioDeleted, required this.clipsDeleted, required this.failedFiles, this.jobsPruned = 0});
  final int audioDeleted;
  final int clipsDeleted;
  final int failedFiles;

  /// Finished job rows deleted (see `JobQueue.pruneFinished`).
  final int jobsPruned;
}

/// The People in Memory who become Private with these Saved contacts: the
/// Person linked to one of [lookupKeys], and each Unsaved person all of
/// whose numbers are in [numbers]. A Saved contact who only shares a number
/// is not one of them: their Memory stays, and only that number is gated.
/// The Private picker offers these; [PersonLifecycle.markPrivateIfPrivate]
/// then checks the same rule against the gate before each erase, as the
/// resume resync ([PersonLifecycle.resyncPrivateContacts]) does.
List<int> privatePersonCandidates(MemoryDatabase m,
    {Iterable<String> lookupKeys = const [], Iterable<String> numbers = const []}) {
  final keys = lookupKeys.toSet().toList();
  final nums = {for (final n in numbers) normaliseOrRaw(n)}.toList();
  if (keys.isEmpty && nums.isEmpty) return const [];
  return [
    for (final row in m.db.select(
      'SELECT id FROM person WHERE contact_lookup_key IN (SELECT value FROM json_each(?1)) '
      'UNION SELECT p.id FROM person p WHERE p.contact_lookup_key IS NULL '
      'AND EXISTS (SELECT 1 FROM person_phone pp WHERE pp.person_id = p.id) '
      'AND NOT EXISTS (SELECT 1 FROM person_phone pp WHERE pp.person_id = p.id '
      'AND pp.e164 NOT IN (SELECT value FROM json_each(?2))) ORDER BY 1',
      [jsonEncode(keys), jsonEncode(nums)],
    ))
      row.values.first as int,
  ];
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
  /// contact's numbers ([PrivateGate.resyncContactNumbers]), then erases, as
  /// "Mark as Private" does, every Person in Memory who is Private:
  /// - a Person linked to a Private Saved contact (by lookup key);
  /// - an Unsaved person all of whose numbers are now Private (a number
  ///   added to a Private contact after it was picked).
  ///
  /// A Person the User did not make Private is never erased here, and none
  /// of their other numbers or their contact goes into the gate. When a
  /// non-Private Person shares one number with a Private contact (the shop
  /// landline added to Mom's contact), only that number is gated: later
  /// calls on it are ignored, and the Person and their past Calls stay. SPEC
  /// does not cover a shared number; this keeps "Mark as Private" a choice
  /// the User makes, with the prompt on the Person page.
  ///
  /// Matches against the Private contacts' numbers in one query, so Memory's
  /// own numbers are not hashed. Reads no contacts and scans nothing when
  /// no Saved contact is Private: an Unsaved person marked Private was
  /// erased when marked, and every ingest checks the gate first.
  ///
  /// Safe against an ingest running at the same time: the new HMACs are
  /// committed first, and every ingest checks the gate inside its own write
  /// transaction, so a Call either lands before them (and is found here) or
  /// is refused. Each erase checks again, inside its own transaction, that
  /// the Person is still Private.
  Future<PrivateResync> resyncPrivateContacts(ContactsSource contacts) async {
    final gate = store.gate;
    final r = await gate.resyncContactNumbers(contacts);
    final db = store.m.db;
    if (db.select('SELECT 1 FROM private_contact LIMIT 1').isEmpty) return PrivateResync(added: r.added);
    // Candidates only: each erase below decides inside its own transaction
    // ([_isPrivate]). An Unsaved person on any of these numbers is checked,
    // since their other numbers may have been gated by an earlier mark.
    final ids = [
      for (final row in db.select(
        'SELECT p.id FROM person p JOIN private_contact pc ON pc.lookup_key = p.contact_lookup_key '
        'UNION SELECT pp.person_id FROM person_phone pp JOIN person p ON p.id = pp.person_id '
        'WHERE p.contact_lookup_key IS NULL AND pp.e164 IN (SELECT value FROM json_each(?)) ORDER BY 1',
        [jsonEncode(r.numbers.toList())],
      ))
        row.values.first as int,
    ];
    final erasedPeople = <int>[];
    final erasedCalls = <int>[];
    for (final id in ids) {
      final d = await _erase(id, makePrivate: true, onlyIf: _isPrivate);
      if (!d.deleted) continue;
      erasedPeople.add(id);
      erasedCalls.addAll(d.callIds);
    }
    final droppedChats = WhatsAppStore(store.m, gate: gate, clock: store.clock).dropPrivate(contacts: r.contacts);
    return PrivateResync(
      added: r.added,
      erasedPersonIds: erasedPeople,
      erasedCallIds: erasedCalls,
      replacedKeys: r.replacedKeys,
      droppedChats: droppedChats,
    );
  }

  /// "Mark as Private" for someone the Private picker just made Private
  /// (their contact or numbers are in the gate already): erases them only
  /// if they are Private by the same rule as the resume resync, read inside
  /// the erase transaction. A Saved contact who only shares a gated number
  /// is kept, with nothing of theirs added to the gate.
  Future<DeletionResult> markPrivateIfPrivate(int personId) =>
      _erase(personId, makePrivate: true, onlyIf: _isPrivate);

  /// Read inside the erase transaction: Private by their Saved contact, or
  /// an Unsaved person with no number left outside the gate.
  bool _isPrivate(PersonRow person, List<String> phones) {
    final key = person.contactLookupKey;
    if (key != null) return store.gate.isPrivateContact(key);
    return phones.isNotEmpty && phones.every(store.gate.isPrivate);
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

  Future<DeletionResult> _erase(int personId,
      {required bool makePrivate, bool Function(PersonRow person, List<String> phones)? onlyIf}) async {
    final m = store.m;
    final erase = store.tx(() {
      final person = store.people.byId(personId);
      if (person == null) return null;
      final phones = store.people.phones(personId);
      if (onlyIf != null && !onlyIf(person, phones)) return null;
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
      // A number they called from can be someone else's by now.
      final calledFrom = {
        ...phones,
        for (final r in m.db.select('SELECT DISTINCT e164 FROM call WHERE person_id = ?', [personId])) r['e164'] as String,
      };
      // Meta rows keyed by their Call ids: a reused id must not inherit one.
      final callIds = [for (final r in m.db.select('SELECT id FROM call WHERE person_id = ?', [personId])) r['id'] as int];
      for (final id in callIds) {
        deleteCallMeta(m, id);
      }
      // Their chat accounts and what was found in their messages go with the
      // row (cascade); a Private person's later messages are dropped too.
      final chatKeys = [
        if (makePrivate && !person.isSample)
          for (final r in m.db.select('SELECT kind, account_id, external_id FROM chat_person WHERE person_id = ?', [personId]))
            chatUserKey(r['kind'] as String, r['account_id'] as String, r['external_id'] as String),
      ];
      if (makePrivate) {
        final slackDms = [
          for (final r in m.db.select(
            "SELECT cs.external_id FROM chat_source cs JOIN chat_person cp "
            "ON cp.kind = 'slack' AND cp.person_id = ? "
            'AND cs.account_id = cp.account_id AND cs.other_user_id = cp.external_id '
            "WHERE cs.kind = 'slack' AND cs.type = 'dm'",
            [personId],
          ))
            r['external_id'] as String,
        ];
        if (slackDms.isNotEmpty) {
          final chatStore = ChatStore(m, gate: store.gate, clock: store.clock);
          for (final ch in slackDms) {
            chatStore.removeSource(ch);
          }
        }
      }
      // A WhatsApp chat has one person in it, so the whole chat goes.
      m.db.execute(
        "DELETE FROM chat_source WHERE kind = 'whatsapp' AND external_id IN (SELECT external_id FROM chat_person WHERE kind = 'whatsapp' AND person_id = ?)",
        [personId],
      );
      m.db.execute('DELETE FROM meta WHERE key = ?', [liveHelpKey(personId)]);
      m.db.execute('DELETE FROM person WHERE id = ?', [personId]);
      retireGoneCalendarLinks(m);
      // An overlapping call-log re-scan must not re-import their old Calls
      // (BRAIN_DESIGN 3.4). Later Calls from a deleted (not Private) number
      // are still ingested.
      final cutoff = store.clock.nowMs();
      for (final n in calledFrom) {
        final key = deletionCutoffKey(store.gate.hmacOf(n));
        final prev = int.tryParse(m.getMeta(key) ?? '') ?? 0;
        if (cutoff > prev) m.setMeta(key, '$cutoff');
      }
      // A Sample person (Debug seed) leaves nothing in the real gate:
      // "Remove sample Memory" could not take it out again.
      if (makePrivate && !person.isSample) {
        final extra = [...chatKeys, ...phones];
        if (person.contactLookupKey != null) {
          store.gate.addContactKeys(person.contactLookupKey!, extra);
        } else {
          store.gate.addNumbers(extra);
        }
        WhatsAppStore(m, gate: store.gate, clock: store.clock).dropPrivate();
      }
      return (cleanup: _queueCleanup(paths), dialer: dialer, count: paths.length, askTurns: askTurns, callIds: callIds);
    });

    if (erase == null) return const DeletionResult(deleted: false, mentionDialerCopies: false);
    vectors.evict();
    final failed = await _finishCleanup(erase.cleanup);
    final w = widget;
    if (w != null) await store.promises.refreshWidget(w);
    log.log(_tag, LogLevel.info,
        'person ${makePrivate ? 'made private' : 'deleted'}, ${erase.count} files, ${erase.askTurns} Ask turns');

    // The UI tells the User about the dialer's own copies.
    return DeletionResult(
        deleted: true, mentionDialerCopies: erase.dialer, failedFiles: failed, callIds: erase.callIds);
  }

  /// Daily (workmanager) and on app open: deletes expired unpinned audio
  /// (`audio_path` becomes NULL), and unpinned Proof clips whose Call audio
  /// has expired, prunes old finished jobs, and deletes WhatsApp messages
  /// after 30 days. Transcripts, Passages and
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
    WhatsAppStore(m, gate: store.gate, clock: store.clock).sweep();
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
