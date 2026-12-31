import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import '../ingest/harness.dart';

/// Raju the dakiya: two turns, the Other party ("1") speaks second.
List<SttTurn> _rajuTurns(String said) => [
  const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Haan bolo, kaun?'),
  SttTurn(speakerId: '1', startMs: 3500, endMs: 9000, text: said),
];

Map<String, dynamic> _rajuDigest({required int evidenceTurn, String name = 'Raju'}) => {
  'user_speaker_id': '0',
  'speaker_confidence': 0.9,
  'summary_en': ['Raju, the postman.', 'A parcel is waiting.', 'Collect it tomorrow.'],
  'passages': [
    {
      'id': 0,
      'rewrite_en': 'The User asks who it is. Raju the postman says a parcel is waiting.',
      'keywords_en': ['dakiya', 'postman', 'courier', 'parcel'],
    },
  ],
  'entities': <Object>[],
  'promises': <Object>[],
  'other_party': {
    'name_said': name,
    'role': 'dakiya',
    'org': null,
    'evidence_turn_idx': evidenceTurn,
    'confidence': 0.85,
  },
  'recap_draft': null,
  'scam_signals': <Object>[],
};

void main() {
  group('Caller brief', () {
    test('"New number" for a number never seen; a Saved contact without Memory shows the name', () {
      final h = Harness();
      expect(briefForNumber(h.m, raju).kind, BriefKind.newNumber);
      expect(briefForNumber(h.m, raju).title, 'New number');
      final b = briefForNumber(h.m, ramesh, contact: rameshContact);
      expect(b.kind, BriefKind.known);
      expect(b.title, 'Ramesh Tiles');
    });

    test('a provisional Call alone does not make a number known', () {
      final h = Harness();
      h.store.calls.insertProvisionalCall(
        e164: raju,
        direction: CallDirection.incoming,
        startedAtMs: h.now,
        sessionToken: 't',
      );
      final b = briefForNumber(h.m, raju);
      expect(b.kind, BriefKind.newNumber);
      expect(b.callCount, 0);
    });

    test('a Saved contact after a Call: last call, Promises both ways and the last amount', () async {
      final h = Harness();
      await h.ingest(contact: rameshContact);
      final b = briefForNumber(h.m, '098200 11111');
      expect(b.kind, BriefKind.known);
      expect(b.title, 'Ramesh Tiles, tile supplier');
      expect(b.subtitle, '1 call, last on 6 Dec');
      expect(b.lastCallLine, '6 Dec: 20 boxes of tiles quoted at ₹12,000.');
      expect(b.youOwe, ['Send ₹5,000 advance to Ramesh, by 12 Dec']);
      expect(b.owedToYou, ['Send the tile quote, by 7 Dec']);
      expect(b.lastAmountLine, '₹12,000 on 6 Dec');
      expect(b.isSavedContact, isTrue);
    });

    test('"Probably" for an Unsaved person who introduced themselves', () async {
      final h = Harness();
      await h.ingest(
        e164: raju,
        turns: _rajuTurns('Main Raju, dakiya, aapka parcel aaya hai'),
        digests: [_rajuDigest(evidenceTurn: 1)],
      );
      final b = briefForNumber(h.m, raju);
      expect(b.kind, BriefKind.probably);
      expect(b.title, 'Probably: Raju, dakiya');
      expect(b.subtitle, '1 call, last on 6 Dec');
    });

    test('a name only the User said needs two agreeing Calls before "Probably"', () async {
      final h = Harness();
      // The evidence turn is the User's own ("Raju bhai?"), so it is no self-introduction.
      final turns = [
        const SttTurn(speakerId: '0', startMs: 0, endMs: 3000, text: 'Raju bhai, parcel aaya kya'),
        const SttTurn(speakerId: '1', startMs: 3500, endMs: 9000, text: 'Haan, kal le jaana'),
      ];
      await h.ingest(e164: raju, turns: turns, digests: [_rajuDigest(evidenceTurn: 0)]);
      var b = briefForNumber(h.m, raju);
      expect(b.kind, BriefKind.known);
      expect(b.title, 'Unsaved number, dakiya');

      h.clock.advance(const Duration(days: 1));
      await h.ingest(e164: raju, turns: turns, digests: [_rajuDigest(evidenceTurn: 0)]);
      b = briefForNumber(h.m, raju);
      expect(b.kind, BriefKind.probably);
      expect(b.title, 'Probably: Raju, dakiya');
      expect(b.subtitle, '2 calls, last on 7 Dec');
    });
  });

  group('Caller brief when Contacts changed since the last call', () {
    const saved = SavedContactInfo(lookupKey: 'lk:raju', displayName: 'Raju Courier', numbersE164: [raju]);

    test('a number saved after its first call shows the contact, with what is known', () async {
      final h = Harness();
      await h.ingest(e164: raju, turns: _rajuTurns('Main Raju, dakiya, aapka parcel aaya hai'), digests: [_rajuDigest(evidenceTurn: 1)]);
      final before = briefForNumber(h.m, raju);
      final b = briefForNumber(h.m, raju, contact: saved);
      expect((b.kind, b.title, b.isSavedContact), (BriefKind.known, 'Raju Courier, dakiya', true));
      expect((b.personId, b.subtitle, b.lastCallLine, b.callCount), (before.personId, before.subtitle, before.lastCallLine, 1));
      expect(briefForNumber(h.m, raju).title, 'Probably: Raju, dakiya', reason: 'no contact: as stored');
      // The same words the brief has once it is built again.
      h.store.people.ensureForNumber(raju, contact: saved);
      expect(h.store.refresher.buildBrief(h.store.people.byId(b.personId!)!).title, b.title);
    });

    test('a renamed contact shows the new name; a name the User typed stays', () async {
      final h = Harness();
      final person = h.call(await h.ingest(contact: rameshContact)).personId;
      const renamed = SavedContactInfo(lookupKey: 'lk:new', displayName: 'Ramesh Marble', numbersE164: [ramesh]);
      expect(briefForNumber(h.m, ramesh, contact: renamed).title, 'Ramesh Marble, tile supplier');
      expect(briefForNumber(h.m, ramesh, contact: rameshContact).title, 'Ramesh Tiles, tile supplier');
      h.store.people.editName(person, 'Ramesh bhai');
      expect(briefForNumber(h.m, ramesh, contact: renamed).title, 'Ramesh bhai, tile supplier');
    });
  });

  group('Person merge', () {
    test('the Saved contact name wins over a name said; a User edit outranks both', () async {
      final h = Harness();
      await h.ingest(
        contact: rameshContact,
        digests: [
          standardDigest(
            otherParty: {
              'name_said': 'Rameshwar',
              'role': 'tile supplier',
              'org': 'Shree Tiles',
              'evidence_turn_idx': 1,
              'confidence': 0.9,
            },
          ),
        ],
      );
      var p = h.store.people.byNumber(ramesh)!;
      expect(p.displayName, 'Ramesh Tiles');
      expect(p.nameSource, 'saved');
      expect(p.org, 'Shree Tiles');
      expect(p.aliases, ['Rameshwar']);
      expect(
        p.profileText,
        contains('Ramesh Tiles, tile supplier, saved contact. Works with Shree Tiles. Also called Rameshwar.'),
      );
      expect(h.m.db.select("SELECT rowid FROM person_fts WHERE person_fts MATCH 'Rameshwar'").single['rowid'], p.id);

      h.store.people.editName(p.id, 'Ramesh bhai');
      h.store.people.ensureForNumber(ramesh, contact: rameshContact);
      p = h.store.people.byId(p.id)!;
      expect(p.displayName, 'Ramesh bhai');
      expect(p.nameSource, 'user');

      h.store.people.editRole(p.id, 'wholesaler');
      h.clock.advance(const Duration(hours: 1));
      await h.ingest(contact: rameshContact);
      expect(h.store.people.byId(p.id)!.role, 'wholesaler');
    });

    group('a number two Saved contacts share', () {
      const landline = '+912226000022', sureshMobile = '+919800000031', rameshMobile = '+919800000032';
      const suresh = SavedContactInfo(lookupKey: 'lk:suresh', displayName: 'Suresh', numbersE164: [sureshMobile, landline]);
      const other = SavedContactInfo(lookupKey: 'lk:other', displayName: 'Ramesh', numbersE164: [rameshMobile, landline]);
      late Harness h;
      late int sureshId, otherId;

      setUp(() async {
        h = Harness();
        sureshId = h.call(await h.ingest(e164: sureshMobile, contact: suresh)).personId;
        expect(briefForNumber(h.m, landline, contact: other).callCount, 0, reason: "not Suresh's calls");
        h.clock.advance(const Duration(hours: 1));
        otherId = h.call(await h.ingest(e164: landline, contact: other)).personId;
      });

      test('keeps each with their own calls and name', () {
        expect(otherId, isNot(sureshId));
        final people = [h.store.people.byId(sureshId)!, h.store.people.byId(otherId)!];
        expect(people.map((p) => (p.displayName, p.contactLookupKey, p.callCount)), [
          ('Suresh', 'lk:suresh', 1),
          ('Ramesh', 'lk:other', 1),
        ]);
        expect(h.store.people.ensureForNumber(landline, contact: other), otherId);
        expect(h.store.people.ensureForNumber(sureshMobile, contact: suresh), sureshId);
        expect(h.store.people.phones(sureshId), [sureshMobile]);
        expect(h.store.people.phones(otherId), unorderedEquals([landline, rameshMobile]));
        expect(briefForNumber(h.m, landline, contact: other).title, startsWith('Ramesh'));
      });

      test('making one Private leaves the other', () async {
        h.gate.addContact(other);
        expect(privatePersonCandidates(h.m, lookupKeys: [other.lookupKey], numbers: other.numbersE164), [otherId]);
        expect((await h.lifecycle.markPrivateIfPrivate(otherId)).deleted, isTrue);
        expect(h.store.people.byId(sureshId)!.callCount, 1);
        expect(h.gate.isPrivate(sureshMobile), isFalse);
      });
    });

    test('an Unsaved person is not linked to a contact who may be Private, by key or by number', () {
      final h = Harness();
      final id = h.store.people.ensureForNumber(raju);
      h.gate.addContact(const SavedContactInfo(lookupKey: 'lk:private', displayName: 'Private', numbersE164: [ramesh]));
      for (final (key, numbers) in const [('lk:private', [raju]), ('lk:new', [raju, ramesh])]) {
        h.store.people.linkSavedContact(id, SavedContactInfo(lookupKey: key, displayName: 'Private', numbersE164: numbers));
        expect(h.store.people.byId(id)!.contactLookupKey, isNull, reason: key);
        expect(h.store.people.phones(id), [raju], reason: key);
      }
    });

    test('a renamed contact, or an Unsaved person now saved, stays the same Person', () {
      final people = Harness().store.people;
      SavedContactInfo saved(String key, String name) =>
          SavedContactInfo(lookupKey: key, displayName: name, numbersE164: const [ramesh, raju]);
      final id = people.ensureForNumber(ramesh);
      for (final contact in [saved('lk:1', 'Ramesh'), saved('lk:2', 'Ramesh Tiles')]) {
        expect(people.ensureForNumber(ramesh, contact: contact), id);
        final p = people.byId(id)!;
        expect((p.displayName, p.contactLookupKey), (contact.displayName, contact.lookupKey));
      }
    });

    test('a User edit to the name or role, or a linked Saved contact, reaches Passage search at once', () async {
      final h = Harness();
      final id = await h.ingest(e164: raju);
      final person = h.call(id).personId;
      List<Object?> hits(String word) => [
        for (final r in h.m.db.select('SELECT rowid FROM passage_fts WHERE passage_fts MATCH ?', ['person_text:$word']))
          r['rowid'],
      ];
      final passage = h.store.calls.passages(id).single.id;
      expect(hits('Dakiya'), isEmpty);

      h.store.people.editName(person, 'Dakiya Raju');
      expect(hits('Dakiya'), [passage]);
      h.store.people.editRole(person, 'courier');
      expect(hits('courier'), [passage]);
      expect(hits('Dakiya'), [passage]);

      h.store.people.linkSavedContact(
        person,
        SavedContactInfo(lookupKey: 'lk:raju', displayName: 'Raju Post', numbersE164: const [raju]),
      );
      // The User's typed name outranks the contact's name.
      expect(hits('Post'), isEmpty);
      expect(hits('Dakiya'), [passage]);
    });

    test('an Unsaved name is the most frequent name said; a role needs confidence 0.7', () async {
      final h = Harness();
      Future<void> said(String name, double conf) async {
        h.clock.advance(const Duration(hours: 1));
        await h.ingest(
          e164: raju,
          turns: _rajuTurns('Main $name bol raha hoon'),
          digests: [
            {
              ..._rajuDigest(evidenceTurn: 1, name: name),
              'other_party': {
                'name_said': name,
                'role': 'courier',
                'org': null,
                'evidence_turn_idx': 1,
                'confidence': conf,
              },
            },
          ],
        );
      }

      await said('Raju', 0.6);
      var p = h.store.people.byNumber(raju)!;
      expect(p.role, isNull); // 0.6 is below the role threshold
      await said('Rajesh', 0.9);
      await said('Raju', 0.9);
      p = h.store.people.byNumber(raju)!;
      expect(p.displayName, 'Raju');
      expect(p.aliases, ['Rajesh']);
      expect(p.role, 'courier');
      expect(h.store.people.suggestedContactName(p.id), 'Raju - courier');
    });
  });

  group('screens', () {
    test('call feed filters: All, Unsaved, Risky, Pinned', () async {
      final h = Harness();
      final saved = await h.ingest(contact: rameshContact);
      h.clock.advance(const Duration(minutes: 5));
      final risky = await h.ingest(
        e164: raju,
        trust: const TrustState(level: TrustLevel.likelyScam),
      );
      h.store.calls.setPinned(saved, true);

      List<int> ids(CallFilter f) => [for (final i in h.store.calls.feed(filter: f)) i.call.id];
      expect(ids(CallFilter.all), [risky, saved]);
      expect(ids(CallFilter.unsaved), [risky]);
      expect(ids(CallFilter.risky), [risky]);
      expect(ids(CallFilter.pinned), [saved]);
      expect(h.store.calls.feed(beforeStartedAt: h.call(risky).startedAt).map((i) => i.call.id), [saved]);
      expect(h.store.calls.feed().first.person.label, 'Unsaved number (tile supplier)');
    });

    test('call detail and person detail', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final d = h.store.calls.detail(id)!;
      expect(d.turns, hasLength(4));
      expect(d.passages.single.rewriteEn, contains('₹12,000'));
      expect(d.trustEvents, isEmpty);
      expect(d.call.summary, hasLength(3));
      expect(d.call.recapDraft, startsWith('As discussed:'));
      final p = h.store.people.detail(d.person.id)!;
      expect(p.phones, [ramesh]);
      expect(p.calls.single.id, id);
      expect(p.promises, hasLength(2));
    });

    test('open Promises split both ways, the next three for the widget, and the notification text', () async {
      final h = Harness();
      await h.ingest(contact: rameshContact);
      final l = h.store.promises.openLists();
      expect(l.youOwe.single.what, 'Send ₹5,000 advance to Ramesh');
      expect(l.owedToYou.single.what, 'Send the tile quote');
      expect(h.store.promises.nextThree(), [
        'Ramesh Tiles owes you: Send the tile quote, 7 Dec',
        'You owe Ramesh Tiles: Send ₹5,000 advance to Ramesh, 12 Dec',
      ]);
      expect(h.widget.last!.nextThree, h.store.promises.nextThree());
      expect(h.notifier.shown.single.title, 'Ramesh Tiles (tile supplier): 2 Promises, recap ready');
      expect(h.notifier.shown.single.deepLink, startsWith('/calls/'));

      final task = h.store.tasks.byState('draft').single;
      h.store.tasks.confirm(task.id, target: 'calendar', externalRef: 'cal:1');
      expect(h.store.tasks.byId(task.id)!.state, 'confirmed');
      h.store.tasks.markDone(task.id);
      expect(h.store.promises.byId(task.promiseId)!.status, 'done');
      expect(h.store.promises.openLists().youOwe, isEmpty);
    });

    test('Feat L2: the widget leaves out Promises from Sample and replay Calls', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      expect(h.widget.last!.youOwe, 1);
      // Debug "Seed sample Memory" writes Sample rows into the real store.
      h.m.db.execute('UPDATE call SET is_sample = 1 WHERE id = ?', [id]);
      await h.store.promises.refreshWidget(h.widget);
      expect(h.widget.last!.youOwe, 0);
      expect(h.widget.last!.owedToYou, 0);
      expect(h.widget.last!.nextThree, isEmpty);

      h.m.db.execute('UPDATE call SET is_sample = 0, is_replay = 1 WHERE id = ?', [id]);
      await h.store.promises.refreshWidget(h.widget);
      expect(h.widget.last!.youOwe, 0);
      expect(h.store.promises.nextThree(), isEmpty);
      // The Promises screen lists are unchanged.
      expect(h.store.promises.openLists().youOwe, hasLength(1));
    });

    group('the widget call button', () {
      test('rings the person in the top line', () async {
        final h = Harness();
        await h.ingest(contact: rameshContact);
        expect(h.store.promises.nextThree().first, startsWith('Ramesh Tiles owes you'));
        expect(h.store.promises.widgetCallBack(), (e164: ramesh, name: 'Ramesh Tiles'));

        // No open Promise, no button.
        h.m.db.execute("UPDATE promise SET status = 'done'");
        expect(h.store.promises.widgetCallBack(), isNull);
      });

      test('has no name on it for one that is only inferred', () async {
        final h = Harness();
        await h.ingest();
        h.m.db.execute("UPDATE person SET display_name = 'Raju', name_source = 'inferred', name_evidence = 'self_intro'");
        expect(h.store.promises.nextThree().first, startsWith('Probably: Raju'));
        expect(h.store.promises.widgetCallBack(), (e164: ramesh, name: null));
      });

      test('is never there for a risky number, unless the User said it was a mistake', () async {
        final h = Harness();
        final id = await h.ingest(contact: rameshContact);
        // A later Call from the same number, with no Promise of its own.
        h.m.db.execute(
          "INSERT INTO call(person_id, source_key, e164, direction, started_at) SELECT person_id, 'later', e164, 'in', started_at + 1 "
          'FROM call WHERE id = ?',
          [id],
        );
        for (final level in ['be_careful', 'likely_scam']) {
          h.m.db.execute("UPDATE call SET trust_level = ?, trust_mistake = 0 WHERE source_key = 'later'", [level]);
          expect(h.store.promises.widgetCallBack(), isNull, reason: level);
          h.m.db.execute("UPDATE call SET trust_mistake = 1 WHERE source_key = 'later'");
          expect(h.store.promises.widgetCallBack(), isNotNull, reason: level);
        }
        h.m.db.execute("UPDATE call SET trust_level = 'looks_real', trust_mistake = 0 WHERE source_key = 'later'");
        expect(h.store.promises.widgetCallBack(), isNotNull);
      });

      test('needs a number to ring', () async {
        final h = Harness();
        await h.ingest(contact: rameshContact);
        for (final none in ['', 'unknown', '-1']) {
          h.m.db.execute('UPDATE call SET e164 = ?', [none]);
          expect(h.store.promises.widgetCallBack(), isNull, reason: '"$none"');
        }
      });

      test('is saved before the widget is drawn again, and cleared when it no longer applies', () async {
        final h = Harness();
        await h.ingest(contact: rameshContact);
        final widget = _CallBackRecorder();
        await h.store.promises.refreshWidget(widget);
        h.m.db.execute("UPDATE promise SET status = 'done'");
        await h.store.promises.refreshWidget(widget);
        expect(widget.log, ['call Ramesh Tiles', 'draw 2', 'no call', 'draw 0']);
      });
    });

    test('the widget rows: soonest first, with who and when, saved before the redraw', () async {
      final h = Harness();
      final id = await h.ingest(contact: rameshContact);
      final widget = _RowsRecorder();
      await h.store.promises.refreshWidget(widget);
      // The same Promises and order as the text lines.
      expect(widget.rows.map((r) => '${r.youOwe ? 'You owe ${r.who}' : '${r.who} owes you'}: ${r.what}'), [
        for (final line in h.store.promises.nextThree()) line.substring(0, line.lastIndexOf(',')),
      ]);
      final first = h.store.promises.byId(widget.rows.first.id)!;
      expect(widget.rows.first.dueAt, first.dueAt);
      expect(widget.newInquiries, 0);
      expect(widget.log, ['rows 2', 'draw 2']);

      // A New inquiry counts; one the User followed up does not.
      h.m.db.execute(
        "INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) VALUES (?, '{}', 'v', 0, 0)",
        [id],
      );
      await h.store.promises.refreshWidget(widget);
      expect(widget.newInquiries, 1);
      h.m.db.execute("UPDATE inquiry SET state = 'followed_up'");
      await h.store.promises.refreshWidget(widget);
      expect(widget.newInquiries, 0);

      // A done Promise leaves the rows, as it leaves the counts.
      h.store.promises.markDone(first.id);
      await h.store.promises.refreshWidget(widget);
      expect(widget.rows.map((r) => r.id), isNot(contains(first.id)));
      expect(widget.rows, hasLength(1));
    });

    test('the widget rows name an inferred name as a guess', () async {
      final h = Harness();
      await h.ingest();
      h.m.db.execute("UPDATE person SET display_name = 'Raju', name_source = 'inferred', name_evidence = 'self_intro'");
      final widget = _RowsRecorder();
      await h.store.promises.refreshWidget(widget);
      expect(widget.rows.map((r) => r.who).toSet(), {'Probably: Raju'});
    });

    test('refreshWidget sends all dated due times past maxRows while capping drawn rows at 12', () async {
      final h = Harness();
      await h.ingest();
      final callId = h.m.db.select('SELECT id FROM call LIMIT 1').single['id'] as int;
      final personId = h.m.db.select('SELECT person_id FROM call WHERE id = ?', [callId]).single['person_id'] as int;
      h.m.db.execute('DELETE FROM promise');
      for (var i = 0; i < 15; i++) {
        h.m.db.execute(
          "INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, needs_review, extraction_key) "
          "VALUES (?, ?, 'user', ?, ?, 'open', 0.9, 0, ?)",
          [callId, personId, 'Late item $i', h.now - (i + 1) * 3600000, 'late:$i'],
        );
      }
      // An undated Promise counts in totals, not in dueTimes.
      h.m.db.execute(
        "INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, needs_review, extraction_key) "
        "VALUES (?, ?, 'user', 'Undated item', NULL, 'open', 0.9, 0, 'undated:1')",
        [callId, personId],
      );
      final widget = _RowsRecorder();
      await h.store.promises.refreshWidget(widget);
      expect(widget.rows, hasLength(PromiseRowsWidget.maxRows));
      expect(widget.dueTimes, hasLength(15));
      expect(widget.log.last, 'draw 16');
    });

    test('Notes are split into sections and searchable', () {
      final h = Harness();
      final id = h.store.notes.create(
        kind: 'pitch',
        title: 'Tile pitch',
        body: '# Prices\n20 boxes for ₹12,000\n\n# Delivery\nFree above 50 boxes',
      );
      expect(h.store.notes.byId(id)!.sections.map((s) => s.heading), ['Prices', 'Delivery']);
      expect(h.m.db.select("SELECT rowid FROM note_fts WHERE note_fts MATCH 'delivery'"), hasLength(1));
      h.store.notes.delete(id);
      expect(h.count('note_fts'), 0);
    });

    test('live Call row at hang-up: trust fields and events in one write', () {
      final h = Harness();
      final id = h.store.calls.insertLiveCall(
        LiveCallRecord(
          e164: raju,
          direction: CallDirection.incoming,
          startedAtMs: h.now - 30000,
          endedAtMs: h.now,
          answered: true,
          trust: const TrustState(
            level: TrustLevel.checking,
            reasons: [TrustReason(code: 'voice_unsure', text: 'Voice unclear')],
          ),
          voiceLiveState: 'unsure',
          voiceLivePMax: 0.4,
          modelId: 'xlsr-test',
          trustEvents: const [TrustEventInput(tMs: 10, kind: 'voice', value: 'unsure')],
        ),
      )!;
      final again = h.store.calls.insertLiveCall(
        LiveCallRecord(
          e164: raju,
          direction: CallDirection.incoming,
          startedAtMs: h.now - 30000,
          endedAtMs: h.now,
          answered: true,
          trust: const TrustState(level: TrustLevel.looksReal),
        ),
      );
      expect(again, id); // a repeated hang-up writes nothing new
      expect(h.count('call'), 1);
      final c = h.call(id);
      expect(c.trustLevel, TrustLevel.notChecked); // "checking" is stored as unchecked
      expect(c.trustReasons.single.code, 'voice_unsure');
      expect(c.voiceLiveState, 'unsure');
      expect(c.durationS, 30);
      expect(h.store.trustEvents.forCall(id).single.value, 'unsure');
      expect(
        h.store.calls.finalizeLiveCall(
          999,
          LiveCallRecord(
            e164: raju,
            direction: CallDirection.incoming,
            startedAtMs: 0,
            endedAtMs: 1,
            answered: false,
            trust: const TrustState(level: TrustLevel.notChecked),
          ),
        ),
        isFalse,
      );
    });
  });
}

class _CallBackRecorder implements CallBackWidget {
  final List<String> log = [];

  @override
  Future<void> setCallBack(WidgetCallBack? callBack) async => log.add(callBack == null ? 'no call' : 'call ${callBack.name}');

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async =>
      log.add('draw ${youOwe + owedToYou}');
}

class _RowsRecorder implements PromiseRowsWidget, PromiseDueWidget {
  final List<String> log = [];
  List<WidgetPromise> rows = const [];
  List<WidgetDue> dueTimes = const [];
  int newInquiries = -1;

  @override
  Future<void> setRows(List<WidgetPromise> rows, {required int newInquiries}) async {
    this.rows = rows;
    this.newInquiries = newInquiries;
    log.add('rows ${rows.length}');
  }

  @override
  Future<void> setDueTimes(List<WidgetDue> dueTimes) async {
    this.dueTimes = dueTimes;
  }

  @override
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree}) async =>
      log.add('draw ${youOwe + owedToYou}');
}
