// SPDX-License-Identifier: Apache-2.0
// The rules of On the belt's row that use no page (parts/belt-rules.js, window.BELT_RULES), run as plain data: the
// words of a waiting row (waitWords), what a row says in place of a model (idleWords) and the card the Card
// Inspector follows (sameCard).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
const ctx = { window: win };
vm.createContext(ctx);
for (const f of ['remote-ci.js', 'github-runs.js', 'belt-rules.js']) {
  vm.runInContext(readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8'), ctx);
}
const R = win.BELT_RULES;
test('A wait on GitHub showed a run, a commit or a job count that was not read, and a fix a job GitHub did not name', () => {
  const run = { workflow: 'build.yml', commit: 'a'.repeat(40), url: 'https://github.com/o/r/actions/runs/1', startedAt: 'then', jobs: { done: 0, of: 1 } };
  const said = (github) => { const g = R.githubLine({ step: 'github' }, github && { github }); return [g.before, g.since, g.after]; };
  const off = 'uses no place on the belt';
  assert.deepEqual(said(run), ['build.yml on aaaaaaa', 'then', `0 of 1 job done · ${off}`]);
  assert.deepEqual(said({ ...run, jobs: null }), ['build.yml on aaaaaaa', 'then', `job count not read · ${off}`]);
  assert.deepEqual(said({ ...run, jobs: { done: 0, of: 0 } }), ['build.yml on aaaaaaa', 'then', `no job started yet · ${off}`]);
  assert.deepEqual(said({ ...run, url: '', jobs: null }), ['build.yml on aaaaaaa', 'then', `GitHub has not listed the run yet · ${off}`]);
  assert.deepEqual(said({ ...run, commit: '', url: '', startedAt: null, jobs: null }), ['build.yml waits for its turn on GitHub', null, off]);
  assert.deepEqual(said(null), ['The run on GitHub is not read yet', null, off]);
  assert.equal(R.githubLine({ step: 'review' }, { github: run }), null);
  const fix = { workflow: 'build.yml', job: null, jobStep: null, fixRound: 2, fixRounds: 3, url: null };
  assert.equal(R.githubLine({ step: 'fix', githubFix: fix }, null).before, 'build.yml failed: GitHub did not give the failed job. A fix session has the log. Fix 2 of 3.');
  assert.match(R.githubLine({ step: 'fix', githubFix: { ...fix, job: 'linux' } }, null).before, /^build\.yml failed: the job linux failed\. /);
});
test('An exhausted CLI window without a guard must not show Healthy', () => {
  const machine = { projects: [{ repo: 'app' }] };
  const limit = { codex: { usedPct: 35, fiveHour: { usedPct: 100 } } };
  const [row] = R.usageRows(machine, null, { limit }, [{ repo: 'app', cli: 'codex' }], null, { SEATS: [] });
  assert.equal(row.status[0], 'Limit reached');
});
test('Live Floor lost zero readings and included other projects in scoped tile details', () => {
  const machine = { projects: [{ repo: 'app', used: 0, landedToday: 0 }, { repo: 'lib', used: 1, landedToday: 2 }] };
  const cards = [{ repo: 'lib', pickedAt: '2026-01-02T00:00:00Z' }, { repo: 'app', pickedAt: '2026-01-01T00:00:00Z' }];
  const rows = [{ title: 'Codex CLI', week: { pct: 0 } }, { title: 'Claude Code', five: { pct: 60 } }];
  const scoped = R.usageSummary(machine, 'app', rows, cards);
  assert.equal(scoped.pick, cards[1].pickedAt);
  assert.equal(scoped.landed, 0);
  assert.equal(scoped.split, '0 app');
  assert.equal(scoped.limits, 'Codex CLI 0% · Claude Code 60% (5h)');
  assert.equal(R.usageSummary(machine, null, rows, cards).landed, 2);
  assert.equal(R.usageSummary(null, null, []).landed, null);
});
test('A configured weekly guard disappeared when the reading was missing', () => {
  const machine = { projects: [{ repo: 'app', guard: 85 }] };
  const [row] = R.usageRows(machine, null, {}, [{ repo: 'app', cli: 'claude' }], null, { SEATS: [] });
  assert.equal(row.week.mark, 85);
  assert.equal(row.status[0], 'Missing reading');
});
test('Live Floor marked priced API spend without a cap as missing and omitted it from the read count', () => {
  const limit = { billing: 'api', api: { spentUsd: 18.4, limitUsd: null, complete: true } };
  const rows = R.usageRows(null, null, { limit }, [], null, { SEATS: [] });
  assert.deepEqual([...rows[0].status], ['No cap set', 'quiet']);
  const { quotas, limits } = R.usageSummary(null, null, rows);
  assert.equal(quotas, 1);
  assert.equal(limits, 'API No cap set');
});
test('Quota totals use the selected project and keep missing API prices out of the weekly count', () => {
  const machine = { todayUsd: 45, projects: [{ repo: 'app', todayUsd: 0 }] };
  const limit = { billing: 'api', api: { spentUsd: null, limitUsd: 50 } };
  const rows = R.usageRows(machine, null, { limit }, [], 'app', { SEATS: [] });
  const { totals, quotas } = R.usageSummary(machine, 'app', rows);
  assert.equal(totals.todayUsd, 0);
  assert.equal(quotas, 0);
  assert.match(rows[0].error, /could not price/);
});
test('A five-hour hold cannot replace the weekly reading or leak into another project or account', () => {
  const guard = { window: 'five_hour', at: 80, fiveHourAt: 80, account: 'b', reading: 99, fiveHourReading: 99, resetsAt: 'short' };
  const limits = [{ repo: 'app', account: 'a', pct: 0 }, { repo: 'app', account: 'b', pct: 56 }, { repo: 'other', pct: 12 }];
  const rows = R.usageRows({ projects: [{ repo: 'other' }, { repo: 'app' }] }, { repo: 'app', guard }, { limits }, [], 'app', { SEATS: [] });
  assert.equal(rows.length, 2);
  assert.equal(rows[0].week.pct, 0);
  assert.equal(rows[0].week.mark, undefined, 'A five-hour hold must not enable an unset weekly guard');
  assert.equal(rows[0].five, undefined, 'A missing five-hour reading must not draw a bar');
  assert.equal(rows[1].week.pct, 56);
  assert.equal(rows[1].five.pct, 99);
  assert.ok(!rows[1].week.reset);
});
test('Codex omits an absent secondary window but keeps a reported zero', () => {
  const machine = { projects: [{ repo: 'app' }] };
  const codex = { usedPct: 18, fiveHour: null };
  const rows = () => R.usageRows(machine, null, { limit: { codex } }, [{ repo: 'app', cli: 'codex' }], null, { SEATS: [] });
  assert.equal(rows()[0].five, undefined);
  codex.fiveHour = { usedPct: 0, end: 'reset' };
  const [row] = rows();
  assert.equal(row.week.pct, 18);
  assert.equal(row.five.pct, 0);
  assert.equal(row.five.reset, 'reset');
});
test('OpenCode keeps its no-limits text while Antigravity reports Not read without a reading', () => {
  const machine = { projects: [{ repo: 'app' }, { repo: 'lib' }] };
  const cards = machine.projects.flatMap(({ repo }) => [{ repo, cli: 'antigravity' }, { repo, cli: 'opencode' }]);
  const rows = R.usageRows(machine, null, {}, cards, null, { SEATS: [] });
  assert.deepEqual(Array.from(rows, (row) => row.cli), ['antigravity', 'opencode']);
  const [ag, oc] = rows;
  assert.equal(ag.repo, 'app, lib');
  assert.equal(ag.message, 'Not read');
  assert.deepEqual([...ag.status], ['Not read', 'warn']);
  assert.equal(oc.repo, 'app, lib');
  assert.equal(oc.message, 'This CLI gives no limits');
  assert.equal(oc.week, undefined);
  assert.equal(oc.five, undefined);
  assert.equal(R.usageSummary(machine, null, rows).quotas, 0);
});
// Bug it catches (#4510): Codex/Antigravity readings disappeared without seats, OpenCode leaked into weeklyMeters,
// the secondary Antigravity group showed at 0% unused, and guard marks were not restricted to Claude.
test('usageRows and weeklyMeters order Claude, Codex, Antigravity and hide unused secondary group', () => {
  const machine = { projects: [{ repo: 'app', guard: 90 }] };
  const health = {
    limits: [{ repo: 'app', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    limit: {
      codex: { usedPct: 34, readAt: '2026-12-29T18:00:00Z', fiveHour: { usedPct: 12, end: '2026-12-29T22:00:00Z' } },
      antigravity: { readAt: '2026-12-29T18:00:00Z', error: null, groups: [
        { name: 'Gemini Models', usedPct: 4.55, resetsAt: '2026-12-31T00:00:00Z', fiveHour: { usedPct: 6.08, end: '2026-12-29T22:00:00Z' } },
        { name: 'Claude and GPT models', usedPct: 0, resetsAt: null, fiveHour: null },
      ] },
    },
  };
  const rows = R.usageRows(machine, null, health, [{ repo: 'app', cli: 'opencode' }], null, { SEATS: [] });
  assert.deepEqual(Array.from(rows, (r) => r.cli), ['claude', 'codex', 'antigravity', 'opencode']);
  assert.equal(rows[2].title, 'Antigravity: Gemini Models');
  const meters = R.weeklyMeters(machine, null, health, [{ repo: 'app', cli: 'opencode' }], null, { SEATS: [] });
  assert.deepEqual(Array.from(meters, (m) => [m.label, m.pct, m.guard]), [
    ['Claude weekly limit used', 68, 90],
    ['Codex weekly limit used', 34, null],
    ['Antigravity weekly limit used', 5, null],
  ]);
  health.limit.antigravity.groups[1].usedPct = 10;
  const both = R.weeklyMeters(machine, null, health, [], null, { SEATS: [] }).filter((m) => m.cli === 'antigravity');
  assert.deepEqual(Array.from(both, (m) => [m.label, m.pct]), [
    ['Antigravity (Gemini Models) weekly limit used', 5],
    ['Antigravity (Claude and GPT models) weekly limit used', 10],
  ]);
});

// Bug it catches (#4510 E2): usageRows kept the project snapshot percentage even when health.accounts.list held a
// newer reading for the same email on another machine, disagreeing with Health Status.
test('usageRows and weeklyMeters pick the newest reading across limits and accounts.list for one email', () => {
  const email = 'shared@example.com';
  const machine = { projects: [{ repo: 'app', guard: 90 }] };
  const health = {
    limits: [{ repo: 'app', email, account: 'default', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    accounts: { list: [
      { machine: 'build', name: 'default', email, usedPct: 68, readAt: '2026-12-29T18:00:00Z', cards: true },
      { machine: null, name: 'default', email, usedPct: 71, readAt: '2026-12-29T18:05:00Z', fiveHourPct: 14, resetsAt: '2026-12-31T00:00:00Z', cards: false },
    ] },
  };
  const [row] = R.usageRows(machine, null, health, [], null, { SEATS: [] });
  assert.equal(row.week.pct, 71);
  assert.equal(row.readAt, '2026-12-29T18:05:00Z');
  assert.equal(row.five.pct, 14);
  const [meter] = R.weeklyMeters(machine, null, health, [], null, { SEATS: [] });
  assert.equal(meter.pct, 71);
  assert.equal(meter.guard, 90);
});

// Bug it catches (#4510 E16): usageRows omitted a separate Board Claude login once a project had a build login,
// and collided two email-less logins sharing the same name on different machines.
test('usageRows includes uncovered Board Claude logins and disambiguates duplicate email-less names', () => {
  const machine = { projects: [{ repo: 'p0', guard: 90 }] };
  const fromList = {
    host: { name: 'buildbox', local: false },
    limits: [{ repo: 'p0', account: 'work', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    accounts: { list: [{ machine: null, name: 'default', email: 'board@example.com', usedPct: 12, readAt: '2026-12-29T18:00:00Z' }] },
    limit: { usedPct: 12, readAt: '2026-12-29T18:00:00Z', account: { email: 'board@example.com' } },
  };
  const metersFromList = R.weeklyMeters(machine, null, fromList, [], 'p0', { SEATS: [] });
  assert.deepEqual(Array.from(metersFromList, (m) => [m.label, m.pct, m.guard]), [
    ['Claude (work) weekly limit used', 68, 90],
    ['Claude (default) weekly limit used', 12, null],
  ]);

  const fromLimitOnly = {
    host: { name: 'buildbox', local: false },
    limits: [{ repo: 'p0', account: 'work', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    accounts: { list: [] },
    limit: { usedPct: 12, readAt: '2026-12-29T18:00:00Z', account: { email: 'board@example.com' } },
  };
  assert.deepEqual(Array.from(R.weeklyMeters(machine, null, fromLimitOnly, [], 'p0', { SEATS: [] }), (m) => [m.label, m.pct]), [
    ['Claude (work) weekly limit used', 68],
    ['Claude (default) weekly limit used', 12],
  ]);

  const noEmail = {
    host: { name: 'buildbox', local: false },
    accounts: { list: [
      { machine: 'buildbox', name: 'default', email: null, usedPct: 68, readAt: '2026-12-29T18:00:00Z' },
      { machine: null, name: 'default', email: null, usedPct: 12, readAt: '2026-12-29T18:00:00Z' },
    ] },
  };
  assert.deepEqual(Array.from(R.weeklyMeters(null, null, noEmail, [], null, { SEATS: [] }), (m) => [m.label, m.pct]), [
    ['Claude (default on buildbox) weekly limit used', 68],
    ['Claude (default on this machine) weekly limit used', 12],
  ]);

  // Bug it catches (#4510 E16): a signed-out login lost its email in the account listing and showed as a second login.
  const signedOut = {
    host: { name: 'buildbox', local: false },
    limits: [{ repo: 'p0', account: 'default', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    accounts: { list: [{ machine: 'buildbox', name: 'default', email: null, usedPct: null, error: 'no login token' }] },
  };
  const one = R.usageRows(machine, null, signedOut, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(one, (r) => [r.week.pct, r.error]), [[68, 'no login token']]);

  // Bug it catches (#4510 E2): a signed-out login whose display name differs from limits[].account via listedAs showed twice.
  const aliased = {
    host: { name: 'buildbox', local: false },
    limits: [{ repo: 'p0', account: 'acct-a', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    accounts: { list: [{ machine: 'buildbox', name: 'acct-b', listedAs: ['acct-a', 'acct-b'], email: null, usedPct: null, error: 'HTTP 401' }] },
  };
  const oneAlias = R.usageRows(machine, null, aliased, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(oneAlias, (r) => [r.week.pct, r.error]), [[68, 'HTTP 401']]);

  // Bug it catches (F2, E2): a signed-out named account pointing at ~/.claude (default: true, listedAs: ['work'])
  // stayed on a second row beside the implicit default build account once it lost its email.
  const defaultNamed = {
    host: { name: 'buildbox', local: false },
    limits: [
      { repo: 'p0', account: null, email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z', uses: ['build'] },
      { repo: 'p0', account: 'work', email: null, pct: null, readAt: null, uses: ['review'] },
    ],
    accounts: { list: [{ machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, usedPct: null, error: 'HTTP 401' }] },
  };
  const oneDefault = R.usageRows(machine, null, defaultNamed, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(oneDefault, (r) => [r.week.pct, r.error]), [[68, 'HTTP 401']]);

  // Bug it catches (E1): a named account pointing at ~/.claude (default: true) collided with a separate account
  // literally named "default" at ~/.claude-other, merging the rows and copying the signed-out error.
  const defaultCollision = {
    host: { name: 'buildbox', local: false },
    limits: [
      { repo: 'p0', account: 'default', email: 'other@example.com', pct: 20, readAt: '2026-12-29T18:00:00Z', uses: ['build'] },
      { repo: 'p0', account: 'work', email: 'work@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z', uses: ['review'] },
    ],
    accounts: { list: [
      { machine: 'buildbox', name: 'default', listedAs: ['default'], default: false, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, usedPct: null, error: 'HTTP 401' },
    ] },
  };
  const twoDistinct = R.usageRows(machine, null, defaultCollision, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(twoDistinct, (r) => [r.email, r.week.pct, r.error ?? null]), [
    ['other@example.com', 20, null],
    ['work@example.com', 68, 'HTTP 401'],
  ]);

  // Bug it catches (F1, E1): a Board implicit login (machine: null, default: true) sharing the build host's
  // literal "default" email poisoned slotDefault on the build host, attaching the signed-out "work" error to "default".
  const crossMachineDefault = {
    host: { name: 'buildbox', local: false },
    limits: [
      { repo: 'p0', account: 'default', email: 'other@example.com', pct: 20, readAt: '2026-12-29T18:00:00Z', uses: ['build'] },
      { repo: 'p0', account: 'work', email: 'work@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z', uses: ['review'] },
    ],
    accounts: { list: [
      { machine: null, name: 'default', listedAs: ['work'], default: true, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'default', listedAs: ['default'], default: false, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, usedPct: null, error: 'HTTP 401' },
    ] },
  };
  const crossRows = R.usageRows(machine, null, crossMachineDefault, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(crossRows, (r) => [r.email, r.week.pct, r.error ?? null]), [
    ['other@example.com', 20, null],
    ['work@example.com', 68, 'HTTP 401'],
  ]);

  // Same cross-machine email case when the signed-out build host account also has no email on limits[].
  const crossNoWorkEmail = {
    host: { name: 'buildbox', local: false },
    limits: [
      { repo: 'p0', account: 'default', email: 'other@example.com', pct: 20, readAt: '2026-12-29T18:00:00Z', uses: ['build'] },
      { repo: 'p0', account: 'work', email: null, pct: null, readAt: null, uses: ['review'] },
    ],
    accounts: { list: [
      { machine: null, name: 'default', default: true, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'default', listedAs: ['default'], default: false, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, usedPct: null, error: 'HTTP 401' },
    ] },
  };
  const crossNoEmailRows = R.usageRows(machine, null, crossNoWorkEmail, [], null, { SEATS: [] }).filter((r) => r.cli === 'claude');
  assert.deepEqual(Array.from(crossNoEmailRows, (r) => [r.account, r.email, r.error ?? null]), [
    ['default', 'other@example.com', null],
    ['work', null, 'HTTP 401'],
  ]);
});

// Bug it catches (#4510 E17): Antigravity Claude and GPT visibility depended on project order and omitted the group
// when `only` selected a Gemini-only project before a project using gpt-oss-120b-medium.
test('usageRows shows 0% Antigravity Claude and GPT regardless of project order or only filter', () => {
  const gem = { repo: 'gem', models: { reviewer: { cli: 'antigravity', model: 'gemini-4-helium' } } };
  const gpt = { repo: 'gpt', models: { reviewer: { cli: 'antigravity', model: 'gpt-oss-120b-medium' } } };
  const health = {
    limit: { antigravity: { readAt: '2026-12-29T18:00:00Z', error: null, groups: [
      { name: 'Gemini Models', usedPct: 5, resetsAt: '2026-12-31T00:00:00Z', fiveHour: null },
      { name: 'Claude and GPT models', usedPct: 0, resetsAt: null, fiveHour: { usedPct: 0, end: '2026-12-29T22:00:00Z' } },
    ] } },
  };
  const opts = { SEATS: [['reviewer', 'Reviewer']] };
  const gemFirst = R.usageRows({ projects: [gem, gpt] }, null, health, [], null, opts).map((r) => r.group);
  const gptFirst = R.usageRows({ projects: [gpt, gem] }, null, health, [], null, opts).map((r) => r.group);
  const scoped = R.usageRows({ projects: [gem, gpt] }, null, health, [], 'gem', opts).map((r) => r.group);
  assert.deepEqual(Array.from(gemFirst), ['Gemini Models', 'Claude and GPT models']);
  assert.deepEqual(Array.from(gptFirst), ['Gemini Models', 'Claude and GPT models']);
  assert.deepEqual(Array.from(scoped), ['Gemini Models', 'Claude and GPT models']);
});

// Bug it catches (#4510 E12, E3): project.models uses cli (not agent), so a gpt- model on Antigravity became Codex,
// and dropping card track.records lost CLIs such as an OpenCode build step once the card moved to Claude.
test('usageRows keeps project.models cli field and card track records', () => {
  const machine = { projects: [{ repo: 'other', models: { reviewer: { cli: 'antigravity', model: 'gpt-oss-120b-medium' } } }] };
  const rows = R.usageRows(machine, { repo: 'main', others: {} }, {}, [], null, { cliOf: () => 'codex', SEATS: [['reviewer', 'Reviewer']] });
  assert.deepEqual(Array.from(rows, (r) => r.cli), ['antigravity']);

  const switched = { projects: [{ repo: 'main', models: { builder: { cli: 'claude', model: 'claude-sonnet-4' } } }] };
  const cards = [{ repo: 'main', cli: 'claude', model: 'claude-sonnet-4', track: { records: [{ cli: 'opencode', model: 'example-model' }] } }];
  const after = R.usageRows(switched, { repo: 'main', modelSettings: {} }, {}, cards, null, { cliOf: () => null, SEATS: [['builder', 'Builder']] });
  assert.deepEqual(Array.from(after, (r) => r.cli), ['claude', 'opencode']);
});
test('Shared Claude logins keep both projects, the newest reading and the first guard to pause picks', () => {
  const machine = { projects: [{ repo: 'app', guard: 75 }, { repo: 'lib', guard: 90 }] };
  const email = 'shared@example.com';
  const limits = [
    { repo: 'app', email, account: 'a', pct: 70, readAt: '2026-01-01T10:00:00Z' },
    { repo: 'lib', email, account: 'b', pct: 80, readAt: '2026-01-01T11:00:00Z' },
  ];
  const board = { repo: 'app', guard: { account: 'a', fiveHourReading: 55 } };
  const rows = R.usageRows(machine, board, { limits }, [], null, { SEATS: [] });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].repo, 'app, lib');
  assert.equal(rows[0].week.pct, 80);
  assert.equal(rows[0].week.hit, true);
  assert.equal(rows[0].five, undefined);
});
test('A five-hour hold at 80 cannot turn a weekly reading of 84 red below its own guard', () => {
  const machine = { projects: [{ repo: 'app', guard: 90 }] };
  const guard = { window: 'five_hour', at: 80, fiveHourAt: 80, fiveHourReading: 85 };
  const [row] = R.usageRows(machine, { repo: 'app', guard }, { limits: [{ repo: 'app', pct: 84 }] }, [], null, { SEATS: [] });
  assert.equal(row.week.mark, 90);
  assert.equal(row.week.hit, false);
  assert.equal(row.five.hit, true);
});
test('a fit check without a track belongs in Test instead of Build', () => {
  assert.equal(R.stageOf({ step: 'fit' }), 'Test');
});
test('a beat for a newer read must not refresh older cards still on screen', () => {
  const at = '2026-12-28T11:44:00Z', now = '2026-12-28T11:49:00Z';
  const reads = [{ repo: 'quiet', at }, { repo: 'behind', at }];
  const beats = { quiet: { readAt: at, at: now }, behind: { readAt: now, at: now } };
  const oldest = R.oldestRead(reads, null, { beats });
  assert.equal(oldest.repo, 'behind');
  assert.equal(oldest.at, Date.parse(at));
});
test('a summary build of one project must not hide another project whose data is old for another reason', () => {
  const at = '2026-12-28T11:44:00Z', later = '2026-12-28T11:45:00Z';
  const build = { repo: 'build', at, building: true }, stuck = { repo: 'stuck', at: later };
  assert.equal(R.oldestRead([build, stuck], null, null, Date.parse(later)).repo, 'stuck');
  assert.equal(R.oldestRead([build, stuck], null, null, Date.parse(at)).building, true);
  assert.equal(R.oldestRead([{ ...build, failed: true }], null, null, 0).building, false);
});
test('Live Floor kept calling a quiet project old after its beat confirmed the cards', () => {
  const at = '2026-12-28T11:44:00Z', beat = '2026-12-28T11:47:55Z';
  const data = { snapshots: [{ repo: 'quiet', at, every: 300 }] };
  const feed = { alive: { beats: { quiet: { readAt: at, at: beat } } } };
  assert.equal(R.ageLines(data, Date.parse(beat) + 5000, feed).length, 0);
  const [line] = R.ageLines(data, Date.parse(beat) + 120000, feed);
  assert.equal(line.at, beat);
  assert.match(line.notice, /2 minutes old.*not due yet/);
});
test('Live Floor hid the age and cause of a stalled snapshot on a live stream', () => {
  const at = '2026-12-28T11:44:00Z';
  const data = { snapshots: [{ repo: 'sample', at, building: true }], behind: [{ repo: 'sample', at }] };
  assert.equal(R.ageLines(data, Date.parse(at) + 60000)[0].notice, undefined);
  const lines = R.ageLines(data, Date.parse(at) + 600000);
  assert.equal(lines.length, 1);
  assert.match(lines[0].notice, /10 minutes old.*building the card summaries/);
});
test('Live Floor called an idle snapshot late before its next refresh', () => {
  const at = '2026-12-28T11:44:00Z';
  const data = { snapshots: [{ repo: 'sample', at, every: 300 }] };
  assert.match(R.ageLines(data, Date.parse(at) + 120000)[0].notice, /2 minutes old.*not due yet/);
  assert.match(R.ageLines(data, Date.parse(at) + 301000)[0].notice, /has not arrived/);
});
const NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
const track = (label, land = {}) => ({ label, steps: NAMES.map((name, i) => (i === 4 ? { name, state: 'now', ...land } : { name, state: i < 2 ? 'done' : 'todo' })) });

// Bug it catches: an old landing record with waits.on gives the row step "waiting", and
// the row said "Waiting on #N" in place of "Waiting for the landing turn" that its track names.
test('waitWords: a landing-turn wait says the track\'s words; a same-file wait names the card it waits on', () => {
  const on = { issue: 12, state: 'landing' };
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('waiting for the landing turn', { ready: true }) }), 'waiting for the landing turn');
  const fix = 'waits for the Self-heals fix run to land';
  assert.equal(R.waitWords({ step: 'waiting', track: track(fix, { ready: true }) }), fix, 'a fix wait must not name a missing card');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('landing') }), 'waiting on #12 (landing)', 'a wait at a claim: its track names the landing');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: null, track: { label: 'waiting for ' } }), 'waiting on a card', 'a label that names nothing, and no card');
});

// Bug it catches: the Card Inspector lost a card that a retry started again under a new card id, or followed a card of
// another project whose earlier attempts hold the same id.
test('sameCard: the same card, else its retry in the same project, else none', () => {
  const shown = { repo: 'a', card: 'c1' }, same = { repo: 'a', card: 'c1' }, retry = { repo: 'a', card: 'c2', earlier: [{ card: 'c1' }] };
  assert.equal(R.sameCard([retry, same], shown), same, 'the card itself first');
  assert.equal(R.sameCard([null, { repo: 'b', card: 'c9', earlier: [{ card: 'c1' }] }, retry], shown), retry);
  assert.equal(R.sameCard([{ repo: 'b', card: 'c1' }, { repo: 'a', card: 'c3', earlier: 'odd' }], shown), null);
  assert.equal(R.sameCard(undefined, shown), null);
});

// Bug it catches: after a GO, a card checking that its change still fits main has step "tests" (rowsview.py), so its
// row said "running tests" beside its getting-ready track; a Test step in work is no getting ready.
test('idleWords: a card getting ready for Test or Land runs no tests', () => {
  const step = { name: 'Test', state: 'now' };
  assert.equal(R.idleWords({ step: 'tests', track: { steps: [{ ...step, ready: true }] } }), 'no AI model in this step');
  assert.equal(R.idleWords({ step: 'tests', track: { steps: [step] } }), 'running tests');
  assert.equal(R.idleWords({ step: 'tests', track: track('checking that the change still fits main', { ready: true }) }), 'no AI model in this step');
  assert.equal(R.idleWords({ step: 'tests', track: track('tests after the rebuild') }), 'running tests', 'tests after a rebuild run on Land, not ready');
  assert.equal(R.idleWords({ step: 'tests', track: { steps: 'odd' } }), 'running tests', 'steps that are no list');
});

// Bug it catches: Card Inspector omitted the Diff tab or mis-mapped source badges, line totals, or malformed /diff payloads.
test('tabs and diffMeta: includes Diff tab, maps source badges, sums line counts, and rejects malformed payloads', () => {
  const ts = R.tabs({ reviews: [{ round: 1 }], doneWhen: { met: 2, items: 3 } });
  assert.deepEqual(Array.from(ts.find(([k]) => k === 'diff')), ['diff', 'Diff']);
  const sha = 'a'.repeat(40);
  const meta = R.diffMeta({
    card: 'c1',
    source: 'kept',
    files: [{ path: 'a.js', added: 5, removed: 2 }, { path: 'b.js', added: 1, removed: 4 }],
    diff: '@@ -1 +1 @@\n-old\n+new',
    truncated: true,
    totalBytes: 300000,
    patchSha: sha,
  });
  assert.equal(meta.label, 'Kept patch');
  assert.equal(meta.tone, 'warn');
  assert.equal(meta.fileCount, 2);
  assert.equal(meta.added, 6);
  assert.equal(meta.removed, 6);
  assert.equal(meta.truncated, true);
  assert.equal(meta.patchSha, sha);
  assert.equal(R.diffMeta({ source: 'worktree', files: [], diff: '', truncated: false, totalBytes: 0 }).patchSha, '');
  assert.equal(R.diffMeta({ source: 'worktree', files: [], diff: '', truncated: false, totalBytes: 0, patchSha: 'badsha' }), null);
  assert.equal(R.diffMeta({ source: 'worktree', files: [], diff: '', truncated: false, totalBytes: 0 }).label, 'Live worktree');
  assert.equal(R.diffMeta({ source: 'landed', files: [], diff: '', truncated: false, totalBytes: 0 }).label, 'Landed commit');
  assert.equal(R.diffMeta({ source: 'unknown', files: [], diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffMeta({ source: 'worktree', files: [{ path: 'a.js', added: -1, removed: 0 }], diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffMeta({ source: 'worktree', files: 'bad', diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffBytes(512), '512 B');
  assert.equal(R.diffBytes(262144), '256 KiB');
});

// Bug it catches (#4511 D5): two Codex accounts collapsed to one row, while the same account duplicated or unknown invented a row.
test('usageRows and weeklyMeters collapse the same Codex account and separate two Codex accounts', () => {
  const machine = { projects: [{ repo: 'app' }] };
  const same = { codex: { account: 'a@example.com', usedPct: 35, readAt: '2026-12-29T18:05:00Z' },
    codexAccounts: [{ account: 'a@example.com', usedPct: 35, readAt: '2026-12-29T18:05:00Z' }] };
  const sameRows = R.usageRows(machine, null, { limit: same }, [{ repo: 'app', cli: 'codex' }], null, { SEATS: [] });
  assert.equal(sameRows.filter((r) => r.cli === 'codex').length, 1);
  assert.equal(sameRows[0].week.pct, 35);

  const two = { codex: { account: 'b@example.com', usedPct: 42, readAt: '2026-12-29T18:06:00Z' },
    codexAccounts: [
      { account: 'b@example.com', usedPct: 42, readAt: '2026-12-29T18:06:00Z' },
      { account: 'a@example.com', usedPct: 35, readAt: '2026-12-29T18:05:00Z' },
    ] };
  const twoMeters = R.weeklyMeters(machine, null, { limit: two }, [{ repo: 'app', cli: 'codex' }], null, { SEATS: [] });
  assert.deepEqual(Array.from(twoMeters, (m) => [m.shortLabel, m.pct]), [
    ['Codex (b@example.com)', 42],
    ['Codex (a@example.com)', 35],
  ]);
});

