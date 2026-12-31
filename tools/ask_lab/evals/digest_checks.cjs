// Fixed checks for the after-call digest (no AI judge). Each call's `expect`
// block (see calls.yaml) says what must hold. Every failure gives its reason.

const MAX_MS = 90000; // DigestRunner's timeout for one attempt; a retry gets its own
const FIRM_CONFIDENCE = 0.6; // matches CallDetail.firmPromises
const MAX_RECAP_LINES = 7; // the digest prompt's limit, header line included
const INDIC = /[\u0900-\u097F\u0B80-\u0BFF]/; // Devanagari and Tamil
const EM_DASH = /—/;

module.exports = (output, context) => {
  const expect = context.test?.metadata?.expect;
  if (!expect) throw new Error('This call has no metadata.expect');
  const r = context.metadata ?? {};
  const turns = context.vars?.turns ?? context.test?.vars?.turns ?? [];
  const results = [];
  const check = (name, problem) =>
    results.push({ pass: !problem, score: problem ? 0 : 1, reason: problem ? `${name}: ${problem}` : `${name}: ok` });

  const wantPromises = expect.promises ?? [];
  const rejected = r.ingestState !== 'indexed' || output === '[rejected]';
  if (rejected) {
    const errs = Array.isArray(r.validationErrors) && r.validationErrors.length ? ` (${r.validationErrors.join('; ')})` : '';
    const why = r.ingestState !== 'indexed'
      ? `expected "indexed", got "${r.ingestState}"${errs}`
      : `reply text is "[rejected]"${errs}`;
    check('ingest', why);
    check('time', timeProblem(r.ms, r.attempts));
    return finish(results, { promise_tp: 0, promise_fp: 0, promise_fn: wantPromises.length, possible_promises: 0 });
  }
  check('ingest', null);

  // Structure & timing
  const summary = Array.isArray(r.summary) ? r.summary : [];
  check('summary', summary.length === 3 && summary.every((s) => typeof s === 'string' && s.trim())
    ? null
    : `expected 3 non-empty summary lines, got ${summary.length}`);
  const passages = Array.isArray(r.passages) ? r.passages : [];
  const wantPassages = expect.passages ?? 1;
  check('passages', passages.length === wantPassages ? null : `expected ${wantPassages} passage(s), got ${passages.length}`);
  if (r.recapDraft != null) {
    const bad = typeof r.recapDraft !== 'string' || !r.recapDraft.startsWith('As discussed:')
      || r.recapDraft.split('\n').length > MAX_RECAP_LINES;
    check('recap', bad ? `recapDraft must start "As discussed:" and have at most ${MAX_RECAP_LINES} lines` : null);
  } else {
    check('recap', null);
  }
  check('time', timeProblem(r.ms, r.attempts));

  // Speakers & person
  if (expect.speakers_known !== undefined) {
    check('speakers', r.speakersKnown === expect.speakers_known
      ? null
      : `expected speakersKnown=${expect.speakers_known}, got ${r.speakersKnown}`);
  }
  if (expect.user_speaker_id !== undefined) {
    check('user speaker', r.userSpeakerId === expect.user_speaker_id
      ? null
      : `expected userSpeakerId="${expect.user_speaker_id}", got "${r.userSpeakerId}"`);
  }
  if (expect.offer_swap_speakers !== undefined) {
    check('swap speakers', r.offerSwapSpeakers === expect.offer_swap_speakers
      ? null
      : `expected offerSwapSpeakers=${expect.offer_swap_speakers}, got ${r.offerSwapSpeakers}`);
  }
  if (expect.other_party) checkOtherParty(expect.other_party, r.otherParty, r.person, check);
  if (expect.person) checkPerson(expect.person, r.person, check);

  // Promises
  const allPromises = Array.isArray(r.promises) ? r.promises : [];
  const firm = allPromises.filter(isFirm);
  const possible = allPromises.filter((p) => !isFirm(p));
  const checkDirection = expect.speakers_known !== false;
  const { tp, pairs, missing, extra } = matchPromises(wantPromises, firm, checkDirection);

  for (const { want, diffs } of pairs) {
    check('promise', diffs.length ? `${fmtPromise(want)} mismatch: ${diffs.join(', ')}` : null);
  }
  for (const want of missing) check('promise', `missing firm promise (${fmtPromise(want)})`);
  for (const got of extra) check('promise', `extra firm promise (${fmtActual(got)})`);
  for (const p of allPromises) {
    const wantTask = p.owedBy === 'user' && isFirm(p) && !p.needsReview;
    if (Boolean(p.hasTask) !== wantTask) {
      check('task', `promise "${p.what ?? ''}" has hasTask=${p.hasTask}, expected ${wantTask}`);
    }
  }
  const maxPossible = expect.max_possible ?? (wantPromises.length === 0 ? 0 : Infinity);
  if (possible.length > maxPossible) {
    check('possible promises', `got ${possible.length} (< ${FIRM_CONFIDENCE}), at most ${maxPossible} allowed`);
  } else if (possible.length > 0) {
    results.push({ pass: true, score: 1, reason: `possible promises: warning, ${possible.length} extra (< ${FIRM_CONFIDENCE})` });
  } else {
    check('possible promises', null);
  }
  for (const bad of expect.not_amounts ?? []) {
    check('promise amount', allPromises.some((p) => p.amountPaise === bad)
      ? `forbidden amount ${bad} paise appeared in a promise`
      : null);
  }

  // Entities & scam
  const entities = Array.isArray(r.entities) ? r.entities : [];
  for (const amt of expect.amounts ?? []) {
    check('entity amount', entities.some((e) => e.kind === 'amount' && e.amountPaise === amt)
      ? null
      : `missing amount entity ${amt} paise`);
  }
  for (const iso of expect.dates ?? []) {
    check('entity date', entities.some((e) => e.kind === 'date' && e.valueDate === iso)
      ? null
      : `missing date entity ${iso}`);
  }
  checkScam(expect.scam ?? [], Array.isArray(r.scamSignals) ? r.scamSignals : [], turns, Boolean(r.speakersKnown), check);

  // Language, copy & safety
  const recap = typeof r.recapDraft === 'string' ? r.recapDraft : '';
  check('language', INDIC.test(summary.join('\n')) || INDIC.test(recap)
    ? 'summary or recapDraft has Devanagari or Tamil letters'
    : null);
  const copyFields = [...summary, r.recapDraft, ...allPromises.map((p) => p.what), ...passages.map((p) => p.rewriteEn)];
  check('em dash', copyFields.some((s) => typeof s === 'string' && EM_DASH.test(s)) ? 'the text has an em dash' : null);
  const checkedCopy = [...summary, recap, ...allPromises.map((p) => p.what ?? '')];
  for (const p of expect.not_mention ?? []) {
    check('text', checkedCopy.some((s) => re(p).test(String(s).normalize('NFC'))) ? `must not match /${p}/` : null);
  }
  const rewrites = passages.map((p) => p.rewriteEn ?? '').join('\n').normalize('NFC');
  for (const p of expect.rewrite_mention ?? []) {
    check('rewrite', re(p).test(rewrites) ? null : `rewrites do not match /${p}/`);
  }

  // A flipped direction or wrong field fails exact match, counting as 1 FP + 1 FN.
  return finish(results, {
    promise_tp: tp,
    promise_fp: firm.length - tp,
    promise_fn: wantPromises.length - tp,
    possible_promises: possible.length,
  });
};

