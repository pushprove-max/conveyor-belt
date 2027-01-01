// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Live Floor -> Push & Checks remote checks (parts/board-push-view.js, parts/board-push.js):
// 4-tile KPI strip intact, PR/direct-main remote checks strip, unconfigured hiding, unknown SSH snapshots,
// GitHub links, Change in Rules navigation, unpushed commits beside SHA, multi-project red visibility,
// and two-click manual Merge warning in non-green states.
import assert from 'node:assert/strict';
import { deliver, cases, full, settle, advance, openedBy } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA = 'a3f9c21000000000000000000000000000000001';
const PR_URL = 'https://github.com/example/app/pull/418';
const RUN_URL = 'https://github.com/example/app/actions/runs/1002';
const COMMIT_URL = `https://github.com/example/app/commit/${SHA}`;

const ci = (o = {}) => ({
  mode: 'on', sha: SHA, names: ['ci-gate'], state: 'red',
  reason: 'ci-gate failed', url: RUN_URL, checks: [], unpushed: 0, ...o,
});

const prObj = (o = {}) => ({ number: 418, url: PR_URL, cards: 3, merge: null, ...o });

function showPush(mutate, query = '?tab=overview&view=push') {
  const d = full();
  const b = d.panels.board.data;
  b.repoUrl = 'https://github.com/example/app';
  mutate(b, d);
  const w = v2({ query });
  deliver(w, d);
  return { w, el: shown(w, 'board-push') };
}

// Bug caught: adding the remote checks strip broke the 4-tile KPI strip or rendered extra chrome for unconfigured projects.
test('Push & Checks: keeps 4 KPI tiles intact and hides remote checks strip when unconfigured', () => {
  const { el } = showPush((b) => {
    b.landingPr = prObj();
    b.remoteCi = { mode: 'unconfigured' };
  });
  assert.equal(el.querySelectorAll('.push-tile').length, 4);
  assert.equal(el.querySelector('.ci-strip'), null);
  assert.equal(el.querySelector('[data-push="ci"]'), null);
  const prLink = el.querySelector('[data-push="merge"] a.push-sha');
  assert.ok(prLink);
  assert.equal(prLink.textContent, 'PR #418');
  assert.equal(prLink.getAttribute('href'), PR_URL);
});

// Bug caught: older remote SSH snapshots omitting remoteCi showed Passed or hid the unknown state.
test('Push & Checks: older snapshot with unknown remoteCi shows Unknown, never Passed', () => {
  const { el } = showPush((b) => {
    b.landingPr = null;
    b.remoteCi = { mode: 'unknown', state: 'unknown', reason: 'remote CI status is unavailable' };
  });
  const strip = el.querySelector('[data-push="ci"] .ci-strip');
  assert.ok(strip);
  assert.equal(strip.dataset.ci, 'unknown');
  assert.match(strip.textContent, /Unknown/);
  assert.doesNotMatch(strip.textContent, /Passed/);
});

// Bug caught: links on Push & Checks pointed to wrong destinations, dropped non-https safety, or omitted unpushed commits beside the SHA.
test('Push & Checks: PR, run, failed run, commit checks links and unpushed count match snapshot', () => {
  // Passed with unpushed commits ahead of pushed()
  const g = showPush((b) => {
    b.landingPr = prObj();
    b.remoteCi = ci({ state: 'green', names: ['build', 'deploy-e2e'], url: 'https://github.com/example/app/actions/runs/1003', unpushed: 1 });
  });
  const gStrip = g.el.querySelector('[data-push="merge"] .ci-strip');
  assert.ok(gStrip);
  assert.equal(gStrip.dataset.ci, 'green');
  assert.match(gStrip.textContent, /Passed on last push a3f9c21 \(build, deploy-e2e\)\. 1 landed commit is not pushed yet\./);
  const viewRun = gStrip.querySelector('a.ci-link');
  assert.equal(viewRun.textContent, 'View run');
  assert.equal(viewRun.getAttribute('href'), 'https://github.com/example/app/actions/runs/1003');
  assert.equal(g.el.querySelectorAll('.push-tile').length, 4);

  // Failed on PR: the button View failed run, as in scene 5 of the approved mockup
  const r = showPush((b) => {
    b.landingPr = prObj();
    b.remoteCi = ci({ state: 'red', url: RUN_URL });
  });
  const rRun = r.el.querySelector('[data-push="merge"] .ci-strip button');
  assert.equal(rRun.textContent, 'View failed run');
  assert.deepEqual(openedBy(r.w, rRun), [[RUN_URL, '_blank', 'noopener']]);

  // Missing on direct-main: Open commit checks falls back to repoUrl/commit/<sha>
  const m = showPush((b) => {
    b.landingPr = null;
    b.remoteCi = ci({ state: 'missing', url: '' });
  });
  const mStrip = m.el.querySelector('[data-push="ci"] .ci-strip');
  assert.ok(mStrip);
  assert.equal(mStrip.dataset.ci, 'missing');
  const mLink = mStrip.querySelector('a.ci-link');
  assert.equal(mLink.textContent, 'Open commit checks');
  assert.equal(mLink.getAttribute('href'), COMMIT_URL);

  // Non-https URL is rejected and never attached as href
  const bad = showPush((b) => {
    b.landingPr = null;
    b.remoteCi = ci({ state: 'pending', url: 'javascript:alert(1)' });
  });
  assert.equal(bad.el.querySelector('[data-push="ci"] a.ci-link'), null);
});

