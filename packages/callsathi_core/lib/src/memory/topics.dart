/// Topics: calls about the same thing, across People. "TMT steel · Baner"
/// holds what the supplier quoted, what the site engineer said and what the
/// partner promised, each with its call.
///
/// Worked out on the phone each time it is read: plain SQLite and Dart, no
/// model, no network, no writes. Only the User's own title or removal is
/// stored (`topic_edit`). A Call can be in several topics, because the unit
/// is a Passage, not a Call.
///
/// How two Passages meet:
///
/// 1. Terms come from what the digest already found: items (the strongest),
///    places, organisations, then English keywords. Names of People, units,
///    numbers and everyday business words never count.
/// 2. One shared item is enough within [_itemDays], also when one call has it
///    only as a keyword; otherwise terms worth [_farScore] within
///    [_topicDays]. Two shared terms with the same Person count one more.
/// 3. An item that is in most calls (a tile dealer's "tile") is worth no more
///    than a keyword.
/// 4. Only a topic's own main terms pull a new Passage in, so one long call
///    does not chain two subjects together.
library;

import 'dart:convert';
import 'dart:math';

import '../retrieval/quote_words.dart';
import 'database.dart';
import 'models.dart';

/// One thing one Person said about the topic.
class TopicBit {
  const TopicBit({
    required this.callId,
    required this.passageIdx,
    required this.personId,
    required this.person,
    required this.startedAt,
    required this.atMs,
    required this.line,
  });

  final int callId;
  final int passageIdx;
  final int personId;

  /// By the app's name rule: "Raju", "Probably: Raju" or "Unsaved person".
  final String person;

  /// When the Call started (Unix ms).
  final int startedAt;

  /// Where in the Call it was said.
  final int atMs;

  /// The English line, or the words as said.
  final String line;
}

/// Turns of one Call, both ends included.
typedef TurnRanges = List<({int from, int to})>;

class Topic {
  const Topic({
    required this.title,
    required this.byUser,
    required this.bits,
    required this.quoteCallIds,
    required this.isSample,
    this.quoteTurnRanges = const {},
  });

  final String title;

  /// The User typed [title].
  final bool byUser;

  /// Newest first; within a Call, in the order said.
  final List<TopicBit> bits;

  /// The latest Call of each Person who gave the User a price, newest first,
  /// at most five: ready for `compareQuotes`. Fewer than two: nothing to
  /// compare.
  final List<int> quoteCallIds;

  /// The turns of each Call in [quoteCallIds] that are on this topic, for
  /// `compareQuotes`: the rest of the Call can quote another item.
  final Map<int, TurnRanges> quoteTurnRanges;
  final bool isSample;

  /// Stable while the topic keeps its first Passage: names it in a link.
  String get key => '${bits.last.callId}-${_firstIdx()}';
  int _firstIdx() => bits.where((b) => b.callId == bits.last.callId).map((b) => b.passageIdx).reduce(min);

  List<int> get callIds => {for (final b in bits) b.callId}.toList();
  int get people => {for (final b in bits) b.personId}.length;
  int get lastAt => bits.first.startedAt;
  bool get hasQuotes => quoteCallIds.length >= 2;

  /// Whether [key] (perhaps from before an older Call joined or was erased)
  /// names this topic.
  bool holds(String key) => bits.any((b) => '${b.callId}-${b.passageIdx}' == key);
}

const _itemDays = 45;
const _topicDays = 120;
const _farScore = 4;
const _nearScore = 3;
const _coreTerms = 6;
const _dayMs = 86400000;

/// Business words that name no subject on their own.
final _generic = [
  for (final w in const [
    'meeting', 'update', 'document', 'file', 'photo', 'email', 'mail', 'link', 'details', 'detail', 'list', 'plan',
    'project', 'client', 'team', 'delivery', 'dispatch', 'supply', 'supplier', 'service', 'visit', 'follow', 'followup',
    'confirmation', 'confirm', 'request', 'requirement', 'discussion', 'schedule', 'deadline', 'status', 'issue',
    'problem', 'reminder', 'question', 'answer', 'work', 'job', 'thing', 'business', 'company', 'friday',
    'monday', 'tuesday', 'wednesday', 'thursday', 'saturday', 'sunday', 'number', 'amount', 'quantity', 'size', 'sample',
    'tamil', 'marathi', 'hindi', 'english', 'telugu', 'bengali', 'road', 'nagar', 'street', 'market', 'area', 'city',
    'greeting', 'conversation', 'verification', 'send', 'sending', 'receive', 'time', 'date', 'urgent', 'pending', //
  ])
    Term(normaliseWord(w)),
];

