// SPDX-License-Identifier: Apache-2.0
// Push & Checks (parts/board-push.js) over a redraw: what the reader set in the page stays (a fold opened, Wrap on, a
// two-click button of another part still armed), and a push in progress says how far main is ahead of the remote.
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, cases, cssAt, full, iso, T0, settle, frames } from './dashboard-view.helpers.mjs';
import { v2, two, shown, snap as liveSnap } from './dashboard-view.ct2-helpers.mjs';
import { buildFailureSnapshot } from '../../../conveyor/tests/helpers/shots-failure-snap.mjs';

const test = cases(import.meta.url);
// The page's data with the Board's part changed by fix.
const snap = (fix) => { const d = full(); fix(d.panels.board.data); return d; };
// The page at Push & Checks with snap(fix) drawn.
const page = (fix) => { const w = v2({ query: '?tab=overview&view=push' }); deliver(w, snap(fix)); return w; };

test('All projects: a Merge in another project stops forcing redraws once its PR leaves the feed', async () => {
  const feed = (ms, landingPr) => (b) => {
    b.readAt = iso(T0 + ms);
    b.repos = [b.repo, 'other'];
    b.others = { other: { ...b, repo: 'other', landingPr } };
  };
  const w = page(feed(0, { number: 7 }));
  const panel = shown(w, 'board-push').querySelector('.board-pushes').parentElement;
  const merge = () => panel.querySelector('[data-pr="7"]');
  merge().click();
  merge().click();
  await settle();
  assert.equal(merge(), null, 'the hold hides the PR while the feed still lists it');
  // In-place redraws can leave the DOM unchanged, so count visits to the push rows.
  const query = panel.querySelector.bind(panel);
  let visits = 0;
  panel.querySelector = (selector) => {
    if (selector === '.board-pushes') visits++;
    return query(selector);
  };
  next(w, snap(feed(1000, null)));
  assert.ok(visits, 'the new record was drawn');
  visits = 0;
  next(w, snap(feed(2000, null)));
  assert.equal(visits, 0, 'only readAt changed');
});

const LANDED = [{ issue: 7, card: 'c5-7', name: '#7', since: iso(T0 - 600000) }];
// A push in progress of the landed card #7, with no push ended before it (pushLast null), changed by o.
const running = (o) => (b) => {
  b.unpushed = LANDED; b.pushLast = null;
  b.pushing = { pid: 42, since: iso(T0 - 60000), started: iso(T0 - 60000), sha: 'abc1234def01', stage: 'hook', stale: false, ...o };
};
const state = (w) => shown(w, 'board-push').querySelector('[data-push="landed"] .board-push-state');

test('Push & Checks refreshes preparation steps without calling them the pre-push hook', () => {
  const w = page(running({ stage: 'worktree' }));
  assert.match(state(w).textContent, /Getting the worktree ready/);
  next(w, snap(running({ stage: 'choosing' })));
  assert.match(state(w).textContent, /Choosing the test files/);
  next(w, snap(running({ stage: 'checking' })));
  assert.match(state(w).textContent, /Checking which test files can be skipped/);
  next(w, snap(running({ stage: 'search', files: { chosen: ['a'], done: [], failed: ['a'], now: 'a', started: iso(T0 - 60000),
    run: 1, of: 2, commit: 'abc1234def01' } })));
  assert.match(state(w).textContent, /Finding the cause: Looking for the landing that broke 1 file: run 1 of at most 2, at abc1234de/);
  assert.match(state(w).textContent, /Now: a, 1 min.*Failed again: a/);
  assert.equal(state(w).querySelector('.board-push-bad code').textContent, 'a');
  // Cycle reads and failed snapshots must not hide a gone process behind a connection error.
  next(w, snap(b => {
    running({ stale: true })(b);
    b.streamLive = false;
    b.unreachable = false;
  }));
  assert.match(state(w).textContent, /No sign from the push.*gone/);
  next(w, snap(b => {
    running({ updated: iso(T0 - 180000) })(b);
    b.unreachable = true;
    b.streamLive = false;
  }));
  assert.match(state(w).textContent, /Cannot reach the build machine/);
  assert.doesNotMatch(state(w).textContent, /No sign from the push/);
  next(w, snap(running({ stale: true })));
  assert.match(state(w).textContent, /No sign from the push.*gone/);
});

// Bug it catches: the Last push tile and the push summary called a push that push-stop ended failed.
test('Push & Checks says a stopped push was stopped, in the tile and in the summary', () => {
  const w = page((b) => {
    b.unpushed = LANDED; b.pushing = null;
    b.pushLast = { time: iso(T0 - 60000), by: 'now', started: true, ok: false, sha: 'abc1234def01', check: null, log: null, ahead: 1,
      stopped: { by: 'sam', why: 'not needed' } };
  });
  const tile = [...shown(w, 'board-push').querySelectorAll('.push-tile')].find((x) => x.querySelector('.push-label').textContent === 'Last push');
  assert.equal(tile.querySelector('.push-val').textContent, 'Stopped');
  assert.match(state(w).textContent, /^Push now on abc1234\w* was stopped\./);
  assert.equal(state(w).dataset.state, 'stopped');
  assert.equal(state(w).firstElementChild.className, 'board-from', 'a stop is not drawn as an error');
});

