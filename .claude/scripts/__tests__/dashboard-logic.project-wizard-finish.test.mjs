// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for the project wizard rules in parts/project-wizard-state.js.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const window = { DASH_BENCH_PAGES: [], DASH_APP: { core: () => {}, part: (n, f) => { if (n === 'project-wizard-state') state = f(); if (n === 'project-wizard-finish') finish = f(); } } };
let state = null;
let finish = null;
const load = (name) => vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${name}.js`, import.meta.url), 'utf8'), { window, URL });
load('project-wizard-state');
load('project-wizard-finish');
load('ct-shell-rules');

// Bug caught: a finished job alone marked the Set up stage done, before the project was on the Board or copied here, or,
// with the Board on the build machine, before the Conveyor plugin was on.
test("Set up is complete only for a registered project with the Board's own step done", () => {
  for (const name of ['board-copy', 'board-plugin']) {
    const job = (registered, step) => ({ state: 'done', registered, steps: step ? [{ name, state: step }] : [] });
    assert.equal(state.setupComplete(job(true, 'done')), true, name);
    assert.equal(state.setupComplete(job(true, 'running')), false, name);
    assert.equal(state.setupComplete(job(true, 'failed')), false, name);
    assert.equal(state.setupComplete(job(false)), false, 'the step is not there before the registration');
    assert.equal(state.setupComplete({ ...job(true), state: 'running' }), false);
    assert.equal(finish.stepViewModel({ name, state: 'failed', reason: 'no' }).showCopy, true, `${name} has no Try again`);
  }
  assert.equal(state.setupComplete(null), false);
});

test('Next must not claim GitHub is signed out while initial options load', () => {
  const errors = new Map();
  const draft = { createName: 'demo', createFolder: '/repos/demo', starters: ['empty'], starterChoice: 'empty', homeChoice: 'github', optionsLoading: true };
  assert.equal(state.validateCreateRepo(draft, errors), false);
  assert.match(errors.get('home'), /Checking GitHub/);
});

test('an invalid project name clears the proposed folder without blaming Repository', () => {
  const errors = new Map();
  const draft = { flow: 'create', createFolder: '' };
  assert.equal(state.validateProject('bad name', {}, null, errors, draft), false);
  assert.deepEqual([...errors.keys()], ['name']);
  draft.createFolderTouched = true;
  state.validateProject('', {}, null, errors, draft);
  assert.ok(errors.has('createFolder'));
});

test('a missing git flag or malformed second folder cannot enable a repository choice', () => {
  const data = { path: '/', parent: null, git: false, folders: [{ name: 'repo', hidden: false, git: true }] };
  assert.ok(state.validFolderList(data));
  assert.equal(state.validFolderList({ ...data, git: 'false' }), false);
  data.folders.push({ name: 'bad/path', hidden: false, git: false });
  assert.equal(state.validFolderList(data), false);
});

test('folder proposals avoid duplicate slashes at root and strip .git from SSH clone names', () => {
  assert.equal(state.proposeCreateFolder('demo', '/'), '/demo');
  assert.equal(state.cloneName('git@example.com:team/demo.git'), 'demo');
  assert.equal(state.cloneName('https://example.com/team/demo.git/'), 'demo');
  assert.equal(state.cloneName(''), '');
});

test('Card Spine requires actual files only for yes and drops stale files after switching to later', () => {
  const inspect = { questions: [
    { flag: '--spine', kind: 'choice', required: true },
    { flag: '--spine-files', kind: 'list', required: true },
  ] };
  const answers = { '--spine': 'yes', '--spine-files': ', ' };
  const errors = new Map();
  assert.equal(state.validateProject('app', answers, inspect, errors), false);
  assert.ok(errors.has('q:--spine-files'));
  answers['--spine'] = 'later';
  assert.equal(state.validateProject('app', answers, inspect, errors), true);
  answers['--spine-files'] = 'a_test.go';
  assert.deepEqual([...state.buildSetupArgs(answers, inspect)], ['--spine', 'later']);
});

test('No tests yet must drop the test and product answers, and no lint must drop its files', () => {
  const q = (flag, required) => ({ flag, kind: ['--product', '--lint-files'].includes(flag) ? 'list' : 'text', required });
  const inspect = { questions: [q('--lint', false), q('--lint-files', true), q('--rule-files', false),
    q('--no-tests', false), q('--product', true), q('--test', true)] };
  const answers = { '--lint': 'no', '--lint-files': '*.rs', '--rule-files': 'yes', '--no-tests': 'yes', '--product': 'src/', '--test': '' };
  const errors = new Map();
  assert.equal(state.validateProject('demo', answers, inspect, errors), true, [...errors.keys()].join());
  assert.deepEqual([...state.buildSetupArgs(answers, inspect)], ['--lint', 'no', '--rule-files', 'yes', '--no-tests', 'yes']);
  Object.assign(answers, { '--lint': 'cargo clippy', '--no-tests': 'no', '--test': 'cargo test' });
  assert.deepEqual([...state.buildSetupArgs(answers, inspect)], ['--lint', 'cargo clippy', '--lint-files', '*.rs',
    '--rule-files', 'yes', '--no-tests', 'no', '--product', 'src/', '--test', 'cargo test']);
});

test('folder spaces cannot leave a login name that setup will reject', () => {
  const st = { draft: { type: 'linear' }, logins: [], authMethod: 'token' };
  const { proposal } = state.loginOptions(st, 'My Project');
  assert.equal(proposal, 'linear-My-Project');
  assert.equal(state.loginError({ ...st, authRef: proposal }), '');
  for (const authRef of ['linear-My Project', '_name', 'a'.repeat(65)]) {
    assert.match(state.loginError({ ...st, authRef }), /Start with a letter or digit/, authRef);
  }
});

test('the suffix must fit within 64 characters even when another tracker owns the name', () => {
  const project = 'x'.repeat(64);
  for (const type of ['github', 'linear']) {
    const st = { draft: { type: 'github' }, logins: [{ ref: 'github-' + project.slice(0, 57), type }] };
    const { proposal } = state.loginOptions(st, project);
    assert.equal(proposal, 'github-' + project.slice(0, 55) + '-2', type);
    assert.equal(state.loginError({ ...st, authMethod: 'env', authRef: proposal }), '', type);
  }
});

test('a restored login must show load failures and reject removed or wrong-tracker logins', () => {
  const st = { draft: { type: 'linear' }, authMethod: 'saved', authRef: 'shared' };
  const loginFailure = 'Could not load saved logins. Access denied.';
  assert.equal(state.loginError({ ...st, loginFailure }), loginFailure);
  st.logins = [];
  assert.match(state.loginError(st), /Choose a saved login/);
  st.logins.push({ ref: 'shared', type: 'github' });
  assert.match(state.loginError(st), /Choose a saved login/);
});

const tf = {
  provOf: (id) => ({
    github: { id: 'github', name: 'GitHub' },
    gitlab: { id: 'gitlab', name: 'GitLab' },
    local: { id: 'local', name: 'Local Markdown' },
  }[id] || { id: 'github', name: 'GitHub' }),
};

// Bug caught: unknown tracker type fell back to GitHub name because provOf() defaults to PROVIDERS[0].
test('trackerSummary formats known providers and preserves unknown type names', () => {
  assert.equal(state.trackerSummary({ type: 'github', host: 'github.com', repo: 'acme/demo' }, tf), 'GitHub (github.com / acme/demo)');
  assert.equal(state.trackerSummary({ type: 'local' }, tf), 'Local Markdown');
  assert.equal(state.trackerSummary({ type: 'custom-tracker', host: 'tracker.example.com' }, tf), 'custom-tracker (tracker.example.com)');
  assert.equal(state.trackerSummary(null, tf), '');
  assert.equal(state.trackerSummary({}, tf), '');
});

// Bug caught: finish page dropped held count when doctor stopped before heldline or treated non-integer as 0.
test('heldCountOf prefers doctor heldCount and falls back to setup heldCount', () => {
  assert.equal(state.heldCountOf({ steps: [{ name: 'setup', heldCount: 2 }, { name: 'doctor', heldCount: 3 }] }), 3);
  assert.equal(state.heldCountOf({ steps: [{ name: 'setup', heldCount: 3 }, { name: 'doctor', heldCount: null }] }), 3);
  assert.equal(state.heldCountOf({ steps: [{ name: 'setup' }, { name: 'doctor', heldCount: 0 }] }), 0);
  assert.equal(state.heldCountOf({ steps: [{ name: 'setup', heldCount: -1 }, { name: 'doctor', heldCount: '3' }] }), null);
});

// Bug caught: the finish page kept doctor's count of 0 after the skeleton step held the first issue.
test('heldCountOf prefers the skeleton count, which is newer than doctor', () => {
  assert.equal(state.heldCountOf({ steps: [{ name: 'doctor', heldCount: 0 }, { name: 'skeleton', heldCount: 1 }] }), 1);
  assert.equal(state.heldCountOf({ steps: [{ name: 'doctor', heldCount: 2 }, { name: 'skeleton', state: 'waiting' }] }), 2);
});

// Bug caught: doctor failure hid the finish summary, or an earlier setup failure showed the finish summary prematurely.
test('showFinishPage only shows for done jobs or jobs failing at doctor', () => {
  assert.equal(state.showFinishPage({ state: 'done', steps: [] }), true);
  assert.equal(state.showFinishPage({ state: 'failed', steps: [{ name: 'setup', state: 'done' }, { name: 'doctor', state: 'failed' }] }), true);
  assert.equal(state.showFinishPage({ state: 'failed', steps: [{ name: 'setup', state: 'failed' }, { name: 'doctor', state: 'waiting' }] }), false);
  assert.equal(state.showFinishPage({ state: 'running', steps: [{ name: 'doctor', state: 'running' }] }), false);
  assert.equal(state.showFinishPage(null), false);
});

// Bug caught (E3): hiding Rules, Plan, and Queue links on every doctor failure even when machine.repos already lists the project (local Board),
// or showing them when the job failed and machine.repos does not list the project (remote Board),
// or showing links on a done remote job before registered is true.
test('canOpenFinishLinks allows done jobs and failed jobs already listed in machine.repos', () => {
  const failed = { state: 'failed', steps: [{ name: 'doctor', state: 'failed' }] };
  assert.equal(state.canOpenFinishLinks({ state: 'done' }, 'demo', null), true);
  assert.equal(state.canOpenFinishLinks({ state: 'done', registered: true }, 'demo', null), true);
  assert.equal(state.canOpenFinishLinks({ state: 'done', registered: false }, 'demo', { repos: ['demo'] }), false);
  assert.equal(state.canOpenFinishLinks(failed, 'demo', { repos: ['sample', 'demo'] }), true);
  assert.equal(state.canOpenFinishLinks(failed, 'demo', { repos: ['sample'] }), false);
  assert.equal(state.canOpenFinishLinks(failed, 'demo', null), false);
  assert.equal(state.canOpenFinishLinks(failed, '', { repos: [''] }), false);
  assert.equal(state.canOpenFinishLinks(null, 'demo', { repos: ['demo'] }), false);
});

// Bug caught (E3): pending registration state stayed true after a conflict reason arrived, after registered became true,
// or when a done job had no pending entry on the server (registrationPending false or missing).
test('isPendingRegistration and finishSummary track pending and conflicting remote registration', () => {
  assert.equal(state.isPendingRegistration({ state: 'done', registered: false, registrationPending: true }), true);
  assert.equal(state.isPendingRegistration({ state: 'done', registered: false, registrationPending: false }), false);
  assert.equal(state.isPendingRegistration({ state: 'done', registered: false }), false);
  assert.equal(state.isPendingRegistration({ state: 'done', registered: true, registrationPending: false }), false);
  assert.equal(state.isPendingRegistration({ state: 'done', registered: false, registrationPending: true, registrationError: 'name taken' }), false);
  assert.equal(state.isPendingRegistration({ state: 'running', registered: false, registrationPending: true }), false);

  const conflict = state.finishSummary({
    state: 'done',
    name: 'demo',
    registered: false,
    registrationPending: false,
    registrationError: 'conveyor/host.json already has a different record named demo',
    steps: [],
  }, tf);
  assert.equal(conflict.pendingRegistration, false);
  assert.equal(conflict.registrationError, 'conveyor/host.json already has a different record named demo');

  const pending = state.finishSummary({
    state: 'done',
    name: 'demo',
    registered: false,
    registrationPending: true,
    steps: [],
  }, tf);
  assert.equal(pending.pendingRegistration, true);
  assert.equal(pending.registrationError, '');
});

// Bug caught: a finished project that no poller waits to add had no way to the Board, or the button showed while the
// poller still had the job, before the job was done, or after the project was added.
test('canRegister is true only for a finished job that is neither on the Board nor waiting', () => {
  const job = (more) => ({ state: 'done', registered: false, registrationPending: false, ...more });
  assert.equal(state.canRegister(job()), true);
  assert.equal(state.canRegister(job({ registrationError: 'name taken' })), true);
  assert.equal(state.canRegister(job({ registrationPending: true })), false);
  assert.equal(state.canRegister(job({ registrationPending: true, registrationError: 'name taken' })), false);
  assert.equal(state.canRegister(job({ registered: true })), false);
  assert.equal(state.canRegister(job({ state: 'failed' })), false);
  assert.equal(state.canRegister(null), false);
});

test('finishSummary keeps the deferred push message after doctor finishes', () => {
  const lastLine = "not pushed, it goes with main's next push";
  const steps = [{ name: 'commit', state: 'done', lastLine }, { name: 'doctor', state: 'done', lastLine: 'ready' }];
  assert.equal(state.finishSummary({ steps }, tf).commitMessage, lastLine);
});

// Bug caught: doctor faults without fix or non-ready buildReadiness failed to mark notReady, clean job marked notReady,
// or stale/non-fault entries in faults overrode a ready answer from a passing doctor step (E1).
test('finishSummary captures faults, readiness, repository fallback, and clean ready state', () => {
  const clean = state.finishSummary({
    state: 'done',
    name: 'demo',
    targetDir: '/srv/demo',
    source: 'https://github.com/acme/demo.git',
    tracker: { type: 'github', repo: 'acme/demo' },
    steps: [{
      name: 'doctor',
      state: 'done',
      faults: [{ issue: 'CLAUDE.md at the root of /srv/demo', fix: 'run setup' }],
      buildReadiness: 'ready',
      heldCount: 3,
    }],
  }, tf);
  assert.equal(clean.notReady, false);
  assert.equal(clean.repo, 'https://github.com/acme/demo.git');
  assert.equal(clean.tracker, 'GitHub (acme/demo)');
  assert.equal(clean.heldCount, 3);

  const boardBad = state.finishSummary({
    state: 'failed',
    name: 'demo',
    steps: [{ name: 'doctor', state: 'failed', buildReadiness: 'ready', faults: [{ issue: 'the Board reads the project', fix: 'fix host.json' }] }],
  }, tf);
  assert.equal(boardBad.notReady, true);

  const noReadiness = state.finishSummary({
    state: 'done',
    name: 'demo',
    steps: [{ name: 'doctor', state: 'done', buildReadiness: '', faults: [{ issue: 'node missing', fix: 'install node' }] }],
  }, tf);
  assert.equal(noReadiness.notReady, true);

  const faulty = state.finishSummary({
    state: 'failed',
    name: 'demo',
    targetDir: '/srv/demo',
    repository: 'acme/demo',
    source: 'https://github.com/acme/demo.git',
    tracker: { type: 'gitlab', host: 'gitlab.example.com', repo: 'acme/demo' },
    steps: [{
      name: 'doctor',
      state: 'failed',
      reason: 'build readiness: not ready',
      buildReadiness: 'not ready',
      heldCount: 1,
      faults: [{ issue: 'gh signed in', fix: 'run conveyor login gh' }, { issue: 'no fix fault' }, { issue: '' }],
    }],
  }, tf);
  assert.equal(faulty.notReady, true);
  assert.equal(faulty.repo, 'acme/demo');
  assert.deepEqual(JSON.parse(JSON.stringify(faulty.faults)), [
    { issue: 'gh signed in', fix: 'run conveyor login gh' },
    { issue: 'no fix fault', fix: '' },
  ]);
  assert.equal(faulty.heldCount, 1);

  const boardOnly = state.finishSummary({
    state: 'done',
    name: 'demo',
    steps: [{ name: 'doctor', state: 'done', faults: [], buildReadiness: 'not ready (Board-only hold; seats are not configured yet)' }],
  }, tf);
  assert.equal(boardOnly.notReady, true);
});

// Bug caught: finish links left ?job= in the URL or omitted the new project from Rules Setup, Plan, and Queue links.
test('finishLinkHref builds URLs via CT_SHELL.addressOf, removes job, and sets project and repo', () => {
  const base = 'https://board.example.com/?tab=rules&view=add-project&job=pa-123&rule=cap';
  const rules = new URL(state.finishLinkHref(base, 'rules', 'setup', 'demo', window.CT_SHELL.addressOf));
  assert.equal(rules.searchParams.get('tab'), 'rules');
  assert.equal(rules.searchParams.get('view'), 'setup');
  assert.equal(rules.searchParams.get('job'), null);
  assert.equal(rules.searchParams.get('project'), 'demo');
  assert.equal(rules.searchParams.get('repo'), 'demo');

  const plan = new URL(state.finishLinkHref(base, 'plan', null, 'demo', window.CT_SHELL.addressOf));
  assert.equal(plan.searchParams.get('tab'), 'plan');
  assert.equal(plan.searchParams.get('view'), null);
  assert.equal(plan.searchParams.get('rule'), null);
  assert.equal(plan.searchParams.get('job'), null);
  assert.equal(plan.searchParams.get('project'), 'demo');
  assert.equal(plan.searchParams.get('repo'), 'demo');

  const queue = new URL(state.finishLinkHref(base, 'queue', 'board', 'demo', window.CT_SHELL.addressOf));
  assert.equal(queue.searchParams.get('tab'), 'overview');
  assert.equal(queue.searchParams.get('view'), 'board');
  assert.equal(queue.searchParams.get('job'), null);
  assert.equal(queue.searchParams.get('project'), 'demo');
  assert.equal(queue.searchParams.get('repo'), 'demo');

  assert.equal(state.finishLinkHref(base, 'plan', null, 'demo', null), null);
});

// Bug caught: reviewed dropped the inspected commit when commands were empty (skipping commit verification),
// approved unseen commands when commands were empty, omitted reviewed when commands existed with checkbox off,
// or finishSummary dropped doctor.commandsNotRun.
test('inspectCommands, buildReviewedAnswer, buildStartPayload, and commandsNotRun', () => {
  const sha = 'a'.repeat(40);
  const sha64 = 'f'.repeat(64);
  const cmds = [{ field: 'lint.commands[0].run', command: 'npm run lint' }];
  assert.deepEqual(
    JSON.parse(JSON.stringify(state.inspectCommands({ commands: [...cmds, { field: '', command: 'x' }, { field: 'a', command: '' }, null] }))),
    cmds,
  );
  assert.deepEqual(JSON.parse(JSON.stringify(state.inspectCommands({ commands: [] }))), []);
  assert.deepEqual(JSON.parse(JSON.stringify(state.inspectCommands(null))), []);

  assert.deepEqual(
    JSON.parse(JSON.stringify(state.buildReviewedAnswer({ flow: 'add', inspectResult: { commit: sha, commands: [] }, commandsApproved: true }))),
    { commit: sha, commands: false },
  );
  assert.equal(state.buildReviewedAnswer({ flow: 'add', inspectResult: { commit: 'short', commands: cmds }, commandsApproved: true }), null);
  assert.equal(state.buildReviewedAnswer({ flow: 'create', inspectResult: { commit: sha, commands: cmds }, commandsApproved: true }), null);
  assert.deepEqual(
    JSON.parse(JSON.stringify(state.buildReviewedAnswer({ flow: 'add', inspectResult: { commit: sha, commands: cmds }, commandsApproved: false }))),
    { commit: sha, commands: false },
  );
  assert.deepEqual(
    JSON.parse(JSON.stringify(state.buildReviewedAnswer({ flow: 'add', inspectResult: { commit: sha64, commands: cmds }, commandsApproved: true }))),
    { commit: sha64, commands: true },
  );

  const st = { draft: { type: 'local' } };
  const payload = state.buildStartPayload({
    flow: 'add', mode: 'folder', target: '/srv/demo', targetDir: '', projectName: 'demo',
    qAnswers: {}, inspectResult: { commit: sha, commands: cmds, questions: [] }, commandsApproved: false,
  }, st, null);
  assert.deepEqual(JSON.parse(JSON.stringify(payload.answers.reviewed)), { commit: sha, commands: false });

  const noCmdPayload = state.buildStartPayload({
    flow: 'add', mode: 'folder', target: '/srv/demo', targetDir: '', projectName: 'demo',
    qAnswers: {}, inspectResult: { commit: sha, commands: [], questions: [] }, commandsApproved: false,
  }, st, null);
  assert.deepEqual(JSON.parse(JSON.stringify(noCmdPayload.answers.reviewed)), { commit: sha, commands: false });

  assert.equal(state.finishSummary({ state: 'done', steps: [{ name: 'doctor', state: 'done', commandsNotRun: true }] }, tf).commandsNotRun, true);
  assert.equal(state.finishSummary({ state: 'done', steps: [{ name: 'doctor', state: 'done', commandsNotRun: 'yes' }] }, tf).commandsNotRun, false);
  assert.equal(state.finishSummary({ state: 'done', steps: [{ name: 'doctor', state: 'done' }] }, tf).commandsNotRun, false);
});

// Bugs caught: None went to setup as the path of a key file, and A key file with no path went as no answer at all.
test('a key answer is none, settings or a path, and a key file needs its path', () => {
  const q = { flag: '--claude-key', kind: 'text', required: false, safeDefault: true };
  const args = (v) => [...state.buildSetupArgs({ [q.flag]: v }, { questions: [q] })];
  assert.deepEqual(args(' None '), [q.flag, 'none']);
  assert.deepEqual(args('SETTINGS'), [q.flag, 'settings']);
  assert.deepEqual(args('/Keys/None '), [q.flag, '/Keys/None '], 'the name of a file can end in a space');
  assert.deepEqual(['None', ' settings', '/k', ''].map((v) => state.keyKind(v)), ['none', 'settings', 'file', 'file']);
  const errors = new Map();
  assert.equal(state.validateProject('demo', { [q.flag]: ' ' }, { questions: [q] }, errors), false);
  assert.equal(errors.get(`q:${q.flag}`), 'Enter the path of the key file.');
  assert.equal(state.validateProject('demo', { [q.flag]: 'none' }, { questions: [q] }, errors), true);
});

const keyRow = { flag: '--claude-key', kind: 'text', detected: 'none', required: false, safeDefault: true };
const ownerRow = { flag: '--owner', kind: 'text', detected: 'owner', required: false, safeDefault: true };
const routeRow = (flag) => ({ flag, kind: 'choice', detected: null, required: true, safeDefault: false, ifKey: 'claude' });

// Bug caught: a default that the user did not touch went to setup as an answer, so setup did not say that it took it.
test('setup gets no answer for a default that the user did not touch', () => {
  const questions = [keyRow, ownerRow];
  assert.deepEqual([...state.buildSetupArgs({ '--claude-key': 'none', '--owner': 'owner' }, { questions })], []);
  assert.deepEqual([...state.buildSetupArgs({ '--claude-key': '/k', '--owner': 'Dana' }, { questions })], ['--claude-key', '/k', '--owner', 'Dana']);
});

// Bug caught: a valid key file made setup ask for a route, and the wizard had no field for it.
test('the route questions of a CLI show once the user names its key', () => {
  const questions = [keyRow, ...['--builder-route', '--fallback-route', '--claude-proxy'].map(routeRow)];
  const shown = (answers) => state.questionsOf({ questions }, answers).map((q) => q.flag).slice(1);
  assert.deepEqual(shown({ '--claude-key': 'None', '--builder-route': 'fallback' }), []);
  assert.deepEqual(shown({ '--claude-key': '/k' }), ['--builder-route']);
  assert.deepEqual(shown({ '--claude-key': '/k', '--builder-route': 'fallback' }), ['--builder-route', '--fallback-route']);
  assert.deepEqual(shown({ '--claude-key': '/k', '--builder-route': 'proxy' }), ['--builder-route', '--claude-proxy']);
});

// Bugs caught: a retry dropped the answers that the step does not show; a route that setup asked for had no field; and a
// route of a key file that is not there stayed after the user chose No key.
test('Change the answers gives the answers of the job, and the fields that setup asked for', () => {
  const questions = [keyRow, routeRow('--builder-route'), ownerRow];
  const open = (answers, reason) => ({ flow: 'add', projectName: 'demo', ...state.jobAnswers({ questions, answers }, reason) });
  const W = open({ '--claude-key': ['/gone'], '--builder-route': ['api'], '--owner': ['--team'], '--pin': [] }, 'conveyor: --claude-key: the key file /gone is not there');
  assert.deepEqual({ ...W.qAnswers }, { '--claude-key': '/gone', '--builder-route': 'api', '--owner': '--team' });
  W.qAnswers['--claude-key'] = 'none';
  assert.deepEqual([...state.buildRetryAnswers(W).setupArgs], ['--owner', '--team', '--pin']);
  const asked = open({}, 'setup needs: --builder-route <proxy, for builds, fixes and rebases, which run on claude>;');
  assert.deepEqual(state.questionsOf(asked.inspectResult, asked.qAnswers).map((q) => q.flag), ['--claude-key', '--builder-route', '--owner']);
});

// Bugs caught: the button showed for a failure that no answer of the step Project can end, or was missing for the name of
// a new project that the first check refuses.
test('Change the answers is only for a failure that an answer of the step Project can end', () => {
  const taken = "record name 'demo' is already taken in ~/.config/conveyor/host.json";
  const can = (name, reason, kind = 'add', jobState = 'failed') => finish.canChangeAnswers({
    kind, state: jobState, steps: [{ name: 'clone', state: 'done' }, { name, state: 'failed', reason }, { name: 'doctor', state: 'waiting' }],
  });
  assert.equal(can('setup', 'the key file /k is not there'), true);
  assert.equal(can('setup', 'the key file /k is not there', 'create'), true);
  assert.equal(can('check', taken), true);
  assert.equal(can('check', taken, 'create'), true);
  assert.equal(can('check', 'repository me/demo already exists on github.com; choose another --name', 'create'), true);
  assert.equal(can('check', 'repository /data/repos/demo.git already exists', 'create'), true);
  assert.equal(can('check', 'gh is not signed in'), false);
  assert.equal(can('commit', 'push refused'), false);
  assert.equal(can('setup', 'the Board runs commit e5ac78b, older than 39458ca: update Conveyor first'), false);
  assert.equal(can('setup', 'x', 'add', 'running'), false);
});

// Bug caught: mirrored lastLine caused duplicate failure text, and non-compatibility refusals could show Update Conveyor.
test('stepViewModel dedupes mirrored failure reasons and flags only compatibility refusals for Update Conveyor', () => {
  // The refusals as _pa_check_machine() (conveyor/lib/projectreview.sh) prints them.
  const served = 'in the checkout of a project this machine already serves';
  const how = `${served}, or use Update Conveyor on the Board`;
  const compat = `the machine's Conveyor runs commit e5ac78b, which cannot start a loop on commit 39458ca: update Conveyor first (run conveyor.sh install-service ${how})`;
  const dup = finish.stepViewModel({ name: 'check', state: 'failed', lastLine: compat, reason: compat });
  assert.equal(dup.preview, '');
  assert.equal(dup.fullOutput, '');
  assert.equal(dup.reason, compat);
  assert.equal(dup.showUpdate, true);
  assert.equal(dup.tone, 'bad');

  const board = `the Board runs commit e5ac78b, which cannot read this project's records: update Conveyor first (run conveyor.sh board ${how})`;
  for (const reason of [
    board,
    // Saved in a job that failed before the engine's update: these texts had no instructions in parentheses.
    "the machine's Conveyor runs commit e5ac78b, older than 39458ca: update Conveyor first",
    'the Board runs commit e5ac78b, older than 39458ca: update Conveyor first',
    `the machine's Conveyor runs commit e5ac78b, which cannot read this project's pack to start its loop: update Conveyor first (run conveyor.sh install-service ${how})`,
    `the machine's Conveyor (pid 41) runs from a checkout whose commit cannot be read, so it may not run commit 39458ca: update Conveyor first (stop it, then run conveyor.sh install-service ${served})`,
    `the machine's Conveyor runs from the checkout /repos/belt on commit e5ac78b, which cannot start a loop on commit 39458ca: update Conveyor first (stop it, then run conveyor.sh install-service ${served})`,
  ]) assert.equal(finish.stepViewModel({ name: 'check', state: 'failed', reason }).showUpdate, true, reason);
  // The setup step runs the same check again: a service that changed after the first check is refused there.
  assert.equal(finish.stepViewModel({ name: 'setup', state: 'failed', reason: compat }).showUpdate, true);
  // projectadd.sh puts the folder's path in this refusal, so the folder's name must not match.
  const folder = 'target folder /repos/update Conveyor first exists and is not a directory';
  assert.equal(finish.stepViewModel({ name: 'check', state: 'failed', reason: folder }).showUpdate, false);
  const quoted = `target folder /repos/${board} exists and is not a directory`;
  assert.equal(finish.stepViewModel({ name: 'check', state: 'failed', reason: quoted }).showUpdate, false);

  const distinct = finish.stepViewModel({ name: 'setup', state: 'failed', lastLine: 'boom\nline', reason: 'missing flag' });
  assert.equal(distinct.preview, 'boom line');
  assert.equal(distinct.fullOutput, 'boom\nline');
  assert.equal(distinct.showUpdate, false);

  assert.equal(finish.stepTone('waiting'), 'quiet');
  assert.equal(finish.stepTone('running'), 'info');
  assert.equal(finish.stepTone('done'), 'ok');
});
