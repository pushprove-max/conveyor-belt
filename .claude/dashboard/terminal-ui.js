// SPDX-License-Identifier: Apache-2.0
// Pure rules and UI controllers for /terminal (#3709): searchable plain-text History overlay
// with alternate_on notice, Send key chord menu, direct multiline paste, Disconnected
// banner, and Disconnect vs End session confirmation modal.
(() => {
  'use strict';

  const HISTORY_DEFAULT_LINES = 2000;
  const HISTORY_MAX_LINES = 10000;
  const RECONNECT_BASE_MS = 1000;
  const RECONNECT_MAX_MS = 8000;
  const RECONNECT_MAX_ATTEMPTS = 5;
  const SPLIT_MIN_WIDTH = 1100;
  const RAIL_SHEET_MAX_WIDTH = 820;
  const PHONE_MAX_WIDTH = 700;
  const DESKTOP_FONT_SIZE = 15;
  const MOBILE_FONT_SIZE = 12;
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

  function reconnectDelayMs(attempt) {
    const n = Math.max(1, Math.floor(Number(attempt) || 1));
    return Math.min(RECONNECT_MAX_MS, RECONNECT_BASE_MS * (2 ** (n - 1)));
  }

  function isSplitViewport(width) {
    return Number(width) >= SPLIT_MIN_WIDTH;
  }

  function isRailSheetViewport(width) {
    return Number(width) <= RAIL_SHEET_MAX_WIDTH;
  }

  function isPhoneViewport(width) {
    return Number(width) <= PHONE_MAX_WIDTH;
  }

  function termFontSizeForWidth(width) {
    return isPhoneViewport(width) ? MOBILE_FONT_SIZE : DESKTOP_FONT_SIZE;
  }

  function buildTermTheme(bg, fg) {
    const background = typeof bg === 'string' ? bg.trim() : '';
    const foreground = typeof fg === 'string' ? fg.trim() : '';
    if (!background || !foreground) return null;
    return {
      background,
      foreground,
      cursor: foreground,
      cursorAccent: background,
      selectionBackground: foreground,
      selectionForeground: background,
    };
  }

  function readTermTheme(doc, win) {
    if (!doc || !doc.documentElement || !win || typeof win.getComputedStyle !== 'function') return null;
    const cs = win.getComputedStyle(doc.documentElement);
    if (!cs || typeof cs.getPropertyValue !== 'function') return null;
    return buildTermTheme(cs.getPropertyValue('--term-bg'), cs.getPropertyValue('--term-text'));
  }

  function readTermFontFamily(doc, win, el) {
    if (!win || typeof win.getComputedStyle !== 'function') return null;
    if (el) {
      const elCs = win.getComputedStyle(el);
      const ff = elCs && typeof elCs.fontFamily === 'string' ? elCs.fontFamily.trim() : '';
      if (ff && !ff.includes('var(')) return ff;
    }
    if (doc && doc.documentElement) {
      const rootCs = win.getComputedStyle(doc.documentElement);
      const mono = rootCs && typeof rootCs.getPropertyValue === 'function'
        ? rootCs.getPropertyValue('--mono').trim()
        : '';
      if (mono) return mono;
    }
    return null;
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
      bannerDiscText: byId('banner-disc-text'),
      btnReconnect: byId('btn-reconnect'),
      btnUnlockReconnect: byId('btn-unlock-reconnect'),
      btnBannerNew: byId('btn-banner-new'),
      btnBannerEnd: byId('btn-banner-end'),
      btnBannerClose: byId('btn-banner-close'),
      historyOv: byId('history-ov'),
      historyTitle: byId('history-title'),
      historySearch: byId('history-search'),
      btnHistoryMore: byId('btn-history-more'),
      btnHistoryClose: byId('btn-history-close'),
      historyNote: byId('history-note'),
      historyError: byId('history-error'),
      historyBody: byId('history-body'),
      btnSbarAttach: byId('btn-sbar-attach'),
      btnSbarDisconnect: byId('btn-sbar-disconnect'),
      btnSbarEnd: byId('btn-sbar-end'),
      modalEnd: byId('modal-end'),
      endTitle: byId('end-title'),
      endClose: byId('end-close'),
      endDisconnect: byId('end-disconnect'),
      endCancel: byId('end-cancel'),
      endConfirm: byId('end-confirm'),
      endError: byId('end-error'),
    };
  }

  function splitPasteLines(text) {
    if (typeof text !== 'string' || !text) {
      return { text: '', isMultiline: false };
    }
    return { text, isMultiline: /[\r\n]/.test(text) };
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

  function exitedBannerText(exitStatus) {
    return Number.isInteger(exitStatus) ? `Session exited (exit ${exitStatus}).` : 'Session exited.';
  }

  function bannerKindForStatus(status, unlocked, exitStatus, errorMessage) {
    if (status === 'disconnected') {
      return { kind: 'disconnected', showReconnect: Boolean(unlocked), showUnlock: !unlocked };
    }
    if (status === 'error') {
      return {
        kind: 'error',
        showReconnect: Boolean(unlocked),
        showUnlock: !unlocked,
        message: typeof errorMessage === 'string' && errorMessage ? errorMessage : 'Terminal connection error.',
      };
    }
    if (status === 'exited') {
      return { kind: 'exited', exitStatus: Number.isInteger(exitStatus) ? exitStatus : null };
    }
    if (status === 'ended') {
      return { kind: 'ended' };
    }
    return null;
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
    return ctx.actions.isPulseSheetOpen();
  }

  function isInputBlocked(ctx) {
    return Boolean(ctx.state.openModal) || ctx.ui.historyOpen || isPulseSheetOpen(ctx);
  }

  function effectiveBannerInfo(state, session, entry) {
    if (!entry) return null;
    if (entry.status === 'ended') return bannerKindForStatus('ended', state.unlocked);
    if (entry.status === 'exited' || (session && session.dead)) {
      const exitStatus = session && Number.isInteger(session.exitStatus)
        ? session.exitStatus
        : (Number.isInteger(entry.exitStatus) ? entry.exitStatus : null);
      return bannerKindForStatus('exited', state.unlocked, exitStatus);
    }
    return bannerKindForStatus(entry.status, state.unlocked, null, entry.errorMessage);
  }

  function syncBanners(ctx) {
    const entry = activeEntryOf(ctx.state);
    const session = activeSessionOf(ctx.state);
    const info = effectiveBannerInfo(ctx.state, session, entry);
    const wasHidden = ctx.els.bannerDisc.hidden;
    ctx.els.bannerDisc.hidden = !info;
    if (info) {
      ctx.els.bannerDisc.className = info.kind === 'ended' ? 'tbanner info' : (info.kind === 'error' ? 'tbanner bad' : 'tbanner warn');
      window.DASH_TERM_CHROME.fillBannerDiscText(ctx.els.bannerDiscText, info);
      ctx.actions.setText(ctx.els.btnReconnect, info.kind === 'error' ? 'Retry' : 'Reconnect');
      const canRetry = info.kind === 'disconnected' || info.kind === 'error';
      ctx.els.btnReconnect.hidden = !(canRetry && info.showReconnect);
      ctx.els.btnUnlockReconnect.hidden = !(canRetry && info.showUnlock);
      const canFresh = info.kind === 'exited' && ctx.actions.canStartFreshForeman(session);
      ctx.els.btnBannerNew.hidden = !canFresh;
      ctx.els.btnBannerNew.disabled = !canFresh || ctx.actions.isStartingFresh(session);
      ctx.els.btnBannerEnd.hidden = info.kind !== 'exited';
      ctx.els.btnBannerEnd.disabled = ctx.ui.killingIds.has(entry.id);
      ctx.els.btnBannerClose.hidden = info.kind !== 'ended';
    }
    if (wasHidden !== ctx.els.bannerDisc.hidden) {
      ctx.actions.fitVisibleEntries();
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
    const enabled = connected && !isInputBlocked(ctx);
    if (!enabled && ui.ctrlArmed) ui.ctrlArmed = false;
    for (const btn of els.touchBar.querySelectorAll('.touch-key')) {
      btn.disabled = !enabled;
      if (btn.dataset.touchKey === 'Ctrl') {
        btn.classList.toggle('on', ui.ctrlArmed);
        btn.setAttribute('aria-pressed', String(ui.ctrlArmed));
      }
    }
  }

  function setSendkeyOpen(els, open) {
    const next = Boolean(open);
    if (els.sendkeyMenu.open !== next) els.sendkeyMenu.open = next;
    els.sendkeySummary.setAttribute('aria-expanded', String(next));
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
    if (!connected && els.sendkeyMenu.open) setSendkeyOpen(els, false);
    const splitOn = Boolean(state.splitIds);
    const canSplit = isSplitViewport(window.innerWidth) && state.unlocked && state.sessions.length >= 2;
    els.btnSplit.disabled = !(splitOn || canSplit);
    els.btnSplit.classList.toggle('on', splitOn);
    els.btnSplit.setAttribute('aria-pressed', String(splitOn));
    syncTouchBar(ctx);
    const hasAttach = Boolean(session && entry && typeof session.attachCommand === 'string' && session.attachCommand);
    els.btnSbarAttach.hidden = !hasAttach;
    els.btnSbarDisconnect.hidden = !connected;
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
    els.historyNote.hidden = true;
    els.historyNote.open = false;
    actions.setErr(els.historyError, '');
    actions.syncPanesInert();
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
    els.historyNote.hidden = true;
    els.historyNote.open = false;
    actions.setErr(els.historyError, '');
    drawHistory(ctx);
    let data;
    try {
      data = await actions.fetchJson(`/api/terms/${encodeURIComponent(sessionId)}/history?lines=${lineCount}`);
    } catch (err) {
      if (seq !== ui.historySeq || !ui.historyOpen || state.activeId !== sessionId) return;
      ui.historyLoaded = true;
      els.historyNote.hidden = true;
      els.historyNote.open = false;
      actions.setErr(els.historyError, err && err.message ? err.message : 'Could not load terminal history.');
      drawHistory(ctx, '');
      return;
    }
    if (seq !== ui.historySeq || !ui.historyOpen || state.activeId !== sessionId) return;
    ui.historyLineCount = lineCount;
    ui.historyLines = Array.isArray(data && data.lines) ? data.lines : [];
    ui.historyLoaded = true;
    const altOn = Boolean(data && data.alternateOn);
    els.historyNote.hidden = !altOn;
    els.historyNote.open = altOn;
    drawHistory(ctx);
  }

  function openHistory(ctx) {
    const { els, ui, state, actions } = ctx;
    const session = activeSessionOf(state);
    if (!state.unlocked || !session) return;
    if (els.sendkeyMenu.open) setSendkeyOpen(els, false);
    ui.historyOpen = true;
    els.historyOv.hidden = false;
    actions.syncPanesInert();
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
    setSendkeyOpen(ctx.els, false);
    ctx.actions.focusEntry(entry);
  }

  function handlePasteEvent(ctx, ev) {
    const { state } = ctx;
    if (isInputBlocked(ctx)) return;
    const entry = activeEntryOf(state);
    const session = activeSessionOf(state);
    if (!session || !isEntryConnected(entry) || !entry.adapter) return;
    const raw = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
      ? ev.clipboardData.getData('text/plain')
      : '';
    const info = splitPasteLines(raw);
    if (!info.isMultiline) return;
    ev.preventDefault();
    ev.stopPropagation();
    entry.adapter.paste(info.text);
  }

  async function handleTouchPaste(ctx) {
    const { state, actions } = ctx;
    const entry = activeEntryOf(state);
    if (isInputBlocked(ctx) || !isEntryConnected(entry)) return;
    const targetId = entry.id;
    const clip = window.navigator && window.navigator.clipboard;
    if (!clip || typeof clip.readText !== 'function') {
      actions.showNotice('Clipboard read is unavailable. Paste directly into the terminal or allow clipboard access.', null, true);
      return;
    }
    let raw;
    try {
      raw = await clip.readText();
    } catch {
      actions.showNotice('Clipboard read is unavailable. Paste directly into the terminal or allow clipboard access.', null, true);
      return;
    }
    if (isInputBlocked(ctx) || state.activeId !== targetId) return;
    const liveEntry = activeEntryOf(state);
    const session = activeSessionOf(state);
    if (!session || !isEntryConnected(liveEntry)) return;
    if (typeof raw !== 'string' || !raw) return;
    if (liveEntry.adapter) {
      liveEntry.adapter.paste(raw);
    }
  }

  function handleTouchKeyClick(ctx, ev) {
    const btn = ev.target && ev.target.closest ? ev.target.closest('.touch-key') : null;
    if (!btn || btn.disabled) return;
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

  function openEndModal(ctx, sessionId) {
    const { els, ui, state, actions } = ctx;
    const session = sessionId
      ? state.sessions.find((s) => s.id === sessionId) || null
      : activeSessionOf(state);
    if (!session) return;
    ui.endSessionId = session.id;
    actions.setText(els.endTitle, endHeading(sessionLabelOf(session)));
    actions.setErr(els.endError, '');
    els.endDisconnect.disabled = !state.tabs.has(session.id);
    els.endConfirm.disabled = ui.killingIds.has(session.id);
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

  function isEndModalFor(ctx, sid) {
    const { els, ui, state } = ctx;
    return state.openModal === els.modalEnd && ui.endSessionId === sid;
  }

  function syncBannerEndDisabled(ctx) {
    const { els, ui, state } = ctx;
    els.btnBannerEnd.disabled = Boolean(state.activeId && ui.killingIds.has(state.activeId));
  }

  function finishEndKill(ctx, sid, targetEntry, notFound) {
    const { els, ui, state, actions } = ctx;
    if (isEndModalFor(ctx, sid)) {
      els.endConfirm.disabled = false;
      ui.endSessionId = null;
      actions.setModalState(els.modalEnd, false);
    }
    if (notFound && targetEntry && !targetEntry.disposed && state.tabs.get(sid) === targetEntry) {
      targetEntry.status = 'ended';
    }
    if (state.activeId === sid || ui.historySessionId === sid) closeHistory(ctx, false);
    if (notFound) actions.renderChrome();
    else if (state.tabs.has(sid) || state.sessions.some((s) => s.id === sid)) actions.removeSession(sid);
  }

  async function handleEndConfirm(ctx) {
    const { els, ui, state, actions } = ctx;
    const sid = ui.endSessionId;
    if (!sid || ui.killingIds.has(sid)) return;
    const targetEntry = state.tabs.get(sid) || null;
    ui.killingIds.add(sid);
    actions.setErr(els.endError, '');
    els.endConfirm.disabled = true;
    syncBannerEndDisabled(ctx);
    try {
      await actions.postJson('/api/terms/kill', { sessionId: sid });
    } catch (err) {
      ui.killingIds.delete(sid);
      syncBannerEndDisabled(ctx);
      if (err && err.status === 404) {
        finishEndKill(ctx, sid, targetEntry, true);
        return;
      }
      if (isEndModalFor(ctx, sid)) {
        actions.setErr(els.endError, err && err.message ? err.message : 'Could not end terminal session.');
        els.endConfirm.disabled = false;
      }
      return;
    }
    ui.killingIds.delete(sid);
    syncBannerEndDisabled(ctx);
    finishEndKill(ctx, sid, targetEntry, false);
  }

  function clearModalState(ctx, modalEl) {
    const { els, ui, actions } = ctx;
    if (modalEl === els.modalEnd) {
      ui.endSessionId = null;
      actions.setErr(els.endError, '');
    }
  }

  function handleEscape(ctx) {
    if (ctx.els.sendkeyMenu.open) {
      setSendkeyOpen(ctx.els, false);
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
    const { els, state } = ctx;
    els.sendkeyMenu.addEventListener('toggle', () => {
      els.sendkeySummary.setAttribute('aria-expanded', String(Boolean(els.sendkeyMenu.open)));
    });
    els.sendkeySummary.addEventListener('click', (ev) => {
      if (!isEntryConnected(activeEntryOf(state))) {
        ev.preventDefault();
        setSendkeyOpen(els, false);
      }
    });
    els.sendkeyList.addEventListener('click', (ev) => handleSendkeyClick(ctx, ev));
    document.addEventListener('click', (ev) => {
      if (els.sendkeyMenu.open && !els.sendkeyMenu.contains(ev.target)) setSendkeyOpen(els, false);
    });
    els.panes.addEventListener('paste', (ev) => handlePasteEvent(ctx, ev), true);
    els.touchBar.addEventListener('click', (ev) => handleTouchKeyClick(ctx, ev));
  }

  async function handleCopyAttach(ctx) {
    const { state, actions } = ctx;
    const session = activeSessionOf(state);
    const cmd = session && typeof session.attachCommand === 'string' ? session.attachCommand : '';
    if (!cmd) return;
    const clip = window.navigator && window.navigator.clipboard;
    if (!clip || typeof clip.writeText !== 'function') {
      actions.showNotice(`Clipboard write is unavailable. Attach command: ${cmd}`, null, true);
      return;
    }
    try {
      await clip.writeText(cmd);
    } catch {
      actions.showNotice(`Clipboard write is unavailable. Attach command: ${cmd}`, null, true);
      return;
    }
    actions.showNotice('Copied attach command. Run it in a native terminal to share this session.');
  }

  async function loadExitOutput(ctx, entry) {
    if (!entry || entry.disposed || entry.exitOutputLoaded || !entry.adapter) return;
    entry.exitOutputLoaded = true;
    let data;
    try {
      data = await ctx.actions.fetchJson(
        `/api/terms/${encodeURIComponent(entry.id)}/history?lines=${HISTORY_DEFAULT_LINES}`,
      );
    } catch (err) {
      if (entry.disposed) return;
      entry.exitOutputLoaded = false;
      ctx.actions.showNotice(err && err.message ? err.message : 'Could not load exited session output.');
      return;
    }
    if (entry.disposed || ctx.state.tabs.get(entry.id) !== entry || !entry.adapter) return;
    const lines = Array.isArray(data && data.lines) ? data.lines : [];
    if (lines.length === 0) return;
    // Reset screen and scrollback (RIS) before replaying capture-pane output so live lines do not duplicate.
    const prefix = entry.hasOutput ? '\x1bc' : '';
    const bytes = new window.TextEncoder().encode(prefix + lines.join('\r\n'));
    entry.hasOutput = true;
    entry.adapter.write(bytes);
  }

  function parseWsControlMessage(rawText) {
    let msg;
    try {
      msg = JSON.parse(rawText);
    } catch {
      return null;
    }
    if (!msg || typeof msg !== 'object' || Array.isArray(msg) || msg.type !== 'exited') return null;
    if (!Object.keys(msg).every((k) => k === 'type' || k === 'exitStatus')) return null;
    const rawStatus = msg.exitStatus;
    if (rawStatus !== undefined && rawStatus !== null && !Number.isInteger(rawStatus)) return null;
    return { type: 'exited', exitStatus: Number.isInteger(rawStatus) ? rawStatus : null };
  }

  function handleWsMessage(ctx, entry, ev) {
    if (typeof ev.data === 'string') {
      const msg = parseWsControlMessage(ev.data);
      if (!msg) return;
      entry.exitStatus = msg.exitStatus;
      const session = ctx.state.sessions.find((s) => s.id === entry.id);
      if (session) {
        session.dead = true;
        session.exitStatus = msg.exitStatus;
      }
      openExitedSession(ctx, entry);
      return;
    }
    if (!entry.adapter || !ev.data) return;
    const bytes = window.ArrayBuffer.isView(ev.data)
      ? new window.Uint8Array(ev.data.buffer, ev.data.byteOffset, ev.data.byteLength)
      : (Object.prototype.toString.call(ev.data) === '[object ArrayBuffer]'
        ? new window.Uint8Array(ev.data)
        : null);
    if (!bytes || bytes.byteLength === 0) return;
    const len = bytes.byteLength;
    entry.hasOutput = true;
    entry.adapter.write(bytes, () => ctx.actions.sendWsJson(entry, { type: 'ack', bytes: len }));
  }

  async function openExitedSession(ctx, entry) {
    if (entry.ws) {
      const ws = entry.ws;
      entry.ws = null;
      try { ws.close(); } catch { /* closing */ }
    }
    entry.status = 'exited';
    const bannerWasHidden = ctx.els.bannerDisc.hidden;
    ctx.actions.renderChrome();
    if (bannerWasHidden === ctx.els.bannerDisc.hidden) {
      ctx.actions.fitAndResize(entry);
    }
    await loadExitOutput(ctx, entry);
  }

  async function reconcileClosedSession(ctx, entry) {
    const { state, actions } = ctx;
    if (!state.unlocked || entry.disposed || state.tabs.get(entry.id) !== entry) return;
    let data;
    try {
      data = await actions.fetchJson('/api/terms');
    } catch {
      actions.scheduleReconnect(entry);
      return;
    }
    if (entry.disposed || entry.ws || state.tabs.get(entry.id) !== entry || !state.unlocked) return;
    if (data && data.unlocked === false) {
      actions.applyCapability(data, { keepId: entry.id });
      actions.renderChrome();
      return;
    }
    if (!data || !Array.isArray(data.sessions)) {
      entry.status = 'disconnected';
      actions.renderChrome();
      return;
    }
    actions.applyCapability(data, { keepId: entry.id });
    if (entry.disposed || entry.ws || state.tabs.get(entry.id) !== entry || !state.unlocked) return;
    const session = state.sessions.find((s) => s.id === entry.id);
    if (!session) {
      entry.status = 'ended';
      actions.renderChrome();
      return;
    }
    if (session.dead) {
      await openExitedSession(ctx, entry);
      return;
    }
    actions.scheduleReconnect(entry);
  }

  async function handleBannerEnd(ctx) {
    const { els, ui, state, actions } = ctx;
    const entry = activeEntryOf(state);
    if (!entry || ui.killingIds.has(entry.id)) return;
    const targetEntry = entry;
    const sid = targetEntry.id;
    ui.killingIds.add(sid);
    els.btnBannerEnd.disabled = true;
    try {
      await actions.postJson('/api/terms/kill', { sessionId: sid });
    } catch (err) {
      ui.killingIds.delete(sid);
      syncBannerEndDisabled(ctx);
      if (err && err.status === 404) {
        finishEndKill(ctx, sid, targetEntry, true);
        return;
      }
      const msg = err && err.message ? err.message : 'Could not end terminal session.';
      if (isEndModalFor(ctx, sid)) {
        actions.setErr(els.endError, msg);
        els.endConfirm.disabled = false;
      }
      if (state.activeId === sid) {
        actions.showNotice(msg);
      }
      return;
    }
    ui.killingIds.delete(sid);
    syncBannerEndDisabled(ctx);
    finishEndKill(ctx, sid, targetEntry, false);
  }

  function wireLifecycleEvents(ctx) {
    const { els, state, actions } = ctx;
    els.btnSbarAttach.addEventListener('click', () => handleCopyAttach(ctx));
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
      if (entry) actions.retryEntry(entry);
    });
    els.btnUnlockReconnect.addEventListener('click', actions.openUnlockModal);
    els.btnBannerNew.addEventListener('click', () => actions.startFreshForeman(activeSessionOf(state)));
    els.btnBannerEnd.addEventListener('click', () => handleBannerEnd(ctx));
    els.btnBannerClose.addEventListener('click', () => {
      const entry = activeEntryOf(state);
      if (!entry) return;
      closeHistory(ctx, false);
      actions.removeSession(entry.id);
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
        endSessionId: null,
        killingIds: new Set(),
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
      openEndModal: (sessionId) => openEndModal(ctx, sessionId),
      handleEscape: () => handleEscape(ctx),
      isHistoryOpen: () => ctx.ui.historyOpen,
      historySessionId: () => ctx.ui.historySessionId,
      resetCtrl: () => setCtrlArmed(ctx, false),
      applyCtrlModifier: (data) => applyCtrlModifier(ctx, data),
      handleCtrlKeydown: (ev) => handleCtrlKeydown(ctx, ev),
      handleWsMessage: (entry, ev) => handleWsMessage(ctx, entry, ev),
      openExitedSession: (entry) => openExitedSession(ctx, entry),
      reconcileClosedSession: (entry) => reconcileClosedSession(ctx, entry),
    };
  }

  window.DASH_TERM_UI = Object.freeze({
    SEND_KEYS,
    TOUCH_KEYS,
    CLI_OPTIONS,
    SPLIT_MIN_WIDTH,
    RAIL_SHEET_MAX_WIDTH,
    PHONE_MAX_WIDTH,
    DESKTOP_FONT_SIZE,
    MOBILE_FONT_SIZE,
    HISTORY_DEFAULT_LINES,
    HISTORY_MAX_LINES,
    RECONNECT_BASE_MS,
    RECONNECT_MAX_MS,
    RECONNECT_MAX_ATTEMPTS,
    reconnectDelayMs,
    controlBytesForKey,
    touchBytesForKey,
    ctrlByteForChar,
    sessionCliLabel,
    isSplitViewport,
    isRailSheetViewport,
    isPhoneViewport,
    termFontSizeForWidth,
    buildTermTheme,
    readTermTheme,
    readTermFontFamily,
    pickSplitPair,
    collectUiEls,
    splitPasteLines,
    filterHistoryLines,
    formatHistoryTitle,
    exitedBannerText,
    bannerKindForStatus,
    endHeading,
    parseWsControlMessage,
    createTermUi,
  });
})();
