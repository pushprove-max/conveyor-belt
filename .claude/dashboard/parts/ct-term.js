// SPDX-License-Identifier: Apache-2.0
// Async Ghostty terminal adapter for the standalone /terminal page (#3707).
// Isolates ghostty-web WASM loading, mount-time memory checks, safe http(s) link providers, bounded write-only OSC 52 copy,
// hidden-tab rAF pause without write-drain stall, 16 KiB chunked writes with 256 KiB / 64 KiB credit backpressure, dimension clamping,
// DASH_FOCUS focusing, and user-input vs terminal-reply separation behind one testable seam.
// Lazy-loaded by /terminal only; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const MODULE_URL = '/vendor/ghostty/ghostty-web.js';
  const WASM_URL = '/vendor/ghostty/ghostty-vt.wasm';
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
  // ghostty-vt.wasm substitutes these defaults when fgColor / bgColor are omitted or 0.
  const DEFAULT_WASM_FG = Object.freeze({ r: 204, g: 204, b: 204 });
  const DEFAULT_WASM_BG = Object.freeze({ r: 0, g: 0, b: 0 });
  // ghostty-vt.wasm ships with min=19 pages and no WASM max_pages limit; check on mount only (runtime growth is non-fatal).
  const MAX_WASM_MEMORY_BYTES = 64 * 1024 * 1024;
  const ESC = '\u001b';
  const REPLY_BODY_RE = /^(?:\?[\d;]*c|>[\d;]*c|\d+;\d+R|[03]n)$/;
  const LINK_WINDOW_FEATURES = 'noopener,noreferrer';
  const DRAG_THRESHOLD_PX = 4;
  const MAX_OSC52_BYTES = 64 * 1024;
  const MAX_OSC52_B64_LEN = Math.ceil(MAX_OSC52_BYTES / 3) * 4;
  const MAX_OSC52_CODE_LEN = 4;
  const MAX_OSC52_PC_LEN = 16;
  const BASE64_RE = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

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

  // Matches DA1, DA2, CPR, and DSR 5/6 replies without control characters in the regex literal.
  function isTermReplyData(data) {
    if (typeof data !== 'string' || data.length < 4 || !data.startsWith(ESC + '[')) return false;
    const parts = data.split(ESC + '[');
    if (parts[0] !== '') return false;
    for (let i = 1; i < parts.length; i += 1) {
      if (!REPLY_BODY_RE.test(parts[i])) return false;
    }
    return true;
  }

  function resolveMaxMemory(opts) {
    const raw = opts && opts.maxMemoryBytes;
    if (raw === undefined) return MAX_WASM_MEMORY_BYTES;
    if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) {
      throw new TypeError('maxMemoryBytes must be a positive finite number');
    }
    return Math.floor(raw);
  }

  function checkMemory(ghostty, maxBytes) {
    const bytes = ghostty && ghostty.memory && ghostty.memory.buffer && ghostty.memory.buffer.byteLength;
    if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes < 0) {
      throw new Error('Ghostty WASM memory is missing or unreadable');
    }
    if (bytes > maxBytes) {
      throw new Error(`Ghostty WASM memory exceeded limit: ${bytes} > ${maxBytes} bytes`);
    }
    return bytes;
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

  function hasUnsafeOsc8Target(term, link) {
    const buffer = term.buffer && term.buffer.active;
    const wasmTerm = term.wasmTerm;
    const range = link && link.range;
    if (!buffer || !wasmTerm || range.start.y !== range.end.y) return false;
    const line = buffer.getLine(range.start.y);
    if (!line) return false;
    for (let col = range.start.x; col <= range.end.x; col += 1) {
      const cell = line.getCell(col);
      if (!cell) continue;
      const id = cell.getHyperlinkId();
      if (id > 0 && !safeHttpUrl(wasmTerm.getHyperlinkUri(id))) return true;
    }
    return false;
  }

  function attachLinkDragGuard(state, term, el) {
    const target = (term && term.element) || el;
    if (!target || typeof target.addEventListener !== 'function') return;
    state.linkTarget = target;
    state.onLinkMouseDown = (ev) => {
      if (!ev || ev.button !== 0) return;
      state.drag.active = true;
      state.drag.moved = false;
      state.drag.x = ev.clientX;
      state.drag.y = ev.clientY;
    };
    state.onLinkMouseMove = (ev) => {
      if (!state.drag.active || state.drag.moved || !ev) return;
      if (Math.hypot(ev.clientX - state.drag.x, ev.clientY - state.drag.y) > DRAG_THRESHOLD_PX) {
        state.drag.moved = true;
      }
    };
    state.onLinkMouseUp = () => {
      state.drag.active = false;
    };
    target.addEventListener('mousedown', state.onLinkMouseDown);
    if (state.doc && typeof state.doc.addEventListener === 'function') {
      state.doc.addEventListener('mousemove', state.onLinkMouseMove);
      state.doc.addEventListener('mouseup', state.onLinkMouseUp);
    }
  }

  function wrapLinkProvider(state, term, provider, win) {
    const origProvide = provider.provideLinks;
    provider.provideLinks = function provideLinks(row, callback) {
      origProvide.call(provider, row, (links) => {
        if (!Array.isArray(links) || links.length === 0) {
          callback(undefined);
          return;
        }
        const safe = [];
        for (const link of links) {
          const safeHref = safeHttpUrl(link && link.text);
          if (!safeHref || hasUnsafeOsc8Target(term, link)) continue;
          safe.push({
            text: safeHref,
            range: link.range,
            activate(ev) {
              if (!ev || (typeof ev.button === 'number' && ev.button !== 0)) return;
              if (state.drag.moved || (typeof term.hasSelection === 'function' && term.hasSelection())) return;
              if (typeof ev.preventDefault === 'function') ev.preventDefault();
              win.open(safeHref, '_blank', LINK_WINDOW_FEATURES);
            },
          });
        }
        callback(safe.length > 0 ? safe : undefined);
      });
    };
  }

  function installSafeLinks(state, term, win, el) {
    const ld = term && term.linkDetector;
    if (!ld) return;
    attachLinkDragGuard(state, term, el);
    for (const provider of ld.providers) {
      wrapLinkProvider(state, term, provider, win);
    }
    const origSetHover = term.renderer.setHoveredHyperlinkId;
    term.renderer.setHoveredHyperlinkId = function setHoveredHyperlinkId(id) {
      const next = id > 0 && safeHttpUrl(term.wasmTerm.getHyperlinkUri(id)) ? id : 0;
      return origSetHover.call(this, next);
    };
  }

  function cancelFrames(term, caf) {
    if (!term || typeof caf !== 'function') return;
    if (term.animationFrameId) {
      caf(term.animationFrameId);
      term.animationFrameId = undefined;
    }
    if (term.scrollAnimationFrame) {
      caf(term.scrollAnimationFrame);
      term.scrollAnimationFrame = undefined;
    }
  }

  function resolveCaf(deps, win) {
    if (deps && typeof deps.caf === 'function') return deps.caf;
    if (win && typeof win.cancelAnimationFrame === 'function') return (id) => win.cancelAnimationFrame(id);
    return null;
  }

  function resolveFocus(deps, win) {
    if (deps && deps.focus) return deps.focus;
    if (win && win.DASH_FOCUS) return win.DASH_FOCUS;
    return typeof DASH_FOCUS !== 'undefined' ? DASH_FOCUS : null;
  }

  async function loadRuntime(deps) {
    const hasCustomLoad = deps && typeof deps.load === 'function';
    const hasCustomCtors = deps && deps.Terminal && (hasCustomLoad || deps.Ghostty);
    if (hasCustomCtors) {
      return {
        load: hasCustomLoad ? deps.load : (path) => deps.Ghostty.load(path),
        Terminal: deps.Terminal,
        FitAddon: deps.FitAddon || null,
      };
    }
    const loader = deps && typeof deps.importModule === 'function' ? deps.importModule : () => import(MODULE_URL);
    const mod = await loader(MODULE_URL);
    const loadFn = hasCustomLoad ? deps.load : (path) => mod.Ghostty.load(path);
    return {
      load: loadFn,
      Terminal: (deps && deps.Terminal) || mod.Terminal,
      FitAddon: (deps && deps.FitAddon) || mod.FitAddon || null,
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
    // ghostty-web writes to WASM synchronously and defers only its callback to requestAnimationFrame,
    // which browsers throttle in hidden tabs; omit the callback while hidden so draining never stalls.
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
      cancelFrames(state.term, state.caf);
      if (state.hiddenPaused && state.inFlightEntry) {
        settleChunk(state, state.inFlightEntry);
      }
      if (!state.manualPaused) flushQueue(state);
      return;
    }
    if (!state.term.animationFrameId && typeof state.term.startRenderLoop === 'function') {
      state.term.startRenderLoop();
    }
    flushQueue(state);
  }

  function handleIncomingData(state, data) {
    if (state.disposed) return;
    if (state.inWrite || (!state.inPaste && isTermReplyData(data))) {
      notifySet(state.replyListeners, data);
      return;
    }
    notifySet(state.inputListeners, data);
  }

  function wireTerminal(state, term) {
    term.processTerminalResponses = function processTerminalResponses() {
      if (state.disposed || !this.wasmTerm || typeof this.wasmTerm.readResponse !== 'function') return;
      const resp = this.wasmTerm.readResponse();
      if (resp) notifySet(state.replyListeners, resp);
    };
    if (typeof term.paste === 'function') {
      const origPaste = term.paste;
      term.paste = function paste(text) {
        state.inPaste = true;
        try { return origPaste.call(this, text); } finally { state.inPaste = false; }
      };
    }
    if (typeof term.onData === 'function') {
      state.dataSub = term.onData((data) => handleIncomingData(state, data));
    }
  }

  function buildTermOptions(ghostty, dims, opts) {
    const allowed = opts && opts.terminalOptions;
    const base = allowed && typeof allowed === 'object' ? Object.assign({}, allowed) : {};
    // Force explicit ghostty instance, bounded scrollback, and clamped dimensions.
    base.ghostty = ghostty;
    base.scrollback = SCROLLBACK_LINES;
    base.cols = dims.cols;
    base.rows = dims.rows;
    return base;
  }

  function attachVisibility(state) {
    if (!state.doc || typeof state.doc.addEventListener !== 'function') return;
    state.hiddenPaused = state.doc.visibilityState === 'hidden';
    state.onVisibility = () => {
      state.hiddenPaused = state.doc.visibilityState === 'hidden';
      syncPause(state);
    };
    state.doc.addEventListener('visibilitychange', state.onVisibility);
  }

  function parseCssRgb(value) {
    if (typeof value !== 'string') return null;
    const s = value.trim();
    if (!s) return null;
    if (s.startsWith('#')) {
      let hex = s.slice(1);
      if (hex.length === 3) hex = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
      if (!/^[0-9a-fA-F]{6}$/.test(hex)) return null;
      const n = Number.parseInt(hex, 16);
      return { r: (n >> 16) & 255, g: (n >> 8) & 255, b: n & 255 };
    }
    const m = s.match(/^rgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)$/i);
    if (!m) return null;
    const r = Number(m[1]), g = Number(m[2]), b = Number(m[3]);
    if (r > 255 || g > 255 || b > 255) return null;
    return { r, g, b };
  }

  function sameRgb(r, g, b, target) {
    return Boolean(target) && r === target.r && g === target.g && b === target.b;
  }

  function remapCell(remap, cell) {
    if (!remap || !cell) return cell;
    const swapFg = remap.activeFg && remap.baseFg
      && !sameRgb(remap.activeFg.r, remap.activeFg.g, remap.activeFg.b, remap.baseFg)
      && sameRgb(cell.fg_r, cell.fg_g, cell.fg_b, remap.baseFg);
    const swapBg = remap.activeBg && remap.baseBg
      && !sameRgb(remap.activeBg.r, remap.activeBg.g, remap.activeBg.b, remap.baseBg)
      && sameRgb(cell.bg_r, cell.bg_g, cell.bg_b, remap.baseBg);
    if (!swapFg && !swapBg) return cell;
    return Object.assign({}, cell, {
      fg_r: swapFg ? remap.activeFg.r : cell.fg_r,
      fg_g: swapFg ? remap.activeFg.g : cell.fg_g,
      fg_b: swapFg ? remap.activeFg.b : cell.fg_b,
      bg_r: swapBg ? remap.activeBg.r : cell.bg_r,
      bg_g: swapBg ? remap.activeBg.g : cell.bg_g,
      bg_b: swapBg ? remap.activeBg.b : cell.bg_b,
    });
  }

  // Ghostty bakes mount fg/bg RGB directly into WASM cells and has no post-open setter or OSC 10/11
  // allocator, so remap default cell colors in the renderer to keep text and bg readable on toggle.
  function installThemeRemap(state, term, mountTheme) {
    const parsedFg = mountTheme && parseCssRgb(mountTheme.foreground);
    const parsedBg = mountTheme && parseCssRgb(mountTheme.background);
    const isZero = (c) => c && c.r === 0 && c.g === 0 && c.b === 0;
    const baseFg = (parsedFg && !isZero(parsedFg)) ? parsedFg : DEFAULT_WASM_FG;
    const baseBg = parsedBg || DEFAULT_WASM_BG;
    const remap = { baseFg, baseBg, activeFg: baseFg, activeBg: baseBg };
    state.themeRemap = remap;
    const renderer = term.renderer;
    if (!renderer) return;
    if (typeof renderer.renderCellBackground === 'function') {
      const origBg = renderer.renderCellBackground;
      renderer.renderCellBackground = function renderCellBackground(cell, col, row) {
        return origBg.call(this, remapCell(remap, cell), col, row);
      };
    }
    if (typeof renderer.renderCellText === 'function') {
      const origText = renderer.renderCellText;
      renderer.renderCellText = function renderCellText(cell, col, row) {
        return origText.call(this, remapCell(remap, cell), col, row);
      };
    }
  }

  function cleanupMount(state, term, fitAddon) {
    if (state.dataSub && typeof state.dataSub.dispose === 'function') state.dataSub.dispose();
    state.dataSub = null;
    if (fitAddon && typeof fitAddon.dispose === 'function') fitAddon.dispose();
    if (term && typeof term.dispose === 'function') term.dispose();
    if (state.onVisibility && state.doc && typeof state.doc.removeEventListener === 'function') {
      state.doc.removeEventListener('visibilitychange', state.onVisibility);
    }
    state.onVisibility = null;
    if (state.linkTarget && state.onLinkMouseDown && typeof state.linkTarget.removeEventListener === 'function') {
      state.linkTarget.removeEventListener('mousedown', state.onLinkMouseDown);
    }
    if (state.doc && typeof state.doc.removeEventListener === 'function') {
      if (state.onLinkMouseMove) state.doc.removeEventListener('mousemove', state.onLinkMouseMove);
      if (state.onLinkMouseUp) state.doc.removeEventListener('mouseup', state.onLinkMouseUp);
    }
    state.linkTarget = null;
    state.onLinkMouseDown = null;
    state.onLinkMouseMove = null;
    state.onLinkMouseUp = null;
    state.drag = { active: false, moved: false, x: 0, y: 0 };
    state.themeRemap = null;
    state.term = null;
    state.fitAddon = null;
    state.ghostty = null;
    state.container = null;
  }

  async function mountAdapter(state, el, opts) {
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    if (state.mounted) throw new Error('Terminal adapter is already mounted');
    if (!el) throw new TypeError('mount() requires a container element');
    state.maxMemoryBytes = resolveMaxMemory(opts);
    if (opts && typeof opts.onBackpressure === 'function') state.onBackpressure = opts.onBackpressure;
    const runtime = await loadRuntime(state.deps);
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    const ghostty = await runtime.load(WASM_URL);
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    checkMemory(ghostty, state.maxMemoryBytes);
    const dims = clampDims(opts && opts.cols, opts && opts.rows, DEFAULT_COLS, DEFAULT_ROWS);
    const termOpts = buildTermOptions(ghostty, dims, opts);
    const term = new runtime.Terminal(termOpts);
    let fitAddon = null;
    try {
      term.open(el);
      installSafeLinks(state, term, state.win, el);
      wireTerminal(state, term);
      installThemeRemap(state, term, termOpts.theme);
      if (runtime.FitAddon) {
        fitAddon = new runtime.FitAddon();
        if (typeof term.loadAddon === 'function') term.loadAddon(fitAddon);
        else if (typeof fitAddon.activate === 'function') fitAddon.activate(term);
      }
      state.ghostty = ghostty;
      state.term = term;
      state.fitAddon = fitAddon;
      state.container = el;
      state.cols = dims.cols;
      state.rows = dims.rows;
      state.mounted = true;
      attachVisibility(state);
      if (isRenderPaused(state)) cancelFrames(term, state.caf);
      return dims;
    } catch (err) {
      cleanupMount(state, term, fitAddon);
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

  function readInnerWidth(el, win) {
    if (!el || typeof el.clientWidth !== 'number' || !Number.isFinite(el.clientWidth) || el.clientWidth <= 0) {
      return null;
    }
    let padLeft = 0;
    let padRight = 0;
    if (win && typeof win.getComputedStyle === 'function') {
      const cs = win.getComputedStyle(el);
      if (cs && typeof cs.getPropertyValue === 'function') {
        padLeft = Number.parseFloat(cs.getPropertyValue('padding-left')) || 0;
        padRight = Number.parseFloat(cs.getPropertyValue('padding-right')) || 0;
      }
    }
    const inner = el.clientWidth - padLeft - padRight;
    return Number.isFinite(inner) ? Math.max(0, inner) : null;
  }

  function clampColsToContainer(state, cols) {
    const renderer = state.term && state.term.renderer;
    const metrics = renderer && typeof renderer.getMetrics === 'function' ? renderer.getMetrics() : null;
    const cellWidth = metrics && typeof metrics.width === 'number' && Number.isFinite(metrics.width) && metrics.width > 0
      ? metrics.width
      : 0;
    if (!cellWidth) return cols;
    const el = (state.term && state.term.element) || state.container;
    const innerWidth = readInnerWidth(el, state.win);
    if (innerWidth === null) return cols;
    // Leave a 1px subpixel/DPR safety margin so canvas CSS width stays inside the content box.
    const safeWidth = Math.max(0, innerWidth - 1);
    const maxCols = Math.max(MIN_COLS, Math.floor(safeWidth / cellWidth));
    return Math.min(cols, maxCols);
  }

  function fitAdapter(state) {
    if (state.disposed || !state.term || !state.fitAddon) return null;
    if (typeof state.fitAddon.proposeDimensions !== 'function') return null;
    const proposed = state.fitAddon.proposeDimensions();
    if (!proposed) return null;
    const cols = typeof proposed.cols === 'number' && Number.isFinite(proposed.cols)
      ? clampColsToContainer(state, proposed.cols)
      : proposed.cols;
    return resizeAdapter(state, cols, proposed.rows);
  }

  function pasteAdapter(state, text) {
    if (state.disposed || !state.mounted || !state.term || typeof state.term.paste !== 'function') return false;
    state.term.paste(text);
    return true;
  }

  function focusAdapter(state) {
    if (state.disposed || !state.term) return;
    const target = state.term.textarea || state.term.element || state.container;
    const helper = resolveFocus(state.deps, state.win);
    if (target && helper && typeof helper.focusQuiet === 'function') helper.focusQuiet(target);
  }

  function setThemeAdapter(state, theme) {
    if (state.disposed || !state.term || !theme || typeof theme !== 'object') return false;
    const renderer = state.term.renderer;
    if (!renderer || typeof renderer.setTheme !== 'function') return false;
    // Ghostty logs a warning instead of updating the renderer on options.theme writes after open().
    renderer.setTheme(Object.assign({}, theme));
    if (state.themeRemap) {
      const bgSrc = theme.background !== undefined ? theme.background : (renderer.theme && renderer.theme.background);
      const fgSrc = theme.foreground !== undefined ? theme.foreground : (renderer.theme && renderer.theme.foreground);
      const nextBg = parseCssRgb(bgSrc);
      const nextFg = parseCssRgb(fgSrc);
      if (nextBg) state.themeRemap.activeBg = nextBg;
      if (nextFg) state.themeRemap.activeFg = nextFg;
    }
    if (state.term.wasmTerm && typeof renderer.render === 'function') {
      renderer.render(state.term.wasmTerm, true, state.term.viewportY || 0, state.term, state.term.scrollbarOpacity);
    }
    return true;
  }

  function setFontSizeAdapter(state, size) {
    if (state.disposed || !state.term || !state.term.options) return false;
    if (typeof size !== 'number' || !Number.isFinite(size) || size <= 0) return false;
    if (state.term.options.fontSize === size) return false;
    state.term.options.fontSize = size;
    const renderer = state.term.renderer;
    if (renderer) {
      if (typeof renderer.setFontSize === 'function' && renderer.fontSize !== size) {
        renderer.setFontSize(size);
      }
      if (typeof renderer.remeasureFont === 'function') renderer.remeasureFont();
    }
    return true;
  }

  function remeasureFontAdapter(state) {
    if (state.disposed || !state.term) return false;
    const renderer = state.term.renderer;
    if (!renderer || typeof renderer.remeasureFont !== 'function') return false;
    renderer.remeasureFont();
    if (typeof state.term.handleFontChange === 'function') {
      state.term.handleFontChange();
    } else if (typeof renderer.resize === 'function') {
      renderer.resize(state.cols, state.rows);
      if (state.term.wasmTerm && typeof renderer.render === 'function') {
        renderer.render(state.term.wasmTerm, true, state.term.viewportY || 0, state.term, state.term.scrollbarOpacity);
      }
    }
    return true;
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
    resetOsc52(state.osc52);
    cancelFrames(state.term, state.caf);
    cleanupMount(state, state.term, state.fitAddon);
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
      caf: resolveCaf(deps, win),
      encode: deps && typeof deps.encode === 'function' ? deps.encode : null,
      onBackpressure: deps && typeof deps.onBackpressure === 'function' ? deps.onBackpressure : null,
      maxMemoryBytes: MAX_WASM_MEMORY_BYTES,
      ghostty: null, term: null, fitAddon: null, container: null, dataSub: null, onVisibility: null, themeRemap: null,
      linkTarget: null, onLinkMouseDown: null, onLinkMouseMove: null, onLinkMouseUp: null,
      drag: { active: false, moved: false, x: 0, y: 0 },
      mounted: false, disposed: false, manualPaused: false, hiddenPaused: false,
      backpressured: false, inFlightEntry: null, flushing: false, inWrite: false, inPaste: false,
      pendingBytes: 0, cols: DEFAULT_COLS, rows: DEFAULT_ROWS,
      osc52: createOsc52State(),
      queue: [], inputListeners: new Set(), replyListeners: new Set(),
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
      resize: (cols, rows) => resizeAdapter(state, cols, rows),
      fit: () => fitAdapter(state),
      setTheme: (theme) => setThemeAdapter(state, theme),
      setFontSize: (size) => setFontSizeAdapter(state, size),
      remeasureFont: () => remeasureFontAdapter(state),
      paste: (text) => pasteAdapter(state, text),
      focus: () => focusAdapter(state),
      focusQuiet: () => focusAdapter(state),
      pause: () => { state.manualPaused = true; syncPause(state); },
      resume: () => { state.manualPaused = false; syncPause(state); },
      dispose: () => disposeAdapter(state),
    };
  }

  window.CT_TERM = Object.freeze({
    createTermAdapter,
    MODULE_URL,
    WASM_URL,
    SCROLLBACK_LINES,
    CHUNK_BYTES,
    HIGH_WATER_BYTES,
    LOW_WATER_BYTES,
    MIN_COLS,
    MAX_COLS,
    MIN_ROWS,
    MAX_ROWS,
    MAX_WASM_MEMORY_BYTES,
    MAX_OSC52_BYTES,
  });
})();
