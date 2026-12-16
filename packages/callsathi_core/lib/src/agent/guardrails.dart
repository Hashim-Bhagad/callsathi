/// Citation and number guardrails (FINAL_PLAN 5.4).
///
/// 1. The model cites `[[p:ID]]` (Passages) or `[[n:ID]]` (Note sections).
/// 2. Ids not in this turn's tool results are dropped.
/// 3. No surviving citation means no answer.
/// 4. Every number must appear in a cited Passage's text or entities (or its
///    Promise, or its Call date); otherwise it is tagged unverified.
/// Chips carry the Person, date and offset, and quotes come from
/// `text_original` only.
library;

export '../memory/ask_history.dart' show noteEvidence, noteLabels;

import '../memory/ask_history.dart' show askAnswerSentences, citedKeys, noteEvidence;
import '../memory/database.dart';
import '../memory/tx.dart' show readSnapshot;
import '../retrieval/call_search.dart';
import '../retrieval/models.dart';
import '../retrieval/models.dart' as labels show offsetLabel;
import 'tools.dart';

enum CitationKind { passage, note }

/// A citation chip: "Raju · 3 Dec · 02:14". Tapping opens Call detail and
/// plays from [seekMs] (one second before the Passage).
class CitationChip {
  const CitationChip({
    required this.kind,
    required this.id,
    required this.label,
    this.callId,
    this.personId,
    this.personName,
    this.dateLabel,
    this.offsetLabel,
    this.tStartMs,
    this.quoteOriginal,
    this.noteEvidence,
  });

  final CitationKind kind;

  /// Passage id or Note section id.
  final int id;
  final String label;
  final int? callId;
  final int? personId;
  final String? personName;
  final String? dateLabel;
  final String? offsetLabel;
  final int? tStartMs;

  /// The Passage's `text_original` (never the English rewrite).
  final String? quoteOriginal;

  /// A Note section chip: what the id named when cited (its Note, title,
  /// heading and body, see `noteEvidence`), read with the label. Ask
  /// history fingerprints this, so an edited body is noticed.
  final String? noteEvidence;

  int? get seekMs => tStartMs == null ? null : (tStartMs! > 1000 ? tStartMs! - 1000 : 0);

  /// [atMs] moves the chip from the Passage start to the turn inside it
  /// that says the claim (see [AnswerGuard.check]).
  factory CitationChip.fromPassage(PassageHit h, {int? atMs}) {
    final t = atMs ?? h.tStartMs;
    return CitationChip(
      kind: CitationKind.passage,
      id: h.passageId,
      label: citationLabel(h.personName, h.callStartedAt, t),
      callId: h.callId,
      personId: h.personId,
      personName: h.personName,
      dateLabel: shortDate(h.callStartedAt),
      offsetLabel: labels.offsetLabel(t),
      tStartMs: t,
      quoteOriginal: h.textOriginal,
    );
  }

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'id': id,
    'label': label,
    if (callId != null) 'call_id': callId,
    if (tStartMs != null) 't_start_ms': tStartMs,
    if (seekMs != null) 'seek_ms': seekMs,
  };
}

/// One piece of a rendered answer.
sealed class AnswerPart {
  const AnswerPart();
}

class TextPart extends AnswerPart {
  const TextPart(this.text);
  final String text;
}

class CitationPart extends AnswerPart {
  const CitationPart(this.chip);
  final CitationChip chip;
}

/// A number that no cited Passage supports; shown tagged "unverified".
class UnverifiedNumberPart extends AnswerPart {
  const UnverifiedNumberPart(this.text);
  final String text;
}

class GuardedAnswer {
  const GuardedAnswer({
    required this.hasCitation,
    required this.parts,
    required this.citations,
    required this.unverifiedNumbers,
    required this.droppedCitationIds,
    this.goneCitationIds = const [],
  });

  final bool hasCitation;
  final List<AnswerPart> parts;

  /// Unique, in first-cited order.
  final List<CitationChip> citations;
  final List<String> unverifiedNumbers;
  final List<String> droppedCitationIds;

  /// Of [droppedCitationIds], the ones this turn found but that are no
  /// longer in Memory (erased or reprocessed while the agent ran).
  final List<String> goneCitationIds;

