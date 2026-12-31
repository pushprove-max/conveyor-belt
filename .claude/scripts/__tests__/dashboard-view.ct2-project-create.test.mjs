// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for creating a new project in the project wizard (?tab=rules&view=add-project,
// parts/project-wizard.js, parts/project-wizard-create.js, parts/project-wizard-state.js).
import assert from 'node:assert/strict';
import { cases, full, deliver, settle, act } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const jsonRes = (status, data) => Promise.resolve({
  ok: status >= 200 && status < 300,
  status,
  text: () => Promise.resolve(JSON.stringify(data)),
  json: () => Promise.resolve(data),
});

const defaultOptions = (overrides = {}) => ({
  starters: ['empty'],
  questions: [],
  folderBase: '/srv/repos',
  github: { installed: true, signedIn: true, account: 'octo-user' },
  ...overrides,
});

function wiz(w) { return $(w, '#project-wizard'); }

function clickByText(root, text) {
  const btns = Array.from(root.querySelectorAll('button'));
  const hit = btns.find((b) => b.textContent.trim().startsWith(text));
  assert.ok(hit, `expected button starting with "${text}"`);
  hit.click();
  return hit;
}

function setInput(w, actName, value) {
  const inp = act(wiz(w), actName);
  assert.ok(inp, `expected input [data-act="${actName}"]`);
  inp.value = value;
  inp.dispatchEvent(new w.Event('input'));
  return inp;
}

async function bootCreate(opts = {}) {
  const {
    options = () => defaultOptions(),
    terms = () => ({ mode: 'local', unlocked: true, sessions: [] }),
    handlers = {},
    sessionData = null,
    query = '?tab=rules&view=add-project',
  } = opts;
  const calls = [];
  const before = 'window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: "alice", role: "admin" }) };';
  const w = v2({ query, before });
  if (sessionData) {
    Object.entries(sessionData).forEach(([k, v]) => w.sessionStorage.setItem(k, v));
  }
  const orig = w.fetch;
  w.fetch = (url, fetchOpts = {}) => {
    const u = String(url);
    const method = (fetchOpts.method || 'GET').toUpperCase();
    const path = u.split('?')[0];
    if (path === 'me' || path === '/me') return jsonRes(200, { user: 'alice', role: 'admin' });
    const asRes = (v) => (v && typeof v.then === 'function' ? v : jsonRes(200, v));
    if (path === '/api/terms') {
      calls.push({ method, url: u, body: null });
      return asRes(terms());
    }
    if (path === '/api/projects/options') {
      calls.push({ method, url: u, body: null });
      return asRes(options());
    }
    if (path === '/api/projects/logins') return asRes({ logins: [] });
    if (path.startsWith('/api/projects/')) {
      const body = fetchOpts.body ? JSON.parse(fetchOpts.body) : null;
      calls.push({ method, url: u, body });
      const key = `${method} ${path}`;
      if (handlers[key]) return handlers[key](u, body, fetchOpts);
      return jsonRes(404, { error: `unmocked ${key}` });
    }
    return orig ? orig(url, fetchOpts) : jsonRes(404, {});
  };
  deliver(w, full());
  await settle();
  await settle();
  return { w, calls };
}

async function openCreateRepo(w) {
  clickByText(wiz(w), 'Create a new project');
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  await settle();
}

async function walkCreateToReview(w, required) {
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  act(wiz(w), 'pw-next').click();
  await settle();
  if (required) {
    act(wiz(w), 'pw-next').click();
    await settle();
    assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
    assert.equal(wiz(w).querySelector('.pw-field-err').textContent, 'This answer is required.');
    if (required === 'pw-q-owner') assert.ok(act(wiz(w), 'pw-q-fast-lane').closest('details'));
    setInput(w, required, 'example');
  }
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Review');
}

test('Opening Create directly keeps rule search and summary ahead of the repository form', async () => {
  const { w } = await bootCreate();
  await openCreateRepo(w);
  const nav = w.document.getElementById('rules-subnav');
  assert.equal(nav.hidden, false);
  assert.ok(act(nav, 'rules-subnav-find'));
  assert.equal(nav.querySelectorAll('.rules-tile').length, 5);
  assert.ok(nav.compareDocumentPosition(wiz(w)) & w.Node.DOCUMENT_POSITION_FOLLOWING);
});

// Bug caught: Start step missing flow switcher or showing the wrong Repository fields after toggling flows.
test('D1: toggling Create a new project and Add an existing project shows each flow Repository fields', async () => {
  const { w } = await bootCreate();
  await openCreateRepo(w);
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.ok(wiz(w).querySelector('[data-act="pw-create-name"]'));
  assert.ok(wiz(w).querySelector('[data-act="pw-create-folder"]'));
  const group = wiz(w).querySelector('[aria-label="What should the new project start with?"]');
  assert.deepEqual(Array.from(group.querySelectorAll('[role="radio"]'), (card) =>
    [card.firstChild.textContent, card.lastChild.textContent, card.getAttribute('aria-checked')]), [
    ['Empty project', 'A folder with a short README. Conveyor adds the tests with the first code it builds.', 'true'],
    ['Copy another repository', 'Copies the files of a repository you choose, without its history.', 'false'],
  ]);
  assert.doesNotMatch(wiz(w).textContent, /starter/i);
  assert.match(wiz(w).textContent, /Create on GitHub/);
  assert.match(wiz(w).textContent, /Use an empty repository/);
  assert.match(wiz(w).textContent, /Keep on this machine only/);

  // Back to Start -> Add an existing project -> Repository shows folder & address toggle.
  act(wiz(w), 'pw-back').click();
  await settle();
  clickByText(wiz(w), 'Add an existing project');
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.ok(wiz(w).querySelector('[data-act="pw-mode-folder"]'));
  assert.ok(wiz(w).querySelector('[data-act="pw-mode-url"]'));
  assert.ok(wiz(w).querySelector('[data-act="pw-target"]'));
  assert.equal(wiz(w).querySelector('[data-act="pw-create-name"]'), null);
});

