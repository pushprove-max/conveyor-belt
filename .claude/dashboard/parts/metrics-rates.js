// SPDX-License-Identifier: Apache-2.0
// The Metrics panel's sections by running hour (#1774, the owner's mockup), for the period picked (24 hours or 7 days):
// six tiles, the previous period, the two trend charts, cost by step, time in each step, by model, by project, reviews to land, quality and
// rework, the 7 days by hour with today's slots, the projection and the most costly cards. They draw a record's
// metrics.rates ({h24, d7, heat}: conveyor/jq/metrics.jq rates()), metrics.projection and toReset, and the machine's
// limitProjection and limitHistory (.claude/scripts/dashboard_panels.sh). A running hour is a clock hour in which a
// step ran (priced or not) or a card landed; every other hour is idle, gray in the charts and in the grid. The panel computes no sum:
// a share is a part's dollars over the window's, and a change a figure less its figure of the period before, with the
// percent as a whole number. Part of panels/metrics.js, which asks for it by name (DASH_APP.use) and gives it its kit
// (K); boot.js loads it before the panels.
(() => {
  'use strict';
  let K, C;  // the panel's kit, and the panel's ctx of the draw in progress
  const PERIODS = {
    d7: { tab: '7 days', name: 'last 7 days', prev: 'previous 7 days', bucket: 'average per running hour, by day' },
    h24: { tab: '24 hours', name: 'last 24 hours', prev: 'previous 24 hours', bucket: 'per running hour' },
  };
  // The figures of Cost by step, Time in each step and By model: the read Pulse and the Desktop view share
  // (parts/metrics-read.js, loaded before this part).
  const READ = () => window.DASH_METRICS_READ;
  const FILL = { build: 'fill-s1', review: 'fill-s2', judge: 'fill-s3', fix: 'fill-s4' };
  const IDLE = 'no running hour yet', IDLE_HOUR = 'idle, no step ran and no card landed';
  // Why Cards before the reset has no figure, given whether the weekly limit has a reading (read) and the machine's
  // limitProjection (lp; limproj(), dashboard_panels.sh, gives no rate and no hours to the reset when no hour ran in the
  // last 24 hours, and no hours when the reset time is not read): the limit not read; no running hour, as the limit
  // tile says; the reset time not read; else why, the reason of the cards' rate. Tested with no page in
  // dashboard-logic.metrics-rates.test.mjs.
  function resetWhy(read, lp, why) {
    if (!read) return 'the weekly limit was not read';
    if (!Number.isFinite(lp.ptsPerHour)) return IDLE;  // Number.isFinite: false for a value of no number type too
    return Number.isFinite(lp.hoursToReset) ? why : 'the time of the reset was not read';
  }
  function guardRows(windows, stamp, sec, pct) {
    const peak = (v) => pct(Number.isFinite(v) ? v / 100 : null);
    return objs(windows).filter((w) => Number.isFinite(Date.parse(w.resetsAt))).map((w) => [
      w.account || 'Default', stamp(Date.parse(w.resetsAt), { date: true }),
      peak(w.peakFiveHourPct), peak(w.peakWeeklyPct), sec(w.guardSec), w.holds, w.warmPings, w.warmCold,
    ]);
  }
  // A model and its effort as one label: '<model> · <effort>', or the model alone.
  const modelSaid = (modelName, x) => `${modelName(x.model)}${x.effort ? ` · ${x.effort}` : ''}`;
  // A card's builder: the model (and effort) of its last build step in its timeline; null with none.
  const builderOf = (m) => (m && Array.isArray(m.timeline) ? m.timeline : []).filter((st) => st && st.step === 'build' && typeof st.model === 'string' && st.model)
    .map((st) => ({ model: st.model, effort: typeof st.effort === 'string' ? st.effort : null })).pop() || null;
  // A Recent cards row's Builder label (modelSaid, or '—' with no build step) and Lead / Run ('—' with neither).
  const builderSaid = (m, modelName, none = '—') => { const b = builderOf(m); return b ? modelSaid(modelName, b) : none; };
  const leadSaid = (m, sec, none = '—') => {
    const s = `${sec(m && m.leadSec)} (${sec(m && m.runSec)} run)`;
    return s === `${none} (${none} run)` ? none : s;
  };
  // A restarted card's runs breakdown (m.runs > 1 and m.thisRun): formatted values for its row, or null for a single run.
  function runsOf(m, { sec, money, tokens }) {
    const n = m && typeof m.runs === 'number' && Number.isFinite(m.runs) ? m.runs : null;
    const t = m && m.thisRun && typeof m.thisRun === 'object' ? m.thisRun : null;
    if (n === null || n <= 1 || !t) return null;
    return { runs: n, inAll: sec(m.runSec), cost: money(t.usd, t.estimate === true), run: sec(t.runSec),
      build: sec(t.buildSec), review: sec(t.reviewSec), fix: sec(t.fixSec), test: sec(t.testSec),
      tokens: tokens(t.tokens), reviews: t.reviews, fixes: t.fixes, testRuns: t.testRuns };
  }
  function safety(steps) {
    const rows = new Map();
    for (const step of steps || []) {
      const approvals = step.stats?.approvals;
      if (approvals?.missing) rows.set(null, { missing: true });
      for (const { model, checks, usage, usd } of approvals?.parts || []) {
        const row = rows.get(model) || { model, checks: 0, input: 0, output: 0, read: 0, usd: 0 };
        row.checks += checks;
        row.input += usage.input + usage.read + usage.write;
        row.read += usage.read;
        row.output += usage.output;
        row.usd = row.usd === null || usd == null ? null : row.usd + usd;
        rows.set(model, row);
      }
    }
    return [...rows.values()];
  }
  function modelRows(W) {
    const checks = Object.entries(W.totals?.perLanded?.byModel || {})
      .filter(([, x]) => x?.checks && x.usd === null).map(([id, x]) => ({ id, ...x, share: null }));
    return [...READ().models(W, Math.max(1, 6 - checks.length)), ...checks];
  }
  const avg = (v) => (typeof v === 'number' && Number.isFinite(v) ? v.toFixed(1) : null);
  window.DASH_METRICS_RULES = { resetWhy, guardRows, modelSaid, builderOf, builderSaid, leadSaid, runsOf, safety, modelRows, avg };
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const objs = (v) => (Array.isArray(v) ? v.filter(obj) : []);
  const h = (...a) => C.h(...a);
  const num = (v) => K.num(v);
  const rate = (v) => K.rate(v);
  const money = (v, est) => (num(v) ? C.money(v, Boolean(est)) : K.NONE);
  const dur = (v) => (num(v) ? C.dur(v) : K.NONE);
  const pts = (v) => `${Math.round(v * 1000) / 10} pts`;
  const left = (n) => (num(n) && n > 0 ? ` (${n} ${n === 1 ? 'step' : 'steps'} not priced, left out)` : '');
  // A period's dollars with steps left out are only part of its cost: said beside the figure, as the cost tile says it.
  const periodUsd = (w) => (v) => (num(v) ? `${money(v, w.estimate > 0)}${left(w.leftOut)}` : K.NONE);
  // A dollar figure that leaves steps out or holds an estimate is no exact one: no change is drawn from it.
  const exact = (w) => obj(w) && !(w.leftOut > 0) && !(w.estimate > 0);
  // A record that has the sums by running hour (a snapshot from before them has none, and keeps the panel's older tiles).
  const has = (r) => Boolean(obj(r) && obj(r.rates) && obj(r.rates.h24) && obj(r.rates.d7));

  function none(why) { const p = h('p', 'metric-none'); p.append(h('span', 'none-value', K.NONE), h('span', 'unknown', why)); return p; }
  function figure(key, title, body) {
    const f = h('figure', 'chart');
    f.dataset.chart = key;
    f.append(h('figcaption', 'group-title', title), ...[].concat(body).filter(Boolean));
    return f;
  }
  function grid(cls, ...kids) { const g = h('div', `metric-charts${cls ? ` ${cls}` : ''}`); g.append(...kids); return g; }
  // The legend and the bar of segments, shared with the Health panel's Performance tab (parts/metrics-spark.js).
  const legend = (items) => window.DASH_APP.use('metrics-spark').legend(C, items);
  const segbar = (segs, label) => window.DASH_APP.use('metrics-spark').segbar(C, segs, label);
  // The change on the period before: an arrow, its size and the percent of the figure before. better: 'up' or 'down'
  // (green when better, red when worse), or null for no color (cost per running hour).
  function change(now, before, better, fmt, P) {
    if (!num(now) || !num(before)) return h('p', 'delta unknown', `${K.NONE} vs ${P.prev}`);
    const diff = now - before;
    if (Math.abs(diff) < 1e-9) return h('p', 'delta', `= same as ${P.prev}`);
    const up = diff > 0, cls = better ? (up === (better === 'up') ? ' good' : ' bad') : '';
    const per = before !== 0 ? ` (${Math.round(Math.abs(diff / before) * 100)}%)` : '';
    return h('p', `delta${cls}`, `${up ? '▲ up' : '▼ down'} ${fmt(Math.abs(diff))}${per} vs ${P.prev}`);
  }
  // A sparkline of the period's buckets: a line through those with a value, broken over the others; the last dotted.
  // Drawn by the panel's shared sparkline (K.spark, parts/metrics-spark.js).
  function spark(vals, cls, label, fmt, P) {
    return K.spark(vals, { class: cls, preserveAspectRatio: 'none', 'aria-label': `${label}, ${P.name}: ${vals.map((v) => (num(v) ? fmt(v) : K.NONE)).join(', ')}` });
  }
  function tile(key, label, value, sub, why, sp, dl, lead) {
    const t = h('div', `figure metric-tile${lead ? ' lead' : ''}`);
    t.dataset.tile = key;
    t.append(h('span', 'figure-label', label));
    if (value === null) t.append(h('span', 'num unknown', K.NONE), h('span', 'unknown tile-sub', why));
    else t.append(h('span', 'num', value), ...(sub ? [h('span', 'tile-sub', sub)] : []));
    if (sp) t.append(sp);
    if (dl) t.append(dl);
    return t;
  }
  // A bucket's name: its hour (24 hours) or its day (7 days).
  const label = (b, key) => {
    const t = Date.parse(b.start);
    if (Number.isNaN(t)) return String(b.start);
    return key === 'h24' ? C.stamp(t) : new Date(t + 43200000).toLocaleDateString('en-US', { weekday: 'short', timeZone: window.DASH_APP.timezone().id });
  };

  // ---- 1. Six tiles ----
  // A figure in its form, or null when it was not measured.
  const or = (v, f) => (num(v) ? f(v) : null);
  function tiles(W, P) {
    const pv = obj(W.prev) || {}, T = obj(W.totals) || {}, PT = obj(pv.totals) || {}, bk = objs(W.buckets);
    const col = (k) => bk.map((b) => (b.runningHours > 0 ? b[k] : null));
    const rh = or(W.runningHours, (v) => v) || 0, why = rh > 0 ? 'not enough cards yet' : IDLE;
    const cyc = obj(T.cycleSec) || {}, pcyc = obj(PT.cycleSec) || {}, usd = (v) => money(v, W.estimate > 0), ex = exact(W) && exact(pv);
    const box = h('div', 'figures metric-tiles');
    box.append(
      tile('rate', 'Cards per running hour', or(W.cardsPerHour, rate), `${W.landed} landed in ${rh} running hours`, IDLE,
        spark(col('cardsPerHour'), 's1', 'Cards per running hour', rate, P), change(W.cardsPerHour, pv.cardsPerHour, 'up', rate, P), true),
      tile('burn', 'Cost per running hour', or(W.usdPerHour, usd), `${usd(W.usd)} in ${rh} running hours${left(W.leftOut)}`, IDLE,
        spark(col('usdPerHour'), 's2', 'Cost per running hour', C.money, P), change(ex ? W.usdPerHour : null, pv.usdPerHour, null, C.money, P), true),
      tile('cost', 'Cost per landed card', or(W.perLandedUsd, usd), `${usd(W.usd)} over ${W.landed} landed cards${left(W.leftOut)}`, why,
        spark(col('perLandedUsd'), 's2', 'Cost per landed card', C.money, P), change(ex ? W.perLandedUsd : null, pv.perLandedUsd, 'down', C.money, P)),
      tile('cycle', 'Cycle time, median', or(cyc.p50, C.dur), `90th: ${dur(cyc.p90)}`, why,
        spark(col('cycleSec'), '', 'Cycle time', C.dur, P), change(cyc.p50, pcyc.p50, 'down', C.dur, P)),
      // ctx.tip() sets data-tip with the title, so a tap opens the tip on a phone too.
      C.tip(tile('go', 'Passed first review', or(T.firstReviewPass, K.pct), null, why,
        spark(col('firstReviewPass'), '', 'Passed first review', K.pct, P), change(T.firstReviewPass, PT.firstReviewPass, 'up', pts, P)), K.FIRST_TIP),
      tile('block', 'Block rate', or(T.blockRate, K.pct), or(T.blocked, (n) => `${n} cards blocked`), why,
        spark(col('blockRate'), '', 'Block rate', K.pct, P), change(T.blockRate, PT.blockRate, 'down', pts, P)));
    return box;
  }

  // ---- Previous period: each figure of the period beside the same figure of the period before it (W.prev, the same
  // window moved back by its own length). A figure that was not measured is "—".
  function previous(W, P) {
    const pv = obj(W.prev) || {}, T = obj(W.totals) || {}, PT = obj(pv.totals) || {};
    const count = (v) => (num(v) ? String(v) : K.NONE), p50 = (t) => (obj(t.cycleSec) ? t.cycleSec.p50 : null);
    const p90 = (t) => (obj(t.cycleSec) ? t.cycleSec.p90 : null);
    const cap = (s) => `${s[0].toUpperCase()}${s.slice(1)}`;
    const usd = periodUsd(W), prevUsd = periodUsd(pv);
    const rows = [['Cards landed', W.landed, pv.landed, count, count], ['Running hours', W.runningHours, pv.runningHours, count, count],
      ['Cards per running hour', W.cardsPerHour, pv.cardsPerHour, rate, rate], ['Dollars', W.usd, pv.usd, usd, prevUsd],
      ['Cost per running hour', W.usdPerHour, pv.usdPerHour, usd, prevUsd], ['Cost per landed card', W.perLandedUsd, pv.perLandedUsd, usd, prevUsd],
      ['Cycle time, median', p50(T), p50(PT), dur, dur], ['Cycle time, 90th percentile', p90(T), p90(PT), dur, dur],
      ['Passed first review', T.firstReviewPass, PT.firstReviewPass, K.pct, K.pct], ['Block rate', T.blockRate, PT.blockRate, K.pct, K.pct]];
    return figure('previous', 'Previous period', table(['Figure', cap(P.name), cap(P.prev)], rows.map(([name, now, was, f, pf]) => [name, f(now), pf(was)])));
  }

  // ---- 2. The two trend charts ----
  const nice = (max) => { const p = 10 ** Math.floor(Math.log10(max)), m = max / p; return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 4 ? 4 : m <= 5 ? 5 : 10) * p; };
  // A rate per running hour, bucket by bucket: bars (cards) or an area (cost) for this period, a dashed step line for
  // the one before, a dotted rule at the period's rate. A bucket with no running hour is a gray band: no step, no card.
  function trend(key, W, P, pkey, field, kind, fmt, title) {
    const bk = objs(W.buckets), pb = objs(obj(W.prev) && W.prev.buckets), n = bk.length;
    if (!n) return figure(key, title, none(IDLE));
    const idle = (i) => !(bk[i].runningHours > 0);
    const vals = bk.map((b, i) => (!idle(i) && num(b[field]) ? b[field] : null));
    const prev = bk.map((b, i) => (pb[i] && num(pb[i][field]) ? pb[i][field] : null));
    const avg = num(W[field]) ? W[field] : null, pavg = obj(W.prev) && num(W.prev[field]) ? W.prev[field] : null;
    const SW = 560, H = 190, L = 40, R = 52, T = 12, B = 24, iw = (SW - L - R) / n, names = bk.map((b) => label(b, pkey));
    const most = Math.max(0, ...vals.filter(num), ...prev.filter(num));
    const top = nice(most > 0 ? most * 1.05 : 1), y = (v) => H - B - (v / top) * (H - T - B), cx = (i) => L + i * iw + iw / 2;
    const svg = K.chart(`${title}: average ${avg === null ? K.NONE : fmt(avg)}, ${P.prev} ${pavg === null ? K.NONE : fmt(pavg)}`, SW, H);
    [0, 0.5, 1].forEach((f) => svg.append(K.s('line', { x1: L, x2: SW - R, y1: y(top * f), y2: y(top * f), class: f ? 'gridl' : 'axis' }),
      K.s('text', { x: L - 6, y: y(top * f) + 4, class: 'tick', 'text-anchor': 'end' }, fmt(top * f))));
    const band = (i) => K.s('g', { class: 'idle' }, K.tip(`${names[i]}: ${IDLE_HOUR}`),
      K.s('rect', { class: 'paused', x: L + i * iw, y: T, width: iw, height: H - T - B }));
    const tipOf = (i) => K.tip(`${names[i]}: ${fmt(vals[i])}${bk[i].runningHours !== 1 ? `, ${bk[i].runningHours} running hours` : ''} (${P.prev}: ${prev[i] === null ? K.NONE : fmt(prev[i])})`);
    const hit = (i) => K.s('rect', { class: 'hit', x: L + i * iw, y: T, width: iw, height: H - T - B });
    if (kind === 'bars') {
      const bw = Math.max(3, iw - 5);
      vals.forEach((v, i) => svg.append(idle(i) ? band(i) : K.s('g', { class: 'bar' }, tipOf(i), hit(i),
        ...(v > 0 ? [K.s('rect', { class: 'fill-s1', x: cx(i) - bw / 2, y: y(v), width: bw, height: y(0) - y(v), rx: 2 })] : []))));
    } else {
      let seg = [];
      const flush = () => {
        if (!seg.length) return;
        const at = seg.map((i) => `${cx(i).toFixed(1)} ${y(vals[i]).toFixed(1)}`);
        svg.append(K.s('path', { class: 'area-s2', d: `M${cx(seg[0])} ${y(0)}L${at.join('L')}L${cx(seg[seg.length - 1])} ${y(0)}Z` }), K.s('path', { class: 'line-s2', d: `M${at.join('L')}` }));
        seg = [];
      };
      vals.forEach((v, i) => { if (v === null) flush(); else seg.push(i); });
      flush();
      vals.forEach((v, i) => svg.append(idle(i) ? band(i) : v === null ? hit(i)
        : K.s('g', { class: 'bar' }, tipOf(i), hit(i), K.s('circle', { class: 'fill-s2', cx: cx(i), cy: y(v), r: 2.5 }))));
    }
    let d = '';
    prev.forEach((v, i) => { if (v !== null) d += `${prev[i - 1] === null || i === 0 ? 'M' : 'L'}${(L + i * iw).toFixed(1)} ${y(v).toFixed(1)}L${(L + (i + 1) * iw).toFixed(1)} ${y(v).toFixed(1)}`; });
    if (d) svg.append(K.s('path', { class: 'prev', d }));
    if (avg !== null) svg.append(K.s('line', { class: 'avg', x1: L, x2: SW - R, y1: y(avg), y2: y(avg) }), K.s('text', { class: 'tick value', x: SW - R + 5, y: y(avg) + 4 }, `avg ${fmt(avg)}`));
    const every = n <= 7 ? 1 : 3;
    names.forEach((l, i) => { if (i % every === 0 || (n > 7 && i === n - 1)) svg.append(K.s('text', { class: 'tick', x: cx(i), y: H - 7, 'text-anchor': 'middle' }, l)); });
    return figure(key, title, [svg, legend([[kind === 'bars' ? 'fill-s1' : 'fill-s2', 'This period'], ['dash', `The ${P.prev}`], [null, 'Dotted rule: the average'],
      ['fill-paused', 'Gray: idle hour, no step ran and no card landed']])]);
  }

  // ---- 3. Cost by step ----
  function bySteps(W, P) {
    const rows = READ().stepCosts(W).map((x) => [x.name, FILL[x.key], x]);
    const share = (x) => (x.share === null ? K.NONE : K.pct(x.share));
    const bar = segbar(rows.map(([name, cls, x]) => [cls, num(x.usd) ? x.usd : 0, `${name}: ${money(x.usd)}`]), rows.map(([name, , x]) => `${name} ${share(x)}`).join(', '));
    const t = h('table', 'metrics-table'), head = h('tr'), body = h('tbody'), thead = h('thead');
    ['Step', 'Dollars', 'Share', 'Per landed card', `vs ${P.prev}`].forEach((x, i) => head.append(h('th', i ? 'r' : null, x)));
    thead.append(head);
    rows.forEach(([name, cls, x]) => {
      const tr = h('tr'), th = h('th'), sw = h('span', `swatch ${cls}`);
      sw.setAttribute('aria-hidden', 'true');
      th.append(sw, name);
      const now = x.per, was = x.prevPer, diff = num(now) && num(was) ? now - was : null;
      tr.append(th, h('td', 'r', money(x.usd)), h('td', 'r', share(x)), h('td', 'r', money(now)),
        diff === null ? h('td', 'r delta unknown', K.NONE) : Math.abs(diff) < 1e-9 ? h('td', 'r delta', '= same')
          : h('td', `r delta ${diff > 0 ? 'bad' : 'good'}`, `${diff > 0 ? '▲' : '▼'} ${C.money(Math.abs(diff))}`));
      body.append(tr);
    });
    t.append(thead, body);
    return figure('steps', 'Cost by step', [bar, t, h('p', 'foot', 'Test, Land and Push run no model, so they have no cost.')]);
  }

  // ---- 4. Time in each step, per landed card ----
  function times(W) {
    const ss = obj(W.stepSec) || {}, rows = READ().stepTimes(W).map((x) => [x.name, x]);
    const title = 'Time in each step, per landed card';
    const q = obj(ss.queue) && num(ss.queue.p50) ? ss.queue.p50 : null;
    const foot = h('p', 'foot', q === null ? `${K.NONE}: no landed card yet to give the time in the queue.`
      : `Before the pick-up, an issue waited ${C.dur(q)} in the queue (median). Lead time is the queue and the cycle together.`);
    // A period with no landed card has no time per landed card: "none" for both, as Pulse and the Desktop view say it.
    if (!(W.landed > 0)) return figure('times', title, [h('p', 'metric-none unknown', 'Median: none · 90th percentile: none'), foot]);
    if (!rows.length) return figure('times', title, [none('not enough cards yet'), foot]);
    const most = Math.max(1, ...rows.map(([, x]) => Math.max(x.p50, num(x.p90) ? x.p90 : 0)));
    const box = h('div', 'hbars');
    rows.forEach(([name, x]) => {
      const row = h('div', 'hbar'), track = h('span', 'hbar-track'), fill = h('span', 'hbar-fill'), val = h('span', 'hbar-val');
      fill.style.width = `${(x.p50 / most) * 100}%`;
      track.append(fill);
      if (num(x.p90)) { const p90 = h('span', 'hbar-p90'); p90.style.left = `${(x.p90 / most) * 100}%`; track.append(p90); }
      val.append(h('strong', null, C.dur(x.p50)), ` · ${dur(x.p90)}`);
      row.append(h('span', null, name), track, val);
      box.append(row);
    });
    return figure('times', title, [box, legend([['fill-s1', 'Median'], ['p90', '90th percentile']]), foot]);
  }

  // A table of a head row and body rows; each cell [text, class] or a node.
  function table(heads, rows, h = C.h) {
    const t = h('table', 'metrics-table'), thead = h('thead'), top = h('tr'), body = h('tbody');
    heads.forEach((x, i) => top.append(h('th', i ? 'r' : null, x)));
    thead.append(top);
    rows.forEach((cells) => {
      const tr = h('tr');
      cells.forEach((c, i) => {
        const el = h(i ? 'td' : 'th', i ? 'r' : null);
        el.append(c ?? K.NONE);
        if (i && (c == null || c === K.NONE)) el.classList.add('unknown');
        tr.append(el);
      });
      body.append(tr);
    });
    t.append(thead, body);
    return t;
  }
  // ---- 5. Per landed card, by model: reserve room for safety checks without a price ----
  function models(W) {
    const title = 'Per landed card, by model', rows = modelRows(W);
    if (!rows.length) return figure('models', title, none('not enough cards yet'));
    return figure('models', title, table(['Model + steps', 'Dollars', 'Tokens', 'Share'], rows.map((x) => {
      const th = document.createDocumentFragment();
      th.append(x.id === null ? 'other' : C.modelName(x.id), h('br'), h('span', 'tile-sub', x.steps.join(', ') || K.NONE));
      const checks = W.totals?.perLanded?.byModel?.[x.id]?.checks;
      if (checks) th.append(h('span', 'tile-sub', ` · ${avg(checks)} checks`));
      return [th, x.usd === null ? 'no price' : money(x.usd, x.estimate), K.tokens(x.tokens), x.share === null ? K.NONE : K.pct(x.share)];
    })));
  }
  // ---- 6. By project: each Conveyor of the machine ----
  function projects(recs, pkey) {
    return figure('projects', 'By project', table(['Project', 'Cards / run h', 'Cost / run h', 'Per card'], recs.map((r) => {
      const w = has(r) ? r.rates[pkey] : {};
      return [C.tag(r.repo), rate(w.cardsPerHour), money(w.usdPerHour, w.estimate > 0), periodUsd(w)(w.perLandedUsd)];
    })));
  }
  // ---- 7. Reviews to land ----
  // The share is of every landing of the period (W.landed): a card that landed with no review (an issue closed as
  // already fixed) has no bar, but counts in the whole.
  function after(W) {
    const la = obj(W.landedAfter) || {}, keys = [['1', '1 review'], ['2', '2'], ['3', '3'], ['more', 'more']];
    const cnt = keys.map(([k]) => (num(la[k]) ? la[k] : 0)), sum = cnt.reduce((a, b) => a + b, 0), title = 'Reviews to land';
    const total = Math.max(sum, num(W.landed) ? W.landed : 0), bare = total - sum;
    if (!total) return figure('after', title, none('no card landed yet'));
    const SW = 280, H = 120, base = 96, tp = 22, mx = Math.max(1, ...cnt);
    const svg = K.chart(`Cards landed after ${keys.map(([, l], i) => `${l}: ${cnt[i]}`).join(', ')}`, SW, H);
    svg.append(K.s('line', { x1: 0, x2: SW, y1: base, y2: base, class: 'axis' }));
    cnt.forEach((c, i) => {
      const cx = i * 70 + 35, hh = (c * (base - tp)) / mx;
      svg.append(K.s('g', { class: 'bar' }, K.tip(`${keys[i][1]}: ${c} cards`), K.s('rect', { class: 'hit', x: i * 70, y: tp, width: 70, height: base - tp }),
        ...(c ? [K.s('rect', { class: 'fill-landed', x: cx - 16, y: base - hh, width: 32, height: hh, rx: 3 })] : []),
        K.s('text', { class: 'tick value count', x: cx, y: base - hh - 4, 'text-anchor': 'middle' }, String(c)),
        K.s('text', { class: 'tick', x: cx, y: H - 8, 'text-anchor': 'middle' }, keys[i][1])));
    });
    return figure('after', title, [svg, h('p', 'foot', `${K.pct(cnt[0] / total)} of the landed cards landed after one review.${
      bare > 0 ? ` ${bare} landed with no review.` : ''}`)]);
  }

  // ---- 8. Quality and rework ----
  function quality(W, P) {
    const T = obj(W.totals) || {}, PT = obj(obj(W.prev) && W.prev.totals) || {};
    const fix1 = (v) => avg(v) ?? K.NONE;
    const q = [['Passed first review', 'firstReviewPass', 'up', K.pct], ['Rebuild rate', 'rebuildRate', 'down', K.pct], ['Follow-up rate', 'followupRate', 'down', K.pct],
      ['Findings per card', 'findingsPerCard', 'down', fix1]];
    const t = h('table', 'metrics-table metrics-quality'), body = h('tbody');
    q.forEach(([name, k, better, f]) => {
      const now = T[k], was = PT[k], tr = h('tr'), v = h('td', 'r');
      v.append(h('strong', null, f(now)));
      let dl;
      if (!num(now) || !num(was)) dl = h('td', 'r delta unknown', `${K.NONE} vs ${P.prev}`);
      else if (Math.abs(now - was) < 1e-9) dl = h('td', 'r delta', '= same');
      else { const up = now > was; dl = h('td', `r delta ${up === (better === 'up') ? 'good' : 'bad'}`, `${up ? '▲' : '▼'} from ${f(was)}`); }
      tr.append(h('th', null, name), v, dl);
      body.append(tr);
    });
    t.append(body);
    const segs = K.blockSegs(T.blocks), total = segs.reduce((a, [, n]) => a + n, 0);
    const why = h('p', 'group-title', 'Why cards were blocked');
    const parts = total ? [segbar(segs.map(([k, n], i) => [`fill-s${i + 1}`, n, `${k}: ${n}`]), segs.map(([k, n]) => `${k} ${n}`).join(', ')),
      legend(segs.map(([k, n], i) => [`fill-s${i + 1}`, `${k} ${n} (${Math.round((n / total) * 100)}%)`]))] : [h('p', 'unknown', `No card blocked in the ${P.name}.`)];
    return figure('quality', 'Quality and rework', [t, why, ...parts]);
  }

  // ---- 9. When cards land, last 7 days by hour; 10. slots in use today ----
  function heat(rates) {
    const cells = objs(rates.heat).filter((c) => typeof c.day === 'string' && num(c.hour));
    const days = [...new Set(cells.map((c) => c.day))];
    const title = 'When cards land, last 7 days by hour (idle hours gray)';
    if (!days.length) return [h('figcaption', 'group-title', title), none(IDLE)];
    const cw = 20, ch = 16, L = 34, T = 16, most = Math.max(1, ...cells.map((c) => (num(c.landed) ? c.landed : 0)));
    const svg = K.chart('Cards landed by day and hour, last 7 days', L + 24 * cw, T + days.length * ch + 2);
    [0, 6, 12, 18].forEach((x) => svg.append(K.s('text', { class: 'tick', x: L + x * cw + 2, y: 11 }, K.hourLabel(C, rates, x))));
    days.forEach((day, j) => {
      svg.append(K.s('text', { class: 'tick', x: 0, y: T + j * ch + 12 }, K.DAY(day)));
      cells.filter((c) => c.day === day).forEach((c) => {
        const at = { x: L + c.hour * cw, y: T + j * ch, width: cw - 2, height: ch - 2, rx: 2 }, when = K.hourLabel(C, rates, c.hour, j);
        let r;
        if (c.landed === null || c.landed === undefined) r = K.s('rect', { ...at, class: 'heat-later' }, K.tip(`${when}: not yet`));
        else if (c.running === false) r = K.s('rect', { ...at, class: 'paused' }, K.tip(`${when}: ${IDLE_HOUR}`));
        else if (c.landed > 0) r = K.s('rect', { ...at, class: 'fill-s1', opacity: Math.ceil((c.landed / most) * 4) / 4 }, K.tip(`${when}: ${c.landed} landed`));
        else r = K.s('rect', { ...at, class: 'heat-zero' }, K.tip(`${when}: 0 landed`));
        svg.append(r);
      });
    });
    const key = legend([[null, 'Fewer'], ['fill-s1 heat-1', ''], ['fill-s1 heat-2', ''], ['fill-s1 heat-3', ''], ['fill-s1', ''], [null, 'More'], ['fill-paused', 'Idle']]);
    return [h('figcaption', 'group-title', title), svg, key];
  }
  function slots(rec) {
    const v = objs(rec.slots).filter((x) => num(x.hour) && num(x.slots)), title = h('p', 'group-title', 'Slots in use today, by hour');
    if (!v.length) return [title, none('not enough samples yet')];
    const cap = Math.max(1, ...v.map((x) => (num(x.cap) ? x.cap : 0)), ...v.map((x) => x.slots));
    const SW = 514, H = 70, base = 54, L = 34, cw = (SW - L) / 24, room = 44;
    const svg = K.chart(`Mean slots in use by hour today, cap ${cap}: ${v.map((x) => `${K.hourLabel(C, rec.rates, x.hour)} ${x.slots}`).join(', ')}`, SW, H);
    svg.append(K.s('line', { class: 'axis', x1: L, x2: SW, y1: base, y2: base }), K.s('line', { class: 'prev', x1: L, x2: SW, y1: base - room, y2: base - room }),
      K.s('text', { class: 'tick', x: 0, y: base - room + 4 }, `cap ${cap}`));
    v.forEach((x) => {
      const hh = (x.slots / cap) * room;
      svg.append(K.s('g', { class: 'bar' }, K.tip(`${K.hourLabel(C, rec.rates, x.hour)}: ${x.slots} of ${num(x.cap) ? x.cap : cap} slots`), K.s('rect', { class: 'hit', x: L + x.hour * cw, y: 4, width: cw, height: base - 4 }),
        K.s('rect', { class: 'fill-s3', x: L + x.hour * cw + 2, y: base - hh, width: cw - 4, height: hh, rx: 2 })));
    });
    [0, 6, 12, 18].forEach((x) => svg.append(K.s('text', { class: 'tick', x: L + x * cw + cw / 2, y: H - 3, 'text-anchor': 'middle' }, K.hourLabel(C, rec.rates, x))));
    return [title, svg];
  }

  // ---- 11. Projection, at the h24 rates; every hour ahead counts as a running hour ----
  // The weekly limit's readings since the last reset (limitHistory), the last of them the used percent now.
  const readings = (d) => objs(d.limitHistory).filter((x) => num(x.pct) && !Number.isNaN(Date.parse(x.at)));
  // When the queue is empty: today at its time, or on its date.
  const when = (iso) => {
    const t = Date.parse(iso);
    if (Number.isNaN(t)) return K.NONE;
    const day = (ms) => C.stamp(ms, { date: true, time: false });
    return day(t) === day(C.now()) ? `around ${C.stamp(t)} today` : `around ${C.stamp(t, { date: true })}`;
  };
  // The four figures: queue empty in, day spend at midnight, weekly limit at the reset, cards before the reset.
  function forecast(rec, d) {
    const pj = obj(rec.projection) || {}, lp = obj(d.limitProjection) || {}, tr = obj(rec.toReset) || {}, r = rec.rates.h24;
    const cph = r.cardsPerHour, why = num(cph) ? 'not enough cards yet' : IDLE, hist = readings(d);
    const used = hist.length ? hist[hist.length - 1].pct : null, toReset = or(lp.hoursToReset, (v) => v), pct = or(lp.projectedPct, (v) => v);
    const line = (text, cls) => h('p', `delta${cls ? ` ${cls}` : ''}`, text);
    const qh = or(pj.queueEmptyHours, (v) => v), box = h('div', 'forecast');
    box.append(
      tile('queue', 'Queue empty in', qh === null ? null : qh === 0 ? 'empty now' : `about ${C.dur(qh * 3600)}`,
        `${or(pj.queued, String) || K.NONE} queued issues at ${rate(cph)} cards a running hour`, why, null, qh ? line(when(pj.queueEmptyAt)) : null),
      tile('midnight', 'Day spend at midnight', or(pj.dayUsdAtMidnight, (v) => `about ${money(v)}`),
        `${money(pj.dayUsd)} now, at ${money(r.usdPerHour)} a running hour`, why, null, line(`yesterday: ${money(pj.yesterdayUsd)}`)),
      tile('limit', 'Weekly limit at the reset', or(pct, (v) => `about ${Math.round(v)}%`),
        `${or(used, Math.round) ?? K.NONE}% now, +${or(lp.ptsPerHour, String) || K.NONE} pts a running hour, reset in ${or(toReset, (v) => C.dur(v * 3600)) || K.NONE}`,
        hist.length ? IDLE : 'the weekly limit was not read', null, pct === null ? null : line(...(pct >= 90 ? ['reaches 90% before the reset', 'bad'] : ['stays under 90%', 'good']))),
      tile('reset', 'Cards before the reset', or(tr.cards, (v) => `about ${Math.round(v)}`),
        `at ${rate(cph)} cards a running hour for ${or(toReset, Math.round) ?? K.NONE} hours`, resetWhy(hist.length > 0, lp, why), null, line(`about ${money(tr.usd)} at list prices`)));
    return box;
  }
  // The weekly limit from the last reset to now, then a dashed line to the percent projected at the reset.
  function limitChart(d) {
    const lp = obj(d.limitProjection) || {}, hist = readings(d), chart = h('div', 'limit-chart');
    if (!hist.length) { chart.append(none('the weekly limit was not read')); return chart; }
    const used = hist[hist.length - 1].pct, toReset = or(lp.hoursToReset, (v) => v), pct = or(lp.projectedPct, (v) => v);
    const now = C.now(), end = toReset === null ? now : now + toReset * 3600000, start = toReset === null ? Date.parse(hist[0].at) : end - 7 * 86400000;
    const LW = 520, LH = 150, x = (t) => 36 + ((t - start) / Math.max(1, end - start)) * (LW - 46), y = (v) => LH - 22 - (v / 100) * (LH - 34);
    const svg = K.chart(`Weekly limit: ${Math.round(used)}% now${pct === null ? '' : `, about ${Math.round(pct)}% projected at the reset`}`, LW, LH);
    [0, 50, 90, 100].forEach((g) => svg.append(K.s('line', { class: g ? 'gridl' : 'axis', x1: 36, x2: LW - 10, y1: y(g), y2: y(g) }),
      K.s('text', { class: 'tick', x: 30, y: y(g) + 4, 'text-anchor': 'end' }, `${g}%`)));
    const xs = hist.map((p) => `${x(Date.parse(p.at)).toFixed(1)} ${y(p.pct).toFixed(1)}`);
    svg.append(K.s('path', { class: 'line-s6', d: `M${xs.join('L')}` }));
    if (pct !== null && toReset !== null) {
      svg.append(K.s('path', { class: 'proj stroke-s6', d: `M${x(now).toFixed(1)} ${y(used).toFixed(1)}L${x(end).toFixed(1)} ${y(pct).toFixed(1)}` }),
        K.s('text', { class: 'tick value', x: x(end), y: y(pct) - 8, 'text-anchor': 'end' }, `about ${Math.round(pct)}%`));
    }
    svg.append(K.s('circle', { class: 'fill-s6', cx: x(now).toFixed(1), cy: y(used).toFixed(1), r: 3.5 }),
      K.s('text', { class: 'tick value', x: x(now) - 6, y: y(used) - 8, 'text-anchor': 'end' }, `${Math.round(used)}% now`),
      K.s('text', { class: 'tick', x: 36, y: LH - 5 }, 'last reset'), K.s('text', { class: 'tick', x: x(now), y: LH - 5, 'text-anchor': 'middle' }, 'now'),
      K.s('text', { class: 'tick', x: LW - 10, y: LH - 5, 'text-anchor': 'end' }, 'reset'));
    chart.append(svg, legend([['fill-s6', 'Weekly limit used'], ['dash dash-s6', 'Projected to the reset']]));
    return chart;
  }
  function projection(rec, d) {
    const f = figure('projection', 'Projection, at the rate per running hour of the last 24 hours', [grid('two', forecast(rec, d), limitChart(d)),
      h('p', 'foot', 'The projection counts every hour to come as a running hour.')]);
    f.classList.add('metric-projection');
    return f;
  }

  // ---- 12. Most costly cards in the period ----
  function costly(W, P) {
    const cs = objs(W.costly), lim = num(W.cardUsdLimit) && W.cardUsdLimit > 0 ? W.cardUsdLimit : null, title = 'Most costly cards in the period';
    if (!cs.length) return figure('costly', title, h('p', 'unknown', `No card ran in the ${P.name}.`));
    // Not a .rows list: the panel's length control counts .rows > li as its rows, and those are the recent cards only.
    const ul = h('ul', 'costly-rows');
    // A count of one or more as a count tile (1 review, 2 reviews); null under one.
    const many = (n, one, more = `${one}s`) => (num(n) && n >= 1 ? C.text.count(n, n === 1 ? one : more) : null);
    cs.forEach((c) => {
      const li = h('li', 'row'), main = h('div', 'row-main'), meta = h('div', 'row-meta');
      main.append(C.issueLink({ issue: c.issue, name: c.name }), h('span', 'title', c.title || 'untitled'), h('span', 'num', money(c.usdKnown, c.estimate === true || c.estimate > 0)));
      // Its state or its last verdict as a chip, its round as a measure, its counts as count tiles.
      const round = C.text.measure('Round', num(c.round) ? c.round : K.NONE);
      const said = c.state === 'on the belt' ? [C.chip('on the belt', 'info'), round]
        : [c.verdict ? C.chip(C.verdictSaid(c.verdict), c.verdict === 'GO' ? 'ok' : 'warn') : C.chip(String(c.state || K.NONE), K.stateTone(String(c.state), 'quiet')), c.verdict ? round : null,
          c.reviews > 1 ? many(c.reviews, 'review') : null, many(c.fixes, 'fix', 'fixes'), many(c.rebuilds, 'rebuild'), c.runs > 1 ? many(c.runs, 'run') : null];
      meta.append(...said.filter(Boolean));
      if (num(c.notPriced) && c.notPriced > 0) meta.append(C.chip(`${c.notPriced} ${c.notPriced === 1 ? 'step' : 'steps'} not priced`, 'warn'));
      const share = lim !== null && num(c.usdKnown) ? c.usdKnown / lim : null;
      // The card's cost of the card limit as a measure with its bar ("89% of $10.00"), the bar amber from 80%.
      const limit = share === null ? h('span', null, 'no card limit set') : C.text.measure('Card limit', `${Math.round(share * 100)}%`, C.money(lim), share);
      if (share !== null && share >= 0.8) limit.querySelector('.fact-fill').classList.add('hot');
      limit.classList.add('right');
      meta.append(limit);
      li.append(main, meta);
      ul.append(li);
    });
    return figure('costly', title, ul);
  }

  // The period switch, in the panel's head: the two tabs, 7 days open at first, and the period's count of cards.
  function head(rec, pkey, pick, ctx) {
    C = ctx;
    const W = rec.rates[pkey], P = PERIODS[pkey], keys = Object.keys(PERIODS);
    const bar = h('div', 'metrics-tabs metrics-period');
    bar.setAttribute('role', 'tablist');
    bar.setAttribute('aria-label', 'Period');
    keys.forEach((k, i) => {
      const b = h('button', 'metrics-tab', PERIODS[k].tab);
      b.type = 'button';
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(k === pkey));
      b.tabIndex = k === pkey ? 0 : -1;
      b.dataset.period = k;
      b.addEventListener('click', () => pick(k));
      b.addEventListener('keydown', (e) => {
        const to = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: keys.length - 1 }[e.key];
        if (to === undefined) return;
        e.preventDefault();
        pick(keys[(to + keys.length) % keys.length]);
      });
      bar.append(b);
    });
    // The period's figures as parts (ctx.text): the cards landed as a green count tile, the cost and the period as
    // measures, the running hours of the period's hours as a measure with its bar.
    const sum = h('span', 'metrics-sum fact-row');
    sum.append(C.text.count(num(W.landed) ? W.landed : K.NONE, 'landed', 'ok'), C.text.measure('Cost', money(W.usd, W.estimate > 0)), C.text.measure('Period', P.name),
      C.text.measure('Running', `${num(W.runningHours) ? W.runningHours : 0} h`, `${num(W.hours) ? W.hours : K.NONE} h`));
    return [sum, bar];
  }
  // The sections of one record (rec) for the period pkey ('h24' or 'd7'); recs: every record, for By project.
  function sections(rec, recs, d, ctx, pkey) {
    C = ctx;
    const W = rec.rates[pkey], P = PERIODS[pkey];
    const side = h('figure', 'chart');
    side.dataset.chart = 'heat';
    side.append(...heat(rec.rates), ...slots(rec));
    return [tiles(W, P), previous(W, P),
      grid('two',trend('cards', W, P, pkey, 'cardsPerHour', 'bars', rate,`Cards landed, ${P.bucket}`), trend('usd', W, P, pkey, 'usdPerHour', 'area', C.money, `Cost, ${P.bucket}`)),
      grid('two',bySteps(W, P), times(W)),
      grid('three', models(W), projects(recs, pkey), after(W)),
      grid('two',quality(W, P), side),
      projection(rec, d),
      grid('two',costly(W, P))];
  }
  window.DASH_APP.part('metrics-rates', function (shared) {
    K = shared;
    return { has, head, sections, table };
  });
})();
