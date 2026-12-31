// SPDX-License-Identifier: Apache-2.0
// Project wizard page (?tab=rules&view=add-project): add an existing project or create a new project
// on the build machine with its issue tracker through the admin-only /api/projects/* routes.
// Loaded through DASH_PARTS in panels/index.js and wired by panels/rules.js (DASH_APP.use).
// Reuses onbStudio() / onboard-* layout classes from parts/rules-setup.js, tracker form helpers
// from parts/rules-tracker.js, pure state/validation helpers from parts/project-wizard-state.js,
// new-project UI/options helpers from parts/project-wizard-create.js, finish summary UI from
// parts/project-wizard-finish.js, and Review step UI from parts/project-wizard-review.js.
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

  let sh = null;
  let ps = null;
  let login = null;
  let pc = null;
  let folders = null;
  let pf = null;
  let pr = null;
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

  function pwFb(btn, key, running, done) {
    if (!window.ACT_FEEDBACK || !btn) return null;
    btn.dataset.focus = key;
    return window.ACT_FEEDBACK.start({ key, focus: key, btn, repo: '', page: 'Add a project', dest: 'rules', sub: 'add-project', running, done, onDraw: render });
  }
  const pwClear = (...keys) => keys.forEach((k) => window.ACT_FEEDBACK?.clear?.(k));
  function clearInspectFb() {
    if (!window.ACT_FEEDBACK?.isActive?.('pw:inspect')) return;
    pwClear('pw:inspect');
    const nb = rootEl?.querySelector?.('[data-act="pw-next"]');
    if (nb && W.step === 1 && !W.inspecting) { nb.disabled = false; nb.textContent = 'Next'; }
  }

  function invalidateTest(st) {
    testGen += 1;
    st.testing = false;
    st.testResult = null;
    st.testTime = null;
    st.testError = null;
    pwClear(st.fbKey || 'pw:tracker-test');
  }

  function freshTrackerState() {
    const tf = trackerForm();
    const draft = tf ? tf.fromTracker({ type: 'github' }) : { type: 'github', host: 'github.com', repo: '' };
    return {
      loaded: true, loading: false, isAdmin: true, configured: false, saved: null, draft,
      authMethod: 'cli', authRef: '', envVar: 'GH_TOKEN', tokenDraft: '',
      jiraDeploy: 'cloud', authUser: '',
      authRefs: [], activeCards: 0, activeCardIds: [], detected: null, remoteUrl: null,
      testResult: null, testTime: null, testError: null, testing: false, detecting: false,
      saving: false, advOpen: false, armed: false, armTimer: null, template: 'Agile',
      clearTestOnChange: true,
      showTestOk: true,
      fbKey: 'pw:tracker-test',
      onTest: runTestConnection,
      onChange: () => {
        invalidateTest(W.tracker);
        W.needsToken = W.tracker.authMethod === 'token' && !W.tracker.tokenDraft.trim();
        W.fieldErrors.delete('tracker');
        ps.saveDraft(W, W.tracker);
        render();
      },
      onInput: () => {
        login.update(rootEl);
        const hadTest = Boolean(
          W.tracker.testing || W.tracker.testResult || W.tracker.testTime || W.tracker.testError
          || window.ACT_FEEDBACK?.isActive?.(W.tracker.fbKey || 'pw:tracker-test'),
        );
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
    step: 0, maxStep: 0, flow: 'add', target: '', targetDir: '', cloneBase: '', mode: 'folder',
    createName: '', createFolder: '', createFolderTouched: false, folderBase: '',
    starterChoice: '', about: '', templateUrl: '', homeChoice: 'github', homeUrl: '', repoPublic: false,
    trackerHomeSynced: null, lastAutoRepo: '',
    starters: [], createOptions: null, github: null, optionsLoaded: false, optionsLoading: false, optionsError: null,
    githubLoading: false, termChecked: false, termOn: false,
    inspecting: false, inspectResult: null, inspectedTarget: '', commandsApproved: false,
    projectName: '', qAnswers: {}, projectAdvOpen: false, tracker: null, needsToken: false,
    starting: false, startError: null, jobId: null, job: null, jobError: null, jobNotice: null,
    retrying: false, retryToken: '', fieldErrors: new Map(), draftLoaded: false,
  };

  const currentName = () => (W.flow === 'create' ? W.createName : W.projectName);
  const plannedGithubRepo = () => W.github?.account && W.createName.trim()
    ? `${W.github.account}/${W.createName.trim()}` : '';

  function currentRemoteUrl(st) {
    if (W.flow !== 'create') return W.inspectResult?.remoteUrl || null;
    if (W.homeChoice === 'url') return W.homeUrl.trim() || null;
    if (W.homeChoice !== 'github' || !['linear', 'jira'].includes(st.draft.type)) return null;
    const repo = plannedGithubRepo();
    return repo ? `https://github.com/${repo}.git` : null;
  }

  function ensureTracker() {
    if (!W.tracker) W.tracker = freshTrackerState();
    return W.tracker;
  }

  const apiCall = (url, opts) => trackerForm().apiJson(url, opts);

  function testAuthOnly(st) {
    if (W.flow !== 'create' || W.homeChoice !== 'github' || !st || !st.draft || st.draft.type !== 'github') return false;
    const host = (st.draft.host || '').trim().toLowerCase();
    if (host && host !== 'github.com') return false;
    const repo = (st.draft.repo || '').trim().toLowerCase();
    return !repo || repo === plannedGithubRepo().toLowerCase();
  }

  function trackerTestKey(st, tf) {
    return JSON.stringify({
      tracker: tf.toPackTracker(st.draft),
      auth: tf.buildAuthPayload(st),
      remoteUrl: currentRemoteUrl(st),
      authOnly: testAuthOnly(st),
      jiraDeploy: st.draft.type === 'jira' ? (st.jiraDeploy || 'cloud') : null,
      authUser: st.draft.type === 'jira' ? (st.authUser || '').trim() : null,
    });
  }

  function stopPolling() {
    pollGen += 1;
    if (pollTimer !== null) { window.clearTimeout(pollTimer); pollTimer = null; }
    pollInFlight = false;
  }

  const shouldPollJob = (job) => !job || job.state === 'running' || ps.isPendingRegistration(job) || ps.copyState(job) === 'running';

  function schedulePoll(gen) {
    if (pollTimer !== null) window.clearTimeout(pollTimer);
    pollTimer = window.setTimeout(() => {
      pollTimer = null;
      if (gen !== pollGen || !isWizardView() || !isAdmin() || !W.jobId) return;
      if (!shouldPollJob(W.job)) return;
      pollJob(gen);
    }, POLL_MS);
  }

  function drawJob() {
    const wasDone = rootEl && Boolean(rootEl.querySelector('.onboard-steps li:last-child.onboard-done'));
    if (W.step === 5 && isWizardView() && isAdmin() && rootEl && pf.patchSetup(rootEl)) {
      lastFinishCanOpen = finishCanOpenNow();
      if (ps.setupComplete(W.job) !== wasDone) syncStepNav();
      return;
    }
    render();
  }

  function pollJob(gen = pollGen) {
    if (pollInFlight || !W.jobId || !isAdmin() || !isWizardView()) return;
    pollInFlight = true;
    apiCall(`/api/projects/job?id=${encodeURIComponent(W.jobId)}`, { headers: { Accept: 'application/json' } })
      .then((r) => {
        if (gen !== pollGen) return;
        pollInFlight = false;
        if (!r.ok) {
          if (r.status === 404) W.job = { id: W.jobId, state: 'missing' };
          W.jobError = r.data.error || `Could not read job status (HTTP ${r.status}).`;
          drawJob();
          if (isWizardView() && isAdmin() && shouldPollJob(W.job) && ![401, 403, 404].includes(r.status)) {
            schedulePoll(gen);
          } else {
            stopPolling();
          }
          return;
        }
        W.jobError = null;
        W.job = r.data;
        if (!ps.credentialPending(W.job)) W.retryToken = '';
        drawJob();
        if (shouldPollJob(W.job) && isWizardView()) schedulePoll(gen);
        else stopPolling();
      })
      .catch(() => {
        if (gen !== pollGen) return;
        pollInFlight = false;
        W.jobError = 'Could not reach the Board server for job progress.';
        drawJob();
        if (isWizardView() && isAdmin() && shouldPollJob(W.job)) schedulePoll(gen);
      });
  }

  function startPolling() {
    stopPolling();
    if (!W.jobId || !isAdmin() || !isWizardView()) return;
    pollJob(pollGen);
  }

  function applyExistingRepository(data, targetChanged) {
    const tf = trackerForm();
    const prevCommit = W.inspectResult && W.inspectResult.commit;
    const prevCmds = JSON.stringify(ps.inspectCommands(W.inspectResult));
    const nextCmds = JSON.stringify(ps.inspectCommands(data));
    if (targetChanged || data.commit !== prevCommit || nextCmds !== prevCmds) W.commandsApproved = false;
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
  }

  function finishRepository(data, target) {
    const targetChanged = W.inspectedTarget !== target;
    if (W.flow === 'create') {
      if (!Array.isArray(data.questions)) {
        W.fieldErrors.set(target === 'empty' ? 'starter' : 'templateUrl', 'The Board received no setup questions for this project.');
        render();
        return;
      }
      pc.syncCreateTracker();
      W.inspectResult = { questions: data.questions };
    } else {
      applyExistingRepository(data, targetChanged);
      W.inspectResult = data;
    }
    W.inspectedTarget = target;
    if (targetChanged) W.qAnswers = {};
    ps.questionsOf(data).forEach((q) => {
      if (!q || typeof q.flag !== 'string' || Object.prototype.hasOwnProperty.call(W.qAnswers, q.flag)) return;
      W.qAnswers[q.flag] = Array.isArray(q.detected) ? q.detected.join(', ') : (typeof q.detected === 'string' ? q.detected : '');
    });
    W.step = 2;
    W.maxStep = Math.max(W.maxStep, 2);
    ps.saveDraft(W, ensureTracker());
    render();
    focusFirst();
  }

  const isJobDone = () => Boolean(W.job && W.job.state === 'done');

  function checkTargetFields() {
    const target = W.target.trim();
    if (!target) { W.fieldErrors.set('target', W.mode === 'url' ? 'Enter a repository address.' : 'Choose a folder.'); return false; }
    if (ps.usesTargetDir(W) && !W.targetDir.trim()) {
      W.fieldErrors.set('targetDir', 'Choose where to clone the repository on the build machine.');
      return false;
    }
    return true;
  }

  function runInspect(btn) {
    W.fieldErrors.clear();
    const field = W.flow === 'create' ? 'templateUrl' : 'target';
    if (field === 'templateUrl') W.maxStep = 1;
    if (field === 'target' && !checkTargetFields()) { pwClear('pw:inspect'); render(); return; }
    const target = W[field].trim();
    if (W.inspecting) return;
    const reqGen = ++inspectGen;
    W.inspecting = true;
    const fb = pwFb(btn, 'pw:inspect', 'Checking', 'Checked');
    render();
    apiCall('/api/projects/inspect', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify({ target }),
    }).then((r) => {
      if (reqGen !== inspectGen) return;
      W.inspecting = false;
      if (W[field].trim() !== target) { pwClear('pw:inspect'); render(); return; }
      if (!r.ok) {
        const reason = r.data.error || `Could not inspect repository (HTTP ${r.status}).`;
        W.fieldErrors.set(field, reason);
        fb?.fail({ reason });
        render();
        return;
      }
      if (field === 'templateUrl' && !ps.validateCreateRepo(W, W.fieldErrors)) { pwClear('pw:inspect'); render(); return; }
      fb?.ok({ doneText: 'Checked' });
      finishRepository(r.data, target);
    }).catch(() => {
      if (reqGen !== inspectGen) return;
      W.inspecting = false;
      const reason = 'Could not reach the Board server to inspect this repository.';
      W.fieldErrors.set(field, reason);
      fb?.fail({ reason });
      render();
    });
  }

  function runTestConnection(btn) {
    const tf = trackerForm(), st = ensureTracker();
    if (!tf || st.testing || !isAdmin()) return;
    if (ps.usesAuthPayload(W, st) && ps.loginError(st)) return;
    if (st.draft.type !== 'local' && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      pwClear(st.fbKey || 'pw:tracker-test');
      st.testError = 'Enter your token again to test the connection.';
      st.testResult = null; st.testTime = null;
      render();
      return;
    }
    const reqGen = ++testGen;
    const authOnly = testAuthOnly(st);
    const reqKey = trackerTestKey(st, tf);
    st.testing = true; st.testError = null; st.testResult = null;
    const fb = pwFb(btn, st.fbKey || 'pw:tracker-test', 'Testing', 'Tested');
    render();
    const body = { tracker: tf.toPackTracker(st.draft) };
    const auth = tf.buildAuthPayload(st);
    const remoteUrl = currentRemoteUrl(st);
    if (auth) body.auth = auth;
    if (remoteUrl) body.remoteUrl = remoteUrl;
    if (authOnly) body.authOnly = true;
    apiCall('/api/projects/test', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
    }).then((r) => {
      if (reqGen !== testGen) return;
      st.testing = false;
      if (trackerTestKey(st, tf) !== reqKey) { pwClear(st.fbKey || 'pw:tracker-test'); render(); return; }
      if (!r.ok) {
        const reason = r.data.error || `Connection test failed (HTTP ${r.status}).`;
        st.testError = fb ? null : reason; st.testResult = null;
        fb?.fail({ reason });
      } else {
        st.testResult = r.data; st.testTime = Date.now();
        fb?.ok({ doneText: 'Tested' });
      }
      render();
    }).catch(() => {
      if (reqGen !== testGen) return;
      st.testing = false;
      if (trackerTestKey(st, tf) !== reqKey) { pwClear(st.fbKey || 'pw:tracker-test'); render(); return; }
      const reason = 'Connection test request failed.';
      st.testError = fb ? null : reason;
      fb?.fail({ reason });
      render();
    });
  }

  function runStart(btn) {
    const st = ensureTracker();
    if (W.starting || !isAdmin()) return;
    if (ps.usesAuthPayload(W, st) && ps.loginError(st)) { W.step = 2; render(); return; }
    if (ps.usesAuthPayload(W, st) && st.authMethod === 'token' && !st.tokenDraft.trim()) {
      W.startError = 'Enter your token again before setting up the project.';
      render();
      return;
    }
    W.starting = true; W.startError = null;
    const fb = pwFb(btn, 'pw:start', 'Starting', 'Started');
    render();
    const payload = ps.buildStartPayload(W, st, trackerForm());
    apiCall('/api/projects/start', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(payload),
    }).then((r) => {
      W.starting = false;
      if (!r.ok) {
        const reason = (r.data.error || `Could not start project setup (HTTP ${r.status}).`)
          + (r.data && r.data.runningJobId ? ` Running job: ${r.data.runningJobId}` : '');
        W.startError = fb ? null : reason;
        fb?.fail({ reason });
        render();
        return;
      }
      const id = r.data.id;
      const dir = W.flow === 'create'
        ? W.createFolder.trim()
        : (ps.usesTargetDir(W) && W.targetDir.trim()) || W.target.trim();
      const job = { id, state: r.data.state || 'running', name: currentName().trim(), targetDir: dir, steps: [] };
      st.tokenDraft = '';
      clearState('pw:start');
      W.jobId = id; W.job = job; W.step = 5; W.maxStep = 5;
      // The job does not store the token: this page keeps it for Try again until the job saved the login (pollJob).
      W.retryToken = payload.token || '';
      setUrlJob(id);
      fb?.ok({ doneText: 'Started' });
      render();
      startPolling();
    }).catch(() => {
      W.starting = false;
      const reason = 'Could not reach the Board server to start setup.';
      W.startError = fb ? null : reason;
      fb?.fail({ reason });
      render();
    });
  }

  function runRetry(btn, copy = false) { // copy: the copy to the Board's machine alone, not the job
    if (W.retrying || !W.jobId || !isAdmin()) return;
    W.retrying = true; W.jobError = null; W.jobNotice = null;
    const id = W.jobId;
    const fb = pwFb(btn, copy ? 'pw:copy' : 'pw:retry', 'Retrying', 'Started');
    render();
    const tok = copy ? '' : W.retryToken.trim();
    apiCall(copy ? '/api/projects/copy' : '/api/projects/retry', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(tok ? { id: W.jobId, token: tok } : { id: W.jobId }),
    }).then((r) => {
      W.retrying = false;
      if (W.jobId === id) W.jobNotice = r.data.notice || null;
      if (!r.ok) {
        const reason = r.data.error || `Could not retry job (HTTP ${r.status}).`;
        W.jobError = fb ? null : reason;
        fb?.fail({ reason });
        render();
        return;
      }
      if (W.job && W.jobId === id) Object.assign(copy ? ps.stepByName(W.job, 'board-copy') : W.job, { state: 'running', reason: null });
      fb?.ok({ doneText: 'Started' });
      render();
      startPolling();
    }).catch(() => {
      W.retrying = false;
      const reason = `Could not reach the Board server to ${copy ? 'copy the project' : 'retry this job'}.`;
      W.jobError = fb ? null : reason;
      fb?.fail({ reason });
      render();
    });
  }

  function clearState(keepFb = null) {
    inspectGen += 1; testGen += 1;
    pwClear(...['pw:inspect', 'pw:tracker-test', 'pw:start', 'pw:retry', 'pw:copy'].filter((k) => k !== keepFb));
    draftPos = null;
    stopPolling(); ps.clearDraft();
    Object.assign(W, {
      step: 0, maxStep: 0, flow: 'add', target: '', targetDir: '', cloneBase: '', mode: 'folder',
      createName: '', createFolder: '', createFolderTouched: false, folderBase: '', optionsLoaded: false, copiesHere: null,
      starterChoice: W.starters.length ? W.starters[0] : '', about: '', templateUrl: '',
      homeChoice: 'github', homeUrl: '', repoPublic: false, trackerHomeSynced: null, lastAutoRepo: '',
      inspecting: false, inspectResult: null, inspectedTarget: '', commandsApproved: false,
      projectName: '', qAnswers: {}, projectAdvOpen: false, tracker: freshTrackerState(),
      needsToken: false, starting: false, startError: null,
      jobId: null, job: null, jobError: null, jobNotice: null, retrying: false, retryToken: '',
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
    if (W.step >= 5 && !W.retrying && (isJobDone() || ['failed', 'missing'].includes(W.job?.state))) {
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

  function onNext(btn) {
    if (W.step === 0) {
      W.step = 1; W.maxStep = Math.max(W.maxStep, 1);
      if (W.flow === 'create') pc.loadOptions('init');
      ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    } else if (W.step === 1) {
      if (W.flow === 'create') {
        if (!ps.validateCreateRepo(W, W.fieldErrors)) { render(); return; }
        if (W.starterChoice === 'template') runInspect(btn);
        else finishRepository(W.createOptions, 'empty');
      } else runInspect(btn);
    } else if (W.step === 2) {
      if (!ps.validateTracker(ensureTracker(), W.inspectResult, W.fieldErrors, W, trackerForm())) { render(); return; }
      W.step = 3; W.maxStep = Math.max(W.maxStep, 3); ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    } else if (W.step === 3) {
      if (!ps.validateProject(currentName(), W.qAnswers, W.inspectResult, W.fieldErrors, W)) { render(); return; }
      W.step = 4; W.maxStep = Math.max(W.maxStep, 4); ps.saveDraft(W, ensureTracker()); render(); focusFirst();
    }
  }

  function onBack() {
    if (W.step <= 0 || W.step >= 5 || W.inspecting || W.starting) return;
    pwClear('pw:inspect', 'pw:start');
    W.fieldErrors.clear(); W.startError = null; W.step -= 1;
    ps.saveDraft(W, ensureTracker());
    render();
    focusFirst();
  }

  function goToStep(idx) {
    if (W.step >= 5 || W.inspecting || W.starting || idx > W.maxStep || idx === W.step || idx < 0) return;
    pwClear('pw:inspect', 'pw:start');
    W.fieldErrors.clear(); W.startError = null;
    if (idx > W.step) {
      for (let s = W.step; s < idx; s += 1) {
        if (s === 1 && !canLeaveRepo()) { W.step = 1; render(); return; }
        if (s === 1 && W.flow === 'create') pc.syncCreateTracker();
        if (s === 2 && !ps.validateTracker(ensureTracker(), W.inspectResult, W.fieldErrors, W, trackerForm())) { W.step = 2; render(); return; }
        if (s === 3 && !ps.validateProject(currentName(), W.qAnswers, W.inspectResult, W.fieldErrors, W)) { W.step = 3; render(); return; }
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
    const area = type === 'textarea';
    const inp = area ? hEl('textarea', 'field tracker-input local-issue-textarea') : hEl('input', 'field tracker-input');
    if (!area) inp.type = type;
    inp.value = val; inp.placeholder = placeholder; inp.dataset.act = act;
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
      ['create', 'Create a new project', 'Start with an empty project or copy another repository.'],
    ].forEach(([val, label, desc]) => {
      grid.append(pc.choiceCard(label, desc, `pw-flow-${val}`, W.flow === val, () => {
        if (W.flow === val) return;
        testGen += 1;
        pwClear('pw:inspect', 'pw:tracker-test', 'pw:start');
        W.flow = val;
        W.trackerHomeSynced = null;
        W.lastAutoRepo = '';
        W.inspectedTarget = '';
        W.inspectResult = null;
        W.qAnswers = {};
        W.commandsApproved = false;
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
      ? 'Choose Empty project or Copy another repository. Nothing changes until you confirm Review.'
      : 'Add an existing git repository on the build machine to Conveyor with its issue tracker. Nothing changes until you confirm Review.';
    const out = [hEl('h3', 'board-head', 'Start'), grid, hEl('p', 'board-from', note)];
    if (W.flow === 'add') {
      out.push(hEl('p', 'board-from', 'Open issues that already exist start held, so Conveyor builds nothing until you release them.'));
    }
    return out;
  }

  function bodyRepo() {
    return W.flow === 'create' ? pc.bodyCreateRepo() : folders.bodyRepo();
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
      }
      grid.append(card);
    });
    const authBlock = login.controls(tf, st);
    out.push(grid, tf.renderConnection(hEl, '', st), errLine('tracker'), authBlock, errLine('token'), tf.renderAdvanced(hEl, '', st), tf.renderTestBox(hEl, '', st));
    return out.filter(Boolean);
  }

  // An answer can show or hide other rows (questionsOf()).
  function answerQuestion(q, v) {
    const shown = () => ps.questionsOf(W.inspectResult, W.qAnswers).length, before = shown();
    W.qAnswers[q.flag] = v;
    W.fieldErrors.delete(`q:${q.flag}`);
    ps.saveDraft(W, ensureTracker());
    if (shown() !== before) render();
  }

  function questionField(q) {
    const val = String(W.qAnswers[q.flag] ?? '');
    if (q.kind === 'choice' && Array.isArray(q.choices) && q.choices.length) {
      const wrap = hEl('div', 'tracker-field tracker-field-full');
      const sel = hEl('select', 'field tracker-input');
      if (!q.detected && !val) { const blank = hEl('option', null, 'Choose…'); blank.value = ''; blank.selected = true; sel.append(blank); }
      q.choices.forEach((c) => { const o = hEl('option', null, c); o.value = c; o.selected = c === val; sel.append(o); });
      sel.dataset.act = `pw-q-${q.flag.replace(/^--/, '')}`;
      sel.addEventListener('change', () => answerQuestion(q, sel.value));
      wrap.append(hEl('label', 'tracker-label', q.text || q.flag), sel);
      const er = errLine(`q:${q.flag}`);
      if (er) wrap.append(er);
      return wrap;
    }
    return textField(q.text || q.flag, val, q.kind === 'list' ? 'Comma-separated values' : '',
      `pw-q-${q.flag.replace(/^--/, '')}`, `q:${q.flag}`, (v) => answerQuestion(q, v));
  }

  function bodyProject() {
    const out = [hEl('h3', 'board-head', 'Project')];
    const mainGrid = hEl('div', 'tracker-form-grid');
    if (W.flow === 'create') {
      mainGrid.append(textField('Project name', W.createName, 'my-project', 'pw-name', 'name', (v) => {
        W.createName = v;
        W.createFolder = ps.proposeCreateFolder(v, W.folderBase);
        if (W.createFolder.trim()) W.fieldErrors.delete('createFolder');
        pc.syncCreateTracker();
        W.fieldErrors.delete('name');
        ps.saveDraft(W, ensureTracker());
      }));
      const folderErr = errLine('createFolder');
      if (folderErr) mainGrid.append(folderErr);
    } else {
      mainGrid.append(textField('Project name', W.projectName, 'my-project', 'pw-name', 'name',
        (v) => { W.projectName = v; W.fieldErrors.delete('name'); ps.saveDraft(W, ensureTracker()); }));
    }
    const qs = ps.questionsOf(W.inspectResult, W.qAnswers);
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

  const bodyReview = () => pr.bodyReview();
  const bodySetup = () => pf.bodySetup();

  function stepMeta(i) {
    const done = (i < W.maxStep && i !== W.step) || (W.step === 5 && ps.setupComplete(W.job));
    const canClick = W.step < 5 && !W.inspecting && !W.starting && i <= W.maxStep && i !== W.step;
    return { done, canClick, label: done ? STEPS[i][1] : `${i + 1}. ${STEPS[i][1]}` };
  }

  function syncStepNav() {
    if (!rootEl) return;
    pf.keepSelection(rootEl, () => rootEl.querySelectorAll('.onboard-step').forEach((b, i) => {
      const { done, canClick, label } = stepMeta(i);
      b.disabled = !canClick;
      if (b.textContent !== label) b.textContent = label;
      if (b.parentElement) b.parentElement.className = done ? 'onboard-done' : '';
    }));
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
      bar.value = W.step + 1;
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
      W.jobId = urlJob; W.step = 5; W.maxStep = 5; W.job = null; W.jobError = null; W.jobNotice = null; W.retryToken = '';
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
            step: pos.step, maxStep: pos.maxStep, jobId: null, job: null, jobError: null, jobNotice: null, retrying: false, retryToken: '',
          });
          return;
        }
        W.draftLoaded = false;
        if (!ps.loadDraft(W, null, freshTrackerState, trackerForm())) {
          clearState();
        } else {
          Object.assign(W, { jobId: null, job: null, jobError: null, jobNotice: null, retrying: false, retryToken: '' });
        }
        return;
      }
      setUrlJob(W.jobId);
    }
    if (entering && ps.copyState(W.job)) Object.assign(W, { job: null, jobError: null }); // the copy can be out of date
    if (W.step === 5 && W.jobId && ((entering && shouldPollJob(W.job)) || (!W.job && !pollInFlight && !W.jobError))) {
      startPolling();
    }
  }

  function buildFoot() {
    const foot = hEl('div', 'onboard-foot');
    foot.append(hEl('span', 'onboard-count', `Step ${W.step + 1} of ${STEPS.length}`));
    if (W.step >= 5) return foot;
    foot.append(mkBtn('Back', 'btn-quiet', 'pw-back', 'Previous step', onBack, W.step === 0 || W.inspecting || W.starting));
    if (W.flow === 'create' && W.starterChoice === 'empty' && W.step >= 3 && !W.createOptions) return foot;
    if (W.step === 4) {
      const sb = mkBtn('Set up project', 'btn-primary', 'pw-start', 'Start adding this project', () => runStart(sb), W.starting || ps.copyTrust(W).pending);
      sb.dataset.focus = 'pw:start';
      window.ACT_FEEDBACK?.apply?.(sb, 'pw:start');
      foot.append(sb);
    } else {
      const nb = mkBtn('Next', 'btn-primary', 'pw-next', 'Next step', () => onNext(nb), W.inspecting);
      if (W.step === 1 && (W.flow !== 'create' || W.starterChoice === 'template')) { nb.dataset.focus = 'pw:inspect'; window.ACT_FEEDBACK?.apply?.(nb, 'pw:inspect'); }
      foot.append(nb);
    }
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
    const st = ensureTracker();
    if ((W.step === 2 || W.step === 4) && ps.usesAuthPayload(W, st)) login.load(st);
    if (!W.optionsError) pc.loadOptions('init');
    syncJobFromUrl(entering);
    needsRender = false;
    const savedFocus = lastStep === W.step ? captureFocus(el) : null;
    lastStep = W.step;
    lastFinishCanOpen = finishCanOpenNow();
    const body = hEl('div', 'onboard-body');
    const builders = [bodyStart, bodyRepo, bodyTracker, bodyProject, bodyReview, bodySetup];
    if (W.flow === 'create' && W.starterChoice === 'empty' && (W.step === 3 || W.step === 4) && !W.optionsLoaded) {
      const msg = W.optionsError || 'Loading project options…';
      body.append(hEl('p', 'tracker-banner tracker-banner-warn', W.createOptions ? msg + ' Showing the draft questions.' : msg));
    }
    body.append(...builders[W.step]());
    el.replaceChildren(buildStudio(body, buildFoot()));
    login.update(el);
    window.ACT_FEEDBACK?.sync?.(el);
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
    login = window.DASH_APP.use('project-wizard-login').create({ W, ps, apiCall, render, fillText, hEl, mkBtn, currentName });
    folders = window.DASH_APP.use('project-wizard-folders').create({
      W, ps, hEl, mkBtn, textField, errLine, fillText, chipEl, apiCall, hostName, ensureTracker, syncStepNav, render, clearInspectFb,
    });
    pc = window.DASH_APP.use('project-wizard-create').create({
      W, ps, hEl, mkBtn, textField, errLine, fillText, trackerForm, folders,
      apiCall, isAdmin, isWizardView, ensureTracker, invalidateTest, clearInspectFb, hostName,
      syncStepNav, render, lastCtxOf: () => lastCtx,
    });
    pf = window.DASH_APP.use('project-wizard-finish').create({
      W, ps, hEl, mkBtn, chipEl, textField, fillText, trackerForm, resetWizard, runRetry, machineData,
    });
    pr = window.DASH_APP.use('project-wizard-review').create({
      W, ps, pc, hEl, textField, fillText, trackerForm, ensureTracker,
    });
    const api = { redraw: refresh, reset: resetWizard, resetIfJob };
    window.DASH_APP.projectWizard = api;
    window.DASH_APP.overlay({ part: 'rules', draw(_d, ctx) { lastCtx = ctx; refresh(); } });
    return api;
  });
})();
