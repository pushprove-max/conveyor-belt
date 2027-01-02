// SPDX-License-Identifier: Apache-2.0
// Dual-Pulse parity test: verifies Web Pulse (UNITS.read() + UNITS.draw() in jsdom) and Terminal Pulse
// (boardOf()/boardOfFeed() + tableText()/paneParts() via hooks/test-units-load.mjs) render matching facts
// for all 6 GitHub Actions flows, a synthetic future *-job.json kind, multi-repo colliding issues,
// idle green remote CI, 599s/600s expiry, narrow panes, and idle auto-hide.
import test from 'node:test';
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { read as readDash } from './dashboard-view.helpers.mjs';
import '../../../hooks/test-units-load.mjs';

const { boardOf, boardOfFeed, parseFetch, parseStream, tableText, paneParts, githubActionsModel } = await import('../../../hooks/sources.ts');
const { plain, cols } = await import('../../../hooks/elements.ts');

const NOW = Date.parse('2027-01-02T12:00:00Z');
const iso = (ms) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
const SHA_A = 'a3f9c21000000000000000000000000000000001';
const SHA_B = 'b4e8d12000000000000000000000000000000002';
const LONG_URL = 'https://github.com/example/alpha-super-long-repository-name/actions/runs/7701';
const FIX_URL = 'https://github.com/example/beta/actions/runs/7702';
const SUITE_URL = 'https://github.com/example/alpha/actions/runs/7703';
const DEPLOY_URL = 'https://github.com/example/alpha/actions/runs/7704';
const SETUP_URL = 'https://github.com/example/alpha/actions/runs/7705';
const PROBE_URL = 'https://github.com/example/alpha/actions/runs/7706';
const CANARY_URL = 'https://github.com/example/beta/actions/runs/7707';
const CI_URL = 'https://github.com/example/alpha/actions/runs/7708';
const GREEN_URL = 'https://github.com/example/beta/actions/runs/7709';
const EXP_URL = 'https://github.com/example/alpha/actions/runs/7710';

function makeWebPulse(nowMs) {
  const dom = new JSDOM(readDash('pulse.html'), { url: 'https://example.com/pulse', runScripts: 'outside-only' });
  const w = dom.window;
  w.WebSocket = undefined;
  w.setInterval = () => 0;
  w.setTimeout = () => 0;
  w.clearTimeout = () => {};
  w.Date.now = () => nowMs;
  const origParse = Date.parse;
  w.Date.parse = origParse;
  for (const script of [...w.document.scripts]) {
    const src = script.getAttribute('src');
    if (src) w.eval(readDash(src.slice(1)));
  }
  return w;
}

function renderWeb(w, panels, nowMs, tab = 'board') {
  w.Date.now = () => nowMs;
  const view = w.UNITS.read(panels, null, new Map(), nowMs);
  const body = w.document.querySelector('main');
  const machine = w.document.querySelector('#machine');
  w.UNITS.draw(body, machine, view, tab, () => {});
  return { view, body, text: body.textContent || '' };
}