test('Push & Checks shows a read error instead of a running pre-push hook', () => {
  const w = page(b => { b.unpushed = null; b.pushing = { unknown: 'Cannot read push records' }; });
  assert.equal(state(w).textContent, 'Cannot read push records');
});

// Bug it catches: the running view showed the last push's ahead, counted from that push's main commit, so a first
// push (no pushLast) and the landings since the last push showed no count. The tile now counts the landed cards waiting
// for a push and mentions commits ahead when it differs, and the running state still shows the push's own ahead count.
test('a push in progress counts all commits ahead in the tile subline and state, even on the first push', () => {
  const w = page(running({ ahead: 2 }));
  assert.equal(shown(w, 'board-push').querySelector('.push-val').textContent, '1 card');
  assert.match(shown(w, 'board-push').querySelector('.push-sub').textContent, /2 commits ahead/);
  const ahead = state(w).querySelector('.board-push-ahead');
  assert.ok(ahead, `no ahead line under the push in progress: ${state(w).textContent}`);
  assert.equal(ahead.textContent, 'Main is still 2 commits ahead of the remote.');
});

// Bug it catches: each new line the pre-push hook wrote drew the Push log box anew with no `was`, so the Wrap the
// reader turned on went off at each snapshot.
test('the Push log keeps its Wrap over a new line of the hook', () => {
  const w = page(running({ tail: ['running the suite', '1/3 passed'] }));
  assert.equal(state(w).querySelector('.term-title').textContent, 'Push log · started 11:59:00 AM');
  state(w).querySelector('.term-box .term-wrap').click();
  assert.ok(state(w).querySelector('.term-box > .term-body').classList.contains('wrap'), 'Wrap turned on');
  next(w, snap(running({ tail: ['running the suite', '1/3 passed', '2/3 passed'] })));
  const body = state(w).querySelector('.term-box > .term-body');
  assert.match(body.textContent, /2\/3 passed/, 'the new line is drawn');
  assert.ok(body.classList.contains('wrap'), 'Wrap stays on over the new line');
});

// Bug it catches: a push whose result could not be written showed as no push yet, or as a failed one.
test('Push & Checks says that the last push\'s result could not be written, in the tile and in the summary', () => {
  const unknown = 'The result of the last push could not be written';
  const w = page((b) => { b.unpushed = LANDED; b.pushing = null; b.pushLast = { unknown }; });
  const tile = [...shown(w, 'board-push').querySelectorAll('.push-tile')].find((x) => x.querySelector('.push-label').textContent === 'Last push');
  assert.equal(tile.querySelector('.push-val').textContent, 'Unknown');
  assert.ok(tile.textContent.includes(unknown), tile.textContent);
  assert.equal(state(w).textContent, `${unknown}.`);
  assert.equal(state(w).firstElementChild.className, 'board-push-bad', 'a lost result is drawn as an error');
});

// A redraw used to reset the first failed file row the reader closed.
test('the first failed file starts open and stays closed when folded just before a redraw', () => {
  const red = (more) => (b) => {
    b.unpushed = more ? [...LANDED, { issue: 8, card: 'c6-8', name: '#8', since: iso(T0 - 300000) }] : LANDED;
    b.releaseRun = null;
    b.fullTest = { command: true, why: null, running: null, last: { time: iso(T0 - 3600000), id: '0123456789ab', kind: 'run', push: false,
      sha: 'abc1234def01', state: 'failed', exit: 1, pushed: null, cases: [{ case: 't_one', verdict: 'fix', issue: 12 }] } };
  };
  const w = page(red(false)), fold = () => shown(w, 'board-push').querySelector('details.failed-file');
  assert.equal(fold().open, true, 'first failed file is open on first draw');
  fold().open = false;
  next(w, snap(red(true)));
  assert.ok(shown(w, 'board-push').querySelector('.board-push-item[data-issue="8"]'), 'the next snapshot is drawn');
  assert.equal(fold().open, false, 'the fold stays closed');
  fold().open = true;
  next(w, snap(red(false)));
  assert.equal(fold().open, true, 'the reopened fold stays open');
});

test('a disabled suite explains why once beside its buttons, without a duplicate result', () => {
  const w = page(b => { b.fullTest = { command: false }; });
  const project = shown(w, 'board-push').querySelector('.board-push');
  assert.match(project.querySelector('[data-push="landed"]').textContent, /no full test suite set up/);
  assert.equal(project.textContent.match(/no full test suite set up/g).length, 1);
});

