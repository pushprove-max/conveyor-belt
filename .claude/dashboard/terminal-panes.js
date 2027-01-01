// SPDX-License-Identifier: Apache-2.0
// Pane DOM creation, xterm.js adapter mount/bind/dispose, visibility checks,
// and fit/resize orchestration for the standalone /terminal page.
(() => {
  'use strict';

  function createTermPanes(deps) {
    const { els, state, counts, actions } = deps;

    function isEntryVisible(entry) {
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      if (state.splitIds) return state.splitZoomId ? entry.id === state.splitZoomId : state.splitIds.includes(entry.id);
      return entry.id === state.activeId;
    }

    function fitAndResize(entry) {
      if (!entry || !entry.adapter || !isEntryVisible(entry) || (entry.pane && entry.pane.hidden)) return;
      const termChat = actions.getTermChat && actions.getTermChat();
      if (termChat && termChat.isChatOpen(entry)) return;
      if (window.DASH_TERM_UI.isHiddenViewport(window.innerWidth, window.innerHeight)) return;
      const termUi = actions.getTermUi && actions.getTermUi();
      const kbdOpen = Boolean(termUi && termUi.isKeyboardOpen());
      if (!window.DASH_TERM_WS.canSendResize(entry, document)) {
        if (entry.passive && kbdOpen) window.DASH_TERM_VIEWPORT.syncEntryCursor(entry, true, window);
        return;
      }
      counts.fits += 1;
      const dims = entry.adapter.fit();
      if (!dims || !dims.cols || !dims.rows) return;
      const clamped = window.DASH_TERM_WS.clampWsDims(dims.cols, dims.rows);
      if (!clamped) return;
      entry.cols = entry.fitCols = clamped.cols;
      entry.rows = clamped.rows;
      if (!entry.lastResize || entry.lastResize.cols !== entry.cols || entry.lastResize.rows !== entry.rows) {
        const resize = { type: 'resize', cols: entry.cols, rows: entry.rows };
        if (window.DASH_TERM_WS.sendWsJson(entry, resize)) {
          entry.lastResize = resize;
          counts.resizes += 1;
        }
      }
      actions.updatePaneHead(entry);
      const termChrome = actions.getTermChrome();
      if (entry.id === state.activeId && termChrome) termChrome.renderStatusBar();
      if (kbdOpen) window.DASH_TERM_VIEWPORT.syncEntryCursor(entry, true, window);
    }

    function fitVisibleEntries() {
      const ids = state.splitIds
        ? (state.splitZoomId ? [state.splitZoomId] : state.splitIds)
        : (state.activeId ? [state.activeId] : []);
      for (const id of ids) fitAndResize(state.tabs.get(id));
    }

    function ensurePaneEntry(session) {
      let entry = state.tabs.get(session.id);
      if (entry) return entry;
      const pane = document.createElement('section');
      pane.className = 'pane';
      pane.dataset.sessionId = session.id;
      pane.hidden = true;
      const head = document.createElement('div');
      head.className = 'pane-head';
      const headLeft = document.createElement('span');
      const headRight = document.createElement('span');
      headRight.className = 'pane-status';
      head.append(headLeft, headRight);
      const canvas = document.createElement('div');
      canvas.className = 'gcanvas';
      pane.append(head, canvas);
      pane.addEventListener('pointerdown', (ev) => {
        if (window.DASH_TERM_UI?.isBrowserTarget?.(ev.target)) return;
        actions.focusSplitPane(session.id);
      });
      pane.addEventListener('click', (ev) => {
        if (window.DASH_TERM_UI?.isBrowserTarget?.(ev.target)) return;
        actions.focusSplitPane(session.id);
      });
      pane.addEventListener('focusin', (ev) => {
        if (ev.target && ev.target.closest && ev.target.closest('.pane-acts')) return;
        if (window.DASH_TERM_UI?.isBrowserTarget?.(ev.target)) return;
        actions.focusSplitPane(session.id);
      });
      els.paneHost.appendChild(pane);
      entry = {
        id: session.id, pane, headLeft, headRight, canvas,
        adapter: null, mountPromise: null, connectPromise: null, disposed: false,
        ws: null, status: 'idle', errorMessage: '', cols: 80, rows: 24, inputUnsub: null, replyUnsub: null, titleUnsub: null, progress: null, progressUnsub: null, programStatusUnsub: null, blurUnsub: null,
        cursorUnsub: null, scrollUnsub: null, latestUnsub: null, onUserKey: null,
        followPaused: false, copyMode: false, expectedScrollTop: null, expectedScrollLeft: null, programmaticTermScroll: false,
        exitOutputLoaded: false, hasOutput: false, exitStatus: null, programStatus: null, programDoneAt: '', programWaitAt: '', liveTitle: '', connectSeq: 0, reconnectAttempts: 0, reconnectTimer: null,
        lastCloseCode: null, probeTimer: null, passive: null, fitCols: null,
        pendingAckBytes: 0, ackTimer: null, viewMode: 'terminal', chat: null, page: null, browser: null, paneToggle: null,
      };
      canvas.addEventListener('scroll', () => {
        const termUi = actions.getTermUi && actions.getTermUi();
        window.DASH_TERM_VIEWPORT.handleCanvasScroll(entry, Boolean(termUi && termUi.isKeyboardOpen()));
      });
      state.tabs.set(session.id, entry);
      const termPage = actions.getTermPage && actions.getTermPage();
      if (termPage) termPage.initEntry(entry);
      const termChat = actions.getTermChat && actions.getTermChat();
      if (termChat) termChat.initEntry(entry, session);
      const termBrowser = actions.getTermBrowser && actions.getTermBrowser();
      if (termBrowser) termBrowser.initEntry(entry, session);
      const termSplit = actions.getTermSplit();
      if (termSplit) termSplit.ensurePaneControls(entry);
      actions.updatePaneHead(entry);
      return entry;
    }

    function bindMountedAdapter(entry, adapter, dims) {
      const termChrome = actions.getTermChrome();
      const termChat = actions.getTermChat && actions.getTermChat();
      entry.adapter = adapter;
      if (typeof adapter.setVisible === 'function') adapter.setVisible(isEntryVisible(entry));
      if (termChat && typeof adapter.setSurfaceHidden === 'function') adapter.setSurfaceHidden(termChat.isChatOpen(entry));
      entry.cols = dims.cols;
      entry.rows = dims.rows;
      entry.inputUnsub = adapter.onUserInput((data) => {
        if (entry.id !== state.activeId) return;
        const termUi = actions.getTermUi();
        const out = termUi ? termUi.applyCtrlModifier(data) : data;
        window.DASH_TERM_WS.sendWsJson(entry, { type: 'userInput', data: out });
      });
      entry.replyUnsub = adapter.onTermReply((data) => (
        window.DASH_TERM_WS.sendWsBinary(entry, new window.TextEncoder().encode(data))
      ));
      entry.progressUnsub = adapter.onProgressChange((p) => termChrome.setEntryProgress(entry, p));
      entry.programStatusUnsub = termChrome.bindProgramStatus(entry, adapter);
      entry.titleUnsub = typeof adapter.onTitleChange === 'function' ? adapter.onTitleChange((t) => termChrome.setEntryTitle(entry, t)) : null;
      entry.blurUnsub = typeof adapter.onBlur === 'function' ? adapter.onBlur(() => {
        const termUi = actions.getTermUi();
        if (termUi) termUi.handleTextareaBlur(entry.id);
      }) : null;
      entry.cursorUnsub = typeof adapter.onCursorChange === 'function' ? adapter.onCursorChange(() => {
        const termUi = actions.getTermUi();
        if (termUi && termUi.isKeyboardOpen() && isEntryVisible(entry)) {
          window.DASH_TERM_VIEWPORT.syncEntryCursor(entry, true, window);
        }
      }) : null;
      entry.scrollUnsub = typeof adapter.onScroll === 'function' ? adapter.onScroll(() => {
        const termUi = actions.getTermUi();
        window.DASH_TERM_VIEWPORT.handleTermScroll(entry, Boolean(termUi && termUi.isKeyboardOpen()));
      }) : null;
      entry.latestUnsub = typeof adapter.onLatest === 'function' ? adapter.onLatest(() => {
        const termUi = actions.getTermUi();
        window.DASH_TERM_VIEWPORT.resumeCursorFollow(entry, Boolean(termUi && termUi.isKeyboardOpen()), window);
      }) : null;
      entry.onUserKey = () => {
        const termUi = actions.getTermUi();
        if (!termUi || !termUi.isKeyboardOpen()) return;
        window.DASH_TERM_VIEWPORT.resumeCursorFollow(entry, true, window);
      };
      termChrome.syncAdapterTheme(entry);
    }

    function safeDisposeAdapter(adapter) {
      if (!adapter) return;
      try { adapter.dispose(); } catch { /* disposing failed or superseded adapter */ }
    }

    function isEntryCurrent(entry) {
      return state.unlocked && !state.unloading && !entry.disposed && state.tabs.get(entry.id) === entry;
    }

    function isEntryWritable(entry) {
      const session = state.sessions.find((s) => s.id === entry.id);
      return Boolean(
        isEntryCurrent(entry)
        && entry.status === 'connected'
        && window.DASH_TERM_UI.isEntryConnected(entry)
        && session && !session.dead,
      );
    }

    function startMount(entry) {
      entry.errorMessage = '';
      if (!window.CT_TERM || typeof window.CT_TERM.createTermAdapter !== 'function') {
        actions.setEntryError(entry, 'Terminal adapter failed to load.');
        return Promise.resolve(false);
      }
      const termChrome = actions.getTermChrome();
      const termUi = actions.getTermUi();
      const session = state.sessions.find((s) => s.id === entry.id);
      const adapter = window.CT_TERM.createTermAdapter({
        win: window,
        doc: document,
        sessionId: entry.id,
        sessionHost: session && session.host,
        canWrite: () => isEntryWritable(entry),
        onMouseScrollUp: () => {
          if (entry.id !== state.activeId || entry.copyMode || !isEntryWritable(entry)) return;
          window.DASH_TERM_WS.sendWsJson(entry, { type: 'copyModeTrack' });
        },
        onExitCopyMode: () => {
          if (!isEntryWritable(entry)) return;
          window.DASH_TERM_WS.sendWsJson(entry, { type: 'exitCopyMode' });
        },
        onPasteShortcut: (ev) => termUi.handlePasteShortcut(ev),
        onCopySelection: (t) => window.DASH_TERM_PASTE.writeClipboardText(t),
        isCurrent: () => isEntryCurrent(entry),
        onFontChange: () => fitAndResize(entry),
        onNotice: (text, sticky) => {
          if (!state.unlocked || state.unloading || entry.disposed || window.DASH_TERM_UI.activeEntryOf(state) !== entry) return;
          actions.showNotice(text, null, Boolean(sticky));
        },
      });
      const promise = (async () => {
        let dims;
        try {
          const isPassive = window.DASH_TERM_WS.initEntryPassive(actions.getWsCtx(), entry);
          const termChat = actions.getTermChat && actions.getTermChat();
          dims = await adapter.mount(entry.canvas, {
            ...(isPassive ? { cols: entry.cols, rows: entry.rows } : {}),
            webgl: !window.DASH_TERM_UI.isCoarsePointer(window),
            visible: isEntryVisible(entry),
            surfaceHidden: Boolean(termChat && termChat.isChatOpen(entry)),
            terminalOptions: termChrome.mountOptions(entry),
            inputMode: termUi.desiredInputMode(entry.id),
          });
        } catch (err) {
          safeDisposeAdapter(adapter);
          if (entry.disposed) return false;
          actions.setEntryError(entry, err && err.message ? err.message : 'Could not start terminal renderer.');
          return false;
        } finally {
          if (entry.mountPromise === promise) entry.mountPromise = null;
        }
        if (entry.disposed || state.tabs.get(entry.id) !== entry) {
          safeDisposeAdapter(adapter);
          return false;
        }
        bindMountedAdapter(entry, adapter, dims);
        return true;
      })();
      entry.mountPromise = promise;
      return promise;
    }

    function ensureMounted(entry) {
      if (entry.disposed) return Promise.resolve(false);
      if (entry.adapter) return Promise.resolve(true);
      if (entry.mountPromise) return entry.mountPromise;
      return startMount(entry);
    }

    function disposeEntry(entry) {
      const termPage = actions.getTermPage && actions.getTermPage();
      if (termPage) termPage.disposeEntry(entry);
      const termBrowser = actions.getTermBrowser && actions.getTermBrowser();
      if (termBrowser) termBrowser.disposeEntry(entry);
      const termChat = actions.getTermChat && actions.getTermChat();
      if (termChat) termChat.disposeEntry(entry);
      Object.assign(entry, { disposed: true, pendingUpload: null });
      window.DASH_TERM_WS.clearReconnectTimer(entry);
      entry.connectSeq += 1;
      entry.mountPromise = null;
      entry.connectPromise = null;
      window.DASH_TERM_WS.closeEntryWs(entry);
      if (entry.inputUnsub) entry.inputUnsub();
      entry.inputUnsub = null;
      if (entry.replyUnsub) entry.replyUnsub();
      entry.replyUnsub = null;
      if (entry.progressUnsub) entry.progressUnsub();
      entry.progressUnsub = null;
      if (entry.programStatusUnsub) entry.programStatusUnsub();
      entry.programStatusUnsub = null;
      if (entry.titleUnsub) entry.titleUnsub();
      entry.titleUnsub = null;
      if (entry.blurUnsub) entry.blurUnsub();
      entry.blurUnsub = null;
      if (entry.cursorUnsub) entry.cursorUnsub();
      entry.cursorUnsub = null;
      if (entry.scrollUnsub) entry.scrollUnsub();
      entry.scrollUnsub = null;
      if (entry.latestUnsub) entry.latestUnsub();
      entry.latestUnsub = null;
      entry.onUserKey = null;
      const adapter = entry.adapter;
      entry.adapter = null;
      safeDisposeAdapter(adapter);
      if (entry.pane && entry.pane.parentNode) entry.pane.parentNode.removeChild(entry.pane);
    }

    return {
      isEntryVisible,
      fitAndResize,
      fitVisibleEntries,
      ensurePaneEntry,
      ensureMounted,
      disposeEntry,
    };
  }

  window.DASH_TERM_PANES = Object.freeze({ createTermPanes });
})();
