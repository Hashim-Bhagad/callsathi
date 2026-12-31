/// The Private gate (SPEC "Private gate first"): HMAC-SHA256 of the E.164
/// number, keyed by a Keystore key, checked before anything else.
///
/// A Private person leaves no trace in Memory apart from these HMACs and the
/// Saved contact lookup keys used to re-hash their numbers.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../ports/ports.dart';
import 'database.dart';
import 'tx.dart';
import 'values.dart';

/// What the gate hashes for a Private person's chat account, which has no
/// phone number: "slack:T1:U2".
String chatUserKey(String kind, String accountId, String userId) => '$kind:$accountId:$userId';

class PrivateGate {
  PrivateGate._(this._m, this._hmac);

  /// Loads the key once, so [isPrivate] is synchronous at ring time.
  static Future<PrivateGate> open(MemoryDatabase m, SecretStore secrets) async =>
      PrivateGate.withKey(m, await secrets.privateNumberKey());

  factory PrivateGate.withKey(MemoryDatabase m, Uint8List key) => PrivateGate._(m, Hmac(sha256, key));

  final MemoryDatabase _m;
  final Hmac _hmac;

  /// Hex HMAC of the normalised number.
  String hmacOf(String number) => _hmac.convert(utf8.encode(normaliseOrRaw(number))).toString();

  /// Checked first on every call event and every call-log entry.
  bool isPrivate(String number) =>
      _m.db.select('SELECT 1 FROM private_number WHERE hmac = ?', [hmacOf(number)]).isNotEmpty;

  bool isPrivateContact(String lookupKey) =>
      _m.db.select('SELECT 1 FROM private_contact WHERE lookup_key = ?', [lookupKey]).isNotEmpty;

  /// Whether [contact] is Private or could be. A Private person can come back
  /// as a contact the gate has not seen: saved only later, or renamed, which
  /// gives a new lookup key. So one Private number is enough, except for
  /// someone in Memory under this contact: they only share that number.
  bool isMaybePrivate(SavedContactInfo contact) =>
      isPrivateContact(contact.lookupKey) ||
      (contact.numbersE164.any(isPrivate) &&
          _m.db.select('SELECT 1 FROM person WHERE contact_lookup_key = ?', [contact.lookupKey]).isEmpty);

  void addNumbers(Iterable<String> numbers) => inTx(_m, () {
        for (final n in numbers) {
          _m.db.execute('INSERT OR IGNORE INTO private_number(hmac) VALUES (?)', [hmacOf(n)]);
        }
      });

  void removeNumbers(Iterable<String> numbers) => inTx(_m, () {
        for (final n in numbers) {
          _m.db.execute('DELETE FROM private_number WHERE hmac = ?', [hmacOf(n)]);
        }
      });

  static String _hmacsKey(String lookupKey) => 'private_contact_hmacs:$lookupKey';

  Set<String> _contactHmacs(String lookupKey) {
    final raw = _m.getMeta(_hmacsKey(lookupKey));
    if (raw == null) return <String>{};
    try {
      return {for (final h in jsonDecode(raw) as List) h as String};
    } on Object {
      return <String>{};
    }
  }

  void _recordHmacs(String lookupKey, Iterable<String> hmacs) {
    final all = {..._contactHmacs(lookupKey), ...hmacs};
    if (all.isNotEmpty) _m.setMeta(_hmacsKey(lookupKey), jsonEncode(all.toList()));
  }

  /// Onboarding pick (no Memory exists for them yet). To exclude someone who
  /// already has Memory, use `PersonLifecycle.markPrivate`, which erases it.
  void addContact(SavedContactInfo contact) => addContactKeys(contact.lookupKey, contact.numbersE164);

