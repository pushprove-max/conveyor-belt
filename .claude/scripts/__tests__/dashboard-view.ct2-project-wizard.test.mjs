// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for the project wizard page (?tab=rules&view=add-project, parts/project-wizard.js),
// its entry buttons in the project picker (parts/ct-shell.js) and Rules (panels/machine.js), and
// shared tracker form reuse (parts/rules-tracker.js).
import assert from 'node:assert/strict';
import { cases, css, cssAt, full, deliver, next, settle, advance, act, panel } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

function jsonRes(status, data) {
  return Promise.resolve({
    ok: status >= 200 && status < 300,
    status,
    text: () => Promise.resolve(JSON.stringify(data)),
    json: () => Promise.resolve(data),
  });
}

function mockFetch(w, { role = 'admin', handlers = {} } = {}) {
  const calls = [];
  const orig = w.fetch;
  w.fetch = (url, opts) => {
    const o = opts || {};
    const u = String(url);
    const method = (o.method || 'GET').toUpperCase();
    const path = u.split('?')[0];
    if (path === 'me' || path === '/me') {
      calls.push({ method, url: u, body: null });
      return jsonRes(200, { user: role === 'admin' ? 'alice' : 'bob', role });
    }
    if (path.startsWith('/api/projects/')) {
      const body = o.body ? JSON.parse(o.body) : null;
      calls.push({ method, url: u, body });
      const key = `${method} ${path}`;
      if (handlers[key]) return handlers[key](u, body, o);
      return jsonRes(404, { error: `unmocked ${key}` });
    }
    return orig ? orig(url, opts) : jsonRes(404, {});
  };
  return calls;
}

const sampleInspect = (overrides = {}) => ({
  source: '/repos/demo',
  kind: 'folder',
  remoteUrl: 'https://github.com/acme/demo.git',
  name: 'demo',
  defaultBranch: 'main',
  hasUncommittedChanges: true,
  tracker: {
    provider: 'github',
    host: 'github.com',
    slug: 'acme/demo',
    tracker: { type: 'github', repo: 'acme/demo' },
  },
  questions: [
    { flag: '--owner', text: 'Owner name', kind: 'text', choices: [], detected: '', required: true, safeDefault: false },
    { flag: '--test', text: 'Test command', kind: 'text', choices: [], detected: 'npm test', required: true, safeDefault: false },
    { flag: '--fast-lane', text: 'Make a fast lane?', kind: 'choice', choices: ['yes', 'no'], detected: 'no', required: true, safeDefault: true },
  ],
  ...overrides,
});

function wiz(w) { return $(w, '#project-wizard'); }

async function bootWizard(opts = {}) {
  const { query = '?tab=rules&view=add-project', role = 'admin', handlers = {}, sessionData = null, width } = opts;
  const user = role === 'admin' ? 'alice' : 'bob';
  // w.pageWrites: each request but a GET that the page sends from its first script on. Those that mockFetch answers
  // itself are in calls.
  const before = `window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: ${JSON.stringify(user)}, role: ${JSON.stringify(role)} }) };
    window.pageWrites = [];
    { const send = window.fetch; window.fetch = (url, opts) => {
      const method = (opts?.method || 'GET').toUpperCase();
      if (method !== 'GET') window.pageWrites.push(method + ' ' + url);
      return send(url, opts);
    }; }`;
  const w = v2({ query, before, width });
  if (sessionData) {
    Object.entries(sessionData).forEach(([k, v]) => w.sessionStorage.setItem(k, v));
  }
  const calls = mockFetch(w, {
    role,
    handlers: {
      'GET /api/projects/logins': () => jsonRes(200, { logins: [] }),
      'POST /api/projects/folders': (_, { path = '/repos' }) => jsonRes(200, {
        path, parent: path === '/repos' ? '/' : '/repos', git: path !== '/repos',
        folders: path === '/repos' ? ['a', 'b', 'demo', 'new-draft', '.private'].map(name => ({
          name, git: true, hidden: name.startsWith('.'),
        })) : [],
      }),
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      ...handlers,
    },
  });
  deliver(w, full());
  await settle(); await settle();
  return { w, calls };
}

async function chooseRepo(w, name) {
  act(wiz(w), 'pw-target-browse').click();
  await settle();
  const dialog = w.document.querySelector('.pw-folders');
  if (!act(dialog, 'pw-use').disabled) {
    act(dialog, 'pw-up').click();
    await settle();
  }
  assert.ok(act(dialog, 'pw-use').disabled, 'non-repository must not be selectable');
  const row = [...dialog.querySelectorAll('.pw-folder-row')].find(el => el.firstChild.textContent === name);
  assert.match(row.textContent, /git repository/);
  row.click();
  await settle();
  act(dialog, 'pw-use').click();
  assert.equal(act(wiz(w), 'pw-target').textContent, '/repos/' + name);
}

async function chooseClone(w, name) {
  act(wiz(w), 'pw-mode-url').click();
  const browse = act(wiz(w), 'pw-target-dir-browse');
  assert.ok(browse.disabled);
  assert.match(wiz(w).textContent, /Enter the repository address first/);
  const address = act(wiz(w), 'pw-target');
  address.value = 'https://example.com/team/' + name + '.git';
  address.dispatchEvent(new w.Event('input'));
  browse.click();
  await settle();
  const dialog = w.document.querySelector('.pw-folders');
  dialog.querySelector('.pw-folder-row').click();
  await settle();
  act(dialog, 'pw-use').click();
  assert.equal(act(wiz(w), 'pw-target-dir').textContent, '/repos/a/' + name);
}

async function toTrackerStep(w) {
  act(wiz(w), 'pw-next').click();
  await settle();
  await chooseRepo(w, 'demo');
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
}

const keyQuestions = () => [
  { flag: '--claude-key', text: 'Where is your Anthropic API key kept?', kind: 'text', choices: [], detected: 'none', required: false, safeDefault: true },
  { flag: '--codex-key', text: 'Where is your OpenAI API key kept?', kind: 'text', choices: [], detected: 'none', required: false, safeDefault: true },
  { flag: '--owner', text: 'Owner name', kind: 'text', choices: [], detected: 'owner', required: false, safeDefault: true },
];

function typeIn(w, name, value) {
  const el = act(wiz(w), name);
  el.value = value;
  el.dispatchEvent(new w.Event('input'));
}

function choose(w, name, value) {
  const el = act(wiz(w), name);
  el.value = value;
  el.dispatchEvent(new w.Event('change'));
}

// Bugs caught: the step asked for API keys and an owner that most users do not need, before Next worked; and a phone's
// keyboard changed the text of a name or a path.
test('the keys and the owner are under Advanced with their defaults, and Next works with none of them touched', async () => {
  const { w } = await bootWizard({ handlers: { 'POST /api/projects/inspect': () => jsonRes(200, sampleInspect({ questions: keyQuestions() })) } });
  await toTrackerStep(w);
  assert.equal(act(wiz(w), 'tracker-repo').getAttribute('autocapitalize'), 'off');
  act(wiz(w), 'pw-next').click();
  const adv =wiz(w).querySelector('details.tracker-adv');
  assert.equal(adv.open, false);
  const fields = ['pw-q-claude-key', 'pw-q-codex-key', 'pw-q-owner'].map((name) => act(adv, name));
  assert.deepEqual(fields.map((el) => el.value), ['none', 'none', 'owner']);
  assert.deepEqual([...fields[0].options].map((o) => o.textContent), ['No key', 'From the settings', 'A key file']);
  const hints = [...adv.querySelectorAll('.tracker-hint')];
  assert.deepEqual(hints.map((el) => el.textContent), ['Needed only to pay through an API and not with your login.']);
  assert.ok(hints[0].compareDocumentPosition(fields[0]) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'the line must be above the keys');

  // Only A key file shows a text field, and its path is required.
  assert.equal(act(adv, 'pw-q-claude-key-file'), null);
  choose(w, 'pw-q-claude-key', 'file');
  act(wiz(w), 'pw-next').click();
  assert.match(wiz(w).querySelector('.pw-field-err').textContent, /path of the key file/);
  for (const name of ['pw-name', 'pw-q-claude-key-file', 'pw-q-owner']) {
    const el = act(wiz(w), name);
    assert.deepEqual(['autocapitalize', 'autocorrect', 'spellcheck'].map((a) => el.getAttribute(a)), ['off', 'off', 'false'], name);
  }
  choose(w, 'pw-q-claude-key', 'none');
  assert.equal(act(wiz(w), 'pw-q-claude-key-file'), null);
  act(wiz(w), 'pw-next').click();
  assert.ok(act(wiz(w), 'pw-start'), 'Next must open Review');
});

// Bugs caught: after a key file that is not there, the only way on was a new job; only the tab that started the job (this
// one did not) had its answers; and a refused answer closed the step.
test('Change the answers opens the step Project with the values kept, and the same job goes on with the new ones', async () => {
  const reason = 'the key file /keys/none.txt is not there';
  const refusal = 'setup wrote --owner in the pack before it failed';
  let failed = true, refuse = true;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-key',
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, {
        kind: 'add', name: 'demo', targetDir: '/repos/demo', questions: keyQuestions(),
        answers: { '--claude-key': ['/keys/none.txt'], '--owner': ['team-a'] },
      }),
      'POST /api/projects/retry': () => {
        if (refuse) { refuse = false; return jsonRes(409, { error: refusal }); }
        failed = false;
        return jsonRes(202, { id: 'job-key', state: 'running' });
      },
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-key', kind: 'add', state: failed ? 'failed' : 'running', name: 'demo', targetDir: '/repos/demo',
        steps: [{ name: 'check', state: 'done' }, { name: 'setup', state: failed ? 'failed' : 'running', lastLine: '', reason: failed ? reason : null }],
      }),
    },
  });
  assert.ok(act(wiz(w), 'pw-retry'), 'Try again must stay beside it');
  act(wiz(w), 'pw-change-answers').click();
  await settle(); await settle();
  assert.deepEqual(calls.find((c) => c.url === '/api/projects/inspect').body, { job: 'job-key' });
  assert.match(wiz(w).textContent, /the key file \/keys\/none\.txt is not there/);
  assert.deepEqual(['pw-name', 'pw-q-claude-key-file', 'pw-q-owner'].map((n) => act(wiz(w), n).value), ['demo', '/keys/none.txt', 'team-a']);

  choose(w, 'pw-q-claude-key', 'none');
  typeIn(w, 'pw-name', 'demo-2');
  act(wiz(w), 'pw-setup-again').click();
  await settle(); await settle();
  assert.ok(wiz(w).textContent.includes(refusal) || w.document.body.textContent.includes(refusal), 'the refusal must show');
  assert.equal(act(wiz(w), 'pw-name').value, 'demo-2', 'a refused answer must not close the step or drop the values');

  advance(w, 3000); // the button takes no click while it shows the result
  act(wiz(w), 'pw-setup-again').click();
  await settle(); await settle();
  assert.deepEqual(calls.filter((c) => c.url === '/api/projects/retry').at(-1).body, {
    id: 'job-key', answers: { setupArgs: ['--owner', 'team-a'], name: 'demo-2' },
  });
  assert.equal(calls.filter((c) => c.url === '/api/projects/start').length, 0, 'no second job');
  assert.match(wiz(w).textContent, /Job job-key: running/);
});

test('shots must recognize Setup and Add project even though neither has a panel', async () => {
  const { w } = await bootWizard({ query: '?tab=rules&view=setup' });
  const main = w.document.querySelector('main');
  assert.equal(main.dataset.drawn, 'rules/setup');
  w.DASH_APP.openAddProject();
  await settle();
  assert.equal(wiz(w).hidden, false);
  assert.equal(main.dataset.drawn, 'rules/add-project');
});

// The wizard had an address but no tab in the Rules ribbon.
test('The Add project tab opens the wizard from Rules', async () => {
  const { w } = await bootWizard({ query: '?tab=rules&view=projects' });
  const tab = $(w, '#sub-add-project');
  assert.equal(tab.textContent, '+ Add project');
  tab.click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'add-project');
  assert.equal(wiz(w).hidden, false);
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start');
});

