// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's page (parts/heals-page.js) and its batch sheet (parts/heals-sheet.js): the area card's age line
// with a Self-heals expiry under 3 days, the tab's count kept for the whole part while the panel counts the project
// Show picks, the focus after the sheet's Add, and a sheet of a project Show no longer shows. No other file owns these.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page, two projects).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { T0, deliver, next, settle, frames, STUB_RO, cases, cssAt, advance } from './dashboard-view.helpers.mjs';
import { v2, two, live, snap, coreOf, key, resizeTo, stubAuditProgress } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const HOUR = 3600000;
// An entry of project repo and area, last seen ago ms before the snapshot.
const ENTRY = (repo, id, area, ago) => ({ repo, id, area, effect: 'self-heals', heal: 'wait', why: 'w', time: new Date(T0 - ago).toISOString(), finding: `[P2] src/${id}.js:4 the ${id} row lags` });
const LIST = (repo, days, entries) => ({ repo, repoUrl: `https://github.com/example/${repo}`, sorted: null, days, areas: [], dropped: [], entries, docs: { areas: [], entries: [] } });
// sample: an entry stays 1 day unseen; two board entries 2 and 20 hours old, and one engine entry. widgetshop: one entry.
const HEALS = () => [LIST('sample', 1, [ENTRY('sample', 'a1', 'area:board', 2 * HOUR), ENTRY('sample', 'a2', 'area:board', 20 * HOUR), ENTRY('sample', 'a3', 'area:engine', HOUR)]),
  LIST('widgetshop', 30, [ENTRY('widgetshop', 'b1', 'area:board', HOUR)])];
function show(query = '?tab=selfheals') {
  const w = v2({ query }), d = two();
  d.panels.declined.data.heals = HEALS();
  deliver(w, d);
  return w;
}
const card = (w, repo, area) => Array.from(w.document.querySelectorAll('.sh-area')).find((c) => c.dataset.area === area && c.querySelector(`.project-tag[data-project="${repo}"]`));

// Bug it catches: with the expiry at 1 day the parts ended at 1 and 2 days, so every live entry (healsexpiry() takes
// it off at 1 day) fell in the first part, and "leaving soon" stayed empty even for an entry 20 hours old.
test('Age line: with an entry staying 1 day, an entry 20 hours old is in the leaving-soon part', () => {
  const bar = card(show(), 'sample', 'area:board').querySelector('.sh-age');
  assert.equal(bar.textContent, 'Age: 1 of 0–8 hours, 0 of 8–16 hours, 1 of 16 hours or more, leaving soon');
});

test('View on an area card excludes another project with the same area name', async () => {
  const w = show();
  card(w, 'widgetshop', 'area:board').querySelector('.btn-quiet').click();
  await settle();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-entries .sh-row'), row => row.dataset.key), ['widgetshop:b1']);
});

// Bug it catches: the count kept one data object, so the panel's count of the copy cut to one project put out the tab
// mark's count of the whole part, and the next feed event counted the same unchanged entries again.
test('Count: the panel counting a project\'s copy does not make the tab mark count the whole part again', () => {
  const w = show();
  // The part as the page registered it is not reachable from here; use() gives the same count, kept in the part file.
  const mod = w.DASH_APP.use('heals-page', {});
  let reads = 0;
  const lists = HEALS(), raw = { get heals() { reads += 1; return lists; } };
  assert.equal(mod.attention(raw), 4);
  assert.equal(mod.count({ heals: [lists[1]] }), 1);
  assert.equal(mod.attention(raw), 4);
  assert.equal(reads, 1, 'the whole part was counted again after the panel counted the project copy');
});

// Bug it catches: Add leaves the add list with its entry and nothing took the focus, so it fell to the page's body
// and a keyboard user had to tab back into the sheet.
test('Batch sheet: after Add, the focus is on the added entry\'s check box', async () => {
  const w = show(), doc = w.document;
  card(w, 'sample', 'area:board').querySelector('.sh-area-batch').click();
  await settle();
  doc.querySelector('.sh-sheet [data-act="sheet-more"]').click();
  await settle();
  const add = doc.querySelector('.sh-sheet [data-act="sheet-add"]');
  add.focus(); add.click();
  await settle();
  assert.equal(doc.activeElement && doc.activeElement.dataset.focus, 'keep:sample:a3');
});

// Bug it catches: an address that keeps the open sheet while Show picks another project (Back or Forward to it) left
// the first project's sheet drawn, with none of its entries, over the list of the project picked.
test('Batch sheet: Show at another project with the sheet still in the address ends the sheet', async () => {
  const w = show(), doc = w.document;
  card(w, 'sample', 'area:board').querySelector('.sh-area-batch').click();
  await settle();
  const sheet = new URL(w.location.href).searchParams.get('sheet');
  assert.equal(sheet, 'batch|sample|area:board');
  w.history.pushState({}, '', `?tab=selfheals&project=widgetshop&repo=widgetshop&sheet=${encodeURIComponent(sheet)}`);
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.ok(doc.querySelector('.sh-drawer').hidden, 'the drawer of the sample sheet is still open');
  assert.equal(new URL(w.location.href).searchParams.get('sheet'), null, 'the address still names the sheet');
  doc.querySelector('#subribbon [data-sub="entries"]').click();
  await settle();
  assert.deepEqual(Array.from(doc.querySelectorAll('.sh-entries .sh-row .sh-at'), (c) => c.textContent), ['src/b1.js:4']);
});

// Bug it catches (h73a6de80b250): switching Show from sample (with a kind pill pressed) to an empty project and back
// to sample left the old pill pressed instead of ending the filter.
test('Kind pill: switching Show through an empty project and back clears the pressed pill', async () => {
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [HEALS()[0], LIST('widgetshop', 30, [])];
  deliver(w, d);
  const doc = w.document;
  const pill = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  pill.click();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'entries');
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 2);
  w.history.pushState({}, '', '?tab=selfheals&view=entries&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.ok(doc.querySelector('.sh-pane-entries .state-empty'), 'empty project did not render the empty view');
  w.history.pushState({}, '', '?tab=selfheals&view=entries&project=sample');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 3, 'all sample entries should show after the switch');
  doc.querySelector('#subribbon [data-sub="areas"]').click();
  await settle();
  const after = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  assert.equal(after.getAttribute('aria-pressed'), 'false', 'pressed pill survived a switch through an empty project');
});

// Bug it catches (#3549): opening a non-Self-heals tab against a summary-capable server eagerly fetched tab=heals on
// startup instead of reading healsSummary, or mixed up whole-host mod.attention() and project-filtered badge/panel counts, or
// failed to fetch heals on navigation and count locally dropped entries once loaded.
test('Summary badge: non-Self-heals tab uses healsSummary with zero eager fetch, fetches on navigation, keeps host vs project counts', async () => {
  const d = two();
  delete d.panels.declined.data.heals;
  d.panels.declined.data.healsSummary = { active: 4, byRepo: { sample: 3, widgetshop: 1 } };
  const w = live({ query: '?tab=overview&project=widgetshop&repo=widgetshop' }, d);
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: HEALS() } } } } : null);
  await settle();
  const badge = w.document.querySelector('#nav-selfheals .nav-badge');
  assert.equal(badge.hidden, false, 'Self-heals badge is shown from healsSummary');
  assert.equal(badge.textContent, '1', 'Self-heals tab badge shows active count for the project picked by Show');
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), [], 'no eager tab=heals fetch on non-Self-heals tab');
  const app = coreOf(w), mod = app.modules.get('selfheals');
  assert.equal(mod.attention(app.last.panels.declined.data), 4, 'whole-host attention reads summary active count');
  assert.equal(mod.count(app.shownData(mod, app.last.panels.declined.data)), 1, 'project-filtered count reads widgetshop summary count');

  // Navigating to Self-heals fetches tab=heals, renders widgetshop entries, and preserves whole-host vs project counts.
  w.document.getElementById('nav-selfheals').click();
  await settle(); await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), ['part?repo=widgetshop&tab=heals'], 'opening Self-heals fetches heals');
  assert.equal(w.document.querySelector('#page-title + .panel-count').textContent, '1', 'page heading shows widgetshop filtered count');
  assert.equal(badge.textContent, '1', 'nav badge stays widgetshop count after heals load');
  w.document.querySelector('#subribbon [data-sub="entries"]').click();
  await settle();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-entries .sh-row .sh-at'), (c) => c.textContent), ['src/b1.js:4']);

  // Locally dropping the widgetshop entry subtracts from loaded heals rather than reading stale healsSummary.
  w.document.querySelector('.sh-entries .sh-row .sh-open').click();
  const drop = w.document.querySelector('.sh-detail [data-act="drop"]');
  drop.click(); drop.click();
  await settle(); await settle();
  assert.equal(mod.count(app.shownData(mod, app.last.panels.declined.data)), 0, 'locally dropped entry leaves project-filtered count');
  assert.equal(mod.attention(app.last.panels.declined.data), 3, 'locally dropped entry subtracts from whole-host loaded count');
});

// Bug it catches (#3549): removing the unconditional selfheals ask broke older servers whose cut declined snapshots
// omit both heals and healsSummary, leaving the Self-heals badge at 0 on non-Self-heals tabs.
test('Old-server fallback: cut snapshot without healsSummary still fetches heals on non-Self-heals tab', async () => {
  const w = v2({ query: '?tab=overview', feed: true });
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: HEALS() } } } } : null);
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  const d = two();
  delete d.panels.declined.data.heals;
  delete d.panels.declined.data.healsSummary;
  snap(w, d);
  await settle(); await settle();
  assert.ok((w.partAsks || []).some((u) => u.includes('tab=heals')), `older server snapshot fetches heals: ${w.partAsks}`);
  const badge = w.document.querySelector('#nav-selfheals .nav-badge');
  assert.equal(badge.hidden, false, 'Self-heals badge appears after fallback fetch');
  assert.equal(badge.textContent, '4', 'Self-heals badge shows fetched whole-host count');
});

const MIN = 60000;
// A dropped entry of repo and id dropped ago ms before T0, with optional overrides (harm, check, fix).
const DROPPED = (repo, id, ago, extra = {}) => {
  const at = new Date(T0 - ago).toISOString();
  const { dropped: dOver, ...rest } = extra;
  return {
    repo, repoUrl: `https://github.com/example/${repo}`, id, area: 'area:board', effect: 'self-heals', heal: 'wait',
    why: `why ${id}`, time: at, finding: `[P2] src/${id}.js:4 the ${id} row lags`,
    dropped: { why: 'expired', time: at, ...dOver }, ...rest,
  };
};
const MANY_DROPPED = (repo, n, startMin = 1, custom = {}) => Array.from({ length: n }, (_, i) => DROPPED(repo, `${repo[0]}${i}`, (startMin + i) * MIN, custom[i]));

// Bug it catches (#3551): Dropped & Harm rendered all dropped items into the DOM at once, or failed to keep the full
// total count, reveal additional pages on Show more, or reset the page limit when filter or Show switches project.
test('Dropped entries: paginates newest rows first, loads additional pages, keeps total count, resets on filter and project change', async () => {
  const w = v2({ query: '?tab=selfheals&view=dropped&project=sample' }), d = two();
  d.panels.declined.data.heals = [
    { ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]), dropped: MANY_DROPPED('sample', 120) },
    { ...LIST('widgetshop', 30, [ENTRY('widgetshop', 'b1', 'area:board', HOUR)]), dropped: MANY_DROPPED('widgetshop', 65) },
  ];
  deliver(w, d);
  const doc = w.document;
  const totalEl = () => doc.querySelector('.sh-dropped-section .sh-section-count');
  const rows = () => Array.from(doc.querySelectorAll('.sh-dropped-list tbody > tr'));
  const moreBtn = () => doc.querySelector('.sh-dropped-more [data-act="dropped-more"]');
  const countEl = () => doc.querySelector('.sh-dropped-more .sh-dropped-count');

  // Opening Dropped & Harm renders only the newest page of 50 rows while keeping total 120 in the header.
  assert.equal(totalEl().textContent, '120', 'header keeps full count when paginated');
  assert.equal(rows().length, 50, 'renders one bounded page of 50 rows');
  assert.ok(rows()[0].dataset.key.startsWith('sample:s0|'), 'newest dropped entry is first');
  assert.ok(rows()[49].dataset.key.startsWith('sample:s49|'), '50th newest entry ends page 1');
  assert.equal(countEl().textContent, 'Showing 50 of 120');
  assert.equal(moreBtn().textContent, 'Show 50 more');
  assert.equal(moreBtn().hidden, false);

  // Loading a second page appends rows while keeping the first page's DOM nodes.
  const firstLi = rows()[0];
  assert.deepEqual(Array.from(firstLi.closest('table').querySelectorAll('th'), th => th.textContent),
    ['Reason', 'Finding', 'Location', 'Issue / Card', 'When', '']);
  assert.match(firstLi.cells[1].querySelector('details:not([open])').textContent, /why s0/);
  moreBtn().click();
  assert.equal(rows().length, 100);
  assert.equal(rows()[0], firstLi, 'first page row keeps its DOM node when loading more');
  assert.ok(rows()[99].dataset.key.startsWith('sample:s99|'));
  assert.equal(countEl().textContent, 'Showing 100 of 120');
  assert.equal(moreBtn().textContent, 'Show 20 more');

  // Loading the final page reveals all 120 rows, hides the button, and moves keyboard focus quietly to the count.
  moreBtn().focus();
  moreBtn().click();
  assert.equal(rows().length, 120);
  assert.ok(rows()[119].dataset.key.startsWith('sample:s119|'));
  assert.equal(countEl().textContent, 'Showing all 120');
  assert.equal(moreBtn().hidden, true);
  assert.equal(doc.activeElement, countEl(), 'focus moves to the count when the last page hides Show more');

  // Changing the reason filter resets back to the first page of 50 rows.
  doc.querySelector('.sh-dropped-chips [data-why="expired"]').click();
  assert.equal(rows().length, 50, 'filter change resets to page 1');
  assert.equal(countEl().textContent, 'Showing 50 of 120');

  // Expanding to 100 rows on sample then switching Show to widgetshop resets cleanly to widgetshop's first page.
  moreBtn().click();
  assert.equal(rows().length, 100);
  w.history.pushState({}, '', '?tab=selfheals&view=dropped&project=widgetshop&repo=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.equal(totalEl().textContent, '65');
  assert.equal(rows().length, 50, 'switching project resets revealed page size to page 1');
  assert.ok(rows()[0].dataset.key.startsWith('widgetshop:w0|'));
  assert.equal(countEl().textContent, 'Showing 50 of 65');
  assert.equal(moreBtn().textContent, 'Show 15 more');
});

// Bug it catches (#3551): a live refresh collapsed the revealed Dropped page size, replaced visible rows instead of
// matching by goneKey (disarming Queue again confirmations), or lost check and fix details on kept rows.
test('Dropped entries: live refresh keeps revealed page size, goneKey identity, armed Queue again, and check/fix details', async () => {
  const fixRec = {
    id: 'f1', state: 'done', sha: '1111111', usd: 0.05,
    models: { fixer: 'claude-haiku-4-5', judge: 'claude-haiku-4-5', second: 'claude-opus-4-6' },
    counts: { judgeLanded: 1, secondLanded: 0, staleDropped: 0, open: 0 },
    entries: [{ id: 's55', result: 'fixed', old: ['// old note'], new: ['// new note'], fixer: { model: 'claude-haiku-4-5', verdict: 'FIXED' }, judge: { grade: 'correct' } }],
    landing: [{ step: 'judge', landed: true, sha: '2222222' }],
  };
  const custom = {
    1: { effect: 'harm', dropped: { why: 'harm', filed: 'c-s1', ended: false, state: 'blocked' } },
    2: { dropped: { why: 'fixed' }, check: { run: 'c1', time: new Date(T0 - 2 * MIN).toISOString(), why: 'Removed dead branch', models: { first: { model: 'claude-haiku-4-5' }, second: { model: 'claude-sonnet-4-6' } } } },
    55: { dropped: { why: 'fixed' }, fix: { run: 'f1', result: 'fixed', why: 'Updated comment' } },
  };
  const snapWith = (dropped) => {
    const d = two();
    d.panels.declined.data.heals = [{ ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]), fix: fixRec, dropped }];
    return d;
  };
  const baseDropped = MANY_DROPPED('sample', 120, 5, custom);
  const w = live({ query: '?tab=selfheals&view=dropped&project=sample' }, snapWith(baseDropped));
  const doc = w.document;
  doc.querySelector('.sh-dropped-more [data-act="dropped-more"]').click();
  const byId = (id) => Array.from(doc.querySelectorAll('.sh-dropped-list tbody > tr')).find((li) => li.dataset.key.startsWith(`sample:${id}|`));

  const liHarm = byId('s1'), liCheck = byId('s2'), liFix = byId('s55');
  assert.ok(liHarm && liCheck && liFix, 'harm, check, and page-2 fix rows are rendered');
  const btnAgain = liHarm.querySelector('[data-act="harm-again"]');
  w.posts.splice(0);
  btnAgain.click();
  assert.equal(btnAgain.textContent, 'Click again to queue its card', 'Queue again armed before refresh');
  assert.match(liCheck.textContent, /Sonnet: Removed dead branch/);
  assert.ok(liFix.querySelector('dl.sh-fixrun-cmp'), 'fix row renders Was/Now diff');

  // Live refresh prepends a new dropped entry (total 121) while keeping existing entries.
  const newer = DROPPED('sample', 'sNew', MIN);
  snap(w, snapWith([newer, ...baseDropped]));

  const rows = Array.from(doc.querySelectorAll('.sh-dropped-list tbody > tr'));
  assert.equal(rows.length, 100, 'live refresh keeps the revealed 100-row page size');
  assert.equal(doc.querySelector('.sh-dropped-section .sh-section-count').textContent, '121');
  assert.equal(doc.querySelector('.sh-dropped-more .sh-dropped-count').textContent, 'Showing 100 of 121');
  assert.equal(doc.querySelector('.sh-dropped-more [data-act="dropped-more"]').textContent, 'Show 21 more');
  assert.ok(rows[0].dataset.key.startsWith('sample:sNew|'), 'new dropped entry prepends at index 0');
  assert.equal(byId('s1'), liHarm, 'harm row keeps its exact DOM node via goneKey');
  assert.equal(byId('s2'), liCheck, 'check-dropped row keeps its exact DOM node via goneKey');
  assert.equal(byId('s55'), liFix, 'page-2 fix-dropped row keeps its exact DOM node via goneKey');
  assert.equal(byId('s1').querySelector('[data-act="harm-again"]'), btnAgain, 'armed Queue again button is kept');
  assert.equal(btnAgain.textContent, 'Click again to queue its card', 'armed Queue again stays armed after live refresh');
  assert.match(liCheck.textContent, /Fixed on main · check of/, 'check chip stays intact after refresh');
  assert.match(liCheck.textContent, /Sonnet: Removed dead branch/, 'check note stays intact after refresh');
  assert.match(liFix.textContent, /Landed · Haiku, judged/, 'fix chip stays intact after refresh');
  assert.ok(liFix.querySelector('dl.sh-fixrun-cmp'), 'fix Was/Now diff stays intact after refresh');

  // Second click on the surviving armed Queue again button dispatches heals harm --again.
  btnAgain.click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', '--again', 's1'], repo: 'sample' }]]);
});

