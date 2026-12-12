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
  function lockRun(root) {
    root.querySelectorAll(`[id^="plan-rename-"], [id^="plan-copy-"], [id^="plan-delete-"],
      #plan-start, #plan-rv-check, #plan-check-reviewers, #plan-bar > [id^="plan-rerun-"], #plan-dec-custom,
      .plan-seats select, .plan-seats input, .plan-seats button, #plan-chat select,
      .plan-stage button:disabled, #plan-chat-form button, [data-cli-cmd],
      #plan-pin-save, #plan-reply-save, #plan-pin-undo, [id^="plan-pin-del-"], [id^="plan-pin-stat-"]`).forEach((b) => {
      b.disabled = true;
      b.title = 'A run of this plan is in flight';
    });
  }
  function lock(studio, h, r, api) {
    const box = h('div', 'plan-stage');
    notice(h, box, r, api);
    studio.querySelectorAll('.onboard-work button, .onboard-work input, .onboard-work select, .onboard-work textarea').forEach((b) => {
      if (!b.matches(`#plan-prev, #plan-next, #plan-cancel, #plan-chat-toggle, [id^="plan-chat-stage-"], #plan-change, #plan-see, .plan-dec-row, #plan-dec-next, #plan-dec-lab, #plan-dec-review, #plan-dec-chat,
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
  function filters(h, api, state, counts, showCounts, paint) {
    const controls = h('div', 'plan-filters'), fields = h('div', 'plan-search'), search = h('input', 'field');
    search.id = 'plan-query';
    search.type = 'search';
    search.maxLength = window.CT_SHELL.PLAN_QUERY_MAX;
    search.setAttribute('aria-label', 'Find a plan');
    search.placeholder = 'Find by name or ID';
    search.value = state.q;
    search.addEventListener('input', () => { state.q = search.value.slice(0, search.maxLength); paint(); });
    const sort = api.select(h, 'plan-sort', 'Sort plans', ['Last changed', 'Newest', 'Name'].map((s) => [s, s]), state.sort);
    sort.addEventListener('change', () => { state.sort = sort.value; paint(); });
    fields.append(search, sort);
    const group = h('div', 'ct-seg');
    group.setAttribute('role', 'group');
    group.setAttribute('aria-label', 'Plan status');
    for (const [name, count] of Object.entries(counts)) {
      const active = state.filter === name;
      const b = api.button(h, showCounts ? `${name} ${count}` : name, active ? 'active' : '', `plan-filter-${name.replace(' ', '-')}`, false,
        () => { state.filter = name; paint(); });
      b.setAttribute('aria-pressed', String(active));
      group.append(b);
    }
    controls.append(fields, group);
    return controls;
  }
  function actions(row, api, p) {
    if (p.deletedAt) row.append(api.manage(p, 'restore', 'Restore', 'btn'));
    else row.append(api.manage(p, 'rename', 'Rename', 'btn btn-quiet'), api.manage(p, 'copy', 'Duplicate', 'btn btn-quiet'),
      api.manage(p, 'delete', 'Delete', 'btn btn-quiet board-danger'));
    if (api.inFlight(p)) lockRun(row);
  }
  function planRow(h, ctx, api, { p, title, stage }) {
    const row = h('article', 'plan-resume-row'), info = h('div', 'plan-list-info'), open = () => api.screen('work', p.id, stage);
    const name = stage ? api.button(h, '', 'plan-title', `plan-title-${p.id}`, false, open) : h('span', 'plan-title');
    const ms = Date.parse(p.updated), when = Number.isFinite(ms) ? ctx.stamp(ms, { date: true }) : 'Time unknown';
    const meta = h('span', 'board-from');
    if (!stage) meta.append(h('strong', null, 'Restore to open'), ' · ');
    meta.append(`${when} · ${window.PLAN_STEPPER.spendOf(ctx, p, ' of ')}`);
    ctx.text.fill(name, title, '', new Set(), 'title');
    const titleRow = stage ? name : h('div', 'plan-bar-row');
    if (!stage) titleRow.append(ctx.chip('Trash', 'quiet'), name);
    info.append(titleRow, meta,
      h('span', 'board-from num', `${p.id} · rev ${p.planRev ?? '—'}`));
    row.append(info);
    if (stage) row.append(api.button(h, 'Open →', 'btn btn-primary', `plan-resume-${p.id}`, false, open));
    actions(row, api, p);
    return row;
  }
  function renderList(h, ctx, view, r, api, draft, paint) {
    const state = draft.list ??= { q: '', filter: 'All', sort: 'Last changed' };
    const { counts, rows } = window.CT_SHELL.planList(r.list || [], state);
    const box = h('section', 'plan-resume'), head = h('div', 'panel-head'), heading = h('h1', null, 'Saved plans ');
    heading.id = 'plan-resume-name';
    box.setAttribute('aria-labelledby', heading.id);
    if (r.list) heading.append(h('span', 'panel-count', String(counts.All)));
    const start = (label, id) => api.button(h, label, 'btn btn-primary', id, Boolean(!r.list || r.failed || r.readOnly), () => api.screen('new'));
    head.append(heading, picker(h, view, api.select), start('+ New plan', 'plan-new'));
    if (draft.listNotice) {
      const status = h('div', 'plan-bar plan-trash-status', draft.listNotice);
      status.setAttribute('role', 'status');
      box.append(status);
    }
    box.append(head, filters(h, api, state, counts, Boolean(r.list), paint));
    if (draft.missing) box.append(h('p', 'plan-list-status', `Plan ${draft.missing} is no longer available. Your draft stays with that plan.`));
    if (r.failed || r.readOnly || !r.list) {
      const status = h('div', 'plan-list-status');
      notice(h, status, r, api);
      if (!r.failed && !r.list) status.append(h('h2', null, 'Reading plans…'), h('p', null, 'No plans loaded. Your drafts are safe.'));
      box.append(status);
    }
    if (!r.failed && r.list && !rows.length) {
      const blank = h('div', 'plan-list-status');
      if (!r.list.length && state.filter === 'All' && !state.q.trim()) {
        blank.append(h('h2', null, 'No saved plans yet'), h('p', 'board-from', 'Start with a brief. You can check the cost before you run it.'), start('New plan', 'plan-empty-new'));
      } else {
        blank.append(h('h2', null, state.filter === 'Trash' && !counts.Trash ? 'Trash is empty' : 'No matching plans'),
          h('p', 'board-from', 'Try another filter.'), api.button(h, 'Clear filters', 'btn', 'plan-clear', false, () => {
            state.q = '';
            state.filter = 'All';
            paint();
            ctx.focusQuiet(document.getElementById('plan-query'));
          }));
      }
      box.append(blank);
    }
    for (const row of rows) box.append(planRow(h, ctx, api, row));
    return box;
  }
  async function saveChange(ctx, repo, dr, p, act, name) {
    const named = act === 'rename' || act === 'copy';
    const body = { repo, rev: p.planRev };
    if (named) body.name = name;
    const res = await ctx.post(`api/plans/${encodeURIComponent(p.id)}/${act}`, body);
    if (named && res.status === 400) throw new Error('Use one line of 1 to 80 characters.');
    if (!res.ok) throw new Error(await res.text() || `The server answered ${res.status}.`);
    if (act === 'copy') return res.text();
    if (!named || p.name !== name.trim()) window.PLAN_FILE.stateOf(dr, p.id).pre = null;
    if (!named) {
      Object.assign(dr, { screen: 'list', open: null, armed: null, missing: null,
        listNotice: act === 'delete' ? 'Moved to Trash. Use Trash to restore this plan.' : 'Plan restored.' });
      if (dr.list) Object.assign(dr.list, { filter: 'All', q: '' });
    }
  }
  function confirm(h, ctx, button, repo, dr, p, reread, from, act, openPlan) {
    const copy = act === 'copy', named = copy || act === 'rename', remove = act === 'delete';
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, `${from.textContent} plan`), label = h('label', 'plan-name', 'Plan name · 1–80 characters');
    const field = h('input', 'field'), error = h('div'), actions = h('div', 'plan-name-actions');
    heading.id = `plan-${act}-heading`;
    dialog.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    field.value = copy ? window.CT_SHELL.planCopyName(window.PLAN_STEPPER.titleOf(p)) : window.PLAN_STEPPER.nameOf(p) || p.id;
    label.append(field);
    function close() {
      dialog.remove();
      ctx.focusQuiet(document.getElementById(from.id) || document.getElementById('plan-project'));
    }
    const dismiss = button(h, 'Close', 'btn btn-quiet', 'plan-close', false, close);
    const cancel = button(h, 'Cancel', 'btn', 'plan-cancel', false, close);
    const save = button(h, copy ? 'Duplicate' : named ? 'Save name' : remove ? 'Move to Trash' : 'Restore',
      remove ? 'btn btn-final' : 'btn btn-primary', named ? 'plan-save-name' : 'plan-confirm-trash', false, async () => {
      save.disabled = cancel.disabled = dismiss.disabled = field.disabled = true;
      try {
        const id = await saveChange(ctx, repo, dr, p, act, field.value);
        await reread(repo);
        close();
        if (copy) openPlan(id);
      } catch (e) {
        error.replaceChildren();
        ctx.text.fill(error, e.message, '', new Set(), 'reason');
        save.disabled = cancel.disabled = dismiss.disabled = field.disabled = false;
        ctx.focusQuiet(named ? field : cancel);
      }
    });
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      if (!save.disabled) close();
    });
    head.append(heading, dismiss);
    actions.append(cancel, save);
    dialog.append(head, ctx.text.fill(h('strong'), window.PLAN_STEPPER.titleOf(p), '', new Set(), 'title'),
      h('small', 'board-from', `${repo} · ${p.id} · rev ${p.planRev}`));
    if (named) dialog.append(label);
    dialog.append(h('div', remove ? 'plan-bar plan-delete-info' : 'plan-bar plan-name-info',
      copy ? 'Copy the conversation, picks, mockups and pins. Start at $0 with the same cap. Drafts, reviews and issues stay here.'
        : named ? 'Only the name changes. The brief stays as written.' : remove
        ? 'Move to Trash. Restore any time. This keeps all files, costs and GitHub issues. No automatic purge.'
        : 'Return this plan to Saved plans.'), actions, error);
    document.body.append(dialog);
    if (dialog.showModal) dialog.showModal();
    else dialog.open = true;
    ctx.focusQuiet(named ? field : cancel);
  }
  window.PLAN_LIST = { actions, confirm, renderList, lock, lockRun, picker };
})();
