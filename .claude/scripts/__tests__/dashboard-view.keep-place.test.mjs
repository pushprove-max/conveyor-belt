// SPDX-License-Identifier: Apache-2.0
// The reader's place through a refresh (#1915): a panel above the one on screen that grows moved what the owner read
// down every refresh, and a panel's own inner scroll was lost with its body drawn anew.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { clone, boot, panel, deliver, next, full, tick, seen, cases } from './dashboard-view.helpers.mjs';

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
