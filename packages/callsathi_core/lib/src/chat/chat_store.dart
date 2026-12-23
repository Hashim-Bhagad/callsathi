/// Chats in Memory: the picked channels, who is who, what was found in the
/// messages, and how it lines up with call Promises.
library;

import 'package:sqlite3/sqlite3.dart' show Row;

import '../dto/enums.dart';
import '../memory/database.dart';
import '../memory/people.dart';
import '../memory/private_gate.dart';
import '../memory/tasks.dart';
import '../memory/tx.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'compare.dart';
import 'slack_api.dart';

/// The connected workspace (meta row; the tokens are in the Keystore store).
class SlackAccount {
  const SlackAccount({
    required this.teamId,
    required this.teamName,
    required this.userId,
    this.url,
    this.signedOut = false,
    this.checkedAt,
  });
  final String teamId;
  final String teamName;
  final String userId;
  final String? url;

  /// Slack ended the sign-in; the User has to connect again.
  final bool signedOut;
  final int? checkedAt;

  Map<String, Object?> toJson() => {
    'team': teamId, 'name': teamName, 'user': userId, 'url': url, 'signed_out': signedOut, 'checked': checkedAt, //
  };
  factory SlackAccount.fromJson(Map<String, Object?> j) => SlackAccount(
    teamId: j['team']! as String,
    teamName: j['name']! as String,
    userId: j['user']! as String,
    url: j['url'] as String?,
    signedOut: j['signed_out'] == true,
    checkedAt: j['checked'] as int?,
  );
  SlackAccount copy({bool? signedOut, int? checkedAt}) => SlackAccount(
    teamId: teamId, teamName: teamName, userId: userId, url: url, //
    signedOut: signedOut ?? this.signedOut, checkedAt: checkedAt ?? this.checkedAt,
  );
}

class ChatSourceRow {
  ChatSourceRow.fromRow(Row r)
    : id = r['id'] as int,
      externalId = r['external_id'] as String,
      name = r['name'] as String,
      type = SlackChannelType.fromWire(r['type'] as String),
      otherUserId = r['other_user_id'] as String?,
      readTo = r['read_to'] as String?,
      checkedAt = r['checked_at'] as int?;
  final int id;
  final String externalId;
  final String name;
  final SlackChannelType type;
  final String? otherUserId;
  final String? readTo;
  final int? checkedAt;
}

class ChatPersonRow {
  ChatPersonRow.fromRow(Row r)
    : id = r['id'] as int,
      externalId = r['external_id'] as String,
      name = r['display_name'] as String,
      personId = r['person_id'] as int?,
      state = r['state'] as String;
  final int id;
  final String externalId;
  final String name;
  final int? personId;

  /// `open`, `linked` or `no`.
  final String state;
}

/// "Is this the same Amit?"
class ChatPersonQuestion {
  const ChatPersonQuestion(this.person, this.candidates);
  final ChatPersonRow person;
  final List<({int id, String name})> candidates;
}

class ChatFactRow {
  ChatFactRow.fromRow(Row r)
    : id = r['id'] as int,
      kind = r['kind'] as String,
      owedBy = OwedBy.fromWire(r['owed_by'] as String),
      what = r['what'] as String,
      amountPaise = r['amount_paise'] as int?,
      dueAt = r['due_at'] as int?,
      duePhrase = r['due_phrase'] as String?,
      quote = r['quote'] as String,
      permalink = r['permalink'] as String?,
      sentAt = r['sent_at'] as int,
      byUser = r['by_user'] == 1,
      status = r['status'] as String,
      chatPersonId = r['chat_person_id'] as int,
      personName = r['person_name'] as String,
      personId = r['person_id'] as int?,
      sourceName = r['source_name'] as String,
      sourceType = SlackChannelType.fromWire(r['source_type'] as String);
  final int id;

  /// `promise`, or `change` (new terms for something already agreed).
  final String kind;
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final int? dueAt;
  final String? duePhrase;
  final String quote;
  final String? permalink;
  final int sentAt;
  final bool byUser;
  final String status;
  final int chatPersonId;

  /// The Person's name in Memory, else their name in the chat.
  final String personName;
  final int? personId;
  final String sourceName;
  final SlackChannelType sourceType;
}

