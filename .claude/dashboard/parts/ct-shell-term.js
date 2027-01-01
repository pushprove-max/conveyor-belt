// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Terminal tab lifecycle (loaded before parts/ct-shell.js): /api/terms capability polling,
// lazy #term-frame creation with allowlisted query forwarding (open, repo, session, card), postMessage forwarding when
// #term-frame is already mounted, delegated in-Board deep-link routing for Open Foreman / Open in Terminal,
// Menu badge sync, alerts for the Terminal page's status line, and redrawing Lanes and Projects & Foremen when terminal
// capability flips.
(() => {
  'use strict';

  const ACTIVE_MS = 5000;

  const DEEP_LINK_SEL = 'a[data-act="open-foreman"], a[data-act="open-fast-lane"], a[data-act="open-research-lane"]';

  function menuTerminal(ctx) {
    const t = ctx.byId('menu-pop')?.querySelector('[data-act="menu-terminal"]');
    if (!t) return;
    ctx.app().setHidden(t, !ctx.state.on);
    const { count, waitingCount } = ctx.state;
    const label = waitingCount ? `${waitingCount} waiting` : count;
    ctx.app().setText(t, label ? `Terminal (${label})` : 'Terminal');
  }

  function clearTopTermParams() {
    try {
      const u = new URL(window.location.href);
      let changed = false;
      for (const k of ['session', 'open', 'card']) {
        if (u.searchParams.has(k)) { u.searchParams.delete(k); changed = true; }
      }
      if (changed && window.history && typeof window.history.replaceState === 'function') {
        window.history.replaceState(window.history.state, '', u.toString());
      }
    } catch { /* location or history may be unavailable */ }
  }

  function ensureTermFrame(ctx, openParams) {
    const host = ctx.byId('term-view');
    if (!host) return;
    const existing = ctx.byId('term-frame');
    if (existing) {
      const msg = openParams ? ctx.CT.termOpenMessage(openParams) : null;
      if (msg) {
        if (!ctx.frameLoaded) {
          ctx.pendingOpenParams = openParams;
        } else if (existing.contentWindow && typeof existing.contentWindow.postMessage === 'function') {
          existing.contentWindow.postMessage(msg, window.location.origin);
        }
      }
      return;
    }
    const frame = document.createElement('iframe');
    frame.id = 'term-frame';
    frame.setAttribute('allow', 'clipboard-read; clipboard-write');
    frame.className = 'term-frame';
    frame.title = 'Conveyor Terminal';
    ctx.frameLoaded = false;
    ctx.pendingOpenParams = null;
    frame.addEventListener('load', () => {
      ctx.frameLoaded = true;
      const queued = ctx.pendingOpenParams;
      ctx.pendingOpenParams = null;
      if (queued) {
        const msg = ctx.CT.termOpenMessage(queued);
        if (msg && frame.contentWindow && typeof frame.contentWindow.postMessage === 'function') {
          frame.contentWindow.postMessage(msg, window.location.origin);
        }
      }
      if (ctx.frameState) {
        ctx.frameState = null;
        drawTerminal(ctx, ctx.poll);
      }
      settleAlerts(ctx);
    });
    frame.src = ctx.CT.termFrameSrc(openParams || window.location.href);
    host.append(frame);
    if (!openParams) clearTopTermParams();
  }

  function setKeyboardOpenClass(ctx, open) {
    const next = Boolean(open);
    ctx.kbdOpen = next;
    document.documentElement.classList.toggle('term-kbd-open', next);
  }

  function postKeyboardClosed(ctx) {
    setKeyboardOpenClass(ctx, false);
    const frame = ctx.byId('term-frame');
    if (frame && frame.contentWindow && typeof frame.contentWindow.postMessage === 'function') {
      frame.contentWindow.postMessage({ type: 'conveyor-term-keyboard-closed' }, window.location.origin);
    }
  }

  function syncVvWatch(ctx, isTerm) {
    if (!isTerm) {
      if (ctx.vvWatcher) {
        ctx.vvWatcher.dispose();
        ctx.vvWatcher = null;
      }
      return;
    }
    if (ctx.vvWatcher) return;
    ctx.vvWatcher = window.DASH_TERM_VIEWPORT.watchVisualViewport({
      win: window,
      targetEl: document.documentElement,
      heightVar: '--ct-term-vvh',
      topVar: '--ct-term-vv-top',
      pinClass: 'term-vv-pin',
      isKeyboardOpen: () => true,
      canKeepOffset: (m) => ctx.kbdOpen || m.innerH - m.vvH >= window.DASH_TERM_VIEWPORT.KEYBOARD_SHRINK_MIN_PX,
      onKeyboardDismissed: () => postKeyboardClosed(ctx),
    });
  }

  function syncTermView(ctx, openParams) {
    const isTerm = ctx.getCur().dest === 'terminal' && ctx.state.on;
    const waitTerm = ctx.CT.termWaiting(ctx.known, ctx.getUserMoved(), ctx.getCur().dest, ctx.getAutoOpenTerm());
    if (isTerm) ensureTermFrame(ctx, openParams);
    else setKeyboardOpenClass(ctx, false);
    ctx.app().setHidden(ctx.byId('term-view'), !isTerm);
    const strip = ctx.byId('kpi-strip'), wasHidden = strip.hidden;
    ctx.app().setHidden(strip, isTerm || waitTerm);
    ctx.app().setHidden(ctx.byId('main-col'), isTerm || waitTerm);
    ctx.app().setHidden(ctx.byId('workspace'), !isTerm && waitTerm);
    // Once fitted, the figures can take less than the available room. Only refit here on reveal.
    if (wasHidden && !strip.hidden) ctx.app().refit(true);
    syncVvWatch(ctx, isTerm);
    settleAlerts(ctx);
  }

  function focusTermFrame(ctx) {
    const frame = ctx.byId('term-frame');
    if (frame) DASH_FOCUS.focusQuiet(frame);
  }

  // What takes an alert on the Terminal tab: 'ready', a Terminal page that shows it; 'loading', a page still on its way;
  // or null, when the tab is not in view or its frame holds another page (signed out, an error page).
  function alertPage(ctx) {
    const { dest } = ctx.getCur();
    if (dest !== 'terminal') return null;
    const frame = ctx.byId('term-frame');
    if (!frame) return ctx.CT.termWaiting(ctx.known, ctx.getUserMoved(), dest, ctx.getAutoOpenTerm()) ? 'loading' : null;
    if (ctx.byId('term-view').hidden) return null;
    // A frame on the browser's own error page has another origin, and its window refuses the read.
    try {
      if (frame.contentWindow.DASH_TERM_ALERT) return 'ready';
      return !ctx.frameLoaded || frame.contentDocument.readyState !== 'complete' ? 'loading' : null;
    } catch { return null; }
  }

  // Hands alerts to the Terminal page in view, which shows them in its status line (terminal-alert.js), or keeps them
  // while that page loads (settleAlerts). False when the tab has no such page: the caller then shows them itself.
  // showToasts does that for the kept ones, if no Terminal page comes.
  function showAlerts(ctx, alerts, showToasts) {
    const page = alertPage(ctx);
    if (!page) return false;
    if (page === 'loading') ctx.heldAlerts.push({ alerts, showToasts });
    else postAlerts(ctx, alerts);
    return true;
  }

  function postAlerts(ctx, alerts) {
    ctx.byId('term-frame').contentWindow.postMessage({ type: 'conveyor-term-alert', alerts }, window.location.origin);
  }

  // The kept alerts, once the page is loaded, or the tab is left before that.
  function settleAlerts(ctx) {
    const page = ctx.heldAlerts.length ? alertPage(ctx) : 'loading';
    if (page === 'loading') return;
    const held = ctx.heldAlerts;
    ctx.heldAlerts = [];
    if (page) postAlerts(ctx, held.flatMap((x) => x.alerts));
    else for (const x of held) x.showToasts();
  }

  function onDeepLink(ctx, e) {
    const a = e.target && e.target.closest ? e.target.closest(DEEP_LINK_SEL) : null;
    if (!a || !ctx.plain(e) || !ctx.state.on) return;
    const href = a.getAttribute('href');
    if (!href) return;
    let u;
    try { u = new URL(href, window.location.href); } catch { return; }
    if (u.origin !== window.location.origin || u.pathname !== '/terminal') return;
    const params = ctx.CT.termOpenParams(u.search);
    if (!params) return;
    e.preventDefault();
    ctx.go('terminal', null, true, false, params);
  }

  function termViewAfterCap(ctx, on, explicitOff, wasWaiting) {
    const cur = ctx.getCur();
    if (on && ctx.getAutoOpenTerm() && !ctx.getUserMoved() && cur.dest !== 'terminal') {
      ctx.setAutoOpenTerm(false);
      ctx.go('terminal', null, false, true);
    } else if (!on) {
      ctx.setAutoOpenTerm(false);
      if (explicitOff) {
        setKeyboardOpenClass(ctx, false);
        ctx.byId('term-frame')?.remove();
        ctx.frameLoaded = false;
        ctx.pendingOpenParams = null;
      }
      if (cur.dest === 'terminal') ctx.go('live', null, false, true);
      else if (wasWaiting) { syncTermView(ctx); ctx.app().arrangeSoon(); }
    } else if (wasWaiting || (cur.dest === 'terminal' && (!ctx.byId('term-frame') || ctx.byId('term-view').hidden))) {
      syncTermView(ctx);
      ctx.app().arrangeSoon();
    }
  }

  // Terminal tab capability: hidden when mode is off or /api/terms fails before Terminal is open;
  // a failed refresh after Terminal is open clears the stale badge and keeps the tab accessible.
  function drawTerminal(ctx, data) {
    const frame = ctx.frameState;
    const cap = ctx.CT.termCapability(data, frame?.attached);
    const { explicitOff, count, waitingCount = 0 } = cap;
    // The frame can unlock before the Board's next poll.
    if (explicitOff) ctx.frameState = null;
    ctx.poll = data;
    // A failed refresh clears the display, but a later host timeout still needs the last remote rows.
    if (cap.valid) ctx.lastSessions = cap.on && data.unlocked === true ? data.sessions : null;
    const wasOn = ctx.state.on;
    const wasWaiting = ctx.CT.termWaiting(ctx.known, ctx.getUserMoved(), ctx.getCur().dest, ctx.getAutoOpenTerm());
    const on = cap.on || ctx.CT.termKeepOpen(cap, wasOn, Boolean(ctx.byId('term-frame')));
    ctx.known = true;
    const changed = ctx.state.waitingCount !== waitingCount;
    ctx.state = { on, count, waitingCount, live: cap.live };
    menuTerminal(ctx);
    ctx.drawNav();
    ctx.app().setAttr(ctx.byId('nav-terminal'), 'title', data?.hostError || null);
    if (changed) ctx.app().title();
    const foreground = ctx.getCur().dest === 'terminal' && !document.hidden && document.hasFocus();
    window.CT_NOTIFY?.onTerminalSessions(cap.waitingSessions, foreground ? frame?.activeSessionId : null);
    if (wasOn !== on) {
      for (const id of ['lanes', 'machine', 'machine-all']) {
        if (ctx.app().panels?.has(id)) ctx.app().panels.get(id).ctx.redraw();
      }
    }
    termViewAfterCap(ctx, on, explicitOff, wasWaiting);
  }

  function loadTerminalCapability(ctx) {
    if (!ctx.byId('top-nav') || typeof window.fetch !== 'function' || ctx.loading) return;
    ctx.loading = true;
    ctx.lastAt = Date.now();
    window.fetch('/api/terms?state=1')
      .then((res) => (res && res.ok ? res.json() : null))
      .then((data) => {
        if (data?.hostError && data.unlocked === true && Array.isArray(data.sessions) && Array.isArray(ctx.lastSessions)) {
          const rows = new Map(data.sessions.map(s => [s?.id, s]));
          window.CT_NOTIFY_RULES.keepRemoteSessions(rows, ctx.lastSessions);
          data.sessions = [...rows.values()];
        }
        drawTerminal(ctx, data);
      }, () => drawTerminal(ctx, null))
      .finally(() => { ctx.loading = false; });
  }

  function refreshIfDue(ctx) {
    if (ctx.CT.termRefreshDue(Date.now(), ctx.lastAt, ctx.state.live ? ACTIVE_MS : undefined)) loadTerminalCapability(ctx);
  }

  function watchTerminal(ctx) {
    window.addEventListener('message', ev => {
      const frame = ctx.byId('term-frame');
      const data = ev.data;
      if (!frame || ev.origin !== window.location.origin || ev.source !== frame.contentWindow || !data || typeof data !== 'object') return;
      if (data.type === 'conveyor-term-keyboard-state' && typeof data.open === 'boolean') {
        setKeyboardOpenClass(ctx, data.open && ctx.getCur().dest === 'terminal');
        return;
      }
      if (data.type === 'conveyor-term-alert-open' && Array.isArray(data.alerts) && data.alerts.length) {
        window.CT_NOTIFY.openAlerts(data.alerts);
        return;
      }
      if (data.type !== 'conveyor-term-agent-state' || !Array.isArray(data.attached) ||
          !data.attached.every(s => typeof s?.id === 'string' && s.id)) return;
      ctx.frameState = { attached: new Map(data.attached.map(s => [s.id, s])), activeSessionId: data.activeSessionId };
      drawTerminal(ctx, ctx.poll);
    });
    window.addEventListener('focus', () => loadTerminalCapability(ctx));
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible') loadTerminalCapability(ctx);
    });
  }

  function create(deps) {
    const ctx = { ...deps, state: { on: false, count: 0, waitingCount: 0 }, loading: false, known: false, lastAt: null, vvWatcher: null, kbdOpen: false, frameLoaded: false, pendingOpenParams: null, heldAlerts: [] };
    return {
      isOn: () => ctx.state.on === true,
      isKnown: () => ctx.known,
      count: () => ctx.state.count,
      waitingCount: () => ctx.state.waitingCount,
      menuTerminal: () => menuTerminal(ctx),
      syncTermView: (openParams) => syncTermView(ctx, openParams),
      focusTermFrame: () => focusTermFrame(ctx),
      showAlerts: (alerts, showToasts) => showAlerts(ctx, alerts, showToasts),
      onDeepLink: (e) => onDeepLink(ctx, e),
      loadTerminalCapability: () => loadTerminalCapability(ctx),
      refreshIfDue: () => refreshIfDue(ctx),
      watchTerminal: () => watchTerminal(ctx),
    };
  }

  window.CT_SHELL_TERM = Object.freeze({ create });
})();
