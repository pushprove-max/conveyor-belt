// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's page (parts/heals-page.js) and its batch sheet (parts/heals-sheet.js): the area card's age bar
// with a Self-heals expiry under 3 days, the tab's count kept for the whole part while the panel counts the project
// Show picks, the focus after the sheet's Add, and a sheet of a project Show no longer shows. No other file owns these.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page, two projects).
import assert from 'node:assert/strict';
import { T0, deliver, settle, frames, STUB_RO, cases } from './dashboard-view.helpers.mjs';
import { v2, two, live, snap, coreOf, key, resizeTo } from './dashboard-view.ct2-helpers.mjs';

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
test('Age bar: with an entry staying 1 day, an entry 20 hours old is in the leaving-soon part', () => {
  const bar = card(show(), 'sample', 'area:board').querySelector('.sh-age');
  assert.equal(bar.getAttribute('aria-label'), 'Age: 1 of 0–8 hours, 0 of 8–16 hours, 1 of 16 hours or more, leaving soon');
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
  assert.deepEqual(Array.from(doc.querySelectorAll('.sh-entries .sh-row .sh-at'), (c) => c.textContent), ['src/b1.js:4']);
});

// Bug it catches (h73a6de80b250): empty() bypassed render() without clearing S.pill, so switching Show from sample (with
// a kind pill pressed) to an empty project and back to sample left the old pill pressed instead of ending the filter.
test('Kind pill: switching Show through an empty project and back clears the pressed pill', async () => {
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [HEALS()[0], LIST('widgetshop', 30, [])];
  deliver(w, d);
  const doc = w.document;
  const pill = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  pill.click();
  assert.equal(pill.getAttribute('aria-pressed'), 'true');
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 2);
  w.history.pushState({}, '', '?tab=selfheals&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.ok(doc.querySelector('.state-empty'), 'empty project did not render the empty view');
  w.history.pushState({}, '', '?tab=selfheals&project=sample');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  const after = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  assert.equal(after.getAttribute('aria-pressed'), 'false', 'pressed pill survived a switch through an empty project');
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 3, 'all sample entries should show after the switch');
});

// Bug it catches (#3549): opening a non-Self-heals tab against a summary-capable server eagerly fetched tab=heals on
// startup instead of reading healsSummary, or mixed up whole-host tab counts and project-filtered panel counts, or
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
  assert.equal(badge.textContent, '4', 'Self-heals tab badge shows whole-host active count even when filtered to widgetshop');
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), [], 'no eager tab=heals fetch on non-Self-heals tab');
  const app = coreOf(w), mod = app.modules.get('selfheals');
  assert.equal(mod.attention(app.last.panels.declined.data), 4, 'whole-host attention reads summary active count');
  assert.equal(mod.count(app.shownData(mod, app.last.panels.declined.data)), 1, 'project-filtered count reads widgetshop summary count');

  // Navigating to Self-heals fetches tab=heals, renders widgetshop entries, and preserves whole-host vs project counts.
  w.document.getElementById('nav-selfheals').click();
  await settle(); await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), ['part?repo=widgetshop&tab=heals'], 'opening Self-heals fetches heals');
  assert.equal(w.document.querySelector('#panel-selfheals .panel-count').textContent, '1', 'panel count shows widgetshop filtered count');
  assert.equal(badge.textContent, '4', 'nav badge stays whole-host count after heals load');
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

