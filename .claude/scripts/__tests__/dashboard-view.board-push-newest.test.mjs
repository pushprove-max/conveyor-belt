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

// Bug (#3062 follow-up F1): the engine before fullTest.last's started (5165ccc5c) wrote the run's line but a record with
// no started key, so the Board tied no record to its own run: a cut run showed "stopped" with no reason, and a red one
// lost its failed-cases fold.
test('Push & Checks: an action record with no started key, from the engine before it, stays under its own run', () => {
  const reason = 'stopped at its time limit, 600 s, after 2 of 5 cases; 3 not run', end = iso(T0 - H - 2000);
  const cut = show({ last: actionLast({ time: end, sha: NEW, state: 'cut', reason, cases: [], unconfirmed: [] }), runs: [line({ state: 'stopped', done: 2, failed: 0 })] });
  assert.match(said(cut), new RegExp(`^cut Cut short on ${NEW}: ${reason}`), said(cut));
  const red = show({ last: actionLast({ time: end, sha: NEW }), runs: [line()] });
  assert.ok(red.querySelector('.board-push-fold'), 'the failed-cases fold of its own record');
  // A record that ended before the run started is another run's.
  const other = show({ last: actionLast({ time: iso(T0 - 3 * H), sha: NEW }), runs: [line()] });
  assert.equal(other.querySelector('.board-push-fold'), null, 'the fold of a record of an earlier run');
});

// The Push & Checks panel with landed commits to push in sample, its fullTest from fullTest, and b's record (others),
// with nothing to push, changed by fix: both projects on the host, All projects shown.
const LANDED = [{ issue: 7, card: 'c5-7', name: '#7', since: iso(T0 - 5 * H) }];
const two = (fullTest, fix) => {
  const d = full(), b = d.panels.board.data, o = JSON.parse(JSON.stringify(b));
  b.unpushed = LANDED; b.fullTest = { command: true, why: null, running: null, last: null, ...fullTest };
  o.repo = 'b'; o.unpushed = []; o.fullTest = { command: true, why: null, running: null, last: null }; o.releaseRun = null; delete o.repos; delete o.others;
  fix(o);
  b.repos = ['sample', 'b']; b.others = { b: o }; d.panels.machine.data.repos = ['sample', 'b'];
  const w = v2({ query: '?tab=overview&view=push' });
  deliver(w, d);
  return shown(w, 'board-push');
};
const redRelease = (o) => { o.fullTest.runs = [line({ kind: 'release', version: '1.36.0', sha: RED, red: ['a.test.sh'] })]; };
const anywayIn = (el) => Array.from(el.querySelectorAll('button')).find((x) => x.textContent === 'Push anyway') || null;

// Bug (#3062 follow-up F2): a release suite newer than the action's failed run drew no Push anyway, though the engine
// still pushes over that failed run: release-prep passed after it, with landed commits waiting.
test('Push & Checks: a release suite newer than the failed action run keeps Push anyway', () => {
  const runs = [line({ kind: 'release', version: '1.36.0', state: 'passed', failed: 0 })];
  const ctl = two({ last: actionLast(), runs }, () => {}).querySelector('section[data-repo="sample"] [data-push="full-test"] .board-push-last');
  assert.match(said(ctl), /by release 1\.36\.0/, said(ctl));
  const b = anywayIn(ctl);
  assert.ok(b, `Push anyway under the release line: ${flat(ctl)}`);
  assert.equal(b.dataset.run, '0123456789ab', 'it pushes over the action run');
  assert.equal(anywayIn(show({ last: actionLast(), runs })), null, 'no Push anyway with nothing landed to push');
});

// Bug (#3062 follow-up F3): the Release link kept the steered project (no ?repo=), so under another project's red
// release suite in All projects it opened the Release panel of the steered one.
test('Push & Checks: the Release link under another project red release suite opens that project', () => {
  const a = two({}, redRelease).querySelector('section[data-repo="b"] a[data-figure="release-link"]');
  assert.ok(a, 'the link under b');
  assert.deepEqual(['view', 'repo'].map((k) => new URL(a.href).searchParams.get(k)), ['release', 'b'], a.href);
});

// Bug (#3062 follow-up F5): in All projects, a project whose only thing to check was a release suite under way or red
// had no controls, as another project had landed commits to push.
test('Push & Checks: a project with only a running or red release suite keeps its controls', () => {
  assert.ok(two({}, redRelease).querySelector('section[data-repo="b"]'), 'the project with a red release suite');
  const running = two({}, (o) => { o.releaseRun = { kind: 'release', version: '1.37.0', sha: RED, state: 'running', ended: null, suiteStarted: iso(T0 - 600000) }; });
  assert.ok(running.querySelector('section[data-repo="b"] [data-figure="release-running"]'), 'the project with a release suite under way');
  assert.equal(two({}, () => {}).querySelector('section[data-repo="b"]'), null, 'a project with nothing to push or check is still left out');
});
