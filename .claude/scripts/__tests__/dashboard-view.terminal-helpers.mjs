// SPDX-License-Identifier: Apache-2.0
// Shared jsdom fixtures for /terminal view tests (dashboard-view.terminal*.test.mjs).
import { JSDOM, requestInterceptor } from 'jsdom';
import { read, settle } from './dashboard-view.helpers.mjs';

export function makeFakeWsClass(sockets) {
  return class FakeWebSocket extends EventTarget {
    constructor(url, protocols) {
      super();
      this.url = url;
      this.protocols = protocols;
      this.binaryType = '';
      this.readyState = 0;
      this.sent = [];
      sockets.push(this);
    }
    send(data) { this.sent.push(data); }
    close(code = 1000, reason = '') {
      if (this.readyState === 3) return;
      this.readyState = 3;
      const ev = new Event('close');
      ev.code = code;
      ev.reason = reason;
      this.dispatchEvent(ev);
    }
    open() {
      this.readyState = 1;
      this.dispatchEvent(new Event('open'));
    }
    receive(data) {
      this.dispatchEvent(new MessageEvent('message', { data }));
    }
  };
}

export function makeFakeTermAdapter(adapters) {
  return {
    MAX_SEARCH_LEN: 500,
    planLink: () => null, // Chat asks this of each code span; loadLinksHelper() brings the real one
    createTermAdapter(deps) {
      const inputCbs = new Set();
      const replyCbs = new Set();
      const titleCbs = new Set();
      const progressCbs = new Set();
      const programStatusCbs = new Set();
      const blurCbs = new Set();
      const cursorCbs = new Set();
      const scrollCbs = new Set();
      const latestCbs = new Set();
      const searchResultCbs = new Set();
      const textarea = { kind: 'term-textarea', focus() {} };
      const rec = {
        textarea,
        el: null,
        mountOpts: null,
        onPasteShortcut: deps && typeof deps.onPasteShortcut === 'function' ? deps.onPasteShortcut : null,
        inputMode: '',
        setInputModeCalls: [],
        blurCalls: 0,
        themeCalls: [],
        fontSizeCalls: [],
        remeasureFontCalls: 0,
        fontCalls: [],
        writes: [],
        pasteCalls: [],
        selectedText: '',
        getSelectionCalls: 0,
        findCalls: [],
        findResult: true,
        clearSearchCalls: 0,
        prefsCalls: [],
        selectAllCalls: 0,
        clearScrollbackCalls: 0,
        resetModesCalls: 0,
        recentContext: '',
        linkAtEvent: null,
        bracketedPaste: true,
        fitCalls: 0,
        focusCalls: 0,
        refreshCalls: 0,
        scrollToBottomCalls: 0,
        followPaused: false,
        cellWidth: null,
        cellHeight: null,
        cursor: { col: 0, row: 0, viewportY: 0, baseY: 0 },
        disposed: false,
        dims: { cols: 80, rows: 24 },
        emitInput: (data) => { for (const cb of inputCbs) cb(data); },
        emitReply: (data) => { for (const cb of replyCbs) cb(data); },
        emitTitle: (title) => { for (const cb of titleCbs) cb(title); },
        emitProgress: (state) => { for (const cb of progressCbs) cb(state); },
        emitProgramStatus: (status) => { for (const cb of programStatusCbs) cb(status); },
        emitBlur: () => { for (const cb of [...blurCbs]) cb(); },
        emitCursorChange: () => { for (const cb of [...cursorCbs]) cb(); },
        emitScroll: () => { for (const cb of [...scrollCbs]) cb(); },
        emitLatest: () => { for (const cb of [...latestCbs]) cb(); },
        emitSearchResults: (ev) => { for (const cb of [...searchResultCbs]) cb(ev); },
        get blurListeners() { return blurCbs.size; },
        get cursorListeners() { return cursorCbs.size; },
        get scrollListeners() { return scrollCbs.size; },
        get latestListeners() { return latestCbs.size; },
        get searchResultListeners() { return searchResultCbs.size; },
      };
      const adapter = {
        renderer: 'dom',
        async mount(el, opts) {
          rec.el = el;
          rec.mountOpts = opts || null;
          if (opts && typeof opts.inputMode === 'string') rec.inputMode = opts.inputMode;
          return { ...rec.dims };
        },
        setInputMode(mode) {
          const next = mode === 'none' || mode === 'text' ? mode : '';
          rec.setInputModeCalls.push(next);
          if (rec.inputMode === next) return false;
          rec.inputMode = next;
          return true;
        },
        blur() {
          rec.blurCalls += 1;
          return true;
        },
        setTheme(theme) {
          rec.themeCalls.push(theme);
        },
        setFontSize(size) {
          rec.fontSizeCalls.push(size);
          rec.fontCalls.push('setFontSize');
        },
        remeasureFont() {
          rec.remeasureFontCalls += 1;
          rec.fontCalls.push('remeasureFont');
          return true;
        },
        write(bytes, onDone) {
          rec.writes.push(new TextDecoder().decode(bytes));
          if (typeof onDone === 'function') onDone();
          return true;
        },
        onUserInput(cb) { inputCbs.add(cb); return () => inputCbs.delete(cb); },
        onTermReply(cb) { replyCbs.add(cb); return () => replyCbs.delete(cb); },
        onTitleChange(cb) { titleCbs.add(cb); return () => titleCbs.delete(cb); },
        onProgressChange(cb) { progressCbs.add(cb); return () => progressCbs.delete(cb); },
        onProgramStatusChange(cb) { programStatusCbs.add(cb); return () => programStatusCbs.delete(cb); },
        onBlur(cb) { blurCbs.add(cb); return () => blurCbs.delete(cb); },
        onCursorChange(cb) { cursorCbs.add(cb); return () => cursorCbs.delete(cb); },
        onScroll(cb) { scrollCbs.add(cb); return () => scrollCbs.delete(cb); },
        onLatest(cb) { latestCbs.add(cb); return () => latestCbs.delete(cb); },
        getCursorMetrics() {
          return {
            col: rec.cursor.col,
            row: rec.cursor.row,
            cols: rec.dims.cols,
            rows: rec.dims.rows,
            cellWidth: rec.cellWidth,
            cellHeight: rec.cellHeight,
            viewportY: rec.cursor.viewportY,
            baseY: rec.cursor.baseY,
          };
        },
        scrollToBottom() {
          rec.scrollToBottomCalls += 1;
          rec.cursor.viewportY = rec.cursor.baseY;
        },
        setFollowPaused(paused) { rec.followPaused = Boolean(paused); },
        refresh() { rec.refreshCalls += 1; },
        resize(cols, rows) { rec.dims = { cols, rows }; return { cols, rows }; },
        fit() { rec.fitCalls += 1; rec.fontCalls.push('fit'); return { cols: 120, rows: 36 }; },
        paste(text) {
          rec.pasteCalls.push(text);
          rec.emitInput(rec.bracketedPaste ? `\x1b[200~${text}\x1b[201~` : text);
          return true;
        },
        getSelection() { rec.getSelectionCalls += 1; return rec.selectedText; },
        findNext(query, opts) {
          rec.findCalls.push({ dir: 'next', query, opts: opts ? { ...opts } : undefined });
          return typeof rec.findResult === 'function' ? Boolean(rec.findResult('next', query, opts)) : Boolean(rec.findResult);
        },
        findPrevious(query, opts) {
          rec.findCalls.push({ dir: 'prev', query, opts: opts ? { ...opts } : undefined });
          return typeof rec.findResult === 'function' ? Boolean(rec.findResult('prev', query, opts)) : Boolean(rec.findResult);
        },
        clearSearch() { rec.clearSearchCalls += 1; return true; },
        onSearchResults(cb) { searchResultCbs.add(cb); return () => searchResultCbs.delete(cb); },
        applyPrefs(prefs) { rec.prefsCalls.push(prefs ? { ...prefs } : prefs); return true; },
        selectAll() { rec.selectAllCalls += 1; },
        getRecentContext() { return rec.recentContext; },
        clearScrollback() { rec.clearScrollbackCalls += 1; },
        resetTerminalModes() { rec.resetModesCalls += 1; return true; },
        getLinkAtEvent() { return rec.linkAtEvent; },
        setSurfaceHidden(hidden) {
          rec.surfaceHiddenCalls ||= [];
          rec.surfaceHiddenCalls.push(Boolean(hidden));
        },
        focusQuiet() { rec.focusCalls += 1; },
        dispose() { rec.disposed = true; },
      };
      adapters.push(rec);
      return adapter;
    },
  };
}