test('D2: Empty project requires options answers and sends them with detected Advanced values', async () => {
  const startHandlers = {
    'POST /api/projects/folders': (_, { path }) => jsonRes(200, {
      path, parent: path === '/srv/repos' ? '/srv' : '/srv/repos', git: false,
      folders: path === '/srv/repos' ? [{ name: 'work space', hidden: false, git: false }] : [],
    }),
    'POST /api/projects/start': () => jsonRes(202, { id: 'job-c1', state: 'running' }),
    'GET /api/projects/job': () => jsonRes(200, {
      id: 'job-c1', state: 'done', name: 'my-app', targetDir: '/srv/repos/my-app', steps: [],
    }),
  };

  const { w, calls } = await bootCreate({ handlers: startHandlers, options: () => defaultOptions({ questions: [
    { flag: '--owner', text: 'Owner', required: true },
    { flag: '--fast-lane', safeDefault: true, detected: 'no' },
  ] }) });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'my-app');
  const folder = () => act(wiz(w), 'pw-create-folder').textContent;
  assert.equal(folder(), '/srv/repos/my-app', 'folder should be proposed from name and folderBase');
  // A rename used to overwrite the chosen parent or leave the old name in the start request.
  act(wiz(w), 'pw-create-folder-browse').click();
  await settle();
  const dialog = w.document.querySelector('.pw-folders');
  dialog.querySelector('.pw-folder-row').click();
  await settle();
  assert.match(dialog.textContent, /No folders in here/);
  assert.equal(dialog.querySelector('code').textContent, '/srv/repos/work space/my-app');
  act(dialog, 'pw-use').click();
  assert.equal(folder(), '/srv/repos/work space/my-app');
  setInput(w, 'pw-create-name', 'renamed');
  assert.equal(folder(), '/srv/repos/work space/renamed');
  await walkCreateToReview(w, 'pw-q-owner');
  const reviewText = wiz(w).textContent;
  assert.match(reviewText, /Starts withEmpty project/);
  assert.match(reviewText, /\/srv\/repos\/work space\/renamed/);
  assert.match(reviewText, /First push/i);
  assert.equal(calls.filter((c) => c.url === '/api/projects/start').length, 0);

  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const starts = calls.filter((c) => c.url === '/api/projects/start');
  assert.equal(starts.length, 1);
  assert.equal(starts[0].body.kind, 'create');
  assert.equal(starts[0].body.starter, 'empty');
  assert.match(reviewText, /--owner example --fast-lane no/);
  assert.deepEqual(starts[0].body.answers.setupArgs, ['--owner', 'example', '--fast-lane', 'no']);
  assert.equal(starts[0].body.name, 'renamed');
  assert.equal(starts[0].body.folder, '/srv/repos/work space/renamed');
});

test('D3: Copy blocks missing or failed addresses and requires inspection answers before starting', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/inspect': (_, { target }) => target.endsWith('/bad')
        ? jsonRes(422, { error: 'Repository unavailable' })
        : jsonRes(200, { questions: [{ flag: '--product', required: true }] }),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-c2', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-c2', state: 'done', name: 'tpl-app', targetDir: '/srv/repos/tpl-app', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'tpl-app');
  clickByText(wiz(w), 'Copy another repository');
  await settle();
  assert.ok(wiz(w).querySelector('[data-act="pw-template-url"]'));

  // Empty address cannot go on.
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.ok(wiz(w).querySelector('.pw-field-err'));

  setInput(w, 'pw-template-url', 'https://example.com/bad');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-template-url').closest('.tracker-field').querySelector('.pw-field-err').textContent, 'Repository unavailable');

  const tplUrl = 'https://example.com/team/starter.git';
  setInput(w, 'pw-template-url', tplUrl);
  await walkCreateToReview(w, 'pw-q-product');
  assert.equal(calls.filter(c => c.url === '/api/projects/inspect').at(-1).body.target, tplUrl);
  assert.match(wiz(w).textContent, /--product example/);
  assert.match(wiz(w).textContent, /https:\/\/example\.com\/team\/starter\.git/);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.starter, tplUrl);
  assert.deepEqual(start.body.answers.setupArgs, ['--product', 'example']);
});

