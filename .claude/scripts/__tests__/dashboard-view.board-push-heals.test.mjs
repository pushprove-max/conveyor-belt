// SPDX-License-Identifier: Apache-2.0
// Push & Checks (parts/board-push.js) over a redraw: what the reader set in the page stays (a fold opened, Wrap on, a
// two-click button of another part still armed), and a push in progress says how far main is ahead of the remote.
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, cases, full, iso, T0, settle, frames } from './dashboard-view.helpers.mjs';
import { v2, two, shown, snap as liveSnap } from './dashboard-view.ct2-helpers.mjs';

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
  next(w, snap(running({ stage: 'search', files: { chosen: ['a'], done: [], failed: ['a'], now: 'a', started: iso(T0 - 60000) } })));
  assert.match(state(w).textContent, /Finding the cause: Looking for the landing that broke 1 file: 0 of 1/);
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

test('Push & Checks shows a read error instead of a running pre-push hook', () => {
  const w = page(b => { b.unpushed = null; b.pushing = { unknown: 'Cannot read push records' }; });
  assert.equal(state(w).textContent, 'Cannot read push records');
});

// Bug it catches: the running view showed the last push's ahead, counted from that push's main commit, so a first
// push (no pushLast) and the landings since the last push showed no count. It shows the push's own count now.
test('a push in progress counts all commits ahead in the tile and state, even on the first push', () => {
  const w = page(running({ ahead: 2 }));
  assert.equal(shown(w, 'board-push').querySelector('.push-val').textContent, '2');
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

// A redraw before the queued toggle event used to undo the reader's click.
test('a verdict breakdown starts open and stays closed when folded just before a redraw', () => {
  const red = (more) => (b) => {
    b.unpushed = more ? [...LANDED, { issue: 8, card: 'c6-8', name: '#8', since: iso(T0 - 300000) }] : LANDED;
    b.releaseRun = null;
    b.fullTest = { command: true, why: null, running: null, last: { time: iso(T0 - 3600000), id: '0123456789ab', kind: 'run', push: false,
      sha: 'abc1234def01', state: 'failed', exit: 1, pushed: null, cases: [{ case: 't_one', verdict: 'fix', issue: 12 }] } };
  };
  const w = page(red(false)), fold = () => shown(w, 'board-push').querySelector('details.board-push-fold');
  assert.equal(fold().open, true, 'failures are visible on first draw');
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
      pushing: null, pushLast: { ahead: 3, ok: false },
      checkRuns: [{ repo: 'other', name: 'CI', done: 3, all: 4, leftSec: 5400, lanes: [] }],
      unpushed: [{ ...LANDED[0], sha: 'abcdef123456', title: 'Fix `build`' }, { issue: 8, title: 'Next', sha: '1234567', since: iso(T0) }],
      fullTest: { command: true, last: { state: 'failed', kind: 'run', yieldSec: 1500, cases: [
        { case: 'first', verdict: 'fix', issue: 19, reused: true, why: 'Wrong `tag`' },
        { case: 'second', verdict: 'flaky' },
      ] } } } };
  });
  const root = shown(w, 'board-push'), other = root.querySelector('.board-push[data-repo="other"]');
  assert.deepEqual([...other.firstElementChild.querySelectorAll('.push-label')].map((x) => x.textContent),
    ['Unpushed Commits', 'Suite Status', 'Check Run CI', 'Landing PR']);
  assert.deepEqual([...other.querySelectorAll('.push-val')].map((x) => x.textContent), ['3', 'Red · 1 bug, 1 flaky', '3 / 4', 'PR #36']);
  assert.deepEqual([...other.querySelectorAll('.push-tiles .push-sub')].map(x => x.textContent),
    ['other · 2 landed cards', 'Waited 25 min', '~1 h 30 min ETA']);
  const list = other.querySelector('.board-push-list');
  assert.equal(list.children.length, 2);
  assert.match(list.firstChild.textContent, /abcdef1#7Fix build.*ago/);
  assert.equal(list.firstChild.querySelector('code').textContent, 'build');
  assert.equal(list.lastChild.dataset.issue, '8');
  assert.equal(list.nextElementSibling.dataset.act, 'push-landed');
  assert.match(other.querySelector('.board-push-sum').textContent, /Suite Verdict Breakdown/);
  const rows = other.querySelectorAll('.board-push-case');
  assert.equal(rows.length, 2);
  assert.match(rows[0].textContent, /bugfirstFix card #19 \(reused\)Wrong tag/);
  assert.equal(rows[0].querySelector('.board-from code').textContent, 'tag');
  assert.match(rows[1].textContent, /flakysecondNo issue filed/);
  const run = (repo) => root.querySelector(`.board-push[data-repo="${repo}"] [data-act="full-test"]`);
  run('sample').click();
  run('other').click();
  assert.equal(w.posts.length, 0);
  run('other').click();
  await settle();
  assert.deepEqual(w.posts.map(({ body }) => [body.action, body.repo]), [['full-test', 'other']]);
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
