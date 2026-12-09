// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's two sub-tabs (parts/heals-docs.js, drawn with the tab bar of parts/health-tuning.js): Self-heals
// list (N) and Docs (N) under the title block; Docs shows the Docs areas and none of the list's controls, and the
// address keeps the sub-tab as ?list=docs (issue 3052, part 3).
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, settle, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const AT = new Date(T0 - 86400000).toISOString();
const ENTRY = (id, area) => ({ repo: 'sample', id, area, effect: 'self-heals', heal: 'wait', why: 'w', time: AT, finding: `[P2] src/${id}.js:4 the ${id} row lags` });
// The page with three entries on the list and two docs entries in two areas; query: the address it opens at.
function show(query = '?tab=selfheals') {
  const w = v2({ query }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
    entries: [ENTRY('a1', 'area:board'), ENTRY('a2', 'area:board'), ENTRY('a3', 'area:engine')],
    docs: { areas: [], entries: [ENTRY('d1', 'area:docs'), ENTRY('d2', 'area:guide')] } }];
  deliver(w, d);
  return w;
}
const $ = (w, sel) => w.document.querySelector(sel);
const tabs = (w) => Array.from(w.document.querySelectorAll('.sh-head + [role="tablist"] > [role="tab"]'), (b) => [b.textContent, b.getAttribute('aria-selected')]);
// Shown: in the page and in no hidden part of it (the sub-tab not picked is hidden).
const shown = (n) => Boolean(n) && !n.closest('[hidden]');
// What the Self-heals list sub-tab holds: none of it may show on Docs.
const LIST = ['.sh-search', '.sh-sort', '.sh-chips', '.sh-tiles', '.sh-entries .sh-row', '.sh-detail', '.sh-areas'];
const listShown = (w) => LIST.filter((sel) => shown($(w, sel)));

// Bug it catches: no tab list under the title block, a tab without its count, or a page that opens on Docs (or on
// both) with no list parameter.
test('Sub-tabs: Self-heals list (3) and Docs (2) under the title block, the list picked with no list parameter', () => {
  const w = show();
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'true'], ['Docs (2)', 'false']]);
  assert.deepEqual(listShown(w), LIST, 'the list sub-tab shows the search field, Sort, chips, tiles, rows and detail panel');
  assert.equal(shown($(w, '.sh-docs-area')), false, 'the Docs areas are not shown on the list sub-tab');
});

// Bug it catches: Docs that still shows the list's search field, chips, tiles or rows, draws no Docs area, or is not
// kept in the address (a reload would open the list again).
test('Sub-tabs: a click on Docs shows the Docs areas alone and writes list=docs to the address', async () => {
  const w = show();
  $(w, '[role="tab"][data-tab="docs"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('list'), 'docs');
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'false'], ['Docs (2)', 'true']]);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-docs-area'), (a) => [a.dataset.area, shown(a)]), [['area:docs', true], ['area:guide', true]]);
  assert.equal(Array.from(w.document.querySelectorAll('.sh-doc')).filter(shown).length, 2, 'both Docs rows are shown');
  assert.deepEqual(listShown(w), [], 'Docs shows none of the list controls');
  $(w, '[role="tab"][data-tab="list"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('list'), null, 'the list sub-tab has no list parameter');
  assert.deepEqual(listShown(w), LIST);
});

// Bug it catches: a page opened (a reload, a link, Back) at an address with list=docs that opens on the list.
test('Sub-tabs: list=docs in the address opens the page on Docs', () => {
  const w = show('?tab=selfheals&list=docs');
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'false'], ['Docs (2)', 'true']]);
  assert.equal(shown($(w, '.sh-docs-area')), true);
  assert.deepEqual(listShown(w), []);
});

// Bug it catches: a Docs row that a check marked shows no check chip, or a fixed-unchanged one has no Last check and no
// Drop as fixed and Keep, so the owner cannot act on the Docs entries the check found fixed (issue 3158).
test('Docs rows: the check chip of each checked entry, and Last check with Drop as fixed and Keep on a fixed-unchanged one', async () => {
  const w = v2({ query: '?tab=selfheals&list=docs' }), d = full();
  const check = (verdict) => ({ run: 'r1', time: AT, sha: 'abcdef1234', verdict, why: 'The page now names the flag.', by: 'second', ...(verdict === 'fixed-unchanged' ? { file: 'docs/d1.md' } : {}) });
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [], entries: [],
    docs: { areas: [], entries: [{ ...ENTRY('d1', 'area:docs'), check: check('fixed-unchanged') }, { ...ENTRY('d2', 'area:docs'), check: check('open') }, ENTRY('d3', 'area:docs')] } }];
  deliver(w, d);
  const row = (id) => Array.from(w.document.querySelectorAll('.sh-doc')).find((li) => li.textContent.includes(`src/${id}.js`));
  const chip = (id) => (row(id).querySelector('.sh-row-meta > .chip') || {}).textContent || null;
  assert.equal(chip('d1'), 'Check: fixed, file unchanged');
  assert.match(chip('d2'), /^Check: open · /);
  assert.equal(chip('d3'), null, 'an entry with no check has no chip');
  assert.equal(row('d2').querySelector('.sh-last-check'), null, 'only a fixed-unchanged row shows its Last check');
  const last = row('d1').querySelector('.sh-last-check');
  assert.match(last.textContent, /Fixed, file unchanged/);
  assert.match(last.textContent, /The page now names the flag\./);
  w.posts.splice(0);
  last.querySelector('[data-act="heals-keep"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args, p.body.repo]), [['heals', ['keep', 'd1'], 'sample']]);
  const drop = row('d1').querySelector('[data-act="heals-fixed"]');
  drop.click(); drop.click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args, p.body.repo]), [['heals', ['fixed', 'd1'], 'sample']]);
});
