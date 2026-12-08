// SPDX-License-Identifier: Apache-2.0
// The Plan tab's page, the Board's destination 9 (parts/ct-shell-rules.js DESTS): the planner's Guided Stepper, its 5
// stages (CT_SHELL.PLAN_STAGES) in the checklist rail of .onboard-studio and the stage in view beside it, with
// Previous and Next. A stage is done when the plan has saved its artifact, and is open only when each stage before it
// is done (CT_SHELL.planStages): a click never marks one done. The plans are the project's, from GET api/plans?repo=
// (`conveyor.sh plan list`, dashboard_server_plans.py); the plan in view is its newest. It holds one project at a
// time (no `projects`: the steering bar picks it), and each project keeps its own draft (the stage in view) while
// another is steered. It is drawn from the Rules part, as parts/heals-page.js is from the Declined part, and is no
// entry of the panel list (panels/index.js), which names the server's parts: this file registers it as it loads. Its
// tab asks for the steered project's Rules part, and waits for it (app-tabs.js PART_TABS). CT_SHELL is read at each
// draw, as index.html loads parts/ct-shell-rules.js after panels/index.js.
(() => {
  'use strict';
  const READ_MS = 30000;  // a project's plan list is read again on a draw at most this often
  const drafts = new Map();  // repo -> {stage}: the project's own draft
  const reads = new Map();  // repo -> {list, failed, busy, at}: its plan list as last read
  let view = null;  // {el, ctx, repo}: the page as drawn last
  const CT = () => window.CT_SHELL;
  const draftOf = (repo) => { if (!drafts.has(repo)) drafts.set(repo, { stage: 1 }); return drafts.get(repo); };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, at: 0 }); return reads.get(repo); };
  const planOf = (list) => (Array.isArray(list) ? list[0] || null : null);
  const stagesOf = (repo, want) => CT().planStages(CT().planSaved(planOf(readOf(repo).list)), want);
  // Whether el shows the stepper of project repo now (not a wait, an error or another project's).
  const shows = (el, repo) => Boolean(el.firstChild && el.firstChild.dataset && el.firstChild.dataset.repo === repo);
  // The project's plan list, read when it has none or is READ_MS old; the page is drawn again once it comes, if it
  // still shows that project's stepper.
  function load(repo) {
    const r = readOf(repo);
    if (r.busy || (r.at && Date.now() - r.at < READ_MS) || typeof window.fetch !== 'function') return;
    r.busy = true;
    window.fetch(`api/plans?repo=${encodeURIComponent(repo)}`)  // the server answers with Cache-Control: no-store
      .then((res) => (res.ok ? res.json() : res.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${res.status}`)))))
      .then((list) => { r.list = Array.isArray(list) ? list : []; r.failed = null; }, (e) => { r.failed = (e && e.message) || String(e); })
      .finally(() => { r.busy = false; r.at = Date.now(); if (view && view.repo === repo && shows(view.el, repo)) paint(); });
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
  function work(h, ctx, st, plan, r) {
    const s = st.stages[st.at - 1], next = st.stages[st.at];
    const card = h('section', 'plan-stage'), foot = h('div', 'onboard-foot plan-foot'), right = h('div', 'onboard-work');
    card.dataset.stage = String(s.n);
    card.append(h('h3', 'board-head', `${s.n}. ${s.name}`), h('p', 'board-from', s.line),
      h('p', null, s.done ? 'Its artifact is saved.' : 'Its artifact is not saved yet.'));
    foot.append(button(h, 'Previous stage', 'btn', 'plan-prev', st.at === 1, () => pick(st.at - 1)),
      h('span', 'board-from', `Stage ${st.at} of ${st.stages.length} · Progress comes from saved artifacts, not clicks`),
      button(h, 'Next stage', 'btn btn-primary', 'plan-next', !next || !next.open, () => pick(st.at + 1)));
    right.append(head(h, ctx, plan, r), card, foot);
    return right;
  }
  // The stepper drawn again from the draft and the plan list: the focus stays on the control it was on.
  function paint() {
    const { el, ctx, repo } = view, h = ctx.h, dr = draftOf(repo), r = readOf(repo), plan = planOf(r.list);
    const st = stagesOf(repo, dr.stage);
    dr.stage = st.at;
    const was = el.contains(document.activeElement) && document.activeElement.id ? document.activeElement.id : null;
    const studio = h('div', 'onboard-studio plan-studio');
    studio.dataset.repo = repo;
    studio.append(rail(h, st), work(h, ctx, st, plan, r));
    el.replaceChildren(studio);
    if (was && document.getElementById(was)) ctx.focusQuiet(document.getElementById(was));
  }
  // A draw, of a new Rules part or of the same one again (same: a snapshot that changed nothing, or the tab opened
  // again): the plan list is read again when it is READ_MS old, and the stepper drawn when it is not drawn for that
  // project yet.
  function show(el, data, ctx) {
    const d = ctx.project(data), repo = d && typeof d.repo === 'string' ? d.repo : '';
    if (!CT() || !repo) return;
    view = { el, ctx, repo };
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
