// SPDX-License-Identifier: Apache-2.0
// Saved plans and the access notice shared with the workspace.
(() => {
  'use strict';
  function notice(h, box, r, api) {
    if (r.failed || r.stale) {
      box.append(h('h2', null, r.stale ? 'Plan list is stale' : 'Could not read plans'),
        h('p', 'board-from', r.stale || r.failed),
        h('p', null, r.list ? 'The list may be out of date.' : 'No plans loaded. Your drafts are safe.'),
        api.button(h, 'Retry list', 'btn', 'plan-retry', r.busy, api.retry));
    }
    if (r.readOnly) box.append(h('p', 'board-from', 'Read only. An admin can change plans.'));
  }
  function lockRun(root) {
    root.querySelectorAll(`[id^="plan-rename-"], [id^="plan-move-"], [id^="plan-copy-"], [id^="plan-archive-"], [id^="plan-unarchive-"], [id^="plan-delete-"],
      #plan-start, #plan-budget-edit, #plan-budget-continue, #plan-bar > [id^="plan-rerun-"], #plan-dec-custom, .plan-stage button:disabled:not(#plan-md-copy):not(#plan-md-download)`).forEach((b) => {
      b.disabled = true;
      b.title = 'This plan is running.';
    });
  }
  function lock(studio, h, r, api) {
    const box = h('div', 'plan-stage');
    notice(h, box, r, api);
    if (r.stale && !api.locked) return studio.prepend(box);
    studio.querySelectorAll('.onboard-work button, .onboard-work input, .onboard-work select, .onboard-work textarea, #plan-budget-edit, #plan-budget-continue, #plan-budget-dialog button, #plan-budget-dialog input').forEach((b) => {
      if (!b.matches('#plan-cancel, #plan-close, #plan-review-close, #plan-review-stop, #plan-note-close, .plan-dec-row, #plan-dec-prev, #plan-dec-next, #plan-dec-draft, .plan-file-dec, #plan-go-file, #plan-md-copy, #plan-md-download, .plan-copy-answer, .plan-point-more, .opt-zoom')) b.disabled = true;
    });
    if (box.childNodes.length) studio.prepend(box);
  }
  function picker(h, view, select) {
    const project = select(h, 'plan-scope', 'Plan project', view.repos.map((v) => [v, v]), view.repo);
    project.addEventListener('change', () => view.choose(project.value));
    return project;
  }
  function filters(h, api, state, counts, showCounts, onFilter) {
    const controls = h('div', 'plan-filters plans-toolbar'), search = h('input', 'plans-search');
    search.id = 'plan-query';
    search.type = 'search';
    search.maxLength = window.CT_SHELL.PLAN_QUERY_MAX;
    search.setAttribute('aria-label', 'Filter saved plans');
    search.placeholder = 'Filter plans...';
    search.value = state.q;
    search.addEventListener('input', () => { state.q = search.value.slice(0, search.maxLength); onFilter(); });
    const group = h('div', 'filter-pills ct-seg');
    group.setAttribute('role', 'group');
    group.setAttribute('aria-label', 'Plan status');
    const pills = new Map();
    for (const [name, count] of Object.entries(counts)) {
      const active = state.filter === name;
      const b = api.button(h, name, active ? 'filter-pill active' : 'filter-pill', `plan-filter-${name}`, false,
        () => { state.filter = name; onFilter(); });
      let countEl = null;
      if (showCounts) {
        countEl = h('span', null, String(count));
        b.append(' (', countEl, ')');
      }
      b.setAttribute('aria-pressed', String(active));
      pills.set(name, { btn: b, countEl });
      group.append(b);
    }
    controls.append(h('h2', null, 'Saved Plans'), group);
    const sync = (nextCounts) => {
      if (search.value !== state.q) search.value = state.q;
      for (const [name, { btn, countEl }] of pills) {
        const active = state.filter === name;
        btn.className = active ? 'filter-pill active' : 'filter-pill';
        btn.setAttribute('aria-pressed', String(active));
        if (countEl) countEl.textContent = String(nextCounts[name]);
      }
    };
    return { controls, search, sync };
  }
  function moveButton(h, ctx, api, p, dr) {
    const ms = window.PLAN_ACTIONS.moveState(p, api.repo, api.hostRepos, { locked: api.locked, inFlight: api.inFlight(p) });
    const btn = api.button(h, 'Move to…', 'btn btn-quiet', `plan-move-${p.id}`, ms.disabled,
      () => moveDialog(h, ctx, api, p, document.getElementById('plan-header-more'), ms, dr));
    if (ms.title) btn.title = ms.title;
    return btn;
  }
  function openPlan(api, p) {
    api.screen('work', p.id, p.draftPoints || p.recoverable || p.recoveryError ? 'document' : 2);
  }
  function actions(row, api, p, h, ctx, dr) {
    function menu(id, label, fill) {
      const wrap = h('div', 'plan-menu'), panel = h('div', 'ct-pop');
      panel.hidden = true;
      panel.id = id + '-panel';
      const toggle = api.button(h, label, 'btn btn-quiet', id, false, () => window.CT_OVERLAYS.popover(toggle, panel, fill));
      toggle.setAttribute('aria-expanded', 'false');
      toggle.setAttribute('aria-controls', panel.id);
      panel.addEventListener('click', (e) => {
        if (e.target.closest('button') && !panel.hidden) window.CT_OVERLAYS.close(false);
      });
      wrap.append(toggle, panel);
      row.append(wrap);
      return panel;
    }
    const saved = menu('plan-switch', 'Saved plans ▾', () => {
      saved.replaceChildren();
      for (const other of api.read.list) {
        if (other.deletedAt) continue;
        const item = api.button(h, '', 'btn btn-quiet', 'plan-switch-' + other.id, false, () => openPlan(api, other));
        ctx.text.fill(item, window.PLAN_ACTIONS.titleOf(other), '', new Set(), 'title');
        if (other.archivedAt) item.append(ctx.chip('Archived', 'quiet'));
        if (other.id === p.id) item.setAttribute('aria-current', 'true');
        saved.append(item);
      }
    });
    const more = menu('plan-header-more', 'More');
    more.append(api.manage(p, 'rename', 'Rename', 'btn btn-quiet'), moveButton(h, ctx, api, p, dr),
      api.manage(p, 'copy', 'Duplicate', 'btn btn-quiet'),
      api.archive(p), api.manage(p, 'delete', 'Delete', 'btn btn-quiet board-danger'));
    if (api.inFlight(p)) lockRun(more);
  }
  const OPPOSITE_ACT = { archive: 'unarchive', unarchive: 'archive', delete: 'restore', restore: 'delete' };
  const PLAN_VERBS = {
    rename: ['Saving', 'Saved'],
    copy: ['Duplicating', 'Duplicated'],
    move: ['Moving', 'Moved'],
    delete: ['Moving to Trash', 'Moved to Trash'],
    restore: ['Restoring', 'Restored'],
    archive: ['Archiving', 'Archived'],
    unarchive: ['Unarchiving', 'Unarchived'],
    purge: ['Deleting', 'Deleted'],
    'empty-trash': ['Deleting', 'Deleted'],
  };
  function startPlanFb(repo, planId, act, btn, opts = {}) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) return null;
    const key = opts.key || `plan:${repo}:${planId}:${act}`;
    const [defRun, defDone] = PLAN_VERBS[act] || ['Saving', 'Saved'];
    const el = btn && btn.isConnected ? btn : null;
    if (el) el.dataset.focus = key;
    if (!el && !opts.allowNoBtn) return null;
    return af.start({
      key,
      focus: key,
      btn: el,
      inline: false,
      repo,
      page: 'Plan',
      dest: (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'plan',
      sub: '',
      running: opts.running || defRun,
      done: opts.done || defDone,
      items: opts.items || [],
      hasRows: Boolean(opts.hasRows),
      onRetry: null,
      onDraw: opts.onDraw || null,
    });
  }
  function editForm(h, api, p, edit, off, cancel, save) {
    const form = h('div', 'edit-form'), buttons = h('div', 'plan-name-actions');
    const heading = h('strong', null, 'Edit plan');
    heading.id = `plan-title-${p.id}`;
    form.append(heading);
    for (const [key, label] of [['name', 'Plan title'], ['description', 'Plan description']]) {
      const field = h(key === 'name' ? 'input' : 'textarea', 'field');
      field.id = `plan-${key}-${p.id}`;
      field.setAttribute('aria-label', label);
      if (key === 'description') field.rows = 3;
      field.value = edit[key];
      field.disabled = edit.saving;
      field.addEventListener('input', () => { edit[key] = field.value; });
      form.append(field);
    }
    const saveBtn = api.button(h, 'Save changes', 'btn btn-xs btn-primary', `plan-save-${p.id}`, off, save);
    saveBtn.dataset.focus = `plan:${api.repo}:${p.id}:rename`;
    buttons.append(api.button(h, 'Cancel', 'btn btn-xs', `plan-cancel-${p.id}`, edit.saving, cancel), saveBtn);
    form.append(buttons);
    if (edit.rev !== p.planRev) form.append(h('p', 'board-danger', 'This plan changed. Cancel and edit the latest version.'));
    return form;
  }
  function planHead(h, ctx, { p, title }, repo) {
    const head = h('div', 'saved-card-head'), info = h('div', 'plan-list-info');
    const name = h('strong', 'plan-title');
    name.id = `plan-title-${p.id}`;
    info.append(ctx.text.fill(name, title, '', new Set(), 'title'));
    if (p.issueNum) info.append(h('span', 'issue-pill', `Refining #${p.issueNum}`));
    head.append(info, ctx.chip(repo, 'quiet'));
    return head;
  }
  function planRow(h, ctx, api, item, state, change, openPurge, blocked) {
    const { p, title, spend, seat, shots, label, when, locked } = item;
    const row = h('article', 'plan-resume-row saved-card' + (p.archivedAt && !p.deletedAt ? ' archived' : ''));
    row.setAttribute('aria-labelledby', `plan-title-${p.id}`);
    row.classList.toggle('is-selected', p.id === api.selected);
    const off = blocked || locked;
    const edit = state.edits.get(p.id);
    if (edit && !p.deletedAt) {
      row.append(editForm(h, api, p, edit, off || edit.rev !== p.planRev, () => {
        window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:rename`);
        state.edits.delete(p.id);
        api.refresh();
        ctx.focusQuiet(document.getElementById(`plan-edit-${p.id}`));
      }, (event) => change(p, 'rename', { name: edit.name, description: edit.description }, event?.currentTarget)));
      return row;
    }
    row.append(planHead(h, ctx, item, api.repo));
    if (typeof p.description === 'string' && p.description) row.append(ctx.text.fill(h('p'), p.description, '', new Set(), 'reason'));
    const meta = h('div', 'saved-card-meta'), foot = h('div', 'saved-card-foot'), acts = h('div', 'card-icon-acts');
    if (seat) {
      const model = ctx.chip('', 'quiet');
      model.classList.add('saved-card-seat');
      ctx.text.fill(model.lastElementChild, seat, '', new Set(), 'title');
      meta.append(model);
    }
    if (spend) meta.append(spendChip(ctx, spend));
    meta.append(ctx.chip(item.badge, item.tone));
    if (shots) meta.append(ctx.chip(`🖼 ${shots} screenshot${shots === 1 ? '' : 's'}`, 'quiet'));
    meta.append(label, ctx.since(when, ' ago'));
    foot.append(acts);
    const action = (act, label, fn = (event) => change(p, act, undefined, event?.currentTarget)) => {
      const danger = act === 'delete' || act === 'purge';
      const btn = api.button(h, label, 'btn btn-xs' + (danger ? ' board-danger' : ''), `plan-${act}-${p.id}`,
        off || (act === 'copy' && !window.CT_SHELL.planCopyReady(p)), fn);
      if (PLAN_VERBS[act]) btn.dataset.focus = `plan:${api.repo}:${p.id}:${act}`;
      acts.append(btn);
    };
    if (p.deletedAt) {
      action('restore', 'Restore');
      action('purge', 'Delete forever', (event) => openPurge(p, event?.currentTarget, title));
    } else {
      action('edit', 'Rename', () => {
        state.edits.set(p.id, { rev: p.planRev, name: title, description: p.description || '' });
        api.refresh();
        ctx.focusQuiet(document.getElementById(`plan-name-${p.id}`));
      });
      action('copy', 'Duplicate', (event) => change(p, 'copy', { name: window.CT_SHELL.planCopyName(title) }, event?.currentTarget));
      if (p.archivedAt) action('unarchive', 'Unarchive');
      else action('archive', 'Archive');
      action('delete', 'Delete');
      foot.prepend(api.button(h, 'Open →', 'btn btn-primary btn-xs saved-card-open', `plan-resume-${p.id}`, false, () => openPlan(api, p)));
    }
    row.append(meta, foot);
    return row;
  }
  function spendChip(ctx, spend) {
    const chip = ctx.chip(spend, 'quiet');
    chip.classList.add('saved-card-spend');
    return chip;
  }
  function trashBarEl(h, ctx, api, r, draft, blocked) {
    const trashBar = h('div', 'plan-trash-bar');
    trashBar.append(h('span', 'board-from', 'Plans in Trash do not auto-expire.'));
    const emptyBtn = api.button(h, 'Empty Trash', 'btn btn-xs board-danger', 'plan-empty-trash',
      draft.busy || blocked, (event) => emptyTrash(h, ctx, api, r, draft, event.currentTarget));
    if (r.readOnly) emptyBtn.title = 'Read only. An admin can change plans.';
    trashBar.append(emptyBtn);
    return trashBar;
  }
  function syncTrashBar(h, ctx, api, r, draft, blocked, controls, cur, show) {
    if (show && !cur) {
      const bar = trashBarEl(h, ctx, api, r, draft, blocked);
      controls.after(bar);
      return bar;
    }
    if (!show && cur) cur.remove();
    return show ? cur : null;
  }
  function syncEmpty(h, ctx, api, state, counts, grid, cur, show, onFilter) {
    if (!show) {
      if (cur) cur.remove();
      return null;
    }
    const next = emptyList(h, ctx, api, state, counts, onFilter);
    if (cur) cur.replaceWith(next);
    else grid.before(next);
    return next;
  }
  function renderList(h, ctx, currentView, workspace, load, redraw, filterSnap) {
    const box = h('section', 'plan-resume');
    box.setAttribute('aria-label', 'Saved plans');
    const { repo, r } = currentView().target;
    // An open plan can return to another project's list. Keep each project's notice visible once.
    for (const source of new Set([workspace.repo, repo].filter(Boolean))) {
      const { listNotice } = window.PLAN_STATE.draftOf(source);
      if (!listNotice) continue;
      const status = h('div', 'plan-bar plan-trash-status');
      status.setAttribute('role', 'status');
      if (source !== repo) status.append(ctx.chip(source, 'quiet'));
      status.append(ctx.text.fill(h('span'), listNotice, '', new Set(), 'reason'));
      box.append(status);
    }
    if (!repo) {
      const status = h('div', 'plan-list-status');
      status.append(h('h2', null, 'Choose a project to see its plans.'));
      box.append(status);
      return box;
    }
    const draft = window.PLAN_STATE.draftOf(repo);
    const api = { button: workspace.button, reread: workspace.reread, repo,
      selected: window.PLAN_STATE.selected(draft, r.list)?.id,
      refresh: () => redraw(repo),
      screen: (name, id, stage) => workspace.screen(name, id, stage, repo),
      retry: () => { r.at = 0; load(repo, false); } };
    const state = draft.list ??= { q: '', filter: 'Active', edits: new Map() };
    const compute = () => window.CT_SHELL.planList(r.list || [], state, {
      file: draft.file,
      money: ctx.money,
      modelName: (m) => ctx.modelName(m, api.repo),
    });
    const initial = compute();
    const blocked = Boolean(!r.list || r.failed || r.readOnly);
    let trashBar = null, emptyEl = null;
    const change = (p, act, fields, btn) => changePlan(h, ctx, api, r, draft, p, act, fields, btn);
    const openPurge = (p, from, title) => confirmPurge(h, ctx, api, r, draft, p, from, title);
    const grid = h('div', 'plans-grid');
    const { controls, search, sync } = filters(h, api, state, initial.counts, Boolean(r.list), () => patch());
    box.prepend(controls);
    const apply = (data) => {
      const { counts, rows } = data || compute();
      const nowBlocked = Boolean(!r.list || r.failed || r.readOnly);
      sync(counts);
      trashBar = syncTrashBar(h, ctx, api, r, draft, nowBlocked, search, trashBar, state.filter === 'Trash' && counts.Trash > 0);
      emptyEl = syncEmpty(h, ctx, api, state, counts, grid, emptyEl, Boolean(!r.failed && r.list && !rows.length), patch);
      grid.replaceChildren(...rows.map((row) => planRow(h, ctx, api, row, state, change, openPurge, draft.busy || nowBlocked)));
      if (box.isConnected) window.ACT_FEEDBACK?.sync?.(box);
    };
    function patch() {
      apply();
      const view = currentView(), parts = view.renderParts;
      (parts.saved || parts.body).listFilter = filterSnap(state);
      view.renderSig = JSON.stringify(parts);
    }
    box.append(search);
    if (draft.missing) box.append(h('p', 'plan-list-status', `Plan ${draft.missing} is no longer available. Your draft stays with that plan.`));
    if (blocked || r.stale) {
      const status = h('div', 'plan-list-status');
      notice(h, status, r, api);
      if (!r.failed && !r.list) status.append(h('h2', null, 'Reading plans…'), h('p', null, 'No plans loaded. Your drafts are safe.'));
      box.append(status);
    }
    box.append(grid);
    apply(initial);
    return box;
  }
  function emptyList(h, ctx, api, state, counts, onFilter) {
    const blank = h('div', 'plan-list-status');
    const info = window.CT_SHELL.planEmptyState(state, counts);
    blank.append(h('h2', null, info.heading), h('p', 'board-from', info.body));
    if (info.action) {
      blank.append(api.button(h, info.action.label, 'btn', info.action.id, false, () => {
        if (info.action.kind === 'clear') {
          state.q = '';
          onFilter();
          ctx.focusQuiet(document.getElementById('plan-query'));
        } else {
          state.filter = 'Archived';
          onFilter();
          ctx.focusQuiet(document.getElementById('plan-filter-Archived'));
        }
      }));
    }
    return blank;
  }
  function undoInfo(h, ctx, api, r, draft, p, act) {
    if (act !== 'archive' && act !== 'delete') return null;
    // Only undo this write. A later read can already hold someone else's change.
    const changed = r.list.find((x) => x.id === p.id && x.planRev === p.planRev + 1);
    if (r.failed || !changed) return null;
    const archive = act === 'archive', title = window.PLAN_ACTIONS.titleOf(p);
    return {
      detail: archive ? `Archived "${title}"` : `Moved "${title}" to Trash`,
      doneAction: {
        label: 'Undo',
        run: () => {
          window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:${act}`);
          changePlan(h, ctx, api, r, draft, changed, archive ? 'unarchive' : 'restore');
        },
      },
    };
  }
  function undoToast(h, ctx, api, r, draft, p, act) {
    const info = undoInfo(h, ctx, api, r, draft, p, act);
    if (!info) return;
    window.CT_OVERLAYS.toast(ctx.text.fill(h('span'), info.detail, '', new Set(), 'title'), 'ok', info.doneAction.run, 5000);
  }
  async function changePlan(h, ctx, api, r, draft, p, act, fields, btn) {
    const state = draft.list ??= { q: '', filter: 'Active', edits: new Map() };
    const trig = btn || document.getElementById(act === 'rename' ? `plan-save-${p.id}` : `plan-${act}-${p.id}`);
    const fb = startPlanFb(api.repo, p.id, act, trig, { allowNoBtn: true, onDraw: () => api.refresh() });
    if (draft.busy || r.failed || r.readOnly) {
      const msg = 'Cannot change this plan now. Check the plan list.';
      if (fb) fb.fail({ reason: msg });
      else window.CT_OVERLAYS.toast(msg, 'bad');
      return;
    }
    const edit = state.edits.get(p.id);
    draft.busy = true;
    if (edit) edit.saving = true;
    api.refresh();
    try {
      await saveChange(ctx, api.repo, draft, p, act, fields);
      if (OPPOSITE_ACT[act]) window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:${OPPOSITE_ACT[act]}`);
      draft.listNotice = null;
      state.edits.delete(p.id);
      if (act === 'copy') Object.assign(state, { filter: 'Active', q: '' });
      if (draft.screen !== 'work' && draft.last === p.id && (act === 'archive' || act === 'delete' || act === 'purge')) draft.last = null;
      await api.reread(api.repo);
      draft.busy = false;
      if (edit) edit.saving = false;
      api.refresh();
      const undo = undoInfo(h, ctx, api, r, draft, p, act);
      const title = window.PLAN_ACTIONS.titleOf(p);
      if (fb) {
        fb.ok({
          doneText: PLAN_VERBS[act]?.[1] || 'Saved',
          detail: undo ? undo.detail : (act === 'restore' ? `Restored "${title}"` : act === 'unarchive' ? `Unarchived "${title}"` : act === 'copy' ? `Duplicated "${title}"` : act === 'purge' ? `Deleted "${title}"` : `Updated "${title}"`),
          doneAction: undo ? undo.doneAction : null,
          doneDuration: undo ? 5000 : 0,
        });
      } else {
        undoToast(h, ctx, api, r, draft, p, act);
      }
    } catch (err) {
      const lost = isLostReply(err);
      if (lost) await api.reread(api.repo);
      const msg = copyFailMsg(err, lost, act === 'copy' ? 'duplicating' : '');
      draft.busy = false;
      if (edit) edit.saving = false;
      if (fb) {
        if (lost) fb.lost({ msg });
        else fb.fail({ reason: msg });
      } else {
        window.CT_OVERLAYS.toast(ctx.text.fill(h('span'), msg, '', new Set(), 'reason'), 'bad');
      }
      api.refresh();
    }
  }
  const isLostReply = (err) => !err || typeof err.status !== 'number' || err.status >= 500;
  const copyFailMsg = (err, lost, verb) => {
    const base = err && err.message ? err.message : 'The Board lost the reply.';
    return lost && verb ? `${base} Check Saved plans before ${verb} again.` : base;
  };
  async function saveChange(ctx, repo, dr, p, act, fields) {
    const body = { repo, rev: p.planRev, ...fields };
    const res = await ctx.post(`api/plans/${encodeURIComponent(p.id)}/${act}`, body);
    if (fields && res.status === 400) throw Object.assign(new Error('Use one line of 1 to 80 characters.'), { status: 400 });
    if (!res.ok) throw Object.assign(new Error(await res.text() || `The server answered ${res.status}.`), { status: res.status });
    if (act === 'copy') return res.text();
    if (act === 'rename' && fields.name.trim() === p.name &&
        (fields.description === undefined || fields.description === p.description)) return;
    window.PLAN_FILE.stateOf(dr, p.id).pre = null;
  }
  async function submitConfirm({ ctx, repo, dr, p, act, named, reread, openPlan, close, save, cancel, dismiss, field, error }) {
    const copy = act === 'copy', remove = act === 'delete';
    const fb = startPlanFb(repo, p.id, act, save, { key: `plan:${repo}:${p.id}:${act}:dlg` });
    cancel.disabled = dismiss.disabled = field.disabled = true;
    if (!fb) save.disabled = true;
    try {
      const id = await saveChange(ctx, repo, dr, p, act, named ? { name: field.value } : undefined);
      const detail = remove
        ? 'Moved to Trash. Use Trash to restore this plan.'
        : copy ? `Duplicated "${window.PLAN_ACTIONS.titleOf(p)}".`
          : `Renamed to "${field.value.trim()}".`;
      if (remove) Object.assign(dr, { screen: 'list', open: null, armed: null, missing: null, listNotice: detail });
      await reread(repo);
      close(true);
      fb?.ok({ doneText: PLAN_VERBS[act]?.[1] || 'Saved', detail });
      if (copy) openPlan(id);
    } catch (e) {
      const lost = isLostReply(e);
      if (lost) await reread(repo);
      const msg = copyFailMsg(e, lost, copy ? 'duplicating' : '');
      error.replaceChildren();
      if (fb) {
        if (lost) fb.lost({ msg });
        else fb.fail({ reason: msg });
      } else {
        ctx.text.fill(error, msg, '', new Set(), 'reason');
      }
      cancel.disabled = dismiss.disabled = false;
      if (copy && lost) save.disabled = field.disabled = true;
      else { save.disabled = false; field.disabled = false; }
      ctx.focusQuiet(named && !field.disabled ? field : cancel);
    }
  }
  function confirm(h, ctx, button, repo, dr, p, reread, actionLabel, act, openPlan) {
    const copy = act === 'copy', named = copy || act === 'rename', remove = act === 'delete';
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, `${actionLabel} plan`), label = h('label', 'plan-name', 'Plan name · 1–80 characters');
    const field = h('input', 'field'), error = h('div'), actions = h('div', 'plan-name-actions');
    heading.id = `plan-${act}-heading`;
    dialog.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    field.value = copy ? window.CT_SHELL.planCopyName(window.PLAN_ACTIONS.titleOf(p)) : window.PLAN_ACTIONS.nameOf(p) || p.id;
    label.append(field);
    function close(saved = false) {
      if (saved !== true) window.ACT_FEEDBACK?.clear?.(`plan:${repo}:${p.id}:${act}:dlg`);
      dialog.remove();
      ctx.focusQuiet(document.getElementById('plan-header-more') || document.getElementById('plan-query'));
    }
    const dismiss = button(h, 'Close', 'btn btn-quiet', 'plan-close', false, () => close(false));
    const cancel = button(h, 'Cancel', 'btn', 'plan-cancel', false, () => close(false));
    const save = button(h, copy ? 'Duplicate' : named ? 'Save name' : 'Move to Trash',
      remove ? 'btn btn-final' : 'btn btn-primary', named ? 'plan-save-name' : 'plan-confirm-trash', false,
      () => submitConfirm({ ctx, repo, dr, p, act, named, reread, openPlan, close, save, cancel, dismiss, field, error }));
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      if (!cancel.disabled) close();
    });
    head.append(heading, dismiss);
    actions.append(cancel, save);
    dialog.append(head, ctx.text.fill(h('strong'), window.PLAN_ACTIONS.titleOf(p), '', new Set(), 'title'),
      h('small', 'board-from', `${repo} · ${p.id} · revision ${p.planRev}`));
    if (named) dialog.append(label);
    dialog.append(h('div', remove ? 'plan-bar plan-delete-info' : 'plan-bar plan-name-info',
      copy ? 'Copy the conversation, picks and mockups. Start at $0 with the same cap. Drafts, reviews and issues stay here.'
        : named ? 'Only the name changes. The brief stays as written.'
        : 'Move to Trash. Restore any time. This keeps all files, costs and GitHub issues. No automatic purge.'), actions, error);
    document.body.append(dialog);
    if (dialog.showModal) dialog.showModal();
    else dialog.open = true;
    ctx.focusQuiet(named ? field : cancel);
  }
  async function runEmptyTrash({ ctx, api, r, draft, trashed, close, purgeBtn, cancel, dismiss, error }) {
    if (draft.busy || r.failed || r.readOnly) {
      error.replaceChildren();
      ctx.text.fill(error, 'Cannot empty Trash now. Check the plan list.', '', new Set(), 'reason');
      return;
    }
    const fbKey = `plan:${api.repo}:empty-trash`;
    const fb = startPlanFb(api.repo, 'trash', 'empty-trash', purgeBtn, {
      key: fbKey,
      items: trashed.map((p) => p.id),
      hasRows: false,
      running: 'Deleting',
      done: 'Deleted',
    });
    if (!fb) purgeBtn.disabled = true;
    cancel.disabled = dismiss.disabled = true;
    draft.busy = true;
    api.refresh();
    let deleted = 0;
    const failures = [];
    try {
      for (let i = 0; i < trashed.length; i++) {
        const p = trashed[i];
        fb?.progress({ completed: i, currentKey: p.id });
        try {
          await saveChange(ctx, api.repo, draft, p, 'purge');
          deleted += 1;
          fb?.progress({ completed: deleted });
          if (draft.screen !== 'work' && draft.last === p.id) draft.last = null;
        } catch (err) {
          const msg = err && err.message ? err.message : 'The Board lost the reply.';
          failures.push({ title: window.PLAN_ACTIONS.titleOf(p), msg });
        }
      }
      await api.reread(api.repo);
      if (!failures.length) {
        const detail = `Emptied Trash. Permanently deleted ${deleted} ${deleted === 1 ? 'plan' : 'plans'}.`;
        draft.listNotice = detail;
        close(true);
        fb?.ok({ doneText: `Deleted ${deleted} ${deleted === 1 ? 'plan' : 'plans'}`, detail });
        return;
      }
      const summary = `Deleted ${deleted} of ${trashed.length}. ${failures.length} failed.`;
      const reason = failures.map((f) => `${f.title}: ${f.msg}`).join('; ');
      error.replaceChildren();
      if (fb) {
        fb.fail({ summary, reason });
        purgeBtn.disabled = true;
      } else {
        ctx.text.fill(error, `${summary} ${reason}`, '', new Set(), 'reason');
      }
      cancel.textContent = 'Close';
      cancel.disabled = dismiss.disabled = false;
      ctx.focusQuiet(cancel);
    } finally {
      draft.busy = false;
      api.refresh();
    }
  }
  async function runPurge({ ctx, api, r, draft, p, title, close, purgeBtn, cancel, dismiss, error }) {
    if (draft.busy || r.failed || r.readOnly) {
      error.replaceChildren();
      ctx.text.fill(error, 'Cannot delete this plan now. Check the plan list.', '', new Set(), 'reason');
      return;
    }
    const fbKey = `plan:${api.repo}:${p.id}:purge:dlg`;
    const fb = startPlanFb(api.repo, p.id, 'purge', purgeBtn, { key: fbKey });
    if (!fb) purgeBtn.disabled = true;
    cancel.disabled = dismiss.disabled = true;
    draft.busy = true;
    api.refresh();
    let closed = false;
    try {
      await saveChange(ctx, api.repo, draft, p, 'purge');
      if (draft.screen !== 'work' && draft.last === p.id) draft.last = null;
      await api.reread(api.repo);
      draft.busy = false;
      api.refresh();
      closed = true;
      close(true);
      fb?.ok({ doneText: 'Deleted', detail: `Deleted "${title}"` });
    } catch (err) {
      const lost = isLostReply(err);
      if (lost) await api.reread(api.repo);
      const msg = copyFailMsg(err, lost, 'deleting');
      error.replaceChildren();
      if (fb) {
        if (lost) fb.lost({ msg });
        else fb.fail({ reason: msg });
      } else {
        ctx.text.fill(error, msg, '', new Set(), 'reason');
      }
      cancel.disabled = dismiss.disabled = false;
      purgeBtn.disabled = lost;
      ctx.focusQuiet(purgeBtn.disabled ? cancel : purgeBtn);
    } finally {
      if (!closed) {
        draft.busy = false;
        api.refresh();
      }
    }
  }
  function confirmPurge(h, ctx, api, r, draft, p, from, title) {
    const info = h('div', 'plan-bar plan-delete-info');
    info.append(ctx.text.fill(h('strong'), title, '', new Set(), 'title'),
      h('p', null, 'This plan, its saved drafts and its screenshots will be permanently deleted. You cannot undo this.'));
    trashDialog(h, ctx, api, from, 'purge', 'Delete forever', info,
      (controls) => runPurge({ ctx, api, r, draft, p, title, ...controls }), `plan:${api.repo}:${p.id}:purge:dlg`);
  }
  function emptyTrash(h, ctx, api, r, draft, from) {
    const trashed = (Array.isArray(r.list) ? r.list : []).filter((p) => p && p.deletedAt);
    if (!trashed.length || draft.busy || r.failed || r.readOnly) return;
    const countText = `${trashed.length} ${trashed.length === 1 ? 'plan' : 'plans'}`;
    const info = h('div', 'plan-bar plan-delete-info',
      `Permanently delete ${countText} in Trash and their screenshots. This cannot be undone. Plans in Trash do not auto-expire.`);
    trashDialog(h, ctx, api, from, 'empty-trash', 'Empty Trash', info,
      (controls) => runEmptyTrash({ ctx, api, r, draft, trashed, ...controls }), `plan:${api.repo}:empty-trash`);
  }
  function trashDialog(h, ctx, api, from, act, label, info, submit, fbKey) {
    if (document.getElementById(`plan-${act}-dialog`)) return;
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, label);
    const error = h('div'), acts = h('div', 'plan-name-actions');
    dialog.id = `plan-${act}-dialog`;
    heading.id = `plan-${act}-heading`;
    dialog.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    const close = (saved = false) => {
      if (fbKey && saved !== true && window.ACT_FEEDBACK?.stateOf?.(fbKey)?.phase !== 'ok') {
        window.ACT_FEEDBACK?.clear?.(fbKey);
      }
      dialog.remove();
      ctx.focusQuiet(document.getElementById(from?.id) || document.getElementById('plan-filter-Trash') || document.getElementById('plan-query'));
    };
    const dismiss = api.button(h, 'Close', 'btn btn-quiet', 'plan-close', false, () => close(false));
    const cancel = api.button(h, 'Cancel', 'btn', 'plan-cancel', false, () => close(false));
    const purgeBtn = api.button(h, label, 'btn btn-final', `plan-confirm-${act}`, false,
      () => submit({ close, purgeBtn, cancel, dismiss, error }));
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      if (!cancel.disabled) close();
    });
    dialog.addEventListener('click', (event) => {
      if (event.target !== dialog || cancel.disabled) return;
      const { left, right, top, bottom } = dialog.getBoundingClientRect();
      if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) close();
    });
    head.append(heading, dismiss);
    acts.append(cancel, purgeBtn);
    dialog.append(head, info, acts, error);
    document.body.append(dialog);
    if (dialog.showModal) dialog.showModal();
    else dialog.open = true;
    ctx.focusQuiet(cancel);
  }
  async function submitMove({ ctx, api, p, dr, to, close, save, cancel, dismiss, field, error }) {
    const fb = startPlanFb(api.repo, p.id, 'move', save, { key: `plan:${api.repo}:${p.id}:move:dlg` });
    cancel.disabled = dismiss.disabled = field.disabled = true;
    if (!fb) save.disabled = true;
    try {
      const res = await ctx.post(`api/plans/${encodeURIComponent(p.id)}/move`, { repo: api.repo, to, rev: p.planRev });
      if (!res.ok) throw Object.assign(new Error(await res.text() || `The server answered ${res.status}.`), { status: res.status });
      Object.assign(dr, { screen: 'list', open: null, armed: null, missing: null, listNotice: `Moved plan to ${to}.` });
      await api.reread(api.repo);
      await api.reread(to);
      close(true);
      const detail = `Moved "${window.PLAN_ACTIONS.titleOf(p)}" to ${to}`;
      if (fb) fb.ok({ doneText: 'Moved', detail });
      else window.CT_OVERLAYS?.toast?.(ctx.text.fill(ctx.h('span'), detail, '', new Set(), 'title'), 'ok', null, 5000);
    } catch (e) {
      const lost = isLostReply(e);
      if (lost) { await api.reread(api.repo); await api.reread(to); }
      const msg = copyFailMsg(e, lost, 'moving');
      error.replaceChildren();
      if (fb) {
        if (lost) fb.lost({ msg });
        else fb.fail({ reason: msg });
      } else {
        ctx.text.fill(error, msg, '', new Set(), 'reason');
      }
      cancel.disabled = dismiss.disabled = false;
      if (lost) save.disabled = field.disabled = true;
      else { save.disabled = false; field.disabled = false; }
      ctx.focusQuiet(field.disabled ? cancel : field);
    }
  }
  function moveDialog(h, ctx, api, p, from, ms, dr) {
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, 'Move plan'), label = h('label', 'plan-name', 'Target project');
    const field = api.select(h, 'plan-move-to', 'Target project', ms.targets.map((v) => [v, v]), ms.targets[0]);
    const error = h('div'), acts = h('div', 'plan-name-actions');
    heading.id = 'plan-move-heading';
    dialog.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    label.append(field);
    function close(saved = false) {
      if (saved !== true) window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:move:dlg`);
      dialog.remove();
      ctx.focusQuiet(document.getElementById(from?.id) || document.getElementById('plan-query'));
    }
    const dismiss = api.button(h, 'Close', 'btn btn-quiet', 'plan-close', false, () => close(false));
    const cancel = api.button(h, 'Cancel', 'btn', 'plan-cancel', false, () => close(false));
    const save = api.button(h, 'Move plan', 'btn btn-primary', 'plan-confirm-move', false,
      () => submitMove({ ctx, api, p, dr, to: field.value, close, save, cancel, dismiss, field, error }));
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      if (!cancel.disabled) close();
    });
    head.append(heading, dismiss);
    acts.append(cancel, save);
    dialog.append(head, ctx.text.fill(h('strong'), window.PLAN_ACTIONS.titleOf(p), '', new Set(), 'title'),
      h('small', 'board-from', `${api.repo} · ${p.id} · revision ${p.planRev}`), label,
      h('div', 'plan-bar plan-name-info', 'Move this plan and its messages, decisions, mockups, and reviews to the selected project.'),
      acts, error);
    document.body.append(dialog);
    if (dialog.showModal) dialog.showModal();
    else dialog.open = true;
    ctx.focusQuiet(field);
  }
  window.PLAN_LIST = { actions, changePlan, confirm, moveDialog, emptyTrash, renderList, spendChip, lock, lockRun, picker, isLostReply };
})();
