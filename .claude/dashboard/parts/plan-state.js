// SPDX-License-Identifier: Apache-2.0
// Project state shared by New plan, Saved plans and the open sections.
(() => {
  'use strict';
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  const fresh = { source: 'prompt', record: '', brief: '', idea: '', issueQuery: '', issues: null, planner: null, briefTouched: false, startError: '', startRepo: '' };
  const blank = Object.fromEntries(Object.entries(fresh).filter(([k]) => k !== 'issues' && k !== 'planner'));
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { screen: 'list', sections: {}, open: null, wait: null, waitBrief: '', ...fresh, armed: null, note: null, busy: false, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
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
  function workflowSteps(dr, plan) {
    const D = window.PLAN_DEC, list = plan ? D.decisionsOf(plan).list : [];
    const done = plan ? D.decidedOf(list, D.revisitOf(plan), dr?.dec?.[plan.id]) : 0;
    const hasDraft = Boolean(plan && (plan.batch != null || plan.filing));
    const sec = dr.sections[dr.open];
    const cur = dr.screen !== 'work' ? 'list' : sec === 'file' && !hasDraft ? 'document' : sec || 2;
    const steps = [
      { id: 'plan-back', label: '1. Brief', stage: 'list', off: false },
      { id: 'plan-stage-2', label: `2. Decisions (${done}/${list.length})`, stage: 2, off: !plan },
      { id: 'plan-document', label: '3. Draft & Review', stage: 'document', off: !plan },
      { id: 'plan-file-step', label: '4. Preflight & File', stage: 'file', off: !hasDraft,
        title: plan && !hasDraft ? 'Draft the plan first to run preflight and file issues.' : '' },
    ];
    return { cur, doneStep: stepDone(plan, list, done), steps };
  }
  function subbarCrumb(h, ctx, dr, plan) {
    const full = window.PLAN_ACTIONS.titleOf(plan);
    const crumb = h('span', 'subbar-crumb' + (dr.screen === 'work' ? ' open' : ''));
    const label = dr.screen === 'work' ? (plan.archivedAt ? 'Archived:' : 'Open:') : 'Plan:';
    crumb.append(h('span', 'subbar-crumb-label', label));
    const target = h('span', 'subbar-target');
    target.id = 'plan-subbar-target';
    target.title = full;
    ctx.text.fill(target, window.CT_SHELL.planShortTitle(full), '', new Set(), 'title');
    crumb.append(target);
    return crumb;
  }
  function subbar(h, ctx, dr, plan, planner, button, screen) {
    const bar = h('section', 'subbar'), inner = h('div', 'subbar-inner'), nav = h('div', 'subbar-nav'), tabs = h('nav', 'subtabs');
    tabs.setAttribute('aria-label', 'Plan workflow');
    const { cur, doneStep, steps } = workflowSteps(dr, plan);
    steps.forEach((s, i) => {
      if (i > 0) {
        const sep = h('span', 'subtab-sep', '→');
        sep.setAttribute('aria-hidden', 'true');
        tabs.append(sep);
      }
      const active = cur === s.stage;
      const cls = 'subtab' + (active ? ' active' : doneStep[s.stage] ? ' done' : '');
      const b = button(h, s.label, cls, s.id, s.off, () => {
        if (s.stage === 'list') return screen('list');
        screen('work', plan.id, s.stage);
        if (s.stage === 'file') document.getElementById('plan-file-preview')?.scrollIntoView?.({ block: 'start' });
      });
      if (s.title) b.title = s.title;
      if (active) b.setAttribute('aria-current', 'step');
      tabs.append(b);
    });
    nav.append(tabs);
    if (plan) nav.append(subbarCrumb(h, ctx, dr, plan));
    inner.append(nav, planner);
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
  window.PLAN_STATE = { selected, subbar, draftOf, readOf, discardDraft, targetRepoOf, syncTarget, isSubmitKey, submitHint };
})();