// A merge adds a commit but no landed card. Long waits and estimates must use the same units as the run details.
test('Push & Checks separates inline landings and failures and never arms the other project', async () => {
  const w = page((b) => {
    b.repos = [b.repo, 'other'];
    b.unpushed = LANDED;
    b.fullTest = { command: true };
    b.others = { other: { ...b, repo: 'other', landingPr: { number: 36 },
      ahead: 3, pushing: null, pushLast: { ahead: 3, ok: false },
      checkRuns: [{ repo: 'other', name: 'CI', done: 3, all: 4, leftSec: 5400, lanes: [] }],
      unpushed: [{ ...LANDED[0], sha: 'abcdef123456', title: 'Fix `build`' }, { issue: 8, title: 'Next', sha: '1234567', since: iso(T0) }],
      fullTest: { command: true, last: { state: 'failed', kind: 'run', yieldSec: 1500, cases: [
        { case: 'first', verdict: 'fix', issue: 19, reused: true, why: 'Wrong `tag`' },
        { case: 'second', verdict: 'flaky' },
      ] } } } };
  });
  const root = shown(w, 'board-push'), other = root.querySelector('.board-push[data-repo="other"]');
  assert.deepEqual([...other.firstElementChild.querySelectorAll('.push-label')].map((x) => x.textContent),
    ['Waiting for a push', 'Last push', 'Last full test run', 'Landing pull request']);
  assert.deepEqual([...other.querySelectorAll('.push-val')].map((x) => x.textContent), ['2 cards', 'Failed', '1 test fails', 'PR #36']);
  assert.deepEqual([...other.querySelectorAll('.push-tiles .push-sub')].map((x) => x.textContent),
    ['Oldest landed 10 min ago, 3 commits ahead', 'Waited 25 min']);
  const list = other.querySelector('.board-push-list');
  assert.equal(list.children.length, 2);
  assert.match(list.firstChild.textContent, /abcdef1#7Fix build.*ago/);
  assert.equal(list.firstChild.querySelector('code').textContent, 'build');
  assert.equal(list.lastChild.dataset.issue, '8');
  assert.equal(list.nextElementSibling.dataset.act, 'push-landed');
  const groups = other.querySelectorAll('.failed-heading h3');
  assert.deepEqual([...groups].map((x) => x.textContent), ['Failed tests', 'Flaky tests']);
  const rows = other.querySelectorAll('.failed-file');
  assert.equal(rows.length, 2);
  assert.match(rows[0].textContent, /first.*Fix card #19 \(reused\)/);
  assert.doesNotMatch(other.textContent, /No issue filed|unconfirmed|origin lacks|full-checks:/);
  const run = (repo) => root.querySelector(`.board-push[data-repo="${repo}"] [data-act="full-test"]`);
  run('sample').click();
  run('other').click();
  assert.equal(w.posts.length, 0);
  run('other').click();
  await settle();
  assert.deepEqual(w.posts.map(({ body }) => [body.action, body.repo]), [['full-test', 'other']]);
});

// Bug it catches (#4496): Push & Checks printed 0 unpushed commits beside 3 landed cards, showed "0 done, 0 failed"
// for a 10-case full run with no counts, built relative fix-card links instead of GitHub URLs (E1), undercounted flaky
// cases sharing a file with a repeat failure (E2), and ignored case-level fix issues (E3).
test('Push & Checks shows 3 waiting cards and splits a 10-case run with no counts into 6 failed and 4 flaky', () => {
  const cases10 = [
    { file: 'pipeline-check.test.sh', case: 'pipeline-check.test.sh: Whole file', verdict: 'fix', issue: 42 },
    ...Array.from({ length: 5 }, (_, i) => ({ file: `f${i}.test.ts`, case: `f${i}.test.ts: fails ${i}`, verdict: 'unconfirmed' })),
    // Shares a file with f0.test.ts's repeat failure to prove Flaky tests still counts all 4 flaky cases (E2).
    { file: 'f0.test.ts', case: 'f0.test.ts: flaky 1', verdict: 'flaky' },
    { file: 'document-detection.test.ts', case: 'document-detection.test.ts: case 2', verdict: 'flaky' },
    { file: 'document-detection.test.ts', case: 'document-detection.test.ts: case 3', verdict: 'flaky' },
    { file: 'still-align.test.ts', case: 'still-align.test.ts: case 4', verdict: 'flaky' },
  ];
  const w = page((b) => {
    b.repoUrl = 'https://github.com/example/sample';
    b.pushing = null;
    b.pushLast = { ok: true, time: iso(T0 - 35 * 60000), ahead: 0 };
    b.unpushed = [
      { issue: 1, card: 'c1', sha: 'aaa1111', since: iso(T0 - 7 * 60000) },
      { issue: 2, card: 'c2', sha: 'bbb2222', since: iso(T0 - 5 * 60000) },
      { issue: 3, card: 'c3', sha: 'ccc3333', since: iso(T0 - 2 * 60000) },
    ];
    b.releaseRun = null;
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 42 * 3600000), time: iso(T0 - 41 * 3600000), behind: 59 }],
      last: {
        kind: 'run', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 42 * 3600000), time: iso(T0 - 41 * 3600000), behind: 59,
        cases: cases10, unconfirmed: cases10.filter((c) => c.verdict === 'unconfirmed'),
      },
    };
  });
  const root = shown(w, 'board-push');
  assert.deepEqual([...root.querySelectorAll('.push-label')].map((x) => x.textContent),
    ['Waiting for a push', 'Last push', 'Last full test run', 'Landing pull request']);
  assert.deepEqual([...root.querySelectorAll('.push-val')].map((x) => x.textContent),
    ['3 cards', 'Passed', '6 tests fail', 'None']);
  const subs = [...root.querySelectorAll('.push-tiles .push-sub')].map((x) => x.textContent);
  assert.match(subs[0], /Oldest landed 7 min ago/);
  assert.match(subs[2], /1 d 17 h ago, 59 commits behind main/);
  assert.equal(subs[3], 'Nothing to merge');
  const nextBox = root.querySelector('.failed-next');
  assert.ok(nextBox, 'action box is shown');
  assert.match(nextBox.textContent, /1 test covered by open fix cards; 5 tests failed without one\./);
  assert.equal(nextBox.querySelector('.failed-fix a').href, 'https://github.com/example/sample/issues/42');
  const headings = [...root.querySelectorAll('.failed-heading')].map((x) => x.textContent);
  assert.match(headings[0], /^Failed tests6 tests/);
  assert.match(headings[1], /^Flaky tests4 tests/);
  const fixLink = root.querySelector('.failed-fix-link');
  assert.match(fixLink.textContent, /Fix card #42/);
  assert.equal(fixLink.href, 'https://github.com/example/sample/issues/42');
  assert.doesNotMatch(root.textContent, /0 done, 0 failed|unconfirmed|origin lacks|No issue filed|full-checks:/);
});

