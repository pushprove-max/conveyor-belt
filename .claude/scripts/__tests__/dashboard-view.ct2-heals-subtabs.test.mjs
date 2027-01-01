// SPDX-License-Identifier: Apache-2.0
// The Self-heals Board v2 subribbon views (SUBS.selfheals in parts/ct-shell-rules.js, parts/ct-shell.js,
// parts/heals-page.js, parts/heals-docs.js, parts/heals-dropped.js; issues 3667, 4673): six ribbon tabs with live counts,
// backward-compatible ?list=docs -> ?view=docs routing, KPI tile and area kind pill jumps into filtered Entries and
// Dropped & Harm, per-view empty state (keeping docs, audits with ssot/fallbacks/guards, tools and dropped usable at 0 active entries), Docs lazy
// render/rowSig/checks, and in-place refreshes.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { T0, full, deliver, next, refresh, settle, cases, cssAt } from './dashboard-view.helpers.mjs';
import { v2, live, snap, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, MIN = 60000;
const AT = new Date(T0 - DAY).toISOString();
const ENTRY = (id, area, extra = {}) => ({
  repo: 'sample', id, area, effect: 'self-heals', heal: 'wait', why: 'w', time: AT,
  finding: `[P2] src/${id}.js:4 the ${id} row lags`, ...extra,
});
const DROPPED = (id, why, extra = {}) => ({
  repo: 'sample', repoUrl: 'https://github.com/example/sample', id, area: 'area:board',
  effect: why === 'harm' ? 'harm' : 'self-heals', heal: 'wait', why: `why ${id}`, time: AT,
  finding: `[P1] src/${id}.js:4 the ${id} row lags`,
  dropped: { why, time: AT, ...(extra.dropped || {}) }, ...extra.rest,
});

function show(query = '?tab=selfheals', opts = {}) {
  const w = v2({ query }), d = full();
  const entries = opts.entries ?? [
    ENTRY('a1', 'area:board', { seen: new Date(T0 - MIN).toISOString(), sightings: 2 }),
    ENTRY('a2', 'area:board', { heal: 'again', time: new Date(T0 - 26 * DAY).toISOString() }),
    ENTRY('a3', 'area:engine', { heal: 'cleanup', check: { run: 'r1', time: AT, sha: 'abcdef1234', verdict: 'fixed-unchanged', why: 'Fixed', by: 'second', file: 'src/a3.js' } }),
  ];
  const docs = opts.docs ?? [ENTRY('d1', 'area:docs'), ENTRY('d2', 'area:guide')];
  const dropped = opts.dropped ?? [
    DROPPED('hFly', 'harm', { dropped: { filed: 'c-fly', ended: false, state: 'in flight', time: new Date(T0 - MIN).toISOString() } }),
    DROPPED('hBlk', 'harm', { dropped: { filed: 'c-blk', ended: false, state: 'blocked', time: new Date(T0 - 2 * MIN).toISOString() } }),
    DROPPED('xExp', 'expired', { dropped: { time: new Date(T0 - 3 * MIN).toISOString() } }),
  ];
  d.panels.declined.data.heals = [{
    repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: { time: AT, moved: 2, items: 5 },
    days: 30, areas: [], dropped, entries, docs: { areas: [], entries: docs },
    check: opts.check ?? null, fix: opts.fix ?? null,
    fixable: { ids: entries.map((e) => e.id), estimate: 0.05 },
  }];
  deliver(w, d);
  return w;
}
const $ = (w, sel) => w.document.querySelector(sel);
const shown = (n) => Boolean(n) && !n.closest('[hidden]');
const subTabs = (w) => Array.from(w.document.querySelectorAll('#subribbon [role="tab"]'), (b) => {
  const c = b.querySelector('.sub-count');
  return [b.dataset.sub, b.firstChild.textContent, c ? c.textContent : null, b.getAttribute('aria-selected')];
});
const activePane = (w) => Array.from(w.document.querySelectorAll('#panel-selfheals .sh-pane')).filter(shown).map((p) => p.dataset.view);

test('Harm or self-heals opens without first expanding the guide and returns focus on Done', () => {
  const w = show();
  const button = $(w, '.sh-head-side > [data-focus="about-link"]');
  button.click();
  assert.equal($(w, '.sh-about').open, false);
  assert.match($(w, '#sh-help').textContent, /Real bug does not expire/);
  $(w, '[data-act="help-done"]').click();
  assert.equal(w.document.activeElement, button);
});

test('Self-heals shortcuts stay in the active view and do not step while typing', async () => {
  const w = show('?tab=selfheals&view=entries', { entries: [
    ENTRY('one', 'area:a', { finding: '[P1] a.js:4 old value - How: stale - Fix: read again' }),
    ENTRY('two', 'area:b'),
  ] });
  const doc = w.document;
  // The first row must populate the panel before a key or click.
  assert.equal($(w, '.sh-row.is-selected').dataset.key, 'sample:one');
  assert.match($(w, '.sh-detail .sh-suggested').textContent, /read again/);
  assert.ok($(w, '.sh-detail [data-key="a.js:4 — old value"]'));
  key(w, 'j');
  assert.equal($(w, '.sh-row.is-selected').dataset.key, 'sample:two');
  key(w, 'k');
  assert.equal($(w, '.sh-row.is-selected').dataset.key, 'sample:one');
  for (const view of ['entries', 'docs', 'areas', 'tools', 'dropped']) {
    $(w, `#subribbon [data-sub="${view}"]`).click();
    await settle();
    key(w, '/');
    const field = $(w, `.sh-pane-${view} input[type=search]`);
    assert.equal(doc.activeElement, field);
    key(w, 'j', field);
    assert.equal($(w, '.sh-entries .is-selected').dataset.key, 'sample:one');
    field.value = 'absent';
    field.dispatchEvent(new w.Event('input'));
    assert.equal($(w, `.sh-pane-${view} .sh-row, .sh-pane-${view} .sh-area, .sh-pane-${view} .sh-sorted, .sh-pane-${view} .sh-dropped-list tbody tr`), null);
    if (view !== 'areas') {
      const reset = Array.from(field.parentElement.querySelectorAll('button')).find((b) => b.textContent === 'Reset filters');
      reset.click();
      assert.equal(field.value, '');
    }
  }
});

// A clean or combined audit used to lose its filters and scan controls.
test('All three audits keep their controls and read-only tabs with all projects shown', async () => {
  const d = full(T0);
  d.panels.declined.data.heals = ['sample', 'widgetshop'].map(repo => ({
    repo, days: 30, entries: [], dropped: [], docs: { entries: [] },
  }));
  const w = live({ query: '?tab=selfheals&view=ssot' }, d);
  for (const view of ['ssot', 'fallbacks', 'guards']) {
    $(w, `.sh-audits-hub [data-audit="${view}"]`).click();
    await settle();
    const pane = $(w, `.sh-pane-${view}`);
    assert.equal(pane.querySelectorAll('.vfy-kpi').length, 3);
    assert.equal(pane.querySelectorAll('.vfy-tabs button').length, 3);
    assert.ok(pane.querySelector('.vfy-scanbar .sh-ssot-run-btn').disabled);
    assert.ok(pane.querySelector('.sh-ssot-filters [data-cond="all"]'));
    pane.querySelector('.vfy-tabs button:last-child').click();
    assert.match(pane.querySelector('.sh-none').textContent, /No dismissed findings/);
    assert.equal(pane.querySelector('[data-act$="-restore"]'), null);
  }
});

// A combined audit must page across projects without enabling single-project actions.
test('Combined audit pages the first 50 verified findings and filters only by the exact condition', () => {
  const d = full(T0);
  d.panels.declined.data.heals = ['sample', 'widgetshop'].map((repo, i) => ({
    repo, days: 30, entries: [], dropped: [], docs: { entries: [] },
    ssot: { open: Array.from({ length: i ? 1 : 50 }, (_, n) => ({
      pairId: `pair-${n}`, summary: repo, condition: i ? 'Bypass' : 'Diverged',
    })) },
  }));
  const w = live({ query: '?tab=selfheals&view=ssot' }, d);
  const rows = () => w.document.querySelectorAll('.sh-ssot-detail');
  assert.equal(rows().length, 50);
  $(w, '.sh-ssot .sh-audit-pages button:last-child').click();
  assert.equal(rows().length, 1);
  assert.match($(w, '.sh-audit-pages').textContent, /51–51 of 51/);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-ssot [data-cond]'), b => b.dataset.cond),
    ['all', 'Diverged', 'Bypass', 'Exact copy']);
  $(w, '.sh-ssot [data-cond="Bypass"]').click();
  assert.equal(rows().length, 1);
  assert.equal(rows()[0].querySelector('.project-tag').dataset.project, 'widgetshop');
  assert.equal(rows()[0].querySelector('input'), null);
});

