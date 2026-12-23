// SPDX-License-Identifier: Apache-2.0
// An inline SVG builder and sparkline in the Metrics tiles' style (ct-panels.css .spark), and the Metrics charts' legend and
// bar of segments, for the Metrics tiles (panels/metrics.js, which passes the builder on to parts/metrics-rates.js),
// the Metrics sections (parts/metrics-rates.js), the Health panel's Performance tab (parts/health-perf.js) and the
// Tests panel's Suite speed box (parts/tests-suite.js), which ask for it by name (DASH_APP.use('metrics-spark')).
// boot.js loads it before the panels.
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
  // the svg's own (its class, after spark, its aria-label). marks, when given, are ring markers at numeric points:
  // [{ i, class, r, title, attrs }]. null with fewer than two numbers.
  function spark(vals, attrs = {}, marks = []) {
    const ps = vals.map((v, i) => (num(v) ? [i, v] : null)), have = ps.filter(Boolean);
    if (have.length < 2) return null;
    const lo = Math.min(...have.map((p) => p[1])), hi = Math.max(...have.map((p) => p[1]));
    const W = 100, H = 28, x = (i) => 3 + (i * (W - 6)) / Math.max(1, vals.length - 1), y = (v) => (hi === lo ? H / 2 : H - 3 - ((v - lo) * (H - 6)) / (hi - lo));
    let d = '', pen = false;
    ps.forEach((p) => { if (!p) { pen = false; return; } d += `${pen ? 'L' : 'M'}${x(p[0]).toFixed(1)} ${y(p[1]).toFixed(1)}`; pen = true; });
    const last = have[have.length - 1];
    const { class: cls, ...rest } = attrs;
    const rings = marks.map((m) => {
      const p = m && ps[m.i];
      if (!p) return null;
      return s('circle', {
        cx: x(p[0]).toFixed(1), cy: y(p[1]).toFixed(1), r: m.r ?? 3.5,
        ...(m.class ? { class: m.class } : {}), ...(m.attrs || {}),
      }, ...(m.title ? [s('title', null, m.title)] : []));
    }).filter(Boolean);
    return s('svg', { viewBox: `0 0 ${W} ${H}`, class: `spark${cls ? ` ${cls}` : ''}`, role: 'img', ...rest },
      s('path', { d, class: 'spark-line' }), s('circle', { cx: x(last[0]).toFixed(1), cy: y(last[1]).toFixed(1), r: 2.5, class: 'spark-dot' }), ...rings);
  }
  // A chart's legend (.legend): items are [the swatch's class, or null for none, its text], drawn with ctx.h.
  function legend(ctx, items) {
    const h = ctx.h, ul = h('ul', 'legend');
    items.forEach(([cls, text]) => {
      const li = h('li');
      if (cls) { const sw = h('span', `swatch ${cls}`); sw.setAttribute('aria-hidden', 'true'); li.append(sw); }
      li.append(h('span', null, text));
      ul.append(li);
    });
    return ul;
  }
  // One bar of segments (HTML, each its share of the width), with its words for a screen reader: segs are [class,
  // size, hover text]; a segment of no size is left out.
  function segbar(ctx, segs, label) {
    const bar = ctx.h('div', 'segbar');
    bar.setAttribute('role', 'img');
    bar.setAttribute('aria-label', label);
    segs.forEach(([cls, n, title]) => { if (n > 0) { const sp = ctx.h('span', cls); sp.style.flex = String(n); sp.title = title; bar.append(sp); } });
    return bar;
  }
  window.DASH_APP.part('metrics-spark', () => ({ s, spark, legend, segbar }));
})();
