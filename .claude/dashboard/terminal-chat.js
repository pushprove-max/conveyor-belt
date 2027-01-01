// SPDX-License-Identifier: Apache-2.0
// Live Chat transcript overlay, [Chat | Terminal] toggles, Cmd/Ctrl+Shift+J shortcut,
// cursor polling (1.5 s working / 5 s idle, paused when hidden), and image zoom lightbox for /terminal.
(() => {
  'use strict';

  const {
    POLL_WORKING_MS,
    POLL_IDLE_MS,
    POLL_AFTER_SEND_MS,
    POLL_AFTER_SEND_WINDOW_MS,
    POLL_AFTER_SEND_MAX,
    TAIL_THRESHOLD_PX,
    isNearBottom,
    createChatScroll,
    isChatSupported,
    resolveInitialMode,
    isChatToggleShortcut,
    collectChatEls,
    makeToggleGroup,
    setToggleState,
  } = window.DASH_TERM_CHAT_MODE;

  const mergeChatEvents = window.DASH_TERM_CHAT_RUN.mergeChatEvents;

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

    function isDrawStale(entry) {
      return Boolean(entry.chat.lastTurnEnded) !== isTurnEnded(entry) || Boolean(entry.chat.lastCanPlan) !== actions.canPlan(entry);
    }

    function pollIntervalFor(entry) {
      const chat = entry && entry.chat;
      if (chat && chat.pending.length > 0 && chat.fastPollsLeft > 0 && Date.now() < chat.fastPollUntil) {
        return POLL_AFTER_SEND_MS;
      }
      return agentStateOf(entry) === 'working' ? POLL_WORKING_MS : POLL_IDLE_MS;
    }

    const chatScroll = createChatScroll({
      getTabs: () => state.tabs,
      getActiveId: () => state.activeId,
      isChatOpen,
      isUnlocked: () => state.unlocked,
      hasOpenModal: () => state.openModal,
      loadOlder: (entry) => loadOlder(entry),
      getRunApi: chatRunApi,
    });
    const {
      syncTailFollowUi,
      recordStreamMetrics,
      captureAnchor,
      clearUserScrollIntent,
      hasHeightChanged,
      scrollToBottom,
      reconcileScroll,
    } = chatScroll;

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

    function clearTimer(id) {
      window.clearTimeout(id);
    }

    function addPendingMessage(entry, item) {
      const chat = ensureChatDom(entry);
      if (!chat) return null;
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      chat.pendingSeq += 1;
      const id = `pending:${chat.pendingSeq}`;
      const knownUserIds = new Set();
      for (const ev of chat.events) {
        if (ev && ev.kind === 'user' && ev.id) knownUserIds.add(ev.id);
      }
      const text = typeof item.text === 'string' ? item.text : '';
      const isCommand = Boolean(pendingApi && pendingApi.isSlashCommand(text));
      const isSessionReset = Boolean(pendingApi && pendingApi.isSessionResetCommand(text));
      const afterSessionReset = chat.pending.some((p) => p && p.isSessionReset);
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
        sentAtMs: Date.now(),
        acceptedAtMs: 0,
        isCommand,
        isSessionReset,
        afterSessionReset,
        sentBeforeSessionReset: false,
        commandExpireAtMs: 0,
        commandTimer: null,
        text,
        attachments: atts,
        knownUserIds,
        sig: `${atts.map((a) => (a && a.path) || '').join(',')}|${text.length}|${isCommand ? 1 : 0}`,
      });
      chat.tailFollow = true;
      clearUserScrollIntent(chat);
      chat.scrollAnchor = null;
      renderChat(entry);
      return id;
    }

    function removePendingMessage(entry, pendingId) {
      const chat = entry && entry.chat;
      if (!chat || !pendingId) return;
      const idx = chat.pending.findIndex((p) => p.id === pendingId);
      if (idx < 0) return;
      const [removed] = chat.pending.splice(idx, 1);
      window.DASH_TERM_CHAT_PENDING?.clearPendingTimer(removed, clearTimer);
      if (removed && removed.isSessionReset && !removed.accepted && !chat.pending.some((p) => p && p.isSessionReset && p.accepted)) {
        chat.pendingSessionResetAt = 0;
      }
      if (!chat.pending.length) {
        chat.fastPollUntil = 0;
        chat.fastPollsLeft = 0;
      }
      renderChat(entry);
    }

    function acceptPendingMessage(entry, pendingId) {
      const chat = entry && entry.chat;
      if (!chat || !pendingId) return false;
      const idx = chat.pending.findIndex((item) => item.id === pendingId);
      if (idx < 0) return false;
      const p = chat.pending[idx];
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      const agent = agentStatusOf(entry);
      const now = Date.now();
      p.accepted = true;
      p.acceptedAtMs = now;
      p.sawWorking = Boolean(composerApi && agent && composerApi.isWorkingState(agent.state));
      p.acceptedDoneAt = agent && agent.state === 'done' && agent.doneAt ? agent.doneAt : '';
      p.expireAfterPoll = false;
      p.expireAfterPollSeq = 0;
      if (p.isSessionReset) {
        chat.pendingSessionResetAt = now;
        for (let i = 0; i < idx; i += 1) chat.pending[i].sentBeforeSessionReset = true;
      }
      if (p.isCommand && pendingApi) {
        pendingApi.clearPendingTimer(p, clearTimer);
        p.commandExpireAtMs = now + pendingApi.PENDING_COMMAND_TTL_MS;
        p.commandTimer = window.setTimeout(() => {
          p.commandTimer = null;
          if (entry.disposed) return;
          removePendingMessage(entry, p.id);
        }, pendingApi.PENDING_COMMAND_TTL_MS);
      }
      return Boolean(p.isCommand);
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

    function clearSendWorking(entry) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      if (!pendingApi || !entry || !entry.chat) return false;
      return pendingApi.clearSendWorkingState(entry.chat, (id) => window.clearTimeout(id));
    }

    function startSendWorking(entry) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      const chat = entry && entry.chat;
      if (!pendingApi || !chat) return;
      clearSendWorking(entry);
      const sw = pendingApi.createSendWorking(Date.now(), entry.programStatusSeq || 0);
      sw.timer = window.setTimeout(() => {
        if (chat.sendWorking !== sw) return;
        chat.sendWorking = null;
        if (!entry.disposed && composer) composer.render(entry);
      }, pendingApi.SEND_WORKING_WINDOW_MS);
      chat.sendWorking = sw;
    }

    function clearSendWorkingIfNewer(entry) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      const chat = entry && entry.chat;
      if (!pendingApi || !chat || !chat.sendWorking) return false;
      const now = Date.now();
      if (now >= chat.sendWorking.until || pendingApi.isStateNewerThanSend(chat.sendWorking, sessionOf(entry.id), entry)) {
        return clearSendWorking(entry);
      }
      return false;
    }

    function isSendWorking(entry) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      const chat = entry && entry.chat;
      if (!pendingApi || !chat || !chat.sendWorking) return false;
      if (pendingApi.isSendWorkingActive(chat, Date.now())) return true;
      clearSendWorking(entry);
      return false;
    }

    const composerApi = window.DASH_TERM_CHAT_COMPOSER;
    const composer = composerApi ? composerApi.createTermChatComposer({
      state,
      actions,
      sessionOf,
      isChatOpen,
      agentStateOf,
      isSendWorking,
      openLightbox,
      onSendStart: (entry, item) => addPendingMessage(entry, item),
      onSendAccepted: (entry, pendingId) => {
        const isCommand = acceptPendingMessage(entry, pendingId);
        if (!isCommand) startSendWorking(entry);
        startAfterSendPolling(entry);
      },
      onSendFailed: (entry, pendingId) => removePendingMessage(entry, pendingId),
      onAgentTurnState: (entry, st, healthy) => markPendingTurnState(entry, st, healthy),
      onAfterSend: (entry) => refreshSoon(entry),
      onQueueChange: (entry) => { if (typeof actions.onChatStatusChange === 'function') actions.onChatStatusChange(entry); },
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
      const streamInner = document.createElement('div');
      streamInner.className = 'chat-stream-inner';
      const empty = document.createElement('div');
      empty.className = 'chat-empty';
      empty.textContent = 'Loading transcript…';
      streamInner.append(empty);
      stream.append(streamInner);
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
        streamInner,
        latestBtn,
        events: [],
        pending: [],
        pendingSeq: 0,
        archivedEvents: [],
        agentSessionId: null,
        newSessionAt: '',
        pendingSessionResetAt: 0,
        usage: null,
        sendWorking: null,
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
        lastInnerHeight: 0,
        scrollAnchor: null,
        userUpUntil: 0,
        userMoveUntil: 0,
        scrollbarDrag: false,
        touchY: null,
        touchX: null,
        resizeObserver: null,
        openFolds: new Set(),
        promptState: promptDock ? promptDock.createPromptState() : null,
        composer: composer ? composer.createComposerState() : null,
      };
      chatScroll.bind(entry);
      latestBtn.addEventListener('click', () => {
        if (!entry.chat) return;
        entry.chat.tailFollow = true;
        clearUserScrollIntent(entry.chat);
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
      for (const el of chat.streamInner.querySelectorAll('details[open]')) {
        const key = chatRunApi().foldKeyOf(el);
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
      if (!chat || !chat.streamInner) return;
      const cur = chat.streamInner.querySelector('.chat-page-status');
      const next = pageStatusElFor(entry);
      if (cur && next) cur.replaceWith(next);
      else if (cur && !next) cur.remove();
      else if (!cur && next) chat.streamInner.prepend(next);
    }

    function renderChat(entry, opts = {}) {
      const chat = ensureChatDom(entry);
      if (!chat) return;
      const openKeys = collectOpenFolds(chat);
      if (opts.anchor) chat.scrollAnchor = opts.anchor;
      else if (!chat.tailFollow && (!chat.scrollAnchor || !hasHeightChanged(chat))) captureAnchor(chat);
      if (!chat.events.length && !chat.pending.length) {
        chat.streamInner.textContent = '';
        chat.streamInner.append(chatRunApi().buildEmptyEl(
          document, chat, () => setEntryMode(entry.id, 'terminal', { forceFocus: true }),
        ));
        chat.scrollAnchor = null;
        recordStreamMetrics(chat);
        syncTailFollowUi(entry);
        if (typeof actions.onChatRender === 'function') actions.onChatRender(entry);
        return;
      }
      const statusEl = pageStatusElFor(entry);
      const turnEnded = isTurnEnded(entry);
      chat.lastTurnEnded = turnEnded;
      chat.lastCanPlan = actions.canPlan(entry);
      const session = sessionOf(entry.id);
      const mdOpts = {
        sessionId: entry.id,
        sessionHost: session && session.host,
        sessionRepo: session && session.repo,
        onOpenLightbox: openLightbox,
        openKeys,
        turnEnded,
        pending: chat.pending,
        onSendToPlan: chat.lastCanPlan ? (path, opener) => actions.openPlanSend(entry.id, path, opener) : null,
      };
      const frag = window.DASH_TERM_CHAT_MD.renderEventGroups(document, chat.events, mdOpts);
      const drawApi = window.DASH_TERM_CHAT_DRAW;
      if (drawApi && typeof drawApi.reconcileStream === 'function') {
        const curStatus = chat.streamInner.querySelector('.chat-page-status');
        if (curStatus) curStatus.remove();
        drawApi.reconcileStream(chat.streamInner, frag);
      } else {
        chat.streamInner.textContent = '';
        chat.streamInner.append(frag);
      }
      window.DASH_TERM_CHAT_PLAN.refreshPlanCards(chat.streamInner);
      if (statusEl) chat.streamInner.prepend(statusEl);
      if (drawApi && typeof drawApi.observe === 'function') {
        drawApi.observe(chat.stream, entry);
      }
      reconcileScroll(entry, { force: true, shiftWithoutRects: Boolean(opts.shiftWithoutRects) });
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

    function applyChatReset(chat, data, prevEvents, nextEvents) {
      const pendingApi = window.DASH_TERM_CHAT_PENDING;
      const prevAgentSid = chat.agentSessionId;
      const nextAgentSid = typeof data.agentSessionId === 'string' && data.agentSessionId ? data.agentSessionId : null;
      if (nextAgentSid) chat.agentSessionId = nextAgentSid;
      const hadSessionResetCmd = Boolean(chat.pendingSessionResetAt);
      chat.pendingSessionResetAt = 0;
      const isNew = pendingApi && pendingApi.isNewSessionReset({
        isReset: true, hadSessionResetCmd, prevAgentSid, nextAgentSid, nextEvents,
      });
      if (isNew && prevEvents.length) {
        chat.archivedEvents = chat.archivedEvents.concat(prevEvents);
      }
      if (nextEvents.length) chat.newSessionAt = '';
      else if (isNew) chat.newSessionAt = new Date().toISOString();
      return pendingApi ? pendingApi.reconcilePendingOnReset(chat, nextEvents, clearTimer) : false;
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
            const prevEvents = chat.events;
            chat.events = Array.isArray(data.events) ? data.events.slice() : [];
            applyChatReset(chat, data, prevEvents, chat.events);
            if (composerApi && typeof composerApi.reconcilePending === 'function') composerApi.reconcilePending(chat, clearTimer);
            window.DASH_TERM_CHAT_PENDING?.clearExpiredPending(chat, chat.pollSeq, Date.now(), clearTimer);
            chat.usage = data.usage && typeof data.usage === 'object' ? data.usage : null;
            if (typeof data.cursor === 'string' && data.cursor) chat.cursor = data.cursor;
            chat.hasMore = Object.prototype.hasOwnProperty.call(data, 'hasMore') ? Boolean(data.hasMore) : null;
            chat.beforeCursor = typeof data.beforeCursor === 'string' && data.beforeCursor ? data.beforeCursor : null;
            chat.tailFollow = true;
            renderChat(entry);
            if (typeof actions.onChatStatusChange === 'function') actions.onChatStatusChange(entry);
            if (promptDock && Object.prototype.hasOwnProperty.call(data, 'prompt')) promptDock.applyPrompt(entry, data.prompt);
            clearSendWorkingIfNewer(entry);
            if (composer) composer.syncAgentState(entry);
            scheduleNextPoll(entry);
            return { loaded: true, error: false, reset: true, hasMore: Boolean(chat.hasMore), beforeCursor: chat.beforeCursor };
          }
          const anchor = chatRunApi().captureScrollAnchor(chat.stream, chat.streamInner);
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
          renderChat(entry, { anchor, shiftWithoutRects: true });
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
          const resetToEmpty = kind === 'no-transcript' && (Boolean(chat.pendingSessionResetAt) || chat.events.length > 0);
          chat.emptyReason = kind;
          chat.errBanner.hidden = true;
          chat.errBanner.textContent = '';
          if (resetToEmpty) {
            const prevEvents = chat.events;
            chat.events = [];
            chat.cursor = null;
            chat.hasMore = null;
            chat.beforeCursor = null;
            chat.olderSeq += 1;
            chat.olderLoading = false;
            chat.olderError = false;
            chat.usage = null;
            chat.tailFollow = true;
            if (chat.openFolds) chat.openFolds.clear();
            applyChatReset(chat, {}, prevEvents, []);
            window.DASH_TERM_CHAT_PENDING?.clearExpiredPending(chat, seq, Date.now(), clearTimer);
            clearSendWorkingIfNewer(entry);
            if (composer) composer.syncAgentState(entry);
          }
        } else {
          chat.emptyReason = null;
          chat.errBanner.textContent = err && err.message ? err.message : 'Could not load chat transcript.';
          chat.errBanner.hidden = false;
        }
        renderChat(entry);
        if (typeof actions.onChatStatusChange === 'function') actions.onChatStatusChange(entry);
        if (kind !== 'chat-unsupported') scheduleNextPoll(entry);
        return;
      }
      if (seq !== chat.pollSeq || entry.disposed || state.tabs.get(entry.id) !== entry) return;
      if (!state.unlocked || state.unloading) { chat.pollInFlight = false; return; }
      const prevErr = !chat.errBanner.hidden || chat.emptyReason === 'chat-unsupported';
      chat.loadedOnce = true;
      chat.emptyReason = null;
      chat.errBanner.hidden = true;
      chat.errBanner.textContent = '';
      if (data && typeof data === 'object') {
        if (chat.composer && typeof data.paneId === 'string' && data.paneId) {
          chat.composer.paneId = data.paneId;
        }
        const isReset = Boolean(data.reset);
        const prevEvents = chat.events;
        const prevUsage = chat.usage;
        if (data.usage && typeof data.usage === 'object') chat.usage = data.usage;
        else if (isReset) chat.usage = null;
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
        let resetRemoved = false;
        if (isReset) {
          resetRemoved = applyChatReset(chat, data, prevEvents, nextEvents);
        } else {
          if (typeof data.agentSessionId === 'string' && data.agentSessionId) chat.agentSessionId = data.agentSessionId;
          if (nextEvents.length && chat.newSessionAt) chat.newSessionAt = '';
        }
        const pendingRemoved = composerApi && typeof composerApi.reconcilePending === 'function'
          ? composerApi.reconcilePending(chat, clearTimer)
          : false;
        const expiredRemoved = window.DASH_TERM_CHAT_PENDING
          ? window.DASH_TERM_CHAT_PENDING.clearExpiredPending(chat, seq, Date.now(), clearTimer)
          : false;
        const changed = isReset || resetRemoved || pendingRemoved || expiredRemoved || isDrawStale(entry)
          || (Array.isArray(data.events) && data.events.length > 0) || (!chat.events.length && !chat.pending.length);
        if (typeof data.cursor === 'string' && data.cursor) chat.cursor = data.cursor;
        if (changed) renderChat(entry);
        chatRunApi().updateActiveTimes(chat.streamInner, Date.now());
        if (isReset || prevErr || prevUsage !== chat.usage) actions.onChatStatusChange?.(entry);
        if (promptDock && Object.prototype.hasOwnProperty.call(data, 'prompt')) {
          promptDock.applyPrompt(entry, data.prompt);
        }
      }
      clearSendWorkingIfNewer(entry);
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
        else reconcileScroll(entry);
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
      const showMobile = Boolean(state.phoneLayout && state.unlocked && activeSession);
      if (els.viewToggle) {
        els.viewToggle.hidden = !showDesktop;
        if (showDesktop) setToggleState(els.viewToggle, isChatOpen(activeEntry) ? 'chat' : 'terminal');
      }
      if (els.mobileViewToggle) {
        els.mobileViewToggle.hidden = !showMobile;
        const chatBtn = els.mobileViewToggle.querySelector('button[data-view-mode="chat"]');
        if (chatBtn) chatBtn.hidden = !isChatSupported(activeSession);
        if (showMobile) setToggleState(els.mobileViewToggle, actions.isBrowserFullPane?.(activeEntry) ? 'browser' : (isChatOpen(activeEntry) ? 'chat' : 'terminal'));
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
      if (mode === 'browser') {
        if (!entry || !actions.openBrowser) return false;
        actions.openBrowser(entry);
        syncToggles();
        return true;
      }
      const next = mode === 'chat' ? 'chat' : 'terminal';
      if (!entry || (next === 'chat' && !isChatSupported(session))) return false;
      if (actions.isBrowserFullPane?.(entry)) actions.hideBrowser?.(entry);
      const changed = entry.viewMode !== next;
      entry.viewMode = next;
      syncEntrySurface(entry);
      syncToggles();
      if (typeof actions.syncTouchBar === 'function') actions.syncTouchBar();
      if (changed && typeof actions.onChatModeChange === 'function') actions.onChatModeChange(entry);
      if (changed && typeof actions.onChatStatusChange === 'function') actions.onChatStatusChange(entry);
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
          if (canPoll(entry)) {
            if (entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
            pollOnce(entry);
          }
        }
      }
    };
    document.addEventListener('visibilitychange', onVisibilityChange);

    const onViewportResize = () => {
      for (const entry of state.tabs.values()) {
        if (!isChatOpen(entry)) continue;
        if (composer) composer.syncInputHeight(entry);
        reconcileScroll(entry);
      }
    };
    const syncAfterFontSize = () => {
      for (const entry of state.tabs.values()) {
        if (!isChatOpen(entry)) continue;
        if (composer) composer.syncInputHeight(entry);
        reconcileScroll(entry);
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
        clearSendWorking(entry);
        if (entry.chat) window.DASH_TERM_CHAT_PENDING?.clearPendingTimers(entry.chat.pending, clearTimer);
        window.DASH_TERM_CHAT_STATUS?.onDispose(entry);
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
        clearSendWorkingIfNewer(entry);
        if (composer) composer.syncAgentState(entry);
        const chat = entry.chat;
        if (chat && chat.loadedOnce && !entry.disposed && state.tabs.get(entry.id) === entry
            && state.unlocked && !state.unloading && isChatOpen(entry)
            && isDrawStale(entry)) {
          renderChat(entry);
        }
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
      getStatusInfo: (id) => {
        const entry = state.tabs.get(id);
        return entry ? (window.DASH_TERM_CHAT_STATUS?.readChatInfo(entry, state, entry.status) || null) : null;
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
        chatScroll.cleanup();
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
    createChatScroll,
    isChatSupported,
    resolveInitialMode,
    isChatToggleShortcut,
    mergeChatEvents,
    collectChatEls,
    createTermChat,
  });
})();
