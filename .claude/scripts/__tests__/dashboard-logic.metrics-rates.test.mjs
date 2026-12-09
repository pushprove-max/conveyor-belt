// SPDX-License-Identifier: Apache-2.0
// The Metrics panel's rules that use no page (parts/metrics-rates.js, window.DASH_METRICS_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/metrics-rates.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_APP: { part() {} } } };
vm.runInNewContext(src, ctx);

// Bug it catches: with a reading of the weekly limit and no running hour in the last 24 hours, limproj() gives no hours
// to the reset, and Cards before the reset said "the weekly limit was not read" beside the limit tile's reading.
test('resetWhy: a reading with no running hour says so, not that the limit was not read', () => {
  const R = ctx.window.DASH_METRICS_RULES.resetWhy, why = 'not enough cards yet';
  assert.equal(R(true, { ptsPerHour: null, projectedPct: null, hoursToReset: null }, why), 'no running hour yet');
  assert.equal(R(false, { ptsPerHour: null, projectedPct: null, hoursToReset: null }, why), 'the weekly limit was not read');
  assert.equal(R(true, { ptsPerHour: 0.5, projectedPct: null, hoursToReset: null }, why), 'the time of the reset was not read');
  assert.equal(R(true, { ptsPerHour: 0.5, projectedPct: 60, hoursToReset: 30 }, why), why);
  assert.equal(R(true, {}, why), 'no running hour yet', 'a snapshot with no limitProjection');
});
