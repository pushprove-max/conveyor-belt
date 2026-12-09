// SPDX-License-Identifier: Apache-2.0
// Push & Checks' FULL TEST SUITE line (parts/board-push.js fullCtl) shows the newest whole-suite run of either starter
// (#3062, slice 2): the snapshot's fullTest.runs[0], a release's or Run full test suite's, with the action's parts only
// under the action's run; with no fullTest.runs, the newest of fullTest.last and the release's record. Under the line,
// the fold Earlier runs lists the other runs of fullTest.runs as rows (slice 3).
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, cases, cssAt, full, iso, T0 } from './dashboard-view.helpers.mjs';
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
const show = (fullTest, releaseRun, width) => {
  const d = full();
  d.panels.board.data.fullTest = { command: true, why: null, running: null, ...fullTest };
  if (releaseRun !== undefined) d.panels.board.data.releaseRun = releaseRun;
  const w = v2({ query: '?tab=overview&view=push', ...(width ? { width } : {}) });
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
  assert.doesNotMatch(flat(box), new RegExp(OLD), 'the line does not name the older commit');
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

// The three runs of the Earlier runs cases: the newest (a release's green run an hour ago), then the action's red run
// of 4 days ago, then a release's red run of 6 days ago.
const three = () => [line(), line({ kind: 'full test', version: null, sha: OLD, state: 'failed', done: 1000, failed: 2, sec: 2700, time: iso(T0 - 4 * DAY) }),
  line({ version: '1.35.0', sha: RED, state: 'failed', done: 1041, failed: 7, sec: 3900, time: iso(T0 - 6 * DAY) })];
const fold = (ctl) => ctl.querySelector('[data-figure="earlier-runs"]');

// Bug it catches: the line showed fullTest.runs[0] alone, so no earlier whole-suite run could be seen; or a row
// lacked one of its parts (chip, commit, starter, counts, time, age), or was plain text and not a row of the list.
// Bug it catches too: at 1440 px the fold sat beside the newest result, as .board-ctl lays its children out side by
// side (flex, wrap); it must fill a flex line of its own, under the result. jsdom lays nothing out, so the rule is
// read (cssAt).
test('Push & Checks: with 3 runs, a closed fold "Earlier runs (2) ›" lists the two older runs as complete rows', () => {
  const ctl = show({ last: actionLast(), runs: three() }, undefined, 1440), det = fold(ctl);
  assert.ok(det, 'the fold is drawn');
  assert.equal(det.tagName, 'DETAILS');
  assert.equal(det.open, false, 'closed on first draw');
  assert.equal(det.querySelector('summary').textContent, 'Earlier runs (2) ›');
  assert.ok(!lastBox(ctl).contains(det), 'under the line, not in it');
  assert.ok(ctl.classList.contains('board-ctl'), ctl.className);
  assert.equal(lastBox(ctl).nextElementSibling, det, 'the fold comes right after the result');
  assert.ok(det.classList.contains('board-push-earlier'), det.className);
  assert.match(cssAt(1440), /\.board-push-earlier \{[^}]*flex-basis: 100%;/, 'at 1440 px the fold fills a flex line of its own');
  const rows = Array.from(det.querySelectorAll('ul.rows > li.row'));
  assert.equal(rows.length, 2, 'two rows');
  const want = [['failed', OLD, /^by Run full test suite · 1000 done, 2 failed · took 45 min/, /4 d/],
    ['failed', RED, /^by release 1\.35\.0 · 1041 done, 7 failed · took 1 h 05 min/, /6 d/]];
  rows.forEach((r, i) => {
    const [state, sha, rest, age] = want[i];
    assert.equal(r.querySelector('.chip').textContent, state, `row ${i + 1}: its chip`);
    assert.equal(r.querySelector('code').textContent, sha, `row ${i + 1}: its commit in a code span`);
    assert.match(flat(r.querySelector('.board-push-run-rest')), rest, `row ${i + 1}: ${flat(r)}`);
    assert.match(flat(r.querySelector('.board-push-age')), age, `row ${i + 1}: its age`);
  });
});

// Bug it catches: a fold drawn for a single run (an empty "Earlier runs (0)"), or with no run at all.
test('Push & Checks: with 1 run or none, no Earlier runs fold is drawn', () => {
  assert.equal(fold(show({ last: actionLast(), runs: [line()] })), null, 'one run');
  assert.equal(fold(show({ last: actionLast(), runs: [] })), null, 'no run');
});

// Bug it catches: more than the 9 earlier runs that the line promises, when fullTest.runs is longer than 10.
test('Push & Checks: Earlier runs lists at most 9 runs', () => {
  const runs = Array.from({ length: 12 }, (_, i) => line({ time: iso(T0 - (i + 1) * 3600000) }));
  const det = fold(show({ runs }));
  assert.equal(det.querySelector('summary').textContent, 'Earlier runs (9) ›');
  assert.equal(det.querySelectorAll('li.row').length, 9);
});

// Bug it catches: on a phone a row of Earlier runs ran on one long line past the panel, as it had no wrapping class,
// or the wrap moved its age off line one. jsdom lays nothing out, so the rule is read at each width (cssAt).
test('Push & Checks: at 390 px the rows of Earlier runs wrap to two lines through board-push-run', () => {
  const det = fold(show({ runs: three() }, undefined, 390));
  det.querySelectorAll('li.row').forEach((r) => assert.ok(r.classList.contains('board-push-run'), r.className));
  const second = (width) => /\.board-push-run > \.board-push-run-rest \{[^}]*order: 1;[^}]*flex-basis: 100%;/.test(cssAt(width));
  assert.equal(second(390), true, 'at 390 px the rest goes to line two');
  assert.equal(second(1440), false, 'at 1440 px one line');
  assert.match(cssAt(390), /\.board-push-run \{[^}]*flex-wrap: wrap;/, 'the row wraps');
});
