/// Chats in Memory: the picked Slack channels, who is who, what was found in
/// Slack and WhatsApp messages, and the Promises those messages are about.
library;

import 'package:sqlite3/sqlite3.dart' show Row;

import '../dto/enums.dart';
import '../memory/ask_history.dart' show AskHistory;
import '../memory/database.dart';
import '../memory/people.dart';
import '../memory/private_gate.dart';
import '../memory/tasks.dart';
import '../memory/tx.dart';
import '../ports/ports.dart';
import 'compare.dart';
import 'settle.dart';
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
      isPlan = r['is_plan'] == 1,
      owedBy = OwedBy.fromWire(r['owed_by'] as String),
      what = r['what'] as String,
      amountPaise = r['amount_paise'] as int?,
      dueAt = r['due_at'] as int?,
      duePhrase = r['due_phrase'] as String?,
      quote = r['quote'] as String,
      summary = r['summary'] as String?,
      message = r['full_text'] as String? ?? r['quote'] as String,
      permalink = r['permalink'] as String?,
      sentAt = r['sent_at'] as int,
      byUser = r['by_user'] == 1,
      status = r['status'] as String,
      chatPersonId = r['chat_person_id'] as int,
      personName = r['person_name'] as String,
      personId = r['person_id'] as int?,
      app = ChatApp.fromWire(r['source_kind'] as String),
      sourceName = r['source_name'] as String,
      sourceType = SlackChannelType.fromWire(r['source_type'] as String);
  final int id;

  /// `promise`, or `change` (new terms for something already agreed).
  final String kind;

  /// The two do it together, so nobody owes it; [owedBy] is only who wrote it.
  final bool isPlan;
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final int? dueAt;
  final String? duePhrase;
  final String quote;

  /// One sentence from the AI about what the message says.
  final String? summary;

  /// The whole message while it is kept, then only [quote].
  final String message;
  final String? permalink;
  final int sentAt;
  final bool byUser;
  final String status;
  final int chatPersonId;

  /// The Person's name in Memory, else their name in the chat.
  final String personName;
  final int? personId;
  final ChatApp app;
  final String sourceName;
  final SlackChannelType sourceType;

  /// Its writer deleted the message, so its words are gone.
  bool get messageDeleted => quote.isEmpty;

  /// Who does what and when, enough to act on without reading the message:
  /// "Amit will send you the logo on Saturday". It is the AI's sentence with
  /// the name put in here, because the AI never sees the name; without one it
  /// is made from [what]. [plan]: the Promise this message is about is a Plan.
  String statement({bool plan = false}) {
    final who = personName, both = isPlan || plan;
    if (summary != null && !messageDeleted) {
      final s = summary!.replaceFirst(RegExp(r'[.\s]+$'), '');
      if (both) {
        final m = RegExp(r'^(?:(?:You|They) will(?: both)?|You both(?: will)?) ').firstMatch(s);
        if (m != null) return 'You and $who will ${s.substring(m.end)}';
      }
      final they = RegExp(r"^They (\S+)").firstMatch(s);
      if (they != null) {
        final verb = they[1]!;
        final one = _one[verb] ?? (_plain.contains(verb) ? '${verb}s' : verb);
        return '$who $one${s.substring(they.end)}';
      }
      // "You will send them the photos": the one right after the verb is the Person.
      return s.replaceFirstMapped(RegExp(r'^(You (?:will |need to |have to )?\w+) them (?=\S)'), (m) => '${m[1]} $who ');
    }
    if (kind != 'promise') return what;
    final act = what.length > 1 && what[1] == what[1].toLowerCase() ? what[0].toLowerCase() + what.substring(1) : what;
    if (both) return 'You and $who will $act';
    return switch ((owedBy == OwedBy.user, byUser)) {
      (true, true) => 'You will $act',
      (true, false) => '$who asks you to $act',
      (false, false) => '$who will $act',
      (false, true) => 'You say $who will $act',
    };
  }

  static const _one = {'are': 'is', 'have': 'has', 'were': 'was', 'do': 'does', "don't": "doesn't", "aren't": "isn't", "haven't": "hasn't", 'promise': 'promises'};
  static const _plain = {'ask', 'say', 'want', 'need', 'owe', 'plan', 'expect', 'offer', 'suggest', 'propose', 'think', 'hope', 'tell', 'remind', 'request'};
}

/// Where a chat message came from.
enum ChatApp {
  slack('Slack'),
  whatsapp('WhatsApp');

  const ChatApp(this.label);
  final String label;
  static ChatApp fromWire(String s) => values.byName(s);
}

/// An open Promise a message moved by itself, with its terms now.
typedef MovedPromise = ({ChatFactRow fact, DealRef deal, String what, int? amountPaise, int? dueAt});

/// New terms (GLOSSARY): a message that wants another amount, or an earlier
/// date for something the User owes. It waits for the User.
class NewTerms {
  const NewTerms({
    required this.fact,
    required this.deal,
    required this.what,
    required this.amountPaise,
    required this.dueAt,
    required this.saidAt,
    required this.callId,
    required this.quote,
    required this.quoteAtMs,
    required this.difference,
    required this.amountMovedAt,
    required this.dueMovedAt,
  });

  /// The message, with the terms it states.
  final ChatFactRow fact;
  int get factId => fact.id;

  /// The Promise it is about, and its terms now.
  final DealRef deal;
  final String what;
  final int? amountPaise;
  final int? dueAt;

  /// When the Promise was made: the call's start, or the message's time.
  final int saidAt;