test('Stuck only removes the pager that could reveal non-stuck harm cards', () => {
  const d = two();
  const dropped = Array.from({ length: 60 }, (_, i) => DROPPED('sample', `h${i}`, MIN,
    { dropped: { why: 'harm', state: i < 2 ? 'blocked' : 'in flight' } }));
  d.panels.declined.data.heals = [{ ...LIST('sample', 30, []), dropped }];
  const w = live({ query: '?tab=selfheals&view=dropped' }, d);
  const section = w.document.querySelector('.sh-harm-section');
  const old = section.querySelector('.show-more');
  assert.equal(old.hidden, false);
  section.querySelector('.sh-chip').click();
  assert.equal(old.isConnected, false);
  assert.equal(section.querySelectorAll('.show-more').length, 1);
  assert.equal(section.querySelector('.show-more').hidden, true);
  assert.equal(section.querySelectorAll('.sh-harm').length, 2);
});

// Bug it catches (#3551): truncating the dropped list in memory or letting harmsOf() read only the rendered page would
// drop recent harm entries past page 1 from the Moved up to harm tile count and promoted Dropped & Harm section.
test('Dropped entries: harmsOf reads the full dropped list for harm entries beyond the rendered page', () => {
  const custom = { 65: { effect: 'harm', dropped: { why: 'harm', filed: 'c-s65', ended: false, state: 'blocked' } } };
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [{ ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]), dropped: MANY_DROPPED('sample', 70, 5, custom) }];
  deliver(w, d);
  const doc = w.document;
  const harmTile = doc.querySelector('.sh-tile[data-tile="harm"]');

  assert.equal(harmTile.children[1].textContent, '1', 'harm tile counts harm entry past page 1 while Dropped is inactive');
  harmTile.click();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'dropped');
  const renderedKeys = Array.from(doc.querySelectorAll('.sh-dropped-list tbody > tr'), (li) => li.dataset.key);
  assert.equal(renderedKeys.length, 50, 'only the first 50 dropped history rows render');
  assert.equal(renderedKeys.some((k) => k.startsWith('sample:s65|')), false, 's65 is past the rendered page');

  const harmRows = Array.from(doc.querySelectorAll('.sh-harm-list > li.sh-harm'));
  assert.equal(harmRows.length, 1, 'promoted Moved up to harm renders s65 from full dropped list');
  assert.ok(harmRows[0].firstElementChild.querySelector('.sh-gone-why'));
  assert.ok(harmRows[0].dataset.key.startsWith('sample:s65|'));
  assert.ok(harmRows[0].querySelector('[data-act="harm-again"]'), 'harm row from beyond page 1 keeps Queue again');
});

// Bug it catches (#3638): on narrow/stacked viewports (<=900px) clicking a Self-heals row updated a detail pane buried
// below the list without opening an overlay, or closing lost focus and scroll position, or passive SSE refreshes
// reopened a closed detail, jumped scroll, or disarmed buttons in an open detail drawer.
test('Stacked detail: narrow row click opens overlay drawer, Back to list and Escape restore focus and scroll, and passive refreshes stay stable', async () => {
  const snapWith = (patch = {}) => {
    const d = two();
    const es = [ENTRY('sample', 'a1', 'area:board', 2 * HOUR), { ...ENTRY('sample', 'a2', 'area:board', 20 * HOUR), ...patch }, ENTRY('sample', 'a3', 'area:engine', HOUR)];
    d.panels.declined.data.heals = [LIST('sample', 1, es), LIST('widgetshop', 30, [ENTRY('widgetshop', 'b1', 'area:board', HOUR)])];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=entries', width: 800 }, snapWith()), doc = w.document;
  let scrollY = 420;
  const scrolls = [];
  Object.defineProperty(w, 'scrollX', { configurable: true, get: () => 0 });
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => scrollY });
  w.scrollTo = (x, y) => { scrollY = y; scrolls.push([x, y]); };

  const drawer = () => doc.querySelector('.sh-detail-drawer');
  const openBtn = (id) => doc.querySelector(`.sh-entries button.sh-open[data-focus="open:sample:${id}"]`);

  // Initial load and passive SSE refresh before any click never open the detail drawer or scroll.
  assert.equal(drawer(), null, 'initial stacked load does not open a detail drawer');
  snap(w, snapWith({ sightings: 1, seen: new Date(T0 - HOUR).toISOString() }));
  assert.equal(drawer(), null, 'passive refresh before selection does not open a detail drawer');
  assert.deepEqual(scrolls, [], 'passive refresh never calls scrollTo');

  // Explicit row click opens the overlay drawer, moves focus to Back to list, and keeps list scroll.
  openBtn('a2').focus();
  openBtn('a2').click();
  assert.ok(drawer() && !drawer().hidden, 'clicking a row in stacked layout opens the detail drawer');
  assert.equal(drawer().getAttribute('role'), 'dialog');
  assert.equal(drawer().getAttribute('aria-modal'), 'true');
  assert.ok(doc.getElementById('workspace').hasAttribute('inert'), 'workspace is inert behind the open drawer');
  assert.match(drawer().querySelector('.sh-detail-title').textContent, /the a2 row lags/);
  assert.equal(doc.activeElement, drawer().querySelector('[data-act="detail-close"]'), 'focus lands on Back to list');
  assert.equal(scrollY, 420, 'opening the detail drawer does not jump list scroll');
  assert.deepEqual(scrolls, []);

  // Passive SSE refresh updates the open drawer in place without resetting drawer scroll, disarming Drop now, or moving focus.
  const body = drawer().querySelector('.sh-detail');
  body.scrollTop = 90;
  const drop = drawer().querySelector('[data-act="drop"]');
  drop.focus();
  drop.click();
  assert.equal(drop.textContent, 'Click again to drop it now');
  snap(w, snapWith({ sightings: 3, seen: new Date(T0 - 60000).toISOString() }));
  assert.equal(drawer().hidden, false, 'drawer stays open across passive refresh');
  assert.match(body.textContent, /3×, last/, 'passive refresh updates open drawer details in place');
  assert.equal(body.scrollTop, 90, 'passive refresh preserves drawer scrollTop');
  assert.equal(drawer().querySelector('[data-act="drop"]'), drop, 'armed Drop now keeps its DOM node across refresh');
  assert.equal(drop.textContent, 'Click again to drop it now', 'passive refresh keeps Drop now armed');
  assert.equal(doc.activeElement, drop, 'passive refresh keeps focus on the active control inside the drawer');
  assert.equal(scrollY, 420);

  // Back to list closes the drawer, restores focus to the selected row, and keeps list scroll.
  drawer().querySelector('[data-act="detail-close"]').click();
  await settle();
  assert.equal(drawer().hidden, true, 'Back to list closes the detail drawer');
  assert.equal(doc.getElementById('workspace').hasAttribute('inert'), false, 'workspace is active after close');
  assert.equal(doc.activeElement, openBtn('a2'), 'Back to list restores focus to the selected row');
  assert.equal(scrollY, 420, 'Back to list preserves list scroll position');

  // Passive SSE refresh after closing never reopens the drawer, moves focus, or scrolls.
  snap(w, snapWith({ sightings: 4, seen: new Date(T0 - 30000).toISOString() }));
  assert.equal(drawer().hidden, true, 'passive refresh never reopens a closed detail drawer');
  assert.equal(doc.activeElement, openBtn('a2'), 'passive refresh keeps focus on the row after close');
  assert.deepEqual(scrolls, [], 'passive refresh never jumps scroll');

  // Escape closes the drawer, restores focus to the selected row, and restores drifted list scroll position.
  openBtn('a2').click();
  assert.equal(drawer().hidden, false, 'clicking the same row reopens the detail drawer');
  scrollY = 120;
  key(w, 'Escape', doc.activeElement);
  await settle();
  assert.equal(drawer().hidden, true, 'Escape closes the detail drawer');
  assert.equal(doc.activeElement, openBtn('a2'), 'Escape restores focus to the selected row');
  assert.equal(scrollY, 420, 'Escape restores list scroll position');
});

// Bug it catches (#3638): detail actions inside the stacked drawer (Add to batch, Drop now) failed or left an orphaned
// drawer open after removing the entry, or a narrowed .main-col on a >900px viewport failed to use the stacked drawer
// and switch back to the desktop split pane when widened.
test('Stacked detail: narrowed main-col opens drawer with working Add to batch and Drop now, and widens back inline on desktop resize', async () => {
  const w = show('?tab=selfheals&view=entries'), doc = w.document;
  const split = doc.querySelector('.sh-entries .sh-split');
  let splitWidth = 700;
  split.getBoundingClientRect = () => ({ width: splitWidth, height: 400, top: 0, left: 0, right: splitWidth, bottom: 400 });

  const drawer = () => doc.querySelector('.sh-detail-drawer');
  const openBtn = (id) => doc.querySelector(`.sh-entries button.sh-open[data-focus="open:sample:${id}"]`);

  // Narrowed .main-col on a 1440px viewport opens the detail drawer on row click with no duplicate inline action buttons.
  openBtn('a1').click();
  assert.ok(drawer() && !drawer().hidden, 'narrowed .sh-split opens the detail drawer on desktop viewport');
  assert.equal(doc.querySelector('.sh-entries .sh-split > .sh-detail [data-act="drop"]'), null, 'inline detail pane has no duplicate buttons while drawer is open');

  // Add to batch inside the drawer hands off cleanly to the batch sheet drawer.
  drawer().querySelector('[data-act="heals-batch"]').click();
  await settle();
  assert.equal(drawer().hidden, true, 'detail drawer closes when opening the batch sheet');
  assert.equal(doc.querySelector('.sh-drawer').hidden, false, 'batch sheet opens from detail drawer action');
  doc.querySelector('.sh-sheet [data-act="sheet-cancel"]').click();
  await settle();
  assert.equal(doc.querySelector('.sh-drawer').hidden, true);

  // Drop now inside the drawer sends heals drop, closes the drawer when the entry leaves, and focuses a live row.
  w.posts.splice(0);
  openBtn('a1').click();
  const drop = drawer().querySelector('[data-act="drop"]');
  drop.click();
  drop.click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['drop', 'a1'], repo: 'sample' }]]);
  assert.equal(drawer().hidden, true, 'dropping the open entry closes the detail drawer');
  assert.equal(doc.activeElement && doc.activeElement.dataset.focus, 'open:sample:a3', 'focus moves to a live row rather than document.body');
  assert.equal(doc.activeElement, openBtn('a3'));

  // Widening .sh-split back to desktop closes the open drawer and renders the selected entry inline side by side.
  openBtn('a2').click();
  assert.equal(drawer().hidden, false);
  splitWidth = 1100;
  resizeTo(w, 1440, 900);
  await settle();
  assert.equal(drawer().hidden, true, 'widening back to desktop closes the stacked detail drawer');
  assert.match(doc.querySelector('.sh-entries .sh-split > .sh-detail .sh-detail-title').textContent, /the a2 row lags/, 'inline detail pane shows the selected entry after widening');
});

// Bug it catches (#3638 E1): closing or compacting the Needs You Action Dock widens .sh-split past 820px without firing
// a window resize event, leaving the inline detail pane blank next to a selected row until the next snapshot.
test('Stacked detail: closing or compacting the Action Dock restores inline detail via ResizeObserver without window resize', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries', width: 1200, extra: STUB_RO }), d = two();
  d.panels.declined.data.heals = HEALS();
  deliver(w, d);
  const doc = w.document;
  const split = doc.querySelector('.sh-entries .sh-split');
  let splitWidth = 744;
  split.getBoundingClientRect = () => ({ width: splitWidth, height: 400, top: 0, left: 0, right: splitWidth, bottom: 400 });

  const splitObs = w.observers.find((o) => o.on.includes(split));
  assert.ok(splitObs, '.sh-split is observed by ResizeObserver');
  const notifyWidth = (width) => { splitWidth = width; splitObs.fn([]); frames(w); };
  const drawer = () => doc.querySelector('.sh-detail-drawer');
  const openBtn = (id) => doc.querySelector(`.sh-entries button.sh-open[data-focus="open:sample:${id}"]`);
  const inline = () => doc.querySelector('.sh-entries .sh-split > .sh-detail');

  // Dock open at 1200px stacks .sh-split (744px): clicking a2 opens the drawer and blanks the inline pane.
  assert.equal(doc.getElementById('action-dock').hidden, false, 'Action Dock starts open');
  openBtn('a2').click();
  assert.equal(drawer().hidden, false, 'clicking a2 while dock narrows .sh-split opens the detail drawer');
  assert.match(inline().textContent, /Pick an entry/, 'inline pane is cleared while stacked drawer is open');

  // Back to list closes the drawer while row a2 stays selected.
  drawer().querySelector('[data-act="detail-close"]').click();
  await settle();
  assert.equal(drawer().hidden, true);
  assert.ok(openBtn('a2').closest('.sh-row').classList.contains('is-selected'));

  // Closing the Action Dock widens .sh-split without any window resize event; ResizeObserver restores a2 inline.
  const dockClose = doc.getElementById('dock-close-btn');
  dockClose.focus();
  dockClose.click();
  assert.equal(doc.getElementById('action-dock').hidden, true);
  notifyWidth(1164);
  assert.equal(drawer().hidden, true, 'widening via dock close does not reopen the drawer');
  assert.match(inline().querySelector('.sh-detail-title').textContent, /the a2 row lags/, 'inline pane renders selected row a2 after dock closes');
  assert.ok(inline().querySelector('[data-act="drop"]'), 'inline pane restores working detail actions');
  assert.equal(doc.activeElement, doc.getElementById('pill-needs'), 'dock close focus stays on Needs You pill');

  // Reopening and expanding the dock stacks .sh-split again; compacting it restores the newly selected row inline.
  doc.getElementById('pill-needs').click();
  doc.getElementById('dock-expand-btn').click();
  assert.ok(doc.getElementById('action-dock').classList.contains('expanded'));
  notifyWidth(500);
  openBtn('a3').click();
  assert.equal(drawer().hidden, false);
  drawer().querySelector('[data-act="detail-close"]').click();
  await settle();
  doc.getElementById('dock-expand-btn').click();
  assert.equal(doc.getElementById('action-dock').classList.contains('expanded'), false);
  notifyWidth(1100);
  assert.match(inline().querySelector('.sh-detail-title').textContent, /the a3 row lags/, 'inline pane renders selected row a3 after dock compacts');
});