// Bug it catches (#4508): full-checks: prefixes collapsed 6 failed and 4 flaky tests into one row each, printed
// "0 done, 0 failed", omitted "Each failed, then failed again alone.", and drew Run full test suite twice.
test('Push & Checks splits full-checks rows, hides 0 done/0 failed, notes reruns, and draws Run full test suite once', () => {
  const cases = [
    { case: 'full-checks: pipeline-check.test.sh', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: chain lanes coverage-gate', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: src/a/module-cache.guard.test.ts: No test file deletes a module cache entry', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: src/b/assertion.guard.test.ts: No test file adds a weak assertion', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: src/c/untyped-double.guard.test.ts: No test file adds an untyped stand-in', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: src/d/live-diagnostics.test.ts: Older readers refuse unknown fields', line: 'full-checks', verdict: 'unconfirmed', runs: ['failed'] },
    { case: 'full-checks: src/e/document-detection.test.ts: Keeps every pick inside the page', verdict: 'flaky', runs: ['passed'] },
    { case: 'full-checks: src/e/document-detection.test.ts: Finds the whole card, booklet off', verdict: 'flaky', runs: ['passed'] },
    { case: 'full-checks: src/e/document-detection.test.ts: Finds the whole card, booklet on', verdict: 'flaky', runs: ['passed'] },
    { case: 'full-checks: src/f/still-align.test.ts: Alternates shutters and never compares frames', verdict: 'flaky', runs: ['passed'] },
  ];
  const w = page((b) => {
    b.releaseRun = null;
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: '406581857773', state: 'failed', done: 0, failed: 0, started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), behind: 59 }],
      last: { kind: 'run', sha: '406581857773', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), behind: 59, cases },
    };
  });
  const root = shown(w, 'board-push');
  const failRows = [...root.querySelectorAll('.failed-file[data-verdict="failed"] summary code')].map((el) => el.textContent);
  const flakyRows = [...root.querySelectorAll('.failed-file[data-verdict="flaky"] summary code')].map((el) => el.textContent);
  assert.deepEqual(failRows, ['pipeline-check.test.sh', 'coverage-gate', 'module-cache.guard.test.ts', 'assertion.guard.test.ts', 'untyped-double.guard.test.ts', 'live-diagnostics.test.ts']);
  assert.equal(root.querySelector('.failed-file[data-file="chain lanes coverage-gate"] summary').title, 'chain lanes coverage-gate');
  assert.deepEqual(flakyRows, ['document-detection.test.ts', 'still-align.test.ts']);
  assert.doesNotMatch(root.textContent, /full-checks|0 done, 0 failed/);
  // Bug caught (#4508 follow-up F1): rows with no kept output showed a disabled Show output button instead of an
  // enabled control matching the approved mockup.
  const firstRow = root.querySelector('.failed-file[data-verdict="failed"]');
  assert.match(firstRow.textContent, /Failed with no message\. No output was kept\./);
  const firstOut = [...firstRow.querySelectorAll('.failed-actions details.output > summary.btn')].find((el) => el.textContent === 'Show output');
  assert.ok(firstOut, 'first row keeps an enabled Show output disclosure when no output was kept');
  assert.match(firstOut.parentElement.textContent, /No output was kept for this run\./);
  // Bug caught (#4508 follow-up F3): Open in Tests passed non-file check names like "chain lanes coverage-gate" as
  // testFile, so the Tests page showed "Not opened: the Tests page has no test file ...".
  const openBtn = (file) => [...root.querySelector(`.failed-file[data-file="${file}"] .failed-actions`).querySelectorAll('button')]
    .find((b) => b.textContent === 'Open in Tests');
  openBtn('chain lanes coverage-gate').click();
  assert.equal(new URLSearchParams(w.location.search).get('testFile'), null, 'non-file whole check omits testFile');
  assert.doesNotMatch(w.document.body.textContent, /Not opened: the Tests page has no test file chain lanes coverage-gate/);
  openBtn('pipeline-check.test.sh').click();
  assert.match(w.document.body.textContent, /Not opened: the Tests page has no test file pipeline-check\.test\.sh\./,
    'real file is still passed as testFile to tests-actions.js');
  assert.match(root.querySelector('.failed-heading').textContent, /Each failed, then failed again alone\./);
  const runBtns = [...root.querySelectorAll('[data-act="full-test"]')];
  assert.equal(runBtns.length, 1, 'Run full test suite must appear once per project');
  assert.ok(runBtns[0].closest('.failed-next'), 'button lives in the action box when shown');
  // Bug caught (#4508 E6): when all failures have open fix cards, Run full test suite still moves into the action box
  // instead of staying above it in the landed row.
  const wCov = page((b) => {
    b.releaseRun = null;
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: '406581857773', state: 'failed', done: 0, failed: 0, started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000) }],
      last: { kind: 'run', sha: '406581857773', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000),
        cases: [{ case: 'full-checks: a.test.ts: one', verdict: 'fix', issue: 99 }] },
    };
  });
  const covRoot = shown(wCov, 'board-push');
  const covBtns = [...covRoot.querySelectorAll('[data-act="full-test"]')];
  assert.equal(covBtns.length, 1);
  assert.ok(covBtns[0].closest('.failed-next'), 'button lives in the action box whenever the box exists');
  assert.equal(covRoot.querySelector('[data-push="landed"] [data-act="full-test"]'), null);
});

