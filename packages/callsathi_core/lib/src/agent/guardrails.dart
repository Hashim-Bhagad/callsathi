/// Citation and number guardrails (FINAL_PLAN 5.4).
///
/// 1. The model cites `[[p:ID]]` (Passages), `[[n:ID]]` (Note sections), or
///    `[[m:ID]]` / `[[f:ID]]` (chat messages).
/// 2. Ids not in this turn's tool results are dropped.
/// 3. No surviving citation means no answer.
/// 4. Every number must appear in a cited Passage's text or entities (or its
///    Promise, or its Call date); otherwise it is tagged unverified.
/// 5. A long sentence that shares nothing with the source it cites, and a run
///    of uncited sentences, are left out ([AnswerGuard._backed]): one valid
///    citation does not carry an essay.
/// Chips carry the Person, date and offset, and quotes come from
/// `text_original` only.
library;

export '../memory/ask_history.dart' show noteEvidence, noteLabels;

import '../chat/chat_search.dart';
import '../memory/ask_history.dart' as history show citedKeys;
import '../memory/ask_history.dart' show askAnswerSentences, noteEvidence;
import '../memory/database.dart';
import '../memory/tx.dart' show readSnapshot;
import '../memory/values.dart' show istDate, parseIsoDate;
import '../retrieval/call_search.dart';
import '../retrieval/models.dart';
import '../retrieval/models.dart' as labels show offsetLabel;
import 'tools.dart';

enum CitationKind { passage, note, message }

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
    this.message,
  });

  final CitationKind kind;

  /// Passage id, Note section id, or the number in a message's key.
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

  /// A chat message chip: the message.
  final ChatMessageHit? message;

  /// The citation as the model writes it: `p:12`, `n:3`, `m:7`.
  String get key => switch (kind) {
    CitationKind.passage => 'p:$id',
    CitationKind.note => 'n:$id',
    CitationKind.message => message!.key,
  };

  /// What [key] named when it was cited.
  String? get evidence => switch (kind) {
    CitationKind.passage => quoteOriginal,
    CitationKind.note => noteEvidence,
    CitationKind.message => message!.evidence,
  };

  factory CitationChip.fromMessage(ChatMessageHit m) => CitationChip(
    kind: CitationKind.message,
    id: int.parse(m.key.substring(2)),
    label: m.label,
    personId: m.personId,
    personName: m.personName,
    dateLabel: shortDate(m.sentAtMs),
    quoteOriginal: m.text,
    message: m,
  );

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
    this.unsupported = 0,
  });

  final bool hasCitation;

  /// Sentences left out because nothing they cite backs them.
  final int unsupported;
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

/// What may stand between two citations of one claim.
final _betweenCitations = RegExp(r'^\s*(?:[,;&]|and)?\s*$');

final citationPattern = RegExp(r'\[\[\s*([pnmf])\s*:\s*(\d+)\s*\]\]');

// "हज़ार" and "करोड़" have two spellings each, and Marathi and Tamil add endings.
// "सौ." is also Marathi for "Mrs."
const _indicMultiplier = '(?:सौ(?![\\p{L}\\p{M}.])|(?:हज\u093C?ार|ह\u095Bार|लाख|करोड|करो\u095C|ஆயிர|இ?லட்ச|கோடி)[\\p{L}\\p{M}]*)';

// Time of day / offset first (02:14), then money and plain numbers with
// Indian or Western grouping, an optional decimal part and a hundred to
// crore multiplier in any script, or an ordinal ending ("3rd", "3ஆம்"). The match ends before
// a unit or month written on to it ("25kg", "5pm", "25dec"); "03Z" and "77AB12"
// are codes. Use it on [_asciiDigits] text.
final _numberPattern = RegExp(
  r'(?<![\p{L}\p{N}.,:])'
  r'(?:(\d{1,2}:\d{2}(?::\d{2})?)'
  r'|(?:₹\s?|rs\.?\s?|inr\s?)?(\d+(?:,\d+)*(?:\.\d+)?)(?:\s?((?:k|hundred|sau|thousands?|ha[zj]aa?r|lakhs?|lacs?|l|crores?|cr)\b|'
  '$_indicMultiplier'
  r')|(st|nd|rd|th|ஆம்|வது|वीं|वी|वें|वां|वा)(?![\p{L}\p{M}]))?)'
  r'(?=(?:[\p{L}\p{M}]{2,}|[glmhw])?(?![\p{L}\p{M}\p{N}]))',
  caseSensitive: false,
  unicode: true,
);
final _attached = RegExp(r'[\p{L}\p{M}]*', unicode: true);