function parityFixtures(nowMs) {
  const repair = {
    enabled: true,
    maxFixes: 2,
    checks: {
      'ci-gate': { status: 'open', card: 'entry-alpha-42', landedInRow: 0, needsYou: false, url: CI_URL, reason: '' },
    },
  };
  const alphaRemoteCi = {
    mode: 'on', state: 'red', sha: SHA_A, names: ['ci-gate'], reason: 'ci-gate failed', url: CI_URL, unpushed: 0,
    checks: [{ name: 'ci-gate', state: 'red' }, { name: 'lint', state: 'green' }],
    repair, cards: 2,
  };
  const betaRemoteCi = {
    mode: 'on', state: 'green', sha: SHA_B, names: ['verify'], reason: '', url: GREEN_URL, unpushed: 0,
    checks: [{ name: 'verify', state: 'green' }],
  };
  const alphaBeltCard = {
    card: 'c-alpha-42', entry: 'entry-alpha-42', repo: 'alpha', issue: 42, title: 'Alpha colliding card', step: 'github',
    pickedAt: iso(nowMs - 180_000), stepAt: iso(nowMs - 60_000),
    live: { step: 'github', action: 'waiting', github: { workflow: 'alpha-card-check.yml', commit: SHA_A, runId: '7701', url: LONG_URL, startedAt: iso(nowMs - 60_000), jobs: { done: 1, of: 2 } } },
  };
  const betaBeltCard = {
    card: 'c-beta-42', repo: 'beta', issue: 42, title: 'Beta colliding card', step: 'fix',
    pickedAt: iso(nowMs - 240_000), stepAt: iso(nowMs - 90_000),
    // Same runId as alphaBeltCard so dropping repo from the dedup key would collapse one #42 row.
    githubFix: { workflow: 'beta-fix-check.yml', runId: '7701', job: 'win-test', jobStep: 'run unit suite', fixRound: 1, fixRounds: 3, url: FIX_URL },
  };
  const alphaSuite = {
    kind: 'release', version: '2.1.0', sha: SHA_A, since: iso(nowMs - 300_000), ended: null, state: 'running',
    files: { done: 3, of: 5, failed: [] }, rerun: { round: 2, done: 1, total: 2 }, coverage: 'running', prep: { active: true },
    machine: { kind: 'actions', run: 7703, workflow: 'release-suite.yml', url: SUITE_URL, machines: 4, done: 2, running: 1, failed: 1 },
    deploy: { status: 'running', workflow: '.github/workflows/deploy.yml', sha: SHA_A, conveyorRun: '7704', url: DEPLOY_URL, startedAt: Math.floor((nowMs - 120_000) / 1000), ended: null, done: 1, of: 3, job: 'canary', step: 'smoke' },
  };
  const alphaJobs = {
    jobs: [
      { key: 'card-setup', purpose: 'card', kind: 'setup', workflow: 'setup-card.yml', state: 'running', runId: '7705', startedAt: iso(nowMs - 45_000), url: SETUP_URL },
      { key: 'exp-setup', purpose: 'deploy', kind: 'setup', workflow: 'expiring-setup.yml', state: 'done', runId: '7710', startedAt: iso(nowMs - 650_000), endedAt: iso(nowMs - 599_000), url: EXP_URL },
    ],
    probe: { kind: 'probe', state: 'failed', asOf: iso(nowMs - 300_000), runId: '7706', url: PROBE_URL },
    cardChecks: [],
  };
  const betaJobs = {
    jobs: [
      { key: 'canary-a', purpose: 'canary-release', kind: 'canary', workflow: 'canary.yml', state: 'running', runId: '7707', done: 1, of: 3, unit: 'shards', job: 'smoke', jobStep: 'verify', asOf: iso(nowMs - 30_000), reason: 'rolling out', startedAt: iso(nowMs - 30_000), url: CANARY_URL },
    ],
    probe: null,
    cardChecks: [],
  };

  // Web Pulse panels fixture (projected shape from dashboard_panels.py).
  const webPanels = {
    machine: {
      data: {
        host: 'buildbox', state: 'running', used: 2, cap: 4,
        projects: [
          { repo: 'alpha', mode: 'run', state: 'running', used: 1, cap: 2, belt: [alphaBeltCard] },
          { repo: 'beta', mode: 'run', state: 'running', used: 1, cap: 2, belt: [betaBeltCard] },
        ],
      },
    },
    board: {
      data: {
        repo: 'alpha', repoUrl: 'https://github.com/example/alpha', control: { mode: 'run' },
        building: [alphaBeltCard], review: [], queue: [], waits: [], landed: [], unpushed: [],
        pushLast: { time: iso(nowMs - 7_200_000), ok: true, started: true, sha: SHA_A },
        remoteCi: alphaRemoteCi, githubJobs: alphaJobs,
        others: {
          beta: {
            repo: 'beta', repoUrl: 'https://github.com/example/beta', control: { mode: 'run' },
            building: [betaBeltCard], review: [], queue: [], waits: [], landed: [], unpushed: [],
            pushLast: { time: iso(nowMs - 7_200_000), ok: true, started: true, sha: SHA_B },
            remoteCi: betaRemoteCi, githubJobs: betaJobs,
          },
        },
      },
    },
    belt: { data: { cards: [alphaBeltCard, betaBeltCard] } },
    release: {
      data: {
        records: [
          { repo: 'alpha', url: 'https://github.com/example/alpha', suites: [alphaSuite], remoteCi: alphaRemoteCi },
          { repo: 'beta', url: 'https://github.com/example/beta', suites: [], remoteCi: betaRemoteCi },
        ],
      },
    },
    health: {
      data: {
        host: { name: 'buildbox' },
        records: [
          { repo: 'alpha', remoteCi: alphaRemoteCi, unpushed: [] },
          { repo: 'beta', remoteCi: betaRemoteCi, unpushed: [] },
        ],
      },
    },
    needs: { data: { cards: { waiting: [], blocked: [] } } },
    landed: { data: { cards: [] } },
  };

  // Terminal Pulse raw snapshot fixture (direct fetch and live feed share this shape).
  const baseSnap = {
    time: iso(nowMs), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, queue: { next: [] }, landed: [],
    cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
  };
  const alphaSnap = {
    ...baseSnap,
    repoUrl: 'https://github.com/example/alpha',
    belt: [alphaBeltCard],
    suites: [alphaSuite],
    health: {
      loop: true, state: 'running', builderCap: 2, unpushed: [],
      pushLast: { time: iso(nowMs - 7_200_000), by: 'loop', started: true, ok: true, sha: SHA_A },
      remoteCi: alphaRemoteCi,
      githubJobs: alphaJobs,
    },
  };
  const betaSnap = {
    ...baseSnap,
    repoUrl: 'https://github.com/example/beta',
    belt: [betaBeltCard],
    suites: [],
    health: {
      loop: true, state: 'running', builderCap: 2, unpushed: [],
      pushLast: { time: iso(nowMs - 7_200_000), by: 'loop', started: true, ok: true, sha: SHA_B },
      remoteCi: betaRemoteCi,
      githubJobs: betaJobs,
    },
  };

  const fetchOut = [
    'paths\t/r/ws\t/r/home\talpha',
    'fast\tnone',
    'ownat\t\t/r/alpha',
    'recordat\talpha\t\t/r/alpha',
    'recordat\tbeta\t\t/r/beta',
    'host\tbuildbox\tlocal\t0',
    `alpha\t${JSON.stringify(alphaSnap)}`,
    `beta\t${JSON.stringify(betaSnap)}`,
  ].join('\n');

  const feedText = JSON.stringify({
    host: 'buildbox', local: true, ssh: '',
    records: [
      { repo: 'alpha', main: '/r/alpha', repoUrl: 'https://github.com/example/alpha', snap: alphaSnap, retried: [], live: true },
      { repo: 'beta', main: '/r/beta', repoUrl: 'https://github.com/example/beta', snap: betaSnap, retried: [], live: true },
    ],
    stream: { live: true, heardAt: iso(nowMs), error: '' },
  });

  return { webPanels, fetchOut, feedText, alphaSnap, betaSnap };
}

