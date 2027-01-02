// SPDX-License-Identifier: Apache-2.0
// Unit tests for shared GitHub Actions view model (parts/github-runs.js, globalThis.DASH_GITHUB_RUNS).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const remoteCiSrc = readFileSync(new URL('../../dashboard/parts/remote-ci.js', import.meta.url), 'utf8');
const runsSrc = readFileSync(new URL('../../dashboard/parts/github-runs.js', import.meta.url), 'utf8');

function loadRuns({ withRemoteCi = true } = {}) {
  // Bare context with zero DOM globals (no document, window, Element, HTMLElement).
  const ctx = {};
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  if (withRemoteCi) vm.runInContext(remoteCiSrc, ctx);
  vm.runInContext(runsSrc, ctx);
  return ctx.DASH_GITHUB_RUNS;
}

const plain = (v) => JSON.parse(JSON.stringify(v));
const G = loadRuns();
const SHA = 'a3f9c21000000000000000000000000000000001';
const SHA2 = 'b4e8d12000000000000000000000000000000002';
const REPO_URL = 'https://github.com/example/app';
const RUN_URL = 'https://github.com/example/app/actions/runs/1002';
const RUN_URL_2 = 'https://github.com/example/app/actions/runs/1003';
const RUN_URL_3 = 'https://github.com/example/app/actions/runs/1004';
const NOW = Date.parse('2027-01-01T12:00:00Z');
const isoAt = (ms) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');

// Bug caught: missing DASH_REMOTE_CI silently bypassed httpsUrl() validation instead of failing loudly.
test('DASH_GITHUB_RUNS runs with zero DOM globals and fails loudly when DASH_REMOTE_CI is missing', () => {
  assert.equal(typeof G.collect, 'function');
  assert.equal(typeof G.bandItems, 'function');
  assert.equal(typeof G.cardInline, 'function');
  assert.equal(typeof G.deployOf, 'function');
  assert.equal(typeof G.deployState, 'function');
  assert.equal(typeof G.pushInline, 'function');
  assert.deepEqual(plain(G.bandItems([], NOW)), []);
  assert.deepEqual(plain(G.bandItems(G.collect({}, NOW), NOW)), []);
  const bare = loadRuns({ withRemoteCi: false });
  assert.throws(
    () => bare.cardInline({ step: 'github' }, { github: { workflow: 'ci.yml', commit: SHA, url: RUN_URL } }),
    /DASH_REMOTE_CI is not loaded/,
  );
  assert.throws(
    () => bare.pushInline({ mode: 'on', state: 'pending', sha: SHA, names: ['ci'] }, null, REPO_URL),
    /DASH_REMOTE_CI is not loaded/,
  );
});

// Bug caught: null fixRound printed "Fix null of 3.", fabricated a SHA when absent, or allowed non-https links.
test('cardInline and collect handle per-card checks, null job counts, null fixRound, and link sanitization', () => {
  const liveRun = {
    github: { workflow: 'build.yml', commit: SHA, url: RUN_URL, startedAt: isoAt(NOW - 60000), jobs: null },
  };
  const inline = G.cardInline({ step: 'github', card: 'c-1' }, liveRun);
  assert.equal(inline.before, 'build.yml on a3f9c21');
  assert.equal(inline.after, 'job count not read · uses no place on the belt');
  assert.equal(inline.url, RUN_URL);

  const badUrl = G.cardInline({ step: 'github' }, {
    github: { workflow: 'build.yml', commit: SHA, url: 'javascript:alert(1)', startedAt: null, jobs: { done: 1, of: 2 } },
  });
  assert.equal(badUrl.url, '');
  assert.equal(badUrl.after, 'GitHub has not listed the run yet · uses no place on the belt');

  const noCommit = G.cardInline({ step: 'github' }, { github: { workflow: 'build.yml', commit: '', url: '', startedAt: null, jobs: null } });
  assert.equal(noCommit.before, 'build.yml waits for its turn on GitHub');

  const nullRound = G.cardInline({
    step: 'fix',
    githubFix: { workflow: 'build.yml', job: 'linux', jobStep: 'test', fixRound: null, fixRounds: 3, url: 'http://insecure.example/run' },
  }, null);
  assert.equal(nullRound.before, 'build.yml failed: the job linux stopped at "test". A fix session has the log.');
  assert.equal(nullRound.url, '');

  const items = G.collect({
    repo: 'app',
    cards: [
      { card: 'c-1', issue: 12, step: 'github', live: liveRun },
      { card: 'c-2', issue: 13, step: 'fix', githubFix: { workflow: 'ci.yml', job: null, jobStep: null, fixRound: null, fixRounds: null, url: RUN_URL_2 } },
    ],
    githubJobs: [
      { purpose: 'card', kind: 'card-check', state: 'skipped', runId: '1009', endedAt: isoAt(NOW - 599000), url: RUN_URL_3 },
    ],
  }, NOW);
  assert.equal(items.length, 3);
  assert.equal(items[0].jobs, null);
  assert.equal(items[0].label, 'build.yml · running · a3f9c21');
  assert.equal(items[1].sha, '');
  assert.equal(items[1].fixRound, null);
  assert.equal(items[2].state, 'skipped');
  assert.equal(G.bandItems(items, NOW).length, 3);

  // Active card check label carries live.github.jobs counts for both Pulse bands (E8).
  const withJobs = G.collect({
    repo: 'app',
    cards: [{ card: 'c-1', issue: 12, step: 'github', live: { github: { workflow: 'build.yml', commit: SHA, url: RUN_URL, jobs: { done: 1, of: 2 } } } }],
  }, NOW);
  assert.equal(withJobs[0].label, 'build.yml · running · a3f9c21 · 1 of 2 jobs done');
});

