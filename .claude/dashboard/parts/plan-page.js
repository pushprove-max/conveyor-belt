// SPDX-License-Identifier: Apache-2.0
// The Plan tab's page, the Board's destination 9 (parts/ct-shell-rules.js DESTS): the planner's Guided Stepper, its 5
// stages (CT_SHELL.PLAN_STAGES) in the checklist rail of .onboard-studio and the stage in view beside it, with
// Previous and Next. A stage is done when the plan has saved its artifact, and is open only when each stage before it
// is done (CT_SHELL.planStages): a click never marks one done. The plans are the project's, from GET api/plans?repo=
// (`conveyor.sh plan list`, dashboard_server_plans.py); the plan in view is its newest. It holds one project at a
// time (no `projects`: the steering bar picks it), and each project keeps its own draft (the stage in view, and stage
// 1's source, record, brief, seats and armed action) while another is steered. It is drawn from the Rules part, as
// parts/heals-page.js is from the Declined part, and is no entry of the panel list (panels/index.js), which names the
// server's parts: this file registers it as it loads. Its tab asks for the steered project's Rules part, and waits for
// it (app-tabs.js PART_TABS). CT_SHELL is read at each draw, as index.html loads parts/ct-shell-rules.js after
// panels/index.js.
// Stage 1, Start plan: a source (CT_SHELL.PLAN_SOURCES), the brief, and the Planner, Reviewer and Judge seats, each
// from its Rules role's CLIs and efforts and the models a plan runs (CT_SHELL.planRoster, the Rules part's
// planModels); Start plan (POST api/plans, a new plan) apart from Resume plan (POST api/plans/<id>/resume) of each
// saved plan whose last turn has no answer (CT_SHELL.planResumable). The bar above the stage has Stop run (POST
// api/plans/<id>/stop, with the run it names) for each running plan. Each of the three arms the bar first, bound to the plan's planRev
// (CT_SHELL.planArmedLive): Confirm and run reads the plan list again, and sends it only while that rev holds there.
// Stage 2, Decisions, is parts/plan-decisions.js's, stage 3, Mockup lab, parts/plan-mockup.js's, and stage 4, Review
// plan, parts/plan-review.js's (each reviewer's seat its own, the Judge's Start plan's): its Review plan arms `plan
// review` (POST api/plans/<id>/review), and Send dispositions records each with `plan decide` (POST
// api/plans/<id>/decide). Each stage has the chat console of parts/plan-chat.js below it:
// its commands and the page's buttons go through one dispatcher (run()), so a command arms the same confirmation as
// its button. Other text is a planner turn (POST api/plans/<id>/step) sent at once, whose answer is read into the
// chat as it is written (GET api/plans/<id>/log), with Stop.
// Every text is set by textContent or .value.
(() => {
  'use strict';
  const READ_MS = 30000;  // a project's plan list is read again on a draw at most this often
  const LOG_MS = 2000;  // a planner turn's log is read again this often while it has no end
  // repo -> the project's own draft: {stage, source, record, brief, planner, reviewer, judge, armed, note, busy, chat
  // (the chat log), line (the chat text typed and not sent), live (the turn whose answer is read now), dec (stage 2's,
  // by plan: parts/plan-decisions.js stateOf), rev (stage 4's, by plan: parts/plan-review.js stateOf)}
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  let view = null;  // {el, ctx, repo, d}: the page as drawn last, d the project's Rules part
  const CT = () => window.CT_SHELL;
  const OTHER = '*other';  // the model menu's Other…: a name it does not list, typed in (no model starts with *)
  const SEATS = [['planner', 'Planner', 'builder'], ['reviewer', 'Reviewer', 'reviewer'], ['judge', 'Judge', 'judge']];  // [seat, name, its Rules role]
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { stage: 1, source: 'prompt', record: '', brief: '', planner: null, reviewer: null, judge: null, armed: null, note: null, busy: false, chat: [], line: '', live: null, dec: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
  const planOf = (list) => (Array.isArray(list) ? list[0] || null : null);
  const stagesOf = (repo, want) => CT().planStages(CT().planSaved(planOf(readOf(repo).list)), want);
  // The Rules role of seat key (modelSettings.<role>), or null when the build machine names none.
  const roleOf = (key) => {
    const m = view && view.d && view.d.modelSettings, r = m && typeof m === 'object' ? m[SEATS.find(([s]) => s === key)[2]] : null;
    return r && typeof r === 'object' ? r : null;
  };
  const planModels = () => (view && view.d ? view.d.planModels : null);  // the models a plan runs on Claude and Codex
  // Whether el shows the stepper of project repo now (not a wait, an error or another project's).
  const shows = (el, repo) => Boolean(el.firstChild && el.firstChild.dataset && el.firstChild.dataset.repo === repo);
  // The page drawn again, if it still shows project repo's stepper.
  const redraw = (repo) => { if (view && view.repo === repo && shows(view.el, repo)) paint(); };
  // Project repo's plan list read now into its read: a promise that ends once it is kept, or its failure is.
  function readNow(repo) {
    const r = readOf(repo);
    return window.fetch(`api/plans?repo=${encodeURIComponent(repo)}`)  // the server answers with Cache-Control: no-store
      .then((res) => (res.ok ? res.json() : res.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${res.status}`)))))
      .then((list) => { r.list = Array.isArray(list) ? list : []; r.failed = null; }, (e) => { r.failed = (e && e.message) || String(e); })
      .finally(() => { r.at = Date.now(); });
  }
  // The project's plan list, read when it has none or is READ_MS old; the page is drawn again once it comes, if it
  // still shows that project's stepper. A read asked for again while one runs (after a start) runs once it ends.
  function load(repo) {
    const r = readOf(repo);
    if (r.busy) return;
    if ((r.at && Date.now() - r.at < READ_MS) || typeof window.fetch !== 'function') return;
    r.busy = true;
    readNow(repo).finally(() => {
      r.busy = false;
      if (r.again) { r.again = false; r.at = 0; load(repo); }
      redraw(repo);
    });
  }
  // The plan list read now, not at its next READ_MS: after a start, a resume or a stop.
  function reread(repo) {
    const r = readOf(repo);
    if (r.busy) { r.again = true; return; }
    r.at = 0; load(repo);
  }
  // Stage n picked (a step of the rail, Previous or Next): kept only when it is open (planStages cuts it).
  function pick(n) {
    draftOf(view.repo).stage = n;
    paint();
    view.ctx.focusQuiet(document.getElementById(`plan-stage-${stagesOf(view.repo, n).at}`));
  }
  function button(h, text, cls, id, off, fn) {
    const b = h('button', cls, text);
    b.type = 'button'; b.id = id; b.disabled = off;
    b.addEventListener('click', fn);
    return b;
  }
  // A menu of opts ([value, text]) with value picked.
  function select(h, id, label, opts, value) {
    const s = h('select', 'field board-select');
    s.id = id; s.setAttribute('aria-label', label);
    opts.forEach(([v, t]) => { const o = h('option', null, t); o.value = v; o.selected = v === value; s.append(o); });
    return s;
  }
  function rail(h, st) {
    const nav = h('nav', 'onboard-rail'), list = h('ol', 'onboard-steps'), bar = h('progress', 'onboard-bar');
    nav.setAttribute('aria-label', 'Plan stages');
    st.stages.forEach((s) => {
      const li = h('li', s.done ? 'onboard-done' : null), b = button(h, `${s.n}. ${s.name}`, 'onboard-step', `plan-stage-${s.n}`, !s.open, () => pick(s.n));
      b.dataset.stage = String(s.n);
      if (s.n === st.at) b.setAttribute('aria-current', 'step');
      li.append(b, ' ', h('span', 'onboard-step-count', s.line));
      list.append(li);
    });
    bar.max = st.stages.length; bar.value = st.met;
    nav.append(list, bar, h('span', 'onboard-step-count', `${st.met}/${st.stages.length} stages met`));
    return nav;
  }
  function head(h, ctx, plan, r) {
    const row = h('div', 'onboard-line plan-head');
    if (plan) {
      const seat = [plan.cli, plan.model, plan.effort].filter((x) => typeof x === 'string' && x).join(' · ');
      row.append(h('strong', null, `Plan ${plan.id}`), ctx.chip(typeof plan.state === 'string' && plan.state ? plan.state : 'saved', 'info'));
      if (seat) row.append(ctx.chip(seat, 'info'));
    } else row.append(h('strong', null, 'No plan open yet'), ctx.chip('Start or resume a plan to open stages 2 to 5', 'warn'));
    if (r.failed) row.append(h('span', 'board-from', `The Board could not read the plans: ${r.failed}`));
    else if (!Array.isArray(r.list)) row.append(h('span', 'board-from', 'Reading the plans'));
    return row;
  }
  // ---- the one bar of the page: the armed action's confirmation, Stop run of each running plan, and the last answer ----
  const plansIn = (r) => (Array.isArray(r.list) ? r.list.filter((p) => p && typeof p === 'object' && typeof p.id === 'string') : []);
  // The plan an action is armed on, in words: a resume's or a stop's own plan, a start's newest plan.
  function revWords(list, id) {
    const p = (Array.isArray(list) ? list : []).find((x) => x && typeof x === 'object' && (id ? x.id === id : true));
    return p ? `plan ${p.id} at rev ${p.planRev}` : 'no plan yet';
  }
  // Action act ('resume' or 'stop') of the saved plan p armed, bound to p's planRev in list. A stop sends the run it
  // names (body {run}): the engine refuses it when another run of the plan lives by then, so Confirm and run never
  // stops a run started since, even one whose start the plan list read before the confirmation.
  const armOn = (act, p, list, label, body = {}) => arm({ act, id: p.id, rev: CT().planRevOf(list, p.id), words: revWords(list, p.id), label, body });
  const stopOf = (n) => (Number.isInteger(n) && n > 0 ? { run: n } : {});
  function bar(h, ctx, dr, r) {
    const box = h('div', 'plan-bar');
    box.id = 'plan-bar';
    if (dr.armed) {
      const row = h('div', 'plan-bar-row plan-bar-confirm');
      row.append(h('strong', null, `Confirm (${dr.armed.words}):`), h('span', 'plan-bar-what', dr.armed.label),
        button(h, 'Confirm and run', 'btn btn-primary', 'plan-confirm', dr.busy, confirm), button(h, 'Cancel', 'btn btn-quiet', 'plan-cancel', false, disarm));
      box.append(row);
    }
    plansIn(r).filter((p) => p.state === 'running').forEach((run) => {
      const row = h('div', 'plan-bar-row plan-bar-run');
      row.append(ctx.chip('running', 'info'), h('span', 'plan-bar-what', `Plan ${run.id}, run ${run.run}, is running.`),
        button(h, 'Stop run', 'btn', `plan-stop-${run.id}`, dr.busy, () => armOn('stop', run, r.list, `Stop plan ${run.id}, run ${run.run}`, stopOf(run.run))));
      box.append(row);
    });
    if (dr.note) {
      const row = h('div', 'plan-bar-row');
      row.append(ctx.chip(dr.note.word, dr.note.tone), ctx.text.fill(h('span', 'plan-bar-what'), dr.note.text, '', new Set(), 'why'));
      box.append(row);
    }
    box.hidden = !box.childElementCount;
    return box;
  }
  // The bar drawn again in place: an edit of the brief or a field keeps its caret.
  function rebar() {
    const old = document.getElementById('plan-bar'), { ctx, repo } = view;
    if (old && view.el.contains(old)) old.replaceWith(bar(ctx.h, ctx, draftOf(repo), readOf(repo)));
  }
  // An edit of the draft: the action armed on what it was, and the answer to the last one, go.
  function edited() {
    const dr = draftOf(view.repo);
    if (!dr.armed && !dr.note) return;
    dr.armed = null; dr.note = null; rebar();
  }
  function disarm() {
    draftOf(view.repo).armed = null;
    paint();
    view.ctx.focusQuiet(document.getElementById('plan-start'));
  }
  function arm(a) {
    const dr = draftOf(view.repo);
    dr.armed = a; dr.note = null;
    paint();
    view.ctx.focusQuiet(document.getElementById('plan-confirm'));
  }
  // Confirm and run: the plan list read again first (the one kept may be up to READ_MS old), then the armed action sent
  // only while the plan it was armed on keeps its rev there (paint drops it, and says why, when it does not). An action
  // disarmed or armed anew while the list is read is not sent.
  function confirm() {
    const { repo } = view, dr = draftOf(repo), r = readOf(repo), a = dr.armed;
    if (!a || dr.busy) return;
    dr.busy = true; dr.note = null;
    paint();
    readNow(repo).then(() => {
      dr.busy = false;
      if (dr.armed !== a) return redraw(repo);
      if (r.failed) { dr.armed = null; dr.note = { word: 'not sent', tone: 'bad', text: `The Board could not read the plans again, so it sent nothing: ${r.failed}` }; return redraw(repo); }
      if (!CT().planArmedLive(a, r.list)) return redraw(repo);
      dr.armed = null;
      send(repo, a);
    });
  }
  // What the bar says of a launch the server took (start, resume, step: each a run of the planner), and its word.
  const SAID = { start: 'Started', resume: 'Resumed', step: 'Sent a turn to', mockup: 'Asked for the mockup of' };
  const WORD = { stop: 'stopped', file: 'filed', step: 'sent', mockup: 'sent' };
  // Action a ({act: start, resume, step, mockup, stop, file or review; id, the plan's (none for a start); body; chat, true
  // for a chat turn, whose answer is told in the chat and not the bar}) sent to the server for project repo. A start that the
  // server takes clears the brief and the record: the next plan starts from a fresh draft. A launch's answer is read
  // into the chat (follow()); a review's, the host's line of its round, goes to the bar.
  function send(repo, a) {
    const { ctx } = view, dr = draftOf(repo);
    const path = a.act === 'start' ? 'api/plans' : `api/plans/${encodeURIComponent(a.id)}/${a.act}`;
    const tell = (word, tone, text) => { if (a.chat) say(dr, tone === 'bad' ? 'error' : 'system', text); else dr.note = { word, tone, text }; };
    dr.busy = true; dr.note = null;
    redraw(repo);
    ctx.post(path, Object.assign({ repo }, a.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, status: res.status, t: String(t || '').trim() })))
      .then(({ ok, status, t }) => {
        if (!ok) { tell('refused', 'bad', t || `The server answered ${status}.`); return; }
        let j;
        try { j = JSON.parse(t); } catch { j = null; }
        if (a.act === 'start') { dr.brief = ''; dr.record = ''; }
        const run = j && typeof j.plan === 'string' && Number.isInteger(j.run) && SAID[a.act];
        if (run) follow(repo, j.plan, j.run);
        if (!a.chat) dr.note = { word: WORD[a.act] || 'started', tone: 'ok', text: run ? `${SAID[a.act]} plan ${j.plan}, run ${j.run}.` : t || 'Done.' };
      }, (e) => { tell('not sent', 'bad', `The Board could not reach the server: ${(e && e.message) || e}`); })
      .finally(() => {
        dr.busy = false;
        reread(repo);
        redraw(repo);
      });
  }
  // ---- the one dispatcher of the page's actions: a button and its chat command arm the same confirmation ----
  // Each action on the plan in view: the route Confirm and run sends (act, dashboard_server_plans.py), a planner turn's
  // message, and the bar's words. A review runs `plan review` on Start plan's Reviewer and Judge seats (its body is
  // reviewBody()); stage 4's Review plan runs it on its own seats (parts/plan-review.js). A mockup is a planner turn
  // whose answer the engine saves as the plan's mockup (`plan mockup`).
  const ACTS = {
    more: { act: 'step', label: (p, d) => `Ask the planner for 2 more options of ${d.id}`, message: (p, d) => `Give 2 more options for decision ${d.id}: ${d.title}.` },
    review: { act: 'review', label: (p, d, b) => `Review plan ${p.id} with the Reviewer ${seatWords(b.reviewer)} and the Judge ${seatWords(b.judge)}` },
    mockup: { act: 'mockup', label: (p) => `Ask the planner of plan ${p.id} for its mockup, saved as the plan's mockup`,
      message: () => 'Write the mockup of the plan from its decisions as they are now: one HTML page, with nothing before or after it. Your answer is saved as the plan\'s mockup.' },
    file: { act: 'file', label: (p) => `File the held issues of plan ${p.id}` },
  };
  const seatWords = (s) => `${s.cli} · ${s.model} · ${s.effort}`;
  // Seat key of Start plan as the draft holds it, or as Start plan first draws it when it has not been drawn yet.
  const seatOf = (dr, key) => dr[key] || (roleOf(key) ? CT().planSeatMove(roleOf(key), CT().planSeatOf(roleOf(key)), {}, planModels()) : null);
  // The body of a review, from Start plan's Reviewer and Judge seats: {body} or {error}.
  const reviewBody = (dr) => CT().planReviewBody({ reviewer: seatOf(dr, 'reviewer'), judge: seatOf(dr, 'judge') }, { reviewer: roleOf('reviewer'), judge: roleOf('judge') }, planModels());
  // Line text of role (you, planner, system or error) added to the draft's chat.
  function say(dr, role, text) { dr.chat.push({ role, actor: role === 'you' ? 'you' : 'conveyor plan', text, live: false }); }
  // Action name (more, review, mockup, file or stop) of the newest plan armed in the bar, bound to its planRev; why it
  // cannot be armed goes to the chat for a chat command (chat), else to the bar. A stop while the chat follows an
  // answer is of the plan writing that answer (a resumed older plan too), not the newest plan.
  function run(name, chat) {
    const { repo } = view, dr = draftOf(repo), r = readOf(repo), p = planOf(plansIn(r)), D = window.PLAN_DEC;
    const fail = (text) => { if (chat) say(dr, 'error', text); else dr.note = { word: 'not armed', tone: 'bad', text }; paint(); };
    if (!p) return fail('Start or resume a plan first: there is no plan to run it on.');
    if (name === 'stop') {
      const q = dr.live ? plansIn(r).find((x) => x.id === dr.live.id) : p, id = dr.live ? dr.live.id : p.id;
      const n = !q ? null : dr.live ? dr.live.run : q.state === 'running' ? q.run : null;
      return n === null ? fail(`No run of plan ${id} is running.`) : armOn('stop', q, r.list, `Stop plan ${q.id}, run ${n}`, stopOf(n));
    }
    const spec = ACTS[name], d = name === 'more' ? D.activeOf(D.stateOf(dr, p.id), D.decisionsOf(p).list) : null;
    if (name === 'more' && !d) return fail('The plan has no decision to give more options for.');
    const rv = name === 'review' ? reviewBody(dr) : null;
    if (rv && rv.error) return fail(rv.error);
    const body = rv ? rv.body : spec.message ? { message: spec.message(p, d) } : {};
    return arm({ act: spec.act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label: spec.label(p, d, body), body });
  }
  // Text sent to the newest plan's planner as a turn, at once (no confirmation): its answer comes into the chat.
  function turn(text) {
    const { repo } = view, dr = draftOf(repo), p = planOf(plansIn(readOf(repo)));
    if (!p) { say(dr, 'error', 'Start or resume a plan first: a question goes to its planner.'); return paint(); }
    if (dr.live) { say(dr, 'error', 'The planner is still writing its answer: wait for it, or stop it.'); return paint(); }
    send(repo, { act: 'step', id: p.id, body: { message: text }, chat: true });
  }
  // A line typed in the chat (typed: the line field's, which it clears), or a quick command (which keeps the text typed
  // and not sent), done (parts/plan-chat.js parse()). An option picks it on the decision in view, as a click of its
  // card; /model sets the Planner seat that Start plan runs on.
  function chatSend(line, typed) {
    const { repo } = view, dr = draftOf(repo), got = window.PLAN_CHAT.parse(line, roleOf('planner'), planModels());
    if (got.kind === 'none') return;
    if (typed) dr.line = '';
    say(dr, 'you', line.trim());
    if (got.kind === 'act') run(got.act, true);
    else if (got.kind === 'turn') turn(got.text);
    else if (got.kind === 'option') option(got.id);
    else {
      if (got.kind === 'help') say(dr, 'system', window.PLAN_CHAT.HELP);
      else if (got.kind === 'error') say(dr, 'error', got.text);
      else {
        dr.planner = got.seat; dr.armed = null;
        say(dr, 'system', `The Planner seat is now ${got.seat.cli} · ${got.seat.model} · ${got.seat.effort}. Start plan runs a new plan on it. An armed action is cleared.`);
      }
      paint();
    }
    view.ctx.focusQuiet(document.getElementById('plan-chat-input'));
  }
  // ---- a planner turn's answer, read into the chat as it is written ----
  // Run n of plan id followed: a planner line of the chat, filled from the run's text events (GET
  // api/plans/<id>/log, from the cursor of the plan's last read), read again LOG_MS later until the run's end event.
  function follow(repo, id, n) {
    const dr = draftOf(repo), p = plansIn(readOf(repo)).find((x) => x.id === id), seat = p ? [p.cli, p.model, p.effort].filter((x) => typeof x === 'string' && x).join(' · ') : '';
    if (dr.live) dr.live.m.live = false;
    const m = { role: 'planner', actor: seat || 'planner', text: '', live: true };
    dr.chat.push(m);
    if (!dr.cursor) dr.cursor = {};
    dr.live = { id, run: n, m, cursor: dr.cursor[id] || 0 };
    readLog(repo, dr.live);
  }
  function readLog(repo, live) {
    const dr = draftOf(repo), stop = (text) => { live.m.live = false; dr.live = null; if (text) say(dr, 'error', text); redraw(repo); };
    if (dr.live !== live || typeof window.fetch !== 'function') return;
    window.fetch(`api/plans/${encodeURIComponent(live.id)}/log?repo=${encodeURIComponent(repo)}&cursor=${live.cursor}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (dr.live !== live) return;
        if (!j || !Array.isArray(j.events) || !Number.isInteger(j.cursor) || j.cursor < live.cursor) throw new Error('the server gave no log of the shape the Board reads');
        const mine = j.events.filter((e) => e && typeof e === 'object' && e.run === live.run);
        const said = mine.filter((e) => e.kind === 'text' && typeof e.text === 'string').map((e) => e.text).join('\n');
        if (said) live.m.text = live.m.text ? `${live.m.text}\n${said}` : said;
        live.cursor = j.cursor; dr.cursor[live.id] = j.cursor;
        const end = mine.find((e) => e.kind === 'end');
        if (end) return stop(end.state === 'done' ? null : `The run ended ${typeof end.state === 'string' ? end.state : 'with no answer'}${typeof end.reason === 'string' && end.reason ? `: ${end.reason}` : ''}.`);
        window.setTimeout(() => readLog(repo, live), j.more ? 0 : LOG_MS);
        relog(repo);
      })
      .catch((e) => { if (dr.live === live) stop(`The Board could not read the planner's answer: ${(e && e.message) || e}`); });
  }
  // The chat's log drawn again in place, at its end: a line typed keeps its caret.
  function relog(repo) {
    const old = view && view.repo === repo ? document.getElementById('plan-chat-log') : null;
    if (!old || !view.el.contains(old)) return;
    const log = window.PLAN_CHAT.logEl(view.ctx.h, view.ctx, draftOf(repo).chat, () => run('stop', true));
    old.replaceWith(log);
    log.scrollTop = log.scrollHeight;
  }
  // ---- stage 2, Decisions (parts/plan-decisions.js) ----
  // The decision id of the newest plan, its state in the draft and the decisions read: null with no plan.
  function decOf(id) {
    const D = window.PLAN_DEC, dr = draftOf(view.repo), p = planOf(plansIn(readOf(view.repo)));
    if (!p) return null;
    const list = D.decisionsOf(p).list;
    return { D, dr, p, list, st: D.stateOf(dr, p.id), d: list.find((x) => x.id === id) || null };
  }
  // Option o of decision id picked (its card's click, Alt+n or Option X): a new pick marks the review stale, and an
  // action armed on the draft as it was goes.
  function decide(id, o) {
    const x = decOf(id);
    if (!x || !x.d) return;
    if (x.D.pick(x.st, x.d, o)) { x.dr.armed = null; x.dr.note = null; }
    x.st.active = id;
    paint();
  }
  // Option o of the decision in view, from the chat: one it does not have is refused there.
  function option(o) {
    const dr = draftOf(view.repo), p = planOf(plansIn(readOf(view.repo))), D = window.PLAN_DEC;
    const d = p ? D.activeOf(D.stateOf(dr, p.id), D.decisionsOf(p).list) : null;
    if (!d) say(dr, 'error', 'The plan has no decision to pick an option of.');
    else if (!d.options.some((x) => x.id === o)) say(dr, 'error', `${d.id} has no Option ${o}.`);
    else return decide(d.id, o);
    paint();
  }
  // The change typed to decision id's option: the review goes stale (the stage is drawn again to say so the first
  // time; else only the bar, so the field keeps its caret).
  function customize(id, s) {
    const x = decOf(id), was = x && x.st.stale;
    if (!x || !x.d || !x.D.custom(x.st, x.d, s)) return;
    if (!was) { x.dr.armed = null; x.dr.note = null; paint(); } else edited();
  }
  // Send choices: the choices made, as a planner turn.
  function sendChoices() {
    const x = decOf(null), said = x ? x.D.choices(x.st, x.list) : '';
    if (!said) return;
    say(x.dr, 'you', `Send choices:\n${said}`);
    turn(`The choices made on the Board:\n${said}`);
  }
  // ---- stage 3, Mockup lab (parts/plan-mockup.js), and stage 4, Review plan (parts/plan-review.js) ----
  // Action act with body, armed in the bar with label on the newest plan's planRev.
  function armNewest(act, body, label) {
    const r = readOf(view.repo), p = planOf(plansIn(r));
    if (!p) return;
    arm({ act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label, body });
  }
  // Update mockup from the n open pins: a planner turn.
  function pinsTurn(message, n) {
    const p = planOf(plansIn(readOf(view.repo)));
    if (p) armNewest('step', { message }, `Ask the planner of plan ${p.id} to update its mockup from ${n} open pin${n === 1 ? '' : 's'}`);
  }
  // Send dispositions: each of list ({id, how, reason?}, in the order given) recorded on the newest plan with `plan
  // decide` (POST api/plans/<id>/decide), one after another, up to the first the server refuses; then done(the ids
  // recorded), and the plan list read again. The bar says what was recorded, and why the rest was not.
  function sendDispositions(list, done) {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(plansIn(readOf(repo))), ok = [];
    if (!p || !list.length || dr.busy) return;
    dr.busy = true; dr.note = null;
    redraw(repo);
    const one = (k) => (k >= list.length ? null : ctx.post(`api/plans/${encodeURIComponent(p.id)}/decide`, Object.assign({ repo, finding: list[k].id, how: list[k].how }, list[k].how === 'decline' ? { reason: list[k].reason } : {}))
      .then((res) => res.text().then((t) => {
        if (!res.ok) throw new Error(`${list[k].id}: ${String(t || '').trim() || `the server answered ${res.status}`}`);
        ok.push(list[k].id);
        return one(k + 1);
      })));
    const said = () => (ok.length ? `Recorded ${ok.join(', ')}.` : 'Recorded none.');
    Promise.resolve(one(0))
      .then(() => { dr.note = { word: 'recorded', tone: 'ok', text: said() }; },
        (e) => { dr.note = { word: 'refused', tone: 'bad', text: `${said()} Not recorded: ${(e && e.message) || e}` }; })
      .finally(() => { done(ok); dr.busy = false; reread(repo); redraw(repo); });
  }
  // A finding's link to decision id: stage 2, with that decision in view.
  function toDecision(id) {
    const p = planOf(plansIn(readOf(view.repo)));
    if (!p) return;
    window.PLAN_DEC.stateOf(draftOf(view.repo), p.id).active = id;
    pick(2);
  }
  // A finding's link to pin: stage 3, on the version (by its digest), width and theme the pin was put on, with it active.
  function toPin(pin) {
    const p = planOf(plansIn(readOf(view.repo))), M = window.PLAN_MOCKUP;
    if (!p) return;
    const st = M.stateOf(draftOf(view.repo), p.id), v = M.versionsOf(p).list.find((x) => x.digest === pin.digest);
    if (v) st.version = v.name;
    Object.assign(st, { viewport: pin.viewport, theme: pin.theme, active: pin.id, draft: null, reply: null });
    pick(3);
  }
  // Alt+1 to Alt+4, by e.code (the same key on every layout): the option of that place picked on the decision in view,
  // as a click of its card. Only while Plan shows stage 2, and never from a field or with an overlay open.
  document.addEventListener('keydown', (e) => {
    const m = /^Digit([1-4])$/.exec(e.code || ''), dest = document.documentElement.dataset.ctDest;
    if (!m || !e.altKey || e.ctrlKey || e.metaKey || e.defaultPrevented || !view || (dest && dest !== 'plan')) return;
    if (e.target && e.target.closest && e.target.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
    if (document.querySelector('#overlay-bg:not([hidden])')) return;
    const b = view.el.querySelector(`.plan-decisions [data-opt="${window.PLAN_DEC.LETTERS[Number(m[1]) - 1]}"]`);
    if (!b || !view.el.isConnected || b.closest('[hidden]')) return;
    e.preventDefault();
    b.click();
  });
  // ---- stage 1, Start plan ----
  // The seat holder[prop] ({seat, cannot: why it cannot start, or ''}), its Rules role's (role, a SEATS seat) at first;
  // null when the build machine names no models for that role. The draft's own seats are dr[key]; a Review plan
  // reviewer's is its own (parts/plan-review.js).
  function seatFor(holder, prop, role = prop) {
    const r = roleOf(role), pm = planModels();
    if (!r) return null;
    if (!holder[prop]) holder[prop] = CT().planSeatMove(r, CT().planSeatOf(r), {}, pm);
    return { seat: holder[prop], cannot: CT().planRoster(r, holder[prop], pm).cannot || '' };
  }
  // Seat at.holder[at.prop] (the draft's dr[key] unless at names another), picked from its Rules role at.role and the
  // models a plan runs: CLI, model (its list, a set model it lacks "(not listed)", then Other… with its field for a CLI
  // that takes a name typed in) and effort, with ids plan-<key>-cli, -model, -other and -effort; a seat that cannot
  // start says why.
  function seatEl(h, ctx, dr, key, name, at = { holder: dr, prop: key, role: key }) {
    const role = roleOf(at.role), box = h('div', 'plan-seat'), pm = planModels(), { holder, prop } = at;
    box.append(h('strong', 'plan-seat-name', name));
    if (!seatFor(holder, prop, at.role)) { box.append(h('span', 'board-from', 'The build machine names no models yet.')); return box; }
    const seat = holder[prop], ro = CT().planRoster(role, seat, pm), on = seat.cli && ro.clis.includes(seat.cli);
    const move = (change) => { holder[prop] = CT().planSeatMove(role, holder[prop], change, pm); dr.armed = null; dr.note = null; paint(); };
    const cli = select(h, `plan-${key}-cli`, `${name} CLI`, [['', 'Pick a CLI']].concat(ro.clis.map((c) => [c, c]),
      seat.cli && !on ? [[seat.cli, `${seat.cli} (not installed)`]] : []), seat.cli);
    cli.addEventListener('change', () => move({ cli: cli.value }));
    const model = select(h, `plan-${key}-model`, `${name} model`, [['', 'Pick a model']].concat(ro.models.map((m) => [m, m]),
      ro.unlisted ? [[seat.model, `${seat.model} (not listed)`]] : [], on && ro.typed ? [[OTHER, 'Other…']] : []), ro.other ? OTHER : seat.model);
    model.disabled = !seat.cli;
    model.addEventListener('change', () => move(model.value === OTHER ? { other: true, model: '' } : { other: false, model: model.value }));
    box.append(cli, model);
    if (ro.other) {
      const f = h('input', 'field plan-seat-other');
      f.type = 'text'; f.id = `plan-${key}-other`; f.value = seat.model; f.placeholder = `a ${seat.cli} model`;
      f.setAttribute('aria-label', `${name} model, not listed`);
      f.addEventListener('input', () => { holder[prop] = Object.assign({}, holder[prop], { model: f.value }); edited(); });
      f.addEventListener('change', () => move({}));
      box.append(f);
    }
    const effort = select(h, `plan-${key}-effort`, `${name} effort`, ro.efforts.length ? ro.efforts.map((e) => [e, e]) : [['', 'No effort']], seat.effort);
    effort.disabled = !ro.efforts.length;
    effort.addEventListener('change', () => move({ effort: effort.value }));
    box.append(effort);
    if (ro.cannot) box.append(ctx.chip(`Cannot start: ${ro.cannot}`, 'bad'));
    return box;
  }
  function startEl(h, ctx, dr) {
    const card = h('section', 'plan-stage plan-start'), srcs = h('div', 'plan-sources');
    const src = CT().PLAN_SOURCES.find(([k]) => k === dr.source) || CT().PLAN_SOURCES[0];
    card.dataset.stage = '1';
    card.append(h('h3', 'board-head', '1. Start plan'), h('p', 'board-from', 'Write what to build, or name a record to plan from. Start plan makes a new plan; Resume plan below runs a saved one again.'));
    srcs.setAttribute('role', 'group'); srcs.setAttribute('aria-label', 'Starting source');
    CT().PLAN_SOURCES.forEach(([k, label]) => {
      // A new source starts with no record: the last source's (an issue number) is no report or note.
      const b = button(h, label, 'btn plan-source', `plan-src-${k}`, false, () => {
        if (dr.source !== k) dr.record = '';
        dr.source = k; dr.armed = null; dr.note = null; paint();
      });
      b.setAttribute('aria-pressed', String(k === src[0]));
      srcs.append(b);
    });
    card.append(h('span', 'plan-label', 'Starting source'), srcs);
    if (src[2]) {
      const lab = h('label', 'plan-label', src[1]), f = h('input', 'field plan-record');
      lab.htmlFor = 'plan-record'; f.id = 'plan-record'; f.type = 'text'; f.value = dr.record; f.placeholder = src[2];
      f.addEventListener('input', () => { dr.record = f.value; edited(); });
      card.append(lab, f);
    }
    const lab = h('label', 'plan-label', 'Brief (needed to start)'), brief = h('textarea', 'field plan-brief');
    lab.htmlFor = 'plan-brief'; brief.id = 'plan-brief'; brief.rows = 4; brief.maxLength = 20000; brief.value = dr.brief;
    brief.placeholder = 'What the plan is for';
    brief.addEventListener('input', () => { dr.brief = brief.value; edited(); });
    const seats = h('div', 'plan-seats');
    SEATS.forEach(([key, name]) => seats.append(seatEl(h, ctx, dr, key, name)));
    const foot = h('div', 'plan-start-foot');
    foot.append(h('span', 'board-from', 'The Planner seat runs the plan. The Reviewer and Judge seats are kept for Review plan.'),
      button(h, 'Start plan', 'btn btn-primary', 'plan-start', dr.busy, start));
    card.append(lab, brief, seats, foot);
    return card;
  }
  // Start plan: a blank brief or an unnamed record is refused in the bar; else the new plan is armed.
  function start() {
    const { repo } = view, dr = draftOf(repo), got = CT().planStartBody(dr, roleOf('planner'), planModels()), list = readOf(repo).list;
    if (got.error) { dr.armed = null; dr.note = { word: 'not started', tone: 'bad', text: got.error }; paint(); return; }
    const b = got.body;
    arm({ act: 'start', id: null, rev: CT().planRevOf(list, null), words: revWords(list, null), label: `Start a new plan on ${b.cli} · ${b.model} · ${b.effort}`, body: b });
  }
  // The saved plans, each with Resume plan while its last turn has no answer (none once it answered, or while it runs):
  // a resume runs that turn again, with no new plan.
  function resumeEl(h, ctx, dr, r) {
    const sec = h('section', 'plan-stage plan-resume'), list = plansIn(r);
    sec.append(h('h3', 'board-head', 'Saved plans'));
    if (!list.length) sec.append(h('p', 'board-from', Array.isArray(r.list) ? 'No saved plan yet.' : r.failed ? 'The Board could not read the plans.' : 'Reading the plans'));
    list.forEach((p) => {
      const row = h('div', 'plan-resume-row');
      row.append(h('strong', null, `Plan ${p.id}`), ctx.chip(`rev ${p.planRev}`, 'info'), ctx.chip(typeof p.state === 'string' && p.state ? p.state : 'saved', p.state === 'running' ? 'info' : null));
      if (CT().planResumable(p)) row.append(button(h, 'Resume plan', 'btn', `plan-resume-${p.id}`, dr.busy, () => armOn('resume', p, r.list, `Resume plan ${p.id}`)));
      sec.append(row);
    });
    return sec;
  }
  function work(h, ctx, st, plan, r) {
    const s = st.stages[st.at - 1], next = st.stages[st.at], dr = draftOf(view.repo);
    const foot = h('div', 'onboard-foot plan-foot'), right = h('div', 'onboard-work');
    let body;
    if (s.n === 1) body = [startEl(h, ctx, dr), resumeEl(h, ctx, dr, r)];
    else if (s.n === 2) {
      body = [window.PLAN_DEC.el(h, ctx, { plan, dr, busy: dr.busy, run: (name) => run(name, false), pick: decide, custom: customize, send: sendChoices,
        go: (id) => { window.PLAN_DEC.stateOf(dr, plan.id).active = id; paint(); } })];
    } else if (s.n === 3) {
      body = [window.PLAN_MOCKUP.el(h, ctx, { plan, repo: view.repo, dr, busy: dr.busy, paint: () => redraw(view.repo), iterate: pinsTurn })];
    } else if (s.n === 4) {
      body = [window.PLAN_REVIEW.el(h, ctx, { plan, dr, busy: dr.busy, seat: seatFor,
        seatEl: (hh, c, key, name, holder, prop, role) => seatEl(hh, c, dr, key, name, { holder, prop, role }),
        paint: () => redraw(view.repo), review: (b, label) => armNewest('review', b, label), send: sendDispositions, decision: toDecision, pin: toPin })];
    } else {
      const card = h('section', 'plan-stage');
      card.dataset.stage = String(s.n);
      card.append(h('h3', 'board-head', `${s.n}. ${s.name}`), h('p', 'board-from', s.line),
        h('p', null, s.done ? 'Its artifact is saved.' : 'Its artifact is not saved yet.'));
      body = [card];
    }
    foot.append(button(h, 'Previous stage', 'btn', 'plan-prev', st.at === 1, () => pick(st.at - 1)),
      h('span', 'board-from', `Stage ${st.at} of ${st.stages.length} · Progress comes from saved artifacts, not clicks`),
      button(h, 'Next stage', 'btn btn-primary', 'plan-next', !next || !next.open, () => pick(st.at + 1)));
    right.append(head(h, ctx, plan, r), bar(h, ctx, dr, r), ...body, foot, chatEl(h, ctx, dr, plan));
    return right;
  }
  // The chat console of every stage, on the plan's planner seat (with no plan yet, the Planner seat of Start plan).
  function chatEl(h, ctx, dr, plan) {
    const s = plan || dr.planner || {}, seat = [s.cli, s.model, s.effort].filter((x) => typeof x === 'string' && x).join(' · ');
    return window.PLAN_CHAT.el(h, ctx, { title: plan ? `plan ${plan.id}` : 'no plan yet', seat, chat: dr.chat, line: dr.line, busy: dr.busy,
      send: chatSend, stop: () => run('stop', true), typed: (v) => { dr.line = v; } });
  }
  // The stepper drawn again from the draft and the plan list: the focus stays on the control it was on. An armed
  // action whose plan has changed its rev since is dropped here, and the bar says so.
  function paint() {
    const { el, ctx, repo } = view, h = ctx.h, dr = draftOf(repo), r = readOf(repo), plan = planOf(r.list);
    if (dr.armed && !CT().planArmedLive(dr.armed, r.list)) {
      dr.note = { word: 'not armed', tone: 'warn', text: `The plan changed since you armed "${dr.armed.label}" (now ${revWords(r.list, dr.armed.id)}). Arm it again.` };
      dr.armed = null;
    }
    const st = stagesOf(repo, dr.stage);
    dr.stage = st.at;
    const was = el.contains(document.activeElement) && document.activeElement.id ? document.activeElement.id : null;
    const studio = h('div', 'onboard-studio plan-studio');
    studio.dataset.repo = repo;
    studio.append(rail(h, st), work(h, ctx, st, plan, r));
    el.replaceChildren(studio);
    const log = document.getElementById('plan-chat-log');
    if (log) log.scrollTop = log.scrollHeight;
    if (was && document.getElementById(was)) ctx.focusQuiet(document.getElementById(was));
  }
  // A draw, of a new Rules part or of the same one again (same: a snapshot that changed nothing, or the tab opened
  // again): the plan list is read again when it is READ_MS old, and the stepper drawn when it is not drawn for that
  // project yet.
  function show(el, data, ctx) {
    const d = ctx.project(data), repo = d && typeof d.repo === 'string' ? d.repo : '';
    if (!CT() || !repo) return;
    view = { el, ctx, repo, d };
    load(repo);
    if (!shows(el, repo)) paint();
  }
  window.DASH_APP.panel({
    id: 'plan',
    title: 'Plan',
    size: 'full',
    widths: ['full'],
    tab: 'plan',
    // The Rules part holds every project on the host ({repo, repos, others}), so the project steered is the one in
    // view (ctx.project).
    part: 'rules',
    rows: 'all',
    isEmpty: () => false,
    empty(el) { el.replaceChildren(); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    render: show,
    same: show,
  });
})();
