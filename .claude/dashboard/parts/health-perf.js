// SPDX-License-Identifier: Apache-2.0
// The Health panel's Performance tab (parts/health-tuning.js draws the tab bar and asks for it by name: DASH_APP.use,
// with its bar and button): the reading of GET perf?range=<range> (dashboard.sh --perf, `conveyor.sh perf --range
// <range> --json`: perf_rangejson in conveyor/lib/perf.sh gives its fields) as six tiles, each with a sparkline. The
// host tiles draw the reading's trend points; the AI, cache and hook tiles, which the trend does not keep, draw the
// readings this tab got since its range was picked. Live (5m) starts each read EVERY ms after the one before started
// (the server's host sample, about a second, is part of that wait; a reply slower than EVERY is read again at once),
// and only while the tab is open, the panel is on the page (on the Board tab in view, not hidden or collapsed: the
// panel's element is connected and under no [hidden] or collapsed panel), the page is visible and Pause is off. A tab
// switch, a hidden page, a collapse or Pause stops it at once: a read already waiting then does nothing. Another range is read once, when picked,
// with the tab open, the panel on the page and the page visible. The panel's tick (wake) and a page shown again take
// the next step when they may. The range, Pause and the readings are kept here through the panel's redraws.
(() => {
  'use strict';
  const RANGES = [['5m', 'Live (5m)'], ['1h', '1 hour'], ['24h', '24 hours'], ['7d', '7 days']];
  const EVERY = 2500;
  const KEEP = 60; // the readings kept for the sparklines of the tiles with no trend
  const NONE = '—';
  const S = { on: false, ctx: null, el: null, range: '5m', paused: false, busy: false, started: 0, data: null, error: null, got: [], timer: null, gen: 0 };
  const obj = (x) => Boolean(x) && typeof x === 'object' && !Array.isArray(x);
  const num = (x) => typeof x === 'number' && Number.isFinite(x);
  // A number as the reading rounds it (lib/perf.sh PERF_ROUND): whole from 100 up, else to one decimal place.
  const f = (x) => (!num(x) ? NONE : Math.abs(x) >= 100 ? String(Math.round(x)) : String(Math.round(x * 10) / 10));
  const u = (x, unit) => (num(x) ? `${f(x)}${unit}` : NONE); // a number with its unit, or — alone
  const sum = (...xs) => (xs.some(num) ? xs.filter(num).reduce((a, b) => a + b, 0) : null);
  // The reply as the tiles draw it, or null for one of another shape or of another range: its trend's points keep only
  // those with a number t.
  function reading(x, range) {
    if (!obj(x) || x.range !== range || typeof x.time !== 'string' || !obj(x.ai) || !obj(x.pipeline) || !obj(x.trend) || !Array.isArray(x.trend.points)) return null;
    return { ...x, trend: { ...x.trend, points: x.trend.points.filter((p) => obj(p) && num(p.t)) } };
  }
  // The panel is in view as the layout says at once (parts/app-layout.js): connected, and under no [hidden] and no
  // data-collapsed="true", which is set on the click while the body still fades out.
  const shown = () => Boolean(S.el && S.el.isConnected && !S.el.closest('[hidden], [data-collapsed="true"]'));
  // A read may run: the tab open, the panel on the page, the page visible, and Pause off on Live (Pause is Live's only).
  const may = () => S.on && !document.hidden && shown() && !(S.paused && S.range === '5m');
  const live = () => S.range === '5m' && may();
  // Stops Live: the read that waits is cleared, and one that runs all the same (a timer already due) does nothing.
  function stop() {
    S.gen += 1;
    if (S.timer !== null) window.clearTimeout(S.timer);
    S.timer = null;
  }
  // The next Live read, EVERY ms after the last read started, when Live may run and none waits or runs.
  function plan() {
    if (S.timer !== null || S.busy || !live()) return;
    const g = S.gen;
    S.timer = window.setTimeout(() => {
      if (g !== S.gen) return;
      S.timer = null;
      if (live()) read();
    }, Math.max(0, Math.min(EVERY, EVERY - (Date.now() - S.started))));
  }
  // Reads the range picked; a reply for a range no longer picked is dropped. Then the tab is drawn again and the next
  // step is taken (go).
  function read() {
    const range = S.range;
    S.busy = true;
    S.started = Date.now();
    window.fetch(`perf?range=${encodeURIComponent(range)}`)
      .then((x) => (x.ok ? x.json() : x.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${x.status}`)))))
      .then((x) => {
        if (range !== S.range) return;
        const d = reading(x, range);
        S.error = d ? null : 'the reply is not a performance reading';
        if (d) { S.data = d; S.got = [...S.got, d].slice(-KEEP); }
      }, (e) => { if (range === S.range) S.error = e && e.message ? e.message : 'no answer'; })
      .then(() => { S.busy = false; if (S.on) { S.ctx.redraw(); go(); } });
  }
  // A range with no reading yet is read now, when a read may run; else Live waits for its next read.
  function go() {
    if (S.busy) return;
    if (S.data || S.error) plan();
    else if (may()) read();
  }
  function pick(range) {
    if (range === S.range) return;
    stop();
    Object.assign(S, { range, data: null, error: null, got: [] });
    go();
    S.ctx.redraw();
  }
  function pause() {
    S.paused = !S.paused;
    if (S.paused) stop(); else go();
    S.ctx.redraw();
  }
  // Called when the owner leaves the tab: Live stops at once.
  function leave() { S.on = false; stop(); }
  // The panel's tick (1 s, only while the panel is on the Board tab in view and the page is visible): the next step is
  // taken when it may.
  function wake(el) { if (!S.on) return; S.el = el; go(); }
  document.addEventListener('visibilitychange', () => { if (document.hidden) stop(); else go(); });

  // A sparkline of vals in the Metrics tiles' style (parts/metrics-spark.js); with fewer than two numbers, the box
  // alone.
  function spark(vals, label) {
    const { s, spark: line } = window.DASH_APP.use('metrics-spark'), have = vals.filter(num);
    const attrs = { preserveAspectRatio: 'none', 'aria-label': `${label}: ${have.length ? have.map(f).join(', ') : 'no readings yet'}` };
    return line(vals, attrs) || s('svg', { viewBox: '0 0 100 28', class: 'spark', role: 'img', ...attrs });
  }
  const CLIS = [['claude', 'Claude'], ['codex', 'Codex']];
  // The CLI with the most sessions in the reading (Claude on a tie), or null with none.
  const main = (d) => CLIS.map(([k]) => k).filter((k) => obj(d.ai[k])).sort((a, b) => (Number(d.ai[b].sessions) || 0) - (Number(d.ai[a].sessions) || 0))[0] || null;
  const ofMain = (d, key) => { const k = main(d); return k ? d.ai[k][key] : null; };
  const pair = (u) => (obj(u) && (num(u.used) || num(u.total)) ? `${f(u.used)} / ${f(u.total)} GB` : NONE);
  // The six tiles: [key, label, the figure, the lines under it, the sparkline's values].
  function tiles(d) {
    const pts = d.trend.points, P = (fn) => pts.map(fn), G = (fn) => S.got.map(fn);
    const cpu = obj(d.cpu) ? d.cpu : {}, disk = obj(d.disk) ? d.disk : {}, pipe = d.pipeline;
    const tmp = obj(d.tmpfsGB), slots = obj(pipe.testSlots) ? pipe.testSlots : null;
    const ai = (fn) => CLIS.filter(([k]) => obj(d.ai[k])).map(([k, name]) => `${name}: ${fn(d.ai[k])}`);
    const retries = (r) => (obj(r) ? ['429', '529'].map((c) => `${c}: ${f(r[c])}`).join(', ') : NONE);
    return [
      ['cpu', 'CPU & forks/s', u(sum(cpu.user, cpu.sys), '%'), [`${u(d.forksPerSec, ' forks/s')}`, `${u(cpu.iowait, '%')} I/O wait`], P((p) => sum(p.usr, p.sys))],
      ['mem', tmp ? 'Memory & /tmp' : 'Memory & Swap', pair(d.ramGB), [`${tmp ? '/tmp' : 'Swap'} ${pair(tmp ? d.tmpfsGB : d.swapGB)}`], P((p) => p.ram)],
      ['disk', 'Disk I/O', u(sum(disk.readMBps, disk.writeMBps), ' MB/s'), [`${u(disk.readMBps, ' MB/s')} read, ${u(disk.writeMBps, ' MB/s')} write`, `${u(disk.freePct, '%')} free`], P((p) => sum(p.rd, p.wr))],
      ['ai', 'AI Provider Speed', u(ofMain(d, 'outputTokPerSec'), ' tok/s'),
        ai((c) => `${u(c.outputTokPerSec, ' tok/s')}, TTFT ${u(c.ttftSec, ' s')}, retries ${retries(c.retries)}`), G((x) => ofMain(x, 'outputTokPerSec'))],
      ['cache', 'Cache & Context', u(ofMain(d, 'cacheHitPct'), '% hit'),
        ai((c) => `${u(c.cacheHitPct, '% hit')}, peak ${u(c.peakContextTokens, ' tokens')}, ${u(c.autoCompactions, ' compactions')}`), G((x) => ofMain(x, 'cacheHitPct'))],
      ['slots', 'Hooks & Test Slots', u(pipe.hookMs, ' ms'), ['median hook time', `Test slots ${slots ? `${f(slots.active)} / ${f(slots.max)}` : NONE}`, `Slot wait ${u(pipe.slotWaitSec, ' s')}`],
        G((x) => x.pipeline.hookMs)],
    ];
  }
  function tile(ctx, [key, label, figure, lines, vals]) {
    const t = ctx.h('div', 'figure metric-tile perf-tile');
    t.dataset.tile = key;
    t.append(ctx.h('span', 'figure-label', label), ctx.h('span', `num${figure === NONE || figure.startsWith(`${NONE} `) ? ' unknown' : ''}`, figure),
      ...lines.map((l) => ctx.h('span', 'tile-sub', l)), spark(vals, label));
    return t;
  }
  // The tab: its range and Pause, then the reading's tiles. el is the panel's element, which Live checks is in view.
  function view(ctx, el, { bar, button }) {
    Object.assign(S, { on: true, ctx, el });
    go();
    const h = ctx.h, box = h('div', 'perf'), head = h('div', 'perf-head');
    const ranges = bar(ctx, 'Time range', RANGES, S.range, pick);
    ranges.dataset.key = 'ranges';
    const p = button(ctx, S.paused ? 'Resume' : 'Pause', pause, S.range !== '5m');
    p.setAttribute('aria-pressed', String(S.paused));
    p.classList.add('perf-pause');
    head.append(ranges, p);
    box.append(head);
    const name = RANGES.find(([id]) => id === S.range)[1];
    if (S.error) box.append(h('p', 'work-state', `The Board could not read the performance: ${S.error}`));
    if (!S.data) {
      if (!S.error) box.append(h('p', 'work-state', S.paused && S.range === '5m' ? `${name} is paused: Resume reads it.` : `Reading the performance (${name})…`));
      return box;
    }
    const grid = h('div', 'figures metric-tiles perf-tiles');
    grid.dataset.key = 'perf-tiles';
    grid.append(...tiles(S.data).map((t) => tile(ctx, t)));
    box.append(grid);
    return box;
  }
  window.DASH_APP.part('health-perf', (shared) => ({ view: (ctx, el) => view(ctx, el, shared), leave, wake }));
})();
