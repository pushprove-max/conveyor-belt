// SPDX-License-Identifier: Apache-2.0
// The Metrics panel's rules that use no page (parts/metrics-rates.js, window.DASH_METRICS_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/metrics-rates.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_APP: { part() {} } } };
vm.runInNewContext(src, ctx);
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/metrics-read.js', import.meta.url), 'utf8'), ctx.window);

test('unpriced reviewer stays visible without a seventh model row', () => {
  const byModel = { reviewer: { checks: 3, usd: null } };
  for (let usd = 1; usd <= 6; usd++) byModel[usd] = { usd };
  const rows = ctx.window.DASH_METRICS_RULES.modelRows({ totals: { perLanded: { byModel } } });
  assert.equal(rows.length, 6);
  assert.equal(rows[4].usd, 3);
  assert.equal(rows[5].id, 'reviewer');
});

test('Safety checks keep cached input, missing history and an unknown price separate from zero', () => {
  const part = { model: 'reviewer', checks: 2, usage: { input: 13, read: 83, write: 4, output: 3 }, usd: null };
  const step = { stats: { approvals: { parts: [part] } } };
  const [total, missing] = ctx.window.DASH_METRICS_RULES.safety([step, step, { stats: { approvals: { missing: true } } }]);
  assert.deepEqual({ ...total }, { model: 'reviewer', checks: 4, input: 200, read: 166, output: 6, usd: null });
  assert.equal(missing.missing, true);
});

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

// Bug it catches: selecting the first build step instead of the last in Recent cards, or mishandling missing effort / timeline.
test('builderOf and builderSaid pick the last build step with a model', () => {
  const { builderOf, builderSaid } = ctx.window.DASH_METRICS_RULES;
  const name = (m) => `name:${m}`;
  const multi = {
    timeline: [
      { step: 'build', model: 'first-model', effort: 'low' },
      { step: 'review', model: 'rev-model', effort: 'high' },
      { step: 'build', model: '', effort: 'high' },
      { step: 'build', model: 'last-model', effort: 'high' },
      { step: 'fix', model: 'fix-model', effort: 'medium' },
    ],
  };
  assert.deepEqual(structuredClone(builderOf(multi)), { model: 'last-model', effort: 'high' });
  assert.equal(builderSaid(multi, name), 'name:last-model · high');
  assert.deepEqual(structuredClone(builderOf({ timeline: [{ step: 'build', model: 'solo' }] })), { model: 'solo', effort: null });
  assert.equal(builderSaid({ timeline: [{ step: 'build', model: 'solo' }] }, name), 'name:solo');
  assert.equal(builderOf({ timeline: [{ step: 'review', model: 'rev' }] }), null);
  assert.equal(builderOf({}), null);
  assert.equal(builderSaid({}, name), '—');
});

// Bug it catches: Recent cards Lead / Run showing "— (— run)" when both times are missing, or dropping a single present value.
test('leadSaid formats lead and run seconds and collapses double dashes to one dash', () => {
  const { leadSaid } = ctx.window.DASH_METRICS_RULES;
  const sec = (v) => (typeof v === 'number' ? `${v}s` : '—');
  assert.equal(leadSaid({ leadSec: 120, runSec: 45 }, sec), '120s (45s run)');
  assert.equal(leadSaid({ leadSec: null, runSec: 45 }, sec), '— (45s run)');
  assert.equal(leadSaid({ leadSec: 120, runSec: null }, sec), '120s (— run)');
  assert.equal(leadSaid({}, sec), '—');
});

// Bug it catches: Recent cards showing a restarted-card "this run" block for single-run cards or omitting its formatted fields.
test('runsOf returns the restarted-card summary only when runs > 1 and thisRun is present', () => {
  const { runsOf } = ctx.window.DASH_METRICS_RULES;
  const fmt = {
    sec: (v) => (typeof v === 'number' ? `${v}s` : '—'),
    money: (v, est) => (typeof v === 'number' ? `${est ? '~' : ''}$${v}` : '—'),
    tokens: (v) => (typeof v === 'number' ? `${v}t` : '—'),
  };
  assert.equal(runsOf({ runs: 1, thisRun: { runSec: 10 } }, fmt), null);
  assert.equal(runsOf({ runs: 2 }, fmt), null);
  assert.equal(runsOf({}, fmt), null);
  const got = runsOf({
    runs: 3,
    runSec: 90,
    thisRun: {
      usd: 2.5, estimate: true, runSec: 30, buildSec: 10, reviewSec: 5,
      fixSec: 4, testSec: 6, tokens: 1200, reviews: 2, fixes: 1, testRuns: 3,
    },
  }, fmt);
  assert.deepEqual(structuredClone(got), {
    runs: 3, inAll: '90s', cost: '~$2.5', run: '30s', build: '10s',
    review: '5s', fix: '4s', test: '6s', tokens: '1200t', reviews: 2, fixes: 1, testRuns: 3,
  });
});

// Bug it catches (#4588): Metrics printed average safety-check counts unrounded (e.g. "9.1948 checks").
test('avg rounds average counts to one decimal place and keeps non-numbers null', () => {
  const { avg } = ctx.window.DASH_METRICS_RULES;
  assert.equal(avg(9.1948), '9.2');
  assert.equal(avg(3), '3.0');
  assert.equal(avg(0), '0.0');
  assert.equal(avg(null), null);
  assert.equal(avg('9.1948'), null);
});
