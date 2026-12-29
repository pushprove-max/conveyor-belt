// SPDX-License-Identifier: Apache-2.0
// Builds the approved failure-state Board snapshot used by t_shotscmdmultipage
// and by the Board shots captures for the Release, Push & Checks, and Landed Today views.
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

const Q = 'board.querySelectorAll is not a function';
const A = 'Cannot read properties of undefined (reading add)';
const G = 'DASH_APP.form is not a function';

export const REL_FAILED = [
  ['dashboard-logic.board-select.test.mjs', 'Board', [
    ['selDrawn: a selected pin the filter hides stays selected', Q],
    ['run: a batch that ends on another project names the project it went to, and links there', Q],
    ['run: a refusal whose line another project kept is not given that line as its reason', Q],
    ['run and bar: a running batch in one project does not block selection actions in another project', Q],
  ]],
  ['dashboard-logic.rules-produce.test.mjs', 'Board', [
    ['All open issues keeps warning chips for automatic and unknown holds', A],
    ['openIssues and issueRow: landedOpen shows Landed, open for N items', A],
  ]],
  ['dashboard-view.board-foot.test.mjs', 'Board', [
    ['The first draw of the Done when tab reads again items whose read failed', G],
    ['The Inspector keeps dwFresh until the project part arrives', G],
  ]],
  ['dashboard-view.ct2-page-states.test.mjs', 'Board', [
    ['tests: with data', 'tests shows "Test Limits & Survey"'],
    ['tests: draws from its own part alone', 'tests needs no other panel to show "Test Limits & Survey"'],
  ]],
  ['dashboard-view.ct2-rules-buildprompt.test.mjs', 'Board', [
    ['Build prompt row: shows the record value lean with its help text', 'the row lacks its help text'],
  ]],
  ['dashboard-view.ct2-tabs.test.mjs', 'Board', [
    ['A tip open on a head tile closes when a fit hides that tile', 'the fit hides Cost, 7 days'],
  ]],
  ['projectadd2.test.sh', 'Engine', [
    ['projectaddcredcli', 'custom-host cli authRef failed'],
    ['projectaddcredenv', 'new env authRef failed'],
    ['projectaddcredretry', 'job did not finish using saved credential'],
    ['projectaddcredsaved', 'saved token ref did not succeed without --token-stdin'],
    ['projectaddpackauthref', 'folder pack authRef failed'],
  ]],
  ['plansafe.test.sh', 'Engine', [
    ['mockupdiffclick', 'no shown button, link or tab of "1. Brief & Plans"'],
    ['mockupdiffplanlist', 'did not draw that plan, its chip and decision count'],
    ['mockupdiffstepline', 'the Decisions tab did not match the saved count'],
  ]],
  ['landasfill.test.sh', 'Engine', [['pushnowpr', 'push-now did not end']]],
  ['projectadd.test.sh', 'Engine', [['projectaddurltoken', 'url job did not finish cleanly']]],
  ['relstyle.test.sh', 'Engine', [['relnotesbound', 'relnotes prompt exceeded RELNOTES_MAX=1800 (1840 bytes)']]],
  ['switchlight.test.sh', 'Engine', [['switchsteps', 'the sweep did not keep the 20 newest copies alone']]],
];

export const REL_FLAKY = [
  ['turnwait.test.sh', 'Engine', [['runreaps', 'Stopped at its time limit of 60 s, then passed alone']]],
];

export const PUSH_FAILED = [
  ['pipeline-check.test.sh', 'Whole file'],
  ['coverage-gate', 'Whole check'],
  ['module-cache.guard.test.ts', 'No test file deletes a module cache entry'],
  ['assertion.guard.test.ts', 'No test file adds a weak assertion'],
  ['untyped-double.guard.test.ts', 'No test file adds an untyped stand-in'],
  ['live-diagnostics.test.ts', 'Older readers refuse unknown fields'],
];

export const PUSH_FLAKY = [
  ['document-detection.test.ts', [
    'Keeps every pick inside the page',
    'Finds the whole card, booklet off',
    'Finds the whole card, booklet on',
  ]],
  ['still-align.test.ts', [
    'Alternates shutters and never compares frames',
  ]],
];

const entries = (groups, verdict) => groups.flatMap(([file, area, cases]) =>
  cases.map(([name, line]) => ({ file, area, case: `${file}: ${name}`, verdict, line, output: `${verdict.toUpperCase()} ${file}: ${name}` })));

