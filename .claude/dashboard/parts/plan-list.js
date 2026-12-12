// SPDX-License-Identifier: Apache-2.0
// Saved plans and the access notice shared with the workspace.
(() => {
  'use strict';
  function notice(h, box, r, api) {
    if (r.failed) {
      box.append(h('h2', null, 'Could not read plans'),
        h('p', null, r.list?.length ? 'These plans may be out of date.' : 'No plans loaded. Your drafts are safe.'),
        api.button(h, 'Retry list', 'btn', 'plan-retry', r.busy, api.retry));
    }
    if (r.readOnly) box.append(h('p', 'board-from', 'Read only. An admin can change plans.'));
  }
  function lock(studio, h, r, api) {
    const box = h('div', 'plan-stage');
    notice(h, box, r, api);
    studio.querySelectorAll('.onboard-work button, .onboard-work input, .onboard-work select, .onboard-work textarea').forEach((b) => {
      // Decisions disables its own Next button when it would send choices.
      if (!b.matches(`#plan-prev, #plan-next, #plan-cancel, #plan-chat-toggle, .plan-dec-row, #plan-dec-next, #plan-dec-lab,
        .plan-rv-link, [id^="plan-rv-filter-"], [id^="plan-file-dec-"], [data-pin], #plan-compare, #plan-mock-ver,
        #plan-mock-fit, #plan-mock-back, [id^="plan-mock-vp-"], [id^="plan-mock-theme-"]`)) b.disabled = true;
    });
    studio.prepend(box);
  }
  function picker(h, view, select) {
    const project = select(h, 'plan-project', 'Plan project', view.repos.map((v) => [v, v]), view.repo);
    project.addEventListener('change', () => view.choose(project.value));
    return project;
  }
  function el(h, ctx, view, r, api) {
    const box = h('section', 'plan-resume'), head = h('div', 'panel-head'), heading = h('h1', null, 'Saved plans ');
    heading.id = 'plan-resume-name';
    box.setAttribute('aria-labelledby', heading.id);
    if (r.list) heading.append(h('span', 'panel-count', String(r.list.length)));
    const start = (label, id) => api.button(h, label, 'btn btn-primary', id, Boolean(!r.list || r.failed || r.readOnly), () => api.screen('new'));
    head.append(heading, picker(h, view, api.select), start('+ New plan', 'plan-new'));
    box.append(head);
    if (r.failed || r.readOnly || !r.list?.length) {
      const status = h('div', 'plan-list-status');
      notice(h, status, r, api);
      if (!r.failed && !r.list) status.append(h('h2', null, 'Reading plans…'), h('p', null, 'No plans loaded. Your drafts are safe.'));
      if (!r.failed && r.list?.length === 0) status.append(h('h2', null, 'No saved plans yet'), h('p', 'board-from', 'Start with a brief. You can check the cost before you run it.'), start('New plan', 'plan-empty-new'));
      box.append(status);
    }
    for (const p of r.list || []) {
      const row = h('article', 'plan-resume-row'), info = h('div', 'plan-list-info'), open = () => api.screen('work', p.id);
      const title = api.button(h, '', 'plan-title', `plan-title-${p.id}`, false, open);
      const ms = Date.parse(p.updated), when = Number.isFinite(ms) ? ctx.stamp(ms, { date: true }) : 'Time unknown';
      info.append(ctx.text.fill(title, window.PLAN_STEPPER.titleOf(p), '', new Set(), 'title'),
        h('span', 'board-from', `${when} · ${window.PLAN_STEPPER.spendOf(ctx, p, ' of ')}`),
        h('span', 'board-from num', `${p.id} · rev ${p.planRev ?? '—'}`));
      row.append(info, api.button(h, 'Open →', 'btn btn-primary', `plan-resume-${p.id}`, false, open));
      box.append(row);
    }
    return box;
  }
  window.PLAN_LIST = { el, lock, picker };
})();
