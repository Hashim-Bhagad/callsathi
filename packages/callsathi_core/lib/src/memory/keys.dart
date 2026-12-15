library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../dto/enums.dart';

/// `promise.extraction_key = hash(call_id, turn_idx, owed_by)`: the same
/// Promise found again by a reprocess updates its row instead of adding one.
String extractionKey(int callId, int turnIdx, OwedBy owedBy) =>
    sha256.convert(utf8.encode('$callId|$turnIdx|${owedBy.wire}')).toString();
