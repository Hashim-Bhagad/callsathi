import 'dart:convert';
import 'dart:math' as math;

import 'package:callsathi_core/src/trust/calibration.dart';
import 'package:callsathi_core/src/trust/policy.dart';
import 'package:test/test.dart';

const xlsr = appXlsrId;
const aasist = appAasistId;

/// Same header and quoting as `MemoryRepo.calibrationCsv` in the app.
const header = 'call_id,mistake,final_level,model_id,voice_live_p_max,voice_post_p_median,t_ms,kind,value,numbers_json';

String field(Object? v) {
  final s = '$v';
  return s.contains(RegExp('[",\n]')) ? '"${s.replaceAll('"', '""')}"' : s;
}

class Row {
  Row(this.callId, this.model, this.tMs, this.kind, this.value, this.numbers);
  final int callId;
  final String model;
  final int tMs;
  final String kind;
  final String value;
  final Map<String, Object> numbers;

  String get line =>
      [callId, 0, 'be_careful', model, 0.9, '', tMs, kind, value, jsonEncode(numbers)].map(field).join(',');
}

String csvOf(List<Row> rows) => '$header\n${rows.map((r) => r.line).join('\n')}\n';

double logitOf(double p) => math.log(p / (1 - p));

/// 12 windows, 2 s apart. The first two come from AASIST-L while XLS-R loads.
/// [endsWeak]: the last window is AASIST-L too, so the call's model id is it.
List<Row> callRows(int id, double Function() logit, {bool endsWeak = false}) {
  final model = endsWeak ? aasist : xlsr;
  return [
    for (var i = 0; i < 12; i++)
      Row(id, model, 2000 * (i + 1), 'voice', 'human', {
        'logit': logit(),
        't': 1700000000000 + i,
        'latency_ms': 400 + 10 * i,
        'p': 0.5,
        't_lo': 0.5,
        't_hi': 0.8,
        if (i < 2 || (endsWeak && i == 11)) 'weak': true,
      }),
    Row(id, model, 30000, 'level', 'be_careful', {'final': true}),
  ];
}

double Function() normal(math.Random r, double mean) => () {
  final u = 1 - r.nextDouble(), v = r.nextDouble();
  return mean + math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v);
};

GroupFit groupOf(CalibrationReport report, String model) => report.groups.singleWhere((g) => g.modelId == model);