// Bug caught: open deploy marked a passed GHA suite as running, or treated machine.done as excluding failed machines.
test('GHA actions suite derives state separately from parent release and reflects done including failed', () => {
  const items = G.collect({
    repo: 'app',
    suites: [{
      kind: 'release',
      version: '2.1.0',
      sha: SHA,
      since: isoAt(NOW - 300000),
      ended: null,
      state: 'running',
      suiteResult: 'passed',
      suiteEnded: isoAt(NOW - 60000),
      coverage: 'running',
      prep: { active: true },
      rerun: { round: 2, done: 1, total: 2 },
      files: { done: 10, of: 12, failed: ['a.test.sh'] },
      machine: { kind: 'actions', run: 5001, url: RUN_URL, machines: 8, done: 6, running: 2, failed: 1 },
      deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, conveyorRun: 'release-2.1.0-1', runId: '5002', url: RUN_URL, status: 'running', done: 1, of: 2, startedAt: Math.floor((NOW - 30000) / 1000), ended: null },
    }],
  }, NOW);
  const suite = items.find((x) => x.kind === 'suite');
  const dep = items.find((x) => x.kind === 'deploy');
  assert.equal(suite.state, 'passed');
  assert.equal(suite.parentState, 'running');
  assert.equal(suite.parentOpen, true);
  assert.equal(suite.machines.done, 6);
  assert.equal(suite.machines.failed, 1);
  assert.equal(suite.machines.passed, 5);
  assert.equal(suite.machines.doneIncludesFailed, true);
  assert.deepEqual(plain(suite.files), { done: 10, of: 12, failed: ['a.test.sh'] });
  assert.equal(suite.coverage, 'running');
  assert.deepEqual(plain(suite.prep), { active: true });
  assert.deepEqual(plain(suite.rerun), { round: 2, done: 1, total: 2 });
  assert.match(suite.label, /10 of 12 files \(1 failed\)/);
  assert.match(suite.label, /6 of 8 machines done \(1 failed\), 2 running/);
  assert.match(suite.label, /rerun 2: 1 of 2/);
  assert.match(suite.label, /coverage running/);
  assert.match(suite.label, /prep concurrent/);
  assert.equal(dep.state, 'running');
  assert.equal(G.bandItems(items, NOW).length, 2);
});

// Bug caught: timed out, unverified, cancelled, reused, or stopped-parent deploy records lost their labels or states.
test('deployOf and deployState preserve timed out, unverified, cancelled, reused, and stopped-parent unknown', () => {
  const startSec = Math.floor((NOW - 120000) / 1000);
  const endIso = isoAt(NOW - 60000);
  const timedOut = G.deployOf({
    ended: endIso,
    deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, conveyorRun: 'r-1', status: 'timed out', startedAt: startSec, ended: endIso, done: 1, of: 3, job: 'prod', step: 'smoke', url: RUN_URL },
  });
  assert.equal(timedOut.label, 'Timed out');
  assert.equal(timedOut.secs, 60);
  assert.equal(timedOut.stoppedParent, false);
  assert.equal(G.deployState(timedOut, { why: [], workflow: 'deploy.yml' }).chip, 'Deployment test timed out');

  const unverified = G.deployOf({
    ended: endIso,
    deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'unverified', startedAt: startSec, ended: endIso, url: 'http://bad' },
  });
  assert.equal(unverified.label, 'Not verified');
  assert.equal(unverified.url, '');
  assert.equal(G.deployState(unverified, { why: [], workflow: 'deploy.yml' }).fix, true);

  const cancelled = G.deployOf({
    ended: endIso,
    deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'cancelled', startedAt: startSec, ended: endIso, url: RUN_URL },
  });
  assert.equal(cancelled.label, 'Cancelled');

  const reused = G.deployOf({
    ended: endIso,
    deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'passed', reused: true, startedAt: startSec, ended: endIso, url: RUN_URL },
  });
  assert.equal(reused.reused, true);
  assert.equal(G.deployState(reused, { why: [], moved: false, workflow: 'deploy.yml' }).state, 'done');

  const stoppedParent = G.deployOf({
    ended: endIso,
    deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'running', startedAt: startSec, ended: null, url: RUN_URL },
  });
  assert.equal(stoppedParent.running, false);
  assert.equal(stoppedParent.stoppedParent, true);
  assert.equal(stoppedParent.label, 'Not known');
  const collected = G.collect({ repo: 'app', suites: [{ version: '1.0.0', ended: endIso, deploy: { workflow: 'deploy.yml', sha: SHA, status: 'running', startedAt: startSec, ended: null, url: RUN_URL } }] }, NOW);
  assert.equal(collected[0].state, 'unknown');
  assert.match(collected[0].label, /Not known/);

  // Bug caught: running and passed deployment tests were labeled "Not known" in Pulse bands.
  const activeDep = G.collect({ repo: 'app', suites: [{ version: '1.0.0', ended: null, deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'running', startedAt: startSec, ended: null, url: RUN_URL } }] }, NOW);
  assert.equal(activeDep[0].state, 'running');
  assert.match(activeDep[0].label, /running/);
  assert.doesNotMatch(activeDep[0].label, /Not known/);
  const passedDep = G.collect({ repo: 'app', suites: [{ version: '1.0.0', ended: endIso, deploy: { workflow: '.github/workflows/deploy.yml', sha: SHA, status: 'passed', startedAt: startSec, ended: endIso, url: RUN_URL } }] }, NOW);
  assert.equal(passedDep[0].state, 'passed');
  assert.match(passedDep[0].label, /Passed/);
  assert.doesNotMatch(passedDep[0].label, /Not known/);
});

