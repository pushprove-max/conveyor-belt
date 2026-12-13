// SPDX-License-Identifier: Apache-2.0
// Project state shared by New plan, Saved plans and the open sections.
(() => {
  'use strict';
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  const fresh = { source: 'prompt', record: '', brief: '', idea: '', issueQuery: '', issues: null, planner: null };
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { screen: 'list', sections: {}, open: null, wait: null, ...fresh, armed: null, note: null, busy: false, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
  // All Plans keeps the last selection without opening a workspace.
  function selected(dr, list) {
    const active = (list || []).filter((p) => !p.deletedAt);
    return active.find((p) => p.id === dr.last) || active.find((p) => window.CT_SHELL.planBusy([p])) || active[0];
  }
  function subbar(h, dr, plan, planner, button, screen) {
    const bar = h('section', 'subbar'), inner = h('div', 'subbar-inner'), tabs = h('nav', 'subtabs');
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
    inner.append(tabs, planner);
    bar.append(inner);
    return bar;
  }
  window.PLAN_STATE = { selected, subbar, draftOf, readOf, fresh };
})();