// Bug caught: Add project button missing from project picker or Rules All projects, or failing to open Start at ?tab=rules&view=add-project.
test('D1: clicking Add project in project picker and in Rules opens Start at wizard address', async () => {
  const { w } = await bootWizard({ query: '?tab=rules&view=projects' });
  // From Rules -> All projects
  const rulesBtn = act(panel(w, 'machine-all'), 'add-project');
  assert.ok(rulesBtn && rulesBtn.textContent === 'Add project', 'Rules All projects should show Add project button');
  rulesBtn.click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'rules');
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'add-project');
  assert.equal(wiz(w).hidden, false);
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start');

  // Navigate back to live and open via project picker (Scope popover)
  $(w, '#nav-live').click();
  await settle();
  assert.equal(wiz(w).hidden, true, 'leaving wizard should hide it');
  $(w, '#pill-scope').click();
  await settle();
  const scopeBtn = act($(w, '#scope-pop'), 'add-project');
  assert.ok(scopeBtn && scopeBtn.textContent === 'Add project', 'project picker should show Add project button');
  scopeBtn.click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'rules');
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'add-project');
  assert.equal(wiz(w).hidden, false);
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start');
});

// Bug caught: non-admin members seeing Add project buttons or entering the wizard form instead of an admin-needed notice.
test('D2: non-admin sees no Add project button and wizard address says an admin is needed', async () => {
  const { w, calls } = await bootWizard({ query: '?tab=rules&view=projects', role: 'member' });
  assert.equal(panel(w, 'machine-all').querySelector('[data-act="add-project"]'), null, 'Rules must hide Add project for non-admin');
  $(w, '#pill-scope').click();
  await settle();
  assert.equal($(w, '#scope-pop').querySelector('[data-act="add-project"]'), null, 'project picker must hide Add project for non-admin');

  w.history.pushState(null, '', '?tab=rules&view=add-project');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.equal(wiz(w).hidden, false);
  assert.match(wiz(w).textContent, /admin is needed/i);
  assert.equal(wiz(w).querySelector('[data-act="pw-next"]'), null, 'non-admin must not see wizard controls');
  assert.equal(calls.filter((c) => c.url.startsWith('/api/projects/')).length, 0, 'non-admin must make no project API calls');
});

test('Clearing the address must not lose the chosen clone parent on validation redraw or draft reload', async () => {
  const { w } = await bootWizard();
  act(wiz(w), 'pw-next').click();
  await chooseClone(w, 'demo');
  function address(page, value) {
    const input = act(wiz(page), 'pw-target');
    input.value = value;
    input.dispatchEvent(new page.Event('input'));
  }
  address(w, '');
  act(wiz(w), 'pw-next').click();
  assert.ok(wiz(w).querySelector('.pw-field-err'));
  const key = 'conveyor-project-wizard-draft';
  const draft = w.sessionStorage.getItem(key);
  address(w, 'https://example.com/team/other.git');
  assert.equal(act(wiz(w), 'pw-target-dir').textContent, '/repos/a/other');

  const { w: restored } = await bootWizard({ sessionData: { [key]: draft } });
  assert.ok(act(wiz(restored), 'pw-target-dir-browse').disabled);
  address(restored, 'https://example.com/team/new.git');
  assert.equal(act(wiz(restored), 'pw-target-dir').textContent, '/repos/a/new');
});

test('Browse sends the selected clone destination with the repository name and no .git suffix', async () => {
  const { w, calls } = await bootWizard({ handlers: {
    'POST /api/projects/start': () => jsonRes(202, { id: 'clone', state: 'running' }),
    'GET /api/projects/job': () => jsonRes(200, { id: 'clone', state: 'done', steps: [] }),
  } });
  const click = key => act(wiz(w), key).click();
  click('pw-next');
  await chooseClone(w, 'demo');
  click('pw-next');
  await settle();
  click('tracker-pick-local');
  click('pw-next');
  const owner = act(wiz(w), 'pw-q-owner');
  owner.value = 'team';
  owner.dispatchEvent(new w.Event('input'));
  click('pw-next');
  click('pw-start');
  await settle();
  const { body } = calls.find(c => c.url === '/api/projects/start');
  assert.equal(body.target, 'https://example.com/team/demo.git');
  assert.equal(body.answers.targetDir, '/repos/a/demo');
});

test('Browse failure shows the reason and retry without committing a path or accepting a late reply', async () => {
  let retry;
  const { w } = await bootWizard({ handlers: {
    'POST /api/projects/folders': (_, { path }) => {
      if (!path || path === '/repos') return jsonRes(200, {
        path: '/repos', parent: '/', git: false, folders: [{ name: '.private', git: true, hidden: true }],
      });
      if (!retry) {
        retry = true;
        return jsonRes(403, { error: 'Cannot read .private' });
      }
      return new Promise(resolve => { retry = resolve; });
    },
  } });
  act(wiz(w), 'pw-next').click();
  const browse = act(wiz(w), 'pw-target-browse');
  browse.click();
  await settle();
  const dialog = w.document.querySelector('.pw-folders');
  assert.equal(dialog.querySelector('.pw-folder-row'), null);
  assert.match(act(dialog, 'pw-hidden').textContent, /Show hidden folders \(1\)/);
  act(dialog, 'pw-hidden').click();
  dialog.querySelector('.pw-folder-row').click();
  await settle();
  assert.match(dialog.textContent, /Cannot read .private/);
  assert.ok(act(dialog, 'pw-use').disabled);
  assert.equal(act(dialog, 'pw-retry-folders').textContent, 'Try again');
  act(dialog, 'pw-retry-folders').click();
  assert.match(dialog.textContent, /Loading folders/);
  act(dialog, 'pw-up').click();
  await settle();
  retry(jsonRes(200, { path: '/repos/.private', parent: '/repos', git: true, folders: [] }));
  await settle();
  assert.equal(dialog.querySelector('code').textContent, '/repos');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(w.document.activeElement, browse);
  assert.equal(act(wiz(w), 'pw-target').textContent, 'No folder chosen');
});

test('the wizard address box does not use the 14ch row width as its height', async () => {
  const { w } = await bootWizard();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-mode-url').click();
  const style = w.document.createElement('style');
  style.textContent = css;
  w.document.head.append(style);
  const folder = wiz(w).querySelector('.tracker-field > input.field.tracker-input[data-act="pw-target"]');
  const box = w.getComputedStyle(folder);
  assert.equal(box.flexBasis, 'auto');
  assert.equal(box.flexGrow, '0');

  const row = w.document.createElement('div');
  row.className = 'answer';
  const input = w.document.createElement('input');
  input.className = 'field';
  row.append(input);
  w.document.body.append(row);
  // jsdom resolves ch to pixels using the input's font.
  const basis = w.getComputedStyle(input).flexBasis;
  input.style.flexBasis = '14ch';
  assert.equal(basis, w.getComputedStyle(input).flexBasis);
});

// Bug caught: provider picker leaking another tracker's fields or missing Local's no-account message.
test('D3: selecting each of the five trackers shows only its own fields', async () => {
  const { w } = await bootWizard();
  await toTrackerStep(w);
  const el = () => wiz(w);

  // GitHub
  act(el(), 'tracker-pick-github').click();
  await settle();
  assert.ok(el().querySelector('[data-act="tracker-repo"]'), 'GitHub needs repository field');
  assert.ok(el().querySelector('[data-act="tracker-auth-cli"]'), 'GitHub needs sign-in choices');
  assert.equal(el().querySelector('[data-act="tracker-org"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-team"]'), null);

  // GitLab
  act(el(), 'tracker-pick-gitlab').click();
  await settle();
  assert.ok(el().querySelector('[data-act="tracker-host"]'), 'GitLab needs host field');
  assert.ok(el().querySelector('[data-act="tracker-repo"]'), 'GitLab needs project path field');
  assert.equal(el().querySelector('[data-act="tracker-org"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-team"]'), null);

  // Azure DevOps
  act(el(), 'tracker-pick-azure-devops').click();
  await settle();
  assert.ok(el().querySelector('[data-act="tracker-org"]'), 'Azure DevOps needs organization field');
  assert.ok(el().querySelector('[data-act="tracker-project"]'), 'Azure DevOps needs project field');
  assert.equal(el().querySelector('[data-act="tracker-repo"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-team"]'), null);

  // Linear
  act(el(), 'tracker-pick-linear').click();
  await settle();
  assert.ok(el().querySelector('[data-act="tracker-team"]'), 'Linear needs team field');
  assert.equal(el().querySelector('[data-act="tracker-repo"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-org"]'), null);

  // Local
  act(el(), 'tracker-pick-local').click();
  await settle();
  assert.match(el().textContent, /No account is needed/i);
  assert.equal(el().querySelector('[data-act="tracker-repo"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-org"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-team"]'), null);
  assert.equal(el().querySelector('[data-act="tracker-auth-token"]'), null);
});

// Bug caught: stale "Connection works" result staying visible after editing owner/repository, or test failures hiding reasons.
test('D4 & D5: Test connection shows success and failed check reasons, and typing in owner/repository clears old result', async () => {
  let okReply = true;
  const { w } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      'POST /api/projects/test': () => jsonRes(200, okReply ? {
        ok: true,
        checks: [
          { name: 'auth', ok: true, detail: 'token valid' },
          { name: 'access', ok: true, detail: 'readable' },
        ],
      } : {
        ok: false,
        checks: [
          { name: 'auth', ok: false, detail: 'bad credentials' },
        ],
      }),
    },
  });
  await toTrackerStep(w);

  // Good connection test
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  assert.match(wiz(w).textContent, /Connection works/);

  // Typing in owner/repository clears old result immediately
  const repoInp = wiz(w).querySelector('input[placeholder="owner/repository"]');
  assert.ok(repoInp, 'GitHub repository field should have placeholder owner/repository');
  repoInp.value = 'acme/other';
  repoInp.dispatchEvent(new w.Event('input'));
  assert.doesNotMatch(wiz(w).textContent, /Connection works/, 'editing owner/repository must clear old result');

  // Bad connection test shows failed check with reason
  okReply = false;
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  assert.doesNotMatch(wiz(w).textContent, /Connection works/);
  assert.match(wiz(w).textContent, /auth/);
  assert.match(wiz(w).textContent, /bad credentials/);
});

// Bug caught: Next advancing past a step with missing required answer, or Back / step-list losing answers.
test('D6 & D7: Next enforces required fields inline, and Back plus step-list links keep answers', async () => {
  const { w } = await bootWizard();

  // Start -> Repository
  act(wiz(w), 'pw-next').click();
  await settle();
  // Missing target stays on Repository with error
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.ok(wiz(w).querySelector('.pw-field-err'), 'missing required target must show inline error');

  // Fill target -> inspect -> Issue tracker
  await chooseRepo(w, 'demo');
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  assert.match(wiz(w).textContent, /changes that are not committed/i, 'should warn about uncommitted changes');

  // Issue tracker -> Project
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
  // Missing required --owner stays on Project with inline error
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
  assert.ok(wiz(w).querySelector('.pw-field-err'), 'missing required setup question must show inline error');

  // Fill required --owner -> Review
  const ownerInp = act(wiz(w), 'pw-q-owner');
  ownerInp.value = 'team-a';
  ownerInp.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Review');

  // Back to Project keeps answer
  act(wiz(w), 'pw-back').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-q-owner').value, 'team-a');

  // Click Start in step list, then Repository in step list; answers stay
  act(wiz(w), 'pw-step-0').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start');
  act(wiz(w), 'pw-step-1').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.equal(act(wiz(w), 'pw-target').textContent, '/repos/demo');
});

