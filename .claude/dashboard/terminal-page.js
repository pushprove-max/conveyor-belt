// SPDX-License-Identifier: Apache-2.0
// In-pane page panel for links clicked in Chat or the terminal (#4570).
// Files (/api/terms/<id>/file) and same-origin Board pages open directly inside the pane;
// external https: sites open only when /api/terms/frame-check confirmed they allow framing
// (cached per origin in localStorage for 7 days). All other links (http:, refused, unknown,
// failed probe) keep native new-tab navigation with no panel or message.
(() => {
  'use strict';

  const CACHE_KEY = 'conveyor-terminal-frame-check-1';
  const CACHE_TTL_MS = 7 * 24 * 60 * 60 * 1000;
  const EXTERNAL_SANDBOX = 'allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox allow-downloads';
  const FILE_ROUTE_RE = /^\/api\/terms\/[^/]+\/file$/;
  // Matches server CSP frame-ancestors 'self' routes in dashboard_server_pages.py and dashboard_server_plans.py.
  const FRAMEABLE_BOARD_PATHS = new Set(['/pulse', '/pulse.html', '/terminal', '/terminal.html']);
  const FRAMEABLE_MOCKUP_PATHS = new Set(['/plan/mockup', '/plan/mockup-live']);

  let activeController = null;

  function isModifiedClick(ev) {
    if (!ev) return false;
    const btn = ev.button;
    if (typeof btn === 'number' && btn > 0) return true;
    return Boolean(ev.ctrlKey || ev.metaKey || ev.shiftKey || ev.altKey);
  }

  function normalizeBoardPath(rawPath) {
    let decoded;
    try { decoded = decodeURIComponent(rawPath); } catch { return ''; }
    const parts = [];
    for (const seg of decoded.split('/')) {
      if (!seg || seg === '.') continue;
      if (seg === '..') parts.pop();
      else parts.push(seg);
    }
    return `/${parts.join('/')}`.toLowerCase();
  }

  function readCache(storage) {
    const store = storage || (() => { try { return window.localStorage; } catch { return null; } })();
    if (!store) return {};
    try {
      const parsed = JSON.parse(store.getItem(CACHE_KEY));
      return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
    } catch {
      return {};
    }
  }

  function writeCacheEntry(origin, allowed, now, storage) {
    const store = storage || (() => { try { return window.localStorage; } catch { return null; } })();
    if (!store || !origin || typeof allowed !== 'boolean') return;
    const cache = readCache(store);
    const ts = Number.isFinite(now) ? now : Date.now();
    // Drop expired entries opportunistically so the cache stays bounded.
    for (const key of Object.keys(cache)) {
      const rec = cache[key];
      if (!rec || typeof rec.allowed !== 'boolean' || !Number.isFinite(rec.at) || (ts - rec.at) >= CACHE_TTL_MS || (ts - rec.at) < 0) {
        delete cache[key];
      }
    }
    cache[origin] = { allowed, at: ts };
    try {
      store.setItem(CACHE_KEY, JSON.stringify(cache));
    } catch { /* private storage can be unavailable */ }
  }

  function cachedVerdict(origin, cache, now) {
    const rec = cache && Object.prototype.hasOwnProperty.call(cache, origin) ? cache[origin] : null;
    if (!rec || typeof rec.allowed !== 'boolean' || !Number.isFinite(rec.at)) return null;
    const age = now - rec.at;
    if (age < 0 || age >= CACHE_TTL_MS) return null;
    return rec.allowed;
  }

  function fileTitle(parsed) {
    const rawPath = parsed.searchParams.get('path') || '';
    const parts = rawPath.split(/[\\/]/);
    const base = parts[parts.length - 1] || rawPath || 'File';
    const line = parsed.searchParams.get('line') || '';
    return /^\d+$/.test(line) ? `${base}:${line}` : base;
  }

  function externalTitle(parsed, label) {
    const host = parsed.hostname;
    if (typeof label !== 'string') return host;
    const clean = label.trim().replace(/\s+/g, ' ');
    if (!clean || clean === host || clean === parsed.href || /^https?:\/\//i.test(clean)) return host;
    return `${host} · ${clean}`;
  }

  function boardTitle(parsed) {
    return parsed.pathname || '/';
  }

  function classifyUrl(rawHref, baseOrigin, cache, now, label) {
    if (typeof rawHref !== 'string' || !rawHref.trim()) return { kind: 'ignore' };
    let parsed;
    try {
      parsed = new URL(rawHref, baseOrigin);
    } catch {
      return { kind: 'ignore' };
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return { kind: 'ignore' };
    const ts = Number.isFinite(now) ? now : Date.now();
    if (parsed.origin === baseOrigin) {
      if (FILE_ROUTE_RE.test(parsed.pathname)) {
        return { kind: 'file', url: parsed.href, origin: parsed.origin, title: fileTitle(parsed) };
      }
      const normPath = normalizeBoardPath(parsed.pathname);
      if (FRAMEABLE_BOARD_PATHS.has(normPath) || FRAMEABLE_MOCKUP_PATHS.has(parsed.pathname)) {
        return { kind: 'board', url: parsed.href, origin: parsed.origin, title: boardTitle(parsed) };
      }
      return { kind: 'new-tab', url: parsed.href, origin: parsed.origin };
    }
    if (parsed.protocol === 'http:') {
      return { kind: 'new-tab', url: parsed.href, origin: parsed.origin };
    }
    const allowed = cachedVerdict(parsed.origin, cache, ts);
    if (allowed === true) {
      return { kind: 'external', url: parsed.href, origin: parsed.origin, title: externalTitle(parsed, label) };
    }
    return { kind: 'new-tab', url: parsed.href, origin: parsed.origin };
  }

  function setInert(el, on) {
    if (!el) return;
    el.inert = on;
    if (on) el.setAttribute('inert', '');
    else el.removeAttribute('inert');
  }

  function createTermPage(deps) {
    const { state, actions } = deps;
    const inFlight = new Set();
    const failed = new Set();
    const observers = new WeakMap(); // pane -> MutationObserver
    const linkEntries = new WeakMap(); // anchor -> entry
    let io = null;
    let probeGen = 0;

    function baseOrigin() {
      return window.location.origin;
    }

    function reset() {
      probeGen += 1;
      inFlight.clear();
      failed.clear();
    }

    function probeUrl(rawHref, sessionId) {
      if (state.unloading || !state.unlocked || typeof rawHref !== 'string' || !rawHref.trim()) return null;
      const entry = sessionId ? state.tabs.get(sessionId) : null;
      if (sessionId && (!entry || entry.disposed)) return null;
      let parsed;
      try {
        parsed = new URL(rawHref, baseOrigin());
      } catch {
        return null;
      }
      if (parsed.protocol !== 'https:' || parsed.origin === baseOrigin()) return null;
      if (window.DASH_TERM_BROWSER?.isLocalUrl?.(parsed.href)) return null;
      const origin = parsed.origin;
      if (cachedVerdict(origin, readCache(), Date.now()) !== null) return null;
      if (inFlight.has(origin) || failed.has(origin)) return null;
      if (typeof window.fetch !== 'function') return null;
      const gen = probeGen;
      const isStale = () => state.unloading || !state.unlocked || gen !== probeGen
        || Boolean(entry && (entry.disposed || state.tabs.get(entry.id) !== entry));
      inFlight.add(origin);
      const reqUrl = `/api/terms/frame-check?url=${encodeURIComponent(parsed.href)}`;
      return window.fetch(reqUrl, { cache: 'no-store' })
        .then(async (res) => {
          if (isStale()) return;
          if (!res || !res.ok) {
            // Do not permanently suppress origins when terminals lock or auth expires mid-probe.
            if (res && (res.status === 401 || res.status === 403)) return;
            failed.add(origin);
            return;
          }
          const data = await res.json();
          if (isStale()) return;
          if (!data || typeof data.allowed !== 'boolean') {
            failed.add(origin);
            return;
          }
          writeCacheEntry(origin, data.allowed, Date.now());
        })
        .catch(() => {
          if (!isStale()) failed.add(origin);
        })
        .finally(() => {
          if (gen === probeGen) inFlight.delete(origin);
        });
    }

    function getIntersectionObserver() {
      if (io) return io;
      if (typeof window.IntersectionObserver !== 'function') return null;
      io = new window.IntersectionObserver((entries) => {
        for (const item of entries) {
          if (!item.isIntersecting) continue;
          if (io) io.unobserve(item.target);
          const href = item.target && item.target.href;
          const entry = linkEntries.get(item.target);
          if (href) probeUrl(href, entry ? entry.id : null);
        }
      }, { rootMargin: '100px' });
      return io;
    }

    function observeLinkEl(a, entry) {
      if (!a || !a.href) return;
      let parsed;
      try {
        parsed = new URL(a.href, baseOrigin());
      } catch {
        return;
      }
      if (parsed.protocol !== 'https:' || parsed.origin === baseOrigin()) return;
      if (window.DASH_TERM_BROWSER?.isLocalUrl?.(parsed.href)) return;
      if (cachedVerdict(parsed.origin, readCache(), Date.now()) !== null) return;
      if (inFlight.has(parsed.origin) || failed.has(parsed.origin)) return;
      if (entry) linkEntries.set(a, entry);
      const obs = getIntersectionObserver();
      if (obs) obs.observe(a);
    }

    function observeSubtree(node, entry) {
      if (!node || node.nodeType !== 1) return;
      if (node.matches && node.matches('a.chat-link[href]')) observeLinkEl(node, entry);
      if (typeof node.querySelectorAll === 'function') {
        for (const a of node.querySelectorAll('a.chat-link[href]')) observeLinkEl(a, entry);
      }
    }

    function setPaneBehindInert(entry, on) {
      if (!entry || !entry.pane) return;
      setInert(entry.pane.querySelector('.pane-head'), on);
      setInert(entry.canvas, on);
      if (entry.chat && entry.chat.wrap) setInert(entry.chat.wrap, on);
    }

    function unmountIframe(page) {
      if (!page) return;
      if (page.iframe) {
        try { page.iframe.src = 'about:blank'; } catch { /* tearing down */ }
        page.iframe.remove();
        page.iframe = null;
      }
      if (page.host) page.host.textContent = '';
    }

    function ensurePageDom(entry) {
      if (!entry || entry.disposed || !entry.pane) return null;
      if (entry.page) return entry.page;
      const el = document.createElement('section');
      el.className = 'pane-page';
      el.setAttribute('aria-label', 'Opened page');
      el.hidden = true;
      const bar = document.createElement('div');
      bar.className = 'pulse-dock-bar pane-page-bar';
      const left = document.createElement('div');
      left.className = 'pane-page-left';
      const closeBtn = document.createElement('button');
      closeBtn.type = 'button';
      closeBtn.className = 'tbtn pulse-close-btn pane-page-close';
      closeBtn.textContent = 'Close';
      const titleEl = document.createElement('span');
      titleEl.className = 'pane-page-title';
      left.append(closeBtn, titleEl);
      const acts = document.createElement('div');
      acts.className = 'pulse-dock-acts pane-page-acts';
      const newTabEl = document.createElement('a');
      newTabEl.className = 'tbtn pulse-close-btn pane-page-newtab';
      newTabEl.target = '_blank';
      newTabEl.rel = 'noopener noreferrer';
      newTabEl.textContent = 'New tab ↗';
      acts.append(newTabEl);
      bar.append(left, acts);
      const host = document.createElement('div');
      host.className = 'pane-page-host';
      el.append(bar, host);
      entry.pane.append(el);
      const page = {
        el,
        closeBtn,
        titleEl,
        newTabEl,
        host,
        iframe: null,
        open: false,
        kind: null,
        url: '',
        opener: null,
      };
      closeBtn.addEventListener('click', (ev) => {
        ev.stopPropagation();
        close(entry, true);
      });
      entry.page = page;
      return page;
    }

    function openInfo(entry, info, opener) {
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      const page = ensurePageDom(entry);
      if (!page) return false;
      unmountIframe(page);
      page.open = true;
      page.kind = info.kind;
      page.url = info.url;
      page.opener = opener || null;
      page.titleEl.textContent = info.title || info.url;
      page.titleEl.title = info.url;
      page.newTabEl.href = info.url;
      const iframe = document.createElement('iframe');
      iframe.className = 'pane-page-iframe';
      iframe.title = info.title || 'Opened page';
      if (info.kind === 'external') {
        iframe.setAttribute('sandbox', EXTERNAL_SANDBOX);
        iframe.setAttribute('referrerpolicy', 'no-referrer');
      }
      iframe.addEventListener('load', () => {
        if (entry.disposed || state.tabs.get(entry.id) !== entry || !entry.page || entry.page.iframe !== iframe || !entry.page.open) return;
        let win;
        try {
          win = iframe.contentWindow;
          const docTitle = iframe.contentDocument && typeof iframe.contentDocument.title === 'string'
            ? iframe.contentDocument.title.trim()
            : '';
          if (info.kind === 'board' && docTitle) {
            page.titleEl.textContent = docTitle;
            iframe.title = docTitle;
          }
        } catch {
          return; // sandboxed or cross-origin frame cannot expose window/title
        }
        if (win && typeof win.addEventListener === 'function') {
          try {
            win.addEventListener('keydown', (ev) => {
              if (ev.key === 'Escape' && !ev.isComposing && ev.keyCode !== 229
                  && !ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey) {
                ev.preventDefault();
                close(entry, true);
              }
            });
          } catch { /* cross-origin frame cannot bind keydown */ }
        }
      });
      iframe.src = info.url;
      page.host.append(iframe);
      page.iframe = iframe;
      page.el.hidden = false;
      setPaneBehindInert(entry, true);
      if (actions && typeof actions.focusQuiet === 'function') {
        actions.focusQuiet(page.closeBtn);
      }
      return true;
    }

    function close(entry, restoreFocus) {
      if (!entry || !entry.page || !entry.page.open) return false;
      const page = entry.page;
      const opener = page.opener;
      page.open = false;
      page.kind = null;
      page.url = '';
      page.opener = null;
      unmountIframe(page);
      page.el.hidden = true;
      setPaneBehindInert(entry, false);
      if (restoreFocus && !entry.disposed && state.tabs.get(entry.id) === entry) {
        if (opener && opener.isConnected && actions && typeof actions.focusQuiet === 'function') {
          actions.focusQuiet(opener);
        } else if (entry.viewMode !== 'chat' && actions && typeof actions.focusEntry === 'function') {
          actions.focusEntry(entry);
        }
      }
      return true;
    }

    function maybeOpenInBrowser(entry, rawHref) {
      if (!entry || entry.disposed || !actions || typeof actions.openBrowserLink !== 'function') return false;
      const browserApi = window.DASH_TERM_BROWSER;
      const session = state.sessions && state.sessions.find((s) => s.id === entry.id);
      if (!browserApi || !browserApi.shouldRouteLinkToBrowser(rawHref, baseOrigin(), session)) return false;
      return Boolean(actions.openBrowserLink(entry, rawHref));
    }

    function openFromTerminal(sessionId, safeHref, ev) {
      if (isModifiedClick(ev)) return false;
      const entry = sessionId ? state.tabs.get(sessionId) : null;
      if (!entry || entry.disposed) return false;
      if (maybeOpenInBrowser(entry, safeHref)) return true;
      const info = classifyUrl(safeHref, baseOrigin(), readCache(), Date.now());
      if (info.kind !== 'file' && info.kind !== 'board' && info.kind !== 'external') return false;
      return openInfo(entry, info, null);
    }

    function handlePaneClick(entry, ev) {
      if (!entry || entry.disposed || ev.defaultPrevented || isModifiedClick(ev)) return;
      const target = ev.target;
      if (!target || typeof target.closest !== 'function') return;
      if (entry.page && entry.page.el && entry.page.el.contains(target)) return;
      if (entry.browser && entry.browser.root && entry.browser.root.contains(target)) return;
      const a = target.closest('a.chat-file-link, a.chat-link');
      if (!a || !a.getAttribute('href')) return;
      if (maybeOpenInBrowser(entry, a.href)) {
        ev.preventDefault();
        ev.stopPropagation();
        return;
      }
      const info = classifyUrl(a.href, baseOrigin(), readCache(), Date.now(), a.textContent || '');
      if (info.kind !== 'file' && info.kind !== 'board' && info.kind !== 'external') return;
      ev.preventDefault();
      ev.stopPropagation();
      openInfo(entry, info, a);
    }

    function initEntry(entry) {
      if (!entry || !entry.pane) return;
      entry.pane.addEventListener('click', (ev) => handlePaneClick(entry, ev));
      if (typeof window.MutationObserver === 'function' && !observers.has(entry.pane)) {
        const mo = new window.MutationObserver((mutations) => {
          for (const m of mutations) {
            for (const added of m.addedNodes) observeSubtree(added, entry);
          }
        });
        mo.observe(entry.pane, { childList: true, subtree: true });
        observers.set(entry.pane, mo);
      }
      observeSubtree(entry.pane, entry);
    }

    function disposeEntry(entry) {
      if (!entry) return;
      if (entry.pane && observers.has(entry.pane)) {
        observers.get(entry.pane).disconnect();
        observers.delete(entry.pane);
      }
      if (entry.page) {
        close(entry, false);
        if (entry.page.el && entry.page.el.parentNode) entry.page.el.parentNode.removeChild(entry.page.el);
        entry.page = null;
      }
    }

    function handleEscape() {
      const active = state.activeId ? state.tabs.get(state.activeId) : null;
      if (active && close(active, true)) return true;
      for (const entry of state.tabs.values()) {
        if (entry.page && entry.page.open && close(entry, true)) return true;
      }
      return false;
    }

    const controller = {
      initEntry,
      disposeEntry,
      openFromTerminal,
      probeUrl,
      reset,
      close,
      handleEscape,
      isOpen: (entry) => Boolean(entry && entry.page && entry.page.open),
      cleanup: () => {
        reset();
        if (io) { io.disconnect(); io = null; }
        for (const entry of state.tabs.values()) disposeEntry(entry);
        if (activeController === controller) activeController = null;
      },
    };
    activeController = controller;
    return controller;
  }

  window.DASH_TERM_PAGE = Object.freeze({
    CACHE_KEY,
    CACHE_TTL_MS,
    EXTERNAL_SANDBOX,
    isModifiedClick,
    readCache,
    writeCacheEntry,
    classifyUrl,
    createTermPage,
    openFromTerminal: (sessionId, safeHref, ev) => (
      activeController ? activeController.openFromTerminal(sessionId, safeHref, ev) : false
    ),
    probeUrl: (rawHref, sessionId) => {
      if (activeController) return activeController.probeUrl(rawHref, sessionId);
      return null;
    },
  });
})();
