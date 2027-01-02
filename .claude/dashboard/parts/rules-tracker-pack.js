// SPDX-License-Identifier: Apache-2.0
// Provider metadata, shared tracker display-name helpers (window.DASH_TRACKER), pack serialization, Jira helpers, and preview panels.
(() => {
  'use strict';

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
      id: 'jira', name: 'Jira', icon: 'JR',
      tagline: 'Cloud (v3) or Server / Data Center (v2)',
      badges: ['Standalone', 'PROJ-123', 'JQL'],
      keySample: 'CHK-42',
      cliLabel: null,
      defaultEnv: 'JIRA_API_TOKEN',
      defaultRef: 'jira-main',
      standalone: true,
      caps: [
        ['Explicit transition close on push', 'Done transition', 'warn', 'Moves issue via Done transition on push'],
        ['Comment/Label approvals', 'Comment & Label', 'warn', 'No native edit history verification'],
        ['JQL/Filter queue scoping', 'JQL or Filter ID', 'ok', 'Scoped automatically to project = "<KEY>"'],
        ['Paired Git forge', 'Pairs with remote', 'warn', 'GitHub/GitLab/ADO PRs or plain git'],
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

  // Single source of tracker display names across the Board, derived directly from PROVIDERS.
  const PROVIDER_NAMES = Object.fromEntries(PROVIDERS.map((p) => [p.id, p.name]));
  const ownName = (t) => (typeof t === 'string' && Object.prototype.hasOwnProperty.call(PROVIDER_NAMES, t) ? t : null);
  const healthRecords = () => window.DASH_LOCAL_ISSUES.healthRecords();

  function typeOf(repo, records) {
    if (typeof repo !== 'string' || !repo) return null;
    const list = Array.isArray(records) ? records : healthRecords();
    const rec = list.find((r) => r && r.repo === repo);
    if (!rec) return null;
    return ownName(rec.trackerType) || ownName(rec.trackerHealth && rec.trackerHealth.type);
  }

  function resolveType(repos, records) {
    const list = Array.isArray(records) ? records : healthRecords();
    if (!Array.isArray(repos)) return typeOf(repos, list);
    if (!repos.length) return null;
    let shared = null;
    for (const r of repos) {
      const t = typeOf(r, list);
      if (!t) return null;
      if (shared === null) shared = t;
      else if (shared !== t) return null;
    }
    return shared;
  }

  function nameOf(repos, records) {
    const t = resolveType(repos, records);
    return t ? PROVIDER_NAMES[t] : null;
  }

  function issueWord(repos, records) {
    const t = resolveType(repos, records);
    if (!t) return null;
    return t === 'local' ? 'local' : PROVIDER_NAMES[t];
  }

  function issuePhrase(repos, records, plural) {
    const w = issueWord(repos, records);
    const noun = plural ? 'issues' : 'issue';
    return w ? `${w} ${noun}` : noun;
  }

  function aIssue(repos, records) {
    const p = issuePhrase(repos, records, false);
    return `${/^[aeiou]/i.test(p) ? 'an' : 'a'} ${p}`;
  }

  function onTracker(repos, records) {
    const t = resolveType(repos, records);
    if (!t) return '';
    return t === 'local' ? 'locally' : `on ${PROVIDER_NAMES[t]}`;
  }

  function trackerSubject(repos, records) {
    const n = nameOf(repos, records);
    return n || 'The issue tracker';
  }

  // A sentence of the snapshot about the project's issue tracker, which it always calls GitHub, with the tracker's own
  // name: issuesError (conveyor/pylib/snapshot/panels_views.py), and a track's label and reason (track.py AFTER,
  // whyof()). Any other text, and none, comes back as it is. A failed close is of the past, and its record does not name
  // the tracker, which can have changed since: it says GitHub only where the recorded reason does (pushclosed(),
  // conveyor/lib/push.sh), and else names no tracker. why: the track's reason, for its label, which has none.
  function engineSaid(text, repos, why = text, records) {
    if (typeof text !== 'string') return text;
    if (/^GitHub did not close the issue\b/.test(text)) {
      return /^GitHub did not close the issue: GitHub /.test(why) ? text : text.replace(/^GitHub/, 'The issue tracker');
    }
    const n = nameOf(repos, records);
    return text.replace(/^GitHub(?= did not list the open issues\b)/, n || 'The issue tracker')
      .replace(/^waiting for GitHub(?= to close the issue$)/, `waiting for ${n || 'the issue tracker'}`);
  }

  function trackerLabel(repos, records) {
    const t = resolveType(repos, records);
    if (!t) return 'Issue';
    return t === 'local' ? 'Local issue' : PROVIDER_NAMES[t];
  }

  // The arguments of the helpers above for a tracker type itself: a filing and a plan's issue keep the tracker they are in,
  // whatever the project uses now.
  const ofType = (type) => ['own', [{ repo: 'own', trackerType: type }]];

  // An issue's name in its tracker, as the Board labels a card's issue: its key (ABC-12), or #n for one with no key.
  const issueKeyOf = (key, number) => window.DASH_APP.text.issueLabel({ issueKey: key, issue: number });

  // The words of a sentence about the issues of a tracker, from the helpers' arguments. on starts with a space, or is
  // empty; look says where to look; ref is what the engine takes for a found issue (plan file --found).
  function words(repos, records) {
    const t = resolveType(repos, records), name = nameOf(repos, records) || 'the issue tracker', on = onTracker(repos, records);
    const issue = issuePhrase(repos, records, false), an = aIssue(repos, records);
    return {
      name, issue, an, on: on && ` ${on}`, issues: issuePhrase(repos, records, true),
      look: t && t !== 'local' ? on : `in ${name}`, ref: t === 'github' ? 'link' : 'key',
      aSub: t ? an.replace(/issue$/, 'sub-issue') : 'a sub-issue',
    };
  }
  // The words for an issue or a filing kept in a tracker of that type. Once the project uses another tracker, only name
  // and the places say where it is: a plain "issue" does not read as one of the project's own.
  function wordsOf(type, repo, records) {
    const w = words(...ofType(type)), now = resolveType(repo, records);
    if (!now || now === type) return w;
    const { issue, an, issues, aSub } = words([]);
    return { ...w, issue, an, issues, aSub };
  }

  // The issue a plan was started from: its key, the words of the tracker it is in, and moved, why its update is off
  // ('' when it is not). A plan kept from before other trackers has only a GitHub repository (issueRepo).
  function planIssue(plan, repo, records) {
    const own = ownName(typeof plan.issueTarget === 'string' ? plan.issueTarget.split(':')[0] : plan.issueRepo ? 'github' : null);
    const w = own ? wordsOf(own, repo, records) : words(repo, records), now = resolveType(repo, records);
    return { key: issueKeyOf(plan.issueKey, plan.issueNum), w,
      moved: own && now && own !== now
        ? `This issue is in ${w.name}, but ${repo} now keeps its issues in ${PROVIDER_NAMES[now]}. Set the issue tracker back to update it.` : '' };
  }

  // Whether list ({repo, tracker}, the type when it was read) is of repo and was read from another tracker than it has now.
  function switched(list, repo, records) {
    const now = resolveType(repo, records);
    return Boolean(list?.tracker && list.repo === repo && now && now !== list.tracker);
  }

  // What the owner typed for the issue a stopped filing made: {url (as plan file --found takes it), ref}, or null when it
  // names no issue there, or one the filing has already. GitHub takes the link alone, in the filing's repository.
  function foundIssue(filing, text) {
    const url = text.trim();
    const m = filing.tracker
      ? /^(?:https?:\/\/[^\s?#]+\/)?((?:[A-Z][A-Z0-9_]*-|#)?([1-9]\d*))(?:\/[^/\s?#]*)?$/.exec(url)
      : url.startsWith(`${filing.repo}/issues/`) && /\/issues\/(([1-9]\d*))$/.exec(url);
    if (!m || url.length > 2048 || (!filing.tracker && url !== `${filing.repo}/issues/${m[2]}`)) return null;
    if (filing.issues.some((j) => String(j.number) === m[2])) return null;
    return { url, ref: /^\d/.test(m[1]) ? `#${m[1]}` : m[1] };
  }

  const TRACKER_API = {
    issueKeyOf,
    words,
    wordsOf,
    planIssue,
    switched,
    foundIssue,
    PROVIDER_NAMES,
    knownType: ownName,
    typeOf,
    resolveType,
    nameOf,
    issueWord,
    issuePhrase,
    aIssue,
    onTracker,
    trackerSubject,
    trackerLabel,
    engineSaid,
  };
  if (typeof window !== 'undefined') window.DASH_TRACKER = TRACKER_API;

  window.DASH_APP.part('rules-tracker-pack', () => {

  const ADO_PRESETS = {
    Agile: { open: 'New, Active', closed: 'Closed', notPlanned: 'Removed' },
    Basic: { open: 'To Do, Doing', closed: 'Done', notPlanned: 'Done' },
    Scrum: { open: 'New, Approved, Committed', closed: 'Done', notPlanned: 'Removed' },
  };

  function applyStateMap(t, src, keys) {
    const sm = { ...t.stateMap };
    if (src) keys.forEach((k) => { const v = src[k] && String(src[k]).trim(); if (v) sm[k] = v; else delete sm[k]; });
    if (Object.keys(sm).length) t.stateMap = sm;
    else delete t.stateMap;
  }

  const copyIf = (t, src, keys) => keys.forEach((k) => { if (src[k]) t[k] = src[k]; else delete t[k]; });
  const trimCopyIf = (t, src, keys) => keys.forEach((k) => { const v = src[k] && String(src[k]).trim(); if (v) t[k] = v; else delete t[k]; });
  const copyVis = (t, src) => { if (src.visibility === 'public' || src.visibility === 'private') t.visibility = src.visibility; else delete t.visibility; };

  function isJiraCloudHost(raw) {
    if (!raw || typeof raw !== 'string') return false;
    const s = raw.trim();
    if (!s) return false;
    try {
      const u = new URL(/^https?:\/\//i.test(s) ? s : `https://${s}`);
      const host = (u.hostname || '').toLowerCase();
      return host === 'atlassian.net' || host.endsWith('.atlassian.net');
    } catch {
      return false;
    }
  }

  const jiraDeployOf = (st) => (st && st.jiraDeploy === 'server' ? 'server' : 'cloud');

  function savedJiraAuth(tracker, refs) {
    const found = refs.find((r) => r.ref === (tracker.authRef || ''));
    if (found && found.user) return { jiraDeploy: 'cloud', authUser: String(found.user) };
    if (isJiraCloudHost(tracker.host)) return { jiraDeploy: 'cloud', authUser: '' };
    if (found) return { jiraDeploy: 'server', authUser: '' };
    return { jiraDeploy: 'cloud', authUser: '' };
  }

  function hasCtrl(text) {
    for (let i = 0; i < text.length; i += 1) {
      const c = text.charCodeAt(i);
      if (c < 0x20 || (c >= 0x7f && c <= 0x9f)) return true;
    }
    return false;
  }

  // Mirror conveyor/pylib/tracker/jira_config.py:validate_queue_filter for inline feedback.
  function stripJqlQuotes(clause) {
    let out = '';
    let inQuote = null;
    for (let i = 0; i < clause.length; i += 1) {
      const ch = clause[i];
      if (inQuote !== null) {
        if (ch === '\\' && i + 1 < clause.length) { i += 1; continue; }
        if (ch === inQuote) {
          if (i + 1 < clause.length && clause[i + 1] === inQuote) { i += 1; continue; }
          inQuote = null;
        }
        out += ' ';
      } else if (ch === '\'' || ch === '"') {
        inQuote = ch;
        out += ' ';
      } else {
        out += ch;
      }
    }
    return inQuote !== null ? { error: 'Queue JQL has an unclosed string quote.' } : { text: out };
  }

  function validateJiraQueueFilter(raw) {
    if (raw === undefined || raw === null) return null;
    const s = String(raw);
    if (hasCtrl(s)) return 'Queue JQL cannot contain control characters.';
    const clean = s.trim();
    if (!clean) return null;
    if (/^[0-9]+$/.test(clean)) return Number(clean) > 0 ? null : 'Saved filter ID must be a positive number.';
    const stripped = stripJqlQuotes(clean);
    if (stripped.error) return stripped.error;
    let depth = 0;
    for (const ch of stripped.text) {
      if (ch === '(') depth += 1;
      else if (ch === ')') {
        depth -= 1;
        if (depth < 0) return 'Queue JQL has unbalanced parentheses.';
      }
    }
    if (depth !== 0) return 'Queue JQL has unbalanced parentheses.';
    if (/\border\s+by\b/i.test(stripped.text)) return 'Queue JQL cannot contain ORDER BY.';
    return null;
  }

  function jiraQueueScopeText(project, queueFilter) {
    const key = (project && String(project).trim()) || 'KEY';
    const esc = key.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const qf = queueFilter && String(queueFilter).trim();
    if (!qf) return `Scoped to \`project = "${esc}" AND statusCategory != Done\`. Leave blank for all open issues, or enter a JQL clause or saved numeric filter ID.`;
    if (/^[0-9]+$/.test(qf)) return `Effective JQL: \`project = "${esc}" AND filter = ${qf} AND statusCategory != Done\``;
    return `Effective JQL: \`project = "${esc}" AND (${qf}) AND statusCategory != Done\``;
  }

  function jiraHostWarningText(st) {
    const d = st && st.draft;
    if (!d || d.type !== 'jira' || jiraDeployOf(st) !== 'server' || !isJiraCloudHost(d.host)) return '';
    return 'atlassian.net hosts always use Jira Cloud (v3) with Basic email + API token auth on the build host.';
  }

  function syncJiraHints(root, st, fillText) {
    if (!root || !st || !st.draft || st.draft.type !== 'jira') return;
    const scope = root.querySelector('.tracker-jql-scope');
    if (scope) { scope.replaceChildren(); fillText(scope, jiraQueueScopeText(st.draft.project, st.draft.queueFilter)); }
    const jqlErrEl = root.querySelector('[data-act="tracker-jql-error"]');
    if (jqlErrEl) {
      const msg = validateJiraQueueFilter(st.draft.queueFilter);
      jqlErrEl.hidden = !msg;
      jqlErrEl.textContent = msg || '';
    }
    const hostWarnEl = root.querySelector('[data-act="tracker-jira-host-warn"]');
    if (hostWarnEl) {
      const wmsg = jiraHostWarningText(st);
      hostWarnEl.hidden = !wmsg;
      hostWarnEl.textContent = wmsg;
    }
  }

  function isLabelWarning(c) {
    return Boolean(c && (c.warning === true || (c.name === 'labels' && /^warning:/i.test(c.detail || ''))));
  }

  function renderJiraTestBanner(h, st, checks) {
    if (!st.draft || st.draft.type !== 'jira' || !checks.length) return null;
    const byName = new Map(checks.map((c) => [c.name, c]));
    const anyFail = !st.testResult?.ok || checks.some((c) => !c.ok);
    const labelWarn = checks.find(isLabelWarning);
    const access = byName.get('access');
    const auth = byName.get('auth');
    const matchTxt = access && access.detail && (access.detail.match(/\b\d+\s+open issues? match\b/i) || [])[0];
    const parts = [];
    if (auth) parts.push(auth.ok ? 'Auth OK' : `Auth failed: ${auth.detail || 'check credentials'}`);
    if (access) parts.push(access.ok ? (matchTxt || access.detail || 'Project readable') : `Project check failed: ${access.detail || 'error'}`);
    if (labelWarn) parts.push(labelWarn.detail || 'Pack label contains spaces');
    checks.forEach((c) => {
      if (c.ok || c.name === 'auth' || c.name === 'access') return;
      const label = c.name === 'visibility' ? 'Visibility' : c.name === 'labels' ? 'Labels' : c.name;
      parts.push(`${label} failed: ${c.detail || 'error'}`);
    });
    const cls = anyFail ? 'tracker-banner tracker-banner-bad' : labelWarn ? 'tracker-banner tracker-banner-warn' : 'tracker-banner tracker-banner-ok';
    const banner = h('div', cls, parts.join(' · '));
    banner.dataset.act = 'tracker-jira-summary';
    banner.setAttribute('role', anyFail ? 'alert' : 'status');
    return banner;
  }

  function renderJiraConnection(h, repo, st, deps) {
    const { makeField, textInput, selectInput, btnOf, fillText, clearArm, clearTest, redrawTracker } = deps;
    const d = st.draft, ro = !st.isAdmin, deploy = jiraDeployOf(st);
    const sm = d.stateMap || (d.stateMap = { done: 'Done', canceled: 'Canceled' });
    const grid = h('div', 'tracker-form-grid');
    const seg = h('div', 'tracker-seg');
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', 'Jira deployment mode');
    [['cloud', 'Jira Cloud (v3)'], ['server', 'Server / Data Center (v2)']].forEach(([mode, label]) => {
      const b = btnOf(st, h, label, 'btn-quiet tracker-seg-btn', `tracker-jira-deploy-${mode}`, label, () => {
        if (ro || deploy === mode) return;
        st.jiraDeploy = mode;
        clearArm(st);
        if (clearTest) clearTest();
        else { st.testResult = null; st.testTime = null; }
        redrawTracker(st);
      });
      b.disabled = ro;
      b.setAttribute('aria-pressed', String(deploy === mode));
      seg.append(b);
    });
    const hostWarn = h('div', 'tracker-banner tracker-banner-warn', jiraHostWarningText(st));
    hostWarn.dataset.act = 'tracker-jira-host-warn';
    hostWarn.setAttribute('role', 'status');
    hostWarn.hidden = !hostWarn.textContent;
    const depWrap = makeField(h, 'Deployment', seg, deploy === 'cloud' ? 'Uses REST v3 with ADF and Basic email + API token auth.' : 'Uses REST v2 with text bodies and Bearer PAT auth.', true);
    depWrap.append(hostWarn);
    grid.append(
      depWrap,
      makeField(h, 'Site URL', textInput(h, repo, st, 'tracker-host', d.host, deploy === 'cloud' ? 'https://example.atlassian.net' : 'https://jira.example.com', ro, (v) => { d.host = v; clearArm(st); }), 'HTTPS base URL for your Jira site (no credentials in URL).'),
      makeField(h, 'Project key', textInput(h, repo, st, 'tracker-project', d.project, 'CHK', ro, (v) => { d.project = v; clearArm(st); }), `Issues show as \`${(d.project && d.project.trim()) || 'CHK'}-42\`.`),
    );
    if (deploy === 'cloud') {
      grid.append(
        makeField(h, 'Email (Cloud only)', textInput(h, repo, st, 'tracker-jira-email', st.authUser || '', 'dev@example.com', ro, (v) => { st.authUser = v; clearArm(st); }, 'email'), 'Required for Jira Cloud (v3) Basic authentication.'),
      );
    }
    const qfWrap = makeField(h, 'Queue JQL filter or saved filter ID', textInput(h, repo, st, 'tracker-queue-filter', d.queueFilter || '', 'labels = "conveyor" AND priority in (High, Highest)', ro, (v) => { d.queueFilter = v; clearArm(st); }), null, true);
    const scopeEl = fillText(h('span', 'tracker-hint tracker-jql-scope'), jiraQueueScopeText(d.project, d.queueFilter));
    const jqlErrMsg = validateJiraQueueFilter(d.queueFilter);
    const jqlErrEl = h('div', 'tracker-banner tracker-banner-bad', jqlErrMsg || '');
    jqlErrEl.dataset.act = 'tracker-jql-error';
    jqlErrEl.setAttribute('role', 'alert');
    jqlErrEl.hidden = !jqlErrMsg;
    qfWrap.append(scopeEl, jqlErrEl);
    grid.append(
      qfWrap,
      makeField(h, 'Done transition', textInput(h, repo, st, 'tracker-sm-done', sm.done, 'Done', ro, (v) => { sm.done = v; clearArm(st); })),
      makeField(h, 'Canceled transition', textInput(h, repo, st, 'tracker-sm-canceled', sm.canceled, 'Canceled', ro, (v) => { sm.canceled = v; clearArm(st); })),
      makeField(h, 'Paired Git forge', selectInput(h, repo, st, 'tracker-jira-forge', [['auto', 'Auto-detect from git remote'], ['none', 'None (plain Git push only)']], d.forge || 'auto', ro, (v) => { d.forge = v; clearArm(st); clearTest(); redrawTracker(st); }), 'Choose whether Conveyor opens Pull Requests on your git remote.', true),
    );
    return grid;
  }

  const PACK_BUILDERS = {
    github(t, d) {
      if (d.host && d.host !== 'github.com') t.host = d.host;
      else delete t.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.closeOnPush === 'boolean') t.closeOnPush = d.closeOnPush;
      else delete t.closeOnPush;
    },
    gitlab(t, d) {
      if (d.host && d.host !== 'gitlab.com') t.host = d.host;
      else delete t.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.useWorkItems === 'boolean') t.useWorkItems = d.useWorkItems;
    },
    'azure-devops'(t, d) {
      copyIf(t, d, ['org', 'project', 'repo', 'workItemType', 'areaPath', 'authRef']);
      if (Array.isArray(d.markdownFields)) t.markdownFields = d.markdownFields.slice();
      applyStateMap(t, d.stateMap, ['open', 'closed', 'notPlanned']);
    },
    linear(t, d) {
      copyIf(t, d, ['team', 'project', 'authRef']);
      if (typeof d.syncPriority === 'boolean') t.syncPriority = d.syncPriority;
      applyStateMap(t, d.stateMap, ['done', 'canceled']);
      t.forge = d.forge || 'auto';
    },
    jira(t, d) {
      trimCopyIf(t, d, ['host', 'project', 'queueFilter', 'authRef']);
      applyStateMap(t, d.stateMap, ['done', 'canceled']);
      t.forge = d.forge || 'auto';
    },
    local(t, d) {
      t.storage = d.storage || 'state';
      if (t.storage === 'repo') { t.path = d.path || '.conveyor/issues'; t.autoCommit = !!d.autoCommit; }
      else {
        delete t.path;
        delete t.autoCommit;
      }
      t.forge = d.forge || 'none';
    },
  };

  // Build schema-valid .conveyor/project.json tracker block (never includes secrets or UI-only keys).
  function toPackTracker(d, saved) {
    const t = saved && saved.type === d.type ? { ...saved } : { type: d.type };
    if (PACK_BUILDERS[d.type]) PACK_BUILDERS[d.type](t, d);
    return t;
  }

  function renderCapabilities(h, st, deps) {
    const { provOf, chip, button, clearArm, clearTest, redrawTracker } = deps;
    const prov = provOf(st.draft.type);
    const sec = h('section', 'rules-group rules-card tracker-card');
    const head = h('div', 'tracker-card-head');
    const hleft = h('div');
    hleft.append(h('h5', 'rules-group-name', `3. How Conveyor behaves with ${prov.name}`), h('p', 'tracker-desc', 'Conveyor adapts close-on-push, approvals, and sub-issues to this tracker.'));
    head.append(hleft, chip(`Issue format: ${prov.keySample}`, 'info'));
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
      const defForge = st.draft.type === 'local' ? 'none' : 'auto';
      [['auto', 'Auto from git remote'], ['none', 'Plain Git push only (Main)']].forEach(([v, label]) => {
        const b = button(label, 'btn-quiet tracker-seg-btn', `tracker-forge-${v}`, label, () => { if (!st.isAdmin || (st.draft.forge || defForge) === v) return; st.draft.forge = v; clearArm(st); clearTest(); redrawTracker(st); });
        b.disabled = !st.isAdmin;
        b.setAttribute('aria-pressed', String((st.draft.forge || defForge) === v));
        seg.append(b);
      });
      top.append(fl, seg);
      fp.append(top, h('span', 'tracker-hint mono', st.draft.forge === 'none' ? 'Landing pushes commits directly to main. No Pull Requests or forge statuses are created.' : `Uses ${st.remoteUrl || 'origin'} for Pull Requests and repository visibility checks.`));
      sec.append(fp);
    }
    return sec;
  }

  function renderPreview(h, st, deps) {
    const { fillText, button, buildAuthPreview, redrawTracker } = deps;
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
    pre.textContent = st.codeTab === 'pack' ? JSON.stringify({ tracker: toPackTracker(st.draft, st.saved) }, null, 2) : buildAuthPreview(st);
    sec.append(head, pre);
    return sec;
  }

  return {
    PROVIDERS,
    ADO_PRESETS,
    jiraDeployOf,
    savedJiraAuth,
    validateJiraQueueFilter,
    syncJiraHints,
    isLabelWarning,
    renderJiraTestBanner,
    renderJiraConnection,
    toPackTracker,
    renderCapabilities,
    renderPreview,
    ...TRACKER_API,
  };
  });
})();
