/// One check of the picked Slack channels: new messages in, promises and new
/// terms out. Whole channels are never kept.
library;

import '../memory/database.dart';
import '../memory/tx.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'chat_extract.dart';
import 'chat_store.dart';
import 'compare.dart';
import 'overview.dart' show hiddenNames;
import 'settle.dart' show DealRef;
import 'slack_api.dart';
import 'slack_session.dart';
import 'stand_ins.dart';

enum SlackCheck {
  done,

  /// Another check is running.
  busy,
  notConnected,

  /// The User has to connect again.
  signedOut,

  /// Slack or the AI could not be reached; nothing was skipped.
  failed,

  /// Slack asked for a pause.
  paused,

  /// Someone in Contacts is Private, and Contacts could not be read.
  contactsNeeded,
}

class SlackSyncResult {
  const SlackSyncResult(this.status, {this.messages = 0, this.facts = 0, this.changed = 0, this.newTerms = 0});
  final SlackCheck status;

  /// New messages sent to the AI.
  final int messages;
  final int facts;

  /// Promises the other side moved, and New terms, that were not there before.
  final int changed;
  final int newTerms;
}

class SlackSync {
  SlackSync({
    required this.store,
    required this.session,
    required this.extractor,
    this._contacts,
    this.clock = const SystemClock(),
    this.log = const NullLog(),
    this.batchSize = 40,
    this.maxNewPerChannel = 300,
  }) : _lease = MemoryLease(store.m, 'slack_sync', clock: clock);

  final ChatStore store;
  final SlackSession session;
  final ChatExtractor extractor;

  /// Saved contacts: for the names of the Private ones (a Slack profile often
  /// has no phone number), and for the Stand-ins.
  final Future<List<SavedContactInfo>> Function()? _contacts;
  final Clock clock;
  final Log log;
  final int batchSize;
  final int maxNewPerChannel;
  final MemoryLease _lease;

  static const _tag = 'CallSathiChat';
  static const _firstLook = Duration(days: 7);

  /// Threads are found through their first message, so each check reads this
  /// far back; only new messages go to the AI.
  static const _threadLook = Duration(days: 3);
  static const _leaseTime = Duration(minutes: 5);

  final _users = <String, SlackUser?>{};
  var _private = <String>{};

  Future<SlackSyncResult> run() async {
    final account = store.account;
    if (account == null) return const SlackSyncResult(SlackCheck.notConnected);
    if (account.signedOut) return const SlackSyncResult(SlackCheck.signedOut);
    final lease = _lease.take(_leaseTime);
    if (lease == null) return const SlackSyncResult(SlackCheck.busy);
    final before = store.news();
    var messages = 0, facts = 0;
    SlackSyncResult result(SlackCheck s) {
      final now = store.news();
      return SlackSyncResult(
        s,
        messages: messages,
        facts: facts,
        changed: now.changed.difference(before.changed).length,
        newTerms: now.newTerms.difference(before.newTerms).length,
      );
    }

    try {
      _users.clear();
      final saved = await _contacts?.call() ?? const <SavedContactInfo>[];
      final privateKeys = {for (final r in store.m.db.select('SELECT lookup_key FROM private_contact')) r['lookup_key']};
      // A Private contact deleted from the phone later must not stop Slack for good.
      if (saved.isEmpty && privateKeys.isNotEmpty) return result(SlackCheck.contactsNeeded);
      _private = {for (final c in saved) if (privateKeys.contains(c.lookupKey)) normaliseName(c.displayName)}..remove('');
      final standIns = StandIns(names: hiddenNames(store.m, saved));
      var unusable = false;
      for (final s in store.sources()) {
        _lease.renew(lease, _leaseTime);
        try {
          final r = await _channel(account, s, standIns, lease);
          messages += r.messages;
          facts += r.facts;
          if (r.unusable) unusable = true;
        } on SlackError catch (e) {
          if (e.signedOut || e.tokenExpired) rethrow;
          // Archived, or the User left it: the other channels still count.
          log.log(_tag, LogLevel.warn, 'channel skipped: ${e.code}');
        }
      }
      _lease.renew(lease, _leaseTime);
      if ((await linkLate(store, extractor, standIns: standIns)).unusable) unusable = true;
      if (unusable) return result(SlackCheck.failed);
      store.markChecked();
      return result(SlackCheck.done);
    } on SlackError catch (e) {
      log.log(_tag, LogLevel.warn, 'Slack sign-in ended: ${e.code}');
      store.markSignedOut();
      return result(SlackCheck.signedOut);
    } on SlackRateLimited catch (e) {
      log.log(_tag, LogLevel.warn, 'Slack asked to wait ${e.retryAfter.inSeconds}s');
      return result(SlackCheck.paused);
    } on SlackUnreachable catch (e) {
      log.log(_tag, LogLevel.warn, 'Slack not reached: ${e.cause}');
      return result(SlackCheck.failed);
    } on ApiTimeout {
      log.log(_tag, LogLevel.warn, 'AI timeout');
      return result(SlackCheck.failed);
    } on ApiError catch (e) {
      log.log(_tag, LogLevel.warn, 'AI error ${e.status}');
      return result(SlackCheck.failed);
    } finally {
      _lease.release(lease);
    }
  }

