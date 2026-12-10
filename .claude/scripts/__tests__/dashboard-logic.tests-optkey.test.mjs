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
