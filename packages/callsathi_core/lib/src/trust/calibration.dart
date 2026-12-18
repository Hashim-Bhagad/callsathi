/// VoiceGuard threshold fit from the Debug screen's trust-check CSV
/// (FINAL_PLAN 6.5, SPEC ID-T-4). Pure Dart; the command line is
/// `tool/fit_thresholds.dart`.
///
/// The rule from the plan: fit on about three quarters of the calls and hold
/// out whole calls. `T_hi` is set so that at most 1% of genuine windows reach
/// it, `T_lo` at 5%. The held-out calls are then replayed through the app's
/// own k-of-n rules ([VoiceStateTracker]) to report false Be careful, the
/// voice half of Likely scam, and time to detect.
///
/// Thresholds are fitted on `sigmoid(logit)` with offset `c = 0`, because the
/// Debug override stores only `t_lo` and `t_hi`, and is rounded up to the
/// slider's 0.01 steps so the 1% and 5% limits still hold after rounding.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../dto/enums.dart';
import 'policy.dart';
import 'voice_state.dart';

enum CallLabel { genuine, clone }

/// One scored window from a `voice` trust event.
/// Which model scored a window. Each kind is fitted on its own: the NPU
/// build reads higher than int8, so mixing them would move both thresholds.
enum WindowKind { int8, npu, weak }

class CalWindow {
  const CalWindow({
    required this.logit,
    required this.tMs,
    this.weak = false,
    this.latencyMs,
    this.modelId,
    this.source = VoiceSource.other,
    this.spectraLogit,
    this.w2vLogit,
  });

  final double logit;

  /// Where the window's sound came from (`source` in numbers_json; older
  /// exports have none and read as [VoiceSource.other]).
  final VoiceSource source;

  /// The pair's halves, when the pack gave them.
  final double? spectraLogit;
  final double? w2vLogit;

  /// The window's own model (`model` in numbers_json), when recorded.
  final String? modelId;

  WindowKind get kind => weak ? WindowKind.weak : (modelId == appNpuId ? WindowKind.npu : WindowKind.int8);

  /// Milliseconds from the start of the call.
  final int tMs;

  /// Scored by AASIST-L, the fallback model.
  final bool weak;
  final int? latencyMs;

  double get p => 1 / (1 + math.exp(-logit));
}

class CalCall {
  CalCall(this.id, this.modelId);

  final int id;

  /// The model of the call's last window (the `call.model_id` column).
  final String modelId;
  final List<CalWindow> windows = [];

  /// A live check passed; the app stops counting earlier windows from then.
  bool livenessPassed = false;

  bool get lastWeak => windows.isNotEmpty && windows.last.weak;

  WindowKind? get lastKind => windows.isEmpty ? null : windows.last.kind;
}

/// RFC 4180 rows: quoted fields may hold commas, quotes and line breaks.
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  var any = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c != '"') {
        field.write(c);
      } else if (i + 1 < text.length && text[i + 1] == '"') {
        field.write('"');
        i++;
      } else {
        quoted = false;
      }
      continue;
    }
    if (c == '"') {
      quoted = true;
      any = true;
    } else if (c == ',') {
      row.add(field.toString());
      field.clear();
      any = true;
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      if (any || field.isNotEmpty) {
        row.add(field.toString());
        rows.add(row);
      }
      row = <String>[];
      field.clear();
      any = false;
    } else {
      field.write(c);
      any = true;
    }
  }
  if (quoted) throw const FormatException('CSV ends inside a quoted field');
  if (any || field.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}

