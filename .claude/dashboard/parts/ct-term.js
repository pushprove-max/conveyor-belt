// SPDX-License-Identifier: Apache-2.0
// xterm.js terminal adapter for the standalone /terminal page (#3754).
// Isolates vendored @xterm/xterm setup, safe single-click http(s)/file links with drag-select suppression,
// Shift+Enter (legacy/modifyOtherKeys/Kitty) handling, long-press touch selection, one-finger touch scrolling, title forwarding,
// bounded write-only OSC 52 copy (wrapped base64 + clipboard clear), hidden-tab write draining without stall,
// 16 KiB chunked writes with 256 KiB / 64 KiB credit backpressure, dimension clamping,
// DASH_FOCUS focusing, and user-input vs terminal-reply separation behind one testable seam.
// Loaded on /terminal only; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const SCROLLBACK_LINES = 10000;
  const MIN_COLS = 2;
  const MAX_COLS = 500;
  const MIN_ROWS = 1;
  const MAX_ROWS = 200;
  const DEFAULT_COLS = 80;
  const DEFAULT_ROWS = 24;
  const ESC = '\u001b';
  const LINK_WINDOW_FEATURES = 'noopener,noreferrer';
  // Matches vendored addon-web-links.js default regex with file: added so plain-text file:// URLs
  // (including inside Markdown parentheses) route through openSafeLink().
  const LINK_URL_REGEX = /(https?|HTTPS?|file|FILE):[/]{2}[^\s"'!*(){}|\\^<>`]*[^\s"':,.!?{}|\\^~[\]`()<>]/;
  const TERM_FILE_MAX_LINE = 10_000_000;
  const TOUCH_SCROLL_MAX_STEPS = 10;
  const PLAN_LINK_RE = /^\/\?repo=([^&#\s]+)&plan=([0-9a-f]{12})#plan\/(?:brief|decisions|draft|file)$/;
  const REPO_RE = /^[A-Za-z0-9._-]+$/; // a record's repo, as REPO in dashboard_server_base.py: the plan routes refuse any other
  const TERM_PREFS = window.CT_TERM_PREFS;
  const TERM_OSC52 = window.CT_TERM_OSC52;
  const MAX_OSC52_BYTES = TERM_OSC52.MAX_OSC52_BYTES;
  const TERM_QUEUE = window.CT_TERM_QUEUE;
  const CHUNK_BYTES = TERM_QUEUE.CHUNK_BYTES;
  const HIGH_WATER_BYTES = TERM_QUEUE.HIGH_WATER_BYTES;
  const LOW_WATER_BYTES = TERM_QUEUE.LOW_WATER_BYTES;
  const TERM_SEARCH = window.CT_TERM_SEARCH;
  const TERM_WEBGL = window.CT_TERM_WEBGL;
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

  function safeFileUrl(parsed, sessionId, sessionHost) {
    if (!sessionId) return null;
    const host = parsed.hostname.toLowerCase();
    const want = typeof sessionHost === 'string' ? sessionHost.trim().toLowerCase() : '';
    if (host && host !== 'localhost' && (!want || host !== want)) return null;
    let filePath;
    try { filePath = decodeURIComponent(parsed.pathname); } catch { return null; }
    if (!filePath.startsWith('/') || hasControlChar(filePath)) return null;
    const anchor = /^#L([1-9]\d*)(?:-L?([1-9]\d*))?$/.exec(parsed.hash);
    const line = anchor && (!anchor[2] || Number(anchor[2]) <= TERM_FILE_MAX_LINE) ? Number(anchor[1]) : null;
    return terminalFileUrl(sessionId, filePath, line);
  }

  function terminalFileUrl(sessionId, filePath, line) {
    if (!sessionId) return null;
    const base = `/api/terms/${encodeURIComponent(sessionId)}/file?path=${encodeURIComponent(filePath)}`;
    if (!Number.isInteger(line) || line < 1 || line > TERM_FILE_MAX_LINE) return base;
    return `${base}&line=${line}#L${line}`;
  }

  function safeLinkUrl(raw, state) {
    if (typeof raw !== 'string') return null;
    const trimmed = raw.trim();
    if (!trimmed || hasControlChar(trimmed)) return null;
    let parsed;
    try { parsed = new URL(trimmed); } catch { return null; }
    if (parsed.protocol === 'file:') return safeFileUrl(parsed, state.sessionId, state.sessionHost);
    if ((parsed.protocol !== 'http:' && parsed.protocol !== 'https:') || !parsed.hostname) return null;
    return parsed.href;
  }

  // The {href, repo, plan} of a Board plan address, as research-file and plan_url() in dashboard_server_plans.py write it:
  // relative, or absolute on this page's own origin. Null for any other text.
  function planLink(raw) {
    if (typeof raw !== 'string' || hasControlChar(raw)) return null;
    let href = raw.trim();
    const absolute = safeLinkUrl(href, {});
    if (absolute) {
      const parsed = new URL(absolute);
      if (parsed.origin !== window.location.origin || parsed.username || parsed.password) return null;
      href = parsed.pathname + parsed.search + parsed.hash;
    }
    const m = PLAN_LINK_RE.exec(href);
    if (!m) return null;
    let repo;
    try { repo = decodeURIComponent(m[1]); } catch { return null; }
    return REPO_RE.test(repo) ? { href, repo, plan: m[2] } : null;
  }

  function openSafeLink(state, ev, rawUri, filePath, line) {
    if (state.disposed || ev?.button > 0 || ev?.shiftKey) return;
    // Ignore xterm's own activation after dragging back onto a link.
    if (ev?.type === 'mouseup' && !ev.sourceCapabilities?.firesTouchEvents) return;
    if (state.term && typeof state.term.hasSelection === 'function' && state.term.hasSelection()) return;
    const safeHref = filePath ? terminalFileUrl(state.sessionId, filePath, line) : safeLinkUrl(rawUri, state);
    if (!safeHref) return;
    const page = state.win && state.win.DASH_TERM_PAGE;
    if (page && typeof page.openFromTerminal === 'function' && page.openFromTerminal(state.sessionId, safeHref, ev)) return;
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
      LigaturesAddon: resolveAddon(deps, win, 'LigaturesAddon'),
      ProgressAddon: resolveAddon(deps, win, 'ProgressAddon'),
      ProgramStatusAddon: resolveAddon(deps, win, 'ProgramStatusAddon'),
    };
  }

  function copyCurrentSelection(state) {
    const text = getSelectionAdapter(state);
    if (!text) return false;
    const paste = state.win.DASH_TERM_PASTE;
    const request = {};
    state.copyRequest = request;
    const failed = () => {
      if (state.disposed || request !== state.copyRequest) return;
      state.onNotice?.(paste.COPY_FAIL_NOTICE, true);
    };
    if (state.onCopySelection) {
      Promise.resolve(state.onCopySelection(text)).then((ok) => { if (ok === false) failed(); }, failed);
    } else if (state.win.navigator?.clipboard?.writeText) {
      Promise.resolve(state.win.navigator.clipboard.writeText(text)).catch(failed);
    } else failed();
    return true;
  }

  function normalizeProgress(raw) {
    if (!raw || typeof raw !== 'object') return null;
    const state = raw.state;
    if (!Number.isInteger(state) || state < 0 || state > 4) return null;
    if (state === 0) return { state: 0, value: 0 };
    return { state, value: clampInt(raw.value, 0, 100, 0) };
  }

  function notifySet(listeners, payload) {
    for (const cb of listeners) cb(payload);
  }

  function handleIncomingData(state, data) {
    if (state.disposed) return;
    const isUser = state.pendingUserInput || state.inPaste;
    state.pendingUserInput = false;
    if (isUser) {
      notifySet(state.inputListeners, data);
      return;
    }
    if (!TERM_QUEUE.shouldAllowReply(state)) return;
    notifySet(state.replyListeners, data);
  }

  function installCustomKeys(state, term) {
    if (typeof term.attachCustomKeyEventHandler !== 'function') return;
    const isMac = TERM_PREFS.isMacPlatform(state.win);
    term.attachCustomKeyEventHandler((ev) => {
      if (!ev || ev.type !== 'keydown') return true;
      if (ev.key === 'Enter' && ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey && !ev.isComposing) {
        if (typeof ev.preventDefault === 'function') ev.preventDefault();
        notifySet(state.inputListeners, TERM_PREFS.shiftEnterSequence(state));
        return false;
      }
      const stack = TERM_PREFS.activeKittyStack(state);
      const kittyFlags = stack.length > 0 ? stack[stack.length - 1] : 0;
      const chord = TERM_PREFS.editingKeySequence(ev, kittyFlags, isMac);
      if (chord) {
        if (typeof ev.preventDefault === 'function') ev.preventDefault();
        if (chord.type === 'input') notifySet(state.inputListeners, chord.data);
        else if (chord.type === 'scroll') {
          if (chord.to === 'top' && typeof term.scrollToTop === 'function') term.scrollToTop();
          else if (chord.to === 'bottom' && typeof term.scrollToBottom === 'function') term.scrollToBottom();
        } else if (chord.type === 'copy') copyCurrentSelection(state);
        return false;
      }
      if (state.onPasteShortcut) return state.onPasteShortcut(ev);
      return true;
    });
  }

  function trackDomListener(state, target, type, fn, opts) {
    if (!target || typeof target.addEventListener !== 'function') return;
    target.addEventListener(type, fn, opts);
    state.domListeners.push({ target, type, fn, opts });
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

  function readCursorMetrics(state) {
    const active = state.term?.buffer?.active;
    if (state.disposed || !active || typeof active.cursorY !== 'number' || typeof active.cursorX !== 'number') return null;
    const cell = readCellSize(state.term);
    return {
      col: active.cursorX,
      row: active.cursorY,
      cols: state.cols,
      rows: state.rows,
      cellWidth: cell ? cell.width : null,
      cellHeight: cell ? cell.height : null,
      viewportY: typeof active.viewportY === 'number' ? active.viewportY : 0,
      baseY: typeof active.baseY === 'number' ? active.baseY : 0,
    };
  }

  function clearTouchTimer(state) {
    if (state.touch.timer !== null) {
      state.win.clearTimeout(state.touch.timer);
      state.touch.timer = null;
    }
  }

  function readTouchMetrics(state) {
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
    return { rect, cell };
  }

  function touchCellFromMetrics(state, metrics, touch) {
    const { rect, cell } = metrics;
    const col = clampInt((touch.clientX - rect.left) / cell.width, 0, Math.max(0, state.cols - 1), 0);
    const screenRow = clampInt((touch.clientY - rect.top) / cell.height, 0, Math.max(0, state.rows - 1), 0);
    const term = state.term;
    const viewportY = (term && term.buffer && term.buffer.active && typeof term.buffer.active.viewportY === 'number')
      ? term.buffer.active.viewportY : 0;
    return { col, row: viewportY + screenRow, screenRow };
  }

  function touchCellAt(state, touch) {
    const metrics = readTouchMetrics(state);
    if (!metrics) return null;
    return touchCellFromMetrics(state, metrics, touch);
  }

  function encodeMouseWheel(state, button, col, screenRow) {
    if (state.sgrMouse) return `${ESC}[<${button};${col + 1};${screenRow + 1}M`;
    const cb = button + 32;
    const cx = col + 33;
    const cy = screenRow + 33;
    // Legacy X10/VT200 wheel travels as UTF-8 JSON userInput, so bytes > 127 would expand to two bytes.
    if (cb > 127 || cx > 127 || cy > 127) return '';
    return `${ESC}[M${String.fromCharCode(cb, cx, cy)}`;
  }

  function scrollByTouch(state, touch) {
    const term = state.term;
    if (!term) return;
    const metrics = readTouchMetrics(state);
    if (!metrics) return;
    const dy = touch.clientY - state.touch.lastScrollY;
    const stepH = metrics.cell.height;
    const rawSteps = Math.trunc(dy / stepH);
    if (rawSteps === 0) return;
    state.touch.lastScrollY += rawSteps * stepH;
    const steps = Math.min(TOUCH_SCROLL_MAX_STEPS, Math.abs(rawSteps));
    const scrollUp = rawSteps > 0;
    const mouseTracking = Boolean(term.modes && term.modes.mouseTrackingMode && term.modes.mouseTrackingMode !== 'none');
    if (mouseTracking) {
      const cell = touchCellFromMetrics(state, metrics, touch);
      const seq = encodeMouseWheel(state, scrollUp ? 64 : 65, cell.col, cell.screenRow);
      if (seq) {
        for (let i = 0; i < steps; i += 1) notifySet(state.inputListeners, seq);
        if (scrollUp && typeof state.deps.onMouseScrollUp === 'function') state.deps.onMouseScrollUp();
      }
    } else if (typeof term.scrollLines === 'function') {
      const delta = scrollUp ? -1 : 1;
      for (let i = 0; i < steps; i += 1) term.scrollLines(delta);
    }
  }

  function findTouchById(list, id) {
    if (!list) return null;
    for (let i = 0; i < list.length; i += 1) {
      if (list[i].identifier === id) return list[i];
    }
    return null;
  }

  function resetTouchState(state) {
    clearTouchTimer(state);
    state.touch.id = null;
    state.touch.active = false;
    state.touch.scrolling = false;
    state.touch.tapClear = false;
    state.touch.lastScrollY = 0;
  }

  function mountTouchSelection(state, term, el) {
    const touchSel = state.win && state.win.DASH_TERM_TOUCHSELECT;
    if (!touchSel || typeof touchSel.installTouchSelection !== 'function') {
      throw new Error('terminal-touchselect.js failed to load');
    }
    return touchSel.installTouchSelection(state, term, el, {
      readTouchMetrics,
      touchCellAt,
      scrollByTouch,
      clearTouchTimer,
      resetTouchState,
      findTouchById,
      trackDomListener,
      onLatest: () => notifySet(state.latestListeners),
      onExitCopyMode: () => state.deps.onExitCopyMode?.(),
      canCopyModeWrite: () => Boolean(state.deps.canWrite?.()),
    });
  }

  function wireTerminal(state, term) {
    TERM_PREFS.trackKeyboardModes(state, term);
    const osc52 = TERM_OSC52.installOsc52(term, state.win);
    state.osc52 = osc52;
    if (osc52) state.disposables.push(osc52);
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
    TERM_QUEUE.installWriteGenHook(state, term);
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
    installMouseSelection(state, term);
    for (const [hook, set] of [['onCursorMove', state.cursorListeners], ['onRender', state.cursorListeners], ['onWriteParsed', state.cursorListeners], ['onScroll', state.scrollListeners]]) {
      if (typeof term[hook] !== 'function') continue;
      const s = term[hook](() => { if (!state.disposed) notifySet(set); });
      if (s && typeof s.dispose === 'function') state.disposables.push(s);
    }
  }

  function installMouseSelection(state, term) {
    let held = null;
    let replay = null;
    if (typeof term.onSelectionChange === 'function') {
      const sub = term.onSelectionChange(() => {
        if (!held && !state.disposed && state.copyOnSelect) copyCurrentSelection(state);
      });
      if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
    }
    const screen = term._core.screenElement;
    trackDomListener(state, screen, 'mousedown', (ev) => {
      if (!state.copyOnSelect || ev === replay || ev.button !== 0 || ev.sourceCapabilities?.firesTouchEvents
        || ev.shiftKey || ev.altKey || ev.ctrlKey || ev.metaKey || term.modes.mouseTrackingMode === 'none') return;
      const start = touchCellAt(state, ev);
      if (!start) return;
      ev.stopImmediatePropagation();
      ev.preventDefault();
      held = { down: ev, start, dragging: false };
      term.clearSelection();
      focusAdapter(state);
    }, true);

    function follow(ev) {
      if (!held || (ev.type === 'mouseup' && ev.button !== 0)) return;
      const { down, start } = held;
      const cur = touchCellAt(state, ev);
      if (cur && (cur.col !== start.col || cur.screenRow !== start.screenRow)) held.dragging = true;
      if (ev.type === 'mouseup' && !held.dragging) {
        // Register xterm's release listener before the original mouseup bubbles.
        held = null;
        replay = new state.win.MouseEvent('mousedown', down);
        screen.dispatchEvent(replay);
        replay = null;
        return;
      }
      ev.stopImmediatePropagation();
      ev.preventDefault();
      if (held.dragging && cur) state.win.DASH_TERM_TOUCHSELECT.selectCellRange(term, state.cols, start, cur);
      if (ev.type === 'mouseup') {
        held = null;
        if (state.copyOnSelect) copyCurrentSelection(state);
      }
    }
    trackDomListener(state, state.doc, 'mousemove', follow, true);
    trackDomListener(state, state.doc, 'mouseup', follow, true);
    trackDomListener(state, state.win, 'blur', () => { held = null; });
  }

  function buildTermOptions(state, dims, opts, prefs, useLigatures, hasStoredBlink) {
    const allowed = opts && opts.terminalOptions;
    const base = allowed && typeof allowed === 'object' ? Object.assign({}, allowed) : {};
    base.cursorBlink = typeof base.cursorBlink === 'boolean' ? base.cursorBlink : true;
    base.scrollback = SCROLLBACK_LINES;
    base.macOptionClickForcesSelection = true;
    TERM_PREFS.applyPrefsToOptions(base, prefs, hasStoredBlink);
    base.cols = dims.cols;
    base.rows = dims.rows;
    if (useLigatures && typeof base.allowProposedApi !== 'boolean') {
      base.allowProposedApi = true;
    }
    base.linkHandler = {
      allowNonHttpProtocols: true,
      activate: (ev, uri) => openSafeLink(state, ev, uri),
    };
    return base;
  }

  function attachVisibility(state) {
    if (!state.doc || typeof state.doc.addEventListener !== 'function') return;
    state.hiddenPaused = state.doc.visibilityState === 'hidden';
    const onVisibility = () => {
      state.hiddenPaused = state.doc.visibilityState === 'hidden';
      TERM_QUEUE.syncPause(state);
      TERM_WEBGL.syncVisibility(state);
    };
    trackDomListener(state, state.doc, 'visibilitychange', onVisibility);
  }

  function disposeOne(obj) {
    if (obj && typeof obj.dispose === 'function') obj.dispose();
  }

  function cleanupMount(state, term, fitAddon, webLinksAddon, unicode11Addon, searchAddon, imageAddon, ligaturesAddon, progressAddon, programStatusAddon) {
    if (state.touchSelect) { state.touchSelect.dispose(); state.touchSelect = null; }
    resetTouchState(state);
    for (const item of state.domListeners.splice(0)) {
      if (item.target && typeof item.target.removeEventListener === 'function') {
        item.target.removeEventListener(item.type, item.fn, item.opts);
      }
    }
    for (const sub of state.disposables.splice(0)) disposeOne(sub);
    TERM_WEBGL.dispose(state);
    disposeOne(imageAddon);
    TERM_SEARCH.disposeSearchResults(state);
    if (searchAddon && typeof searchAddon.clearDecorations === 'function') searchAddon.clearDecorations();
    disposeOne(searchAddon);
    disposeOne(ligaturesAddon);
    disposeOne(programStatusAddon);
    disposeOne(unicode11Addon);
    disposeOne(progressAddon);
    disposeOne(webLinksAddon);
    disposeOne(fitAddon);
    disposeOne(term);
    state.term = null;
    state.fitAddon = null;
    state.webLinksAddon = null;
    state.unicode11Addon = null;
    state.searchAddon = null;
    state.imageAddon = null;
    state.ligaturesAddon = null;
    state.progressAddon = null;
    state.programStatusAddon = null;
    state.container = null;
    state.osc52 = null;
    state.mainKittyStack.length = 0;
    state.altKittyStack.length = 0;
    state.altScreen = false;
    state.sgrMouse = false;
    state.modifyOtherKeys = 0;
    state.pendingUserInput = false;
  }

  function loadAddon(term, addon) {
    if (typeof term.loadAddon === 'function') term.loadAddon(addon);
    else if (typeof addon.activate === 'function') addon.activate(term);
  }

  function tryLoadLigatures(term, LigaturesAddon) {
    let addon = null;
    try {
      addon = new LigaturesAddon();
      loadAddon(term, addon);
      return addon;
    } catch {
      if (addon && typeof addon.dispose === 'function') {
        try { addon.dispose(); } catch { /* ignore cleanup failure from rejected addon */ }
      }
      return null;
    }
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

  function attachProgressAddon(state, term, ProgressAddon) {
    if (!ProgressAddon) return null;
    const progressAddon = new ProgressAddon();
    loadAddon(term, progressAddon);
    if (typeof progressAddon.onChange === 'function') {
      const sub = progressAddon.onChange((raw) => {
        if (state.disposed) return;
        const next = normalizeProgress(raw);
        if (next) notifySet(state.progressListeners, next);
      });
      if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
    }
    return progressAddon;
  }

  function mountProgramStatusAddon(state, term, ProgramStatusAddon) {
    if (!ProgramStatusAddon) return null;
    const statusApi = state.win && state.win.CT_TERM_STATUS;
    if (!statusApi || typeof statusApi.normalizeProgramStatus !== 'function') {
      throw new Error('ct-term-status.js failed to load');
    }
    const addon = new ProgramStatusAddon();
    let sub = null;
    let count = 0;
    try {
      if (typeof addon.onChange === 'function') {
        sub = addon.onChange((records) => {
          if (state.disposed) return;
          const status = statusApi.normalizeProgramStatus(records, clampInt);
          // A report adds or replaces a record. Fewer records: some were removed, and the newest that is left is an old one.
          if (status && records.length < count) status.removed = true;
          count = records?.length || 0;
          notifySet(state.programStatusListeners, status);
        });
      }
      loadAddon(term, addon);
      if (sub && typeof sub.dispose === 'function') state.disposables.push(sub);
      return addon;
    } catch (err) {
      disposeOne(sub);
      disposeOne(addon);
      throw err;
    }
  }

  function loadAddons(state, term, runtime, addons, useLigatures) {
    if (runtime.Unicode11Addon) {
      addons.unicode11Addon = new runtime.Unicode11Addon();
      loadAddon(term, addons.unicode11Addon);
      term.unicode.activeVersion = '11';
    }
    addons.programStatusAddon = mountProgramStatusAddon(state, term, runtime.ProgramStatusAddon);
    if (runtime.WebLinksAddon) {
      addons.webLinksAddon = new runtime.WebLinksAddon((ev, uri) => openSafeLink(state, ev, uri), { urlRegex: LINK_URL_REGEX });
      loadAddon(term, addons.webLinksAddon);
    }
    if (runtime.FitAddon) {
      addons.fitAddon = new runtime.FitAddon();
      loadAddon(term, addons.fitAddon);
    }
    addons.progressAddon = attachProgressAddon(state, term, runtime.ProgressAddon);
    if (useLigatures) {
      addons.ligaturesAddon = tryLoadLigatures(term, runtime.LigaturesAddon);
    }
    if (runtime.SearchAddon) {
      addons.searchAddon = new runtime.SearchAddon();
      loadAddon(term, addons.searchAddon);
      state.searchAddon = addons.searchAddon;
      TERM_SEARCH.attachSearchResults(state);
    }
    addons.imageAddon = loadImageAddon(runtime, term);
  }
  async function mountAdapter(state, el, opts) {
    if (state.disposed) throw new Error('Terminal adapter has been disposed');
    if (state.mounted) throw new Error('Terminal adapter is already mounted');
    if (!el) throw new TypeError('mount() requires a container element');
    if (opts && typeof opts.onBackpressure === 'function') state.onBackpressure = opts.onBackpressure;
    const runtime = loadRuntime(state.deps, state.win);
    const dims = clampDims(opts && opts.cols, opts && opts.rows, DEFAULT_COLS, DEFAULT_ROWS);
    const { prefs, hasCursorBlink } = TERM_PREFS.readPrefsWithMeta(state.win);
    state.LigaturesAddon = runtime.LigaturesAddon;
    state.copyOnSelect = prefs.copyOnSelect;
    state.contrast = prefs.contrast;
    const useLigatures = prefs.ligatures && typeof runtime.LigaturesAddon === 'function';
    const termOpts = buildTermOptions(state, dims, opts, prefs, useLigatures, hasCursorBlink);
    if (runtime.Unicode11Addon || runtime.SearchAddon) termOpts.allowProposedApi = true;
    const term = new runtime.Terminal(termOpts);
    const addons = { fitAddon: null, webLinksAddon: null, unicode11Addon: null, searchAddon: null, imageAddon: null, ligaturesAddon: null, progressAddon: null, programStatusAddon: null };
    try {
      term.open(el);
      wireTerminal(state, term);
      state.touchSelect = mountTouchSelection(state, term, el);
      loadAddons(state, term, runtime, addons, useLigatures);
      window.CT_TERM_LINKS.install(state, term, trackDomListener, openSafeLink, focusAdapter, safeLinkUrl, terminalFileUrl, LINK_URL_REGEX);
      state.term = term;
      attachVisibility(state);
      TERM_WEBGL.init(state, runtime.WebglAddon, opts, { loadAddon, disposeOne });
      trackDomListener(state, term.textarea, 'blur', () => { if (!state.disposed) notifySet(state.blurListeners); });
      if (term.textarea) applyTextareaAutofillOff(term.textarea);
      if (opts && typeof opts.inputMode === 'string') applyInputMode(state, opts.inputMode);
      Object.assign(state, addons, { container: el, cols: dims.cols, rows: dims.rows, mounted: true });
      if (state.osc52) state.osc52.suppress();
      TERM_PREFS.applyLigatureFont(state, prefs.ligatures);
      return dims;
    } catch (err) {
      cleanupMount(state, term, addons.fitAddon, addons.webLinksAddon, addons.unicode11Addon, addons.searchAddon, addons.imageAddon, addons.ligaturesAddon, addons.progressAddon, addons.programStatusAddon);
      throw err;
    }
  }

  function resizeAdapter(state, cols, rows) {
    if (state.disposed || !state.term) return null;
    if (typeof cols !== 'number' || !Number.isFinite(cols) || typeof rows !== 'number' || !Number.isFinite(rows)) {
      return { cols: state.cols, rows: state.rows };
    }
    const dims = clampDims(cols, rows, state.cols, state.rows);
    const colsChanged = dims.cols !== state.cols;
    const sizeChanged = colsChanged || dims.rows !== state.rows;
    const prevRows = state.rows;
    state.cols = dims.cols;
    state.rows = dims.rows;
    if (sizeChanged && state.touchSelect) {
      state.touchSelect.resize(colsChanged, prevRows, () => state.term.resize(dims.cols, dims.rows));
    } else {
      state.term.resize(dims.cols, dims.rows);
    }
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

  function applyTextareaAutofillOff(ta) {
    ta.setAttribute('autocomplete', 'off');
    ta.setAttribute('autocorrect', 'off');
    ta.setAttribute('autocapitalize', 'off');
    ta.setAttribute('spellcheck', 'false');
    ta.setAttribute('data-1p-ignore', 'true');
    ta.setAttribute('data-lpignore', 'true');
    ta.setAttribute('data-bwignore', 'true');
    ta.setAttribute('data-form-type', 'other');
  }

  function applyInputMode(state, mode) {
    if (state.disposed || !state.term || !state.term.textarea) return false;
    const next = typeof mode === 'string' ? mode : '';
    if (next !== '' && next !== 'none' && next !== 'text') return false;
    const ta = state.term.textarea;
    const locked = next === 'none';
    const attrSame = next ? ta.getAttribute('inputmode') === next : !ta.hasAttribute('inputmode');
    const changed = state.inputMode !== next || !attrSame || ta.readOnly !== locked || ta.disabled !== locked;
    state.inputMode = next;
    if (!changed) return false;
    ta.disabled = locked;
    ta.readOnly = locked;
    if (next) ta.setAttribute('inputmode', next);
    else ta.removeAttribute('inputmode');
    if (locked) blurAdapter(state);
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
    if (state.disposed || !state.term || state.inputMode === 'none') return;
    const target = state.term.textarea || state.term.element || state.container;
    const helper = resolveFocus(state.deps, state.win);
    if (target && helper && typeof helper.focusQuiet === 'function') helper.focusQuiet(target);
  }

  function setThemeAdapter(state, theme) {
    if (state.disposed || !state.term || !state.term.options || !theme || typeof theme !== 'object') return false;
    const next = Object.assign({}, theme);
    state.term.options.theme = next;
    state.term.options.minimumContrastRatio = TERM_PREFS.contrastRatioFor(state.contrast, next.background);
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
    state.inFlightEntries.clear();
    for (const s of [state.inputListeners, state.replyListeners, state.titleListeners, state.progressListeners, state.programStatusListeners, state.blurListeners, state.searchResultListeners, state.cursorListeners, state.scrollListeners, state.latestListeners]) s.clear();
    cleanupMount(state, state.term, state.fitAddon, state.webLinksAddon, state.unicode11Addon, state.searchAddon, state.imageAddon, state.ligaturesAddon, state.progressAddon, state.programStatusAddon);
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
      sessionId: deps && typeof deps.sessionId === 'string' ? deps.sessionId : '',
      sessionHost: deps && typeof deps.sessionHost === 'string' ? deps.sessionHost : '',
      encode: deps && typeof deps.encode === 'function' ? deps.encode : null,
      onBackpressure: deps && typeof deps.onBackpressure === 'function' ? deps.onBackpressure : null,
      onPasteShortcut: deps && typeof deps.onPasteShortcut === 'function' ? deps.onPasteShortcut : null,
      onCopySelection: deps && typeof deps.onCopySelection === 'function' ? deps.onCopySelection : null,
      onNotice: deps && typeof deps.onNotice === 'function' ? deps.onNotice : null,
      term: null, fitAddon: null, webLinksAddon: null, unicode11Addon: null,
      webglAddon: null, webglLossSub: null, webglCtor: null, webglHelpers: null,
      webglEnabled: false, webglDisabled: false, webglRetried: false,
      webglIdleTimer: null, webglRetryTimer: null, webglLastUsed: 0, paneVisible: true, surfaceHidden: false,
      searchAddon: null, searchResultsSub: null, imageAddon: null, ligaturesAddon: null, LigaturesAddon: null, progressAddon: null, programStatusAddon: null, container: null, copyOnSelect: false, contrast: TERM_PREFS.DEFAULT_PREFS.contrast, getLinkAtEvent: null,
      mounted: false, disposed: false, manualPaused: false, hiddenPaused: false,
      backpressured: false, inFlightEntries: new Set(), flushing: false, inWrite: false, inPaste: false,
      writeGen: 0, activeWrite: null, chunkMeta: new WeakMap(),
      pendingUserInput: false, inputMode: '', followPaused: false, copyMode: false,
      pendingBytes: 0, cols: DEFAULT_COLS, rows: DEFAULT_ROWS,
      osc52: null, mainKittyStack: [], altKittyStack: [], altScreen: false, sgrMouse: false, modifyOtherKeys: 0,
      touch: { timer: null, id: null, active: false, scrolling: false, tapClear: false, startX: 0, startY: 0, lastScrollY: 0 },
      touchSelect: null,
      queue: [], disposables: [], domListeners: [],
      inputListeners: new Set(), replyListeners: new Set(), titleListeners: new Set(), progressListeners: new Set(), programStatusListeners: new Set(), blurListeners: new Set(), searchResultListeners: new Set(),
      cursorListeners: new Set(), scrollListeners: new Set(), latestListeners: new Set(),
    };
  }

  function createTermAdapter(deps) {
    const state = createInitialState(deps);
    return {
      mount: (el, opts) => mountAdapter(state, el, opts),
      get renderer() { return state.webglAddon ? 'webgl' : 'dom'; },
      write: (bytes, onDone, opts) => {
        if (state.disposed) return false;
        if (!state.mounted || !state.term) throw new Error('Terminal adapter is not mounted');
        TERM_QUEUE.enqueueChunks(state, normalizeBytes(bytes, state.win, state.encode), onDone, opts);
        TERM_QUEUE.flushQueue(state);
        return !state.backpressured;
      },
      onUserInput: (cb) => addListener(state, state.inputListeners, cb),
      onTermReply: (cb) => addListener(state, state.replyListeners, cb),
      onTitleChange: (cb) => addListener(state, state.titleListeners, cb),
      onProgressChange: (cb) => addListener(state, state.progressListeners, cb),
      onProgramStatusChange: (cb) => addListener(state, state.programStatusListeners, cb),
      onBlur: (cb) => addListener(state, state.blurListeners, cb),
      onCursorChange: (cb) => addListener(state, state.cursorListeners, cb),
      onScroll: (cb) => addListener(state, state.scrollListeners, cb),
      onLatest: (cb) => addListener(state, state.latestListeners, cb),
      getCursorMetrics: () => readCursorMetrics(state),
      scrollToBottom: () => { if (!state.disposed && state.term?.scrollToBottom) state.term.scrollToBottom(); },
      setFollowPaused: (paused) => { state.followPaused = Boolean(paused); state.touchSelect?.syncLatest?.(); },
      setCopyMode: (on) => { state.copyMode = Boolean(on); state.touchSelect?.syncLatest?.(); },
      resize: (cols, rows) => resizeAdapter(state, cols, rows),
      refresh: () => { if (!state.disposed && state.term?.refresh) state.term.refresh(0, Math.max(0, state.rows - 1)); },
      fit: () => fitAdapter(state),
      setTheme: (theme) => setThemeAdapter(state, theme),
      setFontSize: (size) => setFontSizeAdapter(state, size),
      setInputMode: (mode) => applyInputMode(state, mode),
      setVisible: (visible) => TERM_WEBGL.setVisible(state, visible),
      setSurfaceHidden: (hidden) => {
        TERM_WEBGL.setSurfaceHidden(state, hidden);
        TERM_QUEUE.syncPause(state);
      },
      remeasureFont: () => remeasureFontAdapter(state),
      paste: (text) => pasteAdapter(state, text),
      getSelection: () => getSelectionAdapter(state),
      clearTouchSelection: () => (state.touchSelect ? state.touchSelect.clear() : false),
      preserveTouchSelection: (fn) => (state.touchSelect ? state.touchSelect.preserve(fn) : fn()),
      findNext: (query, opts) => TERM_SEARCH.runSearch(state, 'findNext', query, opts),
      findPrevious: (query, opts) => TERM_SEARCH.runSearch(state, 'findPrevious', query, opts),
      clearSearch: () => TERM_SEARCH.clearSearchAdapter(state),
      onSearchResults: (cb) => addListener(state, state.searchResultListeners, cb),
      applyPrefs: (prefs) => TERM_PREFS.applyPrefsLive(state, prefs, { tryLoadLigatures, disposeOne }),
      selectAll: () => { if (!state.disposed && state.term?.selectAll) state.term.selectAll(); },
      getRecentContext: (maxRows) => (state.disposed || !state.term ? '' : TERM_PREFS.getRecentContext(state.term, maxRows)),
      clearScrollback: () => { if (!state.disposed && state.term?.clear) state.term.clear(); },
      resetTerminalModes: () => TERM_PREFS.resetTerminalModes(state),
      getLinkAtEvent: (ev) => (state.getLinkAtEvent ? state.getLinkAtEvent(ev) : null),
      beginAttach: () => TERM_QUEUE.beginAttach(state),
      focus: () => focusAdapter(state),
      focusQuiet: () => focusAdapter(state),
      blur: () => blurAdapter(state),
      pause: () => { state.manualPaused = true; TERM_QUEUE.syncPause(state); },
      resume: () => { state.manualPaused = false; TERM_QUEUE.syncPause(state); },
      dispose: () => disposeAdapter(state),
    };
  }

  window.CT_TERM = Object.freeze({
    createTermAdapter,
    terminalFileUrl,
    safeLinkUrl,
    planLink,
    hasControlChar,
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
