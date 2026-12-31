// SPDX-License-Identifier: Apache-2.0
// The step Project of the project wizard (parts/project-wizard.js): the project's name and the setup questions, with the
// questions that have a safe default under Advanced. Change the answers on a failed job opens this step again (W.changing).
// Loaded before parts/project-wizard.js via DASH_PARTS in panels/index.js.
(() => {
  'use strict';

  const KEY_KINDS = [['none', 'No key'], ['settings', 'From the settings'], ['file', 'A key file']];

  function create(d) {
    const { W, ps, pc, hEl, textField, errLine, fillText, ensureTracker, render } = d;
    const actOf = (q) => `pw-q-${q.flag.replace(/^--/, '')}`;

    // An answer can show or hide other rows (questionsOf()).
    function answerQuestion(q, v) {
      const shown = () => ps.questionsOf(W.inspectResult, W.qAnswers).map((s) => s?.flag).join(), before = shown();
      W.qAnswers[q.flag] = v;
      W.fieldErrors.delete(`q:${q.flag}`);
      ps.saveDraft(W, ensureTracker());
      if (shown() !== before) render();
    }

    function selectField(q, opts, val, onPick) {
      const wrap = hEl('div', 'tracker-field tracker-field-full');
      const sel = hEl('select', 'field tracker-input');
      opts.forEach(([v, label]) => { const o = hEl('option', null, label); o.value = v; o.selected = v === val; sel.append(o); });
      sel.dataset.act = actOf(q);
      sel.addEventListener('change', () => onPick(sel.value));
      wrap.append(hEl('label', 'tracker-label', q.text || q.flag), sel);
      return wrap;
    }

    // Where an API key is kept, never the key itself. The answer is empty while the path of the key file is not typed.
    function keyField(q) {
      const kind = ps.keyKind(W.qAnswers[q.flag]);
      const wrap = selectField(q, KEY_KINDS, kind, (v) => { answerQuestion(q, v === 'file' ? '' : v); render(); });
      if (kind === 'file') {
        wrap.append(textField('Path of the key file', String(W.qAnswers[q.flag] ?? ''), 'Full path on the build machine',
          `${actOf(q)}-file`, `q:${q.flag}`, (v) => answerQuestion(q, v)));
      }
      return wrap;
    }

    function questionField(q) {
      if (ps.isKeyQuestion(q)) return keyField(q);
      const val = String(W.qAnswers[q.flag] ?? '');
      if (q.kind === 'choice' && Array.isArray(q.choices) && q.choices.length) {
        const opts = q.choices.map((c) => [c, c]);
        if (!q.detected && !val) opts.unshift(['', 'Choose…']);
        const wrap = selectField(q, opts, val, (v) => answerQuestion(q, v));
        const er = errLine(`q:${q.flag}`);
        if (er) wrap.append(er);
        return wrap;
      }
      return textField(q.text || q.flag, val, q.kind === 'list' ? 'Comma-separated values' : '',
        actOf(q), `q:${q.flag}`, (v) => answerQuestion(q, v));
    }

    function nameFields() {
      if (W.flow !== 'create') {
        return [textField('Project name', W.projectName, 'my-project', 'pw-name', 'name',
          (v) => { W.projectName = v; W.fieldErrors.delete('name'); ps.saveDraft(W, ensureTracker()); })];
      }
      const name = textField('Project name', W.createName, 'my-project', 'pw-name', 'name', (v) => {
        W.createName = v;
        W.fieldErrors.delete('name');
        if (W.changing) return; // the job keeps its folder
        W.createFolder = ps.proposeCreateFolder(v, W.folderBase);
        if (W.createFolder.trim()) W.fieldErrors.delete('createFolder');
        pc.syncCreateTracker();
        ps.saveDraft(W, ensureTracker());
      }, 'text', W.changing && W.nameLocked);
      return [name, errLine('createFolder')].filter(Boolean);
    }

    function advanced(advQs) {
      const det = hEl('details', 'tracker-adv');
      det.open = Boolean(W.projectAdvOpen) || advQs.some((q) => W.fieldErrors.has(`q:${q.flag}`));
      det.addEventListener('toggle', () => { W.projectAdvOpen = det.open; });
      const advBody = hEl('div', 'tracker-adv-body tracker-form-grid');
      const firstKey = advQs.find(ps.isKeyQuestion);
      advQs.forEach((q) => {
        if (q === firstKey) advBody.append(hEl('p', 'tracker-hint tracker-field-full', 'Needed only to pay through an API and not with your login.'));
        advBody.append(questionField(q));
      });
      det.append(hEl('summary', null, 'Advanced'), advBody);
      return det;
    }

    function bodyProject() {
      const out = [hEl('h3', 'board-head', 'Project')];
      const reason = W.changing && (W.jobError || W.job.steps.find((s) => s.state === 'failed')?.reason);
      if (reason) {
        const why = fillText(hEl('div', 'tracker-banner tracker-banner-bad'), reason);
        why.setAttribute('role', 'alert');
        out.push(why);
      }
      const qs = ps.questionsOf(W.inspectResult, W.qAnswers).filter(Boolean);
      const mainGrid = hEl('div', 'tracker-form-grid');
      // The route of a CLI whose key the user names stands with that key.
      const isAdv = (q) => q.safeDefault || q.ifKey;
      mainGrid.append(...nameFields(), ...qs.filter((q) => !isAdv(q)).map(questionField));
      out.push(mainGrid);
      const advQs = qs.filter(isAdv);
      if (advQs.length) out.push(advanced(advQs));
      return out;
    }

    function openAnswers(data) {
      const failed = W.job.steps.find((s) => s.state === 'failed');
      const create = data.kind === 'create';
      d.stopPolling();
      d.pwClear('pw:retry', 'pw:change');
      d.dropDraftPos(); // these answers replace a draft on this page, which is read again from the browser's storage
      Object.assign(W, ps.jobAnswers(data, failed?.reason || ''), {
        changing: true, step: 3, maxStep: 3, projectAdvOpen: true, jobError: null, jobNotice: null,
        flow: create ? 'create' : 'add', projectName: data.name, createName: data.name, createFolder: data.targetDir,
        // After its check, the job of a new project makes the folder and the repository.
        nameLocked: create && W.job.steps.some((s) => s.name === 'check' && s.state === 'done'),
      });
      W.fieldErrors.clear();
      render();
      d.focusFirst();
    }

    // The machine reads the job's questions and answers, so each browser tab can change them.
    function changeAnswers(btn) {
      if (W.retrying || !d.isAdmin()) return;
      const id = W.jobId;
      const fb = d.pwFb(btn, 'pw:change', 'Opening', 'Opened');
      const fail = (reason) => { W.jobError = fb ? null : reason; fb?.fail({ reason }); render(); };
      const here = () => W.jobId === id && W.step === 5 && W.job?.state === 'failed' && !W.retrying;
      render();
      d.apiCall('/api/projects/inspect', {
        method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify({ job: id }),
      }).then((r) => {
        if (!here()) { d.pwClear('pw:change'); return; }
        if (r.ok) openAnswers(r.data);
        else fail(r.data.error || `Could not read the answers of this job (HTTP ${r.status}).`);
      }).catch(() => {
        if (here()) fail('Could not reach the Board server to read the answers of this job.');
        else d.pwClear('pw:change');
      });
    }

    function leaveAnswers() {
      Object.assign(W, { changing: false, step: 5, maxStep: 5 });
      W.fieldErrors.clear();
    }

    return { bodyProject, changeAnswers, leaveAnswers };
  }

  window.DASH_APP.part('project-wizard-project', () => ({ create }));
})();