test('Copy locally loses Next and Set up project and shows an unrelated error when options returns 502', async () => {
  const { w, calls } = await bootCreate({
    options: () => jsonRes(502, { error: 'options down' }),
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, { questions: [{ flag: '--product', required: true }] }),
      'POST /api/projects/folders': () => jsonRes(200, { path: '/srv/repos', parent: '/srv', git: false, folders: [] }),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-copy', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-copy', state: 'done', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'copy-app');
  act(wiz(w), 'pw-create-folder-browse').click();
  await settle();
  act(w.document.querySelector('.pw-folders'), 'pw-use').click();
  assert.equal(act(wiz(w), 'pw-create-folder').textContent, '/srv/repos/copy-app');
  clickByText(wiz(w), 'Copy another repository');
  setInput(w, 'pw-template-url', 'https://example.com/team/source.git');
  clickByText(wiz(w), 'Keep on this machine only');
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  setInput(w, 'pw-q-product', 'example');
  assert.doesNotMatch(wiz(w).textContent, /options down/);
  act(wiz(w), 'pw-next').click();
  await settle();
  // On Review the failed read has one place: the notice that it is not known whether Claude Code will trust a copy.
  assert.equal(wiz(w).textContent.split('options down').length, 2);
  assert.match(wiz(w).textContent, /Could not check whether the Board copies this project to its own machine: options down\./);
  act(wiz(w), 'pw-start').click();
  await settle();
  const start = calls.find(c => c.url === '/api/projects/start');
  assert.deepEqual(start.body.answers.setupArgs, ['--product', 'example']);
});

test('Copy cannot skip home validation during inspection or keep forward links after a source edit', async () => {
  let finish;
  const inspection = new Promise(resolve => { finish = resolve; });
  const { w } = await bootCreate({
    handlers: { 'POST /api/projects/inspect': () => inspection },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'copy-app');
  clickByText(wiz(w), 'Keep on this machine only');
  clickByText(wiz(w), 'Copy another repository');
  setInput(w, 'pw-template-url', 'https://example.com/team/source.git');
  act(wiz(w), 'pw-next').click();
  assert.equal(act(wiz(w), 'pw-next').textContent, 'Checking');
  clickByText(wiz(w), 'Use an empty repository');
  finish(jsonRes(200, { questions: [] }));
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.equal(wiz(w).querySelector('.pw-field-err').textContent, 'Enter the empty repository address.');

  setInput(w, 'pw-home-url-input', 'https://example.com/team/new.git');
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-back').click();
  assert.equal(act(wiz(w), 'pw-step-2').disabled, false);
  setInput(w, 'pw-template-url', 'https://example.com/team/other.git');
  assert.equal(act(wiz(w), 'pw-step-2').disabled, true);
});

// Bug caught: Create on GitHub hiding account name or defaulting to public instead of private.
test('D4: Create on GitHub shows account name and defaults to private on Review and start request', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-c3', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-c3', state: 'done', name: 'gh-app', targetDir: '/srv/repos/gh-app', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'gh-app');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /octo-user/);
  assert.equal(act(wiz(w), 'pw-vis-private').getAttribute('aria-pressed'), 'true');
  assert.equal(act(wiz(w), 'pw-vis-public').getAttribute('aria-pressed'), 'false');

  await walkCreateToReview(w);
  assert.match(wiz(w).textContent, /octo-user\/gh-app/);
  assert.match(wiz(w).textContent, /Private/);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.home, 'github');
  assert.equal(start.body.public, false);
  assert.equal(start.body.answers.tracker.type, 'github');
  assert.equal(start.body.answers.tracker.visibility, 'private');
  assert.equal('authRef' in start.body.answers, false);
  assert.equal('token' in start.body, false);
});

// Bug caught: signed-out GitHub hiding `conveyor login gh`, showing a dead terminal link when terminal is off,
// or failing to refresh sign-in state when clicking Create on GitHub again.
test('D5: signed-out GitHub shows conveyor login gh, respects terminal capability, and refreshes on click', async () => {
  let signedIn = false;
  let termMode = 'local';
  const { w, calls } = await bootCreate({
    options: () => defaultOptions({
      folderBase: undefined,
      github: signedIn
        ? { installed: true, signedIn: true, account: 'octo-signed' }
        : { installed: true, signedIn: false, account: null },
    }),
    terms: () => ({ mode: termMode, unlocked: true, sessions: [] }),
  });
  await openCreateRepo(w);
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /conveyor login gh/);
  const termLink = wiz(w).querySelector('[data-act="pw-gh-login-term"]');
  assert.ok(termLink, 'terminal link should appear when terminal is on');
  assert.equal(termLink.getAttribute('href'), '/terminal');

  // When terminal is off, show command only with no terminal link.
  termMode = 'off';
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /conveyor login gh/);
  assert.equal(wiz(w).querySelector('[data-act="pw-gh-login-term"]'), null, 'must hide terminal link when terminal is off');

  // After sign-in, clicking Create on GitHub again refreshes state and shows the account.
  signedIn = true;
  const beforeCalls = calls.filter((c) => c.url === '/api/projects/options').length;
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.ok(calls.filter((c) => c.url === '/api/projects/options').length > beforeCalls);
  assert.match(wiz(w).textContent, /octo-signed/);
  assert.doesNotMatch(wiz(w).textContent, /is not signed in/i);
});

// Bug caught: empty repository address missing from Review or start request.
test('D6: Use an empty repository shows its address on Review and in start request', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-c4', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-c4', state: 'done', name: 'empty-app', targetDir: '/srv/repos/empty-app', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'empty-app');
  clickByText(wiz(w), 'Use an empty repository');
  await settle();
  const repoUrl = 'https://example.com/team/empty.git';
  setInput(w, 'pw-home-url-input', repoUrl);
  await walkCreateToReview(w);
  assert.match(wiz(w).textContent, /https:\/\/example\.com\/team\/empty\.git/);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.home, repoUrl);
});

