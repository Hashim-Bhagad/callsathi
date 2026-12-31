/// WhatsApp messages from the phone's notifications (ADR-0011): who wrote,
/// what is new, what was edited or deleted. Everything here is on the phone;
/// `whatsapp_sync.dart` sends what may be sent.
library;

import 'dart:convert';

import '../memory/ask_history.dart';
import '../memory/database.dart';
import '../memory/lifecycle.dart' show deletionCutoffKey;
import '../memory/people.dart';
import '../memory/private_gate.dart';
import '../memory/tx.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'chat_store.dart';
import 'compare.dart';

/// One WhatsApp notification, as the Android side read it.
class WhatsAppNotice {
  const WhatsAppNotice({required this.title, required this.lines, this.chatId, this.isGroup = false});

  /// The chat's name: a Saved contact's name, or a number.
  final String title;

  /// WhatsApp's own ID of the chat (the notification's shortcut), if any.
  final String? chatId;
  final bool isGroup;
  final List<WhatsAppLine> lines;

  Map<String, Object?> toJson() => {'title': title, 'chat': chatId, 'group': isGroup, 'lines': [for (final l in lines) l.toJson()]};

  /// Null when it is not a message notification that can be used.
  static WhatsAppNotice? fromMap(Map<Object?, Object?> m) {
    final title = m['title'], lines = m['lines'];
    if (title is! String || lines is! List) return null;
    return WhatsAppNotice(
      title: title,
      chatId: m['chat'] as String?,
      isGroup: m['group'] == true,
      lines: [
        for (final l in lines)
          if (l is Map && l['text'] is String && l['at'] is int)
            WhatsAppLine(text: l['text'] as String, sentAtMs: l['at'] as int, byUser: l['me'] == true, mime: l['mime'] as String?),
      ],
    );
  }
}

class WhatsAppLine {
  const WhatsAppLine({required this.text, required this.sentAtMs, this.byUser = false, this.mime});
  final String text;
  final int sentAtMs;

  /// A reply the User sent from the notification.
  final bool byUser;
  final String? mime;
  Map<String, Object?> toJson() => {'text': text, 'at': sentAtMs, 'me': byUser, 'mime': mime};
}

/// Two contacts have this name: which one is it?
class WhatsAppQuestion {
  const WhatsAppQuestion({required this.chatPersonId, required this.name, required this.messages, required this.candidates});
  final int chatPersonId;
  final String name;

  /// How many messages wait for the answer.
  final int messages;
  final List<({int id, String name, String? number})> candidates;
}

/// A message still in Memory.
class WhatsAppMessage {
  const WhatsAppMessage({
    required this.id,
    required this.externalId,
    required this.sentAtMs,
    required this.byUser,
    required this.text,
    required this.isNew,
    required this.edited,
    this.media,
  });
  final int id;
  final String externalId;
  final int sentAtMs;
  final bool byUser;
  final String text;
  final bool isNew;
  final int? edited;
  final String? media;
}

/// A chat with new messages that may be sent to the online AI.
class WhatsAppChat {
  const WhatsAppChat({required this.sourceId, required this.chatPersonId, required this.personId, required this.name, required this.urgent});
  final int sourceId;
  final int chatPersonId;
  final int personId;
  final String name;

  /// Has a new message with an amount or a date.
  final bool urgent;
}

class WhatsAppStore {
  WhatsAppStore(this.m, {required this.gate, this.clock = const SystemClock()});
  final MemoryDatabase m;
  final PrivateGate gate;
  final Clock clock;

  static const keepMessages = Duration(days: 30);
  static const _account = 'phone';
  static const _kind = 'whatsapp';
  static const _onKey = 'chat:whatsapp_on';
  static const _deletePendingKey = 'chat:whatsapp_delete_pending';

  late final _chat = ChatStore(m, gate: gate, clock: clock);
  late final _refresher = PersonRefresher(m, clock);

  /// Why chats were left out since this was made, in counts: a name that is no
  /// Saved contact, one name for a Private contact or somebody else, and the
  /// rest (groups, WhatsApp itself). For the log: no names.
  int notSaved = 0, maybePrivate = 0, other = 0;

  bool get isOn => isOnIn(m);

  /// The switch alone, without opening the Private list.
  static bool isOnIn(MemoryDatabase m) => m.getMeta(_onKey) == '1';
  static void setOnIn(MemoryDatabase m, bool on) => m.setMeta(_onKey, on ? '1' : null);
  static bool isDeletePendingIn(MemoryDatabase m) => m.getMeta(_deletePendingKey) == '1';
  static void setDeletePendingIn(MemoryDatabase m, bool pending) => m.setMeta(_deletePendingKey, pending ? '1' : null);

  /// True while any WhatsApp chat, message or Overview line from WhatsApp
  /// remains in Memory.
  static bool hasDataIn(MemoryDatabase m) =>
      m.db.select(
        "SELECT 1 FROM chat_source WHERE kind = 'whatsapp' "
        "UNION ALL SELECT 1 FROM chat_person WHERE kind = 'whatsapp' "
        "UNION ALL SELECT 1 FROM overview_line WHERE chat_kind = 'whatsapp' "
        'LIMIT 1',
      ).isNotEmpty;

