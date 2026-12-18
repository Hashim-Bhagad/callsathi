// The research queue end to end with offline doubles: approval before
// spend, offline and retry, quota, cancellation, expiry and the background
// task entry.
import 'dart:async';

import 'package:callsathi/guard/background_jobs.dart';
import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/query.dart';
import 'package:callsathi/research/store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'research_doubles.dart';

void main() {
  group('confirm before spend', () {
    test('nothing is stored or sent until approve, and approve persists before it schedules', () async {
      final h = Harness();
      expect(await h.queue.list(), isEmpty);
      expect(h.client.sent, isEmpty);

      final job = await h.queue.approve(tmt);
      expect(h.client.sent, isEmpty, reason: 'approval schedules; it does not search inline');
      expect((await h.store.read(job.id))!.state, ResearchJobState.queued);
      expect(h.scheduler.scheduled.single, (job.id, Duration.zero));
      expect(job.publicText, tmtText);
      expect(job.consentAt, h.clock.now);
    });

    test('an incomplete or personal query cannot be approved', () async {
      final h = Harness();
      await expectLater(h.queue.approve(with_(unit: null)), throwsArgumentError);
      await expectLater(h.queue.approve(with_(item: 'call 9876543210')), throwsArgumentError);
      await expectLater(h.queue.approve(with_(city: 'ravi@example.com')), throwsArgumentError);
      await expectLater(h.queue.approve(with_(item: 'my OTP')), throwsArgumentError);
      await expectLater(h.queue.approve(with_(grade: 'Ravi ka account')), throwsArgumentError);
      expect(await h.queue.list(), isEmpty);
      expect(h.scheduler.scheduled, isEmpty);
    });

    test('a suggestion keeps the Person\'s words out of the query and the store', () async {
      final h = Harness();
      const s = ResearchSuggestion(
        item: 'TMT bar',
        size: '10 mm',
        grade: 'Fe500',
        unit: 'kilo',
        city: 'Pune',
        words: 'Main Pune ka TMT rate check karke batata hoon',
      );
      final job = await h.queue.approve(s.toFields());
      expect(job.publicText, tmtText);
      for (final v in h.kv.values.values) {
        expect(v.contains('batata'), isFalse);
      }
    });

    test('a stored job whose fields no longer give the approved text is refused, not sent', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      // Tamper: the stored text differs from what the fields produce.
      await h.store.write(ResearchJob.fromJson({...job.toJson(), 'publicText': 'something else'}));
      final after = await h.queue.run(job.id);
      expect(after!.state, ResearchJobState.failed);
      expect(after.problem, ResearchProblem.refused);
      expect(h.client.sent, isEmpty);
    });

    test('one slot: a new approval deletes the old job and cancels its work', () async {
      final h = Harness();
      final first = await h.queue.approve(tmt);
      final second = await h.queue.approve(with_(city: 'Nashik'));
      expect(await h.store.read(first.id), isNull);
      expect(h.scheduler.cancelled, contains(first.id));
      expect((await h.queue.list()).single.id, second.id);
    });
  });

  group('offline and retry', () {
    test('offline before sending waits 1 minute without spending', () async {
      final h = Harness()..online = false;
      final job = await h.queue.approve(tmt);
      final after = await h.queue.run(job.id);
      expect(after!.state, ResearchJobState.retrying);
      expect(after.problem, ResearchProblem.offline);
      expect(after.nextRunAt, h.clock.now.add(const Duration(minutes: 1)));
      expect(h.client.sent, isEmpty);
      expect(h.scheduler.scheduled.last, (job.id, const Duration(minutes: 1)));
    });

    test('network loss and 5xx back off at 1, 5 and 30 minutes, then give up', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      h.client.answers.addAll([
        const ResearchException(ResearchProblem.offline),
        const ResearchException(ResearchProblem.busy),
        const ResearchException(ResearchProblem.busy),
        const ResearchException(ResearchProblem.busy),
      ]);
      for (final wait in [1, 5, 30]) {
        final after = await h.queue.run(job.id);
        expect(after!.state, ResearchJobState.retrying);
        expect(h.scheduler.scheduled.last.$2, Duration(minutes: wait));
        // Not due yet: nothing is sent.
        expect((await h.queue.run(job.id))!.state, ResearchJobState.retrying);
        h.clock.advance(Duration(minutes: wait));
      }
      final last = await h.queue.run(job.id);
      expect(last!.state, ResearchJobState.failed);
      expect(last.problem, ResearchProblem.gaveUp);
      expect(h.client.sent, hasLength(4));
    });

    test('Retry-After longer than the backoff wins', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      h.client.answers.add(const ResearchException(ResearchProblem.busy, retryAfter: Duration(minutes: 3)));
      final after = await h.queue.run(job.id);
      expect(after!.nextRunAt, h.clock.now.add(const Duration(minutes: 3)));
    });

    test('back online, the retry finishes with the result', () async {
      final h = Harness()..online = false;
      final job = await h.queue.approve(tmt);
      await h.queue.run(job.id);
      h
        ..online = true
        ..clock.advance(const Duration(minutes: 1));
      h.client.answers.add(response([onePrice('a.example.in', '₹54')]));
      final after = await h.queue.run(job.id);
      expect(after!.state, ResearchJobState.ready);
      expect(after.result!.sources, hasLength(1));
      expect(evaluateEvidence(after.request, after.result!).strength, EvidenceStrength.single);
      expect(h.client.sent, [tmtText]);
    });

    test('without background access the job runs in the app and retries on return', () async {
      final h = Harness(background: false);
      final job = await h.queue.approve(tmt);
      expect(job.foreground, isTrue);
      h.client.answers.addAll([const ResearchException(ResearchProblem.offline), response([])]);
      await h.queue.resumeDue();
      expect((await h.store.read(job.id))!.state, ResearchJobState.retrying);
      // Coming back before the retry time does nothing.
      await h.queue.resumeDue();
      expect(h.client.sent, hasLength(1));
      h.clock.advance(const Duration(minutes: 1));
      await h.queue.resumeDue();
      expect((await h.store.read(job.id))!.state, ResearchJobState.ready);
    });

    test('an expired lease is recovered on app open; a live one is left alone', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      await h.store.write(
        job.copyWith(
          state: ResearchJobState.running,
          leaseUntil: () => h.clock.now.add(const Duration(seconds: 30)),
          claimToken: () => 'other',
        ),
      );
      await h.queue.resumeDue();
      expect(h.client.sent, isEmpty, reason: 'another runner holds the lease');
      h.clock.advance(const Duration(seconds: 61));
      h.client.answers.add(response([]));
      await h.queue.resumeDue();
      expect((await h.store.read(job.id))!.state, ResearchJobState.ready);
    });
  });

  group('stops at once', () {
    for (final (failure, name) in [
      (ResearchProblem.quota, 'quota used up'),
      (ResearchProblem.disabled, 'Worker disabled'),
      (ResearchProblem.auth, 'auth refused'),
      (ResearchProblem.refused, 'query refused'),
    ]) {
      test('$name: failed, no retry scheduled', () async {
        final h = Harness();
        final job = await h.queue.approve(tmt);
        h.client.answers.add(ResearchException(failure));
        final after = await h.queue.run(job.id);
        expect(after!.state, ResearchJobState.failed);
        expect(after.problem, failure);
        expect(h.scheduler.scheduled, hasLength(1), reason: 'only the first schedule');
        h.clock.advance(const Duration(hours: 1));
        await h.queue.run(job.id);
        expect(h.client.sent, hasLength(1));
      });
    }
  });

  group('cancellation', () {
    test('cancel deletes the record and its work; a late result is discarded', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      final pending = Completer<ResearchSearchResponse>();
      h.client.answers.add(pending);
      final running = h.queue.run(job.id);
      await Future<void>.delayed(Duration.zero);
      expect((await h.store.read(job.id))!.state, ResearchJobState.running);

      await h.queue.remove(job.id);
      expect(h.scheduler.cancelled, contains(job.id));
      pending.complete(response([onePrice('a.example.in', '₹54')]));
      expect(await running, isNull);
      expect(h.kv.values, isEmpty, reason: 'nothing is written back after cancel');
      expect(h.log.lines.any((l) => l.$2.contains('late result discarded')), isTrue);
    });

    test('a newer approval while running also drops the late result', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      final pending = Completer<ResearchSearchResponse>();
      h.client.answers.add(pending);
      final running = h.queue.run(job.id);
      await Future<void>.delayed(Duration.zero);
      final next = await h.queue.approve(with_(city: 'Nashik'));
      pending.complete(response([onePrice('a.example.in', '₹54')]));
      await running;
      final left = await h.queue.list();
      expect(left.single.id, next.id);
      expect(left.single.result, isNull);
    });
  });

  group('expiry', () {
    test('a result past its 24 hours is deleted from storage', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      h.client.answers.add(response([onePrice('a.example.in', '₹54')]));
      await h.queue.run(job.id);
      expect(h.kv.values, hasLength(1));

      h.clock.advance(ResearchStore.ttl - const Duration(minutes: 1));
      expect(await h.queue.list(), hasLength(1));
      h.clock.advance(const Duration(minutes: 1));
      expect(await h.queue.list(), isEmpty);
      expect(h.kv.values, isEmpty);
    });

    test('a pending job that expires is deleted and never sent', () async {
      final h = Harness()..online = false;
      final job = await h.queue.approve(tmt);
      await h.queue.run(job.id);
      h
        ..online = true
        ..clock.advance(ResearchStore.ttl);
      expect(await h.queue.run(job.id), isNull);
      expect(h.client.sent, isEmpty);
      expect(h.kv.values, isEmpty);
    });

    test('dismissing a result deletes it', () async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      h.client.answers.add(response([]));
      await h.queue.run(job.id);
      await h.queue.remove(job.id);
      expect(h.kv.values, isEmpty);
    });

    test('a record this build cannot read is dropped', () async {
      final h = Harness();
      h.kv.values['research.job.abc'] = '{"broken": true}';
      expect(await h.queue.list(), isEmpty);
      expect(h.kv.values, isEmpty);
    });
  });

  test('the store holds only the approved public fields: no Call, Person or words', () async {
    final h = Harness();
    final job = await h.queue.approve(tmt);
    h.client.answers.add(response([onePrice('a.example.in', '₹54')]));
    await h.queue.run(job.id);
    final keys = (h.kv.values.values.single);
    for (final banned in ['callId', 'personId', 'words', 'transcript', 'phone']) {
      expect(keys.contains(banned), isFalse, reason: banned);
    }
    expect(h.kv.values.keys.single, 'research.job.${job.id}');
    expect(job.id, matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  test('logs carry the opaque id and state only', () async {
    final h = Harness();
    final job = await h.queue.approve(tmt);
    h.client.answers.add(
      response([
        page('shree-steel.example.in', [
          'Rates updated on 18 Dec 2026',
          '10 mm Fe500 TMT bar Rs 54/kg at Shree Steel, Pune',
        ]),
      ]),
    );
    await h.queue.run(job.id);
    h.log.expectClean(['TMT', 'Fe500', 'Pune', 'Rs 54', 'Shree', job.id]);
    expect(h.log.lines, isNotEmpty);
  });

  test('the workmanager research task runs the job named in its input', () async {
    final h = Harness();
    final job = await h.queue.approve(tmt);
    h.client.answers.add(response([]));
    final ok = await runBackgroundTask(
      BackgroundJobs.researchTask,
      input: {BackgroundJobs.researchJobKey: job.id},
      research: h.queue,
    );
    expect(ok, isTrue);
    expect((await h.store.read(job.id))!.state, ResearchJobState.ready);
    expect(BackgroundJobs.researchName(job.id), 'callsathi.research.${job.id}');
  });

  test('the public text is core\'s query, built only from the slots', () {
    expect(ResearchQueries.publicText(tmt), tmtText);
    expect(ResearchQueries.publicText(with_(grade: '', size: '')), 'TMT bar price in Pune INR per kg');
    expect(ResearchQueries.publicText(with_(item: '  TMT   bar ')), tmtText);
    expect(ResearchQueries.check(with_(unit: null)).problems.keys, [ResearchField.unit]);
    expect(ResearchQueries.check(with_(item: 'see https://x.in')).ok, isFalse);
    expect(ResearchQueries.check(with_(city: 'Pune 411001')).problems.keys, [ResearchField.city]);
    expect(ResearchFields.unitFrom('sq ft'), ResearchUnit.sqft);
    expect(ResearchFields.unitFrom('kilo'), ResearchUnit.kg);
  });

  test('a Worker answer for another query is never kept', () async {
    final h = Harness();
    final job = await h.queue.approve(tmt);
    h.client.answers.add(response([], query: 'something else entirely'));
    final after = await h.queue.run(job.id);
    expect(after!.state, ResearchJobState.failed);
    expect(after.problem, ResearchProblem.badAnswer);
    expect(after.result, isNull);
  });

  test('an earlier result can be kept for showing, labelled, with no search', () async {
    final h = Harness();
    final job = await h.queue.keepEarlierResult(tmt, fixtureResponse());
    expect(job.state, ResearchJobState.ready);
    expect(job.origin, ResultOrigin.saved);
    expect(h.client.sent, isEmpty);
    expect(h.scheduler.scheduled, isEmpty);
    final again = (await h.queue.list()).single;
    expect(again.origin, ResultOrigin.saved);
    expect(again.result!.sources, hasLength(5));
  });
}

ResearchFields with_({String? item, String? size, String? grade, Object? unit = _keep, String? city}) => ResearchFields(
  item: item ?? tmt.item,
  size: size ?? tmt.size,
  grade: grade ?? tmt.grade,
  unit: unit == _keep ? tmt.unit : unit as ResearchUnit?,
  city: city ?? tmt.city,
  category: tmt.category,
);

const _keep = Object();