// Bug it catches (#3637): clicking a Self-heals row, toggling a checkbox, or typing in Search rebuilt unchanged active
// rows (said()/ring()/swap()) and re-patched expanded Dropped rows via drawFoot(); or rowSig failed to invalidate on
// entry/fix-line updates or Preferences > Date changes, or Set-based S.checked pruning / single-pass drawChips() miscounted kinds.
test('Row memoization and Dropped decoupling: selection, checkbox, and search skip rebuilding unchanged active rows and re-patching Dropped', () => {
  const mkFix = (verdict) => ({
    id: 'f1', state: 'done', sha: '1111111', usd: 0.02,
    models: { fixer: 'claude-haiku-4-5', judge: 'claude-haiku-4-5', second: 'claude-opus-4-6' },
    counts: { judgeLanded: 0, secondLanded: 0, staleDropped: 0, open: 1 },
    entries: [{ id: 'a2', result: 'open', second: verdict ? { verdict } : {} }],
    landing: [],
  });
  const baseDropped = MANY_DROPPED('sample', 55, 5);
  const snapWith = ({ entries, dropped = baseDropped, fixVerdict = null }) => {
    const d = two();
    d.panels.declined.data.heals = [{ ...LIST('sample', 30, entries), fix: mkFix(fixVerdict), dropped }];
    return d;
  };
  const initEntries = [
    ENTRY('sample', 'a1', 'area:board', 2 * HOUR),
    { ...ENTRY('sample', 'a2', 'area:board', 3 * HOUR), heal: 'again', fix: { run: 'f1', result: 'open', why: 'still open' } },
    { ...ENTRY('sample', 'a3', 'area:engine', HOUR), effect: 'harm', heal: null },
    { ...ENTRY('sample', 'a4', 'area:engine', 4 * HOUR), heal: 'unknown' },
  ];
  const w = live({ query: '?tab=selfheals&view=entries&project=sample' }, snapWith({ entries: initEntries })), doc = w.document;
  const chipN = (k) => doc.querySelector(`.sh-chips .sh-chip[data-kind="${k}"] .sh-chip-n`).textContent;
  assert.deepEqual([chipN('all'), chipN('harm'), chipN('wait'), chipN('again'), chipN('cleanup')], ['4', '1', '1', '1', '0'], 'single-pass drawChips counts every kind and includes unknown-kind rows in All');

  // Dropped & Harm renders lazily: while on Entries, zero Dropped DOM nodes exist yet.
  const droppedRows = () => Array.from(doc.querySelectorAll('.sh-dropped-list tbody > tr'));
  assert.equal(droppedRows().length, 0, 'inactive Dropped & Harm builds zero rows while on Entries');

  const row = (id) => doc.querySelector(`.sh-entries .sh-rows > li[data-key="sample:${id}"]`);
  const a1 = row('a1'), a2 = row('a2'), a3 = row('a3');
  const keepNodes = (li) => [li.querySelector('.sh-row-title'), li.querySelector('.sh-row-meta'), li.querySelector('.sh-left')];
  const a1Nodes = keepNodes(a1), a2Nodes = keepNodes(a2), a3Nodes = keepNodes(a3);
  const harmBtn = a3.querySelector('.sh-row-meta button[data-act="harm"]');
  harmBtn.click();
  assert.equal(harmBtn.textContent, 'Click again to file its own follow-up card', 'Queue harm card armed on a3');

  let rowTitleFills = 0, droppedNoteFills = 0, svgRings = 0;
  const origFill = w.DASH_APP.text.fill, origNS = doc.createElementNS.bind(doc);
  w.DASH_APP.text.fill = function (el, ...rest) {
    if (el && el.classList) {
      if (el.classList.contains('sh-row-title')) rowTitleFills += 1;
      if (el.classList.contains('sh-note-why')) droppedNoteFills += 1;
    }
    return origFill.call(this, el, ...rest);
  };
  doc.createElementNS = function (ns, tag, ...rest) {
    if (tag === 'circle') svgRings += 1;
    return origNS(ns, tag, ...rest);
  };

  try {
    // 1. Clicking a row updates selection and detail without rebuilding any active row or touching Dropped.
    a2.querySelector('.sh-open').click();
    assert.equal(a2.classList.contains('is-selected'), true);
    assert.equal(a2.querySelector('.sh-open').getAttribute('aria-current'), 'true');
    assert.equal(a1.classList.contains('is-selected'), false);
    assert.match(doc.querySelector('.sh-detail .sh-detail-title').textContent, /the a2 row lags/);
    assert.equal(rowTitleFills, 0, 'row click does not re-run said() for unchanged active rows');
    assert.equal(svgRings, 0, 'row click does not recreate SVG rings for unchanged active rows');
    assert.equal(droppedNoteFills, 0, 'row click does not build Dropped rows');
    assert.deepEqual(keepNodes(a1), a1Nodes);
    assert.deepEqual(keepNodes(a2), a2Nodes);
    assert.deepEqual(keepNodes(a3), a3Nodes);
    assert.equal(harmBtn.textContent, 'Click again to file its own follow-up card', 'armed Queue harm card survives selection');

    // 2. Toggling checkboxes updates .checked and selection bar without rebuilding active rows or touching Dropped.
    for (const li of [a1, a2]) {
      const box = li.querySelector('.sh-check');
      box.checked = true;
      box.dispatchEvent(new w.Event('change'));
    }
    assert.equal(doc.querySelector('.sh-bar .sh-bar-n').textContent, '2 selected');
    assert.equal(rowTitleFills, 0, 'checkbox toggle does not re-run said() for unchanged active rows');
    assert.equal(svgRings, 0, 'checkbox toggle does not recreate SVG rings for unchanged active rows');
    assert.equal(droppedNoteFills, 0, 'checkbox toggle does not build Dropped rows');

    // 3. Typing in Search keeps matching rows memoized and never touches Dropped.
    const search = doc.querySelector('.sh-search');
    search.value = 'a2';
    search.dispatchEvent(new w.Event('input'));
    assert.equal(doc.querySelectorAll('.sh-entries .sh-rows > li.sh-row').length, 1);
    assert.equal(row('a2'), a2);
    assert.deepEqual(keepNodes(row('a2')), a2Nodes, 'search keeps matching row DOM without rebuilding');
    assert.equal(rowTitleFills, 0, 'search does not rebuild matching unchanged row');
    assert.equal(svgRings, 0, 'search does not recreate SVG ring for matching unchanged row');
    assert.equal(droppedNoteFills, 0, 'search does not build Dropped rows');
    search.value = '';
    search.dispatchEvent(new w.Event('input'));
    assert.equal(droppedNoteFills, 0, 'clearing search does not build Dropped rows');
  } finally {
    w.DASH_APP.text.fill = origFill;
    doc.createElementNS = origNS;
  }

  // 4. Live snapshot refresh invalidates rowSig on changed entry/fix data and prunes removed checked keys via Set.
  const updatedA2 = {
    ...initEntries[1],
    finding: '[P1] src/a2.js:9 the a2 row updated',
    sightings: 2,
    seen: new Date(T0 - MIN).toISOString(),
    check: { verdict: 'open', time: new Date(T0 - MIN).toISOString() },
  };
  const newerDrop = DROPPED('sample', 'sNew', MIN);
  snap(w, snapWith({ entries: [updatedA2, initEntries[2]], dropped: [newerDrop, ...baseDropped], fixVerdict: 'NOTCOMMENT' }));

  assert.equal(doc.querySelector('.sh-bar .sh-bar-n').textContent, '1 selected', 'Set pruning drops removed a1 from S.checked and keeps a2');
  assert.equal(row('a2').querySelector('.sh-check').checked, true);
  assert.match(row('a2').querySelector('.sh-row-title').textContent, /the a2 row updated/, 'rowSig invalidates when finding changes');
  assert.equal(row('a2').querySelector('.sh-seen .fact-n').textContent, '2×', 'rowSig invalidates when sightings change');
  assert.match(row('a2').querySelector('.sh-row-meta').textContent, /Check: open/, 'rowSig invalidates when check chip changes');
  assert.match(row('a2').querySelector('.sh-row-meta').textContent, /not a comment job/, 'rowSig invalidates when fix run line changes');
  assert.deepEqual([chipN('all'), chipN('harm'), chipN('wait'), chipN('again')], ['2', '1', '0', '1'], 'single-pass chip counts update on refresh');

  // 5. Changing Preferences > Date invalidates rowSig so check chips redraw in the new date format (matching detail).
  const beforeDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.ok(row('a2').querySelector('.sh-row-meta').textContent.includes(`Check: open · ${beforeDate}`), 'check chip starts in mm/dd/yyyy date format');
  doc.querySelector('#customize-open').click();
  const ddmm = doc.querySelector('#customize input[name="choice-date"][value="dd/mm/yyyy"]');
  ddmm.checked = true;
  ddmm.dispatchEvent(new w.Event('change', { bubbles: true }));
  const afterDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.notEqual(afterDate, beforeDate);
  assert.ok(row('a2').querySelector('.sh-row-meta').textContent.includes(`Check: open · ${afterDate}`), 'rowSig invalidates when Preferences > Date changes');

  // 6. Opening Dropped & Harm renders the updated dropped list lazily and Show more reveals remaining rows.
  doc.querySelector('#subribbon [data-sub="dropped"]').click();
  assert.ok(droppedRows()[0].dataset.key.startsWith('sample:sNew|'), 'Dropped & Harm shows newly prepended dropped entry');
  doc.querySelector('.sh-dropped-more [data-act="dropped-more"]').click();
  assert.equal(droppedRows().length, 56, 'Dropped Show more reveals remaining rows');
});

const SSOT_RUN = '0123456789ab';
const SSOT_SHA = 'abcdef1234567890abcdef1234567890abcdef12';
const SSOT_FINDING = (pairId, condition, extra = {}) => ({
  pairId, condition, kind: 'Helper', fix: 'CONSOLIDATE', lintGuard: condition === 'Diverged',
  summary: `Duplicate \`${pairId.split(':')[0]}\` helper`,
  canonical: { path: 'src/canon.js', startLine: 10, endLine: 12, symbol: 'canonFn', quote: 'function canonFn(x) {\n  return x + 1;\n}' },
  copy: { path: 'src/copy.js', startLine: 20, endLine: 22, symbol: 'copyFn', quote: condition === 'Exact copy' ? 'function canonFn(x) {\n  return x + 1;\n}' : 'function copyFn(x) {\n  return x + 2;\n}' },
  scanId: SSOT_RUN, scanSha: SSOT_SHA, cardN: 1,
  card: { title: `Consolidate ${pairId.split(':')[0]}`, body: '## Cause\nDuplicated helper.\n\n## Done when\n- Single source used.' },
  status: 'Open', writtenAt: new Date(T0 - MIN).toISOString(), ...extra,
});

function auditPage(ssot, all = false) {
  const d = two();
  d.panels.declined.data.heals = [{ ...LIST('sample', 30, []), ssot: { open: [], dismissed: [], filed: [], ...ssot } }];
  if (all) d.panels.declined.data.heals.push(LIST('widgetshop', 30, []));
  return live({ query: '?tab=selfheals&view=ssot' + (all ? '' : '&project=sample') }, d);
}

for (const all of [false, true]) test('Filed & Landed loses focus on row 51 on the last page, all projects=' + all, () => {
  const filed = Array.from({ length: 60 }, (_, i) => SSOT_FINDING(
    'duplicate-helper:' + String(i).padStart(16, '0'), 'Exact copy', { status: 'Verified', filedIssue: i + 1 }));
  const { document: doc } = auditPage({ filed }, all);
  doc.querySelector('.vfy-tabs button:nth-child(2)').click();
  const rows = () => doc.querySelectorAll('.vfy-table tbody tr');
  assert.equal(rows().length, 50);
  const more = doc.querySelector('.sh-audit-pages button:last-child');
  more.focus();
  more.click();
  assert.equal(rows().length, 10);
  assert.equal(rows()[0].dataset.pair, filed[50].pairId);
  assert.ok(doc.activeElement === rows()[0], 'focus follows the first new finding');
});

test('Dismissed findings lose their box in All projects', () => {
  const dismissed = [SSOT_FINDING('duplicate-helper:4444444444444444', 'Exact copy', { status: 'Dismissed' })];
  const w = auditPage({ dismissed }, true);
  w.document.querySelector('.vfy-tabs button:nth-child(3)').click();
  const style = w.document.createElement('style');
  style.textContent = cssAt(1280).replaceAll('var(--sp-2)', '8px').replaceAll('var(--border)', 'black').replaceAll('var(--surface-2)', 'silver');
  w.document.head.append(style);
  const row = w.getComputedStyle(w.document.querySelector('.sh-ssot-group li.sh-ssot-fold-row'));
  assert.deepEqual([row.padding, row.borderTopWidth, row.backgroundColor], ['8px', '1px', 'rgb(192, 192, 192)']);
});

test('A running first audit reports no findings before it finishes', () => {
  const { document: doc } = auditPage({ run: { id: SSOT_RUN, state: 'running', start: new Date(T0 - MIN).toISOString() } });
  assert.ok(doc.querySelector('.sh-ssot-running'));
  assert.doesNotMatch(doc.querySelector('.sh-pane-ssot').textContent, /No open .* findings/);
});