// Bug caught: Web Pulse and Terminal Pulse drifted on GitHub Actions flows, unknown future *-job.json kinds,
// multi-repo colliding issue #42 deduping, inline card/push remote CI details, or 599s/600s expiry.
test('Web Pulse and Terminal Pulse render matching GitHub Actions facts across direct fetch and live feed', () => {
  const { webPanels, fetchOut, feedText } = parityFixtures(NOW);
  const w = makeWebPulse(NOW);
  try {
    const webBoard = renderWeb(w, webPanels, NOW, 'board');
    assert.ok(webBoard.body.querySelector('[data-gh-band]'), 'Web Pulse Board must show GitHub Actions band');
    const webBelt = renderWeb(w, webPanels, NOW, 'belt');

    const directBoard = boardOf(parseFetch(fetchOut));
    const feedBoard = boardOfFeed(parseStream(feedText), 'alpha', '', '', { ssh: '', main: '/r/alpha' });

    for (const [mode, b] of [['direct', directBoard], ['feed', feedBoard]]) {
      const s = { now: NOW, ...b, limit: null, fast: { state: 'none' }, research: { state: 'none' } };
      const termFull = tableText(s, 120);
      const pane = paneParts(s, 100, 0);
      const paneBoardText = pane.rest.map(plain).join('\n');
      const paneBeltText = pane.belt.map(plain).join('\n');

      // Band sits below NEEDS YOU and above ON THE BELT / BUILD MATRIX.
      assert.ok(termFull.indexOf('NEEDS YOU') < termFull.indexOf('GITHUB ACTIONS'), `${mode}: /pulse band below NEEDS YOU`);
      assert.ok(termFull.indexOf('GITHUB ACTIONS') < termFull.indexOf('ON THE BELT'), `${mode}: /pulse band above ON THE BELT`);
      assert.ok(paneBoardText.indexOf('NEEDS YOU') < paneBoardText.indexOf('GITHUB ACTIONS'), `${mode}: pane band below NEEDS YOU`);
      assert.ok(paneBoardText.indexOf('GITHUB ACTIONS') < paneBoardText.indexOf('BUILD MATRIX'), `${mode}: pane band above BUILD MATRIX`);

      // All 6 flows + synthetic unknown future *-job.json kind appear in both Pulses.
      const expectedFacts = [
        'alpha-card-check.yml',
        '1 of 2 jobs',
        'beta-fix-check.yml',
        'win-test',
        'run unit suite',
        'Fix 1 of 3',
        'release-suite.yml',
        '2 of 4 machines',
        '2 done (1 failed)',
        '1 running',
        '1 queued',
        '3 of 5 files',
        'rerun 2: 1 of 2',
        'coverage running',
        'prep concurrent',
        'deploy.yml',
        '1 of 3 jobs',
        'canary',
        'smoke',
        'setup-card.yml',
        'expiring-setup.yml',
        'Suite probe',
        'ci-gate',
        '1/2 passed',
        '1 failed',
        'canary.yml',
        '1 of 3 shards',
        'rolling out',
        'alpha',
        'beta',
      ];
      for (const fact of expectedFacts) {
        assert.ok(webBoard.text.includes(fact), `Web Pulse Board missing "${fact}"`);
        assert.ok(termFull.includes(fact), `${mode} /pulse missing "${fact}"`);
        assert.ok(paneBoardText.includes(fact), `${mode} pane Board missing "${fact}"`);
      }

      // Colliding issue #42 across alpha and beta both survive deduping.
      assert.ok(termFull.includes('Card #42 · alpha-card-check.yml'), `${mode}: alpha #42 present`);
      assert.ok(termFull.includes('Card #42 · beta-fix-check.yml'), `${mode}: beta #42 present`);

      // Idle green remote CI stays out of the band, while showing inline in Push even >1h after the last push.
      const bandLines = githubActionsModel(s, s.snap, 120).map(plain).join('\n');
      assert.ok(!bandLines.includes('Push checks · verify') && !bandLines.includes('7709'), `${mode}: idle green beta remote CI must stay out of GITHUB ACTIONS band`);
      assert.match(termFull, /beta: Remote checks · Passed.*verify/, `${mode}: green remote CI renders inline in Push after 1h`);
      assert.match(paneBoardText, /beta: Remote checks · Passed.*verify/, `${mode}: pane green remote CI renders inline in Push after 1h`);
      assert.match(termFull, /alpha: Remote checks · ci-gate failed/, `${mode}: red remote CI renders inline in Push after 1h`);
      // Repair points to alpha's queue entry id (entry-alpha-42); both Pulses must resolve its title and step.
      assert.ok(webBoard.text.includes('Waiting on GitHub') && webBoard.text.includes('entry-alpha-42: "Alpha colliding card"'), 'Web Pulse resolves repair entry id to card title and step');
      assert.match(termFull, /alpha: Repair · Waiting on GitHub · Fix card entry-alpha-42: "Alpha colliding card"/, `${mode}: /pulse resolves repair entry id to card title and step`);
      assert.match(paneBoardText, /alpha: Repair · Waiting on GitHub · Fix card entry-alpha-42: "Alpha colliding card"/, `${mode}: pane resolves repair entry id to card title and step`);

      // Inline Belt and Worker Activity card GitHub progress and githubFix details.
      assert.ok(webBelt.text.includes('alpha-card-check.yml'), 'Web Pulse Belt shows workflow');
      assert.ok(webBelt.text.includes('1 of 2 jobs'), 'Web Pulse Belt shows job progress');
      assert.ok(webBelt.text.includes('beta-fix-check.yml'), 'Web Pulse Belt shows githubFix');
      assert.ok(paneBeltText.includes('GITHUB ACTIONS'), `${mode}: pane Belt shows GITHUB ACTIONS band`);
      assert.ok(paneBeltText.includes('alpha-card-check.yml'), `${mode}: pane Belt shows workflow`);
      assert.ok(paneBeltText.includes('1 of 2 jobs'), `${mode}: pane Belt shows job progress`);
      assert.ok(paneBeltText.includes('beta-fix-check.yml'), `${mode}: pane Belt shows githubFix`);
      assert.ok(paneBoardText.includes('1/2 jobs'), `${mode}: Worker Activity shows job gauge count`);
      assert.ok(paneBoardText.includes('GitHub fix 1/3 (win-test: run unit suite)'), `${mode}: Worker Activity shows githubFix summary`);

      // Zero raw OSC-8 escapes anywhere in Terminal Pulse output.
      assert.ok(!termFull.includes('\x1b]8'), `${mode}: no raw OSC-8 escapes in /pulse`);
      assert.ok(!paneBoardText.includes('\x1b]8'), `${mode}: no raw OSC-8 escapes in pane Board`);
      assert.ok(!paneBeltText.includes('\x1b]8'), `${mode}: no raw OSC-8 escapes in pane Belt`);

      // Narrow 32-col and 44-col panes wrap long URLs and names without exceeding pane width.
      for (const width of [32, 44]) {
        const narrowGh = githubActionsModel(s, s.snap, width).map(plain);
        assert.ok(narrowGh.length > 0);
        for (const line of narrowGh) {
          assert.ok(cols(line) <= width, `${mode} ${width}-col line overflow (${cols(line)}): ${line}`);
        }
        assert.ok(narrowGh.map(l => l.trimStart()).join('').includes('alpha-super-long-repository-name'), `${mode} ${width}-col wraps long URL intact`);
      }

      // 600s completion expiry: expiring-setup.yml is visible at 599s (NOW) and gone at 600s (NOW + 1000).
      const webLater = renderWeb(w, webPanels, NOW + 1000, 'board');
      const sLater = { ...s, now: NOW + 1000 };
      const termLater = tableText(sLater, 120);
      const paneLater = paneParts(sLater, 100, 0).rest.map(plain).join('\n');
      assert.ok(!webLater.text.includes('expiring-setup.yml'), 'Web Pulse drops expiring-setup.yml at 600s');
      assert.ok(!termLater.includes('expiring-setup.yml'), `${mode}: /pulse drops expiring-setup.yml at 600s`);
      assert.ok(!paneLater.includes('expiring-setup.yml'), `${mode}: pane Board drops expiring-setup.yml at 600s`);
      assert.ok(termLater.includes('canary.yml'), `${mode}: future job stays visible after 600s expiry`);
    }
  } finally {
    w.close();
  }
});

