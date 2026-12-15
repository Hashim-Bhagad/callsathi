import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_contacts/flutter_contacts.dart';

import '../phone_numbers.dart';

/// [ContactsSource] over flutter_contacts (ContactsContract). Numbers are
/// normalised to E.164; contacts without a dialable number are skipped.
class DeviceContactsSource implements ContactsSource {
  static const _props = {ContactProperty.phone, ContactProperty.favorite, ContactProperty.identifiers};

  @override
  Future<List<SavedContactInfo>> all() async {
    final contacts = await FlutterContacts.getAll(properties: _props);
    return [for (final c in contacts) ?_toInfo(c)];
  }

  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async {
    final matches = await FlutterContacts.getAll(properties: _props, filter: ContactFilter.phone(e164), limit: 5);
    for (final c in matches) {
      final info = _toInfo(c);
      if (info != null && info.numbersE164.contains(e164)) return info;
    }
    return null;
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
