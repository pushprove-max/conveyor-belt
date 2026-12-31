// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Needs You remote check warnings beside Merge PR (parts/needs-ask.js, parts/remote-ci.js)
// and 60s feed refresh redraws across Push & Checks, Release, and Needs You without a page reload.
import assert from 'node:assert/strict';
import { deliver, next, cases, full, settle } from './dashboard-view.helpers.mjs';
import { v2, shown, telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA = 'a3f9c21000000000000000000000000000000001';
const PR_URL = 'https://github.com/example/app/pull/418';
const RUN_URL = 'https://github.com/example/app/actions/runs/1002';
const REPO_URL = 'https://github.com/example/app';

const ci = (o = {}) => ({
  mode: 'on', sha: SHA, names: ['ci-gate'], state: 'red',
  reason: 'ci-gate failed', url: RUN_URL, checks: [], unpushed: 0, ...o,
});

function makePushNeed(remoteCi, extra = {}) {
  return {
    repo: 'sample', repoUrl: REPO_URL, card: 'c3-418', issue: 0, push: true,
    title: 'Push failed on main', reason: 'hook failed', since: '2026-12-30T10:00:00Z',
    unpushed: [{ issue: 1, card: 'c1' }],
    landingPr: { number: 418, url: PR_URL, cards: 1 },
    remoteCi,
    triage: { diag: 'Push failed.', recommended: { action: 'push-now', args: [] } },
    ...extra,
  };
}

// Bug caught: Needs You omitted the remote check warning or View failed run link beside Merge PR #418, or blocked merge-pr when checks were red.
test('Needs You shows remote check warning and View failed run beside Merge PR #418 and still sends merge-pr', async () => {
  const d = full();
  d.panels.needs.data.cards.blocked = [
    makePushNeed(ci({ state: 'red' })),
    makePushNeed(ci({ state: 'pending', url: 'https://github.com/example/app/actions/runs/1001' }), {
      card: 'c3-419', foreman: { note: 'Watching CI', ask: false, since: '2026-12-30T10:01:00Z' },
    }),
  ];
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  deliver(w, d);

  const pushRow = w.document.querySelector('.needs-deck-canvas [data-group="pushes"] .ops-item');
  assert.ok(pushRow, 'push failure row must be rendered');
  const warn = pushRow.querySelector('.ci-merge-warn');
  assert.ok(warn, 'remote check warning strip must appear beside Merge PR #418');
  assert.equal(warn.dataset.ci, 'red');
  assert.match(warn.textContent, /Remote checks failed/);
  assert.match(warn.textContent, /ci-gate failed on a3f9c21\./);
  assert.match(warn.textContent, /GitHub blocks this only if the check is required there\./);
  const link = warn.querySelector('a.ci-link');
  assert.equal(link.textContent, 'View failed run');
  assert.equal(link.getAttribute('href'), RUN_URL);
  const mergeBtn = [...warn.querySelectorAll('button')].find((b) => b.textContent === 'Merge PR #418');
  assert.ok(mergeBtn && !mergeBtn.disabled, 'Merge PR #418 must stay enabled');

  // Foreman-owned push row also renders the compact warning beside Merge PR #418.
  const fmRow = w.document.querySelector('.needs-deck-canvas [data-group="foremanHas"] .ops-item');
  assert.ok(fmRow?.querySelector('.ci-merge-warn'), 'foremanHas push row must show remote check warning');
  assert.equal(fmRow.querySelector('.ci-merge-warn').dataset.ci, 'pending');
  assert.equal(fmRow.querySelector('.ci-merge-warn a.ci-link').textContent, 'View run');

  mergeBtn.click();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.action, 'merge-pr');
  assert.deepEqual(w.posts[0].body.args, ['418']);
});

// Bug caught: green/off/unconfigured remote checks still rendered a warning strip beside Merge PR in Needs You.
test('Needs You omits remote check warning when checks are green, off, unconfigured, or none', () => {
  for (const remoteCi of [ci({ state: 'green' }), { mode: 'off' }, { mode: 'unconfigured' }, ci({ state: 'none', sha: '' })]) {
    const d = full();
    d.panels.needs.data.cards.blocked = [makePushNeed(remoteCi)];
    const w = v2({ query: '?tab=overview', open: ['needs'] });
    deliver(w, d);
    const pushRow = w.document.querySelector('.needs-deck-canvas [data-group="pushes"] .ops-item');
    assert.equal(pushRow.querySelector('.ci-merge-warn'), null);
    assert.ok([...pushRow.querySelectorAll('button')].some((b) => b.textContent === 'Merge PR #418'));
  }
});

