/// The Ask agent's tools (FINAL_PLAN 5.2), with JSON-schema parameters in
/// the OpenAI function format.
///
/// Tool results are data: they go back to the model as JSON strings, and
/// nothing inside them can add, remove or change a tool
/// ([AskTools.definitions] and [AskTools.withMessages] are fixed).
/// create_task, add_event and draft_message only return draft cards.
/// check_calendar only reads: busy times go to the model, event titles stay
/// on the phone. Chat messages go to it with names and numbers hidden.
library;

import 'dart:convert';

import '../calendar/device_calendar.dart';
import '../calendar/slots.dart' show checkSlot, clockLabel, freeRanges;
import '../chat/chat_search.dart';
import '../chat/chat_store.dart';
import '../chat/overview.dart' show hiddenNames;
import '../chat/settle.dart' show DealRef;
import '../chat/stand_ins.dart';
import '../memory/ask_history.dart' show evidenceOwners, noteEvidence;
import '../memory/database.dart';
import '../memory/values.dart' show formatDayWithWeekday, istIsoDate, istOffset, istWallClock;
import '../ports/ports.dart';
import '../retrieval/call_search.dart';
import '../retrieval/models.dart';
import 'drafts.dart';
import 'guardrails.dart' show numberReadingsIn, numbersIn;
import 'scope.dart' show asksWhatIsOwed, hasCode;

/// What one Ask turn has seen. Citations are checked against it.
class TurnContext {
  TurnContext({
    required this.question,
    this.personId,
    this.mayDraft = true,
    this.heard = false,
    this.earlier = const [],
  });
  final String question;
  final int? personId;

  /// The User asked for something to be drafted. Without it a draft comes
  /// from the model, or from words in a call: then only one that follows up a
  /// Promise read in this turn is taken ([promises]).
  final bool mayDraft;

  /// The question is the Other party's words on a live call: no drafts at all.
  final bool heard;

  /// Promises read in this turn, with their Person.
  final Map<int, int> promises = {};

  /// Earlier questions and answers of the session: their numbers may be used
  /// in a draft too.
  final List<String> earlier;

  /// Tool calls run since the model last replied.
  int callsThisRound = 0;
  void newRound() => callsThisRound = 0;

  /// What each call returned, by name and arguments: the same call again gets
  /// the same answer without reading (or drafting) twice.
  final Map<String, ToolOutcome> done = {};

  /// Passage ids that appeared in this turn's tool results.
  final Set<int> passageIds = {};

  /// Note section ids that appeared in this turn's tool results.
  final Set<int> noteSectionIds = {};

  /// Chat message keys (`m:ID`, `f:ID`) that appeared in this turn's tool results.
  final Set<String> chatKeys = {};

  /// Hides who messages are about before the AI reads them. Null: this turn
  /// has no messages to search.
  StandIns? standIns;

  /// Every Person a tool returned during this turn (a hit's, a contact, a
  /// Promise's, a call's, a clip's, a Note's, a draft's), so the stored turn
  /// is found when any of them is erased ([AskAnswer.evidencePeople]).
  final Set<int> personIds = {};

  /// search_calls hits in first-seen order (the source cards).
  final List<PassageHit> hits = [];
  final List<DraftCard> drafts = [];
  bool offline = false;

  /// check_calendar results, with event titles (never sent to the model).
  final List<CalendarCheck> calendarChecks = [];

  /// "16:30" clock times the calendar tools returned: an answer may state them.
  Set<String> get calendarTimes => {
        for (final c in calendarChecks) ...c.clockTimes,
      };

  void addHits(Iterable<PassageHit> hs) {
    for (final h in hs) {
      passageIds.add(h.passageId);
      personIds.add(h.personId);
      for (final n in h.neighbours) {
        passageIds.add(n.passageId);
      }
      if (!hits.any((x) => x.passageId == h.passageId)) hits.add(h);
    }
  }
}

/// One check_calendar call: the range asked and what the calendar holds.
class CalendarCheck {
  const CalendarCheck({required this.fromMs, required this.toMs, required this.allowed, this.busy = const []});
  final int fromMs;
  final int toMs;

  /// False when CallSathi may not read the calendar.
  final bool allowed;
  final List<BusyBlock> busy;

  List<BusyBlock> get timed => [for (final b in busy) if (!b.allDay) b];

  Set<String> get clockTimes => {
        clockLabel(fromMs),
        clockLabel(toMs),
        for (final b in timed) ...[clockLabel(b.startMs), clockLabel(b.endMs)],
      };

  /// The answer, made from the calendar alone (no model words):
  /// "Fri 18 Dec, 12:00 to 17:00: busy 14:00 to 15:00 (Site visit). Free 12:00 to 14:00 and 15:00 to 17:00."
  /// Without [titles] the event names are left out, so the model may see it.
  String answer({bool titles = true}) {
    if (!allowed) {
      return "CallSathi can't read your calendar yet. Allow Calendar in Settings and ask again.";
    }
    final fromDay = formatDayWithWeekday(fromMs);
    final oneDay = toMs - fromMs <= Duration.millisecondsPerDay &&
        fromDay == formatDayWithWeekday(toMs - 1);
    final endsAtMidnight = oneDay && formatDayWithWeekday(toMs) != fromDay;
    // A range inside one day can end as the day does: "midnight", not the
    // next day's "00:00". A whole day is named by its date alone.
    String at(int ms) => oneDay
        ? (ms == toMs && endsAtMidnight ? 'midnight' : clockLabel(ms))
        : '${formatDayWithWeekday(ms)} ${clockLabel(ms)}';
    final wholeDay = toMs - fromMs == Duration.millisecondsPerDay;
    final range = oneDay
        ? '$fromDay${wholeDay ? '' : ', ${at(fromMs)} to ${at(toMs)}'}'
        : '${at(fromMs)} to ${at(toMs)}';
    final inRange = [for (final b in timed) if (b.overlaps(fromMs, toMs)) b];
    if (inRange.isEmpty) return "$range: you're free.";
    String clip(int ms) => at(ms < fromMs ? fromMs : (ms > toMs ? toMs : ms));
    final busyText = [
      for (final b in inRange)
        '${clip(b.startMs)} to ${clip(b.endMs)}${!titles || b.title == null || b.title!.trim().isEmpty ? '' : ' (${b.title!.trim()})'}',
    ].join(', ');
    final free = freeRanges(inRange, fromMs, toMs).where((r) => r.$2 - r.$1 >= Duration.millisecondsPerMinute * 15);
    final freeText = free.isEmpty ? 'No free time in it.' : 'Free ${[for (final r in free) '${at(r.$1)} to ${at(r.$2)}'].join(' and ')}.';
    return '$range: busy $busyText. $freeText';
  }
}

class ToolOutcome {
  const ToolOutcome(this.result, {required this.label, this.count})
      : isError = false,
        error = null;
  const ToolOutcome.error(String this.error, {required this.label})
      : result = const {},
        count = null,
        isError = true;

  final Map<String, Object?> result;

  /// The finished step label: "Searching calls: 'tile quote', 3 found".
  final String label;
  final int? count;
  final bool isError;
  final String? error;

  /// The tool message content sent back to the model.
  String get content => jsonEncode(isError ? {'error': error} : result);
}

/// Thrown by argument parsing; reported to the model as a tool error.
class ToolArgumentError implements Exception {
  ToolArgumentError(this.message);
  final String message;
  @override
  String toString() => message;
}

