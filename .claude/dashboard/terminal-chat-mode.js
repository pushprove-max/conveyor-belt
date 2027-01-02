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
  const USER_SCROLL_INTENT_MS = 1000;

  function isNearBottom(stream) {
    if (!stream) return true;
    return stream.scrollHeight - stream.clientHeight - stream.scrollTop <= TAIL_THRESHOLD_PX;
  }

  function isEditableTarget(target) {
    if (!target || target.nodeType !== 1) return false;
    const tag = target.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable) return true;
    return Boolean(typeof target.closest === 'function' && target.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])'));
  }

  function isUserUpKey(ev) {
    if (!ev || ev.metaKey || ev.ctrlKey || ev.altKey) return false;
    if (ev.key !== 'PageUp' && ev.key !== 'ArrowUp' && ev.key !== 'Home') return false;
    return !isEditableTarget(ev.target);
  }

  function isUserDownKey(ev) {
    if (!ev || ev.metaKey || ev.ctrlKey || ev.altKey) return false;
    if (ev.key !== 'PageDown' && ev.key !== 'ArrowDown' && ev.key !== 'End') return false;
    return !isEditableTarget(ev.target);
  }

  function isScrollbarHit(stream, ev) {
    if (!stream || !ev || ev.target !== stream || ev.pointerType === 'touch') return false;
    if (typeof stream.getBoundingClientRect !== 'function') return false;
    const rect = stream.getBoundingClientRect();
    if (!rect || !Number.isFinite(ev.clientX)) return false;
    const barStart = rect.left + (stream.clientLeft || 0) + (stream.clientWidth || 0);
    if (stream.offsetWidth > stream.clientWidth) return ev.clientX >= barStart;
    return rect.right > 0 && ev.clientX >= rect.right - 16;
  }

  function innerHeightOf(inner) {
    if (!inner) return 0;
    if (inner.offsetHeight) return inner.offsetHeight;
    if (typeof inner.getBoundingClientRect === 'function') return inner.getBoundingClientRect().height || 0;
    return 0;
  }

  function createChatScroll(deps) {
    const {
      getTabs, getActiveId, isChatOpen, isUnlocked, hasOpenModal, loadOlder, getRunApi,
    } = deps;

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
      chat.lastInnerHeight = innerHeightOf(chat.streamInner);
    }

    function captureAnchor(chat, focusEl) {
      if (!chat || !chat.stream || chat.stream.clientHeight <= 0) return;
      chat.scrollAnchor = getRunApi().captureScrollAnchor(chat.stream, chat.streamInner, focusEl);
    }

    function markUserUp(chat) {
      const now = Date.now();
      chat.userUpUntil = now + USER_SCROLL_INTENT_MS;
      chat.userMoveUntil = now + USER_SCROLL_INTENT_MS;
    }

    function markUserDown(chat) {
      chat.userUpUntil = 0;
      chat.userMoveUntil = Date.now() + USER_SCROLL_INTENT_MS;
    }

    function clearUserScrollIntent(chat) {
      chat.userUpUntil = 0;
      chat.userMoveUntil = 0;
      chat.scrollbarDrag = false;
    }

    function isUserUpIntent(chat) {
      return Boolean(chat && (chat.scrollbarDrag || Date.now() <= chat.userUpUntil));
    }

    function isUserMove(chat) {
      return Boolean(chat && (chat.scrollbarDrag || Date.now() <= chat.userMoveUntil));
    }

    function hasHeightChanged(chat) {
      if (!chat || !chat.stream) return false;
      const ih = innerHeightOf(chat.streamInner);
      return (chat.lastClientHeight > 0 && chat.stream.clientHeight !== chat.lastClientHeight)
        || (chat.lastScrollHeight > 0 && chat.stream.scrollHeight !== chat.lastScrollHeight)
        || (chat.lastInnerHeight > 0 && ih !== chat.lastInnerHeight);
    }

    function scrollToBottom(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      chat.stream.scrollTop = chat.stream.scrollHeight;
      chat.scrollAnchor = null;
      recordStreamMetrics(chat);
      syncTailFollowUi(entry);
    }

    function reconcileScroll(entry, opts = {}) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      if (chat.stream.clientHeight <= 0 && !opts.force) return;
      if (chat.tailFollow) {
        scrollToBottom(entry);
        return;
      }
      if (chat.scrollAnchor) {
        getRunApi().restoreScrollAnchor(chat.stream, chat.scrollAnchor, chat.streamInner, opts);
      }
      recordStreamMetrics(chat);
      captureAnchor(chat);
      syncTailFollowUi(entry);
    }

    function onStreamScroll(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream) return;
      const ch = chat.stream.clientHeight;
      if (ch <= 0) return;
      const st = chat.stream.scrollTop;
      const sizeChanged = chat.lastClientHeight > 0 && ch !== chat.lastClientHeight;
      const contentChanged = hasHeightChanged(chat);
      const userUp = isUserUpIntent(chat);
      if (sizeChanged) {
        if (chat.tailFollow) {
          scrollToBottom(entry);
          return;
        }
        reconcileScroll(entry, { force: true });
        return;
      }
      if (isNearBottom(chat.stream)) {
        if (chat.tailFollow && contentChanged) {
          if (!userUp) {
            scrollToBottom(entry);
            return;
          }
        } else {
          if (!chat.tailFollow) clearUserScrollIntent(chat);
          chat.tailFollow = true;
          chat.scrollAnchor = null;
          recordStreamMetrics(chat);
        }
      } else if (userUp && st < chat.lastScrollTop) {
        chat.tailFollow = false;
        recordStreamMetrics(chat);
        captureAnchor(chat);
      } else if (!chat.tailFollow) {
        if (contentChanged && isUserMove(chat) && st === chat.lastScrollTop) {
          syncTailFollowUi(entry);
          return;
        }
        if (contentChanged && chat.scrollAnchor && !isUserMove(chat)) {
          getRunApi().restoreScrollAnchor(chat.stream, chat.scrollAnchor, chat.streamInner);
        }
        recordStreamMetrics(chat);
        captureAnchor(chat);
      } else if (contentChanged) {
        if (!userUp) {
          scrollToBottom(entry);
          return;
        }
      } else if (st >= chat.lastScrollTop) {
        recordStreamMetrics(chat);
      }
      syncTailFollowUi(entry);
      if (chat.loadedOnce && chat.hasMore && chat.beforeCursor && !chat.olderLoading && !chat.olderError
          && st <= chat.stream.clientHeight) {
        loadOlder(entry);
      }
    }

    function bind(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.stream || !chat.streamInner) return;
      const { stream, streamInner } = chat;
      syncTailFollowUi(entry);
      bindStreamScroll(stream, streamInner, chat, {
        markUp: () => markUserUp(chat),
        markDown: () => markUserDown(chat),
        onScroll: () => onStreamScroll(entry),
        onContentChange: () => reconcileScroll(entry),
        onFoldIntent: (details) => {
          if (!chat.tailFollow) captureAnchor(chat, details);
        },
      });
      if (typeof window.ResizeObserver === 'function') {
        const ro = new window.ResizeObserver(() => {
          const cur = entry.chat;
          if (!cur || cur.stream !== stream || stream.clientHeight <= 0) return;
          if (cur.lastClientHeight > 0 && !hasHeightChanged(cur)) return;
          reconcileScroll(entry);
        });
        ro.observe(stream);
        ro.observe(streamInner);
        chat.resizeObserver = ro;
      }
      stream._chatOnContentChange = () => reconcileScroll(entry);
    }

    const endScrollbarDrags = () => {
      for (const entry of getTabs().values()) {
        if (entry.chat && entry.chat.scrollbarDrag) {
          entry.chat.scrollbarDrag = false;
          markUserUp(entry.chat);
        }
      }
    };
    const onScrollKeydown = (ev) => {
      if (hasOpenModal() || !isUnlocked()) return;
      const activeId = getActiveId();
      const activeEntry = activeId ? getTabs().get(activeId) : null;
      if (!activeEntry || !isChatOpen(activeEntry) || !activeEntry.chat) return;
      if (isUserUpKey(ev)) markUserUp(activeEntry.chat);
      else if (isUserDownKey(ev)) markUserDown(activeEntry.chat);
    };
    window.addEventListener('pointerup', endScrollbarDrags);
    window.addEventListener('pointercancel', endScrollbarDrags);
    window.addEventListener('mouseup', endScrollbarDrags);
    window.addEventListener('blur', endScrollbarDrags);
    document.addEventListener('keydown', onScrollKeydown);

    return {
      syncTailFollowUi,
      recordStreamMetrics,
      captureAnchor,
      clearUserScrollIntent,
      hasHeightChanged,
      scrollToBottom,
      reconcileScroll,
      bind,
      cleanup: () => {
        document.removeEventListener('keydown', onScrollKeydown);
        window.removeEventListener('pointerup', endScrollbarDrags);
        window.removeEventListener('pointercancel', endScrollbarDrags);
        window.removeEventListener('mouseup', endScrollbarDrags);
        window.removeEventListener('blur', endScrollbarDrags);
      },
    };
  }

  function bindStreamScroll(stream, streamInner, chat, hooks) {
    const onBarDown = (ev) => {
      if (isScrollbarHit(stream, ev)) {
        chat.scrollbarDrag = true;
        hooks.markUp();
      }
    };
    const onFoldEv = (ev) => {
      if (!ev || !ev.target || typeof ev.target.closest !== 'function') return;
      if (ev.target.closest('button, a, input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
      const sum = ev.target.closest('summary');
      const details = sum && sum.parentElement && sum.parentElement.tagName === 'DETAILS' ? sum.parentElement : null;
      if (details) hooks.onFoldIntent(details);
    };
    stream.addEventListener('scroll', () => hooks.onScroll(), { passive: true });
    stream.addEventListener('wheel', (ev) => {
      if (!ev || !ev.deltaY || Math.abs(ev.deltaX || 0) > Math.abs(ev.deltaY)) return;
      if (ev.deltaY < 0) hooks.markUp();
      else hooks.markDown();
    }, { passive: true });
    stream.addEventListener('touchstart', (ev) => {
      if (ev && ev.touches && ev.touches.length === 1) {
        chat.touchY = ev.touches[0].clientY;
        chat.touchX = ev.touches[0].clientX;
      }
    }, { passive: true });
    stream.addEventListener('touchmove', (ev) => {
      if (chat.touchY === null || !ev || !ev.touches || ev.touches.length !== 1) return;
      const y = ev.touches[0].clientY;
      const x = ev.touches[0].clientX;
      const dy = y - chat.touchY;
      const dx = x - chat.touchX;
      chat.touchY = y;
      chat.touchX = x;
      if (Math.abs(dy) <= Math.abs(dx)) return;
      if (dy > 0) hooks.markUp();
      else hooks.markDown();
    }, { passive: true });
    const endTouch = () => {
      chat.touchY = null;
      chat.touchX = null;
    };
    stream.addEventListener('touchend', endTouch, { passive: true });
    stream.addEventListener('touchcancel', endTouch, { passive: true });
    stream.addEventListener('pointerdown', onBarDown, { passive: true });
    stream.addEventListener('mousedown', onBarDown, { passive: true });
    // img load and details toggle events do not bubble, so capture phase is required.
    stream.addEventListener('load', (ev) => {
      if (ev.target && ev.target.tagName === 'IMG') hooks.onContentChange();
    }, true);
    streamInner.addEventListener('click', onFoldEv, true);
    streamInner.addEventListener('keydown', (ev) => {
      if (ev && (ev.key === 'Enter' || ev.key === ' ')) onFoldEv(ev);
    }, true);
    streamInner.addEventListener('toggle', () => hooks.onContentChange(), true);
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
    if (compact) {
      const btnBrowser = document.createElement('button');
      btnBrowser.type = 'button';
      btnBrowser.dataset.viewMode = 'browser';
      btnBrowser.textContent = 'Browser';
      btnBrowser.setAttribute('aria-pressed', 'false');
      btnBrowser.addEventListener('click', (ev) => { ev.stopPropagation(); onSelect('browser'); });
      seg.append(btnTerm, btnChat, btnBrowser);
    } else {
      seg.append(btnChat, btnTerm);
    }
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

  function browserButtonState(unlocked, session, browser) {
    const available = Boolean(unlocked && session);
    const open = Boolean(available && browser && browser.open);
    const hasBadge = Boolean(available && browser && browser.hasBadge && !open);
    const reason = !unlocked
      ? 'Browser unavailable: unlock terminals first.'
      : !session
        ? 'Browser unavailable: select an active terminal session.'
        : '';
    return { disabled: !available, open, hasBadge, reason, label: reason || 'Browser' };
  }

  function applyBrowserButton(btn, st) {
    if (!btn) return;
    btn.hidden = false;
    btn.disabled = st.disabled;
    btn.setAttribute('aria-label', st.label);
    if (st.reason) btn.setAttribute('title', st.reason);
    else btn.removeAttribute('title');
    btn.classList.toggle('on', st.open);
    btn.classList.toggle('has-badge', st.hasBadge);
    btn.setAttribute('aria-pressed', String(st.open));
  }

  window.DASH_TERM_CHAT_MODE = Object.freeze({
    POLL_WORKING_MS,
    POLL_IDLE_MS,
    POLL_AFTER_SEND_MS,
    POLL_AFTER_SEND_WINDOW_MS,
    POLL_AFTER_SEND_MAX,
    TAIL_THRESHOLD_PX,
    USER_SCROLL_INTENT_MS,
    isNearBottom,
    isUserUpKey,
    isUserDownKey,
    innerHeightOf,
    createChatScroll,
    bindStreamScroll,
    isChatSupported,
    parseViewParam,
    resolveInitialMode,
    isChatToggleShortcut,
    collectChatEls,
    makeToggleGroup,
    setToggleState,
    browserButtonState,
    applyBrowserButton,
  });
})();
