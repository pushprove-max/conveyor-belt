// SPDX-License-Identifier: Apache-2.0
// The reader's place through a refresh (#1915): a panel above the one on screen that grows moved what the owner read
// down every refresh, and a panel's own inner scroll was lost with its body drawn anew.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { clone, boot, panel, deliver, next, full, tick, seen, cases, STORE } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const GROWN = 'Grown card for the place test';
const ROW_PX = 8;  // app.js: the fine row grid arrange() packs the panels on

// What the head line's Cards building tile says: its title, set as the head draws (its number counts up after).
const headSays = (w) => w.document.querySelector('#stats [data-stat="belt"]').title;
// jsdom lays nothing out. Here a panel is where arrange() put it (its grid row, data-row), so it moves only once
// arrange() lays the round out; it is 100 px high, and Belt 200 px more once it shows the GROWN card. The grid starts
// 200 px down the page, 40 px more while the banner shows and 40 px more once the head line's tiles changed (the line
// wraps). An element in a panel is a line at the panel's top. The page scroll is w.y (scrollY), moved by scrollBy.
function laidOut(w) {
  w.y = 0;
  w.scrolls = [];
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => w.y });
  w.scrollBy = (o) => { w.scrolls.push(clone(o)); w.y += o.top; };
  const d = w.document, banner = d.getElementById('banner'), head = headSays(w);
  const gridTop = () => 200 + (banner.hidden ? 0 : 40) + (headSays(w) !== head ? 40 : 0);
  const tall = (el) => 100 + (el.dataset.panel === 'belt' && el.textContent.includes(GROWN) ? 200 : 0);
  const own = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    const p = this.closest('#grid > .panel');
    if (!p) return own.call(this);
    const top = gridTop() + Number(p.dataset.row || 0) * ROW_PX - w.y, height = this === p ? tall(p) : 0;
    return { left: 0, right: 300, width: 300, top, bottom: top + height, height };
  };
}
const shown = (w) => Array.from(w.document.getElementById('grid').children).filter((el) => !el.hidden);
const topOf = (el) => el.getBoundingClientRect().top;
// The frames asked for so far, and those they ask for, up to 5 rounds.
const frames = (w) => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };
// Belt's part with the GROWN card added: Belt is drawn taller, and the head line's Cards building tile changes.
function grown() {
  const part = clone(full().panels.belt), card = clone(part.data.cards[1]);
  Object.assign(card, { card: 'c9-99', issue: 99, title: GROWN });
  part.data.cards.push(card);
  if (typeof part.data.building === 'number') part.data.building += 1;
  return part;
}
// The seventh shown panel, scrolled to 50 px above the top of the screen: the first panel whose bottom is below it.
function scrolledTo(w) {
  const anchor = shown(w)[6];
  w.y = topOf(anchor) + 50;
  assert.ok(shown(w).indexOf(panel(w, 'belt')) < 6, 'Belt is above the panel on screen');
  assert.equal(topOf(anchor), -50, 'the stub lays the panels out as the test reads them');
  return anchor;
}