/// Reads the Debug export ("Export all trust checks (CSV)").
Map<int, CalCall> parseTrustCsv(String text) {
  final rows = parseCsv(text);
  if (rows.isEmpty) throw const FormatException('The CSV is empty');
  final head = rows.first;
  int col(String name) {
    final i = head.indexOf(name);
    if (i < 0) throw FormatException('The CSV has no "$name" column. Is it the Debug trust-check export?');
    return i;
  }

  final cId = col('call_id'), cModel = col('model_id'), cT = col('t_ms'), cKind = col('kind');
  final cValue = col('value'), cNums = col('numbers_json');
  final calls = <int, CalCall>{};
  for (var r = 1; r < rows.length; r++) {
    final row = rows[r];
    if (row.length < head.length) throw FormatException('Row ${r + 1} has ${row.length} fields, not ${head.length}');
    final id = int.tryParse(row[cId]);
    if (id == null) throw FormatException('Row ${r + 1}: call_id "${row[cId]}" is not a number');
    final call = calls.putIfAbsent(id, () => CalCall(id, row[cModel]));
    final kind = row[cKind];
    if (kind == 'liveness' && row[cValue] == 'passed') call.livenessPassed = true;
    if (kind != 'voice') continue;
    final nums = row[cNums].isEmpty ? const <String, Object?>{} : (jsonDecode(row[cNums]) as Map).cast<String, Object?>();
    final logit = nums['logit'];
    if (logit is! num || !logit.isFinite) continue;
    call.windows.add(
      CalWindow(
        logit: logit.toDouble(),
        tMs: int.tryParse(row[cT]) ?? 0,
        weak: nums['weak'] == true,
        latencyMs: (nums['latency_ms'] as num?)?.round(),
        // Older exports dropped the window's model; the call's own model
        // (its last window) is the best guess there.
        modelId: nums['model'] as String? ?? (row[cModel].isEmpty ? null : row[cModel]),
        source: VoiceSource.fromWire(nums['source']),
        spectraLogit: (nums['spectra'] as num?)?.toDouble(),
        w2vLogit: (nums['w2v'] as num?)?.toDouble(),
      ),
    );
  }
  return calls;
}

/// `call_id,label` lines; a range such as `12-20,clone` covers each id in it.
/// Labels: genuine (or real, human) and clone (or ai). `#` starts a comment.
Map<int, CallLabel> parseLabels(String text) {
  final out = <int, CallLabel>{};
  final lines = const LineSplitter().convert(text);
  for (var n = 0; n < lines.length; n++) {
    final line = lines[n].split('#').first.trim();
    if (line.isEmpty) continue;
    final parts = line.split(',').map((s) => s.trim()).toList();
    if (parts.length != 2) throw FormatException('Labels line ${n + 1}: expected "call_id,label", got "$line"');
    if (n == 0 && parts[0] == 'call_id') continue;
    final label = switch (parts[1].toLowerCase()) {
      'genuine' || 'real' || 'human' => CallLabel.genuine,
      'clone' || 'ai' => CallLabel.clone,
      _ => throw FormatException('Labels line ${n + 1}: "${parts[1]}" is not genuine or clone'),
    };
    final range = RegExp(r'^(\d+)\s*-\s*(\d+)$').firstMatch(parts[0]);
    final (lo, hi) = range != null
        ? (int.parse(range[1]!), int.parse(range[2]!))
        : switch (int.tryParse(parts[0])) {
            final v? => (v, v),
            null => throw FormatException('Labels line ${n + 1}: "${parts[0]}" is not a call id'),
          };
    if (hi < lo) throw FormatException('Labels line ${n + 1}: the range ${parts[0]} runs backwards');
    for (var id = lo; id <= hi; id++) {
      final before = out[id];
      if (before != null && before != label) throw FormatException('Call $id is labelled both genuine and clone');
      out[id] = label;
    }
  }
  return out;
}

/// Whole calls held out per label, the same for the same [seed].
Set<int> holdOut(Map<int, CallLabel> labels, {double fraction = 0.25, int seed = 17}) {
  final out = <int>{};
  if (fraction <= 0) return out;
  for (final label in CallLabel.values) {
    final ids = [for (final e in labels.entries) if (e.value == label) e.key]..sort();
    if (ids.length < 2) continue;
    ids.shuffle(math.Random(seed + label.index));
    final n = math.min(ids.length - 1, math.max(1, (ids.length * fraction).round()));
    out.addAll(ids.take(n));
  }
  return out;
}

/// The smallest multiple of [step] that fewer than or equal to [rate] of
/// [ps] reach (`p >= t`). Null when even `1 - step` is reached too often.
double? thresholdFor(List<double> ps, double rate, {double step = 0.01}) {
  if (ps.isEmpty) return null;
  final desc = [...ps]..sort((a, b) => b.compareTo(a));
  final k = (rate * desc.length).floor();
  if (k >= desc.length) return step;
  final t = desc[k];
  var m = (t / step).floor() + 1;
  while (_steps(m, step) <= t) {
    m++;
  }
  while (m > 1 && _steps(m - 1, step) > t) {
    m--;
  }
  final v = _steps(m, step);
  return v > 1 - step + 1e-9 ? null : v;
}

double _steps(int m, double step) => double.parse((m * step).toStringAsFixed(6));

