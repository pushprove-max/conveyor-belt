// SPDX-License-Identifier: Apache-2.0
// The Metrics panel's rules that use no page (parts/metrics-rates.js, window.DASH_METRICS_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/metrics-rates.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_APP: { part() {} } } };
vm.runInNewContext(src, ctx);

test('guard windows keep accounts separate and distinguish a missing peak from zero', () => {
  const { guardRows } = ctx.window.DASH_METRICS_RULES;
  const resetsAt = '2026-12-09T06:00:00Z';
  const rows = guardRows([
    { account: '', resetsAt, peakFiveHourPct: 81, peakWeeklyPct: 66, guardSec: 120, holds: 1, warmPings: 3, warmCold: 2 },
    { account: 'other', resetsAt, peakFiveHourPct: null, peakWeeklyPct: 0, guardSec: 0, holds: 0, warmPings: 0, warmCold: 0 },
  ], (ms, opts) => opts.date && new Date(ms).toISOString(), (s) => s / 60, (fraction) => fraction);
  assert.deepEqual(structuredClone(rows), [
    ['Default', '2026-12-09T06:00:00.000Z', 0.81, 0.66, 2, 1, 3, 2],
    ['other', '2026-12-09T06:00:00.000Z', null, 0, 0, 0, 0, 0],
  ]);
});

test('empty history and older snapshots produce no guard table rows', () => {
  const { guardRows } = ctx.window.DASH_METRICS_RULES;
  assert.equal(guardRows([]).length, 0);
  assert.equal(guardRows().length, 0);
  assert.equal(guardRows([{}]).length, 0);
});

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
