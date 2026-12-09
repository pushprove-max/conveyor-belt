// SPDX-License-Identifier: Apache-2.0
// Belt 3D's scene (belt3d-scene.js) itself, with the real three.js: only its WebGL renderer and the environment map
// it bakes with it are stand-ins, since Node has no WebGL. The stand-in renderer keeps the size it is given last
// (globalThis.sized), so a case reads whether the canvas was resized, which clears it until its next frame.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { register, createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const VIEW = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../dashboard');
const THREE_URL = pathToFileURL(path.join(VIEW, 'vendor/three/three.module.min.js')).href;
const STUB = `data:text/javascript,${encodeURIComponent(`export * from ${JSON.stringify(THREE_URL)};
export class WebGLRenderer { constructor() { this.domElement = document.createElement('canvas'); this.shadowMap = {}; this.capabilities = { getMaxAnisotropy: () => 1 }; }
  setPixelRatio() {} setSize(w, h) { globalThis.sized = [w, h]; } render() {} }
export class PMREMGenerator { fromScene() { return { texture: null }; } dispose() {} }`)}`;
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
function open(width, height) {
  const seen = [], host = document.createElement('div'), labelsEl = document.createElement('div');
  host.size = { clientWidth: width, clientHeight: height };
  for (const k of ['clientWidth', 'clientHeight']) Object.defineProperty(host, k, { get: () => host.size[k] });
  host.append(labelsEl);
  document.body.append(host);
  window.ResizeObserver = class { constructor(fn) { seen.push(fn); } observe() {} };
  try {
    const s = createScene({ host, labelsEl, hover() {}, pick() {}, wake() {} });
    return Object.assign(s, { host, observed: () => seen.forEach((fn) => fn([])) });
  } finally { delete window.ResizeObserver; }
}
const el = () => document.createElement('div');
const heads = Array.from({ length: 8 }, el), bayEls = Array.from({ length: 4 }, el);
const row = (key) => ({ key, stuck: false, live: true, hot: false, at: 0, steps: ['now', 'todo', 'todo', 'todo', 'todo', 'todo'], name: el(), now: el(),
  marks: Array.from({ length: 6 }, el), back: null, label: el() });
const state = (rows) => ({ motion: false, open: false, heads, bays: bayEls, rows, cards: [] });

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
