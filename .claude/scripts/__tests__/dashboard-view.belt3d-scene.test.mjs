// SPDX-License-Identifier: Apache-2.0
// Belt 3D's scene (belt3d-scene.js) itself, with the real three.js: only its WebGL renderer and the environment map
// it bakes with it are stand-ins, since Node has no WebGL. The stand-in renderer keeps the size it is given last
// (globalThis.sized), so a case reads whether the canvas was resized, which clears it until its next frame.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { register, createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { deliver, next, full, tick, frames, settle, expand, iso, T0, STORE } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const VIEW = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../dashboard');
const THREE_URL = pathToFileURL(path.join(VIEW, 'vendor/three/three.module.min.js')).href;
const STUB = `data:text/javascript,${encodeURIComponent(`export * from ${JSON.stringify(THREE_URL)};
export class WebGLRenderer { constructor() { this.domElement = document.createElement('canvas'); this.shadowMap = {}; this.capabilities = { getMaxAnisotropy: () => 1 }; }
  setPixelRatio() {} setSize(w, h) { globalThis.sized = [w, h]; }
  render(scene, camera) { this.domElement.onFrame?.(scene, camera); } }
export class PMREMGenerator {
  fromScene(room) {
    globalThis.pmrem = { room, disposed: false, resources: [] };
    room.traverse((o) => {
      for (const k of ['geometry', 'material']) {
        const r = o[k];
        if (!r || typeof r.dispose !== 'function') continue;
        const rec = { kind: k, disposed: 0 }, orig = r.dispose.bind(r);
        r.dispose = () => { rec.disposed += 1; return orig(); };
        globalThis.pmrem.resources.push(rec);
      }
    });
    return { texture: null };
  }
  dispose() { if (globalThis.pmrem) globalThis.pmrem.disposed = true; }
}`)}`;
// Every import of three.js, but the stand-in's own, gets the stand-in.
register(`data:text/javascript,${encodeURIComponent(`export async function resolve(s, c, next) {
  const r = await next(s, c);
  return r.url === ${JSON.stringify(THREE_URL)} && !String(c.parentURL).startsWith('data:') ? { url: ${JSON.stringify(STUB)}, shortCircuit: true } : r; }`)}`);

const { JSDOM } = createRequire(import.meta.url)('jsdom');
const dom = new JSDOM('<!doctype html><body></body>');
Object.assign(globalThis, { window: dom.window, document: dom.window.document, HTMLElement: dom.window.HTMLElement });
// The textures are drawn on a 2D canvas, which jsdom has not got: one that draws nothing stands in.
dom.window.HTMLCanvasElement.prototype.getContext = function () {
  return new Proxy({}, { get: (o, k) => (k in o ? o[k] : () => ({ addColorStop() {} })), set: (o, k, v) => { o[k] = v; return true; } });
};
const { createScene } = await import(pathToFileURL(path.join(VIEW, 'belt3d-scene.js')).href);

// A scene on a host of width x height (host.size, which a case changes), with a stand-in ResizeObserver: observed()
// runs each observer's callback, as the browser does once the host's size changed.
function open(width, height, opts = {}) {
  const seen = [], host = document.createElement('div'), labelsEl = document.createElement('div');
  host.size = { clientWidth: width, clientHeight: height };
  for (const k of ['clientWidth', 'clientHeight']) Object.defineProperty(host, k, { get: () => host.size[k] });
  host.append(labelsEl);
  document.body.append(host);
  window.ResizeObserver = class { constructor(fn) { seen.push(fn); } observe() {} };
  try {
    const s = createScene({ host, labelsEl, hover: opts.hover || (() => {}), pick: opts.pick || (() => {}), wake: opts.wake || (() => {}) });
    return Object.assign(s, { host, labelsEl, observed: () => seen.forEach((fn) => fn([])) });
  } finally { delete window.ResizeObserver; }
}
const el = () => document.createElement('div');
const heads = Array.from({ length: 8 }, el), bayEls = Array.from({ length: 4 }, el);
const row = (key) => ({ key, stuck: false, live: true, hot: false, at: 0, steps: ['now', 'todo', 'todo', 'todo', 'todo', 'todo'], name: el(), now: el(),
  marks: Array.from({ length: 6 }, el), back: null, label: el() });
const state = (rows, cards = [], motion = false) => ({ motion, open: false, heads, bays: bayEls, rows, cards });

// Bug it catches: a height-only window resize (a phone's address bar moving as the reader scrolls) arrived before the
// Board's next tick set --b3-room, with the host's height as it was; the window's resize listener took the new window
// height then, so when --b3-room shrank the host the observer saw no window change and resized the canvas, which shows
// black until its next frame.
test('belt3d scene: a window-height change, then the host shorter for its room, keeps the canvas', () => {
  const winH = window.innerHeight, s = open(1200, 700);
  try {
    s.frame(state([row('sample:c1-1')]), 0.016);
    assert.deepEqual(globalThis.sized, [1200, 700], 'drawn at the host\'s size');
    globalThis.sized = null;
    window.innerHeight = winH - 60;
    window.dispatchEvent(new window.Event('resize'));
    s.host.size = { clientWidth: 1200, clientHeight: 640 };
    s.observed();
    assert.equal(globalThis.sized, null, 'window height -60 (resize event first), then host 1200x700 -> 1200x640: the canvas is not resized');
  } finally { window.innerHeight = winH; }
});

