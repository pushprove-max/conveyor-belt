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
    Object.freeze({ label: 'Ctrl+V', bytes: '\x16' }),
    Object.freeze({ label: 'Ctrl+Z', bytes: '\x1a' }),
    Object.freeze({ label: 'Esc', bytes: '\x1b' }),
  ]);
  const SEND_KEY_MAP = Object.freeze(
    Object.fromEntries(SEND_KEYS.map((item) => [item.label, item.bytes])),
  );
  const TOUCH_KEYS = Object.freeze([
    Object.freeze({ id: 'Keyboard', label: '', bytes: null }),
    Object.freeze({ id: 'Esc', label: 'Esc', bytes: '\x1b' }),
    Object.freeze({ id: 'Ctrl', label: 'Ctrl', bytes: null }),
    Object.freeze({ id: 'CtrlC', label: '^C', bytes: '\x03' }),
    Object.freeze({ id: 'Tab', label: 'Tab', bytes: '\t' }),
    Object.freeze({ id: 'Paste', label: 'Paste', bytes: null }),
    Object.freeze({ id: 'More', label: 'More', bytes: null }),
    Object.freeze({ id: 'Left', label: '←', bytes: '\x1b[D' }),
    Object.freeze({ id: 'Down', label: '↓', bytes: '\x1b[B' }),
    Object.freeze({ id: 'Up', label: '↑', bytes: '\x1b[A' }),
    Object.freeze({ id: 'Right', label: '→', bytes: '\x1b[C' }),
    Object.freeze({ id: 'Backspace', label: '⌫', bytes: '\x7f' }),
    Object.freeze({ id: 'Upload', label: 'Upload', bytes: null }),
    Object.freeze({ id: 'Enter', label: 'Enter', bytes: '\r' }),
    Object.freeze({ id: 'ShiftTab', label: '⇧Tab', bytes: '\x1b[Z' }),
    Object.freeze({ id: 'CtrlD', label: 'Ctrl+D', bytes: '\x04' }),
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

  function sessionCli(session) {
    return typeof session.cli === 'string' ? session.cli.trim() : '';
  }

  function sessionNameWithSubtitle(session) {
    const cli = sessionCli(session);
    const suffix = ` (${cli})`;
    if (cli && session.label?.endsWith(suffix)) return session.label.slice(0, -suffix.length);
    return session.label || session.id;
  }

  function sessionCliLabel(session) {
    if (!session) return CLI_LABELS['shell-local'];
    const cli = sessionCli(session);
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

  function isCoarsePointer(win) {
    if (!win || typeof win.matchMedia !== 'function') return false;
    const mq = win.matchMedia('(pointer: coarse)');
    return Boolean(mq && mq.matches);
  }

  function isTouchViewport(win) {
    if (!win) return false;
    return isPhoneViewport(win.innerWidth) || isCoarsePointer(win);
  }

  function inputModeForViewport(touch, keyboardOpen) {
    if (!touch) return '';
    return keyboardOpen ? 'text' : 'none';
  }

  function isHiddenViewport(width, height) {
    return (typeof width === 'number' && width <= 0)
      || (typeof height === 'number' && height <= 0);
  }

  function termFontSizeForWidth(width) {
    return isPhoneViewport(width) ? MOBILE_FONT_SIZE : DESKTOP_FONT_SIZE;
  }

  function buildTermTheme(bg, fg) {
    return window.CT_TERM_PREFS.buildTheme(bg, fg);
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
      touchModStrip: byId('touch-mod-strip'),
      touchModBadges: byId('touch-mod-badges'),
      touchBar: byId('touch-bar'),
      touchMoreBackdrop: byId('touch-more-backdrop'),
      touchMoreSheet: byId('touch-more-sheet'),
      touchMoreDone: byId('touch-more-done'),
      touchSizingSeg: byId('touch-sizing-seg'),
      wideStrip: byId('wide-strip'),
      wideStripCols: byId('wide-strip-cols'),
      btnWideFit: byId('btn-wide-fit'),
      btnFind: byId('btn-find'),
      findBar: byId('find-bar'),
      findInput: byId('find-input'),
      btnFindCase: byId('btn-find-case'),
      btnFindRegex: byId('btn-find-regex'),
      btnFindOlder: byId('btn-find-older'),
      btnFindPrev: byId('btn-find-prev'),
      btnFindNext: byId('btn-find-next'),
      btnFindClose: byId('btn-find-close'),
      findStatus: byId('find-status'),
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

  function renderHistoryEmptyAlt(container, onOpenChat) {
    container.textContent = '';
    const msg = document.createElement('div');
    msg.className = 'history-empty history-empty-alt';
    const text = document.createElement('div');
    text.textContent = 'This program keeps its own history';
    msg.appendChild(text);
    if (onOpenChat) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'btn history-open-chat';
      btn.textContent = 'Open Chat';
      btn.addEventListener('click', onOpenChat);
      msg.appendChild(btn);
    }
    container.appendChild(msg);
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
      const canFresh = info.kind === 'exited' && ctx.actions.canStartFresh(session);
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

  function desiredInputMode(ctx, entryId) {
    const touch = isTouchViewport(window);
    const kbdOn = Boolean(ctx.ui.keyboardOpen && (!entryId || entryId === ctx.state.activeId));
    return inputModeForViewport(touch, kbdOn);
  }

  function syncAllInputModes(ctx) {
    for (const entry of ctx.state.tabs.values()) {
      if (entry.adapter && typeof entry.adapter.setInputMode === 'function') {
        entry.adapter.setInputMode(desiredInputMode(ctx, entry.id));
      }
    }
  }

  function shouldFocusTerminal(ctx) {
    if (ctx.actions && typeof ctx.actions.isActiveChatMode === 'function' && ctx.actions.isActiveChatMode()) return false;
    return !isTouchViewport(window) || ctx.ui.keyboardOpen;
  }

  function handleTextareaBlur(ctx, entryId) {
    if (entryId !== ctx.state.activeId || !ctx.ui.keyboardOpen) return;
    setKeyboardOpen(ctx, false);
  }

  function setKeyboardOpen(ctx, on) {
    const next = Boolean(on && isTouchViewport(window));
    if (ctx.ui.keyboardOpen === next) return;
    ctx.ui.keyboardOpen = next;
    syncTouchBar(ctx);
  }

  function clearEntryTouchSelection(entry) {
    if (entry && entry.adapter && typeof entry.adapter.clearTouchSelection === 'function') {
      entry.adapter.clearTouchSelection();
    }
  }

  function clearTouchSelection(ctx) {
    for (const entry of ctx.state.tabs.values()) clearEntryTouchSelection(entry);
  }

  function resetTouch(ctx) {
    clearTouchSelection(ctx);
    const touchChanged = window.DASH_TERM_TOUCHBAR.resetTouchState(ctx);
    const changed = touchChanged || ctx.ui.keyboardOpen;
    ctx.ui.keyboardOpen = false;
    if (changed) syncTouchBar(ctx);
  }

  function setCtrlArmed(ctx, on) {
    window.DASH_TERM_TOUCHBAR.setModState(ctx, 'Ctrl', on ? 'once' : 'off', 0);
  }

  function syncTouchBar(ctx) {
    const { els, state, ui } = ctx;
    const chatOpen = Boolean(ctx.actions && typeof ctx.actions.isActiveChatMode === 'function' && ctx.actions.isActiveChatMode());
    if (els.shell) els.shell.classList.toggle('active-chat-open', chatOpen);
    const connected = isEntryConnected(activeEntryOf(state));
    const enabled = connected && !isInputBlocked(ctx) && !chatOpen;
    if (isInputBlocked(ctx) || chatOpen) clearTouchSelection(ctx);
    if ((!enabled || !isTouchViewport(window)) && ui.keyboardOpen) ui.keyboardOpen = false;
    window.DASH_TERM_TOUCHBAR.renderTouchBar(ctx, enabled);
    if (window.DASH_TERM_VIEWPORT && typeof window.DASH_TERM_VIEWPORT.syncKeyboardChrome === 'function') {
      window.DASH_TERM_VIEWPORT.syncKeyboardChrome(ctx);
    }
    syncAllInputModes(ctx);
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
    window.DASH_TERM_FIND.syncFindUi(ctx);
    if (typeof ctx.actions.syncMoreMenu === 'function') ctx.actions.syncMoreMenu();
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
    if (ui.historyLoaded && !ui.historyLines.length && ui.historyAlternateOn) {
      const sid = ui.historySessionId;
      const session = ctx.state.sessions.find((s) => s.id === sid) || null;
      const canChat = Boolean(session && session.chatSupported === true && typeof actions.openChat === 'function');
      renderHistoryEmptyAlt(els.historyBody, canChat ? () => { closeHistory(ctx, false); actions.openChat(sid); } : null);
      return;
    }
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
    ui.historyAlternateOn = false;
    ui.historySeq += 1;
    els.historyOv.hidden = true;
    els.historyNote.hidden = true;
    els.historyNote.open = false;
    actions.setErr(els.historyError, '');
    actions.syncPanesInert();
    syncToolbar(ctx);
    if (!restoreFocus) return;
    const entry = activeEntryOf(state);
    if (entry && entry.adapter && shouldFocusTerminal(ctx)) actions.focusEntry(entry);
    else actions.focusQuiet(els.btnHistory);
  }

  async function fetchHistory(ctx, sessionId, lineCount) {
    const { els, ui, state, actions } = ctx;
    const seq = (ui.historySeq += 1);
    ui.historySessionId = sessionId;
    ui.historyLoaded = false;
    ui.historyAlternateOn = false;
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
    ui.historyAlternateOn = altOn;
    els.historyNote.hidden = !altOn;
    els.historyNote.open = altOn;
    drawHistory(ctx);
  }

  function openHistory(ctx) {
    const { els, ui, state, actions } = ctx;
    const session = activeSessionOf(state);
    if (!state.unlocked || !session) return;
    clearTouchSelection(ctx);
    if (els.sendkeyMenu.open) setSendkeyOpen(els, false);
    if (typeof actions.closeMenus === 'function') actions.closeMenus();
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
    if (typeof ctx.actions.closeMenus === 'function') ctx.actions.closeMenus();
    ctx.actions.focusEntry(entry);
  }

  function toggleKeyboard(ctx, entry) {
    const next = !ctx.ui.keyboardOpen;
    setKeyboardOpen(ctx, next);
    if (next) ctx.actions.focusEntry(entry);
    else if (entry.adapter && typeof entry.adapter.blur === 'function') entry.adapter.blur();
  }

  function isChatTarget(target) {
    return Boolean(target && typeof target.closest === 'function' && target.closest('.pane-chat'));
  }

  function isEditableOutsidePanes(ctx, target) {
    if (!target || (ctx.els.paneHost.contains(target) && !isChatTarget(target))) return false;
    const tag = target.tagName ? target.tagName.toUpperCase() : '';
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || Boolean(target.isContentEditable);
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
    if (state.activeId === sid || ui.historySessionId === sid) closeHistory(ctx, false);
    if (notFound && targetEntry && state.activeId === sid) {
      if (!targetEntry.disposed && state.tabs.get(sid) === targetEntry) {
        window.DASH_TERM_STATE.setEntryStatus(targetEntry, 'ended');
      }
      actions.renderChrome();
    } else if (state.tabs.has(sid) || state.sessions.some((s) => s.id === sid)) {
      actions.removeSession(sid);
    }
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
    } else if (modalEl === els.modalPaste) {
      window.DASH_TERM_PASTEBOX.clearPasteBox(ctx);
    }
  }

  function handleEscape(ctx) {
    if (ctx.els.sendkeyMenu.open) {
      setSendkeyOpen(ctx.els, false);
      ctx.actions.focusQuiet(ctx.els.sendkeySummary);
      return true;
    }
    if (window.DASH_TERM_TOUCHBAR.handleEscape(ctx)) return true;
    if (ctx.ui.historyOpen) {
      closeHistory(ctx, true);
      return true;
    }
    if (typeof ctx.actions.handleExtraEscape === 'function' && ctx.actions.handleExtraEscape()) return true;
    if (window.DASH_TERM_FIND.handleEscape(ctx)) return true;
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
    window.DASH_TERM_UPLOAD.wireUploadEvents(ctx);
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
    els.panes.addEventListener('paste', (ev) => window.DASH_TERM_PASTE.handlePasteEvent(ctx, ev), true);
    window.DASH_TERM_TOUCHBAR.wireTouchBarEvents(ctx, {
      toggleKeyboard: (entry) => toggleKeyboard(ctx, entry),
      openHistory: () => openHistory(ctx),
    });
    if (typeof window.matchMedia === 'function') {
      const mq = window.matchMedia('(pointer: coarse)');
      if (mq && typeof mq.addEventListener === 'function') {
        const onPointerChange = () => syncTouchBar(ctx);
        mq.addEventListener('change', onPointerChange);
        window.addEventListener('pagehide', () => mq.removeEventListener('change', onPointerChange), { once: true });
      }
    }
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
    els.btnSbarAttach.addEventListener('click', () => {
      if (typeof actions.copyAttachCommand === 'function') actions.copyAttachCommand();
    });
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
    els.btnBannerNew.addEventListener('click', () => actions.startFresh(activeSessionOf(state)));
    els.btnBannerEnd.addEventListener('click', () => handleBannerEnd(ctx));
    els.btnBannerClose.addEventListener('click', () => {
      const entry = activeEntryOf(state);
      if (!entry) return;
      closeHistory(ctx, false);
      actions.removeSession(entry.id);
    });
  }

  function initialUiState() {
    return {
      historyOpen: false,
      historySessionId: null,
      historyLineCount: HISTORY_DEFAULT_LINES,
      historyLines: [],
      historySeq: 0,
      historyLoaded: false,
      historyAlternateOn: false,
      searchOpen: false,
      searchSessionId: null,
      searchMode: null,
      searchQuery: '',
      searchCase: false,
      searchRegex: false,
      searchResultsUnsub: null,
      searchInvalidRegex: false,
      searchResultReceived: false,
      chatSearchMarks: [],
      chatSearchIndex: -1,
      chatSearchSeq: 0,
      chatSearchOlderActive: false,
      endSessionId: null,
      pasteSessionId: null,
      killingIds: new Set(),
      ctrlState: 'off',
      ctrlTapAt: 0,
      altState: 'off',
      altTapAt: 0,
      moreOpen: false,
      keyboardOpen: false,
    };
  }

  function createTermUi(deps) {
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: null,
      ui: initialUiState(),
    };
    ctx.actions = Object.assign({}, deps.actions, {
      syncTouchBar: () => syncTouchBar(ctx),
    });
    window.DASH_TERM_FIND.wireFindEvents(ctx);
    window.DASH_TERM_PASTEBOX.wirePasteBoxEvents(ctx);
    wireHistoryEvents(ctx);
    wireControlEvents(ctx);
    wireLifecycleEvents(ctx);
    return {
      syncToolbar: () => syncToolbar(ctx),
      syncTouchBar: () => syncTouchBar(ctx),
      syncFindUi: () => window.DASH_TERM_FIND.syncFindUi(ctx),
      onChatRender: (entry) => window.DASH_TERM_FIND.onChatRender(ctx, entry),
      closeHistory: (restoreFocus) => closeHistory(ctx, restoreFocus),
      clearModalState: (modalEl) => clearModalState(ctx, modalEl),
      openEndModal: (sessionId) => openEndModal(ctx, sessionId),
      handleEscape: () => handleEscape(ctx),
      handleFindShortcut: (ev) => window.DASH_TERM_FIND.handleShortcut(ctx, ev),
      handlePasteShortcut: (ev) => window.DASH_TERM_PASTE.handlePasteShortcut(ctx, ev),
      pasteClipboard: () => window.DASH_TERM_PASTE.handleTouchPaste(ctx),
      isHistoryOpen: () => ctx.ui.historyOpen,
      isKeyboardOpen: () => ctx.ui.keyboardOpen,
      historySessionId: () => ctx.ui.historySessionId,
      desiredInputMode: (entryId) => desiredInputMode(ctx, entryId),
      shouldFocusTerminal: () => shouldFocusTerminal(ctx),
      handleTextareaBlur: (entryId) => handleTextareaBlur(ctx, entryId),
      handleKeyboardDismissed: () => setKeyboardOpen(ctx, false),
      resetTouch: () => resetTouch(ctx),
      resetForTabChange: () => {
        window.DASH_TERM_UPLOAD.resetUpload(ctx);
        resetTouch(ctx);
      },
      applyCtrlModifier: (data) => window.DASH_TERM_TOUCHBAR.applyModifiers(ctx, data),
      handleCtrlKeydown: (ev) => window.DASH_TERM_TOUCHBAR.handleModifierKeydown(ctx, ev),
      handleHardwareKeydown: (ev) => window.DASH_TERM_TOUCHBAR.handleHardwareKeydown(ctx, ev, (on) => setKeyboardOpen(ctx, on)),
      handleWsMessage: (entry, ev) => window.DASH_TERM_WS.handleWsMessage(ctx, entry, ev),
      openExitedSession: (entry) => window.DASH_TERM_WS.openExitedSession(ctx, entry),
      reconcileClosedSession: (entry) => window.DASH_TERM_WS.reconcileClosedSession(ctx, entry),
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
    reconnectDelayMs,
    controlBytesForKey,
    touchBytesForKey,
    ctrlByteForChar,
    sessionCliLabel,
    sessionNameWithSubtitle,
    isSplitViewport,
    isRailSheetViewport,
    isPhoneViewport,
    isCoarsePointer,
    isTouchViewport,
    inputModeForViewport,
    isHiddenViewport,
    termFontSizeForWidth,
    buildTermTheme,
    readTermTheme,
    readTermFontFamily,
    pickSplitPair,
    collectUiEls,
    activeSessionOf,
    activeEntryOf,
    isEntryConnected,
    isInputBlocked,
    isChatTarget,
    clearEntryTouchSelection,
    clearTouchSelection,
    shouldFocusTerminal,
    isEditableOutsidePanes,
    setCtrlArmed,
    setSendkeyOpen,
    splitPasteLines,
    filterHistoryLines,
    formatHistoryTitle,
    effectiveBannerInfo,
    exitedBannerText,
    bannerKindForStatus,
    endHeading,
    parseWsControlMessage: (rawText) => window.DASH_TERM_WS.parseWsControlMessage(rawText),
    createTermUi,
  });
})();
