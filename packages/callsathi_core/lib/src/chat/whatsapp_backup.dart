/// WhatsApp's own encrypted backup (`msgstore.db.crypt15`), opened with the
/// 64-digit key the User made in WhatsApp. It is the only place on the phone
/// that has the User's own replies.
///
/// The file: a protobuf header with its length in front, the database
/// (zlib, then AES-256-GCM), the 16-byte GCM tag, and an MD5 of all of it.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import 'whatsapp.dart' show WhatsAppLine, WhatsAppNotice;

enum BackupProblem {
  /// Not a backup made with a 64-digit key.
  notEncryptedBackup,

  /// The key does not open this file.
  wrongKey,

  /// Cut off or changed: WhatsApp may be writing it right now.
  damaged,

  /// Opened, but WhatsApp stores its messages in another way now.
  unknownLayout,
}

class BackupException implements Exception {
  const BackupException(this.problem);
  final BackupProblem problem;
  @override
  String toString() => 'BackupException(${problem.name})';
}

/// The 32 bytes of the key as WhatsApp shows it: 64 digits and letters a to f,
/// in groups. Null when it is not one.
Uint8List? parseBackupKey(String text) {
  final hex = text.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) return null;
  return Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
}

/// Writes the database inside [backup] to [out]. The caller deletes it: it
/// holds every chat. Slow for a big backup, so call it in its own isolate.
void decryptBackup(File backup, Uint8List key, File out) {
  final f = backup.openSync();
  RandomAccessFile? to;
  try {
    final size = f.lengthSync();
    final header = f.readSync(size < 1024 ? size : 1024);
    final (:iv, :end) = _header(header);
    final dataEnd = size - 32;
    if (dataEnd <= end) throw const BackupException(BackupProblem.damaged);

    f.setPositionSync(dataEnd);
    final tail = f.readSync(32);
    final cipher = _Gcm(_fileKey(key), iv);
    Digest? md5sum;
    final md5in = md5.startChunkedConversion(ChunkedConversionSink.withCallback((d) => md5sum = d.single))
      ..add(Uint8List.sublistView(header, 0, end));

    to = out.openSync(mode: FileMode.write);
    final file = to;
    final inflate = ZLibDecoder().startChunkedConversion(_Each(file.writeFromSync));
    var inflated = true;
    f.setPositionSync(end);
    for (var at = end; at < dataEnd;) {
      final n = dataEnd - at < _chunk ? dataEnd - at : _chunk;
      final data = f.readSync(n);
      if (data.length != n) throw const BackupException(BackupProblem.damaged);
      md5in.add(data);
      cipher.decrypt(data);
      if (inflated) {
        try {
          inflate.add(data);
        } on FormatException {
          inflated = false; // Which problem it is, the sums below say.
        }
      }
      at += n;
    }
    md5in
      ..add(Uint8List.sublistView(tail, 0, 16))
      ..close();
    if (!_same(md5sum!.bytes, Uint8List.sublistView(tail, 16))) throw const BackupException(BackupProblem.damaged);
    if (!_same(cipher.tag(), Uint8List.sublistView(tail, 0, 16))) throw const BackupException(BackupProblem.wrongKey);
    if (!inflated) throw const BackupException(BackupProblem.unknownLayout);
    try {
      inflate.close();
    } on FormatException {
      throw const BackupException(BackupProblem.unknownLayout);
    }
  } finally {
    f.closeSync();
    to?.closeSync();
  }
}

const _chunk = 1 << 20;

