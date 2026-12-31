// SPDX-License-Identifier: Apache-2.0
// Project state shared by New plan, Saved plans and the open sections.
(() => {
  'use strict';
  const drafts = new Map();
  const reads = new Map();  // repo -> last plan list and refresh state
  // imported: what Import spec holds (importOf() of parts/plan-start.js), or null.
  const fresh = { source: 'prompt', imported: null, record: '', brief: '', idea: '', issueQuery: '', issues: null, planner: null, briefTouched: false, startError: '', startRepo: '' };
  const blank = Object.fromEntries(Object.entries(fresh).filter(([k]) => k !== 'issues' && k !== 'planner'));
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { screen: 'list', sections: {}, open: null, wait: null, waitBrief: '', ...fresh, armed: null, note: null, busy: false, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0, seq: 0, failures: 0 }); return reads.get(repo); };
  const retryMs = (failures) => [2000, 4000, 8000, 30000][Math.min(failures, 4) - 1];
  // A brief can show another project's saved plans alongside the workspace.
  function shownRepos(view) {
    const repo = view.target?.repo;
    return repo && repo !== view.repo ? [view.repo, repo] : [view.repo];
  }
  const running = (repo) => draftOf(repo).filingPending || window.CT_SHELL.planBusy(readOf(repo).list);
  function nextPoll(view) {
    let next = null;
    for (const repo of shownRepos(view)) {
      const r = readOf(repo);
      if (r.busy) continue;
      const due = r.at + (r.failures ? retryMs(r.failures) : running(repo) ? 2000 : 30000);
      if (!next || due < next.due) next = { repo, due };
    }
    return next;
  }
  const json = (res) => {
    if (!res.ok) throw new Error(`the server answered ${res.status}`);
    return res.json();
  };
  // Keep the deadline through the body read. A follower can also cancel its own request.
  async function get(url, consume = json, owner) {
    const ac = new window.AbortController();
    const signal = owner ? window.AbortSignal.any([owner, ac.signal]) : ac.signal;
    const timer = window.setTimeout(() => ac.abort(new Error('Plan read timed out after 25 seconds')), 25000);
    try {
      const res = window.DASH_APP.goLogin(await window.fetch(url, { signal }));
      return await consume(res);
    } finally {
      window.clearTimeout(timer);
    }
  }
  async function readNow(repo, poll, notifyCompleted) {
    const r = readOf(repo), seq = ++r.seq;
    let transient = true;
    try {
      await get(`api/plans?repo=${encodeURIComponent(repo)}&includeTrash=1`, async (res) => {
        if (!res.ok) {
          transient = res.status >= 500 || res.status === 408 || res.status === 429;
          throw new Error(String(await res.text()).trim() || `the server answered ${res.status}`);
        }
        const list = await res.json();
        if (seq !== r.seq) return;
        transient = false;
        if (!Array.isArray(list) || list.some((p) => !p || typeof p.id !== 'string' || !p.id)) throw new Error('Invalid plan list');
        const prevList = r.list;
        r.readOnly = res.headers?.get('X-Plan-Access') !== 'write';
        r.noRelease = res.headers?.get('X-Plan-Release') !== 'write';
        r.specBytes = Number(res.headers?.get('X-Plan-Spec-Bytes')) || null;  // the most bytes of a spec, or null with why
        r.specWhy = r.specBytes ? '' : decodeURIComponent(res.headers?.get('X-Plan-Spec-Error') || 'The server gave no spec limit.');
        r.list = list;
        r.failures = 0;
        r.stale = r.failed = null;
        const dr = draftOf(repo);
        if (dr.wait && list.some((x) => x.id === dr.wait)) { dr.wait = null; dr.waitBrief = ''; }
        notifyCompleted(repo, prevList, list);
      });
    } catch (e) {
      if (seq !== r.seq) return;
      const reason = e.message || String(e);
      r.failures++;
      r.stale = poll && transient && r.list && r.failures === 1 ? reason : null;
      r.failed = r.stale ? null : reason;
    } finally {
      if (seq === r.seq) r.at = Date.now();
    }
  }
  const discardDraft = (dr) => Object.assign(dr, blank, { shots: [], shotError: '', discardConfirm: false });
  const targetRepoOf = (dr, view) => view.steering
    ? (view.repos.includes(dr.startRepo) ? dr.startRepo : '') : view.repo;
  function syncTarget(dr, repo) {
    if (dr.targetRepo === repo) return;
    if (dr.source === 'issue') dr.brief = '';
    Object.assign(dr, { targetRepo: repo, planner: null, issues: null, record: '', issueQuery: '' });
  }
  // 1. Brief keeps an explicit selection (active or archived) without opening a workspace; fallback selects only active plans.
  function selected(dr, list) {
    const live = (Array.isArray(list) ? list : []).filter((p) => p && !p.deletedAt);
    const last = dr && dr.last ? live.find((p) => p.id === dr.last) : undefined;
    if (last) return last;
    const active = live.filter((p) => !p.archivedAt);
    return active.find((p) => window.CT_SHELL.planBusy([p])) || active[0];
  }
  // What a plan link (ask: the address's {plan, repo, step}) opens on the page of project repo: {id, stage}, or {text},
  // why it opens nothing. null while the list of the link's project is not read, or is old.
  function linked(ask, repo, hostRepos, r) {
    if (!r.list || r.busy || r.failed || r.stale) return null;
    if (ask.repo && ask.repo !== repo) {
      return hostRepos?.includes(ask.repo) ? null : { text: `The project ${ask.repo} in this link is not on this Board.` };
    }
    if (!window.CT_SHELL.planSaved({ id: ask.plan }).plan) return { text: 'The plan ID in this link is not valid.' };
    const plan = window.CT_SHELL.planInView(r.list, ask.plan);
    if (!plan) return { text: `Plan ${ask.plan} was not found in ${repo}.` };
    if (plan.deletedAt) return { text: `Plan ${ask.plan} is in Trash — restore it to open.` };
    return { id: plan.id, stage: workflowSteps({ sections: {} }, plan, r.list).steps[ask.step]?.stage || 'list' };
  }
  function stepDone(plan, list, done) {
    if (!plan) return { list: false, 2: false, document: false, file: false };
    const saved = window.CT_SHELL.planSaved(plan);
    return {
      list: true,
      2: (list.length > 0 && done === list.length) || Boolean(saved.decision),
      document: Array.isArray(plan.batch) && plan.batch.length > 0 && plan.batchFresh !== false,
      file: plan.filing?.state === 'done' || Boolean(saved.filed),
    };
  }
  function workflowSteps(dr, plan, plans) {
    const D = window.PLAN_DEC, list = plan ? D.decisionsOf(plan).list : [];
    const done = plan ? D.decidedOf(list, D.revisitOf(plan), dr?.dec?.[plan.id]) : 0;
    const hasDraft = Boolean(plan && (plan.batch != null || plan.filing));
    const sec = dr.sections[dr.open];
    const cur = dr.screen !== 'work' ? 'list' : sec || 2;
    const review = window.PLAN_REVIEW, { round, bad, left } = review.roundOf(plan);
    const batch = window.PLAN_FILE.batchOf(plan);
    const steps = {
      brief: { id: 'plan-back', stage: 'list', count: plans?.filter((p) => !p.deletedAt).length },
      decisions: { id: 'plan-stage-2', stage: 2, off: !plan, count: `${done}/${list.length}` },
      draft: { id: 'plan-document', stage: 'document', off: !plan,
        count: bad || left ? '—' : review.selectionOf(null, plan?.id, round).openIds.length },
      // A plan link opens this step with no draft too: its tab is then on, as it is the step in view.
      file: { id: 'plan-file-step', stage: 'file', off: !hasDraft && cur !== 'file', count: batch.error || batch.refused ? '—' : batch.list.length,
        title: plan && !hasDraft ? 'Draft the plan first to run preflight and file issues.' : '' },
    };
    const complete = stepDone(plan, list, done);
    for (const s of Object.values(steps)) {
      s.done = complete[s.stage] && cur !== s.stage;
      if (!plans) s.count = '—';
    }
    return { steps, planId: plan?.id || null, ready: Boolean(plans), active: Object.keys(steps).find((k) => steps[k].stage === cur) };
  }
  function subbarCrumb(h, ctx, plan) {
    const full = window.PLAN_ACTIONS.titleOf(plan);
    const crumb = h('span', 'subbar-crumb');
    crumb.append(h('span', 'subbar-crumb-label', 'Plan:'));
    const target = h('span', 'subbar-target');
    target.id = 'plan-subbar-target';
    target.title = full;
    ctx.text.fill(target, window.CT_SHELL.planShortTitle(full), '', new Set(), 'title');
    crumb.append(target);
    return crumb;
  }
  function publishTabs(ctx, dr, plan, plans, screen) {
    const flow = workflowSteps(dr, plan, plans);
    window.DASH_APP.planTabs?.(flow, (key) => {
      const s = flow.steps[key];
      if (s.stage === 'list') return screen('list');
      screen('work', plan.id, s.stage);
      if (s.stage === 'file') {
        const preview = document.getElementById('plan-file-preview');
        ctx.focusQuiet(preview?.querySelector('h2'));
        preview?.scrollIntoView?.({ block: 'start' });
      }
    });
  }
  function subbar(h, ctx, plan, planner, tools) {
    const bar = h('header', 'subbar'), inner = h('div', 'subbar-inner'), nav = h('div', 'subbar-nav');
    if (!tools && plan) nav.append(subbarCrumb(h, ctx, plan));
    inner.append(nav, planner);
    if (tools) inner.append(tools);
    bar.append(inner);
    return bar;
  }
  // True when a keydown event is an unmodified Cmd+Enter or Ctrl+Enter submit shortcut.
  const isSubmitKey = (e) => Boolean(e && e.key === 'Enter' && (e.metaKey || e.ctrlKey)
    && !e.altKey && !e.shiftKey && !e.isComposing && !e.defaultPrevented);
  function submitHint(h, label, cls = 'board-from plan-key-hint') {
    const el = h('span', cls);
    el.append(h('kbd', null, '⌘Enter'), ' / ', h('kbd', null, 'Ctrl+Enter'), ' ', label);
    return el;
  }
  window.PLAN_STATE = { selected, linked, subbar, publishTabs, draftOf, readOf, readNow, get, retryMs, discardDraft, targetRepoOf, syncTarget, isSubmitKey, submitHint,
    shownRepos, running, nextPoll };
})();
