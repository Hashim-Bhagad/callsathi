/// Retrieval results: Passages with their Person, entities and neighbours,
/// Person cards, Note sections, and the chip label rules.
library;

import 'package:intl/intl.dart';

/// One entity attached to a Passage.
class EntityRef {
  const EntityRef({required this.kind, required this.rawText, this.valueNum, this.unit, this.valueDate, this.tMs});
  final String kind;
  final String rawText;
  final double? valueNum;
  final String? unit;
  final String? valueDate;
  final int? tMs;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'raw_text': rawText,
        if (valueNum != null) 'value_num': _num(valueNum!),
        if (unit != null) 'unit': unit,
        if (valueDate != null) 'value_date': valueDate,
      };
}

Object _num(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt() : v;

/// A neighbouring Passage in the same Call (idx - 1 or idx + 1).
class NeighbourPassage {
  const NeighbourPassage({required this.passageId, required this.idx, required this.tStartMs, this.rewriteEn, required this.textOriginal});
  final int passageId;
  final int idx;
  final int tStartMs;
  final String? rewriteEn;
  final String textOriginal;

  Map<String, Object?> toJson() => {
        'passage_id': passageId,
        'idx': idx,
        't_start_ms': tStartMs,
        if (rewriteEn != null) 'rewrite_en': rewriteEn,
        'text_original': textOriginal,
      };
}

class PassageHit {
  PassageHit({
    required this.passageId,
    required this.callId,
    required this.personId,
    required this.personName,
    this.personRole,
    this.personAliases = const [],
    required this.callStartedAt,
    required this.idx,
    required this.tStartMs,
    required this.tEndMs,
    required this.textOriginal,
    this.rewriteEn,
    this.keywordsEn,
    this.entities = const [],
    this.neighbours = const [],
    this.score = 0,
    this.ftsRank,
    this.vectorRank,
  });

  final int passageId;
  final int callId;
  final int personId;

  /// Display name, or the role, or "Unsaved person".
  final String personName;
  final String? personRole;
  final List<String> personAliases;
  final int callStartedAt;
  final int idx;
  final int tStartMs;
  final int tEndMs;

  /// The only text quotes may come from.
  final String textOriginal;
  final String? rewriteEn;
  final String? keywordsEn;
  final List<EntityRef> entities;
  List<NeighbourPassage> neighbours;

  /// Fused score (RRF with boosts).
  final double score;

  /// 1-based ranks in the keyword and vector lists, null when absent.
  final int? ftsRank;
  final int? vectorRank;

  /// "Raju · 3 Dec · 02:14"
  String get chipLabel => citationLabel(personName, callStartedAt, tStartMs);

  /// Where the app starts playback: one second before the Passage.
  int get seekMs => tStartMs > 1000 ? tStartMs - 1000 : 0;

  Map<String, Object?> toToolJson() => {
        'passage_id': passageId,
        'call_id': callId,
        'person': {'id': personId, 'name': personName, if (personRole != null) 'role': personRole},
        'date': isoDate(callStartedAt),
        't_start_ms': tStartMs,
        'offset': offsetLabel(tStartMs),
        if (rewriteEn != null) 'rewrite_en': rewriteEn,
        'text_original': textOriginal,
        'entities': [for (final e in entities) e.toJson()],
        if (neighbours.isNotEmpty) 'neighbours': [for (final n in neighbours) n.toJson()],
      };
}

class SearchResult {
  const SearchResult({required this.hits, required this.offline, this.offlineReason});
  final List<PassageHit> hits;

  /// Keyword-only results (no network or the embedding failed).
  final bool offline;
  final String? offlineReason;

  /// "Offline results" when [offline].
  String? get label => offline ? offlineLabel : null;

  static const offlineLabel = 'Offline results';
}

/// A Person result (fast path and get_contact).
class PersonCard {
  const PersonCard({
    required this.personId,
    required this.name,
    required this.nameSource,
    this.role,
    this.org,
    this.aliases = const [],
    this.callCount = 0,
    this.lastCallAt,
    this.brief,
    this.score = 0,
  });
  final int personId;
  final String name;
  final String nameSource;
  final String? role;
  final String? org;
  final List<String> aliases;
  final int callCount;
  final int? lastCallAt;
  final Object? brief;
  final double score;

  Map<String, Object?> toToolJson() => {
        'person_id': personId,
        'name': name,
        'name_source': nameSource,
        if (role != null) 'role': role,
        if (org != null) 'org': org,
        'aliases': aliases,
        'call_count': callCount,
        if (lastCallAt != null) 'last_call': isoDate(lastCallAt!),
        if (brief != null) 'brief': brief,
      };
}

class NoteHit {
  const NoteHit({required this.sectionId, required this.noteId, this.personId, this.title, this.heading, required this.body, this.score = 0});
  final int sectionId;
  final int noteId;
  final int? personId;
  final String? title;
  final String? heading;
  final String body;
  final double score;

  Map<String, Object?> toToolJson() => {
        'note_section_id': sectionId,
        'note_id': noteId,
        if (personId != null) 'person_id': personId,
        if (title != null) 'title': title,
        if (heading != null) 'heading': heading,
        'body': body,
      };
}

/// The fast path: keyword results now, vector results merged later.
class FastSearch {
  const FastSearch({required this.immediate, required this.merged});

  /// Keyword (FTS) results, ready at once.
  final FastSearchResult immediate;

  /// Keyword plus vector results, when the query embedding returns. Falls
  /// back to [immediate] (flagged offline) without network.
  final Future<FastSearchResult> merged;
}

class FastSearchResult {
  const FastSearchResult({required this.people, required this.passages, required this.offline, required this.withVectors});
  final List<PersonCard> people;
  final List<PassageHit> passages;
  final bool offline;
  final bool withVectors;
}

// ---------------------------------------------------------------------------
// Labels
// ---------------------------------------------------------------------------

/// "Raju · 3 Dec · 02:14"
String citationLabel(String personName, int callStartedAtMs, int tStartMs) =>
    '$personName · ${shortDate(callStartedAtMs)} · ${offsetLabel(tStartMs)}';

/// "3 Dec" in the phone's local time.
String shortDate(int ms) => DateFormat('d MMM', 'en_US').format(DateTime.fromMillisecondsSinceEpoch(ms));

/// "2026-12-03" in the phone's local time.
String isoDate(int ms) => DateFormat('yyyy-MM-dd', 'en_US').format(DateTime.fromMillisecondsSinceEpoch(ms));

/// "02:14", or "1:02:14" past an hour.
String offsetLabel(int ms) {
  final total = ms ~/ 1000;
  final h = total ~/ 3600, m = (total % 3600) ~/ 60, s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// The columns [personShownName] reads, for a `person` table aliased [alias]
/// ("pe.display_name, pe.name_source, ..."); no alias for the table itself.
String personNameColumns([String? alias]) {
  final p = alias == null ? '' : '$alias.';
  return '${p}display_name, ${p}name_source, ${p}name_evidence, ${p}contact_lookup_key, ${p}role';
}

/// The name shown for a Person, by the app's rule (`PersonRow.hasShowableName`):
/// a Saved contact's or the User's own name as it is; a name inferred from
/// what was said, with evidence, as "Probably: Raju"; an unproven guess
/// never (the role, or "Unsaved person", instead). [r] has the columns of
/// [personNameColumns].
String personShownName(Map<String, Object?> r) {
  final name = (r['display_name'] as String?)?.trim();
  final role = r['role'] as String?;
  if (name == null || name.isEmpty) return personDisplayName(null, role);
  if (r['contact_lookup_key'] != null || r['name_source'] != 'inferred') return name;
  if (r['name_evidence'] == null) return personDisplayName(null, role);
  return 'Probably: $name';
}

/// An inferred name with no evidence, which must not be shown or used: the
/// raw `display_name` of [r] (columns of [personNameColumns]), else null.
String? personUnprovenName(Map<String, Object?> r) {
  final name = (r['display_name'] as String?)?.trim();
  if (name == null || name.isEmpty) return null;
  final unproven = r['contact_lookup_key'] == null && r['name_source'] == 'inferred' && r['name_evidence'] == null;
  return unproven ? name : null;
}

/// The name shown for a Person row, from its raw name and role only. For
/// anything shown to the User or the model, use [personShownName].
String personDisplayName(String? displayName, String? role) {
  if (displayName != null && displayName.trim().isNotEmpty) return displayName.trim();
  if (role != null && role.trim().isNotEmpty) {
    final r = role.trim();
    return r[0].toUpperCase() + r.substring(1);
  }
  return 'Unsaved person';
}
