/// Draft cards from create_task, add_event and draft_message, and the
/// confirm-time re-check (FINAL_PLAN 5.2). Nothing here sends, writes a Task
/// or touches the calendar: the app acts only after the User taps Confirm and
/// [DraftConfirmer.recheck] passes.
library;

import '../memory/database.dart';
import '../memory/values.dart' show istIsoDate;
import '../ports/ports.dart';

sealed class DraftCard {
  const DraftCard();
  String get type;
  Map<String, Object?> toJson();

  /// What the model sees in the tool result (no phone numbers).
  Map<String, Object?> toToolJson() => toJson();
}

/// A Task for a Promise the User owes.
class TaskDraft extends DraftCard {
  const TaskDraft({required this.promiseId, required this.title, this.dueAt, this.existingTaskId, required this.personName});
  final int promiseId;
  final String title;
  final int? dueAt;

  /// Ingestion already made a draft Task for this Promise.
  final int? existingTaskId;
  final String personName;

  @override
  String get type => 'task';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'promise_id': promiseId,
        'title': title,
        if (dueAt != null) 'due_at': dueAt,
        if (dueAt != null) 'due_date': istIsoDate(dueAt!),
        if (existingTaskId != null) 'task_id': existingTaskId,
        'person': personName,
      };
}

/// A calendar event for a Task (opened as a prefilled calendar intent).
class EventDraft extends DraftCard {
  const EventDraft({required this.taskId, required this.title, required this.startAt, required this.endAt});
  final int taskId;
  final String title;
  final int startAt;
  final int endAt;

  @override
  String get type => 'event';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'task_id': taskId,
        'title': title,
        'start_at': startAt,
        'end_at': endAt,
        'start': DateTime.fromMillisecondsSinceEpoch(startAt).toIso8601String(),
        'end': DateTime.fromMillisecondsSinceEpoch(endAt).toIso8601String(),
      };
}

enum MessageChannel {
  whatsapp,
  sms;

  static MessageChannel? tryParse(Object? v) => switch ('$v'.toLowerCase()) {
        'whatsapp' => whatsapp,
        'sms' => sms,
        _ => null,
      };
}

/// An editable WhatsApp or SMS message.
class MessageDraft extends DraftCard {
  const MessageDraft({
    required this.personId,
    required this.personName,
    required this.channel,
    required this.body,
    required this.passageIds,
    required this.e164AtDraft,
  });
  final int personId;
  final String personName;
  final MessageChannel channel;
  final String body;
  final List<int> passageIds;

  /// The number when the draft was made; re-read at Confirm.
  final String e164AtDraft;

  @override
  String get type => 'message';

  @override
  Map<String, Object?> toJson() => {
        'type': type,
        'person_id': personId,
        'person': personName,
        'channel': channel.name,
        'body': body,
        'passage_ids': passageIds,
        'e164': e164AtDraft,
      };

  @override
  Map<String, Object?> toToolJson() => {...toJson()}..remove('e164');
}

/// The result of re-checking a draft at Confirm.
class ConfirmCheck {
  const ConfirmCheck._(this.ok, this.problem, this.payload);
  const ConfirmCheck.ok(Map<String, Object?> payload) : this._(true, null, payload);
  const ConfirmCheck.blocked(String problem) : this._(false, problem, null);

  final bool ok;

  /// Plain words for the User when blocked.
  final String? problem;

  /// What the app acts on, read fresh from Memory:
  /// - task: `{promise_id, task_id?, title, due_at?}` (the app writes the Task)
  /// - event: `{task_id, title, start_at, end_at}` (calendar intent)
  /// - message: `{channel, e164, digits, body}` (wa.me link or sms: link)
  final Map<String, Object?>? payload;
}

class DraftConfirmer {
  DraftConfirmer(this.db, {this.clock = const SystemClock()});
  final MemoryDatabase db;
  final Clock clock;

  static const maxMessageLength = 1000;

  /// Re-reads the recipient and content. [editedBody] / [editedTitle] are
  /// the User's edits in the card.
  ConfirmCheck recheck(DraftCard card, {String? editedBody, String? editedTitle}) => switch (card) {
        TaskDraft c => _task(c, editedTitle),
        EventDraft c => _event(c, editedTitle),
        MessageDraft c => _message(c, editedBody),
      };

  ConfirmCheck _task(TaskDraft c, String? editedTitle) {
    final p = db.db.select('SELECT owed_by, status FROM promise WHERE id = ?', [c.promiseId]).firstOrNull;
    if (p == null) return const ConfirmCheck.blocked('This Promise was deleted.');
    if (p['owed_by'] != 'user') return const ConfirmCheck.blocked('Only Promises you owe can become Tasks.');
    if (p['status'] != 'open') return const ConfirmCheck.blocked('This Promise is no longer open.');
    final title = (editedTitle ?? c.title).trim();
    if (title.isEmpty) return const ConfirmCheck.blocked('Add a title first.');
    final task = db.db.select('SELECT id FROM task WHERE promise_id = ?', [c.promiseId]).firstOrNull;
    return ConfirmCheck.ok({
      'promise_id': c.promiseId,
      if (task != null) 'task_id': task['id'],
      'title': title,
      if (c.dueAt != null) 'due_at': c.dueAt,
    });
  }

  ConfirmCheck _event(EventDraft c, String? editedTitle) {
    final t = db.db.select(
      'SELECT t.title, t.state, p.owed_by, p.status FROM task t JOIN promise p ON p.id = t.promise_id WHERE t.id = ?',
      [c.taskId],
    ).firstOrNull;
    if (t == null) return const ConfirmCheck.blocked('This Task was deleted.');
    if (t['owed_by'] != 'user') return const ConfirmCheck.blocked('Only Promises you owe can go to your calendar.');
    // Done since the draft was made: nothing left to schedule.
    if (t['status'] != 'open' || t['state'] == 'done') return const ConfirmCheck.blocked('This Promise is no longer open.');
    if (c.endAt <= c.startAt) return const ConfirmCheck.blocked('The end time must be after the start.');
    final title = (editedTitle ?? c.title).trim();
    return ConfirmCheck.ok({
      'task_id': c.taskId,
      'title': title.isEmpty ? t['title'] : title,
      'start_at': c.startAt,
      'end_at': c.endAt,
    });
  }

  ConfirmCheck _message(MessageDraft c, String? editedBody) {
    final person = db.db.select('SELECT id FROM person WHERE id = ?', [c.personId]).firstOrNull;
    if (person == null) return const ConfirmCheck.blocked('This person is no longer in Memory.');
    final phones = [
      for (final r in db.db.select('SELECT e164 FROM person_phone WHERE person_id = ? ORDER BY e164', [c.personId]))
        r['e164'] as String
    ];
    if (phones.isEmpty) return const ConfirmCheck.blocked('No number for this person.');
    if (!phones.contains(c.e164AtDraft)) {
      return const ConfirmCheck.blocked('Their number changed. Check it before sending.');
    }
    final body = (editedBody ?? c.body).trim();
    if (body.isEmpty) return const ConfirmCheck.blocked('The message is empty.');
    if (body.length > maxMessageLength) return const ConfirmCheck.blocked('The message is too long.');
    return ConfirmCheck.ok({
      'channel': c.channel.name,
      'e164': c.e164AtDraft,
      'digits': c.e164AtDraft.replaceAll(RegExp(r'\D'), ''),
      'body': body,
    });
  }
}
