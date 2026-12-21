// SPDX-License-Identifier: Apache-2.0
// Draft editor modal for Plan's Issues section (parts/plan-file.js). Loads before plan-file.js (panels/index.js
// DASH_PARTS), which calls window.PLAN_FILE_EDIT.editor() with its fill, canEdit and fetchSource helpers.
(() => {
  'use strict';
  async function saveDraft(ctx, api, edit, box, error, close, fill) {
    const { dr, plan: p, repo } = api;
    const controls = box.querySelectorAll('input, textarea, button');
    controls.forEach((el) => { el.disabled = true; });
    dr.busy = true;
    error.replaceChildren();
    try {
      const { rev, markdown, issues } = edit;
      const res = await ctx.post(`api/plans/${p.id}/edit`, { repo, rev, markdown, issues });
      if (res.status === 400) throw new Error('Use nonblank text without NUL, up to 131071 UTF-8 bytes per field.');
      if (res.status === 413) throw new Error('Reduce the draft to 16 MiB or less.');
      const text = await res.text();
      if (!res.ok) throw new Error(text || `The server answered ${res.status}.`);
      dr.note = { word: 'Draft', tone: 'ok', text };
      dr.armed = null;
      await api.reread(repo);
      close();
    } catch (e) {
      fill(ctx, error, e.message);
      controls.forEach((el) => { el.disabled = false; });
    } finally {
      dr.busy = false;
      api.paint();
    }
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
  function editActions(h, ctx, api, edit, box, error, close, fill) {
    const { dr, button } = api;
    const saveBtn = button(h, 'Save draft', 'btn btn-primary', 'plan-save-draft', false, () => saveDraft(ctx, api, edit, box, error, close, fill));
    saveBtn.title = 'Save draft (Cmd+Enter or Ctrl+Enter)';
    const hint = window.PLAN_STATE.submitHint(h, 'to save', 'board-from plan-edit-hint');
    const actions = h('div', 'plan-name-actions');
    actions.append(button(h, 'Cancel', 'btn', 'plan-cancel', false, close), saveBtn, hint);
    box.addEventListener('keydown', (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!dr.busy && !saveBtn.disabled) saveBtn.click();
    });
    return actions;
  }
  async function editor(h, ctx, api, n, deps) {
    const { fill, canEdit, fetchSource } = deps;
    const { dr, plan: p, button } = api;
    const box = h('dialog', 'modal-card plan-confirm plan-edit-modal'), head = h('div', 'plan-start-foot');
    const heading = h('h2', 'grow', `Edit draft · rev ${p.planRev}`), error = h('div');
    const tools = h('div', 'plan-edit-tools'), state = { split: false, previews: [] };
    heading.id = 'plan-edit-heading';
    box.setAttribute('aria-labelledby', heading.id);
    error.setAttribute('role', 'alert');
    function close() {
      box.remove();
      ctx.focusQuiet(document.getElementById('plan-edit') || document.getElementById('plan-query'));
    }
    const loading = h('p', 'board-from plan-edit-loading', 'Loading saved draft…');
    loading.setAttribute('role', 'status');
    const closeBtn = button(h, 'Close', 'btn btn-quiet', 'plan-close', false, close);
    tools.append(closeBtn);
    head.append(heading, tools);
    box.append(head, loading, error);
    box.addEventListener('cancel', (e) => { e.preventDefault(); if (!dr.busy) close(); });
    document.body.append(box);
    if (box.showModal) box.showModal();
    else box.open = true;
    try {
      const edit = await fetchSource(api, n);
      if (!box.isConnected) return;
      loading.remove();
      if (!canEdit(p, edit)) throw new Error('Reload the page to check this draft.');
      tools.insertBefore(editModeToggle(h, button, state), closeBtn);
      editField(h, box, 'Plan Markdown', edit, 'markdown', 'plan', state);
      edit.issues.forEach((x, i) => {
        const group = h('div', 'plan-stage');
        editField(h, group, `${i + 1} · Issue title`, x, 'title', `title-${i}`, state);
        editField(h, group, 'Issue body', x, 'body', `body-${i}`, state);
        box.append(group);
      });
      box.append(h('div', 'plan-bar plan-name-info', 'Save the plan and issues together. Editing marks any prior review stale. Review remains optional. This does not run a model.'),
        editActions(h, ctx, api, edit, box, error, close, fill), error);
    } catch (e) {
      loading.remove();
      fill(ctx, error, e.message);
    }
  }
  window.PLAN_FILE_EDIT = { editor };
})();
