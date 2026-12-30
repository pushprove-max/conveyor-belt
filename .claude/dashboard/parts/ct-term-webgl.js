// SPDX-License-Identifier: Apache-2.0
// Desktop WebGL addon lifecycle for parts/ct-term.js (#4504): disposes idle hidden contexts after 30 s,
// evicts least-recently-used hidden contexts above 4 per window, reattaches on reveal without touching
// the terminal buffer or WebSocket, and retries once after 100 ms on context loss before DOM fallback.
(() => {
  'use strict';

  const WEBGL_IDLE_MS = 30_000;
  const WEBGL_MAX_CONTEXTS = 4;
  const WEBGL_RETRY_MS = 100;
  const REGISTRIES = new WeakMap();

  function getRegistry(win) {
    let reg = REGISTRIES.get(win);
    if (!reg) {
      reg = { active: new Set(), seq: 0 };
      REGISTRIES.set(win, reg);
    }
    return reg;
  }

  function isEffectiveVisible(state) {
    return Boolean(state.paneVisible && !state.hiddenPaused && !state.surfaceHidden);
  }

  function clearIdleTimer(state) {
    if (state.webglIdleTimer !== null) {
      state.win.clearTimeout(state.webglIdleTimer);
      state.webglIdleTimer = null;
    }
  }

  function clearRetryTimer(state) {
    if (state.webglRetryTimer !== null) {
      state.win.clearTimeout(state.webglRetryTimer);
      state.webglRetryTimer = null;
    }
  }

  function disposeAddon(state) {
    clearIdleTimer(state);
    const disposeOne = state.webglHelpers.disposeOne;
    const sub = state.webglLossSub;
    state.webglLossSub = null;
    disposeOne(sub);
    const addon = state.webglAddon;
    state.webglAddon = null;
    disposeOne(addon);
    getRegistry(state.win).active.delete(state);
  }

  function evictOverflow(registry, excludeState, limit) {
    if (registry.active.size <= limit) return;
    const hidden = [];
    for (const entry of registry.active) {
      if (entry !== excludeState && !isEffectiveVisible(entry)) hidden.push(entry);
    }
    hidden.sort((a, b) => a.webglLastUsed - b.webglLastUsed);
    while (registry.active.size > limit && hidden.length > 0) {
      disposeAddon(hidden.shift());
    }
  }

  function scheduleIdleDispose(state) {
    if (state.webglIdleTimer !== null || !state.webglAddon) return;
    state.webglIdleTimer = state.win.setTimeout(() => {
      state.webglIdleTimer = null;
      if (!state.disposed && !isEffectiveVisible(state) && state.webglAddon) disposeAddon(state);
    }, WEBGL_IDLE_MS);
  }

  function handleContextLoss(state, lostAddon) {
    if (state.disposed || state.webglAddon !== lostAddon) return;
    disposeAddon(state);
    if (state.webglRetried) {
      state.webglDisabled = true;
      return;
    }
    state.webglRetried = true;
    clearRetryTimer(state);
    state.webglRetryTimer = state.win.setTimeout(() => {
      state.webglRetryTimer = null;
      if (state.disposed || !state.webglEnabled || state.webglDisabled || state.webglAddon) return;
      if (!isEffectiveVisible(state)) return;
      attach(state);
    }, WEBGL_RETRY_MS);
  }

  function attach(state) {
    if (state.disposed || !state.webglEnabled || state.webglDisabled || !state.webglCtor || !state.term) return false;
    const registry = getRegistry(state.win);
    if (state.webglAddon) {
      state.webglLastUsed = ++registry.seq;
      return true;
    }
    evictOverflow(registry, state, WEBGL_MAX_CONTEXTS - 1);
    try {
      const addon = new state.webglCtor();
      state.webglAddon = addon;
      if (typeof addon.onContextLoss === 'function') {
        const sub = addon.onContextLoss(() => handleContextLoss(state, addon));
        if (sub && typeof sub.dispose === 'function') state.webglLossSub = sub;
      }
      state.webglHelpers.loadAddon(state.term, addon);
      if (state.webglAddon === addon) {
        registry.active.add(state);
        state.webglLastUsed = ++registry.seq;
        return true;
      }
      return false;
    } catch {
      state.webglDisabled = true;
      disposeAddon(state);
      return false;
    }
  }

  function init(state, WebglAddon, opts, helpers) {
    state.webglCtor = WebglAddon || null;
    state.webglHelpers = helpers;
    state.webglEnabled = opts?.webgl !== false && typeof WebglAddon === 'function';
    state.webglDisabled = false;
    state.webglRetried = false;
    state.paneVisible = opts?.visible !== false;
    state.surfaceHidden = Boolean(opts?.surfaceHidden);
    if (state.webglEnabled && isEffectiveVisible(state)) attach(state);
  }

  function syncVisibility(state) {
    if (state.disposed || !state.term) return;
    const registry = getRegistry(state.win);
    if (isEffectiveVisible(state)) {
      clearIdleTimer(state);
      if (state.webglAddon) {
        state.webglLastUsed = ++registry.seq;
      } else if (state.webglEnabled && !state.webglDisabled && state.webglRetryTimer === null) {
        attach(state);
      }
      return;
    }
    if (state.webglAddon) {
      // Only stamp recency on the transition into hidden (idle timer not yet armed);
      // re-syncing already-hidden tabs on visibilitychange must preserve LRU order.
      if (state.webglIdleTimer === null) state.webglLastUsed = ++registry.seq;
      evictOverflow(registry, null, WEBGL_MAX_CONTEXTS);
      if (state.webglAddon) scheduleIdleDispose(state);
    }
  }

  function setVisible(state, visible) {
    const next = Boolean(visible);
    if (state.paneVisible === next) return;
    state.paneVisible = next;
    syncVisibility(state);
  }

  function setSurfaceHidden(state, hidden) {
    const next = Boolean(hidden);
    if (state.surfaceHidden === next) return;
    state.surfaceHidden = next;
    if (next) {
      disposeAddon(state);
      return;
    }
    syncVisibility(state);
  }

  function dispose(state) {
    clearRetryTimer(state);
    if (state.webglHelpers) disposeAddon(state);
  }

  window.CT_TERM_WEBGL = Object.freeze({
    WEBGL_IDLE_MS,
    WEBGL_MAX_CONTEXTS,
    WEBGL_RETRY_MS,
    init,
    setVisible,
    setSurfaceHidden,
    syncVisibility,
    dispose,
  });
})();
