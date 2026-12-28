/// One check of the picked Slack channels: new messages in, promises and new
/// terms out. Whole channels are never kept.
library;

import '../memory/values.dart';
import '../ports/ports.dart';
import 'chat_extract.dart';
import 'chat_store.dart';
import 'compare.dart';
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
    this._privateNames,
    this.clock = const SystemClock(),
    this.log = const NullLog(),
    this.batchSize = 40,
    this.maxNewPerChannel = 300,
  }) : _lease = MemoryLease(store.m, 'slack_sync', clock: clock);

  final ChatStore store;
  final SlackSession session;
  final ChatExtractor extractor;

  /// Names of the Private Saved contacts, for a Slack user whose profile has
  /// no phone number.
  final Future<Set<String>> Function()? _privateNames;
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
  Set<String>? _private;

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
      _private = {for (final n in await _privateNames?.call() ?? const <String>{}) normaliseName(n)}..remove('');
      for (final s in store.sources()) {
        _lease.renew(lease, _leaseTime);
        try {
          final r = await _channel(account, s);
          messages += r.messages;
          facts += r.facts;
        } on SlackError catch (e) {
          if (e.signedOut || e.tokenExpired) rethrow;
          // Archived, or the User left it: the other channels still count.
          log.log(_tag, LogLevel.warn, 'channel skipped: ${e.code}');
        }
      }
      _lease.renew(lease, _leaseTime);
      await linkLate(store, extractor);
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

  /// Null for a bot and for a Private person, whose messages are dropped here
  /// before anything else sees them.
  Future<SlackUser?> _user(SlackAccount a, String id) async {
    if (_users.containsKey(id)) return _users[id];
    SlackUser? u;
    if (store.gate?.isPrivate(ChatStore.privateKey(a.teamId, id)) ?? false) {
      store.forgetPrivate(id);
    } else {
      final found = await session.run((t) => session.api.user(t, id));
      final phone = found.phone == null ? null : normaliseE164(found.phone!);
      final private =
          (phone != null && (store.gate?.isPrivate(phone) ?? false)) ||
          [found.name, ...found.otherNames].any((n) => _private!.contains(normaliseName(n)));
      if (private) store.forgetPrivate(id);
      if (!private && !found.isBot) u = found;
    }
    return _users[id] = u;
  }

  Future<({int messages, int facts})> _channel(SlackAccount a, ChatSourceRow s) async {
    const nothing = (messages: 0, facts: 0);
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
      gone.addAll([for (final f in saved) if (f.threadId == null || f.threadId == f.messageId) f.messageId].where((id) => !top.contains(id)));
    }

    bool isNew(SlackMessage m) {
      final stamp = m.editedTs ?? m.ts;
      return m.isPlain && slackTsAfter(stamp, readTo) && (newest == null || !slackTsAfter(stamp, newest));
    }

    // The channel itself, then each thread that moved.
    final talks = <List<SlackMessage>>[page.messages.where((m) => m.threadTs == null || m.threadTs == m.ts).toList()];
    for (final m in page.messages) {
      if (m.replyCount == 0 || !slackTsAfter(m.latestReply ?? m.ts, readTo)) continue;
      final thread = await session.run((t) => session.api.replies(t, s.externalId, m.ts, oldest: readTo ?? m.ts));
      talks.add([m, for (final r in thread.messages) if (r.ts != m.ts) r]);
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
    final found = <NewChatFact>[];
    var sent = 0;
    for (final batch in _batches(lines)) {
      final ids = {for (final l in batch) ?l.authorId};
      // In a channel where only the User wrote, the people they mention count.
      final inBatch = {
        for (final e in people.entries)
          if (s.type == SlackChannelType.dm || ids.contains(e.key) || batch.any((l) => l.text.contains('@${e.value.name}')))
            e.key: (name: e.value.name, personId: e.value.personId),
      };
      if (inBatch.isEmpty) continue;
      sent += batch.where((l) => l.isNew).length;
      final facts = await extractor.facts(
        ChatBatch(
          lines: batch,
          people: inBatch,
          promises: store.linkablePromises(personIds: inBatch.values.map((p) => p.personId).nonNulls, chatPersonIds: inBatch.keys),
          isDm: s.type == SlackChannelType.dm,
        ),
      );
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
            aboutKey: f.aboutLine == null ? null : keyOf(f.aboutLine!.id, 0),
            key: keyOf(ts, n),
          ),
        );
      }
    }
    store.commitRead(s.id, facts: found, rereadIds: rereadIds, readTo: newest ?? readTo, comparedUpto: comparedUpto);
    return (messages: sent, facts: found.length);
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
  Iterable<List<ChatLine>> _batches(List<List<ChatLine>> talks) sync* {
    var left = maxNewPerChannel;
    final cut = <List<ChatLine>>[];
    for (final talk in talks) {
      final first = talk.indexWhere((l) => l.isNew);
      if (first < 0 || left <= 0) continue;
      // The newest ones when there are too many.
      var news = [for (final (i, l) in talk.indexed) if (l.isNew) i];
      if (news.length > left) news = news.sublist(news.length - left);
      left -= news.length;
      for (var i = 0; i < news.length; i += batchSize) {
        final from = news[i], to = news[i + batchSize > news.length ? news.length - 1 : i + batchSize - 1];
        final before = from < 4 ? 0 : from - 4;
        final head = talk.first;
        final isThread = talk.length > 1 && talk[1].threadId == head.id;
        cut.add([
          if (isThread && before > 0) _context(head),
          for (final (j, l) in talk.indexed)
            if (j >= before && j <= to) j < from ? _context(l) : l,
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

/// A call Promise can reach Memory after the message about it was read, and
/// the User can say later who someone is: those are compared now. Then the
/// other way round: a later call that says a chat Promise again.
Future<void> linkLate(ChatStore store, ChatExtractor extractor, {StandIns? standIns}) async {
  final upto = store.newestPromiseId;
  final byPerson = <int, List<ChatFactRow>>{};
  for (final f in store.factsToLink()) {
    (byPerson[f.personId!] ??= []).add(f);
  }
  for (final e in byPerson.entries) {
    final promises = [for (final p in store.linkablePromises(personIds: [e.key])) if (p.deal.promiseId != null) p];
    store.commitLinks(await extractor.link(e.value, promises, standIns: standIns), comparedUpto: upto);
  }
  final later = <int, List<LaterCallPromise>>{};
  for (final l in store.laterCallPromises()) {
    (later[l.promise.personId!] ??= []).add(l);
  }
  for (final l in later.values) {
    store.commitLaterCalls(await extractor.again(l, standIns: standIns));
  }
}