// Bug caught: Keep on this machine only missing either warning or not pre-selecting Local tracker in the next step.
test('D7: Keep on this machine only shows both warnings and chooses Local tracker first in Issue tracker', async () => {
  const { w } = await bootCreate();
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'local-app');
  clickByText(wiz(w), 'Keep on this machine only');
  await settle();
  assert.match(wiz(w).textContent, /no backup off this machine/i);
  assert.match(wiz(w).textContent, /no pull requests/i);
  assert.match(wiz(w).textContent, /no account needed/i);

  // Next step chooses Local tracker first, disables non-local trackers with the limit message,
  // and lets the user change the Local tracker's storage options.
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  assert.equal(act(wiz(w), 'tracker-pick-local').getAttribute('aria-checked'), 'true');
  assert.equal(act(wiz(w), 'tracker-pick-github').disabled, true);
  assert.match(wiz(w).textContent, /must use the Local Markdown tracker/i);
  act(wiz(w), 'tracker-storage-repo').click();
  await settle();
  assert.equal(act(wiz(w), 'tracker-storage-repo').getAttribute('aria-pressed'), 'true');

  // Back and Next with same home preserves chosen answers.
  act(wiz(w), 'pw-back').click();
  await settle();
  assert.equal(act(wiz(w), 'pw-create-name').value, 'local-app');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'tracker-pick-local').getAttribute('aria-checked'), 'true');
  assert.equal(act(wiz(w), 'tracker-storage-repo').getAttribute('aria-pressed'), 'true');
});

test('D8: old language choices stay hidden and GitHub refresh preserves Empty project', async () => {
  let startersNow = ['node', 'python', 'empty'];
  const { w, calls } = await bootCreate({
    options: () => defaultOptions({
      starters: startersNow,
    }),
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-c5', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-c5', state: 'done', name: 'rust-app', targetDir: '/srv/repos/rust-app', steps: [] }),
    },
  });
  await openCreateRepo(w);
  assert.match(wiz(w).textContent, /Empty project/);

  assert.doesNotMatch(wiz(w).textContent, /Node starter|Python starter/);
  startersNow = ['node'];
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /Empty project/);

  setInput(w, 'pw-create-name', 'rust-app');
  clickByText(wiz(w), 'Empty project');
  await settle();
  await walkCreateToReview(w);
  assert.match(wiz(w).textContent, /Empty project/);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.starter, 'empty');
});

// Bug caught (E1): renaming in Project step or in Repository step after reload left tracker.repo pointing at the old name.
test('E1: renaming in Project step and after reload updates tracker.repo in Review and start request', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-e1', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-e1', state: 'done', name: 'bar', targetDir: '/srv/repos/bar', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'foo');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
  setInput(w, 'pw-name', 'bar');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.match(wiz(w).textContent, /octo-user\/bar/);
  assert.doesNotMatch(wiz(w).textContent, /octo-user\/foo/);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.name, 'bar');
  assert.equal(start.body.answers.tracker.repo, 'octo-user/bar');

  // Reload on Repository step must keep lastAutoRepo so renaming foo -> baz updates tracker.repo.
  const draft = JSON.stringify({
    step: 1, maxStep: 2, flow: 'create',
    createName: 'foo', createFolder: '/srv/repos/foo', createFolderTouched: false,
    starterChoice: 'node', homeChoice: 'github', repoPublic: false,
    trackerHomeSynced: 'github', lastAutoRepo: 'octo-user/foo',
    tracker: { draft: { type: 'github', host: 'github.com', repo: 'octo-user/foo' }, authMethod: 'cli' },
  });
  const { w: w2, calls: calls2 } = await bootCreate({
    sessionData: { 'conveyor-project-wizard-draft': draft },
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-e1b', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-e1b', state: 'done', name: 'baz', targetDir: '/srv/repos/baz', steps: [] }),
    },
  });
  setInput(w2, 'pw-create-name', 'baz');
  await walkCreateToReview(w2);
  act(wiz(w2), 'pw-start').click();
  await settle();
  await settle();
  const start2 = calls2.find((c) => c.url === '/api/projects/start');
  assert.equal(start2.body.answers.tracker.repo, 'octo-user/baz');
});

// Bug caught (E2): switching between Create and Add flows kept the other flow's tracker state and inspectedTarget.
test('E2: switching between Create and Add flows resets tracker state in both directions', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/folders': () => jsonRes(200, { path: '/srv/app', parent: '/srv', git: true, folders: [] }),
      'POST /api/projects/inspect': () => jsonRes(200, {
        source: '/srv/app', kind: 'folder', remoteUrl: 'https://github.com/owner/app.git',
        name: 'app', defaultBranch: 'main', hasUncommittedChanges: false,
        tracker: { provider: 'github', host: 'github.com', slug: 'owner/app', tracker: { type: 'github', repo: 'owner/app' } },
        questions: [],
      }),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-e2', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-e2', state: 'done', name: 'foo', targetDir: '/srv/repos/foo', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'foo');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'tracker-repo').value, 'octo-user/foo');

  // Switch to Add and inspect /srv/app -> tracker becomes owner/app.
  act(wiz(w), 'pw-back').click();
  await settle();
  act(wiz(w), 'pw-back').click();
  await settle();
  clickByText(wiz(w), 'Add an existing project');
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-target-browse').click();
  await settle();
  act(w.document.querySelector('.pw-folders'), 'pw-use').click();
  act(wiz(w), 'pw-next').click();
  await settle();
  await settle();
  assert.equal(act(wiz(w), 'tracker-repo').value, 'owner/app');

  // Switch back to Create -> tracker must resync to octo-user/foo, not keep owner/app.
  act(wiz(w), 'pw-back').click();
  await settle();
  act(wiz(w), 'pw-back').click();
  await settle();
  clickByText(wiz(w), 'Create a new project');
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'tracker-repo').value, 'octo-user/foo');

  // Reverse: switch back to Add and re-inspect the same /srv/app -> must not keep octo-user/foo.
  act(wiz(w), 'pw-back').click();
  await settle();
  act(wiz(w), 'pw-back').click();
  await settle();
  clickByText(wiz(w), 'Add an existing project');
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  await settle();
  assert.equal(act(wiz(w), 'tracker-repo').value, 'owner/app');
  assert.equal(calls.filter((c) => c.url === '/api/projects/inspect').length, 2);
});

