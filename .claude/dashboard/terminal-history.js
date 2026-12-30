// SPDX-License-Identifier: Apache-2.0
// Searchable plain-text History overlay for /terminal: tmux scrollback lines,
// read-only conversation fallback for alternate-screen CLIs with Chat (#4591),
// and the no-history notice for alternate-screen programs without Chat.
(() => {
  'use strict';

  const ALT_SCREEN_NOTE = 'This CLI uses the alternate screen. Use its own history controls to see earlier messages.';
  const CHAT_HISTORY_NOTE = 'This CLI keeps no terminal lines, so History shows the conversation.';
  const NO_HISTORY_TEXT = 'This program keeps its own history';
  const IMAGE_TAG_RE = /[ \t]*(?:\[Image:\s*source:\s*[^\]]+?\]|\[Image(?:\s*#|\s+)([1-9]\d*)\])[ \t]*/gi;
  const TIME_FMT = new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit', hour12: true });

  function defaultLines() {
    return window.DASH_TERM_UI.HISTORY_DEFAULT_LINES;
  }

  function maxLines() {
    return window.DASH_TERM_UI.HISTORY_MAX_LINES;
  }

  function oneLine(text) {
    return String(text || '').replace(/\s+/g, ' ').trim();
  }

  function normalizeLines(text) {
    return String(text || '').replace(/\r\n?/g, '\n').split('\n');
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
    const n = lineCount === maxLines() ? maxLines() : defaultLines();
    return `History · Last ${n.toLocaleString('en-US')} lines`;
  }

  function formatHistoryEventTime(ts) {
    if (ts === null || ts === undefined || ts === '') return '';
    const ms = typeof ts === 'number' ? ts : Date.parse(String(ts));
    if (!Number.isFinite(ms)) return '';
    return TIME_FMT.format(new Date(ms));
  }

  function formatHistoryHeader(author, ts) {
    const time = formatHistoryEventTime(ts);
    return time ? `${author} · ${time}` : author;
  }

  function parseInputObj(inp) {
    if (inp && typeof inp === 'object' && !Array.isArray(inp)) return inp;
    if (typeof inp === 'string') {
      const s = inp.trim();
      if (s.startsWith('{')) {
        try {
          const parsed = JSON.parse(s);
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) return parsed;
        } catch {
          return null;
        }
      }
    }
    return null;
  }

  function formatToolStepLine(ev) {
    const toolName = typeof (ev && ev.tool) === 'string' ? ev.tool.trim() : '';
    const kind = ev && ev.stepKind;
    const inpObj = (!kind || kind === 'run') && toolName.toLowerCase() !== 'exec'
      ? parseInputObj(ev && ev.input)
      : null;
    let cmd = '';
    if (inpObj) {
      const raw = inpObj.command ?? inpObj.CommandLine ?? inpObj.cmd;
      if (typeof raw === 'string') cmd = oneLine(raw);
    }
    const label = typeof (ev && ev.label) === 'string' ? oneLine(ev.label) : '';
    let base = label || toolName || 'Step';
    if (toolName && cmd) {
      base = cmd.toLowerCase().startsWith(toolName.toLowerCase()) ? cmd : `${toolName}: ${cmd}`;
    } else if (toolName && label) {
      if (label.toLowerCase() === toolName.toLowerCase()) base = toolName;
      else if (label.toLowerCase().startsWith(toolName.toLowerCase())) base = label;
      else base = `${toolName}: ${label}`;
    }
    if (ev && (ev.status === 'error' || ev.isError)) {
      return Number.isInteger(ev.exitCode) ? `${base} (failed, exit code ${ev.exitCode})` : `${base} (failed)`;
    }
    if (ev && ev.status === 'stopped') {
      return Number.isInteger(ev.exitCode) ? `${base} (stopped, exit code ${ev.exitCode})` : `${base} (stopped)`;
    }
    return base;
  }

  function imageNameOf(im) {
    if (!im || typeof im !== 'object') return 'Image';
    if (typeof im.name === 'string' && im.name.trim()) return im.name.trim();
    if (typeof im.alt === 'string' && im.alt.trim() && im.alt.trim() !== 'Image') return im.alt.trim();
    if (typeof im.path === 'string' && im.path.trim()) {
      const chatRun = window.DASH_TERM_CHAT_RUN;
      return chatRun && typeof chatRun.baseName === 'function' ? chatRun.baseName(im.path.trim()) : im.path.trim();
    }
    return 'Image';
  }

  function formatChatHistoryLines(events, cliLabel, sessionRepo) {
    if (!Array.isArray(events) || events.length === 0) return [];
    const chatRun = window.DASH_TERM_CHAT_RUN;
    const list = chatRun && typeof chatRun.attachImageRefs === 'function'
      ? chatRun.attachImageRefs(events)
      : events;
    const label = typeof cliLabel === 'string' && cliLabel.trim() ? cliLabel.trim() : 'Assistant';
    const blocks = [];
    let prevKind = null;
    for (const ev of list) {
      if (!ev || typeof ev !== 'object') continue;
      if (ev.kind === 'thinking') continue;
      if (ev.kind === 'meta') {
        if (ev.metaType === 'image-ref') continue;
        if (ev.metaType === 'task-notification' && ev.status === 'ok') continue;
        let text = String(ev.text || '').trim();
        let detail = typeof ev.detail === 'string' ? ev.detail.trim() : '';
        if (ev.metaType === 'hook' && chatRun && typeof chatRun.formatHookDisplay === 'function') {
          const fmt = chatRun.formatHookDisplay(ev, sessionRepo);
          text = fmt.headline;
          detail = fmt.detail;
        }
        if (!text) continue;
        const lines = normalizeLines(text);
        if (detail) lines.push(...normalizeLines(detail));
        blocks.push(lines);
        prevKind = 'meta';
        continue;
      }
      if (ev.kind === 'user') {
        const imgs = chatRun && typeof chatRun.extractUploadedImages === 'function'
          ? chatRun.extractUploadedImages(ev)
          : (Array.isArray(ev.images) ? ev.images : []);
        let text = String(ev.text || '');
        if (imgs.length) {
          text = text.replace(IMAGE_TAG_RE, (m, num) => {
            if (num && Number(num) > imgs.length) return m;
            return /^[ \t]/.test(m) && /[ \t]$/.test(m) ? ' ' : '';
          });
        }
        text = text.replace(/\n{3,}/g, '\n\n').trim();
        if (!text && !imgs.length) continue;
        const lines = [formatHistoryHeader('You', ev.ts)];
        if (text) lines.push(...normalizeLines(text));
        for (const im of imgs) lines.push(`Picture: ${imageNameOf(im)}`);
        blocks.push(lines);
        prevKind = 'user';
        continue;
      }
      if (ev.kind === 'assistant') {
        const imgs = Array.isArray(ev.images) ? ev.images : [];
        const text = String(ev.text || '').trim();
        if (!text && !imgs.length) continue;
        const lines = [formatHistoryHeader(label, ev.ts)];
        if (text) lines.push(...normalizeLines(text));
        for (const im of imgs) lines.push(`Picture: ${imageNameOf(im)}`);
        blocks.push(lines);
        prevKind = 'assistant';
        continue;
      }
      if (ev.kind === 'tool') {
        if (ev.bgUpdate && !ev.tool && !ev.label) {
          if (ev.status === 'ok') continue;
          const bgText = chatRun && typeof chatRun.bgCommandLine === 'function'
            ? chatRun.bgCommandLine(ev.status, ev.exitCode)
            : 'Background command failed';
          const lines = normalizeLines(bgText);
          if (typeof ev.output === 'string' && ev.output.trim()) {
            lines.push(...normalizeLines(ev.output.trim()));
          }
          blocks.push(lines);
          prevKind = 'meta';
          continue;
        }
        const lines = [];
        if (prevKind !== 'assistant' && prevKind !== 'tool') {
          lines.push(formatHistoryHeader(label, ev.ts));
        }
        lines.push(formatToolStepLine(ev));
        if (typeof ev.output === 'string' && ev.output.trim()) {
          lines.push(...normalizeLines(ev.output));
        }
        if (Array.isArray(ev.images)) {
          for (const im of ev.images) lines.push(`Picture: ${imageNameOf(im)}`);
        }
        blocks.push(lines);
        prevKind = 'tool';
        continue;
      }
      if (ev.kind === 'prompt') {
        const text = String(ev.text || '').trim();
        if (!text) continue;
        blocks.push([formatHistoryHeader(label, ev.ts), ...normalizeLines(text)]);
        prevKind = 'prompt';
      }
    }
    const out = [];
    blocks.forEach((lines, idx) => {
      if (idx > 0) out.push('');
      out.push(...lines);
    });
    return out;
  }

  function historyControlsForMode(mode, info) {
    if (mode === 'empty-alt') {
      return {
        title: 'History',
        moreText: 'Load 10,000 lines',
        moreDisabled: true,
        searchHidden: true,
        moreHidden: true,
        noteHidden: true,
        noteBody: ALT_SCREEN_NOTE,
      };
    }
    if (mode === 'chat') {
      const loading = Boolean(info && info.olderLoading);
      const canMore = Boolean(info && info.loaded && info.hasMore && info.beforeCursor);
      return {
        title: 'History · Conversation',
        moreText: loading ? 'Loading…' : 'Load earlier',
        moreDisabled: loading || !canMore,
        searchHidden: false,
        moreHidden: false,
        noteHidden: false,
        noteBody: CHAT_HISTORY_NOTE,
      };
    }
    const isMax = Number(info && info.lineCount) >= maxLines();
    const altOn = Boolean(info && info.alternateOn);
    return {
      title: formatHistoryTitle(info && info.lineCount),
      moreText: isMax ? '10,000 lines loaded' : 'Load 10,000 lines',
      moreDisabled: isMax || !(info && info.loaded),
      searchHidden: false,
      moreHidden: false,
      noteHidden: !altOn,
      noteBody: ALT_SCREEN_NOTE,
    };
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

  function renderHistoryEmptyAlt(container) {
    container.textContent = '';
    const msg = document.createElement('div');
    msg.className = 'history-empty history-empty-alt';
    const text = document.createElement('div');
    text.textContent = NO_HISTORY_TEXT;
    msg.appendChild(text);
    container.appendChild(msg);
  }

  function isCurrentHistory(ctx, sessionId, seq, expectedMode) {
    const { ui, state } = ctx;
    if (seq !== ui.historySeq || !ui.historyOpen || state.activeId !== sessionId) return false;
    if (!state.unlocked || state.unloading) return false;
    const entry = state.tabs.get(sessionId);
    if (!entry || entry.disposed) return false;
    if (expectedMode && ui.historyMode !== expectedMode) return false;
    return true;
  }

  function applyHistoryControls(ctx, controls) {
    const { els, actions } = ctx;
    actions.setText(els.historyTitle, controls.title);
    actions.setText(els.btnHistoryMore, controls.moreText);
    els.btnHistoryMore.disabled = controls.moreDisabled;
    els.historySearch.hidden = controls.searchHidden;
    els.btnHistoryMore.hidden = controls.moreHidden;
    const wasHidden = els.historyNote.hidden;
    const prevNoteBody = els.historyNoteBody.textContent;
    els.historyNote.hidden = controls.noteHidden;
    actions.setText(els.historyNoteBody, controls.noteBody);
    if (controls.noteHidden) {
      els.historyNote.open = false;
    } else if (wasHidden || prevNoteBody !== controls.noteBody) {
      els.historyNote.open = true;
    }
    if (controls.searchHidden && document.activeElement === els.historySearch) {
      actions.focusQuiet(els.btnHistoryClose);
    }
  }

  function drawHistory(ctx, emptyOverride) {
    const { els, ui, state } = ctx;
    const controls = historyControlsForMode(ui.historyMode, {
      lineCount: ui.historyLineCount,
      loaded: ui.historyLoaded,
      alternateOn: ui.historyAlternateOn,
      hasMore: ui.historyHasMore,
      beforeCursor: ui.historyBeforeCursor,
      olderLoading: ui.historyOlderLoading,
    });
    applyHistoryControls(ctx, controls);
    if (ui.historyMode === 'empty-alt') {
      renderHistoryEmptyAlt(els.historyBody);
      return;
    }
    if (ui.historyMode === 'chat') {
      const session = state.sessions.find((s) => s.id === ui.historySessionId) || null;
      const cliLabel = window.DASH_TERM_UI.sessionCliLabel(session);
      const allEvents = Array.isArray(ui.historyArchivedEvents) && ui.historyArchivedEvents.length
        ? ui.historyArchivedEvents.concat(ui.historyEvents)
        : ui.historyEvents;
      const lines = ui.historyLoaded ? formatChatHistoryLines(allEvents, cliLabel, session && session.repo) : [];
      const emptyMsg = typeof emptyOverride === 'string'
        ? emptyOverride
        : (ui.historyLoaded ? 'No conversation yet.' : 'Loading conversation…');
      renderHistoryBody(els.historyBody, emptyMsg, lines, els.historySearch.value);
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
    ui.historyLineCount = defaultLines();
    ui.historyLines = [];
    ui.historyLoaded = false;
    ui.historyAlternateOn = false;
    ui.historyMode = 'lines';
    ui.historyEvents = [];
    ui.historyArchivedEvents = [];
    ui.historyHasMore = false;
    ui.historyBeforeCursor = null;
    ui.historyOlderLoading = false;
    ui.historySeq += 1;
    els.historyOv.hidden = true;
    els.historySearch.hidden = false;
    els.btnHistoryMore.hidden = false;
    els.historyNote.hidden = true;
    els.historyNote.open = false;
    actions.setText(els.historyNoteBody, ALT_SCREEN_NOTE);
    actions.setErr(els.historyError, '');
    actions.syncPanesInert();
    actions.syncToolbar();
    if (!restoreFocus) return;
    const entry = window.DASH_TERM_UI.activeEntryOf(state);
    if (entry && entry.adapter && window.DASH_TERM_UI.shouldFocusTerminal(ctx)) actions.focusEntry(entry);
    else actions.focusQuiet(els.btnHistory);
  }

  function archivedEventsOf(ctx, sessionId) {
    const entry = ctx.state && ctx.state.tabs ? ctx.state.tabs.get(sessionId) : null;
    return entry && entry.chat && Array.isArray(entry.chat.archivedEvents) ? entry.chat.archivedEvents.slice() : [];
  }

  async function fetchChatHistory(ctx, sessionId, seq) {
    const { els, ui, actions } = ctx;
    let data;
    try {
      data = await actions.fetchJson(`/api/terms/${encodeURIComponent(sessionId)}/chat?tail=1`);
    } catch (err) {
      if (!isCurrentHistory(ctx, sessionId, seq, 'chat')) return;
      const chatRun = window.DASH_TERM_CHAT_RUN;
      const kind = chatRun && typeof chatRun.classifyChatError === 'function'
        ? chatRun.classifyChatError(err)
        : null;
      ui.historyLoaded = true;
      if (kind === 'chat-unsupported') {
        ui.historyMode = 'empty-alt';
        actions.setErr(els.historyError, '');
        drawHistory(ctx);
        return;
      }
      if (kind === 'no-transcript') {
        const archived = archivedEventsOf(ctx, sessionId);
        ui.historyArchivedEvents = archived;
        ui.historyEvents = [];
        actions.setErr(els.historyError, '');
        if (archived.length) {
          drawHistory(ctx);
          els.historyBody.scrollTop = els.historyBody.scrollHeight;
        } else {
          drawHistory(ctx, 'No conversation yet.');
        }
        return;
      }
      actions.setErr(els.historyError, err && err.message ? err.message : 'Could not load conversation.');
      drawHistory(ctx, '');
      return;
    }
    if (!isCurrentHistory(ctx, sessionId, seq, 'chat')) return;
    ui.historyArchivedEvents = archivedEventsOf(ctx, sessionId);
    ui.historyEvents = Array.isArray(data && data.events) ? data.events.slice() : [];
    ui.historyHasMore = Boolean(data && data.hasMore);
    ui.historyBeforeCursor = typeof (data && data.beforeCursor) === 'string' && data.beforeCursor
      ? data.beforeCursor
      : null;
    ui.historyLoaded = true;
    drawHistory(ctx);
    els.historyBody.scrollTop = els.historyBody.scrollHeight;
  }

  async function loadEarlierHistory(ctx) {
    const { els, ui, actions } = ctx;
    const sessionId = ui.historySessionId;
    if (!sessionId || ui.historyMode !== 'chat' || ui.historyOlderLoading) return;
    if (!ui.historyLoaded || !ui.historyHasMore || !ui.historyBeforeCursor) return;
    const seq = (ui.historySeq += 1);
    const cursor = ui.historyBeforeCursor;
    ui.historyOlderLoading = true;
    actions.setErr(els.historyError, '');
    drawHistory(ctx);
    let data;
    try {
      data = await actions.fetchJson(
        `/api/terms/${encodeURIComponent(sessionId)}/chat?before=${encodeURIComponent(cursor)}`,
      );
    } catch (err) {
      if (!isCurrentHistory(ctx, sessionId, seq, 'chat')) return;
      ui.historyOlderLoading = false;
      actions.setErr(els.historyError, err && err.message ? err.message : 'Could not load earlier messages.');
      drawHistory(ctx);
      return;
    }
    if (!isCurrentHistory(ctx, sessionId, seq, 'chat')) return;
    ui.historyOlderLoading = false;
    if (!data || typeof data !== 'object') {
      drawHistory(ctx);
      return;
    }
    if (data.reset) {
      const archived = archivedEventsOf(ctx, sessionId);
      if (archived.length >= (Array.isArray(ui.historyArchivedEvents) ? ui.historyArchivedEvents.length : 0)) {
        ui.historyArchivedEvents = archived;
      }
      ui.historyEvents = Array.isArray(data.events) ? data.events.slice() : [];
      ui.historyHasMore = Boolean(data.hasMore);
      ui.historyBeforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
      drawHistory(ctx);
      els.historyBody.scrollTop = els.historyBody.scrollHeight;
      return;
    }
    const prevScrollHeight = els.historyBody.scrollHeight;
    const prevScrollTop = els.historyBody.scrollTop;
    const chatRun = window.DASH_TERM_CHAT_RUN;
    ui.historyEvents = chatRun && typeof chatRun.mergeChatEvents === 'function'
      ? chatRun.mergeChatEvents(data.events, ui.historyEvents, false)
      : [...(Array.isArray(data.events) ? data.events : []), ...ui.historyEvents];
    ui.historyHasMore = Object.prototype.hasOwnProperty.call(data, 'hasMore') ? Boolean(data.hasMore) : false;
    ui.historyBeforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
    drawHistory(ctx);
    els.historyBody.scrollTop = prevScrollTop + (els.historyBody.scrollHeight - prevScrollHeight);
  }

  async function fetchHistory(ctx, sessionId, lineCount) {
    const { els, ui, state, actions } = ctx;
    const seq = (ui.historySeq += 1);
    ui.historySessionId = sessionId;
    ui.historyLoaded = false;
    ui.historyAlternateOn = false;
    ui.historyMode = 'lines';
    ui.historyEvents = [];
    ui.historyArchivedEvents = [];
    ui.historyHasMore = false;
    ui.historyBeforeCursor = null;
    ui.historyOlderLoading = false;
    actions.setErr(els.historyError, '');
    drawHistory(ctx);
    let data;
    try {
      data = await actions.fetchJson(`/api/terms/${encodeURIComponent(sessionId)}/history?lines=${lineCount}`);
    } catch (err) {
      if (!isCurrentHistory(ctx, sessionId, seq)) return;
      ui.historyLoaded = true;
      actions.setErr(els.historyError, err && err.message ? err.message : 'Could not load terminal history.');
      drawHistory(ctx, '');
      return;
    }
    if (!isCurrentHistory(ctx, sessionId, seq)) return;
    ui.historyLineCount = lineCount;
    ui.historyLines = Array.isArray(data && data.lines) ? data.lines : [];
    const altOn = Boolean(data && data.alternateOn);
    ui.historyAlternateOn = altOn;
    if (altOn && !ui.historyLines.length) {
      const session = state.sessions.find((s) => s.id === sessionId) || null;
      if (session && session.chatSupported === true) {
        ui.historyMode = 'chat';
        ui.historyLoaded = false;
        drawHistory(ctx);
        await fetchChatHistory(ctx, sessionId, seq);
        return;
      }
      ui.historyMode = 'empty-alt';
    }
    ui.historyLoaded = true;
    drawHistory(ctx);
  }

  function openHistory(ctx) {
    const { els, ui, state, actions } = ctx;
    const session = window.DASH_TERM_UI.activeSessionOf(state);
    if (!state.unlocked || !session) return;
    window.DASH_TERM_UI.clearTouchSelection(ctx);
    if (els.sendkeyMenu.open) window.DASH_TERM_UI.setSendkeyOpen(els, false);
    if (typeof actions.closeMenus === 'function') actions.closeMenus();
    ui.historyOpen = true;
    els.historyOv.hidden = false;
    els.historySearch.hidden = false;
    els.btnHistoryMore.hidden = false;
    actions.syncPanesInert();
    actions.syncToolbar();
    actions.focusQuiet(els.historySearch);
    fetchHistory(ctx, session.id, defaultLines());
  }

  function wireHistoryEvents(ctx) {
    const { els, ui } = ctx;
    els.btnHistory.addEventListener('click', () => openHistory(ctx));
    els.btnHistoryClose.addEventListener('click', () => closeHistory(ctx, true));
    els.btnHistoryMore.addEventListener('click', () => {
      if (ui.historyMode === 'chat') {
        loadEarlierHistory(ctx);
        return;
      }
      if (ui.historySessionId && ui.historyLineCount < maxLines()) {
        fetchHistory(ctx, ui.historySessionId, maxLines());
      }
    });
    els.historySearch.addEventListener('input', () => drawHistory(ctx));
  }

  window.DASH_TERM_HISTORY = Object.freeze({
    ALT_SCREEN_NOTE,
    CHAT_HISTORY_NOTE,
    NO_HISTORY_TEXT,
    filterHistoryLines,
    formatHistoryTitle,
    formatHistoryEventTime,
    formatToolStepLine,
    formatChatHistoryLines,
    historyControlsForMode,
    drawHistory,
    closeHistory,
    openHistory,
    wireHistoryEvents,
  });
})();