// Bug caught: idle green remoteCi polluted the band, or completion ages were fabricated for remote CI.
test('pushInline keeps idle green inline-only and surfaces pending/red/missing/unavailable with landingParent and repair', () => {
  const green = G.pushInline({ mode: 'on', state: 'green', sha: SHA, names: ['ci'], checks: [], reason: '', url: RUN_URL, unpushed: 0 }, undefined, REPO_URL);
  assert.equal(green.inBand, false);
  assert.equal(green.endedAt, null);
  assert.equal(green.warning, null);
  assert.deepEqual(Array.from(G.bandItems(G.collect({ repo: 'app', repoUrl: REPO_URL, remoteCi: { mode: 'on', state: 'green', sha: SHA, names: ['ci'], checks: [], reason: '', url: RUN_URL } }, NOW), NOW)), []);

  for (const state of ['pending', 'red', 'missing', 'unavailable']) {
    const ci = {
      mode: 'on',
      state,
      sha: SHA,
      names: ['ci-gate'],
      checks: [{ name: 'ci-gate', state }],
      cards: 2,
      reason: state === 'unavailable' ? 'rate limit' : '',
      url: state === 'missing' ? '' : RUN_URL,
      landingParent: state === 'missing' ? { sha: SHA2, state: 'green', url: RUN_URL, identicalTree: true } : undefined,
      repair: state === 'red' ? { enabled: true, maxFixes: 2, checks: { 'ci-gate': { status: 'open', card: 'c-9', landedInRow: 0, needsYou: false, url: RUN_URL, reason: '' } } } : undefined,
    };
    const inline = G.pushInline(ci, () => ({ title: 'fix ci', chip: 'Building', tone: 'info' }), REPO_URL);
    assert.equal(inline.inBand, true, state);
    assert.equal(inline.endedAt, null, state);
    assert.equal(inline.cards, 2, state);
    assert.equal(inline.checks.length, 1, state);
    if (state === 'missing') assert.equal(inline.landingParent.sha, 'b4e8d12');
    if (state === 'red') assert.equal(inline.repair[0].card, 'c-9');
    assert.equal(G.bandItems(G.collect({ repo: 'app', repoUrl: REPO_URL, remoteCi: ci }, NOW), NOW).length, 1, state);
  }
});

// Bug caught: setup jobs, suite probes, or unknown future *-job.json kinds were dropped or hid their raw kind/state.
test('collect preserves setup runs, suite probe asOf timestamp, and unknown future *-job.json kinds/states', () => {
  const probeAt = isoAt(NOW - 30000);
  const items = G.collect({
    repo: 'app',
    githubJobs: {
      card: { purpose: 'card', kind: 'setup', state: 'running', step: 'test', adds: false, startedAt: isoAt(NOW - 10000), endedAt: null, url: RUN_URL },
      probe: { kind: 'probe', state: 'passed', asOf: probeAt, url: RUN_URL },
      future: { kind: 'canary-job', state: 'awaiting-quorum', startedAt: isoAt(NOW - 5000), url: RUN_URL },
      draft: { workflow: 'name: ignore-draft' },
    },
  }, NOW);
  assert.equal(items.length, 3);
  const setup = items.find((x) => x.kind === 'setup');
  const probe = items.find((x) => x.kind === 'probe');
  const future = items.find((x) => x.unknownKind);
  assert.equal(setup.state, 'running');
  assert.equal(probe.asOf, probeAt);
  assert.equal(probe.label, `Suite probe · passed (as of ${probeAt})`);
  // Bug caught: failed, running, and passed probes rendered identical labels hiding the probe state (E26).
  const failedProbe = G.collect({ repo: 'app', githubJobs: { probe: { kind: 'probe', state: 'failed', asOf: probeAt, url: RUN_URL } } }, NOW)[0];
  assert.equal(failedProbe.label, `Suite probe · failed (as of ${probeAt})`);
  assert.notEqual(failedProbe.label, probe.label);
  assert.equal(future.kind, 'canary-job');
  assert.equal(future.state, 'awaiting-quorum');
  assert.equal(future.label, 'canary-job · awaiting-quorum');
  assert.ok(G.bandItems(items, NOW).includes(future));
});