  void setOn(bool on) => setOnIn(m, on);

  /// "Delete everything from WhatsApp".
  void deleteAll() => _chat.clearChats(ChatApp.whatsapp);

  // -------------------------------------------------------------- intake

  /// Stores what is new in [notice]. [contacts] are all Saved contacts.
  /// Returns how many messages were new, edited or deleted. A group, a
  /// Private person and a sender nothing is known about leave no trace.
  int take(WhatsAppNotice notice, List<SavedContactInfo> contacts) => inTx(m, () {
    if (!isOn || !notice.lines.any((l) => _content(l) != null)) return 0;
    final who = _who(notice, contacts);
    if (who == null) return 0;
    return _takeResolved(who, notice.lines);
  });

  int _takeResolved(
    ({String externalId, String name, List<String> numbers, bool ambiguous}) who,
    List<WhatsAppLine> rawLines,
  ) {
    final cutoff = _deletionCutoff(who.numbers);
    final lines = cutoff == null ? rawLines : [for (final l in rawLines) if (l.sentAtMs > cutoff) l];
    if (!lines.any((l) => _content(l) != null)) return 0;
    final chatPersonId = _savePerson(who);
    if (chatPersonId == null) return 0;
    m.db.execute(
      'INSERT INTO chat_source(kind, account_id, external_id, name, type, other_user_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(kind, account_id, external_id) DO UPDATE SET name = excluded.name',
      [_kind, _account, who.externalId, who.name, 'dm', who.externalId, clock.nowMs()],
    );
    final sourceId = m.db.select(
      'SELECT id FROM chat_source WHERE kind = ? AND account_id = ? AND external_id = ?',
      [_kind, _account, who.externalId],
    ).first['id'] as int;
    // A notification repeats the messages before it. WhatsApp gives no
    // message ID, so a message is known by its time and its writer.
    final groups = <(int, bool), List<WhatsAppLine>>{};
    for (final l in lines) {
      (groups[(l.sentAtMs, l.byUser)] ??= []).add(l);
    }
    var changed = 0;
    for (final e in groups.entries) {
      changed += _merge(sourceId, chatPersonId, e.key.$1, e.key.$2, e.value);
    }
    return changed;
  }

  /// Stores both sides of [chats] from WhatsApp's own backup: only People the
  /// User has talked to, never anyone else, not even as Waiting messages. What
  /// a notification already brought is not stored twice.
  int takeBackup(List<WhatsAppNotice> chats, List<SavedContactInfo> contacts) => inTx(m, () {
    if (!isOn) return 0;
    var changed = 0;
    for (final chat in chats) {
      final who = _who(chat, contacts);
      if (who == null) continue;
      final personId = _calledPerson(who.numbers);
      if (personId == null) continue;
      // Reuse a 'name:...' chat already linked to this Person so duplicate-name
      // contacts do not create a second chat and duplicate Promises.
      final existingKeys = [
        for (final r in m.db.select(
          'SELECT external_id FROM chat_person WHERE kind = ? AND account_id = ? AND person_id = ? ORDER BY id',
          [_kind, _account, personId],
        ))
          r['external_id'] as String,
      ];
      var targetExternalId = who.externalId;
      if (!existingKeys.contains(who.externalId)) {
        final named = existingKeys.where((k) => k.startsWith('name:')).firstOrNull;
        if (named != null) {
          if (gate.isPrivate(chatUserKey(_kind, _account, named))) continue;
          targetExternalId = named;
        }
      }
      final storedRows = [
        for (final r in m.db.select(
          'SELECT cm.id, cm.text, cm.by_user, cm.sent_at, cm.deleted_at, s.external_id AS source_key '
          'FROM chat_message cm JOIN chat_source s ON s.id = cm.source_id '
          'JOIN chat_person cp ON cp.id = cm.chat_person_id '
          'WHERE cp.kind = ? AND cp.account_id = ? AND (cp.person_id = ? OR s.external_id = ?)',
          [_kind, _account, personId, targetExternalId],
        ))
          (
            id: r['id'] as int,
            text: r['text'] as String?,
            byUser: r['by_user'] == 1,
            sentAt: r['sent_at'] as int,
            gone: r['deleted_at'] != null,
            sourceKey: r['source_key'] as String,
          ),
      ];
      // A reply sent from the notification has the phone's time there, and
      // WhatsApp's own here.
      bool known(WhatsAppLine l) {
        final c = _content(l);
        final t = c == null || c.deleted ? l.text.trim() : c.text;
        return storedRows.any(
          (r) =>
              r.byUser == l.byUser &&
              r.text == t &&
              (r.sourceKey != targetExternalId
                  ? (r.sentAt - l.sentAtMs).abs() < 60000
                  : r.sentAt != l.sentAtMs && (r.sentAt - l.sentAtMs).abs() < 60000),
        );
      }

      // A notification reply edited or deleted later has WhatsApp's time in the
      // backup; align the one unmatched reply within 60 s so _merge updates or erases it.
      final backupMyLines = [for (final l in chat.lines) if (l.byUser) l];
      final backupMyTimes = {for (final l in backupMyLines) l.sentAtMs};
      final backupMyCountByTime = <int, int>{};
      for (final l in backupMyLines) {
        backupMyCountByTime[l.sentAtMs] = (backupMyCountByTime[l.sentAtMs] ?? 0) + 1;
      }
      final storedMyTimes = {for (final r in storedRows) if (r.byUser && r.sourceKey == targetExternalId) r.sentAt};
      final unmatchedStoredMy = [
        for (final r in storedRows)
          if (r.byUser &&
              !r.gone &&
              r.text != null &&
              r.sourceKey == targetExternalId &&
              !backupMyTimes.contains(r.sentAt) &&
              !backupMyLines.any((l) {
                final c = _content(l);
                return c != null && !c.deleted && c.text == r.text && (r.sentAt - l.sentAtMs).abs() < 60000;
              }))
            r,
      ];
      final movedIds = <int>{};
      for (final l in backupMyLines) {
        if (known(l) || storedMyTimes.contains(l.sentAtMs) || backupMyCountByTime[l.sentAtMs] != 1) continue;
        final near = [
          for (final r in unmatchedStoredMy)
            if (!movedIds.contains(r.id) && (r.sentAt - l.sentAtMs).abs() < 60000) r,
        ];
        if (near.length == 1) {
          m.db.execute('UPDATE chat_message SET sent_at = ? WHERE id = ?', [l.sentAtMs, near.single.id]);
          movedIds.add(near.single.id);
          storedMyTimes.add(l.sentAtMs);
        }
      }
      final targetWho = (externalId: targetExternalId, name: who.name, numbers: who.numbers, ambiguous: who.ambiguous);
      changed += _takeResolved(targetWho, [for (final l in chat.lines) if (!known(l)) l]);
    }
    return changed;
  });

