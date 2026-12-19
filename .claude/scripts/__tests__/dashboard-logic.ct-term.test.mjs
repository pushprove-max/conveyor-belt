// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the async Ghostty terminal adapter (parts/ct-term.js, window.CT_TERM, #3707).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { JSDOM } from 'jsdom';
import { Ghostty, OSC8LinkProvider, Terminal, UrlRegexProvider } from '../../dashboard/vendor/ghostty/ghostty-web.js';

const GHOSTTY_WASM_URL = new URL('../../dashboard/vendor/ghostty/ghostty-vt.wasm', import.meta.url);
let ghosttyPromise;
function loadRealGhostty() {
  if (!ghosttyPromise) {
    ghosttyPromise = WebAssembly.compile(readFileSync(GHOSTTY_WASM_URL))
      .then((mod) => WebAssembly.instantiate(mod, { env: { log: () => {} } }))
      .then((inst) => new Ghostty(inst));
  }
  return ghosttyPromise;
}

async function withWheelTerm({ cols = 80, rows = 24 } = {}, fn) {
  const ghostty = await loadRealGhostty();
  const term = new Terminal({ ghostty, cols, rows });
  const wasmTerm = ghostty.createTerminal(cols, rows);
  const emitted = [];
  const sub = term.onData((data) => emitted.push(data));
  term.wasmTerm = wasmTerm;
  term.canvas = { getBoundingClientRect: () => ({ left: 100, top: 50, width: cols * 10, height: rows * 20 }) };
  term.renderer = { getMetrics: () => ({ width: 10, height: 20 }) };
  const wheel = (overrides = {}) => {
    let prevented = false;
    let stopped = false;
    term.handleWheel({
      deltaY: 0,
      deltaMode: 0,
      clientX: 125,
      clientY: 95,
      shiftKey: false,
      altKey: false,
      ctrlKey: false,
      preventDefault() { prevented = true; },
      stopPropagation() { stopped = true; },
      ...overrides,
    });
    return { prevented, stopped };
  };
  try {
    await fn({ term, wasmTerm, emitted, wheel });
  } finally {
    sub.dispose();
    wasmTerm.free();
  }
}

const SRC = readFileSync(new URL('../../dashboard/parts/ct-term.js', import.meta.url), 'utf8');
const ESC = '\u001b';
// Copy vm-realm objects into this realm so deepStrictEqual compares values rather than Object.prototype.
const plain = (x) => (x && typeof x === 'object' ? { ...x } : x);

function makeEnv({ visibility = 'visible', memBytes = 19 * 64 * 1024, proposedDims = { cols: 120, rows: 40 } } = {}) {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>');
  const { window } = dom;
  const doc = window.document;
  let visState = visibility;
  Object.defineProperty(doc, 'visibilityState', { configurable: true, get: () => visState });

  const focusCalls = [];
  const openCalls = [];
  const clipboardWrites = [];
  let clipboardReads = 0;
  let clipboardImpl = {
    writeText(text) { clipboardWrites.push(text); return Promise.resolve(); },
    readText() { clipboardReads += 1; return Promise.resolve('SECRET'); },
  };
  Object.defineProperty(window.navigator, 'clipboard', { configurable: true, get: () => clipboardImpl });
  window.open = (url, target, features) => {
    openCalls.push({ url, target, features });
    return null;
  };
  window.DASH_FOCUS = {
    focusQuiet(el) { focusCalls.push({ kind: 'quiet', el }); },
    focusInto(el) { focusCalls.push({ kind: 'into', el }); },
  };
  vm.runInNewContext(SRC, { window, document: doc, URL });

  const host = doc.getElementById('host');
  const loadCalls = [];
  const canceledFrames = [];
  let nextFrameId = 10;
  const ghostty = {
    memory: { buffer: new ArrayBuffer(memBytes) },
  };
  const terms = [];
  const fits = [];

  class FakeTerminal {
    constructor(opts) {
      this.opts = opts;
      this.opened = false;
      this.disposed = false;
      this.resizes = [];
      this.writes = [];
      this.writeCallbacks = [];
      this.renderStarts = 0;
      this.syncWrite = false;
      this.writeReply = null;
      this.queuedResponse = null;
      this.dataListeners = new Set();
      this.dataSubDisposed = false;
      this.addons = [];
      this.bareFocusCalls = 0;
      this.animationFrameId = undefined;
      this.scrollAnimationFrame = undefined;
      this.bracketedPaste = false;
      this.selected = false;
      this.wasmTerm = {
        readResponse: () => { const r = this.queuedResponse; this.queuedResponse = null; return r; },
        hasBracketedPaste: () => this.bracketedPaste,
      };
      this.onData = (cb) => {
        this.dataListeners.add(cb);
        return { dispose: () => { this.dataSubDisposed = true; this.dataListeners.delete(cb); } };
      };
      this.emitData = (d) => { for (const cb of this.dataListeners) cb(d); };
      terms.push(this);
    }
    open(el) {
      this.opened = true;
      this.element = el;
      this.textarea = doc.createElement('textarea');
      this.textarea.focus = () => { this.bareFocusCalls += 1; };
      el.appendChild(this.textarea);
      this.renderer = {
        hoveredHyperlinkId: 0,
        setHoveredHyperlinkId(id) { this.hoveredHyperlinkId = id; },
        theme: this.opts && this.opts.theme ? { ...this.opts.theme } : {},
        renderedBg: [],
        renderedText: [],
        setTheme(t) { this.theme = { ...t }; },
        renderCellBackground(cell, col, row) { this.renderedBg.push({ cell: plain(cell), col, row }); },
        renderCellText(cell, col, row) { this.renderedText.push({ cell: plain(cell), col, row }); },
      };
      this.linkDetector = {
        providers: [new OSC8LinkProvider(this), new UrlRegexProvider(this)],
        dispose() {
          this.disposed = true;
          for (const p of this.providers) p.dispose();
          this.providers.length = 0;
        },
      };
      this.startRenderLoop();
    }
    startRenderLoop() {
      this.renderStarts += 1;
      this.animationFrameId = nextFrameId++;
    }
    write(chunk, cb) {
      this.writes.push(chunk.slice());
      if (this.writeReply !== null) this.emitData(this.writeReply);
      this.processTerminalResponses();
      if (this.syncWrite) {
        if (cb) cb();
      } else if (cb) {
        this.writeCallbacks.push(cb);
      }
    }
    processTerminalResponses() {
      const r = this.wasmTerm.readResponse();
      if (r) this.emitData(r);
    }
    paste(text) {
      this.emitData(this.wasmTerm.hasBracketedPaste() ? `${ESC}[200~${text}${ESC}[201~` : text);
    }
    hasSelection() {
      return this.selected;
    }
    resize(cols, rows) {
      this.resizes.push({ cols, rows });
    }
    loadAddon(addon) {
      this.addons.push(addon);
      addon.activate(this);
    }
    dispose() {
      this.disposed = true;
    }
  }

  class FakeFitAddon {
    constructor() { this.activated = false; this.disposed = false; fits.push(this); }
    activate(t) { this.activated = Boolean(t); }
    proposeDimensions() { return proposedDims; }
    dispose() { this.disposed = true; }
  }

  const makeAdapter = (extra = {}) => window.CT_TERM.createTermAdapter({
    win: window,
    doc,
    load: async (path) => { loadCalls.push(path); return ghostty; },
    Terminal: FakeTerminal,
    FitAddon: FakeFitAddon,
    caf: (id) => canceledFrames.push(id),
    encode: (s) => new TextEncoder().encode(s),
    ...extra,
  });

  const setVisibility = (next) => {
    visState = next;
    doc.dispatchEvent(new window.Event('visibilitychange'));
  };

  return {
    dom, window, doc, host, CT: window.CT_TERM, ghostty, terms, fits,
    loadCalls, focusCalls, openCalls, clipboardWrites, canceledFrames, makeAdapter, setVisibility,
    getClipboardReads: () => clipboardReads,
    setClipboard: (next) => { clipboardImpl = next; },
    cleanup: () => window.close(),
  };
}