// Bug caught: identical run IDs or issue numbers across two repositories collided and dropped one project's run.
// Also catches duplicate failed card check when githubFix carries only the run URL and githubJobs carries the numeric runId.
test('collect deduplicates by repo + runId so multi-project runs never collide while same-repo duplicates collapse', () => {
  const items = G.collect({
    projects: [
      { repo: 'alpha', cards: [{ card: 'c-1', issue: 42, step: 'github', live: { github: { workflow: 'ci.yml', commit: SHA, runId: '7001', url: RUN_URL, jobs: { done: 0, of: 1 } } } }] },
      { repo: 'beta', cards: [{ card: 'c-1', issue: 42, step: 'github', live: { github: { workflow: 'ci.yml', commit: SHA2, runId: '7001', url: RUN_URL, jobs: { done: 1, of: 1 } } } }] },
      { repo: 'alpha', githubJobs: [{ purpose: 'card', kind: 'card-check', state: 'passed', runId: '7001', url: RUN_URL, endedAt: isoAt(NOW - 1000) }] },
      {
        repo: 'gamma',
        cards: [{ card: 'c-9', issue: 9, step: 'fix', githubFix: { workflow: 'ci.yml', job: 'test', jobStep: 'run', fixRound: 1, fixRounds: 3, url: 'https://github.com/example/gamma/actions/runs/8888' } }],
        githubJobs: [{ key: 'card:c-9', purpose: 'card', kind: 'card-check', state: 'failed', runId: '8888', url: 'https://github.com/example/gamma/actions/runs/8888', endedAt: isoAt(NOW - 1000), unresolved: true }],
      },
    ],
  }, NOW);
  assert.equal(items.length, 3);
  assert.deepEqual(plain(items.map((x) => x.repo).sort()), ['alpha', 'beta', 'gamma']);
  assert.equal(items.find((x) => x.repo === 'alpha').state, 'running');
  assert.equal(items.find((x) => x.repo === 'gamma').runId, '8888');
  assert.equal(items.find((x) => x.repo === 'gamma').fixRound, 1);
});

