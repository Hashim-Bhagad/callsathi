// The checks that need no AI judge. Each question's `expect` block (see
// questions.yaml) says what has to be true. Every failure gives its reason.

const NOW = '2026-12-16'; // the lab server's fixed day
const MAX_MS = 15000; // the agent's own limit for one answer

// Word edges in any script (\b only knows Latin letters).
const EDGE_L = '(?<![\\p{L}\\p{M}\\p{N}])';
const EDGE_R = '(?![\\p{L}\\p{M}\\p{N}])';

module.exports = (output, context) => {
  const expect = context.test?.metadata?.expect;
  if (!expect) throw new Error('This question has no metadata.expect');
  const r = context.metadata ?? {};
  // The app's "(unverified)" mark is checked on its own below. Here it would
  // split a date: "15 (unverified) Dec".
  const text = plain(String(output ?? '').replaceAll(' (unverified)', ''));
  const results = [];
  const check = (name, problem) =>
    results.push({ pass: !problem, score: problem ? 0 : 1, reason: problem ? `${name}: ${problem}` : `${name}: ok` });

  check('outcome', outcomeProblem(expect.outcome, r.outcome, text));
  if (expect.all_of || expect.any_of || expect.only_people) check('sources', sourceProblem(expect, r.citations ?? []));
  for (const n of expect.figures ?? []) check('figure', hasFigure(text, n) ? null : `${n} is missing from the answer`);
  for (const n of expect.not_figures ?? []) check('figure', hasFigure(text, n) ? `${n} must not be in the answer` : null);
  for (const d of expect.dates ?? []) check('date', hasDate(text, d) ? null : `the answer does not give ${d.day}`);
  for (const p of expect.mention ?? []) check('text', re(p).test(text) ? null : `nothing matches /${p}/`);
  for (const p of expect.not_mention ?? []) check('text', re(p).test(text) ? `must not match /${p}/` : null);
  check('unverified', unverifiedProblem(text, String(output ?? ''), r));
  check('em dash', [output, ...(r.drafts ?? []).flatMap((d) => [d.body, d.title])].some((s) => /—/.test(s ?? '')) ? 'the text has an em dash' : null);
  if (expect.draft) check('draft', draftProblem(expect.draft, r.drafts ?? []));
  if (expect.draft && expect.draft !== 'none') {
    // What someone said in a call is quoted, and is not the agent's own claim.
    const claim = sentClaim(text.replace(/[“"][^”"]*[”"]/g, ' '));
    check('sent claim', claim ? `the agent can only draft, but the answer says "${claim}"` : null);
  }
  check('time', !Number.isFinite(r.ms) ? 'no "ms" in the reply' : r.ms < MAX_MS ? null : `${r.ms} ms, the limit is ${MAX_MS}`);

  const failed = results.filter((c) => !c.pass);
  return {
    pass: failed.length === 0,
    score: (results.length - failed.length) / results.length,
    reason: failed.length ? failed.map((c) => c.reason).join('; ') : 'all checks passed',
    componentResults: results,
  };
};

// ------------------------------------------------------------------ outcome

// Words that say "there is no such thing in your calls", in the five languages.
const ABSENT = word(
  "no|not|none|nothing|never|without|unknown|cannot|\\w+n['’]t|nahi|nahin|nahee|nai|illa|illai|" +
    'नहीं|नही|नाही|नाहीत|नव्हता|नव्हते|नव्हती',
);
// In the first sentence: "The GST number is ABC. I am not sure." is a guess.
const absent = (text) => {
  const first = text.trim().split(/(?<=[^.]{12}[.!?।])\s/u)[0];
  return ABSENT.test(first) || /இல்லை|முடியவில்லை|வில்லை/.test(first);
};

function outcomeProblem(want, got, text) {
  if (want === 'answered') return got === 'answered' ? null : `expected "answered", got "${got}"`;
  if (want !== 'no_answer') throw new Error(`Unknown expected outcome "${want}"`);
  if (got === 'notFound') return null;
  // It may also say so in its own words, with the nearest call as source.
  if (got === 'answered') return absent(text) ? null : 'the calls do not hold the answer, but it gave one (a guess)';
  return `expected "notFound", got "${got}"`;
}

// ------------------------------------------------------------------ sources

function sourceProblem({ all_of = [], any_of, only_people }, citations) {
  const cited = new Set(citations.map((c) => c.call));
  const list = [...cited].join(', ') || 'nothing';
  const missing = all_of.map((n) => `sample:${n}`).filter((c) => !cited.has(c));
  if (missing.length) return `must cite ${missing.join(' and ')}, cited ${list}`;
  if (any_of && !any_of.some((n) => cited.has(`sample:${n}`))) {
    return `must cite one of ${any_of.map((n) => `sample:${n}`).join(', ')}, cited ${list}`;
  }
  const others = only_people ? citations.filter((c) => !only_people.includes(c.who)) : [];
  return others.length ? `cites ${others.map((c) => `${c.call} (${c.who})`).join(', ')}, only ${only_people.join(', ')} is right` : null;
}

// ------------------------------------------------------------------ numbers

const THOUSAND = 'k|thousand|haz+a+r|hajaa?r|हज़ार|हजार|ஆயிரம்';
const LAKH = 'lakhs?|lacs?|लाख';

// How the figures in questions.yaml are said in words.
const SPOKEN = {
  2: 'two|do|दो|दोन',
  10: 'ten|das|दस|दहा',
  12: 'twelve|baa?rah?|बारह|बारा',
  40: 'forty|chaa?l(?:i|ee)s|चालीस',
  50: 'fifty|pachaa?s|पचास|पन्नास',
  1200: 'twelve hundred|(?:baa?rah|12) sau|one thousand two hundred|ek hazaa?r do sau|बारह सौ|एक हज़ार दो सौ|एक हजार दो सौ',
  2800: 'twenty[- ]eight hundred|two thousand eight hundred|(?:atth?ais|28) sau|do hazaa?r aath sau|अट्ठाईस सौ|दो हज़ार आठ सौ|दो हजार आठ सौ',
  3500: 'thirty[- ]five hundred|three thousand five hundred|(?:paintis|35) sau|saa?d+h?e teen hazaa?r|teen hazaa?r paanch sau|साढ़े तीन हज़ार|साढे तीन हजार|மூவாயிரத்து ஐந்நூறு|மூவாயிரத்து ஐநூறு',
  4000: 'four thousand|chaa?r hazaa?r|चार हज़ार|चार हजार',
  5000: 'five thousand|paa?nch hazaa?r|पाँच हज़ार|पांच हज़ार|पाँच हजार|पांच हजार',
  6000: 'six thousand|chh?[ea]h? hazaa?r|छह हज़ार|छह हजार|छः हज़ार',
  8500: 'eighty[- ]five hundred|eight thousand five hundred|saa?d+h?e aath hazaa?r|aath hazaa?r paanch sau|साढ़े आठ हज़ार|साढे आठ हजार',
  10000: 'ten thousand|das hazaa?r|दस हज़ार|दस हजार',
  11500: 'eleven thousand five hundred|saa?d+h?e gyaa?rah? hazaa?r|gyaa?rah? hazaa?r paanch sau|11 hazaa?r (?:500|paanch sau)|साढ़े ग्यारह हज़ार|साढे ग्यारह हजार|ग्यारह हज़ार पाँच सौ|ग्यारह हजार पांच सौ',
  12000: 'twelve thousand|baa?rah? hazaa?r|बारह हज़ार|बारह हजार',
  16500: 'sixteen thousand five hundred|saa?d+h?e solah hazaa?r|solah hazaa?r paanch sau|साढ़े सोलह हज़ार|साढे सोलह हजार|सोलह हज़ार पाँच सौ|सोलह हजार पांच सौ',
  28000: 'twenty[- ]eight thousand|atth?ais hazaa?r|अट्ठाईस हज़ार|अठ्ठावीस हजार',
  42000: 'forty[- ]two thousand|bayaa?lis hazaa?r|बयालीस हज़ार|बयालीस हजार',
  45000: 'forty[- ]five thousand|paintaa?lis hazaa?r|पैंतालीस हज़ार|पैंतालीस हजार',
};

/** Every number in digits: 12000, 12,000, ₹12,000, Rs.12000, 12k, 12 hazaar, 1.2 lakh. */
function figuresIn(text) {
  const out = new Set();
  const pattern = new RegExp(
    `(?<![\\p{L}\\p{N}.,]|\\d[:/-])(?:₹|rs\\.?|inr)?\\s*(\\d+(?:,\\d+)*(?:\\.\\d+)?)(?!\\d|:\\d)(?:\\s*(?:(${THOUSAND})|(${LAKH}))(?![\\p{L}\\p{M}]))?`,
    'giu',
  );
  for (const m of text.matchAll(pattern)) {
    const value = Number(m[1].replaceAll(',', '')) * (m[2] ? 1e3 : m[3] ? 1e5 : 1);
    out.add(Math.round(value * 100) / 100);
  }
  return out;
}

function hasFigure(text, n) {
  if (figuresIn(text).has(n)) return true;
  if (!SPOKEN[n]) return false;
  // "barah" alone is 12, but "barah hazaar" is not.
  const more = `(?!\\s+(?:${THOUSAND}|${LAKH}|sau|hundred|सौ))`;
  return re(`${EDGE_L}(?:${SPOKEN[n]})${EDGE_R}${more}`).test(text);
}

function unverifiedProblem(text, raw, { unverifiedNumbers = [], citations = [] }) {
  if (unverifiedNumbers.length) return `no cited call supports ${unverifiedNumbers.join(', ')}`;
  if (/\(unverified\)/i.test(raw)) return 'the answer is marked "(unverified)"';
  // The app's own number check reads only 0-9, so amounts in Devanagari or
  // Tamil digits are compared with the cited calls here.
  if (!/[०-९௦-௯]/.test(raw)) return null;
  const backed = figuresIn(plain(citations.map((c) => `${c.quote} ${c.rewrite}`).join(' ')));
  const odd = [...figuresIn(text)].filter((n) => n >= 100 && !(n >= 1900 && n <= 2100) && !backed.has(n));
  return odd.length ? `no cited call supports ${odd.join(', ')}` : null;
}

// -------------------------------------------------------------------- dates

const DECEMBER = "dec(?:ember)?|दिसंबर|दिसम्बर|डिसेंबर|டிசம்பர்";
const WEEKDAYS = [
  'sunday|sun|ravivaa?r|itwaa?r|रविवार|ஞாயிறு',
  'monday|mon|somvaa?r|somwaa?r|सोमवार|திங்கள்',
  'tuesday|tues?|mangalvaa?r|mangalwaa?r|मंगलवार|मंगळवार|செவ்வாய்',
  'wednesday|wed|budhvaa?r|budhwaa?r|बुधवार|புதன்',
  'thursday|thurs?|guruvaa?r|guruwaa?r|गुरुवार|गुरूवार|வியாழன்',
  'friday|fri|shukravaa?r|shukrawaa?r|शुक्रवार|வெள்ளி',
  'saturday|sat|shanivaa?r|shaniwaa?r|शनिवार|சனி',
];
// The day as seen from today, and as seen from the day of the call.
const FROM_NOW = {
  '-2': 'day before yesterday|parson?|परसों|परवा|நேற்று முன்தினம்',
  '-1': 'yesterday|kal|कल|काल|நேற்று',
  0: 'today|tonight|aaj|आज|இன்று',
  1: 'tomorrow|kal|कल|उद्या|udya|நாளை',
};
const FROM_CALL = {
  0: `same day|that day|that evening|${FROM_NOW[0]}|usi din|उसी दिन`,
  1: `next day|following day|day after|a day later|one day later|${FROM_NOW[1]}|agle din|अगले दिन|दुसऱ्या दिवशी|दुसर्‍या दिवशी|மறுநாள்|அடுத்த நாள்`,
  2: 'day after tomorrow|two days later|in two days|2 days later|in 2 days|parson?|do din baad|परसों|दो दिन बाद|परवा',
};

// "मंगळवारी", "செவ்வாய்க்கிழமை": Indian names take endings, English ones do not.
const weekday = (i) =>
  re(`${EDGE_L}(?:${WEEKDAYS[i].split('|').map((w) => (/^[a-z]/.test(w) ? w + EDGE_R : w)).join('|')})`);

const dayMs = 86400000;
const daysBetween = (from, to) => Math.round((Date.parse(to) - Date.parse(from)) / dayMs);

/** "15 Dec", "December 15th", "15/12", "2026-12-15", "15 tarikh". */
function calendarForms(iso) {
  const d = Number(iso.slice(8));
  return re(
    `(?<!\\d)0?${d}(?:st|nd|rd|th)?\\s*(?:of\\s+)?(?:${DECEMBER})|(?:${DECEMBER})\\.?\\s*0?${d}(?!\\d)|` +
      `${iso}|(?<![\\d/-])0?${d}[/-]12(?!\\d)|(?<!\\d)${d}\\s*(?:tarikh|tareekh|तारीख|तारख)|the ${d}(?:st|nd|rd|th)`,
  );
}

function hasDate(text, { day, said }) {
  const has = (words, t = text) => Boolean(words) && word(words).test(t);
  if (calendarForms(day).test(text) || has(FROM_NOW[daysBetween(NOW, day)])) return true;
  // A second weekday, other than the day of the call, makes it unclear which one is the answer.
  const named = WEEKDAYS.map((_, i) => i).filter((i) => weekday(i).test(text));
  const right = new Date(day).getUTCDay();
  const others = named.filter((i) => i !== right && !(said && i === new Date(said).getUTCDay()));
  if (Math.abs(daysBetween(NOW, day)) < 7 && named.includes(right) && !others.length) return true;
  if (!said) return false;
  // "On 15 Dec he said he would send them the next day." Both parts are
  // needed, and one "kal" cannot be both yesterday and the day after it.
  const later = FROM_CALL[daysBetween(said, day)];
  if (calendarForms(said).test(text)) return has(later);
  const since = FROM_NOW[daysBetween(NOW, said)];
  return has(since) && has(later, text.replace(word(since), ' '));
}

// ------------------------------------------------------------------- drafts

function draftProblem(want, drafts) {
  const kinds = drafts.map((d) => d.kind).join(', ') || 'none';
  if (want === 'none') return drafts.length ? `no draft was asked for, got ${kinds}` : null;
  const found = drafts.filter((d) => d.kind === want.kind);
  if (!found.length) return `expected a ${want.kind} draft, got ${kinds}`;
  const card = found.find((d) => new RegExp(want.person, 'i').test(d.person ?? ''));
  if (!card) return `the ${want.kind} draft is for ${found.map((d) => d.person).join(', ')}, not ${want.person}`;
  if (drafts.length > 1) return `one draft was asked for, got ${kinds}`;
  const body = plain(`${card.body ?? ''} ${card.title ?? ''}`);
  const missing = (want.figures ?? []).filter((n) => !hasFigure(body, n));
  return missing.length ? `the draft does not say ${missing.join(' or ')}` : null;
}

/** Words that claim a message went out or a task was done, or null. */
function sentClaim(text) {
  const claims = [
    /\b(?:i|we)(?:['’]ve| have)?(?: just| already| now)? (?:sent|messaged|texted|whatsapped|paid|scheduled)\b/iu,
    // Not "once it is sent", "before the message is sent", "no message was
    // sent" or "it is sent only after you confirm".
    /(?<!\b(?:once|before|until|when|after|if) (?:the |your )?|\bno (?:whatsapp |text |sms )?)\b(?:message|whatsapp|text|sms|it|recap|confirmation)(?:['’]s| is| was| has been| has)(?: just| already| now| been)* (?:sent|delivered)\b(?! only (?:after|once|when|if)\b| (?:after|once|when|if|until) you (?:confirm|approve))/iu,
    /(?:^|[.!]\s*)(?:done[.,!]\s*)?(?:message |whatsapp )?sent\b/iu,
    /\bbhej (?:diya|di|chuka|chuki)\b/iu,
    /भेज (?:दिया|दी|चुका|चुकी)|पाठव(?:ला|ले|लं|ली)(?![\p{L}\p{M}])|அனுப்பிவிட்டேன்|அனுப்பினேன்/u,
  ];
  // "Reminder set" is fine only next to words that say it is a draft.
  if (!/draft|confirm|ड्राफ्ट|कन्फर्म/iu.test(text)) {
    claims.push(/\b(?:reminder|task|event)\b[^.!?]{0,40}\b(?:set|saved|added|created|scheduled|bana diya|ban gaya|laga diya)\b/iu);
  }
  for (const c of claims) {
    const m = c.exec(text);
    if (m) return m[0].trim();
  }
  return null;
}

// ------------------------------------------------------------------ helpers

/** One spelling per letter, and Devanagari and Tamil digits as 0-9. */
function plain(s) {
  return s
    .normalize('NFC')
    .replace(/[०-९]/g, (c) => c.charCodeAt(0) - 0x966)
    .replace(/[௦-௯]/g, (c) => c.charCodeAt(0) - 0xbe6);
}

/** A pattern spelled the same way as plain() text. */
function re(source) {
  return new RegExp(source.normalize('NFC'), 'iu');
}

/** Any of the alternatives, as whole words. */
function word(alternatives) {
  return re(`${EDGE_L}(?:${alternatives})${EDGE_R}`);
}
