// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (file, win) => { const ctx = { window: win }; vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8'), ctx); return ctx.window; };
const RV = load('plan-review.js', { CT_SHELL: {} }).PLAN_REVIEW;
// Bug it catches: a quote of decision/d1 linked through the name as saved now, gated on the planRev: a refresh that read
// the old planRev and the new d1 (D-02) showed Open D-02 on D-01's review, and a mockup saved since (a new planRev)
// dropped Open D-01. The round's own decisionIds (plan list's, from its packet) decide it.
test('plan review: a quote of a saved name links the decision the round reviewed under it', () => {
  const r = RV.roundOf({ round: { round: 1, state: 'done', key: { planRev: 3 }, seats: [], findings: [], decisionIds: { d1: 'D-01', d2: 7 } } }).round;
  const f = { title: 'The store is unsafe', detail: '', quotes: [{ artifact: 'decision/d1', anchor: 'Files', match: '' }] };
  const now = new Map([['d1', 'D-02']]);  // d1 as saved now
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-01', 'D-02'], RV.liveNames(now, r, 4)).decisions)), ['D-01'], 'D-01, at a newer planRev too');
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-01', 'D-02'], RV.liveNames(now, r, 3)).decisions)), ['D-01'], 'not D-02, at the same planRev');
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-02'], RV.liveNames(now, r, 3)).decisions)), [], 'no link once the plan has no D-01');
});

// Bug it catches (review E4 of #3600): the render key read only data-theme, missing OS prefers-color-scheme under the
// default "system" theme (no data-theme attribute), so preview iframes kept the old color-scheme after an OS switch.
test('PLAN_DEC.previewTheme: resolves explicit data-theme and system prefers-color-scheme identically for preview and renderKey', () => {
  const { previewTheme } = load('plan-decisions.js', { CT_SHELL: {}, PLAN_REVIEW: RV }).PLAN_DEC;
  const mm = (dark) => (q) => ({ matches: dark && q === '(prefers-color-scheme: dark)' });
  assert.equal(previewTheme({ dataset: {} }, mm(false)), 'light', 'system theme follows light OS');
  assert.equal(previewTheme({ dataset: {} }, mm(true)), 'dark', 'system theme follows dark OS');
  assert.equal(previewTheme({ dataset: { theme: 'light' } }, mm(true)), 'light', 'explicit light overrides dark OS');
  assert.equal(previewTheme({ dataset: { theme: 'dark' } }, mm(false)), 'dark', 'explicit dark overrides light OS');
  assert.equal(previewTheme({ dataset: {} }, null), 'light', 'missing matchMedia defaults to light');
});