bool _same(List<int> a, List<int> b) {
  var d = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

class _Each implements Sink<List<int>> {
  _Each(this.write);
  final void Function(List<int>) write;
  @override
  void add(List<int> data) => write(data);
  @override
  void close() {}
}

/// The IV (field 3, then field 1) and where the header ends.
({Uint8List iv, int end}) _header(Uint8List b) {
  const no = BackupException(BackupProblem.notEncryptedBackup);
  (int, int) varint(int at, int end) {
    var v = 0;
    for (var shift = 0; shift < 35; shift += 7) {
      if (at >= end) throw no;
      final x = b[at++];
      v |= (x & 0x7f) << shift;
      if (x < 0x80) return (v, at);
    }
    throw no;
  }

  /// The bytes of field [want] in the message between [at] and [end].
  (int, int)? field(int at, int end, int want) {
    while (at < end) {
      final (tag, a) = varint(at, end);
      switch (tag & 7) {
        case 0:
          at = varint(a, end).$2;
        case 1:
          at = a + 8;
        case 5:
          at = a + 4;
        case 2:
          final (n, start) = varint(a, end);
          if (start + n > end) throw no;
          if (tag >> 3 == want) return (start, start + n);
          at = start + n;
        default:
          throw no;
      }
    }
    return null;
  }

  final (size, start) = varint(0, b.length);
  final end = start + size;
  if (size == 0 || end > b.length) throw no;
  final own = field(start, end, 3);
  final iv = own == null ? null : field(own.$1, own.$2, 1);
  if (iv == null || iv.$2 - iv.$1 != 16) throw no;
  return (iv: Uint8List.fromList(b.sublist(iv.$1, iv.$2)), end: end);
}

/// The key of the backup file, from the key the User has.
Uint8List _fileKey(Uint8List root) {
  final k = Hmac(sha256, Uint8List(32)).convert(root).bytes;
  return Uint8List.fromList(Hmac(sha256, k).convert([...utf8.encode('backup encryption'), 1]).bytes);
}

/// AES-256-GCM, a piece at a time: `package:cryptography` wants all of it in
/// memory, and a backup can be hundreds of MB.
class _Gcm {
  _Gcm(Uint8List key, Uint8List iv) : _aes = _Aes256(key) {
    final zero = Uint32List(4);
    _aes.encrypt(zero, _block);
    _table(_word64(_block[0], _block[1]), _word64(_block[2], _block[3]));
    // The first counter block of an IV that is not 12 bytes.
    final v = ByteData.sublistView(iv);
    _hash(v.getUint64(0), v.getUint64(8));
    _hash(0, 128);
    _first = Uint32List.fromList([_yh >>> 32, _yh & _mask, _yl >>> 32, _yl & _mask]);
    _counter = Uint32List.fromList(_first);
    _yh = _yl = 0;
  }

  static const _mask = 0xffffffff;
  static int _word64(int hi, int lo) => (hi << 32) | lo;

  final _Aes256 _aes;
  final _block = Uint32List(4);
  final _mh = Int64List(16), _ml = Int64List(16);
  late final Uint32List _first, _counter;
  int _yh = 0, _yl = 0, _length = 0;

  /// In place. Every piece but the last is a multiple of 16 bytes.
  void decrypt(Uint8List data) {
    final d = ByteData.sublistView(data);
    _length += data.length;
    final whole = data.length & ~15;
    for (var i = 0; i < whole; i += 16) {
      final h = d.getUint64(i), l = d.getUint64(i + 8);
      _hash(h, l);
      _next();
      d
        ..setUint64(i, h ^ _word64(_block[0], _block[1]))
        ..setUint64(i + 8, l ^ _word64(_block[2], _block[3]));
    }
    if (whole == data.length) return;
    final last = Uint8List(16)..setRange(0, data.length - whole, data, whole);
    final v = ByteData.sublistView(last);
    _hash(v.getUint64(0), v.getUint64(8));
    _next();
    for (var i = whole; i < data.length; i++) {
      data[i] ^= _block[(i - whole) >> 2] >>> (24 - 8 * ((i - whole) & 3)) & 0xff;
    }
  }

  void _next() {
    _counter[3] = _counter[3] + 1; // Wraps at 32 bits, as GCM says.
    _aes.encrypt(_counter, _block);
  }

  Uint8List tag() {
    _hash(0, _length * 8);
    _aes.encrypt(_first, _block);
    return (ByteData(16)
          ..setUint64(0, _yh ^ _word64(_block[0], _block[1]))
          ..setUint64(8, _yl ^ _word64(_block[2], _block[3])))
        .buffer
        .asUint8List();
  }

  // GHASH with a table of 16 multiples of the hash key (4 bits at a time).
  static final _reduce = Int64List.fromList([
    for (final r in const [
      0x0000, 0x1c20, 0x3840, 0x2460, 0x7080, 0x6ca0, 0x48c0, 0x54e0, //
      0xe100, 0xfd20, 0xd940, 0xc560, 0x9180, 0x8da0, 0xa9c0, 0xb5e0,
    ])
      r << 48,
  ]);

  void _table(int h, int l) {
    _mh[8] = h;
    _ml[8] = l;
    for (var i = 4; i > 0; i >>= 1) {
      final carry = l & 1;
      l = (h << 63) | (l >>> 1);
      h = (h >>> 1) ^ (carry == 0 ? 0 : 0xe1 << 56);
      _mh[i] = h;
      _ml[i] = l;
    }
    for (var i = 2; i < 16; i <<= 1) {
      for (var j = 1; j < i; j++) {
        _mh[i + j] = _mh[i] ^ _mh[j];
        _ml[i + j] = _ml[i] ^ _ml[j];
      }
    }
  }

  void _hash(int h, int l) {
    final xh = _yh ^ h, xl = _yl ^ l;
    final mh = _mh, ml = _ml, reduce = _reduce;
    var n = xl & 15;
    var zh = mh[n], zl = ml[n];
    for (var shift = 4; shift < 128; shift += 4) {
      final rem = zl & 15;
      n = (shift < 64 ? xl >>> shift : xh >>> (shift - 64)) & 15;
      zl = ((zh << 60) | (zl >>> 4)) ^ ml[n];
      zh = (zh >>> 4) ^ reduce[rem] ^ mh[n];
    }
    _yh = zh;
    _yl = zl;
  }
}

/// AES-256, encrypting only: all that GCM needs.
class _Aes256 {
  _Aes256(Uint8List key) {
    final v = ByteData.sublistView(key);
    for (var i = 0; i < 8; i++) {
      _k[i] = v.getUint32(i * 4);
    }
    int sub(int w) => _s[w >>> 24] << 24 | _s[w >>> 16 & 0xff] << 16 | _s[w >>> 8 & 0xff] << 8 | _s[w & 0xff];
    var rcon = 1;
    for (var i = 8; i < 60; i++) {
      var t = _k[i - 1];
      if (i % 8 == 0) {
        t = sub((t << 8 | t >>> 24) & 0xffffffff) ^ rcon << 24;
        rcon <<= 1;
      } else if (i % 8 == 4) {
        t = sub(t);
      }
      _k[i] = _k[i - 8] ^ t;
    }
  }

  final _k = Uint32List(60);
  static final Uint8List _s = _sbox();
  static final Uint32List _t0 = _rounds(0), _t1 = _rounds(8), _t2 = _rounds(16), _t3 = _rounds(24);

  static Uint8List _sbox() {
    final s = Uint8List(256);
    var p = 1, q = 1;
    do {
      p = (p ^ p << 1 ^ (p & 0x80 != 0 ? 0x11b : 0)) & 0xff; // times 3
      q ^= q << 1; // divided by 3
      q ^= q << 2;
      q = (q ^ q << 4) & 0xff;
      if (q & 0x80 != 0) q ^= 0x09;
      int r(int n) => (q << n | q >>> (8 - n)) & 0xff;
      s[p] = q ^ r(1) ^ r(2) ^ r(3) ^ r(4) ^ 0x63;
    } while (p != 1);
    s[0] = 0x63;
    return s;
  }

  static Uint32List _rounds(int turn) {
    final t = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      final s = _s[i], s2 = (s << 1 ^ (s & 0x80 != 0 ? 0x11b : 0)) & 0xff;
      final w = s2 << 24 | s << 16 | s << 8 | (s2 ^ s);
      t[i] = turn == 0 ? w : (w >>> turn | w << (32 - turn)) & 0xffffffff;
    }
    return t;
  }

  void encrypt(Uint32List from, Uint32List to) {
    final k = _k, t0 = _t0, t1 = _t1, t2 = _t2, t3 = _t3, s = _s;
    var a = from[0] ^ k[0], b = from[1] ^ k[1], c = from[2] ^ k[2], d = from[3] ^ k[3];
    for (var i = 4; i < 56; i += 4) {
      final e = t0[a >>> 24] ^ t1[b >>> 16 & 0xff] ^ t2[c >>> 8 & 0xff] ^ t3[d & 0xff] ^ k[i];
      final f = t0[b >>> 24] ^ t1[c >>> 16 & 0xff] ^ t2[d >>> 8 & 0xff] ^ t3[a & 0xff] ^ k[i + 1];
      final g = t0[c >>> 24] ^ t1[d >>> 16 & 0xff] ^ t2[a >>> 8 & 0xff] ^ t3[b & 0xff] ^ k[i + 2];
      d = t0[d >>> 24] ^ t1[a >>> 16 & 0xff] ^ t2[b >>> 8 & 0xff] ^ t3[c & 0xff] ^ k[i + 3];
      a = e;
      b = f;
      c = g;
    }
    int last(int w, int x, int y, int z, int i) =>
        (s[w >>> 24] << 24 | s[x >>> 16 & 0xff] << 16 | s[y >>> 8 & 0xff] << 8 | s[z & 0xff]) ^ k[i];
    to[0] = last(a, b, c, d, 56);
    to[1] = last(b, c, d, a, 57);
    to[2] = last(c, d, a, b, 58);
    to[3] = last(d, a, b, c, 59);
  }
}