test('Docs area selection excludes filtered rows and Invert keeps checked rows outside the filter', () => {
  const w = show('?tab=selfheals&view=docs', { docs: [
    ENTRY('one', 'area:a', { check: { verdict: 'fixed-unchanged' } }), ENTRY('two', 'area:a'),
  ] });
  const bar = $(w, '.sh-docs .vfy-selbar');
  bar.querySelector('[data-act="pick-all"]').click();
  $(w, '.sh-docs [data-filter="fixed"]').click();
  assert.equal($(w, '.sh-docs-sweep').textContent, 'Review batch (1)');
  Array.from(bar.querySelectorAll('button')).find((b) => b.textContent === 'Invert').click();
  assert.equal($(w, '.sh-docs .vfy-dock .sh-bar-n').textContent, '1 selected');
  assert.equal($(w, '.sh-doc .sh-check').checked, false);
  bar.querySelector('[data-act="pick-clear"]').click();
  $(w, '.sh-docs-head .sh-check').click();
  assert.equal(bar.querySelector('[data-act="pick-clear"]').textContent, 'Clear (1)');
});

test('finishing a fix run keeps the step times visible beside the results', () => {
  const steps = ['fixer', 'checks', 'judge', 'second'].map((name, i) => ({
    name, started: new Date(T0 - MIN).toISOString(), ended: AT, sessionSec: 10 + i, checkSec: 5 + i,
  }));
  const w = show('?tab=selfheals&view=tools', { fix: { state: 'done', ended: AT, steps, counts: {}, models: {}, entries: [] } });
  steps.forEach(({ name, sessionSec, checkSec }) => {
    const line = $(w, `.sh-fixrun-steps [data-step="${name}"] .sh-row-meta`).textContent;
    assert.match(line, new RegExp(`.+ – .+ · Sessions ${sessionSec} s · Checks ${checkSec} s`));
  });
});

