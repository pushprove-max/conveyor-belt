// SPDX-License-Identifier: Apache-2.0
// Push & Checks' FULL TEST SUITE line (parts/board-push.js fullCtl) shows the newest whole-suite run of either starter
// (#3062, slice 2): the snapshot's fullTest.runs[0], a release's or Run full test suite's, with the action's parts only
// under the action's run; with no fullTest.runs, the newest of fullTest.last and the release's record.
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, cases, full, iso, T0 } from './dashboard-view.helpers.mjs';
import { v2, shown, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, OLD = 'abc1234def01', NEW = '5e0152403fec', RED = '05b377c7a9c1';
// The action's failed run of 4 days ago, as fullTest.last has it: 2 failed cases, one not confirmed, a test-slot wait.
const actionLast = () => ({ time: iso(T0 - 4 * DAY), id: '0123456789ab', kind: 'run', push: false, sha: OLD, state: 'failed', exit: 1, pushed: null,
  cases: [{ case: 't_one', verdict: 'fix', issue: 12 }, { case: 't_two', verdict: 'unconfirmed', why: 'no landed commit' }],
  unconfirmed: [{ case: 't_two' }], yieldSec: 120 });
// A line of fullTest.runs (suite-runs.jsonl): by default a release's green run that ended an hour ago.
const line = (o) => ({ time: iso(T0 - 3600000), started: iso(T0 - 7200000), kind: 'release', version: '1.36.0', sha: NEW, state: 'passed', done: 1043,
  failed: 0, flaky: 0, sec: 3600, mode: 'parallel', atOnce: 4, machine: 'local', ...o });
const show = (fullTest, releaseRun) => {
  const d = full();
  d.panels.board.data.fullTest = { command: true, why: null, running: null, ...fullTest };
  if (releaseRun !== undefined) d.panels.board.data.releaseRun = releaseRun;
  const w = v2({ query: '?tab=overview&view=push' });
  deliver(w, d);
  return shown(w, 'board-push').querySelector('[data-push="full-test"]');
};
const lastBox = (ctl) => ctl.querySelector('.board-push-last');
// The line as its chip, then its head (state words, starter and age), one space between: "passed Passed on ...".
const said = (box) => `${box.firstElementChild.textContent} ${box.querySelector('.board-push-head').textContent}`;

// Bug it catches: the line read fullTest.last alone, so a release's green run of today stayed hidden behind the
// action's red run of 4 days ago, its failed-cases fold and its notes.
test('Push & Checks: a release passed today shows over the action failed 4 days ago, with none of the older run parts', () => {
  const ctl = show({ last: actionLast(), runs: [line(), line({ kind: 'full test', version: null, sha: OLD, state: 'failed', done: 1000, failed: 2, time: iso(T0 - 4 * DAY) })] });
  const box = lastBox(ctl);
  assert.ok(box, 'the line is drawn');
  assert.match(said(box), new RegExp(`^passed Passed on ${NEW}: 1043 done, 0 failed, by release 1\\.36\\.0 1 h`), said(box));
  assert.equal(box.querySelector('.board-push-fold'), null, 'no failed-cases fold of the older run');
  assert.equal(box.querySelector('[data-figure="unconfirmed"]'), null, 'no "not confirmed" note of the older run');
  assert.equal(box.querySelector('[data-figure="yield"]'), null, 'no test-slot wait of the older run');
  assert.doesNotMatch(flat(ctl), new RegExp(OLD), 'the older commit is not named');
});

// Bug it catches: a release's red run named none of its red files, or every one of them, and gave no way to the
// Release panel, where its record is.
test('Push & Checks: a release failed with 7 red files names 5, "and 2 more", and links to the Release panel', () => {
  const files = Array.from({ length: 7 }, (_, i) => `tests/f${i + 1}.test.sh`);
  const ctl = show({ last: actionLast(), runs: [line({ sha: RED, state: 'failed', done: 1041, failed: 7 })] },
    { kind: 'release', version: '1.36.0', sha: RED, state: 'failed', suiteResult: 'failed', ended: iso(T0 - 3600000), files: { failed: files, done: 1041, of: 1048 } });
  const box = lastBox(ctl), red = box.querySelector('[data-figure="release-red"]');
  assert.match(said(box), new RegExp(`^failed Failed on ${RED}: 1041 done, 7 failed, by release 1\\.36\\.0`), said(box));
  assert.ok(red, 'the red files are named');
  assert.deepEqual(Array.from(red.querySelectorAll('code'), (c) => c.textContent), files.slice(0, 5));
  assert.match(flat(red), /, and 2 more$/, flat(red));
  const a = box.querySelector('a[data-figure="release-link"]');
  assert.ok(a, 'the link to the Release panel is drawn');
  assert.equal(a.textContent, 'Open the Release panel');
  assert.equal(new URL(a.href).searchParams.get('view'), 'release', a.href);
  assert.equal(box.querySelector('.board-push-fold'), null, 'no failed-cases fold of the action');
});

// Bug it catches: a snapshot of an engine from before fullTest.runs threw, or drew no line, where the line of
// fullTest.last was drawn before.
test('Push & Checks: a snapshot with no fullTest.runs draws the line from fullTest.last, with no error', () => {
  const ctl = show({ last: actionLast() });
  const box = lastBox(ctl);
  assert.ok(box, 'the line is drawn');
  assert.match(said(box), new RegExp(`^failed Failed on ${OLD}: 2 cases failed, and Conveyor pushed nothing 4 d`), said(box));
  assert.ok(box.querySelector('.board-push-fold'), 'the failed-cases fold of the action run');
  assert.ok(box.querySelector('[data-figure="unconfirmed"]'), 'its "not confirmed" note');
});

// Bug it catches: a release's suite under way showed nothing on the line, which only drew the action's run in progress.
test('Push & Checks: a release suite in progress is drawn as a run in progress', () => {
  const ctl = show({ last: actionLast(), runs: [line()] }, { kind: 'release', version: '1.37.0', sha: RED, state: 'running', ended: null, suiteStarted: iso(T0 - 600000) });
  const now = ctl.querySelector('[data-figure="release-running"]');
  assert.ok(now, 'the run in progress is drawn');
  assert.equal(now.className, 'board-from', 'as the action run in progress is drawn');
  assert.match(flat(now), new RegExp(`^running on ${RED} for release 1\\.37\\.0 · 10 min`), flat(now));
});

// Bug it catches: with no fullTest.runs yet, a release's suite that ended after the action's run stayed hidden.
test('Push & Checks: with no fullTest.runs, a release suite newer than fullTest.last is the line', () => {
  const ctl = show({ last: actionLast() }, { kind: 'release', version: '1.36.0', sha: NEW, state: 'released', suiteResult: 'passed', ended: iso(T0 - 3600000), done: 1043, failed: 0 });
  const box = lastBox(ctl);
  assert.match(said(box), new RegExp(`^passed Passed on ${NEW}: 1043 done, 0 failed, by release 1\\.36\\.0`), said(box));
  assert.equal(box.querySelector('.board-push-fold'), null, 'no failed-cases fold of the older action run');
});