  int _merge(int sourceId, int chatPersonId, int sentAt, bool byUser, List<WhatsAppLine> lines) {
    if (sentAt < clock.nowMs() - keepMessages.inMilliseconds) return 0;
    final stored = [
      for (final r in m.db.select(
        'SELECT id, external_id, text, media, deleted_at, edited_at FROM chat_message WHERE source_id = ? AND sent_at = ? AND by_user = ? ORDER BY id',
        [sourceId, sentAt, byUser ? 1 : 0],
      ))
        (
          id: r['id'] as int,
          key: r['external_id'] as String,
          text: r['text'] as String?,
          gone: r['deleted_at'] != null,
          editedAt: r['edited_at'] as int?,
        ),
    ];
    var next = stored.length, changed = 0;
    final left = [...stored];
    final fresh = <({String text, String? media, bool deleted})>[];
    for (final l in lines) {
      final c = _content(l);
      if (c == null) continue;
      final at = left.indexWhere((s) => c.deleted ? s.gone : s.text == c.text);
      at >= 0 ? left.removeAt(at) : fresh.add(c);
    }
    for (final c in fresh) {
      // With one message at that time, other words mean it was edited or
      // deleted. With several, only what is sure is changed.
      final same = left.length == 1 && (c.deleted || (stored.length == 1 && lines.length == 1)) ? left.single : null;
      if (c.deleted) {
        if (same == null) continue;
        _erase(sourceId, same.id, same.key);
        left.clear();
      } else if (same != null) {
        if (same.gone) continue;
        // WhatsApp's edit window is 15 minutes; cap edits noticed later so they
        // do not sort after genuinely later messages.
        final now = clock.nowMs();
        final cap = sentAt + const Duration(minutes: 15).inMilliseconds;
        var editedAt = now < sentAt ? sentAt : (now < cap ? now : cap);
        if (same.editedAt != null && editedAt <= same.editedAt!) editedAt = same.editedAt! + 1;
        m.db.execute(
          "UPDATE chat_message SET text = ?, media = ?, state = ?, urgent = ?, edited_at = ? WHERE id = ?",
          [c.text, c.media, isSmallTalk(c.text) ? 'small_talk' : 'new', isUrgent(c.text) ? 1 : 0, editedAt, same.id],
        );
        // An edit down to small talk still takes back what it said before.
        if (isSmallTalk(c.text)) _chat.forgetMessage(sourceId, same.key);
        left.clear();
      } else {
        m.db.execute(
          'INSERT INTO chat_message(source_id, chat_person_id, external_id, sent_at, by_user, text, media, state, urgent) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            sourceId, chatPersonId, '$sentAt:${byUser ? 'me' : 'them'}:${next++}', sentAt, byUser ? 1 : 0, c.text, c.media, //
            c.media != null && c.text.isEmpty || isSmallTalk(c.text) ? 'small_talk' : 'new', isUrgent(c.text) ? 1 : 0,
          ],
        );
      }
      changed++;
    }
    return changed;
  }

  int? _deletionCutoff(Iterable<String> numbers) {
    int? newest;
    for (final n in numbers) {
      final at = int.tryParse(m.getMeta(deletionCutoffKey(gate.hmacOf(n))) ?? '');
      if (at != null && (newest == null || at > newest)) newest = at;
    }
    return newest;
  }

  /// The words of a deleted message go everywhere. A Promise it made stays
  /// and says "message deleted".
  void _erase(int sourceId, int messageId, String key) {
    final owner = m.db.select(
      'SELECT cp.person_id FROM chat_message cm JOIN chat_person cp ON cp.id = cm.chat_person_id WHERE cm.id = ?',
      [messageId],
    ).firstOrNull?['person_id'] as int?;
    m.db.execute("UPDATE chat_message SET text = NULL, media = NULL, state = 'read', urgent = 0, deleted_at = ? WHERE id = ?", [clock.nowMs(), messageId]);
    _chat.eraseWords(sourceId, key);
    if (owner == null) return;
    final had = m.db.select('SELECT 1 FROM overview_line WHERE person_id = ? AND message_id = ? AND by_user = 0 LIMIT 1', [owner, messageId]).isNotEmpty;
    m.db.execute('DELETE FROM overview_line WHERE person_id = ? AND message_id = ? AND by_user = 0', [owner, messageId]);
    m.db.execute('UPDATE overview_line SET source_quote = NULL WHERE person_id = ? AND message_id = ? AND by_user = 1', [owner, messageId]);
    if (had) _refresher.refresh(owner);
  }

  static final _deleted = RegExp(
    r'^[^\p{L}\p{M}\p{N}]*(?:this message was deleted|you deleted this message|message deleted|'
    r'(?:आपने )?यह (?:मैसेज|संदेश) (?:(?:मिटा|हटा)(?:या गया(?: था| है)?| दिया(?: गया(?: था| है)?)?|या)))[.।]?$',
    caseSensitive: false,
    unicode: true,
  );

  /// Not something a person wrote.
  static final _system = RegExp(
    r'^[^\p{L}\p{M}\p{N}]*(?:missed (?:group )?(?:voice|video) call(?: at \d{1,2}:\d{2}(?:\s*[ap]m)?)?|'
    r'missed call(?: at \d{1,2}:\d{2}(?:\s*[ap]m)?)?|'
    r'incoming (?:group )?(?:voice|video) call(?:…|\.\.\.)?|'
    r'ongoing (?:group )?(?:voice|video) call|'
    r'calling(?:…|\.\.\.)?|ringing(?:…|\.\.\.)?|'
    r'checking for new messages(?:…|\.\.\.)?|'
    r'waiting for this message(?:\. (?:this may take a while|check your phone)\.?)?|'
    r'\d+ new messages?|\d+ messages from \d+ chats|'
    r'you may have new messages\.?|'
    r"backup (?:in progress|paused|complete(?:d)?|failed|couldn't complete)(?:…|\.\.\.|\s*\([^)]*\))?\.?|"
    r'backing up messages(?:…|\.\.\.)?\.?)$',
    caseSensitive: false,
    unicode: true,
  );

  static const _media = {
    '📷': 'photo', '🎥': 'video', '📹': 'video', '🎤': 'voice', '🎙': 'voice', '🎵': 'audio', '📄': 'document', '📍': 'location', '👤': 'contact', //
    '💟': 'sticker', 'GIF': 'gif', '👾': 'gif', '📊': 'poll',
  };

  static final _mediaLabel = RegExp(
    r'^(?:photo|video|voice (?:message|note)|audio|document|location|live location|sticker|gif|contact|poll)?\s*(?:\(?\d{1,2}:\d{2}\)?)?$',
    caseSensitive: false,
  );
  static final _gifDuration = RegExp(r'^(?:\s*\(?\d{1,2}:\d{2}\)?)?$');
  static final _docFile = RegExp(
    r'^(?:[^,;:!?\n]+\.[a-z][a-z0-9]{1,4}(?:\s*\(\d+\s+pages?\))?|document\s*\(\d+\s+pages?\))$',
    caseSensitive: false,
  );
  static final _contactCount = RegExp(r'^(?:.+\s+and\s+)?\d+\s+(?:other\s+)?contacts?$', caseSensitive: false);

  /// What the message holds, or null when it is nothing to keep. A photo's
  /// caption is text; "📷 Photo" is not.
  static ({String text, String? media, bool deleted})? _content(WhatsAppLine l) {
    final text = l.text.trim();
    if (_deleted.hasMatch(text)) return (text: '', media: null, deleted: true);
    if (text.isEmpty && l.mime == null || _system.hasMatch(text)) return null;
    final hasMediaMime = l.mime != null && !l.mime!.startsWith('text/');
    for (final e in _media.entries) {
      if (!text.startsWith(e.key)) continue;
      final rawRest = text.substring(e.key.length).replaceFirst(RegExp('^\uFE0F'), '');
      if (e.key == 'GIF') {
        if (!_gifDuration.hasMatch(rawRest)) continue;
        return (text: '', media: 'gif', deleted: false);
      }
      final rest = rawRest.trim();
      final label = _mediaLabel.hasMatch(rest);
      if (e.value == 'document') {
        if (label || hasMediaMime || _docFile.hasMatch(rest)) return (text: '', media: 'document', deleted: false);
        continue;
      }
      if (e.value == 'contact') {
        if (label || hasMediaMime || _contactCount.hasMatch(rest)) return (text: '', media: 'contact', deleted: false);
        continue;
      }
      return (text: label ? '' : rest, media: e.value, deleted: false);
    }
    return (text: text, media: hasMediaMime ? 'photo' : null, deleted: false);
  }

  // -------------------------------------------------------------- who is who

  static final _groupIds = RegExp(r'@(?:g\.us|broadcast|newsletter)$|^status@', caseSensitive: false);
  static final _personId = RegExp(r'^(\d{8,15})(?:[:.]\d+)?@(?:s\.whatsapp\.net|c\.us)$');

  /// Who the chat is with, or null when nothing of it may be kept.
  ({String externalId, String name, List<String> numbers, bool ambiguous})? _who(WhatsAppNotice n, List<SavedContactInfo> contacts) {
    Null no(void Function() count) {
      count();
      return null;
    }

    if (n.isGroup || _groupIds.hasMatch(n.chatId ?? '')) return no(() => other++);
    final title = n.title.replaceFirst(RegExp(r'\s*\(\d+ (?:new )?messages?\)$', caseSensitive: false), '').replaceAll(RegExp('[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '').trim();
    if (title.isEmpty || title == 'WhatsApp' || title == 'WhatsApp Business') return no(() => other++);
    final id = _personId.firstMatch(n.chatId ?? '')?[1];
    final number = id != null ? '+$id' : (RegExp(r'^\+?[\d\s\-()]{8,}$').hasMatch(title) ? normaliseE164(title) : null);
    if (number != null) {
      final c = contacts.where((c) => c.numbersE164.contains(number)).toList();
      // The same key as when only the name is known, so a contact with two
      // numbers is one chat. Never a Private number: chats under it are dropped.
      final key = c.firstOrNull?.numbersE164.firstWhere((n) => !gate.isPrivate(n), orElse: () => number) ?? number;
      final private = c.where(_isPrivate);
      if (gate.isPrivate(number) || private.isNotEmpty) {
        maybePrivate++;
        for (final x in private) {
          _forget(x.numbersE164.first);
        }
        return _forget(number);
      }
      if (c.any(gate.isMaybePrivate)) return no(() => maybePrivate++);
      return (externalId: key, name: c.firstOrNull?.displayName ?? title, numbers: {number, for (final x in c) ...x.numbersE164}.toList(), ambiguous: false);
    }
    // Only a name. WhatsApp shows the Saved contact's own name.
    final wanted = _nameKey(title);
    final same = [for (final c in contacts) if (_nameKey(c.displayName) == wanted) c];
    // The same name twice, and one of them Private: it could be them.
    if (same.isEmpty) return no(() => notSaved++);
    if (same.any(_maybePrivate)) return no(() => maybePrivate++);
    // One contact saved twice (phone and Google) shares a number.
    final numbers = {...same.first.numbersE164};
    final others = same.skip(1).toList();
    while (true) {
      final i = others.indexWhere((c) => c.numbersE164.any(numbers.contains));
      if (i < 0) break;
      numbers.addAll(others.removeAt(i).numbersE164);
    }
    if (others.isEmpty) return (externalId: same.first.numbersE164.first, name: same.first.displayName, numbers: numbers.toList(), ambiguous: false);
    final key = 'name:${n.chatId ?? wanted}';
    if (gate.isPrivate(chatUserKey(_kind, _account, key))) return null;
    return (externalId: key, name: same.first.displayName, numbers: {for (final c in same) ...c.numbersE164}.toList(), ambiguous: true);
  }

  static String _nameKey(String s) {
    final n = normaliseName(s);
    return n.isEmpty ? s.trim() : n;
  }

  bool _isPrivate(SavedContactInfo c) => gate.isPrivateContact(c.lookupKey);

  /// With only a name, the message may have come from a number they share with
  /// a Private person.
  bool _maybePrivate(SavedContactInfo c) => _isPrivate(c) || c.numbersE164.any(gate.isPrivate);

  Null _forget(String externalId) {
    for (final r in m.db.select('SELECT id FROM chat_person WHERE kind = ? AND external_id = ?', [_kind, externalId])) {
      _drop(r['id'] as int);
    }
    return null;
  }

  void _drop(int chatPersonId) => inTx(m, () {
    final rows = m.db.select('SELECT external_id, person_id FROM chat_person WHERE id = ?', [chatPersonId]);
    if (rows.isEmpty) return;
    final externalId = rows.first['external_id'] as String;
    final personId = rows.first['person_id'] as int?;
    final affected = <int>{
      ?personId,
      for (final r in m.db.select(
        'SELECT DISTINCT person_id FROM overview_line WHERE message_id IN (SELECT id FROM chat_message WHERE chat_person_id = ?)',
        [chatPersonId],
      ))
        r['person_id'] as int,
    };
    m.db.execute(
      'DELETE FROM person_overview WHERE person_id IN ('
      'SELECT person_id FROM overview_line WHERE message_id IN (SELECT id FROM chat_message WHERE chat_person_id = ?) AND by_user = 0)',
      [chatPersonId],
    );
    m.db.execute(
      'DELETE FROM overview_line WHERE message_id IN (SELECT id FROM chat_message WHERE chat_person_id = ?) AND by_user = 0',
      [chatPersonId],
    );
    m.db.execute(
      'UPDATE overview_line SET chat_kind = NULL, message_id = NULL, source_at = NULL, source_quote = NULL '
      'WHERE message_id IN (SELECT id FROM chat_message WHERE chat_person_id = ?) AND by_user = 1',
      [chatPersonId],
    );
    for (final r in m.db.select('SELECT id FROM chat_source WHERE kind = ? AND external_id = ?', [_kind, externalId])) {
      AskHistory(m).forgetChats(sourceId: r['id'] as int);
    }
    _chat.removingFacts('f.chat_person_id = ?', [chatPersonId], () {
      m.db.execute('DELETE FROM chat_source WHERE kind = ? AND external_id = ?', [_kind, externalId]);
      m.db.execute('DELETE FROM chat_person WHERE id = ?', [chatPersonId]);
    });
    if (personId != null &&
        m.db.select('SELECT 1 FROM chat_person WHERE kind = ? AND person_id = ?', [_kind, personId]).isEmpty) {
      affected.addAll(_chat.clearChatOverview(ChatApp.whatsapp, personIds: [personId]));
    }
    affected.forEach(_refresher.refresh);
  });

  /// Null for a chat the User said is nobody they know here.
  int? _savePerson(({String externalId, String name, List<String> numbers, bool ambiguous}) w) {
    final personId = w.ambiguous ? null : _calledPerson(w.numbers);
    m.db.execute(
      'INSERT INTO chat_person(kind, account_id, external_id, display_name, person_id, state, matched_by, updated_at) '
      "VALUES (?1, ?2, ?3, ?4, ?5, CASE WHEN ?5 IS NULL THEN 'open' ELSE 'linked' END, CASE WHEN ?5 IS NULL THEN NULL ELSE 'phone' END, ?6) "
      'ON CONFLICT(kind, account_id, external_id) DO UPDATE SET display_name = excluded.display_name, updated_at = excluded.updated_at, '
      "person_id = CASE WHEN chat_person.state = 'open' THEN excluded.person_id ELSE chat_person.person_id END, "
      "matched_by = CASE WHEN chat_person.state = 'open' THEN excluded.matched_by ELSE chat_person.matched_by END, "
      "state = CASE WHEN chat_person.state = 'open' THEN excluded.state ELSE chat_person.state END",
      [_kind, _account, w.externalId, w.name, personId, clock.nowMs()],
    );
    final row = m.db.select(
      'SELECT id, state FROM chat_person WHERE kind = ? AND account_id = ? AND external_id = ?',
      [_kind, _account, w.externalId],
    ).first;
    return row['state'] == 'no' ? null : row['id'] as int;
  }

  /// The Person with one of [numbers], once the User has talked to them. A
  /// missed call is not a call yet.
  int? _calledPerson(Iterable<String> numbers) {
    final rows = m.db.select(
      'SELECT DISTINCT pp.person_id FROM person_phone pp WHERE pp.e164 IN (SELECT value FROM json_each(?)) '
      "AND EXISTS (SELECT 1 FROM call c WHERE c.person_id = pp.person_id AND c.direction <> 'missed' AND "
      '(c.duration_s > 0 OR EXISTS (SELECT 1 FROM turn t WHERE t.call_id = c.id)))',
      [jsonEncode(numbers.toList())],
    );
    return rows.isEmpty ? null : rows.first['person_id'] as int;
  }

  /// Drops WhatsApp chats whose writer is Private (works even when WhatsApp is
  /// turned off, so Waiting messages of someone made Private do not linger).
  int dropPrivate({List<SavedContactInfo> contacts = const []}) => inTx(m, () {
    var dropped = 0;
    for (final r in m.db.select('SELECT id, external_id, display_name, state FROM chat_person WHERE kind = ?', [_kind])) {
      final id = r['id'] as int, key = r['external_id'] as String;
      final byName = key.startsWith('name:');
      final mine = [
        for (final c in contacts)
          if (byName ? _nameKey(c.displayName) == _nameKey(r['display_name'] as String) : c.numbersE164.contains(key)) c,
      ];
      final linked = r['state'] == 'linked';
      final isPriv = byName
          ? (gate.isPrivate(chatUserKey(_kind, _account, key)) || (!linked && mine.any(_maybePrivate)))
          : (gate.isPrivate(key) || mine.any(_isPrivate));
      if (isPriv) {
        _drop(id);
        dropped++;
      }
    }
    return dropped;
  });

  /// Before every read: Private people's chats go, and Waiting messages of
  /// anyone the User has talked to by now are linked.
  void refreshPeople(List<SavedContactInfo> contacts) => inTx(m, () {
    dropPrivate(contacts: contacts);
    for (final r in m.db.select("SELECT id, external_id FROM chat_person WHERE kind = ? AND state = 'open'", [_kind])) {
      final id = r['id'] as int, key = r['external_id'] as String;
      if (key.startsWith('name:')) continue;
      final mine = [for (final c in contacts) if (c.numbersE164.contains(key)) c];
      if (mine.any(gate.isMaybePrivate)) continue;
      final person = _calledPerson({key, for (final c in mine) ...c.numbersE164});
      if (person != null) {
        m.db.execute(
          "UPDATE chat_person SET person_id = ?, state = 'linked', matched_by = 'phone', updated_at = ? WHERE id = ?",
          [person, clock.nowMs(), id],
        );
      }
    }
  });

  /// Asked only when two Saved contacts have exactly the same name and the
  /// User has talked to at least one of them.
  List<WhatsAppQuestion> questions(List<SavedContactInfo> contacts) => [
    for (final r in m.db.select(
      "SELECT cp.id, cp.display_name, (SELECT count(*) FROM chat_message cm WHERE cm.chat_person_id = cp.id AND cm.state = 'new') AS n "
      "FROM chat_person cp WHERE cp.kind = ? AND cp.state = 'open' AND cp.external_id LIKE 'name:%' ORDER BY cp.display_name",
      [_kind],
    ))
      if (_sameName(r['display_name'] as String, contacts) case final found when found.isNotEmpty && (r['n'] as int) > 0)
        WhatsAppQuestion(chatPersonId: r['id'] as int, name: r['display_name'] as String, messages: r['n'] as int, candidates: found),
  ];

  List<({int id, String name, String? number})> _sameName(String name, List<SavedContactInfo> contacts) {
    final out = <int, ({int id, String name, String? number})>{};
    for (final c in contacts) {
      if (_nameKey(c.displayName) != _nameKey(name)) continue;
      if (_calledPerson(c.numbersE164) case final id?) out[id] = (id: id, name: c.displayName, number: c.numbersE164.firstOrNull);
    }
    return out.values.toList();
  }

  /// The User's answer; null when it is none of them. Then the messages go,
  /// and later ones from that chat are not kept.
  void answer(int chatPersonId, int? personId) => inTx(m, () {
    if (personId == null) {
      m.db.execute("UPDATE chat_person SET state = 'no', matched_by = 'user', updated_at = ? WHERE id = ?", [clock.nowMs(), chatPersonId]);
      m.db.execute('DELETE FROM chat_message WHERE chat_person_id = ?', [chatPersonId]);
      return;
    }
    m.db.execute(
      "UPDATE chat_person SET person_id = ?, state = 'linked', matched_by = 'user', updated_at = ? WHERE id = ?",
      [personId, clock.nowMs(), chatPersonId],
    );
  });

  // -------------------------------------------------------------- reading

  /// Chats with new messages from People the User has talked to.
  List<WhatsAppChat> chatsToRead({int? personId}) => [
    for (final r in m.db.select(
      'SELECT cm.source_id, cm.chat_person_id, cp.person_id, cp.display_name, max(cm.urgent) AS urgent FROM chat_message cm '
      "JOIN chat_person cp ON cp.id = cm.chat_person_id WHERE cp.kind = ?1 AND cm.state = 'new' AND cp.state = 'linked' "
      'AND cp.person_id IS NOT NULL AND (?2 IS NULL OR cp.person_id = ?2) GROUP BY cm.source_id ORDER BY min(cm.sent_at)',
      [_kind, personId],
    ))
      WhatsAppChat(
        sourceId: r['source_id'] as int,
        chatPersonId: r['chat_person_id'] as int,
        personId: r['person_id'] as int,
        name: r['display_name'] as String,
        urgent: r['urgent'] == 1,
      ),
  ];

  /// Messages waiting because the User has not talked to the writer yet.
  int get waitingCount => m.db.select(
    "SELECT count(*) AS n FROM chat_message cm JOIN chat_person cp ON cp.id = cm.chat_person_id WHERE cp.kind = ? AND cp.state = 'open'",
    [_kind],
  ).first['n'] as int;

  /// The kept messages of one chat with words in them, oldest first.
  List<WhatsAppMessage> messages(int sourceId) => _messages('source_id = ?', [sourceId]);

  List<WhatsAppMessage> _messages(String where, List<Object?> args) => [
    for (final r in m.db.select("SELECT * FROM chat_message WHERE $where AND text <> '' ORDER BY sent_at, id", args))
      WhatsAppMessage(
        id: r['id'] as int,
        externalId: r['external_id'] as String,
        sentAtMs: r['sent_at'] as int,
        byUser: r['by_user'] == 1,
        text: r['text'] as String,
        isNew: r['state'] == 'new',
        edited: r['edited_at'] as int?,
        media: r['media'] as String?,
      ),
  ];

  /// Read by the AI. An edit that came in meanwhile stays new.
  void markRead(Iterable<WhatsAppMessage> read) => inTx(m, () {
    for (final r in read) {
      m.db.execute("UPDATE chat_message SET state = 'read' WHERE id = ? AND state = 'new' AND edited_at IS ?", [r.id, r.edited]);
    }
  });

  /// Deletes messages after 30 days, and chats with nothing left. Overviews,
  /// Promises and their quotes stay.
  int sweep() => inTx(m, () {
    final cutoff = clock.nowMs() - keepMessages.inMilliseconds;
    // Clear message_id on Overview lines whose message is leaving, so a
    // reused SQLite rowid cannot match them later.
    m.db.execute(
      'UPDATE overview_line SET message_id = NULL WHERE message_id IN (SELECT id FROM chat_message WHERE sent_at < ?)',
      [cutoff],
    );
    m.db.execute('DELETE FROM chat_message WHERE sent_at < ?', [cutoff]);
    final n = m.db.updatedRows;
    for (final r in m.db.select(
      "SELECT cp.id FROM chat_person cp WHERE cp.kind = ? AND cp.state = 'open' AND NOT EXISTS (SELECT 1 FROM chat_message cm WHERE cm.chat_person_id = cp.id) "
      'AND NOT EXISTS (SELECT 1 FROM chat_fact f WHERE f.chat_person_id = cp.id)',
      [_kind],
    )) {
      _drop(r['id'] as int);
    }
    return n;
  });

  void refresh(int personId) => inTx(m, () => _refresher.refresh(personId));
}

// ---------------------------------------------------------------- plain rules

const _chatter = {
  'ok', 'okay', 'okk', 'okkk', 'k', 'kk', 'hmm', 'hmmm', 'hm', 'hn', 'haan', 'han', 'ha', 'haa', 'haanji', 'ji', 'jee', 'yes', 'yess', 'yep', 'yeah', 'no', 'nope', //
  'nahi', 'nahin', 'nhi', 'thanks', 'thank', 'thankyou', 'thnx', 'thx', 'ty', 'you', 'u', 'so', 'much', 'very', 'welcome', 'shukriya', 'dhanyavaad', 'dhanyawad', //
  'hi', 'hii', 'hiii', 'hello', 'hey', 'helo', 'hlo', 'bye', 'byee', 'gm', 'gn', 'good', 'morning', 'night', 'evening', 'afternoon', 'shubh', 'prabhat', 'ratri', //
  'namaste', 'namaskar', 'pranam', 'ram', 'jai', 'shree', 'shri', 'krishna', 'radhe', 'happy', 'birthday', 'anniversary', 'diwali', 'holi', 'eid', 'mubarak', 'new', 'year', //
  'nice', 'great', 'super', 'cool', 'wow', 'lol', 'haha', 'hahaha', 'hehe', 'theek', 'thik', 'thk', 'tk', 'hai', 'h', 'acha', 'accha', 'achha', 'sahi', 'badhiya', 'done', //
  'sir', 'madam', 'maam', 'bhai', 'bhaiya', 'bro', 'dear', 'sure', 'fine', 'to', 'all', 'and', 'the', 'a', 'have', 'day', 'tc', 'take', 'care', 'np', 'sorry', 'oh', 'ohh', //
  'arre', 'arey', 'are', 'oye', 'kya', 'haal', 'kaise', 'ho', 'how', 'aap', 'tum', 'जी', 'हां', 'हाँ', 'ठीक', 'है', 'नमस्ते', 'धन्यवाद', 'अच्छा', 'शुक्रिया', 'सुप्रभात', 'शुभ', //
};

/// "ok", "good morning", a lone emoji: never sent to the AI. A yes with an
/// amount or a date in it is not small talk.
bool isSmallTalk(String text) {
  if (isUrgent(text)) return false;
  final words = normaliseName(text).split(' ').where((w) => w.isNotEmpty).toList();
  return words.length <= 8 && words.every(_chatter.contains);
}

/// Has an amount or a date, so it is read within about a minute.
bool isUrgent(String text) {
  final words = normaliseName(asciiDigits(text)).split(' ');
  const greeting = {'morning', 'evening', 'day', 'raat', 'subah', 'shaam', 'sham', 'din', 'may'};
  return words.any(
    (w) => RegExp(r'\d').hasMatch(w) || (isDayWord(w) && !greeting.contains(w)) || (isAmountWord(w) && !_notAmounts.contains(w)),
  );
}

/// Number words that are everyday words first.
const _notAmounts = {'do', 'k', 'aur', 'and', 'sath', 'saath', 'one', 'cr', 'char', 'tin', 'teen'};
