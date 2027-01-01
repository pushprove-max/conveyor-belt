// SPDX-License-Identifier: Apache-2.0
// The Push & Checks part's head line of the last full test run (parts/board-push.js lastHead), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/board-push.js', import.meta.url), 'utf8');
const parts = {};
// parse: app.js's (DASH_APP.parse and ctx.parse: a time as ms, null for none), which newestRun orders by.
const parse = (t) => { const v = typeof t === 'string' ? Date.parse(t) : NaN; return Number.isNaN(v) ? null : v; };
const dash = {
  core: (init) => init({ bind: () => {} }),
  part: (name, fn) => { parts[name] = fn; },
  use: (name) => parts[name]?.(),
  parse,
};
const ctx = { window: { DASH_APP: dash } };
vm.runInNewContext(src, ctx);
// The Board's shared text parts (parts/app-text.js, DASH_APP.text), whose rerunSaid lastHead reads, with a plain-data app.
const app = { h: () => ({}), bind: (f) => f(), findingText: {}, num: (v) => typeof v === 'number', tagged: (s, lead, text) => text(s) };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { core: (fn) => { ctx.window.DASH_APP.text = fn(app).findingText; } }, sessionStorage: { getItem: () => null, setItem() {} } } });
for (const file of ['parts/app-steps.js', 'parts/push-anyway.js', 'parts/failed-tests.js']) {
  vm.runInNewContext(readFileSync(new URL(`../../dashboard/${file}`, import.meta.url), 'utf8'), ctx);
}
const failedTests = parts['failed-tests']();
dash.use = (name) => (name === 'failed-tests' ? failedTests : undefined);
// num: panels/board.js's, which partsDone reads.
const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const { lastHead, newestRun, partsDone, suiteSummary } = parts['board-push']({ S: { ctx: { parse, dur: (s) => `duration(${s})` } }, num });