/// "Doesn't match": a call Promise and a later chat message about it.
class ChatMismatch {
  const ChatMismatch({
    required this.matchId,
    required this.fact,
    required this.promiseId,
    required this.callId,
    required this.callStartedAt,
    required this.what,
    required this.callAmountPaise,
    required this.callDueAt,
    required this.callQuote,
    required this.callQuoteAtMs,
    required this.difference,
  });
  final int matchId;
  final ChatFactRow fact;
  final int promiseId;
  final int callId;
  final int callStartedAt;
  final String what;
  final int? callAmountPaise;
  final int? callDueAt;

  /// The words on the call, as said; null when the turn is gone.
  final String? callQuote;
  final int? callQuoteAtMs;
  final FactDifference difference;
}

class NewChatFact {
  const NewChatFact({
    required this.chatPersonId,
    required this.messageId,
    required this.sentAtMs,
    required this.byUser,
    required this.kind,
    required this.owedBy,
    required this.what,
    required this.quote,
    required this.confidence,
    required this.key,
    this.threadId,
    this.amountPaise,
    this.dueAt,
    this.duePhrase,
    this.permalink,
    this.promiseId,
  });
  final int chatPersonId;
  final String messageId;
  final String? threadId;
  final int sentAtMs;
  final bool byUser;
  final String kind;
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final int? dueAt;
  final String? duePhrase;
  final String quote;
  final String? permalink;
  final double confidence;
  final String key;

  /// The call Promise it is about, as the AI read it.
  final int? promiseId;
}

/// An open call Promise a chat message may be about.
class LinkablePromise {
  const LinkablePromise({
    required this.id,
    required this.personId,
    required this.owedBy,
    required this.what,
    required this.saidAtMs,
    this.amountPaise,
    this.dueAt,
  });
  final int id;
  final int personId;
  final OwedBy owedBy;
  final String what;
  final int saidAtMs;
  final int? amountPaise;
  final int? dueAt;
}

class ChatStore {
  ChatStore(this.m, {this.gate, this.clock = const SystemClock()});
  final MemoryDatabase m;

  /// Null only for reads.
  final PrivateGate? gate;
  final Clock clock;

  static const _accountKey = 'chat:slack_account';
  static const _kind = 'slack';

  late final _refresher = PersonRefresher(m, clock);

  // ------------------------------------------------------------- account

  SlackAccount? get account {
    final j = m.getMetaJson(_accountKey);
    return j == null ? null : SlackAccount.fromJson(j);
  }

  /// Connecting a different workspace or user starts clean.
  void connect(SlackAccount a) => inTx(m, () {
    final old = account;
    if (old != null && (old.teamId != a.teamId || old.userId != a.userId)) _clear();
    m.setMetaJson(_accountKey, a.toJson());
  });

  void markSignedOut() => _updateAccount((a) => a.copy(signedOut: true));
  void markChecked() => _updateAccount((a) => a.copy(checkedAt: clock.nowMs(), signedOut: false));

  void _updateAccount(SlackAccount Function(SlackAccount a) f) => inTx(m, () {
    final a = account;
    if (a != null) m.setMetaJson(_accountKey, f(a).toJson());
  });

  /// "Disconnect and delete": every chat row goes. Choices already made on
  /// call Promises ("Use Slack") stay, they are the User's.
  void disconnect() => inTx(m, () {
    _clear();
    m.db.execute('DELETE FROM meta WHERE key = ?', [_accountKey]);
  });

  void _clear() {
    final people = _linkedPeople();
    m.db.execute('DELETE FROM chat_source WHERE kind = ?', [_kind]);
    m.db.execute('DELETE FROM chat_person WHERE kind = ?', [_kind]);
    people.forEach(_refresher.refresh);
  }

  Set<int> _linkedPeople([int? sourceId]) => {
    for (final r in m.db.select(
      'SELECT DISTINCT cp.person_id FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id '
      'WHERE cp.person_id IS NOT NULL AND (?1 IS NULL OR f.source_id = ?1)',
      [sourceId],
    ))
      r['person_id'] as int,
  };

  // ------------------------------------------------------------- channels

