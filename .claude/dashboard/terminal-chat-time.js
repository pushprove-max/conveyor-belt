// SPDX-License-Identifier: Apache-2.0
// Date/time formatting, <time> element builders, and in-place elapsed updates for the /terminal Chat view.
// Loaded before terminal-chat-run.js (which re-exports its public helpers on DASH_TERM_CHAT_RUN).
(() => {
  'use strict';

  const ISO_TS_RE = /\b\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})\b/g;
  const BARE_UTC_TIME_RE = /\b(\d{2}):(\d{2})(?::(\d{2}))?Z\b/g;
  const LOCAL_DT_FMT = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  const LOCAL_T_FMT = new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit' });

  // No locale or hour12 override so the device's time zone and 12/24-hour preference apply.
  const DEVICE_DT_FMT = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  const DEVICE_DTY_FMT = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });
  const DEVICE_T_FMT = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
  const DEVICE_FULL_FMT = new Intl.DateTimeFormat(undefined, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    second: '2-digit',
    timeZoneName: 'short',
  });

  function formatDuration(sec) {
    if (!Number.isFinite(sec) || sec <= 0) return '';
    if (sec < 1) return '<1s';
    const total = Math.round(sec);
    if (total < 60) return `${total}s`;
    const mins = Math.floor(total / 60);
    const rem = total % 60;
    return rem ? `${mins}m ${rem}s` : `${mins}m`;
  }

  function formatLocalTimestamps(text, refTs) {
    const raw = String(text || '');
    if (!raw || !/\d{2}:\d{2}/.test(raw)) return raw;
    const withIso = raw.replace(ISO_TS_RE, (tok) => {
      const ms = Date.parse(tok);
      return Number.isFinite(ms) ? LOCAL_DT_FMT.format(new Date(ms)) : tok;
    });
    const refMs = refTs ? Date.parse(String(refTs)) : NaN;
    const baseDate = Number.isFinite(refMs) ? new Date(refMs) : new Date();
    return withIso.replace(BARE_UTC_TIME_RE, (tok, hh, mm, ss) => {
      const d = new Date(Date.UTC(
        baseDate.getUTCFullYear(), baseDate.getUTCMonth(), baseDate.getUTCDate(),
        Number(hh), Number(mm), Number(ss || 0),
      ));
      return Number.isFinite(d.getTime()) ? LOCAL_T_FMT.format(d) : tok;
    });
  }

  function parseChatTsMs(rawTs) {
    if (rawTs === null || rawTs === undefined || rawTs === '') return NaN;
    const ms = typeof rawTs === 'number'
      ? (Number.isFinite(rawTs) ? rawTs : NaN)
      : (typeof rawTs === 'string' ? Date.parse(rawTs) : NaN);
    if (!Number.isFinite(ms)) return NaN;
    const d = new Date(ms);
    return Number.isFinite(d.getTime()) ? ms : NaN;
  }

  function formatChatTime(ms, opts = {}) {
    const d = new Date(ms);
    if (!Number.isFinite(d.getTime())) return '';
    if (opts.withDate === false) return DEVICE_T_FMT.format(d);
    const nowMs = Number.isFinite(opts.nowMs) ? opts.nowMs : Date.now();
    const sameYear = d.getFullYear() === new Date(nowMs).getFullYear();
    return (sameYear ? DEVICE_DT_FMT : DEVICE_DTY_FMT).format(d);
  }

  function formatChatTimeFull(ms) {
    const d = new Date(ms);
    return Number.isFinite(d.getTime()) ? DEVICE_FULL_FMT.format(d) : '';
  }

  function createChatTimeEl(doc, rawTs, opts = {}) {
    const ms = parseChatTsMs(rawTs);
    if (!Number.isFinite(ms)) return null;
    const d = new Date(ms);
    const el = doc.createElement('time');
    el.className = opts.cls ? `ct-when ${opts.cls}` : 'ct-when';
    el.dateTime = d.toISOString();
    el.title = formatChatTimeFull(ms);
    el.textContent = formatChatTime(ms, opts);
    return el;
  }

  function appendTimeWithDur(doc, container, rawTs, dur, opts = {}) {
    const timeEl = createChatTimeEl(doc, rawTs, Object.assign({ cls: 'in' }, opts));
    if (timeEl) container.append(timeEl);
    if (dur) container.append(timeEl ? `\u00a0· ${dur}` : dur);
    return Boolean(timeEl || dur);
  }

  function setTrailingDur(doc, el, dur) {
    const timeEl = el.querySelector && el.querySelector('time');
    if (!timeEl) {
      el.textContent = dur;
      return;
    }
    const text = dur ? `\u00a0· ${dur}` : '';
    const next = timeEl.nextSibling;
    if (next && next === el.lastChild && next.nodeType === 3) {
      if (next.nodeValue !== text) next.nodeValue = text;
      return;
    }
    while (timeEl.nextSibling) el.removeChild(timeEl.nextSibling);
    if (text) el.append(doc.createTextNode(text));
  }

  function updateActiveTimes(root, nowMs) {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    const doc = root.ownerDocument;
    if (!doc) return;
    const now = Number.isFinite(nowMs) ? nowMs : Date.now();
    for (const el of root.querySelectorAll('[data-run-start-ms]')) {
      const startMs = Number(el.dataset.runStartMs);
      if (!Number.isFinite(startMs)) continue;
      const doneSec = Number(el.dataset.runDoneSec) || 0;
      const sec = Math.max(doneSec, now >= startMs ? (now - startMs) / 1000 : 0);
      setTrailingDur(doc, el, formatDuration(sec));
    }
    for (const el of root.querySelectorAll('[data-step-start-ms]')) {
      const startMs = Number(el.dataset.stepStartMs);
      if (!Number.isFinite(startMs)) continue;
      const dur = now >= startMs ? formatDuration((now - startMs) / 1000) : '';
      setTrailingDur(doc, el, dur);
    }
  }

  function makeEl(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function appendStepTime(doc, meta, ev, { isPending, isStatus, opts }) {
    const timeOpts = { withDate: Boolean(opts.stepShowDate), nowMs: opts.nowMs };
    if (isPending) {
      const start = parseChatTsMs(ev.ts);
      const nowMs = Number.isFinite(opts.nowMs) ? opts.nowMs : Date.now();
      const elapsed = Number.isFinite(start) && nowMs >= start ? formatDuration((nowMs - start) / 1000) : '';
      if (Number.isFinite(start) || elapsed) {
        const timeWrap = makeEl(doc, 'span', 'chat-step-time');
        if (Number.isFinite(start)) timeWrap.dataset.stepStartMs = String(start);
        if (ev.status === 'running') timeWrap.textContent = elapsed;
        else appendTimeWithDur(doc, timeWrap, ev.ts, elapsed, timeOpts);
        meta.append(timeWrap);
      }
      return;
    }
    const tEl = createChatTimeEl(doc, ev.ts, Object.assign({ cls: 'in' }, timeOpts));
    if (isStatus) {
      if (tEl) meta.append(tEl);
      return;
    }
    const dur = formatDuration(ev.durationSec);
    if (tEl && dur) {
      const timeWrap = makeEl(doc, 'span', 'chat-step-time');
      timeWrap.append(tEl, `\u00a0· ${dur}`);
      meta.append(timeWrap);
    } else if (tEl) {
      meta.append(tEl);
    } else if (dur) {
      meta.append(dur);
    }
  }

  function appendRunTime(doc, meta, summaryInfo, active, opts) {
    let runStartMs = summaryInfo.startTsMs;
    for (const ev of active) {
      const t = parseChatTsMs(ev.ts);
      if (Number.isFinite(t) && (!Number.isFinite(runStartMs) || t < runStartMs)) runStartMs = t;
    }
    const nowMs = Number.isFinite(opts.nowMs) ? opts.nowMs : Date.now();
    const isRunning = active.length > 0;
    const elapsedSec = isRunning
      ? Math.max(summaryInfo.durationSec, Number.isFinite(runStartMs) && nowMs >= runStartMs ? (nowMs - runStartMs) / 1000 : 0)
      : summaryInfo.durationSec;
    const dur = formatDuration(elapsedSec);
    if (!Number.isFinite(runStartMs) && !dur) return;
    const runTime = makeEl(doc, 'span', 'chat-run-time');
    if (isRunning && Number.isFinite(runStartMs)) {
      runTime.dataset.runStartMs = String(runStartMs);
      runTime.dataset.runDoneSec = String(summaryInfo.durationSec);
    }
    appendTimeWithDur(doc, runTime, Number.isFinite(runStartMs) ? runStartMs : null, dur, { nowMs });
    meta.append(runTime);
  }

  function appendMetaTime(doc, summaryEl, ev, opts) {
    const tEl = createChatTimeEl(doc, ev && ev.ts, { cls: 'in', nowMs: opts.nowMs });
    if (!tEl) return;
    const meta = makeEl(doc, 'span', 'chat-run-meta');
    meta.append(tEl);
    summaryEl.append(meta);
  }

  function renderFoldSummary(doc, text, ev, opts) {
    const sum = makeEl(doc, 'summary', 'chat-fold-sum');
    const tEl = createChatTimeEl(doc, ev && ev.ts, { cls: 'in', nowMs: opts.nowMs });
    if (tEl) {
      const meta = makeEl(doc, 'span', 'chat-run-meta');
      meta.append(tEl);
      sum.append(makeEl(doc, 'span', 'chat-fold-label', text), meta);
    } else {
      sum.textContent = text;
    }
    return sum;
  }

  function renderMetaLine(doc, cls, text, ev, opts) {
    const line = makeEl(doc, 'div', cls);
    if (ev && ev.id) line.dataset.evId = ev.id;
    const tEl = createChatTimeEl(doc, ev && ev.ts, { cls: 'chat-meta-time', nowMs: opts.nowMs });
    if (tEl) {
      line.classList.add('has-time');
      line.append(makeEl(doc, 'span', 'chat-meta-label', text), tEl);
    } else {
      line.textContent = text;
    }
    return line;
  }

  window.DASH_TERM_CHAT_TIME = Object.freeze({
    LOCAL_T_FMT,
    formatDuration,
    formatLocalTimestamps,
    parseChatTsMs,
    formatChatTime,
    formatChatTimeFull,
    createChatTimeEl,
    appendTimeWithDur,
    appendStepTime,
    appendRunTime,
    appendMetaTime,
    renderFoldSummary,
    renderMetaLine,
    updateActiveTimes,
  });
})();
