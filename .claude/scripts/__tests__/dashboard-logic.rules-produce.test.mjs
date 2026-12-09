// SPDX-License-Identifier: Apache-2.0
// The order of Queue forecast's "Builds next, in this order" (parts/rules-produce.js nextPlan), run as plain data:
// the issues and the ready cards with no GitHub issue, where pick takes them.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
// One global, as the page has: app-followups.js sets DASH_FOLLOWUPS (the pick place of a card) on it, and
// rules-produce.js gives its part to DASH_APP.part, which these rules do not use.
const ctx = vm.createContext({ DASH_APP: { part: () => {} } });
ctx.window = ctx;
vm.runInContext(read('parts/app-followups.js'), ctx);
vm.runInContext(read('parts/rules-produce.js'), ctx);
const { nextPlan } = ctx.DASH_PRODUCE_RULES;
// The plan as text, in an array of this realm (the vm's arrays are not deepEqual to this one's).
const said = (plan) => Array.from(plan, (p) => (p.cards ? p.cards.map((x) => x.card).join(',') : `#${p.issue.issue}`));

// Bug it catches: with the pins [C, 7, 5], #7 waiting on #5 and C and #5 ready, Builds next drew #7, C, #5: card C went
// in only when the list reached the ready pinned issue #5, though pick takes C first.
test('nextPlan: a card pinned before a waiting pinned issue comes before that issue', () => {
  const i7 = { issue: 7, waitsFor: [5] }, i5 = { issue: 5 }, c = { card: 'C' };
  assert.deepEqual(said(nextPlan([i7, i5], [i5], [c], ['C', 7, 5])), ['C', '#7', '#5']);
});