  List<ChatSourceRow> sources() => [
    for (final r in m.db.select('SELECT * FROM chat_source WHERE kind = ? ORDER BY name COLLATE NOCASE', [_kind]))
      ChatSourceRow.fromRow(r),
  ];

  void addSource(SlackChannel c, {required String name}) => inTx(m, () {
    final a = account;
    if (a == null) return;
    m.db.execute(
      'INSERT INTO chat_source(kind, account_id, external_id, name, type, other_user_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(kind, account_id, external_id) DO UPDATE SET name = excluded.name',
      [_kind, a.teamId, c.id, name, c.type.wire, c.otherUserId, clock.nowMs()],
    );
  });

  /// Unticking a channel deletes what came from it.
  void removeSource(String channelId) => inTx(m, () {
    final rows = m.db.select('SELECT id FROM chat_source WHERE kind = ? AND external_id = ?', [_kind, channelId]);
    for (final r in rows) {
      final people = _linkedPeople(r['id'] as int);
      m.db.execute('DELETE FROM chat_source WHERE id = ?', [r['id']]);
      people.forEach(_refresher.refresh);
    }
    _pruneGroupless();
  });

  bool hasSource(int id) => m.db.select('SELECT 1 FROM chat_source WHERE id = ?', [id]).isNotEmpty;

  void markRead(int sourceId, String? readTo) => m.db.execute(
    'UPDATE chat_source SET read_to = COALESCE(?, read_to), checked_at = ? WHERE id = ?',
    [readTo, clock.nowMs(), sourceId],
  );

  /// Chat people nobody asked about and nothing refers to.
  void _pruneGroupless() => m.db.execute(
    "DELETE FROM chat_person WHERE state = 'open' AND id NOT IN (SELECT chat_person_id FROM chat_fact)",
  );

  // ------------------------------------------------------------- people

  /// What the Private gate stores for a chat user: only its keyed hash.
  static String privateKey(String teamId, String userId) => chatUserKey(_kind, teamId, userId);

  ChatPersonRow? person(String userId) {
    final rows = m.db.select(
      'SELECT * FROM chat_person WHERE kind = ? AND account_id = ? AND external_id = ?',
      [_kind, account?.teamId, userId],
    );
    return rows.isEmpty ? null : ChatPersonRow.fromRow(rows.first);
  }

  /// Adds or updates a Slack user. A phone number on their profile that
  /// Memory knows links them; otherwise the User is asked.
  ChatPersonRow savePerson(SlackUser u, {String? e164}) => inTx(m, () {
    final known = e164 == null ? const [] : m.db.select('SELECT person_id FROM person_phone WHERE e164 = ?', [e164]);
    final personId = known.isEmpty ? null : known.first['person_id'] as int;
    m.db.execute(
      'INSERT INTO chat_person(kind, account_id, external_id, display_name, person_id, state, matched_by, updated_at) '
      "VALUES (?1, ?2, ?3, ?4, ?5, CASE WHEN ?5 IS NULL THEN 'open' ELSE 'linked' END, CASE WHEN ?5 IS NULL THEN NULL ELSE 'phone' END, ?6) "
      'ON CONFLICT(kind, account_id, external_id) DO UPDATE SET display_name = excluded.display_name, updated_at = excluded.updated_at, '
      // The User's own answer always wins.
      "person_id = CASE WHEN chat_person.state = 'open' THEN excluded.person_id ELSE chat_person.person_id END, "
      "matched_by = CASE WHEN chat_person.state = 'open' THEN excluded.matched_by ELSE chat_person.matched_by END, "
      "state = CASE WHEN chat_person.state = 'open' THEN excluded.state ELSE chat_person.state END",
      [_kind, account!.teamId, u.id, u.name, personId, clock.nowMs()],
    );
    return person(u.id)!;
  });

  /// Their messages never enter Memory; anything already kept goes.
  void forgetPrivate(String userId) => inTx(m, () {
    final a = account;
    if (a == null) return;
    final rows = m.db.select(
      'SELECT id, person_id FROM chat_person WHERE kind = ? AND account_id = ? AND external_id = ?',
      [_kind, a.teamId, userId],
    );
    for (final r in rows) {
      m.db.execute('DELETE FROM chat_person WHERE id = ?', [r['id']]);
      if (r['person_id'] case final int id) _refresher.refresh(id);
    }
  });

