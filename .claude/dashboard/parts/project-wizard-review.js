// SPDX-License-Identifier: Apache-2.0
// Review step renderer for the project wizard (parts/project-wizard.js): shows the summary of the
// pending job, uncommitted-change warning, token re-entry prompt after reload, and inspected pack
// commands rendered strictly as plain text (textContent) with an unchecked-by-default approval box.
// Loaded right after parts/project-wizard-finish.js via DASH_PARTS in panels/index.js.
(() => {
  'use strict';

  function reviewAuthSummary(W, st) {
    if (st.draft.type === 'local') return 'No account needed.';
    if (st.authMethod === 'cli' && W.flow === 'create' && W.homeChoice === 'github' && st.draft.type === 'github') return 'GitHub CLI login (conveyor login gh)';
    if (st.authMethod === 'cli') return 'Host CLI login';
    if (st.authMethod === 'saved') return `Saved login (${st.authRef})`;
    if (st.authMethod === 'env') return `Environment variable ${st.envVar || ''}`;
    return `Local token store (${st.authRef || st.draft.authRef || 'default'}, 0600 file only)`;
  }

  function renderCommandsSection(d) {
    const { W, ps, hEl } = d;
    if (W.flow === 'create') return null;
    const cmds = ps.inspectCommands(W.inspectResult);
    if (!cmds.length) return null;
    const sec = hEl('section', 'pw-section');
    sec.dataset.act = 'pw-review-commands';
    const warn = hEl('p', 'tracker-banner tracker-banner-warn', "This project's files name commands that Conveyor runs on the build machine.");
    warn.setAttribute('role', 'status');
    sec.append(warn);
    const ul = hEl('ul', 'pw-command-list');
    cmds.forEach((c) => {
      const li = hEl('li', 'board-from');
      const field = hEl('span', 'tracker-label');
      field.textContent = c.field;
      const code = hEl('code', 'ct-mono');
      code.textContent = c.command;
      li.append(field, ' ', code);
      ul.append(li);
    });
    sec.append(ul);
    const label = hEl('label', 'rules-check pw-commands-confirm');
    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = Boolean(W.commandsApproved);
    cb.dataset.act = 'pw-approve-commands';
    cb.addEventListener('change', () => {
      W.commandsApproved = cb.checked;
      W.startError = null;
    });
    label.append(cb, ' ', hEl('span', null, 'I have read these commands. Run them.'));
    sec.append(label);
    return sec;
  }

  function bodyReview(d) {
    const { W, ps, pc, hEl, textField, fillText, trackerForm, ensureTracker } = d;
    const tf = trackerForm(), st = ensureTracker();
    const pack = tf ? tf.toPackTracker(st.draft) : { type: st.draft.type };
    const isCreate = W.flow === 'create';
    const banner = isCreate
      ? 'Nothing has changed yet.'
      : 'Nothing has changed yet. Open issues that already exist will start held.';
    const out = [hEl('h3', 'board-head', 'Review'), hEl('p', 'tracker-banner tracker-banner-ok', banner)];
    if (!isCreate && W.inspectResult && W.inspectResult.hasUncommittedChanges) {
      out.push(hEl('div', 'tracker-banner tracker-banner-warn', 'Warning: this folder has changes that are not committed.'));
    }
    if (W.startError) {
      const er = hEl('div', 'tracker-banner tracker-banner-bad', W.startError);
      er.setAttribute('role', 'alert');
      out.push(er);
    }
    if (ps.usesAuthPayload(W, st) && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      const warn = hEl('div', 'tracker-banner tracker-banner-warn', 'Enter your token again before setting up the project. It was not kept across reload.');
      warn.setAttribute('role', 'status');
      const wrap = textField('Token', st.tokenDraft, 'Paste token', 'pw-review-token', null, (v) => {
        st.tokenDraft = v;
        W.needsToken = !v.trim();
        W.startError = null;
      }, 'password');
      wrap.prepend(warn);
      out.push(wrap);
    }
    const list = hEl('dl', 'pw-review-list');
    const row = (k, v) => list.append(hEl('dt', 'tracker-label', k), hEl('dd', 'board-from', v));
    if (isCreate) {
      pc.appendReviewRows(row);
    } else {
      row('Project name', W.projectName.trim());
      row('Repository', W.target.trim());
      if (ps.usesTargetDir(W) && W.targetDir.trim()) row('Target folder', W.targetDir.trim());
    }
    row('Issue tracker', ps.trackerSummary(pack, tf));
    row('Authentication', reviewAuthSummary(W, st));
    const args = ps.buildSetupArgs(W.qAnswers, W.inspectResult);
    row('Setup flags', args.length ? args.join(' ') : 'Defaults');
    out.push(list);
    const cmds = renderCommandsSection(d);
    if (cmds) out.push(cmds);
    const trust = ps.copyTrust(W).text;
    if (trust) out.push(fillText(hEl('p', 'tracker-banner tracker-banner-warn'), trust));
    return out;
  }

  function create(d) {
    return { bodyReview: () => bodyReview(d) };
  }

  window.DASH_APP.part('project-wizard-review', () => ({ create }));
})();
