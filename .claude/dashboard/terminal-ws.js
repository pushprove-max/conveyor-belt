// SPDX-License-Identifier: Apache-2.0
// WebSocket message handling, exited-session output replay, and disconnect reconciliation for /terminal.
(() => {
  'use strict';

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
    entry.hasOutput = true;
    entry.adapter.write(bytes, () => ctx.actions.sendWsJson(entry, { type: 'ack', bytes: len }));
  }

  async function openExitedSession(ctx, entry) {
    if (entry.ws) {
      const ws = entry.ws;
      entry.ws = null;
      try { ws.close(); } catch { /* closing */ }
    }
    entry.status = 'exited';
    const bannerWasHidden = ctx.els.bannerDisc.hidden;
    ctx.actions.renderChrome();
    if (bannerWasHidden === ctx.els.bannerDisc.hidden) {
      ctx.actions.fitAndResize(entry);
    }
    await loadExitOutput(ctx, entry);
  }

  async function reconcileClosedSession(ctx, entry) {
    const { state, actions } = ctx;
    if (!state.unlocked || entry.disposed || state.tabs.get(entry.id) !== entry) return;
    let data;
    try {
      data = await actions.fetchJson('/api/terms');
    } catch {
      actions.scheduleReconnect(entry);
      return;
    }
    if (entry.disposed || entry.ws || state.tabs.get(entry.id) !== entry || !state.unlocked) return;
    if (data && data.unlocked === false) {
      actions.applyCapability(data, { keepId: entry.id });
      actions.renderChrome();
      return;
    }
    if (!data || !Array.isArray(data.sessions)) {
      entry.status = 'disconnected';
      actions.renderChrome();
      return;
    }
    actions.applyCapability(data, { keepId: entry.id });
    if (entry.disposed || entry.ws || state.tabs.get(entry.id) !== entry || !state.unlocked) return;
    const session = state.sessions.find((s) => s.id === entry.id);
    if (!session) {
      entry.status = 'ended';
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
    loadExitOutput,
    parseWsControlMessage,
    handleWsMessage,
    openExitedSession,
    reconcileClosedSession,
  });
})();
