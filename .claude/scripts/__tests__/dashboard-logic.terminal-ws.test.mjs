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
const UI_SRC = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal-ui.js'), 'utf8');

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
  new Function('window', UI_SRC)(window);
  window.DASH_TERM_UI = Object.freeze({
    ...window.DASH_TERM_UI,
    clearEntryTouchSelection() {},
  });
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
      sendWsJson(target, payload) {
        if (!target || !target.ws || target.ws.readyState !== 1) return false;
        sent.push({ entry: target, payload });
        return true;
      },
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

// Bug it catches (#4550 slice 1): parseWsControlMessage dropped or accepted malformed copyMode frames,
// handleWsMessage failed to update adapter copyMode, or closeEntryWs left copyMode stuck true after disconnect.
test('copyMode control frames validate strictly, update the adapter, and clear on close', () => {
  const h = createHarness();
  assert.deepEqual(h.termWs.parseWsControlMessage('{"type":"copyMode","inMode":true}'), { type: 'copyMode', inMode: true });
  assert.deepEqual(h.termWs.parseWsControlMessage('{"type":"copyMode","inMode":false}'), { type: 'copyMode', inMode: false });
  for (const bad of [
    '{"type":"copyMode"}',
    '{"type":"copyMode","inMode":1}',
    '{"type":"copyMode","inMode":"true"}',
    '{"type":"copyMode","inMode":true,"extra":1}',
  ]) {
    assert.equal(h.termWs.parseWsControlMessage(bad), null, `expected null for ${bad}`);
  }
  const seen = [];
  h.entry.adapter.setCopyMode = (on) => seen.push(on);
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"copyMode","inMode":true}' });
  assert.equal(h.entry.copyMode, true);
  assert.deepEqual(seen, [true]);
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"copyMode","inMode":false}' });
  assert.equal(h.entry.copyMode, false);
  assert.deepEqual(seen, [true, false]);
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"copyMode","inMode":true}' });
  h.termWs.closeEntryWs(h.entry);
  assert.equal(h.entry.copyMode, false);
  assert.deepEqual(seen, [true, false, true, false]);
});

// Bug it catches (#4501, D1; #4503): wsUrlForSession omitted pre-attach dimensions, failed to clamp out-of-range
// sizes to server bounds (1..500 x 1..200), omitted ?passive=1 when passive, or appended dims when invalid.
test('wsUrlForSession appends clamped cols and rows, sets passive=1 when passive, and omits query when invalid', () => {
  const { termWs } = createHarness();
  const httpsLoc = { protocol: 'https:', host: 'localhost:8443' };
  const httpLoc = { protocol: 'http:', host: 'localhost:8080' };

  assert.equal(termWs.wsUrlForSession('a/b', httpsLoc, { cols: 120, rows: 36 }), 'wss://localhost:8443/ws/term/a%2Fb?cols=120&rows=36');
  assert.equal(termWs.wsUrlForSession('s-1', httpLoc, { cols: 80.9, rows: 24.7 }), 'ws://localhost:8080/ws/term/s-1?cols=80&rows=24');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: 0, rows: 999 }), 'wss://localhost:8443/ws/term/s-1?cols=1&rows=200');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: -10, rows: 250 }), 'wss://localhost:8443/ws/term/s-1?cols=1&rows=200');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: 800, rows: -2 }), 'wss://localhost:8443/ws/term/s-1?cols=500&rows=1');
  // Passive uses ?passive=1 and omits cols/rows; missing or invalid dims omit the query string.
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { passive: true, cols: 120, rows: 36 }), 'wss://localhost:8443/ws/term/s-1?passive=1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc), 'wss://localhost:8443/ws/term/s-1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: null, rows: 24 }), 'wss://localhost:8443/ws/term/s-1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: '', rows: 24 }), 'wss://localhost:8443/ws/term/s-1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: NaN, rows: 24 }), 'wss://localhost:8443/ws/term/s-1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: 80 }), 'wss://localhost:8443/ws/term/s-1');
  assert.equal(termWs.wsUrlForSession('s-1', httpsLoc, { cols: true, rows: 24 }), 'wss://localhost:8443/ws/term/s-1');
});

// Bug it catches (#4501, D2): parseWsControlMessage dropped pong frames, accepted unexpected keys on pong,
// or broke exited message parsing.
test('parseWsControlMessage accepts exact pong and rejects extra fields while preserving exited parsing', () => {
  const { termWs } = createHarness();
  assert.deepEqual(termWs.parseWsControlMessage('{"type":"pong"}'), { type: 'pong' });
  assert.equal(termWs.parseWsControlMessage('{"type":"pong","extra":1}'), null);
  assert.equal(termWs.parseWsControlMessage('{"type":"ping"}'), null);
  assert.deepEqual(termWs.parseWsControlMessage('{"type":"exited","exitStatus":0}'), { type: 'exited', exitStatus: 0 });
  assert.deepEqual(termWs.parseWsControlMessage('{"type":"exited"}'), { type: 'exited', exitStatus: null });
  assert.equal(termWs.parseWsControlMessage('not-json'), null);
});

