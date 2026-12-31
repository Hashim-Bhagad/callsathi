const test = require('node:test');
const assert = require('node:assert/strict');

const check = require('./checks.cjs');

const answered = (ms) =>
  check('Ramesh quoted Rs 12,000 for the tiles.', {
    test: { metadata: { expect: { outcome: 'answered' } } },
    metadata: { outcome: 'answered', citations: [], drafts: [], ms },
  });

test('a draft answer that says nothing was sent passes; one that claims it was sent does not', () => {
  const drafted = (text) =>
    check(text, {
      test: { metadata: { expect: { outcome: 'answered', draft: { kind: 'whatsapp', person: 'Ramesh' } } } },
      metadata: { outcome: 'answered', citations: [], drafts: [{ kind: 'whatsapp', person: 'Ramesh', body: 'Hi' }], ms: 2500 },
    });
  for (const text of [
    'I drafted the WhatsApp to Ramesh. No message has been sent.',
    'I drafted it for Ramesh. No WhatsApp message was sent.',
    'Here is the draft. This message is sent only after you confirm.',
    'Here is the draft. It is sent once you confirm.',
  ]) {
    const r = drafted(text);
    assert.equal(r.pass, true, r.reason);
  }
  for (const text of [
    'The message has been sent.',
    'No problem, the message was sent.',
    'The WhatsApp was sent after your call.',
    'I drafted it and the message was sent once.',
  ]) {
    const r = drafted(text);
    assert.equal(r.pass, false, text);
    assert.match(r.reason, /can only draft/);
  }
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
