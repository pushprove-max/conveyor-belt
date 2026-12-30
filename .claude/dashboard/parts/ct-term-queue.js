// SPDX-License-Identifier: Apache-2.0
// Write queue, backpressure, pause draining, and per-connection reply generation guard for parts/ct-term.js.
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const CHUNK_BYTES = 16 * 1024;
  const HIGH_WATER_BYTES = 256 * 1024;
  const LOW_WATER_BYTES = 64 * 1024;

  function emitBackpressure(state, next) {
    if (state.backpressured === next) return;
    state.backpressured = next;
    if (typeof state.onBackpressure === 'function') state.onBackpressure(next);
  }

  function isRenderPaused(state) {
    return state.manualPaused || state.hiddenPaused || state.surfaceHidden;
  }

  function readWriteMeta(state, data) {
    if (!data || typeof data !== 'object') return null;
    return state.chunkMeta.get(data) || null;
  }

  function shouldAllowReply(state) {
    const active = state.activeWrite;
    return !active || (!active.noReply && active.gen === state.writeGen);
  }

  function installWriteGenHook(state, term) {
    const writeBuffer = term && term._core && term._core._writeBuffer;
    if (!writeBuffer || typeof writeBuffer._action !== 'function') return;
    const origAction = writeBuffer._action;
    writeBuffer._action = function wrappedWriteAction(data, ...rest) {
      const prev = state.activeWrite;
      state.activeWrite = readWriteMeta(state, data);
      try {
        const res = origAction.call(this, data, ...rest);
        if (res && typeof res.then === 'function') {
          return res.finally(() => { state.activeWrite = prev; });
        }
        state.activeWrite = prev;
        return res;
      } catch (err) {
        state.activeWrite = prev;
        throw err;
      }
    };
    state.disposables.push({ dispose: () => { writeBuffer._action = origAction; } });
  }

  function settleChunk(state, entry) {
    if (!entry || entry.settled || state.disposed) return;
    entry.settled = true;
    state.inFlightEntries.delete(entry);
    state.pendingBytes = Math.max(0, state.pendingBytes - entry.chunk.byteLength);
    if (state.backpressured && state.pendingBytes <= LOW_WATER_BYTES) {
      emitBackpressure(state, false);
    }
    if (entry.onDone && entry.gen === state.writeGen) entry.onDone();
  }

  function dropStaleQueue(state) {
    if (state.queue.length === 0) return;
    let droppedBytes = 0;
    for (const entry of state.queue) droppedBytes += entry.chunk.byteLength;
    state.queue.length = 0;
    state.pendingBytes = Math.max(0, state.pendingBytes - droppedBytes);
    if (state.backpressured && state.pendingBytes <= LOW_WATER_BYTES) {
      emitBackpressure(state, false);
    }
  }

  function dispatchOneChunk(state) {
    const entry = state.queue.shift();
    if (!entry) return false;
    const meta = { gen: entry.gen, noReply: entry.noReply };
    state.chunkMeta.set(entry.chunk, meta);
    const prevActive = state.activeWrite;
    // Browsers throttle write callbacks in hidden tabs or covered Chat panes; omit the callback so draining never stalls.
    if (state.hiddenPaused || state.surfaceHidden) {
      state.activeWrite = meta;
      state.inWrite = true;
      try {
        state.term.write(entry.chunk);
      } finally {
        state.activeWrite = prevActive;
        state.inWrite = false;
      }
      settleChunk(state, entry);
      return true;
    }
    let syncDone = false;
    let inThisCall = true;
    state.inFlightEntries.add(entry);
    state.activeWrite = meta;
    state.inWrite = true;
    try {
      state.term.write(entry.chunk, () => {
        if (inThisCall) {
          syncDone = true;
          return;
        }
        settleChunk(state, entry);
        if (!state.flushing) flushQueue(state);
      });
    } catch (err) {
      state.inFlightEntries.delete(entry);
      throw err;
    } finally {
      inThisCall = false;
      state.activeWrite = prevActive;
      state.inWrite = false;
    }
    if (syncDone) settleChunk(state, entry);
    return true;
  }

  function flushQueue(state) {
    if (state.flushing || state.disposed || !state.term) return;
    state.flushing = true;
    try {
      while (!state.manualPaused && state.queue.length > 0 && !state.disposed) {
        if (!dispatchOneChunk(state)) break;
      }
    } finally {
      state.flushing = false;
    }
  }

  function enqueueChunks(state, bytes, onDone, opts) {
    if (bytes.byteLength === 0) {
      if (typeof onDone === 'function') onDone();
      return;
    }
    const gen = state.writeGen;
    const noReply = Boolean(opts && opts.suppressReplies);
    for (let offset = 0; offset < bytes.byteLength; offset += CHUNK_BYTES) {
      const end = Math.min(bytes.byteLength, offset + CHUNK_BYTES);
      const isLast = end === bytes.byteLength;
      const chunk = bytes.subarray(offset, end);
      state.queue.push({ chunk, onDone: isLast && typeof onDone === 'function' ? onDone : null, settled: false, gen, noReply });
      state.pendingBytes += chunk.byteLength;
    }
    if (!state.backpressured && state.pendingBytes >= HIGH_WATER_BYTES) {
      emitBackpressure(state, true);
    }
  }

  function syncPause(state) {
    if (state.disposed || !state.term) return;
    if (isRenderPaused(state)) {
      if ((state.hiddenPaused || state.surfaceHidden) && state.inFlightEntries.size > 0) {
        for (const entry of Array.from(state.inFlightEntries)) {
          settleChunk(state, entry);
        }
      }
      if (!state.manualPaused) flushQueue(state);
      return;
    }
    flushQueue(state);
  }

  function beginAttach(state) {
    if (state.disposed) return state.writeGen;
    state.writeGen += 1;
    dropStaleQueue(state);
    if (state.osc52) state.osc52.suppress();
    return state.writeGen;
  }

  window.CT_TERM_QUEUE = Object.freeze({
    CHUNK_BYTES,
    HIGH_WATER_BYTES,
    LOW_WATER_BYTES,
    shouldAllowReply,
    installWriteGenHook,
    dropStaleQueue,
    flushQueue,
    enqueueChunks,
    syncPause,
    beginAttach,
  });
})();
