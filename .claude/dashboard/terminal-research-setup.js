// SPDX-License-Identifier: Apache-2.0
// Helpers for /terminal's New terminal modal. Research lane setup: pure eligibility/summary/note
// rules and streaming POST /api/terms/research/setup runner. Remote build host: the project copy a
// start makes first, and the model list of the Board's machine with why it could not be read.
(() => {
  'use strict';

  const COPYING_NOTE = 'Copying the project to this machine…';
  const READING_NOTE = 'Reading the models of the CLIs on this machine…';

  // The fields GET /api/terms and POST /api/terms/models give only with a remote build host.
  function parseRemoteFields(data) {
    const faults = data.modelFaults;
    return {
      remoteBuildHost: data.remoteBuildHost === true,
      copyRepos: Array.isArray(data.copyRepos) ? data.copyRepos : [],
      modelFaults: faults && typeof faults === 'object' ? faults : {},
    };
  }

  // foreman: the Foreman row of repo. A group's Foreman runs in the checkout of the group's first project.
  function needsCopy(state, kind, repo, foreman) {
    if (kind === 'shell' || !Array.isArray(state.copyRepos)) return false;
    const isLane = kind === 'lane-fast' || kind === 'lane-research';
    return state.copyRepos.includes(!isLane && foreman ? foreman.repo : repo);
  }

  // The choice the user sees stays in the menu when a new list drops it: Start then sends it, and the server refuses
  // it by name. It is never replaced with CLI default or another model.
  function keepChoice(state, list, sameContext, prev) {
    return state.remoteBuildHost && sameContext && prev && !list.includes(prev) ? [...list, prev] : list;
  }

  // With the build host silent and no saved address, the server refuses a Foreman's start and names the checkout that is
  // here. The next start sends that checkout back: the user confirms it with the button's new name. state.newConfirm is
  // {repo, checkout}, and null when the dialog opens, its project or session changes, or the server refuses for another
  // reason.
  function startLabel(state, repo) {
    return !state.newKind && state.newConfirm?.repo === repo ? 'Start in this checkout' : 'Start terminal';
  }

  function confirmFields(state, payload) {
    const ask = state.newConfirm;
    return payload.kind === 'foreman' && ask?.repo === payload.repo ? { confirmedCheckout: ask.checkout } : {};
  }

  function startFailed(ctx, err, repo) {
    const { els, state, actions } = ctx;
    const reason = err?.message || 'Could not start terminal.';
    state.newConfirm = err?.confirmCheckout ? { repo, checkout: err.confirmCheckout } : null;
    els.newSubmit.textContent = startLabel(state, els.newProject.value);
    actions.setErr(els.newError, reason);
    if (state.openModal !== els.modalNew) actions.showNotice(reason);
  }

  function modelFault(state, cli) {
    const faults = state.modelFaults || {};
    return Object.prototype.hasOwnProperty.call(faults, cli) ? faults[cli] : '';
  }

  // Research lane selects a model of its own. It has CLI default only where the Board could not read the CLI's models:
  // there are none, or the menu has those of an earlier read.
  function offersDefault(state, cli, isResearch, hasModels) {
    return !isResearch || Boolean(state.remoteBuildHost && (!hasModels || modelFault(state, cli)));
  }

  // dropped: the chosen model when the list no longer has it, else ''.
  function modelNote(state, cli, hasModels, dropped) {
    const fault = modelFault(state, cli);
    if (dropped) {
      const gone = `${dropped} is not in the new model list. Select another model.`;
      return fault ? `${fault}. ${gone}` : gone;
    }
    if (fault) return hasModels ? `${fault}. The menu has the models of the last good read.` : fault;
    return state.modelsLoading && !hasModels ? READING_NOTE : '';
  }

  // New terminal opened: the server reads the CLIs again when its list is old. onChange redraws the dialog.
  async function refreshModels(ctx, onChange) {
    const { state, actions } = ctx;
    if (!state.remoteBuildHost) return;
    const seq = (state.modelsSeq || 0) + 1;
    state.modelsSeq = seq;
    state.modelsLoading = true;
    onChange();
    let data = null;
    let fault = '';
    try {
      data = await actions.postJson('/api/terms/models', {});
    } catch (err) {
      fault = err && err.message ? err.message : 'The models could not be read';
    }
    if (seq !== state.modelsSeq) return;
    state.modelsLoading = false;
    if (!state.unlocked || state.unloading) return;
    if (data) {
      const { models, efforts, researchSetup } = data;
      Object.assign(state, { models, efforts, researchSetup }, parseRemoteFields(data));
    } else {
      state.modelFaults = Object.fromEntries(window.DASH_TERM_UI.CLI_OPTIONS.map((item) => [item.value, fault]));
    }
    onChange();
  }

  function researchSetupForRepo(state, repo) {
    const map = state && state.researchSetup;
    if (!repo || !map || typeof map !== 'object' || !Object.prototype.hasOwnProperty.call(map, repo)) return null;
    const entry = map[repo];
    return (entry && typeof entry === 'object' && typeof entry.status === 'string') ? entry : null;
  }

  // copy: setup copies the project to this machine first.
  function canSetUp(setup) {
    return Boolean(setup && (setup.status === 'setup' || setup.copy === true));
  }

  function isResearchSetupEligible(state, repo, configured) {
    return !configured && canSetUp(researchSetupForRepo(state, repo));
  }

  function buildResearchSetupPayload(repo, cli, model, effort, newFolder) {
    const payload = { repo, cli, model };
    if (typeof effort === 'string' && effort) payload.effort = effort;
    if (newFolder) payload.newFolder = true;
    return payload;
  }

  function researchDirtySummary(dirty, hasError) {
    if (!dirty || typeof dirty !== 'object') return null;
    const branch = typeof dirty.branch === 'string' && dirty.branch ? dirty.branch : 'unknown';
    const count = Number.isInteger(dirty.changedFiles) && dirty.changedFiles > 0 ? dirty.changedFiles : 0;
    const filesLabel = count === 1 ? '1 changed file' : `${count} changed files`;
    const folder = typeof dirty.folder === 'string' && dirty.folder ? dirty.folder : 'The registered folder';
    const action = hasError ? 'Try again' : 'Use a new folder';
    return {
      title: 'Registered folder has changes',
      desc: `${folder} is on branch ${branch} with ${filesLabel}. Choose ${action} to leave it untouched and register a new folder, or Cancel.`,
    };
  }

  function researchSetupSummary(setup, repo, dirty) {
    if (dirty && typeof dirty === 'object') {
      const folder = typeof dirty.folder === 'string' && dirty.folder ? dirty.folder : 'the registered folder';
      return {
        title: 'Choose a new Research lane folder',
        desc: `Leaves ${folder} untouched, registers a new folder beside ${repo}, and saves your choice on this machine. Commits nothing to ${repo}.`,
      };
    }
    if (!setup) {
      return {
        title: 'Research lane · Not configured',
        desc: `Set lanes.research in .conveyor/project.json for ${repo}.`,
      };
    }
    if (canSetUp(setup)) {
      const desc = setup.registered
        ? `Uses ${setup.folder} and saves your choice on this machine. Commits nothing to ${repo}.`
        : `Creates ${setup.folder} and saves your choice on this machine. Commits nothing to ${repo}.`;
      return { title: 'Set up Research lane', desc: setup.copy ? `Copies ${repo} to this machine first. ${desc}` : desc };
    }
    if (setup.status === 'no-checkout') {
      return {
        title: 'Research lane · No local checkout',
        desc: setup.error || `${repo} has no main checkout on this machine.`,
      };
    }
    if (setup.status === 'invalid-pack' || setup.status === 'invalid-host') {
      return {
        title: 'Research lane · Invalid setting',
        desc: setup.error || `lanes.research for ${repo} is invalid.`,
      };
    }
    return {
      title: 'Research lane · Not configured',
      desc: `Set lanes.research in .conveyor/project.json for ${repo}.`,
    };
  }

  function researchSetupNote(setup, repo, activeCli, noModels, dirty, hasError) {
    if (canSetUp(setup)) {
      if (noModels) {
        return `No models are listed for ${activeCli} on this host. Pick another CLI or run conveyor.sh clis to refresh the host CLI list.`;
      }
      if (dirty && typeof dirty === 'object') {
        const action = hasError ? 'Try again' : 'Use a new folder';
        return `${action} leaves the registered folder untouched, runs conveyor.sh lane research create --new-folder, saves your choice locally, and starts the terminal. Commits nothing to ${repo}.`;
      }
      return `Set up and start saves your choice locally, runs conveyor.sh lane research create, and starts the terminal. Commits nothing to ${repo}.`;
    }
    if (setup && setup.error) return setup.error;
    return 'Research lane is not configured in .conveyor/project.json for this project. Set lanes.research and run conveyor.sh lane research create.';
  }

  function setSetupControlsDisabled(els, disabled) {
    for (const el of [els.newProject, els.newSession, els.newCli, els.newWhere, els.newModel, els.newEffort, els.newMode]) {
      if (el) el.disabled = disabled;
    }
  }

  function applySetupLine(ctx, line, acc) {
    if (!line) return;
    let ev;
    try { ev = JSON.parse(line); } catch { return; }
    if (!ev || typeof ev !== 'object') return;
    if (ev.type === 'progress' && typeof ev.line === 'string' && ev.line) {
      ctx.actions.setText(ctx.els.newCliNote, ev.line);
      ctx.els.newCliNote.hidden = false;
    } else if (ev.type === 'dirty' && typeof ev.branch === 'string' && Number.isInteger(ev.changedFiles)) {
      acc.dirty = {
        folder: typeof ev.folder === 'string' ? ev.folder : '',
        branch: ev.branch,
        changedFiles: ev.changedFiles,
        error: typeof ev.error === 'string' ? ev.error : '',
      };
    } else if (ev.type === 'error' && typeof ev.error === 'string') {
      acc.error = ev.error;
    } else if (ev.type === 'done') {
      acc.done = true;
    }
  }

  async function readSetupStream(ctx, res, acc) {
    if (!res.ok) {
      acc.error = ((await res.text().catch(() => '')) || `Request failed (${res.status}).`).trim();
      return;
    }
    if (res.body && typeof res.body.getReader === 'function') {
      const reader = res.body.getReader();
      const dec = new window.TextDecoder();
      let buf = '';
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const lines = buf.split('\n');
        buf = lines.pop() || '';
        for (const line of lines) applySetupLine(ctx, line, acc);
      }
      buf += dec.decode();
      if (buf.trim()) applySetupLine(ctx, buf, acc);
      return;
    }
    for (const line of (await res.text()).split('\n')) applySetupLine(ctx, line, acc);
  }

  async function runResearchSetup(ctx, captured, onFinish) {
    const { els, state, actions } = ctx;
    const prevDirty = (state.researchSetupDirty && state.researchSetupDirty.repo === captured.repo)
      ? state.researchSetupDirty
      : null;
    const useNewFolder = Boolean(prevDirty);
    state.researchSetupRunning = true;
    state.researchSetupError = false;
    state.researchSetupDirty = null;
    if (els.newResearchDirty) els.newResearchDirty.hidden = true;
    actions.setErr(els.newError, '');
    setSetupControlsDisabled(els, true);
    els.newSubmit.disabled = true;
    const acc = { done: false, error: '', dirty: null };
    try {
      const res = await window.fetch('/api/terms/research/setup', {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(buildResearchSetupPayload(
          captured.repo, captured.cli, captured.model, captured.effort, useNewFolder,
        )),
      });
      await readSetupStream(ctx, res, acc);
    } catch (err) {
      acc.error = err && err.message ? err.message : 'Research lane setup failed.';
    }
    state.researchSetupRunning = false;
    if (acc.dirty) {
      state.researchSetupDirty = { repo: captured.repo, ...acc.dirty };
      setSetupControlsDisabled(els, false);
      onFinish(false, true);
      return false;
    }
    if (!acc.done || acc.error) {
      state.researchSetupError = true;
      if (prevDirty) state.researchSetupDirty = prevDirty;
      actions.setErr(els.newError, acc.error || 'Research lane setup did not finish.');
      setSetupControlsDisabled(els, false);
      onFinish(false, false);
      return false;
    }
    state.researchClis[captured.repo] = captured.cli;
    state.researchModels[captured.repo] = captured.model;
    if (state.researchSetup) delete state.researchSetup[captured.repo];
    if (actions.loadTerms) await actions.loadTerms();
    setSetupControlsDisabled(els, false);
    onFinish(true, false);
    return true;
  }

  window.DASH_TERM_RESEARCH_SETUP = Object.freeze({
    COPYING_NOTE,
    parseRemoteFields,
    needsCopy,
    keepChoice,
    startLabel,
    confirmFields,
    startFailed,
    offersDefault,
    modelNote,
    refreshModels,
    researchSetupForRepo,
    canSetUp,
    isResearchSetupEligible,
    buildResearchSetupPayload,
    researchDirtySummary,
    researchSetupSummary,
    researchSetupNote,
    runResearchSetup,
  });
})();
