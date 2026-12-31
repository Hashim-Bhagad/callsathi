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

  /// Onboarding pick (no Memory exists for them yet). To exclude someone who
  /// already has Memory, use `PersonLifecycle.markPrivate`, which erases it.
  void addContact(SavedContactInfo contact) => inTx(_m, () {
        _m.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [contact.lookupKey]);
        addNumbers(contact.numbersE164);
      });

  void removeContact(SavedContactInfo contact) => inTx(_m, () {
        _m.db.execute('DELETE FROM private_contact WHERE lookup_key = ?', [contact.lookupKey]);
        removeNumbers(contact.numbersE164);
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
      var added = 0;
      final numbers = <String>{};
      for (final c in all) {
        if (!keys.contains(c.lookupKey)) continue;
        for (final n in c.numbersE164) {
          numbers.add(normaliseOrRaw(n));
          _m.db.execute('INSERT OR IGNORE INTO private_number(hmac) VALUES (?)', [hmacOf(n)]);
          added += _m.db.updatedRows;
        }
      }
      return PrivateContactNumbers(added: added, numbers: numbers);
    });
  }
}

/// What [PrivateGate.resyncContactNumbers] found.
class PrivateContactNumbers {
  const PrivateContactNumbers({required this.added, required this.numbers});

  /// New HMACs written to `private_number`.
  final int added;

  /// Every number the Private Saved contacts have now, normalised.
  final Set<String> numbers;
}
