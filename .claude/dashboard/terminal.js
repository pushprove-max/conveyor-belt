// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, xterm.js adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const WS_PROTO = 'conveyor-term-v1';
  const WS_TICKET_PREFIX = 'conveyor-ticket-';

  function parseOpenParam(search) { return window.DASH_TERM_CHROME.parseOpenParam(search); }

  function wsUrlForSession(sid, loc) {
    const proto = loc.protocol === 'http:' ? 'ws:' : 'wss:';
    return `${proto}//${loc.host}/ws/term/${encodeURIComponent(sid)}`;
  }

  function byId(id) { return document.getElementById(id); }

  function focusQuiet(el) {
    if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') {
      window.DASH_FOCUS.focusQuiet(el);
    }
  }

  function collectEls() {
    return Object.assign(
      window.DASH_TERM_CHROME.collectChromeEls(byId),
      window.DASH_TERM_UI.collectUiEls(byId),
      window.DASH_TERM_MODALS.collectPolicyEls(byId),
      window.DASH_TERM_MODALS.collectTakeoverEls(byId),
      window.DASH_TERM_PULSE.collectPulseEls(byId),
    );
  }

  function createState() {
    return {
      mode: 'off',
      enrolled: false,
      unlocked: false,
      unauth: false,
      me: null,
      meError: '',
      meLoading: false,
      policyOpening: false,
      policyAdmins: [],
      policyAdminsError: '',
      sessions: [],
      targets: [],
      foremen: [],
      foremenError: '',
      hostError: '',
      loadError: '',
      noticeText: '',
      noticeSessionId: null,
      noticeSticky: false,
      researchClis: {},
      activeId: null,
      splitIds: null,
      tabs: new Map(),
      railCollapsed: false,
      railSheetOpen: false,
      openModal: null,
      modalOpener: null,
      newKind: null,
      takeoverRepo: null,
      pendingOpen: parseOpenParam(window.location.search),
      pendingSession: window.DASH_TERM_CHROME.parseSessionParam(window.location.search),
      unloading: false,
      resizeObs: null,
    };
  }

  const els = collectEls();
  const state = createState();
  let termUi = null;
  let termChrome = null;
  let termModals = null;
  let termPulse = null;

  function setText(el, text) { if (el) el.textContent = text; }

  const EXTERNAL_NOTICE = 'Running in another terminal. Use the interactive takeover prompt to take control.';

  function hasLastingError() {
    return Boolean(state.loadError || state.foremenError || state.hostError);
  }

  function restoreLastingError() {
    if (!state.noticeText || state.noticeText === EXTERNAL_NOTICE || !hasLastingError()) return false;
    showNotice('');
    return true;
  }

  function syncNotice() {
    const msg = state.noticeText || state.loadError || state.foremenError || state.hostError || '';
    const wasHidden = els.notice.hidden;
    setText(els.notice, msg);
    els.notice.hidden = !msg;
    if (wasHidden !== els.notice.hidden) fitVisibleEntries();
  }

  function showNotice(text, sessionId, sticky) {
    state.noticeText = text || '';
    state.noticeSessionId = state.noticeText ? (sessionId || null) : null;
    state.noticeSticky = Boolean(state.noticeText && sticky);
    syncNotice();
  }

  function clearNotice() {
    if (state.noticeText && (!state.noticeSticky || hasLastingError())) showNotice('');
  }

  function clearExternalNotice(sessionId) {
    if (state.noticeText === EXTERNAL_NOTICE && (!sessionId || state.noticeSessionId === sessionId)) showNotice('');
    else restoreLastingError();
  }

  function setEntryError(entry, msg) {
    entry.status = 'error';
    entry.errorMessage = msg;
  }

  function setErr(el, text) {
    setText(el, text || '');
    el.hidden = !text;
  }

  function setElInert(el, on) {
    if (!el) return;
    el.inert = on;
    if (on) el.setAttribute('inert', '');
    else el.removeAttribute('inert');
  }

  function syncPanesInert() {
    const pulseSheet = Boolean(termPulse && termPulse.isSheetOpen());
    const on = Boolean(state.openModal) || pulseSheet;
    const historyOpen = Boolean(termUi && termUi.isHistoryOpen());
    setElInert(els.panes, on);
    setElInert(els.paneHost, historyOpen);
    setElInert(els.touchBar, on);
    setElInert(els.tbar, pulseSheet);
    setElInert(els.srail, pulseSheet);
    setElInert(els.sbar, pulseSheet);
    if (termUi) termUi.syncTouchBar();
  }

  function setBackgroundInert(on) {
    setElInert(els.shell, on);
    syncPanesInert();
  }

  function setModalState(modalEl, open, focusTarget) {
    if (open) {
      if (!state.openModal) state.modalOpener = document.activeElement;
      if (state.openModal && state.openModal !== modalEl) state.openModal.hidden = true;
      state.openModal = modalEl;
      modalEl.hidden = false;
      setBackgroundInert(true);
      focusQuiet(focusTarget);
      return;
    }
    if (state.openModal !== modalEl) return;
    modalEl.hidden = true;
    state.openModal = null;
    setBackgroundInert(false);
    const opener = state.modalOpener;
    state.modalOpener = null;
    clearModalSecrets(modalEl);
    restoreFocusAfterModal(opener);
  }

  function clearModalSecrets(modalEl) {
    if (modalEl === els.modalUnlock) {
      els.unlockCode.value = '';
      setErr(els.unlockError, '');
    } else if (modalEl === els.modalNew) {
      state.newKind = null;
      termModals.syncCliOptions();
      setErr(els.newError, '');
    } else if (modalEl === els.modalPolicy) {
      els.policyCode.value = '';
      setErr(els.policyError, '');
      els.policySubmit.disabled = false;
    } else if (modalEl === els.modalTakeover) {
      state.takeoverRepo = null;
      setErr(els.takeoverError, '');
      els.takeoverSubmit.disabled = false;
    } else if (termUi) {
      termUi.clearModalState(modalEl);
    }
  }

  function focusEntry(entry) {
    if (!entry || !entry.adapter || typeof entry.adapter.focusQuiet !== 'function') return;
    entry.adapter.focusQuiet();
  }

  function isVisible(el) {
    return Boolean(el && !el.hidden && !el.disabled && el.closest && !el.closest('[hidden]'));
  }

  function restoreTermFocus(fallbackEl) {
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if (entry && entry.adapter) {
      focusEntry(entry);
      return;
    }
    focusQuiet(fallbackEl);
  }

  function restoreFocusAfterModal(opener) {
    if (opener && opener !== document.body && document.documentElement.contains(opener) && isVisible(opener)) {
      focusQuiet(opener);
      return;
    }
    restoreTermFocus(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
  }

  function renderChrome() {
    termChrome.renderTabs();
    termChrome.renderRail();
    termChrome.renderEmptyState();
    termChrome.renderStatusBar();
    if (termUi) termUi.syncToolbar();
    if (termPulse) termPulse.syncScopeUi();
  }

  async function readErrorText(res, fallback) {
    try {
      const txt = (await res.text()).trim();
      return txt || fallback;
    } catch {
      return fallback;
    }
  }

  async function fetchJson(url, opts) {
    const res = await window.fetch(url, opts);
    if (!res.ok) {
      const text = await readErrorText(res, `Request failed (${res.status})`);
      const err = new Error(text);
      err.status = res.status;
      throw err;
    }
    return res.json();
  }

  async function postJson(url, body) {
    return fetchJson(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
  }

  function applyCapability(data) {
    state.unauth = false;
    state.mode = data.mode || 'off';
    state.enrolled = Boolean(data.enrolled);
    state.unlocked = Boolean(data.unlocked);
    state.sessions = Array.isArray(data.sessions) ? data.sessions : [];
    state.targets = Array.isArray(data.targets) ? data.targets : [];
    state.foremen = Array.isArray(data.foremen) ? data.foremen : [];
    state.foremenError = typeof data.foremenError === 'string' ? data.foremenError : '';
    state.hostError = typeof data.hostError === 'string' ? data.hostError : '';
    state.researchClis = (data.researchClis && typeof data.researchClis === 'object' && !Array.isArray(data.researchClis))
      ? data.researchClis : {};
    if (!state.unlocked) closeAllTabs();
    else if (state.splitIds && !state.splitIds.every((id) => state.sessions.some((s) => s.id === id))) {
      state.splitIds = null;
      syncPaneVisibility();
      syncViewportLayout();
    }
  }

  async function loadTerms() {
    let loaded = false;
    try {
      const data = await fetchJson('/api/terms');
      applyCapability(data);
      loaded = true;
      state.loadError = '';
      if (!restoreLastingError()) syncNotice();
    } catch (err) {
      if (err && err.status === 401) {
        state.unauth = true;
        state.me = null;
        state.meError = '';
        state.policyAdmins = [];
        state.policyAdminsError = '';
      }
      state.loadError = err && err.message ? err.message : 'Could not load terminal status.';
      showNotice('');
    }
    if (loaded && (!state.enrolled || state.mode === 'off')) {
      const mePromise = termModals.loadMe();
      renderChrome();
      await mePromise;
    }
    renderChrome();
    maybeApplyPendingOpen();
  }

  function maybeApplyPendingOpen() {
    if (!state.unlocked || state.openModal) return;
    if (state.pendingSession) {
      const sid = state.pendingSession;
      state.pendingSession = null;
      if (state.sessions.some((s) => s.id === sid)) {
        state.pendingOpen = null;
        activateSession(sid);
        return;
      }
    }
    if (!state.pendingOpen) return;
    const spec = state.pendingOpen;
    state.pendingOpen = null;
    termModals.openNewModal(spec);
  }

  function sendWsJson(entry, payload) {
    const ws = entry && entry.ws;
    if (!ws || ws.readyState !== 1) return;
    ws.send(JSON.stringify(payload));
  }

  function sendWsBinary(entry, bytes) {
    const ws = entry && entry.ws;
    if (!ws || ws.readyState !== 1) return;
    ws.send(bytes);
  }

  function populateCliOptions() { termChrome.populateCliOptions(); }

  function updatePaneHead(entry) { termChrome.updatePaneHead(entry); }

  function fitAndResize(entry) {
    if (!entry || !entry.adapter) return;
    const dims = entry.adapter.fit();
    if (dims && dims.cols && dims.rows) {
      entry.cols = dims.cols;
      entry.rows = dims.rows;
    }
    if (entry.cols && entry.rows) {
      sendWsJson(entry, { type: 'resize', cols: entry.cols, rows: entry.rows });
    }
    updatePaneHead(entry);
    if (entry.id === state.activeId) termChrome.renderStatusBar();
  }

  function fitVisibleEntries() {
    const ids = state.splitIds ? state.splitIds : (state.activeId ? [state.activeId] : []);
    for (const id of ids) fitAndResize(state.tabs.get(id));
  }

  function ensurePaneEntry(session) {
    let entry = state.tabs.get(session.id);
    if (entry) return entry;
    const pane = document.createElement('section');
    pane.className = 'pane';
    pane.dataset.sessionId = session.id;
    pane.hidden = true;
    const head = document.createElement('div');
    head.className = 'pane-head';
    const headLeft = document.createElement('span');
    const headRight = document.createElement('span');
    head.append(headLeft, headRight);
    const canvas = document.createElement('div');
    canvas.className = 'gcanvas';
    pane.append(head, canvas);
    pane.addEventListener('pointerdown', () => focusSplitPane(session.id));
    pane.addEventListener('click', () => focusSplitPane(session.id));
    pane.addEventListener('focusin', () => focusSplitPane(session.id));
    els.paneHost.appendChild(pane);
    entry = {
      id: session.id, pane, headLeft, headRight, canvas,
      adapter: null, mountPromise: null, connectPromise: null, disposed: false,
      ws: null, status: 'idle', errorMessage: '', cols: 80, rows: 24, inputUnsub: null, replyUnsub: null,
      exitOutputLoaded: false, hasOutput: false,
    };
    state.tabs.set(session.id, entry);
    updatePaneHead(entry);
    return entry;
  }

  function syncPaneVisibility() {
    const split = state.splitIds;
    els.shell.classList.toggle('split-mode', Boolean(split));
    for (const [sid, entry] of state.tabs.entries()) {
      const isFirst = Boolean(split && split[0] === sid);
      const isSecond = Boolean(split && split[1] === sid);
      entry.pane.hidden = split ? !(isFirst || isSecond) : sid !== state.activeId;
      entry.pane.classList.toggle('pane-first', isFirst);
      entry.pane.classList.toggle('pane-second', isSecond);
      entry.pane.classList.toggle('pane-focused', Boolean(split && sid === state.activeId));
      updatePaneHead(entry);
    }
  }

  function bindMountedAdapter(entry, adapter, dims) {
    entry.adapter = adapter;
    entry.cols = dims.cols;
    entry.rows = dims.rows;
    entry.inputUnsub = adapter.onUserInput((data) => {
      if (entry.id !== state.activeId) return;
      const out = termUi ? termUi.applyCtrlModifier(data) : data;
      sendWsJson(entry, { type: 'userInput', data: out });
    });
    entry.replyUnsub = adapter.onTermReply((data) => sendWsBinary(entry, new window.TextEncoder().encode(data)));
    termChrome.syncAdapterTheme(entry);
  }

  function safeDisposeAdapter(adapter) {
    if (!adapter) return;
    try { adapter.dispose(); } catch { /* disposing failed or superseded adapter */ }
  }

  function startMount(entry) {
    entry.errorMessage = '';
    if (!window.CT_TERM || typeof window.CT_TERM.createTermAdapter !== 'function') {
      setEntryError(entry, 'Terminal adapter failed to load.');
      return Promise.resolve(false);
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: document });
    const promise = (async () => {
      let dims;
      try {
        dims = await adapter.mount(entry.canvas, {
          terminalOptions: termChrome.mountOptions(entry),
        });
      } catch (err) {
        safeDisposeAdapter(adapter);
        if (entry.disposed) return false;
        setEntryError(entry, err && err.message ? err.message : 'Could not start terminal renderer.');
        return false;
      } finally {
        if (entry.mountPromise === promise) entry.mountPromise = null;
      }
      if (entry.disposed || state.tabs.get(entry.id) !== entry) {
        safeDisposeAdapter(adapter);
        return false;
      }
      bindMountedAdapter(entry, adapter, dims);
      return true;
    })();
    entry.mountPromise = promise;
    return promise;
  }

  function ensureMounted(entry) {
    if (entry.disposed) return Promise.resolve(false);
    if (entry.adapter) return Promise.resolve(true);
    if (entry.mountPromise) return entry.mountPromise;
    return startMount(entry);
  }

  function attachWsEvents(entry, ws) {
    ws.addEventListener('open', () => {
      if (entry.ws !== ws) return;
      entry.status = 'connected';
      entry.errorMessage = '';
      clearExternalNotice(entry.id);
      renderChrome();
      fitAndResize(entry);
      if (!state.openModal && entry.id === state.activeId && entry.adapter) {
        focusEntry(entry);
      }
    });
    ws.addEventListener('message', (ev) => {
      if (entry.ws !== ws) return;
      termUi.handleWsMessage(entry, ev);
    });
    ws.addEventListener('close', (ev) => {
      if (entry.ws !== ws) return;
      entry.ws = null;
      if (state.unloading) return;
      if (ev && ev.code === 1008) {
        entry.errorMessage = '';
        state.unlocked = false;
        entry.status = 'disconnected';
        clearExternalNotice(entry.id);
        renderChrome();
        return;
      }
      if (entry.status !== 'error') {
        entry.errorMessage = '';
        entry.status = 'disconnected';
      }
      clearExternalNotice(entry.id);
      renderChrome();
      termUi.reconcileClosedSession(entry);
    });
    ws.addEventListener('error', () => {
      if (entry.ws !== ws || state.unloading) return;
      setEntryError(entry, 'Terminal WebSocket connection failed.');
      renderChrome();
    });
  }

  async function runConnectSession(entry) {
    entry.status = 'connecting';
    entry.errorMessage = '';
    restoreLastingError();
    renderChrome();
    let ticketData;
    try {
      ticketData = await postJson('/api/terms/ticket', { sessionId: entry.id });
    } catch (err) {
      if (entry.disposed) return;
      setEntryError(entry, err && err.message ? err.message : 'Could not open terminal ticket.');
      renderChrome();
      return;
    }
    if (entry.disposed || state.tabs.get(entry.id) !== entry) return;
    if (!ticketData || !ticketData.ticket) {
      setEntryError(entry, 'Server returned no terminal ticket.');
      renderChrome();
      return;
    }
    const ws = new window.WebSocket(
      wsUrlForSession(entry.id, window.location),
      [WS_PROTO, WS_TICKET_PREFIX + ticketData.ticket],
    );
    ws.binaryType = 'arraybuffer';
    entry.ws = ws;
    attachWsEvents(entry, ws);
  }

  function connectSession(entry) {
    if (entry.disposed || entry.ws) return Promise.resolve();
    if (entry.connectPromise) return entry.connectPromise;
    const promise = runConnectSession(entry).finally(() => {
      if (entry.connectPromise === promise) entry.connectPromise = null;
    });
    entry.connectPromise = promise;
    return promise;
  }

  function disconnectEntry(entry) {
    if (!entry) return;
    const ws = entry.ws;
    entry.status = 'disconnected';
    entry.errorMessage = '';
    if (ws) {
      entry.ws = null;
      try { ws.close(); } catch { /* closing */ }
    }
    clearExternalNotice(entry.id);
    renderChrome();
  }

  function retryEntry(entry) {
    if (!entry || entry.disposed) return Promise.resolve();
    if (entry.status === 'error' && entry.ws) {
      const ws = entry.ws;
      entry.ws = null;
      try { ws.close(); } catch { /* closing failed socket before retry */ }
    }
    return entry.adapter ? connectSession(entry) : mountAndConnectEntry(entry);
  }

  function removeSession(id) {
    if (state.activeId === id) clearNotice();
    const entry = state.tabs.get(id);
    if (entry) {
      state.tabs.delete(id);
      disposeEntry(entry);
    }
    state.sessions = state.sessions.filter((s) => s.id !== id);
    if (state.splitIds && state.splitIds.includes(id)) {
      const other = state.splitIds.find((sid) => sid !== id) || null;
      state.splitIds = null;
      if (state.activeId === id) state.activeId = other;
    } else if (state.activeId === id) {
      state.activeId = state.tabs.keys().next().value || null;
    }
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    if (state.activeId) {
      const nextEntry = state.tabs.get(state.activeId);
      if (nextEntry && nextEntry.adapter && !state.openModal) focusEntry(nextEntry);
    } else {
      focusQuiet(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
    }
  }

  function focusSplitPane(id) {
    if (!state.splitIds || !state.splitIds.includes(id) || state.activeId === id) return;
    if (termUi) {
      termUi.resetCtrl();
      termUi.closeHistory(false);
    }
    clearNotice();
    state.activeId = id;
    syncPaneVisibility();
    renderChrome();
    const entry = state.tabs.get(id);
    if (entry && entry.adapter && !state.openModal) focusEntry(entry);
  }

  async function mountAndConnectEntry(entry) {
    const ok = await ensureMounted(entry);
    if (!ok || entry.disposed || state.tabs.get(entry.id) !== entry) {
      if (!entry.disposed) renderChrome();
      return;
    }
    fitAndResize(entry);
    const session = state.sessions.find((s) => s.id === entry.id);
    if (session && session.dead) { await termUi.openExitedSession(entry); return; }
    if (entry.status === 'disconnected' || entry.status === 'ended') return;
    await connectSession(entry);
    if (entry.disposed || state.tabs.get(entry.id) !== entry) return;
    if (entry.ws && entry.ws.readyState === 1) {
      fitAndResize(entry);
      if (!state.openModal && state.activeId === entry.id) focusEntry(entry);
    }
  }

  async function activateSession(id) {
    const session = state.sessions.find((s) => s.id === id);
    if (!session) return;
    if (window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth)) setRailSheetOpen(false);
    if (state.splitIds && state.splitIds.includes(id)) {
      focusSplitPane(id);
      return;
    }
    if (termUi && state.activeId !== id) {
      termUi.resetCtrl();
      termUi.closeHistory(false);
    }
    if (state.activeId !== id) clearNotice();
    const entry = ensurePaneEntry(session);
    if (state.splitIds) {
      state.splitIds = state.splitIds.map((sid) => (sid === state.activeId ? id : sid));
    }
    state.activeId = id;
    syncPaneVisibility();
    renderChrome();
    await mountAndConnectEntry(entry);
  }

  function disposeEntry(entry) {
    entry.disposed = true;
    entry.mountPromise = null;
    entry.connectPromise = null;
    const ws = entry.ws;
    entry.ws = null;
    if (ws) {
      try { ws.close(); } catch { /* closing */ }
    }
    if (entry.inputUnsub) entry.inputUnsub();
    entry.inputUnsub = null;
    if (entry.replyUnsub) entry.replyUnsub();
    entry.replyUnsub = null;
    const adapter = entry.adapter;
    entry.adapter = null;
    safeDisposeAdapter(adapter);
    if (entry.pane && entry.pane.parentNode) entry.pane.parentNode.removeChild(entry.pane);
  }

  function closeAllTabs() {
    if (termUi) {
      termUi.resetCtrl();
      termUi.closeHistory(false);
    }
    state.splitIds = null;
    for (const entry of state.tabs.values()) disposeEntry(entry);
    state.tabs.clear();
    state.activeId = null;
    syncPaneVisibility();
    syncViewportLayout();
  }

  async function handleUnlockSubmit(ev) {
    ev.preventDefault();
    setErr(els.unlockError, '');
    const payload = {};
    if (state.mode === 'admin-mfa' && els.unlockCode.value.trim()) payload.code = els.unlockCode.value.trim();
    els.unlockSubmit.disabled = true;
    try {
      await postJson('/api/terms/unlock', payload);
    } catch (err) {
      setErr(els.unlockError, err && err.message ? err.message : 'Unlock failed.');
      els.unlockSubmit.disabled = false;
      return;
    }
    els.unlockSubmit.disabled = false;
    setModalState(els.modalUnlock, false);
    await loadTerms();
  }

  function resetUnlockedState() {
    state.unlocked = false;
    state.sessions = [];
    state.targets = [];
    state.foremen = [];
    state.foremenError = '';
    state.hostError = '';
    state.researchClis = {};
    closeAllTabs();
  }

  async function handleLockClick() {
    if (!state.unlocked) {
      termModals.openUnlockModal();
      return;
    }
    try {
      await postJson('/api/terms/lock', {});
    } catch (err) {
      showNotice(err && err.message ? err.message : 'Could not lock terminals.');
      return;
    }
    resetUnlockedState();
    showNotice('');
    renderChrome();
  }

  async function handleNewSubmit(ev) {
    ev.preventDefault();
    setErr(els.newError, '');
    const repo = els.newProject.value;
    if (!repo) {
      setErr(els.newError, 'Select a project checkout.');
      return;
    }
    const cli = els.newCli.value;
    const payload = window.DASH_TERM_MODALS.buildNewPayload(state.newKind, repo, cli);
    els.newSubmit.disabled = true;
    let session;
    try {
      session = await postJson('/api/terms', payload);
    } catch (err) {
      setErr(els.newError, err && err.message ? err.message : 'Could not start terminal.');
      els.newSubmit.disabled = false;
      return;
    }
    els.newSubmit.disabled = false;
    if (!session || !session.id) {
      setErr(els.newError, 'Server returned no terminal session.');
      return;
    }
    if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
    setModalState(els.modalNew, false);
    await activateSession(session.id);
    if (session.external && state.activeId === session.id) {
      const entry = state.tabs.get(session.id);
      if (entry && entry.status === 'connecting') showNotice(EXTERNAL_NOTICE, session.id);
    }
  }

  function setRailSheetOpen(open) {
    state.railSheetOpen = Boolean(open);
    syncViewportLayout();
  }

  function syncViewportLayout() {
    const railSheet = window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth);
    const wide = window.DASH_TERM_UI.isSplitViewport(window.innerWidth);
    if (state.splitIds && !wide) {
      state.splitIds = null;
      syncPaneVisibility();
    }
    if (!railSheet) state.railSheetOpen = false;
    els.shell.classList.toggle('rail-sheet-open', railSheet && state.railSheetOpen);
    els.shell.classList.toggle('rail-collapsed', !railSheet && state.railCollapsed);
    els.srailBackdrop.hidden = !(railSheet && state.railSheetOpen);
    const expanded = railSheet ? state.railSheetOpen : (!state.railCollapsed && !state.splitIds);
    els.btnRail.setAttribute('aria-expanded', String(expanded));
    els.btnRail.classList.toggle('on', expanded);
    if (termPulse) termPulse.syncLayout();
  }

  function toggleSplit() {
    if (state.splitIds) {
      state.splitIds = null;
      syncPaneVisibility();
      syncViewportLayout();
      renderChrome();
      fitVisibleEntries();
      return;
    }
    if (!state.unlocked || !window.DASH_TERM_UI.isSplitViewport(window.innerWidth)) return;
    const pair = window.DASH_TERM_UI.pickSplitPair(state.sessions, state.activeId);
    if (!pair) return;
    state.splitIds = pair;
    state.activeId = pair[0];
    const entries = pair.map((id) => ensurePaneEntry(state.sessions.find((s) => s.id === id)));
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    for (const entry of entries) mountAndConnectEntry(entry);
  }

  function toggleRail() {
    if (window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth)) {
      setRailSheetOpen(!state.railSheetOpen);
      return;
    }
    if (state.splitIds) {
      state.splitIds = null;
      state.railCollapsed = false;
      syncPaneVisibility();
    } else {
      state.railCollapsed = !state.railCollapsed;
    }
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
  }

  function handleFocusEscape(ev) {
    const kind = window.DASH_TERM_CHROME.focusEscapeKey(ev);
    if (!kind || state.openModal) return false;
    ev.preventDefault();
    ev.stopPropagation();
    const inPanes = els.panes.contains(document.activeElement);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    const preferred = state.splitIds ? els.btnSplit : (state.railCollapsed ? els.btnNew : els.btnRail);
    const target = isVisible(preferred) ? preferred : els.btnNew;
    if (!inPanes) {
      const leaveChrome = kind === 'esc' || ev.shiftKey || document.activeElement === target;
      if (leaveChrome && window.DASH_TERM_CHROME.requestParentFocus()) return true;
      if (kind === 'f6' && entry && entry.adapter) { focusEntry(entry); return true; }
      if (window.DASH_TERM_CHROME.requestParentFocus()) return true;
    }
    focusQuiet(target);
    return true;
  }

  function handleKeydown(ev) {
    if (handleFocusEscape(ev)) return;
    if (termUi && termUi.handleCtrlKeydown(ev)) return;
    if (ev.key === 'Escape' && !ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey) {
      if (state.openModal) {
        ev.preventDefault();
        setModalState(state.openModal, false);
        return;
      }
      if (termPulse && termPulse.handleEscape()) {
        ev.preventDefault();
        return;
      }
      if (state.railSheetOpen) {
        ev.preventDefault();
        setRailSheetOpen(false);
        focusQuiet(els.btnRail);
        return;
      }
      if (termUi && termUi.handleEscape()) ev.preventDefault();
    }
  }

  function wireEvents() {
    els.btnRail.addEventListener('click', toggleRail);
    els.btnRailHide.addEventListener('click', toggleRail);
    els.btnSplit.addEventListener('click', toggleSplit);
    els.srailBackdrop.addEventListener('click', () => setRailSheetOpen(false));
    els.btnNew.addEventListener('click', () => (state.unlocked ? termModals.openNewModal(null) : termModals.openUnlockModal()));
    els.btnRailNew.addEventListener('click', () => (state.unlocked ? termModals.openNewModal(null) : termModals.openUnlockModal()));
    els.emptyNew.addEventListener('click', () => termModals.openNewModal(null));
    els.emptyUnlock.addEventListener('click', () => termModals.openUnlockModal());
    els.btnLock.addEventListener('click', handleLockClick);
    els.btnPolicy.addEventListener('click', () => termModals.openPolicy());
    els.emptyPolicy.addEventListener('click', () => termModals.openPolicy());
    els.policyClose.addEventListener('click', () => setModalState(els.modalPolicy, false));
    els.policyCancel.addEventListener('click', () => setModalState(els.modalPolicy, false));
    els.policyMode.addEventListener('change', () => termModals.syncPolicyFields());
    els.formPolicy.addEventListener('submit', (ev) => termModals.handlePolicySubmit(ev));
    els.unlockClose.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.unlockCancel.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.formUnlock.addEventListener('submit', handleUnlockSubmit);
    els.newClose.addEventListener('click', () => setModalState(els.modalNew, false));
    els.newCancel.addEventListener('click', () => setModalState(els.modalNew, false));
    els.newProject.addEventListener('change', () => {
      termModals.syncCliOptions();
      termModals.updateCliNote();
    });
    els.newCli.addEventListener('change', () => termModals.updateCliNote());
    els.formNew.addEventListener('submit', handleNewSubmit);
    els.takeoverClose.addEventListener('click', () => setModalState(els.modalTakeover, false));
    els.takeoverCancel.addEventListener('click', () => setModalState(els.modalTakeover, false));
    els.formTakeover.addEventListener('submit', (ev) => termModals.handleTakeoverSubmit(ev));
    document.addEventListener('keydown', handleKeydown, true);
    window.addEventListener('resize', () => {
      syncViewportLayout();
      renderChrome();
      termChrome.syncAdaptersFontSize();
      fitVisibleEntries();
    });
    termChrome.watchTheme();
    termChrome.watchFonts(() => fitVisibleEntries());
    window.addEventListener('pagehide', () => {
      state.unloading = true;
      closeAllTabs();
    });
    if (typeof window.ResizeObserver === 'function') {
      state.resizeObs = new window.ResizeObserver(() => fitVisibleEntries());
      state.resizeObs.observe(els.paneHost);
    }
  }

  termModals = window.DASH_TERM_MODALS.createTermModals({
    els,
    state,
    actions: {
      setText,
      setErr,
      showNotice,
      focusQuiet,
      fetchJson,
      postJson,
      renderChrome,
      resetUnlockedState,
      loadTerms,
      setModalState,
      activateSession,
    },
  });
  termChrome = window.DASH_TERM_CHROME.createTermChrome({
    els,
    state,
    actions: {
      setText,
      activateSession,
      openTakeoverModal: (fm) => termModals.openTakeoverModal(fm),
    },
  });
  termUi = window.DASH_TERM_UI.createTermUi({
    els,
    state,
    actions: {
      setText,
      setErr,
      showNotice,
      focusQuiet,
      focusEntry,
      setModalState,
      fetchJson,
      postJson,
      sendWsJson,
      connectSession,
      retryEntry,
      disconnectEntry,
      removeSession,
      applyCapability,
      renderChrome,
      fitAndResize,
      fitVisibleEntries,
      syncPanesInert,
      openUnlockModal: () => termModals.openUnlockModal(),
      isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()),
    },
  });
  termPulse = window.DASH_TERM_PULSE.createTermPulse({
    els,
    state,
    actions: {
      setText,
      focusQuiet,
      syncPanesInert,
      fitVisibleEntries,
      restoreFocus: restoreTermFocus,
      closeRailSheet: () => setRailSheetOpen(false),
    },
  });
  window.DASH_TERM = Object.freeze({ parseOpenParam, wsUrlForSession });
  populateCliOptions();
  syncViewportLayout();
  wireEvents();
  loadTerms();
})();