  /// Null for a Promise made in a chat.
  final int? callId;

  /// The words that made it, as said; null when they are gone.
  final String? quote;
  final int? quoteAtMs;

  /// The details that wait.
  final FactDifference difference;

  /// When a message last changed the amount of the Promise; null while it is
  /// as first said.
  final int? amountMovedAt;

  /// When a message last changed the due date of the Promise; null while it
  /// is as first said.
  final int? dueMovedAt;
}

/// What a version did to the Promise.
enum VersionEffect {
  /// The Promise was made here.
  first,

  /// Its terms changed here.
  changed,

  /// The same terms again.
  same,

  /// New terms, not used.
  offered,
}

/// One version of a Promise: what a call or a message said about it, when.
class PromiseVersion {
  const PromiseVersion({
    required this.effect,
    required this.atMs,
    required this.amountPaise,
    required this.dueAt,
    required this.quote,
    this.app,
    this.byUser = false,
    this.callId,
    this.quoteAtMs,
    this.factId,
    this.permalink,
    this.waits = false,
  });
  final VersionEffect effect;
  final int atMs;

  /// The terms it states itself; null where it says nothing.
  final int? amountPaise;
  final int? dueAt;

  /// The exact words. Null when a call's words are gone, and when the writer
  /// deleted the message ([messageDeleted]).
  final String? quote;

  /// Null for a call.
  final ChatApp? app;
  final bool byUser;
  final int? callId;
  final int? quoteAtMs;
  final int? factId;
  final String? permalink;

  /// Offered, and the User has not settled it.
  final bool waits;
  bool get messageDeleted => app != null && quote == null;
}

/// Where a Promise's terms come from now.
class PromiseOrigin {
  const PromiseOrigin({required this.app, required this.atMs, required this.changed, required this.versions, this.factId});

  /// Null for a call.
  final ChatApp? app;
  final int atMs;

  /// Its terms are not the first ones any more.
  final bool changed;
  final int versions;

  /// The message they come from; null for a call.
  final int? factId;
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
    this.about,
    this.aboutKey,
    this.isPlan = false,
    this.summary,
  });
  final bool isPlan;
  final String? summary;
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

  /// The Promise it is about, as the AI read it.
  final DealRef? about;

  /// Or the [key] of an earlier message in the same read that made it.
  final String? aboutKey;
}

/// An open Promise a message, or a later call, may be about.
class LinkablePromise {
  const LinkablePromise({
    required this.deal,
    required this.owedBy,
    required this.what,
    required this.saidAtMs,
    this.personId,
    this.chatPersonId,
    this.amountPaise,
    this.dueAt,
    this.isPlan = false,
  });
  final DealRef deal;

  /// Something the two do together: see [ChatFactRow.isPlan].
  final bool isPlan;

  /// Of a call Promise, and of a chat Promise whose writer is linked.
  final int? personId;

  /// Of a chat Promise.
  final int? chatPersonId;
  final OwedBy owedBy;
  final String what;
  final int saidAtMs;
  final int? amountPaise;
  final int? dueAt;

  bool isWith({required int? chatPerson, required int? person}) =>
      (chatPersonId != null && chatPersonId == chatPerson) || (personId != null && personId == person);
}