  /// Plain text: citations removed, unverified numbers followed by
  /// "(unverified)".
  String get text {
    final b = StringBuffer();
    for (final p in parts) {
      switch (p) {
        case TextPart(:final text):
          b.write(text);
        case UnverifiedNumberPart(:final text):
          b.write('$text (unverified)');
        case CitationPart():
          break;
      }
    }
    return b
        .toString()
        .replaceAllMapped(RegExp(r'(?<![ \t])[ \t]+([.,;:!?])'), (m) => m[1]!)
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
  }
}

final citationPattern = RegExp(r'\[\[\s*([pn])\s*:\s*(\d+)\s*\]\]');

// Time of day / offset first (02:14), then money and plain numbers with
// Indian or Western grouping, an optional decimal part and a k / lakh /
// crore multiplier.
final _numberPattern = RegExp(
  r'(?<![\p{L}\p{N}.,:])'
  r'(?:(\d{1,2}:\d{2}(?::\d{2})?)'
  r'|(?:₹|rs\.?\s?|inr\s?)?(\d+(?:,\d+)*(?:\.\d+)?)(?:\s?(k|lakh|lakhs|lac|crore|crores|cr)\b)?)'
  r'(?![\p{L}\p{N}])',
  caseSensitive: false,
  unicode: true,
);

/// Numeric values in [text] (for the verified set).
Set<double> numbersIn(String text) {
  final out = <double>{};
  for (final m in _numberPattern.allMatches(text)) {
    final v = _valueOf(m);
    if (v != null) out.add(v);
  }
  return out;
}

double? _valueOf(RegExpMatch m) {
  if (m.group(1) != null) return null; // times are checked as text
  final base = double.tryParse(m.group(2)!.replaceAll(',', ''));
  if (base == null) return null;
  final mult = switch (m.group(3)?.toLowerCase()) {
    'k' => 1e3,
    'lakh' || 'lakhs' || 'lac' => 1e5,
    'crore' || 'crores' || 'cr' => 1e7,
    _ => 1.0,
  };
  return base * mult;
}

class AnswerGuard {
  AnswerGuard({required this.db, required this.search});
  final MemoryDatabase db;
  final CallSearch search;

  /// Every read runs in one snapshot ([readSnapshot]), so the gone check
  /// and the chips see the same rows.
  GuardedAnswer check(String raw, TurnContext ctx) => readSnapshot(db, () => _check(raw, ctx));

  GuardedAnswer _check(String raw, TurnContext ctx) {
    var cleaned = raw.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '');
    final dropped = <String>[];
    // Every Passage and Note section the answer may cite, read once: the
    // gone check and the chips below use the same rows.
    final allowedP = <int>{}, allowedN = <int>{};
    for (final m in citationPattern.allMatches(cleaned)) {
      final id = int.parse(m.group(2)!);
      if (m.group(1) == 'p' && ctx.passageIds.contains(id)) allowedP.add(id);
      if (m.group(1) == 'n' && ctx.noteSectionIds.contains(id)) allowedN.add(id);
    }
    final passages = {for (final h in search.loadPassages(allowedP)) h.passageId: h};
    final noteRows = noteEvidence(db, allowedN.toList());
    // A citation this turn may use whose row is gone (its Person deleted or
    // marked Private, its call reprocessed, while the agent ran) takes its
    // whole sentence with it: the words around the chip are that row's
    // claim. Uncited sentences go too, as on a stored answer
    // (`AskHistory.keepLiveClaims`): they leaned on the full set of sources.
    final gone = {
      for (final id in allowedP)
        if (!passages.containsKey(id)) 'p:$id',
      for (final id in allowedN)
        if (!noteRows.containsKey(id)) 'n:$id',
    };
    if (gone.isNotEmpty) {
      // Kept only when every citation is one this turn found and is still
      // in Memory: a made-up citation backs nothing.
      final live = {for (final id in passages.keys) 'p:$id', for (final id in noteRows.keys) 'n:$id'};
      cleaned = [
        for (final s in askAnswerSentences(cleaned))
          if (citedKeys(s) case final refs when refs.isNotEmpty && refs.every(live.contains)) s.trim(),
      ].join(' ');
      dropped.addAll(gone);
    }
    final segments = <Object>[]; // String or (kind, id)
    var last = 0;
    final citedPassages = <int>[];
    final citedNotes = <int>[];
    for (final m in citationPattern.allMatches(cleaned)) {
      segments.add(cleaned.substring(last, m.start));
      last = m.end;
      final kind = m.group(1)!;
      final id = int.parse(m.group(2)!);
      final allowed = kind == 'p' ? ctx.passageIds.contains(id) : ctx.noteSectionIds.contains(id);
      if (!allowed) {
        dropped.add('$kind:$id');
        continue;
      }
      segments.add((kind, id));
      (kind == 'p' ? citedPassages : citedNotes).add(id);
    }
    segments.add(cleaned.substring(last));

