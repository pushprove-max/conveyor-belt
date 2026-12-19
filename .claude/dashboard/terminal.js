// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, Ghostty adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const WS_PROTO = 'conveyor-term-v1';
  const WS_TICKET_PREFIX = 'conveyor-ticket-';

  function parseOpenParam(search) {
    const params = new URLSearchParams(search);
    const raw = (params.get('open') || '').trim();
    const repoParam = (params.get('repo') || '').trim();
    if (!raw) return null;
    const idx = raw.indexOf(':');
    if (idx === -1) {
      if (repoParam) return { kind: raw.toLowerCase(), repo: repoParam };
      return { kind: null, repo: raw };
    }
    const kind = raw.slice(0, idx).trim().toLowerCase();
    const repo = raw.slice(idx + 1).trim();
    return repo ? { kind: kind || null, repo } : null;
  }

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
    return Object.assign({
      shell: byId('term-shell'),
      tbar: document.querySelector('.tbar'),
      btnRail: byId('btn-rail'),
      btnRailNew: byId('btn-rail-new'),
      btnRailHide: byId('btn-rail-hide'),
      btnNew: byId('btn-new'),
      btnLock: byId('btn-lock-toggle'),
      tabList: byId('tab-list'),
      srail: byId('srail'),
      srailList: byId('srail-list'),
      panes: byId('panes'),
      notice: byId('term-notice'),
      empty: byId('term-empty'),
      emptyTitle: byId('empty-title'),
      emptyText: byId('empty-text'),
      emptyUnlock: byId('btn-empty-unlock'),
      emptyNew: byId('btn-empty-new'),
      emptyLogin: byId('btn-empty-login'),
      paneHost: byId('pane-host'),
      sbarDot: byId('sbar-dot'),
      sbarSession: byId('sbar-session'),
      sbarState: byId('sbar-state'),
      sbarDims: byId('sbar-dims'),
      sbarLock: byId('sbar-lock'),
      modalUnlock: byId('modal-unlock'),
      formUnlock: byId('form-unlock'),
      unlockClose: byId('unlock-close'),
      unlockCancel: byId('unlock-cancel'),
      unlockSubmit: byId('unlock-submit'),
      unlockModeRow: byId('unlock-mode-row'),
      unlockMode: byId('unlock-mode'),
      unlockCodeRow: byId('unlock-code-row'),
      unlockCode: byId('unlock-code'),
      unlockError: byId('unlock-error'),
      modalNew: byId('modal-new'),
      formNew: byId('form-new'),
      newClose: byId('new-close'),
      newCancel: byId('new-cancel'),
      newSubmit: byId('new-submit'),
      newProject: byId('new-project'),
      newCli: byId('new-cli'),
      newCliHost: byId('new-cli-host'),
      newCliNote: byId('new-cli-note'),
      newError: byId('new-error'),
    }, window.DASH_TERM_UI.collectUiEls(byId), window.DASH_TERM_MODALS.collectPolicyEls(byId), window.DASH_TERM_MODALS.collectTakeoverEls(byId), window.DASH_TERM_PULSE.collectPulseEls(byId));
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

  function showNotice(text) {
    const msg = text || state.foremenError || state.hostError || '';
    setText(els.notice, msg);
    els.notice.hidden = !msg;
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
    const on = Boolean(state.openModal) || Boolean(termPulse && termPulse.isSheetOpen());
    setElInert(els.panes, on);
    setElInert(els.touchBar, on);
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

  function restoreGhosttyFocus(fallbackEl) {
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
    restoreGhosttyFocus(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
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
      showNotice('');
    } catch (err) {
      if (err && err.status === 401) {
        state.unauth = true;
        state.me = null;
        state.meError = '';
        state.policyAdmins = [];
        state.policyAdminsError = '';
      }
      showNotice(err && err.message ? err.message : 'Could not load terminal status.');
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
    if (!state.pendingOpen || !state.unlocked || state.openModal) return;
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

  function populateCliOptions() {
    const hostOpt = els.newCliHost;
    let placedHost = false;
    els.newCli.textContent = '';
    for (const item of window.DASH_TERM_UI.CLI_OPTIONS) {
      const opt = document.createElement('option');
      opt.value = item.value;
      opt.textContent = item.label;
      els.newCli.appendChild(opt);
      if (item.value === 'shell-local') {
        els.newCli.appendChild(hostOpt);
        placedHost = true;
      }
    }
    if (!placedHost) els.newCli.appendChild(hostOpt);
  }

  function updatePaneHead(entry) {
    if (!entry) return;
    const session = state.sessions.find((s) => s.id === entry.id);
    if (!session) return;
    entry.headLeft.textContent = '';
    const strong = document.createElement('strong');
    strong.textContent = session.label || session.id;
    entry.headLeft.appendChild(strong);
    if (session.repo) entry.headLeft.appendChild(document.createTextNode(` · LOCAL · ${session.repo}`));
    const dims = entry.cols && entry.rows ? `${entry.cols}×${entry.rows}` : '—';
    entry.headRight.textContent = `${window.DASH_TERM_UI.sessionCliLabel(session)} · ${dims}`;
  }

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
      ws: null, status: 'idle', cols: 80, rows: 24, inputUnsub: null, replyUnsub: null,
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
    if (!window.CT_TERM || typeof window.CT_TERM.createTermAdapter !== 'function') {
      entry.status = 'error';
      showNotice('Ghostty terminal adapter failed to load.');
      return Promise.resolve(false);
    }
    const adapter = window.CT_TERM.createTermAdapter({ win: window, doc: document });
    const promise = (async () => {
      let dims;
      try {
        dims = await adapter.mount(entry.canvas, {
          terminalOptions: termChrome.mountOptions(entry),
          onError: (err) => {
            if (entry.disposed) return;
            entry.status = 'error';
            showNotice(err && err.message ? err.message : 'Terminal renderer error.');
            renderChrome();
          },
        });
      } catch (err) {
        safeDisposeAdapter(adapter);
        if (entry.disposed) return false;
        entry.status = 'error';
        showNotice(err && err.message ? err.message : 'Could not start Ghostty renderer.');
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

  function handleWsMessage(entry, ev) {
    if (typeof ev.data === 'string') return;
    if (!entry.adapter || !ev.data) return;
    const bytes = window.ArrayBuffer.isView(ev.data)
      ? new window.Uint8Array(ev.data.buffer, ev.data.byteOffset, ev.data.byteLength)
      : (Object.prototype.toString.call(ev.data) === '[object ArrayBuffer]'
        ? new window.Uint8Array(ev.data)
        : null);
    if (!bytes || bytes.byteLength === 0) return;
    const len = bytes.byteLength;
    entry.hasOutput = true;
    entry.adapter.write(bytes, () => sendWsJson(entry, { type: 'ack', bytes: len }));
  }

  function attachWsEvents(entry, ws) {
    ws.addEventListener('open', () => {
      if (entry.ws !== ws) return;
      entry.status = 'connected';
      showNotice('');
      renderChrome();
      fitAndResize(entry);
      if (!state.openModal && entry.id === state.activeId && entry.adapter) {
        focusEntry(entry);
      }
    });
    ws.addEventListener('message', (ev) => {
      if (entry.ws !== ws) return;
      handleWsMessage(entry, ev);
    });
    ws.addEventListener('close', (ev) => {
      if (entry.ws !== ws) return;
      entry.ws = null;
      if (state.unloading) return;
      if (ev && ev.code === 1008) {
        state.unlocked = false;
        entry.status = 'disconnected';
        showNotice('');
        renderChrome();
        return;
      }
      entry.status = 'disconnected';
      showNotice('');
      renderChrome();
      termUi.reconcileClosedSession(entry);
    });
    ws.addEventListener('error', () => {
      if (entry.ws !== ws || state.unloading) return;
      entry.status = 'error';
      renderChrome();
    });
  }

  async function runConnectSession(entry) {
    entry.status = 'connecting';
    showNotice('');
    renderChrome();
    let ticketData;
    try {
      ticketData = await postJson('/api/terms/ticket', { sessionId: entry.id });
    } catch (err) {
      if (entry.disposed) return;
      entry.status = 'error';
      showNotice(err && err.message ? err.message : 'Could not open terminal ticket.');
      renderChrome();
      return;
    }
    if (entry.disposed || state.tabs.get(entry.id) !== entry) return;
    if (!ticketData || !ticketData.ticket) {
      entry.status = 'error';
      showNotice('Server returned no terminal ticket.');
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
    if (ws) {
      entry.ws = null;
      try { ws.close(); } catch { /* closing */ }
    }
    showNotice('');
    renderChrome();
  }

  function removeSession(id) {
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
    showNotice('');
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
    state.activeId = id;
    syncPaneVisibility();
    showNotice('');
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
    if (window.DASH_TERM_UI.isPhoneViewport(window.innerWidth)) setRailSheetOpen(false);
    if (state.splitIds && state.splitIds.includes(id)) {
      focusSplitPane(id);
      return;
    }
    if (termUi && state.activeId !== id) {
      termUi.resetCtrl();
      termUi.closeHistory(false);
    }
    const entry = ensurePaneEntry(session);
    if (state.splitIds) {
      state.splitIds = state.splitIds.map((sid) => (sid === state.activeId ? id : sid));
    }
    state.activeId = id;
    syncPaneVisibility();
    showNotice('');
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
      if (entry && entry.status === 'connecting') showNotice(EXTERNAL_NOTICE);
    }
  }

  function setRailSheetOpen(open) {
    state.railSheetOpen = Boolean(open);
    syncViewportLayout();
  }

  function syncViewportLayout() {
    const phone = window.DASH_TERM_UI.isPhoneViewport(window.innerWidth);
    const wide = window.DASH_TERM_UI.isSplitViewport(window.innerWidth);
    if (state.splitIds && !wide) {
      state.splitIds = null;
      syncPaneVisibility();
    }
    if (!phone) state.railSheetOpen = false;
    els.shell.classList.toggle('rail-sheet-open', phone && state.railSheetOpen);
    els.shell.classList.toggle('rail-collapsed', !phone && state.railCollapsed);
    els.srailBackdrop.hidden = !(phone && state.railSheetOpen);
    const expanded = phone ? state.railSheetOpen : (!state.railCollapsed && !state.splitIds);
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
    if (window.DASH_TERM_UI.isPhoneViewport(window.innerWidth)) {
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
    const isF6 = ev.key === 'F6' && !ev.ctrlKey && !ev.altKey && !ev.metaKey;
    const isCtrlShiftEsc = ev.key === 'Escape' && ev.ctrlKey && ev.shiftKey && !ev.altKey && !ev.metaKey;
    if (!isF6 && !isCtrlShiftEsc) return false;
    if (state.openModal) return false;
    ev.preventDefault();
    ev.stopPropagation();
    const inPanes = els.panes.contains(document.activeElement);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if (!inPanes && isF6 && entry && entry.adapter) {
      focusEntry(entry);
      return true;
    }
    const target = state.splitIds ? els.btnSplit : (state.railCollapsed ? els.btnNew : els.btnRail);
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
      if (state.railSheetOpen) {
        ev.preventDefault();
        setRailSheetOpen(false);
        focusQuiet(els.btnRail);
        return;
      }
      if (termPulse && termPulse.handleEscape()) {
        ev.preventDefault();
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
      disconnectEntry,
      removeSession,
      applyCapability,
      renderChrome,
      openUnlockModal: () => termModals.openUnlockModal(),
      isPulseSheetOpen: () => Boolean(termPulse && termPulse.isSheetOpen()),
    },
  });
  termPulse = window.DASH_TERM_PULSE.createTermPulse({
    els,
    state,
    actions: {
      setText,
      syncPanesInert,
      fitVisibleEntries,
      restoreFocus: restoreGhosttyFocus,
    },
  });
  window.DASH_TERM = Object.freeze({ parseOpenParam, wsUrlForSession });
  populateCliOptions();
  syncViewportLayout();
  wireEvents();
  loadTerms();
})();
