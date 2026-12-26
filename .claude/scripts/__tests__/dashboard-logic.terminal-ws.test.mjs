// SPDX-License-Identifier: Apache-2.0
// Unit tests for batched WebSocket acks and ack timer cleanup in terminal-ws.js (window.DASH_TERM_WS, #3847).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const WS_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-ws.js'), 'utf8');
const STATE_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-state.js'), 'utf8');

function createHarness({ readyState = 1, startTimerId = 0, asyncWrite = false } = {}) {
  let nextTimerId = startTimerId;
  const timers = [];
  const clearedIds = [];
  const sent = [];
  const notices = [];
  const pendingWrites = [];
  const window = {
    ArrayBuffer,
    Uint8Array,
    TextEncoder,
    DASH_TERM_UI: { HISTORY_DEFAULT_LINES: 2000, clearEntryTouchSelection() {} },
    setTimeout(fn, ms) {
      const rec = { id: nextTimerId++, fn, ms, cleared: false, ran: false };
      timers.push(rec);
      return rec.id;
    },
    clearTimeout(id) {
      clearedIds.push(id);
      const rec = timers.find((t) => t.id === id);
      if (rec) rec.cleared = true;
    },
  };
  new Function('window', STATE_SRC)(window);
  new Function('window', WS_SRC)(window);

  const ws = {
    readyState,
    closed: false,
    close() {
      this.closed = true;
      this.readyState = 3;
    },
  };
  const entry = {
    id: 's-1',
    ws,
    status: 'connected',
    disposed: false,
    hasOutput: false,
    exitOutputLoaded: false,
    pendingAckBytes: 0,
    ackTimer: null,
    adapter: {
      write(bytes, onDone) {
        if (asyncWrite) {
          pendingWrites.push({ bytes, onDone });
          return;
        }
        if (typeof onDone === 'function') onDone();
      },
    },
  };
  const ctx = {
    els: { bannerDisc: { hidden: true } },
    state: { unlocked: true, sessions: [{ id: 's-1', dead: false }], tabs: new Map([['s-1', entry]]) },
    actions: {
      sendWsJson(target, payload) { sent.push({ entry: target, payload }); },
      fetchJson: async () => ({ lines: [] }),
      showNotice(msg) { notices.push(msg); },
      renderChrome() {},
      fitAndResize() {},
      applyCapability() {},
      scheduleReconnect() {},
    },
  };

  function flushTimers(delayMs) {
    for (const rec of timers) {
      if (!rec.cleared && !rec.ran && (delayMs === undefined || rec.ms <= delayMs)) {
        rec.ran = true;
        rec.fn();
      }
    }
  }

  return {
    termWs: window.DASH_TERM_WS,
    ctx,
    entry,
    ws,
    sent,
    timers,
    clearedIds,
    notices,
    pendingWrites,
    flushTimers,
  };
}

// Bug it catches (#3847): small interactive frames sent an ack immediately per frame or armed multiple timers,
// or treated fake/valid timer id 0 as falsy and double-scheduled the idle flush.
test('batches small frames behind one 100ms idle timer (including timer id 0) and sends summed bytes', () => {
  const h = createHarness({ startTimerId: 0 });
  assert.equal(h.termWs.ACK_FLUSH_BYTES, 16384);
  assert.equal(h.termWs.ACK_FLUSH_DELAY_MS, 100);

  h.termWs.handleWsMessage(h.ctx, h.entry, { data: new Uint8Array(1).buffer });
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: new Uint8Array(5).buffer });
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: new Uint8Array(100).buffer });

  assert.equal(h.sent.length, 0);
  assert.equal(h.entry.pendingAckBytes, 106);
  assert.equal(h.entry.ackTimer, 0);
  assert.equal(h.timers.length, 1);
  assert.equal(h.timers[0].ms, 100);

  h.flushTimers(100);
  assert.deepEqual(h.sent.map((m) => m.payload), [{ type: 'ack', bytes: 106 }]);
  assert.equal(h.entry.pendingAckBytes, 0);
  assert.equal(h.entry.ackTimer, null);
  assert.deepEqual(h.clearedIds, [0]);
});

// Bug it catches (#3847): crossing the 16384-byte threshold waited for the idle timer or left the timer armed,
// causing a duplicate or zero-byte ack later or delaying backpressure relief.
test('flushes immediately at >= 16384 bytes and cancels any active idle timer', () => {
  const h = createHarness({ startTimerId: 7 });

  h.termWs.handleWsMessage(h.ctx, h.entry, { data: new Uint8Array(1000).buffer });
  assert.equal(h.sent.length, 0);
  assert.equal(h.entry.ackTimer, 7);

  h.termWs.handleWsMessage(h.ctx, h.entry, { data: new Uint8Array(15384).buffer });
  assert.deepEqual(h.sent.map((m) => m.payload), [{ type: 'ack', bytes: 16384 }]);
  assert.equal(h.entry.pendingAckBytes, 0);
  assert.equal(h.entry.ackTimer, null);
  assert.deepEqual(h.clearedIds, [7]);

  // Advancing past the old idle window must not send a second ack.
  h.flushTimers(100);
  assert.equal(h.sent.length, 1);
});

