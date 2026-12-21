// SPDX-License-Identifier: Apache-2.0
// Real jsdom rendering test verifying issueKey ("ENG-42"), custom issueUrl (GitLab "/-/issues/42"), and null issueUrl
// in Needs You (panels/needs.js), Landed (panels/landed.js), and Health (panels/health.js) without hardcoding /issues/.
import assert from 'node:assert/strict';
import { cases, full, deliver, panel } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug caught: Needs You, Landed, and Health hardcoded `${repoUrl}/issues/${n}` and `#${n}`, dropping issueKey/issueUrl
// or rendering broken links when issueUrl is null (offline local tracker).
test('tracker keys and URLs render in Needs You, Landed, and Health without hardcoding /issues/', async () => {
  const glUrl = 'https://gitlab.example.com/grp/proj/-/issues/42';
  const glFixUrl = 'https://gitlab.example.com/grp/proj/-/issues/99';
  const data = full();
  data.panels.needs.data.cards = { waiting: [], blocked: [], before: [], pipeline: [], farDeps: [], asks: [], opened: [] };
  data.panels.needs.data.decisions = [];
  data.panels.needs.data.decisionsError = null;
  data.panels.needs.data.tests = [];
  data.panels.needs.data.engines = [];
  data.panels.needs.data.testRules = [];
  data.panels.needs.data.prices = [];
  data.panels.needs.data.unserved = [];
  data.panels.needs.data.entries = {};
  data.panels.needs.data.retrying = [
    { repo: 'proj', card: 'c1', issue: 42, fix: 99, fixKey: 'ENG-99', fixUrl: glFixUrl, repoUrl: 'https://github.com/o/r' },
    { repo: 'loc', card: 'c2', issue: 7, fix: 8, fixKey: 'LOC-8', fixUrl: null, repoUrl: 'https://github.com/o/r' },
  ];

  data.panels.landed.data.cards = [
    {
      repo: 'proj',
      repoUrl: 'https://github.com/o/r',
      card: 'c-gl',
      issue: 42,
      issueKey: 'ENG-42',
      issueUrl: glUrl,
      url: glUrl,
      title: 'GitLab card',
      step: 'landed',
      pushed: true,
      time: data.updatedAt,
      rounds: [{ round: 1, verdict: 'NO-GO', counts: { P1: 0, P2: 0, P3: 1 } }],
      followups: [99],
      followupKey: 'ENG-99',
      followupUrl: glFixUrl,
      track: { at: null, label: null, steps: [] },
    },
    {
      repo: 'loc',
      repoUrl: 'https://github.com/o/r',
      card: 'c-loc',
      issue: 7,
      issueKey: 'LOC-7',
      issueUrl: null,
      url: null,
      title: 'Local card',
      step: 'landed',
      pushed: true,
      time: data.updatedAt,
      rounds: [{ round: 1, verdict: 'NO-GO', counts: { P1: 0, P2: 0, P3: 1 } }],
      followups: [8],
      followupKey: 'LOC-8',
      followupUrl: null,
      track: { at: null, label: null, steps: [] },
    },
  ];
  data.panels.landed.data.count = 2;

  data.panels.health.data.records = [{
    ...data.panels.health.data.records[0],
    repo: 'proj',
    repoUrl: 'https://github.com/o/r',
    trackerType: 'gitlab',
    trackerHealth: { type: 'gitlab', ok: true, reached: true, why: null, readAt: '1' },
  }];

  const w = v2({ tab: 'overview', open: ['needs', 'landed', 'health'] });
  const origFetch = w.fetch;
  let resolveWork;
  const workDone = new Promise((res) => { resolveWork = res; });
  w.fetch = (url, ...rest) => {
    if (String(url).includes('work')) {
      return Promise.resolve({
        ok: true,
        status: 200,
        json: async () => ({
          groups: [
            { project: 'proj', issue: 42, issueKey: 'ENG-42', issueUrl: glUrl, step: 'build', cpu: 10, closed: false, processes: [] },
            { project: 'loc', issue: 7, issueKey: 'LOC-7', issueUrl: null, step: 'build', cpu: 5, closed: false, processes: [] },
          ],
          other: [],
        }),
      }).finally(() => queueMicrotask(resolveWork));
    }
    return origFetch ? origFetch(url, ...rest) : Promise.resolve({ ok: false, status: 404, json: async () => ({}) });
  };
  deliver(w, data);

  // Needs You retrying fix cards: ENG-99 links to GitLab /-/issues/99; LOC-8 is a span with no broken link.
  const needsEl = panel(w, 'needs');
  const needsLink = needsEl.querySelector(`a[href="${glFixUrl}"]`);
  assert.ok(needsLink && needsLink.textContent === 'ENG-99', `Needs You missing ENG-99 link: ${needsEl.innerHTML}`);
  const needsLocal = Array.from(needsEl.querySelectorAll('span.fact-id')).find((el) => el.textContent === 'LOC-8');
  assert.ok(needsLocal, `Needs You missing LOC-8 span: ${needsEl.innerHTML}`);
  assert.equal(needsEl.querySelector('a[href*="/issues/8"]'), null, 'Needs You emitted broken /issues/8 link for null fixUrl');

  // Switch to the landed view so panel-landed draws eagerly (not deferred as an off-screen skeleton).
  w.history.replaceState(null, '', '?tab=overview&view=landed');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  const landedEl = panel(w, 'landed');
  const landedGl = landedEl.querySelector(`a.issue[href="${glUrl}"]`);
  assert.ok(landedGl && landedGl.textContent === 'ENG-42', `Landed missing ENG-42 link: ${landedEl.innerHTML}`);
  const landedFu = landedEl.querySelector(`a.follow-chip[href="${glFixUrl}"]`);
  assert.ok(landedFu, `Landed missing follow-up link ${glFixUrl}: ${landedEl.innerHTML}`);
  const landedLoc = Array.from(landedEl.querySelectorAll('span.issue')).find((el) => el.textContent === 'LOC-7');
  assert.ok(landedLoc, `Landed missing LOC-7 span: ${landedEl.innerHTML}`);
  assert.equal(landedEl.querySelector('a[href*="/issues/7"]'), null, 'Landed emitted broken /issues/7 link for null issueUrl');

  // Switch to the health view so panel-health redraws when the work fetch finishes.
  w.history.replaceState(null, '', '?tab=overview&view=health');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  const healthEl = panel(w, 'health');
  const workDet = healthEl.querySelector('details.work-now');
  assert.ok(workDet, `Health missing details.work-now: ${healthEl.innerHTML}`);
  workDet.open = true;
  workDet.dispatchEvent(new w.Event('toggle'));
  await workDone;
  await new Promise((r) => setImmediate(r));
  const hLink = healthEl.querySelector(`a[href="${glUrl}"]`);
  assert.ok(hLink && hLink.textContent === 'ENG-42', `Health missing ENG-42 link: ${healthEl.innerHTML}`);
  const hLocal = Array.from(healthEl.querySelectorAll('span.fact-id')).find((el) => el.textContent === 'LOC-7');
  assert.ok(hLocal, `Health missing LOC-7 span: ${healthEl.innerHTML}`);
  assert.equal(healthEl.querySelector('a[href*="/issues/7"]'), null, 'Health emitted broken /issues/7 link for null issueUrl');
});