// Bug caught (E3): missing folderBase proposed unwritable /repos/<name> instead of leaving the folder empty,
// or late folderBase arrival crashed / skipped proposing the folder from an already-typed name.
test('E3: missing folderBase leaves proposed folder empty and late folderBase fills it from name', async () => {
  const { w } = await bootCreate({ options: () => defaultOptions({ folderBase: undefined }) });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'my-app');
  assert.equal(act(wiz(w), 'pw-create-folder').textContent, 'No folder chosen');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.ok(wiz(w).querySelector('.pw-field-err'));

  // Reload with name already set and empty folder; options returning folderBase fills it without throwing.
  const draft = JSON.stringify({
    step: 1, maxStep: 1, flow: 'create',
    createName: 'late-app', createFolder: '', createFolderTouched: false,
    starterChoice: 'python', homeChoice: 'github',
  });
  const { w: w2 } = await bootCreate({ sessionData: { 'conveyor-project-wizard-draft': draft } });
  assert.equal(act(wiz(w2), 'pw-create-folder').textContent, '/srv/repos/late-app');
  assert.equal(act(wiz(w2), 'pw-starter-empty').getAttribute('aria-checked'), 'true');
});

// Bug caught (E4): stale draft with a non-local tracker on Keep on this machine only bypassed validateTracker.
test('E4: Keep on this machine only blocks advancing with a non-local tracker from a stale draft', async () => {
  const draft = JSON.stringify({
    step: 2, maxStep: 3, flow: 'create',
    createName: 'local-app', createFolder: '/srv/repos/local-app', createFolderTouched: true,
    starterChoice: 'empty', inspectedTarget: 'empty', inspectResult: { questions: [] }, homeChoice: 'local', trackerHomeSynced: 'local',
    tracker: { draft: { type: 'github', host: 'github.com', repo: 'owner/app' }, authMethod: 'cli' },
  });
  const { w } = await bootCreate({ sessionData: { 'conveyor-project-wizard-draft': draft } });
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
  assert.match(wiz(w).querySelector('.pw-field-err').textContent, /Create on GitHub|Use an empty repository/);
});

test('E5: Create on GitHub offers Linear credentials and keeps the GitLab CLI label on Review', async () => {
  const { w } = await bootCreate();
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'gl-app');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'tracker-pick-linear').click();
  await settle();
  assert.ok(act(wiz(w), 'tracker-auth-env'));
  const method = act(wiz(w), 'tracker-login-method');
  method.value = 'token';
  method.dispatchEvent(new w.Event('change'));
  await settle();
  assert.ok(act(wiz(w), 'tracker-token-input'));
  act(wiz(w), 'tracker-pick-gitlab').click();
  await settle();
  setInput(w, 'tracker-repo', 'team/gl-app');
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.match(wiz(w).textContent, /Host CLI login/);
  assert.doesNotMatch(wiz(w).textContent, /GitHub CLI login \(conveyor login gh\)/);
});

// Bug caught (E6): missing GitHub CLI told user to run `conveyor login gh` without saying to install gh first.
test('E6: missing GitHub CLI tells user to install GitHub CLI before running conveyor login gh', async () => {
  const { w } = await bootCreate({
    options: () => defaultOptions({ github: { installed: false, signedIn: false, account: null } }),
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'no-gh');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  assert.match(wiz(w).textContent, /Install the GitHub CLI and run conveyor login gh/);
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.match(wiz(w).querySelector('[data-act="pw-home-github"]').closest('.pw-section').textContent, /Install the GitHub CLI and run conveyor login gh/);
});

// Bug caught (E7): slow /api/projects/options and /api/terms replies replaced DOM nodes and dropped focus/caret.
test('E7: slow options and terms answers keep focus and caret in Project name', async () => {
  let optCall = 0;
  let resolveGh;
  let resolveTerms;
  const { w } = await bootCreate({
    options: () => {
      optCall += 1;
      if (optCall === 1) return defaultOptions();
      return new Promise((res) => { resolveGh = res; });
    },
    terms: () => new Promise((res) => { resolveTerms = res; }),
  });
  await openCreateRepo(w);
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  const nameInp = setInput(w, 'pw-create-name', 'my-app');
  nameInp.focus();
  nameInp.setSelectionRange(2, 2);

  resolveGh({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(defaultOptions({ github: { installed: true, signedIn: false, account: null } }))), json: () => Promise.resolve(defaultOptions({ github: { installed: true, signedIn: false, account: null } })) });
  await settle(); await settle();
  assert.equal(w.document.activeElement.dataset.act, 'pw-create-name', 'options reply must keep focus on Project name');
  assert.equal(w.document.activeElement.value, 'my-app');
  assert.equal(w.document.activeElement.selectionStart, 2);
  assert.equal(w.document.activeElement.selectionEnd, 2);

  resolveTerms({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ mode: 'local', unlocked: true, sessions: [] })), json: () => Promise.resolve({ mode: 'local', unlocked: true, sessions: [] }) });
  await settle(); await settle();
  assert.equal(w.document.activeElement.dataset.act, 'pw-create-name', 'terms reply must keep focus on Project name');
  assert.equal(w.document.activeElement.value, 'my-app');
  assert.equal(w.document.activeElement.selectionStart, 2);
  assert.equal(w.document.activeElement.selectionEnd, 2);
});