double rateAtOrAbove(List<double> ps, double t) => ps.isEmpty ? 0 : ps.where((p) => p >= t).length / ps.length;

/// Nearest-rank percentile.
num? percentile(List<num> xs, double q) {
  if (xs.isEmpty) return null;
  final s = [...xs]..sort();
  return s[math.max(0, (q * s.length).ceil() - 1)];
}

class GroupFit {
  GroupFit({
    required this.name,
    required this.kind,
    required this.modelIds,
    required this.genuineWindows,
    required this.thresholds,
    required this.saturated,
    this.idsFromCsv = true,
  });

  /// "XLS-R", "XLS-R on the NPU" or "AASIST-L".
  final String name;
  final WindowKind kind;
  final Set<String> modelIds;
  final List<double> genuineWindows;

  /// Null when there were too few genuine windows; the seed stays.
  final ModelThresholds? thresholds;

  /// Genuine windows sit so high that no 0.01 step meets the rate.
  final bool saturated;

  /// False when no call ended on this model and [modelIds] is the app's id.
  final bool idsFromCsv;
}

class CallOutcome {
  CallOutcome(this.call, this.label);

  final CalCall call;
  final CallLabel label;
  bool aiSeen = false;
  bool aiStrongSeen = false;
  bool unsureSeen = false;
  int? firstAiMs;
  int? firstAiStrongMs;
}

/// Replays [c]'s windows through the app's k-of-n rules.
CallOutcome replay(CalCall c, CallLabel label, TrustPolicy policy) {
  final o = CallOutcome(c, label);
  final tracker = VoiceStateTracker(policy: policy);
  for (final w in c.windows) {
    tracker.add(
      VoiceScore(
        logit: w.logit,
        modelId: _alias[w.kind]!,
        atMs: w.tMs,
        weakFallback: w.weak,
        source: w.source,
        spectraLogit: w.spectraLogit,
        w2vLogit: w.w2vLogit,
      ),
    );
    switch (tracker.state) {
      case VoiceState.ai:
        o.aiSeen = true;
        o.firstAiMs ??= w.tMs;
        if (tracker.aiIsStrong) {
          o.aiStrongSeen = true;
          o.firstAiStrongMs ??= w.tMs;
        }
      case VoiceState.unsure:
        o.unsureSeen = true;
      case VoiceState.human || VoiceState.unknown:
        break;
    }
  }
  return o;
}

const _alias = {WindowKind.int8: 'xlsr', WindowKind.npu: 'xlsr-npu', WindowKind.weak: 'aasist'};

/// The app's model ids (`ModelFiles` in the app), used for a group when no
/// call in the CSV ended on that model.
const appXlsrId = 'xlsr-aasist-indic-v0.1-int8';
const appAasistId = 'aasist-l-indic-v0.1';
const appNpuId = npuXlsrModelId;

class CalibrationReport {
  CalibrationReport({
    required this.calls,
    required this.labels,
    required this.heldOut,
    required this.groups,
    required this.outcomes,
    required this.hiRate,
    required this.loRate,
    required this.seed,
  });

  final Map<int, CalCall> calls;
  final Map<int, CallLabel> labels;
  final Set<int> heldOut;
  final List<GroupFit> groups;

  /// Held-out calls, or every labelled call when nothing is held out.
  final List<CallOutcome> outcomes;
  final double hiRate;
  final double loRate;
  final int seed;

  /// XLS-R int8 on the CPU.
  GroupFit get strong => groups.first;
  GroupFit get weak => groups.last;

  /// XLS-R on the NPU, when the CSV has any NPU windows.
  GroupFit? get npu => groups.where((g) => g.kind == WindowKind.npu).firstOrNull;

  /// `{model id: {t_lo, t_hi, c}}` for every fitted model.
  Map<String, Object?> toJson() => {
    for (final g in groups)
      if (g.thresholds != null)
        for (final id in g.modelIds) id: g.thresholds!.toJson(),
  };

