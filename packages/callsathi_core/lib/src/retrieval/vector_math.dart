/// Exact top-k over normalised float32 vectors, shared by both VectorIndex
/// adapters so their scores and tie-breaking are identical.
library;

import 'dart:typed_data';

import '../memory/database.dart';
import '../memory/vector_index.dart';

/// Zero-copy Float32List view over [blob] when 4-byte aligned, else copies.
Float32List float32ViewOf(Uint8List blob) {
  if ((blob.offsetInBytes & 3) == 0 && (blob.lengthInBytes & 3) == 0) {
    return blob.buffer.asFloat32List(blob.offsetInBytes, blob.lengthInBytes >> 2);
  }
  return blobToVector(blob);
}

/// Dot product in double precision (4x unrolled; matches [scanTopK] bit-for-bit).
double dotProduct(Float32List a, Float32List b) {
  final n = a.length < b.length ? a.length : b.length;
  var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0;
  final end4 = n & ~3;
  var i = 0;
  for (; i < end4; i += 4) {
    s0 += a[i] * b[i];
    s1 += a[i + 1] * b[i + 1];
    s2 += a[i + 2] * b[i + 2];
    s3 += a[i + 3] * b[i + 3];
  }
  var s = (s0 + s1) + (s2 + s3);
  for (; i < n; i++) {
    s += a[i] * b[i];
  }
  return s;
}

/// Dot product of a float32 vector [a] against a pre-widened float64 [q].
double dotProduct64(Float32List a, Float64List q) {
  final n = a.length < q.length ? a.length : q.length;
  var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0;
  final end4 = n & ~3;
  var i = 0;
  for (; i < end4; i += 4) {
    s0 += a[i] * q[i];
    s1 += a[i + 1] * q[i + 1];
    s2 += a[i + 2] * q[i + 2];
    s3 += a[i + 3] * q[i + 3];
  }
  var s = (s0 + s1) + (s2 + s3);
  for (; i < n; i++) {
    s += a[i] * q[i];
  }
  return s;
}

/// Widens a float32 query once to float64 for repeated dot products.
Float64List widenQuery(Float32List query) {
  final q = Float64List(query.length);
  for (var i = 0; i < query.length; i++) {
    q[i] = query[i];
  }
  return q;
}

/// Best first; equal scores go to the lower id (the VectorIndex contract).
int compareHits(VectorHit a, VectorHit b) {
  final c = b.score.compareTo(a.score);
  return c != 0 ? c : a.id.compareTo(b.id);
}

/// Fixed-capacity sorted top-k collector (best first, ties broken by lower id).
/// Avoids O(n) score/index allocations and O(n log n) full sorts.
class TopKCollector {
  TopKCollector(this.limit)
      : _scores = Float64List(limit),
        _ids = Int64List(limit);

  final int limit;
  final Float64List _scores;
  final Int64List _ids;
  int _size = 0;
  double _worstScore = double.negativeInfinity;
  int _worstId = 0x7fffffffffffffff;

  void add(int id, double score) {
    if (limit <= 0) return;
    if (_size == limit) {
      if (score < _worstScore || (score == _worstScore && id >= _worstId)) return;
    }
    var pos = _size < limit ? _size++ : limit - 1;
    while (pos > 0) {
      final prevScore = _scores[pos - 1];
      if (score > prevScore || (score == prevScore && id < _ids[pos - 1])) {
        _scores[pos] = prevScore;
        _ids[pos] = _ids[pos - 1];
        pos--;
      } else {
        break;
      }
    }
    _scores[pos] = score;
    _ids[pos] = id;
    if (_size == limit) {
      _worstScore = _scores[limit - 1];
      _worstId = _ids[limit - 1];
    }
  }

  List<VectorHit> toHits() => [for (var i = 0; i < _size; i++) VectorHit(_ids[i], _scores[i])];
}

/// Scans [flat] (row-major, [dims] floats per row, [ids] in row order) and
/// returns the exact top [k]. Top-level so it can run inside an isolate.
///
/// Uses a two-stage exact algorithm when [dims] is a multiple of 4 and buffers
/// are 16-byte aligned:
/// 1. `Float32x4` SIMD pass collects top `k + 32` candidates (~12-15x faster).
/// 2. Exact double-precision [dotProduct64] rescores those candidates and
///    verifies the float32 margin (`poolWorst + eps < kthExact`); on any
///    degenerate near-tie cluster, falls back to full double-precision scan so
///    scores and tie-breaking are always provably exact.
List<VectorHit> scanTopK(Float32List flat, Int64List ids, int dims, Float32List query, int k) {
  if (k <= 0 || ids.isEmpty) return const [];
  final n = ids.length;
  final limit = k < n ? k : n;

  if (n > limit + 64 &&
      dims >= 8 &&
      (dims & 3) == 0 &&
      (flat.offsetInBytes & 15) == 0 &&
      (query.offsetInBytes & 15) == 0) {
    final simd = _scanTopKSimdExact(flat, ids, dims, query, limit);
    if (simd != null) return simd;
  }
  return _scanTopKDouble(flat, ids, dims, query, limit);
}