test('switching to all projects keeps both tool results visible and disarms project actions', () => {
  const w = show('?tab=selfheals&view=tools'), d = full();
  $(w, '.sh-check-btn').click();
  const run = { state: 'done', ended: AT, entries: [], counts: { open: 3, judgeLanded: 1, secondLanded: 1 } };
  d.panels.declined.data.heals = [
    { repo: 'sample', check: { ...run, usd: 0.25 }, fix: { ...run, usd: 1.5 } },
    { repo: 'other', check: { ...run, usd: 0.5 } },
  ];
  next(w, d);
  const [check, fix] = w.document.querySelectorAll('.sh-tool-item');
  const texts = (el, sel) => Array.from(el.querySelectorAll(sel), (n) => n.textContent);
  assert.deepEqual(texts(check, '.sh-chips .chip'), ['First reader', 'Second reader', 'Reconcile verdicts']);
  assert.deepEqual(texts(fix, '.sh-chips .chip'), ['Pick comment entries', 'Fixer edits worktree', 'Judge verifies diffs', 'Ready to land']);
  assert.deepEqual(texts(check, '.vfy-kpi-val'), ['—', '3', '—', '$0.25', '—', '3', '—', '$0.50']);
  assert.deepEqual(texts(fix, '.vfy-kpi-val'), ['2', '0', '0', '$1.50']);
  assert.match(fix.querySelector('[data-key="other"]').textContent, /other.*No run recorded/);
  for (const sel of ['.sh-check-btn', '.sh-fixrun-btn', '.sh-audit']) {
    const b = $(w, sel);
    assert.ok(b.disabled && shown(b));
    assert.match(b.textContent, /Choose sample or other first/);
  }
});

test('Land the saved work needs two clicks and disappears after pruning', async () => {
  const id = 'ab1234567890', sel = '[data-act="heals-fix-land"]';
  const fix = { id, state: 'done', ended: AT, counts: { open: 1 }, models: {},
    landing: [{ step: 'judge', landed: false, kept: true }],
    entries: [{ result: 'open', judge: { grade: 'correct' }, proof: { pass: true } }] };
  const w = show('?tab=selfheals&view=tools', { fix });
  const b = $(w, sel);
  assert.equal(b.textContent, 'Land the saved work');
  b.click();
  assert.match(b.textContent, /1 entry/);
  assert.equal(w.posts.length, 0);
  b.click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'heals-fix-land', args: [id], repo: 'sample' }]);
  const d = full();
  fix.landing[0].kept = false;
  d.panels.declined.data.heals = [{ repo: 'sample', fix, entries: [], areas: [], dropped: [] }];
  refresh(w);
  deliver(w, d);
  assert.equal($(w, sel), null);
});

// The Self-heals panel repeated the page title above its active count on every view.
test('Self-heals keeps the active count without repeating the page title', () => {
  const w = show();
  assert.equal($(w, '#page-title').textContent, 'Overview & Areas');
  const facts = $(w, '.sh-head .vfy-head');
  assert.match(facts.textContent, /3 active self-heals/);
  assert.doesNotMatch(facts.textContent, /Overview & Areas/);
});

