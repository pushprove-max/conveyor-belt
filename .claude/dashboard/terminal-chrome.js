// SPDX-License-Identifier: Apache-2.0
// Chrome rendering for /terminal: status dots and labels, tab strip, session rail
// (including external Foremen), empty state, and status bar.
(() => {
  'use strict';

  function dotClassForStatus(status) {
    if (status === 'connected') return 'dot dot-ok';
    if (status === 'connecting') return 'dot dot-warn';
    if (status === 'error') return 'dot dot-bad';
    return 'dot dot-muted';
  }

  function statusLabel(status, session) {
    if (status === 'connected') return 'Connected';
    if (status === 'connecting') return 'Connecting…';
    if (status === 'disconnected') return 'Disconnected';
    if (status === 'exited') {
      return session && Number.isInteger(session.exitStatus) ? `Exited (${session.exitStatus})` : 'Exited';
    }
    if (status === 'ended') return 'Ended';
    if (status === 'error') return 'Error';
    return 'Ready';
  }

  function effectiveStatus(session, entry) {
    if (entry && entry.status === 'ended') return 'ended';
    if (session && session.dead) return 'exited';
    return entry ? entry.status : 'idle';
  }

  function exitedChipClass(session) {
    return session && Number.isInteger(session.exitStatus) && session.exitStatus !== 0 ? 'chip-bad' : 'chip-muted';
  }

  function statusChipClass(effStatus, session) {
    if (effStatus === 'connected') return 'chip-ok';
    if (effStatus === 'error') return 'chip-bad';
    if (effStatus === 'exited') return exitedChipClass(session);
    if (effStatus === 'ended') return 'chip-muted';
    return 'chip-warn';
  }

  function statusBarSessionLabel(session, entry) {
    if (!session) return entry.id;
    return session.repo ? `LOCAL · ${session.repo}` : (session.label || session.id);
  }

  function renderTabs(ctx) {
    const { els, state, actions } = ctx;
    els.tabList.textContent = '';
    for (const session of state.sessions) {
      const entry = state.tabs.get(session.id);
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'gtab' + (session.id === state.activeId ? ' active' : '');
      btn.dataset.sessionId = session.id;
      const dot = document.createElement('span');
      dot.className = dotClassForStatus(effectiveStatus(session, entry));
      const label = document.createElement('span');
      label.textContent = session.label || session.id;
      btn.append(dot, label);
      btn.addEventListener('click', () => { actions.activateSession(session.id); });
      els.tabList.appendChild(btn);
    }
  }

  function groupSessionsByRepo(state) {
    const groups = new Map();
    for (const session of state.sessions) {
      const key = session.repo || 'other';
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(session);
    }
    return groups;
  }

  function renderRail(ctx) {
    const { els, state } = ctx;
    els.srailList.textContent = '';
    const groups = groupSessionsByRepo(state);
    const externalForemen = state.unlocked ? state.foremen.filter((f) => f && f.external && !f.managed) : [];
    if (groups.size === 0 && externalForemen.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'srail-empty';
      empty.textContent = state.unlocked ? 'No open sessions.' : 'Unlock to view sessions.';
      els.srailList.appendChild(empty);
      return;
    }
    for (const [repo, list] of groups.entries()) {
      els.srailList.appendChild(buildRailSection(ctx, repo, list));
    }
    for (const fm of externalForemen) {
      const box = document.createElement('div');
      box.className = 'srail-ext';
      box.dataset.repo = fm.repo || '';
      const name = document.createElement('span');
      name.className = 'srail-ext-name';
      name.textContent = fm.group && Array.isArray(fm.projects) ? fm.projects.join(', ') : (fm.repo || 'Foreman');
      const note = document.createElement('span');
      note.className = 'srail-ext-note';
      note.textContent = 'Running in another terminal';
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'btn srail-ext-btn';
      btn.dataset.repo = fm.repo || '';
      btn.textContent = 'Take over';
      btn.addEventListener('click', () => { ctx.actions.openTakeoverModal(fm); });
      box.append(name, note, btn);
      els.srailList.appendChild(box);
    }
  }

  function buildRailSection(ctx, repo, list) {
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
    for (const session of list) sec.appendChild(buildRailItem(ctx, session));
    return sec;
  }

  function buildRailItem(ctx, session) {
    const { state, actions } = ctx;
    const entry = state.tabs.get(session.id);
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'sitem' + (session.id === state.activeId ? ' active' : '') + (session.dead ? ' sitem-dead' : '');
    btn.dataset.sessionId = session.id;
    const top = document.createElement('span');
    top.className = 'sitem-top';
    const dot = document.createElement('span');
    dot.className = dotClassForStatus(effectiveStatus(session, entry));
    const lbl = document.createElement('span');
    lbl.textContent = session.label || session.id;
    top.append(dot, lbl);
    if (session.dead) {
      const badge = document.createElement('span');
      badge.className = 'chip ' + exitedChipClass(session);
      badge.textContent = 'exited';
      top.appendChild(badge);
    }
    const sub = document.createElement('span');
    sub.className = 'sitem-sub';
    sub.textContent = window.DASH_TERM_UI.sessionCliLabel(session);
    btn.append(top, sub);
    btn.addEventListener('click', () => { actions.activateSession(session.id); });
    return btn;
  }

  function renderEmptyState(ctx) {
    const { els, state, actions } = ctx;
    const hasActive = Boolean(state.activeId && state.tabs.has(state.activeId));
    els.paneHost.hidden = !hasActive;
    els.empty.hidden = hasActive;
    if (hasActive) return;
    els.emptyUnlock.hidden = true;
    els.emptyNew.hidden = true;
    els.emptyLogin.hidden = true;
    els.emptyPolicy.hidden = true;
    if (state.unauth) {
      actions.setText(els.emptyTitle, 'Log in required');
      actions.setText(els.emptyText, 'Log in to the Board to open terminals.');
      els.emptyLogin.hidden = false;
    } else if (!state.enrolled || state.mode === 'off') {
      actions.setText(els.emptyTitle, 'Terminals disabled');
      if (state.meLoading) {
        actions.setText(els.emptyText, 'Checking account permissions…');
      } else if (state.me && state.me.role === 'admin') {
        actions.setText(els.emptyText, 'Turn terminals on here, or from the CLI with dashboard_server.py terminals local --owner <admin>.');
        els.emptyPolicy.hidden = false;
      } else if (state.meError) {
        actions.setText(els.emptyText, 'Could not check account permissions. Reload or use dashboard_server.py terminals local --owner <admin>.');
      } else {
        actions.setText(els.emptyText, 'Only an admin can change terminal mode.');
      }
    } else if (!state.unlocked) {
      actions.setText(els.emptyTitle, 'Terminals locked');
      actions.setText(els.emptyText, 'Unlock this browser to view and open terminal sessions.');
      els.emptyUnlock.hidden = false;
    } else {
      actions.setText(els.emptyTitle, 'No terminal open');
      actions.setText(els.emptyText, 'Start a local shell or pick an existing session from the rail.');
      els.emptyNew.hidden = false;
    }
  }

  function renderStatusBar(ctx) {
    const { els, state, actions } = ctx;
    const isMfa = state.mode === 'admin-mfa';
    const lockText = !state.enrolled || state.mode === 'off'
      ? 'Disabled'
      : (isMfa ? (state.unlocked ? 'Unlocked' : 'Locked') : (state.unlocked ? 'Board session' : 'Locked'));
    actions.setText(els.sbarLock, lockText);
    els.btnLock.hidden = !isMfa;
    actions.setText(els.btnLock, state.unlocked ? 'Lock' : 'Unlock');
    els.btnLock.disabled = state.unauth || !isMfa;
    els.btnPolicy.disabled = state.unauth;
    const session = state.sessions.find((s) => s.id === state.activeId);
    const entry = state.activeId ? state.tabs.get(state.activeId) : null;
    if ((!session && !(entry && entry.status === 'ended')) || !entry) {
      els.sbarDot.className = 'dot dot-muted';
      actions.setText(els.sbarSession, 'No active session');
      els.sbarState.hidden = true;
      actions.setText(els.sbarDims, '—');
      return;
    }
    const effStatus = effectiveStatus(session, entry);
    els.sbarDot.className = dotClassForStatus(effStatus);
    actions.setText(els.sbarSession, statusBarSessionLabel(session, entry));
    els.sbarState.hidden = false;
    els.sbarState.className = 'chip ' + statusChipClass(effStatus, session);
    actions.setText(els.sbarState, statusLabel(effStatus, session));
    actions.setText(els.sbarDims, entry.cols && entry.rows ? `${entry.cols}×${entry.rows}` : '—');
  }

  function isEmbedded() {
    try { return window.self !== window.top; } catch { return true; }
  }

  function applyEmbeddedChrome() {
    const embedded = isEmbedded();
    document.getElementById('term-shell').classList.toggle('embedded', embedded);
    document.getElementById('btn-popout').hidden = !embedded;
    if (!embedded) return;
    document.getElementById('btn-popout').href = `${window.location.pathname}${window.location.search}`;
    for (const el of document.querySelectorAll('.tbar .brand-mini, .tbar .nav-link, #btn-pulse')) {
      el.hidden = true;
    }
  }

  function themeKeyOf(theme) {
    return theme ? `${theme.background}|${theme.foreground}` : '';
  }

  function mountOptions(entry) {
    const opts = { fontSize: window.DASH_TERM_UI.termFontSizeForWidth(window.innerWidth) };
    const fontFamily = window.DASH_TERM_UI.readTermFontFamily(document, window, entry && entry.canvas);
    if (fontFamily) opts.fontFamily = fontFamily;
    const theme = window.DASH_TERM_UI.readTermTheme(document, window);
    if (theme) opts.theme = theme;
    if (entry) entry.themeKey = themeKeyOf(theme);
    return opts;
  }

  function syncAdapterTheme(entry, theme) {
    if (!entry || !entry.adapter || typeof entry.adapter.setTheme !== 'function') return;
    const next = theme !== undefined ? theme : window.DASH_TERM_UI.readTermTheme(document, window);
    if (!next) return;
    const key = themeKeyOf(next);
    if (entry.themeKey === key) return;
    entry.themeKey = key;
    entry.adapter.setTheme(next);
  }

  function syncAdaptersTheme(ctx) {
    const theme = window.DASH_TERM_UI.readTermTheme(document, window);
    if (!theme) return;
    for (const entry of ctx.state.tabs.values()) syncAdapterTheme(entry, theme);
  }

  function syncAdaptersFontSize(ctx) {
    const size = window.DASH_TERM_UI.termFontSizeForWidth(window.innerWidth);
    for (const entry of ctx.state.tabs.values()) {
      if (entry.adapter && typeof entry.adapter.setFontSize === 'function') entry.adapter.setFontSize(size);
    }
  }

  function watchTheme(ctx) {
    const onTheme = () => syncAdaptersTheme(ctx);
    let obs = null;
    if (typeof window.MutationObserver === 'function' && document.documentElement) {
      obs = new window.MutationObserver(onTheme);
      obs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    }
    let mq = null;
    if (typeof window.matchMedia === 'function') {
      mq = window.matchMedia('(prefers-color-scheme: light)');
      if (mq && typeof mq.addEventListener === 'function') mq.addEventListener('change', onTheme);
    }
    const cleanup = () => {
      if (obs) obs.disconnect();
      if (mq && typeof mq.removeEventListener === 'function') mq.removeEventListener('change', onTheme);
    };
    window.addEventListener('pagehide', cleanup, { once: true });
    return cleanup;
  }

  function remeasureAdaptersFont(ctx) {
    for (const entry of ctx.state.tabs.values()) {
      if (entry.adapter && typeof entry.adapter.remeasureFont === 'function') entry.adapter.remeasureFont();
    }
  }

  function watchFonts(ctx, onRefit) {
    if (!document.fonts || !document.fonts.ready || typeof document.fonts.ready.then !== 'function') return;
    document.fonts.ready.then(() => {
      if (ctx.state.unloading) return;
      remeasureAdaptersFont(ctx);
      onRefit();
    });
  }

  function createTermChrome(deps) {
    applyEmbeddedChrome();
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
    };
    return {
      renderTabs: () => renderTabs(ctx),
      renderRail: () => renderRail(ctx),
      renderEmptyState: () => renderEmptyState(ctx),
      renderStatusBar: () => renderStatusBar(ctx),
      mountOptions,
      syncAdapterTheme,
      syncAdaptersFontSize: () => syncAdaptersFontSize(ctx),
      watchTheme: () => watchTheme(ctx),
      watchFonts: (onRefit) => watchFonts(ctx, onRefit),
    };
  }

  window.DASH_TERM_CHROME = Object.freeze({ isEmbedded, createTermChrome });
})();
