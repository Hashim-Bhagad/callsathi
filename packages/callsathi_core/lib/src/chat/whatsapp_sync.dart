/// One read of the new WhatsApp messages: details hidden on the phone, then
/// Promises and New terms found by the online AI, then the Overviews.
library;

import '../memory/tx.dart';
import '../ports/ports.dart';
import 'chat_extract.dart';
import 'chat_store.dart';
import 'overview.dart';
import 'slack_session.dart' show MemoryLease;
import 'slack_sync.dart' show clearBadBatches, giveUpOnBatch, linkLate;
import 'stand_ins.dart';
import 'whatsapp.dart';

enum WhatsAppCheck {
  done,

  /// WhatsApp is turned off in Settings.
  off,

  /// Another engine is reading.
  busy,

  /// The AI could not be reached; nothing was skipped.
  failed,
}

class WhatsAppSyncResult {
  const WhatsAppSyncResult(this.status, {this.messages = 0, this.facts = 0, this.overviews = 0, this.changed = 0, this.newTerms = 0});
  final WhatsAppCheck status;

  /// New messages sent to the AI.
  final int messages;
  final int facts;
  final int overviews;

  /// Promises the other side moved, and New terms, that were not there before.
  final int changed;
  final int newTerms;
}

class WhatsAppSync {
  WhatsAppSync({
    required this.store,
    required this.chats,
    required this.extractor,
    required this.overviews,
    required this.contacts,
    this.clock = const SystemClock(),
    this.log = const NullLog(),
    this.batchSize = 40,
  }) : _lease = MemoryLease(store.m, 'whatsapp_sync', clock: clock);

  final WhatsAppStore store;
  final ChatStore chats;
  final ChatExtractor extractor;
  final OverviewBuilder overviews;

  /// Every Saved contact: for the Private check, linking, and the names to
  /// hide.
  final Future<List<SavedContactInfo>> Function() contacts;
  final Clock clock;
  final Log log;
  final int batchSize;
  final MemoryLease _lease;

  /// Messages without an amount or a date wait for the next group.
  static const groupEvery = Duration(minutes: 15);
  static const _groupSlack = Duration(minutes: 1);
  static const _lastGroupKey = 'chat:whatsapp_grouped_at';
  static const _tag = 'CallSathiChat';
  static const _leaseTime = Duration(minutes: 5);

  /// Reads chats with an amount or a date in them. Every [groupEvery] it
  /// reads all of them, and with [personId] that Person's (their page opened).
  Future<WhatsAppSyncResult> run({int? personId}) async {
    if (!store.isOn) return const WhatsAppSyncResult(WhatsAppCheck.off);
    final lease = _lease.take(_leaseTime);
    if (lease == null) return const WhatsAppSyncResult(WhatsAppCheck.busy);
    var messages = 0, facts = 0, built = 0;
    final before = chats.news();
    WhatsAppSyncResult result(WhatsAppCheck s) {
      final now = chats.news();
      return WhatsAppSyncResult(
        s,
        messages: messages,
        facts: facts,
        overviews: built,
        changed: now.changed.difference(before.changed).length,
        newTerms: now.newTerms.difference(before.newTerms).length,
      );
    }

    try {
      final saved = await contacts();
      if (!store.isOn) return result(WhatsAppCheck.off);
      store.refreshPeople(saved);
      final last = int.tryParse(store.m.getMeta(_lastGroupKey) ?? '') ?? 0;
      final now = clock.nowMs();
      final group = personId == null && (now - last >= (groupEvery - _groupSlack).inMilliseconds || last > now);
      final standIns = StandIns(names: hiddenNames(store.m, saved));
      var unusable = false;
      final skippedOverview = <int>{};
      for (final c in store.chatsToRead(personId: personId)) {
        if (!store.isOn) return result(WhatsAppCheck.off);
        if (!group && personId == null && !c.urgent) continue;
        _lease.renew(lease, _leaseTime);
        final r = await _read(c, standIns);
        messages += r.messages;
        facts += r.facts;
        if (r.unusable) {
          unusable = true;
          skippedOverview.add(c.personId);
        }
        if (!store.isOn) return result(WhatsAppCheck.off);
      }
      if (!store.isOn) return result(WhatsAppCheck.off);
      _lease.renew(lease, _leaseTime);
      final late = await linkLate(chats, extractor, standIns: standIns, stillOn: () => store.isOn);
      if (!late.on) return result(WhatsAppCheck.off);
      if (late.unusable) unusable = true;
      if (group || personId != null) {
        for (final id in personId != null ? [personId] : overviews.stalePeople()) {
          if (skippedOverview.contains(id)) continue;
          if (!store.isOn) return result(WhatsAppCheck.off);
          _lease.renew(lease, _leaseTime);
          if (await overviews.build(id, standIns, stillOn: () => store.isOn)) built++;
          if (!store.isOn) return result(WhatsAppCheck.off);
        }
      }
      if (!store.isOn) return result(WhatsAppCheck.off);
      if (unusable) return result(WhatsAppCheck.failed);
      if (group) store.m.setMeta(_lastGroupKey, '$now');
      return result(WhatsAppCheck.done);
    } on ApiTimeout {
      log.log(_tag, LogLevel.warn, 'AI timeout');
      return result(WhatsAppCheck.failed);
    } on ApiError catch (e) {
      log.log(_tag, LogLevel.warn, 'AI error ${e.status}');
      return result(WhatsAppCheck.failed);
    } finally {
      _lease.release(lease);
    }
  }

