// SPDX-License-Identifier: Apache-2.0
// Dedicated standalone /terminal page controller (#3708): capability load, unlock/lock,
// session rail, Full Width toggle, New terminal modal with ?open= preselection, local shell
// tabs, Ghostty adapter wiring over GET /ws/term/<id>, F6/Ctrl+Shift+Escape focus escape,
// and modal inert + DASH_FOCUS restore.
(() => {
  'use strict';

  const WS_PROTO = 'conveyor-term-v1';
  const WS_TICKET_PREFIX = 'conveyor-ticket-';
  const OPEN_CLI_MAP = Object.freeze({
    foreman: 'claude',
    claude: 'claude',
    fast: 'codex',
    codex: 'codex',
    opencode: 'opencode',
    antigravity: 'antigravity',
    'shell-local': 'shell-local',
    shell: 'shell-local',
  });

  function parseOpenParam(search) {
    const raw = (new URLSearchParams(search).get('open') || '').trim();
    if (!raw) return null;
    const idx = raw.indexOf(':');
    if (idx === -1) return { kind: null, repo: raw };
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

  function collectUiEls() {
    return {
      btnHistory: byId('btn-history'),
      sendkeyMenu: byId('sendkey-menu'),
      sendkeySummary: byId('sendkey-summary'),
      sendkeyList: byId('sendkey-list'),
      bannerDisc: byId('banner-disc'),
      btnReconnect: byId('btn-reconnect'),
      btnUnlockReconnect: byId('btn-unlock-reconnect'),
      bannerTakeover: byId('banner-takeover'),
      btnTakeControl: byId('btn-take-control'),
      historyOv: byId('history-ov'),
      historyTitle: byId('history-title'),
      historySearch: byId('history-search'),
      btnHistoryMore: byId('btn-history-more'),
      btnHistoryClose: byId('btn-history-close'),
      historyNote: byId('history-note'),
      historyError: byId('history-error'),
      historyBody: byId('history-body'),
      btnSbarDisconnect: byId('btn-sbar-disconnect'),
      btnSbarEnd: byId('btn-sbar-end'),
      modalEnd: byId('modal-end'),
      endTitle: byId('end-title'),
      endClose: byId('end-close'),
      endDisconnect: byId('end-disconnect'),
      endCancel: byId('end-cancel'),
      endConfirm: byId('end-confirm'),
      endError: byId('end-error'),
      modalPaste: byId('modal-paste'),
      pasteTitle: byId('paste-title'),
      pasteClose: byId('paste-close'),
      pastePreview: byId('paste-preview'),
      pasteCancel: byId('paste-cancel'),
      pasteSubmit: byId('paste-submit'),
    };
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
      unlockPwRow: byId('unlock-password-row'),
      unlockPw: byId('unlock-password'),
      unlockCode: byId('unlock-code'),
      unlockError: byId('unlock-error'),
      modalNew: byId('modal-new'),
      formNew: byId('form-new'),
      newClose: byId('new-close'),
      newCancel: byId('new-cancel'),
      newSubmit: byId('new-submit'),
      newProject: byId('new-project'),
      newCli: byId('new-cli'),
      newCliNote: byId('new-cli-note'),
      newError: byId('new-error'),
    }, collectUiEls());
  }

  function createState() {
    return {
      mode: 'off',
      enrolled: false,
      unlocked: false,
      unauth: false,
      sessions: [],
      targets: [],
      activeId: null,
      tabs: new Map(),
      railCollapsed: false,
      openModal: null,
      modalOpener: null,
      pendingOpen: parseOpenParam(window.location.search),
      unloading: false,
      resizeObs: null,
    };
  }

  const els = collectEls();
  const state = createState();
  let termUi = null;

  function setText(el, text) { if (el) el.textContent = text; }

  function showNotice(text) {
    setText(els.notice, text || '');
    els.notice.hidden = !text;
  }

  function setErr(el, text) {
    setText(el, text || '');
    el.hidden = !text;
  }

  function setBackgroundInert(on) {
    for (const el of [els.shell, els.panes]) {
      if (!el) continue;
      el.inert = on;
      if (on) el.setAttribute('inert', '');
      else el.removeAttribute('inert');
    }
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
      els.unlockPw.value = '';
      els.unlockCode.value = '';
      setErr(els.unlockError, '');
    } else if (modalEl === els.modalNew) {
      setErr(els.newError, '');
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

  function restoreFocusAfterModal(opener) {
    if (opener && opener !== document.body && document.documentElement.contains(opener) && isVisible(opener)) {
      focusQuiet(opener);
      return;
    }
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if (entry && entry.adapter) {
      focusEntry(entry);
      return;
    }
    focusQuiet(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
  }

  function openUnlockModal() {
    setErr(els.unlockError, '');
    const remote = state.mode === 'admin-mfa';
    els.unlockPwRow.hidden = remote;
    els.unlockMode.value = remote ? 'Remote (admin + authenticator)' : 'This machine (local)';
    setModalState(els.modalUnlock, true, remote ? els.unlockCode : els.unlockPw);
  }

  function updateCliNote() {
    els.newCliNote.hidden = els.newCli.value === 'shell-local';
  }

  function fillNewProjectSelect(openSpec) {
    els.newProject.textContent = '';
    const seen = new Set();
    for (const target of state.targets) {
      if (!target || !target.repo || seen.has(target.repo)) continue;
      seen.add(target.repo);
      const opt = document.createElement('option');
      opt.value = target.repo;
      opt.textContent = target.label || target.repo;
      els.newProject.appendChild(opt);
    }
    if (seen.size === 0) {
      const opt = document.createElement('option');
      opt.value = '';
      opt.disabled = true;
      opt.selected = true;
      opt.textContent = 'No local checkouts available';
      els.newProject.appendChild(opt);
      els.newSubmit.disabled = true;
      return;
    }
    els.newSubmit.disabled = false;
    if (openSpec && openSpec.repo && seen.has(openSpec.repo)) {
      els.newProject.value = openSpec.repo;
    }
  }

  function openNewModal(openSpec) {
    setErr(els.newError, '');
    fillNewProjectSelect(openSpec);
    const mapped = openSpec && openSpec.kind ? OPEN_CLI_MAP[openSpec.kind] : null;
    if (mapped) els.newCli.value = mapped;
    updateCliNote();
    setModalState(els.modalNew, true, els.newSubmit.disabled ? els.newCancel : els.newProject);
  }

  function dotClassForStatus(status) {
    if (status === 'connected') return 'dot dot-ok';
    if (status === 'connecting' || status === 'taken-over') return 'dot dot-warn';
    if (status === 'error') return 'dot dot-bad';
    return 'dot dot-muted';
  }

  function statusLabel(status) {
    if (status === 'connected') return 'Connected';
    if (status === 'connecting') return 'Connecting…';
    if (status === 'taken-over') return 'Taken over';
    if (status === 'disconnected') return 'Disconnected';
    if (status === 'error') return 'Error';
    return 'Ready';
  }

  function renderTabs() {
    els.tabList.textContent = '';
    for (const session of state.sessions) {
      const entry = state.tabs.get(session.id);
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'gtab' + (session.id === state.activeId ? ' active' : '');
      btn.dataset.sessionId = session.id;
      const dot = document.createElement('span');
      dot.className = dotClassForStatus(entry ? entry.status : 'idle');
      const label = document.createElement('span');
      label.textContent = session.label || session.id;
      btn.append(dot, label);
      btn.addEventListener('click', () => { activateSession(session.id); });
      els.tabList.appendChild(btn);
    }
  }

  function groupSessionsByRepo() {
    const groups = new Map();
    for (const session of state.sessions) {
      const key = session.repo || 'other';
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(session);
    }
    return groups;
  }

  function renderRail() {
    els.srailList.textContent = '';
    const groups = groupSessionsByRepo();
    if (groups.size === 0) {
      const empty = document.createElement('div');
      empty.className = 'srail-empty';
      empty.textContent = state.unlocked ? 'No open sessions.' : 'Unlock to view sessions.';
      els.srailList.appendChild(empty);
      return;
    }
    for (const [repo, list] of groups.entries()) {
      els.srailList.appendChild(buildRailSection(repo, list));
    }
  }

  function buildRailSection(repo, list) {
    const sec = document.createElement('div');
    sec.className = 'srail-sec';
    const head = document.createElement('div');
    head.className = 'srail-head';
    const name = document.createElement('span');
    name.textContent = repo;
    const tag = document.createElement('span');
    tag.textContent = 'local';
    head.append(name, tag);
    sec.appendChild(head);
    for (const session of list) sec.appendChild(buildRailItem(session));
    return sec;
  }

  function buildRailItem(session) {
    const entry = state.tabs.get(session.id);
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'sitem' + (session.id === state.activeId ? ' active' : '');
    btn.dataset.sessionId = session.id;
    const top = document.createElement('span');
    top.className = 'sitem-top';
    const dot = document.createElement('span');
    dot.className = dotClassForStatus(entry ? entry.status : 'idle');
    const lbl = document.createElement('span');
    lbl.textContent = session.label || session.id;
    top.append(dot, lbl);
    const sub = document.createElement('span');
    sub.className = 'sitem-sub';
    sub.textContent = session.kind || 'shell-local';
    btn.append(top, sub);
    btn.addEventListener('click', () => { activateSession(session.id); });
    return btn;
  }

  function renderEmptyState() {
    const hasActive = Boolean(state.activeId && state.tabs.has(state.activeId));
    els.paneHost.hidden = !hasActive;
    els.empty.hidden = hasActive;
    if (hasActive) return;
    els.emptyUnlock.hidden = true;
    els.emptyNew.hidden = true;
    els.emptyLogin.hidden = true;
    if (state.unauth) {
      setText(els.emptyTitle, 'Log in required');
      setText(els.emptyText, 'Log in to the Board to open terminals.');
      els.emptyLogin.hidden = false;
    } else if (!state.enrolled || state.mode === 'off') {
      setText(els.emptyTitle, 'Terminals disabled');
      setText(els.emptyText, 'Enable terminals from the CLI with dashboard_server.py terminals local --owner <admin>.');
    } else if (!state.unlocked) {
      setText(els.emptyTitle, 'Terminals locked');
      setText(els.emptyText, 'Unlock this browser to view and open terminal sessions.');
      els.emptyUnlock.hidden = false;
    } else {
      setText(els.emptyTitle, 'No terminal open');
      setText(els.emptyText, 'Start a local shell or pick an existing session from the rail.');
      els.emptyNew.hidden = false;
    }
  }

  function renderStatusBar() {
    setText(els.sbarLock, state.unlocked ? 'Unlocked' : 'Locked');
    setText(els.btnLock, state.unlocked ? 'Lock' : 'Unlock');
    els.btnLock.disabled = state.unauth || !state.enrolled || state.mode === 'off';
    const session = state.sessions.find((s) => s.id === state.activeId);
    const entry = session ? state.tabs.get(session.id) : null;
    if (!session || !entry) {
      els.sbarDot.className = 'dot dot-muted';
      setText(els.sbarSession, 'No active session');
      els.sbarState.hidden = true;
      setText(els.sbarDims, '—');
      return;
    }
    els.sbarDot.className = dotClassForStatus(entry.status);
    setText(els.sbarSession, session.repo ? `LOCAL · ${session.repo}` : (session.label || session.id));
    els.sbarState.hidden = false;
    els.sbarState.className = 'chip ' + (entry.status === 'connected' ? 'chip-ok' : entry.status === 'error' ? 'chip-bad' : 'chip-warn');
    setText(els.sbarState, statusLabel(entry.status));
    setText(els.sbarDims, entry.cols && entry.rows ? `${entry.cols}×${entry.rows}` : '—');
  }

  function renderChrome() {
    renderTabs();
    renderRail();
    renderEmptyState();
    renderStatusBar();
    if (termUi) termUi.syncToolbar();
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
    if (!state.unlocked) closeAllTabs();
  }

  async function loadTerms() {
    try {
      const data = await fetchJson('/api/terms');
      applyCapability(data);
      showNotice('');
    } catch (err) {
      if (err && err.status === 401) state.unauth = true;
      showNotice(err && err.message ? err.message : 'Could not load terminal status.');
    }
    renderChrome();
    maybeApplyPendingOpen();
  }

  function maybeApplyPendingOpen() {
    if (!state.pendingOpen || !state.unlocked || state.openModal) return;
    const spec = state.pendingOpen;
    state.pendingOpen = null;
    openNewModal(spec);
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
    if (entry.id === state.activeId) renderStatusBar();
  }

  function ensurePaneEntry(session) {
    let entry = state.tabs.get(session.id);
    if (entry) return entry;
    const pane = document.createElement('section');
    pane.className = 'pane';
    pane.dataset.sessionId = session.id;
    pane.hidden = true;
    const canvas = document.createElement('div');
    canvas.className = 'gcanvas';
    pane.appendChild(canvas);
    els.paneHost.appendChild(pane);
    entry = {
      id: session.id,
      pane,
      canvas,
      adapter: null,
      mountPromise: null,
      connectPromise: null,
      disposed: false,
      ws: null,
      status: 'idle',
      cols: 80,
      rows: 24,
      inputUnsub: null,
      replyUnsub: null,
    };
    state.tabs.set(session.id, entry);
    return entry;
  }

  function showOnlyPane(id) {
    for (const [sid, entry] of state.tabs.entries()) {
      entry.pane.hidden = sid !== id;
    }
  }

  function bindMountedAdapter(entry, adapter, dims) {
    entry.adapter = adapter;
    entry.cols = dims.cols;
    entry.rows = dims.rows;
    entry.inputUnsub = adapter.onUserInput((data) => sendWsJson(entry, { type: 'userInput', data }));
    entry.replyUnsub = adapter.onTermReply((data) => sendWsBinary(entry, new window.TextEncoder().encode(data)));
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
    if (typeof ev.data === 'string') {
      let msg;
      try { msg = JSON.parse(ev.data); } catch { return; }
      if (msg && msg.type === 'taken_over') {
        entry.status = 'taken-over';
        showNotice('');
        renderChrome();
      }
      return;
    }
    if (!entry.adapter || !ev.data) return;
    const bytes = window.ArrayBuffer.isView(ev.data)
      ? new window.Uint8Array(ev.data.buffer, ev.data.byteOffset, ev.data.byteLength)
      : (Object.prototype.toString.call(ev.data) === '[object ArrayBuffer]'
        ? new window.Uint8Array(ev.data)
        : null);
    if (!bytes || bytes.byteLength === 0) return;
    const len = bytes.byteLength;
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
      if (ev && ev.code === 1008) state.unlocked = false;
      if ((ev && ev.reason === 'taken over') || entry.status === 'taken-over') {
        entry.status = 'taken-over';
      } else {
        entry.status = 'disconnected';
      }
      showNotice('');
      renderChrome();
    });
    ws.addEventListener('error', () => {
      if (entry.ws !== ws || state.unloading) return;
      entry.status = 'error';
      renderChrome();
    });
  }

  async function runConnectSession(entry, opts) {
    const takeover = Boolean(opts && opts.takeover);
    entry.status = 'connecting';
    showNotice('');
    renderChrome();
    let ticketData;
    try {
      const body = takeover ? { sessionId: entry.id, takeover: true } : { sessionId: entry.id };
      ticketData = await postJson('/api/terms/ticket', body);
    } catch (err) {
      if (entry.disposed) return;
      if (err && err.status === 409) {
        entry.status = 'taken-over';
        showNotice('');
      } else {
        entry.status = 'error';
        showNotice(err && err.message ? err.message : 'Could not open terminal ticket.');
      }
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

  function connectSession(entry, opts) {
    if (entry.disposed || entry.ws) return Promise.resolve();
    if (entry.connectPromise) return entry.connectPromise;
    const promise = runConnectSession(entry, opts).finally(() => {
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
    if (state.activeId === id) {
      const nextId = state.tabs.keys().next().value || null;
      state.activeId = nextId;
      if (state.activeId) showOnlyPane(state.activeId);
    }
    showNotice('');
    renderChrome();
    if (state.activeId) {
      const nextEntry = state.tabs.get(state.activeId);
      if (nextEntry && nextEntry.adapter && !state.openModal) focusEntry(nextEntry);
    } else {
      focusQuiet(isVisible(els.emptyNew) ? els.emptyNew : els.btnNew);
    }
  }

  async function activateSession(id) {
    const session = state.sessions.find((s) => s.id === id);
    if (!session) return;
    if (termUi && state.activeId !== id) termUi.closeHistory(false);
    const entry = ensurePaneEntry(session);
    state.activeId = id;
    showOnlyPane(id);
    renderChrome();
    const ok = await ensureMounted(entry);
    if (!ok || entry.disposed || state.tabs.get(id) !== entry) {
      if (!entry.disposed) renderChrome();
      return;
    }
    if (entry.status === 'taken-over' || entry.status === 'disconnected') return;
    await connectSession(entry);
    if (entry.disposed || state.tabs.get(id) !== entry) return;
    if (entry.ws && entry.ws.readyState === 1) {
      fitAndResize(entry);
      if (!state.openModal && state.activeId === id) focusEntry(entry);
    }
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
    if (termUi) termUi.closeHistory(false);
    for (const entry of state.tabs.values()) disposeEntry(entry);
    state.tabs.clear();
    state.activeId = null;
  }

  async function handleUnlockSubmit(ev) {
    ev.preventDefault();
    setErr(els.unlockError, '');
    const payload = {};
    if (state.mode !== 'admin-mfa') payload.password = els.unlockPw.value;
    if (els.unlockCode.value.trim()) payload.code = els.unlockCode.value.trim();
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

  async function handleLockClick() {
    if (!state.unlocked) {
      openUnlockModal();
      return;
    }
    try {
      await postJson('/api/terms/lock', {});
    } catch (err) {
      showNotice(err && err.message ? err.message : 'Could not lock terminals.');
      return;
    }
    state.unlocked = false;
    state.sessions = [];
    state.targets = [];
    closeAllTabs();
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
    els.newSubmit.disabled = true;
    let session;
    try {
      session = await postJson('/api/terms', { kind: 'shell-local', repo });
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
  }

  function toggleRail() {
    state.railCollapsed = !state.railCollapsed;
    els.shell.classList.toggle('rail-collapsed', state.railCollapsed);
    const expanded = !state.railCollapsed;
    els.btnRail.setAttribute('aria-expanded', String(expanded));
    els.btnRail.classList.toggle('on', expanded);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if (entry) fitAndResize(entry);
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
    focusQuiet(state.railCollapsed ? els.btnNew : els.btnRail);
    return true;
  }

  function handleKeydown(ev) {
    if (handleFocusEscape(ev)) return;
    if (ev.key === 'Escape' && !ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey) {
      if (state.openModal) {
        ev.preventDefault();
        setModalState(state.openModal, false);
        return;
      }
      if (termUi && termUi.handleEscape()) ev.preventDefault();
    }
  }

  function wireEvents() {
    els.btnRail.addEventListener('click', toggleRail);
    els.btnRailHide.addEventListener('click', toggleRail);
    els.btnNew.addEventListener('click', () => (state.unlocked ? openNewModal(null) : openUnlockModal()));
    els.btnRailNew.addEventListener('click', () => (state.unlocked ? openNewModal(null) : openUnlockModal()));
    els.emptyNew.addEventListener('click', () => openNewModal(null));
    els.emptyUnlock.addEventListener('click', openUnlockModal);
    els.btnLock.addEventListener('click', handleLockClick);
    els.unlockClose.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.unlockCancel.addEventListener('click', () => setModalState(els.modalUnlock, false));
    els.formUnlock.addEventListener('submit', handleUnlockSubmit);
    els.newClose.addEventListener('click', () => setModalState(els.modalNew, false));
    els.newCancel.addEventListener('click', () => setModalState(els.modalNew, false));
    els.newCli.addEventListener('change', updateCliNote);
    els.formNew.addEventListener('submit', handleNewSubmit);
    document.addEventListener('keydown', handleKeydown, true);
    window.addEventListener('resize', () => {
      const entry = state.activeId ? state.tabs.get(state.activeId) : null;
      if (entry) fitAndResize(entry);
    });
    window.addEventListener('pagehide', () => {
      state.unloading = true;
      closeAllTabs();
    });
    if (typeof window.ResizeObserver === 'function') {
      state.resizeObs = new window.ResizeObserver(() => {
        const entry = state.activeId ? state.tabs.get(state.activeId) : null;
        if (entry) fitAndResize(entry);
      });
      state.resizeObs.observe(els.paneHost);
    }
  }

  termUi = window.DASH_TERM_UI.createTermUi({
    els,
    state,
    actions: {
      setText,
      setErr,
      focusQuiet,
      focusEntry,
      setModalState,
      fetchJson,
      postJson,
      sendWsJson,
      connectSession,
      disconnectEntry,
      removeSession,
      openUnlockModal,
    },
  });
  window.DASH_TERM = Object.freeze({ parseOpenParam, wsUrlForSession });
  wireEvents();
  loadTerms();
})();
