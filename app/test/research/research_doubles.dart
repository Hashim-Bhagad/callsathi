// Offline test doubles for research: no network, no plugins.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/queue.dart';
import 'package:callsathi/research/store.dart';
import 'package:callsathi_core/callsathi_core.dart' show Log, LogLevel;

/// The same request as core's fixture (test/fixtures/research/tmt_pune.json).
const tmt = ResearchFields(
  item: 'TMT bar',
  size: '10 mm',
  grade: 'Fe500',
  unit: ResearchUnit.kg,
  city: 'Pune',
  category: ResearchCategory.steel,
);
const tmtText = 'TMT bar 10 mm Fe500 price in Pune INR per kg';

/// Core's synthetic fixture: 5 pages, 3 publishers accepted.
Map<String, dynamic> fixture() =>
    jsonDecode(File('../packages/callsathi_core/test/fixtures/research/tmt_pune.json').readAsStringSync())
        as Map<String, dynamic>;

ResearchSearchResponse fixtureResponse() =>
    ResearchSearchResponse.fromJson((fixture()['response'] as Map).cast<String, Object?>());

final checked = DateTime.utc(2026, 12, 19, 4, 30);

ResearchSource page(String host, List<String> passages, {String? published, String title = 'Rates'}) => ResearchSource(
  url: 'https://$host/rates',
  publisher: host,
  title: title,
  passages: passages,
  publishedDate: published,
);

/// A 200 body for [tmt]; [sources] may be empty.
ResearchSearchResponse response(List<ResearchSource> sources, {String query = tmtText}) =>
    ResearchSearchResponse(query: query, checkedAt: checked, sources: sources);

/// One page with one dated, matching price line.
ResearchSource onePrice(String host, String price) =>
    page(host, ['Rates updated on 18 Dec 2026', '10 mm Fe500 TMT bar $price/kg plus GST in Pune']);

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
  Future<ResearchSearchResponse> search(ResearchRequest request) async {
    sent.add(request.query);
    if (answers.isEmpty) throw StateError('unexpected search');
    final next = answers.removeAt(0);
    if (next is Completer<ResearchSearchResponse>) return next.future;
    if (next is ResearchException) throw next;
    return next as ResearchSearchResponse;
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