// Bug: a live update that made Belt, above the panel on screen, 200 px taller moved that panel 200 px down the screen,
// and Belt's own inner scroll went back to its top. A correction measured on screen also took back what the reader
// scrolled between the update and the next frame, and one made before the head drew missed the head line's new height.
test('a live update that grows a panel above keeps the panel on screen and an inner scroll where they were', async () => {
  const w = boot({ feed: true, width: 600 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frames(w);
  laidOut(w);
  es.emit('snapshot', full());  // laid out once more, at the top, with the stub's boxes
  frames(w);
  const anchor = scrolledTo(w), before = topOf(anchor);
  // A browser lays out a body drawn anew at the first read after it: its content was gone, so its scrollTop is 0.
  const body = panel(w, 'belt').querySelector('.panel-body'), seen = new w.MutationObserver(() => {});
  seen.observe(body, { childList: true, subtree: true, characterData: true });
  let at = 120, lost = 0;
  Object.defineProperty(body, 'scrollTop', { configurable: true, get: () => { if (seen.takeRecords().length && at) { at = 0; lost += 1; } return at; }, set: (v) => { at = v; } });
  const head = headSays(w);
  es.emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  const kept = body.scrollTop;
  assert.ok(lost > 0, 'the redraw reset the inner scroll, as a browser does');
  assert.equal(kept, 120, 'Belt\'s inner scroll is put back as the draws end');
  w.y += 40;  // the reader scrolls on before the next frame
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.notEqual(headSays(w), head,'the head line changed in the same round');
  assert.equal(topOf(anchor), before - 40, `${anchor.dataset.panel} stays where the reader scrolled it, after Belt above it grew and the head line wrapped (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.deepEqual(w.scrolls, [{ top: 240, left: 0, behavior: 'instant' }], 'in one scroll, with no smooth motion');
  assert.equal(body.scrollTop, 120, 'Belt\'s inner scroll is still where it was');
});

// Bug: the same with the data read again at each refresh (no feed): the whole snapshot is drawn in one round, and the
// Stale banner above the grid that the fresh data takes away moved the grid up after the correction.
test('a polled refresh that grows a panel above, and ends the Stale banner, keeps the panel on screen', () => {
  const w = boot({ width: 600 });
  deliver(w, full());
  frames(w);
  laidOut(w);
  next(w, full());
  frames(w);
  tick(w, 400000);
  assert.equal(w.document.getElementById('banner').hidden, false, 'the data is old: the Stale banner shows');
  const anchor = scrolledTo(w), before = topOf(anchor);
  const snap = full(w.clock); snap.panels.belt = grown();
  next(w, snap);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.equal(w.document.getElementById('banner').hidden, true, 'the fresh data takes the banner away');
  assert.equal(topOf(anchor), before, `${anchor.dataset.panel} stays at the same height on screen (scrolls: ${JSON.stringify(w.scrolls)})`);
});

// Bug: a page at the top that kept its first panel in place was scrolled off the top when what is above the grid
// changed in the same round. With no Stale banner to take away, the head line's wrap moves the grid 40 px down, so
// the first panel moves and a place held at the top would scroll the page.
test('a refresh at the top of the page leaves the page at the top', () => {
  const w = boot({ width: 600 });
  deliver(w, full());
  frames(w);
  laidOut(w);
  const first = shown(w)[0], before = topOf(first), head = headSays(w);
  assert.equal(w.document.getElementById('banner').hidden, true, 'no Stale banner: nothing moves the grid back up');
  const snap = full(w.clock); snap.panels.belt = grown();
  next(w, snap);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.notEqual(headSays(w), head, 'the head line changed in the round');
  assert.equal(topOf(first), before + 40, 'the first panel moved down the page in the round');
  assert.deepEqual(w.scrolls, [], 'the page is not scrolled');
  assert.equal(w.y, 0, 'the page stays at the top');
});

// Bug: a reader who scrolled to the top between a live update and the next frame was scrolled down again by what the
// panel above the held one grew.
test('a live update leaves the page at the top when the reader scrolled there before the next frame', () => {
  const w = feedLaidOut();
  scrolledTo(w);
  w.sources[0].emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  w.y = 0;  // the reader drags the scrollbar to the top before the next frame
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.deepEqual(w.scrolls, [], 'the page is not scrolled');
  assert.equal(w.y, 0, 'the page stays at the top');
});

// The browser's clamp of an inner scroll: a body drawn anew with less content than the height it was cut to has
// nothing to scroll until arrange() cuts it again (writes its maxHeight), so a scrollTop set in between is cut to 0.
function clamps(w, body) {
  const seen = new w.MutationObserver(() => {});
  seen.observe(body, { childList: true, subtree: true, characterData: true });
  let at = 120, room = 400, max = body.style.maxHeight;
  const look = () => { if (seen.takeRecords().length) { room = 0; at = 0; } };
  Object.defineProperty(body, 'scrollTop', { configurable: true, get: () => { look(); return at; }, set: (v) => { look(); at = Math.max(0, Math.min(v, room)); } });
  Object.defineProperty(body.style, 'maxHeight', { configurable: true, get: () => max, set: (v) => { look(); max = v; room = 400; } });
}
function feedLaidOut() {
  const w = boot({ feed: true, width: 600 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frames(w);
  laidOut(w);
  es.emit('snapshot', full());
  frames(w);
  return w;
}

// Bug: the inner scroll was put back before arrange() cut the body to its length again, while the browser had cut
// the scroll to 0, so the reader's place in the panel was lost though it fit after the layout.
test('a live update keeps an inner scroll the browser cut short until the panel is laid out', () => {
  const w = feedLaidOut();
  const body = panel(w, 'belt').querySelector('.panel-body');
  clamps(w, body);
  w.sources[0].emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.equal(body.scrollTop, 120, 'Belt\'s inner scroll is put back after the layout');
});

test('a polled refresh keeps an inner scroll the browser cut short until the panel is laid out', () => {
  const w = boot({ width: 600 });
  deliver(w, full());
  frames(w);
  const body = panel(w, 'belt').querySelector('.panel-body');
  clamps(w, body);
  const snap = full(w.clock); snap.panels.belt = grown();
  next(w, snap);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.equal(body.scrollTop, 120, 'Belt\'s inner scroll is put back after the layout');
});

// Bug: the page shown again drew the parts that changed while it was hidden with no place held, so a panel above the
// one the reader was on that grew moved it down the screen.
test('the page shown again after a live update in the background keeps the panel on screen', () => {
  const w = feedLaidOut();
  const anchor = scrolledTo(w), before = topOf(anchor);
  seen(w, false);
  w.sources[0].emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  assert.ok(!panel(w, 'belt').textContent.includes(GROWN), 'a hidden page draws nothing');
  seen(w, true);
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new data shows');
  assert.equal(topOf(anchor), before, `${anchor.dataset.panel} stays at the same height on screen (scrolls: ${JSON.stringify(w.scrolls)})`);
});

const HEAD_PX = 40;  // the sticky head (header.top): it covers the top 40 px of the screen
// The Overview in the given panel order, laid out as laidOut() does, with Health's checks fine fold open and, with
// warned, a warning already (Last push: 1 not pushed) above the fold. Health's rows: each shown check row is 20 px
// high, one under the other from 20 px down the panel; a row in a closed fold is not shown (0 px), and Health is as
// tall as its rows. With beside, On the belt is in the second column at Health's height (300 px to 600 px across).
function healthLaidOut(order, { beside = false, warned = true } = {}) {
  const store = { [STORE]: JSON.stringify({ tabs: { overview: { order, sizes: {}, lengths: {}, collapsed: [], hidden: [] } }, density: 'comfortable', theme: 'system' }) };
  const w = boot({ feed: true, width: 600, store });
  const es = w.sources[0];
  const snap = full(), rec = snap.panels.health.data.records[0];
  if (warned) rec.unpushed = [{ card: 'c1-1', issue: 1, since: rec.lastPushAt }];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', snap);
  frames(w);
  laidOut(w);
  const laid = w.Element.prototype.getBoundingClientRect;
  const rowsOf = (p) => Array.from(p.querySelectorAll('[data-check]')).filter((el) => !el.closest('details:not([open])'));
  w.Element.prototype.getBoundingClientRect = function () {
    if (this.matches('header.top')) return { left: 0, right: 600, width: 600, top: 0, bottom: HEAD_PX, height: HEAD_PX };
    const r = laid.call(this), p = this.closest('#grid > .panel');
    if (!p) return r;
    if (beside && this === p && p.dataset.panel === 'belt') {
      const top = laid.call(panel(w, 'health')).top;
      return { ...r, top, bottom: top + r.height, left: 300, right: 600 };
    }
    if (p.dataset.panel !== 'health') return r;
    if (this === p) { const height = 100 + 20 * rowsOf(p).length; return { ...r, bottom: r.top + height, height }; }
    const i = rowsOf(p).indexOf(this);
    if (!this.matches('[data-check]') || i < 0) return { ...r, bottom: r.top, height: 0 };
    const top = laid.call(p).top + 20 + 20 * i;
    return { ...r, top, bottom: top + 20, height: 20 };
  };
  panel(w, 'health').querySelector('details.checks-fine').open = true;
  // Laid out again at the heights the rows give, so the round under test moves only what its own data moves.
  es.emit('snapshot', snap);
  frames(w);
  // Health's part with a plugin problem noted: a second warning row, drawn after Last push and above the fold.
  const noted = () => {
    const part = clone(snap.panels.health);
    part.data.pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '$HOME/.conveyor/plugin-bugs.md', url: 'plugin-bugs/sample.md' }];
    return { id: 'health', part, updatedAt: snap.updatedAt };
  };
  return { w, es, noted };
}
const check = (w, label) => panel(w, 'health').querySelector(`[data-check="${label}"]`);

// Bug: the place held was the whole panel, so a new warning row Health put in above the check being read moved that
// check down the screen while the panel's top stayed put; and the row held was the first one below the top of the
// viewport, so a warning label covered by the sticky head was held in place of the fine check read under it. Here On
// the belt is above Health (a phone's one column) and the reader reads the first check under the open fold, with the
// Last push warning just under the head.
test('the page shown again after Belt grows and Health adds a warning keeps the check being read under the head', () => {
  const { w, es, noted } = healthLaidOut(['board-loop', 'needs', 'belt', 'health']);
  const read = () => check(w, 'buildhost');
  assert.ok(read().closest('details.checks-fine'), 'the check read is under the checks fine fold');
  assert.ok(!check(w, 'Last push').closest('details.checks-fine'), 'Last push is a warning above the fold');
  assert.ok(shown(w).indexOf(panel(w, 'belt')) < shown(w).indexOf(panel(w, 'health')), 'Belt is above Health');
  w.y += topOf(read()) - HEAD_PX;  // buildhost just under the head, the Last push row (20 px above it) under the head
  assert.equal(check(w, 'Last push').getBoundingClientRect().bottom, HEAD_PX, 'the head covers the Last push row');
  const before = topOf(read());
  seen(w, false);
  es.emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  es.emit('panel', noted());
  seen(w, true);
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new Belt card shows');
  assert.ok(check(w, 'Plugin problems'), 'the new warning shows');
  assert.ok(read().closest('details.checks-fine[open]'), 'the fold stays open');
  assert.equal(topOf(read()), before, `buildhost stays at the same height on screen (scrolls: ${JSON.stringify(w.scrolls)})`);
});

// Bug: a row was held only while the panel's top was above the line under the head, so with Health's top just under
// the head the panel was held and the first fine check, under the new warning, moved down the screen.
test('the page shown again after Belt grows and Health adds a warning keeps the check read with Health\'s top on screen', () => {
  const { w, es, noted } = healthLaidOut(['board-loop', 'needs', 'belt', 'health'], { warned: false });
  const health = panel(w, 'health'), read = () => check(w, 'buildhost');
  assert.ok(shown(w).indexOf(panel(w, 'belt')) < shown(w).indexOf(health), 'Belt is above Health');
  w.y += topOf(health) - HEAD_PX - 5;  // Health's top 5 px under the head, its first fine check on screen below it
  assert.equal(topOf(health), HEAD_PX + 5, 'Health starts just under the head');
  assert.ok(read().closest('details.checks-fine[open]') && topOf(read()) > HEAD_PX, 'the first fine check is on screen');
  const before = topOf(read());
  seen(w, false);
  es.emit('panel', { id: 'belt', part: grown(), updatedAt: full().updatedAt });
  es.emit('panel', noted());
  seen(w, true);
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the new Belt card shows');
  assert.ok(check(w, 'Plugin problems'), 'the new warning shows');
  assert.equal(topOf(read()), before, `buildhost stays at the same height on screen (scrolls: ${JSON.stringify(w.scrolls)})`);
});

// Bug: with Health and On the belt side by side, a new Health warning above the Health check at the top of the
// screen scrolled the page by that check's move, so the Belt card the reader read beside it moved up the screen.
test('a Health warning with On the belt beside Health leaves the page where it was', () => {
  const { w, es, noted } = healthLaidOut(['board-loop', 'needs', 'health', 'belt'], { beside: true });
  const belt = panel(w, 'belt');
  w.y += topOf(check(w, 'buildhost')) - HEAD_PX + 5;  // the fine buildhost row crosses the line under the head
  assert.ok(topOf(belt) < HEAD_PX && belt.getBoundingClientRect().bottom > HEAD_PX, 'Belt is on screen beside Health');
  const before = topOf(belt);
  es.emit('panel', noted());
  frames(w);
  assert.ok(check(w, 'Plugin problems'), 'the new warning shows');
  assert.deepEqual(w.scrolls, [], 'the page is not scrolled');
  assert.equal(topOf(belt), before, 'On the belt stays at the same height on screen');
});

// Issue 1929: on a phone, a scroll up of the Overview page showed black and jumped back to the bottom. The phone's
// events: the finger's touches and the page's scroll, and a window `resize` of the height alone as the address bar
// shows or hides. A phone-sized page (390 px wide, one column) laid out as above.
function phoneLaidOut() {
  const w = boot({ feed: true, width: 390 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  resizeTo(w, 390, 700);
  frames(w);
  laidOut(w);
  es.emit('snapshot', full());
  frames(w);
  return w;
}
// The reader's finger moves the page to y: the browser's touch and scroll events, each named.
const swipe = (w, y, events = ['touchmove', 'scroll']) => { w.y = y; events.forEach((t) => w.dispatchEvent(new w.Event(t))); };
// The window's size now (jsdom's own innerWidth and innerHeight replaced), and its resize event.
const resizeTo = (w, width, height) => {
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: width });
  Object.defineProperty(w, 'innerHeight', { configurable: true, value: height });
  w.dispatchEvent(new w.Event('resize'));
};

// Bug: each resize of the height alone (the address bar shown again on a scroll up) laid every panel out again and
// fitted the head and the tab list, mid-scroll: the page jumped. A height-only resize now changes nothing; a new width
// still lays the page out (which shows the watch below would see a layout).
test('on a phone, a scroll down then up keeps the place the reader scrolled to; a height-only resize between moves and lays out nothing', () => {
  const w = phoneLaidOut();
  const grid = w.document.getElementById('grid'), seen = new w.MutationObserver(() => {});
  seen.observe(grid, { attributes: true, subtree: true });
  const W0 = w.innerWidth, H0 = w.innerHeight;
  swipe(w, 900);
  frames(w);
  swipe(w, 500);
  resizeTo(w, W0, H0 - 60);  // during the scroll up: the address bar shows
  frames(w);
  const input = `scroll to 900, then to 500, resize ${W0}x${H0} -> ${W0}x${H0 - 60}`;
  assert.equal(w.y, 500, `${input}: the page stays where the finger left it (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.deepEqual(w.scrolls, [], `${input}: the page is not scrolled`);
  assert.deepEqual(seen.takeRecords().map((r) => r.attributeName), [], `${input}: no panel is laid out again`);
  w.clock += 1000;  // after the scroll ended: the address bar hides again
  resizeTo(w, W0, H0);
  frames(w);
  assert.equal(w.y, 500, `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: the page stays`);
  assert.deepEqual(seen.takeRecords().map((r) => r.attributeName), [], `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: no panel is laid out again`);
  resizeTo(w, W0 - 20, H0);
  frames(w);
  assert.ok(seen.takeRecords().length > 0, `then resize ${W0}x${H0} -> ${W0 - 20}x${H0}: a new width lays the panels out again`);
});

// Bug: a live round that grew a panel above, put back after the round as #1915 does, scrolled the page back to the
// place held before the reader's own scroll. While a touch, wheel or scroll is under 500 ms old the held place is
// dropped; from 500 ms on it is kept again.
test('on a phone, a refresh round during a touch or wheel scroll does not scroll the page; one 500 ms after it keeps the place', () => {
  const w = phoneLaidOut(), es = w.sources[0];
  const anchor = scrolledTo(w), y = w.y;
  const round = (part) => { es.emit('panel', { id: 'belt', part, updatedAt: full().updatedAt }); frames(w); };
  swipe(w, y, ['touchstart']);
  round(grown());
  assert.ok(panel(w, 'belt').textContent.includes(GROWN), 'the panels still update');
  assert.equal(w.y, y, `touchstart at ${y}, then Belt grown in a round at once: the page is not scrolled (scrolls: ${JSON.stringify(w.scrolls)})`);
  swipe(w, y, ['wheel']);
  w.clock += 499;
  round(clone(full().panels.belt));
  assert.ok(!panel(w, 'belt').textContent.includes(GROWN), 'the panels still update');
  assert.equal(w.y, y, `wheel at ${y}, then Belt back to its height in a round 499 ms on: the page is not scrolled (scrolls: ${JSON.stringify(w.scrolls)})`);
  w.clock += 1;  // exactly 500 ms after the wheel: the cutoff itself (review E3)
  const before = topOf(anchor);
  round(grown());
  assert.equal(w.scrolls.length, 1, `wheel, then Belt grown in a round 500 ms on: the place is kept (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.equal(topOf(anchor), before, `wheel, then Belt grown in a round 500 ms on: ${anchor.dataset.panel} stays on screen`);
});

// Bug (review E2): the browser's scroll event for putPlace()'s own scrollBy() was taken for the reader's, so a second
// live round within 500 ms that moved the place was left uncorrected. Here scrollBy() sends that event at the next
// frame, as a browser does.
test('on a phone, the Board\'s own scroll correction is not a reader scroll: a second round 100 ms on keeps the place', () => {
  const w = phoneLaidOut(), es = w.sources[0];
  const anchor = scrolledTo(w);
  const by = w.scrollBy;
  w.scrollBy = (o) => { by(o); w.frames.push(() => w.dispatchEvent(new w.Event('scroll'))); };
  const round = (part) => { es.emit('panel', { id: 'belt', part, updatedAt: full().updatedAt }); frames(w); };
  w.clock += 1000;
  const before = topOf(anchor);
  round(grown());
  assert.equal(w.scrolls.length, 1, `no reader input, then Belt grown in a round: the place is kept (scrolls: ${JSON.stringify(w.scrolls)})`);
  w.clock += 100;
  round(clone(full().panels.belt));
  assert.equal(w.scrolls.length, 2, `Belt back to its height in a round 100 ms after the Board's own scroll: the place is kept again (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.equal(topOf(anchor), before, `after both rounds: ${anchor.dataset.panel} stays on screen`);
});