/// [text] with Devanagari and Tamil digits as 0-9, at the same positions.
String _asciiDigits(String text) => text.replaceAllMapped(
  RegExp('[\u0966-\u096F\u0BE6-\u0BEF]'),
  (m) => '${(m[0]!.codeUnitAt(0) - 6) & 0xF}',
);

/// An ordinal is a place in a row ("the 3rd floor") and backs no quantity;
/// "1,200th" is a share.
bool _isRank(RegExpMatch m) => m.group(4) != null && !m.group(2)!.contains(',');

/// Numeric values in [text].
Set<double> numbersIn(String text) => {for (final n in numberReadingsIn(text)) ...n};

/// What each number in [text] may mean: "5L" is 5 litres or 5 lakh. With
/// [year], the years near it are left out ("2026", but not "₹2,026").
List<List<double>> numberReadingsIn(String text, {int? year}) {
  final ascii = _asciiDigits(text);
  return [
    for (final m in _numberPattern.allMatches(ascii))
      if (!_isRank(m) && m.group(1) == null && (year == null || !_isYearNear(year, ascii, m))) _valuesOf(m), // times are checked as text ([_clocks])
  ];
}

bool _isYearNear(int year, String text, RegExpMatch m) =>
    AnswerGuard._plainNumber.hasMatch(m[0]!) &&
    (int.parse(m[0]!) - year).abs() <= 5 &&
    AnswerGuard._moneyAfter.matchAsPrefix(text, m.end) == null;

List<double> _valuesOf(RegExpMatch m) {
  final base = double.parse(m.group(2)!.replaceAll(',', ''));
  final word = m.group(3)?.toLowerCase();
  if (word == null) return [base];
  // After a rupee sign it is money.
  if (word == 'l') return [if (m[0]!.startsWith(m.group(2)!)) base, base * 1e5];
  return [
    base *
        // The first letter tells them apart.
        switch (word[0]) {
          's' || 'स' => 1e2,
          'h' => word == 'hundred' ? 1e2 : 1e3,
          'k' || 't' || 'ह' || 'ஆ' => 1e3,
          'l' || 'ल' || 'இ' || 'ல' => 1e5,
          _ => 1e7,
        },
  ];
}

final _hourOnly = RegExp(r'^\d{1,2}$');
final _halfDay = RegExp(r'\s?([ap])\.?m\b', caseSensitive: false);

/// The times of day [m] in [text] may be: "5:30" is 05:30, "5:30pm" also
/// 17:30, and "5pm" is 05:00 or 17:00. Empty for another number.
List<String> _clocks(String text, RegExpMatch m) {
  final half = _halfDay.matchAsPrefix(text, m.end)?[1]?.toLowerCase();
  final time = m.group(1) ?? (half != null && _hourOnly.hasMatch(m[0]!) ? '${m[0]}:00' : null);
  if (time == null) return const [];
  final colon = time.indexOf(':');
  final hour = int.parse(time.substring(0, colon));
  return [time.padLeft(5, '0'), if (half == 'p' && hour < 12) '${hour + 12}${time.substring(colon)}'];
}

class AnswerGuard {
  AnswerGuard({required this.db, required this.search});
  final MemoryDatabase db;
  final CallSearch search;

  /// Every read runs in one snapshot ([readSnapshot]), so the gone check
  /// and the chips see the same rows.
  GuardedAnswer check(String raw, TurnContext ctx) => readSnapshot(db, () => _check(raw, ctx));

  /// One pass, however many tags are left open.
  static String _withoutThinking(String raw) {
    const open = '<think>', close = '</think>';
    final b = StringBuffer();
    var pos = 0;
    while (true) {
      final start = raw.indexOf(open, pos);
      final end = start < 0 ? -1 : raw.indexOf(close, start + open.length);
      if (end < 0) {
        // Never closed: cut off while thinking. The rest is not an answer.
        return (b..write(raw.substring(pos, start < 0 ? null : start))).toString();
      }
      b.write(raw.substring(pos, start));
      pos = end + close.length;
    }
  }