void main() {
  group('CSV', () {
    test('quoted fields keep commas, quotes and line breaks', () {
      final rows = parseCsv('a,"b,c","say ""hi""","x\ny"\r\n1,,3,4\n\n');
      expect(rows, [
        ['a', 'b,c', 'say "hi"', 'x\ny'],
        ['1', '', '3', '4'],
      ]);
      expect(() => parseCsv('a,"open'), throwsFormatException);
    });

    test('reads voice windows from the Debug export and skips other kinds', () {
      final calls = parseTrustCsv(
        csvOf([
          Row(7, xlsr, 2000, 'voice', 'unknown', {'logit': -2.5, 'latency_ms': 612, 'weak': true}),
          Row(7, xlsr, 4000, 'lexicon', 'otp', {'strong': true}),
          Row(7, xlsr, 5000, 'liveness', 'passed', {'manual': false}),
          Row(7, xlsr, 6000, 'voice', 'human', {'logit': 1.25}),
          Row(8, aasist, 2000, 'voice', 'unknown', {}),
        ]),
      );
      expect(calls.keys, [7, 8]);
      final c = calls[7]!;
      expect(c.modelId, xlsr);
      expect(c.livenessPassed, isTrue);
      expect(c.windows.map((w) => (w.logit, w.tMs, w.weak, w.latencyMs)), [
        (-2.5, 2000, true, 612),
        (1.25, 6000, false, null),
      ]);
      expect(calls[8]!.windows, isEmpty, reason: 'a voice row without a logit is not a window');
      expect(() => parseTrustCsv('call_id,kind\n1,voice\n'), throwsFormatException);
    });
  });

  group('labels', () {
    test('ranges, aliases, a header and comments', () {
      final l = parseLabels('call_id,label\n1-3,genuine\n4,ai # the cloned voice\n\n5, Real\n6,clone\n');
      expect(l, {
        1: CallLabel.genuine,
        2: CallLabel.genuine,
        3: CallLabel.genuine,
        4: CallLabel.clone,
        5: CallLabel.genuine,
        6: CallLabel.clone,
      });
    });

    test('bad lines name the line', () {
      expect(() => parseLabels('1,maybe'), throwsA(isFormatException.having((e) => e.message, 'm', contains('line 1'))));
      expect(() => parseLabels('5-2,clone'), throwsFormatException);
      expect(() => parseLabels('x,clone'), throwsFormatException);
      expect(() => parseLabels('1-3,genuine\n2,clone'), throwsFormatException);
    });
  });

  group('fit rule', () {
    test('at most the rate reach the threshold, rounded up to 0.01', () {
      final ps = [for (var i = 0; i < 1000; i++) i / 1000];
      final hi = thresholdFor(ps, 0.01)!;
      final lo = thresholdFor(ps, 0.05)!;
      expect(hi, 0.99);
      expect(lo, 0.95);
      expect(rateAtOrAbove(ps, hi), lessThanOrEqualTo(0.01));
      expect(rateAtOrAbove(ps, lo), lessThanOrEqualTo(0.05));
      expect(rateAtOrAbove(ps, lo - 0.01), greaterThan(0.05), reason: 'the smallest step that meets the rate');
    });

    test('a value on a step boundary moves to the next step', () {
      expect(thresholdFor(List.filled(100, 0.3), 0.01), 0.31);
      expect(thresholdFor([0.1, 0.2, 0.3], 0.01), 0.31, reason: 'too few windows: just above the highest');
    });

    test('windows near 1.0 leave no threshold', () {
      expect(thresholdFor(List.filled(100, 0.995), 0.01), isNull);
      expect(thresholdFor([], 0.01), isNull);
    });
  });

  test('hold-out takes whole calls per label, the same for the same seed', () {
    final labels = {for (var i = 1; i <= 40; i++) i: i <= 20 ? CallLabel.genuine : CallLabel.clone};
    final a = holdOut(labels);
    expect(a.where((id) => id <= 20), hasLength(5));
    expect(a.where((id) => id > 20), hasLength(5));
    expect(holdOut(labels), a);
    expect(holdOut(labels, seed: 3), isNot(a));
    expect(holdOut(labels, fraction: 0), isEmpty);
    expect(holdOut({1: CallLabel.genuine, 2: CallLabel.genuine}), hasLength(1), reason: 'never every call');
  });

  test('replay follows the app: 2 of the last 3 XLS-R windows at T_hi', () {
    final c = CalCall(1, xlsr)
      ..windows.addAll([
        for (final (i, p, weak) in [(1, 0.9, true), (2, 0.9, true), (3, 0.9, false), (4, 0.9, false)])
          CalWindow(logit: logitOf(p), tMs: i * 1000, weak: weak),
      ]);
    const policy = TrustPolicy();
    final o = replay(c, CallLabel.clone, policy);
    expect(o.firstAiMs, 3000, reason: 'any model counts for Be careful');
    expect(o.firstAiStrongMs, 4000, reason: 'AASIST-L windows never count toward Likely scam');

    final weakOnly = CalCall(2, aasist)
      ..windows.addAll([for (var i = 1; i <= 5; i++) CalWindow(logit: logitOf(0.95), tMs: i * 1000, weak: true)]);
    final w = replay(weakOnly, CallLabel.clone, policy);
    expect((w.aiSeen, w.aiStrongSeen), (true, false));
  });

  group('calibrate', () {
    late CalibrationReport report;
    late Map<int, CalCall> calls;

    setUp(() {
      final r = math.Random(42);
      final rows = <Row>[
        for (var id = 1; id <= 20; id++) ...callRows(id, normal(r, -3), endsWeak: id <= 2),
        for (var id = 21; id <= 40; id++) ...callRows(id, normal(r, 3), endsWeak: id <= 22),
        ...callRows(99, normal(r, 0)),
      ];
      calls = parseTrustCsv(csvOf(rows));
      final labels = parseLabels('1-20,genuine\n21-40,clone\n50,clone\n');
      report = calibrate(calls, labels);
    });

    test('fits only on genuine windows of calls not held out', () {
      expect(report.heldOut, hasLength(10));
      final fitGenuine = [for (var id = 1; id <= 20; id++) if (!report.heldOut.contains(id)) calls[id]!];
      final strongCount = fitGenuine.fold(0, (n, c) => n + c.windows.where((w) => !w.weak).length);
      expect(report.groups.map((g) => g.modelId), unorderedEquals([xlsr, aasist]));
      expect(groupOf(report, xlsr).genuineWindows, hasLength(strongCount));

      for (final g in report.groups) {
        final t = g.fitted!;
        expect(rateAtOrAbove(g.genuineWindows, t.tHi), lessThanOrEqualTo(0.01));
        expect(rateAtOrAbove(g.genuineWindows, t.tLo), lessThanOrEqualTo(0.05));
        expect(t.tLo, lessThanOrEqualTo(t.tHi));
        for (final v in [t.tLo, t.tHi]) {
          expect((v * 100).round() / 100, v, reason: 'the Debug slider moves in 0.01 steps');
        }
      }
    });

    test('replays only held-out calls and finds the clones', () {
      expect(report.outcomes.map((o) => o.call.id).toSet(), report.heldOut);
      final clones = report.outcomes.where((o) => o.label == CallLabel.clone);
      expect(clones, hasLength(5));
      for (final o in clones) {
        expect(o.aiStrongSeen, isTrue, reason: 'call ${o.call.id}');
        expect(o.firstAiStrongMs, lessThanOrEqualTo(12000));
      }
      final genuine = report.outcomes.where((o) => o.label == CallLabel.genuine);
      expect(genuine.where((o) => o.aiStrongSeen), isEmpty);
    });

    test('JSON loads as the app policy, per model id', () {
      final j = report.toJson();
      expect(j.keys.toSet(), {xlsr, aasist});
      for (final v in j.values) {
        final t = ModelThresholds.fromJson((v! as Map).cast());
        expect(t.offset, 0, reason: 'the app has no offset for these models');
      }
    });

    test('the report says what to set and what it found', () {
      final text = report.toText();
      final t = groupOf(report, xlsr).fitted!;
      expect(
        text,
        contains('Debug, Threshold override for $xlsr: T_lo ${t.tLo.toStringAsFixed(2)}, T_hi ${t.tHi.toStringAsFixed(2)}'),
      );
      expect(text, contains('Fit on 15 genuine and 15 clone calls; held out 5 and 5'));
      expect(text, contains('Skipped 1 calls in the CSV with no label.'));
      expect(text, contains('1 labelled calls are not in the CSV.'));
      expect(text, contains('Detected (ai on XLS-R windows): 5 of 5'));
      expect(text, contains('$xlsr: p50 '));
      expect(text, isNot(contains('fake')));
      expect(text, isNot(contains('—')));
    });

    test('with nothing held out, every labelled call is replayed', () {
      final all = calibrate(calls, parseLabels('1-20,genuine\n21-40,clone'), holdoutFraction: 0);
      expect(all.heldOut, isEmpty);
      expect(all.outcomes, hasLength(40));
      expect(all.toText(), contains('All labelled calls (nothing held out)'));
    });

    test('a model no call ended on is still fitted', () {
      final endOnXlsr = {
        for (final e in calls.entries)
          if (e.value.modelId == xlsr) e.key: e.value,
      };
      final r = calibrate(endOnXlsr, parseLabels('3-20,genuine\n23-40,clone'));
      expect(r.toJson().keys, unorderedEquals([xlsr, aasist]));
    });

    test('too few genuine windows keeps the seed', () {
      final few = calibrate(calls, parseLabels('1-2,genuine\n21-40,clone'));
      expect(groupOf(few, xlsr).fitted, isNull);
      expect(few.toText(), contains('kept the seed (T_lo 0.50, T_hi 0.80)'));
      expect(few.toJson(), isEmpty);
    });
  });

  group('NPU windows are their own group', () {
    // int8 genuine windows near p 0.2, NPU genuine windows about 0.9 logit
    // higher (as the AI Hub run measured). Mixed, the int8 fit would move up.
    List<Row> rows(int id, String model, double Function() logit, {String? windowModel}) => [
      for (var i = 0; i < 12; i++)
        Row(id, model, 2000 * (i + 1), 'voice', 'human', {
          'logit': logit(),
          'model': windowModel ?? model,
          'latency_ms': model == npuXlsrModelId ? 60 : 400,
        }),
    ];

    final r = math.Random(5);
    final int8Genuine = normal(r, logitOf(0.15));
    double npuGenuine() => int8Genuine() + 0.9;
    final csv = csvOf([
      for (var id = 1; id <= 10; id++) ...rows(id, xlsr, int8Genuine),
      for (var id = 11; id <= 20; id++) ...rows(id, npuXlsrModelId, npuGenuine),
      for (var id = 21; id <= 24; id++) ...rows(id, xlsr, () => 4.0),
      for (var id = 25; id <= 28; id++) ...rows(id, npuXlsrModelId, () => 4.0),
    ]);
    final calls = parseTrustCsv(csv);
    final report = calibrate(calls, parseLabels('1-20,genuine\n21-28,clone'), holdoutFraction: 0);

    test('each window keeps its model from numbers_json', () {
      expect(calls[1]!.windows.every((w) => w.fitModelId == xlsr), isTrue);
      expect(calls[11]!.windows.every((w) => w.fitModelId == npuXlsrModelId), isTrue);
    });

    test('int8 and NPU windows are fitted apart, under their own ids', () {
      final int8 = groupOf(report, xlsr);
      final npu = groupOf(report, npuXlsrModelId);
      expect(report.groups, hasLength(2));
      expect(int8.genuineWindows, hasLength(120));
      expect(npu.genuineWindows, hasLength(120));
      expect(npu.fitted!.tHi, greaterThan(int8.fitted!.tHi));
      expect(report.toJson().keys, containsAll([xlsr, npuXlsrModelId]));
      final text = report.toText();
      expect(text, contains('Threshold override for $npuXlsrModelId'));
      expect(text, contains('$npuXlsrModelId: p50 60 ms'));
    });

    test('a call that fell from the NPU to int8 splits by window', () {
      final mixed = parseTrustCsv(
        csvOf([
          Row(1, xlsr, 2000, 'voice', 'human', {'logit': -1.0, 'model': npuXlsrModelId}),
          Row(1, xlsr, 4000, 'voice', 'human', {'logit': -2.0, 'model': xlsr}),
        ]),
      );
      expect(mixed[1]!.windows.map((w) => w.fitModelId), [npuXlsrModelId, xlsr]);
    });

    test('a window with no model of its own takes the call model (older exports)', () {
      final old = parseTrustCsv(
        csvOf([
          Row(1, npuXlsrModelId, 2000, 'voice', 'human', {'logit': -1.0}),
          Row(2, xlsr, 2000, 'voice', 'human', {'logit': -1.0}),
          Row(3, '', 2000, 'voice', 'human', {'logit': -1.0}),
          Row(4, xlsr, 2000, 'voice', 'human', {'logit': -1.0, 'weak': true}),
          Row(5, aasist, 2000, 'voice', 'human', {'logit': -1.0}),
        ]),
      );
      expect(old.values.map((c) => c.windows.single.fitModelId), [npuXlsrModelId, xlsr, xlsr, aasist, xlsr]);
    });

    test('an int8-only CSV has no NPU group', () {
      final only = calibrate(
        parseTrustCsv(csvOf([for (var id = 1; id <= 10; id++) ...rows(id, xlsr, int8Genuine)])),
        parseLabels('1-10,genuine'),
        holdoutFraction: 0,
      );
      expect(only.groups.single.modelId, xlsr);
    });

    test('the seed policy gives the NPU model its own entry, like int8', () {
      expect(TrustPolicy.seed.byModel[npuXlsrModelId], ModelThresholds.seed);
      expect(TrustPolicy.seed.forModel(npuXlsrModelId), const ModelThresholds(tLo: 0.5, tHi: 0.8, offset: 0));
      expect(TrustPolicy.seed.forModel(appXlsrId), ModelThresholds.seed);
    });
  });

  group('each voice model is fitted on its own, on the scale the app uses', () {
    List<Row> rows(int id, String model, List<double> logits) => [
      for (final (i, logit) in logits.indexed)
        Row(id, model, 2000 * (i + 1), 'voice', 'human', {'logit': logit, 'model': model}),
    ];

    /// 20 logits spread evenly over 2 on either side of [middle].
    List<double> around(double middle) => [for (var i = 0; i < 20; i++) middle - 2 + i * 4 / 19];

    CalibrationReport fit(List<Row> csv, String labels) =>
        calibrate(parseTrustCsv(csvOf(csv)), parseLabels(labels), holdoutFraction: 0);

    /// What the Guard builds from a Debug override: the two saved values and
    /// the model's own offset.
    ModelThresholds onPhone(CalibrationReport report, String model) {
      final j = (report.toJson()[model]! as Map).cast<String, Object?>();
      return ModelThresholds.fromJson({
        't_lo': j['t_lo'],
        't_hi': j['t_hi'],
        'c': TrustPolicy.seed.forModel(model).offset,
      });
    }

    for (final model in [
      voicePairV04ModelId,
      voicePairV04NpuModelId,
      voicePairModelId,
      npuXlsrModelId,
      appXlsrId,
    ]) {
      test('$model: a fit typed into Debug catches a voice just above the real ones', () {
        final report = fit([
          for (var id = 1; id <= 10; id++) ...rows(id, model, around(0)),
        ], '1-10,genuine');
        final t = onPhone(report, model);
        expect(t.probability(2.0), lessThan(t.tHi), reason: 'the highest real window');
        expect(t.probability(2.2), greaterThanOrEqualTo(t.tHi));
        expect(report.toJson()[model], t.toJson());
      });
    }

    test('models in one CSV do not move each other', () {
      final xlsrCalls = [for (var id = 1; id <= 5; id++) ...rows(id, appXlsrId, around(-2))];
      final v04Calls = [for (var id = 6; id <= 10; id++) ...rows(id, voicePairV04ModelId, around(1))];
      final mixed = fit([...xlsrCalls, ...v04Calls], '1-10,genuine').toJson();
      expect(mixed[appXlsrId], fit(xlsrCalls, '1-5,genuine').toJson()[appXlsrId]);
      expect(mixed[voicePairV04ModelId], fit(v04Calls, '6-10,genuine').toJson()[voicePairV04ModelId]);
    });

    test('a model with no labelled call gets no thresholds', () {
      final report = fit([
        for (var id = 1; id <= 5; id++) ...rows(id, appXlsrId, around(-2)),
        ...rows(6, voicePairModelId, around(1)),
      ], '1-5,genuine');
      expect(report.toJson().keys, [appXlsrId]);
      expect(report.toText(), isNot(contains('Threshold override for $voicePairModelId')));
    });

    test("too few genuine windows replays with that model's seed", () {
      final report = fit([
        // p 0.50 in the app; 0.88 without the model's offset.
        ...rows(1, voicePairV04ModelId, List.filled(6, 2.0)),
        ...rows(2, voicePairV04ModelId, List.filled(6, 5.0)),
      ], '1,genuine\n2,clone');
      expect(report.toText(), contains('kept the seed (T_lo 0.72, T_hi 0.92)'));
      expect(report.outcomes.map((o) => (o.unsureSeen, o.aiStrongSeen)), [(false, false), (false, true)]);
    });
  });
}
