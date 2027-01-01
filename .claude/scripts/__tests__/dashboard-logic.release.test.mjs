// SPDX-License-Identifier: Apache-2.0
// The Release panel's rules that use no page (panels/release.js, its mod.rules): what a run's state means, what
// Release waits for, and the words of a run on a box. The panel file runs in a bare context with
// parts/release-skip.js and a DASH_APP that only takes the panel, so no page is built. The suite question, a
// behaviour of the page: dashboard-view.release-ask.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = new Map();
const g = { DASH_APP: { panel: (mod) => { if (!g.mod) g.mod = mod; }, part: (k, make) => { parts.set(k, make()); }, use: (k) => parts.get(k) || { diffPanel: () => ({}) } } };
g.window = g;
vm.createContext(g);
for (const f of ['parts/push-anyway.js', 'parts/release-actions.js', 'parts/release-skip.js', 'panels/release.js']) vm.runInContext(readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8'), g);
const { stateOf, waitsOf, stepMore, machineSaid } = g.mod.rules;
// parts/push-anyway.js's, which parts/failed-tests.js reads.
const { DASH_PUSH_ANYWAY } = g;

test('Failed tests: relnotes logs leaked into notes and file totals counted flaky reruns twice', () => {
  const app = { core: (init) => init({ bind: () => {} }), part: (_, make) => { app.tests = make(); } };
  for (const part of ['app-steps', 'failed-tests']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${part}.js`, import.meta.url), 'utf8'), { window: { DASH_APP: app }, DASH_PUSH_ANYWAY });
  }
  const run = { step: 'release-prep', cases: ['relnotes', 'tests:b.js'], files: { failed: ['a.sh', 'tests/b.js'] },
    alone: [
      { case: 'a.sh: relnotes', verdict: 'failed', line: 'FAIL [relnotes]: wrong tag (at a.sh:42: check(tag))\nstack' },
      { case: 'tests/b.js: slow', verdict: 'flaky', line: '✖ slow (1.234ms) (at b.js:9: assert(false))' },
      { file: 'a.sh', case: 'limit', verdict: 'failed', line: 'limit: ' + 'x'.repeat(161) },
      { file: 'other/a.sh', case: 'limit', verdict: 'failed', line: 'not ok 1 - limit' },
    ] };
  const { failed, flaky } = app.tests.groups(run);
  assert.equal(failed.length, 2);
  assert.equal(failed[1].label, 'other/a.sh', 'files with the same basename must be distinguishable');
  assert.equal(failed[0].tests.length, 2);
  assert.equal(failed[0].tests[0].why, 'wrong tag');
  assert.equal(failed[0].tests[1].why, 'x'.repeat(160));
  assert.equal(flaky.length, 1);
  // Bug caught (#4508): stale Node records with no message now show "Line N: <code>" instead of "Failed with no message".
  assert.equal(flaky[0].tests[0].why, 'Line 9: assert(false)');
  assert.equal(failed[1].tests[0].why, 'Failed with no message. Its output has the details.');
  assert.equal(g.mod.rules.stepOf('a.sh: relnotes: failed', run, failed), null);
  assert.equal(g.mod.rules.stepOf('release notes missing', run, failed), 0);
  assert.equal(g.mod.rules.stepOf('the whole suite failed on d2cdb3ec0032 (exit 1; its output is in /tmp/release/wt.test); a failing status is posted', run, failed), null);
  // Bug it catches (#4508 follow-up F4): release-prep.sh:865 saves "the whole suite did not pass on <sha>", which
  // missed the earlier filter and leaked into step 2.
  assert.equal(g.mod.rules.stepOf('the whole suite did not pass on d2cdb3ec0032', run, failed), null);
  assert.equal(app.tests.groups({ ...run, fixes: [{ issue: 1, state: 'open' }] }).blocked, false);
  assert.equal(app.tests.groups({ ...run, fixes: [{ issue: 1, state: 'closed' }] }).blocked, true);
  assert.equal(app.tests.groups({ ...run, waitStopped: '2026-12-01T10:00:00Z' }).blocked, true);
});

// Bug it catches (#4508): full-checks: prefixes collapsed all failed tests into one row with reason "full-checks",
// Node TypeError [Error]: lines kept the error prefix or lost the message, and unconfirmed cases with runs:['failed']
// did not set reran.
test('Failed tests: strips job prefixes, extracts Node error messages, and marks rerun failures', () => {
  const app = { core: (init) => init({ bind: () => {} }), part: (_, make) => { app.tests = make(); } };
  for (const part of ['app-steps', 'failed-tests']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${part}.js`, import.meta.url), 'utf8'), { window: { DASH_APP: app }, DASH_PUSH_ANYWAY });
  }
  const got = app.tests.groups({
    cases: [
      { case: 'full-checks: src/config/__tests__/assertion.guard.test.ts: No weak assertion', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
      { case: 'full-checks: pipeline-check.test.sh', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
      { case: 'full-checks: chain lanes coverage-gate', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
      { case: 'ui.test.mjs: renders', line: '✖ renders (0.9ms): TypeError [Error]: board.querySelectorAll is not a function (at ui.test.mjs:51: board.querySelectorAll())', verdict: 'failed', runs: ['failed'] },
      { case: 'ui.test.mjs: run: a batch that ends on another project', line: '✖ run (0.9ms): TypeError [Error]: board.querySelectorAll is not a function (at ui.test.mjs:80: board.querySelectorAll())', verdict: 'failed', runs: ['failed'] },
    ],
  });
  assert.deepEqual(Array.from(got.failed, (r) => r.label), ['assertion.guard.test.ts', 'pipeline-check.test.sh', 'coverage-gate', 'ui.test.mjs']);
  assert.equal(got.failed[2].file, 'chain lanes coverage-gate');
  assert.equal(got.failed[0].tests[0].why, 'Failed with no message. No output was kept.');
  assert.equal(got.failed[0].tests[0].output, '');
  assert.equal(got.failed[1].tests[0].name, 'Whole file');
  assert.equal(got.failed[2].tests[0].name, 'Whole check');
  assert.equal(got.failed[3].tests[0].why, 'board.querySelectorAll is not a function');
  assert.equal(got.failed[3].tests[1].why, 'board.querySelectorAll is not a function');
  assert.ok(got.failed.every((r) => r.tests.every((t) => t.reran)), 'runs:[failed] marks reran');
});

// Bug it catches (#4508 E3): relsuite release writes string case names with no alone judgments and puts each saved
// failure line in reasons as "failed: <file>: <line>". Without reading reasons and fileAreas, Release showed
// "Failed with no message" and dropped the area chip.
test('Failed tests: reads Node errors and area chips from reasons and fileAreas when alone is empty', () => {
  const app = { core: (init) => init({ bind: () => {} }), part: (_, make) => { app.tests = make(); } };
  for (const part of ['app-steps', 'failed-tests']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${part}.js`, import.meta.url), 'utf8'), { window: { DASH_APP: app }, DASH_PUSH_ANYWAY });
  }
  const errLine = '✖ renders (0.7ms): TypeError [Error]: board.querySelectorAll is not a function (at ui.test.mjs:2: board.querySelectorAll())';
  const bareLine = '✖ unprefixed (0.4ms): TypeError [Error]: bad input (at x.test.mjs:5: run())';
  const got = app.tests.groups({
    cases: ['ui.test.mjs: renders', 'unprefixed'],
    alone: [],
    files: { failed: ['ui.test.mjs', 'bare.sh'] },
    fileAreas: { 'ui.test.mjs': 'Board', 'bare.sh': 'Engine' },
    reasons: [
      `failed: ui.test.mjs: ${errLine}`,
      'failed: bare.sh (at bare.sh:12: exit 1)',
      `failed: ${bareLine}`,
    ],
  });
  assert.deepEqual(Array.from(got.failed, (r) => [r.file, r.area, r.tests[0].why, r.tests[0].output]), [
    ['ui.test.mjs', 'Board', 'board.querySelectorAll is not a function', errLine],
    ['bare.sh', 'Engine', 'Line 12: exit 1', 'bare.sh (at bare.sh:12: exit 1)'],
  ]);
  // A case with no file path keeps its error via reasons and stepOf does not repeat it under step 2.
  const noPaths = app.tests.groups({ cases: ['unprefixed'], alone: [], reasons: [`failed: ${bareLine}`] });
  assert.equal(noPaths.failed[0].tests[0].why, 'bad input');
  assert.equal(g.mod.rules.stepOf(`failed: ${bareLine}`, { step: 'release' }, noPaths.failed), null);
});

// Bug it catches (F1 follow-up / E1 of #4508): when Release runs its own suite via the Board pool (.conveyor/test-full.sh:461),
// the progress mark records only the file path (slashes replaced by colons, or the bare root filename) and alone is empty,
// while relsuite() saves every failed case line in reasons and stepOf() suppresses them for the file row.
// failed-tests.js previously dropped the error (returning "Failed with no message") or kept only the first failed case.
test('Failed tests: keeps every saved Node error when Release pool progress marks record only the file path', () => {
  const app = { core: (init) => init({ bind: () => {} }), part: (_, make) => { app.tests = make(); } };
  for (const part of ['app-steps', 'failed-tests']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${part}.js`, import.meta.url), 'utf8'), { window: { DASH_APP: app }, DASH_PUSH_ANYWAY });
  }
  const nestedFile = '.claude/scripts/__tests__/dashboard-logic.board-select.test.mjs';
  const nestedCases = [
    ['selDrawn: a selected pin the filter hides stays selected', '0.7ms', 'board.querySelectorAll is not a function'],
    ['run: a batch that ends on another project names the project it went to, and links there', '0.5ms', 'missing link'],
    ['run: a refusal whose line another project kept is not given that line as its reason', '0.4ms', 'wrong reason'],
    ['run and bar: a running batch in one project does not block selection actions in another project', '0.3ms', 'button disabled'],
  ];
  const nestedLines = nestedCases.map(([n, ms, err]) => `✖ ${n} (${ms}): TypeError [Error]: ${err} (at ${nestedFile}:2: check())`);
  const rootFile = 'root.test.mjs';
  const rootLine = '✖ clicks (0.4ms): TypeError [Error]: bad click (at root.test.mjs:5: click())';
  const reasons = [...nestedLines.map((l) => `failed: ${nestedFile}: ${l}`), `failed: ${rootFile}: ${rootLine}`];
  const got = app.tests.groups({
    cases: ['.claude:scripts:__tests__:dashboard-logic.board-select.test.mjs', rootFile],
    alone: [],
    files: { failed: [nestedFile, rootFile] },
    fileAreas: { [nestedFile]: 'Board', [rootFile]: 'Board' },
    reasons,
  });
  assert.deepEqual(Array.from(got.failed, (r) => [r.file, Array.from(r.tests, (t) => [t.name, t.why, t.output])]), [
    [rootFile, [['clicks', 'bad click', rootLine]]],
    [nestedFile, nestedCases.map(([n, , err], i) => [n, err, nestedLines[i]])],
  ]);
  for (const r of reasons) {
    assert.equal(g.mod.rules.stepOf(r, { step: 'release' }, got.failed), null, r);
  }
});

