/// The chat messages Ask answers from and cites: WhatsApp messages of the
/// last 30 days, and the quotes that stay after that. Only People the User
/// has had a call with.
library;

import 'dart:convert';

import '../memory/database.dart';
import '../memory/values.dart' show formatRupees;
import '../retrieval/fts_query.dart';
import '../retrieval/models.dart' show personNameColumns, personShownName, shortDate;
import 'chat_store.dart';
import 'settle.dart' show DealRef;

/// One message a chat source is about, as Ask shows and cites it.
class ChatMessageHit {
  const ChatMessageHit({
    required this.key,
    required this.app,
    required this.personId,
    required this.personName,
    required this.sentAtMs,
    required this.byUser,
    required this.text,
    this.found = '',
    this.numbers = const {},
    this.dates = const [],
  });

  /// `m:ID` (`chat_message`) or `f:ID` (`chat_fact`).
  final String key;
  final ChatApp app;
  final int personId;
  final String personName;
  final int sentAtMs;
  final bool byUser;

  /// The exact words.
  final String text;

  /// What the AI found in it, in English, to search by.
  final String found;

  /// Amounts in rupees, and dates, that it states in words ("Friday").
  final Set<double> numbers;
  final List<int> dates;

  /// "Amit · WhatsApp · 17 Dec"
  String get label => '$personName · ${app.label} · ${shortDate(sentAtMs)}';

  /// What the key names, to notice an edit or an id used again.
  String get evidence => jsonEncode([app.name, personId, sentAtMs, text]);
}

/// `m:12` or `f:3`.
bool isChatKey(String key) => key.startsWith('m:') || key.startsWith('f:');

class ChatSearch {
  ChatSearch(this.m);
  final MemoryDatabase m;

  static const _maxText = 500;

  static final _person = "cp.person_id, s.kind AS app, ${personNameColumns('p')}";
  static const _joins = 'JOIN chat_source s ON s.id = x.source_id JOIN chat_person cp ON cp.id = x.chat_person_id JOIN person p ON p.id = cp.person_id';

  // Small talk is never sent to the AI, here either.
  static final _messages =
      "SELECT 'm:' || x.id AS key, x.id, x.sent_at, x.by_user, x.text, x.media, x.source_id, x.external_id AS message_id, $_person FROM chat_message x $_joins "
      "WHERE x.state <> 'small_talk' AND (x.text <> '' OR x.media IS NOT NULL)";
  // A quote whose message is still there would be the same source twice.
  static final _facts =
      "SELECT 'f:' || x.id AS key, x.id, x.sent_at, x.by_user, x.quote AS text, NULL AS media, x.source_id, x.message_id, $_person FROM chat_fact x $_joins WHERE x.quote <> ''";
  static const _alone =
      "AND NOT EXISTS (SELECT 1 FROM chat_message cm WHERE cm.source_id = x.source_id AND cm.external_id = x.message_id AND cm.text <> '')";

  /// Whether there is anything to search.
  bool get hasAny => m.db.select(
    'SELECT 1 FROM chat_person cp WHERE cp.person_id IS NOT NULL AND (EXISTS (SELECT 1 FROM chat_message x WHERE x.chat_person_id = cp.id) '
    'OR EXISTS (SELECT 1 FROM chat_fact f WHERE f.chat_person_id = cp.id)) LIMIT 1',
  ).isNotEmpty;

  /// The best matches for [query], then the newest, in the order they were
  /// sent. Messages are often in Hindi and the query in English, so the newest
  /// ones come along for the AI to read.
  List<ChatMessageHit> find({String? query, int? personId, int? fromMs, int? toMs, int limit = 20}) {
    final where = [
      if (personId != null) 'AND cp.person_id = $personId',
      if (fromMs != null) 'AND x.sent_at >= $fromMs',
      if (toMs != null) 'AND x.sent_at <= $toMs',
    ].join(' ');
    final all = _hits(
      m.db.select('$_messages $where UNION ALL $_facts $_alone $where ORDER BY sent_at DESC LIMIT 1500'),
    );
    final words = ftsTokens(query ?? '');
    int score(ChatMessageHit h) {
      if (words.isEmpty) return 0;
      final has = ftsTokens('${h.personName} ${h.text} ${h.found}', dropStopWords: false);
      return words.where((w) => has.any((t) => t == w || (w.length > 3 && t.startsWith(w)))).length;
    }

    final ranked = [for (final (i, h) in all.indexed) (h: h, i: i, score: score(h))]
      ..sort((a, b) => a.score != b.score ? b.score - a.score : a.i - b.i);
    return [for (final r in ranked.take(limit)) r.h]..sort((a, b) => a.sentAtMs.compareTo(b.sentAtMs));
  }

