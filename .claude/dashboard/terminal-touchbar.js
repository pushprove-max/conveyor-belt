// SPDX-License-Identifier: Apache-2.0
// Fixed 7x2 touch bar, 3-state sticky Ctrl/Alt modifiers, modifier badges, More sheet, and hold-to-repeat.
(() => {
  'use strict';

  const MOD_DOUBLE_TAP_MS = 400;
  const REPEAT_DELAY_MS = 400;
  const REPEAT_INTERVAL_MS = 45;
  const REPEAT_SLOP_PX = 8;
  const REPEATABLE_KEYS = Object.freeze(new Set(['Left', 'Down', 'Up', 'Right', 'Backspace']));
  const MOD_NAMES = Object.freeze(['Ctrl', 'Alt']);
  const DIRECT_SEND_KEYS = Object.freeze(new Set(['CtrlC', 'CtrlD']));
  const VALID_SIZING_MODES = Object.freeze(new Set(['auto', 'fit', 'wide']));
  const NON_UNLOCK_KEYS = Object.freeze(new Set([
    'Shift', 'Control', 'Alt', 'Meta', 'CapsLock', 'NumLock', 'ScrollLock',
    'Fn', 'FnLock', 'Dead', 'Unidentified', 'Process', 'Compose', 'OS',
    'Tab', 'Escape',
  ]));
  const HW_SPECIAL_BYTES = Object.freeze({
    Enter: '\r',
    Backspace: '\x7f',
    ArrowUp: '\x1b[A',
    ArrowDown: '\x1b[B',
    ArrowRight: '\x1b[C',
    ArrowLeft: '\x1b[D',
  });
  const INTERACTIVE_OUTSIDE_SEL = 'button, a, summary, input, textarea, select, [contenteditable]:not([contenteditable="false"]), [role="button"], [role="tab"], [role="menuitem"]';
  const repeatByCtx = new WeakMap();

  function repeatRec(ctx) {
    let rec = repeatByCtx.get(ctx);
    if (!rec) {
      rec = { active: null, suppressClickId: null };
      repeatByCtx.set(ctx, rec);
    }
    return rec;
  }

  function nextModifierState(state, lastTapAt, nowMs) {
    const now = Number.isFinite(nowMs) ? nowMs : 0;
    if (state === 'once') {
      if (lastTapAt > 0 && now - lastTapAt <= MOD_DOUBLE_TAP_MS) {
        return { state: 'locked', lastTapAt: 0 };
      }
      return { state: 'off', lastTapAt: 0 };
    }
    if (state === 'locked') {
      return { state: 'off', lastTapAt: 0 };
    }
    return { state: 'once', lastTapAt: now };
  }

  function applyModifierBytes(data, ctrlState, altState, ctrlByteForChar) {
    let nextData = data;
    let clearCtrl = false;
    let clearAlt = false;
    if (ctrlState !== 'off') {
      const mapped = ctrlByteForChar(nextData);
      if (mapped !== null) nextData = mapped;
      clearCtrl = ctrlState === 'once';
    }
    if (altState !== 'off') {
      if (typeof nextData === 'string' && (nextData.length === 1 || nextData.startsWith('\x1b['))) {
        nextData = '\x1b' + nextData;
      }
      clearAlt = altState === 'once';
    }
    return { data: nextData, clearCtrl, clearAlt };
  }

  function exceedsRepeatSlop(startX, startY, curX, curY) {
    const dx = Number(curX) - Number(startX);
    const dy = Number(curY) - Number(startY);
    if (!Number.isFinite(dx) || !Number.isFinite(dy)) return false;
    return Math.hypot(dx, dy) > REPEAT_SLOP_PX;
  }

  function modStateOf(ui, name) {
    return name === 'Alt' ? ui.altState : ui.ctrlState;
  }

  function modTapAtOf(ui, name) {
    return name === 'Alt' ? ui.altTapAt : ui.ctrlTapAt;
  }

  function writeModState(ui, name, nextState, tapAt) {
    if (name === 'Alt') {
      const changed = ui.altState !== nextState || ui.altTapAt !== tapAt;
      ui.altState = nextState;
      ui.altTapAt = tapAt;
      return changed;
    }
    const changed = ui.ctrlState !== nextState || ui.ctrlTapAt !== tapAt;
    ui.ctrlState = nextState;
    ui.ctrlTapAt = tapAt;
    return changed;
  }

  function syncModButton(btn, state, baseLabel) {
    const active = state !== 'off';
    const armed = state === 'once';
    const locked = state === 'locked';
    btn.classList.toggle('on', active);
    btn.classList.toggle('armed', armed);
    btn.classList.toggle('locked', locked);
    btn.setAttribute('aria-pressed', String(active));
    btn.setAttribute('aria-label', active ? `${baseLabel} (${armed ? 'armed' : 'locked'})` : baseLabel);
  }

  function renderModStrip(ctx) {
    const { els, ui } = ctx;
    if (!els.touchModStrip || !els.touchModBadges) return;
    const active = [];
    for (const name of MOD_NAMES) {
      const st = modStateOf(ui, name);
      if (st !== 'off') active.push({ name, st });
    }
    els.touchModStrip.hidden = active.length === 0;
    const sig = active.map((m) => `${m.name}:${m.st}`).join('|');
    if (els.touchModBadges.dataset && els.touchModBadges.dataset.sig === sig) return;
    const doc = window.document;
    if (!doc || typeof doc.createElement !== 'function') return;
    els.touchModBadges.textContent = '';
    if (els.touchModBadges.dataset) els.touchModBadges.dataset.sig = sig;
    for (const { name, st } of active) {
      const badge = doc.createElement('button');
      badge.type = 'button';
      badge.className = `mod-badge is-${st === 'locked' ? 'locked' : 'armed'}`;
      badge.dataset.modClear = name;
      badge.setAttribute('aria-label', `Clear ${name} modifier`);
      badge.textContent = `${name} · ${st === 'locked' ? 'locked' : 'armed'} ×`;
      els.touchModBadges.appendChild(badge);
    }
  }

  function renderWideStrip(ctx) {
    const { els, state } = ctx;
    for (const entry of state.tabs.values()) {
      if (entry && entry.pane && entry.pane.classList) {
        entry.pane.classList.toggle('is-wide', Boolean(entry.passive && entry.viewMode !== 'chat'));
      }
    }
    if (!els.wideStrip) return;
    const chatOpen = Boolean(ctx.actions && typeof ctx.actions.isActiveChatMode === 'function' && ctx.actions.isActiveChatMode());
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    const isWide = Boolean(entry && entry.passive && !chatOpen);
    els.wideStrip.hidden = !isWide || Boolean(ctx.ui && ctx.ui.keyboardOpen);
    if (isWide && els.wideStripCols) {
      const cols = Number.isInteger(entry.cols) && entry.cols > 0 ? entry.cols : 80;
      els.wideStripCols.textContent = `Wide · ${cols} cols`;
    }
  }

  function renderSizingControls(ctx) {
    const { els, state } = ctx;
    if (!els.touchSizingSeg) return;
    const mode = window.CT_TERM_PREFS.readPrefs(window).mobileSizing;
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    const fitCols = entry && Number.isInteger(entry.fitCols) && entry.fitCols > 0 ? entry.fitCols : null;
    for (const btn of els.touchSizingSeg.querySelectorAll('[data-sizing]')) {
      const val = btn.dataset.sizing;
      const active = val === mode;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-pressed', String(active));
      if (val === 'fit') {
        btn.textContent = fitCols !== null ? `Fit (${fitCols} cols)` : 'Fit';
      }
    }
  }

  function applyMobileSizing(ctx, nextMode) {
    if (!VALID_SIZING_MODES.has(nextMode)) return false;
    const prefs = window.CT_TERM_PREFS.writePrefs(window, { mobileSizing: nextMode });
    const termUi = window.DASH_TERM_UI;
    const termWs = window.DASH_TERM_WS;
    const touch = termUi.isTouchViewport(window);
    for (const entry of ctx.state.tabs.values()) {
      if (!entry || entry.disposed) continue;
      const session = ctx.state.sessions.find((s) => s.id === entry.id) || null;
      const nextPassive = termWs.isPassiveForSession(touch, prefs.mobileSizing, session, entry.viewMode === 'chat');
      const changed = Boolean(entry.passive) !== nextPassive;
      entry.passive = nextPassive;
      if (!changed) continue;
      entry.lastResize = null;
      if (nextPassive) termWs.applyDesktopGrid(entry, session);
      if (entry.ws || entry.status === 'connecting') {
        if (typeof ctx.actions.forceReconnectEntry === 'function') ctx.actions.forceReconnectEntry(entry);
      } else if (!nextPassive && typeof ctx.actions.fitAndResize === 'function') {
        ctx.actions.fitAndResize(entry);
      }
    }
    if (typeof ctx.actions.renderChrome === 'function') ctx.actions.renderChrome();
    else ctx.actions.syncTouchBar();
    return true;
  }

  function renderMoreSheet(ctx, enabled) {
    const { els, state, ui } = ctx;
    if (!els.touchMoreSheet) return;
    const open = Boolean(ui.moreOpen);
    els.touchMoreSheet.hidden = !open;
    if (els.touchMoreBackdrop) els.touchMoreBackdrop.hidden = !open;
    const termUi = window.DASH_TERM_UI;
    const session = termUi.activeSessionOf(state);
    const entry = termUi.activeEntryOf(state);
    const blocked = termUi.isInputBlocked(ctx);
    const hasActive = Boolean(session && entry);
    const canFind = Boolean(state.unlocked && hasActive && !ui.historyOpen && !blocked);
    const canReset = Boolean(state.unlocked && entry && entry.adapter && !blocked);
    const canAttach = Boolean(state.unlocked && session && typeof session.attachCommand === 'string' && session.attachCommand);
    for (const btn of els.touchMoreSheet.querySelectorAll('.touch-more-btn[data-touch-key]')) {
      const id = btn.dataset.touchKey;
      if (id === 'Alt') {
        btn.disabled = !enabled;
        syncModButton(btn, ui.altState, 'Alt modifier');
      } else if (id === 'ShiftTab' || id === 'CtrlD' || id === 'Copy') {
        btn.disabled = !enabled;
      } else if (id === 'Find') {
        btn.disabled = !canFind;
      } else if (id === 'History') {
        btn.disabled = !(state.unlocked && hasActive);
      } else if (id === 'Display') {
        btn.disabled = blocked;
      } else if (id === 'Clear') {
        btn.disabled = !termUi.canClearSession(state, session, entry);
      } else if (id === 'Reset') {
        btn.disabled = !canReset;
      } else if (id === 'Attach') {
        btn.disabled = !canAttach;
      }
    }
    renderSizingControls(ctx);
  }

  function renderTouchBar(ctx, enabled) {
    const { els, ui } = ctx;
    if (!enabled) {
      cancelRepeat(ctx);
      clearAllModifiersSilent(ui);
      ui.moreOpen = false;
    }
    for (const btn of els.touchBar.querySelectorAll('.touch-key')) {
      btn.disabled = !enabled;
      const id = btn.dataset.touchKey;
      if (id === 'Ctrl') {
        syncModButton(btn, ui.ctrlState, 'Control modifier');
      } else if (id === 'Keyboard') {
        btn.classList.toggle('on', ui.keyboardOpen);
        btn.setAttribute('aria-pressed', String(ui.keyboardOpen));
      } else if (id === 'More') {
        btn.classList.toggle('on', Boolean(ui.moreOpen));
        btn.setAttribute('aria-expanded', String(Boolean(ui.moreOpen)));
      }
    }
    renderWideStrip(ctx);
    renderModStrip(ctx);
    renderMoreSheet(ctx, enabled);
    window.DASH_TERM_UPLOAD.syncUpload(ctx);
  }

  function clearAllModifiersSilent(ui) {
    const c = writeModState(ui, 'Ctrl', 'off', 0);
    const a = writeModState(ui, 'Alt', 'off', 0);
    return c || a;
  }

  function clearOnceModifiersSilent(ui) {
    let changed = false;
    if (ui.ctrlState === 'once') changed = writeModState(ui, 'Ctrl', 'off', 0) || changed;
    if (ui.altState === 'once') changed = writeModState(ui, 'Alt', 'off', 0) || changed;
    return changed;
  }

  function setModState(ctx, name, nextState, tapAt = 0) {
    if (!writeModState(ctx.ui, name, nextState, tapAt)) return;
    ctx.actions.syncTouchBar();
  }

  function toggleModifier(ctx, name) {
    const cur = modStateOf(ctx.ui, name);
    const lastTap = modTapAtOf(ctx.ui, name);
    const next = nextModifierState(cur, lastTap, Date.now());
    setModState(ctx, name, next.state, next.lastTapAt);
  }

  function clearModifier(ctx, name) {
    setModState(ctx, name, 'off', 0);
  }

  function clearAllModifiers(ctx) {
    if (clearAllModifiersSilent(ctx.ui)) ctx.actions.syncTouchBar();
  }

  function clearOnceModifiers(ctx) {
    if (clearOnceModifiersSilent(ctx.ui)) ctx.actions.syncTouchBar();
  }

  function cancelRepeat(ctx) {
    const rec = repeatByCtx.get(ctx);
    if (!rec || !rec.active) return;
    const { delayTimer, intervalTimer } = rec.active;
    rec.active = null;
    if (delayTimer !== null) window.clearTimeout(delayTimer);
    if (intervalTimer !== null) window.clearInterval(intervalTimer);
  }

  function setMoreOpen(ctx, open) {
    const next = Boolean(open);
    if (next) cancelRepeat(ctx);
    if (Boolean(ctx.ui.moreOpen) === next) return;
    if (next) {
      if (ctx.els.sendkeyMenu && ctx.els.sendkeyMenu.open) {
        window.DASH_TERM_UI.setSendkeyOpen(ctx.els, false);
      }
      if (typeof ctx.actions.closeMenus === 'function') ctx.actions.closeMenus();
    }
    ctx.ui.moreOpen = next;
    ctx.actions.syncTouchBar();
  }

  function closeMoreSheet(ctx) {
    setMoreOpen(ctx, false);
  }

  function resetTouchState(ctx) {
    cancelRepeat(ctx);
    const rec = repeatByCtx.get(ctx);
    if (rec) rec.suppressClickId = null;
    const changed = clearAllModifiersSilent(ctx.ui) || Boolean(ctx.ui.moreOpen);
    ctx.ui.moreOpen = false;
    return changed;
  }

  function applyModifiers(ctx, data) {
    const res = applyModifierBytes(data, ctx.ui.ctrlState, ctx.ui.altState, window.DASH_TERM_UI.ctrlByteForChar);
    let changed = false;
    if (res.clearCtrl) changed = writeModState(ctx.ui, 'Ctrl', 'off', 0) || changed;
    if (res.clearAlt) changed = writeModState(ctx.ui, 'Alt', 'off', 0) || changed;
    if (changed) ctx.actions.syncTouchBar();
    return res.data;
  }

  function handleModifierKeydown(ctx, ev) {
    const termUi = window.DASH_TERM_UI;
    const { ctrlState, altState } = ctx.ui;
    if ((ctrlState === 'off' && altState === 'off') || termUi.isInputBlocked(ctx)) return false;
    if (ev.ctrlKey || ev.altKey || ev.metaKey) return false;
    if (termUi.isEditableOutsidePanes(ctx, ev.target)) return false;
    if (ctx.els.findBar && ctx.els.findBar.contains(ev.target)) return false;
    let data;
    if (ctrlState !== 'off') {
      const mapped = termUi.ctrlByteForChar(ev.key);
      if (mapped === null) return false;
      data = mapped;
    } else if (typeof ev.key === 'string' && ev.key.length === 1) {
      data = ev.key;
    } else {
      return false;
    }
    if (altState !== 'off') data = '\x1b' + data;
    const entry = termUi.activeEntryOf(ctx.state);
    if (!termUi.isEntryConnected(entry)) return false;
    ev.preventDefault();
    ev.stopPropagation();
    clearOnceModifiers(ctx);
    ctx.actions.sendWsJson(entry, { type: 'userInput', data });
    return true;
  }

  function sendTouchKey(ctx, id, shouldFocus) {
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(ctx.state);
    if (!termUi.isEntryConnected(entry) || termUi.isInputBlocked(ctx)) return false;
    const raw = termUi.touchBytesForKey(id);
    if (!raw) return false;
    let data = raw;
    if (DIRECT_SEND_KEYS.has(id)) {
      clearOnceModifiers(ctx);
    } else {
      if (ctx.ui.altState !== 'off') data = '\x1b' + raw;
      clearOnceModifiers(ctx);
    }
    ctx.actions.sendWsJson(entry, { type: 'userInput', data });
    if (shouldFocus) ctx.actions.focusEntry(entry);
    return true;
  }

  function handleTouchKeyClick(ctx, ev, handlers) {
    const btn = ev.target && ev.target.closest ? ev.target.closest('.touch-key') : null;
    if (!btn || btn.disabled) return;
    const id = btn.dataset.touchKey;
    const rec = repeatByCtx.get(ctx);
    if (rec && rec.suppressClickId === id) {
      rec.suppressClickId = null;
      return;
    }
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(ctx.state);
    if (!termUi.isEntryConnected(entry)) return;
    if (id === 'Keyboard') {
      handlers.toggleKeyboard(entry);
      return;
    }
    if (id === 'More') {
      setMoreOpen(ctx, !ctx.ui.moreOpen);
      return;
    }
    if (id === 'Ctrl') {
      toggleModifier(ctx, 'Ctrl');
      ctx.actions.focusEntry(entry);
      return;
    }
    if (id === 'Upload') {
      clearOnceModifiers(ctx);
      window.DASH_TERM_UPLOAD.openFilePicker(ctx);
      return;
    }
    if (id === 'Paste') {
      clearOnceModifiers(ctx);
      window.DASH_TERM_PASTE.handleTouchPaste(ctx);
      return;
    }
    sendTouchKey(ctx, id, true);
  }

  function handleMoreSheetClick(ctx, ev, handlers) {
    ev.stopPropagation();
    const btn = ev.target && ev.target.closest ? ev.target.closest('.touch-more-btn[data-touch-key]') : null;
    if (!btn || btn.disabled) return;
    const id = btn.dataset.touchKey;
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(ctx.state);
    if (id === 'Alt') {
      if (!termUi.isEntryConnected(entry)) return;
      toggleModifier(ctx, 'Alt');
      ctx.actions.focusEntry(entry);
      return;
    }
    if (id === 'Copy') {
      clearOnceModifiers(ctx);
      closeMoreSheet(ctx);
      window.DASH_TERM_PASTE.handleTouchCopy(ctx);
      return;
    }
    if (id === 'Find') {
      closeMoreSheet(ctx);
      if (!ctx.ui.searchOpen) window.DASH_TERM_FIND.openSearch(ctx);
      return;
    }
    if (id === 'History') {
      closeMoreSheet(ctx);
      handlers.openHistory();
      return;
    }
    if (id === 'Display') {
      closeMoreSheet(ctx);
      if (typeof ctx.actions.openDisplay === 'function') ctx.actions.openDisplay();
      return;
    }
    if (id === 'Clear') {
      closeMoreSheet(ctx);
      ctx.actions.focusQuiet(ctx.els.touchBar.querySelector('[data-touch-key="More"]'));
      ctx.actions.openClearModal();
      return;
    }
    if (id === 'Reset') {
      closeMoreSheet(ctx);
      if (typeof ctx.actions.resetActiveTerminal === 'function') ctx.actions.resetActiveTerminal();
      return;
    }
    if (id === 'Attach') {
      closeMoreSheet(ctx);
      if (typeof ctx.actions.copyAttachCommand === 'function') ctx.actions.copyAttachCommand();
      return;
    }
    closeMoreSheet(ctx);
    sendTouchKey(ctx, id, true);
  }

  function startRepeat(ctx, ev) {
    const rec = repeatRec(ctx);
    rec.suppressClickId = null;
    if (ev.button !== undefined && ev.button !== 0) return;
    const btn = ev.target && ev.target.closest ? ev.target.closest('.touch-key') : null;
    if (!btn || btn.disabled) return;
    const id = btn.dataset.touchKey;
    if (!REPEATABLE_KEYS.has(id)) return;
    const termUi = window.DASH_TERM_UI;
    if (!termUi.isEntryConnected(termUi.activeEntryOf(ctx.state)) || termUi.isInputBlocked(ctx) || ctx.ui.moreOpen) return;
    cancelRepeat(ctx);
    const active = {
      id,
      pointerId: ev.pointerId,
      startX: Number(ev.clientX) || 0,
      startY: Number(ev.clientY) || 0,
      delayTimer: null,
      intervalTimer: null,
    };
    rec.active = active;
    active.delayTimer = window.setTimeout(() => {
      if (rec.active !== active) return;
      active.delayTimer = null;
      if (ctx.ui.moreOpen || !sendTouchKey(ctx, id, false)) {
        cancelRepeat(ctx);
        return;
      }
      rec.suppressClickId = id;
      active.intervalTimer = window.setInterval(() => {
        if (rec.active !== active) return;
        if (ctx.ui.moreOpen || !sendTouchKey(ctx, id, false)) {
          cancelRepeat(ctx);
        }
      }, REPEAT_INTERVAL_MS);
    }, REPEAT_DELAY_MS);
  }

  function pointerMatches(active, ev) {
    return active.pointerId === undefined || ev.pointerId === undefined || ev.pointerId === active.pointerId;
  }

  function preventBlurWhileKeyboardOpen(ctx, ev, selector) {
    if (!ctx.ui.keyboardOpen) return;
    const btn = ev.target && ev.target.closest ? ev.target.closest(selector) : null;
    if (btn && !btn.disabled) ev.preventDefault();
  }

  function wireTouchBarEvents(ctx, handlers) {
    const { els } = ctx;
    els.touchBar.addEventListener('mousedown', (ev) => preventBlurWhileKeyboardOpen(ctx, ev, '.touch-key'));
    els.touchBar.addEventListener('pointerdown', (ev) => startRepeat(ctx, ev));
    els.touchBar.addEventListener('click', (ev) => handleTouchKeyClick(ctx, ev, handlers));
    if (els.touchModBadges) {
      els.touchModBadges.addEventListener('mousedown', (ev) => preventBlurWhileKeyboardOpen(ctx, ev, '[data-mod-clear]'));
      els.touchModBadges.addEventListener('click', (ev) => {
        ev.stopPropagation();
        const badge = ev.target && ev.target.closest ? ev.target.closest('[data-mod-clear]') : null;
        if (!badge) return;
        clearModifier(ctx, badge.dataset.modClear);
      });
    }
    if (els.touchMoreDone) {
      els.touchMoreDone.addEventListener('click', (ev) => {
        ev.stopPropagation();
        closeMoreSheet(ctx);
      });
    }
    if (els.touchMoreBackdrop) {
      els.touchMoreBackdrop.addEventListener('mousedown', (ev) => {
        if (ctx.ui.keyboardOpen) ev.preventDefault();
      });
      els.touchMoreBackdrop.addEventListener('click', (ev) => {
        ev.stopPropagation();
        closeMoreSheet(ctx);
      });
    }
    if (els.touchMoreSheet) {
      els.touchMoreSheet.addEventListener('mousedown', (ev) => preventBlurWhileKeyboardOpen(ctx, ev, '.touch-more-btn, [data-sizing]'));
      els.touchMoreSheet.addEventListener('click', (ev) => handleMoreSheetClick(ctx, ev, handlers));
    }
    if (els.touchSizingSeg) {
      els.touchSizingSeg.addEventListener('click', (ev) => {
        ev.stopPropagation();
        const btn = ev.target && ev.target.closest ? ev.target.closest('[data-sizing]') : null;
        if (!btn || btn.disabled) return;
        applyMobileSizing(ctx, btn.dataset.sizing);
      });
    }
    if (els.btnWideFit) {
      els.btnWideFit.addEventListener('mousedown', (ev) => preventBlurWhileKeyboardOpen(ctx, ev, '#btn-wide-fit'));
      els.btnWideFit.addEventListener('click', (ev) => {
        ev.stopPropagation();
        applyMobileSizing(ctx, 'fit');
      });
    }
    const onMove = (ev) => {
      const rec = repeatByCtx.get(ctx);
      if (!rec || !rec.active || !pointerMatches(rec.active, ev)) return;
      if (exceedsRepeatSlop(rec.active.startX, rec.active.startY, ev.clientX, ev.clientY)) {
        cancelRepeat(ctx);
      }
    };
    const onEnd = (ev) => {
      const rec = repeatByCtx.get(ctx);
      if (!rec || !rec.active || !pointerMatches(rec.active, ev)) return;
      cancelRepeat(ctx);
    };
    const onBlur = () => cancelRepeat(ctx);
    const doc = window.document;
    const onVis = () => { if (doc && doc.hidden) cancelRepeat(ctx); };
    if (typeof window.addEventListener === 'function') {
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onEnd);
      window.addEventListener('pointercancel', onEnd);
      window.addEventListener('blur', onBlur);
      if (doc && typeof doc.addEventListener === 'function') doc.addEventListener('visibilitychange', onVis);
      window.addEventListener('pagehide', () => {
        cancelRepeat(ctx);
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onEnd);
        window.removeEventListener('pointercancel', onEnd);
        window.removeEventListener('blur', onBlur);
        if (doc && typeof doc.removeEventListener === 'function') doc.removeEventListener('visibilitychange', onVis);
      }, { once: true });
    }
  }

  function isCtrlShiftLetter(ev) {
    return Boolean(ev && ev.ctrlKey && ev.shiftKey && !ev.altKey && typeof ev.key === 'string' && /^[a-zA-Z]$/.test(ev.key));
  }

  function hardwareKeyBytes(ev, ctrlByteForChar) {
    if (!ev || typeof ev.key !== 'string' || !ev.key) return null;
    if (ev.ctrlKey && !ev.altKey && ev.key.length === 1) {
      return isCtrlShiftLetter(ev) ? null : ctrlByteForChar(ev.key);
    }
    if (ev.altKey && !ev.ctrlKey && ev.key.length === 1) return '\x1b' + ev.key;
    if (ev.ctrlKey || ev.altKey) return null;
    if (Object.prototype.hasOwnProperty.call(HW_SPECIAL_BYTES, ev.key)) return HW_SPECIAL_BYTES[ev.key];
    return ev.key.length === 1 ? ev.key : null;
  }

  function isInteractiveOutsidePanes(ctx, target) {
    if (window.DASH_TERM_UI.isChatTarget(target)) return true;
    if (!target || (ctx.els.paneHost && ctx.els.paneHost.contains(target))) return false;
    if (window.DASH_TERM_UI.isEditableOutsidePanes(ctx, target)) return true;
    return Boolean(typeof target.closest === 'function' && target.closest(INTERACTIVE_OUTSIDE_SEL));
  }

  function shouldAutoUnlockOnKeydown(ctx, ev) {
    const termUi = window.DASH_TERM_UI;
    if (!ev || ev.defaultPrevented || ev.isComposing || ev.metaKey || isCtrlShiftLetter(ev)) return false;
    if (!termUi.isTouchViewport(window) || ctx.ui.keyboardOpen) return false;
    if (termUi.isInputBlocked(ctx) || ctx.state.railSheetOpen || ctx.ui.moreOpen) return false;
    if (!termUi.isEntryConnected(termUi.activeEntryOf(ctx.state))) return false;
    const key = typeof ev.key === 'string' ? ev.key : '';
    if (!key || NON_UNLOCK_KEYS.has(key) || /^F\d{1,2}$/.test(key)) return false;
    if (ctx.els.findBar && ctx.els.findBar.contains(ev.target)) return false;
    if (isInteractiveOutsidePanes(ctx, ev.target)) return false;
    return true;
  }

  function handleHardwareKeydown(ctx, ev, setKeyboardOpen) {
    if (!shouldAutoUnlockOnKeydown(ctx, ev)) return false;
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(ctx.state);
    setKeyboardOpen(true);
    ctx.actions.focusEntry(entry);
    const data = hardwareKeyBytes(ev, termUi.ctrlByteForChar);
    if (data !== null) {
      ev.preventDefault();
      ctx.actions.sendWsJson(entry, { type: 'userInput', data });
    }
    return true;
  }

  function handleEscape(ctx) {
    if (!ctx.ui.moreOpen) return false;
    closeMoreSheet(ctx);
    return true;
  }

  window.DASH_TERM_TOUCHBAR = Object.freeze({
    MOD_DOUBLE_TAP_MS,
    REPEAT_DELAY_MS,
    REPEAT_INTERVAL_MS,
    REPEAT_SLOP_PX,
    REPEATABLE_KEYS,
    nextModifierState,
    applyModifierBytes,
    exceedsRepeatSlop,
    renderTouchBar,
    renderWideStrip,
    applyMobileSizing,
    setModState,
    toggleModifier,
    clearModifier,
    clearAllModifiers,
    clearOnceModifiers,
    setMoreOpen,
    closeMoreSheet,
    cancelRepeat,
    resetTouchState,
    applyModifiers,
    handleModifierKeydown,
    hardwareKeyBytes,
    shouldAutoUnlockOnKeydown,
    handleHardwareKeydown,
    handleTouchKeyClick,
    handleEscape,
    wireTouchBarEvents,
  });
})();