/** One screencast frame as the browser service packs it: metadata length, metadata, JPEG bytes. */
export function makePacket(seq, w = 1280, h = 800, targetId = undefined, pageScaleFactor) {
  const meta = new TextEncoder().encode(JSON.stringify({ deviceWidth: w, deviceHeight: h, targetId, seq, pageScaleFactor }));
  const body = new TextEncoder().encode(`jpeg-${seq}`);
  const out = new Uint8Array(4 + meta.byteLength + body.byteLength);
  new DataView(out.buffer).setUint32(0, meta.byteLength, false);
  out.set(meta, 4);
  out.set(body, 4 + meta.byteLength);
  return out.buffer;
}

export async function cycleChat(page) {
  page.doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
  await settle();
  page.doc.querySelector('#view-toggle button[data-view-mode="chat"]').click();
  await settle();
  await settle();
}

export function jsonResp(body, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
    text: async () => (typeof body === 'string' ? body : JSON.stringify(body)),
  };
}

export function makeChatRouter({ sessions, chatReplies = [] }) {
  let chatIdx = 0;
  return (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (String(url).includes('/chat?')) {
      const reply = chatReplies[Math.min(chatIdx, chatReplies.length - 1)] || { source: 'claude', cursor: 'c1', reset: false, events: [] };
      chatIdx += 1;
      return typeof reply === 'function' ? reply(url) : jsonResp(reply);
    }
    return jsonResp({}, 404);
  };
}

