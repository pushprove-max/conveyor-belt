// SPDX-License-Identifier: Apache-2.0
// xterm.js terminal adapter for the standalone /terminal page (#3754).
// Isolates vendored @xterm/xterm setup, safe single-click http(s) links with drag-select suppression,
// Shift+Enter (legacy/modifyOtherKeys/Kitty) handling, long-press touch selection, title forwarding,
// bounded write-only OSC 52 copy (wrapped base64 + clipboard clear), hidden-tab write draining without stall,
// 16 KiB chunked writes with 256 KiB / 64 KiB credit backpressure, dimension clamping,
// DASH_FOCUS focusing, and user-input vs terminal-reply separation behind one testable seam.
// Loaded on /terminal only; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const SCROLLBACK_LINES = 10000;
  const CHUNK_BYTES = 16 * 1024;
  const HIGH_WATER_BYTES = 256 * 1024;
  const LOW_WATER_BYTES = 64 * 1024;
  const MIN_COLS = 2;
  const MAX_COLS = 500;
  const MIN_ROWS = 1;
  const MAX_ROWS = 200;
  const DEFAULT_COLS = 80;
  const DEFAULT_ROWS = 24;
  const ESC = '\u001b';
  const LINK_WINDOW_FEATURES = 'noopener,noreferrer';
  const DRAG_THRESHOLD_PX = 4;
  const TOUCH_HOLD_MS = 350;
  const TOUCH_MOVE_CANCEL_PX = 8;
  const MAX_KITTY_STACK = 16;
  const MAX_OSC52_BYTES = 64 * 1024;
  const MAX_OSC52_B64_LEN = Math.ceil(MAX_OSC52_BYTES / 3) * 4;
  const MAX_OSC52_CODE_LEN = 4;
  const MAX_OSC52_PC_LEN = 16;
  const BASE64_RE = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;
  const TERM_SEARCH = window.CT_TERM_SEARCH;
  const MAX_SEARCH_LEN = TERM_SEARCH.MAX_SEARCH_LEN;
  const IMAGE_OPTIONS = Object.freeze({
    storageLimit: 64,
    pixelLimit: 16777216,
    sixelSizeLimit: 16 * 1024 * 1024,
    iipSizeLimit: 16 * 1024 * 1024,
    enableSizeReports: false,
  });

  function clampInt(value, min, max, fallback) {
    if (typeof value !== 'number' || !Number.isFinite(value)) return fallback;
    return Math.min(max, Math.max(min, Math.floor(value)));
  }

  function clampDims(cols, rows, defCols, defRows) {
    return {
      cols: clampInt(cols, MIN_COLS, MAX_COLS, defCols),
      rows: clampInt(rows, MIN_ROWS, MAX_ROWS, defRows),
    };
  }

  function normalizeBytes(input, win, encodeFn) {
    if (typeof input === 'string') {
      const encoded = encodeFn ? encodeFn(input) : new win.TextEncoder().encode(input);
      return encoded instanceof Uint8Array ? encoded.slice() : new Uint8Array(encoded);
    }
    if (ArrayBuffer.isView(input)) {
      return new Uint8Array(input.buffer, input.byteOffset, input.byteLength).slice();
    }
    if (input instanceof ArrayBuffer || Object.prototype.toString.call(input) === '[object ArrayBuffer]') {
      return new Uint8Array(input).slice();
    }
    throw new TypeError('write() expects a string, ArrayBuffer, or typed array');
  }

  function hasControlChar(text) {
    for (let i = 0; i < text.length; i += 1) {
      const code = text.charCodeAt(i);
      if (code < 0x20 || code === 0x7f) return true;
    }
    return false;
  }

  function safeHttpUrl(raw) {
    if (typeof raw !== 'string') return null;
    const trimmed = raw.trim();
    if (!trimmed || hasControlChar(trimmed)) return null;
    let parsed;
    try {
      parsed = new URL(trimmed);
    } catch {
      return null;
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null;
    if (!parsed.hostname) return null;
    return parsed.href;
  }

  function openSafeLink(state, ev, rawUri) {
    if (state.disposed || state.linkDragged) return;
    if (state.term && typeof state.term.hasSelection === 'function' && state.term.hasSelection()) return;
    const safeHref = safeHttpUrl(rawUri);
    if (!safeHref) return;
    state.win.open(safeHref, '_blank', LINK_WINDOW_FEATURES);
  }

  function resolveFocus(deps, win) {
    if (deps && deps.focus) return deps.focus;
    if (win && win.DASH_FOCUS) return win.DASH_FOCUS;
    return typeof DASH_FOCUS !== 'undefined' ? DASH_FOCUS : null;
  }

  function resolveAddon(deps, win, name) {
    if (deps && deps[name] !== undefined) return deps[name];
    return (win && win[name] && win[name][name]) || null;
  }

  function loadRuntime(deps, win) {
    const Terminal = (deps && deps.Terminal) || (win && win.Terminal);
    if (typeof Terminal !== 'function') {
      throw new Error('xterm.js failed to load');
    }
    return {
      Terminal,
      FitAddon: resolveAddon(deps, win, 'FitAddon'),
      WebLinksAddon: resolveAddon(deps, win, 'WebLinksAddon'),
      Unicode11Addon: resolveAddon(deps, win, 'Unicode11Addon'),
      WebglAddon: resolveAddon(deps, win, 'WebglAddon'),
      SearchAddon: resolveAddon(deps, win, 'SearchAddon'),
      ImageAddon: resolveAddon(deps, win, 'ImageAddon'),
    };
  }

  function notifySet(listeners, payload) {
    for (const cb of listeners) cb(payload);
  }

  function emitBackpressure(state, next) {
    if (state.backpressured === next) return;
    state.backpressured = next;
    if (typeof state.onBackpressure === 'function') state.onBackpressure(next);
  }

  function isRenderPaused(state) {
    return state.manualPaused || state.hiddenPaused;
  }

  function settleChunk(state, entry) {
    if (!entry || entry.settled || state.disposed) return;
    entry.settled = true;
    if (state.inFlightEntry === entry) state.inFlightEntry = null;
    state.pendingBytes = Math.max(0, state.pendingBytes - entry.chunk.byteLength);
    if (state.backpressured && state.pendingBytes <= LOW_WATER_BYTES) {
      emitBackpressure(state, false);
    }
    if (entry.onDone) entry.onDone();
  }

  function createOsc52State() {
    return { mode: 'idle', code: '', pc: '', pd: '' };
  }

  function resetOsc52(osc) {
    osc.mode = 'idle';
    osc.code = '';
    osc.pc = '';
    osc.pd = '';
  }

  function skipOsc52(osc) {
    osc.mode = 'skip';
    osc.code = '';
    osc.pc = '';
    osc.pd = '';
  }

  function isOsc52SelByte(b) {
    return b === 0x63 || b === 0x70 || b === 0x73 || (b >= 0x30 && b <= 0x37);
  }

  function isBase64Byte(b) {
    return (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
      || (b >= 0x30 && b <= 0x39) || b === 0x2b || b === 0x2f || b === 0x3d;
  }

  function decodeOsc52Base64(b64, win) {
    if (b64 === '') return '';
    if (!b64 || b64.length > MAX_OSC52_B64_LEN || !BASE64_RE.test(b64)) return null;
    if (!win || typeof win.atob !== 'function' || typeof win.TextDecoder !== 'function') return null;
    let bin;
    try {
      bin = win.atob(b64);
    } catch {
      return null;
    }
    if (bin.length > MAX_OSC52_BYTES) return null;
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) bytes[i] = bin.charCodeAt(i);
    try {
      return new win.TextDecoder('utf-8', { fatal: true }).decode(bytes);
    } catch {
      return null;
    }
  }

  function writeOsc52Clipboard(win, b64) {
    const clip = win && win.navigator && win.navigator.clipboard;
    if (!clip || typeof clip.writeText !== 'function') return;
    const text = decodeOsc52Base64(b64, win);
    if (text === null) return;
    try {
      const res = clip.writeText(text);
      if (res && typeof res.catch === 'function') res.catch(() => {});
    } catch {
      // Missing clipboard permission or unfocused document; leave terminal stream intact.
    }
  }

  function isOsc52Abort(b) {
    return b === 0x18 || b === 0x1a;
  }

  function stepOsc52Esc(osc, b) {
    if (b === 0x5d) {
      osc.mode = 'code';
      osc.code = '';
    } else if (b !== 0x1b) {
      resetOsc52(osc);
    }
  }

  function stepOsc52Skip(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) osc.mode = 'esc';
  }

  function stepOsc52Code(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) { resetOsc52(osc); osc.mode = 'esc'; }
    else if (b === 0x3b) {
      if (osc.code === '52') { osc.mode = 'pc'; osc.pc = ''; }
      else skipOsc52(osc);
    } else if (b >= 0x30 && b <= 0x39 && osc.code.length < MAX_OSC52_CODE_LEN) {
      osc.code += String.fromCharCode(b);
    } else {
      skipOsc52(osc);
    }
  }

  function stepOsc52Pc(osc, b) {
    if (b === 0x07 || isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x1b) { resetOsc52(osc); osc.mode = 'esc'; }
    else if (b === 0x3b) {
      if (osc.pc === '' || osc.pc.includes('c')) { osc.mode = 'pd'; osc.pd = ''; }
      else skipOsc52(osc);
    } else if (isOsc52SelByte(b) && osc.pc.length < MAX_OSC52_PC_LEN) {
      osc.pc += String.fromCharCode(b);
    } else {
      skipOsc52(osc);
    }
  }

  function stepOsc52Pd(osc, b, win) {
    if (isOsc52Abort(b)) resetOsc52(osc);
    else if (b === 0x07) {
      const payload = osc.pd;
      resetOsc52(osc);
      writeOsc52Clipboard(win, payload);
    } else if (b === 0x1b) {
      osc.mode = 'pd_esc';
    } else if (b === 0x0d || b === 0x0a) {
      // Allow line-wrapped base64 payloads emitted by multiplexers and CLI tools.
    } else if (isBase64Byte(b) && osc.pd.length < MAX_OSC52_B64_LEN) {
      osc.pd += String.fromCharCode(b);
    } else {
      // Rejects '?' read queries, invalid bytes, and oversized payloads in O(1) space.
      skipOsc52(osc);
    }
  }

  function stepOsc52PdEsc(osc, b, win) {
    const payload = osc.pd;
    resetOsc52(osc);
    if (b === 0x5c) writeOsc52Clipboard(win, payload);
    else if (b === 0x5d) osc.mode = 'code';
    else if (b === 0x1b) osc.mode = 'esc';
  }

  const OSC52_STEPS = {
    esc: stepOsc52Esc,
    skip: stepOsc52Skip,
    code: stepOsc52Code,
    pc: stepOsc52Pc,
    pd: stepOsc52Pd,
    pd_esc: stepOsc52PdEsc,
  };

  // Scans raw PTY bytes for 7-bit OSC 52 write-only copy sequences (ESC ] 52 ; <Pc> ; <Pd> BEL|ESC \).
  // Ignores 8-bit C1 controls so UTF-8 continuation bytes (0x9c/0x9d) never trigger or end parsing.
  function scanOsc52Chunk(state, chunk) {
    const osc = state.osc52;
    for (let i = 0; i < chunk.byteLength; i += 1) {
      if (osc.mode === 'idle') {
        const nextEsc = chunk.indexOf(0x1b, i);
        if (nextEsc === -1) break;
        osc.mode = 'esc';
        i = nextEsc;
        continue;
      }
      OSC52_STEPS[osc.mode](osc, chunk[i], state.win);
    }
  }

  function dispatchOneChunk(state) {
    const entry = state.queue.shift();
    if (!entry) return false;
    scanOsc52Chunk(state, entry.chunk);
    // Browsers throttle write callbacks in hidden tabs; omit the callback while hidden so draining never stalls.
    if (state.hiddenPaused) {
      state.inWrite = true;
      try {
        state.term.write(entry.chunk);
      } finally {
        state.inWrite = false;
      }
      settleChunk(state, entry);
      return true;
    }
    let syncDone = false;
    state.inFlightEntry = entry;
    state.inWrite = true;
    try {
      state.term.write(entry.chunk, () => {
        if (state.inWrite) {
          syncDone = true;
          return;
        }
        settleChunk(state, entry);
        if (!state.flushing) flushQueue(state);
      });
    } catch (err) {
      if (state.inFlightEntry === entry) state.inFlightEntry = null;
      throw err;
    } finally {
      state.inWrite = false;
    }
    if (syncDone) settleChunk(state, entry);
    return true;
  }

  function flushQueue(state) {
    if (state.flushing || state.disposed || !state.term) return;
    state.flushing = true;
    try {
      while (!state.manualPaused && !state.inFlightEntry && state.queue.length > 0 && !state.disposed) {
        if (!dispatchOneChunk(state)) break;
      }
    } finally {
      state.flushing = false;
    }
  }

  function enqueueChunks(state, bytes, onDone) {
    if (bytes.byteLength === 0) {
      if (typeof onDone === 'function') onDone();
      return;
    }
    for (let offset = 0; offset < bytes.byteLength; offset += CHUNK_BYTES) {
      const end = Math.min(bytes.byteLength, offset + CHUNK_BYTES);
      const isLast = end === bytes.byteLength;
      const chunk = bytes.subarray(offset, end);
      state.queue.push({ chunk, onDone: isLast && typeof onDone === 'function' ? onDone : null, settled: false });
      state.pendingBytes += chunk.byteLength;
    }
    if (!state.backpressured && state.pendingBytes >= HIGH_WATER_BYTES) {
      emitBackpressure(state, true);
    }
  }

  function syncPause(state) {
    if (state.disposed || !state.term) return;
    if (isRenderPaused(state)) {
      if (state.hiddenPaused && state.inFlightEntry) {
        settleChunk(state, state.inFlightEntry);
      }
      if (!state.manualPaused) flushQueue(state);
      return;
    }
    flushQueue(state);
  }

  function handleIncomingData(state, data) {
    if (state.disposed) return;
    const isUser = state.pendingUserInput || state.inPaste;
    state.pendingUserInput = false;
    notifySet(isUser ? state.inputListeners : state.replyListeners, data);
  }

  function shiftEnterSequence(state) {
    const kittyFlags = state.kittyStack.length > 0 ? state.kittyStack[state.kittyStack.length - 1] : 0;
    if (kittyFlags > 0) return `${ESC}[13;2u`;
    if (state.modifyOtherKeys >= 1) return `${ESC}[27;2;13~`;
    return `${ESC}\r`;
  }

  function trackKeyboardModes(state, term) {
    const parser = term && term.parser;
    if (!parser || typeof parser.registerCsiHandler !== 'function') return;
    const add = (sub) => { if (sub && typeof sub.dispose === 'function') state.disposables.push(sub); };
    add(parser.registerCsiHandler({ prefix: '>', final: 'u' }, (params) => {
      const flags = typeof params[0] === 'number' && params[0] >= 0 ? Math.floor(params[0]) : 0;
      if (state.kittyStack.length >= MAX_KITTY_STACK) state.kittyStack.shift();
      state.kittyStack.push(flags);
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '<', final: 'u' }, (params) => {
      const count = typeof params[0] === 'number' && params[0] > 0 ? Math.floor(params[0]) : 1;
      for (let i = 0; i < count && state.kittyStack.length > 0; i += 1) state.kittyStack.pop();
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '=', final: 'u' }, (params) => {
      const flags = typeof params[0] === 'number' && params[0] >= 0 ? Math.floor(params[0]) : 0;
      const mode = typeof params[1] === 'number' ? Math.floor(params[1]) : 1;
      const cur = state.kittyStack.length > 0 ? state.kittyStack[state.kittyStack.length - 1] : 0;
      const next = mode === 2 ? (cur | flags) : (mode === 3 ? (cur & ~flags) : flags);
      if (state.kittyStack.length === 0) state.kittyStack.push(next);
      else state.kittyStack[state.kittyStack.length - 1] = next;
      return true;
    }));
    add(parser.registerCsiHandler({ prefix: '>', final: 'm' }, (params) => {
      if (params[0] !== 4) return false;
      const level = typeof params[1] === 'number' && params[1] >= 0 ? Math.min(2, Math.floor(params[1])) : 0;
      state.modifyOtherKeys = level;
      return true;
    }));
  }

  function installCustomKeys(state, term) {
    if (typeof term.attachCustomKeyEventHandler !== 'function') return;
    term.attachCustomKeyEventHandler((ev) => {
      if (!ev || ev.type !== 'keydown') return true;
      if (ev.key === 'Enter' && ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey && !ev.isComposing) {
        if (typeof ev.preventDefault === 'function') ev.preventDefault();
        notifySet(state.inputListeners, shiftEnterSequence(state));
        return false;
      }
      return true;
    });
  }

  function trackDomListener(state, target, type, fn, opts) {
    if (!target || typeof target.addEventListener !== 'function') return;
    target.addEventListener(type, fn, opts);
    state.domListeners.push({ target, type, fn, opts });
  }

  function installLinkDragGuard(state, term, el) {
    const target = (term && term.element) || el;
    const onDown = (ev) => {
      if (ev && typeof ev.button === 'number' && ev.button !== 0) {
        state.linkDragged = true;
        state.linkDragStart = null;
        return;
      }
      state.linkDragged = false;
      state.linkDragStart = ev ? { x: ev.clientX || 0, y: ev.clientY || 0 } : null;
    };
    const onMove = (ev) => {
      const start = state.linkDragStart;
      if (!start || state.linkDragged || !ev) return;
      const dx = (ev.clientX || 0) - start.x;
      const dy = (ev.clientY || 0) - start.y;
      if (Math.hypot(dx, dy) > DRAG_THRESHOLD_PX) state.linkDragged = true;
    };
    trackDomListener(state, target, 'mousedown', onDown, true);
    trackDomListener(state, target, 'mousemove', onMove, true);
  }

  function readCellSize(term) {
    const core = term && term._core;
    const dims = core && core._renderService && core._renderService.dimensions;
    const cell = dims && dims.css && dims.css.cell;
    if (cell && typeof cell.width === 'number' && cell.width > 0
      && typeof cell.height === 'number' && cell.height > 0) {
      return { width: cell.width, height: cell.height };
    }
    return null;
  }

  function clearTouchTimer(state) {
    if (state.touch.timer !== null) {
      state.win.clearTimeout(state.touch.timer);
      state.touch.timer = null;
    }
  }

  function touchCellAt(state, touch) {
    const term = state.term;
    const root = (term && term.element) || state.container;
    if (!root || typeof root.querySelector !== 'function') return null;
    const screen = root.querySelector('.xterm-screen') || root;
    if (typeof screen.getBoundingClientRect !== 'function') return null;
    const rect = screen.getBoundingClientRect();
    const cell = readCellSize(term) || (rect.width > 0 && rect.height > 0
      ? { width: rect.width / state.cols, height: rect.height / state.rows }
      : null);
    if (!cell || cell.width <= 0 || cell.height <= 0) return null;
    const col = clampInt((touch.clientX - rect.left) / cell.width, 0, Math.max(0, state.cols - 1), 0);
    const screenRow = clampInt((touch.clientY - rect.top) / cell.height, 0, Math.max(0, state.rows - 1), 0);
    const viewportY = (term.buffer && term.buffer.active && typeof term.buffer.active.viewportY === 'number')
      ? term.buffer.active.viewportY : 0;
    return { col, row: viewportY + screenRow };
  }

  function selectCellRange(term, cols, start, cur) {
    if (!term || typeof term.select !== 'function') return;
    const startIdx = start.row * cols + start.col;
    const curIdx = cur.row * cols + cur.col;
    if (curIdx >= startIdx) term.select(start.col, start.row, curIdx - startIdx + 1);
    else term.select(cur.col, cur.row, startIdx - curIdx + 1);
  }

  function findTouchById(list, id) {
    if (!list) return null;
    for (let i = 0; i < list.length; i += 1) {
      if (list[i].identifier === id) return list[i];
    }
    return null;
  }

  function installTouchSelection(state, term, el) {
    const target = (term && term.element) || el;
    const endTouch = () => {
      clearTouchTimer(state);
      state.touch.id = null;
      state.touch.active = false;
      state.touch.startCell = null;
    };
    const onStart = (ev) => {
      endTouch();
      if (!ev || !ev.touches || ev.touches.length !== 1) return;
      const t = ev.touches[0];
      const startX = t.clientX;
      const startY = t.clientY;
      state.touch.id = t.identifier;
      state.touch.startX = startX;
      state.touch.startY = startY;
      state.touch.timer = state.win.setTimeout(() => {
        state.touch.timer = null;
        if (state.disposed || state.touch.id !== t.identifier) return;
        const cell = touchCellAt(state, { clientX: startX, clientY: startY });
        if (!cell) return;
        state.touch.active = true;
        state.touch.startCell = cell;
        selectCellRange(state.term, state.cols, cell, cell);
      }, TOUCH_HOLD_MS);
    };
    const onMove = (ev) => {
      if (state.touch.id === null || !ev) return;
      const t = findTouchById(ev.touches, state.touch.id);
      if (!t) { endTouch(); return; }
      if (!state.touch.active) {
        if (Math.hypot(t.clientX - state.touch.startX, t.clientY - state.touch.startY) > TOUCH_MOVE_CANCEL_PX) {
          endTouch();
        }
        return;
      }
      if (typeof ev.preventDefault === 'function') ev.preventDefault();
      const cur = touchCellAt(state, t);
      if (cur && state.touch.startCell) selectCellRange(state.term, state.cols, state.touch.startCell, cur);
    };
    trackDomListener(state, target, 'touchstart', onStart, { passive: true });
    trackDomListener(state, target, 'touchmove', onMove, { passive: false });
    trackDomListener(state, target, 'touchend', endTouch, { passive: true });
    trackDomListener(state, target, 'touchcancel', endTouch, { passive: true });
  }

  function wireTerminal(state, term) {
    trackKeyboardModes(state, term);
    installCustomKeys(state, term);
    if (typeof term.paste === 'function') {
      const origPaste = term.paste;
      term.paste = function paste(text) {
        state.inPaste = true;
        try { return origPaste.call(this, text); } finally { state.inPaste = false; }
      };
    }
    const coreService = term && term._core && term._core.coreService;
    if (!coreService || typeof coreService.onUserInput !== 'function') {
      throw new Error('Terminal missing _core.coreService.onUserInput');
    }
    const sub = coreService.onUserInput(() => { state.pendingUserInput = true; });
    if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
    if (typeof term.onData === 'function') {
      const sub = term.onData((data) => handleIncomingData(state, data));
      if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
    }
    if (typeof term.onTitleChange === 'function') {
      const sub = term.onTitleChange((title) => {
        if (!state.disposed) notifySet(state.titleListeners, title);
      });
      if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
    }
  }

  function buildTermOptions(state, dims, opts) {
    const allowed = opts && opts.terminalOptions;
    const base = allowed && typeof allowed === 'object' ? Object.assign({}, allowed) : {};
    base.cursorBlink = typeof base.cursorBlink === 'boolean' ? base.cursorBlink : true;
    base.scrollback = SCROLLBACK_LINES;
    base.cols = dims.cols;
    base.rows = dims.rows;
    base.linkHandler = {
      allowNonHttpProtocols: false,
      activate: (ev, uri) => openSafeLink(state, ev, uri),
    };
    return base;
  }

  function attachVisibility(state) {
    if (!state.doc || typeof state.doc.addEventListener !== 'function') return;
    state.hiddenPaused = state.doc.visibilityState === 'hidden';
    const onVisibility = () => {
      state.hiddenPaused = state.doc.visibilityState === 'hidden';
      syncPause(state);
    };
    trackDomListener(state, state.doc, 'visibilitychange', onVisibility);
  }

  function disposeWebgl(state) {
    const sub = state.webglLossSub;
    state.webglLossSub = null;
    disposeOne(sub);
    const addon = state.webglAddon;
    state.webglAddon = null;
    disposeOne(addon);
  }

  function disposeOne(obj) {
    if (obj && typeof obj.dispose === 'function') obj.dispose();
  }

  function cleanupMount(state, term, fitAddon, webLinksAddon, unicode11Addon, searchAddon, imageAddon) {
    clearTouchTimer(state);
    for (const item of state.domListeners.splice(0)) {
      if (item.target && typeof item.target.removeEventListener === 'function') {
        item.target.removeEventListener(item.type, item.fn, item.opts);
      }
    }
    for (const sub of state.disposables.splice(0)) disposeOne(sub);
    disposeWebgl(state);
    disposeOne(imageAddon);
    if (searchAddon && typeof searchAddon.clearDecorations === 'function') searchAddon.clearDecorations();
    disposeOne(searchAddon);
    disposeOne(unicode11Addon);
    disposeOne(webLinksAddon);
    disposeOne(fitAddon);
    disposeOne(term);
    state.term = null;
    state.fitAddon = null;
    state.webLinksAddon = null;
    state.unicode11Addon = null;
    state.searchAddon = null;
    state.imageAddon = null;
    state.container = null;
    state.linkDragStart = null;
    state.linkDragged = false;
    state.kittyStack.length = 0;
    state.modifyOtherKeys = 0;
    state.pendingUserInput = false;
    state.touch.id = null;
    state.touch.active = false;
    state.touch.startCell = null;
  }

  function loadAddon(term, addon) {
    if (typeof term.loadAddon === 'function') term.loadAddon(addon);
    else if (typeof addon.activate === 'function') addon.activate(term);
  }

  function loadImageAddon(runtime, term) {
    if (!runtime.ImageAddon) return null;
    let candidate = null;
    try {
      candidate = new runtime.ImageAddon(Object.assign({}, IMAGE_OPTIONS));
      loadAddon(term, candidate);
      return candidate;
    } catch {
      disposeOne(candidate);
      return null;
    }
  }

  function loadWebglAddon(state, term, WebglAddon) {
    if (!WebglAddon) return;
    try {
      const addon = new WebglAddon();
      state.webglAddon = addon;
      if (typeof addon.onContextLoss === 'function') {
        const sub = addon.onContextLoss(() => disposeWebgl(state));
        if (sub && typeof sub.dispose === 'function') state.webglLossSub = sub;
      }
      loadAddon(term, addon);
    } catch {
      disposeWebgl(state);
    }
  }

  function loadAddons(state, term, runtime, addons) {
    if (runtime.Unicode11Addon) {
      addons.unicode11Addon = new runtime.Unicode11Addon();
      loadAddon(term, addons.unicode11Addon);
      term.unicode.activeVersion = '11';
    }
    if (runtime.WebLinksAddon) {
      addons.webLinksAddon = new runtime.WebLinksAddon((ev, uri) => openSafeLink(state, ev, uri));
      loadAddon(term, addons.webLinksAddon);
    }
    if (runtime.FitAddon) {
      addons.fitAddon = new runtime.FitAddon();
      loadAddon(term, addons.fitAddon);
    }
    if (runtime.SearchAddon) {
      addons.searchAddon = new runtime.SearchAddon();
      loadAddon(term, addons.searchAddon);
    }
    addons.imageAddon = loadImageAddon(runtime, term);
    loadWebglAddon(state, term, runtime.WebglAddon);
  }
  async function mountAdapter(state, el, opts) {
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    if (state.mounted) throw new Error('Terminal adapter is already mounted');
    if (!el) throw new TypeError('mount() requires a container element');
    if (opts && typeof opts.onBackpressure === 'function') state.onBackpressure = opts.onBackpressure;
    const runtime = loadRuntime(state.deps, state.win);
    const dims = clampDims(opts && opts.cols, opts && opts.rows, DEFAULT_COLS, DEFAULT_ROWS);
    const termOpts = buildTermOptions(state, dims, opts);
    if (runtime.Unicode11Addon || runtime.SearchAddon) termOpts.allowProposedApi = true;
    const term = new runtime.Terminal(termOpts);
    const addons = { fitAddon: null, webLinksAddon: null, unicode11Addon: null, searchAddon: null, imageAddon: null };
    try {
      term.open(el);
      wireTerminal(state, term);
      installLinkDragGuard(state, term, el);
      installTouchSelection(state, term, el);
      loadAddons(state, term, runtime, addons);
      state.term = term;
      if (opts && typeof opts.inputMode === 'string') applyInputMode(state, opts.inputMode);
      Object.assign(state, addons, { container: el, cols: dims.cols, rows: dims.rows, mounted: true });
      attachVisibility(state);
      return dims;
    } catch (err) {
      cleanupMount(state, term, addons.fitAddon, addons.webLinksAddon, addons.unicode11Addon, addons.searchAddon, addons.imageAddon);
      throw err;
    }
  }

  function resizeAdapter(state, cols, rows) {
    if (state.disposed || !state.term) return null;
    if (typeof cols !== 'number' || !Number.isFinite(cols) || typeof rows !== 'number' || !Number.isFinite(rows)) {
      return { cols: state.cols, rows: state.rows };
    }
    const dims = clampDims(cols, rows, state.cols, state.rows);
    state.cols = dims.cols;
    state.rows = dims.rows;
    state.term.resize(dims.cols, dims.rows);
    return dims;
  }

  function readInnerSize(el, cs, sizeProp, padStartProp, padEndProp) {
    const size = el && el[sizeProp];
    if (typeof size !== 'number' || !Number.isFinite(size) || size <= 0) return null;
    let padStart = 0;
    let padEnd = 0;
    if (cs && typeof cs.getPropertyValue === 'function') {
      padStart = Number.parseFloat(cs.getPropertyValue(padStartProp)) || 0;
      padEnd = Number.parseFloat(cs.getPropertyValue(padEndProp)) || 0;
    }
    const inner = size - padStart - padEnd;
    return Number.isFinite(inner) ? Math.max(0, inner) : null;
  }

  function clampCountToInner(count, minCount, cellSize, inner) {
    if (typeof count !== 'number' || !Number.isFinite(count) || inner === null) return count;
    // Leave a 1px subpixel/DPR safety margin so content stays inside box-sizing: border-box padding.
    const safe = Math.max(0, inner - 1);
    const maxCount = Math.max(minCount, Math.floor(safe / cellSize));
    return Math.min(count, maxCount);
  }

  function hasPositiveSize(el) {
    if (!el) return false;
    const w = el.clientWidth;
    const h = el.clientHeight;
    return (typeof w === 'number' && Number.isFinite(w) && w > 0)
      || (typeof h === 'number' && Number.isFinite(h) && h > 0);
  }

  function readVisibleFit(win, el) {
    if (!el) return null;
    if (win && win.DASH_TERM_UI.isHiddenViewport(win.innerWidth, win.innerHeight)) return null;
    if (el.hidden || (typeof el.closest === 'function' && el.closest('[hidden]'))) return null;
    if (!hasPositiveSize(el)) return null;
    const cs = win && typeof win.getComputedStyle === 'function'
      ? win.getComputedStyle(el)
      : null;
    if (cs && typeof cs.getPropertyValue === 'function' && cs.getPropertyValue('display') === 'none') return null;
    return { cs };
  }

  function fitAdapter(state) {
    if (state.disposed || !state.term || !state.fitAddon) return null;
    if (typeof state.fitAddon.proposeDimensions !== 'function') return null;
    const el = state.container;
    const fit = readVisibleFit(state.win, el);
    if (!fit) return null;
    const proposed = state.fitAddon.proposeDimensions();
    if (!proposed) return null;
    const cell = readCellSize(state.term);
    if (!cell) return resizeAdapter(state, proposed.cols, proposed.rows);
    const cols = clampCountToInner(
      proposed.cols,
      MIN_COLS,
      cell.width,
      readInnerSize(el, fit.cs, 'clientWidth', 'padding-left', 'padding-right'),
    );
    const rows = clampCountToInner(
      proposed.rows,
      MIN_ROWS,
      cell.height,
      readInnerSize(el, fit.cs, 'clientHeight', 'padding-top', 'padding-bottom'),
    );
    return resizeAdapter(state, cols, rows);
  }

  function pasteAdapter(state, text) {
    if (state.disposed || !state.mounted || !state.term || typeof state.term.paste !== 'function') return false;
    state.term.paste(text);
    return true;
  }

  function getSelectionAdapter(state) {
    if (state.disposed || !state.term || typeof state.term.getSelection !== 'function') return '';
    const text = state.term.getSelection();
    return typeof text === 'string' ? text : '';
  }

  function applyInputMode(state, mode) {
    if (state.disposed || !state.term || !state.term.textarea) return false;
    const next = typeof mode === 'string' ? mode : '';
    if (next !== '' && next !== 'none' && next !== 'text') return false;
    const ta = state.term.textarea;
    if (next) {
      if (ta.getAttribute('inputmode') === next) return false;
      ta.setAttribute('inputmode', next);
    } else {
      if (!ta.hasAttribute('inputmode')) return false;
      ta.removeAttribute('inputmode');
    }
    return true;
  }

  function blurAdapter(state) {
    if (state.disposed || !state.term) return false;
    const target = state.term.textarea || state.term.element || state.container;
    if (!target || typeof target.blur !== 'function') return false;
    if (!state.doc || state.doc.activeElement !== target) return false;
    target.blur();
    return true;
  }

  function focusAdapter(state) {
    if (state.disposed || !state.term) return;
    const target = state.term.textarea || state.term.element || state.container;
    const helper = resolveFocus(state.deps, state.win);
    if (target && helper && typeof helper.focusQuiet === 'function') helper.focusQuiet(target);
  }

  function setThemeAdapter(state, theme) {
    if (state.disposed || !state.term || !state.term.options || !theme || typeof theme !== 'object') return false;
    state.term.options.theme = Object.assign({}, theme);
    return true;
  }

  function setFontSizeAdapter(state, size) {
    if (state.disposed || !state.term || !state.term.options) return false;
    if (typeof size !== 'number' || !Number.isFinite(size) || size <= 0) return false;
    if (state.term.options.fontSize === size) return false;
    state.term.options.fontSize = size;
    return true;
  }

  function remeasureFontAdapter(state) {
    if (state.disposed || !state.term) return false;
    const core = state.term._core;
    if (!core) return false;
    let didWork = false;
    if (core._charSizeService && typeof core._charSizeService.measure === 'function') {
      core._charSizeService.measure();
      didWork = true;
    }
    if (core._renderService && typeof core._renderService.handleCharSizeChanged === 'function') {
      core._renderService.handleCharSizeChanged();
      didWork = true;
    }
    return didWork;
  }

  function disposeAdapter(state) {
    if (state.disposed) return;
    state.disposed = true;
    state.mounted = false;
    state.queue.length = 0;
    state.pendingBytes = 0;
    state.inFlightEntry = null;
    state.inputListeners.clear();
    state.replyListeners.clear();
    state.titleListeners.clear();
    resetOsc52(state.osc52);
    cleanupMount(state, state.term, state.fitAddon, state.webLinksAddon, state.unicode11Addon, state.searchAddon, state.imageAddon);
  }

  function addListener(state, set, cb) {
    if (typeof cb !== 'function') throw new TypeError('listener must be a function');
    if (!state.disposed) set.add(cb);
    return () => { set.delete(cb); };
  }

  function createInitialState(deps) {
    const win = (deps && deps.win) || window;
    return {
      deps: deps || {},
      win,
      doc: (deps && deps.doc) || win.document || document,
      encode: deps && typeof deps.encode === 'function' ? deps.encode : null,
      onBackpressure: deps && typeof deps.onBackpressure === 'function' ? deps.onBackpressure : null,
      term: null, fitAddon: null, webLinksAddon: null, unicode11Addon: null, webglAddon: null, webglLossSub: null, searchAddon: null, imageAddon: null, container: null,
      mounted: false, disposed: false, manualPaused: false, hiddenPaused: false,
      backpressured: false, inFlightEntry: null, flushing: false, inWrite: false, inPaste: false,
      pendingUserInput: false,
      pendingBytes: 0, cols: DEFAULT_COLS, rows: DEFAULT_ROWS,
      linkDragStart: null, linkDragged: false,
      kittyStack: [], modifyOtherKeys: 0,
      touch: { timer: null, id: null, active: false, startX: 0, startY: 0, startCell: null },
      osc52: createOsc52State(),
      queue: [], disposables: [], domListeners: [],
      inputListeners: new Set(), replyListeners: new Set(), titleListeners: new Set(),
    };
  }

  function createTermAdapter(deps) {
    const state = createInitialState(deps);
    return {
      mount: (el, opts) => mountAdapter(state, el, opts),
      write: (bytes, onDone) => {
        if (state.disposed) return false;
        if (!state.mounted || !state.term) throw new Error('Terminal adapter is not mounted');
        enqueueChunks(state, normalizeBytes(bytes, state.win, state.encode), onDone);
        flushQueue(state);
        return !state.backpressured;
      },
      onUserInput: (cb) => addListener(state, state.inputListeners, cb),
      onTermReply: (cb) => addListener(state, state.replyListeners, cb),
      onTitleChange: (cb) => addListener(state, state.titleListeners, cb),
      resize: (cols, rows) => resizeAdapter(state, cols, rows),
      fit: () => fitAdapter(state),
      setTheme: (theme) => setThemeAdapter(state, theme),
      setFontSize: (size) => setFontSizeAdapter(state, size),
      setInputMode: (mode) => applyInputMode(state, mode),
      remeasureFont: () => remeasureFontAdapter(state),
      paste: (text) => pasteAdapter(state, text),
      getSelection: () => getSelectionAdapter(state),
      findNext: (query, opts) => TERM_SEARCH.runSearch(state, 'findNext', query, opts),
      findPrevious: (query, opts) => TERM_SEARCH.runSearch(state, 'findPrevious', query, opts),
      clearSearch: () => TERM_SEARCH.clearSearchAdapter(state),
      focus: () => focusAdapter(state),
      focusQuiet: () => focusAdapter(state),
      blur: () => blurAdapter(state),
      pause: () => { state.manualPaused = true; syncPause(state); },
      resume: () => { state.manualPaused = false; syncPause(state); },
      dispose: () => disposeAdapter(state),
    };
  }

  window.CT_TERM = Object.freeze({
    createTermAdapter,
    SCROLLBACK_LINES,
    CHUNK_BYTES,
    HIGH_WATER_BYTES,
    LOW_WATER_BYTES,
    MIN_COLS,
    MAX_COLS,
    MIN_ROWS,
    MAX_ROWS,
    MAX_OSC52_BYTES,
    MAX_SEARCH_LEN,
  });
})();
