// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's Live run, Task and Task map (#1177, the owner's mockup). Live run: for the run that goes now, the
// verdict (on time, on budget, the usage guard), 4 figures, the grid of tasks by arm with the step of the working cell,
// the score so far with its ranges, the event tail and Stop; with no run going, the last run. Task: one task across every
// arm (its verdict, each arm's result, minutes, hidden tests and note), the Conveyor card's steps as a timeline (width is
// time), its reviews folded, the task across the Conveyor arm's runs, its facts and its buttons. Task map: every task of the set
// (history's order) by repository, one square each, colored by how many arms resolve it or by one arm's result. Part of
// panels/bench.js, which asks for it by name (DASH_APP.use) and gives it its kit (K).
(() => {
  'use strict';
  let K;
  const h = (...a) => K.h(...a);
  const cap = (s) => s.replace(/^./, (c) => c.toUpperCase());
  // A time with its date, in the Time and Date set in Customize, joined with "at" as the mockup does ("11/20/2026 at 3:04 PM").
  function stampOf(t) {
    const ms = Date.parse(t || '');
    return Number.isNaN(ms) ? K.B.ctx.when(t) : K.B.ctx.stamp(ms, { date: true }).replace(', ', ' at ');
  }

  // ---- Live run ----
  // What a run is planned to cost and take: each arm's usual sessions at its session's price, and its minutes, for the
  // tasks it runs (todo, by arm: a reused result costs nothing); null when an arm has no such figure.
  function estimate(cols, todo) {
    const per = cols.map((c) => K.obj((K.armsOf().find((a) => a.name === c.arm) || {}).perTask));
    if (per.some((p) => !p)) return { usd: null, min: null };
    const u = per.map((p, i) => (K.num(p.session) === null ? null : p.usual * p.session * todo[i]));
    return { usd: u.some((x) => x === null) ? null : K.sum(u), min: K.sum(per.map((p, i) => (K.num(p.minutes) || 0) * todo[i])) };
  }
  // The results an arm of the run reuses, which take no trial: [those it reused on the tasks it reached, those its
  // results key keeps of the tasks it has not reached (history's keys, by the pinned order)]. A run with --again (its
  // line's again) reuses none: it runs each task again.
  function reusedOf(data, c) {
    const order = K.list(K.hist().order), key = K.keysOf().find((x) => x.key === c.key), out = [0, 0];
    const kept = new Set(key && !(K.obj(data.run) && data.run.again === true) ? K.list(key.at).map((i) => order[i]) : []);
    K.list(data.tasks).filter(K.obj).forEach((t) => {
      const x = K.list(t.cells).find((y) => K.obj(y) && y.arm === c.arm);
      if (x && x.reused === true) out[0] += 1;
      else if (x && x.state === 'waiting' && kept.has(t.id)) out[1] += 1;
    });
    return out;
  }
  const guardOf = (c) => (K.armsOf().find((x) => x.name === c.arm) || {}).guard;
  // The mockup's sentence: the share of the week left on the tightest guard of the run's arms (r.weekLeft, kept with the run)
  // and what the run needs: the share its trials so far used (r.weekStart less r.weekLeft) over the trials it ran, times
  // the trials left on arms of that guard (both guards' arms, when they read one login: K.weekPool). A run from before the engine kept the share says it is not kept; so does a need
  // no trial has shown yet.
  function guardSaid(r, cols, data) {
    const now = K.obj(r.weekLeft) || {};
    const kinds = [...new Set(cols.map(guardOf).filter((k) => K.num(now[k]) !== null))].sort((a, b) => now[a] - now[b]);
    if (!kinds.length) return `The usage guard's week left: ${K.NOT_KEPT}.`;
    const k = kinds[0], mine = cols.filter((c) => K.weekPool(r, k).includes(guardOf(c))), ran = K.sum(mine.map((c) => K.num(c.ran) || 0)), from = K.weekFrom(r, k), used = from === null ? null : from - now[k];
    const left = K.sum(mine.map((c) => Math.max(0, (K.num(r.n) || 0) - (K.num(c.done) || 0) - reusedOf(data, c)[1])));
    return `The usage guard has ${Math.round(now[k])}% of the week left; ${ran && used > 0 ? `this run needs about ${Math.round(used / ran * left)}% more` : `what this run needs is ${K.NOT_KEPT}`}.`;
  }
  // The run's pace on the trials it runs: the time so far over the trials done (a reused result is none) forecasts the
  // trials left, and the estimate is of those trials alone. A partial cost leaves out work that could not be priced, so
  // it judges no budget (onBudget null) and the page says partial wherever it shows it.
  function pace(r, cols, data) {
    const n = K.num(r.n) || 0, T = n * cols.length, done = K.sum(cols.map((c) => K.num(c.done) || 0)), re = cols.map((c) => reusedOf(data, c));
    const est = estimate(cols, re.map(([a, b]) => Math.max(0, n - a - b))), ran = Math.max(0, done - K.sum(re.map((x) => x[0]))), left = Math.max(0, T - done - K.sum(re.map((x) => x[1])));
    const cost = K.costOf(r.cost), start = Date.parse(r.started), took = Number.isFinite(start) ? Math.max(0, (K.B.ctx.now() - start) / 60000) : null, spent = cost.usd;
    const eta = !left ? 0 : ran && took !== null ? took / ran * left : null, frac = ran + left ? ran / (ran + left) : 1;
    return { n, T, done, est, took, spent, partial: cost.state === 'partial', eta, onTime: est.min === null || took === null ? null : took <= est.min * frac * 1.25 + 5,
      onBudget: est.usd === null || spent === null || cost.state === 'partial' ? null : spent <= est.usd * frac * 1.25 + 0.5 };
  }
  function liveVerdict(r, cols, p, data) {
    const words = [p.onTime === null ? null : p.onTime ? 'on time' : 'behind time', p.onBudget === null ? null : p.onBudget ? 'on budget' : 'over budget'].filter(Boolean);
    const v = `${cap(words.length ? words.join(' and ') : K.NOT_KEPT)}. ${p.done} of ${p.T} task runs done; about ${K.fmtMin(p.eta)} left.`;
    const tone = words.length && p.onTime !== false && p.onBudget !== false ? 'ok' : words.length ? 'warn' : 'quiet';
    return K.verdict(tone, `${r.id} · ${K.plural(p.n, 'task')} × ${K.plural(cols.length, 'arm')}`, v, `${p.partial ? `Spent at least ${K.usd(p.spent)}, a partial cost: work that could not be priced is left out. The estimate is ${K.usd(p.est.usd)}.` : `Spent ${K.usd(p.spent)} of the ${K.usd(p.est.usd)} estimate.`} ${guardSaid(r, cols, data)}`);
  }
  // A task run's "not run: <reason>" (swe_task) in the short words of the mockup's chip; the reason's own words when none fits.
  const CAUSES = [[/image/i, 'image fetch failed'], [/repository/i, 'repository fetch failed'], [/pack/i, 'task pack failed'], [/container/i, 'container failed'], [/grade|harness/i, 'grading failed'],
    [/patch/i, 'patch failed'], [/kept/i, 'saving the result failed']];
  function causesOf(data) {
    const why = K.list(data.tasks).filter(K.obj).flatMap((t) => K.list(t.cells)).filter((c) => K.said(c) === 'nr').map((c) => String(c.result).replace(/^not run:\s*/, ''));
    return Array.from(new Set(why.map((w) => (CAUSES.find(([re]) => re.test(w)) || [0, w])[1])));
  }
  function liveStats(cols, p, data) {
    const notRun = K.sum(cols.map((c) => K.num(c.notRun) || 0)), causes = causesOf(data), ends = p.eta === null ? null : new Date(K.B.ctx.now() + p.eta * 60000).toISOString();
    return K.grid('4', K.stat(`${p.done}/${p.T}`, 'Task runs done', K.bar(p.T ? p.done / p.T : 0)),
      K.stat(K.fmtMin(p.eta), 'Left, at this pace', K.chip(ends ? `ends about ${K.B.ctx.clock(ends)}` : K.NOT_KEPT, 'quiet')),
      K.stat(K.usd(p.spent), 'Spent so far', p.partial ? K.chip('partial: not all work priced', 'quiet')
        : K.chip(p.est.usd && p.spent !== null ? `${K.pct(p.spent / p.est.usd)} of the estimate` : K.NOT_KEPT, p.onBudget === false ? 'warn' : 'ok')),
      K.stat(String(notRun), 'Not run', notRun ? K.add(h('span', 'fact-row'), [...(causes.length ? causes : [K.NOT_KEPT]).map((c) => K.chip(c, 'warn')), h('span', 'bench-muted', 'tried again next run')]) : ''));
  }
  const CELL = { yes: ['bench-g-ok', ''], no: ['bench-g-bad', ''], nr: ['bench-g-nr', 'not run'] };
  const keyed = (el, key) => { el.dataset.key = key; return el; };
  function cellOf(c, r, taskId, arm) {
    const k = K.said(c), d = h('div', 'bench-gc'), rid = r && typeof r.id === 'string' ? r.id : '';
    d.dataset.task = taskId; d.dataset.arm = arm; d.dataset.key = `cell:${rid}|${taskId}|${arm}`;
    if (CELL[k]) { d.classList.add(CELL[k][0]); d.textContent = CELL[k][1]; d.title = k === 'nr' ? String(c.result) : k === 'yes' ? 'Resolved' : 'Unresolved'; return d; }
    if (c && c.state === 'active') {
      const a = K.obj(r.active), s = a && Date.parse(a.start), m = Number.isFinite(s) ? Math.round((K.B.ctx.now() - s) / 60000) : null;
      d.classList.add('bench-g-work'); d.textContent = `${c.phase || 'Running'}${m === null ? '' : ` · ${m} min`}`; return d;
    }
    d.title = c && c.state === 'interrupted' ? 'Stop ended this work' : 'Waiting';
    return d;
  }
  function cellGrid(data, cols, squares) {
    const g = h('div', 'bench-cellgrid'), r = data.run, rid = r && typeof r.id === 'string' ? r.id : '';
    g.dataset.key = `cellgrid:${rid}`;
    g.style.gridTemplateColumns = cols.length ? `var(--bench-task-col, minmax(10rem, 16rem)) repeat(${cols.length}, minmax(4rem, 1fr))` : 'var(--bench-task-col, minmax(10rem, 16rem))';
    g.append(keyed(h('div', 'bench-gh'), `gh:${rid}|`), ...cols.map((c) => keyed(K.add(h('div', 'bench-gh'), [K.dot(c.s), K.colName(c)]), `gh:${rid}|${c.arm}`)));
    K.list(data.tasks).filter(K.obj).forEach((t) => {
      g.append(keyed(h('div', 'bench-gt mono', t.id), `gt:${rid}|${t.id}`));
      cols.forEach((c) => {
        const cell = cellOf(K.list(t.cells).find((y) => K.obj(y) && y.arm === c.arm), r, t.id, c.arm);
        const square = keyed(h('i', cell.className), cell.dataset.key);
        square.title = `${t.id} · ${K.colName(c)} · ${cell.title || cell.textContent}`;
        squares.append(square);
        g.append(cell);
      });
    });
    return g;
  }
  const LEGEND = [['bench-g-ok', 'Resolved'], ['bench-g-bad', 'Unresolved'], ['bench-g-work', 'Working'], ['bench-g-wait', 'Waiting'], ['bench-g-nr', 'Not run (image)']];
  function scoreSoFar(data, cols) {
    const s = h('div'), cell = (t, c) => K.list(t.cells).find((y) => K.obj(y) && y.arm === c.arm);
    // A task an arm did not run (image, sandbox or grade failed) is no loss. It is left out for every arm, so all arms are
    // scored on the same tasks and the gap beside the noise note is a gap on those tasks.
    const shared = K.list(data.tasks).filter((t) => K.obj(t) && cols.every((c) => K.graded(cell(t, c))));
    const rows = cols.map((c) => {
      const k = shared.filter((t) => K.said(cell(t, c)) === 'yes').length;
      const active = K.list(data.tasks).filter((t) => K.obj(t) && cell(t, c)?.state === 'active').length;
      const rate = shared.length ? ` (${K.pct(k / shared.length)})` : '';
      return [[K.dot(c.s), K.colName(c)], [h('b', null, `${k} of ${shared.length}${rate}`), K.ciBar(k, shared.length)], { v: String(active), c: 'r' }];
    });
    s.append(K.table(['Arm', 'Resolved (95% CI)', ['In flight', 'r']], rows, 'bench-live-score'));
    s.append(K.note(`${K.plural(shared.length, 'task')}: only a difference of ${K.noiseSaid(shared.length)} or more shows.`));
    return s;
  }
  // The run's event tail (the engine keeps its last events) as the mockup's terminal box, Events tail: a line an event,
  // the newest first. The same lines at a redraw are the box shown (outputText: patch() keeps it whole), so its Wrap and
  // Copy act on the box in view; other lines are a new box, with Wrap and the scroll as the reader left them (termBox's was). With no
  // event, no box (the mockup has no line for none).
  function tail(data, cols) {
    const lines = K.list(data.tail).filter(K.obj).slice().reverse().map((e) => {
      const c = cols.find((x) => x.arm === e.arm);
      return [K.B.ctx.clock(e.at), e.arm ? (c ? K.colName(c) : String(e.arm)) : 'Run', ...(e.task ? [String(e.task)] : []), String(e.event || '')].join(' · ');
    });
    if (!lines.length) return '';
    const was = K.B.el ? K.B.el.querySelector('.bench-tail > .term-box') : null;
    const box = K.add(h('div', 'bench-tail'), [K.B.ctx.text.termBox(lines.join('\n'), { title: 'Events tail', was })]);
    box.outputText = lines.join('\n');
    return box;
  }
  function going(data) {
    const r = data.run, cols = K.paint(K.colsOf(r).map((c) => ({ ...c }))), p = pace(r, cols, data), leg = h('div', 'bench-legend');
    LEGEND.forEach(([c, l]) => leg.append(K.add(h('span'), [h('i', c), l])));
    const squares = h('div', 'bench-progress'), matrix = K.fold(`matrix-${r.id}`, 'Task and arm names');
    matrix.append(cellGrid(data, cols, squares));
    const grid = K.add(K.box('Tasks by arm', K.plural(K.list(data.tasks).length, 'task')), [squares, leg, matrix]);
    const stop = K.add(h('div', 'bench-row bench-stop'), [h('span', 'bench-small bench-muted', 'Keeps the finished tasks.'), K.stopRun(r.id, typeof r.stopping === 'string')]);
    const side = K.box('Score so far', 'Tasks that every arm finished.');
    side.prepend(stop);
    side.append(scoreSoFar(data, cols));
    return [liveVerdict(r, cols, p, data), liveStats(cols, p, data), side, grid, tail(data, cols)].filter(Boolean);
  }
  // The mockup's line: when the last run ended, after how long. A run that did not start, or has no end recorded, has neither.
  function lastLine(r, took) {
    if (r.state === 'refused' || !r.ended) return K.NOT_KEPT;
    return `The last run ended ${stampOf(r.ended)}, after ${took !== null && took < 90 ? K.plural(Math.round(took), 'minute') : K.fmtMin(took)}.`;
  }
  function lastRun(data) {
    const r = data.run, cols = K.paint(K.colsOf(r).map((c) => ({ ...c }))), n = K.num(r.n) || 0, tasks = K.list(data.tasks).filter(K.obj), took = K.elapsed(r);
    const all = cols.filter((c) => c.resolved === n && n).length, ran = Math.max(0, ...cols.map((c) => K.num(c.done) || 0)), refused = r.state === 'refused';
    // On 1 task, a sentence; on more, each arm's resolved tasks as a measure with its bar.
    const res = n === 1 ? `${all === cols.length ? `All ${cols.length}` : `${all} of ${cols.length}`} resolved it.`
      : K.add(h('span', 'fact-row'), cols.map((c) => K.B.ctx.text.measure(K.colName(c), String(K.num(c.resolved) || 0), String(n))));
    const v = lastLine(r, took);
    // The mockup's chips are resolved and unresolved: a cell with no result, or not run, was never graded, so it says not kept.
    const one = (c) => {
      const x = tasks.length === 1 ? K.list(tasks[0].cells).find((y) => K.obj(y) && y.arm === c.arm) : null, k = K.said(x);
      if (!x) return `${K.num(c.resolved) || 0} of ${n} resolved`;
      return k === 'yes' ? K.chip('resolved', 'ok') : k === 'no' ? K.chip('unresolved', 'bad') : K.chip(K.NOT_KEPT, 'quiet');
    };
    // Minutes: the wall minutes of the arm's work in this run (bench swe show's wall), which count an interrupted task;
    // minutes adds up kept results only, so a run stopped before a result read 0.
    const mins = (c) => (K.num(c.wall) !== null ? c.wall : c.minutes);
    const s = K.box(r.id);
    s.append(K.table(['Arm', 'Result', ['Sessions', 'r'], ['Tokens', 'r'], ['Minutes', 'r'], ['Cost', 'r']], cols.map((c) => [K.armSaid({ s: c.s, label: K.colName(c) }), one(c),
      { v: K.num(c.sessions) === null ? K.NOT_KEPT : String(c.sessions), c: 'r' }, { v: K.kTok(c.tokens), c: 'r' }, { v: K.num(mins(c)) === null ? K.NOT_KEPT : String(mins(c)), c: 'r' },
      { v: K.costSaid(c.cost), c: 'r' }])));
    if (tasks.length) s.append(K.button(tasks.length === 1 ? 'Open the task' : 'Open its first task', '', 'open-task', `Open the task ${tasks[0].id}`, () => K.openTask(tasks[0].id)));
    // A run whose process ended with no end recorded (gone, no ended) has the verdict's warn tone; the mockup gives it no Stop.
    const gone = r.gone === true && !r.ended;
    const w = refused ? K.NOT_KEPT : [`It ran ${ran === n ? K.plural(n, 'task') : `${ran} of ${K.plural(n, 'task')}`} with ${K.plural(cols.length, 'arm')}. `, res];
    return [K.verdict(refused ? 'bad' : gone ? 'warn' : 'quiet', 'No run goes now', v, w), s];
  }
  function liveRun() {
    const top = K.answers('What is the run doing now, will it finish in time, and is it on budget?'), l = K.live();
    if (!K.hist()) return [top, K.reading('the runs')];
    // The snapshot's run going, else the history's (a run just started, before the next snapshot), else the last run.
    const id = l && l.state === 'running' && typeof l.id === 'string' ? l.id : (K.runsOf().find((x) => x.state === 'running') || K.runsOf()[0] || {}).id;
    if (!id) return [top, K.verdict('quiet', 'No run goes now', K.noRuns('No run in progress.'))];
    const o = K.readRun(id);
    if (!o || !o.data) return [top, K.reading(`the run ${id}`, o)];
    return [top, ...(o.data.run.state === 'running' ? going(o.data) : lastRun(o.data))];
  }

  // ---- Task ----
  const repoOf = (id) => { const m = /^[^_]+__(.+)-\d+$/.exec(String(id)); return m ? m[1] : String(id).split('__')[0]; };
  // The arms on a task: the study's that ran it, else those of the first run read that has it (a task that flipped
  // between two older versions).
  function armsOn(id, st) {
    const mine = st.arms.filter((a) => a.cells.has(id));
    if (mine.length) return { arms: mine, title: st.titles.get(id) };
    for (const r of K.runsOf()) {
      const o = K.B.runs.get(`${K.B.repo}|${r.id}`), t = o && o.data && K.list(o.data.tasks).find((x) => K.obj(x) && x.id === id);
      if (t) return { arms: K.paint(K.colsOf(o.data.run).map((c) => K.armOf(r, c, o.data))).filter((a) => a.cells.has(id)), title: t.title };
    }
    return { arms: [], title: null };
  }
  // The mockup's Note column says where an unresolved Conveyor arm went wrong, and "did not fire" for another arm that did not fire.
  function noteOf(a, c) {
    if (K.said(c) !== 'no') return '';
    return a.kind === 'conveyor' ? `went wrong at ${K.lossOf(c) || 'a step not kept'}` : c.fired === false ? 'did not fire' : '';
  }
  function eachArm(id, arms) {
    const s = K.box('Each arm on this task');
    s.append(K.table(['Arm', 'Result', ['Minutes', 'r'], 'Hidden tests', 'Note'], arms.map((a) => {
      const c = a.cells.get(id), k = K.said(c);
      return [K.armSaid(a), K.chip(k === 'yes' ? 'resolved' : k === 'no' ? 'unresolved' : k === 'nr' ? 'not run' : K.NOT_KEPT, k === 'yes' ? 'ok' : k === 'no' ? 'bad' : 'quiet'),
        { v: K.num(c.minutes) === null ? K.NOT_KEPT : String(Math.round(c.minutes)), c: 'r' }, { v: k === 'nr' ? K.NOT_KEPT : K.testsSaid(c), c: 'bench-small' }, { v: noteOf(a, c), c: 'bench-small bench-muted' }];
    }), 'bench-arms'));
    return s;
  }
  const SWIM = { split: 'bench-s7', build: 'bench-s6', review: 'bench-s1', fix: 'bench-s2', rebase: 'bench-s2', test: 'bench-s3', landed: 'bench-s3', blocked: 'bench-fill-bad' };
  const stepWord = (s) => (s.step === 'landed' ? 'land' : s.step);
  const RESULT_TONE = { GO: 'ok', pass: 'ok', ok: 'ok', 'NO-GO': 'bad', fail: 'bad' };
  // A step's facts, from a step record of the results (swe.sh's swe_cardsum): its word; a review's or a test's result
  // as [word, tone] (GO, pass and ok ok, NO-GO and fail bad, any other quiet), else null; its model, else null; its
  // tokens (claude and codex added), null when none are kept.
  function stepSaid(s) {
    const res = (s.step === 'review' || s.step === 'test') && typeof s.result === 'string' && s.result ? s.result : null;
    const t = K.obj(s.tokens) ? (K.num(s.tokens.claude) || 0) + (K.num(s.tokens.codex) || 0) : 0;
    return { word: stepWord(s), result: res ? [res, RESULT_TONE[res] || 'quiet'] : null,
      model: typeof s.model === 'string' && s.model ? s.model : null, tokens: t || null };
  }
  // A step's facts under the timeline (a bar is too short to hold them), as stepSaid gives them: its word, its result as
  // a chip, then Time, Model and Tokens as measures, each only when kept.
  function stepFacts(s, ms) {
    const f = stepSaid(s), T = K.B.ctx.text, el = h('span', 'fact-row bench-swim-step');
    el.dataset.step = s.step;
    el.append(h('b', null, f.word), ...(f.result ? [K.chip(...f.result)] : []),
      ...(ms === null ? [] : [T.measure('Time', K.B.ctx.took(ms / 1000))]),
      ...(f.model ? [T.measure('Model', f.model)] : []), ...(f.tokens ? [T.measure('Tokens', `${K.kTok(f.tokens)} tok`)] : []));
    return el;
  }
  // The card's steps as a timeline: each step as wide as the time from the step before it (the first from the task's
  // start, its minutes before the last step); equal widths when a step has no time kept. Each bar has its step's word;
  // facts has each step's facts (stepFacts), in the same order.
  function swim(c) {
    const steps = K.list(c.steps).filter((s) => K.obj(s) && SWIM[s.step]), t = steps.map((s) => Date.parse(s.time)), d = h('div', 'bench-swim');
    const end = t[t.length - 1], start = Number.isFinite(end) && K.num(c.minutes) !== null ? end - c.minutes * 60000 : null, timed = t.every(Number.isFinite) && start !== null;
    const w = steps.map((s, i) => (timed ? Math.max(0, t[i] - (i ? t[i - 1] : Math.min(start, t[0]))) : 1)), total = K.sum(w) || 1;
    let x = 0;
    steps.forEach((s, i) => {
      const span = h('span', SWIM[s.step], stepWord(s));
      span.style.left = `${x / total * 100}%`; span.style.width = `calc(${w[i] / total * 100}% - 2px)`; span.title = stepWord(s); span.dataset.step = s.step;
      x += w[i]; d.append(span);
    });
    return { d, timed, facts: K.add(h('div', 'bench-swim-facts'), steps.map((s, i) => stepFacts(s, timed ? w[i] : null))) };
  }
  function cardSteps(id, arms) {
    const a = arms.find((x) => x.kind === 'conveyor' && K.list((x.cells.get(id) || {}).steps).length);
    if (!a) return [h('h3', 'bench-h', 'Conveyor\'s card, step by step'), h('p', 'bench-small bench-muted', K.NOT_KEPT)];
    const c = a.cells.get(id), sw = swim(c), reviews = K.list(c.steps).filter((s) => K.obj(s) && s.step === 'review');
    const f = K.fold(`review-${id}`, 'The review, in full');
    // The mockup shows the review's own text; a review of which none is kept, or no review, shows as not kept.
    (reviews.length ? reviews : [{}]).forEach((s) => f.append(h('p', 'bench-small', String(s.tail || s.reason || K.NOT_KEPT))));
    return [h('h3', 'bench-h', 'Conveyor\'s card, step by step'), h('p', 'bench-hsub', `From the real run ${(a.from.get(id) || a.run).id} (${a.label}). Width is time${sw.timed ? '' : `: ${K.NOT_KEPT}`}.`), sw.d, sw.facts, f];
  }
  // One arm's cell for task id in a single run's show payload, matching armOf() without building a full task Map:
  // the first graded cell for that task/arm, else the first matching cell found, or null when absent.
  function taskCell(data, arm, id) {
    let found = null;
    for (const t of K.list(data && data.tasks)) {
      if (!K.obj(t) || t.id !== id) continue;
      const c = K.list(t.cells).find((x) => K.obj(x) && x.arm === arm);
      if (c && (!found || (!K.graded(found) && K.graded(c)))) {
        found = c;
        if (K.graded(found)) return found;
      }
    }
    return found;
  }
  // This task in the runs of the Conveyor arm read that graded it, oldest first: the newest 12 of them, and the newest of
  // each other version, so an older version's one run is not pushed out by newer runs. A run whose Conveyor arm did no
  // task (one refused before it graded any) can add no dot, so it is not read.
  const OVER_TIME = 12;
  function overTime(id) {
    const row = h('div', 'bench-row bench-dots'), seen = new Set(), dots = [];
    let pending = 0;
    for (const r of K.runsOf()) {
      const col = K.colsOf(r).find((c) => c.arm === 'conveyor');
      if (!col || !(K.num(col.done) > 0)) continue;
      const version = K.verOf(col);
      if (dots.length + pending >= OVER_TIME && seen.has(version)) continue;
      const o = K.readRun(r.id), c = o && o.data ? taskCell(o.data, col.arm, id) : null;
      // Reserve a dot while the read is in flight. Its redraw fills the gap if this task was absent.
      if (K.graded(c)) dots.push({ r, col, c });
      else if (o && o.busy) pending += 1;
      else continue;
      seen.add(version);
    }
    dots.reverse().forEach(({ r, col, c }) => {
      const d = h('span', 'bench-vd'), yes = K.said(c) === 'yes';
      d.title = `${K.verOf(col)}: ${yes ? 'resolved' : 'unresolved'} (${r.id})`;
      d.append(h('span', `bench-dot bench-big ${yes ? 'bench-fill-ok' : 'bench-fill-bad'}`), h('span', 'bench-small bench-muted', K.verOf(col).replace(/^v/, '')));
      row.append(d);
    });
    if (!row.children.length) row.append(h('span', 'bench-muted', K.NOT_KEPT));
    return row;
  }
  // The task image's size, as the results keep it (imageBytes, in decimal units, the mockup's "4.1 GB, kept"); a result from
  // before the engine kept it has none.
  function imageSaid(arms, id) {
    const c = arms.map((a) => a.cells.get(id)).find((x) => K.obj(x) && K.num(x.imageBytes) !== null), b = c && c.imageBytes;
    return b === null || b === undefined ? K.NOT_KEPT : `${b >= 1e9 ? `${(b / 1e9).toFixed(1)} GB` : `${Math.round(b / 1e6)} MB`}, kept`;
  }
  function facts(id, arms, n) {
    const c = arms.map((a) => a.cells.get(id)).find((x) => K.obj(x && x.ref)), code = c && K.obj(c.ref.code), m = arms.length;
    return K.kv([['Repository', repoOf(id)], ['Difficulty', `${n >= 0.8 * m ? 'easy' : n >= 0.4 * m ? 'medium' : 'hard'} (resolved by ${n} of ${m} arms)`],
      ['Patch size', code ? `${K.plural(K.num(code.files) || 0, 'file')}, +${K.num(code.added) || 0} −${K.num(code.removed) || 0}` : K.NOT_KEPT],
      ['Task image', imageSaid(arms, id)]]);
  }
  // The task's tools, as the mockup has them. Open the patch shows the patch of the arm that the card's steps are read
  // from (the Conveyor arm, else the first arm with a kept patch). Open the logs shows each arm's kept log of the task
  // (the end of the loop's output: the engine gives the Board no more of it). Run this task again sends
  // `bench swe 1 --arm <arm>... --task <id> [--engine <commit>] [--settings <json>] --again`: that one task on the arms
  // that reached it, on the engine and with the settings they ran (settingsOf), and --again keeps each result apart from
  // the saved one. One run takes one engine and one set of settings, so the button is off for arms that ran on two, or
  // on an engine that is not known, and then the page says why under the buttons. Patch and logs stay open through a redraw.
  function toggle(label, act, key, open) {
    const b = K.button(label, '', act, label, () => { if (open) K.B.folds.delete(key); else K.B.folds.add(key); K.draw(); });
    b.setAttribute('aria-expanded', String(open));
    return b;
  }
  // The --settings (swe_settings) that put a run on the results key of run r: r's task set revision and seed and its
  // limits, each where it differs from the history's (what a run with no --settings takes); '{}' for a run that kept none.
  const SETTINGS = [['set', 'revision'], ['set', 'seed'], ['limits', 'cpus'], ['limits', 'memory'], ['limits', 'taskTimeout']];
  function settingsOf(r) {
    const out = {};
    SETTINGS.forEach(([g, k]) => { const v = (K.obj(r && r[g]) || {})[k]; if (v !== undefined && v !== null && v !== (K.obj(K.hist()[g]) || {})[k]) out[k] = v; });
    return JSON.stringify(out);
  }
  // Whether a run of task id with the --settings in sets (settingsOf, one per arm) can reach it: order, the history's
  // pinned order of the default task set, decides only when it is known (the build machine has that task list) and the
  // run takes the default revision. A run with its own revision takes that revision's list, and the engine refuses a
  // task that list does not have.
  function reachable(order, id, sets) {
    const own = sets.length === 1 && 'revision' in (K.obj(JSON.parse(sets[0])) || {});
    return own || !order.length || order.includes(id);
  }
  function again(id, all) {
    // An arm whose cell the run never reached (usage guard, Stop) did not run the task: it is not sent.
    const arms = all.filter((a) => !['not reached', 'waiting'].includes((a.cells.get(id) || {}).state));
    const names = Array.from(new Set(arms.map((a) => a.arm))), l = K.live();
    const eng = Array.from(new Set(arms.filter((a) => a.kind === 'conveyor').map((a) => (/^[0-9a-f]{40}$/.test(String((a.col || {}).engine)) ? a.col.engine : ''))));
    // Each arm's settings are those of the run its result of the task is from.
    const sets = Array.from(new Set(arms.map((a) => settingsOf((a.from && a.from.get(id)) || a.run))));
    const inOrder = reachable(K.list(K.hist().order), id, sets);
    const why = !inOrder ? 'The task is not in the pinned order, so no run can reach it.'
      : !names.length ? 'No arm reached this task, so no arm has run it.'
      : eng.length > 1 || eng.includes('') ? 'The arms ran this task on more than one engine, or on one that is not known, and one run takes one engine.'
      : sets.length > 1 ? 'The arms ran this task with different task sets or limits, and one run takes one set of them.' : '';
    const fbKey = `bench:${K.B.repo}:again-${id}`, focus = `bench-again:${K.B.repo}:${id}`;
    const b = K.button('Run this task again', '', 'run-again', 'Run this task again', () => K.send(`again-${id}`,
      ['run', '1', ...names.flatMap((a) => ['--arm', a]), '--task', id, ...(eng.length ? ['--engine', eng[0]] : []), ...(sets.length === 1 && sets[0] !== '{}' ? ['--settings', sets[0]] : []), '--again'],
      (t) => t.replace(/^conveyor: /, ''), () => K.readHist(true), null, null,
      { key: fbKey, focus, btn: b, running: 'Starting', done: 'Task run started' }));
    b.dataset.focus = focus;
    // Where the button is off before press, the page says why under it; ACT_FEEDBACK owns in-flight progress, errors and results.
    const off = why || (l && l.state === 'running' ? 'A run goes now: this task can run again when it ends.' : K.B.busy && !window.ACT_FEEDBACK?.isRunning?.(fbKey) ? 'The Board waits for the answer to the last action.' : '');
    b.disabled = Boolean(off) || Boolean(window.ACT_FEEDBACK?.isRunning?.(fbKey));
    b.title = off || `Runs this task alone on ${K.plural(names.length, 'arm')}, and keeps the results apart.`;
    window.ACT_FEEDBACK?.apply?.(b, fbKey);
    window.DASH_APP.update.adminOnly(b);
    return [b, off ? h('p', 'bench-small bench-muted bench-again-why', off) : ''];
  }
  // The mockup's Back to the page the task was opened from (the Scoreboard when that is not known: a reload, a link),
  // and Switch task: the study's shared tasks, and the task shown when it is not one of them.
  function taskNav(id, st) {
    const from = K.PAGES.find(([k]) => k === K.B.from && k !== 'task') || K.PAGES[0], label = `← Back to ${from[1]}`;
    const sel = h('select', 'field'), ids = st.shared.includes(id) ? st.shared : [id, ...st.shared];
    sel.dataset.act = 'task-switch'; sel.setAttribute('aria-label', 'Switch task');
    ids.forEach((t) => { const o = h('option', null, t); o.value = t; sel.append(o); });
    sel.value = id;
    sel.addEventListener('change', () => K.openTask(sel.value));
    return K.add(h('div', 'bench-row bench-tasknav'), [K.button(label, 'btn-quiet', 'task-back', label, () => K.go(from[0])), K.add(h('label', 'bench-row'), [h('span', 'bench-muted', 'Switch task:'), sel])]);
  }
  function tools(id, arms) {
    const pk = `patch-${id}`, lk = `logs-${id}`, row = h('div', 'bench-row bench-tools'), [btn, ...why] = again(id, arms), out = [];
    const po = K.B.folds.has(pk), lo = K.B.folds.has(lk);
    row.append(toggle('Open the patch', 'open-patch', pk, po), toggle('Open the logs', 'open-logs', lk, lo), btn);
    if (po) {
      const a = arms.find((x) => x.kind === 'conveyor' && K.list((x.cells.get(id) || {}).steps).length) || arms.find((x) => Array.isArray(x.cells.get(id).patch)), p = a && a.cells.get(id).patch;
      // Each file of the patch as code with its lines added and removed.
      const T = K.B.ctx.text, files = Array.isArray(p) ? (p.length ? p.map((x) => K.add(h('span'), [T.named('file', String(x.path)), ` +${x.added} −${x.removed}`])) : ['empty']) : [K.NOT_KEPT];
      out.push(K.add(h('p', 'bench-small bench-patch'), a ? [h('b', null, a.label), ': ', K.add(h('span', 'fact-row'), files)] : [K.NOT_KEPT]));
    }
    if (lo) {
      const logs = arms.filter((a) => typeof a.cells.get(id).log === 'string' && a.cells.get(id).log);
      if (!logs.length) out.push(h('p', 'bench-small bench-log', K.NOT_KEPT));
      logs.forEach((a) => out.push(logBox(a, id)));
    }
    return { actions: row, feedback: why.filter(Boolean), details: out };
  }
  // Arm a's log of task id in the Board's terminal box (numbered lines, failures on top, Copy and Wrap), titled as the
  // mockup's. The same log at a redraw is the node shown (outputText: patch() keeps it whole), so its Wrap and Copy act
  // on the box in view; another log is a new box, with Wrap as the reader left it (was).
  function logBox(a, id) {
    const key = `${a.arm}|${id}`, log = a.cells.get(id).log, title = `${a.label} — ${id}`;
    const was = Array.from(K.B.el ? K.B.el.querySelectorAll('.bench-log') : []).find((x) => x.dataset.log === key);
    const box = K.add(h('div', 'bench-log'), [K.B.ctx.text.termBox(log, { title, was: was ? was.querySelector(':scope > .term-box') : null })]);
    box.dataset.log = key;
    box.outputText = `${title}\n${log}`;
    return box;
  }
  function task() {
    const top = K.answers('What happened on one task, arm by arm, and is the task itself the problem?');
    if (!K.hist()) return [top, K.reading('the runs')];
    const st = K.studyOf();
    if (st.reading !== undefined) return [top, K.reading(`the run ${st.id}`, st.reading)];
    // The task opened last, while a run not deleted or archived still has it; else the first shared task.
    const id = (K.B.task && armsOn(K.B.task, st).arms.length ? K.B.task : null) || st.shared[0] || st.ids[0];
    if (!id) return [top, K.verdict('quiet', 'Task', K.noRuns('No task has a result yet.'))];
    const { arms, title } = armsOn(id, st), n = arms.filter((a) => K.said(a.cells.get(id)) === 'yes').length, m = arms.length;
    const what = n === 0 ? 'No arm resolves it: look at the task before you blame an arm.' : n === m ? 'An easy task: it tells the arms apart only on cost and time.' : 'A task that tells the arms apart.';
    const v = K.verdict(n === m && m ? 'ok' : n === 0 ? 'bad' : 'warn', `${repoOf(id)} · ${id}`, title || id, m ? `${n} of ${m} arms resolve it. ${what}` : K.NOT_KEPT);
    if (!m) return [top, v];
    const { actions, feedback, details } = tools(id, arms);
    const controls = K.add(h('div', 'bench-row bench-space'), [taskNav(id, st), actions]);
    const right = K.add(K.box('Task facts'), [facts(id, arms, n), h('h3', 'bench-h', 'This task over time'),
      K.note('Each dot is one run of the Conveyor arm on this task.'), overTime(id)]);
    return [top, controls, ...feedback, v, K.grid('2', eachArm(id, arms), right),
      K.add(h('section', 'bench-box'), cardSteps(id, arms)), ...details];
  }

  // ---- Task map ----
  function mapLegend(by) {
    const d = h('div', 'bench-legend'), items = by === 'all' ? [['bench-sq-all', 'Every arm'], ['bench-sq-some', 'Some arms'], ['bench-sq-none', 'No arm'], ['', 'Not run yet']] : [['bench-sq-all', 'Resolved'], ['bench-sq-none', 'Unresolved'], ['', 'Not run yet']];
    items.forEach(([c, l]) => d.append(K.add(h('span'), [h('i', `bench-sq ${c}`.trim()), l])));
    return d;
  }
  // The run ID(s) that produced a task map square's reading, for its stable DOM key (run, task, arm).
  const armRunId = (a, id) => { const r = a && ((a.from && a.from.get(id)) || a.run); return r && typeof r.id === 'string' ? r.id : ''; };
  function squareRun(id, arms, one, by, ran) {
    if (!ran) return '';
    if (by !== 'all') return armRunId(one, id);
    return Array.from(new Set(arms.map((a) => armRunId(a, id)).filter(Boolean))).sort().join(',');
  }
  // A task's square: by how many of the arms that graded it resolve it, or by one arm's result; not run yet when none graded it.
  // Clicks and keyboard actions are delegated on the Task map card (bindMap) rather than attached to each square.
  function square(id, st, by) {
    const arms = st.arms.filter((a) => K.graded(a.cells.get(id))), k = arms.filter((a) => K.said(a.cells.get(id)) === 'yes').length, one = st.arms.find((a) => a.arm === by);
    const ran = by === 'all' ? arms.length > 0 : one && K.graded(one.cells.get(id));
    const key = `sq:${squareRun(id, arms, one, by, ran)}|${id}|${by}`;
    if (!ran) { const s = keyed(h('span', 'bench-sq'), key); s.title = `${id}: not run yet`; s.dataset.t = id; return s; }
    const ok = by === 'all' ? k === arms.length : K.said(one.cells.get(id)) === 'yes', none = by === 'all' ? k === 0 : !ok;
    const b = keyed(h('button', `bench-sq ${ok ? 'bench-sq-all' : none ? 'bench-sq-none' : 'bench-sq-some'}`), key);
    b.type = 'button'; b.dataset.t = id; b.dataset.act = `sq-${id}`;
    b.title = `${id}${st.titles.get(id) ? `: ${st.titles.get(id)}` : ''}. ${k} of ${arms.length} arms resolve it. Click to open.`;
    b.setAttribute('aria-label', b.title);
    return b;
  }
  function bindMap(card) {
    const hit = (e) => {
      const b = e.target && typeof e.target.closest === 'function' ? e.target.closest('button.bench-sq[data-t]') : null;
      return b && !b.disabled && e.currentTarget.contains(b) ? b : null;
    };
    card.addEventListener('click', (e) => { const b = hit(e); if (b) K.openTask(b.dataset.t); });
    card.addEventListener('keydown', (e) => {
      const b = hit(e);
      if (!b || e.defaultPrevented || e.repeat || e.altKey || e.ctrlKey || e.metaKey) return;
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); K.openTask(b.dataset.t); }
    });
    return card;
  }
  function groups(ids, st, by) {
    const by2 = new Map();
    ids.forEach((id) => { const r = repoOf(id); if (!by2.has(r)) by2.set(r, []); by2.get(r).push(id); });
    return Array.from(by2.entries()).sort((a, b) => b[1].length - a[1].length).map(([r, ts]) => {
      const g = keyed(h('section', 'bench-box bench-repo'), `repo:${r}`), head = h('div', 'bench-row bench-space'), ran = ts.filter((id) => st.arms.some((a) => K.graded(a.cells.get(id)))).length;
      g.dataset.repo = r;
      head.append(h('b', null, r), ' ', K.add(h('span', 'fact-row bench-repo-n'), [K.B.ctx.text.count(ts.length, ts.length === 1 ? 'task' : 'tasks'), K.B.ctx.text.count(ran, 'run')]));
      g.append(head, keyed(K.add(h('div', 'bench-tmap'), ts.map((id) => square(id, st, by))), `tmap:${r}`));
      return g;
    });
  }
  function taskMap() {
    const size = K.setSize(), top = K.answers(`Where in the ${size} tasks does each arm win or lose, and which tasks have never run?`);
    if (!K.hist()) return [top, K.reading('the runs')];
    const st = K.studyOf();
    if (st.reading !== undefined) return [top, K.reading(`the run ${st.id}`, st.reading)];
    const order = K.list(K.hist().order).filter((x) => typeof x === 'string'), ids = order.length ? order : st.ids;
    const ran = st.ids.filter((id) => st.arms.some((a) => K.graded(a.cells.get(id)))), none = ran.filter((id) => !st.arms.some((a) => K.said(a.cells.get(id)) === 'yes'));
    const reps = new Map(); ids.forEach((id) => reps.set(repoOf(id), (reps.get(repoOf(id)) || 0) + 1));
    const [big, bn] = Array.from(reps.entries()).sort((a, b) => b[1] - a[1])[0] || ['', 0];
    const lean = big ? `${cap(big)} is ${K.pct(bn / ids.length)} of the set, so ${st.n > 1 ? `a run of the first ${st.n} tasks` : 'a short run'} leans on ${cap(big)}.` : '';
    const w = `${lean} The hard tasks are where a new version can gain the most.`.trim();
    if (!K.B.by || (K.B.by !== 'all' && !st.arms.some((a) => a.arm === K.B.by))) K.B.by = 'all';
    const sel = h('select', 'field');
    sel.dataset.act = 'map-by'; sel.setAttribute('aria-label', 'Color by');
    [['all', 'How many arms resolve it'], ...st.arms.map((a) => [a.arm, a.label])].forEach(([v, l]) => { const o = h('option', null, l); o.value = v; sel.append(o); });
    sel.value = K.B.by; sel.addEventListener('change', () => { K.B.by = sel.value; K.draw(); });
    // With no pinned order (its task list is not on the build machine) the map has the tasks of the runs alone.
    const said = order.length ? `All ${size} tasks of SWE-bench Verified, by repository` : `The ${ids.length} tasks of the runs, by repository`;
    const head = K.add(h('div', 'bench-row bench-space'), [h('h3', 'bench-h', said),K.add(h('span', 'bench-row bench-small'), [h('span', 'bench-muted', 'Color by'), sel])]);
    const card = bindMap(keyed(K.add(h('div', 'bench-map'), [head, mapLegend(K.B.by), ...groups(ids, st, K.B.by)]), 'box:task-map'));
    return [top, K.verdict('warn', 'Coverage', `${ran.length} of ${size} tasks have results. ${none.length} of them no arm resolves.`, w), card];
  }
  window.DASH_APP.part('bench-run', function (shared) {
    K = shared;
    return { run: liveRun, task, map: taskMap, stepSaid, reachable, taskCell };
  });
})();
