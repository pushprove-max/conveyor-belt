// SPDX-License-Identifier: Apache-2.0
// Collapsible, resizable right-hand /pulse dock controller for /terminal (#3718):
// lazy unsandboxed iframe lifecycle, persisted open state and width, ?pulse=1 deep link,
// /me auth check with 401 recovery (never treating non-401/SSE errors as logout),
// All projects vs This repo scope switch (remount on click only), Split overlay vs dock,
// phone full-height sheet with the terminal inert, and conveyor-board-layout-2 theme sync.
(() => {
  'use strict';

  const PULSE_STORE_KEY = 'conveyor-terminal-pulse-1';
  const THEME_STORE_KEY = 'conveyor-board-layout-2';
  const PULSE_DEFAULT_WIDTH = 360;
  const PULSE_MIN_WIDTH = 280;
  const PULSE_MAX_WIDTH = 560;
  const PULSE_MAX_VW = 0.45;
  const RESIZE_STEP = 20;
  const RESIZE_STEP_LARGE = 60;
  const ME_MIN_INTERVAL_MS = 5000;

  function parsePulseParam(search) {
    return new URLSearchParams(search || '').get('pulse') === '1';
  }

  function maxPulseWidth(viewportWidth) {
    const w = Number(viewportWidth);
    if (!Number.isFinite(w) || w <= 0) return PULSE_MAX_WIDTH;
    return Math.max(PULSE_MIN_WIDTH, Math.min(PULSE_MAX_WIDTH, Math.floor(w * PULSE_MAX_VW)));
  }

  function clampPulseWidth(width, viewportWidth) {
    const n = Number(width);
    const max = maxPulseWidth(viewportWidth);
    if (!Number.isFinite(n)) return Math.min(PULSE_DEFAULT_WIDTH, max);
    return Math.max(PULSE_MIN_WIDTH, Math.min(max, Math.round(n)));
  }

  function pulseUrlForScope(scope, repo) {
    if (scope === 'repo' && typeof repo === 'string' && repo.trim()) {
      return `/pulse?project=${encodeURIComponent(repo.trim())}`;
    }
    return '/pulse';
  }

  function pulseLayoutMode({ open, width, viewportWidth, splitActive }) {
    if (!open) return 'closed';
    if (window.DASH_TERM_UI.isPhoneViewport(viewportWidth)) return 'sheet';
    if (splitActive) {
      const remaining = Number(viewportWidth) - Number(width);
      return remaining >= window.DASH_TERM_UI.SPLIT_MIN_WIDTH ? 'dock' : 'overlay';
    }
    return 'dock';
  }

  function signinHrefForLocation(loc) {
    const params = new URLSearchParams((loc && loc.search) || '');
    params.set('pulse', '1');
    const path = (loc && loc.pathname) || '/terminal';
    return `/login?next=${encodeURIComponent(`${path}?${params.toString()}`)}`;
  }

  function collectPulseEls(byId) {
    return {
      btnPulse: byId('btn-pulse'),
      pulseResizer: byId('pulse-resizer'),
      pulsePane: byId('pulse-pane'),
      btnPulseAll: byId('btn-pulse-all'),
      btnPulseRepo: byId('btn-pulse-repo'),
      pulseOpenLink: byId('pulse-open-link'),
      btnPulseClose: byId('btn-pulse-close'),
      pulseNotice: byId('pulse-notice'),
      pulseAuth: byId('pulse-auth'),
      pulseSigninLink: byId('pulse-signin-link'),
      pulseFrameHost: byId('pulse-frame-host'),
    };
  }

  function readStorageJson(key) {
    try {
      const parsed = JSON.parse(window.localStorage.getItem(key));
      return parsed && typeof parsed === 'object' ? parsed : {};
    } catch {
      return {};
    }
  }

  function writePulsePrefs(open, width) {
    try {
      window.localStorage.setItem(PULSE_STORE_KEY, JSON.stringify({ open: Boolean(open), width: Math.round(width) }));
    } catch { /* Private storage can be unavailable. */ }
  }

  function applyTheme() {
    const raw = readStorageJson(THEME_STORE_KEY);
    const theme = raw && typeof raw.theme === 'string' ? raw.theme : 'system';
    if (theme === 'light' || theme === 'dark') {
      document.documentElement.dataset.theme = theme;
    } else {
      delete document.documentElement.dataset.theme;
    }
  }

  function activeRepoOf(state) {
    const session = state.activeId ? state.sessions.find((s) => s.id === state.activeId) : null;
    return session && typeof session.repo === 'string' && session.repo.trim() ? session.repo.trim() : '';
  }

  function currentTargetUrl(pulse) {
    return pulseUrlForScope(pulse.scope, pulse.pinnedRepo);
  }

  function unmountIframe(ctx) {
    const { els, pulse } = ctx;
    if (pulse.iframe) {
      try { pulse.iframe.src = 'about:blank'; } catch { /* tearing down */ }
      pulse.iframe.remove();
      pulse.iframe = null;
    }
    els.pulseFrameHost.textContent = '';
    pulse.mountedUrl = null;
  }

  function setPulseNotice(ctx, msg) {
    ctx.actions.setText(ctx.els.pulseNotice, msg || '');
    ctx.els.pulseNotice.hidden = !msg;
  }

  function showAuthExpired(ctx) {
    unmountIframe(ctx);
    ctx.pulse.authExpired = true;
    ctx.pulse.loginReloaded = false;
    setPulseNotice(ctx, '');
    ctx.els.pulseSigninLink.href = signinHrefForLocation(window.location);
    ctx.els.pulseAuth.hidden = false;
  }

  function recheckAuth(ctx) {
    const { pulse } = ctx;
    if (!pulse.open) return;
    if (pulse.lastAuthCheckAt !== null && Date.now() - pulse.lastAuthCheckAt < ME_MIN_INTERVAL_MS) return;
    if (pulse.authExpired) checkAndMount(ctx, currentTargetUrl(pulse));
    else if (pulse.iframe) checkAndMount(ctx, currentTargetUrl(pulse), { keepOnNon401: true });
  }

  function mountIframe(ctx, url) {
    const { els, pulse } = ctx;
    unmountIframe(ctx);
    pulse.authExpired = false;
    setPulseNotice(ctx, '');
    els.pulseAuth.hidden = true;
    const iframe = document.createElement('iframe');
    iframe.className = 'pulse-iframe';
    iframe.title = 'Conveyor Pulse';
    iframe.src = url;
    const onFrameFocus = () => {
      if (pulse.iframe === iframe) recheckAuth(ctx);
    };
    iframe.addEventListener('load', () => {
      if (pulse.iframe !== iframe) return;
      let unreadable = false;
      let path = '';
      let win = null;
      try {
        win = iframe.contentWindow;
        path = win && win.location ? win.location.pathname : '';
      } catch {
        unreadable = true;
      }
      if (unreadable || path === '/login' || path === '/login.html') {
        checkAndMount(ctx, url, { fromLogin: true });
        return;
      }
      pulse.loginReloaded = false;
      if (win && typeof win.addEventListener === 'function') {
        try {
          win.removeEventListener?.('focus', onFrameFocus);
          win.addEventListener('focus', onFrameFocus);
        } catch { /* cross-origin frame cannot bind focus */ }
      }
    });
    els.pulseFrameHost.appendChild(iframe);
    pulse.iframe = iframe;
    pulse.mountedUrl = url;
  }

  function handleAuthOk(ctx, url, keepOnNon401, fromLogin) {
    const { pulse } = ctx;
    if (fromLogin) {
      if (pulse.loginReloaded) {
        unmountIframe(ctx);
        setPulseNotice(ctx, 'Could not load Pulse. Sign in again or open Pulse in a new tab.');
        return;
      }
      pulse.loginReloaded = true;
      mountIframe(ctx, url);
      return;
    }
    if (keepOnNon401 && pulse.mountedUrl === url && pulse.iframe && !pulse.authExpired) {
      setPulseNotice(ctx, '');
      return;
    }
    mountIframe(ctx, url);
  }

  async function checkAndMount(ctx, url, opts) {
    const { pulse } = ctx;
    const seq = (pulse.authSeq += 1);
    const keepOnNon401 = Boolean(opts && opts.keepOnNon401);
    const fromLogin = Boolean(opts && opts.fromLogin);
    pulse.lastAuthCheckAt = Date.now();
    let res;
    try {
      res = await window.fetch('/me', { cache: 'no-store' });
    } catch {
      if (seq !== pulse.authSeq || !pulse.open) return;
      if (fromLogin) unmountIframe(ctx);
      setPulseNotice(ctx, 'Could not verify session. Pulse may be temporarily unreachable.');
      return;
    }
    if (seq !== pulse.authSeq || !pulse.open) return;
    if (res && res.status === 401) {
      showAuthExpired(ctx);
      return;
    }
    if (!res || !res.ok) {
      if (fromLogin) unmountIframe(ctx);
      setPulseNotice(ctx, `Could not load Pulse (${res ? res.status : 'error'}).`);
      return;
    }
    handleAuthOk(ctx, url, keepOnNon401, fromLogin);
  }

  function syncScopeUi(ctx) {
    const { els, state, pulse } = ctx;
    const repo = activeRepoOf(state);
    const isAll = pulse.scope === 'all';
    els.btnPulseAll.classList.toggle('active', isAll);
    els.btnPulseAll.setAttribute('aria-pressed', String(isAll));
    els.btnPulseRepo.classList.toggle('active', !isAll);
    els.btnPulseRepo.setAttribute('aria-pressed', String(!isAll));
    els.btnPulseRepo.disabled = !repo;
    els.btnPulseRepo.title = repo ? `Show Pulse for ${repo}` : 'Open a repo terminal to filter Pulse';
    els.pulseOpenLink.href = pulse.scope === 'repo' ? pulseUrlForScope('repo', repo || pulse.pinnedRepo) : '/pulse';
  }

  function syncLayout(ctx) {
    const { els, state, pulse, actions } = ctx;
    const prevMode = pulse.mode;
    const vw = window.innerWidth;
    const max = maxPulseWidth(vw);
    const effective = clampPulseWidth(pulse.width, vw);
    const mode = pulseLayoutMode({
      open: pulse.open,
      width: effective,
      viewportWidth: vw,
      splitActive: Boolean(state.splitIds),
    });
    pulse.mode = mode;
    els.shell.classList.toggle('pulse-open', mode !== 'closed');
    els.shell.classList.toggle('pulse-overlay', mode === 'overlay');
    els.shell.classList.toggle('pulse-sheet', mode === 'sheet');
    els.pulsePane.hidden = mode === 'closed';
    els.pulseResizer.hidden = mode === 'closed' || mode === 'sheet';
    els.btnPulse.setAttribute('aria-expanded', String(mode !== 'closed'));
    els.btnPulse.classList.toggle('on', mode !== 'closed');
    if (mode === 'sheet') {
      els.pulsePane.style.removeProperty('width');
    } else {
      els.pulsePane.style.width = `${effective}px`;
    }
    els.shell.style.setProperty('--pulse-width', `${effective}px`);
    els.pulseResizer.setAttribute('aria-valuemin', String(PULSE_MIN_WIDTH));
    els.pulseResizer.setAttribute('aria-valuemax', String(max));
    els.pulseResizer.setAttribute('aria-valuenow', String(effective));
    actions.syncPanesInert();
    if (mode === 'sheet' && prevMode !== 'sheet') {
      if (state.railSheetOpen) actions.closeRailSheet();
      if (!els.pulsePane.contains(document.activeElement)) actions.focusQuiet(els.btnPulseClose);
    }
  }

  function setOpen(ctx, open, opts) {
    const { pulse, actions } = ctx;
    const next = Boolean(open);
    const persist = !opts || opts.persist !== false;
    const restoreFocus = Boolean(opts && opts.restoreFocus);
    const wasOpen = pulse.open;
    const wasSheet = pulse.mode === 'sheet';
    pulse.open = next;
    if (persist) writePulsePrefs(next, pulse.width);
    if (!next) {
      pulse.authSeq += 1;
      pulse.authExpired = false;
      pulse.loginReloaded = false;
      setPulseNotice(ctx, '');
      ctx.els.pulseAuth.hidden = true;
      unmountIframe(ctx);
      syncLayout(ctx);
      if (wasSheet && ctx.state.railSheetOpen) actions.closeRailSheet();
      if (wasOpen) {
        actions.fitVisibleEntries();
        if (restoreFocus) actions.restoreFocus(ctx.els.btnPulse);
      }
      return;
    }
    syncScopeUi(ctx);
    syncLayout(ctx);
    actions.fitVisibleEntries();
    if (!pulse.iframe && !pulse.authExpired) {
      pulse.loginReloaded = false;
      checkAndMount(ctx, currentTargetUrl(pulse));
    }
  }

  function setWidth(ctx, rawWidth, persist) {
    const clamped = clampPulseWidth(rawWidth, window.innerWidth);
    ctx.pulse.width = clamped;
    if (persist) writePulsePrefs(ctx.pulse.open, clamped);
    syncLayout(ctx);
    ctx.actions.fitVisibleEntries();
  }

  function selectScope(ctx, scope) {
    const { pulse, state } = ctx;
    if (scope === 'repo') {
      const repo = activeRepoOf(state);
      if (!repo) return;
      pulse.scope = 'repo';
      pulse.pinnedRepo = repo;
    } else {
      pulse.scope = 'all';
      pulse.pinnedRepo = null;
    }
    syncScopeUi(ctx);
    if (!pulse.open) return;
    const url = currentTargetUrl(pulse);
    if (pulse.mountedUrl !== url || pulse.authExpired || !pulse.iframe) {
      pulse.loginReloaded = false;
      checkAndMount(ctx, url);
    }
  }

  function handleResizerKeydown(ctx, ev) {
    if (!ctx.pulse.open || ctx.pulse.mode === 'sheet') return;
    const step = ev.shiftKey ? RESIZE_STEP_LARGE : RESIZE_STEP;
    const vw = window.innerWidth;
    if (ev.key === 'ArrowLeft') {
      ev.preventDefault();
      setWidth(ctx, ctx.pulse.width + step, true);
    } else if (ev.key === 'ArrowRight') {
      ev.preventDefault();
      setWidth(ctx, ctx.pulse.width - step, true);
    } else if (ev.key === 'Home') {
      ev.preventDefault();
      setWidth(ctx, PULSE_MIN_WIDTH, true);
    } else if (ev.key === 'End') {
      ev.preventDefault();
      setWidth(ctx, maxPulseWidth(vw), true);
    }
  }

  function wireResizeEvents(ctx) {
    const { els, pulse } = ctx;
    els.pulseResizer.addEventListener('pointerdown', (ev) => {
      if (ev.button !== undefined && ev.button !== 0) return;
      if (!pulse.open || pulse.mode === 'sheet') return;
      ev.preventDefault();
      const startWidth = clampPulseWidth(pulse.width, window.innerWidth);
      pulse.drag = { pointerId: ev.pointerId, startX: ev.clientX, startWidth, lastX: ev.clientX };
      els.shell.classList.add('pulse-resizing');
      try { els.pulseResizer.setPointerCapture?.(ev.pointerId); } catch { /* unsupported */ }
    });
    const onMove = (ev) => {
      if (!pulse.drag || ev.pointerId !== pulse.drag.pointerId || pulse.drag.lastX === ev.clientX) return;
      pulse.drag.lastX = ev.clientX;
      setWidth(ctx, pulse.drag.startWidth + (pulse.drag.startX - ev.clientX), false);
    };
    const onEnd = (ev) => {
      if (!pulse.drag || ev.pointerId !== pulse.drag.pointerId) return;
      const pid = pulse.drag.pointerId;
      pulse.drag = null;
      els.shell.classList.remove('pulse-resizing');
      try { els.pulseResizer.releasePointerCapture?.(pid); } catch { /* unsupported */ }
      writePulsePrefs(pulse.open, pulse.width);
    };
    els.pulseResizer.addEventListener('pointermove', onMove);
    els.pulseResizer.addEventListener('pointerup', onEnd);
    els.pulseResizer.addEventListener('pointercancel', onEnd);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onEnd);
    window.addEventListener('pointercancel', onEnd);
    els.pulseResizer.addEventListener('keydown', (ev) => handleResizerKeydown(ctx, ev));
  }

  function wirePulseEvents(ctx) {
    const { els, pulse } = ctx;
    els.btnPulse.addEventListener('click', () => {
      setOpen(ctx, !pulse.open, { persist: true, restoreFocus: pulse.open });
    });
    els.btnPulseClose.addEventListener('click', () => {
      setOpen(ctx, false, { persist: true, restoreFocus: true });
    });
    els.btnPulseAll.addEventListener('click', () => selectScope(ctx, 'all'));
    els.btnPulseRepo.addEventListener('click', () => selectScope(ctx, 'repo'));
    wireResizeEvents(ctx);
    window.addEventListener('storage', (ev) => {
      if (ev.key !== THEME_STORE_KEY && ev.key !== null) return;
      try {
        if (ev.storageArea && ev.storageArea !== window.localStorage) return;
      } catch { return; }
      applyTheme();
    });
    window.addEventListener('focus', () => recheckAuth(ctx));
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) recheckAuth(ctx);
    });
  }

  function createTermPulse(deps) {
    const saved = readStorageJson(PULSE_STORE_KEY);
    const width = clampPulseWidth(saved.width, window.innerWidth);
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
      pulse: {
        open: false,
        width,
        mode: 'closed',
        scope: 'all',
        pinnedRepo: null,
        iframe: null,
        mountedUrl: null,
        authSeq: 0,
        authExpired: false,
        lastAuthCheckAt: null,
        loginReloaded: false,
        drag: null,
      },
    };
    applyTheme();
    syncScopeUi(ctx);
    syncLayout(ctx);
    wirePulseEvents(ctx);
    const embedded = Boolean(window.DASH_TERM_CHROME && window.DASH_TERM_CHROME.isEmbedded());
    const shouldOpen = !embedded && (parsePulseParam(window.location.search) || saved.open === true);
    if (shouldOpen) setOpen(ctx, true, { persist: false });
    return {
      syncLayout: () => syncLayout(ctx),
      syncScopeUi: () => syncScopeUi(ctx),
      isOpen: () => ctx.pulse.open,
      isSheetOpen: () => ctx.pulse.mode === 'sheet',
      handleEscape: () => {
        if (ctx.pulse.mode !== 'sheet') return false;
        setOpen(ctx, false, { persist: true, restoreFocus: true });
        return true;
      },
    };
  }

  window.DASH_TERM_PULSE = Object.freeze({
    PULSE_STORE_KEY,
    THEME_STORE_KEY,
    PULSE_DEFAULT_WIDTH,
    PULSE_MIN_WIDTH,
    PULSE_MAX_WIDTH,
    parsePulseParam,
    maxPulseWidth,
    clampPulseWidth,
    pulseUrlForScope,
    pulseLayoutMode,
    signinHrefForLocation,
    collectPulseEls,
    applyTheme,
    createTermPulse,
  });
})();