// Bug caught: completed runs expired early at 599s or lingered at 600s, a passed suite without suiteEnded
// stayed visible forever while a deploy ran or restarted its window from run.ended, or stale setup failures
// never expired after 24h. Every case runs through collect() normalization before bandItems().
test('bandItems expires normalized completed/skipped runs at 600s (visible at 599s), never restarts from deploy end, and caps setup failures at 24h', () => {
  const openDeploy = { workflow: 'deploy.yml', sha: SHA, status: 'running', startedAt: Math.floor((NOW - 120000) / 1000), ended: null, url: RUN_URL_2 };
  const suiteAt = (ageMs, extra = {}) => ({
    version: '2.0.0', sha: SHA, since: isoAt(NOW - 900000), ended: null, state: 'running',
    suiteResult: 'passed', suiteEnded: isoAt(NOW - ageMs),
    machine: { kind: 'actions', run: 6001, url: RUN_URL, done: 4, running: 0, failed: 0 },
    deploy: openDeploy,
    ...extra,
  });
  const at599 = G.collect({
    repo: 'app',
    suites: [suiteAt(599000)],
    githubJobs: [{ key: 'card:c-1', purpose: 'card', kind: 'card-check', state: 'skipped', runId: '1009', endedAt: isoAt(NOW - 599000), url: RUN_URL_3 }],
  }, NOW);
  const at600 = G.collect({
    repo: 'app',
    suites: [suiteAt(600000)],
    githubJobs: [{ key: 'card:c-1', purpose: 'card', kind: 'card-check', state: 'skipped', runId: '1009', endedAt: isoAt(NOW - 600000), url: RUN_URL_3 }],
  }, NOW);
  assert.deepEqual(plain(G.bandItems(at599, NOW).map((x) => x.kind)), ['suite', 'deploy', 'card-check']);
  assert.deepEqual(plain(G.bandItems(at600, NOW).map((x) => x.kind)), ['deploy']);

  // Missing suiteEnded on a passed suite with an open or newly ended deploy must not stay open or restart from run.ended.
  const missingEndOpen = G.collect({ repo: 'app', suites: [suiteAt(600000, { suiteEnded: null })] }, NOW);
  assert.deepEqual(plain(G.bandItems(missingEndOpen, NOW).map((x) => x.kind)), ['deploy']);
  const missingEndClosed = G.collect({
    repo: 'app',
    suites: [suiteAt(600000, { suiteEnded: null, ended: isoAt(NOW - 1000), state: 'passed', deploy: { ...openDeploy, status: 'passed', ended: isoAt(NOW - 1000) } })],
  }, NOW);
  assert.equal(missingEndClosed.find((x) => x.kind === 'suite').endedAt, null);
  assert.ok(!G.bandItems(missingEndClosed, NOW).some((x) => x.kind === 'suite'));

  // Concurrent release-prep attached under run.prep (from release/prep.json) surfaces as an active suite.
  const withPrep = G.collect({
    repo: 'app',
    suites: [suiteAt(700000, {
      prep: {
        kind: 'release', step: 'release-prep', version: '2.1.0', sha: SHA2, since: isoAt(NOW - 30000),
        ended: null, state: 'running', machine: { kind: 'actions', run: 6002, url: RUN_URL_3, done: 1, running: 2, failed: 0 },
      },
    })],
  }, NOW);
  const prepSuite = G.bandItems(withPrep, NOW).find((x) => x.kind === 'suite' && x.runId === '6002' && x.state === 'running');
  assert.ok(prepSuite);
  assert.match(prepSuite.label, /prep suite 2\.1\.0/);

  // Bug caught: before dispatch hoststart() writes machine.kind === 'actions' with no run ID, so release.suites()
  // carrying the same concurrent prep under both run.prep and its own entry produced duplicate prep:/suite: items.
  const preDispatchPrep = {
    kind: 'release', step: 'release-prep', version: '2.1.0', sha: SHA2, since: isoAt(NOW - 10000),
    ended: null, state: 'running', machine: { kind: 'actions', name: 'actions', target: null, dir: null, lease: null, step: 'start', secs: {}, reason: null },
  };
  const preDispatchDup = G.collect({
    repo: 'app',
    suites: [
      { kind: 'release', step: 'release', version: '2.0.0', sha: SHA, since: isoAt(NOW - 60000), ended: null, state: 'running', deploy: openDeploy, prep: preDispatchPrep },
      preDispatchPrep,
    ],
  }, NOW);
  const preDispatchSuites = G.bandItems(preDispatchDup, NOW).filter((x) => x.kind === 'suite');
  assert.deepEqual(plain(preDispatchSuites.map((x) => x.runId)), ['prep:2.1.0:b4e8d12']);
  assert.equal(preDispatchSuites[0].prep, true);
  // Release and concurrent prep sharing version and sha before dispatch must remain distinct.
  const sameShaPrep = { ...preDispatchPrep, version: '2.0.0', sha: SHA };
  const sameShaItems = G.collect({
    repo: 'app',
    suites: [
      { kind: 'release', step: 'release', version: '2.0.0', sha: SHA, since: isoAt(NOW - 60000), ended: null, state: 'running', machine: { kind: 'actions', step: 'start' }, deploy: openDeploy, prep: sameShaPrep },
      sameShaPrep,
    ],
  }, NOW);
  assert.deepEqual(plain(G.bandItems(sameShaItems, NOW).filter((x) => x.kind === 'suite').map((x) => x.runId)), ['suite:2.0.0:a3f9c21', 'prep:2.0.0:a3f9c21']);

  const setupItems = G.collect({
    repo: 'app',
    githubJobs: [
      { key: 'card', purpose: 'card', kind: 'setup', state: 'failed', runId: 'fresh', endedAt: isoAt(NOW - (24 * 60 * 60 * 1000 - 1000)), url: RUN_URL },
      { key: 'deploy', purpose: 'deploy', kind: 'setup', state: 'failed', runId: 'stale', endedAt: isoAt(NOW - 24 * 60 * 60 * 1000), url: RUN_URL_2 },
    ],
  }, NOW);
  assert.deepEqual(plain(G.bandItems(setupItems, NOW).map((x) => x.runId)), ['job:card:fresh']);

  // Bug caught: resolved card-check failures were forced back to unresolved and lingered forever past 600s.
  const resolved599 = G.collect({
    repo: 'app',
    githubJobs: [{ key: 'card:c-res', purpose: 'card', kind: 'card-check', state: 'failed', runId: '9101', endedAt: isoAt(NOW - 599000), unresolved: false, url: RUN_URL }],
  }, NOW);
  const resolved600 = G.collect({
    repo: 'app',
    githubJobs: [{ key: 'card:c-res', purpose: 'card', kind: 'card-check', state: 'failed', runId: '9101', endedAt: isoAt(NOW - 600000), unresolved: false, url: RUN_URL }],
  }, NOW);
  assert.equal(resolved599[0].unresolved, false);
  assert.equal(G.bandItems(resolved599, NOW).length, 1);
  assert.equal(G.bandItems(resolved600, NOW).length, 0);
  assert.equal(G.expiresAtMs(resolved599[0]), NOW + 1000);
});

// Bug caught: older remote SSH snapshots carrying CI under health.remoteCi dropped remote check warnings.
test('collect reads health.remoteCi fallback on older remote snapshots lacking top-level remoteCi', () => {
  const items = G.collect({
    repo: 'legacy-ssh',
    repoUrl: REPO_URL,
    health: { remoteCi: { mode: 'on', state: 'pending', sha: SHA, names: ['ci-gate'], checks: [], reason: '', url: RUN_URL } },
  }, NOW);
  assert.equal(items.length, 1);
  assert.equal(items[0].kind, 'remote-ci');
  assert.equal(items[0].state, 'pending');
  assert.equal(G.bandItems(items, NOW).length, 1);
});

