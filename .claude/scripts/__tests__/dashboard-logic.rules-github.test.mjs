// SPDX-License-Identifier: Apache-2.0
// Unit tests for the rules of the group GitHub checks (parts/rules-github-rules.js, window.DASH_GITHUB_RULES).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const ctx = { window: {} };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-github-rules.js', import.meta.url), 'utf8'), ctx);
const G = ctx.window.DASH_GITHUB_RULES;
const plain = (x) => JSON.parse(JSON.stringify(x));
const A = '.github/workflows/a.yml';
const setup = (o) => ({ purpose: 'deploy', kind: 'setup', mode: 'write', arg: '', adds: true, step: 'add', reason: '', workflow: null, ...o });
const row = (c, job, draft, out) => { const v = plain(G.rowOf('deploy', c, job, draft, out)); return [v.chip && v.chip[0], v.button && v.button.label]; };

// Bug caught: a chip that says a test run passed for a workflow whose run never did; a row with no way on after a stop;
// what the agent wrote, or that it found no target, hidden while another workflow is in use.
test('rowOf: the chip and the button of each state', () => {
  const off = { deployChecksWorkflow: null }, on = { deployChecksWorkflow: A }, draft = { status: 'ok' };
  const write = (state) => ({ purpose: 'deploy', kind: 'write', state, reason: '' });
  const table = [
    [off, null, null, ['Off', 'Set it up']], [on, null, null, [null, null]],
    [on, setup({ state: 'done', workflow: A }), null, ['Test run passed', null]],
    [on, setup({ state: 'done', workflow: '.github/workflows/b.yml' }), null, [null, null]],
    [off, setup({ state: 'done', workflow: A }), draft, ['Off', 'Set it up']],
    [off, setup({ state: 'running' }), null, ['Setup runs', 'Setting it up…']], [on, setup({ state: 'failed' }), null, ['Setup stopped', 'Try again']],
    [off, write('running'), draft, ['The agent writes the workflow', 'Writing it…']], [off, write('failed'), draft, ['No workflow written', 'Try again']],
    [off, write('done'), draft, ['Ready to add', 'Set it up']], [off, write('no_target'), null, ['No staging target', 'Set it up']],
    [on, write('done'), draft, ['Ready to add', 'Set it up']], [on, write('no_target'), null, ['No staging target', 'Set it up']],
  ];
  for (const [c, job, d, want] of table) assert.deepEqual(row(c, job, d, false), want, JSON.stringify([c, job]));
  assert.deepEqual(row(off, null, null, true), ['Off', 'Starting…']);
});

// Bug caught: a workflow that needed no change shows a pull request that was never made.
test('steps: a workflow that needs no change has its test run alone', () => {
  assert.deepEqual(plain(G.steps(setup({ state: 'failed', step: 'test', adds: false }))), [['Test run on GitHub', 'failed']]);
  assert.deepEqual(plain(G.steps(setup({ state: 'running', step: 'add' }))).map((x) => x[1]), ['running', 'waiting', 'waiting']);
});

// Bugs caught: Try again for a file given by its bare name is refused by the server, which takes a full path; Try again
// after a draft was written again sends the old draft, which the host refuses each time.
test('againArgs: the arguments that failed', () => {
  assert.deepEqual(plain(G.againArgs(setup({ purpose: 'card', mode: 'new', arg: 'linux,macos' }))), ['setup', 'card', 'new', '--os', 'linux,macos']);
  assert.deepEqual(plain(G.againArgs(setup({ mode: 'use', arg: 'a.yml' }))), ['setup', 'deploy', 'use', A]);
  assert.deepEqual(plain(G.againArgs(setup({ arg: 'a1' }))), ['setup', 'deploy', 'write', '--draft', 'a1']);
  assert.deepEqual(['a1', 'b2'].map((hash) => G.redrafted(setup({ arg: 'a1' }), { status: 'ok', hash })), [false, true]);
  assert.deepEqual(plain(G.againArgs({ kind: 'write' })), ['write']);
});

// Bug caught: a private repository's cost not said; a workflow that Conveyor cannot read can be picked.
test('options and costs', () => {
  const [first, one, bad] = plain(G.options('card', [{ path: A, name: 'Check', needsChange: false, error: null }, { path: '.github/workflows/b.yml', name: 'b.yml', error: 'bad YAML' }]));
  assert.deepEqual([first.value, one.title, one.what, bad.off], ['new', 'Use a.yml', 'Check. Conveyor can start it as it is.', true]);
  assert.match(bad.what, /bad YAML/);
  assert.match(G.costs('card', first, true).join(' '), /Each finished card costs one GitHub run\. This repository is private, so the runs use its Actions minutes\./);
  assert.match(G.costs('card', first, null).join(' '), /If this repository is private, the runs use its Actions minutes\./);
  assert.doesNotMatch(G.costs('card', first, false).join(' '), /Actions minutes/);
  assert.match(G.keyWords(['A', 'B'])[0], /2 keys are missing on GitHub: A, B/);
  assert.equal(G.keyWords([]), null);
});

// Bugs caught: an Undo that does not put the record back; a file or check named clear that empties the list.
test('guess, undo and names: an Undo gives the record before the change', () => {
  const was = { cardChecksWorkflow: null, cardChecksPaths: ['clear'], cardChecksWait: 3, cardChecksRepair: true, deployChecksWorkflow: A, pushChecks: ['x', 'y'] };
  for (const [action, args] of [['card-checks', ['workflow', A]], ['card-checks', ['paths', 'ios/']], ['card-checks', ['wait', '4']], ['card-checks', ['repair', 'off']],
    ['deploy-checks', ['workflow', 'clear']], ['push-checks', ['clear']]]) {
    const [now] = plain(G.guess({ ...was }, action, args)), back = plain(G.undo(was, action, args));
    assert.notDeepEqual(now, was, `${action} ${args} changes the record`);
    assert.deepEqual(plain(G.guess(now, ...back))[0], was, `the Undo of ${action} ${args} is ${back}`);
  }
  assert.deepEqual(plain(G.names([])), ['clear']);
  assert.deepEqual(plain(G.names(['clear'])), ['clear', 'clear']);
});

// Bugs caught: a file name with a pattern sign saved as a pattern; a pattern set with `control card-checks paths` shown
// with a label or in another form than it was typed; a path with no such sign saved in another form than that command
// takes. (The gate: t_ccliteralpath.)
test('globOf and nameOf: a picked path is saved as the glob of it alone, and shows as its name', () => {
  for (const [path, glob] of [['release[1].md', 'release\\[1].md'], ['a*b?.md', 'a\\*b\\?.md'], ['a\\b', 'a\\\\b'], ['app/[slug]/', 'app/\\[slug]/'], ['ios/', 'ios/']]) {
    assert.equal(G.globOf(path), glob);
    assert.equal(G.nameOf(glob), path);
  }
  for (const pattern of ['src/**', 'src/\\[a]/*.md']) assert.equal(G.nameOf(pattern), pattern);
  assert.equal(G.words('card-checks', ['paths', 'release\\[1].md']), 'GitHub check only for cards that change release[1].md');
});

// Bug caught: a picked folder that has gone from the project cannot be taken off the list.
test('found: the search, and picked items that the list has not', () => {
  assert.deepEqual(plain(G.found(['ios/', 'web/'], ['gone/', 'ios/'], '')), ['gone/', 'ios/', 'web/']);
  assert.deepEqual(plain(G.found(['ios/', 'web/'], ['gone/'], ' WE')), ['web/']);
});
