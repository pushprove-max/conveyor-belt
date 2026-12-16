// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's page (parts/heals-page.js) and its batch sheet (parts/heals-sheet.js): the area card's age bar
// with a Self-heals expiry under 3 days, the tab's count kept for the whole part while the panel counts the project
// Show picks, the focus after the sheet's Add, and a sheet of a project Show no longer shows. No other file owns these.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page, two projects).
import assert from 'node:assert/strict';
import { T0, deliver, settle, cases } from './dashboard-view.helpers.mjs';
import { v2, two, live, snap, coreOf } from './dashboard-view.ct2-helpers.mjs';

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