// Bug it catches (E3, E4): fullTest.last stores filed issue numbers and filing failure reasons on individual cases
// without a top-level fixes list. Covered runs must say Conveyor is fixing them without a rerun button, and runs that
// hit the fix-issue limit must show that recorded reason instead of a generic rerun prompt.
test('Push & Checks action box reads case-level fix issues and filing failure reasons', () => {
  const showLast = (cases) => shown(page((b) => {
    b.repoUrl = 'https://github.com/example/sample';
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000) }],
      last: { kind: 'run', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), cases },
    };
  }), 'board-push').querySelector('.failed-next');
  const covered = showLast([{ file: 'a.test.sh', case: 'a.test.sh: one', verdict: 'fix', issue: 77 }]);
  assert.match(covered.textContent, /Conveyor is fixing this\. You do not have to do anything\./);
  // #4508 Design places Run full test suite inside the action box whenever the box exists.
  assert.ok(covered.querySelector('[data-act="full-test"]'), 'single Run full test suite button moves into the action box');
  assert.equal(covered.querySelector('.failed-fix a').href, 'https://github.com/example/sample/issues/77');
  const limited = showLast([{ file: 'b.test.sh', case: 'b.test.sh: two', verdict: 'fix', issue: null,
    why: 'The run reached its limit of 5 new issues.' }]);
  assert.match(limited.textContent, /The run reached its limit of 5 new issues\./);
  assert.doesNotMatch(limited.textContent, /Run the suite again to see if they still fail/);
});

// Bug it catches (F3, E1, E5): fullTest.last stores filed issue numbers on cases without a top-level fixes list.
// When open.issues omits #77 (e.g. a cached feed read before fullfix() filed it), the client must NOT mark #77 closed;
// it trusts the server's closed: true flag. When closed: true is set, the action box stops saying "Conveyor is fixing
// this", offers rerun, and keeps "(reused)" alongside "closed" for reused fix issues.
test('Push & Checks treats only server-marked closed case issues as closed, keeps reused label, and offers rerun', () => {
  const showCases = (cases, openIssues) => shown(page((b) => {
    b.repoUrl = 'https://github.com/example/sample';
    if (openIssues !== undefined) b.open = { ...b.open, issues: openIssues };
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000) }],
      last: { kind: 'run', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), cases },
    };
  }), 'board-push');
  const staleFeed = showCases([{ file: 'a.test.sh', case: 'a.test.sh: one', verdict: 'fix', issue: 77 }], []);
  assert.match(staleFeed.querySelector('.failed-next').textContent, /Conveyor is fixing this/);
  // #4508 Design keeps one Run full test suite button in the action box (not in landed) whenever the box exists.
  assert.equal(staleFeed.querySelectorAll('[data-act="full-test"]').length, 1);
  assert.equal(staleFeed.querySelector('[data-push="landed"] [data-act="full-test"]'), null);
  assert.equal(staleFeed.querySelector('.failed-fix-link').textContent, 'Fix card #77');

  const oneClosed = showCases([{ file: 'a.test.sh', case: 'a.test.sh: one', verdict: 'fix', issue: 77, closed: true }], []);
  assert.match(oneClosed.querySelector('.failed-next').textContent, /1 test failed in the last full run, and no card fixes it\./);
  assert.doesNotMatch(oneClosed.querySelector('.failed-next').textContent, /Conveyor is fixing this/);
  assert.ok(oneClosed.querySelector('.failed-next [data-act="full-test"]'), 'rerun button shown when server marks fix issue closed');
  assert.equal(oneClosed.querySelector('.failed-fix-link').textContent, 'Fix card #77 (closed)');

  const reusedClosed = showCases([{ file: 'a.test.sh', case: 'a.test.sh: one', verdict: 'fix', issue: 77, reused: true, closed: true }], []);
  assert.equal(reusedClosed.querySelector('.failed-fix-link').textContent, 'Fix card #77 (reused, closed)');
  assert.ok(reusedClosed.querySelector('.failed-next [data-act="full-test"]'), 'rerun button shown when reused fix issue is closed');

  const mixed = showCases([
    { file: 'a.test.sh', case: 'a.test.sh: open', verdict: 'fix', issue: 42 },
    { file: 'b.test.sh', case: 'b.test.sh: closed', verdict: 'fix', issue: 77, closed: true },
  ], [{ issue: 42 }]);
  assert.match(mixed.querySelector('.failed-next').textContent, /1 test covered by open fix cards; 1 test failed without one\./);
  assert.ok(mixed.querySelector('.failed-next [data-act="full-test"]'), 'rerun button shown when one failure has only a closed issue');
});

