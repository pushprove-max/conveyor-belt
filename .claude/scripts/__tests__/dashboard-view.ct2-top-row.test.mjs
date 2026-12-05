// SPDX-License-Identifier: Apache-2.0
// The top row's figures (issue 2959: parts/ct-top.js, index.html #top-figs) on Control Tower v2's page, in jsdom, one
// page a width: Needs you in row 1 at 0 at 1100px and less with no Needs you tile in the KPI row there, Cost today and
// the feed's state in row 1 from 560 to 700px, and each figure one element of the page; the project picker (issue
// 2963) in row 1, and in the KPI row under 560px. jsdom lays nothing out: a case
// that needs row 1 to overflow gives the row's box its widths. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { full, deliver, next, cases, read, settle, tick, pending, iso, T0 } from './dashboard-view.helpers.mjs';
import { v2, $, resizeTo, two } from './dashboard-view.ct2-helpers.mjs';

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

// The project picker (issue 2963).
const scope = (w) => $(w, '#pill-scope');
// Bugs it catches: at 660px the picker left out of row 1 (only in Menu, a press away), out of its place (after the
// feed's state, before the machine state), drawn with the word Show: that takes row 1's room, an accessible name
// with no Show:, or a press on it that opens nothing.
test('660px with two projects: the picker is in row 1 with the name and no Show:, and a press opens it', () => {
  const w = page(660, '', two()), b = scope(w);
  assert.deepEqual([where(b, w), b.hidden, b.previousElementSibling.id, b.nextElementSibling.id], ['row1', false, 'top-figs', 'pill-pulse']);
  assert.equal(b.textContent, 'All projects (2)▾', 'the name and its arrow, no Show:');
  assert.equal(b.getAttribute('aria-label'), 'Show: All projects (2)', 'Show: stays in its accessible name');
  assert.equal(w.document.querySelectorAll('#pill-scope').length, 1, 'one picker in the page');
  b.click();
  assert.deepEqual([$(w, '#scope-pop').hidden, b.getAttribute('aria-expanded')], [false, 'true'], 'the press opens the picker');
  assert.ok($(w, '#scope-pop [data-act="scope"][data-project="widgetshop"]'), 'the picker lists the projects');
  // jsdom lays nothing out, so the cut that comes first when row 1 has no room is read from the stylesheet.
  assert.match(read('ct-shell.css'), /^ {2}\.top-right #pill-scope \{ flex: 0 1 auto; min-width: 90px; \}$/m, 'the name is cut down to 90px');
});

// Bug it catches: under 560px (no room in row 1) the picker kept in row 1, hidden, or put in the KPI row away from
// its end, so the project in view is not seen with no press.
test('390px with two projects: the picker is at the KPI row\'s end, not in row 1, and a press opens it', () => {
  const w = page(390, '', two()), b = scope(w);
  assert.deepEqual([where(b, w), kpi(w).lastElementChild === b, b.hidden], ['kpi', true, false]);
  assert.equal(row1(w).querySelector('#pill-scope'), null, 'not in row 1');
  assert.equal(b.textContent, 'All projects (2)▾');
  b.click();
  assert.equal($(w, '#scope-pop').hidden, false, 'the press opens the picker');
});

// Bugs it catches: at 390px a KPI row with the cost, the feed's state on one line and the picker that scrolls
// sideways, so the picker at its end starts out of view; and a picker that wraps onto a line of its own drawn at that
// line's left edge, not at the row's right end. jsdom lays nothing out, so the wrap, the picker that shrinks to the
// row's width and its push to the right end are read from the stylesheet.
test('390px: the KPI row wraps and the picker shrinks to its width at the right end, with no sideways scroll', () => {
  const css = read('ct-shell.css');
  assert.match(css, /^@media \(max-width: 559px\) \{\n {2}\.kpi-strip \{ flex-wrap: wrap; row-gap: 6px; \}$/m, 'the KPI row wraps');
  assert.match(css, /^ {2}\.kpi-strip #pill-scope \{ flex: 0 1 auto; max-width: 100%;[^}]* margin-left: auto; \}$/m, 'the picker shrinks, its name cut, at the right end');
});

// Bugs it catches: at 390px the feed's state that keeps its push to the right beside a shown picker (the two split
// the line's free room), or that loses it with one project, where the picker is in the KPI row but hidden. The rule's
// selector is read from the stylesheet and run on the page, as jsdom computes no margins.
test('390px: the feed\'s state gives up its push to the right only beside a shown picker', () => {
  const rule = /^ {2}(\.kpi-strip:has\([^{]*\) > \.kpi-strip-meta) \{ margin-left: 10px; \}$/m.exec(read('ct-shell.css'));
  assert.ok(rule, 'the rule that sets the feed\'s state\'s margin beside the picker');
  const one = page(390), both = page(390, '', two());
  assert.deepEqual([where(scope(one), one), scope(one).hidden], ['kpi', true], 'one project: the picker is in the KPI row, hidden');
  assert.equal(one.document.querySelector(rule[1]), null, 'one project: the feed\'s state keeps margin-left: auto');
  assert.equal(both.document.querySelector(rule[1]), feed(both), 'two projects: the feed\'s state is 10px from the tiles');
});

// Bug it catches: at 390px the Needs you dock, open over the page, drawn from under row 1, so it covers the KPI row's
// end and the picker there cannot be seen or pressed until the dock closes; and a dock that stays low once the KPI
// row is scrolled out of view. jsdom lays nothing out: the KPI row's bottom is given, and the rule that reads
// --ct-kpi-end is read from the stylesheet.
test('390px with two projects: the Needs you dock starts under the KPI row while it is in view', () => {
  const stub = `window.kpiBottom = 140;
  HTMLElement.prototype.getBoundingClientRect = function () {
    const bottom = this.id === 'kpi-strip' ? window.kpiBottom : 0;
    return { left: 0, right: 0, top: 0, bottom, width: 0, height: 0, x: 0, y: 0 };
  };`;
  const w = page(390, stub, two()), end = () => w.document.documentElement.style.getPropertyValue('--ct-kpi-end');
  assert.equal(end(), '140px', 'the KPI row\'s bottom, as drawn');
  w.kpiBottom = -40;
  w.dispatchEvent(new w.Event('scroll'));
  assert.equal(end(), '0px', 'scrolled out of view: the dock goes back up under row 1');
  assert.match(read('ct-shell.css'), /^ {2}\.action-dock, \.action-dock\.expanded \{ top: max\(var\(--ct-top-h\), var\(--ct-kpi-end, 0px\)\); \}$/m);
});

// Bug it catches: a fit check that reads only scrollWidth, which does not count a row whose pills, at its right end,
// go past its left edge (toward the name), so the feed's state stays in a row 1 with no room for it. jsdom lays
// nothing out: row 1's box starts at 200px, and its parts at 150px while it holds the feed's state, else at 210px.
test('660px with two projects and row 1 past its left edge: the feed\'s state goes back to the KPI row', () => {
  const stub = `HTMLElement.prototype.getBoundingClientRect = function () {
    const box = this.closest('.top-right'), tight = box && box.querySelector('.kpi-strip-meta');
    const left = this === box ? 200 : box && this.parentNode === box ? (tight ? 150 : 210) : 0;
    return { left, right: left + 40, top: 0, bottom: 0, width: box ? 40 : 0, height: 0, x: left, y: 0 };
  };`;
  const w = page(660, stub, two());
  assert.deepEqual([where(cost(w), w), where(feed(w), w), where(scope(w), w)], ['row1', 'kpi', 'row1']);
});

// Bug it catches: a resize that leaves the picker in the row the first width put it in, moves a copy, or keeps the
// words of the first width (no Show: over 700px, or Show: in row 1 at 660px).
test('a resize from 390 to 660 to 1280px moves the same picker and draws its words for the width', () => {
  const w = page(390, '', two()), b = scope(w);
  resize(w, 660);
  assert.deepEqual([where(b, w), b.textContent, kpi(w).lastElementChild === feed(w)], ['row1', 'All projects (2)▾', false], '660px: in row 1, and the feed\'s state is in row 1 too');
  resize(w, 1280);
  assert.deepEqual([where(b, w), b.nextElementSibling.id, b.textContent, b.hasAttribute('aria-label')], ['row1', 'pill-pulse', 'Show:All projects (2)', false], '1280px: as before the change');
  assert.deepEqual([scope(w), kpi(w).lastElementChild], [b, feed(w)], 'the same picker; the feed\'s state at the KPI row\'s end');
});

// Bug it catches: a picker shown with one project, where it has nothing to pick.
test('660px with one project: no picker', () => {
  const w = page(660);
  assert.equal(scope(w).hidden, true);
});

// Bugs it catches: the feed's state in row 1 drawn as a chip with its time beside it (one wide line), or with the
// clock that runs or the word Updated in it. jsdom lays nothing out: the two lines are the block's two shown children,
// the word first, and the column and the chip with no shape are read from the stylesheet.
test('660px: the feed\'s state in row 1 is its word over the time of the last update, two elements', () => {
  const w = page(660), f = feed(w), css = read('ct-shell.css');
  assert.equal(where(f, w), 'row1');
  const hidden = (el) => el.classList.contains('meta-updated') || el.id === 'clock';  // hidden in row 1 (asserted below)
  const shown = Array.from(f.children).filter((el) => !hidden(el));
  assert.deepEqual(shown.map((el) => el.id), ['status', 'updated-at'], 'the word, then the time');
  assert.match(shown[0].textContent, /^(Live|Polling)$/, 'the state\'s word');
  assert.match(shown[1].textContent, /^\d{1,2}:\d{2} [AP]M$/, 'the clock time of the last update');
  assert.match(css, /^\.top-figs \.kpi-strip-meta \{[^}]*flex-direction: column;/m, 'one under the other');
  assert.match(css, /^\.top-figs #status \.chip \{ padding: 0; background: none;/m, 'no chip shape');
  assert.match(css, /^\.top-figs \.meta-updated \{ display: none; \}$/m, 'no word Updated in row 1');
});
