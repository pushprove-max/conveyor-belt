// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  let names, took, ago;
  window.DASH_APP.core(app => {
    names = app.STEP_NAMES;
    took = app.took;
    ago = app.ago;
    return {};
  });
  const rows = (list) => Array.isArray(list) ? list : [];
  const figure = (value, prefix = '') => Number.isFinite(value) ? prefix + value.toFixed(2) : '—';
  const PART_LABELS = { board: 'Board', tests: 'Tests' };
  const PULSE_PANELS = new Set(['board', 'machine', 'metrics', 'health', 'release', 'belt', 'tests', 'lanes', 'needs', 'landed']);
  const TAB_PANELS = {
    board: new Set(['board', 'machine', 'release', 'belt', 'lanes', 'needs', 'landed']),
    actions: new Set(['board', 'machine', 'release', 'belt', 'needs']),
    belt: new Set(['board', 'machine', 'belt']),
    needs: new Set(['board', 'machine', 'needs']),
    landed: new Set(['board', 'machine', 'landed']),
  };
  function panelImpact(id, tab, before, after) {
    if (!PULSE_PANELS.has(id)) return 'ignore';
    if (id === 'health' && (tab === 'board' || tab === 'landed')) {
      const failures = part => rows(part?.data?.records).filter(r => r.pushError).map(r => [r.repo, r.pushError]);
      if (JSON.stringify(failures(before)) !== JSON.stringify(failures(after))) return 'body';
    }
    return !TAB_PANELS[tab] || TAB_PANELS[tab].has(id) ? 'body' : 'chrome';
  }
  function partReply(body, id, repo) {
    const ps = body && typeof body === 'object' && !Array.isArray(body) && body.panels;
    if (!ps || typeof ps !== 'object' || Array.isArray(ps)) return { error: 'The Board sent no parts.' };
    const p = Object.prototype.hasOwnProperty.call(ps, id) ? ps[id] : null;
    if (!p || typeof p !== 'object' || Array.isArray(p)) return { error: `The Board sent no ${id} part.` };
    if (p.error) return { error: String(p.error) };
    if (!p.data || typeof p.data !== 'object' || Array.isArray(p.data)) return { error: `The Board sent no ${id} data.` };
    if (p.data.repo !== repo) return { error: `The Board sent the ${id} part of another project.` };
    return { data: p.data };
  }
  const faultOf = (faults, id, repo) => faults.find(f => f.id === id && f.repo === repo)?.why || '';
  function readFaults(failed, project) {
    const list = Array.isArray(failed) ? failed : typeof failed?.values === 'function' ? Array.from(failed.values()) : [];
    const out = [];
    for (const f of list) {
      if (!f || typeof f !== 'object' || typeof f.id !== 'string' || !f.id || typeof f.repo !== 'string' || !f.repo) continue;
      if (project && f.repo !== project) continue;
      out.push({ id: f.id, repo: f.repo, label: PART_LABELS[f.id] || f.id, why: String(f.why || '').trim() || 'Could not read part' });
    }
    return out;
  }
  function forRepo(primary, repo) {
    return primary?.repo === repo ? primary : primary?.others?.[repo];
  }
  function hasJobs(gj) {
    if (Array.isArray(gj)) return gj.length > 0;
    if (!gj || typeof gj !== 'object') return false;
    return Boolean(gj.jobs?.length || gj.probe || gj.cardChecks?.length
      || Object.keys(gj).some(k => k !== 'draft' && k !== 'jobs' && k !== 'probe' && k !== 'cardChecks'));
  }
  function makeCardOf(primary, data) {
    const beltAll = rows(data('belt')?.cards);
    const machine = data('machine');
    return (cardId, repo) => {
      if (!cardId) return null;
      const b = forRepo(primary, repo);
      const p = rows(machine?.projects).find(x => x.repo === repo);
      const beltCards = beltAll.filter(c => c.repo === repo && !c.landed);
      const fallback = [...rows(b?.building), ...rows(b?.review).map(c => ({ ...c, step: 'review' })), ...rows(p?.belt)];
      const c = beltCards.find(x => x.card === cardId || x.entry === cardId)
        || fallback.find(x => x && (x.card === cardId || x.entry === cardId));
      if (c) {
        const at = c.step === 'github' ? 3 : window.DASH_APP.stepAt(c.step);
        const chip = c.githubFix ? 'Fixing'
          : c.step === 'github' ? 'Waiting on GitHub'
            : window.DASH_WORKER?.step?.(c, names[at]) || c.step || 'Building';
        return { title: c.title || '', chip, tone: c.githubFix ? 'warn' : 'info' };
      }
      const held = rows(b?.held).find(x => x && x.card === cardId);
      if (held) return { title: held.title || '', chip: 'Held', tone: 'warn', unlisted: false };
      const q = rows(b?.cards).find(x => x && x.card === cardId);
      if (q) {
        const unlisted = !q.held && !(window.DASH_FOLLOWUPS?.ready?.(q) ?? true);
        return { title: q.title || '', chip: q.held ? 'Held' : 'Queued', tone: q.held ? 'warn' : 'info', unlisted };
      }
      const w = rows(b?.queue).find(x => x && x.card === cardId) || rows(b?.waits).find(x => x && x.card === cardId);
      if (w) return { title: w.title || '', chip: 'Queued', tone: 'info', unlisted: false };
      return null;
    };
  }
  function isGithubFixing(item) {
    return item?.kind === 'card-check' && item.fixRound !== null && item.fixRound !== undefined;
  }
  function githubBandSummary(items) {
    let active = 0, failed = 0, recent = 0, other = 0;
    for (const item of rows(items)) {
      if (isGithubFixing(item) || item.state === 'running' || item.state === 'pending' || item.state === 'waiting') active += 1;
      else if (['failed', 'red', 'cancelled', 'timed out', 'unverified', 'unreadable'].includes(item.state)) failed += 1;
      else if (['passed', 'done', 'skipped', 'green'].includes(item.state) || (item.kind === 'card-check' && item.unresolved === false)) recent += 1;
      else other += 1;
    }
    return [
      active && `${active} active`,
      failed && `${failed} failed`,
      recent && `${recent} recent`,
      other && `${other} open`,
    ].filter(Boolean).join(' · ');
  }
  function githubFixSummary(f) {
    if (!f || typeof f !== 'object') return '';
    const round = Number.isFinite(f.fixRound) && Number.isFinite(f.fixRounds) ? ` ${f.fixRound}/${f.fixRounds}`
      : Number.isFinite(f.fixRound) ? ` ${f.fixRound}` : '';
    const loc = f.job ? ` (${f.job}${f.jobStep ? ': ' + f.jobStep : ''})` : '';
    return `GitHub fix${round}${loc}`;
  }
  function read(panels, project, failed, nowMs = Date.now()) {
    const primary = panels.board?.data;
    const board = project ? forRepo(primary, project) : primary;
    if (!board || (project && board.repo !== project)) return null;
    const data = (name) => panels[name]?.data;
    const machine = data('machine');
    const faults = readFaults(failed, project);
    const cardOf = makeCardOf(primary, data);
    const projects = rows(machine?.projects).filter(p => !project || p.repo === project);
    const boards = [primary, ...Object.values(primary?.others || {})].filter(b => b?.repo && (!project || b.repo === project));
    const groups = boards.map(b => group(b, projects.find(p => p.repo === b.repo), data, faults, cardOf));
    for (const p of projects) if (!groups.some(g => g.repo === p.repo)) groups.push(group(p, p, data, faults, cardOf));
    if (!groups.length) return null;
    const belt = groups.flatMap(g => g.belt);
    const needs = groups.flatMap(g => g.needs);
    const landed = groups.flatMap(g => g.landed).sort((a, b) => Date.parse(b.time) - Date.parse(a.time));
    const total = groups.reduce((n, g) => n + g.total, 0);
    const foremen = rows(machine?.foremen).filter(f => !project || rows(f.projects).includes(project))
      .map(f => ({ ...f, why: offline(f) }));
    const count = key => groups.every(g => Array.isArray(g[key])) ? groups.reduce((n, g) => n + g[key].length, 0) : undefined;
    const releaseRec = rows(data('release')?.records).find(r => r.repo === board.repo);
    const allReleases = rows(data('release')?.records);
    const githubRuns = groups.map(g => {
      const rel = allReleases.find(r => r.repo === g.repo);
      const b = forRepo(primary, g.repo);
      const githubJobs = hasJobs(b?.githubJobs) ? b.githubJobs
        : hasJobs(rel?.githubJobs) ? rel.githubJobs
          : (b?.githubJobs || rel?.githubJobs || []);
      return {
        repo: g.repo,
        repoUrl: b?.repoUrl || g.dock?.repoUrl || '',
        cards: g.belt.length ? g.belt : rows(data('belt')?.cards).filter(c => c.repo === g.repo),
        suites: rows(rel?.suites),
        fullTestRuns: rows(b?.fullTest?.runs),
        remoteCi: g.dock?.remoteCi,
        githubJobs,
      };
    });
    const runsApi = globalThis.DASH_GITHUB_RUNS;
    const githubActions = runsApi
      ? runsApi.bandItems(runsApi.collect({ projects: githubRuns, cardOf }, nowMs), nowMs)
      : [];
    return {
      repo: board.repo, ...header(panels, board, groups),
      ...groups.find(g => g.repo === board.repo)?.dock, groups, belt, needs, landed, total, foremen, faults, limit: data('health')?.limit,
      multi: groups.length > 1,
      weeklyMeters: window.BELT_RULES?.weeklyMeters?.(machine, primary, data('health'), data('belt')?.cards, project, window.DASH_APP?.use?.('seat-menus', {}) || {}) || null,
      counts: [belt.length, count('queue'), count('waits'), needs.length, total],
      pushCount: count('unpushed') ?? unknown,
      machineState: machine?.state, board, release: releaseRec?.release, githubRuns, githubActions,
    };
  }

  function offline(f) {
    if (!f.held) return 'No session holds the role';
    const w = f.waiter;
    if (w?.state !== 'listening') return w?.state || 'Waiter not read';
    if (w.running === false) return 'Waiter stopped';
    const down = rows(f.watchers).find(x => !['up', 'starting'].includes(x.state));
    return down ? down.name + ' watcher ' + down.state : '';
  }

  function id(c) {
    if (c.issue) return '#' + c.issue;
    if (typeof c.name === 'string' && c.name) return window.DASH_APP.text.issueLabel(c);
    return c.name || c.card || c.decision || '—';
  }
  const STEP_WARN_SEC = 600;
  const join = (...parts) => parts.filter(Boolean).join(' · ');
  const seconds = iso => Math.max(0, Math.floor((Date.now() - Date.parse(iso)) / 1000));
  const duration = n => Number.isFinite(n) ? took(n) : '—';
  const stepWarn = iso => seconds(iso) >= STEP_WARN_SEC;
  let offlinePush = false;
  function pushAge(iso, gone, offline = offlinePush) {
    if (offline) return '';
    if (gone) return 'No sign from the push. Its process is gone.';
    return seconds(iso) > 60 ? 'No sign from the push for ' + formatAge(iso) : '';
  }
  const pushFileLabel = label => ['First failure', 'Also failed', 'Failed again'].includes(label);
  function pushWarning(h, { updated, gone, stale, unreachable }) {
    if (unreachable) return [h('span', 'warn', 'Cannot reach the build machine')];
    if (!updated && !gone && !stale) return [];
    const el = h('span', 'warn', pushAge(updated, gone || stale));
    el.dataset.pushUpdated = updated || '';
    if (gone || stale) el.dataset.gone = '1';
    return [el];
  }
  function pushFile(h, p) {
    const line = h('div', 'row pb-fact');
    const age = h('span', null, formatAge(p.fileStarted));
    age.dataset.pushFile = p.fileStarted;
    line.append('Now: ', h('code', null, p.file), ', ', age);
    return line;
  }
  function pushMerge(h, { text, url, auto }) {
    const label = h('span', null, text), el = h('span');
    el.append(url ? window.DASH_APP.text.linkTo(label, url) : label, auto && ' · ' + auto);
    return el;
  }
  function tickPush(root, offline) {
    offlinePush = offline;
    for (const el of root.querySelectorAll('[data-push-updated]')) {
      const text = pushAge(el.dataset.pushUpdated, el.dataset.gone);
      if (el.textContent !== text) el.textContent = text;
    }
    for (const el of root.querySelectorAll('[data-push-file]')) {
      const text = formatAge(el.dataset.pushFile);
      if (el.textContent !== text) el.textContent = text;
    }
  }
  function formatAge(iso, { offset = 0, mode = 'took', suffix = '' } = {}) {
    if (mode === 'left') {
      const ms = Date.parse(iso);
      return Number.isFinite(ms) ? ago(Math.max(0, ms - Date.now())) + suffix : '—';
    }
    const sec = seconds(iso);
    return Number.isFinite(sec) ? duration(sec + offset) + suffix : '—';
  }
  const keyOf = c => c.card || c.decision || id(c);
  function testCounts(c) {
    const files = c.track?.files;
    const tests = c.track?.tests || c.tests;
    const on = window.DASH_APP.currentFile(files);
    if (on) return { ...on, done: files.run, of: files.of, failed: tests?.failed };
    if (tests || !files?.of || !Number.isFinite(files.run)) return tests;
    return { done: Math.min(files.run, files.of), of: files.of, files: true };
  }
  function live(c, at, name) {
    if (c.waitsOn) return { live: window.DASH_WORKER.current(c), command: id(c.waitsOn) + ' lands first (same files)' };
    const live = window.DASH_WORKER.current(c);
    const progress = c.step !== 'github' && at === 3 && !c.track?.steps?.[at]?.ready && testCounts(c);
    const command = c.step === 'github'
      ? (globalThis.DASH_GITHUB_RUNS?.cardInline?.(c, live)?.before || 'Waiting on GitHub')
      : !live?.action && c.track?.steps?.[at]?.ready ? name : window.DASH_WORKER.description(c, live);
    return { live, progress, command };
  }
  const lastSteps = new Map();
  const fullTrack = t => Array.isArray(t?.steps) && t.steps.length === 6 && t.steps.every(s => s?.state);
  function worker(c, repo, key) {
    const track = c.track;
    const isGithub = c.step === 'github';
    const prev = key ? lastSteps.get(key) : null;
    if (key && fullTrack(track)) lastSteps.set(key, track.steps.map(s => ({ state: s.state })));
    const at = track?.at ?? (isGithub ? 3 : window.DASH_APP.stepAt(c.step));
    const bars = names.map((name, i) => {
      let state = track?.steps?.[i]?.state || window.DASH_APP.stepState(i, at, c, 'now', prev);
      if (state === 'now' && c.waitsOn) state = 'wait';
      if (i === 3 && c.testSkipped && state !== 'now') state = 'skipped';
      return { name, state };
    });
    const step = track?.steps?.[at];
    const activityStep = isGithub ? 'GitHub' : window.DASH_WORKER.step(c, names[at]);
    const name = isGithub ? 'GitHub' : (c.step === 'lint' || c.step === 'fit' ? activityStep : step?.ready ? `${names[at]}: getting ready` : names[at]);
    const preparingTest = !isGithub && at === 3 && step?.ready;
    const liveState = live(c, at, name);
    const githubInline = globalThis.DASH_GITHUB_RUNS?.cardInline?.(c, liveState.live) || null;
    const githubLive = isGithub && liveState.live?.github && typeof liveState.live.github === 'object' ? liveState.live.github : null;
    const since = preparingTest ? null : (githubLive?.startedAt || track?.since || c.stepAt);
    const elapsed = seconds(since);
    const start = c.start || c.pickedAt;
    const stepPrefix = join(name || c.step, name && 'step ' + (at + 1) + ' of 6', c.review && 'r' + c.review);
    return { ...c, repo, bars, since, start, elapsed, activityStep, age: formatAge(c.pickedAt || start, { offset: c.priorSec || 0 }),
      key: repo + '/' + keyOf(c), warning: elapsed >= STEP_WARN_SEC, ...liveState, githubInline, githubLive, stepPrefix,
      stepText: preparingTest ? stepPrefix : join(stepPrefix, duration(elapsed)) };
  }

  function stoppedCards(b, p, data) {
    const stopped = data?.cards;
    const { repo } = b, here = c => c.repo === repo;
    const waiting = stopped?.waiting ? stopped.waiting.filter(here) : rows(b.waiting);
    const blocked = stopped?.blocked ? stopped.blocked.filter(here).map(c => window.DASH_APP.needActions.withRun(c, stopped)) : rows(b.blocked);
    const details = new Map([...waiting, ...blocked].map(c => [keyOf(c), c]));
    for (const c of rows(p?.needs)) {
      if (c.card && stopped?.waiting && stopped.blocked) continue;
      if (!details.has(keyOf(c))) details.set(keyOf(c), { ...c, summaryOnly: true });
    }
    const retried = new Set(rows(data?.retried).filter(here).map(keyOf));
    return owners(repo, details, waiting, retried);
  }
  function actionable(c, retried) {
    return !c.decision && !c.summaryOnly && !retried.has(keyOf(c)) &&
      Number.isInteger(c.issue) && (c.issue > 0 || (c.issue === 0 && !!c.card));
  }
  function owners(repo, details, waiting, retried) {
    const needs = [], has = [];
    for (const c of details.values()) {
      const assigned = c.push && window.DASH_APP.needActions.pushOwner(c);
      const owner = assigned || (c.foreman?.note && !c.foreman.ask);
      const yes = c.sentence || waiting.some(x => keyOf(x) === keyOf(c));
      // A blocked card has the words Needs you shows for its state; one given back, or already on main, is blocked alone.
      const { blockedState, BLOCKED_SAYS } = window.DASH_APP.needActions;
      const [says, tone] = BLOCKED_SAYS[c.onMain || retried.has(keyOf(c)) ? 'old' : blockedState(c)];
      (owner ? has : needs).push({ ...c, repo, key: repo + '/' + keyOf(c), label: c.push ? 'Push' : yes ? 'YES?' : c.decision ? 'Decision' : says,
        kind: c.push ? 'Push' : yes ? 'Visible change' : c.decision ? 'Decision' : says, waiting: !!yes,
        actionable: actionable(c, retried),
        tone: yes || c.decision ? 'warn' : c.push ? 'bad' : tone, note: assigned || c.foreman?.note || c.sentence || c.reason, age: duration(seconds(c.since)) });
    }
    return { needs, has };
  }

  function today(b, p, day) {
    const { repo } = b, here = c => c.repo === repo;
    const source = day?.byRepo?.[repo] || day?.cards?.some(here) ? rows(day.cards).filter(here) : rows(b.landed);
    const landed = source
      .filter(c => !window.DASH_SPLIT.splitUmbrella(c)).map(c => {
        const review = rows(c.rounds).at(-1);
        return { ...c, name: fixedName(c.name), repo, verdict: [review?.verdict, review?.round && 'r' + review.round].filter(Boolean).join(' '),
          ...pushState(c) };
      });
    return { landed, total: day?.byRepo?.[repo]?.count ?? b.today?.landed ?? p?.landedToday ?? landed.length };
  }
  const unknown = 'not known';
  const fixedName = name => name?.replace(/^Main is red (?=\([a-f0-9]+\)$)/i, 'Fixed main ');
  function pushState(c) {
    if (c.pushed) return { push: 'pushed', pushTone: 'ok' };
    // pushStep: a brief row of Landed Today has no track (landedBrief, conveyor/lib/snapshot.sh).
    const state = c.pushStep ?? c.track?.steps?.[5]?.state;
    if (c.inPush || state === 'failed' || state === 'now') return { push: 'in this push', pushTone: state === 'now' ? 'info' : 'subdued' };
    return { push: c.pushed === false ? 'waits for push' : unknown, pushTone: 'subdued' };
  }
  function starts(rules, timeLabel) {
    if (rules?.push === false) return 'Use Push now';
    if (rules?.pushbatch === false) return rules.push ? 'After each landing' : unknown;
    const when = rules?.pushbatchwhen;
    if (!rules?.pushbatch || !when) return unknown;
    const at = typeof when === 'number' ? when + (when === 1 ? ' landing' : ' landings') : timeLabel(when);
    return 'At ' + at + ', or when the belt is empty';
  }
  function pushProgress({ stage, files }) {
    const retry = stage === 'retry', search = stage === 'search';
    const tag = retry ? 'Checking failures' : search ? 'Finding the cause' : 'Testing';
    const facts = [];
    if (![files?.done, files?.chosen, files?.failed].every(Array.isArray)) return { tag, text: '', facts };
    const done = files.done.length, chosen = files.chosen.length, failed = files.failed.length;
    const count = chosen === 1 ? 'file' : 'files';
    const progress = done + ' of ' + chosen;
    const runs = search && Number.isInteger(files.run) && Number.isInteger(files.of);
    // Between two runs the record keeps run and of with no commit: that run is done.
    const running = runs && typeof files.commit === 'string';
    let text;
    if (retry) {
      text = `Running ${chosen} failed ${count} again, each alone: ${done} done · ${done - failed} passed · ${failed} failed again`;
    } else if (search) {
      text = `Looking for the landing that broke ${chosen} ${count}: ` +
        (running ? `run ${files.run} of at most ${files.of}, at ${files.commit.slice(0, 9)}` :
          runs ? `${files.run} of at most ${files.of} runs done` : progress);
    } else {
      text = progress + ' test files · ' + failed + ' to check again';
      if (files.skipped) text += ' · ' + files.skipped + ' skipped, passed before';
    }
    if (files.resume) text += ' · ' + files.resume;
    if (retry || search) for (const file of files.failed) facts.push(['Failed again', file]);
    // A search keeps its file in now between two runs, when no test runs.
    return { tag, text, facts, file: search && !running ? null : files.now, fileStarted: files.started,
      bar: runs ? { done: running ? files.run - 1 : files.run, chosen: files.of, progress: text } : done < chosen ? { done, chosen, progress: text } : null };
  }
  const landsAsPr = b => (b.control?.landAs ?? b.packLandAs) === 'pr';
  // The open pull request that waits for its merge, or null.
  function toMerge(b) {
    const pr = b.landingPr;
    if (!landsAsPr(b) || !Number.isInteger(pr?.number) || pr.merged) return null;
    const rule = b.control?.prMerge ?? b.packPrMerge;
    return { text: '#' + pr.number + ', ' + (pr.cards ?? unknown) + (pr.cards === 1 ? ' card' : ' cards'),
      url: /^https:\/\//.test(pr.url) ? pr.url : null,
      auto: rule === 'release' ? 'Release' : rule === 'idle' ? 'Idle' : '' };
  }
  function pushInfo(b, error, landed, unpushed, timeLabel) {
    if (b.pushing?.unknown) return { current: [], waiting: [], facts: [], head: unknown,
      tag: unknown, tone: 'warn', text: b.pushing.unknown, unknown: true };
    const run = b.pushing;
    const manual = b.control?.rules?.push === false;
    const undivided = run && !Array.isArray(run.cards);
    const carried = new Set(rows((run || error)?.cards).map(c => c.card));
    const byCard = new Map(landed.map(c => [c.card, c]));
    const current = [], waiting = [], facts = [];
    for (const item of rows(unpushed)) {
      const c = byCard.get(item.card);
      if (undivided) {
        if (c) Object.assign(c, { push: 'landed', pushTone: 'subdued' });
        continue;
      }
      // The kept track may predate this batch or still describe its predecessor.
      if (c && Array.isArray((run || error)?.cards)) {
        c.push = carried.has(item.card) ? 'in this push' : 'waits for push';
        c.pushTone = run && carried.has(item.card) ? 'info' : 'subdued';
      }
      const inside = c ? c.push === 'in this push' : carried.has(item.card);
      const row = c ? { ...c, title: c.title || item.title } : { ...item, name: fixedName(item.name), time: item.since };
      (inside ? current : waiting).push(row);
    }
    const n = undivided ? unpushed?.length : run ? carried.size : current.length;
    const size = n + (n === 1 ? ' landing' : ' landings');
    const merge = toMerge(b);
    const info = { current: current.reverse(), waiting: waiting.reverse(), facts, merge };
    const safeHttps = u => (typeof u === 'string' && /^https:\/\//.test(u) ? u : null);
    if (run && run.actions === true) {
      const files = run.files;
      const done = Array.isArray(files?.done) ? files.done.length : null;
      const chosen = Array.isArray(files?.chosen) ? files.chosen.length : null;
      const mDone = Number.isInteger(run.actionsDone) && run.actionsDone >= 0 ? run.actionsDone : null;
      const mTotal = Number.isInteger(run.actionsMachines) && run.actionsMachines > 0 ? run.actionsMachines : null;
      const bar = done !== null && chosen !== null && chosen > 0 && (done > 0 || !mDone)
        ? { done, chosen, progress: `${done} of ${chosen} test files` }
        : mDone !== null && mTotal !== null
          ? { done: Math.min(mDone, mTotal), chosen: mTotal, progress: `${mDone} of ${mTotal} GitHub machines` }
          : done !== null && chosen !== null && chosen > 0
            ? { done, chosen, progress: `${done} of ${chosen} test files` } : null;
      return { ...info, actions: true, actionsRun: true,
        actionsMachines: Number.isInteger(run.actionsMachines) && run.actionsMachines > 0 ? run.actionsMachines : null,
        actionsUrl: safeHttps(run.actionsUrl),
        head: size + ', tests running on GitHub Actions',
        tag: run.stale ? 'Push stopped' : 'Running', tone: run.stale ? 'warn' : 'info',
        commit: run.sha?.slice(0, 7), testing: true, text: bar ? bar.progress : '', bar, undivided,
        updated: run.updated, unreachable: b.unreachable,
        at: run.started, started: run.started, running: !run.stale, gone: run.stale };
    }
    if (run) {
      const files = run.files;
      const testing = run.stage ? ['tests', 'retry', 'search'].includes(run.stage) : !!files;
      const checking = run.stage === 'checking';
      const preparing = checking || run.stage === 'worktree' || run.stage === 'choosing';
      let text = ['ready', 'hook', 'pushed', 'ended', 'push'].includes(run.stage) ? 'Push to GitHub' : run.stage || unknown;
      let bar = null;
      if (run.stage === 'worktree') text = 'Getting the worktree ready';
      if (run.stage === 'choosing') text = 'Choosing the test files' + (undivided ? '' : ' for ' + size);
      if (checking) {
        text = 'Checking which test files can be skipped';
        if (Number.isInteger(files?.checked) && files.total > 0) {
          text += ': ' + files.checked + ' of ' + files.total;
          if (files.checked < files.total) bar = { done: files.checked, chosen: files.total, progress: text };
        }
      }
      return { ...info, head: undivided ? (n == null ? '' : size) : size + ' in one push',
        tag: preparing ? 'Preparing' : 'Pushing', tone: run.stale ? 'warn' : 'info',
        commit: run.sha?.slice(0, 7), testing: preparing || testing, text, bar, undivided,
        updated: run.updated, unreachable: b.unreachable,
        // A search shows its own time, as the push can have run for long before it.
        at: run.stage === 'search' && !run.stale ? run.since : run.started, started: run.started, running: !run.stale, gone: run.stale,
        ...(testing ? pushProgress(run) : {}),
        ...(run.stale ? { tag: 'Push stopped', text: '', file: null, bar: null } : {}),
      };
    }
    if (error && error.actions === true && error.actionsWait === true) {
      return { ...info, actions: true, actionsWait: true,
        head: size + ' wait: GitHub Actions did not start the tests',
        tag: 'Waiting', tone: 'warn', at: error.time, started: error.time,
        githubReason: typeof error.githubReason === 'string' && error.githubReason ? error.githubReason : (typeof error.reason === 'string' ? error.reason : ''),
        retryAt: typeof error.retryAt === 'string' ? error.retryAt : null,
        actionsUrl: safeHttps(error.actionsUrl),
        commit: error.sha?.slice(0, 7), testing: false, text: '' };
    }
    if (error && error.actions === true && error.kind === 'check' && error.check !== 'privacy') {
      const failed = rows(error.failedChecks);
      const countText = failed.length + ' test file' + (failed.length === 1 ? '' : 's') + ' failed';
      return { ...info, actions: true, actionsFailed: true,
        head: size + ', ' + countText + ' on GitHub Actions',
        tag: 'Failed', tone: 'bad', at: error.time, started: error.started || error.time,
        tookSec: typeof error.sec === 'number' ? error.sec : null,
        chosenCount: Number.isInteger(error.actionsChosen) && error.actionsChosen > 0 ? error.actionsChosen : null,
        failedFiles: failed,
        actionsUrl: safeHttps(error.actionsUrl),
        commit: error.sha?.slice(0, 7), testing: true, text: countText };
    }
    if (error) {
      const fix = error.fix, failed = error.failedChecks;
      const unit = failed?.[0]?.startsWith('batch ') ? 'check' : 'test file';
      const needsFix = error.kind === 'check' && fix?.state !== 'landed';
      const commit = error.sha?.slice(0, 7);
      const name = fix?.name || byCard.get(fix?.card)?.name || (commit ? 'Main is red (' + commit + ')' : fix?.card || unknown);
      const state = fix?.state, stage = fix?.step || state;
      const step = stage === 'lint' || stage === 'fit' ? window.DASH_WORKER.step({ step: stage }) : names[window.DASH_APP.stepAt(stage)];
      facts.push(['First failure', failed?.[0] || error.check || unknown],
        ...rows(failed).slice(1).map(file => ['Also failed', file]),
        ['Fix card', step ? join('in ' + step, fix.since && formatAge(fix.since)) :
          fix ? join(state === 'landed' ? fixedName(name) : name, state || unknown) : unknown],
        ['Next', !step && fix?.needsYou ? 'Check Needs you' :
          manual ? starts(b.control.rules, timeLabel) + (needsFix ? ' when the fix lands' : '') :
          needsFix ? 'The push runs again when the fix lands' : state === 'landed' ? 'The push runs again' : 'Conveyor tries again']);
      return { ...info, head: size + ' in this push', tag: 'Push failed', tone: 'bad', at: error.time, started: error.started,
        commit, testing: error.kind === 'check',
        text: failed ? failed.length + ' ' + unit + (failed.length === 1 ? '' : 's') + ' failed' : unknown };
    }
    if (waiting.length) {
      facts.push(['Starts', starts(b.control?.rules, timeLabel)]);
      return { ...info, head: 'no push is running', tag: 'Waiting', tone: 'warn',
        text: waiting.length + (waiting.length === 1 ? ' landing waits' : ' landings wait') + ' for the next push' };
    }
    // The pull request is the head here, so it gets no row of its own.
    if (merge) return { ...info, merge: null, head: join('1 pull request waits', merge.auto), tag: 'Waits for merge',
      tone: 'warn', pr: true, url: merge.url, text: merge.text };
    const merged = b.landingMerged;
    if (landsAsPr(b) && merged?.merged) return { ...info, head: 'nothing waits', tag: 'Merged', tone: 'ok',
      pr: true, text: '#' + merged.number, at: merged.merged };
    const last = b.pushLast;
    if (!unpushed || last?.ok !== true || last.started === false)
      return { ...info, head: unpushed ? 'nothing waits' : unknown, tag: unknown, tone: 'subdued', text: unknown };
    return { ...info, head: 'nothing waits', tag: 'Pushed', tone: 'ok',
      text: last?.sha?.slice(0, 7) || unknown, at: last?.time };
  }
  function pick(b, p, belt) {
    const queue = b.queue, waits = b.waits?.filter(c => !c.forced) ?? p?.waiting;
    const held = new Map();
    for (const c of rows(b.skipped)) { const rule = window.DASH_APP.text.ruleName(c.rule); held.set(rule, (held.get(rule) || 0) + 1); }
    if (b.held?.length) held.set('held', b.held.length);
    const fu = window.DASH_FOLLOWUPS.followups({ belt, queue, cards: b.cards, order: b.control?.order });
    const next = fu.next.length + fu.issues.length;
    const heldCount = fu.held.length + rows(b.held).filter(c => c.followup).length;
    return { queue, waits, ready: rows(queue).slice(0, 5),
      emptyPick: queue?.length === 0 && waits?.length === 0 && !b.open?.umbrellas?.length && !fu.next.length,
      queueCount: join((queue?.length ?? '—') + ' ready', (waits?.length ?? '—') + ' wait'),
      parents: rows(b.open?.umbrellas), held: [...held].map(([rule, n]) => n + ' ' + rule).join(' · '),
      follow: { belt: fu.belt.length, next, held: heldCount, cards: fu.next, total: fu.belt.length + next + heldCount },
    };
  }
  function mapText(map) {
    return map?.state === 'made' ? join(map.sources + ' src', map.tests + ' tests', map.age != null && '(' + map.age + ' behind)')
      : map?.state === 'running' ? map.done + '/' + map.of + ' test files' : join(map?.state, map?.why);
  }
  function laneRows(lanes) {
    return ['fast', 'research'].map(name => {
      const l = lanes?.[name];
      const state = l?.landing?.state;
      const label = name === 'fast' ? 'Fast' : 'Research';
      if (!lanes) return [label, 'Not read'];
      if (!l?.present) return [label, 'Idle'];
      const head = join(l.run?.active && 'working', l.ahead && l.ahead + ' ahead', l.dirty && l.dirty + ' uncommitted',
        state === 'none' ? 'not landed' : state);
      const at = l.run?.lastAt && Number.isFinite(Date.parse(l.run.lastAt)) ? l.run.lastAt : null;
      const value = join(head, l.run?.lastAt && duration(seconds(l.run.lastAt)) + ' ago') || 'Idle';
      return at ? [label, value, at, head] : [label, value];
    });
  }
  function workers(b, p, data) {
    const repo = b.repo, here = c => c.repo === repo;
    const cards = rows(data('belt')?.cards).filter(c => here(c) && !c.landed);
    const fallback = [...rows(b.building), ...rows(b.review).map(c => ({ ...c, step: 'review' }))];
    const source = Array.isArray(data('belt')?.cards) && (cards.length || data('belt').byRepo?.[repo] || data('belt').behind?.some(here))
      ? cards : p?.belt ?? fallback;
    const kept = new Set(fallback.filter(c => c.stays && c.card).map(c => c.card));
    const liveKeys = new Set();
    const out = source.filter(c => !c.landed).map(c => {
      const key = typeof c.card === 'string' && c.card ? repo + ':' + c.card : null;
      if (key) liveKeys.add(key);
      return worker({ ...c, stays: c.stays ?? kept.has(c.card) }, repo, key);
    });
    for (const key of lastSteps.keys()) if (key.startsWith(repo + ':') && !liveKeys.has(key)) lastSteps.delete(key);
    return out;
  }
  function group(b, p, data, faults = [], cardOf = () => null) {
    const repo = b.repo, here = c => c.repo === repo;
    const belt = workers(b, p, data);
    const projectTests = forRepo(data('tests'), repo);
    const map = projectTests?.testMap;
    const testsFault = faultOf(faults, 'tests', repo);
    const lanes = rows(data('lanes')?.records).find(here);
    const paused = p?.mode === 'pause' || b.control?.mode === 'pause' || p?.state === 'paused';
    const mode = b.control?.mode ?? p?.mode;
    const day = today(b, p, data('landed'));
    const rel = rows(data('release')?.records).find(here);
    const health = rows(data('health')?.records).find(here);
    const unpushed = b.unpushed ?? health?.unpushed;
    const push = pushInfo(b, health?.pushError, day.landed, unpushed, time => time + ' UTC');
    const rawCi = Object.hasOwn(b, 'remoteCi') && b.remoteCi !== undefined ? b.remoteCi
      : (rel && Object.hasOwn(rel, 'remoteCi') && rel.remoteCi !== undefined ? rel.remoteCi : health?.remoteCi);
    const repoUrl = b.repoUrl || rel?.url || '';
    const remoteCi = globalThis.DASH_GITHUB_RUNS?.pushInline?.(rawCi, (cardId) => cardOf(cardId, repo), repoUrl) || null;
    return { repo, belt, paused, mode, dock: dock({ ...b, remoteCi: rawCi, repoUrl }), requeue: belt.filter(c => !c.stays).length,
      debug: projectTests?.testSummary?.debug ?? rows(projectTests?.testActions?.actions).filter(a => a.action === 'debug' && a.round),
      ...stoppedCards(b, p, data('needs')), ...day,
      slots: (p?.used ?? belt.length) + '/' + (p?.cap ?? b.cap ?? '—'),
      ...pick(b, p, belt), unpushed, push, remoteCi, repoUrl, map: mapText(map), testsFault, lanes: laneRows(lanes) };
  }
  function header(panels, board, groups) {
    const machine = panels.machine?.data;
    const records = rows(panels.metrics?.data?.records);
    const rates = groups.map(g => records.find(p => p.repo === g.repo)?.rates?.h24)
      .filter(r => groups.length === 1 || r?.runningHours !== 0);
    const sum = key => rates.every(r => Number.isFinite(r?.[key])) ? rates.reduce((n, r) => n + r[key], 0) : null;
    const proj = groups.length === 1 ? rows(machine?.projects).find(p => p.repo === groups[0].repo) : null;
    const todayUsd = groups.length > 1 ? machine?.todayUsd
      : (proj && Array.isArray(proj.todayParts) && Number.isFinite(proj.todayUsd) ? proj.todayUsd : board.todayUsd);
    const todayParts = groups.length > 1 ? machine?.todayParts : proj?.todayParts;
    const host = machine?.host ?? panels.health?.data?.host?.name ?? '—';
    return {
      host,
      details: join(host, machine?.state, machine?.used != null && machine.used + '/' + (machine.cap ?? '—') + ' slots'),
      metric: `${figure(sum('cardsPerHour'))}/h · ${figure(sum('usdPerHour'), '$')}/h`,
      spend: figure(todayUsd, '$'),
      ...(Array.isArray(todayParts) ? { todayParts } : {}),
    };
  }
  function dock({ control, unpushed, pushing, pushLast, pushError, fullTest, landingPr, remoteCi, repoUrl }) {
    const mode = control?.mode;
    const pending = unpushed?.length;
    const running = fullTest?.running;
    const last = fullTest?.last, elapsed = seconds(last?.ended);
    const hasSuite = Number.isFinite(elapsed) && Boolean(last.state);
    return {
      mode, pending,
      mergePr: Number.isInteger(landingPr?.number) && !landingPr.merged ? landingPr.number : null,
      remoteCi, repoUrl,
      suiteResult: hasSuite ? last.state + ' ' + duration(elapsed) + ' ago' : '',
      suiteEnded: hasSuite ? last.ended : null,
      suiteState: hasSuite ? last.state : '',
      canPush: !!pending && (!pushing || pushing.stale === true) && !(running && typeof running === 'object'),
      anyway: globalThis.DASH_PUSH_ANYWAY.offer({ unpushed, pushing, last: pushLast, error: pushError, fullTest }),
      action: mode === 'run' ? 'pause' : ['pause', 'stop'].includes(mode) ? 'resume' : null,
    };
  }
  function beltRows(d) {
    const pushes = [];
    const grouped = new Set();
    for (const b of rows(d.pushes)) {
      const details = new Map(rows(b.landed).map(c => [c.card, c]));
      const landed = rows(b.unpushed).filter(item => details.has(item.card)).map(item => {
        const c = details.get(item.card);
        return { ...item, ...c, name: fixedName(c.name || item.name), ...pushState(c) };
      });
      const push = pushInfo(b, b.pushError, landed, b.unpushed, time => window.DASH_APP.schedule().label(time));
      if (!push.pr && !push.unknown && !push.running && !push.gone && !push.current.length && !push.waiting.length) continue;
      for (const item of rows(b.unpushed)) grouped.add(b.repo + ':' + item.card);
      const waiting = !push.pr && !push.unknown && !push.running && !push.gone && !b.pushError;
      const active = push.actionsWait ? -1 : push.testing || push.actionsFailed ? 0 : 1;
      const track = { at: push.running ? active : null, since: push.started,
        steps: ['Tests', 'Push to GitHub'].map((name, i) => ({ name,
          state: push.unknown || waiting || push.actionsWait || i > active ? 'todo' : i < active ? 'done' : push.running ? 'now' : 'failed' })) };
      pushes.push({ repo: b.repo, batchPush: { b, push, waiting, track } });
    }
    return d.cards.filter(c => !c.landed || !grouped.has(c.repo + ':' + c.card) ||
      c.track?.reason?.startsWith('GitHub did not close the issue')).concat(pushes);
  }
  window.UNITS = { read, id, join, partReply, panelImpact, formatAge, stepWarn, pushAge, pushProgress,
    pushWarning, pushFile, pushMerge, pushFileLabel, tickPush, beltRows, fixedName, pushState,
    githubBandSummary, githubFixSummary, isGithubFixing };
})();