// Bug it catches (F4): both Failed tests and Flaky tests draw details.failed-file with data-file only, so leaving a
// file's failed row open made a newly drawn flaky row for the same file inherit open=true on redraw.
test('a new flaky row for a file with an open failed row starts closed on redraw', () => {
  const draw = (cases) => (b) => {
    b.releaseRun = null;
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000) }],
      last: { kind: 'run', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), cases },
    };
  };
  const w = page(draw([{ file: 'mix.test.ts', case: 'mix.test.ts: fail', verdict: 'fix', issue: 12 }]));
  const rows = () => Array.from(shown(w, 'board-push').querySelectorAll('details.failed-file'));
  assert.equal(rows().length, 1);
  assert.equal(rows()[0].open, true, 'failed row starts open');
  next(w, snap(draw([
    { file: 'mix.test.ts', case: 'mix.test.ts: fail', verdict: 'fix', issue: 12 },
    { file: 'mix.test.ts', case: 'mix.test.ts: flake', verdict: 'flaky' },
  ])));
  assert.equal(rows().length, 2, 'failed and flaky rows are both drawn');
  assert.equal(rows()[0].open, true, 'failed row stays open');
  assert.equal(rows()[1].open, false, 'new flaky row starts closed instead of inheriting failed row open state');
});

// Bug it catches: Health's redraw after its Push now click (armRedraw) took data-armed off every two-click button
// that was not the Board's armed one, Restart the Board's feed (ctx.twice) too, though it still waited for its second
// click: the page's reload check then no longer saw it.
test('armRedraw leaves the marker of an armed two-click button of another part', () => {
  const w = page(running({}));
  const restart = w.document.getElementById('restart');
  restart.click();
  assert.equal(restart.dataset.armed, '', 'Restart the Board\'s feed waits for its second click');
  // The part given an S of its own (the Board armed nothing, Health's redraw a no-op): this binds the part to it for
  // the rest of this page, which the case reads no more.
  const S = { armed: false, armRedraw: () => {} };
  w.DASH_APP.use('board-push', { S }).armRedraw();
  assert.equal(restart.dataset.armed, '', 'it still waits for its second click after armRedraw');
});

// Bug it catches (#3550 E4 & E2): a scoped Board SSE event dropped widgetshop push controls while Push & Checks was
// visible (flashing "Asking the build machine..."); once Push & Checks is hidden, later widgetshop updates must not
// keep fetching GET /part?tab=overview.
test('Push & Checks keeps other project controls visible across scoped Board updates and stops fetching when hidden', async () => {
  const mkSnap = (rev, wRev) => {
    const d = two();
    d.panels.board.data = { ...d.panels.board.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, unpushed: [{ issue: 101, card: 'c-s101', name: '#101' }] };
    d.panels.rules.data = { ...d.panels.rules.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {} };
    delete d.panels.declined.data.heals;
    d.panels.declined.data.healsSummary = { active: 0, byRepo: {} };
    return {
      ...d,
      revsRun: 'run-a',
      revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), board: rev },
      partRevs: { board: { sample: 1, widgetshop: wRev }, rules: { sample: 1, widgetshop: 1 }, declined: { heals: 1 } },
    };
  };
  const widgetBoard = (name) => ({ ...two().panels.board.data, repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {}, unpushed: [{ issue: 202, card: 'c-w202', name }] });
  let curBoard = widgetBoard('#202 push-v1');
  let releaseRefresh = null;
  let ovCalls = 0;
  const w = v2({ query: '?tab=overview&view=push', feed: true });
  w.partBody = (url) => (url === 'part?repo=widgetshop&tab=overview'
    ? { panels: { board: { error: null, data: curBoard }, rules: { error: null, data: { ...two().panels.rules.data, repo: 'widgetshop', others: {} } } } }
    : null);
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=widgetshop&tab=overview') {
      ovCalls += 1;
      if (ovCalls === 2) return new Promise((r) => { releaseRefresh = () => r(baseFetch(url, opt)); });
    }
    return baseFetch(url, opt);
  };
  w.sources[0].readyState = 1; w.sources[0].emit('open'); liveSnap(w, mkSnap(1, 1));
  await settle(); await settle();
  frames(w);
  assert.ok(shown(w, 'board-push').querySelector('[data-repo="widgetshop"]'), 'Push & Checks loaded widgetshop controls');

  // Scoped Board event bumps widgetshop partRev: widgetshop controls stay visible while refreshing in background.
  w.partAsks = [];
  curBoard = widgetBoard('#202 push-v2');
  const s2 = mkSnap(2, 2);
  w.sources[0].emit('panel', { id: 'board', rev: 2, partRevs: { sample: 1, widgetshop: 2 }, part: s2.panels.board, updatedAt: s2.updatedAt });
  frames(w);
  assert.ok(shown(w, 'board-push').querySelector('[data-repo="widgetshop"]'), 'widgetshop push controls stay visible during refresh');
  assert.equal(shown(w, 'board-push').querySelector('[data-figure="push-asking"]'), null, 'no "Asking the build machine" flash');
  assert.ok(releaseRefresh, 'background GET /part?repo=widgetshop&tab=overview started');
  releaseRefresh();
  await settle(); await settle();
  frames(w);
  assert.ok(shown(w, 'board-push').querySelector('[data-repo="widgetshop"]').textContent.includes('push-v2'), 'Push & Checks updates widgetshop in place');

  // Leave Push & Checks for Active view: a later widgetshop Board bump sends zero background tab=overview fetch.
  w.document.querySelector('#subribbon [data-sub="active"]').click();
  w.partAsks = [];
  const s3 = mkSnap(3, 3);
  w.sources[0].emit('panel', { id: 'board', rev: 3, partRevs: { sample: 1, widgetshop: 3 }, part: s3.panels.board, updatedAt: s3.updatedAt });
  await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=overview')), [], 'hidden Push & Checks sends zero background overview fetch');
});