  String toText() {
    final b = StringBuffer();
    final labelled = [for (final id in calls.keys) if (labels.containsKey(id)) id];
    final unlabelled = calls.length - labelled.length;
    final missing = labels.keys.where((id) => !calls.containsKey(id)).length;
    int count(CallLabel l, {required bool held}) =>
        labelled.where((id) => labels[id] == l && heldOut.contains(id) == held).length;

    b.writeln('VoiceGuard threshold fit (FINAL_PLAN 6.5)');
    b.writeln(
      'Calls: ${labelled.length} labelled in the CSV. '
      'Fit on ${count(CallLabel.genuine, held: false)} genuine and ${count(CallLabel.clone, held: false)} clone calls; '
      'held out ${count(CallLabel.genuine, held: true)} and ${count(CallLabel.clone, held: true)} (seed $seed).',
    );
    if (unlabelled > 0) b.writeln('Skipped $unlabelled calls in the CSV with no label.');
    if (missing > 0) b.writeln('$missing labelled calls are not in the CSV.');
    b.writeln();

    for (final g in groups) {
      final ids = g.idsFromCsv
          ? g.modelIds.join(', ')
          : "${g.modelIds.join(', ')} (the app's id; no call in the CSV ended on this model)";
      b.writeln('${g.name} windows, model $ids:');
      final t = g.thresholds;
      if (t == null) {
        b.writeln(
          '  ${g.saturated ? 'Genuine windows score too high for any threshold below 1.00' : 'Only ${g.genuineWindows.length} genuine windows'}; '
          'kept the seed (T_lo ${_f(ModelThresholds.seed.tLo)}, T_hi ${_f(ModelThresholds.seed.tHi)}).',
        );
      } else {
        b.writeln(
          '  Fitted on ${g.genuineWindows.length} genuine windows: '
          'T_lo ${_f(t.tLo)} (${_pct(rateAtOrAbove(g.genuineWindows, t.tLo))} of them at or above), '
          'T_hi ${_f(t.tHi)} (${_pct(rateAtOrAbove(g.genuineWindows, t.tHi))}).',
        );
        if (g.genuineWindows.length < (1 / hiRate).ceil()) {
          b.writeln(
            '  Fewer than ${(1 / hiRate).ceil()} genuine windows, so T_hi only sits just above the highest one.',
          );
        }
        for (final id in g.modelIds) {
          b.writeln('  On the phone: Debug, Threshold override for $id: T_lo ${_f(t.tLo)}, T_hi ${_f(t.tHi)}, Save override.');
        }
      }
      b.writeln();
    }

    final heldNote = heldOut.isEmpty ? 'All labelled calls (nothing held out)' : 'Held-out calls';
    b.writeln("$heldNote, replayed through the app's k-of-n rules:");
    final genuine = outcomes.where((o) => o.label == CallLabel.genuine).toList();
    final clone = outcomes.where((o) => o.label == CallLabel.clone).toList();
    String ids(Iterable<CallOutcome> os) => os.map((o) => o.call.id).join(', ');
    if (genuine.isNotEmpty) {
      final careful = genuine.where((o) => o.aiSeen);
      final strong = genuine.where((o) => o.aiStrongSeen);
      final unsure = genuine.where((o) => o.unsureSeen);
      b.writeln('  Genuine (${genuine.length}):');
      b.writeln('    Be careful from the voice: ${careful.length}${careful.isEmpty ? '' : ' (calls ${ids(careful)})'}');
      b.writeln(
        '    Voice half of Likely scam (ai on XLS-R windows; Likely scam also needs a request for money or a code): '
        '${strong.length}${strong.isEmpty ? '' : ' (calls ${ids(strong)})'}',
      );
      b.writeln('    Reached "might be AI-made": ${unsure.length}');
      for (final g in groups) {
        if (g.kind == WindowKind.weak) continue;
        final ws = [for (final o in genuine) for (final w in o.call.windows) if (w.kind == g.kind) w.p];
        if (g.kind == WindowKind.npu && ws.isEmpty) continue;
        final fit = g.thresholds ?? ModelThresholds.seed;
        b.writeln(
          '    ${g.name} windows: ${ws.length}; ${_pct(rateAtOrAbove(ws, fit.tHi))} at or above T_hi, '
          '${_pct(rateAtOrAbove(ws, fit.tLo))} at or above T_lo.',
        );
      }
    }
    if (clone.isNotEmpty) {
      final found = clone.where((o) => o.aiStrongSeen).toList();
      final times = [for (final o in found) o.firstAiStrongMs!];
      final missed = clone.where((o) => !o.aiStrongSeen);
      b.writeln('  Clone (${clone.length}):');
      b.writeln('    Detected (ai on XLS-R windows): ${found.length} of ${clone.length}');
      if (times.isNotEmpty) {
        b.writeln(
          '    Time to detect from call start: median ${_s(percentile(times, 0.5)!.toInt())}, slowest ${_s(times.reduce(math.max))}',
        );
      }
      if (missed.isNotEmpty) b.writeln('    Missed: calls ${ids(missed)}');
      final carefulOnly = clone.where((o) => o.aiSeen && !o.aiStrongSeen);
      if (carefulOnly.isNotEmpty) b.writeln('    Be careful only through AASIST-L: calls ${ids(carefulOnly)}');
    }
    final rebased = outcomes.where((o) => o.call.livenessPassed);
    if (rebased.isNotEmpty) {
      b.writeln(
        '  Calls ${ids(rebased)} passed a live check. The app stops counting earlier windows from then; '
        'this replay counts every window.',
      );
    }
    b.writeln();

    b.writeln('VoiceGuard time per window, all calls in the CSV:');
    for (final g in groups) {
      final ms = [
        for (final c in calls.values)
          for (final w in c.windows)
            if (w.kind == g.kind && w.latencyMs != null) w.latencyMs!,
      ];
      b.writeln(
        ms.isEmpty
            ? '  ${g.name}: no timings'
            : '  ${g.name}: p50 ${percentile(ms, 0.5)} ms, p95 ${percentile(ms, 0.95)} ms (${ms.length} windows)',
      );
    }
    return b.toString();
  }