function loadRealCtTerm(w) {
  for (const file of [
    'parts/ct-term-osc52.js',
    'parts/ct-term-search.js',
    'parts/ct-term-status.js',
    'parts/ct-term-links.js',
    'parts/ct-term-prefs.js',
    'parts/ct-term-webgl.js',
    'parts/ct-term-queue.js',
    'parts/ct-term.js',
  ]) {
    w.eval(read(file));
  }
  return w.CT_TERM;
}

export function loadLinksHelper(w) {
  // Reuse the real CT_TERM link/URL helpers while keeping bootTerminalPage's fake adapter spy.
  const fakeCT = w.CT_TERM;
  const realCT = loadRealCtTerm(w);
  w.CT_TERM = Object.freeze({
    ...realCT,
    createTermAdapter: fakeCT.createTermAdapter,
  });
}

// Real xterm.js and adapter in place of bootTerminalPage's fake one, for a test of what the page does with the bytes of a
// session. Each adapter that the page makes goes into adapters.
export function loadRealAdapter(w, adapters) {
  w.matchMedia = () => ({ matches: false, addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {} });
  w.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  w.requestAnimationFrame = () => 0;
  w.cancelAnimationFrame = () => {};
  for (const file of ['xterm', 'addon-fit', 'addon-web-links', 'addon-unicode11', 'addon-program-status']) {
    w.eval(read(`vendor/xterm/${file}.js`));
  }
  const realCT = loadRealCtTerm(w);
  w.CT_TERM = Object.freeze({
    ...realCT,
    createTermAdapter(deps) {
      const adapter = realCT.createTermAdapter(deps);
      adapters.push(adapter);
      return adapter;
    },
  });
}

export function setViewportWidth(w, width) {
  Object.defineProperty(w, 'innerWidth', { configurable: true, writable: true, value: width });
}

export function resizeWindow(w, width, timers) {
  setViewportWidth(w, width);
  w.dispatchEvent(new w.Event('resize'));
  timers.flush(150);
}

export function installFakeTimers(w) {
  let nextId = 1;
  const timers = [];
  w.setTimeout = (fn, ms) => {
    const rec = { id: nextId++, fn, ms, cleared: false, ran: false };
    timers.push(rec);
    return rec.id;
  };
  w.clearTimeout = (id) => {
    const rec = timers.find((t) => t.id === id);
    if (rec) rec.cleared = true;
  };
  return {
    timers,
    flush(delayMs) {
      for (const rec of timers) {
        if (!rec.cleared && !rec.ran && (delayMs === undefined || rec.ms <= delayMs)) {
          rec.ran = true;
          rec.fn();
        }
      }
    },
  };
}

async function openTerminalWindow(url, parentUrl) {
  const html = read('terminal.html');
  if (!parentUrl) {
    const dom = new JSDOM(html, { url, runScripts: 'outside-only' });
    return { w: dom.window, close: () => dom.window.close() };
  }
  const parentDom = new JSDOM(`<!doctype html><html><body><iframe id="term-frame"></iframe></body></html>`, {
    url: parentUrl,
    runScripts: 'outside-only',
    resources: {
      interceptors: [
        requestInterceptor((req) => (
          req.url === url
            ? new Response(html, { headers: { 'Content-Type': 'text/html' } })
            : new Response('', { status: 204 })
        )),
      ],
    },
  });
  const frame = parentDom.window.document.getElementById('term-frame');
  const loaded = new Promise((resolve) => frame.addEventListener('load', resolve, { once: true }));
  frame.src = url;
  await loaded;
  return { w: frame.contentWindow, close: () => parentDom.window.close() };
}