// Bug caught (E8): failed initial options read locked optionsLoaded=true so a later Create on GitHub read dropped starters.
test('E8: failed first options read retries on Create on GitHub and populates starters', async () => {
  let optCall = 0;
  const { w, calls } = await bootCreate({
    options: () => {
      optCall += 1;
      if (optCall <= 3) return jsonRes(502, { error: 'options down' });
      return jsonRes(200, defaultOptions());
    },
  });
  assert.equal(calls.filter((c) => c.url === '/api/projects/options').length, 1, 'failed init must not loop');
  await openCreateRepo(w);
  assert.equal(calls.filter((c) => c.url === '/api/projects/options').length, 3, 'failed retries must not loop');
  assert.match(wiz(w).textContent, /options down/);
  assert.doesNotMatch(wiz(w).textContent, /Empty project/);

  clickByText(wiz(w), 'Create on GitHub');
  await settle(); await settle();
  assert.match(wiz(w).textContent, /Empty project/);
  assert.match(wiz(w).textContent, /octo-user/);
  assert.doesNotMatch(wiz(w).textContent, /options down/);
  setInput(w, 'pw-create-name', 'recovered');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Issue tracker');
});

// Bug caught (E9): failed GitHub re-read hid the HTTP error when an older GitHub object was already stored.
test('E9: failed GitHub re-read shows error instead of stale signed-out state and blocks Next', async () => {
  let optCall = 0;
  const { w } = await bootCreate({
    options: () => {
      optCall += 1;
      if (optCall === 1) return jsonRes(200, defaultOptions({ github: { installed: true, signedIn: false, account: null } }));
      return jsonRes(502, { error: 'build machine unreachable' });
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'gh-err');
  clickByText(wiz(w), 'Create on GitHub');
  await settle(); await settle();
  const homeSec = wiz(w).querySelector('[data-act="pw-home-github"]').closest('.pw-section');
  assert.match(homeSec.textContent, /build machine unreachable/);
  assert.doesNotMatch(homeSec.textContent, /GitHub is not signed in/);
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Repository');
  assert.match(wiz(w).querySelector('.pw-field-err').textContent, /build machine unreachable/);
});

// Bug caught (E10): changing empty repository address kept old Connection works result or left button stuck on Testing….
test('E10: changing empty repository address clears old test result and in-flight test', async () => {
  let testCall = 0;
  let resolveSecond;
  const { w } = await bootCreate({
    handlers: {
      'POST /api/projects/test': () => {
        testCall += 1;
        if (testCall === 1) return jsonRes(200, { ok: true, checks: [{ name: 'auth', ok: true, detail: 'ok' }] });
        return new Promise((res) => { resolveSecond = res; });
      },
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'empty-app');
  clickByText(wiz(w), 'Use an empty repository');
  await settle();
  setInput(w, 'pw-home-url-input', 'https://example.com/team/a.git');
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  assert.match(wiz(w).textContent, /Connection works/);

  // Change address A -> B: previous test result must clear.
  act(wiz(w), 'pw-back').click();
  await settle();
  setInput(w, 'pw-home-url-input', 'https://example.com/team/b.git');
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.doesNotMatch(wiz(w).textContent, /Connection works/);

  // Start test on B, change B -> C while running, resolve old reply: button must not stay on Testing….
  act(wiz(w), 'tracker-test').click();
  await settle();
  act(wiz(w), 'pw-back').click();
  await settle();
  setInput(w, 'pw-home-url-input', 'https://example.com/team/c.git');
  resolveSecond({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ok: true, checks: [{ name: 'auth', ok: true }] })), json: () => Promise.resolve({ ok: true, checks: [{ name: 'auth', ok: true }] }) });
  await settle(); await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(act(wiz(w), 'tracker-test').disabled, false);
  assert.equal(act(wiz(w), 'tracker-test').textContent, 'Test connection');
  assert.doesNotMatch(wiz(w).textContent, /Connection works/);
});

test('Test connection must skip the uncreated GitHub repo for a token and pair Linear with its planned URL', async () => {
  const { w, calls } = await bootCreate({
    handlers: { 'POST /api/projects/test': () => jsonRes(200, { ok: true, checks: [] }) },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'gh-app');
  clickByText(wiz(w), 'Create on GitHub');
  await settle();
  await settle();
  const click = async (id) => { act(wiz(w), id).click(); await settle(); };
  await click('pw-next');
  await click('tracker-auth-new');
  setInput(w, 'tracker-token-input', 'test-token');
  await click('tracker-test');
  await click('tracker-pick-linear');
  setInput(w, 'tracker-auth-env', 'LINEAR_API_KEY');
  await click('tracker-test');
  await click('tracker-pick-jira');
  setInput(w, 'tracker-host', 'https://example.atlassian.net');
  setInput(w, 'tracker-project', 'CHK');
  setInput(w, 'tracker-auth-env', 'JIRA_API_TOKEN');
  setInput(w, 'tracker-jira-email', 'dev@example.com');
  await click('tracker-test');
  const [github, linear, jira] = calls.filter((c) => c.url === '/api/projects/test').map((c) => c.body);
  assert.equal(github.auth.method, 'token');
  assert.equal(github.authOnly, true);
  assert.equal(linear.remoteUrl, 'https://github.com/octo-user/gh-app.git');
  assert.equal('authOnly' in linear, false);
  // Bug caught (F1): Create on GitHub omitted remoteUrl for Jira, leaving forge='auto' without a repo URL.
  assert.equal(jira.remoteUrl, 'https://github.com/octo-user/gh-app.git');
  assert.equal('authOnly' in jira, false);
});

// Bug caught (E11, E12): Create on GitHub test did not send authOnly for planned repo, and Visibility hint was overwritten on start.
test('E11/E12: Create on GitHub sends authOnly only for planned repo and keeps Visibility hint on start', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/test': () => jsonRes(200, { ok: true, checks: [{ name: 'auth', ok: true, detail: 'ok' }] }),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-e11', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-e11', state: 'done', name: 'gh-app', targetDir: '/srv/repos/gh-app', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'gh-app');
  clickByText(wiz(w), 'Create on GitHub');
  await settle(); await settle();
  act(wiz(w), 'pw-next').click();
  await settle();

  // E11: default planned repo sends authOnly: true.
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  const tests1 = calls.filter((c) => c.url === '/api/projects/test');
  assert.equal(tests1.length, 1);
  assert.equal(tests1[0].body.authOnly, true);
  assert.equal(tests1[0].body.tracker.repo, 'octo-user/gh-app');
  assert.match(wiz(w).textContent, /Connection works/);

  // E11: overriding repo to a different repository runs full check (no authOnly).
  setInput(w, 'tracker-repo', 'octo-user/existing');
  act(wiz(w), 'tracker-test').click();
  await settle(); await settle();
  const tests2 = calls.filter((c) => c.url === '/api/projects/test');
  assert.equal(tests2.length, 2);
  assert.equal('authOnly' in tests2[1].body, false);

  // E12: Visibility hint under Advanced mapping & defaults is kept even when repo stays private.
  const adv = wiz(w).querySelector('details.tracker-adv');
  adv.open = true; adv.dispatchEvent(new w.Event('toggle'));
  const visSel = act(wiz(w), 'tracker-vis');
  visSel.value = 'public';
  visSel.dispatchEvent(new w.Event('change'));
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-start').click();
  await settle(); await settle();
  const start = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(start.body.public, false);
  assert.equal(start.body.answers.tracker.visibility, 'public');
});

// Bug caught (F1): saveDraft omitted folderBase, so reloading on Project step while /api/projects/options returned 502
// caused renaming foo -> bar to clear W.createFolder to "" and send folder: "" on start (and stale drafts without
// folderBase bypassed validateProject with no error message).
test('F1: reload on Project step during 502 options read keeps folderBase on rename and blocks empty folder on stale draft', async () => {
  const startHandlers = {
    'POST /api/projects/start': () => jsonRes(202, { id: 'job-f1', state: 'running' }),
    'GET /api/projects/job': () => jsonRes(200, { id: 'job-f1', state: 'done', name: 'bar', targetDir: '/srv/repos/bar', steps: [] }),
  };
  // A failed options refresh must not drop the draft's owner from Review or the start request.
  const { w } = await bootCreate({
    options: () => defaultOptions({ questions: [
      { flag: '--owner', text: 'Owner', kind: 'text', required: true, detected: null },
    ] }),
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'foo');
  assert.equal(act(wiz(w), 'pw-create-folder').textContent, '/srv/repos/foo');
  act(wiz(w), 'pw-next').click();
  await settle();
  act(wiz(w), 'pw-next').click();
  await settle();
  assert.equal(wiz(w).querySelector('.onboard-body h3').textContent, 'Project');
  setInput(w, 'pw-q-owner', 'team');
  const savedDraft = w.sessionStorage.getItem('conveyor-project-wizard-draft');
  assert.ok(savedDraft, 'expected saved wizard draft before reload');

  // Reload from the saved draft while /api/projects/options answers 502, rename foo -> bar, advance and start.
  const { w: w2, calls: calls2 } = await bootCreate({
    options: () => jsonRes(502, { error: 'options down' }),
    sessionData: { 'conveyor-project-wizard-draft': savedDraft },
    handlers: startHandlers,
  });
  assert.equal(wiz(w2).querySelector('.onboard-body h3').textContent, 'Project');
  setInput(w2, 'pw-name', 'bar');
  act(wiz(w2), 'pw-next').click();
  await settle();
  assert.equal(wiz(w2).querySelector('.onboard-body h3').textContent, 'Review');
  assert.match(wiz(w2).textContent, /\/srv\/repos\/bar/);
  assert.match(wiz(w2).textContent, /options down/);
  assert.match(wiz(w2).textContent, /--owner team/);
  act(wiz(w2), 'pw-start').click();
  await settle();
  await settle();
  const start = calls2.find((c) => c.url === '/api/projects/start');
  assert.ok(start, 'expected POST /api/projects/start');
  assert.equal(start.body.name, 'bar');
  assert.equal(start.body.folder, '/srv/repos/bar');
  assert.deepEqual(start.body.answers.setupArgs, ['--owner', 'team']);

  // Also cover a stale draft without folderBase when options returns 502: renaming must not silently pass empty folder.
  const stale = JSON.parse(savedDraft);
  delete stale.folderBase;
  const { w: w3, calls: calls3 } = await bootCreate({
    options: () => jsonRes(502, { error: 'options down' }),
    sessionData: { 'conveyor-project-wizard-draft': JSON.stringify(stale) },
    handlers: startHandlers,
  });
  assert.equal(wiz(w3).querySelector('.onboard-body h3').textContent, 'Project');
  setInput(w3, 'pw-name', 'bar');
  act(wiz(w3), 'pw-next').click();
  await settle();
  assert.equal(wiz(w3).querySelector('.onboard-body h3').textContent, 'Project');
  assert.match(wiz(w3).querySelector('.pw-field-err').textContent, /Repository/);
  assert.equal(calls3.filter((c) => c.url === '/api/projects/start').length, 0);
});

// Bug caught: the create page had no field for the project brief, a reload dropped it, the start request trimmed it, or
// the next project started with it.
test('G1: the project brief shows only under Empty project, survives a reload and starts the job as typed', async () => {
  const about = '  A booking site\n\nin Python, with "pytest" \n';
  const { w } = await bootCreate();
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'rooms');
  setInput(w, 'pw-about', about);
  clickByText(wiz(w), 'Copy another repository');
  await settle();
  assert.equal(wiz(w).querySelector('[data-act="pw-about"]'), null);
  clickByText(wiz(w), 'Empty project');
  await settle();

  const { w: w2, calls } = await bootCreate({
    sessionData: { 'conveyor-project-wizard-draft': w.sessionStorage.getItem('conveyor-project-wizard-draft') },
    handlers: {
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-g1', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-g1', state: 'done', name: 'rooms', steps: [] }),
    },
  });
  assert.equal(act(wiz(w2), 'pw-about').value, about);
  await walkCreateToReview(w2);
  act(wiz(w2), 'pw-start').click();
  await settle();
  await settle();
  assert.equal(calls.find((c) => c.url === '/api/projects/start').body.about, about);

  act(wiz(w2), 'pw-another').click();
  await settle();
  await openCreateRepo(w2);
  assert.equal(act(wiz(w2), 'pw-about').value, '');
});