test('SSOT Drift: an old draft cannot block filing a refreshed read-only preview', async () => {
  const finding = SSOT_FINDING('diverged-contract:1111111111111111', 'Diverged');
  const snapshot = (card) => {
    const d = two();
    d.panels.declined.data.heals = [{ ...LIST('sample', 30, []), ssot: { open: [{ ...finding, card }] } }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, snapshot(finding.card));
  const field = (act) => w.document.querySelector(`[data-act="ssot-${act}"]`);
  field('open').click();
  field('edit-title').value = 'Old draft';
  field('edit-title').dispatchEvent(new w.Event('input'));
  field('edit-prio').value = 'P2';
  field('edit-prio').dispatchEvent(new w.Event('change'));
  for (const title of ['First', 'Rewritten']) {
    snap(w, snapshot({ title, body: title + '…', bodyCut: true }));
    assert.equal(field('edit-title').value, title);
    assert.equal(field('edit-body').value, title + '…');
    assert.ok(field('edit-title').readOnly && field('edit-body').readOnly);
    // The retained select must update the draft used by the next redraw and filing.
    if (title === 'First') {
      assert.equal(field('edit-prio').value, 'P2');
      field('edit-prio').value = 'P0';
      field('edit-prio').dispatchEvent(new w.Event('change'));
    }
  }
  assert.equal(field('edit-prio').value, 'P0');
  const queue = field('file-queue');
  queue.click();
  queue.click();
  await settle();
  assert.deepEqual(w.posts.map(p => p.body.args), [[SSOT_RUN, '--cards', '1', '--prio', 'P0', '--queue']]);
});

test('SSOT Drift: a second audit with the same finding ID cannot inherit the SSOT draft or queue button', () => {
  const w = v2({ tab: 'selfheals' }), ctx = coreOf(w), { h } = ctx;
  const panes = { ssot: h('div'), guard: h('div') };
  const deps = {
    S: { ctx, parts: { panes } }, h, cards: w.DASH_APP.use('heals-cards'),
    patch: (box, nodes) => box.replaceChildren(...nodes),
    said: (el, text) => { el.textContent = text; return el; },
  };
  const ssot = w.DASH_APP.use('heals-ssot', deps);
  const guard = w.DASH_APP.use('heals-codeaudit', { deps, cfg: {
    key: 'guard', prefix: 'guard', name: 'Guard', title: 'Guard Conflicts', left: 'Guard',
    conditions: [], callouts: true, forceHeld: true,
  } });
  const f = SSOT_FINDING('diverged-contract:1111111111111111', 'Diverged');
  const m = { lists: [{ repo: 'sample', ssot: { open: [f] },
    guard: { open: [{ ...f, trigger: 'Empty input', effect: 'Refused' }] } }] };
  deps.S.m = m;
  ssot.draw(m, true);
  panes.ssot.querySelector('[data-act="ssot-open"]').click();
  const title = panes.ssot.querySelector('[data-act="ssot-edit-title"]');
  title.value = 'SSOT draft';
  title.dispatchEvent(new w.Event('input'));
  guard.draw(m, true);
  panes.guard.querySelector('[data-act="guard-open"]').click();
  assert.equal(panes.guard.querySelector('[data-act="guard-edit-title"]').value, f.card.title);
  assert.equal(panes.guard.querySelectorAll('.sh-ssot-quote-pane').length, 1);
  assert.match(panes.guard.textContent, /Trigger: Empty input.*Effect: Refused/);
  assert.ok(panes.guard.querySelector('[data-act="guard-file-held"]'));
  assert.equal(panes.guard.querySelector('[data-act="guard-file-queue"]'), null);
  ssot.draw(m, true);
  assert.equal(panes.ssot.querySelector('[data-act="ssot-edit-title"]').value, 'SSOT draft');
});

// Bug it catches (#3672): SSOT Drift failed to render open findings, update the ribbon badge, filter by condition,
// highlight differing quote lines, edit/file cards with two-click spend confirm and partial-failure handling,
// dismiss/restore findings, show truncated-coverage banner, or display Verified/Still present/Could not verify statuses.
test('SSOT Drift: open findings, ribbon badge, filter pills, quote diffs, card edit/file, batch partial failure, dismiss/restore, landed verification, and truncation banner', async () => {
  const fDiv = SSOT_FINDING('diverged-contract:1111111111111111', 'Diverged', { cardN: 1 });
  const fByp = SSOT_FINDING('wrapper-bypass:2222222222222222', 'Bypass', { cardN: 2, kind: 'Wrapper' });
  fByp.canonical.quote = 'x'.repeat(1024);
  fByp.copy.quote = '😀' + 'x'.repeat(1022) + '…';
  const fEx = SSOT_FINDING('duplicate-helper:3333333333333333', 'Exact copy', { cardN: 3 });
  const fDis = SSOT_FINDING('duplicate-helper:4444444444444444', 'Exact copy', { status: 'Dismissed', dismissReason: 'Test fixture parallel', dismissedAt: new Date(T0 - HOUR).toISOString() });
  const fVer = SSOT_FINDING('duplicate-helper:5555555555555555', 'Diverged', { status: 'Verified', filedIssue: 81, landedSha: SSOT_SHA, verifiedSha: SSOT_SHA, verifyReason: 'pair is no longer detected' });
  const fStill = SSOT_FINDING('wrapper-bypass:6666666666666666', 'Bypass', { status: 'Still present', filedIssue: 82, verifyReason: 'pair is still detected' });
  const fUnk = SSOT_FINDING('diverged-contract:7777777777777777', 'Diverged', { status: 'Could not verify', filedIssue: 'c-ssot-83', verifyReason: 'scan was truncated' });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]),
    ssot: {
      run: { id: SSOT_RUN, state: 'done', start: new Date(T0 - 2 * MIN).toISOString(), end: new Date(T0 - MIN).toISOString(), commit: SSOT_SHA, cards: [], skipped: [], filed: {} },
      coverage: { scannedFiles: 42, skipped: { nonSource: 226, symlinks: 1, fixtures: 7, parseErrors: 2, vendored: 3 }, candidateGroupsTotal: 20, includedGroups: 10, truncated: true, truncationReason: 'max_groups' },
      open: [fEx, fDiv, fByp],
      priorities: { Diverged: 1, Bypass: 2, 'Exact copy': 3 },
      dismissed: [fDis],
      filed: [fVer, fStill, fUnk],
    },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;

  // Ribbon badge reflects open SSOT findings count; pinned SHA badge separates SHA from hash (#3691) and truncated-coverage banner reads cleanly.
  assert.equal(doc.querySelector('#subribbon [data-sub="audits"] .sub-count').textContent, '3');
  assert.equal(doc.querySelector('.sh-audits-hub [data-audit="ssot"] .chip').textContent, '3');
  const shaBadge = doc.querySelector('.sh-ssot-sha-badge');
  assert.ok(shaBadge.classList.contains('chip'));
  assert.equal(shaBadge.querySelector('.sh-ssot-sha-label')?.textContent, 'SHA');
  assert.equal(shaBadge.textContent, 'SHA abcdef1', 'SHA label and short commit hash are separated');
  // Stylesheet rule check: jsdom has no CSS layout engine to verify flex gap visually.
  const floorCss = readFileSync(new URL('../../dashboard/ct-floor.css', import.meta.url), 'utf8');
  assert.match(floorCss, /\.sh-ssot-sha-badge\s*\{[^}]*\bgap\s*:/, '.sh-ssot-sha-badge defines flex gap in ct-floor.css');
  const truncText = doc.querySelector('.sh-ssot-trunc-text').textContent;
  assert.doesNotMatch(truncText, /Truncated coverage/i, 'coverage text does not repeat the warning chip');
  assert.doesNotMatch(truncText, /watermark|nonSource|parseErrors|1 symlinks/i, 'coverage text omits jargon and raw keys');
  assert.match(truncText, /Included 10 of 20 candidate groups \(candidate group limit reached\)\./);
  assert.match(truncText, /Groups beyond the limit were not reviewed yet\./);
  assert.doesNotMatch(truncText, /42 scanned files|non-source/i, 'truncation notice does not duplicate summary metadata or file exclusions');
  assert.match(doc.querySelector('.audit-coverage-meta').textContent, /42 files scanned/);
  assert.match(doc.querySelector('.audit-coverage-details').textContent, /Non-source226.*Symlink1.*Fixtures7.*Parse errors2.*Vendored3/s);

  // Rows order Diverged -> Bypass -> Exact copy; filter pills narrow the list cleanly.
  const rowPairs = () => Array.from(doc.querySelectorAll('.sh-ssot-rows > li.sh-ssot-row'), (li) => li.dataset.pair);
  assert.deepEqual(rowPairs(), [fDiv.pairId, fByp.pairId, fEx.pairId]);
  doc.querySelector('.sh-ssot-filters [data-cond="Bypass"]').click();
  assert.deepEqual(rowPairs(), [fByp.pairId]);
  doc.querySelector('.sh-ssot-filters [data-cond="all"]').click();
  assert.deepEqual(rowPairs(), [fDiv.pairId, fByp.pairId, fEx.pairId]);

  // Verified side-by-side Canonical vs Copy code quotes highlight differing lines for Diverged and none for Exact copy.
  const card = f => doc.querySelector(`.vfy-card[data-pair="${f.pairId}"]`);
  assert.equal(card(fDiv).querySelectorAll('.vfy-quotes [data-side="canonical"] .is-diff').length, 2);
  assert.equal(card(fDiv).querySelectorAll('.vfy-quotes [data-side="copy"] .is-diff').length, 2);
  assert.equal(card(fEx).querySelectorAll('.sh-ssot-code-line.is-diff').length, 0);
  // A clipped Python preview counts Unicode code points and must never offer verified Copy.
  const preview = card(fByp).querySelector('[data-side="copy"]');
  assert.match(preview.textContent, /Quote may be cut/);
  assert.doesNotMatch(preview.textContent, /Verified/);
  assert.equal(preview.querySelector('button'), null);
  assert.ok(card(fByp).querySelector('[data-side="canonical"] button'), 'a full quote at the limit stays copyable');
  assert.equal(doc.querySelector('.sh-ssot-editor'), null);
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: text => copied.push(text) }, configurable: true });
  try {
    for (const btn of card(fDiv).querySelectorAll('.vfy-quotes button.btn-xs')) btn.click();
    await settle();
    assert.deepEqual(copied, [fDiv.canonical.quote, fDiv.copy.quote], 'Copy keeps source whitespace and excludes line numbers');
  } finally {
    delete w.navigator.clipboard;
  }

  // Editor maxLength reads canonical DASH_APP.filingLimits from panels/tests.js (E1).
  assert.deepEqual({ ...w.DASH_APP.filingLimits }, { title: 200, body: 2500, said: 300 });
  const prevTitleLimit = w.DASH_APP.filingLimits.title;
  try {
    w.DASH_APP.filingLimits.title = 240;
    doc.querySelector(`.sh-ssot-row[data-pair="${fDiv.pairId}"] [data-act="ssot-open"]`).click();
    assert.equal(doc.querySelector('[data-act="ssot-edit-title"]').maxLength, 240, 'title input follows DASH_APP.filingLimits.title');
  } finally {
    w.DASH_APP.filingLimits.title = prevTitleLimit;
  }

  // Edit the open spec and file with two-click confirmation.
  const titleIn = doc.querySelector('[data-act="ssot-edit-title"]');
  const prioSel = doc.querySelector('[data-act="ssot-edit-prio"]');
  const bodyIn = doc.querySelector('[data-act="ssot-edit-body"]');
  titleIn.value = 'Consolidate canonFn and copyFn'; titleIn.dispatchEvent(new w.Event('input'));
  prioSel.value = 'P0'; prioSel.dispatchEvent(new w.Event('change'));
  bodyIn.value = '## Cause\nDiverged.\n\n## Done when\n- One helper remains.'; bodyIn.dispatchEvent(new w.Event('input'));
  w.posts.splice(0);
  const queueBtn = doc.querySelector('[data-act="ssot-file-queue"]');
  queueBtn.click();
  assert.equal(w.posts.length, 0, 'first click only arms two-click spend confirmation');
  assert.match(queueBtn.textContent, /Click again/);
  queueBtn.click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', {
    action: 'ssot-file',
    args: [SSOT_RUN, '--cards', '1', '--prio', 'P0', '--queue', '--edit', '1', 'Consolidate canonFn and copyFn', '## Cause\nDiverged.\n\n## Done when\n- One helper remains.'],
    repo: 'sample',
  }]]);
  assert.deepEqual(rowPairs(), [fByp.pairId, fEx.pairId], 'filed finding leaves open list immediately');

  // Batch filing honours Priority edited in Review & edit card (E4) and handles 409 partial failure keeping stdout+stderr (E2):
  // set both remaining rows to P0 so they batch into one ssot-file request with --prio P0, Card 2 files and Card 3 fails.
  for (const pid of [fByp.pairId, fEx.pairId]) {
    doc.querySelector(`.sh-ssot-row[data-pair="${pid}"] [data-act="ssot-open"]`).click();
    const selP = doc.querySelector(`[data-pair="${pid}"] [data-act="ssot-edit-prio"]`);
    selP.value = 'P0'; selP.dispatchEvent(new w.Event('change'));
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${pid}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  const origReply = w.reply;
  w.reply = {
    status: 409,
    ok: false,
    text: () => Promise.resolve('Card 2, wave 2: https://github.com/example/sample/issues/95\nconveyor: card 3 failed\nconveyor: it and the cards after it were not filed'),
  };
  w.posts.splice(0);
  const batchBtn = doc.querySelector('[data-act="ssot-file-batch"]');
  assert.match(batchBtn.textContent, /File and queue 2/);
  batchBtn.click(); batchBtn.click();
  await settle(); await settle();
  w.reply = origReply;
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'ssot-file',
    args: [SSOT_RUN, '--cards', '2,3', '--batch', '--prio', 'P0', '--queue'],
    repo: 'sample',
  }]);
  assert.deepEqual(rowPairs(), [fEx.pairId], 'partial failure removes filed card 2 and keeps unfiled card 3');
  assert.equal(doc.querySelector('.sh-ssot-note'), null, 'legacy .sh-ssot-note is removed');
  assert.equal(doc.querySelector('[data-act="ssot-file-batch"]').textContent, 'Try the 1 again');
  assert.match(doc.querySelector('[data-act="ssot-file-batch"]').nextElementSibling?.textContent || '', /1 filed, 1 not filed/);
  const failedRow = doc.querySelector(`.sh-ssot-row[data-pair="${fEx.pairId}"]`);
  assert.equal(failedRow.classList.contains('is-bad'), true);
  assert.match(failedRow.querySelector('.af-state')?.textContent || '', /Not filed.*card 3 failed/);
  assert.equal(failedRow.querySelector('[data-act="ssot-check"]').checked, true);
  w.ACT_FEEDBACK.clear('ssot-file-batch:sample');

  // Dismiss as intentional with reason moves finding into the Dismissed tab; Restore returns it to open.
  const dismiss = card(fEx).querySelector('details');
  assert.equal(dismiss.open, false);
  dismiss.querySelector('summary').click();
  assert.equal(dismiss.open, true);
  const whyIn = doc.querySelector('[data-act="ssot-dismiss-why"]');
  whyIn.value = 'Intentional per-module copy'; whyIn.dispatchEvent(new w.Event('input'));
  w.posts.splice(0);
  doc.querySelector('[data-act="ssot-dismiss"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'ssot-dismiss', args: [fEx.pairId, '--why', 'Intentional per-module copy'], repo: 'sample' }]);
  const dismissed = doc.querySelector('.vfy-tabs button:last-child');
  assert.match(dismissed.textContent, /Dismissed \(2\)/);
  dismissed.click();
  const disFold = doc.querySelector('[data-fold="dismissed"]');
  disFold.querySelector(`.sh-ssot-fold-row[data-pair="${fEx.pairId}"] [data-act="ssot-restore"]`).click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'ssot-restore', args: [fEx.pairId], repo: 'sample' }]);
  doc.querySelector('.sh-pane-ssot .vfy-kpi').click();
  assert.deepEqual(rowPairs(), [fEx.pairId], 'Restored finding returns to open list');

  // Filed and landed tab displays Verified, Still present, and Could not verify statuses.
  doc.querySelector('.vfy-tabs button:nth-child(2)').click();
  const filedText = doc.querySelector('[data-fold="filed"]').textContent;
  assert.deepEqual(Array.from(doc.querySelectorAll('[data-fold="filed"] th'), th => th.textContent),
    ['Pair ID', 'Card', 'Issue', 'Verification', 'When']);
  const verified = doc.querySelector(`[data-fold="filed"] tbody tr[data-pair="${fVer.pairId}"]`);
  assert.equal(verified.cells[0].textContent, fVer.pairId);
  assert.match(verified.cells[3].textContent, /Verified/);
  assert.match(filedText, /Verified/);
  assert.match(filedText, /Still present/);
  assert.match(filedText, /Could not verify/);
});