test('typing a lint command shows its files without losing focus, and No tests yet hides the test command', async () => {
  const questions = [
    { flag: '--lint', text: 'Lint command', kind: 'text', choices: [], detected: 'no', required: false, safeDefault: false },
    { flag: '--lint-files', text: 'Lint files', kind: 'list', choices: [], detected: ['*.rs'], required: true, safeDefault: false },
    { flag: '--no-tests', text: 'No tests yet', kind: 'choice', choices: ['yes', 'no'], detected: 'no', required: false, safeDefault: false },
    { flag: '--test', text: 'Test command', kind: 'text', choices: [], detected: null, required: true, safeDefault: false },
  ];
  const { w } = await bootWizard({ handlers: { 'POST /api/projects/inspect': () => jsonRes(200, sampleInspect({ questions })) } });
  await toTrackerStep(w);
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-q-lint-files'), null, 'no lint asks for no files');
  const lint = act(wiz(w), 'pw-q-lint');
  lint.focus();
  lint.value = 'cargo';
  lint.dispatchEvent(new w.Event('input'));
  assert.equal(act(wiz(w), 'pw-q-lint-files').value, '*.rs');
  assert.equal(w.document.activeElement, act(wiz(w), 'pw-q-lint'), 'the redraw must keep the field in use');
  const none = act(wiz(w), 'pw-q-no-tests');
  none.value = 'yes';
  none.dispatchEvent(new w.Event('change'));
  assert.equal(act(wiz(w), 'pw-q-test'), null);
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.match(wiz(w).textContent, /--lint cargo --lint-files \*\.rs --no-tests yes/);
});

test('a failed login read can be retried without restarting the wizard', async () => {
  let reads = 0;
  const { w } = await bootWizard({
    handlers: {
      'GET /api/projects/logins': () => ++reads === 1
        ? jsonRes(502, { error: 'Host timed out' })
        : jsonRes(200, { logins: [{ type: 'github', ref: 'shared' }] }),
    },
  });
  await toTrackerStep(w);
  assert.match(act(wiz(w), 'pw-login-message').textContent, /Host timed out/);
  act(wiz(w), 'pw-login-retry').click();
  await settle();
  assert.equal(reads, 2);
  assert.equal(act(wiz(w), 'pw-login-message').textContent, '');
  assert.equal(act(wiz(w), 'tracker-auth-saved').disabled, false);
  assert.equal(act(wiz(w), 'tracker-auth-new').disabled, false);
});

test('a used login blocks Next, and switching to a saved login sends no replacement credentials', async () => {
  const { w, calls } = await bootWizard({
    handlers: {
      'GET /api/projects/logins': () => jsonRes(200, { logins: [
        { type: 'github', ref: 'github-demo' }, { type: 'gitlab', ref: 'github-demo-2' },
        { type: 'github', ref: 'shared' },
      ] }),
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect({ questions: [] })),
      'POST /api/projects/start': () => jsonRes(400, { error: 'Stop after submission' }),
    },
  });
  await toTrackerStep(w);
  const click = (key) => act(wiz(w), key).click();
  click('tracker-auth-new');
  const name = act(wiz(w), 'tracker-auth-ref');
  assert.equal(name.value, 'github-demo-3');
  const token = act(wiz(w), 'tracker-token-input');
  token.value = 'unsaved-token';
  token.dispatchEvent(new w.Event('input'));
  name.value = 'shared';
  name.dispatchEvent(new w.Event('input'));
  assert.equal(act(wiz(w), 'pw-login-message').textContent, 'A login with this name exists. Use it, or choose another name.');
  click('pw-next');
  click('tracker-auth-saved');
  const saved = act(wiz(w), 'tracker-saved-login');
  assert.deepEqual(Array.from(saved.options, (o) => o.value), ['github-demo', 'shared']);
  saved.value = 'shared';
  saved.dispatchEvent(new w.Event('change'));
  assert.equal(act(wiz(w), 'pw-login-message').textContent, '');
  click('pw-next');
  click('pw-next');
  assert.match(wiz(w).textContent, /Saved login \(shared\)/);
  click('pw-start');
  await settle();
  const { body } = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(body.answers.tracker.authRef, 'shared');
  assert.equal('authRef' in body.answers, false);
  assert.equal('token' in body, false);
});

// Bug caught: start POST sent before clicking Set up project on Review, or token leaked into URL/storage.
test('D8 & D12: zero start requests before Review confirm, one after, and token never in URL or storage', async () => {
  const secretTok = 'ghp_super_secret_token_987654';
  const { w, calls } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-101', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-101',
        state: 'done',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [{ name: 'check', state: 'done', lastLine: 'ok', reason: null }],
      }),
    },
  });
  await toTrackerStep(w);
  act(wiz(w), 'tracker-auth-new').click();
  await settle();
  const tokInp = act(wiz(w), 'tracker-token-input');
  tokInp.value = secretTok;
  tokInp.dispatchEvent(new w.Event('input'));

  // Advance to Project -> fill required owner -> advance to Review
  act(wiz(w), 'pw-next').click();
  await settle();
  const ownerInp = act(wiz(w), 'pw-q-owner');
  ownerInp.value = 'team-a';
  ownerInp.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();

  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Review');
  assert.equal(calls.filter((c) => c.url === '/api/projects/start').length, 0, 'no start call before Set up project');

  // Verify token is nowhere in URL or browser storage before start
  assert.ok(!w.location.href.includes(secretTok), 'token must not appear in URL');
  assert.ok(!JSON.stringify(Object.entries(w.localStorage)).includes(secretTok), 'token must not appear in localStorage');
  assert.ok(!JSON.stringify(Object.entries(w.sessionStorage)).includes(secretTok), 'token must not appear in sessionStorage');

  // Confirm start
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const starts = calls.filter((c) => c.url === '/api/projects/start');
  assert.equal(starts.length, 1, 'exactly one start POST after clicking Set up project');
  assert.equal(starts[0].body.token, secretTok, 'token sent at top level');
  assert.equal('token' in (starts[0].body.answers || {}), false, 'answers must not contain token');

  // Verify token is nowhere in URL or browser storage after start
  assert.ok(!w.location.href.includes(secretTok), 'token must not appear in URL after start');
  assert.ok(!JSON.stringify(Object.entries(w.localStorage)).includes(secretTok), 'token must not appear in localStorage after start');
  assert.ok(!JSON.stringify(Object.entries(w.sessionStorage)).includes(secretTok), 'token must not appear in sessionStorage after start');

  // Reload before Review with saved draft (no token) keeps answers and asks for token again.
  const draftRaw = JSON.stringify({
    step: 4, maxStep: 4, target: '/repos/demo', targetDir: '', mode: 'folder',
    inspectResult: sampleInspect(), inspectedTarget: '/repos/demo', projectName: 'demo',
    qAnswers: { '--owner': 'team-a', '--test': 'npm test', '--fast-lane': 'no' },
    tracker: { draft: { type: 'github', host: 'github.com', repo: 'acme/demo' }, authMethod: 'token', authRef: 'gh-default', envVar: 'GH_TOKEN', template: 'Agile', advOpen: false },
    needsToken: true,
  });
  const rel = await bootWizard({ query: '?tab=rules&view=add-project', sessionData: { 'conveyor-project-wizard-draft': draftRaw } });
  assert.equal(wiz(rel.w).querySelector('.onboard-body h3').textContent, 'Review');
  assert.match(wiz(rel.w).textContent, /Enter your token again/i);
  assert.ok(wiz(rel.w).querySelector('[data-act="pw-review-token"]'), 'reload before Review must prompt for token again');
});

// Bug caught: job status not polling every 2s, failing to stop polling when done, or losing job id on reload.
test('D9 & D10: Set up polls within 2s until done, stops polling after done, and reload restores the same job', async () => {
  let finishJob = false;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-202',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, finishJob ? {
        id: 'job-202',
        state: 'done',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [
          { name: 'check', state: 'done', lastLine: 'ok', reason: null },
          { name: 'setup', state: 'done', lastLine: 'pack written', reason: null },
        ],
      } : {
        id: 'job-202',
        state: 'running',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [
          { name: 'check', state: 'done', lastLine: 'ok', reason: null },
          { name: 'setup', state: 'running', lastLine: 'writing pack', reason: null },
        ],
      }),
    },
  });

  // Initial load restores job-202 from URL (D10) and draws setup step as running (D9)
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-202');
  assert.match(wiz(w).textContent, /job-202/);
  const stepsBefore = Array.from(wiz(w).querySelectorAll('.pw-job-step'));
  assert.equal(stepsBefore.length, 2);
  assert.ok(stepsBefore[0].classList.contains('pw-job-done'));
  assert.equal(stepsBefore[0].querySelector('.chip').textContent, 'done');
  assert.ok(stepsBefore[1].classList.contains('pw-job-running'));
  assert.equal(stepsBefore[1].querySelector('.chip').textContent, 'running');

  // E11: leaving a running job to Live and returning via Rules restores ?job= and keeps it running.
  $(w, '#nav-live').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), null, 'leaving wizard must drop job param');
  $(w, '#nav-rules').click();
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-202', 'returning via Rules must restore running job id');
  assert.match(wiz(w).textContent, /job-202/);
  assert.ok(wiz(w).querySelectorAll('.pw-job-step')[1].classList.contains('pw-job-running'));
  // Clicking Add project while the job runs must keep it and its URL id.
  $(w, '#pill-scope').click(); await settle();
  act($(w, '#scope-pop'), 'add-project').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-202', 'Add project must not drop a running job id');

  // Advance virtual clock 2000ms -> polls again, setup step transitions running -> done (D9, E13)
  const pollsBeforeDone = calls.filter((c) => c.url.startsWith('/api/projects/job')).length;
  finishJob = true;
  advance(w, 2000);
  await settle(); await settle();
  const jobCallsAfterDone = calls.filter((c) => c.url.startsWith('/api/projects/job')).length;
  assert.equal(jobCallsAfterDone, pollsBeforeDone + 1);
  const stepsAfter = Array.from(wiz(w).querySelectorAll('.pw-job-step'));
  assert.equal(stepsAfter.length, 2);
  assert.ok(stepsAfter[0].classList.contains('pw-job-done'));
  assert.equal(stepsAfter[0].querySelector('.chip').textContent, 'done');
  assert.ok(stepsAfter[1].classList.contains('pw-job-done'));
  assert.equal(stepsAfter[1].querySelector('.chip').textContent, 'done');
  assert.match(wiz(w).textContent, /Project added/);

  // Advance another 6000ms -> no further polls after terminal state
  advance(w, 6000);
  await settle(); await settle();
  assert.equal(calls.filter((c) => c.url.startsWith('/api/projects/job')).length, jobCallsAfterDone, 'must stop polling after job ends');
});

test('Add project must escape a failed job and a missing job after Back', async () => {
  let missing = false;
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-501',
    handlers: { 'GET /api/projects/job': () => missing ? jsonRes(404, { error: 'Job not found' })
      : jsonRes(200, { id: 'job-501', state: 'failed', steps: [] }) },
  });
  assert.ok(act(wiz(w), 'pw-retry'));
  async function startOver() {
    $(w, '#pill-scope').click();
    await settle();
    act($(w, '#scope-pop'), 'add-project').click();
    await settle();
    assert.equal(new URL(w.location.href).searchParams.get('job'), null);
    assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start');
  }
  await startOver();
  missing = true;
  w.history.back();
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /Job not found/);
  await startOver();
});

// Bug caught: Try again failing to retry the failed job or dropping done status on earlier steps.
test('D11: Try again retries failed job from failed step while keeping earlier steps done', async () => {
  let retried = false;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-303',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, retried ? {
        id: 'job-303',
        state: 'running',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [
          { name: 'check', state: 'done', lastLine: 'ok', reason: null },
          { name: 'credential', state: 'done', lastLine: 'saved', reason: null },
          { name: 'setup', state: 'running', lastLine: 'retrying setup', reason: null },
        ],
      } : {
        id: 'job-303',
        state: 'failed',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [
          { name: 'check', state: 'done', lastLine: 'ok', reason: null },
          { name: 'credential', state: 'done', lastLine: 'saved', reason: null },
          { name: 'setup', state: 'failed', lastLine: 'boom', reason: 'missing flag' },
        ],
      }),
      'POST /api/projects/retry': () => {
        retried = true;
        return jsonRes(202, { id: 'job-303', state: 'running' });
      },
    },
  });

  assert.match(wiz(w).textContent, /missing flag/);
  // E11: leaving a failed job to Live and returning via Rules keeps it and its Try again action.
  $(w, '#nav-live').click();
  await settle();
  $(w, '#nav-rules').click();
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-303');
  const retryBtn = act(wiz(w), 'pw-retry');
  assert.ok(retryBtn, 'failed job must show Try again button');
  retryBtn.click();
  await settle(); await settle();

  const retryCalls = calls.filter((c) => c.url === '/api/projects/retry');
  assert.equal(retryCalls.length, 1);
  assert.equal(retryCalls[0].body.id, 'job-303');
  const items = Array.from(wiz(w).querySelectorAll('.pw-job-step'), (el) => el.textContent);
  assert.match(items[0], /done/);
  assert.match(items[1], /done/);
  assert.match(items[2], /running/);
});

