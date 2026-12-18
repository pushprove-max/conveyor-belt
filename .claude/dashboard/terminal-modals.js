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
    'lane-research': 'claude',
    research: 'claude',
    codex: 'codex',
    opencode: 'opencode',
    antigravity: 'antigravity',
    'shell-local': 'shell-local',
    shell: 'shell-local',
    'shell-host': 'shell-host',
  });
  const OPEN_LANE_KIND_MAP = Object.freeze({
    'lane-fast': 'lane-fast',
    'lane-research': 'lane-research',
    research: 'lane-research',
  });
  const NEW_LANE_KINDS = new Set(['lane-fast', 'lane-research']);

  function resolveOpenLaneKind(rawKind) {
    if (!rawKind || !Object.prototype.hasOwnProperty.call(OPEN_LANE_KIND_MAP, rawKind)) return null;
    return OPEN_LANE_KIND_MAP[rawKind];
  }

  function mappedOpenCli(rawKind) {
    if (!rawKind || !Object.prototype.hasOwnProperty.call(OPEN_CLI_MAP, rawKind)) return null;
    return OPEN_CLI_MAP[rawKind];
  }

  function researchCliForRepo(state, repo) {
    const map = state && state.researchClis;
    if (!repo || !map || typeof map !== 'object' || !Object.prototype.hasOwnProperty.call(map, repo)) return null;
    const cli = map[repo];
    return typeof cli === 'string' && cli ? cli : null;
  }

  function buildNewPayload(newKind, repo, cli) {
    if (NEW_LANE_KINDS.has(newKind)) return { kind: newKind, repo, cli };
    return (cli === 'shell-local' || cli === 'shell-host') ? { kind: cli, repo } : { kind: 'foreman', repo, cli };
  }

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

  function syncCliOptions(ctx) {
    const { els, state } = ctx;
    const isResearch = state.newKind === 'lane-research';
    const repo = els.newProject.value;
    const configured = isResearch ? researchCliForRepo(state, repo) : null;
    for (const opt of els.newCli.querySelectorAll('option')) {
      if (opt === els.newCliHost) continue;
      const keep = !isResearch || (configured ? opt.value === configured : opt.value !== 'shell-local');
      opt.disabled = !keep;
      opt.hidden = !keep;
    }
    const hasHostTarget = state.targets.some((t) => t && t.kind === 'shell-host');
    const allowHost = hasHostTarget && state.newKind !== 'lane-fast' && !isResearch;
    if (els.newCliHost) {
      els.newCliHost.hidden = !allowHost;
      els.newCliHost.disabled = !allowHost;
    }
    if (isResearch && configured) {
      els.newCli.value = configured;
    } else if (isResearch && (els.newCli.value === 'shell-local' || els.newCli.value === 'shell-host')) {
      els.newCli.value = 'claude';
    } else if (!isResearch && !allowHost && els.newCli.value === 'shell-host') {
      els.newCli.value = 'shell-local';
    }
    els.newCli.disabled = isResearch && !configured;
    els.newSubmit.disabled = !repo || (isResearch && !configured);
  }

  function updateCliNote(ctx) {
    const { els, state, actions } = ctx;
    if (state.newKind === 'lane-fast') {
      actions.setText(els.newCliNote, 'Starting here opens the verified Fast lane worktree for the selected project.');
      els.newCliNote.hidden = false;
      return;
    }
    if (state.newKind === 'lane-research') {
      const configured = researchCliForRepo(state, els.newProject.value);
      actions.setText(
        els.newCliNote,
        configured
          ? `Starting here launches the guarded Research lane (${configured}) in the verified Research lane worktree. Change lanes.research.cli in .conveyor/project.json to use another CLI.`
          : 'Research lane is not configured in .conveyor/project.json for this project. Set lanes.research and run conveyor.sh lane research create.',
      );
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
    const rawKind = openSpec && openSpec.kind;
    state.newKind = resolveOpenLaneKind(rawKind);
    fillNewProjectSelect(ctx, openSpec);
    syncCliOptions(ctx);
    const mapped = mappedOpenCli(rawKind);
    const allowHost = Boolean(els.newCliHost && !els.newCliHost.disabled);
    if (mapped && state.newKind !== 'lane-research' && (mapped !== 'shell-host' || allowHost)) {
      els.newCli.value = mapped;
    }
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
      syncCliOptions: () => syncCliOptions(ctx),
      updateCliNote: () => updateCliNote(ctx),
    };
  }

  window.DASH_TERM_MODALS = Object.freeze({ createTermModals, buildNewPayload });
})();
