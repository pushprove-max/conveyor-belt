// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, xterm.js adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const { wsUrlForSession, cancelPendingConnect } = window.DASH_TERM_WS;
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
      window.DASH_TERM_SPLIT.collectSplitEls(byId),
      window.DASH_TERM_EXITED.collectExitedEls(byId),
      window.DASH_TERM_DISPLAY.collectAllEls(byId),
    );
  }

  const els = collectEls(id => document.getElementById(id));
  const state = window.DASH_TERM_STATE.createState();
  let termUi = null;
  const counts = { fits: 0, resizes: 0, bytes: 0 };
  let termChrome = null;
  let termModals = null;
  let termPulse = null;
  let termSplit = null;
  let termExited = null;
  let termDesktop = null;
  const { loadTerms, invalidate, lock, syncPolling } = window.DASH_TERM_STATUS.watchTerms(
    state, fetchJson, readTerms, rows => termChrome.updateActivity(rows), () => termChrome.syncNotice(),
  );
  const wsCtx = {
    state,
    actions: {
      isEntryVisible,
      sendWsJson: window.DASH_TERM_WS.sendWsJson,
      handleWsMessage: (entry, ev) => termUi.handleWsMessage(entry, ev),
      reconcileClosedSession: (entry) => termUi.reconcileClosedSession(entry),
      restoreLastingError,
      clearExternalNotice,
      setEntryError,
      renderChrome,
      fitAndResize,
      focusEntry,
      lock,
      postJson,
      onBinaryBytes: (n) => { counts.bytes += n; },
    },
  };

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
    if (termExited) termExited.syncClearExited();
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
      exitSplit();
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
    const clamped = window.DASH_TERM_WS.clampWsDims(dims.cols, dims.rows);
    if (!clamped) return;
    entry.cols = clamped.cols;
    entry.rows = clamped.rows;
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
    const ids = state.splitIds
      ? (state.splitZoomId ? [state.splitZoomId] : state.splitIds)
      : (state.activeId ? [state.activeId] : []);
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
    headRight.className = 'pane-status';
    head.append(headLeft, headRight);
    const canvas = document.createElement('div');
    canvas.className = 'gcanvas';
    pane.append(head, canvas);
    pane.addEventListener('pointerdown', () => focusSplitPane(session.id));
    pane.addEventListener('click', () => focusSplitPane(session.id));
    pane.addEventListener('focusin', (ev) => {
      if (ev.target && ev.target.closest && ev.target.closest('.pane-acts')) return;
      focusSplitPane(session.id);
    });
    els.paneHost.appendChild(pane);
    entry = {
      id: session.id, pane, headLeft, headRight, canvas,
      adapter: null, mountPromise: null, connectPromise: null, disposed: false,
      ws: null, status: 'idle', errorMessage: '', cols: 80, rows: 24, inputUnsub: null, replyUnsub: null, progress: null, progressUnsub: null, programStatusUnsub: null, blurUnsub: null,
      exitOutputLoaded: false, hasOutput: false, exitStatus: null, programStatus: null, connectSeq: 0, reconnectAttempts: 0, reconnectTimer: null,
      lastCloseCode: null, probeTimer: null,
      pendingAckBytes: 0, ackTimer: null,
    };
    state.tabs.set(session.id, entry);
    if (termSplit) termSplit.ensurePaneControls(entry);
    updatePaneHead(entry);
    return entry;
  }

  function exitSplit() {
    state.splitIds = null;
    if (termSplit) termSplit.resetForExit();
    else state.splitZoomId = null;
    if (typeof state.railBeforeSplit === 'boolean') {
      state.railCollapsed = state.railBeforeSplit;
      state.railBeforeSplit = null;
    }
  }

  function syncPaneVisibility() {
    const split = state.splitIds;
    const zoomed = split && state.splitZoomId && split.includes(state.splitZoomId) ? state.splitZoomId : null;
    if (state.splitZoomId && !zoomed) state.splitZoomId = null;
    els.shell.classList.toggle('split-mode', Boolean(split));
    for (const [sid, entry] of state.tabs.entries()) {
      const isFirst = Boolean(split && split[0] === sid);
      const isSecond = Boolean(split && split[1] === sid);
      entry.pane.hidden = split ? (zoomed ? sid !== zoomed : !(isFirst || isSecond)) : sid !== state.activeId;
      entry.pane.classList.toggle('pane-first', isFirst);
      entry.pane.classList.toggle('pane-second', isSecond);
      entry.pane.classList.toggle('pane-focused', Boolean(split && sid === state.activeId));
      updatePaneHead(entry);
    }
    if (termSplit) termSplit.syncLayout();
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
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: document, sessionId: entry.id, sessionHost: session && session.host, onPasteShortcut: (ev) => termUi.handlePasteShortcut(ev), onCopySelection: (t) => window.DASH_TERM_PASTE.writeClipboardText(t), onNotice: (text, sticky) => { if (entry.id === state.activeId) showNotice(text, null, Boolean(sticky)); } });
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
    if (state.splitIds) return state.splitZoomId ? entry.id === state.splitZoomId : state.splitIds.includes(entry.id);
    return entry.id === state.activeId;
  }

  function reconnectIfIdle(entry) {
    if (!entry || entry.disposed || entry.ws || entry.connectPromise || entry.status !== 'idle') return;
    if (!state.unlocked || state.unloading || !state.sessions.some((s) => s.id === entry.id)) return;
    mountAndConnectEntry(entry);
  }

  function scheduleReconnect(entry) {
    return window.DASH_TERM_WS.scheduleReconnect(wsCtx, entry);
  }

  function connectSession(entry) {
    return window.DASH_TERM_WS.connectSession(wsCtx, entry);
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
    entry.lastCloseCode = null;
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
      exitSplit();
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
    if (!state.splitIds || !state.splitIds.includes(id)) return;
    const unzoomed = Boolean(state.splitZoomId && state.splitZoomId !== id);
    if (state.activeId === id && !unzoomed) return;
    if (unzoomed) state.splitZoomId = null;
    switchActive(state, id, 'focus-split', activeHooks());
    syncPaneVisibility();
    renderChrome();
    if (unzoomed) fitVisibleEntries();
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
        if (state.splitZoomId === prevId) state.splitZoomId = id;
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
    if (termDesktop) termDesktop.closeMenus();
    if (termSplit) termSplit.closeMenu(false);
    state.railDrag = state.railSave = state.railPosting = null;
    document.getElementById('rail-result').textContent = '';
    switchActive(state, null, state.unloading ? 'unload' : 'lock', activeHooks());
    exitSplit();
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
      exitSplit();
      syncPaneVisibility();
    }
    if (!railSheet || (!phone && state.railOpener)) state.railSheetOpen = false;
    els.shell.classList.toggle('rail-sheet-open', railSheet && state.railSheetOpen);
    els.shell.classList.toggle('rail-collapsed', !railSheet && state.railCollapsed);
    els.srailBackdrop.hidden = !(railSheet && state.railSheetOpen);
    const expanded = railSheet ? state.railSheetOpen : !state.railCollapsed;
    const sheet = phone && expanded && (state.railOpener || opener)?.id === 'term-switch';
    els.srail.classList.toggle('rail-bottom', sheet);
    els.srail.classList.toggle('rail-side', phone && expanded && !sheet);
    els.btnRail.setAttribute('aria-expanded', String(expanded && !sheet));
    els.btnRail.classList.toggle('on', expanded && !sheet);
    els.tabList.querySelector('#term-switch')?.setAttribute('aria-expanded', String(sheet));
    syncRailDialog(phone, expanded, opener);
    if (termPulse) termPulse.syncLayout();
  }

  function syncRailDialog(phone, expanded, opener) {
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
      exitSplit();
      syncPaneVisibility();
      syncViewportLayout();
      renderChrome();
      fitVisibleEntries();
      return;
    }
    if (!state.unlocked || !window.DASH_TERM_UI.isSplitViewport(window.innerWidth)) return;
    const pair = window.DASH_TERM_UI.pickSplitPair(state.sessions, state.activeId);
    if (!pair) return;
    state.railBeforeSplit = state.railCollapsed;
    state.railCollapsed = true;
    state.splitZoomId = null;
    state.splitIds = pair;
    switchActive(state, pair[0], 'split', activeHooks());
    const entries = pair.map((id) => ensurePaneEntry(state.sessions.find((s) => s.id === id)));
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    for (const entry of entries) mountAndConnectEntry(entry);
  }

  function idleSplitEntry(id) {
    const entry = state.tabs.get(id);
    if (!entry) return;
    cancelPendingConnect(entry);
    if (window.DASH_TERM_WS.closeEntryWs(entry)) setEntryStatus(entry, 'idle');
  }

  async function replaceSplitPane(targetId, newId) {
    if (!state.splitIds || !state.splitIds.includes(targetId) || state.splitIds.includes(newId)) return;
    const session = state.sessions.find((s) => s.id === newId);
    if (!session) return;
    state.splitIds = state.splitIds.map((sid) => (sid === targetId ? newId : sid));
    if (state.splitZoomId === targetId) state.splitZoomId = newId;
    idleSplitEntry(targetId);
    const entry = ensurePaneEntry(session);
    if (state.activeId === targetId) switchActive(state, newId, 'split', activeHooks());
    syncPaneVisibility();
    renderChrome();
    fitVisibleEntries();
    await mountAndConnectEntry(entry);
  }

  function removeFromSplit(targetId) {
    if (!state.splitIds || !state.splitIds.includes(targetId)) return;
    const other = state.splitIds.find((sid) => sid !== targetId) || null;
    exitSplit();
    idleSplitEntry(targetId);
    const shouldReconnect = switchActive(state, other, 'split', activeHooks());
    syncPaneVisibility();
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
    const nextEntry = other ? state.tabs.get(other) : null;
    if (nextEntry) {
      if (shouldReconnect) reconnectIfIdle(nextEntry);
      if (nextEntry.adapter && !state.openModal) focusEntry(nextEntry);
    }
  }

  function toggleRail(ev) {
    if (window.DASH_TERM_UI.isRailSheetViewport(window.innerWidth)) {
      setRailSheetOpen(!state.railSheetOpen, ev.currentTarget);
      return;
    }
    if (state.splitIds) state.railBeforeSplit = null;
    state.railCollapsed = !state.railCollapsed;
    syncViewportLayout();
    renderChrome();
    fitVisibleEntries();
  }

  function handleKeydown(ev) {
    if (state.railOpener && !state.openModal) return termChrome.handleRailKeydown(ev);
    if (termChrome.handleFocusEscape(ev)) return;
    if (termDesktop && termDesktop.handleZoomShortcut(ev)) return;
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
    const stopWake = window.DASH_TERM_WS.watchWakeEvents(wsCtx);
    window.addEventListener('message', termChrome.handleParentMessage);
    window.addEventListener('pagehide', () => {
      state.unloading = true;
      syncPolling();
      stopViewport();
      stopWake();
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
      postJson, renderChrome, invalidate, showNotice,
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
      canStartFresh: (s) => termExited.canStartFresh(s),
      isStartingFresh: (s) => termExited.isStartingFresh(s),
      startFresh: (s) => termExited.startFresh(s),
      isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()),
      syncMoreMenu: () => { if (termDesktop) termDesktop.syncMoreMenu(); },
      openDisplay: () => { if (termDesktop) termDesktop.openDisplay(); },
      copyAttachCommand: () => { if (termDesktop) return termDesktop.copyAttachCommand(); },
      resetActiveTerminal: () => { if (termDesktop) termDesktop.resetActiveTerminal(); },
      closeMenus: () => { if (termDesktop) termDesktop.closeMenus(); if (termSplit) termSplit.closeMenu(false); },
      handleExtraEscape: () => Boolean((termExited && termExited.handleEscape()) || (termSplit && termSplit.handleEscape()) || (termDesktop && termDesktop.handleEscape())),
    },
  });
  termExited = window.DASH_TERM_EXITED.createTermExited({ els, state, actions: { focusQuiet, postJson, loadTerms, renderChrome, showNotice, activateSession } });
  termDesktop = window.DASH_TERM_DISPLAY.attachDesktop({
    els, state,
    actions: { setText, showNotice, focusQuiet, focusEntry, focusSplitPane, fitVisibleEntries, pasteClipboard: () => { if (termUi) termUi.pasteClipboard(); }, isHistoryOpen: () => Boolean(termUi && termUi.isHistoryOpen()), isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()), shouldFocusTerminal: () => (termUi ? termUi.shouldFocusTerminal() : !window.DASH_TERM_UI.isTouchViewport(window)) },
  });
  termSplit = window.DASH_TERM_SPLIT.createTermSplit({
    els,
    state,
    actions: {
      focusQuiet,
      focusSplitPane,
      syncPaneVisibility,
      renderChrome,
      fitVisibleEntries,
      replaceSplitPane,
      removeFromSplit,
      closeOtherMenus: () => { if (termDesktop) termDesktop.closeMenus(); },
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
