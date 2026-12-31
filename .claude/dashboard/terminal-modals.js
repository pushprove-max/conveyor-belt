// SPDX-License-Identifier: Apache-2.0
// Unlock, New terminal, and Terminal policy modal helpers for /terminal: mode setup,
// project list population, CLI note updates, ?open= preselection, and policy editing.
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
  const OPEN_SESSION_KIND_MAP = Object.freeze({
    'lane-fast': 'lane-fast',
    'lane-research': 'lane-research',
    research: 'lane-research',
    shell: 'shell',
    'shell-local': 'shell',
    'shell-host': 'shell',
  });
  const NEW_LANE_KINDS = new Set(['lane-fast', 'lane-research']);
  const POLICY_MODE_LABELS = Object.freeze({
    off: 'Off',
    local: 'Local',
    'admin-mfa': 'Remote (admin + authenticator)',
  });
  const POLICY_MODE_NOTES = Object.freeze({
    off: 'Disables browser terminals, revokes active unlock grants, and hides the Terminal link on the Board.',
    local: 'Allows signed-in Board admins locally and remotely, plus No login on this device on loopback when no non-admin session is active.',
    'admin-mfa': 'Allows remote HTTPS access on the exact origin below. Requires a named admin session and a fresh authenticator code.',
  });

  function collectTakeoverEls(byId) {
    return {
      modalTakeover: byId('modal-takeover'),
      formTakeover: byId('form-takeover'),
      takeoverTitle: byId('takeover-title'),
      takeoverClose: byId('takeover-close'),
      takeoverCancel: byId('takeover-cancel'),
      takeoverSubmit: byId('takeover-submit'),
      takeoverCli: byId('takeover-cli'),
      takeoverError: byId('takeover-error'),
    };
  }

  function collectPolicyEls(byId) {
    return {
      btnPolicy: byId('btn-policy'),
      emptyPolicy: byId('btn-empty-policy'),
      modalPolicy: byId('modal-policy'),
      formPolicy: byId('form-policy'),
      policyClose: byId('policy-close'),
      policyCancel: byId('policy-cancel'),
      policySubmit: byId('policy-submit'),
      policyReadonly: byId('policy-readonly'),
      policyControls: byId('policy-controls'),
      policyMode: byId('policy-mode'),
      policyModeNote: byId('policy-mode-note'),
      policyOwnerRow: byId('policy-owner-row'),
      policyOwner: byId('policy-owner'),
      policyOriginRow: byId('policy-origin-row'),
      policyOrigin: byId('policy-origin'),
      policyCodeRow: byId('policy-code-row'),
      policyCode: byId('policy-code'),
      policyMfaWarn: byId('policy-mfa-warn'),
      policyError: byId('policy-error'),
    };
  }

  function buildPolicyPayload(mode, origin, code, owner) {
    if (mode === 'off') return { mode: 'off' };
    if (mode === 'local') {
      const cleanOwner = typeof owner === 'string' ? owner.trim() : '';
      return cleanOwner ? { mode: 'local', owner: cleanOwner } : { mode: 'local' };
    }
    if (mode === 'admin-mfa') {
      return {
        mode: 'admin-mfa',
        origin: typeof origin === 'string' ? origin.trim() : '',
        code: typeof code === 'string' ? code.trim() : '',
      };
    }
    return null;
  }

  function policyModeLabel(mode) {
    return Object.prototype.hasOwnProperty.call(POLICY_MODE_LABELS, mode) ? POLICY_MODE_LABELS[mode] : POLICY_MODE_LABELS.off;
  }

  function resolveOpenSessionKind(rawKind) {
    if (!rawKind || !Object.prototype.hasOwnProperty.call(OPEN_SESSION_KIND_MAP, rawKind)) return null;
    return OPEN_SESSION_KIND_MAP[rawKind];
  }

  function activeTargetValue(state, els) {
    return state.newKind === 'shell' ? els.newWhere.value : els.newCli.value;
  }

  function mappedOpenCli(rawKind) {
    if (!rawKind || !Object.prototype.hasOwnProperty.call(OPEN_CLI_MAP, rawKind)) return null;
    return OPEN_CLI_MAP[rawKind];
  }

  function isValidAgentCli(cli) {
    if (typeof cli !== 'string' || !cli) return false;
    return window.DASH_TERM_UI.CLI_OPTIONS.some((item) => item.value !== 'shell-local' && item.value === cli);
  }

  function researchCliForRepo(state, repo) {
    const map = state && state.researchClis;
    if (!repo || !map || typeof map !== 'object' || !Object.prototype.hasOwnProperty.call(map, repo)) return null;
    const cli = map[repo];
    return isValidAgentCli(cli) ? cli : null;
  }

  function researchModelForRepo(state, repo) {
    const map = state && state.researchModels;
    if (!repo || !map || typeof map !== 'object' || !Object.prototype.hasOwnProperty.call(map, repo)) return null;
    const model = map[repo];
    return (typeof model === 'string' && model) ? model : null;
  }

  const researchSetupMod = () => window.DASH_TERM_RESEARCH_SETUP;

  function researchSetupForRepo(state, repo) {
    return researchSetupMod().researchSetupForRepo(state, repo);
  }

  function isResearchSetupEligible(state, repo) {
    return researchSetupMod().isResearchSetupEligible(state, repo, researchCliForRepo(state, repo));
  }

  function buildResearchSetupPayload(repo, cli, model, effort, newFolder) {
    return researchSetupMod().buildResearchSetupPayload(repo, cli, model, effort, newFolder);
  }

  function researchDirtySummary(dirty, hasError) {
    return researchSetupMod().researchDirtySummary(dirty, hasError);
  }

  function activeResearchDirty(state, repo) {
    return (state.newKind === 'lane-research' && isResearchSetupEligible(state, repo)
      && state.researchSetupDirty && state.researchSetupDirty.repo === repo)
      ? state.researchSetupDirty
      : null;
  }

  function modelsForRepoCli(state, repo, cli) {
    if (!repo || !cli || isShellCli(cli)) return [];
    const byRepo = state && state.models;
    if (!byRepo || typeof byRepo !== 'object' || !Object.prototype.hasOwnProperty.call(byRepo, repo)) return [];
    const byCli = byRepo[repo];
    if (!byCli || typeof byCli !== 'object' || !Object.prototype.hasOwnProperty.call(byCli, cli)) return [];
    const list = byCli[cli];
    return Array.isArray(list) ? list.filter((m) => typeof m === 'string' && m) : [];
  }

  function isShellCli(cli) {
    return cli === 'shell-local' || cli === 'shell-host';
  }

  function supportsYoloMode(newKind, cli) {
    if (!cli || isShellCli(cli)) return false;
    return NEW_LANE_KINDS.has(newKind) || cli === 'claude';
  }

  function effortsForCliModel(state, cli, model) {
    if (!cli || !model || isShellCli(cli)) return [];
    const byCli = state && state.efforts;
    if (!byCli || typeof byCli !== 'object' || !Object.prototype.hasOwnProperty.call(byCli, cli)) return [];
    const byModel = byCli[cli];
    if (!byModel || typeof byModel !== 'object' || !Object.prototype.hasOwnProperty.call(byModel, model)) return [];
    const list = byModel[model];
    return Array.isArray(list) ? list.filter((e) => typeof e === 'string' && e) : [];
  }

  function buildNewPayload(newKind, repo, cli, mode, model, effort) {
    const payload = NEW_LANE_KINDS.has(newKind)
      ? { kind: newKind, repo, cli }
      : (isShellCli(cli) ? { kind: cli, repo } : { kind: 'foreman', repo, cli });
    if (supportsYoloMode(newKind, cli) && mode === 'yolo') payload.mode = 'yolo';
    if (!isShellCli(cli) && typeof model === 'string' && model) {
      payload.model = model;
      if (typeof effort === 'string' && effort) payload.effort = effort;
    }
    return payload;
  }

  function openUnlockModal(ctx) {
    const { els, state, actions } = ctx;
    actions.setErr(els.unlockError, '');
    const remote = state.mode === 'admin-mfa';
    els.unlockCodeRow.hidden = !remote;
    els.unlockMode.value = remote ? 'Remote (admin + authenticator)' : 'This machine (local)';
    actions.setModalState(els.modalUnlock, true, remote ? els.unlockCode : els.unlockSubmit);
  }

  function foremanForRepo(state, repo) {
    if (!repo) return null;
    return state.foremen.find((f) => f && (f.repo === repo || (Array.isArray(f.projects) && f.projects.includes(repo)))) || null;
  }

  function shellTargetPolicy(state, repo) {
    const targets = state && Array.isArray(state.targets) ? state.targets : [];
    const hasLocal = Boolean(repo) && targets.some((t) => t && t.repo === repo && t.kind === 'shell-local');
    const hasHost = Boolean(repo) && targets.some((t) => t && t.repo === repo && t.kind === 'shell-host');
    const isLane = Boolean(state && (state.newKind === 'lane-fast' || state.newKind === 'lane-research'));
    const allowHost = hasHost && !isLane;
    const remoteOnly = allowHost && !hasLocal;
    return { hasLocal, hasHost, allowHost, allowLocal: !remoteOnly, remoteOnly };
  }

  function resolveCliValue(current, isResearch, configured, setup, keepSetupCli) {
    if (isResearch) {
      if (configured) return configured;
      if (researchSetupMod().canSetUp(setup)) {
        const def = isValidAgentCli(setup.defaultCli) ? setup.defaultCli : 'claude';
        return (keepSetupCli && current && !isShellCli(current)) ? current : def;
      }
      return (!current || isShellCli(current)) ? 'claude' : current;
    }
    return isShellCli(current) ? 'claude' : current;
  }

  function syncWhereOptions(ctx, policy) {
    const { els } = ctx;
    els.newWhereLocal.hidden = !policy.allowLocal;
    els.newWhereLocal.disabled = !policy.allowLocal;
    els.newWhereHost.hidden = !policy.allowHost;
    els.newWhereHost.disabled = !policy.allowHost;
    const cur = els.newWhere.value;
    if (!policy.allowHost && cur === 'shell-host') els.newWhere.value = 'shell-local';
    else if (policy.remoteOnly && cur !== 'shell-host') els.newWhere.value = 'shell-host';
    else if (!isShellCli(cur)) els.newWhere.value = policy.remoteOnly ? 'shell-host' : 'shell-local';
  }

  function syncModeField(ctx) {
    const { els, state } = ctx;
    const hide = !supportsYoloMode(state.newKind, activeTargetValue(state, els));
    els.newModeRow.hidden = hide;
    els.newMode.disabled = hide;
    if (hide) els.newMode.value = 'auto';
  }

  function syncNewSubmit(ctx) {
    const { els, state, actions } = ctx;
    const repo = els.newProject.value;
    const cli = activeTargetValue(state, els);
    const isResearch = state.newKind === 'lane-research';
    const configured = isResearch ? researchCliForRepo(state, repo) : null;
    const setupEligible = isResearch && isResearchSetupEligible(state, repo);
    const dirty = activeResearchDirty(state, repo);
    if (els.newResearchDirty) {
      const info = dirty ? researchDirtySummary(dirty, Boolean(state.researchSetupError)) : null;
      els.newResearchDirty.hidden = !info;
      if (info) {
        actions.setText(els.newResearchDirtyTitle, info.title);
        actions.setText(els.newResearchDirtyDesc, info.desc);
      }
    }
    els.newSubmit.textContent = setupEligible
      ? (state.researchSetupError ? 'Try again' : (dirty ? 'Use a new folder' : 'Set up and start'))
      : 'Start terminal';
    els.newSubmit.disabled = Boolean(state.researchSetupRunning || state.newStarting) || !repo || !cli
      || (isResearch && ((!configured && !setupEligible) || els.newModel.options.length === 0));
  }

  function syncEffortField(ctx) {
    const { els, state } = ctx;
    const repo = els.newProject.value;
    const cli = els.newCli.value;
    const model = els.newModel.value;
    const setupEligible = state.newKind === 'lane-research' && isResearchSetupEligible(state, repo);
    const setup = setupEligible ? researchSetupForRepo(state, repo) : null;
    const prev = els.newEffort.value;
    const sameContext = els.newEffort.dataset.cli === cli && els.newEffort.dataset.model === model;
    const list = (els.newModelRow.hidden || !model) ? []
      : researchSetupMod().keepChoice(state, effortsForCliModel(state, cli, model), sameContext, prev);
    const hide = els.newModelRow.hidden || !model || isShellCli(cli) || list.length === 0;
    els.newEffort.textContent = '';
    els.newEffort.dataset.cli = cli;
    els.newEffort.dataset.model = model;
    if (hide) {
      els.newEffortRow.hidden = true;
      els.newEffort.disabled = true;
      els.newEffort.value = '';
      return;
    }
    if (!setupEligible) {
      const defOpt = document.createElement('option');
      defOpt.value = '';
      defOpt.textContent = 'CLI default';
      els.newEffort.appendChild(defOpt);
    }
    for (const effort of list) {
      const opt = document.createElement('option');
      opt.value = effort;
      opt.textContent = effort;
      els.newEffort.appendChild(opt);
    }
    els.newEffortRow.hidden = false;
    els.newEffort.disabled = false;
    if (sameContext && (prev ? list.includes(prev) : !setupEligible)) {
      els.newEffort.value = prev;
    } else if (setupEligible) {
      const pref = setup && typeof setup.defaultEffort === 'string' ? setup.defaultEffort : '';
      els.newEffort.value = (pref && list.includes(pref)) ? pref : list[0];
    } else {
      els.newEffort.value = '';
    }
  }

  function preferredResearchModel(state, repo, cli, configured, setupEligible) {
    if (configured) return researchModelForRepo(state, repo);
    const setup = setupEligible ? researchSetupForRepo(state, repo) : null;
    if (!setup) return '';
    const defaultCli = isValidAgentCli(setup.defaultCli) ? setup.defaultCli : 'claude';
    return cli === defaultCli ? setup.defaultModel : '';
  }

  function fillModelOptions(select, list, includeDefault) {
    if (includeDefault) {
      const defOpt = document.createElement('option');
      defOpt.value = '';
      defOpt.textContent = 'CLI default';
      select.appendChild(defOpt);
    }
    for (const model of list) {
      const opt = document.createElement('option');
      opt.value = model;
      opt.textContent = model;
      select.appendChild(opt);
    }
  }

  function resolveModelValue(state, repo, cli, list, opts) {
    const { isResearch, configured, setupEligible, sameContext, prev, pickedDefault } = opts;
    if (sameContext && (prev ? list.includes(prev) : !isResearch || pickedDefault)) return prev;
    if (!isResearch) return '';
    const preferred = preferredResearchModel(state, repo, cli, configured, setupEligible);
    return (preferred && list.includes(preferred)) ? preferred : (list[0] || '');
  }

  function syncModelNote(ctx) {
    const { els, state, actions } = ctx;
    const cli = activeTargetValue(state, els);
    const offered = modelsForRepoCli(state, els.newProject.value, cli);
    const chosen = els.newModel.value;
    const note = researchSetupMod().modelNote(
      state, cli, offered.length > 0, offered.includes(chosen) ? '' : chosen,
    );
    actions.setText(els.newModelNote, note);
    els.newModelNote.hidden = !note;
  }

  function syncModelField(ctx) {
    const { els, state } = ctx;
    const repo = els.newProject.value;
    const cli = activeTargetValue(state, els);
    const kind = state.newKind || 'foreman';
    const isResearch = kind === 'lane-research';
    const configured = isResearch ? researchCliForRepo(state, repo) : null;
    const setupEligible = isResearch && isResearchSetupEligible(state, repo);
    const hide = !repo || !cli || isShellCli(cli) || (isResearch && !configured && !setupEligible);
    const prev = els.newModel.value;
    const sameContext = els.newModel.dataset.repo === repo
      && els.newModel.dataset.cli === cli
      && els.newModel.dataset.kind === kind;
    // With models in the menu, Research lane has CLI default selected only when the user picked it.
    const pickedDefault = sameContext && !prev && els.newModel.options.length > 1;
    els.newModel.textContent = '';
    els.newModel.dataset.repo = repo;
    els.newModel.dataset.cli = cli;
    els.newModel.dataset.kind = kind;
    if (hide) {
      els.newModelRow.hidden = true;
      els.newModel.disabled = true;
      els.newModel.value = '';
    } else {
      const offered = modelsForRepoCli(state, repo, cli);
      const list = researchSetupMod().keepChoice(state, offered, sameContext, prev);
      fillModelOptions(els.newModel, list,
        pickedDefault || researchSetupMod().offersDefault(state, cli, isResearch, offered.length > 0));
      els.newModelRow.hidden = false;
      els.newModel.disabled = els.newModel.options.length === 0;
      els.newModel.value = resolveModelValue(state, repo, cli, list, {
        isResearch, configured, setupEligible, sameContext, prev, pickedDefault,
      });
      syncModelNote(ctx);
    }
    syncEffortField(ctx);
    syncNewSubmit(ctx);
  }

  function syncCliOptions(ctx) {
    const { els, state } = ctx;
    const kind = state.newKind || 'foreman';
    const isShell = kind === 'shell';
    const isResearch = kind === 'lane-research';
    const repo = els.newProject.value;
    const policy = shellTargetPolicy(state, repo);
    els.newCliRow.hidden = isShell;
    els.newWhereRow.hidden = !isShell;
    els.newWhere.disabled = !isShell;
    syncWhereOptions(ctx, policy);
    if (isShell) {
      els.newCli.disabled = true;
      syncModeField(ctx);
      syncModelField(ctx);
      return;
    }
    const configured = isResearch ? researchCliForRepo(state, repo) : null;
    const setup = isResearch && !configured ? researchSetupForRepo(state, repo) : null;
    const setupEligible = researchSetupMod().canSetUp(setup);
    const keepSetupCli = setupEligible
      && els.newCli.dataset.kind === kind
      && els.newCli.dataset.repo === repo
      && els.newCli.dataset.setup === '1';
    els.newCli.value = resolveCliValue(els.newCli.value, isResearch, configured, setup, keepSetupCli);
    els.newCli.dataset.kind = kind;
    els.newCli.dataset.repo = repo;
    els.newCli.dataset.setup = setupEligible ? '1' : '';
    els.newCli.disabled = isResearch && !configured && !setupEligible;
    syncModeField(ctx);
    syncModelField(ctx);
  }

  function choiceSummaryFor(state, repo, cli) {
    if (!repo) return { title: 'No project available', desc: 'Add a local checkout to start a terminal.' };
    if (state.newKind === 'lane-research') {
      const configured = researchCliForRepo(state, repo);
      if (!configured) {
        return researchSetupMod().researchSetupSummary(
          researchSetupForRepo(state, repo), repo, activeResearchDirty(state, repo),
        );
      }
      const activeCli = isValidAgentCli(cli) ? cli : configured;
      const label = window.DASH_TERM_UI.sessionCliLabel({ cli: activeCli });
      return { title: `Research lane · ${label}`, desc: `Research lane with ${label} in the guarded Research lane worktree for ${repo}.` };
    }
    if (!cli) return { title: 'CLI required', desc: 'Select a CLI to start a terminal.' };
    if (state.newKind === 'lane-fast') {
      const label = window.DASH_TERM_UI.sessionCliLabel({ cli });
      return { title: `Fast lane · ${label}`, desc: `Fast lane with ${label} in the verified Fast lane worktree for ${repo}.` };
    }
    if (cli === 'shell-local') {
      return { title: 'Shell · This machine', desc: `Interactive login shell in ${repo}.` };
    }
    if (cli === 'shell-host') {
      return { title: 'Shell · Build host (SSH)', desc: 'Isolated SSH shell on the remote build host conveyor-term service.' };
    }
    const label = window.DASH_TERM_UI.sessionCliLabel({ cli });
    return { title: `Foreman · ${label}`, desc: `Foreman with ${label} in ${repo}.` };
  }

  function updateCliNote(ctx) {
    const { els, state, actions } = ctx;
    const repo = els.newProject.value;
    const cli = activeTargetValue(state, els);
    const summary = choiceSummaryFor(state, repo, cli);
    actions.setText(els.newChoiceTitle, summary.title);
    actions.setText(els.newChoiceDesc, summary.desc);
    let note = '';
    if (repo && state.newKind === 'lane-research') {
      const configured = researchCliForRepo(state, repo);
      const setup = !configured ? researchSetupForRepo(state, repo) : null;
      const activeCli = isValidAgentCli(cli) ? cli : (configured || (setup && setup.defaultCli) || 'claude');
      // With a remote build host, the line under Model gives the reason and CLI default starts.
      if (!state.remoteBuildHost && (configured || researchSetupMod().canSetUp(setup)) && modelsForRepoCli(state, repo, activeCli).length === 0) {
        note = `No models are listed for ${activeCli} on this host. Pick another CLI or run conveyor.sh clis to refresh the host CLI list.`;
      }
    } else if (repo && cli && state.newKind !== 'lane-fast' && state.newKind !== 'shell' && !isShellCli(cli)) {
      const fm = foremanForRepo(state, repo);
      if (fm && fm.external) {
        note = 'Running in another terminal. Use Take over in the session rail to move it here.';
      }
    }
    if (isCopying(state)) note = researchSetupMod().COPYING_NOTE;
    actions.setText(els.newCliNote, note);
    els.newCliNote.hidden = !note;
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
    state.researchSetupError = false;
    state.researchSetupRunning = false;
    state.researchSetupDirty = null;
    const rawKind = openSpec && openSpec.kind;
    state.newKind = resolveOpenSessionKind(rawKind);
    els.newMode.value = 'auto';
    fillNewProjectSelect(ctx, openSpec);
    const mapped = mappedOpenCli(rawKind);
    const policy = shellTargetPolicy(state, els.newProject.value);
    if (!state.newKind && !mapped && policy.remoteOnly) state.newKind = 'shell';
    els.newSession.value = state.newKind || 'foreman';
    delete els.newCli.dataset.kind;
    delete els.newCli.dataset.repo;
    delete els.newCli.dataset.setup;
    syncCliOptions(ctx);
    const canUseMapped = mapped && state.newKind !== 'lane-research'
      && (mapped !== 'shell-host' || policy.allowHost)
      && (mapped !== 'shell-local' || policy.allowLocal);
    if (state.newKind === 'shell') {
      if (canUseMapped && isShellCli(mapped)) els.newWhere.value = mapped;
      else if (policy.remoteOnly) els.newWhere.value = 'shell-host';
      else els.newWhere.value = 'shell-local';
    } else if (canUseMapped && !isShellCli(mapped)) {
      els.newCli.value = mapped;
    }
    syncModeField(ctx);
    syncModelField(ctx);
    updateCliNote(ctx);
    actions.setModalState(els.modalNew, true, els.newProject.value ? els.newProject : els.newCancel);
    researchSetupMod().refreshModels(ctx, () => redrawNewModal(ctx));
  }

  // Research setup holds the fields and draws the dialog itself when it ends.
  function redrawNewModal(ctx) {
    if (ctx.state.openModal !== ctx.els.modalNew || ctx.state.researchSetupRunning) return;
    syncCliOptions(ctx);
    updateCliNote(ctx);
  }

  // Read again at each redraw: the answer that says a project has no copy here can come after the start.
  function isCopying(state) {
    const start = state.newStarting;
    return Boolean(start)
      && researchSetupMod().needsCopy(state, start.kind, start.repo, foremanForRepo(state, start.repo));
  }

  // A copy can take minutes: Start stays off until the returned function runs, whatever field changes meanwhile.
  function beginStart(ctx, kind, repo) {
    const { state, actions } = ctx;
    state.newStarting = { kind, repo };
    syncNewSubmit(ctx);
    if (isCopying(state)) updateCliNote(ctx);
    return async () => {
      const copying = isCopying(state);
      state.newStarting = null;
      syncNewSubmit(ctx);
      if (!copying) return;
      updateCliNote(ctx);
      // The project can be here now, also when a later step of the start failed.
      if (state.unlocked && !state.unloading) await actions.loadTerms();
      redrawNewModal(ctx);
    };
  }

  function syncPolicyOwnerOptions(ctx) {
    const { els, state } = ctx;
    const prev = els.policyOwner.value;
    els.policyOwner.textContent = '';
    const admins = state.policyAdmins;
    if (admins.length <= 1) return;
    const placeholder = document.createElement('option');
    placeholder.value = '';
    placeholder.textContent = 'Select an admin…';
    els.policyOwner.appendChild(placeholder);
    for (const name of admins) {
      const opt = document.createElement('option');
      opt.value = name;
      opt.textContent = name;
      els.policyOwner.appendChild(opt);
    }
    if (prev && admins.includes(prev)) els.policyOwner.value = prev;
  }

  function policyMfaBlockReason(state) {
    if (state.me && state.me.local) {
      return 'Remote mode requires a named admin login session, not local device access.';
    }
    if (state.me && state.me.mfa === false) {
      return 'Enable authenticator MFA on your admin account before saving remote mode.';
    }
    return '';
  }

  function syncPolicyFields(ctx) {
    const { els, state, actions } = ctx;
    const mode = els.policyMode.value;
    const isMfa = mode === 'admin-mfa';
    const isLocalMode = mode === 'local';
    const isLocalUser = Boolean(state.me && state.me.local);
    const needOwner = isLocalMode && isLocalUser && state.policyAdmins.length > 1;
    els.policyOriginRow.hidden = !isMfa;
    els.policyCodeRow.hidden = !isMfa;
    els.policyOwnerRow.hidden = !needOwner;
    if (!isMfa) els.policyCode.value = '';
    const note = Object.prototype.hasOwnProperty.call(POLICY_MODE_NOTES, mode)
      ? POLICY_MODE_NOTES[mode]
      : POLICY_MODE_NOTES.off;
    actions.setText(els.policyModeNote, note);
    const mfaBlock = isMfa ? policyMfaBlockReason(state) : '';
    els.policySubmit.disabled = Boolean(state.policySaving || mfaBlock);
    if (mfaBlock) {
      actions.setText(els.policyMfaWarn, mfaBlock);
      els.policyMfaWarn.hidden = false;
    } else if (isLocalMode && isLocalUser && state.policyAdminsError) {
      actions.setText(els.policyMfaWarn, `Could not load admin accounts: ${state.policyAdminsError}`);
      els.policyMfaWarn.hidden = false;
    } else if (isLocalMode && isLocalUser && state.policyAdmins.length === 0) {
      actions.setText(els.policyMfaWarn, 'No eligible admin account with a password is available for local terminals.');
      els.policyMfaWarn.hidden = false;
    } else {
      els.policyMfaWarn.hidden = true;
      actions.setText(els.policyMfaWarn, '');
    }
  }

  function openPolicyModal(ctx, opener) {
    const { els, state, actions } = ctx;
    const isAdmin = Boolean(state.me && state.me.role === 'admin');
    els.policyCode.value = '';
    actions.setErr(els.policyError, '');
    els.policySubmit.disabled = false;
    if (!isAdmin) {
      const msg = state.meError
        ? `Could not verify admin access. Current mode: ${policyModeLabel(state.mode)}.`
        : `Current mode: ${policyModeLabel(state.mode)}. Only an admin can change terminal mode.`;
      actions.setText(els.policyReadonly, msg);
      els.policyReadonly.hidden = false;
      els.policyControls.hidden = true;
      els.policySubmit.hidden = true;
      els.policyCancel.hidden = true;
      if (state.meError) actions.setErr(els.policyError, state.meError);
      actions.setModalState(els.modalPolicy, true, els.policyClose, opener);
      return;
    }
    els.policyReadonly.hidden = true;
    els.policyControls.hidden = false;
    els.policySubmit.hidden = false;
    els.policyCancel.hidden = false;
    els.policyMode.value = Object.prototype.hasOwnProperty.call(POLICY_MODE_LABELS, state.mode) ? state.mode : 'off';
    if (!els.policyOrigin.value && window.location && typeof window.location.origin === 'string'
        && window.location.origin.startsWith('https://')) {
      els.policyOrigin.value = window.location.origin;
    }
    syncPolicyOwnerOptions(ctx);
    syncPolicyFields(ctx);
    actions.setModalState(els.modalPolicy, true, els.policyMode, opener);
  }

  async function loadMe(ctx) {
    const { state, actions } = ctx;
    state.meLoading = true;
    try {
      const data = await actions.fetchJson('/me');
      if (data && typeof data === 'object' && typeof data.role === 'string') {
        state.me = data;
        state.meError = '';
      } else {
        state.me = null;
        state.meError = 'Could not load account permissions.';
      }
    } catch (err) {
      if (err && err.status === 401) {
        state.unauth = true;
        state.me = null;
        state.meError = '';
      } else {
        state.me = null;
        state.meError = err && err.message ? err.message : 'Could not load account permissions.';
      }
    } finally {
      state.meLoading = false;
    }
  }

  async function loadPolicyAdmins(ctx) {
    const { state, actions } = ctx;
    try {
      const data = await actions.fetchJson('/users');
      if (data && typeof data === 'object' && Array.isArray(data.users)) {
        state.policyAdmins = data.users
          .filter((u) => u && u.role === 'admin' && u.password && typeof u.user === 'string' && u.user)
          .map((u) => u.user);
        state.policyAdminsError = '';
      } else {
        state.policyAdmins = [];
        state.policyAdminsError = 'Could not load admin accounts.';
      }
    } catch (err) {
      if (err && err.status === 401) {
        state.unauth = true;
        state.me = null;
        state.meError = '';
        state.policyAdmins = [];
        state.policyAdminsError = '';
      } else {
        state.policyAdmins = [];
        state.policyAdminsError = err && err.message ? err.message : 'Could not load admin accounts.';
      }
    }
  }

  async function openPolicy(ctx) {
    const { state, actions } = ctx;
    if (state.unauth || state.policyOpening) return;
    const opener = document.activeElement;
    state.policyOpening = true;
    try {
      await loadMe(ctx);
      if (!state.unauth && state.me && state.me.role === 'admin' && state.me.local) {
        await loadPolicyAdmins(ctx);
      } else {
        state.policyAdmins = [];
        state.policyAdminsError = '';
      }
    } finally {
      state.policyOpening = false;
    }
    if (state.unauth) {
      actions.showNotice('Log in to change terminal policy.');
      actions.renderChrome();
      return;
    }
    actions.renderChrome();
    openPolicyModal(ctx, opener);
  }

  function validatePolicyPayload(ctx, payload, isLocalUser) {
    const { els, state, actions } = ctx;
    if (!payload) {
      actions.setErr(els.policyError, 'Select a valid terminal mode.');
      return false;
    }
    if (payload.mode === 'local' && isLocalUser) {
      if (!state.policyAdminsError && state.policyAdmins.length === 0) {
        actions.setErr(els.policyError, 'No eligible admin account with a password is available for local terminals.');
        return false;
      }
      if (state.policyAdmins.length > 1 && !payload.owner) {
        actions.setErr(els.policyError, 'Select an admin owner for local terminals.');
        actions.focusQuiet(els.policyOwner);
        return false;
      }
    }
    if (payload.mode === 'admin-mfa') {
      const mfaBlock = policyMfaBlockReason(state);
      if (mfaBlock) {
        actions.setErr(els.policyError, mfaBlock);
        return false;
      }
      if (!payload.origin) {
        actions.setErr(els.policyError, 'Enter an exact HTTPS origin URL.');
        actions.focusQuiet(els.policyOrigin);
        return false;
      }
      if (!payload.code) {
        actions.setErr(els.policyError, 'Enter a fresh authenticator code.');
        actions.focusQuiet(els.policyCode);
        return false;
      }
    }
    return true;
  }

  async function handlePolicySubmit(ctx, ev) {
    ev.preventDefault();
    const { els, state, actions } = ctx;
    if (!state.me || state.me.role !== 'admin' || state.policySaving) return;
    actions.setErr(els.policyError, '');
    const isLocalUser = Boolean(state.me && state.me.local);
    const mode = els.policyMode.value;
    const owner = (isLocalUser && mode === 'local' && state.policyAdmins.length > 1)
      ? els.policyOwner.value
      : '';
    const payload = buildPolicyPayload(mode, els.policyOrigin.value, els.policyCode.value, owner);
    if (!validatePolicyPayload(ctx, payload, isLocalUser)) return;
    state.policySaving = true;
    els.policySubmit.disabled = true;
    let res;
    try {
      try {
        res = await actions.postJson('/api/terms/policy', payload);
      } catch (err) {
        actions.setErr(els.policyError, err && err.message ? err.message : 'Could not update terminal policy.');
        return;
      }
      els.policyCode.value = '';
      if (res && res.revoked) actions.resetUnlockedState();
      await actions.loadTerms();
      actions.setModalState(els.modalPolicy, false);
    } finally {
      state.policySaving = false;
      const mfaBlock = els.policyMode.value === 'admin-mfa' ? policyMfaBlockReason(state) : '';
      els.policySubmit.disabled = Boolean(mfaBlock);
    }
  }

  function populateTakeoverCliOptions(ctx) {
    const sel = ctx.els.takeoverCli;
    sel.textContent = '';
    for (const item of window.DASH_TERM_UI.CLI_OPTIONS) {
      if (item.value === 'shell-local') continue;
      const opt = document.createElement('option');
      opt.value = item.value;
      opt.textContent = item.label;
      sel.appendChild(opt);
    }
  }

  function openTakeoverModal(ctx, fm) {
    const { els, state, actions } = ctx;
    if (!fm || !fm.repo) return;
    if (!els.takeoverCli.options.length) populateTakeoverCliOptions(ctx);
    state.takeoverRepo = fm.repo;
    const label = fm.group && Array.isArray(fm.projects) ? fm.projects.join(', ') : fm.repo;
    actions.setText(els.takeoverTitle, `Take over ${label} Foreman?`);
    actions.setErr(els.takeoverError, '');
    els.takeoverSubmit.disabled = false;
    actions.setModalState(els.modalTakeover, true, els.takeoverCli);
  }

  function markForemanManaged(state, session) {
    for (const fm of state.foremen) {
      if (!fm) continue;
      const match = fm.repo === session.repo || (Array.isArray(fm.projects) && fm.projects.includes(session.repo));
      if (!match) continue;
      fm.managed = true;
      fm.external = false;
      fm.sessionId = session.id;
    }
  }

  async function handleTakeoverSubmit(ctx, ev) {
    ev.preventDefault();
    const { els, state, actions } = ctx;
    const repo = state.takeoverRepo;
    if (!repo) return;
    actions.setErr(els.takeoverError, '');
    const cli = els.takeoverCli.value;
    els.takeoverSubmit.disabled = true;
    let session;
    try {
      session = await actions.postJson('/api/terms', { kind: 'foreman', repo, cli, takeover: true });
    } catch (err) {
      actions.setErr(els.takeoverError, err && err.message ? err.message : 'Could not take over Foreman.');
      els.takeoverSubmit.disabled = false;
      return;
    }
    els.takeoverSubmit.disabled = false;
    if (!session || !session.id) {
      actions.setErr(els.takeoverError, 'Server returned no terminal session.');
      return;
    }
    if (!state.sessions.some((s) => s.id === session.id)) state.sessions.push(session);
    markForemanManaged(state, session);
    actions.setModalState(els.modalTakeover, false);
    await actions.activateSession(session.id);
  }

  async function runResearchSetup(ctx, captured) {
    const done = beginStart(ctx, 'lane-research', captured.repo);
    const ok = await researchSetupMod().runResearchSetup(ctx, captured, (isOk, isDirty) => {
      syncCliOptions(ctx);
      if (isOk || isDirty) updateCliNote(ctx);
    });
    done();
    return ok;
  }

  function handleSessionChange(ctx) {
    const { els, state, actions } = ctx;
    state.researchSetupError = false;
    state.researchSetupDirty = null;
    actions.setErr(els.newError, '');
    state.newKind = resolveOpenSessionKind(els.newSession.value);
    syncCliOptions(ctx);
    updateCliNote(ctx);
  }

  function wireNewModalEvents(ctx) {
    const { els, state, actions } = ctx;
    const clearDirty = () => { state.researchSetupDirty = null; };
    if (els.newCancel) els.newCancel.addEventListener('click', clearDirty);
    if (els.newClose) els.newClose.addEventListener('click', clearDirty);
    els.newProject.addEventListener('change', () => {
      state.researchSetupError = false;
      state.researchSetupDirty = null;
      actions.setErr(els.newError, '');
      syncCliOptions(ctx);
      updateCliNote(ctx);
    });
    els.newSession.addEventListener('change', () => handleSessionChange(ctx));
    els.newCli.addEventListener('change', () => {
      syncModeField(ctx);
      syncModelField(ctx);
      updateCliNote(ctx);
    });
    els.newWhere.addEventListener('change', () => {
      syncModeField(ctx);
      syncModelField(ctx);
      updateCliNote(ctx);
    });
    els.newModel.addEventListener('change', () => {
      syncModelNote(ctx);
      syncEffortField(ctx);
      syncNewSubmit(ctx);
    });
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
      openTakeoverModal: (fm) => openTakeoverModal(ctx, fm),
      handleTakeoverSubmit: (ev) => handleTakeoverSubmit(ctx, ev),
      loadMe: () => loadMe(ctx),
      openPolicy: () => openPolicy(ctx),
      openPolicyModal: () => openPolicyModal(ctx),
      syncPolicyFields: () => syncPolicyFields(ctx),
      handlePolicySubmit: (ev) => handlePolicySubmit(ctx, ev),
      syncCliOptions: () => syncCliOptions(ctx),
      syncNewSubmit: () => syncNewSubmit(ctx),
      updateCliNote: () => updateCliNote(ctx),
      wireNewModalEvents: () => wireNewModalEvents(ctx),
      isResearchSetupEligible: (repo) => isResearchSetupEligible(ctx.state, repo),
      beginStart: (kind, repo) => beginStart(ctx, kind, repo),
      runResearchSetup: (captured) => runResearchSetup(ctx, captured),
    };
  }

  window.DASH_TERM_MODALS = Object.freeze({
    collectPolicyEls,
    collectTakeoverEls,
    buildPolicyPayload,
    createTermModals,
    buildNewPayload,
    buildResearchSetupPayload,
    researchDirtySummary,
    isValidAgentCli,
    supportsYoloMode,
    markForemanManaged,
    choiceSummaryFor,
    isResearchSetupEligible,
    policyMfaBlockReason,
    researchSetupForRepo,
    researchCliForRepo,
    researchModelForRepo,
    shellTargetPolicy,
  });
})();