// Bug caught: older SSH snapshots omitting githubJobs broke rendering of the other flows,
// or hid a freshly passed release-prep suite that has ended but no deploy or suiteEnded.
test('collect handles older snapshots lacking githubJobs cleanly', () => {
  const items = G.collect({
    repo: 'legacy',
    repoUrl: REPO_URL,
    cards: [{ card: 'c-1', step: 'github', live: { github: { workflow: 'ci.yml', commit: SHA, url: RUN_URL, jobs: { done: 1, of: 2 } } } }],
    suites: [{ version: '1.0.0', sha: SHA, ended: null, state: 'running', machine: { kind: 'actions', run: 90, done: 1, running: 1, failed: 0 }, deploy: { workflow: 'deploy.yml', sha: SHA, status: 'running', startedAt: Math.floor(NOW / 1000), ended: null, url: RUN_URL_2 } }],
    remoteCi: { mode: 'on', state: 'pending', sha: SHA, names: ['ci'], checks: [], reason: '', url: RUN_URL_3 },
  }, NOW);
  assert.deepEqual(plain(items.map((x) => x.kind)), ['card-check', 'suite', 'deploy', 'remote-ci']);

  const legacyPassed599 = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release-prep', version: '1.1.0', sha: SHA, suiteResult: 'passed', ended: isoAt(NOW - 599000), state: 'passed', machine: { kind: 'actions', run: 91, done: 2, running: 0, failed: 0 } }],
  }, NOW);
  assert.equal(legacyPassed599[0].endedAt, isoAt(NOW - 599000));
  assert.equal(G.bandItems(legacyPassed599, NOW).length, 1);
  assert.equal(G.bandItems(legacyPassed599, NOW + 1000).length, 0);

  // Bug caught: an older host's release copying an expired release-prep pass without suiteEnded or deploy
  // used the new release's ended timestamp and showed the expired suite again.
  const legacyRelease = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release', version: '1.1.0', sha: SHA, suiteResult: 'passed', ended: isoAt(NOW - 1000), state: 'released', machine: { kind: 'actions', run: 92, done: 2, running: 0, failed: 0 } }],
  }, NOW);
  assert.equal(legacyRelease[0].endedAt, null);
  assert.equal(G.bandItems(legacyRelease, NOW).length, 0);

  // Bug caught: an older host's release that ran its own passing suite (writes timedout: []) with no deploy or
  // suiteEnded was hidden immediately instead of honoring the 600s visibility window from ended (E22).
  const legacyOwnRelease = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release', version: '1.1.1', sha: SHA, suiteResult: 'passed', timedout: [], ended: isoAt(NOW - 599000), state: 'released', machine: { kind: 'actions', run: 93, done: 2, running: 0, failed: 0 } }],
  }, NOW);
  assert.equal(legacyOwnRelease[0].endedAt, isoAt(NOW - 599000));
  assert.equal(G.bandItems(legacyOwnRelease, NOW).length, 1);
  assert.equal(G.bandItems(legacyOwnRelease, NOW + 1000).length, 0);

  // Bug caught (E22): an older SSH host running its own passing suite followed by an 11-min release.after command
  // leaves run.ended null at 599s and writes run.ended 11m later; wholerun()'s fullTest.runs entry carries the real
  // suite end time so the pass shows at 599s, expires at 600s, and does not reappear when release.after finishes.
  const suiteStart = isoAt(NOW - 900000);
  const suiteEnd = isoAt(NOW - 599000);
  const fullTestRuns = [{ kind: 'release', started: suiteStart, sha: SHA, state: 'passed', time: suiteEnd }];
  const legacyAfterOpen = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release', version: '1.1.2', sha: SHA, suiteResult: 'passed', timedout: [], suiteStarted: suiteStart, ended: null, state: 'running', machine: { kind: 'actions', run: 94, done: 2, running: 0, failed: 0 } }],
    fullTestRuns,
  }, NOW);
  assert.equal(legacyAfterOpen[0].endedAt, suiteEnd);
  assert.equal(G.bandItems(legacyAfterOpen, NOW).length, 1);
  assert.equal(G.bandItems(legacyAfterOpen, NOW + 1000).length, 0);
  const legacyAfterClosed = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release', version: '1.1.2', sha: SHA, suiteResult: 'passed', timedout: [], suiteStarted: suiteStart, ended: isoAt(NOW + 61000), state: 'released', machine: { kind: 'actions', run: 94, done: 2, running: 0, failed: 0 } }],
    fullTestRuns,
  }, NOW + 61000);
  assert.equal(legacyAfterClosed[0].endedAt, suiteEnd);
  assert.equal(G.bandItems(legacyAfterClosed, NOW + 61000).length, 0);

  // Bug caught (E22): when an older host has neither suiteEnded nor a fullTest.runs entry while its own passing
  // release is still open (ended: null), keep it visible rather than hiding a fresh pass immediately.
  const legacyOwnOpenUnknown = G.collect({
    repo: 'legacy',
    suites: [{ kind: 'release', step: 'release', version: '1.1.3', sha: SHA, suiteResult: 'passed', timedout: [], ended: null, state: 'running', machine: { kind: 'actions', run: 95, done: 2, running: 0, failed: 0 } }],
  }, NOW);
  assert.equal(legacyOwnOpenUnknown[0].endedAt, null);
  assert.equal(legacyOwnOpenUnknown[0].endedUnknown, true);
  assert.equal(G.bandItems(legacyOwnOpenUnknown, NOW).length, 1);

  // Bug caught (E29): timeout blocks from card_github_jobs pass runId: null and url; jobItemsOf extracts runId via actionsRunId().
  const tmoFromUrl = G.collect({
    repo: 'app',
    githubJobs: [{ key: 'card:c-tmo', purpose: 'card', kind: 'card-check', state: 'timed out', runId: null, url: 'https://github.com/example/app/actions/runs/77', unresolved: true }],
  }, NOW);
  assert.equal(tmoFromUrl[0].runId, '77');
});

