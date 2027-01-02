// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free notification rules for Control Tower v2 (window.CT_NOTIFY_RULES).
// Compares previous and next Board snapshots (needs, belt, release, landed, board, belt3d) and emits
// bounded, deduplicated plain-text alerts for newly appeared items only.
(() => {
  'use strict';

  const MAX_BATCH = 5;
  const TERMINAL_SUITES = new Set(['passed', 'failed', 'flaky']);
  const DEFAULTS = Object.freeze({
    enabled: false,
    events: Object.freeze({ needs: true, suite: true, idle: false, terminal: false }),
    sound: false,
  });

  const isObj = (v) => Boolean(v && typeof v === 'object' && !Array.isArray(v));
  const posInt = (v) => Number.isInteger(v) && v > 0;
  const shortSha = (sha) => (typeof sha === 'string' && sha.trim() ? sha.trim().slice(0, 7) : '');
  const listOf = (v) => (Array.isArray(v) ? v : []);
  const strOr = (v, fallback) => (typeof v === 'string' && v.trim() ? v.trim() : fallback);

  function stripControl(value) {
    let out = '';
    for (const ch of value) {
      const code = ch.charCodeAt(0);
      out += (code < 32 || code === 127 || ch === '`') ? ' ' : ch;
    }
    return out;
  }

  function cleanText(value, max = 140) {
    if (typeof value !== 'string') return '';
    // Strip control chars and backticks so browser notifications stay plain text with no code markup.
    const text = stripControl(value).replace(/\s+/g, ' ').trim();
    if (!text) return '';
    const chars = Array.from(text);
    return chars.length > max ? `${chars.slice(0, Math.max(0, max - 1)).join('').trimEnd()}…` : text;
  }

  function keyPart(value, fallback = 'item') {
    const raw = stripControl(String(value == null ? '' : value));
    const s = raw.replace(/[:\s]+/g, '-').replace(/^-+|-+$/g, '');
    return s || fallback;
  }

  function normalizePrefs(raw) {
    const src = isObj(raw) ? raw : {};
    const ev = isObj(src.events) ? src.events : {};
    return {
      enabled: typeof src.enabled === 'boolean' ? src.enabled : DEFAULTS.enabled,
      events: {
        needs: typeof ev.needs === 'boolean' ? ev.needs : DEFAULTS.events.needs,
        suite: typeof ev.suite === 'boolean' ? ev.suite : DEFAULTS.events.suite,
        idle: typeof ev.idle === 'boolean' ? ev.idle : DEFAULTS.events.idle,
        terminal: typeof ev.terminal === 'boolean' ? ev.terminal : DEFAULTS.events.terminal,
      },
      sound: typeof src.sound === 'boolean' ? src.sound : DEFAULTS.sound,
    };
  }

  function samePrefs(a, b) {
    const na = normalizePrefs(a);
    const nb = normalizePrefs(b);
    return na.enabled === nb.enabled && na.sound === nb.sound
      && na.events.needs === nb.events.needs && na.events.suite === nb.events.suite
      && na.events.idle === nb.events.idle && na.events.terminal === nb.events.terminal;
  }

  function toggleTerminal(raw) {
    const prefs = normalizePrefs(raw);
    if (!prefs.enabled) {
      prefs.enabled = true;
      prefs.events = { needs: false, suite: false, idle: false, terminal: true };
    } else {
      prefs.events.terminal = !prefs.events.terminal;
    }
    return prefs;
  }

  const onBuildHost = (id) => typeof id === 'string' && id.startsWith('host-');

  // A failed host read says nothing about which remote sessions ended.
  function keepRemoteSessions(rows, previous) {
    for (const session of previous) {
      const id = session?.id;
      if (onBuildHost(id) && !rows.has(id)) rows.set(id, session);
    }
  }

  // When a session's wait began, by the Board host's clock. A build host stamps agentUpdatedAt by its own clock, which can
  // be ahead or behind; the server gives waitingSince for it once it has read that clock. '' when the time is not known.
  const waitSince = (s) => s.waitingSince ?? (onBuildHost(s.id) ? '' : s.agentUpdatedAt);

  // For a wait whose time is not known: a time by which it had begun, by the Board host's clock, if the server gave one.
  const waitBy = (s) => (waitSince(s) ? '' : s.waitingBy || '');

  // When a session's last turn ended, by the Board host's clock, as agentDoneAt can be by a build host's clock. '' when
  // the time is not known.
  const turnEnd = (s) => s.agentDoneSince ?? (onBuildHost(s.id) ? '' : s.agentDoneAt);

  const terminalPrefix = 'conveyor-term-waiting:';
  const waiting = s => !s.dead && s.agentState === 'waiting';
  const terminalKey = s => terminalPrefix + s.id + (s.agentUpdatedAt ? ':' + s.agentUpdatedAt : '');
  // One key for each finished turn. It is the same when the session becomes idle, so that change gives no alert.
  const doneKey = turn => `conveyor-term-done:${turn.id}:${turn.mark}`;
  // The finished turns of a session, the newest first: a split session can have one in each pane. mark names the turn: its
  // end and its pane's id, as two panes can finish in the same second, also when one of them closes between two reads.
  const doneTurns = s => (s.dead ? [] : [s, ...(s.agentMoreDone || [])]).filter(turn => turn.agentDoneAt)
    .map(({ agentDoneAt, agentDonePane = '', agentDoneSince, agentJustDone, onlyHere }) => (
      { id: s.id, agentDoneAt, agentDoneSince, agentJustDone, onlyHere, mark: agentDoneAt + agentDonePane }));

  function terminalDiff(prevSessions, nextSessions, prefs, seen, activeSessionId) {
    const p = normalizePrefs(prefs);
    if (!prevSessions || !p.enabled || !p.events.terminal) return [];
    const prior = new Set(prevSessions.filter(waiting).map(s => s.id));
    const events = [];
    for (const s of nextSessions) {
      if (s.id === activeSessionId) continue;
      for (const turn of doneTurns(s)) {
        // Only in the minute after the end: a page that was hidden can first see the turn when the session is idle.
        if (!turn.agentJustDone || seen.has(doneKey(turn))) continue;
        events.push({ key: doneKey(turn), title: 'Finished turn', body: cleanText(s.label || s.id), sessionId: s.id,
          done: true, since: turnEnd(turn), ...(turn.onlyHere && { onlyHere: true }) });
      }
      if (!waiting(s) || prior.has(s.id)) continue;
      prior.add(s.id);
      const key = terminalKey(s);
      if (!seen.has(key)) {
        events.push({ key, title: 'Waiting for input', body: cleanText(s.label || s.id), sessionId: s.id });
      }
    }
    return events;
  }

  // Call it before terminalDiff(). A wait that ended can alert again. A finished turn that an earlier read had (on loading
  // the page, with alerts off or in the session in view) never does, also if another pane hides it for a time.
  function rearmTerminalSeen(nextSessions, seen, prevSessions) {
    for (const turn of (prevSessions || []).flatMap(doneTurns)) seen.add(doneKey(turn));
    const current = new Set(nextSessions.filter(waiting).map(terminalKey));
    for (const key of seen) {
      if (key.startsWith(terminalPrefix) && !current.has(key)) seen.delete(key);
    }
  }

  function partData(part) {
    if (!isObj(part)) return null;
    if (typeof part.error === 'string' && part.error) return null;
    if (Object.prototype.hasOwnProperty.call(part, 'data')) {
      return isObj(part.data) ? part.data : null;
    }
    return part;
  }

  const safeRepo = (item) => strOr(item?.repo, 'default');

  function itemLabel(item) {
    if (strOr(item?.name, '') !== '') return cleanText(item.name, 48);
    if (posInt(item?.issue)) return `#${item.issue}`;
    if (strOr(item?.card, '') !== '') return cleanText(item.card, 48);
    return 'item';
  }

  function itemId(item) {
    if (strOr(item?.card, '') !== '') return keyPart(item.card);
    if (posInt(item?.issue)) return String(item.issue);
    if (strOr(item?.name, '') !== '') return keyPart(item.name);
    return 'item';
  }

  // line, ref and since are for the one-line alert of the Terminal tab (alertLine): the text of the alert alone, its
  // short name in a group, and when it began.
  function makeEvent({ category, repo, kind, id, state, title, body, tone, target, line, ref, since }) {
    const r = keyPart(repo, 'default');
    const k = keyPart(kind, 'event');
    const i = keyPart(id, 'item');
    const st = keyPart(state, 'open');
    return {
      key: `${r}:${k}:${i}:${st}`,
      category,
      repo: r,
      kind: k,
      id: i,
      state: st,
      title: cleanText(title, 90),
      body: cleanText(body, 140),
      tone: ['ok', 'warn', 'bad', 'info'].includes(tone) ? tone : 'info',
      target,
      line: cleanText(line) || alertText({ title: cleanText(title, 90), body: cleanText(body, 140) }),
      ref: cleanText(ref, 48),
      since: strOr(since, ''),
    };
  }

  const alertText = (ev) => (ev.body ? `${ev.title} · ${ev.body}` : ev.title);

  // What a group of alerts of one kind is a count of.
  const ALERT_KINDS = {
    blocked: 'cards blocked', push: 'pushes failed', ask: 'questions waiting', waiting: 'approvals needed',
    before: 'approvals needed before build', pipeline: 'pipeline approvals held', 'main-red': 'main test failures',
    release: 'release suites finished', fulltest: 'full test suites finished', terminal: 'agents waiting for input',
    finished: 'turns finished',
  };
  const TONE_ORDER = ['bad', 'warn', 'info', 'ok'];

  // The one line that shows alerts (in the order they came) together: {text, tone}. The newest is the one that began last.
  // One whose time is not known counts as begun when it came: not before those that came earlier. A wait with only
  // a time by which it had begun (by) can have begun before the others, so the line names no newest until an alert began
  // at that time or later. Waits that all have only that time are of one build host, and came in their order.
  function alertLine(alerts) {
    let newest, at = '';
    for (const a of alerts) {
      const since = a.since || a.by || at;
      if (since >= at) { newest = a; at = since; }
    }
    if (alerts.length === 1) return { text: newest.line, tone: newest.tone };
    const kind = alerts.every((a) => a.kind === newest.kind) ? ALERT_KINDS[newest.kind] : null;
    const unknown = !newest.since && alerts.some((a) => a.by) && !alerts.every((a) => a.by);
    const named = unknown ? '' : ` · newest: ${(kind && newest.ref) || newest.line}`;
    return {
      text: `${alerts.length} ${kind || 'alerts'}${named}`,
      tone: TONE_ORDER.find((t) => alerts.some((a) => a.tone === t)),
    };
  }

  function cardTitle(prefix, item) {
    const ref = itemLabel(item);
    const title = cleanText(item?.title, 64);
    return title ? `${prefix}: ${ref} ${title}` : `${prefix}: ${ref}`;
  }

  const cardLine = (prefix, item) => ({ line: cardTitle(prefix, item), ref: itemLabel(item), since: item.since });

  function blockedEvent(x) {
    const repo = safeRepo(x);
    if (x.push === true) {
      return makeEvent({
        category: 'needs', repo, kind: 'push', id: itemId(x), state: 'failed',
        title: `Push failed in ${repo}`, body: cardTitle('Push failed', x), ...cardLine('Push failed', x),
        tone: 'bad', target: { kind: 'view', dest: 'live', sub: 'push' },
      });
    }
    return makeEvent({
      category: 'needs', repo, kind: 'blocked', id: itemId(x), state: 'blocked',
      title: `Card blocked in ${repo}`, body: cardTitle('Blocked', x), ...cardLine('Blocked', x),
      tone: 'bad', target: { kind: 'dock', filter: 'blocked' },
    });
  }

  function groupEvents(list, kind, label, prefix, state, tone, filter) {
    const out = [];
    for (const x of listOf(list)) {
      if (!isObj(x)) continue;
      const repo = safeRepo(x);
      out.push(makeEvent({
        category: 'needs', repo, kind, id: itemId(x), state,
        title: `${label} in ${repo}`, body: cardTitle(prefix, x), ...cardLine(prefix, x),
        tone, target: { kind: 'dock', filter },
      }));
    }
    return out;
  }

  function mainRedEvents(tests) {
    const out = [];
    for (const x of listOf(tests)) {
      if (!isObj(x)) continue;
      const repo = safeRepo(x);
      const id = posInt(x.issue) ? String(x.issue) : 'main';
      const ref = posInt(x.issue) ? `#${x.issue}` : 'main';
      out.push(makeEvent({
        category: 'needs', repo, kind: 'main-red', id, state: 'failed',
        title: `Main tests failing in ${repo}`, body: `Full test failed on main (${ref}).`,
        tone: 'bad', target: { kind: 'dock', filter: 'alerts' }, ref: posInt(x.issue) ? ref : repo, since: x.since,
      }));
    }
    return out;
  }

  function needsEvents(d) {
    const cards = isObj(d?.cards) ? d.cards : null;
    const out = [];
    if (cards) {
      for (const x of listOf(cards.blocked)) if (isObj(x)) out.push(blockedEvent(x));
      out.push(...groupEvents(cards.asks, 'ask', 'Question waiting', 'Needs answer', 'asked', 'warn', 'asks'));
      out.push(...groupEvents(cards.waiting, 'waiting', 'Approval needed', 'Approval needed', 'approval', 'info', 'held'));
      out.push(...groupEvents(cards.before, 'before', 'Approve before build', 'Approve before build', 'approval', 'info', 'held'));
      out.push(...groupEvents(cards.pipeline, 'pipeline', 'Pipeline approval held', 'Pipeline approval held', 'approval', 'warn', 'held'));
    }
    out.push(...mainRedEvents(d?.tests));
    return out;
  }

  const isSuiteKind = (s) => isObj(s) && (s.kind === 'release' || s.kind === 'full test');
  const suiteTone = (state) => (state === 'passed' ? 'ok' : state === 'flaky' ? 'warn' : 'bad');

  const parseTs = (value) => {
    if (value === null || value === undefined || value === '') return null;
    if (typeof value !== 'string') return NaN;
    const ms = Date.parse(value.trim());
    return Number.isFinite(ms) ? ms : NaN;
  };

  // Key each suite by its immutable identity: release and concurrent release-prep share a version and keep step,
  // version, and since fixed, while full tests rewrite since from command start to test start (or null) and are
  // bounded below by the running entry's since timestamp so an earlier pass cannot match a rerun.
  const suiteRunKey = (repo, s) => (s.kind === 'release'
    ? `${repo}\0release\0${s.step || ''}\0${s.version || shortSha(s.sha) || ''}\0${s.since || ''}`
    : `${repo}\0${s.kind}\0${s.step || ''}\0${shortSha(s.sha) || ''}`);

  const isRunningSuite = (s) => isSuiteKind(s) && s.state === 'running' && (s.ended === null || s.ended === undefined);
  const isNonEmptyStr = (v) => typeof v === 'string' && v.length > 0;

  function runningSuites(relData) {
    const out = new Map();
    for (const rec of listOf(relData?.records)) {
      if (!isObj(rec)) continue;
      const repo = safeRepo(rec);
      for (const s of listOf(rec.suites)) {
        if (isRunningSuite(s)) {
          const key = suiteRunKey(repo, s);
          if (!out.has(key)) out.set(key, []);
          out.get(key).push({ id: isNonEmptyStr(s.id) ? s.id : null, since: s.since });
        }
      }
    }
    return out;
  }

  const hasOwn = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key);
  const sameField = (a, b) => (a ?? null) === (b ?? null);

  function sameSavedFullTest(a, b) {
    if (!isObj(a) || !isObj(b)) return false;
    if (isNonEmptyStr(a.id) && isNonEmptyStr(b.id)) return a.id === b.id;
    return sameField(a.time, b.time) && sameField(a.started, b.started)
      && sameField(a.sha, b.sha) && sameField(a.state, b.state);
  }

  function hasNewFullTestLast(prevFt, nextLast) {
    if (!isObj(prevFt) || !hasOwn(prevFt, 'last')) return false;
    if (prevFt.last === null) return isObj(nextLast);
    return isObj(nextLast) && isObj(prevFt.last) && !sameSavedFullTest(prevFt.last, nextLast);
  }

  const releaseMatchesLast = (s, last) => isObj(last)
    && (!isNonEmptyStr(s.id) || !isNonEmptyStr(last.id) || s.id === last.id)
    && sameField(s.ended, last.time) && sameField(s.since, last.started)
    && sameField(s.sha, last.sha) && sameField(s.state, last.state);

  function fullTestMatchesSince(prevSince, s, allowTie = false) {
    const pMs = parseTs(prevSince);
    if (pMs === null) return true;
    if (Number.isNaN(pMs)) return s.since === prevSince;
    const endMs = parseTs(s.ended);
    if (endMs === null || Number.isNaN(endMs) || endMs < pMs) return false;
    const sMs = parseTs(s.since);
    if (sMs !== null && (Number.isNaN(sMs) || sMs < pMs)) return false;
    return allowTie || endMs > pMs;
  }

  function fullTestMatchesRun(prevRun, s, allowTie = false) {
    if (isNonEmptyStr(prevRun.id)) return isNonEmptyStr(s.id) && s.id === prevRun.id;
    return fullTestMatchesSince(prevRun.since, s, allowTie);
  }

  function strictlyAfterSince(prevSince, s) {
    const pMs = parseTs(prevSince);
    return pMs !== null && !Number.isNaN(pMs) && fullTestMatchesSince(prevSince, s, false);
  }

  function strictlyAfterRun(prevRun, s) {
    if (isNonEmptyStr(prevRun.id)) return isNonEmptyStr(s.id) && s.id === prevRun.id;
    return strictlyAfterSince(prevRun.since, s);
  }

  function matchesRunningSuite(running, repo, s, allowTie = false) {
    const runs = running.get(suiteRunKey(repo, s));
    if (!runs) return false;
    if (s.kind === 'release') return true;
    return runs.some((prevRun) => fullTestMatchesRun(prevRun, s, allowTie));
  }

  function suiteRunId(s) {
    const base = s.version || shortSha(s.sha);
    const stamp = s.ended || s.since;
    // Include the run timestamp so a re-run on the same version or SHA emits a new alert key.
    return keyPart(stamp ? (base ? `${base}-${stamp}` : stamp) : (base || 'run'), 'run');
  }

  function releaseSuiteEvent(repo, s) {
    const isRel = s.kind === 'release';
    const detail = s.version ? `v${cleanText(String(s.version), 24)}` : shortSha(s.sha);
    return makeEvent({
      category: 'suite', repo, kind: isRel ? 'release' : 'fulltest', id: suiteRunId(s), state: s.state,
      title: `${isRel ? 'Release' : 'Full test'} suite ${s.state}`,
      body: detail ? `${repo} · ${detail} · ${s.state}` : `${repo} · ${s.state}`,
      tone: suiteTone(s.state),
      target: { kind: 'view', dest: 'live', sub: isRel ? 'release' : 'push' },
      ref: [repo, detail].filter(Boolean).join(' '), since: s.ended,
    });
  }

  function beltPushMap(belt) {
    const out = new Map();
    for (const p of listOf(belt?.pushes)) if (isObj(p) && typeof p.repo === 'string') out.set(safeRepo(p), p);
    return out;
  }

  function runningFullTestRuns(running, repo) {
    const prefix = `${repo}\0full test\0`;
    const out = [];
    for (const [key, runs] of running) if (key.startsWith(prefix)) out.push(...runs);
    return out;
  }

  function releaseSuiteEvents(prevRelease, nextRelease, running, prevPush, nextPush) {
    if (!prevRelease || !nextRelease) return [];
    const out = [];
    for (const rec of listOf(nextRelease.records)) {
      if (!isObj(rec)) continue;
      const repo = safeRepo(rec);
      const prevFt = prevPush.get(repo)?.fullTest;
      const prevLast = isObj(prevFt?.last) ? prevFt.last : null;
      const nextLast = isObj(nextPush.get(repo)?.fullTest?.last) ? nextPush.get(repo).fullTest.last : null;
      const hasNew = hasNewFullTestLast(prevFt, nextLast);
      for (const s of listOf(rec.suites)) {
        if (!isSuiteKind(s) || !TERMINAL_SUITES.has(s.state)) continue;
        const allowTie = s.kind === 'full test' && hasNew && releaseMatchesLast(s, nextLast);
        if (!matchesRunningSuite(running, repo, s, allowTie)) continue;
        // Matching running.id proves this saved result belongs to prev's run even if prev read it before marker removal.
        // Without a running id, accept an unchanged prevBelt.fullTest.last only when ended is strictly after prevSince.
        if (s.kind === 'full test' && !allowTie && prevLast && releaseMatchesLast(s, prevLast)) {
          const runs = running.get(suiteRunKey(repo, s)) || [];
          if (!runs.some((pr) => strictlyAfterRun(pr, s))) continue;
        }
        out.push(releaseSuiteEvent(repo, s));
      }
    }
    return out;
  }

  function beltSuiteEvents(prevBelt, nextBelt, running, prevPush) {
    if (!Array.isArray(prevBelt?.pushes) || !Array.isArray(nextBelt?.pushes)) return [];
    const out = [];
    for (const p of nextBelt.pushes) {
      if (!isObj(p) || typeof p.repo !== 'string') continue;
      const repo = safeRepo(p);
      const was = prevPush.get(repo);
      if (!was || was.suite !== 'running' || !TERMINAL_SUITES.has(p.suite)) continue;
      const prevFt = isObj(was.fullTest) ? was.fullTest : null;
      const prevLast = isObj(prevFt?.last) ? prevFt.last : null;
      const last = isObj(p.fullTest?.last) ? p.fullTest.last : null;
      const prevRunning = isObj(prevFt?.running) ? prevFt.running : null;
      const prevRuns = prevRunning && (isNonEmptyStr(prevRunning.id) || prevRunning.since != null)
        ? [{ id: isNonEmptyStr(prevRunning.id) ? prevRunning.id : null, since: prevRunning.since }]
        : runningFullTestRuns(running, repo);
      let runId = keyPart(p.lastPushAt || 'latest', 'latest');
      if (last) {
        const allowTie = hasNewFullTestLast(prevFt, last);
        const entry = { id: last.id, since: last.started, ended: last.time };
        if (prevRuns.length && !prevRuns.some((pr) => fullTestMatchesRun(pr, entry, allowTie))) continue;
        if (!allowTie && sameSavedFullTest(prevLast, last)
          && !prevRuns.some((pr) => strictlyAfterRun(pr, entry))) continue;
        if (last.time || last.started || last.sha) {
          runId = suiteRunId({ sha: last.sha, since: last.started, ended: last.time });
        }
      } else if (prevRuns.length) {
        // Without fullTest.last, Belt cannot verify the result belongs to the running run; defer to Release.
        continue;
      }
      out.push(makeEvent({
        category: 'suite', repo: p.repo, kind: 'fulltest', id: runId,
        state: p.suite, title: `Full test suite ${p.suite}`, body: `${p.repo} · ${p.suite}`,
        tone: suiteTone(p.suite), target: { kind: 'view', dest: 'live', sub: 'push' }, ref: p.repo,
      }));
    }
    return out;
  }

  function suiteEvents(prevRelease, nextRelease, prevBelt, nextBelt) {
    const running = runningSuites(prevRelease);
    const prevPush = beltPushMap(prevBelt);
    const nextPush = beltPushMap(nextBelt);
    return releaseSuiteEvents(prevRelease, nextRelease, running, prevPush, nextPush)
      .concat(beltSuiteEvents(prevBelt, nextBelt, running, prevPush));
  }

  function activeCount(beltData) {
    if (!beltData || !Array.isArray(beltData.cards)) return null;
    return beltData.cards.filter((c) => isObj(c) && c.landed !== true).length;
  }

  function boardQueueReady(board) {
    let total = board.queue.length;
    const others = isObj(board.others) ? board.others : {};
    if (Array.isArray(board.repos) && board.repos.length > 1) {
      for (const repo of board.repos) {
        if (repo === board.repo) continue;
        const other = others[repo];
        if (!isObj(other) || !Array.isArray(other.queue)) return null;
        total += other.queue.length;
      }
      return total;
    }
    for (const other of Object.values(others)) {
      if (!isObj(other)) continue;
      if (other.queue === null) return null;
      if (Array.isArray(other.queue)) total += other.queue.length;
    }
    return total;
  }

  function queueReadyCount(snap) {
    const belt3d = partData(snap?.belt3d);
    if (belt3d && isObj(belt3d.queue) && Array.isArray(belt3d.queue.next)) return belt3d.queue.next.length;
    const board = partData(snap?.board);
    if (board && Array.isArray(board.queue)) return boardQueueReady(board);
    const belt = partData(snap?.belt);
    if (belt && typeof belt.queueReady === 'number' && Number.isFinite(belt.queueReady)) return belt.queueReady;
    return null;
  }

  // Cards and the GitHub approval list can fail independently of decisions.
  function needsBaseline(prev, part) {
    const data = partData(part);
    if (!data?.cards) return prev;
    if (data.cards.before !== null) return data;
    return { ...data, cards: { ...data.cards, before: prev?.cards.before ?? null } };
  }

  function newNeeds(prevNeeds, nextNeeds) {
    if (!prevNeeds || !nextNeeds) return [];
    const prevKeys = new Set(needsEvents(prevNeeds).map((ev) => ev.key));
    return needsEvents(nextNeeds).filter((ev) => !prevKeys.has(ev.key)
      && (ev.kind !== 'before' || prevNeeds.cards?.before !== null));
  }

  function idleEvent(prevBelt, nextBelt, nextSnap) {
    const prevActive = activeCount(prevBelt);
    const nextActive = activeCount(nextBelt);
    if (prevActive === null || nextActive === null || prevActive < 1 || nextActive !== 0) return [];
    if (queueReadyCount(nextSnap) !== 0) return [];
    const landed = partData(nextSnap.landed);
    const count = landed && Number.isInteger(landed.count) && landed.count >= 0 ? landed.count : null;
    return [makeEvent({
      category: 'idle', repo: 'all', kind: 'idle', id: 'belt', state: 'idle',
      title: 'Belt is idle',
      body: count === null ? 'No active cards and nothing ready in the queue.' : `No active cards and empty queue (${count} landed today).`,
      tone: 'info', target: { kind: 'view', dest: 'live', sub: 'active' },
    })];
  }

  function diff(prevSnap, nextSnap, prefs, seen) {
    if (!isObj(prevSnap) || !isObj(nextSnap)) return [];
    const p = normalizePrefs(prefs);
    if (!p.enabled) return [];
    const prevBelt = partData(prevSnap.belt);
    const nextBelt = partData(nextSnap.belt);
    const candidates = [
      ...(p.events.needs ? newNeeds(partData(prevSnap.needs), partData(nextSnap.needs)) : []),
      ...(p.events.suite ? suiteEvents(partData(prevSnap.release), partData(nextSnap.release), prevBelt, nextBelt) : []),
      ...(p.events.idle ? idleEvent(prevBelt, nextBelt, nextSnap) : []),
    ];
    // Duck-type Set so callers across JS realms (e.g. vm unit tests) deduplicate identically.
    const hasSeen = seen && typeof seen.has === 'function';
    const batch = new Set();
    const out = [], more = [];
    for (const ev of candidates) {
      if ((hasSeen && seen.has(ev.key)) || batch.has(ev.key)) continue;
      batch.add(ev.key);
      (out.length < MAX_BATCH ? out : more).push(ev);
    }
    if (more.length) {
      const last = out[out.length - 1];
      const suffix = ` and ${more.length} more`;
      last.body = cleanText(last.body, 140 - suffix.length) + suffix;
      // The events left out, for a caller that shows one line for all of them.
      last.more = more;
    }
    return out;
  }

  function releaseFullTestRepos(rel) {
    const out = new Set();
    for (const rec of listOf(rel?.records)) {
      if (isObj(rec) && listOf(rec.suites).some((s) => isObj(s) && s.kind === 'full test')) out.add(safeRepo(rec));
    }
    return out;
  }

  function clearByPrefix(seen, prefix) {
    for (const k of Array.from(seen)) if (typeof k === 'string' && k.startsWith(prefix)) seen.delete(k);
  }

  function rearmSeen(nextSnap, seen, prevSnap) {
    if (!seen || typeof seen.delete !== 'function') return;
    // Reverse the comparison to find items that left Needs you.
    for (const ev of newNeeds(partData(nextSnap?.needs), partData(prevSnap?.needs))) seen.delete(ev.key);
    const nextBelt = partData(nextSnap?.belt);
    // Clear the idle dedup key once work starts again so a later busy-to-idle cycle alerts once.
    const active = activeCount(nextBelt);
    if (active !== null && active >= 1) seen.delete('all:idle:belt:idle');
    if (!Array.isArray(nextBelt?.pushes)) return;
    const relFullRepos = releaseFullTestRepos(partData(nextSnap?.release));
    // belt.pushes carries only lastPushAt, so clear prior fulltest keys when a new run starts without a release entry.
    for (const p of nextBelt.pushes) {
      if (isObj(p) && typeof p.repo === 'string' && p.suite === 'running' && !relFullRepos.has(safeRepo(p))) {
        clearByPrefix(seen, `${keyPart(p.repo, 'default')}:fulltest:`);
      }
    }
  }

  window.CT_NOTIFY_RULES = {
    DEFAULTS,
    MAX_BATCH,
    cleanText,
    alertText,
    alertLine,
    needsBaseline,
    normalizePrefs,
    samePrefs,
    toggleTerminal,
    keepRemoteSessions,
    waitSince,
    waitBy,
    turnEnd,
    doneTurns,
    terminalDiff,
    rearmTerminalSeen,
    activeCount,
    queueReadyCount,
    rearmSeen,
    diff,
  };
})();
