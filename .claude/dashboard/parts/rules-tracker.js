// SPDX-License-Identifier: Apache-2.0
// Per-project Issue tracker configuration UI inside Rules (Rules -> Issue tracker, ?group=tracker).
// Part of panels/rules.js, loaded before panels by boot.js (DASH_PARTS in panels/index.js).
// Reads GET /api/tracker/config?repo=<repo>; admins can detect (POST /api/tracker/detect), test (POST /api/tracker/test),
// save/switch (POST /api/tracker/config, 2-click confirm on provider switch, blocked while cards run), and delete unused
// local authRef profiles (DELETE /api/tracker/auth?ref=...&repo=...). Non-admin viewers see read-only state with no token
// inputs, save buttons, or delete controls. Tokens live in memory only for the current draft and are never persisted in
// browser storage or echoed in .conveyor/project.json previews.
(() => {
  'use strict';

  let S, ARM_MS, button, draw, relength;

  const PROVIDERS = [
    {
      id: 'github', name: 'GitHub', icon: 'GH',
      tagline: 'GitHub.com or Enterprise Server',
      badges: ['Auto-close', 'PRs', 'GraphQL'],
      keySample: '#42',
      cliLabel: 'Reuse gh CLI login',
      defaultEnv: 'GH_TOKEN',
      defaultRef: 'gh-default',
      standalone: false,
      caps: [
        ['Close on push', 'Automatic', 'ok', 'Closes #N on default branch push'],
        ['Approvals', 'Body, Comment, Label', 'ok', 'Full edit-history attribution'],
        ['Sub-issues', 'Native sub-issues', 'ok', 'GitHub parent/subIssues API'],
        ['Pull Requests', 'Integrated', 'ok', 'Supports Land as: PR & Releases'],
      ],
    },
    {
      id: 'gitlab', name: 'GitLab', icon: 'GL',
      tagline: 'GitLab.com or Self-Hosted',
      badges: ['Auto-close', 'MRs', 'Subgroups'],
      keySample: '#42',
      cliLabel: 'Reuse glab CLI login',
      defaultEnv: 'GITLAB_TOKEN',
      defaultRef: 'gitlab-main',
      standalone: false,
      caps: [
        ['Close on push', 'Automatic', 'ok', 'Closes #N on default branch push'],
        ['Approvals', 'Comment & Label', 'warn', 'Body history on Premium/Ultimate'],
        ['Sub-issues', 'Work Item Tasks', 'ok', 'Native Tasks with body-note fallback'],
        ['Merge Requests', 'Integrated', 'ok', 'Supports Land as: PR & Releases'],
      ],
    },
    {
      id: 'azure-devops', name: 'Azure DevOps', icon: 'AZ',
      tagline: 'Boards Work Items + Repos',
      badges: ['Auto-close', 'PRs', 'WIQL'],
      keySample: '#1284',
      cliLabel: 'Reuse az CLI login',
      defaultEnv: 'AZDO_PAT',
      defaultRef: 'azdo-main',
      standalone: false,
      caps: [
        ['Close on push', 'Automatic', 'ok', 'Fixes #N via Azure Repos link'],
        ['Approvals', 'Comment & Tags', 'warn', 'Tracked via Work Item Updates API'],
        ['Sub-issues', 'Parent/Child Links', 'ok', 'Native ADO Hierarchy links'],
        ['Markdown mode', 'Markdown + HTML read', 'ok', 'Markdown on write; converts legacy HTML on read'],
      ],
    },
    {
      id: 'linear', name: 'Linear', icon: 'LN',
      tagline: 'Team Workspace (GraphQL)',
      badges: ['Standalone', 'ENG-123', 'Sub-issues'],
      keySample: 'ENG-42',
      cliLabel: null,
      defaultEnv: 'LINEAR_API_KEY',
      defaultRef: 'linear-main',
      standalone: true,
      caps: [
        ['Close on push', 'Explicit API close', 'warn', 'Conveyor moves issue to Done on push'],
        ['Approvals', 'Comment & Label', 'warn', 'Private team workspace by default'],
        ['Sub-issues & Deps', 'Native GraphQL', 'ok', 'Parent/children and blocks relations'],
        ['Git Forge', 'Pairs with remote', 'warn', 'GitHub/GitLab/ADO PRs or plain git'],
      ],
    },
    {
      id: 'local', name: 'Local Markdown', icon: 'MD',
      tagline: 'Offline files + Board composer',
      badges: ['Offline', '0 rate limits', 'Any Git'],
      keySample: '#14',
      cliLabel: null,
      defaultEnv: '',
      defaultRef: '',
      standalone: true,
      caps: [
        ['Close on push', 'Explicit local update', 'ok', 'Updates frontmatter state to closed'],
        ['Approvals', 'Owner local trust', 'ok', 'No untrusted-outsider friction'],
        ['Sub-issues', 'Body notes / TACARDS', 'ok', 'Built-in umbrella tracking'],
        ['Web UI', 'Built into Board', 'ok', 'Create, edit and comment in Board'],
      ],
    },
  ];

  const ADO_PRESETS = {
    Agile: { open: 'New, Active', closed: 'Closed', notPlanned: 'Removed' },
    Basic: { open: 'To Do, Doing', closed: 'Done', notPlanned: 'Done' },
    Scrum: { open: 'New, Approved, Committed', closed: 'Done', notPlanned: 'Removed' },
  };
  const PROVIDER_BY_ID = new Map(PROVIDERS.map((p) => [p.id, p]));
  const STORE = new Map();

  const clone = (o) => JSON.parse(JSON.stringify(o));
  const provOf = (id) => PROVIDER_BY_ID.get(id) || PROVIDERS[0];
  const fillText = (el, txt) => (window.DASH_APP && window.DASH_APP.text ? window.DASH_APP.text.fill(el, txt, null, new Set(), 'notes') : (el.textContent = txt, el));

  function stateOf(repo) {
    if (!STORE.has(repo)) {
      STORE.set(repo, {
        loaded: false, loading: false, isAdmin: false, configured: false, snapKey: '',
        saved: { type: 'github' }, draft: null, authMethod: 'cli', authRef: '', envVar: '', tokenDraft: '',
        authRefs: [], activeCards: 0, activeCardIds: [], detected: null, remoteUrl: null,
        testResult: null, testTime: null, testing: false, detecting: false, saving: false,
        codeTab: 'pack', advOpen: false, armed: false, armTimer: null, error: null, notice: null,
        template: 'Agile', removingRef: null,
      });
    }
    return STORE.get(repo);
  }

  function cleanRemote(url) {
    if (!url || typeof url !== 'string') return '';
    return url.replace(/^https?:\/\/|^ssh:\/\/git@|^git@/, '').replace(/\.git$/, '');
  }

  const TRACKER_DEFAULTS = {
    github: (out) => { out.host ||= 'github.com'; },
    gitlab: (out) => { out.host ||= 'gitlab.com'; if (out.useWorkItems === undefined) out.useWorkItems = true; },
    'azure-devops': (out) => {
      out.workItemType ||= 'Issue';
      out.stateMap = Object.assign({ open: 'New, Active', closed: 'Closed', notPlanned: 'Removed' }, out.stateMap || {});
      if (!Array.isArray(out.markdownFields)) out.markdownFields = ['System.Description'];
    },
    linear: (out) => {
      out.team ||= 'ENG';
      if (out.syncPriority === undefined) out.syncPriority = true;
      out.stateMap = Object.assign({ done: 'Done', canceled: 'Canceled' }, out.stateMap || {});
      out.forge ||= 'auto';
    },
    local: (out) => { out.storage ||= 'state'; out.forge ||= 'none'; },
  };

  function fromTracker(t) {
    const out = clone(t && typeof t === 'object' ? t : { type: 'github' });
    out.type = PROVIDER_BY_ID.has(out.type) ? out.type : 'github';
    TRACKER_DEFAULTS[out.type](out);
    return out;
  }

  function cleanStateMap(src, keys) {
    const sm = {};
    if (src) keys.forEach((k) => { const v = src[k] && String(src[k]).trim(); if (v) sm[k] = v; });
    return Object.keys(sm).length ? sm : null;
  }

  const copyIf = (t, src, keys) => keys.forEach((k) => { if (src[k]) t[k] = src[k]; });
  const copyVis = (t, src) => { if (src.visibility === 'public' || src.visibility === 'private') t.visibility = src.visibility; };

  const PACK_BUILDERS = {
    github(t, d) {
      if (d.host && d.host !== 'github.com') t.host = d.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.closeOnPush === 'boolean') t.closeOnPush = d.closeOnPush;
    },
    gitlab(t, d) {
      if (d.host && d.host !== 'gitlab.com') t.host = d.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.useWorkItems === 'boolean') t.useWorkItems = d.useWorkItems;
    },
    'azure-devops'(t, d) {
      copyIf(t, d, ['org', 'project', 'repo', 'workItemType', 'areaPath', 'authRef']);
      if (Array.isArray(d.markdownFields) && d.markdownFields.length) t.markdownFields = d.markdownFields.filter(Boolean);
      const sm = cleanStateMap(d.stateMap, ['open', 'closed', 'notPlanned']);
      if (sm) t.stateMap = sm;
    },
    linear(t, d) {
      copyIf(t, d, ['team', 'project', 'authRef']);
      if (typeof d.syncPriority === 'boolean') t.syncPriority = d.syncPriority;
      const sm = cleanStateMap(d.stateMap, ['done', 'canceled']);
      if (sm) t.stateMap = sm;
      t.forge = d.forge || 'auto';
    },
    local(t, d) {
      t.storage = d.storage || 'state';
      if (t.storage === 'repo') { t.path = d.path || '.conveyor/issues'; t.autoCommit = !!d.autoCommit; }
      t.forge = d.forge || 'none';
    },
  };

  // Build schema-valid .conveyor/project.json tracker block (never includes secrets or UI-only keys).
  function toPackTracker(d) {
    const t = { type: d.type };
    if (PACK_BUILDERS[d.type]) PACK_BUILDERS[d.type](t, d);
    return t;
  }

  function defaultDraftFor(type, st, repo) {
    const det = st.detected && typeof st.detected === 'object' ? st.detected : {};
    const dt = det.tracker && typeof det.tracker === 'object' ? det.tracker : {};
    const byType = {
      github: () => ({ type, host: dt.type === 'github' ? det.host || 'github.com' : 'github.com', repo: dt.type === 'github' ? dt.repo || det.slug || '' : '' }),
      gitlab: () => ({ type, host: dt.type === 'gitlab' ? det.host || 'gitlab.com' : 'gitlab.com', repo: dt.type === 'gitlab' ? dt.repo || det.slug || '' : '', useWorkItems: true }),
      'azure-devops': () => ({ type, org: dt.org || '', project: dt.project || repo, repo: dt.repo || '', workItemType: 'Issue', markdownFields: ['System.Description'], stateMap: Object.assign({}, ADO_PRESETS.Agile) }),
      linear: () => ({ type, team: 'ENG', syncPriority: true, stateMap: { done: 'Done', canceled: 'Canceled' }, forge: 'auto' }),
      local: () => ({ type, storage: 'state', path: '.conveyor/issues', autoCommit: false, forge: 'none' }),
    };
    return fromTracker((byType[type] || byType.local)());
  }

  function syncAuthFromSaved(st) {
    const p = provOf(st.draft.type);
    const ref = st.draft.authRef || '';
    const found = st.authRefs.find((r) => r.ref === ref);
    if (found) {
      st.authMethod = found.method;
      st.authRef = found.ref;
      st.envVar = found.envVar || p.defaultEnv;
    } else if (st.draft.type === 'local') {
      st.authMethod = 'cli';
      st.authRef = '';
      st.envVar = '';
    } else {
      st.authMethod = p.cliLabel ? 'cli' : 'env';
      st.authRef = ref || '';
      st.envVar = p.defaultEnv;
    }
    st.tokenDraft = '';
  }

  function buildAuthPreview(st) {
    const d = st.draft;
    if (d.type === 'local') return '// No credentials needed for Local Markdown tracker.\n// Everything runs locally with zero tokens or network calls.';
    if (st.authMethod === 'cli') {
      const cli = d.type === 'github' ? 'gh auth token' : d.type === 'gitlab' ? 'glab auth status' : 'az account get-access-token';
      return `// Reuses existing CLI sign-in on the build machine (${cli}).\n// Nothing written to tracker-auth.json.`;
    }
    const p = provOf(d.type);
    const ref = (st.authRef || d.authRef || p.defaultRef).trim();
    const entry = { type: d.type };
    if (d.host) entry.host = d.host;
    if (d.org) entry.org = d.org;
    if (st.authMethod === 'env') {
      entry.method = 'env';
      entry.envVar = (st.envVar || p.defaultEnv).trim();
    } else {
      entry.method = 'token';
      const found = st.authRefs.find((r) => r.ref === ref && r.method === 'token' && r.token);
      if (st.tokenDraft) entry.token = '**** (masked on save; saved to 0600 file only)';
      else if (found) entry.token = `${found.token} (keep existing or enter new token)`;
      else entry.token = '**** (saved to 0600 file only)';
    }
    return JSON.stringify({ version: 1, refs: { [ref]: entry } }, null, 2);
  }

  function isDirty(st) {
    if (!st.draft) return false;
    if (st.tokenDraft.trim()) return true;
    const savedNorm = JSON.stringify(toPackTracker(st.saved));
    const draftNorm = JSON.stringify(toPackTracker(st.draft));
    return savedNorm !== draftNorm;
  }

  function isSwitching(st) {
    return !!st.draft && st.draft.type !== st.saved.type;
  }

  function clearArm(st) {
    if (st.armTimer) { window.clearTimeout(st.armTimer); st.armTimer = null; }
    st.armed = false;
  }

  async function apiJson(url, opts) {
    const res = await window.fetch(url, opts);
    const text = await res.text();
    let data;
    try { data = text ? JSON.parse(text) : {}; } catch { data = { error: text || `HTTP ${res.status}` }; }
    return { ok: res.ok, status: res.status, data, text };
  }

  function snapKeyOf() {
    const d = S && S.d;
    if (!d) return '';
    const belt = Array.isArray(d.beltSteps) ? d.beltSteps.map((x) => `${x.issue}:${x.step}:${x.landed ? 1 : 0}`).join(',') : '';
    const on = Array.isArray(d.onBelt) ? d.onBelt.join(',') : '';
    const rd = S.read == null ? '' : String(S.read);
    return `${d.repo}|${rd}|${d.building ?? ''}|${on}|${belt}`;
  }

  function loadConfig(repo, refresh) {
    const st = stateOf(repo);
    if (st.loading || (st.loaded && !refresh)) return;
    st.loading = true;
    if (!refresh) st.error = null;
    const reqKey = snapKeyOf();
    apiJson(`/api/tracker/config?repo=${encodeURIComponent(repo)}`, { headers: { Accept: 'application/json' } })
      .then((r) => {
        st.loading = false;
        if (!r.ok) {
          if (!refresh) st.error = r.data.error || `Could not read tracker settings (HTTP ${r.status}).`;
          redrawTracker();
          return;
        }
        const d = r.data;
        const keepDraft = !!refresh && isDirty(st);
        st.loaded = true;
        st.snapKey = reqKey || snapKeyOf();
        st.isAdmin = !!d.isAdmin;
        st.configured = !!d.configured;
        st.saved = fromTracker(d.tracker || { type: 'github' });
        st.authRefs = Array.isArray(d.authRefs) ? d.authRefs : [];
        st.activeCards = typeof d.activeCards === 'number' ? d.activeCards : 0;
        st.activeCardIds = Array.isArray(d.activeCardIds) ? d.activeCardIds : [];
        st.detected = d.detected || null;
        st.remoteUrl = d.remoteUrl || null;
        if (!keepDraft) {
          st.draft = clone(st.saved);
          syncAuthFromSaved(st);
        }
        redrawTracker();
      })
      .catch(() => {
        st.loading = false;
        if (!refresh) st.error = 'Could not reach the Board server for tracker settings.';
        redrawTracker();
      });
  }

  function maybeRefreshTracker(repo) {
    const st = stateOf(repo);
    if (!st.loaded || st.loading) return;
    const curKey = snapKeyOf();
    if (!curKey || curKey === st.snapKey) return;
    const curBelt = curKey.split('|').slice(2).join('|');
    const prevBelt = st.snapKey ? st.snapKey.split('|').slice(2).join('|') : '';
    if (st.activeCards > 0 || curBelt !== prevBelt) loadConfig(repo, true);
    else st.snapKey = curKey;
  }

  function redrawTracker(st) {
    if (st && typeof st.onChange === 'function') { st.onChange(); return; }
    if (S && S.ruleSet === 'tracker') { draw('rules', false); relength('rules'); }
  }
  const chipOf = (st, label, tone) => (st && typeof st.chip === 'function' ? st.chip(label, tone) : S.ctx.chip(label, tone));
  const btnOf = (st, h, label, cls, act, title, fn) => {
    if (typeof button === 'function') return button(label, cls, act, title, fn);
    const b = h('button', `btn ${cls || ''}`.trim(), label);
    b.type = 'button'; if (act) b.dataset.act = act; if (title) b.title = title;
    if (fn) b.addEventListener('click', fn);
    return b;
  };

  function runDetect(repo) {
    const st = stateOf(repo);
    if (st.detecting || !st.isAdmin) return;
    st.detecting = true; st.error = null; st.notice = null;
    redrawTracker();
    apiJson('/api/tracker/detect', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ repo }),
    }).then((r) => {
      st.detecting = false;
      if (!r.ok) {
        st.error = r.data.error || `Auto-detect failed (HTTP ${r.status}).`;
      } else {
        st.detected = r.data;
        st.remoteUrl = r.data.remoteUrl || st.remoteUrl;
        const dt = r.data.tracker && r.data.tracker.type ? r.data.tracker.type : 'github';
        st.draft = defaultDraftFor(dt, st, repo);
        syncAuthFromSaved(st);
        clearArm(st);
        st.notice = `Pre-filled ${provOf(dt).name} settings from git remote origin.`;
      }
      redrawTracker();
    }).catch(() => {
      st.detecting = false;
      st.error = 'Auto-detect request failed.';
      redrawTracker();
    });
  }

  function buildAuthPayload(st) {
    const d = st.draft;
    if (d.type === 'local' || st.authMethod === 'cli') return null;
    const p = provOf(d.type);
    const ref = (st.authRef || d.authRef || p.defaultRef).trim();
    if (!ref) return null;
    if (st.authMethod === 'env') {
      return { ref, type: d.type, method: 'env', ...(d.host ? { host: d.host } : {}), ...(d.org ? { org: d.org } : {}), envVar: (st.envVar || p.defaultEnv).trim() };
    }
    if (st.authMethod === 'token' && st.tokenDraft.trim()) {
      return { ref, type: d.type, method: 'token', ...(d.host ? { host: d.host } : {}), ...(d.org ? { org: d.org } : {}), token: st.tokenDraft.trim() };
    }
    return null;
  }

  function runTest(repo) {
    const st = stateOf(repo);
    if (st.testing || !st.isAdmin) return;
    st.testing = true; st.error = null; st.notice = null;
    redrawTracker();
    const body = { repo, tracker: toPackTracker(st.draft) };
    const auth = buildAuthPayload(st);
    if (auth) body.auth = auth;
    apiJson('/api/tracker/test', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(body),
    }).then((r) => {
      st.testing = false;
      if (!r.ok) {
        st.error = r.data.error || `Connection test failed (HTTP ${r.status}).`;
      } else {
        st.testResult = r.data;
        st.testTime = new Date().toLocaleTimeString();
      }
      redrawTracker();
    }).catch(() => {
      st.testing = false;
      st.error = 'Connection test request failed.';
      redrawTracker();
    });
  }

  function finishSave(repo, st, packTracker, r) {
    st.saving = false;
    if (!r.ok) {
      if (r.status === 409 && Array.isArray(r.data.activeCardIds)) {
        st.activeCardIds = r.data.activeCardIds;
        st.activeCards = r.data.activeCardIds.length;
      }
      st.error = r.data.error || `Save failed (HTTP ${r.status}).`;
      redrawTracker();
      return;
    }
    st.saved = fromTracker(r.data.tracker || packTracker);
    st.draft = clone(st.saved);
    st.configured = true;
    st.tokenDraft = '';
    if (Array.isArray(r.data.authRefs)) st.authRefs = r.data.authRefs;
    syncAuthFromSaved(st);
    const pname = provOf(st.saved.type).name;
    if (r.data.switched) {
      const held = typeof r.data.heldIssues === 'number' && r.data.heldIssues > 0 ? ` Held ${r.data.heldIssues} open issue(s).` : '';
      st.notice = `Switched ${repo} to ${pname}.${held}${r.data.heldNote ? ` Note: ${r.data.heldNote}` : ''}`;
    } else {
      st.notice = `Saved ${pname} settings for ${repo}.`;
    }
    redrawTracker();
  }

  function runSave(repo) {
    const st = stateOf(repo);
    if (st.saving || !st.isAdmin || !isDirty(st)) return;
    const switching = isSwitching(st);
    if (switching && st.activeCards > 0) return;
    if (switching && !st.armed) {
      st.armed = true;
      if (st.armTimer) window.clearTimeout(st.armTimer);
      st.armTimer = window.setTimeout(() => { st.armed = false; st.armTimer = null; redrawTracker(); }, ARM_MS);
      redrawTracker();
      return;
    }
    clearArm(st);
    st.saving = true; st.error = null; st.notice = null;
    const packTracker = toPackTracker(st.draft), auth = buildAuthPayload(st);
    if (auth && !packTracker.authRef) packTracker.authRef = auth.ref;
    const body = auth ? { repo, tracker: packTracker, auth } : { repo, tracker: packTracker };
    redrawTracker();
    apiJson('/api/tracker/config', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
    }).then((r) => finishSave(repo, st, packTracker, r)).catch(() => { st.saving = false; st.error = 'Save request failed.'; redrawTracker(); });
  }

  function runDeleteAuth(repo, ref) {
    const st = stateOf(repo);
    if (st.removingRef || !st.isAdmin) return;
    st.removingRef = ref; st.error = null; st.notice = null;
    redrawTracker();
    apiJson(`/api/tracker/auth?ref=${encodeURIComponent(ref)}&repo=${encodeURIComponent(repo)}`, {
      method: 'DELETE',
      headers: { Accept: 'application/json' },
    }).then((r) => {
      st.removingRef = null;
      if (!r.ok) {
        st.error = r.data.error || `Could not remove auth profile ${ref} (HTTP ${r.status}).`;
      } else {
        if (Array.isArray(r.data.authRefs)) st.authRefs = r.data.authRefs;
        st.notice = `Removed auth profile ${ref}.`;
      }
      redrawTracker();
    }).catch(() => {
      st.removingRef = null;
      st.error = `Could not remove auth profile ${ref}.`;
      redrawTracker();
    });
  }

  function makeField(h, labelText, inputEl, hintText, full) {
    const wrap = h('div', full ? 'tracker-field tracker-field-full' : 'tracker-field');
    const lab = h('label', 'tracker-label', labelText);
    wrap.append(lab, inputEl);
    if (hintText) wrap.append(fillText(h('span', 'tracker-hint'), hintText));
    return wrap;
  }

  function syncSaveBar(bar, repo, st) {
    if (!bar || !st.isAdmin) return;
    const note = bar.querySelector('.tracker-save-note');
    const disc = bar.querySelector('[data-act="tracker-discard"]');
    const save = bar.querySelector('[data-act="tracker-save"]');
    if (!note || !save) return;
    const dirty = isDirty(st), switching = isSwitching(st), pname = provOf(st.draft.type).name;
    const oldName = provOf(st.saved.type).name, blocked = switching && st.activeCards > 0;
    if (disc) disc.disabled = !dirty || st.saving;
    delete save.dataset.armed;
    if (!dirty) {
      save.disabled = true;
      save.className = 'btn tracker-btn-primary';
      save.textContent = 'Save tracker settings';
      note.textContent = `Saved configuration active for ${repo} (${pname}).`;
    } else if (blocked) {
      save.disabled = true;
      save.className = 'btn';
      save.textContent = `Blocked: ${st.activeCards} ${st.activeCards === 1 ? 'card' : 'cards'} running`;
      note.textContent = `Cannot switch tracker while cards are running (${st.activeCardIds.join(', ')}). Wait until the belt is idle.`;
    } else if (switching && !st.armed) {
      save.disabled = st.saving;
      save.className = 'btn btn-warn';
      save.textContent = `Switch to ${pname}…`;
      note.textContent = `Switching from ${oldName} to ${pname}: existing open issues in ${pname} will start Held.`;
    } else if (switching && st.armed) {
      save.disabled = st.saving;
      save.className = 'btn tracker-btn-ok';
      save.dataset.armed = 'tracker-switch';
      save.textContent = `Confirm switch to ${pname} (holds existing issues)`;
      note.textContent = `Click again to confirm. Updates .conveyor/project.json and holds ${pname}'s current open issues.`;
    } else {
      save.disabled = st.saving;
      save.className = 'btn tracker-btn-primary';
      save.textContent = st.saving ? 'Saving…' : 'Save tracker settings';
      note.textContent = `Unsaved changes for ${repo}. Ready to save.`;
    }
  }

  function syncLive(el, repo, st) {
    if (st && typeof st.onInput === 'function') { st.onInput(el); return; }
    const root = el && el.closest ? el.closest('.tracker-set') : null;
    if (!root) return;
    const pre = root.querySelector('.tracker-code-block');
    if (pre) pre.textContent = st.codeTab === 'pack' ? JSON.stringify({ tracker: toPackTracker(st.draft) }, null, 2) : buildAuthPreview(st);
    syncSaveBar(root.querySelector('.tracker-save-bar'), repo, st);
  }

  function textInput(h, repo, st, act, val, placeholder, disabled, onVal, type) {
    const inp = h('input', 'field tracker-input');
    inp.type = type || 'text';
    inp.value = val || '';
    inp.placeholder = placeholder || '';
    inp.disabled = !!disabled;
    inp.dataset.act = act;
    inp.addEventListener('input', () => { onVal(inp.value); syncLive(inp, repo, st); });
    return inp;
  }

  function selectInput(h, repo, st, act, opts, val, disabled, onVal) {
    const sel = h('select', 'field tracker-input');
    sel.disabled = !!disabled;
    sel.dataset.act = act;
    opts.forEach(([v, label]) => {
      const o = h('option', null, label);
      o.value = v;
      o.selected = v === val;
      sel.append(o);
    });
    sel.addEventListener('change', () => { onVal(sel.value); syncLive(sel, repo, st); });
    return sel;
  }

  function authControls(h, repo, st, logins) {
    const d = st.draft, p = provOf(d.type);
    const box = h('div', 'tracker-form-grid tracker-auth-block');
    if (d.type === 'local') {
      box.append(makeField(h, 'Account', h('span', 'tracker-hint', 'No account is needed for Local issues.'), null, true));
      return box;
    }
    if (!st.isAdmin) {
      const refEntry = st.authRefs.find((r) => r.ref === d.authRef);
      const summary = refEntry
        ? `${refEntry.ref} (${refEntry.method}${refEntry.token ? `, ${refEntry.token}` : refEntry.envVar ? `, ${refEntry.envVar}` : ''})`
        : d.authRef ? `${d.authRef} (profile not found on host)` : p.cliLabel ? 'Host CLI sign-in' : 'Configured on build host';
      box.append(makeField(h, 'Authentication (read-only)', h('span', 'tracker-readonly', summary), 'Sign in as an admin to edit credentials.', true));
      return box;
    }
    appendAuthMethods(h, repo, st, logins, box);
    if (st.authMethod === 'saved') return box;
    if (st.authMethod === 'cli') {
      box.append(makeField(h, 'CLI session', h('span', 'tracker-hint', 'Uses the signed-in CLI session already configured on the build machine. No token needed.'), null, true));
      return box;
    }
    const hint = st.authMethod === 'token' ? 'Written as `authRef` in `.conveyor/project.json` — no secret committed.' : null;
    box.append(makeField(h, 'Credential profile name', textInput(h, repo, st, 'tracker-auth-ref', st.authRef || d.authRef, logins ? logins.proposal : p.defaultRef, false,
      (v) => { st.authRef = v; st.draft.authRef = v; clearArm(st); }), hint));
    if (st.authMethod === 'token') {
      box.append(makeField(h, 'Personal Access Token / API Key', textInput(h, repo, st, 'tracker-token-input', st.tokenDraft, 'Paste token (saved to 0600 file only)', false, (v) => { st.tokenDraft = v; clearArm(st); }, 'password'), 'Never echoed back to the browser after saving.'));
    } else {
      box.append(makeField(h, 'Environment variable on build host', textInput(h, repo, st, 'tracker-auth-env', st.envVar, p.defaultEnv, false, (v) => { st.envVar = v; clearArm(st); })));
    }
    return box;
  }

  function appendAuthMethods(h, repo, st, logins, box) {
    const d = st.draft, p = provOf(d.type);
    const seg = h('div', 'tracker-seg');
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', 'Authentication method');
    const newMethods = [['token', 'Local token store (0600)'], ['env', 'Environment variable']];
    const methods = p.cliLabel ? [['cli', p.cliLabel]] : [];
    if (logins) methods.push(['saved', 'Use a saved login'], ['new', 'Save a new login']);
    else methods.push(...newMethods);
    methods.forEach(([m, label]) => {
      const selected = m === 'new' ? ['token', 'env'].includes(st.authMethod) : st.authMethod === m;
      const b = btnOf(st, h, label, 'btn-quiet tracker-seg-btn', `tracker-auth-${m}`, label, () => {
        if (logins && selected) return;
        st.authMethod = m === 'new' ? 'token' : m;
        if (m === 'cli') { st.tokenDraft = ''; st.authRef = ''; delete st.draft.authRef; }
        else if (logins) {
          st.authRef = m === 'saved' ? logins.saved[0] : logins.proposal;
          st.draft.authRef = st.authRef;
          st.tokenDraft = '';
        } else {
          if (m === 'env') st.tokenDraft = '';
          if (!st.authRef) { st.authRef = d.authRef || p.defaultRef; st.draft.authRef = st.authRef; }
        }
        clearArm(st);
        if (st.clearTestOnChange) { st.testResult = null; st.testTime = null; }
        redrawTracker(st);
      });
      if (m === 'saved') b.disabled = !logins.saved.length;
      if (m === 'new') b.disabled = !logins.proposal;
      b.setAttribute('aria-pressed', String(selected));
      seg.append(b);
    });
    box.append(makeField(h, 'Authentication method (stored locally on build machine)', seg, null, true));
    if (logins && ['token', 'env'].includes(st.authMethod)) {
      box.append(makeField(h, 'Save as', selectInput(h, repo, st, 'tracker-login-method', newMethods, st.authMethod, false,
        (v) => { st.authMethod = v; st.tokenDraft = ''; redrawTracker(st); })));
    }
  }

  function renderConnection(h, repo, st) {
    const d = st.draft, ro = !st.isAdmin;
    const grid = h('div', 'tracker-form-grid');
    if (d.type === 'github') {
      grid.append(
        makeField(h, 'GitHub host', textInput(h, repo, st, 'tracker-host', d.host, 'github.com', ro, (v) => { d.host = v; clearArm(st); }), 'Leave as `github.com` or enter your GitHub Enterprise Server hostname.'),
        makeField(h, 'Repository (owner/name)', textInput(h, repo, st, 'tracker-repo', d.repo, 'owner/repository', ro, (v) => { d.repo = v; clearArm(st); }), 'Auto-resolved from `origin` if left blank.'),
      );
    } else if (d.type === 'gitlab') {
      grid.append(
        makeField(h, 'GitLab host', textInput(h, repo, st, 'tracker-host', d.host, 'gitlab.com', ro, (v) => { d.host = v; clearArm(st); }), 'Supports GitLab.com and Self-Hosted instances.'),
        makeField(h, 'Project path', textInput(h, repo, st, 'tracker-repo', d.repo, 'group/subgroup/repo', ro, (v) => { d.repo = v; clearArm(st); }), 'Full namespace path, such as `platform/core/infra-api`.'),
      );
    } else if (d.type === 'azure-devops') {
      grid.append(
        makeField(h, 'Organization (or server URL)', textInput(h, repo, st, 'tracker-org', d.org, 'contoso', ro, (v) => { d.org = v; clearArm(st); }), 'From `https://dev.azure.com/<org>/<project>`.'),
        makeField(h, 'Project name', textInput(h, repo, st, 'tracker-project', d.project, 'billing', ro, (v) => { d.project = v; clearArm(st); })),
      );
    } else if (d.type === 'linear') {
      grid.append(
        makeField(h, 'Linear Team key', textInput(h, repo, st, 'tracker-team', d.team, 'ENG', ro, (v) => { d.team = v; clearArm(st); }), `Issues show as \`${d.team || 'ENG'}-42\` with team number \`42\` internally.`),
        makeField(h, 'Filter by Linear Project (optional)', textInput(h, repo, st, 'tracker-project', d.project, 'All issues in team', ro, (v) => { d.project = v; clearArm(st); })),
      );
    } else {
      const seg = h('div', 'tracker-seg');
      [['state', 'State folder (<state>/local-issues)'], ['repo', 'Inside repository (.conveyor/issues/)']].forEach(([val, label]) => {
        const b = btnOf(st, h, label, 'btn-quiet tracker-seg-btn', `tracker-storage-${val}`, label, () => {
          if (ro) return;
          d.storage = val;
          if (val === 'repo' && !d.path) d.path = '.conveyor/issues';
          clearArm(st);
          redrawTracker(st);
        });
        b.disabled = ro;
        b.setAttribute('aria-pressed', String((d.storage || 'state') === val));
        seg.append(b);
      });
      grid.append(makeField(h, 'Where local issues are stored', seg, 'Both modes support Markdown issues, sequential #N IDs, and labels.', true));
      if (d.storage === 'repo') {
        grid.append(
          makeField(h, 'Folder path in repository', textInput(h, repo, st, 'tracker-path', d.path, '.conveyor/issues', ro, (v) => { d.path = v; clearArm(st); })),
          makeField(h, 'Commit issue state updates on land', selectInput(h, repo, st, 'tracker-autocommit', [['false', 'Leave uncommitted'], ['true', 'Update issue file in landing commit']], String(!!d.autoCommit), ro, (v) => { d.autoCommit = v === 'true'; clearArm(st); })),
        );
      }
    }
    return grid;
  }

  function renderAdvanced(h, repo, st) {
    const d = st.draft, ro = !st.isAdmin;
    const det = h('details', 'tracker-adv');
    det.open = !!st.advOpen;
    det.addEventListener('toggle', () => { st.advOpen = det.open; });
    const sum = h('summary', null, 'Advanced mapping & defaults');
    const chipTxt = d.type === 'azure-devops' ? `${st.template} workflow` : d.type === 'linear' ? `Done: ${(d.stateMap && d.stateMap.done) || 'Done'}` : d.type === 'local' ? 'Zero network calls' : 'Defaults active';
    sum.append(chipOf(st, chipTxt, 'quiet'));
    const body = h('div', 'tracker-adv-body tracker-form-grid');
    if (d.type === 'github') {
      body.append(
        makeField(h, 'Visibility hint', selectInput(h, repo, st, 'tracker-vis', [['', 'Auto from GitHub visibility'], ['public', 'Always public privacy check'], ['private', 'Private']], d.visibility || '', ro, (v) => { d.visibility = v || undefined; clearArm(st); })),
        makeField(h, 'Close on push', selectInput(h, repo, st, 'tracker-cop', [['', 'Auto'], ['true', 'Yes'], ['false', 'No']], typeof d.closeOnPush === 'boolean' ? String(d.closeOnPush) : '', ro, (v) => { d.closeOnPush = v === '' ? undefined : v === 'true'; clearArm(st); })),
      );
    } else if (d.type === 'gitlab') {
      body.append(
        makeField(h, 'Sub-issue splits', selectInput(h, repo, st, 'tracker-wi', [['true', 'Use Work Item Tasks'], ['false', 'Use body-note links only']], String(d.useWorkItems !== false), ro, (v) => { d.useWorkItems = v === 'true'; clearArm(st); })),
        makeField(h, 'Visibility hint', selectInput(h, repo, st, 'tracker-vis', [['', 'Auto from GitLab visibility'], ['public', 'Always public privacy check'], ['private', 'Private']], d.visibility || '', ro, (v) => { d.visibility = v || undefined; clearArm(st); })),
      );
    } else if (d.type === 'azure-devops') {
      const sm = d.stateMap || (d.stateMap = Object.assign({}, ADO_PRESETS.Agile));
      body.append(
        makeField(h, 'Process template preset', selectInput(h, repo, st, 'tracker-ado-preset', [['Agile', 'Agile (New / Active -> Closed / Removed)'], ['Basic', 'Basic (To Do / Doing -> Done)'], ['Scrum', 'Scrum (New / Approved / Committed -> Done / Removed)']], st.template, ro, (v) => { st.template = v; d.stateMap = Object.assign({}, ADO_PRESETS[v]); clearArm(st); redrawTracker(st); })),
        makeField(h, 'Work item type', textInput(h, repo, st, 'tracker-wit', d.workItemType, 'Issue', ro, (v) => { d.workItemType = v; clearArm(st); })),
        makeField(h, 'Open states (comma-separated)', textInput(h, repo, st, 'tracker-sm-open', sm.open, 'New, Active', ro, (v) => { sm.open = v; clearArm(st); })),
        makeField(h, 'Closed state', textInput(h, repo, st, 'tracker-sm-closed', sm.closed, 'Closed', ro, (v) => { sm.closed = v; clearArm(st); })),
        makeField(h, 'Not-planned state', textInput(h, repo, st, 'tracker-sm-np', sm.notPlanned, 'Removed', ro, (v) => { sm.notPlanned = v; clearArm(st); })),
        makeField(h, 'Area path filter (optional)', textInput(h, repo, st, 'tracker-area-path', d.areaPath, 'billing\\Core', ro, (v) => { d.areaPath = v; clearArm(st); })),
        makeField(h, 'Description & comment format', selectInput(h, repo, st, 'tracker-md-fields', [['on', 'Markdown on write + auto-convert legacy HTML on read'], ['off', 'Legacy HTML compatibility']], Array.isArray(d.markdownFields) && d.markdownFields.length ? 'on' : 'off', ro, (v) => { d.markdownFields = v === 'on' ? ['System.Description'] : []; clearArm(st); }), null, true),
      );
    } else if (d.type === 'linear') {
      const sm = d.stateMap || (d.stateMap = { done: 'Done', canceled: 'Canceled' });
      body.append(
        makeField(h, 'Completed state name', textInput(h, repo, st, 'tracker-sm-done', sm.done, 'Done', ro, (v) => { sm.done = v; clearArm(st); })),
        makeField(h, 'Canceled state name', textInput(h, repo, st, 'tracker-sm-canceled', sm.canceled, 'Canceled', ro, (v) => { sm.canceled = v; clearArm(st); })),
        makeField(h, 'Priority mapping', selectInput(h, repo, st, 'tracker-sync-prio', [['true', 'Map Urgent/High/Medium/Low to P0/P1/P2/P3'], ['false', 'Use explicit P0/P1/P2 labels only']], String(d.syncPriority !== false), ro, (v) => { d.syncPriority = v === 'true'; clearArm(st); }), null, true),
      );
    } else {
      body.append(makeField(h, 'Local trust', h('span', 'tracker-hint', 'Local Markdown issues are always trusted as owner-authored with zero API rate limits.'), null, true));
    }
    det.append(sum, body);
    return det;
  }

  function renderAuthProfiles(h, repo, st) {
    if (!st.authRefs.length) return null;
    const card = h('div', 'tracker-auth-profiles');
    card.append(h('div', 'tracker-subhead', 'Saved machine-local auth profiles (tracker-auth.json)'));
    const listEl = h('div', 'tracker-profile-list');
    st.authRefs.forEach((item) => {
      const row = h('div', 'tracker-profile-row');
      const info = h('div', 'tracker-profile-info');
      info.append(
        h('code', null, item.ref),
        S.ctx.chip(item.type, 'quiet'),
        h('span', 'tracker-hint', item.method === 'token' ? `token ${item.token || '****'}` : item.method === 'env' ? `env ${item.envVar}` : 'CLI login'),
      );
      row.append(info);
      if (st.isAdmin) {
        const rm = button(st.removingRef === item.ref ? 'Removing…' : 'Remove', 'btn-quiet', `tracker-auth-remove-${item.ref}`, `Remove unused auth profile ${item.ref}`, () => runDeleteAuth(repo, item.ref));
        rm.disabled = !!st.removingRef;
        row.append(rm);
      }
      listEl.append(row);
    });
    card.append(listEl);
    return card;
  }

  function renderTestBox(h, repo, st) {
    const box = h('div', 'tracker-test-box');
    const head = h('div', 'tracker-test-head');
    const title = h('div');
    title.append(h('strong', null, 'Connection verification'), h('span', 'tracker-hint tracker-ts', st.testing ? 'Running tracker test…' : st.testTime ? `Last checked ${st.testTime}` : 'Not checked yet'));
    head.append(title);
    if (st.isAdmin) {
      const onTest = typeof st.onTest === 'function' ? st.onTest : () => runTest(repo);
      const btn = btnOf(st, h, st.testing ? 'Testing…' : 'Test connection', 'tracker-btn-primary', 'tracker-test', 'Test tracker connection without saving', onTest);
      btn.disabled = st.testing;
      head.append(btn);
    }
    box.append(head);
    if (st.testError) {
      const er = h('div', 'tracker-banner tracker-banner-bad', st.testError);
      er.setAttribute('role', 'alert');
      box.append(er);
    }
    if (st.showTestOk && st.testResult && st.testResult.ok) {
      const ok = h('p', 'tracker-banner tracker-banner-ok pw-test-ok', 'Connection works');
      ok.setAttribute('role', 'status');
      box.append(ok);
    }
    const checks = st.testResult && Array.isArray(st.testResult.checks) ? st.testResult.checks : [];
    if (checks.length) {
      const listEl = h('div', 'tracker-test-list');
      checks.forEach((c) => {
        const item = h('div', 'tracker-test-item');
        item.append(chipOf(st, c.ok ? 'OK' : 'Fail', c.ok ? 'ok' : 'bad'));
        const txt = h('div');
        txt.append(h('strong', null, c.name), h('span', null, c.detail || ''));
        item.append(txt);
        listEl.append(item);
      });
      box.append(listEl);
    }
    return box;
  }

  function renderCapabilities(h, st) {
    const prov = provOf(st.draft.type);
    const sec = h('section', 'rules-group rules-card tracker-card');
    const head = h('div', 'tracker-card-head');
    const hleft = h('div');
    hleft.append(h('h5', 'rules-group-name', `3. How Conveyor behaves with ${prov.name}`), h('p', 'tracker-desc', 'Conveyor adapts close-on-push, approvals, and sub-issues to this tracker.'));
    head.append(hleft, S.ctx.chip(`Issue format: ${prov.keySample}`, 'info'));
    const grid = h('div', 'tracker-cap-grid');
    prov.caps.forEach(([k, v, tone, note]) => {
      const item = h('div', 'tracker-cap-item');
      item.append(h('div', 'tracker-cap-k', k));
      const val = h('div', 'tracker-cap-v');
      const dot = h('span', `tracker-dot tracker-dot-${tone}`);
      dot.setAttribute('aria-hidden', 'true');
      val.append(dot, v);
      item.append(val, h('div', 'tracker-cap-note', note));
      grid.append(item);
    });
    sec.append(head, grid);
    if (prov.standalone) {
      const fp = h('div', 'tracker-forge-pair');
      const top = h('div', 'tracker-card-head');
      const fl = h('div');
      fl.append(h('strong', null, 'Git Forge pairing'), h('p', 'tracker-desc', 'Choose whether Conveyor also opens Pull Requests on your git remote.'));
      const seg = h('div', 'tracker-seg');
      [['auto', 'Auto from git remote'], ['none', 'Plain Git push only (Main)']].forEach(([v, label]) => {
        const b = button(label, 'btn-quiet tracker-seg-btn', `tracker-forge-${v}`, label, () => { if (!st.isAdmin) return; st.draft.forge = v; clearArm(st); redrawTracker(); });
        b.disabled = !st.isAdmin;
        b.setAttribute('aria-pressed', String((st.draft.forge || (st.draft.type === 'linear' ? 'auto' : 'none')) === v));
        seg.append(b);
      });
      top.append(fl, seg);
      fp.append(top, h('span', 'tracker-hint mono', st.draft.forge === 'none' ? 'Landing pushes commits directly to main. No Pull Requests or forge statuses are created.' : `Uses ${st.remoteUrl || 'origin'} for Pull Requests and repository visibility checks.`));
      sec.append(fp);
    }
    return sec;
  }

  function renderPreview(h, st) {
    const sec = h('section', 'rules-group rules-card tracker-card');
    const head = h('div', 'tracker-card-head');
    const hl = h('div');
    hl.append(h('h5', 'rules-group-name', 'Files written on save'), fillText(h('p', 'tracker-desc'), 'Team-shared coordinates go in `.conveyor/project.json`. Credentials stay local.'));
    const seg = h('div', 'tracker-seg');
    [['pack', '.conveyor/project.json'], ['auth', '~/.config/conveyor/tracker-auth.json (0600)']].forEach(([v, label]) => {
      const b = button(label, 'btn-quiet tracker-seg-btn', `tracker-code-${v}`, `Preview ${label}`, () => { st.codeTab = v; redrawTracker(); });
      b.setAttribute('aria-pressed', String(st.codeTab === v));
      seg.append(b);
    });
    head.append(hl, seg);
    const pre = h('pre', 'tracker-code-block');
    pre.textContent = st.codeTab === 'pack' ? JSON.stringify({ tracker: toPackTracker(st.draft) }, null, 2) : buildAuthPreview(st);
    sec.append(head, pre);
    return sec;
  }

  function renderSaveBar(h, repo, st) {
    const bar = h('div', 'tracker-save-bar');
    const note = h('div', 'tracker-save-note');
    if (!st.isAdmin) {
      note.textContent = `Read-only view for ${repo}. Only an admin can modify issue tracker settings.`;
      bar.append(note);
      return bar;
    }
    const actions = h('div', 'tracker-save-actions');
    const disc = button('Discard', 'btn', 'tracker-discard', 'Discard unsaved tracker changes', () => {
      st.draft = clone(st.saved);
      syncAuthFromSaved(st);
      clearArm(st);
      st.error = null; st.notice = null;
      redrawTracker();
    });
    const save = button('Save tracker settings', 'btn tracker-btn-primary', 'tracker-save', 'Save tracker settings', () => runSave(repo));
    actions.append(disc, save);
    bar.append(note, actions);
    syncSaveBar(bar, repo, st);
    return bar;
  }

  function renderBanners(h, repo, st, set) {
    if (st.error) { const er = h('div', 'tracker-banner tracker-banner-bad'); er.setAttribute('role', 'alert'); er.textContent = st.error; set.append(er); }
    if (st.notice) { const ok = h('div', 'tracker-banner tracker-banner-ok'); ok.setAttribute('role', 'status'); ok.textContent = st.notice; set.append(ok); }
    if (st.activeCards > 0) {
      const warn = h('div', 'tracker-banner tracker-banner-warn');
      warn.textContent = `${repo} has ${st.activeCards} ${st.activeCards === 1 ? 'card' : 'cards'} running (${st.activeCardIds.join(', ')}). Switching issue tracker waits until the belt is idle.`;
      set.append(warn);
    }
  }

  function renderProviderCard(h, repo, st, p) {
    const picked = st.draft.type === p.id;
    const card = h('button', picked ? 'tracker-prov-card is-picked' : 'tracker-prov-card');
    card.type = 'button';
    card.dataset.act = `tracker-pick-${p.id}`;
    card.setAttribute('role', 'radio');
    card.setAttribute('aria-checked', String(picked));
    card.disabled = !st.isAdmin && !picked;
    const top = h('div', 'tracker-prov-top');
    top.append(h('span', 'tracker-prov-icon', p.icon));
    if (st.saved && st.saved.type === p.id) top.append(chipOf(st, st.configured ? 'Active' : 'Active (default)', 'ok'));
    const badges = h('div', 'tracker-prov-badges');
    p.badges.forEach((b) => badges.append(h('span', 'tracker-mini-badge', b)));
    card.append(top, h('div', 'tracker-prov-name', p.name), h('div', 'tracker-prov-tag', p.tagline), badges);
    card.addEventListener('click', () => {
      if (!st.isAdmin || st.draft.type === p.id) return;
      st.draft = st.saved && p.id === st.saved.type ? clone(st.saved) : defaultDraftFor(p.id, st, repo);
      syncAuthFromSaved(st); clearArm(st); st.testResult = null; st.testTime = null; redrawTracker(st);
    });
    return card;
  }

  function renderStep1(h, repo, st) {
    const s1 = h('section', 'rules-group rules-card tracker-card');
    const s1h = h('div', 'tracker-card-head'), s1l = h('div');
    s1l.append(h('h5', 'rules-group-name', '1. Choose issue tracker'), h('p', 'tracker-desc', `Pick where Conveyor reads issues, posts comments, and closes work for ${repo}.`));
    s1h.append(s1l);
    if (st.isAdmin) {
      const db = button(st.detecting ? 'Detecting…' : 'Auto-detect from git remote', 'btn', 'tracker-detect', 'Detect issue tracker from git remote origin', () => runDetect(repo));
      db.disabled = st.detecting;
      s1h.append(db);
    }
    s1.append(s1h);
    if (st.detected && st.detected.provider) {
      const bar = h('div', 'tracker-detect-bar');
      const detTxt = st.detected.slug ? `${st.detected.host || ''}/${st.detected.slug} (${st.detected.provider})` : st.detected.provider;
      bar.append(fillText(h('span'), `Detected from \`origin\`: ${detTxt}`));
      if (st.isAdmin) {
        bar.append(button('Use detected settings', 'btn', 'tracker-apply-detect', 'Pre-fill detected tracker settings', () => {
          const dt = st.detected.tracker && st.detected.tracker.type ? st.detected.tracker.type : 'github';
          st.draft = defaultDraftFor(dt, st, repo); syncAuthFromSaved(st); clearArm(st); redrawTracker();
        }));
      }
      s1.append(bar);
    }
    const grid = h('div', 'tracker-provider-grid');
    grid.setAttribute('role', 'radiogroup');
    grid.setAttribute('aria-label', 'Issue tracker provider');
    PROVIDERS.forEach((p) => grid.append(renderProviderCard(h, repo, st, p)));
    s1.append(grid);
    return s1;
  }

  function renderStep2(h, repo, st) {
    const s2 = h('section', 'rules-group rules-card tracker-card');
    const s2h = h('div', 'tracker-card-head'), s2l = h('div');
    s2l.append(h('h5', 'rules-group-name', '2. Connection & credentials'), h('p', 'tracker-desc', 'Configure where issues live and how the build machine authenticates.'));
    s2h.append(s2l, S.ctx.chip(st.draft.type === 'local' ? 'No credentials required' : 'Secrets stay local (0600)', 'quiet'));
    s2.append(s2h, renderConnection(h, repo, st), authControls(h, repo, st), renderAdvanced(h, repo, st));
    const profiles = renderAuthProfiles(h, repo, st);
    if (profiles) s2.append(profiles);
    s2.append(renderTestBox(h, repo, st));
    return s2;
  }

  function rulesTracker(h) {
    const repo = S && S.d ? S.d.repo : null;
    const set = h('section', 'rules-set tracker-set');
    set.dataset.set = 'tracker';
    if (!repo) {
      set.append(h('h4', 'rules-set-name', 'Issue tracker'), h('p', 'rules-set-what', 'Select a project to view or edit its issue tracker.'));
      return set;
    }
    const st = stateOf(repo);
    if (!st.loaded && !st.loading && !st.error && S.ruleSet === 'tracker') loadConfig(repo, false);
    else if (S.ruleSet === 'tracker') maybeRefreshTracker(repo);
    if (!st.draft) st.draft = fromTracker(st.saved);
    const head = h('div', 'tracker-head'), hl = h('div');
    hl.append(h('h4', 'rules-set-name', `Issue tracker: ${repo}`), fillText(h('p', 'rules-set-what'), 'Each project chooses its own tracker. Coordinates live in `.conveyor/project.json`; secrets stay local.'));
    head.append(hl, st.remoteUrl ? S.ctx.chip(`origin: ${cleanRemote(st.remoteUrl)}`, 'info') : S.ctx.chip(provOf(st.saved.type).name, 'quiet'));
    set.append(head);
    if (st.loading && !st.loaded) { set.append(h('p', 'tracker-hint', `Loading tracker settings for ${repo}…`)); return set; }
    renderBanners(h, repo, st, set);
    set.append(renderStep1(h, repo, st), renderStep2(h, repo, st), renderCapabilities(h, st), renderPreview(h, st), renderSaveBar(h, repo, st));
    return set;
  }

  function ensureTrackerLoaded(repo) {
    if (!repo) return;
    const st = stateOf(repo);
    if (!st.loaded && !st.loading && !st.error) loadConfig(repo, false);
    else maybeRefreshTracker(repo);
  }

  window.DASH_APP.part('rules-tracker', (shared) => {
    ({ S, ARM_MS, button, draw, relength } = shared);
    return { rulesTracker, ensureTrackerLoaded, trackerToPack: toPackTracker,
      trackerForm: { PROVIDERS, provOf, fromTracker, defaultDraftFor, syncAuthFromSaved, toPackTracker, buildAuthPayload, renderProviderCard, renderConnection, authControls, makeField, selectInput, renderAdvanced, renderTestBox, clearArm, apiJson } };
  });
})();
