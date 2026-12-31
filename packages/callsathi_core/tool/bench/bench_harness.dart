/// Shared benchmark harness: timing statistics, machine load sampling, and
/// a realistic 2,000-Call / 20,000-Passage / 300-Person encrypted Memory seeder.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';

const defaultVecLibPath = 'native/linux-x64/vec0.so';

/// Fixed 32-byte benchmark cipher key (non-secret test fixture).
Uint8List benchDbKey() => Uint8List.fromList(List.generate(32, (i) => (i * 13 + 7) & 0xff));

/// Reads Linux `/proc/self/status` VmRSS and VmHWM (peak RSS) in MiB,
/// falling back to `ProcessInfo.currentRss` / `ProcessInfo.maxRss`.
({double currentMb, double peakMb}) readMemoryMb() {
  double current = ProcessInfo.currentRss / (1024 * 1024);
  double peak = ProcessInfo.maxRss / (1024 * 1024);
  try {
    final text = File('/proc/self/status').readAsStringSync();
    for (final line in text.split('\n')) {
      if (line.startsWith('VmRSS:')) {
        final kb = int.tryParse(line.replaceAll(RegExp(r'[^0-9]'), ''));
        if (kb != null) current = kb / 1024.0;
      } else if (line.startsWith('VmHWM:')) {
        final kb = int.tryParse(line.replaceAll(RegExp(r'[^0-9]'), ''));
        if (kb != null) peak = kb / 1024.0;
      }
    }
  } catch (_) {}
  return (currentMb: current, peakMb: peak);
}

/// Reads Linux `/proc/loadavg` (1m 5m 15m) plus CPU count, or fallback string.
String machineLoadSummary() {
  final cpus = Platform.numberOfProcessors;
  try {
    final raw = File('/proc/loadavg').readAsStringSync().trim();
    final parts = raw.split(RegExp(r'\s+'));
    if (parts.length >= 3) {
      return 'loadavg=${parts[0]}, ${parts[1]}, ${parts[2]} (cpus=$cpus)';
    }
  } catch (_) {}
  return 'cpus=$cpus';
}

class BenchStats {
  BenchStats({
    required this.name,
    required this.samplesUs,
    this.targetP50Ms,
    this.targetP95Ms,
    this.note = '',
  }) : sortedUs = List<int>.of(samplesUs)..sort();

  final String name;
  final List<int> samplesUs;
  final List<int> sortedUs;
  final double? targetP50Ms;
  final double? targetP95Ms;
  final String note;

  int get n => sortedUs.length;
  double get minMs => sortedUs.isEmpty ? 0 : sortedUs.first / 1000.0;
  double get maxMs => sortedUs.isEmpty ? 0 : sortedUs.last / 1000.0;
  double get meanMs => sortedUs.isEmpty ? 0 : (sortedUs.reduce((a, b) => a + b) / n) / 1000.0;

  double percentileMs(double p) {
    if (sortedUs.isEmpty) return 0;
    final idx = ((p / 100.0) * (sortedUs.length - 1)).round().clamp(0, sortedUs.length - 1);
    return sortedUs[idx] / 1000.0;
  }

  double get p50Ms => percentileMs(50);
  double get p95Ms => percentileMs(95);

  /// Status vs phone target: PASS (<= target/3), WITHIN 3X (<= target), FAIL (> target).
  String get status {
    if (targetP50Ms == null && targetP95Ms == null) return 'info';
    final ok50 = targetP50Ms == null || p50Ms <= targetP50Ms! / 3.0;
    final ok95 = targetP95Ms == null || p95Ms <= targetP95Ms! / 3.0;
    if (ok50 && ok95) return 'PASS';
    final phoneOk50 = targetP50Ms == null || p50Ms <= targetP50Ms!;
    final phoneOk95 = targetP95Ms == null || p95Ms <= targetP95Ms!;
    return (phoneOk50 && phoneOk95) ? 'WITHIN 3X' : 'FAIL';
  }