  /// Chat people with something found in their messages, whom a name in
  /// Memory could be. Never matched without the User's yes.
  List<ChatPersonQuestion> questions() {
    final open = [
      for (final r in m.db.select(
        "SELECT * FROM chat_person cp WHERE state = 'open' AND EXISTS (SELECT 1 FROM chat_fact f WHERE f.chat_person_id = cp.id) ORDER BY display_name",
      ))
        ChatPersonRow.fromRow(r),
    ];
    if (open.isEmpty) return const [];
    final people = [
      for (final r in m.db.select(
        'SELECT id, display_name FROM person WHERE display_name IS NOT NULL AND is_sample = 0 ORDER BY last_call_at DESC',
      ))
        (id: r['id'] as int, name: r['display_name'] as String),
    ];
    return [
      for (final c in open)
        if (people.where((p) => namesCouldMatch(p.name, c.name)).toList() case final found when found.isNotEmpty)
          ChatPersonQuestion(c, found),
    ];
  }

  /// The User's answer: the same person as [personId], or (null) nobody here.
  void answerPerson(int chatPersonId, int? personId) => inTx(m, () {
    final before = m.db.select('SELECT person_id FROM chat_person WHERE id = ?', [chatPersonId]);
    if (before.isEmpty) return;
    m.db.execute(
      "UPDATE chat_person SET person_id = ?1, state = CASE WHEN ?1 IS NULL THEN 'no' ELSE 'linked' END, matched_by = 'user', updated_at = ?2 WHERE id = ?3",
      [personId, clock.nowMs(), chatPersonId],
    );
    // Compared again, now with the right Person's Promises.
    m.db.execute('DELETE FROM fact_match WHERE fact_id IN (SELECT id FROM chat_fact WHERE chat_person_id = ?)', [chatPersonId]);
    m.db.execute('UPDATE chat_fact SET linked_upto = 0 WHERE chat_person_id = ?', [chatPersonId]);
    for (final id in {before.first['person_id'] as int?, personId}.nonNulls) {
      _refresher.refresh(id);
    }
  });

  // ------------------------------------------------------------- facts

  static const _fact =
      'SELECT f.*, cp.person_id, COALESCE(p.display_name, cp.display_name) AS person_name, '
      's.name AS source_name, s.type AS source_type FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id '
      'JOIN chat_source s ON s.id = f.source_id LEFT JOIN person p ON p.id = cp.person_id';

  ChatFactRow? fact(int id) {
    final rows = m.db.select('$_fact WHERE f.id = ?', [id]);
    return rows.isEmpty ? null : ChatFactRow.fromRow(rows.first);
  }

  /// Chat Promises that are about no call Promise.
  List<ChatFactRow> openPromises() => [
    for (final r in m.db.select(
      "$_fact WHERE f.kind = 'promise' AND f.status = 'open' AND NOT EXISTS (SELECT 1 FROM fact_match fm WHERE fm.fact_id = f.id) "
      'ORDER BY f.due_at IS NULL, f.due_at, f.sent_at DESC',
    ))
      ChatFactRow.fromRow(r),
  ];

  List<ChatFactRow> forPerson(int personId) => [
    for (final r in m.db.select('$_fact WHERE cp.person_id = ? ORDER BY f.sent_at DESC LIMIT 50', [personId]))
      ChatFactRow.fromRow(r),
  ];

  /// Call Promises a chat message repeats with the same terms, or whose
  /// terms the User took from the chat: Promise id to message link.
  Map<int, ChatFactRow> confirmedByChat() => {
    for (final r in m.db.select(
      "SELECT fm.promise_id, q.* FROM fact_match fm JOIN ($_fact) q ON q.id = fm.fact_id WHERE fm.state IN ('agrees','use_chat') ORDER BY q.sent_at",
    ))
      r['promise_id'] as int: ChatFactRow.fromRow(r),
  };

