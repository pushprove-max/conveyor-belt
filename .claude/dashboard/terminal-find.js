// SPDX-License-Identifier: Apache-2.0
// Live in-viewport Find bar controller for /terminal (#3842): delegates search and decoration
// clearing to the active pane's CT_TERM adapter (findNext, findPrevious, clearSearch).
(() => {
  'use strict';

  function isMacPlatform(win) {
    return window.CT_TERM_PREFS.isMacPlatform(win);
  }

  function isFindShortcut(ev, isMac) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return false;
    const key = typeof ev.key === 'string' ? ev.key.toLowerCase() : '';
    if (key !== 'f') return false;
    if (ev.ctrlKey && ev.shiftKey && !ev.altKey && !ev.metaKey) return true;
    return Boolean(isMac && ev.metaKey && !ev.ctrlKey && !ev.shiftKey && !ev.altKey);
  }

  function findNextPrevDir(ev, isMac) {
    if (!ev || ev.type !== 'keydown' || ev.isComposing) return null;
    if (ev.key === 'F3' && !ev.ctrlKey && !ev.altKey && !ev.metaKey) {
      return ev.shiftKey ? 'prev' : 'next';
    }
    const key = typeof ev.key === 'string' ? ev.key.toLowerCase() : '';
    if (isMac && key === 'g' && ev.metaKey && !ev.ctrlKey && !ev.altKey) {
      return ev.shiftKey ? 'prev' : 'next';
    }
    return null;
  }

  function formatFindStatus(ev) {
    if (!ev || typeof ev.resultCount !== 'number' || ev.resultCount <= 0) {
      return { text: 'No matches', isErr: false };
    }
    if (ev.resultIndex === -1) {
      return { text: '1000+', isErr: false };
    }
    return { text: `${ev.resultIndex + 1} / ${ev.resultCount}`, isErr: false };
  }

  function disposeResultsSub(ui) {
    const sub = ui.searchResultsUnsub;
    ui.searchResultsUnsub = null;
    if (typeof sub === 'function') sub();
  }

  function bindResultsSub(ctx, entry) {
    disposeResultsSub(ctx.ui);
    if (!entry || !entry.adapter || typeof entry.adapter.onSearchResults !== 'function') return;
    const boundId = entry.id;
    ctx.ui.searchResultsUnsub = entry.adapter.onSearchResults((ev) => {
      if (!ctx.ui.searchOpen || ctx.ui.searchSessionId !== boundId) return;
      if (entry.disposed || ctx.state.tabs.get(boundId) !== entry) return;
      if (!ctx.ui.searchQuery || ctx.ui.searchInvalidRegex) return;
      ctx.ui.searchResultReceived = true;
      const status = formatFindStatus(ev);
      setStatus(ctx, status.text, status.isErr);
    });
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

  function isChatEntry(ctx, entry) {
    return Boolean(entry && ctx.actions && typeof ctx.actions.isChatEntryOpen === 'function' && ctx.actions.isChatEntryOpen(entry));
  }

  function chatInfoOf(ctx, sessionId) {
    if (!sessionId || !ctx.actions || typeof ctx.actions.getChatSearchState !== 'function') return null;
    return ctx.actions.getChatSearchState(sessionId);
  }

  function cancelChatOlder(ui) {
    ui.chatSearchSeq = (ui.chatSearchSeq || 0) + 1;
    ui.chatSearchOlderActive = false;
  }

  function syncOlderBtn(ctx) {
    const btn = ctx.els.btnFindOlder;
    if (!btn) return;
    const { ui, state } = ctx;
    const info = ui.searchOpen && ui.searchMode === 'chat' ? chatInfoOf(ctx, ui.searchSessionId || state.activeId) : null;
    const show = Boolean(info && info.hasMore);
    btn.hidden = !show;
    btn.disabled = !show || Boolean(ui.chatSearchOlderActive) || !ui.searchQuery || Boolean(ui.searchInvalidRegex);
    btn.setAttribute('aria-busy', String(Boolean(ui.chatSearchOlderActive)));
  }

  function buildSearchRegex(query, caseSensitive, regex) {
    const src = regex ? query : query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return new RegExp(src, caseSensitive ? 'g' : 'gi');
  }

  function isSkippedForChatFind(node) {
    const parent = node && node.parentElement;
    if (!parent) return true;
    return Boolean(parent.closest('.chat-page-status, .chat-empty, script, style, svg, button, input, textarea'));
  }

  function clearChatMarks(stream) {
    if (!stream || typeof stream.querySelectorAll !== 'function') return;
    const touched = new Set();
    for (const mark of [...stream.querySelectorAll('mark.chat-find-hit')]) {
      const parent = mark.parentNode;
      if (!parent) continue;
      mark.replaceWith(mark.ownerDocument.createTextNode(mark.textContent || ''));
      touched.add(parent);
    }
    for (const parent of touched) {
      if (typeof parent.normalize === 'function') parent.normalize();
    }
  }

  function clearChatMarksById(ctx, sessionId) {
    const entry = sessionId ? ctx.state.tabs.get(sessionId) : null;
    const stream = entry && entry.chat ? entry.chat.stream : null;
    if (stream) clearChatMarks(stream);
  }

  function markChatStream(stream, re) {
    if (!stream) return [];
    const doc = stream.ownerDocument;
    if (!doc || typeof doc.createTreeWalker !== 'function') return [];
    const win = doc.defaultView || window;
    const showText = win.NodeFilter ? win.NodeFilter.SHOW_TEXT : 4;
    const walker = doc.createTreeWalker(stream, showText);
    const nodes = [];
    let cur = walker.nextNode();
    while (cur) {
      if (!isSkippedForChatFind(cur) && cur.nodeValue) nodes.push(cur);
      cur = walker.nextNode();
    }
    const marks = [];
    for (const node of nodes) {
      const text = node.nodeValue || '';
      re.lastIndex = 0;
      const ranges = [];
      let m = re.exec(text);
      while (m !== null) {
        if (m[0].length === 0) {
          re.lastIndex += 1;
          if (re.lastIndex > text.length) break;
          m = re.exec(text);
          continue;
        }
        ranges.push([m.index, m.index + m[0].length]);
        m = re.exec(text);
      }
      if (!ranges.length) continue;
      const frag = doc.createDocumentFragment();
      let pos = 0;
      for (const [start, end] of ranges) {
        if (start > pos) frag.appendChild(doc.createTextNode(text.slice(pos, start)));
        const mark = doc.createElement('mark');
        mark.className = 'chat-find-hit';
        mark.textContent = text.slice(start, end);
        frag.appendChild(mark);
        marks.push(mark);
        pos = end;
      }
      if (pos < text.length) frag.appendChild(doc.createTextNode(text.slice(pos)));
      if (node.parentNode) node.parentNode.replaceChild(frag, node);
    }
    return marks;
  }

  function openAncestorFolds(mark, stream) {
    let cur = mark;
    while (cur && cur !== stream) {
      const parent = cur.parentElement;
      if (parent && parent.tagName === 'DETAILS' && cur.tagName !== 'SUMMARY') {
        parent.open = true;
      }
      cur = parent;
    }
  }

  function activateChatMatch(ctx, stream, index, reveal) {
    const { ui } = ctx;
    const marks = Array.isArray(ui.chatSearchMarks) ? ui.chatSearchMarks : [];
    const prev = ui.chatSearchIndex >= 0 ? marks[ui.chatSearchIndex] : null;
    if (prev && prev.classList) prev.classList.remove('is-active');
    if (!marks.length) {
      ui.chatSearchIndex = -1;
      setStatus(ctx, 'No matches', false);
      return false;
    }
    const nextIdx = ((index % marks.length) + marks.length) % marks.length;
    ui.chatSearchIndex = nextIdx;
    const active = marks[nextIdx];
    active.classList.add('is-active');
    if (reveal) {
      openAncestorFolds(active, stream);
      if (typeof active.scrollIntoView === 'function') active.scrollIntoView({ block: 'center' });
    }
    const status = formatFindStatus({ resultIndex: nextIdx, resultCount: marks.length });
    setStatus(ctx, status.text, status.isErr);
    return true;
  }

  function rebuildChatMarks(ctx, stream, query) {
    clearChatMarks(stream);
    const re = buildSearchRegex(query, ctx.ui.searchCase, ctx.ui.searchRegex);
    const marks = markChatStream(stream, re);
    ctx.ui.chatSearchMarks = marks;
    return marks;
  }

  function runChatSearch(ctx, dir, incremental) {
    const { ui, state } = ctx;
    const info = chatInfoOf(ctx, ui.searchSessionId || state.activeId);
    const stream = info ? info.stream : null;
    if (!stream || !ui.searchQuery) {
      if (stream) clearChatMarks(stream);
      ui.chatSearchMarks = [];
      ui.chatSearchIndex = -1;
      setStatus(ctx, '', false);
      syncOlderBtn(ctx);
      return false;
    }
    if (ui.searchRegex && !isValidRegex(ui.searchQuery)) {
      ui.searchInvalidRegex = true;
      clearChatMarks(stream);
      ui.chatSearchMarks = [];
      ui.chatSearchIndex = -1;
      setStatus(ctx, 'Invalid regex', true);
      syncOlderBtn(ctx);
      return false;
    }
    const existing = Array.isArray(ui.chatSearchMarks) ? ui.chatSearchMarks : [];
    const canStep = !incremental && existing.length > 0 && existing[0] && existing[0].isConnected;
    if (canStep) {
      const base = ui.chatSearchIndex >= 0 ? ui.chatSearchIndex : (dir === 'prev' ? 0 : -1);
      const found = activateChatMatch(ctx, stream, base + (dir === 'prev' ? -1 : 1), true);
      syncOlderBtn(ctx);
      return found;
    }
    const marks = rebuildChatMarks(ctx, stream, ui.searchQuery);
    const target = dir === 'prev' && !incremental ? marks.length - 1 : 0;
    ui.chatSearchIndex = -1;
    const found = activateChatMatch(ctx, stream, target, true);
    syncOlderBtn(ctx);
    return found;
  }

  function onChatRender(ctx, entry) {
    const { ui } = ctx;
    if (!ui.searchOpen || ui.searchMode !== 'chat' || !entry || ui.searchSessionId !== entry.id) return;
    if (ui.chatSearchOlderActive || !ui.searchQuery || ui.searchInvalidRegex) {
      syncOlderBtn(ctx);
      return;
    }
    const info = chatInfoOf(ctx, entry.id);
    if (!info || !info.stream) {
      syncOlderBtn(ctx);
      return;
    }
    const prevIdx = ui.chatSearchIndex >= 0 ? ui.chatSearchIndex : 0;
    const marks = rebuildChatMarks(ctx, info.stream, ui.searchQuery);
    ui.chatSearchIndex = -1;
    activateChatMatch(ctx, info.stream, marks.length ? Math.min(prevIdx, marks.length - 1) : 0, false);
    syncOlderBtn(ctx);
  }

  async function searchOlderMessages(ctx) {
    const { ui, state, actions } = ctx;
    if (!ui.searchOpen || ui.searchMode !== 'chat' || ui.chatSearchOlderActive) return;
    if (!ui.searchQuery || ui.searchInvalidRegex) return;
    if (typeof actions.loadOlderChatPage !== 'function') return;
    const targetId = ui.searchSessionId || state.activeId;
    const startInfo = chatInfoOf(ctx, targetId);
    if (!startInfo || !startInfo.hasMore) {
      syncOlderBtn(ctx);
      return;
    }
    const token = (ui.chatSearchSeq = (ui.chatSearchSeq || 0) + 1);
    const prevCount = Array.isArray(ui.chatSearchMarks) ? ui.chatSearchMarks.length : 0;
    ui.chatSearchOlderActive = true;
    syncOlderBtn(ctx);
    let stoppedWithError = false;
    let foundNew = false;
    try {
      while (token === ui.chatSearchSeq && ui.searchOpen && ui.searchMode === 'chat' && ui.searchSessionId === targetId) {
        const info = chatInfoOf(ctx, targetId);
        if (!info || !info.hasMore) break;
        const prevBefore = info.beforeCursor;
        const result = await actions.loadOlderChatPage(targetId);
        if (token !== ui.chatSearchSeq || !ui.searchOpen || ui.searchMode !== 'chat' || ui.searchSessionId !== targetId) break;
        if (!result || result.error) {
          stoppedWithError = true;
          setStatus(ctx, 'Could not load older messages', true);
          break;
        }
        const nextInfo = chatInfoOf(ctx, targetId);
        if (!nextInfo || !nextInfo.stream) break;
        if (result.reset) {
          const marks = rebuildChatMarks(ctx, nextInfo.stream, ui.searchQuery);
          ui.chatSearchIndex = -1;
          activateChatMatch(ctx, nextInfo.stream, 0, marks.length > 0);
          foundNew = true;
          break;
        }
        const marks = rebuildChatMarks(ctx, nextInfo.stream, ui.searchQuery);
        if (marks.length > prevCount) {
          ui.chatSearchIndex = -1;
          activateChatMatch(ctx, nextInfo.stream, 0, true);
          foundNew = true;
          break;
        }
        if (!result.loaded || (result.hasMore && result.beforeCursor === prevBefore)) break;
      }
      if (!stoppedWithError && !foundNew && token === ui.chatSearchSeq && ui.searchOpen && ui.searchMode === 'chat' && ui.searchSessionId === targetId) {
        const endInfo = chatInfoOf(ctx, targetId);
        if (endInfo && endInfo.stream) {
          ui.chatSearchIndex = -1;
          activateChatMatch(ctx, endInfo.stream, 0, false);
        }
      }
    } finally {
      if (token === ui.chatSearchSeq) {
        ui.chatSearchOlderActive = false;
        syncOlderBtn(ctx);
      }
    }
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
    if (entry && entry.adapter) {
      entry.adapter.clearSearch();
    }
  }

  function runSearch(ctx, dir, incremental) {
    const { ui } = ctx;
    cancelChatOlder(ui);
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    const query = clampQuery(ui.searchQuery);
    ui.searchQuery = query;
    ui.searchInvalidRegex = false;
    ui.searchResultReceived = false;
    if (ui.searchMode === 'chat' || isChatEntry(ctx, entry)) {
      return runChatSearch(ctx, dir, incremental);
    }
    const adapter = activeAdapter(ctx);
    if (!adapter || !query) {
      if (adapter) adapter.clearSearch();
      setStatus(ctx, '', false);
      return false;
    }
    if (ui.searchRegex && !isValidRegex(query)) {
      ui.searchInvalidRegex = true;
      adapter.clearSearch();
      setStatus(ctx, 'Invalid regex', true);
      return false;
    }
    const opts = searchOpts(ui, dir === 'next' && Boolean(incremental));
    const found = dir === 'prev'
      ? adapter.findPrevious(query, opts)
      : adapter.findNext(query, opts);
    if (!ui.searchResultReceived) {
      setStatus(ctx, found ? '' : 'No matches', false);
    }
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
    const prevMode = ui.searchMode;
    cancelChatOlder(ui);
    disposeResultsSub(ui);
    if (!ui.searchOpen && els.findBar.hidden) return;
    ui.searchOpen = false;
    ui.searchInvalidRegex = false;
    ui.searchResultReceived = false;
    ui.searchMode = null;
    ui.chatSearchMarks = [];
    ui.chatSearchIndex = -1;
    window.DASH_TERM_UPLOAD.syncUpload(ctx);
    ui.searchSessionId = null;
    els.findBar.hidden = true;
    setStatus(ctx, '', false);
    if (prevMode === 'chat') clearChatMarksById(ctx, prevId || state.activeId);
    else clearAdapterById(ctx, prevId || state.activeId);
    syncOlderBtn(ctx);
    syncFindUi(ctx);
    if (!restoreFocus) return;
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    if (entry && entry.adapter && window.DASH_TERM_UI.shouldFocusTerminal(ctx)) actions.focusEntry(entry);
    else actions.focusQuiet(els.btnFind);
  }

  function syncFindUi(ctx) {
    const { els, state, ui } = ctx;
    const termUi = window.DASH_TERM_UI;
    const session = termUi.activeSessionOf(state);
    const entry = termUi.activeEntryOf(state);
    const canFind = Boolean(state.unlocked && session && entry && !ui.historyOpen);
    const mode = isChatEntry(ctx, entry) ? 'chat' : 'terminal';
    if (ui.searchOpen && (!canFind || entry.id !== ui.searchSessionId || (ui.searchMode && ui.searchMode !== mode))) {
      closeSearch(ctx, false);
      return;
    }
    els.btnFind.disabled = !canFind;
    els.btnFind.classList.toggle('on', ui.searchOpen);
    els.btnFind.setAttribute('aria-expanded', String(ui.searchOpen));
    syncOptButtons(ctx);
    syncOlderBtn(ctx);
  }

  function openSearch(ctx, opts) {
    const { els, state, ui, actions } = ctx;
    const termUi = window.DASH_TERM_UI;
    const entry = termUi.activeEntryOf(state);
    if (!state.unlocked || !termUi.activeSessionOf(state) || !entry || termUi.isInputBlocked(ctx)) return;
    termUi.clearEntryTouchSelection(entry);
    if (els.sendkeyMenu.open) termUi.setSendkeyOpen(els, false);
    if (typeof actions.closeMenus === 'function') actions.closeMenus();
    window.DASH_TERM_TOUCHBAR.clearAllModifiers(ctx);
    const mode = isChatEntry(ctx, entry) ? 'chat' : 'terminal';
    ui.searchOpen = true;
    ui.searchMode = mode;
    ui.chatSearchMarks = [];
    ui.chatSearchIndex = -1;
    window.DASH_TERM_UPLOAD.syncUpload(ctx);
    ui.searchSessionId = entry.id;
    if (mode === 'terminal') bindResultsSub(ctx, entry);
    else disposeResultsSub(ui);
    els.findBar.hidden = false;
    els.findInput.value = ui.searchQuery;
    syncFindUi(ctx);
    const skipInitialSearch = Boolean(opts && opts.skipInitialSearch);
    if (mode === 'chat' && ui.searchQuery && !skipInitialSearch) runSearch(ctx, 'next', true);
    actions.focusQuiet(els.findInput);
    if (els.findInput.value && typeof els.findInput.select === 'function') els.findInput.select();
  }

  function handleShortcut(ctx, ev) {
    const isMac = isMacPlatform(window);
    const dir = findNextPrevDir(ev, isMac);
    if (dir) {
      if (window.DASH_TERM_UI.isInputBlocked(ctx)) return false;
      const active = document.activeElement;
      const inPane = Boolean(active && ctx.els.paneHost.contains(active));
      const inFind = Boolean(active && ctx.els.findBar.contains(active));
      if (!inPane && !inFind) return false;
      const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
      if (!ctx.state.unlocked || !entry || (!entry.adapter && !isChatEntry(ctx, entry))) return false;
      ev.preventDefault();
      ev.stopPropagation();
      if (!ctx.ui.searchOpen) openSearch(ctx, { skipInitialSearch: Boolean(ctx.ui.searchQuery) });
      if (ctx.ui.searchOpen && ctx.ui.searchQuery) runSearch(ctx, dir, false);
      return true;
    }
    if (!isFindShortcut(ev, isMac)) return false;
    if (window.DASH_TERM_UI.isInputBlocked(ctx)) return false;
    const active = document.activeElement;
    const inPane = Boolean(active && ctx.els.paneHost.contains(active));
    const inFind = Boolean(active && ctx.els.findBar.contains(active));
    if (!inPane && !inFind) return false;
    const entry = window.DASH_TERM_UI.activeEntryOf(ctx.state);
    if (!ctx.state.unlocked || !entry || (!entry.adapter && !isChatEntry(ctx, entry))) return false;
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
    if (els.btnFindOlder) {
      els.btnFindOlder.addEventListener('click', () => searchOlderMessages(ctx));
    }
  }

  window.DASH_TERM_FIND = Object.freeze({
    isMacPlatform,
    findNextPrevDir,
    formatFindStatus,
    syncFindUi,
    onChatRender,
    openSearch,
    handleShortcut,
    handleEscape,
    wireFindEvents,
  });
})();
