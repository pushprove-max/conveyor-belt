// SPDX-License-Identifier: Apache-2.0
// The messages of a /terminal Chat view that are sent and not in the transcript yet: their bubbles, the working state
// right after a send, and the line under a message that the CLI did not take. The rules are in terminal-chat-pending.js.
(() => {
  'use strict';

  const RULES = window.DASH_TERM_CHAT_PENDING;
  const { isWorkingState, isSettledState } = window.DASH_TERM_CHAT_COMPOSER;
  const NOTE_TEXT = {
    stuck: 'Not sent: the text is still in the terminal\'s input box.',
    // The terminal has a new width, and at one of the two widths a row end can be a wrap or a line break of the owner.
    unsure: 'Not sent: the terminal width changed. Check the line breaks in its input box, then select Send again.',
    unconfirmed: 'Not confirmed: look at the terminal.',
  };

  function clearTimer(id) {
    window.clearTimeout(id);
  }

  function createChatSends(deps) {
    const {
      ensureChatDom, renderChat, refreshSoon, agentStatusOf, sessionOf, clearUserScrollIntent, getComposer, openTerminal,
      pollWindowMs, pollMax,
    } = deps;

    function isWorking(entry) {
      const agent = agentStatusOf(entry);
      return Boolean(agent && isWorkingState(agent.state));
    }

    function addPendingMessage(entry, item) {
      const chat = ensureChatDom(entry);
      if (!chat) return null;
      chat.pendingSeq += 1;
      const id = `pending:${chat.pendingSeq}`;
      const knownUserIds = new Set();
      for (const ev of chat.events) {
        if (ev && ev.kind === 'user' && ev.id) knownUserIds.add(ev.id);
      }
      const text = typeof item.text === 'string' ? item.text : '';
      const isCommand = RULES.isSlashCommand(text);
      const afterSessionReset = chat.pending.some((p) => p && p.isSessionReset);
      const atts = Array.isArray(item.attachments) ? item.attachments.slice() : [];
      chat.pending.push({
        id,
        kind: 'user',
        pending: true,
        sendState: 'sending',
        notice: '',
        checkError: '',
        confirmDue: false,
        paneId: '',
        boxId: '',
        unsure: false,
        accepted: false,
        sawWorking: false,
        acceptedDoneAt: '',
        expireAfterPoll: false,
        expireAfterPollSeq: 0,
        sentAtMs: Date.now(),
        acceptedAtMs: 0,
        isCommand,
        isSessionReset: RULES.isSessionResetCommand(text),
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
      RULES.clearPendingTimer(removed, clearTimer);
      if (removed.isSessionReset && !removed.accepted && !chat.pending.some((p) => p && p.isSessionReset && p.accepted)) {
        chat.pendingSessionResetAt = 0;
      }
      if (!chat.pending.length) {
        chat.fastPollUntil = 0;
        chat.fastPollsLeft = 0;
      }
      renderChat(entry);
    }

    function pendingOf(entry, pendingId) {
      const chat = entry && entry.chat;
      return (chat && chat.pending.find((item) => item.id === pendingId)) || null;
    }

    // The one timer of a message: the end of a command's bubble, or the end of the wait for an unconfirmed message.
    function setTimer(entry, p, ms, run) {
      RULES.clearPendingTimer(p, clearTimer);
      p.commandTimer = window.setTimeout(() => {
        p.commandTimer = null;
        if (!entry.disposed) run();
      }, ms);
    }

    // The server sent Enter. outcome.confirmed: the text left the CLI's input box.
    function acceptPendingMessage(entry, pendingId, outcome) {
      const p = pendingOf(entry, pendingId);
      if (p) {
        const chat = entry.chat;
        const agent = agentStatusOf(entry);
        const now = Date.now();
        p.sendState = outcome.confirmed ? 'confirmed' : 'unconfirmed';
        p.checkError = outcome.checkError;
        p.accepted = true;
        p.acceptedAtMs = now;
        p.sawWorking = isWorking(entry);
        p.acceptedDoneAt = agent && agent.state === 'done' && agent.doneAt ? agent.doneAt : '';
        p.expireAfterPoll = false;
        p.expireAfterPollSeq = 0;
        if (p.isSessionReset) {
          chat.pendingSessionResetAt = now;
          for (const earlier of chat.pending.slice(0, chat.pending.indexOf(p))) earlier.sentBeforeSessionReset = true;
        }
        if (!outcome.confirmed) {
          p.commandExpireAtMs = Infinity;
          p.confirmDue = false;
          setTimer(entry, p, RULES.CONFIRM_WAIT_MS, () => {
            p.confirmDue = true;
            syncNotices(entry);
          });
        } else if (p.isCommand) {
          p.commandExpireAtMs = now + RULES.PENDING_COMMAND_TTL_MS;
          setTimer(entry, p, RULES.PENDING_COMMAND_TTL_MS, () => removePendingMessage(entry, p.id));
        }
        renderChat(entry);
      }
      if (!p || !p.isCommand) startSendWorking(entry);
      startAfterSendPolling(entry);
    }

    // The text is still in the CLI's input box. A later Enter in the terminal can still send it. outcome.box names the
    // pane and the content of the box: Send again goes to no other. A Send again that failed gives none, so the last stays.
    function markStuck(entry, pendingId, outcome) {
      const p = pendingOf(entry, pendingId);
      if (!p) return;
      if (outcome.box) Object.assign(p, outcome.box);
      p.sendState = 'stuck';
      p.checkError = outcome.checkError;
      syncNotices(entry);
      refreshSoon(entry);
    }

    function sendAgain(entry, p) {
      if (p.sendState !== 'stuck') return;
      p.sendState = 'sending';
      syncNotices(entry);
      getComposer().sendAgain(entry, p);
    }

    // Draws the Chat again when a message got, lost or changed its line.
    function syncNotices(entry) {
      const chat = entry && entry.chat;
      if (!chat || !RULES.updateSendNotices(chat, isWorking(entry))) return;
      renderChat(entry);
      getComposer().render(entry);
    }

    function noticeEl(doc, entry, p) {
      const el = doc.createElement('div');
      el.className = `tbanner ${p.notice === 'stuck' ? 'bad' : 'warn'} chat-send-note`;
      el.setAttribute('role', 'alert');
      if (p.checkError) el.title = p.checkError;
      const text = doc.createElement('span');
      text.textContent = NOTE_TEXT[p.notice === 'stuck' && p.unsure ? 'unsure' : p.notice];
      el.append(text);
      const button = (cls, label, run) => {
        const btn = doc.createElement('button');
        btn.type = 'button';
        btn.className = `tbtn ${cls}`;
        btn.textContent = label;
        btn.addEventListener('click', run);
        el.append(btn);
      };
      if (p.notice === 'stuck') button('chat-send-again', 'Send again', () => sendAgain(entry, p));
      button('chat-send-term', 'Open terminal', () => openTerminal(entry));
      return el;
    }

    function markPendingTurnState(entry, st, healthy) {
      if (!entry || !entry.chat) return;
      const settled = Boolean(healthy && isSettledState(st));
      const agent = settled && st === 'done' ? agentStatusOf(entry) : null;
      const doneAt = agent && agent.doneAt ? agent.doneAt : '';
      if (RULES.markPendingTurnState(entry.chat, { working: isWorkingState(st), settled, state: st, doneAt })) {
        refreshSoon(entry);
      }
      syncNotices(entry);
    }

    function startAfterSendPolling(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      chat.fastPollUntil = Date.now() + pollWindowMs;
      chat.fastPollsLeft = pollMax;
      refreshSoon(entry);
    }

    function clearSendWorking(entry) {
      if (!entry || !entry.chat) return false;
      return RULES.clearSendWorkingState(entry.chat, clearTimer);
    }

    function startSendWorking(entry) {
      const chat = entry && entry.chat;
      if (!chat) return;
      clearSendWorking(entry);
      const sw = RULES.createSendWorking(Date.now(), entry.programStatusSeq || 0);
      sw.timer = window.setTimeout(() => {
        if (chat.sendWorking !== sw) return;
        chat.sendWorking = null;
        if (!entry.disposed) getComposer().render(entry);
      }, RULES.SEND_WORKING_WINDOW_MS);
      chat.sendWorking = sw;
    }

    function clearSendWorkingIfNewer(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.sendWorking) return false;
      if (Date.now() >= chat.sendWorking.until || RULES.isStateNewerThanSend(chat.sendWorking, sessionOf(entry.id), entry)) {
        return clearSendWorking(entry);
      }
      return false;
    }

    function isSendWorking(entry) {
      const chat = entry && entry.chat;
      if (!chat || !chat.sendWorking) return false;
      if (RULES.isSendWorkingActive(chat, Date.now())) return true;
      clearSendWorking(entry);
      return false;
    }

    // Takes the messages that are in the transcript out of the pending list.
    function reconcile(entry) {
      const chat = entry.chat;
      const held = RULES.holdsQueue(chat);
      const removed = RULES.reconcilePending(chat, clearTimer);
      // The owner sent a held message in the terminal: its turn starts now, so the queue waits for the end of it.
      if (held && !RULES.holdsQueue(chat) && !chat.sendWorking) startSendWorking(entry);
      return removed;
    }

    return {
      addPendingMessage,
      removePendingMessage,
      acceptPendingMessage,
      markStuck,
      syncNotices,
      noticeEl,
      markPendingTurnState,
      clearSendWorking,
      clearSendWorkingIfNewer,
      isSendWorking,
      reconcile,
      reconcileOnReset: (chat, nextEvents) => RULES.reconcilePendingOnReset(chat, nextEvents, clearTimer),
      clearExpired: (chat, seq) => RULES.clearExpiredPending(chat, seq, Date.now(), clearTimer),
      dispose: (entry) => {
        clearSendWorking(entry);
        if (entry.chat) RULES.clearPendingTimers(entry.chat.pending, clearTimer);
      },
    };
  }

  window.DASH_TERM_CHAT_SENDS = Object.freeze({ createChatSends });
})();
