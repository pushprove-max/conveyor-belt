// SPDX-License-Identifier: Apache-2.0
// Pure state, draft persistence, validation, and request payload helpers for the project wizard
// (parts/project-wizard.js). Loaded right before parts/project-wizard.js via DASH_PARTS in
// panels/index.js. Tokens are never persisted in sessionStorage or included in answers JSON.
(() => {
  'use strict';

  const DRAFT_KEY = 'conveyor-project-wizard-draft';
  const NAME_RE = /^[A-Za-z0-9._-]+$/;

  const intIn = (v, min, max, fallback) => (Number.isInteger(v) && v >= min && v <= max ? v : fallback);
  const strOr = (v, fallback = '') => (typeof v === 'string' ? v : fallback);
  const objOrNull = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);

  function normalizeDetected(raw) {
    if (!raw || typeof raw !== 'object') return null;
    if (raw.tracker && typeof raw.tracker === 'object') return raw;
    const type = raw.provider || raw.type;
    if (!type) return null;
    return { provider: type, host: raw.host, slug: raw.repo || raw.slug, tracker: raw };
  }

  function looksLikeUrl(raw) {
    if (typeof raw !== 'string') return false;
    return raw.includes('://') || (raw.includes('@') && !raw.startsWith('/') && !raw.startsWith('./') && !raw.startsWith('../'));
  }

  const usesTargetDir = (W) => W.mode === 'url' || looksLikeUrl(W.target);

  function safeTrackerDraft(st) {
    return {
      draft: st.draft,
      authMethod: st.authMethod,
      authRef: st.authRef,
      envVar: st.envVar,
      template: st.template,
      advOpen: Boolean(st.advOpen),
    };
  }

  // Persist wizard answers across reloads before Review; NEVER persist tokens.
  function saveDraft(W, st) {
    if (W.step >= 5 || W.jobId) return;
    const payload = {
      step: W.step,
      maxStep: W.maxStep,
      target: W.target,
      targetDir: W.targetDir,
      mode: W.mode,
      inspectResult: W.inspectResult,
      inspectedTarget: W.inspectedTarget,
      projectName: W.projectName,
      qAnswers: W.qAnswers,
      tracker: safeTrackerDraft(st),
      needsToken: st.authMethod === 'token',
    };
    try {
      window.sessionStorage.setItem(DRAFT_KEY, JSON.stringify(payload));
    } catch { /* storage unavailable */ }
  }

  function clearDraft() {
    try { window.sessionStorage.removeItem(DRAFT_KEY); } catch { /* ignore */ }
  }

  function restoreTracker(st, dt, inspectResult, tf) {
    if (dt) {
      if (dt.draft) st.draft = tf ? tf.fromTracker(dt.draft) : dt.draft;
      st.authMethod = dt.authMethod === 'token' || dt.authMethod === 'env' ? dt.authMethod : 'cli';
      st.authRef = strOr(dt.authRef);
      st.envVar = strOr(dt.envVar);
      st.template = strOr(dt.template, 'Agile');
      st.advOpen = Boolean(dt.advOpen);
      st.detected = normalizeDetected(inspectResult && inspectResult.tracker);
      st.remoteUrl = inspectResult && inspectResult.remoteUrl ? inspectResult.remoteUrl : null;
    }
    st.tokenDraft = '';
    return st;
  }

  function loadDraft(W, urlJob, makeTracker, tf) {
    if (W.draftLoaded) return false;
    W.draftLoaded = true;
    if (urlJob) {
      W.jobId = urlJob;
      W.step = 5;
      W.maxStep = 5;
      W.tracker = makeTracker();
      return false;
    }
    let data = null;
    try {
      const raw = window.sessionStorage.getItem(DRAFT_KEY);
      data = raw ? objOrNull(JSON.parse(raw)) : null;
    } catch { /* ignore corrupt draft */ }
    if (!data) return false;
    W.step = intIn(data.step, 0, 4, 0);
    W.maxStep = intIn(data.maxStep, W.step, 4, W.step);
    W.target = strOr(data.target);
    W.targetDir = strOr(data.targetDir);
    W.mode = data.mode === 'url' ? 'url' : 'folder';
    W.inspectResult = objOrNull(data.inspectResult);
    W.inspectedTarget = strOr(data.inspectedTarget);
    if (!W.inspectResult || W.target.trim() !== W.inspectedTarget) {
      W.maxStep = Math.min(W.maxStep, 1);
      W.step = Math.min(W.step, W.maxStep);
    }
    W.projectName = strOr(data.projectName);
    W.qAnswers = objOrNull(data.qAnswers) || {};
    W.tracker = restoreTracker(makeTracker(), objOrNull(data.tracker), W.inspectResult, tf);
    W.needsToken = Boolean(data.needsToken) || W.tracker.authMethod === 'token';
    return true;
  }

  function trackerCoordError(d, hasRemote) {
    const req = {
      github: () => (!(d.repo || '').trim() && !hasRemote ? 'Enter a GitHub repository (owner/repository).' : null),
      gitlab: () => (!(d.repo || '').trim() ? 'Enter a GitLab project path.' : null),
      'azure-devops': () => (!(d.org || '').trim() || !(d.project || '').trim()
        ? 'Enter the Azure DevOps organization and project name.' : null),
      linear: () => (!(d.team || '').trim() ? 'Enter a Linear team key.' : null),
    };
    return req[d.type] ? req[d.type]() : null;
  }

  function validateTracker(st, inspectResult, fieldErrors) {
    fieldErrors.delete('tracker');
    fieldErrors.delete('token');
    const d = st.draft;
    const coordErr = trackerCoordError(d, Boolean(inspectResult && inspectResult.remoteUrl));
    if (coordErr) { fieldErrors.set('tracker', coordErr); return false; }
    if (d.type === 'local') return true;
    if (st.authMethod === 'token' && !st.tokenDraft.trim()) {
      fieldErrors.set('token', 'Enter your token to continue.');
      return false;
    }
    if (st.authMethod === 'env' && !(st.envVar || '').trim()) {
      fieldErrors.set('tracker', 'Enter the environment variable name on the build machine.');
      return false;
    }
    return true;
  }

  function questionsOf(inspectResult) {
    return inspectResult && Array.isArray(inspectResult.questions) ? inspectResult.questions : [];
  }

  function validateProject(projectName, qAnswers, inspectResult, fieldErrors) {
    let ok = true;
    fieldErrors.clear();
    const name = projectName.trim();
    if (!name) {
      fieldErrors.set('name', 'Enter a project name.');
      ok = false;
    } else if (!NAME_RE.test(name) || name === '.' || name === '..') {
      fieldErrors.set('name', 'Project name may only use letters, numbers, dots, underscores, and hyphens.');
      ok = false;
    }
    questionsOf(inspectResult).forEach((q) => {
      if (!q || typeof q.flag !== 'string' || !q.required) return;
      if (!String(qAnswers[q.flag] ?? '').trim()) {
        fieldErrors.set(`q:${q.flag}`, 'This answer is required.');
        ok = false;
      }
    });
    return ok;
  }

  function buildSetupArgs(qAnswers, inspectResult) {
    const args = [];
    questionsOf(inspectResult).forEach((q) => {
      if (!q || typeof q.flag !== 'string') return;
      const raw = String(qAnswers[q.flag] ?? '').trim();
      if (!raw) return;
      if (q.kind === 'list') {
        raw.split(',').map((s) => s.trim()).filter(Boolean).forEach((item) => args.push(q.flag, item));
      } else {
        args.push(q.flag, raw);
      }
    });
    return args;
  }

  function buildStartPayload(W, st, tf) {
    const packTracker = tf ? tf.toPackTracker(st.draft) : { type: st.draft.type };
    const auth = tf && typeof tf.buildAuthPayload === 'function' ? tf.buildAuthPayload(st) : null;
    let authRef = null;
    let token = null;
    if (auth) {
      packTracker.authRef = auth.ref;
      const { token: tok, ...refMeta } = auth;
      authRef = refMeta;
      if (tok) token = tok;
    } else {
      delete packTracker.authRef;
    }
    const dir = usesTargetDir(W) ? W.targetDir.trim() : '';
    const answers = {
      name: W.projectName.trim(),
      ...(dir ? { targetDir: dir } : {}),
      setupArgs: buildSetupArgs(W.qAnswers, W.inspectResult),
      tracker: packTracker,
      ...(authRef ? { authRef } : {}),
    };
    return { kind: 'add', target: W.target.trim(), answers, ...(token ? { token } : {}) };
  }

  window.DASH_APP.part('project-wizard-state', () => ({
    normalizeDetected,
    looksLikeUrl,
    usesTargetDir,
    saveDraft,
    clearDraft,
    loadDraft,
    validateTracker,
    questionsOf,
    validateProject,
    buildSetupArgs,
    buildStartPayload,
  }));
})();