// Bug caught: the row of a check still red after two landed fixes gave the address of its run as plain text, not a link.
test('Needs You links the run of a check that stayed red after its fix cards', () => {
  const d = full();
  d.panels.needs.data.entries = {
    ...d.panels.needs.data.entries,
    remoteCi: [{ repo: 'sample', check: 'ci-gate', title: 'Remote check ci-gate is still red after 2 landed fixes', reason: `No third fix card was filed. Failed run: ${RUN_URL}`, url: RUN_URL, sha: SHA, card: 'c1', since: '2026-12-30T10:00:00Z', landedInRow: 2 }],
  };
  d.panels.needs.data.kinds = [...(d.panels.needs.data.kinds || []).filter((k) => k.kind !== 'remoteCi'), { kind: 'remoteCi', title: 'Remote checks failing' }];
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  deliver(w, d);
  const reason = w.document.querySelector('[data-group="remoteCi"] li .reason');
  assert.equal(reason?.textContent, `No third fix card was filed. Failed run: ${RUN_URL}`);
  assert.equal(reason.querySelector('a')?.getAttribute('href'), RUN_URL, reason.outerHTML);
});

// Bug caught: after the 60s feed refresh runs with a new snapshot, Push & Checks, Release, or Needs You kept stale remote check state.
test('60s refresh redraws Push & Checks, Release, and Needs You with updated remote check state', () => {
  const mkSnap = (state, url, runName) => {
    const d = full();
    const remoteCi = ci({ state, url, names: [runName] });
    const b = d.panels.board.data;
    b.repoUrl = REPO_URL;
    b.landingPr = { number: 418, url: PR_URL, cards: 2, merge: null };
    b.remoteCi = remoteCi;
    d.panels.release.data.records[0].remoteCi = remoteCi;
    d.panels.release.data.records[0].url = REPO_URL;
    Object.assign(d.panels.release.data.records[0].release, { releases: true, tag: 'v1.23.0', next: '1.24.0', head: SHA, commits: 2, drafts: [], written: ['1.24.0'] });
    d.panels.release.data.records[0].suites = [];
    d.panels.needs.data.cards.blocked = [makePushNeed(remoteCi)];
    return d;
  };

  const w = v2({ query: '?tab=overview&view=push', open: ['needs'] });
  deliver(w, mkSnap('red', RUN_URL, 'ci-gate'));
  assert.equal(shown(w, 'board-push').querySelector('[data-push="merge"] .ci-strip').dataset.ci, 'red');
  assert.equal(w.document.querySelector('.needs-deck-canvas [data-group="pushes"] .ci-merge-warn').dataset.ci, 'red');

  // Successive snapshot after 60s refresh: red -> pending
  next(w, mkSnap('pending', 'https://github.com/example/app/actions/runs/1009', 'ci-gate'));
  const pushStrip2 = shown(w, 'board-push').querySelector('[data-push="merge"] .ci-strip');
  assert.equal(pushStrip2.dataset.ci, 'pending');
  assert.equal(pushStrip2.querySelector('a.ci-link').textContent, 'View run');
  const needWarn2 = w.document.querySelector('.needs-deck-canvas [data-group="pushes"] .ci-merge-warn');
  assert.equal(needWarn2.dataset.ci, 'pending');
  assert.equal(needWarn2.querySelector('a.ci-link').textContent, 'View run');

  // Release view redraws updated remote check state on successive snapshots without reload.
  const wRel = telemetryPage('release');
  deliver(wRel, mkSnap('red', RUN_URL, 'ci-gate'));
  assert.equal(wRel.document.getElementById('panel-release').querySelector('.ci-strip').dataset.ci, 'red');
  next(wRel, mkSnap('green', 'https://github.com/example/app/actions/runs/1010', 'ci-gate'));
  const relStrip = wRel.document.getElementById('panel-release').querySelector('.ci-strip');
  assert.equal(relStrip.dataset.ci, 'green');
  assert.equal(relStrip.querySelector('a.ci-link').getAttribute('href'), 'https://github.com/example/app/actions/runs/1010');

  // Green clears the Needs You merge warning without reload.
  next(w, mkSnap('green', 'https://github.com/example/app/actions/runs/1010', 'ci-gate'));
  assert.equal(w.document.querySelector('.needs-deck-canvas [data-group="pushes"] .ci-merge-warn'), null);
  assert.equal(shown(w, 'board-push').querySelector('[data-push="merge"] .ci-strip').dataset.ci, 'green');
});
