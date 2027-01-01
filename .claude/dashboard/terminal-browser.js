// SPDX-License-Identifier: Apache-2.0
// Per-terminal live Virtual Browser dock, tab strip, OAuth popup tracking, polite auto-open,
// link routing, focus/paste isolation helper, and WebSocket client (/ws/term/<id>/browser).
(() => {
  'use strict';

  const BROWSER_WS_PROTO = 'conveyor-browser-v1';
  const AUTO_OPEN_KEY = 'conveyor-browser-auto-open-1';
  const AUTO_OPEN_IDLE_MS = 2000;

  function isBrowserTarget(target) {
    return Boolean(target && typeof target.closest === 'function' && target.closest('.pane-browser, .browser-pop'));
  }

  function isRemoteSession(session) {
    if (!session) return false;
    return session.kind === 'shell-host' || (typeof session.id === 'string' && session.id.startsWith('host-'));
  }

  function isLocalUrl(rawHref) {
    try {
      const p = new URL(rawHref);
      const h = (p.hostname || '').toLowerCase();
      return h === 'localhost' || h === '127.0.0.1' || h === '[::1]' || h === '::1' || h.endsWith('.localhost');
    } catch {
      return false;
    }
  }

  function shouldRouteLinkToBrowser(rawHref, baseOrigin, session) {
    if (isRemoteSession(session) || typeof rawHref !== 'string' || !rawHref.trim()) return false;
    let parsed;
    try {
      parsed = new URL(rawHref, baseOrigin);
    } catch {
      return false;
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false;
    const pageApi = window.DASH_TERM_PAGE;
    if (parsed.origin === baseOrigin && pageApi && typeof pageApi.classifyUrl === 'function') {
      const info = pageApi.classifyUrl(rawHref, baseOrigin, {}, 0);
      if (info && (info.kind === 'file' || info.kind === 'board')) return false;
    }
    return parsed.protocol === 'http:' || isLocalUrl(parsed.href);
  }

  function readAutoOpenPref(storage) {
    const store = storage || (() => { try { return window.localStorage; } catch { return null; } })();
    if (!store) return true;
    const raw = store.getItem(AUTO_OPEN_KEY);
    return raw === null ? true : raw !== '0';
  }

  function writeAutoOpenPref(on, storage) {
    const store = storage || (() => { try { return window.localStorage; } catch { return null; } })();
    if (!store) return;
    try { store.setItem(AUTO_OPEN_KEY, on ? '1' : '0'); } catch { /* storage unavailable */ }
  }

  function shouldPoliteAutoOpen({ wide, splitOpen, dismissed, autoOpenPref, idleMs, open, autoOpenedOnce }) {
    return Boolean(wide && !splitOpen && !dismissed && autoOpenPref && !open && !autoOpenedOnce && idleMs >= AUTO_OPEN_IDLE_MS);
  }

  function browserWsUrlFor(sessionId, session) {
    const proto = window.location.protocol === 'http:' ? 'ws:' : 'wss:';
    const base = `${proto}//${window.location.host}/ws/term/${encodeURIComponent(sessionId)}/browser`;
    if (session && isRemoteSession(session) && typeof session.repo === 'string' && session.repo.trim()) {
      return `${base}?repo=${encodeURIComponent(session.repo.trim())}`;
    }
    return base;
  }

  function mkBtn(text, cls, title) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = cls || 'browser-btn';
    b.textContent = text;
    if (title) { b.title = title; b.setAttribute('aria-label', title); }
    return b;
  }

  function createTermBrowser(deps) {
    const { els, state, actions } = deps;
    const inputApi = window.DASH_TERM_BROWSER_INPUT;
    const annotApi = window.DASH_TERM_BROWSER_ANNOT;
    const touchApi = window.DASH_TERM_BROWSER_TOUCH;
    const annot = annotApi ? annotApi.createAnnotController({
      state,
      actions: {
        showNotice: actions.showNotice,
        renderChatComposer: actions.renderChatComposer,
        syncStreamState,
      },
    }) : null;
    let lastUserActivityAt = 0;

    function markActivity() {
      lastUserActivityAt = Date.now();
    }

    function sessionOf(id) {
      return state.sessions.find((s) => s.id === id) || null;
    }

    function isWideDesktop() {
      return Number(window.innerWidth || 0) >= 1100;
    }

    function send(b, payload) {
      if (!b || !b.ws || b.ws.readyState !== 1) return false;
      if (payload.type === 'nav') b.waitingMove = null; // Its place is on the page or tab that this leaves.
      try {
        b.ws.send(JSON.stringify(payload));
        return true;
      } catch {
        return false;
      }
    }

    function setBadge(entry, on) {
      if (!entry || !entry.browser) return;
      entry.browser.hasBadge = Boolean(on);
      syncToolbar();
    }

    function syncToolbar() {
      const btn = els.btnBrowser || document.getElementById('btn-browser');
      if (!btn) return;
      const entry = state.activeId ? state.tabs.get(state.activeId) : null;
      const session = state.activeId ? sessionOf(state.activeId) : null;
      btn.hidden = Boolean(!session);
      btn.disabled = Boolean(!state.unlocked || !session);
      const b = entry && entry.browser;
      const isOpen = Boolean(b && b.open);
      btn.classList.toggle('on', isOpen);
      btn.classList.toggle('has-badge', Boolean(b && b.hasBadge && !isOpen));
      btn.setAttribute('aria-pressed', String(isOpen));
    }

    function syncStreamState(entry) {
      const b = entry && entry.browser;
      if (!b || !b.connected) return;
      const visible = Boolean(entry.pane && !entry.pane.hidden);
      const wantStream = Boolean(b.open && visible && !b.annotating);
      if (b.streamActive !== wantStream) {
        b.streamActive = wantStream;
        const prof = wantStream && touchApi ? touchApi.streamQualityProfile(window, window.navigator) : null;
        send(b, prof ? { type: 'stream', active: true, ...prof } : { type: 'stream', active: wantStream });
      }
    }

    function isFullPane(entry) {
      const b = entry && entry.browser;
      return Boolean(b && b.open && (b.maximized || state.splitIds || !isWideDesktop()));
    }

    function syncPaneLayout(entry) {
      const b = entry && entry.browser;
      if (!b || !entry.pane) return;
      const wasFullPane = entry.pane.classList.contains('browser-fullpane');
      const fullPane = Boolean(b.maximized || state.splitIds || !isWideDesktop());
      const nowFullPane = isFullPane(entry);
      entry.pane.classList.toggle('has-browser', b.open);
      entry.pane.classList.toggle('browser-fullpane', nowFullPane);
      b.root.classList.toggle('is-fullpane', nowFullPane);
      b.root.hidden = !b.open;
      b.resizer.hidden = !b.open || fullPane;
      b.btnMax.textContent = b.maximized ? 'Restore' : 'Maximize';
      b.btnMax.setAttribute('aria-pressed', String(b.maximized));
      syncStreamState(entry);
      if (b.annotating && annot && typeof annot.syncOverlayBox === 'function') annot.syncOverlayBox(b);
      if (wasFullPane !== nowFullPane && entry.id === state.activeId && typeof actions.syncTouchBar === 'function') {
        actions.syncTouchBar();
      }
    }

    function syncAllLayouts() {
      for (const entry of state.tabs.values()) syncPaneLayout(entry);
      syncToolbar();
    }

    function renderTabs(entry) {
      const b = entry.browser;
      if (!b) return;
      b.tabList.textContent = '';
      for (const t of b.tabs) {
        const tab = document.createElement('div');
        tab.className = `browser-tab${t.targetId === b.activeTargetId ? ' active' : ''}`;
        tab.setAttribute('role', 'tab');
        tab.setAttribute('aria-selected', String(t.targetId === b.activeTargetId));
        tab.dataset.targetId = t.targetId;
        const label = document.createElement('span');
        label.className = 'browser-tab-title';
        label.textContent = t.title || hostLabel(t.url) || 'New tab';
        const closeBtn = mkBtn('×', 'browser-tab-close', 'Close tab');
        closeBtn.addEventListener('click', (ev) => {
          ev.stopPropagation();
          send(b, { type: 'nav', action: 'closeTab', targetId: t.targetId });
        });
        tab.addEventListener('click', () => {
          send(b, { type: 'nav', action: 'switchTab', targetId: t.targetId });
        });
        tab.append(label, closeBtn);
        b.tabList.append(tab);
      }
      const active = b.tabs.find((t) => t.targetId === b.activeTargetId) || null;
      const url = active ? (active.url || '') : b.activeUrl;
      b.activeUrl = url || '';
      if (document.activeElement !== b.urlInput) b.urlInput.value = b.pendingOpenUrl || b.activeUrl;
      const isRemote = isRemoteSession(sessionOf(entry.id));
      b.localPill.textContent = isRemote ? 'SSH · LOCAL' : 'LOCAL';
      if (isRemote) b.localPill.title = 'Loopback on remote build host';
      else b.localPill.removeAttribute('title');
      b.localPill.hidden = !isLocalUrl(b.activeUrl);
      b.btnBack.disabled = !b.connected;
      b.btnForward.disabled = !b.connected;
      b.btnReload.disabled = false;
    }

    function hostLabel(raw) {
      try {
        const u = new URL(raw || '');
        return u.host || raw;
      } catch {
        return raw || '';
      }
    }

    function setStatus(b, text, profileLabel) {
      if (b.statusText) b.statusText.textContent = text;
      if (profileLabel) {
        b.profileLabel = profileLabel;
        if (b.profilePill) b.profilePill.textContent = profileLabel;
        if (b.menuProfile) b.menuProfile.textContent = profileLabel;
      }
    }

    function clearAutoOpenTimer(b) {
      if (b && b.autoOpenTimer) {
        window.clearTimeout(b.autoOpenTimer);
        b.autoOpenTimer = null;
      }
    }

    function scheduleAutoOpen(entry) {
      const b = entry.browser;
      if (!b || b.open || b.autoOpenedOnce || b.dismissed) return;
      const autoPref = readAutoOpenPref();
      const idleMs = Date.now() - lastUserActivityAt;
      if (!isWideDesktop() || state.splitIds || !autoPref) {
        setBadge(entry, true);
        return;
      }
      clearAutoOpenTimer(b);
      const wait = Math.max(0, AUTO_OPEN_IDLE_MS - idleMs);
      b.autoOpenTimer = window.setTimeout(() => {
        b.autoOpenTimer = null;
        if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
        const ok = shouldPoliteAutoOpen({
          wide: isWideDesktop(),
          splitOpen: Boolean(state.splitIds),
          dismissed: b.dismissed,
          autoOpenPref: readAutoOpenPref(),
          idleMs: Date.now() - lastUserActivityAt,
          open: b.open,
          autoOpenedOnce: b.autoOpenedOnce,
        });
        if (!ok) {
          setBadge(entry, true);
          return;
        }
        b.autoOpenedOnce = true;
        // Polite auto-open never steals keyboard focus or reloads the agent's live page.
        openBrowser(entry, { stealFocus: false });
      }, wait);
    }

    function requestSnap(b) {
      return new Promise((resolve, reject) => {
        if (!b.ws || b.ws.readyState !== 1) { reject(new Error('not connected')); return; }
        const id = (b.snapSeq += 1);
        const timer = window.setTimeout(() => {
          b.snapWaiters.delete(id);
          reject(new Error('snap timeout'));
        }, 5000);
        b.snapWaiters.set(id, {
          resolve: (res) => { window.clearTimeout(timer); resolve(res); },
          reject: (err) => { window.clearTimeout(timer); reject(err); },
        });
        send(b, { type: 'snap', id });
      });
    }

    function flushPendingOpenUrl(b) {
      if (!b || !b.pendingOpenUrl || !b.connected) return;
      const pending = b.pendingOpenUrl;
      if (send(b, { type: 'nav', action: 'open', url: pending })) {
        b.pendingOpenUrl = '';
      }
    }

    function handleServerJson(entry, msg) {
      const b = entry.browser;
      if (!b || !msg || typeof msg !== 'object') return;
      if (msg.type === 'status') {
        if (msg.reconnecting) {
          setStatus(b, msg.message || 'Reconnecting to remote browser...', msg.profileLabel || b.profileLabel);
        } else {
          b.browserMissing = false;
          b.missingEl.hidden = true;
          if (b.btnMenuInstall) b.btnMenuInstall.hidden = true;
          setStatus(b, msg.running ? 'Ready' : 'Idle · click or navigate to start', msg.profileLabel || b.profileLabel);
          flushPendingOpenUrl(b);
        }
      } else if (msg.type === 'tabs') {
        b.tabs = Array.isArray(msg.tabs) ? msg.tabs : [];
        const oldTargetId = b.activeTargetId;
        b.activeTargetId = msg.activeTargetId || (b.tabs[0] && b.tabs[0].targetId) || null;
        if (b.activeTargetId !== oldTargetId) b.waitingMove = null; // An agent or a popup changed the tab.
        renderTabs(entry);
        flushPendingOpenUrl(b);
      } else if (msg.type === 'agentAction') {
        setStatus(b, `Agent driving · ${msg.action || 'action'}${msg.url ? ` ${hostLabel(msg.url)}` : ''}`, b.profileLabel);
        if (typeof msg.x === 'number' && typeof msg.y === 'number' && b.renderer) {
          b.renderer.showAgentCursor(msg.x, msg.y, msg.action === 'click');
        }
        if (msg.action === 'navigate' && msg.url && msg.url !== 'about:blank' && !b.open) {
          if (touchApi) touchApi.showAgentChip(entry, b, msg.url, state);
          scheduleAutoOpen(entry);
        }
      } else if (msg.type === 'download' && touchApi) {
        touchApi.applyDownloadEvent(entry, b, msg.download, sessionOf, actions);
      } else if (msg.type === 'downloads' && touchApi) {
        touchApi.setDownloads(entry, b, msg.entries, sessionOf, actions);
      } else if (msg.type === 'fileChooser' && touchApi) {
        touchApi.handleFileChooser(b, msg);
      } else if (msg.type === 'cursor' && b.renderer) {
        b.renderer.showAgentCursor(Number(msg.x) || 0, Number(msg.y) || 0, Boolean(msg.clicked));
      } else if (msg.type === 'clipboard' && typeof msg.text === 'string' && msg.text.length > 0) {
        if (window.navigator && window.navigator.clipboard && typeof window.navigator.clipboard.writeText === 'function') {
          window.navigator.clipboard.writeText(msg.text).catch(() => {
            setStatus(b, 'Could not write to clipboard', b.profileLabel);
          });
        }
      } else if (msg.type === 'dialog') {
        if (inputApi) inputApi.renderDialogBar(b, msg);
      } else if (msg.type === 'authChallenge') {
        if (inputApi) inputApi.renderAuthBar(b, msg);
      } else if (msg.type === 'nativeInput') {
        if (inputApi) inputApi.renderNativePicker(b, msg, (p) => send(b, p));
      } else if (msg.type === 'browserMissing') {
        b.browserMissing = true;
        const remoteErr = msg.reason === 'missing-engine' || msg.reason === 'missing-python';
        if (b.missingTitle) b.missingTitle.textContent = remoteErr ? 'Remote browser unavailable' : 'Browser not installed';
        if (b.btnMenuInstall) b.btnMenuInstall.hidden = remoteErr;
        b.missingHint.textContent = msg.hint || msg.error || 'Chromium is not installed on this host.';
        b.missingEl.hidden = false;
      } else if (msg.type === 'snap') {
        const w = b.snapWaiters.get(msg.id);
        if (w) {
          b.snapWaiters.delete(msg.id);
          if (msg.error) w.reject(new Error(msg.error));
          else w.resolve(msg);
        }
      } else if (msg.type === 'cleared') {
        setStatus(b, 'Browsing data cleared', msg.profileLabel || b.profileLabel);
      } else if (msg.type === 'closed') {
        setStatus(b, 'Browser closed · profile kept', msg.profileLabel || b.profileLabel);
      } else if (msg.type === 'error' && msg.message) {
        setStatus(b, `Browser error: ${msg.message}`, b.profileLabel);
      }
    }

    function clearBrowserReconnectTimer(b) {
      if (b && b.reconnectTimer !== null && b.reconnectTimer !== undefined) {
        window.clearTimeout(b.reconnectTimer);
        b.reconnectTimer = null;
      }
    }

    function canReconnectBrowser(entry) {
      const b = entry && entry.browser;
      return Boolean(b && b.open && !b.browserMissing && !entry.disposed && state.tabs.get(entry.id) === entry && state.unlocked && !state.unloading && !b.ws);
    }

    function scheduleBrowserReconnect(entry) {
      const b = entry && entry.browser;
      if (!canReconnectBrowser(entry)) return;
      clearBrowserReconnectTimer(b);
      const delay = window.DASH_TERM_WS.reconnectDelayForAttempt(b.reconnectAttempts, b.lastCloseCode);
      b.reconnectTimer = window.setTimeout(() => {
        b.reconnectTimer = null;
        if (canReconnectBrowser(entry)) connectBrowserWs(entry, true);
      }, delay);
    }

    async function connectBrowserWs(entry, wantStream) {
      const b = entry.browser;
      if (!b || entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return false;
      const session = sessionOf(entry.id);
      if (b.ws && (b.ws.readyState === 0 || b.ws.readyState === 1)) {
        if (wantStream && b.connected) syncStreamState(entry);
        return true;
      }
      clearBrowserReconnectTimer(b);
      const seq = (b.connectSeq += 1);
      let ticketData;
      try {
        ticketData = await actions.postJson('/api/terms/ticket', { sessionId: entry.id });
      } catch (err) {
        if (entry.disposed || state.tabs.get(entry.id) !== entry || seq !== b.connectSeq || !state.unlocked || state.unloading) return false;
        if (b.reconnectAttempts > 0 && b.open && !b.browserMissing && window.DASH_TERM_WS.shouldRetryTicketError(err, b.reconnectAttempts)) {
          b.reconnectAttempts += 1;
          scheduleBrowserReconnect(entry);
          return false;
        }
        b.reconnectAttempts = 0;
        b.lastCloseCode = null;
        setStatus(b, err && err.message ? err.message : 'Could not get browser ticket.', b.profileLabel);
        return false;
      }
      if (entry.disposed || state.tabs.get(entry.id) !== entry || seq !== b.connectSeq || !state.unlocked || state.unloading) {
        return false;
      }
      const ticket = ticketData && ticketData.ticket;
      if (!ticket) return false;
      const ws = new window.WebSocket(browserWsUrlFor(entry.id, session), [BROWSER_WS_PROTO, `conveyor-ticket-${ticket}`]);
      ws.binaryType = 'arraybuffer';
      b.ws = ws;
      ws.addEventListener('open', () => {
        if (b.ws !== ws || entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) {
          try { ws.close(); } catch { /* closing stale */ }
          return;
        }
        clearBrowserReconnectTimer(b);
        b.reconnectAttempts = 0;
        b.lastCloseCode = null;
        b.connected = true;
        renderTabs(entry);
        if (b.open || wantStream) syncStreamState(entry);
        // Wait for the server's first ready status/tabs event before flushing pendingOpenUrl:
        // start failures arrive as HTTP 101 + Close(1011) after browsers still fire open.
      });
      ws.addEventListener('message', (ev) => {
        if (b.ws !== ws || entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
        if (typeof ev.data === 'string') {
          try { handleServerJson(entry, JSON.parse(ev.data)); } catch { /* ignore malformed event */ }
        } else if (b.annotating) {
          // Freeze the canvas in place while annotating; keep acking so the stream queue never stalls.
          send(b, { type: 'ack', count: 1 });
        } else if (b.renderer) {
          b.renderer.handlePacket(ev.data);
        }
      });
      ws.addEventListener('close', (ev) => {
        if (b.ws !== ws) return;
        b.ws = null;
        b.connected = false;
        b.streamActive = false;
        clearBrowserReconnectTimer(b);
        for (const w of b.snapWaiters.values()) w.reject(new Error('browser socket closed'));
        b.snapWaiters.clear();
        renderTabs(entry);
        const code = ev && Number.isInteger(ev.code) ? ev.code : null;
        if (code === 1012 && canReconnectBrowser(entry)) {
          b.lastCloseCode = 1012;
          b.reconnectAttempts += 1;
          setStatus(b, isRemoteSession(sessionOf(entry.id)) ? 'Reconnecting to remote browser...' : 'Reconnecting to browser...', b.profileLabel);
          scheduleBrowserReconnect(entry);
        } else if (code !== 1012 && !entry.disposed && state.tabs.get(entry.id) === entry && state.unlocked && !state.unloading) {
          b.lastCloseCode = null;
          b.reconnectAttempts = 0;
          const reason = ev && typeof ev.reason === 'string' ? ev.reason.trim() : '';
          setStatus(b, reason ? `Could not connect to the browser. ${reason}` : 'Could not connect to the browser.', b.profileLabel);
        }
      });
      return true;
    }

    function openBrowser(entry, opts) {
      if (!entry || entry.disposed) return false;
      const b = entry.browser;
      if (!b) return false;
      const options = opts || {};
      b.open = true;
      b.hasBadge = false;
      if (touchApi) touchApi.hideAgentChip(b, false);
      if (options.initialUrl) b.pendingOpenUrl = options.initialUrl;
      syncPaneLayout(entry);
      syncToolbar();
      if (typeof actions.syncChatToggles === 'function') actions.syncChatToggles();
      if (typeof actions.syncTouchBar === 'function') actions.syncTouchBar();
      if (typeof actions.fitAndResize === 'function') actions.fitAndResize(entry);
      connectBrowserWs(entry, true);
      if (options.stealFocus && window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') {
        window.DASH_FOCUS.focusQuiet(b.canvas);
      }
      return true;
    }

    function hideBrowser(entry, { dismissed = true } = {}) {
      const b = entry && entry.browser;
      if (!b || !b.open) return false;
      b.open = false;
      b.maximized = false;
      b.menuPop.hidden = true;
      if (dismissed) b.dismissed = true;
      if (b.kbdProxy && document.activeElement === b.kbdProxy && typeof b.kbdProxy.blur === 'function') {
        b.kbdProxy.blur();
      }
      b.kbdFocused = false;
      b.kbdComposing = false;
      if (b.btnKbd) b.btnKbd.classList.remove('browser-btn-on');
      if (annot) annot.exitAnnot(entry, b);
      clearAutoOpenTimer(b);
      clearBrowserReconnectTimer(b);
      b.reconnectAttempts = 0;
      b.lastCloseCode = null;
      syncPaneLayout(entry);
      syncToolbar();
      if (typeof actions.syncChatToggles === 'function') actions.syncChatToggles();
      if (typeof actions.syncTouchBar === 'function') actions.syncTouchBar();
      if (typeof actions.fitAndResize === 'function') actions.fitAndResize(entry);
      return true;
    }

    function toggleActive() {
      const entry = state.activeId ? state.tabs.get(state.activeId) : null;
      if (!entry) return false;
      if (entry.browser && entry.browser.open) return hideBrowser(entry);
      return openBrowser(entry, { stealFocus: false });
    }

    function openUrlFromLink(entry, url) {
      if (!entry) return false;
      const b = entry.browser;
      if (!b) return false;
      if (b.connected) send(b, { type: 'nav', action: 'open', url });
      return openBrowser(entry, { stealFocus: false, initialUrl: b.connected ? '' : url });
    }

    function buildBrowserDom(entry) {
      const root = document.createElement('section');
      root.className = 'pane-browser';
      root.setAttribute('aria-label', 'Virtual Browser');
      root.hidden = true;

      const resizer = document.createElement('div');
      resizer.className = 'browser-resizer';
      resizer.setAttribute('role', 'separator');
      resizer.setAttribute('aria-orientation', 'vertical');
      resizer.setAttribute('aria-label', 'Resize browser dock');
      resizer.tabIndex = 0;
      resizer.hidden = true;

      const tabsRow = document.createElement('div');
      tabsRow.className = 'browser-tabs';
      const tabList = document.createElement('div');
      tabList.className = 'browser-tab-list';
      tabList.setAttribute('role', 'tablist');
      const btnNewTab = mkBtn('+', 'browser-tab-add', 'New tab');
      const tabsRight = document.createElement('div');
      tabsRight.className = 'browser-tabs-right';
      const btnToTerm = mkBtn('← Terminal', 'browser-btn', 'Return to terminal');
      const btnMax = mkBtn('Maximize', 'browser-btn', 'Maximize browser pane');
      const btnHide = mkBtn('Hide', 'browser-btn', 'Hide browser');
      tabsRight.append(btnToTerm, btnMax, btnHide);
      tabsRow.append(tabList, btnNewTab, tabsRight);

      const bar = document.createElement('div');
      bar.className = 'browser-bar';
      const btnBack = mkBtn('Back', 'browser-btn', 'Back');
      const btnForward = mkBtn('Forward', 'browser-btn', 'Forward');
      const btnReload = mkBtn('Reload', 'browser-btn', 'Reload');
      const urlForm = document.createElement('form');
      urlForm.className = 'browser-url-form';
      const localPill = document.createElement('span');
      localPill.className = 'browser-pill';
      localPill.textContent = 'LOCAL';
      localPill.hidden = true;
      const urlInput = document.createElement('input');
      urlInput.type = 'text';
      urlInput.className = 'browser-url-input';
      urlInput.placeholder = 'http://localhost:5173/';
      urlInput.setAttribute('aria-label', 'Browser URL');
      urlForm.append(localPill, urlInput);
      const btnSnap = mkBtn('Snap', 'browser-btn', 'Snap screenshot');
      const btnAnnot = mkBtn('Annotate', 'browser-btn', 'Annotate screenshot');
      const btnMenu = mkBtn('⋯', 'browser-btn', 'Browser menu');
      bar.append(btnBack, btnForward, btnReload, urlForm, btnSnap, btnAnnot, btnMenu);

      const statusStrip = document.createElement('div');
      statusStrip.className = 'browser-strip browser-strip-info';
      const sDot = document.createElement('span');
      sDot.className = 'browser-strip-dot';
      const statusText = document.createElement('span');
      statusText.textContent = 'Idle · click or navigate to start';
      const sRight = document.createElement('div');
      sRight.className = 'browser-strip-right';
      const profilePill = document.createElement('span');
      profilePill.className = 'browser-pill browser-pill-done';
      profilePill.textContent = 'Profile 1';
      const codecLabel = document.createElement('span');
      codecLabel.className = 'browser-muted browser-mono';
      codecLabel.textContent = 'JPEG';
      sRight.append(profilePill, codecLabel);
      statusStrip.append(sDot, statusText, sRight);

      const dialogBar = document.createElement('div');
      dialogBar.className = 'browser-strip browser-strip-warn';
      dialogBar.hidden = true;
      const dialogText = document.createElement('span');
      const dialogInput = document.createElement('input');
      dialogInput.type = 'text';
      dialogInput.className = 'browser-inline-input';
      dialogInput.hidden = true;
      const dialogRight = document.createElement('div');
      dialogRight.className = 'browser-strip-right';
      const dialogCancel = mkBtn('Cancel', 'browser-btn');
      const dialogOk = mkBtn('OK', 'browser-btn browser-btn-p');
      dialogRight.append(dialogCancel, dialogOk);
      dialogBar.append(dialogText, dialogInput, dialogRight);

      const authBar = document.createElement('form');
      authBar.className = 'browser-strip browser-strip-auth';
      authBar.hidden = true;
      const authText = document.createElement('span');
      const authUser = document.createElement('input');
      authUser.type = 'text'; authUser.placeholder = 'Username'; authUser.className = 'browser-inline-input';
      const authPass = document.createElement('input');
      authPass.type = 'password'; authPass.placeholder = 'Password'; authPass.className = 'browser-inline-input';
      const authRight = document.createElement('div');
      authRight.className = 'browser-strip-right';
      const authCancel = mkBtn('Cancel', 'browser-btn');
      const authSubmit = mkBtn('Sign in', 'browser-btn browser-btn-p');
      authSubmit.type = 'submit';
      authRight.append(authCancel, authSubmit);
      authBar.append(authText, authUser, authPass, authRight);

      const annotBar = document.createElement('div');
      annotBar.className = 'browser-strip browser-strip-annot';
      const toolSeg = document.createElement('div');
      toolSeg.className = 'browser-seg';
      const toolBtns = {};
      for (const [id, label] of [['box', 'Box'], ['arrow', 'Arrow'], ['pen', 'Pen'], ['pin', 'Pin']]) {
        const tb = mkBtn(label, id === 'box' ? 'active' : '');
        toolBtns[id] = tb;
        toolSeg.append(tb);
      }
      const swatchWrap = document.createElement('div');
      swatchWrap.style.display = 'inline-flex';
      swatchWrap.style.gap = '4px';
      const swatchBtns = [];
      const swatches = annotApi ? annotApi.SWATCHES : [{ id: 'red', label: 'Red', color: '#ff5c5c' }];
      for (const sw of swatches) {
        const sb = document.createElement('button');
        sb.type = 'button';
        sb.className = `browser-swatch${sw.id === 'red' ? ' active' : ''}`;
        sb.style.backgroundColor = sw.color;
        sb.setAttribute('aria-label', sw.label);
        sb.dataset.color = sw.color;
        swatchBtns.push(sb);
        swatchWrap.append(sb);
      }
      const btnUndo = mkBtn('Undo', 'browser-btn');
      const btnClear = mkBtn('Clear', 'browser-btn');
      const btnAnnotCancel = mkBtn('Cancel', 'browser-btn');
      const btnInsertTerm = mkBtn('Insert in Terminal', 'browser-btn');
      const btnAttachChat = mkBtn('Attach to Chat', 'browser-btn browser-btn-p');
      annotBar.append(toolSeg, swatchWrap, btnUndo, btnClear, btnAnnotCancel, btnInsertTerm, btnAttachChat);

      const pinTray = document.createElement('div');
      pinTray.className = 'browser-pin-tray';
      pinTray.hidden = true;

      const stage = document.createElement('div');
      stage.className = 'browser-stage';
      const canvas = document.createElement('canvas');
      canvas.className = 'browser-canvas';
      canvas.tabIndex = 0;
      canvas.width = 1280;
      canvas.height = 800;
      const cursorEl = document.createElement('div');
      cursorEl.className = 'browser-agent-cursor';
      cursorEl.hidden = true;
      const rippleEl = document.createElement('div');
      rippleEl.className = 'browser-click-ripple';
      rippleEl.hidden = true;
      const nativePicker = document.createElement('div');
      nativePicker.className = 'browser-native-picker';
      nativePicker.hidden = true;
      const annotSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      annotSvg.setAttribute('class', 'browser-annot-svg');
      function setAnnotHidden(hidden) {
        annotBar.hidden = hidden;
        annotSvg.toggleAttribute('hidden', hidden);
      }
      setAnnotHidden(true);

      const missingEl = document.createElement('div');
      missingEl.className = 'browser-missing';
      missingEl.hidden = true;
      const missingTitle = document.createElement('strong');
      missingTitle.textContent = 'Browser not installed';
      const missingHint = document.createElement('div');
      missingHint.className = 'browser-muted';
      const missingActs = document.createElement('div');
      missingActs.style.display = 'inline-flex';
      missingActs.style.gap = '6px';
      const btnInstall = mkBtn('Check again', 'browser-btn browser-btn-p');
      const btnMissingDismiss = mkBtn('Dismiss', 'browser-btn');
      missingActs.append(btnInstall, btnMissingDismiss);
      missingEl.append(missingTitle, missingHint, missingActs);
      stage.append(canvas, cursorEl, rippleEl, nativePicker, annotSvg, missingEl);

      const menuPop = document.createElement('div');
      menuPop.className = 'browser-menu-pop browser-pop';
      menuPop.hidden = true;
      const menuProfileRow = document.createElement('div');
      menuProfileRow.className = 'browser-menu-row';
      const menuProfileLabel = document.createElement('span');
      menuProfileLabel.className = 'browser-muted';
      menuProfileLabel.textContent = 'Profile slot';
      const menuProfile = document.createElement('span');
      menuProfile.className = 'browser-pill browser-pill-done';
      menuProfile.textContent = 'Profile 1';
      menuProfileRow.append(menuProfileLabel, menuProfile);
      const autoLabel = document.createElement('label');
      autoLabel.className = 'browser-menu-row';
      const autoText = document.createElement('span');
      autoText.textContent = 'Open automatically';
      const autoChk = document.createElement('input');
      autoChk.type = 'checkbox';
      autoChk.checked = readAutoOpenPref();
      autoLabel.append(autoText, autoChk);
      const sep = document.createElement('div');
      sep.className = 'browser-menu-sep';
      const btnClearData = mkBtn('Clear browsing data', 'browser-btn');
      const btnCloseBrowser = mkBtn('Close browser', 'browser-btn browser-btn-bad');
      const btnMenuInstall = mkBtn('Install browser', 'browser-btn');
      btnMenuInstall.hidden = true;
      menuPop.append(menuProfileRow, autoLabel, sep, btnClearData, btnCloseBrowser, btnMenuInstall);

      root.append(tabsRow, bar, statusStrip, dialogBar, authBar, annotBar, pinTray, stage, menuPop);
      entry.pane.append(resizer, root);

      const b = {
        root, resizer, tabList, btnNewTab, btnToTerm, btnMax, btnHide,
        btnBack, btnForward, btnReload, urlForm, urlInput, localPill,
        btnSnap, btnAnnot, btnMenu, statusText, profilePill,
        dialogBar, dialogText, dialogInput, dialogCancel, dialogOk, dialogType: null,
        authBar, authText, authUser, authPass, authCancel, authSubmit,
        setAnnotHidden, pinTray, annotSvg, canvas, nativePicker, missingEl, missingTitle, missingHint, btnMenuInstall,
        menuPop, menuProfile, autoChk,
        ws: null, connected: false, streamActive: false, open: false, maximized: false, dismissed: false,
        browserMissing: false, hasBadge: false, autoOpenedOnce: false, autoOpenTimer: null,
        tabs: [], activeTargetId: null, activeUrl: '', pendingOpenUrl: '',
        profileLabel: 'Profile 1', connectSeq: 0, snapSeq: 0, snapWaiters: new Map(),
        reconnectTimer: null, reconnectAttempts: 0, lastCloseCode: null,
        annotating: false, annotTool: 'box', annotColor: '#ff5c5c', annotItems: [], annotDraft: null, annotPinSeq: 0,
        renderer: null, waitingMove: null,
      };
      b.renderer = inputApi ? inputApi.createBrowserRenderer(canvas, cursorEl, rippleEl, (n) => send(b, { type: 'ack', count: n })) : null;
      if (inputApi) inputApi.bindBrowserInput(b, (p) => send(b, p), markActivity);
      if (annot) annot.bindAnnotEvents(entry, b);
      if (touchApi) {
        touchApi.buildTouchDom(b);
        entry.pane.insertBefore(b.chipBar, resizer);
        bar.insertBefore(b.btnViewport, btnSnap);
        menuPop.insertBefore(b.menuVpBtn, sep);
        root.insertBefore(b.chooserBar, annotBar);
        root.append(b.fileInput, b.kbdProxy, b.dlDrawer, b.mobileBar);
        touchApi.bindTouchControls(entry, b, {
          state, actions, send: (p) => send(b, p), markActive: markActivity, openBrowser, sessionOf,
        });
      }

      btnNewTab.addEventListener('click', () => send(b, { type: 'nav', action: 'newTab', url: 'about:blank' }));
      btnToTerm.addEventListener('click', () => hideBrowser(entry));
      btnHide.addEventListener('click', () => hideBrowser(entry));
      btnMax.addEventListener('click', () => { b.maximized = !b.maximized; syncPaneLayout(entry); });
      btnBack.addEventListener('click', () => send(b, { type: 'nav', action: 'back' }));
      btnForward.addEventListener('click', () => send(b, { type: 'nav', action: 'forward' }));
      btnReload.addEventListener('click', () => {
        if (!send(b, { type: 'nav', action: 'reload' })) {
          setStatus(b, 'Connecting…', b.profileLabel);
          connectBrowserWs(entry, true);
        }
      });
      urlForm.addEventListener('submit', (ev) => {
        ev.preventDefault();
        const raw = (urlInput.value || '').trim();
        if (!raw) return;
        const target = /^[a-z][a-z0-9+.-]*:/i.test(raw) ? raw : `http://${raw}`;
        if (!send(b, { type: 'nav', action: 'open', url: target })) {
          b.pendingOpenUrl = target;
          setStatus(b, 'Connecting…', b.profileLabel);
          connectBrowserWs(entry, true);
        }
      });
      btnMenu.addEventListener('click', () => { menuPop.hidden = !menuPop.hidden; });
      autoChk.addEventListener('change', () => writeAutoOpenPref(autoChk.checked));
      btnClearData.addEventListener('click', () => { menuPop.hidden = true; send(b, { type: 'clear' }); });
      btnCloseBrowser.addEventListener('click', () => { menuPop.hidden = true; send(b, { type: 'close' }); });
      btnMenuInstall.addEventListener('click', () => { menuPop.hidden = true; b.missingEl.hidden = false; });
      btnMissingDismiss.addEventListener('click', () => { b.missingEl.hidden = true; });
      btnInstall.addEventListener('click', () => {
        if (!send(b, { type: 'install' })) {
          b.browserMissing = false;
          b.missingEl.hidden = true;
          clearBrowserReconnectTimer(b);
          connectBrowserWs(entry, b.open);
        }
      });

      dialogOk.addEventListener('click', () => {
        send(b, { type: 'dialog', action: 'accept', ...(b.dialogType === 'prompt' ? { text: dialogInput.value } : {}) });
        dialogBar.hidden = true;
      });
      dialogCancel.addEventListener('click', () => {
        send(b, { type: 'dialog', action: 'dismiss' });
        dialogBar.hidden = true;
      });
      authBar.addEventListener('submit', (ev) => {
        ev.preventDefault();
        send(b, { type: 'auth', action: 'submit', username: authUser.value, password: authPass.value });
        authPass.value = '';
        authBar.hidden = true;
      });
      authCancel.addEventListener('click', () => {
        send(b, { type: 'auth', action: 'cancel' });
        authPass.value = '';
        authBar.hidden = true;
      });

      btnSnap.addEventListener('click', () => {
        if (!annot) return;
        annot.doSnap(entry, b, () => requestSnap(b)).catch((err) => {
          if (actions.showNotice) actions.showNotice(err && err.message ? err.message : 'Snap failed.', entry.id, true);
        });
      });
      btnAnnot.addEventListener('click', () => {
        if (!annot) return;
        if (b.annotating) annot.exitAnnot(entry, b);
        else annot.enterAnnot(entry, b);
      });
      for (const [id, tb] of Object.entries(toolBtns)) {
        tb.addEventListener('click', () => {
          b.annotTool = id;
          for (const [oid, ob] of Object.entries(toolBtns)) ob.classList.toggle('active', oid === id);
        });
      }
      for (const sb of swatchBtns) {
        sb.addEventListener('click', () => {
          b.annotColor = sb.dataset.color || '#ff5c5c';
          for (const osb of swatchBtns) osb.classList.toggle('active', osb === sb);
        });
      }
      btnUndo.addEventListener('click', () => { if (annot) annot.undo(b); });
      btnClear.addEventListener('click', () => { if (annot) annot.clear(b); });
      btnAnnotCancel.addEventListener('click', () => { if (annot) annot.exitAnnot(entry, b); });
      btnAttachChat.addEventListener('click', () => {
        if (!annot) return;
        annot.commitAnnot(entry, b, 'chat').catch((err) => {
          if (actions.showNotice) actions.showNotice(err && err.message ? err.message : 'Attach failed.', entry.id, true);
        });
      });
      btnInsertTerm.addEventListener('click', () => {
        if (!annot) return;
        annot.commitAnnot(entry, b, 'terminal').catch((err) => {
          if (actions.showNotice) actions.showNotice(err && err.message ? err.message : 'Insert failed.', entry.id, true);
        });
      });

      resizer.addEventListener('pointerdown', (ev) => {
        if (!b.open || state.splitIds || !isWideDesktop()) return;
        ev.preventDefault();
        const startX = ev.clientX;
        const paneRect = entry.pane.getBoundingClientRect();
        const startPct = parseFloat(entry.pane.style.getPropertyValue('--browser-w')) || 52;
        const onMove = (me) => {
          const dx = startX - me.clientX;
          const pct = Math.max(28, Math.min(72, startPct + (dx / (paneRect.width || 1000)) * 100));
          entry.pane.style.setProperty('--browser-w', `${pct.toFixed(1)}%`);
        };
        const onUp = () => {
          window.removeEventListener('pointermove', onMove);
          window.removeEventListener('pointerup', onUp);
          if (typeof actions.fitAndResize === 'function') actions.fitAndResize(entry);
        };
        window.addEventListener('pointermove', onMove);
        window.addEventListener('pointerup', onUp);
      });

      entry.browser = b;
      return b;
    }

    function initEntry(entry, session) {
      if (!entry || !entry.pane) return;
      buildBrowserDom(entry);
      syncPaneLayout(entry);
      syncToolbar();
      // Listen in idle mode (no Chromium launch, no screencast) so polite auto-open and dot badge work on first agent navigation.
      if (session && session.browserUrl && !session.dead && state.unlocked && !state.unloading) {
        connectBrowserWs(entry, false);
      }
    }

    function disposeEntry(entry) {
      const b = entry && entry.browser;
      if (!b) return;
      clearAutoOpenTimer(b);
      clearBrowserReconnectTimer(b);
      b.connectSeq += 1;
      for (const w of b.snapWaiters.values()) w.reject(new Error('disposed'));
      b.snapWaiters.clear();
      if (b.ws) {
        try { b.ws.close(); } catch { /* closing */ }
        b.ws = null;
      }
      if (b.renderer) b.renderer.dispose();
      if (typeof b.stopTouchMomentum === 'function') b.stopTouchMomentum();
      if (b.chipBar && b.chipBar.parentNode) b.chipBar.parentNode.removeChild(b.chipBar);
      if (b.resizer && b.resizer.parentNode) b.resizer.parentNode.removeChild(b.resizer);
      if (b.root && b.root.parentNode) b.root.parentNode.removeChild(b.root);
      entry.browser = null;
    }

    function onBrowserUrlChange(session) {
      if (!session || !session.browserUrl || session.dead || !state.unlocked || state.unloading) return;
      const entry = state.tabs.get(session.id);
      const b = entry && entry.browser;
      if (!b) return;
      // @conveyor_browser is the internal loopback CDP endpoint, not a navigated page URL:
      // only connect the idle viewer WS so real Page.frameNavigated events drive the chip/badge.
      if (!b.ws && !b.connected) connectBrowserWs(entry, b.open);
    }

    function isKbdFocused() {
      const entry = state.activeId ? state.tabs.get(state.activeId) : null;
      return Boolean(entry && entry.browser && entry.browser.open && entry.browser.kbdFocused);
    }

    const onActivity = () => markActivity();
    const onResize = () => syncAllLayouts();
    document.addEventListener('keydown', onActivity, true);
    document.addEventListener('pointerdown', onActivity, true);
    window.addEventListener('resize', onResize);

    return {
      initEntry,
      disposeEntry,
      openBrowser,
      hideBrowser,
      toggleActive,
      openUrlFromLink,
      connectBrowserWs,
      syncToolbar,
      syncPaneLayout,
      syncAllLayouts,
      onBrowserUrlChange,
      isKbdFocused,
      isOpen: (entry) => Boolean(entry && entry.browser && entry.browser.open),
      isFullPane,
      handleEscape: () => {
        const entry = state.activeId ? state.tabs.get(state.activeId) : null;
        const b = entry && entry.browser;
        if (!b || !b.open) return false;
        if (!b.menuPop.hidden) { b.menuPop.hidden = true; return true; }
        if (b.annotating && annot) { annot.exitAnnot(entry, b); return true; }
        return false;
      },
      cleanup: () => {
        document.removeEventListener('keydown', onActivity, true);
        document.removeEventListener('pointerdown', onActivity, true);
        window.removeEventListener('resize', onResize);
        for (const entry of state.tabs.values()) disposeEntry(entry);
      },
    };
  }

  window.DASH_TERM_BROWSER = Object.freeze({
    BROWSER_WS_PROTO,
    AUTO_OPEN_KEY,
    AUTO_OPEN_IDLE_MS,
    isBrowserTarget,
    isRemoteSession,
    isLocalUrl,
    shouldRouteLinkToBrowser,
    readAutoOpenPref,
    writeAutoOpenPref,
    shouldPoliteAutoOpen,
    browserWsUrlFor,
    createTermBrowser,
  });
})();