// Bug caught (E1, E5, E8, E9): Start showed unrequested "next update" text; step list jumped past an edited target;
// changing to a repo with no detected tracker kept the old tracker; switching from clone URL to folder sent a hidden targetDir.
test('E1/E5/E8/E9: no next-update line, step list blocks uninspected target, undetected repo clears tracker, hidden targetDir omitted', async () => {
  const { w, calls } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': (_u, body) => (body.target === '/repos/b'
        ? jsonRes(200, sampleInspect({ source: '/repos/b', remoteUrl: null, name: 'b', tracker: null }))
        : jsonRes(200, sampleInspect({ source: body.target }))),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-401', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-401', state: 'done', name: 'b', targetDir: '/repos/b', steps: [] }),
    },
  });
  assert.doesNotMatch(wiz(w).textContent, /next update/i, 'Start step must not show coming-soon text');

  // Switch to URL mode, enter a clone folder, then switch back to folder mode.
  act(wiz(w), 'pw-next').click(); await settle();
  await chooseClone(w, 'stale-clone');
  act(wiz(w), 'pw-mode-folder').click(); await settle();
  assert.equal(wiz(w).querySelector('[data-act="pw-target-dir"]'), null);

  // Inspect /repos/a and walk to Review.
  await chooseRepo(w, 'a');
  act(wiz(w), 'pw-next').click(); await settle(); await settle();
  assert.equal(act(wiz(w), 'tracker-repo').value, 'acme/demo');
  act(wiz(w), 'pw-next').click(); await settle();
  const owner = act(wiz(w), 'pw-q-owner');
  owner.value = 'team-a'; owner.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Review');

  // Go back to Repository, change target to /repos/b, verify Review step cannot be jumped to without re-inspect.
  act(wiz(w), 'pw-step-1').click(); await settle();
  await chooseRepo(w, 'b');
  assert.equal(act(wiz(w), 'pw-step-4').disabled, true, 'forward step link must disable after target change');
  act(wiz(w), 'pw-step-4').click(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');

  // Inspect /repos/b (no detected tracker) -> tracker repo must clear, not keep acme/demo.
  act(wiz(w), 'pw-next').click(); await settle(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  assert.equal(act(wiz(w), 'tracker-repo').value, '', 'undetected tracker must clear previous repository');

  // Switch to Local, answer required field, verify Review and start payload omit the hidden clone path.
  act(wiz(w), 'tracker-pick-local').click(); await settle();
  act(wiz(w), 'pw-next').click(); await settle();
  const owner2 = act(wiz(w), 'pw-q-owner');
  owner2.value = 'team-b'; owner2.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click(); await settle();
  assert.doesNotMatch(wiz(w).textContent, /stale-clone/);
  act(wiz(w), 'pw-start').click(); await settle(); await settle();
  const startCall = calls.find((c) => c.url === '/api/projects/start');
  assert.ok(startCall, 'start request should have been sent');
  assert.equal(startCall.body.target, '/repos/b');
  assert.equal('targetDir' in startCall.body.answers, false, 'hidden clone folder must not be sent');
});

// Bug caught (E2, E3, E6, E7): ended job reopened instead of Start; live update dropped focus/fold;
// one 504 stopped polling; stale connection test showed "Connection works" for a changed repo.
test('E2/E3/E6/E7: Add project resets ended job, snapshot keeps focus/fold, 504 keeps polling, stale test ignored', async () => {
  let resolveTest;
  let pollN = 0;
  const { w, calls } = await bootWizard({
    handlers: {
      'POST /api/projects/test': () => new Promise((res) => { resolveTest = res; }),
      'GET /api/projects/job': () => {
        pollN += 1;
        if (pollN === 1) return jsonRes(504, { error: 'timed out' });
        return jsonRes(200, { id: 'job-500', state: 'done', name: 'demo', targetDir: '/repos/demo', steps: [{ name: 'check', state: 'done' }] });
      },
    },
  });

  // E7: start Test connection for acme/demo, change to acme/other before reply, resolve old reply ok.
  await toTrackerStep(w);
  act(wiz(w), 'tracker-test').click(); await settle();
  const repoInp = act(wiz(w), 'tracker-repo');
  repoInp.value = 'acme/other'; repoInp.dispatchEvent(new w.Event('input'));
  resolveTest({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ok: true, checks: [{ name: 'auth', ok: true }] })), json: () => Promise.resolve({ ok: true, checks: [{ name: 'auth', ok: true }] }) });
  await settle(); await settle();
  assert.doesNotMatch(wiz(w).textContent, /Connection works/, 'stale test reply must not appear for edited repo');

  // E3: on Project step, open Advanced, focus Project name, deliver live snapshot -> focus & fold survive.
  act(wiz(w), 'pw-next').click(); await settle();
  const adv = wiz(w).querySelector('details.tracker-adv');
  adv.open = true; adv.dispatchEvent(new w.Event('toggle'));
  const nameInp = act(wiz(w), 'pw-name');
  nameInp.focus();
  next(w, full());
  await settle(); await settle();
  assert.equal(w.document.activeElement, nameInp, 'live snapshot must keep focus on Project name');
  assert.equal(wiz(w).querySelector('details.tracker-adv').open, true, 'live snapshot must keep Advanced fold open');

  // E6: 504 on first job poll shows error but schedules retry; next poll finishes and clears error.
  w.history.pushState(null, '', '?tab=rules&view=add-project&job=job-500');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.match(wiz(w).textContent, /timed out/);
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(calls.filter((c) => c.url.startsWith('/api/projects/job')).length, 2, 'polling must continue after 504');
  assert.match(wiz(w).textContent, /Project added/);
  assert.doesNotMatch(wiz(w).textContent, /timed out/);

  // E2 & E11: clicking Add project on an ended job opens Start without ?job=, and Back still holds the ended job id.
  $(w, '#pill-scope').click(); await settle();
  act($(w, '#scope-pop'), 'add-project').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), null, 'Add project on ended job must drop job param');
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start', 'Add project must open Start after job ended');
  w.history.back();
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-500', 'previous history entry must keep ended job id');
  // Leaving an ended job to Live and clicking Add project in picker also opens Start without ?job=.
  $(w, '#nav-live').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), null, 'leaving wizard must drop job param');
  $(w, '#pill-scope').click(); await settle();
  act($(w, '#scope-pop'), 'add-project').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Start', 'Add project must open Start after job ended');
});

// Bug caught: Back to a done job and Forward to a new project URL called clearState() in syncJobFromUrl, deleting the typed folder and its saved draft.
test('F1: Back to a done job and Forward keeps the new project chosen folder and saved draft', async () => {
  const draftKey = 'conveyor-project-wizard-draft';
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-600',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-600',
        state: 'done',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [{ name: 'check', state: 'done', lastLine: 'ok', reason: null }],
      }),
    },
  });
  assert.match(wiz(w).textContent, /Project added/);

  // Click Add project, advance to Repository, and choose a new folder.
  $(w, '#pill-scope').click(); await settle();
  act($(w, '#scope-pop'), 'add-project').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), null);
  act(wiz(w), 'pw-next').click();
  await settle();
  await chooseRepo(w, 'new-draft');
  assert.equal(JSON.parse(w.sessionStorage.getItem(draftKey)).target, '/repos/new-draft');

  // Press Back to the done job, let it load as done, then press Forward to the new project.
  w.history.back();
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), 'job-600');
  assert.match(wiz(w).textContent, /Project added/);

  w.history.forward();
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('job'), null, 'Forward must stay on the no-job URL');
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository', 'Forward must return to the Repository step');
  assert.equal(act(wiz(w), 'pw-target').textContent, '/repos/new-draft', 'Forward must keep the chosen folder');
  const saved = JSON.parse(w.sessionStorage.getItem(draftKey) || 'null');
  assert.ok(saved, 'Forward must not delete the saved draft');
  assert.equal(saved.target, '/repos/new-draft', 'saved draft must keep the chosen folder');
});

function fullWithProject(name) {
  const snap = full();
  snap.panels.machine.data.repos.push(name);
  snap.panels.machine.data.projects.push({
    ...snap.panels.machine.data.projects[0],
    repo: name,
    needs: [],
    belt: [],
    queue: [],
    held: [
      { repo: name, card: null, issue: 1, title: 'First held', url: `https://github.com/acme/${name}/issues/1` },
      { repo: name, card: null, issue: 2, title: 'Second held', url: `https://github.com/acme/${name}/issues/2` },
      { repo: name, card: null, issue: 3, title: 'Third held', url: `https://github.com/acme/${name}/issues/3` },
    ],
    order: [],
  });
  const baseBoard = snap.panels.board.data;
  baseBoard.repos = ['sample', name];
  baseBoard.others = {
    [name]: {
      ...baseBoard,
      repo: name,
      held: [
        { repo: name, card: null, issue: 1, title: 'First held', url: `https://github.com/acme/${name}/issues/1` },
        { repo: name, card: null, issue: 2, title: 'Second held', url: `https://github.com/acme/${name}/issues/2` },
        { repo: name, card: null, issue: 3, title: 'Third held', url: `https://github.com/acme/${name}/issues/3` },
      ],
      queue: [],
      cards: [],
      skipped: [],
      waits: [],
    },
  };
  const baseRules = snap.panels.rules.data;
  baseRules.repos = ['sample', name];
  baseRules.others = {
    [name]: {
      ...baseRules,
      repo: name,
      repoUrl: `https://github.com/acme/${name}`,
      control: { ...baseRules.control, onboarded: null, held: [1, 2, 3], start: 'held' },
      held: [
        { repo: name, card: null, issue: 1, title: 'First held', url: `https://github.com/acme/${name}/issues/1` },
        { repo: name, card: null, issue: 2, title: 'Second held', url: `https://github.com/acme/${name}/issues/2` },
        { repo: name, card: null, issue: 3, title: 'Third held', url: `https://github.com/acme/${name}/issues/3` },
      ],
      queue: [],
      skipped: [],
      waits: [],
    },
  };
  return snap;
}