  /// Records [lookupKey] in `private_contact`, gates [keys] (phone numbers or
  /// chat user keys), and tracks those HMACs under [lookupKey] so
  /// [removeContact] can clear them later even if the contact changes or goes.
  void addContactKeys(String lookupKey, Iterable<String> keys) => inTx(_m, () {
        _m.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [lookupKey]);
        final hmacs = [for (final k in keys) hmacOf(k)];
        for (final h in hmacs) {
          _m.db.execute('INSERT OR IGNORE INTO private_number(hmac) VALUES (?)', [h]);
        }
        _recordHmacs(lookupKey, hmacs);
      });

  /// Moves a Private contact's lookup key and recorded HMACs to [newKeys]
  /// (when Android changes the key after a rename).
  void rekeyContact(String oldKey, Iterable<String> newKeys) => inTx(_m, () {
        final targets = [for (final k in newKeys) if (k != oldKey) k];
        if (targets.isEmpty) return;
        final recorded = _contactHmacs(oldKey);
        _m.db.execute('DELETE FROM private_contact WHERE lookup_key = ?', [oldKey]);
        _m.setMeta(_hmacsKey(oldKey), null);
        for (final k in targets) {
          _m.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [k]);
          _recordHmacs(k, recorded);
        }
      });

  /// Contacts in [contacts] that match a missing Private [oldKey] by a gated
  /// number and are not already a non-Private Person in Memory.
  List<SavedContactInfo> matchingRenamedContacts(
    String oldKey,
    Iterable<SavedContactInfo> contacts, {
    Set<String> excludeKeys = const {},
  }) {
    final recorded = _contactHmacs(oldKey);
    // For rows from an older version without recorded HMACs, avoid matching a
    // number that belongs to another Private contact still present in [contacts].
    final otherListedHmacs = recorded.isNotEmpty
        ? const <String>{}
        : {
            for (final c in contacts)
              if (excludeKeys.contains(c.lookupKey))
                for (final n in c.numbersE164) hmacOf(n),
          };
    return [
      for (final c in contacts)
        if (!excludeKeys.contains(c.lookupKey) &&
            isMaybePrivate(c) &&
            (recorded.isNotEmpty
                ? c.numbersE164.any((n) => recorded.contains(hmacOf(n)))
                : c.numbersE164.any((n) {
                    final h = hmacOf(n);
                    return !otherListedHmacs.contains(h) && isPrivate(n);
                  })))
          c,
    ];
  }

  void removeContact(SavedContactInfo contact) => inTx(_m, () {
        _m.db.execute('DELETE FROM private_contact WHERE lookup_key = ?', [contact.lookupKey]);
        final toRemove = {
          ..._contactHmacs(contact.lookupKey),
          for (final n in contact.numbersE164) hmacOf(n),
        };
        _m.setMeta(_hmacsKey(contact.lookupKey), null);
        if (toRemove.isEmpty) return;
        final stillOwned = <String>{};
        for (final r in _m.db.select('SELECT lookup_key FROM private_contact')) {
          stillOwned.addAll(_contactHmacs(r['lookup_key'] as String));
        }
        for (final h in toRemove.difference(stillOwned)) {
          _m.db.execute('DELETE FROM private_number WHERE hmac = ?', [h]);
        }
      });

  /// Re-hashes the numbers of every Private Saved contact (run on app open and
  /// when contacts change), so a new number added to a Private contact is
  /// gated too. Old HMACs are kept. Returns how many new HMACs were added.
  Future<int> resyncContacts(ContactsSource contacts) async => (await resyncContactNumbers(contacts)).added;

  /// [resyncContacts], and also returns the Private contacts' current
  /// numbers (normalised, as `person_phone` stores them), so a caller can
  /// match Memory against them in one query instead of hashing every
  /// number in Memory. Returns at once, without reading contacts, when no
  /// Saved contact is Private.
  Future<PrivateContactNumbers> resyncContactNumbers(ContactsSource contacts) async {
    final keys = {for (final r in _m.db.select('SELECT lookup_key FROM private_contact')) r['lookup_key'] as String};
    if (keys.isEmpty) return const PrivateContactNumbers(added: 0, numbers: {});
    final all = await contacts.all();
    return inTx(_m, () {
      // Read again: a contact made not Private while the list loaded stays so.
      final now = {for (final r in _m.db.select('SELECT lookup_key FROM private_contact')) r['lookup_key'] as String};
      keys.retainAll(now);
      final listed = {for (final c in all) c.lookupKey};
      final replacedKeys = <String, List<String>>{};
      for (final oldKey in [...keys]) {
        if (listed.contains(oldKey)) continue;
        final matches = matchingRenamedContacts(oldKey, all, excludeKeys: now);
        if (matches.isEmpty) continue;
        final recorded = _contactHmacs(oldKey);
        _m.db.execute('DELETE FROM private_contact WHERE lookup_key = ?', [oldKey]);
        _m.setMeta(_hmacsKey(oldKey), null);
        keys.remove(oldKey);
        now.remove(oldKey);
        for (final c in matches) {
          _m.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [c.lookupKey]);
          _recordHmacs(c.lookupKey, recorded);
          keys.add(c.lookupKey);
          now.add(c.lookupKey);
        }
        replacedKeys[oldKey] = [for (final c in matches) c.lookupKey];
      }
      var added = 0;
      final numbers = <String>{};
      for (final c in all) {
        if (!keys.contains(c.lookupKey)) continue;
        final hmacs = <String>[];
        for (final n in c.numbersE164) {
          numbers.add(normaliseOrRaw(n));
          final h = hmacOf(n);
          hmacs.add(h);
          _m.db.execute('INSERT OR IGNORE INTO private_number(hmac) VALUES (?)', [h]);
          added += _m.db.updatedRows;
        }
        _recordHmacs(c.lookupKey, hmacs);
      }
      return PrivateContactNumbers(added: added, numbers: numbers, replacedKeys: replacedKeys, contacts: all);
    });
  }
}

/// What [PrivateGate.resyncContactNumbers] found.
class PrivateContactNumbers {
  const PrivateContactNumbers({
    required this.added,
    required this.numbers,
    this.replacedKeys = const {},
    this.contacts = const [],
  });

  /// New HMACs written to `private_number`.
  final int added;

  /// Every number the Private Saved contacts have now, normalised.
  final Set<String> numbers;

  /// Missing Private lookup keys that matched renamed contacts on the phone.
  final Map<String, List<String>> replacedKeys;

  /// The Saved contacts read during this resync.
  final List<SavedContactInfo> contacts;
}
