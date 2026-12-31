/// Person merge, profile text, person_fts and the Caller brief, all plain Dart
/// (FINAL_PLAN 4.3). Rebuilt inside the ingest transaction after every Call.
library;

import 'dart:convert';

import 'package:collection/collection.dart';

import '../chat/chat_store.dart';
import '../chat/settle.dart' show DealRef;
import '../dto/enums.dart';
import '../dto/live.dart';
import '../ports/ports.dart';
import 'callbacks.dart' show formatIstClock;
import 'database.dart';
import 'models.dart';
import 'tasks.dart';
import 'values.dart';

/// Lowest confidence at which an inferred role or organisation is used.
const double roleConfidenceThreshold = 0.7;

/// Entity `unit` markers for what the digest said about the Other party.
abstract final class OtherPartyUnit {
  /// Said or implied during the call.
  static const said = 'other_party';

  /// The Other party introduced themselves (the evidence turn is theirs).
  static const selfIntro = 'other_party_self';
}

/// The Person words in each of their Passages' passage_fts `person_text`:
/// name, role, organisation and aliases.
String passagePersonText(PersonRow p) => [p.displayName, p.role, p.org, ...p.aliases].whereType<String>().join(' ');

/// Rewrites `person_text` in passage_fts for every Passage of [personId],
/// touching only rows whose text differs (each write re-indexes the row).
/// [exceptCallId] skips one Call's Passages. Call inside a transaction.
void refreshPassagePersonText(MemoryDatabase m, PersonRow p, {int? exceptCallId}) => m.db.execute(
  'UPDATE passage_fts SET person_text = ?1 '
  'WHERE rowid IN (SELECT id FROM passage WHERE person_id = ?2 AND call_id IS NOT ?3) '
  'AND person_text IS NOT ?1',
  [passagePersonText(p), p.id, exceptCallId],
);

class PersonRefresher {
  PersonRefresher(this._m, this._clock);

  final MemoryDatabase _m;
  final Clock _clock;

  PersonRow? load(int personId) {
    final rows = _m.db.select('SELECT * FROM person WHERE id = ?', [personId]);
    return rows.isEmpty ? null : PersonRow.fromRow(rows.first);
  }

  /// Recomputes stats, the merged name, role, org and aliases, profile_text,
  /// the person_fts row and brief_json. Call inside a transaction.
  void refresh(int personId) {
    final before = load(personId);
    if (before == null) return;
    _refreshStats(personId);
    _merge(before);
    final p = load(personId)!;
    final profile = profileTextFor(p);
    final brief = buildBrief(p);
    _m.db.execute('UPDATE person SET profile_text = ?, updated_at = ?, brief_json = ? WHERE id = ?', [
      profile,
      _clock.nowMs(),
      jsonEncode(brief.toJson()),
      personId,
    ]);
    _m.db.execute('DELETE FROM person_fts WHERE rowid = ?', [personId]);
    _m.db.execute(
      'INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) VALUES (?, ?, ?, ?, ?, ?)',
      [personId, p.displayName ?? '', p.role ?? '', p.org ?? '', p.aliases.join(' '), profile],
    );
  }

  void _refreshStats(int personId) {
    // Provisional Calls (still ringing or never finalised) are not counted.
    final row = _m.db.select(
      'SELECT count(*) AS n, min(started_at) AS f, max(started_at) AS l '
      'FROM call WHERE person_id = ? AND ended_at IS NOT NULL',
      [personId],
    ).first;
    _m.db.execute('UPDATE person SET call_count = ?, first_call_at = ?, last_call_at = ? WHERE id = ?', [
      row['n'],
      row['f'],
      row['l'],
      personId,
    ]);
  }

