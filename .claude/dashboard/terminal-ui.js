// SPDX-License-Identifier: Apache-2.0
// Pure rules and UI controllers for /terminal (#3709): searchable plain-text History overlay
// with alternate_on notice, Send key chord menu, multiline paste preview modal, Disconnected /
// Take control banners, and Disconnect vs End session confirmation modal.
(() => {
  'use strict';

  const HISTORY_DEFAULT_LINES = 2000;
  const HISTORY_MAX_LINES = 10000;
  const SPLIT_MIN_WIDTH = 1100;
  const PHONE_MAX_WIDTH = 700;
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
  const TOUCH_KEYS = Object.freeze([
    Object.freeze({ id: 'Esc', label: 'Esc', bytes: '\x1b' }),
    Object.freeze({ id: 'Ctrl', label: 'Ctrl', bytes: null }),
    Object.freeze({ id: 'Tab', label: 'Tab', bytes: '\t' }),
    Object.freeze({ id: 'Up', label: '↑', bytes: '\x1b[A' }),
    Object.freeze({ id: 'Down', label: '↓', bytes: '\x1b[B' }),
    Object.freeze({ id: 'Left', label: '←', bytes: '\x1b[D' }),
    Object.freeze({ id: 'Right', label: '→', bytes: '\x1b[C' }),
    Object.freeze({ id: 'Paste', label: 'Paste', bytes: null }),
  ]);
  const TOUCH_KEY_MAP = Object.freeze(
    Object.fromEntries(TOUCH_KEYS.filter((k) => k.bytes !== null).map((k) => [k.id, k.bytes])),
  );
  const CTRL_SPECIAL_MAP = Object.freeze({
    '@': '\x00',
    ' ': '\x00',
    '[': '\x1b',
    '\\': '\x1c',
    ']': '\x1d',
    '^': '\x1e',
    '_': '\x1f',
    '?': '\x7f',
  });
  const CLI_OPTIONS = Object.freeze([
    Object.freeze({ value: 'shell-local', label: 'Login shell' }),
    Object.freeze({ value: 'claude', label: 'Claude Code' }),
    Object.freeze({ value: 'codex', label: 'Codex' }),
    Object.freeze({ value: 'opencode', label: 'OpenCode' }),
    Object.freeze({ value: 'antigravity', label: 'Antigravity' }),
  ]);
  const CLI_LABELS = Object.freeze(
    Object.fromEntries(CLI_OPTIONS.map((item) => [item.value, item.label])),
  );

  function sessionCliLabel(session) {
    if (!session) return CLI_LABELS['shell-local'];
    const cli = typeof session.cli === 'string' ? session.cli.trim() : '';
    const cliKey = cli.toLowerCase();
    if (cli && Object.prototype.hasOwnProperty.call(CLI_LABELS, cliKey)) return CLI_LABELS[cliKey];
    if (cli) return cli;
    const kind = typeof session.kind === 'string' ? session.kind.trim() : '';
    const kindKey = kind.toLowerCase();
    if (kind && Object.prototype.hasOwnProperty.call(CLI_LABELS, kindKey)) return CLI_LABELS[kindKey];
    return kind || CLI_LABELS['shell-local'];
  }

  function controlBytesForKey(label) {
    if (typeof label !== 'string' || !Object.prototype.hasOwnProperty.call(SEND_KEY_MAP, label)) {
      return null;
    }
    return SEND_KEY_MAP[label];
  }

  function touchBytesForKey(id) {
    if (typeof id !== 'string' || !Object.prototype.hasOwnProperty.call(TOUCH_KEY_MAP, id)) {
      return null;
    }
    return TOUCH_KEY_MAP[id];
  }

  function ctrlByteForChar(ch) {
    if (typeof ch !== 'string' || ch.length !== 1) return null;
    if (Object.prototype.hasOwnProperty.call(CTRL_SPECIAL_MAP, ch)) return CTRL_SPECIAL_MAP[ch];
    const code = ch.toUpperCase().charCodeAt(0);
    if (code >= 65 && code <= 90) return String.fromCharCode(code & 0x1f);
    return null;
  }

  function isSplitViewport(width) {
    return Number(width) >= SPLIT_MIN_WIDTH;
  }

  function isPhoneViewport(width) {
    return Number(width) <= PHONE_MAX_WIDTH;
  }

  function pickSplitPair(sessions, activeId) {
    if (!Array.isArray(sessions) || sessions.length < 2) return null;
    const ids = new Set(sessions.map((s) => s.id));
    const first = activeId && ids.has(activeId) ? activeId : sessions[0].id;
    const secondObj = sessions.find((s) => s.id !== first);
    return secondObj ? [first, secondObj.id] : null;
  }

  function collectUiEls(byId) {
    return {
      btnSplit: byId('btn-split'),
      srailBackdrop: byId('srail-backdrop'),
      touchBar: byId('touch-bar'),
      btnHistory: byId('btn-history'),
      sendkeyMenu: byId('sendkey-menu'),
      sendkeySummary: byId('sendkey-summary'),
      sendkeyList: byId('sendkey-list'),
      bannerDisc: byId('banner-disc'),
      btnReconnect: byId('btn-reconnect'),
      btnUnlockReconnect: byId('btn-unlock-reconnect'),
      bannerTakeover: byId('banner-takeover'),
      btnTakeControl: byId('btn-take-control'),
      historyOv: byId('history-ov'),
      historyTitle: byId('history-title'),
      historySearch: byId('history-search'),
      btnHistoryMore: byId('btn-history-more'),
      btnHistoryClose: byId('btn-history-close'),
      historyNote: byId('history-note'),
      historyError: byId('history-error'),
      historyBody: byId('history-body'),
      btnSbarDisconnect: byId('btn-sbar-disconnect'),
      btnSbarEnd: byId('btn-sbar-end'),
      modalEnd: byId('modal-end'),
      endTitle: byId('end-title'),
      endClose: byId('end-close'),
      endDisconnect: byId('end-disconnect'),
      endCancel: byId('end-cancel'),
      endConfirm: byId('end-confirm'),
      endError: byId('end-error'),
      modalPaste: byId('modal-paste'),
      pasteTitle: byId('paste-title'),
      pasteClose: byId('paste-close'),
      pastePreview: byId('paste-preview'),
      pasteCancel: byId('paste-cancel'),
      pasteSubmit: byId('paste-submit'),
    };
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

  function isPulseSheetOpen(ctx) {
    return Boolean(ctx.actions.isPulseSheetOpen && ctx.actions.isPulseSheetOpen());
  }

  function isInputBlocked(ctx) {
    return Boolean(ctx.state.openModal) || ctx.ui.historyOpen || isPulseSheetOpen(ctx);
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

  function setCtrlArmed(ctx, on) {
    const next = Boolean(on);
    if (ctx.ui.ctrlArmed === next) return;
    ctx.ui.ctrlArmed = next;
    syncTouchBar(ctx);
  }

  function syncTouchBar(ctx) {
    const { els, state, ui } = ctx;
    const connected = isEntryConnected(activeEntryOf(state));
    const enabled = connected && !state.openModal && !isPulseSheetOpen(ctx);
    if (!enabled && ui.ctrlArmed) ui.ctrlArmed = false;
    for (const btn of els.touchBar.querySelectorAll('.touch-key')) {
      btn.disabled = !enabled;
      if (btn.dataset.touchKey === 'Ctrl') {
        btn.classList.toggle('on', ui.ctrlArmed);
        btn.setAttribute('aria-pressed', String(ui.ctrlArmed));
      }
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
    const splitOn = Boolean(state.splitIds);
    const canSplit = isSplitViewport(window.innerWidth) && state.unlocked && state.sessions.length >= 2;
    els.btnSplit.disabled = !(splitOn || canSplit);
    els.btnSplit.classList.toggle('on', splitOn);
    els.btnSplit.setAttribute('aria-pressed', String(splitOn));
    syncTouchBar(ctx);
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

  function openPastePreview(ctx, entry, session, info) {
    const { els, ui, actions } = ctx;
    ui.pendingPaste = { sessionId: entry.id, text: info.text };
    actions.setText(els.pasteTitle, pasteHeading(info.lineCount, sessionLabelOf(session)));
    actions.setText(els.pastePreview, info.text);
    actions.setModalState(els.modalPaste, true, els.pasteCancel);
  }

  function handlePasteEvent(ctx, ev) {
    const { state } = ctx;
    if (isInputBlocked(ctx)) return;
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
    openPastePreview(ctx, entry, session, info);
  }

  async function handleTouchPaste(ctx) {
    const { state, actions } = ctx;
    const entry = activeEntryOf(state);
    if (isInputBlocked(ctx) || !isEntryConnected(entry)) return;
    const targetId = entry.id;
    const clip = window.navigator && window.navigator.clipboard;
    if (!clip || typeof clip.readText !== 'function') {
      actions.showNotice('Clipboard read is unavailable. Paste directly into the terminal or allow clipboard access.');
      return;
    }
    let raw;
    try {
      raw = await clip.readText();
    } catch {
      actions.showNotice('Clipboard read is unavailable. Paste directly into the terminal or allow clipboard access.');
      return;
    }
    if (isInputBlocked(ctx) || state.activeId !== targetId) return;
    const liveEntry = activeEntryOf(state);
    const session = activeSessionOf(state);
    if (!session || !isEntryConnected(liveEntry)) return;
    const info = splitPasteLines(typeof raw === 'string' ? raw : '');
    if (!info.text) return;
    if (info.isMultiline) {
      openPastePreview(ctx, liveEntry, session, info);
      return;
    }
    if (liveEntry.adapter && typeof liveEntry.adapter.paste === 'function') {
      liveEntry.adapter.paste(info.text);
    }
  }

  function handleTouchKeyClick(ctx, ev) {
    const btn = ev.target && ev.target.closest ? ev.target.closest('.touch-key') : null;
    if (!btn || btn.disabled) return;
    if (ctx.state.openModal || isPulseSheetOpen(ctx)) return;
    const id = btn.dataset.touchKey;
    const entry = activeEntryOf(ctx.state);
    if (!isEntryConnected(entry)) return;
    if (id === 'Ctrl') {
      setCtrlArmed(ctx, !ctx.ui.ctrlArmed);
      ctx.actions.focusEntry(entry);
      return;
    }
    setCtrlArmed(ctx, false);
    if (id === 'Paste') {
      handleTouchPaste(ctx);
      return;
    }
    const bytes = touchBytesForKey(id);
    if (!bytes) return;
    ctx.actions.sendWsJson(entry, { type: 'userInput', data: bytes });
    ctx.actions.focusEntry(entry);
  }

  function applyCtrlModifier(ctx, data) {
    if (!ctx.ui.ctrlArmed) return data;
    setCtrlArmed(ctx, false);
    const mapped = ctrlByteForChar(data);
    return mapped !== null ? mapped : data;
  }

  function isEditableOutsidePanes(ctx, target) {
    if (!target || ctx.els.panes.contains(target)) return false;
    const tag = target.tagName ? target.tagName.toUpperCase() : '';
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || Boolean(target.isContentEditable);
  }

  function handleCtrlKeydown(ctx, ev) {
    if (!ctx.ui.ctrlArmed || isInputBlocked(ctx)) return false;
    if (ev.ctrlKey || ev.altKey || ev.metaKey) return false;
    if (isEditableOutsidePanes(ctx, ev.target)) return false;
    const mapped = ctrlByteForChar(ev.key);
    if (mapped === null) return false;
    const entry = activeEntryOf(ctx.state);
    if (!isEntryConnected(entry)) return false;
    ev.preventDefault();
    ev.stopPropagation();
    setCtrlArmed(ctx, false);
    ctx.actions.sendWsJson(entry, { type: 'userInput', data: mapped });
    return true;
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
    els.touchBar.addEventListener('click', (ev) => handleTouchKeyClick(ctx, ev));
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
        ctrlArmed: false,
      },
    };
    wireHistoryEvents(ctx);
    wireControlEvents(ctx);
    wireLifecycleEvents(ctx);
    return {
      syncToolbar: () => syncToolbar(ctx),
      syncTouchBar: () => syncTouchBar(ctx),
      closeHistory: (restoreFocus) => closeHistory(ctx, restoreFocus),
      clearModalState: (modalEl) => clearModalState(ctx, modalEl),
      handleEscape: () => handleEscape(ctx),
      isHistoryOpen: () => ctx.ui.historyOpen,
      resetCtrl: () => setCtrlArmed(ctx, false),
      applyCtrlModifier: (data) => applyCtrlModifier(ctx, data),
      handleCtrlKeydown: (ev) => handleCtrlKeydown(ctx, ev),
    };
  }

  window.DASH_TERM_UI = Object.freeze({
    SEND_KEYS,
    TOUCH_KEYS,
    CLI_OPTIONS,
    SPLIT_MIN_WIDTH,
    PHONE_MAX_WIDTH,
    HISTORY_DEFAULT_LINES,
    HISTORY_MAX_LINES,
    controlBytesForKey,
    touchBytesForKey,
    ctrlByteForChar,
    sessionCliLabel,
    isSplitViewport,
    isPhoneViewport,
    pickSplitPair,
    collectUiEls,
    splitPasteLines,
    filterHistoryLines,
    formatHistoryTitle,
    bannerKindForStatus,
    pasteHeading,
    endHeading,
    createTermUi,
  });
})();
