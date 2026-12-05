// SPDX-License-Identifier: Apache-2.0
// The top row's figures (issue 2959: parts/ct-top.js, index.html #top-figs) on Control Tower v2's page, in jsdom, one
// page a width: Needs you in row 1 at 0 at 1100px and less with no Needs you tile in the KPI row there, Cost today and
// the feed's state in row 1 from 560 to 700px, and each figure one element of the page. jsdom lays nothing out: a case
// that needs row 1 to overflow gives the row's box its widths. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { full, deliver, next, cases, read, settle, tick, pending, iso, T0 } from './dashboard-view.helpers.mjs';
import { v2, $, resizeTo } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page at width px on Overview, with Needs you at 0; before: a script run before the page's files; d: its data.
function page(width, before = '', d = full()) {
  Object.assign(d.panels.needs.data.cards, { waiting: [], blocked: [], opened: [], asks: [] });
  const w = v2({ tab: 'overview', width, before });
  deliver(w, d);
  return w;
}
const row1 = (w) => $(w, '.topbar .top-right');
const kpi = (w) => $(w, '#kpi-strip');
const cost = (w) => $(w, 'a.stat[data-stat="today"]');
const feed = (w) => $(w, '.kpi-strip-meta');
// Where each figure is: 'row1', 'kpi' or 'none'.
const where = (el, w) => (!el || !el.isConnected ? 'none' : row1(w).contains(el) ? 'row1' : kpi(w).contains(el) ? 'kpi' : 'elsewhere');
// How many times each of the three figures is in the page: the Needs you count (the pill and the KPI tile), the Cost
// today tile (and its label) and the feed's state (its block, its mark).
function counts(w) {
  const all = (sel) => w.document.querySelectorAll(sel).length;
  return { needs: all('#pill-needs') + all('a.stat[data-stat="needs"]'), cost: all('a.stat[data-stat="today"]'),
    costLabel: Array.from(w.document.querySelectorAll('.stat-label')).filter((e) => e.textContent === 'Cost today').length,
    feed: all('.kpi-strip-meta'), feedMark: all('#status .chip') };
}
// The check mark's shape, from its one source (app.js ICONS.ok).
const CHECK = /\bok: '([^']+)'/.exec(read('app.js'))[1];
// Needs you at 0, as the pill draws it: where it is, calm (the class zero), its words and 0, not hidden (it or a box
// round it), and its icon the check mark.
const calm = (w) => {
  const p = $(w, '#pill-needs'), mark = p.querySelector('svg.ico path');
  return [where(p, w), p.classList.contains('zero'), p.getAttribute('aria-label'), p.querySelector('.ct-mono').textContent,
    p.closest('[hidden]') === null ? 'shown' : 'hidden', mark && mark.getAttribute('d') === CHECK ? 'check' : 'no check'];
};
const CALM = ['row1', true, 'Needs you: 0', '0', 'shown', 'check'];
// The window made width px wide, as a resize of the browser (its height kept).
const resize = (w, width) => resizeTo(w, width, w.innerHeight);
// A script for page(): row 1's box is 200px wide, and its content 300px while it holds the feed's state and when (a
// test of the row's box, `this`) holds, else 100px: row 1 has room for the feed's state only while when is false.
const tightWhen = (when) => `Object.defineProperty(HTMLElement.prototype, 'scrollWidth', { configurable: true, get() {
    return this.classList.contains('top-right') ? (this.querySelector('.kpi-strip-meta') && (${when}) ? 300 : 100) : 0; } });
  Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, get() { return this.classList.contains('top-right') ? 200 : 0; } });`;

// Bugs it catches: on a phone (390px), Needs you at 0 left out of row 1 or a second Needs you count in the KPI row;
// Cost today or the feed's state moved up where row 1 has no room for them; a figure drawn twice.
test('390px: Needs you at 0 is calm in row 1, no Needs you tile, Cost today and the feed\'s state stay in the KPI row', () => {
  const w = page(390);
  assert.deepEqual(calm(w), CALM, 'Needs you, calm at 0, in row 1');
  assert.equal(where($(w, 'a.stat[data-stat="needs"]'), w), 'none', 'no Needs you tile in the KPI row');
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['kpi', 'kpi'], 'the cost and the feed\'s state in the KPI row, not in row 1');
  assert.deepEqual(counts(w), { needs: 1, cost: 1, costLabel: 1, feed: 1, feedMark: 1 }, 'each figure once');
});