    final chips = <String, CitationChip>{};
    CitationChip? chipFor((String, int) ref, String claim) {
      final key = '${ref.$1}:${ref.$2}';
      final existing = chips[key];
      if (existing != null) return existing;
      CitationChip? chip;
      if (ref.$1 == 'p') {
        final h = passages[ref.$2];
        if (h != null) chip = CitationChip.fromPassage(h, atMs: _turnSaying(h.passageId, claim));
      } else {
        final e = noteRows[ref.$2];
        if (e != null) {
          chip = CitationChip(kind: CitationKind.note, id: ref.$2, label: e.label, personId: e.personId, noteEvidence: e.text);
        }
      }
      if (chip != null) chips[key] = chip;
      return chip;
    }

    // Only what the kept text cites backs its numbers and times.
    final citedHits = [for (final id in {...citedPassages}) ?passages[id]];
    final pools = _evidence(citedHits, citedNotes);
    final all = _NumberPool()..addAllFrom(pools.values);
    // The claim a citation backs is the text run just before it. Chips are
    // made first so their turn times also verify a time in the answer.
    String claimAt(int i) => i > 0 && segments[i - 1] is String ? segments[i - 1] as String : '';
    for (final (i, s) in segments.indexed) {
      if (s is (String, int)) chipFor(s, claimAt(i));
    }
    final verifiedTimes = {
      for (final h in citedHits) offsetLabel(h.tStartMs),
      for (final c in chips.values)
        if (c.tStartMs != null) offsetLabel(c.tStartMs!),
    };
    // Each text run is checked against the sources cited right after it (the
    // claim's own evidence); a run with no citation of its own falls back to
    // everything the answer cites.
    final scopes = <int, _NumberPool>{};
    for (var i = 0; i < segments.length; i++) {
      if (segments[i] is! String) continue;
      final own = _NumberPool();
      var cited = false;
      for (var j = i + 1; j < segments.length && segments[j] is (String, int); j++) {
        final (kind, id) = segments[j] as (String, int);
        final pool = pools['$kind:$id'];
        if (pool != null) {
          own.addAllFrom([pool]);
          cited = true;
        }
      }
      scopes[i] = cited ? own : all;
    }
    final parts = <AnswerPart>[];
    final unverified = <String>[];
    for (final (i, s) in segments.indexed) {
      if (s is (String, int)) {
        final chip = chipFor(s, claimAt(i));
        if (chip != null) {
          parts.add(CitationPart(chip));
        } else {
          dropped.add('${s.$1}:${s.$2}');
        }
        continue;
      }
      final text = s as String;
      var pos = 0;
      final scope = scopes[i]!;
      for (final m in _numberPattern.allMatches(text)) {
        final ok = m.group(1) != null
            ? verifiedTimes.contains(m.group(1)!.padLeft(5, '0'))
            : scope.verifies(_valueOf(m), date: () => _dateClaim(text, m));
        if (ok) continue;
        if (m.start > pos) parts.add(TextPart(text.substring(pos, m.start)));
        parts.add(UnverifiedNumberPart(m.group(0)!));
        unverified.add(m.group(0)!);
        pos = m.end;
      }
      if (pos < text.length) parts.add(TextPart(text.substring(pos)));
    }
    final merged = <AnswerPart>[];
    for (final p in parts) {
      if (p is TextPart && merged.isNotEmpty && merged.last is TextPart) {
        merged[merged.length - 1] = TextPart((merged.last as TextPart).text + p.text);
      } else {
        merged.add(p);
      }
    }
    return GuardedAnswer(
      hasCitation: chips.isNotEmpty,
      parts: merged,
      citations: chips.values.toList(),
      unverifiedNumbers: unverified,
      droppedCitationIds: dropped,
      goneCitationIds: gone.toList(),
    );
  }

  /// Start of the turn in Passage [passageId] that best says [claim], so the
  /// chip opens the call at that line, not at the Passage start. Shared
  /// numbers count most ("450"), then shared words; ties go to the earlier
  /// turn. Null when no turn shares anything with the claim.
  int? _turnSaying(int passageId, String claim) {
    final nums = numbersIn(claim);
    final words = _words(claim);
    if (nums.isEmpty && words.isEmpty) return null;
    // Numbers said in words ("barah hazaar") come from the turn's entities.
    final spoken = <int, Set<double>>{};
    for (final e in db.db.select(
      'SELECT turn_idx, value_num, unit FROM entity WHERE passage_id = ? AND turn_idx IS NOT NULL AND value_num IS NOT NULL',
      [passageId],
    )) {
      final v = (e['value_num'] as num).toDouble();
      spoken.putIfAbsent(e['turn_idx'] as int, () => {}).add(e['unit'] == 'paise' ? v / 100 : v);
    }
    int? best;
    var bestScore = 0;
    for (final r in db.db.select(
      'SELECT t.idx, t.t_start_ms, t.text_original FROM turn t JOIN passage p ON p.call_id = t.call_id '
      'WHERE p.id = ? AND t.idx BETWEEN p.turn_from AND p.turn_to ORDER BY t.idx',
      [passageId],
    )) {
      final text = r['text_original'] as String;
      final said = {...numbersIn(text), ...?spoken[r['idx'] as int]};
      final score = 3 * said.intersection(nums).length + _words(text).intersection(words).length;
      if (score > bestScore) {
        bestScore = score;
        best = r['t_start_ms'] as int;
      }
    }
    return best;
  }

  static const _stop = {
    'the',
    'and',
    'with',
    'what',
    'did',
    'was',
    'were',
    'your',
    'you',
    'call',
    'for',
    'that',
    'this',
    'from',
    'has',
    'have',
    'had',
    'are',
    'not',
    'but',
    'his',
    'her',
    'their',
    'they',
    'will',
    'said',
    'about',
  };

  static Set<String> _words(String text) => {
    for (final m in RegExp(r'[\p{L}]{3,}', unicode: true).allMatches(text.toLowerCase()))
      if (!_stop.contains(m.group(0))) m.group(0)!,
  };

  /// Numbers each cited source supports, keyed `p:ID` / `n:ID`. Amounts are
  /// in rupees (Promise and entity amounts are stored in paise); dates are
  /// kept apart and only back a number written as that date, so "20 boxes" is
  /// not verified by a call on the 20th, and neither is "20 Jan" by a call on
  /// 20 Dec.
  Map<String, _NumberPool> _evidence(Iterable<PassageHit> passages, List<int> noteIds) {
    final out = <String, _NumberPool>{};
    final ids = <int>[];
    for (final h in passages) {
      final pool = out.putIfAbsent('p:${h.passageId}', _NumberPool.new);
      ids.add(h.passageId);
      pool.numbers.addAll(numbersIn(h.textOriginal));
      if (h.rewriteEn != null) pool.numbers.addAll(numbersIn(h.rewriteEn!));
      for (final e in h.entities) {
        final v = e.valueNum;
        if (v != null) pool.numbers.add(e.unit == 'paise' ? v / 100 : v);
        pool.numbers.addAll(numbersIn(e.rawText));
        final date = DateTime.tryParse(e.valueDate ?? '');
        if (date != null) pool.addDate(date);
      }
      pool.addDate(DateTime.fromMillisecondsSinceEpoch(h.callStartedAt));
    }
    if (ids.isNotEmpty) {
      for (final r in db.db.select(
        'SELECT passage_id, amount_paise, due_at FROM promise WHERE passage_id IN (${List.filled(ids.length, '?').join(',')})',
        ids,
      )) {
        final pool = out['p:${r['passage_id']}']!;
        final paise = r['amount_paise'] as int?;
        if (paise != null) pool.numbers.add(paise / 100);
        final due = r['due_at'] as int?;
        if (due != null) pool.addDate(DateTime.fromMillisecondsSinceEpoch(due));
      }
    }
    if (noteIds.isNotEmpty) {
      for (final r in db.db.select(
        'SELECT id, heading, body FROM note_section WHERE id IN (${List.filled(noteIds.length, '?').join(',')})',
        noteIds,
      )) {
        out
            .putIfAbsent('n:${r['id']}', _NumberPool.new)
            .numbers
            .addAll(numbersIn('${r['heading'] ?? ''} ${r['body']}'));
      }
    }
    return out;
  }

  // An answer comes back in the language of the question. Months and weekdays
  // are looked up word by word: one pattern with all of them is slow to build,
  // and this runs on the UI isolate.
  static const _fullMonths = [
    'january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', //
    'december',
  ];
  static final _monthsEn = {
    for (final (i, m) in _fullMonths.indexed) ...{m: i + 1, m.substring(0, 3): i + 1},
    'sept': 9,
  };
  static const _monthsIndic = {
    // Hindi. "फ\u093C" and "\u095E" are two spellings of one letter.
    'जनवरी': 1, 'फरवरी': 2, 'फ\u093Cरवरी': 2, '\u095Eरवरी': 2, 'मार्च': 3, 'अप्रैल': 4, 'मई': 5, 'जून': 6, //
    'जुलाई': 7, 'अगस्त': 8, 'सितंबर': 9, 'सितम्बर': 9, 'अक्टूबर': 10, 'अक्तूबर': 10, 'नवंबर': 11, 'नवम्बर': 11,
    'दिसंबर': 12, 'दिसम्बर': 12,
    // Marathi
    'जानेवारी': 1, 'फेब्रुवारी': 2, 'एप्रिल': 4, 'मे': 5, 'जुलै': 7, 'ऑगस्ट': 8, 'सप्टेंबर': 9, 'ऑक्टोबर': 10, //
    'नोव्हेंबर': 11, 'डिसेंबर': 12,
    // Tamil
    'ஜனவரி': 1, 'பிப்ரவரி': 2, 'மார்ச்': 3, 'ஏப்ரல்': 4, 'மே': 5, 'ஜூன்': 6, 'ஜூலை': 7, 'ஆகஸ்ட்': 8, //
    'செப்டம்பர்': 9, 'அக்டோபர்': 10, 'நவம்பர்': 11, 'டிசம்பர்': 12,
  };
  static const _weekdays = {
    'mon', 'monday', 'tue', 'tues', 'tuesday', 'wed', 'wednesday', 'thu', 'thur', 'thurs', 'thursday', //
    'fri', 'friday', 'sat', 'saturday', 'sun', 'sunday',
    'सोमवार', 'मंगलवार', 'मंगळवार', 'बुधवार', 'गुरुवार', 'गुरूवार', 'शुक्रवार', 'शनिवार', 'रविवार',
    'திங்கள்', 'செவ்வாய்', 'புதன்', 'வியாழன்', 'வெள்ளி', 'சனி', 'ஞாயிறு',
  };
  // "5 tarikh", "5 तारीख", "5-ஆம் தேதி": the 5th of a month.
  static const _dayWords = ['tarikh', 'tareekh', 'तारीख', 'तारख', 'தேதி'];

  /// The month [word] names. Marathi and Tamil add endings ("14 डिसेंबरला",
  /// "14 டிசம்பரில்"), and in Tamil the ending replaces the last sign; [endings]
  /// allows them. "मे" and "மே" never take one, because they start other words
  /// ("7 मेहता").
  static int? _monthOf(String word, {required bool endings}) {
    final exact = _monthsEn[word] ?? _monthsIndic[word];
    if (exact != null || !endings) return exact;
    for (final MapEntry(key: name, value: month) in _monthsIndic.entries) {
      if (name.length < 3) continue;
      final stem = name.endsWith('\u0BCD') ? name.substring(0, name.length - 1) : name;
      if (word.startsWith(stem)) return month;
    }
    return null;
  }

  // "9 Dec", "9 of December", "9-ஆம் தேதி": the word right after the number.
  static final _wordAfter = RegExp(r'\s*(?:-\s*)?(?:of\s+|ஆம்\s+)?([\p{L}\p{M}]+)', unicode: true);
  // "Dec 9", "Dec. 9", "Friday, the 9": the word right before. In "3 Dec 9
  // boxes" the month belongs to the 3.
  static final _wordBefore = RegExp(
    r'(\d\s*)?(?<![\p{L}\p{M}])([\p{L}\p{M}]+)[.,]?(?:\s+the)?\s*$',
    unicode: true,
  );
  static final _yearAfter = RegExp(r',?\s+(\d{4})(?![\d,.])');
  // "2026-12-14", as the tools give dates to the model, and "14/12/2026".
  static final _isoDate = RegExp(r'(?<![\d-])(\d{4})-(\d{2})-(\d{2})(?![\d-])');
  static final _slashDate = RegExp(r'(?<![\d/])(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?![\d/])');
  static final _plainNumber = RegExp(r'^\d{1,4}$');

  /// The date that number [m] is written as a part of, or null when it is not
  /// part of a date. Parts the text does not give are null, so "9 tarikh" asks
  /// for any 9th and "9 Dec" for a 9 December. The month or weekday must touch
  /// the number, so "on 3 Dec for 3 boxes" does not lend the date to the boxes.
  static _Date? _dateClaim(String text, RegExpMatch m) {
    // Money and grouped or decimal numbers ("₹3", "2,026") are never a date.
    if (!_plainNumber.hasMatch(m.group(0)!)) return null;
    final n = int.parse(m.group(0)!);
    // The number starts at most 8 letters into its own date.
    for (var start = m.start; start >= 0 && start >= m.start - 8; start--) {
      final iso = _isoDate.matchAsPrefix(text, start);
      if (iso != null && m.end <= iso.end) {
        final y = int.parse(iso[1]!), mo = int.parse(iso[2]!);
        return switch (m.start - start) { 0 => (y, null, null), 5 => (y, mo, null), _ => (y, mo, n) };
      }
      final slash = _slashDate.matchAsPrefix(text, start);
      if (slash != null && m.end <= slash.end) {
        final y = slash[3] == null ? null : int.parse(slash[3]!) + (slash[3]!.length == 2 ? 2000 : 0);
        final mo = int.parse(slash[2]!);
        if (m.start == start) return (y, mo, n);
        return m.start == start + slash[1]!.length + 1 ? (y, mo, null) : (y, null, null);
      }
    }
    if (n >= 1900 && n <= 2100) return (n, null, null);
    int? yearAt(int end) => int.tryParse(_yearAfter.matchAsPrefix(text, end)?[1] ?? '');
    final after = _wordAfter.matchAsPrefix(text, m.end);
    if (after != null) {
      final word = after[1]!.toLowerCase();
      final month = _monthOf(word, endings: true);
      if (month != null) return (yearAt(after.end), month, n);
      if (_dayWords.any(word.startsWith)) return (null, null, n);
    }
    final before = _wordBefore.firstMatch(text.substring((m.start - 24).clamp(0, text.length), m.start));
    if (before == null || before[1] != null) return null;
    final word = before[2]!.toLowerCase();
    final month = _monthOf(word, endings: false);
    if (month != null) return (yearAt(m.end), month, n);
    return _weekdays.contains(word) ? (null, null, n) : null;
  }
}

/// Year, month and day; null for a part the text does not give.
typedef _Date = (int?, int?, int?);

/// The numbers one source (or a claim's sources) supports.
class _NumberPool {
  final numbers = <double>{};
  final dates = <_Date>{};

  void addDate(DateTime d) => dates.add((d.year, d.month, d.day));

  void addAllFrom(Iterable<_NumberPool> pools) {
    for (final p in pools) {
      numbers.addAll(p.numbers);
      dates.addAll(p.dates);
    }
  }

  /// [date] needs one source date that has all of its parts: the day of one
  /// date and the month of another do not add up to a third.
  bool verifies(double? v, {required _Date? Function() date}) {
    if (v == null || numbers.any((x) => (x - v).abs() < 1e-6)) return true;
    final claim = date();
    if (claim == null) return false;
    final (y, m, d) = claim;
    return dates.any((s) => (y == null || y == s.$1) && (m == null || m == s.$2) && (d == null || d == s.$3));
  }
}
