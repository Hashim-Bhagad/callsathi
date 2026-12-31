/// The phone's own calendar (Android CalendarContract), as the core sees it.
///
/// CallSathi writes into the calendar provider on the phone, on the User's
/// Google account calendar. Google Calendar syncs that account to the cloud
/// by itself, so there is no Google sign-in here. The app implements
/// [DeviceCalendar] over a Kotlin MethodChannel; tests and previews use
/// [InMemoryCalendar].
library;

/// Whether CallSathi may read and write the calendar.
enum CalendarAccess {
  granted,
  denied,

  /// No calendar provider on this phone (or the channel is missing).
  unavailable,
}

/// One calendar the phone holds (CalendarContract.Calendars).
class DeviceCalendarInfo {
  const DeviceCalendarInfo({
    required this.id,
    required this.name,
    required this.accountName,
    required this.accountType,
    this.isPrimary = false,
    this.writable = true,
    this.color,
  });

  final String id;
  final String name;
  final String accountName;

  /// `com.google` for a Google account.
  final String accountType;
  final bool isPrimary;
  final bool writable;
  final int? color;

  bool get isGoogle => accountType == googleAccountType;
  bool get isLocal => accountType == localAccountType;

  static const googleAccountType = 'com.google';
  static const localAccountType = 'LOCAL';

  factory DeviceCalendarInfo.fromMap(Map<Object?, Object?> m) => DeviceCalendarInfo(
        id: '${m['id']}',
        name: (m['name'] as String?) ?? '',
        accountName: (m['accountName'] as String?) ?? '',
        accountType: (m['accountType'] as String?) ?? '',
        isPrimary: m['isPrimary'] == true,
        writable: m['writable'] != false,
        color: (m['color'] as num?)?.toInt(),
      );
}

/// What CallSathi puts on the calendar. The description is one short line
/// plus "Added by CallSathi": never transcript text or quotes, because the
/// event syncs to the User's Google account.
class CalendarEventSpec {
  const CalendarEventSpec({
    required this.title,
    required this.startMs,
    required this.endMs,
    this.description = addedByCallSathi,
    this.reminderMinutes = defaultReminderMinutes,
  });

  final String title;
  final String description;
  final int startMs;
  final int endMs;

  /// Minutes before the start; null for no reminder.
  final int? reminderMinutes;

  static const addedByCallSathi = 'Added by CallSathi';
  static const defaultReminderMinutes = 30;
  static const defaultLength = Duration(minutes: 30);

  CalendarEventSpec copyWith({String? title, int? startMs, int? endMs, String? description}) => CalendarEventSpec(
        title: title ?? this.title,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        description: description ?? this.description,
        reminderMinutes: reminderMinutes,
      );

  Map<String, Object?> toMap() => {
        'title': title,
        'description': description,
        'startMs': startMs,
        'endMs': endMs,
        'reminderMinutes': reminderMinutes,
      };
}

/// A busy stretch on the User's calendars (an event instance).
class BusyBlock {
  const BusyBlock({required this.startMs, required this.endMs, this.title, this.allDay = false});
  final int startMs;
  final int endMs;

  /// The event's own title. Stays on the phone: it is never sent to a model.
  final String? title;
  final bool allDay;

  bool overlaps(int fromMs, int toMs) => startMs < toMs && fromMs < endMs;

  factory BusyBlock.fromMap(Map<Object?, Object?> m) => BusyBlock(
        startMs: (m['startMs'] as num).toInt(),
        endMs: (m['endMs'] as num).toInt(),
        title: m['title'] as String?,
        allDay: m['allDay'] == true,
      );
}

/// The phone's calendar. Every member is safe to call without permission:
/// reads return nothing and writes return null or false.
abstract interface class DeviceCalendar {
  Future<CalendarAccess> access();

  /// Shows Android's permission dialog (READ_CALENDAR and WRITE_CALENDAR).
  /// The app shows its own plain-word reason first.
  Future<CalendarAccess> requestAccess();

  Future<List<DeviceCalendarInfo>> calendars();

  /// The new event's id, or null when it could not be written.
  Future<String?> insert(String calendarId, CalendarEventSpec event);
  Future<bool> update(String eventId, CalendarEventSpec event);
  Future<bool> delete(String eventId);