class AskTools {
  AskTools({required this.db, required this.search, this.clock = const SystemClock(), this.calendar, this.contacts});

  final MemoryDatabase db;
  final CallSearch search;
  final Clock clock;

  /// The phone's calendar, for check_calendar and add_event's free or busy.
  /// Null: check_calendar says the calendar cannot be read.
  final DeviceCalendar? calendar;

  /// The Saved contacts: names to hide in messages. Null, or none (Contacts
  /// not allowed): messages are not searched.
  final Future<List<SavedContactInfo>> Function()? contacts;

  late final ChatSearch _chats = ChatSearch(db);

  /// For one turn. Null when there are no messages to search, or no names to
  /// hide them with.
  Future<StandIns?> standIns() async {
    if (contacts == null || !_chats.hasAny) return null;
    try {
      final saved = await contacts!();
      return saved.isEmpty ? null : StandIns(names: hiddenNames(db, saved));
    } on Object {
      return null;
    }
  }

  /// check_calendar reads at most this far.
  static const maxCalendarRange = Duration(days: 14);

  /// get_last_calls returns at most this many calls, and this many Passages
  /// of each.
  static const maxLastCalls = 3;
  static const maxLastCallPassages = 40;

  /// Tool calls run from one reply of the model.
  static const maxCallsPerRound = 6;

  /// The longest result sent back, about 6,000 tokens. Longer ones are cut to
  /// whole items ([_fit]).
  static const maxResultChars = 24000;

  static const _drafting = {'create_task', 'add_event', 'draft_message'};

  static const names = [
    'search_calls',
    'get_contact',
    'get_promises',
    'get_call',
    'get_last_calls',
    'get_clip',
    'search_notes',
    'create_task',
    'add_event',
    'draft_message',
    'check_calendar',
  ];

  /// The fixed tool list sent on every round.
  static final List<Map<String, dynamic>> definitions = List.unmodifiable([
    _fn('search_calls', 'Hybrid keyword and meaning search over call Passages. Write the query in English.', {
      'query': {'type': 'string', 'description': 'English search words, e.g. "price quote rate"'},
      'person_id': {'type': 'integer', 'description': 'Only this Person (resolve with get_contact first)'},
      'role': {'type': 'string', 'description': 'Only People with this role or alias, e.g. "plumber"'},
      'date_from': {'type': 'string', 'description': 'Only calls made on or after this day, YYYY-MM-DD. Not the day of something they talked about'},
      'date_to': {'type': 'string', 'description': 'Only calls made on or before this day, YYYY-MM-DD'},
      'has_kind': {'type': 'string', 'enum': entityKinds, 'description': 'Only calls that mention this kind of detail'},
      'k': {'type': 'integer', 'minimum': 1, 'maximum': SearchRequest.maxK, 'description': 'Results, default 8'},
    }, required: ['query']),
    _fn('get_contact', 'Find up to 5 People by id, name or role, or phone number.', {
      'person_id': {'type': 'integer'},
      'name_or_role': {'type': 'string', 'description': 'e.g. "Raju", "tiles", "mailman"'},
      'number': {'type': 'string'},
    }),
    _fn('get_promises', 'List Promises (who owes what to whom, and when).', {
      'person_id': {'type': 'integer'},
      'owed_by': {'type': 'string', 'enum': ['user', 'other']},
      'status': {'type': 'string', 'enum': ['open', 'done', 'cancelled', 'any'], 'description': 'Default open'},
      'due_before': {'type': 'string', 'description': 'YYYY-MM-DD inclusive, or +Nd from today'},
    }),
    _fn('get_call', 'Read one call: its summary and all Passages.', {
      'call_id': {'type': 'integer'},
    }, required: ['call_id']),
    _fn(
        'get_last_calls',
        'The latest call(s) with one Person, found by name, role or id: date, summary and every line with who said it '
            '(speaker "user" is the User, "other" is the Person). Use it for "what did X say", "last call", "last time". '
            'No get_contact needed first.',
        {
          'person_id': {'type': 'integer'},
          'name_or_role': {'type': 'string', 'description': 'e.g. "Mom", "Raju", "plumber"'},
          'count': {'type': 'integer', 'minimum': 1, 'maximum': maxLastCalls, 'description': 'Calls, newest first, default 1'},
        }),
    _fn('get_clip', 'Whether a Passage still has audio, and its time range. Audio never leaves the phone.', {
      'passage_id': {'type': 'integer'},
    }, required: ['passage_id']),
    _fn('search_notes', "Search the User's Notes.", {
      'query': {'type': 'string'},
      'person_id': {'type': 'integer'},
    }, required: ['query']),
    _fn('create_task', 'Draft a Task for a Promise the User owes. Returns a draft card the User confirms.', {
      'promise_id': {'type': 'integer'},
      'title': {'type': 'string'},
      'due_at': {'type': 'string', 'description': 'YYYY-MM-DD or ISO date-time'},
    }, required: ['promise_id']),
    _fn('add_event', 'Draft a calendar event for a Task. Returns a preview card the User confirms.', {
      'task_id': {'type': 'integer'},
      'start_at': {'type': 'string', 'description': 'ISO date-time'},
      'end_at': {'type': 'string', 'description': 'ISO date-time, default 30 minutes after start'},
    }, required: ['task_id', 'start_at']),
    _fn('draft_message', 'Draft a WhatsApp or SMS message to a Person. Returns an editable card the User confirms.', {
      'person_id': {'type': 'integer'},
      'passage_ids': {'type': 'array', 'items': {'type': 'integer'}, 'description': 'Passages the message is about'},
      'channel': {'type': 'string', 'enum': ['whatsapp', 'sms']},
      'body_en': {'type': 'string'},
    }, required: ['person_id', 'channel', 'body_en']),
    _fn(
        'check_calendar',
        "Read-only: the User's busy times in their phone calendar between start and end (India time), and the free "
            'stretches. Use it for "Am I free Friday afternoon?". Answer only with these times.',
        {
          'start': {'type': 'string', 'description': 'ISO date-time or YYYY-MM-DD, India time'},
          'end': {'type': 'string', 'description': 'ISO date-time or YYYY-MM-DD (whole day), at most 14 days after start'},
        },
        required: ['start', 'end']),
  ]);

  static const messagesTool = 'search_messages';

  /// search_messages, sent when there are messages.
  static final Map<String, dynamic> messagesDefinition = Map.unmodifiable(_fn(
        messagesTool,
        "Read the User's chat messages (WhatsApp of the last 30 days, Slack) with one Person, or search all of them. "
            'Returns the best matches and the newest, oldest first. Messages can be in Hindi or mixed.',
        {
          'query': {'type': 'string', 'description': 'Search words. Leave out to read the newest'},
          'person_id': {'type': 'integer'},
          'name_or_role': {'type': 'string', 'description': 'e.g. "Amit", "plumber"'},
          'date_from': {'type': 'string', 'description': 'YYYY-MM-DD, inclusive'},
          'date_to': {'type': 'string', 'description': 'YYYY-MM-DD, inclusive'},
        }));

  /// [definitions] and search_messages.
  static final List<Map<String, dynamic>> withMessages = List.unmodifiable([...definitions, messagesDefinition]);

  /// Without the tools that draft: for words heard on a call.
  static final List<Map<String, dynamic>> readOnlyDefinitions =
      List.unmodifiable([for (final d in definitions) if (!_drafting.contains((d['function'] as Map)['name'])) d]);

