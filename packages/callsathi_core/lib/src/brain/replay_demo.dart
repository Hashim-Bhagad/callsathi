/// Debug only: a supplier's earlier quotes in the replay sandbox, so a
/// replayed call can show the automatic "last time" answer and a changed
/// rate. Writes only to [ReplaySandbox.memory], never to the User's Memory.
library;

import '../../callsathi_core.dart';
import '../../memory.dart';

/// The fictional NANP 555 number every Debug replay plays as.
const replayCallerE164 = '+12025550100';

/// Source keys of the seeded calls. Nothing else uses this prefix.
const replayDemoSourcePrefix = 'demo-supplier:';

/// One earlier supplier line: what was said, its English rewrite, and the
/// item and amount the after-call pipeline would have pulled out.
typedef ReplayDemoQuote = ({String original, String rewrite, String keywords, String item, int rupees});

/// ₹59/sq ft vitrified tile and Fe500 TMT ₹60/kg, a week back.
const replayDemoQuotes = <ReplayDemoQuote>[
  (
    original: 'Vitrified tile 59 rupaye square foot padega',
    rewrite: 'The supplier quotes ₹59 per sq ft for vitrified tiles.',
    keywords: 'tiles vitrified rate',
    item: 'Vitrified tile',
    rupees: 59,
  ),
  (
    original: 'Fe500 TMT 60 rupaye kilo',
    rewrite: 'TMT Fe500 is ₹60 per kg.',
    keywords: 'tmt steel rate',
    item: 'TMT',
    rupees: 60,
  ),
];

/// Adds two indexed calls from [e164], 8 and 7 days before [nowMs], one per
/// quote in [replayDemoQuotes]. Returns how many it added: 0 when they are
/// already there, so pressing it twice changes nothing.
int seedReplaySupplierHistory(MemoryStore memory, {required int nowMs, String e164 = replayCallerE164}) {
  final db = memory.m.db;
  var added = 0;
  for (var i = 0; i < replayDemoQuotes.length; i++) {
    final key = '$replayDemoSourcePrefix$i';
    if (memory.calls.bySourceKey(key) != null) continue;
    final q = replayDemoQuotes[i];
    final person = memory.people.ensureForNumber(e164);
    final start = nowMs - (8 - i) * Duration.millisecondsPerDay;
    final call = memory.calls.insertCall(
      personId: person,
      sourceKey: key,
      e164: e164,
      direction: CallDirection.incoming,
      startedAtMs: start,
      endedAtMs: start + 60000,
      durationS: 60,
      ingestState: IngestState.indexed,
    );
    db.execute('INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,?,?,?,?,?)', [
      call, 0, 'other', 4000, 6000, q.original, //
    ]);
    db.execute(
      'INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
      'VALUES (?,?,?,?,?,?,?,?,?,?)',
      [call, person, 0, 0, 0, 4000, 6000, q.original, q.rewrite, q.keywords],
    );
    final passage = db.lastInsertRowId;
    db.execute("INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,t_ms) VALUES (?,?,0,'item',?,4000)", [
      passage, call, q.item, //
    ]);
    db.execute(
      "INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit,t_ms) VALUES (?,?,0,'amount',?,?,'paise',4000)",
      [passage, call, '${q.rupees} rupaye', q.rupees * 100],
    );
    added++;
  }
  return added;
}