  void _merge(PersonRow p) {
    final names = <({String text, double conf, String unit, int callId, int startedAt})>[];
    final roles = <({String text, double conf, String unit, int callId, int startedAt})>[];
    final orgs = <({String text, double conf, String unit, int callId, int startedAt})>[];
    final wantRole = p.roleSource != 'user';

    final rows = _m.db.select(
      wantRole
          ? "SELECT e.kind, e.raw_text, e.value_num, e.unit, c.id AS call_id, c.started_at FROM entity e "
                "JOIN call c ON c.id = e.call_id WHERE c.person_id = ? AND e.kind IN ('name', 'role', 'org') "
                'AND e.unit IN (?, ?) ORDER BY c.started_at, e.id'
          : "SELECT e.kind, e.raw_text, e.value_num, e.unit, c.id AS call_id, c.started_at FROM entity e "
                "JOIN call c ON c.id = e.call_id WHERE c.person_id = ? AND e.kind IN ('name', 'org') "
                'AND e.unit IN (?, ?) ORDER BY c.started_at, e.id',
      [p.id, OtherPartyUnit.said, OtherPartyUnit.selfIntro],
    );
    for (final r in rows) {
      final text = _clean(r['raw_text'] as String);
      if (text.isEmpty) continue;
      final conf = (r['value_num'] as num?)?.toDouble() ?? 0;
      final entry = (
        text: text,
        conf: conf,
        unit: r['unit'] as String,
        callId: r['call_id'] as int,
        startedAt: r['started_at'] as int,
      );
      switch (r['kind'] as String) {
        case 'name':
          names.add(entry);
        case 'role':
          if (conf >= roleConfidenceThreshold) roles.add(entry);
        case 'org':
          if (conf >= roleConfidenceThreshold) orgs.add(entry);
      }
    }

    final groups = groupBy(names, (n) => n.text.toLowerCase());

    String? name = p.displayName;
    double? nameConf = p.nameConfidence;
    String? evidence = p.nameEvidence;
    if (p.nameSource == 'inferred' && groups.isNotEmpty) {
      // Most frequent name said (by number of Calls); ties go to the latest.
      final best = groups.entries.reduce((a, b) {
        final ca = a.value.map((n) => n.callId).toSet().length, cb = b.value.map((n) => n.callId).toSet().length;
        if (ca != cb) return ca > cb ? a : b;
        return a.value.last.startedAt >= b.value.last.startedAt ? a : b;
      });
      name = best.value.last.text;
      nameConf = best.value.map((n) => n.conf).max;
      if (best.value.any((n) => n.unit == OtherPartyUnit.selfIntro)) {
        evidence = 'self_intro';
      } else if (best.value.map((n) => n.callId).toSet().length >= 2) {
        evidence = 'agreeing_calls';
      } else {
        evidence = null;
      }
    } else if (p.nameSource == 'inferred') {
      // A reprocess no longer finds any name said: the old guess goes.
      name = null;
      nameConf = null;
      evidence = null;
    }

    final aliases = <String>{
      for (final g in groups.values)
        if (g.last.text.toLowerCase() != (name ?? '').toLowerCase()) g.last.text,
    }.toList()..sort();

    var role = p.role, roleConf = p.roleConfidence;
    if (wantRole && roles.isNotEmpty) {
      role = roles.last.text.toLowerCase();
      roleConf = roles.last.conf;
    } else if (wantRole) {
      role = null;
      roleConf = null;
    }
    final org = orgs.isNotEmpty ? orgs.last.text : null;

    _m.db.execute(
      'UPDATE person SET display_name = ?, name_confidence = ?, name_evidence = ?, aliases_json = ?, role = ?, '
      "role_confidence = ?, role_source = CASE WHEN role_source = 'user' THEN 'user' WHEN ? IS NULL THEN role_source "
      "ELSE 'inferred' END, org = ? WHERE id = ?",
      [name, nameConf, evidence, jsonEncode(aliases), role, roleConf, role, org, p.id],
    );
  }

  /// "Raju, courier, unsaved. Works with BlueDart. Also called Raju bhai. 2 calls, last on Dec 3."
  String profileTextFor(PersonRow p) {
    final b = StringBuffer(p.displayName?.isNotEmpty == true ? p.displayName! : 'Unsaved number');
    if (p.role != null) b.write(', ${p.role}');
    b.write(p.isSavedContact ? ', saved contact.' : ', unsaved.');
    if (p.org != null) b.write(' Works with ${p.org}.');
    if (p.aliases.isNotEmpty) b.write(' Also called ${p.aliases.join(', ')}.');
    if (p.callCount > 0) {
      b.write(' ${p.callCount} ${p.callCount == 1 ? 'call' : 'calls'}');
      if (p.lastCallAt != null) b.write(', last on ${formatDay(p.lastCallAt!)}');
      b.write('.');
    }
    return b.toString();
  }

