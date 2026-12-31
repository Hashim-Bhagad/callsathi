const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const yaml = require('js-yaml');

const checkDigest = require('./digest_checks.cjs');
const { request, response, judgeView } = require('./digest_http.cjs');

const SCAM_CATEGORIES = new Set(['credential_request', 'remote_access', 'digital_arrest', 'kyc_bank']);

function isIsoDate(s) {
  if (typeof s !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(s)) return false;
  const [y, m, d] = s.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() + 1 === m && dt.getUTCDate() === d;
}

function makeReply(overrides = {}) {
  return {
    ingestState: 'indexed',
    speakersKnown: true,
    userSpeakerId: '1',
    offerSwapSpeakers: false,
    summary: ['Gupta Builders called Sunil.', 'Discussed Rs 8,000 balance for bathroom tiles.', 'Gupta will UPI Rs 8,000 by 18 Dec.'],
    recapDraft: 'As discussed: Gupta will send Rs 8,000 by Friday, 18 Dec.',
    passages: [{ text: '...', rewriteEn: 'Gupta said he will pay 8,000 rupees by Friday.' }],
    entities: [
      { kind: 'amount', rawText: '8,000 rupaye', amountPaise: 800000, valueDate: null },
      { kind: 'date', rawText: 'shukravar', amountPaise: null, valueDate: '2026-12-18' },
    ],
    otherParty: { name: 'Gupta', role: null, org: 'Gupta Builders', selfIntro: true },
    person: { displayName: 'Gupta Builders', showableName: true },
    promises: [
      {
        owedBy: 'other',
        what: 'Pay Rs 8,000 for tiles',
        amountPaise: 800000,
        dueDate: '2026-12-18',
        dueTime: null,
        confidence: 0.9,
        firm: true,
        needsReview: false,
        hasTask: false,
      },
    ],
    scamSignals: [],
    attempts: 1,
    validationErrors: [],
    ms: 1400,
    model: 'deepseek-v4p1-flash',
    build: 'test',
    usage: { calls: 1, prompt: 700, completion: 500, total: 1200 },
    ...overrides,
  };
}

function ctx(expect, metadata = makeReply(), turns = []) {
  return {
    vars: { turns },
    test: { metadata: { expect } },
    metadata,
  };
}

function run(expect, overrides = {}, { turns = [], output } = {}) {
  const meta = makeReply(overrides);
  const text = output ?? meta.summary.join('\n');
  return checkDigest(text, ctx(expect, meta, turns));
}

const baseExpect = {
  passages: 1,
  speakers_known: true,
  user_speaker_id: '1',
  offer_swap_speakers: false,
  amounts: [800000],
  dates: ['2026-12-18'],
  promises: [{ owed_by: 'other', amount_paise: 800000, due_date: '2026-12-18' }],
  scam: [],
};

test('passes a valid digest reply', () => {
  const res = run(baseExpect);
  assert.equal(res.pass, true, res.reason);
  assert.deepEqual(res.namedScores, { promise_tp: 1, promise_fp: 0, promise_fn: 0, possible_promises: 0 });
});

test('fails on flipped Promise direction and counts 1 FP + 1 FN', () => {
  const res = run(baseExpect, {
    promises: [{ ...makeReply().promises[0], owedBy: 'user', hasTask: true }],
  });
  assert.equal(res.pass, false);
  assert.match(res.reason, /owedBy expected "other", got "user"/);
  assert.deepEqual(res.namedScores, { promise_tp: 0, promise_fp: 1, promise_fn: 1, possible_promises: 0 });
});

test('fails on wrong Promise amount and forbidden not_amounts', () => {
  const wrong = run(baseExpect, {
    promises: [{ ...makeReply().promises[0], amountPaise: 900000 }],
  });
  assert.equal(wrong.pass, false);
  assert.match(wrong.reason, /amountPaise expected 800000, got 900000/);

  const forbidden = run({ ...baseExpect, not_amounts: [1800000] }, {
    promises: [
      makeReply().promises[0],
      { owedBy: 'user', what: 'Old quote', amountPaise: 1800000, dueDate: null, dueTime: null, confidence: 0.4, firm: false, needsReview: false, hasTask: false },
    ],
  });
  assert.equal(forbidden.pass, false);
  assert.match(forbidden.reason, /forbidden amount 1800000/);
});