// Bug it catches (#4501, D2): close code 1012 waited the full 1 s backoff on first retry or stopped using
// exponential backoff on subsequent retries.
test('reconnectDelayForAttempt jitters first 1012 retry around 250 ms and keeps exponential backoff otherwise', () => {
  const { termWs } = createHarness();
  assert.equal(termWs.reconnectDelayForAttempt(1, 1012, () => 0), 200);
  assert.equal(termWs.reconnectDelayForAttempt(1, 1012, () => 0.5), 250);
  assert.equal(termWs.reconnectDelayForAttempt(1, 1012, () => 1), 300);
  assert.equal(termWs.reconnectDelayForAttempt(2, 1012, () => 0.5), 2000);
  assert.equal(termWs.reconnectDelayForAttempt(3, 1012, () => 0.5), 4000);
  assert.equal(termWs.reconnectDelayForAttempt(1, 1006, () => 0.5), 1000);
  assert.equal(termWs.reconnectDelayForAttempt(1, null, () => 0.5), 1000);
});

// Bug it catches (#4501, D2): transient initial ticket failures (network error, 502, 503, 504) halted at
// error instead of retrying, or non-transient/auth errors entered retry loops.
test('shouldRetryTicketError retries transient initial ticket errors and stops on auth/not-found or non-transient initial errors', () => {
  const { termWs } = createHarness();
  assert.equal(termWs.shouldRetryTicketError(new TypeError('Failed to fetch'), 0), true);
  assert.equal(termWs.shouldRetryTicketError({ status: 502 }, 0), true);
  assert.equal(termWs.shouldRetryTicketError({ status: 503 }, 0), true);
  assert.equal(termWs.shouldRetryTicketError({ status: 504 }, 0), true);
  assert.equal(termWs.shouldRetryTicketError({ status: 400 }, 0), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 401 }, 0), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 403 }, 0), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 404 }, 0), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 500 }, 0), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 500 }, 1), true);
  assert.equal(termWs.shouldRetryTicketError({ status: 401 }, 1), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 403 }, 1), false);
  assert.equal(termWs.shouldRetryTicketError({ status: 404 }, 1), false);
});

// Bug it catches (#4501, D2): wake ping timeout treated timer id 0 as falsy, pushed back an active deadline
// on repeated wakes, failed to cancel on pong, or leaked the timer across closeEntryWs.
test('sendWakePing arms one 2 s timeout (including timer id 0), pong cancels it, and closeEntryWs clears it', () => {
  const h = createHarness({ startTimerId: 0 });
  h.entry.probeTimer = null;
  assert.equal(h.termWs.WAKE_PING_TIMEOUT_MS, 2000);
  assert.equal(h.termWs.sendWakePing(h.ctx, h.entry), true);
  assert.deepEqual(h.sent.map((m) => m.payload), [{ type: 'ping' }]);
  assert.equal(h.entry.probeTimer, 0);
  assert.equal(h.timers.length, 1);
  assert.equal(h.timers[0].ms, 2000);

  // Second wake sends ping but keeps the original probe deadline.
  assert.equal(h.termWs.sendWakePing(h.ctx, h.entry), true);
  assert.equal(h.sent.length, 2);
  assert.equal(h.timers.length, 1);

  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"pong"}' });
  assert.equal(h.entry.probeTimer, null);
  assert.deepEqual(h.clearedIds, [0]);
  h.flushTimers(2000);
  assert.equal(h.ws.closed, false);

  // Closing the socket clears any active probe timer.
  assert.equal(h.termWs.sendWakePing(h.ctx, h.entry), true);
  assert.equal(h.entry.probeTimer, 1);
  h.termWs.closeEntryWs(h.entry);
  assert.equal(h.entry.probeTimer, null);
  assert.deepEqual(h.clearedIds, [0, 1]);
});