final _quote = RegExp(r'\b(quot\w*|rate|price|bhav|bhaav|daam|per \w+)\b|₹[\d,.]+/|रेट|भाव|दाम', caseSensitive: false);

class _TopicTerm {
  _TopicTerm(this.term, this.weight);
  final Term term;

  /// 3 item, 2 place or organisation, 1 keyword.
  int weight;
}

class _Bit {
  _Bit(this.callId, this.idx, this.turnFrom, this.turnTo, this.personId, this.startedAt, this.bit, {required this.sample});
  final int callId, idx, turnFrom, turnTo, personId, startedAt;
  final bool sample;
  final TopicBit bit;
  final terms = <_TopicTerm>[];
  final phrases = <({int weight, String raw, List<Term> terms})>[];

  /// 2: they gave a rate or a quote; 1: some other amount (an advance, a
  /// bill); 0: none, or the User said it.
  int priced = 0;
  String? title;

  void add(Term t, int weight) {
    for (final x in terms) {
      if (x.term.same(t)) {
        x.weight = max(x.weight, weight);
        return;
      }
    }
    terms.add(_TopicTerm(t, weight));
  }
}

class _Group {
  _Group(this.sample);
  final bool sample;
  final bits = <_Bit>[];
  int lastAt = 0;
  String? title;

  /// Each term with its weight and the Calls that say it.
  final terms = <({Term term, int weight, Set<int> calls})>[];

  final people = <int>{};
  List<({Term term, int weight, Set<int> calls})>? _core;

  void add(_Bit b) {
    bits.add(b);
    people.add(b.personId);
    _core = null;
    lastAt = max(lastAt, b.startedAt);
    for (final t in b.terms) {
      final i = terms.indexWhere((x) => x.term.same(t.term));
      if (i < 0) {
        terms.add((term: t.term, weight: t.weight, calls: {b.callId}));
      } else {
        terms[i].calls.add(b.callId);
        if (t.weight > terms[i].weight) terms[i] = (term: terms[i].term, weight: t.weight, calls: terms[i].calls);
      }
    }
  }

  List<({Term term, int weight, Set<int> calls})> get core =>
      _core ??= ([...terms]..sort((a, b) => (b.weight * b.calls.length).compareTo(a.weight * a.calls.length))).take(_coreTerms).toList();

  int score(_Bit b) {
    var sum = 0;
    for (final c in core) {
      for (final t in b.terms) {
        if (c.term.same(t.term)) {
          // An item on one call is often only a keyword on the next.
          sum += max(c.weight, t.weight);
          break;
        }
      }
    }
    // The same Person, still on it.
    return sum >= 2 && people.contains(b.personId) ? sum + 1 : sum;
  }
}

/// The topics of the last [maxCalls] Calls, latest activity first. Only ones
/// with two Calls or more, unless the User named it. Replays are left out,
/// and a Sample never mixes with a real Call.
List<Topic> readTopics(MemoryDatabase m, {int maxCalls = 400}) {
  final bits = _load(m, maxCalls);
  _weighCommon(bits);
  final groups = <_Group>[];
  _Group? previous;
  int? previousCall;
  for (final b in bits) {
    if (b.callId != previousCall) previous = null;
    previousCall = b.callId;
    _Group? to;
    if (b.title != null) {
      to = groups.where((g) => g.sample == b.sample && g.title == b.title).firstOrNull;
      to ??= _Group(b.sample)..title = b.title;
      if (to.bits.isEmpty) groups.add(to);
    } else {
      var best = 0;
      for (final g in groups) {
        if (g.sample != b.sample) continue;
        final days = (b.startedAt - g.lastAt) / _dayMs;
        final score = g.score(b);
        if (score < (days <= _itemDays ? _nearScore : _farScore) || days > _topicDays) continue;
        // The better match, then the one talked about most recently.
        if (score > best || (score == best && g.lastAt > to!.lastAt)) {
          best = score;
          to = g;
        }
      }
      if (to == null) {
        final names = b.terms.any((t) => t.weight >= 2);
        // "Haan, Friday tak" after the steel talk is still about steel.
        if (!names) to = previous;
        if (to == null) {
          if (b.terms.isEmpty) continue;
          to = _Group(b.sample);
          groups.add(to);
        }
      }
    }
    to.add(b);
    previous = to;
  }
  final out = <Topic>[];
  for (final g in groups) {
    if (g.title == null && {for (final b in g.bits) b.callId}.length < 2) continue;
    final title = g.title ?? _title(g);
    if (title == null) continue;
    final ordered = [...g.bits]
      ..sort((a, b) {
        final byCall = b.startedAt.compareTo(a.startedAt);
        if (byCall != 0) return byCall;
        final byId = b.callId.compareTo(a.callId);
        return byId != 0 ? byId : a.idx.compareTo(b.idx);
      });
    // Each Person's latest quote, or their latest other amount without one.
    final quotes = <int, _Bit>{};
    for (final b in ordered) {
      final last = quotes[b.personId];
      if (b.priced > (last?.priced ?? 0)) quotes[b.personId] = b;
    }
    final quoted = quotes.values.toList()..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final quoteIds = [for (final b in quoted.take(5)) b.callId];
    out.add(Topic(
      title: title,
      byUser: g.title != null,
      bits: [for (final b in ordered) b.bit],
      quoteCallIds: quoteIds,
      quoteTurnRanges: {
        for (final id in quoteIds)
          id: [
            for (final b in g.bits)
              if (b.callId == id) (from: b.turnFrom, to: b.turnTo),
          ],
      },
      isSample: g.sample,
    ));
  }
  out.sort((a, b) => b.lastAt.compareTo(a.lastAt));
  return out;
}