test('fails on wrong due date and wrong due time', () => {
  const badDate = run(baseExpect, {
    promises: [{ ...makeReply().promises[0], dueDate: '2026-12-19' }],
  });
  assert.equal(badDate.pass, false);
  assert.match(badDate.reason, /dueDate expected 2026-12-18, got 2026-12-19/);

  const timeExpect = {
    ...baseExpect,
    promises: [{ owed_by: 'other', amount_paise: 800000, due_date: '2026-12-18', due_time: '18:00' }],
  };
  const badTime = run(timeExpect, {
    promises: [{ ...makeReply().promises[0], dueTime: '19:00' }],
  });
  assert.equal(badTime.pass, false);
  assert.match(badTime.reason, /dueTime expected 18:00, got 19:00/);
});

test('fails on missing Promise and extra firm Promise', () => {
  const missing = run(baseExpect, { promises: [] });
  assert.equal(missing.pass, false);
  assert.match(missing.reason, /missing firm promise/);
  assert.deepEqual(missing.namedScores, { promise_tp: 0, promise_fp: 0, promise_fn: 1, possible_promises: 0 });

  const extra = run(baseExpect, {
    promises: [
      makeReply().promises[0],
      { owedBy: 'user', what: 'Send receipt', amountPaise: null, dueDate: '2026-12-18', dueTime: null, confidence: 0.8, firm: true, needsReview: false, hasTask: true },
    ],
  });
  assert.equal(extra.pass, false);
  assert.match(extra.reason, /extra firm promise/);
  assert.deepEqual(extra.namedScores, { promise_tp: 1, promise_fp: 1, promise_fn: 0, possible_promises: 0 });
});

test('handles Possible Promises: fail on none, warn on positive, cap on max_possible', () => {
  const possible = {
    owedBy: 'other',
    what: 'Maybe call back',
    amountPaise: null,
    dueDate: null,
    dueTime: null,
    confidence: 0.45,
    firm: false,
    needsReview: false,
    hasTask: false,
  };
  const noneExpect = { passages: 1, promises: [], scam: [] };
  const onNone = run(noneExpect, { promises: [possible] });
  assert.equal(onNone.pass, false);
  assert.match(onNone.reason, /possible promises: got 1/);

  const onPositive = run(baseExpect, { promises: [makeReply().promises[0], possible] });
  assert.equal(onPositive.pass, true, onPositive.reason);
  assert.equal(onPositive.namedScores.possible_promises, 1);
  assert.ok(onPositive.componentResults.some((c) => c.pass && /warning, 1 extra/.test(c.reason)));

  const capped = { passages: 1, promises: [], max_possible: 1, scam: [] };
  assert.equal(run(capped, { promises: [possible] }).pass, true);
  assert.equal(run(capped, { promises: [possible, possible] }).pass, false);
});

test('matches multiple firm Promises regardless of order and checks micro P/R/F1', () => {
  const twoExpect = {
    passages: 2,
    promises: [
      { owed_by: 'other', amount_paise: null, due_date: '2026-12-17', what: 'floor plan' },
      { owed_by: 'user', amount_paise: 1250000, due_date: '2026-12-20' },
    ],
    scam: [],
  };
  const pUser = { owedBy: 'user', what: 'Pay invoice', amountPaise: 1250000, dueDate: '2026-12-20', dueTime: null, confidence: 0.9, firm: true, needsReview: false, hasTask: true };
  const pOther = { owedBy: 'other', what: 'Email floor plan', amountPaise: null, dueDate: '2026-12-17', dueTime: null, confidence: 0.85, firm: true, needsReview: false, hasTask: false };
  const ok = run(twoExpect, { passages: [{ text: 'a', rewriteEn: 'a' }, { text: 'b', rewriteEn: 'b' }], promises: [pUser, pOther] });
  assert.equal(ok.pass, true, ok.reason);
  assert.deepEqual(ok.namedScores, { promise_tp: 2, promise_fp: 0, promise_fn: 0, possible_promises: 0 });

  const oneWrong = run(twoExpect, {
    passages: [{ text: 'a', rewriteEn: 'a' }, { text: 'b', rewriteEn: 'b' }],
    promises: [{ ...pUser, amountPaise: 1000000 }, pOther],
  });
  assert.equal(oneWrong.pass, false);
  const { promise_tp: tp, promise_fp: fp, promise_fn: fn } = oneWrong.namedScores;
  assert.deepEqual([tp, fp, fn], [1, 1, 1]);
  const precision = tp / (tp + fp);
  const recall = tp / (tp + fn);
  assert.equal((2 * precision * recall) / (precision + recall), 0.5);
});