// Bug it catches (self-heals h5da238a50113): when no push was running, the Waiting for a push tile read stale
// pushLast.ahead (counted from the last push's main commit), omitting later landings and showing no count before the
// first push.
test('Waiting for a push uses current ahead instead of stale pushLast.ahead when idle or before first push', () => {
  const landed2 = [
    { issue: 1, card: 'c1', sha: 'aaa1111', since: iso(T0 - 600000) },
    { issue: 2, card: 'c2', sha: 'bbb2222', since: iso(T0 - 300000) },
  ];
  const subOf = (fix) => shown(page(fix), 'board-push').querySelector('.push-tiles .push-sub').textContent;
  assert.match(subOf((b) => { b.unpushed = landed2; b.pushing = null; b.pushLast = { ok: true, ahead: 0 }; b.ahead = 3; }),
    /3 commits ahead/, 'stale pushLast.ahead=0 must not hide 3 commits ahead');
  assert.doesNotMatch(subOf((b) => { b.unpushed = landed2; b.pushing = null; b.pushLast = { ok: true, ahead: 3 }; b.ahead = 2; }),
    /commits ahead/, 'stale pushLast.ahead=3 must not override ahead=2 matching 2 landed cards');
  assert.doesNotMatch(subOf((b) => { b.unpushed = landed2; b.pushing = null; b.pushLast = { ok: true, ahead: 3 }; delete b.ahead; }),
    /commits ahead/, 'absent ahead with no running push must not fall back to stale pushLast.ahead');
  assert.match(subOf((b) => { b.unpushed = landed2; b.pushing = null; b.pushLast = null; b.ahead = 3; }),
    /3 commits ahead/, 'first project with no push record yet still shows ahead count');
});

// Bug it catches (self-heals he51038f4e98f, h7673dcaef6ee): Push & Checks ignored open Tests page fix cards with no
// GitHub issue number (case.card), and discarded why when fullfix.sh recorded an existing issue number alongside a
// failed comment attempt.
test('Push & Checks counts case.card fix cards without an issue and shows failed comment updates on existing issues', () => {
  const showCases = (cases) => shown(page((b) => {
    b.repoUrl = 'https://github.com/example/sample';
    b.releaseRun = null;
    b.fullTest = {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000) }],
      last: { kind: 'run', sha: 'abc1234def01', state: 'failed', started: iso(T0 - 2 * 3600000), time: iso(T0 - 3600000), cases },
    };
  }), 'board-push');

  const byCard = showCases([{ file: 't.test.sh', case: 't.test.sh: one', verdict: 'fix', issue: null, card: 'c20261229T01-test', reused: true }]);
  const cardBox = byCard.querySelector('.failed-next');
  assert.match(cardBox.textContent, /Conveyor is fixing this\. You do not have to do anything\./);
  assert.doesNotMatch(cardBox.className, /failed-manual/);
  assert.equal(byCard.querySelector('.failed-fix-link').textContent, 'Fix card c20261229T01-test (reused)');

  // Bug it catches (review E1): a closed issue-free Tests page fix card must not keep the action box claiming Conveyor is fixing it.
  const closedCard = showCases([{ file: 't.test.sh', case: 't.test.sh: one', verdict: 'fix', issue: null, card: 'c20261229T01-test', reused: true, closed: true }]);
  const closedBox = closedCard.querySelector('.failed-next');
  assert.match(closedBox.className, /failed-manual/, 'closed issue-free fix card must mark action box manual');
  assert.doesNotMatch(closedBox.textContent, /Conveyor is fixing this/);
  assert.match(closedBox.textContent, /no card fixes it/);
  assert.equal(closedCard.querySelector('.failed-fix-link').textContent, 'Fix card c20261229T01-test (reused, closed)');
  assert.ok(closedBox.querySelector('[data-act="full-test"]'), 'offers rerun when the only issue-free fix card is closed');

  const commentFailed = showCases([{
    file: 't.test.sh', case: 't.test.sh: two', verdict: 'fix', issue: 42, reused: true,
    why: 'the comment could not be added to it',
  }]);
  const warnBox = commentFailed.querySelector('.failed-next');
  assert.match(warnBox.className, /failed-manual/, 'failed comment update must mark action box manual');
  assert.doesNotMatch(warnBox.textContent, /Conveyor is fixing this/);
  assert.match(warnBox.textContent, /Issue #42: the comment could not be added to it/);
  assert.equal(warnBox.querySelector('.failed-fix a').href, 'https://github.com/example/sample/issues/42');
  assert.ok(warnBox.querySelector('[data-act="full-test"]'), 'offers rerun when failure was not recorded on issue');
});