// Bug it catches (#3672, #3691): zero self-heals blocked first-audit Run SSOT audit, raw 12-hex start/stop IDs leaked
// into UI.note or lingered after the run appeared, optional --area input was missing or bypassed validation, running
// audit omitted multi-wave progress, wiped previous results, or lacked Stop, or All projects exposed mutable controls.
test('SSOT Drift: zero-self-heals first audit, clean start/stop note, area scope, wave progress, Stop, and All projects read-only view', async () => {
  // 1. Zero self-heals first-audit state stays usable, validates optional area scope, sends ssot-audit on two-click
  // spend confirm, shows a clean start note (never bare 12-hex), and clears it once the snapshot reflects the run.
  const dZero = two();
  dZero.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: null, coverage: null, open: [], dismissed: [], filed: [] },
  }];
  const wZero = live({ query: '?tab=selfheals&view=ssot&project=sample' }, dZero);
  assert.match(wZero.document.querySelector('.sh-ssot .state-empty').textContent, /Run your first SSOT Drift audit/);
  const areaIn = wZero.document.querySelector('[data-act="ssot-area"]');
  const runBtn = wZero.document.querySelector('[data-act="ssot-run"]');
  assert.equal(areaIn.disabled, false, 'Area input is enabled at 0 self-heals');
  assert.equal(runBtn.disabled, false, 'Run SSOT audit is enabled at 0 self-heals');

  // Invalid area path is rejected client-side during preview without posting.
  areaIn.value = '../etc'; areaIn.dispatchEvent(new wZero.Event('input'));
  wZero.posts.splice(0);
  runBtn.click(); await settle(); await settle();
  assert.equal(wZero.posts.length, 0, 'invalid area path does not post ssot-audit');
  assert.equal(wZero.document.querySelector('.sh-ssot-note'), null, 'legacy .sh-ssot-note is removed');
  assert.match(wZero.document.querySelector('.sh-audit-confirm').textContent, /Preview failed:.*Area path/);
  runBtn.click(); await settle();
  assert.equal(wZero.posts.length, 0, 'retrying invalid preview never posts ssot-audit');

  // Blank area path posts backward-compatible args: []; bare 12-hex reply renders human start note.
  const origReplyZero = wZero.reply;
  const firstId = 'cdcdcdcdcdcd';
  wZero.reply = { ok: true, status: 200, text: () => Promise.resolve(firstId) };
  areaIn.value = ''; areaIn.dispatchEvent(new wZero.Event('input'));
  wZero.posts.splice(0);
  // Changing the area requires fresh confirmation, including after validation failed.
  wZero.document.querySelector('[data-act="ssot-run"]').click();
  await settle();
  assert.equal(wZero.posts.length, 0);
  wZero.document.querySelector('[data-act="ssot-run"]').click();
  await settle(); await settle();
  assert.deepEqual(wZero.posts.splice(0).map((p) => p.body), [{ action: 'ssot-audit', args: [], repo: 'sample' }]);
  assert.match(wZero.document.querySelector('[data-act="ssot-run"]').textContent, /Audit started/);
  assert.equal(wZero.document.querySelector('[data-act="ssot-run"]').nextElementSibling?.textContent, 'SSOT audit started.');
  assert.doesNotMatch(wZero.document.querySelector('[data-act="ssot-run"]').nextElementSibling?.textContent || '', new RegExp(firstId));

  // Stale snapshot (run still null) preserves the transient start feedback until the started run appears.
  snap(wZero, dZero);
  assert.equal(wZero.document.querySelector('[data-act="ssot-run"]').nextElementSibling?.textContent, 'SSOT audit started.');

  // Only a matching result unlocks the next start.
  const finished = structuredClone(dZero);
  finished.panels.declined.data.heals[0].ssot.run = { id: firstId, state: 'done' };
  snap(wZero, finished);
  assert.equal(wZero.document.querySelector('.sh-audit-wait'), null, 'finished run resolves the wait');
  assert.equal(wZero.document.querySelector('[data-act="ssot-run"]').disabled, false);
  wZero.reply = { ok: true, status: 200, text: () => Promise.resolve(SSOT_RUN) };
  // Populated valid area path posts ['--area', area].
  const nextArea = wZero.document.querySelector('[data-act="ssot-area"]');
  nextArea.value = 'src/api'; nextArea.dispatchEvent(new wZero.Event('input'));
  wZero.posts.splice(0);
  wZero.document.querySelector('[data-act="ssot-run"]').click();
  await settle();
  assert.equal(wZero.posts.length, 0, 'Run SSOT audit requires second click');
  const armed = wZero.document.querySelector('[data-act="ssot-run"]');
  assert.match(armed.closest('.vfy-scanbar').querySelector('.sh-audit-confirm').textContent, /src\/api/);
  wZero.document.querySelector('[data-act="ssot-run"]').click();
  await settle(); await settle();
  assert.deepEqual(wZero.posts.splice(0).map((p) => p.body), [{ action: 'ssot-audit', args: ['--area', 'src/api'], repo: 'sample' }]);
  assert.equal(wZero.document.querySelector('[data-act="ssot-run"]').nextElementSibling?.textContent, 'SSOT audit started.');

  // 2. Queued audit clears the transient start note, disables area input, shows Queued chips (E5), and ignores previous coverage.
  const prevF = SSOT_FINDING('diverged-contract:8888888888888888', 'Diverged');
  const prevCov = { scannedFiles: 42, skipped: {}, candidateGroupsTotal: 12, includedGroups: 6, truncated: false, truncationReason: null };
  const dQueued = two();
  dQueued.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: { id: SSOT_RUN, state: 'queued', start: new Date(T0 - MIN).toISOString(), end: null, commit: SSOT_SHA, model: 'claude-opus-4-6', coverage: null, cards: [], skipped: [], filed: {} },
      coverage: prevCov, open: [prevF], dismissed: [], filed: [],
    },
  }];
  snap(wZero, dQueued);
  assert.equal(wZero.ACT_FEEDBACK.stateOf('ssot-audit:sample:start'), null, 'transient start feedback clears once run appears');
  assert.equal(wZero.document.querySelector('[data-act="ssot-stop"]').textContent, 'Stop audit', 'start ok feedback does not overwrite Stop audit');
  assert.equal(wZero.document.querySelector('[data-act="ssot-area"]').disabled, true, 'area input disabled while audit is queued');
  assert.equal(wZero.document.querySelector('#subribbon [data-sub="audits"] .sub-count').textContent, 'LIVE');
  assert.equal(wZero.document.querySelector('.sh-audits-hub [data-audit="ssot"] .chip').textContent, 'LIVE');
  assert.equal(wZero.document.querySelector('.sh-ssot-top .sh-ssot-meta'), null, 'the top bar must not repeat the live status and SHA');
  assert.equal(wZero.document.querySelector('.sh-ssot-running .sh-sub').textContent, 'Audit progress');
  assert.match(wZero.document.querySelector('.sh-ssot-running .sh-chk-head .chip-quiet').textContent, /^Queued/);
  assert.equal(wZero.document.querySelector('.sh-ssot-running [role="progressbar"]').getAttribute('aria-valuenow'), null);

  // 3. Running audit during pre-scan (run.coverage null) ignores previous audit's ssot.coverage (E3); once run.coverage
  // arrives, Step 1 marks Scanned with the active run's counts and Step 2 marks Running (and shows multi-wave progress).
  const dPre = two();
  dPre.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: { id: SSOT_RUN, state: 'running', start: new Date(T0 - MIN).toISOString(), end: null, commit: SSOT_SHA, model: 'claude-opus-4-6', coverage: null, cards: [], skipped: [], filed: {} },
      coverage: prevCov, open: [prevF], dismissed: [], filed: [],
    },
  }];
  snap(wZero, dPre);
  assert.equal(wZero.document.querySelector('.sh-ssot-running [role="progressbar"]').getAttribute('aria-valuenow'), null);
  assert.match(wZero.document.querySelector('.sh-ssot-running [data-step="scan"] .chip').textContent, /^Running$/);
  assert.match(wZero.document.querySelector('.sh-ssot-running [data-step="judge"] .chip').textContent, /^Waiting$/);

  const dRun = two();
  dRun.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: {
        id: SSOT_RUN, state: 'running', start: new Date(T0 - MIN).toISOString(), end: null, commit: SSOT_SHA, model: 'claude-opus-4-6',
        coverage: { scannedFiles: 18, skipped: {}, candidateGroupsTotal: 4, includedGroups: 4, truncated: false, truncationReason: null },
        cards: [], skipped: [], filed: {},
      },
      coverage: prevCov, open: [prevF], dismissed: [], filed: [],
    },
  }];
  snap(wZero, dRun);
  assert.equal(wZero.document.querySelectorAll('.sh-ssot-running .sh-chk-step').length, 3);
  assert.equal(wZero.document.querySelector('.sh-ssot-running [role="progressbar"]').getAttribute('aria-valuenow'), null);
  assert.match(wZero.document.querySelector('.sh-ssot-running [data-step="scan"]').textContent, /Scanned.*Scanned 18 files/);
  assert.match(wZero.document.querySelector('.sh-ssot-running [data-step="judge"] .chip').textContent, /^Running$/);
  assert.equal(wZero.document.querySelectorAll('.sh-ssot-rows > li.sh-ssot-row').length, 1, 'previous results preserved while running');

  // A partially decided wave shows the pair fraction, even when the group has several pairs.
  const dWave = two();
  dWave.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: {
        id: SSOT_RUN, state: 'running', start: new Date(T0 - MIN).toISOString(), end: null, commit: SSOT_SHA, model: 'claude-opus-4-6',
        batch: 2, batches: 3,
        coverage: { scannedFiles: 18, skipped: {}, candidateGroupsTotal: 9, handledGroups: 1, includedGroups: 8, reviewedGroups: 1,
          remainingGroups: 7, submittedPairs: 6, reviewedPairs: 3, remainingPairs: 9, truncated: false, truncationReason: null },
        cards: [], skipped: [], filed: {},
      },
      coverage: prevCov, open: [prevF], dismissed: [], filed: [],
    },
  }];
  snap(wZero, dWave);
  assert.match(wZero.document.querySelector('.sh-ssot-running [data-step="judge"]').textContent, /Reviewing wave 2 of 3…/);
  assert.equal(wZero.document.querySelector('.sh-ssot-running [role="progressbar"]').getAttribute('aria-valuenow'), '25');
  assert.equal(wZero.document.querySelector('.audit-coverage-line').textContent, 'Reviewed 3 of 12 pairs. 9 remaining.');
  assert.doesNotMatch(wZero.document.querySelector('.audit-coverage').textContent, /Wave 2 of 3|18 files scanned/);
  snap(wZero, dPre);
  const preCov = wZero.document.querySelector('.audit-coverage');
  assert.match(preCov.querySelector('.audit-coverage-line').textContent, /Reviewed 3 of 12 pairs\. 9 remaining\./);
  assert.doesNotMatch(preCov.textContent, /Wave 2 of 3|18 files scanned/);
  assert.match(preCov.querySelector('.audit-coverage-details').textContent, /Already handled1.*Submitted this run6/s);

  const stopBtn = wZero.document.querySelector('[data-act="ssot-stop"]');
  wZero.posts.splice(0);
  stopBtn.click();
  assert.equal(wZero.posts.length, 0, 'Stop audit requires second click');
  stopBtn.click();
  await settle(); await settle();
  wZero.reply = origReplyZero;
  assert.deepEqual(wZero.posts.splice(0).map((p) => p.body), [{ action: 'ssot-audit-stop', args: [SSOT_RUN], repo: 'sample' }]);
  assert.match(wZero.document.querySelector('[data-act="ssot-stop"]').textContent, /Stopping/);
  assert.equal(wZero.document.querySelector('[data-act="ssot-stop"]').disabled, true);
  snap(wZero, {
    ...dPre,
    panels: {
      ...dPre.panels,
      declined: {
        ...dPre.panels.declined,
        data: {
          ...dPre.panels.declined.data,
          heals: [{
            ...LIST('sample', 30, []),
            ssot: { run: { id: SSOT_RUN, state: 'stopped', start: new Date(T0 - MIN).toISOString(), end: new Date(T0).toISOString(), commit: SSOT_SHA }, coverage: prevCov, open: [prevF], dismissed: [], filed: [] },
          }],
        },
      },
    },
  });
  assert.equal(wZero.document.querySelector('[data-act="ssot-stop"]'), null);
  assert.match(wZero.document.querySelector('.sh-ssot-meta').textContent, /Stopped/);

  // 4. All projects renders a read-only grouped view (including Queued chip) with disabled area input and Run button.
  const dAll = two();
  dAll.panels.declined.data.heals = [
    { ...LIST('sample', 30, []), ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA }, coverage: null, open: [prevF], dismissed: [], filed: [] } },
    { ...LIST('widgetshop', 30, []), ssot: { run: { id: SSOT_RUN, state: 'queued', commit: SSOT_SHA }, coverage: null, open: [], dismissed: [], filed: [] } },
  ];
  const wAll = v2({ query: '?tab=selfheals&view=ssot' });
  deliver(wAll, dAll);
  const allDoc = wAll.document;
  assert.equal(allDoc.querySelectorAll('.sh-ssot-group').length, 2);
  assert.match(allDoc.querySelector('.sh-ssot-group[data-repo="widgetshop"] .sh-section-head').textContent, /Queued/);
  assert.equal(allDoc.querySelector('[data-act="ssot-area"]').disabled, true);
  assert.equal(allDoc.querySelector('[data-act="ssot-run"]').disabled, true);
  assert.equal(allDoc.querySelector('[data-act="ssot-check"]'), null, 'All projects is read-only (no checkboxes)');
  assert.equal(allDoc.querySelector('.sh-ssot-pick-bar'), null, 'All projects is read-only (no Select all bar)');
  assert.equal(allDoc.querySelector('[data-act="ssot-pick-all"]'), null, 'All projects is read-only (no Select all checkbox)');
  assert.equal(allDoc.querySelector('.sh-ssot-editor'), null, 'All projects is read-only (no inline card editor)');

  // One loaded project must not hide the missing previews of another project.
  const mixed = structuredClone(dAll);
  const [loaded, failed] = mixed.panels.declined.data.heals;
  Object.assign(loaded.ssot, { findingsRev: 'one', openTotal: 205 });
  Object.assign(failed.ssot, { findingsRev: 'two', open: [prevF], openTotal: 6 });
  wAll.fetch = async url => new URL(url, wAll.location.href).searchParams.get('repo') === loaded.repo
    ? { ok: true, json: async () => ({ page: 1, rows: [prevF], total: 1, totals: { open: 205, filed: 0, dismissed: 0 } }) }
    : { ok: false, text: async () => 'offline' };
  next(wAll, mixed);
  await settle();
  assert.match(allDoc.querySelector('.sh-pane-ssot .vfy-tabs').textContent, /206 of 211/);
  assert.match(allDoc.querySelector('.sh-pane-ssot .vfy-kpis').textContent, /206 of 211/);
});

// Bug it catches (#3693): SSOT Drift lacked a tri-state Select all control above open findings, morph() dropped
// checkbox indeterminate state on redraw, condition filtering leaked hidden findings into Select all or kept the bar
// visible at 0 matches, or Select all / Clear stayed enabled while UI.busy was true during batch filing.
test('SSOT Drift: Select all tri-state bar, condition scoping, zero-match hide, Clear, and busy disable', async () => {
  const fDiv1 = SSOT_FINDING('diverged-contract:1111111111111111', 'Diverged', { cardN: 1 });
  const fDiv2 = SSOT_FINDING('diverged-contract:2222222222222222', 'Diverged', { cardN: 2 });
  const fByp = SSOT_FINDING('wrapper-bypass:3333333333333333', 'Bypass', { cardN: 3, kind: 'Wrapper' });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: { id: SSOT_RUN, state: 'done', start: new Date(T0 - 2 * MIN).toISOString(), end: new Date(T0 - MIN).toISOString(), commit: SSOT_SHA, cards: [], skipped: [], filed: {} },
      coverage: null, open: [fDiv1, fDiv2, fByp], dismissed: [], filed: [],
    },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  const pickBar = () => doc.querySelector('.sh-ssot-pick-bar');
  const pickAll = () => doc.querySelector('[data-act="ssot-pick-all"]');
  const pickClear = () => doc.querySelector('[data-act="ssot-pick-clear"]');
  const rowChecks = () => Array.from(doc.querySelectorAll('.sh-ssot-rows [data-act="ssot-check"]'));

  // 1. Selection bar renders above rows with Select all visible (3), disabled Clear, and no 400-wave button.
  assert.ok(pickBar(), 'Select all bar renders above open findings');
  assert.equal(pickBar().nextElementSibling, doc.querySelector('.sh-ssot-rows'), 'Select all bar sits directly above rows');
  assert.equal(pickBar().querySelector('.sh-pick').textContent, 'Select all visible (3)');
  assert.equal(pickBar().querySelector('[data-act="pick-400"]'), null, 'SSOT Drift omits 400-item wave button');
  assert.equal(pickAll().checked, false);
  assert.equal(pickAll().indeterminate, false);
  assert.equal(pickAll().disabled, false);
  assert.equal(pickClear().disabled, true);
  assert.equal(doc.querySelector('[data-act="ssot-file-batch"]'), null);

  // Search redraws must rebind Invert and Expand to the new visible IDs.
  const search = doc.querySelector('.sh-ssot-filters input');
  search.value = fDiv1.pairId;
  search.dispatchEvent(new w.Event('input'));
  assert.equal(rowChecks().length, 1);
  pickBar().querySelector('.vfy-utility button').click();
  assert.equal(doc.querySelectorAll('.sh-ssot-editor').length, 1);
  pickBar().querySelector('.vfy-utility button').click();
  assert.equal(doc.querySelectorAll('.sh-ssot-editor').length, 0);
  // Replacing the toolbar loses keyboard focus. Retaining stale checks breaks repeated Invert.
  const invert = pickBar().querySelector('button');
  invert.focus();
  invert.click();
  assert.equal(doc.activeElement, invert);
  invert.click();
  assert.equal(rowChecks()[0].checked, false);
  invert.click();
  assert.equal(doc.querySelector('.vfy-dock .sh-bar-n').textContent, '1 selected');
  assert.ok(doc.querySelector('.tests-has-selbar > .vfy-dock'), 'reserve scrolling room for Dismiss above the fixed dock');
  doc.querySelector('.sh-ssot-filters button:last-child').click();
  assert.deepEqual(rowChecks().map(cb => cb.checked), [false, false, false], 'Reset clears the filtered selection');

  // 2. Select all visible (3) checks every shown finding, enables File 3 selected cards + Clear, and toggles back off cleanly.
  pickAll().focus();
  pickAll().click();
  assert.equal(doc.activeElement, pickAll(), 'Select all visible keeps keyboard focus');
  assert.deepEqual(rowChecks().map((cb) => cb.checked), [true, true, true]);
  assert.equal(pickAll().checked, true);
  assert.equal(pickAll().indeterminate, false);
  assert.equal(pickClear().disabled, false);
  assert.match(doc.querySelector('[data-act="ssot-file-batch"]').textContent, /File and queue 3/);
  assert.equal(doc.querySelector('[data-act="ssot-file-batch"]').disabled, false);

  pickAll().click();
  assert.deepEqual(rowChecks().map((cb) => cb.checked), [false, false, false]);
  assert.equal(pickAll().checked, false);
  assert.equal(pickAll().indeterminate, false);
  assert.equal(pickClear().disabled, true);
  assert.equal(doc.querySelector('.sh-ssot-bar'), null);

  // 3. Partial selection sets indeterminate in place; clicking Select all checks all shown and clears indeterminate.
  const firstCb = doc.querySelector(`.sh-ssot-row[data-pair="${fDiv1.pairId}"] [data-act="ssot-check"]`);
  firstCb.click();
  assert.equal(pickAll().checked, false);
  assert.equal(pickAll().indeterminate, true, 'partial selection sets indeterminate on Select all checkbox');
  assert.equal(pickClear().disabled, false);
  assert.equal(doc.querySelector('.sh-ssot-bar .sh-bar-n').textContent, '1 selected');

  pickAll().click();
  assert.deepEqual(rowChecks().map((cb) => cb.checked), [true, true, true]);
  assert.equal(pickAll().checked, true);
  assert.equal(pickAll().indeterminate, false);
  pickAll().click();
  assert.equal(doc.querySelector('.sh-ssot-bar'), null);

  // 4. Condition filtering scopes Select all visible (N) to shown rows, clears off-filter selections, and hides at 0 matches.
  doc.querySelector('.sh-ssot-filters [data-cond="Diverged"]').click();
  assert.equal(pickBar().querySelector('.sh-pick').textContent, 'Select all visible (2)');
  pickAll().click();
  assert.equal(doc.querySelector('.sh-ssot-bar .sh-bar-n').textContent, '2 selected');
  assert.equal(pickAll().checked, true);

  doc.querySelector('.sh-ssot-filters [data-cond="Bypass"]').click();
  assert.equal(pickBar().querySelector('.sh-pick').textContent, 'Select all visible (1)');
  assert.equal(pickAll().checked, false);
  assert.equal(pickAll().indeterminate, false);
  assert.equal(pickClear().disabled, true, 'Off-filter findings must leave the selection');
  pickAll().click();
  assert.equal(doc.querySelector('.sh-ssot-bar .sh-bar-n').textContent, '1 selected', 'Select all selects only shown rows');
  assert.equal(pickAll().checked, true);
  pickAll().click();
  assert.equal(doc.querySelector('.sh-ssot-bar'), null, 'no hidden selection remains');
  assert.equal(pickAll().checked, false);

  // Zero rows match Exact copy -> selection bar is omitted so hidden findings cannot be toggled.
  doc.querySelector('.sh-ssot-filters [data-cond="Exact copy"]').click();
  assert.equal(pickBar(), null, 'Select all bar is omitted when condition filter matches 0 rows');
  assert.equal(pickAll(), null);
  assert.equal(doc.querySelector('.sh-ssot-bar'), null);

  doc.querySelector('.sh-ssot-filters [data-cond="Bypass"]').click();
  pickAll().click();
  pickClear().click();
  assert.equal(doc.querySelector('.sh-ssot-bar'), null, 'Clear removes the visible selection');
  assert.equal(pickClear().disabled, true);
  doc.querySelector('.sh-ssot-filters [data-cond="all"]').click();
  assert.deepEqual(rowChecks().map((cb) => cb.checked), [false, false, false]);

  // 5. While UI.busy is true (batch filing in flight), Select all and Clear are disabled, then re-enable after settlement.
  pickAll().click();
  let finishReply;
  const replyText = new Promise((resolve) => { finishReply = resolve; });
  const origReply = w.reply;
  try {
    w.reply = { ok: false, status: 409, text: () => replyText };
    const batchBtn = doc.querySelector('[data-act="ssot-file-batch"]');
    batchBtn.click(); batchBtn.click();
    assert.equal(pickAll().disabled, true, 'Select all is disabled while batch filing is in flight');
    assert.equal(pickClear().disabled, true, 'Clear is disabled while batch filing is in flight');
    finishReply('conveyor: temporary error');
    await settle(); await settle();
  } finally {
    w.reply = origReply;
  }
  assert.equal(pickAll().disabled, false, 'Select all re-enables once busy clears');
  assert.equal(pickClear().disabled, false, 'Clear re-enables once busy clears');
});

