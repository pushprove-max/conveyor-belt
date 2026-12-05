// SPDX-License-Identifier: Apache-2.0
// The work a refresh does on Control Tower v2's page, counted (#562), on index.html's page in jsdom: a read of the layout
// after a write lays the page out again, and a scroll over a page laid out many times each second stutters. v2 cuts
// the panels of the view in view to their lengths in its #grid with arrange() (parts/app-layout.js). Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, settle, cases, STUB_RO } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Live Floor's On the Belt: two panels in the grid, the loop bar and On the belt.
const ACTIVE = '?tab=overview&view=active';
const inGrid = (w) => Array.from(w.document.querySelectorAll('#grid > .panel')).filter((p) => !p.hidden && !p.hasAttribute('data-ct-off'));

// Keeps, in order, each read of a panel's box (['read', panel id]) and each write of a panel's place or height
// (['write', property]) the page makes.
function watchLayout(w) {
  const log = [];
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    if (this.classList.contains('panel')) log.push(['read', this.id]);
    return rect.call(this);
  };
  // The prototype an element's style has, which holds these properties (CSSStyleProperties from jsdom 31 on).
  const S = Object.getPrototypeOf(w.document.body.style);
  for (const k of ['gridRow', 'gridColumn', 'minHeight', 'maxHeight']) {
    const d = Object.getOwnPropertyDescriptor(S, k);
    Object.defineProperty(S, k, { ...d, set(v) { log.push(['write', k]); d.set.call(this, v); } });
  }
  return log;
}

// Bug it catches: the old Board's masonry packing still ran on index.html, which lays the panels out one under the
// other (ct-shell.css): each round read every panel's height and wrote each panel's grid row, column and packed
// height, all of it overridden, a layout of the page for nothing. The two changed panels are drawn 300 px high, so a
// packing round would have new places to write.
test('v2 refresh work: a refresh places no panel on a grid: no panel height read, no grid row, column or packed height written', () => {
  const w = v2({ query: ACTIVE });
  const data = full();
  deliver(w, data);
  for (const f of w.frames.splice(0)) f();
  const changedEls = ['board-loop', 'belt'].map((id) => w.document.getElementById(`panel-${id}`));
  assert.deepEqual(inGrid(w), changedEls, 'On the Belt shows the loop bar and On the belt in the grid');
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    return changedEls.includes(this) ? { left: 0, right: 300, width: 300, top: 0, bottom: 300, height: 300 } : rect.call(this);
  };
  const log = watchLayout(w);
  data.panels.board.data.control = { ...data.panels.board.data.control, mode: 'pause' };
  data.panels.belt.data.cards[0].tokens.claude += 1000;
  next(w, data);
  for (const f of w.frames.splice(0)) f();
  const input = 'a refresh that changes On the belt and the loop bar, each drawn 300 px high';
  assert.deepEqual(log.filter(([kind, k]) => kind === 'read' || k !== 'maxHeight'), [], `${input}: no panel's box is read and no grid place is written`);
  const placed = Array.from(w.document.querySelectorAll('#grid > .panel')).filter((p) => p.style.gridRow || p.style.gridColumn || p.style.minHeight || 'row' in p.dataset || 'span' in p.dataset);
  assert.deepEqual(placed.map((p) => p.id), [], `${input}: no panel holds a grid place`);
  assert.equal('cols' in w.document.getElementById('grid').dataset, false, `${input}: the grid holds no column count`);
});

// Each read of the layout in the grid (getBoundingClientRect, offsetWidth, scrollHeight: ['read', what, element]) and
// each write to the grid between two reads (['write']: a style, class, attribute, text or node change, as its
// MutationObserver records). `flush()` notes a write after the last read.
function watchGrid(w) {
  const grid = w.document.getElementById('grid'), seen = new w.MutationObserver(() => {}), log = [];
  seen.observe(grid, { subtree: true, attributes: true, childList: true, characterData: true });
  const flush = () => { if (seen.takeRecords().length) log.push(['write']); };
  const note = (what, el) => { flush(); if (grid.contains(el)) log.push(['read', what, el]); };
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () { note('getBoundingClientRect', this); return rect.call(this); };
  for (const [proto, k] of [[w.HTMLElement.prototype, 'offsetWidth'], [w.Element.prototype, 'scrollHeight']]) {
    const d = Object.getOwnPropertyDescriptor(proto, k);
    Object.defineProperty(proto, k, { ...d, get() { note(k, this); return d.get.call(this); } });
  }
  return { log, flush };
}
// The panels of On the Belt open and drawn, each `px` high (jsdom lays nothing out), laid out.
function activeOpen(px, before = '') {
  const w = v2({ query: ACTIVE, before });
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    return this.matches('#grid > .panel') ? { left: 0, right: 300, width: 300, top: 0, bottom: px, height: px } : rect.call(this);
  };
  deliver(w, full());
  while (w.frames.length) w.frames.shift()();
  return { w };
}
const readsAfterWrite = (log) => log.slice(log.findIndex(([kind]) => kind === 'write') + 1).filter(([kind]) => kind === 'read').map(([, what, el]) => `${what} of ${el.id || el.className}`);

