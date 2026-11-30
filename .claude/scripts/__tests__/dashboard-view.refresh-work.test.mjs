// SPDX-License-Identifier: Apache-2.0
// The work a refresh does, counted (#562): a read of the layout after a write lays the page out again, and a scroll
// over a page laid out many times each second stutters. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, expand, deliver, next, full, settle, cases, STUB_RO, STORE } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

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

// Bug it catches: the grid wrote one panel's size and read the next one's height, one panel at a time, so the browser
// laid out the page once a panel at each refresh. A round measures only the panels whose content changed (#1972: the
// others keep their height), so the refresh changes two panels: both are read in one run.
test('a grid layout round reads every panel\'s height before it writes any panel\'s place or height', () => {
  const w = boot();
  expand(w, 'declined');  // collapsed, Declined is not drawn until it opens
  const data = full();
  deliver(w, data);
  // The round the first draw queued (each panel measured again at its new width and with its grip shown) is run first.
  for (const f of w.frames.splice(0)) f();
  // The two changed panels are drawn 300 px high after the refresh, so the round has places to write: a round whose
  // panels measure as they did writes nothing (#1972).
  const changedEls = ['needs', 'declined'].map((id) => w.document.getElementById(`panel-${id}`));
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    return changedEls.includes(this) ? { left: 0, right: 300, width: 300, top: 0, bottom: 300, height: 300 } : rect.call(this);
  };
  const log = watchLayout(w);
  data.panels.needs.data.cards.blocked[0].reason = 'tests failed three times';
  data.panels.declined.data.lines[0].finding = '[P1] b.txt:2 another finding';
  next(w, data);
  for (const f of w.frames.splice(0)) f();
  const changed = ['panel-declined', 'panel-needs'];
  // Each run of panel reads with no write between them: one round reads all the panels it measures in one run.
  const runs = [];
  log.forEach(([kind, id], i) => {
    if (kind !== 'read') return;
    if (i > 0 && log[i - 1][0] === 'read') runs[runs.length - 1].push(id); else runs.push([id]);
  });
  assert.ok(runs.length > 0, 'the refresh laid the grid out');
  for (const run of runs) assert.deepEqual(run.slice().sort(), changed, 'both changed panels are read in one run, with no write between two reads');
  const lastRead = log.map((x) => x[0]).lastIndexOf('read');
  assert.ok(log.slice(lastRead).some(([kind, k]) => kind === 'write' && k === 'gridRow'), 'the panels are placed after they are all read');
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
const readsAfterWrite = (log) => log.slice(log.findIndex(([kind]) => kind === 'write') + 1).filter(([kind]) => kind === 'read').map(([, what, el]) => `${what} of ${el.id || el.className}`);
// Every panel of Overview open and drawn, each `px` high (jsdom lays nothing out), laid out.
function overviewOpen(px, extra = '') {
  const w = boot({ extra });
  const rect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    return this.matches('#grid > .panel') ? { left: 0, right: 300, width: 300, top: 0, bottom: px, height: px } : rect.call(this);
  };
  deliver(w, full());
  const ids = Array.from(w.document.querySelectorAll('#grid > .panel')).filter((p) => !p.hidden).map((p) => p.dataset.panel);
  ids.forEach((id) => expand(w, id));
  while (w.frames.length) w.frames.shift()();
  return { w, ids };
}

// Bug it catches: arrange() wrote each panel's new width and cut, then read the rows and the heights, then wrote the
// places: each read after a write laid the page out again, about once a panel each time the layout changed (#1975).
// A new column count (the window narrowed from 1440 to 1000 px) gives every panel a new width, so the one arrange()
// it queues cuts and measures every one of the 14 panels.
test('one arrange() over the 14 panels of Overview reads every cut, height and scrollHeight before its first write', () => {
  const { w, ids } = overviewOpen(120);
  assert.equal(ids.length, 14, `Overview shows 14 panels: ${ids.join(', ')}`);
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: 1000 });
  w.matchMedia = (q) => { const max = /max-width: (\d+)px/.exec(q); return { matches: max !== null && 1000 <= Number(max[1]), addEventListener() {} }; };
  w.dispatchEvent(new w.Event('resize'));
  const { log, flush } = watchGrid(w);
  const queued = w.frames.splice(0);
  assert.equal(queued.length, 1, 'the resize to 1000 px queues one frame');
  queued[0]();
  flush();
  const input = 'window 1440 -> 1000 px, Overview with 14 open panels';
  const panelReads = new Set(log.filter(([kind, what, el]) => kind === 'read' && what === 'getBoundingClientRect' && el.matches('#grid > .panel')).map(([, , el]) => el.id));
  assert.equal(panelReads.size, 14, `${input}: every panel is measured`);
  assert.ok(log.some(([kind, what]) => kind === 'read' && what === 'scrollHeight'), `${input}: the bodies' scrollHeight is read`);
  assert.equal(w.document.getElementById('grid').dataset.cols, '2', `${input}: the panels are placed in two columns`);
  assert.deepEqual(readsAfterWrite(log), [], `${input}: no read of the layout after the first write`);
});

