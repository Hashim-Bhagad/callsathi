/// The ingest commit (SPEC "Ingest commit"): ONE transaction writes turns,
/// Passages, passage_fts, entities, Promises, Tasks, the Person merge,
/// profile_text, person_fts and the brief, after checking that the Call still
/// exists with the same `ingest_rev`.
library;

import 'dart:convert';

import '../chat/settle.dart';
import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/keys.dart';
import '../memory/models.dart';
import '../memory/people.dart';
import '../memory/repositories.dart';
import '../memory/tasks.dart';
import '../memory/values.dart';
import 'call_sides.dart';
import 'chunker.dart';
import 'digest.dart';
import 'live_transcript.dart';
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
  /// With [sides], who spoke when in the same audio, each turn gets its
  /// speaker here, and no digest changes it.
  bool storeTurns(int callId, int rev, List<SttTurn> turns, {CallSides? sides}) => store.tx(() {
    if (!isCurrent(callId, rev)) return false;
    final db = store.m.db;
    db.execute('DELETE FROM turn WHERE call_id = ?', [callId]);
    // New turns have new speaker ids: a "Swap speakers" on the old ones no
    // longer applies.
    db.execute('DELETE FROM meta WHERE key = ?', [userSpeakersKey(callId)]);
    // The batch transcript replaces the live text.
    db.execute('DELETE FROM meta WHERE key = ?', [liveTranscriptKey(callId)]);
    final named = sides?.name(turns);
    if (named != null) turns = named;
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
    if (named != null && named.isNotEmpty) {
      store.m.setMeta(userSpeakersKey(callId), CallSides.userId);
      _labelTurns(callId, CallSides.userId);
    }
    return true;
  });

  /// Labels every turn from the User's speaker id, or as unknown without one.
  void _labelTurns(int callId, String? userSpeakerId) => store.m.db.execute(
    "UPDATE turn SET speaker = CASE WHEN ?1 IS NULL THEN 'unknown' WHEN speaker_id = ?1 THEN 'user' ELSE 'other' END "
    'WHERE call_id = ?2',
    [userSpeakerId, callId],
  );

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
    final turns = store.calls.turns(callId);
    final byIdx = {for (final t in turns) t.idx: t};
    bool sure() => out.speakerConfidence >= speakerConfidenceThreshold && out.userSpeakerId != 'unknown';
    // The sides in [out] are guesses when the model did not know who is who,
    // even if the User's swap settles that next.
    final guessed = !sure();
    out = _keepUserSpeakers(callId, out, byIdx);
    final known = sure();

    // Turns: speaker labels only (text stays as spoken).
    _labelTurns(callId, known ? out.userSpeakerId : null);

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
          if (e.kind == EntityKind.amount && e.unit != otherCurrencyUnit) {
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

    _writePromises(call, out, passageOfTurn, speakersKnown: known, guessed: guessed);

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
    final user = store.m.getMeta(userSpeakersKey(callId));
    _labelTurns(callId, user);
    final writtenPassages = _writePassages(callId, call.personId, chunks, byIdx, const {});
    // What an earlier digest found no longer stands: only the transcript
    // does. The User's confirmed Promises and saved details stay, and so
    // does a live draft summary (never a digest's), and Promises the User
    // marked done or cancelled.
    db.execute('DELETE FROM entity WHERE call_id = ? AND user_saved = 0', [callId]);
    db.execute("DELETE FROM promise WHERE call_id = ? AND user_confirmed = 0 AND status = 'open'", [callId]);
    db.execute(
      'UPDATE call SET ingest_state = ?, proc_version = ?, user_speaker_id = ?, speaker_confidence = ?, '
      'summary_en = CASE WHEN summary_is_draft = 1 THEN summary_en ELSE NULL END, recap_draft = NULL, '
      'scam_signals_json = NULL WHERE id = ?',
      [IngestState.needsReprocessing.wire, failedDigestVersion, user, user == null ? null : 1.0, callId],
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

  /// Who the User is was heard, or is the User's word ("Swap speakers"): a
  /// digest of the same turns keeps it, and Promises the model put on the wrong side are
  /// turned round, so a reprocess neither undoes nor duplicates the swap. A
  /// model that did not know the sides only guessed them: then a Promise stays
  /// on the side it is stored on, and a new one belongs to whoever speaks in
  /// its turn.
  DigestOutput _keepUserSpeakers(int callId, DigestOutput out, Map<int, TurnRow> byIdx) {
    final chosen = store.m.getMeta(userSpeakersKey(callId));
    if (chosen == null) return out;
    final guessed = out.userSpeakerId == 'unknown';
    final stored = guessed ? store.promises.forCall(callId) : const <PromiseRow>[];
    OwedBy side(DigestPromise p) {
      if (!guessed) {
        return chosen == out.userSpeakerId ? p.owedBy : (p.owedBy == OwedBy.user ? OwedBy.other : OwedBy.user);
      }
      final sides = {
        for (final q in stored)
          if (q.turnIdx == p.turnIdx && _samePromise(q, p)) q.owedBy,
      };
      if (sides.length == 1) return sides.single;
      final speaker = byIdx[p.turnIdx]?.speakerId;
      return speaker == null ? p.owedBy : (speaker == chosen ? OwedBy.user : OwedBy.other);
    }

    return DigestOutput(
      userSpeakerId: chosen,
      speakerConfidence: 1.0,
      summary: out.summary,
      passages: out.passages,
      entities: out.entities,
      promises: [for (final p in out.promises) p.withOwedBy(side(p))],
      otherParty: out.otherParty,
      recapDraft: out.recapDraft,
      scamSignals: out.scamSignals,
    );
  }

  /// [promises] without the ones the User already settled, for a digest that
  /// only guessed the sides: the settled row stays as it is, and the same
  /// Promise does not come back on either side.
  /// Each settled commitment answers for one Promise, its own side first.
  List<DigestPromise> _notSettledYet(Iterable<DigestPromise> promises, List<PromiseRow> stored) {
    final open = [
      for (final q in stored)
        if (_settled(q)) ...List.filled(_commitments(q).length, q),
    ];
    bool claim(DigestPromise p, {required bool ownSide}) {
      final i = open.indexWhere((q) => (q.owedBy == p.owedBy) == ownSide && _samePromise(q, p));
      if (i < 0) return false;
      open.removeAt(i);
      return true;
    }

    final left = [
      for (final p in promises)
        if (!claim(p, ownSide: true)) p,
    ];
    // One that is stored on its own side too is a Promise of its own.
    bool storedHere(DigestPromise p) => stored.any((q) => !_settled(q) && q.owedBy == p.owedBy && _samePromise(q, p));
    return [
      for (final p in left)
        if (storedHere(p) || !claim(p, ownSide: false)) p,
    ];
  }

  /// With the sides known: the stored row of its turn and side that each of
  /// [said] is, found again. A row answers for one Promise per commitment it
  /// holds, in the same words before any in other words.
  Map<DigestPromise, PromiseRow> _foundAgain(Iterable<DigestPromise> said, List<PromiseRow> stored) {
    final left = [
      for (final q in stored) ...List.filled(_commitments(q).length, q),
    ];
    final found = <DigestPromise, PromiseRow>{};
    for (final sameWords in [true, false]) {
      for (final p in said) {
        if (found.containsKey(p)) continue;
        final i = left.indexWhere((q) =>
            q.owedBy == p.owedBy &&
            q.turnIdx == p.turnIdx &&
            _samePromise(q, p) &&
            (!sameWords || _commitments(q).any((w) => _normWhat(w) == _normWhat(p.what))));
        if (i >= 0) found[p] = left.removeAt(i);
      }
    }
    return found;
  }

  void _writePromises(
    CallRow c,
    DigestOutput out,
    int? Function(int turnIdx) passageOfTurn, {
    required bool speakersKnown,
    required bool guessed,
  }) {
    final db = store.m.db;
    final stored = store.promises.forCall(c.id);
    final settled = {for (final p in stored) if (_settled(p)) p.extractionKey: p};
    final said = promisesSaidOnce(out.promises, c.startedAt);
    String turnKey(DigestPromise p) => extractionKey(c.id, p.turnIdx, p.owedBy);
    final found = guessed ? const <DigestPromise, PromiseRow>{} : _foundAgain(said, stored);
    // Whether [key] holds a row the User settled that is not [p]. On a guess
    // the settled Promises are out already, so [p] is always another one.
    // With the sides known the row may be [p] in other words, unless another
    // Promise is that row or its turn now has more new ones than the row holds.
    bool taken(String key, DigestPromise p) {
      final q = settled[key];
      if (q == null || q == found[p]) return false;
      if (guessed || found.containsValue(q)) return true;
      final fresh = said.where((s) => !found.containsKey(s) && turnKey(s) == turnKey(p));
      return fresh.length > _commitments(q).length;
    }

    // One row per extraction key; two commitments in one turn by one side merge.
    final merged = <String, DigestPromise>{};
    for (final p in guessed ? _notSettledYet(said, stored) : said) {
      // A Promise found again keeps its row. Any other never goes over a
      // different one the User settled: it gets a row of its own.
      var key = found[p]?.extractionKey ?? turnKey(p);
      for (var n = 2; taken(key, p); n++) {
        key = '${turnKey(p)}:$n';
      }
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
    // Two Promises can have the same words and another amount or day: the one
    // with the same terms is matched first.
    // (On a guess the settled ones are out already, and their rows stay put.)
    final dueAtOf = {
      for (final e in merged.entries) e.key: resolveDueAtMs(e.value.duePhrase, e.value.dueDate, c.startedAt),
    };
    final unclaimed = guessed ? <PromiseRow>[] : settled.values.toList();
    final matchedFor = <String, PromiseRow>{};
    void matchPass(bool Function(MapEntry<String, DigestPromise> e, PromiseRow q) test) {
      for (final e in merged.entries) {
        if (matchedFor.containsKey(e.key)) continue;
        final i = unclaimed.indexWhere((q) => test(e, q));
        if (i >= 0) matchedFor[e.key] = unclaimed.removeAt(i);
      }
    }
    bool sameTerms(MapEntry<String, DigestPromise> e, PromiseRow q) =>
        q.owedBy == e.value.owedBy &&
        _normWhat(q.what) == _normWhat(e.value.what) &&
        q.amountPaise == e.value.amountPaise &&
        q.dueAt == dueAtOf[e.key];
    // The same Promise is stored as one the User has not settled.
    bool stillOpen(MapEntry<String, DigestPromise> e) {
      final f = found[e.value];
      return f != null && !_settled(f) || stored.any((q) => !_settled(q) && sameTerms(e, q));
    }

    matchPass((e, q) => q.extractionKey == e.key && sameTerms(e, q));
    matchPass(sameTerms);
    matchPass((e, q) => q.extractionKey == e.key && q.owedBy == e.value.owedBy && _normWhat(q.what) == _normWhat(e.value.what));
    matchPass((e, q) {
      return !stillOpen(e) && q.owedBy == e.value.owedBy && _normWhat(q.what) == _normWhat(e.value.what);
    });
    // Move these rows before any upserts. A different commitment can
    // take the old turn, regardless of which one the model lists first.
    final pending = <String, DigestPromise>{};
    for (final e in merged.entries) {
      final p = e.value;
      final previous = matchedFor[e.key];
      if (previous != null) {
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
      } else if (!stillOpen(e) && matchedFor.values.any((q) => sameTerms(e, q))) {
        continue; // The settled one, mentioned twice.
      }
      pending[e.key] = p;
    }
    final ids = <int>[];
    for (final e in pending.entries) {
      final p = e.value;
      final dueAt = dueAtOf[e.key];
      // Said again on a later call ("kal tak bhej dunga" twice): the Promise
      // from the earlier call stands, so it is not listed twice.
      if (_standsElsewhere(c, p.owedBy.wire, p.what, p.amountPaise, dueAt)) continue;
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
      // Later messages about it apply on top of what the call says.
      resettleAfterCall(store.m, id);
      syncTaskForPromise(db, id);
    }
  }

  /// Whether this Person already has the same Promise from another Call: same
  /// side, same amount and due day, and the same words once case, spaces and
  /// end punctuation are set aside. It is open, or the User settled it after
  /// [c] began (a call read late): said after that, it is a new Promise.
  bool _standsElsewhere(CallRow c, String owedBy, String what, int? amount, int? dueAt) {
    final want = _normWhat(what);
    // Only a firm one stands in: a Possible Promise, one that needs review,
    // or one from the Sample or a replay never hides a new firm Promise.
    final rows = store.m.db.select(
      "SELECT pr.id, pr.call_id, pr.status, pr.what FROM promise pr JOIN call oc ON oc.id = pr.call_id WHERE pr.person_id = ? AND pr.call_id <> ? "
      "AND pr.owed_by = ? AND pr.amount_paise IS ? AND pr.due_at IS ? "
      'AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) AND oc.is_sample = 0 AND oc.is_replay = 0',
      [c.personId, c.id, owedBy, amount, dueAt, firmPromiseConfidence],
    );
    bool stands(Map<String, Object?> r) {
      if (r['status'] == 'open') return true;
      final at = store.m.getMetaJson(promisesSettledKey(r['call_id'] as int))?['${r['id']}'] as int?;
      return at != null && at > c.startedAt;
    }

    return rows.any((r) => _normWhat(r['what'] as String) == want && stands(r));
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

/// Whether the User already decided on this Promise: confirmed, done or
/// cancelled.
bool _settled(PromiseRow p) => p.userConfirmed || p.status != 'open';

/// What [p] commits to: two commitments in one turn are stored as one row.
List<String> _commitments(PromiseRow p) => p.what.split('; ');

/// Whether [p] is the stored Promise [q], or one of its commitments, found
/// again, whatever side each is on: the same amount, and the same words. In
/// the same turn the words may be put another way, if there is an amount or
/// half of them are shared.
bool _samePromise(PromiseRow q, DigestPromise p) {
  final parts = _commitments(q);
  if (parts.length > 1 && q.turnIdx == p.turnIdx && parts.any((w) => _normWhat(w) == _normWhat(p.what))) return true;
  if (q.amountPaise != p.amountPaise) return false;
  if (_normWhat(q.what) == _normWhat(p.what)) return true;
  if (q.turnIdx != p.turnIdx) return false;
  if (p.amountPaise != null) return true;
  final a = _normWhat(q.what).split(' ').toSet(), b = _normWhat(p.what).split(' ').toSet();
  return a.intersection(b).length * 2 >= a.union(b).length;
}

String _normWhat(String s) => normPromiseWhat(s);
