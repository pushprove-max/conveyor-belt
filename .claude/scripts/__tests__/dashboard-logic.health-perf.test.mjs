// SPDX-License-Identifier: Apache-2.0
// The Health panel's Performance tab's rules that use no page (parts/health-perf.js, its part's anomalies), called
// with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/health-perf.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, document: { addEventListener() {} } });
const { anomalies, waits, tiles } = parts['health-perf']({});
const reading = (more) => ({ ai: {}, pipeline: {}, ...more });

// Bug it catches: 2.26 / 5.65 * 100 is 39.99999999999999 in floating point, so a /tmp at exactly the 40% limit was
// not a bottleneck and the tab showed the healthy callout.
test('anomalies: a /tmp at exactly its 40% limit is a bottleneck', () => {
  // Array.from: the list is made in the part's own realm, which deepEqual does not take as equal to one made here.
  assert.deepEqual(Array.from(anomalies(reading({ tmpfsGB: { used: 2.26, total: 5.65 } })).host), ['/tmp is 40% full (2.3 / 5.7 GB).']);
});

// Bug it catches (self-heals h0d42282c7925): rounding to one decimal place before the limit check flagged 3.19 / 7.98
// (39.975%, just under the 40% limit) as a /tmp bottleneck.
test('anomalies: a /tmp reading just below the 40% limit is not flagged as a bottleneck', () => {
  assert.deepEqual(Array.from(anomalies(reading({ tmpfsGB: { used: 3.19, total: 7.98 } })).host), []);
});

