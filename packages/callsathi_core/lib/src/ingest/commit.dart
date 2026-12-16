/// The ingest commit (SPEC "Ingest commit"): ONE transaction writes turns,
/// Passages, passage_fts, entities, Promises, Tasks, the Person merge,
/// profile_text, person_fts and the brief, after checking that the Call still
/// exists with the same `ingest_rev`.
library;

import 'dart:convert';

import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/keys.dart';
import '../memory/models.dart';
import '../memory/people.dart';
import '../memory/repositories.dart';
import '../memory/tasks.dart';
import '../memory/values.dart';
import 'chunker.dart';
import 'digest.dart';
import 'stt.dart';

/// Below this, speakers are stored as unknown and Promises need review.
const double speakerConfidenceThreshold = 0.7;

class IngestCommitter {
  IngestCommitter(this.store);
  final MemoryStore store;

  /// True when the Call exists and still has [rev]. A late result for a
  /// deleted or reprocessed Call fails this and writes nothing.
  bool isCurrent(int callId, int rev) =>
      store.m.db.select('SELECT 1 FROM call WHERE id = ? AND ingest_rev = ?', [callId, rev]).isNotEmpty;

  /// Stores speech-to-text turns unchanged (speakers unknown until the digest).
  bool storeTurns(int callId, int rev, List<SttTurn> turns) => store.tx(() {
    if (!isCurrent(callId, rev)) return false;
    final db = store.m.db;
    db.execute('DELETE FROM turn WHERE call_id = ?', [callId]);
    // New turns have new speaker ids: a "Swap speakers" on the old ones no
    // longer applies.
    db.execute('DELETE FROM meta WHERE key = ?', [userSpeakersKey(callId)]);
    if (turns.isNotEmpty) {
      final stmt = db.prepare(
        'INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, ?, ?, ?, ?)',
      );
      try {
        for (final (i, t) in turns.indexed) {
          stmt.execute([callId, i, t.speakerId, 'unknown', t.startMs, t.endMs, t.text]);
        }
      } finally {
        stmt.close();
      }
    }
    return true;
  });