// Bug caught: finish page dropped summary fields, hid doctor faults/fixes or "not ready to build" line, or showed them when no fault was present.
test('finish page shows summary, lists doctor faults with fixes when present, and hides them when clean', async () => {
  const faultyJob = {
    id: 'job-doc-bad',
    state: 'failed',
    name: 'demo',
    targetDir: '/srv/demo',
    source: 'https://github.com/acme/demo.git',
    tracker: { type: 'github', host: 'github.com', repo: 'acme/demo' },
    steps: [
      { name: 'check', state: 'done', lastLine: 'ok', reason: null },
      { name: 'setup', state: 'done', lastLine: 'wrote control', reason: null, heldCount: 3 },
      {
        name: 'doctor',
        state: 'failed',
        lastLine: 'build readiness: not ready',
        reason: 'build readiness: not ready',
        buildReadiness: 'not ready',
        heldCount: 3,
        faults: [
          { issue: 'gh signed in', fix: 'run `conveyor login gh`' },
          { issue: 'node 20 or newer', fix: 'install Node.js 20' },
        ],
      },
    ],
  };
  const bad = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-doc-bad',
    handlers: { 'GET /api/projects/job': () => jsonRes(200, faultyJob) },
  });
  const textBad = wiz(bad.w).textContent;
  assert.match(textBad, /demo/);
  assert.match(textBad, /\/srv\/demo/);
  assert.match(textBad, /https:\/\/github\.com\/acme\/demo\.git/);
  assert.match(textBad, /GitHub \(github\.com \/ acme\/demo\)/);
  assert.match(textBad, /not ready to build/i);
  assert.match(textBad, /gh signed in/);
  assert.match(textBad, /conveyor login gh/);
  assert.ok(wiz(bad.w).querySelector('[data-act="pw-still-to-do"] code'), 'backticked fix command must render as a code span');
  assert.match(textBad, /node 20 or newer/);
  assert.match(textBad, /install Node\.js 20/);
  assert.match(textBad, /3 open issues are held/);
  assert.ok(act(wiz(bad.w), 'pw-retry'), 'doctor failure must still allow Try again');
  // E2: doctor failure hides Rules, Plan, and Queue links when the Board does not yet list the project in machine.repos.
  assert.equal(wiz(bad.w).querySelector('[data-act="pw-finish-rules"]'), null, 'doctor failure must hide Set up rules link');
  assert.equal(wiz(bad.w).querySelector('[data-act="pw-finish-plan"]'), null, 'doctor failure must hide Open Plan link');
  assert.equal(wiz(bad.w).querySelector('[data-act="pw-finish-queue"]'), null, 'doctor failure must hide Queue link');

  // E3: doctor failure still shows Rules, Plan, and Queue links when machine.repos already lists the project (local Board).
  const badLocal = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-doc-bad',
    handlers: { 'GET /api/projects/job': () => jsonRes(200, faultyJob) },
  });
  next(badLocal.w, fullWithProject('demo'));
  await settle(); await settle();
  assert.match(wiz(badLocal.w).textContent, /not ready to build/i);
  assert.match(wiz(badLocal.w).textContent, /3 open issues are held/);
  assert.ok(act(wiz(badLocal.w), 'pw-retry'), 'doctor failure on local Board must still allow Try again');
  assert.ok(act(wiz(badLocal.w), 'pw-finish-rules'), 'doctor failure with project in machine.repos must show Set up rules link');
  assert.ok(act(wiz(badLocal.w), 'pw-finish-plan'), 'doctor failure with project in machine.repos must show Open Plan link');
  assert.ok(act(wiz(badLocal.w), 'pw-finish-queue'), 'doctor failure with project in machine.repos must show Queue link');

  const cleanJob = {
    ...faultyJob,
    id: 'job-doc-ok',
    state: 'done',
    steps: [
      { name: 'check', state: 'done', lastLine: 'ok', reason: null },
      { name: 'setup', state: 'done', lastLine: 'wrote control', reason: null, heldCount: 3 },
      { name: 'commit', state: 'done', lastLine: "conveyor: not pushed, it goes with main's next push" },
      {
        name: 'doctor',
        state: 'done',
        lastLine: 'build readiness: ready',
        reason: null,
        buildReadiness: 'ready',
        heldCount: 3,
        faults: [],
        todo: [],
      },
    ],
  };
  const ok = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-doc-ok',
    handlers: { 'GET /api/projects/job': () => jsonRes(200, cleanJob) },
  });
  const textOk = wiz(ok.w).textContent;
  assert.match(textOk, /demo is ready/);
  assert.match(textOk, /not pushed, it goes with main's next push/, 'finish page hid the deferred push');
  assert.doesNotMatch(textOk, /not ready to build/i);
  assert.doesNotMatch(textOk, /Still to do/, 'clean finish page must render no list');
  assert.equal(wiz(ok.w).querySelector('[data-act="pw-still-to-do"]'), null, 'clean finish page must render no list');
  assert.match(textOk, /3 open issues are held/);
  assert.ok(act(wiz(ok.w), 'pw-finish-rules'), 'done job must show Set up rules link');
  assert.ok(act(wiz(ok.w), 'pw-finish-plan'), 'done job must show Open Plan link');
  assert.ok(act(wiz(ok.w), 'pw-finish-queue'), 'done job must show Queue link');
});

// Bugs caught: the finish page of a ready project hid the missing CLAUDE.md, the warnings and the note of setup and
// doctor; and it drew the "[likely]" of a folder's name as a review tag.
test('finish page of a ready project lists what is still to do, each line once with its fix', async () => {
  const note = { kind: 'note', issue: 'no card rules', fix: '' };
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-todo',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-todo', state: 'done', name: 'demo', targetDir: '/srv/demo',
        steps: [
          { name: 'setup', state: 'done', lastLine: 'ok', reason: null, todo: [note] },
          {
            name: 'doctor', state: 'done', lastLine: 'build readiness: ready', reason: null, buildReadiness: 'ready', faults: [],
            todo: [
              { kind: 'missing', issue: 'CLAUDE.md at the root of ~/demo-[likely]', fix: 'run setup' },
              note,
              { kind: 'warning', issue: 'no area paths', fix: 'add `labels.areaPaths`' },
              { kind: 'warning', issue: 'old engine', fix: 'update it' },
            ],
          },
        ],
      }),
    },
  });
  assert.match(wiz(w).textContent, /demo is ready/);
  assert.doesNotMatch(wiz(w).textContent, /not ready to build/i);
  assert.match(wiz(w).textContent, /Still to do/);
  const items = [...wiz(w).querySelectorAll('[data-act="pw-still-to-do"] > li')];
  assert.deepEqual(items.map((li) => li.textContent), [
    'missing CLAUDE.md at the root of ~/demo-[likely] — Fix: run setup',
    'warning no area paths — Fix: add labels.areaPaths',
    'warning old engine — Fix: update it',
    'note no card rules',
  ]);
});

// Bug caught: finish page links left ?job= in the address, failed to open Rules Setup Wizard (drawOnboard), Plan, or Queue with the new project in view.
test('finish page links open Rules Setup Wizard, Plan, and Queue with the new project in view', async () => {
  const job = {
    id: 'job-links',
    state: 'done',
    name: 'demo',
    targetDir: '/srv/demo',
    source: 'https://github.com/acme/demo.git',
    tracker: { type: 'github', host: 'github.com', repo: 'acme/demo' },
    steps: [
      { name: 'setup', state: 'done', lastLine: 'ok', reason: null, heldCount: 3 },
      { name: 'doctor', state: 'done', lastLine: 'build readiness: ready', reason: null, buildReadiness: 'ready', heldCount: 3, faults: [] },
    ],
  };
  const boot = async (query = '?tab=rules&view=add-project&job=job-links') => {
    const res = await bootWizard({
      query,
      handlers: { 'GET /api/projects/job': () => jsonRes(200, job) },
    });
    next(res.w, fullWithProject('demo'));
    await settle(); await settle();
    return res.w;
  };

  // Rules Setup Wizard link (including after previously visiting setup for demo before entering add-project).
  const wRules = await boot('?tab=rules&view=setup&project=demo&repo=demo');
  wRules.history.pushState(null, '', '?tab=rules&view=add-project&job=job-links');
  wRules.dispatchEvent(new wRules.PopStateEvent('popstate'));
  await settle(); await settle();
  act(wiz(wRules), 'pw-finish-rules').click();
  await settle(); await settle();
  const ru = new URL(wRules.location.href);
  assert.equal(ru.searchParams.get('tab'), 'rules');
  assert.equal(ru.searchParams.get('view'), 'setup');
  assert.equal(ru.searchParams.get('project'), 'demo');
  assert.equal(ru.searchParams.get('repo'), 'demo');
  assert.equal(ru.searchParams.get('job'), null);
  assert.equal(wiz(wRules).hidden, true, 'wizard must hide after opening Rules Setup Wizard');
  assert.equal($(wRules, '#onboard').hidden, false, 'Setup Wizard (#onboard) drawn by drawOnboard() must open');

  // Plan link.
  const wPlan = await boot();
  act(wiz(wPlan), 'pw-finish-plan').click();
  await settle(); await settle();
  const pu = new URL(wPlan.location.href);
  assert.equal(pu.searchParams.get('tab'), 'plan');
  assert.equal(pu.searchParams.get('project'), 'demo');
  assert.equal(pu.searchParams.get('repo'), 'demo');
  assert.equal(pu.searchParams.get('job'), null);
  assert.equal(wiz(wPlan).hidden, true, 'wizard must hide after opening Plan');
  assert.equal(wPlan.document.documentElement.dataset.ctDest, 'plan');

  // Queue link for 3 held open issues.
  const wQueue = await boot();
  assert.match(wiz(wQueue).textContent, /3 open issues are held/);
  act(wiz(wQueue), 'pw-finish-queue').click();
  await settle(); await settle();
  const qu = new URL(wQueue.location.href);
  assert.equal(qu.searchParams.get('tab'), 'overview');
  assert.equal(qu.searchParams.get('view'), 'board');
  assert.equal(qu.searchParams.get('project'), 'demo');
  assert.equal(qu.searchParams.get('repo'), 'demo');
  assert.equal(qu.searchParams.get('job'), null);
  assert.equal(wiz(wQueue).hidden, true, 'wizard must hide after opening Queue');
  assert.equal(wQueue.document.documentElement.dataset.ctDest, 'queue');
  assert.equal(wQueue.document.documentElement.dataset.ctSub, 'board');
});

// Bug caught: finish page opened links or stopped polling before registered became true, or ignored registrationError.
test('finish page shows Adding it to the Board until registered is true and renders registrationError', async () => {
  let pollCount = 0;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-reg-wait',
    handlers: {
      'GET /api/projects/job': () => {
        pollCount += 1;
        return jsonRes(200, {
          id: 'job-reg-wait',
          state: 'done',
          registered: pollCount >= 2,
          registrationPending: pollCount < 2,
          name: 'demo',
          targetDir: '/srv/demo',
          steps: [{ name: 'setup', state: 'done', lastLine: 'ok', reason: null }],
        });
      },
    },
  });
  assert.match(wiz(w).textContent, /Adding it to the Board/);
  assert.equal(wiz(w).querySelector('[data-act="pw-finish-rules"]'), null, 'must hide Rules link until registered');
  assert.equal(wiz(w).querySelector('[data-act="pw-finish-plan"]'), null, 'must hide Plan link until registered');
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(calls.filter((c) => c.url.startsWith('/api/projects/job')).length, 2, 'must keep polling until registered');
  assert.doesNotMatch(wiz(w).textContent, /Adding it to the Board/);
  assert.ok(act(wiz(w), 'pw-finish-rules'), 'must show Rules link once registered');

  const conflict = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-reg-err',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-reg-err',
        state: 'done',
        registered: false,
        registrationPending: false,
        registrationError: 'conveyor/host.json already has a different record named demo',
        name: 'demo',
        targetDir: '/srv/demo',
        steps: [{ name: 'setup', state: 'done', lastLine: 'ok', reason: null }],
      }),
    },
  });
  assert.doesNotMatch(wiz(conflict.w).textContent, /Adding it to the Board/);
  assert.match(wiz(conflict.w).textContent, /different record named demo/);
  assert.equal(wiz(conflict.w).querySelector('[data-act="pw-finish-rules"]'), null, 'conflict must hide Rules link');
  advance(conflict.w, 2000);
  await settle(); await settle();
  assert.equal(
    conflict.calls.filter((c) => c.url.startsWith('/api/projects/job')).length,
    1,
    'conflict must stop polling instead of retrying forever',
  );

  // Bug caught (E3): a done job with no pending entry (registrationPending: false) showed "Adding it to the Board" and polled forever.
  const unqueued = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-reg-unqueued',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-reg-unqueued',
        state: 'done',
        registered: false,
        registrationPending: false,
        name: 'demo',
        targetDir: '/srv/demo',
        steps: [{ name: 'setup', state: 'done', lastLine: 'ok', reason: null }],
      }),
    },
  });
  assert.doesNotMatch(wiz(unqueued.w).textContent, /Adding it to the Board/);
  advance(unqueued.w, 2000);
  await settle(); await settle();
  assert.equal(
    unqueued.calls.filter((c) => c.url.startsWith('/api/projects/job')).length,
    1,
    'unqueued done job must stop polling instead of retrying forever',
  );
});