  /// False once the User deleted the event in their calendar app.
  Future<bool> exists(String eventId);

  /// Event instances that overlap [fromMs, toMs) on the User's visible
  /// calendars, leaving out ones marked free and ones the User declined.
  Future<List<BusyBlock>> busy(int fromMs, int toMs);
}

/// Writable calendars, Google accounts first, each account's primary
/// calendar first, then by name.
List<DeviceCalendarInfo> sortCalendars(Iterable<DeviceCalendarInfo> all) {
  final list = [for (final c in all) if (c.writable) c];
  int rank(DeviceCalendarInfo c) => (c.isGoogle ? 0 : 2) + (c.isPrimary ? 0 : 1);
  list.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    if (r != 0) return r;
    final acc = a.accountName.toLowerCase().compareTo(b.accountName.toLowerCase());
    return acc != 0 ? acc : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return list;
}

/// The primary Google calendar, else the first writable one.
DeviceCalendarInfo? defaultCalendar(Iterable<DeviceCalendarInfo> all) => sortCalendars(all).firstOrNull;

/// A calendar held in memory: tests, widget tests and desktop previews.
class InMemoryCalendar implements DeviceCalendar {
  InMemoryCalendar({
    this.state = CalendarAccess.granted,
    this.grantOnRequest = true,
    List<DeviceCalendarInfo>? calendars,
    List<BusyBlock>? others,
  })  : _calendars = calendars ??
            const [
              DeviceCalendarInfo(
                id: '1',
                name: 'you@gmail.com',
                accountName: 'you@gmail.com',
                accountType: DeviceCalendarInfo.googleAccountType,
                isPrimary: true,
              ),
              DeviceCalendarInfo(id: '2', name: 'Phone', accountName: 'Phone', accountType: 'LOCAL'),
            ],
        others = others ?? [];

  CalendarAccess state;

  /// What the permission dialog answers.
  bool grantOnRequest;
  final List<DeviceCalendarInfo> _calendars;

  /// Events the User has from elsewhere (meetings already on the calendar).
  final List<BusyBlock> others;

  /// Events CallSathi wrote, by id.
  final Map<String, ({String calendarId, CalendarEventSpec spec})> events = {};
  int _next = 100;
  int requests = 0;

  /// False makes every write fail (a full or read-only calendar).
  bool writesWork = true;

  @override
  Future<CalendarAccess> access() async => state;

  @override
  Future<CalendarAccess> requestAccess() async {
    requests++;
    if (state == CalendarAccess.denied && grantOnRequest) state = CalendarAccess.granted;
    return state;
  }

  @override
  Future<List<DeviceCalendarInfo>> calendars() async => state == CalendarAccess.granted ? List.of(_calendars) : const [];

  @override
  Future<String?> insert(String calendarId, CalendarEventSpec event) async {
    if (state != CalendarAccess.granted || !writesWork) return null;
    if (!_calendars.any((c) => c.id == calendarId && c.writable)) return null;
    final id = '${_next++}';
    events[id] = (calendarId: calendarId, spec: event);
    return id;
  }

  @override
  Future<bool> update(String eventId, CalendarEventSpec event) async {
    final e = events[eventId];
    if (state != CalendarAccess.granted || !writesWork || e == null) return false;
    events[eventId] = (calendarId: e.calendarId, spec: event);
    return true;
  }

  @override
  Future<bool> delete(String eventId) async {
    if (state != CalendarAccess.granted || !writesWork) return false;
    return events.remove(eventId) != null;
  }

  @override
  Future<bool> exists(String eventId) async => events.containsKey(eventId);

  @override
  Future<List<BusyBlock>> busy(int fromMs, int toMs) async {
    if (state != CalendarAccess.granted) return const [];
    return [
      for (final b in others)
        if (b.overlaps(fromMs, toMs)) b,
      for (final e in events.values)
        if (e.spec.startMs < toMs && fromMs < e.spec.endMs)
          BusyBlock(startMs: e.spec.startMs, endMs: e.spec.endMs, title: e.spec.title),
    ]..sort((a, b) => a.startMs.compareTo(b.startMs));
  }
}
