// SPDX-License-Identifier: Apache-2.0
// The words of a card that asks the owner (parts/needs-ask.js) that use no page, run as plain data: what its row says
// once an answer is taken (sentNote), and what a reply to a decision's answer means (answerResult, parts/needs-decisions.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
const win = { DASH_APP: { part: (name, make) => { parts[name] = make(); } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-ask.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-decisions.js', import.meta.url), 'utf8'), { window: win });
const { sentNote, choices } = parts['needs-ask'];
const { answerResult } = parts['needs-decisions'];

// Bug it catches: each 2xx read as a plain success, which dropped the reason a Claude picker stayed open; or the
// opposite, a plain success (or one a connector names) read as a warning.
test('A recorded answer is a warning only when its reply says a picker stayed open', () => {
  const result = (said) => ({ ...answerResult({ ok: true, status: 200, said, taken: true }) });
  const warning = "recorded, ruling R7 logged; a session's picker could not be answered: build1 did not answer";
  assert.deepEqual(result(warning), { ok: false, taken: true, msg: warning });
  for (const said of ['recorded, ruling R7 logged', 'recorded, ruling R7 logged (Answered by sam via Chat)']) {
    assert.equal(result(said).ok, true, said);
  }
});

test('A kept conflict can retry without raising the old review limit', () => {
  const source = readFileSync(new URL('../../dashboard/panels/needs.js', import.meta.url), 'utf8');
  const stepOf = vm.runInNewContext(source + '\nstepOf', { window: { DASH_APP: { needActions: {}, panel() {} } } });
  const conflict = 'rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt';
  const limit = 'the change needs another review after 3 reviews. Raise reviewsmax with conveyor.sh control rules reviewsmax=<n> and retry';
  assert.match(stepOf({ reason: `${conflict}: ${limit}` }), /^Retry: a new session brings the kept change onto main/);
  assert.match(stepOf({ reason: `${conflict}\n${limit}` }), /^Retry: a new session brings the kept change onto main/);
});

test('A covered card alone must not leave the Needs you tile or Overview at zero', () => {
  let tile, panel;
  const window = { DASH_APP: {
    head: ({ tiles }) => { tile = tiles.find((t) => t.key === 'needs'); },
    panel: (mod) => { panel = mod; },
  } };
  for (const file of ['parts/needs-actions', 'head', 'panels/needs']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/${file}.js`, import.meta.url), 'utf8'), { window });
  }
  const needs = { cards: { waiting: [], blocked: [] }, entries: { heldCards: [], covered: [{ card: 'cQ', repo: 'a' }] } };
  const result = tile.read((key) => (key === 'needs' ? needs : { repos: ['a', 'b'] }));
  assert.equal(result.value, 1);
  assert.equal(result.sub, '· a 1 · b 0');
  assert.equal(panel.attention(needs), 1);
});

test('A precedent that moves the second answer first must not renumber the answers', () => {
  const ask = { card: 'c3-16', options: ['One', 'Two'], triage: {
    recommended: { action: 'answer', args: ['c3-16'] }, ruling: { answer: 'Two' },
  } };
  const actions = choices(ask, 'asks');
  assert.equal(actions[0].label, 'Option 2: Two');
  assert.equal(actions[0].args[1], 2);
  assert.equal(actions[1].args[1], 1);
  assert.equal(actions[2].action, 'shut');
});

// Bug it catches: an answer the host took was said to make the card go on, though askowner() blocks the card when the
// session that asked has spent its dollar limit (t_decisionusd): the note promised a build that did not resume.
test('sentNote: names the option and that a spent dollar limit blocks the card', () => {
  const s = sentNote(1);
  assert.match(s, /^Sent option 2\./);
  assert.match(s, /dollar limit is spent: then it blocks/, s);
  assert.doesNotMatch(s, /leaves Needs you/, 'a blocked card stays in Needs you');
});