// Bug caught: idle state left an empty GITHUB ACTIONS heading in Web Pulse or Terminal Pulse.
test('both Pulses hide the GitHub Actions band when idle', () => {
  const w = makeWebPulse(NOW);
  try {
    const panels = {
      machine: { data: { host: 'buildbox', state: 'stopped', used: 0, cap: 2, projects: [{ repo: 'alpha', mode: 'stop', state: 'stopped', used: 0, cap: 2, belt: [] }] } },
      board: { data: { repo: 'alpha', control: { mode: 'stop' }, building: [], review: [], queue: [], waits: [], landed: [], unpushed: [], remoteCi: { mode: 'off' } } },
      belt: { data: { cards: [] } },
      release: { data: { records: [{ repo: 'alpha', suites: [] }] } },
      health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', remoteCi: { mode: 'off' }, unpushed: [] }] } },
      needs: { data: { cards: { waiting: [], blocked: [] } } },
      landed: { data: { cards: [] } },
    };
    const web = renderWeb(w, panels, NOW, 'board');
    assert.equal(web.body.querySelector('[data-gh-band]'), null, 'Web Pulse hides band when idle');
    const snap = {
      time: iso(NOW), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
      health: { remoteCi: { mode: 'off' } }, cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
    };
    const fetchOut = `paths\t/r/ws\t/r/home\talpha\nfast\tnone\nhost\tbuildbox\tlocal\t0\nalpha\t${JSON.stringify(snap)}\n`;
    const s = { now: NOW, ...boardOf(parseFetch(fetchOut)), limit: null, fast: { state: 'none' }, research: { state: 'none' } };
    assert.ok(!tableText(s, 120).includes('GITHUB ACTIONS'), '/pulse hides band when idle');
    assert.ok(!paneParts(s, 100, 0).rest.map(plain).join('\n').includes('GITHUB ACTIONS'), 'pane hides band when idle');
  } finally {
    w.close();
  }
});

