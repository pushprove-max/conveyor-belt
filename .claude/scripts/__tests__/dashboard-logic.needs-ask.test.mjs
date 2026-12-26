// SPDX-License-Identifier: Apache-2.0
// The words of a card that asks the owner (parts/needs-ask.js) that use no page, run as plain data: what its row says
// once an answer is taken (sentNote).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
const win = { DASH_APP: { part: (name, make) => { parts[name] = make(); } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-ask.js', import.meta.url), 'utf8'), { window: win });
const { sentNote, choices } = parts['needs-ask'];

test('A landing conflict at the review limit must tell the owner to raise reviewsmax before Retry', () => {
  const source = readFileSync(new URL('../../dashboard/panels/needs.js', import.meta.url), 'utf8');
  const stepOf = vm.runInNewContext(source + '\nstepOf', { window: { DASH_APP: { needActions: {}, panel() {} } } });
  const conflict = 'rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt';
  const limit = 'the change needs another review after 3 reviews. Raise reviewsmax with conveyor.sh control rules reviewsmax=<n> and retry';
  assert.match(stepOf({ reason: `${conflict}: ${limit}` }), /raise .*reviewsmax.*Then press Retry/i);
  assert.match(stepOf({ reason: `${conflict}\n${limit}` }), /^Retry: a new session brings the kept change onto main/);
});

test('A covered card alone must not leave the Needs you tile or Overview at zero', () => {
  let tile, panel;
  const window = { DASH_APP: {
    needActions: {},
    head: ({ tiles }) => { tile = tiles.find((t) => t.key === 'needs'); },
    panel: (mod) => { panel = mod; },
  } };
  for (const file of ['head', 'panels/needs']) {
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