test('Last full test run never attributes old failures or reused files to a newer release', () => {
  const last = { state: 'failed', kind: 'run', cases: [{ case: 'a', verdict: 'fix' }, { case: 'b', verdict: 'flaky' }, { case: 'c', verdict: 'fix' }],
    reused: { ran: ['unit'], kept: 12 }, yieldSec: 18 };
  const summary = (f) => {
    const [label, tone, sub] = suiteSummary(f, null, newestRun(f, null));
    return [label, tone, Array.isArray(sub) ? sub.join('') : sub];
  };
  assert.deepEqual(summary({ last }), ['2 tests fail', 'bad', 'Reran 1 file, reused 12 · Waited duration(18)']);
  const runs = [{ kind: 'release', state: 'passed', sha: 'abc1234' }];
  assert.deepEqual(summary({ last, runs }), ['Passed', 'ok', 'abc1234']);
  assert.deepEqual(summary({ last, runs, running: { sha: '123abcd' } }), ['Running', 'info', '123abcd']);
  // Bug it catches: a 10-case full run with no counts in its record printed 0 failed or dropped the flaky split.
  const ten = { state: 'failed', kind: 'run', behind: 59, cases: [
    ...Array.from({ length: 6 }, (_, i) => ({ case: `f${i}.test.ts: fail ${i}`, verdict: 'unconfirmed' })),
    ...Array.from({ length: 4 }, (_, i) => ({ case: `w${i}.test.ts: flaky ${i}`, verdict: 'flaky' })),
  ] };
  assert.deepEqual(summary({ last: ten }), ['6 tests fail', 'bad', '59 commits behind main']);
  // Bug it catches (F1 / E5): suite-runs.jsonl stores failed case counts in `failed` and failed file names in `red`.
  // When `red` is empty or absent (e.g., two failed TAP cases in one file without `-- FAIL` markers), the tile must not
  // label `failed` as a file count.
  assert.deepEqual(summary({ runs: [{ kind: 'release', state: 'failed', failed: 12, sha: 'def5678' }] }),
    ['12 failed', 'bad', 'def5678']);
  assert.deepEqual(summary({ runs: [{ kind: 'release', state: 'failed', red: [], failed: 2, sha: 'tap1234' }] }),
    ['2 failed', 'bad', 'tap1234']);
  assert.deepEqual(summary({ runs: [{ kind: 'release', state: 'failed', red: ['a.test.sh', 'b.test.sh'], failed: 3, sha: 'red1234' }] }),
    ['2 files fail', 'bad', 'red1234']);
  // Bug it catches (#4508): a release run with 12 failed files and 1 flaky file in rel.alone showed "13 files fail"
  // because suiteSummary counted result.red (which keeps flaky files from the first pass).
  const alone13 = [
    ...Array.from({ length: 12 }, (_, i) => ({ case: `f${i}.test.sh: t`, verdict: 'failed', line: 'boom' })),
    { case: 'flaky.test.sh: t', verdict: 'flaky', line: 'timed out' },
  ];
  const relRun = { kind: 'release', version: '1.67.0', sha: 'rel1234', suiteStarted: at(9), files: { failed: [...Array.from({ length: 12 }, (_, i) => `f${i}.test.sh`), 'flaky.test.sh'] }, alone: alone13 };
  const relRuns = [{ kind: 'release', version: '1.67.0', state: 'failed', started: at(9), red: relRun.files.failed, flaky: 1, sha: 'rel1234' }];
  const [relLabel] = suiteSummary({ runs: relRuns }, relRun, newestRun({ runs: relRuns }, relRun));
  assert.equal(relLabel, '12 files fail');
  // Bug it catches (self-heals hff75397e5fb8): two release-prep runs for the same version and commit paired run 1's
  // suite-runs row with run 2's rel.alone, showing the wrong run's file list and count.
  const run1 = { kind: 'release', version: '1.67.0', state: 'failed', started: at(9), red: ['run1.test.sh'], flaky: 0, redFiltered: true, sha: 'rel1234' };
  const run2 = { kind: 'release', version: '1.67.0', sha: 'rel1234', suiteStarted: at(10), alone: [
    { case: 'run2a.test.sh: t', verdict: 'failed' },
    { case: 'run2b.test.sh: t', verdict: 'failed' },
  ] };
  assert.equal(suiteSummary({ runs: [run1] }, run2, newestRun({ runs: [run1] }, run2))[0], '1 file fails');
  assert.deepEqual(Array.from(parts['board-push']({ S: { ctx: { parse, dur: (s) => `duration(${s})` } }, num }).newestRun({ runs: [{ kind: 'release', version: '1.67.0', sha: 'rel1234', started: at(9) }] }, { kind: 'release', version: '1.67.0', sha: 'rel1234', suiteStarted: at(10), files: { failed: ['run2.test.sh'] } }).run.red || []), []);
  // Bug it catches (#4508 follow-up F2): an existing unflagged suite-runs.jsonl row written before red filtering
  // kept 13 red paths for 12 failures and 1 flaky file after release-run skip cleared rel.alone. Without redFiltered
  // or rel.alone, suiteSummary must neither claim 13 files fail nor subtract case-level flaky from red.length.
  const old13 = { kind: 'release', version: '1.67.0', state: 'failed', red: relRun.files.failed, failed: 12, flaky: 1, sha: 'oldskip1' };
  assert.deepEqual(summary({ runs: [old13] }), ['Failed', 'bad', '13 files listed, 1 flaky']);
  assert.deepEqual(summary({ runs: [{ kind: 'release', state: 'failed', red: ['a.test.sh', 'b.test.sh'], flaky: 2, sha: 'noalone' }] }),
    ['Failed', 'bad', '2 files listed, 2 flaky']);
  // New rows marked redFiltered: true already exclude flaky-only files, so red.length is exact even when flaky > 0.
  assert.deepEqual(summary({ runs: [{ kind: 'release', state: 'failed', red: ['a.test.sh', 'b.test.sh'], flaky: 2, redFiltered: true, sha: 'newrow' }] }),
    ['2 files fail', 'bad', 'newrow']);
  // Bug it catches (E2): suiteSummary must count flaky cases that share a file with a repeat failure.
  assert.deepEqual(summary({ last: { state: 'flaky', kind: 'run', sha: 'mix1234', cases: [
    { file: 'mix.test.ts', case: 'mix.test.ts: fail', verdict: 'fix' },
    { file: 'mix.test.ts', case: 'mix.test.ts: flake', verdict: 'flaky' },
  ] } }), ['1 test flaky', 'warn', 'mix1234']);
});

// Bug it catches (#3111): the Board's parent row said "3 of 9 done" for a parent of 9 parts, 3 closed, 5 landed and
// still open, 1 in work. It draws the snapshot's open.umbrellas counts (the entry Pulse reads in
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
  // Bug it catches: a red run that pushed, as only files that Push anyway skipped failed, was said to have pushed nothing.
  assert.equal(lastHead({ kind: 'run', state: 'failed', push: true, pushed: { ok: true } }, 'abc1234def', [{ case: 'a' }], 'pushed abc1234def'),
    'Failed on abc1234def: 1 case failed, each flaky or in a test file that Push anyway skipped; pushed abc1234def');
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
  assert.deepEqual(scope({ releaseRun: { kind: 'release', state: 'running', ended: null, suiteStarted: at(9) } }), ['a', 'b'], 'a release suite under way');
  assert.deepEqual(scope({ fullTest: { runs: [{ kind: 'release', sha: 'ccc', state: 'failed' }] } }), ['a', 'b'], 'a red release suite');
  assert.deepEqual(scope({}), ['a'], 'nothing to push or check');
});

