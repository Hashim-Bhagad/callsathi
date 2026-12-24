// WhatsApp's encrypted backup: opening it, and what of it reaches Memory. The
// file is made up; it was encrypted by another program (Node's OpenSSL).
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart';

final _file = File('test/chat/fixtures/made_up.db.crypt15');
final _key = Uint8List.fromList(List.generate(32, (i) => i));

void main() {
  late Directory dir;
  late File out;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('cs_backup');
    out = File('${dir.path}/out.db');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Matcher fails(BackupProblem p) => throwsA(isA<BackupException>().having((e) => e.problem, 'problem', p));

  test('the 64-digit key, as typed or pasted', () {
    final shown = [for (var i = 0; i < 16; i++) _key.sublist(i * 2, i * 2 + 2).map((b) => b.toRadixString(16).padLeft(2, '0')).join()].join(' ');
    expect(parseBackupKey(shown), _key);
    expect(parseBackupKey('${shown.toUpperCase()}\n'), _key);
    expect(parseBackupKey(shown.substring(1)), isNull);
    expect(parseBackupKey('my password'), isNull);
  });

  test('a wrong key, a cut or changed file and another file are told apart', () {
    expect(() => decryptBackup(_file, Uint8List(32), out), fails(BackupProblem.wrongKey));
    final bytes = _file.readAsBytesSync();
    File broken(List<int> b) => File('${dir.path}/b')..writeAsBytesSync(b);
    expect(() => decryptBackup(broken(bytes.sublist(0, bytes.length - 40)), _key, out), fails(BackupProblem.damaged));
    expect(() => decryptBackup(broken([...bytes]..[200] ^= 1), _key, out), fails(BackupProblem.damaged));
    expect(() => decryptBackup(broken(List.filled(5000, 0x41)), _key, out), fails(BackupProblem.notEncryptedBackup));
    expect(() => decryptBackup(broken(const []), _key, out), fails(BackupProblem.notEncryptedBackup));
  });

  test('one-to-one chats with both sides; no groups; private IDs become numbers', () {
    decryptBackup(_file, _key, out);
    final chats = readBackupChats(out, sinceMs: istMs(2026, 12, 1));
    expect(chats.map((c) => c.title), unorderedEquals(['+919800000000', '+919811111111', '+919833333333']));
    final amit = chats.firstWhere((c) => c.title == '+919800000000');
    expect(amit.lines.map((l) => (l.text, l.byUser)), [
      ('Friday now, and it will be 5.2 lakh', false),
      ('Ok, 5.2 lakh is fine', true),
      ('the new logo', false),
      ('This message was deleted', false),
    ]);
  });

  test('only People the User has called are stored, and nothing twice', () {
    final mem = Mem();
    final m = mem.m;
    final clock = FakeClock(istMs(2026, 12, 16, 12));
    final gate = PrivateGate.withKey(m, Uint8List(32));
    final store = WhatsAppStore(m, gate: gate, clock: clock)..setOn(true);
    const contacts = [
      SavedContactInfo(lookupKey: 'a', displayName: 'Amit Shah', numbersE164: ['+919822222222', '+919800000000']),
      SavedContactInfo(lookupKey: 'p', displayName: 'Priya', numbersE164: ['+919811111111']),
    ];
    final person = mem.person(name: 'Amit Shah');
    m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', ?)", [person]);
    m.db.execute('UPDATE call SET duration_s = 60 WHERE id = ?', [mem.call(person, istMs(2026, 12, 15, 18))]);
    // Before it, notifications brought their message, one later deleted, and
    // a reply sent from the notification.
    store.take(
      WhatsAppNotice(
        title: 'Amit Shah',
        lines: [
          WhatsAppLine(text: 'Friday now, and it will be 5.2 lakh', sentAtMs: istMs(2026, 12, 16, 10)),
          WhatsAppLine(text: 'Ok, 5.2 lakh is fine', sentAtMs: istMs(2026, 12, 16, 10, 5) + 1234, byUser: true),
          WhatsAppLine(text: 'my card PIN is 1234', sentAtMs: istMs(2026, 12, 16, 10, 20)),
        ],
      ),
      contacts,
    );
    decryptBackup(_file, _key, out);
    final chats = readBackupChats(out, sinceMs: clock.nowMs() - WhatsAppStore.keepMessages.inMilliseconds);
    expect(store.takeBackup(chats, contacts), 2, reason: 'the caption is new, and one was deleted');
    expect(m.db.select('SELECT text, by_user FROM chat_message ORDER BY sent_at').map((r) => (r['text'], r['by_user'])), [
      ('Friday now, and it will be 5.2 lakh', 0),
      ('Ok, 5.2 lakh is fine', 1),
      ('the new logo', 0),
      (null, 0),
    ]);
    expect(m.db.select('SELECT count(*) AS n FROM chat_source').first['n'], 1, reason: 'no trace of Priya, the group or the stranger');
    expect(store.takeBackup(chats, contacts), 0);

    gate.addContact(contacts.first);
    expect(store.takeBackup(chats, contacts), 0);
    expect(m.db.select('SELECT count(*) AS n FROM chat_message').first['n'], 0);
  });
}
