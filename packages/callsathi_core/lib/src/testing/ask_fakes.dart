/// Seeded Memory databases for retrieval and Ask agent tests, written with
/// plain SQL against schema v1 (no ingestion code needed).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../llm/fireworks.dart';
import '../memory/database.dart';
import '../memory/vector_index.dart';
import 'fakes.dart';

class SeedEntity {
  const SeedEntity(this.kind, this.rawText, {this.valueNum, this.unit, this.valueDate, this.tMs});
  final String kind;
  final String rawText;
  final num? valueNum;
  final String? unit;
  final String? valueDate;
  final int? tMs;
}

/// Writes Persons, Calls, Passages (with FTS rows and BLOB embeddings from
/// [FakeEmbeddingApi.vectorFor]), entities, Promises, Tasks and Notes.
///
/// When [index] is set, every vector is also passed to `VectorIndex.upsert`,
/// as ingestion does.
class AskSeed {
  AskSeed(this.mdb, {FakeEmbeddingApi? embeddings, this.index}) : embeddings = embeddings ?? FakeEmbeddingApi();

  final MemoryDatabase mdb;
  final FakeEmbeddingApi embeddings;
  VectorIndex? index;

  int _nextId(String table) => mdb.db.select('SELECT coalesce(max(id), 0) + 1 AS n FROM $table').first['n'] as int;

  /// 12:00 UTC on [day] of [month] 2026 (the same date in any time zone
  /// from UTC-11 to UTC+11).
  static int at(int month, int day, {int hour = 12, int minute = 0}) =>
      DateTime.utc(2026, month, day, hour, minute).millisecondsSinceEpoch;

