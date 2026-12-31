// SPDX-License-Identifier: Apache-2.0
// The Docs sub-tab's multi-select (parts/heals-docs.js; issue 3052, part 4): a check box on each Docs row and on each
// area head, and a selection bar (sh-bar) whose File docs sweep card opens the sheet with the checked entries only.
// Also its phone layout: the sub-tabs and the bar wrap, and each control is 44px high or more.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, settle, cases, cssAt } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const AT = new Date(T0 - 86400000).toISOString();
const ENTRY = (repo, id, area) => ({ repo, id, area, effect: 'docs', heal: 'wait', why: 'w', time: AT, finding: `[P3] docs/${id}.md:4 the ${id} page leaves out a flag` });
const LIST = (repo, docs) => ({ repo, repoUrl: `https://github.com/example/${repo}`, sorted: null, days: 30, areas: [], dropped: [], entries: [], docs: { areas: [], entries: docs } });
// The Docs sub-tab with two docs entries in area:docs and two in area:guide (and, with two, a second project's entry).
function show(two = false, width = 1440) {
  const w = v2({ query: '?tab=selfheals&list=docs', width }), d = full();
  d.panels.declined.data.heals = [LIST('sample', [ENTRY('sample', 'd1', 'area:docs'), ENTRY('sample', 'd2', 'area:docs'), ENTRY('sample', 'd3', 'area:guide'), ENTRY('sample', 'd4', 'area:guide')]),
    ...(two ? [LIST('other', [ENTRY('other', 'o1', 'area:docs')])] : [])];
  deliver(w, d);
  return w;
}
const $ = (w, sel) => w.document.querySelector(sel);
const rowBox = (w, key) => $(w, `.sh-doc[data-key="${key}"] .sh-pick > input.sh-check`);
const areaBox = (w, area) => $(w, `.sh-docs-area[data-area="${area}"] .sh-docs-head .sh-pick > input.sh-check`);
const bar = (w) => $(w, '.sh-docs > .sh-bar');
const checked = (w) => Array.from(w.document.querySelectorAll('.sh-doc'), (li) => [li.dataset.key, li.querySelector('.sh-check').checked]).filter(([, on]) => on).map(([k]) => k);
const click = async (el) => { el.click(); await settle(); };

// Bug it catches: a bar that opens the sheet with a whole area (or only the first area's checked rows), names an area
// other than the one with the most checked entries, or no bar at all with rows checked.
test('Docs multi-select: two rows of one area and one of a second open the sheet with those three and the first area', async () => {
  const w = show();
  assert.equal(bar(w).hidden, true, 'no bar with no row checked');
  for (const k of ['sample:d3', 'sample:d1', 'sample:d2']) await click(rowBox(w, k));
  assert.equal(bar(w).hidden, false);
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '3 selected');
  const file = bar(w).querySelector('button[data-act="heals-docs-pick"]');
  assert.equal(file.className, 'btn btn-primary');
  assert.equal(file.textContent, 'File docs sweep card');
  assert.equal(file.disabled, false);
  assert.equal(w.document.querySelectorAll('.sh-docs-sweep').length, 2, 'each area keeps its own whole-area button');
  await click(file);
  assert.equal(new URL(w.location.href).searchParams.get('sheet'), 'docs|sample|area:docs');
  assert.deepEqual([...w.history.state.sheetKeys].sort(), ['sample:d1', 'sample:d2', 'sample:d3']);
});

// Bug it catches: an area check box that checks one row (or rows of every area), or a Clear that leaves rows checked
// or the bar shown.
test('Docs multi-select: the area check box checks all rows of its area, and Clear clears them', async () => {
  const w = show();
  await click(areaBox(w, 'area:guide'));
  assert.deepEqual(checked(w).sort(), ['sample:d3', 'sample:d4']);
  assert.equal(areaBox(w, 'area:guide').checked, true);
  assert.equal(areaBox(w, 'area:docs').checked, false);
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '2 selected');
  await click(areaBox(w, 'area:guide'));
  assert.deepEqual(checked(w), [], 'a second click on the area check box clears its rows');
  await click(areaBox(w, 'area:docs'));
  await click(rowBox(w, 'sample:d3'));
  await click(bar(w).querySelector('button[data-act="clear"]'));
  assert.deepEqual(checked(w), []);
  assert.equal(areaBox(w, 'area:docs').checked, false);
  assert.equal(bar(w).hidden, true, 'Clear hides the bar');
});