test('fileResult: a suite chip must count a file with two failed cases once and never invent a total', () => {
  const run = { files: { done: 3, of: 4 }, cases: ['a.js: one', 'a.js: two', 'b.js: three'] };
  const plain = g.mod.rules.fileResult(run);
  assert.equal(plain.label, '3/4 · 2 failed');
  assert.equal(plain.passed, 1);
  assert.equal(plain.flaky, 0);
  // Single source of truth for passed/flaky counts shared by summary text and suite bar (E7).
  const withFlaky = g.mod.rules.fileResult({ files: { done: 10, of: 10 } }, ['a.js'], 2);
  assert.equal(withFlaky.passed, 7);
  assert.equal(withFlaky.flaky, 2);
  const over = g.mod.rules.fileResult({ files: { done: 2, of: 2 } }, ['a.js'], 2);
  assert.equal(over.passed, 1);
  assert.equal(over.flaky, 0);
  delete run.files.of;
  assert.equal(g.mod.rules.fileResult(run).label, '');
});
const HEAD = 'b'.repeat(40), T = '2026-12-01T10:00:00Z';
const M = { tag: 'v1.2.0', next: '1.3.0', head: HEAD, written: ['1.3.0'], drafts: [] };
const GREEN = { kind: 'full test', ended: T, state: 'passed', sha: HEAD };
const rel = (o) => ({ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: null, state: 'running', sha: null, machine: null, ...o });
const said = (run, m = M) => { const s = stateOf(true, run, '1.3.0', m, null); return { chip: s.chip[0], suite: s.suite, doing: s.doing && s.doing.said }; };