  static String _f(double v) => v.toStringAsFixed(2);
  static String _pct(double r) => '${(r * 100).toStringAsFixed(1)}%';
  static String _s(int ms) => '${(ms / 1000).toStringAsFixed(1)} s';
}

/// Fits both window groups and replays the held-out calls.
///
/// A group needs at least [minWindows] genuine fit windows; otherwise the
/// seed stays for it.
CalibrationReport calibrate(
  Map<int, CalCall> calls,
  Map<int, CallLabel> labels, {
  double hiRate = 0.01,
  double loRate = 0.05,
  double holdoutFraction = 0.25,
  int seed = 17,
  int minWindows = 20,
}) {
  final present = {
    for (final e in labels.entries)
      if (calls.containsKey(e.key)) e.key: e.value,
  };
  final held = holdOut(present, fraction: holdoutFraction, seed: seed);

  GroupFit fit(String name, WindowKind kind, String appId) {
    final ps = [
      for (final e in present.entries)
        if (e.value == CallLabel.genuine && !held.contains(e.key))
          for (final w in calls[e.key]!.windows)
            if (w.kind == kind) w.p,
    ];
    final seen = {
      for (final c in calls.values)
        if (c.lastKind == kind && c.modelId.isNotEmpty) c.modelId,
    };
    final ids = seen.isEmpty ? {appId} : seen;
    GroupFit result(ModelThresholds? t, {bool saturated = false}) => GroupFit(
      name: name,
      kind: kind,
      modelIds: ids,
      genuineWindows: ps,
      thresholds: t,
      saturated: saturated,
      idsFromCsv: seen.isNotEmpty,
    );
    if (ps.length < minWindows) return result(null);
    final hi = thresholdFor(ps, hiRate);
    final lo = thresholdFor(ps, loRate);
    if (hi == null || lo == null) return result(null, saturated: true);
    return result(ModelThresholds(tLo: math.min(lo, hi), tHi: hi));
  }

  final strong = fit('XLS-R', WindowKind.int8, appXlsrId);
  // Only when the CSV holds NPU windows, so an int8-only fit reads as before.
  final anyNpu = calls.values.any((c) => c.windows.any((w) => w.kind == WindowKind.npu));
  final npu = anyNpu ? fit('XLS-R on the NPU', WindowKind.npu, appNpuId) : null;
  final weak = fit('AASIST-L', WindowKind.weak, appAasistId);
  final policy = TrustPolicy(
    byModel: {
      _alias[WindowKind.int8]!: strong.thresholds ?? ModelThresholds.seed,
      _alias[WindowKind.npu]!: npu?.thresholds ?? ModelThresholds.seed,
      _alias[WindowKind.weak]!: weak.thresholds ?? ModelThresholds.seed,
    },
  );
  final evalIds = held.isEmpty ? present.keys : held;
  final outcomes = [
    for (final id in evalIds.toList()..sort()) replay(calls[id]!, present[id]!, policy),
  ];
  return CalibrationReport(
    calls: calls,
    labels: labels,
    heldOut: held,
    groups: [strong, ?npu, weak],
    outcomes: outcomes,
    hiRate: hiRate,
    loRate: loRate,
    seed: seed,
  );
}
