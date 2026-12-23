// SPDX-License-Identifier: Apache-2.0
// Project wizard page (?tab=rules&view=add-project): add an existing project or create a new project
// on the build machine with its issue tracker through the admin-only /api/projects/* routes.
// Loaded through DASH_PARTS in panels/index.js and wired by panels/rules.js (DASH_APP.use).
// Reuses onbStudio() / onboard-* layout classes from parts/rules-setup.js, tracker form helpers
// from parts/rules-tracker.js, pure state/validation helpers from parts/project-wizard-state.js,
// new-project UI/options helpers from parts/project-wizard-create.js, and finish summary UI from
// parts/project-wizard-finish.js.
(() => {
  'use strict';

  const POLL_MS = 2000;
  const STEPS = [
    ['start', 'Start'],
    ['repo', 'Repository'],
    ['tracker', 'Issue tracker'],
    ['project', 'Project'],
    ['review', 'Review'],
    ['setup', 'Set up'],
  ];
  const STEP_LABELS = {
    check: 'Check repository and tools',
    mkdir: 'Create project folder',
    copy: 'Copy starter files',
    'first-commit': 'Create first commit',
    repository: 'Create repository',
    push: 'Push first commit',
    clone: 'Clone repository',
    credential: 'Save tracker credential',
    setup: 'Configure project',
    preset: 'Apply preset',
    commit: 'Commit Conveyor pack',
    doctor: 'Verify project',
  };

  let sh = null;
  let ps = null;
  let pc = null;
  let pf = null;
  let rootEl = null;
  let lastCtx = null;
  let lastView = false;
  let lastAdmin = false;
  let lastStep = null;
  let lastFinishCanOpen = null;
  let pollTimer = null;
  let pollInFlight = false;
  let pollGen = 0;
  let inspectGen = 0;
  let testGen = 0;
  let draftPos = null;
  let needsRender = false;

  const trackerForm = () => (sh && sh.trackerForm ? sh.trackerForm : null);
  const isAdmin = () => Boolean(window.DASH_APP && window.DASH_APP.update && window.DASH_APP.update.isAdmin());
  const fillText = (el, txt) => (window.DASH_APP && window.DASH_APP.text
    ? window.DASH_APP.text.fill(el, txt, null, new Set(), 'notes')
    : ((el.textContent = txt), el));

  function hEl(tag, cls, text) {
    if (lastCtx && typeof lastCtx.h === 'function') return lastCtx.h(tag, cls, text);
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function chipEl(label, tone) {
    if (lastCtx && typeof lastCtx.chip === 'function') return lastCtx.chip(label, tone);
    if (window.DASH_APP && typeof window.DASH_APP.chip === 'function') return window.DASH_APP.chip(label, tone);
    return hEl('span', `chip chip-${tone || 'quiet'}`, label);
  }

  function mkBtn(label, cls, act, title, onClick, disabled) {
    const b = hEl('button', `btn ${cls || ''}`.trim(), label);
    b.type = 'button';
    if (act) b.dataset.act = act;
    if (title) b.title = title;
    if (disabled) b.disabled = true;
    if (onClick) b.addEventListener('click', onClick);
    return b;
  }

  function machineData() {
    return window.DASH_APP && typeof window.DASH_APP.partData === 'function' ? window.DASH_APP.partData('machine') : null;
  }

  function hostName() {
    const mp = machineData();
    if (mp && typeof mp.host === 'string' && mp.host) return mp.host;
    return lastCtx && typeof lastCtx.machine === 'string' && lastCtx.machine ? lastCtx.machine : 'this build machine';
  }

  function finishCanOpenNow() {
    if (W.step !== 5 || !ps || !ps.showFinishPage(W.job)) return null;
    return ps.canOpenFinishLinks(W.job, W.job && W.job.name, machineData());
  }

  function paramOf(name) {
    try { return new URL(window.location.href).searchParams.get(name); } catch { return null; }
  }

  function setUrlJob(id) {
    try {
      const u = new URL(window.location.href);
      if (id) u.searchParams.set('job', id);
      else u.searchParams.delete('job');
      window.history.replaceState(window.history.state, '', u.toString());
    } catch { /* ignore history errors in restricted contexts */ }
  }

  const isWizardView = () => Boolean(window.DASH_APP && window.DASH_APP.tab === 'rules' && paramOf('view') === 'add-project');

  function invalidateTest(st) {
    testGen += 1;
    st.testing = false;
    st.testResult = null;
    st.testTime = null;
    st.testError = null;
  }

  function freshTrackerState() {
    const tf = trackerForm();
    const draft = tf ? tf.fromTracker({ type: 'github' }) : { type: 'github', host: 'github.com', repo: '' };
    return {
      loaded: true, loading: false, isAdmin: true, configured: false, saved: null, draft,
      authMethod: 'cli', authRef: '', envVar: 'GH_TOKEN', tokenDraft: '',
      authRefs: [], activeCards: 0, activeCardIds: [], detected: null, remoteUrl: null,
      testResult: null, testTime: null, testError: null, testing: false, detecting: false,
      saving: false, advOpen: false, armed: false, armTimer: null, template: 'Agile',
      clearTestOnChange: true,
      showTestOk: true,
      onTest: runTestConnection,
      onChange: () => {
        invalidateTest(W.tracker);
        W.needsToken = W.tracker.authMethod === 'token' && !W.tracker.tokenDraft.trim();
        W.fieldErrors.delete('tracker');
        ps.saveDraft(W, W.tracker);
        render();
      },
      onInput: () => {
        const hadTest = Boolean(W.tracker.testing || W.tracker.testResult || W.tracker.testTime || W.tracker.testError);
        invalidateTest(W.tracker);
        W.needsToken = W.tracker.authMethod === 'token' && !W.tracker.tokenDraft.trim();
        W.fieldErrors.delete('tracker');
        ps.saveDraft(W, W.tracker);
        if (hadTest) updateTestBox();
      },
      chip: (label, tone) => chipEl(label, tone),
    };
  }

  const W = {
    step: 0, maxStep: 0, flow: 'add', target: '', targetDir: '', mode: 'folder',
    createName: '', createFolder: '', createFolderTouched: false, folderBase: '',
    starterChoice: '', templateUrl: '', homeChoice: 'github', homeUrl: '', repoPublic: false,
    trackerHomeSynced: null, lastAutoRepo: '',
    starters: [], github: null, optionsLoaded: false, optionsLoading: false, optionsError: null,
    githubLoading: false, termChecked: false, termOn: false,
    inspecting: false, inspectResult: null, inspectedTarget: '',
    projectName: '', qAnswers: {}, projectAdvOpen: false, tracker: null, needsToken: false,
    starting: false, startError: null, jobId: null, job: null, jobError: null,
    retrying: false, retryToken: '', fieldErrors: new Map(), draftLoaded: false,
  };

  const currentInspect = () => (W.flow === 'create' ? null : W.inspectResult);
  const currentName = () => (W.flow === 'create' ? W.createName : W.projectName);
  const currentRemoteUrl = () => (W.flow === 'create'
    ? (W.homeChoice === 'url' && W.homeUrl.trim() ? W.homeUrl.trim() : null)
    : (W.inspectResult && W.inspectResult.remoteUrl ? W.inspectResult.remoteUrl : null));

  function ensureTracker() {
    if (!W.tracker) W.tracker = freshTrackerState();
    return W.tracker;
  }

  const apiCall = (url, opts) => trackerForm().apiJson(url, opts);

  function isPlannedGithubRepo(st) {
    if (W.flow !== 'create' || W.homeChoice !== 'github' || !st || !st.draft || st.draft.type !== 'github') return false;
    const host = (st.draft.host || '').trim().toLowerCase();
    if (host && host !== 'github.com') return false;
    const repo = (st.draft.repo || '').trim().toLowerCase();
    const planned = W.github && W.github.account && W.createName.trim()
      ? `${W.github.account}/${W.createName.trim()}`.toLowerCase()
      : '';
    return !repo || (Boolean(planned) && repo === planned);
  }

  const testAuthOnly = (st) => isPlannedGithubRepo(st) && st.authMethod === 'cli';

  function trackerTestKey(st, tf) {
    return JSON.stringify({
      tracker: tf.toPackTracker(st.draft),
      auth: tf.buildAuthPayload(st),
      remoteUrl: currentRemoteUrl(),
      authOnly: testAuthOnly(st),
    });
  }

  function stopPolling() {
    pollGen += 1;
    if (pollTimer !== null) { window.clearTimeout(pollTimer); pollTimer = null; }
    pollInFlight = false;
  }

  const shouldPollJob = (job) => !job || job.state === 'running' || ps.isPendingRegistration(job);

  function schedulePoll(gen) {
    if (pollTimer !== null) window.clearTimeout(pollTimer);
    pollTimer = window.setTimeout(() => {
      pollTimer = null;
      if (gen !== pollGen || !isWizardView() || !isAdmin() || !W.jobId) return;
      if (!shouldPollJob(W.job)) return;
      pollJob(gen);
    }, POLL_MS);
  }

  function pollJob(gen = pollGen) {
    if (pollInFlight || !W.jobId || !isAdmin() || !isWizardView()) return;
    pollInFlight = true;
    apiCall(`/api/projects/job?id=${encodeURIComponent(W.jobId)}`, { headers: { Accept: 'application/json' } })
      .then((r) => {
        if (gen !== pollGen) return;
        pollInFlight = false;
        if (!r.ok) {
          W.jobError = r.data.error || `Could not read job status (HTTP ${r.status}).`;
          render();
          if (isWizardView() && isAdmin() && shouldPollJob(W.job) && ![401, 403, 404].includes(r.status)) {
            schedulePoll(gen);
          } else {
            stopPolling();
          }
          return;
        }
        W.jobError = null;
        W.job = r.data;
        render();
        if (shouldPollJob(W.job) && isWizardView()) schedulePoll(gen);
        else stopPolling();
      })
      .catch(() => {
        if (gen !== pollGen) return;
        pollInFlight = false;
        W.jobError = 'Could not reach the Board server for job progress.';
        render();
        if (isWizardView() && isAdmin() && shouldPollJob(W.job)) schedulePoll(gen);
      });
  }

  function startPolling() {
    stopPolling();
    if (!W.jobId || !isAdmin() || !isWizardView()) return;
    pollJob(pollGen);
  }

  function applyInspectResult(data, target) {
    const tf = trackerForm();
    const targetChanged = W.inspectedTarget !== target;
    W.inspectResult = data;
    W.inspectedTarget = target;
    if (targetChanged || !W.projectName) W.projectName = typeof data.name === 'string' ? data.name : '';
    const st = ensureTracker();
    const det = ps.normalizeDetected(data.tracker);
    st.detected = det;
    st.remoteUrl = data.remoteUrl || null;
    if (targetChanged) {
      invalidateTest(st);
      if (tf) {
        const dt = det && det.tracker && det.tracker.type ? det.tracker.type : 'github';
        st.draft = tf.defaultDraftFor(dt, st, W.projectName);
        tf.syncAuthFromSaved(st);
        tf.clearArm(st);
        W.needsToken = st.authMethod === 'token';
      }
    }
    const nextAnswers = targetChanged ? {} : { ...W.qAnswers };
    ps.questionsOf(data).forEach((q) => {
      if (!q || typeof q.flag !== 'string' || Object.prototype.hasOwnProperty.call(nextAnswers, q.flag)) return;
      nextAnswers[q.flag] = Array.isArray(q.detected) ? q.detected.join(', ') : (typeof q.detected === 'string' ? q.detected : '');
    });
    W.qAnswers = nextAnswers;
  }

  const isJobDone = () => Boolean(W.job && W.job.state === 'done');

  function checkTargetFields() {
    const target = W.target.trim();
    if (!target) { W.fieldErrors.set('target', 'Enter a folder path or repository address.'); return false; }
    if (ps.usesTargetDir(W) && !W.targetDir.trim()) {
      W.fieldErrors.set('targetDir', 'Enter the folder on the build machine where the repository will be cloned.');
      return false;
    }
    return true;
  }

  function runInspect() {
    W.fieldErrors.clear();
    if (!checkTargetFields()) { render(); return; }
    const target = W.target.trim();
    if (W.inspecting) return;
    const reqGen = ++inspectGen;
    W.inspecting = true;
    render();
    apiCall('/api/projects/inspect', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify({ target }),
    }).then((r) => {
      if (reqGen !== inspectGen) return;
      W.inspecting = false;
      if (W.target.trim() !== target) { render(); return; }
      if (!r.ok) { W.fieldErrors.set('target', r.data.error || `Could not inspect repository (HTTP ${r.status}).`); render(); return; }
      applyInspectResult(r.data, target);
      W.step = 2; W.maxStep = Math.max(W.maxStep, 2);
      ps.saveDraft(W, ensureTracker());
      render();
      focusFirst();
    }).catch(() => {
      if (reqGen !== inspectGen) return;
      W.inspecting = false;
      W.fieldErrors.set('target', 'Could not reach the Board server to inspect this repository.');
      render();
    });
  }

  function runTestConnection() {
    const tf = trackerForm(), st = ensureTracker();
    if (!tf || st.testing || !isAdmin()) return;
    if (st.draft.type !== 'local' && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      st.testError = 'Enter your token again to test the connection.';
      st.testResult = null; st.testTime = null;
      render();
      return;
    }
    const reqGen = ++testGen;
    const authOnly = testAuthOnly(st);
    const reqKey = trackerTestKey(st, tf);
    st.testing = true; st.testError = null; st.testResult = null;
    render();
    const body = { tracker: tf.toPackTracker(st.draft) };
    const auth = tf.buildAuthPayload(st);
    const remoteUrl = currentRemoteUrl();
    if (auth) body.auth = auth;
    if (remoteUrl) body.remoteUrl = remoteUrl;
    if (authOnly) body.authOnly = true;
    apiCall('/api/projects/test', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
    }).then((r) => {
      if (reqGen !== testGen) return;
      st.testing = false;
      if (trackerTestKey(st, tf) !== reqKey) { render(); return; }
      if (!r.ok) { st.testError = r.data.error || `Connection test failed (HTTP ${r.status}).`; st.testResult = null; }
      else { st.testResult = r.data; st.testTime = new Date().toLocaleTimeString(); }
      render();
    }).catch(() => {
      if (reqGen !== testGen) return;
      st.testing = false;
      if (trackerTestKey(st, tf) !== reqKey) { render(); return; }
      st.testError = 'Connection test request failed.'; render();
    });
  }

  function runStart() {
    const st = ensureTracker();
    if (W.starting || !isAdmin()) return;
    if (ps.usesAuthPayload(W, st) && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      W.startError = 'Enter your token again before setting up the project.';
      render();
      return;
    }
    W.starting = true; W.startError = null;
    render();
    apiCall('/api/projects/start', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(ps.buildStartPayload(W, st, trackerForm())),
    }).then((r) => {
      W.starting = false;
      if (!r.ok) {
        W.startError = r.data.error || `Could not start project setup (HTTP ${r.status}).`;
        if (r.data && r.data.runningJobId) W.startError += ` Running job: ${r.data.runningJobId}`;
        render();
        return;
      }
      const id = r.data.id;
      const dir = W.flow === 'create'
        ? W.createFolder.trim()
        : (ps.usesTargetDir(W) && W.targetDir.trim()) || W.target.trim();
      const job = { id, state: r.data.state || 'running', name: currentName().trim(), targetDir: dir, steps: [] };
      st.tokenDraft = '';
      clearState();
      W.jobId = id; W.job = job; W.step = 5; W.maxStep = 5;
      setUrlJob(id);
      render();
      startPolling();
    }).catch(() => { W.starting = false; W.startError = 'Could not reach the Board server to start setup.'; render(); });
  }

  function runRetry() {
    if (W.retrying || !W.jobId || !isAdmin()) return;
    W.retrying = true; W.jobError = null;
    render();
    const tok = W.retryToken.trim();
    apiCall('/api/projects/retry', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(tok ? { id: W.jobId, token: tok } : { id: W.jobId }),
    }).then((r) => {
      W.retrying = false;
      if (!r.ok) { W.jobError = r.data.error || `Could not retry job (HTTP ${r.status}).`; render(); return; }
      W.retryToken = '';
      if (W.job) W.job.state = 'running';
      render();
      startPolling();
    }).catch(() => { W.retrying = false; W.jobError = 'Could not reach the Board server to retry this job.'; render(); });
  }

  function clearState() {
    inspectGen += 1; testGen += 1;
    draftPos = null;
    stopPolling(); ps.clearDraft();
    Object.assign(W, {
      step: 0, maxStep: 0, flow: 'add', target: '', targetDir: '', mode: 'folder',
      createName: '', createFolder: '', createFolderTouched: false,
      starterChoice: W.starters.length ? W.starters[0] : '', templateUrl: '',
      homeChoice: 'github', homeUrl: '', repoPublic: false, trackerHomeSynced: null, lastAutoRepo: '',
      inspecting: false, inspectResult: null, inspectedTarget: '',
      projectName: '', qAnswers: {}, projectAdvOpen: false, tracker: freshTrackerState(),
      needsToken: false, starting: false, startError: null,
      jobId: null, job: null, jobError: null, retrying: false, retryToken: '',
      fieldErrors: new Map(),
    });
    needsRender = true;
  }

  function resetWizard() {
    clearState();
    setUrlJob(null);
    render();
  }

  function resetIfJob() {
    if (W.step >= 5 && isJobDone()) {
      clearState();
      return true;
    }
    return false;
  }

  function canLeaveRepo() {
    if (W.flow === 'create') return ps.validateCreateRepo(W, W.fieldErrors);
    if (!checkTargetFields()) return false;
    if (!W.inspectResult || W.target.trim() !== W.inspectedTarget) {
      W.fieldErrors.set('target', 'Click Next to check this repository before continuing.');
      return false;
    }
    return true;
  }

  function onNext() {
    if (W.step === 0) {
      W.step = 1; W.maxStep = Math.max(W.maxStep, 1);
      if (W.flow === 'create') pc.loadOptions('init');
      ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    } else if (W.step === 1) {
      if (W.flow === 'create') {
        if (!ps.validateCreateRepo(W, W.fieldErrors)) { render(); return; }
        pc.syncCreateTracker();
        W.step = 2; W.maxStep = Math.max(W.maxStep, 2); ps.saveDraft(W, ensureTracker()); render(); focusFirst();
      } else runInspect();
    } else if (W.step === 2) {
      if (!ps.validateTracker(ensureTracker(), currentInspect(), W.fieldErrors, W, trackerForm())) { render(); return; }
      W.step = 3; W.maxStep = Math.max(W.maxStep, 3); ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    } else if (W.step === 3) {
      if (!ps.validateProject(currentName(), W.qAnswers, currentInspect(), W.fieldErrors, W)) { render(); return; }
      W.step = 4; W.maxStep = Math.max(W.maxStep, 4); ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    }
  }

  function onBack() {
    if (W.step <= 0 || W.step >= 5 || W.inspecting || W.starting) return;
    W.fieldErrors.clear(); W.startError = null; W.step -= 1;
    ps.saveDraft(W, ensureTracker());
    render();
    focusFirst();
  }

  function goToStep(idx) {
    if (W.step >= 5 || W.inspecting || W.starting || idx > W.maxStep || idx === W.step || idx < 0) return;
    W.fieldErrors.clear(); W.startError = null;
    if (idx > W.step) {
      for (let s = W.step; s < idx; s += 1) {
        if (s === 1 && !canLeaveRepo()) { W.step = 1; render(); return; }
        if (s === 1 && W.flow === 'create') pc.syncCreateTracker();
        if (s === 2 && !ps.validateTracker(ensureTracker(), currentInspect(), W.fieldErrors, W, trackerForm())) { W.step = 2; render(); return; }
        if (s === 3 && !ps.validateProject(currentName(), W.qAnswers, currentInspect(), W.fieldErrors, W)) { W.step = 3; render(); return; }
      }
    }
    W.step = idx;
    ps.saveDraft(W, ensureTracker());
    render();
    focusFirst();
  }

  function focusQuiet(target) {
    if (!target) return;
    if (lastCtx && typeof lastCtx.focusQuiet === 'function') lastCtx.focusQuiet(target);
    else if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(target);
  }

  function captureFocus(el) {
    const a = document.activeElement;
    if (!el || !a || !el.contains(a) || !a.dataset || !a.dataset.act) return null;
    const canSel = (a.tagName === 'TEXTAREA' || (a.tagName === 'INPUT' && ['text', 'password', 'search', 'url'].includes(a.type)))
      && typeof a.selectionStart === 'number' && typeof a.selectionEnd === 'number';
    return {
      act: a.dataset.act,
      tag: a.tagName,
      val: canSel ? a.value : null,
      start: canSel ? a.selectionStart : null,
      end: canSel ? a.selectionEnd : null,
    };
  }

  function restoreFocus(el, saved) {
    if (!el || !saved) return;
    const next = Array.from(el.querySelectorAll('[data-act]')).find((n) => n.dataset.act === saved.act);
    if (!next || next.disabled || next.tagName !== saved.tag) return;
    focusQuiet(next);
    if (saved.start !== null && next.value === saved.val && typeof next.setSelectionRange === 'function') {
      next.setSelectionRange(saved.start, saved.end);
    }
  }

  function focusFirst() {
    if (!rootEl) return;
    const first = rootEl.querySelector('.onboard-body button:not([disabled]), .onboard-body input:not([disabled]), .onboard-body select:not([disabled])');
    focusQuiet(first);
  }

  function errLine(key) {
    const msg = W.fieldErrors.get(key);
    if (!msg) return null;
    const el = hEl('p', 'tracker-banner tracker-banner-bad pw-field-err', msg);
    el.setAttribute('role', 'alert');
    return el;
  }

  function updateTestBox() {
    if (!rootEl) return;
    const tf = trackerForm();
    const old = rootEl.querySelector('.tracker-test-box');
    if (old && tf) old.replaceWith(tf.renderTestBox(hEl, '', ensureTracker()));
  }

  function textField(label, val, placeholder, act, errKey, onVal, type = 'text', disabled = false) {
    const wrap = hEl('div', 'tracker-field tracker-field-full');
    const inp = hEl('input', 'field tracker-input');
    inp.type = type; inp.value = val; inp.placeholder = placeholder; inp.dataset.act = act;
    inp.disabled = Boolean(disabled);
    inp.addEventListener('input', () => { onVal(inp.value); });
    wrap.append(hEl('label', 'tracker-label', label), inp);
    const er = errKey ? errLine(errKey) : null;
    if (er) wrap.append(er);
    return wrap;
  }

  function bodyStart() {
    const grid = hEl('div', 'pw-choice-grid');
    grid.setAttribute('role', 'radiogroup');
    grid.setAttribute('aria-label', 'Project setup mode');
    [
      ['add', 'Add an existing project', 'Connect a git repository that already exists.'],
      ['create', 'Create a new project', 'Start from a starter or template repository.'],
    ].forEach(([val, label, desc]) => {
      grid.append(pc.choiceCard(label, desc, `pw-flow-${val}`, W.flow === val, () => {
        if (W.flow === val) return;
        testGen += 1;
        W.flow = val;
        W.trackerHomeSynced = null;
        W.lastAutoRepo = '';
        W.inspectedTarget = '';
        W.inspectResult = null;
        W.tracker = freshTrackerState();
        W.needsToken = false;
        W.fieldErrors.clear();
        W.startError = null;
        W.maxStep = Math.min(W.maxStep, 1);
        if (val === 'create') pc.loadOptions('init');
        ps.saveDraft(W, ensureTracker());
        render();
      }));
    });
    const note = W.flow === 'create'
      ? 'Create a new project from a starter or template repository. Nothing changes until you confirm Review.'
      : 'Add an existing git repository on the build machine to Conveyor with its issue tracker. Nothing changes until you confirm Review.';
    const out = [hEl('h3', 'board-head', 'Start'), grid, hEl('p', 'board-from', note)];
    if (W.flow === 'add') {
      out.push(hEl('p', 'board-from', 'Open issues that already exist start held, so Conveyor builds nothing until you release them.'));
    }
    return out;
  }

  function bodyRepo() {
    if (W.flow === 'create') return pc.bodyCreateRepo(() => rootEl);
    const seg = hEl('div', 'tracker-seg');
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', 'Repository source');
    [['folder', 'Folder on build machine'], ['url', 'Address to clone']].forEach(([val, label]) => {
      const b = mkBtn(label, 'btn-quiet tracker-seg-btn', `pw-mode-${val}`, label, () => {
        if (W.inspecting) return;
        W.mode = val; W.fieldErrors.delete('targetDir'); ps.saveDraft(W, ensureTracker()); render();
      }, W.inspecting);
      b.setAttribute('aria-pressed', String(W.mode === val));
      seg.append(b);
    });
    const grid = hEl('div', 'tracker-form-grid');
    const isUrl = ps.usesTargetDir(W);
    grid.append(textField(W.mode === 'url' ? 'Repository address (https or ssh)' : 'Folder path on build machine',
      W.target, W.mode === 'url' ? 'https://github.com/owner/repo.git' : '/path/to/repo', 'pw-target', 'target',
      (v) => {
        W.target = v; W.fieldErrors.delete('target');
        if (v.trim() !== W.inspectedTarget) W.maxStep = Math.min(W.maxStep, 1);
        syncStepNav();
        ps.saveDraft(W, ensureTracker());
      }, 'text', W.inspecting));
    if (isUrl) {
      grid.append(textField('Folder to clone into on build machine', W.targetDir, '/path/to/clone', 'pw-target-dir', 'targetDir',
        (v) => { W.targetDir = v; W.fieldErrors.delete('targetDir'); ps.saveDraft(W, ensureTracker()); }, 'text', W.inspecting));
    }
    const out = [hEl('h3', 'board-head', 'Repository'), fillText(hEl('p', 'board-from'), `Choose a folder on \`${hostName()}\` or a repository address to clone onto it.`), seg, grid];
    if (W.inspectResult && W.inspectResult.hasUncommittedChanges) {
      const warn = hEl('div', 'tracker-banner tracker-banner-warn', 'Warning: this folder has changes that are not committed.');
      warn.setAttribute('role', 'status'); out.push(warn);
    }
    if (W.inspecting) out.push(hEl('p', 'tracker-hint', 'Inspecting repository and reading setup questions…'));
    return out;
  }

  function ghTrackerAuthBlock(tf, st) {
    const p = tf.provOf(st.draft.type);
    if (!p.cliLabel) {
      const msg = `${p.name} needs a token or environment variable, which cannot be saved with Create on GitHub. Go back to Repository and choose Use an empty repository.`;
      const note = hEl('div', 'tracker-banner tracker-banner-warn', msg);
      note.setAttribute('role', 'status');
      return note;
    }
    const msg = st.draft.type === 'github'
      ? 'Uses the GitHub CLI login (`conveyor login gh`). Token and environment-variable profiles are not supported here; choose Use an empty repository in Repository to save one.'
      : `Uses the host CLI login (${p.cliLabel}). Token and environment-variable profiles are not supported here; choose Use an empty repository in Repository to save one.`;
    const box = hEl('div', 'pw-section');
    const note = fillText(hEl('div', 'tracker-banner tracker-banner-warn'), msg);
    note.setAttribute('role', 'status');
    box.append(note);
    if (st.authMethod !== 'cli') {
      box.append(mkBtn('Use host CLI login', 'btn-quiet', 'pw-use-cli', 'Switch back to host CLI login', () => {
        st.authMethod = 'cli'; st.tokenDraft = ''; st.authRef = ''; delete st.draft.authRef;
        W.needsToken = false; W.fieldErrors.delete('tracker');
        invalidateTest(st);
        ps.saveDraft(W, st);
        render();
      }));
    }
    return box;
  }

  function bodyTracker() {
    const tf = trackerForm(), st = ensureTracker();
    const out = [hEl('h3', 'board-head', 'Issue tracker')];
    if (!tf) { out.push(hEl('p', 'tracker-hint', 'Issue tracker form is not loaded.')); return out; }
    if (W.flow !== 'create' && W.inspectResult && W.inspectResult.hasUncommittedChanges) {
      out.push(hEl('div', 'tracker-banner tracker-banner-warn', 'Warning: this folder has changes that are not committed.'));
    }
    if (W.needsToken && ps.usesAuthPayload(W, st) && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      const note = hEl('div', 'tracker-banner tracker-banner-warn', 'Enter your token again. The reload did not keep it.');
      note.setAttribute('role', 'status'); out.push(note);
    }
    const localHome = W.flow === 'create' && W.homeChoice === 'local';
    const ghHome = W.flow === 'create' && W.homeChoice === 'github';
    if (localHome) {
      const note = hEl('div', 'tracker-banner tracker-banner-warn', 'Projects kept on this machine only must use the Local Markdown tracker. Go back to Repository and choose Create on GitHub or Use an empty repository to use another tracker.');
      note.setAttribute('role', 'status'); out.push(note);
    }
    const grid = hEl('div', 'tracker-provider-grid');
    grid.setAttribute('role', 'radiogroup'); grid.setAttribute('aria-label', 'Issue tracker provider');
    tf.PROVIDERS.forEach((p) => {
      const card = tf.renderProviderCard(hEl, '', st, p);
      if (localHome && p.id !== 'local') {
        card.disabled = true;
        card.title = 'Not available with Keep on this machine only';
      } else if (ghHome && !p.cliLabel && p.id !== 'local') {
        card.disabled = true;
        card.title = 'Not available with Create on GitHub';
      }
      grid.append(card);
    });
    const authBlock = (ghHome && st.draft.type !== 'local')
      ? ghTrackerAuthBlock(tf, st)
      : tf.authControls(hEl, '', st);
    out.push(grid, tf.renderConnection(hEl, '', st), errLine('tracker'), authBlock, errLine('token'), tf.renderAdvanced(hEl, '', st), tf.renderTestBox(hEl, '', st));
    return out.filter(Boolean);
  }

  function questionField(q) {
    const val = String(W.qAnswers[q.flag] ?? '');
    if (q.kind === 'choice' && Array.isArray(q.choices) && q.choices.length) {
      const wrap = hEl('div', 'tracker-field tracker-field-full');
      const sel = hEl('select', 'field tracker-input');
      if (!q.detected && !val) { const blank = hEl('option', null, 'Choose…'); blank.value = ''; blank.selected = true; sel.append(blank); }
      q.choices.forEach((c) => { const o = hEl('option', null, c); o.value = c; o.selected = c === val; sel.append(o); });
      sel.dataset.act = `pw-q-${q.flag.replace(/^--/, '')}`;
      sel.addEventListener('change', () => { W.qAnswers[q.flag] = sel.value; W.fieldErrors.delete(`q:${q.flag}`); ps.saveDraft(W, ensureTracker()); });
      wrap.append(hEl('label', 'tracker-label', q.text || q.flag), sel);
      const er = errLine(`q:${q.flag}`);
      if (er) wrap.append(er);
      return wrap;
    }
    return textField(q.text || q.flag, val, q.kind === 'list' ? 'Comma-separated values' : '',
      `pw-q-${q.flag.replace(/^--/, '')}`, `q:${q.flag}`,
      (v) => { W.qAnswers[q.flag] = v; W.fieldErrors.delete(`q:${q.flag}`); ps.saveDraft(W, ensureTracker()); });
  }

  function bodyProject() {
    const out = [hEl('h3', 'board-head', 'Project')];
    const mainGrid = hEl('div', 'tracker-form-grid');
    if (W.flow === 'create') {
      mainGrid.append(textField('Project name', W.createName, 'my-project', 'pw-name', 'name', (v) => {
        W.createName = v;
        if (!W.createFolderTouched) W.createFolder = ps.proposeCreateFolder(v, W.folderBase);
        if (W.createFolder.trim()) W.fieldErrors.delete('createFolder');
        pc.syncCreateTracker();
        W.fieldErrors.delete('name');
        ps.saveDraft(W, ensureTracker());
      }));
      out.push(mainGrid);
      const folderErr = errLine('createFolder');
      if (folderErr) out.push(folderErr);
      return out;
    }
    mainGrid.append(textField('Project name', W.projectName, 'my-project', 'pw-name', 'name',
      (v) => { W.projectName = v; W.fieldErrors.delete('name'); ps.saveDraft(W, ensureTracker()); }));
    const qs = ps.questionsOf(W.inspectResult);
    qs.filter((q) => q && !q.safeDefault).forEach((q) => mainGrid.append(questionField(q)));
    out.push(mainGrid);
    const advQs = qs.filter((q) => q && q.safeDefault);
    if (advQs.length) {
      const det = hEl('details', 'tracker-adv');
      det.open = Boolean(W.projectAdvOpen);
      det.addEventListener('toggle', () => { W.projectAdvOpen = det.open; });
      const advBody = hEl('div', 'tracker-adv-body tracker-form-grid');
      advQs.forEach((q) => advBody.append(questionField(q)));
      det.append(hEl('summary', null, 'Advanced'), advBody);
      out.push(det);
    }
    return out;
  }

  function reviewAuthSummary(st) {
    if (st.draft.type === 'local') return 'No account needed.';
    if (W.flow === 'create' && W.homeChoice === 'github' && st.draft.type === 'github') return 'GitHub CLI login (conveyor login gh)';
    if (st.authMethod === 'cli') return 'Host CLI login';
    if (st.authMethod === 'env') return `Environment variable ${st.envVar || ''}`;
    return `Local token store (${st.authRef || st.draft.authRef || 'default'}, 0600 file only)`;
  }

  function bodyReview() {
    const tf = trackerForm(), st = ensureTracker();
    const pack = tf ? tf.toPackTracker(st.draft) : { type: st.draft.type };
    const isCreate = W.flow === 'create';
    const banner = isCreate
      ? 'Nothing has changed yet.'
      : 'Nothing has changed yet. Open issues that already exist will start held.';
    const out = [hEl('h3', 'board-head', 'Review'), hEl('p', 'tracker-banner tracker-banner-ok', banner)];
    if (!isCreate && W.inspectResult && W.inspectResult.hasUncommittedChanges) out.push(hEl('div', 'tracker-banner tracker-banner-warn', 'Warning: this folder has changes that are not committed.'));
    if (W.startError) { const er = hEl('div', 'tracker-banner tracker-banner-bad', W.startError); er.setAttribute('role', 'alert'); out.push(er); }
    if (ps.usesAuthPayload(W, st) && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      const warn = hEl('div', 'tracker-banner tracker-banner-warn', 'Enter your token again before setting up the project. It was not kept across reload.');
      warn.setAttribute('role', 'status');
      const wrap = textField('Token', st.tokenDraft, 'Paste token', 'pw-review-token', null, (v) => { st.tokenDraft = v; W.needsToken = !v.trim(); W.startError = null; }, 'password');
      wrap.prepend(warn); out.push(wrap);
    }
    const list = hEl('dl', 'pw-review-list'), row = (k, v) => list.append(hEl('dt', 'tracker-label', k), hEl('dd', 'board-from', v));
    if (isCreate) {
      pc.appendReviewRows(row);
    } else {
      row('Project name', W.projectName.trim()); row('Repository', W.target.trim());
      if (ps.usesTargetDir(W) && W.targetDir.trim()) row('Target folder', W.targetDir.trim());
    }
    row('Issue tracker', ps.trackerSummary(pack, tf)); row('Authentication', reviewAuthSummary(st));
    if (!isCreate) {
      const args = ps.buildSetupArgs(W.qAnswers, W.inspectResult);
      row('Setup flags', args.length ? args.join(' ') : 'Defaults');
    }
    out.push(list);
    return out;
  }

  function jobStepItem(s) {
    const li = hEl('li', `pw-job-step pw-job-${s.state || 'waiting'}`);
    const tone = s.state === 'done' ? 'ok' : s.state === 'failed' ? 'bad' : s.state === 'running' ? 'info' : 'quiet';
    li.append(chipEl(s.state || 'waiting', tone), ' ', hEl('strong', null, STEP_LABELS[s.name] || s.name));
    if (s.lastLine) li.append(hEl('div', 'tracker-hint ct-mono', s.lastLine));
    if (s.reason) li.append(hEl('div', 'tracker-banner tracker-banner-bad', s.reason));
    return li;
  }

  function bodySetup() {
    const job = W.job, out = [hEl('h3', 'board-head', job && job.state === 'done' ? 'Project added' : 'Set up')];
    if (W.jobError) { const er = hEl('div', 'tracker-banner tracker-banner-bad', W.jobError); er.setAttribute('role', 'alert'); out.push(er); }
    if (!job) { out.push(hEl('p', 'tracker-hint', `Loading job ${W.jobId || ''}…`)); return out; }
    out.push(hEl('p', 'board-from', `Job ${job.id}: ${job.state}`));
    const steps = Array.isArray(job.steps) ? job.steps : [];
    if (steps.length) { const ol = hEl('ol', 'pw-job-steps'); steps.forEach((s) => ol.append(jobStepItem(s))); out.push(ol); }
    if (ps.showFinishPage(job)) {
      out.push(pf.renderFinish(job));
    } else if (job.state === 'failed') {
      const credStep = steps.find((s) => s.name === 'credential');
      if (credStep && credStep.state !== 'done') {
        out.push(textField('Token (optional, only if needed to retry credential step)', W.retryToken, 'Paste token', 'pw-retry-token', null, (v) => { W.retryToken = v; }, 'password'));
      }
      out.push(mkBtn(W.retrying ? 'Retrying…' : 'Try again', 'btn-primary', 'pw-retry', 'Retry from the failed step', runRetry, W.retrying));
    }
    return out;
  }

  function stepMeta(i) {
    const done = (i < W.maxStep && i !== W.step) || (W.step === 5 && isJobDone());
    const canClick = W.step < 5 && !W.inspecting && !W.starting && i <= W.maxStep && i !== W.step;
    return { done, canClick, label: done ? STEPS[i][1] : `${i + 1}. ${STEPS[i][1]}` };
  }

  function syncStepNav() {
    if (!rootEl) return;
    rootEl.querySelectorAll('.onboard-step').forEach((b, i) => {
      const { done, canClick, label } = stepMeta(i);
      b.disabled = !canClick;
      b.textContent = label;
      if (b.parentElement) b.parentElement.className = done ? 'onboard-done' : '';
    });
  }

  function buildStudio(bodyNodes, footNode) {
    const useOnb = sh && typeof sh.onbStudio === 'function' && sh.S && sh.S.ctx;
    const studio = useOnb ? sh.onbStudio(bodyNodes, footNode) : (() => {
      const s = hEl('div', 'onboard-studio'), rail = hEl('nav', 'onboard-rail'), right = hEl('div', 'onboard-work');
      rail.setAttribute('aria-label', 'Setup steps');
      rail.append(hEl('ol', 'onboard-steps'), hEl('progress', 'onboard-bar'));
      right.append(bodyNodes, footNode);
      s.append(rail, right);
      return s;
    })();
    const rail = studio.querySelector('.onboard-rail');
    if (rail) rail.prepend(hEl('h2', 'onboard-title', 'Add a project'));
    const ol = studio.querySelector('.onboard-steps');
    if (ol) {
      ol.replaceChildren(...STEPS.map((_s, i) => {
        const { done, canClick, label } = stepMeta(i);
        const li = hEl('li', done ? 'onboard-done' : null);
        const b = hEl('button', 'onboard-step', label);
        b.type = 'button'; b.dataset.act = `pw-step-${i}`; b.disabled = !canClick;
        if (i === W.step) b.setAttribute('aria-current', 'step');
        b.addEventListener('click', () => goToStep(i));
        li.append(b);
        return li;
      }));
    }
    const bar = studio.querySelector('.onboard-bar');
    if (bar) {
      bar.max = STEPS.length;
      bar.value = W.step === 5 && isJobDone() ? STEPS.length : W.step + 1;
      bar.setAttribute('aria-label', `Step ${W.step + 1} of ${STEPS.length}: ${STEPS[W.step][1]}`);
    }
    return studio;
  }

  function ensureRoot() {
    if (rootEl && rootEl.isConnected) return rootEl;
    const grid = document.getElementById('grid');
    if (!grid) return null;
    rootEl = hEl('section', 'onboard project-wizard');
    rootEl.id = 'project-wizard'; rootEl.setAttribute('aria-label', 'Add a project'); rootEl.hidden = true;
    grid.before(rootEl);
    return rootEl;
  }

  function syncJobFromUrl(entering) {
    const urlJob = paramOf('job');
    if (urlJob && urlJob !== W.jobId) {
      if (W.step < 5 && !W.jobId) draftPos = { step: W.step, maxStep: W.maxStep };
      W.jobId = urlJob; W.step = 5; W.maxStep = 5; W.job = null; W.jobError = null;
      startPolling();
      return;
    }
    if (!urlJob && W.step >= 5) {
      if (!W.jobId || isJobDone()) {
        stopPolling();
        if (draftPos) {
          const pos = draftPos;
          draftPos = null;
          Object.assign(W, {
            step: pos.step, maxStep: pos.maxStep, jobId: null, job: null, jobError: null, retrying: false, retryToken: '',
          });
          return;
        }
        W.draftLoaded = false;
        if (!ps.loadDraft(W, null, freshTrackerState, trackerForm())) {
          clearState();
        } else {
          Object.assign(W, { jobId: null, job: null, jobError: null, retrying: false, retryToken: '' });
        }
        return;
      }
      setUrlJob(W.jobId);
    }
    if (W.step === 5 && W.jobId && ((entering && shouldPollJob(W.job)) || (!W.job && !pollInFlight && !W.jobError))) {
      startPolling();
    }
  }

  function buildFoot() {
    const foot = hEl('div', 'onboard-foot');
    foot.append(hEl('span', 'onboard-count', `Step ${W.step + 1} of ${STEPS.length}`));
    if (W.step >= 5) return foot;
    foot.append(mkBtn('Back', 'btn-quiet', 'pw-back', 'Previous step', onBack, W.step === 0 || W.inspecting || W.starting));
    if (W.step === 4) foot.append(mkBtn(W.starting ? 'Starting…' : 'Set up project', 'btn-primary', 'pw-start', 'Start adding this project', runStart, W.starting));
    else foot.append(mkBtn(W.inspecting ? 'Checking…' : 'Next', 'btn-primary', 'pw-next', 'Next step', onNext, W.inspecting));
    return foot;
  }

  function render() {
    const el = ensureRoot();
    if (!el) return;
    if (!isWizardView()) {
      if (lastView) stopPolling();
      lastView = false; lastAdmin = false; lastStep = null; lastFinishCanOpen = null; el.hidden = true;
      return;
    }
    const admin = isAdmin(), entering = !lastView || !lastAdmin;
    lastView = true; lastAdmin = admin; el.hidden = false;
    if (!admin) {
      stopPolling();
      lastStep = null;
      lastFinishCanOpen = null;
      el.replaceChildren(hEl('h2', 'onboard-title', 'Add a project'), hEl('p', 'board-from', 'An admin is needed to add a project.'));
      return;
    }
    ps.loadDraft(W, paramOf('job'), freshTrackerState, trackerForm());
    if (!W.optionsError) pc.loadOptions('init');
    syncJobFromUrl(entering);
    needsRender = false;
    const savedFocus = lastStep === W.step ? captureFocus(el) : null;
    lastStep = W.step;
    lastFinishCanOpen = finishCanOpenNow();
    const body = hEl('div', 'onboard-body');
    const builders = [bodyStart, bodyRepo, bodyTracker, bodyProject, bodyReview, bodySetup];
    body.append(...builders[W.step]());
    el.replaceChildren(buildStudio(body, buildFoot()));
    restoreFocus(el, savedFocus);
  }

  function refresh() {
    const el = ensureRoot();
    if (!el) return;
    if (!isWizardView()) {
      if (lastView) stopPolling();
      lastView = false; lastAdmin = false; lastFinishCanOpen = null; el.hidden = true;
      return;
    }
    const admin = isAdmin(), entering = !lastView;
    const adminChanged = lastView && admin !== lastAdmin;
    const urlJob = paramOf('job');
    const jobChanged = (urlJob && urlJob !== W.jobId) || (!urlJob && W.step >= 5);
    const finishChanged = finishCanOpenNow() !== lastFinishCanOpen;
    if (entering || adminChanged || jobChanged || finishChanged || needsRender || !el.firstChild) {
      render();
      return;
    }
    el.hidden = false;
  }

  window.DASH_APP.part('project-wizard', (shared) => {
    sh = shared;
    ps = window.DASH_APP.use('project-wizard-state');
    pc = window.DASH_APP.use('project-wizard-create').create({
      W, ps, hEl, mkBtn, textField, errLine, fillText, trackerForm,
      apiCall, isAdmin, isWizardView, ensureTracker, invalidateTest, hostName,
      syncStepNav, render, lastCtxOf: () => lastCtx,
    });
    pf = window.DASH_APP.use('project-wizard-finish').create({
      W, ps, hEl, mkBtn, fillText, trackerForm, resetWizard, runRetry, machineData,
    });
    const api = { redraw: refresh, reset: resetWizard, resetIfJob };
    window.DASH_APP.projectWizard = api;
    window.DASH_APP.overlay({ part: 'rules', draw(_d, ctx) { lastCtx = ctx; refresh(); } });
    return api;
  });
})();