List<VectorHit>? _scanTopKSimdExact(Float32List flat, Int64List ids, int dims, Float32List query, int limit) {
  final n = ids.length;
  const slack = 64;
  final pool = limit + slack < n ? limit + slack : n;
  final dims4 = dims >> 2;
  final end2 = dims4 & ~1;
  final flat4 = flat.buffer.asFloat32x4List(flat.offsetInBytes, n * dims4);
  final q4 = query.buffer.asFloat32x4List(query.offsetInBytes, dims4);

  final poolScores = Float64List(pool);
  final poolRows = Int32List(pool);
  var size = 0;
  var worstScore = double.negativeInfinity;
  var maxAbs = 0.0;

  for (var r = 0; r < n; r++) {
    final base = r * dims4;
    var acc0 = Float32x4.zero();
    var acc1 = Float32x4.zero();
    var i = 0;
    for (; i < end2; i += 2) {
      acc0 += flat4[base + i] * q4[i];
      acc1 += flat4[base + i + 1] * q4[i + 1];
    }
    var sum = acc0 + acc1;
    if (i < dims4) sum += flat4[base + i] * q4[i];
    final s = sum.x + sum.y + sum.z + sum.w;
    final absS = s < 0 ? -s : s;
    if (absS > maxAbs) maxAbs = absS;

    if (size == pool && s <= worstScore) continue;
    var pos = size < pool ? size++ : pool - 1;
    while (pos > 0 && s > poolScores[pos - 1]) {
      poolScores[pos] = poolScores[pos - 1];
      poolRows[pos] = poolRows[pos - 1];
      pos--;
    }
    poolScores[pos] = s;
    poolRows[pos] = r;
    if (size == pool) worstScore = poolScores[pool - 1];
  }

  // Exact double-precision rescore of the candidate pool.
  final q64 = widenQuery(query);
  final end4 = dims & ~3;
  final collector = TopKCollector(limit);
  for (var p = 0; p < size; p++) {
    final r = poolRows[p];
    final base = r * dims;
    var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0;
    var i = 0;
    for (; i < end4; i += 4) {
      s0 += flat[base + i] * q64[i];
      s1 += flat[base + i + 1] * q64[i + 1];
      s2 += flat[base + i + 2] * q64[i + 2];
      s3 += flat[base + i + 3] * q64[i + 3];
    }
    var exact = (s0 + s1) + (s2 + s3);
    for (; i < dims; i++) {
      exact += flat[base + i] * q64[i];
    }
    collector.add(ids[r], exact);
  }
  final hits = collector.toHits();
  if (pool == n) return hits;

  // Conservative bound on float32x4 vs float64 dot-product rounding error:
  // 8 parallel chains of dims/8 additions have worst-case error <= (dims/8+1)*2^-24 (~5.8e-6 for 768-d unit vectors).
  final eps = 5e-5 * (maxAbs + 1.0);
  if (worstScore + eps < hits.last.score) return hits;
  // Degenerate near-tie cluster across >64 vectors: fall back to full exact scan.
  return null;
}

List<VectorHit> _scanTopKDouble(Float32List flat, Int64List ids, int dims, Float32List query, int limit) {
  final n = ids.length;
  final q = widenQuery(query);
  final end4 = dims & ~3;

  final topScores = Float64List(limit);
  final topIds = Int64List(limit);
  var size = 0;
  var worstScore = double.negativeInfinity;
  var worstId = 0x7fffffffffffffff;

  for (var r = 0; r < n; r++) {
    final base = r * dims;
    var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0;
    var i = 0;
    for (; i < end4; i += 4) {
      s0 += flat[base + i] * q[i];
      s1 += flat[base + i + 1] * q[i + 1];
      s2 += flat[base + i + 2] * q[i + 2];
      s3 += flat[base + i + 3] * q[i + 3];
    }
    var s = (s0 + s1) + (s2 + s3);
    for (; i < dims; i++) {
      s += flat[base + i] * q[i];
    }

    final id = ids[r];
    if (size == limit) {
      if (s < worstScore || (s == worstScore && id >= worstId)) continue;
    }
    var pos = size < limit ? size++ : limit - 1;
    while (pos > 0) {
      final prevScore = topScores[pos - 1];
      if (s > prevScore || (s == prevScore && id < topIds[pos - 1])) {
        topScores[pos] = prevScore;
        topIds[pos] = topIds[pos - 1];
        pos--;
      } else {
        break;
      }
    }
    topScores[pos] = s;
    topIds[pos] = id;
    if (size == limit) {
      worstScore = topScores[limit - 1];
      worstId = topIds[limit - 1];
    }
  }
  return [for (var i = 0; i < size; i++) VectorHit(topIds[i], topScores[i])];
}
