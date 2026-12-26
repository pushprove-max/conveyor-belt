// SPDX-License-Identifier: Apache-2.0
// WebSocket transport helpers, message handling, exited-session output replay, and disconnect reconciliation for /terminal.
(() => {
  'use strict';

  const ACK_FLUSH_BYTES = 16384;
  const ACK_FLUSH_DELAY_MS = 100;
  const WS_PROTO = 'conveyor-term-v1';
  const WS_TICKET_PREFIX = 'conveyor-ticket-';

  function wsUrlForSession(sid, loc) {
    const proto = loc.protocol === 'http:' ? 'ws:' : 'wss:';
    return `${proto}//${loc.host}/ws/term/${encodeURIComponent(sid)}`;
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
    return true;
  }

  function sendWsBinary(entry, bytes) {
    const ws = entry && entry.ws;
    if (!ws || ws.readyState !== 1) return;
    ws.send(bytes);
  }

  function clearReconnectTimer(entry) {
    if (!entry || entry.reconnectTimer === null) return;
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

  function closeEntryWs(entry) {
    if (!entry) return false;
    entry.progress = null;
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
    entry.adapter.write(bytes);
  }

  function parseWsControlMessage(rawText) {
    let msg;
    try {
      msg = JSON.parse(rawText);
    } catch {
      return null;
    }
    if (!msg || typeof msg !== 'object' || Array.isArray(msg) || msg.type !== 'exited') return null;
    if (!Object.keys(msg).every((k) => k === 'type' || k === 'exitStatus')) return null;
    const rawStatus = msg.exitStatus;
    if (rawStatus !== undefined && rawStatus !== null && !Number.isInteger(rawStatus)) return null;
    return { type: 'exited', exitStatus: Number.isInteger(rawStatus) ? rawStatus : null };
  }

  function handleWsMessage(ctx, entry, ev) {
    if (typeof ev.data === 'string') {
      const msg = parseWsControlMessage(ev.data);
      if (!msg) return;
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

  window.DASH_TERM_WS = Object.freeze({
    ACK_FLUSH_BYTES,
    ACK_FLUSH_DELAY_MS,
    WS_PROTO,
    WS_TICKET_PREFIX,
    wsUrlForSession,
    cancelPendingConnect,
    sendWsJson,
    sendWsBinary,
    clearReconnectTimer,
    clearPendingAck,
    closeEntryWs,
    loadExitOutput,
    parseWsControlMessage,
    handleWsMessage,
    openExitedSession,
    reconcileClosedSession,
  });
})();
