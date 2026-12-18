// SPDX-License-Identifier: Apache-2.0
// Unlock and New terminal modal helpers for /terminal: mode setup, project list
// population, CLI note updates, and ?open= preselection.
(() => {
  'use strict';

  const OPEN_CLI_MAP = Object.freeze({
    foreman: 'claude',
    claude: 'claude',
    'lane-fast': 'codex',
    fast: 'codex',
    codex: 'codex',
    opencode: 'opencode',
    antigravity: 'antigravity',
    'shell-local': 'shell-local',
    shell: 'shell-local',
    'shell-host': 'shell-host',
  });

  function openUnlockModal(ctx) {
    const { els, state, actions } = ctx;
    actions.setErr(els.unlockError, '');
    const remote = state.mode === 'admin-mfa';
    els.unlockPwRow.hidden = remote;
    els.unlockMode.value = remote ? 'Remote (admin + authenticator)' : 'This machine (local)';
    actions.setModalState(els.modalUnlock, true, remote ? els.unlockCode : els.unlockPw);
  }

  function foremanForRepo(state, repo) {
    if (!repo) return null;
    return state.foremen.find((f) => f && (f.repo === repo || (Array.isArray(f.projects) && f.projects.includes(repo)))) || null;
  }

  function updateCliNote(ctx) {
    const { els, state, actions } = ctx;
    if (state.newKind === 'lane-fast') {
      actions.setText(els.newCliNote, 'Starting here opens the verified Fast lane worktree for the selected project.');
      els.newCliNote.hidden = false;
      return;
    }
    if (els.newCli.value === 'shell-local') {
      els.newCliNote.hidden = true;
      return;
    }
    if (els.newCli.value === 'shell-host') {
      actions.setText(els.newCliNote, 'Opens an isolated SSH shell on the remote build host conveyor-term service.');
      els.newCliNote.hidden = false;
      return;
    }
    const fm = foremanForRepo(state, els.newProject.value);
    if (fm && fm.external) {
      actions.setText(els.newCliNote, 'Running in another terminal. Starting here runs the official Foreman takeover prompt interactively.');
    } else {
      actions.setText(els.newCliNote, 'Starting here launches the official Foreman in the selected project checkout.');
    }
    els.newCliNote.hidden = false;
  }

  function fillNewProjectSelect(ctx, openSpec) {
    const { els, state } = ctx;
    els.newProject.textContent = '';
    const seen = new Set();
    const addOption = (repo, label) => {
      if (!repo || seen.has(repo)) return;
      seen.add(repo);
      const opt = document.createElement('option');
      opt.value = repo;
      opt.textContent = label || repo;
      els.newProject.appendChild(opt);
    };
    for (const target of state.targets) {
      if (target) addOption(target.repo, target.label);
    }
    for (const fm of state.foremen) {
      if (!fm) continue;
      if (fm.repo) addOption(fm.repo, fm.group ? `${fm.repo} (group)` : fm.repo);
      if (Array.isArray(fm.projects)) {
        for (const proj of fm.projects) addOption(proj, proj);
      }
    }
    if (seen.size === 0) {
      const opt = document.createElement('option');
      opt.value = '';
      opt.disabled = true;
      opt.selected = true;
      opt.textContent = 'No local checkouts available';
      els.newProject.appendChild(opt);
      els.newSubmit.disabled = true;
      return;
    }
    els.newSubmit.disabled = false;
    if (openSpec && openSpec.repo && seen.has(openSpec.repo)) {
      els.newProject.value = openSpec.repo;
    }
  }

  function openNewModal(ctx, openSpec) {
    const { els, state, actions } = ctx;
    actions.setErr(els.newError, '');
    state.newKind = openSpec && openSpec.kind === 'lane-fast' ? 'lane-fast' : null;
    const hasHostTarget = state.targets.some((t) => t && t.kind === 'shell-host');
    const allowHost = hasHostTarget && state.newKind !== 'lane-fast';
    if (els.newCliHost) {
      els.newCliHost.hidden = !allowHost;
      els.newCliHost.disabled = !allowHost;
    }
    fillNewProjectSelect(ctx, openSpec);
    const mapped = openSpec && openSpec.kind ? OPEN_CLI_MAP[openSpec.kind] : null;
    if (mapped && (mapped !== 'shell-host' || allowHost)) els.newCli.value = mapped;
    else if (!allowHost && els.newCli.value === 'shell-host') els.newCli.value = 'shell-local';
    updateCliNote(ctx);
    actions.setModalState(els.modalNew, true, els.newSubmit.disabled ? els.newCancel : els.newProject);
  }

  function createTermModals(deps) {
    const ctx = {
      els: deps.els,
      state: deps.state,
      actions: deps.actions,
    };
    return {
      openUnlockModal: () => openUnlockModal(ctx),
      openNewModal: (openSpec) => openNewModal(ctx, openSpec),
      updateCliNote: () => updateCliNote(ctx),
    };
  }

  window.DASH_TERM_MODALS = Object.freeze({ createTermModals });
})();