// Bug it catches: arrange() measured one panel's cut and wrote it, then measured the next one: each read after a write
// laid the page out again, once a panel each round (#1975). Home on each panel's length grip cuts both panels of On the
// Belt to one row; then their first rows grow from 100 to 200 px and their observers fire, so the one round they
// queue measures and writes two new cuts.
test('v2 refresh work: one arrange() reads the cut of every panel it cuts before its first write', () => {
  const { w } = activeOpen(120, STUB_RO);
  let rowPx = 100;
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    const body = this.closest('.panel-body');
    return body && body !== this ? { left: 0, right: 300, width: 300, top: 0, bottom: rowPx, height: rowPx } : rect.call(this);
  };
  const ids = ['board-loop', 'belt'];
  for (const id of ids) w.document.querySelector(`#panel-${id} .panel-length`).dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Home', bubbles: true }));
  while (w.frames.length) w.frames.shift()();
  const bodies = ids.map((id) => w.document.querySelector(`#panel-${id} .panel-body`));
  const was = bodies.map((b) => b.style.maxHeight);
  assert.ok(was.every(Boolean), `Home on both length grips cuts both panels: ${was.join(', ')}`);
  rowPx = 200;
  const { log, flush } = watchGrid(w);
  w.observers.forEach((o) => o.fn([]));
  while (w.frames.length) w.frames.shift()();
  flush();
  const input = 'the loop bar and On the belt cut to one row, that row grown from 100 to 200 px, one round';
  assert.deepEqual(bodies.map((b, i) => b.style.maxHeight !== was[i]), [true, true], `${input}: both cuts are written again`);
  const measured = new Set(log.filter(([kind, , el]) => kind === 'read' && el.closest('.panel-body')).map(([, , el]) => el.closest('.panel').id));
  assert.deepEqual([...measured].sort(), ids.map((id) => `panel-${id}`).sort(), `${input}: the cut of each panel is measured`);
  assert.ok(log.some(([kind]) => kind === 'write'), `${input}: the round writes the cuts`);
  assert.deepEqual(readsAfterWrite(log), [], `${input}: no read of the layout after the first write`);
});

// Bug it catches: a panel's observer firing (a resize of its head or body) made arrange() write the panel again,
// each write a layout of the page, for a panel drawn as it was. A round that finds every panel cut as the last round
// cut it writes nothing.
test('v2 refresh work: arrange() after every panel\'s observer fires with each panel the height it was writes nothing to the grid', () => {
  const { w } = activeOpen(100, STUB_RO);
  const { log, flush } = watchGrid(w);
  w.observers.forEach((o) => o.fn([]));
  const input = `${w.observers.length} panel observers fired, every panel still 100 px high`;
  assert.ok(w.frames.length > 0, `${input}: a round is queued`);
  while (w.frames.length) w.frames.shift()();
  flush();
  assert.deepEqual(log.filter(([kind]) => kind === 'write'), [], `${input}: nothing is written to the grid`);
});

// Bug it catches: Belt 3D measured the room below its stage at each animation frame, a layout read 60 times a second.
test('v2 refresh work: 3D View reads no layout in an animation frame unless the window was resized', async () => {
  const w = v2({ tab: 'belt3d', before: `window.DASH_BELT3D_SCENE = { createScene() { return { frame() {}, resize() {} }; } };`,
    extra: 'HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };' });
  deliver(w, full());
  await settle();
  for (const f of w.frames.splice(0)) f();
  let reads = 0;
  const count = (proto, name) => { const f = proto[name]; proto[name] = function (...a) { reads += 1; return f.apply(this, a); }; };
  count(w.Element.prototype, 'getBoundingClientRect');
  count(w.Element.prototype, 'getClientRects');
  const off = Object.getOwnPropertyDescriptor(w.HTMLElement.prototype, 'offsetHeight');
  Object.defineProperty(w.HTMLElement.prototype, 'offsetHeight', { ...off, get() { reads += 1; return off.get.call(this); } });
  const frames = (n) => { for (let i = 0; i < n; i += 1) { w.clock += 16; const fs = w.frames.splice(0); assert.ok(fs.length, 'the floor keeps drawing'); fs.forEach((f) => f()); } };
  frames(3);
  assert.equal(reads, 0, 'no layout read in a frame with the window as it was');
  w.dispatchEvent(new w.Event('resize'));
  frames(1);
  assert.ok(reads > 0, 'a resized window is measured at the next frame');
  reads = 0;
  frames(2);
  assert.equal(reads, 0, 'and only once');
});

// Bug it catches: a refresh ran the path pattern (built from the card's name) over a card's output again when the
// output was the same as before.
test('v2 refresh work: a refresh with the same output text runs no path pattern on it', () => {
  const w = v2({ query: '?tab=overview&view=board' });
  const data = full();
  const blocked = data.panels.needs.data.cards.blocked[0];
  blocked.tail = `not ok 1 - pays once at /work/${blocked.card}/test.js`;
  deliver(w, data);
  let built = 0;
  const R = w.RegExp;
  w.RegExp = new Proxy(R, { construct(t, args) { if (String(args[0]).includes(blocked.card)) built += 1; return Reflect.construct(t, args); } });
  // Needs you takes each blocked card's output box out and puts it back at each draw: counted, to know it drew it.
  let redrawn = 0;
  const remove = w.Element.prototype.remove;
  w.Element.prototype.remove = function () { if (this.matches('details.output')) redrawn += 1; return remove.call(this); };
  blocked.reason = 'tests failed three times';  // the panel is drawn again only when its data changed
  next(w, data);
  assert.ok(redrawn > 0, 'the output was drawn again');
  assert.equal(built, 0, 'the same output runs no path pattern');
  blocked.tail += '\nnot ok 2 - refunds';
  next(w, data);
  assert.ok(built > 0, 'new output runs the pattern, so the count above counts it');
});
