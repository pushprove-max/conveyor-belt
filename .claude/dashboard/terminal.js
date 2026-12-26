// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, xterm.js adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const { WS_PROTO, WS_TICKET_PREFIX, wsUrlForSession, cancelPendingConnect } = window.DASH_TERM_WS;
  const { setEntryStatus, switchActive } = window.DASH_TERM_STATE;
  const { parseOpenParam } = window.DASH_TERM_CHROME;

  function focusQuiet(el) {
    if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') {
      window.DASH_FOCUS.focusQuiet(el);
    }
  }

  function collectEls(byId) {
    return Object.assign(
      window.DASH_TERM_CHROME.collectChromeEls(byId),
      window.DASH_TERM_UI.collectUiEls(byId),
      window.DASH_TERM_UPLOAD.collectUploadEls(byId),
      window.DASH_TERM_PASTEBOX.collectPasteBoxEls(byId),
      window.DASH_TERM_MODALS.collectPolicyEls(byId),
      window.DASH_TERM_MODALS.collectTakeoverEls(byId),
      window.DASH_TERM_PULSE.collectPulseEls(byId),
    );
  }

  const els = collectEls(id => document.getElementById(id));
  const state = window.DASH_TERM_STATE.createState();
  let termUi = null;
  const counts = { fits: 0, resizes: 0, bytes: 0 };
  let termChrome = null;
  let termModals = null;
  let termPulse = null;
  const { loadTerms, invalidate, lock, syncPolling } = window.DASH_TERM_STATUS.watchTerms(
    state, fetchJson, readTerms, rows => termChrome.updateActivity(rows), () => termChrome.syncNotice(),
  );

  function setText(el, text) { if (el) el.textContent = text; }

  function restoreLastingError() { return termChrome.restoreLastingError(); }

  function showNotice(text, sessionId, sticky) { termChrome.showNotice(text, sessionId, sticky); }

  function clearNotice() { termChrome.clearNotice(); }

  function clearExternalNotice(sessionId) { termChrome.clearExternalNotice(sessionId); }

  function activeHooks() {
    return {
      clearNotice,
      resetTouch: () => termUi?.resetForTabChange(),
      closeHistory: (restore) => { if (termUi) termUi.closeHistory(restore); },
      saveLastSession: window.DASH_TERM_CHROME.writeLastSession,
    };
  }

  function setEntryError(entry, msg) { setEntryStatus(entry, 'error', msg); }

  function setErr(el, text) {
    setText(el, text || '');
    el.hidden = !text;
  }

  function syncPanesInert() { termChrome.syncPanesInert(); }

  function setModalState(modalEl, open, focusTarget, opener) { termChrome.setModalState(modalEl, open, focusTarget, opener); }

  function focusEntry(entry) { termChrome.focusEntry(entry); }

  function isVisible(el) { return termChrome.isVisible(el); }

  function restoreTermFocus(fallbackEl) { termChrome.restoreTermFocus(fallbackEl); }

  function renderChrome() {
    syncPolling();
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
    const result = await fetchJson(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (url === '/api/terms') invalidate();
    return result;
  }

  function pruneDeadTabs(liveIds, keepId) {
    let changed = false;
    for (const [id, entry] of [...state.tabs.entries()]) {
      if (liveIds.has(id) || id === keepId) continue;
      state.tabs.delete(id);
      disposeEntry(entry);
      changed = true;
    }
    return changed;
  }

  function applyCapability(data, opts) {
    state.unauth = false;
    Object.assign(state, window.DASH_TERM_CHROME.parseCapability(data));
    if (!state.unlocked) {
      closeAllTabs();
      return;
    }
    const keepId = opts && opts.keepId ? opts.keepId : null;
    const liveIds = new Set(state.sessions.map((s) => s.id));
    let changed = pruneDeadTabs(liveIds, keepId);
    let nextId = state.activeId;
    if (state.splitIds && !state.splitIds.every((id) => liveIds.has(id))) {
      const survivor = state.splitIds.find((id) => state.tabs.has(id)) || null;
      state.splitIds = null;
      if (state.activeId && !state.tabs.has(state.activeId)) nextId = survivor || state.tabs.keys().next().value || null;
      changed = true;
    } else if (state.activeId && !state.tabs.has(state.activeId)) {
      nextId = state.tabs.keys().next().value || null;
      changed = true;
    }
    const shouldReconnect = switchActive(state, nextId, 'prune', activeHooks());
    if (changed) {
      syncPaneVisibility();
      syncViewportLayout();
    }
    if (shouldReconnect) reconnectIfIdle(state.tabs.get(state.activeId));
  }

  async function readTerms(current, locked) {
    let loaded = false;
    try {
      const data = locked || await fetchJson('/api/terms');
      if (!current()) return;
      applyCapability(data);
      loaded = true;
      state.loadError = '';
      if (!restoreLastingError()) termChrome.syncNotice();
    } catch (err) {
      if (!current()) return;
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
      if (!current()) return;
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

  function populateCliOptions() { termChrome.populateCliOptions(); }

  function updatePaneHead(entry) { termChrome.updatePaneHead(entry); }

  function fitAndResize(entry) {
    if (!entry || !entry.adapter || !isEntryVisible(entry) || (entry.pane && entry.pane.hidden)) return;
    if (window.DASH_TERM_UI.isHiddenViewport(window.innerWidth, window.innerHeight)) return;
    counts.fits += 1;
    const dims = entry.adapter.fit();
    if (!dims || !dims.cols || !dims.rows) return;
    entry.cols = dims.cols;
    entry.rows = dims.rows;
    if (!entry.lastResize || entry.lastResize.cols !== entry.cols || entry.lastResize.rows !== entry.rows) {
      const resize = { type: 'resize', cols: entry.cols, rows: entry.rows };
      if (window.DASH_TERM_WS.sendWsJson(entry, resize)) {
        entry.lastResize = resize;
        counts.resizes += 1;
      }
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
      ws: null, status: 'idle', errorMessage: '', cols: 80, rows: 24, inputUnsub: null, replyUnsub: null, progress: null, progressUnsub: null, programStatusUnsub: null, blurUnsub: null,
      exitOutputLoaded: false, hasOutput: false, exitStatus: null, programStatus: null, connectSeq: 0, reconnectAttempts: 0, reconnectTimer: null,
      pendingAckBytes: 0, ackTimer: null,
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
      window.DASH_TERM_WS.sendWsJson(entry, { type: 'userInput', data: out });
    });
    entry.replyUnsub = adapter.onTermReply((data) => (
      window.DASH_TERM_WS.sendWsBinary(entry, new window.TextEncoder().encode(data))
    ));
    entry.progressUnsub = adapter.onProgressChange((p) => termChrome.setEntryProgress(entry, p));
    entry.programStatusUnsub = termChrome.bindProgramStatus(entry, adapter);
    entry.blurUnsub = typeof adapter.onBlur === 'function' ? adapter.onBlur(() => { if (termUi) termUi.handleTextareaBlur(entry.id); }) : null;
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
    const session = state.sessions.find((s) => s.id === entry.id);
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: document, sessionId: entry.id, sessionHost: session && session.host, onPasteShortcut: (ev) => termUi.handlePasteShortcut(ev), onNotice: (text, sticky) => { if (entry.id === state.activeId) showNotice(text, null, Boolean(sticky)); } });
    const promise = (async () => {
      let dims;
      try {
        dims = await adapter.mount(entry.canvas, {
          webgl: !window.DASH_TERM_UI.isCoarsePointer(window),
          terminalOptions: termChrome.mountOptions(entry),
          inputMode: termUi.desiredInputMode(entry.id),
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

  function isEntryVisible(entry) {
    if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
    return state.splitIds ? state.splitIds.includes(entry.id) : entry.id === state.activeId;
  }

  function reconnectIfIdle(entry) {
    if (!entry || entry.disposed || entry.ws || entry.connectPromise || entry.status !== 'idle') return;
    if (!state.unlocked || state.unloading || !state.sessions.some((s) => s.id === entry.id)) return;
    mountAndConnectEntry(entry);
  }

  function scheduleReconnect(entry) {
    if (!entry || entry.disposed || state.unloading || !state.unlocked || entry.ws) return;
    if (state.tabs.get(entry.id) !== entry) return;
    if (entry.status === 'ended' || entry.status === 'exited' || entry.status === 'error') return;
    window.DASH_TERM_WS.clearReconnectTimer(entry);
    const ui = window.DASH_TERM_UI;
    if (entry.reconnectAttempts >= ui.RECONNECT_MAX_ATTEMPTS) {
      setEntryStatus(entry, 'disconnected');
      renderChrome();
      return;
    }
    entry.reconnectAttempts += 1;
    const delay = ui.reconnectDelayMs(entry.reconnectAttempts);
    setEntryStatus(entry, 'connecting');
    renderChrome();
    entry.reconnectTimer = window.setTimeout(() => {
      entry.reconnectTimer = null;
      if (entry.disposed || state.unloading || !state.unlocked || entry.ws) return;
      if (state.tabs.get(entry.id) !== entry) return;
      if (entry.status === 'ended' || entry.status === 'exited' || entry.status === 'disconnected') return;
      connectSession(entry);
    }, delay);
  }

  function attachWsEvents(entry, ws) {
    ws.addEventListener('open', () => {
      if (entry.ws !== ws) return;
      entry.lastResize = null;
      window.DASH_TERM_WS.clearReconnectTimer(entry);
      setEntryStatus(entry, 'connected');
      clearExternalNotice(entry.id);
      renderChrome();
      fitAndResize(entry);
      if (!state.openModal && entry.id === state.activeId && entry.adapter) {
        focusEntry(entry);
      }
    });
    ws.addEventListener('message', (ev) => {
      if (entry.ws !== ws) return;
      if (typeof ev.data !== 'string') counts.bytes += ev.data.byteLength;
      termUi.handleWsMessage(entry, ev);
    });
    ws.addEventListener('close', (ev) => {
      if (entry.ws !== ws) return;
      entry.ws = null;
      entry.progress = null;
      entry.programStatus = null;
      window.DASH_TERM_WS.clearReconnectTimer(entry);
      window.DASH_TERM_WS.clearPendingAck(entry);
      if (state.unloading) return;
      if (ev && ev.code === 1008) {
        lock();
        setEntryStatus(entry, 'disconnected');
        clearExternalNotice(entry.id);
        renderChrome();
        return;
      }
      if (entry.status !== 'error' || (ev && ev.code === 1006)) {
        setEntryStatus(entry, state.unlocked ? 'connecting' : 'disconnected');
      }
      clearExternalNotice(entry.id);
      renderChrome();
      if (entry.status === 'connecting') termUi.reconcileClosedSession(entry);
    });
    ws.addEventListener('error', () => {
      if (entry.ws !== ws || state.unloading) return;
      window.DASH_TERM_WS.clearReconnectTimer(entry);
      setEntryError(entry, 'Terminal WebSocket connection failed.');
      renderChrome();
    });
  }

  async function runConnectSession(entry) {
    const seq = (entry.connectSeq += 1);
    setEntryStatus(entry, 'connecting');
    restoreLastingError();
    renderChrome();
    let ticketData;
    try {
      ticketData = await postJson('/api/terms/ticket', { sessionId: entry.id });
    } catch (err) {
      if (entry.disposed || state.tabs.get(entry.id) !== entry || seq !== entry.connectSeq) return;
      const status = err && err.status;
      if (status !== 401 && status !== 403 && status !== 404
        && entry.reconnectAttempts > 0 && entry.reconnectAttempts < window.DASH_TERM_UI.RECONNECT_MAX_ATTEMPTS) {
        scheduleReconnect(entry);
        return;
      }
      setEntryError(entry, err && err.message ? err.message : 'Could not open terminal ticket.');
      renderChrome();
      return;
    }
    if (entry.disposed || state.tabs.get(entry.id) !== entry || seq !== entry.connectSeq) return;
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
    cancelPendingConnect(entry);
    setEntryStatus(entry, 'disconnected');
    window.DASH_TERM_WS.closeEntryWs(entry);
    if (termUi && (state.activeId === entry.id || termUi.historySessionId() === entry.id)) {
      termUi.resetTouch();
      termUi.closeHistory(false);
    }
    clearExternalNotice(entry.id);
    renderChrome();
  }

  function retryEntry(entry) {
    if (!entry || entry.disposed) return Promise.resolve();
    window.DASH_TERM_WS.clearReconnectTimer(entry);
    entry.reconnectAttempts = 0;
    if (entry.status === 'error') window.DASH_TERM_WS.closeEntryWs(entry);
    return entry.adapter ? connectSession(entry) : mountAndConnectEntry(entry);
  }

  function removeSession(id) {
    invalidate();
    const entry = state.tabs.get(id);
    if (entry) {
      state.tabs.delete(id);
      disposeEntry(entry);
    }
    state.sessions = state.sessions.filter((s) => s.id !== id);
    let nextId = state.activeId;
    if (state.splitIds && state.splitIds.includes(id)) {
      const other = state.splitIds.find((sid) => sid !== id) || null;
      state.splitIds = null;
      if (state.activeId === id) nextId = other;
    } else if (state.activeId === id) {
      nextId = state.tabs.keys().next().value || null;
    }
    const shouldReconnect = switchActive(state, nextId, 'remove', activeHooks());
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    if (state.activeId) {
      const nextEntry = state.tabs.get(state.activeId);
      if (shouldReconnect) reconnectIfIdle(nextEntry);
      if (nextEntry && nextEntry.adapter && !state.openModal) focusEntry(nextEntry);
    } else {
      focusQuiet(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
    }
  }

  function focusSplitPane(id) {
    if (!state.splitIds || !state.splitIds.includes(id) || state.activeId === id) return;
    switchActive(state, id, 'focus-split', activeHooks());
    syncPaneVisibility();
    renderChrome();
    const entry = state.tabs.get(id);
    if (entry && entry.adapter && !state.openModal) focusEntry(entry);
  }

  async function mountAndConnectEntry(entry) {
    const ok = await ensureMounted(entry);
    if (!ok || !isEntryVisible(entry)) {
      if (!entry.disposed) renderChrome();
      return;
    }
    fitAndResize(entry);
    const session = state.sessions.find((s) => s.id === entry.id);
    if (session && session.dead) { await termUi.openExitedSession(entry); return; }
    if (entry.status === 'disconnected' || entry.status === 'ended') return;
    await connectSession(entry);
    if (!isEntryVisible(entry)) return;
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
    const prevId = state.activeId;
    if (prevId && prevId !== id) {
      const prevEntry = state.tabs.get(prevId);
      if (state.splitIds) {
        state.splitIds = state.splitIds.map((sid) => (sid === prevId ? id : sid));
        if (prevEntry) {
          cancelPendingConnect(prevEntry);
          if (window.DASH_TERM_WS.closeEntryWs(prevEntry)) setEntryStatus(prevEntry, 'idle');
        }
      } else if (prevEntry && !prevEntry.ws) {
        cancelPendingConnect(prevEntry);
      }
    }
    const entry = ensurePaneEntry(session);
    switchActive(state, id, 'activate', activeHooks());
    syncPaneVisibility();
    renderChrome();
    await mountAndConnectEntry(entry);
  }

  function disposeEntry(entry) {
    Object.assign(entry, { disposed: true, pendingUpload: null });
    window.DASH_TERM_WS.clearReconnectTimer(entry);
    entry.connectSeq += 1;
    entry.mountPromise = null;
    entry.connectPromise = null;
    window.DASH_TERM_WS.closeEntryWs(entry);
    if (entry.inputUnsub) entry.inputUnsub();
    entry.inputUnsub = null;
    if (entry.replyUnsub) entry.replyUnsub();
    entry.replyUnsub = null;
    if (entry.progressUnsub) entry.progressUnsub();
    entry.progressUnsub = null;
    if (entry.programStatusUnsub) entry.programStatusUnsub();
    entry.programStatusUnsub = null;
    if (entry.blurUnsub) entry.blurUnsub();
    entry.blurUnsub = null;
    const adapter = entry.adapter;
    entry.adapter = null;
    safeDisposeAdapter(adapter);
    if (entry.pane && entry.pane.parentNode) entry.pane.parentNode.removeChild(entry.pane);
  }

  function closeAllTabs() {
    switchActive(state, null, state.unloading ? 'unload' : 'lock', activeHooks());
    state.splitIds = null;
    for (const entry of state.tabs.values()) disposeEntry(entry);
    state.tabs.clear();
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
    lock();
    state.sessions = [];
    state.targets = [];
    state.foremen = [];
    state.foremenError = '';
    state.hostError = '';
    state.researchClis = {};
    state.researchModels = {};
    state.researchSetup = {};
    state.researchSetupRunning = false;
    state.researchSetupError = false;
    state.researchSetupDirty = null;
    state.models = {};
    state.efforts = {};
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
    const kind = state.newKind;
    const cli = els.newCli.value;
    const model = els.newModel.value;
    const effort = els.newEffort.value;
    const mode = els.newMode.value;
    if (kind === 'lane-research' && !model) {
      setErr(els.newError, 'No models are listed for the selected CLI on this host. Pick another CLI or run conveyor.sh clis to refresh the host CLI list.');
      termModals.syncNewSubmit();
      return;
    }
    if (kind === 'lane-research' && termModals.isResearchSetupEligible(repo)) {
      const ok = await termModals.runResearchSetup({ repo, cli, model, effort });
      if (!ok) return;
    }
    const payload = window.DASH_TERM_MODALS.buildNewPayload(
      kind, repo, cli, mode, model, effort,
    );
    els.newSubmit.disabled = true;
    let session;
    try {
      session = await postJson('/api/terms', payload);
    } catch (err) {
      setErr(els.newError, err && err.message ? err.message : 'Could not start terminal.');
      termModals.syncNewSubmit();
      return;
    }
    termModals.syncNewSubmit();
    if (!session || !session.id) {
      setErr(els.newError, 'Server returned no terminal session.');
      return;
    }
    if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
    setModalState(els.modalNew, false);
    await activateSession(session.id);
    if (session.external && state.activeId === session.id) {
      const entry = state.tabs.get(session.id);
      if (entry && entry.status === 'connecting') showNotice(termChrome.EXTERNAL_NOTICE, session.id);
    }
  }

  function setRailSheetOpen(open, opener) {
    if (open === state.railSheetOpen) return;
    state.railSheetOpen = Boolean(open);
    syncViewportLayout(opener);
  }

  function syncViewportLayout(opener) {
    if (window.DASH_TERM_UI.isHiddenViewport(window.innerWidth, window.innerHeight)) return;
    const railSheet = window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth);
    const phone = window.DASH_TERM_UI.isPhoneViewport(window.innerWidth);
    // A hidden Board frame can still refresh sessions at 0 × 0.
    state.phoneLayout = phone;
    const wide = window.DASH_TERM_UI.isSplitViewport(window.innerWidth);
    if (state.splitIds && !wide) {
      state.splitIds = null;
      syncPaneVisibility();
    }
    if (!railSheet || (!phone && state.railOpener)) state.railSheetOpen = false;
    els.shell.classList.toggle('rail-sheet-open', railSheet && state.railSheetOpen);
    els.shell.classList.toggle('rail-collapsed', !railSheet && state.railCollapsed);
    els.srailBackdrop.hidden = !(railSheet && state.railSheetOpen);
    const expanded = railSheet ? state.railSheetOpen : (!state.railCollapsed && !state.splitIds);
    els.btnRail.setAttribute('aria-expanded', String(expanded));
    els.btnRail.classList.toggle('on', expanded);
    syncRailDialog(phone, expanded, opener);
    if (termPulse) termPulse.syncLayout();
  }

  function syncRailDialog(phone, expanded, opener) {
    els.tabList.querySelector('#term-switch')?.setAttribute('aria-expanded', String(expanded));
    if (phone && expanded) {
      els.srail.setAttribute('role', 'dialog');
      els.srail.setAttribute('aria-modal', 'true');
    } else {
      els.srail.removeAttribute('role');
      els.srail.removeAttribute('aria-modal');
    }
    syncPanesInert();
    if (phone && expanded && !state.railOpener) {
      state.railOpener = opener || els.btnRail;
      focusQuiet(els.railClose);
    } else if (!state.railSheetOpen && state.railOpener) {
      focusQuiet(phone ? state.railOpener : els.btnRail);
      state.railOpener = null;
    }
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
    switchActive(state, pair[0], 'split', activeHooks());
    const entries = pair.map((id) => ensurePaneEntry(state.sessions.find((s) => s.id === id)));
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    for (const entry of entries) mountAndConnectEntry(entry);
  }

  function toggleRail(ev) {
    if (window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth)) {
      setRailSheetOpen(!state.railSheetOpen, ev.currentTarget);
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

  function handleRailKeydown(ev) {
    if (ev.key === 'Escape') {
      ev.preventDefault();
      setRailSheetOpen(false);
      return;
    }
    if (ev.key !== 'Tab') return;
    const buttons = els.srail.querySelectorAll('button:enabled:not(#btn-rail-hide)');
    const first = buttons[0];
    const last = buttons[buttons.length - 1];
    if (document.activeElement === (ev.shiftKey ? first : last)) {
      ev.preventDefault();
      focusQuiet(ev.shiftKey ? last : first);
    }
  }

  function handleKeydown(ev) {
    if (state.railOpener && !state.openModal) return handleRailKeydown(ev);
    if (termChrome.handleFocusEscape(ev)) return;
    if (termUi && termUi.handleFindShortcut(ev)) return;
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

  function wireModalEvents() {
    els.policyClose.addEventListener('click', () => setModalState(els.modalPolicy, false));
    els.policyCancel.addEventListener('click', () => setModalState(els.modalPolicy, false));
    els.policyMode.addEventListener('change', () => termModals.syncPolicyFields());
    els.formPolicy.addEventListener('submit', (ev) => termModals.handlePolicySubmit(ev));
    els.unlockClose.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.unlockCancel.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.formUnlock.addEventListener('submit', handleUnlockSubmit);
    els.newClose.addEventListener('click', () => setModalState(els.modalNew, false));
    els.newCancel.addEventListener('click', () => setModalState(els.modalNew, false));
    termModals.wireNewModalEvents();
    els.formNew.addEventListener('submit', handleNewSubmit);
    els.takeoverClose.addEventListener('click', () => setModalState(els.modalTakeover, false));
    els.takeoverCancel.addEventListener('click', () => setModalState(els.modalTakeover, false));
    els.formTakeover.addEventListener('submit', (ev) => termModals.handleTakeoverSubmit(ev));
  }

  function handleNoticeDismissClick() {
    showNotice('');
    if (termUi && termUi.shouldFocusTerminal() && !state.openModal && !termUi.isHistoryOpen()) {
      restoreTermFocus(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
    }
  }

  function wireEvents() {
    els.btnRail.addEventListener('click', toggleRail);
    els.railClose.addEventListener('click', toggleRail);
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
    els.btnNoticeDismiss.addEventListener('click', handleNoticeDismissClick);
    wireModalEvents();
    document.addEventListener('keydown', handleKeydown, true);
    const stopViewport = window.DASH_TERM_VIEWPORT.watchTerminalViewport({
      win: window,
      shellEl: els.shell,
      paneHostEl: els.paneHost,
      embedded: window.DASH_TERM_CHROME.isEmbedded(),
      counts,
      renderer: () => state.unlocked && state.tabs.get(state.activeId)?.adapter?.renderer,
      report: (body) => postJson('/api/terms/perf', body).catch(() => {}), // Never interrupt terminal use.
      onLayout: () => {
        syncViewportLayout();
        renderChrome();
        termChrome.syncAdaptersFontSize();
      },
      onFit: fitVisibleEntries,
      isKeyboardOpen: () => Boolean(termUi && termUi.isKeyboardOpen()),
      isExternalInputFocused: () => window.DASH_TERM_UI.isEditableOutsidePanes({ els }, document.activeElement),
      onKeyboardDismissed: () => { if (termUi) termUi.handleKeyboardDismissed(); },
    });
    termChrome.watchTheme();
    termChrome.watchFonts(() => fitVisibleEntries());
    window.addEventListener('message', termChrome.handleParentMessage);
    window.addEventListener('pagehide', () => {
      state.unloading = true;
      syncPolling();
      stopViewport();
      closeAllTabs();
    });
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
      setErr,
      focusQuiet,
      fitVisibleEntries,
      activateSession,
      toggleRail,
      setRailSheetOpen,
      openEndModal: (sessionId) => { if (termUi) termUi.openEndModal(sessionId); },
      openTakeoverModal: (fm) => termModals.openTakeoverModal(fm),
      isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()),
      isHistoryOpen: () => Boolean(termUi && termUi.isHistoryOpen()),
      syncTouchBar: () => { if (termUi) termUi.syncTouchBar(); },
      shouldFocusTerminal: () => (termUi ? termUi.shouldFocusTerminal() : !window.DASH_TERM_UI.isTouchViewport(window)),
      handleKeyboardDismissed: () => { if (termUi) termUi.handleKeyboardDismissed(); },
      syncCliOptions: () => termModals.syncCliOptions(),
      clearUiModalState: (modalEl) => { if (termUi) termUi.clearModalState(modalEl); },
      applyPendingOpen: maybeApplyPendingOpen,
      openNewModal: (spec) => termModals.openNewModal(spec),
      openUnlockModal: () => termModals.openUnlockModal(),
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
      focusSplitPane,
      setModalState,
      fetchJson,
      postJson,
      sendWsJson: window.DASH_TERM_WS.sendWsJson,
      connectSession,
      scheduleReconnect,
      retryEntry,
      disconnectEntry,
      removeSession,
      applyCapability,
      loadTerms,
      renderChrome,
      fitAndResize,
      fitVisibleEntries,
      syncPanesInert,
      openUnlockModal: () => termModals.openUnlockModal(),
      canStartFreshForeman: (session) => termModals.canStartFreshForeman(session),
      isStartingFresh: (session) => termModals.isStartingFresh(session),
      startFreshForeman: (session) => termModals.startFreshForeman(session),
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
  window.DASH_TERM_STATUS.initAlerts(activateSession, showNotice);
  populateCliOptions();
  syncViewportLayout();
  wireEvents();
  loadTerms();
})();
