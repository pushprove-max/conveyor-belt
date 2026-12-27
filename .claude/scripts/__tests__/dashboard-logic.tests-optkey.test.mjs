// SPDX-License-Identifier: Apache-2.0
// The Tests page's optKey (parts/tests-runs.js, window.DASH_TESTS_RULES): the row key of an Optimize filing in the
// Timeline (parts/tests-rows.js) and Recent actions (parts/tests-actions.js), called with plain data. Its own file:
// dashboard-logic.ct2-tests.test.mjs, which holds the other rules of tests-runs.js, is locked to this card's change.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const ctx = { window: {} };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-runs.js', import.meta.url), 'utf8'), ctx);

test('a CPU hotspot outside the five longest cases stays visible without counting any case twice', () => {
  const cases = [9, 8, 7, 6, 5, 4].map((sec) => ({ sec, cpu: sec === 4 ? 4 : 1 }));
  const facts = ctx.window.DASH_TESTS_RULES.planFacts({ profile: { cases } });
  assert.equal(facts.hot.length, 6);
  assert.equal(facts.hot.at(-1), cases[5]);
  assert.equal(facts.elapsed, 39);
});

test('the sum of case times hides the floating-point tail of 0.1 + 0.2', () => {
  const { planFacts } = ctx.window.DASH_TESTS_RULES;
  assert.equal(planFacts({ profile: { cases: [{ sec: 0.1 }, { sec: 0.2 }] } }).elapsed, 0.3);
});

test('a file-only KEEP plan has no summed time and cannot build, even with a proposal', () => {
  const { planFacts } = ctx.window.DASH_TESTS_RULES;
  const plan = { profile: { cases: [] }, verdict: 'KEEP', slowOnPurpose: 'Required wait', rootCause: 'x:1',
    challengerNotes: { disposition: 'KEEP' } };
  assert.equal(planFacts(plan).elapsed, null);
  assert.equal(planFacts(plan).reason, 'Required wait');
  assert.equal(planFacts(plan).build, false);
  assert.equal(planFacts({ ...plan, verdict: 'OPTIMIZE', built: 'now', challengerNotes: { disposition: 'APPROVE' } }).build, false);
});

// Bug it catches: two Optimize cards of no GitHub issue filed in one second shared a row key in Recent actions (keyed
// by the filing time, exact to the second only), so the newer took the older's row.
test('optKey: an issue first, then a card of no issue by its own id, the time only with neither', () => {
  const K = ctx.window.DASH_TESTS_RULES.optKey, at = '2026-11-20T10:00:00Z';
  assert.notEqual(K({ issue: null, id: 'c1', time: at }), K({ issue: null, id: 'c2', time: at }));
  assert.equal(K({ issue: 12, id: 'c1', time: at }), 12);
  assert.equal(K({ issue: null, time: at }), at);
});

// Bug it catches: a snapshot from an older engine (kept while a project's stream is down) has no id, but a picked
// card's entry has its card; two such cards filed in one second shared the time as their key, so one took the other's row.
test('optKey: with no id, a picked card of no issue is keyed by its card, not the filing time', () => {
  const K = ctx.window.DASH_TESTS_RULES.optKey, at = '2026-11-20T10:00:00Z';
  assert.notEqual(K({ issue: null, card: 'c1', time: at }), K({ issue: null, card: 'c2', time: at }));
});