  void setStatus(int factId, String status) => inTx(m, () {
    m.db.execute('UPDATE chat_fact SET status = ? WHERE id = ?', [status, factId]);
    if (fact(factId)?.personId case final id?) _refresher.refresh(id);
  });

  /// The messages something was found in since [sinceMs], to notice the ones
  /// deleted in Slack.
  List<({String messageId, String? threadId})> messagesWithFacts(int sourceId, int sinceMs) => [
    for (final r in m.db.select(
      'SELECT DISTINCT message_id, thread_id FROM chat_fact WHERE source_id = ? AND sent_at >= ?',
      [sourceId, sinceMs],
    ))
      (messageId: r['message_id'] as String, threadId: r['thread_id'] as String?),
  ];

  /// Saves what was found in one read of a channel and moves its marker, all
  /// or nothing. [rereadIds] are messages read again because they were edited
  /// or deleted: what they said before goes, except where the User decided.
  void commitRead(
    int sourceId, {
    required List<NewChatFact> facts,
    required Set<String> rereadIds,
    required String? readTo,
    required int comparedUpto,
  }) => inTx(m, () {
    if (!hasSource(sourceId)) return; // Unticked while it was read.
    final touched = <int>{};
    for (final id in rereadIds) {
      for (final r in m.db.select(
        'SELECT f.id, cp.person_id FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id LEFT JOIN fact_match fm ON fm.fact_id = f.id '
        "WHERE f.source_id = ? AND f.message_id = ? AND (fm.id IS NULL OR fm.state NOT IN ('use_call','use_chat'))",
        [sourceId, id],
      )) {
        m.db.execute('DELETE FROM chat_fact WHERE id = ?', [r['id']]);
        if (r['person_id'] case final int p) touched.add(p);
      }
    }
    for (final f in facts) {
      // Deleted or made Private while the AI read it.
      if (m.db.select('SELECT 1 FROM chat_person WHERE id = ?', [f.chatPersonId]).isEmpty) continue;
      m.db.execute(
        'INSERT OR IGNORE INTO chat_fact(source_id, chat_person_id, message_id, thread_id, sent_at, by_user, kind, owed_by, what, amount_paise, '
        'due_at, due_phrase, quote, permalink, confidence, linked_upto, extraction_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          sourceId, f.chatPersonId, f.messageId, f.threadId, f.sentAtMs, f.byUser ? 1 : 0, f.kind, f.owedBy.wire, f.what, f.amountPaise, //
          f.dueAt, f.duePhrase, f.quote, f.permalink, f.confidence, comparedUpto, f.key,
        ],
      );
      if (m.db.updatedRows == 0) continue;
      final id = m.db.lastInsertRowId;
      if (fact(id)?.personId case final p?) touched.add(p);
      if (f.promiseId case final promiseId?) _link(id, promiseId, touched);
    }
    markRead(sourceId, readTo);
    touched.forEach(_refresher.refresh);
  });

  // ------------------------------------------------------------- matching

  /// Open call Promises of the People linked to these chat people, newest
  /// first. "Possible" ones are left out: too unsure to compare.
  List<LinkablePromise> linkablePromises(Iterable<int> personIds) {
    final ids = personIds.toSet();
    if (ids.isEmpty) return const [];
    return [
      for (final r in m.db.select(
        'SELECT pr.id, pr.person_id, pr.owed_by, pr.what, pr.amount_paise, pr.due_at, c.started_at FROM promise pr JOIN call c ON c.id = pr.call_id '
        "WHERE pr.person_id IN (${ids.join(',')}) AND pr.status = 'open' AND (pr.user_confirmed = 1 OR pr.confidence >= ?) "
        'ORDER BY c.started_at DESC, pr.id LIMIT 40',
        [firmPromiseConfidence],
      ))
        LinkablePromise(
          id: r['id'] as int,
          personId: r['person_id'] as int,
          owedBy: OwedBy.fromWire(r['owed_by'] as String),
          what: r['what'] as String,
          amountPaise: r['amount_paise'] as int?,
          dueAt: r['due_at'] as int?,
          saidAtMs: r['started_at'] as int,
        ),
    ];
  }

  int get newestPromiseId => m.db.select('SELECT COALESCE(max(id), 0) AS n FROM promise').first['n'] as int;

  /// Facts of linked People not yet compared with a newer call Promise (the
  /// call's text arrived late, or the User just said who this is).
  List<ChatFactRow> factsToLink({int limit = 30}) => [
    for (final r in m.db.select(
      "$_fact WHERE f.status = 'open' AND cp.person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM fact_match fm WHERE fm.fact_id = f.id) "
      "AND EXISTS (SELECT 1 FROM promise pr JOIN call c ON c.id = pr.call_id WHERE pr.person_id = cp.person_id AND pr.status = 'open' "
      'AND pr.id > f.linked_upto AND c.started_at < f.sent_at AND (pr.user_confirmed = 1 OR pr.confidence >= ?)) ORDER BY f.sent_at DESC LIMIT ?',
      [firmPromiseConfidence, limit],
    ))
      ChatFactRow.fromRow(r),
  ];

  /// [links] is fact id to Promise id, for every fact that was compared.
  void commitLinks(Map<int, int?> links, {required int comparedUpto}) => inTx(m, () {
    final touched = <int>{};
    for (final e in links.entries) {
      m.db.execute('UPDATE chat_fact SET linked_upto = ? WHERE id = ?', [comparedUpto, e.key]);
      if (e.value case final promiseId?) _link(e.key, promiseId, touched);
    }
    touched.forEach(_refresher.refresh);
  });

  /// The AI says which Promise a fact is about. Here the code checks that it
  /// can be, then compares the terms.
  void _link(int factId, int promiseId, Set<int> touched) {
    final f = fact(factId);
    final rows = m.db.select(
      'SELECT pr.*, c.started_at FROM promise pr JOIN call c ON c.id = pr.call_id WHERE pr.id = ?',
      [promiseId],
    );
    if (f == null || rows.isEmpty) return;
    final p = rows.first;
    // Someone else's Promise, a closed one, or a message from before the call.
    if (p['person_id'] != f.personId || p['status'] != 'open' || (p['started_at'] as int) >= f.sentAt) return;
    final d = compareTerms(
      callAmountPaise: p['amount_paise'] as int?,
      callDueAt: p['due_at'] as int?,
      chatAmountPaise: f.amountPaise,
      chatDueAt: f.dueAt,
    );
    // The newest message about a Promise is the one that counts, for each
    // detail it states.
    bool covers(int? newAmount, int? newDue, int? oldAmount, int? oldDue) =>
        (oldAmount == null || newAmount != null) && (oldDue == null || newDue != null);
    var older = false;
    for (final r in m.db.select(
      'SELECT fm.id, fm.state, f.sent_at, f.amount_paise, f.due_at FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id WHERE fm.promise_id = ?',
      [promiseId],
    )) {
      final amount = r['amount_paise'] as int?, due = r['due_at'] as int?;
      if ((r['sent_at'] as int) > f.sentAt) {
        older |= covers(amount, due, f.amountPaise, f.dueAt);
      } else if (r['state'] == 'differs' && covers(f.amountPaise, f.dueAt, amount, due)) {
        m.db.execute("UPDATE fact_match SET state = 'superseded' WHERE id = ?", [r['id']]);
      }
    }
    m.db.execute(
      'INSERT OR IGNORE INTO fact_match(fact_id, promise_id, state) VALUES (?, ?, ?)',
      [factId, promiseId, older && d.any ? 'superseded' : (d.any ? 'differs' : 'agrees')],
    );
    touched.add(p['person_id'] as int);
  }

  static const _mismatch =
      'SELECT fm.id AS match_id, fm.promise_id, pr.what AS call_what, pr.amount_paise AS call_amount, pr.due_at AS call_due, '
      'pr.person_id AS promise_person, c.id AS call_id, c.started_at, t.text_original AS call_quote, t.t_start_ms AS call_quote_at, q.* '
      'FROM fact_match fm JOIN promise pr ON pr.id = fm.promise_id JOIN call c ON c.id = pr.call_id '
      'LEFT JOIN turn t ON t.call_id = pr.call_id AND t.idx = pr.turn_idx JOIN ($_fact) q ON q.id = fm.fact_id '
      "WHERE fm.state = 'differs' AND pr.status = 'open'";

  List<ChatMismatch> mismatches({int? personId}) => [
    for (final r in m.db.select(
      '$_mismatch AND (?1 IS NULL OR pr.person_id = ?1) ORDER BY q.sent_at DESC',
      [personId],
    ))
      if (_toMismatch(r) case final x when x.difference.any) x,
  ];

  static ChatMismatch _toMismatch(Row r) {
    final f = ChatFactRow.fromRow(r);
    return ChatMismatch(
      matchId: r['match_id'] as int,
      fact: f,
      promiseId: r['promise_id'] as int,
      callId: r['call_id'] as int,
      callStartedAt: r['started_at'] as int,
      what: r['call_what'] as String,
      callAmountPaise: r['call_amount'] as int?,
      callDueAt: r['call_due'] as int?,
      callQuote: r['call_quote'] as String?,
      callQuoteAtMs: r['call_quote_at'] as int?,
      difference: compareTerms(
        callAmountPaise: r['call_amount'] as int?,
        callDueAt: r['call_due'] as int?,
        chatAmountPaise: f.amountPaise,
        chatDueAt: f.dueAt,
      ),
    );
  }

  /// "Use call": the Promise stays as it was said on the call.
  void useCall(int matchId) => _decide(matchId, from: 'differs', to: 'use_call');

  /// "Use Slack": the Promise takes the terms the message states. What the
  /// call said is kept for [undo].
  void useChat(int matchId) => _decide(matchId, from: 'differs', to: 'use_chat', apply: (match, f) {
    final p = m.db.select('SELECT * FROM promise WHERE id = ?', [match['promise_id']]).first;
    m.db.execute(
      'UPDATE fact_match SET call_amount_paise = ?, call_due_at = ?, call_due_phrase = ?, call_what = ?, call_confirmed = ? WHERE id = ?',
      [p['amount_paise'], p['due_at'], p['due_phrase'], p['what'], p['user_confirmed'], matchId],
    );
    final d = compareTerms(
      callAmountPaise: p['amount_paise'] as int?,
      callDueAt: p['due_at'] as int?,
      chatAmountPaise: f.amountPaise,
      chatDueAt: f.dueAt,
    );
    // A wording that repeats the old amount ("Pay 4.5 lakh") would now be wrong.
    final what = d.amount && RegExp(r'\d').hasMatch(p['what'] as String) ? '${f.what}, ${formatRupees(f.amountPaise!)}' : p['what'];
    m.db.execute(
      'UPDATE promise SET what = ?, amount_paise = COALESCE(?, amount_paise), due_at = COALESCE(?, due_at), '
      'due_phrase = CASE WHEN ? IS NULL THEN due_phrase ELSE ? END, user_confirmed = 1 WHERE id = ?',
      [what, f.amountPaise, f.dueAt, f.dueAt, f.duePhrase, match['promise_id']],
    );
  });

  /// Undo of either choice.
  void undo(int matchId) {
    _decide(matchId, from: 'use_call', to: 'differs');
    _decide(matchId, from: 'use_chat', to: 'differs', apply: (match, _) {
      m.db.execute(
        'UPDATE promise SET what = ?, amount_paise = ?, due_at = ?, due_phrase = ?, user_confirmed = ? WHERE id = ?',
        [
          match['call_what'], match['call_amount_paise'], match['call_due_at'], match['call_due_phrase'], //
          match['call_confirmed'], match['promise_id'],
        ],
      );
    });
  }

  void _decide(int matchId, {required String from, required String to, void Function(Row match, ChatFactRow f)? apply}) => inTx(m, () {
    final rows = m.db.select('SELECT * FROM fact_match WHERE id = ? AND state = ?', [matchId, from]);
    if (rows.isEmpty) return;
    final f = fact(rows.first['fact_id'] as int);
    if (f == null) return;
    apply?.call(rows.first, f);
    m.db.execute('UPDATE fact_match SET state = ?, decided_at = ? WHERE id = ?', [to, clock.nowMs(), matchId]);
    final promiseId = rows.first['promise_id'] as int;
    syncTaskForPromise(m.db, promiseId);
    if (f.personId case final id?) _refresher.refresh(id);
  });
}
