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
const { anomalies } = parts['health-perf']({});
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
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/health-snap.js', import.meta.url), 'utf8'), { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { oldMs, installedCode, guardRow } = parts['health-snap']();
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
