// SPDX-License-Identifier: Apache-2.0
// The age past which Health shows a kept snapshot as Old, as data, with no page: oldMs (parts/health-snap.js). That
// the panel's Old row draws by it: dashboard-view.ct2-telemetry.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/health-snap.js', import.meta.url), 'utf8');
const { oldMs } = (() => {
  let make = null;
  new Function('window', SRC)({ DASH_APP: { part: (name, f) => { make = f; } } });
  return make({});
})();
const MIN = 60000;

// Bug it catches (#2950): the limit gave a build 30 s, so on a host whose builds take minutes (p95 168 s) a snapshot
// read every 60 s showed Old before the next one was ready. 60 s and 1.5 x 168 s: 312 s, past 4 minutes, under 6.
test('oldMs: a read every 60 s and builds of p95 168 s wait 312 s, so Old shows at 6 minutes and not at 4', () => {
  const ms = oldMs(60, 168);
  assert.equal(ms, 312000);
  assert.ok(4 * MIN < ms && ms < 6 * MIN, `4 min < ${ms} ms < 6 min`);
});

// Bug it catches: a host with no build times yet (null: fewer than 5 builds), or a p95 the page does not understand,
// gave the snapshot no time for its build or put Old off for ever. It keeps today's 30 s for the build.
test('oldMs: with snapshotBuildP95 null, missing or not a number of seconds over 0, the build counts 30 s as before', () => {
  for (const p95 of [null, undefined, '168', 0, -5, NaN, Infinity, true]) {
    assert.equal(oldMs(60, p95), 90000, `p95 ${String(p95)}`);
    assert.equal(oldMs(300, p95), 330000, `p95 ${String(p95)} with every 300`);
  }
});

// Bug it catches: a fast host (p95 under 20 s) got less than the 30 s for the read it had before.
test('oldMs: a p95 whose 1.5 x is under 30 s still gives the build 30 s', () => {
  assert.equal(oldMs(300, 4), 330000);
});

// Bug it catches: with no snapshotEvery (no live feed, or one the page does not understand) the p95 alone moved the
// limit; the row keeps its one minute, as before, whatever the build takes.
test('oldMs: with no snapshotEvery the limit is one minute, whatever the p95', () => {
  for (const every of [null, undefined, '300', 0, -1, NaN]) assert.equal(oldMs(every, 168), MIN, `every ${String(every)}`);
  assert.equal(oldMs(10, null), MIN, 'a limit under a minute is a minute');
});