  static Map<String, dynamic> _fn(String name, String description, Map<String, dynamic> props,
          {List<String> required = const []}) =>
      {
        'type': 'function',
        'function': {
          'name': name,
          'description': description,
          'parameters': {
            'type': 'object',
            'properties': props,
            if (required.isNotEmpty) 'required': required,
            'additionalProperties': false,
          },
        },
      };

  /// "Searching calls: 'tile quote'" (before the result is known).
  static String startLabel(String name, Map<String, dynamic>? args) {
    final a = args ?? const {};
    return switch (name) {
      'search_calls' => "Searching calls: '${_short(a['query'])}'",
      'get_contact' => a['name_or_role'] != null
          ? "Finding person: '${_short(a['name_or_role'])}'"
          : (a['number'] != null ? 'Finding person by number' : 'Reading person'),
      'get_promises' => 'Checking Promises',
      'get_call' => 'Reading call',
      'get_last_calls' => a['name_or_role'] != null
          ? "Reading the last call: '${_short(a['name_or_role'])}'"
          : 'Reading the last call',
      'get_clip' => 'Checking audio',
      'search_notes' => "Searching notes: '${_short(a['query'])}'",
      'create_task' => 'Drafting a Task',
      'add_event' => 'Drafting a calendar event',
      'draft_message' => 'Drafting a message',
      'check_calendar' => 'Checking your calendar',
      messagesTool => a['name_or_role'] != null
          ? "Reading messages: '${_short(a['name_or_role'])}'"
          : (a['query'] != null ? "Searching messages: '${_short(a['query'])}'" : 'Reading messages'),
      _ => 'Unknown tool',
    };
  }