// Bug caught: a refused press lost its reason, or the page did not read the job again after the press that added the
// project, also when the first read got no answer.
test('Add it to the Board shows a refusal, then adds the project and reads its job again', async () => {
  const replies = [jsonRes(409, { error: 'already has a different record named demo' }), jsonRes(200, { id: 'job-add', registered: true })];
  let posts = 0, readsAfterAdd = 0;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-add',
    handlers: {
      'GET /api/projects/job': () => {
        const added = posts === 2;
        if (added && ++readsAfterAdd === 1) return jsonRes(502, { error: 'Connection closed by remote host' });
        return jsonRes(200, {
          id: 'job-add', state: 'done', registered: added, registrationPending: false, name: 'demo', targetDir: '/srv/demo',
          ...(added ? {} : { registrationError: 'The setup is done, but the project is not on the Board yet.' }),
          steps: [{ name: 'setup', state: 'done', lastLine: 'ok', reason: null }],
        });
      },
      'POST /api/projects/register': () => replies[posts++],
    },
  });
  const press = async () => { act(wiz(w), 'pw-register').click(); await settle(); await settle(); };
  assert.equal(act(wiz(w), 'pw-register').textContent, 'Add it to the Board');
  await press();
  assert.match(w.document.body.textContent, /already has a different record named demo/);
  assert.equal(act(wiz(w), 'pw-finish-rules'), null, 'a refused project must not show as added');

  await press();
  assert.match(wiz(w).textContent, /Adding it to the Board/);
  advance(w, 2000);
  await settle(); await settle();
  assert.ok(act(wiz(w), 'pw-finish-rules'), 'the added project must open from the page');
  assert.equal(act(wiz(w), 'pw-register'), null);
  assert.deepEqual(calls.filter((c) => c.method === 'POST' && c.url.startsWith('/api/projects/')).map((c) => [c.url, c.body]),
    [['/api/projects/register', { id: 'job-add' }], ['/api/projects/register', { id: 'job-add' }]]);
});

// Bug caught: the page stopped its reads while the copy to the Board's machine ran, or a failed copy had no way to
// repeat it but the job's own retry. Also: the Set up stage was marked done while the copy ran, and Try again took the
// Foreman warning away before the copy was made.
test('Copy to this machine shows running, then the reason with Try again, then done without a job retry', async () => {
  const states = [
    { state: 'running', reason: null },
    { state: 'failed', reason: 'Could not copy the project to this machine: Permission denied (publickey).' },
    { state: 'running', reason: null },
    null, // the build host did not answer: the server gives no state
    { state: 'done', reason: null },
  ];
  let reads = 0;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-copy',
    handlers: {
      'GET /api/projects/job': () => {
        const state = states[reads++];
        return state ? jsonRes(200, {
          id: 'job-copy', state: 'done', registered: true, registrationPending: false, name: 'demo', targetDir: '/srv/demo',
          steps: [{ name: 'doctor', state: 'done', lastLine: 'ok', reason: null }, { name: 'board-copy', lastLine: '', ...state }],
        }) : jsonRes(502, { error: 'Connection closed by remote host' });
      },
      'POST /api/projects/copy': () => jsonRes(202, { id: 'job-copy', state: 'running' }),
    },
  });
  const nextRead = async () => { advance(w, 2000); await settle(); await settle(); };
  const copy = () => wiz(w).querySelector('.pw-job-step:last-child');
  const noForeman = () => wiz(w).textContent.includes('A Foreman cannot start here until the copy');
  const stageDone = () => wiz(w).querySelector('.onboard-steps li:last-child').classList.contains('onboard-done');
  assert.equal(copy().querySelector('.pw-job-name').textContent, 'Copy to this machine');
  assert.deepEqual([copy().dataset.state, act(copy(), 'pw-copy-retry'), noForeman(), stageDone()], ['running', null, true, false]);

  await nextRead();
  assert.equal(copy().dataset.state, 'failed');
  assert.match(copy().querySelector('.pw-job-reason').textContent, /Permission denied/);
  assert.deepEqual([noForeman(), stageDone()], [true, false]);
  assert.ok(act(wiz(w), 'pw-finish-rules'), 'a failed copy must not take the project away');
  await nextRead();
  assert.equal(reads, 2, 'a failed copy must stop the reads');

  act(copy(), 'pw-copy-retry').click();
  await settle(); await settle();
  assert.deepEqual(calls.filter((c) => c.method === 'POST' && /copy|retry/.test(c.url)).map((c) => [c.url, c.body]),
    [['/api/projects/copy', { id: 'job-copy' }]]);
  assert.deepEqual([copy().dataset.state, act(copy(), 'pw-copy-retry'), noForeman(), stageDone()], ['running', null, true, false]);
  for (let i = 0; i < 4 && reads < 5; i += 1) await nextRead();
  assert.equal(copy().dataset.state, 'done', 'a read with no answer must not end the reads');
  assert.deepEqual([noForeman(), stageDone()], [false, true]);
  await nextRead();
  assert.equal(reads, 5, 'a copy that is made must stop the reads');
});

// Bug caught: Back to a finished job showed the Done of the visit before, also after the project had moved to another
// address on the build host, and also when that host did not answer the new read.
test('Back to a finished job shows no state of the copy before a new read', async () => {
  const other = 'no verified local checkout for demo matches remote git.example.com/new/demo';
  const answers = [{ state: 'done', reason: null }, null, { state: 'failed', reason: other }];
  let reads = 0;
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-back',
    handlers: {
      'GET /api/projects/job': () => {
        const copy = answers[reads++];
        return copy ? jsonRes(200, {
          id: 'job-back', state: 'done', registered: true, registrationPending: false, name: 'demo', targetDir: '/srv/demo',
          steps: [{ name: 'doctor', state: 'done', lastLine: 'ok', reason: null }, { name: 'board-copy', lastLine: '', ...copy }],
        }) : jsonRes(502, { error: 'Connection closed by remote host' });
      },
    },
  });
  const copyStep = () => wiz(w).querySelector('.pw-job-step:last-child');
  assert.equal(copyStep().dataset.state, 'done');
  act(wiz(w), 'pw-finish-rules').click();
  await settle(); await settle();
  assert.equal(wiz(w).hidden, true);
  w.history.back();
  await settle(); await settle();
  assert.equal(wiz(w).hidden, false);
  assert.equal(reads, 2, 'Back must read the job again');
  assert.equal(copyStep(), null, 'a read with no answer must not leave the old Done');
  assert.match(wiz(w).textContent, /Connection closed by remote host/);
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(copyStep().dataset.state, 'failed');
  assert.ok(copyStep().textContent.includes(other));
});

// Opens Review with GET /api/projects/options still out. Returns { w, answer }: answer(reply) ends that read.
async function reviewBeforeOptions() {
  let end;
  const options = new Promise((resolve) => { end = resolve; });
  const { w } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      'GET /api/projects/options': () => options,
    },
  });
  await toTrackerStep(w);
  act(wiz(w), 'pw-next').click();
  await settle();
  const owner = act(wiz(w), 'pw-q-owner');
  owner.value = 'team-a';
  owner.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.ok(act(wiz(w), 'pw-start'), 'Review is open');
  const answer = async (reply) => { end(await reply); await settle(); await settle(); };
  return { w, answer };
}

const TRUST = "Claude Code will trust the copy. The project's own settings and hooks can run commands.";
const COPY_TRUST = `If the Board's machine has no checkout of this project, the Board makes a copy and ${TRUST} A checkout that is there already keeps its trust setting.`;

// Bug caught: the user confirmed Review with no word that Claude Code will trust the copy. Or Review promised it, and
// let the user confirm, before the server said whether the Board makes a copy. Or it promised trust for a checkout that
// is there already: copiesHere is true for that one too, and setup does not change its trust.
for (const copiesHere of [true, false]) {
  test(`Review waits for the server, then ${copiesHere ? 'says that Claude Code will trust the copy' : 'says nothing of a copy that the Board does not make'}`, async () => {
    const { w, answer } = await reviewBeforeOptions();
    assert.ok(!wiz(w).textContent.includes(TRUST));
    assert.match(wiz(w).textContent, /Checking whether the Board copies this project/);
    assert.equal(act(wiz(w), 'pw-start').disabled, true);
    await answer(jsonRes(200, { starters: ['empty'], questions: [], copiesHere }));
    assert.equal(wiz(w).textContent.includes(COPY_TRUST), copiesHere);
    assert.equal(wiz(w).textContent.includes('will trust'), copiesHere);
    assert.doesNotMatch(wiz(w).textContent, /Checking whether the Board copies/);
    assert.equal(act(wiz(w), 'pw-start').disabled, false);
  });
}

// Bug caught: the read failed, and Review kept its promise of trust with no word of the failure.
test('Review shows why it could not check for a copy, and what Claude Code does if there is one', async () => {
  const { w, answer } = await reviewBeforeOptions();
  await answer(jsonRes(502, { error: 'options down' }));
  assert.ok(wiz(w).textContent.includes(
    `Could not check whether the Board copies this project to its own machine: options down. If it does, ${TRUST}`));
  assert.equal(act(wiz(w), 'pw-start').disabled, false);
});

// Bug caught (D4): inspected commands interpreted as HTML/backticks instead of plain text, approval checkbox defaulted on,
// command list/checkbox shown with no commands, submitted start request omitted reviewed {commit, commands},
// re-inspecting a changed commit kept old approval, or finish page hid "The project's own commands were not run.".
test('D4 (#4016): Review shows inspected commands as plain text with checkbox off, sends reviewed, and finish page notes skipped commands', async () => {
  const sha1 = 'a'.repeat(40);
  const sha2 = 'b'.repeat(40);
  const xssCmd = '<img src=x onerror="window.__xss=1"> `echo hi`';
  let curInspect = sampleInspect({
    commit: sha1,
    commands: [
      { field: 'lint.commands[0].run', command: xssCmd },
      { field: 'test.command', command: 'npm test' },
    ],
  });
  let finishJob = {
    id: 'job-cmd-off',
    state: 'done',
    name: 'demo',
    targetDir: '/repos/demo',
    steps: [
      { name: 'check', state: 'done', lastLine: 'ok', reason: null },
      { name: 'doctor', state: 'done', lastLine: 'build readiness: ready', reason: null, buildReadiness: 'ready', faults: [], commandsNotRun: true },
    ],
  };

  const { w, calls } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, curInspect),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-cmd-off', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, finishJob),
    },
  });

  // Walk to Review with commands present.
  await toTrackerStep(w);
  act(wiz(w), 'pw-next').click();
  await settle();
  const owner = act(wiz(w), 'pw-q-owner');
  owner.value = 'team-a';
  owner.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();

  const sec = act(wiz(w), 'pw-review-commands');
  assert.ok(sec, 'Review must render the commands section when inspect returned commands');
  assert.match(sec.textContent, /This project's files name commands that Conveyor runs on the build machine\./);
  assert.equal(sec.querySelector('img'), null, 'command text must not be parsed as HTML');
  assert.equal(w.__xss, undefined, 'command text must not execute HTML handlers');
  const items = Array.from(sec.querySelectorAll('.pw-command-list li'));
  assert.equal(items.length, 2);
  assert.equal(items[0].querySelector('span').textContent, 'lint.commands[0].run');
  assert.equal(items[0].querySelector('code').textContent, xssCmd, 'backticks and HTML must render literally via textContent');
  assert.equal(items[1].querySelector('span').textContent, 'test.command');
  assert.equal(items[1].querySelector('code').textContent, 'npm test');

  const cb = act(wiz(w), 'pw-approve-commands');
  assert.ok(cb && cb.type === 'checkbox', 'Review must show approval checkbox');
  assert.equal(cb.checked, false, 'approval checkbox must start unchecked');
  assert.match(cb.parentElement.textContent, /I have read these commands\. Run them\./);

  // Check box, verify it does not persist to sessionStorage draft, then re-inspect at a new commit -> resets to unchecked.
  const draftBefore = w.sessionStorage.getItem('conveyor-project-wizard-draft');
  cb.checked = true;
  cb.dispatchEvent(new w.Event('change'));
  assert.equal(
    w.sessionStorage.getItem('conveyor-project-wizard-draft'),
    draftBefore,
    'approval checkbox must not write to sessionStorage draft',
  );
  act(wiz(w), 'pw-step-1').click();
  await settle();
  curInspect = sampleInspect({ commit: sha2, commands: [{ field: 'test.command', command: 'npm test' }] });
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  act(wiz(w), 'pw-step-4').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-approve-commands').checked, false, 'new commit must reset approval checkbox');

  // Submit with checkbox OFF -> reviewed {commit: sha2, commands: false}; finish page says commands were not run.
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const startsOff = calls.filter((c) => c.url === '/api/projects/start');
  assert.equal(startsOff.length, 1);
  assert.deepEqual(startsOff[0].body.answers.reviewed, { commit: sha2, commands: false });
  assert.match(act(wiz(w), 'pw-commands-not-run').textContent, /^The project's own commands were not run\.$/);

  // Submit with checkbox ON -> reviewed {commit: sha1, commands: true}.
  curInspect = sampleInspect({ commit: sha1, commands: [{ field: 'test.command', command: 'npm test' }] });
  finishJob = {
    id: 'job-cmd-on',
    state: 'done',
    name: 'demo',
    targetDir: '/repos/demo',
    steps: [{ name: 'doctor', state: 'done', lastLine: 'build readiness: ready', reason: null, buildReadiness: 'ready', faults: [] }],
  };
  act(wiz(w), 'pw-another').click();
  await settle();
  await toTrackerStep(w);
  act(wiz(w), 'pw-next').click();
  await settle();
  const owner2 = act(wiz(w), 'pw-q-owner');
  owner2.value = 'team-a';
  owner2.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();
  const cb2 = act(wiz(w), 'pw-approve-commands');
  cb2.checked = true;
  cb2.dispatchEvent(new w.Event('change'));
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const startsOn = calls.filter((c) => c.url === '/api/projects/start');
  assert.equal(startsOn.length, 2);
  assert.deepEqual(startsOn[1].body.answers.reviewed, { commit: sha1, commands: true });
  assert.equal(wiz(w).querySelector('[data-act="pw-commands-not-run"]'), null, 'approved job must not show skipped-commands notice');

  // With no commands returned by inspect, list and checkbox stay hidden, and reviewed still carries commit with commands: false.
  curInspect = sampleInspect({ commit: sha1, commands: [] });
  act(wiz(w), 'pw-another').click();
  await settle();
  await toTrackerStep(w);
  act(wiz(w), 'pw-next').click();
  await settle();
  const owner3 = act(wiz(w), 'pw-q-owner');
  owner3.value = 'team-a';
  owner3.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('[data-act="pw-review-commands"]'), null, 'empty commands must hide list');
  assert.equal(wiz(w).querySelector('[data-act="pw-approve-commands"]'), null, 'empty commands must hide checkbox');
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const startsEmpty = calls.filter((c) => c.url === '/api/projects/start');
  assert.equal(startsEmpty.length, 3);
  assert.deepEqual(startsEmpty[2].body.answers.reviewed, { commit: sha1, commands: false });
});