// Bug it catches: a panel's observer firing (a resize of its head or body) made arrange() take the panel's packed
// height (minHeight) off and measure it again, then put the same height back: two writes, each a layout of the page,
// for a panel drawn as it was. One whose height is as the last round measured it now writes nothing.
test('arrange() after every panel\'s observer fires with each panel the height it was writes nothing to the grid', () => {
  const { w, ids } = overviewOpen(100, STUB_RO);
  const packed = ids.filter((id) => w.document.getElementById(`panel-${id}`).style.minHeight);
  assert.ok(packed.length > 0, 'some panels are grown to fill their grid rows (minHeight)');
  const { log, flush } = watchGrid(w);
  w.observers.forEach((o) => o.fn([]));
  while (w.frames.length) w.frames.shift()();
  flush();
  const input = `${w.observers.length} panel observers fired, every panel still 100 px high`;
  assert.ok(log.some(([kind, , el]) => kind === 'read' && el.matches('#grid > .panel')), `${input}: the panels are measured again`);
  assert.deepEqual(log.filter(([kind]) => kind === 'write'), [], `${input}: nothing is written to the grid`);
});

// Bug it catches: applyLayout() cut each panel to its length (clip) in its own loop, each cut a write then a read of
// the panel's rows, before arrange() cut them all again: one layout of the page for each cut panel at each change.
test('a change of the layout reads the grid in one run, arrange()\'s, with no write between two reads', () => {
  // Health, On the belt and Landed today each cut to one row, so that each has rows to measure.
  const cut = { health: 1, belt: 1, landed: 1 };
  const w = boot({ reducedMotion: true, store: { [STORE]: JSON.stringify({ tabs: { overview: { lengths: cut } } }) } });
  deliver(w, full());
  const { log, flush } = watchGrid(w);
  w.document.getElementById('panel-needs').querySelector('.tool.collapse').click();
  flush();
  const runs = log.reduce((n, [kind], i) => n + (kind === 'read' && (i === 0 || log[i - 1][0] === 'write') ? 1 : 0), 0);
  const input = `Needs you collapsed with motion off, lengths ${JSON.stringify(cut)}`;
  assert.ok(log.some(([kind, , el]) => kind === 'read' && el.closest('.panel-body') && !el.matches('.panel-body')), `${input}: a cut panel's rows are measured`);
  assert.equal(runs, 1, `${input}: every read comes in one run (reads: ${log.filter(([k]) => k === 'read').length})`);
});

// Bug it catches: flip() read one panel's new place, moved it, then read the layout again (offsetWidth) before the
// next panel: one layout of the page for each panel that moved.
test('a moved panel\'s slide reads every panel\'s new place before it moves any, and lays the start places out once', () => {
  const w = boot({ rects: true });
  deliver(w, full());
  const { log } = watchGrid(w);
  const S = Object.getPrototypeOf(w.document.body.style), d = Object.getOwnPropertyDescriptor(S, 'transform');
  Object.defineProperty(S, 'transform', { ...d, set(v) { if (v) log.push(['move']); d.set.call(this, v); } });
  w.document.getElementById('panel-needs').querySelector('.move-down').click();
  const at = log.findIndex(([kind]) => kind === 'move'), after = log.slice(at).filter(([kind]) => kind === 'read').map(([, what]) => what);
  const input = 'Needs you moved down with motion on';
  assert.equal(log.filter(([kind]) => kind === 'move').length, 2, `${input}: Needs you and the panel it passed slide`);
  assert.deepEqual(after, ['offsetWidth'], `${input}: after the first panel is moved, one read lays the start places out`);
});

// Bug it catches: Belt 3D measured the room below its stage at each animation frame, a layout read 60 times a second.
test('Belt 3D reads no layout in an animation frame unless the window was resized', async () => {
  const w = boot({ tab: 'belt3d', extra: `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
    window.DASH_BELT3D_SCENE = { createScene() { return { frame() {}, resize() {} }; } };` });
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
test('a refresh with the same output text runs no path pattern on it', () => {
  const w = boot();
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