// Bug it catches (#3667, #4673): Self-heals lacked the six Board v2 .subribbon tabs with live counts, left the old inline
// 2-tab bar, failed to switch panes cleanly on ribbon clicks, or broke backward-compatible ?list=docs -> ?view=docs routing.
test('Subribbon: six tabs with live counts switch panes and preserve ?list=docs -> ?view=docs routing', async () => {
  const w = show();
  assert.equal($(w, '#subribbon').hidden, false, 'Self-heals shows the Board v2 subribbon');
  assert.equal($(w, '.sh-head + [role="tablist"]'), null, 'old inline 2-tab bar is removed');
  assert.deepEqual(subTabs(w), [
    ['areas', 'Overview & Areas', '2', 'true'],
    ['entries', 'Entries', '3', 'false'],
    ['docs', 'Docs', '2', 'false'],
    ['audits', 'Code Audits', null, 'false'],
    ['tools', 'Checks & Auto-Fix', null, 'false'],
    ['dropped', 'Dropped & Harm', '3', 'false'],
  ]);
  assert.deepEqual(activePane(w), ['areas']);
  assert.equal(shown($(w, '.sh-tiles')), true);
  assert.equal(shown($(w, '.sh-entries')), false);

  for (const sub of ['entries', 'docs', 'audits', 'tools', 'dropped', 'areas']) {
    $(w, `#subribbon [data-sub="${sub}"]`).click();
    await settle();
    assert.equal(new URL(w.location.href).searchParams.get('view'), sub, `clicking ${sub} updates ?view=`);
    assert.deepEqual(activePane(w), sub === 'audits' ? ['audits', 'security'] : [sub], `${sub} pane is visible alone`);
  }

  // Checks & Auto-Fix houses the three tool buttons and sort log outside the daily header.
  $(w, '#subribbon [data-sub="tools"]').click();
  await settle();
  assert.equal($(w, '.sh-head .sh-check-btn'), null, 'Check button is no longer in the daily header');
  assert.equal($(w, '.sh-head .sh-fixrun-btn'), null, 'Fix button is no longer in the daily header');
  assert.equal($(w, '.sh-head .sh-audit'), null, 'Audit button is no longer in the daily header');
  assert.equal($(w, '.sh-head .sh-sorted'), null, 'sort log is no longer in the daily header');
  assert.equal(shown($(w, '.sh-pane-tools .sh-check-btn')), true);
  assert.equal(shown($(w, '.sh-pane-tools .sh-fixrun-btn')), true);
  assert.equal(shown($(w, '.sh-pane-tools .sh-audit')), true);
  assert.match($(w, '.sh-pane-tools .sh-sorted').textContent, /moved 2 of 5/);

  // Backward-compatible ?list=docs opens Docs and normalizes the address to ?view=docs.
  const wDocs = show('?tab=selfheals&list=docs');
  assert.equal(new URL(wDocs.location.href).searchParams.get('view'), 'docs');
  assert.equal(new URL(wDocs.location.href).searchParams.get('list'), null);
  assert.deepEqual(activePane(wDocs), ['docs']);
  assert.equal(shown($(wDocs, '.sh-docs-area')), true);
});

test('Grey area surfaces, missing ready stripe and smaller harm box override the approved styles', async () => {
  const entries = Array.from({ length: 10 }, (_, i) => ENTRY('b' + i, 'area:board'));
  const w = show('?tab=selfheals', { entries: [...entries, ENTRY('e', 'area:engine')] });
  const style = w.document.createElement('style');
  style.textContent = cssAt(1280).replaceAll('var(--surface)', 'white').replaceAll('var(--surface-2)', 'silver')
    .replaceAll('var(--accent)', 'blue').replaceAll('var(--border)', 'black');
  w.document.head.append(style);
  const box = selector => w.getComputedStyle($(w, selector));
  const ready = box('[data-group="ready"] .sh-area'), below = box('[data-group="below"] .sh-area');
  assert.equal(ready.borderLeft, '4px solid rgb(0, 0, 255)');
  assert.equal(below.borderLeftWidth, '1px');
  for (const card of [ready, below]) assert.equal(card.backgroundColor, 'rgb(255, 255, 255)');
  $(w, '#subribbon [data-sub="dropped"]').click();
  await settle();
  const harm = box('.sh-harm-section');
  assert.deepEqual([harm.padding, harm.backgroundColor], ['16px', 'rgb(255, 255, 255)']);
});

