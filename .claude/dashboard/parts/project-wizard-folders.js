// SPDX-License-Identifier: Apache-2.0
// Build-machine folder picker for the Repository step.
(() => {
  'use strict';

  function create({ W, ps, hEl, mkBtn, textField, errLine, fillText, chipEl, apiCall, hostName, ensureTracker, syncStepNav, render, clearInspectFb }) {
    const modal = hEl('div', 'modal-card pw-folders');
    modal.setAttribute('role', 'dialog');
    modal.setAttribute('aria-modal', 'true');
    let generation = 0;

    function browse(opener, start, existing, destination, select) {
      const title = 'Choose a folder on ' + hostName();
      modal.setAttribute('aria-label', title);
      const header = hEl('div', 'sheet-head');
      header.append(hEl('h2', '', title));
      const body = hEl('div', 'sheet-body');
      const crumbs = hEl('div', 'pw-inline-actions');
      const up = mkBtn('Up one folder', '', 'pw-up', '', () => load(parent));
      const hidden = mkBtn('', 'btn-quiet', 'pw-hidden', '', () => {
        showHidden = !showHidden;
        rows();
      });
      const list = hEl('div', 'pw-section');
      list.setAttribute('aria-live', 'polite');
      const footer = hEl('div', 'pw-section pw-folder-footer');
      const path = hEl('code');
      const reason = hEl('span', 'tracker-hint');
      const actions = hEl('div', 'pw-inline-actions');
      const cancel = mkBtn('Cancel', 'btn-quiet', 'pw-cancel', '', () => window.CT_OVERLAYS.close(true));
      const use = mkBtn('Use this folder', '', 'pw-use', '', () => {
        select(current.path);
        window.CT_OVERLAYS.close(true);
      });
      actions.append(cancel, use);
      footer.append(path, reason, actions);
      body.append(crumbs, up, hidden, list);
      modal.replaceChildren(header, body, footer);
      let current, parent, showHidden = false;

      function navigate(folder, above) {
        parent = above;
        up.disabled = !parent;
        crumbs.replaceChildren();
        if (!folder) return;
        crumbs.append(mkBtn('/', 'btn-quiet', '', '', () => load('/')));
        let base = '/';
        for (const name of folder.split('/').filter(Boolean)) {
          const part = ps.childFolder(base, name);
          crumbs.append(mkBtn(name, 'btn-quiet', '', part, () => load(part)));
          base = part;
        }
      }

      function rows() {
        const count = current.folders.filter(f => f.hidden).length;
        hidden.hidden = !count;
        hidden.textContent = 'Show hidden folders (' + count + ')';
        hidden.setAttribute('aria-pressed', String(showHidden));
        list.replaceChildren();
        for (const f of current.folders) {
          if (!showHidden && f.hidden) continue;
          const row = mkBtn(f.name, 'btn-quiet pw-folder-row', '', '', () => load(ps.childFolder(current.path, f.name)));
          if (f.git) row.append(chipEl('git repository', 'quiet'));
          list.append(row);
        }
        if (!current.folders.length) list.textContent = 'No folders in here';
      }

      async function load(folder) {
        const id = ++generation;
        use.disabled = hidden.hidden = true;
        path.textContent = reason.textContent = '';
        navigate(folder, folder && folder !== '/' ? ps.parentFolder(folder) : null);
        list.textContent = 'Loading folders…';
        body.scrollTop = 0;
        if (window.CT_OVERLAYS.shows(modal)) window.DASH_FOCUS.focusQuiet(cancel);
        try {
          const { ok, data, status } = await apiCall('/api/projects/folders', {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(folder ? { path: folder } : {}),
          });
          if (id !== generation || !window.CT_OVERLAYS.shows(modal)) return;
          if (!ok || !ps.validFolderList(data)) {
            throw new Error(data?.error || 'Could not list folders (HTTP ' + status + ').');
          }
          current = data;
          navigate(data.path, data.parent);
          rows();
          path.textContent = destination(data.path);
          use.disabled = existing && !data.git;
          if (use.disabled) reason.textContent = 'Choose a Git repository. This folder has no .git entry.';
        } catch (error) {
          if (id !== generation || !window.CT_OVERLAYS.shows(modal)) return;
          list.replaceChildren(fillText(hEl('p', 'tracker-banner tracker-banner-bad'), error.message),
            mkBtn('Try again', '', 'pw-retry-folders', '', () => load(folder)));
        }
      }

      window.CT_OVERLAYS.dialog(modal, 'modal', cancel, () => document.querySelector('[data-act="' + opener.dataset.act + '"]'));
      load(start);
    }

    function field(label, key, act) {
      const existing = key === 'target';
      const clone = key === 'targetDir';
      const el = hEl('div', 'tracker-field tracker-field-full');
      const line = hEl('div', 'pw-inline-actions');
      const value = hEl('code', 'pw-folder-value');
      value.dataset.act = act;
      const hint = hEl('span', 'tracker-hint');
      const button = mkBtn('Browse…', '', act + '-browse', label, () => {
        const start = existing ? W.target : clone ? W.cloneBase : W.folderBase;
        const destination = base => {
          if (existing) return base;
          if (clone) return ps.childFolder(base, ps.cloneName(W.target));
          return ps.proposeCreateFolder(W.createName, base) || base;
        };
        browse(button, start, existing, destination, base => {
          if (clone) W.cloneBase = base;
          if (key === 'createFolder') {
            W.folderBase = base;
            W.createFolderTouched = true;
          }
          W[key] = key === 'createFolder' ? ps.proposeCreateFolder(W.createName, base) : destination(base);
          if (key === 'target') clearInspectFb?.();
          W.fieldErrors.delete(key);
          W.maxStep = Math.min(W.maxStep, 1);
          ps.saveDraft(W, ensureTracker());
          render();
        });
      });
      button.setAttribute('aria-haspopup', 'dialog');
      line.append(value, button, hint);
      el.append(hEl('span', 'tracker-label', label), line);
      const error = errLine(key);
      if (error) el.append(error);
      function update() {
        value.textContent = W[key] || (key === 'createFolder' && W.createFolderTouched && W.folderBase) || 'No folder chosen';
        const missing = clone && !ps.cloneName(W.target);
        button.disabled = W.inspecting || missing;
        hint.textContent = missing ? 'Enter the repository address first' : '';
        if (!W.fieldErrors.has(key)) error?.remove();
      }
      update();
      return { el, update };
    }

    function bodyRepo() {
      const seg = hEl('div', 'tracker-seg');
      seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', 'Repository source');
      [['folder', 'Folder on build machine'], ['url', 'Address to clone']].forEach(([val, label]) => {
        const b = mkBtn(label, 'btn-quiet tracker-seg-btn', `pw-mode-${val}`, label, () => {
          if (W.inspecting) return;
          if (val === W.mode) return;
          clearInspectFb?.();
          W.mode = val;
          W.target = '';
          W.targetDir = '';
          W.fieldErrors.delete('target');
          W.fieldErrors.delete('targetDir');
          W.maxStep = Math.min(W.maxStep, 1);
          ps.saveDraft(W, ensureTracker());
          render();
        }, W.inspecting);
        b.setAttribute('aria-pressed', String(W.mode === val));
        seg.append(b);
      });
      const grid = hEl('div', 'tracker-form-grid');
      if (W.mode === 'url') {
        const dir = field('Folder to clone into on build machine', 'targetDir', 'pw-target-dir');
        grid.append(textField('Repository address (https or ssh)', W.target, 'https://github.com/owner/repo.git', 'pw-target', 'target',
          (v) => {
            W.target = v;
            W.fieldErrors.delete('target');
            const name = ps.cloneName(v);
            W.targetDir = W.cloneBase && name ? ps.childFolder(W.cloneBase, name) : '';
            dir.update();
            if (v.trim() !== W.inspectedTarget) { W.maxStep = Math.min(W.maxStep, 1); clearInspectFb?.(); }
            syncStepNav();
            ps.saveDraft(W, ensureTracker());
          }, 'text', W.inspecting), dir.el);
      } else {
        grid.append(field('Folder path on build machine', 'target', 'pw-target').el);
      }
      const out = [hEl('h3', 'board-head', 'Repository'), fillText(hEl('p', 'board-from'), `Choose a folder on \`${hostName()}\` or a repository address to clone onto it.`), seg, grid];
      if (W.inspectResult && W.inspectResult.hasUncommittedChanges) {
        const warn = hEl('div', 'tracker-banner tracker-banner-warn', 'Warning: this folder has changes that are not committed.');
        warn.setAttribute('role', 'status'); out.push(warn);
      }
      return out;
    }
    return { field, bodyRepo };
  }

  window.DASH_APP.part('project-wizard-folders', () => ({ create }));
})();
