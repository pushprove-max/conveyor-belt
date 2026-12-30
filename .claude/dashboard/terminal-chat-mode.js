// SPDX-License-Identifier: Apache-2.0
// Pure constants, view-mode/shortcut helpers, and toggle-group DOM builders for /terminal Chat.
// Loaded before terminal-chat.js (which re-exports the public API on DASH_TERM_CHAT).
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

  window.DASH_TERM_CHAT_MODE = Object.freeze({
    POLL_WORKING_MS,
    POLL_IDLE_MS,
    POLL_AFTER_SEND_MS,
    POLL_AFTER_SEND_WINDOW_MS,
    POLL_AFTER_SEND_MAX,
    TAIL_THRESHOLD_PX,
    isNearBottom,
    isChatSupported,
    parseViewParam,
    resolveInitialMode,
    isChatToggleShortcut,
    collectChatEls,
    makeToggleGroup,
    setToggleState,
  });
})();
