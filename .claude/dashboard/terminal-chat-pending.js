// SPDX-License-Identifier: Apache-2.0
// Pure rules for reconciling optimistic pending Chat bubbles against transcript user events,
// clearing unmatched accepted bubbles after the next agent turn ends, and the line under a message the CLI did not take.
// Loaded before terminal-chat-composer.js (which re-exports the matching helpers on DASH_TERM_CHAT_COMPOSER).
(() => {
  'use strict';

  const SYS_REMINDER_RE = /<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder>/gi;
  const IMAGE_MARKER_RE = /[ \t]*(?:\[Image:\s*source:\s*[^\]]+?\]|\[Image(?:\s*#|\s+)[1-9]\d*\])[ \t]*/gi;
  const SLASH_COMMAND_RE = /^\/[^\s/]+(?:\s|$)/;
  const SESSION_RESET_CMD_RE = /^\/(?:clear|new)(?:\s|$)/;
  const PENDING_COMMAND_TTL_MS = 10000;
  const CONFIRM_WAIT_MS = 10000;

  function isSlashCommand(text) {
    if (typeof text !== 'string') return false;
    return SLASH_COMMAND_RE.test(text.trimStart());
  }

  function isSessionResetCommand(text) {
    if (typeof text !== 'string') return false;
    return SESSION_RESET_CMD_RE.test(text.trimStart());
  }

  function clearPendingTimer(item, clearTimerFn) {
    if (!item || item.commandTimer === null || item.commandTimer === undefined) return;
    const timer = item.commandTimer;
    item.commandTimer = null;
    if (typeof clearTimerFn === 'function') clearTimerFn(timer);
  }

  function clearPendingTimers(items, clearTimerFn) {
    if (!Array.isArray(items)) return;
    for (const item of items) clearPendingTimer(item, clearTimerFn);
  }

  function firstEventTsMs(events) {
    if (!Array.isArray(events)) return NaN;
    for (const ev of events) {
      if (!ev || typeof ev !== 'object') continue;
      const ms = parseStateMs(ev.ts);
      if (Number.isFinite(ms)) return ms;
    }
    return NaN;
  }

  // The line under a message, from its sendState: 'sending' while the server checks, 'confirmed' when the text left the
  // CLI's input box, 'unconfirmed' when the server could not see that, 'stuck' when the text is still in the box.
  // confirmDue: CONFIRM_WAIT_MS passed since the send.
  function sendNotice(p, working) {
    if (p.sendState === 'stuck') return 'stuck';
    return p.sendState === 'unconfirmed' && p.confirmDue && !working ? 'unconfirmed' : '';
  }

  // Sets the line of each message. True when one changed.
  function updateSendNotices(chat, working) {
    let changed = false;
    for (const p of chat.pending) {
      const notice = sendNotice(p, working);
      if (notice === (p.notice || '')) continue;
      p.notice = notice;
      changed = true;
    }
    return changed;
  }

  // A paste could go into a startup menu or join an earlier message still in the input box.
  function holdsQueue(chat) {
    return Boolean(chat) && (chat.promptState?.prompt?.menu
      || chat.pending.some((p) => p.sendState === 'stuck' || p.sendState === 'unconfirmed'));
  }

  // A command that the CLI took can be missing from the transcript, so a newer message ends its bubble. For a command that
  // can still be in the input box, that message can be another text the owner sent, so only a match ends it.
  function isNewerUserEventForCommand(ev, pending) {
    if (!ev || ev.kind !== 'user' || !pending || !pending.isCommand) return false;
    if (!pending.accepted || pending.sendState === 'unconfirmed') return false;
    if (ev.id && pending.knownUserIds && pending.knownUserIds.has(ev.id)) return false;
    const evMs = parseStateMs(ev.ts);
    if (Number.isFinite(evMs) && Number.isFinite(pending.sentAtMs)) {
      return evMs >= pending.sentAtMs;
    }
    return true;
  }

  function isNewSessionReset({ isReset, hadSessionResetCmd, prevAgentSid, nextAgentSid, nextEvents }) {
    if (!isReset) return false;
    if (hadSessionResetCmd) return true;
    if (prevAgentSid && nextAgentSid && prevAgentSid !== nextAgentSid) return true;
    return !Array.isArray(nextEvents) || nextEvents.length === 0;
  }

  function interleavePendingEvents(events, pending) {
    const base = Array.isArray(events) ? events : [];
    if (!Array.isArray(pending) || !pending.length) return base;
    const baseTs = base.map((ev) => (ev && typeof ev === 'object' ? parseStateMs(ev.ts) : NaN));
    const inserts = new Map();
    const tail = [];
    for (const p of pending) {
      if (!p) continue;
      let idx = -1;
      if (Number.isFinite(p.sentAtMs)) {
        for (let i = 0; i < baseTs.length; i += 1) {
          if (Number.isFinite(baseTs[i]) && baseTs[i] > p.sentAtMs) {
            idx = i;
            break;
          }
        }
      }
      if (idx >= 0) {
        let bucket = inserts.get(idx);
        if (!bucket) { bucket = []; inserts.set(idx, bucket); }
        bucket.push(p);
      } else {
        tail.push(p);
      }
    }
    const merged = [];
    for (let i = 0; i < base.length; i += 1) {
      const bucket = inserts.get(i);
      if (bucket) merged.push(...bucket);
      merged.push(base[i]);
    }
    if (tail.length) merged.push(...tail);
    return merged;
  }

  function escapeRegExp(s) {
    return String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  function normalizeUserTextForMatch(raw, attachments) {
    let text = String(raw || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    text = text.replace(SYS_REMINDER_RE, '');
    text = text.replace(IMAGE_MARKER_RE, (m) => (/^[ \t]/.test(m) && /[ \t]$/.test(m) ? ' ' : ''));
    if (Array.isArray(attachments) && attachments.length) {
      const paths = attachments
        .map((a) => (typeof a === 'string' ? a : (a && a.path)))
        .filter((p) => typeof p === 'string' && p)
        .sort((a, b) => b.length - a.length);
      for (const p of paths) {
        const quoted = `'${p.replaceAll("'", "'\\''")}'`;
        text = text.replace(new RegExp(escapeRegExp(quoted), 'g'), '');
        text = text.replace(new RegExp(escapeRegExp(p), 'g'), '');
      }
    }
    return text.replace(/\n{3,}/g, '\n\n').trim();
  }

  function eventHasMedia(ev) {
    if (!ev || typeof ev !== 'object') return false;
    if ((Array.isArray(ev.images) && ev.images.length > 0)
        || (Array.isArray(ev.attachments) && ev.attachments.length > 0)
        || (Array.isArray(ev.files) && ev.files.length > 0)) return true;
    const raw = typeof ev.text === 'string' ? ev.text : '';
    IMAGE_MARKER_RE.lastIndex = 0;
    return IMAGE_MARKER_RE.test(raw);
  }

  function eventHasAttachmentPath(ev, attachments) {
    if (!Array.isArray(attachments) || !attachments.length) return false;
    const raw = String((ev && ev.text) || '');
    const evPaths = new Set();
    for (const arr of [ev && ev.attachments, ev && ev.images, ev && ev.files]) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        const p = typeof item === 'string' ? item : (item && item.path);
        if (typeof p === 'string' && p) evPaths.add(p);
      }
    }
    return attachments.some((a) => {
      const p = typeof a === 'string' ? a : (a && a.path);
      return Boolean(p && (raw.includes(p) || evPaths.has(p)));
    });
  }

  function eventMatchesPendingRun(ev, run) {
    if (!ev || ev.kind !== 'user' || !Array.isArray(run) || !run.length) return false;
    const runAtts = [];
    for (const p of run) {
      if (!p) return false;
      if (Array.isArray(p.attachments) && p.attachments.length) runAtts.push(...p.attachments);
    }
    const evText = normalizeUserTextForMatch(ev.text, runAtts);
    const single = run.length === 1;
    let pos = evText.length;
    let matchedText = false;
    for (let k = run.length - 1; k >= 0; k -= 1) {
      const p = run[k];
      const pText = normalizeUserTextForMatch(p.text, p.attachments);
      if (pText) {
        if (matchedText) {
          while (pos > 0 && /\s/.test(evText[pos - 1])) pos -= 1;
        }
        if (pos < pText.length || evText.slice(pos - pText.length, pos) !== pText) return false;
        pos -= pText.length;
        matchedText = true;
      } else {
        const atts = Array.isArray(p.attachments) ? p.attachments : [];
        if (single) {
          if (!atts.length) return evText === '';
          return (evText === '' && eventHasMedia(ev)) || eventHasAttachmentPath(ev, atts);
        }
        if (!atts.length || !eventHasAttachmentPath(ev, atts)) return false;
      }
    }
    // A command is one only at the start of a message: `Explain /model opus` is another text.
    return !(run[0].isCommand && pos > 0);
  }

  function userEventMatchesPending(ev, pending) {
    return eventMatchesPendingRun(ev, pending ? [pending] : []);
  }

  function reconcilePending(chat, clearTimerFn) {
    if (!chat || !chat.pending.length) return false;
    const usedIds = new Set();
    let minIdx = 0;
    const kept = [];
    for (let s = 0; s < chat.pending.length;) {
      let matchedIdx = -1;
      let matchedEnd = s;
      for (let i = minIdx; i < chat.events.length; i += 1) {
        const ev = chat.events[i];
        if (!ev || ev.kind !== 'user' || (ev.id && usedIds.has(ev.id))) continue;
        // Stop the run before any send that already knew about this event.
        let maxEnd = s;
        while (maxEnd < chat.pending.length && !(ev.id && chat.pending[maxEnd].knownUserIds.has(ev.id))) {
          maxEnd += 1;
        }
        for (let e = maxEnd - 1; e >= s; e -= 1) {
          if (eventMatchesPendingRun(ev, chat.pending.slice(s, e + 1))) {
            matchedIdx = i;
            matchedEnd = e;
            break;
          }
        }
        if (matchedIdx >= 0) break;
      }
      if (matchedIdx >= 0) {
        const matched = chat.events[matchedIdx];
        if (matched.id) usedIds.add(matched.id);
        for (let m = s; m <= matchedEnd; m += 1) clearPendingTimer(chat.pending[m], clearTimerFn);
        // Any send after the matched run must only match events strictly after matchedIdx on later polls.
        for (let i = minIdx; i <= matchedIdx; i += 1) {
          const ev = chat.events[i];
          if (!ev || ev.kind !== 'user' || !ev.id) continue;
          for (let j = matchedEnd + 1; j < chat.pending.length; j += 1) {
            chat.pending[j].knownUserIds.add(ev.id);
          }
        }
        minIdx = matchedIdx + 1;
        s = matchedEnd + 1;
      } else {
        kept.push(chat.pending[s]);
        s += 1;
      }
    }
    // Check newer user events for accepted commands before adding newly matched usedIds to knownUserIds.
    const finalKept = [];
    for (const p of kept) {
      if (p && chat.events.some((ev) => isNewerUserEventForCommand(ev, p))) {
        clearPendingTimer(p, clearTimerFn);
        continue;
      }
      finalKept.push(p);
    }
    if (usedIds.size) {
      for (const p of finalKept) {
        for (const id of usedIds) p.knownUserIds.add(id);
      }
    }
    const changed = finalKept.length !== chat.pending.length;
    chat.pending = finalKept;
    if (!chat.pending.length) {
      chat.fastPollUntil = 0;
      chat.fastPollsLeft = 0;
    }
    return changed;
  }

  function reconcilePendingOnReset(chat, nextEvents, clearTimerFn) {
    if (!chat || !chat.pending.length) return false;
    const firstTsMs = firstEventTsMs(nextEvents);
    const kept = [];
    for (const p of chat.pending) {
      if (!p) continue;
      const dropCmd = Boolean(p.accepted && p.isCommand);
      const dropPreBoundary = Boolean(
        p.accepted
        && (p.sentBeforeSessionReset
          || (!p.afterSessionReset
            && Number.isFinite(firstTsMs) && Number.isFinite(p.sentAtMs) && p.sentAtMs < firstTsMs)),
      );
      if (dropCmd || dropPreBoundary) {
        clearPendingTimer(p, clearTimerFn);
        continue;
      }
      if (p.knownUserIds && typeof p.knownUserIds.clear === 'function') p.knownUserIds.clear();
      p.afterSessionReset = false;
      kept.push(p);
    }
    const changed = kept.length !== chat.pending.length;
    chat.pending = kept;
    if (!chat.pending.length) {
      chat.fastPollUntil = 0;
      chat.fastPollsLeft = 0;
    }
    return changed;
  }

  function markPendingTurnState(chat, { working, settled, doneAt }) {
    if (!chat || !chat.pending.length) return false;
    let needsPoll = false;
    for (const p of chat.pending) {
      // The end of a turn does not show that the CLI took an unconfirmed message: only the transcript does.
      if (!p.accepted || p.sendState === 'unconfirmed') continue;
      if (working) {
        p.sawWorking = true;
      } else if (settled && !p.expireAfterPoll) {
        // A page that was hidden for over a minute sees the finished turn first as idle, with its doneAt.
        const turnedDone = p.sawWorking || (Boolean(doneAt) && doneAt !== p.acceptedDoneAt);
        if (turnedDone) {
          p.expireAfterPoll = true;
          p.expireAfterPollSeq = chat.pollSeq;
          needsPoll = true;
        }
      }
    }
    return needsPoll;
  }

  function clearExpiredPending(chat, pollSeq, nowMs, clearTimerFn) {
    if (!chat || !chat.pending.length) return false;
    const now = Number.isFinite(nowMs) ? nowMs : NaN;
    const kept = [];
    for (const p of chat.pending) {
      const turnExpired = Boolean(p.accepted && p.expireAfterPoll && pollSeq > p.expireAfterPollSeq);
      const cmdExpired = Boolean(
        p.accepted && p.isCommand && Number.isFinite(now) && Number.isFinite(p.commandExpireAtMs)
        && now >= p.commandExpireAtMs,
      );
      if (turnExpired || cmdExpired) {
        clearPendingTimer(p, clearTimerFn);
        continue;
      }
      kept.push(p);
    }
    if (kept.length === chat.pending.length) return false;
    chat.pending = kept;
    if (!chat.pending.length) {
      chat.fastPollUntil = 0;
      chat.fastPollsLeft = 0;
    }
    return true;
  }

  const SEND_WORKING_WINDOW_MS = 10000;

  function parseStateMs(iso) {
    if (typeof iso !== 'string' || !iso) return NaN;
    return Date.parse(iso);
  }

  function createSendWorking(nowMs, programStatusSeq, windowMs = SEND_WORKING_WINDOW_MS) {
    const sentAt = Number.isFinite(nowMs) ? nowMs : 0;
    const seq = Number.isFinite(programStatusSeq) ? programStatusSeq : 0;
    return { sentAt, until: sentAt + windowMs, programStatusSeq: seq, timer: null };
  }

  function isSendWorkingActive(chat, nowMs) {
    const sw = chat && chat.sendWorking;
    if (!sw) return false;
    const now = Number.isFinite(nowMs) ? nowMs : 0;
    return now < sw.until;
  }

  function isStateNewerThanSend(sendWorking, session, entry) {
    if (!sendWorking) return false;
    const curSeq = entry && Number.isFinite(entry.programStatusSeq) ? entry.programStatusSeq : 0;
    if (curSeq > sendWorking.programStatusSeq) return true;
    const updatedMs = parseStateMs(session && session.agentUpdatedAt);
    if (Number.isFinite(updatedMs) && updatedMs > sendWorking.sentAt) return true;
    const doneMs = parseStateMs(session && session.agentDoneAt);
    return Number.isFinite(doneMs) && doneMs > sendWorking.sentAt;
  }

  function clearSendWorkingState(chat, clearTimerFn) {
    if (!chat || !chat.sendWorking) return false;
    const timer = chat.sendWorking.timer;
    chat.sendWorking = null;
    if (timer !== null && typeof clearTimerFn === 'function') clearTimerFn(timer);
    return true;
  }

  window.DASH_TERM_CHAT_PENDING = Object.freeze({
    SEND_WORKING_WINDOW_MS,
    PENDING_COMMAND_TTL_MS,
    CONFIRM_WAIT_MS,
    updateSendNotices,
    holdsQueue,
    isSlashCommand,
    isSessionResetCommand,
    clearPendingTimer,
    clearPendingTimers,
    firstEventTsMs,
    isNewSessionReset,
    interleavePendingEvents,
    createSendWorking,
    isSendWorkingActive,
    isStateNewerThanSend,
    clearSendWorkingState,
    normalizeUserTextForMatch,
    eventHasMedia,
    eventHasAttachmentPath,
    eventMatchesPendingRun,
    userEventMatchesPending,
    reconcilePending,
    reconcilePendingOnReset,
    markPendingTurnState,
    clearExpiredPending,
  });
})();
