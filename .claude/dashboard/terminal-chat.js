// SPDX-License-Identifier: Apache-2.0
// Live Chat transcript overlay, [Chat | Terminal] toggles, Cmd/Ctrl+Shift+J shortcut,
// cursor polling (1.5 s working / 5 s idle, paused when hidden), and image zoom lightbox for /terminal.
(() => {
  'use strict';

  const POLL_WORKING_MS = 1500;
  const POLL_IDLE_MS = 5000;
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
    let lightboxOpener = null;
    let unmountLightboxDiagram = null;
    let lbItems = [];
    let lbIndex = 0;
    let lbZoomed = false;
    let lbScale = 1;
    let pinchStartDist = 0;
    let pinchStartScale = 1;
    let panDrag = null;
    let suppressLbClick = false;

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

    function agentStateOf(entry) {
      const session = sessionOf(entry.id);
      if (!session) return null;
      const eff = entry.status === 'ended' ? 'ended' : (session.dead ? 'exited' : entry.status);
      const statusApi = window.CT_TERM_STATUS;
      const statusForAgent = eff === 'connecting' ? 'idle' : eff;
      const agent = statusApi && typeof statusApi.resolveSessionAgentStatus === 'function'
        ? statusApi.resolveSessionAgentStatus(session, entry, statusForAgent)
        : null;
      return agent ? agent.state : null;
    }

    function pollIntervalFor(entry) {
      return agentStateOf(entry) === 'working' ? POLL_WORKING_MS : POLL_IDLE_MS;
    }

    function syncTailFollowUi(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      if (chat.stream) chat.stream.dataset.tailFollow = chat.tailFollow ? '1' : '0';
      if (chat.latestBtn) chat.latestBtn.hidden = chat.tailFollow;
    }

    function scrollToBottom(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      chat.programmaticScroll = true;
      chat.stream.scrollTop = chat.stream.scrollHeight;
      chat.lastScrollTop = chat.stream.scrollTop;
      chat.programmaticScroll = false;
      syncTailFollowUi(entry);
    }

    function onStreamScroll(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream || chat.programmaticScroll) return;
      const st = chat.stream.scrollTop;
      if (isNearBottom(chat.stream)) {
        chat.tailFollow = true;
      } else if (st < chat.lastScrollTop) {
        chat.tailFollow = false;
      }
      chat.lastScrollTop = st;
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

    const composerApi = window.DASH_TERM_CHAT_COMPOSER;
    const composer = composerApi ? composerApi.createTermChatComposer({
      state,
      actions,
      sessionOf,
      isChatOpen,
      agentStateOf,
      openLightbox,
      onBeforeSend: (entry) => {
        if (entry && entry.chat) {
          entry.chat.tailFollow = true;
          scrollToBottom(entry);
        }
      },
      onAfterSend: (entry) => refreshSoon(entry),
      onInputResize: (entry) => {
        if (entry && entry.chat && entry.chat.tailFollow) scrollToBottom(entry);
      },
    }) : null;

    function resetLightboxZoom() {
      lbZoomed = false;
      lbScale = 1;
      pinchStartDist = 0;
      panDrag = null;
      suppressLbClick = false;
      if (els.chatLightboxImg) {
        els.chatLightboxImg.classList.remove('is-actual');
        els.chatLightboxImg.style.transform = '';
      }
      if (els.chatLightboxBody) {
        els.chatLightboxBody.classList.remove('is-zoomed');
      }
    }

    function renderLightboxItem() {
      if (!els.chatLightboxImg || !lbItems.length) return;
      const item = lbItems[lbIndex] || lbItems[0];
      resetLightboxZoom();
      els.chatLightboxImg.src = item.src;
      els.chatLightboxImg.alt = item.alt || '';
      if (els.chatLightboxCaption) els.chatLightboxCaption.textContent = item.alt || '';
      const multi = lbItems.length > 1;
      if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = !multi;
      if (els.chatLightboxNext) els.chatLightboxNext.hidden = !multi;
      if (els.chatLightboxCount) {
        els.chatLightboxCount.hidden = !multi;
        els.chatLightboxCount.textContent = multi ? `${lbIndex + 1} / ${lbItems.length}` : '';
      }
    }

    function stepLightbox(delta) {
      if (lbItems.length <= 1) return false;
      lbIndex = (lbIndex + delta + lbItems.length) % lbItems.length;
      renderLightboxItem();
      return true;
    }

    function openLightbox({ kind, source, src, alt, opener, items, index }) {
      if (!els.chatLightbox || !els.chatLightboxImg) return;
      if (unmountLightboxDiagram) {
        unmountLightboxDiagram();
        unmountLightboxDiagram = null;
      }
      lightboxOpener = opener || document.activeElement;
      if (kind === 'diagram' && els.chatLightboxDiagram && window.DASH_TERM_CHAT_DRAW) {
        resetLightboxZoom();
        lbItems = [];
        lbIndex = 0;
        els.chatLightboxImg.hidden = true;
        els.chatLightboxImg.removeAttribute('src');
        els.chatLightboxImg.alt = '';
        if (els.chatLightboxCaption) els.chatLightboxCaption.textContent = alt || 'Diagram';
        if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = true;
        if (els.chatLightboxNext) els.chatLightboxNext.hidden = true;
        if (els.chatLightboxCount) els.chatLightboxCount.hidden = true;
        unmountLightboxDiagram = window.DASH_TERM_CHAT_DRAW.mountLightboxDiagram(els.chatLightboxDiagram, source);
        els.chatLightbox.hidden = false;
        if (els.chatLightboxClose && typeof actions.focusQuiet === 'function') {
          actions.focusQuiet(els.chatLightboxClose);
        }
        return;
      }
      if (els.chatLightboxDiagram) els.chatLightboxDiagram.hidden = true;
      els.chatLightboxImg.hidden = false;
      lbItems = Array.isArray(items) && items.length
        ? items.filter((it) => it && typeof it.src === 'string' && it.src)
        : [{ src, alt: alt || '' }];
      lbIndex = Number.isInteger(index) && index >= 0 && index < lbItems.length ? index : 0;
      renderLightboxItem();
      els.chatLightbox.hidden = false;
      if (els.chatLightboxClose && typeof actions.focusQuiet === 'function') {
        actions.focusQuiet(els.chatLightboxClose);
      }
    }

    function closeLightbox(restoreFocus) {
      if (!els.chatLightbox || els.chatLightbox.hidden) return false;
      if (unmountLightboxDiagram) {
        unmountLightboxDiagram();
        unmountLightboxDiagram = null;
      }
      els.chatLightbox.hidden = true;
      resetLightboxZoom();
      lbItems = [];
      lbIndex = 0;
      if (els.chatLightboxImg) {
        els.chatLightboxImg.hidden = false;
        els.chatLightboxImg.removeAttribute('src');
        els.chatLightboxImg.alt = '';
      }
      if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = true;
      if (els.chatLightboxNext) els.chatLightboxNext.hidden = true;
      if (els.chatLightboxCount) els.chatLightboxCount.hidden = true;
      const opener = lightboxOpener;
      lightboxOpener = null;
      if (restoreFocus && opener && opener.isConnected && typeof actions.focusQuiet === 'function') {
        actions.focusQuiet(opener);
      }
      return true;
    }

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
        programmaticScroll: false,
        openFolds: new Set(),
        promptState: promptDock ? promptDock.createPromptState() : null,
        composer: composer ? composer.createComposerState() : null,
      };
      syncTailFollowUi(entry);
      stream.addEventListener('scroll', () => onStreamScroll(entry), { passive: true });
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
      if (!chat.events.length) {
        chat.stream.textContent = '';
        chat.stream.append(chatRunApi().buildEmptyEl(
          document, chat, () => setEntryMode(entry.id, 'terminal', { forceFocus: true }),
        ));
        if (typeof actions.onChatRender === 'function') actions.onChatRender(entry);
        return;
      }
      const statusEl = pageStatusElFor(entry);
      const frag = window.DASH_TERM_CHAT_MD.renderEventGroups(document, chat.events, {
        sessionId: entry.id,
        onOpenLightbox: openLightbox,
        openKeys,
      });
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
        chat.lastScrollTop = chat.stream.scrollTop;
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
      chat.pollInFlight = false;
      if (!state.unlocked || state.unloading) return;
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
        const changed = isReset || (Array.isArray(data.events) && data.events.length > 0) || !chat.events.length;
        chat.events = nextEvents;
        if (typeof data.cursor === 'string' && data.cursor) chat.cursor = data.cursor;
        if (changed) renderChat(entry);
        if (promptDock && Object.prototype.hasOwnProperty.call(data, 'prompt')) {
          promptDock.applyPrompt(entry, data.prompt);
        }
      }
      if (composer) composer.syncAgentState(entry);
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

    if (els.chatLightboxClose) {
      els.chatLightboxClose.addEventListener('click', () => closeLightbox(true));
    }
    if (els.chatLightboxPrev) {
      els.chatLightboxPrev.addEventListener('click', () => stepLightbox(-1));
    }
    if (els.chatLightboxNext) {
      els.chatLightboxNext.addEventListener('click', () => stepLightbox(1));
    }
    if (els.chatLightboxImg) {
      els.chatLightboxImg.draggable = false;
      els.chatLightboxImg.addEventListener('click', (ev) => {
        ev.stopPropagation();
        if (suppressLbClick) { suppressLbClick = false; return; }
        lbZoomed = !lbZoomed;
        lbScale = 1;
        els.chatLightboxImg.style.transform = '';
        els.chatLightboxImg.classList.toggle('is-actual', lbZoomed);
        if (els.chatLightboxBody) els.chatLightboxBody.classList.toggle('is-zoomed', lbZoomed);
      });
    }
    if (els.chatLightboxBody) {
      const touchDist = (t) => Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY);
      els.chatLightboxBody.addEventListener('touchstart', (ev) => {
        if (ev.touches && ev.touches.length === 2) {
          pinchStartDist = touchDist(ev.touches);
          pinchStartScale = lbScale;
        }
      }, { passive: true });
      els.chatLightboxBody.addEventListener('touchmove', (ev) => {
        if (ev.touches && ev.touches.length === 2 && pinchStartDist > 0 && els.chatLightboxImg) {
          ev.preventDefault();
          const next = Math.max(1, Math.min(5, pinchStartScale * (touchDist(ev.touches) / pinchStartDist)));
          lbScale = next;
          els.chatLightboxImg.style.transform = next > 1 ? `scale(${next.toFixed(3)})` : '';
          els.chatLightboxBody.classList.toggle('is-zoomed', next > 1 || lbZoomed);
        }
      }, { passive: false });
      els.chatLightboxBody.addEventListener('touchend', (ev) => {
        if (!ev.touches || ev.touches.length < 2) pinchStartDist = 0;
      }, { passive: true });
      els.chatLightboxBody.addEventListener('pointerdown', (ev) => {
        suppressLbClick = false;
        if (!lbZoomed || ev.button !== 0) return;
        panDrag = { x: ev.clientX, y: ev.clientY, sl: els.chatLightboxBody.scrollLeft, st: els.chatLightboxBody.scrollTop, moved: false };
      });
      els.chatLightboxBody.addEventListener('pointermove', (ev) => {
        if (!panDrag) return;
        const dx = ev.clientX - panDrag.x;
        const dy = ev.clientY - panDrag.y;
        if (Math.abs(dx) > 3 || Math.abs(dy) > 3) panDrag.moved = true;
        els.chatLightboxBody.scrollLeft = panDrag.sl - dx;
        els.chatLightboxBody.scrollTop = panDrag.st - dy;
      });
      const endPan = () => {
        if (!panDrag) return;
        suppressLbClick = panDrag.moved;
        panDrag = null;
      };
      document.addEventListener('pointerup', endPan);
      document.addEventListener('pointercancel', () => { panDrag = null; suppressLbClick = false; });
    }
    if (els.chatLightbox) {
      els.chatLightbox.addEventListener('click', (ev) => {
        if (ev.target === els.chatLightbox) closeLightbox(true);
      });
    }
    const onLightboxKeydown = (ev) => {
      if (!els.chatLightbox || els.chatLightbox.hidden) return;
      if (ev.key === 'ArrowLeft') {
        if (stepLightbox(-1)) { ev.preventDefault(); ev.stopPropagation(); }
      } else if (ev.key === 'ArrowRight') {
        if (stepLightbox(1)) { ev.preventDefault(); ev.stopPropagation(); }
      }
    };
    document.addEventListener('keydown', onLightboxKeydown);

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
      if (!composer) return;
      for (const entry of state.tabs.values()) {
        if (isChatOpen(entry)) composer.syncInputHeight(entry);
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
        if (composer) composer.cancelUploads(entry, false);
      },
      syncEntrySurface,
      syncToggles,
      syncAll,
      syncAgentState: (entry) => { if (composer && entry) composer.syncAgentState(entry); },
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
      cleanup: () => {
        document.removeEventListener('visibilitychange', onVisibilityChange);
        document.removeEventListener('keydown', onLightboxKeydown);
        window.removeEventListener('resize', onViewportResize);
      },
    };
  }

  window.DASH_TERM_CHAT = Object.freeze({
    POLL_WORKING_MS,
    POLL_IDLE_MS,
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