// Bug caught (E1): main's health.githubJobs object shape ({jobs, probe, cardChecks}) was misread as keyed map entries,
// treating jobs/cardChecks arrays as single jobs and losing dispatched probe state and cardChecks result/time.
test('collect unpacks main health.githubJobs {jobs, probe, cardChecks} shape directly', () => {
  const probeAt = isoAt(NOW - 15000);
  const passAt = isoAt(NOW - 599000);
  const items = G.collect({
    repo: 'app',
    githubJobs: {
      jobs: [
        { id: 'card', purpose: 'card', kind: 'setup', state: 'running', startedAt: isoAt(NOW - 10000), url: RUN_URL },
        { id: 'future-1', kind: 'canary-matrix', state: 'awaiting-quorum', url: RUN_URL_2 },
        { id: 'bad', state: 'unreadable', reason: 'could not be read' },
      ],
      probe: { blob: 'abc', runId: 'probe-1', at: probeAt, state: null, url: null, checkedAt: null },
      cardChecks: [
        { card: 'c-pass', issue: 1, result: 'pass', time: passAt, unresolved: false, runId: '101', url: RUN_URL_3 },
        { card: 'c-fail', issue: 2, result: 'fail', time: isoAt(NOW - 700000), unresolved: true, runId: '102', url: RUN_URL },
        { card: 'c-skip', issue: 3, result: 'skipped', time: passAt, unresolved: false, runId: '103', url: RUN_URL_2 },
      ],
    },
  }, NOW);
  const setup = items.find((x) => x.kind === 'setup');
  const future = items.find((x) => x.unknownKind && x.kind === 'canary-matrix');
  const unreadable = items.find((x) => x.state === 'unreadable');
  const probe = items.find((x) => x.kind === 'probe');
  const pass = items.find((x) => x.runId === '101');
  const fail = items.find((x) => x.runId === '102');
  const skip = items.find((x) => x.runId === '103');
  assert.equal(setup.label, 'card setup · running');
  assert.equal(future.label, 'canary-matrix · awaiting-quorum');
  assert.equal(unreadable.label, 'bad · unreadable');
  assert.equal(probe.state, 'running');
  assert.equal(probe.asOf, probeAt);
  assert.equal(probe.label, `Suite probe · running (as of ${probeAt})`);
  assert.equal(pass.state, 'passed');
  assert.equal(pass.endedAt, passAt);
  assert.equal(fail.state, 'failed');
  assert.equal(fail.unresolved, true);
  assert.equal(skip.state, 'skipped');
  assert.equal(G.bandItems(items, NOW).length, 7);
  assert.ok(!G.bandItems(items, NOW + 1000).some((x) => x.runId === '101' || x.runId === '103'));
  assert.ok(G.bandItems(items, NOW + 1000).some((x) => x.runId === '102'));

  // Bug caught (E4): passing a raw snapshot (`conveyor.sh snapshot --fresh`) with health.githubJobs and no
  // top-level githubJobs dropped the suite probe, setup jobs, and cardChecks.
  const rawSnap = G.collect({
    repo: 'app',
    health: {
      githubJobs: {
        jobs: [{ id: 'card', purpose: 'card', kind: 'setup', state: 'running', startedAt: isoAt(NOW - 10000), url: RUN_URL }],
        probe: { blob: 'abc', runId: 'probe-1', at: probeAt, state: 'passed', url: RUN_URL_2, checkedAt: probeAt },
        cardChecks: [{ card: 'c-tmo', issue: 9, result: 'timed out', time: passAt, unresolved: true, url: 'https://github.com/example/app/actions/runs/77', workflow: 'ci.yml' }],
      },
    },
  }, NOW);
  assert.equal(rawSnap.find((x) => x.kind === 'probe')?.state, 'passed');
  assert.equal(rawSnap.find((x) => x.kind === 'setup')?.label, 'card setup · running');
  const tmoItem = rawSnap.find((x) => x.kind === 'card-check' && x.runId === '77');
  assert.equal(tmoItem?.state, 'timed out');
  assert.equal(tmoItem?.unresolved, true);

  // Bug caught: distinct future drop-in jobs with the same kind and no id/key/url/timestamps collided on kind and dropped the second job.
  const sameKindJobs = [
    { kind: 'canary', state: 'queued' },
    { kind: 'canary', state: 'running' },
  ];
  for (const githubJobs of [{ jobs: sameKindJobs, probe: null, cardChecks: [] }, sameKindJobs]) {
    const canaries = G.collect({ repo: 'app', githubJobs }, NOW);
    assert.deepEqual(plain(canaries.map((x) => [x.kind, x.state])), [['canary', 'queued'], ['canary', 'running']]);
    assert.deepEqual(plain(canaries.map((x) => x.purpose)), ['canary', 'canary']);
    assert.equal(new Set(canaries.map((x) => x.runId)).size, 2);
    assert.equal(G.bandItems(canaries, NOW).length, 2);
  }
  const fallbackBeforeExplicit = G.collect({
    repo: 'app',
    githubJobs: {
      jobs: [
        { kind: 'canary', state: 'queued' },
        { id: 'canary', kind: 'canary', state: 'running' },
      ],
    },
  }, NOW);
  assert.deepEqual(plain(fallbackBeforeExplicit.map((x) => [x.kind, x.state])), [['canary', 'queued'], ['canary', 'running']]);
  assert.equal(new Set(fallbackBeforeExplicit.map((x) => x.runId)).size, 2);

  // Bug caught (E1): collision suffix leaked into entryKey/purpose and broke deduplication on shared run URLs.
  const sameCardRunUrl = 'https://github.com/example/app/actions/runs/77';
  const dupCardJobs = [
    { kind: 'card', state: 'running', url: sameCardRunUrl },
    { kind: 'card', state: 'running', url: sameCardRunUrl },
  ];
  for (const githubJobs of [{ jobs: dupCardJobs, probe: null, cardChecks: [] }, dupCardJobs]) {
    const cardRuns = G.collect({ repo: 'app', githubJobs }, NOW);
    assert.equal(cardRuns.length, 1);
    assert.equal(cardRuns[0].kind, 'card-check');
    assert.equal(cardRuns[0].purpose, 'card');
    assert.equal(cardRuns[0].runId, '77');
  }
  const dupCanaryUrl = G.collect({
    repo: 'app',
    githubJobs: {
      jobs: [
        { kind: 'canary', state: 'running', url: sameCardRunUrl },
        { kind: 'canary', state: 'running', url: sameCardRunUrl },
      ],
    },
  }, NOW);
  assert.equal(dupCanaryUrl.length, 1);
  assert.equal(dupCanaryUrl[0].runId, 'job:canary:77');
  assert.equal(dupCanaryUrl[0].purpose, 'canary');
});