  GuardedAnswer _check(String raw, TurnContext ctx) {
    var cleaned = _withoutThinking(raw);
    final dropped = <String>[];
    // Every Passage and Note section the answer may cite, read once: the
    // gone check and the chips below use the same rows.
    final allowedP = <int>{}, allowedN = <int>{}, allowedM = <String>{};
    for (final m in citationPattern.allMatches(cleaned)) {
      final id = int.tryParse(m.group(2)!) ?? -1;
      if (m.group(1) == 'p' && ctx.passageIds.contains(id)) allowedP.add(id);
      if (m.group(1) == 'n' && ctx.noteSectionIds.contains(id)) allowedN.add(id);
      if (ctx.chatKeys.contains('${m.group(1)}:$id')) allowedM.add('${m.group(1)}:$id');
    }
    final passages = {for (final h in search.loadPassages(allowedP)) h.passageId: h};
    final noteRows = noteEvidence(db, allowedN.toList());
    final messages = ChatSearch(db).byKeys(allowedM);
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
      for (final key in allowedM)
        if (!messages.containsKey(key)) key,
    };
    if (gone.isNotEmpty) {
      // Kept only when every citation is one this turn found and is still
      // in Memory: a made-up citation backs nothing.
      final live = {for (final id in passages.keys) 'p:$id', for (final id in noteRows.keys) 'n:$id', ...messages.keys};
      cleaned = [
        for (final s in askAnswerSentences(cleaned))
          if (history.citedKeys(s) case final refs when refs.isNotEmpty && refs.every(live.contains)) s.trim(),
      ].join(' ');
      dropped.addAll(gone);
    }
    final backed = _backed(cleaned, passages, noteRows.map((id, e) => MapEntry(id, e.content)), messages.keys.toSet());
    cleaned = backed.text;
    final segments = <Object>[]; // String or (kind, id)
    var last = 0;
    final citedPassages = <int>[];
    final citedNotes = <int>[];
    for (final m in citationPattern.allMatches(cleaned)) {
      segments.add(cleaned.substring(last, m.start));
      last = m.end;
      final kind = m.group(1)!;
      final id = int.tryParse(m.group(2)!) ?? -1;
      final allowed = switch (kind) {
        'p' => ctx.passageIds.contains(id),
        'n' => ctx.noteSectionIds.contains(id),
        _ => ctx.chatKeys.contains('$kind:$id'),
      };
      if (!allowed) {
        dropped.add('$kind:$id');
        continue;
      }
      segments.add((kind, id));
      if (kind == 'p') citedPassages.add(id);
      if (kind == 'n') citedNotes.add(id);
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
      } else if (messages[key] case final m?) {
        chip = CitationChip.fromMessage(m);
      } else if (ref.$1 == 'n') {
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
    final citedKeys = {for (final s in segments) if (s is (String, int)) '${s.$1}:${s.$2}'};
    final pools = {
      ..._evidence(citedHits, {...citedNotes}.toList()),
      for (final key in citedKeys)
        if (messages[key] case final m?) key: _messagePool(m),
    };
    final all = _NumberPool()..addAllFrom(pools.values);
    // The claim a citation backs is the text run just before it. Chips are
    // made first so their turn times also verify a time in the answer.
    bool joins(Object s) => s is String && _betweenCitations.hasMatch(s);
    String claimAt(int i) {
      var j = i - 1;
      while (j > 0 && (segments[j] is! String || joins(segments[j]))) {
        j--;
      }
      return segments[j] as String;
    }

    for (final (i, s) in segments.indexed) {
      if (s is (String, int)) chipFor(s, claimAt(i));
    }
    final verifiedTimes = {
      // Clock times check_calendar or add_event read from the calendar.
      ...ctx.calendarTimes,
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
      for (final s in segments.skip(i + 1).takeWhile((s) => s is! String || joins(s))) {
        if (s is! (String, int)) continue;
        final pool = pools['${s.$1}:${s.$2}'];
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
      final ascii = _asciiDigits(text);
      for (final m in _numberPattern.allMatches(ascii)) {
        final ok = _clocks(ascii, m).any((t) => verifiedTimes.contains(t) || scope.times.contains(t)) ||
            (m.group(1) == null && scope.verifies(_valuesOf(m), _dateClaim(ascii, m), rank: _isRank(m)));
        if (ok) continue;
        final end = _attached.matchAsPrefix(text, m.end)!.end;
        final shown = text.substring(m.start, end);
        if (m.start > pos) parts.add(TextPart(text.substring(pos, m.start)));
        parts.add(UnverifiedNumberPart(shown));
        unverified.add(shown);
        pos = end;
      }
      if (pos < text.length) parts.add(TextPart(text.substring(pos)));
    }
    final merged = <AnswerPart>[];
    final run = StringBuffer();
    void endRun() {
      if (run.isNotEmpty) merged.add(TextPart(run.toString()));
      run.clear();
    }

    for (final p in parts) {
      if (p is TextPart) {
        run.write(p.text);
      } else {
        endRun();
        merged.add(p);
      }
    }
    endRun();
    return GuardedAnswer(
      hasCitation: chips.isNotEmpty,
      parts: merged,
      citations: chips.values.toList(),
      unverifiedNumbers: unverified,
      droppedCitationIds: dropped,
      goneCitationIds: gone.toList(),
      unsupported: backed.left,
    );
  }

  /// Uncited sentences an answer may add ("He did not say when."), in letters.
  static const _uncitedRoom = 240;

  /// A cited sentence this long must share a word or a number with its source.
  static const _longClaim = 12;

  /// [marked] without the sentences its own citations do not back. The text is
  /// returned as it was when nothing is left out.
  ({String text, int left}) _backed(String marked, Map<int, PassageHit> passages, Map<int, String> notes, Set<String> chats) {
    final sentences = askAnswerSentences(marked);
    final keep = <String>[];
    final evidence = <String, Set<String>?>{};
    var room = _uncitedRoom;
    for (final s in sentences) {
      final refs = history.citedKeys(s).toSet();
      final claim = s.replaceAll(citationPattern, ' ');
      if (refs.isEmpty) {
        room -= claim.trim().length;
        if (room >= 0) keep.add(s);
        continue;
      }
      final words = _stems(claim);
      final live = [for (final r in refs) evidence.putIfAbsent(r, () => _evidenceStems(r, passages, notes, chats))].nonNulls;
      // No live source: the citation is dropped later, and says so. No English
      // of the source, or a chat message: words cannot be compared.
      if (live.isEmpty || words.length < _longClaim || live.any((e) => e.isEmpty || e.any(words.contains))) keep.add(s);
    }
    final left = sentences.length - keep.length;
    return (text: left == 0 ? marked : keep.map((s) => s.trim()).join(' '), left: left);
  }

  /// The first letters of each word and each number, so "quoted" meets
  /// "quote".
  static Set<String> _stems(String text) => {
        for (final w in _words(text)) w.length > 5 ? w.substring(0, 5) : w,
        for (final n in numbersIn(text)) '$n',
      };

  /// Null: not a source of this answer. Empty: cannot be compared.
  Set<String>? _evidenceStems(String key, Map<int, PassageHit> passages, Map<int, String> notes, Set<String> chats) {
    if (isChatKey(key)) return chats.contains(key) ? const {} : null;
    final id = int.parse(key.substring(2));
    if (key.startsWith('n:')) {
      final note = notes[id];
      if (note == null) return null;
      return _mostlyLatin(note) ? _stems(note) : const {};
    }
    final h = passages[id];
    if (h == null) return null;
    if (h.rewriteEn == null && !_mostlyLatin(h.textOriginal)) return const {};
    return _stems([
      h.textOriginal,
      h.rewriteEn ?? '',
      h.personName,
      for (final e in h.entities) e.rawText,
      shortDate(h.callStartedAt),
      for (final r in db.db.select('SELECT what FROM promise WHERE passage_id = ?', [id])) r['what'],
    ].join(' '));
  }

  static bool _mostlyLatin(String s) => RegExp('[A-Za-z]').allMatches(s).length * 2 > s.length;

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

  /// The numbers a chat message supports: its own words, what was found in
  /// it, and when it was sent.
  _NumberPool _messagePool(ChatMessageHit m) {
    final at = DateTime.fromMillisecondsSinceEpoch(m.sentAtMs);
    final pool = _NumberPool()
      ..addDate(at)
      ..addText(m.text, at)
      ..addText(m.found, at)
      ..numbers.addAll(m.numbers);
    for (final d in m.dates) {
      pool.addDate(istDate(d));
    }
    return pool;
  }

  /// Numbers each cited source supports, keyed `p:ID` / `n:ID`. Amounts are
  /// in rupees (Promise and entity amounts are stored in paise); dates are
  /// kept apart. "20 boxes" is not verified by a call on the 20th, "20 Jan"
  /// not by a call on 20 Dec, and "20 Dec" not by 20 boxes.
  Map<String, _NumberPool> _evidence(Iterable<PassageHit> passages, List<int> noteIds) {
    final out = <String, _NumberPool>{};
    final ids = <int>[];
    for (final h in passages) {
      final pool = out.putIfAbsent('p:${h.passageId}', _NumberPool.new);
      ids.add(h.passageId);
      final at = DateTime.fromMillisecondsSinceEpoch(h.callStartedAt);
      pool.addDate(at);
      pool.addText(h.textOriginal, at);
      if (h.rewriteEn != null) pool.addText(h.rewriteEn!, at);
      for (final e in h.entities) {
        final v = e.valueNum;
        if (v != null) pool.numbers.add(e.unit == 'paise' ? v / 100 : v);
        pool.addText(e.rawText, at);
        final date = parseIsoDate(e.valueDate);
        if (date != null) pool.addDate(date);
      }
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
        if (due != null) pool.addDate(istDate(due));
      }
    }
    if (noteIds.isNotEmpty) {
      for (final r in db.db.select(
        'SELECT s.id, s.heading, s.body, n.updated_at FROM note_section s JOIN note n ON n.id = s.note_id '
        'WHERE s.id IN (${List.filled(noteIds.length, '?').join(',')})',
        noteIds,
      )) {
        out
            .putIfAbsent('n:${r['id']}', _NumberPool.new)
            .addText('${r['heading'] ?? ''}\n${r['body']}', DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int));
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
    'mon': 1, 'monday': 1, 'tue': 2, 'tues': 2, 'tuesday': 2, 'wed': 3, 'wednesday': 3, 'thu': 4, 'thur': 4, //
    'thurs': 4, 'thursday': 4, 'fri': 5, 'friday': 5, 'sat': 6, 'saturday': 6, 'sun': 7, 'sunday': 7,
    'सोमवार': 1, 'मंगलवार': 2, 'मंगळवार': 2, 'बुधवार': 3, 'गुरुवार': 4, 'गुरूवार': 4, 'शुक्रवार': 5, 'शनिवार': 6, //
    'रविवार': 7,
    'திங்கள்': 1, 'செவ்வாய்': 2, 'புதன்': 3, 'வியாழன்': 4, 'வெள்ளி': 5, 'சனி': 6, 'ஞாயிறு': 7,
  };
  // "5 tarikh", "5 तारीख", "5-ஆம் தேதி": the 5th of a month.
  static const _dayWords = {
    'tarikh': true, 'tareekh': true, 'तारीख': true, 'तारिख': true, 'तारख': true, 'तारखे': true, 'தேதி': true, //
  };

  // What Marathi and Tamil add to a month or day word ("14 डिसेंबरला", "14
  // டிசம்பரில்", "5 தேதிக்குள்"). Only these: "मार्चिंग" is not March and
  // "தேதிகள்" is "dates".
  static final _ending = RegExp(
    '^(?:ला|लाच|त|ात|मध्ये|पर्यंत|पासून|च्या|चा|ची|चे|चं|नंतर|पूर्वी|अखेर|स'
    '|ில்|ின்|ிலிருந்து|ிற்கு|ுக்கு|ுக்குள்|்சில்|்டில்'
    '|யில்|யின்|யிலிருந்து|யிற்கு|யன்று|க்கு|க்குள்)\$',
  );

  /// The entry of [names] that [word] is, with or without an ending. In Tamil
  /// the ending replaces the last sign. "मे" and "மே" never take one, because
  /// they start other words ("7 मेहता").
  static T? _named<T>(Map<String, T> names, String word) {
    final exact = names[word];
    if (exact != null) return exact;
    for (final MapEntry(key: name, :value) in names.entries) {
      if (name.length < 3) continue;
      final stem = name.endsWith('்') ? name.substring(0, name.length - 1) : name;
      if (word.startsWith(stem) && _ending.hasMatch(word.substring(stem.length))) return value;
    }
    return null;
  }

  static int? _monthOf(String word) => _monthsEn[word] ?? _named(_monthsIndic, word);

  // Space on one line: a date never runs over a line break.
  static const _sp = r'[^\S\r\n]';
  static const _word = r'[\p{L}\p{M}]+';

  // "9 Dec", "9th of December", "9-ஆம் தேதி": the word right after the number.
  static final _wordAfter = RegExp(
    '$_sp*(?:-$_sp*)?(?:of$_sp+|ஆம்$_sp+)?($_word)',
    caseSensitive: false,
    unicode: true,
  );
  // "Dec 9", "Dec. 9", "Friday, the 9", "2026 Dec 9": the word right before.
  // "दिसंबर महीने की 9 तारीख", "December mein 9 tarikh": with what joins them.
  static final _wordBefore = RegExp(
    '(?:(\\d+)$_sp*)?(?<![\\p{L}\\p{M}])($_word)([.,]?)(?:$_sp+the|((?:$_sp+(?:$_joins))*))$_sp*\$',
    caseSensitive: false,
    unicode: true,
  );
  static const _joins = 'की|के|में|महीने|महिन्याच्या|மாதம்|ki|ke|me|mein|mahine|month';
  static const _beforeWindow = 32;
  static final _yearAfter = RegExp(',?$_sp+(\\d{4})(?!\\d|[,.]\\d)');
  static final _onTheBefore = RegExp('(?<![\\p{L}\\p{M}])(?:on|by|till|until|since)$_sp+(?:the$_sp+)?\$',
      caseSensitive: false, unicode: true);
  // "3 to 5 Dec" and "Dec 3 to 5".
  static const _to = r'(?:-|–|to|and|or|se|से|ya|या|aur|और|ते|आणि|முதல்)';
  static final _rangeAfter = RegExp('$_sp*$_to$_sp*\\d{1,2}(?:st|nd|rd|th)?(?!\\d)', caseSensitive: false);
  static final _rangeBefore = RegExp(
    '(?<![\\p{L}\\p{M}])($_word)\\.?$_sp+\\d{1,2}(?:st|nd|rd|th)?$_sp*$_to$_sp*\$',
    caseSensitive: false,
    unicode: true,
  );
  // "2026-12-14", as the tools give dates to the model, "14/12/2026" and "14-12-2026". A
  // letter next to one makes it a code.
  static const _code = r'A-Za-zÀ-ɏ\d_-';
  static final _isoDate = RegExp('(?<![$_code])(\\d{4})-(\\d{2})-(\\d{2})(?![$_code])');
  static final _dashDate = RegExp('(?<![$_code])(\\d{1,2})-(\\d{1,2})-(\\d{4})(?![$_code])');
  static final _slashDate = RegExp('(?<![/$_code])(\\d{1,2})/(\\d{1,2})(?:/(\\d{4}|\\d{2}))?(?![/$_code])');
  static const _fractions = {'1/2', '1/4', '3/4'};
  static final _partOf = RegExp('$_sp+(?:of|inch)\\b|"', caseSensitive: false);
  static final _plainNumber = RegExp(r'^\d{1,4}$');
  static final _moneyAfter = RegExp('/-|$_sp*(?:rs\\b|inr\\b|rupee|रु|ரூ)', caseSensitive: false);
  static const _ko = {'ko', 'को', 'ला', 'रोजी'};
  // Words that can follow a date. Any other word may be what is counted: "Thursday, 3 boxes".
  static const _notCounted = {
    ..._ko, 'and', 'or', 'at', 'by', 'for', 'in', 'to', 'from', 'with', 'he', 'she', 'they', 'you', 'i', 'it', 'we', //
    'was', 'is', 'will', 'as', 'but', 'so', 'when', 'that', 'after', 'before', 'around', 'se', 'tak', 'par', 'aur', 'ya',
    'से', 'तक', 'पर', 'और', 'या', 'आणि', 'அன்று', 'மற்றும்', 'முதல்', 'வரை',
  };

  static final _anyWord = RegExp(_word, unicode: true);
  static Set<int> _monthsIn(String text) =>
      {for (final w in _anyWord.allMatches(text)) ?_monthOf(w[0]!.toLowerCase())};

  static bool _isYear(int n) => n >= 1900 && n <= 2100;
  static int? _exactMonth(String word) => _monthsEn[word] ?? _monthsIndic[word];

  /// The word that ends at [at], with the number before it; null at a line
  /// start or when the word is longer than the window.
  static RegExpMatch? _before(String text, int at) {
    final from = (at - _beforeWindow).clamp(0, text.length);
    final m = _wordBefore.firstMatch(text.substring(from, at));
    return m == null || (from > 0 && m.start == 0) ? null : m;
  }

  static int? _weekdayBefore(RegExpMatch? before) =>
      before == null || before[1] != null ? null : _weekdays[before[2]!.toLowerCase()];

  /// The date that number [m] is written as a part of, or null when it is not
  /// part of a date. Parts the text does not give are null, so "9 tarikh" asks
  /// for any 9th and "9 Dec" for a 9 December. The month or weekday must touch
  /// the number, so "on 3 Dec for 3 boxes" does not lend the date to the boxes.
  static _DateClaim? _dateClaim(String text, RegExpMatch m) {
    // Money and grouped or decimal numbers ("₹3", "2,026") are never a date.
    final ordinal = m.group(4);
    final digits = m.group(0)!.substring(0, m.group(0)!.length - (ordinal?.length ?? 0));
    if (!_plainNumber.hasMatch(digits)) return null;
    final n = int.parse(digits);
    _DateClaim claim(int? y, int? mo, int? d, {int? weekday, bool sure = true}) =>
        (year: y, month: mo, day: d, weekday: weekday, sure: sure);
    final tail = _wordAfter.matchAsPrefix(text, m.end);
    final next = tail?[1]!.toLowerCase();
    final counted = next != null && !_notCounted.contains(next);
    final isDay = next != null && _named(_dayWords, next) != null;

    // The number starts at most 8 letters into its own date.
    for (var start = m.start; start >= 0 && start >= m.start - 8; start--) {
      final iso = _isoDate.matchAsPrefix(text, start);
      if (iso != null && m.end <= iso.end) {
        final y = int.parse(iso[1]!), mo = int.parse(iso[2]!);
        return switch (m.start - start) {
          0 => claim(y, null, null),
          5 => claim(y, mo, null),
          _ => claim(y, mo, n, weekday: _weekdayBefore(_before(text, start))),
        };
      }
      final slash = _slashDate.matchAsPrefix(text, start) ?? _dashDate.matchAsPrefix(text, start);
      if (slash != null && m.end <= slash.end) {
        final sure = slash[3] != null;
        if (!sure) {
          // "3/4" is a size unless the words around it say it is a day.
          final said = _onTheBefore.hasMatch(text.substring((start - 12).clamp(0, start), start)) ||
              _ko.contains(_wordAfter.matchAsPrefix(text, slash.end)?[1]?.toLowerCase());
          if (_partOf.matchAsPrefix(text, slash.end) != null || (_fractions.contains(slash[0]) && !said)) return null;
        }
        final y = sure ? int.parse(slash[3]!) + (slash[3]!.length == 2 ? 2000 : 0) : null;
        final mo = int.parse(slash[2]!);
        if (mo < 1 || mo > 12 || int.parse(slash[1]!) > 31) return null;
        if (m.start == start) return claim(y, mo, n, weekday: _weekdayBefore(_before(text, start)), sure: sure);
        return m.start == start + slash[1]!.length + 1 ? claim(y, mo, null, sure: sure) : claim(y, null, null);
      }
    }
    if (_isYear(n) && ordinal == null) {
      return _moneyAfter.matchAsPrefix(text, m.end) == null ? claim(n, null, null, sure: false) : null;
    }
    if (n < 1 || n > 31) return null;
    int? yearAt(int end) => int.tryParse(_yearAfter.matchAsPrefix(text, end)?[1] ?? '');
    int? monthIn(Match word) => _monthOf(word[1]!.toLowerCase());
    bool countedAfter(int end) {
      final word = _wordAfter.matchAsPrefix(text, end)?[1]?.toLowerCase();
      return word != null && !_notCounted.contains(word);
    }

    // The word before: a month (with its year, "2026 Dec 3"), a weekday, or
    // neither. In "3 Dec 9 boxes" the month belongs to the 3, and in "In
    // December, 3 boxes" to neither.
    final before = _before(text, m.start);
    final weekday = _weekdayBefore(before);
    int? monthBefore, yearBefore;
    if (before != null) {
      final lead = before[1], word = before[2]!.toLowerCase(), mark = before[3]!;
      if (mark.isEmpty || (mark == '.' && word.length <= 4 && !counted)) {
        if (lead != null && lead.length == 4 && _isYear(int.parse(lead))) yearBefore = int.parse(lead);
        if (lead == null || yearBefore != null) monthBefore = isDay ? _monthOf(word) : _exactMonth(word);
      }
    }

    if (tail != null) {
      final month = monthIn(tail);
      if (month != null) {
        // "15 may qualify": the verb, or a day in May.
        final sure = tail[1] != 'may' || !countedAfter(tail.end);
        return claim(yearAt(tail.end), month, n, weekday: weekday, sure: sure);
      }
      if (isDay) {
        // "9 तारीख दिसंबर 2025", "दिसंबर की 9 तारीख".
        final then = monthBefore == null ? _wordAfter.matchAsPrefix(text, tail.end) : null;
        final thenMonth = then == null ? null : monthIn(then);
        return claim(yearBefore ?? (thenMonth == null ? null : yearAt(then!.end)), monthBefore ?? thenMonth, n,
            weekday: weekday);
      }
    }
    // "On December 3 Ramesh came" is a day, "In December 3 boxes came" is not,
    // and in "December ke 3 box" the 3 never is.
    if (monthBefore != null && (before![4] ?? '').isEmpty) {
      return claim(yearBefore ?? yearAt(m.end), monthBefore, n, sure: !counted || ordinal != null);
    }

    final to = _rangeAfter.matchAsPrefix(text, m.end);
    final end = to == null ? null : _wordAfter.matchAsPrefix(text, to.end);
    if (end != null) {
      final month = monthIn(end);
      if (month != null) return claim(yearAt(end.end), month, n, sure: false);
      if (_named(_dayWords, end[1]!.toLowerCase()) != null) return claim(null, null, n, sure: false);
    }
    final lead = text.substring((m.start - _beforeWindow).clamp(0, m.start), m.start);
    final rangeMonth = _exactMonth(_rangeBefore.firstMatch(lead)?[1]?.toLowerCase() ?? '');
    if (rangeMonth != null) return claim(null, rangeMonth, n, sure: false);
    if (counted) return null;
    if (weekday != null) return claim(null, null, n, weekday: weekday);
    if (ordinal != null && _onTheBefore.hasMatch(lead)) return claim(null, null, n);
    // "20 ko aayega" is a day, "20 ko diya" gave it to 20 of them.
    return _ko.contains(next) ? claim(null, null, n, sure: false) : null;
  }
}

/// A date as an answer or a source writes it; null for a part it does not
/// give. [sure] is false when the number may also be a plain quantity.
typedef _DateClaim = ({int? year, int? month, int? day, int? weekday, bool sure});

/// The numbers one source (or a claim's sources) supports.
class _NumberPool {
  final numbers = <double>{};

