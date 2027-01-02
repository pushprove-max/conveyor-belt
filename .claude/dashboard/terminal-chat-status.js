// SPDX-License-Identifier: Apache-2.0
// Option A Chat-native bottom status line (#sbar.sbar-chat) for /terminal:
// activity dot/word, live working elapsed timer, done relative age, queued chip,
// model/effort, permission mode chip, context usage meter, sync chip, and End control.
(() => {
  'use strict';

  const MODE_LABELS = Object.freeze({
    'read-only': 'Read-only',
    readonly: 'Read-only',
    plan: 'Read-only',
    'auto-edit': 'Auto-edit',
    autoedit: 'Auto-edit',
    auto: 'Auto-edit',
    yolo: 'Bypass',
    bypass: 'Bypass',
    bypasspermissions: 'Bypass',
    'bypass-permissions': 'Bypass',
    'dangerously-skip-permissions': 'Bypass',
  });
  const WAIT_LABELS = Object.freeze({
    permission: 'Permission',
    question: 'Question',
    auth: 'Auth',
    prompt: 'Prompt',
  });

  let timerId = null;
  let activeTimerCtx = null;
  let lastRenderArgs = null;
  let domCache = null;

  function sanitize(raw, maxLen = 80) {
    const api = window.CT_TERM_STATUS;
    if (api && typeof api.sanitizeProgramLabel === 'function') return api.sanitizeProgramLabel(raw, maxLen);
    return typeof raw === 'string' ? raw.replace(/\s+/g, ' ').trim().slice(0, maxLen) : '';
  }

  function formatElapsed(sec) {
    if (!Number.isFinite(sec) || sec < 0) return '';
    const total = Math.floor(sec);
    const hrs = Math.floor(total / 3600);
    const mins = Math.floor((total % 3600) / 60);
    const rem = total % 60;
    const pad = (n) => (n < 10 ? `0${n}` : String(n));
    return hrs > 0 ? `${hrs}:${pad(mins)}:${pad(rem)}` : `${mins}:${pad(rem)}`;
  }

  function formatRelativeAge(sec) {
    if (!Number.isFinite(sec) || sec < 0) return '';
    const total = Math.floor(sec);
    if (total < 60) return `${total}s ago`;
    if (total < 3600) return `${Math.floor(total / 60)}m ago`;
    if (total < 86400) return `${Math.floor(total / 3600)}h ago`;
    return `${Math.floor(total / 86400)}d ago`;
  }

  function formatTokens(tokens) {
    if (!Number.isFinite(tokens) || tokens < 0) return '';
    if (tokens >= 1_000_000) {
      const m = tokens / 1_000_000;
      const fixed = Number.isInteger(m) ? String(m) : m.toFixed(1).replace(/\.0$/, '');
      return `${fixed}M`;
    }
    if (tokens >= 1000) return `${Math.round(tokens / 1000)}k`;
    return String(Math.round(tokens));
  }

  function formatModeLabel(mode) {
    const clean = sanitize(mode, 40);
    if (!clean) return '';
    const key = clean.toLowerCase();
    if (Object.prototype.hasOwnProperty.call(MODE_LABELS, key)) return MODE_LABELS[key];
    return clean[0].toUpperCase() + clean.slice(1);
  }

  function formatWaitDetail(raw) {
    const clean = sanitize(raw, 40);
    if (!clean) return '';
    const key = clean.toLowerCase();
    if (Object.prototype.hasOwnProperty.call(WAIT_LABELS, key)) return WAIT_LABELS[key];
    return clean;
  }

  // The phone name of a model, by rule: no maker, no date at the end, words with a capital, then the version with dots
  // ("claude-opus-5-6-20260115" -> "Opus 5.6", "gpt-6.2-sol" -> "Sol 6.2", "gpt-5.4" -> "5.4").
  // Only an id has a maker to drop: a name with a space ("Opus 5.6") is already a display name and stays as it is.
  // A suffix in brackets stays, as it names another context window ("claude-opus-5-6[1m]" -> "Opus 5.6 [1m]").
  function shortModelName(name) {
    const id = name.split('/').pop().trim();
    const bare = id.replace(/[[(].*$/, '').trim();
    if (/\s/.test(bare)) return id;
    const suffix = id.slice(bare.length).trim();
    const base = bare
      .replace(/[-_@](?:\d{8}|\d{4}-\d{2}-\d{2})$/, '')
      .replace(/([a-z]{2})(?=\d)/gi, '$1 ')
      .replace(/(\d)(?=[a-z]{2})/gi, '$1 ');
    const parts = base.split(/[-_\s]+/).filter(Boolean);
    if (parts.length > 1 && /^[a-z]+$/i.test(parts[0])) parts.shift();
    const words = [];
    const version = [];
    for (const part of parts) (/^\d+(?:\.\d+)*$/.test(part) ? version : words).push(part);
    const said = words.map((word) => word[0].toUpperCase() + word.slice(1));
    if (version.length) said.push(version.join('.'));
    if (!said.length) return name;
    if (suffix) said.push(suffix);
    return said.join(' ');
  }

  function shortEffort(effort) {
    return effort.toLowerCase() === 'medium' ? 'med' : effort;
  }

  // The model and effort on the line: the pair of the newest answer, else the picks of the launch. The two are never mixed.
  function modelInfo(session, running) {
    const from = running || session || {};
    const model = sanitize(from.model, 64);
    const effort = sanitize(from.effort, 32);
    return {
      model,
      effort,
      shortModel: model ? shortModelName(model) : '',
      shortEffort: shortEffort(effort),
      full: [model, effort].filter(Boolean).join(' · '),
    };
  }

  // Keep the usage and the running model of a Chat answer. An answer with no new record keeps the last ones, a reset clears them.
  function applyChatInfo(chat, data, isReset) {
    const { usage, running } = chat;
    if (data.usage && typeof data.usage === 'object') chat.usage = data.usage;
    else if (isReset) chat.usage = null;
    if (typeof data.model === 'string' && data.model) chat.running = { model: data.model, effort: data.effort };
    else if (isReset) chat.running = null;
    return usage !== chat.usage || running !== chat.running;
  }

  function normalizeUsage(usage) {
    if (!usage || typeof usage !== 'object' || Array.isArray(usage)) return null;
    const tokens = usage.tokens;
    if (typeof tokens !== 'number' || !Number.isFinite(tokens) || tokens < 0) return null;
    const hasLimit = typeof usage.limit === 'number' && Number.isFinite(usage.limit) && usage.limit > 0;
    const limit = hasLimit && tokens <= usage.limit ? usage.limit : null;
    let pct = null;
    if (limit !== null) {
      pct = Math.round((tokens * 100) / limit);
    } else if (usage.limit == null && typeof usage.pct === 'number' && Number.isFinite(usage.pct) && usage.pct >= 0 && usage.pct <= 100) {
      pct = Math.round(usage.pct);
    }
    const level = pct === null ? 'ok' : (pct >= 80 ? 'bad' : (pct >= 65 ? 'warn' : 'ok'));
    return { tokens, limit, pct, level };
  }

  function parseIsoMs(iso) {
    const pendingApi = window.DASH_TERM_CHAT_PENDING;
    if (pendingApi && typeof pendingApi.parseStateMs === 'function') return pendingApi.parseStateMs(iso);
    return typeof iso === 'string' && iso ? Date.parse(iso) : NaN;
  }

  function exitCodeOf(session, entry) {
    if (session && Number.isInteger(session.exitStatus)) return session.exitStatus;
    if (entry && Number.isInteger(entry.exitStatus)) return entry.exitStatus;
    return null;
  }

  function clearWorkingStamp(entry) {
    if (!entry) return;
    entry.chatWorkingSinceMs = null;
    entry.chatWorkingSource = '';
  }

  function workingStartMs(session, entry, nowMs) {
    const isLive = Boolean(entry && entry.programStatus && entry.programStatus.state === 'working');
    if (isLive) {
      if (!Number.isFinite(entry.chatWorkingSinceMs) || entry.chatWorkingSource !== 'live') {
        entry.chatWorkingSinceMs = nowMs;
        entry.chatWorkingSource = 'live';
      }
      return entry.chatWorkingSinceMs;
    }
    const serverMs = parseIsoMs(session && session.agentUpdatedAt);
    if (Number.isFinite(serverMs) && serverMs <= nowMs + 60000) {
      if (entry) {
        entry.chatWorkingSinceMs = null;
        entry.chatWorkingSource = 'server';
      }
      return serverMs;
    }
    if (entry) {
      if (!Number.isFinite(entry.chatWorkingSinceMs)) {
        entry.chatWorkingSinceMs = nowMs;
        entry.chatWorkingSource = 'fallback';
      }
      return entry.chatWorkingSinceMs;
    }
    return nowMs;
  }

  function readChatInfo(entry, state, effStatus) {
    const chat = entry && entry.chat;
    const usage = chat && chat.usage && typeof chat.usage === 'object' ? chat.usage : null;
    const queued = chat && chat.composer && Array.isArray(chat.composer.queued) ? chat.composer.queued.length : 0;
    const termDown = effStatus === 'disconnected' || effStatus === 'error' || effStatus === 'exited' || effStatus === 'ended'
      || (effStatus === 'connecting' && Boolean(entry && entry.reconnectAttempts));
    const pollBroken = Boolean(chat && (chat.emptyReason === 'chat-unsupported' || (chat.errBanner && !chat.errBanner.hidden)));
    const paused = Boolean(
      termDown
      || pollBroken
      || !state
      || !state.unlocked
      || state.unloading
      || document.hidden
      || document.visibilityState === 'hidden',
    );
    return { usage, sync: paused ? 'paused' : 'live', queued };
  }

  function resolveDisplayState(session, entry, effStatus, nowMs = Date.now()) {
    if (effStatus === 'disconnected') {
      clearWorkingStamp(entry);
      return {
        dotClass: 'dot-bad',
        word: 'Disconnected',
        detail: entry && entry.reconnectAttempts ? 'Reconnecting…' : '',
        syncPaused: true,
        syncClass: 'chip-bad',
        isWorking: false,
      };
    }
    if (effStatus === 'error') {
      clearWorkingStamp(entry);
      const errDetail = entry && entry.errorMessage ? sanitize(entry.errorMessage, 80) : '';
      return {
        dotClass: 'dot-bad',
        word: 'Disconnected',
        detail: errDetail || (entry && entry.reconnectAttempts ? 'Reconnecting…' : 'Connection error'),
        syncPaused: true,
        syncClass: 'chip-bad',
        isWorking: false,
      };
    }
    if (effStatus === 'connecting' && entry && entry.reconnectAttempts) {
      clearWorkingStamp(entry);
      return {
        dotClass: 'dot-bad',
        word: 'Disconnected',
        detail: 'Reconnecting…',
        syncPaused: true,
        syncClass: 'chip-bad',
        isWorking: false,
      };
    }
    if (effStatus === 'exited') {
      clearWorkingStamp(entry);
      const code = exitCodeOf(session, entry);
      return {
        dotClass: code !== null && code !== 0 ? 'dot-bad' : 'dot-muted',
        word: 'Exited',
        detail: code !== null ? `exit ${code}` : '',
        syncPaused: true,
        syncClass: 'chip-muted',
        isWorking: false,
      };
    }
    if (effStatus === 'ended') {
      clearWorkingStamp(entry);
      return {
        dotClass: 'dot-muted',
        word: 'Ended',
        detail: '',
        syncPaused: true,
        syncClass: 'chip-muted',
        isWorking: false,
      };
    }
    if (!session) {
      clearWorkingStamp(entry);
      return { dotClass: 'dot-muted', word: 'Ready', detail: '', syncPaused: true, syncClass: 'chip-muted', isWorking: false };
    }
    const statusApi = window.CT_TERM_STATUS;
    const statusForAgent = effStatus === 'connecting' ? 'idle' : effStatus;
    const agent = statusApi && typeof statusApi.resolveSessionAgentStatus === 'function'
      ? statusApi.resolveSessionAgentStatus(session, entry, statusForAgent)
      : null;
    if (agent && agent.state === 'working') {
      const startMs = workingStartMs(session, entry, nowMs);
      const note = sanitize(agent.note || agent.label, 80);
      const elapsed = formatElapsed(Math.max(0, (nowMs - startMs) / 1000));
      const detail = [note, elapsed].filter(Boolean).join(' · ');
      return {
        dotClass: 'dot-info',
        word: 'Working',
        detail,
        note,
        elapsedSinceMs: startMs,
        syncPaused: false,
        syncClass: 'chip-info',
        isWorking: true,
      };
    }
    clearWorkingStamp(entry);
    if (agent && agent.state === 'waiting') {
      const note = sanitize(agent.note, 80) || formatWaitDetail(agent.kind || agent.label);
      return {
        dotClass: 'dot-warn',
        word: 'Waiting',
        detail: note,
        syncPaused: false,
        syncClass: 'chip-warn',
        isWorking: false,
      };
    }
    const background = window.DASH_TERM_STATUS?.backgroundStyle(session.agentBackground, agent?.state);
    if (background) {
      return { dotClass: background[0], word: background[1], detail: '', syncPaused: false,
        syncClass: 'chip-muted', isWorking: false };
    }
    const idleSinceTurn = Boolean(agent && agent.state === 'idle' && agent.doneAt && effStatus !== 'connecting');
    if (agent && (agent.state === 'done' || idleSinceTurn)) {
      // The server's stamp can be by a build host's clock. One that the program reported is by this browser's clock.
      const serverEnd = window.CT_NOTIFY_RULES.turnEnd(session);
      const doneMs = parseIsoMs(agent.doneAt === session.agentDoneAt ? serverEnd : (agent.endByServer && serverEnd) || agent.doneAt);
      const age = Number.isFinite(doneMs) ? formatRelativeAge(Math.max(0, (nowMs - doneMs) / 1000)) : '';
      const note = sanitize(agent.note, 80);
      return {
        dotClass: idleSinceTurn ? 'dot-ok dot-idle' : 'dot-done',
        word: idleSinceTurn ? 'Idle' : 'Done',
        detail: age || note,
        syncPaused: false,
        syncClass: 'chip-ok',
        isWorking: false,
      };
    }
    if (agent && agent.state === 'error') {
      return {
        dotClass: 'dot-bad',
        word: 'Disconnected',
        detail: sanitize(agent.note || agent.label, 80) || 'Error',
        syncPaused: true,
        syncClass: 'chip-bad',
        isWorking: false,
      };
    }
    const readyDetail = effStatus === 'connecting' ? 'Connecting…' : sanitize(agent && agent.note, 80);
    return {
      dotClass: effStatus === 'connecting' ? 'dot-warn' : 'dot-ok',
      word: 'Ready',
      detail: readyDetail,
      syncPaused: false,
      syncClass: effStatus === 'connecting' ? 'chip-warn' : 'chip-ok',
      isWorking: false,
    };
  }

  function makeEl(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = text;
    return el;
  }

  function ensureDom(sbar) {
    if (domCache && domCache.sbar === sbar) return domCache;
    const termGroups = [...sbar.querySelectorAll(':scope > .sbar-group')];
    const endBtn = document.getElementById('btn-sbar-end');
    const endHome = endBtn ? endBtn.parentElement : (termGroups[termGroups.length - 1] || null);

    const left = makeEl('div', 'sbar-g sbar-chat-g sbar-chat-left');
    const dot = makeEl('span', 'dot dot-ok');
    const textWrap = makeEl('span', 'sbar-chat-state');
    const wordEl = makeEl('strong', '', '');
    const detailEl = makeEl('span', 'muted trunc', '');
    textWrap.append(wordEl, detailEl);
    const queuedEl = makeEl('span', 'chip chip-info sbar-chat-queued', '');
    queuedEl.hidden = true;
    left.append(dot, textWrap, queuedEl);

    const right = makeEl('div', 'sbar-g right sbar-chat-g sbar-chat-right');
    const modelWrap = makeEl('span', 'mono muted sbar-chat-model-wrap');
    modelWrap.setAttribute('role', 'img');
    const modelEl = makeEl('span', 'trunc sbar-chat-model', '');
    const effortEl = makeEl('span', 'sbar-chat-effort', '');
    const modelShortEl = makeEl('span', 'trunc sbar-chat-model-short', '');
    const effortShortEl = makeEl('span', 'sbar-chat-effort-short', '');
    modelWrap.append(modelEl, effortEl, modelShortEl, effortShortEl);

    const modeEl = makeEl('span', 'chip chip-muted sbar-hide-tablet sbar-chat-mode', '');
    modeEl.hidden = true;

    const ctxWrap = makeEl('span', 'ctx-meter sbar-chat-ctx');
    ctxWrap.hidden = true;
    const ctxTrack = makeEl('span', 'ctx-track');
    const ctxFill = makeEl('span', 'ctx-fill');
    ctxTrack.append(ctxFill);
    const ctxTxtWrap = makeEl('span', 'muted sbar-chat-ctx-txt');
    const ctxPctEl = makeEl('span', 'sbar-chat-ctx-pct', '');
    const ctxDetailEl = makeEl('span', 'sbar-hide-tablet sbar-chat-ctx-detail', '');
    ctxTxtWrap.append(ctxPctEl, ctxDetailEl);
    ctxWrap.append(ctxTrack, ctxTxtWrap);

    const syncEl = makeEl('span', 'chip chip-ok sbar-hide-phone sbar-chat-sync', '');
    right.append(modelWrap, modeEl, ctxWrap, syncEl);

    sbar.append(left, right);
    domCache = {
      sbar,
      endBtn,
      endHome,
      hadRole: sbar.hasAttribute('role'),
      origRole: sbar.getAttribute('role') || '',
      hadAriaLabel: sbar.hasAttribute('aria-label'),
      origAriaLabel: sbar.getAttribute('aria-label') || '',
      left,
      right,
      dot,
      wordEl,
      detailEl,
      queuedEl,
      modelWrap,
      modelEl,
      effortEl,
      modelShortEl,
      effortShortEl,
      modeEl,
      ctxWrap,
      ctxTrack,
      ctxFill,
      ctxTxtWrap,
      ctxPctEl,
      ctxDetailEl,
      syncEl,
    };
    return domCache;
  }

  function restoreEndBtn(dom) {
    if (!dom || !dom.endBtn || !dom.endHome) return;
    if (dom.endBtn.parentElement !== dom.endHome) dom.endHome.appendChild(dom.endBtn);
  }

  function placeEndBtnInChat(dom) {
    if (!dom || !dom.endBtn) return;
    if (dom.endBtn.parentElement !== dom.right) dom.right.appendChild(dom.endBtn);
  }

  function setText(el, text) {
    if (el && el.textContent !== text) el.textContent = text;
  }

  function tickElapsed() {
    const ctx = activeTimerCtx;
    if (!ctx || !domCache || !domCache.sbar.classList.contains('sbar-chat')) {
      stopTimer();
      return;
    }
    const { state, entry } = ctx;
    if (!state || !state.unlocked || state.unloading || document.hidden || document.visibilityState === 'hidden'
        || !entry || entry.disposed || state.tabs.get(entry.id) !== entry || state.activeId !== entry.id) {
      stopTimer();
      return;
    }
    const elapsed = formatElapsed(Math.max(0, (Date.now() - ctx.startMs) / 1000));
    const detail = [ctx.note, elapsed].filter(Boolean).join(' · ');
    setText(domCache.detailEl, detail ? ` · ${detail}` : '');
  }

  function stopTimer() {
    if (timerId !== null) {
      window.clearInterval(timerId);
      timerId = null;
    }
    activeTimerCtx = null;
  }

  function syncTimer(state, entry, disp) {
    const shouldRun = Boolean(
      disp && disp.isWorking && Number.isFinite(disp.elapsedSinceMs)
      && state && state.unlocked && !state.unloading
      && !document.hidden && document.visibilityState !== 'hidden'
      && entry && !entry.disposed && state.activeId === entry.id,
    );
    if (!shouldRun) {
      stopTimer();
      return;
    }
    activeTimerCtx = { state, entry, startMs: disp.elapsedSinceMs, note: disp.note || '' };
    if (timerId === null) {
      timerId = window.setInterval(tickElapsed, 1000);
    }
  }

  function exit(sbar) {
    stopTimer();
    lastRenderArgs = null;
    const target = sbar || (domCache && domCache.sbar);
    if (!target) return;
    if (target.classList.contains('sbar-chat')) {
      target.classList.remove('sbar-chat');
      if (domCache && domCache.sbar === target) {
        restoreEndBtn(domCache);
        if (domCache.hadRole) target.setAttribute('role', domCache.origRole);
        else target.removeAttribute('role');
        if (domCache.hadAriaLabel) target.setAttribute('aria-label', domCache.origAriaLabel);
        else target.removeAttribute('aria-label');
      }
    }
  }

  function render(args) {
    const { els, state, session, entry, actions, effectiveStatus } = args;
    const sbar = els && els.sbar;
    if (!sbar) return false;
    const isChat = Boolean(entry && actions && typeof actions.isActiveChatMode === 'function' && actions.isActiveChatMode());
    if (!isChat) {
      exit(sbar);
      return false;
    }
    lastRenderArgs = args;
    const dom = ensureDom(sbar);
    if (!sbar.classList.contains('sbar-chat')) {
      sbar.classList.add('sbar-chat');
      sbar.setAttribute('role', 'status');
      sbar.setAttribute('aria-label', 'Chat status line');
    }
    placeEndBtnInChat(dom);

    const effStatus = typeof effectiveStatus === 'function' ? effectiveStatus(session, entry) : (entry ? entry.status : 'idle');
    const disp = resolveDisplayState(session, entry, effStatus, Date.now());
    const info = readChatInfo(entry, state, effStatus);

    dom.dot.className = `dot ${disp.dotClass}`;
    setText(dom.wordEl, disp.word);
    setText(dom.detailEl, disp.detail ? ` · ${disp.detail}` : '');

    if (info.queued > 0) {
      dom.queuedEl.hidden = false;
      setText(dom.queuedEl, `${info.queued} queued`);
    } else {
      dom.queuedEl.hidden = true;
      setText(dom.queuedEl, '');
    }

    const now = modelInfo(session, entry.chat && entry.chat.running);
    const sep = now.model ? ' · ' : '';
    dom.modelWrap.hidden = !now.full;
    dom.modelWrap.title = now.full;
    dom.modelWrap.setAttribute('aria-label', now.full);
    setText(dom.modelEl, now.model);
    setText(dom.modelShortEl, now.shortModel);
    dom.effortEl.hidden = !now.effort;
    dom.effortShortEl.hidden = !now.effort;
    setText(dom.effortEl, now.effort ? sep + now.effort : '');
    setText(dom.effortShortEl, now.effort ? sep + now.shortEffort : '');

    const modeText = formatModeLabel(session && session.mode);
    dom.modeEl.hidden = !modeText;
    setText(dom.modeEl, modeText);

    const usage = normalizeUsage(info.usage);
    if (usage) {
      dom.ctxWrap.hidden = false;
      if (usage.pct !== null) {
        dom.ctxTrack.hidden = false;
        dom.ctxFill.className = usage.level === 'ok' ? 'ctx-fill' : `ctx-fill ${usage.level}`;
        dom.ctxFill.style.width = `${usage.pct}%`;
        dom.ctxTxtWrap.className = usage.level === 'bad' ? 'ctx-bad-txt sbar-chat-ctx-txt' : 'muted sbar-chat-ctx-txt';
        setText(dom.ctxPctEl, `${usage.pct}%`);
        dom.ctxDetailEl.hidden = usage.limit === null;
        setText(dom.ctxDetailEl, usage.limit !== null ? ` · ${formatTokens(usage.tokens)} / ${formatTokens(usage.limit)}` : '');
      } else {
        dom.ctxTrack.hidden = true;
        dom.ctxFill.className = 'ctx-fill';
        dom.ctxFill.style.width = '0%';
        dom.ctxTxtWrap.className = 'muted sbar-chat-ctx-txt';
        setText(dom.ctxPctEl, `${formatTokens(usage.tokens)} tokens`);
        dom.ctxDetailEl.hidden = true;
        setText(dom.ctxDetailEl, '');
      }
    } else {
      dom.ctxWrap.hidden = true;
      dom.ctxFill.className = 'ctx-fill';
      dom.ctxFill.style.width = '0%';
      setText(dom.ctxPctEl, '');
      setText(dom.ctxDetailEl, '');
    }

    const paused = disp.syncPaused || info.sync === 'paused';
    const syncCls = paused ? (effStatus === 'exited' || effStatus === 'ended' ? 'chip-muted' : 'chip-bad') : disp.syncClass;
    dom.syncEl.className = `chip ${syncCls} sbar-hide-phone sbar-chat-sync`;
    setText(dom.syncEl, paused ? 'Paused' : 'Live');

    syncTimer(state, entry, disp);
    return true;
  }

  function onDispose(entry) {
    if (activeTimerCtx && activeTimerCtx.entry === entry) stopTimer();
    if (lastRenderArgs && lastRenderArgs.entry === entry) lastRenderArgs = null;
  }

  document.addEventListener('visibilitychange', () => {
    const canRender = Boolean(
      lastRenderArgs && lastRenderArgs.entry && !lastRenderArgs.entry.disposed
      && lastRenderArgs.state && lastRenderArgs.state.activeId === lastRenderArgs.entry.id
      && (!lastRenderArgs.state.tabs || lastRenderArgs.state.tabs.get(lastRenderArgs.entry.id) === lastRenderArgs.entry)
      && !lastRenderArgs.state.unloading,
    );
    if (document.hidden || document.visibilityState === 'hidden') {
      stopTimer();
      if (canRender) render(lastRenderArgs);
    } else if (canRender) {
      render(lastRenderArgs);
    }
  });
  window.addEventListener('pagehide', stopTimer);

  // Tasks outside the loaded page still need a step to jump to. A later page
  // with the original call replaces that placeholder by ID.
  function syncBackground(events, { background: tasks, backgroundEnds }) {
    if (!Array.isArray(tasks)) return false;
    const live = new Map(tasks.map(task => [task.id, task]));
    let changed = false;
    for (let i = events.length - 1; i >= 0; i--) {
      const step = events[i];
      const task = live.get(step.id);
      if (task) {
        live.delete(step.id);
        if (!step.tracked || step.status !== 'running' || step.ts !== task.ts) {
          events[i] = { ...step, tracked: true, status: 'running', ts: task.ts,
            label: task.stepKind === 'run' && step.label ? step.label : task.label, stepKind: task.stepKind };
          changed = true;
        }
      } else if (step.status === 'running' && (step.tracked || backgroundEnds?.[step.id])) {
        const status = backgroundEnds?.[step.id];
        if (status) events[i] = { ...step, status, isError: status === 'error' };
        else events.splice(i, 1);
        changed = true;
      }
    }
    for (const task of live.values()) {
      const index = events.findIndex(ev => ev.ts && ev.ts > task.ts);
      events.splice(index < 0 ? events.length : index, 0, { ...task, tracked: true });
    }
    return changed || live.size > 0;
  }

  function createBackground(entry, comp, deps) {
    const { isNearBottom, reconcileScroll, clearUserScrollIntent, captureAnchor, recordStreamMetrics, syncTailFollowUi } = deps;
    const chat = entry.chat;
    const root = document.getElementById('chat-background').content.firstElementChild.cloneNode(true);
    const toggle = root.querySelector('.chat-bg-toggle');
    const list = root.querySelector('.chat-bg-list');
    const prototype = list.firstElementChild;
    prototype.remove();
    comp.querySelector('.chat-cbox').before(root);

    function expand(open) {
      list.hidden = !open;
      toggle.setAttribute('aria-expanded', String(open));
    }

    toggle.onclick = () => {
      expand(list.hidden);
      reconcileScroll(entry);
    };

    function escape() {
      if (list.hidden) return false;
      toggle.click();
      window.DASH_FOCUS.focusQuiet(toggle);
      return true;
    }

    function jump(step) {
      expand(false);
      clearUserScrollIntent(chat);
      const summary = step.querySelector('summary');
      window.DASH_FOCUS.focusQuiet(summary);
      summary.scrollIntoView({ block: 'center' });
      chat.tailFollow = isNearBottom(chat.stream);
      chat.scrollAnchor = null;
      if (!chat.tailFollow) captureAnchor(chat, step);
      recordStreamMetrics(chat);
      syncTailFollowUi(entry);
    }

    function showTime(button, start) {
      const time = button.querySelector('time');
      if (Number.isFinite(start)) time.dataset.stepStartMs = String(start);
      else {
        delete time.dataset.stepStartMs;
        time.textContent = '';
      }
    }

    // The inline renderer has already resolved revisions, turn ends and session exits.
    function sync() {
      const rows = new Map(Array.from(list.children, row => [row.dataset.id, row]));
      const titles = new Map();
      let oldest = Infinity;
      for (const step of chat.streamInner.querySelectorAll('.chat-step.is-background')) {
        const id = step.dataset.stepId;
        if (titles.has(id)) continue;
        const title = step.querySelector('.chat-step-label').textContent;
        const start = Number(step.querySelector('[data-step-start-ms]')?.dataset.stepStartMs);
        const row = rows.get(id) || prototype.cloneNode(true);
        rows.delete(id);
        row.dataset.id = id;
        row.querySelector('span').textContent = title;
        row.querySelector('.chat-bg-agent')?.remove();
        if (step.dataset.agent) {
          const chip = document.createElement('b');
          chip.className = 'chip chip-muted chat-bg-agent';
          chip.textContent = 'Agent';
          row.querySelector('span').before(chip);
        }
        row.onclick = () => jump(step);
        showTime(row, start);
        const at = list.children[titles.size];
        if (row !== at) list.insertBefore(row, at || null);
        if (Number.isFinite(start)) oldest = Math.min(oldest, start);
        titles.set(id, title);
      }
      for (const row of rows.values()) row.remove();
      root.hidden = !titles.size;
      if (root.hidden) {
        expand(false);
        return;
      }
      toggle.querySelector('b').textContent = `${titles.size} running in background`;
      toggle.querySelector('.chat-bg-title').textContent = [...titles.values()].join(' · ');
      showTime(toggle, oldest);
    }

    return { sync, escape };
  }

  window.DASH_TERM_CHAT_STATUS = Object.freeze({
    formatElapsed,
    formatRelativeAge,
    formatTokens,
    formatModeLabel,
    shortModelName,
    modelInfo,
    applyChatInfo,
    syncBackground,
    createBackground,
    normalizeUsage,
    readChatInfo,
    resolveDisplayState,
    render,
    exit,
    stopTimer,
    onDispose,
  });
})();