// ---------------------------------------------------------------- the chats

/// The one-to-one chats in WhatsApp's database with messages since [sinceMs],
/// each as if a notification had shown them, but with both sides. Groups,
/// channels and status are never read.
List<WhatsAppNotice> readBackupChats(File database, {required int sinceMs}) {
  final db = sqlite3.open(database.path, mode: OpenMode.readOnly);
  try {
    bool has(String table) => db.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [table]).isNotEmpty;
    // A chat can be under a private ID (lid); this table has the number.
    final lid = has('jid_map');
    final rows = db.select(
      'SELECT ${lid ? 'coalesce(pn.user, j.user)' : 'j.user'} AS number, m.from_me, m.timestamp, m.message_type, m.text_data '
      'FROM message m JOIN chat c ON c._id = m.chat_row_id JOIN jid j ON j._id = c.jid_row_id '
      "${lid ? "LEFT JOIN jid_map jm ON jm.lid_row_id = j._id LEFT JOIN jid pn ON pn._id = jm.jid_row_id AND pn.server = 's.whatsapp.net' " : ''}"
      "WHERE m.timestamp >= ? AND (j.server = 's.whatsapp.net'${lid ? " OR (j.server = 'lid' AND pn.user IS NOT NULL)" : ''}) "
      'AND (m.message_type IN (0, 1, 3) AND length(m.text_data) > 0 OR m.message_type = $_revoked) ORDER BY m.timestamp, m._id',
      [sinceMs],
    );
    final chats = <String, List<WhatsAppLine>>{};
    for (final r in rows) {
      (chats['${r['number']}'] ??= []).add(
        WhatsAppLine(
          text: r['message_type'] == _revoked ? 'This message was deleted' : r['text_data'] as String,
          sentAtMs: r['timestamp'] as int,
          byUser: r['from_me'] == 1,
        ),
      );
    }
    return [for (final e in chats.entries) WhatsAppNotice(title: '+${e.key}', chatId: '${e.key}@s.whatsapp.net', lines: e.value)];
  } on SqliteException {
    throw const BackupException(BackupProblem.unknownLayout);
  } finally {
    db.close();
  }
}

/// `message.message_type` of a message deleted for everyone.
const _revoked = 15;