// Bug caught (E1, E5): Belt tab omitted GITHUB ACTIONS when the belt was empty and a deploy ran,
// and narrow panes truncated long multi-project names with an ellipsis instead of wrapping.
test('Belt tab shows active deploy with empty belt and narrow panes wrap long project names intact', () => {
  const longRepo = 'alpha-super-long-repository-name';
  const deploySuite = {
    kind: 'release', version: '3.0.0', sha: SHA_A, since: iso(NOW - 60_000), ended: null, state: 'running',
    deploy: { status: 'running', workflow: '.github/workflows/deploy.yml', sha: SHA_A, conveyorRun: '8801', url: DEPLOY_URL, startedAt: Math.floor((NOW - 60_000) / 1000), ended: null, done: 1, of: 2, job: 'ship', step: 'rollout' },
  };
  const emptySnap = {
    time: iso(NOW), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
    cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
    health: { loop: true, state: 'running', builderCap: 2, unpushed: [], remoteCi: { mode: 'off' } },
  };
  const fetchOut = [
    `paths\t/r/ws\t/r/home\t${longRepo}`,
    'fast\tnone',
    'host\tbuildbox\tlocal\t0',
    `${longRepo}\t${JSON.stringify({ ...emptySnap, suites: [deploySuite] })}`,
    `beta\t${JSON.stringify({ ...emptySnap, suites: [] })}`,
  ].join('\n');
  const s = { now: NOW, ...boardOf(parseFetch(fetchOut)), limit: null, fast: { state: 'none' }, research: { state: 'none' } };
  const paneBeltText = paneParts(s, 100, 0).belt.map(plain).join('\n');
  assert.ok(paneBeltText.includes('GITHUB ACTIONS') && paneBeltText.includes('deploy.yml'), 'Belt tab shows active deploy even when belt is empty');
  const narrow = githubActionsModel(s, s.snap, 32).map(plain);
  for (const line of narrow) assert.ok(cols(line) <= 32, `32-col line overflow (${cols(line)}): ${line}`);
  assert.ok(narrow.map(l => l.trimStart()).join('').includes(longRepo), '32-col wraps long repo name without ellipsis');
  assert.ok(!narrow.join('\n').includes('…'), '32-col must not truncate long repo name');
});

// Bug caught (E3): Terminal Pulse dropped the required-check note on pending/missing/unavailable remote CI.
test('Web Pulse and Terminal Pulse share the required-check note for pending, missing, and unavailable remote CI', () => {
  const w = makeWebPulse(NOW);
  try {
    for (const state of ['pending', 'missing', 'unavailable']) {
      const remoteCi = { mode: 'on', state, sha: SHA_A, names: ['ci-gate'], reason: 'gh timeout', url: '', checks: [], unpushed: 0 };
      const panels = {
        machine: { data: { host: 'buildbox', state: 'running', used: 0, cap: 2, projects: [{ repo: 'alpha', mode: 'run', state: 'running', used: 0, cap: 2, belt: [] }] } },
        board: { data: { repo: 'alpha', repoUrl: 'https://github.com/example/alpha', control: { mode: 'run' }, building: [], review: [], queue: [], waits: [], landed: [], unpushed: [], remoteCi } },
        belt: { data: { cards: [] } },
        release: { data: { records: [{ repo: 'alpha', url: 'https://github.com/example/alpha', suites: [], remoteCi }] } },
        health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', remoteCi, unpushed: [] }] } },
        needs: { data: { cards: { waiting: [], blocked: [] } } },
        landed: { data: { cards: [] } },
      };
      const webText = renderWeb(w, panels, NOW, 'board').text;
      const snap = {
        time: iso(NOW), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
        cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
        repoUrl: 'https://github.com/example/alpha',
        health: { loop: true, state: 'running', builderCap: 2, unpushed: [], remoteCi },
      };
      const fetchOut = `paths\t/r/ws\t/r/home\talpha\nfast\tnone\nhost\tbuildbox\tlocal\t0\nalpha\t${JSON.stringify(snap)}\n`;
      const s = { now: NOW, ...boardOf(parseFetch(fetchOut)), limit: null, fast: { state: 'none' }, research: { state: 'none' } };
      const termText = tableText(s, 120);
      const note = 'GitHub blocks this only if the check is required there.';
      assert.ok(webText.includes(note), `Web Pulse ${state} includes required-check note`);
      assert.ok(termText.includes(note), `Terminal Pulse ${state} includes required-check note`);
      if (state === 'unavailable') assert.ok(termText.includes('gh timeout'), 'Terminal Pulse unavailable includes reason');
    }
  } finally {
    w.close();
  }
});

