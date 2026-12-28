// SPDX-License-Identifier: Apache-2.0
// The one read of a window of metrics.rates (h24 or d7: conveyor/jq/metrics.jq rates()) for the three places that draw
// it: the Board's Metrics panel (parts/metrics-rates.js), /units (hooks/sources.ts imports this file) and the /units
// view in Claude Desktop (desktop/units-mcp/server.py puts this file in view.html). Each place gives the figures in its
// own form. It sets DASH_METRICS_READ on the global object, as it uses nothing of the page.
(() => {
  'use strict';
  // The model steps of Cost by step and the steps of Time in each step, in the mockup's order: [key, name].
  const STEPS = [['build', 'Build'], ['review', 'Review'], ['judge', 'Judge'], ['fix', 'Fix']];
  const TIMES = [['slotWait', 'Slot wait'], ['build', 'Build'], ['review', 'Review'], ['fix', 'Fix'], ['tests', 'Tests'], ['landing', 'Landing'], ['toPush', 'To push']];
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const or = (v) => (num(v) ? v : null);
  // Cost by step: each model step's dollars, its share of the window's dollars (null when the window has none), and
  // its dollars per landed card in the window and in the period before it (W.prev).
  function stepCosts(W) {
    const by = obj(W.byStep) || {}, pby = obj(obj(W.prev) && W.prev.byStep) || {}, total = num(W.usd) && W.usd > 0 ? W.usd : null;
    return STEPS.map(([key, name]) => {
      const x = obj(by[key]) || {}, p = obj(pby[key]) || {};
      return { key, name, usd: or(x.usd), share: total !== null && num(x.usd) ? x.usd / total : null, per: or(x.perLandedUsd), prevPer: or(p.perLandedUsd) };
    });
  }
  // Time in each step, per landed card: the steps that have a median, with their 90th percentile (null when none).
  function stepTimes(W) {
    const ss = obj(W.stepSec) || {};
    return TIMES.flatMap(([key, name]) => { const x = obj(ss[key]) || {}; return num(x.p50) ? [{ key, name, p50: x.p50, p90: or(x.p90) }] : []; });
  }
  // Per landed card, by model (totals.perLanded.byModel): each model's id, dollars, tokens (null when not given),
  // estimate (true when priced as one), steps and share of all the dollars, the most dollars first. Past the fifth of
  // more than six, one row of the rest, with id null (`other`): their sums, tokens null when one has none, and the
  // steps of each.
  function models(W, limit = 6) {
    const T = obj(W.totals) || {}, by = obj(obj(T.perLanded) && T.perLanded.byModel) || {};
    const steps = (x) => (Array.isArray(x.steps) ? x.steps.filter((s) => typeof s === 'string') : []);
    const m = Object.entries(by).filter(([, x]) => obj(x) && num(x.usd)).sort((a, b) => b[1].usd - a[1].usd)
      .map(([id, x]) => ({ id, usd: x.usd, tokens: or(x.tokens), estimate: x.estimate > 0, steps: steps(x) }));
    const rest = m.slice(limit - 1), all = m.reduce((a, x) => a + x.usd, 0);
    const rows = m.length <= limit ? m : [...m.slice(0, limit - 1), { id: null, usd: rest.reduce((a, x) => a + x.usd, 0),
      tokens: rest.every((x) => x.tokens !== null) ? rest.reduce((a, x) => a + x.tokens, 0) : null,
      estimate: rest.some((x) => x.estimate), steps: [...new Set(rest.flatMap((x) => x.steps))].sort() }];
    return rows.map((x) => ({ ...x, share: all > 0 ? x.usd / all : null }));
  }
  globalThis.DASH_METRICS_READ = { STEPS, TIMES, stepCosts, stepTimes, models };
})();