// Bugs it catches: at 660px (the owner's device) Cost today and the feed's state left in the KPI row while row 1 has
// room, or copied up so the page shows them twice; the cost in row 1 whose press skips the shell's jump (the view's
// address not written, as the tile's press in the KPI row writes it).
test('660px: Cost today and the feed\'s state are in row 1 and not in the KPI row, each once, and the cost\'s press opens its view', () => {
  const w = page(660);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'row1'], 'both in row 1');
  assert.equal($(w, '#top-figs').firstElementChild, cost(w), 'the cost first, the feed\'s state after it');
  assert.equal(kpi(w).querySelector('a.stat[data-stat="today"], .kpi-strip-meta, #status'), null, 'neither in the KPI row');
  assert.deepEqual(calm(w), CALM, 'Needs you, calm at 0, in row 1');
  assert.deepEqual(counts(w), { needs: 1, cost: 1, costLabel: 1, feed: 1, feedMark: 1 }, 'each figure once');
  const to = new URL(cost(w).getAttribute('href'), w.location.href);
  assert.equal(to.searchParams.get('view'), 'cost', 'the tile has the shell\'s link to the cost\'s view');
  cost(w).click();
  assert.equal(w.location.href, `${to.origin}${to.pathname}${to.search}`, 'the press writes the address of the cost\'s view, as the tile\'s link');
  assert.equal(w.document.documentElement.dataset.ctSub, 'cost', 'the cost\'s view is in view');
});

// Bug it catches: a row 1 that wraps on a long cost or fault word: the feed's state must go back to the KPI row first,
// then the cost. The row's box says it is too narrow for both (its content is wider than its box) but has room for
// the cost alone.
test('660px with room for the cost alone: the feed\'s state goes back to the KPI row, the cost stays in row 1', () => {
  const stub = `Object.defineProperty(HTMLElement.prototype, 'scrollWidth', { configurable: true, get() {
    return this.classList.contains('top-right') ? (this.querySelector('.kpi-strip-meta') ? 300 : this.querySelector('.stat') ? 200 : 100) : 0; } });
  Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, get() { return this.classList.contains('top-right') ? 200 : 0; } });`;
  const w = page(660, stub);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'kpi']);
  assert.deepEqual(counts(w), { needs: 1, cost: 1, costLabel: 1, feed: 1, feedMark: 1 }, 'each figure once');
});

// Bug it catches: a cost kept in row 1 that has no room for it alone (row 1 wraps), or put back out of its place in
// the KPI row's order (Cost today is its first tile).
test('660px with no room for either: both go back, the cost to the KPI row\'s first place', () => {
  const stub = `Object.defineProperty(HTMLElement.prototype, 'scrollWidth', { configurable: true, get() {
    return this.classList.contains('top-right') ? (this.querySelector('.kpi-strip-meta, .stat') ? 300 : 100) : 0; } });
  Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, get() { return this.classList.contains('top-right') ? 200 : 0; } });`;
  const w = page(660, stub);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['kpi', 'kpi']);
  assert.equal($(w, '#stats').firstElementChild, cost(w), 'Cost today is the first tile again');
  assert.equal(kpi(w).lastElementChild, feed(w), 'the feed\'s state at the KPI row\'s end');
});

// Bugs it catches: at the tablet's widest (1100px) Needs you left out of the row at 0, or its count drawn twice (the
// KPI tile too); the tablet's cost and feed's state moved, which the issue keeps as they are.
test('1100px: Needs you at 0 is calm in row 1, no Needs you tile, the cost and the feed\'s state stay in the KPI row', () => {
  const w = page(1100);
  assert.deepEqual(calm(w), CALM, 'Needs you, calm at 0, in row 1');
  assert.equal(w.document.querySelector('a.stat[data-stat="needs"]'), null, 'no Needs you tile in the page');
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['kpi', 'kpi']);
});

// Bug it catches: the desktop (over 1100px) changed: its KPI row keeps every tile in head.js's order, Needs you last,
// with the cost and the feed's state, each once.
test('1280px: the KPI row has its Needs you tile and every tile in order, with the cost and the feed\'s state', () => {
  const w = page(1280);
  assert.deepEqual(Array.from(w.document.querySelectorAll('#stats a.stat'), (a) => a.dataset.stat), ['today', 'week', 'per', 'belt', 'queued', 'landed', 'needs']);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['kpi', 'kpi']);
  assert.equal($(w, '#top-figs').children.length, 0, 'nothing in row 1\'s figures');
  // Over 1100px nothing changes: the Needs you count is the pill and the tile, as before.
  assert.deepEqual(counts(w), { needs: 2, cost: 1, costLabel: 1, feed: 1, feedMark: 1 }, 'each figure once, Needs you as before');
});