// Bug it catches (#3847): a buffered ack flushed after the socket closed, or a late async write callback
// re-armed a timer / sent a stale ack after the socket closed, was replaced, or the entry was disposed.
test('guards against sending acks or arming timers on closed, replaced, or disposed sockets', () => {
  // Case 1: socket closes while idle ack timer is already pending.
  const h1 = createHarness({ startTimerId: 1 });
  h1.termWs.handleWsMessage(h1.ctx, h1.entry, { data: new Uint8Array(42).buffer });
  assert.equal(h1.entry.pendingAckBytes, 42);
  h1.ws.readyState = 3;
  h1.flushTimers(100);
  assert.equal(h1.sent.length, 0);
  assert.equal(h1.entry.pendingAckBytes, 0);
  assert.equal(h1.entry.ackTimer, null);

  // Case 2: threshold frame arrives when socket is already closed.
  const h2 = createHarness({ readyState: 3 });
  h2.termWs.handleWsMessage(h2.ctx, h2.entry, { data: new Uint8Array(16384).buffer });
  assert.equal(h2.sent.length, 0);
  assert.equal(h2.entry.pendingAckBytes, 0);
  assert.equal(h2.entry.ackTimer, null);
  assert.equal(h2.timers.length, 0);

  // Case 3: async write completes after socket is replaced or entry is disposed.
  const h3 = createHarness({ asyncWrite: true });
  h3.termWs.handleWsMessage(h3.ctx, h3.entry, { data: new Uint8Array(16384).buffer });
  const staleWrite = h3.pendingWrites[0];
  h3.entry.ws = { readyState: 1 };
  staleWrite.onDone();
  assert.equal(h3.sent.length, 0);
  assert.equal(h3.entry.pendingAckBytes, 0);
  assert.equal(h3.timers.length, 0);

  h3.termWs.handleWsMessage(h3.ctx, h3.entry, { data: new Uint8Array(10).buffer });
  const disposedWrite = h3.pendingWrites[1];
  h3.entry.disposed = true;
  disposedWrite.onDone();
  assert.equal(h3.sent.length, 0);
  assert.equal(h3.entry.pendingAckBytes, 0);
  assert.equal(h3.timers.length, 0);
});

// Bug it catches: a late session list undid Disconnect after a socket drop.
test('reconcileClosedSession ignores a reply after Disconnect cancels the connection', async () => {
  const { termWs, ctx, entry } = createHarness();
  entry.ws = null;
  entry.connectSeq = 1;
  entry.status = 'connecting';
  ctx.actions.fetchJson = async () => ({ sessions: [] });
  ctx.actions.applyCapability = () => assert.fail('stale session list applied');
  const pending = termWs.reconcileClosedSession(ctx, entry);
  termWs.cancelPendingConnect(entry);
  entry.status = 'disconnected';
  await pending;
  assert.equal(entry.status, 'disconnected');
});

// Bug it catches (#3847): clearPendingAck, openExitedSession, or reconcileClosedSession left an ack timer
// running or pendingAckBytes non-zero after exit/close/reconcile.
test('clearPendingAck, openExitedSession, and reconcileClosedSession clear pending ack timer and byte count', async () => {
  const h1 = createHarness({ startTimerId: 0 });
  h1.termWs.handleWsMessage(h1.ctx, h1.entry, { data: new Uint8Array(256).buffer });
  assert.equal(h1.entry.ackTimer, 0);
  assert.equal(h1.entry.pendingAckBytes, 256);
  h1.termWs.clearPendingAck(h1.entry);
  assert.equal(h1.entry.ackTimer, null);
  assert.equal(h1.entry.pendingAckBytes, 0);
  assert.deepEqual(h1.clearedIds, [0]);
  h1.flushTimers(100);
  assert.equal(h1.sent.length, 0);

  // Safe on null/undefined entries.
  assert.doesNotThrow(() => h1.termWs.clearPendingAck(null));

  const h2 = createHarness({ startTimerId: 3 });
  h2.termWs.handleWsMessage(h2.ctx, h2.entry, { data: new Uint8Array(128).buffer });
  await h2.termWs.openExitedSession(h2.ctx, h2.entry);
  assert.equal(h2.ws.closed, true);
  assert.equal(h2.entry.ws, null);
  assert.equal(h2.entry.status, 'exited');
  assert.equal(h2.entry.ackTimer, null);
  assert.equal(h2.entry.pendingAckBytes, 0);
  assert.deepEqual(h2.clearedIds, [3]);
  h2.flushTimers(100);
  assert.equal(h2.sent.length, 0);

  const h3 = createHarness({ startTimerId: 5 });
  h3.termWs.handleWsMessage(h3.ctx, h3.entry, { data: new Uint8Array(64).buffer });
  h3.entry.ws = null;
  await h3.termWs.reconcileClosedSession(h3.ctx, h3.entry);
  assert.equal(h3.entry.ackTimer, null);
  assert.equal(h3.entry.pendingAckBytes, 0);
  assert.deepEqual(h3.clearedIds, [5]);
  h3.flushTimers(100);
  assert.equal(h3.sent.length, 0);
});