// Bug it catches (#4501, D4; #4566): reconnecting reuses the mounted adapter without remounting, so if
// attachWsEvents did not call adapter.beginAttach() on open before render/resize, reconnect redraw
// OSC 52 bursts or stale queued replies would leak onto the new socket.
test('attachWsEvents calls adapter.beginAttach on WebSocket open before renderChrome and fitAndResize', () => {
  const h = createHarness();
  const order = [];
  h.entry.adapter.beginAttach = () => { order.push('beginAttach'); };
  h.ctx.actions.renderChrome = () => { order.push('renderChrome'); };
  h.ctx.actions.fitAndResize = () => { order.push('fitAndResize'); };
  h.ctx.actions.clearExternalNotice = () => {};
  h.ctx.actions.focusEntry = () => {};
  const listeners = new Map();
  h.ws.addEventListener = (type, fn) => listeners.set(type, fn);
  h.termWs.attachWsEvents(h.ctx, h.entry, h.ws);
  listeners.get('open')();
  assert.deepEqual(order, ['beginAttach', 'renderChrome', 'fitAndResize']);
  // Second open (reconnect on the same adapter) triggers attach suppression again.
  listeners.get('open')();
  assert.deepEqual(order, ['beginAttach', 'renderChrome', 'fitAndResize', 'beginAttach', 'renderChrome', 'fitAndResize']);
});

// Bug it catches (#4566): loadExitOutput replayed capture-pane lines without suppressReplies, allowing
// queries inside ended-session output to emit terminal replies.
test('loadExitOutput writes replay bytes with suppressReplies', async () => {
  const h = createHarness();
  const writes = [];
  h.entry.adapter.write = (bytes, onDone, opts) => {
    writes.push({ text: new TextDecoder().decode(bytes), onDone, opts });
  };
  h.ctx.actions.fetchJson = async () => ({ lines: ['\x1b[c', 'done'] });
  await h.termWs.loadExitOutput(h.ctx, h.entry);
  assert.equal(writes.length, 1);
  assert.equal(writes[0].text, '\x1b[c\r\ndone');
  assert.equal(writes[0].onDone, undefined);
  assert.deepEqual(writes[0].opts, { suppressReplies: true });
});

// Bug it catches (#4546 D2): passive browser grid ignored server size frames, failed to refresh
// stale cells on resize, accepted malformed size/error frames, or allowed the close handler to
// overwrite a fatal size error and trigger a reconnect loop.
test('handleWsMessage applies passive size updates with refresh, ignores size when active, and stops on fatal error frames', () => {
  const h = createHarness();
  assert.deepEqual(h.termWs.parseWsControlMessage('{"type":"size","cols":120,"rows":41}'), { type: 'size', cols: 120, rows: 41 });
  assert.equal(h.termWs.parseWsControlMessage('{"type":"size","cols":0,"rows":41}'), null);
  assert.equal(h.termWs.parseWsControlMessage('{"type":"size","cols":120,"rows":201}'), null);
  assert.equal(h.termWs.parseWsControlMessage('{"type":"size","cols":120,"rows":41,"x":1}'), null);
  assert.deepEqual(h.termWs.parseWsControlMessage('{"type":"error","message":"Bad size"}'), { type: 'error', message: 'Bad size' });
  assert.equal(h.termWs.parseWsControlMessage('{"type":"error","message":"   "}'), null);
  assert.equal(h.termWs.parseWsControlMessage('{"type":"error","message":"x","extra":1}'), null);

  const calls = [];
  let chromeRenders = 0;
  h.entry.passive = false;
  h.entry.cols = 135;
  h.entry.rows = 46;
  h.entry.adapter.resize = (c, r) => { calls.push(['resize', c, r]); return { cols: c, rows: r }; };
  h.entry.adapter.refresh = () => { calls.push(['refresh']); };
  h.ctx.actions.renderChrome = () => { chromeRenders += 1; };

  // Non-passive entry ignores server size frames.
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"size","cols":120,"rows":41}' });
  assert.deepEqual(calls, []);
  assert.equal(chromeRenders, 0);

  // Passive entry resizes, refreshes to clear stale cells, and redraws chrome when dims change.
  h.entry.passive = true;
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"size","cols":120,"rows":41}' });
  assert.deepEqual([h.entry.cols, h.entry.rows], [120, 41]);
  assert.deepEqual(calls, [['resize', 120, 41], ['refresh']]);
  assert.equal(chromeRenders, 1);

  // Fatal error frame closes the socket before close fires so status stays error and no reconnect runs.
  const listeners = new Map();
  let reconciled = false;
  h.ws.addEventListener = (type, fn) => listeners.set(type, fn);
  h.ctx.actions.reconcileClosedSession = () => { reconciled = true; };
  h.ctx.actions.clearExternalNotice = () => {};
  h.termWs.attachWsEvents(h.ctx, h.entry, h.ws);
  h.termWs.handleWsMessage(h.ctx, h.entry, { data: '{"type":"error","message":"Could not read terminal window size."}' });
  assert.equal(h.ws.closed, true);
  assert.equal(h.entry.ws, null);
  assert.equal(h.entry.status, 'error');
  assert.equal(h.entry.errorMessage, 'Could not read terminal window size.');
  listeners.get('close')({ code: 1011 });
  assert.equal(h.entry.status, 'error');
  assert.equal(reconciled, false);
});