// Bug it catches (the case the window listener was there for): a window made shorter with the host's height kept left
// the observer's window height stale, and a lane added later (the stage taller) read as that window change: the canvas
// kept its old height and part of the stage stayed blank.
test('belt3d scene: a lane added after a window-height change that left the host as it was fits the canvas', () => {
  const winH = window.innerHeight, s = open(1200, 700), one = row('sample:c1-1');
  try {
    s.frame(state([one]), 0.016);
    globalThis.sized = null;
    window.innerHeight = winH - 120;
    window.dispatchEvent(new window.Event('resize'));
    // The panel sets the stage's depth for two lanes (--b3-depth), so the host is taller by the next frame.
    s.host.size = { clientWidth: 1200, clientHeight: 760 };
    s.frame(state([one, row('sample:c2-2')]), 0.016);
    s.observed();
    assert.deepEqual(globalThis.sized, [1200, 760], 'window height -120 with host 1200x700 kept, then a lane more (host 1200x760): the canvas is fitted');
  } finally { window.innerHeight = winH; }
});

// Bug it catches: createScene() baked the temporary studio room into the environment map without disposing its box and
// light-panel geometries and materials, leaking GPU buffers on scene startup.
test('belt3d scene: temporary room geometries and materials are disposed after baking the environment map', () => {
  globalThis.pmrem = null;
  open(1200, 700);
  assert.ok(globalThis.pmrem && globalThis.pmrem.disposed, 'PMREMGenerator was disposed');
  assert.equal(globalThis.pmrem.resources.length, 8, '4 temporary room meshes contribute 4 geometries and 4 materials');
  assert.ok(globalThis.pmrem.resources.every((r) => r.disposed === 1), 'every temporary room geometry and material is disposed once');
});

// Bug it catches: every pointermove event ran raycasting and hover() synchronously without coalescing, and a queued
// move could still fire after pointerleave; coalescing must keep the latest coordinates per frame and cancel on leave.
test('belt3d scene: rapid pointermove events coalesce per animation frame and pointerleave cancels pending moves', () => {
  const origRaf = window.requestAnimationFrame, origCancel = window.cancelAnimationFrame;
  const queued = new Map();
  let seq = 0;
  window.requestAnimationFrame = (fn) => { seq += 1; queued.set(seq, fn); return seq; };
  window.cancelAnimationFrame = (id) => { queued.delete(id); };
  const flush = () => { const list = [...queued.values()]; queued.clear(); list.forEach((fn) => fn()); };
  const calls = [];
  const s = open(1200, 700, { hover: (k, x, y) => calls.push([k, x, y]) });
  try {
    s.frame(state([row('sample:c1-1')]), 0.016);
    const canvas = s.host.querySelector('canvas');
    canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 1200, height: 700 });
    const move = (x, y) => { const ev = new window.Event('pointermove'); ev.clientX = x; ev.clientY = y; canvas.dispatchEvent(ev); };
    move(600, 350);
    move(602, 351);
    move(604, 352);
    assert.equal(calls.length, 0, 'pointermove updates are deferred until the animation frame');
    assert.equal(queued.size, 1, 'multiple pointermove events schedule only one frame');
    flush();
    assert.equal(calls.length, 1, 'coalesced burst invokes hover once');
    assert.deepEqual(calls[0].slice(1), [604, 352], 'coalesced hover receives the latest pointer coordinates');
    move(608, 355);
    flush();
    assert.equal(calls.length, 2, 'a subsequent move on the next frame still repositions');
    assert.deepEqual(calls[1].slice(1), [608, 355], 'next-frame hover receives the updated coordinates');
    move(612, 358);
    assert.equal(queued.size, 1, 'pending move queued before pointerleave');
    canvas.dispatchEvent(new window.Event('pointerleave'));
    assert.equal(queued.size, 0, 'pointerleave cancels the pending move frame');
    assert.deepEqual(calls.at(-1), [null, 0, 0], 'pointerleave clears hover immediately');
    assert.equal(canvas.style.cursor, '', 'pointerleave clears pointer cursor');
    flush();
    assert.equal(calls.length, 3, 'cancelled move never fires after pointerleave');
  } finally {
    window.requestAnimationFrame = origRaf;
    window.cancelAnimationFrame = origCancel;
  }
});

