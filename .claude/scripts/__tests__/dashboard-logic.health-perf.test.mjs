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
const { anomalies, waits } = parts['health-perf']({});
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
const { oldMs, installedCode, guardRow, counts, accounts } = parts['health-snap']();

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

test('Health combines two project seats with the host account without merging a local login or using stale usage', () => {
  const a = { name: 'main', email: 'shared@example.com', usedPct: 40, readAt: '2026-12-20T00:00:00Z' };
  const groups = accounts({ host: { name: 'build' }, accounts: { list: [
    { ...a, machine: null }, { ...a, machine: 'build', fiveHourPct: 12, usedFor: ['cards of one: reviews'] },
  ] }, limits: [
    { repo: 'one', account: 'main', uses: ['review'], pct: 43, readAt: '2026-12-21T00:00:00Z' },
    { repo: 'two', account: 'alias', email: a.email, uses: ['build'], pct: 30, readAt: '2026-12-19T00:00:00Z' },
  ] }, [{ repo: 'one', guard: 95 }, { repo: 'two', guard: 95 }]);
  assert.equal(groups.length, 2);
  assert.deepEqual([...groups[1].seats], ['cards of one: reviews', 'cards of two: build and fix']);
  assert.equal(groups[1].usedPct, 43);
  assert.equal(groups[1].fiveHourPct, 12);
  assert.deepEqual([...groups[1].guards], [95]);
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
