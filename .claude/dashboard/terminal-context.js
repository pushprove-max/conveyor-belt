// SPDX-License-Identifier: Apache-2.0
// Keyboard-accessible right-click context menu for the /terminal workspace (#4502).
(() => {
  'use strict';

  function collectContextEls(byId) {
    return {
      ctxMenu: byId('term-ctx-menu'),
      ctxCopyLink: byId('ctx-copy-link'),
      ctxCopyLinkSep: byId('ctx-copy-link-sep'),
      ctxCopySel: byId('ctx-copy-sel'),
      ctxPaste: byId('ctx-paste'),
      ctxSelectAll: byId('ctx-select-all'),
      ctxCopyContext: byId('ctx-copy-context'),
      ctxClearScroll: byId('ctx-clear-scroll'),
      ctxResetTerm: byId('ctx-reset-term'),
      ctxCopyId: byId('ctx-copy-id'),
      ctxCopyAttach: byId('ctx-copy-attach'),
    };
  }

  function menuItems(menu) {
    if (!menu) return [];
    return [...menu.querySelectorAll('button[role="menuitem"]')].filter((btn) => !btn.hidden && !btn.disabled);
  }

  function positionMenu(menu, clientX, clientY) {
    const winW = window.innerWidth || 1280;
    const winH = window.innerHeight || 720;
    const rect = typeof menu.getBoundingClientRect === 'function'
      ? menu.getBoundingClientRect()
      : { width: 236, height: 320 };
    const w = rect.width || 236;
    const h = rect.height || 320;
    const left = Math.max(8, Math.min(clientX, winW - w - 8));
    const top = Math.max(8, Math.min(clientY, winH - h - 8));
    menu.style.left = `${left}px`;
    menu.style.top = `${top}px`;
  }

  function closeMenu(ctx, restoreFocus) {
    const { els, state, actions } = ctx;
    if (!els.ctxMenu || els.ctxMenu.hidden) return false;
    els.ctxMenu.hidden = true;
    ctx.linkTarget = null;
    ctx.targetId = null;
    if (restoreFocus && !state.openModal) {
      const entry = window.DASH_TERM_UI.activeEntryOf(state);
      if (entry && entry.adapter && actions.shouldFocusTerminal()) {
        actions.focusEntry(entry);
      }
    }
    return true;
  }

  function contextTarget(ctx, ev) {
    const { els, state, actions } = ctx;
    if (!els.ctxMenu || state.openModal || actions.isHistoryOpen() || actions.isPulseSheetOpen()) return null;
    if (window.DASH_TERM_UI.isChatTarget(ev.target)) return null;
    const pane = ev.target && ev.target.closest ? ev.target.closest('.pane') : null;
    if (!pane || !els.paneHost.contains(pane)) return null;
    const sid = pane.dataset.sessionId;
    const entry = sid ? state.tabs.get(sid) : null;
    if (!entry || !entry.adapter || !state.unlocked) return null;
    return { sid, entry };
  }

  function blockRightButton(ev) {
    ev.preventDefault();
    ev.stopPropagation();
  }

  function openMenu(ctx, ev) {
    const { els, state, actions } = ctx;
    if (ev.shiftKey) return;
    const target = contextTarget(ctx, ev);
    if (!target) return;
    const { sid, entry } = target;
    const session = state.sessions.find((s) => s.id === sid) || null;
    ev.preventDefault();
    ev.stopPropagation();
    actions.closeMenus();
    if (state.splitIds && state.activeId !== sid) actions.focusSplitPane(sid);
    ctx.targetId = sid;
    const link = typeof entry.adapter.getLinkAtEvent === 'function' ? entry.adapter.getLinkAtEvent(ev) : null;
    ctx.linkTarget = link && link.copyText ? link : null;
    if (els.ctxCopyLink) els.ctxCopyLink.hidden = !ctx.linkTarget;
    if (els.ctxCopyLinkSep) els.ctxCopyLinkSep.hidden = !ctx.linkTarget;
    const sel = typeof entry.adapter.getSelection === 'function' ? entry.adapter.getSelection() : '';
    if (els.ctxCopySel) els.ctxCopySel.disabled = !sel;
    if (els.ctxPaste) els.ctxPaste.disabled = !window.DASH_TERM_UI.isEntryConnected(entry);
    if (els.ctxCopyId) els.ctxCopyId.disabled = !session;
    if (els.ctxCopyAttach) els.ctxCopyAttach.disabled = !(session && typeof session.attachCommand === 'string' && session.attachCommand);
    els.ctxMenu.hidden = false;
    positionMenu(els.ctxMenu, Number(ev.clientX) || 12, Number(ev.clientY) || 12);
    const first = menuItems(els.ctxMenu)[0];
    if (first) actions.focusQuiet(first);
  }

  function handleMenuKeydown(ctx, ev) {
    const items = menuItems(ctx.els.ctxMenu);
    if (!items.length) return;
    const idx = items.indexOf(document.activeElement);
    if (ev.key === 'ArrowDown') {
      ev.preventDefault();
      ctx.actions.focusQuiet(items[(idx + 1 + items.length) % items.length]);
    } else if (ev.key === 'ArrowUp') {
      ev.preventDefault();
      ctx.actions.focusQuiet(items[(idx - 1 + items.length) % items.length]);
    } else if (ev.key === 'Home') {
      ev.preventDefault();
      ctx.actions.focusQuiet(items[0]);
    } else if (ev.key === 'End') {
      ev.preventDefault();
      ctx.actions.focusQuiet(items[items.length - 1]);
    } else if (ev.key === 'Escape') {
      ev.preventDefault();
      ev.stopPropagation();
      closeMenu(ctx, true);
    } else if (ev.key === 'Tab') {
      closeMenu(ctx, false);
    }
  }

  function liveTargetEntry(ctx) {
    const sid = ctx.targetId || ctx.state.activeId;
    const entry = sid ? ctx.state.tabs.get(sid) : null;
    if (!entry || entry.disposed || ctx.state.tabs.get(sid) !== entry || !entry.adapter) return null;
    return entry;
  }

  function wireMenuActions(ctx) {
    const { els, actions } = ctx;
    if (!els.ctxMenu) return;
    els.ctxMenu.addEventListener('keydown', (ev) => handleMenuKeydown(ctx, ev));
    if (els.ctxCopyLink) {
      els.ctxCopyLink.addEventListener('click', () => {
        const sid = ctx.targetId || ctx.state.activeId;
        const text = ctx.linkTarget && ctx.linkTarget.copyText;
        closeMenu(ctx, true);
        window.DASH_TERM_DISPLAY.copyTextWithNotice(ctx, text, 'Copied link.', `Clipboard write is unavailable. Link: ${text}`, sid);
      });
    }
    if (els.ctxCopySel) {
      els.ctxCopySel.addEventListener('click', () => {
        const entry = liveTargetEntry(ctx);
        const sid = entry ? entry.id : (ctx.targetId || ctx.state.activeId);
        const sel = entry ? entry.adapter.getSelection() : '';
        closeMenu(ctx, true);
        window.DASH_TERM_DISPLAY.copyTextWithNotice(ctx, sel, window.DASH_TERM_PASTE.COPY_OK_NOTICE, window.DASH_TERM_PASTE.COPY_FAIL_NOTICE, sid);
      });
    }
    if (els.ctxPaste) {
      els.ctxPaste.addEventListener('click', () => {
        closeMenu(ctx, true);
        actions.pasteClipboard();
      });
    }
    if (els.ctxSelectAll) {
      els.ctxSelectAll.addEventListener('click', () => {
        const entry = liveTargetEntry(ctx);
        closeMenu(ctx, true);
        if (entry && typeof entry.adapter.selectAll === 'function') entry.adapter.selectAll();
      });
    }
    if (els.ctxCopyContext) {
      els.ctxCopyContext.addEventListener('click', () => {
        const entry = liveTargetEntry(ctx);
        const sid = entry ? entry.id : (ctx.targetId || ctx.state.activeId);
        const text = entry && typeof entry.adapter.getRecentContext === 'function'
          ? entry.adapter.getRecentContext(window.CT_TERM_PREFS.DEFAULT_CONTEXT_ROWS)
          : '';
        closeMenu(ctx, true);
        if (!entry) return;
        if (!text) {
          actions.showNotice('No terminal output to copy.');
          return;
        }
        window.DASH_TERM_DISPLAY.copyTextWithNotice(ctx, text, 'Copied recent terminal context (up to 800 rows).', window.DASH_TERM_PASTE.COPY_FAIL_NOTICE, sid);
      });
    }
    if (els.ctxClearScroll) {
      els.ctxClearScroll.addEventListener('click', () => {
        const entry = liveTargetEntry(ctx);
        closeMenu(ctx, true);
        if (entry && typeof entry.adapter.clearScrollback === 'function') {
          entry.adapter.clearScrollback();
          actions.showNotice('Cleared local scrollback.');
        }
      });
    }
    if (els.ctxResetTerm) {
      els.ctxResetTerm.addEventListener('click', () => {
        const entry = liveTargetEntry(ctx);
        closeMenu(ctx, true);
        if (entry && typeof entry.adapter.resetTerminalModes === 'function') {
          entry.adapter.resetTerminalModes();
          actions.showNotice('Reset local terminal modes. Session is still running.');
        }
      });
    }
    if (els.ctxCopyId) {
      els.ctxCopyId.addEventListener('click', () => {
        closeMenu(ctx, true);
        actions.copySessionId();
      });
    }
    if (els.ctxCopyAttach) {
      els.ctxCopyAttach.addEventListener('click', () => {
        closeMenu(ctx, true);
        actions.copyAttachCommand();
      });
    }
  }

  function createTermContextMenu(deps) {
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
      linkTarget: null,
      targetId: null,
      rightDown: false,
    };
    wireMenuActions(ctx);
    // Keep right-button press and release away from xterm.js so tmux never opens its own menu.
    // Intercept Shift+Right-click too because xterm.js ignores shiftKey on macOS mouse reporting.
    ctx.els.paneHost.addEventListener('mousedown', (ev) => {
      if (ev.button !== 2 || !contextTarget(ctx, ev)) return;
      ctx.rightDown = true;
      blockRightButton(ev);
    }, true);
    document.addEventListener('mouseup', (ev) => {
      if (ev.button !== 2) return;
      if (!ctx.rightDown && !contextTarget(ctx, ev)) return;
      ctx.rightDown = false;
      blockRightButton(ev);
    }, true);
    ctx.els.paneHost.addEventListener('contextmenu', (ev) => openMenu(ctx, ev));
    document.addEventListener('pointerdown', (ev) => {
      if (ctx.els.ctxMenu && !ctx.els.ctxMenu.hidden && !ctx.els.ctxMenu.contains(ev.target)) {
        closeMenu(ctx, false);
      }
    });
    window.addEventListener('blur', () => {
      ctx.rightDown = false;
      closeMenu(ctx, false);
    });
    window.addEventListener('resize', () => closeMenu(ctx, false));
    return {
      close: (restoreFocus) => closeMenu(ctx, restoreFocus),
      handleEscape: () => closeMenu(ctx, true),
    };
  }

  window.DASH_TERM_CONTEXT = Object.freeze({
    collectContextEls,
    createTermContextMenu,
  });
})();