// Belt 3D panel with a stub scene that tracks frame()/resize() calls and exposes hover/pick callbacks.
const PANEL_SCENE = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.b3frames = []; window.b3resizes = 0;
  window.DASH_BELT3D_SCENE = { createScene(o) {
    window.b3hover = o.hover; window.b3pick = o.pick; window.b3wake = o.wake;
    return {
      frame(st, dt) {
        if (window.b3drawError) throw window.b3drawError;
        window.b3frames.push({ camera: st.camera, selected: st.selected, motion: st.motion, open: st.open, rows: st.rows.length, cards: st.cards.length, cardKeys: st.cards.map((c) => c.key), dt });
        return true;
      },
      resize() { window.b3resizes += 1; },
    };
  } };`;

function clockSnap() {
  const d = full(), b = d.panels.belt3d.data;
  // Running card at 59 s: crosses 59 s -> 1 min on the next 1 s tick.
  b.belt[0].stepAt = iso(T0 - 59000);
  b.belt[0].track.since = iso(T0 - 59000);
  // Running Test card with a live test file started 10 s ago.
  b.belt[2].track.since = iso(T0 - 120000);
  b.belt[2].track.files = { run: 1, of: 3, now: { file: 'conveyor/tests/core.test.sh', at: iso(T0 - 10000) } };
  // Stuck card at 59 s: phone list minute label crosses 0 min -> 1 min.
  b.needs[0].since = iso(T0 - 59000);
  // Landed card at 59 s: bay tag crosses "Landed just now" -> "Landed 1 min ago".
  b.landed[0].time = iso(T0 - 59000);
  return d;
}

async function openPanel(opts = {}, snapshot = clockSnap()) {
  const w = v2({ tab: 'belt3d', list: ['belt3d'], extra: PANEL_SCENE, ...opts });
  expand(w, 'belt3d');
  deliver(w, snapshot);
  const stage = $(w, '.b3-stage');
  stage.getClientRects = () => [{ left: 0, top: 0, width: 1200, height: 700 }];
  stage.getBoundingClientRect = () => ({ left: 0, top: 0, width: 1200, height: 700 });
  await settle();
  frames(w);
  return { w, stage };
}

async function openCanvas() {
  const { w, stage } = await openPanel();
  const canvas = w.document.createElement('canvas');
  stage.append(canvas);
  return { w, stage, canvas };
}

test('belt3d: a draw error before webglcontextlost must not leave the restored floor in List', async () => {
  const { w, stage, canvas } = await openCanvas();
  try {
    w.b3drawError = new Error('shader log unavailable');
    w.b3wake();
    frames(w);
    assert.match($(w, '.b3-note').textContent, /shader log unavailable/);
    assert.ok(stage.hidden);
    canvas.dispatchEvent(new w.Event('webglcontextlost'));
    const before = w.b3frames.length;
    w.b3drawError = null;
    canvas.dispatchEvent(new w.Event('webglcontextrestored'));
    frames(w);
    assert.equal(stage.hidden, false);
    assert.ok(w.b3frames.length > before);
  } finally { w.close(); }
});

test('belt3d: a restored canvas resumes the floor without overriding a chosen List', async () => {
  const { w, stage, canvas } = await openCanvas();
  try {
    const modes = w.document.querySelectorAll('.b3v-strip .b3v-seg button');
    for (const list of [false, true]) {
      if (list) modes[1].click();
      canvas.dispatchEvent(new w.Event('webglcontextlost'));
      assert.ok(stage.hidden && modes[0].disabled);
      const before = w.b3frames.length;
      canvas.dispatchEvent(new w.Event('webglcontextrestored'));
      frames(w);
      assert.equal(stage.hidden, list);
      assert.equal(modes[0].disabled, false);
      assert.equal(w.b3frames.length > before, !list);
    }
  } finally { w.close(); }
});

test('belt3d: a failed push without a fix card cannot send Retry', async () => {
  const d = clockSnap();
  d.panels.belt3d.data.needs.push({ repo: 'sample', card: 'push', issue: 0, kind: 'blocked', title: 'Push failed' });
  const { w } = await openPanel({}, d);
  try {
    w.b3pick('sample:push');
    assert.match($(w, '.b3-detail.open').textContent, /Push failed/);
    assert.deepEqual([...w.document.querySelectorAll('.b3-actions button')].map((b) => b.textContent), ['Open Needs you →']);
  } finally { w.close(); }
});

// Bug it catches (#4644 slice 2): 3D View card actions showed "Sending…" in an answer-note instead of
// action-specific progress in the pressed button and result/host fact via ACT_FEEDBACK.
test('belt3d: Retry shows Retrying after confirmation, then Retried and host fact in the shared message', async () => {
  const { w } = await openPanel({ list: ['needs', 'belt3d'] });
  try {
    w.b3pick('sample:c2-13');
    const retry = [...w.document.querySelectorAll('.b3-actions button')].find((b) => b.textContent === 'Retry');
    assert.ok(retry);
    assert.equal(w.document.querySelector('.b3-actions .answer-note'), null);
    let resolvePost;
    w.reply = new Promise((resolve) => { resolvePost = resolve; });
    retry.click();
    assert.match(retry.textContent, /^Click again to retry/);
    retry.click();
    assert.equal(retry.textContent, 'Retrying');
    assert.ok(retry.classList.contains('is-run'));
    resolvePost(new Response('retried #13', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
    await settle();
    await settle();
    assert.equal(retry.textContent, '✓ Retried');
    assert.ok(retry.classList.contains('is-ok'));
    assert.match(w.document.querySelector('#toast-stack .toast.ok').textContent, /retried #13/);
  } finally { w.close(); }
});

// Bug it catches (F3): 3D View prefixed a local timeout error with "Not done:".
test('belt3d: Retry localError omits Not done prefix', async () => {
  const { w } = await openPanel({ list: ['needs', 'belt3d'] });
  try {
    w.b3pick('sample:c2-13');
    const retry = () => [...w.document.querySelectorAll('.b3-actions button')].find((b) => b.dataset.focus === 'belt3d:sample:c2-13:retry');
    const timeoutErr = Object.assign(new Error('No answer from the Board.'), { localError: 'No answer from the Board.' });
    w.fetch = async () => { throw timeoutErr; };
    retry().click();
    retry().click();
    await settle(); await settle();
    assert.equal(retry().parentElement.querySelector(`.af-why[data-for-focus="${retry().dataset.focus}"]`)?.textContent, 'No answer from the Board.');
  } finally { w.close(); }
});

// Bug it catches (F3): 3D View prefixed a taken 500 response with "Not done:".
test('belt3d: Retry taken 500 omits Not done prefix', async () => {
  const { w } = await openPanel({ list: ['needs', 'belt3d'] });
  try {
    w.b3pick('sample:c2-13');
    const retry = () => [...w.document.querySelectorAll('.b3-actions button')].find((b) => b.dataset.focus === 'belt3d:sample:c2-13:retry');
    w.reply = new Response('retried #13; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
    retry().click();
    retry().click();
    await settle(); await settle();
    assert.equal(retry().parentElement.querySelector(`.af-why[data-for-focus="${retry().dataset.focus}"]`)?.textContent, 'retried #13; ruling NOT logged');
  } finally { w.close(); }
});

test('belt3d: Test counts the stuck lane and inspector navigation follows the filter and focuses the crate', async () => {
  const { w, stage } = await openPanel();
  try {
    const testStep = w.document.querySelectorAll('.b3v-pill.step')[3];
    assert.equal(testStep.querySelector('b').textContent, '2');
    testStep.click();
    w.b3pick('sample:c2-13');
    $(w, '[aria-label="Next card"].b3-close').click();
    assert.match($(w, '.b3-detail.open h2').textContent, /#9/);
    $(w, '[aria-label="Previous card"].b3-close').click();
    stage.scrollIntoView = () => {};
    $(w, '.b3-focus').click();
    frames(w);
    assert.equal(w.b3frames.at(-1).rows, 2);
    assert.equal(w.b3frames.at(-1).camera, 'Focus');
    assert.equal(w.b3frames.at(-1).selected, 'sample:c2-13');
  } finally { w.close(); }
});

test('belt3d: a stuck reason links to the file in the issue repository', async () => {
  const d = clockSnap();
  d.panels.belt3d.data.needs[1].reason = 'see `lib/a.sh:12`';
  const { w } = await openPanel({}, d);
  try {
    w.b3pick('sample:c2-13');
    assert.equal($(w, '.b3-detail .why a').href, 'https://github.com/example/sample-project/blob/HEAD/lib/a.sh#L12');
  } finally { w.close(); }
});

// Both times must show the local zone. At noon in the fixture, Fix ended five minutes ago.
test('belt3d: a rework selection survives switching views with the local 24-hour clock', async () => {
  const { w, stage } = await openPanel({ store: { [STORE]: JSON.stringify({ time: '24-hour' }) } });
  try {
    assert.equal($(w, '.b3-ro.bl').textContent, '12:00:00 EST');
    $(w, '.b3-k-rework').click();
    const modes = w.document.querySelectorAll('.b3v-strip .b3v-seg button');
    modes[1].click();
    assert.equal(stage.hidden, true);
    const selected = $(w, '.b3-list [aria-pressed=true]');
    assert.match(selected.textContent, /#63/);
    assert.equal(selected.querySelectorAll('.pips i').length, 6);
    assert.equal($(w, '.b3-detail.open .b3-return').textContent, '↩ Fix → Review at 11:55 EST');
    modes[0].click();
    frames(w);
    assert.equal(stage.hidden, false);
    assert.deepEqual([...w.b3frames.at(-1).cardKeys], ['sample:c3-63']);
  } finally { w.close(); }
});

// A missing context used to leave a blank stage. Even cards outside the three bay slots need their live actions.
test('belt3d: without WebGL a fourth queued issue can be found, inspected and held', async () => {
  const w = v2({ tab: 'belt3d', extra: 'HTMLCanvasElement.prototype.getContext = () => null;' });
  try {
    const d = full(), queue = d.panels.belt3d.data.queue.next;
    queue.push({ ...queue[0], issue: 22 }, { repo: 'widgetshop', issue: 23, title: 'More work' });
    expand(w, 'belt3d');
    deliver(w, d);
    await settle();
    assert.equal($(w, '.b3-list').hidden, false);
    assert.match($(w, '.b3-note').textContent, /WebGL/);
    const field = $(w, '.b3v-find');
    field.value = '#23';
    field.dispatchEvent(new w.Event('input'));
    const rows = w.document.querySelectorAll('.b3-list > li');
    assert.equal(rows.length, 1);
    rows[0].click();
    assert.match($(w, '.b3-detail.open').textContent, /More work/);
    const hold = $(w, '.b3-actions button');
    hold.click();
    assert.equal(w.posts.some((p) => p.url === 'control'), false);
    hold.click();
    await settle();
    assert.deepEqual(w.posts.find((p) => p.url === 'control')?.body, { repo: 'widgetshop', action: 'hold', args: ['23'] });
  } finally { w.close(); }
});

test('belt3d redraw must drop the Test clock and file progress while getting ready', async () => {
  const { w } = await openPanel();
  try {
    const d = clockSnap();
    const card = d.panels.belt3d.data.belt[2];
    card.track.steps[3].ready = true;
    next(w, d);
    tick(w, 1000);
    frames(w);
    const lane = $(w, '.b3-nm[data-issue="9"]').nextElementSibling;
    assert.equal(lane.querySelector('.b3-l1 > span').textContent, 'Test: getting ready');
    const row = $(w, `.b3-list > li[data-key="card:${card.repo}:${card.card}"]`);
    assert.equal(row.querySelector('.b3-row-min').textContent, '');
  } finally { w.close(); }
});

// Bug it catches: periodic 1 s tick() called full draw() -> drawRows() -> room() and drawList(), forcing layout reads
// and rebuilding the phone list every second even when snapshot data did not change.
test('belt3d panel: periodic ticks refresh elapsed labels, minute transitions, and open details without drawRows/room/phone-list rebuilds', async () => {
  const { w, stage } = await openPanel();
  try {
    // One tick after initial roomed render: ensure room() ran at least once on visible stage.
    tick(w, 1000);
    frames(w);
    const runText = () => $(w, '.b3-nm[data-issue="63"]').nextElementSibling.querySelector('.b3-l1 > span').textContent;
    const testText = () => $(w, '.b3-nm[data-issue="9"]').nextElementSibling.querySelector('.b3-l1 > span').textContent;
    const phoneRow = (key) => $(w, `.b3-list > li[data-key="card:${key}"]`);
    const landedSub = () => $(w, '.b3-bc[data-issue="7"] .b3-s').textContent;
    const deckClock = () => $(w, '.b3-ro.bl').textContent;
    assert.equal(runText(), 'Review 2 · 1 min', 'first tick crossed 59 s -> 1 min on lane label');
    assert.equal(landedSub(), 'Landed 1 min ago', 'first tick crossed Landed just now -> Landed 1 min ago');
    assert.equal(phoneRow('sample:c3-63').querySelector('.b3-row-min').textContent, '1 min', 'phone list minute transitioned for running card');
    assert.equal(phoneRow('sample:c1-12').querySelector('.b3-row-min').textContent, '1 min', 'phone list minute transitioned for stuck card');

    const origCS = w.getComputedStyle.bind(w), origRect = stage.getBoundingClientRect.bind(stage), origStr = w.JSON.stringify.bind(w.JSON);
    const laneNode = $(w, '.b3-nm[data-issue="63"]');
    const origAttr = laneNode.getAttribute.bind(laneNode);
    let roomReads = 0, rectReads = 0, laneAttrReads = 0, listBuilds = 0;
    w.getComputedStyle = (...a) => { roomReads += 1; return origCS(...a); };
    stage.getBoundingClientRect = (...a) => { rectReads += 1; return origRect(...a); };
    laneNode.getAttribute = (...a) => { if (a[0] === 'data-issue') laneAttrReads += 1; return origAttr(...a); };
    w.JSON.stringify = (...a) => {
      if (Array.isArray(a[0]) && a[0][0] && (a[0][0].key === 'none' || String(a[0][0].key || '').startsWith('card:'))) listBuilds += 1;
      return origStr(...a);
    };

    // Re-deliver fresh 59 s snapshot so we measure steady-state ticks across the 59 s -> 1 min transition with spies.
    const d2 = clockSnap();
    d2.panels.belt3d.data.belt[0].stepAt = iso(w.clock - 59000);
    d2.panels.belt3d.data.belt[0].track.since = iso(w.clock - 59000);
    d2.panels.belt3d.data.belt[2].track.files.now.at = iso(w.clock - 10000);
    d2.panels.belt3d.data.needs[0].since = iso(w.clock - 59000);
    d2.panels.belt3d.data.landed[0].time = iso(w.clock - 59000);
    next(w, d2);
    frames(w);
    assert.ok(roomReads > 0 && rectReads > 0 && laneAttrReads > 0 && listBuilds > 0, 'a snapshot draw exercises drawRows(), room(), and drawList() (spies are live)');

    roomReads = 0; rectReads = 0; laneAttrReads = 0; listBuilds = 0;
    const listNode = phoneRow('sample:c3-63');
    const clockBefore = deckClock();
    w.b3frames.length = 0;

    tick(w, 1000);
    frames(w);
    assert.equal(roomReads, 0, 'periodic tick does not call room() / getComputedStyle');
    assert.equal(rectReads, 0, 'periodic tick does not read stage getBoundingClientRect');
    assert.equal(laneAttrReads, 0, 'periodic tick does not invoke drawRows()');
    assert.equal(listBuilds, 0, 'periodic tick does not rebuild phone list signature');
    assert.equal(w.b3frames.length, 0, 'settled scene does not redraw on a periodic 1 s tick');
    assert.equal(phoneRow('sample:c3-63'), listNode, 'phone list item node is updated in place');
    assert.equal($(w, '.b3-nm[data-issue="63"]'), laneNode, 'lane label node is kept in place');
    assert.equal(runText(), 'Review 2 · 1 min', 'lane elapsed label crossed 59 s -> 1 min');
    assert.match(testText(), /11 s/, 'live test file elapsed label advanced to 11 s');
    assert.equal(phoneRow('sample:c3-63').querySelector('.b3-row-min').textContent, '1 min', 'phone list minute updated in place');
    assert.match(phoneRow('sample:c7-9').querySelector('.b3-row-step').textContent, /11 s/, 'phone list live test step updated in place');
    assert.equal(phoneRow('sample:c1-12').querySelector('.b3-row-min').textContent, '1 min', 'phone list stuck minute updated in place');
    assert.equal(landedSub(), 'Landed 1 min ago', 'landed bay tag transitioned to 1 min ago');
    assert.notEqual(deckClock(), clockBefore, 'deck HUD clock advanced on tick');

    // Open details for a running card at 59 s and verify detail timestamps update on tick without room() or scene redraw.
    const d3 = clockSnap();
    d3.panels.belt3d.data.belt[0].stepAt = iso(w.clock - 59000);
    d3.panels.belt3d.data.belt[0].track.since = iso(w.clock - 59000);
    next(w, d3);
    frames(w);
    w.b3pick('sample:c3-63');
    frames(w);
    assert.match($(w, '.b3-detail').textContent, /59 s so far/, 'open details show 59 s so far before tick');
    roomReads = 0; rectReads = 0; laneAttrReads = 0; listBuilds = 0; w.b3frames.length = 0;
    tick(w, 1000);
    frames(w);
    assert.equal(roomReads, 0, 'tick with open details does not call room()');
    assert.equal(rectReads, 0, 'tick with open details does not read stage rect');
    assert.equal(laneAttrReads, 0, 'tick with open details does not invoke drawRows()');
    assert.equal(listBuilds, 0, 'tick with open details does not rebuild phone list');
    assert.equal(w.b3frames.length, 0, 'tick with open details does not trigger a full scene redraw');
    assert.match($(w, '.b3-detail').textContent, /1 min so far/, 'open details timestamp refreshed in place on tick');
  } finally { w.close(); }
});

// Bug it catches: skipping draw() in tick() could regress reduced-motion settling, tab reentry wakeup, window resize
// room() recalculation, or fullscreen fallback toggling.
test('belt3d panel: startup, tab reentry, resize, fullscreen toggle, and reduced motion remain intact', async () => {
  const { w, stage } = await openPanel({ reducedMotion: true });
  try {
    assert.ok(w.b3frames.length >= 1, 'scene draws on startup');
    assert.equal(w.b3frames.at(-1).motion, false, 'reduced-motion preference is passed to scene frames');
    w.b3frames.length = 0;
    // Normal 1 s tick keeps settled reduced-motion scene idle.
    tick(w, 1000);
    frames(w);
    assert.equal(w.b3frames.length, 0, 'settled reduced-motion scene stays idle on periodic tick');
    // Tab reentry (>1500 ms since last seen tick) wakes and draws the scene again.
    tick(w, 2000);
    frames(w);
    assert.equal(w.b3frames.length, 1, 'tab reentry (>1500 ms gap) redraws the scene');

    // Window resize (width change) schedules room() and a scene frame.
    const origRect = stage.getBoundingClientRect.bind(stage);
    let rectReads = 0;
    stage.getBoundingClientRect = (...a) => { rectReads += 1; return origRect(...a); };
    w.b3frames.length = 0;
    Object.defineProperty(w, 'innerWidth', { configurable: true, value: 1400 });
    w.dispatchEvent(new w.Event('resize'));
    frames(w);
    assert.equal(rectReads, 1, 'window resize measures room() on the next frame');
    assert.equal(w.b3frames.length, 1, 'window resize schedules a scene frame');

    // Fullscreen fallback toggle (jsdom has no Fullscreen API -> .b3-fill) enters and leaves cleanly.
    const panel = stage.closest('.panel'), btn = panel.querySelector('button.tool.full');
    const resizesBefore = w.b3resizes;
    btn.click();
    assert.equal(panel.classList.contains('b3-fill'), true, 'clicking fullscreen enters window-fill fallback');
    assert.equal(panel.classList.contains('b3-headless'), true, 'fullscreen moves button into header strip');
    assert.equal(w.b3resizes, resizesBefore + 1, 'entering fullscreen resizes the scene');
    btn.click();
    assert.equal(panel.classList.contains('b3-fill'), false, 'clicking again leaves window-fill');
    assert.equal(w.b3resizes, resizesBefore + 2, 'leaving fullscreen resizes the scene again');
  } finally { w.close(); }
});

// Bug it catches: skipping work when hovering the same key could freeze tooltip position or stale elapsed content,
// while full redraws on hover would force room() reads and replace tooltip child nodes on every pointer move.
test('belt3d panel: hovering the same key repositions tooltip and refreshes content in place without room() or scene redraw', async () => {
  const { w } = await openPanel();
  try {
    const tip = $(w, '.b3-tip');
    const origCS = w.getComputedStyle.bind(w);
    let roomReads = 0;
    w.getComputedStyle = (...a) => { roomReads += 1; return origCS(...a); };

    w.b3hover('sample:c3-63', 120, 140);
    frames(w);
    const titleEl = tip.querySelector('b'), smallEl = tip.querySelector('small');
    assert.equal(tip.hidden, false, 'hover shows tooltip');
    assert.match(tip.textContent, /59 s/, 'tooltip shows initial elapsed time');
    assert.equal(tip.style.transform, 'translate(134px, 158px)', 'tooltip positioned at initial pointer coordinates');
    assert.equal(roomReads, 0, 'hovering a card does not trigger room()');

    // Tick crosses 59 s -> 1 min while still hovering, then another hover on the same key moves the tooltip.
    w.b3frames.length = 0;
    tick(w, 1000);
    frames(w);
    assert.match(tip.textContent, /1 min/, 'visible tooltip updates elapsed time on tick');
    w.b3hover('sample:c3-63', 200, 180);
    frames(w);
    assert.equal(tip.style.transform, 'translate(214px, 198px)', 'hovering the same key repositions tooltip');
    assert.equal(tip.querySelector('b'), titleEl, 'tooltip title node is reused in place');
    assert.equal(tip.querySelector('small'), smallEl, 'tooltip status node is reused in place');
    assert.equal(roomReads, 0, 'same-key hover does not trigger room()');
    assert.equal(w.b3frames.length, 0, 'same-key hover does not trigger a scene frame');

    w.b3hover(null, 0, 0);
    assert.equal(tip.hidden, true, 'leaving hover hides tooltip');
  } finally { w.close(); }
});

// A narrow scene must still submit its lanes and all four bays to Three.js when the camera changes.
test('belt3d scene: compact cameras render the selected crate, return arc and both rows of bays', () => {
  const s = open(390, 700), lane = row('sample:c1-1');
  lane.back = { from: 1, to: 2 };
  lane.at = 2;
  const card = { key: lane.key, kind: 'run', row: 0, at: 2, bay: null, badge: el() };
  let scene, camera;
  s.host.querySelector('canvas').onFrame = (world, cam) => { scene = world; camera = cam; };
  const model = { ...state([lane], [card]), selected: card.key };
  const views = new Set();
  for (const preset of ['Command', 'Hero', 'Top', 'Focus']) {
    s.frame({ ...model, camera: preset }, 0.016);
    views.add(camera.position.toArray().join(','));
  }
  assert.equal(views.size, 4);
  const bays = [];
  let arc, crate;
  scene.traverseVisible((o) => {
    if (bayEls.includes(o.element)) bays.push(o.position);
    if (o.isLine && !o.isLineSegments) arc = o;
    if (o.userData.card === card.key) crate = o.parent;
  });
  assert.equal(bays.length, 4);
  assert.equal(new Set(bays.map((p) => p.z)).size, 2);
  assert.equal(new Set(bays.map((p) => p.x)).size, 2);
  assert.ok(arc.scale.x > 0, 'Review to Fix travels right');
  assert.equal(arc.parent.position.x + arc.scale.x, crate.position.x);
  const before = camera.position.clone();
  s.frame({ ...model, camera: 'Focus', auto: true, motion: true }, 0.05);
  assert.ok(camera.position.distanceTo(before) > 0, 'auto-orbit moves the focus camera');
});

// Bug it catches: departing crates kept CSS2DObject tag/badge attached while fading out, so CSS2DRenderer re-appended
// pruned .b3-bc/.b3-rd overlay nodes back into labelsEl on every fade frame; omitting off-floor cards must also keep
// bay-to-lane crate adoption and departing fade-out cleanup working.
test('belt3d scene: departing crates detach pruned overlay nodes while fading out and adopted crates drop old bay tags', () => {
  const s = open(1200, 700);
  const badgeEl = el(), tag20 = el(), tag21 = el();
  const r1 = row('sample:c1-1');
  const laneCard = { key: 'sample:c1-1', from: null, kind: 'run', row: 0, at: 1, bay: null, slot: null, tag: null, badge: badgeEl };
  const bay20 = { key: 'sample#20', from: null, kind: 'queued', row: null, at: -1, bay: 0, slot: 0, tag: tag20, badge: null };
  const bay21 = { key: 'sample#21', from: null, kind: 'queued', row: null, at: -1, bay: 0, slot: 1, tag: tag21, badge: null };
  for (let i = 0; i < 10; i += 1) s.frame(state([r1], [laneCard, bay20, bay21], true), 0.05);
  assert.equal(s.labelsEl.contains(badgeEl), true, 'active lane badge is attached before departure');
  assert.equal(s.labelsEl.contains(tag20), true, 'bay tag for adopted card is attached before pickup');
  assert.equal(s.labelsEl.contains(tag21), true, 'bay tag for departing card is attached before departure');

  // Panel prunes old overlay DOM nodes; sample:c1-1 and sample#21 depart while sample#20 is adopted onto lane 0.
  badgeEl.remove(); tag20.remove(); tag21.remove();
  const r20 = row('sample:c8-20');
  const adopted = { key: 'sample:c8-20', from: 'sample#20', kind: 'run', row: 0, at: 0, bay: null, slot: null, tag: null, badge: null };
  const midFade = s.frame(state([r20], [adopted], true), 0.016);
  assert.equal(midFade, false, 'departing crates fading out and adopted crate gliding keep scene active');
  assert.equal(s.labelsEl.contains(badgeEl), false, 'departing lane badge is not re-appended by CSS2DRenderer');
  assert.equal(s.labelsEl.contains(tag21), false, 'departing bay tag is not re-appended by CSS2DRenderer');
  assert.equal(s.labelsEl.contains(tag20), false, 'adopted crate detaches its old bay tag');

  // Remove the remaining card too and verify departing crates finish fading out and settle cleanly.
  let settled = false;
  for (let i = 0; i < 80; i += 1) {
    settled = s.frame(state([], [], true), 0.05);
    if (settled) break;
  }
  assert.equal(settled, true, 'all departing crates finish fading out and settle the scene');
  assert.equal(s.labelsEl.contains(badgeEl), false, 'pruned badge stays detached after fade settles');
  assert.equal(s.labelsEl.contains(tag21), false, 'pruned bay tag stays detached after fade settles');
});

// Bug it catches: drawBadges(), drawBays(), draw(), and syncHot() allocated hidden .b3-rd.off/.b3-bc.off overlay nodes
// and passed every off-floor backlog card into view.state.cards and hover scans.
test('belt3d panel: large backlog bounds overlay DOM nodes and scene cards while keeping totals, hover, pruning, and off-floor dependency details intact', async () => {
  const mkBacklog = () => {
    const d = full(), b = d.panels.belt3d.data, P = 'https://github.com/example/sample-project/issues';
    b.queue.next = Array.from({ length: 45 }, (_, i) => ({ repo: 'sample', issue: 200 + i, title: `Queued ${i}`, url: `${P}/${200 + i}` }));
    b.queue.held = Array.from({ length: 45 }, (_, i) => ({ repo: 'sample', issue: 300 + i, title: `Held ${i}`, url: `${P}/${300 + i}` }));
    b.queue.waiting = Array.from({ length: 10 }, (_, i) => ({ repo: 'sample', issue: 400 + i, title: `Waiting ${i}`, url: `${P}/${400 + i}`, waitsFor: [i === 0 ? 240 : 200] }));
    b.landed = Array.from({ length: 5 }, (_, i) => ({ repo: 'sample', card: `c9-${500 + i}`, issue: 500 + i, title: `Landed ${i}`, url: `${P}/${500 + i}`, time: iso(T0 - (i + 1) * 60000), usd: 0.5, reviews: [] }));
    return d;
  };
  const { w } = await openPanel();
  try {
    w.b3frames.length = 0;
    next(w, mkBacklog());
    frames(w);
    const labels = $(w, '.b3-labels');
    assert.equal(labels.querySelectorAll('.b3-bc').length, 12, 'bay tag DOM nodes are bounded to 3 per bay (12 total) despite 105 bay/backlog cards');
    assert.equal(labels.querySelectorAll('.b3-bc.off').length, 0, 'no hidden off-floor .b3-bc.off bay tag nodes are allocated');
    assert.equal(labels.querySelectorAll('.b3-rd').length, 1, 'round badge DOM nodes are allocated only for active lane cards with round > 1');
    assert.equal(labels.querySelectorAll('.b3-rd.off').length, 0, 'no hidden .b3-rd.off round badge nodes are allocated');
    // 8 column heads + 4 bay heads + 5 lanes * 9 labels + 12 bay tags + 1 round badge = 70 .b3-lb nodes.
    assert.equal(labels.querySelectorAll('.b3-lb').length, 70, 'total .b3-lb overlay count stays bounded to floor heads, lanes, visible bay tags, and active badges');
    const last = w.b3frames.at(-1);
    assert.equal(last.cards, 17, 'scene state.cards contains only the 5 active lanes + 12 visible bay cards');
    assert.equal(last.cardKeys.includes('sample#240'), false, 'off-floor queued backlog card is excluded from scene state.cards');
    assert.equal(last.cardKeys.includes('sample#340'), false, 'off-floor held backlog card is excluded from scene state.cards');

    // Full backlog totals remain accurate in both the header strip and bay headers.
    assert.equal($(w, '.b3-k-queued b').textContent, '45', 'header strip keeps full queued total');
    assert.equal($(w, '.b3-k-held b').textContent, '45', 'header strip keeps full held total');
    assert.equal($(w, '.b3-k-waiting b').textContent, '10', 'header strip keeps full waiting total');
    assert.equal($(w, '.b3-k-landed b').textContent, '5', 'header strip keeps full landed total');
    assert.equal($(w, '.b3-bh-queued b').textContent, '45', 'queued bay header keeps full total');
    assert.equal($(w, '.b3-bh-queued em').textContent, '3 shown', 'queued bay header notes 3 shown');

    // Hover highlights visible bay tags via view.tags without allocating extra nodes.
    w.b3hover('sample#200', 120, 140);
    assert.equal($(w, '.b3-bc[data-issue="200"]').classList.contains('hot'), true, 'hover marks visible bay tag hot');
    w.b3hover(null, 0, 0);
    assert.equal($(w, '.b3-bc[data-issue="200"]').classList.contains('hot'), false, 'leaving hover clears hot class on bay tag');
    assert.equal(labels.querySelectorAll('.b3-bc').length, 12, 'hovering allocates no extra bay tag nodes');

    // Open details for visible waiting card #400 whose dependency #240 is deep off-floor in queue.next.
    w.b3pick('sample#400');
    const depChip = () => $(w, '.b3-detail .b3-dep .chip, .b3-detail .b3-dep [class*="chip"]');
    assert.equal(depChip().textContent.trim(), 'Queued', 'details resolves off-floor backlog dependency state from full model');
    const d2 = mkBacklog(), b2 = d2.panels.belt3d.data;
    const picked = b2.queue.next.splice(40, 1)[0];
    b2.belt.push({ repo: 'sample', card: 'c8-240', issue: picked.issue, title: picked.title, url: picked.url, step: 'build', stepAt: iso(T0 - 30000), landed: false, waitsOn: null, usd: null, turns: null, reviews: [] });
    next(w, d2);
    frames(w);
    assert.match(depChip().textContent, /Build/, 'dependency-only update for an off-floor card refreshes open details');

    // Shrinking bays and clearing round > 1 prunes stale .b3-bc and .b3-rd DOM nodes immediately.
    const d3 = mkBacklog(), b3 = d3.panels.belt3d.data;
    b3.queue.next = b3.queue.next.slice(0, 1);
    b3.queue.held = [];
    b3.belt[0].step = 'tests';
    b3.belt[0].track.at = 3;
    b3.belt[0].track.steps[1].state = 'done';
    b3.belt[0].track.steps[3].state = 'now';
    b3.belt[0].track.records = [{ name: 'building', at: iso(T0 - 120000) }, { name: 'tests', at: null }];
    w.b3frames.length = 0;
    next(w, d3);
    frames(w);
    assert.equal(labels.querySelectorAll('.b3-rd').length, 0, 'clearing round > 1 prunes the stale .b3-rd badge node immediately');
    assert.equal(labels.querySelectorAll('.b3-bc').length, 7, 'shrinking bays prunes stale .b3-bc nodes immediately (1 queued + 0 held + 3 waiting + 3 landed)');
    assert.equal(w.b3frames.at(-1).cards, 12, 'scene state.cards shrinks to 5 active lanes + 7 visible bay cards');
  } finally { w.close(); }
});

// Bug it catches (#4617): Belt 3D sixOf() marked every step before `at` as done when track was missing, showing Review
// and Fix green during a card's first test before either ran, including across a build -> tests (no track) -> tests update.
test('belt3d leaves Review and Fix to do during a first test without a track, marks Review done when reviewed, and keeps prior finished steps', async () => {
  const NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  const mkTrack = (at, states) => ({ at, since: iso(T0 - 30000), steps: NAMES.map((name, i) => ({ name, state: states[i] })), records: [] });
  const card = (issue, cid, step, track, reviews = []) => ({
    repo: 'sample', card: cid, issue, title: `Card ${issue}`, url: `https://example.com/${issue}`,
    step, stepAt: iso(T0 - 30000), landed: false, waitsOn: null, usd: null, turns: null, reviews, track,
  });
  const snap = (belt) => ({
    ...full(),
    panels: {
      ...full().panels,
      belt3d: { error: null, data: { repos: ['sample'], byRepo: {}, belt, queue: { next: [], held: [], waiting: [] }, needs: [], landed: [] } },
    },
  });
  const marksOf = (w, issue) => {
    let el = $(w, `.b3-nm[data-issue="${issue}"]`).nextElementSibling; // .b3-st
    const out = [];
    for (let i = 0; i < 6; i += 1) { el = el.nextElementSibling; out.push(el.className.split(' ').pop()); }
    return out;
  };
  const { w } = await openPanel({}, snap([
    card(101, 'c1-101', 'tests', null, []),
    card(102, 'c1-102', 'tests', null, [{ round: 1, verdict: 'GO', counts: null }]),
    card(103, 'c1-103', 'build', mkTrack(0, ['now', 'todo', 'todo', 'todo', 'todo', 'todo'])),
    card(104, 'c1-104', 'review', mkTrack(1, ['done', 'done', 'todo', 'todo', 'todo', 'todo'])),
  ]));
  try {
    assert.deepEqual(marksOf(w, 101), ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
    assert.deepEqual(marksOf(w, 102), ['done', 'done', 'todo', 'now', 'todo', 'todo']);
    assert.deepEqual(marksOf(w, 103), ['now', 'todo', 'todo', 'todo', 'todo', 'todo']);

    // Middle update drops track when build moves to its first test and when review moves to test.
    next(w, snap([
      card(103, 'c1-103', 'tests', null, []),
      card(104, 'c1-104', 'tests', null, []),
    ]));
    frames(w);
    assert.deepEqual(marksOf(w, 103), ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
    assert.deepEqual(marksOf(w, 104), ['done', 'done', 'todo', 'now', 'todo', 'todo']);

    // Real track arrives after the no-track row.
    next(w, snap([
      card(103, 'c1-103', 'tests', mkTrack(3, ['done', 'todo', 'todo', 'now', 'todo', 'todo'])),
    ]));
    frames(w);
    assert.deepEqual(marksOf(w, 103), ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
  } finally { w.close(); }
});
