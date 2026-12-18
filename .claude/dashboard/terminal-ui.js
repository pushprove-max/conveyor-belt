// SPDX-License-Identifier: Apache-2.0
// Pure rules and UI controllers for /terminal (#3709): searchable plain-text History overlay
// with alternate_on notice, Send key chord menu, multiline paste preview modal, Disconnected /
// Take control banners, and Disconnect vs End session confirmation modal.
(() => {
  'use strict';

  const HISTORY_DEFAULT_LINES = 2000;
  const HISTORY_MAX_LINES = 10000;
  const SEND_KEYS = Object.freeze([
    Object.freeze({ label: 'Ctrl+W', bytes: '\x17' }),
    Object.freeze({ label: 'Ctrl+T', bytes: '\x14' }),
    Object.freeze({ label: 'Ctrl+N', bytes: '\x0e' }),
    Object.freeze({ label: 'Ctrl+C', bytes: '\x03' }),
    Object.freeze({ label: 'Ctrl+D', bytes: '\x04' }),
    Object.freeze({ label: 'Ctrl+L', bytes: '\x0c' }),
    Object.freeze({ label: 'Ctrl+Z', bytes: '\x1a' }),
    Object.freeze({ label: 'Esc', bytes: '\x1b' }),
  ]);
  const SEND_KEY_MAP = Object.freeze(
    Object.fromEntries(SEND_KEYS.map((item) => [item.label, item.bytes])),
  );

  function controlBytesForKey(label) {
    if (typeof label !== 'string' || !Object.prototype.hasOwnProperty.call(SEND_KEY_MAP, label)) {
      return null;
    }
    return SEND_KEY_MAP[label];
  }

  function splitPasteLines(text) {
    if (typeof text !== 'string' || !text) {
      return { text: '', lineCount: 0, isMultiline: false };
    }
    const isMultiline = /[\r\n]/.test(text);
    const normalized = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const parts = normalized.split('\n');
    const lineCount = parts.length > 1 && parts[parts.length - 1] === '' ? parts.length - 1 : parts.length;
    return { text, lineCount, isMultiline };
  }

  function splitLineMatches(line, lowerQuery, qLen) {
    const lower = line.toLowerCase();
    const parts = [];
    let pos = 0;
    let idx = lower.indexOf(lowerQuery, pos);
    if (idx === -1) return null;
    while (idx !== -1) {
      if (idx > pos) parts.push({ text: line.slice(pos, idx), match: false });
      parts.push({ text: line.slice(idx, idx + qLen), match: true });
      pos = idx + qLen;
      idx = lower.indexOf(lowerQuery, pos);
    }
    if (pos < line.length) parts.push({ text: line.slice(pos), match: false });
    return parts;
  }

  function filterHistoryLines(lines, query) {
    if (!Array.isArray(lines) || lines.length === 0) return [];
    const q = typeof query === 'string' ? query.trim().toLowerCase() : '';
    const out = [];
    for (const raw of lines) {
      const text = typeof raw === 'string' ? raw : String(raw);
      if (!q) {
        out.push({ text, parts: [{ text, match: false }] });
        continue;
      }
      const parts = splitLineMatches(text, q, q.length);
      if (parts) out.push({ text, parts });
    }
    return out;
  }

  function formatHistoryTitle(lineCount) {
    const n = lineCount === HISTORY_MAX_LINES ? HISTORY_MAX_LINES : HISTORY_DEFAULT_LINES;
    return `History · Last ${n.toLocaleString('en-US')} lines`;
  }

  function bannerKindForStatus(status, unlocked) {
    if (status === 'taken-over') {
      return { kind: 'takeover', showReconnect: false, showUnlock: false };
    }
    if (status === 'disconnected') {
      return { kind: 'disconnected', showReconnect: Boolean(unlocked), showUnlock: !unlocked };
    }
    return null;
  }

  function pasteHeading(lineCount, sessionLabel) {
    const unit = lineCount === 1 ? 'line' : 'lines';
    return `Send ${lineCount} ${unit} to ${sessionLabel}?`;
  }

  function endHeading(sessionLabel) {
    return `End ${sessionLabel}?`;
  }

  function renderHistoryBody(container, emptyText, lines, query) {
    container.textContent = '';
    const rows = filterHistoryLines(lines, query);
    if (rows.length === 0) {
      const msg = document.createElement('div');
      msg.className = 'history-empty';
      const trimmed = (query || '').trim();
      msg.textContent = trimmed ? `No lines match "${trimmed}".` : emptyText;
      container.appendChild(msg);
      return;
    }
    const frag = document.createDocumentFragment();
    rows.forEach((row, i) => {
      if (i > 0) frag.appendChild(document.createTextNode('\n'));
      for (const part of row.parts) {
        if (part.match) {
          const span = document.createElement('span');
          span.className = 'hl';
          span.textContent = part.text;
          frag.appendChild(span);
        } else {
          frag.appendChild(document.createTextNode(part.text));
        }
      }
    });
    container.appendChild(frag);
  }

  function activeSessionOf(state) {
    return state.sessions.find((s) => s.id === state.activeId) || null;
  }

  function activeEntryOf(state) {
    return state.activeId ? state.tabs.get(state.activeId) || null : null;
  }

  function sessionLabelOf(session) {
    return (session && (session.label || session.id)) || 'terminal';
  }

  function isEntryConnected(entry) {
    return Boolean(entry && entry.ws && entry.ws.readyState === 1);
  }

  function syncBanners(ctx) {
    const entry = activeEntryOf(ctx.state);
    const info = entry ? bannerKindForStatus(entry.status, ctx.state.unlocked) : null;
    ctx.els.bannerDisc.hidden = !(info && info.kind === 'disconnected');
    ctx.els.bannerTakeover.hidden = !(info && info.kind === 'takeover');
    if (info && info.kind === 'disconnected') {
      ctx.els.btnReconnect.hidden = !info.showReconnect;
      ctx.els.btnUnlockReconnect.hidden = !info.showUnlock;
    }
  }

  function syncToolbar(ctx) {
    const { els, state, ui } = ctx;
    const session = activeSessionOf(state);
    const entry = activeEntryOf(state);
    const hasActive = Boolean(session && entry);
    const connected = isEntryConnected(entry);
    els.btnHistory.disabled = !(state.unlocked && hasActive);
    els.btnHistory.classList.toggle('on', ui.historyOpen);
    els.btnHistory.setAttribute('aria-pressed', String(ui.historyOpen));
    els.sendkeySummary.setAttribute('aria-disabled', connected ? 'false' : 'true');
    for (const btn of els.sendkeyList.querySelectorAll('.sendkey-btn')) {
      btn.disabled = !connected;
    }
    if (!connected && els.sendkeyMenu.open) els.sendkeyMenu.open = false;
    els.btnSbarDisconnect.hidden = !(entry && entry.ws);
    els.btnSbarEnd.hidden = !hasActive;
    syncBanners(ctx);
  }

  function drawHistory(ctx, emptyOverride) {
    const { els, ui, actions } = ctx;
    actions.setText(els.historyTitle, formatHistoryTitle(ui.historyLineCount));
    const isMax = ui.historyLineCount >= HISTORY_MAX_LINES;
    els.btnHistoryMore.disabled = isMax || !ui.historyLoaded;
    actions.setText(els.btnHistoryMore, isMax ? '10,000 lines loaded' : 'Load 10,000 lines');
    const emptyMsg = typeof emptyOverride === 'string'
      ? emptyOverride
      : (ui.historyLoaded ? 'No scrollback lines recorded yet.' : 'Loading terminal history…');
    renderHistoryBody(els.historyBody, emptyMsg, ui.historyLines, els.historySearch.value);
  }

  function closeHistory(ctx, restoreFocus) {
    const { els, ui, state, actions } = ctx;
    if (!ui.historyOpen && els.historyOv.hidden) return;
    ui.historyOpen = false;
    ui.historySessionId = null;
    ui.historyLineCount = HISTORY_DEFAULT_LINES;
    ui.historyLines = [];
    ui.historyLoaded = false;
    ui.historySeq += 1;
    els.historyOv.hidden = true;
    actions.setErr(els.historyError, '');
    syncToolbar(ctx);
    if (!restoreFocus) return;
    const entry = activeEntryOf(state);
    if (entry && entry.adapter) actions.focusEntry(entry);
    else actions.focusQuiet(els.btnHistory);
  }

  async function fetchHistory(ctx, sessionId, lineCount) {
    const { els, ui, state, actions } = ctx;
    const seq = (ui.historySeq += 1);
    ui.historySessionId = sessionId;
    ui.historyLoaded = false;
    actions.setErr(els.historyError, '');
    drawHistory(ctx);
    let data;
    try {
      data = await actions.fetchJson(`/api/terms/${encodeURIComponent(sessionId)}/history?lines=${lineCount}`);
    } catch (err) {
      if (seq !== ui.historySeq || !ui.historyOpen) return;
      ui.historyLoaded = true;
      actions.setErr(els.historyError, err && err.message ? err.message : 'Could not load terminal history.');
      drawHistory(ctx, '');
      return;
    }
    if (seq !== ui.historySeq || !ui.historyOpen || state.activeId !== sessionId) return;
    ui.historyLineCount = lineCount;
    ui.historyLines = Array.isArray(data && data.lines) ? data.lines : [];
    ui.historyLoaded = true;
    els.historyNote.open = Boolean(data && data.alternateOn);
    drawHistory(ctx);
  }

  function openHistory(ctx) {
    const { els, ui, state, actions } = ctx;
    const session = activeSessionOf(state);
    if (!state.unlocked || !session) return;
    if (els.sendkeyMenu.open) els.sendkeyMenu.open = false;
    ui.historyOpen = true;
    els.historyOv.hidden = false;
    syncToolbar(ctx);
    actions.focusQuiet(els.historySearch);
    fetchHistory(ctx, session.id, HISTORY_DEFAULT_LINES);
  }

  function handleSendkeyClick(ctx, ev) {
    const btn = ev.target && ev.target.closest ? ev.target.closest('.sendkey-btn') : null;
    if (!btn || btn.disabled) return;
    const bytes = controlBytesForKey(btn.dataset.key);
    const entry = activeEntryOf(ctx.state);
    if (!bytes || !isEntryConnected(entry)) return;
    ctx.actions.sendWsJson(entry, { type: 'userInput', data: bytes });
    ctx.els.sendkeyMenu.open = false;
    ctx.actions.focusEntry(entry);
  }

  function handlePasteEvent(ctx, ev) {
    const { els, ui, state, actions } = ctx;
    if (state.openModal || ui.historyOpen) return;
    const entry = activeEntryOf(state);
    const session = activeSessionOf(state);
    if (!session || !isEntryConnected(entry)) return;
    const raw = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
      ? ev.clipboardData.getData('text/plain')
      : '';
    const info = splitPasteLines(raw);
    if (!info.isMultiline) return;
    ev.preventDefault();
    ev.stopPropagation();
    ui.pendingPaste = { sessionId: entry.id, text: info.text };
    actions.setText(els.pasteTitle, pasteHeading(info.lineCount, sessionLabelOf(session)));
    actions.setText(els.pastePreview, info.text);
    actions.setModalState(els.modalPaste, true, els.pasteCancel);
  }

  function handlePasteSubmit(ctx) {
    const { els, ui, state, actions } = ctx;
    const pending = ui.pendingPaste;
    ui.pendingPaste = null;
    actions.setModalState(els.modalPaste, false);
    if (!pending) return;
    const entry = state.tabs.get(pending.sessionId);
    if (!isEntryConnected(entry) || !entry.adapter || typeof entry.adapter.paste !== 'function') return;
    entry.adapter.paste(pending.text);
  }

  function openEndModal(ctx) {
    const { els, ui, state, actions } = ctx;
    const session = activeSessionOf(state);
    if (!session) return;
    ui.endSessionId = session.id;
    actions.setText(els.endTitle, endHeading(sessionLabelOf(session)));
    actions.setErr(els.endError, '');
    els.endConfirm.disabled = false;
    actions.setModalState(els.modalEnd, true, els.endCancel);
  }

  function handleEndDisconnect(ctx) {
    const { els, ui, state, actions } = ctx;
    const sid = ui.endSessionId;
    ui.endSessionId = null;
    actions.setModalState(els.modalEnd, false);
    const entry = sid ? state.tabs.get(sid) : activeEntryOf(state);
    if (entry) actions.disconnectEntry(entry);
  }

  async function handleEndConfirm(ctx) {
    const { els, ui, actions } = ctx;
    const sid = ui.endSessionId;
    if (!sid) return;
    actions.setErr(els.endError, '');
    els.endConfirm.disabled = true;
    try {
      await actions.postJson('/api/terms/kill', { sessionId: sid });
    } catch (err) {
      actions.setErr(els.endError, err && err.message ? err.message : 'Could not end terminal session.');
      els.endConfirm.disabled = false;
      return;
    }
    els.endConfirm.disabled = false;
    ui.endSessionId = null;
    actions.setModalState(els.modalEnd, false);
    closeHistory(ctx, false);
    actions.removeSession(sid);
  }

  function clearModalState(ctx, modalEl) {
    const { els, ui, actions } = ctx;
    if (modalEl === els.modalPaste) {
      ui.pendingPaste = null;
      actions.setText(els.pastePreview, '');
    } else if (modalEl === els.modalEnd) {
      ui.endSessionId = null;
      actions.setErr(els.endError, '');
    }
  }

  function handleEscape(ctx) {
    if (ctx.els.sendkeyMenu.open) {
      ctx.els.sendkeyMenu.open = false;
      ctx.actions.focusQuiet(ctx.els.sendkeySummary);
      return true;
    }
    if (ctx.ui.historyOpen) {
      closeHistory(ctx, true);
      return true;
    }
    return false;
  }

  function wireHistoryEvents(ctx) {
    const { els, ui } = ctx;
    els.btnHistory.addEventListener('click', () => openHistory(ctx));
    els.btnHistoryClose.addEventListener('click', () => closeHistory(ctx, true));
    els.btnHistoryMore.addEventListener('click', () => {
      if (ui.historySessionId && ui.historyLineCount < HISTORY_MAX_LINES) {
        fetchHistory(ctx, ui.historySessionId, HISTORY_MAX_LINES);
      }
    });
    els.historySearch.addEventListener('input', () => drawHistory(ctx));
  }

  function wireControlEvents(ctx) {
    const { els, state, actions } = ctx;
    els.sendkeySummary.addEventListener('click', (ev) => {
      if (!isEntryConnected(activeEntryOf(state))) {
        ev.preventDefault();
        els.sendkeyMenu.open = false;
      }
    });
    els.sendkeyList.addEventListener('click', (ev) => handleSendkeyClick(ctx, ev));
    document.addEventListener('click', (ev) => {
      if (els.sendkeyMenu.open && !els.sendkeyMenu.contains(ev.target)) els.sendkeyMenu.open = false;
    });
    els.panes.addEventListener('paste', (ev) => handlePasteEvent(ctx, ev), true);
    els.pasteClose.addEventListener('click', () => actions.setModalState(els.modalPaste, false));
    els.pasteCancel.addEventListener('click', () => actions.setModalState(els.modalPaste, false));
    els.pasteSubmit.addEventListener('click', () => handlePasteSubmit(ctx));
  }

  function wireLifecycleEvents(ctx) {
    const { els, state, actions } = ctx;
    els.btnSbarDisconnect.addEventListener('click', () => {
      const entry = activeEntryOf(state);
      if (entry) actions.disconnectEntry(entry);
    });
    els.btnSbarEnd.addEventListener('click', () => openEndModal(ctx));
    els.endClose.addEventListener('click', () => actions.setModalState(els.modalEnd, false));
    els.endCancel.addEventListener('click', () => actions.setModalState(els.modalEnd, false));
    els.endDisconnect.addEventListener('click', () => handleEndDisconnect(ctx));
    els.endConfirm.addEventListener('click', () => handleEndConfirm(ctx));
    els.btnReconnect.addEventListener('click', () => {
      const entry = activeEntryOf(state);
      if (entry) actions.connectSession(entry, { takeover: false });
    });
    els.btnUnlockReconnect.addEventListener('click', actions.openUnlockModal);
    els.btnTakeControl.addEventListener('click', () => {
      const entry = activeEntryOf(state);
      if (entry) actions.connectSession(entry, { takeover: true });
    });
  }

  function createTermUi(deps) {
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
      ui: {
        historyOpen: false,
        historySessionId: null,
        historyLineCount: HISTORY_DEFAULT_LINES,
        historyLines: [],
        historySeq: 0,
        historyLoaded: false,
        pendingPaste: null,
        endSessionId: null,
      },
    };
    wireHistoryEvents(ctx);
    wireControlEvents(ctx);
    wireLifecycleEvents(ctx);
    return {
      syncToolbar: () => syncToolbar(ctx),
      closeHistory: (restoreFocus) => closeHistory(ctx, restoreFocus),
      clearModalState: (modalEl) => clearModalState(ctx, modalEl),
      handleEscape: () => handleEscape(ctx),
      isHistoryOpen: () => ctx.ui.historyOpen,
    };
  }

  window.DASH_TERM_UI = Object.freeze({
    SEND_KEYS,
    HISTORY_DEFAULT_LINES,
    HISTORY_MAX_LINES,
    controlBytesForKey,
    splitPasteLines,
    filterHistoryLines,
    formatHistoryTitle,
    bannerKindForStatus,
    pasteHeading,
    endHeading,
    createTermUi,
  });
})();