  /// Null for a bot, for someone Slack will not show, and for a Private
  /// person, whose messages are dropped here before anything else sees them.
  Future<SlackUser?> _user(SlackAccount a, String id) async {
    if (_users.containsKey(id)) return _users[id];
    SlackUser? u;
    if (store.gate?.isPrivate(ChatStore.privateKey(a.teamId, id)) ?? false) {
      store.forgetPrivate(id);
    } else {
      final SlackUser found;
      try {
        found = await session.run((t) => session.api.user(t, id));
      } on SlackError catch (e) {
        // Someone from another workspace: the rest of the channel still counts.
        if (e.code != 'user_not_found' && e.code != 'user_not_visible') rethrow;
        return _users[id] = null;
      }
      final phone = found.phone == null ? null : normaliseE164(found.phone!);
      final private =
          (phone != null && (store.gate?.isPrivate(phone) ?? false)) ||
          [found.name, ...found.otherNames].any((n) => _private.contains(normaliseName(n)));
      if (private) store.forgetPrivate(id);
      if (!private && !found.isBot) u = found;
    }
    return _users[id] = u;
  }

  Future<({int messages, int facts, bool unusable})> _channel(SlackAccount a, ChatSourceRow s, StandIns standIns, String lease) async {
    const nothing = (messages: 0, facts: 0, unusable: false);
    if (s.otherUserId case final other? when s.type == SlackChannelType.dm && await _user(a, other) == null) return nothing;

    final now = clock.nowMs();
    final readTo = s.readTo;
    final back = now - (readTo == null ? _firstLook : _threadLook).inMilliseconds;
    final oldest = readTo == null || slackTsAfter(readTo, msToSlackTs(back)) ? msToSlackTs(back) : readTo;
    final page = await session.run((t) => session.api.history(t, s.externalId, oldest: oldest));

    // Everything up to here is in this read; anything later waits for the next.
    String? newest;
    for (final m in page.messages) {
      for (final ts in [m.ts, m.editedTs, m.latestReply].nonNulls) {
        if (slackTsAfter(ts, newest)) newest = ts;
      }
    }
    final gone = <String>{};
    final top = {for (final m in page.messages) m.ts};
    final saved = store.messagesWithFacts(s.id, slackTsToMs(oldest) + 1000);
    if (page.complete) {
      // An edited message is saved under the time of its edit; the message itself can be older than this read.
      gone.addAll(
        [for (final f in saved) if (f.threadId == null || f.threadId == f.messageId) f.messageId].where((id) => slackTsAfter(id, oldest) && !top.contains(id)),
      );
    }

    bool isNew(SlackMessage m) {
      final stamp = m.editedTs ?? m.ts;
      return m.isPlain && slackTsAfter(stamp, readTo) && (newest == null || !slackTsAfter(stamp, newest));
    }

    // The channel itself, then each thread that moved. One with something
    // saved from a reply is read whole: nothing else tells that a reply was
    // edited or deleted. A broadcast reply whose parent is older than this
    // page has no thread opened for it, so it stays in the channel talk.
    final talks = <List<SlackMessage>>[
      page.messages.where((m) => m.threadTs == null || m.threadTs == m.ts || !top.contains(m.threadTs)).toList(),
    ];
    for (final m in page.messages) {
      final replies = {for (final f in saved) if (f.threadId == m.ts && f.messageId != m.ts) f.messageId};
      if (replies.isEmpty && (m.replyCount == 0 || !slackTsAfter(m.latestReply ?? m.ts, readTo))) continue;
      final thread = await _thread(s.externalId, m, replies.isEmpty ? readTo : null, lease);
      talks.add(thread.messages);
      if (thread.complete) gone.addAll(replies.difference({for (final r in thread.messages) r.ts}));
      // An edit can be the newest thing here. One made after this read began
      // waits, or a channel message from before it would be skipped.
      for (final ts in [for (final r in thread.messages) ?r.editedTs]) {
        if (slackTsAfter(ts, newest) && !slackTsAfter(ts, msToSlackTs(now))) newest = ts;
      }
    }

    final lines = <List<ChatLine>>[];
    final people = <int, ChatPersonRow>{};
    final rereadIds = {...gone};
    for (final (t, talk) in talks.indexed) {
      final out = <ChatLine>[];
      for (final (i, m) in talk.indexed) {
        if (!m.isPlain) continue;
        // A thread's first message is read with the channel.
        final fresh = isNew(m) && (t == 0 || i > 0);
        final mine = m.userId == a.userId;
        final author = mine ? null : await _user(a, m.userId!);
        if (!mine && author == null) continue;
        // The User's words to a Private person are theirs too.
        final named = {for (final id in slackMentions(m.text)) if (id != a.userId) id: await _user(a, id)};
        if (mine && named.values.contains(null)) continue;
        if (m.parentUserId case final p? when p != a.userId && await _user(a, p) == null) continue;
        final text = slackPlainText(m.text, (id) => id == a.userId ? 'User' : named[id]?.name);
        if (text.length < 2) continue;
        int? authorId;
        if (author != null) authorId = _save(author, people);
        for (final u in named.values.nonNulls) {
          _save(u, people);
        }
        if (fresh && m.editedTs != null) rereadIds.add(m.ts);
        out.add(
          ChatLine(
            id: m.ts,
            sentAtMs: m.sentAtMs,
            text: text,
            authorId: authorId,
            isNew: fresh,
            threadId: m.threadTs,
          ),
        );
      }
      lines.add(out);
    }
    if (s.otherUserId case final other?) _save((await _user(a, other))!, people);

    final comparedUpto = store.newestPromiseId;
    final editedOf = {for (final t in talks) for (final m in t) m.ts: m.editedTs};
    String keyOf(String ts, int n) => 'slack:${a.teamId}:${s.externalId}:$ts${editedOf[ts] == null ? '' : ':${editedOf[ts]}'}:$n';
    final badKeys = 'chat:bad:slack:${s.id}:';
    final found = <NewChatFact>[];
    var sent = 0;
    for (final batch in _batches(lines, editedOf)) {
      final ids = {for (final l in batch) ?l.authorId};
      // In a channel where only the User wrote, the people they mention count.
      final inBatch = {
        for (final e in people.entries)
          if (s.type == SlackChannelType.dm || ids.contains(e.key) || batch.any((l) => l.text.contains('@${e.value.name}')))
            e.key: (name: e.value.name, personId: e.value.personId),
      };
      if (inBatch.isEmpty) continue;
      final newIds = [for (final l in batch) if (l.isNew) l.id];
      final List<ExtractedFact> facts;
      try {
        facts = await extractor.facts(
          ChatBatch(
            lines: batch,
            people: inBatch,
            promises: store.linkablePromises(personIds: inBatch.values.map((p) => p.personId).nonNulls, chatPersonIds: inBatch.keys),
            isDm: s.type == SlackChannelType.dm,
          ),
          promiseStandIns: standIns,
        );
      } on UnusableChatAnswer {
        if (!giveUpOnBatch(store.m, '$badKeys${newIds.firstOrNull}')) {
          return (messages: sent, facts: 0, unusable: true);
        }
        // Retry limit reached: skip this batch without wiping edited Promises.
        rereadIds.removeAll(newIds);
        sent += newIds.length;
        continue;
      }
      sent += newIds.length;
      final counts = <String, int>{};
      for (final f in facts) {
        final ts = f.line.id, edited = editedOf[ts];
        final n = counts[ts] = (counts[ts] ?? -1) + 1;
        found.add(
          NewChatFact(
            chatPersonId: f.chatPersonId,
            messageId: ts,
            threadId: f.line.threadId,
            // An edit changes the terms when it is made.
            sentAtMs: edited == null ? f.line.sentAtMs : slackTsToMs(edited),
            byUser: f.line.authorId == null,
            kind: f.kind,
            owedBy: f.owedBy,
            isPlan: f.isPlan,
            summary: f.summary,
            what: f.what,
            quote: f.quote,
            confidence: f.confidence,
            amountPaise: f.amountPaise,
            dueAt: f.dueAt,
            duePhrase: f.duePhrase,
            permalink: a.url == null ? null : slackPermalink(a.url!, s.externalId, ts, threadTs: f.line.threadId),
            about: f.about,
            aboutMessage: f.aboutLine?.id,
            key: keyOf(ts, n),
          ),
        );
      }
    }
    clearBadBatches(store.m, badKeys);
    store.commitRead(s.id, facts: found, rereadIds: rereadIds, readTo: newest ?? readTo, comparedUpto: comparedUpto);
    return (messages: sent, facts: found.length, unusable: false);
  }