// Bug caught: wizard inspect/start/retry used legacy progress text or cleared inputs/tokens on failure.
test('wizard inspect, start, and retry use shared feedback and keep entered values on failure', async () => {
  let resolveInspect, resolveStart, resolveRetry;
  let inspectFail = true;
  const { w } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => new Promise((res) => {
        resolveInspect = () => res(inspectFail ? jsonRes(500, { error: 'Inspect refused.' }) : jsonRes(200, sampleInspect()));
      }),
      'POST /api/projects/start': () => new Promise((res) => {
        resolveStart = () => res(jsonRes(500, { error: 'Start refused.' }));
      }),
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-r1', state: 'failed', steps: [{ name: 'credential', state: 'failed', reason: 'Bad token' }],
      }),
      'POST /api/projects/retry': () => new Promise((res) => {
        resolveRetry = () => res(jsonRes(500, { error: 'Retry refused.' }));
      }),
    },
  });
  act(wiz(w), 'pw-next').click();
  await settle();
  await chooseRepo(w, 'demo');

  // Inspect shows Checking without legacy Inspecting repository… line, then Try again + reason on failure.
  act(wiz(w), 'pw-next').click();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Checking');
  assert.doesNotMatch(wiz(w).textContent, /Inspecting repository and reading setup questions/);
  resolveInspect();
  await settle(); await settle();
  assert.equal(act(wiz(w), 'pw-target').textContent, '/repos/demo');
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Try again');
  assert.match(act(wiz(w), 'pw-next').parentElement.querySelector('.af-why').textContent, /Inspect refused\./);

  // Retry inspect succeeds and advances cleanly without disabling step 2 Next.
  inspectFail = false;
  act(wiz(w), 'pw-next').click();
  resolveInspect();
  await settle(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Next');
  assert.equal(act(wiz(w), 'pw-next').disabled, false);

  act(wiz(w), 'tracker-pick-local').click();
  act(wiz(w), 'pw-next').click();
  act(wiz(w), 'pw-q-owner').value = 'team-keep';
  act(wiz(w), 'pw-q-owner').dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();

  // Start failure keeps Review open with entered values and shows Try again + reason.
  act(wiz(w), 'pw-start').click();
  assert.equal(act(wiz(w), 'pw-start').textContent, 'Starting');
  resolveStart();
  await settle(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Review');
  assert.match(wiz(w).textContent, /team-keep/);
  assert.equal(act(wiz(w), 'pw-start').textContent, 'Try again');
  assert.match(act(wiz(w), 'pw-start').parentElement.querySelector('.af-why').textContent, /Start refused\./);

  // Retry failure keeps retry token and shows Try again + reason with no token in feedback state.
  w.history.pushState(null, '', '?tab=rules&view=add-project&job=job-r1');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  const retryTok = 'tok-keep-secret-42';
  act(wiz(w), 'pw-retry-token').value = retryTok;
  act(wiz(w), 'pw-retry-token').dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-retry').click();
  assert.equal(act(wiz(w), 'pw-retry').textContent, 'Retrying');
  resolveRetry();
  await settle(); await settle();
  assert.equal(act(wiz(w), 'pw-retry-token').value, retryTok);
  assert.equal(act(wiz(w), 'pw-retry').textContent, 'Try again');
  assert.match(act(wiz(w), 'pw-retry').parentElement.querySelector('.af-why').textContent, /Retry refused\./);
  assert.ok(!JSON.stringify(w.ACT_FEEDBACK.stateOf('pw:retry')).includes(retryTok));
});

// Bug caught: E1 — runStart cleared pw:start before calling fb.ok so the Started toast never appeared on Step 5.
test('wizard start shows Started toast after transitioning to Step 5', async () => {
  const { w } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      'POST /api/projects/start': () => jsonRes(200, { id: 'job-ok1', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-ok1', state: 'running', name: 'demo', targetDir: '/repos/demo', steps: [] }),
    },
  });
  await toTrackerStep(w);
  act(wiz(w), 'tracker-pick-local').click();
  act(wiz(w), 'pw-next').click();
  act(wiz(w), 'pw-q-owner').value = 'team-a';
  act(wiz(w), 'pw-q-owner').dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast'));
  assert.ok(toasts.some((t) => /Started/.test(t.textContent)), 'expected Started toast after wizard start');
});

// Bug caught: E5 — failed pw:inspect stayed on Next when switching starter or repository mode and spawned a toast on Step 2.
test('wizard clears failed inspect feedback when switching starter to Empty project or switching repository mode', async () => {
  const { w } = await bootWizard({
    handlers: {
      'GET /api/projects/options': () => jsonRes(200, {
        home: '/home/example',
        folderBase: '/home/example/repos',
        starters: ['empty', 'template'],
        questions: [],
        github: { installed: true, signedIn: true, account: 'acme' },
      }),
      'POST /api/projects/inspect': () => jsonRes(500, { error: 'Copy inspect failed.' }),
    },
  });
  // Existing repo mode switch clears failed pw:inspect.
  act(wiz(w), 'pw-next').click();
  await settle();
  await chooseRepo(w, 'demo');
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Try again');
  act(wiz(w), 'pw-mode-url').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Next');
  assert.equal(act(wiz(w), 'pw-next').parentElement.querySelector('.af-why'), null);

  // Create flow: Copy another repository inspect failure clears when switching to Empty project.
  act(wiz(w), 'pw-back').click();
  await settle();
  act(wiz(w), 'pw-flow-create').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  act(wiz(w), 'pw-create-name').value = 'fresh-proj';
  act(wiz(w), 'pw-create-name').dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-starter-template').click();
  await settle();
  act(wiz(w), 'pw-template-url').value = 'https://example.com/org/tpl.git';
  act(wiz(w), 'pw-template-url').dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Try again');

  act(wiz(w), 'pw-starter-empty').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Next');
  assert.equal(act(wiz(w), 'pw-next').parentElement.querySelector('.af-why'), null);

  act(wiz(w), 'pw-next').click();
  await settle(); await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast'));
  assert.equal(toasts.some((t) => /Checking failed|Copy inspect failed/.test(t.textContent)), false);
});

// Bug caught: E6 — editing a tracker field after failed Test connection dropped .af-why but left button stuck on Try again.
test('wizard tracker input clears failed Test connection button back to Test connection', async () => {
  const { w } = await bootWizard({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, sampleInspect()),
      'POST /api/projects/test': () => jsonRes(500, { error: 'Token rejected.' }),
    },
  });
  await toTrackerStep(w);
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  assert.equal(act(wiz(w), 'tracker-test').textContent, 'Try again');
  assert.match(act(wiz(w), 'tracker-test').parentElement.querySelector('.af-why').textContent, /Token rejected\./);

  const repoInp = act(wiz(w), 'tracker-repo');
  repoInp.value = 'acme/updated';
  repoInp.dispatchEvent(new w.Event('input'));
  await settle();
  assert.equal(act(wiz(w), 'tracker-test').textContent, 'Test connection');
  assert.equal(act(wiz(w), 'tracker-test').parentElement.querySelector('.af-why'), null);
});

// Bug caught: projectadd.sh mirrors failure reason into lastLine, so the wizard showed the refusal twice;
// compatibility refusals also offered no way to the update dialog, or the button started an update by itself.
test('failed setup step shows refusal once and compatibility refusal offers one Update Conveyor button', async () => {
  const compatMsg = "the machine's Conveyor runs commit e5ac78b, which cannot start a loop on commit 39458ca: update Conveyor first (run conveyor.sh install-service in the checkout of a project this machine already serves, or use Update Conveyor on the Board)";
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-compat',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-compat',
        state: 'failed',
        name: 'demo',
        targetDir: '/repos/demo',
        steps: [
          { name: 'check', state: 'failed', lastLine: compatMsg, reason: compatMsg },
          { name: 'credential', state: 'waiting', lastLine: '', reason: null },
        ],
      }),
    },
  });

  const checkStep = wiz(w).querySelector('.pw-job-step[data-step="check"]');
  assert.ok(checkStep.querySelector('.pw-job-out').disabled, 'duplicated failure reason leaves output row reserved and empty');
  assert.equal(checkStep.querySelector('.pw-job-reason').textContent, compatMsg);
  assert.equal(wiz(w).textContent.split(compatMsg).length - 1, 1, 'compatibility refusal reason must appear exactly once');

  const updateBtns = wiz(w).querySelectorAll('[data-act="pw-update-conveyor"]');
  assert.equal(updateBtns.length, 1, 'must offer exactly one Update Conveyor button');
  updateBtns[0].focus();
  updateBtns[0].click();
  await settle();
  const modal = w.document.getElementById('update-modal');
  assert.ok(modal && !modal.hidden, 'Update Conveyor must open the update dialog');
  assert.equal(modal.querySelector('[role="tab"][aria-selected="true"]').textContent, 'Overview & Status');
  assert.deepEqual([...w.pageWrites, ...calls.filter((c) => c.method !== 'GET').map((c) => `${c.method} ${c.url}`)], [],
    'neither the first draw of the refusal nor the dialog may start an update, a restart or a retry');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(modal.hidden, true);
  assert.equal(w.document.activeElement, updateBtns[0], 'closing the dialog returns to the button');
});