// Bug caught: Web Pulse drifted from Terminal Pulse on non-GHA whole-suite runs (local, SSH step labels,
// Devbox lease return, coverage-map phase, failed-case reruns, 10-minute expiry) or duplicated GHA suites.
test('Web Pulse and Terminal Pulse share whole-suite rules and Web Pulse excludes GHA suites', () => {
  const w = makeWebPulse(NOW);
  try {
    const devboxRunning = {
      kind: 'release', version: '1.70.0', sha: SHA_A, since: iso(NOW - 320_000), ended: null, state: 'running',
      done: 912, of: 1204, failed: 0, machine: { kind: 'devbox', name: 'Devbox XL', step: 'run' },
    };
    const devboxEnded = {
      kind: 'release', version: '1.69.0', sha: SHA_B, since: iso(NOW - 900_000), ended: iso(NOW - 599_000),
      state: 'passed', suiteResult: 'passed', done: 1204, failed: 0,
      machine: { kind: 'devbox', name: 'Devbox XL', step: 'done', lease: 'lease-42' },
    };
    const sshStart = {
      kind: 'release', version: '1.71.0', sha: SHA_A, since: iso(NOW - 45_000), ended: null, state: 'running',
      done: 0, failed: 0, machine: { kind: 'ssh', name: 'linux-box', step: 'start' },
    };
    const sshSetup = {
      kind: 'release', version: '1.71.1', sha: SHA_A, since: iso(NOW - 60_000), ended: null, state: 'running',
      done: 0, failed: 0, machine: { kind: 'ssh', name: 'linux-box', step: 'setup' },
    };
    const sshCheckout = {
      kind: 'release', version: '1.71.2', sha: SHA_A, since: iso(NOW - 75_000), ended: null, state: 'running',
      done: 0, failed: 0, machine: { kind: 'ssh', name: 'linux-box', step: 'checkout' },
    };
    const sshResults = {
      kind: 'release', version: '1.71.3', sha: SHA_A, since: iso(NOW - 180_000), ended: null, state: 'running',
      suiteResult: 'passed', done: 88, failed: 1, machine: { kind: 'ssh', name: 'linux-box', step: 'results' },
    };
    // Bug caught (E1): raw snapshot rerun objects carry case counts in done/failed and file counts in files.done/files.failed.
    const localRerun = {
      kind: 'release', version: '1.72.0', sha: SHA_B, since: iso(NOW - 420_000), ended: null, state: 'running',
      done: 200, failed: 2,
      rerun: { round: 2, of: 6, done: 9, failed: 5, files: { done: 3, failed: ['a.test.sh', 'b.test.sh'] }, at: iso(NOW - 180_000) },
    };
    // Bug caught (E2): cached file counts (files.of) must never be substituted for an unknown case total (of: null).
    const fileOnlyRunning = {
      kind: 'release', version: '1.74.0', sha: SHA_B, since: iso(NOW - 90_000), ended: null, state: 'running',
      done: 12, of: null, failed: 0, files: { done: 2, of: 5, failed: [] },
    };
    const coverageMap = {
      kind: 'release', version: '1.68.0', sha: SHA_A, since: iso(NOW - 1_200_000), ended: iso(NOW - 900_000),
      state: 'passed', suiteResult: 'passed', coverage: 'running', done: 140, failed: 0,
    };
    const ghaSuite = {
      kind: 'release', version: '1.73.0', sha: SHA_A, since: iso(NOW - 120_000), ended: null, state: 'running',
      machine: { kind: 'actions', run: 9901, workflow: 'gha-suite.yml', url: SUITE_URL, machines: 2, done: 1, running: 1, failed: 0 },
    };
    const allSuites = [devboxRunning, devboxEnded, sshStart, sshSetup, sshCheckout, sshResults, localRerun, fileOnlyRunning, coverageMap, ghaSuite];
    const panels = {
      machine: { data: { host: 'buildbox', state: 'running', used: 0, cap: 2, projects: [{ repo: 'alpha', mode: 'run', state: 'running', used: 0, cap: 2, belt: [] }] } },
      board: { data: { repo: 'alpha', repoUrl: 'https://github.com/example/alpha', control: { mode: 'run' }, building: [], review: [], queue: [], waits: [], landed: [], unpushed: [], remoteCi: { mode: 'off' } } },
      belt: { data: { cards: [] } },
      release: { data: { records: [{ repo: 'alpha', url: 'https://github.com/example/alpha', suites: allSuites }] } },
      health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', remoteCi: { mode: 'off' }, unpushed: [] }] } },
      needs: { data: { cards: { waiting: [], blocked: [] } } },
      landed: { data: { cards: [] } },
    };
    const web = renderWeb(w, panels, NOW, 'board');
    const suiteBand = web.body.querySelector('[data-suite-band]');
    assert.ok(suiteBand, 'Web Pulse renders Whole suite band when non-GHA suites exist');
    const suiteText = [...web.body.querySelectorAll('[data-suite-row]')].map(el => el.textContent).join('\n');
    const ghText = [...web.body.querySelectorAll('[data-gh-row]')].map(el => el.textContent).join('\n');
    assert.ok(!suiteText.includes('1.73.0') && ghText.includes('gha-suite.yml'), 'Web Pulse shows GHA suite only in GitHub Actions band');

    // Band ordering: Needs you -> Whole suite -> GitHub Actions.
    const bandTitles = [...web.body.querySelectorAll('.band-title')].map(el => el.textContent);
    assert.ok(bandTitles.indexOf('Needs you') < bandTitles.indexOf('Whole suite'), 'Whole suite sits below Needs you');
    assert.ok(bandTitles.indexOf('Whole suite') < bandTitles.indexOf('GitHub Actions'), 'Whole suite sits above GitHub Actions');

    const snap = {
      time: iso(NOW), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
      cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
      health: { loop: true, state: 'running', builderCap: 2, unpushed: [], remoteCi: { mode: 'off' } },
      suites: allSuites.filter(x => x.machine?.kind !== 'actions'),
    };
    const fetchOut = `paths\t/r/ws\t/r/home\talpha\nfast\tnone\nhost\tbuildbox\tlocal\t0\nalpha\t${JSON.stringify(snap)}\n`;
    const s = { now: NOW, ...boardOf(parseFetch(fetchOut)), limit: null, fast: { state: 'none' }, research: { state: 'none' } };
    const termText = tableText(s, 140);

    const sharedFacts = [
      'release 1.70.0', 'on Devbox XL', '5m 20s',
      'release 1.69.0', 'box given back', '1204 cases done',
      'starting the box', 'setting up', 'checking out', 'bringing back results',
      '88 cases done', '1 failure',
      'failed cases again: pass 2 of 6', '3 files done', '2 failed', 'moved 3m ago',
      'making the coverage map', '140 cases done',
    ];
    for (const fact of sharedFacts) {
      assert.ok(suiteText.includes(fact), `Web Pulse Whole suite missing "${fact}"`);
      assert.ok(termText.includes(fact), `Terminal Pulse missing "${fact}"`);
    }
    assert.ok(suiteText.includes('912 of 1204 cases · 0 failed'), 'Web Pulse shows progress bar label when total cases are known');
    assert.ok(!suiteText.includes('9 files done') && !suiteText.includes('5 failed'), 'Web Pulse ignores rerun case counts when reporting file counts');
    assert.ok(!suiteText.includes('5 cases') && !suiteText.includes('12 of 5 cases'), 'Web Pulse does not substitute files.of for an unknown case total');
    const fileOnlyRow = [...web.body.querySelectorAll('[data-suite-row]')].find(el => el.textContent.includes('1.74.0'));
    assert.ok(fileOnlyRow && !fileOnlyRow.querySelector('progress'), 'Web Pulse draws no case progress bar when raw.of is null');

    // Expiry at 600s: devboxEnded (ended 599s ago at NOW) disappears at NOW + 1000 while coverageMap (ended 15m ago) stays.
    const webLater = renderWeb(w, panels, NOW + 1000, 'board');
    const laterSuiteText = [...webLater.body.querySelectorAll('[data-suite-row]')].map(el => el.textContent).join('\n');
    const termLater = tableText({ ...s, now: NOW + 1000 }, 140);
    assert.ok(!laterSuiteText.includes('1.69.0'), 'Web Pulse hides ended Devbox suite at 600s');
    assert.ok(!termLater.includes('1.69.0'), 'Terminal Pulse hides ended Devbox suite at 600s');
    assert.ok(laterSuiteText.includes('1.68.0') && laterSuiteText.includes('making the coverage map'), 'Web Pulse keeps coverage-map suite past 10 minutes');
    assert.ok(termLater.includes('1.68.0') && termLater.includes('making the coverage map'), 'Terminal Pulse keeps coverage-map suite past 10 minutes');

    // Live tickSuites removes expired row and updates band summary.
    const webTick = renderWeb(w, panels, NOW, 'board');
    w.UNITS.tickSuites(webTick.body, NOW + 1000);
    assert.ok(![...webTick.body.querySelectorAll('[data-suite-row]')].map(el => el.textContent).join('\n').includes('1.69.0'), 'tickSuites drops expired suite row');

    // Idle with only a GHA suite hides Whole suite band.
    const ghaOnlyPanels = { ...panels, release: { data: { records: [{ repo: 'alpha', suites: [ghaSuite] }] } } };
    const webGhaOnly = renderWeb(w, ghaOnlyPanels, NOW, 'board');
    assert.equal(webGhaOnly.body.querySelector('[data-suite-band]'), null, 'Web Pulse hides Whole suite when only a GHA suite runs');
  } finally {
    w.close();
  }
});

