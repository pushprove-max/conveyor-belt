// SPDX-License-Identifier: Apache-2.0
// Live Chat transcript overlay, [Chat | Terminal] toggles, Cmd/Ctrl+Shift+J shortcut,
// cursor polling (1.5 s working / 5 s idle, paused when hidden), and image zoom lightbox for /terminal.
(() => {
  'use strict';

  const POLL_WORKING_MS = 1500;
  const POLL_IDLE_MS = 5000;
  const POLL_AFTER_SEND_MS = 500;
  const POLL_AFTER_SEND_WINDOW_MS = 10000;
  const POLL_AFTER_SEND_MAX = 20;
  const TAIL_THRESHOLD_PX = 24;

  function isNearBottom(stream) {
    if (!stream) return true;
    return stream.scrollHeight - stream.clientHeight - stream.scrollTop <= TAIL_THRESHOLD_PX;
  }

  function isChatSupported(session) {
    return Boolean(session && session.chatSupported === true);
  }

  function parseViewParam(search) {
    const raw = (new URLSearchParams(search || '').get('view') || '').trim().toLowerCase();
    return raw === 'chat' || raw === 'terminal' ? raw : null;
  }

  function resolveInitialMode(session, prefs, search) {
    if (!isChatSupported(session)) return 'terminal';
    const view = parseViewParam(search);
    if (view) return view;
    const p = prefs || window.CT_TERM_PREFS.readPrefs(window);
    return p.viewMode === 'chat' ? 'chat' : 'terminal';
  }

  function isChatToggleShortcut(ev, isMac) {
    if (!ev || ev.type !== 'keydown' || !ev.shiftKey || ev.altKey) return false;
    if (String(ev.key || '').toLowerCase() !== 'j') return false;
    return isMac ? Boolean(ev.metaKey && !ev.ctrlKey) : Boolean(ev.ctrlKey && !ev.metaKey);
  }

  function mergeChatEvents(existing, incoming, reset) {
    if (reset) return Array.isArray(incoming) ? incoming.slice() : [];
    const list = Array.isArray(existing) ? existing.slice() : [];
    if (!Array.isArray(incoming) || !incoming.length) return list;
    const byId = new Map();
    for (let i = 0; i < list.length; i += 1) {
      if (list[i] && list[i].id) byId.set(list[i].id, i);
    }
    for (const ev of incoming) {
      if (!ev || typeof ev !== 'object') continue;
      if (ev.id && byId.has(ev.id)) {
        const idx = byId.get(ev.id);
        const prev = list[idx];
        const prevRev = Number.isFinite(prev.rev) ? prev.rev : 0;
        const nextRev = Number.isFinite(ev.rev) ? ev.rev : 0;
        if (nextRev >= prevRev) {
          if (ev.kind === 'tool' && prev.kind === 'tool') {
            const startTs = prev.ts || ev.ts;
            let durationSec = Number.isFinite(ev.durationSec) && ev.durationSec >= 0 ? ev.durationSec
              : (Number.isFinite(prev.durationSec) && prev.durationSec >= 0 ? prev.durationSec : undefined);
            const finishedNow = prev.status === 'pending' && (ev.status === 'ok' || ev.status === 'error');
            if (durationSec === undefined && finishedNow && prev.ts && ev.ts) {
              const t0 = Date.parse(prev.ts);
              const t1 = Date.parse(ev.ts);
              if (Number.isFinite(t0) && Number.isFinite(t1) && t1 >= t0) {
                durationSec = Math.round(t1 - t0) / 1000;
              }
            }
            const merged = Object.assign({}, prev, ev, {
              tool: ev.tool || prev.tool || '',
              stepKind: ev.tool ? (ev.stepKind || prev.stepKind || 'other') : (prev.stepKind || ev.stepKind || 'other'),
              label: ev.tool ? (ev.label || prev.label || '') : (prev.label || ev.label || ''),
              input: ev.input !== null && ev.input !== undefined ? ev.input : prev.input,
              callId: ev.callId || prev.callId,
              ts: startTs,
              output: ev.output !== null && ev.output !== undefined ? ev.output : prev.output,
              text: typeof ev.output === 'string' ? ev.output : (ev.text || prev.text || ''),
            });
            const prevImgs = Array.isArray(prev.images) ? prev.images : [];
            const nextImgs = Array.isArray(ev.images) ? ev.images : [];
            if (prevImgs.length || nextImgs.length) {
              const seen = new Set();
              const combined = [];
              for (const im of [...prevImgs, ...nextImgs]) {
                if (!im || typeof im !== 'object') continue;
                const key = im.ref ? `r:${im.ref}` : `p:${im.path || ''}`;
                if (seen.has(key)) continue;
                seen.add(key);
                combined.push(im);
              }
              merged.images = combined;
            }
            if (durationSec !== undefined) merged.durationSec = durationSec;
            else delete merged.durationSec;
            list[idx] = merged;
          } else {
            list[idx] = ev;
          }
        }
      } else {
        if (ev.id) byId.set(ev.id, list.length);
        list.push(ev);
      }
    }
    return list;
  }

  function collectChatEls(byId) {
    return {
      viewToggle: byId('view-toggle'),
      mobileViewToggle: byId('mobile-view-toggle'),
      chatLightbox: byId('chat-lightbox'),
      chatLightboxBody: byId('chat-lightbox-body'),
      chatLightboxImg: byId('chat-lightbox-img'),
      chatLightboxDiagram: byId('chat-lightbox-diagram'),
      chatLightboxCaption: byId('chat-lightbox-caption'),
      chatLightboxCount: byId('chat-lightbox-count'),
      chatLightboxPrev: byId('chat-lightbox-prev'),
      chatLightboxNext: byId('chat-lightbox-next'),
      chatLightboxClose: byId('chat-lightbox-close'),
    };
  }

  function makeToggleGroup(cls, ariaLabel, compact, onSelect) {
    const seg = document.createElement('div');
    seg.className = `seg ${cls}`;
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', ariaLabel);
    const btnChat = document.createElement('button');
    btnChat.type = 'button';
    btnChat.dataset.viewMode = 'chat';
    btnChat.textContent = 'Chat';
    btnChat.setAttribute('aria-pressed', 'false');
    const btnTerm = document.createElement('button');
    btnTerm.type = 'button';
    btnTerm.dataset.viewMode = 'terminal';
    btnTerm.textContent = compact ? 'Term' : 'Terminal';
    btnTerm.setAttribute('aria-pressed', 'true');
    btnChat.addEventListener('click', (ev) => { ev.stopPropagation(); onSelect('chat'); });
    btnTerm.addEventListener('click', (ev) => { ev.stopPropagation(); onSelect('terminal'); });
    seg.append(btnChat, btnTerm);
    return seg;
  }

  function setToggleState(seg, mode) {
    if (!seg) return;
    for (const btn of seg.querySelectorAll('button[data-view-mode]')) {
      const active = btn.dataset.viewMode === mode;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-pressed', String(active));
    }
  }

  function createTermChat(deps) {
    const { els, state, actions } = deps;
    const lightbox = window.DASH_TERM_CHAT_LIGHTBOX.createChatLightbox({ els, actions });
    const { openLightbox, closeLightbox } = lightbox;

    function sessionOf(id) {
      return state.sessions.find((s) => s.id === id) || null;
    }

    function isChatOpen(entry) {
      if (!entry) return false;
      const session = sessionOf(entry.id);
      return Boolean(isChatSupported(session) && entry.viewMode === 'chat');
    }

    function isEntryChatMode(id) {
      const entry = state.tabs.get(id);
      if (entry) return isChatOpen(entry);
      const session = sessionOf(id);
      return isChatSupported(session) && resolveInitialMode(session, undefined, window.location.search) === 'chat';
    }

    function isActiveChatMode() {
      return Boolean(state.activeId && isEntryChatMode(state.activeId));
    }

    function agentStatusOf(entry) {
      const session = sessionOf(entry.id);
      if (!session) return null;
      const eff = entry.status === 'ended' ? 'ended' : (session.dead ? 'exited' : entry.status);
      const statusApi = window.CT_TERM_STATUS;
      const statusForAgent = eff === 'connecting' ? 'idle' : eff;
      return statusApi && typeof statusApi.resolveSessionAgentStatus === 'function'
        ? statusApi.resolveSessionAgentStatus(session, entry, statusForAgent)
        : null;
    }

    function agentStateOf(entry) {
      const agent = agentStatusOf(entry);
      return agent ? agent.state : null;
    }

    function isTurnEnded(entry) {
      return chatRunApi().isTurnEnded(sessionOf(entry.id), entry, agentStatusOf(entry));
    }

    function pollIntervalFor(entry) {
      const chat = entry && entry.chat;
      if (chat && chat.pending.length > 0 && chat.fastPollsLeft > 0 && Date.now() < chat.fastPollUntil) {
        return POLL_AFTER_SEND_MS;
      }
      return agentStateOf(entry) === 'working' ? POLL_WORKING_MS : POLL_IDLE_MS;
    }

    function syncTailFollowUi(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      if (chat.stream) chat.stream.dataset.tailFollow = chat.tailFollow ? '1' : '0';
      if (chat.latestBtn) chat.latestBtn.hidden = chat.tailFollow;
    }

    function recordStreamMetrics(chat) {
      if (!chat || !chat.stream) return;
      chat.lastScrollTop = chat.stream.scrollTop;
      chat.lastClientHeight = chat.stream.clientHeight;
      chat.lastScrollHeight = chat.stream.scrollHeight;
    }

    function scrollToBottom(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      chat.programmaticScroll = true;
      chat.stream.scrollTop = chat.stream.scrollHeight;
      recordStreamMetrics(chat);
      chat.programmaticScroll = false;
      syncTailFollowUi(entry);
    }

    function onStreamScroll(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream || chat.programmaticScroll) return;
      const st = chat.stream.scrollTop;
      const ch = chat.stream.clientHeight;
      const sizeChanged = chat.lastClientHeight > 0 && ch !== chat.lastClientHeight;
      if (sizeChanged) {
        if (chat.tailFollow) {
          scrollToBottom(entry);
          return;
        }
        recordStreamMetrics(chat);
        syncTailFollowUi(entry);
        return;
      }
      if (isNearBottom(chat.stream)) {
        chat.tailFollow = true;
      } else if (st < chat.lastScrollTop) {
        chat.tailFollow = false;
      }
      recordStreamMetrics(chat);
      syncTailFollowUi(entry);
      if (chat.loadedOnce && chat.hasMore && chat.beforeCursor && !chat.olderLoading && !chat.olderError
          && st <= chat.stream.clientHeight) {
        loadOlder(entry);
      }
    }

    function refreshSoon(entry) {
      const chat = entry && entry.chat;
      if (!chat || !canPoll(entry)) return;
      if (chat.pollInFlight) {
        chat.pollRefreshQueued = true;
        return;
      }
      stopPolling(entry);
      pollOnce(entry);
    }

    const promptApi = window.DASH_TERM_CHAT_PROMPT;
    const promptDock = promptApi ? promptApi.createTermChatPrompt({
      state,
      actions,
      sessionOf,
      isChatOpen,
      onSwitchToTerminal: (id) => setEntryMode(id, 'terminal', { forceFocus: true }),
      onAfterReply: (entry) => refreshSoon(entry),
    }) : null;

    function addPendingMessage(entry, item) {
      const chat = ensureChatDom(entry);
      if (!chat) return null;
      chat.pendingSeq += 1;
      const id = `pending:${chat.pendingSeq}`;
      const knownUserIds = new Set();
      for (const ev of chat.events) {
        if (ev && ev.kind === 'user' && ev.id) knownUserIds.add(ev.id);
      }
      const atts = Array.isArray(item.attachments) ? item.attachments.slice() : [];
      chat.pending.push({
        id,
        kind: 'user',
        pending: true,
        accepted: false,
        sawWorking: false,
        acceptedDoneAt: '',
        expireAfterPoll: false,
        expireAfterPollSeq: 0,
        text: typeof item.text === 'string' ? item.text : '',
        attachments: atts,
        knownUserIds,
        sig: `${atts.map((a) => (a && a.path) || '').join(',')}|${(item.text || '').length}`,
      });
      chat.tailFollow = true;
      renderChat(entry);
      return id;
    }

    function removePendingMessage(entry, pendingId) {
      const chat = entry && entry.chat;
      if (!chat || !pendingId) return;
      const idx = chat.pending.findIndex((p) => p.id === pendingId);
      if (idx < 0) return;
      chat.pending.splice(idx, 1);
      if (!chat.pending.length) {
        chat.fastPollUntil = 0;
        chat.fastPollsLeft = 0;
      }
      renderChat(entry);
    }

    function acceptPendingMessage(entry, pendingId) {
      const chat = entry && entry.chat;
      if (!chat || !pendingId) return;
      const p = chat.pending.find((item) => item.id === pendingId);
      if (!p) return;
      const agent = agentStatusOf(entry);
      p.accepted = true;
      p.sawWorking = Boolean(composerApi && agent && composerApi.isWorkingState(agent.state));
      p.acceptedDoneAt = agent && agent.state === 'done' && agent.doneAt ? agent.doneAt : '';
      p.expireAfterPoll = false;
      p.expireAfterPollSeq = 0;
    }

    function markPendingTurnState(entry, st, healthy) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      if (!pendingApi || !entry || !entry.chat) return;
      const working = Boolean(composerApi && composerApi.isWorkingState(st));
      const settled = Boolean(healthy && composerApi && composerApi.isSettledState(st));
      const agent = settled && st === 'done' ? agentStatusOf(entry) : null;
      const doneAt = agent && agent.doneAt ? agent.doneAt : '';
      if (pendingApi.markPendingTurnState(entry.chat, { working, settled, state: st, doneAt })) {
        refreshSoon(entry);
      }
    }

    function startAfterSendPolling(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      chat.fastPollUntil = Date.now() + POLL_AFTER_SEND_WINDOW_MS;
      chat.fastPollsLeft = POLL_AFTER_SEND_MAX;
      refreshSoon(entry);
    }

    const composerApi = window.DASH_TERM_CHAT_COMPOSER;
    const composer = composerApi ? composerApi.createTermChatComposer({
      state,
      actions,
      sessionOf,
      isChatOpen,
      agentStateOf,
      openLightbox,
      onSendStart: (entry, item) => addPendingMessage(entry, item),
      onSendAccepted: (entry, pendingId) => {
        acceptPendingMessage(entry, pendingId);
        startAfterSendPolling(entry);
      },
      onSendFailed: (entry, pendingId) => removePendingMessage(entry, pendingId),
      onAgentTurnState: (entry, st, healthy) => markPendingTurnState(entry, st, healthy),
      onAfterSend: (entry) => refreshSoon(entry),
      onInputResize: (entry) => {
        if (entry && entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
      },
    }) : null;

    function ensureChatDom(entry) {
      if (!entry || entry.chat) return entry ? entry.chat : null;
      const wrap = document.createElement('section');
      wrap.className = 'pane-chat';
      wrap.hidden = true;
      wrap.setAttribute('aria-label', 'Chat transcript');
      const errBanner = document.createElement('div');
      errBanner.className = 'tbanner warn chat-error';
      errBanner.setAttribute('role', 'alert');
      errBanner.hidden = true;
      const streamWrap = document.createElement('div');
      streamWrap.className = 'chat-stream-wrap';
      const stream = document.createElement('div');
      stream.className = 'chat-stream';
      const empty = document.createElement('div');
      empty.className = 'chat-empty';
      empty.textContent = 'Loading transcript…';
      stream.append(empty);
      const latestBtn = document.createElement('button');
      latestBtn.type = 'button';
      latestBtn.className = 'chat-latest-btn';
      latestBtn.textContent = '↓ Latest';
      latestBtn.setAttribute('aria-label', 'Scroll to latest message');
      latestBtn.hidden = true;
      streamWrap.append(stream, latestBtn);
      wrap.append(errBanner, streamWrap);
      entry.pane.append(wrap);
      entry.chat = {
        wrap,
        errBanner,
        streamWrap,
        stream,
        latestBtn,
        events: [],
        pending: [],
        pendingSeq: 0,
        fastPollUntil: 0,
        fastPollsLeft: 0,
        cursor: null,
        hasMore: null,
        beforeCursor: null,
        olderLoading: false,
        olderError: false,
        olderSeq: 0,
        olderPromise: null,
        emptyReason: null,
        pollTimer: null,
        pollSeq: 0,
        pollInFlight: false,
        pollRefreshQueued: false,
        loadedOnce: false,
        tailFollow: true,
        lastScrollTop: 0,
        lastClientHeight: 0,
        lastScrollHeight: 0,
        programmaticScroll: false,
        resizeObserver: null,
        openFolds: new Set(),
        promptState: promptDock ? promptDock.createPromptState() : null,
        composer: composer ? composer.createComposerState() : null,
      };
      syncTailFollowUi(entry);
      stream.addEventListener('scroll', () => onStreamScroll(entry), { passive: true });
      if (typeof window.ResizeObserver === 'function') {
        const ro = new window.ResizeObserver(() => {
          const chat = entry.chat;
          if (!chat || chat.stream !== stream) return;
          const ch = stream.clientHeight;
          const sh = stream.scrollHeight;
          if (ch <= 0) return;
          if (ch === chat.lastClientHeight && sh === chat.lastScrollHeight) return;
          if (chat.tailFollow) scrollToBottom(entry);
          else recordStreamMetrics(chat);
        });
        ro.observe(stream);
        entry.chat.resizeObserver = ro;
      }
      stream._chatOnDiagramLoad = () => {
        if (entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
      };
      // img load events do not bubble, so capture phase is required to keep tail-follow pinned.
      stream.addEventListener('load', (ev) => {
        if (ev.target && ev.target.tagName === 'IMG' && entry.chat && entry.chat.tailFollow) {
          scrollToBottom(entry);
        }
      }, true);
      latestBtn.addEventListener('click', () => {
        if (!entry.chat) return;
        entry.chat.tailFollow = true;
        scrollToBottom(entry);
      });
      if (promptDock) promptDock.ensureDom(entry);
      if (composer) composer.ensureDom(entry);
      return entry.chat;
    }

    function ensurePaneToggle(entry) {
      if (!entry || entry.paneToggle) return entry ? entry.paneToggle : null;
      const head = entry.pane.querySelector('.pane-head');
      if (!head) return null;
      const seg = makeToggleGroup('pane-view-toggle', 'Pane view mode', false, (mode) => setEntryMode(entry.id, mode));
      seg.hidden = true;
      const acts = head.querySelector('.pane-acts');
      if (acts) head.insertBefore(seg, acts);
      else head.append(seg);
      entry.paneToggle = seg;
      return seg;
    }

    function collectOpenFolds(chat) {
      const keys = new Set();
      for (const el of chat.stream.querySelectorAll('details[open]')) {
        const key = el.dataset.runKey || el.dataset.stepId || el.dataset.foldKey;
        if (key) keys.add(key);
      }
      chat.openFolds = keys;
      return keys;
    }

    function chatRunApi() {
      return window.DASH_TERM_CHAT_RUN;
    }

    function pageStatusElFor(entry) {
      return chatRunApi().buildPageStatusEl(document, entry && entry.chat, () => {
        if (!entry.chat) return;
        entry.chat.olderError = false;
        loadOlder(entry);
      });
    }

    function syncPageStatusEl(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      const cur = chat.stream.querySelector('.chat-page-status');
      const next = pageStatusElFor(entry);
      if (cur && next) cur.replaceWith(next);
      else if (cur && !next) cur.remove();
      else if (!cur && next) chat.stream.prepend(next);
    }

    function renderChat(entry, opts = {}) {
      const chat = ensureChatDom(entry);
      if (!chat) return;
      const openKeys = collectOpenFolds(chat);
      const prevScrollTop = chat.stream.scrollTop;
      const anchor = opts.anchor || null;
      if (!chat.events.length && !chat.pending.length) {
        chat.stream.textContent = '';
        chat.stream.append(chatRunApi().buildEmptyEl(
          document, chat, () => setEntryMode(entry.id, 'terminal', { forceFocus: true }),
        ));
        if (typeof actions.onChatRender === 'function') actions.onChatRender(entry);
        return;
      }
      const statusEl = pageStatusElFor(entry);
      const turnEnded = isTurnEnded(entry);
      chat.lastTurnEnded = turnEnded;
      const mdOpts = { sessionId: entry.id, onOpenLightbox: openLightbox, openKeys, turnEnded };
      const frag = chat.events.length
        ? window.DASH_TERM_CHAT_MD.renderEventGroups(document, chat.events, mdOpts)
        : document.createDocumentFragment();
      for (const p of chat.pending) {
        const el = window.DASH_TERM_CHAT_MD.renderUserBubble(document, p, mdOpts);
        el.classList.add('chat-ububble-pending');
        el.dataset.pendingId = p.id;
        el.dataset.groupKey = `up:${p.id}`;
        el.dataset.groupSig = `p:${p.id}:${p.sig}`;
        el.setAttribute('aria-busy', 'true');
        frag.append(el);
      }
      const drawApi = window.DASH_TERM_CHAT_DRAW;
      if (drawApi && typeof drawApi.reconcileStream === 'function') {
        const curStatus = chat.stream.querySelector('.chat-page-status');
        if (curStatus) curStatus.remove();
        drawApi.reconcileStream(chat.stream, frag);
      } else {
        chat.stream.textContent = '';
        chat.stream.append(frag);
      }
      if (statusEl) chat.stream.prepend(statusEl);
      if (drawApi && typeof drawApi.observe === 'function') {
        drawApi.observe(chat.stream, entry);
      }
      if (chat.tailFollow) {
        scrollToBottom(entry);
      } else {
        chat.programmaticScroll = true;
        if (anchor) chatRunApi().restoreScrollAnchor(chat.stream, anchor);
        else chat.stream.scrollTop = prevScrollTop;
        recordStreamMetrics(chat);
        chat.programmaticScroll = false;
        syncTailFollowUi(entry);
      }
      if (typeof actions.onChatRender === 'function') actions.onChatRender(entry);
    }

    function stopPolling(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      if (chat.pollTimer !== null) {
        window.clearTimeout(chat.pollTimer);
        chat.pollTimer = null;
      }
      chat.pollSeq += 1;
      chat.pollInFlight = false;
      chat.olderSeq += 1;
      const wasOlderLoading = chat.olderLoading;
      chat.olderLoading = false;
      if (wasOlderLoading) syncPageStatusEl(entry);
    }

    function canPoll(entry) {
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      if (!state.unlocked || state.unloading) return false;
      if (document.hidden || document.visibilityState === 'hidden') return false;
      if (!isChatOpen(entry)) return false;
      return actions.isEntryVisible(entry);
    }

    function scheduleNextPoll(entry) {
      if (!canPoll(entry)) return;
      const chat = entry.chat;
      if (chat.pollTimer !== null) window.clearTimeout(chat.pollTimer);
      const delay = pollIntervalFor(entry);
      if (delay === POLL_AFTER_SEND_MS && chat.fastPollsLeft > 0) chat.fastPollsLeft -= 1;
      chat.pollTimer = window.setTimeout(() => {
        chat.pollTimer = null;
        if (canPoll(entry)) pollOnce(entry);
      }, delay);
    }

    function loadOlder(entry) {
      if (!canPoll(entry)) return Promise.resolve({ loaded: false, error: false, reset: false, hasMore: false, beforeCursor: null });
      const chat = ensureChatDom(entry);
      if (chat.olderLoading && chat.olderPromise) return chat.olderPromise;
      if (!chat.hasMore || !chat.beforeCursor) {
        return Promise.resolve({ loaded: false, error: false, reset: false, hasMore: Boolean(chat.hasMore), beforeCursor: chat.beforeCursor });
      }
      const seq = (chat.olderSeq += 1);
      chat.olderLoading = true;
      chat.olderError = false;
      syncPageStatusEl(entry);
      const url = `/api/terms/${encodeURIComponent(entry.id)}/chat?before=${encodeURIComponent(chat.beforeCursor)}`;
      const p = (async () => {
        const res = { loaded: false, error: false, reset: false, hasMore: Boolean(chat.hasMore), beforeCursor: chat.beforeCursor };
        let data;
        try {
          data = await actions.fetchJson(url);
        } catch {
          if (seq !== chat.olderSeq || entry.disposed || state.tabs.get(entry.id) !== entry) return res;
          chat.olderLoading = false;
          if (!state.unlocked || state.unloading) { syncPageStatusEl(entry); return res; }
          chat.olderError = true;
          syncPageStatusEl(entry);
          return Object.assign(res, { error: true });
        }
        if (seq !== chat.olderSeq || entry.disposed || state.tabs.get(entry.id) !== entry) return res;
        chat.olderLoading = false;
        chat.olderError = false;
        if (!state.unlocked || state.unloading) { syncPageStatusEl(entry); return res; }
        if (data && typeof data === 'object') {
          if (data.reset) {
            chat.pollSeq += 1;
            chat.pollInFlight = false;
            chat.emptyReason = null;
            chat.errBanner.hidden = true;
            chat.errBanner.textContent = '';
            if (chat.composer && typeof data.paneId === 'string' && data.paneId) chat.composer.paneId = data.paneId;
            if (chat.openFolds) chat.openFolds.clear();
            chat.events = Array.isArray(data.events) ? data.events.slice() : [];
            if (typeof data.cursor === 'string' && data.cursor) chat.cursor = data.cursor;
            chat.hasMore = Object.prototype.hasOwnProperty.call(data, 'hasMore') ? Boolean(data.hasMore) : null;
            chat.beforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
            chat.tailFollow = true;
            renderChat(entry);
            if (promptDock && Object.prototype.hasOwnProperty.call(data, 'prompt')) promptDock.applyPrompt(entry, data.prompt);
            if (composer) composer.syncAgentState(entry);
            scheduleNextPoll(entry);
            return { loaded: true, error: false, reset: true, hasMore: Boolean(chat.hasMore), beforeCursor: chat.beforeCursor };
          }
          const anchor = chatRunApi().captureScrollAnchor(chat.stream);
          if (Array.isArray(data.events) && chat.pending.length) {
            for (const ev of data.events) {
              if (ev && ev.kind === 'user' && ev.id) {
                for (const p of chat.pending) p.knownUserIds.add(ev.id);
              }
            }
          }
          chat.events = mergeChatEvents(data.events, chat.events, false);
          chat.hasMore = Object.prototype.hasOwnProperty.call(data, 'hasMore') ? Boolean(data.hasMore) : false;
          chat.beforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
          chat.tailFollow = false;
          renderChat(entry, { anchor });
          return { loaded: true, error: false, reset: false, hasMore: Boolean(chat.hasMore), beforeCursor: chat.beforeCursor };
        }
        return res;
      })().finally(() => {
        if (chat.olderPromise === p) chat.olderPromise = null;
      });
      chat.olderPromise = p;
      return p;
    }

    async function pollOnce(entry) {
      if (!canPoll(entry)) return;
      const chat = ensureChatDom(entry);
      if (chat.pollInFlight) return;
      const seq = (chat.pollSeq += 1);
      chat.pollInFlight = true;
      const hadCursor = Boolean(chat.cursor);
      const qs = hadCursor ? `cursor=${encodeURIComponent(chat.cursor)}` : 'tail=1';
      const url = `/api/terms/${encodeURIComponent(entry.id)}/chat?${qs}`;
      let data;
      try {
        data = await actions.fetchJson(url);
      } catch (err) {
        if (seq !== chat.pollSeq || entry.disposed || state.tabs.get(entry.id) !== entry) return;
        chat.pollInFlight = false;
        if (!state.unlocked || state.unloading) return;
        chat.loadedOnce = true;
        const kind = chatRunApi().classifyChatError(err);
        if (kind === 'no-transcript' || kind === 'chat-unsupported') {
          chat.emptyReason = kind;
          chat.errBanner.hidden = true;
          chat.errBanner.textContent = '';
        } else {
          chat.emptyReason = null;
          chat.errBanner.textContent = err && err.message ? err.message : 'Could not load chat transcript.';
          chat.errBanner.hidden = false;
        }
        renderChat(entry);
        if (kind !== 'chat-unsupported') scheduleNextPoll(entry);
        return;
      }
      if (seq !== chat.pollSeq || entry.disposed || state.tabs.get(entry.id) !== entry) return;
      if (!state.unlocked || state.unloading) { chat.pollInFlight = false; return; }
      chat.loadedOnce = true;
      chat.emptyReason = null;
      chat.errBanner.hidden = true;
      chat.errBanner.textContent = '';
      if (data && typeof data === 'object') {
        if (chat.composer && typeof data.paneId === 'string' && data.paneId) {
          chat.composer.paneId = data.paneId;
        }
        const isReset = Boolean(data.reset);
        const nextEvents = mergeChatEvents(chat.events, data.events, isReset);
        if (isReset || !hadCursor) {
          if (isReset) {
            chat.olderSeq += 1;
            chat.olderLoading = false;
            chat.olderError = false;
            chat.tailFollow = true;
            if (chat.openFolds) chat.openFolds.clear();
          }
          chat.hasMore = Object.prototype.hasOwnProperty.call(data, 'hasMore') ? Boolean(data.hasMore) : null;
          chat.beforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
        }
        chat.events = nextEvents;
        const pendingRemoved = composerApi && typeof composerApi.reconcilePending === 'function'
          ? composerApi.reconcilePending(chat)
          : false;
        const expiredRemoved = window.DASH_TERM_CHAT_PENDING
          ? window.DASH_TERM_CHAT_PENDING.clearExpiredPending(chat, seq)
          : false;
        const changed = isReset || pendingRemoved || expiredRemoved || Boolean(chat.lastTurnEnded) !== isTurnEnded(entry)
          || (Array.isArray(data.events) && data.events.length > 0) || (!chat.events.length && !chat.pending.length);
        if (typeof data.cursor === 'string' && data.cursor) chat.cursor = data.cursor;
        if (changed) renderChat(entry);
        if (promptDock && Object.prototype.hasOwnProperty.call(data, 'prompt')) {
          promptDock.applyPrompt(entry, data.prompt);
        }
      }
      if (composer) composer.syncAgentState(entry);
      chat.pollInFlight = false;
      if (chat.pollRefreshQueued) {
        chat.pollRefreshQueued = false;
        if (canPoll(entry)) pollOnce(entry);
        return;
      }
      scheduleNextPoll(entry);
    }

    function syncEntrySurface(entry) {
      if (!entry || entry.disposed) return;
      const open = isChatOpen(entry);
      const chat = ensureChatDom(entry);
      entry.pane.classList.toggle('is-chat-open', open);
      if (chat) chat.wrap.hidden = !open;
      if (entry.adapter && typeof entry.adapter.setSurfaceHidden === 'function') {
        entry.adapter.setSurfaceHidden(open);
      }
      if (promptDock && chat) promptDock.render(entry);
      if (composer && chat) {
        if (!state.unlocked || state.unloading) composer.cancelUploads(entry, true);
        composer.render(entry);
      }
      if (open && chat) {
        if (chat.tailFollow) scrollToBottom(entry);
        else syncTailFollowUi(entry);
      }
      if (canPoll(entry)) {
        if (!chat.pollInFlight && (!chat.loadedOnce || chat.pollTimer === null)) {
          stopPolling(entry);
          pollOnce(entry);
        }
      } else {
        stopPolling(entry);
      }
    }

    function syncToggles() {
      const activeSession = sessionOf(state.activeId);
      const activeEntry = state.activeId ? state.tabs.get(state.activeId) : null;
      const showDesktop = Boolean(!state.splitIds && !state.phoneLayout && state.unlocked && isChatSupported(activeSession));
      const showMobile = Boolean(state.phoneLayout && state.unlocked && isChatSupported(activeSession));
      if (els.viewToggle) {
        els.viewToggle.hidden = !showDesktop;
        if (showDesktop) setToggleState(els.viewToggle, isChatOpen(activeEntry) ? 'chat' : 'terminal');
      }
      if (els.mobileViewToggle) {
        els.mobileViewToggle.hidden = !showMobile;
        if (showMobile) setToggleState(els.mobileViewToggle, isChatOpen(activeEntry) ? 'chat' : 'terminal');
      }
      for (const entry of state.tabs.values()) {
        const seg = ensurePaneToggle(entry);
        if (!seg) continue;
        const session = sessionOf(entry.id);
        const showPane = Boolean(state.splitIds && isChatSupported(session));
        seg.hidden = !showPane;
        if (showPane) setToggleState(seg, isChatOpen(entry) ? 'chat' : 'terminal');
      }
    }

    function syncAll() {
      for (const entry of state.tabs.values()) syncEntrySurface(entry);
      syncToggles();
    }

    function setEntryMode(id, mode, opts = {}) {
      const session = sessionOf(id);
      const entry = state.tabs.get(id);
      const next = mode === 'chat' ? 'chat' : 'terminal';
      if (!entry || (next === 'chat' && !isChatSupported(session))) return false;
      const changed = entry.viewMode !== next;
      entry.viewMode = next;
      syncEntrySurface(entry);
      syncToggles();
      if (typeof actions.syncTouchBar === 'function') actions.syncTouchBar();
      if (changed && typeof actions.onChatModeChange === 'function') actions.onChatModeChange(entry);
      if (next === 'terminal' && changed) {
        if (typeof actions.fitAndResize === 'function') actions.fitAndResize(entry);
        if (!state.openModal && state.activeId === id) {
          if (opts.forceFocus && entry.adapter && typeof entry.adapter.focusQuiet === 'function') {
            entry.adapter.focusQuiet();
          } else if (typeof actions.focusEntry === 'function') {
            actions.focusEntry(entry);
          }
        }
      }
      return true;
    }

    function toggleActiveMode() {
      if (!state.activeId || state.openModal) return false;
      const session = sessionOf(state.activeId);
      const entry = state.tabs.get(state.activeId);
      if (!entry || !isChatSupported(session)) return false;
      return setEntryMode(state.activeId, isChatOpen(entry) ? 'terminal' : 'chat');
    }

    function handleShortcut(ev) {
      if (state.openModal) return false;
      const isMac = window.CT_TERM_PREFS.isMacPlatform(window);
      if (!isChatToggleShortcut(ev, isMac)) return false;
      if (!toggleActiveMode()) return false;
      ev.preventDefault();
      ev.stopPropagation();
      return true;
    }

    function wireToggleEl(container, compact) {
      if (!container) return;
      if (!container.querySelector('button[data-view-mode]')) {
        const built = makeToggleGroup(compact ? 'mobile-view-seg' : 'desktop-view-seg', 'View mode', compact, (mode) => {
          if (state.activeId) setEntryMode(state.activeId, mode);
        });
        container.replaceChildren(...built.childNodes);
      }
      for (const btn of container.querySelectorAll('button[data-view-mode]')) {
        btn.addEventListener('click', (ev) => {
          ev.stopPropagation();
          if (state.activeId) setEntryMode(state.activeId, btn.dataset.viewMode);
        });
      }
    }

    wireToggleEl(els.viewToggle, false);
    wireToggleEl(els.mobileViewToggle, true);

    const onVisibilityChange = () => {
      if (document.hidden || document.visibilityState === 'hidden') {
        for (const entry of state.tabs.values()) stopPolling(entry);
      } else {
        for (const entry of state.tabs.values()) {
          if (canPoll(entry)) pollOnce(entry);
        }
      }
    };
    document.addEventListener('visibilitychange', onVisibilityChange);

    const onViewportResize = () => {
      for (const entry of state.tabs.values()) {
        if (!isChatOpen(entry)) continue;
        if (composer) composer.syncInputHeight(entry);
        if (entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
      }
    };
    const syncAfterFontSize = () => {
      for (const entry of state.tabs.values()) {
        if (!isChatOpen(entry)) continue;
        if (composer) composer.syncInputHeight(entry);
        if (entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
      }
    };
    window.addEventListener('resize', onViewportResize);

    return {
      isChatSupported,
      isChatOpen,
      isEntryChatMode,
      isActiveChatMode,
      initEntry: (entry, session) => {
        entry.viewMode = resolveInitialMode(session, undefined, window.location.search);
        ensureChatDom(entry);
        ensurePaneToggle(entry);
      },
      disposeEntry: (entry) => {
        stopPolling(entry);
        if (entry.chat && entry.chat.resizeObserver) {
          entry.chat.resizeObserver.disconnect();
          entry.chat.resizeObserver = null;
        }
        if (composer) composer.cancelUploads(entry, false);
      },
      syncEntrySurface,
      syncToggles,
      syncAll,
      syncAgentState: (entry) => {
        if (!entry) return;
        if (composer) composer.syncAgentState(entry);
        const chat = entry.chat;
        if (chat && chat.loadedOnce && !entry.disposed && state.tabs.get(entry.id) === entry && state.unlocked && !state.unloading && isChatOpen(entry) && Boolean(chat.lastTurnEnded) !== isTurnEnded(entry)) renderChat(entry);
      },
      stageChatFiles: (id, files) => {
        const entry = state.tabs.get(id);
        if (composer && entry) return composer.stageFiles(entry, files);
      },
      openChatAttach: (id) => {
        const entry = state.tabs.get(id);
        if (composer && entry) composer.openAttach(entry);
      },
      getChatSearchState: (id) => {
        const entry = state.tabs.get(id);
        const chat = entry && entry.chat;
        if (!chat || !isChatOpen(entry)) return null;
        return {
          id,
          stream: chat.stream,
          hasMore: Boolean(chat.loadedOnce && chat.hasMore && chat.beforeCursor),
          beforeCursor: chat.beforeCursor || null,
          olderLoading: Boolean(chat.olderLoading),
          olderError: Boolean(chat.olderError),
          loadedOnce: Boolean(chat.loadedOnce),
        };
      },
      loadOlderPage: (id) => {
        const entry = state.tabs.get(id);
        if (!entry || !isChatOpen(entry)) return Promise.resolve({ loaded: false, error: false, reset: false, hasMore: false, beforeCursor: null });
        return loadOlder(entry);
      },
      setEntryMode,
      toggleActiveMode,
      handleShortcut,
      handlePromptKeydown: (ev) => {
        if (state.openModal || !state.activeId) return false;
        const activeEntry = state.tabs.get(state.activeId);
        return Boolean(promptDock && activeEntry && promptDock.handleKeydown(activeEntry, ev));
      },
      openLightbox,
      closeLightbox,
      handleEscape: () => {
        if (closeLightbox(true)) return true;
        const activeEntry = state.activeId ? state.tabs.get(state.activeId) : null;
        return Boolean(composer && activeEntry && composer.handleEscape(activeEntry));
      },
      syncInputHeights: onViewportResize,
      syncAfterFontSize,
      cleanup: () => {
        document.removeEventListener('visibilitychange', onVisibilityChange);
        lightbox.cleanup();
        window.removeEventListener('resize', onViewportResize);
      },
    };
  }

  window.DASH_TERM_CHAT = Object.freeze({
    POLL_WORKING_MS,
    POLL_IDLE_MS,
    POLL_AFTER_SEND_MS,
    POLL_AFTER_SEND_WINDOW_MS,
    POLL_AFTER_SEND_MAX,
    TAIL_THRESHOLD_PX,
    isNearBottom,
    isChatSupported,
    resolveInitialMode,
    isChatToggleShortcut,
    mergeChatEvents,
    collectChatEls,
    createTermChat,
  });
})();
