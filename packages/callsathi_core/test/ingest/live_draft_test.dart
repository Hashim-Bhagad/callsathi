import 'dart:convert';

import 'package:callsathi_core/brain.dart' show LiveDraftSummarizer;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show FakeLlmClient;
import 'package:callsathi_core/src/ingest/live_draft.dart' show linesBackedBy, parseDraftLines, writeDraftSummary;
import 'package:test/test.dart';

void main() {
  group('parseDraftLines', () {
    test('keeps at most three trimmed, non-empty lines', () {
      final lines = parseDraftLines(jsonEncode({
        'summary_en': ['  Ramesh called  about tiles. ', '', 'Quote: 12,000 for 20 boxes.', 'Delivery Friday.', 'Extra'],
      }));
      expect(lines, ['Ramesh called about tiles.', 'Quote: 12,000 for 20 boxes.', 'Delivery Friday.']);
    });

    test('cuts a long line at a word', () {
      final long = List.filled(60, 'word').join(' ');
      final line = parseDraftLines(jsonEncode({'summary_en': [long]})).single;
      expect(line.length, lessThanOrEqualTo(LiveDraftSummarizer.maxLineChars));
      expect(line, endsWith('…'));
      expect(line, isNot(contains('wor…')));
    });

    test('bad JSON or a wrong shape gives nothing', () {
      expect(parseDraftLines(null), isEmpty);
      expect(parseDraftLines('not json'), isEmpty);
      expect(parseDraftLines(jsonEncode({'summary_en': 'one string'})), isEmpty);
      expect(parseDraftLines(jsonEncode(['a'])), isEmpty);
    });
  });

  group('linesBackedBy', () {
    test('a line survives only if every number is in the live text', () {
      const text = 'Ramesh: 20 boxes ka 12,000 lagega. Friday tak.';
      expect(
        linesBackedBy(['Ramesh quoted ₹12,000 for 20 boxes.', 'He will deliver on 3 Dec.', 'Delivery by Friday.'], text),
        ['Ramesh quoted ₹12,000 for 20 boxes.', 'Delivery by Friday.'],
      );
    });

    test('commas and Devanagari digits are read the same way', () {
      expect(linesBackedBy(['Pay 1,20,000 by the 5th.'], 'एक लाख बीस हज़ार, 120000, ५ तारीख'), ['Pay 1,20,000 by the 5th.']);
    });
  });

  group('LiveDraftSummarizer.run', () {
    test('sends the live text with no speaker labels and keeps backed lines', () async {
      final llm = FakeLlmClient()
        ..enqueueJson({
          'summary_en': ['Ramesh called about 20 boxes of tiles.', 'He asked 15,000.', 'Delivery is on Friday.'],
        });
      final lines = await LiveDraftSummarizer(llm).run(
        segments: ['Ramesh bol raha hoon', '20 boxes, 12,000 lagega', 'Friday tak delivery'],
        direction: CallDirection.incoming,
        personName: 'Ramesh',
      );
      expect(lines, ['Ramesh called about 20 boxes of tiles.', 'Delivery is on Friday.']);
      final req = llm.requests.single;
      expect(req.model, FireworksModels.deepseekFlash);
      expect(req.reasoningEffort, 'low');
      final body = jsonDecode(req.messages.last['content'] as String) as Map;
      expect(body['live_text'], 'Ramesh bol raha hoon\n20 boxes, 12,000 lagega\nFriday tak delivery');
      expect(body['other_party'], 'Ramesh');
    });

    test('no text means no request', () async {
      final llm = FakeLlmClient();
      expect(await LiveDraftSummarizer(llm).run(segments: ['  ', ''], direction: CallDirection.outgoing), isNull);
      expect(llm.requests, isEmpty);
    });

    test('an API error or a slow answer gives no draft', () async {
      final llm = FakeLlmClient()..enqueueError(ApiError(503, 'busy'));
      expect(await LiveDraftSummarizer(llm).run(segments: ['hello'], direction: CallDirection.incoming), isNull);
      llm.enqueueDelayedText(const Duration(milliseconds: 200), jsonEncode({'summary_en': ['Hello.']}));
      final slow = LiveDraftSummarizer(llm, timeout: const Duration(milliseconds: 20));
      expect(await slow.run(segments: ['hello'], direction: CallDirection.incoming), isNull);
    });
  });

  test('writeDraftSummary never replaces a real summary', () {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    db.db.execute('INSERT INTO person(updated_at) VALUES (1)');
    db.db.execute("INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (?, 'live:a', '+919800000002', 'in', 1)",
        [db.db.lastInsertRowId]);
    final id = db.db.lastInsertRowId;
    expect(writeDraftSummary(db, id, ['Draft line.']), isTrue);
    var row = db.db.select('SELECT summary_en, summary_is_draft FROM call WHERE id = ?', [id]).single;
    expect(jsonDecode(row['summary_en'] as String), ['Draft line.']);
    expect(row['summary_is_draft'], 1);

    db.db.execute("UPDATE call SET summary_en = '[\"Full.\"]', summary_is_draft = 0 WHERE id = ?", [id]);
    expect(writeDraftSummary(db, id, ['Late draft.']), isFalse);
    row = db.db.select('SELECT summary_en, summary_is_draft FROM call WHERE id = ?', [id]).single;
    expect(row['summary_en'], '["Full."]');
    expect(row['summary_is_draft'], 0);
  });
}
