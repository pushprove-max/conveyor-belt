// SPDX-License-Identifier: Apache-2.0
// Draft editor modal for Plan's Issues section (parts/plan-file.js). Loads before plan-file.js (panels/index.js
// DASH_PARTS), which calls window.PLAN_FILE_EDIT.editor() with its fill, canEdit and fetchSource helpers.
(() => {
  'use strict';
  async function saveDraft(ctx, api, edit) {
    const { dr, plan: p, repo } = api;
    const { rev, markdown, issues } = edit;
    const res = await ctx.post(`api/plans/${p.id}/edit`, { repo, rev, markdown, issues });
    if (res.status === 400) throw new Error('Use nonblank text without NUL, up to 131071 UTF-8 bytes per field.');
    if (res.status === 413) throw new Error('Reduce the draft to 16 MiB or less.');
    const text = await res.text();
    if (!res.ok) throw new Error(text || `The server answered ${res.status}.`);
    dr.note = { word: 'Draft', tone: 'ok', text: text.replace(' · rev ', ' · revision ') };
    dr.armed = null;
    await api.reread(repo);
  }
  async function latestDraft(api, deps) {
    const { repo, read, plan } = api;
    await api.reread(repo);
    if (read.failed) throw new Error(read.failed);
    if (read.readOnly) throw new Error('Read only. An admin can change plans.');
    const latest = read.list.find((p) => p.id === plan.id);
    const { list, error } = window.PLAN_FILE.batchOf(latest);
    if (!list.length) throw new Error(error || 'This plan has no editable batch.');
    const edit = await deps.fetchSource({ plan: latest, repo }, list.length);
    if (!deps.canEdit(latest, edit)) throw new Error('This draft is no longer editable.');
    return edit;
  }
  function renderEditPreview(h, body, text) {
    const md = window.PLAN_MD.el(h, text);
    if (!md.childNodes.length) md.append(h('p', 'board-from', 'Nothing to preview yet.'));
    body.replaceChildren(md);
  }
  function editField(h, parent, label, item, key, id, state) {
    const row = h('label', 'plan-name', label), input = h(key === 'title' ? 'input' : 'textarea', 'field');
    input.id = `plan-edit-${id}`;
    if (key !== 'title') input.rows = id === 'plan' ? 16 : 12;
    input.value = item[key];
    input.defaultValue = input.value;
    row.append(input);
    if (key === 'title') {
      input.addEventListener('input', () => { item[key] = input.value; });
      parent.append(row);
      return;
    }
    const wrap = h('div', `plan-edit-split${id === 'plan' ? ' plan-edit-split-plan' : ''}`);
    const preview = h('div', 'plan-edit-preview'), previewBody = h('div', 'plan-edit-preview-body');
    preview.id = id === 'plan' ? 'plan-edit-preview' : `plan-edit-preview-${id}`;
    preview.hidden = true;
    preview.append(h('span', 'plan-edit-preview-label', 'Preview'), previewBody);
    wrap.append(row, preview);
    parent.append(wrap);
    state.previews.push({ wrap, preview, previewBody, getText: () => item[key] });
    input.addEventListener('input', () => {
      item[key] = input.value;
      if (state.split) renderEditPreview(h, previewBody, input.value);
    });
  }
  function editModeToggle(h, button, state) {
    const modes = h('div', 'mode-seg');
    modes.setAttribute('role', 'group');
    modes.setAttribute('aria-label', 'Editor mode');
    const writeBtn = button(h, 'Write', 'active', 'plan-edit-write', false, () => setSplit(false));
    const splitBtn = button(h, 'Split preview', '', 'plan-edit-split', false, () => setSplit(true));
    writeBtn.setAttribute('aria-pressed', 'true');
    splitBtn.setAttribute('aria-pressed', 'false');
    function setSplit(next) {
      state.split = next;
      writeBtn.classList.toggle('active', !next);
      splitBtn.classList.toggle('active', next);
      writeBtn.setAttribute('aria-pressed', String(!next));
      splitBtn.setAttribute('aria-pressed', String(next));
      state.previews.forEach(({ wrap, preview, previewBody, getText }) => {
        wrap.classList.toggle('is-split', next);
        preview.hidden = !next;
        if (next) renderEditPreview(h, previewBody, getText());
      });
    }
    modes.append(writeBtn, splitBtn);
    return modes;
  }
  function allowDiscard(box) {
    const dirty = [...box.querySelectorAll('input, textarea')].some((el) => el.value !== el.defaultValue);
    return !dirty || window.confirm('Discard your unsaved edits?');
  }
  function editActions(h, ctx, api, deps, box, error, close, dismiss, show, edit) {
    const { dr, button, repo, plan } = api;
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    const saveKey = `plan:${repo}:${plan.id}:draft-save`;
    const loadKey = `plan:${repo}:${plan.id}:draft-load`;
    const save = button(h, 'Save draft', 'btn btn-primary', 'plan-save-draft', false, () => submit(false));
    save.dataset.focus = saveKey;
    save.title = 'Save draft (Cmd+Enter or Ctrl+Enter)';
    const hint = window.PLAN_STATE.submitHint(h, 'to save', 'board-from plan-edit-hint');
    const foot = h('div', 'plan-edit-foot'), actions = h('div', 'plan-name-actions');
    const recovery = h('div', 'plan-name-actions');
    const copy = () => JSON.stringify({ markdown: edit.markdown, issues: edit.issues }, null, 2);
    const latest = button(h, 'Load latest', 'btn', 'plan-load-latest', false, () => submit(true));
    latest.dataset.focus = loadKey;
    const copyBtn = ctx.text.rawButton(copy, 'Copy my edits', 'plan-copy-edits');
    recovery.append(copyBtn, latest);
    actions.append(button(h, 'Cancel', 'btn', 'plan-cancel', false, dismiss), save, hint);
    foot.append(error, actions);
    box.onkeydown = (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!dr.busy && !save.disabled) save.click();
    };
    async function submit(reload) {
      if (reload && !allowDiscard(box)) return;
      const active = reload ? latest : save;
      const key = reload ? loadKey : saveKey;
      const otherKey = reload ? saveKey : loadKey;
      const controls = box.querySelectorAll('input, textarea, button');
      controls.forEach((el) => { el.disabled = true; });
      dr.busy = true;
      af?.clear?.(otherKey);
      const fb = af ? af.start({
        key,
        focus: key,
        btn: active,
        inline: false,
        repo,
        page: 'Plan',
        dest: (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'plan',
        sub: '',
        running: reload ? 'Loading' : 'Saving',
        done: reload ? 'Loaded' : 'Saved',
        onRetry: null,
      }) : null;
      error.removeAttribute('role');
      error.replaceChildren();
      let saved = false, failed = false;
      try {
        if (reload) {
          const loaded = await latestDraft(api, deps);
          controls.forEach((el) => { el.disabled = false; });
          dr.busy = false;
          show(loaded);
          fb?.ok({ doneText: 'Loaded' });
          af?.clear?.(loadKey);
          return;
        }
        await saveDraft(ctx, api, edit);
        saved = true;
      } catch (e) {
        failed = true;
        controls.forEach((el) => { el.disabled = false; });
        if (fb) fb.fail({ reason: e.message });
        else { error.setAttribute('role', 'alert'); deps.fill(ctx, error, e.message); }
        actions.before(recovery);
      } finally {
        if (saved) controls.forEach((el) => { el.disabled = false; });
        dr.busy = false;
        api.paint();
      }
      if (saved) {
        close(true);
        fb?.ok({ doneText: 'Saved', detail: dr.note?.text || 'Draft saved.' });
      } else if (failed && copyBtn.isConnected) {
        ctx.focusQuiet(copyBtn);
      }
    }
    return foot;
  }
  function editFields(h, box, edit, state) {
    editField(h, box, 'Plan Markdown', edit, 'markdown', 'plan', state);
    edit.issues.forEach((x, i) => {
      const group = h('div', 'plan-stage');
      editField(h, group, `${i + 1} · Issue title`, x, 'title', `title-${i}`, state);
      editField(h, group, 'Issue body', x, 'body', `body-${i}`, state);
      box.append(group);
    });
  }
  function openEditor(box, dismiss) {
    // Disabling the focused control during a save sends Escape to the page body.
    document.addEventListener('keydown', dismiss, true);
    box.addEventListener('cancel', dismiss);
    document.body.append(box);
    if (box.showModal) box.showModal();
    else box.open = true;
  }
  function restoreEditorFocus(ctx, issueTarget) {
    const target = issueTarget && document.getElementById(issueTarget);
    if (target) ctx.focusInto(target);
    else ctx.focusQuiet(document.getElementById('plan-edit') || document.getElementById('plan-query'));
  }
  async function editor(h, ctx, api, n, deps, issue) {
    const opener = document.activeElement.id;
    const { fill, canEdit, fetchSource } = deps;
    const { dr, plan: p, button } = api;
    const box = h('dialog', 'modal-card plan-confirm plan-edit-modal'), head = h('div', 'plan-start-foot');
    const heading = h('h2', 'grow', `Edit draft · revision ${p.planRev}`), error = h('div');
    const tools = h('div', 'plan-edit-tools');
    heading.id = 'plan-edit-heading';
    box.setAttribute('aria-labelledby', heading.id);
    function close(saved = false) {
      if (!saved) window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:draft-save`);
      window.ACT_FEEDBACK?.clear?.(`plan:${api.repo}:${p.id}:draft-load`);
      document.removeEventListener('keydown', dismiss, true);
      box.remove();
      restoreEditorFocus(ctx, issue && !deps.point && (saved ? 'plan-preflight' : opener));
    }
    function dismiss(e) {
      // Repeated Escape can trigger a native cancel event that cannot be prevented.
      if (e.type === 'keydown' && e.key !== 'Escape') return;
      e.preventDefault();
      if (e.type === 'keydown') e.stopPropagation();
      if (!dr.busy && allowDiscard(box)) close();
    }
    const loading = h('p', 'board-from plan-edit-loading', 'Loading saved draft…');
    loading.setAttribute('role', 'status');
    const closeBtn = button(h, 'Close', 'btn btn-quiet', 'plan-close', false, dismiss);
    tools.append(closeBtn);
    head.append(heading, tools);
    box.append(head, loading, error);
    openEditor(box, dismiss);
    function show(edit) {
      const state = { split: false, previews: [] };
      heading.textContent = `Edit draft · revision ${edit.rev}`;
      tools.replaceChildren(editModeToggle(h, button, state), closeBtn);
      box.replaceChildren(head);
      editFields(h, box, edit, state);
      box.append(h('div', 'plan-bar plan-name-info', 'Save the plan and issues together. Editing marks any prior review stale. Review remains optional. This does not run a model.'),
        editActions(h, ctx, api, deps, box, error, close, dismiss, show, edit));
    }
    try {
      const edit = await fetchSource(api, n);
      if (!box.isConnected) return;
      if (!canEdit(p, edit)) throw new Error('Reload the page to check this draft.');
      show(edit);
      if (issue) ctx.focusInto(box.querySelector(`#plan-edit-body-${issue - 1}`));
    } catch (e) {
      loading.remove();
      error.setAttribute('role', 'alert');
      fill(ctx, error, e.message);
    }
  }
  const reasons = {
    planItem: 'This part of the plan is in no issue yet.',
    notFiled: 'This bullet does not match a plan item.',
    unreadable: "The planner's answer could not be read as a plan.",
    cause: 'Add a Cause section.', design: 'Add a Design section.', benefit: 'Explain the benefit.',
    fence: 'Check where the code block ends.', form: 'Check the issue headings and sections.',
    shape: 'Give the issue a title and a description.', size: 'Shorten the issue.',
    planItems: 'Check which plan items this issue covers.', items: 'List the parts of the plan to build.',
    dependency: 'Check which earlier issues this one needs.', chain: 'Check the order of the issues.',
    mockup: 'Check the mockup for this draft.', range: 'Check the line numbers in the mockup.',
    umbrella: 'Move the mockup lines to the issue that builds them.',
    control: 'Check which issue builds this control.', controls: 'Check the controls in this issue.',
    uncovered: 'Assign the remaining mockup controls to issues.', labels: 'Check the issue labels.',
    privacy: 'Check for private information.', data: 'Check how the issue describes its data.',
    plugin: 'Check the project rules for this issue.',
  };
  function pointView(point, list) {
    const title = (x) => x.title.replace(/\x60(?:check|planissues|conveyor(?:\.sh)?(?: [^\x60]*)?)\x60|\*\*|\x60/g, '')
      .split(/\s+/).filter((word) => !/(?:^|[(:=])(?:~|\.{1,2})?\/|\\|\/.*(?:\/|\.\w)/.test(word)).join(' ').trim();
    const issue = list[point.issue - 1];
    const where = issue ? `${title(issue) || (list.length > 1 ? issue.pos : `Issue ${issue.at}`)} · ` : point.line ? `Line ${point.line} · ` : '';
    const text = where + (reasons[point.kind] || 'Check the draft. Open Technical details for the reason.');
    const choices = [];
    if (point.kind === 'planItem') {
      for (const x of list) {
        const label = [list.length > 1 ? x.pos : x.at, title(x)].filter(Boolean).join(' · ');
        choices.push([x.at, `Add to ${label}`]);
      }
      choices.push(['leave', 'Leave it out']);
    } else if (point.kind === 'notFiled') choices.push(['remove', 'Remove the bullet'], ['note', 'Keep it as a note']);
    return { text, choices };
  }
  function pointsEl(h, ctx, api, list, source, deps) {
    const { plan: p, busy, button, fix } = api, points = p.draftPoints || [];
    if (!list.length && !points.length && !p.recoverable && !p.recoveryError) return null;
    const box = h('section', 'plan-bar plan-points');
    if (p.recoverable) {
      const recover = button(h, 'Recover the draft', 'btn', 'plan-recover', busy, () => fix('recover', undefined, recover));
      recover.dataset.focus = `plan:${api.repo}:${p.id}:recover`;
      box.append(recover);
    }
    if (p.recoveryError && !list.length) box.append(h('strong', null, 'This earlier draft cannot be recovered.'));
    if (list.length) box.append(h('span', null, 'Re-draft replaces the present draft.'));
    if (points.length) {
      box.dataset.tone = 'warn';
      box.append(h('h3', 'board-head', `Draft Validation (${points.length})`));
      const lead = list.length ? 'Your draft is saved. ' : '';
      box.prepend(h('strong', null, `${lead}${points.length} ${points.length === 1 ? 'thing' : 'things'} to fix before you can file it.`));
    } else if (p.draftPoints && list.length && p.batchFresh && !p.recoverable) {
      box.dataset.tone = 'ok';
      box.prepend(h('strong', null, 'Ready to file'));
    }
    if (points.length) appendPoints(box, h, ctx, api, list, source, deps);
    if (points.length || p.recoveryError) {
      const fold = h('details');
      fold.append(h('summary', null, 'Technical details'), h('pre', 'plan-file-body',
        [p.recoveryError, ...points.map((point) => point.text)].filter(Boolean).join('\n\n')));
      box.append(fold);
    }
    return box;
  }
  function repairRequest(points, source) {
    const draftPoints = points.filter((point) => point.kind !== 'planItems');
    const named = new Set(draftPoints.map((point) => point.issue));
    const issues = source?.issues.flatMap(({ title, body }, i) =>
      named.has(i + 1) ? [{ at: i + 1, title, body }] : []);
    return issues?.length && !draftPoints.some((point) => point.kind === 'unreadable') ? { draftPoints, issues } : null;
  }
  function appendPoints(box, h, ctx, api, list, source, deps) {
    const { plan: p, busy, button, fix } = api;
    const off = busy || !deps.canEdit(p, source);
    const plannerOff = window.CT_SHELL.planAtCap(p) || (window.CT_SHELL.planResumable(p) && !p.draftAnswered);
    const repair = repairRequest(p.draftPoints, source);
    for (const [i, point] of p.draftPoints.entries()) {
      const { text, choices } = pointView(point, list), id = `plan-point-${i}`;
      const row = h('div', 'plan-point'), words = deps.fill(ctx, h('div', 'plan-point-short'), text);
      const actions = h('div', 'plan-bar-row');
      row.append(words, actions);
      const more = button(h, 'Show more', 'btn btn-xs plan-point-more', id + '-more', false, () => {
        const short = words.classList.toggle('plan-point-short');
        more.textContent = short ? 'Show more' : 'Show less';
        more.setAttribute('aria-expanded', String(!short));
        measure();
      });
      more.setAttribute('aria-expanded', 'false');
      more.hidden = true;
      function measure() {
        more.hidden = words.classList.contains('plan-point-short') && words.scrollHeight <= words.clientHeight;
      }
      if (window.ResizeObserver) new window.ResizeObserver(measure).observe(words);
      actions.append(more);
      if (point.kind === 'unreadable') {
        row.insertBefore(h('pre', 'plan-file-body', p.lastAnswer), actions);
        const ask = button(h, 'Ask the planner to send it again', 'btn', 'plan-resend',
          busy || plannerOff,
          () => fix('resend', undefined, ask));
        ask.dataset.focus = `plan:${api.repo}:${p.id}:resend`;
        ask.append(' ', window.PLAN_START.costHintEl(h, ctx, p, p));
        actions.append(ctx.text.rawButton(p.lastAnswer, 'Copy', 'plan-copy-answer'), ask);
      } else if (choices.length) {
        for (const [choice, label] of choices) {
          const btn = button(h, label, 'btn', `${id}-${choice}`, off,
            () => fix('choice', { line: point.line, choice }, btn));
          btn.dataset.focus = `plan:${api.repo}:${p.id}:choice:${i}-${choice}`;
          actions.append(btn);
        }
      } else {
        actions.append(button(h, 'Edit this issue', 'btn', id + '-edit', off,
          () => editor(h, ctx, api, list.length, { ...deps, point }, point.issue)));
        if (repair?.draftPoints.includes(point)) {
          const ask = button(h, 'Fix with the planner', 'btn', id + '-repair',
            off || plannerOff, () => fix('repair', repair, ask));
          ask.dataset.focus = `plan:${api.repo}:${p.id}:repair:${i}`;
          ask.append(' ', window.PLAN_START.costHintEl(h, ctx, p, p));
          actions.append(ask);
        }
      }
      box.append(row);
    }
  }
  window.PLAN_FILE_EDIT = { editor, pointsEl, pointView, repairRequest };
})();