  Future<({int messages, int facts, bool unusable})> _read(WhatsAppChat c, StandIns standIns) async {
    var sent = 0, found = 0, unusable = false;
    final all = store.messages(c.sourceId);
    final fresh = [for (final (i, m) in all.indexed) if (m.isNew) i];
    for (var i = 0; i < fresh.length; i += batchSize) {
      if (!store.isOn) break;
      final part = fresh.sublist(i, i + batchSize > fresh.length ? fresh.length : i + batchSize);
      final from = part.first < 4 ? 0 : part.first - 4;
      final news = part.toSet();
      final batch = [for (var j = from; j <= part.last; j++) all[j]];
      final read = [for (final j in part) all[j]];
      final upto = chats.newestPromiseId;
      String keyOf(WhatsAppMessage m, int n) => 'whatsapp:${c.sourceId}:${m.externalId}${m.edited == null ? '' : ':${m.edited}'}:$n';
      final byId = {for (final m in batch) m.externalId: m};
      final List<ExtractedFact> facts;
      try {
        facts = await extractor.facts(
          ChatBatch(
            lines: [
              for (final (k, m) in batch.indexed)
                ChatLine(id: m.externalId, sentAtMs: m.sentAtMs, text: m.text, authorId: m.byUser ? null : c.chatPersonId, isNew: news.contains(from + k)),
            ],
            people: {c.chatPersonId: (name: c.name, personId: c.personId)},
            promises: chats.linkablePromises(personIds: [c.personId], chatPersonIds: [c.chatPersonId]),
            isDm: true,
          ),
          standIns: standIns,
        );
      } on UnusableChatAnswer {
        if (!store.isOn) break;
        if (!giveUpOnBatch(store.m, 'chat:bad:wa:${c.sourceId}:${read.first.id}')) {
          unusable = true;
          break;
        }
        // Retry limit reached: mark read without wiping existing Promises.
        if (inTx(store.m, () {
          if (!store.isOn) return false;
          store.markRead(read);
          return true;
        })) {
          sent += read.length;
          continue;
        }
        break;
      }
      final counts = <String, int>{};
      final committed = inTx(store.m, () {
        if (!store.isOn) return null;
        final current = <String, ({int? editedAt, bool deleted})>{};
        for (final m in read) {
          final rows = store.m.db.select('SELECT edited_at, deleted_at FROM chat_message WHERE id = ?', [m.id]);
          if (rows.isNotEmpty) {
            current[m.externalId] = (editedAt: rows.first['edited_at'] as int?, deleted: rows.first['deleted_at'] != null);
          }
        }
        final toCommit = <NewChatFact>[];
        for (final f in facts) {
          final orig = byId[f.line.id];
          final nowRow = current[f.line.id];
          if (orig == null || nowRow == null || nowRow.editedAt != orig.edited) continue;
          toCommit.add(
            NewChatFact(
              chatPersonId: f.chatPersonId,
              messageId: f.line.id,
              // An edit changes the terms when it is made.
              sentAtMs: orig.edited ?? f.line.sentAtMs,
              byUser: f.line.authorId == null,
              kind: f.kind,
              owedBy: f.owedBy,
              isPlan: f.isPlan,
              summary: nowRow.deleted ? null : f.summary,
              what: f.what,
              quote: nowRow.deleted ? '' : f.quote,
              confidence: f.confidence,
              amountPaise: f.amountPaise,
              dueAt: f.dueAt,
              duePhrase: f.duePhrase,
              about: f.about,
              aboutMessage: f.aboutLine?.id,
              key: keyOf(orig, counts.update(f.line.id, (n) => n + 1, ifAbsent: () => 0)),
            ),
          );
        }
        chats.commitRead(
          c.sourceId,
          facts: toCommit,
          rereadIds: {
            for (final m in read)
              if (m.edited != null && current[m.externalId]?.editedAt == m.edited) m.externalId,
          },
          readTo: null,
          comparedUpto: upto,
        );
        store.markRead(read);
        return toCommit.length;
      });
      if (committed == null) break;
      sent += read.length;
      found += committed;
    }
    if (!unusable) clearBadBatches(store.m, 'chat:bad:wa:${c.sourceId}:');
    return (messages: sent, facts: found, unusable: unusable);
  }
}