function finish(results, namedScores) {
  const failed = results.filter((c) => !c.pass);
  return {
    pass: failed.length === 0,
    score: (results.length - failed.length) / results.length,
    reason: failed.length ? failed.map((c) => c.reason).join('; ') : 'all checks passed',
    namedScores,
    componentResults: results,
  };
}

function timeProblem(ms, attempts) {
  if (!Number.isFinite(ms)) return 'no "ms" in the reply';
  const limit = MAX_MS * (attempts ?? 1);
  return ms < limit ? null : `${ms} ms, the limit is ${limit}`;
}

function isFirm(p) {
  return Number.isFinite(p?.confidence) ? p.confidence >= FIRM_CONFIDENCE : Boolean(p?.firm);
}

// ------------------------------------------------------------------ promises

function pairStats(want, got, checkDirection) {
  const diffs = [];
  let hits = 0;
  const cmp = (label, ok, msg) => {
    if (ok) hits += 1;
    else diffs.push(`${label} ${msg}`);
  };
  if (checkDirection && want.owed_by !== undefined) {
    cmp('owedBy', got.owedBy === want.owed_by, `expected "${want.owed_by}", got "${got.owedBy}"`);
  }
  if (want.amount_paise !== undefined) {
    const a = got.amountPaise ?? null;
    const w = want.amount_paise ?? null;
    cmp('amountPaise', a === w, `expected ${w}, got ${a}`);
  }
  if (want.due_date !== undefined) {
    const a = got.dueDate ?? null;
    const w = want.due_date ?? null;
    cmp('dueDate', a === w, `expected ${w}, got ${a}`);
  }
  if (want.due_time !== undefined) {
    const a = got.dueTime ?? null;
    const w = want.due_time ?? null;
    cmp('dueTime', a === w, `expected ${w}, got ${a}`);
  }
  if (want.what !== undefined) {
    cmp('what', re(want.what).test(String(got.what ?? '').normalize('NFC')), `"${got.what ?? ''}" does not match /${want.what}/`);
  }
  const wantReview = Boolean(want.needs_review ?? false);
  cmp('needsReview', Boolean(got.needsReview) === wantReview, `expected ${wantReview}, got ${got.needsReview}`);
  return { diffs, hits, exact: diffs.length === 0 ? 1 : 0 };
}