// Bug it catches (L255, L638): once relcov() took the coverage mark out, the ended record read as closed while
// release-prep still held the release lock to give back the box; a green full test on the head then enabled Release,
// which release-run refused. The snapshot's closing (release() in conveyor/pylib/snapshot/release.py) makes it wait.
test('waitsOf: Release waits while the ended run still holds the release lock, even with a green full test', () => {
  const run = rel({ ended: T, state: 'refused', sha: HEAD, closing: true });
  const s = stateOf(true, run, '1.3.0', M, GREEN);
  assert.equal(s.going, false);
  assert.equal(waitsOf('1.3.0', M, s, run, true, GREEN), 'the run of 1.3.0 still ends');
  const free = rel({ ended: T, state: 'refused', sha: HEAD });
  assert.equal(waitsOf('1.3.0', M, stateOf(true, free, '1.3.0', M, GREEN), free, true, GREEN), '', 'Release waits once the lock is free');
});

// Bug it catches (L234): an open release before its suite (fetch and checks, or a suite it kept from release-prep)
// said "Suite running", and a release-prep of a version with notes said that it drafts them.
test('stateOf: an open run that runs no suite yet says what it does, not "Suite running" or a draft it does not write', () => {
  assert.deepEqual(said(rel({ step: 'release' })), { chip: 'Release under way', suite: false, doing: 'checks main and makes the release' });
  assert.deepEqual(said(rel({ step: 'release', sha: HEAD, machine: { kind: 'local' }, suiteResult: 'passed' })),
    { chip: 'Release under way', suite: false, doing: 'checks main and makes the release' });
  assert.deepEqual(said(rel({})), { chip: 'Checking main', suite: false, doing: 'checks main before the suite' });
  assert.deepEqual(said(rel({}), { ...M, written: [] }), { chip: 'Drafting notes', suite: false, doing: 'drafts the notes' });
  assert.deepEqual(said(rel({ step: 'release', sha: HEAD })), { chip: 'Release under way', suite: false, doing: 'checks main and makes the release' });
});

