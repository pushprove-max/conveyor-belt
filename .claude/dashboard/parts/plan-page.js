// SPDX-License-Identifier: Apache-2.0
// 1. Brief, 2. Decisions, 3. Draft & Review and 4. Preflight & File share a project draft and a polling timer.
(() => {
  'use strict';
  const READ_MS = 30000;  // a project's plan list is read again on a draw at most this often
  const FAST_MS = 2000, SLOW_MS = 30000;  // the page's own timer reads it this often while something runs (CT_SHELL.planBusy), else
  const LOG_MS = 2000;  // a planner turn's log is read again this often while it has no end
  const { draftOf, readOf, discardDraft } = window.PLAN_STATE;
  let view = null;
  const CT = () => window.CT_SHELL;
  const planOf = (repo) => CT().planInView(readOf(repo).list, draftOf(repo).open);  // the plan the workspace shows
  const inFlight = (plan) => Boolean(plan?.live);
  const isDocStage = (stage) => stage === 'document' || stage === 'file';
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
        const prevList = r.list;
        r.readOnly = res.headers?.get('X-Plan-Access') !== 'write';
        r.list = list;
        r.failed = null;
        const dr = draftOf(repo);
        if (dr.wait && r.list.some((x) => x && x.id === dr.wait)) { dr.wait = null; dr.waitBrief = ''; }  // the started plan is read: no more wait
        notifyCompleted(repo, prevList, list);
      }).catch((e) => { r.failed = (e && e.message) || String(e); })
      .finally(() => { r.at = Date.now(); });
  }
  // The project's plan list, read when it has none or is READ_MS old; the page is drawn again once it comes, if it
  // still shows that project's workspace, a run live in it is followed (followLive()), and the page's timer is set again
  // from the list read (tick()). A read asked for again while one runs (after a start) runs once it ends.
  function load(repo) {
    const r = readOf(repo);
    if (r.busy || (view?.repo === repo && view.missingHost)) return;
    if ((r.at && Date.now() - r.at < READ_MS) || typeof window.fetch !== 'function') return;
    r.busy = true;
    readNow(repo).finally(() => {
      r.busy = false;
      const missing = view?.repo === repo && view.missingHost;
      if (r.again && !missing) { r.again = false; r.at = 0; load(repo); } else { if (missing) r.again = false; (r.waits || []).splice(0).forEach((fn) => fn()); }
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
  // Keep polling away from Plan while a plan, review or filing runs, on another visible tab or while hidden with Notify when done checked.
  const watchAway = () => {
    const dest = document.documentElement.dataset.ctDest;
    return Boolean(view && (view.el.isConnected || (dest && dest !== 'plan'))
      && (!document.hidden || draftOf(view.repo).notifyWhenDone)
      && (draftOf(view.repo).filingPending || CT().planBusy(readOf(view.repo).list)));
  };
  let paste;
  function bindPaste(handler) {
    if (paste) document.removeEventListener('paste', paste);
    paste = handler;
    if (paste && inView()) document.addEventListener('paste', paste);
  }
  let gen = 0, timer = null, ticking = false;  // gen: each set or stop of the timer; a timer of an older one does nothing
  function halt() {
    gen += 1; ticking = false;
    if (timer !== null) window.clearTimeout(timer);
    timer = null;
  }
  // The timer set again: the list of the project in view read FAST_MS after the last read ended while something of it
  // runs, else SLOW_MS after. A
  // read in flight is not started again: its end sets the timer (load()). Out of view, the timer stops unless a run is live on another visible tab.
  function tick() {
    halt();
    if ((!inView() && !watchAway()) || view?.missingHost || typeof window.fetch !== 'function') return;
    const g = gen, { repo } = view, r = readOf(repo);
    const every = draftOf(repo).filingPending || CT().planBusy(r.list) ? FAST_MS : SLOW_MS;
    ticking = true;
    timer = window.setTimeout(() => {
      if (g !== gen) return;
      timer = null;
      if ((!inView() && !watchAway()) || view.repo !== repo || Date.now() - r.at < every) return tick();
      if (!r.busy) { r.at = 0; load(repo); }
    }, Math.max(0, every - (Date.now() - r.at)));
  }
  // Plan left, or the document hidden: stop unless watchAway() keeps polling. Back in view or watching away again: read now so the timer restarts.
  function seenAgain() {
    bindPaste(paste);
    if (!inView() && !watchAway()) return halt();
    if (ticking) return;
    const r = readOf(view.repo);
    if (!r.busy) { r.at = 0; load(view.repo); }
  }
  function openCompleted(repo, item) {
    if (!view) return;
    if (view.repo !== repo && typeof view.choose === 'function') view.choose(repo);
    if (document.documentElement.dataset.ctDest && document.documentElement.dataset.ctDest !== 'plan') view.ctx.setTab('plan', true);
    if (view.repo === repo) screen('work', item.id, item.stage);
  }
  function toggleNotify(on) {
    const dr = draftOf(view.repo);
    dr.notifyWhenDone = Boolean(on);
    if (dr.notifyWhenDone && typeof window.Notification === 'function'
      && window.Notification.permission === 'default'
      && typeof window.Notification.requestPermission === 'function') {
      try { Promise.resolve(window.Notification.requestPermission()).catch(() => {}); } catch { /* silent fallback */ }
    }
    paint();
  }
  function notifyCompleted(repo, prevList, nextList) {
    const done = CT().planCompletedRuns(prevList, nextList);
    if (!done.length || !view) return;
    const dr = draftOf(repo), seen = (dr.notified ||= new Set()), { ctx } = view, h = ctx.h;
    for (const item of done) {
      const key = `${item.id}:${item.kind}:${item.run}:${item.state}`;
      if (seen.has(key)) continue;
      seen.add(key);
      if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.toast === 'function') {
        const label = ctx.text.fill(h('span'), item.message, '', new Set(), 'title');
        window.CT_OVERLAYS.toast(label, item.tone, () => openCompleted(repo, item), 8000, 'Open');
      }
      if (dr.notifyWhenDone && typeof window.Notification === 'function' && window.Notification.permission === 'granted') {
        try {
          const n = new window.Notification(item.message, { body: `${repo} · ${item.title}`, tag: `plan-${item.id}-${item.kind}-${item.run}` });
          n.onclick = () => { openCompleted(repo, item); n.close?.(); };
        } catch { /* fall back silently to the in-Board toast */ }
      }
    }
  }
  document.addEventListener('visibilitychange', seenAgain);
  if (typeof window.MutationObserver === 'function') new window.MutationObserver(seenAgain).observe(document.documentElement, { attributes: true, attributeFilter: ['data-ct-dest'] });
  // The plan list read now, not at its next READ_MS: after a start, a resume, a stop or a pick. A promise that ends
  // once a read started after this call ends (a read in flight now may hold the list from before), or at once with no
  // fetch.
  function reread(repo) {
    const r = readOf(repo);
    return new Promise((done) => {
      if (!r.busy && (typeof window.fetch !== 'function' || (view?.repo === repo && view.missingHost))) return done();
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
  // The line under the planner of a plan whose newest run's start event has sharedAccount: that run shares a Claude
  // account with the cards because every account on the host can hold them back. Of a live run's start event read (readLog(), kept with its run) and the
  // plan list's sharedAccount (lib/planrun.sh planshared(), of the list's run), the newer run says it: the line stays
  // after a reload, and the event of a run that ended says nothing of a run started since.
  const sharedOnOf = (dr, plan) => {
    if (!plan) return false;
    const ev = dr?.shared && Object.prototype.hasOwnProperty.call(dr.shared, plan.id) ? dr.shared[plan.id] : null;
    return ev && ev.run >= (Number.isInteger(plan.run) ? plan.run : 0) ? Boolean(ev.on) : plan.sharedAccount === true;
  };
  const sharedEl = (h, dr, plan) => (sharedOnOf(dr, plan)
    ? [h('p', 'board-from plan-shared', 'This plan spends the same Claude usage limit as the cards.')] : []);
  // ---- the one bar of the page: the armed action's confirmation, the selected plan's live jobs, and the last answer ----
  const plansIn = (r) => (Array.isArray(r.list) ? r.list.filter((p) => p && typeof p === 'object' && typeof p.id === 'string') : []);
  // The plan an action is armed on, in words: a resume's or a stop's own plan, a start's newest plan.
  function revWords(list, id) {
    const p = (Array.isArray(list) ? list : []).find((x) => x && typeof x === 'object' && (id ? x.id === id : true));
    return p ? `plan ${p.id} at rev ${p.planRev}` : 'no plan yet';
  }
  // The host checks both the revision and the exact run or round after the Board's last read.
  function armOn(act, p, label, body = {}, more = {}) {
    if (act !== 'resume') return armNewest(act, { ...body, rev: p.planRev }, label, more);
    const dr = draftOf(view.repo);
    const got = window.PLAN_ACTIONS.resumeArm(p, dr, roleOf(), label, body, more);
    if (got.error) { dr.armed = null; say(view.repo, 'error', got.error, p.id); return paint(); }
    armNewest(got.act, got.body, got.label, got.more);
  }
  function dismissNote() {
    const dr = draftOf(view.repo);
    if (!dr.note) return;
    dr.note = null;
    rebar();
  }
  function scrollBar(dr) {
    const note = dr.note || null;
    const fresh = note !== view.seenNote;
    view.seenNote = note;
    if (!fresh || note?.tone !== 'bad') return;
    const box = view.el.querySelector('#plan-bar');
    if (!box || box.hidden) return;
    const vh = window.innerHeight || document.documentElement?.clientHeight || 0;
    if (window.PLAN_ACTIONS.barOffScreen(box.getBoundingClientRect(), vh)) box.scrollIntoView?.({ block: 'nearest' });
  }
  const budgetHost = () => ({ ctx: view.ctx, repo: view.repo, dr: draftOf(view.repo), r: readOf(view.repo), planOf, roleOf, reread, send, say, paint, redraw });
  function bar(h, ctx, dr) {
    const locked = Boolean(dr.busy || readOf(view.repo).failed || readOf(view.repo).readOnly || view?.missingHost);
    return window.PLAN_ACTIONS.bar(h, ctx, dr, planOf(view.repo), view.repo, { button, armOn, screen, confirm, disarm, dismissNote, seatWords, inFlight, locked, openBudget: (p, mode, from) => window.PLAN_ACTIONS.openBudget(budgetHost(), p, mode, from) });
  }
  // The bar drawn again in place: an edit of the brief or a field keeps its caret.
  function rebar() {
    const old = document.getElementById('plan-bar'), { ctx, repo } = view, dr = draftOf(repo);
    if (!old || !view.el.contains(old)) return;
    old.replaceWith(bar(ctx.h, ctx, dr));
    scrollBar(dr);
    if (view.renderParts) {
      view.renderParts.draft.armed = armedSnap(dr.armed);
      view.renderParts.draft.note = noteSnap(dr.note);
      view.renderSig = JSON.stringify(view.renderParts);
    }
  }
  // An edit of the draft: the action armed on what it was, and the answer to the last one, go.
  function edited() {
    const dr = draftOf(view.repo);
    dr.discardConfirm = false;
    dr.startError = '';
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
    if (dr.busy || r.readOnly || r.failed || view?.missingHost) return;
    a.from = document.activeElement.id;
    dr.armed = a; dr.note = null;
    paint();
    view.ctx.focusQuiet(document.getElementById('plan-confirm'));
  }
  // Confirm and run: the plan list read again first (the one kept may be up to READ_MS old), then the armed action sent
  // only while the plan it was armed on keeps its rev there (paint drops it, and says why, when it does not). An action
  // disarmed or armed anew while the list is read is not sent.
  function confirm() {
    const { repo } = view, dr = draftOf(repo), a = dr.armed;
    if (!a || dr.busy) return;
    const r = readOf((a.act === 'start' && a.repo) || repo);
    dr.busy = true; dr.note = null;
    paint();
    reread((a.act === 'start' && a.repo) || repo).then(() => {
      dr.busy = false;
      if (dr.armed !== a) return redraw(repo);
      if (r.failed) { dr.armed = null; dr.note = { word: 'not sent', tone: 'bad', text: `The Board could not read the plans again, so it sent nothing: ${r.failed}` }; return redraw(repo); }
      if (r.readOnly || view?.missingHost) { dr.armed = null; return redraw(repo); }
      if (a.act === 'file') dropStaleArm(dr, r);
      if (dr.armed !== a || !CT().planArmedLive(a, r.list)) return redraw(repo);
      dr.armed = null;
      send(repo, a);
    });
  }
  const SAID = { start: 'Started', resume: 'Resumed', step: 'Sent a turn to', draft: 'Started the draft of the issues of' };
  const WORD = { stop: 'stopped', file: 'filed', step: 'sent', 'update-issue': 'updated' };
  function tagReview(note, a) {
    if (a.act !== 'review') return;
    const started = /^conveyor: plan (\S+): review round ([1-9]\d*) started$/.exec(note.text);
    if (!started || started[1] !== a.id) return;
    const round = Number(started[2]);
    if (Number.isSafeInteger(round)) note.forRound = { id: a.id, round };
  }
  function send(repo, a) {
    const { ctx } = view, dr = draftOf(repo), postRepo = (a.act === 'start' && a.repo) || repo;
    const path = a.act === 'start' ? 'api/plans' : `api/plans/${encodeURIComponent(a.id)}/${a.act}`;
    const tell = (word, tone, text) => { dr.note = { word, tone, text }; };
    const sent = { brief: dr.brief, record: dr.record };  // what a start sends: openTaken() clears only that
    dr.busy = true; dr.note = null;
    if (a.act === 'file') { dr.filingPending = true; tick(); }
    redraw(repo);
    ctx.post(path, Object.assign({ repo: postRepo }, a.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, status: res.status, t: String(t || '').trim() })))
      .then(({ ok, status, t }) => {
        if (!ok) {
          if (a.retryRun) (dr.refusedRetry ||= {})[a.id] = a.retryRun;
          return tell('refused', 'bad', t || `The server answered ${status}.`);
        }
        let j;
        try { j = JSON.parse(t); } catch { j = null; }
        const run = j && typeof j.plan === 'string' && Number.isInteger(j.run) && SAID[a.act];
        if ((a.act === 'start' || a.act === 'step') && (!run || !j.plan || (a.id && j.plan !== a.id))) {
          tell('unknown', 'bad', 'Check Saved plans before you retry. The reply did not identify the run.');
          return;
        }
        applyTaken(repo, postRepo, dr, a, { j, run, status, t, sent, tell });
      }, (e) => { tell('unknown', 'bad', `Check the plan before you retry. The Board lost the reply: ${e.message || e}`); })
      .finally(async () => {
        dr.filingPending = false;
        await reread(postRepo);
        dr.busy = false;
        redraw(view.repo);
      });
  }
  function applyTaken(repo, postRepo, dr, a, { j, run, status, t, sent, tell }) {
    const sameRepo = postRepo === repo;
    const targetDr = sameRepo ? dr : draftOf(postRepo);
    if (a.act === 'start' && !sameRepo) {
      Object.assign(dr, CT().planStartLeft(dr, sent));
      dr.shots = []; dr.shotError = ''; dr.startRepo = '';
    }
    openTaken(targetDr, a, j, sameRepo ? sent : null, status);
    if (a.act === 'start') {
      if (sameRepo) redraw(repo);
      else view.ctx.steer?.(postRepo);
    }
    if (run) {
      followTaken(postRepo, targetDr, a, j);
      targetDr.note = { word: WORD[a.act] || 'started', tone: 'ok', text: `${SAID[a.act]} plan ${j.plan}, run ${j.run}.`,
        forRun: { id: j.plan, run: j.run } };
    } else {
      tell(WORD[a.act] || 'started', 'ok', t || 'Done.');
      tagReview(dr.note, a);
    }
  }
  function followTaken(repo, dr, a, j) {
    if (a.reseat && dr.reseat[a.id] === a.reseat) delete dr.reseat[a.id];  // the plan keeps the seat now
    follow(repo, j.plan, j.run);
  }
  function clearSentCustom(custom, sentCustom) {
    if (!custom || !sentCustom) return;
    for (const [did, val] of Object.entries(sentCustom)) {
      if (Object.hasOwn(custom, did) && custom[did] === val) delete custom[did];
    }
  }
  function clearTakenDraft(dr, a, status) {
    const dec = dr.dec?.[a.id];
    if (a.act === 'review' && dec) dec.stale = false;
    if (status !== 202) return;
    if (a.act === 'draft') {
      if (a.body.message) delete dr.reviseText[a.id];
      if (dec && !a.hadReview) dec.stale = false;
    } else if (a.act === 'step') {
      clearSentCustom(dec?.custom, a.sentCustom);
    }
  }
  // The plan the workspace opens after the server took act, from its answer j (null when not JSON). A start clears the
  // brief and record it sent (sent), and keeps them when they were changed since (CT_SHELL.planStartLeft).
  function openTaken(dr, a, j, sent, status) {
    clearTakenDraft(dr, a, status);
    const id = j && typeof j.plan === 'string' ? j.plan : null;
    // The workspace goes to the plan the start made, by the id the server returned: the list's newest can be another
    // plan, as two plans started in one second tie on created.
    // Until a list read holds it (dr.wait), the workspace shows a starting state instead of the list's newest, an
    // older plan. The page then opens Decisions.
    if (a.act === 'start' && id) {
      if (sent) { Object.assign(dr, CT().planStartLeft(dr, sent)); dr.shots = []; dr.shotError = ''; dr.startRepo = ''; }
      dr.screen = 'work'; dr.open = id; dr.last = id; dr.wait = dr.open;
      dr.waitBrief = typeof a.body?.message === 'string' ? a.body.message : '';
      dr.sections[id] = 2;
    }
    else if (a.act === 'resume' && id) dr.open = id;
  }
  function say(repo, role, text, id) {
    const dr = draftOf(repo);
    if (!id || dr.open === id) dr.note = { word: role, tone: 'bad', text };
  }
  function more() {
    const p = planOf(view.repo), D = window.PLAN_DEC;
    const d = D.activeOf(D.stateOf(draftOf(view.repo), p.id), D.decisionsOf(p).list);
    armOn('step', p, `Ask the planner for 4 more visual options of ${d.id}`,
      { message: `Give 4 more visual options for decision ${d.id}, up to 8 total. Keep the existing options and update the comparison rows.` });
  }
  function turn(text, title, sentCustom) {
    const { repo } = view, dr = draftOf(repo), p = planOf(repo), why = turnCannot(p, dr);
    if (why) { say(repo, 'error', why); return paint(); }
    const s = dr.reseat[p.id], body = { rev: p.planRev, message: text };
    if (!s) {
      const ro = CT().planRoster(roleOf(), p);
      if (!ro.typed && ro.cannot) { say(repo, 'error', `The Planner cannot start: ${ro.cannot}.`); return paint(); }
    } else {
      const got = CT().planSeatSent(s, roleOf(), 'Planner', 'send');
      if (got.error) { say(repo, 'error', got.error); return paint(); }
      body.seat = got.seat;
    }
    armNewest('step', body, `Send on ${seatWords(s || p)}?`, { choices: true, title, reseat: s, sentCustom });
  }
  function revise(text) {
    const { repo } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy || !text.trim()) return;
    const D = window.PLAN_DEC;
    if (D.unsentCustom(D.stateOf(dr, p.id), D.decisionsOf(p).list).length) return armDraft(p, text);
    dr.armed = null;
    const reseat = dr.reseat[p.id], got = CT().planDraftBody(p, reseat, roleOf(), text);
    if (got.error) { say(repo, 'error', got.error, p.id); return paint(); }
    send(repo, { act: 'draft', id: p.id, body: got.body, reseat, hadReview: D.staleKind(p) === 'review' });
  }
  // Why a planner turn cannot be sent to plan p now (draft dr), else null.
  const turnCannot = (p, dr) => (!p ? 'Start or resume a plan first: a question goes to its planner.'
    : dr.live ? 'The planner is still writing its answer: wait for it, or stop it.' : null);
  // Follow the run for account warnings, live activity events and refresh the list as soon as the run ends.
  function follow(repo, id, n) {
    const dr = draftOf(repo);
    if (!dr.cursor) dr.cursor = {};
    if (dr.liveEvents?.[id]?.run !== n) (dr.liveEvents ||= {})[id] = { run: n, items: [] };
    dr.live = { id, run: n, cursor: dr.cursor[id] || 0 };
    readLog(repo, dr.live);
  }
  function followLive(repo) {
    const dr = draftOf(repo), p = planOf(repo);
    if (!p || (view?.repo === repo && view.missingHost) || p.state !== 'running' || !Number.isInteger(p.run) || p.run < 1
      || (dr.live && dr.live.id === p.id && dr.live.run === p.run) || (dr.ran && dr.ran[p.id] === p.run)) return;
    follow(repo, p.id, p.run);
  }
  function readLog(repo, live) {
    const dr = draftOf(repo), missing = () => view?.repo === repo && view.missingHost;
    const clear = () => { if (window.PLAN_ACTIONS.dropLive(dr, live)) redraw(repo); };
    const reading = () => dr.live === live && !missing(), stop = (text) => {
      if (dr.live === live) dr.live = null;
      if (text) say(repo, 'error', text, live.id);
      else if ((dr.note?.forRun?.id === live.id && dr.note.forRun.run === live.run) || dr.note?.forLog === live) dr.note = null;
      redraw(repo);
      // The last answer can reach the log before the list shows a new revision.
      if (dr.talk[live.id]) dr.talk[live.id].at = null;
      reread(repo);
    };
    if (missing()) return clear();
    if (!reading() || typeof window.fetch !== 'function') return;
    window.fetch(`api/plans/${encodeURIComponent(live.id)}/log?repo=${encodeURIComponent(repo)}&cursor=${live.cursor}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (missing()) return clear();
        if (!reading()) return;
        if (!j || !Array.isArray(j.events) || !Number.isInteger(j.cursor) || j.cursor < live.cursor) throw new Error('the server gave no log of the shape the Board reads');
        const mine = j.events.filter((e) => e && typeof e === 'object' && e.run === live.run);
        live.cursor = j.cursor; dr.cursor[live.id] = j.cursor;
        const cleared = dr.note?.forLog === live;
        if (cleared) dr.note = null;
        const was = window.PLAN_ACTIONS.started(dr, live, mine);
        const evChanged = window.PLAN_ACTIONS.keepEvents(dr, live, mine);
        const end = mine.find((e) => e.kind === 'end');
        if (end) {
          (dr.ran = dr.ran || {})[live.id] = live.run;
          return stop(end.state === 'done' ? null : `The run ended ${typeof end.state === 'string' ? end.state : 'with no answer'}${typeof end.reason === 'string' && end.reason ? `: ${end.reason}` : ''}.`);
        }
        window.setTimeout(() => readLog(repo, live), j.more ? 0 : LOG_MS);
        if (cleared || evChanged || was !== ((dr.shared[live.id] || {}).on === true)) redraw(repo);
      })
      .catch((e) => {
        if (missing()) return clear();
        if (!reading()) return;
        const text = `The Board could not read the planner's answer: ${(e && e.message) || e}`;
        const r = readOf(repo), inList = plansIn(r).find((x) => x.id === live.id);
        if ((inList && Number.isInteger(inList.run) && inList.run >= live.run && inList.state !== 'running')
          || (!inList && !dr.wait && Array.isArray(r.list) && !r.failed)) return stop(text);
        if (!dr.note || dr.note.forLog === live) {
          say(repo, 'error', text, live.id);
          if (dr.note && dr.note.text === text) dr.note.forLog = live;
          redraw(repo);
        }
        window.setTimeout(() => readLog(repo, live), LOG_MS);
      });
  }
  // Saved turns supply the estimate for More options on older plans.
  function readTalk(repo, plan) {
    const dr = draftOf(repo), at = plan ? `${plan.planRev}|${plan.state}` : '';
    if (!plan || (view?.repo === repo && view.missingHost) || (dr.talk[plan.id] && dr.talk[plan.id].at === at) || typeof window.fetch !== 'function') return;
    const { id } = plan, was = dr.talk[id] || { messages: null, failed: false }, token = { at, messages: was.messages, failed: was.failed };
    dr.talk[id] = token;
    window.fetch(`api/plans/${encodeURIComponent(id)}/talk?repo=${encodeURIComponent(repo)}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (dr.talk[id] !== token) return;
        if (!j || !Array.isArray(j.messages)) throw new Error('the server gave no talk of the shape the Board reads');
        dr.talk[id] = { at, messages: j.messages, failed: false };
        const p = view && view.repo === repo ? planOf(repo) : null, more = p && p.id === id ? document.getElementById('plan-more') : null;
        if (more) more.title = window.PLAN_DEC.moreText(view.ctx, j.messages, p, dr.reseat[p.id] || p);
      })
      .catch((e) => {
        if (dr.talk[id] !== token) return;
        dr.talk[id] = { at: null, messages: token.messages, failed: true };
        if (!token.failed) say(repo, 'error', `The Board could not read the saved talk of plan ${id}: ${(e && e.message) || e}`, id);
      });
  }
  // ---- Decisions (parts/plan-decisions.js) ----
  // The decision id of the plan in view (of plan pid in the plan list, with pid), its state in the draft and the
  // decisions read: null with no plan.
  function decOf(id, pid, repo = view.repo) {
    const D = window.PLAN_DEC, dr = draftOf(repo);
    const p = pid ? plansIn(readOf(repo)).find((x) => x.id === pid) || null : planOf(repo);
    if (!p) return null;
    const list = D.decisionsOf(p).list;
    return { D, dr, p, list, st: D.stateOf(dr, p.id), d: list.find((x) => x.id === id) || null };
  }
  const pickApi = () => ({ decOf, planOf, plansIn, inFlight, say, redraw, reread });
  const decide = (id, o, fresh, target = view) => (target?.missingHost ? undefined : window.PLAN_PICKS.decide(pickApi(), id, o, fresh, target));
  const pickRecommended = (target = view) => (target?.missingHost ? undefined : window.PLAN_PICKS.pickRecommended(pickApi(), target));
  // The change typed to decision id's option: marks an existing draft or review stale (the stage is drawn again to say
  // so the first time; else only the bar, so the field keeps its caret).
  function customize(id, s) {
    const x = decOf(id), was = x && x.D.staleNotice(x.p, x.st);
    if (!x || !x.d || !x.D.custom(x.st, x.d, s, x.p)) return;
    if (!was && x.D.staleNotice(x.p, x.st)) { x.dr.armed = null; x.dr.note = null; paint(); } else edited();
  }
  // Action act with body, armed with label on the planRev of the plan in view; more: other keys of the action.
  function armNewest(act, body, label, more = {}) {
    const r = readOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    arm({ ...more, act, id: p.id, rev: CT().planRevOf(r.list, p.id), words: revWords(r.list, p.id), label, body });
  }
  function goDecision(id) {
    const dr = draftOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    window.PLAN_DEC.stateOf(dr, p.id).active = id;
    paint();
    view.ctx.focusInto(document.getElementById('plan-question'));
  }
  const PLAN_KEY_FIELD = 'input, textarea, select, [contenteditable]:not([contenteditable="false"])';
  const PLAN_KEY_MODAL = '#overlay-bg:not([hidden]), dialog[open]';
  // Plan Decisions keyboard shortcuts: Alt+1 to Alt+8 pick an option by e.code (the same key on every layout), and
  // ArrowLeft / ArrowRight step between decisions. Only while Plan shows Decisions, outside fields and open overlays/dialogs.
  document.addEventListener('keydown', (e) => {
    const dest = document.documentElement.dataset.ctDest;
    if (!view || !view.el.isConnected || (dest && dest !== 'plan')) return;
    const act = window.PLAN_DEC.decisionKeyAction(e);
    if (!act) return;
    if (e.target && e.target.closest && e.target.closest(PLAN_KEY_FIELD)) return;
    if (document.querySelector(PLAN_KEY_MODAL)) return;
    const decEl = view.el.querySelector('.plan-decisions');
    if (!decEl || decEl.closest('[hidden]')) return;
    if (act.kind === 'pick') {
      const b = decEl.querySelector(`[data-opt="${act.option}"]`);
      if (!b || b.closest('[hidden]')) return;
      e.preventDefault();
      b.click();
      return;
    }
    const p = planOf(view.repo);
    if (!p) return;
    const D = window.PLAN_DEC, list = D.decisionsOf(p).list, cur = D.activeOf(D.stateOf(draftOf(view.repo), p.id), list);
    const target = act.delta < 0 ? D.prevOf(list, cur) : D.nextOf(list, cur);
    if (!target) return;
    e.preventDefault();
    goDecision(target.id);
  });
  function armDraft(p, message) {
    const { repo } = view, dr = draftOf(repo);
    const got = window.PLAN_ACTIONS.draftArm(p, dr, roleOf(), message);
    if (got.error) { dr.armed = null; say(repo, 'error', got.error, p.id); return paint(); }
    armOn(got.act, p, got.label, got.body, got.more);
  }
  // Read the recorded disposition before enabling the next decision.
  function decideFinding(body) {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy) return;
    const fail = (why) => { say(repo, 'error', `${body.finding} was not recorded: ${why}`, p.id); };
    dr.busy = true; dr.note = null;
    redraw(repo);
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/decide`, Object.assign({ repo }, body))
      .then((res) => res.text().then((t) => {
        if (!res.ok) return fail(String(t || '').trim() || `the server answered ${res.status}`);
      }), (e) => fail(`the Board could not reach the server: ${(e && e.message) || e}`))
      .finally(async () => { await reread(repo); dr.busy = false; redraw(repo); });
  }
  // Preflight: `plan preflight --rev <rev>` of the plan in view, sent at once (it files nothing, so it is not armed).
  // Its answer is a pass, or a refusal (409) with the host's own line; any other answer (no host, a time limit) is no
  // answer of the validator, and goes to the bar. The host checks rev under the plan lock; the plan list is also read
  // again after the answer so the answer is kept only on the same rev with unchanged artifacts and review.
  function preflight() {
    const { repo, ctx } = view, dr = draftOf(repo), p = planOf(repo);
    if (!p || dr.busy) return;
    const st = window.PLAN_FILE.stateOf(dr, p.id), rev = p.planRev, before = window.PLAN_FILE.preKey(p);
    dr.busy = true; dr.note = null; st.running = true;
    paint();
    return ctx.post(`api/plans/${encodeURIComponent(p.id)}/preflight`, { repo, rev })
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
          if (kept) return res.ok && latest;
          const why = r.failed ? `The Board could not read the plans again, so it kept no answer of the preflight (${r.failed}).`
            : now === rev ? 'The plan or review changed while Preflight ran. Run it again.'
            : `The plan changed from rev ${rev} to rev ${now} while Preflight ran, so its answer is not kept: run it again.`;
          dr.note = { word: res.ok ? 'not kept' : 'refused', tone: res.ok ? 'warn' : 'bad', text: `${why} Preflight said: ${text}` };
        });
      }), (e) => { st.pre = null; dr.note = { word: 'not sent', tone: 'bad', text: `The Board could not reach the server: ${(e && e.message) || e}` }; })
      .finally(() => { st.running = false; dr.busy = false; redraw(repo); });
  }
  // Your yes to the visible change of issue at of the plan in view, kept on its wording now (text).
  function approveVisible(at, text) {
    const dr = draftOf(view.repo), p = planOf(view.repo);
    if (!p) return;
    window.PLAN_FILE.stateOf(dr, p.id).yes[at] = text;
    paint();
    view.ctx.focusQuiet(document.getElementById('plan-file'));
  }
  function plannerSeat(dr) {
    const role = roleOf();
    if (role) dr.planner ??= CT().planSeatMove(role, CT().planSeatOf(role), {});
    return role && dr.planner;
  }
  const activeSeat = (dr, plan) => {
    const current = dr.screen === 'work' ? plan : null;
    return current ? dr.reseat[current.id] || current : plannerSeat(dr);
  };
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
    const { repo, steering, repos } = view;
    window.PLAN_START.armStart({ repo, projectRepos: steering ? repos : null, dr: draftOf(repo), role: roleOf(), readOf, reread, paint, redraw, confirm });
  }
  function screen(name, id = null, stage) {
    if (name === 'list' && view?.missingHost && view.global && view.hostRepos.includes(view.global)) return view.choose(view.global);
    const dr = draftOf(view.repo);
    Object.assign(dr, { screen: name, open: id, wait: null, waitBrief: '', armed: null, budgetDialog: null, reviewOpen: false, discardConfirm: false, note: null, missing: null, listNotice: null, briefTouched: false, startError: '' });
    if (id) { dr.last = id; dr.sections[id] = stage ?? dr.sections[id] ?? 2; }
    if (id) followLive(view.repo);
    paint();
    const tab = dr.sections[id] === 'document' ? 'plan-document' : dr.sections[id] === 'file' ? 'plan-file-step' : `plan-stage-${dr.sections[id]}`;
    view.ctx.focusInto(document.getElementById(id ? tab : dr.source === 'issue' ? 'gh-search' : 'plan-brief'));
  }
  function reviewDrawer(h, ctx, api) {
    const { dr } = api;
    const drawer = h('dialog', 'drawer-backdrop plan-review-drawer');
    drawer.setAttribute('aria-label', 'Optional plan review');
    const dismiss = () => {
      dr.reviewOpen = false;
      drawer.remove();
      api.workspace.querySelectorAll('.task-row.highlighted').forEach((row) => row.classList.remove('highlighted'));
      if (view?.renderParts?.scr === 'work' && isDocStage(view.renderParts.body.stage)) {
        if (Array.isArray(view.renderParts.rules)) view.renderParts.rules[1] = null;
        view.renderParts.body.reviewOpen = false;
        view.renderParts.body.reviewSeat = null;
        view.renderSig = JSON.stringify(view.renderParts);
      }
      ctx.focusInto(document.getElementById('btn-open-drawer'));
    };
    drawer.addEventListener('cancel', dismiss);
    drawer.addEventListener('click', (e) => {
      if (e.target === drawer) dismiss();
    });
    drawer.append(window.PLAN_REVIEW.el(h, ctx, { ...api, d: view.d, select, dismiss, decide: decideFinding,
      role: roleOf('reviewer'), review: (body) => send(api.repo, { act: 'review', id: api.plan.id, body }) }));
    return drawer;
  }
  function work(h, ctx, plan, r, stop, seat) {
    const dr = draftOf(view.repo), right = h('div', 'onboard-work');
    if (!plan) {
      right.append(bar(h, ctx, dr));
      return right;
    }
    const busy = dr.busy || inFlight(plan) || Boolean(r.failed || r.readOnly || view?.missingHost);
    let body;
    if (isDocStage(dr.sections[plan.id])) {
      const { repo } = view;
      const api = { plan, seat, dr, busy, button, reread, repo, workspace: view.el, paint: () => redraw(repo), draft: armDraft };
      const file = window.PLAN_FILE.el(h, ctx, { ...api, revise, preflight, approve: approveVisible, stop,
        openDecision: (id) => {
          window.PLAN_DEC.stateOf(dr, plan.id).active = id;
          screen('work', plan.id, 2);
          ctx.focusInto(document.getElementById('plan-question'));
        },
        review: () => { dr.armed = null; dr.note = null; dr.reviewOpen = true; paint(); },
        update: () => armOn('update-issue', plan, `Replace the body of GitHub issue #${plan.issueNum} with the decisions and draft.`),
        resolve: (body, label) => armOn('file', plan, label, body),
        file: async (check) => {
          if (check) {
            const latest = await preflight();
            if (!latest || view?.repo !== repo || planOf(repo) !== latest || !isDocStage(dr.sections[plan.id])
              || latest.filing || inFlight(latest) || !window.PLAN_FILE.gate(latest, window.PLAN_FILE.stateOf(dr, plan.id)).ok) return;
          }
          armOn('file', plan, plan.filing ? 'Finish the remaining work. Keep each issue already filed.' : `File the held issues of plan ${plan.id}`);
        } });
      body = [file];
      if (dr.reviewOpen) body.push(reviewDrawer(h, ctx, api));
    } else {
      readTalk(view.repo, plan);
      body = [window.PLAN_DEC.el(h, ctx, { plan, seat, dr, button, busy, workspace: view.el, talk: dr.talk[plan.id]?.messages,
        document: (draft) => {
          screen('work', plan.id, 'document');
          if (draft && plan.batch == null && !window.PLAN_REVIEW.draftAction(plan, busy, 0, plan.filing).why) {
            armDraft(plan);
          }
        }, run: more, pick: decide, pickRecommended, custom: customize, turn, paint, go: goDecision })];
    }
    right.append(...sharedEl(h, dr, plan), bar(h, ctx, dr), ...body);
    if (inFlight(plan)) window.PLAN_LIST.lockRun(right);
    return right;
  }
  function dropStaleNote(dr, r) {
    const launch = dr.note?.forRun;
    const p = launch && CT().planInView(r.list, launch.id);
    if (p && p.state !== 'running' && (Number.isInteger(p.run) ? p.run : 0) >= launch.run) dr.note = null;
    const review = dr.note?.forRound;
    if (review && window.PLAN_REVIEW.roundOf(CT().planInView(r.list, review.id)).round?.n >= review.round) dr.note = null;
    if (dr.refusedRetry && Array.isArray(r.list)) {
      for (const [id, run] of Object.entries(dr.refusedRetry)) {
        const q = CT().planInView(r.list, id);
        if (!q || q.state !== 'running' || q.run !== run) delete dr.refusedRetry[id];
      }
    }
  }
  function dropStaleArm(dr, r) {
    dropStaleNote(dr, r);
    // A drop says why before the bar's answer, never in its place: that answer (a preflight's refusal, say) may show
    // nowhere else on the page.
    const drop = (text) => { dr.note = dr.note ? { ...dr.note, text: `${text} ${dr.note.text}` } : { word: 'not armed', tone: 'warn', text }; dr.armed = null; };
    const ar = dr.armed?.act === 'start' && dr.armed.repo ? readOf(dr.armed.repo) : r;
    if (ar.readOnly || (ar.failed && !dr.busy)) dr.armed = null;
    if (dr.armed && !CT().planArmedLive(dr.armed, ar.list)) drop(`The plan changed since you armed "${dr.armed.label}" (now ${revWords(ar.list, dr.armed.id)}). Arm it again.`);
    if (dr.armed?.act === 'file') {
      const plan = planOf(view.repo);
      const gate = plan && window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), dr.armed.body);
      if (!gate?.ok) drop(`File is no longer armed: ${gate?.why || 'No plan open.'}`);
    }
  }
  function listFormEl(h, ctx, repo, dr, r, seat) {
    const form = h('div', 'onboard-work'), header = h('header', 'plan-intro');
    header.append(h('h1', null, 'Plans'), h('p', null, 'Start a new visual plan from an idea or an existing GitHub issue, paste reference screenshots, or rename, duplicate, archive, and manage saved plans.'));
    if (view.localPicker) header.append(window.PLAN_LIST.picker(h, view, select));
    const runDiscard = () => {
      discardDraft(dr);
      if (view) { view.renderSig = null; view.renderParts = null; }
      screen('list');
    };
    const discard = button(h, 'Discard draft', 'btn', 'plan-discard', Boolean(dr.busy || !CT().planDraftState(dr).hasDraft), () => {
      if (CT().planDraftState(dr).needsConfirm) {
        dr.discardConfirm = true;
        paint();
        view.ctx.focusQuiet(document.getElementById('plan-cancel'));
        return;
      }
      runDiscard();
    });
    const running = plansIn(r).some(inFlight);
    form.append(bar(h, ctx, dr), header, window.PLAN_START.el(h, ctx, { workspace: view.el, discard, dr, seat, src: sourceOf(dr), loadIssues, bindPaste,
      select, projectRepos: view.steering ? view.repos : null, onProject: (name) => name && load(name),
      blocked: !r.list || r.failed || r.readOnly, running, button, paint, edited, start, refresh: () => redraw(repo) }));
    if (dr.discardConfirm) form.append(window.PLAN_ACTIONS.discardDialog(h, dr, runDiscard, button, paint, ctx));
    if (running) window.PLAN_LIST.lockRun(form);
    return form;
  }
  const stopFor = (dr, r) => (p, s) => {
    dr.armed = { act: 'stop', id: p.id, rev: CT().planRevOf(r.list, p.id), label: `Stop plan ${p.id}, ${s.what}`, body: { ...s.body, rev: p.planRev } };
    confirm();
  };
  function studioEl(ctx, repo, dr, r, plan) {
    const h = ctx.h;
    const studio = h('div', 'plan-studio'), canvas = h('div', 'plan-canvas');
    studio.dataset.repo = repo;
    const locked = Boolean(dr.busy || r.failed || r.readOnly || view?.missingHost);
    const api = { button, seatWords, select, screen, inFlight, locked, repo, hostRepos: view?.hostRepos ?? null, reread, refresh: () => redraw(repo), syncListFilter: () => syncListFilter(repo), retry: () => { r.at = 0; load(repo); }, openBudget: (p, mode, from) => window.PLAN_ACTIONS.openBudget(budgetHost(), p, mode, from), closeBudget: () => window.PLAN_ACTIONS.closeBudget(budgetHost()), submitBudget: (p, raw) => window.PLAN_ACTIONS.submitBudget(budgetHost(), p, raw) };
    const openPlan = (id) => view?.repo === repo && screen('work', id);
    api.manage = (p, act, label, cls) => button(h, label, cls, `plan-${act}-${p.id}`,
      Boolean(locked || CT().planBusy([p]) || (act === 'copy' && !CT().planCopyReady(p))),
      (event) => window.PLAN_LIST.confirm(h, ctx, button, repo, dr, p, reread, event.currentTarget, act, openPlan));
    api.archive = (p) => {
      const act = p.archivedAt ? 'unarchive' : 'archive';
      const off = Boolean(locked || CT().planBusy([p]) || (p.filing && p.filing.state !== 'done'));
      return button(h, p.archivedAt ? 'Unarchive' : 'Archive', 'btn btn-quiet', `plan-${act}-${p.id}`, off,
        () => window.PLAN_LIST.changePlan(h, ctx, api, r, dr, p, act));
    };
    const current = dr.screen === 'work' ? plan : null;
    const selected = current || (!dr.wait && window.PLAN_STATE.selected(dr, r.list));
    const seat = activeSeat(dr, plan);
    const planner = plannerEl(h, ctx, dr, seat, current?.id);
    studio.append(window.PLAN_STATE.subbar(h, ctx, dr, selected, planner, button, screen), canvas);
    const stop = stopFor(dr, r);
    canvas.append(...window.PLAN_ACTIONS.banners(h, ctx, selected, dr, r, { button, armOn, stop, toggleNotify }));
    if (dr.screen !== 'work') {
      canvas.append(listFormEl(h, ctx, repo, dr, r, seat), window.PLAN_LIST.renderList(h, ctx, r, api, dr));
    } else {
      canvas.append(window.PLAN_ACTIONS.el(h, ctx, plan, api, dr, seat), work(h, ctx, plan, r, stop, seat));
      if (dr.budgetDialog && plan && dr.budgetDialog.id === plan.id) canvas.append(window.PLAN_ACTIONS.budgetDialog(h, ctx, repo, plan, dr, api));
      if (r.failed || r.readOnly || view?.missingHost) window.PLAN_LIST.lock(canvas, h, r, api);
    }
    return studio;
  }
  const SKIP_WORK = new Set(['live', 'spent', 'planusd']);
  const SKIP_LIST = new Set(['live', 'spent', 'planusd', 'batch', 'mockups']);
  const liveSnap = (live) => (live && typeof live === 'object'
    ? [live.kind || '', live.run ?? null, Boolean(live.startedAt)] : null);
  function planSnap(p, forList = false) {
    if (!p || typeof p !== 'object') return null;
    const skip = forList ? SKIP_LIST : SKIP_WORK, out = {};
    for (const [k, v] of Object.entries(p)) if (!skip.has(k)) out[k] = v;
    out.atCap = Boolean(CT().planAtCap(p));
    out.live = liveSnap(p.live);
    return out;
  }
  const armedSnap = (a) => (a && typeof a === 'object'
    ? [a.act, a.id ?? null, a.rev ?? null, a.words ?? null, a.label ?? null, a.title ?? null, Boolean(a.choices), a.body ?? null] : null);
  const noteSnap = (n) => (n && typeof n === 'object' ? [n.word ?? null, n.tone ?? null, n.text ?? null] : null);
  function fileSnap(st, plan, now) {
    if (!st) return null;
    const pre = st.pre ? [st.pre.rev, st.pre.key ?? null, st.pre.ok ?? null, st.pre.text ?? null] : null;
    const read = st.read ? [st.read.rev, st.read.frozen, Boolean(st.read.source), st.read.message || ''] : null;
    const ms = window.PLAN_FILE?.copyMarkdownState?.(plan, st.read, st.copy, now);
    const copy = ms ? [ms.disabled, ms.label, ms.title] : null;
    return [pre, st.yes || null, read, copy, Boolean(st.running)];
  }
  const decSnap = (dec) => ({ active: dec?.active || '', pendingPick: dec?.pendingPick ? [dec.pendingPick.id, dec.pendingPick.option] : null });
  function workSnap(dr, plan, mockup = null, now = Date.now()) {
    const id = plan?.id, stage = id ? (dr.sections?.[id] ?? 2) : null, dec = id ? dr.dec?.[id] : null;
    const base = { stage, plan: planSnap(plan), shared: sharedOnOf(dr, plan), live: Boolean(id && dr.live?.id === id), stale: Boolean(dec?.stale) };
    if (!id) return base;
    if (!isDocStage(stage)) return { ...base, ...decSnap(dec) };
    return { ...base, reviewOpen: Boolean(dr.reviewOpen), reviewSeat: dr.reviewOpen ? (dr.reviewSeats?.[id] || null) : null, file: fileSnap(dr.file?.[id], plan, now), mockup };
  }
  function issuesSnap(dr) {
    if (dr.source !== 'issue' || !dr.issues) return null;
    const rows = Array.isArray(dr.issues.rows) ? dr.issues.rows.map((x) => [x?.number, x?.title, x?.body || '',
      Array.isArray(x?.labels) ? x.labels.map((l) => l?.name || '') : []]) : null;
    return [Boolean(dr.issues.loading), dr.issues.error || '', rows];
  }
  const listFilterSnap = (ls) => [
    ls.q || '', ls.filter || 'Active',
    ls.edits instanceof Map ? Array.from(ls.edits, ([id, e]) => [id, e?.rev, Boolean(e?.saving)]) : [],
  ];
  function listSnap(dr, r, selected) {
    const shots = Array.isArray(dr.shots) ? dr.shots.map((s) => [s?.name || '', Boolean(s?.src)]) : [];
    const list = Array.isArray(r.list) ? r.list.map((p) => planSnap(p, true)) : null;
    return { last: dr.last || null, missing: dr.missing || null, listNotice: dr.listNotice || null, source: dr.source || 'prompt',
      record: dr.record || '', startRepo: dr.startRepo || '', discardConfirm: Boolean(dr.discardConfirm), issues: issuesSnap(dr), shots, shotError: dr.shotError || '',
      listFilter: listFilterSnap(dr.list || {}), selected: selected?.id || null, list };
  }
  function syncListFilter(repo) {
    if (!view || view.repo !== repo || !shows(view.el, repo) || view.renderParts?.scr !== 'list') return;
    view.renderParts.body.listFilter = listFilterSnap(draftOf(repo).list);
    view.renderSig = JSON.stringify(view.renderParts);
  }
  const rulesSnap = (d, reviewOpen) => (d ? [d.modelSettings?.builder || null, reviewOpen ? (d.modelSettings?.reviewer || null) : null, d.prices || null] : null);
  const readSnap = (r) => [Array.isArray(r.list), r.failed || null, Boolean(r.readOnly), Boolean(r.failed && r.busy)];
  const draftSnap = (dr, current, active) => ({
    open: dr.open || null, wait: dr.wait || null, busy: Boolean(dr.busy), armed: armedSnap(dr.armed), note: noteSnap(dr.note),
    seat: current ? (dr.reseat?.[current.id] || null) : (dr.planner || null),
    budget: dr.budgetDialog ? [dr.budgetDialog.id, dr.budgetDialog.mode, Boolean(dr.budgetDialog.saving), dr.budgetDialog.error || ''] : null,
    refusedRetry: active ? (dr.refusedRetry?.[active.id] ?? null) : null,
  });
  // Structural render signature: identical idle polls and live-tick/spend-only polls share the same key so paint()
  // patches live status and spend in place instead of rebuilding .plan-studio.
  function renderParts(state = {}) {
    const dr = state.dr || {}, r = state.r || {}, scr = dr.screen === 'work' ? 'work' : 'list';
    const plan = state.plan || null, selected = state.selected || null, current = scr === 'work' ? plan : null;
    return {
      repo: state.repo || '', repos: Array.isArray(state.repos) ? state.repos : [], hostRepos: Array.isArray(state.hostRepos) ? state.hostRepos : null, localPicker: Boolean(state.localPicker), theme: state.theme || '',
      rules: rulesSnap(state.d, dr.reviewOpen), read: readSnap(r), scr,
      draft: draftSnap(dr, current, current || selected),
      body: scr === 'work' ? workSnap(dr, plan, state.mockup ?? null, state.now ?? Date.now()) : listSnap(dr, r, selected),
    };
  }
  const renderKey = (state = {}) => JSON.stringify(renderParts(state));
  const selectedOf = (dr, r, plan) => (dr.screen === 'work' ? plan : null) || (!dr.wait && window.PLAN_STATE.selected(dr, r.list)) || null;
  function partsOf(repo, dr, r, plan, selected, now) {
    const mockup = dr.screen === 'work' && plan && isDocStage(dr.sections?.[plan.id])
      ? (window.PLAN_FILE?.docState?.(repo, plan) ?? null) : null;
    return renderParts({ repo, repos: view.repos, hostRepos: view.hostRepos, localPicker: view.localPicker, d: view.d, dr, r, plan, selected, mockup, now, theme: window.PLAN_DEC?.previewTheme?.() || '' });
  }
  // The workspace drawn again from the draft and the plan list: the focus stays on the control it was on.
  function paint() {
    const { el, ctx, repo } = view, dr = draftOf(repo), r = readOf(repo), plan = planOf(repo), patch = window.PLAN_PATCH;
    dropStaleArm(dr, r);
    if (dr.open && !dr.wait && (!plan || plan.deletedAt)) {
      dr.missing = dr.open;
      dr.screen = 'list';
      dr.open = null;
      dr.armed = null; dr.budgetDialog = null;
    }
    view.drawnRepos = JSON.stringify([view.repos, view.hostRepos]);
    view.drawnLocalPicker = view.localPicker;
    const selected = selectedOf(dr, r, plan), now = Date.now();
    if (shows(el, repo) && view.renderSig === JSON.stringify(partsOf(repo, dr, r, plan, selected, now))) {
      patch.patchLive(view, dr, r, plan, selected, { button, armOn, stop: stopFor(dr, r), toggleNotify });
      scrollBar(dr);
      return;
    }
    const savedFocus = patch.captureFocus(el);
    const restoreIssues = window.PLAN_FILE.hold(el), restoreActivity = patch.holdActivity(el);
    const savedScroll = window.DASH_APP.holdScroll?.();
    bindPaste(null);
    const studio = studioEl(ctx, repo, dr, r, plan);
    const previous = el.querySelector('[data-choice]'), comparison = studio.querySelector('[data-choice]');
    const same = previous && comparison && previous.dataset.choice === comparison.dataset.choice;
    const left = same && previous.scrollLeft;
    if (!patch.patchDecisionsInPlace(el, studio)) el.replaceChildren(studio);
    for (const dialog of el.querySelectorAll('.plan-review-drawer, dialog.plan-confirm')) {
      if (dialog.open) continue;
      if (dialog.showModal) dialog.showModal();
      else dialog.open = true;
    }
    restoreIssues(); restoreActivity();
    if (same) comparison.scrollLeft = left;
    patch.restoreFocus(ctx, el, savedFocus);
    window.DASH_APP.putScroll?.(savedScroll);
    scrollBar(dr);
    const afterParts = partsOf(repo, dr, r, plan, selected, now);
    view.renderParts = afterParts;
    view.renderSig = JSON.stringify(afterParts);
    view.liveSig = patch.liveSigOf(selected, dr);
  }
  function sameView(el, repo, global, machine, d) {
    return Boolean(view && view.el === el && view.repo === repo && view.global === global && view.machine === machine && d);
  }
  const hasOpenWork = (sameEl, repo) => Boolean(sameEl && repo && draftOf(repo).screen === 'work' && planOf(repo));
  function setView(el, data, ctx, global, choice) {
    const prevRepo = view ? view.repo : null, sameEl = Boolean(view && view.el === el), steering = Boolean(ctx.steering?.());
    const next = window.PLAN_ACTIONS.resolveView(view, data, global, choice, { steering, sameEl, hasOpenPlan: hasOpenWork(sameEl, prevRepo) });
    if (!global && !next.keep) return false;
    const host = window.DASH_APP.partData('health')?.host, machine = host?.local ? 'local' : host?.name;
    const same = sameView(el, next.repo, global, machine, next.d);
    const lostHost = Boolean(view && next.missingHost && !view.missingHost);
    if (lostHost) window.PLAN_ACTIONS.dropLive(draftOf(next.repo));
    if (lostHost || (view && !same)) Object.assign(draftOf(prevRepo), { armed: null, discardConfirm: false, budgetDialog: null });
    const { drawnRepos, drawnLocalPicker, renderSig, renderParts, liveSig, seenNote } = same
      ? view : { drawnRepos: null, drawnLocalPicker: null, renderSig: null, renderParts: null, liveSig: null, seenNote: null };
    view = { el, ctx, ...next, global, steering, machine, drawnRepos, drawnLocalPicker, renderSig, renderParts, liveSig, seenNote, choose: (name) => show(el, data, ctx, name) };
    if (prevRepo && prevRepo !== next.repo) window.DASH_APP.pruneStale?.();
    return true;
  }
  // A draw, of a new Rules part or of the same one again (same: a snapshot that changed nothing, or the tab opened
  // again, or of a new Health part): the plan list is read again when it is READ_MS old, and the workspace drawn
  // when the project list changes. Otherwise a field keeps its caret.
  function show(el, data, ctx, choice) {
    const global = ctx.project(data)?.repo || null;
    if (!CT() || !setView(el, data, ctx, global, choice)) return;
    const { repo, d, drawnRepos: drawn, drawnLocalPicker } = view;
    if (!d) {
      bindPaste(null);
      const why = ctx.askRules(repo, Boolean(choice));
      const items = [ctx.state(why ? 'error' : 'loading', why ? 'Could not read plans' : 'Reading plans…', why || '')];
      if (view.localPicker) items.unshift(window.PLAN_LIST.picker(ctx.h, view, select));
      el.replaceChildren(...items);
      if (why) el.append(button(ctx.h, 'Retry list', 'btn', 'plan-retry', false, () => view.choose(repo)));
      return;
    }
    if (view.missingHost) halt();
    else { load(repo); if (!readOf(repo).busy) tick(); }  // a read started here sets the timer as it ends
    if (!shows(el, repo) || JSON.stringify([view.repos, view.hostRepos]) !== drawn || view.localPicker !== drawnLocalPicker) paint();
  }
  window.PLAN_PAGE = { renderKey };
  window.DASH_APP.watchParts?.(() => (window.DASH_APP.tab === 'plan' && view && view.repo && !view.missingHost && view.el.isConnected ? [['rules', view.repo]] : []));
  window.DASH_APP.panel({
    id: 'plan',
    title: 'Plan',
    size: 'full',
    widths: ['full'],
    collapsible: false,
    tab: 'plan',
    // The Plan picker can select another project without changing the Board filter.
    part: 'rules',
    // A host change invalidates pending confirmations; machine repo changes toggle the steering bar.
    reads: ['health', 'machine'],
    rows: 'all',
    isEmpty: () => false,
    empty(el) { el.replaceChildren(); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    tick: window.PLAN_ACTIONS.tick,
    render: show,
    same: show,
  });
})();
