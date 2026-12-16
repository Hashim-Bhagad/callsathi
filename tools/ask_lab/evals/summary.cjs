// Prints a short pass table from a promptfoo results file.
const fs = require('node:fs');

const file = process.argv[2];
const rows = JSON.parse(fs.readFileSync(file, 'utf8')).results.results.map((r) => {
  const meta = r.testCase?.metadata ?? {};
  const parts = r.gradingResult?.componentResults ?? [];
  // One line per metric: the first entry already joins its single checks.
  const failed = ['checks', 'judge'].flatMap((m) => parts.find((p) => !p.pass && p.assertion?.metric === m) ?? []);
  return {
    id: r.testCase?.description ?? '?',
    lang: meta.lang ?? '?',
    category: meta.category ?? '?',
    pass: r.success,
    ms: r.response?.metadata?.ms,
    build: r.response?.metadata?.build,
    // Only the after-call summary has these.
    promises: r.namedScores ?? {},
    // No graded part means the agent or the judge could not be reached.
    why: failed.length
      ? failed.map((p) => `[${p.assertion.metric}] ${p.reason}`)
      : [`[error] ${r.error ?? r.gradingResult?.reason ?? 'unknown'}`],
  };
});

function table(key) {
  const groups = Map.groupBy(rows, (r) => r[key]);
  console.log(`\n${key.padEnd(16)} passed`);
  for (const [name, list] of [...groups].sort(([a], [b]) => a.localeCompare(b))) {
    console.log(`${name.padEnd(16)} ${list.filter((r) => r.pass).length}/${list.length}`);
  }
}

table('category');
table('lang');

const bad = rows.filter((r) => !r.pass);
if (bad.length) console.log('\nFailed');
for (const r of bad) {
  console.log(`- ${r.id}`);
  for (const w of r.why) console.log(`    ${w.split('\n')[0].slice(0, 300)}`);
}

const times = rows.map((r) => r.ms).filter(Number.isFinite).sort((a, b) => a - b);
console.log(`\nTotal ${rows.length - bad.length}/${rows.length}`);
if (times.length) console.log(`Answer time: median ${times[Math.floor((times.length - 1) / 2)]} ms, slowest ${times.at(-1)} ms`);
const sum = (key) => rows.reduce((n, r) => n + (r.promises[key] ?? 0), 0);
if (rows.some((r) => 'promise_tp' in r.promises)) {
  const [right, extra, missed] = ['promise_tp', 'promise_fp', 'promise_fn'].map(sum);
  console.log(`Promises: ${right} of ${right + missed} right, ${extra} wrong or extra, ${sum('possible_promises')} possible ones`);
}
console.log(`Code scored: ${[...new Set(rows.map((r) => r.build ?? 'not recorded'))].join(', ')}`);
console.log(`Full results: ${file} (or npm run view)`);
