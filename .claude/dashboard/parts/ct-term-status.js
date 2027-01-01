// SPDX-License-Identifier: Apache-2.0
// OSC 7501 program-status normalization for parts/ct-term.js (#3848).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const PROGRAM_STATUS_STATES = new Set(['idle', 'working', 'done', 'blocked', 'error']);
  const PROGRAM_STATUS_KINDS = new Set(['permission', 'question', 'auth']);
  const PROGRAM_STATUS_LABEL_MAX = 40;
  const PROGRAM_STATUS_NOTE_MAX = 80;

  // Strip ANSI OSC/CSI sequences without control-character regexes (lint no-control-regex).
  function stripAnsi(raw) {
    let out = '';
    for (let i = 0; i < raw.length; i += 1) {
      if (raw.charCodeAt(i) !== 0x1b) { out += raw[i]; continue; }
      const next = raw[i + 1];
      if (next === ']') {
        i += 2;
        while (i < raw.length) {
          const c = raw.charCodeAt(i);
          if (c === 0x07) break;
          if (c === 0x1b && raw[i + 1] === '\\') { i += 1; break; }
          i += 1;
        }
      } else if (next === '[') {
        i += 2;
        while (i < raw.length) {
          const c = raw.charCodeAt(i);
          if (c >= 0x40 && c <= 0x7e) break;
          i += 1;
        }
      }
    }
    return out;
  }

  // Strip ANSI, control, bidi override/isolate, zero-width, and BOM formatting chars from untrusted text.
  function isUnsafeStatusChar(code) {
    return code < 0x20 || (code >= 0x7f && code <= 0x9f) || code === 0x061c
      || (code >= 0x200b && code <= 0x200f) || (code >= 0x202a && code <= 0x202e)
      || (code >= 0x2060 && code <= 0x206f) || code === 0xfeff;
  }

  function sanitizeProgramLabel(raw, maxLen = PROGRAM_STATUS_LABEL_MAX) {
    if (typeof raw !== 'string') return '';
    const noAnsi = raw.indexOf('\x1b') === -1 ? raw : stripAnsi(raw);
    let stripped = '';
    for (let i = 0; i < noAnsi.length; i += 1) {
      const code = noAnsi.charCodeAt(i);
      if (code === 0x09 || code === 0x0a || code === 0x0d) stripped += ' ';
      else if (!isUnsafeStatusChar(code)) stripped += noAnsi[i];
    }
    const cleaned = stripped.replace(/\s+/g, ' ').trim();
    if (!cleaned) return '';
    const chars = Array.from(cleaned);
    return chars.length > maxLen ? chars.slice(0, maxLen).join('') : cleaned;
  }

  function normalizeProgramStatus(records, clampInt) {
    if (!Array.isArray(records)) return null;
    for (let i = records.length - 1; i >= 0; i -= 1) {
      const rec = records[i];
      if (!rec || typeof rec !== 'object' || !PROGRAM_STATUS_STATES.has(rec.state)) continue;
      const out = { state: rec.state };
      if (rec.state === 'blocked' && PROGRAM_STATUS_KINDS.has(rec.kind)) out.kind = rec.kind;
      if ((rec.state === 'working' || rec.state === 'blocked')
        && typeof rec.progress === 'number' && Number.isFinite(rec.progress)) {
        out.progress = clampInt(rec.progress, 0, 100, 0);
      }
      for (const key of ['title', 'message', 'effectiveApp', 'app']) {
        const label = sanitizeProgramLabel(rec[key]);
        if (label) {
          out.label = label;
          break;
        }
      }
      return out;
    }
    return null;
  }

  // At each activity poll: whether a turn whose end the program reported here (OSC 7501) is idle by now. The server's row
  // can say so first, as the report can come late. Else the time since the report decides, with the server's own limit
  // (doneSec): a CLI without the hooks has no such row, and in a split session another pane can work.
  function settleProgramDone(entry, row, doneSec, nowMs) {
    if (entry?.programStatus?.state !== 'done') return;
    const idle = (row.agentDoneAt && row.agentState === 'idle') || nowMs - Date.parse(entry.programDoneAt) > doneSec * 1000;
    entry.programIdleDoneAt = idle ? entry.programDoneAt : '';
  }

  // The program's own report, until its finished turn is idle. A split session then shows what the server says of all its
  // panes, as the list on each other device does.
  function liveStatus(session, entry, paneCount) {
    const live = entry.programStatus;
    if (live.state === 'blocked') return { ...live, state: 'waiting', waitAt: entry.programWaitAt };
    if (live.state !== 'done' || !entry.programDoneAt || entry.programIdleDoneAt !== entry.programDoneAt) return { ...live };
    if (paneCount && session.agentState) return { state: session.agentState, label: sanitizeProgramLabel(session.agentDetail) };
    return { ...live, state: 'idle' };
  }

  function resolveSessionAgentStatus(session, entry, effStatus) {
    if (session.dead || (effStatus !== 'idle' && effStatus !== 'connected')) return null;
    const paneCount = Number.isInteger(session.paneCount) && session.paneCount > 1 ? session.paneCount : 0;
    const paneIndex = Number.isInteger(session.agentPaneIndex) && session.agentPaneIndex > 0 ? session.agentPaneIndex : 0;
    const note = sanitizeProgramLabel(session.agentNote, PROGRAM_STATUS_NOTE_MAX);
    const live = effStatus === 'connected' && entry && entry.programStatus;
    if (live && PROGRAM_STATUS_STATES.has(live.state)) {
      const out = liveStatus(session, entry, paneCount);
      if (paneCount) out.paneCount = paneCount;
      if (paneIndex) out.paneIndex = paneIndex;
      if (note) out.note = note;
      const doneAt = entry.programDoneAt || session.agentDoneAt || '';
      if (doneAt) out.doneAt = doneAt;
      return out;
    }
    const state = session.agentState;
    if (!['idle', 'working', 'done', 'waiting'].includes(state)) return null;
    const out = { state, label: sanitizeProgramLabel(session.agentDetail) };
    // In each state: the turn can have ended in one pane of a split session while another pane works or waits.
    if (typeof session.agentDoneAt === 'string' && session.agentDoneAt) out.doneAt = session.agentDoneAt;
    if (note) out.note = note;
    if (paneCount) out.paneCount = paneCount;
    if (paneIndex) out.paneIndex = paneIndex;
    return out;
  }

  function sessionActivity(sessions, tabs) {
    const waitingSessions = [];
    const attached = [];
    const rows = [];
    for (const session of sessions) {
      const { id, label, agentUpdatedAt } = session;
      const entry = tabs.get(id);
      const status = entry ? entry.status : 'idle';
      // Keep the server's wait during a handshake and between socket error and close.
      const pending = status === 'connecting' || (status === 'error' && entry.ws);
      const agent = resolveSessionAgentStatus(session, entry, pending ? 'idle' : status);
      const row = { id, label, agentState: agent?.state ?? null, agentUpdatedAt };
      const detail = agent?.kind || agent?.label;
      if (row.agentState === 'waiting' && detail) row.agentDetail = detail;
      // A wait the terminal itself reported: agentUpdatedAt is still the time of the state before it, until the next poll.
      // '' is a wait whose time is not known. The server gives the time of a build host's wait by the Board host's clock.
      const since = agent?.waitAt ?? (row.agentState === 'waiting' ? session.waitingSince : undefined);
      if (since !== undefined) row.waitingSince = since;
      else if (row.agentState === 'waiting' && session.waitingBy) row.waitingBy = session.waitingBy;
      // The server's own end of each turn, for the alert: a reconnect must not give the same turn a second time.
      for (const key of ['dead', 'agentDoneAt', 'agentDoneSince', 'agentJustDone', 'agentMoreDone']) if (session[key]) row[key] = session[key];
      rows.push(row);
      if (status === 'connected') attached.push(row);
      if (row.agentState === 'waiting') waitingSessions.push(row);
    }
    return { waitingCount: waitingSessions.length, waitingSessions, attached, rows };
  }

  function countWaitingSessions(sessions, tabs) {
    return sessionActivity(sessions, tabs).waitingCount;
  }

  window.CT_TERM_STATUS = Object.freeze({
    countWaitingSessions,
    sessionActivity,
    settleProgramDone,
    normalizeProgramStatus,
    resolveSessionAgentStatus,
    sanitizeProgramLabel,
  });
})();
