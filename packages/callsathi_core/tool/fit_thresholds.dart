// VoiceGuard threshold fit for the Dec 17 calibration calls (FINAL_PLAN 6.5).
//
// 1. On the phone: Debug, "Export all trust checks (CSV)", and save the file.
// 2. Write a labels file, one call per line (a range covers each id in it):
//        12-31,genuine
//        32-51,clone
//    Call ids are in each Call's address in the app (/calls/<id>).
// 3. dart run tool/fit_thresholds.dart --csv trust.csv --labels labels.csv
//
// Options: --holdout 0.25 (share of whole calls held out per label; 0 fits on
// every call, as for the venue re-fit), --seed 17, --out fitted.json (writes
// {model id: {t_lo, t_hi, c}}).
//
// Windows are fitted per model id, read from each window's `model`, on the
// app's own scale for that model (its `c` in TrustPolicy.seed). Models are
// never mixed: the XLS-R NPU build reads about 0.9 logit higher than int8.
//
// Prints the thresholds to set in Debug, "Threshold override", and the
// held-out report: false Be careful, the voice half of Likely scam, clone
// detection and time to detect, and VoiceGuard's p50 and p95 per window.
import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/src/trust/calibration.dart';

void main(List<String> argv) {
  final opts = <String, String>{};
  for (var i = 0; i < argv.length; i++) {
    final a = argv[i];
    if (!a.startsWith('--')) _usage('Unexpected argument "$a"');
    final eq = a.indexOf('=');
    if (eq > 0) {
      opts[a.substring(2, eq)] = a.substring(eq + 1);
    } else if (i + 1 < argv.length) {
      opts[a.substring(2)] = argv[++i];
    } else {
      _usage('$a needs a value');
    }
  }
  final known = {'csv', 'labels', 'holdout', 'seed', 'out'};
  final unknown = opts.keys.where((k) => !known.contains(k));
  if (unknown.isNotEmpty) _usage('Unknown option --${unknown.first}');
  final csv = opts['csv'] ?? _usage('--csv is required');
  final labelsPath = opts['labels'] ?? _usage('--labels is required');
  final holdout = double.tryParse(opts['holdout'] ?? '0.25');
  final seed = int.tryParse(opts['seed'] ?? '17');
  if (holdout == null || holdout < 0 || holdout >= 1) _usage('--holdout must be at least 0 and below 1');
  if (seed == null) _usage('--seed must be a whole number');

  final CalibrationReport report;
  try {
    report = calibrate(
      parseTrustCsv(File(csv).readAsStringSync()),
      parseLabels(File(labelsPath).readAsStringSync()),
      holdoutFraction: holdout,
      seed: seed,
    );
  } on FileSystemException catch (e) {
    stderr.writeln('Cannot read ${e.path}: ${e.osError?.message ?? e.message}');
    exit(2);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exit(2);
  }
  stdout.write(report.toText());
  final out = opts['out'];
  if (out != null) {
    File(out).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(report.toJson())}\n');
    stdout.writeln('\nWrote $out');
  }
}

Never _usage(String why) {
  stderr
    ..writeln(why)
    ..writeln('Usage: dart run tool/fit_thresholds.dart --csv trust.csv --labels labels.csv '
        '[--holdout 0.25] [--seed 17] [--out fitted.json]');
  exit(64);
}
