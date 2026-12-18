// SPDX-License-Identifier: Apache-2.0
// Async Ghostty terminal adapter for the standalone /terminal page (#3707).
// Isolates ghostty-web WASM loading, memory caps, safe http(s) link providers, hidden-tab rAF pause,
// 16 KiB chunked writes with 256 KiB / 64 KiB credit backpressure, dimension clamping,
// DASH_FOCUS focusing, and user-input vs terminal-reply separation behind one testable seam.
// Lazy-loaded by /terminal only; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const MODULE_URL = '/vendor/ghostty/ghostty-web.js';
  const WASM_URL = '/vendor/ghostty/ghostty-vt.wasm';
  const SCROLLBACK_LINES = 2000;
  const CHUNK_BYTES = 16 * 1024;
  const HIGH_WATER_BYTES = 256 * 1024;
  const LOW_WATER_BYTES = 64 * 1024;
  const MIN_COLS = 2;
  const MAX_COLS = 500;
  const MIN_ROWS = 1;
  const MAX_ROWS = 200;
  const DEFAULT_COLS = 80;
  const DEFAULT_ROWS = 24;
  // ghostty-vt.wasm ships with min=19 pages and no WASM max_pages limit, so enforce a hard cap here.
  const MAX_WASM_MEMORY_BYTES = 64 * 1024 * 1024;
  const ESC = '\u001b';
  const REPLY_BODY_RE = /^(?:\?[\d;]*c|>[\d;]*c|\d+;\d+R|[03]n)$/;
  const LINK_WINDOW_FEATURES = 'noopener,noreferrer';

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

  function wrapLinkProvider(term, provider, win) {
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
              if (!ev || !(ev.ctrlKey || ev.metaKey)) return;
              if (win && typeof win.open === 'function') {
                win.open(safeHref, '_blank', LINK_WINDOW_FEATURES);
              }
            },
          });
        }
        callback(safe.length > 0 ? safe : undefined);
      });
    };
  }

  function installSafeLinks(term, win) {
    const ld = term && term.linkDetector;
    if (!ld) return;
    for (const provider of ld.providers) {
      wrapLinkProvider(term, provider, win);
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

  function isPaused(state) {
    return state.manualPaused || state.hiddenPaused;
  }

  function tripFailure(state, err) {
    state.failed = err;
    state.queue.length = 0;
    state.pendingBytes = 0;
    state.inFlight = false;
    emitBackpressure(state, false);
    if (typeof state.onError === 'function') state.onError(err);
    else throw err;
  }

  function settleChunk(state, entry) {
    if (entry.settled || state.disposed) return;
    entry.settled = true;
    state.inFlight = false;
    state.pendingBytes = Math.max(0, state.pendingBytes - entry.chunk.byteLength);
    if (state.backpressured && state.pendingBytes <= LOW_WATER_BYTES) {
      emitBackpressure(state, false);
    }
    if (entry.onDone) entry.onDone();
  }

  function dispatchOneChunk(state) {
    const entry = state.queue.shift();
    if (!entry) return false;
    try {
      checkMemory(state.ghostty, state.maxMemoryBytes);
    } catch (err) {
      tripFailure(state, err);
      return false;
    }
    let syncDone = false;
    state.inFlight = true;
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
      state.inFlight = false;
      throw err;
    } finally {
      state.inWrite = false;
    }
    if (syncDone) settleChunk(state, entry);
    return true;
  }

  function flushQueue(state) {
    if (state.flushing || state.disposed || state.failed || !state.term) return;
    state.flushing = true;
    try {
      while (!isPaused(state) && !state.inFlight && state.queue.length > 0 && !state.failed && !state.disposed) {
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
    if (isPaused(state)) {
      cancelFrames(state.term, state.caf);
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

  function cleanupMount(state, term, fitAddon) {
    if (state.dataSub && typeof state.dataSub.dispose === 'function') state.dataSub.dispose();
    state.dataSub = null;
    if (fitAddon && typeof fitAddon.dispose === 'function') fitAddon.dispose();
    if (term && typeof term.dispose === 'function') term.dispose();
    if (state.onVisibility && state.doc && typeof state.doc.removeEventListener === 'function') {
      state.doc.removeEventListener('visibilitychange', state.onVisibility);
    }
    state.onVisibility = null;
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
    if (opts && typeof opts.onError === 'function') state.onError = opts.onError;
    const runtime = await loadRuntime(state.deps);
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    const ghostty = await runtime.load(WASM_URL);
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    checkMemory(ghostty, state.maxMemoryBytes);
    const dims = clampDims(opts && opts.cols, opts && opts.rows, DEFAULT_COLS, DEFAULT_ROWS);
    const term = new runtime.Terminal(buildTermOptions(ghostty, dims, opts));
    let fitAddon = null;
    try {
      term.open(el);
      installSafeLinks(term, state.win);
      wireTerminal(state, term);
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
      if (isPaused(state)) cancelFrames(term, state.caf);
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
    try {
      checkMemory(state.ghostty, state.maxMemoryBytes);
    } catch (err) {
      tripFailure(state, err);
      throw err;
    }
    return dims;
  }

  function fitAdapter(state) {
    if (state.disposed || !state.term || !state.fitAddon) return null;
    if (typeof state.fitAddon.proposeDimensions !== 'function') return null;
    const proposed = state.fitAddon.proposeDimensions();
    if (!proposed) return null;
    return resizeAdapter(state, proposed.cols, proposed.rows);
  }

  function pasteAdapter(state, text) {
    if (state.disposed || !state.mounted || !state.term || typeof state.term.paste !== 'function') return false;
    state.term.paste(typeof text === 'string' ? text : String(text));
    return true;
  }

  function focusAdapter(state) {
    if (state.disposed || !state.term) return;
    const target = state.term.textarea || state.term.element || state.container;
    const helper = resolveFocus(state.deps, state.win);
    if (target && helper && typeof helper.focusQuiet === 'function') helper.focusQuiet(target);
  }

  function disposeAdapter(state) {
    if (state.disposed) return;
    state.disposed = true;
    state.mounted = false;
    state.queue.length = 0;
    state.pendingBytes = 0;
    state.inFlight = false;
    state.inputListeners.clear();
    state.replyListeners.clear();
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
      onError: deps && typeof deps.onError === 'function' ? deps.onError : null,
      maxMemoryBytes: MAX_WASM_MEMORY_BYTES,
      ghostty: null, term: null, fitAddon: null, container: null, dataSub: null, onVisibility: null,
      mounted: false, disposed: false, failed: null, manualPaused: false, hiddenPaused: false,
      backpressured: false, inFlight: false, flushing: false, inWrite: false, inPaste: false,
      pendingBytes: 0, cols: DEFAULT_COLS, rows: DEFAULT_ROWS,
      queue: [], inputListeners: new Set(), replyListeners: new Set(),
    };
  }

  function createTermAdapter(deps) {
    const state = createInitialState(deps);
    return {
      mount: (el, opts) => mountAdapter(state, el, opts),
      write: (bytes, onDone) => {
        if (state.disposed) return false;
        if (state.failed) {
          if (typeof state.onError !== 'function') throw state.failed;
          return false;
        }
        if (!state.mounted || !state.term) throw new Error('Terminal adapter is not mounted');
        enqueueChunks(state, normalizeBytes(bytes, state.win, state.encode), onDone);
        flushQueue(state);
        return !state.backpressured && !state.failed;
      },
      onUserInput: (cb) => addListener(state, state.inputListeners, cb),
      onTermReply: (cb) => addListener(state, state.replyListeners, cb),
      resize: (cols, rows) => resizeAdapter(state, cols, rows),
      fit: () => fitAdapter(state),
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
  });
})();
