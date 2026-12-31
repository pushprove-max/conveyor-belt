// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's Plan a run (#1177, the owner's mockup): the plan's verdict; the question (does it work, is one
// better, most per dollar), which sets the tasks and the arms; then the arms with their state, dollars and minutes a task
// and the results kept for them; the tasks, at one click or by the slider, with the difference they can show; and Before
// you start: the usage guard, the verdict on the size, the tiles of cost, machine time, usual and worst sessions and kept
// results reused, the Arm check report, and the command it runs with Copy command. Start, on a second click that names
// the cost, sends that command (`bench swe <n> --arm <name>...`, with the engine's default settings; POST control
// {action: bench, args: [run, ...]}) and, accepted, opens Live Run; Check the arms first sends the preflight of each arm
// ticked that is not ready (of every ticked arm, when all are ready). Part of panels/bench.js, which
// asks for it by name (DASH_APP.use) and gives it its kit (K).
(() => {
  'use strict';
  let K;
  const h = (...a) => K.h(...a);
  // Each question: its title, what it compares and the tasks it sets.
  const QS = { works: ['Does it work at all?', 'A new version or a changed arm: one total break shows.', 5], better: ['Is one better than another?', 'Two arms or two versions on the same tasks.', 50],
    value: ['Which arm gives the most per dollar?', 'Every ready arm, on the same tasks.', 30] };
  // The states the mockup shows, and checking, unchecked and failed (swe_checkstate's: states known, not a figure
  // missing); an arm in another state (not offered) has none kept.
  const ARM_STATE = { ready: ['ready', 'ok'], changed: ['changed', 'warn'], expired: ['expired', 'quiet'], checking: ['checking', 'info'], unchecked: ['unchecked', 'quiet'], failed: ['failed', 'bad'] };
  const offered = () => K.armsOf().filter((a) => a.state !== 'not offered');
  // The arms a question ticks: the Conveyor arm; it and Claude alone; or every ready arm (6 at most).
  function armsFor(q) {
    if (q === 'value') return new Set(offered().filter((a) => a.state === 'ready').slice(0, 6).map((a) => a.name));
    return new Set((q === 'works' ? ['conveyor'] : ['conveyor', 'solo']).filter((x) => offered().some((a) => a.name === x)));
  }
  const planOf = () => { const p = K.B.plan; if (!p.arms) p.arms = armsFor(p.q); return p; };
  const picked = () => offered().filter((a) => planOf().arms.has(a.name));

  // The commit the Conveyor arms build with, main's as listed (null when it is not known).
  function commitOf() {
    const v = K.list(K.benchOf().versions).find((x) => K.obj(x) && x.name === 'main');
    return v && typeof v.commit === 'string' ? v.commit : null;
  }

  // ---- the arms, the tasks and the cost ----
  // The tasks of the first n that the arm has a result for on the engine it would run (a Conveyor arm: the commit of
  // main), reused at no cost.
  function keptOf(a, n) {
    const c = commitOf(), key = a.kind === 'conveyor' ? (c && typeof a.keyPrefix === 'string' ? `${a.keyPrefix}${c}` : null) : a.key;
    const k = K.keysOf().find((x) => x.key === key);
    return k ? K.list(k.at).filter((i) => Number.isInteger(i) && i < n).length : 0;
  }
  // One arm's part of the run: the tasks it runs (the rest reused; each when that is not known), its usual and worst
  // sessions, minutes and dollars (each session at the mean list price of the project's own priced sessions; for an
  // arm whose model has none, those sessions' tokens at its model's list rate, perTask.estimate; null with none to take
  // it from).
  function costOf(a, n) {
    const p = K.obj(a.perTask) || { usual: 1, worst: 1, minutes: 10 }, reused = keptOf(a, n), todo = n - reused, one = K.num(p.session);
    const usual = Math.ceil(todo * (K.num(p.usual) || 0));
    return { reused, todo, usual, worst: todo * (K.num(p.worst) || 0), minutes: todo * (K.num(p.minutes) || 0), usd: todo === 0 ? 0 : one === null ? null : usual * one };
  }
  const perTask = (a) => { const p = K.obj(a.perTask); return p && K.num(p.session) !== null ? p.usual * p.session : null; };
  // The difference n tasks can show: the engine's noise in whole tasks (K.noised), only a total break when that is n.
  const showsSaid = (n) => (K.noised(n) >= n ? 'Shows only a total break' : `Shows a difference of ${K.noiseSaid(n)} tasks (${K.noisePct(n)}) or more`);
  // Each question card: its title with the tasks it sets (a chip, as the mockup's), and what it compares.
  function question([k, [t, s, n]]) {
    const q = h('div', 'bench-q'), on = planOf().q === k;
    q.setAttribute('role', 'button'); q.tabIndex = 0; q.dataset.q = k; q.dataset.act = `q-${k}`; q.setAttribute('aria-pressed', String(on));
    q.append(K.add(h('div', 'bench-row bench-space'), [h('b', null, t), K.chip(K.plural(n, 'task'), on ? 'info' : 'quiet')]), h('span', 'bench-small bench-muted', s));
    const pick = () => { Object.assign(K.B.plan, { q: k, n, arms: armsFor(k), check: null }); K.draw(); };
    q.addEventListener('click', pick);
    q.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); pick(); } });
    return q;
  }
  const keptText = (a, n) => { const k = keptOf(a, n); return a.kind === 'conveyor' && !k ? '0 (new engine)' : String(k); };
  function armRow(a, n) {
    const box = h('input'), [word, tone] = ARM_STATE[a.state] || [K.NOT_KEPT, 'quiet'], p = K.obj(a.perTask);
    box.type = 'checkbox'; box.checked = planOf().arms.has(a.name); box.dataset.act = `arm-${a.name}`; box.setAttribute('aria-label', a.label);
    box.disabled = a.state === 'not offered'; // listed as the mockup does, but no run can use it: it stays unticked
    box.addEventListener('change', () => { if (box.checked) planOf().arms.add(a.name); else planOf().arms.delete(a.name); planOf().check = null; K.draw(); });
    return [box, K.armSaid({ s: a.s, label: a.label }), K.chip(word, tone), { v: K.sub(K.usd(perTask(a)), p && p.estimate === true && perTask(a) !== null ? 'estimate, list rate' : ''), c: 'r' },
      { v: p && K.num(p.minutes) !== null ? String(p.minutes) : K.NOT_KEPT, c: 'r' }, { v: keptText(a, n), c: 'r' }];
  }
  function armsTable(n) {
    const arms = K.paint(K.armsOf().map((a) => ({ ...a, arm: a.name })));
    return K.table(['', 'Arm', 'State', ['$ / task', 'r'], ['Min / task', 'r'], ['Kept results', 'r']], arms.map((a) => armRow(a, n)), 'bench-planarms', (tr, i) => { tr.dataset.arm = arms[i].name; });
  }
  // Update each arm row's Kept results cell in place on slider input so checkboxes and focus stay intact.
  function updateKept(pg, v) {
    const table = pg.querySelector('.bench-planarms');
    if (!table) return;
    const arms = K.armsOf(), rows = Array.from(table.querySelectorAll('tbody tr'));
    if (rows.length !== arms.length || rows.some((tr, i) => tr.dataset.arm !== arms[i].name || !tr.lastElementChild)) {
      table.replaceWith(armsTable(v));
      return;
    }
    rows.forEach((tr, i) => { K.B.ctx.setText(tr.lastElementChild, keptText(arms[i], v)); });
  }
  function armsBox(n) {
    const s = K.box('Arms', 'Ready arms can start now. The others need a check first (1 small task each).');
    s.append(armsTable(n));
    return s;
  }
  // The task counts the mockup offers at one click, each that the set holds.
  const PRESETS = [5, 30, 50, 100, 250, 500];
  // The tasks: the counts at one click and the slider. Each changes the figures it moves in place (moved: the plan's
  // verdict, the arms table and Before you start), never the whole page: a page drawn anew would take the slider from
  // under the pointer that drags it. The handler finds the figures on the page from the slider's box (at): a redraw keeps
  // the slider and its box and gives the slider the handler of the new draw (parts/app-parts.js carry), whose own nodes
  // are copies off the page.
  function tasksBox(n, moved) {
    const max = K.setSize(), bar = (v) => K.bar(Math.max(0.04, 1 - K.noised(v) / v));
    const s = K.box('Tasks', 'Pick a count, or drag the slider.');
    const range = h('input'), line = h('div', 'bench-row bench-space bench-small'), pn = h('b', 'bench-pn', String(n)), shows = h('span', 'bench-muted bench-pdet', showsSaid(n));
    const presets = K.add(h('div', 'bench-row bench-presets'), PRESETS.filter((v) => v <= max).map((v) => {
      const b = K.button(String(v), 'btn-quiet btn-sm', `plan-n-${v}`, `Run ${v} tasks`, () => { K.B.plan.n = v; K.draw(); });
      b.setAttribute('aria-pressed', String(v === n));
      return b;
    }));
    range.type = 'range'; range.min = '1'; range.max = String(max); range.value = String(n); range.dataset.act = 'plan-n'; range.setAttribute('aria-label', 'Tasks to run');
    range.addEventListener('input', (e) => {
      const r = e.currentTarget, at = r.closest('.bench-box'), v = Math.max(1, Math.min(max, Math.round(Number(r.value)) || 1));
      K.B.plan.n = v; at.querySelector('.bench-pn').textContent = String(v); at.querySelector('.bench-pdet').textContent = showsSaid(v);
      at.querySelector(':scope > .bench-bar').replaceWith(bar(v));
      at.querySelectorAll('.bench-presets [data-act]').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.act === `plan-n-${v}`)));
      moved(v, at.parentElement);
    });
    line.append(K.add(h('span'), ['Run the first ', pn, ' tasks of the pinned order']), shows);
    s.append(presets, line, range, bar(n));
    return s;
  }
  // The smallest and the largest gap between neighbouring Conveyor versions in the last study, each on the tasks both
  // graded (not told of fewer than 3), as {pts, need}: its points and the tasks that show it (2 / gap², as Compare says);
  // null when no two versions are read with a gap.
  function versionGaps(vs) {
    const g = vs.slice(1).map((v, i) => K.moved(vs[i], v)).filter((m) => m && !m.few && m.pts !== 0).map((m) => ({ pts: Math.abs(m.pts), r: Math.abs(m.d) / m.shared }));
    if (!g.length) return null;
    const of = (x) => ({ pts: x.pts, need: Math.ceil(2 / (x.r ** 2)) });
    return { min: of(g.reduce((a, b) => (b.r < a.r ? b : a))), max: of(g.reduce((a, b) => (b.r > a.r ? b : a))) };
  }
  // Historical aggregates for one planner draw: Conveyor vs Claude alone points from the last study and neighbouring
  // Conveyor version gaps. Computed once per draw (skipped for works/value, which read neither) and reused across slider ticks.
  function planAgg(q) {
    if (q === 'works' || q === 'value') return { pts: null, gaps: null };
    const st = K.studyOf(), c = st.arms && st.arms.find((a) => a.arm === 'conveyor'), s = st.arms && st.arms.find((a) => a.arm === 'solo');
    const pts = c && s && st.n >= 3 ? Math.round((K.figsOf(c, st.shared).k - K.figsOf(s, st.shared).k) / st.n * 100) : null;
    return { pts, gaps: versionGaps(K.versionsOf()) };
  }
  // What the run can tell, for the question picked.
  function sizeSaid(q, n, arms, agg) {
    if (q === 'works') return n <= 10 ? ['Right size: enough to see a break, cheap.', 'ok'] : ['More than you need to see a break.', 'warn'];
    if (q === 'value') return arms.length < 3 ? ['Pick at least 3 arms to compare value.', 'warn'] : [`Ranks ${arms.length} arms. Arms closer than ${K.noisePct(n, true)} share a tier.`, 'ok'];
    const det = K.noised(n) / n, { pts, gaps: g } = agg;
    const vers = !g ? ' A 10-point gap needs 200 tasks.' : ` Two Conveyor versions differ by ${g.min.pts === g.max.pts ? `${g.min.pts} points` : `${g.min.pts} to ${g.max.pts} points`}: a ${g.max.pts}-point gap needs ${g.max.need} tasks.`;
    return det <= 0.2 ? [`Good for arms: a gap of ${K.noisePct(n)} or more shows${pts === null ? '' : `, and Conveyor against Claude alone was ${pts} points in the last study`}.${vers}`, 'ok']
      : [`Too small: only a gap of ${K.noisePct(n)} or more shows.${pts === null ? '' : ` Conveyor against Claude alone was ${pts} points.`} Try 50 tasks or more.`, 'warn'];
  }
  // The command the page shows and Start sends: the run's arguments after `run`, the tasks and the arms in order.
  const argsOf = (n, arms) => [String(n), ...arms.flatMap((a) => ['--arm', a.name])];
  // An argument as a shell takes it: quoted when it holds more than a word.
  const shellSaid = (x) => (/^[\w.:/-]+$/.test(x) ? x : `'${x.replace(/'/g, '\'\\\'\'')}'`);
  const named = (as) => as.map((a) => a.label).join(', ');
  // Why Start is off, in words, or '': a run goes, no arm is ticked, a ticked arm is not ready, or its usage guard is reached.
  // Otherwise Start is on, as in the mockup.
  function startWhy(arms) {
    const l = K.live(), g = K.obj(K.hist().guard) || {}, notReady = arms.filter((a) => a.state !== 'ready'), held = arms.filter((a) => a.guard && g[a.guard] === true);
    if (l && l.state === 'running') return 'Start is off: a run goes now.';
    if (!arms.length) return 'Start is off: no arm is ticked.';
    if (notReady.length) return `Start is off: ${named(notReady)} ${notReady.length === 1 ? 'is' : 'are'} not ready.`;
    return held.length ? 'Start is off: the usage guard is reached.' : '';
  }
  // The arms a check runs for: the ticked arms that are not ready and not being checked; with none, the ticked arms that
  // are not being checked (the check runs again, as the mockup's button, which is always on, would).
  function toCheck(arms) {
    const idle = arms.filter((a) => a.state !== 'checking'), need = idle.filter((a) => a.state !== 'ready');
    return need.length ? need : idle;
  }
  // Why Check the arms first is off, or '': no arm is ticked, or every ticked arm is being checked.
  const checkWhy = (arms) => (toCheck(arms).length ? '' : `Check the arms first is off: ${arms.length ? 'the ticked arms are being checked' : 'no arm is ticked'}.`);
  // Start costs money: the first click asks again with the plan's cost (ctx.twice), the second sends the run, and an
  // accepted run opens Live Run (the mockup's). data-arm is the plan it confirms: a redraw keeps an armed Start only while
  // the plan is the same, so a second click never sends a plan other than the one whose cost it showed.
  const lastPlanSig = new Map();
  function clearIfChanged(fbKey, sig) {
    const af = window.ACT_FEEDBACK, st = af?.stateOf?.(fbKey);
    if (st && st.phase !== 'run' && lastPlanSig.has(fbKey) && lastPlanSig.get(fbKey) !== sig) {
      af.clear(fbKey);
      lastPlanSig.delete(fbKey);
    }
  }
  function startButton(n, arms, usd) {
    const args = ['run', ...argsOf(n, arms)], fbKey = `bench:${K.B.repo}:start`, focus = `bench-start:${K.B.repo}`;
    const armSig = `${args.join(' ')} ${usd}`;
    clearIfChanged(fbKey, armSig);
    const b = K.button('Start the run', 'btn-primary', 'start', `Start the run: ${K.plural(arms.length, 'arm')} on ${K.plural(n, 'task')}`, () => {});
    b.dataset.arm = armSig;
    b.dataset.focus = focus;
    K.B.ctx.twice(b, 'spend', `Click again to start (${K.usd(usd)})`, () => {
      lastPlanSig.set(fbKey, armSig);
      K.send('start', args, (t) => t.replace(/^conveyor: /, ''),
        () => { K.readHist(true); if (K.B.page === 'plan') K.go('run'); }, null, null,
        { key: fbKey, focus, btn: b, running: 'Starting', done: 'Run started' });
    });
    b.disabled = Boolean(startWhy(arms)) || K.B.busy;
    window.ACT_FEEDBACK?.apply?.(b, fbKey);
    return window.DASH_APP.update.adminOnly(b);
  }
  // Check the arms first: the arms it sends for are kept (plan.check, out until the build machine answers) for the Arm
  // check report; a refused check keeps none (its refusal shows at the button).
  function checkButton(arms) {
    const need = toCheck(arms), fbKey = `bench:${K.B.repo}:check`, focus = `bench-check:${K.B.repo}`;
    const checkSig = need.map((a) => a.name).join(' ');
    clearIfChanged(fbKey, checkSig);
    const b = K.button('Check the arms first', '', 'check-arms', `Check ${named(need) || 'the arms'}`, () => {
      const p = planOf(), c = { names: need.map((a) => a.name), out: true };
      p.check = c;
      lastPlanSig.set(fbKey, checkSig);
      K.send('check', ['arms', 'check', ...c.names], (t) => `${t.replace(/^conveyor: /, '')}. The arms are read again while their checks run.`,
        () => { c.out = false; K.B.checks = true; K.readHist(true); }, () => { if (p.check === c) p.check = null; }, null,
        { key: fbKey, focus, btn: b, running: 'Checking', done: 'Check started' });
    });
    b.dataset.focus = focus;
    b.disabled = Boolean(checkWhy(arms)) || K.B.busy;
    window.ACT_FEEDBACK?.apply?.(b, fbKey);
    return window.DASH_APP.update.adminOnly(b);
  }
  // The Arm check report (the mockup's), for the arms of the last check sent: while it runs (its answer is out, no read
  // of the arms answered since, or one of them is being checked), then which are ready and which are not. None before a
  // check, after a refused one, after the question or an arm ticked changes, or when none of its arms is listed now.
  function checkReport() {
    const c = planOf().check, arms = c ? c.names.map((x) => K.armsOf().find((a) => a.name === x)).filter(Boolean) : [];
    const r = checkSaid(arms, Boolean(c && (c.out || K.B.checks)), K.NOT_KEPT);
    if (!r) return '';
    // The words as the Board draws text: an arm's reason in backticks (swe.sh's `docker info`) is a code span. Its
    // sentences are inline spans of class bench-armcheck-line (no style: one line, not .why-line's blocks).
    const el = K.callout([h('b', null, 'Arm check'), ' ', K.B.ctx.text.fill(h('span'), r[0], null, new Set(), 'bench-armcheck'), r[2] ? checkFacts(r[2]) : ''], r[1]);
    el.classList.add('bench-armcheck');
    return el;
  }
  // The Arm check report's words and tone, from data: the arms checked as listed now (each {label, state, why}), whether
  // the check's answer or a read after it is out (sent), and the word for a state not kept. Checking while sent or while
  // one of them is being checked; then ready, or, third, the facts of which are: the labels of the ready ones, and each
  // one that is not with its state's word and tone (a failed one with its why, when kept; else ''). null with no arm.
  function checkSaid(arms, sent, notKept) {
    if (!arms.length) return null;
    const notReady = arms.filter((a) => a.state !== 'ready'), ready = arms.filter((a) => a.state === 'ready');
    if (sent || arms.some((a) => a.state === 'checking')) return [`Checking ${named(arms)} (1 small task each).`, ''];
    if (!notReady.length) return [`Checked ${named(arms)}: ready.`, 'ok'];
    return [`Checked ${named(arms)}.`, 'warn', { ready: ready.map((a) => a.label), notReady: notReady.map((a) => {
      const [word, tone] = ARM_STATE[a.state] || [notKept, 'quiet'];
      return { label: a.label, word, tone, why: a.state === 'failed' && typeof a.why === 'string' ? a.why.trim() : '' };
    }) }];
  }
  // The arms of a report that are not all ready, as facts: Ready, the arms that are, and Not ready, each arm that is
  // not with its state as a chip and, for a failed one, its why (backticks a code span).
  function checkFacts(f) {
    const T = K.B.ctx.text, row = h('span', 'fact-row bench-armcheck-facts'), not = h('span', 'fact-row');
    if (f.ready.length) row.append(T.measure('Ready', f.ready.join(', ')));
    f.notReady.forEach((a) => not.append(K.add(h('span', 'bench-armcheck-arm'), [a.label, ' ', K.chip(a.word, a.tone), ...(a.why ? [' ', T.fill(h('span'), a.why, null, new Set(), 'bench-armcheck')] : [])])));
    row.append(T.measure('Not ready', not));
    return row;
  }
  // The page says why a button is off, under the buttons, as one line; with both on, the mockup's page has none.
  const offWhy = (arms) => { const t = [startWhy(arms), checkWhy(arms)].filter(Boolean).join(' '); return t ? h('p', 'bench-note bench-why', t) : ''; };
  // The share of the week one trial has used on a guard ("conveyor" or "agent"): the runs that kept the guard's share of the
  // week left at their start and after their last trial, the share they used over the trials they ran on arms of that
  // guard (a col's ran). Where both guards read one login (K.weekPool), the share is the use of the trials of both. Null with
  // no run that used any (an older run kept none; a reading that did not move says nothing).
  function weekRate(kind) {
    let used = 0, ran = 0;
    const at = (w) => (K.obj(w) ? K.num(w[kind]) : null);
    K.runsOf().forEach((r) => {
      const a = K.weekFrom(r, kind), b = at(r.weekLeft), pool = K.weekPool(r, kind);
      const t = K.sum(K.colsOf(r).filter((c) => pool.includes((K.armsOf().find((x) => x.name === c.arm) || {}).guard)).map((c) => K.num(c.ran) || 0));
      if (a !== null && b !== null && t > 0) { used += Math.max(0, a - b); ran += t; }
    });
    return ran && used > 0 ? used / ran : null;
  }
  // The usage guard chip: the plan's trials (the arms' parts, in order) times the share one trial used, taken off the share
  // of the week left now, must leave more than the share at which the guard stops (the history's weekLeft.stop; "off" for no guard), for each
  // login the arms use (both guards, when they read one). Not kept when a share left is not kept, or, with the guard on, when the stop or
  // what a trial uses is not kept (with the guard off, what a trial uses does not matter).
  function weekChip(arms, parts) {
    const left = K.obj(K.hist().weekLeft) || {}, stop = K.num(left.stop);
    const off = left.stop === 'off'; // the guard does not stop the run, whatever it uses of the week: the plan fits, once the share left is kept
    const kinds = [...new Set(arms.map((a) => a.guard).filter(Boolean))];
    const fits = (left.shared === true ? [kinds] : kinds.map((k) => [k])).map((g) => {
      const rate = weekRate(g[0]), l = K.num(left[g[0]]);
      if (off) return l === null ? null : true;
      return rate === null || l === null || stop === null ? null : l - rate * K.sum(arms.map((a, i) => (g.includes(a.guard) ? parts[i].todo : 0))) > stop;
    });
    if (fits.includes(null)) return K.chip(K.NOT_KEPT, 'quiet');
    return fits.every(Boolean) ? K.chip('fits in the week left', 'ok') : K.chip('would reach the guard; the run stops there', 'bad');
  }
  function before(n, agg) {
    const arms = picked(), parts = arms.map((a) => costOf(a, n)), q = planOf().q, [said, tone] = sizeSaid(q, n, arms, agg);
    const lim = K.obj(K.hist().limits) || {};
    const usd = parts.some((p) => p.usd === null) ? null : K.sum(parts.map((p) => p.usd)), mins = K.sum(parts.map((p) => p.minutes)), g = K.obj(K.hist().guard) || {};
    const held = arms.some((a) => a.guard && g[a.guard] === true), b = startButton(n, arms, usd);
    // A guard reached now would stop the run; else the plan's use of the week against the share left (weekChip). An arm
    // with no guard (swe_guards: a Codex arm) has none to reach. A short chip: the chip keeps its text on one line (ct-base.css .chip).
    const guardSaid = held ? K.chip('would reach the guard; the run stops there', 'bad') : arms.some((a) => a.guard) ? weekChip(arms, parts) : K.chip(K.NOT_KEPT, 'quiet');
    const todo = K.sum(parts.map((p) => p.todo)), cmd = `conveyor.sh bench swe ${argsOf(n, arms).map(shellSaid).join(' ')}`;
    // The usage guard in the heading, as the mockup's; then the size, the four estimate tiles, the Arm check report, the
    // buttons with the belt's container limits, and the command in a box with Copy command (off with no arm ticked).
    const s = K.box(['Before you start', K.add(h('span', 'bench-guard bench-small'), ['Usage guard ', guardSaid])], `${K.plural(arms.length, 'arm')} × ${K.plural(n, 'task')}`, 'bench-before');
    // The box takes the classes of a code block's box (codeBox, parts/app-format.js), styled on both pages by ct-shell.css.
    const cmdBox = h('div', 'term-box code-box bench-cmdbox'), head = h('div', 'term-head'), copy = K.B.ctx.copyActs(cmd, 'Copy command'), body = h('div', 'term-body tests-md-code');
    const cb = copy.querySelector('button');
    cb.dataset.act = 'copy-cmd'; cb.disabled = !arms.length;
    head.append(h('span', 'term-title', 'The command it runs'), copy);
    body.append(h('code', 'mono bench-cmd', cmd));
    cmdBox.append(head, body);
    s.append(K.grid('4', K.stat(K.usd(usd), 'Estimated cost', 'at list prices'), K.stat(K.fmtMin(mins), 'Machine time', 'tasks run one after another'),
      K.stat(`${K.sum(parts.map((p) => p.usual))} usual, ${K.sum(parts.map((p) => p.worst))} at worst`, 'Sessions', `across ${K.plural(arms.length, 'arm')}`),
      K.stat(String(K.sum(parts.map((p) => p.reused))), 'Kept results', `reused at no cost; ${K.plural(todo, 'new task run')}`)),
      K.callout(said, tone));
    const actions = K.box(null, null, 'bench-launch');
    actions.append(checkReport(),
      K.add(h('div', 'bench-row bench-space'), [K.add(h('div', 'bench-row'), [b, checkButton(arms)]),
      h('span', 'bench-note bench-belt', `Belt: ${K.num(lim.cpus) === null || !lim.memory ? K.NOT_KEPT : `Cards and the run share the machine. Each task's container gets ${lim.cpus} CPUs and ${lim.memory}.`}`)]),
      offWhy(arms), cmdBox);
    return [s, actions];
  }
  // The plan's verdict below the questions: the tasks and the arms, the difference the tasks can show, and
  // ok while Start can send it.
  function planVerdict(n, arms) {
    const shows = K.noised(n) >= n ? 'shows only a total break' : `noise ${K.noiseSaid(n)} tasks (${K.noisePct(n)})`;
    return K.verdict(arms.length && !startWhy(arms) ? 'ok' : 'warn', 'Plan', [`${K.plural(n, 'task')} across ${K.plural(arms.length, 'arm')} `, K.chip(shows, 'info')],
      'Tasks run one after another, and the run reuses each arm\'s kept results. Pick a question above, or set the arms and the tasks.');
  }
  function plan() {
    const top = K.answers('Which run answers my question, and what will it cost?', 'Pick the question first. The planner sets the tasks and arms, and shows the cost before you start.');
    if (!K.hist()) return [top, K.reading('the arms')];
    const p = planOf(), n = Math.max(1, Math.min(K.setSize(), Math.round(K.num(p.n) || 1))), agg = planAgg(p.q);
    p.n = n;
    // The figures the slider moves, on the page (pg: the slider's box's parent), not this draw's copies.
    const moved = (v, pg) => {
      pg.querySelector(':scope > .bench-verdict').replaceWith(planVerdict(v, picked()));
      updateKept(pg, v);
      const [summary, launch] = before(v, agg);
      pg.querySelector(':scope > .bench-before').replaceWith(summary);
      pg.querySelector(':scope > .bench-launch').replaceWith(launch);
    };
    const [summary, launch] = before(n, agg);
    return [top, K.grid('3', ...Object.entries(QS).map(question)), planVerdict(n, picked()),
      summary, tasksBox(n, moved), armsBox(n), launch];
  }
  window.DASH_APP.part('bench-plan', function (shared) {
    K = shared;
    return { plan, checkSaid, planAgg, sizeSaid };
  });
})();