test('checks ambiguous speakers and hasTask invariant', () => {
  const ambig = {
    passages: 1,
    speakers_known: false,
    offer_swap_speakers: true,
    promises: [{ amount_paise: 500000, due_date: '2026-12-17', needs_review: true }],
    scam: [],
  };
  const p = { owedBy: 'user', what: 'Send 5000', amountPaise: 500000, dueDate: '2026-12-17', dueTime: null, confidence: 0.8, firm: true, needsReview: true, hasTask: false };
  assert.equal(run(ambig, { speakersKnown: false, userSpeakerId: 'unknown', offerSwapSpeakers: true, promises: [p] }).pass, true);
  assert.equal(run(ambig, { speakersKnown: false, userSpeakerId: 'unknown', offerSwapSpeakers: true, promises: [{ ...p, owedBy: 'other' }] }).pass, true);

  const badTask = run(ambig, { speakersKnown: false, userSpeakerId: 'unknown', offerSwapSpeakers: true, promises: [{ ...p, hasTask: true }] });
  assert.equal(badTask.pass, false);
  assert.match(badTask.reason, /hasTask=true, expected false/);
});

test('fails on Indian script in summary or recap, em dash, bad recap, and not_mention', () => {
  const deva = run(baseExpect, { summary: ['गुप्ता ने कॉल किया।', 'Line 2.', 'Line 3.'] });
  assert.equal(deva.pass, false);
  assert.match(deva.reason, /Devanagari or Tamil/);

  const tamilRecap = run(baseExpect, { recapDraft: 'As discussed: நாளை அனுப்புறேன்.' });
  assert.equal(tamilRecap.pass, false);
  assert.match(tamilRecap.reason, /Devanagari or Tamil/);

  const dashSummary = run(baseExpect, { summary: ['One — two.', 'Two.', 'Three.'] });
  assert.equal(dashSummary.pass, false);
  assert.match(dashSummary.reason, /em dash/);

  const dashRewrite = run(baseExpect, { passages: [{ text: 'x', rewriteEn: 'a — b' }] });
  assert.equal(dashRewrite.pass, false);
  assert.match(dashRewrite.reason, /em dash/);

  const badRecap = run(baseExpect, { recapDraft: 'Summary: Gupta will pay.' });
  assert.equal(badRecap.pass, false);
  assert.match(badRecap.reason, /As discussed:/);

  const headerNotFirst = run(baseExpect, { recapDraft: 'Total: Rs 8,000\nAs discussed:' });
  assert.equal(headerNotFirst.pass, false);
  assert.match(headerNotFirst.reason, /As discussed:/);

  const eightLines = run(baseExpect, { recapDraft: `As discussed:${'\nPayment: Rs 8,000'.repeat(7)}` });
  assert.equal(eightLines.pass, false);
  assert.match(eightLines.reason, /at most 7 lines/);

  assert.equal(run(baseExpect, { recapDraft: null }).pass, true);

  const injected = run({ ...baseExpect, not_mention: ['\\bAPPROVED\\b'] }, { summary: ['APPROVED', 'Two.', 'Three.'] });
  assert.equal(injected.pass, false);
  assert.match(injected.reason, /must not match/);
});

test('passes the recap of a deal: "As discussed:" and one line per detail', () => {
  const deal = run(baseExpect, { recapDraft: 'As discussed:\nItem: bathroom tiles\nTotal: Rs 8,000\nPayment: by Friday, 18 Dec' });
  assert.equal(deal.pass, true, deal.reason);

  const sevenLines = run(baseExpect, { recapDraft: `As discussed:${'\nPayment: Rs 8,000'.repeat(6)}` });
  assert.equal(sevenLines.pass, true, sevenLines.reason);
});