  /// Clock times a source says ("05:30").
  final times = <String>{};

  /// When the call was, when a Promise is due, and the days a source names.
  final dates = <DateTime>{};
  final _checked = <_DateClaim, bool>{};

  void addDate(DateTime d) => dates.add(DateTime.utc(d.year, d.month, d.day));

  /// The quantities, times and dates [text] says. [said] is when it was said:
  /// a day without its month or year is the nearest ones ("20 tarikh" on 3
  /// December is 20 November, December or January).
  void addText(String text, DateTime said) {
    final ascii = _asciiDigits(text);
    late final months = AnswerGuard._monthsIn(ascii);
    for (final m in _numberPattern.allMatches(ascii)) {
      times.addAll(_clocks(ascii, m));
      if (m.group(1) != null) continue;
      final claim = AnswerGuard._dateClaim(ascii, m);
      if ((claim == null || !claim.sure) && !_isRank(m)) numbers.addAll(_valuesOf(m));
      if (claim != null && claim.day != null) _addSaid(claim, said, months);
    }
  }

  /// [months] are the ones the source names: "February mein aana, 15 tarikh ko".
  void _addSaid(_DateClaim c, DateTime said, Set<int> months) {
    final found = <DateTime>{};
    void add(int y, int mo) {
      final d = DateTime.utc(y, mo, c.day!);
      // 31 February is no day at all.
      if (d.month == mo && d.day == c.day) found.add(d);
    }

    for (var i = -1; i <= 1; i++) {
      final near = DateTime.utc(said.year, said.month + i);
      if (c.month == null) add(c.year ?? near.year, near.month);
      for (final mo in c.month == null ? months : {c.month!}) {
        add(c.year ?? said.year + i, mo);
      }
    }
    // "Friday the 4th" is only a 4th that is a Friday, unless they got it wrong.
    final named = found.where((d) => d.weekday == c.weekday);
    dates.addAll(named.isEmpty ? found : named);
  }

  void addAllFrom(Iterable<_NumberPool> pools) {
    for (final p in pools) {
      numbers.addAll(p.numbers);
      times.addAll(p.times);
      dates.addAll(p.dates);
    }
  }

  /// Whether a source backs a number that means one of [v]. Written as a date
  /// ([claim]), it needs one source date that has all of its parts: the day of
  /// one date and the month of another do not add up to a third, and 20 boxes
  /// do not back "20 Dec". A [rank] ("the 3rd floor") is only checked as a date.
  bool verifies(List<double> v, _DateClaim? claim, {required bool rank}) {
    if (claim == null) return rank || v.any(_hasNumber);
    return _checked[claim] ??= _hasDate(claim) || (!claim.sure && (rank || v.any(_hasNumber)));
  }

  bool _hasNumber(double v) => numbers.any((x) => (x - v).abs() < 1e-6);

  bool _hasDate(_DateClaim c) {
    bool same(int? asked, int given) => asked == null || asked == given;
    return dates.any(
      (d) => same(c.year, d.year) && same(c.month, d.month) && same(c.day, d.day) && same(c.weekday, d.weekday),
    );
  }
}