// Bug caught (E2, E3, E4, E11, E12): standalone release-prep dropped prep=true or invented a workflow name when
// omitted; future *-job.json kinds dropped done/of/unit/job/jobStep; saved cardChecks dropped card/issue/job/jobStep
// or kept fixRound/fixRounds on a blocked card so Pulse showed it as still fixing.
test('collect keeps standalone release-prep metadata, future job progress/step, and saved cardChecks failure location without active fixRound', () => {
  const items = G.collect({
    repo: 'app',
    suites: [
      {
        kind: 'release', step: 'release-prep', version: '1.71.0', sha: SHA,
        since: isoAt(NOW - 60000), ended: null, state: 'running',
        machine: { kind: 'actions', run: 9115, workflow: 'conveyor-suite.yml', url: RUN_URL, machines: 12, done: 8, running: 3, failed: 1 },
      },
      {
        kind: 'release', step: 'release-prep', version: '1.72.0', sha: SHA2,
        since: isoAt(NOW - 30000), ended: null, state: 'running',
        machine: { kind: 'actions', run: 9116, url: RUN_URL_2, machines: 4, done: 1, running: 1, failed: 0 },
      },
    ],
    githubJobs: {
      jobs: [{
        id: 'future-1', kind: 'canary-matrix', label: 'Canary', workflow: '.github/workflows/canary.yml',
        sha: SHA2, state: 'awaiting-quorum', url: RUN_URL_2, startedAt: isoAt(NOW - 10000), endedAt: null,
        done: 2, of: 5, unit: 'shards', job: 'shard-3', jobStep: 'Verify', reason: 'waiting on shard 3',
      }],
      cardChecks: [{
        card: 'c-fail-stop', issue: 409, result: 'fail', time: isoAt(NOW - 700000), unresolved: true,
        workflow: 'ci.yml', job: 'linux', jobStep: 'Run tests', fixRound: 1, fixRounds: 3, url: RUN_URL_3,
      }],
    },
  }, NOW);
  const prep = items.find((x) => x.kind === 'suite' && x.version === '1.71.0');
  assert.equal(prep.prep, true);
  assert.equal(prep.workflow, 'conveyor-suite.yml');
  assert.match(prep.label, /^prep suite 1\.71\.0/);
  const noWfPrep = items.find((x) => x.kind === 'suite' && x.version === '1.72.0');
  assert.equal(noWfPrep.workflow, null);
  const future = items.find((x) => x.unknownKind && x.kind === 'canary-matrix');
  assert.equal(future.done, 2);
  assert.equal(future.of, 5);
  assert.equal(future.unit, 'shards');
  assert.equal(future.job, 'shard-3');
  assert.equal(future.jobStep, 'Verify');
  const failedCard = items.find((x) => x.kind === 'card-check' && x.card === 'c-fail-stop');
  assert.equal(failedCard.issue, 409);
  assert.equal(failedCard.job, 'linux');
  assert.equal(failedCard.step, 'Run tests');
  assert.equal(failedCard.fixRound, null);
  assert.equal(failedCard.fixRounds, null);
});
