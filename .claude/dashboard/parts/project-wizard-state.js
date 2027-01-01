// SPDX-License-Identifier: Apache-2.0
// Pure state, draft persistence, validation, and request payload helpers for the project wizard
// (parts/project-wizard.js). DASH_PARTS in panels/index.js loads state before the other wizard parts.
// Tokens are never persisted in sessionStorage or included in answers JSON.
(() => {
  'use strict';

  const DRAFT_KEY = 'conveyor-project-wizard-draft';
  const NAME_RE = /^[A-Za-z0-9._-]+$/;
  const LOGIN_LIMIT = 64;
  const COMMIT_SHA_RE = /^[0-9a-f]{40}([0-9a-f]{24})?$/;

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
  const parentFolder = (path) => path.slice(0, path.lastIndexOf('/')) || '/';
  const childFolder = (base, name) => base.replace(/\/+$/, '') + '/' + name;
  function validFolderList(data) {
    return isAbsPathNoDotDot(data?.path) && typeof data.git === 'boolean'
      && data.parent === (data.path === '/' ? null : parentFolder(data.path))
      && Array.isArray(data.folders) && data.folders.every(f =>
        typeof f?.name === 'string' && f.name && !f.name.includes('/') && f.name !== '.' && f.name !== '..'
        && typeof f.git === 'boolean' && f.hidden === f.name.startsWith('.'));
  }
  function cloneName(address) {
    const name = address.trim().split(/[?#]/)[0].replace(/\/+$/, '').split(/[/:]/).pop().replace(/\.git$/, '');
    return name === '.' || name === '..' ? '' : name;
  }
  const proposeCreateFolder = (name, folderBase) => {
    const clean = strOr(name).trim();
    const base = strOr(folderBase);
    if (!clean || !NAME_RE.test(clean) || clean === '.' || clean === '..') return '';
    if (!base || !isAbsPathNoDotDot(base)) return '';
    return childFolder(base, clean);
  };
  const usesAuthPayload = (W, st) => Boolean(
    st && st.draft && st.draft.type !== 'local'
    && !(W && W.flow === 'create' && W.homeChoice === 'local')
  );
  const hasCtrl = (raw) => {
    for (let i = 0; i < raw.length; i += 1) {
      const c = raw.charCodeAt(i);
      if (c < 32 || c === 127) return true;
    }
    return false;
  };
  const isAbsPathNoDotDot = (raw) => (
    typeof raw === 'string' && raw.startsWith('/') && !raw.split('/').includes('..') && !hasCtrl(raw)
  );

  function safeTrackerDraft(st) {
    return {
      draft: st.draft,
      authMethod: st.authMethod,
      authRef: st.authRef,
      envVar: st.envVar,
      jiraDeploy: st.jiraDeploy === 'server' ? 'server' : 'cloud',
      authUser: strOr(st.authUser),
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
      flow: W.flow === 'create' ? 'create' : 'add',
      target: W.target,
      targetDir: W.targetDir,
      cloneBase: W.cloneBase,
      mode: W.mode,
      createName: W.createName,
      createOptions: W.flow === 'create' ? W.createOptions : null,
      createFolder: W.createFolder,
      createFolderTouched: Boolean(W.createFolderTouched),
      folderBase: strOr(W.folderBase),
      starterChoice: W.starterChoice,
      about: W.about,
      templateUrl: W.templateUrl,
      homeChoice: W.homeChoice,
      homeUrl: W.homeUrl,
      repoPublic: Boolean(W.repoPublic),
      trackerHomeSynced: W.trackerHomeSynced || null,
      lastAutoRepo: strOr(W.lastAutoRepo),
      inspectResult: W.inspectResult,
      inspectedTarget: W.inspectedTarget,
      projectName: W.projectName,
      qAnswers: W.qAnswers,
      tracker: safeTrackerDraft(st),
      needsToken: st.authMethod === 'token' && usesAuthPayload(W, st),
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
      st.authMethod = ['saved', 'token', 'env'].includes(dt.authMethod) ? dt.authMethod : 'cli';
      st.authRef = strOr(dt.authRef);
      st.envVar = strOr(dt.envVar);
      st.jiraDeploy = dt.jiraDeploy === 'server' ? 'server' : 'cloud';
      st.authUser = strOr(dt.authUser);
      st.template = strOr(dt.template, 'Agile');
      st.advOpen = Boolean(dt.advOpen);
      st.detected = normalizeDetected(inspectResult && inspectResult.tracker);
      st.remoteUrl = inspectResult && inspectResult.remoteUrl ? inspectResult.remoteUrl : null;
    }
    st.tokenDraft = '';
    return st;
  }

  function draftNeedsRepository(W) {
    if (W.flow !== 'create') return !W.inspectResult || W.target.trim() !== W.inspectedTarget;
    const source = W.starterChoice === 'template' ? W.templateUrl.trim() : W.starterChoice;
    return !W.createName.trim() || !W.createFolder.trim()
      || source !== W.inspectedTarget || !Array.isArray(W.inspectResult?.questions);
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
    W.flow = data.flow === 'create' ? 'create' : 'add';
    W.target = strOr(data.target);
    W.targetDir = strOr(data.targetDir);
    W.cloneBase = W.targetDir ? parentFolder(W.targetDir) : strOr(data.cloneBase);
    W.mode = usesTargetDir({ mode: data.mode, target: W.target }) ? 'url' : 'folder';
    W.createName = strOr(data.createName);
    if (W.flow === 'create' && !W.optionsLoaded) W.createOptions = objOrNull(data.createOptions);
    W.createFolder = strOr(data.createFolder);
    W.createFolderTouched = Boolean(data.createFolderTouched);
    W.folderBase = W.createFolderTouched && W.createFolder ? parentFolder(W.createFolder) : strOr(data.folderBase);
    W.starterChoice = ['node', 'python'].includes(data.starterChoice) ? 'empty' : strOr(data.starterChoice);
    W.about = strOr(data.about);
    W.templateUrl = strOr(data.templateUrl);
    W.homeChoice = ['url', 'local'].includes(data.homeChoice) ? data.homeChoice : 'github';
    W.homeUrl = strOr(data.homeUrl);
    W.repoPublic = Boolean(data.repoPublic);
    W.trackerHomeSynced = data.trackerHomeSynced ? strOr(data.trackerHomeSynced) : null;
    W.lastAutoRepo = strOr(data.lastAutoRepo);
    W.inspectResult = objOrNull(data.inspectResult);
    W.inspectedTarget = strOr(data.inspectedTarget);
    if (draftNeedsRepository(W)) {
      W.maxStep = Math.min(W.maxStep, 1);
      W.step = Math.min(W.step, W.maxStep);
    }
    W.projectName = strOr(data.projectName);
    W.qAnswers = objOrNull(data.qAnswers) || {};
    W.tracker = restoreTracker(makeTracker(), objOrNull(data.tracker), W.inspectResult, tf);
    W.needsToken = Boolean(data.needsToken) || (W.tracker.authMethod === 'token' && usesAuthPayload(W, W.tracker));
    return true;
  }

  function validateCreateStarter(W, fieldErrors) {
    if (W.starterChoice === 'template') {
      const tpl = strOr(W.templateUrl).trim();
      if (!tpl) { fieldErrors.set('templateUrl', 'Enter the address of the repository to copy.'); return false; }
      if (!looksLikeUrl(tpl)) { fieldErrors.set('templateUrl', 'Enter an HTTPS or SSH address for the repository to copy.'); return false; }
      return true;
    }
    if (W.starterChoice !== 'empty' || !W.starters.includes('empty')) {
      fieldErrors.set('starter', 'Choose Empty project or Copy another repository.');
      return false;
    }
    return true;
  }

  function validateCreateHome(W, fieldErrors) {
    if (W.homeChoice === 'url') {
      const homeUrl = strOr(W.homeUrl).trim();
      if (!homeUrl) { fieldErrors.set('homeUrl', 'Enter the empty repository address.'); return false; }
      if (!looksLikeUrl(homeUrl)) { fieldErrors.set('homeUrl', 'Enter an https or ssh repository address.'); return false; }
      return true;
    }
    if (W.homeChoice === 'github') {
      if (W.githubLoading || W.optionsLoading) { fieldErrors.set('home', 'Checking GitHub sign-in…'); return false; }
      if (W.optionsError) { fieldErrors.set('home', W.optionsError); return false; }
      if (!W.github || W.github.signedIn !== true) {
        fieldErrors.set('home', W.github && W.github.installed === false
          ? 'Install the GitHub CLI and run conveyor login gh before continuing.'
          : 'Sign in to GitHub with conveyor login gh before continuing.');
        return false;
      }
    }
    return true;
  }

  function validateCreateFolder(W, fieldErrors, msgPrefix = '') {
    const folder = strOr(W.createFolder).trim();
    if (!folder) {
      fieldErrors.set('createFolder', `${msgPrefix}Choose a folder on the build machine.`);
      return false;
    }
    if (!isAbsPathNoDotDot(folder)) {
      fieldErrors.set('createFolder', `${msgPrefix}Choose an absolute folder path without .. segments.`);
      return false;
    }
    return true;
  }

  function validateCreateRepo(W, fieldErrors) {
    let ok = true;
    fieldErrors.clear();
    const name = strOr(W.createName).trim();
    if (!name) {
      fieldErrors.set('createName', 'Enter a project name.');
      ok = false;
    } else if (!NAME_RE.test(name) || name === '.' || name === '..') {
      fieldErrors.set('createName', 'Project name may only use letters, numbers, dots, underscores, and hyphens.');
      ok = false;
    }
    if (!validateCreateFolder(W, fieldErrors)) ok = false;
    if (!validateCreateStarter(W, fieldErrors)) ok = false;
    if (!validateCreateHome(W, fieldErrors)) ok = false;
    return ok;
  }

  function trackerCoordError(d, hasRemote, tf) {
    const req = {
      github: () => (!(d.repo || '').trim() && !hasRemote ? 'Enter a GitHub repository (owner/repository).' : null),
      gitlab: () => (!(d.repo || '').trim() ? 'Enter a GitLab project path.' : null),
      'azure-devops': () => (!(d.org || '').trim() || !(d.project || '').trim()
        ? 'Enter the Azure DevOps organization and project name.' : null),
      linear: () => (!(d.team || '').trim() ? 'Enter a Linear team key.' : null),
      jira: () => {
        if (!(d.host || '').trim() || !(d.project || '').trim()) return 'Enter the Jira site URL and project key.';
        return tf && typeof tf.validateJiraQueueFilter === 'function' ? tf.validateJiraQueueFilter(d.queueFilter) : null;
      },
    };
    return req[d.type] ? req[d.type]() : null;
  }


  function loginOptions(st, project) {
    if (!st.logins) return { saved: [], proposal: '' };
    const type = st.draft.type;
    const saved = st.logins.filter((item) => item.type === type).map((item) => item.ref);
    const taken = new Set(st.logins.map((item) => item.ref));
    // Match project.py's _sanitize_repo_name for folders such as "My Project".
    const base = `${type}-${project.trim().replace(/[^A-Za-z0-9._-]/gu, '-')}`;
    let proposal = base.slice(0, LOGIN_LIMIT);
    for (let n = 2; taken.has(proposal); n += 1) {
      const suffix = `-${n}`;
      proposal = base.slice(0, LOGIN_LIMIT - suffix.length) + suffix;
    }
    return { saved, proposal };
  }

  function loginError(st) {
    if (st.authMethod === 'cli' || st.draft.type === 'local') return '';
    if (!st.logins) return st.loginFailure || 'Loading saved logins…';
    const name = st.authRef.trim();
    const found = st.logins.find((item) => item.ref === name);
    if (st.authMethod === 'saved') {
      return found && found.type === st.draft.type ? '' : 'Choose a saved login for this tracker.';
    }
    if (!name) return 'Enter a login name.';
    if (name.length > LOGIN_LIMIT || !/^[A-Za-z0-9]/.test(name) || !NAME_RE.test(name)) {
      return `Start with a letter or digit. Use up to ${LOGIN_LIMIT} characters from A-Z, a-z, 0-9, dot, dash and underscore.`;
    }
    return found ? 'A login with this name exists. Use it, or choose another name.' : '';
  }

  function validateTracker(st, inspectResult, fieldErrors, W, tf) {
    fieldErrors.delete('tracker');
    fieldErrors.delete('token');
    const d = st.draft;
    if (W?.flow === 'create' && W.homeChoice === 'local' && d.type !== 'local') {
      fieldErrors.set('tracker', 'Projects kept on this machine only must use the Local Markdown tracker. Go back to Repository and choose Create on GitHub or Use an empty repository to use another tracker.');
      return false;
    }
    const hasRemote = Boolean(inspectResult && inspectResult.remoteUrl)
      || Boolean(W && W.flow === 'create' && (W.homeChoice === 'github' || (W.homeChoice === 'url' && strOr(W.homeUrl).trim())));
    const coordErr = trackerCoordError(d, hasRemote, tf);
    if (coordErr) { fieldErrors.set('tracker', coordErr); return false; }
    if (W ? !usesAuthPayload(W, st) : d.type === 'local') return true;
    if (loginError(st)) return false;
    const isJiraCloud = d.type === 'jira' && (tf && typeof tf.jiraDeployOf === 'function' ? tf.jiraDeployOf(st) : (st.jiraDeploy === 'server' ? 'server' : 'cloud')) === 'cloud';
    if (isJiraCloud && st.authMethod !== 'saved' && !(st.authUser || '').trim()) {
      fieldErrors.set('tracker', 'Enter your Jira Cloud email address.');
      return false;
    }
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

  // The rows that a yes to --no-tests answers, as in setup_q_eval() (conveyor/lib/setupquestions.sh).
  const TEST_FLAGS = new Set(['--product', '--test', '--test-patterns', '--file-command', '--spine', '--spine-files', '--test-map']);

  function questionsOf(inspectResult, answers) {
    const qs = inspectResult && Array.isArray(inspectResult.questions) ? inspectResult.questions : [];
    if (!answers) return qs;
    const noTests = answers['--no-tests'] === 'yes';
    const noLint = ['', 'no'].includes(strOr(answers['--lint']).trim());
    return qs.filter((q) => !(noTests && TEST_FLAGS.has(q?.flag))
      && !(q?.flag === '--spine-files' && answers['--spine'] !== 'yes')
      && !(q?.flag === '--lint-files' && noLint)
      && routeShown(q, qs, answers));
  }

  const ROLE_FLAGS = new Set(['--builder-route', '--reviewer-route']);

  // A route question with ifKey (a CLI: routeask() in conveyor/lib/setup.sh) counts once the user names that CLI's key,
  // or a failed setup asked for it (named: jobAnswers()). The questions about the second route wait for a role to take it.
  function routeShown(q, qs, answers) {
    if (!q?.ifKey) return true;
    const shown = (r) => Boolean(r.named) || keyKind(answers[`--${r.ifKey}-key`]) !== 'none';
    if (ROLE_FLAGS.has(q.flag)) return shown(q);
    const takes = (cli, route) => qs.some((r) => ROLE_FLAGS.has(r?.flag) && r.ifKey
      && (!cli || r.ifKey === cli) && shown(r) && answers[r.flag] === route);
    if (q.flag === '--fallback-route') return takes('', 'fallback');
    return takes(q.ifKey, 'proxy') || (takes(q.ifKey, 'fallback') && answers['--fallback-route'] === 'proxy');
  }

  function inspectCommands(inspectResult) {
    const raw = inspectResult && Array.isArray(inspectResult.commands) ? inspectResult.commands : [];
    return raw
      .filter((c) => c && typeof c === 'object' && typeof c.field === 'string' && c.field && typeof c.command === 'string' && c.command)
      .map((c) => ({ field: c.field, command: c.command }));
  }

  function buildReviewedAnswer(W) {
    if (!W || W.flow === 'create') return null;
    const commit = strOr(W.inspectResult && W.inspectResult.commit);
    if (!COMMIT_SHA_RE.test(commit)) return null;
    const commands = inspectCommands(W.inspectResult).length > 0 && Boolean(W.commandsApproved);
    return { commit, commands };
  }

  const KEY_FLAGS = new Set(['--claude-key', '--codex-key']);
  const isKeyQuestion = (q) => KEY_FLAGS.has(q?.flag);

  // `none` and `settings` count with any capital letters and with spaces around them, as in setup_key_answer()
  // (conveyor/lib/setup.sh). A path stays as it is: a file's name can end in a space.
  function keyAnswer(raw) {
    const v = String(raw ?? ''), word = v.trim().toLowerCase();
    return ['', 'none', 'settings'].includes(word) ? word : v;
  }

  // The choice of a key question: `none`, `settings`, or `file` for a path, typed or not yet.
  const keyKind = (raw) => (['none', 'settings'].includes(keyAnswer(raw)) ? keyAnswer(raw) : 'file');

  function answerValues(q, answers) {
    const raw = isKeyQuestion(q) ? keyAnswer(answers[q.flag]) : String(answers[q.flag] ?? '').trim();
    if (!raw) return [];
    return q.kind === 'list' ? raw.split(',').map((s) => s.trim()).filter(Boolean) : [raw];
  }

  function validateProject(projectName, qAnswers, inspectResult, fieldErrors, W) {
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
    if (W?.flow === 'create' && (ok || W.createFolderTouched) && !validateCreateFolder(W, fieldErrors, 'Go back to Repository. ')) {
      ok = false;
    }
    questionsOf(inspectResult, qAnswers).forEach((q) => {
      if (!q || typeof q.flag !== 'string' || !(q.required || isKeyQuestion(q))) return;
      if (!answerValues(q, qAnswers).length) {
        fieldErrors.set(`q:${q.flag}`, isKeyQuestion(q) ? 'Enter the path of the key file.' : 'This answer is required.');
        ok = false;
      }
    });
    return ok;
  }

  // Setup takes the default of a text question itself, and says so: an answer that is the default is not sent.
  const isTextDefault = (q, values) => q.kind === 'text' && q.safeDefault === true && values.length === 1 && values[0] === q.detected;

  function buildSetupArgs(qAnswers, inspectResult) {
    const args = [];
    questionsOf(inspectResult, qAnswers).forEach((q) => {
      if (!q || typeof q.flag !== 'string') return;
      const values = answerValues(q, qAnswers);
      if (!isTextDefault(q, values)) values.forEach((item) => args.push(q.flag, item));
    });
    return args;
  }

  const detectedAnswer = (q) => (Array.isArray(q.detected) ? q.detected.join(', ') : strOr(q.detected));

  // The step Project of a failed job, for Change the answers: data is what `project inspect --job` prints, with the values
  // of each option in answers, and reason why the job failed. keptArgs are the answers that this step does not show. A key
  // answer that failed and has no question now is left out: setup finds that key by itself.
  function jobAnswers(data, reason) {
    const old = new Map(Object.entries(data.answers));
    const failed = (flag) => new RegExp(`${flag}(?![\\w-])`).test(reason);
    const questions = data.questions.map((q) => {
      const noKey = q.ifKey && keyKind((old.get(`--${q.ifKey}-key`) || []).at(-1) ?? 'none') === 'none';
      return noKey && (old.has(q.flag) || failed(q.flag)) ? { ...q, named: true } : q;
    });
    const qAnswers = {};
    questions.forEach((q) => {
      const vals = old.get(q.flag);
      // Setup takes the last answer to a question that is no list. An option with no value is a yes.
      if (vals) qAnswers[q.flag] = q.kind === 'list' ? vals.join(', ') : (vals.at(-1) ?? 'yes');
      else qAnswers[q.flag] = q.safeDefault ? detectedAnswer(q) : '';
    });
    const asked = new Set(questions.map((q) => q.flag));
    const keptArgs = [...old].filter(([flag]) => !asked.has(flag) && !(KEY_FLAGS.has(flag) && failed(flag)))
      .flatMap(([flag, vals]) => (vals.length ? vals.flatMap((v) => [flag, v]) : [flag]));
    return { inspectResult: { questions }, qAnswers, keptArgs };
  }

  const buildRetryAnswers = (W) => ({
    setupArgs: [...buildSetupArgs(W.qAnswers, W.inspectResult), ...W.keptArgs],
    name: (W.flow === 'create' ? W.createName : W.projectName).trim(),
  });

  function buildCreatePayload(W, packTracker, authRef, token) {
    const starter = W.starterChoice === 'template' ? W.templateUrl.trim() : W.starterChoice;
    const home = W.homeChoice === 'url' ? W.homeUrl.trim() : W.homeChoice;
    const answers = {
      setupArgs: buildSetupArgs(W.qAnswers, W.inspectResult),
      tracker: packTracker,
      ...(authRef ? { authRef } : {}),
    };
    return {
      kind: 'create',
      name: W.createName.trim(),
      folder: W.createFolder.trim(),
      starter,
      home,
      // As typed: the text goes in the first issue unchanged. Only an empty project gets that issue.
      ...(W.starterChoice === 'empty' && strOr(W.about).trim() ? { about: W.about } : {}),
      ...(W.homeChoice === 'github' ? { public: Boolean(W.repoPublic) } : {}),
      answers,
      ...(token ? { token } : {}),
    };
  }

  function buildStartPayload(W, st, tf) {
    const packTracker = tf ? tf.toPackTracker(st.draft) : { type: st.draft.type };
    const allowAuth = usesAuthPayload(W, st);
    const auth = allowAuth && tf && typeof tf.buildAuthPayload === 'function' ? tf.buildAuthPayload(st) : null;
    let authRef = null;
    let token = null;
    if (auth) {
      packTracker.authRef = auth.ref;
      const { token: tok, ...refMeta } = auth;
      authRef = refMeta;
      if (tok) token = tok;
    } else if (allowAuth && st.authMethod === 'saved') {
      packTracker.authRef = st.authRef;
    } else {
      delete packTracker.authRef;
    }
    if (W.flow === 'create') return buildCreatePayload(W, packTracker, authRef, token);
    const dir = usesTargetDir(W) ? W.targetDir.trim() : '';
    const reviewed = buildReviewedAnswer(W);
    const answers = {
      name: W.projectName.trim(),
      ...(dir ? { targetDir: dir } : {}),
      setupArgs: buildSetupArgs(W.qAnswers, W.inspectResult),
      tracker: packTracker,
      ...(authRef ? { authRef } : {}),
      ...(reviewed ? { reviewed } : {}),
    };
    return { kind: 'add', target: W.target.trim(), answers, ...(token ? { token } : {}) };
  }

  function trackerSummary(tracker, tf) {
    const tr = objOrNull(tracker);
    if (!tr || typeof tr.type !== 'string' || !tr.type.trim()) return '';
    const type = tr.type.trim();
    const coord = [tr.host, tr.org, tr.project, tr.repo, tr.team].filter((v) => typeof v === 'string' && v.trim()).join(' / ');
    const prov = tf && typeof tf.provOf === 'function' ? tf.provOf(type) : null;
    const provName = prov && prov.id === type && prov.name ? prov.name : type;
    return coord ? `${provName} (${coord})` : provName;
  }

  function stepByName(job, name) {
    return job && Array.isArray(job.steps) ? job.steps.find((s) => s && s.name === name) || null : null;
  }

  // What Review says of the copy that the Board makes on its own machine, which Claude Code will trust. pending: the
  // server has not said yet whether the Board makes copies, and the user cannot confirm before that. copiesHere says
  // only that the build host is another machine: this project can have a checkout here, and setup leaves its trust alone.
  function copyTrust(W) {
    const trust = "Claude Code will trust the copy. The project's own settings and hooks can run commands.";
    if (W.copiesHere === true) {
      return {
        text: `If the Board's machine has no checkout of this project, the Board makes a copy and ${trust} A checkout that is there already keeps its trust setting.`,
        pending: false,
      };
    }
    if (W.copiesHere === false) return { text: '', pending: false };
    if (W.optionsLoading || W.githubLoading) return { text: 'Checking whether the Board copies this project to its own machine…', pending: true };
    const why = (W.optionsError || 'The Board server did not say').replace(/\.$/, '');
    return { text: `Could not check whether the Board copies this project to its own machine: ${why}. If it does, ${trust}`, pending: false };
  }

  // The last step, which the server adds for the Board's machine: the copy with the Conveyor plugin on, or the plugin
  // alone when the Board runs on the build machine.
  function boardStep(job) {
    return stepByName(job, 'board-copy') || stepByName(job, 'board-plugin');
  }

  function copyState(job) {
    return boardStep(job)?.state || '';
  }

  // The Board's step is not done yet: it runs, also after Try again, or it failed.
  function copyMissing(job) {
    return !['', 'done'].includes(copyState(job));
  }

  // The Set up stage is complete: the job ended well, the project is on the Board, and the Board's step is done.
  function setupComplete(job) {
    return Boolean(job && job.state === 'done' && job.registered !== false && !copyMissing(job));
  }

  // The job has a login step that did not finish yet: a retry can still need the token.
  function credentialPending(job) {
    const cred = stepByName(job, 'credential');
    return Boolean(cred && cred.state !== 'done');
  }

  function heldCountOf(job) {
    // The newest count first: the skeleton step holds one more issue after doctor counted.
    for (const name of ['skeleton', 'doctor', 'setup']) {
      const step = stepByName(job, name);
      if (step && Number.isInteger(step.heldCount) && step.heldCount >= 0) return step.heldCount;
    }
    return null;
  }

  function showFinishPage(job) {
    if (!job || typeof job !== 'object') return false;
    if (job.state === 'done') return true;
    const doc = stepByName(job, 'doctor');
    return job.state === 'failed' && Boolean(doc && doc.state === 'failed');
  }

  function isPendingRegistration(job) {
    return Boolean(
      job
      && job.state === 'done'
      && job.registered === false
      && job.registrationPending === true
      && !job.registrationError
    );
  }

  // The server does not add the finished project by itself: the page has Add it to the Board.
  function canRegister(job) {
    return Boolean(job && job.state === 'done' && job.registered === false && job.registrationPending !== true);
  }

  function canOpenFinishLinks(job, projectName, machine) {
    if (!job || typeof job !== 'object') return false;
    if (job.state === 'done') return job.registered !== false;
    const name = strOr(projectName).trim();
    const repos = machine && Array.isArray(machine.repos) ? machine.repos : [];
    return Boolean(name && repos.includes(name));
  }

  // The lines of a step's list (`faults` or `todo`), each with its text and its fix.
  function stepLines(step, key) {
    return step && Array.isArray(step[key])
      ? step[key]
        .filter((f) => f && typeof f === 'object' && typeof f.issue === 'string' && f.issue.trim())
        .map((f) => ({ ...f, issue: f.issue.trim(), fix: typeof f.fix === 'string' ? f.fix.trim() : '' }))
      : [];
  }

  const LINE_KINDS = ['missing', 'warning', 'note'];

  // What is still to do for the project: what is missing, then the warnings, then the notes. A line that setup and doctor
  // both print is there once. The Verify project step shows its reason, so a line that is that reason is left out.
  function stillToDo(job, faults, doctorReason) {
    const lines = [
      ...faults.map((f) => ({ ...f, kind: 'missing' })),
      ...stepLines(stepByName(job, 'doctor'), 'todo'),
      ...stepLines(stepByName(job, 'setup'), 'todo'),
    ];
    const seen = new Set([doctorReason]);
    const once = lines.filter((l) => {
      const line = `${l.kind}: ${l.issue}${l.fix ? `; fix: ${l.fix}` : ''}`;
      return !seen.has(line) && seen.add(line);
    });
    return LINE_KINDS.flatMap((kind) => once.filter((l) => l.kind === kind));
  }

  function finishSummary(job, tf) {
    const doc = stepByName(job, 'doctor');
    const commit = stepByName(job, 'commit');
    const faults = stepLines(doc, 'faults');
    const doctorReason = doc && typeof doc.reason === 'string' ? doc.reason.trim() : '';
    const readiness = doc && typeof doc.buildReadiness === 'string' ? doc.buildReadiness.trim() : '';
    const doctorFailed = Boolean(doc && doc.state === 'failed');
    const notReady = doctorFailed || (readiness ? readiness !== 'ready' : faults.length > 0);
    const repo = strOr(job && job.repository).trim() || strOr(job && job.source).trim();
    const skeleton = objOrNull(job && job.skeletonIssue);
    return {
      name: strOr(job && job.name).trim(),
      folder: strOr(job && job.targetDir).trim(),
      repo,
      tracker: trackerSummary(job && job.tracker, tf),
      faults,
      todo: stillToDo(job, faults, doctorReason),
      readiness,
      doctorFailed,
      notReady,
      heldCount: heldCountOf(job),
      // The first issue of an empty project. An issue of a Local Markdown tracker has no address of its own.
      skeleton: skeleton && { ...skeleton, local: job.tracker?.type === 'local' },
      commandsNotRun: Boolean(doc && doc.commandsNotRun === true),
      commitMessage: commit && commit.state === 'done' ? strOr(commit.lastLine).trim() : '',
      registrationError: strOr(job && job.registrationError).trim(),
      pendingRegistration: isPendingRegistration(job),
      copyMissing: copyMissing(job),
    };
  }

  function finishLinkHref(href, dest, sub, project, addressOf) {
    if (typeof addressOf !== 'function') return null;
    const u = new URL(addressOf(href, dest, sub));
    const p = strOr(project).trim();
    if (p) {
      u.searchParams.set('project', p);
      u.searchParams.set('repo', p);
    }
    return u.toString();
  }

  window.DASH_APP.part('project-wizard-state', () => ({
    normalizeDetected,
    looksLikeUrl,
    usesTargetDir,
    proposeCreateFolder,
    parentFolder,
    childFolder,
    validFolderList,
    cloneName,
    usesAuthPayload,
    trackerSummary,
    heldCountOf,
    boardStep,
    copyTrust,
    copyState,
    copyMissing,
    setupComplete,
    credentialPending,
    showFinishPage,
    isPendingRegistration,
    canRegister,
    canOpenFinishLinks,
    finishSummary,
    finishLinkHref,
    saveDraft,
    clearDraft,
    loadDraft,
    validateCreateRepo,
    validateTracker,
    loginOptions,
    loginError,
    questionsOf,
    inspectCommands,
    buildReviewedAnswer,
    validateProject,
    buildSetupArgs,
    buildStartPayload,
    buildRetryAnswers,
    detectedAnswer,
    jobAnswers,
    isKeyQuestion,
    keyKind,
  }));
})();
