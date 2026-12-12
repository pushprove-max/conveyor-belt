// SPDX-License-Identifier: Apache-2.0
// The Plan tab's page, the Board's destination 4 (parts/ct-shell-rules.js DESTS): the planner's Guided Stepper, its 5
// stages (CT_SHELL.PLAN_STAGES) as one row of stage buttons across the top (parts/plan-stepper.js) and the stage in view under
// it, with Previous and Next. A stage is done when the plan has saved its artifact, and is open only when each stage before it
// is done (CT_SHELL.planStages): a click never marks one done. The plans are the project's, from GET api/plans?repo=
// (`conveyor.sh plan list`, dashboard_server_plans.py); the plan in view is the one opened with Resume plan in Saved
// plans or just started (none until a list read holds it), else the newest (CT_SHELL.planInView). It holds one project at a time (no `projects`: the steering bar picks
// it), and each project keeps its own draft (the stage and plan in view, and stage 1's source, record, brief, seats
// and armed action) while another is steered. It is drawn from the Rules part, as
// parts/heals-page.js is from the Declined part, and is no entry of the panel list (panels/index.js), which names the
// server's parts: this file registers it as it loads. Its tab asks for the steered project's Rules part, and waits for
// it (app-tabs.js PART_TABS). CT_SHELL is read at each draw, as index.html loads parts/ct-shell-rules.js after
// panels/index.js.
// Stage 1, Start plan: a source card (CT_SHELL.PLAN_SOURCES, with the count of its records: planSourceBadge) with its
// list of records (CT_SHELL.planRecords: the Rules part's open issues and research reports, the Health part's Foreman
// notes, read with reads), whose pick fills the brief, the brief, the Planner seat, the Judge seat with its Enabled box
// and the reviewer rows (the one seat state Review plan shows too: PLAN_REVIEW.seatsOf), each seat from its Rules
// role's CLIs and efforts and the models a plan runs (CT_SHELL.planRoster, the Rules part's planModels), and the budget
// cap, drawn by parts/plan-start.js; Start plan (POST api/plans, a new plan, then stage 2 once the list holds it).
// Recent saved plans has Resume plan for each plan, which opens it in the stepper and sends nothing, and Run turn again
// (POST api/plans/<id>/resume) of each one whose last turn has no answer (CT_SHELL.planResumable). The bar above the
// stage has Stop run (POST api/plans/<id>/stop, with the run it names) for each running plan. Each of the three that
// send arms the bar first, bound to the plan's planRev (CT_SHELL.planArmedLive): Confirm and run reads the plan list
// again, and sends it only while that rev holds there; a stop or a run again sends that planRev too, which the host
// checks (`plan stop|resume --rev`), so a run started after that read is not the one acted on.
// Stage 2, Decisions, is parts/plan-decisions.js's, stage 3, Mockup lab, parts/plan-mockup.js's, stage 4, Review
// plan, parts/plan-review.js's (each reviewer's seat its own, the Judge's Start plan's): its Review plan arms `plan
// review` (POST api/plans/<id>/review, after a draft of the batch, POST api/plans/<id>/draft, that ends done when
// the batch is not fresh), and each disposition is recorded at its click with `plan decide` (POST
// api/plans/<id>/decide), and stage 5, File held issues, parts/plan-file.js's: File, from its button or /file, is
// armed only while its gate holds. Each stage has the chat console of parts/plan-chat.js below it:
// its commands and the page's buttons go through one dispatcher (run()), so a command arms the same confirmation as
// its button. Other text is a planner turn (POST api/plans/<id>/step) sent at once, whose answer is read into the
// chat as it is written (GET api/plans/<id>/log), with Stop. A plan's chat starts with its saved talk (GET
// api/plans/<id>/talk). While Plan is in view, the page reads the plan list again on a timer of its own (tick()), and
// follows a run that the list says is live (followLive()).
// Every text is set by textContent or .value.
(() => {
  'use strict';
  const READ_MS = 30000;  // a project's plan list is read again on a draw at most this often
  const FAST_MS = 5000, SLOW_MS = 30000;  // the page's own timer reads it this often while something runs (CT_SHELL.planBusy), else
  const LOG_MS = 2000;  // a planner turn's log is read again this often while it has no end
  // repo -> the project's own draft: {stage (while wait is set, the stage to open once the list holds that plan), open,
  // wait (the id a start returned, until a list read holds it: CT_SHELL.planInView), source, record, brief, cap (the
  // budget cap typed), planner, judge (the Judge's seat), seats (the reviewer rows and the Judge's on/off, one state for
  // stages 1 and 4: PLAN_REVIEW.seatsOf), armed, note, busy,
  // chat (the chat log, each line with the id of its plan), lines (by plan id, '' with no plan: the chat text typed and
  // not sent), live (the turn whose answer is read now), then (by plan id, {run, a}: the action a sent when that run
  // ends done: send(), readLog()), dec (stage 2's, by plan: parts/plan-decisions.js stateOf), rev
  // (stage 4's, by plan: parts/plan-review.js stateOf)}
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  let view = null;  // {el, ctx, repo, d, recs}: the page as drawn last, d the project's Rules part, recs its record menu's list in JSON
  const CT = () => window.CT_SHELL;
  const OTHER = '*other';  // the model menu's Other…: a name it does not list, typed in (no model starts with *)
  const SEATS = [['planner', 'Planner', 'builder'], ['reviewer', 'Reviewer', 'reviewer'], ['judge', 'Judge', 'judge']];  // [seat, name, its Rules role]
  // talk (by plan id, its saved talk as last read: readTalk()) is the draft's too, as are cursor (by plan id, where its
  // log was last read), shared and ran (by plan id, the run last followed: follow()), and unread (by plan id, true for
  // each plan whose list read after a pick failed, till a read succeeds: decide()), and the chat's chatMin, sent and
  // hist (chatEl()).
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { stage: 1, open: null, wait: null, source: 'prompt', record: '', brief: '', cap: '', planner: null, judge: null, armed: null, note: null, busy: false, unread: {}, chat: [], lines: {}, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
  const planOf = (repo) => CT().planInView(readOf(repo).list, draftOf(repo).open, draftOf(repo).wait);  // the plan the stepper shows
  const idOf = (plan) => (plan ? plan.id : null);
  // The chat lines of plan (null: those said with no plan): a plan opened shows its own talk, never another plan's:
  // its saved talk (readTalk()) and the lines this page said for it, in run order (CT_SHELL.planChat).
  const chatOf = (dr, plan) => CT().planChat(plan && dr.talk[plan.id] ? dr.talk[plan.id].messages : null, dr.chat.filter((m) => m.plan === idOf(plan)), idOf(plan), plan ? seatWords(plan) : '');
  const seatWords = (s) => [s.cli, s.model, s.effort].filter((x) => typeof x === 'string' && x).join(' · ');  // a seat or plan's, in words
  const lineKey = (plan) => idOf(plan) || '';  // the key of plan's unsent chat text in the draft's lines
  const stagesOf = (repo, want) => CT().planStages(window.PLAN_MOCKUP.savedOf(planOf(repo)), want);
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
  // fn run now, or once a mouse press held now ends (after its click), so a draw never replaces the control the press
  // went down on: a field left by that press fires its change between mouse down and mouse up.
  const afterPress = (() => {
    const later = [];
    let held = false;
    document.addEventListener('mousedown', () => { held = true; }, true);
    document.addEventListener('mouseup', () => {
      held = false;
      if (later.length) setTimeout(() => later.splice(0).forEach((fn) => fn()));
    }, true);
    return (fn) => (held ? later.push(fn) : fn());
  })();
  // Project repo's plan list read now into its read: a promise that ends once it is kept, or its failure is.
  function readNow(repo) {
    const r = readOf(repo), began = window.PLAN_MOCKUP.mark();  // the Mockup lab holds its pins to the order reads began (listRead)
    return window.fetch(`api/plans?repo=${encodeURIComponent(repo)}`)  // the server answers with Cache-Control: no-store
      .then((res) => (res.ok ? res.json() : res.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${res.status}`)))))
      .then((list) => {
        r.list = window.PLAN_MOCKUP.listRead(Array.isArray(list) ? list : [], began); r.failed = null;
        const dr = draftOf(repo);
        dr.unread = {};  // the list holds each pick sent before this read (decide())
        if (dr.wait && r.list.some((x) => x && x.id === dr.wait)) dr.wait = null;  // the started plan is read: no more wait
      }, (e) => { r.failed = (e && e.message) || String(e); })
      .finally(() => { r.at = Date.now(); });
  }
  // The project's plan list, read when it has none or is READ_MS old; the page is drawn again once it comes, if it
  // still shows that project's stepper, a run live in it is followed (followLive()), and the page's timer is set again
  // from the list read (tick()). A read asked for again while one runs (after a start) runs once it ends.
  function load(repo) {
    const r = readOf(repo);
    if (r.busy) return;
    if ((r.at && Date.now() - r.at < READ_MS) || typeof window.fetch !== 'function') return;
    r.busy = true;
    readNow(repo).finally(() => {
      r.busy = false;
      if (r.again) { r.again = false; r.at = 0; load(repo); } else (r.waits || []).splice(0).forEach((fn) => fn());
      followLive(repo);
      redraw(repo);
      if (!r.busy) tick();
    });
  }
  // ---- the page's own timer: the plan list read again while Plan is in view ----
  // Plan is in view: its page is on the Board, the shell shows the Plan destination (or no shell names one), and the
  // document is visible.
  const inView = () => {
    const dest = document.documentElement.dataset.ctDest;
    return Boolean(view && view.el.isConnected && !document.hidden && !(dest && dest !== 'plan'));
  };
  let gen = 0, timer = null, ticking = false;  // gen: each set or stop of the timer; a timer of an older one does nothing
  function halt() {
    gen += 1; ticking = false;
    if (timer !== null) window.clearTimeout(timer);
    timer = null;
  }
  // The timer set again: the list of the project in view read FAST_MS after the last read ended while something of it
  // runs (a plan, a review round or a filing: CT_SHELL.planBusy), else SLOW_MS after (a project with no plan too). A
  // read in flight is not started again: its end sets the timer (load()). Out of view, the timer stops.
  function tick() {
    halt();
    if (!inView() || typeof window.fetch !== 'function') return;
    const g = gen, { repo } = view, r = readOf(repo), every = CT().planBusy(r.list) ? FAST_MS : SLOW_MS;
    ticking = true;
    timer = window.setTimeout(() => {
      if (g !== gen) return;
      timer = null;
      if (!inView() || view.repo !== repo || Date.now() - r.at < every) return tick();
      if (!r.busy) { r.at = 0; load(repo); }
    }, Math.max(0, every - (Date.now() - r.at)));
  }
  // Plan left, or the document hidden: the timer stops. Plan in view again: one read now, whose end sets the timer.
  function seenAgain() {
    if (!inView()) return halt();
    if (ticking) return;
    const r = readOf(view.repo);
    if (!r.busy) { r.at = 0; load(view.repo); }
  }
  document.addEventListener('visibilitychange', seenAgain);
  if (typeof window.MutationObserver === 'function') new window.MutationObserver(seenAgain).observe(document.documentElement, { attributes: true, attributeFilter: ['data-ct-dest'] });
  // The plan list read now, not at its next READ_MS: after a start, a resume, a stop or a pick. A promise that ends
  // once a read started after this call ends (a read in flight now may hold the list from before), or at once with no
  // fetch.
  function reread(repo) {
    const r = readOf(repo);
    return new Promise((done) => {
      if (!r.busy && typeof window.fetch !== 'function') return done();
      (r.waits = r.waits || []).push(done);
      if (r.busy) { r.again = true; return; }
      r.at = 0; load(repo);
    });
  }
  // Stage n picked (a stage button, Previous or Next): kept only when it is open (planStages cuts it).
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
  // The line under the planner of a plan whose newest run's start event has sharedAccount: that run spends the cards'
  // Claude account, as the host has no other. Of a live run's start event read (readLog(), kept with its run) and the
  // plan list's sharedAccount (lib/planrun.sh planshared(), of the list's run), the newer run says it: the line stays
  // after a reload, and the event of a run that ended says nothing of a run started since.
  const sharedEl = (h, dr, plan) => {
    if (!plan) return [];
    const ev = dr.shared && Object.prototype.hasOwnProperty.call(dr.shared, plan.id) ? dr.shared[plan.id] : null;
    const on = ev && ev.run >= (Number.isInteger(plan.run) ? plan.run : 0) ? ev.on : plan.sharedAccount === true;
    return on ? [h('p', 'board-from plan-shared', 'This plan spends the same Claude usage limit as the cards.')] : [];
  };
  // ---- the one bar of the page: the armed action's confirmation, Stop run of each running plan, and the last answer ----
  const plansIn = (r) => (Array.isArray(r.list) ? r.list.filter((p) => p && typeof p === 'object' && typeof p.id === 'string') : []);
  // The plan an action is armed on, in words: a resume's or a stop's own plan, a start's newest plan.
  function revWords(list, id) {
    const p = (Array.isArray(list) ? list : []).find((x) => x && typeof x === 'object' && (id ? x.id === id : true));
    return p ? `plan ${p.id} at rev ${p.planRev}` : 'no plan yet';
  }
  // Action act ('resume' or 'stop') of the saved plan p armed, bound to p's planRev in list. The rev goes in the body,
  // and the host refuses the act once the plan is at another one, so a run started after Confirm and run's last read is
  // not stopped or run again. A stop sends the run it names too (body {run}): the engine refuses it when another run of
  // the plan lives by then; a stop of a review round names that round (body {round}), refused when a newer one runs.
  const armOn = (act, p, list, label, body = {}) => arm({ act, id: p.id, rev: CT().planRevOf(list, p.id), words: revWords(list, p.id), label, body: { ...body, rev: p.planRev } });
  function bar(h, ctx, dr, r) {
    const box = h('div', 'plan-bar');
    box.id = 'plan-bar';
    if (dr.armed) {
      const row = h('div', 'plan-bar-row plan-bar-confirm');
      row.append(h('strong', null, `Confirm (${dr.armed.words}):`), h('span', 'plan-bar-what', dr.armed.label),
        button(h, 'Confirm and run', 'btn btn-primary', 'plan-confirm', dr.busy, confirm), button(h, 'Cancel', 'btn btn-quiet', 'plan-cancel', false, disarm));
      box.append(row);
    }
    plansIn(r).forEach((p) => CT().planStops(p).forEach((s) => {
      const row = h('div', 'plan-bar-row plan-bar-run');
      row.append(ctx.chip('running', 'info'), h('span', 'plan-bar-what', `Plan ${p.id}, ${s.what}, is running.`),
        button(h, s.word, 'btn', s.id, dr.busy, () => armOn('stop', p, r.list, `Stop plan ${p.id}, ${s.what}`, s.body)));
      box.append(row);
    }));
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
  // What the bar says of a launch the server took (start, resume, step, mockup, draft: each a run of the planner), and its word.
  const SAID = { start: 'Started', resume: 'Resumed', step: 'Sent a turn to', mockup: 'Asked for the mockup of', draft: 'Started the draft of the issues of' };
  const WORD = { stop: 'stopped', file: 'filed', step: 'sent', mockup: 'sent' };
  // Action a ({act: start, resume, step, mockup, draft, stop, file or review; id, the plan's (none for a start); body;
  // chat, true for a chat turn, whose answer is told in the chat and not the bar}) sent to the server for project repo. A
  // start that the server takes clears the brief and the record it sent (the next plan starts from a fresh draft), and opens the
  // plan it started, so the stepper shows the new plan. A launch's answer is read into the chat (follow()); a review's,
  // the host's line of its round, goes to the bar. A review armed with draft (armReview()) sends the draft route on
  // that planRev first, and the review (a.then) waits in dr.then, under the plan's id, for the end of the draft's run
  // (readLog()).
  function send(repo, a) {
    if (a.act === 'review' && Number.isInteger(a.draft)) return send(repo, { act: 'draft', id: a.id, body: { rev: a.draft }, then: { act: 'review', id: a.id, body: a.body } });
    const { ctx } = view, dr = draftOf(repo);
    const path = a.act === 'start' ? 'api/plans' : `api/plans/${encodeURIComponent(a.id)}/${a.act}`;
    const tell = (word, tone, text) => { if (a.chat) say(repo, tone === 'bad' ? 'error' : 'system', text, a.id || null); else dr.note = { word, tone, text }; };
    const sent = { brief: dr.brief, record: dr.record };  // what a start sends: openTaken() clears only that
    dr.busy = true; dr.note = null;
    redraw(repo);
    ctx.post(path, Object.assign({ repo }, a.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, status: res.status, t: String(t || '').trim() })))
      .then(({ ok, status, t }) => {
        if (!ok) { unsent(dr, a); tell('refused', 'bad', t || `The server answered ${status}.`); return; }
        let j;
        try { j = JSON.parse(t); } catch { j = null; }
        openTaken(dr, a.act, j, sent);
        const run = j && typeof j.plan === 'string' && Number.isInteger(j.run) && SAID[a.act];
        if (run && a.you) a.you.run = j.run;  // the line typed is the prompt of this run (CT_SHELL.planChat)
        if (run && a.reseat && dr.reseat[a.id] === a.reseat) delete dr.reseat[a.id];  // the plan keeps the seat now
        if (run && a.then) (dr.then = dr.then || {})[j.plan] = { run: j.run, a: a.then };
        if (run) follow(repo, j.plan, j.run);
        if (!a.chat) dr.note = { word: WORD[a.act] || 'started', tone: 'ok', text: run ? `${SAID[a.act]} plan ${j.plan}, run ${j.run}.` : t || 'Done.' };
      }, (e) => { unsent(dr, a); tell('not sent', 'bad', `The Board could not reach the server: ${(e && e.message) || e}`); })
      .finally(() => {
        dr.busy = false;
        reread(repo);
        redraw(repo);
      });
  }
  // The plan the stepper opens after the server took act, from its answer j (null when not JSON). A start clears the
  // brief and record it sent (sent), and keeps them when they were changed since (CT_SHELL.planStartLeft).
  function openTaken(dr, act, j, sent) {
    const id = j && typeof j.plan === 'string' ? j.plan : null;
    // The stepper goes to the plan the start made, by the id the server returned: the list's newest can be another
    // plan, as two plans started in one second tie on created.
    // Until a list read holds it (dr.wait), the stepper shows no plan, not the list's newest, an older one. The page
    // then opens stage 2, Decisions (the mockup's M1889-1895), which paint() keeps asked for while it waits.
    if (act === 'start') { Object.assign(dr, CT().planStartLeft(dr, sent)); dr.open = id; dr.wait = dr.open; dr.stage = 2; }
    // Run turn again opens the plan it runs, so its answer and its Stop show in that plan's chat (chatOf()).
    else if (act === 'resume' && id) dr.open = id;
  }
  // ---- the one dispatcher of the page's actions: a button and its chat command arm the same confirmation ----
  // Each action on the plan in view: the route Confirm and run sends (act, dashboard_server_plans.py), a planner turn's
  // message, and the bar's words. A review is not one of them: /review arms what stage 4's Review plan arms
  // (PLAN_REVIEW.armOf, parts/plan-review.js), on the same seats. A mockup is a planner turn whose answer the engine
  // saves as the plan's mockup (`plan mockup`).
  const ACTS = {
    more: { act: 'step', label: (p, d) => `Ask the planner for 2 more options of ${d.id}`, message: (p, d) => `Give 2 more options for decision ${d.id}: ${d.title}.` },
    mockup: { act: 'mockup', label: (p) => `Ask the planner of plan ${p.id} for its mockup, saved as the plan's mockup`,
      message: () => 'Write the mockup of the plan from its decisions as they are now: one HTML page, with nothing before or after it. Your answer is saved as the plan\'s mockup.' },
    file: { act: 'file', label: (p) => `File the held issues of plan ${p.id}` },
  };
  // Line text of role (you, planner, system or error) added to project repo's chat, as a line of plan id (by default
  // the plan in view; null with none): the console shows only the lines of the plan in view (chatOf()). The line goes
  // after the last run of the plan the page knows (at: the plan list's, its saved talk's or a page line's run). The line
  // added is returned.
  function say(repo, role, text, id = idOf(planOf(repo))) {
    const dr = draftOf(repo), p = plansIn(readOf(repo)).find((x) => x.id === id), saved = id && dr.talk[id] && Array.isArray(dr.talk[id].messages) ? dr.talk[id].messages : [];
    const at = Math.max(0, ...[p && p.run, ...saved.map((m) => m && m.run), ...dr.chat.filter((m) => m.plan === id).map((m) => m.run)].filter(Number.isInteger));
    const m = { role, actor: role === 'you' ? 'you' : 'conveyor plan', text, live: false, plan: id, at, time: new Date().toISOString() };
    dr.chat.push(m);
    return m;
  }
  // Action name (more, review, mockup, file or stop) of the plan in view armed in the bar, bound to its planRev; why it
  // cannot be armed goes to the chat for a chat command (chat), else to the bar. Like every action here, a stop is of
  // the plan in view and never of another plan, whose answer the chat may still follow: its run is CT_SHELL.planStopRun's.
  // The stop names that run, or with none its review round that runs (CT_SHELL.planStopRound), so the host refuses it
  // when a newer one of the plan has started since (`plan stop`). A review is armed only while Review plan is open (stage 4, CT_SHELL.planStages), as its button is.
  function run(name, chat) {
    const { repo } = view, dr = draftOf(repo), r = readOf(repo), p = planOf(repo), D = window.PLAN_DEC;
    const fail = (text) => { if (chat) say(repo, 'error', text); else dr.note = { word: 'not armed', tone: 'bad', text }; paint(); };
    if (!p) return fail('Start or resume a plan first: there is no plan to run it on.');
    if (name === 'stop') {
      const n = CT().planStopRun(dr.live, p), k = n === null ? CT().planStopRound(p) : null;  // with no run, its round that runs
      return n === null && k === null ? fail(`No run of plan ${p.id} is running.`) : armOn('stop', p, r.list, `Stop plan ${p.id}, ${n === null ? `review round ${k}` : `run ${n}`}`, n === null ? { round: k } : CT().planStopOf(n));
    }
    if (name === 'review') {
      const st = stagesOf(repo, 4), shut = st.at !== 4 && st.stages.find((s) => s.n < 4 && !s.done);
      if (shut) return fail(`Review plan is locked: ${shut.name} is not done yet.`);
      const x = window.PLAN_REVIEW.armOf({ plan: p, dr, seat: seatFor });
      return x.cannot ? fail(x.cannot) : armReview(x);
    }
    const spec = ACTS[name], d = name === 'more' ? D.activeOf(D.stateOf(dr, p.id), D.decisionsOf(p).list) : null;
    if (name === 'more' && !d) return fail('The plan has no decision to give more options for.');
    const g = name === 'file' ? window.PLAN_FILE.gate(p, window.PLAN_FILE.stateOf(dr, p.id)) : null;
    if (g && !g.ok) return fail(`Not armed: ${g.why}`);
    const body = spec.message ? { message: spec.message(p, d) } : { rev: p.planRev };  // File's: `plan file --rev`, the rev armed
    return arm({ act: spec.act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label: spec.label(p, d), body });
  }
  // Text sent to the planner of the plan in view as a turn, at once (no confirmation): its answer comes into the chat.
  // you: the chat's line of it, which becomes the run's prompt once the server names the run; back: {k, line}, the
  // field it was typed in and its text (unsent()). The turn runs on the seat /model gave this plan (dr.reseat, chatSend()),
  // which the plan then keeps (`plan step --cli`), else on the plan's own.
  function turn(text, you, back) {
    const { repo } = view, dr = draftOf(repo), p = planOf(repo), why = turnCannot(p, dr);
    if (why) { say(repo, 'error', why); return paint(); }
    const s = dr.reseat[p.id], body = s ? { message: text, seat: { cli: s.cli, model: s.model, effort: s.effort } } : { message: text };
    send(repo, { act: 'step', id: p.id, body, chat: true, you, back, reseat: s });
  }
  // A chat turn (a) the server refused, or never got, is not sent: its line leaves the chat, and its text goes back to
  // the field it was typed in, before a line of what was typed there since (bug: a turn the host refused, as one after
  // a turn with no answer, left the field cleared and the line drawn as sent; or was lost when the field had new text).
  function unsent(dr, a) {
    const i = a.you ? dr.chat.indexOf(a.you) : -1;
    if (i >= 0) dr.chat.splice(i, 1);
    if (a.back) dr.lines[a.back.k] = window.PLAN_CHAT.unsentLine(dr.lines[a.back.k] || '', a.back.line);
  }
  // Why a planner turn cannot be sent to plan p now (draft dr), else null.
  const turnCannot = (p, dr) => (!p ? 'Start or resume a plan first: a question goes to its planner.'
    : dr.live ? 'The planner is still writing its answer: wait for it, or stop it.' : null);
  // A line typed in the chat (typed: the line field's, which it clears), or a quick command (which keeps the text typed
  // and not sent), done (parts/plan-chat.js parse()). An option picks it on the decision in view, as a click of its
  // card; /model sets the Planner seat that Start plan runs on, and the next turn of the plan in view (turn()). A turn
  // the host refuses goes back to the field (unsent()). A turn that cannot be sent (turnCannot()) keeps the
  // line typed and adds no line of yours (bug: the line went from the field to the chat, and was never sent).
  function chatSend(line, typed) {
    const { repo } = view, dr = draftOf(repo), got = window.PLAN_CHAT.parse(line, roleOf('planner'), planModels());
    if (got.kind === 'none') return;
    const no = got.kind === 'turn' ? turnCannot(planOf(repo), dr) : null;
    if (no) { say(repo, 'error', no); paint(); view.ctx.focusQuiet(document.getElementById('plan-chat-input')); return; }
    const k = lineKey(planOf(repo));
    if (typed) dr.lines[k] = '';
    window.PLAN_CHAT.sentLine(dr, k, line, typed);  // the input's history, and each plan's walk through it
    const you = say(repo, 'you', line.trim());
    if (got.kind === 'act') run(got.act, true);
    else if (got.kind === 'turn') turn(got.text, you, typed ? { k, line } : null);
    else if (got.kind === 'option') option(got.id);
    else if (got.kind === 'decide') chatDecide(got);
    else {
      if (got.kind === 'help') say(repo, 'system', window.PLAN_CHAT.HELP);
      else if (got.kind === 'error') say(repo, 'error', got.text);
      else {
        const p = planOf(repo);
        dr.planner = got.seat; dr.armed = null;
        if (p) dr.reseat[p.id] = got.seat;  // the next turn of the plan in view runs on it (turn())
        say(repo, 'system', `The Planner seat is now ${got.seat.cli} · ${got.seat.model} · ${got.seat.effort}. ${p ? `The next question you send to plan ${p.id} runs on it, and the plan keeps it. ` : ''}Start plan runs a new plan on it. An armed action is cleared.`);
      }
      paint();
    }
    view.ctx.focusQuiet(document.getElementById('plan-chat-input'));
  }
  // ---- a planner turn's answer, read into the chat as it is written ----
  // Run n of plan id followed: a planner line of the chat, filled from the run's text events (GET
  // api/plans/<id>/log, from the cursor of the plan's last read), read again LOG_MS later until the run's end event,
  // which reads the plan list again (reread()): the state, the stages and a new decision show once it comes.
  // The line is run n's answer, so it gives way to the answer saved once the saved talk has it (CT_SHELL.planChat).
  function follow(repo, id, n) {
    const dr = draftOf(repo), p = plansIn(readOf(repo)).find((x) => x.id === id), seat = p ? seatWords(p) : '';
    if (dr.live) dr.live.m.live = false;
    // Its time is the run's start event's (readLog()), never the time the page began to follow it.
    const ev = dr.shared && dr.shared[id], m = { role: 'planner', actor: seat || 'planner', text: '', live: true, plan: id, run: n, time: ev && ev.run === n ? ev.time : undefined };
    dr.chat.push(m);
    if (!dr.cursor) dr.cursor = {};
    dr.live = { id, run: n, m, cursor: dr.cursor[id] || 0 };
    (dr.ran = dr.ran || {})[id] = n;
    readLog(repo, dr.live);
  }
  // A run live in the plan list and not followed here (the page opened on it, or it was started from the CLI): when the
  // plan in view has the state running, the page follows no log for it, and it has not followed that run before (dr.ran,
  // so a run whose end event was read, while the list still says it runs, is not read again with no end to come), its
  // answer is read into the chat as a turn's is, from the plan's cursor (0 when the page has read none of its log).
  // A log followed for another plan gives way to it; that plan's run is no longer marked as followed, so it is followed
  // again from its cursor when it is back in view. A run with an action that waits for its end (dr.then: a confirmed
  // review after its draft) stays marked: its log is still read to its end (readLog()), so it is not followed twice.
  function followLive(repo) {
    const dr = draftOf(repo), p = planOf(repo);
    if (!p || p.state !== 'running' || !Number.isInteger(p.run) || p.run < 1 || (dr.live && dr.live.id === p.id) || (dr.ran && dr.ran[p.id] === p.run)) return;
    if (dr.live && dr.ran && !waits(dr, dr.live)) delete dr.ran[dr.live.id];
    follow(repo, p.id, p.run);
  }
  // Whether an action waits for the end of the run of live (dr.then, by its plan's id).
  function waits(dr, live) {
    const w = dr.then && dr.then[live.id];
    return Boolean(w && w.run === live.run);
  }
  // The newest start event of mine (the log events of live's run) says whether the plan spends the cards' Claude account
  // (sharedAccount, lib/planrun.sh plango()), kept with its run: sharedEl() says so under the planner. Its time is the
  // time of the live answer. Gives whether the plan was said to spend it before this read.
  function started(dr, live, mine) {
    const start = mine.filter((e) => e.kind === 'start').pop(), time = start && typeof start.time === 'string' ? start.time : undefined;
    if (!dr.shared) dr.shared = {};
    const was = (dr.shared[live.id] || {}).on === true;
    if (start) dr.shared[live.id] = { run: Number.isInteger(start.run) ? start.run : 0, on: start.sharedAccount === true, time };
    if (time) live.m.time = time;
    return was;
  }
  // The end of the run followed (text: why it did not end done; none when it did) sends the action that waits for that
  // run (dr.then, a review after its draft) only when the run ended done; else the chat says that it was not sent.
  // A log that waits so is read on to its end after another log takes dr.live (followLive(), follow()), else the action
  // would never be sent.
  function readLog(repo, live) {
    const dr = draftOf(repo), reading = () => dr.live === live || waits(dr, live), stop = (text) => {
      const next = waits(dr, live) ? dr.then[live.id].a : null;
      if (next) delete dr.then[live.id];
      live.m.live = false;
      if (dr.live === live) dr.live = null;
      if (text) say(repo, 'error', next ? `${text} The review was not sent.` : text, live.id);
      redraw(repo); reread(repo);
      if (next && !text) send(repo, next);
    };
    if (!reading() || typeof window.fetch !== 'function') return;
    window.fetch(`api/plans/${encodeURIComponent(live.id)}/log?repo=${encodeURIComponent(repo)}&cursor=${live.cursor}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (!reading()) return;
        if (!j || !Array.isArray(j.events) || !Number.isInteger(j.cursor) || j.cursor < live.cursor) throw new Error('the server gave no log of the shape the Board reads');
        const mine = j.events.filter((e) => e && typeof e === 'object' && e.run === live.run);
        // The text events joined with nothing between them, as the engine joins them for the talk (planfinish(),
        // lib/planrun.sh): an event can end in the middle of a line.
        const said = mine.filter((e) => e.kind === 'text' && typeof e.text === 'string').map((e) => e.text).join('');
        if (said) live.m.text += said;
        live.cursor = j.cursor; dr.cursor[live.id] = j.cursor;
        const was = started(dr, live, mine);
        const end = mine.find((e) => e.kind === 'end');
        if (end) return stop(end.state === 'done' ? null : `The run ended ${typeof end.state === 'string' ? end.state : 'with no answer'}${typeof end.reason === 'string' && end.reason ? `: ${end.reason}` : ''}.`);
        window.setTimeout(() => readLog(repo, live), j.more ? 0 : LOG_MS);
        if (was !== ((dr.shared[live.id] || {}).on === true)) redraw(repo); else relog(repo);
      })
      .catch((e) => { if (reading()) stop(`The Board could not read the planner's answer: ${(e && e.message) || e}`); });
  }
  // The saved talk of plan (GET api/plans/<id>/talk), asked for when its chat is drawn and the plan record has changed
  // (its planRev or state) since the last good read, and kept as the plan's talk in place of the one read before
  // (chatOf() draws it): a plan resumed after a reload shows what was said, and an answer saved since shows once the
  // plan list has it. Only the newest read of a plan is kept. A read that fails keeps the talk read before and is asked
  // for again at the chat's next draw; its error is said once until a read works.
  function readTalk(repo, plan) {
    const dr = draftOf(repo), at = plan ? `${plan.planRev}|${plan.state}` : '';
    if (!plan || (dr.talk[plan.id] && dr.talk[plan.id].at === at) || typeof window.fetch !== 'function') return;
    const { id } = plan, was = dr.talk[id] || { messages: null, failed: false }, token = { at, messages: was.messages, failed: was.failed };
    dr.talk[id] = token;
    window.fetch(`api/plans/${encodeURIComponent(id)}/talk?repo=${encodeURIComponent(repo)}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (dr.talk[id] !== token) return;
        if (!j || !Array.isArray(j.messages)) throw new Error('the server gave no talk of the shape the Board reads');
        dr.talk[id] = { at, messages: j.messages, failed: false };
        // + More options of this plan's stage 2, and Update mockup of its stage 3, drawn before the talk came, get the
        // cost of its runs in place (of the talk for a plan record with no runUsd: PLAN_DEC.moreUsd).
        const p = view && view.repo === repo ? planOf(repo) : null, more = p && p.id === id ? document.getElementById('plan-more') : null;
        if (more) more.textContent = window.PLAN_DEC.moreText(view.ctx, j.messages, p);
        const send = p && p.id === id ? document.getElementById('plan-pins-send') : null;
        if (send) send.textContent = window.PLAN_MOCKUP.sendText(view.ctx, Number(send.dataset.pins), j.messages, p);
      })
      .catch((e) => {
        if (dr.talk[id] !== token) return;
        dr.talk[id] = { at: null, messages: token.messages, failed: true };
        if (!token.failed) say(repo, 'error', `The Board could not read the saved talk of plan ${id}: ${(e && e.message) || e}`, id);
      })
      .finally(() => relog(repo));
  }
  // The chat's log drawn again in place, at its end: a line typed keeps its caret.
  function relog(repo) {
    const old = view && view.repo === repo ? document.getElementById('plan-chat-log') : null;
    if (!old || !view.el.contains(old)) return;
    const log = window.PLAN_CHAT.logEl(view.ctx.h, view.ctx, chatOf(draftOf(repo), planOf(repo)), () => run('stop', true), chatTo(planOf(repo)));
    log.hidden = old.hidden;  // a minimized chat stays so
    old.replaceWith(log);
    log.scrollTop = log.scrollHeight;
  }
  // ---- stage 2, Decisions (parts/plan-decisions.js) ----
  // The decision id of the plan in view (of plan pid in the plan list, with pid), its state in the draft and the
  // decisions read: null with no plan.
  function decOf(id, pid) {
    const D = window.PLAN_DEC, dr = draftOf(view.repo);
    const p = pid ? plansIn(readOf(view.repo)).find((x) => x.id === pid) || null : planOf(view.repo);
    if (!p) return null;
    const list = D.decisionsOf(p).list;
    return { D, dr, p, list, st: D.stateOf(dr, p.id), d: list.find((x) => x.id === id) || null };
  }
  // Option o of decision id picked (its card's click, Alt+n or Option X): sent to the engine at once as `plan pick` on
  // the planRev shown (POST api/plans/<id>/pick, PLAN_DEC.pickOf()), then the plan list read again. The card shows
  // Chosen from that list alone: the page keeps no pick of its own. A refusal (the host's rev check, a decision with no
  // saved name) is an error line of the chat, and the card does not change. A pick the engine stored marks the review
  // stale, and an action armed on the plan as it was goes. The page stays busy (Send choices off) until a list read
  // started after the pick ends, so a turn never sends the choice from before it; when that read fails, the list may
  // lack the pick (dr.unread[the plan's id] is then true: a pick on another plan keeps it) and Send choices waits for a read that succeeds. When the list shows o
  // chosen already, it is read again first (fresh is then the plan's id): the engine may hold a newer pick, and o is
  // sent to that same plan if it does, never to another plan the read puts in view; a failed read sends nothing.
  function decide(id, o, fresh) {
    const x = decOf(id, fresh);
    if ((!x || !x.d) && fresh) { say(view.repo, 'error', `${id}: Option ${o} was not stored: plan ${fresh} is not in the plan list now.`, fresh); paint(); }
    if (!x || !x.d) return;
    const { repo, ctx } = view, { dr, p, st } = x, got = x.D.pickOf(p, id, o);
    const fail = (why) => { say(repo, 'error', `${id}: Option ${o} was not stored: ${why}`, p.id); };
    const done = () => reread(repo).then(() => {
      const bad = readOf(repo).failed;
      if (bad) dr.unread[p.id] = true;
      dr.busy = false; redraw(repo);
      return bad;
    });
    st.active = id;
    if (got.cannot) fail(got.cannot);
    else if (dr.busy) fail('the Board is still sending an action: wait for its answer, then pick again.');
    if (got.cannot || dr.busy || (got.none && fresh)) return paint();
    dr.busy = true; dr.note = null;
    paint();
    if (got.none) {
      return void done().then((bad) => {
        if (!bad) return decide(id, o, p.id);
        fail(`the Board could not read the plan list again to check it: ${bad}`);
        paint();
      });
    }
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/pick`, Object.assign({ repo }, got.body))
      .then((res) => res.text().then((t) => {
        if (!res.ok) return fail(String(t || '').trim() || `the server answered ${res.status}`);
        st.stale = true; dr.armed = null;
      }), (e) => fail(`the Board could not reach the server: ${(e && e.message) || e}`))
      .finally(done);
  }
  // Option o of the decision in view, from the chat: one it does not have is refused there.
  function option(o) {
    const dr = draftOf(view.repo), p = planOf(view.repo), D = window.PLAN_DEC;
    const d = p ? D.activeOf(D.stateOf(dr, p.id), D.decisionsOf(p).list) : null;
    if (!d) say(view.repo, 'error', 'The plan has no decision to pick an option of.');
    else if (!d.options.some((x) => x.id === o)) say(view.repo, 'error', `${d.id} has no Option ${o}.`);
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
  // Send choices: the choices the plan saved (each pick went to the engine when it was made: decide()) and the changes
  // typed to them, sent to the planner as a turn.
  function sendChoices() {
    const x = decOf(null), said = x ? x.D.choices(x.st, x.list) : '';
    if (!said || x.dr.busy) return;
    if (x.dr.unread[x.p.id]) {
      say(view.repo, 'error', `Choices not sent: the plan list read after the last pick failed (${readOf(view.repo).failed || 'no answer'}), so the choices shown can be old. Wait for the next read of the plan list, then send them again.`, x.p.id);
      return paint();
    }
    say(view.repo, 'you', `Send choices:\n${said}`); turn(`The choices made on the Board:\n${said}`);
  }
  // ---- stage 3, Mockup lab (parts/plan-mockup.js), and stage 4, Review plan (parts/plan-review.js) ----
  // Action act with body, armed in the bar with label on the planRev of the plan in view; more: other keys of the action.
  function armNewest(act, body, label, more = {}) {
    const r = readOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    arm({ ...more, act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label, body });
  }
  // Review plan x (PLAN_REVIEW.armOf) armed as one confirmation with its cost: the reviewers' and the Judge's estimates
  // (PLAN_REVIEW.estimate). A plan whose batch is not drafted from its decisions and mockups as they are (batchFresh not
  // true, which `plan review` refuses) is drafted first (draft: the planRev to draft on, send()). The draft is a planner
  // run that the engine stops once the cost it has reported reaches the plan's cap (planwatch(), lib/planrun.sh), so
  // what is left of that cap is no limit: a planner that reports its cost late can spend more.
  function armReview(x) {
    const p = planOf(view.repo), ctx = view.ctx;
    if (!p) return;
    const est = window.PLAN_REVIEW.estimate(p, x.rvs.map((s) => s.seat), x.judge), money = (v) => window.PLAN_REVIEW.estWords(ctx, v);
    const review = `reviewers ${money(est.reviewers)}, Judge ${money(est.judge)}`;
    if (p.batchFresh === true) return armNewest('review', x.body, `${x.label} (${review})`);
    const left = typeof p.planusd === 'number' && typeof p.spent === 'number'
      ? `no estimate; the plan's cap has ${ctx.money(Math.max(0, p.planusd - p.spent))} left, and the draft stops when its reported cost gets to it, so it can cost more`
      : 'no estimate';
    armNewest('review', x.body, `Draft the issues of plan ${p.id} from its decisions and mockups first (${left}), then ${x.label.charAt(0).toLowerCase()}${x.label.slice(1)} (${review})`,
      { draft: p.planRev });
  }
  // Update mockup from the n open pins: a mockup turn, whose answer the engine saves as the plan's mockup.
  function pinsTurn(message, n) {
    const p = planOf(view.repo);
    if (p) armNewest('mockup',{ message }, `Ask the planner of plan ${p.id} to update its mockup from ${n} open pin${n === 1 ? '' : 's'}`);
  }
  // One disposition of a finding of Review plan, at its click: body (PLAN_REVIEW.decideOf's: {finding, how, round,
  // decided, reason?}) recorded on the plan in view with `plan decide` on that round and count (POST
  // api/plans/<id>/decide), then the plan list read again, done(true when the host recorded it), the page drawn again,
  // and the function done returned, if any, run (the focus). The page stays busy (each disposition button off) until
  // that read ends, so the next click is on the finding as recorded. A refusal is an error line of the chat, and the
  // finding keeps the state the list gives.
  function decideFinding(body, done) {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy) return;
    const fail = (why) => { say(repo, 'error', `${body.finding} was not recorded: ${why}`, p.id); };
    let ok = false;
    dr.busy = true; dr.note = null;
    redraw(repo);
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/decide`, Object.assign({ repo }, body))
      .then((res) => res.text().then((t) => {
        if (!res.ok) return fail(String(t || '').trim() || `the server answered ${res.status}`);
        ok = true;
      }), (e) => fail(`the Board could not reach the server: ${(e && e.message) || e}`))
      .finally(() => reread(repo).then(() => { dr.busy = false; const then = done(ok); redraw(repo); if (typeof then === 'function') then(); }));
  }
  // The chat's /accept, /decline or /defer (PLAN_CHAT.parse()'s {how, id, reason}) of finding id of the plan's newest
  // review round, sent as its button does (decideFinding). No plan, no round, an id the round does not have, a busy
  // page or a disposition decideOf refuses is an error line of the chat, and nothing is sent.
  function chatDecide(got) {
    const { repo } = view, dr = draftOf(repo), p = planOf(repo), RV = window.PLAN_REVIEW;
    const r = p ? RV.roundOf(p).round : null, f = r ? r.findings.find((x) => x.id === got.id) : null;
    const d = f && !dr.busy ? RV.decideOf(r, f, got.how, got.reason) : null;
    const no = !p ? 'Start or resume a plan first: a disposition is of a finding of its review.'
      : !r ? `Plan ${p.id} has no review round yet.`
        : !f ? `Review round ${r.n} has no finding ${got.id}.`
          : dr.busy ? 'The Board is still sending an action: wait for its answer.' : d.cannot;
    if (no) { say(repo, 'error', no); return paint(); }
    decideFinding(d.body, () => {});
  }
  // A finding's link to decision id: stage 2, with that decision in view.
  function toDecision(id) {
    const p = planOf(view.repo);
    if (!p) return;
    window.PLAN_DEC.stateOf(draftOf(view.repo), p.id).active = id;
    pick(2);
  }
  // A finding's link to pin: stage 3, on the version (by its digest), width and theme the pin was put on, with it active.
  function toPin(pin) {
    const p = planOf(view.repo), M = window.PLAN_MOCKUP;
    if (!p) return;
    const st = M.stateOf(draftOf(view.repo), p), v = M.versionsOf(p).list.find((x) => x.digest === pin.digest);
    if (v) st.version = v.name;
    Object.assign(st, { viewport: pin.viewport, theme: pin.theme, active: pin.id, draft: null, reply: null });
    pick(3);
  }
  // The chat's links of plan (PLAN_MD.el's to, and draftRun and mockupRun: its last draft and mockup turns, plan-chat.js
  // savedAs()): its decisions and mockup versions, and the stages they open; none with no plan. A mockup link opens stage 3 on that
  // version, as a pick of it in the lab's list does: a change of version closes the composer, which holds the pin of
  // the version it was opened on. A stage the stepper keeps shut (CT_SHELL.planStages: a stage before it has no artifact,
  // and for stage 5 the plan has no batch either) gives no move, so its link is plain text and never opens another stage.
  function chatTo(plan) {
    if (!plan) return undefined;
    const st = () => window.PLAN_MOCKUP.stateOf(draftOf(view.repo), plan), open = (n) => CT().planStages(window.PLAN_MOCKUP.savedOf(plan), n).at === n;
    const toVersion = (name) => {
      const s = st();
      if (s.version !== name) Object.assign(s, { version: name, draft: null, reply: null, active: '' });
      pick(3);
    };
    return { draftRun: plan.draftRun, mockupRun: plan.mockupRun, decisions: new Map(window.PLAN_DEC.decisionsOf(plan).list.map((d) => [d.id, d.title])),
      decision: open(2) ? toDecision : null, issues: open(5) ? () => pick(5) : null,
      mockups: new Set(window.PLAN_MOCKUP.versionsOf(plan).list.map((v) => v.name)), mockup: open(3) ? toVersion : null };
  }
  // ---- stage 5, File held issues (parts/plan-file.js) ----
  // Preflight: `plan preflight` of the plan in view, sent at once (it files nothing, so it is not armed). Its answer is
  // a pass, or a refusal (409) with the batch validator's own line; any other answer (no host, a time limit) is no
  // answer of the validator, and goes to the bar. The host checks the plan as it is when the preflight runs, which may
  // be a later rev than the one shown: so the plan list is read again after the answer, and the answer is kept on the
  // rev shown only while the list still gives that rev (a planRev only grows, so the plan was at it all along).
  function preflight() {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy) return;
    const st = window.PLAN_FILE.stateOf(dr, p.id), rev = p.planRev;
    dr.busy = true; dr.note = null;
    paint();
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/preflight`, { repo })
      .then((res) => res.text().then((t) => {
        const text = String(t || '').trim() || `The server answered ${res.status}.`;
        st.pre = null;
        if (!res.ok && res.status !== 409) { dr.note = { word: 'not checked', tone: 'bad', text }; return null; }
        return readNow(repo).then(() => {
          const r = readOf(repo), now = (plansIn(r).find((x) => x.id === p.id) || {}).planRev;
          const kept = !r.failed && now === rev;
          if (kept) st.pre = { rev, ok: res.ok, text };
          // The answer shows in stage 5 only while it is kept and stage 5 is open; else it goes to the bar, so it is
          // never dropped unseen (stage 5 stays open while the plan has a batch, CT_SHELL.planStages, so an Accept that
          // another session stores, which makes the review stale with no new rev, leaves the answer in stage 5).
          if (kept && stagesOf(repo, 5).at === 5) return;
          const why = r.failed ? `The Board could not read the plans again, so it kept no answer of the preflight (${r.failed}).`
            : !kept ? `The plan changed from rev ${rev} to rev ${now} while Preflight ran, so its answer is not kept: run it again.`
              : 'Stage 5 is shut, as a stage before it is no longer done.';
          dr.note = { word: res.ok ? 'not kept' : 'refused', tone: res.ok ? 'warn' : 'bad', text: `${why} Preflight said: ${text}` };
        });
      }), (e) => { st.pre = null; dr.note = { word: 'not sent', tone: 'bad', text: `The Board could not reach the server: ${(e && e.message) || e}` }; })
      .finally(() => { dr.busy = false; redraw(repo); });
  }
  // Your yes to the visible change of issue at of the plan in view, kept on its wording now (text).
  function approveVisible(at, text) {
    const dr = draftOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    window.PLAN_FILE.stateOf(dr, p.id).yes[at] = text;
    paint();
    view.ctx.focusQuiet(document.getElementById('plan-file'));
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
  // null when the build machine names no models for that role. The Planner's and the Judge's seats are dr[key]; a
  // reviewer row's is its own (PLAN_REVIEW.seatsOf, parts/plan-review.js).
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
    const price = key === 'planner' ? window.PLAN_START.seatPriceText(view.d, seat) : null;  // the Planner's price, at the right of its name
    if (price) box.append(h('span', 'board-from plan-seat-price', price));
    const move = (change) => { holder[prop] = CT().planSeatMove(role, holder[prop], change, pm); dr.armed = null; dr.note = null; paint(); };
    const cli = select(h, `plan-${key}-cli`, `${name} CLI`, [['', 'Pick a CLI']].concat(ro.clis.map((c) => [c, c]),
      seat.cli && !on ? [[seat.cli, `${seat.cli} (not installed)`]] : []), seat.cli);
    cli.addEventListener('change', () => move({ cli: cli.value }));
    const model = select(h, `plan-${key}-model`, `${name} model`, [['', 'Pick a model']].concat(ro.models.map((m) => [m, ctx.modelName(m, view.repo)]),
      ro.unlisted ? [[seat.model, `${seat.model} (not listed)`]] : [], on && ro.typed ? [[OTHER, 'Other…']] : []), ro.other ? OTHER : seat.model);
    model.disabled = !seat.cli;
    model.addEventListener('change', () => move(model.value === OTHER ? { other: true, model: '' } : { other: false, model: model.value }));
    box.append(cli, model);
    if (ro.other) {
      const f = h('input', 'field plan-seat-other');
      f.type = 'text'; f.id = `plan-${key}-other`; f.value = seat.model; f.placeholder = `a ${seat.cli} model`;
      f.setAttribute('aria-label', `${name} model, not listed`);
      f.addEventListener('input', () => { holder[prop] = Object.assign({}, holder[prop], { model: f.value }); edited(); });
      // Its change (the field left) keeps the seat as the menus would at once, and draws the page after a held press,
      // so a click that left the field (Start plan, say) lands on the control it went down on.
      f.addEventListener('change', () => { holder[prop] = CT().planSeatMove(role, holder[prop], {}, pm); const { repo } = view; afterPress(() => redraw(repo)); });
      box.append(f);
    }
    const effort = select(h, `plan-${key}-effort`, `${name} effort`, ro.efforts.length ? ro.efforts.map((e) => [e, e]) : [['', 'No effort']], seat.effort);
    effort.disabled = !ro.efforts.length;
    effort.addEventListener('change', () => move({ effort: effort.value }));
    box.append(effort);
    if (ro.cannot) box.append(ctx.chip(`Cannot start: ${ro.cannot}`, 'bad'));
    return box;
  }
  const sourceOf = (dr) => CT().PLAN_SOURCES.find(([k]) => k === dr.source) || CT().PLAN_SOURCES[0];  // the draft's source
  // The records of source key, from the parts the page reads now (CT_SHELL.planRecords): null for a list not read yet.
  const recsFor = (key) => CT().planRecords(key, { health: window.DASH_APP.partData('health'), rules: view.d }, view.repo);
  // The records of the draft's source: null for a source of no record, or a list not read yet.
  function recsOf(dr) {
    const src = sourceOf(dr);
    return src[2] ? recsFor(src[0]) : null;
  }
  // The badge of each source's card (CT_SHELL.planSourceBadge), counted from the lists the record menu reads.
  const badgesOf = () => CT().PLAN_SOURCES.map(([k, , what]) => CT().planSourceBadge(k, what ? recsFor(k) : null));
  // What a new part must change for the page to be drawn again (show()): the record menu's list and the badges.
  const recsKey = (dr) => JSON.stringify([recsOf(dr), badgesOf()]);
  // The most reviewer rows Start plan takes: a plan record's seatsMax (PLAN_REVIEW.capOf, the engine's PRVSEATS), else,
  // with no plan listed yet, SEATS_MAX, the same number (PRVSEATS of lib/planreview.sh, as the mockup's "6 max").
  const SEATS_MAX = 6;
  const startCap = () => plansIn(readOf(view.repo)).map(window.PLAN_REVIEW.capOf).find(Boolean) || SEATS_MAX;
  // Stage 1 (parts/plan-start.js), on the draft dr.
  function startEl(h, ctx, dr) {
    // costs: a plan record, for its seatUsd (`plan list` gives each record the host's same list); plans: every record,
    // for Start plan's estimate.
    const plans = plansIn(readOf(view.repo));
    return window.PLAN_START.el(h, ctx, { dr, src: sourceOf(dr), recs: recsOf(dr), badges: badgesOf(), max: startCap(), plans, costs: plans[0] || null, ground: (planOf(view.repo) || {}).ground, button, select, paint, edited, start,
      seatEl: (hh, c, key, name, at) => seatEl(hh, c, dr, key, name, at) });
  }
  // Start plan: a blank brief or an unnamed record is refused in the bar; else the new plan is armed.
  function start() {
    const { repo } = view, dr = draftOf(repo), got = CT().planStartBody(dr, roleOf('planner'), planModels()), list = readOf(repo).list;
    if (got.error) { dr.armed = null; dr.note = { word: 'not started', tone: 'bad', text: got.error }; paint(); return; }
    const b = got.body;
    arm({ act: 'start', id: null, rev: CT().planRevOf(list, null), words: revWords(list, null), label: `Start a new plan on ${b.cli} · ${b.model} · ${b.effort}`, body: b });
  }
  // The saved plans (M1836-1845), each with its title ("Plan <id>" with none), its id chip, the chip "Fresh plan" (M1842
  // draws it on every plan but its simulated example, and the Board has no example plan) and its spend, and Resume
  // plan on every row, the plan in view's too (M1845), which opens it in the stepper and sends nothing (the mockup's
  // M1905-1907), and Run turn again while its last turn has no answer (none once it answered, or while it runs): that runs
  // the turn again, a paid run, with no new plan.
  function resumeEl(h, ctx, dr, r) {
    const sec = h('section', 'plan-stage plan-resume'), list = plansIn(r), head = h('div', 'plan-resume-head'), where = h('span', 'board-from');
    where.append('Host folder: ', h('code', null, '$ST/plans/'));
    const name = h('strong', 'board-head', 'Recent saved plans (Resume without re-grounding)');
    // A named region, not a heading: the mockup draws this line as no heading (M1836), and a screen reader still
    // reaches the saved plans by landmark.
    name.id = 'plan-resume-name'; sec.setAttribute('aria-labelledby', name.id);
    head.append(name, where);
    sec.append(head);
    if (!list.length) sec.append(h('p', 'board-from', Array.isArray(r.list) ? 'No saved plan yet.' : r.failed ? 'The Board could not read the plans.' : 'Reading the plans'));
    list.forEach((p) => {
      const row = h('div', 'plan-resume-row'), title = typeof p.title === 'string' && p.title.trim() ? p.title : `Plan ${p.id}`;
      row.append(ctx.text.fill(h('strong'), title, '', new Set(), 'title'), ctx.chip(p.id, 'quiet'), ctx.chip('Fresh plan', 'ok'), h('span', 'board-from', Number.isFinite(p.spent) ? `${ctx.money(p.spent)} spent` : 'not priced'));
      row.append(button(h, 'Resume plan', 'btn btn-sm btn-primary', `plan-resume-${p.id}`, false, () => openPlan(p.id)));
      if (CT().planResumable(p)) row.append(button(h, 'Run turn again', 'btn', `plan-rerun-${p.id}`, dr.busy, () => armOn('resume', p, r.list, `Run the last turn of plan ${p.id} again`)));
      sec.append(row);
    });
    return sec;
  }
  // Plan id opened in the stepper: its stages show from its own saved artifacts. Nothing is sent, so nothing is spent.
  // The stepper goes to Decisions, as the mockup's onOpened does (M1906, M2564): a saved plan has its plan artifact,
  // which opens Decisions (CT_SHELL.planStages). Previous stage goes back to Recent saved plans.
  function openPlan(id) {
    draftOf(view.repo).open = id;
    pick(2);
  }
  function work(h, ctx, st, plan, r) {
    const s = st.stages[st.at - 1], next = st.stages[st.at], dr = draftOf(view.repo);
    const foot = h('div', 'onboard-foot plan-foot'), right = h('div', 'onboard-work');
    let body;
    if (s.n === 1) body = [startEl(h, ctx, dr), resumeEl(h, ctx, dr, r)];
    else if (s.n === 2) {
      body = [window.PLAN_DEC.el(h, ctx, { plan, dr, busy: dr.busy, talk: (dr.talk[plan.id] || {}).messages, labOpen: CT().planStages(window.PLAN_MOCKUP.savedOf(plan), 3).at === 3, run: (name) => run(name, false), pick: decide,
        custom: customize, send: sendChoices, stage: pick, go: (id) => { window.PLAN_DEC.stateOf(dr, plan.id).active = id; paint(); } })];
    } else if (s.n === 3) {
      body = [window.PLAN_MOCKUP.el(h, ctx, { plan, repo: view.repo, dr, busy: dr.busy, paint: () => redraw(view.repo), iterate: pinsTurn, pick, read: () => readNow(view.repo).then(() => readOf(view.repo)) })];
    } else if (s.n === 4) {
      body = [window.PLAN_REVIEW.el(h, ctx, { plan, dr, busy: dr.busy, seat: seatFor,
        seatEl: (hh, c, key, name, holder, prop, role) => seatEl(hh, c, dr, key, name, { holder, prop, role }),
        paint: () => redraw(view.repo), review: armReview, decide: decideFinding, decision: toDecision, pin: toPin })];
    } else if (s.n === 5) {
      body = [];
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
    // Every stage draws the chat, then the foot, as the mockup orders them; stage 5 draws both after its split of left
    // column and sticky preview (parts/plan-file.js).
    let tail = [chatEl(h, ctx, dr, plan), foot];
    if (s.n === 5) {
      body = [window.PLAN_FILE.el(h, ctx, { plan, repo: view.repo, dr, busy: dr.busy, paint: () => redraw(view.repo), preflight, file: () => run('file', false), arm: armNewest, approve: approveVisible, decision: toDecision }, tail)];
      tail = [];
    }
    right.append(...sharedEl(h, dr, plan), bar(h, ctx, dr, r), ...body, ...tail);
    return right;
  }
  // The chat console of every stage, on the plan's planner seat (with no plan yet, the Planner seat of Start plan). The
  // text typed and not sent is the plan's own, so it never goes to the planner of a plan opened after it was typed.
  // Minimize (dr.chatMin) and the lines sent from the page (dr.sent) are the project's, on every plan. The walk through
  // them is each plan's own (parts/plan-chat.js walkTo()).
  function chatEl(h, ctx, dr, plan) {
    const seat = seatWords(plan || dr.planner || {}), k = lineKey(plan);
    readTalk(view.repo, plan);
    const recall = (dir, line) => { const v = window.PLAN_CHAT.walkTo(dr, k, dir, line); if (v !== null) dr.lines[k] = v; return v; };
    return window.PLAN_CHAT.el(h, ctx, { title: plan ? `plan ${plan.id}` : 'no plan yet', seat, chat: chatOf(dr, plan), line: dr.lines[k] || '', busy: dr.busy,
      send: chatSend, stop: () => run('stop', true), typed: (v) => { dr.lines[k] = v; }, to: chatTo(plan), recall,
      min: !!dr.chatMin, toggle: () => { dr.chatMin = !dr.chatMin; paint(); } });
  }
  // The stepper drawn again from the draft and the plan list: the focus stays on the control it was on. An armed
  // action whose plan has changed its rev since is dropped here, and the bar says so.
  function paint() {
    const { el, ctx, repo } = view, h = ctx.h, dr = draftOf(repo), r = readOf(repo), plan = planOf(repo);
    // A drop says why before the bar's answer, never in its place: that answer (a preflight's refusal, say) may show
    // nowhere else on the page.
    const drop = (text) => { dr.note = dr.note ? { ...dr.note, text: `${text} ${dr.note.text}` } : { word: 'not armed', tone: 'warn', text }; dr.armed = null; };
    if (dr.armed && !CT().planArmedLive(dr.armed, r.list)) drop(`The plan changed since you armed "${dr.armed.label}" (now ${revWords(r.list, dr.armed.id)}). Arm it again.`);
    // A File armed while its gate held (stage 5, parts/plan-file.js) is dropped once it does not: a preflight that
    // refused since, say.
    const fg = dr.armed && dr.armed.act === 'file' && plan ? window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id)) : null;
    if (fg && !fg.ok) drop(`File is no longer armed: ${fg.why}`);
    const st = stagesOf(repo, dr.stage);
    // A stage asked for while a started plan is not in the list yet stays asked for: it opens once the list holds it.
    if (!dr.wait) dr.stage = st.at;
    view.recs = recsKey(dr);
    const was = el.contains(document.activeElement) && document.activeElement.id ? document.activeElement.id : null;
    // A text field keeps its caret too, when it is drawn again with the same text: a list read or a log turn redraws
    // the page while the brief or a chat line is typed.
    const a = document.activeElement, caret = was && typeof a.selectionStart === 'number' ? [a.value, a.selectionStart, a.selectionEnd, a.selectionDirection] : null;
    const studio = h('div', 'plan-studio');
    studio.dataset.repo = repo;
    studio.append(window.PLAN_STEPPER.el(h, ctx, st, plan, r, dr, { button, seatWords, pick }), work(h, ctx, st, plan, r));
    const kept = window.PLAN_FILE.hold(el);  // stage 5's scroll and open Markdown bodies
    window.PLAN_MOCKUP.swap(el, studio, ctx);  // the lab's mockup box and frame kept, with its scroll
    kept();
    const log = document.getElementById('plan-chat-log');
    if (log) log.scrollTop = log.scrollHeight;
    const b = was ? document.getElementById(was) : null;
    if (!b) return;
    ctx.focusQuiet(b);
    if (caret && typeof b.selectionStart === 'number' && b.value === caret[0]) b.setSelectionRange(caret[1], caret[2], caret[3]);
  }
  // A draw, of a new Rules part or of the same one again (same: a snapshot that changed nothing, or the tab opened
  // again, or of a new Health part): the plan list is read again when it is READ_MS old, and the stepper drawn
  // when it is not drawn for that project yet, or when the record list of its source is not the one drawn (an issue
  // closed, a report or a note added). Else it is left as it is, so a field keeps its caret.
  function show(el, data, ctx) {
    const d = ctx.project(data), repo = d && typeof d.repo === 'string' ? d.repo : '';
    if (!CT() || !repo) return;
    const drawn = view && view.el === el && view.repo === repo ? view.recs : null;
    view = { el, ctx, repo, d, recs: drawn };
    load(repo);
    if (!readOf(repo).busy) tick();  // a read started here sets the timer as it ends
    if (!shows(el, repo) || recsKey(draftOf(repo)) !== drawn) paint();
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
    // Start plan's record lists: the open issues and research reports (the Rules part itself) and the Foreman notes
    // (the Health part); a change of either draws the page again when the record menu's list changed (show()).
    reads: ['health'],
    rows: 'all',
    isEmpty: () => false,
    empty(el) { el.replaceChildren(); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    render: show,
    same: show,
  });
})();
