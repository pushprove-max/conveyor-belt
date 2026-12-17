// SPDX-License-Identifier: Apache-2.0
// The models of the Self-heals tab's two runs (#3087): the Rules tab's Models & AI group draws a Self-heals part of
// five rows with the seat menus of parts/board-seats.js (rulesHealsModels, parts/rules-moves.js), each showing the
// model the control record's heals sets, and a change of a row sends `control heals <key> ...`. The Self-heals tab
// names the chosen fixer on Fix comments and has no estimate for a model off its default (parts/heals-check.js,
// parts/heals-fix.js).
// Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, settle, act, rulesP, cases, TA } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The snapshot's selfheals.stepModels: the model of each step that the control record leaves at its default.
const DEFAULTS = { 'check.first': 'claude-haiku-5-5', 'check.second': 'claude-sonnet-5-5', 'fix.fixer': 'claude-haiku-5-5', 'fix.judge': 'claude-haiku-5-5', 'fix.second': 'claude-opus-5-5' };
// The control record's heals: a Codex first reader at high effort and a fixer of the builder's models.
const HEALS = { check: { first: { model: 'gpt-6-astra', effort: 'high' } }, fix: { fixer: { model: 'claude-fable-5-2', effort: null } } };

// Bug it catches: the Models page has no Self-heals rows, draws them in another order or name, shows a row set in the
// control record as its default, or a change of a row sends nothing or another command than `control heals <its key>`.
test('Rules, Models & AI: the Self-heals part draws the five steps with the chosen models, and a change sends control heals', async () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = HEALS;
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  const row = () => rulesP(w).querySelector('.rules-row[data-rule="heals-models"]');
  assert.ok(row(), 'the Models & AI group has no Self-heals row');
  const seats = [...row().querySelectorAll('.board-seat-row')];
  assert.deepEqual(seats.map((r) => [r.dataset.seat, r.querySelector('.board-label').textContent]), [['check.first', 'Check: first reader'],
    ['check.second', 'Check: second reader'], ['fix.fixer', 'Fix: fixer'], ['fix.judge', 'Fix: judge'], ['fix.second', 'Fix: larger model']]);
  const menu = (k, what) => act(row(), `heals-${what}-${k}`);
  assert.deepEqual(['check.first', 'check.second', 'fix.fixer', 'fix.judge', 'fix.second'].map((k) => menu(k, 'model').value),
    ['gpt-6-astra', '', 'claude-fable-5-2', '', '']);
  assert.equal(menu('check.first', 'effort').value, 'high');
  assert.match(menu('check.second', 'model').options[0].textContent, /^Default: .*sonnet/i);
  // A step that only reads takes the reviewer's models; one that changes files the builder's.
  assert.deepEqual([...menu('fix.judge', 'model').options].slice(1).map((o) => o.value), ['gpt-6.1-sol', 'gpt-6-astra']);
  assert.deepEqual([...menu('fix.second', 'model').options].slice(1).map((o) => o.value), ['claude-fable-5-2', 'claude-opus-5-5']);
  w.posts.splice(0);
  TA.pick(menu('fix.judge', 'model'), 'gpt-6.1-sol');
  await settle(); await settle();
  TA.pick(menu('check.first', 'model'), '');
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => p.body), [{ action: 'heals', args: ['fix.judge', 'gpt-6.1-sol'], repo: 'sample' },
    { action: 'heals', args: ['check.first', 'default'], repo: 'sample' }]);
});

// Bug it catches (#3098): the Rules parts keep the setup overlay's ctx (parts/app-feed.js drawOverlays) until the next
// snapshot, and that ctx had no modelName, so a Board opened on the Belt tab threw "modelName is not a function" in the
// Self-heals row when the reader went to Rules: the whole Rules panel showed "The Board could not draw Rules". The
// snapshot sets no Self-heals model (no healsModels, no heals in the control record).
test('Rules opened from the Belt tab, with no Self-heals model set, draws its rules and the Self-heals row', () => {
  const d = full();
  delete d.panels.rules.data.healsModels;
  delete d.panels.rules.data.control.heals;
  const w = v2();
  deliver(w, d);
  shown(w, 'rules');
  assert.equal(rulesP(w).querySelector('.state-error'), null, `Rules draws no error block: ${rulesP(w).textContent.slice(0, 200)}`);
  const row = rulesP(w).querySelector('.rules-row[data-rule="heals-models"]');
  assert.ok(row, 'the Models & AI group has its Self-heals row');
  assert.equal(row.querySelectorAll('.board-seat-row').length, 5, 'the row draws the menus of the five steps');
  assert.ok(rulesP(w).querySelectorAll('.rules-tog').length > 0, 'Rules draws its rules\' toggles');
});

// Bug it catches: Fix comments still says Haiku with another fixer chosen, or a check or a fix run with a step off its
// default asks at the price of the default models (ESTIMATE, HEALSFIXEST) before any run with that model is done.
test('Self-heals: Fix comments names the chosen fixer, and both runs say no estimate for this model before a done run', async () => {
  const d = full(), at = new Date(T0 - 86400000).toISOString();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], check: null, fix: null,
    fixable: { ids: ['h1'], estimate: 0.1 }, stepModels: DEFAULTS, settings: HEALS, docs: { areas: [], entries: [] }, dropped: [],
    entries: [{ repo: 'sample', id: 'h1', area: 'area:board', effect: 'cleanup', why: 'w', time: at, finding: '[P3] src/a.js:4 the comment says x' }]}];
  const w = v2({ query: '?tab=selfheals&view=tools' });
  deliver(w, d);
  const fix = () => w.document.querySelector('.sh-fixrun-btn'), chk = () => w.document.querySelector('.sh-check-btn');
  assert.equal(fix().textContent, 'Fix comments with Fable');
  chk().click();
  await settle();
  assert.equal(chk().textContent, 'Click again to check 1 entry (no estimate for this model)');
  fix().click();
  await settle();
  assert.equal(fix().textContent, 'Click again to fix 1 comment entry (no estimate for this model)');
});