// Bug caught: a brief typed before the change to Copy another repository went with the start request, which the engine refuses.
test('G2: a copied repository starts with no project brief', async () => {
  const { w, calls } = await bootCreate({
    handlers: {
      'POST /api/projects/inspect': () => jsonRes(200, { kind: 'url', name: 'template', questions: [], commands: [] }),
      'POST /api/projects/start': () => jsonRes(202, { id: 'job-g2', state: 'running' }),
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-g2', state: 'done', name: 'rooms', steps: [] }),
    },
  });
  await openCreateRepo(w);
  setInput(w, 'pw-create-name', 'rooms');
  setInput(w, 'pw-about', 'A booking site');
  clickByText(wiz(w), 'Copy another repository');
  await settle();
  setInput(w, 'pw-template-url', 'https://example.com/team/template.git');
  await walkCreateToReview(w);
  act(wiz(w), 'pw-start').click();
  await settle();
  await settle();
  const { body } = calls.find((c) => c.url === '/api/projects/start');
  assert.equal(body.starter, 'https://example.com/team/template.git');
  assert.equal('about' in body, false);
});

async function skeletonLine(job) {
  const { w } = await bootCreate({
    query: '?tab=rules&view=add-project&job=job-g3',
    handlers: {
      'GET /api/projects/job': () => jsonRes(200, { id: 'job-g3', state: 'done', name: 'rooms', steps: [], ...job }),
    },
  });
  assert.ok(act(wiz(w), 'pw-another'), 'expected the finish page');
  return { w, line: wiz(w).querySelector('[data-act="pw-finish-skeleton"]') };
}