  int person({
    String? name,
    String nameSource = 'inferred',
    String? role,
    String? org,
    List<String> aliases = const [],
    List<String> phones = const [],
    String? profileText,
    int callCount = 0,
    int? lastCallAt,
    Map<String, Object?>? brief,
    bool embed = true,
    int updatedAt = 1765000000000,
  }) {
    final profile = profileText ?? [name, role, org, ...aliases].whereType<String>().join(', ');
    final vec = embed ? embeddings.vectorFor(profile) : null;
    mdb.db.execute(
      'INSERT INTO person(display_name, name_source, role, role_confidence, role_source, org, aliases_json, '
      'profile_text, profile_vec, brief_json, call_count, last_call_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        name,
        nameSource,
        role,
        role == null ? null : 0.9,
        role == null ? null : 'inferred',
        org,
        jsonEncode(aliases),
        profile,
        vec == null ? null : vectorToBlob(vec),
        brief == null ? null : jsonEncode(brief),
        callCount,
        lastCallAt,
        updatedAt,
      ],
    );
    final id = mdb.db.lastInsertRowId;
    mdb.db.execute(
      'INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) VALUES (?, ?, ?, ?, ?, ?)',
      [id, name ?? '', role ?? '', org ?? '', aliases.join(' '), profile],
    );
    for (final p in phones) {
      mdb.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [p, id]);
    }
    if (vec != null) index?.upsert(VectorKind.person, id, vec);
    return id;
  }

  int call({
    required int personId,
    required int startedAt,
    String direction = 'in',
    int durationS = 180,
    String? e164,
    List<String>? summary,
    String? audioPath,
    int? audioExpiresAt,
    bool pinned = false,
  }) {
    final phone = e164 ??
        (mdb.db.select('SELECT e164 FROM person_phone WHERE person_id = ? ORDER BY e164 LIMIT 1', [personId])
            .firstOrNull?['e164'] as String?) ??
        '+910000000000';
    mdb.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, summary_en, '
      'audio_path, audio_source, audio_expires_at, pinned, ingest_state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        personId,
        'seed:${_nextId('call')}',
        phone,
        direction,
        startedAt,
        startedAt + durationS * 1000,
        durationS,
        summary == null ? null : jsonEncode(summary),
        audioPath,
        audioPath == null ? 'none' : 'dialer',
        audioExpiresAt,
        pinned ? 1 : 0,
        'done',
      ],
    );
    return mdb.db.lastInsertRowId;
  }

  int passage({
    required int callId,
    required int idx,
    required String textOriginal,
    String? rewriteEn,
    List<String> keywords = const [],
    int? tStartMs,
    int? tEndMs,
    List<SeedEntity> entities = const [],
    bool embed = true,
  }) {
    final c = mdb.db.select(
      'SELECT c.person_id, c.started_at, p.display_name, p.role, p.aliases_json FROM call c '
      'JOIN person p ON p.id = c.person_id WHERE c.id = ?',
      [callId],
    ).first;
    final personId = c['person_id'] as int;
    final name = c['display_name'] as String?;
    final role = c['role'] as String?;
    final aliases = [for (final a in jsonDecode(c['aliases_json'] as String) as List) '$a'];
    final kw = keywords.join(' ');
    final title = 'Call with ${[name, role].whereType<String>().join(' ')}';
    final embedText = EmbedText.passage(callTitle: title, rewriteEn: rewriteEn ?? textOriginal, keywords: kw);
    final start = tStartMs ?? idx * 20000;
    final vec = embed ? embeddings.vectorFor(embedText) : null;
    mdb.db.execute(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, '
      'rewrite_en, keywords_en, embed_text, embedding, embed_ver) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        callId,
        personId,
        idx,
        idx * 2,
        idx * 2 + 1,
        start,
        tEndMs ?? start + 18000,
        textOriginal,
        rewriteEn,
        kw,
        embedText,
        vec == null ? null : vectorToBlob(vec),
        vec == null ? null : embeddings.modelId,
      ],
    );
    final id = mdb.db.lastInsertRowId;
    mdb.db.execute(
      'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (?, ?, ?, ?, ?)',
      [id, rewriteEn ?? '', kw, [name, role, ...aliases].whereType<String>().join(' '), textOriginal],
    );
    for (final e in entities) {
      entity(passageId: id, callId: callId, e: e);
    }
    if (vec != null) index?.upsert(VectorKind.passage, id, vec);
    return id;
  }

  int entity({int? passageId, required int callId, required SeedEntity e}) {
    mdb.db.execute(
      'INSERT INTO entity(passage_id, call_id, kind, raw_text, value_num, unit, value_date, t_ms) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [passageId, callId, e.kind, e.rawText, e.valueNum, e.unit, e.valueDate, e.tMs],
    );
    return mdb.db.lastInsertRowId;
  }

  int promise({
    required int callId,
    required int personId,
    int? passageId,
    required String owedBy,
    required String what,
    int? amountPaise,
    int? dueAt,
    String? duePhrase,
    String status = 'open',
    double confidence = 0.9,
    int turnIdx = 0,
  }) {
    mdb.db.execute(
      'INSERT INTO promise(call_id, person_id, passage_id, turn_idx, owed_by, what, amount_paise, due_at, due_phrase, '
      'status, confidence, extraction_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [callId, personId, passageId, turnIdx, owedBy, what, amountPaise, dueAt, duePhrase, status, confidence,
        'seed:${_nextId('promise')}'],
    );
    return mdb.db.lastInsertRowId;
  }

  int task({required int promiseId, required String title, int? dueAt, String state = 'draft'}) {
    mdb.db.execute('INSERT INTO task(promise_id, title, due_at, state) VALUES (?, ?, ?, ?)', [promiseId, title, dueAt, state]);
    return mdb.db.lastInsertRowId;
  }

  /// A Note with sections; returns the section ids.
  List<int> note({int? personId, String kind = 'general', String? title, required List<(String?, String)> sections}) {
    mdb.db.execute(
      'INSERT INTO note(person_id, kind, title, body, updated_at) VALUES (?, ?, ?, ?, ?)',
      [personId, kind, title, sections.map((s) => s.$2).join('\n\n'), 1765000000000],
    );
    final noteId = mdb.db.lastInsertRowId;
    final ids = <int>[];
    for (var i = 0; i < sections.length; i++) {
      final (heading, body) = sections[i];
      final vec = embeddings.vectorFor('${heading ?? ''} $body');
      mdb.db.execute('INSERT INTO note_section(note_id, idx, heading, body, embedding) VALUES (?, ?, ?, ?, ?)',
          [noteId, i, heading, body, vectorToBlob(vec)]);
      final id = mdb.db.lastInsertRowId;
      mdb.db.execute('INSERT INTO note_fts(rowid, heading, body) VALUES (?, ?, ?)', [id, heading ?? '', body]);
      index?.upsert(VectorKind.noteSection, id, vec);
      ids.add(id);
    }
    return ids;
  }

  /// [n] Passages with random unit vectors (scale tests). Returns their ids.
  List<int> randomPassages(int n, {int seed = 7, int dims = 768}) {
    final rnd = math.Random(seed);
    final pid = person(name: 'Bulk', embed: false);
    final cid = call(personId: pid, startedAt: at(11, 1));
    final ids = <int>[];
    final stmt = mdb.db.prepare(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
      'VALUES (?, ?, ?, 0, 0, 0, 1000, ?, ?)',
    );
    mdb.transaction(() {
      for (var i = 0; i < n; i++) {
        final v = randomUnitVector(rnd, dims);
        stmt.execute([cid, pid, i, 'bulk $i', vectorToBlob(v)]);
        final id = mdb.db.lastInsertRowId;
        index?.upsert(VectorKind.passage, id, v);
        ids.add(id);
      }
    });
    stmt.close();
    return ids;
  }
}