// Bug it catches (#3694): multi-selecting SSOT Drift findings did not label the button for batch filing, omitted --batch
// on ssot-file, or failed to mark all bundled findings Filed from Batch <k> (cards <n1,n2,...>): <ref>; or 1-card
// selection / detail panel File held mistakenly passed --batch.
test('SSOT Drift: multi-select files with --batch and marks bundled findings filed; single-card selection and detail panel stay single-card', async () => {
  const f1 = SSOT_FINDING('diverged-contract:1111111111111111', 'Diverged', { cardN: 1 });
  const f2 = SSOT_FINDING('diverged-contract:2222222222222222', 'Diverged', { cardN: 2 });
  const f3 = SSOT_FINDING('wrapper-bypass:3333333333333333', 'Bypass', { cardN: 3, kind: 'Wrapper' });
  const f4 = SSOT_FINDING('duplicate-helper:4444444444444444', 'Exact copy', { cardN: 4 });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: {
      run: { id: SSOT_RUN, state: 'done', start: new Date(T0 - 2 * MIN).toISOString(), end: new Date(T0 - MIN).toISOString(), commit: SSOT_SHA, cards: [], skipped: [], filed: {} },
      coverage: null, open: [f1, f2, f3, f4], dismissed: [], filed: [],
    },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  const rowPairs = () => Array.from(doc.querySelectorAll('.sh-ssot-rows > li.sh-ssot-row'), (li) => li.dataset.pair);

  // 1. Selecting 1 finding keeps "File and queue 1" and posts ssot-file without --batch.
  const cb3 = doc.querySelector(`.sh-ssot-row[data-pair="${f3.pairId}"] [data-act="ssot-check"]`);
  cb3.checked = true; cb3.dispatchEvent(new w.Event('change'));
  const oneBtn = doc.querySelector('[data-act="ssot-file-batch"]');
  assert.equal(oneBtn.textContent, 'File and queue 1');
  w.posts.splice(0);
  oneBtn.click();
  assert.equal(oneBtn.textContent, 'Click again to confirm · File and queue 1');
  const origReply = w.reply;
  try {
    w.reply = { ok: true, status: 200, text: () => Promise.resolve('Card 3, wave 2: https://github.com/example/sample/issues/41') };
    oneBtn.click();
    await settle(); await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
      action: 'ssot-file',
      args: [SSOT_RUN, '--cards', '3', '--prio', 'P2', '--queue'],
      repo: 'sample',
    }]);
    assert.deepEqual(rowPairs(), [f1.pairId, f2.pairId, f4.pairId]);

    // 2. Selecting 2 findings labels "File and queue 2", posts --batch, and marks both findings Filed with #42.
    for (const pid of [f1.pairId, f2.pairId]) {
      const cb = doc.querySelector(`.sh-ssot-row[data-pair="${pid}"] [data-act="ssot-check"]`);
      cb.checked = true; cb.dispatchEvent(new w.Event('change'));
    }
    const batchBtn = doc.querySelector('[data-act="ssot-file-batch"]');
    assert.equal(batchBtn.textContent, 'File and queue 2');
    w.posts.splice(0);
    batchBtn.click();
    assert.equal(batchBtn.textContent, 'Click again to confirm · File and queue 2');
    w.reply = { ok: true, status: 200, text: () => Promise.resolve('Batch 1 (cards 1,2): #42') };
    batchBtn.click();
    await settle(); await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
      action: 'ssot-file',
      args: [SSOT_RUN, '--cards', '1,2', '--batch', '--prio', 'P1', '--queue'],
      repo: 'sample',
    }]);
    assert.deepEqual(rowPairs(), [f4.pairId], 'both bundled findings leave open list immediately');
    doc.querySelector('.sh-pane-ssot .vfy-kpi:nth-child(2)').click();
    const filedRows = Array.from(doc.querySelectorAll('[data-fold="filed"] .sh-ssot-fold-row'));
    assert.equal(filedRows.length, 3);
    for (const pid of [f1.pairId, f2.pairId]) {
      const row = doc.querySelector(`[data-fold="filed"] .sh-ssot-fold-row[data-pair="${pid}"]`);
      assert.ok(row, `${pid} moved into Filed and landed tab`);
      assert.match(row.textContent, /#42/, `${pid} points to batch issue #42`);
    }

    // 3. Single-finding detail panel File held posts without --batch.
    doc.querySelector('.vfy-tabs button').click();
    doc.querySelector(`.sh-ssot-row[data-pair="${f4.pairId}"] [data-act="ssot-open"]`).click();
    const heldBtn = doc.querySelector('[data-act="ssot-file-held"]');
    w.posts.splice(0);
    w.reply = { ok: true, status: 200, text: () => Promise.resolve('Card 4, wave 3: https://github.com/example/sample/issues/43') };
    heldBtn.click(); heldBtn.click();
    await settle(); await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
      action: 'ssot-file',
      args: [SSOT_RUN, '--cards', '4', '--prio', 'P3', '--held'],
      repo: 'sample',
    }]);
    assert.deepEqual(rowPairs(), []);
  } finally {
    w.reply = origReply;
  }
});

// Bug it catches (D3, D4): single-request code audit batch showed no unnumbered ring or ignored run.filed[cardN] /
// data.filed marks, or Retry re-sent already-filed items.
test('Code audit batch uses snapshot marks for single request, retries only failed items, and keeps toast results', async () => {
  const f1 = SSOT_FINDING('diverged-contract:1010101010101010', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:2020202020202020', 'Diverged', { cardN: 2, scanId: SSOT_RUN });
  const f3 = SSOT_FINDING('diverged-contract:3030303030303030', 'Diverged', { cardN: 3, scanId: SSOT_RUN });
  const makeSnap = (open, filed = [], runFiled = {}) => {
    const d = two();
    d.panels.declined.data.heals = [{
      ...LIST('sample', 30, []),
      ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: runFiled, cards: [] }, coverage: null, open, dismissed: [], filed },
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, makeSnap([f1, f2, f3]));
  const doc = w.document;
  for (const f of [f1, f2, f3]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  batchBtn().click(); await settle(); batchBtn().click(); await settle();
  assert.equal(batchBtn().textContent, 'Filing', 'unnumbered ring when snapshot marks confirm 0 items');
  assert.equal(batchBtn().querySelector('.af-fill'), null, 'no fill bar before marks arrive');
  assert.equal(doc.querySelector('.sh-ssot-note'), null, 'no legacy .sh-ssot-note');

  // Snapshot mark on run.filed[cardN] (1) and data.filed[] (2) advances the count to 2 of 3.
  snap(w, makeSnap([f1, f2, f3], [{ pairId: f2.pairId, status: 'Filed', filedIssue: 201 }], { 1: '#201' }));
  await settle();
  assert.equal(batchBtn().textContent, 'Filing 2 of 3');
  assert.ok(batchBtn().querySelector('.af-fill'), 'fill bar appears once snapshot marks confirm items');

  // Partial failure: cards 1 and 2 filed, card 3 failed; Retry sends only card 3.
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve('Batch 1 (cards 1,2): #201\nconveyor: card 3 failed') });
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try the 1 again');
  assert.equal(batchBtn().nextElementSibling?.textContent, '2 filed, 1 not filed');
  assert.match(doc.querySelector(`.sh-ssot-row[data-pair="${f3.pairId}"] .af-state`)?.textContent || '', /Not filed.*card 3 failed/);

  const restoreProgress = stubAuditProgress(w, () => Promise.resolve({
    ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 1: '#201', 2: '#201' } } }),
  }));
  try {
    w.posts.splice(0);
    w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 3, wave 1: #202') }) };
    batchBtn().click(); await settle(); await settle();
    assert.deepEqual(w.posts.map((p) => p.body), [{
      action: 'ssot-file', args: [SSOT_RUN, '--cards', '3', '--prio', 'P1', '--queue'], repo: 'sample',
    }]);
    // #4968 E3: retry preserves the 2 cards confirmed before the partial failure in the receipt without repeating them in the toast.
    const toast = doc.querySelector('#toast-stack .toast.ok')?.textContent || '';
    assert.match(toast, /3 findings filed in 2 cards · 2 issues/);
    assert.doesNotMatch(toast, /#201|#202/);
    assert.deepEqual(
      Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt-card'), (el) => el.textContent),
      ['#2012 findingsQueued', '#2021 findingQueued'],
    );
  } finally {
    restoreProgress();
  }
});

// Bug it catches (D3, D4): multi-group code audit batch counted requests instead of items and retried already-filed groups;
// queueWarn lost its warn toast after the editor closed; Dismiss/Restore showed no toast after moving rows.
test('Code audit multi-group batch counts items as replies arrive, retries failed/unsent items, and keeps queueWarn/Dismiss/Restore toasts', async () => {
  const f1 = SSOT_FINDING('diverged-contract:4040404040404040', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('wrapper-bypass:5050505050505050', 'Bypass', { cardN: 2, scanId: SSOT_RUN });
  const f3 = SSOT_FINDING('duplicate-helper:6060606060606060', 'Exact copy', { cardN: 3, scanId: SSOT_RUN });
  const f4 = SSOT_FINDING('duplicate-helper:7070707070707070', 'Exact copy', { cardN: 4, scanId: SSOT_RUN });
  const f5 = SSOT_FINDING('diverged-contract:8080808080808080', 'Diverged', { cardN: 5, scanId: SSOT_RUN });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [f1, f2, f3, f4, f5], dismissed: [], filed: [] },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  for (const f of [f1, f2, f3]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  let g1, g2;
  w.replies = { control: new Promise((r) => { g1 = r; }) };
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  batchBtn().click(); await settle(); batchBtn().click(); await settle();
  // #4968: split batches report active group and confirmed count rather than speculative done + 1.
  assert.equal(batchBtn().textContent, 'Filing · group 1 of 3');
  w.replies = { control: new Promise((r) => { g2 = r; }) };
  g1({ ok: true, status: 200, text: () => Promise.resolve('Card 1, wave 1: #301') });
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Filing 1 of 3 · group 2 of 3');
  g2({ ok: false, status: 500, text: () => Promise.resolve('rate limit') });
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try the 2 again');
  assert.equal(batchBtn().nextElementSibling?.textContent, '1 filed, 1 not filed, 1 not sent');
  assert.match(doc.querySelector(`.sh-ssot-row[data-pair="${f2.pairId}"] .af-state`)?.textContent || '', /Not filed.*rate limit/);
  assert.match(doc.querySelector(`.sh-ssot-row[data-pair="${f3.pairId}"] .af-state`)?.textContent || '', /Not sent/);

  const restoreProgress = stubAuditProgress(w, () => Promise.resolve({
    ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 1: '#301' } } }),
  }));
  try {
    w.posts.splice(0);
    w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 2, wave 1: #302') }) };
    batchBtn().click(); await settle(); await settle(); await settle();
    assert.deepEqual(w.posts.map((p) => p.body.args), [
      [SSOT_RUN, '--cards', '2', '--prio', 'P2', '--queue'],
      [SSOT_RUN, '--cards', '3', '--prio', 'P3', '--queue'],
    ]);
  } finally {
    restoreProgress();
  }

  // Single-card File & queue with queueWarn shows warn toast after editor closes.
  doc.querySelector(`.sh-ssot-row[data-pair="${f4.pairId}"] [data-act="ssot-open"]`).click();
  w.replies = { control: Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('Card 4, wave 1: #304\nconveyor: #304 is filed, but could not be queued') }) };
  const qBtn = doc.querySelector('[data-act="ssot-file-queue"]');
  qBtn.click(); qBtn.click();
  await settle(); await settle();
  assert.match(doc.querySelector('#toast-stack .toast.warn')?.textContent || '', /Filed, not queued.*could not be queued/);

  // Dismiss and Restore show ok toasts with the host response after the row moves between tabs.
  const row5 = doc.querySelector(`.sh-ssot-row[data-pair="${f5.pairId}"]`);
  const dismissBox = row5.querySelector('details.vfy-drawer');
  dismissBox.querySelector('summary').click();
  const whyIn = dismissBox.querySelector('[data-act="ssot-dismiss-why"]');
  whyIn.value = 'Intentional copy'; whyIn.dispatchEvent(new w.Event('input'));
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('dismissed pair saved') }) };
  dismissBox.querySelector('[data-act="ssot-dismiss"]').click();
  await settle(); await settle();
  assert.ok(Array.from(doc.querySelectorAll('#toast-stack .toast.ok')).some((el) => /Dismissed.*dismissed pair saved/.test(el.textContent || '')), 'Dismiss shows ok toast with host text');

  doc.querySelector('.vfy-tabs button:last-child').click();
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('restored pair saved') }) };
  doc.querySelector(`.sh-ssot-fold-row[data-pair="${f5.pairId}"] [data-act="ssot-restore"]`).click();
  await settle(); await settle();
  assert.ok(Array.from(doc.querySelectorAll('#toast-stack .toast.ok')).some((el) => /Restored.*restored pair saved/.test(el.textContent || '')), 'Restore shows ok toast with host text');
});

// Bug it catches (E1): code audit actions set multiRepo: true with repo-less data-focus values, so switching Show to
// another project or All projects painted the first project's Try again state onto another project's buttons.
test('Code audit feedback stays scoped to its project across project switches and All projects', async () => {
  const fA = SSOT_FINDING('diverged-contract:a1a1a1a1a1a1a1a1', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const fB = SSOT_FINDING('diverged-contract:b2b2b2b2b2b2b2b2', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const d = two();
  d.panels.declined.data.heals = [
    { ...LIST('sample', 30, []), ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [fA], dismissed: [], filed: [] } },
    { ...LIST('widgetshop', 30, []), ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [fB], dismissed: [], filed: [] } },
  ];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  const runBtn = () => doc.querySelector('.sh-ssot-run-btn');
  w.replies = { control: Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('sample busy') }) };
  runBtn().click(); await settle(); runBtn().click();
  await settle(); await settle();
  assert.equal(runBtn().textContent, 'Try again');

  const cbA = doc.querySelector(`.sh-ssot-row[data-pair="${fA.pairId}"] [data-act="ssot-check"]`);
  cbA.checked = true; cbA.dispatchEvent(new w.Event('change'));
  w.replies = { control: Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('sample batch fail') }) };
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try again');

  w.history.pushState({}, '', '?tab=selfheals&view=ssot&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.equal(runBtn().textContent, 'Run SSOT Drift audit', 'widgetshop Run button is not overwritten by sample refusal');
  assert.equal(runBtn().dataset.focus, 'ssot-run:widgetshop');
  const cbB = doc.querySelector(`.sh-ssot-row[data-pair="${fB.pairId}"] [data-act="ssot-check"]`);
  cbB.checked = true; cbB.dispatchEvent(new w.Event('change'));
  assert.equal(batchBtn().textContent, 'File and queue 1', 'widgetshop batch button is not overwritten by sample refusal');
  assert.equal(batchBtn().dataset.focus, 'ssot-file-batch:widgetshop');

  w.history.pushState({}, '', '?tab=selfheals&view=ssot');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.equal(runBtn().textContent, 'Run SSOT Drift audit', 'All projects read-only Run button is not overwritten');
  assert.equal(runBtn().disabled, true);
  assert.equal(runBtn().dataset.focus, 'ssot-run:all');

  // F1: switching directly between two projects with completed receipts must not leave Dismiss bound to the first project.
  w.history.pushState({}, '', '?tab=selfheals&view=ssot&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  const cbB2 = doc.querySelector(`.sh-ssot-row[data-pair="${fB.pairId}"] [data-act="ssot-check"]`);
  cbB2.checked = true; cbB2.dispatchEvent(new w.Event('change'));
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 1, wave 1: #201') }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.ok(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt'), 'widgetshop receipt shown');
  w.history.pushState({}, '', '?tab=selfheals&view=ssot&project=sample');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  const sampleClose = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt-close');
  assert.ok(sampleClose, 'sample receipt shown');
  sampleClose.click();
  await settle();
  assert.equal(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt'), null, 'Dismiss closes sample receipt');
  w.history.pushState({}, '', '?tab=selfheals&view=ssot&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.ok(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt'), 'widgetshop receipt stays open after dismissing sample');
});

// Bug it catches (E2): Stop audit shared data-focus with Run audit, so a refused Stop left Try again on Run audit
// after the run finished and re-posted ssot-audit-stop instead of starting a new audit.
test('Code audit Stop refusal does not overwrite Run button when the run ends', async () => {
  const makeSnap = (state) => {
    const d = two();
    d.panels.declined.data.heals = [{
      ...LIST('sample', 30, []),
      ssot: { run: { id: SSOT_RUN, state, start: new Date(T0 - MIN).toISOString(), end: state === 'done' ? new Date(T0).toISOString() : undefined, commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [], dismissed: [], filed: [] },
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, makeSnap('running'));
  const doc = w.document;
  const runBtn = () => doc.querySelector('.sh-ssot-run-btn');
  assert.equal(runBtn().dataset.focus, `ssot-stop:sample:${SSOT_RUN}`);
  w.replies = { control: Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('already finished') }) };
  runBtn().click(); runBtn().click();
  await settle(); await settle();
  assert.equal(runBtn().textContent, 'Try again');
  assert.match(runBtn().nextElementSibling?.textContent || '', /Not stopped.*already finished/);

  snap(w, makeSnap('done'));
  await settle();
  assert.equal(runBtn().dataset.focus, 'ssot-run:sample');
  assert.equal(runBtn().textContent, 'Run SSOT Drift audit');
  w.posts.splice(0);
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('ab1234567890') }) };
  runBtn().click(); await settle(); runBtn().click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'ssot-audit', args: [], repo: 'sample' }]);
});

