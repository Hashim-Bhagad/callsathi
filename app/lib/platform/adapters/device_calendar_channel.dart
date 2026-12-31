/// [DeviceCalendar] over `callsathi/calendar` (android/.../calendar/CalendarBridge.kt).
///
/// The permission is READ_CALENDAR + WRITE_CALENDAR (permission_handler's
/// calendarFullAccess), asked the first time the User adds an event, never
/// in onboarding. Every failure reads as "nothing written", so the caller
/// falls back to the calendar app's own draft.
library;

import 'package:callsathi_core/calendar.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class ChannelDeviceCalendar implements DeviceCalendar {
  const ChannelDeviceCalendar();

  static const _channel = MethodChannel('callsathi/calendar');

  @override
  Future<CalendarAccess> access() async {
    try {
      final status = await Permission.calendarFullAccess.status;
      return status.isGranted ? CalendarAccess.granted : CalendarAccess.denied;
    } on MissingPluginException {
      return CalendarAccess.unavailable;
    } on PlatformException {
      return CalendarAccess.unavailable;
    }
  }

  @override
  Future<CalendarAccess> requestAccess() async {
    try {
      final status = await Permission.calendarFullAccess.request();
      return status.isGranted ? CalendarAccess.granted : CalendarAccess.denied;
    } on MissingPluginException {
      return CalendarAccess.unavailable;
    } on PlatformException {
      return CalendarAccess.denied;
    }
  }

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<List<DeviceCalendarInfo>> calendars() async {
    final list = await _call<List<Object?>>('calendars') ?? const [];
    return [for (final m in list) if (m is Map) DeviceCalendarInfo.fromMap(m)];
  }

  @override
  Future<String?> insert(String calendarId, CalendarEventSpec event) =>
      _call<String>('insert', {'calendarId': calendarId, ...event.toMap()});

  @override
  Future<bool> update(String eventId, CalendarEventSpec event) async =>
      await _call<bool>('update', {'eventId': eventId, ...event.toMap()}) ?? false;

  @override
  Future<bool> delete(String eventId) async => await _call<bool>('delete', {'eventId': eventId}) ?? false;

  @override
  Future<bool> exists(String eventId) async {
    try {
      return await _channel.invokeMethod<bool>('exists', {'eventId': eventId}) ?? false;
    } on PlatformException catch (e) {
      // The calendar could not be read: the event may still be there.
      return e.code != 'PERMISSION';
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<List<BusyBlock>> busy(int fromMs, int toMs) async {
    final list = await _call<List<Object?>>('busy', {'fromMs': fromMs, 'toMs': toMs}) ?? const [];
    return [for (final m in list) if (m is Map) BusyBlock.fromMap(m)]..sort((a, b) => a.startMs.compareTo(b.startMs));
  }
}
