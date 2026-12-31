import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart';

import '../phone_numbers.dart';

/// [ContactsSource] over flutter_contacts (ContactsContract). Numbers are
/// normalised to E.164; contacts without a dialable number are skipped.
///
/// Without Contacts access every caller reads as not saved (H7). That keeps
/// the call protected: the Trust check, the OTP shield and the Emergency SMS
/// still run, where a failed lookup used to switch them all off for every
/// call. Private numbers are still matched by number before any lookup. One
/// warning per process, without a number.
class DeviceContactsSource implements ContactsSource {
  DeviceContactsSource({Future<bool> Function()? permitted, this.log = const NullLog()})
    : _permitted = permitted ?? (() => Permission.contacts.isGranted);

  static const _props = {ContactProperty.phone, ContactProperty.favorite, ContactProperty.identifiers};
  static const _tag = 'Contacts';

  final Future<bool> Function() _permitted;
  final Log log;
  bool _warned = false;

  /// The last full read. [lookupByNumber] uses it for a few seconds, since a
  /// call-log scan looks up many numbers in a row.
  ({List<SavedContactInfo> contacts, DateTime at})? _lastRead;

  @override
  Future<List<SavedContactInfo>> all() async {
    if (!await _allowed()) return const [];
    final found = await _guarded(() => FlutterContacts.getAll(properties: _props));
    final contacts = [for (final c in found ?? const <Contact>[]) ?_toInfo(c)];
    _lastRead = (contacts: contacts, at: DateTime.now());
    return contacts;
  }

  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async {
    if (!await _allowed()) return null;
    final matches = await _guarded(
      () => FlutterContacts.getAll(properties: _props, filter: ContactFilter.phone(e164), limit: 5),
    );
    for (final c in matches ?? const <Contact>[]) {
      final info = _toInfo(c);
      if (info != null && info.numbersE164.contains(e164)) return info;
    }
    // The filter compares text. "98765 43210" saved without an Indian SIM has
    // no E.164 form in Android, so only our own reading of it matches.
    final last = _lastRead;
    final fresh = last != null && DateTime.now().difference(last.at).abs() < const Duration(seconds: 5);
    for (final info in fresh ? last.contacts : await all()) {
      if (info.numbersE164.contains(e164)) return info;
    }
    return null;
  }

  Future<bool> _allowed() async {
    if (await _permitted()) return true;
    if (!_warned) {
      _warned = true;
      log.log(_tag, LogLevel.warn, 'No Contacts access. Callers are treated as not saved.');
    }
    return false;
  }

  /// Access can be revoked between the check and the query: then the plugin
  /// throws, and the caller is still treated as not saved. Other errors are
  /// real failures and reach the brain, which fails closed.
  Future<List<Contact>?> _guarded(Future<List<Contact>> Function() query) async {
    try {
      return await query();
    } on PlatformException {
      if (await _allowed()) rethrow;
      return null;
    }
  }

  static SavedContactInfo? _toInfo(Contact c) {
    final numbers = <String>{for (final p in c.phones) ?toE164(p.normalizedNumber ?? p.number)}.toList();
    if (numbers.isEmpty) return null;
    final key = c.android?.identifiers?.lookupKey ?? c.id;
    if (key == null) return null;
    return SavedContactInfo(
      lookupKey: key,
      displayName: (c.displayName == null || c.displayName!.trim().isEmpty) ? numbers.first : c.displayName!.trim(),
      numbersE164: numbers,
      starred: c.android?.isFavorite ?? false,
    );
  }
}