  /// The replies after [readTo], or all of them.
  Future<({List<SlackMessage> messages, bool complete})> _thread(String channel, SlackMessage head, String? readTo, String lease) async {
    final messages = [head];
    final latest = head.latestReply;
    var oldest = readTo ?? head.ts;
    // Replies arrive oldest first. Read through the newest reply from the
    // channel snapshot before advancing the channel's read marker.
    while (_lease.renew(lease, _leaseTime)) {
      final page = await session.run((t) => session.api.replies(t, channel, head.ts, oldest: oldest));
      messages.addAll(page.messages.where((m) => m.ts != head.ts && slackTsAfter(m.ts, oldest)));
      final last = messages.last.ts;
      if (page.complete || (latest != null && !slackTsAfter(latest, last))) return (messages: messages, complete: page.complete);
      if (!slackTsAfter(last, oldest)) break;
      oldest = last;
    }
    throw const SlackUnreachable('thread read interrupted');
  }

  int _save(SlackUser u, Map<int, ChatPersonRow> people) {
    for (final e in people.entries) {
      if (e.value.externalId == u.id) return e.key;
    }
    final row = store.savePerson(u, e164: u.phone == null ? null : normaliseE164(u.phone!));
    people[row.id] = row;
    return row.id;
  }

  /// Up to [batchSize] new messages in one request, each part with the few
  /// messages before it and, for replies, the first message of the thread.
  Iterable<List<ChatLine>> _batches(List<List<ChatLine>> talks, Map<String, String?> editedOf) sync* {
    // The newest ones across the whole channel when there are too many.
    final allNew = [
      for (final talk in talks)
        for (final l in talk)
          if (l.isNew) (id: l.id, stamp: editedOf[l.id] ?? l.id),
    ]..sort((a, b) => a.stamp.compareTo(b.stamp));
    final keep = allNew.length <= maxNewPerChannel ? null : {for (final e in allNew.sublist(allNew.length - maxNewPerChannel)) e.id};
    final cut = <List<ChatLine>>[];
    for (final talk in talks) {
      final news = [
        for (final (i, l) in talk.indexed)
          if (l.isNew && (keep == null || keep.contains(l.id))) i,
      ];
      if (news.isEmpty) continue;
      for (var i = 0; i < news.length; i += batchSize) {
        final from = news[i], to = news[i + batchSize > news.length ? news.length - 1 : i + batchSize - 1];
        final before = from < 4 ? 0 : from - 4;
        final head = talk.first;
        final isThread = talk.length > 1 && talk[1].threadId == head.id;
        cut.add([
          if (isThread && before > 0) _context(head),
          for (final (j, l) in talk.indexed)
            if (j >= before && j <= to) (j < from || (keep != null && !keep.contains(l.id))) ? _context(l) : l,
        ]);
      }
    }
    var batch = <ChatLine>[];
    var count = 0;
    for (final part in cut) {
      final n = part.where((l) => l.isNew).length;
      if (count + n > batchSize && batch.isNotEmpty) {
        yield batch;
        batch = [];
        count = 0;
      }
      // A thread's first message can already be there as a channel message.
      final known = {for (final l in batch) l.id};
      batch.addAll(part.where((l) => !known.contains(l.id)));
      count += n;
    }
    if (batch.isNotEmpty) yield batch;
  }

