// SPDX-License-Identifier: Apache-2.0
// Live in-viewport Find bar controller for /terminal (#3842): delegates search and decoration
// clearing to the active pane's CT_TERM adapter (findNext, findPrevious, clearSearch).
(() => {
  'use strict';

  function isMacPlatform(win) {
    const nav = win && win.navigator;
    const plat = (nav && ((nav.userAgentData && nav.userAgentData.platform) || nav.platform || nav.userAgent)) || '';
    return /mac|iphone|ipad|ipod/i.test(String(plat));
  }

  function isFindShortcut(ev, isMac) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return false;
    const key = typeof ev.key === 'string' ? ev.key.toLowerCase() : '';
    if (key !== 'f') return false;
    if (ev.ctrlKey && ev.shiftKey && !ev.altKey && !ev.metaKey) return true;
    return Boolean(isMac && ev.metaKey && !ev.ctrlKey && !ev.shiftKey && !ev.altKey);
  }

  function isValidRegex(query) {
    try {
      new RegExp(query);
      return true;
    } catch {
      return false;
    }
  }

  function clampQuery(raw) {
    return typeof raw === 'string' ? raw.slice(0, window.CT_TERM.MAX_SEARCH_LEN) : '';
  }

  function setStatus(ctx, text, isErr) {
    const el = ctx.els.findStatus;
    if (!el) return;
    ctx.actions.setText(el, text || '');
    el.classList.toggle('err', Boolean(isErr && text));
    el.hidden = !text;
  }

  function searchOpts(ui, incremental) {
    const opts = { caseSensitive: ui.searchCase, regex: ui.searchRegex };
    if (incremental) opts.incremental = true;
    return opts;
  }

  function activeAdapter(ctx) {
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    return entry && entry.adapter ? entry.adapter : null;
  }

  function clearAdapterById(ctx, sessionId) {
    const entry = sessionId ? ctx.state.tabs.get(sessionId) : null;
    if (entry && entry.adapter && typeof entry.adapter.clearSearch === 'function') {
      entry.adapter.clearSearch();
    }
  }

  function runSearch(ctx, dir, incremental) {
    const { ui } = ctx;
    const adapter = activeAdapter(ctx);
    const query = clampQuery(ui.searchQuery);
    ui.searchQuery = query;
    if (!adapter || !query) {
      if (adapter && typeof adapter.clearSearch === 'function') adapter.clearSearch();
      setStatus(ctx, '', false);
      return false;
    }
    if (ui.searchRegex && !isValidRegex(query)) {
      if (typeof adapter.clearSearch === 'function') adapter.clearSearch();
      setStatus(ctx, 'Invalid regex', true);
      return false;
    }
    const opts = searchOpts(ui, dir === 'next' && Boolean(incremental));
    const found = dir === 'prev'
      ? (typeof adapter.findPrevious === 'function' && adapter.findPrevious(query, opts))
      : (typeof adapter.findNext === 'function' && adapter.findNext(query, opts));
    setStatus(ctx, found ? '' : 'No matches', false);
    return Boolean(found);
  }

  function syncOptButtons(ctx) {
    const { els, ui } = ctx;
    els.btnFindCase.classList.toggle('on', ui.searchCase);
    els.btnFindCase.setAttribute('aria-pressed', String(ui.searchCase));
    els.btnFindRegex.classList.toggle('on', ui.searchRegex);
    els.btnFindRegex.setAttribute('aria-pressed', String(ui.searchRegex));
  }

  function closeSearch(ctx, restoreFocus) {
    const { els, ui, state, actions } = ctx;
    const prevId = ui.searchSessionId;
    if (!ui.searchOpen && els.findBar.hidden) return;
    ui.searchOpen = false;
    ui.searchSessionId = null;
    els.findBar.hidden = true;
    setStatus(ctx, '', false);
    clearAdapterById(ctx, prevId || state.activeId);
    syncFindUi(ctx);
    if (!restoreFocus) return;
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    if (entry && entry.adapter) actions.focusEntry(entry);
    else actions.focusQuiet(els.btnFind);
  }

  function syncFindUi(ctx) {
    const { els, state, ui } = ctx;
    const termUi = window.DASH_TERM_UI;
    const session = termUi.activeSessionOf(state);
    const entry = termUi.activeEntryOf(state);
    const canFind = Boolean(state.unlocked && session && entry && !ui.historyOpen);
    if (ui.searchOpen && (!canFind || entry.id !== ui.searchSessionId)) {
      closeSearch(ctx, false);
      return;
    }
    els.btnFind.disabled = !canFind;
    els.btnFind.classList.toggle('on', ui.searchOpen);
    els.btnFind.setAttribute('aria-expanded', String(ui.searchOpen));
    syncOptButtons(ctx);
  }

  function openSearch(ctx) {
    const { els, state, ui, actions } = ctx;
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(state);
    if (!state.unlocked || !termUi.activeSessionOf(state) || !entry || termUi.isInputBlocked(ctx)) return;
    if (els.sendkeyMenu.open) termUi.setSendkeyOpen(els, false);
    termUi.setCtrlArmed(ctx, false);
    ui.searchOpen = true;
    ui.searchSessionId = entry.id;
    els.findBar.hidden = false;
    els.findInput.value = ui.searchQuery;
    syncFindUi(ctx);
    actions.focusQuiet(els.findInput);
    if (els.findInput.value && typeof els.findInput.select === 'function') els.findInput.select();
  }

  function handleShortcut(ctx, ev) {
    if (!isFindShortcut(ev, isMacPlatform(window))) return false;
    if (window.DASH_TERM_UI.isInputBlocked(ctx)) return false;
    const active = document.activeElement;
    const inPane = Boolean(active && ctx.els.paneHost.contains(active));
    const inFind = Boolean(active && ctx.els.findBar.contains(active));
    if (!inPane && !inFind) return false;
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (!ctx.state.unlocked || !entry || !entry.adapter) return false;
    ev.preventDefault();
    ev.stopPropagation();
    openSearch(ctx);
    return true;
  }

  function handleEscape(ctx) {
    if (!ctx.ui.searchOpen) return false;
    closeSearch(ctx, true);
    return true;
  }

  function handleInputKeydown(ctx, ev) {
    if (!ev || ev.key !== 'Enter' || ev.ctrlKey || ev.altKey || ev.metaKey || ev.isComposing) return;
    ev.preventDefault();
    runSearch(ctx, ev.shiftKey ? 'prev' : 'next', false);
  }

  function wireFindEvents(ctx) {
    const { els, ui } = ctx;
    els.findInput.setAttribute('maxlength', String(window.CT_TERM.MAX_SEARCH_LEN));
    els.btnFind.addEventListener('click', () => (ui.searchOpen ? closeSearch(ctx, true) : openSearch(ctx)));
    els.btnFindClose.addEventListener('click', () => closeSearch(ctx, true));
    els.btnFindPrev.addEventListener('click', () => runSearch(ctx, 'prev', false));
    els.btnFindNext.addEventListener('click', () => runSearch(ctx, 'next', false));
    els.btnFindCase.addEventListener('click', () => {
      ui.searchCase = !ui.searchCase;
      syncOptButtons(ctx);
      if (ui.searchQuery) runSearch(ctx, 'next', true);
    });
    els.btnFindRegex.addEventListener('click', () => {
      ui.searchRegex = !ui.searchRegex;
      syncOptButtons(ctx);
      if (ui.searchQuery) runSearch(ctx, 'next', true);
    });
    els.findInput.addEventListener('input', () => {
      ui.searchQuery = clampQuery(els.findInput.value);
      runSearch(ctx, 'next', true);
    });
    els.findInput.addEventListener('keydown', (ev) => handleInputKeydown(ctx, ev));
  }

  window.DASH_TERM_FIND = Object.freeze({
    isMacPlatform,
    syncFindUi,
    handleShortcut,
    handleEscape,
    wireFindEvents,
  });
})();