// Bug caught: Web Pulse omitted Awaiting PROD deploy or formatted wait ages differently from Terminal Pulse.
test('Web Pulse and Terminal Pulse render matching Awaiting PROD deploy bands and hide when empty', () => {
  const w = makeWebPulse(NOW);
  try {
    const alphaDeploy = [
      { issue: 398, title: 'Migrate session cookie to SameSite=Lax', url: 'https://github.com/example/alpha/issues/398', since: iso(NOW - 2 * 86_400_000 - 3_600_000) },
    ];
    const betaDeploy = [
      { issue: 404, title: 'Add webhook retry backoff', url: 'https://github.com/example/beta/issues/404', since: iso(NOW - 6 * 3_600_000) },
    ];
    const panels = {
      machine: { data: { host: 'buildbox', state: 'running', used: 0, cap: 2, projects: [
        { repo: 'alpha', mode: 'run', state: 'running', used: 0, cap: 2, belt: [] },
        { repo: 'beta', mode: 'run', state: 'running', used: 0, cap: 2, belt: [] },
      ] } },
      board: { data: {
        repo: 'alpha', repoUrl: 'https://github.com/example/alpha', control: { mode: 'run' },
        building: [], review: [], queue: [], waits: [], landed: [], unpushed: [], remoteCi: { mode: 'off' },
        awaitingDeploy: alphaDeploy,
        others: {
          beta: {
            repo: 'beta', repoUrl: 'https://github.com/example/beta', control: { mode: 'run' },
            building: [], review: [], queue: [], waits: [], landed: [], unpushed: [], remoteCi: { mode: 'off' },
            awaitingDeploy: betaDeploy,
          },
        },
      } },
      belt: { data: { cards: [] } },
      release: { data: { records: [{ repo: 'alpha', suites: [] }, { repo: 'beta', suites: [] }] } },
      health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', remoteCi: { mode: 'off' }, unpushed: [] }, { repo: 'beta', remoteCi: { mode: 'off' }, unpushed: [] }] } },
      needs: { data: { cards: { waiting: [], blocked: [] } } },
      landed: { data: { cards: [] } },
    };
    const web = renderWeb(w, panels, NOW, 'board');
    assert.ok(web.body.querySelector('[data-deploy-band]'), 'Web Pulse renders Awaiting PROD deploy band');
    const bandTitles = [...web.body.querySelectorAll('.band-title')].map(el => el.textContent);
    assert.ok(bandTitles.lastIndexOf('Push') < bandTitles.indexOf('Awaiting PROD deploy'), 'Awaiting PROD deploy sits below Push');
    assert.ok(bandTitles.indexOf('Awaiting PROD deploy') < bandTitles.indexOf('Pick order'), 'Awaiting PROD deploy sits above Pick order');

    const deployText = [...web.body.querySelectorAll('[data-deploy-row]')].map(el => el.textContent).join('\n');
    const baseSnap = {
      time: iso(NOW), day: '2027-01-02', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
      cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
      health: { loop: true, state: 'running', builderCap: 2, unpushed: [], remoteCi: { mode: 'off' } },
    };
    const fetchOut = [
      'paths\t/r/ws\t/r/home\talpha',
      'fast\tnone',
      'host\tbuildbox\tlocal\t0',
      `alpha\t${JSON.stringify({ ...baseSnap, awaitingDeploy: alphaDeploy })}`,
      `beta\t${JSON.stringify({ ...baseSnap, awaitingDeploy: betaDeploy })}`,
    ].join('\n');
    const s = { now: NOW, ...boardOf(parseFetch(fetchOut)), limit: null, fast: { state: 'none' }, research: { state: 'none' } };
    const termText = tableText(s, 140);

    for (const [webFact, termFact] of [
      ['alpha#398', '#398'],
      ['Migrate session cookie to SameSite=Lax', 'Migrate session cookie to SameSite=Lax'],
      ['waiting 2d', 'waiting 2d'],
      ['beta#404', 'beta#404'],
      ['Add webhook retry backoff', 'Add webhook retry backoff'],
      ['waiting 6h 0m', 'waiting 6h 0m'],
    ]) {
      assert.ok(deployText.includes(webFact), `Web Pulse Awaiting PROD deploy missing "${webFact}"`);
      assert.ok(termText.includes(termFact), `Terminal Pulse awaiting deploy missing "${termFact}"`);
    }

    // Bug caught (E5): issue numbers in Awaiting PROD deploy must be plain text, matching the stored mockup.
    assert.equal(web.body.querySelectorAll('[data-deploy-row] a').length, 0, 'Web Pulse Awaiting PROD deploy renders plain issue numbers without links');

    // Single-project Web Pulse omits repo prefix, matching Terminal Pulse's own-project row.
    const singlePanels = {
      ...panels,
      machine: { data: { host: 'buildbox', state: 'running', used: 0, cap: 2, projects: [{ repo: 'alpha', mode: 'run', state: 'running', used: 0, cap: 2, belt: [] }] } },
      board: { data: { ...panels.board.data, others: {} } },
    };
    const webSingle = renderWeb(w, singlePanels, NOW, 'board');
    const singleDeployText = [...webSingle.body.querySelectorAll('[data-deploy-row]')].map(el => el.textContent).join('\n');
    assert.ok(singleDeployText.includes('#398') && !singleDeployText.includes('alpha#398'), 'single-project Web Pulse omits repo prefix');

    // Bug caught (E4/E7): awaitingDeploy: null (failed open-issue read) must keep the band visible and name the project's tracker.
    const failedIssuePanels = {
      ...panels,
      health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', trackerType: 'linear', remoteCi: { mode: 'off' }, unpushed: [] }, { repo: 'beta', remoteCi: { mode: 'off' }, unpushed: [] }] } },
      board: {
        data: {
          ...panels.board.data,
          awaitingDeploy: null,
          issuesError: 'GitHub did not list the open issues on buildbox.',
          others: {
            beta: {
              ...panels.board.data.others.beta,
              awaitingDeploy: betaDeploy,
            },
          },
        },
      },
    };
    const webFailed = renderWeb(w, failedIssuePanels, NOW, 'board');
    assert.ok(webFailed.body.querySelector('[data-deploy-band]'), 'Web Pulse keeps Awaiting PROD deploy visible when open issues fail to load');
    const failedErrText = [...webFailed.body.querySelectorAll('[data-deploy-error]')].map(el => el.textContent).join('\n');
    const failedRowText = [...webFailed.body.querySelectorAll('[data-deploy-row]')].map(el => el.textContent).join('\n');
    assert.ok(failedErrText.includes('alpha:') && failedErrText.includes('Linear did not list the open issues on buildbox.'), 'Web Pulse names Linear when a Linear open-issue read fails');
    assert.ok(!failedErrText.includes('GitHub'), 'Web Pulse does not blame GitHub for a Linear read failure');
    assert.ok(failedRowText.includes('beta#404'), 'Web Pulse still renders awaiting deploy rows for other projects');

    // Unknown trackerType falls back to neutral "The issue tracker" wording rather than blaming GitHub.
    const webUnknownTracker = renderWeb(w, {
      ...failedIssuePanels,
      health: { data: { host: { name: 'buildbox' }, records: [{ repo: 'alpha', remoteCi: { mode: 'off' }, unpushed: [] }, { repo: 'beta', remoteCi: { mode: 'off' }, unpushed: [] }] } },
    }, NOW, 'board');
    const unknownErrText = [...webUnknownTracker.body.querySelectorAll('[data-deploy-error]')].map(el => el.textContent).join('\n');
    assert.ok(unknownErrText.includes('The issue tracker did not list the open issues on buildbox.'), 'Web Pulse uses neutral tracker wording when trackerType is missing');
    assert.ok(!unknownErrText.includes('GitHub'), 'Web Pulse does not blame GitHub when trackerType is missing');

    // Empty awaitingDeploy hides band in both Pulses.
    const emptyPanels = {
      ...panels,
      board: { data: { ...panels.board.data, awaitingDeploy: [], others: { beta: { ...panels.board.data.others.beta, awaitingDeploy: [] } } } },
    };
    const webEmpty = renderWeb(w, emptyPanels, NOW, 'board');
    assert.equal(webEmpty.body.querySelector('[data-deploy-band]'), null, 'Web Pulse hides Awaiting PROD deploy when empty');
    const emptyFetch = [
      'paths\t/r/ws\t/r/home\talpha',
      'fast\tnone',
      'host\tbuildbox\tlocal\t0',
      `alpha\t${JSON.stringify({ ...baseSnap, awaitingDeploy: [] })}`,
    ].join('\n');
    const termEmpty = tableText({ now: NOW, ...boardOf(parseFetch(emptyFetch)), limit: null, fast: { state: 'none' }, research: { state: 'none' } }, 140);
    assert.ok(!termEmpty.includes('WAITING FOR YOUR PROD DEPLOY'), 'Terminal Pulse hides awaiting deploy when empty');
  } finally {
    w.close();
  }
});
