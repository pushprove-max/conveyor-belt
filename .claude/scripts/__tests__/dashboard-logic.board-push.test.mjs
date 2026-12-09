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
// The Board's shared text parts (parts/app-text.js, DASH_APP.text), whose rerunSaid lastHead reads, with a plain-data app.
const app = { h: () => ({}), bind: (f) => f(), findingText: {}, num: (v) => typeof v === 'number', tagged: (s, lead, text) => text(s) };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { core: (fn) => { ctx.window.DASH_APP.text = fn(app).findingText; } }, sessionStorage: { getItem: () => null, setItem() {} } } });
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

// Bug it catches: a full test record saved by an older engine, its flaky case passed when the failed cases ran again
// together (together: true) or alone 3 times (runs), was said to have passed its one rerun, which it never ran.
test('lastHead and rerunSaid: a flaky case says how its record ran it again, an older one too', () => {
  const T = ctx.window.DASH_APP.text, now = { case: 'a', runs: ['passed'], verdict: 'flaky' };
  const together = { case: 'b', runs: ['passed'], together: true, verdict: 'flaky' }, alone = { case: 'c', runs: ['passed', 'passed', 'passed'], verdict: 'flaky' };
  assert.deepEqual([now, together, alone, { case: 'd' }].map(T.rerunSaid),
    ['passed its one rerun', 'passed when the failed cases ran again together', 'passed alone 3 of 3 times', 'passed its one rerun']);
  assert.equal(lastHead({ kind: 'run', state: 'flaky' }, 'abc1234def', [now], 'pushed'), 'Flaky on abc1234def: 1 case failed in the run and passed their one rerun; pushed');
  assert.equal(lastHead({ kind: 'run', state: 'flaky' }, 'abc1234def', [now, together], 'pushed'), 'Flaky on abc1234def: 2 cases failed in the run and passed when run again; pushed');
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

// Bug it catches (#3062 follow-up F1): the engine before fullTest.last's started wrote a record with no started key,
// and the Board tied no record to its own run (its cut reason and failed-cases fold lost). Such a record is the run's
// when it is on the run's commit and ended within the run's span; one that ended before the run started is not.
test('newestRun: an action record with no started key is the run\'s own when it ended within the run on its commit', () => {
  const run = { kind: 'full test', sha: 'aaa', started: at(9), time: at(11), state: 'failed', red: [] };
  const old = act();
  delete old.started;
  assert.equal(newestRun({ last: old, runs: [run] }, null).last, old);
  assert.equal(newestRun({ last: { ...old, time: at(8) }, runs: [run] }, null).last, null, 'ended before the run started');
  assert.equal(newestRun({ last: { ...old, sha: 'bbb' }, runs: [run] }, null).last, null, 'another commit');
});

// Bug it catches (#3062 follow-up F5): in All projects, a project whose only thing to check was a release suite under
// way or red was left out (pushBusy), as another project had landed commits to push. One with nothing is still left out.
test('pushScope: a project with only a running or red release suite keeps its controls', () => {
  const { pushScope } = parts['board-push']({ S: {}, num });
  const scope = (b) => {
    const whole = { repo: 'a', repos: ['a', 'b'], unpushed: [{ issue: 7 }], others: { b: { repo: 'b', ...b } } };
    return Array.from(pushScope(whole, whole, null).recs, (d) => d.repo);
  };
  assert.deepEqual(scope({ releaseRun: { kind: 'release', state: 'running', ended: null } }), ['a', 'b'], 'a release suite under way');
  assert.deepEqual(scope({ fullTest: { runs: [{ kind: 'release', sha: 'ccc', state: 'failed' }] } }), ['a', 'b'], 'a red release suite');
  assert.deepEqual(scope({}), ['a'], 'nothing to push or check');
});

// Bug it catches: a part landed on an earlier day whose pull request is not merged yet (75) is in the snapshot's done
// count (open.umbrellas built), but Landed today no longer lists it and its Held row has no notPushed reason: the
// parent's row labelled it waiting. It is landed, linked to its card in Held; a part done does not count (76) stays
// waiting. issues and notPushed: panels/board.js's, which partState reads.
test('partState: a part the snapshot counts done is landed after its landing day', () => {
  const issues = (l) => (Array.isArray(l) ? l : []);
  const notPushed = (x) => issues(x && x.reasons).some((r) => r && r.kind === 'card' && r.notPushed === true);
  const { partState } = parts['board-push']({ S: { d: { open: {} } }, num, issues, notPushed, STEP: {} });
  const held = (n) => ({ issue: n, title: `t${n}`, reasons: [{ kind: 'card', step: 'landed' }] });
  const raw = { held: [held(75), held(76)] };
  assert.deepEqual({ ...partState('#75', [], raw, ['#75']) }, { state: 'landed', card: held(75), col: 'held', title: 't75' });
  assert.equal(partState('#76', [], raw, ['#75']).state, 'waiting');
});

// Bug it catches: S.merged held one pull request for all projects, so an ok Merge in project b ended the hold of
// project a's merged #1994, and a's Merge row came back while a's data still named #1994. A snapshot of b that no
// longer lists b's pull request ends b's hold only.
test('mergeHold, mergeHeld and mergeFree: a Merge in a second project keeps the first project\'s hold', () => {
  const { mergeHold, mergeHeld, mergeFree } = parts['board-push']({ S: {}, num });
  const held = new Map();
  mergeHold(held, 'a', 1994, 100);
  mergeHold(held, 'b', 7, 200);
  assert.equal(mergeHeld(held, 'a', 1994), true, 'a\'s hold stays after b\'s Merge');
  assert.equal(mergeHeld(held, 'a', 7), false, 'a hold names its own pull request');
  mergeFree(held, 'a', { number: 1994 }, 300);
  assert.equal(mergeHeld(held, 'a', 1994), true, 'a snapshot that still lists the pull request keeps its hold');
  mergeFree(held, 'b', null, 150);
  assert.equal(mergeHeld(held, 'b', 7), true, 'a snapshot begun before the answer keeps the hold');
  mergeFree(held, 'b', null, 250);
  assert.deepEqual([mergeHeld(held, 'b', 7), mergeHeld(held, 'a', 1994)], [false, true], 'b\'s snapshot ends b\'s hold only');
});

// Bug it catches: Health's Push landed and Push now stayed on during a live push, as the rule of a push in progress
// was read for the Board's own pair only (pushPair's at). The rule, as both pairs read it now.
test('pushBlocked: a live push stops both buttons; a stale one and no push do not', () => {
  const { pushBlocked } = parts['board-push']({ S: {}, num });
  const un = [{ issue: 7 }];
  assert.equal(pushBlocked(un, { sha: 'abc', stale: false }), 'a push is under way for this project');
  assert.equal(pushBlocked(un, { sha: 'abc', stale: true }), null);
  assert.equal(pushBlocked(un, null), null);
  assert.equal(pushBlocked([], { stale: false }), 'nothing that landed waits for a push');
  assert.equal(pushBlocked(null, null), 'the Board does not know which landed cards wait for a push');
});