// Bug it catches (R53): a run that waits on its notes card said "Notes card under way", though the record cannot say
// that the card moves: a blocked card is still open there.
test('stateOf: a run that waits on its notes card says it waits, not that the card is under way', () => {
  const run = rel({ ended: T, state: 'waiting', notes: { card: 'c1-1' } });
  assert.equal(stateOf(false, run, '1.3.0', { ...M, written: [] }, null).chip[0], 'Waits on its notes card');
});

// Bug it catches (R51): a devbox Start or a Set up of 0 whole seconds said "reused" or "not needed", which the record
// cannot tell (it keeps whole seconds and no reuse mark).
test('stepMore: a done step of 0 s shows its time, not reused or not needed', () => {
  const dur = (t) => `${t} s`;
  assert.equal(stepMore({ kind: 'devbox' }, 'done', 0, dur), '0 s');
  assert.equal(stepMore({ kind: 'ssh' }, 'done', 0, dur), '0 s');
});

// Bug it catches (R52): the devbox line said "leased <time>", but the time is the run's start, not the lease's.
test('machineSaid: the time on a devbox line is the run\'s start, said as started', () => {
  const at = machineSaid(rel({ sha: HEAD, machine: { kind: 'devbox', name: 'Namespace Devbox S', lease: 'l-1', step: 'run' } }), false).at;
  assert.equal(`${at.word} ${at.time}`, `started ${T}`);
});