  /// Writes the digest. Returns false (writing nothing) when the Call is gone
  /// or its rev changed.
  bool commitDigest({
    required int callId,
    required int rev,
    required List<Chunk> chunks,
    required DigestOutput out,
    required String procVersion,
  }) => store.tx(() {
    if (!isCurrent(callId, rev)) return false;
    final db = store.m.db;
    final call = store.calls.byId(callId);
    if (call == null) return false;
    out = _keepUserSpeakers(callId, out);
    final turns = store.calls.turns(callId);
    final byIdx = {for (final t in turns) t.idx: t};
    final known = out.speakerConfidence >= speakerConfidenceThreshold && out.userSpeakerId != 'unknown';

    // Turns: speaker labels only (text stays as spoken).
    if (!known) {
      db.execute("UPDATE turn SET speaker = 'unknown' WHERE call_id = ?", [callId]);
    } else {
      db.execute("UPDATE turn SET speaker = CASE WHEN speaker_id = ? THEN 'user' ELSE 'other' END WHERE call_id = ?", [
        out.userSpeakerId,
        callId,
      ]);
    }

    final writtenPassages = _writePassages(callId, call.personId, chunks, byIdx, {
      for (final p in out.passages) p.id: p,
    });
    final passageIds = {for (final p in writtenPassages) p.idx: p.id};
    int? passageOfTurn(int turnIdx) {
      for (final c in chunks) {
        if (turnIdx >= c.turnFrom && turnIdx <= c.turnTo) return passageIds[c.idx];
      }
      return null;
    }

    // Entities. Amounts in paise, parsed in Dart from what was said when possible.
    db.execute('DELETE FROM entity WHERE call_id = ? AND user_saved = 0', [callId]);
    final op = out.otherParty;
    if (out.entities.isNotEmpty || op != null) {
      final insEntity = db.prepare(
        'INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit, value_date, t_ms) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      );
      try {
        for (final e in out.entities) {
          num? value = e.valueNum;
          var unit = e.unit;
          String? date = e.valueDate;
          if (e.kind == EntityKind.amount) {
            value = parseAmountPaise(e.rawText) ?? e.valueNum;
            unit = 'paise';
          } else if (e.kind == EntityKind.date) {
            final iso = parseIsoDate(e.valueDate);
            date = iso != null ? isoDate(iso) : _iso(resolveDuePhrase(e.rawText, call.startedAt));
          }
          insEntity.execute([
            passageIds[e.passageId],
            callId,
            e.turnIdx,
            e.kind.wire,
            e.rawText,
            value,
            unit,
            date,
            byIdx[e.turnIdx]?.tStartMs,
          ]);
        }

        // What the Other party said about themselves (Person merge input).
        if (op != null) {
          final ev = op.evidenceTurnIdx;
          final self = known && ev != null && byIdx[ev]?.speakerId != null && byIdx[ev]!.speakerId != out.userSpeakerId;
          final unit = self ? OtherPartyUnit.selfIntro : OtherPartyUnit.said;
          final evPassage = ev == null ? null : passageOfTurn(ev);
          final evMs = ev == null ? null : byIdx[ev]?.tStartMs;
          for (final (kind, text) in [
            (EntityKind.name, op.nameSaid),
            (EntityKind.role, op.role),
            (EntityKind.org, op.org),
          ]) {
            if (text == null || text.trim().isEmpty) continue;
            insEntity.execute([evPassage, callId, ev, kind.wire, text.trim(), op.confidence, unit, null, evMs]);
          }
        }
      } finally {
        insEntity.close();
      }
    }

    _writePromises(call, out, known, passageOfTurn);

    // Scam signals, each quoted from the original turn. Signals in the
    // User's own turns never count against the Other party.
    final signals = [
      for (final s in out.scamSignals)
        if (!(known && byIdx[s.turnIdx]?.speakerId == out.userSpeakerId))
          ScamSignal(category: s.category, turnIdx: s.turnIdx, quote: byIdx[s.turnIdx]?.textOriginal),
    ];

    db.execute(
      'UPDATE call SET user_speaker_id = ?, speaker_confidence = ?, summary_en = ?, summary_is_draft = 0, recap_draft = ?, '
      'scam_signals_json = ?, ingest_state = ?, proc_version = ? WHERE id = ?',
      [
        out.userSpeakerId, out.speakerConfidence, jsonEncode(out.summary), out.recapDraft, //
        jsonEncode([for (final s in signals) s.toJson()]), IngestState.indexed.wire, procVersion, callId,
      ],
    );

    store.refresher.refresh(call.personId);
    _writeSearchText(call, writtenPassages);
    return true;
  });

  /// Both digest attempts failed: keep the transcript searchable by its
  /// original words and flag the Call "Needs reprocessing". [failedDigestVersion]
  /// is stored as its proc_version, so the same digest is not tried again
  /// until the digest version changes.
  bool commitTranscriptOnly({
    required int callId,
    required int rev,
    required List<Chunk> chunks,
    String? failedDigestVersion,
  }) => store.tx(() {
    if (!isCurrent(callId, rev)) return false;
    final db = store.m.db;
    final call = store.calls.byId(callId);
    if (call == null) return false;
    final byIdx = {for (final t in store.calls.turns(callId)) t.idx: t};
    db.execute("UPDATE turn SET speaker = 'unknown' WHERE call_id = ?", [callId]);
    final writtenPassages = _writePassages(callId, call.personId, chunks, byIdx, const {});
    // What an earlier digest found no longer stands: only the transcript
    // does. The User's confirmed Promises and saved details stay, and so
    // does a live draft summary (never a digest's), and Promises the User
    // marked done or cancelled.
    db.execute('DELETE FROM entity WHERE call_id = ? AND user_saved = 0', [callId]);
    db.execute("DELETE FROM promise WHERE call_id = ? AND user_confirmed = 0 AND status = 'open'", [callId]);
    db.execute(
      'UPDATE call SET ingest_state = ?, proc_version = ?, user_speaker_id = NULL, speaker_confidence = NULL, '
      'summary_en = CASE WHEN summary_is_draft = 1 THEN summary_en ELSE NULL END, recap_draft = NULL, '
      'scam_signals_json = NULL WHERE id = ?',
      [IngestState.needsReprocessing.wire, failedDigestVersion, callId],
    );
    store.refresher.refresh(call.personId);
    _writeSearchText(call, writtenPassages);
    return true;
  });

  List<_WrittenPassage> _writePassages(
    int callId,
    int personId,
    List<Chunk> chunks,
    Map<int, TurnRow> byIdx,
    Map<int, DigestPassage> digest,
  ) {
    final db = store.m.db;
    // Saved details point at the Passage they came from, which cascades:
    // unlink them first, and link them (and Promises and Proof clips, which
    // have no cascade) to the new Passages after.
    db.execute('UPDATE entity SET passage_id = NULL WHERE call_id = ? AND user_saved = 1', [callId]);
    db.execute('DELETE FROM passage WHERE call_id = ?', [callId]); // the trigger clears passage_fts
    if (chunks.isEmpty) {
      db.execute('UPDATE promise SET passage_id = NULL WHERE call_id = ?', [callId]);
      db.execute('UPDATE proof_clip SET passage_id = NULL WHERE call_id = ?', [callId]);
      return const [];
    }
    final out = <_WrittenPassage>[];
    final stmt = db.prepare(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    );
    try {
      for (final c in chunks) {
        final original = [
          for (var i = c.turnFrom; i <= c.turnTo; i++)
            if (byIdx[i] != null) byIdx[i]!.textOriginal,
        ].join('\n');
        final d = digest[c.idx];
        final kw = d?.keywordsEn.join(' ');
        stmt.execute([callId, personId, c.idx, c.turnFrom, c.turnTo, c.startMs, c.endMs, original, d?.rewriteEn, kw]);
        out.add(_WrittenPassage(db.lastInsertRowId, c.idx, original, d?.rewriteEn, kw ?? ''));
      }
    } finally {
      stmt.close();
    }
    const byTurn = 'SELECT p.id FROM passage p WHERE p.call_id = ?1 AND p.turn_from <= turn_idx AND p.turn_to >= turn_idx LIMIT 1';
    db.execute('UPDATE entity SET passage_id = ($byTurn) WHERE call_id = ?1 AND user_saved = 1 AND turn_idx IS NOT NULL', [callId]);
    db.execute('UPDATE promise SET passage_id = ($byTurn) WHERE call_id = ?1', [callId]);
    db.execute(
      'UPDATE proof_clip SET passage_id = (SELECT p.id FROM passage p WHERE p.call_id = ?1 '
      'AND p.t_start_ms <= proof_clip.t_start_ms AND p.t_end_ms >= proof_clip.t_start_ms ORDER BY p.idx LIMIT 1) '
      'WHERE call_id = ?1',
      [callId],
    );
    return out;
  }

  /// "Swap speakers" is the User's word on who is who: a later digest of the
  /// same turns keeps it, and Promises the model put on the wrong side are
  /// turned round, so a reprocess neither undoes nor duplicates the swap.
  DigestOutput _keepUserSpeakers(int callId, DigestOutput out) {
    final chosen = store.m.getMeta(userSpeakersKey(callId));
    if (chosen == null || chosen == out.userSpeakerId) return out;
    final flip = out.userSpeakerId != 'unknown';
    return DigestOutput(
      userSpeakerId: chosen,
      speakerConfidence: 1.0,
      summary: out.summary,
      passages: out.passages,
      entities: out.entities,
      promises: [
        for (final p in out.promises)
          flip
              ? DigestPromise(
                  owedBy: p.owedBy == OwedBy.user ? OwedBy.other : OwedBy.user,
                  what: p.what,
                  turnIdx: p.turnIdx,
                  confidence: p.confidence,
                  amountPaise: p.amountPaise,
                  dueDate: p.dueDate,
                  duePhrase: p.duePhrase,
                )
              : p,
      ],
      otherParty: out.otherParty,
      recapDraft: out.recapDraft,
      scamSignals: out.scamSignals,
    );
  }

  void _writePromises(
    CallRow c,
    DigestOutput out,
    bool speakersKnown,
    int? Function(int turnIdx) passageOfTurn,
  ) {
    final db = store.m.db;
    // One row per extraction key; two commitments in one turn by one side merge.
    final merged = <String, DigestPromise>{};
    for (final p in _saidOnce(out.promises, c.startedAt)) {
      final key = extractionKey(c.id, p.turnIdx, p.owedBy);
      final prev = merged[key];
      merged[key] = prev == null
          ? p
          : DigestPromise(
              owedBy: p.owedBy,
              what: '${prev.what}; ${p.what}',
              turnIdx: p.turnIdx,
              // The less sure of the two: a tentative one never becomes firm.
              confidence: prev.confidence < p.confidence ? prev.confidence : p.confidence,
              amountPaise: prev.amountPaise ?? p.amountPaise,
              dueDate: prev.dueDate ?? p.dueDate,
              duePhrase: prev.duePhrase ?? p.duePhrase,
            );
    }
    // A new digest can move a Promise to another turn, or mention it
    // twice. Keep the User's decision even if the extraction key changed.
    final actedOn = {
      for (final p in store.promises.forCall(c.id))
        if (p.status != 'open' || p.userConfirmed) (p.owedBy, _normWhat(p.what)): p,
    };
    // Move these rows before any upserts. A different commitment can
    // take the old turn, regardless of which one the model lists first.
    final matched = <int>{};
    final pending = <String, DigestPromise>{};
    for (final e in merged.entries) {
      final p = e.value;
      final previous = actedOn[(p.owedBy, _normWhat(p.what))];
      if (previous != null) {
        if (!matched.add(previous.id)) continue;
        if (previous.extractionKey != e.key) {
          // An old draft at this key would otherwise become a second
          // copy. Never displace a row the User has acted on.
          db.execute(
            "DELETE FROM promise WHERE extraction_key = ? AND user_confirmed = 0 AND status = 'open'",
            [e.key],
          );
          db.execute(
            'UPDATE OR IGNORE promise SET extraction_key = ?, turn_idx = ?, passage_id = ? WHERE id = ?',
            [e.key, p.turnIdx, passageOfTurn(p.turnIdx), previous.id],
          );
          if (db.updatedRows == 0) continue;
        }
        if (previous.status != 'open') continue;
      }
      pending[e.key] = p;
    }
    final ids = <int>[];
    for (final e in pending.entries) {
      final p = e.value;
      final dueAt = resolveDueAtMs(p.duePhrase, p.dueDate, c.startedAt);
      // Said again on a later call ("kal tak bhej dunga" twice): the open
      // Promise from the earlier call stands, so it is not listed twice.
      if (_openElsewhere(c, p.owedBy.wire, p.what, p.amountPaise, dueAt)) continue;
      db.execute(
        'INSERT INTO promise(call_id, person_id, passage_id, turn_idx, owed_by, what, amount_paise, due_at, due_phrase, '
        'confidence, needs_review, extraction_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
        'ON CONFLICT(extraction_key) DO UPDATE SET passage_id = excluded.passage_id, turn_idx = excluded.turn_idx, '
        'what = excluded.what, amount_paise = excluded.amount_paise, due_at = excluded.due_at, due_phrase = excluded.due_phrase, '
        'confidence = excluded.confidence, '
        'needs_review = CASE WHEN promise.user_confirmed = 1 THEN 0 ELSE excluded.needs_review END',
        [
          c.id, c.personId, passageOfTurn(p.turnIdx), p.turnIdx, p.owedBy.wire, p.what, p.amountPaise, //
          dueAt, p.duePhrase, p.confidence, speakersKnown ? 0 : 1, e.key,
        ],
      );
      ids.add(db.select('SELECT id FROM promise WHERE extraction_key = ?', [e.key]).first['id'] as int);
    }
    // Promises from an earlier digest that this one no longer finds go,
    // unless the User confirmed them or marked them done or cancelled.
    final keep = ids.isEmpty ? '-1' : ids.join(',');
    db.execute(
      "DELETE FROM promise WHERE call_id = ? AND user_confirmed = 0 AND status = 'open' AND id NOT IN ($keep)",
      [c.id],
    );
    for (final id in ids) {
      syncTaskForPromise(db, id);
    }
  }

  /// Whether this Person already has the same open Promise from another
  /// Call: same side, same amount and due day, and the same words once case,
  /// spaces and end punctuation are set aside.
  bool _openElsewhere(CallRow c, String owedBy, String what, int? amount, int? dueAt) {
    final want = _normWhat(what);
    // Only a firm one stands in: a Possible Promise, one that needs review,
    // or one from the Sample or a replay never hides a new firm Promise.
    final rows = store.m.db.select(
      "SELECT pr.what FROM promise pr JOIN call oc ON oc.id = pr.call_id WHERE pr.person_id = ? AND pr.call_id <> ? "
      "AND pr.status = 'open' AND pr.owed_by = ? AND pr.amount_paise IS ? AND pr.due_at IS ? "
      'AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) AND oc.is_sample = 0 AND oc.is_replay = 0',
      [c.personId, c.id, owedBy, amount, dueAt, firmPromiseConfidence],
    );
    return rows.any((r) => _normWhat(r['what'] as String) == want);
  }

  /// Embedding text and passage_fts rows (rewrite, keywords, Person text,
  /// original), written after the Person merge so the names are current. The
  /// Person text of their older Passages is refreshed too (only for rows whose
  /// person_text actually differs, avoiding unnecessary FTS5 re-indexing).
  void _writeSearchText(CallRow call, List<_WrittenPassage> passages) {
    final db = store.m.db;
    final person = store.people.byId(call.personId);
    if (person == null) return;
    final personText = passagePersonText(person);
    final title = callTitle(person, call);
    if (passages.isNotEmpty) {
      final updEmbed = db.prepare('UPDATE passage SET embed_text = ? WHERE id = ?');
      final insFts = db.prepare(
        'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (?, ?, ?, ?, ?)',
      );
      try {
        for (final p in passages) {
          if (p.rewriteEn != null) {
            updEmbed.execute([
              EmbedText.passage(callTitle: title, rewriteEn: p.rewriteEn!, keywords: p.keywordsEn),
              p.id,
            ]);
          }
          insFts.execute([p.id, p.rewriteEn ?? '', p.keywordsEn, personText, p.textOriginal]);
        }
      } finally {
        updEmbed.close();
        insFts.close();
      }
    }
    refreshPassagePersonText(store.m, person, exceptCallId: call.id);
  }

  static String? _iso(DateTime? d) => d == null ? null : isoDate(d);
}

class _WrittenPassage {
  const _WrittenPassage(this.id, this.idx, this.textOriginal, this.rewriteEn, this.keywordsEn);
  final int id;
  final int idx;
  final String textOriginal;
  final String? rewriteEn;
  final String keywordsEn;
}

/// "Call with Raju (courier, unsaved), 3 Dec 2026, incoming"
String callTitle(PersonRow person, CallRow call) {
  final name = person.displayName?.isNotEmpty == true ? person.displayName! : 'an unsaved number';
  final tags = [if (person.role != null) person.role!, person.isSavedContact ? 'saved' : 'unsaved'].join(', ');
  final dir = switch (call.direction) {
    CallDirection.incoming => 'incoming',
    CallDirection.outgoing => 'outgoing',
    CallDirection.missed => 'missed',
  };
  return 'Call with $name ($tags), ${formatLongDate(call.startedAt)}, $dir';
}

/// [promises] with one said twice in the call ("kal bhej dunga", then "haan,
/// kal pakka") kept once: the same side and words, and no amount or due day
/// that differs. A firm one stays over a Possible one, then the one that says
/// more, then the first.
List<DigestPromise> _saidOnce(List<DigestPromise> promises, int callStartMs) {
  int? due(DigestPromise p) => resolveDueAtMs(p.duePhrase, p.dueDate, callStartMs);
  bool clash<T>(T? a, T? b) => a != null && b != null && a != b;
  bool same(DigestPromise a, DigestPromise b) {
    final (dueA, dueB) = (due(a), due(b));
    return a.owedBy == b.owedBy &&
        _normWhat(a.what) == _normWhat(b.what) &&
        !clash(a.amountPaise, b.amountPaise) &&
        !clash(dueA == null ? null : istDate(dueA), dueB == null ? null : istDate(dueB));
  }

  int weight(DigestPromise p) =>
      (p.confidence >= firmPromiseConfidence ? 4 : 0) +
      (p.amountPaise == null ? 0 : 1) +
      (due(p) == null ? 0 : 1) +
      (dueTimeOfDayMinutes(p.duePhrase) == null ? 0 : 1);

  final once = <DigestPromise>[];
  for (final p in promises) {
    final i = once.indexWhere((q) => same(p, q));
    if (i < 0) {
      once.add(p);
    } else if (weight(p) > weight(once[i])) {
      once[i] = p;
    }
  }
  return once;
}

/// A Promise's words with case, spaces and end punctuation set aside.
String _normWhat(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[\s.!?,।]+$'), '').trim();