export function buildFailureSnapshot({ full, iso, now = Date.now() }) {
  const d = full(now);
  const head = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const relFiles = REL_FAILED.map(([file]) => file);
  const relAlone = [...entries(REL_FAILED, 'failed'), ...entries(REL_FLAKY, 'flaky')];
  d.panels.needs.data.decisions[0].askedAt = iso(now - 7 * 3600000);
  d.panels.cost.data.cards.day = iso(now).slice(0, 10);
  d.panels.belt.data.cards = [
    { issue: 63, title: 'Board tests', pickedAt: iso(now - 480000) },
    { issue: 64, title: 'Engine tests', pickedAt: iso(now - 240000) },
  ].map((c) => ({
    repo: 'conveyor-belt', card: `c-fix-${c.issue}`, issue: c.issue, title: c.title,
    url: `https://github.com/example/conveyor-belt/issues/${c.issue}`, step: 'build',
    pickedAt: c.pickedAt, stepAt: c.pickedAt, model: 'claude', tokens: { claude: 1, codex: 0 }, usd: 0.1, reviews: [],
  }));
  d.panels.release.data.records = [{
    repo: 'conveyor-belt', url: 'https://github.com/example/conveyor-belt',
    release: { tag: 'v1.66.0', count: 174, next: '1.67.0', notes: true, drafts: ['1.67.0'], head, releases: true, commits: [{ sha: head, subject: 'feat: x' }] },
    suites: [{
      kind: 'release', version: '1.67.0', step: 'release-prep', state: 'failed', sha: head,
      since: iso(now - 900000), ended: iso(now - 300000),
      files: { failed: [...relFiles, ...REL_FLAKY.map(([file]) => file)], done: 746, of: 746 },
      alone: relAlone, cases: relAlone.map((x) => x.case), reasons: [],
      fixes: [{ issue: 63, state: 'open', files: relFiles.slice(0, 6) }, { issue: 64, state: 'open', files: relFiles.slice(6) }],
    }],
  }];
  const pushS = iso(now - 148800000), pushE = iso(now - 147600000);
  const noFixWhy = 'Every commit in that run was already on GitHub, so Conveyor could not tell which card broke them.';
  const pushCases = [
    ...PUSH_FAILED.map(([file, name]) => (file === 'coverage-gate'
      ? { case: 'full-checks: chain lanes coverage-gate', verdict: 'fix', issue: null, why: noFixWhy, line: 'full-checks', output: `exit 1 ${file}: ${name}` }
      : { file, case: `${file}: ${name}`, verdict: 'fix', issue: null, why: noFixWhy, line: '', output: `exit 1 ${file}: ${name}` })),
    ...PUSH_FLAKY.flatMap(([file, names]) => names.map((name) => ({ file, case: `${file}: ${name}`, verdict: 'flaky', output: `passed alone ${file}: ${name}` }))),
  ];
  d.panels.board.data = {
    ...d.panels.board.data, repo: 'acme-api', repos: ['acme-api'], repoUrl: 'https://github.com/example/acme-api',
    pushing: null, pushLast: { ok: true, time: iso(now - 2100000), ahead: 0 }, releaseRun: null, landingPr: null,
    unpushed: [
      { issue: 1, card: 'c1', title: 'First waiting card', sha: 'aaa1111', since: iso(now - 420000) },
      { issue: 2, card: 'c2', title: 'Second waiting card', sha: 'bbb2222', since: iso(now - 360000) },
      { issue: 3, card: 'c3', title: 'Third waiting card', sha: 'ccc3333', since: iso(now - 300000) },
    ],
    fullTest: {
      command: true, why: null, running: null,
      runs: [{ kind: 'full test', sha: 'abc1234def01', state: 'failed', started: pushS, time: pushE, behind: 59 }],
      last: { kind: 'run', sha: 'abc1234def01', state: 'failed', started: pushS, time: pushE, behind: 59, cases: pushCases },
    },
  };
  const builtLine = 'The webhook test now reads only the files it checks.';
  d.panels.landed.data = {
    day: iso(now).slice(0, 10), count: 1, byRepo: { 'acme-api': { count: 1 } },
    cards: [{
      repo: 'acme-api', card: 'c-webhook', issue: 0, title: 'Make the webhook test faster',
      body: builtLine, releaseNotes: { status: 'ok', built: [builtLine], decisions: [] },
      step: 'landed', start: iso(now - 34 * 60000), time: iso(now - 19 * 60000),
      tookSec: 900, usd: 1.23, reviews: 1, fixes: 0, sha: 'def5678', pushed: false,
    }],
  };
  return d;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [helpers, dest] = process.argv.slice(2);
  if (!helpers || !dest) throw new Error('usage: shots-failure-snap.mjs <dashboard-view.helpers.mjs> <dest.json>');
  const h = await import(pathToFileURL(helpers).href);
  fs.writeFileSync(dest, JSON.stringify(buildFailureSnapshot(h)));
}
