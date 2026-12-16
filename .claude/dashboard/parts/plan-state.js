// SPDX-License-Identifier: Apache-2.0
// Project state shared by New plan, Saved plans and the open sections.
(() => {
  'use strict';
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  const fresh = { source: 'prompt', record: '', brief: '', idea: '', issueQuery: '', issues: null, planner: null };
  const blank = Object.fromEntries(Object.entries(fresh).filter(([k]) => k !== 'issues' && k !== 'planner'));
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { screen: 'list', sections: {}, open: null, wait: null, waitBrief: '', ...fresh, armed: null, note: null, busy: false, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
  const discardDraft = (dr) => Object.assign(dr, blank, { shots: [], shotError: '', discardConfirm: false });
  // All Plans keeps an explicit selection (active or archived) without opening a workspace; fallback selects only active plans.
  function selected(dr, list) {
    const live = (Array.isArray(list) ? list : []).filter((p) => p && !p.deletedAt);
    const last = dr && dr.last ? live.find((p) => p.id === dr.last) : undefined;
    if (last) return last;
    const active = live.filter((p) => !p.archivedAt);
    return active.find((p) => window.CT_SHELL.planBusy([p])) || active[0];
  }
  function subbar(h, ctx, dr, plan, planner, button, screen) {
    const bar = h('section', 'subbar'), inner = h('div', 'subbar-inner'), nav = h('div', 'subbar-nav'), tabs = h('nav', 'subtabs');
    tabs.setAttribute('aria-label', 'Plan views');
    const D = window.PLAN_DEC, list = plan ? D.decisionsOf(plan).list : [];
    const done = plan ? D.decidedOf(list, D.revisitOf(plan)) : 0;
    const tab = (id, label, stage) => {
      const active = stage ? dr.screen === 'work' && dr.sections[dr.open] === stage : dr.screen !== 'work';
      const b = button(h, label, active ? 'subtab active' : 'subtab', id, Boolean(stage && !plan), () => {
        if (!stage) return screen('list');
        dr.sections[plan.id] = stage;
        screen('work', plan.id);
      });
      if (active) b.setAttribute('aria-current', 'page');
      tabs.append(b);
    };
    tab('plan-back', 'All Plans');
    tab('plan-stage-2', `Decisions (${done}/${list.length})`, 2);
    tab('plan-document', 'Plan', 'document');
    nav.append(tabs);
    if (plan) {
      const full = window.PLAN_ACTIONS.titleOf(plan);
      const target = h('span', 'subbar-target');
      target.id = 'plan-subbar-target';
      target.title = full;
      ctx.text.fill(target, window.CT_SHELL.planShortTitle(full), '', new Set(), 'title');
      nav.append(target);
    }
    inner.append(nav, planner);
    bar.append(inner);
    return bar;
  }
  window.PLAN_STATE = { selected, subbar, draftOf, readOf, discardDraft };
})();