export async function bootTerminalPage({
  url = 'https://localhost:8443/terminal',
  parentUrl = null,
  width,
  fetchHandler,
  termAdapter,
  clipboard = null,
  setup = null,
} = {}) {
  const { w, close } = await openTerminalWindow(url, parentUrl);
  Object.defineProperty(w.document, 'hidden', { configurable: true, value: false });
  if (width !== undefined) setViewportWidth(w, width);
  const calls = [];
  const sockets = [];
  const adapters = [];
  const focusLog = [];
  if (clipboard) {
    Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: clipboard });
  }
  w.fetch = async (target, opts) => {
    calls.push({ url: target, opts: opts || {} });
    return fetchHandler(target, opts || {}, calls);
  };
  w.WebSocket = makeFakeWsClass(sockets);
  w.CT_TERM = termAdapter || makeFakeTermAdapter(adapters);
  if (typeof setup === 'function') setup(w);
  for (const script of w.document.querySelectorAll('script[src="/focus.js"], script[src="/refusals.js"], script[src="/app-shared.js"]')) {
    w.eval(read(script.getAttribute('src').slice(1)));
  }
  const origQuiet = w.DASH_FOCUS.focusQuiet;
  w.DASH_FOCUS = Object.freeze({
    ...w.DASH_FOCUS,
    focusQuiet(el) { focusLog.push(el); origQuiet(el); },
    focusInto(el) { focusLog.push(el); origQuiet(el); },
  });
  w.eval(read('parts/ct-term-status.js'));
  w.eval(read('parts/ct-term-prefs.js'));
  w.eval(read('parts/ct-notify-rules.js'));
  w.eval(read('terminal-state.js'));
  w.eval(read('terminal-ws.js'));
  w.eval(read('terminal-upload.js'));
  w.eval(read('terminal-paste.js'));
  w.eval(read('terminal-pastebox.js'));
  w.eval(read('terminal-find.js'));
  w.eval(read('terminal-touchbar.js'));
  w.eval(read('terminal-history.js'));
  w.eval(read('terminal-ui.js'));
  w.eval(read('terminal-rail.js'));
  w.eval(read('parts/ct-push.js'));
  w.eval(read('terminal-status.js'));
  w.eval(read('terminal-chrome.js'));
  w.eval(read('terminal-display.js'));
  w.eval(read('terminal-context.js'));
  w.eval(read('terminal-research-setup.js'));
  w.eval(read('terminal-takeover.js'));
  w.eval(read('terminal-modals.js'));
  w.eval(read('terminal-pulse.js'));
  w.eval(read('terminal-page.js'));
  w.eval(read('terminal-split.js'));
  w.eval(read('terminal-exited.js'));
  w.eval(read('terminal-viewport.js'));
  w.eval(read('terminal-panes.js'));
  w.eval(read('terminal-touchselect.js'));
  w.eval(read('panels/index.js'));
  w.eval(read('parts/belt-rules.js'));
  w.eval(read('parts/ct-shell-rules.js'));
  w.eval(read('terminal-chat-time.js'));
  w.eval(read('terminal-chat-run.js'));
  w.eval(read('terminal-chat-plan.js'));
  w.eval(read('terminal-chat-draw.js'));
  w.eval(read('terminal-chat-md.js'));
  w.eval(read('terminal-chat-prompt.js'));
  w.eval(read('terminal-chat-pending.js'));
  w.eval(read('terminal-chat-input.js'));
  w.eval(read('terminal-pickers.js'));
  w.eval(read('terminal-history-search.js'));
  w.eval(read('terminal-handoff.js'));
  w.eval(read('terminal-chat-composer.js'));
  w.eval(read('terminal-chat-lightbox.js'));
  w.eval(read('terminal-chat-status.js'));
  w.eval(read('terminal-chat-mode.js'));
  w.eval(read('terminal-chat-sends.js'));
  w.eval(read('terminal-chat.js'));
  w.eval(read('terminal-browser-input.js'));
  w.eval(read('terminal-browser-annot.js'));
  w.eval(read('terminal-browser-touch.js'));
  w.eval(read('terminal-browser.js'));
  w.eval(read('parts/needs-actions.js'));
  w.eval(read('terminal-alert.js'));
  w.eval(read('terminal.js'));
  await settle();
  await settle();
  return { w, doc: w.document, calls, sockets, adapters, focusLog, close };
}