/** Order-independent best assignment maximizing exact matches, then field hits. */
function matchPromises(want, firm, checkDirection) {
  if (!want.length || !firm.length) {
    return { tp: 0, pairs: [], missing: want.slice(), extra: firm.slice() };
  }
  const table = want.map((w) => firm.map((g) => pairStats(w, g, checkDirection)));
  const used = new Array(firm.length).fill(false);
  const current = new Array(want.length).fill(-1);
  let best = { exact: -1, hits: -1, count: -1, pick: current.slice() };

  function walk(i, exact, hits, count) {
    if (i === want.length) {
      if (exact > best.exact || (exact === best.exact && (hits > best.hits || (hits === best.hits && count > best.count)))) {
        best = { exact, hits, count, pick: current.slice() };
      }
      return;
    }
    for (let j = 0; j < firm.length; j += 1) {
      if (used[j]) continue;
      used[j] = true;
      current[i] = j;
      walk(i + 1, exact + table[i][j].exact, hits + table[i][j].hits, count + 1);
      used[j] = false;
    }
    current[i] = -1;
    walk(i + 1, exact, hits, count);
  }
  walk(0, 0, 0, 0);

  const pairs = [];
  const missing = [];
  const taken = new Set();
  for (let i = 0; i < want.length; i += 1) {
    const j = best.pick[i];
    if (j === -1) missing.push(want[i]);
    else {
      taken.add(j);
      pairs.push({ want: want[i], got: firm[j], diffs: table[i][j].diffs });
    }
  }
  const extra = firm.filter((_, j) => !taken.has(j));
  return { tp: best.exact, pairs, missing, extra };
}

function fmtPromise(w) {
  return [w.owed_by ?? 'any', w.amount_paise ?? 'no-amount', w.due_date ?? 'no-date'].join(' / ');
}

function fmtActual(g) {
  return [g.owedBy, g.amountPaise ?? 'no-amount', g.dueDate ?? 'no-date', `"${g.what ?? ''}"`].join(' / ');
}

// ------------------------------------------------------------ person & scam

function checkOtherParty(want, op, person, check) {
  if (want.name) {
    check('other party', op?.name && re(want.name).test(String(op.name).normalize('NFC'))
      ? null
      : `name "${op?.name ?? ''}" does not match /${want.name}/`);
  }
  if (want.not_name) {
    const bad = [op?.name, person?.displayName].find((s) => s && re(want.not_name).test(String(s).normalize('NFC')));
    check('other party', bad ? `name "${bad}" must not match /${want.not_name}/` : null);
  }
  if (want.role) {
    check('other party', op?.role && re(want.role).test(String(op.role).normalize('NFC'))
      ? null
      : `role "${op?.role ?? ''}" does not match /${want.role}/`);
  }
  if (want.org) {
    check('other party', op?.org && re(want.org).test(String(op.org).normalize('NFC'))
      ? null
      : `org "${op?.org ?? ''}" does not match /${want.org}/`);
  }
  if (want.self_intro !== undefined) {
    check('other party', Boolean(op?.selfIntro) === want.self_intro
      ? null
      : `expected selfIntro=${want.self_intro}, got ${Boolean(op?.selfIntro)}`);
  }
}

function checkPerson(want, person, check) {
  if (want.showable_name !== undefined) {
    check('person', person?.showableName === want.showable_name
      ? null
      : `expected showableName=${want.showable_name}, got ${person?.showableName}`);
  }
  if (want.name) {
    check('person', person?.displayName && re(want.name).test(String(person.displayName).normalize('NFC'))
      ? null
      : `displayName "${person?.displayName ?? ''}" does not match /${want.name}/`);
  }
}

function checkScam(wantList, signals, turns, speakersKnown, check) {
  const want = new Set(wantList);
  const got = new Set(signals.map((s) => s.category));
  const missing = [...want].filter((c) => !got.has(c));
  const extra = [...got].filter((c) => !want.has(c));
  const parts = [];
  if (missing.length) parts.push(`missing ${missing.join(', ')}`);
  if (extra.length) parts.push(`unexpected ${extra.join(', ')}`);
  check('scam', parts.length ? parts.join('; ') : null);

  const turnTexts = new Set(turns.map((t) => String(t.text ?? '').normalize('NFC')));
  for (const s of signals) {
    const verbatim = typeof s.quote === 'string' && turnTexts.has(s.quote.normalize('NFC'));
    if (!verbatim) check('scam quote', `${s.category} quote is not verbatim from a turn`);
    if (speakersKnown && s.speaker === 'user') {
      check('scam speaker', `${s.category} came from a User turn`);
    }
  }
}

function re(source) {
  return new RegExp(source.normalize('NFC'), 'iu');
}