  String formatRow() {
    String fmt(double? v) => v == null ? '-' : (v < 10 ? v.toStringAsFixed(3) : v.toStringAsFixed(2));
    final target = targetP50Ms == null && targetP95Ms == null
        ? '-'
        : '${targetP50Ms == null ? '-' : '<${targetP50Ms!.toStringAsFixed(0)}ms'} / '
            '${targetP95Ms == null ? '-' : '<${targetP95Ms!.toStringAsFixed(0)}ms'}';
    return '| $name | $target | ${fmt(p50Ms)} ms | ${fmt(p95Ms)} ms | ${fmt(maxMs)} ms | $n | $status | $note |';
  }
}

/// [fn] gets a running index: the warm-up takes the first [warmup], and
/// the timed runs go on from there, so a benchmark that prepares one item
/// for each run never times an item the warm-up already used.
BenchStats measureSync(
  String name,
  void Function(int iter) fn, {
  int warmup = 5,
  int iterations = 40,
  double? targetP50Ms,
  double? targetP95Ms,
  String note = '',
}) {
  for (var i = 0; i < warmup; i++) {
    fn(i);
  }
  final samples = <int>[];
  final sw = Stopwatch();
  for (var i = 0; i < iterations; i++) {
    sw
      ..reset()
      ..start();
    fn(warmup + i);
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  return BenchStats(
    name: name,
    samplesUs: samples,
    targetP50Ms: targetP50Ms,
    targetP95Ms: targetP95Ms,
    note: note,
  );
}

/// [measureSync] for an async [fn]; the index runs the same way.
Future<BenchStats> measureAsync(
  String name,
  Future<void> Function(int iter) fn, {
  int warmup = 3,
  int iterations = 30,
  double? targetP50Ms,
  double? targetP95Ms,
  String note = '',
}) async {
  for (var i = 0; i < warmup; i++) {
    await fn(i);
  }
  final samples = <int>[];
  final sw = Stopwatch();
  for (var i = 0; i < iterations; i++) {
    sw
      ..reset()
      ..start();
    await fn(warmup + i);
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  return BenchStats(
    name: name,
    samplesUs: samples,
    targetP50Ms: targetP50Ms,
    targetP95Ms: targetP95Ms,
    note: note,
  );
}

void printTable(String title, List<BenchStats> rows) {
  stdout.writeln('\n### $title (${machineLoadSummary()})');
  stdout.writeln('| Path | Phone Target (p50 / p95) | p50 | p95 | max | n | Status | Note |');
  stdout.writeln('|---|---:|---:|---:|---:|---:|---|---|');
  for (final r in rows) {
    stdout.writeln(r.formatRow());
  }
}

class SeededScale {
  SeededScale({
    required this.dbPath,
    required this.key,
    required this.peopleCount,
    required this.callsCount,
    required this.passagesCount,
    required this.knownNumbers,
    required this.frequentPersonId,
    required this.sparsePersonId,
    required this.sampleCallId,
    required this.seedMs,
  });

  final String dbPath;
  final Uint8List key;
  final int peopleCount;
  final int callsCount;
  final int passagesCount;
  final List<String> knownNumbers;
  final int frequentPersonId;
  final int sparsePersonId;
  final int sampleCallId;
  final int seedMs;
}

const _roles = [
  'tile supplier', 'plumber', 'courier', 'electrician', 'accountant',
  'landlord', 'mechanic', 'tailor', 'pharmacist', 'carpenter',
  'painter', 'printer', 'caterer', 'florist', 'driver',
  'hardware shop', 'internet technician', 'solar installer', 'packer', 'broker',
];

const _orgs = [
  'Shree Tiles', 'BlueDart', 'DTDC', 'City Pipes', 'Metro Electric',
  'Patel Accounts', 'Apex Motors', 'Kiran Fabrics', 'MedPlus', 'WoodCraft',
  'Asian Decor', 'PrintHub', 'Spice Kitchen', 'GreenLeaf', 'QuickCab',
];

const _firstNames = [
  'Ramesh', 'Suresh', 'Raju', 'Sunil', 'Anil', 'Vikram', 'Deepak', 'Manoj',
  'Kiran', 'Prakash', 'Sandeep', 'Nitin', 'Ajay', 'Vijay', 'Rajesh', 'Mahesh',
  'Kavita', 'Priya', 'Meena', 'Sunita', 'Rekha', 'Neha', 'Pooja', 'Asha',
  'Farhan', 'Imran', 'Arjun', 'Karthik', 'Rohan', 'Nikhil',
];

const _topics = <({String kw, String en, String orig, String item, int amount})>[
  (
    kw: 'tiles quote price rate boxes ceramic',
    en: 'Quoted twelve thousand rupees for twenty boxes of ceramic bathroom tiles, delivery Friday.',
    orig: 'Bhaiya 20 boxes ceramic tiles ka rate 12000 rupaye hai, Friday tak pahuncha denge.',
    item: 'ceramic tiles',
    amount: 1200000,
  ),
  (
    kw: 'dakiya postman mailman parcel courier delivery',
    en: 'Courier called about the registered parcel at the main gate before evening.',
    orig: 'Dakiya bol raha hoon, aapka parcel gate par aaya hai, shaam se pehle le lijiye.',
    item: 'parcel',
    amount: 35000,
  ),
  (
    kw: 'plumber pipe leak tap bathroom repair',
    en: 'Plumber will inspect the kitchen sink pipe leak tomorrow morning around ten.',
    orig: 'Kal subah das baje kitchen pipe leak check karne aata hoon, washer badalna padega.',
    item: 'pipe washer',
    amount: 85000,
  ),
  (
    kw: 'invoice gst payment transfer balance pending',
    en: 'Discussed pending GST invoice settlement and bank transfer receipt for March.',
    orig: 'March ka pending GST invoice clear kar dijiye, balance transfer receipt bhej di hai.',
    item: 'gst invoice',
    amount: 4500000,
  ),
  (
    kw: 'rent deposit flat maintenance society electricity',
    en: 'Confirmed monthly flat rent and society maintenance charges due by the fifth.',
    orig: 'Mahine ka kiraya aur society maintenance panch tarikh tak jama karna hai.',
    item: 'monthly rent',
    amount: 2200000,
  ),
  (
    kw: 'electrician wiring inverter battery backup',
    en: 'Electrician checked inverter battery backup and quoted replacement wire cost.',
    orig: 'Inverter battery check kar li hai, naya wiring ka kharcha teen hazar aayega.',
    item: 'inverter wiring',
    amount: 300000,
  ),
  (
    kw: 'medicine prescription pharmacy tablets clinic',
    en: 'Pharmacist confirmed blood pressure tablets are in stock for evening pickup.',
    orig: 'Aapki dawai stock mein aa gayi hai, shaam ko dukaan se le jaana.',
    item: 'tablets',
    amount: 64000,
  ),
  (
    kw: 'car service brake oil engine garage',
    en: 'Garage mechanic finished engine oil change and front brake pad inspection.',
    orig: 'Gaadi ka engine oil aur brake pad check ho gaya, shaam panch baje ready milegi.',
    item: 'brake pads',
    amount: 540000,
  ),
  (
    kw: 'carpenter wardrobe hinges plywood polish',
    en: 'Carpenter needs four plywood sheets and soft-close hinges for bedroom wardrobe.',
    orig: 'Almari ke liye chaar plywood sheet aur naye hinges mangwane padenge.',
    item: 'plywood sheets',
    amount: 780000,
  ),
  (
    kw: 'wifi router fiber broadband speed technician',
    en: 'Broadband technician scheduled fiber cable splice and router replacement visit.',
    orig: 'Fiber cable mein fault hai, technician dopahar ko router check karega.',
    item: 'fiber router',
    amount: 150000,
  ),
];

/// Seeds an encrypted Memory file on disk at realistic scale:
/// default 300 People, 2,000 Calls, 20,000 Passages (10 per Call).
SeededScale seedScaledMemory({
  required String dbPath,
  int peopleCount = 300,
  int callsCount = 2000,
  int passagesPerCall = 10,
  bool buildVec0 = false,
  String vecLibPath = defaultVecLibPath,
  int seed = 2026,
}) {
  final key = benchDbKey();
  if (buildVec0 && File(vecLibPath).existsSync()) {
    registerSqliteVec(vecLibPath);
  }
  final f = File(dbPath);
  if (f.existsSync()) f.deleteSync();

  final sw = Stopwatch()..start();
  final mdb = MemoryDatabase.open(dbPath, key: key);
  final rnd = math.Random(seed);
  final emb = FakeEmbeddingApi();
  const dims = 768;

  // Precompute a small pool of topic vectors + deterministic random perturbations
  // so seeding 20,000 768-d unit vectors is fast while vectors are realistic & distinct.
  final topicVecs = [for (final t in _topics) emb.vectorFor('${t.en} ${t.kw}')];
  final scratch = Float32List(dims);
  Uint8List perturbedBlob(Float32List base, int salt) {
    var normSq = 0.0;
    final i1 = (salt * 17) % dims;
    final i2 = (salt * 31 + 13) % dims;
    final i3 = (salt * 53 + 29) % dims;
    for (var i = 0; i < dims; i++) {
      var v = base[i];
      if (i == i1) v += 0.15;
      if (i == i2) v -= 0.12;
      if (i == i3) v += 0.09;
      scratch[i] = v;
      normSq += v * v;
    }
    final inv = 1.0 / math.sqrt(normSq);
    for (var i = 0; i < dims; i++) {
      scratch[i] *= inv;
    }
    return vectorToBlob(scratch);
  }

  final knownNumbers = <String>[];
  final personIds = <int>[];
  final personMeta = <int, ({String name, String role, String org, String phone})>{};
  var sampleCallId = 0;

  final baseMs = DateTime.utc(2026, 1, 1, 9, 0).millisecondsSinceEpoch;

  mdb.transaction(() {
    final db = mdb.db;
    final insPerson = db.prepare(
      'INSERT INTO person(display_name, name_source, name_confidence, contact_lookup_key, role, role_confidence, '
      'role_source, org, aliases_json, name_evidence, profile_text, profile_vec, brief_json, call_count, '
      'first_call_at, last_call_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    );
    final insPersonFts = db.prepare(
      'INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) VALUES (?, ?, ?, ?, ?, ?)',
    );
    final insPhone = db.prepare('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)');

    for (var i = 0; i < peopleCount; i++) {
      final first = _firstNames[i % _firstNames.length];
      final name = i < _firstNames.length ? first : '$first ${i + 1}';
      final role = _roles[i % _roles.length];
      final org = _orgs[i % _orgs.length];
      final saved = i % 3 == 0;
      final phone = '+9190000${(10000 + i).toString().padLeft(5, '0')}';
      final aliases = ['${first}ji', '${first}bhai'];
      final profile = '$name, $role, ${saved ? 'saved contact' : 'unsaved'}. Works with $org. Also called ${aliases.join(', ')}.';
      final vec = emb.vectorFor(profile);
      final brief = CallerBrief(
        kind: saved ? BriefKind.known : BriefKind.probably,
        personId: i + 1,
        title: saved ? '$name, $role' : 'Probably: $name, $role',
        subtitle: '6 calls, last on Dec 3',
        lastCallLine: 'Dec 3: ${_topics[i % _topics.length].en}',
        youOwe: i % 4 == 0 ? ['Pay pending balance, by Dec 18'] : const [],
        owedToYou: i % 5 == 0 ? ['Deliver ordered material, by Dec 20'] : const [],
        lastAmountLine: '₹${(i % 20 + 1) * 500} on Dec 3',
        callCount: 6,
        lastCallAtMs: baseMs + i * 86400000,
        isSavedContact: saved,
      );
      insPerson.execute([
        name,
        saved ? 'saved' : 'inferred',
        0.95,
        saved ? 'lookup_$i' : null,
        role,
        0.9,
        'inferred',
        org,
        jsonEncode(aliases),
        saved ? null : 'self_intro',
        profile,
        vectorToBlob(vec),
        jsonEncode(brief.toJson()),
        0,
        null,
        null,
        baseMs,
      ]);
      final pid = db.lastInsertRowId;
      insPersonFts.execute([pid, name, role, org, aliases.join(' '), profile]);
      insPhone.execute([phone, pid]);
      personIds.add(pid);
      knownNumbers.add(phone);
      personMeta[pid] = (name: name, role: role, org: org, phone: phone);
    }
    insPerson.close();
    insPersonFts.close();
    insPhone.close();

    // Skewed person distribution for calls:
    // person 0 gets ~80 calls (frequent contact), persons 1..19 get ~20 calls each,
    // remaining calls spread across persons 20..peopleCount-1.
    int pickPersonForCall(int c) {
      if (c < 80) return personIds[0];
      if (c < 460) return personIds[1 + ((c - 80) % math.min(19, peopleCount - 1))];
      final rem = peopleCount > 20 ? peopleCount - 20 : peopleCount;
      final offset = peopleCount > 20 ? 20 : 0;
      return personIds[offset + ((c - 460) % rem)];
    }

    final insCall = db.prepare(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, '
      'trust_level, summary_en, ingest_state, ingest_rev) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    );
    final insPassage = db.prepare(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, '
      'rewrite_en, keywords_en, embed_text, embedding, embed_ver) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    );
    final insPassageFts = db.prepare(
      'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (?, ?, ?, ?, ?)',
    );
    final insEntity = db.prepare(
      'INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit, t_ms) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    );
    final insPromise = db.prepare(
      'INSERT INTO promise(call_id, person_id, passage_id, turn_idx, owed_by, what, amount_paise, due_at, '
      'status, confidence, extraction_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    );
    final insTask = db.prepare(
      'INSERT INTO task(promise_id, title, due_at, state, target) VALUES (?, ?, ?, ?, ?)',
    );

    final personCallCounts = <int, int>{};
    final personFirst = <int, int>{};
    final personLast = <int, int>{};

    for (var c = 0; c < callsCount; c++) {
      final pid = pickPersonForCall(c);
      final pm = personMeta[pid]!;
      final topic = _topics[c % _topics.length];
      final startedAt = baseMs + c * 14400000; // every 4 hours
      final dir = c % 3 == 0 ? 'out' : 'in';
      final trust = c % 50 == 0 ? 'likely_scam' : (c % 25 == 0 ? 'be_careful' : 'looks_real');
      insCall.execute([
        pid,
        'bench:call:$c',
        pm.phone,
        dir,
        startedAt,
        startedAt + 180000,
        180,
        trust,
        jsonEncode(['${pm.name} (${pm.role})', topic.en, 'Follow up next week']),
        'indexed',
        1,
      ]);
      final callId = db.lastInsertRowId;
      if (c == callsCount ~/ 2) sampleCallId = callId;
      personCallCounts[pid] = (personCallCounts[pid] ?? 0) + 1;
      personFirst[pid] ??= startedAt;
      personLast[pid] = startedAt;

      final personText = '${pm.name} ${pm.role} ${pm.org}';
      int? firstPassageId;
      for (var p = 0; p < passagesPerCall; p++) {
        final t = _topics[(c + p) % _topics.length];
        final rewrite = '${t.en} Reference order #${c * 10 + p} with ${pm.name}.';
        final orig = '${t.orig} (#${c * 10 + p})';
        final blob = perturbedBlob(topicVecs[(c + p) % _topics.length], c * 10 + p);
        insPassage.execute([
          callId,
          pid,
          p,
          p * 6,
          p * 6 + 5,
          p * 18000,
          (p + 1) * 18000,
          orig,
          rewrite,
          t.kw,
          'Call with ${pm.name} (${pm.role}): $rewrite Keywords: ${t.kw}',
          blob,
          emb.modelId,
        ]);
        final passageId = db.lastInsertRowId;
        firstPassageId ??= passageId;
        insPassageFts.execute([passageId, rewrite, t.kw, personText, orig]);

        if (p == 0 || p == 5) {
          insEntity.execute([
            passageId,
            callId,
            p * 6,
            'amount',
            '₹${t.amount ~/ 100}',
            t.amount + (c % 5) * 10000,
            'paise',
            p * 18000,
          ]);
        }
        if (p == 2) {
          insEntity.execute([passageId, callId, p * 6, 'item', t.item, null, null, p * 18000]);
        }
      }

      // Person-merge evidence entities (like real digests write)
      insEntity.execute([firstPassageId, callId, 0, 'name', pm.name, 0.92, OtherPartyUnit.selfIntro, 1000]);
      insEntity.execute([firstPassageId, callId, 0, 'role', pm.role, 0.90, OtherPartyUnit.said, 1000]);
      insEntity.execute([firstPassageId, callId, 0, 'org', pm.org, 0.88, OtherPartyUnit.said, 1000]);

      if (c % 3 == 0) {
        final owedBy = c % 6 == 0 ? 'user' : 'other';
        final status = c < callsCount - 150 ? 'done' : 'open';
        final dueAt = startedAt + 3 * 86400000;
        insPromise.execute([
          callId,
          pid,
          firstPassageId,
          2,
          owedBy,
          'Settle ${topic.item} order #$c',
          topic.amount,
          dueAt,
          status,
          0.9,
          'bench:$callId:2:$owedBy',
        ]);
        final prId = db.lastInsertRowId;
        if (owedBy == 'user' && status == 'open') {
          insTask.execute([prId, 'Settle ${topic.item} order #$c', dueAt, 'draft', 'local']);
        }
      }
    }

    // Update person call stats
    final updPerson = db.prepare('UPDATE person SET call_count = ?, first_call_at = ?, last_call_at = ? WHERE id = ?');
    for (final pid in personIds) {
      updPerson.execute([personCallCounts[pid] ?? 0, personFirst[pid], personLast[pid], pid]);
    }
    updPerson.close();

    // Seed 60 notes with 3 sections each (180 note_sections)
    final insNote = db.prepare('INSERT INTO note(person_id, kind, title, body, updated_at) VALUES (?, ?, ?, ?, ?)');
    final insNoteSec = db.prepare('INSERT INTO note_section(note_id, idx, heading, body, embedding) VALUES (?, ?, ?, ?, ?)');
    final insNoteFts = db.prepare('INSERT INTO note_fts(rowid, heading, body) VALUES (?, ?, ?)');
    for (var n = 0; n < 60; n++) {
      final pid = personIds[n % personIds.length];
      final t = _topics[n % _topics.length];
      insNote.execute([pid, 'pitch', 'Note #$n ${t.item}', t.en, baseMs + n * 1000]);
      final nid = db.lastInsertRowId;
      for (var s = 0; s < 3; s++) {
        final heading = 'Section $s ${t.item}';
        final body = '${t.en} Extra detail ${rnd.nextInt(1000)}.';
        final blob = perturbedBlob(topicVecs[n % _topics.length], 90000 + n * 3 + s);
        insNoteSec.execute([nid, s, heading, body, blob]);
        final sid = db.lastInsertRowId;
        insNoteFts.execute([sid, heading, body]);
      }
    }
    insNote.close();
    insNoteSec.close();
    insNoteFts.close();

    insCall.close();
    insPassage.close();
    insPassageFts.close();
    insEntity.close();
    insPromise.close();
    insTask.close();
  });

  if (buildVec0 && probeVecVersion(mdb).version != null) {
    final vec = SqliteVecIndex.open(mdb);
    // Bulk populate vec0 directly from BLOBs (same as rebuild).
    mdb.transaction(() {
      final db = mdb.db;
      if (vec.personMetadata) {
        db.execute(
          'INSERT INTO passage_vec(rowid, embedding, person_id) '
          'SELECT id, embedding, coalesce(person_id, 0) FROM passage WHERE embedding IS NOT NULL',
        );
      } else {
        db.execute('INSERT INTO passage_vec(rowid, embedding) SELECT id, embedding FROM passage WHERE embedding IS NOT NULL');
      }
      db.execute('INSERT INTO person_vec(rowid, embedding) SELECT id, profile_vec FROM person WHERE profile_vec IS NOT NULL');
      db.execute('INSERT INTO note_vec(rowid, embedding) SELECT id, embedding FROM note_section WHERE embedding IS NOT NULL');
    });
  }

  mdb.close();
  sw.stop();

  return SeededScale(
    dbPath: dbPath,
    key: key,
    peopleCount: peopleCount,
    callsCount: callsCount,
    passagesCount: callsCount * passagesPerCall,
    knownNumbers: knownNumbers,
    frequentPersonId: personIds.first,
    sparsePersonId: personIds.last,
    sampleCallId: sampleCallId,
    seedMs: sw.elapsedMilliseconds,
  );
}
