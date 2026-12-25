// SPDX-License-Identifier: Apache-2.0
// OSC 7501 program-status normalization for parts/ct-term.js (#3848).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const PROGRAM_STATUS_STATES = new Set(['idle', 'working', 'done', 'blocked', 'error']);
  const PROGRAM_STATUS_KINDS = new Set(['permission', 'question', 'auth']);
  const PROGRAM_STATUS_LABEL_MAX = 40;

  // Strip control, bidi override/isolate, zero-width, and BOM formatting chars from untrusted OSC 7501 text.
  function isUnsafeStatusChar(code) {
    return code < 0x20 || (code >= 0x7f && code <= 0x9f) || code === 0x061c
      || (code >= 0x200b && code <= 0x200f) || (code >= 0x202a && code <= 0x202e)
      || (code >= 0x2060 && code <= 0x206f) || code === 0xfeff;
  }

  function sanitizeProgramLabel(raw) {
    if (typeof raw !== 'string') return '';
    let stripped = '';
    for (let i = 0; i < raw.length; i += 1) {
      const code = raw.charCodeAt(i);
      if (code === 0x09 || code === 0x0a || code === 0x0d) stripped += ' ';
      else if (!isUnsafeStatusChar(code)) stripped += raw[i];
    }
    const cleaned = stripped.replace(/\s+/g, ' ').trim();
    if (!cleaned) return '';
    const chars = Array.from(cleaned);
    return chars.length > PROGRAM_STATUS_LABEL_MAX ? chars.slice(0, PROGRAM_STATUS_LABEL_MAX).join('') : cleaned;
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

  function resolveSessionAgentStatus(session, entry, effStatus) {
    if (session.dead || (effStatus !== 'idle' && effStatus !== 'connected')) return null;
    const live = effStatus === 'connected' && entry && entry.programStatus;
    if (live && PROGRAM_STATUS_STATES.has(live.state)) {
      const state = live.state === 'blocked' ? 'waiting' : live.state === 'done' ? 'idle' : live.state;
      return { ...live, state };
    }
    const state = session.agentState;
    if (!['idle', 'working', 'waiting'].includes(state)) return null;
    return { state, label: sanitizeProgramLabel(session.agentDetail) };
  }

  function sessionActivity(sessions, tabs) {
    const waitingSessions = [];
    const attached = [];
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
      if (status === 'connected') attached.push(row);
      if (row.agentState === 'waiting') waitingSessions.push(row);
    }
    return { waitingCount: waitingSessions.length, waitingSessions, attached };
  }

  function countWaitingSessions(sessions, tabs) {
    return sessionActivity(sessions, tabs).waitingCount;
  }

  window.CT_TERM_STATUS = Object.freeze({
    countWaitingSessions,
    sessionActivity,
    normalizeProgramStatus,
    resolveSessionAgentStatus,
  });
})();