// Bug it catches: a docs sweep card filed for two projects at once (the sheet files for one).
test('Docs multi-select: rows checked in two projects disable File docs sweep card', async () => {
  const w = show(true);
  await click(rowBox(w, 'sample:d1'));
  await click(rowBox(w, 'other:o1'));
  assert.equal(bar(w).querySelector('button[data-act="heals-docs-pick"]').disabled, true);
  assert.match(bar(w).querySelector('.sh-hint').textContent, /one project/);
});

// Bug it catches (#3668): opening a Docs sheet with > 400 entries disabled both File buttons and forced manual
// unchecking instead of auto-chunking into sequential <= 400 waves and offering one-click Keep first 400.
test('Docs multi-select: 412 entries auto-chunk into 2 sequential waves and offer one-click Keep first 400', async () => {
  const w = v2({ query: '?tab=selfheals&list=docs' }), d = full();
  d.panels.declined.data.heals = [LIST('sample', Array.from({ length: 412 }, (_, i) => ENTRY('sample', `d${i}`, 'area:docs')))];
  deliver(w, d);
  // Docs smart selection bar: Select all visible (50), First 400 (1 wave), All matching (412), Clear.
  assert.match($(w, '.sh-docs .sh-pick-bar .sh-pick').textContent, /Select all visible \(50\)/);
  await click($(w, '.sh-docs .sh-pick-bar [data-act="pick-400"]'));
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '400 selected', 'First 400 picks one wave');
  await click($(w, '.sh-docs .sh-pick-bar [data-act="pick-matching"]'));
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '412 selected', 'All matching picks every docs row');
  await click(bar(w).querySelector('button[data-act="heals-docs-pick"]'));

  const sheetBtn = (how) => $(w, `.sh-sheet [data-act="sheet-${how}"]`);
  assert.equal(sheetBtn('queue').disabled, false, 'Queue stays enabled with 412 kept');
  assert.equal(sheetBtn('held').disabled, false, 'File held stays enabled with 412 kept');
  assert.match($(w, '.sh-sheet-over').textContent, /files in 2 waves of up to 400/);
  assert.equal($(w, '.sh-sheet [data-act="sheet-keep-wave"]').textContent, 'Keep first 400');

  // Filing all 412 sends 2 sequential waves (400 + 12) and counts entries in the button, not waves.
  w.posts.splice(0);
  let wave1, wave2;
  w.replies = { control: new Promise((r) => { wave1 = r; }) };
  await click(sheetBtn('queue'));
  await click(sheetBtn('queue'));
  assert.equal(sheetBtn('queue').textContent, 'Filing 1 of 412');
  assert.equal($(w, '.sh-sheet .sh-note').textContent, '');
  w.replies.control = new Promise((r) => { wave2 = r; });
  wave1({ ok: true, status: 200, text: () => Promise.resolve('filed #201') });
  await settle(); await settle();
  assert.equal(sheetBtn('queue').textContent, 'Filing 401 of 412');
  assert.equal($(w, '.sh-sheet .sh-note').textContent, '');
  w.replies = {};
  wave2({ ok: true, status: 200, text: () => Promise.resolve('filed #202') });
  await settle(); await settle(); await settle();
  const sent = w.posts.filter((p) => p.url === 'control' && p.body.args[0] === 'docs' && !p.body.args.includes('--count'));
  assert.deepEqual(sent.map((p) => p.body.args.slice(7).length), [400, 12], '412 docs entries file in waves of 400 and 12');
  assert.match($(w, '#toast-stack .toast.ok')?.textContent || '', /412 entries filed.*filed #201; filed #202/);

  // Re-open with 412 and click one-click Keep first 400 -> trims to 400 (1 wave) and removes over-400 hint.
  await click($(w, '.sh-docs .sh-pick-bar [data-act="pick-matching"]'));
  await click(bar(w).querySelector('button[data-act="heals-docs-pick"]'));
  await click($(w, '.sh-sheet [data-act="sheet-keep-wave"]'));
  assert.equal($(w, '.sh-sheet-over'), null, 'Keep first 400 clears the over-400 hint');
  assert.match($(w, '.sh-sheet .sh-sheet-n').textContent, /Entries kept 400 of 412/);
});