Float32List randomUnitVector(math.Random rnd, int dims) {
  final v = Float32List(dims);
  var s = 0.0;
  for (var i = 0; i < dims; i++) {
    final x = rnd.nextDouble() * 2 - 1;
    v[i] = x;
    s += x * x;
  }
  final n = math.sqrt(s);
  for (var i = 0; i < dims; i++) {
    v[i] = v[i] / n;
  }
  return v;
}

/// The demo Memory used across Ask tests: a dakiya, a tile supplier and a
/// plumber, with amounts, Promises both ways and a pitch Note.
class DemoMemory {
  DemoMemory._(this.seed);
  final AskSeed seed;

  late final int dakiya, ramesh, sunil;
  late final int dakiyaCall, rameshCall1, rameshCall2, sunilCall;
  late final int pDakiya, pTileQuote, pTileDelivery, pTileOld, pPlumber, pPlumberPay;
  late final int promiseUserOwes, promiseOtherOwes;
  late final int taskUserOwes;
  late final List<int> noteSections;

  static DemoMemory build(MemoryDatabase mdb, {FakeEmbeddingApi? embeddings, VectorIndex? index}) {
    final m = DemoMemory._(AskSeed(mdb, embeddings: embeddings, index: index));
    final s = m.seed;
    m.dakiya = s.person(role: 'dakiya', aliases: ['dakiya'], phones: ['+919800000001'], profileText: 'Dakiya, unsaved. Delivers letters and parcels.');
    m.ramesh = s.person(name: 'Ramesh', nameSource: 'saved', role: 'tile supplier', org: 'Shree Tiles', phones: ['+919800000002']);
    m.sunil = s.person(name: 'Sunil', role: 'plumber', phones: ['+919800000003']);

    m.dakiyaCall = s.call(personId: m.dakiya, startedAt: AskSeed.at(12, 1));
    m.pDakiya = s.passage(
      callId: m.dakiyaCall,
      idx: 0,
      textOriginal: 'Other: Bhaiya aapka parcel aaya hai, ghar pe koi hai?',
      rewriteEn: 'Your parcel has arrived, is anyone at home?',
      keywords: ['dakiya', 'postman', 'mailman', 'courier', 'parcel'],
    );

    m.rameshCall1 = s.call(personId: m.ramesh, startedAt: AskSeed.at(12, 3), audioPath: '/data/rec/r1.m4a', audioExpiresAt: AskSeed.at(12, 30));
    m.pTileQuote = s.passage(
      callId: m.rameshCall1,
      idx: 0,
      tStartMs: 134000,
      textOriginal: 'You: Kitna hua? / Ramesh: Bees box ka barah hazaar.',
      rewriteEn: 'Ramesh quoted 12,000 rupees for 20 boxes of tiles.',
      keywords: ['tiles', 'quote', 'price', 'rate', 'boxes'],
      entities: [
        const SeedEntity('amount', 'barah hazaar', valueNum: 12000, unit: 'INR'),
        const SeedEntity('quantity', 'bees box', valueNum: 20, unit: 'box'),
      ],
    );
    m.pTileDelivery = s.passage(
      callId: m.rameshCall1,
      idx: 1,
      tStartMs: 160000,
      textOriginal: 'Ramesh: Parson tak delivery kar dunga. / You: Theek hai, advance bhej deta hoon.',
      rewriteEn: 'Ramesh will deliver the tiles by the day after tomorrow. The User will send an advance.',
      keywords: ['tiles', 'delivery', 'advance'],
      entities: [const SeedEntity('date', 'parson', valueDate: '2026-12-05')],
    );
    m.rameshCall2 = s.call(personId: m.ramesh, startedAt: AskSeed.at(11, 20));
    m.pTileOld = s.passage(
      callId: m.rameshCall2,
      idx: 0,
      textOriginal: 'Ramesh: Naye design aaye hain, dekhne aao.',
      rewriteEn: 'Ramesh says new tile designs have arrived and invites the User to see them.',
      keywords: ['tiles', 'designs', 'showroom'],
    );

    m.sunilCall = s.call(personId: m.sunil, startedAt: AskSeed.at(12, 8));
    m.pPlumber = s.passage(
      callId: m.sunilCall,
      idx: 0,
      textOriginal: 'Sunil: Pipe leak theek kar diya, 800 rupaye.',
      rewriteEn: 'Sunil fixed the pipe leak and charged 800 rupees.',
      keywords: ['plumber', 'pipe', 'leak', 'repair'],
      entities: [const SeedEntity('amount', '800 rupaye', valueNum: 800, unit: 'INR')],
    );
    m.pPlumberPay = s.passage(
      callId: m.sunilCall,
      idx: 1,
      textOriginal: 'You: Kal tak paise bhej dunga.',
      rewriteEn: 'The User will send the money by tomorrow.',
      keywords: ['payment', 'plumber'],
    );

    m.promiseUserOwes = s.promise(
      callId: m.sunilCall,
      personId: m.sunil,
      passageId: m.pPlumberPay,
      owedBy: 'user',
      what: 'Pay Sunil 800 rupees',
      amountPaise: 80000,
      dueAt: AskSeed.at(12, 9),
      duePhrase: 'kal tak',
      turnIdx: 2,
    );
    m.taskUserOwes = s.task(promiseId: m.promiseUserOwes, title: 'Pay Sunil 800 rupees', dueAt: AskSeed.at(12, 9));
    m.promiseOtherOwes = s.promise(
      callId: m.rameshCall1,
      personId: m.ramesh,
      passageId: m.pTileDelivery,
      owedBy: 'other',
      what: 'Deliver 20 boxes of tiles',
      dueAt: AskSeed.at(12, 5),
      duePhrase: 'parson tak',
      turnIdx: 2,
    );
    m.noteSections = s.note(personId: m.ramesh, kind: 'pitch', title: 'Tiles pitch', sections: [
      ('Bulk discount', 'Ask Ramesh for a bulk discount above 50 boxes.'),
      ('Colours', 'Prefer matte grey for the kitchen.'),
    ]);
    return m;
  }
}
