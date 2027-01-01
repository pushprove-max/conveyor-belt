// SPDX-License-Identifier: Apache-2.0
// Unit and jsdom tests for touch word selection, drag handles, and Copy button (terminal-touchselect.js, #3947).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { JSDOM } from 'jsdom';

const TERM_OSC52_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-osc52.js', import.meta.url), 'utf8');
const TERM_SEARCH_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-search.js', import.meta.url), 'utf8');
const STATUS_SRC = readFileSync(new URL('../../dashboard/parts/ct-term-status.js', import.meta.url), 'utf8');
const CT_TERM_SRC = ['ct-term-links.js', 'ct-term-prefs.js', 'ct-term-webgl.js', 'ct-term-queue.js', 'ct-term.js'].map((file) =>
  readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8')).join('\n');
const TERMINAL_UI_SRC = readFileSync(new URL('../../dashboard/terminal-ui.js', import.meta.url), 'utf8');
const TERMINAL_HISTORY_SRC = readFileSync(new URL('../../dashboard/terminal-history.js', import.meta.url), 'utf8');
const TERMINAL_TOUCHBAR_SRC = readFileSync(new URL('../../dashboard/terminal-touchbar.js', import.meta.url), 'utf8');
const TERMINAL_UPLOAD_SRC = readFileSync(new URL('../../dashboard/terminal-upload.js', import.meta.url), 'utf8');
const TERMINAL_PASTE_SRC = readFileSync(new URL('../../dashboard/terminal-paste.js', import.meta.url), 'utf8');
const TERMINAL_PASTEBOX_SRC = readFileSync(new URL('../../dashboard/terminal-pastebox.js', import.meta.url), 'utf8');
const TERMINAL_TOUCHSELECT_SRC = readFileSync(new URL('../../dashboard/terminal-touchselect.js', import.meta.url), 'utf8');
const TERMINAL_FIND_SRC = readFileSync(new URL('../../dashboard/terminal-find.js', import.meta.url), 'utf8');
const TERMINAL_STATE_SRC = readFileSync(new URL('../../dashboard/terminal-state.js', import.meta.url), 'utf8');
const TERMINAL_WS_SRC = readFileSync(new URL('../../dashboard/terminal-ws.js', import.meta.url), 'utf8');
const ESC = '\u001b';
const CELL_W = 8;
const CELL_H = 16;
const RECT_LEFT = 10;
const RECT_TOP = 20;

const plain = (x) => (x && typeof x === 'object' ? JSON.parse(JSON.stringify(x)) : x);

function makeBuffer(rows, cols, viewportY = 0) {
  const lines = rows.map((r) => {
    const text = typeof r === 'string' ? r : r.text;
    const isWrapped = typeof r === 'string' ? false : Boolean(r.isWrapped);
    const wideCols = (typeof r === 'object' && r.wideCols) ? new Set(r.wideCols) : new Set();
    return {
      isWrapped,
      getCell(c) {
        if (c < 0 || c >= cols) return undefined;
        if (wideCols.has(c)) return { getChars: () => '', getWidth: () => 0 };
        const ch = c < text.length ? text[c] : '';
        return { getChars: () => ch, getWidth: () => (ch ? 1 : 1) };
      },
      translateToString(trimRight) {
        return trimRight ? text.replace(/\s+$/, '') : text.padEnd(cols, ' ');
      },
    };
  });
  return {
    viewportY,
    length: lines.length,
    getLine: (y) => lines[y],
    rows,
  };
}

function readBufferSelection(buffer, cols, col, row, length) {
  if (!length || length <= 0) return '';
  let idx = row * cols + col;
  const endIdx = idx + length - 1;
  const out = [];
  let lineBuf = '';
  while (idx <= endIdx) {
    const r = Math.floor(idx / cols);
    const c = idx % cols;
    const line = buffer.getLine(r);
    if (c === 0 && idx !== row * cols) {
      if (line && line.isWrapped) {
        // Wrapped continuation joins without newline.
      } else {
        out.push(lineBuf.replace(/\s+$/, ''));
        lineBuf = '';
      }
    }
    const cell = line && line.getCell(c);
    const ch = cell ? cell.getChars() : '';
    lineBuf += ch || ' ';
    idx += 1;
  }
  out.push(lineBuf.replace(/\s+$/, ''));
  return out.join('\n');
}

function cellXY(col, screenRow) {
  return { x: RECT_LEFT + col * CELL_W + 2, y: RECT_TOP + screenRow * CELL_H + 2 };
}

function dispatchTouch(win, target, type, x, y, id = 1) {
  const ev = new win.Event(type, { bubbles: true, cancelable: true });
  ev.touches = type === 'touchend' || type === 'touchcancel' ? [] : [{ identifier: id, clientX: x, clientY: y }];
  target.dispatchEvent(ev);
  return ev;
}

function makeEnv({ rows = ['git status --short  '], cols = 20, termRows = 10, viewportY = 0, clipboardWrite = null, hostW = 660, hostH = 424 } = {}) {
  const dom = new JSDOM('<!doctype html><html><body><div id="host"></div></body></html>');
  const { window } = dom;
  const doc = window.document;
  const clipboardWrites = [];
  const notices = [];
  const clipImpl = clipboardWrite || (async (text) => { clipboardWrites.push(text); });
  Object.defineProperty(window.navigator, 'clipboard', {
    configurable: true,
    get: () => ({ writeText: clipImpl }),
  });

  let nextTimerId = 1;
  const timers = new Map();
  window.setTimeout = (fn, ms) => {
    const id = nextTimerId++;
    timers.set(id, { fn, ms });
    return id;
  };
  window.clearTimeout = (id) => { timers.delete(id); };

  vm.runInNewContext(TERMINAL_UI_SRC, { window, document: doc, URL });
  vm.runInNewContext(TERM_OSC52_SRC, { window, document: doc, URL });
  vm.runInNewContext(TERM_SEARCH_SRC, { window, document: doc, URL });
  vm.runInNewContext(STATUS_SRC, { window });
  vm.runInNewContext(TERMINAL_PASTE_SRC, { window, document: doc, URL });
  vm.runInNewContext(TERMINAL_TOUCHSELECT_SRC, { window, document: doc, URL });
  vm.runInNewContext(CT_TERM_SRC, { window, document: doc, URL });

  const host = doc.getElementById('host');
  host.getBoundingClientRect = () => ({ left: 0, top: 0, width: hostW, height: hostH });
  const terms = [];

  class FakeTerminal {
    constructor(opts) {
      this.opts = opts;
      this.options = { ...opts };
      this.cols = opts.cols || cols;
      this.rows = opts.rows || termRows;
      this.buffer = { active: makeBuffer(rows, cols, viewportY) };
      this.modes = { mouseTrackingMode: 'none' };
      this.scrollListeners = new Set();
      this.renderListeners = new Set();
      this.selectionListeners = new Set();
      this.userInputListeners = new Set();
      this.dataListeners = new Set();
      this.scrollLinesCalls = [];
      this.clearSelectionCalls = 0;
      this.selections = [];
      this.selState = null;
      this.textareaFocusCalls = 0;
      this._core = {
        coreService: {
          onUserInput: (cb) => {
            this.userInputListeners.add(cb);
            return { dispose: () => this.userInputListeners.delete(cb) };
          },
        },
        _renderService: { dimensions: { css: { cell: { width: CELL_W, height: CELL_H } } } },
      };
      terms.push(this);
    }
    open(el) {
      this.element = doc.createElement('div');
      this.element.className = 'xterm';
      this.screen = doc.createElement('div');
      this.screen.className = 'xterm-screen';
      this.screen.getBoundingClientRect = () => ({ left: RECT_LEFT, top: RECT_TOP, width: cols * CELL_W, height: termRows * CELL_H });
      this.textarea = doc.createElement('textarea');
      this.textarea.focus = () => { this.textareaFocusCalls += 1; };
      this.element.append(this.screen, this.textarea);
      el.appendChild(this.element);
    }
    onData(cb) { this.dataListeners.add(cb); return { dispose: () => this.dataListeners.delete(cb) }; }
    onScroll(cb) { this.scrollListeners.add(cb); return { dispose: () => this.scrollListeners.delete(cb) }; }
    onRender(cb) { this.renderListeners.add(cb); return { dispose: () => this.renderListeners.delete(cb) }; }
    onSelectionChange(cb) { this.selectionListeners.add(cb); return { dispose: () => this.selectionListeners.delete(cb) }; }
    emitScroll() { for (const cb of this.scrollListeners) cb(); }
    emitRender() { for (const cb of this.renderListeners) cb(); }
    select(col, row, length) {
      this.selections.push({ col, row, length });
      const endIdx = row * cols + col + length;
      const endRow = endIdx > 0 && endIdx % cols === 0 ? Math.floor(endIdx / cols) - 1 : Math.floor(endIdx / cols);
      const endX = endIdx > 0 && endIdx % cols === 0 ? cols : endIdx % cols;
      this.selState = {
        col, row, length,
        pos: { start: { x: col, y: row }, end: { x: endX, y: endRow } },
        text: readBufferSelection(this.buffer.active, cols, col, row, length),
      };
      for (const cb of this.selectionListeners) cb();
    }
    hasSelection() { return Boolean(this.selState); }
    getSelection() { return this.selState ? this.selState.text : ''; }
    getSelectionPosition() { return this.selState ? this.selState.pos : undefined; }
    clearSelection() {
      this.clearSelectionCalls += 1;
      this.selState = null;
      for (const cb of this.selectionListeners) cb();
    }
    scrollLines(n) { this.scrollLinesCalls.push(n); }
    resize(nextCols, nextRows) {
      const rowsChanged = nextRows !== this.rows;
      this.cols = nextCols;
      this.rows = nextRows;
      // Match vendored xterm.js SelectionService: clear selection whenever rows change.
      if (rowsChanged && this.selState) {
        this.selState = null;
        for (const cb of this.selectionListeners) cb();
      }
    }
    dispose() { this.disposed = true; }
  }

  function makeAdapter(extraDeps = {}) {
    return window.CT_TERM.createTermAdapter({
      win: window,
      doc,
      Terminal: FakeTerminal,
      onNotice: (msg, sticky) => notices.push({ msg, sticky }),
      ...extraDeps,
    });
  }

  function fireTimers() {
    const entries = [...timers.values()];
    timers.clear();
    for (const e of entries) e.fn();
  }

  function overlay() {
    return {
      layer: host.querySelector('.touch-sel-layer'),
      startHandle: host.querySelector('.touch-sel-handle-start'),
      endHandle: host.querySelector('.touch-sel-handle-end'),
      pill: host.querySelector('.touch-sel-pill'),
      copyBtn: host.querySelector('.touch-sel-copy'),
      selectAllBtn: host.querySelector('.touch-sel-select-all'),
      cancelBtn: host.querySelector('.touch-sel-cancel'),
      latestBtn: host.querySelector('.touch-latest-btn'),
    };
  }

  const flush = () => new Promise((r) => setImmediate(r));
  return { window, doc, host, terms, timers, clipboardWrites, notices, makeAdapter, fireTimers, overlay, flush, cleanup: () => window.close() };
}

// Bug it catches (#3947): wordRangeAt, extendWordRange, swapHandleRange, or copyButtonPos miscomputed
// wrapped words, space taps, wide-char continuations, handle swaps, or Copy button bounds.
test('pure touch-select helpers handle words, wrapped rows, spaces, swaps, and Copy button placement', () => {
  const window = {};
  vm.runInNewContext(TERMINAL_TOUCHSELECT_SRC, { window });
  const ts = window.DASH_TERM_TOUCHSELECT;

  const buf = makeBuffer([
    'git status --short  ',
    { text: 'open /very/long/path', isWrapped: false },
    { text: '/to/file.js next    ', isWrapped: true },
    { text: 'ab  cd              ', isWrapped: false, wideCols: [1] },
  ], 20);

  // Word on single row.
  assert.deepEqual(plain(ts.wordRangeAt(buf, 20, { row: 0, col: 6 })), { start: { row: 0, col: 4 }, end: { row: 0, col: 9 } });
  // Tap on space selects that single cell.
  assert.deepEqual(plain(ts.wordRangeAt(buf, 20, { row: 0, col: 3 })), { start: { row: 0, col: 3 }, end: { row: 0, col: 3 } });
  // Wrapped path counts as one word.
  assert.deepEqual(plain(ts.wordRangeAt(buf, 20, { row: 1, col: 10 })), { start: { row: 1, col: 5 }, end: { row: 2, col: 10 } });
  // Wide-char continuation cell (width 0) is part of the word.
  assert.deepEqual(plain(ts.wordRangeAt(buf, 20, { row: 3, col: 1 })), { start: { row: 3, col: 0 }, end: { row: 3, col: 1 } });

  // Extending a word selection right, left, and inside the word.
  assert.deepEqual(plain(ts.extendWordRange({ row: 0, col: 4 }, { row: 0, col: 9 }, { row: 0, col: 14 }, 20)), { start: { row: 0, col: 4 }, end: { row: 0, col: 14 } });
  assert.deepEqual(plain(ts.extendWordRange({ row: 0, col: 4 }, { row: 0, col: 9 }, { row: 0, col: 1 }, 20)), { start: { row: 0, col: 1 }, end: { row: 0, col: 9 } });
  assert.deepEqual(plain(ts.extendWordRange({ row: 0, col: 4 }, { row: 0, col: 9 }, { row: 0, col: 6 }, 20)), { start: { row: 0, col: 4 }, end: { row: 0, col: 9 } });

  // Handle swap when start passes end.
  const swapped = ts.swapHandleRange({ row: 0, col: 9 }, { row: 0, col: 14 }, 'start', 20);
  assert.deepEqual({ start: plain(swapped.start), end: plain(swapped.end), dragging: swapped.dragging }, {
    start: { row: 0, col: 9 }, end: { row: 0, col: 14 }, dragging: 'end',
  });

  // Copy button goes 8px above first row when there is room, else 8px below last row, clamped horizontally.
  assert.deepEqual(plain(ts.copyButtonPos(300, 200, 54, 26, 60, 76, 100)), { left: 73, top: 26 });
  assert.deepEqual(plain(ts.copyButtonPos(300, 200, 54, 26, 10, 26, 5)), { left: 0, top: 34 });
  assert.deepEqual(plain(ts.copyButtonPos(300, 200, 54, 26, 10, 26, 295)), { left: 246, top: 34 });
});

// Bug it catches (#3947 D1, D2, D3, D4, D9): hold did not select word/wrapped path, handle drag did not
// extend/swap or leaked mouse-tracking data, or mouse selection showed handles/button.
test('hold selects word and wrapped path, handle drag extends/swaps silently under mouse tracking, and mouse selection shows no overlay', async () => {
  const env = makeEnv({
    rows: [
      'git status --short  ',
      { text: 'open /very/long/path', isWrapped: false },
      { text: '/to/file.js done    ', isWrapped: true },
    ],
    cols: 20,
    termRows: 10,
  });
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    term.modes.mouseTrackingMode = 'vt200';

    // D9: mouse selection shows no handles and no Copy button.
    term.select(0, 0, 3);
    assert.equal(env.overlay().layer, null);
    term.clearSelection();

    // D1: hold on `status` selects `status`, shows two handles and Copy button without focusing textarea.
    const pStatus = cellXY(6, 0);
    dispatchTouch(env.window, term.element, 'touchstart', pStatus.x, pStatus.y);
    env.fireTimers();
    assert.equal(term.getSelection(), 'status');
    const ov = env.overlay();
    assert.equal(ov.layer.hidden, false);
    assert.equal(ov.startHandle.hidden, false);
    assert.equal(ov.endHandle.hidden, false);
    assert.equal(ov.copyBtn.hidden, false);
    assert.equal(ov.copyBtn.textContent, 'Copy');
    assert.equal(term.textareaFocusCalls, 0);
    const holdEnd = dispatchTouch(env.window, term.element, 'touchend', pStatus.x, pStatus.y);
    // E1: hold without drag cancels touchend so follow-up synthetic mouse events cannot clear selection or focus textarea.
    assert.equal(holdEnd.defaultPrevented, true);

    // D3 & D4: drag end handle to col 17 extends selection, hides Copy while dragging, restores on lift, sends no input.
    const pEnd = cellXY(17, 0);
    const hDown = dispatchTouch(env.window, ov.endHandle, 'touchstart', pStatus.x, pStatus.y, 2);
    assert.equal(hDown.defaultPrevented, true);
    assert.equal(ov.copyBtn.hidden, true);
    const hMove = dispatchTouch(env.window, ov.endHandle, 'touchmove', pEnd.x, pEnd.y, 2);
    assert.equal(hMove.defaultPrevented, true);
    assert.equal(term.getSelection(), 'status --short');
    assert.equal(ov.copyBtn.hidden, true);
    dispatchTouch(env.window, ov.endHandle, 'touchend', pEnd.x, pEnd.y, 2);
    assert.equal(ov.copyBtn.hidden, false);
    assert.deepEqual(inputs, []);

    // D3: drag start handle past end handle (to col 19) swaps ends and selects between them (cols 17..19).
    const pPast = cellXY(19, 0);
    dispatchTouch(env.window, ov.startHandle, 'touchstart', pStatus.x, pStatus.y, 3);
    dispatchTouch(env.window, ov.startHandle, 'touchmove', pPast.x, pPast.y, 3);
    dispatchTouch(env.window, ov.startHandle, 'touchend', pPast.x, pPast.y, 3);
    assert.deepEqual(plain(term.getSelectionPosition().start), { x: 17, y: 0 });
    assert.deepEqual(plain(term.getSelectionPosition().end), { x: 20, y: 0 });
    assert.deepEqual(inputs, []);

    // D2: hold on wrapped path selects the whole path across both rows.
    const pWrap = cellXY(10, 1);
    dispatchTouch(env.window, term.element, 'touchstart', pWrap.x, pWrap.y, 4);
    env.fireTimers();
    assert.equal(term.getSelection(), '/very/long/path/to/file.js');
    dispatchTouch(env.window, term.element, 'touchend', pWrap.x, pWrap.y, 4);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 D5, D6, D7, D8): Copy did not write/clear or lost selection on refusal,
// tap elsewhere did not clear silently, or resize/Find/History/modal/session-end left handles behind.
test('Copy button success/refusal, tap dismiss, scroll tracking, and clearing triggers behave as specified', async () => {
  let refuse = false;
  const env = makeEnv({
    rows: ['git status --short  ', 'line two            '],
    cols: 20,
    termRows: 5,
    clipboardWrite: async (text) => {
      if (refuse) throw new Error('denied');
      env.clipboardWrites.push(text);
    },
  });
  try {
    let adapter;
    adapter = env.makeAdapter({
      onNotice: (msg, sticky) => {
        env.notices.push({ msg, sticky });
        if (sticky) adapter.resize(20, 4); // Simulate syncNotice() -> fitVisibleEntries() losing 1 row.
      },
    });
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const holdStatus = () => {
      const p = cellXY(6, 0);
      dispatchTouch(env.window, term.element, 'touchstart', p.x, p.y);
      env.fireTimers();
      dispatchTouch(env.window, term.element, 'touchend', p.x, p.y);
    };

    // D6: clipboard refusal shows handleTouchCopy failure notice and keeps selection and handles.
    refuse = true;
    holdStatus();
    const ov = env.overlay();
    ov.copyBtn.dispatchEvent(new env.window.MouseEvent('mousedown', { bubbles: true, cancelable: true }));
    ov.copyBtn.click();
    await env.flush();
    assert.equal(env.notices.at(-1).msg, env.window.DASH_TERM_PASTE.COPY_FAIL_NOTICE);
    assert.equal(env.notices.at(-1).sticky, true);
    assert.equal(term.getSelection(), 'status');
    assert.equal(ov.layer.hidden, false);
    assert.equal(ov.startHandle.hidden, false);
    assert.equal(ov.endHandle.hidden, false);
    assert.equal(term.textareaFocusCalls, 0);

    // D5: Copy button writes text, shows notice, and clears selection, handles, and button.
    refuse = false;
    ov.copyBtn.click();
    await env.flush();
    assert.deepEqual(env.clipboardWrites, ['status']);
    assert.equal(env.notices.at(-1).msg, env.window.DASH_TERM_PASTE.COPY_OK_NOTICE);
    assert.equal(env.notices.at(-1).sticky, false);
    assert.equal(term.getSelection(), '');
    assert.equal(ov.layer.hidden, true);

    // D7: tap elsewhere clears selection and overlay and sends nothing to session.
    holdStatus();
    const pOther = cellXY(2, 1);
    dispatchTouch(env.window, term.element, 'touchstart', pOther.x, pOther.y);
    const tapEnd = dispatchTouch(env.window, term.element, 'touchend', pOther.x, pOther.y);
    assert.equal(tapEnd.defaultPrevented, true);
    assert.equal(term.getSelection(), '');
    assert.equal(ov.layer.hidden, true);
    assert.deepEqual(inputs, []);

    // D8: resize clears selection and overlay.
    holdStatus();
    adapter.resize(24, 6);
    assert.equal(term.getSelection(), '');
    assert.equal(ov.layer.hidden, true);

    // onScroll hides overlay when both ends leave visible rows, and keeps/moves it while visible.
    holdStatus();
    const initialTop = ov.startHandle.style.top;
    term.buffer.active.viewportY = 0;
    term.emitScroll();
    assert.equal(ov.layer.hidden, false);
    assert.equal(ov.startHandle.style.top, initialTop);
    term.buffer.active.viewportY = 2;
    term.emitScroll();
    assert.equal(ov.layer.hidden, true);

    // onRender removes overlay when xterm clears the selection.
    term.buffer.active.viewportY = 0;
    holdStatus();
    assert.equal(ov.layer.hidden, false);
    term.selState = null;
    term.emitRender();
    assert.equal(ov.layer.hidden, true);

    // Find open, History open, modal (via syncTouchBar), session change (via resetTouch), and exited session clear touch selection.
    vm.runInNewContext(TERMINAL_TOUCHBAR_SRC, { window: env.window });
    vm.runInNewContext(TERMINAL_UPLOAD_SRC, { window: env.window, document: env.doc });
    vm.runInNewContext(TERMINAL_PASTEBOX_SRC, { window: env.window, document: env.doc });
    vm.runInNewContext(TERMINAL_FIND_SRC, { window: env.window, document: env.doc });
    vm.runInNewContext(TERMINAL_HISTORY_SRC, { window: env.window, document: env.doc });
    vm.runInNewContext(TERMINAL_STATE_SRC, { window: env.window, document: env.doc });
    vm.runInNewContext(TERMINAL_WS_SRC, { window: env.window, document: env.doc });
    const makeBtn = () => {
      const listeners = new Map();
      return {
        disabled: false,
        hidden: false,
        value: '',
        classList: { toggle() {} },
        setAttribute() {},
        addEventListener(type, fn) { listeners.set(type, fn); },
        click() { const fn = listeners.get('click'); if (fn) fn({ preventDefault() {}, stopPropagation() {} }); },
      };
    };
    const btnFind = makeBtn();
    const btnHistory = makeBtn();
    const entry = { id: 's1', adapter, status: 'connected', ws: { readyState: 1, close() {} }, exitOutputLoaded: true };
    const els = {
      sendkeyMenu: { open: false, addEventListener() {} },
      sendkeySummary: makeBtn(),
      sendkeyList: Object.assign(makeBtn(), { querySelectorAll: () => [] }),
      panes: makeBtn(),
      touchBar: Object.assign(makeBtn(), { querySelectorAll: () => [] }),
      btnUpload: makeBtn(), touchUpload: makeBtn(), uploadInput: makeBtn(),
      dropOverlay: { hidden: true },
      uploadAction: makeBtn(), uploadInsert: makeBtn(), uploadBar: makeBtn(), uploadText: makeBtn(),
      btnFind,
      findBar: { hidden: true },
      findInput: makeBtn(),
      btnFindCase: makeBtn(),
      btnFindRegex: makeBtn(),
      btnFindPrev: makeBtn(),
      btnFindNext: makeBtn(),
      btnFindClose: makeBtn(),
      findStatus: { hidden: true, classList: { toggle() {} } },
      btnHistory,
      btnHistoryClose: makeBtn(),
      btnHistoryMore: makeBtn(),
      historyOv: { hidden: true },
      historyTitle: {},
      historySearch: makeBtn(),
      historyNote: { hidden: true, open: false },
      historyNoteBody: {},
      historyError: { hidden: true },
      historyBody: { textContent: '', appendChild() {} },
      btnSbarAttach: makeBtn(),
      btnSbarDisconnect: makeBtn(),
      btnSbarEnd: makeBtn(),
      modalClear: makeBtn(),
      clearCancel: makeBtn(),
      clearConfirm: makeBtn(),
      endClose: makeBtn(),
      endCancel: makeBtn(),
      endDisconnect: makeBtn(),
      endConfirm: makeBtn(),
      modalPaste: { hidden: true },
      formPaste: makeBtn(),
      pasteClose: makeBtn(),
      pasteCancel: makeBtn(),
      pasteSubmit: makeBtn(),
      pasteReason: {},
      pasteInput: makeBtn(),
      pasteError: { hidden: true },
      btnReconnect: makeBtn(),
      btnUnlockReconnect: makeBtn(),
      btnBannerNew: makeBtn(),
      btnBannerEnd: makeBtn(),
      btnBannerClose: makeBtn(),
      btnSplit: makeBtn(),
      bannerDisc: { hidden: true },
      bannerDiscText: {},
    };
    const state = { unlocked: true, openModal: null, activeId: 's1', splitIds: null, sessions: [{ id: 's1' }], tabs: new Map([['s1', entry]]) };
    const actions = {
      setText() {}, setErr() {}, focusQuiet() {}, focusEntry() {}, renderChrome() {}, fitAndResize() {}, fitVisibleEntries() {},
      syncPanesInert() {}, showNotice() {}, fetchJson: async () => ({ lines: [] }),
      isPulseSheetOpen: () => false, canStartFresh: () => false, isStartingFresh: () => false,
    };
    const termUi = env.window.DASH_TERM_UI.createTermUi({ els, state, actions });

    // Session change (resetTouch).
    holdStatus();
    assert.equal(ov.layer.hidden, false);
    termUi.resetTouch();
    assert.equal(ov.layer.hidden, true);

    // Modal open (syncTouchBar sees openModal via isInputBlocked).
    holdStatus();
    state.openModal = {};
    termUi.syncTouchBar();
    assert.equal(ov.layer.hidden, true);
    state.openModal = null;

    // Find open (btnFind click).
    holdStatus();
    assert.equal(ov.layer.hidden, false);
    btnFind.click();
    assert.equal(ov.layer.hidden, true);
    btnFind.click(); // close Find

    // History open (btnHistory click).
    holdStatus();
    assert.equal(ov.layer.hidden, false);
    btnHistory.click();
    assert.equal(ov.layer.hidden, true);
    termUi.closeHistory(false);

    // Session exit (openExitedSession).
    const ctx = { els, state, ui: { historyOpen: false }, actions };
    holdStatus();
    assert.equal(ov.layer.hidden, false);
    await env.window.DASH_TERM_WS.openExitedSession(ctx, entry);
    assert.equal(ov.layer.hidden, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 D10): one-finger drag without a hold stopped scrolling after extracting touch selection.
test('one-finger drag without hold still scrolls the terminal and shows no selection overlay', async () => {
  const env = makeEnv({ rows: ['line 1', 'line 2', 'line 3'], cols: 20, termRows: 5 });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const start = cellXY(2, 2);
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    const move = dispatchTouch(env.window, term.element, 'touchmove', start.x, start.y + 40);
    assert.equal(move.defaultPrevented, true);
    assert.ok(term.scrollLinesCalls.length > 0);
    assert.equal(env.overlay().layer, null);
    dispatchTouch(env.window, term.element, 'touchend', start.x, start.y + 40);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 E3): tapping the touch-bar Copy key when clipboard refuses and a notice shrinks rows cleared the selection.
test('touch-bar Copy key keeps selection and handles when clipboard refuses and notice shrinks rows', async () => {
  const env = makeEnv({
    rows: ['git status --short  ', 'line two            '],
    cols: 20,
    termRows: 5,
    clipboardWrite: async () => { throw new Error('denied'); },
  });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const p = cellXY(6, 0);
    dispatchTouch(env.window, term.element, 'touchstart', p.x, p.y);
    env.fireTimers();
    dispatchTouch(env.window, term.element, 'touchend', p.x, p.y);
    assert.equal(term.getSelection(), 'status');

    const entry = { id: 's1', adapter, status: 'connected', ws: { readyState: 1 } };
    const ctx = {
      els: {},
      state: { activeId: 's1', openModal: null, tabs: new Map([['s1', entry]]) },
      ui: { historyOpen: false },
      actions: {
        isPulseSheetOpen: () => false,
        showNotice: (msg, _id, sticky) => {
          env.notices.push({ msg, sticky });
          adapter.resize(20, 4); // Simulate syncNotice() -> fitVisibleEntries() losing 1 row.
        },
      },
    };
    await env.window.DASH_TERM_PASTE.handleTouchCopy(ctx);
    const ov = env.overlay();
    assert.equal(env.notices.at(-1).msg, env.window.DASH_TERM_PASTE.COPY_FAIL_NOTICE);
    assert.equal(env.notices.at(-1).sticky, true);
    assert.equal(term.getSelection(), 'status');
    assert.equal(ov.layer.hidden, false);
    assert.equal(ov.copyBtn.hidden, false);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 E4): second finger or lost touch during a hold drag left ts.dragging true and Copy hidden after lift.
test('second finger and lost touch during hold drag restore Copy button without cancelling active handle drag', async () => {
  const env = makeEnv({ rows: ['git status --short  ', 'line two            '], cols: 20, termRows: 5 });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const pStatus = cellXY(6, 0);
    const pRight = cellXY(12, 0);
    const startHoldDrag = (id) => {
      dispatchTouch(env.window, term.element, 'touchstart', pStatus.x, pStatus.y, id);
      env.fireTimers();
      dispatchTouch(env.window, term.element, 'touchmove', pRight.x, pRight.y, id);
      assert.equal(env.overlay().copyBtn.hidden, true);
    };

    // Second finger touches terminal during hold drag, then both lift.
    startHoldDrag(1);
    const twoTouch = new env.window.Event('touchstart', { bubbles: true, cancelable: true });
    twoTouch.touches = [
      { identifier: 1, clientX: pRight.x, clientY: pRight.y },
      { identifier: 2, clientX: pStatus.x, clientY: pStatus.y + 16 },
    ];
    term.element.dispatchEvent(twoTouch);
    dispatchTouch(env.window, term.element, 'touchend', pRight.x, pRight.y, 1);
    assert.equal(env.overlay().layer.hidden, false);
    assert.equal(env.overlay().copyBtn.hidden, false);

    // Lost touch id during hold drag touchmove.
    startHoldDrag(3);
    const lostMove = new env.window.Event('touchmove', { bubbles: true, cancelable: true });
    lostMove.touches = [{ identifier: 99, clientX: pRight.x, clientY: pRight.y }];
    term.element.dispatchEvent(lostMove);
    assert.equal(env.overlay().layer.hidden, false);
    assert.equal(env.overlay().copyBtn.hidden, false);

    // Second finger on terminal during handle drag must keep the handle drag active.
    const ov = env.overlay();
    dispatchTouch(env.window, ov.endHandle, 'touchstart', pRight.x, pRight.y, 4);
    assert.equal(ov.copyBtn.hidden, true);
    dispatchTouch(env.window, term.element, 'touchstart', pStatus.x, pStatus.y + 16, 5);
    assert.equal(ov.copyBtn.hidden, true);
    const pEnd = cellXY(17, 0);
    dispatchTouch(env.window, ov.endHandle, 'touchmove', pEnd.x, pEnd.y, 4);
    assert.equal(term.getSelection(), 'status --short');
    dispatchTouch(env.window, ov.endHandle, 'touchend', pEnd.x, pEnd.y, 4);
    assert.equal(ov.copyBtn.hidden, false);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 E5): scrollback trim shifting selection rows during a handle or hold drag left fixed anchors on old rows.
test('scrollback trim shifts handle and hold drag anchors and stops drag when selection is trimmed off', async () => {
  const rows = [
    'drop one            ',
    'drop two            ',
    'git status --short  ',
    'next line here      ',
    'tail line here      ',
  ];
  const env = makeEnv({ rows, cols: 20, termRows: 5 });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const trimTop = (count) => {
      rows.splice(0, count);
      term.buffer.active = makeBuffer(rows, 20, 0);
      if (term.selState) {
        const s = term.selState;
        const nextStartY = s.pos.start.y - count;
        const nextEndY = s.pos.end.y - count;
        if (nextEndY < 0) {
          term.selState = null;
        } else {
          const clampedStartY = Math.max(0, nextStartY);
          s.row = clampedStartY;
          s.pos = { start: { x: s.pos.start.x, y: clampedStartY }, end: { x: s.pos.end.x, y: nextEndY } };
          s.text = readBufferSelection(term.buffer.active, 20, s.col, s.row, s.length);
        }
      }
    };

    // Handle drag: trim 1 row before onRender fires, then drag end handle further on the shifted row.
    const pStatus = cellXY(6, 2);
    dispatchTouch(env.window, term.element, 'touchstart', pStatus.x, pStatus.y, 1);
    env.fireTimers();
    dispatchTouch(env.window, term.element, 'touchend', pStatus.x, pStatus.y, 1);
    assert.equal(term.getSelection(), 'status');

    const ov = env.overlay();
    dispatchTouch(env.window, ov.endHandle, 'touchstart', pStatus.x, pStatus.y, 2);
    trimTop(1); // `git status --short` moves from row 2 to row 1; no onRender fired yet.
    const pShort = cellXY(17, 1);
    dispatchTouch(env.window, ov.endHandle, 'touchmove', pShort.x, pShort.y, 2);
    assert.equal(term.getSelection(), 'status --short');
    dispatchTouch(env.window, ov.endHandle, 'touchend', pShort.x, pShort.y, 2);

    // Same-touch hold drag: trim 1 row with onRender, then continue dragging on the shifted row.
    const pWord = cellXY(6, 1);
    dispatchTouch(env.window, term.element, 'touchstart', pWord.x, pWord.y, 3);
    env.fireTimers();
    assert.equal(term.getSelection(), 'status');
    trimTop(1); // `git status --short` moves from row 1 to row 0.
    term.emitRender();
    const pAfter = cellXY(17, 0);
    dispatchTouch(env.window, term.element, 'touchmove', pAfter.x, pAfter.y, 3);
    assert.equal(term.getSelection(), 'status --short');

    // Selection trimmed completely off clears overlay and stops hold drag cleanly.
    trimTop(1);
    dispatchTouch(env.window, term.element, 'touchmove', pAfter.x, pAfter.y, 3);
    assert.equal(ov.layer.hidden, true);
    assert.equal(term.getSelection(), '');
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#0 F2): scrolling both ends of a touch selection off screen dropped ts.active while leaving
// xterm's selection set, so switching sessions, Find, History, or a modal failed to clear the highlight.
test('scrolling selection off screen keeps it clearable by session change and restores overlay on scroll back', async () => {
  const rows = Array.from({ length: 12 }, (_, i) => (i === 0 ? 'git status --short  ' : `line ${i} output      `));
  const env = makeEnv({ rows, cols: 20, termRows: 5 });
  try {
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const holdAndScrollOff = () => {
      term.buffer.active.viewportY = 0;
      term.emitScroll();
      const p = cellXY(6, 0);
      dispatchTouch(env.window, term.element, 'touchstart', p.x, p.y);
      env.fireTimers();
      dispatchTouch(env.window, term.element, 'touchend', p.x, p.y);
      const ov = env.overlay();
      assert.equal(term.getSelection(), 'status');
      assert.equal(ov.layer.hidden, false);
      term.buffer.active.viewportY = 6;
      term.emitScroll();
      assert.equal(ov.layer.hidden, true);
      return ov;
    };

    // Scrolling back while nothing cleared it restores the overlay and selection.
    const ov = holdAndScrollOff();
    term.buffer.active.viewportY = 0;
    term.emitScroll();
    assert.equal(term.getSelection(), 'status');
    assert.equal(ov.layer.hidden, false);
    adapter.clearTouchSelection();

    // After scrolling off, session change (and Find, History, modal) still calls clearAll() -> term.clearSelection().
    holdAndScrollOff();
    const prevClears = term.clearSelectionCalls;
    assert.equal(adapter.clearTouchSelection(), true);
    assert.equal(term.clearSelectionCalls, prevClears + 1);
    assert.equal(term.getSelection(), '');
    term.buffer.active.viewportY = 0;
    term.emitScroll();
    assert.equal(term.getSelection(), '');
    assert.equal(ov.layer.hidden, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4503, E2): handleTouchMove unconditionally called ev.preventDefault() and scrollByTouch()
// on horizontal drags inside .pane.is-wide, blocking native horizontal touch panning in Wide mode.
test('Wide pane lets horizontal touch drags pan natively while keeping vertical drags as terminal scroll', async () => {
  const env = makeEnv({ rows: ['line 1', 'line 2', 'line 3'], cols: 20, termRows: 5 });
  try {
    const pane = env.window.document.createElement('section');
    pane.className = 'pane is-wide';
    env.host.parentNode.replaceChild(pane, env.host);
    pane.appendChild(env.host);

    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 5 });
    const term = env.terms[0];
    const start = cellXY(2, 2);

    // Horizontal drag (dx = 40, dy = 0) locks to native horizontal pan: no preventDefault, no scrollLines.
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    const panMove = dispatchTouch(env.window, term.element, 'touchmove', start.x + 40, start.y);
    const panDiag = dispatchTouch(env.window, term.element, 'touchmove', start.x + 60, start.y + 40);
    assert.equal(panMove.defaultPrevented, false);
    assert.equal(panDiag.defaultPrevented, false);
    assert.equal(term.scrollLinesCalls.length, 0);
    assert.equal(env.timers.size, 0);
    dispatchTouch(env.window, term.element, 'touchend', start.x + 60, start.y + 40);

    // Vertical drag (dx = 0, dy = 40) still prevents default and scrolls the terminal.
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    const vertMove = dispatchTouch(env.window, term.element, 'touchmove', start.x, start.y + 40);
    assert.equal(vertMove.defaultPrevented, true);
    assert.ok(term.scrollLinesCalls.length > 0);
    dispatchTouch(env.window, term.element, 'touchend', start.x, start.y + 40);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#3947 E6, #4503): selection pill or Copy button lacked specificity/sizing to match the mockup,
// or .touch-latest-btn lacked hidden override/pinning styles.
test('terminal.css styles .touch-sel-pill, .btn.touch-sel-copy, and .touch-latest-btn to match mockup', () => {
  // Stylesheet rule check: jsdom does not compute layout/cascade precedence against external terminal.css sizes reliably.
  const css = readFileSync(new URL('../../dashboard/terminal.css', import.meta.url), 'utf8');
  const pill = css.match(/\.touch-sel-pill\s*\{([^}]*)\}/);
  assert.ok(pill, 'expected .touch-sel-pill rule');
  assert.match(pill[1], /border-radius:\s*10px/);
  assert.match(pill[1], /background:\s*var\(--chrome-2\)/);
  assert.match(pill[1], /border:\s*1px solid var\(--accent\)/);
  const btn = css.match(/\.touch-sel-btn,\s*\.btn\.touch-sel-copy\s*\{([^}]*)\}/);
  assert.ok(btn, 'expected .touch-sel-btn, .btn.touch-sel-copy rule to out-specific .btn');
  assert.match(btn[1], /height:\s*32px/);
  assert.match(btn[1], /padding:\s*0 10px/);
  assert.match(btn[1], /font:\s*600 11\.5px/);
  const copyPri = [...css.matchAll(/\.btn\.touch-sel-copy\s*\{([^}]*)\}/g)].at(-1);
  assert.ok(copyPri, 'expected .btn.touch-sel-copy primary accent rule');
  assert.match(copyPri[1], /background:\s*var\(--accent\)/);
  assert.match(copyPri[1], /color:\s*var\(--on-accent\)/);
  const latest = css.match(/\.touch-latest-btn\s*\{([^}]*)\}/);
  assert.ok(latest, 'expected .touch-latest-btn rule');
  assert.match(latest[1], /right:\s*12px/);
  assert.match(latest[1], /bottom:\s*12px/);
  assert.match(latest[1], /border-radius:\s*99px/);
});

// Helper for scroll inertia, ↓ Latest, and edge auto-scroll tests with controllable clock, rAF, and intervals.
function makeScrollEnv({ lineCount = 80, cols = 20, termRows = 10, viewportY = 40, wrapPane = false } = {}) {
  const rows = Array.from({ length: lineCount }, (_, i) => `row-${String(i).padStart(2, '0')} text here`.padEnd(cols, ' ').slice(0, cols));
  const env = makeEnv({ rows, cols, termRows, viewportY });
  const { window } = env;
  if (wrapPane) {
    const pane = window.document.createElement('section');
    pane.className = 'pane is-wide';
    env.host.parentNode.replaceChild(pane, env.host);
    pane.appendChild(env.host);
  }
  let now = 1000;
  let nextRaf = 1;
  const rafs = new Map();
  let nextInt = 1;
  const intervals = new Map();
  Object.defineProperty(window, 'performance', { configurable: true, value: { now: () => now } });
  window.requestAnimationFrame = (cb) => {
    const id = nextRaf++;
    rafs.set(id, cb);
    return id;
  };
  window.cancelAnimationFrame = (id) => { rafs.delete(id); };
  window.setInterval = (cb, ms) => {
    const id = nextInt++;
    intervals.set(id, { cb, ms });
    return id;
  };
  window.clearInterval = (id) => { intervals.delete(id); };
  const stepRaf = (dtMs = 1000 / 60) => {
    now += dtMs;
    const entries = [...rafs.entries()];
    rafs.clear();
    for (const [, cb] of entries) cb(now);
  };
  const stepInterval = (expectedMs) => {
    for (const { cb, ms } of [...intervals.values()]) {
      if (expectedMs === undefined || ms === expectedMs) cb();
    }
  };
  const wireTerm = (term) => {
    const baseY = Math.max(0, lineCount - termRows);
    term.buffer.active.baseY = baseY;
    term.buffer.active.type = 'normal';
    term.scrollLines = (n) => {
      term.scrollLinesCalls.push(n);
      term.buffer.active.viewportY = Math.max(0, Math.min(baseY, term.buffer.active.viewportY + n));
      term.emitScroll();
    };
    term.scrollToBottom = () => {
      term.scrollToBottomCalls = (term.scrollToBottomCalls || 0) + 1;
      term.buffer.active.viewportY = baseY;
      term.emitScroll();
    };
  };
  return {
    ...env,
    rafs,
    intervals,
    advanceTime: (ms) => { now += ms; },
    stepRaf,
    stepInterval,
    wireTerm,
    latestBtn: () => (wrapPane ? env.host.parentNode : env.host).querySelector('.touch-latest-btn'),
  };
}

// Bug it catches (#4503): normal-buffer scrolling did not coast with ~0.97 friction, failed to stop on next
// touchstart/dispose, ran on mouse-tracking or alt-screen buffers, or flung after a paused finger lift.
test('normal-buffer touch scrolling coasts with 0.97 friction and stops on touchstart, mouse/alt mode, or paused lift', async () => {
  const env = makeScrollEnv({ lineCount: 120, termRows: 10, viewportY: 60 });
  try {
    assert.equal(env.window.DASH_TERM_TOUCHSELECT.INERTIA_FRICTION, 0.97);
    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    env.wireTerm(term);

    // Quick upward flick (finger moves down 60px in 16ms -> coasts toward earlier history).
    dispatchTouch(env.window, term.element, 'touchstart', 20, 40);
    env.advanceTime(16);
    dispatchTouch(env.window, term.element, 'touchmove', 20, 100);
    dispatchTouch(env.window, term.element, 'touchend', 20, 100);
    assert.equal(env.rafs.size, 1, 'expected inertia rAF queued on flick');
    const afterDrag = term.scrollLinesCalls.length;
    env.stepRaf();
    env.stepRaf();
    assert.ok(term.scrollLinesCalls.length > afterDrag, 'expected inertia to keep scrolling');

    // Next touchstart cancels active inertia immediately.
    dispatchTouch(env.window, term.element, 'touchstart', 20, 50);
    assert.equal(env.rafs.size, 0, 'expected touchstart to cancel inertia');
    dispatchTouch(env.window, term.element, 'touchend', 20, 50);

    // Paused lift (> 100ms idle before touchend) does not fling.
    dispatchTouch(env.window, term.element, 'touchstart', 20, 40);
    env.advanceTime(16);
    dispatchTouch(env.window, term.element, 'touchmove', 20, 100);
    env.advanceTime(150);
    dispatchTouch(env.window, term.element, 'touchend', 20, 100);
    assert.equal(env.rafs.size, 0, 'expected paused lift to skip inertia');

    // Alt-screen and mouse-tracking buffers skip inertia.
    term.buffer.active.type = 'alternate';
    dispatchTouch(env.window, term.element, 'touchstart', 20, 40);
    env.advanceTime(16);
    dispatchTouch(env.window, term.element, 'touchmove', 20, 100);
    dispatchTouch(env.window, term.element, 'touchend', 20, 100);
    assert.equal(env.rafs.size, 0, 'expected alt screen to skip inertia');

    term.buffer.active.type = 'normal';
    term.modes.mouseTrackingMode = 'vt200';
    dispatchTouch(env.window, term.element, 'touchstart', 20, 40);
    env.advanceTime(16);
    dispatchTouch(env.window, term.element, 'touchmove', 20, 100);
    dispatchTouch(env.window, term.element, 'touchend', 20, 100);
    assert.equal(env.rafs.size, 0, 'expected mouse-tracking mode to skip inertia');

    // Dispose cancels any running inertia loop.
    term.modes.mouseTrackingMode = 'none';
    dispatchTouch(env.window, term.element, 'touchstart', 20, 40);
    env.advanceTime(16);
    dispatchTouch(env.window, term.element, 'touchmove', 20, 100);
    dispatchTouch(env.window, term.element, 'touchend', 20, 100);
    assert.equal(env.rafs.size, 1);
    adapter.dispose();
    assert.equal(env.rafs.size, 0);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4503): ↓ Latest appeared at the bottom, failed to jump to baseY without sending keystrokes,
// focused the locked textarea, or mounted inside the horizontally scrolling .gcanvas in Wide mode.
test('↓ Latest appears only when viewportY < baseY, mounts on .pane in Wide mode, and jumps without keystrokes', async () => {
  const env = makeScrollEnv({ lineCount: 40, termRows: 10, viewportY: 30, wrapPane: true });
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    env.wireTerm(term);

    // At bottom (30 === 30): hidden (not even created yet).
    assert.equal(env.latestBtn(), null);

    // Scroll up (20 < 30): appears on .pane (sibling of .gcanvas) so horizontal panning never hides it.
    term.scrollLines(-10);
    const btn = env.latestBtn();
    assert.ok(btn, 'expected ↓ Latest button when scrolled up');
    assert.equal(btn.parentNode, env.host.parentNode);
    assert.equal(btn.hidden, false);
    assert.equal(btn.textContent, '↓ Latest');

    // Clicking stops propagation, does not focus textarea, scrolls to bottom, hides pill, sends no keystrokes.
    btn.dispatchEvent(new env.window.MouseEvent('mousedown', { bubbles: true, cancelable: true }));
    btn.click();
    assert.equal(term.buffer.active.viewportY, 30);
    assert.equal(term.scrollToBottomCalls, 1);
    assert.equal(btn.hidden, true);
    assert.equal(term.textareaFocusCalls, 0);
    assert.deepEqual(inputs, []);
    adapter.dispose();
    assert.equal(env.latestBtn(), null);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4503): selection handles failed to auto-scroll every 60 ms in the 40 px top/bottom zones,
// or failed to stop when leaving the zone, releasing, or disposing.
test('selection handle drag auto-scrolls every 60 ms in 40 px edge zones and cleans up on exit/end/dispose', async () => {
  const env = makeScrollEnv({ lineCount: 50, termRows: 10, viewportY: 20 });
  try {
    const ts = env.window.DASH_TERM_TOUCHSELECT;
    assert.equal(ts.EDGE_SCROLL_ZONE_PX, 40);
    assert.equal(ts.EDGE_SCROLL_INTERVAL_MS, 60);
    assert.equal(ts.edgeScrollDelta(59, 20, 180), -1);
    assert.equal(ts.edgeScrollDelta(60, 20, 180), 0);
    assert.equal(ts.edgeScrollDelta(140, 20, 180), 0);
    assert.equal(ts.edgeScrollDelta(141, 20, 180), 1);

    const adapter = env.makeAdapter();
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    env.wireTerm(term);

    const start = cellXY(4, 2);
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    env.fireTimers();
    const ov = env.overlay();
    assert.equal(ov.layer.hidden, false);

    // Drag end handle into bottom 40 px zone (rect bottom = 20 + 160 = 180; y=170 -> +1).
    dispatchTouch(env.window, ov.endHandle, 'touchstart', start.x + 20, start.y, 7);
    dispatchTouch(env.window, ov.endHandle, 'touchmove', start.x + 20, 170, 7);
    assert.equal(env.intervals.size, 1);
    assert.equal([...env.intervals.values()][0].ms, 60);
    const beforeTick = term.buffer.active.viewportY;
    env.stepInterval(60);
    env.stepInterval(60);
    assert.equal(term.buffer.active.viewportY, beforeTick + 2);

    // Moving back into the middle stops the interval.
    dispatchTouch(env.window, ov.endHandle, 'touchmove', start.x + 20, 100, 7);
    assert.equal(env.intervals.size, 0);

    // Dragging into top 40 px zone (rect top = 20; y=30 -> -1) scrolls up.
    dispatchTouch(env.window, ov.endHandle, 'touchmove', start.x + 20, 30, 7);
    assert.equal(env.intervals.size, 1);
    env.stepInterval(60);
    assert.equal(term.buffer.active.viewportY, beforeTick + 1);

    // Releasing handle clears the interval.
    dispatchTouch(env.window, ov.endHandle, 'touchend', start.x + 20, 30, 7);
    assert.equal(env.intervals.size, 0);

    // Dispose while dragging also clears the interval.
    dispatchTouch(env.window, ov.endHandle, 'touchstart', start.x + 20, 30, 8);
    dispatchTouch(env.window, ov.endHandle, 'touchmove', start.x + 20, 170, 8);
    assert.equal(env.intervals.size, 1);
    adapter.dispose();
    assert.equal(env.intervals.size, 0);
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4503): selection pill missed Select All / Cancel actions, Select All failed to cover the
// loaded buffer or hid the pill when scrolled to the middle, or Cancel left selection active.
test('selection pill supports Copy, Select All for loaded buffer, and Cancel without sending input', async () => {
  const env = makeScrollEnv({ lineCount: 30, cols: 20, termRows: 10, viewportY: 10 });
  try {
    const adapter = env.makeAdapter();
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    env.wireTerm(term);

    const start = cellXY(4, 2);
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    env.fireTimers();
    const ov = env.overlay();
    assert.equal(ov.pill.getAttribute('role'), 'toolbar');
    assert.equal(ov.selectAllBtn.textContent, 'Select All');
    assert.equal(ov.cancelBtn.textContent, 'Cancel');

    // Select All covers entire loaded buffer (30 rows * 20 cols = 600 cells) and stays visible mid-buffer.
    ov.selectAllBtn.click();
    const lastSel = term.selections.at(-1);
    assert.deepEqual(plain(lastSel), { col: 0, row: 0, length: 600 });
    assert.equal(ov.layer.hidden, false);
    assert.equal(ov.pill.hidden, false);
    assert.equal(ov.startHandle.hidden, true);
    assert.equal(ov.endHandle.hidden, true);

    // Cancel clears selection and hides overlay without sending any keystrokes.
    ov.cancelBtn.click();
    assert.equal(term.getSelection(), '');
    assert.equal(ov.layer.hidden, true);
    assert.deepEqual(inputs, []);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4546 D3/D4): vertically overflowing Wide panes blocked native vertical touch panning,
// and ↓ Latest stayed hidden while cursor following was paused by a manual scroll.
test('Wide pane allows native vertical pan when overflowing and shows ↓ Latest while followPaused is set', async () => {
  const env = makeScrollEnv({ lineCount: 50, cols: 20, termRows: 50, viewportY: 0, wrapPane: true });
  try {
    Object.defineProperties(env.host, {
      clientHeight: { configurable: true, value: 192 },
      scrollHeight: { configurable: true, value: 800 },
    });
    const adapter = env.makeAdapter();
    let latestHits = 0;
    adapter.onLatest(() => { latestHits += 1; });
    await adapter.mount(env.host, { cols: 20, rows: 50 });
    const term = env.terms[0];
    env.wireTerm(term);
    const start = cellXY(2, 2);

    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    const vertMove = dispatchTouch(env.window, term.element, 'touchmove', start.x, start.y + 40);
    assert.equal(vertMove.defaultPrevented, false);
    assert.equal(term.scrollLinesCalls.length, 0);
    dispatchTouch(env.window, term.element, 'touchend', start.x, start.y + 40);

    // At viewportY === baseY === 0, pausing follow must reveal ↓ Latest and clicking it must clear and notify.
    assert.equal(env.latestBtn(), null);
    adapter.setFollowPaused(true);
    const btn = env.latestBtn();
    assert.ok(btn && btn.hidden === false);
    btn.click();
    assert.equal(latestHits, 1);
    assert.equal(btn.hidden, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});

// Bug it catches (#4550 slice 1): tmux copy mode failed to show ↓ Latest on writable views, showed it on
// non-writable views, failed to call onExitCopyMode on tap, or triggered copy-mode tracking on swipe down.
test('copyMode shows ↓ Latest only when writable, calls onExitCopyMode on tap, and tracks only swipe up', async () => {
  const env = makeScrollEnv({ lineCount: 20, cols: 20, termRows: 10, viewportY: 10 });
  try {
    let writable = true;
    let trackHits = 0;
    let exitHits = 0;
    const adapter = env.makeAdapter({
      canWrite: () => writable,
      onMouseScrollUp: () => { trackHits += 1; },
      onExitCopyMode: () => { exitHits += 1; },
    });
    const inputs = [];
    adapter.onUserInput((d) => inputs.push(d));
    await adapter.mount(env.host, { cols: 20, rows: 10 });
    const term = env.terms[0];
    env.wireTerm(term);
    term.modes.mouseTrackingMode = 'any';

    // Swipe up (finger moves down) emits wheel-up and fires onMouseScrollUp; swipe down does not.
    const start = cellXY(2, 2);
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y);
    dispatchTouch(env.window, term.element, 'touchmove', start.x, start.y + 40);
    dispatchTouch(env.window, term.element, 'touchend', start.x, start.y + 40);
    assert.equal(trackHits, 1);
    assert.ok(inputs.length > 0);
    dispatchTouch(env.window, term.element, 'touchstart', start.x, start.y + 40);
    dispatchTouch(env.window, term.element, 'touchmove', start.x, start.y);
    dispatchTouch(env.window, term.element, 'touchend', start.x, start.y);
    assert.equal(trackHits, 1);

    // Non-writable view hides ↓ Latest even when copyMode is true.
    writable = false;
    adapter.setCopyMode(true);
    assert.equal(env.latestBtn(), null);

    // Writable view shows ↓ Latest; clicking calls onExitCopyMode and hides button.
    writable = true;
    adapter.setCopyMode(true);
    const btn = env.latestBtn();
    assert.ok(btn && btn.hidden === false);
    btn.click();
    assert.equal(exitHits, 1);
    assert.equal(btn.hidden, true);

    // External copy-mode exit hides the button.
    adapter.setCopyMode(true);
    assert.equal(btn.hidden, false);
    adapter.setCopyMode(false);
    assert.equal(btn.hidden, true);
    adapter.dispose();
  } finally {
    env.cleanup();
  }
});