// A check `build` that failed on the last push of 3 cards, its repair x, and the fix card on the belt under its queue id.
const failed = (b, x, pr = null) => {
  b.landingPr = pr;
  b.remoteCi = ci({ names: ['build'], checks: [{ name: 'build', state: 'red' }], cards: 3,
    repair: { enabled: true, maxFixes: 2, checks: { build: { status: 'open', card: 'c-7f21', landedInRow: 0, needsYou: false, url: RUN_URL, reason: '', ...x } } } });
};
const stripText = (x) => [...x.children].filter((n) => n.tagName !== 'BUTTON').map((n) => n.textContent);

// Bugs caught: Push & Checks did not name the failed check, its push or its fix card, or put the chip before the text,
// where scene 5 of the approved mockup has it between the text and the button; Open the card opened no card when the belt's row has another id than the queue; the row was missing beside a landing pull request.
test('Push & Checks: a failed check shows its push and the row Repair, which opens the fix card', () => {
  for (const pr of [null, prObj()]) {
    const { w, el } = showPush((b, d) => {
      failed(b, {}, pr);
      Object.assign(d.panels.belt.data.cards[0], { entry: 'c-7f21', issue: 0, title: 'build fails on windows after #509', step: 'build', track: null });
    });
    assert.equal(el.querySelector('.ci-head').textContent, 'Last push');
    const [strip, repair] = el.querySelectorAll(`[data-push="${pr ? 'merge' : 'ci'}"] .ci-strip`);
    assert.deepEqual(stripText(strip), ['Remote checks', 'On the last push, a3f9c21, with 3 landed cards. Idle merge and Release wait for a green commit.', 'build failed']);
    assert.equal(strip.querySelector('button').textContent, 'View failed run');
    assert.deepEqual(stripText(repair), ['Repair', 'Fix card c-7f21: "build fails on windows after #509". Fix 1 of 2 for this check.', 'Building']);
    const open = repair.querySelector('button');
    assert.equal(open.textContent, 'Open the card');
    open.click();
    assert.match(w.document.getElementById('card-inspect').textContent, /build fails on windows after #509/);
    assert.deepEqual(w.posts.filter((p) => p.url === 'control'), []);
  }
});

// Bugs caught: Open the card went to the Board and left the queued or held fix card unmarked among the others, or in its
// closed group; it showed for a card a rule skips, which has no row on the Board; a check past its fix cards did not say
// it waits for the user.
test('Push & Checks: Repair goes to the row of a queued or held fix card, and says when it waits for you', async () => {
  const at = (o) => showPush((b) => { failed(b, {}); b.cards = [...Array(12).keys()].map((i) => ({ card: `c-${i}`, title: 'other', held: o.held })).concat({ card: 'c-7f21', title: 'build fails', ...o }); });
  for (const held of [false, true]) {
    const { w, el } = at({ held }), repair = el.querySelector('.ci-repair');
    assert.equal(repair.querySelector('.chip').textContent, held ? 'Held' : 'Queued');
    repair.querySelector('button').click();
    await settle();
    assert.equal(new URL(w.location.href).searchParams.get('view'), 'board');
    const row = w.document.activeElement;
    assert.equal(row.dataset.card, 'c-7f21');
    assert.match(row.textContent, /build fails/);
    assert.equal(row.closest('.board-col').dataset.col, held ? 'held' : 'queue');
    assert.equal(row.closest('details').open, true);
  }
  assert.equal(at({ held: false, rule: 'x' }).el.querySelector('.ci-repair button'), null);
  const stop = showPush((b) => failed(b, { status: 'limit', card: null, landedInRow: 2, needsYou: true })).el.querySelector('.ci-repair');
  assert.deepEqual(stripText(stop), ['Repair', '2 fix cards landed and build still fails. It waits for you.', 'Needs you']);
  assert.equal(stop.querySelector('button'), null);
});

// Bug caught: for a pinned fix card, Open the card stopped at its pin, which has the same data-card and stands first in
// the Queue, and left the closed group with the card's row closed.
test('Push & Checks: Repair goes to the row of a pinned fix card in its closed group, not to its pin', async () => {
  const { w, el } = showPush((b) => { failed(b, {}); b.cards = [{ card: 'c-7f21', title: 'build fails', held: false }]; b.control.order = ['c-7f21']; });
  const go = () => el.querySelector('.ci-repair button').click();
  go();
  await settle();
  const group = () => w.document.querySelector('.board-col[data-col="queue"] details[data-group="cards-next"]');
  assert.ok(w.document.querySelector('.board-col[data-col="queue"] .board-pin[data-card="c-7f21"]'), 'the Queue draws the pin');
  group().open = false;
  await settle();
  go();
  await settle();
  assert.equal(group().open, true);
  assert.equal(w.document.activeElement.closest('details'), group());
  assert.equal(w.document.activeElement.dataset.card, 'c-7f21');
});

// Bug caught: Change in Rules link when Remote checks is off did not navigate to Rules -> Landing & push.
test('Push & Checks: Change in Rules navigates to Rules -> Landing & push', async () => {
  const { w, el } = showPush((b, d) => {
    b.landingPr = null;
    b.remoteCi = { mode: 'off' };
    d.panels.rules.data.repoUrl = 'https://github.com/o/r';
    d.panels.rules.data.packPushCi = ['ci-gate'];
    d.panels.rules.data.control.pushCi = false;
  });
  const strip = el.querySelector('[data-push="ci"] .ci-strip');
  assert.ok(strip);
  assert.equal(strip.dataset.ci, 'local');
  const link = strip.querySelector('a.ci-link');
  assert.equal(link.textContent, 'Change in Rules');
  const u = new URL(link.href);
  assert.equal(u.searchParams.get('tab'), 'rules');
  assert.equal(u.searchParams.get('group'), 'landing');
  link.click();
  await settle();
  const loc = new URL(w.location.href);
  assert.equal(loc.searchParams.get('tab'), 'rules');
  const rulesPanel = shown(w, 'rules');
  assert.ok(rulesPanel, 'Rules panel must be shown after clicking Change in Rules');
  const landingRow = rulesPanel.querySelector('.rules-row[data-rule="push-ci"]');
  assert.ok(landingRow, 'Landing & push Checks after a push row must be visible');
});

// Bug caught: direct-main project with red remote checks was hidden in multi-project view when another project had unpushed commits.
test('Push & Checks: direct-main project with red remote checks stays visible in multi-project view', () => {
  const { el } = showPush((b, d) => {
    const other = JSON.parse(JSON.stringify(b));
    b.unpushed = [{ issue: 7, card: 'c7', name: '#7', sha: SHA, since: '2026-12-30T10:00:00Z' }];
    b.landingPr = null;
    b.remoteCi = { mode: 'unconfigured' };
    other.repo = 'direct-red';
    other.repoUrl = 'https://github.com/example/direct-red';
    other.unpushed = [];
    other.landingPr = null;
    other.fullTest = { command: true, why: null, running: null, last: null };
    other.releaseRun = null;
    other.remoteCi = ci({ state: 'red' });
    delete other.repos;
    delete other.others;
    b.repos = ['sample', 'direct-red'];
    b.others = { 'direct-red': other };
    d.panels.machine.data.repos = ['sample', 'direct-red'];
  });
  const redSec = el.querySelector('section[data-repo="direct-red"]');
  assert.ok(redSec, 'direct-red section must stay visible');
  assert.equal(redSec.querySelector('[data-push="ci"] .ci-strip').dataset.ci, 'red');
});

// Bug caught: manual Merge blocked in non-green states, used wrong armed prompt, or omitted the GitHub branch-protection warning.
test('Push & Checks: two-click Merge warns on red, pending, missing, and unavailable and still sends merge-pr', async () => {
  for (const state of ['red', 'pending', 'missing', 'unavailable']) {
    const { w, el } = showPush((b) => {
      b.landingPr = prObj();
      b.remoteCi = ci({ state });
    });
    const mergeBtn = () => el.querySelector('[data-push="merge"] button[data-act="merge-pr"]');
    assert.equal(mergeBtn().disabled, false, `merge must be clickable in ${state}`);
    assert.equal(el.querySelector('[data-push="merge"] .warn-note'), null, `warning hidden before first click in ${state}`);

    mergeBtn().click();
    await settle();
    assert.equal(w.posts.length, 0, `first click must only arm in ${state}`);
    assert.equal(mergeBtn().textContent, 'Click again to merge PR #418');
    const warn = el.querySelector('[data-push="merge"] .warn-note');
    assert.ok(warn, `warning must show when armed in ${state}`);
    assert.match(warn.textContent, /a3f9c21/);
    assert.match(warn.textContent, /GitHub blocks this only if the check is required there\./);

    mergeBtn().click();
    await settle();
    assert.equal(w.posts.length, 1, `second click must send merge-pr in ${state}`);
    assert.equal(w.posts[0].body.action, 'merge-pr');
    assert.equal(w.posts[0].body.args[0], '418');
  }

  // Green, off, unconfigured, none, and unknown also send merge-pr on second click without blocking
  for (const remoteCi of [ci({ state: 'green' }), { mode: 'off' }, { mode: 'unconfigured' }, ci({ state: 'none', sha: '' }), { mode: 'unknown', state: 'unknown', reason: 'old engine' }]) {
    const { w, el } = showPush((b) => {
      b.landingPr = prObj();
      b.remoteCi = remoteCi;
    });
    const mergeBtn = () => el.querySelector('[data-push="merge"] button[data-act="merge-pr"]');
    mergeBtn().click();
    await settle();
    assert.equal(el.querySelector('[data-push="merge"] .warn-note'), null);
    mergeBtn().click();
    await settle();
    assert.equal(w.posts.length, 1);
    assert.equal(w.posts[0].body.action, 'merge-pr');
  }
});

// Bug caught (E1): nesting the merge button inside .merge-head > .merge-actions (missing from board-rows.js NEST)
// left data-armed and the armed label stuck after ARM_MS timeout, another guarded click, or a 409 merge refusal.
test('Push & Checks: merge button disarms after timeout, another guarded click, and 409 refusal', async () => {
  const { w, el } = showPush((b) => {
    b.unpushed = [{ issue: 7, card: 'c7', name: '#7', sha: SHA, since: '2026-12-30T10:00:00Z' }];
    b.fullTest = { command: true, why: null, running: null, last: null };
    b.landingPr = prObj();
    b.remoteCi = ci({ state: 'red' });
  });
  const mergeBtn = () => el.querySelector('[data-push="merge"] button[data-act="merge-pr"]');
  const pushNowBtn = () => el.querySelector('button[data-act="push-now"]');
  const assertDisarmed = (why, label = 'Merge the pull request') => {
    const b = mergeBtn();
    assert.equal(b.hasAttribute('data-armed'), false, `data-armed must clear after ${why}`);
    assert.equal(b.getAttribute('aria-pressed'), 'false', `aria-pressed must reset after ${why}`);
    assert.equal(b.textContent, label, `label must reset after ${why}`);
    assert.equal(el.querySelector('[data-push="merge"] .warn-note'), null, `warning must hide after ${why}`);
  };
  const armMerge = async () => {
    mergeBtn().click();
    await settle();
    assert.equal(mergeBtn().hasAttribute('data-armed'), true);
    assert.equal(mergeBtn().textContent, 'Click again to merge PR #418');
    assert.ok(el.querySelector('[data-push="merge"] .warn-note'));
  };

  // 1. Timeout disarm (ARM_MS = 5000ms)
  await armMerge();
  advance(w, 5000);
  await settle();
  assertDisarmed('ARM_MS timeout');

  // 2. Another guarded button click ("Push now")
  await armMerge();
  assert.equal(pushNowBtn().disabled, false);
  pushNowBtn().click();
  await settle();
  assert.equal(pushNowBtn().hasAttribute('data-armed'), true);
  assertDisarmed('clicking Push now');

  // 3. 409 merge refusal (PR stays open): the shared action feedback shows "Try again" with the reason beside it
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('required check failed') } };
  await armMerge();
  mergeBtn().click();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.action, 'merge-pr');
  assertDisarmed('409 merge refusal', 'Try again');
  assert.match(el.querySelector('[data-push="merge"] .af-why')?.textContent || '', /required check failed/);
});