  /// Search words in step labels and logs: long digit runs (phone numbers,
  /// codes) are hidden, and the text is cut to 40 characters.
  static String _short(Object? v) {
    var s = '${v ?? ''}'.replaceAll(RegExp(r'\d{6,}'), '...').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.length > 40) s = '${s.substring(0, 40)}...';
    return s;
  }

  /// Runs one tool call. Never throws: problems come back as tool errors.
  Future<ToolOutcome> run(String name, String argumentsJson, TurnContext ctx) async {
    Map<String, dynamic> args;
    final String start;
    String? embeddingQuery;
    try {
      final decoded = argumentsJson.trim().isEmpty ? <String, dynamic>{} : jsonDecode(argumentsJson);
      if (decoded is! Map) throw const FormatException('arguments must be a JSON object');
      args = decoded.cast<String, dynamic>();
      start = startLabel(name, args);
      if (ctx.standIns case final s?) {
        if (args['query'] case final String query when StandIns.isIn(query)) {
          embeddingQuery = StandIns.withoutStandIns(query);
        }
        args = _restored(args, s) as Map<String, dynamic>;
      }
    } on FormatException catch (e) {
      return ToolOutcome.error('invalid arguments: ${e.message}', label: '${startLabel(name, null)}: invalid arguments');
    }
    if (!names.contains(name) && !(name == messagesTool && ctx.standIns != null)) {
      return ToolOutcome.error('unknown tool "${name.length > 40 ? '${name.substring(0, 40)}...' : name}"', label: 'Unknown tool');
    }
    if (_drafting.contains(name) && !_draftAllowed(name, args, ctx)) {
      return ToolOutcome.error('refused: the User did not ask for a draft. Answer the question.', label: '$start: not asked for');
    }
    final key = '$name ${jsonEncode(args)}';
    if (ctx.done[key] case final before?) return before;
    if (++ctx.callsThisRound > maxCallsPerRound) {
      return ToolOutcome.error('too many calls at once, at most $maxCallsPerRound', label: '$start: too many at once');
    }
    final out = _fit(
      await _run(name, args, ctx, start, embeddingQuery: embeddingQuery),
      oneCall: name == 'get_call' || name == 'get_last_calls',
    );
    if (!out.isError) ctx.done[key] = out;
    return out;
  }

  static bool _draftAllowed(String name, Map<String, dynamic> args, TurnContext ctx) {
    if (ctx.heard) return false;
    if (ctx.mayDraft) return true;
    // Not asked for in so many words: only a follow-up on a Promise, to that
    // Person, when the question itself is about what is owed.
    if (!asksWhatIsOwed(ctx.question)) return false;
    try {
      return switch (name) {
        'create_task' => ctx.promises.containsKey(_int(args, 'promise_id')),
        'draft_message' => ctx.promises.containsValue(_int(args, 'person_id')),
        _ => false,
      };
    } on ToolArgumentError {
      return false;
    }
  }

  static const _middleCut = 'The middle of this call is left out. Use search_calls before you say something was not said.';

  /// A long call keeps its start and its end, where things are agreed.
  static List<T> _startAndEnd<T>(List<T> passages, int max) =>
      passages.length <= max ? passages : [...passages.take(max ~/ 2), ...passages.skip(passages.length - max ~/ 2)];

  /// [out] with its longest list cut until it fits. The model is told. With
  /// [oneCall], a call's Passages are cut from the middle.
  static ToolOutcome _fit(ToolOutcome out, {required bool oneCall}) {
    if (out.isError || out.content.length <= maxResultChars) return out;
    final cut = {...out.result, 'cut': 'Too long to show all of it. Ask for one call or one Person.'};
    List<Object?>? longest(Object? v) {
      List<Object?>? best;
      void walk(Object? x) {
        if (x is Map) x.values.forEach(walk);
        if (x is! List) return;
        if (best == null || jsonEncode(x).length > jsonEncode(best).length) best = x;
      }

      walk(v);
      // A single long call inside the list of calls: cut its Passages.
      if (best case [final Object one]) return longest(one) ?? best;
      return best;
    }

    final copy = jsonDecode(jsonEncode(cut)) as Map<String, Object?>;
    while (jsonEncode(copy).length > maxResultChars) {
      final list = longest(copy);
      if (list == null || list.isEmpty) break;
      final drop = (list.length / 4).ceil();
      if (oneCall && list.first is Map && (list.first! as Map).containsKey('passage_id')) {
        copy['cut'] = '${cut['cut']} $_middleCut';
        final from = (list.length - drop + 1) ~/ 2;
        list.removeRange(from, from + drop);
      } else {
        list.length -= drop;
      }
    }
    if (jsonEncode(copy).length > maxResultChars) {
      return ToolOutcome.error('that is too long to read', label: out.label);
    }
    return ToolOutcome(copy, label: out.label, count: out.count);
  }

  Future<ToolOutcome> _run(
    String name,
    Map<String, dynamic> args,
    TurnContext ctx,
    String start, {
    required String? embeddingQuery,
  }) async {
    try {
      return switch (name) {
        'search_calls' => await _searchCalls(args, ctx, start, embeddingQuery),
        'get_contact' => _getContact(args, ctx, start),
        'get_promises' => _getPromises(args, ctx, start),
        'get_call' => _getCall(args, ctx, start),
        'get_last_calls' => _getLastCalls(args, ctx, start),
        'get_clip' => _getClip(args, ctx, start),
        'search_notes' => await _searchNotes(args, ctx, start, embeddingQuery),
        'create_task' => _createTask(args, ctx, start),
        'add_event' => await _addEvent(args, ctx, start),
        'draft_message' => _draftMessage(args, ctx, start),
        'check_calendar' => await _checkCalendar(args, ctx, start),
        messagesTool => _searchMessages(args, ctx, start),
        _ => ToolOutcome.error('unknown tool "$name"', label: 'Unknown tool'),
      };
    } on ToolArgumentError catch (e) {
      return ToolOutcome.error('invalid arguments: ${e.message}', label: '$start: invalid arguments');
    } on Exception {
      // A database or calendar error ends this call, not the answer. Its text
      // can quote a row, so it goes nowhere.
      return ToolOutcome.error('that did not work', label: '$start: did not work');
    }
  }

  // -------------------------------------------------------------------------

  /// Drafts and local lookups use the real words behind Stand-ins.
  static Object? _restored(Object? v, StandIns s) => switch (v) {
        String() => s.restore(v),
        List() => [for (final x in v) _restored(x, s)],
        Map() => <String, dynamic>{for (final e in v.entries) '${e.key}': _restored(e.value, s)},
        _ => v,
      };

  ToolOutcome _searchMessages(Map<String, dynamic> a, TurnContext ctx, String start) {
    final hide = ctx.standIns!.hide;
    var personId = _int(a, 'person_id');
    final name = _str(a, 'name_or_role');
    if (personId == null && name != null) {
      final people = search.findPeople(nameOrRole: name, limit: 3);
      if (people.isEmpty) return ToolOutcome({'messages': const [], 'note': 'nobody found with that name'}, label: '$start, nobody found', count: 0);
      // The best match who has messages.
      personId = people.firstWhere((p) => _chats.find(personId: p.personId, limit: 1).isNotEmpty, orElse: () => people.first).personId;
    }
    final found = _chats.find(
      query: _str(a, 'query'),
      personId: personId,
      fromMs: _date(a, 'date_from'),
      toMs: _date(a, 'date_to', endOfDay: true),
    );
    for (final h in found) {
      ctx.chatKeys.add(h.key);
      ctx.personIds.add(h.personId);
    }
    if (personId != null) ctx.personIds.add(personId);
    return ToolOutcome(
      {
        'messages': [
          for (final h in found)
            {
              'message_id': h.key,
              'app': h.app.label,
              'person': {'id': h.personId, 'name': h.personName},
              'date': isoDate(h.sentAtMs),
              'by': h.byUser ? 'user' : 'other',
              'text': hide(h.text).text,
            },
        ],
      },
      label: '$start, ${found.length} found',
      count: found.length,
    );
  }

  /// What messages did to Promises, for get_promises: the ones they moved,
  /// what the other side asks for, and the Promises made in a chat.
  List<Map<String, Object?>> _withChats(List<Map<String, Object?>> calls, TurnContext ctx, {int? personId, String? owedBy, required String status, int? dueBefore}) {
    final standIns = ctx.standIns;
    if (standIns == null) return calls;
    final chats = ChatStore(db, clock: clock);
    final waiting = {for (final t in chats.newTerms(personId: personId)) t.deal: t};
    String cite(int factId) {
      ctx.chatKeys.add('f:$factId');
      return 'f:$factId';
    }

    Map<String, Object?> of(DealRef deal) {
      final h = chats.history(deal);
      final used = h.where((v) => v.effect == VersionEffect.first || v.effect == VersionEffect.changed).lastOrNull;
      final t = waiting[deal];
      return {
        if (used != null && used.effect == VersionEffect.changed && used.factId != null)
          'changed_by': {'app': used.app!.label, 'date': isoDate(used.atMs), 'message_id': cite(used.factId!)},
        if (t != null)
          t.fact.byUser ? 'user_wrote' : 'they_want': {
            if (t.difference.amount) 'amount_rupees': _rupees(t.fact.amountPaise!),
            if (t.difference.due) 'due_date': istIsoDate(t.fact.dueAt!),
            'app': t.fact.app.label,
            'date': isoDate(t.fact.sentAt),
            'message_id': cite(t.factId),
          },
      };
    }

    final own = [
      if (status == 'open' || status == 'any')
        for (final f in [...chats.openPromises(personId: personId), if (owedBy == null) ...chats.openPlans(personId: personId)])
          if (f.personId != null && !f.messageDeleted && (owedBy == null || f.owedBy.wire == owedBy) && (dueBefore == null || (f.dueAt != null && f.dueAt! <= dueBefore))) f,
    ];
    ctx.personIds.addAll([for (final f in own) f.personId!]);
    return [
      for (final p in calls) {...p, ...of(DealRef.call(p['promise_id'] as int))},
      for (final f in own.take(20))
        {
          'made_in': f.app.label,
          'owed_by': f.isPlan ? 'both' : f.owedBy.wire,
          if (!f.isPlan && f.owedBy.wire == 'user' && !f.byUser) 'only_they_say_so': true,
          'what': standIns.hide(f.what).text,
          if (f.amountPaise case final a?) 'amount_rupees': _rupees(a),
          if (f.dueAt case final d?) 'due_date': istIsoDate(d),
          'status': f.status,
          'person': {'id': f.personId, 'name': f.personName},
          'message_id': cite(f.id),
          ...of(DealRef.chat(f.id)),
        },
    ];
  }

  Future<ToolOutcome> _searchCalls(Map<String, dynamic> a, TurnContext ctx, String start, String? embeddingQuery) async {
    final query = _str(a, 'query', required: true)!;
    final kind = _str(a, 'has_kind');
    if (kind != null && !entityKinds.contains(kind)) throw ToolArgumentError('has_kind must be one of $entityKinds');
    final from = _date(a, 'date_from'), to = _date(a, 'date_to', endOfDay: true);
    Future<SearchResult> find({required bool filtered}) => search.search(SearchRequest(
          query: query,
          rawQuery: ctx.question,
          embeddingQuery: embeddingQuery,
          personId: _int(a, 'person_id'),
          role: _str(a, 'role'),
          dateFrom: filtered ? from : null,
          dateTo: filtered ? to : null,
          hasKind: filtered ? kind : null,
          k: _int(a, 'k') ?? SearchRequest.defaultK,
        ));
    var res = await find(filtered: true);
    // "When is my interview?" made a real model look only at calls from today
    // on, and the call that says it was last week.
    var unfiltered = false;
    if (res.hits.isEmpty && (from != null || to != null || kind != null)) {
      res = await find(filtered: false);
      unfiltered = res.hits.isNotEmpty;
    }
    // With an end date the User asks about that time, not about now.
    final newer = to == null || unfiltered ? _newerAmounts(res.hits) : const <int, PassageHit>{};
    ctx.addHits([...res.hits, ...newer.values]);
    if (res.offline) ctx.offline = true;
    return ToolOutcome(
      {
        if (res.offline) 'note': 'Offline results: keyword matches only',
        if (unfiltered)
          'filters': 'No call fits the dates or has_kind you gave, so these are without them. "date" is the day of the call.'
        else if (res.hits.isEmpty)
          'next': 'No call says it in these words. Try search_notes, or other words, before you say there is nothing.',
        'results': [
          for (final h in res.hits)
            {
              ...h.toToolJson(),
              if (newer[h.passageId] case final n?)
                'said_later': {'passage_id': n.passageId, 'date': isoDate(n.callStartedAt), 'rewrite_en': n.rewriteEn ?? n.textOriginal},
            },
        ],
      },
      label: '$start, ${res.hits.length} found',
      count: res.hits.length,
    );
  }

  /// For a found amount (by Passage id), the last one the same Person said on
  /// a later call. A search can bring up only the first quote, or both as
  /// equals, and the answer would then be a price that was changed since.
  Map<int, PassageHit> _newerAmounts(List<PassageHit> hits) {
    final amounts = [for (final h in hits) if (h.entities.any((e) => e.kind == 'amount')) h];
    final last = <int, PassageHit>{
      for (final person in {for (final h in amounts) h.personId})
        for (final h in search.loadPassages([
          for (final r in db.db.select(
            'SELECT p.id FROM passage p JOIN call c ON c.id = p.call_id JOIN entity e ON e.passage_id = p.id '
            "WHERE c.person_id = ? AND e.kind = 'amount' ORDER BY c.started_at DESC, c.id DESC, p.idx DESC LIMIT 1",
            [person],
          ))
            r['id'] as int,
        ]))
          person: h,
    };
    return {
      for (final h in amounts)
        if (last[h.personId] case final n? when n.callStartedAt > h.callStartedAt) h.passageId: n,
    };
  }

  ToolOutcome _getContact(Map<String, dynamic> a, TurnContext ctx, String start) {
    final id = _int(a, 'person_id');
    final name = _str(a, 'name_or_role');
    final number = _str(a, 'number');
    if (id == null && name == null && number == null) {
      throw ToolArgumentError('give person_id, name_or_role or number');
    }
    final people = search.findPeople(personId: id, nameOrRole: name, number: number);
    ctx.personIds.addAll(people.map((p) => p.personId));
    return ToolOutcome(
      {'people': [for (final p in people) _hiddenBrief(p.toToolJson(), ctx)]},
      label: '$start, ${people.length} found',
      count: people.length,
    );
  }

  /// The brief can hold a line from a chat, also when the messages themselves
  /// are gone: hidden like the messages, or left out when it cannot be.
  Map<String, Object?> _hiddenBrief(Map<String, Object?> card, TurnContext ctx) {
    if (card['brief'] == null) return card;
    final standIns = ctx.standIns;
    if (standIns == null) return _chats.hasAny || _overviewFromChat(card['person_id'] as int) ? ({...card}..remove('brief')) : card;
    Object? hide(Object? v) => switch (v) {
          String() => standIns.hide(v).text,
          List() => [for (final x in v) hide(x)],
          Map() => {for (final e in v.entries) '${e.key}': hide(e.value)},
          _ => v,
        };
    return {...card, 'brief': hide(jsonDecode(jsonEncode(card['brief'])))};
  }

  bool _overviewFromChat(int personId) => db.db.select(
        'SELECT 1 FROM overview_line WHERE person_id = ? AND removed = 0 AND chat_kind IS NOT NULL LIMIT 1',
        [personId]).isNotEmpty;

  ToolOutcome _getPromises(Map<String, dynamic> a, TurnContext ctx, String start) {
    final conds = <String>[];
    final args = <Object?>[];
    final personId = _int(a, 'person_id');
    if (personId != null) {
      conds.add('pr.person_id = ?');
      args.add(personId);
    }
    final owedBy = _str(a, 'owed_by');
    if (owedBy != null) {
      if (owedBy != 'user' && owedBy != 'other') throw ToolArgumentError('owed_by must be user or other');
      conds.add('pr.owed_by = ?');
      args.add(owedBy);
    }
    final status = _str(a, 'status') ?? 'open';
    if (!const ['open', 'done', 'cancelled', 'any'].contains(status)) {
      throw ToolArgumentError('status must be open, done, cancelled or any');
    }
    if (status != 'any') {
      conds.add('pr.status = ?');
      args.add(status);
    }
    final dueBefore = _date(a, 'due_before', endOfDay: true, ist: true);
    if (dueBefore != null) {
      conds.add('pr.due_at IS NOT NULL AND pr.due_at <= ?');
      args.add(dueBefore);
    }
    final rows = db.db.select(
      'SELECT pr.id, pr.call_id, pr.person_id, pr.passage_id, pr.turn_idx, pr.owed_by, pr.what, pr.amount_paise, '
      'pr.due_at, pr.due_phrase, pr.status, pr.confidence, pr.needs_review, ${personNameColumns('pe')}, t.id AS task_id, '
      'count(*) OVER () AS total '
      'FROM promise pr JOIN person pe ON pe.id = pr.person_id LEFT JOIN task t ON t.promise_id = pr.id '
      '${conds.isEmpty ? '' : 'WHERE ${conds.join(' AND ')}'} '
      'ORDER BY pr.due_at IS NULL, pr.due_at, pr.id LIMIT 30',
      args,
    );
    final list = [
      for (final r in rows)
        {
          'promise_id': r['id'],
          'owed_by': r['owed_by'],
          'what': r['what'],
          if (r['amount_paise'] != null) 'amount_rupees': _rupees(r['amount_paise'] as int),
          if (r['due_at'] != null) 'due_date': istIsoDate(r['due_at'] as int),
          if (r['due_phrase'] != null) 'due_phrase': r['due_phrase'],
          'status': r['status'],
          if ((r['confidence'] as num) < 0.6) 'possible': true,
          if (r['needs_review'] == 1) 'needs_review': true,
          'person': {'id': r['person_id'], 'name': personShownName(r)},
          'call_id': r['call_id'],
          if (r['passage_id'] != null) 'passage_id': r['passage_id'],
          if (r['turn_idx'] != null) 'turn_idx': r['turn_idx'],
          if (r['task_id'] != null) 'task_id': r['task_id'],
        }
    ];
    for (final r in rows) {
      if (r['passage_id'] != null) ctx.passageIds.add(r['passage_id'] as int);
      ctx.personIds.add(r['person_id'] as int);
      ctx.promises[r['id'] as int] = r['person_id'] as int;
    }
    final all = _withChats(list, ctx, personId: personId, owedBy: owedBy, status: status, dueBefore: dueBefore);
    final left = rows.isEmpty ? 0 : (rows.first['total'] as int) - rows.length;
    return ToolOutcome({
      'promises': all,
      // A real model stopped here and said "no one owes you", though a call said so.
      if (all.isEmpty) 'note': 'No saved Promise fits. A call may still say it: use search_calls before you say there is none.',
      if (left > 0) 'cut': '$left more Promises are not shown. Those with no due date are left out first. Say the list is not complete, or ask for one Person.',
    }, label: '$start, ${left > 0 ? '${all.length} of ${all.length + left}' : all.length} found', count: all.length);
  }

  ToolOutcome _getCall(Map<String, dynamic> a, TurnContext ctx, String start) {
    final callId = _int(a, 'call_id', required: true)!;
    final c = db.db.select(
      'SELECT c.id, c.person_id, c.started_at, c.direction, c.duration_s, c.summary_en, c.summary_is_draft, ${personNameColumns('pe')} '
      'FROM call c JOIN person pe ON pe.id = c.person_id WHERE c.id = ?',
      [callId],
    ).firstOrNull;
    if (c == null) return ToolOutcome.error('no call with id $callId', label: '$start: not found');
    ctx.personIds.add(c['person_id'] as int);
    final every = db.db.select(
      'SELECT id, idx, t_start_ms, rewrite_en, text_original FROM passage WHERE call_id = ? ORDER BY idx',
      [callId],
    );
    final ps = _startAndEnd(every, 60);
    for (final p in ps) {
      ctx.passageIds.add(p['id'] as int);
    }
    Object? summary;
    try {
      summary = c['summary_en'] == null ? null : jsonDecode(c['summary_en'] as String);
    } catch (_) {
      summary = c['summary_en'];
    }
    return ToolOutcome(
      {
        'call_id': callId,
        'person': {'id': c['person_id'], 'name': personShownName(c)},
        'date': isoDate(c['started_at'] as int),
        'direction': c['direction'],
        'duration_s': c['duration_s'],
        'summary_en': ?summary,
        // From live text with no speaker labels: cite Passages, not this.
        if (summary != null && c['summary_is_draft'] == 1) 'summary_is_draft': true,
        if (ps.length < every.length) 'cut': _middleCut,
        'passages': [
          for (final p in ps)
            {
              'passage_id': p['id'],
              'idx': p['idx'],
              't_start_ms': p['t_start_ms'],
              'offset': offsetLabel(p['t_start_ms'] as int),
              if (p['rewrite_en'] != null) 'rewrite_en': p['rewrite_en'],
              'text_original': p['text_original'],
            }
        ],
      },
      label: '$start, ${ps.length < every.length ? '${ps.length} of ${every.length}' : ps.length} passages',
      count: ps.length,
    );
  }

  /// One model round for "what did X say last time": the Person resolved
  /// by name, role or id, and their newest calls with a transcript, each
  /// Passage split into its turns with the speaker of each.
  ToolOutcome _getLastCalls(Map<String, dynamic> a, TurnContext ctx, String start) {
    final id = _int(a, 'person_id');
    final name = _str(a, 'name_or_role');
    if (id == null && name == null) throw ToolArgumentError('give person_id or name_or_role');
    final count = (_int(a, 'count') ?? 1).clamp(1, maxLastCalls);
    final people = search.findPeople(personId: id, nameOrRole: id == null ? name : null, limit: 3);
    if (people.isEmpty) {
      return ToolOutcome({'person': null, 'calls': const []}, label: '$start, nobody found', count: 0);
    }
    ctx.personIds.addAll(people.map((p) => p.personId));
    // The best match that has a call to read.
    bool hasCalls(PersonCard p) => db.db.select(
        'SELECT 1 FROM call c WHERE c.person_id = ? AND EXISTS (SELECT 1 FROM passage p WHERE p.call_id = c.id) LIMIT 1',
        [p.personId]).isNotEmpty;
    final who = people.firstWhere(hasCalls, orElse: () => people.first);
    // Calls with something to read (a missed call or one still being
    // processed has no Passages yet), newest first.
    final calls = db.db.select(
      'SELECT c.id, c.started_at, c.direction, c.duration_s, c.summary_en, c.summary_is_draft FROM call c '
      'WHERE c.person_id = ? AND EXISTS (SELECT 1 FROM passage p WHERE p.call_id = c.id) '
      'ORDER BY c.started_at DESC, c.id DESC LIMIT ?',
      [who.personId, count],
    );
    final out = <Map<String, Object?>>[];
    final passageIds = <int>[];
    for (final c in calls) {
      final callId = c['id'] as int;
      final every = db.db.select(
        'SELECT id, turn_from, turn_to, t_start_ms, text_original, rewrite_en FROM passage WHERE call_id = ? ORDER BY idx',
        [callId],
      );
      final ps = _startAndEnd(every, maxLastCallPassages);
      final turns = db.db.select(
        'SELECT idx, speaker, text_original FROM turn WHERE call_id = ? ORDER BY idx',
        [callId],
      );
      var unsure = false;
      final passages = <Map<String, Object?>>[];
      for (final p in ps) {
        final pid = p['id'] as int;
        passageIds.add(pid);
        final from = p['turn_from'] as int, to = p['turn_to'] as int;
        final lines = [
          for (final t in turns)
            if ((t['idx'] as int) >= from && (t['idx'] as int) <= to)
              {'speaker': t['speaker'], 'text': t['text_original']},
        ];
        if (lines.any((l) => l['speaker'] == 'unknown')) unsure = true;
        passages.add({
          'passage_id': pid,
          'offset': offsetLabel(p['t_start_ms'] as int),
          // Without turns (an older call), the Passage text as it is.
          if (lines.isEmpty) 'text_original': p['text_original'] else 'lines': lines,
          // The English of the whole Passage, to answer in English.
          if (p['rewrite_en'] != null) 'rewrite_en': p['rewrite_en'],
        });
      }
      Object? summary;
      try {
        summary = c['summary_en'] == null ? null : jsonDecode(c['summary_en'] as String);
      } catch (_) {
        summary = c['summary_en'];
      }
      out.add({
        'call_id': callId,
        'date': isoDate(c['started_at'] as int),
        'direction': c['direction'],
        'duration_s': c['duration_s'],
        'summary_en': ?summary,
        if (summary != null && c['summary_is_draft'] == 1) 'summary_is_draft': true,
        // Who said which line is not known: never say who said it.
        if (unsure) 'speakers_unsure': true,
        if (ps.length < every.length) 'cut': _middleCut,
        'passages': passages,
      });
    }
    ctx.passageIds.addAll(passageIds);
    // The newest call's moments are the source cards if the model is slow.
    ctx.addHits(search.loadPassages(passageIds)
      ..sort((x, y) => passageIds.indexOf(x.passageId).compareTo(passageIds.indexOf(y.passageId))));
    final n = out.length;
    return ToolOutcome(
      {
        'person': {'id': who.personId, 'name': who.name, if (who.role != null) 'role': who.role},
        if (people.length > 1)
          'other_matches': [
            for (final p in people)
              if (p.personId != who.personId)
              {'person_id': p.personId, 'name': p.name, if (p.role != null) 'role': p.role, if (p.lastCallAt != null) 'last_call': isoDate(p.lastCallAt!)},
          ],
        'calls': out,
      },
      label: '$start, ${n == 0 ? 'no calls' : n == 1 ? '1 call' : '$n calls'}',
      count: n,
    );
  }

  ToolOutcome _getClip(Map<String, dynamic> a, TurnContext ctx, String start) {
    final id = _int(a, 'passage_id', required: true)!;
    final r = db.db.select(
      'SELECT p.call_id, p.t_start_ms, p.t_end_ms, c.person_id, c.audio_path, c.audio_expires_at, c.pinned '
      'FROM passage p JOIN call c ON c.id = p.call_id WHERE p.id = ?',
      [id],
    ).firstOrNull;
    if (r == null) return ToolOutcome.error('no passage with id $id', label: '$start: not found');
    ctx.passageIds.add(id);
    ctx.personIds.add(r['person_id'] as int);
    final expires = r['audio_expires_at'] as int?;
    final hasAudio =
        r['audio_path'] != null && (r['pinned'] == 1 || expires == null || expires > clock.nowMs());
    return ToolOutcome(
      {
        'passage_id': id,
        'has_audio': hasAudio,
        'call_id': r['call_id'],
        't_start_ms': r['t_start_ms'],
        't_end_ms': r['t_end_ms'],
      },
      label: '$start, ${hasAudio ? 'audio kept' : 'no audio'}',
      count: hasAudio ? 1 : 0,
    );
  }

  Future<ToolOutcome> _searchNotes(Map<String, dynamic> a, TurnContext ctx, String start, String? embeddingQuery) async {
    final query = _str(a, 'query', required: true)!;
    final res = await search.searchNotes(query, personId: _int(a, 'person_id'), embeddingQuery: embeddingQuery);
    for (final n in res.hits) {
      ctx.noteSectionIds.add(n.sectionId);
      if (n.personId != null) ctx.personIds.add(n.personId!);
    }
    ctx.personIds.addAll(evidenceOwners(db, const [], [for (final n in res.hits) n.sectionId]));
    if (res.offline) ctx.offline = true;
    return ToolOutcome(
      {'notes': [for (final n in res.hits) n.toToolJson()]},
      label: '$start, ${res.hits.length} found',
      count: res.hits.length,
    );
  }

  ToolOutcome _createTask(Map<String, dynamic> a, TurnContext ctx, String start) {
    final id = _int(a, 'promise_id', required: true)!;
    final p = db.db.select(
      'SELECT pr.owed_by, pr.status, pr.what, pr.due_at, pr.passage_id, pr.person_id, ${personNameColumns('pe')}, t.id AS task_id '
      'FROM promise pr JOIN person pe ON pe.id = pr.person_id LEFT JOIN task t ON t.promise_id = pr.id WHERE pr.id = ?',
      [id],
    ).firstOrNull;
    if (p == null) return ToolOutcome.error('no Promise with id $id', label: '$start: not found');
    ctx.personIds.add(p['person_id'] as int);
    if (p['owed_by'] != 'user') {
      return ToolOutcome.error(
        'refused: Promise $id is owed by the Other party. Only Promises the User owes can become Tasks.',
        label: '$start: refused, the Other party owes it',
      );
    }
    if (p['status'] != 'open') {
      return ToolOutcome.error('refused: Promise $id is ${p['status']}', label: '$start: refused, not open');
    }
    if (p['passage_id'] != null) ctx.passageIds.add(p['passage_id'] as int);
    final title = _str(a, 'title') ?? p['what'] as String;
    _checkDraft('title', title, ctx, max: 200);
    final card = TaskDraft(
      promiseId: id,
      title: title,
      dueAt: _date(a, 'due_at', endOfDay: true, ist: true) ?? p['due_at'] as int?,
      existingTaskId: p['task_id'] as int?,
      personName: personShownName(p),
    );
    ctx.drafts.add(card);
    return ToolOutcome({'draft': _withoutWords(card), 'note': 'Draft only. The User confirms it.'},
        label: '$start, ready to confirm', count: 1);
  }

  Future<ToolOutcome> _addEvent(Map<String, dynamic> a, TurnContext ctx, String start) async {
    final taskId = _int(a, 'task_id', required: true)!;
    final t = db.db.select(
      'SELECT t.title, p.owed_by, p.person_id FROM task t JOIN promise p ON p.id = t.promise_id WHERE t.id = ?',
      [taskId],
    ).firstOrNull;
    if (t == null) return ToolOutcome.error('no Task with id $taskId', label: '$start: not found');
    ctx.personIds.add(t['person_id'] as int);
    if (t['owed_by'] != 'user') {
      return ToolOutcome.error('refused: Task $taskId is not for a Promise the User owes', label: '$start: refused');
    }
    final startAt = _date(a, 'start_at', required: true)!;
    final endAt = _date(a, 'end_at') ?? startAt + const Duration(minutes: 30).inMilliseconds;
    if (endAt <= startAt) throw ToolArgumentError('end_at must be after start_at');
    final card = EventDraft(taskId: taskId, title: t['title'] as String, startAt: startAt, endAt: endAt);
    ctx.drafts.add(card);
    // Free or busy at that time, when the calendar can be read (no titles).
    Map<String, Object?>? slot;
    final cal = calendar;
    if (cal != null && await cal.access() == CalendarAccess.granted) {
      final busy = await cal.busy(startAt, endAt);
      final c = checkSlot(busy, startAt, endAt);
      ctx.calendarChecks.add(CalendarCheck(fromMs: startAt, toMs: endAt, allowed: true, busy: busy));
      slot = {'free': c.free, if (!c.free) 'busy_events': c.clashes.length};
    }
    return ToolOutcome({
      'draft': _withoutWords(card),
      'slot': ?slot,
      'note': 'Draft only. The User confirms it.',
    }, label: '$start, ready to confirm', count: 1);
  }

  Future<ToolOutcome> _checkCalendar(Map<String, dynamic> a, TurnContext ctx, String start) async {
    final from = _istDate(a, 'start')!;
    final to = _istDate(a, 'end', endOfDay: true)!;
    if (to <= from) throw ToolArgumentError('end must be after start');
    if (to - from > maxCalendarRange.inMilliseconds) throw ToolArgumentError('at most 14 days at a time');
    final cal = calendar;
    if (cal == null || await cal.access() != CalendarAccess.granted) {
      ctx.calendarChecks.add(CalendarCheck(fromMs: from, toMs: to, allowed: false));
      return ToolOutcome(
        {'calendar': 'not_allowed', 'note': 'CallSathi may not read the calendar. Say so. Do not guess times.'},
        label: '$start: not allowed',
        count: 0,
      );
    }
    final busy = await cal.busy(from, to);
    final check = CalendarCheck(fromMs: from, toMs: to, allowed: true, busy: busy);
    ctx.calendarChecks.add(check);
    String iso(int ms) => istWallClock(ms).toIso8601String().substring(0, 16);
    final timed = [for (final b in check.timed) if (b.overlaps(from, to)) b];
    return ToolOutcome(
      {
        'calendar': 'allowed',
        'range': {'start': iso(from), 'end': iso(to)},
        // Times only: event titles stay on the phone.
        'busy': [for (final b in timed) {'start': iso(b.startMs), 'end': iso(b.endMs)}],
        'free': [for (final r in freeRanges(timed, from, to)) {'start': iso(r.$1), 'end': iso(r.$2)}],
        'note': 'India time. Answer only with these times. The app shows the event names itself.',
      },
      label: '$start, ${timed.isEmpty ? 'free' : '${timed.length} busy'}',
      count: timed.length,
    );
  }

  /// [_date] read as India time whatever the phone's zone: "2026-12-18T14:00"
  /// is 14:00 IST. A date alone is the start of that day, or its end with
  /// [endOfDay].
  int? _istDate(Map<String, dynamic> a, String key, {bool endOfDay = false}) {
    final v = a[key];
    if (v is! String || v.trim().isEmpty) return _date(a, key, required: true, endOfDay: endOfDay);
    final s = v.trim();
    final dt = DateTime.tryParse(s);
    if (dt == null || dt.isUtc || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(s)) {
      return _date(a, key, required: true, endOfDay: endOfDay);
    }
    final dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s);
    final wall = dateOnly && endOfDay
        ? DateTime.utc(dt.year, dt.month, dt.day + 1)
        : DateTime.utc(dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second);
    return wall.subtract(istOffset).millisecondsSinceEpoch;
  }

  ToolOutcome _draftMessage(Map<String, dynamic> a, TurnContext ctx, String start) {
    final personId = _int(a, 'person_id', required: true)!;
    final channel = MessageChannel.tryParse(_str(a, 'channel', required: true));
    if (channel == null) throw ToolArgumentError('channel must be whatsapp or sms');
    final body = _str(a, 'body_en', required: true)!.trim();
    if (body.isEmpty) throw ToolArgumentError('body_en is empty');
    _checkDraft('body_en', body, ctx, max: DraftConfirmer.maxMessageLength);
    final p = db.db.select('SELECT ${personNameColumns()} FROM person WHERE id = ?', [personId]).firstOrNull;
    if (p == null) return ToolOutcome.error('no Person with id $personId', label: '$start: not found');
    // A guessed name with no evidence may be wrong: the message never
    // greets or names the Person by it (AC M12).
    final unproven = personUnprovenName(p);
    if (unproven != null &&
        RegExp('(^|[^\\p{L}])${RegExp.escape(unproven.toLowerCase())}(\$|[^\\p{L}])', unicode: true)
            .hasMatch(body.toLowerCase())) {
      throw ToolArgumentError('body_en uses a name that is not confirmed. Write it without a name.');
    }
    ctx.personIds.add(personId);
    // The number of the latest call, but an Indian landline gets no messages.
    final phone = db.db.select(
      "SELECT e164 FROM person_phone pp WHERE person_id = ?1 ORDER BY e164 GLOB '+91[^6-9]*', "
      '(SELECT max(started_at) FROM call c WHERE c.person_id = ?1 AND c.e164 = pp.e164) DESC, e164 LIMIT 1',
      [personId],
    ).firstOrNull?['e164'] as String?;
    if (phone == null) return ToolOutcome.error('Person $personId has no number', label: '$start: no number');
    final raw = a['passage_ids'];
    if (raw != null && raw is! List) throw ToolArgumentError('passage_ids must be a list of integers');
    final requested = [for (final x in (raw as List?) ?? const []) if (x is int) x else if (x is num) x.toInt()];
    // Keep only Passages this turn has seen that belong to this Person.
    final owned = requested.isEmpty
        ? <int>{}
        : {
            for (final r in db.db.select(
                'SELECT p.id FROM passage p JOIN call c ON c.id = p.call_id '
                'WHERE c.person_id = ? AND p.id IN (SELECT value FROM json_each(?))',
                [personId, jsonEncode(requested)]))
              r['id'] as int
          };
    final passageIds = [for (final id in requested) if (owned.contains(id) && ctx.passageIds.contains(id)) id];
    final card = MessageDraft(
      personId: personId,
      personName: personShownName(p),
      channel: channel,
      body: body,
      passageIds: passageIds,
      e164AtDraft: phone,
    );
    ctx.drafts.add(card);
    return ToolOutcome({'draft': _withoutWords(card), 'note': 'Draft only. The User edits and confirms it.'},
        label: '$start, ready to confirm', count: 1);
  }

  /// A draft for the model, without its words: the model wrote them, and here
  /// its Stand-ins are the real names and numbers.
  static Map<String, Object?> _withoutWords(DraftCard card) => card.toToolJson()
    ..remove('title')
    ..remove('body');

  /// What the model wrote for a draft: no code, and no amount that neither
  /// the User nor a call, message or Note of this turn gave.
  void _checkDraft(String field, String text, TurnContext ctx, {required int max}) {
    if (text.length > max) throw ToolArgumentError('$field is too long');
    if (hasCode(text)) throw ToolArgumentError('$field holds code. Write plain words only.');
    final odd = [
      for (final n in numberReadingsIn(text, year: DateTime.fromMillisecondsSinceEpoch(clock.nowMs()).year))
        if (n.any((n) => n >= 100)) n,
    ];
    if (odd.isEmpty) return;
    final known = {for (final s in [ctx.question, ...ctx.earlier, ...?ctx.standIns?.realWords]) ...numbersIn(s)};
    final ids = jsonEncode(ctx.passageIds.toList());
    for (final r in db.db.select(
        'SELECT text_original, rewrite_en FROM passage WHERE id IN (SELECT value FROM json_each(?))', [ids])) {
      known
        ..addAll(numbersIn(r['text_original'] as String))
        ..addAll(numbersIn(r['rewrite_en'] as String? ?? ''));
    }
    for (final r in db.db.select(
        'SELECT value_num, unit FROM entity WHERE value_num IS NOT NULL AND passage_id IN (SELECT value FROM json_each(?))', [ids])) {
      final v = (r['value_num'] as num).toDouble();
      known.add(r['unit'] == 'paise' ? v / 100 : v);
    }
    for (final r in db.db.select(
        'SELECT what, amount_paise FROM promise WHERE person_id IN (SELECT value FROM json_each(?))', [jsonEncode(ctx.personIds.toList())])) {
      known.addAll(numbersIn(r['what'] as String));
      if (r['amount_paise'] case final int p) known.add(p / 100);
    }
    for (final h in _chats.byKeys(ctx.chatKeys).values) {
      known
        ..addAll(numbersIn(h.text))
        ..addAll(numbersIn(h.found))
        ..addAll(h.numbers);
    }
    for (final e in noteEvidence(db, ctx.noteSectionIds.toList()).values) {
      known.addAll(numbersIn(e.content));
    }
    final made = {for (final n in odd) if (!n.any(known.contains)) n.last};
    if (made.isNotEmpty) {
      throw ToolArgumentError('$field has an amount nobody said: ${made.take(3).map((n) => n.toStringAsFixed(n == n.roundToDouble() ? 0 : 2)).join(', ')}. '
          'Use only amounts from the calls, messages, Notes or the User.');
    }
  }

  // -------------------------------------------------------------------------
  // Argument parsing
  // -------------------------------------------------------------------------

  static String? _str(Map<String, dynamic> a, String key, {bool required = false}) {
    final v = a[key];
    if (v == null || (v is String && v.trim().isEmpty)) {
      if (required) throw ToolArgumentError('$key is required');
      return null;
    }
    if (v is! String) throw ToolArgumentError('$key must be a string');
    return v.trim();
  }

  static int? _int(Map<String, dynamic> a, String key, {bool required = false}) {
    final v = a[key];
    if (v == null) {
      if (required) throw ToolArgumentError('$key is required');
      return null;
    }
    if (v is int) return v;
    if (v is double && v == v.roundToDouble()) return v.toInt();
    if (v is String && int.tryParse(v.trim()) != null) return int.parse(v.trim());
    throw ToolArgumentError('$key must be an integer');
  }

  /// YYYY-MM-DD, an ISO date-time, "+Nd" from today, or Unix ms. A day or
  /// time with no zone is the phone's, or with [ist] India's, as a due day is.
  int? _date(Map<String, dynamic> a, String key, {bool required = false, bool endOfDay = false, bool ist = false}) {
    final v = a[key];
    if (v == null || (v is String && v.trim().isEmpty)) {
      if (required) throw ToolArgumentError('$key is required');
      return null;
    }
    if (v is int) return v;
    if (v is! String) throw ToolArgumentError('$key must be a date string');
    final s = v.trim();
    // With [ist], the same day and clock time in India.
    int wallMs(int y, int mo, int d, [int h = 0, int mi = 0, int sc = 0, int msc = 0]) => ist
        ? DateTime.utc(y, mo, d, h, mi, sc, msc).subtract(istOffset).millisecondsSinceEpoch
        : DateTime(y, mo, d, h, mi, sc, msc).millisecondsSinceEpoch;
    final rel = RegExp(r'^\+(\d{1,3})d$').firstMatch(s);
    if (rel != null) {
      final now = ist ? istWallClock(clock.nowMs()) : DateTime.fromMillisecondsSinceEpoch(clock.nowMs());
      final day = now.day + int.parse(rel.group(1)!);
      return endOfDay ? wallMs(now.year, now.month, day, 23, 59, 59, 999) : wallMs(now.year, now.month, day);
    }
    final dt = DateTime.tryParse(s);
    if (dt == null) throw ToolArgumentError('$key must be YYYY-MM-DD or an ISO date-time');
    final dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s);
    if (dateOnly && endOfDay) return wallMs(dt.year, dt.month, dt.day, 23, 59, 59, 999);
    if (ist && !dt.isUtc) return wallMs(dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second, dt.millisecond);
    return dt.millisecondsSinceEpoch;
  }

  static num _rupees(int paise) => paise % 100 == 0 ? paise ~/ 100 : paise / 100;
}