test('Board guide misplaces the check chip and combines the fixed reason with the issue link', async () => {
  const w = show('?tab=selfheals&view=entries', { dropped: [DROPPED('fixed', 'fixed', { dropped: { filed: 77 } })] });
  const chip = $(w, '.sh-entries .sh-kind + .sh-row-area + .chip');
  assert.equal(chip.textContent, 'Check: fixed, file unchanged');
  $(w, '#subribbon [data-sub="dropped"]').click();
  await settle();
  const table = $(w, '.sh-dropped-list table');
  const cell = label => table.tBodies[0].rows[0].cells[Array.from(table.querySelectorAll('th'), th => th.textContent).indexOf(label)];
  assert.equal(cell('Reason').textContent, 'fixed on main');
  assert.equal(cell('Issue / Card').querySelector('a').textContent, '#77');
  const guide = readFileSync(new URL('../../../docs/board.md', import.meta.url), 'utf8');
  assert.ok(guide.includes('After the kind and area of a checked entry'));
  assert.ok(/\*\*Reason\*\*[^.]*fixed on main[^.]*\*\*Issue \/ Card\*\*[^.]*#77/.test(guide));
});

// Bug it catches (#3667): KPI tiles and Ready/Below area kind pills failed to jump into filtered Entries or Dropped & Harm,
// failed to split Ready to batch (>=10) and Below threshold area cards, or formatted Area menu labels differently from areaOf().
test('Tile and pill jumps: KPI tiles route to filtered Entries or Dropped & Harm, area pills route to filtered Entries', async () => {
  const readyBoard = Array.from({ length: 10 }, (_, i) => ENTRY(`b${i}`, 'area:board', {
    heal: i === 0 ? 'again' : 'wait',
    ...(i === 1 ? { seen: new Date(T0 - MIN).toISOString(), sightings: 2 } : {}),
    ...(i === 2 ? { time: new Date(T0 - 26 * DAY).toISOString() } : {}),
  }));
  const belowEngine = [
    ENTRY('e1', 'area:engine/review', { heal: 'cleanup', check: { run: 'r1', time: AT, sha: 'abcdef1234', verdict: 'fixed-unchanged', why: 'Fixed', by: 'second', file: 'src/e1.js' } }),
    ENTRY('e2', null, { heal: 'wait' }),
  ];
  const w = show('?tab=selfheals', { entries: [...readyBoard, ...belowEngine] });

  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-area-group[data-group="ready"] .sh-area'), (c) => c.dataset.area), ['area:board']);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-area-group[data-group="below"] .sh-area'), (c) => c.dataset.area), ['area:engine/review', '']);

  assert.deepEqual(Array.from(w.document.querySelectorAll('.vfy-kpis.cols-6 button'), b => b.dataset.tile),
    ['on', 'ready', 'seen', 'leaving', 'unchanged', 'harm']);
  assert.equal($(w, '.sh-distribution .sh-k-wait').style.flexGrow, '9');
  assert.match($(w, '.sh-tile[data-tile="ready"]').textContent, /1 area10 entries ready now/);
  assert.deepEqual(Array.from($(w, '.sh-age-bar').children, el => el.style.flexGrow), ['9', '1']);
  $(w, '[data-tile="ready"]').click();
  assert.ok(w.document.activeElement.closest('[data-group="ready"]'), 'Ready tile reaches the first batch');

  // Seen again tile jumps to Entries filtered to seen entries.
  $(w, '.sh-tile[data-tile="seen"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'entries');
  assert.deepEqual(activePane(w), ['entries']);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-entries .sh-row'), (r) => r.dataset.key), ['sample:b1']);
  assert.match($(w, '.sh-filter').textContent, /seen again/);

  // Fixed, file unchanged tile jumps to Entries filtered to unchanged entries.
  $(w, '#subribbon [data-sub="areas"]').click();
  await settle();
  $(w, '.sh-tile[data-tile="unchanged"]').click();
  await settle();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-entries .sh-row'), (r) => r.dataset.key), ['sample:e1']);

  // Harm tile jumps to Dropped & Harm with blocked harm cards promoted first.
  $(w, '#subribbon [data-sub="areas"]').click();
  await settle();
  $(w, '.sh-tile[data-tile="harm"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'dropped');
  assert.deepEqual(activePane(w), ['dropped']);
  const harmIds = Array.from(w.document.querySelectorAll('.sh-harm-list > li'), (li) => li.dataset.key.split('|')[0]);
  assert.deepEqual(harmIds, ['sample:hBlk', 'sample:hFly'], 'blocked harm card promoted ahead of in-flight card');
  assert.ok($(w, '.sh-harm-list > li:first-child [data-act="harm-again"]'), 'stuck harm card exposes Queue again');

  $(w, '.sh-harm-section .sh-chip').click();
  assert.equal(w.document.querySelectorAll('.sh-harm-list .vfy-card.sev-P1').length, 1);
  assert.ok($(w, '.sh-harm-list [data-act="harm-again"]'));
  assert.ok($(w, '.sh-dropped-list [data-key="src/xExp.js:4 — the xExp row lags"]'));

  // Area kind pill jumps to Entries filtered to that area and kind, syncing Area select and kind chip.
  $(w, '#subribbon [data-sub="areas"]').click();
  await settle();
  $(w, '.sh-area[data-area="area:board"] button.sh-kind[data-kind="again"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'entries');
  assert.equal($(w, '.sh-area-filter').value, 'area:board');
  assert.equal($(w, '.sh-chip[data-kind="again"]').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-entries .sh-row'), (r) => r.dataset.key), ['sample:b0']);

  // Clearing the pill filter restores all entries, and Area menu options match areaOf() group/name labels.
  $(w, '.sh-filter .sh-filter-clear').click();
  await settle();
  assert.equal($(w, '.sh-area-filter').value, 'all');
  assert.deepEqual(Array.from($(w, '.sh-area-filter').options, (o) => [o.value, o.textContent]), [
    ['all', 'All areas'],
    ['area:board', 'board'],
    ['area:engine/review', 'Engine › review'],
    ['', 'No area'],
  ]);
  assert.equal(w.document.querySelectorAll('.sh-entries .sh-row').length, 12);
});

// Bug it catches (#3667): when active self-heals are empty, the whole destination was replaced by an empty screen,
// blocking access to Docs, SSOT Drift, Checks & Auto-Fix, and Dropped & Harm.
test('Per-view empty state: 0 active entries shows empty state inside areas and entries while keeping docs, ssot, fallbacks, guards, tools and dropped usable', async () => {
  const w = show('?tab=selfheals', { entries: [] });
  assert.equal(shown($(w, '.sh-pane-areas .state-empty')), true, 'areas shows per-view empty state');
  assert.equal(shown($(w, '.sh-pane-areas .sh-tiles')), true, 'areas still shows KPI strip including Harm count');
  assert.equal($(w, '.sh-tile[data-tile="harm"] .sh-tile-n').textContent, '2');

  $(w, '#subribbon [data-sub="entries"]').click();
  await settle();
  assert.equal(shown($(w, '.sh-pane-entries .state-empty')), true, 'entries shows per-view empty state');
  assert.equal(shown($(w, '.sh-entries-work')), false, 'entries hides toolbar and split when empty');

  $(w, '#subribbon [data-sub="docs"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-docs .state-empty'), null);
  assert.equal(w.document.querySelectorAll('.sh-docs .sh-doc').length, 2, 'Docs stays usable at 0 active entries');

  $(w, '#subribbon [data-sub="audits"]').click();
  await settle();
  assert.equal(shown($(w, '.sh-pane-security [data-act="security-run"]')), true, 'Code Audits stays usable at 0 active entries');

  $(w, '#subribbon [data-sub="tools"]').click();
  await settle();
  assert.equal(shown($(w, '.sh-pane-tools .sh-check-btn')), true, 'Tools stays usable at 0 active entries');
  assert.match($(w, '.sh-pane-tools .sh-sorted').textContent, /moved 2 of 5/);

  $(w, '#subribbon [data-sub="dropped"]').click();
  await settle();
  assert.equal(w.document.querySelectorAll('.sh-harm-list > li').length, 2, 'Dropped & Harm stays usable at 0 active entries');
  assert.equal(w.document.querySelectorAll('.sh-dropped-list tbody > tr').length, 3);

  // Reason filter chip in Dropped & Harm narrows dropped history in place.
  $(w, '.sh-dropped-chips [data-why="expired"]').click();
  await settle();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-dropped-list tbody > tr'), (li) => li.dataset.key.split('|')[0]), ['sample:xExp']);
});

// Bug it catches (#3667): live refreshes rebuilt pane DOM nodes, lost the active subribbon view, or disarmed Queue again
// in Dropped & Harm.
test('In-place refresh: live snapshots keep DOM nodes, active view, and armed controls across views', async () => {
  const snapWith = (suffix = '', extra = {}) => {
    const d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [ENTRY('a1', 'area:board', { finding: `[P2] src/a1.js:4 row one${suffix}` }), ENTRY('a2', 'area:engine')],
      docs: { areas: [], entries: [ENTRY('d1', 'area:docs')] },
      dropped: [DROPPED('hBlk', 'harm', { dropped: { filed: 'c-blk', ended: false, state: 'blocked', time: AT } })],
      ...extra,
    }];
    return d;
  };
  const w = live({ query: '?tab=selfheals&view=areas' }, snapWith());
  const areaCard = $(w, '.sh-area[data-area="area:board"]');
  const tile = $(w, '.sh-tile[data-tile="on"]');
  snap(w, snapWith(' updated'));
  assert.equal($(w, '.sh-area[data-area="area:board"]'), areaCard, 'area card keeps its DOM node on live refresh');
  assert.equal($(w, '.sh-tile[data-tile="on"]'), tile, 'KPI tile keeps its DOM node on live refresh');
  assert.deepEqual(activePane(w), ['areas']);

  $(w, '#subribbon [data-sub="entries"]').click();
  await settle();
  const rowA1 = $(w, '.sh-entries .sh-row[data-key="sample:a1"]');
  snap(w, snapWith(' twice'));
  assert.equal($(w, '.sh-entries .sh-row[data-key="sample:a1"]'), rowA1, 'entry row keeps its DOM node on live refresh');
  assert.match(rowA1.querySelector('.sh-row-title').textContent, /row one twice/);

  $(w, '#subribbon [data-sub="dropped"]').click();
  await settle();
  const harmRow = $(w, '.sh-harm-list > li');
  const againBtn = harmRow.querySelector('[data-act="harm-again"]');
  againBtn.click();
  assert.equal(againBtn.textContent, 'Click again to queue its card');
  snap(w, snapWith(' thrice'));
  assert.equal($(w, '.sh-harm-list > li'), harmRow, 'promoted harm row keeps its DOM node on live refresh');
  assert.equal($(w, '.sh-harm-list > li [data-act="harm-again"]'), againBtn, 'armed Queue again keeps its DOM node');
  assert.equal(againBtn.textContent, 'Click again to queue its card', 'armed Queue again stays armed');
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

// Bug it catches (#3637): hidden Docs pane built Docs DOM while inactive, rebuilt unchanged Docs rows on checkbox
// toggle or failed to invalidate rowSig on entry/check/date changes, or left stale keys in picks after a snapshot removed them.
test('Docs lazy render, rowSig memoization, and Set picks pruning: hidden Docs builds zero DOM until opened and skips rebuilding unchanged rows', async () => {
  const checkOf = (verdict, time = AT, extra = {}) => ({ run: 'r1', time, sha: 'abcdef1234', verdict, why: 'The page now names the flag.', by: 'second', ...extra });
  const mkDoc = (id, area, idx, extra = {}) => ({
    ...ENTRY(id, area),
    time: new Date(T0 - (idx + 1) * MIN).toISOString(),
    finding: `[P3] docs/${id}.md:4 the ${id} page leaves out a flag`,
    ...extra,
  });
  const snapWith = (docs) => {
    const d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
      entries: [ENTRY('a1', 'area:board')],
      docs: { areas: [], entries: docs },
    }];
    return d;
  };
  const docsInit = [
    mkDoc('d0', 'area:docs', 0, { check: checkOf('fixed-unchanged', AT, { file: 'docs/d0.md' }) }),
    mkDoc('d1', 'area:docs', 1, { check: checkOf('open', new Date(T0 - MIN).toISOString()) }),
    ...Array.from({ length: 58 }, (_, i) => mkDoc(`d${i + 2}`, 'area:docs', i + 2)),
    ...Array.from({ length: 5 }, (_, i) => mkDoc(`g${i}`, 'area:guide', i)),
  ];

  // 1. Opening on Overview & Areas builds zero Docs DOM, including across a live refresh.
  const w = v2({ query: '?tab=selfheals' }), doc = w.document;
  deliver(w, snapWith(docsInit));
  assert.equal($(w, '#subribbon [data-sub="docs"] .sub-count').textContent, '65');
  assert.equal($(w, '.sh-pane-docs .sh-docs'), null, 'hidden Docs builds no .sh-docs container');
  assert.equal(doc.querySelectorAll('.sh-docs-area').length, 0, 'hidden Docs builds no area sections');
  assert.equal(doc.querySelectorAll('.sh-doc').length, 0, 'hidden Docs builds zero row nodes');
  refresh(w);
  deliver(w, snapWith(docsInit));
  assert.equal($(w, '.sh-pane-docs .sh-docs'), null, 'live refresh while Docs is hidden still builds zero Docs DOM');

  // 2. Switching to Docs renders lazily and paginates large areas at 50 rows while leaving small areas unpaginated.
  $(w, '#subribbon [data-sub="docs"]').click();
  await settle();
  const docsArea = $(w, '.sh-docs-area[data-area="area:docs"]');
  const guideArea = $(w, '.sh-docs-area[data-area="area:guide"]');
  assert.equal(docsArea.querySelectorAll('.sh-doc').length, 50, 'area:docs renders first 50 rows of 60');
  assert.equal(docsArea.querySelector('.show-more .show-more-count').textContent, 'Showing 50 of 60');
  assert.equal(guideArea.querySelectorAll('.sh-doc').length, 5, 'small area renders all 5 rows');
  assert.equal(guideArea.querySelector('.show-more').hidden, true, 'small area hides pagination bar');

  const d0Row = () => $(w, '.sh-doc[data-key="sample:d0"]');
  const d1Row = () => $(w, '.sh-doc[data-key="sample:d1"]');
  const d2Row = () => $(w, '.sh-doc[data-key="sample:d2"]');
  const d0Title = d0Row().querySelector('.sh-row-title'), d2Title = d2Row().querySelector('.sh-row-title');
  const dropBtn = d0Row().querySelector('[data-act="heals-fixed"]');
  dropBtn.click();
  assert.equal(dropBtn.textContent, 'Click again to drop it as fixed', 'Drop as fixed armed on d0');

  // 3. Checkbox toggles and Show more skip rebuilding unchanged Docs rows via rowSig.
  let docTitleFills = 0;
  const origFill = w.DASH_APP.text.fill;
  w.DASH_APP.text.fill = function (el, ...rest) {
    if (el && el.classList && el.classList.contains('sh-row-title') && el.closest && !el.closest('.sh-entries')) docTitleFills += 1;
    return origFill.call(this, el, ...rest);
  };
  try {
    docsArea.querySelector('.show-more [data-act="list-more"]').click();
    await settle();
    assert.equal(docsArea.querySelectorAll('.sh-doc').length, 60, 'Show 50 more reveals remaining 10 rows');
    assert.equal(docsArea.querySelector('.show-more .show-more-count').textContent, 'Showing all 60');
    assert.equal(docTitleFills, 10, 'Show 50 more builds only the 10 newly revealed rows, skipping the 50 unchanged ones');
    assert.equal(d0Row().querySelector('.sh-row-title'), d0Title);

    docTitleFills = 0;
    for (const li of [d0Row(), d1Row()]) {
      const box = li.querySelector('.sh-check');
      box.checked = true;
      box.dispatchEvent(new w.Event('change'));
    }
    await settle();
    assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '2 selected');
    assert.equal(docTitleFills, 0, 'row checkbox toggles skip rebuilding unchanged Docs rows');
    assert.equal(d0Row().querySelector('.sh-row-title'), d0Title);
    assert.equal(d2Row().querySelector('.sh-row-title'), d2Title);
    assert.equal(dropBtn.textContent, 'Click again to drop it as fixed', 'armed Drop as fixed survives checkbox toggle');

    const guideAll = guideArea.querySelector('.sh-docs-head .sh-check');
    guideAll.checked = true;
    guideAll.dispatchEvent(new w.Event('change'));
    await settle();
    assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '7 selected');
    assert.equal(docTitleFills, 0, 'area checkbox toggle skips rebuilding unchanged Docs rows');

    // 4. Switching back to Overview & Areas skips drawDocs during live refreshes, while Set-pruning picks.
    $(w, '#subribbon [data-sub="areas"]').click();
    await settle();
    const docsNext = [
      mkDoc('d0', 'area:docs', 0, { finding: '[P2] docs/d0.md:9 the d0 page updated', check: checkOf('fixed-unchanged', AT, { file: 'docs/d0.md' }) }),
      mkDoc('d2', 'area:docs', 2, { check: checkOf('open', new Date(T0 - MIN).toISOString()) }),
      ...docsInit.slice(3),
    ];
    refresh(w);
    deliver(w, snapWith(docsNext));
    assert.equal(docTitleFills, 0, 'live refresh while Docs is hidden does zero Docs DOM work');
  } finally {
    w.DASH_APP.text.fill = origFill;
  }

  // 5. Reopening Docs reflects Set-pruned picks and rowSig invalidation for changed rows without rebuilding unchanged ones.
  $(w, '#subribbon [data-sub="docs"]').click();
  await settle();
  assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '6 selected', 'Set pruning dropped removed d1 and kept d0 + 5 guide rows');
  assert.equal(d1Row(), null);
  assert.match(d0Row().querySelector('.sh-row-title').textContent, /the d0 page updated/, 'rowSig invalidates when Docs finding changes');
  assert.match(d2Row().querySelector('.sh-row-meta').textContent, /Check: open/, 'rowSig invalidates when Docs check chip changes');

  // 6. Changing Preferences > Date invalidates Docs rowSig so check chips redraw in the new date format.
  const beforeDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.ok(d2Row().querySelector('.sh-row-meta').textContent.includes(`Check: open · ${beforeDate}`));
  doc.querySelector('#customize-open').click();
  const ddmm = doc.querySelector('#customize input[name="choice-date"][value="dd/mm/yyyy"]');
  ddmm.checked = true;
  ddmm.dispatchEvent(new w.Event('change', { bubbles: true }));
  const afterDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.notEqual(afterDate, beforeDate);
  assert.ok(d2Row().querySelector('.sh-row-meta').textContent.includes(`Check: open · ${afterDate}`), 'Docs rowSig invalidates when Preferences > Date changes');
});

