// SPDX-License-Identifier: Apache-2.0
// New-project ("create") flow helpers for the project wizard (parts/project-wizard.js):
// options loading (GET /api/projects/options), terminal link capability check via CT_SHELL
// (termCapability / termFrameSrc), Start choice cards, Repository step UI for new projects,
// tracker default sync on home change, and Review summary rows.
// Loaded right after parts/project-wizard-state.js via DASH_PARTS in panels/index.js.
(() => {
  'use strict';

  let optionsGen = 0;
  let termGen = 0;

  const ctShell = () => (window.CT_SHELL && typeof window.CT_SHELL.termCapability === 'function' ? window.CT_SHELL : null);

  function choiceCard(hEl, title, desc, act, picked, onClick) {
    const b = hEl('button', picked ? 'tracker-prov-card is-picked' : 'tracker-prov-card');
    b.type = 'button';
    b.dataset.act = act;
    b.setAttribute('role', 'radio');
    b.setAttribute('aria-checked', String(picked));
    b.append(hEl('span', 'tracker-prov-name', title));
    if (desc) b.append(hEl('span', 'tracker-prov-tag', desc));
    b.addEventListener('click', onClick);
    return b;
  }

  function termEnabled(d) {
    if (d.W.termChecked) return d.W.termOn;
    const ctx = d.lastCtxOf();
    return Boolean(ctx && typeof ctx.terminalsOn === 'function' && ctx.terminalsOn());
  }

  function loadTermCap(d) {
    const ct = ctShell();
    if (!ct || !d.isAdmin() || typeof window.fetch !== 'function') return;
    const reqGen = ++termGen;
    const redrawIfGithub = () => {
      if (d.isWizardView() && d.W.flow === 'create' && d.W.step === 1 && d.W.homeChoice === 'github') d.render();
    };
    d.apiCall('/api/terms', { headers: { Accept: 'application/json' } })
      .then((r) => {
        if (reqGen !== termGen) return;
        d.W.termChecked = true;
        d.W.termOn = ct.termCapability(r.ok ? r.data : null).on;
        redrawIfGithub();
      })
      .catch(() => {
        if (reqGen !== termGen) return;
        d.W.termChecked = true;
        d.W.termOn = ct.termCapability(null).on;
        redrawIfGithub();
      });
  }

  // Starters are fetched only on initial load ('init'); clicking "Create on GitHub" passes 'github'
  // and refreshes only W.github sign-in state without replacing W.starters.
  function loadOptions(d, mode = 'init') {
    const { W } = d;
    if (!d.isAdmin() || !d.trackerForm()) return;
    if (mode === 'init' && (W.optionsLoaded || W.optionsLoading || W.githubLoading)) return;
    const reqGen = ++optionsGen;
    if (mode === 'init') { W.optionsLoading = true; W.optionsError = null; }
    else { W.githubLoading = true; W.optionsError = null; d.render(); }
    const maybeRender = () => {
      if (d.isWizardView() && (W.flow === 'create' || mode === 'github')) d.render();
    };
    d.apiCall('/api/projects/options', { headers: { Accept: 'application/json' } })
      .then((r) => {
        if (reqGen !== optionsGen) return;
        W.optionsLoading = false;
        W.githubLoading = false;
        if (!r.ok) {
          W.optionsError = r.data.error || `Could not read project options (HTTP ${r.status}).`;
          maybeRender();
          return;
        }
        applyOptions(d, mode, r.data);
        maybeRender();
      })
      .catch(() => {
        if (reqGen !== optionsGen) return;
        W.optionsLoading = false;
        W.githubLoading = false;
        W.optionsError = 'Could not reach the Board server for project options.';
        maybeRender();
      });
  }

  function applyOptions(d, mode, data) {
    const { W } = d;
    W.optionsError = null;
    if (mode === 'init' || (!W.optionsLoaded && Array.isArray(data.starters))) {
      if (!Array.isArray(data.questions)) {
        W.optionsError = 'Project options did not include setup questions.';
        return;
      }
      W.optionsLoaded = true;
      W.starters = Array.isArray(data.starters) && data.starters.includes('empty') ? ['empty'] : [];
      W.createOptions = { questions: data.questions };
      if (W.starterChoice !== 'template') W.starterChoice = W.starters[0] || '';
      if (typeof data.folderBase === 'string' && data.folderBase.trim()) {
        W.folderBase = data.folderBase.trim();
        if (!W.createFolderTouched && !W.createFolder && W.createName.trim()) {
          W.createFolder = d.ps.proposeCreateFolder(W.createName, W.folderBase);
        }
      }
    }
    if (data.github && typeof data.github === 'object') {
      W.github = data.github;
      if (W.github.signedIn === true) {
        W.fieldErrors.delete('home');
        if (W.flow === 'create' && W.homeChoice === 'github' && W.trackerHomeSynced === 'github') syncCreateTracker(d);
      } else loadTermCap(d);
    }
  }

  function syncCreateTracker(d) {
    const { W, ps } = d;
    const tf = d.trackerForm(), st = d.ensureTracker(), name = W.createName.trim();
    const autoGhRepo = W.github && W.github.account && name ? `${W.github.account}/${name}` : '';
    if (W.trackerHomeSynced === W.homeChoice) {
      if (W.homeChoice === 'github' && W.github && W.github.account && st.draft.type === 'github' && st.draft.repo === W.lastAutoRepo) {
        if (st.draft.repo !== autoGhRepo && typeof d.invalidateTest === 'function') d.invalidateTest(st);
        st.draft.repo = autoGhRepo;
        W.lastAutoRepo = autoGhRepo;
      }
      return;
    }
    if (tf) {
      if (typeof d.invalidateTest === 'function') d.invalidateTest(st);
      if (W.homeChoice === 'local') {
        st.draft = tf.defaultDraftFor('local', st, name);
        W.lastAutoRepo = '';
      } else if (W.homeChoice === 'github') {
        st.draft = tf.defaultDraftFor('github', st, name);
        st.draft.repo = autoGhRepo;
        st.draft.visibility = W.repoPublic ? 'public' : 'private';
        W.lastAutoRepo = autoGhRepo;
      } else {
        st.draft = tf.defaultDraftFor('github', st, name);
        W.lastAutoRepo = '';
      }
      tf.syncAuthFromSaved(st);
      tf.clearArm(st);
      W.needsToken = st.authMethod === 'token' && ps.usesAuthPayload(W, st);
    }
    W.trackerHomeSynced = W.homeChoice;
  }

  function renderGithubSignedIn(d, wrap) {
    const { W, ps, hEl, mkBtn } = d;
    const acct = W.github.account ? `Signed in as ${W.github.account}` : 'Signed in to GitHub';
    wrap.append(hEl('p', 'tracker-banner tracker-banner-ok', acct));
    const seg = hEl('div', 'tracker-seg');
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', 'Repository visibility');
    [['private', 'Private', false], ['public', 'Public', true]].forEach(([key, label, pub]) => {
      const b = mkBtn(label, 'btn-quiet tracker-seg-btn', `pw-vis-${key}`, label, () => {
        W.repoPublic = pub;
        if (W.tracker && W.tracker.draft && W.tracker.draft.type === 'github' && W.trackerHomeSynced === 'github') {
          const nextVis = pub ? 'public' : 'private';
          if (W.tracker.draft.visibility !== nextVis && typeof d.invalidateTest === 'function') d.invalidateTest(W.tracker);
          W.tracker.draft.visibility = nextVis;
        }
        ps.saveDraft(W, d.ensureTracker());
        d.render();
      });
      b.setAttribute('aria-pressed', String(Boolean(W.repoPublic) === pub));
      seg.append(b);
    });
    wrap.append(seg);
  }

  function renderGithubHomeDetails(d) {
    const { W, hEl, fillText } = d;
    const wrap = hEl('div', 'pw-section');
    if (W.githubLoading || (!W.github && !W.optionsError)) {
      wrap.append(hEl('p', 'tracker-hint', 'Checking GitHub sign-in…'));
      return wrap;
    }
    if (W.optionsError) {
      wrap.append(hEl('div', 'tracker-banner tracker-banner-bad', W.optionsError));
      return wrap;
    }
    if (W.github.signedIn === true) {
      renderGithubSignedIn(d, wrap);
      return wrap;
    }
    const msg = W.github.installed === false
      ? 'GitHub CLI is not installed. Install the GitHub CLI and run `conveyor login gh` in a terminal, then click Create on GitHub again.'
      : 'GitHub is not signed in. Run `conveyor login gh` in a terminal, then click Create on GitHub again.';
    const warn = fillText(hEl('div', 'tracker-banner tracker-banner-warn'), msg);
    warn.setAttribute('role', 'status');
    wrap.append(warn);
    const ct = ctShell();
    if (ct && termEnabled(d)) {
      const acts = hEl('div', 'pw-inline-actions');
      const a = hEl('a', 'btn btn-quiet', 'Open Terminal');
      a.href = ct.termFrameSrc();
      a.dataset.act = 'pw-gh-login-term';
      a.target = '_blank';
      a.rel = 'noopener';
      acts.append(a);
      wrap.append(acts);
    }
    return wrap;
  }

  function renderNameFolder(d, rootElOf) {
    const { W, ps, hEl, textField } = d;
    const grid = hEl('div', 'tracker-form-grid');
    grid.append(
      textField('Project name', W.createName, 'my-project', 'pw-create-name', 'createName', (v) => {
        W.createName = v;
        W.fieldErrors.delete('createName');
        if (!W.createFolderTouched) {
          W.createFolder = ps.proposeCreateFolder(v, W.folderBase);
          W.fieldErrors.delete('createFolder');
          const root = rootElOf();
          const fInp = root && root.querySelector('[data-act="pw-create-folder"]');
          if (fInp) fInp.value = W.createFolder;
        }
        W.maxStep = Math.min(W.maxStep, 1);
        d.syncStepNav();
        ps.saveDraft(W, d.ensureTracker());
      }),
      textField('Folder on build machine', W.createFolder, W.folderBase ? `${W.folderBase}/my-project` : '/path/to/my-project', 'pw-create-folder', 'createFolder', (v) => {
        W.createFolder = v;
        W.createFolderTouched = true;
        W.fieldErrors.delete('createFolder');
        W.maxStep = Math.min(W.maxStep, 1);
        d.syncStepNav();
        ps.saveDraft(W, d.ensureTracker());
      }),
    );
    return grid;
  }

  function renderStarterSection(d) {
    const { W, ps, hEl, textField, errLine } = d;
    const sec = hEl('div', 'pw-section');
    const label = 'What should the new project start with?';
    sec.append(hEl('div', 'tracker-label', label));
    const grid = hEl('div', 'pw-choice-grid');
    grid.setAttribute('role', 'radiogroup');
    grid.setAttribute('aria-label', label);
    const pickStarter = (id) => {
      if (W.inspecting) return;
      if (id !== W.starterChoice) W.maxStep = 1;
      W.starterChoice = id;
      W.fieldErrors.delete('starter');
      if (id !== 'template') W.fieldErrors.delete('templateUrl');
      ps.saveDraft(W, d.ensureTracker());
      d.render();
    };
    if (W.starters.includes('empty')) grid.append(choiceCard(hEl, 'Empty project',
      'A folder with a short README. Conveyor adds the tests with the first code it builds.',
      'pw-starter-empty', W.starterChoice === 'empty', () => pickStarter('empty')));
    grid.append(choiceCard(hEl, 'Copy another repository', 'Copies the files of a repository you choose, without its history.',
      'pw-starter-template', W.starterChoice === 'template', () => pickStarter('template')));
    sec.append(grid);
    if (W.optionsLoading && !W.starters.length) sec.append(hEl('p', 'tracker-hint', 'Loading project options…'));
    if (W.optionsError && !W.starters.length) sec.append(hEl('div', 'tracker-banner tracker-banner-bad', W.optionsError));
    if (W.starterChoice === 'template') {
      sec.append(textField('Address of the repository to copy', W.templateUrl, 'https://example.com/owner/repo.git', 'pw-template-url', 'templateUrl', (v) => {
        W.templateUrl = v;
        if (v.trim() !== W.inspectedTarget) W.maxStep = 1;
        d.syncStepNav();
        W.fieldErrors.delete('templateUrl');
        ps.saveDraft(W, d.ensureTracker());
      }, 'text', W.inspecting));
    }
    const starterErr = errLine('starter');
    if (starterErr) sec.append(starterErr);
    return sec;
  }

  function renderHomeSection(d) {
    const { W, ps, hEl, textField, errLine } = d;
    const sec = hEl('div', 'pw-section');
    sec.append(hEl('div', 'tracker-label', 'Repository home'));
    const grid = hEl('div', 'pw-choice-grid');
    grid.setAttribute('role', 'radiogroup');
    grid.setAttribute('aria-label', 'Repository home');
    const pickHome = (val) => {
      if (W.homeChoice !== val) {
        W.homeChoice = val;
        W.trackerHomeSynced = null;
        W.lastAutoRepo = '';
        W.maxStep = Math.min(W.maxStep, 1);
        if (typeof d.invalidateTest === 'function') d.invalidateTest(d.ensureTracker());
      }
      W.fieldErrors.delete('home');
      W.fieldErrors.delete('homeUrl');
      if (val === 'github') loadOptions(d, 'github');
      ps.saveDraft(W, d.ensureTracker());
      d.render();
    };
    grid.append(
      choiceCard(hEl, 'Create on GitHub', '', 'pw-home-github', W.homeChoice === 'github', () => pickHome('github')),
      choiceCard(hEl, 'Use an empty repository', '', 'pw-home-url', W.homeChoice === 'url', () => pickHome('url')),
      choiceCard(hEl, 'Keep on this machine only', 'no account needed', 'pw-home-local', W.homeChoice === 'local', () => pickHome('local')),
    );
    sec.append(grid);
    if (W.homeChoice === 'github') sec.append(renderGithubHomeDetails(d));
    else if (W.homeChoice === 'url') {
      sec.append(textField('Empty repository address', W.homeUrl, 'https://example.com/owner/repo.git', 'pw-home-url-input', 'homeUrl', (v) => {
        if (W.homeUrl !== v && typeof d.invalidateTest === 'function') d.invalidateTest(d.ensureTracker());
        W.homeUrl = v;
        W.fieldErrors.delete('homeUrl');
        ps.saveDraft(W, d.ensureTracker());
      }));
    } else if (W.homeChoice === 'local') {
      const warns = hEl('div', 'pw-warnings');
      ['Warning: there is no backup off this machine.', 'Warning: there are no pull requests.'].forEach((t) => {
        const w = hEl('div', 'tracker-banner tracker-banner-warn', t);
        w.setAttribute('role', 'status');
        warns.append(w);
      });
      sec.append(warns);
    }
    const homeErr = errLine('home');
    if (homeErr) sec.append(homeErr);
    return sec;
  }

  function appendReviewRows(d, row) {
    const { W } = d;
    const name = W.createName.trim();
    const vis = W.repoPublic ? 'Public' : 'Private';
    const ghRepo = W.github && W.github.account ? `${W.github.account}/${name}` : name;
    row('Project name', name);
    if (W.homeChoice === 'github') {
      row('Repository', `${ghRepo} (GitHub)`);
      row('Visibility', vis);
    } else if (W.homeChoice === 'url') {
      row('Repository', W.homeUrl.trim());
    } else {
      row('Repository', 'This machine only (local bare repository)');
    }
    row('Folder', W.createFolder.trim());
    row('Starts with', W.starterChoice === 'template' ? W.templateUrl.trim() : 'Empty project');
    row('First push', W.homeChoice === 'github' ? `main to GitHub (${vis.toLowerCase()})`
      : W.homeChoice === 'url' ? `main to ${W.homeUrl.trim()}`
        : 'main to local bare repository on this machine');
  }

  function create(d) {
    return {
      choiceCard: (t, desc, act, picked, fn) => choiceCard(d.hEl, t, desc, act, picked, fn),
      loadOptions: (mode) => loadOptions(d, mode),
      syncCreateTracker: () => syncCreateTracker(d),
      bodyCreateRepo: (rootElOf) => [
        d.hEl('h3', 'board-head', 'Repository'),
        d.fillText(d.hEl('p', 'board-from'), `Choose the folder on \`${d.hostName()}\`, what to start with, and where the repository lives.`),
        renderNameFolder(d, rootElOf),
        renderStarterSection(d),
        renderHomeSection(d),
      ],
      appendReviewRows: (row) => appendReviewRows(d, row),
    };
  }

  window.DASH_APP.part('project-wizard-create', () => ({ create }));
})();
