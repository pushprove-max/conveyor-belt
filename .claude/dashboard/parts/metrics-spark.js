// SPDX-License-Identifier: Apache-2.0
// An inline SVG builder and sparkline in the Metrics tiles' style (app.css .spark), for the Metrics tiles
// (panels/metrics.js, which passes it on to parts/metrics-rates.js) and the Health panel's Performance tiles
// (parts/health-perf.js), which ask for it by name (DASH_APP.use('metrics-spark')). boot.js loads it before the panels.
(() => {
  'use strict';
  const SVG = 'http://www.w3.org/2000/svg';
  const num = (x) => typeof x === 'number' && Number.isFinite(x);
  // An SVG element with its attributes, and its children.
  function s(tag, attrs, ...kids) {
    const el = document.createElementNS(SVG, tag);
    Object.entries(attrs || {}).forEach(([k, v]) => el.setAttribute(k, String(v)));
    kids.forEach((k) => el.append(k));
    return el;
  }
  // A sparkline of vals: a line through those that are numbers, broken over the others; the last dotted. attrs are
  // the svg's own (its class, after spark, its aria-label). null with fewer than two numbers.
  function spark(vals, attrs = {}) {
    const ps = vals.map((v, i) => (num(v) ? [i, v] : null)), have = ps.filter(Boolean);
    if (have.length < 2) return null;
    const lo = Math.min(...have.map((p) => p[1])), hi = Math.max(...have.map((p) => p[1]));
    const W = 100, H = 28, x = (i) => 3 + (i * (W - 6)) / Math.max(1, vals.length - 1), y = (v) => (hi === lo ? H / 2 : H - 3 - ((v - lo) * (H - 6)) / (hi - lo));
    let d = '', pen = false;
    ps.forEach((p) => { if (!p) { pen = false; return; } d += `${pen ? 'L' : 'M'}${x(p[0]).toFixed(1)} ${y(p[1]).toFixed(1)}`; pen = true; });
    const last = have[have.length - 1];
    const { class: cls, ...rest } = attrs;
    return s('svg', { viewBox: `0 0 ${W} ${H}`, class: `spark${cls ? ` ${cls}` : ''}`, role: 'img', ...rest },
      s('path', { d, class: 'spark-line' }), s('circle', { cx: x(last[0]).toFixed(1), cy: y(last[1]).toFixed(1), r: 2.5, class: 'spark-dot' }));
  }
  window.DASH_APP.part('metrics-spark', () => ({ s, spark }));
})();