// Bug caught: the wizard forgot a new token when setup started, or after one retry, so Try again sent none while the
// login was still not saved, and project_retry refused it. After the login is saved, the page must drop the token.
test('Try again sends the new token until the credential step is done, and never to another job', async () => {
  const tok = 'tok-start-77';
  let steps = [['check', 'failed'], ['credential', 'waiting'], ['setup', 'waiting']];
  const { w, calls } = await bootWizard({
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-tok', state: 'running' }),
      'POST /api/projects/retry': () => jsonRes(202, { id: 'job-tok', state: 'running' }),
      'GET /api/projects/job': (u) => jsonRes(200, {
        id: new URL(u, 'https://example.com').searchParams.get('id'), state: 'failed', name: 'demo', targetDir: '/repos/demo',
        steps: steps.map(([name, state]) => ({ name, state, lastLine: '', reason: state === 'failed' ? 'stopped' : null })),
      }),
    },
  });
  const type = (name, value) => {
    const el = act(wiz(w), name);
    el.value = value;
    el.dispatchEvent(new w.Event('input'));
  };
  await toTrackerStep(w);
  act(wiz(w), 'tracker-auth-new').click();
  await settle();
  type('tracker-token-input', tok);
  act(wiz(w), 'pw-next').click();
  type('pw-q-owner', 'team-a');
  act(wiz(w), 'pw-next').click();
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();

  const retries = () => calls.filter((c) => c.url === '/api/projects/retry');
  const retry = async () => {
    const before = retries().length;
    advance(w, 3000);  // the button shows Started for 2.5 s and takes no click
    act(wiz(w), 'pw-retry').click();
    await settle(); await settle();
    assert.equal(retries().length, before + 1);
    return retries().at(-1).body;
  };
  assert.equal(act(wiz(w), 'pw-retry-token').value, tok);
  assert.deepEqual(await retry(), { id: 'job-tok', token: tok });
  steps = [['check', 'done'], ['credential', 'done'], ['setup', 'failed']];
  assert.deepEqual(await retry(), { id: 'job-tok', token: tok }, 'the check failed again, so the login is still not saved');
  assert.deepEqual(await retry(), { id: 'job-tok' }, 'the login is saved');

  steps = [['check', 'failed'], ['credential', 'waiting'], ['setup', 'waiting']];
  await retry();
  type('pw-retry-token', tok);
  w.history.pushState(null, '', '?tab=rules&view=add-project&job=job-other');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.deepEqual(await retry(), { id: 'job-other' });
});

// Bug caught: a tab with an old view of the job sent a token after another tab saved the login. The retry used the
// saved login, and the page showed only Started.
test('Try again shows the notice that the retry used the saved login, until the next retry', async () => {
  const said = 'project job job-tok has saved its login already: the retry uses that login, not the token on stdin';
  let state = 'failed', notice = said;
  const { w, calls } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-tok',
    handlers: {
      'POST /api/projects/retry': () => jsonRes(202, { id: 'job-tok', state: 'running', ...(notice ? { notice } : {}) }),
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-tok', state, name: 'demo', targetDir: '/repos/demo',
        steps: [{ name: 'credential', state: state === 'failed' ? 'waiting' : 'done', lastLine: '', reason: null }],
      }),
    },
  });
  const note = () => wiz(w).querySelector('[data-pw="setup-note"]');
  assert.equal(note().hidden, true);
  const token = act(wiz(w), 'pw-retry-token');
  token.value = 'tok-late-1';
  token.dispatchEvent(new w.Event('input'));
  act(wiz(w), 'pw-retry').click();
  await settle(); await settle();
  assert.equal(calls.filter((c) => c.url === '/api/projects/retry').at(-1).body.token, 'tok-late-1');
  assert.deepEqual([note().hidden, note().textContent], [false, said]);

  advance(w, 3000);  // a poll, and the end of the button's Started
  await settle(); await settle();
  assert.deepEqual([note().hidden, note().textContent], [false, said], 'a poll keeps the notice');
  notice = '';
  act(wiz(w), 'pw-retry').click();
  await settle(); await settle();
  assert.equal(note().hidden, true);
});

// Bug caught: the finish summary printed the failed Verify project step's reason again below the steps.
[
  ['a stopped worker', { reason: 'worker stopped before job finished' }, 'worker stopped before job finished'],
  ['a doctor fault', {
    reason: 'missing: gh signed in; fix: run conveyor login gh', faults: [{ issue: 'gh signed in', fix: 'run conveyor login gh' }],
  }, 'gh signed in'],
].forEach(([what, doctor, said]) => test(`finish page does not repeat the reason of a Verify project step failed by ${what}`, async () => {
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-verify',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-verify', state: 'failed', name: 'demo', targetDir: '/repos/demo',
        steps: [{ name: 'doctor', state: 'failed', lastLine: doctor.reason, ...doctor }],
      }),
    },
  });
  assert.match(wiz(w).textContent, /demo is not ready to build/);
  assert.equal(wiz(w).querySelector('.pw-job-reason').textContent, doctor.reason);
  assert.equal(wiz(w).textContent.split(said).length - 1, 1);
}));

// Bug caught: pollJob rebuilt the whole wizard DOM on every tick, dropping focus and the open tip, resizing steps on
// 5-to-200-char lines, and stretching state chips across the full grid column. jsdom lays nothing out, so the height
// is checked by its causes: a poll writes only to the output row, and the row's CSS gives it one fixed height.
test('running polls write only the changed output row, keep focus and the open tip, and keep chips content-width', async () => {
  const shortLine = '12345';
  const longLine = 'x'.repeat(200);
  let line = shortLine;
  let cloneState = 'running';
  let polls = 0;
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-live',
    width: 390,
    handlers: {
      'GET /api/projects/job': () => {
        polls += 1;
        return jsonRes(200, {
          id: 'job-live',
          state: 'running',
          name: 'demo',
          targetDir: '/repos/demo',
          steps: [
            { name: 'check', state: 'done', lastLine: 'ok', reason: null },
            { name: 'clone', state: cloneState, lastLine: line, reason: null },
            { name: 'setup', state: 'waiting', lastLine: '', reason: null },
          ],
        });
      },
    },
  });

  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);

  const [, runRow, waitRow] = wiz(w).querySelectorAll('.pw-job-out');
  assert.equal(waitRow.disabled, true, 'a step with no output keeps its row');
  for (const row of [runRow, waitRow]) {
    const st = w.getComputedStyle(row);
    assert.deepEqual([st.height, st.overflow, st.textOverflow, st.whiteSpace], ['24px', 'hidden', 'ellipsis', 'nowrap']);
    // The browser uses the larger of the two: 44px on a phone. A rule that makes only the row with output taller, so
    // that the steps below it move when output comes, fails here.
    assert.equal(st.minHeight, '44px', row.disabled ? 'the empty row' : 'the row with output');
  }
  const chips = Array.from(wiz(w).querySelectorAll('.pw-job-head > .chip'));
  assert.deepEqual(chips.map((c) => [c.textContent, w.getComputedStyle(c).width]),
    [['done', 'fit-content'], ['running', 'fit-content'], ['waiting', 'fit-content']]);

  // A tap opens the Board's shared tip with the whole line.
  runRow.focus();
  runRow.click();
  const tip = w.document.getElementById('tip');
  assert.equal(tip.hidden, false);
  assert.equal(tip.textContent, shortLine);

  const writes = [];
  const seen = new w.MutationObserver((list) => writes.push(...list));
  seen.observe(wiz(w), { attributes: true, childList: true, characterData: true, subtree: true });
  const poll = async () => {
    const before = polls;
    advance(w, 2000);
    await settle(); await settle();
    assert.equal(polls, before + 1);
    return writes.splice(0).map((m) => (m.target === runRow ? 'running row' : m.target.outerHTML));
  };
  assert.deepEqual(await poll(), [], 'a poll with nothing new must write nothing');

  line = longLine;
  assert.deepEqual([...new Set(await poll())], ['running row'], 'a new line must write only to its own row');
  assert.equal(runRow.textContent, longLine);
  assert.equal(runRow.title, longLine);
  assert.equal(w.document.activeElement, runRow, 'focus on the output row must survive the poll');
  assert.equal(tip.hidden, false, 'the open tip must stay open across the poll');
  assert.equal(tip.textContent, longLine);
  seen.disconnect();

  // projectadd.sh prints the folder as it is, and a folder's name can have backticks.
  line = 'cloned into /repos/`demo`';
  await poll();
  for (const el of [runRow, tip]) {
    assert.equal(el.textContent, 'cloned into /repos/demo');
    assert.equal(el.querySelector('code').textContent, 'demo');
  }
  assert.doesNotMatch(runRow.title + runRow.getAttribute('aria-label'), /`/);

  // Bug caught: a "[likely]" in a folder's name became a Likely chip in the row and the tip, and lost its brackets
  // in the title.
  line = 'cloned into /repos/demo-[likely]';
  await poll();
  assert.deepEqual([runRow.textContent, tip.textContent, runRow.title, runRow.getAttribute('aria-label')],
    [line, line, line, `Clone repository output: ${line}`]);

  // A selection stays through a poll that writes the text at one of its ends, in the direction it was made.
  const sel = w.getSelection();
  const chip = runRow.parentElement.querySelector('.chip');
  const nameText = runRow.parentElement.querySelector('.pw-job-name').firstChild;
  const chipText = () => chip.querySelector('span').firstChild;
  sel.setBaseAndExtent(nameText, 5, chipText(), 2);
  cloneState = 'done';
  await poll();
  assert.equal(chip.textContent, 'done');
  assert.deepEqual([sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset], [nameText, 5, chipText(), 2]);

  // A whole selected word whose new text is shorter: the new word is selected.
  cloneState = 'running';
  await poll();
  sel.setBaseAndExtent(chipText(), 0, chipText(), 'running'.length);
  cloneState = 'done';
  await poll();
  assert.equal(sel.toString(), 'done');

  // Bug caught: "ing" of "running" (4 to 7) became 4 to 4 of "done", so the poll cleared the selection. It moves back
  // and stays three characters long. Made forward and backward.
  for (const [from, to] of [[4, 7], [7, 4]]) {
    cloneState = 'running';
    await poll();
    sel.setBaseAndExtent(chipText(), from, chipText(), to);
    cloneState = 'done';
    await poll();
    assert.equal(sel.toString(), 'one');
    assert.equal(sel.anchorOffset < sel.focusOffset, from < to, 'the selection keeps its direction');
  }
});

// Bug caught: when the job finished, syncStepNav() wrote all six step labels again, outside keepSelection(), so a
// selection that started in a label that did not change lost its start, and one in the last label was cleared.
async function bootRunningJob() {
  let state = 'running';
  const { w } = await bootWizard({
    query: '?tab=rules&view=add-project&job=job-sel',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, {
        id: 'job-sel', state, name: 'demo', targetDir: '/repos/demo',
        steps: [{ name: 'clone', state, lastLine: 'ok', reason: null }],
      }),
    },
  });
  const labels = () => Array.from(wiz(w).querySelectorAll('.onboard-step'), (b) => b.firstChild);
  assert.deepEqual([labels().length, labels()[5].data], [6, '6. Set up']);
  const finish = async () => {
    state = 'done';
    advance(w, 2000);
    await settle(); await settle();
    assert.equal(labels()[5].data, 'Set up', 'the job is done, so the last step has no number');
  };
  return { w, labels, sel: w.getSelection(), finish };
}

test('a selection from a step label into the setup panel stays when the job finishes', async () => {
  const { w, labels, sel, finish } = await bootRunningJob();
  const first = labels();
  const name = wiz(w).querySelector('.pw-job-name').firstChild;
  sel.setBaseAndExtent(first[0], 2, name, 5);
  await finish();
  assert.deepEqual([sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset], [first[0], 2, name, 5]);
  assert.deepEqual(labels().slice(0, 5).map((t, i) => t === first[i]), [true, true, true, true, true]);
});

test('a selection in the last step label is not cleared when the job finishes', async () => {
  const { labels, sel, finish } = await bootRunningJob();
  const last = labels()[5];
  sel.setBaseAndExtent(last, 0, last, last.length);
  await finish();
  assert.equal(sel.toString(), 'Set up');
});

// Bug caught: "Set" is 3 to 6 of "6. Set up". The same counts in "Set up" selected " up".
test('a word selected in the last step label is still the selected word when the job finishes', async () => {
  const { labels, sel, finish } = await bootRunningJob();
  const last = labels()[5];
  sel.setBaseAndExtent(last, 3, last, 6);
  assert.equal(sel.toString(), 'Set');
  await finish();
  assert.equal(sel.toString(), 'Set');
});

// Bug caught: "up" is 4 to 6 of "Set up". Its end went to the end of the new heading, which selected "ect added".
test('a selection in the setup heading does not get longer when the job finishes', async () => {
  const { w, sel, finish } = await bootRunningJob();
  const title = wiz(w).querySelector('[data-pw="setup-title"]');
  sel.setBaseAndExtent(title.firstChild, 4, title.firstChild, 6);
  assert.equal(sel.toString(), 'up');
  await finish();
  assert.equal(title.textContent, 'Project added');
  assert.deepEqual([sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset],
    [title.firstChild, 4, title.firstChild, 6]);
});
