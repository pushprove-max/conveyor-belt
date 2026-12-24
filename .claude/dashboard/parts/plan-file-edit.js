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
    dr.note = { word: 'Draft', tone: 'ok', text };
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
    const splitBtn = button(h, 'Split Preview', '', 'plan-edit-split', false, () => setSplit(true));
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
    const { dr, button } = api;
    const save = button(h, 'Save draft', 'btn btn-primary', 'plan-save-draft', false, () => submit(false));
    save.title = 'Save draft (Cmd+Enter or Ctrl+Enter)';
    const hint = window.PLAN_STATE.submitHint(h, 'to save', 'board-from plan-edit-hint');
    const foot = h('div', 'plan-edit-foot'), actions = h('div', 'plan-name-actions');
    const recovery = h('div', 'plan-name-actions');
    const copy = () => JSON.stringify({ markdown: edit.markdown, issues: edit.issues }, null, 2);
    const latest = button(h, 'Load latest', 'btn', 'plan-load-latest', false, () => submit(true));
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
      const controls = box.querySelectorAll('input, textarea, button');
      controls.forEach((el) => { el.disabled = true; });
      dr.busy = true;
      const active = reload ? latest : save, label = active.textContent;
      active.textContent = reload ? 'Loading…' : 'Saving…';
      active.setAttribute('aria-busy', 'true');
      error.replaceChildren();
      try {
        if (reload) show(await latestDraft(api, deps));
        else {
          await saveDraft(ctx, api, edit);
          close();
        }
      } catch (e) {
        deps.fill(ctx, error, e.message);
        actions.before(recovery);
      } finally {
        active.textContent = label;
        active.removeAttribute('aria-busy');
        controls.forEach((el) => { el.disabled = false; });
        dr.busy = false;
        api.paint();
      }
      if (copyBtn.isConnected) ctx.focusQuiet(copyBtn);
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
  async function editor(h, ctx, api, n, deps) {
    const { fill, canEdit, fetchSource } = deps;
    const { dr, plan: p, button } = api;
    const box = h('dialog', 'modal-card plan-confirm plan-edit-modal'), head = h('div', 'plan-start-foot');
    const heading = h('h2', 'grow', `Edit draft · rev ${p.planRev}`), error = h('div');
    const tools = h('div', 'plan-edit-tools');
    heading.id = 'plan-edit-heading';
    box.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    function close() {
      document.removeEventListener('keydown', dismiss, true);
      box.remove();
      ctx.focusQuiet(document.getElementById('plan-edit') || document.getElementById('plan-query'));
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
      heading.textContent = `Edit draft · rev ${edit.rev}`;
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
    } catch (e) {
      loading.remove();
      fill(ctx, error, e.message);
    }
  }
  window.PLAN_FILE_EDIT = { editor };
})();
