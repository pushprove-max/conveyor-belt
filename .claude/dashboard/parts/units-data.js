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
    board: new Set(['board', 'machine', 'belt', 'lanes', 'needs', 'landed']),
    actions: new Set(['board', 'machine', 'release', 'belt', 'needs']),
    belt: new Set(['board', 'machine', 'belt']),
    needs: new Set(['board', 'machine', 'needs']),
    landed: new Set(['board', 'machine', 'landed']),
  };
  function panelImpact(id, tab) {
    if (!PULSE_PANELS.has(id)) return 'ignore';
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
  function read(panels, project, failed) {
    const primary = panels.board?.data;
    const board = project ? forRepo(primary, project) : primary;
    if (!board || (project && board.repo !== project)) return null;
    const data = (name) => panels[name]?.data;
    const machine = data('machine');
    const faults = readFaults(failed, project);
    const projects = rows(machine?.projects).filter(p => !project || p.repo === project);
    const boards = [primary, ...Object.values(primary?.others || {})].filter(b => b?.repo && (!project || b.repo === project));
    const groups = boards.map(b => group(b, projects.find(p => p.repo === b.repo), data, faults));
    for (const p of projects) if (!groups.some(g => g.repo === p.repo)) groups.push(group(p, p, data, faults));
    if (!groups.length) return null;
    const belt = groups.flatMap(g => g.belt);
    const needs = groups.flatMap(g => g.needs);
    const landed = groups.flatMap(g => g.landed).sort((a, b) => Date.parse(b.time) - Date.parse(a.time));
    const total = groups.reduce((n, g) => n + g.total, 0);
    const foremen = rows(machine?.foremen).filter(f => !project || rows(f.projects).includes(project))
      .map(f => ({ ...f, why: offline(f) }));
    const count = key => groups.every(g => Array.isArray(g[key])) ? groups.reduce((n, g) => n + g[key].length, 0) : undefined;
    return {
      repo: board.repo, ...header(panels, board, !project && groups.length > 1),
      ...dock(board.repo ? board : {}), groups, belt, needs, landed, total, foremen, faults, limit: data('health')?.limit,
      counts: [belt.length, count('queue'), count('waits'), needs.length, total],
      machineState: machine?.state, board, release: rows(data('release')?.records).find(r => r.repo === board.repo)?.release,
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
    return { done: Math.min(files.run, files.of), of: files.of };
  }
  function live(c, at, name) {
    if (c.waitsOn) return { command: id(c.waitsOn) + ' lands first (same files)' };
    const progress = at === 3 && !c.track?.steps?.[at]?.ready && testCounts(c);
    const action = c.live?.action || '';
    const tool = /^([\w.-]+): (.*)$/s.exec(action);
    const command = tool?.[2] || action || c.track?.reason || c.reason || name || c.step;
    return { progress, command, tool: progress ? 'Test' : tool?.[1] };
  }
  function worker(c, repo) {
    const track = c.track;
    const at = track?.at ?? window.DASH_APP.stepAt(c.step);
    const bars = names.map((name, i) => {
      let state = track?.steps?.[i]?.state || (i < at ? 'done' : at === i ? 'now' : 'todo');
      if (state === 'now' && c.waitsOn) state = 'wait';
      if (i === 3 && c.testSkipped && state !== 'now') state = 'skipped';
      return { name, state };
    });
    const step = track?.steps?.[at];
    const name = c.step === 'lint' ? 'Lint' : step?.ready ? `${names[at]}: getting ready` : names[at];
    const preparingTest = at === 3 && step?.ready;
    const since = preparingTest ? null : track?.since || c.stepAt;
    const elapsed = seconds(since);
    const start = c.start || c.pickedAt;
    const stepPrefix = join(name || c.step, name && 'step ' + (at + 1) + ' of 6', c.review && 'r' + c.review);
    return { ...c, repo, bars, since, start, elapsed, age: formatAge(c.pickedAt || start, { offset: c.priorSec || 0 }),
      key: repo + '/' + keyOf(c), warning: elapsed >= STEP_WARN_SEC, ...live(c, at, name), stepPrefix,
      stepText: preparingTest ? stepPrefix : join(stepPrefix, duration(elapsed)) };
  }

  function stoppedCards(b, p, data) {
    const stopped = data?.cards;
    const { repo } = b, here = c => c.repo === repo;
    const waiting = stopped?.waiting ? stopped.waiting.filter(here) : rows(b.waiting);
    const blocked = stopped?.blocked ? stopped.blocked.filter(here) : rows(b.blocked);
    const details = new Map([...waiting, ...blocked].map(c => [keyOf(c), c]));
    for (const c of rows(p?.needs)) {
      if (c.card && stopped?.waiting && stopped.blocked) continue;
      if (!details.has(keyOf(c))) details.set(keyOf(c), { ...c, summaryOnly: true });
    }
    const retried = new Set(rows(data?.retried).filter(here).map(keyOf));
    return owners(repo, details, waiting, retried);
  }
  function actionable(c, retried) {
    return !c.decision && !c.summaryOnly && !c.push && !retried.has(keyOf(c)) &&
      Number.isInteger(c.issue) && (c.issue > 0 || (c.issue === 0 && !!c.card));
  }
  function owners(repo, details, waiting, retried) {
    const needs = [], has = [];
    for (const c of details.values()) {
      const owner = c.foreman?.note && !c.foreman.ask;
      const yes = c.sentence || waiting.some(x => keyOf(x) === keyOf(c));
      (owner ? has : needs).push({ ...c, repo, key: repo + '/' + keyOf(c), label: yes ? 'YES?' : c.decision ? 'Decision' : 'BLOCKED',
        kind: yes ? 'Visible change' : c.decision ? 'Decision' : 'Blocked', waiting: !!yes,
        actionable: actionable(c, retried),
        tone: yes || c.decision ? 'warn' : 'bad', note: c.foreman?.note || c.sentence || c.reason, age: duration(seconds(c.since)) });
    }
    return { needs, has };
  }

  function today(b, p, day) {
    const { repo } = b, here = c => c.repo === repo;
    const source = day?.byRepo?.[repo] || day?.cards?.some(here) ? rows(day.cards).filter(here) : rows(b.landed);
    const landed = source
      .filter(c => !window.DASH_SPLIT.splitUmbrella(c)).map(c => {
        const review = rows(c.rounds).at(-1);
        const pending = rows(b.unpushed).some(x => keyOf(x) === keyOf(c));
        return { ...c, repo, verdict: [review?.verdict, review?.round && 'r' + review.round].filter(Boolean).join(' '),
          push: pushState(c, pending, b.pushing) };
      });
    return { landed, total: day?.byRepo?.[repo]?.count ?? b.today?.landed ?? p?.landedToday ?? landed.length };
  }
  function pushState(c, pending, pushing) {
    if (c.pushed) return '';
    const state = c.track?.steps?.[5]?.state;
    if (state === 'failed') return 'Push failed';
    if (state === 'now' || (pending && pushing && !pushing.stale)) return 'pushing';
    return pending ? 'unpushed' : '';
  }
  function pushInfo(b) {
    const last = b.pushLast;
    const tail = b.unpushed && b.unpushed.length + ' unpushed';
    if (b.pushing) {
      const head = join(b.pushing.stale ? 'Push stalled' : 'Pushing', b.pushing.stage, b.pushing.sha?.slice(0, 7));
      return { text: join(head, tail), head, at: null, tail };
    }
    const head = last && join(last.by === 'now' ? 'Push now' : 'Push', last.sha?.slice(0, 7), last.ok ? 'passed' : last.why || 'failed');
    const at = last?.time && Number.isFinite(Date.parse(last.time)) ? last.time : null;
    const push = last && join(head, duration(seconds(last.time)) + ' ago');
    return { text: join(push, tail), head, at, tail };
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
    return source.filter(c => !c.landed).map(c => worker({ ...c, stays: c.stays ?? kept.has(c.card) }, repo));
  }
  function group(b, p, data, faults = []) {
    const repo = b.repo, here = c => c.repo === repo;
    const belt = workers(b, p, data);
    const projectTests = forRepo(data('tests'), repo);
    const map = projectTests?.testMap;
    const testsFault = faultOf(faults, 'tests', repo);
    const lanes = rows(data('lanes')?.records).find(here);
    const paused = p?.mode === 'pause' || b.control?.mode === 'pause' || p?.state === 'paused';
    const mode = b.control?.mode ?? p?.mode;
    const push = pushInfo(b);
    return { repo, belt, paused, mode, requeue: belt.filter(c => !c.stays).length,
      debug: projectTests?.testSummary?.debug ?? rows(projectTests?.testActions?.actions).filter(a => a.action === 'debug' && a.round),
      ...stoppedCards(b, p, data('needs')), ...today(b, p, data('landed')),
      slots: (p?.used ?? belt.length) + '/' + (p?.cap ?? b.cap ?? '—'),
      ...pick(b, p, belt), push: push.text, pushInfo: push, map: mapText(map), testsFault, lanes: laneRows(lanes) };
  }
  function header(panels, board, all) {
    const machine = panels.machine?.data;
    const record = rows(panels.metrics?.data?.records).find(p => p.repo === board.repo);
    const rates = record?.rates?.h24;
    const todayUsd = all ? machine?.todayUsd : board.todayUsd;
    const host = machine?.host ?? panels.health?.data?.host?.name ?? '—';
    return {
      host,
      details: join(host, machine?.state, machine?.used != null && machine.used + '/' + (machine.cap ?? '—') + ' slots'),
      metric: `${figure(rates?.cardsPerHour)}/h · ${figure(rates?.usdPerHour, '$')}/h`,
      spend: figure(todayUsd, '$'),
    };
  }
  function dock({ control, unpushed, pushing, fullTest, landingPr }) {
    const mode = control?.mode;
    const pending = unpushed?.length;
    const running = fullTest?.running;
    const last = fullTest?.last, elapsed = seconds(last?.ended);
    const hasSuite = Number.isFinite(elapsed) && Boolean(last.state);
    return {
      mode, pending,
      mergePr: Number.isInteger(landingPr?.number) && !landingPr.merged ? landingPr.number : null,
      suiteResult: hasSuite ? last.state + ' ' + duration(elapsed) + ' ago' : '',
      suiteEnded: hasSuite ? last.ended : null,
      suiteState: hasSuite ? last.state : '',
      canPush: !!pending && (!pushing || pushing.stale === true) && !(running && typeof running === 'object'),
      action: mode === 'run' ? 'pause' : ['pause', 'stop'].includes(mode) ? 'resume' : null,
    };
  }
  window.UNITS = { read, id, join, partReply, panelImpact, formatAge, stepWarn };
})();
