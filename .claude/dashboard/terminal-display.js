// SPDX-License-Identifier: Apache-2.0
// Display preferences popover, More overflow menu, and font-zoom shortcuts for /terminal (#4502).
(() => {
  'use strict';

  const PREFS = window.CT_TERM_PREFS;

  function collectDisplayEls(byId) {
    return {
      btnDisplay: byId('btn-display'),
      displayPopover: byId('display-popover'),
      displayFontDec: byId('btn-display-font-dec'),
      displayFontVal: byId('display-font-val'),
      displayFontInc: byId('btn-display-font-inc'),
      displayFontReset: byId('btn-display-font-reset'),
      displayBlink: byId('display-blink'),
      displayLigatures: byId('display-ligatures'),
      displayCopySelect: byId('display-copy-select'),
      displayOptMeta: byId('display-opt-meta'),
      moreMenu: byId('more-menu'),
      moreSummary: byId('more-summary'),
      moreList: byId('more-list'),
      btnFind: byId('btn-find'),
      btnUpload: byId('btn-upload'),
      btnHistory: byId('btn-history'),
      btnPulse: byId('btn-pulse'),
      btnPopout: byId('btn-popout'),
      btnMoreFind: byId('btn-more-find'),
      btnMoreUpload: byId('btn-more-upload'),
      btnMoreHistory: byId('btn-more-history'),
      btnMorePulse: byId('btn-more-pulse'),
      btnMorePopout: byId('btn-more-popout'),
      morePhoneTools: byId('more-phone-tools'),
      needsBadge: byId('needs-badge'),
      btnMoreCopyId: byId('btn-more-copy-id'),
      btnMoreCopyAttach: byId('btn-more-copy-attach'),
      btnMoreRename: byId('btn-more-rename'),
      btnMoreHandoff: byId('btn-more-handoff'),
      btnMoreClear: byId('btn-more-clear'),
      btnSessionClear: byId('btn-session-clear'),
      btnMoreReset: byId('btn-more-reset'),
      renamePopover: byId('rename-popover'),
      formRename: byId('form-rename'),
      renameInput: byId('rename-input'),
      renameError: byId('rename-error'),
      renameCancel: byId('rename-cancel'),
      renameSave: byId('rename-save'),
    };
  }

  function effectiveFontSize(prefs, width) {
    return prefs.fontSize !== null
      ? prefs.fontSize
      : window.DASH_TERM_UI.termFontSizeForWidth(width);
  }

  function themeKeyOf(theme) {
    return theme ? `${theme.background}|${theme.foreground}|${theme.yellow || ''}` : '';
  }

  function resolveTheme(prefs, doc, win) {
    if (prefs.palette === 'light' || prefs.palette === 'dark') {
      return PREFS.buildTheme('', '', prefs.palette);
    }
    return window.DASH_TERM_UI.readTermTheme(doc, win);
  }

  function resolveMountOptions(entry, doc, win) {
    const prefs = PREFS.readPrefs(win);
    const opts = { fontSize: effectiveFontSize(prefs, win.innerWidth) };
    const fontFamily = window.DASH_TERM_UI.readTermFontFamily(doc, win, entry && entry.canvas);
    if (fontFamily) opts.fontFamily = fontFamily;
    const theme = resolveTheme(prefs, doc, win);
    if (theme) opts.theme = theme;
    if (entry) entry.themeKey = themeKeyOf(theme);
    return opts;
  }

  function syncThemeForEntry(entry, doc, win, themeOverride) {
    if (!entry || !entry.adapter || typeof entry.adapter.setTheme !== 'function') return;
    const next = themeOverride !== undefined ? themeOverride : resolveTheme(PREFS.readPrefs(win), doc, win);
    if (!next) return;
    const key = themeKeyOf(next);
    if (entry.themeKey === key) return;
    entry.themeKey = key;
    entry.adapter.setTheme(next);
  }

  function syncThemeForAll(tabs, doc, win) {
    const theme = resolveTheme(PREFS.readPrefs(win), doc, win);
    if (!theme) return;
    for (const entry of tabs.values()) syncThemeForEntry(entry, doc, win, theme);
  }

  function chatFontScale(prefs, width) {
    const base = window.DASH_TERM_UI.termFontSizeForWidth(width);
    const size = effectiveFontSize(prefs, width);
    if (!base || size === base) return 1;
    return Number((size / base).toFixed(4));
  }

  function applyChatFontScale(shellEl, prefs, win) {
    if (!shellEl || !shellEl.style || typeof shellEl.style.setProperty !== 'function') return 1;
    const scale = chatFontScale(prefs, win.innerWidth);
    shellEl.style.setProperty('--chat-font-scale', String(scale));
    return scale;
  }

  function syncFontSizeForAll(tabs, win, shellEl) {
    const prefs = PREFS.readPrefs(win);
    const size = effectiveFontSize(prefs, win.innerWidth);
    for (const entry of tabs.values()) {
      if (entry.adapter && typeof entry.adapter.setFontSize === 'function') entry.adapter.setFontSize(size);
    }
    applyChatFontScale(shellEl, prefs, win);
    return size;
  }

  function setSegmented(container, attr, value) {
    if (!container) return;
    for (const btn of container.querySelectorAll(`[${attr}]`)) {
      const active = btn.getAttribute(attr) === value;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-pressed', String(active));
    }
  }

  function syncRailDialog({ els, state, syncPanesInert, focusQuiet }, phone, expanded, opener) {
    if (phone && expanded) {
      els.srail.setAttribute('role', 'dialog');
      els.srail.setAttribute('aria-modal', 'true');
    } else {
      els.srail.removeAttribute('role');
      els.srail.removeAttribute('aria-modal');
    }
    syncPanesInert();
    if (phone && expanded && !state.railOpener) {
      state.railOpener = opener || els.btnRail;
      focusQuiet(els.railClose);
    } else if (!state.railSheetOpen && state.railOpener) {
      focusQuiet(phone ? state.railOpener : els.btnRail);
      state.railOpener = null;
    }
  }

  function syncTabLayout(els) {
    const ui = window.DASH_TERM_UI;
    const phone = ui.isPhoneViewport(window.innerWidth);
    const tablet = !phone && ui.isCoarsePointer(window);
    const key = tablet ? 'tabletTabs' : 'desktopTabs';
    const layout = phone ? 'phone' : PREFS.readPrefs(window)[key];
    const row = document.getElementById('tabs-setting');
    row.hidden = phone;
    row.dataset.key = key;
    row.querySelector('[data-tabs="phone"]').hidden = !tablet;
    setSegmented(row, 'data-tabs', layout);
    els.shell.dataset.tabs = layout;
    const compact = tablet && layout !== 'phone';
    els.shell.classList.toggle('tablet-tabs', compact);
    syncOverflowLocation(els);
    return layout;
  }

  function syncOverflowLocation(els) {
    const narrow = window.innerWidth < 600;
    els.btnPopout.hidden = narrow && !els.shell.classList.contains('embedded');
    // Send key has one live menu. Follow the overflow group that CSS shows with the badge.
    const compact = els.shell.classList.contains('tablet-tabs') ||
      (!els.needsBadge.hidden && window.getComputedStyle(els.morePhoneTools).display === 'contents');
    const afterKeys = compact ? els.btnMorePopout : narrow ? document.getElementById('btn-alerts') : els.moreMenu;
    if (els.sendkeyMenu.nextElementSibling !== afterKeys) {
      window.DASH_TERM_UI.setSendkeyOpen(els, false);
      els.sendkeySummary.className = narrow || compact ? 'mitem' : 'tbtn';
      afterKeys.before(els.sendkeyMenu);
    }
  }

  function renderPopover(els, prefs, width) {
    if (!els.displayPopover) return;
    setSegmented(els.displayPopover, 'data-default-view', prefs.viewMode);
    setSegmented(els.displayPopover, 'data-palette', prefs.palette);
    setSegmented(els.displayPopover, 'data-contrast', prefs.contrast);
    setSegmented(els.displayPopover, 'data-cursor', prefs.cursorStyle);
    const size = effectiveFontSize(prefs, width);
    if (els.displayFontVal) els.displayFontVal.textContent = `${size} px`;
    if (els.displayFontDec) els.displayFontDec.disabled = size <= PREFS.FONT_SIZE_MIN;
    if (els.displayFontInc) els.displayFontInc.disabled = size >= PREFS.FONT_SIZE_MAX;
    if (els.displayFontReset) els.displayFontReset.disabled = prefs.fontSize === null;
    if (els.displayBlink) els.displayBlink.checked = prefs.cursorBlink;
    if (els.displayLigatures) els.displayLigatures.checked = prefs.ligatures;
    if (els.displayCopySelect) els.displayCopySelect.checked = prefs.copyOnSelect;
    if (els.displayOptMeta) els.displayOptMeta.checked = prefs.macOptionIsMeta;
  }

  function setMoreOpen(els, open) {
    if (!els.moreMenu) return;
    const next = Boolean(open);
    if (els.moreMenu.open !== next) els.moreMenu.open = next;
    if (els.moreSummary) els.moreSummary.setAttribute('aria-expanded', String(next));
    if (!next && els.sendkeyMenu && els.sendkeyMenu.open) {
      window.DASH_TERM_UI.setSendkeyOpen(els, false);
    }
  }

  function setDisplayOpen(ctx, open, restoreFocus) {
    const { els, state, actions } = ctx;
    if (!els.displayPopover || !els.btnDisplay) return;
    const next = Boolean(open);
    if (next === !els.displayPopover.hidden) return;
    if (next) setMoreOpen(els, false);
    els.displayPopover.hidden = !next;
    els.btnDisplay.classList.toggle('on', next);
    els.btnDisplay.setAttribute('aria-expanded', String(next));
    if (next) {
      ctx.prefs = PREFS.readPrefs(window);
      renderPopover(els, ctx.prefs, window.innerWidth);
      const first = [...els.displayPopover.querySelectorAll('button:enabled, input:enabled')].find(el => !el.closest('[hidden]'));
      if (first) actions.focusQuiet(first);
    } else if (restoreFocus && !state.openModal) {
      actions.focusQuiet(els.btnDisplay);
    }
  }

  function applyChatColors(container, prefs = PREFS.readPrefs(window)) {
    if (prefs.palette === 'follow') container.removeAttribute('data-chat-palette');
    else container.dataset.chatPalette = prefs.palette;
    container.toggleAttribute('data-chat-enhanced', prefs.contrast === 'enhanced');
  }

  function applyPrefsToEntry(ctx, entry) {
    if (!entry || !entry.adapter) return;
    const theme = resolveTheme(ctx.prefs, document, window);
    const size = effectiveFontSize(ctx.prefs, window.innerWidth);
    const nextPrefs = Object.assign({}, ctx.prefs, { fontSize: size });
    if (typeof entry.adapter.applyPrefs === 'function') {
      entry.adapter.applyPrefs(nextPrefs);
    } else {
      if (typeof entry.adapter.setFontSize === 'function') entry.adapter.setFontSize(size);
    }
    if (theme && typeof entry.adapter.setTheme === 'function') {
      const key = themeKeyOf(theme);
      if (entry.themeKey !== key) {
        entry.themeKey = key;
        entry.adapter.setTheme(theme);
      }
    }
  }

  function updatePrefs(ctx, patch) {
    const prevFont = effectiveFontSize(ctx.prefs, window.innerWidth);
    ctx.prefs = PREFS.writePrefs(window, patch);
    renderPopover(ctx.els, ctx.prefs, window.innerWidth);
    if ('palette' in patch || 'contrast' in patch) {
      for (const entry of ctx.state.tabs.values()) {
        if (entry.chat) applyChatColors(entry.chat.wrap, ctx.prefs);
      }
      applyChatColors(ctx.els.chatLightboxDiagram, ctx.prefs);
    }
    if (patch && Object.keys(patch).length === 1 && 'viewMode' in patch) return;
    applyChatFontScale(ctx.els.shell, ctx.prefs, window);
    const nextFont = effectiveFontSize(ctx.prefs, window.innerWidth);
    for (const entry of ctx.state.tabs.values()) applyPrefsToEntry(ctx, entry);
    if (nextFont !== prevFont) {
      ctx.actions.fitVisibleEntries();
      if (typeof ctx.actions.onFontSizeChange === 'function') ctx.actions.onFontSizeChange();
    }
  }

  function zoomShortcutDelta(ev) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return null;
    if (!ev.metaKey || ev.ctrlKey || ev.altKey) return null;
    if (ev.key === '=' || ev.key === '+') return 1;
    if (ev.key === '-' || ev.key === '_') return -1;
    if (ev.key === '0' && !ev.shiftKey) return 0;
    return null;
  }

  function handleZoomShortcut(ctx, ev) {
    const delta = zoomShortcutDelta(ev);
    if (delta === null) return false;
    if (ctx.state.openModal || ctx.actions.isHistoryOpen() || ctx.actions.isPulseSheetOpen()) return false;
    const active = document.activeElement;
    if (!active || !ctx.els.paneHost.contains(active)) return false;
    ev.preventDefault();
    ev.stopPropagation();
    if (delta === 0) {
      updatePrefs(ctx, { fontSize: null });
    } else {
      const cur = effectiveFontSize(ctx.prefs, window.innerWidth);
      updatePrefs(ctx, { fontSize: PREFS.clampFontSize(cur + delta) });
    }
    return true;
  }

  let copySeq = 0;

  function isCopyTargetLive(state, targetId, targetEntry, seq) {
    if (seq !== copySeq || !state.unlocked || state.unloading) return false;
    if (state.activeId !== targetId) return false;
    if (targetEntry && (targetEntry.disposed || state.tabs.get(targetId) !== targetEntry)) return false;
    return Boolean(state.sessions && state.sessions.some((s) => s.id === targetId));
  }

  async function copyTextWithNotice(ctx, text, okMsg, failMsg, targetId) {
    if (!text || !ctx.state.unlocked || ctx.state.unloading) return;
    const sid = targetId || ctx.state.activeId;
    if (!sid) return;
    const targetEntry = ctx.state.tabs.get(sid) || null;
    const seq = (copySeq += 1);
    const ok = await window.DASH_TERM_PASTE.writeClipboardText(text);
    if (!isCopyTargetLive(ctx.state, sid, targetEntry, seq)) return;
    if (!ok) {
      ctx.actions.showNotice(failMsg, null, true);
      return;
    }
    ctx.actions.showNotice(okMsg);
  }

  function syncOverflowItem(target, src, stateKey) {
    if (!target || !src) return;
    target.hidden = Boolean(src.hidden);
    if (target.tagName === 'A') {
      const href = src.getAttribute('href');
      if (href) target.setAttribute('href', href);
      return;
    }
    target.disabled = Boolean(src.disabled);
    target.classList.toggle('on', src.classList.contains('on'));
    if (stateKey) {
      const val = src.getAttribute(stateKey);
      if (val !== null) target.setAttribute(stateKey, val);
    }
  }

  function syncClearControls({ els, state }) {
    const ui = window.DASH_TERM_UI;
    const session = ui.activeSessionOf(state);
    const disabled = !ui.canClearSession(state, session, ui.activeEntryOf(state));
    els.btnSessionClear.hidden = !ui.clearCommandForSession(session);
    els.btnSessionClear.disabled = disabled;
    els.btnMoreClear.disabled = disabled;
    els.touchMoreSheet.querySelector('[data-touch-key="Clear"]').disabled = disabled;
    const paneClear = document.getElementById('pane-menu-clear');
    if (paneClear) {
      const id = paneClear.dataset.sessionId;
      paneClear.disabled = !ui.canClearSession(state, state.sessions.find(s => s.id === id), state.tabs.get(id));
    }
  }

  function syncMoreMenu(ctx) {
    const { els, state } = ctx;
    const session = window.DASH_TERM_UI.activeSessionOf(state);
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    const hasSession = Boolean(state.unlocked && session);
    const hasEntry = Boolean(state.unlocked && entry && entry.adapter);
    const hasAttach = Boolean(state.unlocked && session && typeof session.attachCommand === 'string' && session.attachCommand);
    syncOverflowItem(els.btnMoreFind, els.btnFind, 'aria-expanded');
    syncOverflowItem(els.btnMoreUpload, els.btnUpload);
    syncOverflowItem(els.btnMoreHistory, els.btnHistory, 'aria-pressed');
    syncOverflowItem(els.btnMorePulse, els.btnPulse, 'aria-expanded');
    syncOverflowItem(els.btnMorePopout, els.btnPopout);
    if (els.btnMoreCopyId) els.btnMoreCopyId.disabled = !hasSession;
    if (els.btnMoreCopyAttach) els.btnMoreCopyAttach.disabled = !hasAttach;
    if (els.btnMoreRename) els.btnMoreRename.disabled = !hasSession;
    if (els.btnMoreHandoff) els.btnMoreHandoff.disabled = !hasSession || Boolean(session.dead);
    syncClearControls(ctx);
    if (els.btnMoreReset) els.btnMoreReset.disabled = !hasEntry;
  }

  function copySessionId(ctx) {
    const session = window.DASH_TERM_UI.activeSessionOf(ctx.state);
    if (!session || !session.id) return;
    return copyTextWithNotice(
      ctx,
      session.id,
      `Copied session ID: ${session.id}`,
      `Clipboard write is unavailable. Session ID: ${session.id}`,
      session.id,
    );
  }

  function copyAttachCommand(ctx) {
    const session = window.DASH_TERM_UI.activeSessionOf(ctx.state);
    const cmd = session && typeof session.attachCommand === 'string' ? session.attachCommand : '';
    if (!cmd) return;
    return copyTextWithNotice(
      ctx,
      cmd,
      'Copied attach command. Run it in a native terminal to share this session.',
      `Clipboard write is unavailable. Attach command: ${cmd}`,
      session.id,
    );
  }

  function resetActiveTerminal(ctx) {
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (!entry || !entry.adapter || typeof entry.adapter.resetTerminalModes !== 'function') return;
    entry.adapter.resetTerminalModes();
    ctx.actions.showNotice('Reset local terminal modes. Session is still running.');
    ctx.actions.focusEntry(entry);
  }

  function wirePopoverEvents(ctx) {
    const { els } = ctx;
    if (!els.btnDisplay || !els.displayPopover) return;
    for (const button of els.displayPopover.querySelectorAll('[data-tabs]')) {
      button.addEventListener('click', () => {
        const key = button.closest('#tabs-setting').dataset.key;
        ctx.prefs = PREFS.writePrefs(window, { [key]: button.dataset.tabs });
        ctx.actions.syncViewportLayout();
        ctx.actions.renderChrome();
        ctx.actions.fitVisibleEntries();
      });
    }
    els.btnDisplay.addEventListener('click', (ev) => {
      ev.stopPropagation();
      setDisplayOpen(ctx, els.displayPopover.hidden, false);
    });
    els.displayPopover.addEventListener('click', (ev) => {
      const btn = ev.target && ev.target.closest ? ev.target.closest('button') : null;
      if (!btn || btn.disabled) return;
      if (btn.dataset.defaultView) updatePrefs(ctx, { viewMode: btn.dataset.defaultView });
      else if (btn.dataset.palette) updatePrefs(ctx, { palette: btn.dataset.palette });
      else if (btn.dataset.contrast) updatePrefs(ctx, { contrast: btn.dataset.contrast });
      else if (btn.dataset.cursor) updatePrefs(ctx, { cursorStyle: btn.dataset.cursor });
    });
    if (els.displayFontDec) {
      els.displayFontDec.addEventListener('click', () => {
        const cur = effectiveFontSize(ctx.prefs, window.innerWidth);
        updatePrefs(ctx, { fontSize: PREFS.clampFontSize(cur - 1) });
      });
    }
    if (els.displayFontInc) {
      els.displayFontInc.addEventListener('click', () => {
        const cur = effectiveFontSize(ctx.prefs, window.innerWidth);
        updatePrefs(ctx, { fontSize: PREFS.clampFontSize(cur + 1) });
      });
    }
    if (els.displayFontReset) {
      els.displayFontReset.addEventListener('click', () => updatePrefs(ctx, { fontSize: null }));
    }
    if (els.displayBlink) {
      els.displayBlink.addEventListener('change', () => updatePrefs(ctx, { cursorBlink: els.displayBlink.checked }));
    }
    if (els.displayLigatures) {
      els.displayLigatures.addEventListener('change', () => updatePrefs(ctx, { ligatures: els.displayLigatures.checked }));
    }
    if (els.displayCopySelect) {
      els.displayCopySelect.addEventListener('change', () => updatePrefs(ctx, { copyOnSelect: els.displayCopySelect.checked }));
    }
    if (els.displayOptMeta) {
      els.displayOptMeta.addEventListener('change', () => updatePrefs(ctx, { macOptionIsMeta: els.displayOptMeta.checked }));
    }
  }

  function wireMoreEvents(ctx) {
    const { els } = ctx;
    if (!els.moreMenu) return;
    new window.MutationObserver(() => syncOverflowLocation(els))
      .observe(els.needsBadge, { attributes: true, attributeFilter: ['hidden'] });
    els.moreMenu.addEventListener('toggle', () => {
      const open = Boolean(els.moreMenu.open);
      if (els.moreSummary) els.moreSummary.setAttribute('aria-expanded', String(open));
      if (open) {
        setDisplayOpen(ctx, false, false);
        syncMoreMenu(ctx);
      } else if (els.moreMenu.contains(els.sendkeyMenu) && els.sendkeyMenu.open) {
        window.DASH_TERM_UI.setSendkeyOpen(els, false);
      }
    });
    for (const [item, src] of [
      [els.btnMoreFind, els.btnFind],
      [els.btnMoreUpload, els.btnUpload],
      [els.btnMoreHistory, els.btnHistory],
      [els.btnMorePulse, els.btnPulse],
    ]) {
      if (!item || !src) continue;
      item.addEventListener('click', () => {
        setMoreOpen(els, false);
        if (!src.disabled && !src.hidden) src.click();
      });
    }
    // The Board's Scope can change with no redraw of this page: each link is brought up to date as it is followed.
    for (const link of [els.btnPopout, els.btnMorePopout]) {
      for (const type of ['click', 'auxclick']) {
        link?.addEventListener(type, () => {
          syncPopoutHref(ctx.state);
          syncOverflowItem(els.btnMorePopout, els.btnPopout);
        });
      }
    }
    if (els.btnMorePopout) {
      els.btnMorePopout.addEventListener('click', () => setMoreOpen(els, false));
    }
    if (els.btnMoreCopyId) {
      els.btnMoreCopyId.addEventListener('click', () => { setMoreOpen(els, false); copySessionId(ctx); });
    }
    if (els.btnMoreCopyAttach) {
      els.btnMoreCopyAttach.addEventListener('click', () => { setMoreOpen(els, false); copyAttachCommand(ctx); });
    }
    if (els.btnMoreRename) {
      els.btnMoreRename.addEventListener('click', () => {
        const session = window.DASH_TERM_UI.activeSessionOf(ctx.state);
        setMoreOpen(els, false);
        if (session && ctx.actions.openRename) ctx.actions.openRename(session.id, els.moreSummary);
      });
    }
    els.btnSessionClear.addEventListener('click', () => ctx.actions.openClearModal());
    els.btnMoreClear.addEventListener('click', () => {
      setMoreOpen(els, false);
      ctx.actions.focusQuiet(els.moreSummary);
      ctx.actions.openClearModal();
    });
    if (els.btnMoreHandoff) {
      els.btnMoreHandoff.addEventListener('click', () => {
        const session = window.DASH_TERM_UI.activeSessionOf(ctx.state);
        setMoreOpen(els, false);
        if (session && ctx.actions.openHandoff) ctx.actions.openHandoff(session.id, els.moreSummary);
      });
    }
    if (els.btnMoreReset) {
      els.btnMoreReset.addEventListener('click', () => { setMoreOpen(els, false); resetActiveTerminal(ctx); });
    }
    if (els.btnPolicy) {
      els.btnPolicy.addEventListener('click', () => setMoreOpen(els, false));
    }
    if (els.btnAlerts) {
      els.btnAlerts.addEventListener('click', () => setMoreOpen(els, false));
    }
  }

  // The address of this page in a tab of its own: the active session, and the project of the Board's Scope, which its
  // Needs you badge counts (terminal-alert.js).
  function popoutHref(state) {
    const params = new URLSearchParams(window.location.search);
    const set = (key, value) => (value ? params.set(key, value) : params.delete(key));
    set('session', state?.activeId);
    set('project', new URLSearchParams(window.top.location.search).get('project'));
    const qs = params.toString();
    return qs ? `${window.location.pathname}?${qs}` : window.location.pathname;
  }

  function syncPopoutHref(state) {
    const popout = document.getElementById('btn-popout');
    if (popout) popout.href = popoutHref(state);
  }

  function createTermDisplay(deps) {
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
      prefs: PREFS.readPrefs(window),
    };
    renderPopover(ctx.els, ctx.prefs, window.innerWidth);
    applyChatFontScale(ctx.els.shell, ctx.prefs, window);
    applyChatColors(ctx.els.chatLightboxDiagram, ctx.prefs);
    wirePopoverEvents(ctx);
    wireMoreEvents(ctx);
    document.addEventListener('click', (ev) => {
      if (ctx.els.displayPopover && !ctx.els.displayPopover.hidden
        && !ctx.els.displayPopover.contains(ev.target)
        && !ctx.els.btnDisplay.contains(ev.target)) {
        setDisplayOpen(ctx, false, false);
      }
      if (ctx.els.moreMenu && ctx.els.moreMenu.open && !ctx.els.moreMenu.contains(ev.target)) {
        setMoreOpen(ctx.els, false);
      }
    });
    return {
      getPrefs: () => Object.assign({}, ctx.prefs),
      effectiveFontSize: (width) => effectiveFontSize(ctx.prefs, width),
      resolveTheme: (doc, win) => resolveTheme(ctx.prefs, doc, win),
      syncMoreMenu: () => syncMoreMenu(ctx),
      applyToEntry: (entry) => applyPrefsToEntry(ctx, entry),
      handleZoomShortcut: (ev) => handleZoomShortcut(ctx, ev),
      copySessionId: () => copySessionId(ctx),
      copyAttachCommand: () => copyAttachCommand(ctx),
      resetActiveTerminal: () => resetActiveTerminal(ctx),
      openDisplay: () => setDisplayOpen(ctx, true, false),
      closeMenus: () => {
        setDisplayOpen(ctx, false, false);
        setMoreOpen(ctx.els, false);
      },
      handleEscape: () => {
        if (ctx.els.displayPopover && !ctx.els.displayPopover.hidden) {
          setDisplayOpen(ctx, false, true);
          return true;
        }
        if (ctx.els.moreMenu && ctx.els.moreMenu.open) {
          setMoreOpen(ctx.els, false);
          if (ctx.els.moreSummary) ctx.actions.focusQuiet(ctx.els.moreSummary);
          return true;
        }
        return false;
      },
    };
  }

  function attachDesktop(deps) {
    const display = createTermDisplay(deps);
    const context = window.DASH_TERM_CONTEXT.createTermContextMenu({
      els: deps.els,
      state: deps.state,
      actions: Object.assign({}, deps.actions, {
        closeMenus: () => display.closeMenus(),
        copySessionId: () => display.copySessionId(),
        copyAttachCommand: () => display.copyAttachCommand(),
        pasteClipboard: () => deps.actions.pasteClipboard(),
      }),
    });
    return {
      display,
      context,
      syncMoreMenu: () => display.syncMoreMenu(),
      openDisplay: () => display.openDisplay(),
      copyAttachCommand: () => display.copyAttachCommand(),
      resetActiveTerminal: () => display.resetActiveTerminal(),
      applyToEntry: (entry) => display.applyToEntry(entry),
      handleZoomShortcut: (ev) => display.handleZoomShortcut(ev),
      closeMenus: () => { display.closeMenus(); context.close(false); },
      handleEscape: () => context.handleEscape() || display.handleEscape(),
    };
  }

  function collectAllEls(byId) {
    return Object.assign(
      collectDisplayEls(byId),
      window.DASH_TERM_CONTEXT.collectContextEls(byId),
    );
  }

  function tabNames(repo, list) {
    const seen = new Map();
    const names = window.DASH_TERM_STATE.kindNames;
    const defaultNames = new Map([
      [repo + ' foreman', names.foreman],
      [repo + ' research lane', names['lane-research']],
      [repo + ' fast lane', names['lane-fast']],
      [repo + ' fast lane (shell)', names['lane-fast']],
      [repo + ' shell', 'Shell'],
    ]);
    return list.map(session => {
      const label = session.label || session.id;
      const base = window.DASH_TERM_UI.sessionNameWithSubtitle(session);
      const hostShell = session.kind === 'shell-host' && session.host && label === `${repo} (${session.host} shell)`;
      const name = hostShell ? 'Shell' : defaultNames.get(base) || label;
      const hasSuffix = name === label && base !== label;
      const cli = !session.cli || hasSuffix ? '' : window.DASH_TERM_UI.sessionCliLabel(session);
      const key = JSON.stringify([name, cli]);
      const number = (seen.get(key) || 0) + 1;
      seen.set(key, number);
      const short = number === 1 ? name : name + ' ' + number;
      return { session, short, cli, search: [repo, short, label, cli, session.cli].join(' ').toLowerCase() };
    });
  }

  function tabButton(cls, text, click) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = cls;
    button.textContent = text;
    if (click) button.addEventListener('click', click);
    return button;
  }

  function fillProject(button, repo, counts) {
    const dot = document.createElement('span');
    const background = window.DASH_TERM_STATUS.backgroundStyle(counts.background, counts.status);
    const [classes, word] = background || window.DASH_TERM_STATUS.styles[counts.status];
    dot.className = 'dot ' + classes;
    const badge = document.createElement('span');
    badge.className = counts.waiting ? 'term-wait' : 'tab-cli';
    badge.textContent = counts.waiting ? counts.waiting + ' waiting' : background ? word : counts.total;
    const name = document.createElement('span');
    name.className = 'project-name';
    name.textContent = repo;
    button.replaceChildren(dot, name, badge);
    button.classList.toggle('is-waiting', !!counts.waiting);
    button.title = repo + ' · ' + word + ' · ' + badge.textContent;
  }

  // Reserve space for the count as soon as the first tab folds. Keep both active
  // buttons in Groups, where projects and sessions share the strip.
  function fitTabs(list) {
    const more = list.querySelector('.tabs-overflow');
    if (!more || !list.clientWidth) return;
    const candidates = [...list.querySelectorAll('.foldable')].reverse();
    for (const tab of candidates) tab.hidden = false;
    more.hidden = true;
    let hidden = 0;
    let waiting = 0;
    for (const tab of candidates) {
      if (list.scrollWidth <= list.clientWidth + 1) break;
      tab.hidden = true;
      if (tab.classList.contains('is-waiting')) waiting++;
      more.hidden = false;
      more.textContent = '+' + ++hidden;
    }
    more.classList.toggle('is-waiting', !!waiting);
    more.title = hidden + ' more' + (waiting ? ', ' + waiting + ' waiting for you' : '');
    more.setAttribute('aria-label', more.title);
  }

  function createProjectTabs(ctx, sessionTab, effectiveStatus) {
    const { els, state, actions } = ctx;
    const list = els.tabList;
    const strip = list.parentElement;
    const projects = document.getElementById('project-tabs');
    const row = document.getElementById('session-row');
    const menu = document.getElementById('project-menu');
    const input = menu.querySelector('input');
    const results = menu.querySelector('div');
    // Keep the opener attached to the same menu across terminal redraws.
    const dropdownButton = tabButton('project-tab', '', openMenu);
    const projectOverflow = tabButton('tabs-overflow', '', openMenu);
    const sessionOverflow = tabButton('tabs-overflow', '', openMenu);
    projectOverflow.hidden = true;
    sessionOverflow.hidden = true;
    for (const button of [dropdownButton, projectOverflow, sessionOverflow]) {
      button.setAttribute('aria-haspopup', 'dialog');
      button.setAttribute('aria-expanded', 'false');
    }
    const recent = new Map();
    let groups = [];
    let current;
    let opener;
    let jump;

    function closeMenu() {
      menu.hidden = true;
      opener?.setAttribute('aria-expanded', 'false');
      opener = null;
      results.replaceChildren();
    }

    function choose(id) {
      closeMenu();
      actions.activateSession(id);
    }

    function drawMenu() {
      results.replaceChildren();
      const words = input.value.toLowerCase().split(/\s+/);
      for (const group of groups) {
        const matches = group.items.filter(item => words.every(word => item.search.includes(word)));
        if (!matches.length) continue;
        const project = tabButton('menu-project', '', () => choose(group.last));
        fillProject(project, group.repo, group.counts);
        results.append(project);
        for (const { session, short, cli } of matches) {
          const button = tabButton('menu-session', short, () => choose(session.id));
          const label = document.createElement('span');
          label.className = 'tab-cli';
          label.textContent = cli;
          button.prepend(group.tabs.get(session.id).querySelector('.dot').cloneNode());
          button.append(label);
          button.title = session.label || session.id;
          button.setAttribute('aria-label', group.tabs.get(session.id).querySelector('.gtab-sel').getAttribute('aria-label'));
          button.classList.toggle('active', session.id === state.activeId);
          results.append(button);
        }
      }
      if (!results.childElementCount) results.textContent = 'No matching sessions.';
    }

    function openMenu(event) {
      const button = event.currentTarget;
      const same = opener === button;
      closeMenu();
      if (same) return;
      opener = button;
      opener.setAttribute('aria-expanded', 'true');
      input.value = '';
      drawMenu();
      menu.hidden = false;
      positionMenu();
      actions.focusQuiet(input);
    }

    function menuAnchor() {
      if (!opener.hidden) return opener;
      // A wider bar can fit every tab while the search is still open.
      const bar = opener.parentElement;
      return bar.querySelector('[aria-selected="true"]') || bar.querySelector('.project-tab, .gtab-sel');
    }

    function positionMenu() {
      const rect = menuAnchor().getBoundingClientRect();
      menu.style.top = rect.bottom + 5 + 'px';
      menu.style.left = Math.max(8, Math.min(rect.left, window.innerWidth - menu.offsetWidth - 12)) + 'px';
    }

    input.addEventListener('input', drawMenu);
    document.addEventListener('click', event => {
      if (opener && !opener.contains(event.target) && !menu.contains(event.target)) closeMenu();
    });
    menu.addEventListener('keydown', event => {
      if (event.key === 'Escape') {
        event.stopPropagation();
        actions.focusQuiet(menuAnchor());
        closeMenu();
      }
    });

    function fit() {
      fitTabs(projects);
      fitTabs(list);
      if (opener) positionMenu();
    }

    if (window.ResizeObserver) {
      const observer = new window.ResizeObserver(fit);
      observer.observe(strip);
      observer.observe(row);
    }

    function refresh() {
      for (const group of groups) {
        group.counts = window.DASH_TERM_RAIL.countRepoNotifications(state, group.list, effectiveStatus);
        if (group.button) fillProject(group.button, group.repo, group.counts);
      }
      if (jump) {
        const start = groups.indexOf(current) + 1;
        const waiting = groups.slice(start).concat(groups.slice(0, start - 1)).flatMap(g => g.counts.waitingIds);
        jump.hidden = !waiting.length;
        jump.textContent = waiting.length + ' waiting →';
        jump.onclick = () => choose(waiting[0]);
      }
      if (opener) drawMenu();
      fit();
    }

    function render() {
      const layout = state.tabLayout;
      const rows = layout === 'rows';
      const byRepo = window.DASH_TERM_STATE.groupSessionsByRepo(state);
      const active = state.sessions.find(session => session.id === state.activeId);
      if (active) recent.set(active.repo || 'other', active.id);
      if (!state.unlocked) recent.clear();
      const repo = active ? active.repo || 'other' : byRepo.keys().next().value;
      current = null;
      groups = [];
      jump = null;
      if (state.phoneLayout || !state.unlocked || !byRepo.size) closeMenu();
      projects.replaceChildren();
      projects.hidden = !rows;
      row.hidden = !rows || !byRepo.size;
      if (els.btnNew.parentElement !== strip) strip.append(els.btnNew);
      delete els.btnNew.dataset.repo;
      if (rows && byRepo.size) els.btnNew.dataset.repo = '';
      els.btnNew.title = 'New terminal';
      els.btnNew.setAttribute('aria-label', els.btnNew.title);
      if (rows && list.parentElement !== row) row.prepend(list);
      if (!rows && list.parentElement !== strip) strip.insertBefore(list, els.btnNew);
      if (state.phoneLayout) return;
      list.replaceChildren();
      list.setAttribute('role', 'tablist');
      for (const [key, sessions] of byRepo) {
        const selected = key === repo;
        const last = sessions.find(s => s.id === recent.get(key)) || sessions[0];
        const group = { repo: key, list: sessions, last: last.id, items: tabNames(key, sessions), tabs: new Map() };
        groups.push(group);
        if (selected) current = group;
        let container = list;
        if (selected && layout === 'groups') {
          container = document.createElement('div');
          container.className = 'open-project';
          list.append(container);
        }
        if (layout !== 'menu' || selected) {
          const dropdown = layout === 'menu';
          const button = dropdown ? dropdownButton : tabButton('project-tab', '', () => choose(group.last));
          if (rows) {
            button.setAttribute('role', 'tab');
            button.setAttribute('aria-selected', String(selected));
          } else if (!dropdown) {
            button.setAttribute('aria-expanded', String(selected));
          }
          button.classList.add(selected ? 'active' : 'foldable');
          group.button = button;
          (rows ? projects : container).append(button);
        }
        for (const { session, short, cli } of group.items) {
          const tab = sessionTab(ctx, session, short, cli);
          group.tabs.set(session.id, tab);
          tab.hidden = !selected;
          if (selected && session !== active) tab.classList.add('foldable');
          container.append(tab);
        }
        if (selected) {
          const plus = rows ? tabButton('gtab-plus', '+', () => actions.newInProject(key)) : els.btnNew;
          plus.dataset.repo = key;
          plus.title = 'New terminal in ' + key;
          plus.setAttribute('aria-label', plus.title);
          container.append(plus);
        }
      }
      if (layout === 'menu' && groups.length) {
        jump = tabButton('tab-jump', '');
        list.append(jump);
      }
      if (rows) projects.append(projectOverflow);
      list.append(sessionOverflow);
      if (opener && !opener.isConnected) closeMenu();
      refresh();
    }

    return { render, refresh };
  }

  window.DASH_TERM_DISPLAY = Object.freeze({
    createProjectTabs,
    syncTabLayout, syncRailDialog,
    syncClearControls,
    collectDisplayEls,
    collectAllEls,
    effectiveFontSize,
    chatFontScale,
    applyChatColors,
    themeKeyOf,
    resolveTheme,
    resolveMountOptions,
    syncThemeForEntry,
    syncThemeForAll,
    syncFontSizeForAll,
    zoomShortcutDelta,
    copyTextWithNotice,
    syncPopoutHref,
    createTermDisplay,
    attachDesktop,
  });
})();