// Bug it catches (E4): batchBarEl() cleared idle batch state after cardEl() ran and skipped clearing when 0 items
// remained selected, leaving stale .is-bad / Not filed row badges and emitting an error toast.
test('Code audit batch selection change or clear removes row failure badges and avoids error toast', async () => {
  const f1 = SSOT_FINDING('diverged-contract:c1c1c1c1c1c1c1c1', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:c2c2c2c2c2c2c2c2', 'Diverged', { cardN: 2, scanId: SSOT_RUN });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [f1, f2], dismissed: [], filed: [] },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  for (const f of [f1, f2]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('batch boom') }) };
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.ok(doc.querySelector(`.sh-ssot-row[data-pair="${f1.pairId}"].is-bad`), 'f1 marked bad after failure');

  // Unchecking f1 clears stale .is-bad and Not filed on both rows on the very same redraw.
  const cb1 = doc.querySelector(`.sh-ssot-row[data-pair="${f1.pairId}"] [data-act="ssot-check"]`);
  cb1.checked = false; cb1.dispatchEvent(new w.Event('change'));
  await settle();
  assert.equal(doc.querySelector('.sh-ssot-row.is-bad'), null, 'no stale .is-bad badge after unchecking one row');
  assert.equal(doc.querySelector('.sh-ssot-row .af-state'), null, 'no stale row state after unchecking one row');
  assert.equal(batchBtn().textContent, 'File and queue 1');

  // Fail again on f2, then uncheck f2 to reach 0 selected: no stale badge and no error toast.
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.ok(doc.querySelector(`.sh-ssot-row[data-pair="${f2.pairId}"].is-bad`), 'f2 marked bad after failure');
  const cb2 = doc.querySelector(`.sh-ssot-row[data-pair="${f2.pairId}"] [data-act="ssot-check"]`);
  cb2.checked = false; cb2.dispatchEvent(new w.Event('change'));
  await settle();
  assert.equal(doc.querySelector('.sh-ssot-row.is-bad'), null, 'no stale .is-bad badge after clearing selection');
  assert.equal(doc.querySelector('#toast-stack .toast.bad'), null, 'no error toast spawned when selection cleared');
});

// Bug it catches (E6): fileBatch() cleared inst.ui.batchTarget on success, so clearIdleBatchIfChanged() wiped ok
// feedback and the skipped-finding note whenever an unfileable finding remained checked.
test('Code audit batch keeps ok confirmation and skipped note when an unfileable finding stays checked', async () => {
  const f1 = SSOT_FINDING('diverged-contract:d1d1d1d1d1d1d1d1', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:d2d2d2d2d2d2d2d2', 'Diverged', { cardN: null, scanId: null });
  const f3 = SSOT_FINDING('diverged-contract:d3d3d3d3d3d3d3d3', 'Diverged', { cardN: 3, scanId: SSOT_RUN });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [f1, f2, f3], dismissed: [], filed: [] },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  for (const f of [f1, f2]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 1, wave 1: #401') }) };
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(batchBtn().textContent, '✓ 1 finding filed in 1 card · 1 issue', 'ok feedback stays visible when unfileable finding remains checked');
  assert.match(batchBtn().nextElementSibling?.textContent || '', /#401.*1 finding skipped: no card number/, 'skipped-finding note stays visible');

  // Checking another finding clears the previous ok feedback so the new selection can be filed.
  const cb3 = doc.querySelector(`.sh-ssot-row[data-pair="${f3.pairId}"] [data-act="ssot-check"]`);
  cb3.checked = true; cb3.dispatchEvent(new w.Event('change'));
  await settle();
  assert.equal(batchBtn().textContent, 'File and queue 1');
  assert.equal(batchBtn().nextElementSibling?.className, 'btn btn-quiet', 'stale ok note cleared on selection change');
});

// Bug it catches (#4968 D1, D3): split batch across 2 requests disabled polling and live reconciliation, showed stale
// "Filing 3 of 8" while 7 were already saved across 4 cards, printed "0 issues" for local cards and repeated Batch 1/2
// labels and raw pairIds, and lacked a compact wrapping receipt at 390px.
test('Resource Leaks split batch shows live confirmed progress, ends at 8 findings in 5 queued cards with no 0 issues, and fits 390px', async () => {
  const leak = (n, condition) => ({
    pairId: `undisposed-listener:${String(n).repeat(16)}`, condition, cardN: n, scanId: SSOT_RUN,
    kind: 'Listener/timer', fix: 'ADD-CLEANUP', summary: `Leak ${n}`, trigger: `t${n}`, impact: `i${n}`,
    acquire: { path: `app/m${n}.js`, startLine: n, endLine: n + 1, quote: `on(${n})` },
    card: { title: `Fix leak ${n}`, body: `## Cause\nLeak ${n}.\n\n## Done when\n- Cleaned up.` },
  });
  // Group 1 (P1 / Never released): cards 1..4 -> local cards c1 (1), c2 (1), c3 (2).
  // Group 2 (P2 / Error path leaks): cards 5..8 -> local cards c4 (3), c5 (1). Total: 1,1,2,3,1 across 5 cards.
  const open = [
    leak(1, 'Never released'), leak(2, 'Never released'), leak(3, 'Never released'), leak(4, 'Never released'),
    leak(5, 'Error path leaks'), leak(6, 'Error path leaks'), leak(7, 'Error path leaks'), leak(8, 'Error path leaks'),
  ];
  const makeSnap = (filed = {}) => {
    const d = two();
    d.panels.declined.data.heals = [{
      ...LIST('sample', 30, []),
      leaks: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed, cards: [] }, coverage: null, open, dismissed: [], filed: [] },
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=audits&audit=leaks&project=sample' }, makeSnap({}));
  const doc = w.document;
  let progressFiled = {};
  let progressAsks = 0;
  let progressMode = 'fast';
  const restoreProgress = stubAuditProgress(w, (url, opts) => {
    progressAsks += 1;
    if (progressMode === 'slow16') {
      return new Promise((resolve, reject) => {
        const onAbort = () => reject(new w.DOMException('Aborted', 'AbortError'));
        opts?.signal?.addEventListener('abort', onAbort, { once: true });
        w.setTimeout(() => {
          opts?.signal?.removeEventListener('abort', onAbort);
          resolve({ ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { ...progressFiled } } }) });
        }, 16000);
      });
    }
    if (progressMode === 'hang') {
      return new Promise((_, reject) => {
        opts?.signal?.addEventListener('abort', () => reject(new w.DOMException('Aborted', 'AbortError')), { once: true });
      });
    }
    return Promise.resolve({ ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { ...progressFiled } } }) });
  });
  const pane = (sel) => doc.querySelector(`.sh-pane-leaks ${sel}`);
  const style = doc.createElement('style');
  doc.head.append(style);
  try {
    pane('[data-act="leak-pick-matching"]').click();
    let resolveG1, resolveG2;
    w.replies = { control: new Promise((r) => { resolveG1 = r; }) };
    const batchBtn = () => pane('[data-act="leak-file-batch"]');
    batchBtn().click();
    assert.match(batchBtn().textContent, /Click again to confirm/);
    batchBtn().click();
    await settle();
    assert.equal(w.posts.length, 1, 'single approval starts group 1 immediately');
    assert.equal(batchBtn().textContent, 'Filing · group 1 of 2');
    assert.equal(pane('.sh-ssot-receipt-sum')?.getAttribute('role'), 'status');
    assert.match(pane('.sh-ssot-receipt-sum')?.textContent || '', /Filing group 1 of 2 · 0 of 8 saved/);

    // #4968 E5: a 16s status=progress reply completes without aborting (server limit is 30s).
    progressFiled = { 1: 'c1', 2: 'c2' };
    progressMode = 'slow16';
    advance(w, 2000);
    await settle();
    assert.equal(progressAsks, 1);
    advance(w, 16000);
    await settle(); await settle();
    assert.equal(batchBtn().textContent, 'Filing 2 of 8 · group 1 of 2');
    assert.match(pane('.sh-ssot-receipt-sum')?.textContent || '', /Filing group 1 of 2 · 2 of 8 saved/);
    assert.match(pane('.sh-ssot-receipt-cards')?.textContent || '', /c11 findingSaved/);
    assert.equal(pane('.sh-ssot-receipt-err'), null, '16s status read must not show timeout error');

    // Group 1 replies with 4 findings in cards c1 (1), c2 (1), and c3 (2).
    progressMode = 'fast';
    w.replies = { control: new Promise((r) => { resolveG2 = r; }) };
    resolveG1({ ok: true, status: 200, text: () => Promise.resolve('Batch 1 (cards 1): c1\nBatch 2 (cards 2): c2\nBatch 3 (cards 3,4): c3') });
    await settle(); await settle();
    assert.equal(w.posts.length, 2, 'group 2 sent without a second approval');
    assert.equal(batchBtn().textContent, 'Filing 4 of 8 · group 2 of 2');

    // While group 2 is pending, status=progress confirms 7 of 8 across 4 cards (c1, c2, c3, c4).
    progressFiled = { 1: 'c1', 2: 'c2', 3: 'c3', 4: 'c3', 5: 'c4', 6: 'c4', 7: 'c4' };
    advance(w, 2000);
    await settle(); await settle();
    assert.equal(batchBtn().textContent, 'Filing 7 of 8 · group 2 of 2');
    assert.match(pane('.sh-ssot-receipt-sum')?.textContent || '', /Filing group 2 of 2 · 7 of 8 saved/);
    const midCards = Array.from(pane('.sh-ssot-receipt').querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent);
    assert.deepEqual(midCards, ['c11 findingQueued', 'c21 findingQueued', 'c32 findingsQueued', 'c43 findingsSaved']);

    // #4968 E5: a status=progress read that hangs past 30s reports Live status unavailable in the receipt.
    progressMode = 'hang';
    advance(w, 2000);
    await settle();
    advance(w, 30000);
    await settle(); await settle();
    assert.match(pane('.sh-ssot-receipt-err')?.textContent || '', /Live status unavailable\. The action read timed out\./);

    // Group 2 completes with the 8th finding in c5.
    resolveG2({ ok: true, status: 200, text: () => Promise.resolve('Batch 1 (cards 5,6,7): c4\nBatch 2 (cards 8): c5') });
    await settle(); await settle();

    const receipt = pane('.sh-ssot-receipt');
    assert.ok(receipt, 'compact receipt remains visible after all findings leave selection');
    assert.equal(receipt.querySelector('.sh-ssot-receipt-sum').textContent, '8 findings queued in 5 cards');
    assert.doesNotMatch(receipt.textContent, /0 issues|Batch 1|Batch 2|Batch 3|undisposed-listener|Live status unavailable/);
    const cards = Array.from(receipt.querySelectorAll('.sh-ssot-receipt-card'));
    assert.equal(cards.length, 5, 'five distinct card references');
    assert.deepEqual(cards.map((el) => el.textContent), [
      'c11 findingQueued', 'c21 findingQueued', 'c32 findingsQueued', 'c43 findingsQueued', 'c51 findingQueued',
    ]);
    assert.ok(cards.every((el) => el.querySelector('a.issue-link')), 'each card reference links to the Board');
    const toast = doc.querySelector('#toast-stack .toast.ok')?.textContent || '';
    assert.match(toast, /8 findings filed in 5 cards/);
    assert.doesNotMatch(toast, /0 issues|Batch 1|Batch 2|Batch 3|\bc1\b|\bc2\b|\bc3\b|\bc4\b|\bc5\b/);

    for (const width of [1280, 660, 390]) {
      resizeTo(w, width, 900);
      style.textContent = cssAt(width);
      assert.equal(w.getComputedStyle(receipt).overflowWrap, 'anywhere', `receipt wraps at ${width}px`);
      assert.equal(w.getComputedStyle(pane('.sh-ssot-receipt-head')).flexWrap, 'wrap', `head wraps at ${width}px`);
      assert.equal(w.getComputedStyle(pane('.sh-ssot-receipt-cards')).flexWrap, 'wrap', `card refs wrap at ${width}px`);
    }
  } finally {
    restoreProgress();
  }
});