/// The User's title for [topic]. Two topics given the same title become one.
void renameTopic(MemoryDatabase m, Topic topic, String title, {required int nowMs}) {
  final t = title.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return;
  _edit(m, topic.bits, nowMs, title: t);
}

/// Takes one Call out of [topic]; its Passages join no topic by themselves.
void removeFromTopic(MemoryDatabase m, Topic topic, int callId, {required int nowMs}) =>
    _edit(m, topic.bits.where((b) => b.callId == callId), nowMs, removed: true);

/// Undo for [removeFromTopic].
void restoreToTopic(MemoryDatabase m, Topic topic, int callId, {required int nowMs}) => _edit(
  m,
  topic.bits.where((b) => b.callId == callId),
  nowMs,
  title: topic.byUser ? topic.title : null,
);

void _edit(MemoryDatabase m, Iterable<TopicBit> bits, int nowMs, {String? title, bool removed = false}) => m.transaction(() {
  for (final b in bits) {
    // The Call may have been erased since the topic was read.
    m.db.execute(
      'INSERT INTO topic_edit(call_id, passage_idx, title, removed, updated_at) '
      'SELECT id, ?2, ?3, ?4, ?5 FROM call WHERE id = ?1 '
      'ON CONFLICT(call_id, passage_idx) DO UPDATE SET title = excluded.title, removed = excluded.removed, '
      'updated_at = excluded.updated_at',
      [b.callId, b.passageIdx, title, removed ? 1 : 0, nowMs],
    );
  }
});

/// The name to show for a Person, by the rule the app and widget use.
String shownPersonName(PersonRow p) {
  if (!p.hasShowableName) return 'Unsaved person';
  return p.isSavedContact || p.nameSource != 'inferred' ? p.displayName! : 'Probably: ${p.displayName!}';
}

