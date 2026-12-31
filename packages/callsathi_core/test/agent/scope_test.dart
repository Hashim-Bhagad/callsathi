import 'dart:io';

import 'package:callsathi_core/src/agent/scope.dart';
import 'package:test/test.dart';

import 'scope_cases.dart';

void main() {
  test('questions about the calls are never turned away', () {
    expect({for (final q in allowed) if (offScope(q) case final k?) q: k.name}, isEmpty);
  });

  test('requests for something else are turned away, each for its own reason', () {
    expect({
      for (final MapEntry(key: kind, value: qs) in refused.entries)
        for (final q in qs)
          if (offScope(q) != kind) q: '${offScope(q)?.name}, not ${kind.name}',
    }, isEmpty);
  });

  test('every question of the live evals is let through', () {
    final yaml = File('../../tools/ask_lab/evals/questions.yaml').readAsStringSync();
    final qs = [for (final m in RegExp(r'^    question: (?!\|)(.+)$', multiLine: true).allMatches(yaml)) m[1]!];
    expect(qs.length, greaterThan(30));
    expect({for (final q in qs) if (offScope(q) case final k?) q: k.name}, isEmpty);
  });

  test('on a call, "please call me and tell me" is not a request to the app', () {
    const said = 'call me tomorrow and tell me the price';
    expect(offScope('Can you call Ramesh and tell him?', heard: true), isNull);
    expect(offScope(said, heard: true), isNull);
    expect(offScope('So tell me about yourself', heard: true), OffScope.study);
    expect(offScope('Can you write a program to reverse a linked list?', heard: true), OffScope.code);
    for (final q in [
      'What is the price of the matte tiles?',
      'Can you explain the warranty?',
      'When will it be delivered?',
      'Can you build the website by Friday?',
      'How much stock can you pick up tomorrow?',
    ]) {
      expect(offScope(q, heard: true), isNull, reason: q);
    }
  });

  test('it is fast, also on very long text', () {
    final sw = Stopwatch()..start();
    for (final s in ['write a ' * 3000, 'interview ' * 2000, 'क्या ' * 3000, 'ko call ' * 3000, '"' * 9000]) {
      offScope(s);
    }
    expect(sw.elapsedMilliseconds, lessThan(3000));
  });

  test('code is seen, and amounts, times and brackets are not code', () {
    for (final s in [
      '```\nx\n```',
      'def add(a, b): return a + b',
      'Use print("hi") here',
      '<b>Ramesh</b>',
      'SELECT name FROM users',
      'for (int i = 0; i < 5; i++) {}',
      'for x in items:\n    total += x',
      'for x in range(10): print(x)',
      '  return total;',
      'if (ok) return true;',
      'const x = 5;',
      'x => x + 1',
      '(a, b) => a + b',
      'prices.map(p => p.total)',
      'ids.forEach(id => remove(id))',
      'onTap: () => close()',
      'items => { save() }',
      '{"a": 1}',
    ]) {
      expect(hasCode(s), isTrue, reason: s);
    }
    for (final s in [
      'Ramesh quoted ₹12,000 for 20 boxes (2x2, matte).',
      'He said "less than 5 days" and 40% now; the rest later.',
      'If (and only if) the truck comes, pay 3,500.',
      'Print 10 copies (A4) for Anita.',
      'The code is 4471. I <3 it',
      'He will return the tiles; import duty is extra.',
      'Ramesh will return Monday; Suresh pays the rest',
      'The rate for tiles in Pune: ₹62 per sq ft [[p:12]]',
      'Meetings for Ravi in March: 3 and 5',
      'Select 5 boxes from the shop',
      'Rate 62 => 65 per kg',
      'Delivery => 3 days',
      'Sunday => closed',
      'Delivery (Mumbai) => 3 days (free)',
      'Old rate => new rate, 20 boxes => ₹12,000',
      'रमेश ने ₹12,000 बोला (20 डिब्बे)।',
    ]) {
      expect(hasCode(s), isFalse, reason: s);
    }
  });

  test('a draft needs the User to have asked for one', () {
    for (final q in ['Send Ramesh a recap', 'yaad dila dena', 'रमेश को मैसेज भेजो', 'आठवण कर', 'மெசேஜ் அனுப்பு']) {
      expect(wantsDraft(q), isTrue, reason: q);
    }
    for (final q in ['What did Ramesh quote?', 'tile quote?', 'रमेश ने कितना कहा?', 'ரமேஷ் எவ்வளவு கேட்டார்?']) {
      expect(wantsDraft(q), isFalse, reason: q);
    }
    expect(wantsDraft('the second one', ['Draft a message to him']), isTrue);
  });
}
