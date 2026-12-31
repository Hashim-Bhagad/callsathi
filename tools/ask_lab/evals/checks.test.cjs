const test = require('node:test');
const assert = require('node:assert/strict');

const check = require('./checks.cjs');

const answered = (ms) =>
  check('Ramesh quoted Rs 12,000 for the tiles.', {
    test: { metadata: { expect: { outcome: 'answered' } } },
    metadata: { outcome: 'answered', citations: [], drafts: [], ms },
  });

test('the time check allows what the agent allows: under 15 s', () => {
  const quick = answered(2500);
  assert.equal(quick.pass, true, quick.reason);

  const threeRounds = answered(9000);
  assert.equal(threeRounds.pass, true, threeRounds.reason);

  const atLimit = answered(15000);
  assert.equal(atLimit.pass, false);
  assert.match(atLimit.reason, /time: 15000 ms, the limit is 15000/);

  const untimed = answered(undefined);
  assert.equal(untimed.pass, false);
  assert.match(untimed.reason, /time: no "ms" in the reply/);
});