List<_Bit> _load(MemoryDatabase m, int maxCalls) {
  final rows = m.db.select(
    'SELECT p.id, p.call_id, p.idx, p.turn_from, p.turn_to, p.person_id, p.t_start_ms, p.text_original, p.rewrite_en, p.keywords_en, '
    'c.started_at, c.is_sample, e.title, coalesce(e.removed, 0) AS removed FROM passage p JOIN call c ON c.id = p.call_id '
    'LEFT JOIN topic_edit e ON e.call_id = p.call_id AND e.passage_idx = p.idx '
    'WHERE p.call_id IN (SELECT id FROM call WHERE is_replay = 0 ORDER BY started_at DESC, id DESC LIMIT ?) '
    'ORDER BY c.started_at, c.id, p.idx',
    [maxCalls],
  );
  if (rows.isEmpty) return const [];
  final entities = <int, List<({String kind, String raw})>>{};
  for (final e in m.db.select(
    'SELECT e.passage_id, e.kind, e.raw_text FROM entity e LEFT JOIN turn t ON t.call_id = e.call_id AND t.idx = e.turn_idx '
    "WHERE e.passage_id IN (SELECT value FROM json_each(?)) AND (e.kind IN ('item','place','org') "
    // A price the User gave a customer is not a quote to compare.
    "OR (e.kind = 'amount' AND e.unit = 'paise' AND e.value_num > 0 AND coalesce(t.speaker, '') <> 'user')) ORDER BY e.id",
    [jsonEncode([for (final r in rows) r['id']])],
  )) {
    entities.putIfAbsent(e['passage_id'] as int, () => []).add((kind: e['kind'] as String, raw: e['raw_text'] as String));
  }
  final names = <Term>[];
  final shown = <int, String>{};
  for (final r in m.db.select('SELECT * FROM person')) {
    final p = PersonRow.fromRow(r);
    shown[p.id] = shownPersonName(p);
    // "Sharma Steel": "steel" is still a subject, so only the first word of a
    // name and its aliases are left out. An alias like "tile guy" says what a
    // tile supplier does: it is a subject, not a name.
    final does = [for (final w in Talk(cleanText(p.role ?? ''), const []).words) w.term];
    for (final (n, alias) in [if (p.displayName case final d?) (d, false), for (final a in p.aliases) (a, true)]) {
      final w = Talk(cleanText(n), const []).words.firstOrNull;
      if (w == null || w.text.length <= 2 || (alias && does.any(w.term.same))) continue;
      names.add(w.term);
    }
  }
  final skip = {for (final t in [...names, ..._generic]) t.stem};
  final out = <_Bit>[];
  for (final r in rows) {
    if (r['removed'] as int == 1) continue;
    final personId = r['person_id'] as int;
    final original = r['text_original'] as String, english = (r['rewrite_en'] as String? ?? '').trim();
    final b = _Bit(
      r['call_id'] as int,
      r['idx'] as int,
      r['turn_from'] as int,
      r['turn_to'] as int,
      personId,
      r['started_at'] as int,
      TopicBit(
        callId: r['call_id'] as int,
        passageIdx: r['idx'] as int,
        personId: personId,
        person: shown[personId] ?? 'Unsaved person',
        startedAt: r['started_at'] as int,
        atMs: r['t_start_ms'] as int,
        line: _line(english.isEmpty ? original : english),
      ),
      sample: r['is_sample'] as int == 1,
    )..title = r['title'] as String?;
    List<Term> terms(String text) => [
      for (final w in Talk(cleanText(text), const []).words)
        if (w.isContent && !w.isExtra && !skip.contains(w.term.stem) && !RegExp(r'\d').hasMatch(w.text)) w.term,
    ];
    for (final e in entities[r['id']] ?? const <({String kind, String raw})>[]) {
      if (e.kind == 'amount') {
        b.priced = _quote.hasMatch('$original $english') ? 2 : 1;
        continue;
      }
      final ts = terms(e.raw);
      if (ts.isEmpty) continue;
      final weight = e.kind == 'item' ? 3 : 2;
      b.phrases.add((weight: weight, raw: e.raw.trim(), terms: ts));
      for (final t in ts) {
        b.add(t, weight);
      }
    }
    for (final t in terms(r['keywords_en'] as String? ?? '')) {
      b.add(t, 1);
    }
    // A price with nothing named here belongs to what was being discussed.
    out.add(b);
  }
  return out;
}

/// An item said in most Calls tells them apart no better than a keyword.
void _weighCommon(List<_Bit> bits) {
  final calls = {for (final b in bits) b.callId}.length;
  if (calls < 10) return;
  final seen = <String, Set<int>>{};
  for (final b in bits) {
    for (final t in b.terms) {
      (seen[t.term.stem] ??= {}).add(b.callId);
    }
  }
  for (final b in bits) {
    for (final t in b.terms) {
      if (seen[t.term.stem]!.length * 2 > calls) t.weight = 1;
    }
  }
}

String? _title(_Group g) {
  final core = g.core;
  String? phrase(int weight) {
    for (final c in core) {
      if (c.weight < weight) continue;
      final said = [
        for (final b in g.bits)
          for (final p in b.phrases)
            if (p.weight == weight && p.terms.any(c.term.same)) p.raw,
      ];
      if (said.isEmpty) continue;
      // Readable everywhere first, then the most said, then the shortest.
      final count = <String, int>{};
      for (final s in said) {
        count.update(s.toLowerCase(), (n) => n + 1, ifAbsent: () => 1);
      }
      said.sort((a, b) {
        int latin(String s) => RegExp(r'^[\x20-\x7E]+$').hasMatch(s) ? 0 : 1;
        final byScript = latin(a).compareTo(latin(b));
        if (byScript != 0) return byScript;
        final byCount = count[b.toLowerCase()]!.compareTo(count[a.toLowerCase()]!);
        return byCount != 0 ? byCount : a.length.compareTo(b.length);
      });
      return _clip(said.first, 28);
    }
    return null;
  }

  final item = phrase(3), where = phrase(2);
  final words = [
    for (final c in core)
      if (c.weight == 1 && c.calls.length > 1) c.term.stem,
  ];
  final parts = [?item, ?where, if (item == null) ...words.take(where == null ? 2 : 1)];
  if (parts.isEmpty) return null;
  return [for (final p in parts) p[0].toUpperCase() + p.substring(1)].join(' · ');
}

String _line(String text) {
  final t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  return _clip(t, 180);
}

String _clip(String s, int n) {
  final r = s.runes.toList();
  return r.length <= n ? s : '${String.fromCharCodes(r.take(n - 1)).trimRight()}…';
}