// Bug it catches: a resize of an open Board that leaves the figures where the first width put them (the cost and the
// feed's state in the KPI row at 660px, the Needs you tile gone over 1100px), or that moves copies, not the elements.
test('a resize from 390 to 660 to 1280 and back to 390px moves the same figures between the rows', () => {
  const w = page(390), c = cost(w), f = feed(w), needs = $(w, '#pill-needs');
  resize(w, 660);
  assert.deepEqual([where(c, w), where(f, w)], ['row1', 'row1'], '660px: the same cost and feed\'s state in row 1');
  assert.deepEqual(counts(w), { needs: 1, cost: 1, costLabel: 1, feed: 1, feedMark: 1 }, '660px: each figure once');
  resize(w, 1280);
  assert.deepEqual([where(c, w), where(f, w), where($(w, 'a.stat[data-stat="needs"]'), w)], ['kpi', 'kpi', 'kpi'], '1280px: all in the KPI row, its Needs you tile back');
  resize(w, 390);
  assert.deepEqual([where(c, w), where(f, w), where($(w, 'a.stat[data-stat="needs"]'), w)], ['kpi', 'kpi', 'none'], '390px: the KPI row again, no Needs you tile');
  assert.deepEqual([cost(w), feed(w), $(w, '#pill-needs')], [c, f, needs], 'the same elements throughout');
});

// Bug it catches: row 1 showing the clock that runs (the time now) as the feed's time, so data last updated at
// 11:57 shows 11:59, or the time the page got the data in place of the data's own update time. The page's clock starts
// at T0 (12:00 PM in the helpers' New York zone); each snapshot's updatedAt is a different minute from its receipt.
test('660px: the feed\'s state in row 1 shows the time of the last update, not the clock that runs', () => {
  const d = full();
  d.updatedAt = iso(T0 - 180000);  // 11:57 AM, received at 12:00 PM
  const w = page(660, '', d), at = $(w, '#updated-at');
  assert.equal(where(at, w), 'row1');
  assert.equal(at.textContent, '11:57 AM', 'the snapshot\'s own update time, not its receipt (12:00 PM)');
  const clock = $(w, '#clock').textContent;
  tick(w, 120000);
  assert.notEqual($(w, '#clock').textContent, clock, 'the clock moved');
  assert.equal(at.textContent, '11:57 AM', 'the update\'s time did not');
  next(w, full(w.clock));  // updatedAt 12:01:40 PM, received at 12:02 PM
  assert.equal(at.textContent, '12:01 PM', 'new data: its own update time');
  // jsdom lays nothing out, so which of the two times row 1 shows is read from the stylesheet.
  const css = read('ct-shell.css');
  assert.match(css, /^\.meta-at \{ display: none; \}$/m, 'the update\'s time is hidden in the KPI row');
  assert.match(css, /^\.top-figs \.meta-at \{ display: inline;/m, 'and shown in row 1');
  assert.match(css, /^\.top-figs #clock \{ display: none; \}$/m, 'where the clock is hidden');
});

// Bug it catches: a feed's word that grows on a tick with no new data (Feed stopped) left in row 1 with no room for
// it, so row 1 overflows. The check is right after the tick: the tick itself places the figures again.
test('660px: a tick that turns the feed\'s word to Feed stopped moves the feed\'s state back when row 1 has no room', async () => {
  const w = page(660, tightWhen("this.querySelector('#status').textContent === 'Feed stopped'"));
  await settle();
  w.DASH_ALIVE = { at: iso(w.clock), view: 'v1', snapshotAgeSec: 5, cycleStartedAt: iso(w.clock), lastCycleSec: 3 };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
  tick(w, 1000);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'row1'], 'room while the feed is fine');
  tick(w, 50000);
  assert.equal($(w, '#status').textContent, 'Feed stopped');
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'kpi'], 'the wider word goes back to the KPI row');
});

// Bug it catches: a cost that grows in row 1 between draws (its count moves up to the new figure) left there with no
// room for it and the feed's state. No tick and no draw runs: the change of the text places the figures again.
test('660px: a cost that grows in row 1 moves the feed\'s state back when row 1 has no room', async () => {
  const w = page(660, `window.wide = false;\n${tightWhen('window.wide')}`);
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'row1']);
  w.wide = true;
  cost(w).querySelector('.stat-value').textContent = '$99,999.99';
  await settle();
  assert.deepEqual([where(cost(w), w), where(feed(w), w)], ['row1', 'kpi']);
});
