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
  let PROVIDERS, ADO_PRESETS, PROVIDER_BY_ID;
  let jiraDeployOf, savedJiraAuth, validateJiraQueueFilter, syncJiraHints, isLabelWarning, renderJiraTestBanner, renderJiraConnection;
  let toPackTracker, renderCapabilities, renderPreview;
  const STORE = new Map();

  const clone = (o) => JSON.parse(JSON.stringify(o));
  const provOf = (id) => PROVIDER_BY_ID.get(id) || PROVIDERS[0];
  const fillText = (el, txt) => (window.DASH_APP && window.DASH_APP.text ? window.DASH_APP.text.fill(el, txt, null, new Set(), 'notes') : (el.textContent = txt, el));

  function stateOf(repo) {
    if (!STORE.has(repo)) {
      STORE.set(repo, {
        loaded: false, loading: false, isAdmin: false, configured: false, snapKey: '',
        saved: { type: 'github' }, draft: null, authMethod: 'cli', authRef: '', envVar: '', tokenDraft: '',
        jiraDeploy: 'cloud', authUser: '',
        authRefs: [], activeCards: 0, activeCardIds: [], detected: null, remoteUrl: null,
        testResult: null, testTime: null, testing: false, detecting: false, saving: false,
        codeTab: 'pack', advOpen: false, armed: false, armTimer: null, error: null, notice: null,
        removingRef: null,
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
      out.stateMap = { ...ADO_PRESETS.Agile, ...out.stateMap };
      if (!Array.isArray(out.markdownFields)) out.markdownFields = ['System.Description'];
    },
    linear: (out) => {
      out.team ||= 'ENG';
      if (out.syncPriority === undefined) out.syncPriority = true;
      out.stateMap = Object.assign({ done: 'Done', canceled: 'Canceled' }, out.stateMap || {});
      out.forge ||= 'auto';
    },
    jira: (out) => {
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

  function startFb(btn, key, repo, running, done) {
    if (!window.ACT_FEEDBACK || !btn) return null;
    btn.dataset.focus = key;
    return window.ACT_FEEDBACK.start({ key, focus: key, btn, repo, page: 'Issue tracker', dest: 'rules', sub: '', running, done, onDraw: () => redrawTracker() });
  }
  const fbKeyOf = (repo, name) => `tracker:${repo}:${name}`;
  const testFbKey = (repo, st) => st.fbKey || (repo ? fbKeyOf(repo, 'test') : 'pw:tracker-test');

  function defaultDraftFor(type, st, repo) {
    const det = st.detected && typeof st.detected === 'object' ? st.detected : {};
    const dt = det.tracker && typeof det.tracker === 'object' ? det.tracker : {};
    const byType = {
      github: () => ({ type, host: dt.type === 'github' ? det.host || 'github.com' : 'github.com', repo: dt.type === 'github' ? dt.repo || det.slug || '' : '' }),
      gitlab: () => ({ type, host: dt.type === 'gitlab' ? det.host || 'gitlab.com' : 'gitlab.com', repo: dt.type === 'gitlab' ? dt.repo || det.slug || '' : '', useWorkItems: true }),
      'azure-devops': () => ({ type, org: dt.org || '', project: dt.project || repo, repo: dt.repo || '', workItemType: 'Issue', markdownFields: ['System.Description'], stateMap: Object.assign({}, ADO_PRESETS.Agile) }),
      linear: () => ({ type, team: 'ENG', syncPriority: true, stateMap: { done: 'Done', canceled: 'Canceled' }, forge: 'auto' }),
      jira: () => ({ type, host: '', project: '', stateMap: { done: 'Done', canceled: 'Canceled' }, forge: 'auto' }),
      local: () => ({ type, storage: 'state', path: '.conveyor/issues', autoCommit: false, forge: 'none' }),
    };
    return fromTracker((byType[type] || byType.local)());
  }

  function savedAuth(tracker, refs) {
    const p = provOf(tracker.type);
    const authRef = tracker.authRef || '';
    const found = refs.find((r) => r.ref === authRef);
    const jira = tracker.type === 'jira' ? savedJiraAuth(tracker, refs) : { jiraDeploy: 'cloud', authUser: '' };
    if (found) return { authRef, authMethod: found.method, envVar: found.envVar || p.defaultEnv, ...jira };
    if (tracker.type === 'local') return { authRef: '', authMethod: 'cli', envVar: '', ...jira };
    return { authRef, authMethod: p.cliLabel ? 'cli' : 'env', envVar: p.defaultEnv, ...jira };
  }

  function syncAuthFromSaved(st) {
    Object.assign(st, savedAuth(st.draft, st.authRefs));
    st.tokenDraft = '';
  }

  function savedToken(st, ref) {
    return st.authRefs.find((r) => r.ref === ref && r.type === st.draft.type && r.method === 'token' && r.token);
  }

  function jiraAuthMetaDirty(st) {
    if (!st || !st.draft || st.draft.type !== 'jira') return false;
    const found = savedToken(st, st.draft.authRef);
    if (!found) return false;
    const refBase = st.saved && st.saved.type === 'jira' && st.saved.authRef === st.draft.authRef ? st.saved : st.draft;
    const savedMeta = savedJiraAuth(refBase, st.authRefs);
    const curDeploy = jiraDeployOf(st);
    const curUser = curDeploy === 'cloud' ? (st.authUser || '').trim() : '';
    return curDeploy !== savedMeta.jiraDeploy || curUser !== savedMeta.authUser;
  }

  function needsToken(st) {
    if (st.authMethod !== 'token' || st.tokenDraft.trim()) return false;
    return !savedToken(st, st.draft.authRef) || jiraAuthMetaDirty(st);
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
    if (d.type === 'jira' && jiraDeployOf(st) === 'cloud' && (st.authUser || '').trim()) entry.user = st.authUser.trim();
    if (st.authMethod === 'env') {
      entry.method = 'env';
      entry.envVar = (st.envVar || p.defaultEnv).trim();
    } else {
      entry.method = 'token';
      const found = savedToken(st, ref);
      if (st.tokenDraft.trim()) entry.token = '**** (masked on save; saved to 0600 file only)';
      else if (found && !jiraAuthMetaDirty(st)) entry.token = `${found.token} (keep existing or enter new token)`;
      else entry.token = '**** (saved to 0600 file only)';
    }
    return JSON.stringify({ version: 1, refs: { [ref]: entry } }, null, 2);
  }

  function isDirty(st) {
    if (!st.draft) return false;
    if (st.tokenDraft.trim()) return true;
    const auth = savedAuth(st.saved, st.authRefs);
    if (st.authMethod !== auth.authMethod || st.envVar !== auth.envVar) return true;
    if (st.draft.type === 'jira' && st.saved.type === 'jira') {
      const curUser = jiraDeployOf(st) === 'cloud' ? (st.authUser || '').trim() : '';
      if (jiraDeployOf(st) !== auth.jiraDeploy || curUser !== auth.authUser) return true;
    }
    const savedNorm = JSON.stringify(toPackTracker(st.saved, st.saved));
    const draftNorm = JSON.stringify(toPackTracker(st.draft, st.saved));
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
    return `${d.repo}|${d.building ?? ''}|${on}|${belt}`;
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
        st.authError = d.authError;
        st.cardsError = d.cardsError;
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
    if (curKey && curKey !== st.snapKey) loadConfig(repo, true);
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

  function runDetect(repo, btn) {
    const st = stateOf(repo);
    if (st.detecting || !st.isAdmin) return;
    st.detecting = true; st.error = null; st.notice = null;
    const fb = startFb(btn, fbKeyOf(repo, 'detect'), repo, 'Detecting', 'Detected');
    redrawTracker();
    apiJson('/api/tracker/detect', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ repo }),
    }).then((r) => {
      st.detecting = false;
      if (!r.ok) {
        const reason = r.data.error || `Auto-detect failed (HTTP ${r.status}).`;
        st.error = fb ? null : reason;
        fb?.fail({ reason });
      } else {
        st.detected = r.data;
        st.remoteUrl = r.data.remoteUrl || st.remoteUrl;
        const dt = r.data.tracker && r.data.tracker.type ? r.data.tracker.type : 'github';
        window.ACT_FEEDBACK?.clear?.(fbKeyOf(repo, 'save'));
        st.draft = defaultDraftFor(dt, st, repo);
        syncAuthFromSaved(st);
        clearArm(st);
        clearTest(repo, st);
        st.notice = `Pre-filled ${provOf(dt).name} settings from git remote origin.`;
        fb?.ok({ doneText: 'Detected', doneDetail: st.notice });
      }
      redrawTracker();
    }).catch(() => {
      st.detecting = false;
      const reason = 'Auto-detect request failed.';
      st.error = fb ? null : reason;
      fb?.fail({ reason });
      redrawTracker();
    });
  }

  function buildAuthPayload(st) {
    const d = st.draft;
    if (d.type === 'local' || st.authMethod === 'cli') return null;
    const p = provOf(d.type);
    const ref = (st.authRef || d.authRef || p.defaultRef).trim();
    if (!ref) return null;
    const jiraUser = d.type === 'jira' && jiraDeployOf(st) === 'cloud' && (st.authUser || '').trim() ? { user: st.authUser.trim() } : {};
    const scope = { ...(d.host ? { host: d.host.trim() } : {}), ...(d.org ? { org: d.org } : {}), ...jiraUser };
    if (st.authMethod === 'env') {
      return { ref, type: d.type, method: 'env', ...scope, envVar: (st.envVar || p.defaultEnv).trim() };
    }
    if (st.authMethod === 'token' && st.tokenDraft.trim()) {
      return { ref, type: d.type, method: 'token', ...scope, token: st.tokenDraft.trim() };
    }
    return null;
  }

  function runTest(repo, btn) {
    const st = stateOf(repo);
    if (st.testing || !st.isAdmin) return;
    if (st.authMethod === 'token' && !st.tokenDraft.trim() && jiraAuthMetaDirty(st)) {
      window.ACT_FEEDBACK?.clear?.(testFbKey(repo, st));
      st.testResult = null;
      st.testTime = null;
      st.testError = 'Re-enter your token to test the changed Jira email or deployment mode.';
      redrawTracker(st);
      return;
    }
    st.testing = true; st.error = null; st.notice = null; st.testError = null;
    const fb = startFb(btn, testFbKey(repo, st), repo, 'Testing', 'Tested');
    redrawTracker();
    const body = { repo, tracker: toPackTracker(st.draft, st.saved) };
    const auth = buildAuthPayload(st);
    if (auth) body.auth = auth;
    apiJson('/api/tracker/test', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(body),
    }).then((r) => {
      st.testing = false;
      if (!r.ok) {
        const reason = r.data.error || `Connection test failed (HTTP ${r.status}).`;
        st.error = fb ? null : reason;
        fb?.fail({ reason });
      } else {
        st.testResult = r.data;
        st.testTime = Date.now();
        fb?.ok({ doneText: 'Tested' });
      }
      redrawTracker();
    }).catch(() => {
      st.testing = false;
      const reason = 'Connection test request failed.';
      st.error = fb ? null : reason;
      fb?.fail({ reason });
      redrawTracker();
    });
  }

  function finishSave(repo, st, packTracker, r, fb, switching) {
    st.saving = false;
    if (!r.ok) {
      if (r.status === 409 && Array.isArray(r.data.activeCardIds)) {
        st.activeCardIds = r.data.activeCardIds;
        st.activeCards = r.data.activeCardIds.length;
      }
      const reason = r.data.error || `Save failed (HTTP ${r.status}).`;
      st.error = fb ? null : reason;
      fb?.fail({ reason });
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
    fb?.ok({ doneText: switching ? 'Switched' : 'Saved', doneDetail: st.notice });
    redrawTracker();
  }

  function runSave(repo, btn) {
    const st = stateOf(repo);
    if (st.saving || !st.isAdmin || !isDirty(st) || needsToken(st)) return;
    if (st.draft.type === 'jira' && validateJiraQueueFilter(st.draft.queueFilter)) return;
    const switching = isSwitching(st);
    if (switching && st.activeCards > 0) return;
    const retrying = window.ACT_FEEDBACK?.stateOf?.(fbKeyOf(repo, 'save'))?.phase === 'bad';
    if (switching && !st.armed && !retrying) {
      st.armed = true;
      if (st.armTimer) window.clearTimeout(st.armTimer);
      st.armTimer = window.setTimeout(() => { st.armed = false; st.armTimer = null; redrawTracker(); }, ARM_MS);
      redrawTracker();
      return;
    }
    clearArm(st);
    st.saving = true; st.error = null; st.notice = null;
    const fb = startFb(btn, fbKeyOf(repo, 'save'), repo, switching ? 'Switching' : 'Saving', switching ? 'Switched' : 'Saved');
    const packTracker = toPackTracker(st.draft, st.saved), auth = buildAuthPayload(st);
    if (auth && !packTracker.authRef) packTracker.authRef = auth.ref;
    const body = auth ? { repo, tracker: packTracker, auth } : { repo, tracker: packTracker };
    redrawTracker();
    apiJson('/api/tracker/config', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
    }).then((r) => finishSave(repo, st, packTracker, r, fb, switching)).catch(() => {
      st.saving = false;
      const reason = 'Save request failed.';
      st.error = fb ? null : reason;
      fb?.fail({ reason });
      redrawTracker();
    });
  }

  function runDeleteAuth(repo, ref, btn) {
    const st = stateOf(repo);
    if (st.removingRef || !st.isAdmin) return;
    st.removingRef = ref; st.error = null; st.notice = null;
    const fb = startFb(btn, fbKeyOf(repo, `auth-remove:${ref}`), repo, 'Removing', 'Removed');
    redrawTracker();
    apiJson(`/api/tracker/auth?ref=${encodeURIComponent(ref)}&repo=${encodeURIComponent(repo)}`, {
      method: 'DELETE',
      headers: { Accept: 'application/json' },
    }).then((r) => {
      st.removingRef = null;
      if (!r.ok) {
        const reason = r.data.error || `Could not remove auth profile ${ref} (HTTP ${r.status}).`;
        st.error = fb ? null : reason;
        fb?.fail({ reason });
      } else {
        if (Array.isArray(r.data.authRefs)) st.authRefs = r.data.authRefs;
        st.notice = `Removed auth profile ${ref}.`;
        fb?.ok({ doneText: 'Removed', doneDetail: st.notice });
      }
      redrawTracker();
    }).catch(() => {
      st.removingRef = null;
      const reason = `Could not remove auth profile ${ref}.`;
      st.error = fb ? null : reason;
      fb?.fail({ reason });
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
    const jqlErr = st.draft.type === 'jira' ? validateJiraQueueFilter(st.draft.queueFilter) : null;
    const saveKey = fbKeyOf(repo, 'save');
    save.dataset.focus = saveKey;
    const fbPhase = window.ACT_FEEDBACK?.stateOf?.(saveKey)?.phase;
    // Clear before updating the button so ACT_FEEDBACK.clear() does not restore stale disabled/label state.
    const cleared = Boolean(fbPhase) && (
      blocked ||
      Boolean(jqlErr) ||
      (dirty && !st.saving && fbPhase === 'ok') ||
      ((!dirty || needsToken(st)) && fbPhase !== 'ok' && !st.saving)
    );
    if (cleared) window.ACT_FEEDBACK?.clear?.(saveKey);
    if (disc) disc.disabled = !dirty || st.saving;
    delete save.dataset.armed;
    if (jqlErr) {
      save.disabled = true;
      save.className = 'btn tracker-btn-primary';
      save.textContent = switching ? `Switch to ${pname}…` : 'Save tracker settings';
      note.textContent = jqlErr;
    } else if (!dirty || needsToken(st)) {
      save.disabled = true;
      save.className = 'btn tracker-btn-primary';
      save.textContent = 'Save tracker settings';
      note.replaceChildren();
      fillText(note, dirty ? (jiraAuthMetaDirty(st) ? 'Re-enter your token to save the changed Jira email or deployment mode.' : 'Enter your token to save the tracker settings.') : `Saved configuration active for ${repo} (${pname}).`);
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
      save.textContent = 'Save tracker settings';
      note.textContent = `Unsaved changes for ${repo}. Ready to save.`;
    }
    if (!blocked && !jqlErr && !cleared) window.ACT_FEEDBACK?.apply?.(save, saveKey);
  }

  function clearTest(repo, st) {
    st.testResult = null;
    st.testTime = null;
    st.testError = null;
    window.ACT_FEEDBACK?.clear?.(testFbKey(repo, st));
  }

  function syncLive(el, repo, st) {
    const root = el && el.closest ? el.closest('.tracker-set, .onboard-body') : null;
    if (root && st.draft && st.draft.type === 'jira') syncJiraHints(root, st, fillText);
    if (st && typeof st.onInput === 'function') { st.onInput(el); return; }
    if (!root) return;
    const tKey = testFbKey(repo, st);
    if (st.testResult || st.testTime || st.testError || window.ACT_FEEDBACK?.stateOf?.(tKey)?.phase) {
      clearTest(repo, st);
      const testBtn = root.querySelector('[data-act="tracker-test"]');
      if (testBtn && !st.testing) {
        testBtn.disabled = false;
        testBtn.classList.remove('is-ok');
        testBtn.textContent = 'Test connection';
      }
      root.querySelector('[data-act="tracker-jira-summary"]')?.remove();
      root.querySelector('.tracker-test-box .tracker-banner-ok')?.remove();
      root.querySelector('.tracker-test-box .tracker-banner-bad')?.remove();
      root.querySelector('.tracker-test-list')?.remove();
      const ts = root.querySelector('.tracker-ts');
      if (ts) ts.textContent = 'Not checked yet';
    }
    const pre = root.querySelector('.tracker-code-block');
    if (pre) pre.textContent = st.codeTab === 'pack' ? JSON.stringify({ tracker: toPackTracker(st.draft, st.saved) }, null, 2) : buildAuthPreview(st);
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
        ? `${refEntry.ref} (${refEntry.method}${refEntry.user ? `, ${refEntry.user}` : ''}${refEntry.token ? `, ${refEntry.token}` : refEntry.envVar ? `, ${refEntry.envVar}` : ''})`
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
        clearTest(repo, st);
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
        (v) => { st.authMethod = v; st.tokenDraft = ''; clearTest(repo, st); redrawTracker(st); })));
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
    } else if (d.type === 'jira') {
      return renderJiraConnection(h, repo, st, { makeField, textInput, selectInput, btnOf, fillText, clearArm, clearTest: () => clearTest(repo, st), redrawTracker });
    } else {
      const seg = h('div', 'tracker-seg');
      [['state', 'State folder (<state>/local-issues)'], ['repo', 'Inside repository (.conveyor/issues/)']].forEach(([val, label]) => {
        const b = btnOf(st, h, label, 'btn-quiet tracker-seg-btn', `tracker-storage-${val}`, label, () => {
          if (ro) return;
          d.storage = val;
          if (val === 'repo' && !d.path) d.path = '.conveyor/issues';
          clearArm(st);
          clearTest(repo, st);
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

  function azureTemplate(map) {
    return Object.keys(ADO_PRESETS).find((name) =>
      Object.entries(ADO_PRESETS[name]).every(([key, value]) => map[key].split(',').map((s) => s.trim()).join(', ') === value)
    ) || 'Custom';
  }

  function renderAdvanced(h, repo, st) {
    const d = st.draft, ro = !st.isAdmin;
    const det = h('details', 'tracker-adv');
    det.open = !!st.advOpen;
    det.addEventListener('toggle', () => { st.advOpen = det.open; });
    const sum = h('summary', null, 'Advanced mapping & defaults');
    const template = d.type === 'azure-devops' && azureTemplate(d.stateMap);
    const chipTxt = d.type === 'azure-devops' ? `${template} workflow` : d.type === 'linear' ? `Done: ${(d.stateMap && d.stateMap.done) || 'Done'}` : d.type === 'jira' ? `REST ${jiraDeployOf(st) === 'cloud' ? 'v3 (ADF)' : 'v2 (PAT)'}` : d.type === 'local' ? 'Zero network calls' : 'Defaults active';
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
        makeField(h, 'Process template preset', selectInput(h, repo, st, 'tracker-ado-preset', [['Agile', 'Agile (New / Active -> Closed / Removed)'], ['Basic', 'Basic (To Do / Doing -> Done)'], ['Scrum', 'Scrum (New / Approved / Committed -> Done / Removed)'], ...(template === 'Custom' ? [['Custom', 'Custom']] : [])], template, ro, (v) => { d.stateMap = Object.assign({}, ADO_PRESETS[v]); clearArm(st); clearTest(repo, st); redrawTracker(st); })),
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
    } else if (d.type === 'jira') {
      body.append(makeField(h, 'Jira API notes', h('span', 'tracker-hint', 'Cloud uses REST v3 with ADF bodies; Server / Data Center uses REST v2 with text bodies. Done and Canceled transitions are discovered by name or ID.'), null, true));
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
        const key = fbKeyOf(repo, `auth-remove:${item.ref}`);
        const rm = button('Remove', 'btn-quiet', `tracker-auth-remove-${item.ref}`, `Remove unused auth profile ${item.ref}`, (e) => runDeleteAuth(repo, item.ref, e?.currentTarget || rm));
        rm.dataset.focus = key;
        rm.disabled = Boolean(st.removingRef) && st.removingRef !== item.ref;
        window.ACT_FEEDBACK?.apply?.(rm, key);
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
    title.append(h('strong', null, 'Connection verification'), h('span', 'tracker-hint tracker-ts', st.testTime ? `Last checked ${window.DASH_APP.stamp(st.testTime, { seconds: true })}` : 'Not checked yet'));
    head.append(title);
    if (st.isAdmin) {
      const key = testFbKey(repo, st);
      const onTest = typeof st.onTest === 'function' ? () => st.onTest(btn) : () => runTest(repo, btn);
      const btn = btnOf(st, h, 'Test connection', 'tracker-btn-primary', 'tracker-test', 'Test tracker connection without saving', onTest);
      btn.dataset.focus = key;
      btn.disabled = st.testing;
      window.ACT_FEEDBACK?.apply?.(btn, key);
      head.append(btn);
    }
    box.append(head);
    if (st.testError && !window.ACT_FEEDBACK?.isActive?.(testFbKey(repo, st))) {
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
    const jiraSummary = renderJiraTestBanner(h, st, checks);
    if (jiraSummary) box.append(jiraSummary);
    if (checks.length) {
      const listEl = h('div', 'tracker-test-list');
      checks.forEach((c) => {
        const warn = isLabelWarning(c);
        const item = h('div', 'tracker-test-item');
        item.append(chipOf(st, !c.ok ? 'Fail' : warn ? 'Warn' : 'OK', !c.ok ? 'bad' : warn ? 'warn' : 'ok'));
        const txt = h('div');
        txt.append(h('strong', null, c.name), h('span', null, c.detail || ''));
        item.append(txt);
        listEl.append(item);
      });
      box.append(listEl);
    }
    return box;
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
      st.error = null; st.notice = null; clearTest(repo, st);
      window.ACT_FEEDBACK?.clear?.(fbKeyOf(repo, 'save'));
      redrawTracker();
    });
    const save = button('Save tracker settings', 'btn tracker-btn-primary', 'tracker-save', 'Save tracker settings', () => runSave(repo, save));
    actions.append(disc, save);
    bar.append(note, actions);
    syncSaveBar(bar, repo, st);
    return bar;
  }

  function renderBanners(h, repo, st, set) {
    const errors = [st.error, st.authError && `Could not read credential profiles. ${st.authError}`,
      st.cardsError && `Could not read running cards. ${st.cardsError}`];
    for (const error of errors.filter(Boolean)) {
      const er = h('div', 'tracker-banner tracker-banner-bad');
      er.setAttribute('role', 'alert');
      fillText(er, error);
      set.append(er);
    }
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
      if (repo) window.ACT_FEEDBACK?.clear?.(fbKeyOf(repo, 'save'));
      st.draft = st.saved && p.id === st.saved.type ? clone(st.saved) : defaultDraftFor(p.id, st, repo);
      syncAuthFromSaved(st); clearArm(st); clearTest(repo, st); redrawTracker(st);
    });
    return card;
  }

  function renderStep1(h, repo, st) {
    const s1 = h('section', 'rules-group rules-card tracker-card');
    const s1h = h('div', 'tracker-card-head'), s1l = h('div');
    s1l.append(h('h5', 'rules-group-name', '1. Choose issue tracker'), h('p', 'tracker-desc', `Pick where Conveyor reads issues, posts comments, and closes work for ${repo}.`));
    s1h.append(s1l);
    if (st.isAdmin) {
      const key = fbKeyOf(repo, 'detect');
      const db = button('Auto-detect from git remote', 'btn', 'tracker-detect', 'Detect issue tracker from git remote origin', () => runDetect(repo, db));
      db.dataset.focus = key;
      db.disabled = st.detecting;
      window.ACT_FEEDBACK?.apply?.(db, key);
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
          window.ACT_FEEDBACK?.clear?.(fbKeyOf(repo, 'save'));
          st.draft = defaultDraftFor(dt, st, repo); syncAuthFromSaved(st); clearArm(st); clearTest(repo, st); redrawTracker();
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
    set.dataset.find = ['Issue tracker', 'Auth profiles', 'Advanced mapping & defaults', ...PROVIDERS.map((p) => p.name)].join('\n').toLowerCase();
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
    const deps = { provOf, chip: S.ctx.chip, button, clearArm, clearTest: () => clearTest(repo, st), redrawTracker, fillText, buildAuthPreview };
    set.append(renderStep1(h, repo, st), renderStep2(h, repo, st), renderCapabilities(h, st, deps), renderPreview(h, st, deps), renderSaveBar(h, repo, st));
    window.ACT_FEEDBACK?.sync?.(set);
    return set;
  }

  function ensureTrackerLoaded(repo) {
    if (!repo) return;
    const st = stateOf(repo);
    if (!st.loaded && !st.loading && !st.error) loadConfig(repo, false);
    else maybeRefreshTracker(repo);
  }

  window.DASH_APP.part('rules-tracker', (shared) => {
    ({
      PROVIDERS, ADO_PRESETS, jiraDeployOf, savedJiraAuth, validateJiraQueueFilter, syncJiraHints,
      isLabelWarning, renderJiraTestBanner, renderJiraConnection, toPackTracker, renderCapabilities, renderPreview,
    } = window.DASH_APP.use('rules-tracker-pack', shared));
    PROVIDER_BY_ID = new Map(PROVIDERS.map((p) => [p.id, p]));
    ({ S, ARM_MS, button, draw, relength } = shared);
    return { rulesTracker, ensureTrackerLoaded, trackerToPack: toPackTracker,
      trackerForm: { PROVIDERS, provOf, fromTracker, defaultDraftFor, syncAuthFromSaved, jiraDeployOf, validateJiraQueueFilter, toPackTracker, buildAuthPayload, renderProviderCard, renderConnection, authControls, makeField, selectInput, renderAdvanced, renderTestBox, clearArm, apiJson } };
  });
})();
