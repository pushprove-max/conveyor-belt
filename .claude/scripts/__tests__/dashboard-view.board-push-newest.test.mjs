// SPDX-License-Identifier: Apache-2.0
// Push & Checks' FULL TEST SUITE line (parts/board-push.js newestResult) at the edges of its sources (#3062, slice 2,
// review E1 to E4): a release's red files kept on its own line, a release cut on an older pass, a run cut at its time
// limit, and the action's record of another run on the same commit. The main cases are in
// dashboard-view.board-push-runs.test.mjs.
import assert from 'node:assert/strict';
import { deliver, cases, full, iso, T0 } from './dashboard-view.helpers.mjs';
import { v2, shown, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const H = 3600000, OLD = 'abc1234def01', NEW = '5e0152403fec', RED = '05b377c7a9c1';
// The action's failed run, as fullTest.last has it: 2 failed cases, one not confirmed, a test-slot wait.
const actionLast = (o) => ({ time: iso(T0 - 4 * H), id: '0123456789ab', kind: 'run', push: false, sha: OLD, state: 'failed', exit: 1, pushed: null,
  cases: [{ case: 't_one', verdict: 'fix', issue: 12 }, { case: 't_two', verdict: 'unconfirmed', why: 'no landed commit' }],
  unconfirmed: [{ case: 't_two' }], yieldSec: 120, ...o });
// A line of fullTest.runs: by default a run of the action on NEW that failed an hour ago.
const line = (o) => ({ time: iso(T0 - H), started: iso(T0 - 2 * H), kind: 'full test', version: null, sha: NEW, state: 'failed', done: 1043,
  failed: 2, flaky: 0, red: [], sec: 3600, mode: 'parallel', atOnce: 4, machine: 'local', ...o });
const show = (fullTest, releaseRun) => {
  const d = full();
  d.panels.board.data.fullTest = { command: true, why: null, running: null, ...fullTest };
  if (releaseRun !== undefined) d.panels.board.data.releaseRun = releaseRun;
  const w = v2({ query: '?tab=overview&view=push' });
  deliver(w, d);
  return shown(w, 'board-push').querySelector('[data-push="full-test"]').querySelector('.board-push-last');
};
const said = (box) => `${box.firstElementChild.textContent} ${box.querySelector('.board-push-head').textContent}`;

// Bug (review E1): the red files were read from release/run.json alone, which a later `release-run skip` writes over
// (another version, no files), so the newest red run lost them. Its own line's red names them.
test('Push & Checks: a release red run keeps its red files after a later release skips the suite', () => {
  const box = show({ last: actionLast(), runs: [line({ kind: 'release', version: '1.36.0', sha: RED, failed: 2, red: ['a.test.sh', 'b.test.sh'] })] },
    { kind: 'release', version: '1.36.1', sha: NEW, step: 'release', state: 'released', suiteResult: null, ended: iso(T0 - 600000) });
  const red = box.querySelector('[data-figure="release-red"]');
  assert.ok(red, 'the red files are named');
  assert.deepEqual(Array.from(red.querySelectorAll('code'), (c) => c.textContent), ['a.test.sh', 'b.test.sh']);
});

// Bug (review E2): with no fullTest.runs, the release's end put it first, but a release cut on release-prep's pass
// ends at the cut: release-prep passed (since 5 h ago), the action then failed (4 h ago), then the cut (1 h ago).
// The action's run is the newer suite.
test('Push & Checks: with no fullTest.runs, a release cut on an older pass does not hide a newer action run', () => {
  const box = show({ last: actionLast() }, { kind: 'release', version: '1.36.0', sha: NEW, step: 'release', state: 'released',
    suiteResult: 'passed', since: iso(T0 - 5 * H), ended: iso(T0 - H), done: 1043, failed: 0 });
  assert.match(said(box), new RegExp(`^failed Failed on ${OLD}: 2 cases failed`), said(box));
  assert.ok(box.querySelector('.board-push-fold'), 'the failed-cases fold of the action run');
});

// Bug (review E3): a run of the action cut at its time limit (stopped in suite-runs.jsonl, cut in its record) lost its
// cut chip and reason.
test('Push & Checks: a run cut at its time limit keeps its cut chip and reason', () => {
  const reason = 'stopped at its time limit, 600 s, after 2 of 5 cases; 3 not run', st = iso(T0 - 2 * H);
  const box = show({ last: actionLast({ time: iso(T0 - H), sha: NEW, state: 'cut', reason, cases: [], unconfirmed: [], started: st }),
    runs: [line({ state: 'stopped', done: 2, failed: 0, started: st })] });
  assert.match(said(box), new RegExp(`^cut Cut short on ${NEW}: ${reason}`), said(box));
});

// Bug (review E4): the action's record was tied to the run by its commit alone, so a Push landed that reused the pass
// on that commit (a record with no start: no test ran) gave its notes to the run before it.
test('Push & Checks: the action record of another run on the same commit is not drawn under the run', () => {
  const box = show({ last: actionLast({ sha: NEW, started: null }), runs: [line()] });
  assert.match(said(box), new RegExp(`^failed Failed on ${NEW}: 1043 done, 2 failed, by Run full test suite`), said(box));
  assert.equal(box.querySelector('.board-push-fold'), null, 'no failed-cases fold of the other record');
  assert.equal(box.querySelector('[data-figure="yield"]'), null, 'no test-slot wait of the other record');
});

// Bug it catches: the match by start dropped the parts of the run's own record (same start and commit) too.
test('Push & Checks: the newest action run draws its own failed-cases fold and wait under the line', () => {
  const st = iso(T0 - 2 * H), box = show({ last: actionLast({ sha: NEW, started: st }), runs: [line({ started: st })] });
  assert.ok(box.querySelector('.board-push-fold'), 'the failed-cases fold of its record');
  assert.ok(box.querySelector('[data-figure="yield"]'), 'its test-slot wait');
  assert.doesNotMatch(flat(box), /Release panel/, 'no Release link under the action run');
});
