// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Live Floor -> Push & Checks remote checks (parts/board-push-view.js, parts/board-push.js):
// 4-tile KPI strip intact, PR/direct-main remote checks strip, unconfigured hiding, unknown SSH snapshots,
// GitHub links, Change in Rules navigation, unpushed commits beside SHA, multi-project red visibility,
// and two-click manual Merge warning in non-green states.
import assert from 'node:assert/strict';
import { deliver, cases, full, settle, advance } from './dashboard-view.helpers.mjs';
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

  // Failed on PR: View failed run link
  const r = showPush((b) => {
    b.landingPr = prObj();
    b.remoteCi = ci({ state: 'red', url: RUN_URL });
  });
  const rLink = r.el.querySelector('[data-push="merge"] .ci-strip a.ci-link');
  assert.equal(rLink.textContent, 'View failed run');
  assert.equal(rLink.getAttribute('href'), RUN_URL);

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