// Bug it catches (self-heals h007bb8f83979, hcd161c652d5f, h8fd63927d032, h87c3a5c7e2e6): at 390 px, mobile rules
// either shrank .failed-box.failed-next padding to 10px, wrapped long filenames below the chevron (calc(100% - 16px)
// left less than the 9px content-box chevron + 8px gap = 17px), or stretched short filenames (flex-grow: 1) pushing
// the failure count badge away from the filename.
test('Push & Checks at 390 px keeps failed-next padding, prevents chevron wrapping, and keeps badges beside short filenames', () => {
  const snapData = buildFailureSnapshot({ full, iso, now: T0 });
  const last = snapData.panels.board.data.fullTest.last;
  last.cases.push({
    file: 'dashboard-view.ct2-rules-opencode-effort.test.mjs',
    case: 'dashboard-view.ct2-rules-opencode-effort.test.mjs: keeps effort',
    verdict: 'fix', issue: null, line: '', output: 'exit 1',
  });
  const w = v2({ query: '?tab=overview&view=push', width: 390 });
  deliver(w, snapData);
  const style = w.document.createElement('style');
  // jsdom has no layout or media-query evaluation; apply cssAt(390) and inspect computed styles on the failure snapshot.
  style.textContent = cssAt(390);
  w.document.head.append(style);
  const cs = (el) => w.getComputedStyle(el);
  const root = shown(w, 'board-push');
  const nextBox = root.querySelector('.board-push-last > .failed-box.failed-next');
  const filesBox = root.querySelector('.board-push-last > .failed-box:not(.failed-next)');
  const shortRow = root.querySelector('.failed-file[data-file="chain lanes coverage-gate"] > summary');
  const longCode = root.querySelector('.failed-file[data-file="dashboard-view.ct2-rules-opencode-effort.test.mjs"] > summary code');
  assert.ok(nextBox && filesBox && shortRow && longCode, 'failure snapshot renders all expected Push & Checks rows');
  assert.equal(cs(nextBox).padding, '14px 16px', 'Run full test suite action box keeps 14px 16px padding at 390 px');
  assert.equal(cs(filesBox).padding, '10px', 'file list box uses compact 10px padding at 390 px');
  const longStyle = cs(longCode);
  assert.equal(longStyle.flexGrow, '0', 'short filename must not stretch to push the failure badge away');
  assert.equal(longStyle.minWidth, '0px', 'filename can shrink inside flex summary row');
  assert.equal(longStyle.overflowWrap, 'anywhere', 'long filename wraps instead of overflowing');
  const maxW = /^calc\(100%\s*-\s*(\d+(?:\.\d+)?)px\)$/.exec(longStyle.maxWidth);
  assert.ok(maxW && Number(maxW[1]) >= 17, `max-width (${longStyle.maxWidth}) must leave >= 17px (9px content-box chevron + 8px gap)`);
  assert.equal(cs(shortRow.querySelector('.chip:last-child')).marginLeft, '0px', 'badge stays beside short filename at 390 px');
  assert.deepEqual([...root.querySelectorAll('.board-push-last > .failed-box .failed-file .failed-actions > .btn, .board-push-last > .failed-box .failed-file .failed-actions > .output > summary.btn')].slice(0, 2).map((el) => el.textContent), ['Show output', 'Open in Tests']);
  const narrow = cssAt(390), wide = cssAt(1440);
  const rules = [
    ['list box padding excludes .failed-next', /\.board-push-last > \.failed-box:not\(\.failed-next\) \{[^}]*padding:\s*10px;/],
    ['summary padding and gap', /\.board-push-last > \.failed-box \.failed-file > summary \{[^}]*padding:\s*10px;[^}]*gap:\s*6px 8px;/],
    ['filename shares the chevron line without stretching short names', /\.board-push-last > \.failed-box \.failed-file > summary code \{[^}]*flex:\s*0 1 auto;[^}]*min-width:\s*0;[^}]*max-width:\s*calc\(100% - 18px\);[^}]*overflow-wrap:\s*anywhere;/],
    ['action buttons stay compact', /:root \.board-push-last > \.failed-box \.failed-actions \.btn \{[^}]*padding:\s*6px 10px;[^}]*font-size:\s*12\.5px;/],
  ];
  for (const [name, re] of rules) {
    assert.match(narrow, re, `at 390 px: ${name}`);
    assert.doesNotMatch(wide, re, `at 1440 px: ${name}`);
  }
  assert.doesNotMatch(narrow, /\.board-push-last > \.failed-box \{[^}]*padding:\s*10px;/, 'action box padding is not shrunk');
});