function setTermLines(term, rows, uris = {}) {
  const lines = rows.map((row) => {
    const text = typeof row === 'string' ? row : row.text;
    const ids = typeof row === 'string' ? [] : (row.ids || []);
    return {
      length: text.length,
      getCell(col) {
        if (col < 0 || col >= text.length) return undefined;
        return {
          getCodepoint: () => text.codePointAt(col),
          getHyperlinkId: () => ids[col] || 0,
        };
      },
    };
  });
  term.buffer = { active: { length: lines.length, getLine: (y) => lines[y] } };
  term.wasmTerm.getHyperlinkUri = (id) => uris[id] || '';
}

function queryProvider(provider, row) {
  let out;
  provider.provideLinks(row, (links) => { out = links; });
  return out ? Array.from(out) : [];
}

// Bug it catches: default ghostty-web init() fetches a data: URL blocked by connect-src 'self',
// leaves unsafe auto-registered OSC 8/URL link providers unwrapped, or caps scrollback below tmux's 10000 lines.
test('mount loads explicit wasm URL, enforces 10000-line scrollback, and wraps vendored link providers in place', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { terminalOptions: { scrollback: 50000, cursorBlink: true } });
    const term = env.terms[0];
    assert.deepEqual(env.loadCalls, ['/vendor/ghostty/ghostty-vt.wasm']);
    assert.equal(term.opts.ghostty, env.ghostty);
    assert.equal(term.opts.scrollback, 10000);
    assert.equal(env.CT.SCROLLBACK_LINES, 10000);
    assert.equal(term.opts.cursorBlink, true);
    assert.ok(term.linkDetector, 'linkDetector stays attached for safe link providers');
    assert.equal(term.linkDetector.providers.length, 2, 'only vendored OSC 8 and URL providers remain registered');
    assert.ok(term.linkDetector.providers[0] instanceof OSC8LinkProvider);
    assert.ok(term.linkDetector.providers[1] instanceof UrlRegexProvider);
    assert.equal(term.opened, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3750, D1): plain-text URL provider requires Ctrl/Cmd for normal left-click, opens on