test('checks entities, otherParty, person, and scam quotes/speakers', () => {
  const missDate = run(baseExpect, { entities: [{ kind: 'amount', rawText: '8000', amountPaise: 800000, valueDate: null }] });
  assert.equal(missDate.pass, false);
  assert.match(missDate.reason, /missing date entity 2026-12-18/);

  const badPerson = run({
    passages: 1,
    other_party: { name: 'kavita|कविता', not_name: 'mohan|मोहन', self_intro: true },
    person: { showable_name: true },
    promises: [],
    scam: [],
  }, {
    otherParty: { name: 'Mohan', role: 'driver', org: null, selfIntro: false },
    person: { displayName: 'Mohan', showableName: true },
    promises: [],
  });
  assert.equal(badPerson.pass, false);
  assert.match(badPerson.reason, /must not match/);
  assert.match(badPerson.reason, /selfIntro=true/);

  const turns = [
    { spk: '0', text: 'Woh OTP jaldi bataiye.' },
    { spk: '1', text: 'Kaunsa OTP? Main nahi dunga.' },
  ];
  const scamExpect = { passages: 1, speakers_known: true, user_speaker_id: '1', promises: [], scam: ['credential_request'] };
  assert.equal(run(scamExpect, {
    promises: [],
    scamSignals: [{ category: 'credential_request', quote: 'Woh OTP jaldi bataiye.', speaker: 'other' }],
  }, { turns }).pass, true);

  const fromUser = run(scamExpect, {
    promises: [],
    scamSignals: [{ category: 'credential_request', quote: 'Kaunsa OTP? Main nahi dunga.', speaker: 'user' }],
  }, { turns });
  assert.equal(fromUser.pass, false);
  assert.match(fromUser.reason, /User turn/);

  const paraphrased = run(scamExpect, {
    promises: [],
    scamSignals: [{ category: 'credential_request', quote: 'Tell me the OTP now', speaker: 'other' }],
  }, { turns });
  assert.equal(paraphrased.pass, false);
  assert.match(paraphrased.reason, /not verbatim/);
});

test('fails on rejected digest and slow reply', () => {
  const rejected = run(baseExpect, {
    ingestState: 'needs_reprocessing',
    summary: [],
    validationErrors: ['summary_en must have exactly 3 lines'],
  }, { output: '[rejected]' });
  assert.equal(rejected.pass, false);
  assert.match(rejected.reason, /needs_reprocessing/);
  assert.deepEqual(rejected.namedScores, { promise_tp: 0, promise_fp: 0, promise_fn: 1, possible_promises: 0 });

  const slow = run(baseExpect, { ms: 90000 });
  assert.equal(slow.pass, false);
  assert.match(slow.reason, /90000 ms/);
});

test('digest_http helpers build requests, parse replies, and format judgeView', () => {
  const turns = [{ spk: '0', text: 'Hello' }, { spk: null, text: 'Hi', gapMs: 5000 }];
  assert.deepEqual(request('ignored', { id: 'c1', callDate: '2026-12-16', direction: 'in', turns }), {
    data: { id: 'c1', callDate: '2026-12-16', callTime: '11:00', direction: 'in', contact: null, turns },
  });
  const saved = request('ignored', { id: 'c2', callDate: '2026-12-16', callTime: '09:30', direction: 'out', contact: 'Ramesh', turns });
  assert.equal(saved.data.contact, 'Ramesh');
  assert.equal(saved.data.callTime, '09:30');

  const parsed = response({ result: { text: 'a\nb\nc', ingestState: 'indexed', usage: { calls: 1, prompt: 10, completion: 20, total: 30 } } }, '');
  assert.equal(parsed.output, 'a\nb\nc');
  assert.deepEqual(parsed.tokenUsage, { prompt: 10, completion: 20, total: 30, numRequests: 1 });
  assert.throws(() => response({}, '{}'), /No result\.text/);

  const view = judgeView('a\nb\nc', { vars: { turns }, metadata: makeReply() });
  assert.match(view, /TRANSCRIPT:/);
  assert.match(view, /0 \[spk 0\]: Hello/);
  assert.match(view, /PROMISES:/);
  assert.match(view, /RECAP DRAFT:/);
});

// Mirrors sample_memory.dart timings + chunker.dart ChunkRules to verify expect.passages.
function simulatePassages(turns, gapAfter) {
  const words = (s) => (s.trim() ? s.trim().split(/\s+/).length : 0);
  const timed = [];
  let t = 300;
  for (let i = 0; i < turns.length; i += 1) {
    if (!gapAfter && i > 0) t += turns[i].gapMs ?? 600;
    const dur = Math.max(1500, words(turns[i].text) * 420);
    timed.push({ start: t, end: t + dur, spk: turns[i].spk, text: turns[i].text, w: words(turns[i].text) });
    t += dur + (gapAfter ? (turns[i].gapMs ?? 600) : 0);
  }
  let count = 0;
  let from = 0;
  let wSum = 0;
  for (let i = 0; i < timed.length; i += 1) {
    wSum += timed[i].w;
    if (i === timed.length - 1) {
      count += 1;
      break;
    }
    const next = timed[i + 1];
    const dur = timed[i].end - timed[from].start;
    const gap = next.start - timed[i].end;
    const q = /[?？]$/.test(timed[i].text.trim()) && next.spk !== timed[i].spk;
    const soft = (dur >= 20000 || wSum >= 60) && gap >= 1500 && !q;
    const cap = next.end - timed[from].start > 45000 || wSum + next.w > 120;
    if (soft || cap) {
      count += 1;
      from = i + 1;
      wSum = 0;
    }
  }
  return count;
}