// Bug it catches: Release without tests stayed on while an ended run still held the release lock as it gave back its
// box (closing), so a press sent a skip that release-run refused.
test('skipOf: Release without tests waits while the ended run still holds the release lock', () => {
  const { skipOf } = g.DASH_RELEASE_SKIP;
  assert.equal(skipOf(rel({ ended: T, state: 'passed', sha: HEAD, closing: true }), '', 'v1.2.0').why, 'waits for the run of 1.3.0 to end');
  assert.equal(skipOf(rel({ ended: T, state: 'passed', sha: HEAD }), '', 'v1.2.0').why, '', 'offered once the lock is free');
});

// Bug it catches: Release anyway showed over a failed prep on main's head while that ended run still held the release
// lock (closing: hostfinish() in release-prep.sh), so its click sent a release that the held lock refused.
test('anywayOf: Release anyway waits while the failed run still holds the release lock', () => {
  const { anywayOf } = g.mod.rules, of = (o) => { const run = rel({ ended: T, state: 'failed', sha: HEAD, ...o }); return anywayOf(stateOf(true, run, '1.3.0', M, null), HEAD, true, '1.3.0'); };
  assert.equal(of({ closing: true }), false, 'failed prep on the head, closing: true: no Release anyway');
  assert.equal(of({}), true, 'shown once the lock is free');
});

// Bug it catches: the Board's version took any number of digits a part, so after 1.16.0 was released Release without
// tests was enabled for 1.1700000.0, which the Board's server (VERSION, at most six digits a part) refused.
test('skipOf: a typed version with a part of seven digits is not offered for a press', () => {
  const { skipOf } = g.DASH_RELEASE_SKIP, done = { state: 'released', version: '1.16.0' };
  assert.equal(skipOf(done, '1.1700000.0', 'v1.16.0').why, 'needs a version such as 1.2.0');
  assert.equal(skipOf(done, '1.170000.0', 'v1.16.0').why, '', 'six digits a part, as the server takes it, is offered');
});

// Bug it catches (self-heals h846775817f61): if notAbove() uses VERSION (at most six digits a part) instead of
// RELEASED, a CLI-created tag with a seven-digit part (v1.1700000.0) fails to match and skipOf() enables Release
// without tests for 1.17.0, while Pulse treats a released draft as not released.
test('notAbove and skipOf: a CLI release tag with a seven-digit part still blocks lower or equal versions', () => {
  const { skipOf, notAbove } = g.DASH_RELEASE_SKIP, done = { state: 'released', version: '1.16.0' };
  assert.equal(notAbove('1.17.0', 'v1.1700000.0'), true, '1.17.0 is not above v1.1700000.0');
  assert.equal(notAbove('1.1700000.0', 'v1.1700000.0'), true, 'equal seven-digit version is not above tag');
  assert.equal(notAbove('2.0.0', 'v1.1700000.0'), false, 'higher major version is above tag');
  assert.equal(skipOf(done, '1.17.0', 'v1.1700000.0'), null, 'lower version than seven-digit tag is not offered');
  assert.equal(skipOf(done, '2.0.0', 'v1.1700000.0').why, '', 'higher version than seven-digit tag is offered');
});

// Bug it catches: remote CI refusal messages mentioning "suite" or "moved" on release were misrouted to Step 2
// instead of Step 3, while pre-suite release-prep refusals must stay on Step 2.
test('stepOf: routes pre-suite remote CI refusals to Step 2 and release remote CI refusals to Step 3', () => {
  const { stepOf } = g.mod.rules;
  assert.equal(stepOf('refused before the suite; remote CI is red: ci-gate failed (https://github.com/example/app/actions/runs/1)', { step: 'release-prep' }, []), 1);
  assert.equal(stepOf('refused before the suite; remote CI on a3f9c2100000 is pending: ci-gate running (https://github.com/example/app/actions/runs/2); pause picks, wait for checks to pass, and run release again (the passed suite is reused when the head has not moved)', { step: 'release-prep' }, []), 1);
  assert.equal(stepOf('remote CI on a3f9c2100000 is pending: ci-gate running (https://github.com/example/app/actions/runs/2); pause picks, wait for checks to pass, and run release again (the passed suite is reused when the head has not moved)', { step: 'release' }, []), 2);
});
