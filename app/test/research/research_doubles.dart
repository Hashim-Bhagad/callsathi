// Offline test doubles for research: no network, no plugins.
import 'dart:async';

import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/queue.dart';
import 'package:callsathi/research/store.dart';
import 'package:callsathi_core/callsathi_core.dart' show Log, LogLevel;

const tmt = ResearchQuery(item: 'TMT 10 mm', grade: 'Fe500', unit: 'kg', city: 'Pune');
const tmtText = 'TMT 10 mm Fe500 Pune INR per kg';

class TestClock {
  DateTime now = DateTime(2026, 12, 19, 10);
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

/// Scripted Worker: each search takes the next answer (a response, a
/// [ResearchException], or a Completer the test finishes later).
class ScriptedClient implements ResearchSearchClient {
  final List<Object> answers = [];
  final List<String> sent = [];

  @override
  Future<ResearchResponse> search(ResearchQuery query, String publicText) async {
    sent.add(publicText);
    if (answers.isEmpty) throw StateError('unexpected search');
    final next = answers.removeAt(0);
    if (next is Completer<ResearchResponse>) return next.future;
    if (next is ResearchException) throw next;
    return next as ResearchResponse;
  }
}

class RecordingScheduler implements ResearchScheduler {
  RecordingScheduler({this.available = true});
  bool available;
  final List<(String, Duration)> scheduled = [];
  final List<String> cancelled = [];

  @override
  Future<void> schedule(String jobId, {Duration delay = Duration.zero}) async {
    if (!available) throw StateError('no background work');
    scheduled.add((jobId, delay));
  }

  @override
  Future<void> cancel(String jobId) async => cancelled.add(jobId);
}

class CaptureLog implements Log {
  final List<(LogLevel, String)> lines = [];
  @override
  void log(String tag, LogLevel level, String message) => lines.add((level, '$tag $message'));

  /// Info and above: never the query, its fields, the source text or prices.
  void expectClean(List<String> secrets) {
    for (final (level, line) in lines) {
      if (level == LogLevel.debug) continue;
      for (final s in secrets) {
        if (line.toLowerCase().contains(s.toLowerCase())) throw StateError('log leaked "$s": $line');
      }
    }
  }
}

ResearchSourceRow row(
  String publisher,
  num? amount, {
  String unit = 'kg',
  String host = 'example.in',
  DateTime? dated,
  String span = 'TMT Fe500 10 mm Pune rate per kg',
}) => ResearchSourceRow(
  url: Uri.parse('https://$host/${publisher.toLowerCase().replaceAll(' ', '-')}'),
  publisher: publisher,
  fetchedAt: DateTime.utc(2026, 12, 19, 4, 30),
  span: span,
  effectiveDate: dated,
  item: 'TMT 10 mm Fe500',
  unit: unit,
  amount: amount,
  currency: 'INR',
);

ResearchResponse response(List<ResearchSourceRow> rows, {ResultOrigin origin = ResultOrigin.live}) => ResearchResponse(
  status: rows.isEmpty ? ResearchStatus.none : ResearchStatus.ok,
  checkedAt: DateTime.utc(2026, 12, 19, 4, 30),
  rows: rows,
  origin: origin,
);

class Harness {
  Harness({bool background = true}) : scheduler = RecordingScheduler(available: background) {
    store = ResearchStore(kv, now: clock.call);
    queue = ResearchQueue(store: store, client: client, scheduler: scheduler, log: log, online: () async => online);
  }

  final clock = TestClock();
  final kv = MemoryResearchKeyValue();
  final client = ScriptedClient();
  final RecordingScheduler scheduler;
  final log = CaptureLog();
  bool online = true;
  late final ResearchStore store;
  late final ResearchQueue queue;
}