/// A Promise from a call made after messages about what may be the same
/// thing, and the earlier Promises it may repeat.
typedef LaterCallPromise = ({LinkablePromise promise, List<LinkablePromise> earlier});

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

  /// "Disconnect and delete": every chat row goes. New terms the User
  /// accepted on a call Promise stay, they are the User's.
  void disconnect() => inTx(m, () {
    _clear();
    m.db.execute('DELETE FROM meta WHERE key = ?', [_accountKey]);
  });

  void _clear() => clearChats(ChatApp.slack);

  /// Everything from one app goes. What the User settled on a Promise stays;
  /// what a message changed by itself goes back.
  void clearChats(ChatApp app) => inTx(m, () {
    AskHistory(m).forgetChats();
    final people = _linkedPeople();
    _removing('f.source_id IN (SELECT id FROM chat_source WHERE kind = ?)', [app.name], () {
      m.db.execute('DELETE FROM chat_source WHERE kind = ?', [app.name]);
      m.db.execute('DELETE FROM chat_person WHERE kind = ?', [app.name]);
    });
    people.addAll(_clearChatOverview(app));
    people.forEach(_refresher.refresh);
  });

  /// Deletes unedited Overview lines from [app] and clears message source
  /// fields on edited ones, invalidating `person_overview` so the rest rebuilds.
  Set<int> _clearChatOverview(ChatApp app, {Iterable<int>? personIds}) {
    final ids = personIds?.toSet();
    if (ids != null && ids.isEmpty) return const {};
    final where = ids == null ? 'chat_kind = ?' : 'chat_kind = ? AND person_id IN (${ids.join(',')})';
    final affected = {
      for (final r in m.db.select('SELECT DISTINCT person_id FROM overview_line WHERE $where', [app.name]))
        r['person_id'] as int,
    };
    if (affected.isEmpty) return const {};
    m.db.execute(
      'DELETE FROM person_overview WHERE person_id IN (SELECT person_id FROM overview_line WHERE $where AND by_user = 0)',
      [app.name],
    );
    m.db.execute('DELETE FROM overview_line WHERE $where AND by_user = 0', [app.name]);
    m.db.execute(
      'UPDATE overview_line SET chat_kind = NULL, message_id = NULL, source_at = NULL, source_quote = NULL WHERE $where AND by_user = 1',
      [app.name],
    );
    return affected;
  }

  /// Runs [delete], which takes away the facts that match [where] (on
  /// `chat_fact f`), and settles the Promises they were about.
  void _removing(String where, List<Object?> args, void Function() delete) {
    final deals = dealsOf(m, where, args);
    final chosen = dealsOf(m, "($where) AND EXISTS (SELECT 1 FROM fact_match k WHERE k.fact_id = f.id AND k.state = 'use_chat' AND k.decided_at IS NOT NULL)", args);
    delete();
    for (final d in deals) {
      if (chosen.contains(d)) m.db.execute('DELETE FROM promise_start WHERE promise_id = ?', [d.promiseId]);
      settleDeal(m, d);
    }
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
    final rows = m.db.select('SELECT id, other_user_id FROM chat_source WHERE kind = ? AND external_id = ?', [_kind, channelId]);
    if (rows.isNotEmpty) AskHistory(m).forgetChats();
    for (final r in rows) {
      final people = _linkedPeople(r['id'] as int);
      if (r['other_user_id'] case final String other) {
        for (final cp in m.db.select(
          'SELECT person_id FROM chat_person WHERE kind = ? AND account_id = ? AND external_id = ? AND person_id IS NOT NULL',
          [_kind, account?.teamId, other],
        )) {
          people.add(cp['person_id'] as int);
        }
      }
      _removing('f.source_id = ?', [r['id']], () => m.db.execute('DELETE FROM chat_source WHERE id = ?', [r['id']]));
      _clearChatOverview(ChatApp.slack, personIds: people);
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
    "DELETE FROM chat_person WHERE kind = ? AND state = 'open' AND id NOT IN (SELECT chat_person_id FROM chat_fact)",
    [_kind],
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
      _removing('f.chat_person_id = ?', [r['id']], () => m.db.execute('DELETE FROM chat_person WHERE id = ?', [r['id']]));
      if (r['person_id'] case final int id) {
        _clearChatOverview(ChatApp.slack, personIds: [id]);
        _refresher.refresh(id);
      }
    }
  });

  /// Chat people with something found in their messages, whom a name in
  /// Memory could be. Never matched without the User's yes.
  List<ChatPersonQuestion> questions() {
    final open = [
      for (final r in m.db.select(
        "SELECT * FROM chat_person cp WHERE kind = ? AND state = 'open' AND EXISTS (SELECT 1 FROM chat_fact f WHERE f.chat_person_id = cp.id) ORDER BY display_name",
        [_kind],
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
    _removing('f.chat_person_id = ?', [chatPersonId], () {
      m.db.execute('DELETE FROM fact_match WHERE fact_id IN (SELECT id FROM chat_fact WHERE chat_person_id = ?)', [chatPersonId]);
    });
    m.db.execute('UPDATE chat_fact SET linked_upto = 0 WHERE chat_person_id = ?', [chatPersonId]);
    for (final id in {before.first['person_id'] as int?, personId}.nonNulls) {
      _refresher.refresh(id);
    }
  });

  // ------------------------------------------------------------- facts

  static const _fact =
      'SELECT f.*, EXISTS (SELECT 1 FROM chat_plan pl WHERE pl.fact_id = f.id) AS is_plan, '
      '(SELECT cm.text FROM chat_message cm WHERE cm.source_id = f.source_id AND cm.external_id = f.message_id) AS full_text, cp.person_id, COALESCE(p.display_name, cp.display_name) AS person_name, '
      's.kind AS source_kind, s.name AS source_name, s.type AS source_type FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id '
      'JOIN chat_source s ON s.id = f.source_id LEFT JOIN person p ON p.id = cp.person_id';

  ChatFactRow? fact(int id) {
    final rows = m.db.select('$_fact WHERE f.id = ?', [id]);
    return rows.isEmpty ? null : ChatFactRow.fromRow(rows.first);
  }

  static const _ownDeal =
      'NOT EXISTS (SELECT 1 FROM fact_match fm WHERE fm.fact_id = f.id) AND NOT EXISTS (SELECT 1 FROM chat_follow cf WHERE cf.fact_id = f.id)';

  static const _notPlan = 'NOT EXISTS (SELECT 1 FROM chat_plan pl WHERE pl.fact_id = f.id)';

  /// Plans that are still to come, soonest first.
  List<ChatFactRow> openPlans({int? personId}) => [
    for (final r in m.db.select(
      "$_fact WHERE f.kind = 'promise' AND f.status = 'open' AND $_ownDeal AND NOT $_notPlan AND f.due_at >= ?2 "
      'AND (?1 IS NULL OR cp.person_id = ?1) ORDER BY f.due_at, f.sent_at DESC',
      [personId, clock.nowMs()],
    ))
      ChatFactRow.fromRow(r),
  ];

  /// Promises made in a chat, with their terms now. A message about an
  /// earlier Promise is not one of its own.
  List<ChatFactRow> openPromises({int? personId}) => [
    for (final r in m.db.select(
      "$_fact WHERE f.kind = 'promise' AND f.status = 'open' AND $_ownDeal AND $_notPlan AND (?1 IS NULL OR cp.person_id = ?1) "
      'ORDER BY f.due_at IS NULL, f.due_at, f.sent_at DESC',
      [personId],
    ))
      ChatFactRow.fromRow(r),
  ];

  /// What was found in one Person's messages, newest first. A message about
  /// an earlier one is in that one's history.
  List<ChatFactRow> forPerson(int personId) => [
    for (final r in m.db.select('$_fact WHERE cp.person_id = ? AND NOT EXISTS (SELECT 1 FROM chat_follow cf WHERE cf.fact_id = f.id) ORDER BY f.sent_at DESC LIMIT 50', [personId]))
      ChatFactRow.fromRow(r),
  ];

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
      _forgetFacts(sourceId, id, touched);
    }
    _keepLooseTerms(sourceId);
    for (final f in facts) {
      // Deleted or made Private while the AI read it.
      if (m.db.select('SELECT 1 FROM chat_person WHERE id = ?', [f.chatPersonId]).isEmpty) continue;
      m.db.execute(
        'INSERT OR IGNORE INTO chat_fact(source_id, chat_person_id, message_id, thread_id, sent_at, by_user, kind, owed_by, what, amount_paise, '
        'due_at, due_phrase, quote, permalink, confidence, linked_upto, extraction_key, summary) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          sourceId, f.chatPersonId, f.messageId, f.threadId, f.sentAtMs, f.byUser ? 1 : 0, f.kind, f.owedBy.wire, f.what, f.amountPaise, //
          f.dueAt, f.duePhrase, f.quote, f.permalink, f.confidence, comparedUpto, f.key, f.summary,
        ],
      );
      if (m.db.updatedRows == 0) continue;
      final id = m.db.lastInsertRowId;
      if (f.isPlan) m.db.execute('INSERT INTO chat_plan(fact_id) VALUES (?)', [id]);
      if (fact(id)?.personId case final p?) touched.add(p);
      final about = f.about ?? (f.aboutKey == null ? null : _dealOfKey(f.aboutKey!)) ?? (f.isPlan ? _samePlan(id) : null);
      if (about != null) _link(id, about, touched);
      _keepLooseTerms(sourceId);
    }
    markRead(sourceId, readTo);
    touched.forEach(_refresher.refresh);
  });

  /// Terms for something CallSathi never heard about ("the fee we settled on
  /// was 4 lakhs") are a Promise of their own, or no list would show them. A
  /// call that turns up later can still take them in.
  void _keepLooseTerms(int sourceId) => m.db.execute(
    "UPDATE chat_fact AS f SET kind = 'promise' WHERE f.source_id = ? AND f.kind = 'change' AND f.status = 'open' AND $_ownDeal",
    [sourceId],
  );

  /// The Plan with the same person at the same time as the Plan [factId]:
  /// nobody has two, so it was only said again.
  DealRef? _samePlan(int factId) {
    final f = fact(factId)!;
    String words(String? s) => normaliseName(s ?? '');
    for (final p in openPlans()) {
      if (p.id != factId && p.chatPersonId == f.chatPersonId && p.sentAt <= f.sentAt && p.dueAt == f.dueAt && words(p.duePhrase) == words(f.duePhrase)) {
        return DealRef.chat(p.id);
      }
    }
    return null;
  }

  /// The Promise an earlier message in the same read made or was about.
  DealRef? _dealOfKey(String key) {
    final rows = m.db.select(
      'SELECT f.id, fm.promise_id, cf.root_id FROM chat_fact f LEFT JOIN fact_match fm ON fm.fact_id = f.id '
      'LEFT JOIN chat_follow cf ON cf.fact_id = f.id WHERE f.extraction_key = ?',
      [key],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    if (r['promise_id'] case final int id) return DealRef.call(id);
    return DealRef.chat(r['root_id'] as int? ?? r['id'] as int);
  }

  /// The writer deleted this message: its words go, its Promise stays and
  /// says so.
  void eraseWords(int sourceId, String messageId) =>
      m.db.execute("UPDATE chat_fact SET quote = '' WHERE source_id = ? AND message_id = ?", [sourceId, messageId]);

  /// What this message said is taken back, except where the User decided.
  void forgetMessage(int sourceId, String messageId) => inTx(m, () {
    final touched = <int>{};
    _forgetFacts(sourceId, messageId, touched);
    touched.forEach(_refresher.refresh);
  });

  void _forgetFacts(int sourceId, String messageId, Set<int> touched) {
    for (final r in m.db.select(
      'SELECT f.id, f.sent_at, cp.person_id, s.kind FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id '
      'JOIN chat_source s ON s.id = f.source_id LEFT JOIN fact_match fm ON fm.fact_id = f.id '
      'LEFT JOIN chat_follow cf ON cf.fact_id = f.id '
      'WHERE f.source_id = ? AND f.message_id = ? AND fm.decided_at IS NULL AND cf.decided_at IS NULL',
      [sourceId, messageId],
    )) {
      _removing('f.id = ?', [r['id']], () => m.db.execute('DELETE FROM chat_fact WHERE id = ?', [r['id']]));
      if (r['person_id'] case final int p) {
        if (r['kind'] == _kind) {
          final at = r['sent_at'] as int;
          m.db.execute(
            'DELETE FROM person_overview WHERE person_id = ? AND EXISTS (SELECT 1 FROM overview_line WHERE person_id = ? AND chat_kind = ? AND source_at = ? AND by_user = 0)',
            [p, p, _kind, at],
          );
          m.db.execute(
            'DELETE FROM overview_line WHERE person_id = ? AND chat_kind = ? AND source_at = ? AND by_user = 0',
            [p, _kind, at],
          );
          m.db.execute(
            'UPDATE overview_line SET chat_kind = NULL, message_id = NULL, source_at = NULL, source_quote = NULL '
            'WHERE person_id = ? AND chat_kind = ? AND source_at = ? AND by_user = 1',
            [p, _kind, at],
          );
        }
        touched.add(p);
      }
    }
  }

  // ------------------------------------------------------------- matching

  static const _callPromise =
      'SELECT pr.id, pr.person_id, pr.owed_by, pr.what, pr.amount_paise, pr.due_at, c.started_at FROM promise pr JOIN call c ON c.id = pr.call_id';

  static LinkablePromise _fromCall(Row r) => LinkablePromise(
    deal: DealRef.call(r['id'] as int),
    personId: r['person_id'] as int,
    owedBy: OwedBy.fromWire(r['owed_by'] as String),
    what: r['what'] as String,
    amountPaise: r['amount_paise'] as int?,
    dueAt: r['due_at'] as int?,
    saidAtMs: r['started_at'] as int,
  );

  static LinkablePromise _fromChat(ChatFactRow f) => LinkablePromise(
    deal: DealRef.chat(f.id),
    personId: f.personId,
    chatPersonId: f.chatPersonId,
    owedBy: f.owedBy,
    what: f.what,
    amountPaise: f.amountPaise,
    dueAt: f.dueAt,
    saidAtMs: f.sentAt,
    isPlan: f.isPlan,
  );

  /// Open Promises, from calls and chats, and Plans still to come, with these chat people. Newest
  /// first. "Possible" ones are left out: too unsure to compare.
  List<LinkablePromise> linkablePromises({Iterable<int> personIds = const [], Iterable<int> chatPersonIds = const []}) {
    final ids = personIds.toSet().join(','), chats = chatPersonIds.toSet().join(',');
    return [
      if (ids.isNotEmpty)
        for (final r in m.db.select(
          "$_callPromise WHERE pr.person_id IN ($ids) AND pr.status = 'open' AND (pr.user_confirmed = 1 OR pr.confidence >= ?) "
          'ORDER BY c.started_at DESC, pr.id LIMIT 40',
          [firmPromiseConfidence],
        ))
          _fromCall(r),
      if (ids.isNotEmpty || chats.isNotEmpty)
        for (final r in m.db.select(
          "$_fact WHERE f.kind = 'promise' AND f.status = 'open' AND $_ownDeal AND ($_notPlan OR f.due_at >= ${clock.nowMs()}) "
          'AND (cp.person_id IN (${ids.isEmpty ? 'NULL' : ids}) OR cp.id IN (${chats.isEmpty ? 'NULL' : chats})) ORDER BY f.sent_at DESC LIMIT 20',
        ))
          _fromChat(ChatFactRow.fromRow(r)),
    ];
  }

  int get newestPromiseId => m.db.select('SELECT COALESCE(max(id), 0) AS n FROM promise').first['n'] as int;

  /// Facts of linked People not yet compared with a newer call Promise (the
  /// call's text arrived late, or the User just said who this is).
  List<ChatFactRow> factsToLink({int limit = 30}) => [
    for (final r in m.db.select(
      "$_fact WHERE f.status = 'open' AND cp.person_id IS NOT NULL AND $_ownDeal AND $_notPlan "
      "AND EXISTS (SELECT 1 FROM promise pr JOIN call c ON c.id = pr.call_id WHERE pr.person_id = cp.person_id AND pr.status = 'open' "
      'AND pr.id > f.linked_upto AND c.started_at < f.sent_at AND (pr.user_confirmed = 1 OR pr.confidence >= ?)) ORDER BY f.sent_at DESC LIMIT ?',
      [firmPromiseConfidence, limit],
    ))
      ChatFactRow.fromRow(r),
  ];

  /// [links] is fact id to its Promise, for every fact that was compared.
  void commitLinks(Map<int, DealRef?> links, {required int comparedUpto}) => inTx(m, () {
    final touched = <int>{};
    for (final e in links.entries) {
      m.db.execute('UPDATE chat_fact SET linked_upto = ? WHERE id = ?', [comparedUpto, e.key]);
      if (e.value case final deal?) _link(e.key, deal, touched);
    }
    touched.forEach(_refresher.refresh);
  });

  /// Promises from calls that came after messages: each may say again, or
  /// change, a Promise made in a chat or one a message is about.
  List<LaterCallPromise> laterCallPromises({int limit = 20}) {
    final out = <LaterCallPromise>[];
    for (final r in m.db.select(
      "$_callPromise WHERE pr.status = 'open' AND (pr.user_confirmed = 1 OR pr.confidence >= ?) "
      'AND NOT EXISTS (SELECT 1 FROM promise_follow pf WHERE pf.promise_id = pr.id) '
      'AND EXISTS (SELECT 1 FROM chat_fact f JOIN chat_person cp ON cp.id = f.chat_person_id WHERE cp.person_id = pr.person_id AND f.sent_at < c.started_at) '
      'ORDER BY c.started_at, pr.id LIMIT ?',
      [firmPromiseConfidence, limit],
    )) {
      final p = _fromCall(r);
      final earlier = [
        for (final e in linkablePromises(personIds: [p.personId!]))
          if (!e.isPlan && e.owedBy == p.owedBy && e.saidAtMs < p.saidAtMs && (e.deal.rootId != null || _hasMessages(e.deal.promiseId!, p.saidAtMs))) e,
      ];
      out.add((promise: p, earlier: earlier));
    }
    return out;
  }

  bool _hasMessages(int promiseId, int beforeMs) => m.db.select(
    'SELECT 1 FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id WHERE fm.promise_id = ? AND f.sent_at < ?',
    [promiseId, beforeMs],
  ).isNotEmpty;

  /// [again] is a later call's Promise id to the earlier one it says again,
  /// or null. The later one stands, with the earlier one in its history.
  void commitLaterCalls(Map<int, DealRef?> again) => inTx(m, () {
    final touched = <int>{};
    for (final e in again.entries) {
      final now = m.db.select('$_callPromise WHERE pr.id = ?', [e.key]);
      if (now.isEmpty) continue;
      final p = _fromCall(now.first);
      int? old;
      if (e.value?.promiseId case final id?) {
        final rows = m.db.select("$_callPromise WHERE pr.id = ? AND pr.status = 'open'", [id]);
        if (rows.isNotEmpty) {
          final o = _fromCall(rows.first);
          if (o.personId == p.personId && o.owedBy == p.owedBy && o.saidAtMs < p.saidAtMs) old = id;
        }
      }
      m.db.execute('INSERT OR IGNORE INTO promise_follow(promise_id, old_promise_id) VALUES (?, ?)', [e.key, old]);
      if (m.db.updatedRows > 0 && old != null) {
        m.db.execute("UPDATE promise SET status = 'cancelled' WHERE id = ?", [old]);
        syncTaskForPromise(m.db, old);
      }
      if (e.value?.rootId case final root?) _link(root, DealRef.call(e.key), touched);
      settleDeal(m, DealRef.call(e.key));
      touched.add(p.personId!);
    }
    touched.forEach(_refresher.refresh);
  });

  /// The AI says which Promise a message is about. Here the code checks that
  /// it can be, then settles the terms.
  void _link(int factId, DealRef about, Set<int> touched) {
    final f = fact(factId);
    if (f == null) return;
    var plan = f.isPlan;
    var deal = about;
    if (deal.rootId case final rootId?) {
      final root = fact(rootId);
      if (root == null || root.chatPersonId != f.chatPersonId || root.kind != 'promise' || root.status != 'open') return;
      // That message may be about another Promise by now.
      final rows = m.db.select('SELECT extraction_key FROM chat_fact WHERE id = ?', [rootId]);
      deal = _dealOfKey(rows.first['extraction_key'] as String)!;
    }
    if (deal.rootId case final rootId?) {
      final root = fact(rootId)!;
      if (root.isPlan && !plan) {
        // "I will come at 8" is about the Plan, whoever the AI says owes it.
        m.db.execute('INSERT INTO chat_plan(fact_id) VALUES (?)', [factId]);
        plan = true;
      }
      if (rootId == factId || root.isPlan != plan || (!plan && root.owedBy != f.owedBy) || root.sentAt > f.sentAt || (root.sentAt == f.sentAt && rootId > factId)) return;
      if (m.db.select('SELECT 1 FROM chat_follow WHERE root_id = ?', [factId]).isNotEmpty) return;
      m.db.execute("INSERT OR IGNORE INTO chat_follow(fact_id, root_id, state) VALUES (?, ?, 'agrees')", [factId, rootId]);
    } else {
      if (plan) return;
      final rows = m.db.select('$_callPromise WHERE pr.id = ? AND pr.status = ?', [deal.promiseId, 'open']);
      if (rows.isEmpty) return;
      final p = _fromCall(rows.first);
      if (p.personId != f.personId || p.owedBy != f.owedBy) return;
      final before = p.saidAtMs >= f.sentAt;
      // A message from before the call only counts when it made the Promise.
      if (before && f.kind != 'promise') return;
      if (!before) {
        // It was a Promise of its own until now: back to its own words.
        for (final s in m.db.select('SELECT * FROM promise_start WHERE fact_id = ?', [factId])) {
          m.db.execute(
            'UPDATE chat_fact SET what = ?, amount_paise = ?, due_at = ?, due_phrase = ? WHERE id = ?',
            [s['what'], s['amount_paise'], s['due_at'], s['due_phrase'], factId],
          );
          m.db.execute('DELETE FROM promise_start WHERE id = ?', [s['id']]);
        }
      }
      m.db.execute(
        'INSERT OR IGNORE INTO fact_match(fact_id, promise_id, state) VALUES (?, ?, ?)',
        [factId, deal.promiseId, before ? 'superseded' : 'agrees'],
      );
      // The messages about it that came after the call are about the call's
      // Promise now.
      final later = m.db.select(
        'SELECT cf.fact_id FROM chat_follow cf JOIN chat_fact f ON f.id = cf.fact_id WHERE cf.root_id = ? AND f.sent_at > ?',
        [factId, p.saidAtMs],
      );
      for (final r in later) {
        m.db.execute('DELETE FROM chat_follow WHERE fact_id = ?', [r['fact_id']]);
        m.db.execute("INSERT OR IGNORE INTO fact_match(fact_id, promise_id, state) VALUES (?, ?, 'agrees')", [r['fact_id'], deal.promiseId]);
      }
      if (before && later.isNotEmpty) settleDeal(m, DealRef.chat(factId));
    }
    settleDeal(m, deal);
    if (f.personId case final id?) touched.add(id);
  }

  /// Messages from the other side that moved a Promise by themselves, and the
  /// ones with New terms. A check compares them before and after to know what
  /// to tell the User.
  ({Set<int> changed, Set<int> newTerms}) news() => (
    // Worked out again: a message can move the date and name a price that
    // still waits, and its saved state has only one of the two.
    changed: {
      for (final deal in dealsOf(
        m,
        "f.by_user = 0 AND (EXISTS (SELECT 1 FROM fact_match x WHERE x.fact_id = f.id AND x.decided_at IS NULL AND x.state <> 'agrees') "
        "OR EXISTS (SELECT 1 FROM chat_follow x WHERE x.fact_id = f.id AND x.decided_at IS NULL AND x.state <> 'agrees'))",
        const [],
      ))
        for (final s in stepsOf(m, deal))
          if ((s.amountApplied || s.dueApplied) && !_settledOrMine(s.factId)) s.factId,
    },
    newTerms: {for (final t in newTerms()) if (!t.fact.byUser) t.factId},
  );

  /// Settled by the User, or their own message: no news to them.
  bool _settledOrMine(int factId) => m.db.select(
    'SELECT 1 FROM chat_fact f WHERE f.id = ?1 AND (f.by_user = 1 '
    'OR EXISTS (SELECT 1 FROM fact_match x WHERE x.fact_id = ?1 AND x.decided_at IS NOT NULL) '
    'OR EXISTS (SELECT 1 FROM chat_follow x WHERE x.fact_id = ?1 AND x.decided_at IS NOT NULL))',
    [factId],
  ).isNotEmpty;

  /// Open Promises the other side moved in a chat since [sinceMs], newest
  /// first, with the message that did it.
  List<MovedPromise> movedSince(int sinceMs) {
    final out = <DealRef, MovedPromise>{};
    final facts = [for (final id in news().changed) ?fact(id)]..sort((a, b) => b.sentAt.compareTo(a.sentAt));
    for (final f in facts) {
      if (f.sentAt < sinceMs) continue;
      final deal = dealsOf(m, 'f.id = ?', [f.id]).firstOrNull;
      if (deal == null || out.containsKey(deal)) continue;
      final r = m.db.select(
        deal.promiseId != null
            ? "SELECT what, amount_paise, due_at FROM promise WHERE id = ? AND status = 'open'"
            : "SELECT what, amount_paise, due_at FROM chat_fact WHERE id = ? AND status = 'open'",
        [deal.promiseId ?? deal.rootId],
      ).firstOrNull;
      if (r == null) continue;
      out[deal] = (fact: f, deal: deal, what: r['what'] as String, amountPaise: r['amount_paise'] as int?, dueAt: r['due_at'] as int?);
    }
    return out.values.toList();
  }

  /// The terms that wait for the User, newest first.
  List<NewTerms> newTerms({int? personId}) {
    final deals = {
      for (final r in m.db.select(
        "SELECT fm.promise_id, NULL AS root_id FROM fact_match fm JOIN promise pr ON pr.id = fm.promise_id WHERE fm.state = 'differs' AND pr.status = 'open' "
        "UNION SELECT NULL, cf.root_id FROM chat_follow cf JOIN chat_fact f ON f.id = cf.root_id WHERE cf.state = 'differs' AND f.status = 'open'",
      ))
        r['promise_id'] == null ? DealRef.chat(r['root_id'] as int) : DealRef.call(r['promise_id'] as int),
    };
    final out = <NewTerms>[];
    for (final deal in deals) {
      final steps = stepsOf(m, deal);
      final amountMovedAt = steps.where((o) => o.amountApplied).lastOrNull?.sentAtMs;
      final dueMovedAt = steps.where((o) => o.dueApplied).lastOrNull?.sentAtMs;
      for (final s in steps) {
        if (!s.waits) continue;
        final f = fact(s.factId)!;
        if (personId != null && f.personId != personId) continue;
        final root = deal.rootId == null ? null : fact(deal.rootId!);
        final c = root != null
            ? null
            : m.db.select(
                'SELECT pr.*, c.started_at, t.text_original, t.t_start_ms FROM promise pr JOIN call c ON c.id = pr.call_id '
                'LEFT JOIN turn t ON t.call_id = pr.call_id AND t.idx = pr.turn_idx WHERE pr.id = ?',
                [deal.promiseId],
              ).first;
        out.add(
          NewTerms(
            fact: f,
            deal: deal,
            what: root?.what ?? c!['what'] as String,
            amountPaise: root != null ? root.amountPaise : c!['amount_paise'] as int?,
            dueAt: root != null ? root.dueAt : c!['due_at'] as int?,
            saidAt: root?.sentAt ?? c!['started_at'] as int,
            callId: c?['call_id'] as int?,
            quote: root != null ? (root.messageDeleted ? null : root.quote) : c!['text_original'] as String?,
            quoteAtMs: c?['t_start_ms'] as int?,
            difference: FactDifference(amount: s.amountWaits, due: s.dueWaits),
            amountMovedAt: amountMovedAt,
            dueMovedAt: dueMovedAt,
          ),
        );
      }
    }
    return out..sort((a, b) => b.fact.sentAt.compareTo(a.fact.sentAt));
  }

  // ------------------------------------------------------------- history

  /// Every version of a Promise, oldest first.
  List<PromiseVersion> history(DealRef deal) => readSnapshot(m, () => _history(deal, {}));

  List<PromiseVersion> _history(DealRef deal, Set<DealRef> seen) {
    if (!seen.add(deal)) return const [];
    final out = <PromiseVersion>[];
    final start = m.db.select('SELECT * FROM promise_start WHERE promise_id IS ? AND fact_id IS ?', [deal.promiseId, deal.rootId]);
    if (deal.rootId case final id?) {
      final f = fact(id);
      if (f == null) return const [];
      final t = start.isEmpty ? null : start.first;
      out.add(_version(f, VersionEffect.first, amount: t == null ? f.amountPaise : t['amount_paise'] as int?, due: t == null ? f.dueAt : t['due_at'] as int?));
    } else {
      final id = deal.promiseId!;
      final rows = m.db.select(
        'SELECT pr.*, c.started_at, t.text_original, t.t_start_ms FROM promise pr JOIN call c ON c.id = pr.call_id '
        'LEFT JOIN turn t ON t.call_id = pr.call_id AND t.idx = pr.turn_idx WHERE pr.id = ?',
        [id],
      );
      if (rows.isEmpty) return const [];
      final r = rows.first, t = start.isEmpty ? r : start.first;
      for (final o in m.db.select('SELECT old_promise_id FROM promise_follow WHERE promise_id = ? AND old_promise_id IS NOT NULL', [id])) {
        out.addAll(_history(DealRef.call(o['old_promise_id'] as int), seen));
      }
      for (final o in m.db.select(
        'SELECT f.id FROM fact_match fm JOIN chat_fact f ON f.id = fm.fact_id WHERE fm.promise_id = ? AND f.sent_at <= ? ORDER BY f.sent_at',
        [id, r['started_at']],
      )) {
        out.addAll(_history(DealRef.chat(o['id'] as int), seen));
      }
      final amount = t['amount_paise'] as int?, due = t['due_at'] as int?;
      final (wasAmount, wasDue) = _termsAfter(out);
      final same = !compareTerms(callAmountPaise: wasAmount, callDueAt: wasDue, chatAmountPaise: amount, chatDueAt: due).any;
      out.add(
        PromiseVersion(
          effect: out.isEmpty ? VersionEffect.first : (same ? VersionEffect.same : VersionEffect.changed),
          atMs: r['started_at'] as int,
          amountPaise: amount,
          dueAt: due,
          quote: r['text_original'] as String?,
          callId: r['call_id'] as int,
          quoteAtMs: r['t_start_ms'] as int?,
        ),
      );
    }
    for (final s in stepsOf(m, deal)) {
      final f = fact(s.factId)!;
      final effect = s.amountApplied || s.dueApplied ? VersionEffect.changed : (s.offers ? VersionEffect.offered : VersionEffect.same);
      out.add(_version(f, effect, amount: f.amountPaise, due: f.dueAt, waits: s.waits));
    }
    return out;
  }

  static (int?, int?) _termsAfter(List<PromiseVersion> versions) {
    int? amount, due;
    for (final v in versions) {
      if (v.effect == VersionEffect.offered) continue;
      amount = v.amountPaise ?? amount;
      due = v.dueAt ?? due;
    }
    return (amount, due);
  }

  static PromiseVersion _version(ChatFactRow f, VersionEffect effect, {required int? amount, required int? due, bool waits = false}) =>
      PromiseVersion(
        effect: effect,
        atMs: f.sentAt,
        amountPaise: amount,
        dueAt: due,
        quote: f.messageDeleted ? null : f.quote,
        app: f.app,
        byUser: f.byUser,
        factId: f.id,
        permalink: f.permalink,
        waits: waits,
      );

  /// Where the terms of [deal] come from now, for its icon and "Changed".
  PromiseOrigin? origin(DealRef deal) {
    final all = history(deal);
    if (all.isEmpty) return null;
    final used = all.where((v) => v.effect == VersionEffect.first || v.effect == VersionEffect.changed).last;
    return PromiseOrigin(app: used.app, atMs: used.atMs, changed: used.effect == VersionEffect.changed, versions: all.length, factId: used.factId);
  }

  /// [origin] of every open call Promise a message, or a later call, touched.
  /// Any other call Promise simply comes from its call.
  Map<int, PromiseOrigin> origins() => {
    for (final r in m.db.select(
      "SELECT id FROM promise WHERE status = 'open' AND (id IN (SELECT promise_id FROM fact_match) "
      'OR id IN (SELECT promise_id FROM promise_follow WHERE old_promise_id IS NOT NULL))',
    ))
      r['id'] as int: ?origin(DealRef.call(r['id'] as int)),
  };

  // ------------------------------------------------------------- the User settles it

  /// The Promise takes the terms this message states.
  void accept(int factId) => _decide(factId, 'use_chat');

  /// The Promise stays without them. Also takes back what a message changed
  /// by itself.
  void decline(int factId) => _decide(factId, 'use_call');

  /// Undo of either.
  void undo(int factId) => _decide(factId, null);

  void _decide(int factId, String? choice) => inTx(m, () {
    final deal = dealsOf(m, 'f.id = ?', [factId]).firstOrNull;
    if (deal == null) return;
    final t = deal.promiseId != null ? 'fact_match' : 'chat_follow';
    final before = _chosen(deal);
    m.db.execute(
      'UPDATE $t SET state = ?, decided_at = ? WHERE fact_id = ?',
      [choice ?? 'differs', choice == null ? null : clock.nowMs(), factId],
    );
    settleDeal(m, deal);
    if (deal.promiseId case final id?) {
      // Terms the User took are confirmed by them; Undo gives back what was.
      final chosen = _chosen(deal);
      if (chosen != before) {
        m.db.execute(
          'UPDATE promise SET user_confirmed = ${chosen ? '1' : 'COALESCE((SELECT user_confirmed FROM promise_start WHERE promise_id = ?1), user_confirmed)'} WHERE id = ?1',
          [id],
        );
      }
      syncTaskForPromise(m.db, id);
    }
    if (fact(factId)?.personId case final id?) _refresher.refresh(id);
  });

  /// Whether the User took the terms of a message about this call Promise.
  bool _chosen(DealRef deal) => m.db.select(
    "SELECT 1 FROM fact_match WHERE promise_id = ? AND state = 'use_chat' AND decided_at IS NOT NULL",
    [deal.promiseId],
  ).isNotEmpty;
}
