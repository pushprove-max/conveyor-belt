// SPDX-License-Identifier: Apache-2.0
// The Push & Checks part's head line of the last full test run (parts/board-push.js lastHead), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/board-push.js', import.meta.url), 'utf8');
const parts = {};
const ctx = { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } };
vm.runInNewContext(src, ctx);
// num: panels/board.js's, which partsDone reads.
const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const { lastHead, newestRun, partsDone } = parts['board-push']({ S: {}, num });

// Bug it catches (#3111): the Board's parent row said "3 of 9 done" for a parent of 9 parts, 3 closed, 5 landed and
// still open, 1 in work. It draws the snapshot's open.umbrellas counts (the entry /units reads in
// hooks/units-needs-paths.test.mjs), with the parts landed and not closed named; an older snapshot keeps the plain line.
test('partsDone: the snapshot\'s done of all, and how many done parts are not closed yet', () => {
  const refs = ['#3075', '#3076', '#3077', '#3078', '#3079', '#3080', '#3081', '#3082', '#3083'], closed = ['#3078', '#3079', '#3080'];
  assert.deepEqual({ ...partsDone({ done: 8, all: 9, notClosed: 5 }, refs, closed) }, { done: 8, all: 9, text: '8 of 9 done, 5 not closed yet' });
  assert.deepEqual({ ...partsDone({ done: 3, all: 9 }, refs, closed) }, { done: 3, all: 9, text: '3 of 9 done' });
});

// Bug it catches: a pass its time limit stopped (state cut, fulltest.sh) fell through to "Did not run", though its
// reason says 2 of 5 cases ran.
test('lastHead: a cut run says it was cut short, with how many cases ran', () => {
  const reason = 'stopped at its time limit, 600 s, after 2 of 5 cases; 3 not run';
  const got = lastHead({ kind: 'run', state: 'cut', reason }, 'abc1234def', [], '');
  assert.equal(got, `Cut short on abc1234def: ${reason}, and Conveyor pushed nothing`);
  assert.equal(lastHead({ kind: 'run', state: 'error', reason: 'no worktree' }, 'abc1234def', [], ''), 'Did not run on abc1234def: no worktree');
});

// newestRun (the FULL TEST SUITE line's choice, #3062 review E6), with plain data. The view cases are in
// dashboard-view.board-push-runs.test.mjs and dashboard-view.board-push-newest.test.mjs.
const at = (h) => new Date(Date.UTC(2026, 11, 7, h)).toISOString();
const act = (o) => ({ time: at(10), kind: 'run', sha: 'aaa', state: 'failed', started: at(9), ...o });
// Bug it catches: the choice ran past runs[0], or tied the action's record to the run by commit alone (a later Push
// landed on that commit, with no start, took the run's place).
test('newestRun: runs[0] is the run; the action record is kept only for the run it names by start and commit', () => {
  const run = { kind: 'full test', sha: 'aaa', started: at(9), state: 'failed', red: [] }, older = { kind: 'release', sha: 'bbb', state: 'passed' };
  assert.equal(newestRun({ last: act(), runs: [run, older] }, null).run, run);
  assert.equal(newestRun({ last: act(), runs: [run] }, null).last.started, at(9));
  assert.equal(newestRun({ last: act({ started: null }), runs: [run] }, null).last, null);
  assert.equal(newestRun({ last: act(), runs: [{ ...run, kind: 'release' }] }, null).last, null);
});
// Bug it catches (E2): with no runs, a release's end put a release cut on an older release-prep pass ahead of a
// newer action run; its suite's start (since) orders it. A release-prep that started after the action's end is newer.
test('newestRun: with no runs, the release record is ordered by its start, not the cut', () => {
  const cut = { kind: 'release', step: 'release', version: '1.0.0', sha: 'ccc', suiteResult: 'passed', since: at(8), ended: at(12) };
  assert.equal(JSON.stringify(newestRun({ last: act(), runs: [] }, cut)), JSON.stringify({ run: null, last: act() }));
  const prep = { ...cut, step: 'release-prep', since: at(11), suiteResult: 'failed', files: { failed: ['x.test.sh'] } };
  const got = newestRun({ last: act() }, prep).run;
  assert.deepEqual([got.kind, got.version, got.time, got.state, got.red], ['release', '1.0.0', at(12), 'failed', ['x.test.sh']]);
  assert.equal(JSON.stringify(newestRun(null, null)), '{"run":null,"last":null}');
});
// Bug it catches (E1): a line's own red files gave way to the release record, which a later release writes over.
test('newestRun: a line with red keeps it; one without takes the files of the same release run only', () => {
  const rel = { kind: 'release', version: '1.0.0', sha: 'ccc', files: { failed: ['old.test.sh'] } };
  assert.deepEqual(newestRun({ runs: [{ kind: 'release', version: '1.0.0', sha: 'ccc', red: ['own.test.sh'] }] }, rel).run.red, ['own.test.sh']);
  assert.deepEqual(newestRun({ runs: [{ kind: 'release', version: '1.0.0', sha: 'ccc' }] }, rel).run.red, ['old.test.sh']);
  assert.equal(newestRun({ runs: [{ kind: 'release', version: '0.9.0', sha: 'ddd' }] }, rel).run.red, undefined);
});