// non-primary buttons or drag-selection, accepts non-http(s) schemes, or drops noopener,noreferrer.
test('safe URL provider allows only http(s) links, opens on left-click with noopener,noreferrer, and suppresses drag-select', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const urlProvider = term.linkDetector.providers[1];
    const dispatchMouse = (target, type, init) => {
      target.dispatchEvent(new env.window.MouseEvent(type, { bubbles: true, ...init }));
    };
    setTermLines(term, [
      'see http://example.com/a, (https://example.org/b?x=1).',
      'bad javascript:alert(1) data:text/html,hi mailto:u@example.com ftp://example.com ssh://h git://h tel:123 magnet:?xt=urn:btih:1 gemini://h gopher://h news:g file:///etc/passwd https://...',
    ]);

    const safeLinks = queryProvider(urlProvider, 0);
    assert.deepEqual(safeLinks.map((l) => l.text), ['http://example.com/a', 'https://example.org/b?x=1']);
    assert.deepEqual(plain(safeLinks[0].range.start), { x: 4, y: 0 });
    assert.deepEqual(plain(safeLinks[0].range.end), { x: 23, y: 0 });
    assert.deepEqual(plain(safeLinks[1].range.start), { x: 27, y: 0 });
    assert.deepEqual(plain(safeLinks[1].range.end), { x: 51, y: 0 });
    assert.deepEqual(queryProvider(urlProvider, 1), []);

    // Non-primary buttons must not open links.
    safeLinks[0].activate({ button: 1 });
    safeLinks[0].activate({ button: 2 });
    assert.deepEqual(env.openCalls, [], 'middle/right clicks must not open a tab');

    // Active terminal selection suppresses link open.
    term.selected = true;
    safeLinks[0].activate({ button: 0 });
    assert.deepEqual(env.openCalls, [], 'active selection must suppress link open');
    term.selected = false;

    // Dragging past 4px (even returning to the starting point so hasSelection() is false) suppresses link open.
    dispatchMouse(env.host, 'mousedown', { button: 0, clientX: 10, clientY: 10 });
    dispatchMouse(env.doc, 'mousemove', { clientX: 30, clientY: 10 });
    dispatchMouse(env.doc, 'mousemove', { clientX: 10, clientY: 10 });
    dispatchMouse(env.doc, 'mouseup', { button: 0, clientX: 10, clientY: 10 });
    safeLinks[0].activate({ button: 0 });
    assert.deepEqual(env.openCalls, [], 'drag-select movement must suppress link open');

    // Small <=4px jitter on a subsequent normal left-click opens the link and calls preventDefault.
    let prevented = 0;
    dispatchMouse(env.host, 'mousedown', { button: 0, clientX: 10, clientY: 10 });
    dispatchMouse(env.doc, 'mousemove', { clientX: 12, clientY: 11 });
    dispatchMouse(env.doc, 'mouseup', { button: 0, clientX: 12, clientY: 11 });
    safeLinks[0].activate({ button: 0, ctrlKey: false, metaKey: false, preventDefault() { prevented += 1; } });
    safeLinks[1].activate({ button: 0, metaKey: true });
    assert.equal(prevented, 1);
    assert.deepEqual(env.openCalls, [
      { url: 'http://example.com/a', target: '_blank', features: 'noopener,noreferrer' },
      { url: 'https://example.org/b?x=1', target: '_blank', features: 'noopener,noreferrer' },
    ]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: OSC 8 provider allows javascript:, data:, control-char, or other non-http(s) URIs,
// lets unsafe OSC 8 cells fall through as plain-text URLs, underlines unsafe OSC 8 cells on hover,
// or drops noopener,noreferrer on open.
test('safe OSC 8 provider filters schemes, preserves wrapped ranges, masks unsafe cells, suppresses unsafe hover, and enforces noopener,noreferrer', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const [osc8Provider, urlProvider] = term.linkDetector.providers;
    const maskedText = 'https://safe.example';
    setTermLines(term, [
      { text: 'opendocs', ids: [0, 0, 0, 0, 1, 1, 1, 1] },
      { text: 'docs', ids: [1, 1, 1, 1] },
      { text: 'click', ids: [2, 2, 2, 2, 2] },
      { text: maskedText, ids: Array(maskedText.length).fill(3) },
      { text: 'bad45678', ids: [4, 5, 6, 7, 8, 9, 0, 0] },
    ], {
      1: 'HTTPS://Example.COM/docs',
      2: 'http://127.0.0.1:8080/status',
      3: 'javascript:alert(1)',
      4: 'data:text/html,<script>alert(1)</script>',
      5: 'java\tscript:alert(1)',
      6: 'vbscript:msgbox(1)',
      7: 'file:///etc/passwd',
      8: 'mailto:user@example.com',
      9: '/relative/path',
    });

    const row0 = queryProvider(osc8Provider, 0);
    assert.equal(row0.length, 1);
    assert.equal(row0[0].text, 'https://example.com/docs');
    assert.deepEqual(plain(row0[0].range.start), { x: 4, y: 0 });
    assert.deepEqual(plain(row0[0].range.end), { x: 3, y: 1 });

    const row2 = queryProvider(osc8Provider, 2);
    assert.equal(row2.length, 1);
    assert.equal(row2[0].text, 'http://127.0.0.1:8080/status');

    assert.deepEqual(queryProvider(osc8Provider, 3), [], 'javascript: OSC 8 link must be ignored');
    assert.deepEqual(queryProvider(urlProvider, 3), [], 'unsafe OSC 8 cell must not fall through to plain-text URL provider');
    assert.deepEqual(queryProvider(osc8Provider, 4), [], 'all non-http(s), control-char, and relative OSC 8 URIs must be ignored');

    // Hovering a safe OSC 8 link sets hoveredHyperlinkId; hovering an unsafe one clears it to 0 so no underline draws.
    term.renderer.setHoveredHyperlinkId(3);
    assert.equal(term.renderer.hoveredHyperlinkId, 0, 'javascript: OSC 8 link must not underline on hover');
    term.renderer.setHoveredHyperlinkId(4);
    assert.equal(term.renderer.hoveredHyperlinkId, 0, 'data: OSC 8 link must not underline on hover');
    term.renderer.setHoveredHyperlinkId(1);
    assert.equal(term.renderer.hoveredHyperlinkId, 1, 'https: OSC 8 link underlines on hover');
    term.renderer.setHoveredHyperlinkId(3);
    assert.equal(term.renderer.hoveredHyperlinkId, 0, 'moving from a safe link to an unsafe link clears the underline');

    // Normal left-click opens safe OSC 8 links; active selection and non-primary buttons do not.
    term.selected = true;
    row0[0].activate({ button: 0 });
    assert.deepEqual(env.openCalls, [], 'active selection must suppress OSC 8 link open');
    term.selected = false;
    row0[0].activate({ button: 2 });
    assert.deepEqual(env.openCalls, [], 'right-click must not open OSC 8 link');
    row0[0].activate({ button: 0, ctrlKey: false, metaKey: false });
    row2[0].activate({ button: 0, ctrlKey: true });
    assert.deepEqual(env.openCalls, [
      { url: 'https://example.com/docs', target: '_blank', features: 'noopener,noreferrer' },
      { url: 'http://127.0.0.1:8080/status', target: '_blank', features: 'noopener,noreferrer' },
    ]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: unclamped dimensions on mount(), resize(), or fit() trigger giant WASM allocations or 0-size crashes.
test('mount, resize, and fit clamp dimensions and ignore non-finite resize values', async () => {
  const env = makeEnv({ proposedDims: { cols: 900, rows: 0 } });
  try {
    const adapter = env.makeAdapter();
    const initial = await adapter.mount(env.host, { cols: 0, rows: 999 });
    assert.deepEqual(plain(initial), { cols: 2, rows: 200 });
    assert.equal(env.terms[0].opts.cols, 2);
    assert.equal(env.terms[0].opts.rows, 200);

    assert.deepEqual(plain(adapter.resize(80.9, 24.7)), { cols: 80, rows: 24 });
    assert.deepEqual(plain(adapter.resize(1000, -3)), { cols: 500, rows: 1 });
    assert.deepEqual(plain(adapter.resize(Number.NaN, 30)), { cols: 500, rows: 1 });
    assert.deepEqual(plain(adapter.fit()), { cols: 500, rows: 1 });
    assert.deepEqual(env.terms[0].resizes, [
      { cols: 80, rows: 24 },
      { cols: 500, rows: 1 },
      { cols: 500, rows: 1 },
    ]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3750, D4): growing Ghostty WASM memory past 64 MiB (or maxMemoryBytes) during write() or resize()
// called tripFailure(), wiped queued output, and permanently killed the live terminal session view.
test('validates WASM memory on mount while allowing non-fatal runtime memory growth past 64 MiB', async () => {
  const env = makeEnv({ memBytes: 2048 });
  try {
    const tooBig = env.makeAdapter();
    await assert.rejects(() => tooBig.mount(env.host, { maxMemoryBytes: 1024 }), /memory exceeded limit/i);

    const badCap = env.makeAdapter();
    await assert.rejects(() => badCap.mount(env.host, { maxMemoryBytes: 0 }), { name: 'TypeError', message: /positive finite/i });

    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (b) => bp.push(b) });
    await adapter.mount(env.host, { maxMemoryBytes: 4096 });
    const term = env.terms[0];

    // Simulate Ghostty WASM growing past both maxMemoryBytes and the default 64 MiB threshold.
    env.ghostty.memory = { buffer: new ArrayBuffer(65 * 1024 * 1024) };
    let doneCount = 0;
    const ok = adapter.write(new Uint8Array(32 * 1024), () => { doneCount += 1; });
    assert.equal(ok, true, 'runtime memory growth must not trip failure or stall writes');
    assert.deepEqual(bp, [], 'normal write after memory growth must not trigger backpressure');
    assert.equal(term.writes.length, 1);
    term.writeCallbacks.shift()();
    term.writeCallbacks.shift()();
    assert.equal(term.writes.length, 2);
    assert.equal(doneCount, 1);

    // resize() after memory growth must also succeed without killing subsequent writes.
    assert.deepEqual(plain(adapter.resize(100, 30)), { cols: 100, rows: 30 });
    let afterResizeDone = 0;
    assert.equal(adapter.write(new Uint8Array(64), () => { afterResizeDone += 1; }), true);
    term.writeCallbacks.shift()();
    assert.equal(afterResizeDone, 1);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: oversized single write() calls exceed 16 KiB, lose byte order, fire onDone early, or alias caller buffers.
test('write chunks payloads at 16 KiB, copies input bytes, fires onDone once, and ignores duplicate chunk acks', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const src = new Uint8Array(40 * 1024);
    for (let i = 0; i < src.length; i += 1) src[i] = i & 0xff;
    const expected = src.slice();
    let doneCount = 0;

    adapter.write(src, () => { doneCount += 1; });
    src.fill(0xaa); // Mutate caller buffer immediately after enqueueing.
    assert.deepEqual(term.writes.map((c) => c.byteLength), [16384]);
    assert.equal(doneCount, 0);

    const cb0 = term.writeCallbacks.shift();
    cb0();
    cb0(); // Duplicate ack must not double-decrement credit or advance twice.
    assert.deepEqual(term.writes.map((c) => c.byteLength), [16384, 16384]);
    assert.equal(doneCount, 0);

    term.writeCallbacks.shift()();
    assert.deepEqual(term.writes.map((c) => c.byteLength), [16384, 16384, 8192]);
    assert.equal(doneCount, 0);

    term.writeCallbacks.shift()();
    assert.equal(doneCount, 1);
    const got = new Uint8Array(expected.length);
    let off = 0;
    for (const c of term.writes) { got.set(c, off); off += c.byteLength; }
    assert.deepEqual(got, expected);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: missing 256 KiB / 64 KiB hysteresis floods WebSocket backpressure or releases too early above 64 KiB.
test('write enforces 256 KiB high / 64 KiB low credit backpressure hysteresis', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];
    let doneCount = 0;

    assert.equal(adapter.write(new Uint8Array(256 * 1024), () => { doneCount += 1; }), false);
    assert.deepEqual(bp, [true]);

    // Drain 11 chunks (176 KiB): 80 KiB remains (> 64 KiB), so backpressure stays asserted.
    for (let i = 0; i < 11; i += 1) term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true]);
    assert.equal(doneCount, 0);

    // 12th chunk drops remaining bytes to exactly 64 KiB, releasing backpressure once.
    term.writeCallbacks.shift()();
    assert.deepEqual(bp, [true, false]);

    while (term.writeCallbacks.length > 0) term.writeCallbacks.shift()();
    assert.equal(doneCount, 1);
    assert.deepEqual(bp, [true, false]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: synchronous write() callbacks cause recursive overflow or leave inWrite stuck true during onDone.
test('write drains synchronous callbacks cleanly and normalizes empty, string, and ArrayBuffer inputs', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    term.syncWrite = true;
    let emptyDone = 0;
    let bigDone = 0;
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));

    assert.equal(adapter.write('', () => { emptyDone += 1; }), true);
    assert.equal(emptyDone, 1);
    assert.equal(term.writes.length, 0);

    assert.equal(adapter.write('hi'), true);
    assert.equal(adapter.write(new Uint8Array([65, 66]).buffer), true);
    assert.equal(adapter.write(new Uint8Array(40 * 1024), () => { bigDone += 1; term.emitData('x'); }), true);
    assert.equal(bigDone, 1);
    assert.deepEqual(inputs, ['x'], 'inWrite must be cleared before onDone runs');
    assert.deepEqual(term.writes.map((c) => c.byteLength), [2, 2, 16384, 16384, 8192]);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3750, D5): hiding the Terminal tab paused write draining and left rAF-backed callbacks
// in flight, piling up incoming PTY bytes behind a false 256 KiB backpressure stall when switching tabs.
test('hidden visibility pauses rAF without stalling writes or tripping false backpressure; manual pause stays paused', async () => {
  const env = makeEnv();
  try {
    const bp = [];
    const adapter = env.makeAdapter({ onBackpressure: (v) => bp.push(v) });
    await adapter.mount(env.host);
    const term = env.terms[0];
    const startFrame = term.animationFrameId;
    term.scrollAnimationFrame = 999;

    // Start an async chunk while visible, then hide before its rAF callback runs.
    let inFlightDone = 0;
    assert.equal(adapter.write(new Uint8Array(16 * 1024), () => { inFlightDone += 1; }), true);
    assert.equal(term.writeCallbacks.length, 1);
    const staleCb = term.writeCallbacks.shift();

    env.setVisibility('hidden');
    assert.deepEqual(env.canceledFrames, [startFrame, 999]);
    assert.equal(term.animationFrameId, undefined);
    assert.equal(term.scrollAnimationFrame, undefined);
    assert.equal(inFlightDone, 1, 'in-flight chunk settles when tab hides so draining never blocks on paused rAF');

    // Stream 320 KiB (above 256 KiB high-water) across 20 chunks while hidden; no stall and no false backpressure.
    let hiddenDone = 0;
    for (let i = 0; i < 20; i += 1) {
      assert.equal(adapter.write(new Uint8Array(16 * 1024), () => { hiddenDone += 1; }), true);
    }
    assert.equal(term.writes.length, 21, 'all hidden-tab chunks drain immediately');
    assert.equal(term.writeCallbacks.length, 0, 'hidden-tab writes must not register rAF callbacks');
    assert.equal(hiddenDone, 20);
    assert.deepEqual(bp, [], 'hidden-tab streaming must not trip a false 256 KiB backpressure pause');

    // Late rAF callback from before hiding is ignored (no double-ack or error).
    staleCb();
    assert.equal(inFlightDone, 1);

    // Manual pause still pauses both rAF and write draining even after visibility returns.
    adapter.pause();
    adapter.write(new Uint8Array(32 * 1024));
    assert.equal(term.writes.length, 21, 'manual pause queues writes');
    env.setVisibility('visible');
    assert.equal(term.writes.length, 21);
    assert.equal(term.renderStarts, 1);

    adapter.resume();
    assert.equal(term.renderStarts, 2);
    assert.equal(term.writes.length, 22);
    assert.equal(term.writes[21].byteLength, 16384);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches: terminal-generated DA/CPR/DSR replies fired via onData refresh the 15m pp_term user-activity timer.
test('routes terminal replies to onTermReply and keeps keyboard and paste input on onUserInput', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    const inputs = [];
    const replies = [];
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));

    // 1. Wrapped processTerminalResponses() reads wasmTerm.readResponse() and emits only onTermReply.
    term.queuedResponse = `${ESC}[12;34R`;
    adapter.write(`${ESC}[6n`);
    term.writeCallbacks.shift()();
    assert.deepEqual(replies, [`${ESC}[12;34R`]);
    assert.deepEqual(inputs, []);

    // 2. Synchronous onData fired during term.write() goes to onTermReply even for non-CSI text.
    term.writeReply = `${ESC}[?62;1;2;6;22c`;
    adapter.write(`${ESC}[c`);
    term.writeReply = null;
    term.writeCallbacks.shift()();
    assert.deepEqual(replies, [`${ESC}[12;34R`, `${ESC}[?62;1;2;6;22c`]);
    assert.deepEqual(inputs, []);

    // 3. Direct onData DA1/DA2/CPR/DSR replies go to onTermReply only.
    for (const seq of [`${ESC}[?1;2c`, `${ESC}[>0;0;0c`, `${ESC}[1;1R`, `${ESC}[0n`, `${ESC}[3n`, `${ESC}[1;1R${ESC}[?1;2c`]) {
      term.emitData(seq);
    }
    assert.equal(replies.length, 8);
    assert.deepEqual(inputs, []);

    // 4. Genuine keyboard input, bracketed paste, and unbracketed paste stay on onUserInput.
    term.emitData('a');
    term.emitData('\r');
    term.emitData(`${ESC}[A`);
    term.emitData(`${ESC}[200~${ESC}[1;1R${ESC}[201~`);
    term.paste(`${ESC}[1;1R`);
    assert.equal(adapter.paste(`${ESC}[1;1R`), true);
    term.bracketedPaste = true;
    assert.equal(adapter.paste('line1\nline2'), true);
    assert.deepEqual(inputs, [
      'a',
      '\r',
      `${ESC}[A`,
      `${ESC}[200~${ESC}[1;1R${ESC}[201~`,
      `${ESC}[1;1R`,
      `${ESC}[1;1R`,
      `${ESC}[200~line1\nline2${ESC}[201~`,
    ]);
    assert.equal(replies.length, 8);
    adapter.dispose();
    assert.equal(adapter.paste('after dispose'), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches: bare focus() scrolls mobile viewports or dispose() leaks listeners, rAFs, and stale callbacks.
test('focus uses DASH_FOCUS.focusQuiet and dispose tears down listeners, frames, and queued writes idempotently', async () => {
  const env = makeEnv({ visibility: 'hidden' });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    assert.equal(term.animationFrameId, undefined, 'mounting while hidden pauses immediately');

    adapter.focus();
    adapter.focusQuiet();
    assert.equal(term.bareFocusCalls, 0);
    assert.equal(env.focusCalls.length, 2);
    assert.equal(env.focusCalls[0].kind, 'quiet');
    assert.equal(env.focusCalls[0].el, term.textarea);
    assert.equal(env.focusCalls[1].kind, 'quiet');
    assert.equal(env.focusCalls[1].el, term.textarea);

    let staleDone = 0;
    adapter.pause();
    adapter.write(new Uint8Array(16 * 1024), () => { staleDone += 1; });
    adapter.dispose();
    adapter.dispose(); // idempotent

    env.setVisibility('visible');
    env.host.dispatchEvent(new env.window.MouseEvent('mousedown', { bubbles: true, button: 0, clientX: 0, clientY: 0 }));
    env.doc.dispatchEvent(new env.window.MouseEvent('mousemove', { bubbles: true, clientX: 20, clientY: 0 }));
    env.doc.dispatchEvent(new env.window.MouseEvent('mouseup', { bubbles: true, button: 0, clientX: 20, clientY: 0 }));
    assert.equal(term.disposed, true);
    assert.equal(term.dataSubDisposed, true);
    assert.equal(env.fits[0].disposed, true);
    assert.equal(staleDone, 0);
    assert.equal(adapter.write(new Uint8Array(8)), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3732, D3): OSC 52 copy sequences fail to write clipboard text (including tmux empty selection,
// ST terminators, UTF-8 text, and sequences split across 16 KiB chunks or writes), leak browser clipboard via '?' read queries,
// accept oversized/non-clipboard/invalid payloads, or crash when navigator.clipboard is missing or denies writes.
test('OSC 52 copies bounded valid UTF-8 clipboard writes and ignores read queries and invalid sequences', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host);
    const term = env.terms[0];
    term.syncWrite = true;
    const inputs = [];
    const replies = [];
    adapter.onUserInput((d) => inputs.push(d));
    adapter.onTermReply((d) => replies.push(d));
    const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');

    // Valid BEL, ST with empty selection (tmux set-buffer -w), pc selection, and UTF-8 containing 0x9c/0x9d bytes.
    const utf8Text = 'café “quote”';
    adapter.write(`${ESC}]52;c;${b64('hello')}\x07`);
    adapter.write(`${ESC}]52;;${b64('from-tmux')}${ESC}\\`);
    adapter.write(`${ESC}]52;pc;${b64('both')}\x07`);
    adapter.write(`prefix “x” ${ESC}]52;c;${b64(utf8Text)}\x07 suffix`);

    // Split across separate write() calls (including ESC/] and ESC/\ boundaries) and across 16 KiB chunks.
    const big = 'A'.repeat(env.CT.MAX_OSC52_BYTES);
    adapter.write(ESC);
    adapter.write(`]52;c;${b64('split-start')}${ESC}`);
    adapter.write('\\');
    adapter.write(`${ESC}]52;c;${b64(big)}\x07`);

    // Ignored: '?' read queries, empty payload, non-c selections, invalid base64/UTF-8, oversized, and CAN-aborted.
    const overBig = 'B'.repeat(env.CT.MAX_OSC52_BYTES + 1);
    const badUtf8 = Buffer.from([0xff, 0xfe]).toString('base64');
    adapter.write(`${ESC}]52;c;?\x07`);
    adapter.write(`${ESC}]52;;?${ESC}\\`);
    adapter.write(`${ESC}]52;c;\x07`);
    adapter.write(`${ESC}]52;p;${b64('primary')}\x07`);
    adapter.write(`${ESC}]52;s;${b64('select')}\x07`);
    adapter.write(`${ESC}]52;0;${b64('cut0')}\x07`);
    adapter.write(`${ESC}]52;c;not!base64\x07`);
    adapter.write(`${ESC}]52;c;abc\x07`);
    adapter.write(`${ESC}]52;c;${badUtf8}\x07`);
    adapter.write(`${ESC}]52;c;${b64(overBig)}\x07`);
    adapter.write(`${ESC}]52;c;${b64('aborted')}\x18${ESC}]52;c;${b64('after-abort')}\x07`);

    assert.deepEqual(env.clipboardWrites, ['hello', 'from-tmux', 'both', utf8Text, 'split-start', big, 'after-abort']);
    assert.equal(env.getClipboardReads(), 0, 'OSC 52 query must never read navigator.clipboard');
    assert.deepEqual(inputs, [], 'OSC 52 must never emit user input');
    assert.deepEqual(replies, [], 'OSC 52 query must never reply to the PTY');

    // Missing or rejecting clipboard must not throw or stall terminal writes.
    env.setClipboard(undefined);
    assert.equal(adapter.write(`${ESC}]52;c;${b64('no-clip')}\x07`), true);
    env.setClipboard({ writeText: () => Promise.reject(new Error('denied')) });
    assert.equal(adapter.write(`${ESC}]52;c;${b64('denied')}\x07`), true);
    await new Promise((r) => setImmediate(r));
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3744 slice 1): adapter dropped terminalOptions.theme/fontSize on mount, mutated
// options.theme directly (which ghostty-web ignores with console.warn), or skipped renderer.setTheme/render.
test('mount forwards theme/fontSize while enforcing scrollback; setTheme redraws renderer and setFontSize updates changed valid sizes', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const dark = { background: '#0b0e14', foreground: '#e6ebf4' };
    const light = { background: '#fbfcfe', foreground: '#171c26' };
    await adapter.mount(env.host, { terminalOptions: { theme: dark, fontSize: 12, scrollback: 99999 } });
    const term = env.terms[0];
    assert.deepEqual(plain(term.opts.theme), dark);
    assert.equal(term.opts.fontSize, 12);
    assert.equal(term.opts.scrollback, 10000);

    const themeUpdates = [];
    const renderCalls = [];
    let optThemeWrites = 0;
    term.options = {
      fontSize: 12,
      get theme() { return dark; },
      set theme(_v) { optThemeWrites += 1; },
    };
    term.viewportY = 3;
    term.scrollbarOpacity = 0.5;
    term.renderer.setTheme = (t) => themeUpdates.push(plain(t));
    term.renderer.render = (wt, force, vy, t, op) => renderCalls.push({ wt, force, vy, t, op });

    assert.equal(adapter.setTheme(light), true);
    assert.equal(optThemeWrites, 0, 'must not write term.options.theme (ghostty-web warns instead of repainting)');
    assert.deepEqual(themeUpdates, [light]);
    assert.deepEqual(renderCalls, [{ wt: term.wasmTerm, force: true, vy: 3, t: term, op: 0.5 }]);
    assert.equal(adapter.setTheme(null), false);

    assert.equal(adapter.setFontSize(12), false, 'unchanged fontSize must be a no-op');
    assert.equal(adapter.setFontSize(0), false, 'non-positive fontSize must be rejected');
    assert.equal(adapter.setFontSize(NaN), false, 'non-finite fontSize must be rejected');
    assert.equal(adapter.setFontSize(15), true);
    assert.equal(term.options.fontSize, 15);
    adapter.dispose();
    assert.equal(adapter.setTheme(dark), false);
    assert.equal(adapter.setFontSize(12), false);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3744 E1): removing installThemeRemap or breaking remapCell leaves Ghostty's
// baked default cell fg/bg un-remapped on theme switch, making terminal text unreadable on light mode.
test('theme remap rewrites default cell fg/bg on dark-to-light switch and leaves explicit colors untouched', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const dark = { background: '#0b0e14', foreground: '#e6ebf4' };
    const light = { background: '#fbfcfe', foreground: '#171c26' };
    await adapter.mount(env.host, { terminalOptions: { theme: dark } });
    const term = env.terms[0];
    const defaultCell = { fg_r: 230, fg_g: 235, fg_b: 244, bg_r: 11, bg_g: 14, bg_b: 20 };
    const explicitCell = { fg_r: 255, fg_g: 85, fg_b: 85, bg_r: 17, bg_g: 34, bg_b: 51 };
    const cells = [defaultCell, explicitCell];
    term.renderer.render = () => {
      term.renderer.renderedBg.length = 0;
      term.renderer.renderedText.length = 0;
      for (let col = 0; col < cells.length; col++) term.renderer.renderCellBackground(cells[col], col, 0);
      for (let col = 0; col < cells.length; col++) term.renderer.renderCellText(cells[col], col, 0);
    };

    assert.equal(adapter.setTheme(light), true);
    const expectedLight = [
      { cell: { fg_r: 23, fg_g: 28, fg_b: 38, bg_r: 251, bg_g: 252, bg_b: 254 }, col: 0, row: 0 },
      { cell: explicitCell, col: 1, row: 0 },
    ];
    assert.deepEqual(term.renderer.renderedBg, expectedLight);
    assert.deepEqual(term.renderer.renderedText, expectedLight);
    assert.deepEqual(defaultCell, { fg_r: 230, fg_g: 235, fg_b: 244, bg_r: 11, bg_g: 14, bg_b: 20 }, 'source cell must not be mutated');

    // Short hex and rgb() formats must remap identically to 6-digit hex.
    assert.equal(adapter.setTheme({ background: '#fff', foreground: 'rgb(1, 2, 3)' }), true);
    assert.deepEqual(term.renderer.renderedText[0].cell, { fg_r: 1, fg_g: 2, fg_b: 3, bg_r: 255, bg_g: 255, bg_b: 255 });

    // Switching back to the mount theme restores the original baked colors.
    assert.equal(adapter.setTheme(dark), true);
    assert.deepEqual(term.renderer.renderedBg[0].cell, defaultCell);
    assert.deepEqual(term.renderer.renderedText[0].cell, defaultCell);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3744 E1): when mount theme omits background or sets foreground #000000,
// ghostty-vt.wasm bakes 204,204,204 / 0,0,0 into cells; failing to fall back leaves them un-remapped.
test('theme remap uses WASM default fg/bg when mount theme omits background or sets #000000 foreground', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { terminalOptions: { theme: { foreground: '#000000' } } });
    const term = env.terms[0];
    const wasmDefaultCell = { fg_r: 204, fg_g: 204, fg_b: 204, bg_r: 0, bg_g: 0, bg_b: 0 };
    term.renderer.render = () => {
      term.renderer.renderedBg.length = 0;
      term.renderer.renderedText.length = 0;
      term.renderer.renderCellBackground(wasmDefaultCell, 0, 2);
      term.renderer.renderCellText(wasmDefaultCell, 0, 2);
    };

    assert.equal(adapter.setTheme({ background: '#fbfcfe', foreground: '#171c26' }), true);
    const expected = [{ cell: { fg_r: 23, fg_g: 28, fg_b: 38, bg_r: 251, bg_g: 252, bg_b: 254 }, col: 0, row: 2 }];
    assert.deepEqual(term.renderer.renderedBg, expected);
    assert.deepEqual(term.renderer.renderedText, expected);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3748): mount dropped terminalOptions.fontFamily, fitAdapter forwarded over-proposed cols
// past .gcanvas inner content width (clipping rightmost 1-2 columns on mobile/high-DPR), and setFontSize/
// remeasureFont did not refresh renderer font metrics before refitting.
test('mount forwards fontFamily, fitAdapter clamps cols to inner content width, and setFontSize/remeasureFont refresh metrics', async () => {
  const env = makeEnv();
  try {
    const adapter = env.makeAdapter();
    const stack = 'ui-monospace, SFMono-Regular, Menlo, Consolas, monospace';
    await adapter.mount(env.host, { terminalOptions: { fontSize: 12, fontFamily: stack } });
    const term = env.terms[0];
    assert.equal(term.opts.fontFamily, stack);

    let clientW = 0;
    let padLeft = '12px';
    let padRight = '12px';
    Object.defineProperty(env.host, 'clientWidth', { configurable: true, get: () => clientW });
    env.window.getComputedStyle = () => ({
      getPropertyValue(name) {
        if (name === 'padding-left') return padLeft;
        if (name === 'padding-right') return padRight;
        return '';
      },
    });
    const events = [];
    term.options = { fontSize: 12 };
    term.viewportY = 1;
    term.scrollbarOpacity = 0.25;
    term.renderer.fontSize = 12;
    term.renderer.getMetrics = () => ({ width: 8, height: 16 });
    term.renderer.setFontSize = (s) => { term.renderer.fontSize = s; events.push(`setFontSize:${s}`); };
    term.renderer.remeasureFont = () => { events.push('remeasureFont'); };
    term.renderer.resize = (c, r) => { events.push(`resize:${c}x${r}`); };
    term.renderer.render = (_wt, force, vy, _t, op) => { events.push(`render:${force}:${vy}:${op}`); };

    // Hidden / unlaid-out container (clientWidth === 0) leaves proposed cols unchanged.
    env.fits[0].proposeDimensions = () => ({ cols: 48, rows: 24 });
    assert.deepEqual(plain(adapter.fit()), { cols: 48, rows: 24 });

    // Mobile container (390px wide, 12px padding each side -> inner 366px, safe 365px, cellWidth 8 -> max 45 cols).
    clientW = 390;
    assert.deepEqual(plain(adapter.fit()), { cols: 45, rows: 24 });
    assert.ok(45 * 8 <= 366 - 1, 'clamped canvas CSS width must stay strictly inside inner content width');

    // Fractional padding (12.5px each -> inner 365px, safe 364px, cellWidth 8 -> max 45 cols).
    padLeft = '12.5px';
    padRight = '12.5px';
    assert.deepEqual(plain(adapter.fit()), { cols: 45, rows: 24 });

    // Normal fit already inside safe margin (40 * 8 = 320 <= 364) is not shrunk further.
    env.fits[0].proposeDimensions = () => ({ cols: 40, rows: 24 });
    assert.deepEqual(plain(adapter.fit()), { cols: 40, rows: 24 });

    // Tiny laid-out container where inner width <= 0 clamps to MIN_COLS (2).
    clientW = 10;
    env.fits[0].proposeDimensions = () => ({ cols: 20, rows: 24 });
    assert.deepEqual(plain(adapter.fit()), { cols: 2, rows: 24 });

    // setFontSize calls renderer.setFontSize + remeasureFont even without Ghostty's options Proxy.
    events.length = 0;
    assert.equal(adapter.setFontSize(15), true);
    assert.deepEqual(events, ['setFontSize:15', 'remeasureFont']);

    // remeasureFont uses handleFontChange when present, or falls back to renderer.resize + render.
    events.length = 0;
    assert.equal(adapter.remeasureFont(), true);
    assert.deepEqual(events, ['remeasureFont', 'resize:2x24', 'render:true:1:0.25']);

    events.length = 0;
    term.handleFontChange = () => { events.push('handleFontChange'); };
    assert.equal(adapter.remeasureFont(), true);
    assert.deepEqual(events, ['remeasureFont', 'handleFontChange']);

    delete term.renderer.remeasureFont;
    assert.equal(adapter.remeasureFont(), false);
    adapter.dispose();
    assert.equal(adapter.remeasureFont(), false);
  } finally {
    env.cleanup();
  }
});

test('ghostty-web alternate-screen wheel emits SGR 1006 reports when mouse tracking is active', async () => {
  // Bug it catches (#3750 D6): Terminal.handleWheel ignored active mouse tracking in alternate screen and
  // always emitted up to 5 synthetic Up/Down arrow keys instead of real mouse wheel events.
  await withWheelTerm({}, ({ term, wasmTerm, emitted, wheel }) => {
    wasmTerm.write('\x1b[?1049h\x1b[?1006h');
    for (const mode of [1000, 1002, 1003]) {
      emitted.length = 0;
      wasmTerm.write(`\x1b[?${mode}h`);
      const res = wheel({ deltaY: -120, clientX: 125, clientY: 95 });
      assert.deepEqual(res, { prevented: true, stopped: true });
      assert.deepEqual(emitted, Array(5).fill('\x1b[<64;3;3M'));

      emitted.length = 0;
      wheel({ deltaY: 120, shiftKey: true, altKey: true, ctrlKey: true, clientX: 9999, clientY: -10 });
      assert.deepEqual(emitted, Array(5).fill('\x1b[<93;80;1M'));

      emitted.length = 0;
      wheel({ deltaY: 0 });
      assert.deepEqual(emitted, []);

      wasmTerm.write(`\x1b[?${mode}l`);
    }

    // Missing metrics/rect or non-finite coordinates fall back safely to cell (1, 1).
    // At 20px cell height, two 10px pixel deltas accumulate to one down report.
    wasmTerm.write('\x1b[?1000h');
    emitted.length = 0;
    term.canvas = null;
    wheel({ deltaY: 10, clientX: Number.NaN, clientY: undefined });
    assert.deepEqual(emitted, []);
    wheel({ deltaY: 10, clientX: Number.NaN, clientY: undefined });
    assert.deepEqual(emitted, ['\x1b[<65;1;1M']);

    // Custom wheel handler still takes precedence and suppresses emission.
    emitted.length = 0;
    term.attachCustomWheelEventHandler(() => true);
    wheel({ deltaY: 100 });
    assert.deepEqual(emitted, []);
  });
});

test('ghostty-web alternate-screen wheel supports URXVT 1015, legacy X11 clamp, and off-mode arrows', async () => {
  // Bug it catches (#3750 D6): non-SGR mouse modes (1015 and default X11) must encode wheel events properly,
  // and disabling mouse tracking must restore alternate-screen Up/Down arrow scrolling.
  await withWheelTerm({ cols: 250, rows: 250 }, ({ wasmTerm, emitted, wheel }) => {
    // URXVT 1015 (100px / 20px cell height = 5 reports each)
    wasmTerm.write('\x1b[?1049h\x1b[?1000h\x1b[?1015h');
    wheel({ deltaY: -100, clientX: 125, clientY: 95 });
    wheel({ deltaY: 100, clientX: 125, clientY: 95 });
    assert.deepEqual(emitted, [...Array(5).fill('\x1b[96;3;3M'), ...Array(5).fill('\x1b[97;3;3M')]);

    // Legacy X11 over UTF-8 userInput transport: clamps coordinates above 95 to 95 so every byte stays <= 0x7f
    // (code points >= 128 encode to 2 UTF-8 bytes and corrupt the report with a stray byte).
    emitted.length = 0;
    wasmTerm.write('\x1b[?1015l');
    wheel({ deltaY: -20, clientX: 125, clientY: 95 });
    wheel({ deltaY: -20, clientX: 100 + 99 * 10, clientY: 50 });
    wheel({ deltaY: -100, clientX: 100 + 240 * 10, clientY: 50 + 240 * 20 });
    const wantX11 = [
      [0x1b, 0x5b, 0x4d, 96, 35, 35],
      [0x1b, 0x5b, 0x4d, 96, 127, 33],
      ...Array(5).fill([0x1b, 0x5b, 0x4d, 96, 127, 127]),
    ];
    assert.deepEqual(emitted.map((s) => [...Buffer.from(s, 'utf8')]), wantX11);

    // Mouse tracking disabled: falls back to existing synthetic arrow-key scrolling.
    emitted.length = 0;
    wasmTerm.write('\x1b[?1000l');
    wheel({ deltaY: -100 });
    assert.deepEqual(emitted, ['\x1b[A', '\x1b[A', '\x1b[A']);
    emitted.length = 0;
    wheel({ deltaY: 200 });
    assert.deepEqual(emitted, ['\x1b[B', '\x1b[B', '\x1b[B', '\x1b[B', '\x1b[B']);
  });
});

test('ghostty-web alternate-screen wheel scales deltaY/deltaMode and accumulates fractional deltas', async () => {
  // Bug it catches (E1 on #3750 D6): emitting one wheel report per non-zero wheel event flooded alternate-screen
  // apps on small trackpad pixel deltas and ignored deltaMode/cell-height scaling and remainder reset rules.
  await withWheelTerm({}, ({ wasmTerm, emitted, wheel }) => {
    wasmTerm.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');

    // Small pixel deltas (cell height 20px): 6 + 6 + 10 = 22px -> 1 down report, 2px (0.1) kept.
    wheel({ deltaY: 6 });
    wheel({ deltaY: 6 });
    assert.deepEqual(emitted, []);
    wheel({ deltaY: 10 });
    assert.deepEqual(emitted, ['\x1b[<65;3;3M']);

    // Non-finite deltaY emits nothing and leaves the 0.1 remainder intact (+ 18px = 1.0 -> 1 down report).
    emitted.length = 0;
    wheel({ deltaY: Number.NaN });
    wheel({ deltaY: Number.POSITIVE_INFINITY });
    assert.deepEqual(emitted, []);
    wheel({ deltaY: 18 });
    assert.deepEqual(emitted, ['\x1b[<65;3;3M']);

    // Direction change resets positive remainder instead of cancelling against it.
    emitted.length = 0;
    wheel({ deltaY: 15 });
    wheel({ deltaY: -10 });
    assert.deepEqual(emitted, []);
    wheel({ deltaY: -10 });
    assert.deepEqual(emitted, ['\x1b[<64;3;3M']);

    // deltaMode 1 (line) and deltaMode 2 (page, capped at 5 reports with excess discarded).
    emitted.length = 0;
    wheel({ deltaMode: 1, deltaY: -2 });
    assert.deepEqual(emitted, Array(2).fill('\x1b[<64;3;3M'));
    emitted.length = 0;
    wheel({ deltaMode: 2, deltaY: 1 });
    assert.deepEqual(emitted, Array(5).fill('\x1b[<65;3;3M'));
    emitted.length = 0;
    wheel({ deltaY: 5 });
    assert.deepEqual(emitted, []);

    // Disabling mouse tracking clears the leftover 0.25 remainder so re-enabling starts from 0.
    wasmTerm.write('\x1b[?1000l');
    wheel({ deltaY: 0 });
    wasmTerm.write('\x1b[?1000h');
    emitted.length = 0;
    wheel({ deltaY: 15 });
    assert.deepEqual(emitted, []);

    // Unknown deltaMode falls back to dividing by 33 (matches normal-screen fallback).
    emitted.length = 0;
    wheel({ deltaMode: 3, deltaY: 66 });
    assert.deepEqual(emitted, Array(2).fill('\x1b[<65;3;3M'));
  });
});