// Bug it catches (#3820): Dropped & Harm badge, header, and footer showed only the bounded snapshot length instead of
// droppedTotal, omitted the not-loaded notice, or wrongly claimed the loaded set was the newest N entries.
test('Dropped & Harm: badge, header, and footer show droppedTotal and not-loaded notice when capped', async () => {
  const showDropped = (droppedTotal) => {
    const w = v2({ query: '?tab=selfheals&view=dropped' }), d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [], docs: { areas: [], entries: [] },
      dropped: [DROPPED('d1', 'expired'), DROPPED('d2', 'fixed')],
      ...(droppedTotal !== undefined ? { droppedTotal } : {}),
    }];
    deliver(w, d);
    return w;
  };
  const capped = showDropped(250);
  assert.equal($(capped, '#subribbon [data-sub="dropped"] .sub-count').textContent, '250');
  assert.equal($(capped, '.sh-dropped-section .sh-section-count').textContent, '250 (2 loaded)');
  assert.equal($(capped, '.sh-dropped-more').hidden, false);
  assert.equal($(capped, '.sh-dropped-count').textContent, '248 not loaded');
  assert.equal($(capped, '.sh-dropped-more-btn').hidden, true);

  const exact = showDropped(2);
  assert.equal($(exact, '#subribbon [data-sub="dropped"] .sub-count').textContent, '2');
  assert.equal($(exact, '.sh-dropped-section .sh-section-count').textContent, '2');
  assert.equal($(exact, '.sh-dropped-more').hidden, true);

  const legacy = showDropped(undefined);
  assert.equal($(legacy, '#subribbon [data-sub="dropped"] .sub-count').textContent, '2');
  assert.equal($(legacy, '.sh-dropped-section .sh-section-count').textContent, '2');
  assert.equal($(legacy, '.sh-dropped-more').hidden, true);
});
