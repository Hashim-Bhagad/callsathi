// Jobs M4: offline with a remote job due, the idle Guard must not drain (and
// write) every second.
import 'package:callsathi_core/memory.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteTraceCallback, SqliteTraceStatement;
import 'package:test/test.dart';

import 'script.dart';

void main() {
  test('offline with a due stt_submit, the idle Guard neither drains every second nor commits', () async {
    final h = Script();
    addTearDown(h.close);
    await h.init();
    h.network.online = false;
    await h.advance(1000);
    final drains = <String>[];
    h.db.db.trace = SqliteTraceCallback((t) {
      final sql = t is SqliteTraceStatement ? t.sql ?? '' : '';
      if (sql.contains('FROM job') && sql.contains('next_run_at <=')) drains.add(sql);
      return 0;
    }, row: false, profile: false);
    addTearDown(() => h.db.db.trace = null);
    var commits = 0;
    final sub = h.db.db.commits.listen((_) => commits++);
    addTearDown(sub.cancel);

    h.store.jobs.enqueue(JobKind.sttSubmit, payload: {'rev': 0});
    await h.advance(1000); // the enqueue's own commit may wake the queue once
    drains.clear();
    commits = 0;
    for (var i = 0; i < 10; i++) {
      await h.advance(1000);
    }
    expect(drains, isEmpty, reason: 'no drain per second for a job the drain skips offline');
    expect(commits, 0, reason: 'each commit sends memoryChanged and the app re-reads every list');

    // Back online: the job runs at once.
    h.network.online = true;
    await h.advance(1000);
    await h.advance(1000);
    expect(drains, isNotEmpty);
  });
}
