// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, xterm.js adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const { wsUrlForSession, cancelPendingConnect } = window.DASH_TERM_WS;
  const { setEntryStatus, startFault, switchActive } = window.DASH_TERM_STATE;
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
      window.DASH_TERM_TAKEOVER.collectTakeoverEls(byId),
      window.DASH_TERM_PULSE.collectPulseEls(byId),
      window.DASH_TERM_SPLIT.collectSplitEls(byId),
      window.DASH_TERM_EXITED.collectExitedEls(byId),
      window.DASH_TERM_HISTORY_SEARCH ? window.DASH_TERM_HISTORY_SEARCH.collectHistorySearchEls(byId) : {},
      window.DASH_TERM_HANDOFF ? window.DASH_TERM_HANDOFF.collectHandoffEls(byId) : {},
      window.DASH_TERM_DISPLAY.collectAllEls(byId),
      window.DASH_TERM_CHAT ? window.DASH_TERM_CHAT.collectChatEls(byId) : {},
      { btnBrowser: byId('btn-browser') },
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
  let termHistorySearch = null;
  let termHandoff = null;
  let termDesktop = null;
  let termRename = null;
  let termChat = null;
  let termPage = null;
  let termBrowser = null;
  const termPanes = window.DASH_TERM_PANES.createTermPanes({
    els,
    state,
    counts,
    actions: {
      getWsCtx: () => wsCtx,
      getTermChrome: () => termChrome,
      getTermUi: () => termUi,
      getTermSplit: () => termSplit,
      getTermChat: () => termChat,
      getTermPage: () => termPage,
      getTermBrowser: () => termBrowser,
      showNotice,
      setEntryError,
      focusSplitPane,
      updatePaneHead,
    },
  });
  const { loadTerms, invalidate, lock, syncPolling } = window.DASH_TERM_STATUS.watchTerms(
    state, fetchJson, readTerms, (rows, askedAt) => termChrome.updateActivity(rows, askedAt), () => termChrome.syncNotice(),
    id => termChrome.refreshSession(id),
    session => { if (termBrowser) termBrowser.onBrowserUrlChange(session); },
  );
  const wsCtx = {
    state,
    actions: {
      isEntryVisible,
      isEntryChatMode: (id) => Boolean(termChat && termChat.isEntryChatMode(id)),
      sendWsJson: window.DASH_TERM_WS.sendWsJson,
      handleWsMessage: (entry, ev) => termUi.handleWsMessage(entry, ev),
      reconcileClosedSession: (entry) => termUi.reconcileClosedSession(entry),
      restoreLastingError,
      clearExternalNotice,
      setEntryError,
      renderChrome,
      fitAndResize,
      fitVisibleEntries,
      focusEntry,
      lock,
      postJson,
      onBinaryBytes: (n) => { counts.bytes += n; },
    },
  };

  function setText(el, text) { if (el) el.textContent = text; }

  function restoreLastingError() { return termChrome.restoreLastingError(); }

  function showNotice(text, sessionId, sticky, foreman) { termChrome.showNotice(text, sessionId, sticky, foreman); }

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
    if (termHistorySearch) termHistorySearch.sync();
    if (termChat) termChat.syncAll();
    if (termUi) termUi.syncToolbar();
    if (termPulse) termPulse.syncScopeUi();
    if (termBrowser) termBrowser.syncToolbar();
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
    const res = window.DASH_TERM_STATE.readHostTime(state, await window.fetch(url, opts));
    if (!res.ok) {
      const text = await readErrorText(res, `Request failed (${res.status})`);
      const err = new Error(text);
      err.status = res.status;
      err.confirmCheckout = res.headers?.get?.('X-Confirm-Checkout') || '';
      err.reason = res.headers && typeof res.headers.get === 'function' ? (res.headers.get('X-Chat-Error-Reason') || '') : '';
      throw err;
    }
    return res.json();
  }

  async function postJson(url, body) {
    const lockSeq = state.lockSeq;
    const result = await fetchJson(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (url === '/api/terms') invalidate();
    if (url === '/api/terms' && startFault(result) && lockSeq === state.lockSeq && !state.unloading) showNotice(startFault(result), result.id, true);
    return result;
  }

  async function putJson(url, body) {
    return fetchJson(url, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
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
    Object.assign(state, window.DASH_TERM_CHROME.parseCapability(data), window.DASH_TERM_RESEARCH_SETUP.parseRemoteFields(data));
    if (!state.unlocked) {
      state.lockSeq += 1; // the server locked the page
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

  function syncEmptyLogin() {
    if (!els.emptyLogin) return;
    if (!window.DASH_TERM_CHROME.isEmbedded()) {
      els.emptyLogin.setAttribute('href', `/login?next=${encodeURIComponent(window.location.pathname + window.location.search)}`);
      els.emptyLogin.removeAttribute('target');
      return;
    }
    let next;
    try {
      const u = new URL(window.top.location.pathname + window.top.location.search, window.location.origin);
      const sid = state.pendingSession || (!u.searchParams.has('session') ? window.DASH_TERM_CHROME.parseSessionParam(window.location.search) : null);
      if (sid) u.searchParams.set('session', sid);
      next = `${u.pathname}${u.search}`;
    } catch {
      next = window.location.pathname + window.location.search;
    }
    els.emptyLogin.setAttribute('href', `/login?next=${encodeURIComponent(next)}`);
    els.emptyLogin.setAttribute('target', '_top');
  }

  function maybeApplyPendingOpen(fromMessage) {
    if (!state.unlocked) return;
    if (fromMessage && fromMessage.session) {
      if (state.openModal && state.openModal !== els.modalUnlock) setModalState(state.openModal, false);
      if (state.openModal) return;
      if (!state.sessions.some((s) => s.id === fromMessage.session)) {
        state.pendingSession = fromMessage.session;
        loadTerms();
        return;
      }
    }
    if (state.openModal) return;
    if (state.pendingSession) {
      const sid = state.pendingSession;
      state.pendingSession = null;
      if (state.sessions.some((s) => s.id === sid)) {
        state.pendingOpen = null;
        activateSession(sid);
        return;
      }
      if (state.hostError && sid.startsWith('host-')) {
        state.pendingSession = sid;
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

  function fitAndResize(entry) { return termPanes.fitAndResize(entry); }

  function fitVisibleEntries() { termPanes.fitVisibleEntries(); }

  function ensurePaneEntry(session) { return termPanes.ensurePaneEntry(session); }

  function exitSplit() {
    termSplit.exitSplit();
  }

  function syncPaneVisibility() {
    if (termSplit) termSplit.syncPaneVisibility(updatePaneHead);
    if (termChat) termChat.syncAll();
    if (termBrowser) termBrowser.syncAllLayouts();
  }

  function ensureMounted(entry) { return termPanes.ensureMounted(entry); }

  function isEntryVisible(entry) { return termPanes.isEntryVisible(entry); }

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

  function disposeEntry(entry) { termPanes.disposeEntry(entry); }

  function closeAllTabs() {
    if (termDesktop) termDesktop.closeMenus();
    if (termSplit) termSplit.closeMenu(false);
    if (termRename) termRename.close(false);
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
    Object.assign(state, window.DASH_TERM_RESEARCH_SETUP.parseRemoteFields({}));
    if (termHistorySearch) termHistorySearch.reset();
    if (termPage && termPage.reset) termPage.reset();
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
    const cli = kind === 'shell' ? els.newWhere.value : els.newCli.value;
    const model = els.newModel.value;
    const effort = els.newEffort.value;
    const mode = els.newMode.value;
    if (kind === 'lane-research' && els.newModel.options.length === 0) {
      setErr(els.newError, 'No models are listed for the selected CLI on this host. Pick another CLI or run conveyor.sh clis to refresh the host CLI list.');
      termModals.syncNewSubmit();
      return;
    }
    if (kind === 'lane-research' && termModals.isResearchSetupEligible(repo)) {
      const ok = await termModals.runResearchSetup({ repo, cli, model, effort });
      if (!ok) return;
    }
    const payload = window.DASH_TERM_MODALS.buildNewPayload(
      kind, repo, cli, mode, model, effort, state.newOpen,
    );
    Object.assign(payload, window.DASH_TERM_RESEARCH_SETUP.confirmFields(state, payload));
    const startDone = termModals.beginStart(kind, repo);
    let session;
    try {
      session = await postJson('/api/terms', payload);
    } catch (err) {
      startDone();
      if (!state.unlocked || state.unloading) return;
      termModals.startFailed(err, repo);
      return;
    }
    startDone();
    if (!state.unlocked || state.unloading) return;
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
    const activeEntry = state.activeId ? state.tabs.get(state.activeId) : null;
    const browserFocused = Boolean(window.DASH_TERM_UI?.isBrowserTarget?.(ev.target));
    const pageOpen = Boolean(termPage && (
      (activeEntry && termPage.isOpen(activeEntry))
      || (ev.target && typeof ev.target.closest === 'function' && ev.target.closest('.pane-page'))
    ));
    if (browserFocused) {
      if (ev.key === 'Escape' && !ev.isComposing && ev.keyCode !== 229 && !ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey) {
        if (termBrowser && termBrowser.handleEscape()) ev.preventDefault();
      }
      return;
    }
    if (!pageOpen) {
      if (termChat && termChat.handleShortcut(ev)) return;
      if (termChat && termChat.handlePromptKeydown && termChat.handlePromptKeydown(ev)) return;
      if (termDesktop && termDesktop.handleZoomShortcut(ev)) return;
      if (termUi && termUi.handleFindShortcut(ev)) return;
      if (termUi && termUi.handleCtrlKeydown(ev)) return;
      if (termUi && termUi.handleHardwareKeydown(ev)) return;
    }
    if (ev.key === 'Escape' && !ev.isComposing && ev.keyCode !== 229 && !ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey) {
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
      if (termRename && termRename.handleEscape()) {
        ev.preventDefault();
        return;
      }
      if (termPage && termPage.handleEscape()) {
        ev.preventDefault();
        return;
      }
      if (termChat && termChat.handleEscape()) {
        ev.preventDefault();
        return;
      }
      if (termHistorySearch && termHistorySearch.handleEscape()) {
        ev.preventDefault();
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
    if (els.btnBrowser) els.btnBrowser.addEventListener('click', () => { if (termBrowser) termBrowser.toggleActive(); });
    els.btnSplit.addEventListener('click', () => termSplit.toggleSplit());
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
        if (termChat) termChat.syncAfterFontSize();
        if (termBrowser) termBrowser.syncAllLayouts();
      },
      onFit: fitVisibleEntries,
      onVvResize: () => { if (termChat) termChat.syncInputHeights(); },
      isKeyboardOpen: () => Boolean(termUi && termUi.isKeyboardOpen()),
      isExternalInputFocused: () => window.DASH_TERM_UI.isEditableOutsidePanes({ els }, document.activeElement),
      isBrowserKbdFocused: () => Boolean(termBrowser && termBrowser.isKbdFocused()),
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
      if (termPage) termPage.cleanup();
      if (termBrowser) termBrowser.cleanup();
      if (termChat) termChat.cleanup();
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
      isActiveChatMode: () => Boolean(termChat && termChat.isActiveChatMode()),
      syncTouchBar: () => { if (termUi) termUi.syncTouchBar(); },
      shouldFocusTerminal: () => (termUi ? termUi.shouldFocusTerminal() : !window.DASH_TERM_UI.isTouchViewport(window)),
      handleKeyboardDismissed: () => { if (termUi) termUi.handleKeyboardDismissed(); },
      syncCliOptions: () => termModals.syncCliOptions(),
      clearUiModalState: (modalEl) => { if (termUi) termUi.clearModalState(modalEl); },
      applyPendingOpen: maybeApplyPendingOpen,
      syncEmptyLogin,
      openNewModal: (spec) => termModals.openNewModal(spec),
      openUnlockModal: () => termModals.openUnlockModal(),
      onAgentStateChange: (entry) => {
        if (termChat) termChat.syncAgentState(entry);
        if (entry && entry.id === state.activeId && termChrome) termChrome.renderStatusBar();
      },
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
      fitAndResize, forceReconnectEntry: (entry) => window.DASH_TERM_WS.forceReconnectEntry(wsCtx, entry),
      fitVisibleEntries,
      onKeyboardChromeChange: (open, opts) => {
        const entry = state.activeId ? state.tabs.get(state.activeId) : null;
        if (open) {
          if (entry) {
            entry.followPaused = false;
            entry.adapter?.setFollowPaused?.(false);
          }
          if (!(opts && opts.deferFit)) fitVisibleEntries();
          if (entry) window.DASH_TERM_VIEWPORT.syncEntryCursor(entry, true, window);
          return;
        }
        if (!(opts && opts.deferFit)) fitVisibleEntries();
        for (const tab of state.tabs.values()) {
          if (isEntryVisible(tab)) window.DASH_TERM_VIEWPORT.restoreEntryScroll(tab);
        }
      },
      syncPanesInert,
      openUnlockModal: () => termModals.openUnlockModal(),
      canStartFresh: (s) => termExited.canStartFresh(s),
      isStartingFresh: (s) => termExited.isStartingFresh(s),
      startFresh: (s) => termExited.startFresh(s),
      isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()),
      isActiveChatMode: () => Boolean(termChat && termChat.isActiveChatMode()),
      isActiveBrowserMode: () => Boolean(termBrowser && termBrowser.isFullPane(state.activeId ? state.tabs.get(state.activeId) : null)),
      isChatEntryOpen: (entry) => Boolean(termChat && termChat.isChatOpen(entry)),
      getChatSearchState: (id) => (termChat ? termChat.getChatSearchState(id) : null),
      loadOlderChatPage: (id) => (termChat ? termChat.loadOlderPage(id) : Promise.resolve({ loaded: false, error: false, reset: false, hasMore: false, beforeCursor: null })),
      openChat: (id) => { if (termChat) termChat.setEntryMode(id, 'chat'); },
      stageChatFiles: (id, files) => { if (termChat) return termChat.stageChatFiles(id, files); },
      openChatAttach: (id) => { if (termChat) termChat.openChatAttach(id); },
      syncMoreMenu: () => { if (termDesktop) termDesktop.syncMoreMenu(); },
      openDisplay: () => { if (termDesktop) termDesktop.openDisplay(); },
      copyAttachCommand: () => { if (termDesktop) return termDesktop.copyAttachCommand(); },
      resetActiveTerminal: () => { if (termDesktop) termDesktop.resetActiveTerminal(); },
      closeMenus: () => { if (termDesktop) termDesktop.closeMenus(); if (termSplit) termSplit.closeMenu(false); },
      handleExtraEscape: () => Boolean((termExited && termExited.handleEscape()) || (termSplit && termSplit.handleEscape()) || (termDesktop && termDesktop.handleEscape())),
    },
  });
  termExited = window.DASH_TERM_EXITED.createTermExited({ els, state, actions: { focusQuiet, postJson, loadTerms, renderChrome, showNotice, activateSession } });
  termHistorySearch = window.DASH_TERM_HISTORY_SEARCH ? window.DASH_TERM_HISTORY_SEARCH.createHistorySearch({
    els, state, actions: { fetchJson, postJson, loadTerms, activateSession, focusQuiet, showNotice, loadMe: () => termModals.loadMe() },
  }) : null;
  termHandoff = window.DASH_TERM_HANDOFF ? window.DASH_TERM_HANDOFF.createTermHandoff({
    els,
    state,
    actions: {
      fetchJson, postJson, setErr, setModalState, activateSession, loadTerms, showNotice,
      loadMe: () => termModals.loadMe(),
      syncChats: () => { if (termChat) state.tabs.forEach((entry) => termChat.syncAgentState(entry)); },
    },
    agentStateOf: (id) => window.DASH_TERM_HANDOFF.agentStateOf(state, id),
  }) : null;
  termRename = window.DASH_TERM_STATUS.createRenameController({
    els, state, actions: { postJson, renderChrome, showNotice, focusQuiet, focusEntry, isVisible },
  });
  termDesktop = window.DASH_TERM_DISPLAY.attachDesktop({
    els, state,
    actions: { setText, showNotice, focusQuiet, focusEntry, focusSplitPane, fitVisibleEntries, onFontSizeChange: () => { if (termChat) termChat.syncAfterFontSize(); }, openRename: (id, opener) => termRename.open(id, opener), openHandoff: (id, opener) => { if (termHandoff) termHandoff.open(id, opener); }, pasteClipboard: () => { if (termUi) termUi.pasteClipboard(); }, isHistoryOpen: () => Boolean(termUi && termUi.isHistoryOpen()), isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()), shouldFocusTerminal: () => (termUi ? termUi.shouldFocusTerminal() : !window.DASH_TERM_UI.isTouchViewport(window)) },
  });
  termSplit = window.DASH_TERM_SPLIT.createTermSplit({
    els,
    state,
    actions: {
      focusQuiet,
      focusSplitPane,
      focusEntry,
      activeHooks,
      ensurePaneEntry,
      syncPaneVisibility,
      syncViewportLayout,
      renderChrome,
      fitVisibleEntries,
      mountAndConnectEntry,
      reconnectIfIdle,
      openRename: (id, opener) => termRename.open(id, opener),
      openHandoff: (id, opener) => { if (termHandoff) termHandoff.open(id, opener); },
      closeOtherMenus: () => { if (termDesktop) termDesktop.closeMenus(); if (termRename) termRename.close(false); },
      isPulseDocked: () => Boolean(termPulse && termPulse.isDocked()),
      getPulseWidth: () => (termPulse ? termPulse.getWidth() : 0),
    },
  });
  termPulse = window.DASH_TERM_PULSE.createTermPulse({
    els,
    state,
    actions: {
      setText,
      focusQuiet,
      syncPanesInert,
      syncSplitLayout: () => { if (termSplit) termSplit.syncLayout(); },
      fitVisibleEntries,
      restoreFocus: restoreTermFocus,
      closeRailSheet: () => setRailSheetOpen(false),
    },
  });
  termPage = window.DASH_TERM_PAGE ? window.DASH_TERM_PAGE.createTermPage({
    state,
    actions: {
      focusQuiet,
      focusEntry,
      openBrowserLink: (entry, url) => Boolean(termBrowser && termBrowser.openUrlFromLink(entry, url)),
    },
  }) : null;
  termBrowser = window.DASH_TERM_BROWSER ? window.DASH_TERM_BROWSER.createTermBrowser({
    els,
    state,
    actions: {
      postJson,
      showNotice,
      fitAndResize,
      renderChatComposer: (entry) => { if (termChat) termChat.syncAgentState(entry); },
      syncChatToggles: () => { if (termChat) termChat.syncToggles(); },
      syncTouchBar: () => { if (termUi) termUi.syncTouchBar(); },
    },
  }) : null;
  termChat = window.DASH_TERM_CHAT ? window.DASH_TERM_CHAT.createTermChat({
    els,
    state,
    actions: {
      fetchJson,
      postJson,
      putJson,
      openHandoff: (id, opener) => { if (termHandoff) termHandoff.open(id, opener); },
      canPlan: (entry) => Boolean(termHandoff && termHandoff.canPlan(entry)),
      openPlanSend: (id, path, opener) => termHandoff.openPlanSend(id, path, opener),
      isEntryVisible,
      focusQuiet,
      focusEntry,
      fitAndResize,
      syncTouchBar: () => { if (termUi) termUi.syncTouchBar(); },
      onChatRender: (entry) => { if (termUi) termUi.onChatRender(entry); },
      onChatModeChange: () => { if (termUi) termUi.syncFindUi(); },
      onChatStatusChange: (entry) => { if (entry && entry.id === state.activeId && termChrome) termChrome.renderStatusBar(); },
      openBrowser: (entry) => { if (termBrowser) termBrowser.openBrowser(entry, { stealFocus: false }); },
      hideBrowser: (entry) => { if (termBrowser) termBrowser.hideBrowser(entry); },
      isBrowserFullPane: (entry) => Boolean(termBrowser && termBrowser.isFullPane(entry)),
    },
  }) : null;
  window.DASH_TERM = Object.freeze({ parseOpenParam, wsUrlForSession });
  window.DASH_TERM_STATUS.initAlerts(activateSession, showNotice);
  populateCliOptions();
  syncViewportLayout();
  wireEvents();
  loadTerms();
})();