// The Health panel's Old limit of a kept snapshot (parts/health-snap.js), loaded as the page loads it.
const ctx = { window: { DASH_BENCH_PAGES: [], DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, URL };
for (const file of ['ct-shell-rules', 'health-snap']) {
  vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${file}.js`, import.meta.url), 'utf8'), ctx);
}
const { oldMs, installedCode, guardRow, counts, accounts, accountTitle, accountErrors, cliCards } = parts['health-snap']();

test('Performance rounds long waits into minutes and seconds without losing a zero or an isolated percentile', () => {
  const app = { bind: (fn) => fn() };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) } } });
  const format = app.findingText.clockTook;
  const figures = waits({ start: 0, startP95: 847.136643, push: 59.9, pushP95: 127 }, format);
  assert.deepEqual(Array.from(figures, ([label, value]) => [label, value]), [
    ['Last start wait', '0 s'], ['95th percentile of start waits', '14 min 7 s'],
    ['Last push wait', '1 min 0 s'], ['95th percentile of push waits', '2 min 7 s'],
  ]);
  assert.deepEqual(Array.from(waits({ startP95: 121 }, format), ([, value]) => value), ['2 min 1 s']);
});

test('Health counts every fine check in the heading but only faults and warnings on the tab', () => {
  const mixed = counts([2, 1, 0, 2, 1]);
  assert.equal(mixed.heading, 'Health Checks (1 fault · 2 warnings · 2 fine)');
  assert.equal(mixed.badge, 3);
  assert.equal(counts([2]).badge, 0);
});

// Bug it catches (#4580): counts() collapsed faults and warnings into one number with no separate fault count,
// so warning-only Health checks showed a red Telemetry badge.
test('counts returns faults separately from the combined badge count', () => {
  const warns = counts([1, 1, 2]);
  assert.deepEqual([warns.faults, warns.badge], [0, 2]);
  const mixed = counts([0, 1, 2]);
  assert.deepEqual([mixed.faults, mixed.badge], [1, 2]);
  const fine = counts([2, 2]);
  assert.deepEqual([fine.faults, fine.badge], [0, 0]);
  const empty = counts([]);
  assert.deepEqual([empty.faults, empty.badge], [0, 0]);
});

// Bug it catches (#4510): accounts() grouped by machine, so one email signed in on both machines produced two cards
// instead of one shared limit with both machines' uses and the newest reading.
test('Health merges one email across machines with both uses and matches a no-email limit on its own machine', () => {
  const email = 'shared@example.com';
  const groups = accounts({ host: { name: 'build' }, accounts: { list: [
    { machine: null, name: 'main', email, usedPct: 35, fiveHourPct: 5, readAt: '2026-12-19T00:00:00Z', cards: false, others: false, usedFor: ["this machine's Foreman"] },
    { machine: 'build', name: 'main', email, usedPct: 40, fiveHourPct: 12, readAt: '2026-12-20T00:00:00Z', cards: true, others: true, usedFor: ['cards of one: reviews'] },
  ] }, limits: [
    { repo: 'one', account: 'main', uses: ['review'], pct: 43, readAt: '2026-12-21T00:00:00Z' },
    { repo: 'two', account: 'alias', email, uses: ['build'], pct: 30, readAt: '2026-12-19T00:00:00Z' },
  ] }, [{ repo: 'one', guard: 95 }, { repo: 'two', guard: 95 }]);
  assert.equal(groups.length, 1);
  assert.deepEqual([...groups[0].seats], ["this machine's Foreman", 'cards of one: reviews', 'cards of two: build and fix']);
  assert.equal(groups[0].usedPct, 43);
  assert.equal(groups[0].fiveHourPct, 12);
  assert.equal(groups[0].cards, true);
  assert.equal(groups[0].others, true);
  assert.deepEqual([...groups[0].guards], [95]);
  assert.equal(accountTitle(groups[0], false, false), 'Claude limit');
});

// Bug it catches (#4510 E16): Health Status omitted an uncovered Board login in d.limit when accounts.list was empty
// and d.limits held a separate build account email.
test('Health includes an uncovered d.limit Board account and merges it when emails match', () => {
  const separate = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [] },
    limits: [{ repo: 'p0', account: 'work', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    limit: { usedPct: 12, readAt: '2026-12-29T18:00:00Z', account: { email: 'board@example.com' } },
  }, [{ repo: 'p0', guard: 90 }]);
  assert.deepEqual(Array.from(separate, (a) => [a.email, a.usedPct]), [['build@example.com', 68], ['board@example.com', 12]]);

  const same = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [] },
    limits: [{ repo: 'p0', account: 'work', email: 'build@example.com', pct: 68, readAt: '2026-12-29T18:00:00Z' }],
    limit: { usedPct: 12, readAt: '2026-12-29T18:00:00Z', account: { email: 'build@example.com' } },
  }, [{ repo: 'p0', guard: 90 }]);
  assert.deepEqual(Array.from(same, (a) => [a.email, a.usedPct]), [['build@example.com', 68]]);
});

// Bug it catches (#4510): readings without an email must stay separate across machines, and two emails must show each
// email in the card title.
test('Health keeps no-email logins separate across machines and puts each email in the title when there are two', () => {
  const noEmail = accounts({ host: { name: 'build' }, accounts: { list: [
    { machine: null, name: 'default', email: null, usedPct: 10 },
    { machine: 'build', name: 'default', email: null, usedPct: 20 },
  ] } });
  assert.equal(noEmail.length, 2);
  assert.equal(accountTitle(noEmail[0], true, false), 'Claude limit (default on this machine)');
  assert.equal(accountTitle(noEmail[1], true, false), 'Claude limit (default on build)');

  const twoEmails = accounts({ host: { name: 'build' }, accounts: { list: [
    { machine: null, name: 'default', email: 'a@example.com', usedPct: 10 },
    { machine: 'build', name: 'default', email: 'b@example.com', usedPct: 20 },
  ] } });
  assert.equal(twoEmails.length, 2);
  assert.equal(accountTitle(twoEmails[0], true, false), 'Claude limit (a@example.com)');
  assert.equal(accountTitle(twoEmails[1], true, false), 'Claude limit (b@example.com)');
});

// Bug it catches (#4510): a local cards:false reading hid an unknown host cards:null reading as Idle, and an expired
// login on one machine lost its machine name when the other machine had the first or fresh reading.
test('Health preserves unknown card use and names the failing machine on a cross-machine login error', () => {
  const [account] = accounts({ host: { name: 'build' }, accounts: { list: [
    { machine: null, name: 'default', email: 'shared@example.com', usedPct: 68, readAt: '2026-12-20T00:00:00Z', cards: false },
    { machine: 'build', name: 'default', email: 'shared@example.com', usedPct: null, error: 'HTTP 401 Unauthorized', cards: null },
  ] } });
  assert.equal(account.cards, null);
  assert.equal(account.errors[0].machine, 'build');
  assert.deepEqual(Array.from(accountErrors(account, true), (e) => ({ ...e })), [{ label: 'default on build: Not read', where: 'build', error: 'HTTP 401 Unauthorized' }]);
});

// Bug it catches (#4510 E3): an HTTP 401 error on a login with a recent cached reading (under 15 min) was dropped,
// hiding the expired login and machine name on a shared Claude card.
test('Health keeps an expired login error even when its cached reading is fresh', () => {
  const [account] = accounts({ host: { name: 'build' }, accounts: { list: [
    { machine: null, name: 'default', email: 'shared@example.com', usedPct: 68, readAt: '2026-12-20T00:05:00Z', cards: false },
    { machine: 'build', name: 'default', email: 'shared@example.com', usedPct: 68, readAt: '2026-12-20T00:00:00Z', error: 'HTTP 401 Unauthorized', cards: true },
    { machine: 'build', name: 'other', email: 'shared@example.com', usedPct: 50, readAt: '2026-12-20T00:00:00Z', error: 'rate limited (429)', cards: false },
  ] } }, [], () => false);
  assert.equal(account.errors.length, 1);
  assert.equal(account.errors[0].name, 'default');
  assert.equal(account.errors[0].machine, 'build');
  assert.equal(account.errors[0].error, 'HTTP 401 Unauthorized');
});

test('a second login cannot hide its error or leave older usage and reset figures on the shared account', () => {
  const login = { machine: 'host', email: 'shared@example.com' };
  const [account] = accounts({ host: { name: 'host' }, accounts: { list: [
    { ...login, name: 'old', usedPct: 40, fiveHourPct: 12, readAt: '2026-12-20', resetsAt: '2026-12-21' },
    { ...login, name: 'expired', usedPct: null, error: 'HTTP 401 Unauthorized' },
    { ...login, name: 'new', usedPct: 10, fiveHourPct: 4, readAt: '2026-12-22', resetsAt: '2026-12-28' },
  ] } });
  assert.equal(account.errors[0].name, 'expired');
  assert.equal(account.errors[0].error, 'HTTP 401 Unauthorized');
  assert.equal(account.fiveHourPct, 4);
  assert.equal(account.resetsAt, '2026-12-28');
});

test('a five-hour hold or missing reading cannot replace or erase the configured weekly guard', () => {
  const records = [
    { repo: 'held', guard: { at: 80, window: 'five_hour', fiveHourAt: 80 } },
    { repo: 'off', guard: { at: 85, window: null, fiveHourAt: 85 } },
    { repo: 'week', guard: { at: 90, window: null, fiveHourAt: 90 } },
  ];
  const projects = [{ repo: 'week', guard: 90 }, { repo: 'off', guard: null }, { repo: 'held', guard: 95 }];
  const [account] = accounts({ host: { local: true }, records, limits: records.map(({ repo }) => ({ repo })) }, projects);
  assert.deepEqual([...account.guards], [95, 90]);
});

test('Health distinguishes an outage hold from a reset or 429 wait even without five-hour data', () => {
  assert.equal(guardRow(null), null);
  for (const [state, chip] of Object.entries({
    'no-subscription': 'No subscription', 'never-read': 'Never read', fresh: 'Fresh',
    'stale-held': 'Held until reset', 'reset-pending': 'Awaiting reading after reset', backoff: 'Waiting after 429',
  })) {
    const row = guardRow({ state, fiveHourAvailable: false });
    assert.equal(row.chip, chip);
    assert.equal(row.text, 'Five-hour usage unavailable');
  }
  assert.equal(guardRow({ state: 'stale-held', fiveHourAvailable: true }).text, 'Five-hour usage available');
});

// Bug it catches (#3227): a Board the plugin installed showed the project's unpushed commits as its own code "Not
// updated", with a push by hand as the next step. An install record is Installed with the install's version and no
// next step; a checkout's record (no install) is not drawn as one.
test('installedCode: an install record is Installed; a checkout record is not', () => {
  assert.deepEqual({ ...installedCode({ install: '0123456789ab', error: null, ahead: null }) },
    { chip: 'Installed', tone: 'ok', text: "The Board runs from the plugin's install 0123456789ab." });
  assert.equal(installedCode({ install: 'install' }).text, "The Board runs from the plugin's install.", 'a folder with no version');
  assert.equal(installedCode({ error: 'main has 2 commit(s) that origin/main does not; it is left as it is', ahead: 2 }), null);
  assert.equal(installedCode(null), null);
});

// Bug it catches: with no live feed the Board polls `conveyor.sh snapshot` (dashboard_panels.sh), which gives the
// build p95 but no snapshotEvery, and the limit ignored the p95: a 4-minute-old snapshot of a host whose builds take
// 168 s at the p95 showed Old against a one-minute limit.
test('oldMs: with no snapshotEvery the limit still counts the build time', () => {
  assert.equal(oldMs(null, 168), 636000, 'two builds and the maximum five minutes of rest');
  assert.equal(oldMs(30, 24), 150000, 'a normal cooldown must not show Old');
  assert.ok(oldMs(null, 168) > 240000, 'a 4-minute-old snapshot is not Old');
  assert.equal(oldMs(null, null), 60000, 'with neither, one minute');
  assert.equal(oldMs(120, 168), 756000, 'with every');
});

// Bug it catches (#4510 E2): when a signed-out build login lost its email before the kept project snapshot did,
// matching email first left the signed-out login on a second row.
test('Health merges a signed-out login that lost its email into the matching email row', () => {
  const groups = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [
      { machine: null, name: 'default', email: 'shared@example.com', usedPct: 12, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'work', email: null, error: 'HTTP 401' },
    ] },
    limits: [
      { repo: 'p0', account: 'work', email: 'shared@example.com', pct: 68, readAt: '2026-12-29T18:05:00Z' },
    ],
  }, [{ repo: 'p0', guard: 90 }], () => false);
  assert.equal(groups.length, 1);
  assert.equal(groups[0].email, 'shared@example.com');
  assert.equal(groups[0].usedPct, 68);
  assert.equal(groups[0].errors.length, 1);
  assert.equal(groups[0].errors[0].error, 'HTTP 401');
  assert.equal(groups[0].logins.length, 2);
});

// Bug it catches (#4510 E2): a signed-out login sharing a configDir under another alias in listedAs stayed on a second row.
test('Health merges a signed-out login matched through listedAs', () => {
  const groups = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [
      { machine: 'buildbox', name: 'acct-b', listedAs: ['acct-a', 'acct-b'], email: null, error: 'HTTP 401' },
    ] },
    limits: [
      { repo: 'p0', account: 'acct-a', email: 'shared@example.com', pct: 68, readAt: '2026-12-29T18:05:00Z' },
    ],
  }, [{ repo: 'p0', guard: 90 }], () => false);
  assert.equal(groups.length, 1);
  assert.equal(groups[0].email, 'shared@example.com');
  assert.equal(groups[0].usedPct, 68);
  assert.equal(groups[0].errors[0].error, 'HTTP 401');
});

// Bug it catches (F2, E2): a signed-out named account pointing at ~/.claude (default: true, listedAs: ['work'])
// stayed on a second row beside the implicit default build account in Health Status once it lost its email.
test('Health merges a signed-out named account marked default', () => {
  const groups = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [
      { machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, error: 'HTTP 401' },
    ] },
    limits: [
      { repo: 'p0', account: null, email: 'shared@example.com', pct: 68, readAt: '2026-12-29T18:05:00Z' },
      { repo: 'p0', account: 'work', email: null, pct: null, readAt: null },
    ],
  }, [{ repo: 'p0', guard: 90 }], () => false);
  assert.equal(groups.length, 1);
  assert.equal(groups[0].email, 'shared@example.com');
  assert.equal(groups[0].usedPct, 68);
  assert.equal(groups[0].errors[0].error, 'HTTP 401');
});

// Bug it catches (E1): a named account pointing at ~/.claude (default: true) collided with a separate account
// literally named "default" at ~/.claude-other in Health Status.
test('Health keeps implicit default separate from an account literally named default', () => {
  const groups = accounts({
    host: { name: 'buildbox', local: false },
    accounts: { list: [
      { machine: 'buildbox', name: 'default', listedAs: ['default'], default: false, email: 'other@example.com', usedPct: 20, readAt: '2026-12-29T18:00:00Z' },
      { machine: 'buildbox', name: 'work', listedAs: ['work'], default: true, email: null, error: 'HTTP 401' },
    ] },
    limits: [
      { repo: 'p0', account: 'default', email: 'other@example.com', pct: 20, readAt: '2026-12-29T18:00:00Z' },
      { repo: 'p0', account: 'work', email: 'work@example.com', pct: 68, readAt: '2026-12-29T18:05:00Z' },
    ],
  }, [{ repo: 'p0', guard: 90 }], () => false);
  assert.equal(groups.length, 2);
  const byEmail = new Map(groups.map((g) => [g.email, g]));
  assert.equal(byEmail.get('other@example.com').usedPct, 20);
  assert.equal(byEmail.get('other@example.com').errors.length, 0);
  assert.equal(byEmail.get('work@example.com').usedPct, 68);
  assert.equal(byEmail.get('work@example.com').errors[0].error, 'HTTP 401');
});

// Bug it catches (#4511 D5): Health cliCards omitted account names when two Codex accounts are present.
test('Health cliCards keeps Codex limit unlabeled for one account and labels both for two accounts', () => {
  const one = cliCards([{ cli: 'codex', account: 'a@example.com', week: { pct: 35 } }]);
  assert.deepEqual(Array.from(one, (c) => c.title), ['Codex limit']);
  const two = cliCards([
    { cli: 'codex', account: 'a@example.com', week: { pct: 35 } },
    { cli: 'codex', account: 'b@example.com', week: { pct: 42 } },
  ]);
  assert.deepEqual(Array.from(two, (c) => c.title), ['Codex limit (a@example.com)', 'Codex limit (b@example.com)']);
});

// Bug it catches (#4588): Performance ignored Antigravity sessions with no times instead of showing
// "Not measured: Antigravity", and let an unmeasured CLI with more sessions blank out Codex's headline figures.
test('Performance tiles show Codex figures and name unmeasured CLIs', () => {
  const list = tiles(reading({
    ai: {
      codex: { sessions: 1, outputTokPerSec: 42.5, ttftSec: 1.2, retries: { 429: 0, 529: 0 }, cacheHitPct: 75, peakContextTokens: 8000, autoCompactions: 0 },
      antigravity: { sessions: 3 },
    },
    trend: { points: [] },
    series: { points: [] },
    since: '2026-12-30T00:00:00Z',
  }));
  const byKey = new Map(Array.from(list, (t) => [t[0], t]));
  assert.equal(byKey.get('ai')[2], '42.5 tok/s');
  assert.deepEqual(Array.from(byKey.get('ai')[3]), ['Codex: 42.5 tok/s, TTFT 1.2 s, retries 429: 0, 529: 0', 'Not measured: Antigravity']);
  assert.equal(byKey.get('cache')[2], '75% hit');
  assert.deepEqual(Array.from(byKey.get('cache')[3]), ['Codex: 75% hit, peak 8000 tokens, 0 compactions', 'Not measured: Antigravity']);
});