// The rules of index.html's stylesheets at a width, whose selector names sel (a class, not one that only starts with it) and whose
// declarations hold decl. jsdom lays nothing out, so the rules are read.
const ruleAt = (width, sel, decl, element) => cssAt(width).split('}').some((b) => {
  const [s, body] = b.split('{');
  if (!body?.includes(decl) || !new RegExp(`${sel.replace('.', '\\.')}(?![\\w-])`).test(s)) return false;
  // A folder picker's desktop .btn rule does not size the Docs bar.
  return !element || element.matches(s);
});
// Bug it catches: at a phone's 390px, a tab list or a Docs bar that runs past the screen (no wrapping class), or a
// tab, button or check box under 44px high for a finger.
test('Docs multi-select at 390px: the sub-tabs and the bar wrap, and each control is 44px high or more', async () => {
  const w = show(false, 390);
  await click(rowBox(w, 'sample:d1'));
  assert.ok($(w, '#subribbon [role="tablist"]').classList.contains('sub-tabs'), 'the subribbon uses a .sub-tabs bar');
  assert.ok(bar(w).classList.contains('sh-bar'));
  assert.ok(ruleAt(390, '.sub-tabs', 'flex-wrap: wrap'), 'the subribbon tabs wrap');
  assert.ok(ruleAt(390, '.sh-bar', 'flex-wrap: wrap'), 'the bar wraps');
  assert.ok(ruleAt(390, '.sh-docs-head', 'flex-wrap: wrap'), 'an area head wraps');
  const tall = ['.sub-tab', '.btn', '.sh-pick'];
  const button = bar(w).querySelector('button');
  assert.deepEqual(tall.filter((sel) => !ruleAt(390, sel, 'min-height: 44px', sel === '.btn' ? button : null)), [], 'tabs, buttons and check boxes are 44px high');
  assert.ok(Array.from(bar(w).querySelectorAll('button')).every((b) => b.classList.contains('btn')), 'each bar button is a .btn');
  assert.ok(Array.from(w.document.querySelectorAll('.sh-docs .sh-check')).every((b) => b.parentElement.classList.contains('sh-pick')), 'each check box is in a .sh-pick');
  assert.equal(ruleAt(1440, '.btn', 'min-height: 44px', button), false, 'the 44px rule is the phone\'s only');
});

// Bug it catches (#3637): paginating Docs rows broke whole-area selection above the 50-row page cap, left newly
// revealed rows unchecked, or miscomputed the area check box indeterminate state after unchecking a revealed row.
test('Docs pagination: area check box selects all entries above the 50-row page cap and Show more reveals checked rows', async () => {
  const w = v2({ query: '?tab=selfheals&list=docs' }), d = full();
  d.panels.declined.data.heals = [LIST('sample', Array.from({ length: 60 }, (_, i) => ENTRY('sample', `d${i}`, 'area:docs')))];
  deliver(w, d);
  const area = $(w, '.sh-docs-area[data-area="area:docs"]');
  assert.equal(area.querySelectorAll('.sh-doc').length, 50, 'renders first 50 of 60 entries');
  assert.equal(area.querySelector('.show-more .show-more-count').textContent, 'Showing 50 of 60');
  await click(areaBox(w, 'area:docs'));
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '60 selected', 'whole-area box selects all 60 entries across pages');
  assert.equal(checked(w).length, 50, 'all 50 rendered rows are checked');
  assert.equal(areaBox(w, 'area:docs').checked, true);
  assert.equal(areaBox(w, 'area:docs').indeterminate, false);
  await click(area.querySelector('.show-more [data-act="list-more"]'));
  assert.equal(area.querySelectorAll('.sh-doc').length, 60, 'Show 50 more reveals all 60 entries');
  assert.equal(checked(w).length, 60, 'newly revealed rows render checked');
  await click(rowBox(w, 'sample:d59'));
  assert.equal(bar(w).querySelector('.sh-bar-n').textContent, '59 selected');
  assert.equal(areaBox(w, 'area:docs').checked, false);
  assert.equal(areaBox(w, 'area:docs').indeterminate, true, 'unchecking one revealed row makes the area check box indeterminate');
  await click(bar(w).querySelector('button[data-act="heals-docs-pick"]'));
  assert.equal(w.history.state.sheetKeys.length, 59, 'sheet opens with all 59 selected keys');
});