  /// The Caller brief for [p] (FINAL_PLAN 2.1).
  CallerBrief buildBrief(PersonRow p) {
    final name = p.displayName;
    final hasName = name != null && name.isNotEmpty;
    final nameAndRole = hasName ? (p.role == null ? name : '$name, ${p.role}') : null;
    final BriefKind kind;
    final String title;
    if (hasName && (p.isSavedContact || p.nameSource == 'user')) {
      kind = BriefKind.known;
      title = nameAndRole!;
    } else if (hasName && p.nameEvidence != null) {
      kind = BriefKind.probably;
      title = 'Probably: $nameAndRole';
    } else if (p.callCount == 0) {
      // Only a provisional Call so far: still a brand-new number.
      kind = BriefKind.newNumber;
      title = 'New number';
    } else {
      kind = BriefKind.known;
      title = p.role == null ? 'Unsaved number' : 'Unsaved number, ${p.role}';
    }
    final subtitle = p.callCount == 0
        ? null
        : '${p.callCount} ${p.callCount == 1 ? 'call' : 'calls'}'
              '${p.lastCallAt == null ? '' : ', last on ${formatDay(p.lastCallAt!)}'}';

    String? lastCallLine;
    final last = _m.db.select(
      'SELECT started_at, summary_en FROM call WHERE person_id = ? AND summary_en IS NOT NULL '
      'ORDER BY started_at DESC LIMIT 1',
      [p.id],
    );
    if (last.isNotEmpty) {
      final lines = [for (final s in jsonDecode(last.first['summary_en'] as String) as List) s as String];
      final what = lines.length > 1 ? lines[1] : (lines.isEmpty ? null : lines.first);
      if (what != null) lastCallLine = '${formatDay(last.first['started_at'] as int)}: $what';
    }
    // The Overview knows the chats too, so its line on where things stand
    // says more than the last call alone. Read as saved: no AI at ring time.
    // One built before the last call is out of date, except in the User's own
    // words. `seen` starts with the time of the latest call it was built from.
    final stands = _m.db.select(
      "SELECT text FROM overview_line WHERE person_id = ?1 AND removed = 0 AND kind IN ('status','change') AND (by_user = 1 OR "
      'coalesce((SELECT CAST(seen AS INTEGER) FROM person_overview WHERE person_id = ?1), source_at) >= ?2) '
      "ORDER BY kind = 'change', idx, id LIMIT 1",
      [p.id, last.firstOrNull?['started_at'] ?? 0],
    ).firstOrNull;
    if (stands != null) lastCallLine = stands['text'] as String;

    final promises = _m.db.select(
      // Firm Promises only (the widget's and Memory's rule): a high score
      // that still waits for review is not shown as a fact at ring time.
      "SELECT id, owed_by, what, due_at FROM promise WHERE person_id = ? AND status = 'open' "
      'AND (user_confirmed = 1 OR (confidence >= ? AND needs_review = 0)) ORDER BY due_at IS NULL, due_at, id',
      [p.id, firmPromiseConfidence],
    );
    final chats = ChatStore(_m, clock: _clock);
    // A date or amount that moved in a chat says so: the User may only
    // remember the call.
    String line(Map<String, Object?> r) {
      final text = r['due_at'] == null ? r['what'] as String : '${r['what']}, by ${formatDay(r['due_at'] as int)}';
      final from = chats.origin(DealRef.call(r['id'] as int));
      return from == null || !from.changed || from.app == null ? text : '$text (changed on ${from.app!.label}, ${formatDay(from.atMs)})';
    }


    String? lastAmountLine;
    final amount = _m.db.select(
      "SELECT e.value_num, c.started_at FROM entity e JOIN call c ON c.id = e.call_id WHERE c.person_id = ? "
      "AND e.kind = 'amount' AND e.unit = 'paise' AND e.value_num IS NOT NULL ORDER BY c.started_at DESC, e.id DESC LIMIT 1",
      [p.id],
    );
    if (amount.isNotEmpty) {
      lastAmountLine =
          '${formatRupees((amount.first['value_num'] as num).round())} on '
          '${formatDay(amount.first['started_at'] as int)}';
    }

    final chat = _chatLine(chats, p.id);
    return CallerBrief(
      kind: kind,
      personId: p.id,
      title: title,
      subtitle: subtitle,
      lastCallLine: lastCallLine,
      youOwe: [
        if (chat case (OwedBy.user, final String l)) l,
        for (final r in promises)
          if (r['owed_by'] == 'user') line(r),
      ].take(3).toList(),
      owedToYou: [
        if (chat case (OwedBy.other, final String l)) l,
        for (final r in promises)
          if (r['owed_by'] == 'other') line(r),
      ].take(3).toList(),
      lastAmountLine: lastAmountLine,
      callCount: p.callCount,
      lastCallAtMs: p.lastCallAt,
      isSavedContact: p.isSavedContact,
    );
  }

