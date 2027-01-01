// SPDX-License-Identifier: Apache-2.0
// OSC 7501 program-status normalization for parts/ct-term.js (#3848).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const PROGRAM_STATUS_STATES = new Set(['idle', 'working', 'done', 'blocked', 'error']);
  const PROGRAM_STATUS_KINDS = new Set(['permission', 'question', 'auth']);
  const PROGRAM_STATUS_LABEL_MAX = 40;
  const PROGRAM_STATUS_NOTE_MAX = 80;
  // The most time that a program's own report of a turn's end comes before and after the server's time for the same end. An
  // end further away is another turn. A hook's time is in whole seconds, rounded down.
  const SAME_TURN_BEFORE_MS = 1000;
  const SAME_TURN_AFTER_MS = 2000;
  // How long a report waits for the server's end of the same turn: a hook that ends after it, and the 5 s between polls.
  const HOLD_MS = 10_000;
  // A report that first settles later than this gives no alert: the browser was suspended. A slowed hidden tab still polls
  // about once a minute, so its report settles in time.
  const LATE_MS = 120_000;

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

  const inTurn = status => status?.state === 'working' || status?.state === 'blocked';

  // Whether the server's row has a turn end newer than `known`. When a pane of a split session closes, the row can go back
  // to an older end: that is not a new turn's. Both are ISO times by the same host's clock.
  const hasLaterEnd = (row, known) => Boolean(row?.agentDoneAt) && row.agentDoneAt > (known || '');

  // Whether the server's row has the end of the turn that the program reports here (OSC 7501). An end that was known when
  // the program began to work is of the turn before. A report does not name its pane. So in a split session the end never
  // counts, as it can be another pane's: a read turn that shows as new again is better than a new turn that does not show.
  function serverHasEnd(entry, session) {
    return hasLaterEnd(session, entry.programPriorDoneAt) && ['done', 'idle'].includes(session.agentState)
      && !(session.paneCount > 1);
  }

  // Whether `next` is a finished turn of its own. In a split session a second "done" in a row can be another pane's, so it
  // is one too. With one pane it repeats the same turn. A change that only removed other reports (removed) is no report.
  const isNewDone = (entry, session, next) => next?.state === 'done'
    && (entry.programStatus?.state !== 'done' || (session?.paneCount > 1 && !next.removed));

  // Before the program's next report is stored: when the finished turn ended. A report can come after the server's row
  // gave the end of the same turn. programDoneAt is then '', and the server's state and time hold. Else the turn gets its
  // own time, and the end that the server has by now (programDoneAfter) is of an earlier turn.
  // programInSplit: the session was split when the turn began or ended, so an end on the server can be another pane's.
  // pollSeq: the number of the last activity poll that was sent. Only a poll with a higher number was sent after the report.
  // A clock cannot give that order: it can be corrected, and a browser rounds its times.
  function stampProgramDone(entry, session, next, nowMs, pollSeq) {
    entry.programInSplit = session?.paneCount > 1 || (inTurn(entry.programStatus) && entry.programInSplit);
    if (!next) entry.programDoneAt = ''; // A new turn keeps it: the unread mark of the last one stays until the session is opened.
    else if (inTurn(next) && !inTurn(entry.programStatus)) entry.programPriorDoneAt = session?.agentDoneAt;
    else if (isNewDone(entry, session, next)) {
      const known = serverHasEnd(entry, session);
      entry.programDoneAt = known ? '' : new Date(nowMs).toISOString();
      entry.programIdleDoneAt = ''; // The turn before can have the same time, and be idle.
      entry.programDonePollSeq = pollSeq;
      entry.programDoneAfter = session?.agentDoneAt;
      // A hook can also give this turn to the server: settleHeldTurns() finds out before the turn gives an alert.
      entry.programHeld = !known && (session?.paneCount > 1 || session?.agentSource === 'hook');
      if (entry.programHeld) {
        entry.heldTurns = [...(entry.heldTurns || []), { doneAt: entry.programDoneAt, priorDoneAt: entry.programPriorDoneAt }];
      }
    }
  }

  // The finished turn that only the program reported, for an alert row. The server cannot push it, so a page with a push
  // subscription must show it itself (onlyHere).
  // hostAheadMs: how far the Board host's clock is ahead of this browser's, if known.
  function programTurn(doneAt, hostAheadMs) {
    const since = Number.isFinite(hostAheadMs) ? new Date(Date.parse(doneAt) + hostAheadMs).toISOString() : '';
    return { agentDoneAt: doneAt, agentDoneSince: since, agentJustDone: true, onlyHere: true };
  }

  // Whether the program's report and the server's end are of one turn. A report does not say which pane or program it came
  // from, and panes can open and close between two polls, so only the two times decide. Never when a time is not known.
  function sameTurn(turn, id, end) {
    const gap = Date.parse(turn.agentDoneSince) - Date.parse(window.CT_NOTIFY_RULES.turnEnd({ ...end, id }));
    return gap >= -SAME_TURN_BEFORE_MS && gap <= SAME_TURN_AFTER_MS;
  }

  // At each activity poll, for each held report: if the server has the end of the same turn, the server's turn gives the
  // alert, by the server's own limit of a minute. If it has none after HOLD_MS, the report gives its own (ownTurns). One
  // end settles one report: a second report is of another turn.
  function settleHeldTurns(entry, row, hostAheadMs, nowMs) {
    if (!entry) return;
    const ends = [row, ...(row.agentMoreDone || [])].filter(end => end.agentDoneAt);
    const take = (at) => ends.splice(at, 1)[0].agentDoneAt;
    const used = []; // the ends that settled a report, at this poll or an earlier one
    for (const doneAt of entry.usedEnds || []) {
      const at = ends.findIndex(end => end.agentDoneAt === doneAt);
      if (at >= 0) used.push(take(at));
    }
    const held = entry.heldTurns || [];
    entry.usedEnds = used;
    entry.heldTurns = [];
    entry.ownTurns = [];
    for (const report of held) {
      const turn = programTurn(report.doneAt, hostAheadMs);
      const at = ends.findIndex(end => end.agentDoneAt !== report.priorDoneAt && sameTurn(turn, row.id, end));
      const age = nowMs - Date.parse(report.doneAt);
      if (at >= 0) used.push(take(at));
      else if (age < HOLD_MS) entry.heldTurns.push(report);
      else if (age < LATE_MS) entry.ownTurns.push(turn);
    }
  }

  // The address of an activity poll. While a reported turn can become idle by the server's row (settleProgramDone), the
  // server must read the sessions after it gets the poll (fresh=1): the rows that it keeps can be from before the report.
  function activityUrl(tabs) {
    const waits = [...tabs.values()].some(e => e.programStatus?.state === 'done' && e.programDoneAt && !e.programInSplit
      && e.programIdleDoneAt !== e.programDoneAt);
    return '/api/terms?state=1' + (waits ? '&fresh=1' : '');
  }

  // At each activity poll: whether a turn with its own time (programDoneAt) is idle by now. With one pane, the server's row
  // can say so first, as the report can come late. The same end as before then means that the hooks know of no new turn,
  // if the poll (pollSeq) was sent after the report, as activityUrl() then asks for rows from after it: an answer that was
  // on its way can be of the time before the turn.
  // But after a split (programInSplit) only a later end counts: the other pane can have closed and left an older one.
  // Else the time since the report decides, with the server's own limit (doneSec): a CLI without the hooks has no such
  // row, and in a split session the row can be of another pane. A turn that is idle when the session is split stays idle.
  // programDoneAt itself stays: it names the turn for the unread mark.
  function settleProgramDone(entry, row, doneSec, nowMs, pollSeq) {
    if (entry?.programStatus?.state !== 'done' || !entry.programDoneAt) return;
    const sameEndCounts = !entry.programInSplit && pollSeq > entry.programDonePollSeq;
    const idle = (row.paneCount > 1 ? entry.programIdleDoneAt === entry.programDoneAt
      : row.agentState === 'idle' && hasLaterEnd(row, sameEndCounts ? '' : entry.programDoneAfter))
      || nowMs - Date.parse(entry.programDoneAt) > doneSec * 1000;
    entry.programIdleDoneAt = idle ? entry.programDoneAt : '';
  }

  // The program's own report, until its finished turn is idle or the server has the turn's end (programDoneAt is ''). A
  // split session then shows what the server says of all its panes, as the list on each other device does.
  function liveStatus(session, entry, paneCount) {
    const live = entry.programStatus;
    if (live.state === 'blocked') return { ...live, state: 'waiting', waitAt: entry.programWaitAt };
    const byServer = entry.programDoneAt === '';
    if (live.state !== 'done' || (!byServer && (!entry.programDoneAt || entry.programIdleDoneAt !== entry.programDoneAt))) return { ...live };
    if ((paneCount || byServer) && session.agentState) return { state: session.agentState, label: sanitizeProgramLabel(session.agentDetail) };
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
      // The age counts from the server's end of the same turn: the report can have come after it. This holds in each later
      // state, as the program can report idle, or a next turn that is interrupted and so has no end.
      if (entry.programDoneAt && !paneCount && hasLaterEnd(session, entry.programDoneAfter)) out.endByServer = true;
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

  // Adds the finished turns that the program reported (OSC 7501) to an alert row: those that settleHeldTurns() found to be
  // the program's own, and the newest at once if no hook was known at the report. If the server then gives an end of that
  // newest turn after all, the two are one turn, and only the first gives an alert.
  function addProgramTurn(row, entry, session, hostAheadMs) {
    const turns = entry?.ownTurns || [];
    if (turns.length) row.agentMoreDone = [...(row.agentMoreDone || []), ...turns];
    if (!entry?.programDoneAt || entry.programHeld) return;
    const turn = programTurn(entry.programDoneAt, hostAheadMs);
    const more = row.agentMoreDone || [];
    if (sameTurn(turn, row.id, row)) delete row.agentJustDone;
    else if (more.some(end => sameTurn(turn, row.id, end))) {
      row.agentMoreDone = more.map(end => (sameTurn(turn, row.id, end) ? { ...end, agentJustDone: undefined } : end));
    } else if (entry.status === 'connected' && entry.programStatus?.state === 'done' && entry.programIdleDoneAt !== entry.programDoneAt) {
      row.agentMoreDone = [...more, turn];
    }
  }

  function sessionActivity(sessions, tabs, hostAheadMs) {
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
      // The end of each turn, for the alert: the server's own, then the one that only the program reported.
      for (const key of ['dead', 'agentDoneAt', 'agentDonePane', 'agentDoneSince', 'agentJustDone', 'agentMoreDone']) if (session[key]) row[key] = session[key];
      addProgramTurn(row, entry, session, hostAheadMs);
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
    activityUrl,
    countWaitingSessions,
    sessionActivity,
    settleHeldTurns,
    isNewDone,
    settleProgramDone,
    stampProgramDone,
    normalizeProgramStatus,
    resolveSessionAgentStatus,
    sanitizeProgramLabel,
  });
})();