// Bug it catches (#4968 D2): a partial failure or late/stale snapshot regressed confirmed cards, retry re-sent
// cards already saved in live status, and queue failures were mixed into filing failure messages.
test('Code audit partial failure keeps confirmed refs, reconciles before retry, and separates queue failure from filing failure', async () => {
  const f1 = SSOT_FINDING('diverged-contract:9191919191919191', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:9292929292929292', 'Diverged', { cardN: 2, scanId: SSOT_RUN });
  const f3 = SSOT_FINDING('wrapper-bypass:9393939393939393', 'Bypass', { cardN: 3, scanId: SSOT_RUN });
  const f4 = SSOT_FINDING('wrapper-bypass:9494949494949494', 'Bypass', { cardN: 4, scanId: SSOT_RUN });
  const makeSnap = (runFiled = {}) => {
    const d = two();
    d.panels.declined.data.heals = [{
      ...LIST('sample', 30, []),
      ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: runFiled, cards: [] }, coverage: null, open: [f1, f2, f3, f4], dismissed: [], filed: [] },
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, makeSnap({}));
  const doc = w.document;
  for (const f of [f1, f2, f3, f4]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');
  w.replies = { control: Promise.resolve({
    ok: false, status: 409,
    text: () => Promise.resolve('Batch 1 (cards 1): #501\nBatch 2 (cards 2): #502\nconveyor: #502 is filed, but could not be queued: release it'),
  }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();

  const receipt = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
  const alerts = Array.from(receipt.querySelectorAll('[role="alert"]'), (el) => el.textContent);
  assert.equal(alerts.length, 1);
  assert.match(alerts[0], /^Queue failure:.*#502 is filed, but could not be queued/);
  assert.deepEqual(Array.from(receipt.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), [
    '#5011 findingQueued', '#5021 findingNot queued',
  ]);
  // #4968 E9: queue failure toast must not repeat the receipt's card list.
  const qToast = doc.querySelector('#toast-stack .toast.bad, #toast-stack .toast.warn')?.textContent || '';
  assert.match(qToast, /#502 is filed, but could not be queued/);
  assert.doesNotMatch(qToast, /#501|1 finding/);
  assert.equal(batchBtn().textContent, 'Try the 2 again');

  let progressReply = () => Promise.resolve({ ok: false, status: 502, text: async () => 'host offline' });
  const restoreProgress = stubAuditProgress(w, () => progressReply());
  try {
    // Stale snapshot missing #501/#502 must never regress them.
    snap(w, makeSnap({}));
    await settle();
    const afterSnap = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
    assert.deepEqual(Array.from(afterSnap.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), [
      '#5011 findingQueued', '#5021 findingNot queued',
    ]);

    // #4968 E1: if status=progress fails on retry, stop without resending and report Live status unavailable.
    w.posts.splice(0);
    batchBtn().click();
    await settle(); await settle();
    assert.equal(w.posts.length, 0, 'retry must not resend when live status reconciliation fails');
    const errs = Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt-err'), (el) => el.textContent);
    assert.ok(errs.some((t) => /Live status unavailable\. host offline/.test(t)), `expected live status error in ${JSON.stringify(errs)}`);

    // #4968 E1 & E2: snapshot stays stale while status=progress confirms card 3 (e.g. saved before HTTP 504).
    // Retry sends only card 4, and a combined queue+filing failure stays separated under each label.
    progressReply = () => Promise.resolve({ ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 3: '#503' } } }) });
    w.replies = { control: Promise.resolve({
      ok: false, status: 500,
      text: () => Promise.resolve('conveyor: #502 is filed, but could not be queued: release it\nconveyor: batch 1 failed: rate limit'),
    }) };
    batchBtn().click();
    await settle(); await settle();
    assert.deepEqual(w.posts.map((p) => p.body.args), [
      [SSOT_RUN, '--cards', '4', '--prio', 'P2', '--queue'],
    ], 'retry reconciles status=progress and sends only card 4');
    const bothAlerts = Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt [role="alert"]'), (el) => el.textContent);
    const qAlert = bothAlerts.find((t) => /^Queue failure:/.test(t)) || '';
    const fAlert = bothAlerts.find((t) => /^Filing failure:/.test(t)) || '';
    assert.match(qAlert, /#502 is filed, but could not be queued/);
    assert.doesNotMatch(qAlert, /rate limit/, 'queue failure must not contain filing failure text');
    assert.match(fAlert, /rate limit/);
    assert.doesNotMatch(fAlert, /could not be queued/, 'filing failure must not contain queue failure text');

    // #4968 E7: a second queue failure on retry keeps both cards' release instructions.
    w.replies = { control: Promise.resolve({
      ok: false, status: 409,
      text: () => Promise.resolve('Card 4, wave 1: https://github.com/example/sample/issues/504\nconveyor: #504 is filed, but could not be queued: release 504'),
    }) };
    batchBtn().click();
    await settle(); await settle();
    const afterTwoQ = Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt [role="alert"]'), (el) => el.textContent);
    const qAlertTwo = afterTwoQ.find((t) => /^Queue failure:/.test(t)) || '';
    assert.match(qAlertTwo, /#502 is filed, but could not be queued: release it/);
    assert.match(qAlertTwo, /#504 is filed, but could not be queued: release 504/);
    assert.equal(afterTwoQ.find((t) => /^Filing failure:/.test(t)), undefined, 'filing failure cleared once card 4 confirmed');
    const qToastTwo = doc.querySelector('#toast-stack .toast.warn')?.textContent || '';
    assert.match(qToastTwo, /#502 is filed, but could not be queued: release it/);
    assert.match(qToastTwo, /#504 is filed, but could not be queued: release 504/);
    assert.doesNotMatch(qToastTwo, /#501|#503|1 finding/);
  } finally {
    restoreProgress();
  }
});

// Bug it catches (#4968 E6, E8 & E10): an already-held card reported as `filed before as <ref>` was labeled Queued on a
// File-and-queue reply, retry confirming the last HTTP-504 finding left a stale Filing failure alert behind, and a late
// HTTP 504 with no receipt lines left the receipt stuck at Partial after live status confirmed every finding was saved.
test('Code audit batch marks prior filings as Saved and clears Filing failure when retry confirms all saved', async () => {
  const f1 = SSOT_FINDING('diverged-contract:e6e6e6e6e6e6e6e6', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:e8e8e8e8e8e8e8e8', 'Diverged', { cardN: 2, scanId: SSOT_RUN });
  const f3 = SSOT_FINDING('diverged-contract:e9e9e9e9e9e9e9e9', 'Diverged', { cardN: 3, scanId: SSOT_RUN });
  const f4 = SSOT_FINDING('diverged-contract:eaeaeaeaeaeaeaea', 'Diverged', { cardN: 4, scanId: SSOT_RUN });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [f1, f2, f3, f4], dismissed: [], filed: [] },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');

  // E6: HTTP 200 `Card 1: filed before as #601` on File and queue must read Filed / Saved, never Queued.
  const cb1 = doc.querySelector(`.sh-ssot-row[data-pair="${f1.pairId}"] [data-act="ssot-check"]`);
  cb1.checked = true; cb1.dispatchEvent(new w.Event('change'));
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 1: filed before as #601') }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  const r0 = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
  assert.equal(r0.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
  assert.deepEqual(Array.from(r0.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), ['#6011 findingSaved']);

  // E8: partial HTTP 504 leaves Filing failure, then retry confirming via status=progress clears it completely.
  for (const f of [f2, f3]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({
    ok: false, status: 504,
    text: () => Promise.resolve('Card 2, wave 1: https://github.com/example/sample/issues/602\nHTTP 504 Gateway Timeout'),
  }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  const r1 = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
  assert.deepEqual(Array.from(r1.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), ['#6021 findingQueued']);
  assert.match(r1.querySelector('[role="alert"]')?.textContent || '', /^Filing failure:.*504/);

  const restoreProgress = stubAuditProgress(w, () => Promise.resolve({
    ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 2: '#602', 3: '#603' } } }),
  }));
  try {
    w.posts.splice(0);
    batchBtn().click();
    await settle(); await settle();
    assert.equal(w.posts.length, 0, 'retry sends nothing once live status confirms card 3');
    const r2 = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
    assert.equal(r2.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
    assert.deepEqual(Array.from(r2.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), [
      '#6021 findingQueued', '#6031 findingSaved',
    ]);
    assert.equal(r2.querySelector('[role="alert"]'), null, 'no stale Filing failure alert after retry confirms all saved');
  } finally {
    restoreProgress();
  }

  // E10: a late HTTP 504 with no receipt lines after live status confirms every pending finding must end at Filed, not Partial.
  let resolveLate;
  const cb4 = doc.querySelector(`.sh-ssot-row[data-pair="${f4.pairId}"] [data-act="ssot-check"]`);
  cb4.checked = true; cb4.dispatchEvent(new w.Event('change'));
  const restoreLate = stubAuditProgress(w, () => Promise.resolve({
    ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 4: '#604' } } }),
  }));
  try {
    doc.querySelector('#toast-stack')?.replaceChildren();
    w.replies = { control: new Promise((r) => { resolveLate = r; }) };
    batchBtn().click(); batchBtn().click();
    await settle();
    advance(w, 2000);
    await settle(); await settle();
    resolveLate({ ok: false, status: 504, text: () => Promise.resolve('HTTP 504 Gateway Timeout') });
    await settle(); await settle();
    const r3 = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
    assert.equal(r3.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
    assert.equal(r3.querySelector('.sh-ssot-receipt-sum')?.textContent, '1 finding filed in 1 card · 1 issue');
    assert.deepEqual(Array.from(r3.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), ['#6041 findingSaved']);
    assert.equal(r3.querySelector('[role="alert"]'), null, 'no alert after late timeout when live status confirmed all findings');
    assert.equal(doc.querySelector('#toast-stack .toast.bad, #toast-stack .toast.warn'), null, 'no failure toast after late timeout when live status confirmed all findings');
  } finally {
    restoreLate();
  }
});

// Bug it catches (#4968 E12): a late snapshot confirming a 504 finding after it leaves open left the receipt stuck at
// Partial/Failed, or dropped the Retry button for the remaining unconfirmed finding.
test('Code audit late snapshot after HTTP 504 settles receipt and keeps Retry for remaining findings', async () => {
  const f1 = SSOT_FINDING('diverged-contract:f1f1f1f1f1f1f1f1', 'Diverged', { cardN: 1, scanId: SSOT_RUN });
  const f2 = SSOT_FINDING('diverged-contract:f2f2f2f2f2f2f2f2', 'Diverged', { cardN: 2, scanId: SSOT_RUN });
  const f3 = SSOT_FINDING('diverged-contract:f3f3f3f3f3f3f3f3', 'Diverged', { cardN: 3, scanId: SSOT_RUN });
  const f4 = SSOT_FINDING('diverged-contract:f4f4f4f4f4f4f4f4', 'Diverged', { cardN: 4, scanId: SSOT_RUN });
  const makeSnap = (open, filed = [], runFiled = {}) => {
    const d = two();
    d.panels.declined.data.heals = [{
      ...LIST('sample', 30, []),
      ssot: { run: { id: SSOT_RUN, state: 'done', commit: SSOT_SHA, filed: runFiled, cards: [] }, coverage: null, open, dismissed: [], filed },
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, makeSnap([f1, f2, f3, f4]));
  const doc = w.document;
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');

  // Case A: f1 queued, f2 timed out (504). Late snapshot moves f2 out of open into filed.
  for (const f of [f1, f2]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({
    ok: false, status: 504,
    text: () => Promise.resolve('Card 1, wave 1: https://github.com/example/sample/issues/611\nHTTP 504 Gateway Timeout'),
  }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt-head .chip')?.textContent, 'Partial');
  assert.equal(batchBtn().textContent, 'Try the 1 again');

  doc.querySelector('#toast-stack')?.replaceChildren();
  snap(w, makeSnap([f3, f4], [{ ...f1, status: 'Filed', filedIssue: 611 }, { ...f2, status: 'Filed', filedIssue: 612 }], { 1: '#611', 2: '#612' }));
  await settle(); await settle();
  const rA = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
  assert.equal(rA.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
  assert.equal(rA.querySelector('.sh-ssot-receipt-sum')?.textContent, '2 findings filed in 2 cards · 2 issues');
  assert.deepEqual(Array.from(rA.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), [
    '#6111 findingQueued', '#6121 findingSaved',
  ]);
  assert.equal(rA.querySelector('[role="alert"]'), null, 'no stale alert after late snapshot confirms all findings');
  assert.equal(batchBtn(), null, 'no stale Retry button once all findings leave open');
  assert.equal(doc.querySelector('#toast-stack .toast.bad, #toast-stack .toast.warn'), null, 'no failure toast after late snapshot confirms all findings');
  assert.doesNotMatch(doc.querySelector('.sh-pane-ssot')?.textContent || '', /skipped\. The findings changed/);

  // Case B: f3 and f4 both time out (504). Late snapshot moves only f3 out of open into filed.
  for (const f of [f3, f4]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({ ok: false, status: 504, text: () => Promise.resolve('HTTP 504 Gateway Timeout') }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try again');

  snap(w, makeSnap([f4], [
    { ...f1, status: 'Filed', filedIssue: 611 },
    { ...f2, status: 'Filed', filedIssue: 612 },
    { ...f3, status: 'Filed', filedIssue: 613 },
  ], { 1: '#611', 2: '#612', 3: '#613' }));
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try the 1 again', 'Retry button stays active for the remaining unconfirmed finding');
  assert.deepEqual(Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt-card'), (el) => el.textContent), ['#6131 findingSaved']);
  assert.doesNotMatch(doc.querySelector('.sh-pane-ssot')?.textContent || '', /skipped\. The findings changed/);

  let progressAsks = 0;
  const restoreProgress = stubAuditProgress(w, () => {
    progressAsks += 1;
    return Promise.resolve({ ok: true, json: async () => ({ run: { id: SSOT_RUN, state: 'done', filed: { 1: '#611', 2: '#612', 3: '#613' } } }) });
  });
  try {
    w.posts.splice(0);
    w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 4, wave 1: #614') }) };
    batchBtn().click();
    await settle(); await settle();
    assert.equal(progressAsks, 1, 'Retry reconciles live status before resending card 4');
    assert.deepEqual(w.posts.map((p) => p.body.args), [[SSOT_RUN, '--cards', '4', '--prio', 'P1', '--queue']]);
    assert.equal(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt-head .chip')?.textContent, 'Filed');
  } finally {
    restoreProgress();
  }

  // F4: if a snapshot confirms the last retry item while status=progress is pending, a later 30s timeout must not add a stale alert.
  const f5 = SSOT_FINDING('diverged-contract:5555666677778888', 'Diverged', { cardN: 5, scanId: SSOT_RUN });
  snap(w, makeSnap([f5], [
    { ...f1, status: 'Filed', filedIssue: 611 },
    { ...f2, status: 'Filed', filedIssue: 612 },
    { ...f3, status: 'Filed', filedIssue: 613 },
    { ...f4, status: 'Filed', filedIssue: 614 },
  ], { 1: '#611', 2: '#612', 3: '#613', 4: '#614' }));
  await settle();
  const cb5 = doc.querySelector(`.sh-ssot-row[data-pair="${f5.pairId}"] [data-act="ssot-check"]`);
  cb5.checked = true; cb5.dispatchEvent(new w.Event('change'));
  w.replies = { control: Promise.resolve({ ok: false, status: 504, text: () => Promise.resolve('HTTP 504 Gateway Timeout') }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try again');
  const restoreHang = stubAuditProgress(w, (_url, opts) => new Promise((_res, rej) => {
    opts?.signal?.addEventListener('abort', () => rej(new w.DOMException('Aborted', 'AbortError')));
  }));
  try {
    batchBtn().click();
    await settle();
    snap(w, makeSnap([], [
      { ...f1, status: 'Filed', filedIssue: 611 },
      { ...f2, status: 'Filed', filedIssue: 612 },
      { ...f3, status: 'Filed', filedIssue: 613 },
      { ...f4, status: 'Filed', filedIssue: 614 },
      { ...f5, status: 'Filed', filedIssue: 615 },
    ], { 1: '#611', 2: '#612', 3: '#613', 4: '#614', 5: '#615' }));
    await settle();
    assert.equal(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt-head .chip')?.textContent, 'Filed');
    advance(w, 30000);
    await settle(); await settle();
    const rF4 = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
    assert.equal(rF4.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
    assert.equal(rF4.querySelector('[role="alert"]'), null, 'no stale Live status unavailable alert after receipt completed');
    assert.doesNotMatch(rF4.textContent || '', /Live status unavailable|Retry stopped/);
  } finally {
    restoreHang();
  }
});

// Bug it catches (#4968 E13): retry with mixed status=progress results across two scans removed the confirmed finding
// from selection, cleared the Retry button on the error redraw, and let the replacement File button skip reconciliation.
test('Code audit retry with mixed scan status results keeps Retry action and reconciles before resending', async () => {
  const SCAN_A = 'aa1111111111';
  const SCAN_B = 'bb2222222222';
  const fA = SSOT_FINDING('diverged-contract:1212121212121212', 'Diverged', { cardN: 1, scanId: SCAN_A });
  const fB = SSOT_FINDING('diverged-contract:3434343434343434', 'Diverged', { cardN: 2, scanId: SCAN_B });
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    ssot: { run: { id: SCAN_B, state: 'done', commit: SSOT_SHA, filed: {}, cards: [] }, coverage: null, open: [fA, fB], dismissed: [], filed: [] },
  }];
  const w = live({ query: '?tab=selfheals&view=ssot&project=sample' }, d);
  const doc = w.document;
  const batchBtn = () => doc.querySelector('[data-act="ssot-file-batch"]');

  for (const f of [fA, fB]) {
    const cb = doc.querySelector(`.sh-ssot-row[data-pair="${f.pairId}"] [data-act="ssot-check"]`);
    cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  }
  w.replies = { control: Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('initial failure') }) };
  batchBtn().click(); batchBtn().click();
  await settle(); await settle();
  assert.equal(batchBtn().textContent, 'Try again');

  let scanBState = 'fail';
  const progressIds = [];
  const restoreProgress = stubAuditProgress(w, (url) => {
    const id = new URL(url, w.location.href).searchParams.get('id');
    progressIds.push(id);
    if (id === SCAN_A) {
      return Promise.resolve({ ok: true, json: async () => ({ run: { id: SCAN_A, state: 'done', filed: { 1: '#701' } } }) });
    }
    if (scanBState === 'fail') {
      return Promise.resolve({ ok: false, status: 502, text: async () => 'scanB offline' });
    }
    return Promise.resolve({ ok: true, json: async () => ({ run: { id: SCAN_B, state: 'done', filed: {} } }) });
  });
  try {
    // First retry: scanA confirms fA (removes it from selection), scanB fails.
    w.posts.splice(0);
    batchBtn().click();
    await settle(); await settle();
    assert.deepEqual(progressIds.splice(0).sort(), [SCAN_A, SCAN_B]);
    assert.equal(w.posts.length, 0, 'retry must not resend when scanB read fails');
    assert.equal(batchBtn().textContent, 'Try the 1 again', 'Retry button stays visible instead of reverting to File and queue 1');
    assert.deepEqual(Array.from(doc.querySelectorAll('.sh-pane-ssot .sh-ssot-receipt-card'), (el) => el.textContent), ['#7011 findingSaved']);
    assert.match(doc.querySelector('.sh-pane-ssot .sh-ssot-receipt-err')?.textContent || '', /Live status unavailable\. scanB offline/);

    // Second retry while scanB is still down: must reconcile scanB again and still not send.
    batchBtn().click();
    await settle(); await settle();
    assert.deepEqual(progressIds.splice(0), [SCAN_B]);
    assert.equal(w.posts.length, 0, 'second retry still reconciles scanB before sending');
    assert.equal(batchBtn().textContent, 'Try the 1 again');

    // Third retry once scanB recovers: reconciles scanB, then sends only card 2.
    scanBState = 'ok';
    w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Card 2, wave 1: #702') }) };
    batchBtn().click();
    await settle(); await settle();
    assert.deepEqual(progressIds.splice(0), [SCAN_B]);
    assert.deepEqual(w.posts.map((p) => p.body.args), [[SCAN_B, '--cards', '2', '--prio', 'P1', '--queue']]);
    const r = doc.querySelector('.sh-pane-ssot .sh-ssot-receipt');
    assert.equal(r.querySelector('.sh-ssot-receipt-head .chip')?.textContent, 'Filed');
    assert.equal(r.querySelector('.sh-ssot-receipt-sum')?.textContent, '2 findings filed in 2 cards · 2 issues');
    assert.deepEqual(Array.from(r.querySelectorAll('.sh-ssot-receipt-card'), (el) => el.textContent), [
      '#7011 findingSaved', '#7021 findingQueued',
    ]);
  } finally {
    restoreProgress();
  }
});

// Bug it catches (D2): heals-fix.js Land the saved work omitted ACT_FEEDBACK.apply(), dropping progress state on direct redraws.
test('Fix comments Land the saved work keeps ACT_FEEDBACK running state across redraw', async () => {
  const fixId = 'ab1234567890';
  const d = two();
  d.panels.declined.data.heals = [{
    ...LIST('sample', 30, []),
    fix: {
      id: fixId, state: 'done', ended: new Date(T0).toISOString(), counts: { open: 1 }, models: {},
      landing: [{ step: 'judge', landed: false, kept: true }],
      entries: [{ result: 'open', judge: { grade: 'correct' }, proof: { pass: true } }],
    },
  }];
  const w = live({ query: '?tab=selfheals&view=tools&project=sample' }, d);
  let resolveLand;
  w.replies = { control: new Promise((r) => { resolveLand = r; }) };
  const landBtn = () => w.document.querySelector('[data-act="heals-fix-land"]');
  landBtn().click(); await settle(); landBtn().click(); await settle();
  assert.equal(landBtn().textContent, 'Landing');
  assert.equal(landBtn().disabled, true);
  snap(w, d);
  await settle();
  assert.equal(landBtn().textContent, 'Landing', 'running state survives redraw');
  resolveLand({ ok: false, status: 409, text: () => Promise.resolve('main moved') });
  await settle(); await settle();
  assert.equal(landBtn().textContent, 'Try again');
  assert.match(landBtn().nextElementSibling?.textContent || '', /main moved/);
});
