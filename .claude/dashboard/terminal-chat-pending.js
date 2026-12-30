// SPDX-License-Identifier: Apache-2.0
// Pure rules for reconciling optimistic pending Chat bubbles against transcript user events
// and clearing unmatched accepted bubbles after the next agent turn ends.
// Loaded before terminal-chat-composer.js (which re-exports the matching helpers on DASH_TERM_CHAT_COMPOSER).
(() => {
  'use strict';

  const SYS_REMINDER_RE = /<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder>/gi;
  const IMAGE_MARKER_RE = /[ \t]*(?:\[Image:\s*source:\s*[^\]]+?\]|\[Image(?:\s*#|\s+)[1-9]\d*\])[ \t]*/gi;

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
    return true;
  }

  function userEventMatchesPending(ev, pending) {
    return eventMatchesPendingRun(ev, pending ? [pending] : []);
  }

  function reconcilePending(chat) {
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
    if (usedIds.size) {
      for (const p of kept) {
        for (const id of usedIds) p.knownUserIds.add(id);
      }
    }
    const changed = kept.length !== chat.pending.length;
    chat.pending = kept;
    if (!chat.pending.length) {
      chat.fastPollUntil = 0;
      chat.fastPollsLeft = 0;
    }
    return changed;
  }

  function markPendingTurnState(chat, { working, settled, state, doneAt }) {
    if (!chat || !chat.pending.length) return false;
    let needsPoll = false;
    for (const p of chat.pending) {
      if (!p.accepted) continue;
      if (working) {
        p.sawWorking = true;
      } else if (settled && !p.expireAfterPoll) {
        const turnedDone = p.sawWorking || (state === 'done' && Boolean(doneAt) && doneAt !== p.acceptedDoneAt);
        if (turnedDone) {
          p.expireAfterPoll = true;
          p.expireAfterPollSeq = chat.pollSeq;
          needsPoll = true;
        }
      }
    }
    return needsPoll;
  }

  function clearExpiredPending(chat, pollSeq) {
    if (!chat || !chat.pending.length) return false;
    const kept = chat.pending.filter((p) => !(p.accepted && p.expireAfterPoll && pollSeq > p.expireAfterPollSeq));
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
    markPendingTurnState,
    clearExpiredPending,
  });
})();
