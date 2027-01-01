// SPDX-License-Identifier: Apache-2.0
// Split workspace controller for /terminal (#4504): rAF-coalesced pointer and keyboard divider
// resizing with a single WebSocket resize on release, horizontal/vertical orientation toggle,
// pane Zoom/Restore, and non-destructive pane menu (Replace session… / Remove from split).
(() => {
  'use strict';

  const PREFS = window.CT_TERM_PREFS;
  const SPLIT_STEP = 5;
  const SPLIT_PANE_MIN_WIDTH = 360;
  const RAIL_WIDTH = 254;
  const PULSE_RESIZER_WIDTH = 6;
  const SPLIT_DIVIDER_WIDTH = 7;

  function availableSplitWidth({ viewportWidth, railOpen, pulseOpen, pulseWidth }) {
    const vw = Number(viewportWidth);
    if (!Number.isFinite(vw) || vw <= 0) return 0;
    const rail = railOpen ? RAIL_WIDTH : 0;
    const pulse = pulseOpen ? Math.max(0, Number(pulseWidth) || 0) + PULSE_RESIZER_WIDTH : 0;
    return Math.max(0, vw - rail - pulse);
  }

  function shouldAutoStackSplit({ pulseOpen, orientation, ratio, availableWidth }) {
    if (!pulseOpen || orientation === 'vertical') return false;
    const total = Number(availableWidth);
    if (!Number.isFinite(total) || total <= 0) return false;
    const panesWidth = Math.max(0, total - SPLIT_DIVIDER_WIDTH);
    const r = PREFS.clampSplitRatio(ratio);
    const minPane = panesWidth * (Math.min(r, 100 - r) / 100);
    return minPane < SPLIT_PANE_MIN_WIDTH;
  }

  function isAutoStacked(ctx) {
    const { els, state, split, actions } = ctx;
    if (!state.splitIds || state.splitZoomId) return false;
    if (split.drag) return Boolean(split.drag.autoStacked);
    const pulseOpen = typeof actions.isPulseDocked === 'function' ? Boolean(actions.isPulseDocked()) : false;
    if (!pulseOpen || split.orientation === 'vertical') return false;
    const vw = window.innerWidth;
    const rectWidth = els.paneHost && typeof els.paneHost.getBoundingClientRect === 'function'
      ? els.paneHost.getBoundingClientRect().width
      : 0;
    const railOpen = !state.railCollapsed && !window.DASH_TERM_UI.isRailSheetViewport(vw);
    const pulseWidth = typeof actions.getPulseWidth === 'function' ? actions.getPulseWidth() : 0;
    const availableWidth = rectWidth > 0
      ? rectWidth
      : availableSplitWidth({ viewportWidth: vw, railOpen, pulseOpen, pulseWidth });
    return shouldAutoStackSplit({
      pulseOpen,
      orientation: split.orientation,
      ratio: split.ratio,
      availableWidth,
    });
  }

  function effectiveOrientation(ctx) {
    return isAutoStacked(ctx) ? 'vertical' : ctx.split.orientation;
  }

  function orientationLabel(orientation) {
    return orientation === 'vertical' ? 'Cols ⇄' : 'Rows ⇅';
  }

  function orientationTitle(orientation) {
    return orientation === 'vertical'
      ? 'Switch to side-by-side columns'
      : 'Switch to stacked rows';
  }

  function splitDividerKeyRatio(key, ratio, orientation) {
    if (key === 'Home') return PREFS.SPLIT_RATIO_DEFAULT;
    const cur = PREFS.clampSplitRatio(ratio);
    if (orientation === 'vertical') {
      if (key === 'ArrowUp') return PREFS.clampSplitRatio(cur - SPLIT_STEP);
      if (key === 'ArrowDown') return PREFS.clampSplitRatio(cur + SPLIT_STEP);
      return null;
    }
    if (key === 'ArrowLeft') return PREFS.clampSplitRatio(cur - SPLIT_STEP);
    if (key === 'ArrowRight') return PREFS.clampSplitRatio(cur + SPLIT_STEP);
    return null;
  }

  function computeDragRatio({ startRatio, startX, startY, clientX, clientY, width, height, orientation }) {
    const isVert = orientation === 'vertical';
    const span = Number(isVert ? height : width);
    if (!Number.isFinite(span) || span <= 0) return null;
    const delta = Number(isVert ? clientY : clientX) - Number(isVert ? startY : startX);
    if (!Number.isFinite(delta)) return null;
    return PREFS.clampSplitRatio(Number(startRatio) + (delta / span) * 100);
  }

  function splitStatusHint(ratio, zoomed) {
    if (zoomed) return '';
    const r = PREFS.clampSplitRatio(ratio);
    return `${r}% / ${100 - r}% · Double-click divider to equalize`;
  }

  function replaceCandidates(sessions, splitIds) {
    const taken = new Set(Array.isArray(splitIds) ? splitIds : []);
    return (Array.isArray(sessions) ? sessions : []).filter((s) => s && s.id && !taken.has(s.id));
  }

  function collectSplitEls(byId) {
    return {
      splitDivider: byId('split-divider'),
      paneMenu: byId('pane-menu'),
      sbarSplitHint: byId('sbar-split-hint'),
    };
  }

  function makeBtn(cls, text, title) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tbtn pane-act ' + cls;
    btn.textContent = text;
    if (title) btn.title = title;
    return btn;
  }

  function cancelDragRaf(drag) {
    if (!drag || drag.rafId === null) return;
    window.cancelAnimationFrame(drag.rafId);
    drag.rafId = null;
  }

  function persistPrefs(split) {
    PREFS.writePrefs(window, {
      splitRatio: split.ratio,
      splitOrientation: split.orientation,
    });
  }

  function applyRatioDom(ctx) {
    const { els, state, split } = ctx;
    const active = Boolean(state.splitIds);
    const zoomed = Boolean(active && state.splitZoomId);
    const autoStacked = active && !zoomed && isAutoStacked(ctx);
    const isVert = autoStacked || split.orientation === 'vertical';
    els.shell.classList.toggle('split-vertical', active && isVert);
    els.shell.classList.toggle('split-auto-stacked', autoStacked);
    els.shell.classList.toggle('split-zoomed', zoomed);
    if (els.paneHost) {
      if (active) {
        els.paneHost.style.setProperty('--split-ratio', String(split.ratio));
        els.paneHost.style.setProperty('--split-rest', String(100 - split.ratio));
      } else {
        els.paneHost.style.removeProperty('--split-ratio');
        els.paneHost.style.removeProperty('--split-rest');
      }
    }
    if (els.splitDivider) {
      els.splitDivider.hidden = !active || zoomed;
      els.splitDivider.setAttribute('aria-orientation', isVert ? 'horizontal' : 'vertical');
      els.splitDivider.setAttribute('aria-valuemin', String(PREFS.SPLIT_RATIO_MIN));
      els.splitDivider.setAttribute('aria-valuemax', String(PREFS.SPLIT_RATIO_MAX));
      els.splitDivider.setAttribute('aria-valuenow', String(split.ratio));
    }
    if (els.sbarSplitHint) {
      const hint = active ? splitStatusHint(split.ratio, zoomed) : '';
      els.sbarSplitHint.textContent = hint;
      els.sbarSplitHint.hidden = !hint;
    }
  }

  function syncPaneControls(ctx) {
    const { state, split } = ctx;
    const pair = state.splitIds;
    const zoomedId = pair ? state.splitZoomId : null;
    const autoStacked = Boolean(pair && !zoomedId && isAutoStacked(ctx));
    const orient = autoStacked ? 'vertical' : split.orientation;
    for (const [sid, entry] of state.tabs.entries()) {
      const c = entry.splitControls;
      if (!c) continue;
      const isFirst = Boolean(pair && pair[0] === sid);
      const isZoomed = Boolean(zoomedId && zoomedId === sid);
      c.btnOrient.hidden = !isFirst || Boolean(zoomedId);
      c.btnOrient.disabled = autoStacked;
      c.btnOrient.textContent = orientationLabel(orient);
      c.btnOrient.title = autoStacked
        ? 'Too narrow for side-by-side panes while Pulse is open'
        : orientationTitle(orient);
      c.btnZoom.textContent = isZoomed ? 'Restore' : 'Zoom';
      c.btnZoom.title = isZoomed ? 'Restore split panes' : 'Zoom this pane';
      c.btnZoom.setAttribute('aria-pressed', String(isZoomed));
      c.btnMenu.setAttribute('aria-expanded', String(Boolean(split.menuTargetId === sid && !ctx.els.paneMenu.hidden)));
    }
  }

  function syncLayout(ctx) {
    applyRatioDom(ctx);
    syncPaneControls(ctx);
  }

  function applyRatio(ctx, rawRatio, opts) {
    const next = PREFS.clampSplitRatio(rawRatio);
    ctx.split.ratio = next;
    if (opts && opts.fit) syncLayout(ctx);
    else applyRatioDom(ctx);
    if (opts && opts.persist) persistPrefs(ctx.split);
    if (opts && opts.fit) ctx.actions.fitVisibleEntries();
  }

  function toggleOrientation(ctx) {
    if (!ctx.state.splitIds || isAutoStacked(ctx)) return;
    ctx.split.orientation = ctx.split.orientation === 'vertical' ? 'horizontal' : 'vertical';
    persistPrefs(ctx.split);
    syncLayout(ctx);
    ctx.actions.fitVisibleEntries();
  }

  function toggleZoom(ctx, sid) {
    if (!ctx.state.splitIds || !ctx.state.splitIds.includes(sid)) return;
    closeMenu(ctx, false);
    if (ctx.state.splitZoomId === sid) {
      ctx.state.splitZoomId = null;
    } else {
      ctx.state.splitZoomId = sid;
      ctx.actions.focusSplitPane(sid);
    }
    ctx.actions.syncPaneVisibility();
    ctx.actions.renderChrome();
    ctx.actions.fitVisibleEntries();
  }

  function positionMenu(ctx, anchor) {
    const { paneMenu, panes } = ctx.els;
    if (!paneMenu || !panes || !anchor) return;
    const hostRect = panes.getBoundingClientRect();
    const btnRect = anchor.getBoundingClientRect();
    if (hostRect.width <= 0 && btnRect.width <= 0) {
      paneMenu.style.top = '34px';
      paneMenu.style.right = '8px';
      paneMenu.style.left = 'auto';
      return;
    }
    const top = Math.max(4, Math.round(btnRect.bottom - hostRect.top + 4));
    const right = Math.max(4, Math.round(hostRect.right - btnRect.right));
    paneMenu.style.top = `${top}px`;
    paneMenu.style.right = `${right}px`;
    paneMenu.style.left = 'auto';
  }

  function buildMenuItem(text, opts) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = opts && opts.cls ? `mitem ${opts.cls}` : 'mitem';
    btn.setAttribute('role', 'menuitem');
    const label = document.createElement('span');
    label.textContent = text;
    btn.appendChild(label);
    if (opts && opts.hint) {
      const hint = document.createElement('span');
      hint.className = 'mhint';
      hint.textContent = opts.hint;
      btn.appendChild(hint);
    }
    return btn;
  }

  function renderMenuContent(ctx) {
    const { els, state, split, actions } = ctx;
    const menu = els.paneMenu;
    const targetId = split.menuTargetId;
    menu.textContent = '';
    if (split.menuView === 'replace') {
      const backBtn = buildMenuItem('← Back', { cls: 'pane-menu-back' });
      backBtn.addEventListener('click', (ev) => {
        ev.stopPropagation();
        split.menuView = 'main';
        renderMenuContent(ctx);
        const first = menu.querySelector('button[role="menuitem"]');
        if (first) actions.focusQuiet(first);
      });
      menu.appendChild(backBtn);
      const sep = document.createElement('div');
      sep.className = 'msep';
      menu.appendChild(sep);
      const list = replaceCandidates(state.sessions, state.splitIds);
      if (list.length === 0) {
        const empty = document.createElement('div');
        empty.className = 'pane-menu-empty';
        empty.textContent = 'No other sessions available';
        menu.appendChild(empty);
        return;
      }
      for (const s of list) {
        const name = window.DASH_TERM_UI.sessionNameWithSubtitle(s);
        const item = buildMenuItem(name, { hint: s.repo || undefined });
        item.dataset.replaceSessionId = s.id;
        item.addEventListener('click', (ev) => {
          ev.stopPropagation();
          closeMenu(ctx, false);
          replaceSplitPane(ctx, targetId, s.id);
        });
        menu.appendChild(item);
      }
      return;
    }
    const renameBtn = buildMenuItem('Rename session…');
    renameBtn.id = 'pane-menu-rename';
    renameBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      const opener = split.menuOpener;
      closeMenu(ctx, false);
      if (typeof actions.openRename === 'function') actions.openRename(targetId, opener);
    });
    const handoffBtn = buildMenuItem('Continue in…');
    handoffBtn.id = 'pane-menu-handoff';
    const targetSession = state.sessions.find((s) => s.id === targetId);
    handoffBtn.disabled = !targetSession || Boolean(targetSession.dead);
    handoffBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      const opener = split.menuOpener;
      closeMenu(ctx, false);
      if (typeof actions.openHandoff === 'function') actions.openHandoff(targetId, opener);
    });
    const clearBtn = buildMenuItem('Clear context…');
    clearBtn.id = 'pane-menu-clear';
    clearBtn.dataset.sessionId = targetId;
    clearBtn.disabled = !window.DASH_TERM_UI.canClearSession(state, targetSession, state.tabs.get(targetId));
    clearBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      closeMenu(ctx, true);
      actions.openClearModal(targetId);
    });
    const replaceBtn = buildMenuItem('Replace session…');
    replaceBtn.id = 'pane-menu-replace';
    replaceBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      split.menuView = 'replace';
      renderMenuContent(ctx);
      const first = menu.querySelector('button[data-replace-session-id], button[role="menuitem"]');
      if (first) actions.focusQuiet(first);
    });
    const removeBtn = buildMenuItem('Remove from split');
    removeBtn.id = 'pane-menu-remove';
    removeBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      closeMenu(ctx, false);
      removeFromSplit(ctx, targetId);
    });
    menu.append(renameBtn, handoffBtn, clearBtn, replaceBtn, removeBtn);
  }

  function closeMenu(ctx, restoreFocus) {
    const { els, split, actions } = ctx;
    if (!els.paneMenu || els.paneMenu.hidden) return false;
    const opener = split.menuOpener;
    els.paneMenu.hidden = true;
    els.paneMenu.textContent = '';
    split.menuTargetId = null;
    split.menuOpener = null;
    split.menuView = 'main';
    syncPaneControls(ctx);
    if (restoreFocus && opener && opener.isConnected) actions.focusQuiet(opener);
    return true;
  }

  function openMenu(ctx, sid, anchor) {
    const { els, state, split, actions } = ctx;
    if (!state.splitIds || !state.splitIds.includes(sid) || !els.paneMenu) return;
    if (!els.paneMenu.hidden && split.menuTargetId === sid) {
      closeMenu(ctx, true);
      return;
    }
    if (typeof actions.closeOtherMenus === 'function') actions.closeOtherMenus();
    split.menuTargetId = sid;
    split.menuOpener = anchor;
    split.menuView = 'main';
    renderMenuContent(ctx);
    positionMenu(ctx, anchor);
    els.paneMenu.hidden = false;
    syncPaneControls(ctx);
    const first = els.paneMenu.querySelector('button[role="menuitem"]');
    if (first) actions.focusQuiet(first);
  }

  function ensurePaneControls(ctx, entry) {
    if (!entry || entry.splitControls) return;
    const head = entry.pane.querySelector('.pane-head');
    if (!head) return;
    const acts = document.createElement('div');
    acts.className = 'pane-acts';
    const btnOrient = makeBtn('pane-act-orient', orientationLabel(ctx.split.orientation), orientationTitle(ctx.split.orientation));
    const btnZoom = makeBtn('pane-act-zoom', 'Zoom', 'Zoom this pane');
    btnZoom.setAttribute('aria-pressed', 'false');
    const btnMenu = makeBtn('pane-act-menu', '⋯', 'Pane options');
    btnMenu.setAttribute('aria-haspopup', 'menu');
    btnMenu.setAttribute('aria-expanded', 'false');
    btnMenu.setAttribute('aria-label', 'Pane options');
    for (const btn of [btnOrient, btnZoom, btnMenu]) {
      btn.addEventListener('pointerdown', (ev) => ev.stopPropagation());
    }
    btnOrient.addEventListener('click', (ev) => {
      ev.stopPropagation();
      toggleOrientation(ctx);
    });
    btnZoom.addEventListener('click', (ev) => {
      ev.stopPropagation();
      toggleZoom(ctx, entry.id);
    });
    btnMenu.addEventListener('click', (ev) => {
      ev.stopPropagation();
      openMenu(ctx, entry.id, btnMenu);
    });
    acts.append(btnOrient, btnZoom, btnMenu);
    head.appendChild(acts);
    entry.splitControls = { acts, btnOrient, btnZoom, btnMenu };
  }

  function wireDividerEvents(ctx) {
    const { els, state, split } = ctx;
    const div = els.splitDivider;
    if (!div) return;
    div.addEventListener('pointerdown', (ev) => {
      if (ev.button !== undefined && ev.button !== 0) return;
      if (!state.splitIds || state.splitZoomId) return;
      ev.preventDefault();
      const rect = els.paneHost.getBoundingClientRect();
      const autoStacked = isAutoStacked(ctx);
      split.drag = {
        pointerId: ev.pointerId,
        startX: ev.clientX,
        startY: ev.clientY,
        startRatio: split.ratio,
        lastRatio: split.ratio,
        pendingRatio: null,
        rafId: null,
        rect,
        orientation: autoStacked ? 'vertical' : split.orientation,
        autoStacked,
      };
      els.shell.classList.add('split-resizing');
      try { div.setPointerCapture?.(ev.pointerId); } catch { /* unsupported */ }
    });
    const onMove = (ev) => {
      const drag = split.drag;
      if (!drag || ev.pointerId !== drag.pointerId) return;
      const next = computeDragRatio({
        startRatio: drag.startRatio,
        startX: drag.startX,
        startY: drag.startY,
        clientX: ev.clientX,
        clientY: ev.clientY,
        width: drag.rect.width,
        height: drag.rect.height,
        orientation: drag.orientation,
      });
      if (next === null || next === drag.lastRatio) return;
      drag.lastRatio = next;
      drag.pendingRatio = next;
      if (drag.rafId === null) {
        drag.rafId = window.requestAnimationFrame(() => {
          if (split.drag !== drag) return;
          drag.rafId = null;
          if (drag.pendingRatio !== null) applyRatio(ctx, drag.pendingRatio, { fit: false, persist: false });
        });
      }
    };
    const onEnd = (ev) => {
      const drag = split.drag;
      if (!drag || ev.pointerId !== drag.pointerId) return;
      cancelDragRaf(drag);
      split.drag = null;
      els.shell.classList.remove('split-resizing');
      try { div.releasePointerCapture?.(ev.pointerId); } catch { /* unsupported */ }
      if (drag.pendingRatio !== null) {
        applyRatio(ctx, drag.pendingRatio, { fit: true, persist: true });
      }
    };
    div.addEventListener('pointermove', onMove);
    div.addEventListener('pointerup', onEnd);
    div.addEventListener('pointercancel', onEnd);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onEnd);
    window.addEventListener('pointercancel', onEnd);
    div.addEventListener('dblclick', (ev) => {
      if (!state.splitIds || state.splitZoomId) return;
      ev.preventDefault();
      applyRatio(ctx, PREFS.SPLIT_RATIO_DEFAULT, { fit: true, persist: true });
    });
    div.addEventListener('keydown', (ev) => {
      if (!state.splitIds || state.splitZoomId) return;
      const next = splitDividerKeyRatio(ev.key, split.ratio, effectiveOrientation(ctx));
      if (next === null) return;
      ev.preventDefault();
      applyRatio(ctx, next, { fit: true, persist: true });
    });
  }

  function wireMenuEvents(ctx) {
    const { els, split, actions } = ctx;
    if (!els.paneMenu) return;
    els.paneMenu.addEventListener('keydown', (ev) => {
      if (ev.key !== 'ArrowDown' && ev.key !== 'ArrowUp') return;
      const items = [...els.paneMenu.querySelectorAll('button[role="menuitem"]:not(:disabled)')];
      if (!items.length) return;
      ev.preventDefault();
      const idx = items.indexOf(document.activeElement);
      const next = ev.key === 'ArrowDown'
        ? items[(idx + 1) % items.length]
        : items[(idx - 1 + items.length) % items.length];
      actions.focusQuiet(next);
    });
    document.addEventListener('click', (ev) => {
      if (els.paneMenu.hidden) return;
      if (els.paneMenu.contains(ev.target)) return;
      if (split.menuOpener && split.menuOpener.contains(ev.target)) return;
      closeMenu(ctx, false);
    });
  }

  function syncPaneVisibility(ctx, updatePaneHead) {
    const { els, state } = ctx;
    const split = state.splitIds;
    const zoomed = split && state.splitZoomId && split.includes(state.splitZoomId) ? state.splitZoomId : null;
    if (state.splitZoomId && !zoomed) state.splitZoomId = null;
    els.shell.classList.toggle('split-mode', Boolean(split));
    for (const [sid, entry] of state.tabs.entries()) {
      const isFirst = Boolean(split && split[0] === sid);
      const isSecond = Boolean(split && split[1] === sid);
      const hidden = split ? (zoomed ? sid !== zoomed : !(isFirst || isSecond)) : sid !== state.activeId;
      entry.pane.hidden = hidden;
      entry.pane.classList.toggle('pane-first', isFirst);
      entry.pane.classList.toggle('pane-second', isSecond);
      entry.pane.classList.toggle('pane-focused', Boolean(split && sid === state.activeId));
      if (entry.adapter && typeof entry.adapter.setVisible === 'function') entry.adapter.setVisible(!hidden);
      updatePaneHead(entry);
    }
    syncLayout(ctx);
  }

  function resetForExit(ctx) {
    if (ctx.split.drag) {
      cancelDragRaf(ctx.split.drag);
      ctx.split.drag = null;
      ctx.els.shell.classList.remove('split-resizing');
    }
    closeMenu(ctx, false);
    ctx.state.splitZoomId = null;
  }

  function exitSplit(ctx) {
    const { state } = ctx;
    state.splitIds = null;
    resetForExit(ctx);
    if (typeof state.railBeforeSplit === 'boolean') {
      state.railCollapsed = state.railBeforeSplit;
      state.railBeforeSplit = null;
    }
  }

  function toggleSplit(ctx) {
    const { state, actions } = ctx;
    if (state.splitIds) {
      exitSplit(ctx);
      actions.syncPaneVisibility();
      actions.syncViewportLayout();
      actions.renderChrome();
      actions.fitVisibleEntries();
      return;
    }
    if (!state.unlocked || !window.DASH_TERM_UI.isSplitViewport(window.innerWidth)) return;
    const pair = window.DASH_TERM_UI.pickSplitPair(state.sessions, state.activeId);
    if (!pair) return;
    state.railBeforeSplit = state.railCollapsed;
    state.railCollapsed = true;
    state.splitZoomId = null;
    state.splitIds = pair;
    window.DASH_TERM_STATE.switchActive(state, pair[0], 'split', actions.activeHooks());
    const entries = pair.map((id) => actions.ensurePaneEntry(state.sessions.find((s) => s.id === id)));
    actions.syncPaneVisibility();
    actions.syncViewportLayout();
    actions.renderChrome();
    actions.fitVisibleEntries();
    for (const entry of entries) actions.mountAndConnectEntry(entry);
  }

  function idleSplitEntry(state, id) {
    const entry = state.tabs.get(id);
    if (!entry) return;
    window.DASH_TERM_WS.cancelPendingConnect(entry);
    if (window.DASH_TERM_WS.closeEntryWs(entry)) window.DASH_TERM_STATE.setEntryStatus(entry, 'idle');
  }

  async function replaceSplitPane(ctx, targetId, newId) {
    const { state, actions } = ctx;
    if (!state.splitIds || !state.splitIds.includes(targetId) || state.splitIds.includes(newId)) return;
    const session = state.sessions.find((s) => s.id === newId);
    if (!session) return;
    state.splitIds = state.splitIds.map((sid) => (sid === targetId ? newId : sid));
    if (state.splitZoomId === targetId) state.splitZoomId = newId;
    idleSplitEntry(state, targetId);
    const entry = actions.ensurePaneEntry(session);
    if (state.activeId === targetId) window.DASH_TERM_STATE.switchActive(state, newId, 'split', actions.activeHooks());
    actions.syncPaneVisibility();
    actions.renderChrome();
    actions.fitVisibleEntries();
    await actions.mountAndConnectEntry(entry);
  }

  function removeFromSplit(ctx, targetId) {
    const { state, actions } = ctx;
    if (!state.splitIds || !state.splitIds.includes(targetId)) return;
    const other = state.splitIds.find((sid) => sid !== targetId) || null;
    exitSplit(ctx);
    idleSplitEntry(state, targetId);
    const shouldReconnect = window.DASH_TERM_STATE.switchActive(state, other, 'split', actions.activeHooks());
    actions.syncPaneVisibility();
    actions.syncViewportLayout();
    actions.renderChrome();
    actions.fitVisibleEntries();
    const nextEntry = other ? state.tabs.get(other) : null;
    if (nextEntry) {
      if (shouldReconnect) actions.reconnectIfIdle(nextEntry);
      if (nextEntry.adapter && !state.openModal) actions.focusEntry(nextEntry);
    }
  }

  function createTermSplit(deps) {
    const prefs = PREFS.readPrefs(window);
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
      split: {
        ratio: prefs.splitRatio,
        orientation: prefs.splitOrientation,
        drag: null,
        menuTargetId: null,
        menuOpener: null,
        menuView: 'main',
      },
    };
    wireDividerEvents(ctx);
    wireMenuEvents(ctx);
    syncLayout(ctx);
    return {
      syncLayout: () => syncLayout(ctx),
      syncPaneVisibility: (updatePaneHead) => syncPaneVisibility(ctx, updatePaneHead),
      ensurePaneControls: (entry) => ensurePaneControls(ctx, entry),
      getRatio: () => ctx.split.ratio,
      getOrientation: () => ctx.split.orientation,
      setRatio: (ratio, opts) => applyRatio(ctx, ratio, opts),
      toggleOrientation: () => toggleOrientation(ctx),
      toggleZoom: (sid) => toggleZoom(ctx, sid),
      closeMenu: (restoreFocus) => closeMenu(ctx, Boolean(restoreFocus)),
      handleEscape: () => closeMenu(ctx, true),
      resetForExit: () => resetForExit(ctx),
      exitSplit: () => exitSplit(ctx),
      toggleSplit: () => toggleSplit(ctx),
      replaceSplitPane: (targetId, newId) => replaceSplitPane(ctx, targetId, newId),
      removeFromSplit: (targetId) => removeFromSplit(ctx, targetId),
    };
  }

  window.DASH_TERM_SPLIT = Object.freeze({
    SPLIT_STEP,
    SPLIT_PANE_MIN_WIDTH,
    availableSplitWidth,
    shouldAutoStackSplit,
    orientationLabel,
    orientationTitle,
    splitDividerKeyRatio,
    computeDragRatio,
    splitStatusHint,
    replaceCandidates,
    collectSplitEls,
    createTermSplit,
  });
})();