  /// One line from their chats for the caller card: New terms that wait for
  /// the User, else the soonest Promise made in a chat.
  (OwedBy, String)? _chatLine(ChatStore chats, int personId) {
    String terms(int? amount, int? due) =>
        [if (amount != null) formatRupees(amount), if (due != null) 'by ${formatDay(due)}${due == endOfIstDayMs(istDate(due)) ? '' : ', ${formatIstClock(due)}'}'].join(' ');
    final waiting = chats.newTerms(personId: personId).firstOrNull;
    if (waiting != null) {
      final f = waiting.fact, d = waiting.difference;
      final was = terms(d.amount ? waiting.amountPaise : null, d.due ? waiting.dueAt : null);
      return (
        f.owedBy,
        '${f.byUser ? 'You wrote on' : 'They say on'} ${f.app.label}, ${formatDay(f.sentAt)}: '
            '${terms(d.amount ? f.amountPaise : null, d.due ? f.dueAt : null)}.${was.isEmpty ? '' : ' It was $was'}',
      );
    }
    final f = chats.openPromises(personId: personId).firstOrNull;
    if (f == null) return null;
    final t = terms(f.amountPaise, f.dueAt);
    // What the User owes by the other side's word alone is said as their word.
    final theirs = f.owedBy == OwedBy.user && !f.byUser;
    return (f.owedBy, '${f.app.label}${theirs ? ', they say' : ''}: ${f.what}${t.isEmpty ? '' : ', $t'}');
  }

  static String _clean(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');
}

/// The Person a call on [e164] belongs to, or null when there is none yet.
///
/// Two Saved contacts can share a number, and a number can move from one to
/// the other. [contact] then says whose call it is, not the Person who had the
/// number so far. Their Person is [contact] all the same when it knows all of
/// their numbers: Android gives a contact a new lookup key when it is renamed.
int? personIdFor(MemoryDatabase m, String e164, SavedContactInfo? contact) {
  final held = m.db.select(
    'SELECT p.id, p.contact_lookup_key FROM person_phone pp JOIN person p ON p.id = pp.person_id WHERE pp.e164 = ?',
    [e164],
  ).firstOrNull;
  final heldBy = held?['id'] as int?, heldKey = held?['contact_lookup_key'] as String?;
  if (contact == null || (held != null && (heldKey == null || heldKey == contact.lookupKey))) return heldBy;
  final own = m.db.select('SELECT id FROM person WHERE contact_lookup_key = ?', [contact.lookupKey]).firstOrNull;
  if (own != null) return own['id'] as int;
  final numbers = {e164, for (final n in contact.numbersE164) normaliseOrRaw(n)};
  final others = m.db.select('SELECT e164 FROM person_phone WHERE person_id = ?', [heldBy]);
  return others.every((r) => numbers.contains(r['e164'])) ? heldBy : null;
}

/// Ring-time lookup: indexed reads only, no model call.
///
/// Run the Private gate BEFORE this. For a Saved contact with no Memory yet,
/// pass [contact] so the brief shows their name instead of "New number".
CallerBrief briefForNumber(MemoryDatabase m, String number, {SavedContactInfo? contact}) {
  final id = personIdFor(m, normaliseOrRaw(number), contact);
  final p = m.db.select('SELECT brief_json, name_source, role FROM person WHERE id = ?', [id]).firstOrNull;
  if (p?['brief_json'] case final String json) {
    final b = CallerBrief.fromJson((jsonDecode(json) as Map).cast());
    if (contact == null || p!['name_source'] == 'user') return b;
    // Saved or renamed in Contacts since the brief was stored.
    return CallerBrief(
      kind: BriefKind.known,
      personId: b.personId,
      title: p['role'] == null ? contact.displayName : '${contact.displayName}, ${p['role']}',
      subtitle: b.subtitle,
      lastCallLine: b.lastCallLine,
      youOwe: b.youOwe,
      owedToYou: b.owedToYou,
      lastAmountLine: b.lastAmountLine,
      callCount: b.callCount,
      lastCallAtMs: b.lastCallAtMs,
      isSavedContact: true,
    );
  }
  if (contact != null) return CallerBrief(kind: BriefKind.known, title: contact.displayName, isSavedContact: true);
  return CallerBrief.newNumber;
}