// Bug caught: the finish page did not name the first issue, so the owner released other issues before the skeleton.
test('G3: the finish page links the skeleton issue of the job and says to release it first', async () => {
  const url = 'https://github.com/octo-user/rooms/issues/1';
  const { line } = await skeletonLine({
    tracker: { type: 'github', repo: 'octo-user/rooms' },
    skeletonIssue: { number: 1, ref: '#1', url, held: true, noBuilder: null },
  });
  assert.equal(line.querySelector('a').href, url);
  assert.equal(line.textContent, 'Release #1 first. It sets up the project skeleton. Let it land before you release other issues.');

  const none = await skeletonLine({ tracker: { type: 'github', repo: 'octo-user/rooms' } });
  assert.equal(none.line, null);
});

// Bug caught: a Local Markdown issue has no address, so the finish page named it with no way to open it.
test('G4: the finish page opens a local skeleton issue in the Board once the project is on it', async () => {
  const job = { tracker: { type: 'local' }, skeletonIssue: { number: 1, ref: '#1', url: null, held: true, noBuilder: null } };
  const { w, line } = await skeletonLine(job);
  line.querySelector('button').click();
  await settle();
  assert.match(w.document.querySelector('.local-issue-drawer').textContent, /Issue #1/);

  const waiting = await skeletonLine({ ...job, registered: false, registrationPending: true });
  assert.equal(waiting.line.querySelector('a, button'), null);
  assert.match(waiting.line.textContent, /^Release #1 first\./);
});