// Bug it catches: a part landed on an earlier day whose pull request is not merged yet (75) is in the snapshot's done
// count (open.umbrellas built), but Landed today no longer lists it and its Held row has no notPushed reason: the
// parent's row labelled it waiting. It is landed, linked to its card in Held; a part done does not count (76) stays
// waiting. issues and notPushed are stubs, not copies of panels/board.js's: no Held row here has a notPushed reason,
// and the snapshot lists no open issue.
test('partState: a part the snapshot counts done is landed after its landing day', () => {
  const { partState } = parts['board-push']({ S: { d: { open: {} } }, num, issues: () => [], notPushed: () => false, STEP: {} });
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

// Bug it catches: a push that push-stop ended counted as failed, as only ok was read; and a stop of a push whose commit
// the remote holds, or a push that never started, must not read as stopped.
test('pushResult: a stopped push is stopped, not failed, unless the remote holds its commit', () => {
  const { pushResult } = parts['board-push']({ S: {}, num });
  const stopped = { by: 'sam', why: 'not needed' };
  assert.equal(pushResult({ started: true, ok: false, stopped }), 'stopped');
  assert.equal(pushResult({ started: true, ok: true, stopped }), 'passed');
  assert.equal(pushResult({ started: false, ok: false, stopped }), 'none');
  assert.equal(pushResult({ started: true, ok: false }), 'failed');
});

// issues: panels/board.js's, which the parts read.
const list = (l) => (Array.isArray(l) ? l : []);
// parts/push-anyway.js, and the commits of n landings that wait, oldest first.
const pushAnyway = ctx.DASH_PUSH_ANYWAY;
const waits = (n) => (n === undefined ? n : Array.from({ length: n }, (_, i) => ({ sha: `landed${i}`, since: at(8) })));
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-reasons.js', import.meta.url), 'utf8'), ctx.window);
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-filters.js', import.meta.url), 'utf8'), ctx);
function statusParts(S) {
  const shared = { S, num, issues: list, ctl: () => ({ handHeld: [20, 76] }), splitHold: () => null };
  Object.assign(shared, parts['board-filters'](shared), parts['board-push'](shared));
  return shared;
}
const heldRow = (issue) => ({ issue, reasons: [{ kind: 'you' }] });

// Bug it catches: an issue released (#76, counted held by you) or held (#20, counted queued) on the Board was in no
// count until the next snapshot: counted() wanted the snapshot's count and its column both, so neither filter showed it.
test('counted: an issue moved between Held and Queue on the Board counts as the column it is in now', () => {
  const S = { count: 'queued', d: { open: { split: { queued: 1, you: 1 }, issues: [{ issue: 76, countIn: 'you' }, { issue: 20, countIn: 'queued' }, { issue: 9, countIn: 'belt' }] } } };
  const { counted } = statusParts(S);
  assert.deepEqual([counted('queue', { issue: 76 }), counted('held', { issue: 76 }), counted('queue', { issue: 20 })], [true, false, true], 'released #76 shows under queued');
  S.count = 'you';
  assert.deepEqual([counted('held', heldRow(20)), counted('queue', { issue: 20 }), counted('queue', { issue: 76 })], [true, false, false], 'held #20 shows under held by you');
  assert.equal(counted('held', { issue: 9 }), false, 'an issue counted on the belt is no hold of the owner');
});

// Bug it catches (E1, E7, E8): the only held issue released into a Queue the snapshot counts 0 queued left the Up Next
// option disabled in the Status menu and its filter line said "Showing 0 queued" until the next snapshot; the only
// queued one held with 0 held by you likewise. fillStatusPop() draws each menu row from tilesOf() (its label, count,
// disabled state, and pressed state), and countLine() says countNow().
test('tilesOf: a hold or a release on the Board moves its issue between the counts at once', () => {
  const S = { d: { open: { count: 2, split: { queued: 0, you: 1, labelOrRule: 0, belt: 1 }, issues: [{ issue: 76, countIn: 'you' }, { issue: 9, countIn: 'belt' }] } } };
  const { tilesOf, countNow } = statusParts(S);
  const tiles = (raw) => Object.fromEntries(tilesOf(raw).map((t) => [t.k, [t.n, t.active]]));
  const unchanged = { count: [2, true], parents: [0, false], new: [0, false], changed: [0, false], held: [0, false], labelOrRule: [0, false], belt: [1, true] };
  assert.deepEqual(tiles({ held: [], queue: [{ issue: 76 }, { issue: 9 }] }), { ...unchanged, queued: [1, true], you: [0, false] }, 'released #76; #9 on the belt and in Queue stays on the belt');
  assert.deepEqual(tiles({ held: [heldRow(76)], queue: [] }), { ...unchanged, queued: [0, false], you: [1, true] }, 'not moved: still held');
  S.d.open = { count: 1, split: { queued: 1, you: 0 }, issues: [{ issue: 20, countIn: 'queued' }] };
  const raw = { held: [heldRow(20), heldRow(20)], queue: null };
  assert.deepEqual([countNow('you', raw), countNow('queued', raw)], [1, 0], 'held #20 counts once, with no Queue list known');
  assert.equal(countNow('landed', { held: [], queue: [] }), undefined, 'a count the snapshot does not give stays unknown');
});

// Bug it catches: Push anyway showed beside a red run on a commit already on origin while the only landing that waited
// landed after that run started (or ended), which `full-test anyway` (fullowed, conveyor/lib/fulltest.sh) refuses
// (self-heals entry h938c6fed2b5e). Bug it catches too (E6): matching the run's commit to a landing's hid Push anyway
// beside a red run on a merge made on top of a waiting landing, which fullowed accepts, as the landing is in the merge's history.
test('runHolds: a red run can hold a waiting landing unless each one landed after the run started', () => {
  const { runHolds } = pushAnyway;
  const red = { kind: 'run', state: 'failed', sha: 'merge', started: at(9), time: at(11) };
  assert.equal(runHolds(red, [{ sha: 'bbb', since: at(10) }]), false, 'a landing while the suite ran is not in its commit');
  assert.equal(runHolds(red, [{ sha: 'bbb', since: at(12) }]), false, 'a landing after the run ended is not in its commit');
  assert.equal(runHolds(red, [{ sha: 'land', since: at(8) }]), true, 'a landing under the merge the run tested');
  assert.equal(runHolds(red, [{ sha: 'bbb', since: at(12) }, { sha: 'merge', since: at(13) }]), true, 'the run\'s own commit is one');
  assert.equal(runHolds({ ...red, started: null }, [{ sha: 'bbb', since: at(12) }]), false, 'without started, falls back to end time');
  assert.equal(runHolds({ ...red, started: null }, [{ sha: 'bbb', since: at(10) }]), true, 'without started, a landing before end time may be in it');
  assert.equal(runHolds({ ...red, started: undefined, time: undefined }, [{ sha: 'bbb', since: at(12) }]), true, 'a run with no start or end time: the engine judges');
  assert.equal(runHolds(red, []), false, 'nothing waits');
});

// Bug it catches (#3062 follow-up F10): Push anyway eligibility lived only inside anywayButton() and was checked only
// through a jsdom render. A failed action run is eligible when waiting landings can be in its commit, a full test
// command is configured; nothing landed, unknown unpushed, no command or another run state/kind refuses it.
// Bug it catches (E30): it was gone from each view once Run full test suite started after Push landed failed.
test('canAnyway: Push anyway eligibility on plain data', () => {
  const { canAnyway } = pushAnyway;
  const last = act({ id: '0123456789ab' }), land = [{ sha: 'aaa', since: at(8) }];
  const base = { command: true, running: null };
  assert.equal(canAnyway(last, base, land), true, 'eligible failed action run with waiting landings');
  assert.equal(canAnyway(last, base, []), false, 'no Push anyway with nothing landed to push');
  assert.equal(canAnyway(last, base, null), false, 'no Push anyway when unpushed is unknown');
  assert.equal(canAnyway(last, { ...base, running: { sha: 'bbb' } }, land), true, 'a run under way takes no failed push away');
  assert.equal(canAnyway({ ...last, pushed: { ok: true } }, base, land), false, 'a red run that pushed holds nothing back');
  assert.equal(canAnyway(last, { ...base, command: false }, land), false, 'no Push anyway with no full test command');
  assert.equal(canAnyway({ ...last, state: 'passed' }, base, land), false, 'only a failed run offers Push anyway');
  assert.equal(canAnyway({ ...last, kind: 'skip' }, base, land), false, 'only an action run offers Push anyway');
  assert.equal(canAnyway(null, base, land), false, 'no action run');
});

// Bugs it catches: Push anyway was not offered while a push ran its tests or looked for the cause, or was offered once
// git push had started, where it stops nothing; its second click left out the failed files, named those of an older
// failure, or did not say that the tests had no end.
test('Push anyway: offered while a push runs its tests and after one failed, and its second click says what it does', () => {
  const offer = ({ count, ...o }) => pushAnyway.offer({ unpushed: waits(count), ...o })?.ask ?? null;
  const error = { sha: 'bbb', kind: 'check', check: 'a.test.sh', failedChecks: ['a.test.sh', 'b.test.sh'] };
  const last = { sha: 'bbb', ok: false, started: true, check: 'a.test.sh' };
  const failed = 'push 2 landed commits with no tests. Failed tests: a.test.sh, b.test.sh.';
  const open = 'push 2 landed commits with no tests. The tests did not end.';
  assert.equal(offer({ count: 2, pushing: { stage: 'tests', sha: 'bbb' } }), open);
  assert.equal(offer({ count: 1, pushing: { stage: 'search', files: { failed: ['a.test.sh'] } }, last, error }),
    'push 1 landed commit with no tests. Failed tests: a.test.sh. The tests did not end.');
  assert.equal(offer({ count: 2, pushing: { stage: 'hook', stale: true } }), open, 'its process is gone');
  assert.equal(offer({ count: 2, pushing: { stage: 'hook', sha: 'bbb' } }), open, 'the pre-push hook can run the tests');
  for (const pushing of [{ stage: 'push' }, { stage: 'ended' }, { stage: 'ready', by: 'anyway' }, { unknown: 'not read' }])
    assert.equal(offer({ count: 2, pushing, last, error }), null, JSON.stringify(pushing));
  assert.equal(offer({ count: 2, last, error }), failed);
  assert.equal(offer({ count: 2, last: { ok: false, started: false, sha: null, check: null }, error }), failed, 'a push that did not start hides no failure');
  assert.equal(offer({ count: 2, last: { ...last, sha: 'ccc', check: 'c.test.sh' }, error }), 'push 2 landed commits with no tests. Failed tests: c.test.sh.');
  assert.equal(offer({ count: 2, last: { sha: 'ccc', ok: false, check: null, stopped: { by: 'x', why: 'y' } }, error }), open, 'push-stop ended it');
  assert.equal(offer({ count: 2, last: { ok: true, sha: 'aaa' } }), null, 'no push failed and none runs');
  for (const count of [0, undefined]) assert.equal(offer({ count, last, error }), null, 'nothing waits');
});

// Bugs it catches: Push anyway was not offered while the full suite of Push landed ran, or only the Board's own panel
// offered it after that suite failed; a suite that pushes nothing offered it; or a red suite was hidden by a failed push.
test('Push anyway: the full suite of Push landed is a part of its push, while it runs and after it failed', () => {
  const offer = (o) => pushAnyway.offer({ unpushed: waits(2), last: { ok: true, sha: 'aaa' }, ...o })?.ask ?? null;
  const red = act({ cases: [{ case: 'd.test.sh' }] }), full = { command: true, running: null, last: null };
  const runs = (how, counts) => ({ ...full, running: { how, sha: 'bbb', counts } });
  assert.equal(offer({ fullTest: runs('push') }), 'push 2 landed commits with no tests. The tests did not end.');
  assert.equal(offer({ fullTest: runs('push', { files: { failed: ['a.test.sh'] } }) }), 'push 2 landed commits with no tests. Failed tests: a.test.sh. The tests did not end.');
  assert.equal(offer({ fullTest: runs('run') }), null, 'Run full test suite pushes nothing');
  assert.equal(offer({ fullTest: runs('push'), pushing: { stage: 'push' } }), null, 'its push sends');
  assert.equal(offer({ fullTest: { ...full, last: red } }), 'push 2 landed commits with no tests. Failed tests: d.test.sh.');
  assert.equal(offer({ fullTest: { ...runs('run'), last: { ...red, push: true } } }), 'push 2 landed commits with no tests. Failed tests: d.test.sh.', 'Run full test suite started after it failed');
  assert.equal(offer({ fullTest: { ...full, last: red }, last: { ok: false, sha: 'bbb', check: 'a.test.sh' } }),
    'push 2 landed commits with no tests. Failed tests: a.test.sh, d.test.sh.', 'both failures stand');
  assert.equal(offer({ fullTest: { ...full, last: { ...red, started: at(7) } } }), null, 'each landing came after that suite');
});

// Bug it catches: the suite of Push landed reached its time limit, or ended in an error, so its push never started, and
// there was no Push anyway; or Run full test suite, which pushes nothing, offered it then.
test('Push anyway: a suite of Push landed that did not end is a push that failed', () => {
  const offer = (o, last = { ok: true, sha: 'aaa' }) => pushAnyway.offer({ unpushed: waits(2), last, fullTest: { command: true, running: null, last: act(o) } })?.ask ?? null;
  assert.equal(offer({ push: true, state: 'cut', cases: [{ case: 'd.test.sh' }] }), 'push 2 landed commits with no tests. Failed tests: d.test.sh. The tests did not end.');
  assert.equal(offer({ push: true, state: 'error', cases: [] }), 'push 2 landed commits with no tests. The tests did not end.');
  assert.equal(offer({ push: true, state: 'cut', cases: [] }, { ok: false, sha: 'bbb', check: 'a.test.sh' }), 'push 2 landed commits with no tests. Failed tests: a.test.sh. The tests did not end.');
  for (const state of ['cut', 'error']) assert.equal(offer({ push: false, state }), null, state);
});

// Bug it catches: the second click listed each failed case of a red suite as a failed test file, so a file with two of
// them was there twice, and it named a file whose one failed case had passed its rerun (verdict flaky).
test('Push anyway: a red suite names each failed test file once, and no file with flaky cases alone', () => {
  const cases = [{ case: 't/d.test.sh: one', verdict: 'fix' }, { case: 't/d.test.sh: two: more', verdict: 'unconfirmed' }, { case: 't/d.test.sh: three', verdict: 'flaky' },
    { case: 't/e.test.sh: one', verdict: 'flaky' }, { case: 'no file: known', verdict: 'unconfirmed' }];
  const offer = (last) => pushAnyway.offer({ unpushed: waits(2), last, fullTest: { command: true, running: null, last: act({ push: true, cases }) } })?.ask;
  const said = 'push 2 landed commits with no tests. Failed tests: t/d.test.sh, no file: known.';
  assert.equal(offer({ ok: true, sha: 'aaa' }), said, 'a case of no known file keeps its whole name');
  assert.equal(offer({ ok: false, sha: 'bbb', check: 't/d.test.sh' }), said, 'the file that the last push failed on too');
});

// Bug it catches: the file was guessed from the case's name, so two cases of a file with a space in its name were two
// failed tests, and a case of no known file (file null) whose words start like a path was cut. The records are those of
// t_fullcasefile (conveyor/tests/fulllimit.test.sh).
test('Push anyway: a red suite names the file that the engine gives each failed case', () => {
  const cases = [{ case: 'push checks.test.mjs: first', file: 'push checks.test.mjs', verdict: 'fix' }, { case: 'push checks.test.mjs: second', file: 'push checks.test.mjs', verdict: 'fix' },
    { case: 'a.js: odd', file: null, verdict: 'unconfirmed' }];
  const v = pushAnyway.offer({ unpushed: waits(2), last: { ok: true, sha: 'aaa' }, fullTest: { command: true, running: null, last: act({ push: true, cases }) } });
  assert.equal(v.ask, 'push 2 landed commits with no tests. Failed tests: push checks.test.mjs, a.js: odd.');
});

// Bug it catches: the press did not say which commit it showed, or named another one than the newest landing.
test('Push anyway: the offer names the newest landed commit, and with no commit known there is no offer', () => {
  const pushing = { stage: 'tests' };
  assert.equal(pushAnyway.offer({ unpushed: waits(3), pushing }).at, 'landed2');
  assert.equal(pushAnyway.offer({ unpushed: [{ issue: 1 }], pushing }), null);
});

// Bug it catches: Push & Checks drew a box for a project whose release was still drafting its notes (state running,
// no suiteStarted yet), with no running suite line in it.
test('pushBusy: a release counts as running once its suite started, not while it drafts', () => {
  const { pushBusy } = parts['board-push']({ S: {}, num, issues: list });
  const rel = { kind: 'release', ended: null, state: 'running', version: '1.2.0', sha: 'aaa' };
  assert.equal(pushBusy({ repo: 'a', releaseRun: rel }), false);
  assert.equal(pushBusy({ repo: 'a', releaseRun: { ...rel, suiteStarted: at(9) } }), true);
});

// Bug it catches: the Earlier runs fold (earlierRuns) listed more than the 9 runs it promises when fullTest.runs is
// longer than 10, or an item that is no record.
test('earlierOf: runs 2 to 10 of fullTest.runs', () => {
  const { earlierOf } = parts['board-push']({ S: {}, num, issues: list });
  const runs = Array.from({ length: 12 }, (_, i) => ({ sha: `s${i}` }));
  assert.deepEqual(earlierOf({ runs }).map((r) => r.sha), ['s1', 's2', 's3', 's4', 's5', 's6', 's7', 's8', 's9']);
  assert.deepEqual(earlierOf({ runs: [null, { sha: 'a' }, 'x', { sha: 'b' }] }).map((r) => r.sha), ['b']);
  assert.deepEqual([earlierOf(null).length, earlierOf({ runs: [{ sha: 'a' }] }).length], [0, 0]);
});

test('umbrellaPart: Queue includes dependency waits that must stay waiting when ready parts show queued', () => {
  const ready = { issue: 20 }, dependent = { issue: 24, waitsFor: [20] };
  const raw = { queue: [ready, dependent] };
  const { umbrellaPart } = parts['board-push']({ S: { d: {} }, issues: list, waiting: (card) => card === dependent });
  assert.equal(umbrellaPart('#20', [], raw, []).state, 'queued');
  assert.equal(umbrellaPart('#24', [], raw, []).state, 'waiting');
  assert.equal(umbrellaPart('#20', [], raw, ['#20']).state, 'landed');
});

// Bug it catches: a GitHub sub-issue whose pull request stayed unmerged overnight showed landed in the parent's row
// (partState with its built refs) but held in the parent's Held card, whose slice list asked sliceState with none.
test('sliceState: a part its parent counts built is landed on the parent\'s card too', () => {
  const notPushed = () => false, waitsOnly = () => false;
  const S = { d: { open: { issues: [{ issue: 40 }, { issue: 75 }], umbrellas: [{ issue: 40, built: ['#75'] }] } } };
  const { sliceState } = parts['board-push']({ S, num, issues: list, notPushed, waitsOnly, STEP: {} });
  const raw = { held: [{ issue: 75, title: 't75', reasons: [{ kind: 'label' }] }] };
  assert.equal(sliceState(75, raw, 40).state, 'landed');
  assert.equal(sliceState(75, raw, 41).state, 'held', 'another parent does not count it built');
});

// Bug it catches (#4582): msOf (via pushScope > pushBusy > newestRun > ownRecord/releaseLine) read S.ctx.parse, which is
// null before a draw sets S.ctx.
test('pushScope, pushBusy and newestRun work when S.ctx is null', () => {
  const { pushScope, pushBusy, newestRun } = parts['board-push']({ S: { ctx: null }, num, issues: list });
  const run = { kind: 'full test', sha: 'aaa', started: at(9), time: at(11), state: 'failed', red: [] };
  const last = act({ id: '0123456789ab', state: 'passed', sha: 'aaa', started: at(9), time: at(10) });
  const rel = { kind: 'release', step: 'release-prep', version: '1.0.0', sha: 'ccc', suiteResult: 'failed', since: at(11), ended: at(12), files: { failed: ['x.test.sh'] } };
  const bOwn = { repo: 'b', unpushed: [], fullTest: { last, runs: [run] } };
  const bRel = { repo: 'b', unpushed: [], fullTest: { last, runs: [] }, releaseRun: rel };
  const whole = (b) => ({ repo: 'a', repos: ['a', 'b'], unpushed: [{ issue: 7 }], others: { b } });
  assert.equal(newestRun(bOwn.fullTest, null).last, last);
  assert.equal(pushBusy(bOwn), false, 'ownRecord path runs without S.ctx');
  assert.equal(pushBusy(bRel), true, 'releaseLine path runs without S.ctx');
  assert.deepEqual(Array.from(pushScope(whole(bRel), whole(bRel), null).recs, (d) => d.repo), ['a', 'b']);
});

// Bug it catches (#4583): Umbrellas read only open.umbrellas (GitHub sub-issues), leaving out open issues split into
// cards (open.held[].sliceCards) and failing to resolve live step, retried card id (now), title, and held/waiting state.
test('umbrellaRows: combines GitHub parents with deduplicated split-into-cards issues and resolves each card state', () => {
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-umbrellas.js', import.meta.url), 'utf8'), ctx);
  const { umbrellaRows } = parts['board-umbrellas']();
  const { partsDone, umbrellaPart } = parts['board-push']({ S: { d: { open: {} } }, num, issues: list, notPushed: () => false, waitsOnly: () => false, waiting: () => false, STEP: { tests: 'testing' } });
  const beltState = (of) => {
    const b = of('building');
    return b ? { state: 'building', step: b.step === 'tests' ? 'testing' : b.step, card: b, col: 'building' } : null;
  };
  const sliceCards = [
    { card: 'c-1', state: 'landed', title: 'Part 1 landed earlier' },
    { card: 'c-2', now: 'c-2b', state: 'waiting', title: 'Part 2 retried' },
    { card: 'c-3', state: 'waiting' },
    { card: 'c-4', state: 'waiting' },
    { card: 'c-5', state: 'waiting' },
  ];
  const open = {
    umbrellas: [{ issue: 40, title: 'GitHub parent', parts: ['#20'], closed: [], done: 0, all: 1 }],
    held: [
      { issue: 40, title: 'Duplicate parent', sliceCards: [{ card: 'c-dup', state: 'waiting' }] },
      { issue: 4564, title: 'Split issue', sliceCards },
    ],
  };
  const raw = {
    building: [{ card: 'c-2b', issue: 0, step: 'tests', title: 'Part 2 active' }],
    needs: [{ card: 'c-3', issue: 0, title: 'Part 3 blocked' }],
    landed: [],
    queue: [{ issue: 20, title: 'Ready sub-issue' }],
  };
  const cards = [
    { card: 'c-4', title: 'Part 4 held', held: true },
    { card: 'c-5', title: 'Part 5 waiting', held: false, waitsFor: ['c-4'] },
  ];
  const rows = umbrellaRows(open, raw, cards, { num, partsDone, umbrellaPart, beltState });
  assert.deepEqual(JSON.parse(JSON.stringify(rows.map((r) => [r.kind, r.u.issue, r.text]))), [
    ['github', 40, '0 of 1 done'],
    ['cards', 4564, '1 of 5 done'],
  ]);
  assert.deepEqual(JSON.parse(JSON.stringify(rows[1].parts.map((p) => [p.ref, p.state, p.step || '', p.title]))), [
    ['c-1', 'landed', '', 'Part 1 landed earlier'],
    ['c-2b', 'building', 'testing', 'Part 2 active'],
    ['c-3', 'blocked', '', 'Part 3 blocked'],
    ['c-4', 'held', '', 'Part 4 held'],
    ['c-5', 'waiting', '', 'Part 5 waiting'],
  ]);
});

// Bug it catches (#4583 E1): a slice card that landed on an earlier day and is still waiting for or in a push appears
// in board.building with landed: true and step: 'push' (omitted from board.landed); sliceCardState() checked
// beltState(of) before landed, so it reported state: 'building' (pushing) and umbrellaRows() counted 0 done.
test('umbrellaRows: landed slice card from an earlier day in building (push) counts as landed, not building', () => {
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-umbrellas.js', import.meta.url), 'utf8'), ctx);
  const { umbrellaRows } = parts['board-umbrellas']();
  const { partsDone, umbrellaPart } = parts['board-push']({ S: { d: { open: {} } }, num, issues: list, notPushed: () => false, waitsOnly: () => false, waiting: () => false, STEP: { push: 'pushing' } });
  const beltState = (of) => {
    const b = of('building');
    return b ? { state: 'building', step: b.step === 'push' ? 'pushing' : b.step, card: b, col: 'building' } : null;
  };
  const sliceCards = [
    { card: 'c-1', state: 'landed', title: 'Part 1 landed yesterday' },
    { card: 'c-2', state: 'waiting', title: 'Part 2 landed in push' },
    { card: 'c-3', state: 'landed', title: 'Part 3 landed today' },
    { card: 'c-4', state: 'waiting', title: 'Part 4 active build' },
    { card: 'c-5', state: 'waiting', title: 'Part 5 waiting' },
  ];
  const raw = {
    building: [
      { card: 'c-1', issue: 0, step: 'push', landed: true, title: 'Part 1 in push' },
      { card: 'c-2', issue: 0, step: 'push', landed: true, title: 'Part 2 in push' },
      { card: 'c-4', issue: 0, step: 'build', landed: false, title: 'Part 4 building' },
    ],
    needs: [],
    landed: [{ card: 'c-3', issue: 0, step: 'landed', title: 'Part 3 today' }],
    queue: [],
  };
  const open = { umbrellas: [], held: [{ issue: 4564, title: 'Split issue', sliceCards }] };
  const [row] = umbrellaRows(open, raw, [], { num, partsDone, umbrellaPart, beltState });
  assert.equal(row.text, '3 of 5 done');
  assert.deepEqual(JSON.parse(JSON.stringify(row.parts.map((p) => [p.ref, p.state, p.step || '', p.col || '', p.title]))), [
    ['c-1', 'landed', '', '', 'Part 1 in push'],
    ['c-2', 'landed', '', '', 'Part 2 in push'],
    ['c-3', 'landed', '', 'landed', 'Part 3 today'],
    ['c-4', 'building', 'build', 'building', 'Part 4 building'],
    ['c-5', 'waiting', '', '', 'Part 5 waiting'],
  ]);
});

// Bug it catches: a direct-main project with red remote checks was omitted from multi-project Push & Checks.
test('pushBusy keeps a direct-main project with red remoteCi visible and ignores non-red states', () => {
  const { pushBusy } = parts['board-push']({ S: { ctx: null }, num, issues: list });
  assert.equal(pushBusy({ repo: 'a', remoteCi: { mode: 'on', state: 'red' } }), true);
  for (const remoteCi of [
    { mode: 'on', state: 'pending' },
    { mode: 'on', state: 'green' },
    { mode: 'on', state: 'unavailable' },
    { mode: 'off' },
    { mode: 'unconfigured' },
    { mode: 'unknown', state: 'unknown' },
  ]) {
    assert.equal(pushBusy({ repo: 'a', remoteCi }), false, `unexpected busy for ${JSON.stringify(remoteCi)}`);
  }
});

// Bug it catches (self-heals hd32c266764ba): caseFixes() dropped case.ids, so after an issue-free fix card was picked
// again under a new card ID, Push & Checks showed "Open" with no Open card button instead of matching the belt card.
test('failed-tests groups() and caseFixes() preserve ids so action() matches a repicked issue-free fix card', () => {
  const entry = 'c20261229T000001-belt-0', repicked = 'c20261229T000009-belt-0';
  const data = failedTests.groups({
    cases: [{ case: 'a.test.sh: t1', verdict: 'fix', issue: null, card: entry, ids: [entry, repicked] }],
  });
  assert.deepEqual(JSON.parse(JSON.stringify(data.fixes)), [{ card: entry, ids: [entry, repicked], state: 'open', files: ['a.test.sh'], fromCases: true }]);
  const beltCard = { repo: 'r', card: repicked, issue: 0, title: 'Fix a.test.sh', step: 'build', landed: false };
  const makeEl = (tag, cls, text) => ({
    tag, cls, text: text ?? '', kids: [], listeners: {},
    append(...xs) { this.kids.push(...xs); },
    addEventListener(k, fn) { this.listeners[k] = fn; },
    classList: { add() {} },
  });
  const savedPart = dash.partData, savedBelt = dash.beltCard;
  dash.partData = (name) => (name === 'belt' ? { cards: [beltCard] } : null);
  dash.beltCard = { doing: () => ['Building'], inspect() {} };
  try {
    const box = failedTests.action({
      h: makeEl,
      chip: (label) => ({ kind: 'chip', label }),
      text: { fill: (el, s) => { el.text = s; return el; } },
      since: () => '1m',
    }, { repo: 'r' }, data, 'Fixing.', null);
    const fixRow = box.kids.find((k) => k?.cls === 'failed-list')?.kids[0];
    assert.ok(fixRow, 'fix row rendered');
    assert.equal(fixRow.kids[0].label, 'Building', 'shows live belt step instead of Open');
    assert.ok(fixRow.kids.some((k) => k?.tag === 'button' && k.text === 'Open card'), 'shows Open card button');
  } finally {
    dash.partData = savedPart;
    dash.beltCard = savedBelt;
  }
});
