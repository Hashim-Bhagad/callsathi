import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show readLiveTranscript;
import 'package:callsathi_core/testing.dart' show LlmRequest;
import 'package:test/test.dart';
import 'script.dart';

/// SPEC story 63: a draft summary from the live text within seconds of hang-up.
void main() {
  late Script h;
  tearDown(() => h.close());

  bool isDraftRequest(LlmRequest r) => (r.jsonSchema?['properties'] as Map?)?.keys.toList().join() == 'summary_en';

  Future<void> start({bool enabled = true}) async {
    h = Script();
    if (enabled) h.liveDraft = LiveDraftSummarizer(h.llm);
    h.llm.responder = (r) {
      if (!isDraftRequest(r)) throw ApiError(500, 'unexpected request');
      return response({
        'summary_en': ['Ramesh quoted 12,000 for 20 boxes.', 'He said 3 Dec.', 'Delivery by Friday.'],
      });
    };
    await h.init();
  }

  Future<int> streamedCall() async {
    await h.active();
    await h.audio(3);
    h.sockets.single.emitFinal('Ramesh bol raha hoon, 20 boxes ka 12,000 lagega', startS: 1);
    h.sockets.single.emitFinal('Friday tak delivery ho jayegi', startS: 5);
    await h.advance(1000);
    h.hang();
    await h.advance(10);
    return h.db.db.select('SELECT id FROM call ORDER BY id DESC LIMIT 1').single['id'] as int;
  }

  Map<String, Object?> row(int id) =>
      h.db.db.select('SELECT summary_en, summary_is_draft, live_streamed FROM call WHERE id = ?', [id]).single;

  test('a streamed call gets a Draft summary; a line with a number the live text lacks is dropped', () async {
    await start();
    final id = await streamedCall();
    final r = row(id);
    expect(r['live_streamed'], 1);
    expect(r['summary_is_draft'], 1);
    expect(jsonDecode(r['summary_en'] as String), ['Ramesh quoted 12,000 for 20 boxes.', 'Delivery by Friday.']);
    final req = h.llm.requests.where(isDraftRequest).single;
    expect(jsonDecode(req.messages.last['content'] as String)['live_text'],
        'Ramesh bol raha hoon, 20 boxes ka 12,000 lagega\nFriday tak delivery ho jayegi');
  });

  test('a streamed call keeps its live text at hang-up, with times from the start of talk', () async {
    await start();
    await h.active();
    await h.audio(6);
    h.sockets.single.emitFinal('Ramesh bol raha hoon, 20 boxes ka 12,000 lagega', startS: 1);
    h.sockets.single.emitFinal('Friday tak delivery ho jayegi', startS: 5);
    await h.advance(1000);
    h.hang();
    await h.advance(10);
    final id = h.db.db.select('SELECT id FROM call ORDER BY id DESC LIMIT 1').single['id'] as int;
    final lines = readLiveTranscript(h.db, id);
    expect([for (final l in lines) l.text], ['Ramesh bol raha hoon, 20 boxes ka 12,000 lagega', 'Friday tak delivery ho jayegi']);
    expect(lines.first.startMs, lessThan(lines.last.startMs));
  });

  test('a call too short to be turned into text keeps no live text', () async {
    await start();
    final id = await streamedCall();
    expect(readLiveTranscript(h.db, id), isEmpty);
  });

  test('offline at hang-up: no request, no draft', () async {
    await start();
    await h.active();
    await h.audio(3);
    h.sockets.single.emitFinal('Ramesh bol raha hoon', startS: 1);
    await h.advance(1000);
    h.network.online = false;
    h.hang();
    await h.advance(10);
    expect(h.llm.requests.where(isDraftRequest), isEmpty);
    expect(h.db.db.select('SELECT 1 FROM call WHERE summary_en IS NOT NULL'), isEmpty);
  });

  test('off unless the Guard turns it on', () async {
    await start(enabled: false);
    final id = await streamedCall();
    expect(h.llm.requests.where(isDraftRequest), isEmpty);
    expect(row(id)['summary_en'], isNull);
  });

  test('a call made Private before the draft lands keeps nothing', () async {
    await start();
    final gate = Completer<ChatResult>();
    h.llm.responder = (r) => gate.future;
    final id = await streamedCall();
    expect(h.llm.requests.where(isDraftRequest), hasLength(1));
    await h.lifecycle.markPrivate(h.store.people.byNumber(first)!.id);
    gate.complete(response({'summary_en': ['Ramesh called.']}));
    await h.advance(10);
    expect(h.db.db.select('SELECT 1 FROM call WHERE id = ?', [id]), isEmpty);
    expect(h.db.db.select('SELECT 1 FROM call WHERE summary_en IS NOT NULL'), isEmpty);
  });

  test('turning call audio off mid-call keeps nothing that was heard and writes no draft', () async {
    await start();
    await h.active();
    await h.audio(3);
    h.sockets.single.emitFinal('Ramesh bol raha hoon, 20 boxes ka 12,000 lagega', startS: 1);
    await flush();
    h.brain.onCaptureLost(token: h.brain.token!, audioEpoch: h.brain.audioEpoch!, declined: true);
    await h.advance(1000);
    h.hang();
    await h.advance(10);
    final id = h.db.db.select('SELECT id FROM call ORDER BY id DESC LIMIT 1').single['id'] as int;
    expect(h.llm.requests.where(isDraftRequest), isEmpty);
    expect(row(id)['summary_en'], isNull);
    expect(readLiveTranscript(h.db, id), isEmpty);
  });

  test('unexpected mic loss mid-call still drafts from the live text already heard', () async {
    await start();
    await h.active();
    await h.audio(3);
    h.sockets.single.emitFinal('Ramesh bol raha hoon, 20 boxes ka 12,000 lagega', startS: 1);
    await flush();
    h.brain.onCaptureLost(token: h.brain.token!, audioEpoch: h.brain.audioEpoch!, declined: false);
    await h.advance(1000);
    h.hang();
    await h.advance(10);
    final id = h.db.db.select('SELECT id FROM call ORDER BY id DESC LIMIT 1').single['id'] as int;
    expect(h.llm.requests.where(isDraftRequest), hasLength(1));
    expect(row(id)['summary_is_draft'], 1);
  });
}
