// SPDX-License-Identifier: Apache-2.0
// All Plans, Decisions and the saved document share a project draft and a polling timer.
(() => {
  'use strict';
  const READ_MS = 30000;  // a project's plan list is read again on a draw at most this often
  const FAST_MS = 2000, SLOW_MS = 30000;  // the page's own timer reads it this often while something runs (CT_SHELL.planBusy), else
  const LOG_MS = 2000;  // a planner turn's log is read again this often while it has no end
  const { draftOf, readOf, fresh } = window.PLAN_STATE;
  let view = null;
  const CT = () => window.CT_SHELL;
  const planOf = (repo) => CT().planInView(readOf(repo).list, draftOf(repo).open);  // the plan the workspace shows
  const inFlight = (plan) => Boolean(plan?.live);
  const seatWords = (s) => [s.cli, s.model, s.effort].filter((x) => typeof x === 'string' && x).join(' · ');  // a seat or plan's, in words
  const roleOf = (key = 'builder') => {
    const r = view?.d?.modelSettings?.[key];
    return r && typeof r === 'object' ? r : null;
  };
  // Whether el shows the workspace of project repo now (not a wait, an error or another project's).
  const shows = (el, repo) => Boolean(el.firstChild && el.firstChild.dataset && el.firstChild.dataset.repo === repo);
  // The page drawn again, if it still shows project repo's workspace.
  const redraw = (repo) => { if (view && view.repo === repo && shows(view.el, repo)) paint(); };
  // Project repo's plan list read now into its read: a promise that ends once it is kept, or its failure is.
  function readNow(repo) {
    const r = readOf(repo);
    return window.fetch(`api/plans?repo=${encodeURIComponent(repo)}&includeTrash=1`)  // the server answers with Cache-Control: no-store
      .then(async (res) => {
        if (!res.ok) throw new Error(String(await res.text()).trim() || `the server answered ${res.status}`);
        const list = await res.json();
        if (!Array.isArray(list) || list.some((p) => !p || typeof p.id !== 'string' || !p.id)) throw new Error('Invalid plan list');
        r.readOnly = res.headers?.get('X-Plan-Access') === 'read';
        r.list = list;
        r.failed = null;
        const dr = draftOf(repo);
        if (dr.wait && r.list.some((x) => x && x.id === dr.wait)) dr.wait = null;  // the started plan is read: no more wait
      }).catch((e) => { r.failed = (e && e.message) || String(e); })
      .finally(() => { r.at = Date.now(); });
  }
  // The project's plan list, read when it has none or is READ_MS old; the page is drawn again once it comes, if it
  // still shows that project's workspace, a run live in it is followed (followLive()), and the page's timer is set again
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
  // runs, else SLOW_MS after. A
  // read in flight is not started again: its end sets the timer (load()). Out of view, the timer stops.
  function tick() {
    halt();
    if (!inView() || typeof window.fetch !== 'function') return;
    const g = gen, { repo } = view, r = readOf(repo);
    const every = draftOf(repo).filingPending || CT().planBusy(r.list) ? FAST_MS : SLOW_MS;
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
  function button(h, text, cls, id, off, fn) {
    const b = h('button', cls, text);
    b.type = 'button'; b.id = id; b.disabled = off;
    b.addEventListener('click', (event) => {
      if (!b.isConnected) return;
      view.ctx.focusQuiet(b);
      fn(event);
    });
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
  // ---- the one bar of the page: the armed action's confirmation, the selected plan's live jobs, and the last answer ----
  const plansIn = (r) => (Array.isArray(r.list) ? r.list.filter((p) => p && typeof p === 'object' && typeof p.id === 'string') : []);
  // The plan an action is armed on, in words: a resume's or a stop's own plan, a start's newest plan.
  function revWords(list, id) {
    const p = (Array.isArray(list) ? list : []).find((x) => x && typeof x === 'object' && (id ? x.id === id : true));
    return p ? `plan ${p.id} at rev ${p.planRev}` : 'no plan yet';
  }
  // The host checks both the revision and the exact run or round after the Board's last read.
  const armOn = (act, p, label, body = {}) => armNewest(act, { ...body, rev: p.planRev }, label,
    act === 'resume' ? { retryRun: CT().planDeadRun(p) } : {});
  function bar(h, ctx, dr) {
    return window.PLAN_ACTIONS.bar(h, ctx, dr, planOf(view.repo), view.repo, { button, armOn, screen, confirm, disarm, seatWords, inFlight });
  }
  // The bar drawn again in place: an edit of the brief or a field keeps its caret.
  function rebar() {
    const old = document.getElementById('plan-bar'), { ctx, repo } = view;
    if (old && view.el.contains(old)) old.replaceWith(bar(ctx.h, ctx, draftOf(repo)));
  }
  // An edit of the draft: the action armed on what it was, and the answer to the last one, go.
  function edited() {
    const dr = draftOf(view.repo);
    if (!dr.armed && !dr.note) return;
    dr.armed = null; dr.note = null; rebar();
  }
  function disarm() {
    const dr = draftOf(view.repo), from = dr.armed?.from;
    dr.armed = null;
    paint();
    view.ctx.focusQuiet(document.getElementById(from) || document.getElementById('plan-start'));
  }
  function arm(a) {
    const dr = draftOf(view.repo);
    const r = readOf(view.repo);
    if (dr.busy || r.readOnly || r.failed) return;
    a.from = document.activeElement.id;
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
    reread(repo).then(() => {
      dr.busy = false;
      if (dr.armed !== a) return redraw(repo);
      if (r.failed) { dr.armed = null; dr.note = { word: 'not sent', tone: 'bad', text: `The Board could not read the plans again, so it sent nothing: ${r.failed}` }; return redraw(repo); }
      if (r.readOnly) { dr.armed = null; return redraw(repo); }
      if (a.act === 'file') dropStaleArm(dr, r);
      if (dr.armed !== a || !CT().planArmedLive(a, r.list)) return redraw(repo);
      dr.armed = null;
      send(repo, a);
    });
  }
  const SAID = { start: 'Started', resume: 'Resumed', step: 'Sent a turn to', draft: 'Started the draft of the issues of' };
  const WORD = { stop: 'stopped', file: 'filed', step: 'sent', 'update-issue': 'updated' };
  function send(repo, a) {
    const { ctx } = view, dr = draftOf(repo);
    const path = a.act === 'start' ? 'api/plans' : `api/plans/${encodeURIComponent(a.id)}/${a.act}`;
    const tell = (word, tone, text, refusedRetry) => { dr.note = { word, tone, text, refusedRetry }; };
    const sent = { brief: dr.brief, record: dr.record };  // what a start sends: openTaken() clears only that
    dr.busy = true; dr.note = null;
    if (a.act === 'file') { dr.filingPending = true; tick(); }
    redraw(repo);
    ctx.post(path, Object.assign({ repo }, a.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, status: res.status, t: String(t || '').trim() })))
      .then(({ ok, status, t }) => {
        if (!ok) return tell('refused', 'bad', t || `The server answered ${status}.`,
          a.retryRun && { id: a.id, run: a.retryRun });
        let j;
        try { j = JSON.parse(t); } catch { j = null; }
        const run = j && typeof j.plan === 'string' && Number.isInteger(j.run) && SAID[a.act];
        if ((a.act === 'start' || a.act === 'step') && (!run || !j.plan || (a.id && j.plan !== a.id))) {
          tell('unknown', 'bad', 'Check Saved plans before you retry. The reply did not identify the run.');
          return;
        }
        openTaken(dr, a.act, j, sent);
        if (a.act === 'start') redraw(repo);
        if (run) followTaken(repo, dr, a, j);
        dr.note = { word: WORD[a.act] || 'started', tone: 'ok', text: run ? `${SAID[a.act]} plan ${j.plan}, run ${j.run}.` : t || 'Done.' };
      }, (e) => { tell('unknown', 'bad', `Check the plan before you retry. The Board lost the reply: ${e.message || e}`); })
      .finally(async () => {
        dr.filingPending = false;
        await reread(repo);
        dr.busy = false;
        redraw(repo);
      });
  }
  function followTaken(repo, dr, a, j) {
    if (a.reseat && dr.reseat[a.id] === a.reseat) delete dr.reseat[a.id];  // the plan keeps the seat now
    follow(repo, j.plan, j.run);
  }
  // The plan the workspace opens after the server took act, from its answer j (null when not JSON). A start clears the
  // brief and record it sent (sent), and keeps them when they were changed since (CT_SHELL.planStartLeft).
  function openTaken(dr, act, j, sent) {
    const id = j && typeof j.plan === 'string' ? j.plan : null;
    // The workspace goes to the plan the start made, by the id the server returned: the list's newest can be another
    // plan, as two plans started in one second tie on created.
    // Until a list read holds it (dr.wait), the workspace shows no plan, not the list's newest, an older one. The page
    // then opens stage 2, Decisions (the mockup's M1889-1895), which paint() keeps asked for while it waits.
    if (act === 'start' && id) {
      Object.assign(dr, CT().planStartLeft(dr, sent));
      dr.shots = []; dr.shotError = '';
      dr.screen = 'work'; dr.open = id; dr.last = id; dr.wait = dr.open; dr.sections[id] = 2;
    }
    else if (act === 'resume' && id) dr.open = id;
  }
  function say(repo, role, text, id) {
    const dr = draftOf(repo);
    if (!id || dr.open === id) dr.note = { word: role, tone: 'bad', text };
  }
  function more() {
    const p = planOf(view.repo), D = window.PLAN_DEC;
    const d = D.activeOf(D.stateOf(draftOf(view.repo), p.id), D.decisionsOf(p).list);
    armNewest('step', { message: `Give 4 more visual options for decision ${d.id}, up to 8 total. Keep the existing options and update the comparison rows.` }, `Ask the planner for 4 more visual options of ${d.id}`);
  }
  function turn(text, title) {
    const { repo } = view, dr = draftOf(repo), p = planOf(repo), why = turnCannot(p, dr);
    if (why) { say(repo, 'error', why); return paint(); }
    const s = dr.reseat[p.id], body = { message: text };
    if (!s) {
      const ro = CT().planRoster(roleOf(), p);
      if (!ro.typed && ro.cannot) { say(repo, 'error', `The Planner cannot start: ${ro.cannot}.`); return paint(); }
    } else {
      const got = CT().planSeatSent(s, roleOf(), 'Planner', 'send');
      if (got.error) { say(repo, 'error', got.error); return paint(); }
      body.seat = got.seat;
    }
    armNewest('step', body, `Send on ${seatWords(s || p)}?`, { choices: true, title, reseat: s });
  }
  // Why a planner turn cannot be sent to plan p now (draft dr), else null.
  const turnCannot = (p, dr) => (!p ? 'Start or resume a plan first: a question goes to its planner.'
    : dr.live ? 'The planner is still writing its answer: wait for it, or stop it.' : null);
  // Follow the run for account warnings and refresh the list as soon as the run ends.
  function follow(repo, id, n) {
    const dr = draftOf(repo);
    if (!dr.cursor) dr.cursor = {};
    dr.live = { id, run: n, cursor: dr.cursor[id] || 0 };
    (dr.ran = dr.ran || {})[id] = n;
    readLog(repo, dr.live);
  }
  function followLive(repo) {
    const dr = draftOf(repo), p = planOf(repo);
    if (!p || p.state !== 'running' || !Number.isInteger(p.run) || p.run < 1 || (dr.live && dr.live.id === p.id) || (dr.ran && dr.ran[p.id] === p.run)) return;
    if (dr.live && dr.ran) delete dr.ran[dr.live.id];
    follow(repo, p.id, p.run);
  }
  function started(dr, live, mine) {
    const start = mine.filter((e) => e.kind === 'start').pop();
    if (!dr.shared) dr.shared = {};
    const was = (dr.shared[live.id] || {}).on === true;
    if (start) dr.shared[live.id] = { run: live.run, on: start.sharedAccount === true };
    return was;
  }
  function readLog(repo, live) {
    const dr = draftOf(repo), reading = () => dr.live === live, stop = (text) => {
      if (dr.live === live) dr.live = null;
      if (text) say(repo, 'error', text, live.id);
      redraw(repo);
      // The last answer can reach the log before the list shows a new revision.
      if (dr.talk[live.id]) dr.talk[live.id].at = null;
      reread(repo);
    };
    if (!reading() || typeof window.fetch !== 'function') return;
    window.fetch(`api/plans/${encodeURIComponent(live.id)}/log?repo=${encodeURIComponent(repo)}&cursor=${live.cursor}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (!reading()) return;
        if (!j || !Array.isArray(j.events) || !Number.isInteger(j.cursor) || j.cursor < live.cursor) throw new Error('the server gave no log of the shape the Board reads');
        const mine = j.events.filter((e) => e && typeof e === 'object' && e.run === live.run);
        live.cursor = j.cursor; dr.cursor[live.id] = j.cursor;
        const was = started(dr, live, mine);
        const end = mine.find((e) => e.kind === 'end');
        if (end) return stop(end.state === 'done' ? null : `The run ended ${typeof end.state === 'string' ? end.state : 'with no answer'}${typeof end.reason === 'string' && end.reason ? `: ${end.reason}` : ''}.`);
        window.setTimeout(() => readLog(repo, live), j.more ? 0 : LOG_MS);
        if (was !== ((dr.shared[live.id] || {}).on === true)) redraw(repo);
      })
      .catch((e) => { if (reading()) stop(`The Board could not read the planner's answer: ${(e && e.message) || e}`); });
  }
  // Saved turns supply the estimate for More options on older plans.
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
        const p = view && view.repo === repo ? planOf(repo) : null, more = p && p.id === id ? document.getElementById('plan-more') : null;
        if (more) more.title = window.PLAN_DEC.moreText(view.ctx, j.messages, p);
      })
      .catch((e) => {
        if (dr.talk[id] !== token) return;
        dr.talk[id] = { at: null, messages: token.messages, failed: true };
        if (!token.failed) say(repo, 'error', `The Board could not read the saved talk of plan ${id}: ${(e && e.message) || e}`, id);
      });
  }
  // ---- stage 2, Decisions (parts/plan-decisions.js) ----
  // The decision id of the plan in view (of plan pid in the plan list, with pid), its state in the draft and the
  // decisions read: null with no plan.
  function decOf(id, pid, repo = view.repo) {
    const D = window.PLAN_DEC, dr = draftOf(repo);
    const p = pid ? plansIn(readOf(repo)).find((x) => x.id === pid) || null : planOf(repo);
    if (!p) return null;
    const list = D.decisionsOf(p).list;
    return { D, dr, p, list, st: D.stateOf(dr, p.id), d: list.find((x) => x.id === id) || null };
  }
  // Option o of decision id picked (its card's click, Alt+n or Option X): sent to the engine at once as `plan pick` on
  // the planRev shown (POST api/plans/<id>/pick, PLAN_DEC.pickOf()), then the plan list read again. The card shows
  // Saved from that list alone: the page keeps no pick of its own. A refusal (the host's rev check, a decision with no
  // saved name) is an error line in the bar, and the card does not change. A pick the engine stored marks the review
  // stale, and an action armed on the plan as it was goes. The page stays busy (Send choices off) until a list read
  // started after the pick ends, so a turn never sends the choice from before it; when that read fails, the list may
  // lack the pick and the workspace stays read-only until a read succeeds. When the list shows o
  // chosen already, it is read again first (fresh is then the plan's id): the engine may hold a newer pick, and o is
  // sent to that same plan if it does, never to another plan the read puts in view; a failed read sends nothing.
  function decide(id, o, fresh, { repo, ctx } = view) {
    const x = decOf(id, fresh, repo);
    if ((!x || !x.d) && fresh) { say(repo, 'error', `${id}: Option ${o} was not stored: plan ${fresh} is not in the plan list now.`, fresh); redraw(repo); }
    if (!x || !x.d) return;
    const { dr, p, st } = x, got = x.D.pickOf(p, id, o);
    const fail = (why) => { say(repo, 'error', `${id}: Option ${o} was not stored: ${why}`, p.id); };
    const done = () => reread(repo).then(() => {
      const bad = readOf(repo).failed;
      dr.busy = false; redraw(repo);
      return bad;
    });
    st.active = id;
    if (inFlight(p)) return;
    if (got.cannot) fail(got.cannot);
    else if (dr.busy) fail('the Board is still sending an action: wait for its answer, then pick again.');
    if (got.cannot || dr.busy || (got.none && fresh)) return redraw(repo);
    dr.busy = true; dr.note = null;
    redraw(repo);
    if (got.none) {
      return void done().then((bad) => {
        if (!bad) return decide(id, o, p.id, { repo, ctx });
        fail(`the Board could not read the plan list again to check it: ${bad}`);
        redraw(repo);
      });
    }
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/pick`, Object.assign({ repo }, got.body))
      .then((res) => res.text().then((t) => {
        if (!res.ok) return fail(String(t || '').trim() || `the server answered ${res.status}`);
        st.stale = true; dr.armed = null;
      }), (e) => fail(`the Board could not reach the server: ${(e && e.message) || e}`))
      .finally(done);
  }
  // The change typed to decision id's option: the review goes stale (the stage is drawn again to say so the first
  // time; else only the bar, so the field keeps its caret).
  function customize(id, s) {
    const x = decOf(id), was = x && x.st.stale;
    if (!x || !x.d || !x.D.custom(x.st, x.d, s)) return;
    if (!was) { x.dr.armed = null; x.dr.note = null; paint(); } else edited();
  }
  // Action act with body, armed inline with label on the planRev of the plan in view; more: other keys of the action.
  function armNewest(act, body, label, more = {}) {
    const r = readOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    arm({ ...more, act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label, body });
  }
  // Alt+1 to Alt+8, by e.code (the same key on every layout): the option of that place picked on the decision in view,
  // as a click of its card. Only while Plan shows stage 2, and never from a field or with an overlay open.
  document.addEventListener('keydown', (e) => {
    const m = /^Digit([1-8])$/.exec(e.code || ''), dest = document.documentElement.dataset.ctDest;
    if (!m || !e.altKey || e.ctrlKey || e.metaKey || e.defaultPrevented || !view || (dest && dest !== 'plan')) return;
    if (e.target && e.target.closest && e.target.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
    if (document.querySelector('#overlay-bg:not([hidden])')) return;
    const b = view.el.querySelector(`.plan-decisions [data-opt="${window.PLAN_DEC.LETTERS[Number(m[1]) - 1]}"]`);
    if (!b || !view.el.isConnected || b.closest('[hidden]')) return;
    e.preventDefault();
    b.click();
  });
  function armReview(x) {
    const p = planOf(view.repo), ctx = view.ctx;
    if (!p) return;
    const est = window.PLAN_REVIEW.estimate(p, x.rvs.map((s) => s.seat), x.judge), money = (v) => window.PLAN_REVIEW.estWords(ctx, v);
    const review = `${money(window.PLAN_REVIEW.reviewUsd(est))} total, reviewers ${money(est.reviewers)}, Judge ${x.judge ? money(est.judge) : 'off'}`;
    const seats = x.body.seats.map((s) => `${s.lens} · ${seatWords(s)}`);
    if (x.judge) seats.push(`Judge · ${seatWords(x.judge)}`);
    armNewest('review', x.body, `${x.label} (${review}). ${seats.join(', ')}`);
  }
  function armDraft(p) {
    const newest = window.PLAN_FILE.versionsOf(p).list.at(-1);
    const inputs = `saved picks, ${newest ? 'newest mockup ' + newest.name : 'no mockup'} and chat`;
    const warning = p.batch != null ? ' This replaces the existing draft.' : '';
    armOn('draft', p, `Draft the issues of plan ${p.id} from ${inputs}.${warning} No estimate. No review will start.`);
  }
  // One disposition of a finding of Review plan, at its click: body (PLAN_REVIEW.decideOf's: {finding, how, round,
  // decided, reason?}) recorded on the plan in view with `plan decide` on that round and count (POST
  // api/plans/<id>/decide), then the plan list read again, done(true when the host recorded it), the page drawn again,
  // and the function done returned, if any, run (the focus). The page stays busy (each disposition button off) until
  // that read ends, so the next click is on the finding as recorded. A refusal is an error line in the bar, and the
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
  // Preflight: `plan preflight` of the plan in view, sent at once (it files nothing, so it is not armed). Its answer is
  // a pass, or a refusal (409) with the batch validator's own line; any other answer (no host, a time limit) is no
  // answer of the validator, and goes to the bar. The host checks the plan as it is when the preflight runs, which may
  // be a later rev than the one shown: so the plan list is read again after the answer, and the answer is kept on the
  // same rev with unchanged artifacts and review. The bar still explains a concurrent accept.
  function preflight() {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy) return;
    const st = window.PLAN_FILE.stateOf(dr, p.id), rev = p.planRev, before = window.PLAN_FILE.preKey(p);
    dr.busy = true; dr.note = null;
    paint();
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/preflight`, { repo })
      .then((res) => res.text().then((t) => {
        const text = String(t || '').trim() || `The server answered ${res.status}.`;
        st.pre = null;
        if (!res.ok && res.status !== 409) { dr.note = { word: 'not checked', tone: 'bad', text }; return null; }
        return readNow(repo).then(() => {
          const r = readOf(repo), latest = plansIn(r).find((x) => x.id === p.id) || {}, now = latest.planRev;
          const key = window.PLAN_FILE.preKey(latest);
          const kept = !r.failed && now === rev && key === before;
          if (kept) st.pre = { rev, key, ok: res.ok, text };
          else if (!r.failed && now === rev) st.pre = { rev };
          if (kept) return;
          const why = r.failed ? `The Board could not read the plans again, so it kept no answer of the preflight (${r.failed}).`
            : now === rev ? 'The plan or review changed while Preflight ran. Run it again.'
            : `The plan changed from rev ${rev} to rev ${now} while Preflight ran, so its answer is not kept: run it again.`;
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
  const OTHER = '*other';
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
  function seatFor(holder, prop, role = prop) {
    const r = roleOf(role);
    if (!r) return null;
    if (!holder[prop]) holder[prop] = CT().planSeatMove(r, CT().planSeatOf(r), {});
    return { seat: holder[prop], cannot: CT().planRoster(r, holder[prop]).cannot || '' };
  }
  // Review seats share the Planner menu and also accept typed models on CLIs that support them.
  function seatEl(h, ctx, dr, key, name, at) {
    const role = roleOf(at.role), box = h('div', 'plan-seat'), { holder, prop } = at;
    box.append(h('strong', 'plan-seat-name', name));
    if (!seatFor(holder, prop, at.role)) { box.append(h('span', 'board-from', 'The build machine names no models yet.')); return box; }
    const seat = holder[prop], ro = CT().planRoster(role, seat), on = seat.cli && ro.clis.includes(seat.cli);
    const move = (change) => { holder[prop] = CT().planSeatMove(role, holder[prop], change); dr.armed = null; dr.note = null; paint(); };
    const opts = ro.clis.flatMap((cli) => CT().planRoster(role, { cli }).models.map((m) =>
      [cli + ' ' + m, `${cli[0].toUpperCase() + cli.slice(1)} · ${ctx.modelName(m, view.repo)}`]));
    for (const cli of ro.clis) {
      if (CT().planRoster(role, { cli }).typed) opts.push([cli + ' ' + OTHER, cli + ' · Other…']);
    }
    const value = seat.cli + ' ' + (ro.other ? OTHER : CT().bareModel(seat.cli, seat.model));
    if (ro.unlisted && !ro.typed && on) opts.unshift(['', 'Pick a model']);
    else if (!opts.some(([v]) => v === value)) opts.unshift([value, on ? seat.model + ' (not listed)' : seat.cli + ' (not installed)']);
    const model = select(h, `plan-${key}-model`, `${name} CLI and model`, opts, value);
    model.addEventListener('change', () => {
      const [cli, m] = model.value.split(' ');
      holder[prop] = { ...holder[prop], cli };
      move({ model: m === OTHER ? '' : m, other: m === OTHER });
    });
    box.append(model);
    if (ro.other) {
      const f = h('input', 'field plan-seat-other');
      f.type = 'text'; f.id = `plan-${key}-other`; f.value = seat.model; f.placeholder = `a ${seat.cli} model`;
      f.setAttribute('aria-label', `${name} model, not listed`);
      f.addEventListener('input', () => { holder[prop] = Object.assign({}, holder[prop], { model: f.value }); edited(); });
      // Its change (the field left) keeps the seat as the menus would at once, and draws the page after a held press,
      // so a click that left the field (Start plan, say) lands on the control it went down on.
      f.addEventListener('change', () => { holder[prop] = CT().planSeatMove(role, holder[prop], {}); const { repo } = view; afterPress(() => redraw(repo)); });
      box.append(f);
    }
    const effort = select(h, `plan-${key}-effort`, `${name} effort`, ro.efforts.length ? ro.efforts.map((e) => [e, e]) : [['', 'No effort']], seat.effort);
    effort.disabled = !ro.efforts.length;
    effort.addEventListener('change', () => move({ effort: effort.value }));
    box.append(effort);
    if (ro.cannot) box.append(ctx.chip(`Cannot start: ${ro.cannot}`, 'bad'));
    return box;
  }
  function plannerSeat(dr) {
    const role = roleOf();
    if (role) dr.planner ??= CT().planSeatMove(role, CT().planSeatOf(role), {});
    return role && dr.planner;
  }
  const sourceOf = (dr) => CT().PLAN_SOURCES.find(([k]) => k === dr.source) || CT().PLAN_SOURCES[0];  // the draft's source
  async function loadIssues() {
    const { repo } = view, dr = draftOf(repo);
    const request = { loading: true };
    dr.issues = request;
    paint();
    try {
      const res = await window.fetch(`api/plans/issues?repo=${encodeURIComponent(repo)}`);
      if (!res.ok) throw new Error((await res.text()).trim() || `The server answered ${res.status}.`);
      const data = await res.json();
      if (!Array.isArray(data?.issues)) throw new Error('Invalid issue list.');
      request.rows = CT().planRecords(data.issues);
    } catch (e) {
      request.error = `Could not load issues. ${e.message}`;
    }
    if (dr.issues !== request) return;
    request.loading = false;
    if (dr.source === 'issue') redraw(repo);
  }
  function plannerEl(h, ctx, dr, seat, id) {
    return window.PLAN_START.plannerEl(h, ctx, dr, seat, id, { role: roleOf(), view, select, paint });
  }
  // Start Planning runs the same revision check as confirmed actions.
  function start() {
    const { repo } = view, dr = draftOf(repo), got = CT().planStartBody(dr, roleOf()), list = readOf(repo).list;
    if (got.error) { dr.armed = null; dr.note = { word: 'not started', tone: 'bad', text: got.error }; paint(); return; }
    const b = got.body;
    if (dr.shots.length) b.shots = dr.shots.map(({ name, src }) => ({ name, data: src.split(',')[1] }));
    dr.armed = { act: 'start', id: null, rev: CT().planRevOf(list, null), label: `Start a new plan on ${b.cli} · ${b.model} · ${b.effort}`, body: b };
    confirm();
  }
  function screen(name, id = null, stage) {
    const dr = draftOf(view.repo);
    Object.assign(dr, { screen: name, open: id, wait: null, armed: null, reviewOpen: false, note: null, missing: null, listNotice: null });
    if (id) { dr.last = id; dr.sections[id] = stage ?? dr.sections[id] ?? 2; }
    if (id) followLive(view.repo);
    paint();
    const tab = dr.sections[id] === 'document' ? 'plan-document' : `plan-stage-${dr.sections[id]}`;
    view.ctx.focusInto(document.getElementById(id ? tab : name === 'new' ? dr.source === 'issue' ? 'gh-search' : 'plan-brief' : 'plan-project'));
  }
  function reviewDrawer(h, ctx, api) {
    const { dr } = api;
    const drawer = h('dialog', 'drawer plan-review-drawer');
    drawer.setAttribute('aria-label', 'Optional plan review');
    const close = (target) => {
      dr.reviewOpen = false;
      drawer.remove();
      ctx.focusInto(document.getElementById(target));
    };
    const dismiss = () => close('btn-open-drawer');
    drawer.addEventListener('cancel', dismiss);
    drawer.append(button(h, 'Close', 'btn', 'plan-review-close', false, dismiss),
      window.PLAN_REVIEW.el(h, ctx, { ...api, seat: seatFor, decide: decideFinding,
        review: (x) => { dr.reviewOpen = false; armReview(x); },
        seatEl: (hh, c, key, name, holder, prop, role) => seatEl(hh, c, dr, key, name, { holder, prop, role }),
        issues: () => close('plan-file-preview') }));
    return drawer;
  }
  function work(h, ctx, plan, r) {
    const dr = draftOf(view.repo), right = h('div', 'onboard-work');
    if (!plan) {
      right.append(bar(h, ctx, dr));
      return right;
    }
    const busy = dr.busy || inFlight(plan) || Boolean(r.failed || r.readOnly);
    let body;
    if (dr.sections[plan.id] === 'document') {
      const { repo } = view;
      const decisions = (id) => {
        if (id) window.PLAN_DEC.stateOf(dr, plan.id).active = id;
        dr.sections[plan.id] = 2;
        screen('work', plan.id);
      };
      const api = { plan, dr, busy, button, reread, repo, workspace: view.el, paint: () => redraw(repo), draft: armDraft, decision: decisions };
      const file = window.PLAN_FILE.el(h, ctx, { ...api, preflight, approve: approveVisible,
        review: () => { dr.reviewOpen = true; paint(); },
        update: () => armOn('update-issue', plan, `Replace the body of GitHub issue #${plan.issueNum} with the decisions and draft.`),
        resolve: (body, label) => armOn('file', plan, label, body),
        file: () => armOn('file', plan, plan.filing ? 'Finish the remaining work. Keep each issue already filed.' : `File the held issues of plan ${plan.id}`) });
      body = [file];
      if (dr.reviewOpen) body.push(reviewDrawer(h, ctx, api));
    } else {
      readTalk(view.repo, plan);
      body = [window.PLAN_DEC.el(h, ctx, { plan, dr, button, busy, talk: dr.talk[plan.id]?.messages,
        document: () => screen('work', plan.id, 'document'), run: more, pick: decide, custom: customize, turn, paint, go: (id) => {
          window.PLAN_DEC.stateOf(dr, plan.id).active = id;
          paint();
          ctx.focusInto(document.getElementById('plan-question'));
        } })];
    }
    right.append(...sharedEl(h, dr, plan), bar(h, ctx, dr), ...body);
    if (inFlight(plan)) window.PLAN_LIST.lockRun(right);
    return right;
  }
  function dropStaleArm(dr, r) {
    // A drop says why before the bar's answer, never in its place: that answer (a preflight's refusal, say) may show
    // nowhere else on the page.
    const drop = (text) => { dr.note = dr.note ? { ...dr.note, text: `${text} ${dr.note.text}` } : { word: 'not armed', tone: 'warn', text }; dr.armed = null; };
    if (r.readOnly || (r.failed && !dr.busy)) dr.armed = null;
    if (dr.armed && !CT().planArmedLive(dr.armed, r.list)) drop(`The plan changed since you armed "${dr.armed.label}" (now ${revWords(r.list, dr.armed.id)}). Arm it again.`);
    if (dr.armed?.act === 'file') {
      const plan = planOf(view.repo);
      const gate = plan && window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), dr.armed.body);
      if (!gate?.ok) drop(`File is no longer armed: ${gate?.why || 'No plan open.'}`);
    }
  }
  function studioEl(ctx, repo, dr, r, plan) {
    const h = ctx.h;
    const studio = h('div', 'plan-studio');
    studio.dataset.repo = repo;
    const api = { button, seatWords, select, screen, inFlight, repo, reread, refresh: () => redraw(repo), retry: () => { r.at = 0; load(repo); } };
    const openPlan = (id) => view?.repo === repo && screen('work', id);
    api.manage = (p, act, label, cls) => button(h, label, cls, `plan-${act}-${p.id}`,
      Boolean(dr.busy || r.failed || r.readOnly || CT().planBusy([p]) || (act === 'copy' && !CT().planCopyReady(p))),
      (event) => window.PLAN_LIST.confirm(h, ctx, button, repo, dr, p, reread, event.currentTarget, act, openPlan));
    const current = dr.screen === 'work' ? plan : null;
    const selected = current || (!dr.wait && window.PLAN_STATE.selected(dr, r.list));
    const seat = current ? dr.reseat[current.id] || current : plannerSeat(dr);
    const planner = plannerEl(h, ctx, dr, seat, current?.id);
    studio.append(window.PLAN_STATE.subbar(h, dr, selected, planner, button, screen));
    const stop = (p, s) => {
      dr.armed = { act: 'stop', id: p.id, rev: CT().planRevOf(r.list, p.id), label: `Stop plan ${p.id}, ${s.what}`, body: { ...s.body, rev: p.planRev } };
      confirm();
    };
    studio.append(...window.PLAN_ACTIONS.banners(h, ctx, selected, dr, r, { button, armOn, stop }));
    if (dr.screen !== 'work') {
      const form = h('div', 'onboard-work'), header = h('header', 'plan-intro');
      header.append(h('h1', null, 'Plans'), h('p', null, 'Start a new visual plan from an idea or an existing GitHub issue, paste reference screenshots, or edit, clone, archive, and manage saved plans.'));
      if (dr.screen === 'new') {
        const nav = h('div', 'row');
        nav.append(window.PLAN_LIST.picker(h, view, select), button(h, 'Discard draft', 'btn', 'plan-discard', dr.busy, () => {
          Object.assign(dr, fresh, { shots: [], shotError: '' });
          screen('list');
        }));
        studio.append(nav);
      }
      form.append(bar(h, ctx, dr), header, window.PLAN_START.el(h, ctx, { workspace: view.el, dr, seat, src: sourceOf(dr), loadIssues,
        blocked: !r.list || r.failed || r.readOnly, button, paint, edited, start, refresh: () => redraw(repo) }));
      if (plansIn(r).some(inFlight)) window.PLAN_LIST.lockRun(form);
      studio.append(form);
      if (dr.screen === 'list') studio.append(window.PLAN_LIST.renderList(h, ctx, view, r, api, dr));
      else if (r.failed || r.readOnly) window.PLAN_LIST.lock(studio, h, r, api);
    } else {
      studio.append(window.PLAN_ACTIONS.el(h, ctx, plan, api), work(h, ctx, plan, r));
      if (r.failed || r.readOnly) window.PLAN_LIST.lock(studio, h, r, api);
    }
    return studio;
  }
  // The workspace drawn again from the draft and the plan list: the focus stays on the control it was on.
  function paint() {
    const { el, ctx, repo } = view, dr = draftOf(repo), r = readOf(repo), plan = planOf(repo);
    dropStaleArm(dr, r);
    if (dr.open && !dr.wait && (!plan || plan.deletedAt)) {
      dr.missing = dr.open;
      dr.screen = 'list';
      dr.open = null;
      dr.armed = null;
    }
    view.drawnRepos = JSON.stringify(view.repos);
    const a = document.activeElement, was = el.contains(a) ? a.id : null;
    const caret = was && typeof a.selectionStart === 'number' ? [a.value, a.selectionStart, a.selectionEnd, a.selectionDirection] : null;
    const restoreIssues = window.PLAN_FILE.hold(el);
    const studio = studioEl(ctx, repo, dr, r, plan);
    const previous = el.querySelector('[data-choice]'), comparison = studio.querySelector('[data-choice]');
    const same = previous && comparison && previous.dataset.choice === comparison.dataset.choice;
    const left = same && previous.scrollLeft;
    el.replaceChildren(studio);
    const drawer = studio.querySelector('.plan-review-drawer');
    if (drawer?.showModal) drawer.showModal();
    else if (drawer) drawer.open = true;
    restoreIssues();
    if (same) comparison.scrollLeft = left;
    restoreFocus(ctx, was, caret);
  }
  function restoreFocus(ctx, was, caret) {
    const b = was ? document.getElementById(was) : null;
    if (!b) return;
    ctx.focusQuiet(b);
    if (caret && typeof b.selectionStart === 'number' && b.value === caret[0]) b.setSelectionRange(caret[1], caret[2], caret[3]);
  }
  function setView(el, data, ctx, global, choice) {
    const local = choice || (view?.global === global && view.repo);
    const { repos, repo, d } = CT().planProject(data, global, local);
    const host = window.DASH_APP.partData('health')?.host;
    const machine = host?.local ? 'local' : host?.name;
    const same = view && view.el === el && view.repo === repo && view.global === global && view.machine === machine && d;
    if (view && !same) draftOf(view.repo).armed = null;
    const drawnRepos = same ? view.drawnRepos : null;
    view = { el, ctx, repo, d, global, repos, machine, drawnRepos, choose: (name) => {
      if (draftOf(repo).screen === 'new') Object.assign(draftOf(name), { screen: 'new', open: null, wait: null, armed: null });
      show(el, data, ctx, name);
    } };
  }
  // A draw, of a new Rules part or of the same one again (same: a snapshot that changed nothing, or the tab opened
  // again, or of a new Health part): the plan list is read again when it is READ_MS old, and the workspace drawn
  // when the project list changes. Otherwise a field keeps its caret.
  function show(el, data, ctx, choice) {
    const global = ctx.project(data)?.repo;
    if (!CT() || !global) return;
    setView(el, data, ctx, global, choice);
    const { repo, d, drawnRepos: drawn } = view;
    if (!d) {
      const why = ctx.askRules(repo, Boolean(choice));
      el.replaceChildren(window.PLAN_LIST.picker(ctx.h, view, select),
        ctx.state(why ? 'error' : 'loading', why ? 'Could not read plans' : 'Reading plans…', why || ''));
      if (why) el.append(button(ctx.h, 'Retry list', 'btn', 'plan-retry', false, () => view.choose(repo)));
      return;
    }
    load(repo);
    if (!readOf(repo).busy) tick();  // a read started here sets the timer as it ends
    if (!shows(el, repo) || JSON.stringify(view.repos) !== drawn) paint();
  }
  window.DASH_APP.panel({
    id: 'plan',
    title: 'Plan',
    size: 'full',
    widths: ['full'],
    tab: 'plan',
    // The Plan picker can select another project without changing the Board filter.
    part: 'rules',
    // A host change invalidates pending confirmations in setView().
    reads: ['health'],
    rows: 'all',
    isEmpty: () => false,
    empty(el) { el.replaceChildren(); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    tick: window.PLAN_ACTIONS.tick,
    render: show,
    same: show,
  });
})();