  /// The messages [keys] name, those that are still in Memory.
  Map<String, ChatMessageHit> byKeys(Iterable<String> keys) {
    String ids(String kind) => [for (final k in keys) if (k.startsWith('$kind:')) int.parse(k.substring(2))].join(',');
    final m = ids('m'), f = ids('f');
    if (m.isEmpty && f.isEmpty) return const {};
    return {
      for (final h in _hits(this.m.db.select('$_messages AND x.id IN ($m) UNION ALL $_facts AND x.id IN ($f)'))) h.key: h,
    };
  }

  List<ChatMessageHit> _hits(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return const [];
    final facts = <(int, String), List<Map<String, Object?>>>{};
    for (final r in m.db.select(
      'SELECT f.source_id, f.message_id, '
      'CASE WHEN ps.id IS NULL THEN f.what ELSE ps.what END AS what, '
      'CASE WHEN ps.id IS NULL THEN f.amount_paise ELSE ps.amount_paise END AS amount_paise, '
      'CASE WHEN ps.id IS NULL THEN f.due_at ELSE ps.due_at END AS due_at '
      'FROM chat_fact f LEFT JOIN promise_start ps ON ps.fact_id = f.id '
      'WHERE f.source_id IN (${{for (final r in rows) r['source_id']}.join(',')})',
    )) {
      (facts[(r['source_id'] as int, r['message_id'] as String)] ??= []).add(r);
    }
    return [
      for (final r in rows)
        () {
          final of = facts[(r['source_id'] as int, r['message_id'] as String)] ?? const [];
          final text = r['text'] as String? ?? '';
          return ChatMessageHit(
            key: r['key'] as String,
            app: ChatApp.fromWire(r['app'] as String),
            personId: r['person_id'] as int,
            personName: personShownName(r),
            sentAtMs: r['sent_at'] as int,
            byUser: r['by_user'] == 1,
            text: text.isEmpty ? '(${r['media']})' : (text.length > _maxText ? '${text.substring(0, _maxText)}…' : text),
            found: [for (final f in of) f['what'] as String].join(' '),
            numbers: {for (final f in of) if (f['amount_paise'] case final int a) a / 100},
            dates: [for (final f in of) ?f['due_at'] as int?],
          );
        }(),
    ];
  }
}

/// What one call changed about a Promise that a chat had said otherwise.
class CallChange {
  const CallChange({required this.what, required this.app, required this.chatAtMs, required this.before, required this.after});
  final String what;
  final ChatApp app;
  final int chatAtMs;

  /// "₹5,20,000 by 17 Dec", only the details that changed.
  final String before;
  final String after;
}

/// "What this call changed from WhatsApp": Promises made on [callId] whose
/// terms before it came from a chat and are different now.
List<CallChange> callChanges(ChatStore chats, int callId, {required String Function(int ms) day}) {
  final out = <CallChange>[];
  for (final r in chats.m.db.select("SELECT id, what FROM promise WHERE call_id = ? AND status = 'open' ORDER BY id", [callId])) {
    final all = chats.history(DealRef.call(r['id'] as int));
    final at = all.indexWhere((v) => v.callId == callId);
    if (at < 1) continue;
    final now = all[at];
    // The latest word on each detail before the call. New terms count: the
    // call is what settled them.
    PromiseVersion? amount, due;
    for (final v in all.take(at)) {
      if (v.amountPaise != null) amount = v;
      if (v.dueAt != null) due = v;
    }
    final newAmount = now.amountPaise != null && amount?.app != null && amount!.amountPaise != now.amountPaise;
    final newDue = now.dueAt != null && due?.app != null && day(due!.dueAt!) != day(now.dueAt!);
    if (!newAmount && !newDue) continue;
    String terms(int? a, int? d) => [if (newAmount) formatRupees(a!), if (newDue) 'by ${day(d!)}'].join(' ');
    final from = newAmount ? amount : due!;
    out.add(
      CallChange(
        what: r['what'] as String,
        app: from.app!,
        chatAtMs: from.atMs,
        before: terms(amount?.amountPaise, due?.dueAt),
        after: terms(now.amountPaise, now.dueAt),
      ),
    );
  }
  return out;
}
