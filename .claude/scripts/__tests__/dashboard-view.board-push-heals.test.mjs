// SPDX-License-Identifier: Apache-2.0
// Push & Checks (parts/board-push.js) over a redraw: what the reader set in the page stays (a fold opened, Wrap on, a
// two-click button of another part still armed), and a push in progress says how far main is ahead of the remote.
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, cases, full, iso, T0, settle } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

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

// Bug it catches: the running view showed the last push's ahead, counted from that push's main commit, so a first
// push (no pushLast) and the landings since the last push showed no count. It shows the push's own count now.
test('a push in progress says how far main is ahead, with no push ended before it', () => {
  const w = page(running({ ahead: 2 }));
  const ahead = state(w).querySelector('.board-push-ahead');
  assert.ok(ahead, `no ahead line under the push in progress: ${state(w).textContent}`);
  assert.equal(ahead.textContent, 'Main is still 2 commits ahead of the remote.');
});

// Bug it catches: each new line the pre-push hook wrote drew the Push log box anew with no `was`, so the Wrap the
// reader turned on went off at each snapshot.
test('the Push log keeps its Wrap over a new line of the hook', () => {
  const w = page(running({ tail: ['running the suite', '1/3 passed'] }));
  state(w).querySelector('.term-box .term-wrap').click();
  assert.ok(state(w).querySelector('.term-box > .term-body').classList.contains('wrap'), 'Wrap turned on');
  next(w, snap(running({ tail: ['running the suite', '1/3 passed', '2/3 passed'] })));
  const body = state(w).querySelector('.term-box > .term-body');
  assert.match(body.textContent, /2\/3 passed/, 'the new line is drawn');
  assert.ok(body.classList.contains('wrap'), 'Wrap stays on over the new line');
});

// Bug it catches: the fold was drawn open from S.casesOpen alone, which the toggle event sets. A browser queues that
// event after the click, so a snapshot drawn between them closed the fold the reader had just opened. jsdom queues
// the event the same way: the fold is opened here and the next snapshot drawn before it runs.
test('a failed-cases fold opened just before a redraw stays open', () => {
  const red = (more) => (b) => {
    b.unpushed = more ? [...LANDED, { issue: 8, card: 'c6-8', name: '#8', since: iso(T0 - 300000) }] : LANDED;
    b.releaseRun = null;
    b.fullTest = { command: true, why: null, running: null, last: { time: iso(T0 - 3600000), id: '0123456789ab', kind: 'run', push: false,
      sha: 'abc1234def01', state: 'failed', exit: 1, pushed: null, cases: [{ case: 't_one', verdict: 'fix', issue: 12 }] } };
  };
  const w = page(red(false)), fold = () => shown(w, 'board-push').querySelector('details.board-push-fold');
  assert.ok(fold(), 'the failed-cases fold is drawn');
  fold().open = true;
  next(w, snap(red(true)));
  assert.ok(shown(w, 'board-push').querySelector('.board-push-item[data-issue="8"]'), 'the next snapshot is drawn');
  assert.equal(fold().open, true, 'the fold stays open');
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