// Bug it catches (#3551): expanding Dropped entries rendered all dropped items into the DOM at once, or failed to keep
// the full total on the toggle button, reveal additional pages on Show more, or reset the page limit when collapsed or
// when Show switches to another project.
test('Dropped entries: paginates newest rows first, loads additional pages, keeps toggle total, resets on collapse and project change', async () => {
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [
    { ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]), dropped: MANY_DROPPED('sample', 120) },
    { ...LIST('widgetshop', 30, [ENTRY('widgetshop', 'b1', 'area:board', HOUR)]), dropped: MANY_DROPPED('widgetshop', 65) },
  ];
  deliver(w, d);
  const doc = w.document;
  const toggle = () => doc.querySelector('.sh-foot .sh-dropped-link');
  const rows = () => Array.from(doc.querySelectorAll('.sh-foot > .sh-dropped > li'));
  const moreBtn = () => doc.querySelector('.sh-foot .sh-dropped-more [data-act="dropped-more"]');
  const countEl = () => doc.querySelector('.sh-foot .sh-dropped-count');

  assert.equal(toggle().textContent, 'Dropped entries (120) ›', 'toggle shows total dropped count before expand');
  assert.equal(toggle().getAttribute('aria-expanded'), 'false');
  assert.equal(rows().length, 0, 'collapsed Dropped list renders no rows');

  // Expanding renders only the newest page of 50 rows while keeping total 120 on the toggle.
  toggle().click();
  assert.equal(toggle().textContent, 'Dropped entries (120) ›', 'toggle keeps full count when paginated');
  assert.equal(toggle().getAttribute('aria-expanded'), 'true');
  assert.equal(rows().length, 50, 'renders one bounded page of 50 rows');
  assert.ok(rows()[0].dataset.key.startsWith('sample:s0|'), 'newest dropped entry is first');
  assert.ok(rows()[49].dataset.key.startsWith('sample:s49|'), '50th newest entry ends page 1');
  assert.equal(countEl().textContent, 'Showing 50 of 120');
  assert.equal(moreBtn().textContent, 'Show 50 more');
  assert.equal(moreBtn().hidden, false);

  // Loading a second page appends rows while keeping the first page's DOM nodes.
  const firstLi = rows()[0];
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

  // Collapsing and reopening resets back to the first page of 50 rows.
  toggle().click();
  assert.equal(rows().length, 0);
  toggle().click();
  assert.equal(rows().length, 50, 'reopening after collapse resets to page 1');
  assert.equal(countEl().textContent, 'Showing 50 of 120');

  // Expanding to 100 rows on sample then switching Show to widgetshop resets cleanly to widgetshop's first page.
  moreBtn().click();
  assert.equal(rows().length, 100);
  w.history.pushState({}, '', '?tab=selfheals&project=widgetshop&repo=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.equal(toggle().textContent, 'Dropped entries (65) ›');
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
  const w = live({ query: '?tab=selfheals&project=sample' }, snapWith(baseDropped));
  const doc = w.document;
  doc.querySelector('.sh-foot .sh-dropped-link').click();
  doc.querySelector('.sh-foot .sh-dropped-more [data-act="dropped-more"]').click();
  const byId = (id) => Array.from(doc.querySelectorAll('.sh-foot > .sh-dropped > li')).find((li) => li.dataset.key.startsWith(`sample:${id}|`));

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

  const rows = Array.from(doc.querySelectorAll('.sh-foot > .sh-dropped > li'));
  assert.equal(rows.length, 100, 'live refresh keeps the revealed 100-row page size');
  assert.equal(doc.querySelector('.sh-foot .sh-dropped-link').textContent, 'Dropped entries (121) ›');
  assert.equal(doc.querySelector('.sh-foot .sh-dropped-count').textContent, 'Showing 100 of 121');
  assert.equal(doc.querySelector('.sh-foot .sh-dropped-more [data-act="dropped-more"]').textContent, 'Show 21 more');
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

// Bug it catches (#3551): truncating the dropped list in memory or letting harmsOf() read only the rendered page would
// drop recent harm entries past page 1 from the Moved up to harm tile count and filter view.
test('Dropped entries: harmsOf reads the full dropped list for harm entries beyond the rendered page', () => {
  const custom = { 65: { effect: 'harm', dropped: { why: 'harm', filed: 'c-s65', ended: false, state: 'blocked' } } };
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [{ ...LIST('sample', 30, [ENTRY('sample', 'a1', 'area:board', HOUR)]), dropped: MANY_DROPPED('sample', 70, 5, custom) }];
  deliver(w, d);
  const doc = w.document;
  const harmTile = doc.querySelector('.sh-tile[data-tile="harm"]');

  assert.equal(harmTile.children[1].textContent, '1', 'harm tile counts harm entry past page 1 while Dropped is collapsed');
  doc.querySelector('.sh-foot .sh-dropped-link').click();
  const renderedKeys = Array.from(doc.querySelectorAll('.sh-foot > .sh-dropped > li'), (li) => li.dataset.key);
  assert.equal(renderedKeys.length, 50, 'only the first 50 dropped rows render');
  assert.equal(renderedKeys.some((k) => k.startsWith('sample:s65|')), false, 's65 is past the rendered page');
  assert.equal(harmTile.children[1].textContent, '1', 'harm tile still counts s65 while Dropped is paginated');

  harmTile.click();
  const harmRows = Array.from(doc.querySelectorAll('.sh-entries .sh-rows > li.sh-harm'));
  assert.equal(harmRows.length, 1, 'harm tile filter renders s65 from full dropped list');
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
  const w = live({ query: '?tab=selfheals', width: 800 }, snapWith()), doc = w.document;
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
  const w = show(), doc = w.document;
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
  const w = v2({ query: '?tab=selfheals', width: 1200, extra: STUB_RO }), d = two();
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
  const w = live({ query: '?tab=selfheals&project=sample' }, snapWith({ entries: initEntries })), doc = w.document;
  const chipN = (k) => doc.querySelector(`.sh-chips .sh-chip[data-kind="${k}"] .sh-chip-n`).textContent;
  assert.deepEqual([chipN('all'), chipN('harm'), chipN('wait'), chipN('again'), chipN('cleanup')], ['4', '1', '1', '1', '0'], 'single-pass drawChips counts every kind and includes unknown-kind rows in All');

  // Expand Dropped entries and mark the first rendered dropped row so any patch(ul, ...) removes the sentinel attribute.
  doc.querySelector('.sh-foot .sh-dropped-link').click();
  const droppedRows = () => Array.from(doc.querySelectorAll('.sh-foot > .sh-dropped > li'));
  assert.equal(droppedRows().length, 50);
  const droppedFirst = droppedRows()[0];
  droppedFirst.dataset.untouched = '1';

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
    // 1. Clicking a row updates selection and detail without rebuilding any active row or re-patching Dropped.
    a2.querySelector('.sh-open').click();
    assert.equal(a2.classList.contains('is-selected'), true);
    assert.equal(a2.querySelector('.sh-open').getAttribute('aria-current'), 'true');
    assert.equal(a1.classList.contains('is-selected'), false);
    assert.match(doc.querySelector('.sh-detail .sh-detail-title').textContent, /the a2 row lags/);
    assert.equal(rowTitleFills, 0, 'row click does not re-run said() for unchanged active rows');
    assert.equal(svgRings, 0, 'row click does not recreate SVG rings for unchanged active rows');
    assert.equal(droppedNoteFills, 0, 'row click does not rebuild Dropped rows');
    assert.equal(droppedFirst.dataset.untouched, '1', 'row click does not re-patch Dropped rows');
    assert.deepEqual(keepNodes(a1), a1Nodes);
    assert.deepEqual(keepNodes(a2), a2Nodes);
    assert.deepEqual(keepNodes(a3), a3Nodes);
    assert.equal(harmBtn.textContent, 'Click again to file its own follow-up card', 'armed Queue harm card survives selection');

    // 2. Toggling checkboxes updates .checked and selection bar without rebuilding active rows or re-patching Dropped.
    for (const li of [a1, a2]) {
      const box = li.querySelector('.sh-check');
      box.checked = true;
      box.dispatchEvent(new w.Event('change'));
    }
    assert.equal(doc.querySelector('.sh-bar .sh-bar-n').textContent, '2 selected');
    assert.equal(rowTitleFills, 0, 'checkbox toggle does not re-run said() for unchanged active rows');
    assert.equal(svgRings, 0, 'checkbox toggle does not recreate SVG rings for unchanged active rows');
    assert.equal(droppedNoteFills, 0, 'checkbox toggle does not rebuild Dropped rows');
    assert.equal(droppedFirst.dataset.untouched, '1', 'checkbox toggle does not re-patch Dropped rows');

    // 3. Typing in Search keeps matching rows memoized and never re-patches Dropped.
    const search = doc.querySelector('.sh-search');
    search.value = 'a2';
    search.dispatchEvent(new w.Event('input'));
    assert.equal(doc.querySelectorAll('.sh-entries .sh-rows > li.sh-row').length, 1);
    assert.equal(row('a2'), a2);
    assert.deepEqual(keepNodes(row('a2')), a2Nodes, 'search keeps matching row DOM without rebuilding');
    assert.equal(rowTitleFills, 0, 'search does not rebuild matching unchanged row');
    assert.equal(svgRings, 0, 'search does not recreate SVG ring for matching unchanged row');
    assert.equal(droppedNoteFills, 0, 'search does not rebuild Dropped rows');
    assert.equal(droppedFirst.dataset.untouched, '1', 'search does not re-patch Dropped rows');
    search.value = '';
    search.dispatchEvent(new w.Event('input'));
    assert.equal(droppedNoteFills, 0, 'clearing search does not rebuild Dropped rows');
    assert.equal(droppedFirst.dataset.untouched, '1', 'clearing search does not re-patch Dropped rows');
  } finally {
    w.DASH_APP.text.fill = origFill;
    doc.createElementNS = origNS;
  }

  // 4. Live snapshot refresh invalidates rowSig on changed entry/fix data, prunes removed checked keys via Set,
  // and runs drawFoot(m) to update Dropped rows.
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
  assert.equal(droppedFirst.dataset.untouched, undefined, 'live refresh render() still runs drawFoot() and patches Dropped rows');
  assert.ok(droppedRows()[0].dataset.key.startsWith('sample:sNew|'), 'live refresh prepends new dropped entry');
  doc.querySelector('.sh-foot .sh-dropped-more [data-act="dropped-more"]').click();
  assert.equal(droppedRows().length, 56, 'Dropped Show more still runs drawFoot() to reveal remaining rows');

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
});