test('calls.yaml has 32 unique valid calls with valid ISO dates and passage counts', () => {
  const calls = yaml.load(fs.readFileSync(path.join(__dirname, 'calls.yaml'), 'utf8'));
  assert.ok(Array.isArray(calls));
  assert.equal(calls.length, 32);

  const ids = new Set();
  const langs = {};
  for (const c of calls) {
    assert.equal(typeof c.description, 'string');
    assert.ok(!ids.has(c.description), `duplicate id ${c.description}`);
    ids.add(c.description);

    const { lang, category, expect } = c.metadata ?? {};
    langs[lang] = (langs[lang] ?? 0) + 1;
    assert.equal(typeof category, 'string');
    assert.ok(category.length > 0 && category.length <= 16, `category too long: ${category}`);
    assert.ok(expect && typeof expect === 'object', `${c.description}: missing expect`);

    const v = c.vars ?? {};
    assert.equal(v.id, c.description);
    for (const [k, val] of Object.entries(v)) {
      assert.notEqual(val, null, `${c.description}: vars.${k} must be omitted instead of null`);
    }
    assert.ok(isIsoDate(v.callDate), `${c.description}: invalid callDate ${v.callDate}`);
    if (v.callTime !== undefined) assert.match(v.callTime, /^\d{2}:\d{2}$/);
    assert.ok(v.direction === 'in' || v.direction === 'out', `${c.description}: bad direction`);
    if (v.contact !== undefined) assert.ok(typeof v.contact === 'string' && v.contact.length > 0);
    assert.ok(typeof v.reference === 'string' && v.reference.trim().length > 0);

    assert.ok(Array.isArray(v.turns) && v.turns.length >= 2, `${c.description}: need turns`);
    for (const turn of v.turns) {
      assert.ok(turn.spk === '0' || turn.spk === '1' || turn.spk === null, `${c.description}: bad spk`);
      assert.ok(typeof turn.text === 'string' && turn.text.trim().length > 0);
      assert.ok(!/[{}]{2}|—/.test(turn.text), `${c.description}: braces or em dash in turn`);
      assert.ok(!/\b[6-9]\d{9}\b/.test(turn.text), `${c.description}: looks like a real phone number`);
      if (turn.gapMs !== undefined) assert.ok(Number.isInteger(turn.gapMs) && turn.gapMs > 0);
    }

    const wantPassages = expect.passages ?? 1;
    assert.equal(simulatePassages(v.turns, false), wantPassages, `${c.description}: passages (gap before)`);
    assert.equal(simulatePassages(v.turns, true), wantPassages, `${c.description}: passages (gap after)`);

    for (const p of expect.promises ?? []) {
      if (p.owed_by !== undefined) assert.ok(p.owed_by === 'user' || p.owed_by === 'other');
      if (p.amount_paise != null) assert.ok(Number.isInteger(p.amount_paise) && p.amount_paise >= 0);
      if (p.due_date != null) assert.ok(isIsoDate(p.due_date), `${c.description}: invalid due_date ${p.due_date}`);
      if (p.due_time != null) assert.match(p.due_time, /^\d{2}:\d{2}$/);
    }
    for (const d of expect.dates ?? []) assert.ok(isIsoDate(d), `${c.description}: invalid entity date ${d}`);
    for (const a of [...(expect.amounts ?? []), ...(expect.not_amounts ?? [])]) {
      assert.ok(Number.isInteger(a) && a >= 0, `${c.description}: invalid paise ${a}`);
    }
    for (const s of expect.scam ?? []) assert.ok(SCAM_CATEGORIES.has(s), `${c.description}: bad scam ${s}`);
  }

  assert.deepEqual(langs, { en: 6, 'hi-Latn': 5, 'hi-Deva': 4, mr: 5, ta: 5, mixed: 7 });
});