  static ChatLine _context(ChatLine l) => ChatLine(
    id: l.id, sentAtMs: l.sentAtMs, text: l.text, authorId: l.authorId, isNew: false, threadId: l.threadId, //
  );
}

/// Counts an unusable AI answer for the batch [key] names, by its first item:
/// new messages must not start the count again. True from the third time on,
/// so that one bad batch does not hold up the chat for good.
bool giveUpOnBatch(MemoryDatabase m, String key) {
  final tries = int.parse(m.getMeta(key) ?? '0') + 1;
  m.setMeta(key, '$tries');
  return tries >= 3;
}

void clearBadBatches(MemoryDatabase m, String prefix) =>
    m.db.execute('DELETE FROM meta WHERE substr(key, 1, length(?1)) = ?1', [prefix]);

/// A call Promise can reach Memory after the message about it was read, and
/// the User can say later who someone is: those are compared now. Then the
/// other way round: a later call that says a chat Promise again. `on` is false,
/// with nothing more saved, when [stillOn] says the app was turned off meanwhile.
Future<({bool on, bool unusable})> linkLate(
  ChatStore store,
  ChatExtractor extractor, {
  required StandIns standIns,
  bool Function()? stillOn,
}) async {
  bool on() => stillOn == null || stillOn();
  bool save(void Function() write) => inTx(store.m, () {
    if (!on()) return false;
    write();
    return true;
  });
  var unusable = false;
  final upto = store.newestPromiseId;
  final byPerson = <int, List<ChatFactRow>>{};
  for (final f in store.factsToLink()) {
    (byPerson[f.personId!] ??= []).add(f);
  }
  for (final e in byPerson.entries) {
    if (!on()) return (on: false, unusable: unusable);
    final promises = [for (final p in store.linkablePromises(personIds: [e.key])) if (p.deal.promiseId != null) p];
    final badKey = 'chat:bad:link:${e.value.first.id}';
    Map<int, DealRef?> links;
    try {
      links = await extractor.link(e.value, promises, standIns: standIns);
    } on UnusableChatAnswer {
      if (!on()) return (on: false, unusable: unusable);
      if (!giveUpOnBatch(store.m, badKey)) {
        unusable = true;
        continue;
      }
      links = {for (final f in e.value) f.id: null};
    }
    if (!save(() => store.commitLinks(links, comparedUpto: upto))) return (on: false, unusable: unusable);
    clearBadBatches(store.m, badKey);
  }
  final later = <int, List<LaterCallPromise>>{};
  for (final l in store.laterCallPromises()) {
    (later[l.promise.personId!] ??= []).add(l);
  }
  for (final e in later.entries) {
    if (!on()) return (on: false, unusable: unusable);
    final l = e.value;
    final badKey = 'chat:bad:again:${l.first.promise.deal.promiseId}';
    Map<int, DealRef?> again;
    try {
      again = await extractor.again(l, standIns: standIns);
    } on UnusableChatAnswer {
      if (!on()) return (on: false, unusable: unusable);
      if (!giveUpOnBatch(store.m, badKey)) {
        unusable = true;
        continue;
      }
      again = {for (final x in l) x.promise.deal.promiseId!: null};
    }
    if (!save(() => store.commitLaterCalls(again))) return (on: false, unusable: unusable);
    clearBadBatches(store.m, badKey);
  }
  return (on: on(), unusable: unusable);
}
