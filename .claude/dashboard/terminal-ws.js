// SPDX-License-Identifier: Apache-2.0
// WebSocket transport helpers, message handling, exited-session output replay, and disconnect reconciliation for /terminal.
(() => {
  'use strict';

  const ACK_FLUSH_BYTES = 16384;
  const ACK_FLUSH_DELAY_MS = 100;
  const WS_PROTO = 'conveyor-term-v1';
  const WS_TICKET_PREFIX = 'conveyor-ticket-';
  // Mirror TERM_WS_MIN/MAX_COLS/ROWS in .claude/scripts/dashboard_server_term_ws_proto.py.
  const WS_MIN_COLS = 1;
  const WS_MAX_COLS = 500;
  const WS_MIN_ROWS = 1;
  const WS_MAX_ROWS = 200;
  const WAKE_PING_TIMEOUT_MS = 2000;
  const RECONNECT_1012_BASE_MS = 250;
  const RECONNECT_1012_JITTER_MS = 100;
  const TRANSIENT_TICKET_STATUSES = Object.freeze(new Set([502, 503, 504]));

  function clampWsDim(raw, min, max) {
    if (raw === null || raw === undefined || raw === '' || typeof raw === 'boolean') return null;
    const n = Math.trunc(Number(raw));
    if (!Number.isFinite(n)) return null;
    return Math.min(max, Math.max(min, n));
  }

  function clampWsDims(cols, rows) {
    const c = clampWsDim(cols, WS_MIN_COLS, WS_MAX_COLS);
    const r = clampWsDim(rows, WS_MIN_ROWS, WS_MAX_ROWS);
    if (c === null || r === null) return null;
    return { cols: c, rows: r };
  }

  function wsUrlForSession(sid, loc, opts) {
    const proto = loc.protocol === 'http:' ? 'ws:' : 'wss:';
    const base = `${proto}//${loc.host}/ws/term/${encodeURIComponent(sid)}`;
    if (!opts) return base;
    if (opts.passive) return `${base}?passive=1`;
    const dims = clampWsDims(opts.cols, opts.rows);
    if (!dims) return base;
    return `${base}?cols=${dims.cols}&rows=${dims.rows}`;
  }

  function sessionAttachedCount(session) {
    const raw = session && session.attachedCount;
    return Number.isInteger(raw) && raw > 0 ? raw : 0;
  }

  function isPassiveForSession(touch, mobileSizing, session, chatCovered) {
    if (!touch) return false;
    if (chatCovered) return true;
    if (mobileSizing === 'wide') return true;
    if (mobileSizing === 'fit') return false;
    return sessionAttachedCount(session) > 0;
  }

  function canSendResize(entry, doc) {
    if (!entry || entry.passive) return false;
    if (entry.viewMode === 'chat' && window.DASH_TERM_UI.isTouchViewport(window)) return false;
    if (doc && (doc.hidden || doc.visibilityState === 'hidden')) return false;
    return true;
  }

  function applyDesktopGrid(entry, session) {
    if (!entry || !session || !Number.isInteger(session.cols) || session.cols <= 0
        || !Number.isInteger(session.rows) || session.rows <= 0) return false;
    const clamped = clampWsDims(session.cols, session.rows);
    if (!clamped) return false;
    entry.cols = clamped.cols;
    entry.rows = clamped.rows;
    if (entry.adapter && typeof entry.adapter.resize === 'function') {
      const dims = entry.adapter.resize(clamped.cols, clamped.rows);
      if (dims && Number.isInteger(dims.cols) && dims.cols > 0 && Number.isInteger(dims.rows) && dims.rows > 0) {
        entry.cols = dims.cols;
        entry.rows = dims.rows;
      }
    }
    return true;
  }

  function initEntryPassive(ctx, entry) {
    if (!entry) return false;
    if (entry.passive === true || entry.passive === false) return entry.passive;
    const touch = window.DASH_TERM_UI.isTouchViewport(window);
    const prefs = window.CT_TERM_PREFS.readPrefs(window);
    const session = ctx.state.sessions.find((s) => s.id === entry.id) || null;
    const chatCovered = Boolean(entry.viewMode === 'chat'
      || (ctx.actions && typeof ctx.actions.isEntryChatMode === 'function' && ctx.actions.isEntryChatMode(entry.id)));
    entry.passive = isPassiveForSession(touch, prefs.mobileSizing, session, chatCovered);
    if (entry.passive) applyDesktopGrid(entry, session);
    return entry.passive;
  }

  function shouldRetryTicketError(err, reconnectAttempts) {
    const status = err && err.status;
    if (status === 401 || status === 403 || status === 404) return false;
    if (Number(reconnectAttempts) > 0) return true;
    return status === undefined || status === null || TRANSIENT_TICKET_STATUSES.has(status);
  }

  function reconnectDelayForAttempt(attempt, closeCode, rand = Math.random) {
    if (closeCode === 1012 && Number(attempt) === 1) {
      const r = Number(typeof rand === 'function' ? rand() : rand);
      const unit = Number.isFinite(r) ? Math.min(1, Math.max(0, r)) : 0.5;
      return Math.round(RECONNECT_1012_BASE_MS + (unit - 0.5) * RECONNECT_1012_JITTER_MS);
    }
    return window.DASH_TERM_UI.reconnectDelayMs(attempt);
  }

  function clearProbeTimer(entry) {
    if (!entry || entry.probeTimer === null || entry.probeTimer === undefined) return;
    window.clearTimeout(entry.probeTimer);
    entry.probeTimer = null;
  }

  function cancelPendingConnect(entry) {
    if (!entry) return;
    clearReconnectTimer(entry);
    entry.connectSeq += 1;
    entry.connectPromise = null;
    if (!entry.ws && entry.status === 'connecting') window.DASH_TERM_STATE.setEntryStatus(entry, 'idle');
  }

  function sendWsJson(entry, payload) {
    const ws = entry && entry.ws;
    if (!ws || ws.readyState !== 1) return false;
    ws.send(JSON.stringify(payload));
    if (payload && payload.type === 'userInput' && typeof entry.onUserKey === 'function'
        && !window.DASH_TERM_VIEWPORT?.isMouseWheelSeq?.(payload.data)) {
      entry.onUserKey();
    }
    return true;
  }

  function sendWsBinary(entry, bytes) {
    const ws = entry && entry.ws;
    if (!ws || ws.readyState !== 1) return;
    ws.send(bytes);
  }

  function clearReconnectTimer(entry) {
    if (!entry || entry.reconnectTimer === null || entry.reconnectTimer === undefined) return;
    window.clearTimeout(entry.reconnectTimer);
    entry.reconnectTimer = null;
  }

  function clearPendingAck(entry) {
    if (!entry) return;
    if (entry.ackTimer !== null && entry.ackTimer !== undefined) {
      window.clearTimeout(entry.ackTimer);
      entry.ackTimer = null;
    }
    entry.pendingAckBytes = 0;
  }

  function clearEntryCopyMode(entry) {
    if (!entry) return;
    entry.copyMode = false;
    if (entry.adapter && typeof entry.adapter.setCopyMode === 'function') entry.adapter.setCopyMode(false);
  }

  function closeEntryWs(entry) {
    if (!entry) return false;
    entry.progress = null;
    clearEntryCopyMode(entry);
    clearProbeTimer(entry);
    clearPendingAck(entry);
    if (!entry.ws) return false;
    const ws = entry.ws;
    entry.ws = null;
    try { ws.close(); } catch { /* closing */ }
    return true;
  }

  function flushPendingAck(ctx, entry) {
    if (!entry) return;
    const bytes = entry.pendingAckBytes || 0;
    clearPendingAck(entry);
    if (bytes > 0 && entry.ws && entry.ws.readyState === 1) {
      ctx.actions.sendWsJson(entry, { type: 'ack', bytes });
    }
  }

  async function loadExitOutput(ctx, entry) {
    if (!entry || entry.disposed || entry.exitOutputLoaded || !entry.adapter) return;
    entry.exitOutputLoaded = true;
    const defaultLines = window.DASH_TERM_UI.HISTORY_DEFAULT_LINES;
    let data;
    try {
      data = await ctx.actions.fetchJson(
        `/api/terms/${encodeURIComponent(entry.id)}/history?lines=${defaultLines}`,
      );
    } catch (err) {
      if (entry.disposed) return;
      entry.exitOutputLoaded = false;
      ctx.actions.showNotice(err && err.message ? err.message : 'Could not load exited session output.');
      return;
    }
    if (entry.disposed || ctx.state.tabs.get(entry.id) !== entry || !entry.adapter) return;
    const lines = Array.isArray(data && data.lines) ? data.lines : [];
    if (lines.length === 0) return;
    // Reset screen and scrollback (RIS) before replaying capture-pane output so live lines do not duplicate.
    const prefix = entry.hasOutput ? '\x1bc' : '';
    const bytes = new window.TextEncoder().encode(prefix + lines.join('\r\n'));
    entry.hasOutput = true;
    entry.adapter.write(bytes, undefined, { suppressReplies: true });
  }

  function parseWsControlMessage(rawText) {
    let msg;
    try {
      msg = JSON.parse(rawText);
    } catch {
      return null;
    }
    if (!msg || typeof msg !== 'object' || Array.isArray(msg)) return null;
    if (msg.type === 'pong') {
      return Object.keys(msg).every((k) => k === 'type') ? { type: 'pong' } : null;
    }
    if (msg.type === 'copyMode') {
      if (!Object.keys(msg).every((k) => k === 'type' || k === 'inMode')) return null;
      return typeof msg.inMode === 'boolean' ? { type: 'copyMode', inMode: msg.inMode } : null;
    }
    if (msg.type === 'size') {
      if (!Object.keys(msg).every((k) => k === 'type' || k === 'cols' || k === 'rows')) return null;
      if (!Number.isInteger(msg.cols) || msg.cols < WS_MIN_COLS || msg.cols > WS_MAX_COLS) return null;
      if (!Number.isInteger(msg.rows) || msg.rows < WS_MIN_ROWS || msg.rows > WS_MAX_ROWS) return null;
      return { type: 'size', cols: msg.cols, rows: msg.rows };
    }
    if (msg.type === 'error') {
      if (!Object.keys(msg).every((k) => k === 'type' || k === 'message')) return null;
      return typeof msg.message === 'string' && msg.message.trim() ? { type: 'error', message: msg.message } : null;
    }
    if (msg.type !== 'exited') return null;
    if (!Object.keys(msg).every((k) => k === 'type' || k === 'exitStatus')) return null;
    const rawStatus = msg.exitStatus;
    if (rawStatus !== undefined && rawStatus !== null && !Number.isInteger(rawStatus)) return null;
    return { type: 'exited', exitStatus: Number.isInteger(rawStatus) ? rawStatus : null };
  }

  function handleWsMessage(ctx, entry, ev) {
    if (typeof ev.data === 'string') {
      const msg = parseWsControlMessage(ev.data);
      if (!msg) return;
      if (msg.type === 'pong') {
        clearProbeTimer(entry);
        return;
      }
      if (msg.type === 'copyMode') {
        entry.copyMode = msg.inMode;
        if (entry.adapter && typeof entry.adapter.setCopyMode === 'function') entry.adapter.setCopyMode(msg.inMode);
        return;
      }
      if (msg.type === 'size') {
        if (!entry.passive) return;
        const prevCols = entry.cols;
        const prevRows = entry.rows;
        if (!applyDesktopGrid(entry, { cols: msg.cols, rows: msg.rows })) return;
        if (entry.adapter && typeof entry.adapter.refresh === 'function') entry.adapter.refresh();
        if (ctx.ui && ctx.ui.keyboardOpen && window.DASH_TERM_VIEWPORT?.syncEntryCursor) {
          window.DASH_TERM_VIEWPORT.syncEntryCursor(entry, true, window);
        }
        if (entry.cols !== prevCols || entry.rows !== prevRows) ctx.actions.renderChrome();
        return;
      }
      if (msg.type === 'error') {
        closeEntryWs(entry);
        window.DASH_TERM_UI.clearEntryTouchSelection(entry);
        window.DASH_TERM_STATE.setEntryStatus(entry, 'error', msg.message);
        ctx.actions.renderChrome();
        return;
      }
      entry.exitStatus = msg.exitStatus;
      const session = ctx.state.sessions.find((s) => s.id === entry.id);
      if (session) {
        session.dead = true;
        session.exitStatus = msg.exitStatus;
      }
      openExitedSession(ctx, entry);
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
    const ws = entry.ws;
    entry.hasOutput = true;
    entry.adapter.write(bytes, () => {
      if (entry.disposed || !ws || entry.ws !== ws || ws.readyState !== 1) return;
      entry.pendingAckBytes = (entry.pendingAckBytes || 0) + len;
      if (entry.pendingAckBytes >= ACK_FLUSH_BYTES) {
        flushPendingAck(ctx, entry);
      } else if (entry.ackTimer === null || entry.ackTimer === undefined) {
        entry.ackTimer = window.setTimeout(() => flushPendingAck(ctx, entry), ACK_FLUSH_DELAY_MS);
      }
    });
  }

  async function openExitedSession(ctx, entry) {
    closeEntryWs(entry);
    window.DASH_TERM_UI.clearEntryTouchSelection(entry);
    window.DASH_TERM_STATE.setEntryStatus(entry, 'exited');
    const bannerWasHidden = ctx.els.bannerDisc.hidden;
    ctx.actions.renderChrome();
    if (bannerWasHidden === ctx.els.bannerDisc.hidden) {
      ctx.actions.fitAndResize(entry);
    }
    await loadExitOutput(ctx, entry);
  }

  async function reconcileClosedSession(ctx, entry) {
    clearPendingAck(entry);
    const { state, actions } = ctx;
    const connectSeq = entry.connectSeq;
    const isCurrent = () => state.unlocked && !state.unloading && !entry.disposed && !entry.ws
      && state.tabs.get(entry.id) === entry && entry.connectSeq === connectSeq;
    if (!isCurrent()) return;
    const seq = state.loadTermsSeq;
    let data;
    try {
      data = await actions.fetchJson('/api/terms');
    } catch {
      if (isCurrent()) actions.scheduleReconnect(entry);
      return;
    }
    if (!isCurrent()) return;
    if (seq !== state.loadTermsSeq) {
      actions.scheduleReconnect(entry);
      return;
    }
    if (data && data.unlocked === false) {
      return actions.loadTerms(data);
    }
    if (!data || !Array.isArray(data.sessions)) {
      window.DASH_TERM_STATE.setEntryStatus(entry, 'disconnected');
      actions.renderChrome();
      return;
    }
    actions.applyCapability(data, { keepId: entry.id });
    if (!isCurrent()) return;
    const session = state.sessions.find((s) => s.id === entry.id);
    if (!session) {
      window.DASH_TERM_UI.clearEntryTouchSelection(entry);
      window.DASH_TERM_STATE.setEntryStatus(entry, 'ended');
      actions.renderChrome();
      return;
    }
    if (session.dead) {
      await openExitedSession(ctx, entry);
      return;
    }
    actions.scheduleReconnect(entry);
  }

  function canContinueConnect(ctx, entry) {
    const { state, actions } = ctx;
    if (state.unloading || !state.unlocked || entry.ws || entry.status !== 'connecting') return false;
    if (actions.isEntryVisible(entry)) return true;
    cancelPendingConnect(entry);
    actions.renderChrome();
    return false;
  }

  function scheduleReconnect(ctx, entry) {
    if (!canContinueConnect(ctx, entry)) return;
    clearReconnectTimer(entry);
    const delay = reconnectDelayForAttempt(entry.reconnectAttempts, entry.lastCloseCode);
    entry.reconnectTimer = window.setTimeout(() => {
      entry.reconnectTimer = null;
      if (canContinueConnect(ctx, entry)) connectSession(ctx, entry);
    }, delay);
  }

  function attachWsEvents(ctx, entry, ws) {
    const { state, actions } = ctx;
    const { setEntryStatus } = window.DASH_TERM_STATE;
    ws.addEventListener('open', () => {
      if (entry.ws !== ws) return;
      entry.lastResize = null;
      clearReconnectTimer(entry);
      clearProbeTimer(entry);
      if (entry.adapter && typeof entry.adapter.beginAttach === 'function') entry.adapter.beginAttach();
      setEntryStatus(entry, 'connected');
      actions.clearExternalNotice(entry.id);
      actions.renderChrome();
      actions.fitAndResize(entry);
      if (!state.openModal && entry.id === state.activeId && entry.adapter && !window.DASH_TERM_UI?.isBrowserTarget?.(document.activeElement)) {
        actions.focusEntry(entry);
      }
    });
    ws.addEventListener('message', (ev) => {
      if (entry.ws !== ws) return;
      if (ev.data && typeof ev.data !== 'string' && actions.onBinaryBytes) {
        actions.onBinaryBytes(ev.data.byteLength);
      }
      actions.handleWsMessage(entry, ev);
    });
    ws.addEventListener('close', (ev) => {
      if (entry.ws !== ws) return;
      entry.ws = null;
      entry.progress = null;
      entry.programStatus = null;
      clearEntryCopyMode(entry);
      clearReconnectTimer(entry);
      clearProbeTimer(entry);
      clearPendingAck(entry);
      if (state.unloading) return;
      if (ev && ev.code === 1008) {
        actions.lock();
        setEntryStatus(entry, 'disconnected');
        actions.clearExternalNotice(entry.id);
        actions.renderChrome();
        return;
      }
      entry.lastCloseCode = ev && Number.isInteger(ev.code) ? ev.code : null;
      entry.reconnectAttempts += 1;
      setEntryStatus(entry, state.unlocked ? 'connecting' : 'disconnected');
      actions.clearExternalNotice(entry.id);
      actions.renderChrome();
      if (entry.status === 'connecting') actions.reconcileClosedSession(entry);
    });
    ws.addEventListener('error', () => {
      if (entry.ws !== ws || state.unloading) return;
      clearReconnectTimer(entry);
      clearProbeTimer(entry);
      actions.setEntryError(entry, 'Terminal WebSocket connection failed.');
      actions.renderChrome();
    });
  }

  async function runConnectSession(ctx, entry) {
    const { actions } = ctx;
    const seq = (entry.connectSeq += 1);
    const current = () => seq === entry.connectSeq && canContinueConnect(ctx, entry);
    window.DASH_TERM_STATE.setEntryStatus(entry, 'connecting');
    if (!canContinueConnect(ctx, entry)) return;
    actions.restoreLastingError();
    actions.renderChrome();
    let ticketData;
    try {
      ticketData = await actions.postJson('/api/terms/ticket', { sessionId: entry.id });
    } catch (err) {
      if (!current()) return;
      if (shouldRetryTicketError(err, entry.reconnectAttempts)) {
        entry.reconnectAttempts += 1;
        scheduleReconnect(ctx, entry);
        return;
      }
      actions.setEntryError(entry, err && err.message ? err.message : 'Could not open terminal ticket.');
      actions.renderChrome();
      return;
    }
    if (!current()) return;
    if (!ticketData || !ticketData.ticket) {
      actions.setEntryError(entry, 'Server returned no terminal ticket.');
      actions.renderChrome();
      return;
    }
    initEntryPassive(ctx, entry);
    actions.fitAndResize(entry);
    const wsOpts = entry.passive
      ? { passive: true }
      : (entry.adapter ? { cols: entry.cols, rows: entry.rows } : null);
    const ws = new window.WebSocket(
      wsUrlForSession(entry.id, window.location, wsOpts),
      [WS_PROTO, WS_TICKET_PREFIX + ticketData.ticket],
    );
    ws.binaryType = 'arraybuffer';
    entry.ws = ws;
    attachWsEvents(ctx, entry, ws);
  }

  function connectSession(ctx, entry) {
    if (entry.disposed || entry.ws) return Promise.resolve();
    if (entry.connectPromise) return entry.connectPromise;
    const promise = runConnectSession(ctx, entry).finally(() => {
      if (entry.connectPromise === promise) entry.connectPromise = null;
    });
    entry.connectPromise = promise;
    return promise;
  }

  function forceReconnectEntry(ctx, entry) {
    const { state, actions } = ctx;
    if (!entry || entry.disposed || state.unloading) return;
    entry.progress = null;
    entry.programStatus = null;
    entry.lastCloseCode = null;
    clearProbeTimer(entry);
    clearPendingAck(entry);
    clearReconnectTimer(entry);
    closeEntryWs(entry);
    actions.clearExternalNotice(entry.id);
    if (!state.unlocked) {
      cancelPendingConnect(entry);
      window.DASH_TERM_STATE.setEntryStatus(entry, 'disconnected');
      actions.renderChrome();
      return;
    }
    if (!actions.isEntryVisible(entry)) {
      cancelPendingConnect(entry);
      window.DASH_TERM_STATE.setEntryStatus(entry, 'idle');
      actions.renderChrome();
      return;
    }
    entry.reconnectAttempts += 1;
    window.DASH_TERM_STATE.setEntryStatus(entry, 'connecting');
    actions.renderChrome();
    connectSession(ctx, entry);
  }

  function sendWakePing(ctx, entry) {
    if (!entry || entry.disposed || entry.status !== 'connected' || !entry.ws || entry.ws.readyState !== 1) return false;
    const ws = entry.ws;
    if (!ctx.actions.sendWsJson(entry, { type: 'ping' })) return false;
    if (entry.probeTimer === null || entry.probeTimer === undefined) {
      entry.probeTimer = window.setTimeout(() => {
        entry.probeTimer = null;
        if (entry.disposed || ctx.state.unloading || !ctx.state.unlocked || entry.ws !== ws) return;
        forceReconnectEntry(ctx, entry);
      }, WAKE_PING_TIMEOUT_MS);
    }
    return true;
  }

  function wakeSessions(ctx, opts) {
    const { state } = ctx;
    if (state.unloading || !state.unlocked) return;
    const wakeBackoff = Boolean(opts && opts.wakeBackoff);
    for (const entry of state.tabs.values()) {
      if (!entry || entry.disposed) continue;
      if (entry.status === 'connected' && entry.ws && entry.ws.readyState === 1) {
        sendWakePing(ctx, entry);
      } else if (wakeBackoff && entry.reconnectTimer !== null && entry.reconnectTimer !== undefined) {
        clearReconnectTimer(entry);
        if (canContinueConnect(ctx, entry)) connectSession(ctx, entry);
      }
    }
  }

  function watchWakeEvents(ctx) {
    const onVisibility = () => {
      if (window.document.visibilityState === 'visible' && !window.document.hidden) {
        wakeSessions(ctx, { wakeBackoff: false });
        if (!ctx.state.unloading && ctx.state.unlocked) ctx.actions.fitVisibleEntries();
      }
    };
    const onOnline = () => {
      wakeSessions(ctx, { wakeBackoff: true });
    };
    window.document.addEventListener('visibilitychange', onVisibility);
    window.addEventListener('online', onOnline);
    return () => {
      window.document.removeEventListener('visibilitychange', onVisibility);
      window.removeEventListener('online', onOnline);
    };
  }

  window.DASH_TERM_WS = Object.freeze({
    ACK_FLUSH_BYTES,
    ACK_FLUSH_DELAY_MS,
    WS_PROTO,
    WS_TICKET_PREFIX,
    WS_MIN_COLS,
    WS_MAX_COLS,
    WS_MIN_ROWS,
    WS_MAX_ROWS,
    WAKE_PING_TIMEOUT_MS,
    RECONNECT_1012_BASE_MS,
    RECONNECT_1012_JITTER_MS,
    clampWsDims,
    wsUrlForSession,
    sessionAttachedCount,
    isPassiveForSession,
    canSendResize,
    applyDesktopGrid,
    initEntryPassive,
    shouldRetryTicketError,
    reconnectDelayForAttempt,
    cancelPendingConnect,
    sendWsJson,
    sendWsBinary,
    clearReconnectTimer,
    clearProbeTimer,
    clearPendingAck,
    clearEntryCopyMode,
    closeEntryWs,
    loadExitOutput,
    parseWsControlMessage,
    handleWsMessage,
    openExitedSession,
    reconcileClosedSession,
    canContinueConnect,
    scheduleReconnect,
    attachWsEvents,
    runConnectSession,
    connectSession,
    forceReconnectEntry,
    sendWakePing,
    wakeSessions,
    watchWakeEvents,
  });
})();
