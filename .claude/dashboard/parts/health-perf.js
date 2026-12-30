// SPDX-License-Identifier: Apache-2.0
// The Health panel's Performance tab (parts/health-tuning.js draws the tab bar and asks for it by name: DASH_APP.use,
// with its bar, button and tune, which opens Machine tuning): the reading of GET perf?range=<range> (dashboard.sh
// --perf, `conveyor.sh perf --range <range> --json`: perf_rangejson in conveyor/lib/perf.sh gives its fields) as six
// tiles, each with a sparkline, the anomaly callouts (the AI provider's apart from the machine's), the cards' wall-clock bar, eight charts under a lens and the top consumers now; with &target=local, of the Board's own
// machine, which the machine switcher picks when the host file names a build machine (localAvailable). The host tiles
// and charts draw the reading's trend points, and on Live the readings got too; the AI, cache and hook ones, which the trend does not keep, draw on Live
// the readings this tab got since its range or machine was picked, and on another range the reading's series. Live (5m) starts each read EVERY ms after the one before started
// (the server's host sample, about a second, is part of that wait; a reply slower than EVERY is read again at once),
// and only while the tab is open, the panel is on the page (on the Board tab in view, not hidden, collapsed or hidden
// by data-ct-off: the panel's element is connected and under no [hidden], collapsed or data-ct-off panel), the page is
// visible and Pause is off. A tab
// switch, a hidden page, a collapse or Pause stops it at once: a read already waiting then does nothing, and one in
// flight is cancelled, as is any read when another range or machine is picked. Other ranges are read when picked and after a series step,
// with the tab open, the panel on the page and the page visible. The panel's tick (wake) and a page shown again take
// the next step when they may. The machine, range, lens, Pause and the readings are kept here through the panel's
// redraws.
(() => {
  'use strict';
  const RANGES = [['5m', 'Live (5m)'], ['1h', '1 hour'], ['24h', '24 hours'], ['7d', '7 days']];
  const EVERY = 2500;
  const KEEP = 60; // the readings kept for the sparklines of the tiles with no trend
  const NONE = '—';
  const S = { on: false, ctx: null, el: null, range: '5m', target: 'host', avail: null, lens: 'all', paused: false, busy: false, started: 0, data: null, error: null, got: [], timer: null, gen: 0, ask: null };
  const obj = (x) => Boolean(x) && typeof x === 'object' && !Array.isArray(x);
  const num = (x) => typeof x === 'number' && Number.isFinite(x);
  // A number as the reading rounds it (lib/perf.sh PERF_ROUND): whole from 100 up, else to one decimal place.
  const f = (x) => (!num(x) ? NONE : Math.abs(x) >= 100 ? String(Math.round(x)) : String(Math.round(x * 10) / 10));
  const u = (x, unit) => (num(x) ? `${f(x)}${unit}` : NONE); // a number with its unit, or — alone
  const sum = (...xs) => (xs.some(num) ? xs.filter(num).reduce((a, b) => a + b, 0) : null);
  // The reply as the tiles draw it, or null for one of another shape, range or target (host or local): its trend's
  // points keep only those with a number t, and its series' (perf_series: the AI and pipeline readings of each step)
  // only those with a number t, an ai and a pipeline object.
  function reading(x, range, target) {
    if (!obj(x) || x.range !== range || x.target !== target || typeof x.time !== 'string' || !obj(x.ai) || !obj(x.pipeline) || !obj(x.trend) || !Array.isArray(x.trend.points)
      || !obj(x.series) || !Array.isArray(x.series.points)) return null;
    if (range !== '5m' && (!num(Date.parse(x.time)) || !num(x.series.stepSec) || x.series.stepSec <= 0)) return null;
    return { ...x, trend: { ...x.trend, points: x.trend.points.filter((p) => obj(p) && num(p.t)) },
      series: { ...x.series, points: x.series.points.filter((p) => obj(p) && num(p.t) && obj(p.ai) && obj(p.pipeline)) } };
  }
  // The panel is in view as the layout and shell say at once (parts/app-layout.js, parts/ct-shell.js): connected, and
  // under no [hidden], no data-collapsed="true" (set on the click while the body still fades out) and no data-ct-off.
  const shown = () => Boolean(S.el && S.el.isConnected && !S.el.closest('[hidden], [data-collapsed="true"], [data-ct-off]'));
  // A read may run: the tab open, the panel on the page, the page visible, and Pause off on Live (Pause is Live's only).
  const may = () => S.on && !document.hidden && shown() && !(S.paused && S.range === '5m');
  const live = () => S.range === '5m' && may();
  // Stops Live: the read that waits is cleared, one that runs all the same (a timer already due) does nothing, and the
  // ask in flight is cancelled (its AbortController), so a range or tab left holds up no read of the next one.
  function stop() {
    S.gen += 1;
    if (S.timer !== null) window.clearTimeout(S.timer);
    S.timer = null;
    if (S.ask) {
      S.ask.abort();
      if (S.range !== '5m') S.started = 0;
    }
    S.ask = null;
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
  // Reads the range and the machine picked (target=local: the Board's own); a reply for a range or a machine no longer
  // picked, or one stop() cancelled, is dropped. A reply of the same time as the last one got (the server's kept copy,
  // given again while it reads the next) is not got twice. A reading says whether the host file names a build machine
  // (localAvailable), which shows the machine switcher. Then the tab is drawn again and the next step is taken (go).
  function read() {
    const range = S.range, target = S.target, g = S.gen, still = () => g === S.gen && range === S.range && target === S.target;
    const ask = new window.AbortController();
    // A first historical reply can already be old. Only a refresh counts against its next attempt.
    Object.assign(S, { busy: true, started: range === '5m' || S.data ? Date.now() : 0, ask });
    window.fetch(`perf?range=${encodeURIComponent(range)}${target === 'local' ? '&target=local' : ''}`, { signal: ask.signal })
      .then((x) => (x.ok ? x.json() : x.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${x.status}`)))))
      .then((x) => {
        if (!still()) return;
        const d = reading(x, range, target), last = S.got[S.got.length - 1];
        S.error = d ? null : 'the reply is not a performance reading';
        if (d) { S.data = d; S.got = last && last.time === d.time ? S.got : [...S.got, d].slice(-KEEP); S.avail = d.localAvailable === true; }
        // This machine is no longer there to pick: the switcher goes, and the tab reads the build machine again.
        if (d && !S.avail && target === 'local') Object.assign(S, { target: 'host', data: null, error: null, got: [] });
      }, (e) => { if (still()) S.error = e && e.message ? e.message : 'no answer'; })
      .then(() => { if (S.ask === ask) S.ask = null; S.busy = false; if (S.on) { S.ctx.redraw(); go(); } });
  }
  // If a refresh failed or returned the same old reading, wait a step before asking again on the next redraw.
  function due(d, started, now) {
    const step = d.series.stepSec * 1000, expires = Date.parse(d.time) + step;
    return now > expires && (started <= expires || now > started + step);
  }
  function go() {
    if (S.busy) return;
    if (!S.data && !S.error) {
      if (may()) read();
    } else if (S.range === '5m') plan();
    else if (S.data && may() && due(S.data, S.started, Date.now())) read();
  }
  // A range or a machine picked: its readings start again from none.
  function pick(range, target = S.target) {
    if (range === S.range && target === S.target) return;
    stop();
    Object.assign(S, { range, target, data: null, error: null, got: [] });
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
  const CLIS = [['claude', 'Claude'], ['codex', 'Codex'], ['opencode', 'OpenCode'], ['antigravity', 'Antigravity']];
  // The CLI with the most sessions in the reading (Claude on a tie), or null with none; prefers CLIs that have key.
  const main = (d, key) => CLIS.map(([k]) => k).filter((k) => obj(d.ai[k]) && (!key || num(d.ai[k][key]))).sort((a, b) => (Number(d.ai[b].sessions) || 0) - (Number(d.ai[a].sessions) || 0))[0] || null;
  const ofMain = (d, key) => { const k = main(d, key); return k ? d.ai[k][key] : null; };
  const pair = (u) => (obj(u) && (num(u.used) || num(u.total)) ? `${f(u.used)} / ${f(u.total)} GB` : NONE);
  const retries = (r) => (obj(r) ? ['429', '529'].map((c) => `${c}: ${f(r[c])}`).join(', ') : NONE);
  // The AI and pipeline readings over time, each {ai, pipeline} with its time t (seconds since 1970): on Live, the
  // readings this tab got; on another range, read once, the reading's series (one for each step of the range).
  const got = (d) => (S.range === '5m' ? S.got.map((x) => ({ ...x, t: Date.parse(x.time) / 1000 })) : d.series.points);
  // The host's readings over time, as the trend's points ({t, usr, sys, ram, rd, wr}): the trend's; on Live, with the
  // readings this tab got since the start of the reading drawn's range (its since, perf_rangejson) too, so the host's
  // tiles and charts draw while the ring (one sample a minute) has none yet, and a reading got before the tab was left
  // stays out. A reading with no since adds none.
  const field = (x, k) => (obj(x) ? x[k] : null);
  const host = (d) => (S.range !== '5m' ? d.trend.points : [...d.trend.points, ...S.got.map((x) => ({ t: Date.parse(x.time) / 1000, usr: field(x.cpu, 'user'),
    sys: field(x.cpu, 'sys'), ram: field(x.ramGB, 'used'), rd: field(x.disk, 'readMBps'), wr: field(x.disk, 'writeMBps') }))
    .filter((p) => num(p.t) && p.t >= Date.parse(d.since) / 1000)].sort((a, b) => a.t - b.t));
  // The six tiles: [key, label, the figure, the lines under it, the sparkline's values]. A reading got (G) with none of
  // a tile's metric is left out of its sparkline: the series sends a step for any reading, so a step with only hook
  // timings would break the AI line, and readings in alternating steps would draw no line.
  function tiles(d) {
    const pts = host(d), P = (fn) => pts.map(fn), G = (fn) => got(d).map(fn).filter(num);
    const cpu = obj(d.cpu) ? d.cpu : {}, disk = obj(d.disk) ? d.disk : {}, pipe = d.pipeline;
    const tmp = obj(d.tmpfsGB), slots = obj(pipe.testSlots) ? pipe.testSlots : null;
    const ai = (has, fn) => {
      const present = CLIS.filter(([k]) => obj(d.ai[k]));
      const lines = present.filter(([k]) => has(d.ai[k])).map(([k, name]) => `${name}: ${fn(d.ai[k])}`);
      const unmeasured = present.filter(([k]) => !has(d.ai[k])).map(([, name]) => name);
      if (unmeasured.length) lines.push(`Not measured: ${unmeasured.join(', ')}`);
      return lines;
    };
    return [
      ['cpu', 'CPU & forks/s', u(sum(cpu.user, cpu.sys), '%'), [`${u(d.forksPerSec, ' forks/s')}`, `${u(cpu.iowait, '%')} I/O wait`], P((p) => sum(p.usr, p.sys))],
      ['mem', tmp ? 'Memory & /tmp' : 'Memory & Swap', pair(d.ramGB), [`${tmp ? '/tmp' : 'Swap'} ${pair(tmp ? d.tmpfsGB : d.swapGB)}`], P((p) => p.ram)],
      ['disk', 'Disk I/O', u(sum(disk.readMBps, disk.writeMBps), ' MB/s'), [`${u(disk.readMBps, ' MB/s')} read, ${u(disk.writeMBps, ' MB/s')} write`, `${u(disk.freePct, '%')} free`], P((p) => sum(p.rd, p.wr))],
      ['ai', 'AI Provider Speed', u(ofMain(d, 'outputTokPerSec'), ' tok/s'),
        ai((c) => num(c.outputTokPerSec) || num(c.ttftSec), (c) => `${u(c.outputTokPerSec, ' tok/s')}, TTFT ${u(c.ttftSec, ' s')}${obj(c.retries) ? `, retries ${retries(c.retries)}` : ''}`), G((x) => ofMain(x, 'outputTokPerSec'))],
      ['cache', 'Cache & Context', u(ofMain(d, 'cacheHitPct'), '% hit'),
        ai((c) => num(c.cacheHitPct) || num(c.peakContextTokens) || num(c.autoCompactions), (c) => `${u(c.cacheHitPct, '% hit')}, peak ${u(c.peakContextTokens, ' tokens')}${num(c.autoCompactions) ? `, ${u(c.autoCompactions, ' compactions')}` : ''}`), G((x) => ofMain(x, 'cacheHitPct'))],
      ['slots', 'Hooks & Test Slots', u(pipe.hookMs, ' ms'), ['median hook time', `Test slots ${slots ? `${f(slots.active)} / ${f(slots.max)}` : NONE}`, `Slot wait ${u(pipe.slotWaitSec, ' s')}`],
        G((x) => x.pipeline.hookMs)],
    ];
  }
  function tile(ctx, [key, label, figure, lines, vals]) {
    const t = ctx.h('div', 'figure metric-tile perf-tile');
    t.dataset.tile = key;
    const top = ctx.h('div', 'perf-tile-top'), values = vals.filter(num);
    const metric = { ai: 'tok', cache: 'hit', slots: 'hook' }[key] || key;
    const unit = CHARTS.find(([id]) => id === metric)[3];
    top.append(ctx.h('span', 'figure-label', label), ctx.h('span', 'ct-mono', `hi ${values.length ? u(Math.max(...values), unit) : NONE}`));
    t.append(top, ctx.h('span', `num${figure === NONE || figure.startsWith(`${NONE} `) ? ' unknown' : ''}`, figure),
      ...lines.map((l) => ctx.h('span', 'tile-sub', l)), spark(vals, label));
    return t;
  }
  // The levels at which a reading is an anomaly: a first token this slow (s), a CPU this busy (%, user and system), this
  // much I/O wait (%), memory this full (%), a /tmp (tmpfs) this full (%), less disk free than this (%), a median hook
  // this slow (ms).
  const SLOW = { ttftSec: 10, cpuPct: 90, iowaitPct: 20, ramPct: 90, tmpPct: 40, diskFreePct: 10, hookMs: 500 };
  const over = (x, at) => num(x) && x >= at;
  // The reading's anomalies, in two lists of texts: api, of the AI provider, outside the machine (a CLI's 429 rate-limit
  // and 529 overload retries, a slow first token); host, the machine's own bottlenecks (CPU, I/O wait, memory, /tmp,
  // disk, hooks), which Machine tuning can help. A share is kept to 12 significant digits, which drops only the floating
  // point error (2.26 / 5.65 is 39.99999999999999%, which is the 40% limit) and keeps a share under the limit under it.
  const pct = (x) => (num(x.used) && num(x.total) && x.total > 0 ? Number(((x.used / x.total) * 100).toPrecision(12)) : null);
  function anomalies(d) {
    const cpu = obj(d.cpu) ? d.cpu : {}, disk = obj(d.disk) ? d.disk : {}, ram = obj(d.ramGB) ? d.ramGB : {}, tmp = obj(d.tmpfsGB) ? d.tmpfsGB : {};
    const api = CLIS.filter(([k]) => obj(d.ai[k])).flatMap(([k, name]) => {
      const c = d.ai[k], r = obj(c.retries) ? c.retries : {}, n = sum(...['429', '529'].map((x) => (over(r[x], 1) ? r[x] : null)));
      // n counts tries, not requests: two retries of one request are 2.
      return [n && `${name} retried ${f(n)} ${n === 1 ? 'time' : 'times'} (${retries(r)}): the AI provider limited the rate or was overloaded.`,
        over(c.ttftSec, SLOW.ttftSec) && `${name} waited ${u(c.ttftSec, ' s')} for the first token: the AI provider is slow.`];
    });
    const busy = sum(cpu.user, cpu.sys), full = pct(ram), tmpFull = pct(tmp);
    const host = [over(busy, SLOW.cpuPct) && `The CPU is ${u(busy, '%')} busy.`,
      over(cpu.iowait, SLOW.iowaitPct) && `The CPU waits for the disk ${u(cpu.iowait, '%')} of the time.`,
      over(full, SLOW.ramPct) && `Memory is ${u(full, '%')} full (${pair(ram)}).`,
      over(tmpFull, SLOW.tmpPct) && `/tmp is ${u(tmpFull, '%')} full (${pair(tmp)}).`,
      num(disk.freePct) && disk.freePct < SLOW.diskFreePct && `The disk has only ${u(disk.freePct, '%')} free.`,
      over(d.pipeline.hookMs, SLOW.hookMs) && `The median hook takes ${u(d.pipeline.hookMs, ' ms')}.`];
    // Which host readings the reading has (read) and has not (unread): a missing one is not under its limit. CPU use
    // and I/O wait apart: macOS gives CPU use but no I/O wait (portable.sh p_hostlook).
    const had = [['CPU', num(busy)], ['I/O wait', num(cpu.iowait)], ['memory', num(full)], ['/tmp', num(tmpFull)], ['disk', num(disk.freePct)], ['hook times', num(d.pipeline.hookMs)]];
    return { api: api.filter(Boolean), host: host.filter(Boolean), read: had.filter(([, x]) => x).map(([k]) => k), unread: had.filter(([, x]) => !x).map(([k]) => k) };
  }
  // A list in words: "a, b and c" (or "a, b or c").
  const words = (xs, last) => xs.reduce((s, x, i) => (i ? `${s}${i === xs.length - 1 ? ` ${last} ` : ', '}${x}` : x), '');
  // The anomaly callouts, each a reason block (.why-block) with its label: the AI provider's (when it has an anomaly),
  // which says the machine is not the cause, and the machine's, with a button that opens Machine tuning on the machine
  // read (tune, parts/health-tuning.js): its bottlenecks, or with none, that its headroom looks clean (or, with no host
  // reading at all, that it has none).
  function callouts(ctx, d, button, tune) {
    const { api, host, read, unread } = anomalies(d), h = ctx.h, box = h('div', 'perf-callouts');
    box.dataset.key = 'callouts';
    const block = (kind, label, lines) => {
      const b = h('div', 'reason why-block perf-callout');
      b.dataset.kind = kind;
      b.append(h('strong', 'why-label', label), ctx.text.fill(h('div', 'why-text'), lines.join(' '), null, new Set(), 'why'));
      box.append(b);
      return b;
    };
    if (api.length) block('api', 'AI provider: not this machine', [...api, 'Machine tuning does not change this.']);
    // Named as the switcher names the machine read: the build machine only when the host file names one (S.avail).
    const which = S.target === 'host' && S.avail === true ? 'The build machine' : 'This machine';
    // With no bottleneck, it names only the readings it had as under their limits, and the ones it did not have apart.
    const fine = [read.length && `${ctx.cap(words(read, 'and'))} ${read.length === 1 ? 'is under its limit' : 'are under their limits'}.`,
      unread.length && `No reading of ${words(unread, 'or')}.`].filter(Boolean);
    const own = host.length ? block('host', `${which} is a bottleneck`, host)
      : read.length ? block('fine', 'Host headroom looks clean', fine) : block('unread', 'No host reading', fine);
    own.append(button(ctx, 'Open Machine tuning', () => tune(ctx, S.target)));
    return box;
  }
  // The cards' wall-clock time of the range (the reading's pipeline.wallSec, perf_pipe in lib/perf.sh, in seconds) as
  // one bar of its five parts, each with its time and share in the legend.
  const WALL = [['aiWait', 'AI wait'], ['tests', 'Tests'], ['hooksTools', 'Hooks & tools'], ['gitWorktree', 'Git/worktree'], ['slotLockWait', 'Slot/lock wait']];
  function breakdown(ctx, d, name) {
    const { segbar, legend } = window.DASH_APP.use('metrics-spark'), w = obj(d.pipeline.wallSec) ? d.pipeline.wallSec : {};
    const segs = WALL.map(([k, said], i) => [`fill-s${i + 1}`, num(w[k]) && w[k] > 0 ? w[k] : 0, said]);
    const total = segs.reduce((a, [, n]) => a + n, 0), box = ctx.h('div', 'perf-wall');
    box.dataset.key = 'wall';
    const heading = ctx.h('h3', 'group-title', `Card Wall-Clock Time (${name})`);
    if (total) heading.append(ctx.h('span', 'ct-mono', `Total: ${ctx.text.clockTook(total)}`));
    box.append(heading);
    if (!total) { box.append(ctx.h('p', 'unknown', `No card step ran in this time range (${name}).`)); return box; }
    const said = segs.map(([cls, n, label]) => [cls, n, `${label} ${ctx.text.clockTook(n)} (${Math.round((n / total) * 100)}%)`]);
    box.append(segbar(ctx, said, `Card wall-clock time: ${said.map(([, , t]) => t).join(', ')}`), legend(ctx, said.map(([cls, , t]) => [cls, t])));
    return box;
  }
  const LENSES = [['all', 'All'], ['ai', 'AI & CLI'], ['pipe', 'Conveyor Pipeline'], ['os', 'Machine OS']];
  // The eight charts: [key, lens, title, unit, of: the trend's points (the host's samples) or the AI and pipeline
  // readings over time (got), the value of one]. The trend keeps no AI or pipeline reading.
  const CHARTS = [
    ['cpu', 'os', 'CPU', '%', 'trend', (p) => sum(p.usr, p.sys)],
    ['mem', 'os', 'Memory used', ' GB', 'trend', (p) => p.ram],
    ['disk', 'os', 'Disk I/O', ' MB/s', 'trend', (p) => sum(p.rd, p.wr)],
    ['tok', 'ai', 'Output speed', ' tok/s', 'got', (x) => ofMain(x, 'outputTokPerSec')],
    ['ttft', 'ai', 'Time to first token', ' s', 'got', (x) => ofMain(x, 'ttftSec')],
    ['hit', 'ai', 'Cache hit', '%', 'got', (x) => ofMain(x, 'cacheHitPct')],
    ['hook', 'pipe', 'Hook time', ' ms', 'got', (x) => x.pipeline.hookMs],
    ['slotwait', 'pipe', 'Test slot wait', ' s', 'got', (x) => x.pipeline.slotWaitSec],
  ];
  // A time of a chart (seconds since 1970) as the Board writes times, with its date on the ranges of a day or more and
  // its seconds on Live, whose readings are seconds apart.
  const at = (ctx, t) => ctx.stamp(t * 1000, { date: S.range === '24h' || S.range === '7d', seconds: S.range === '5m' });
  // One chart: a line of its readings over time, each a point with its hover text (an SVG title, as the Metrics charts'),
  // and a dashed mark at each tuning change of the trend (trend.tuning) in its time, with the hover text Tuning applied.
  // A chart whose points are each the start of a step (the trend's, a series') draws a mark at the start of its step
  // too, so a mark in the newest step is drawn.
  function chart(ctx, [key, lens, title, unit, of, val], d) {
    const { s } = window.DASH_APP.use('metrics-spark'), h = ctx.h, fig = h('figure', 'chart perf-chart');
    Object.assign(fig.dataset, { chart: key, lens });
    const src = (of === 'trend' ? host(d) : got(d)).map((p) => [p.t, val(p)]);
    const step = of === 'trend' ? d.trend.stepSec : S.range === '5m' ? null : d.series.stepSec;
    const mark = (t) => (num(step) && step > 0 ? Math.floor(t / step) * step : t);
    const pts = src.filter(([t, v]) => num(t) && num(v)).sort((a, b) => a[0] - b[0]);
    const cap = h('figcaption', 'group-title', title);
    fig.append(cap);
    if (!pts.length) { fig.append(h('p', 'unknown', 'No readings yet')); return fig; }
    // One reading is a point in the middle, with its hover text and the tuning marks of its step.
    const vs = pts.map((p) => p[1]), lo = Math.min(0, ...vs), top = Math.max(...vs), hi = top > lo ? top : lo + 1;
    const t0 = pts[0][0], span = pts[pts.length - 1][0] - t0 || 1, W = 300, H = 80, P = 6;
    const x = (t) => (pts.length < 2 ? W / 2 : P + ((t - t0) * (W - 2 * P)) / span).toFixed(1), y = (v) => (H - P - ((v - lo) * (H - 2 * P)) / (hi - lo)).toFixed(1);
    cap.append(' ', h('span', 'metrics-sum', `now ${u(vs[vs.length - 1], unit)}, high ${u(top, unit)}`));
    const svg = s('svg', { viewBox: `0 0 ${W} ${H}`, class: 'chart-svg', role: 'img', 'aria-label': `${title}: ${pts.length} readings, now ${u(vs[vs.length - 1], unit)}, high ${u(top, unit)}` },
      s('line', { x1: P, x2: W - P, y1: H - P, y2: H - P, class: 'axis' }));
    (Array.isArray(d.trend.tuning) ? d.trend.tuning : []).filter((m) => obj(m) && num(m.t) && mark(m.t) >= t0 && mark(m.t) <= t0 + span)
      .forEach((m) => svg.append(s('line', { x1: x(mark(m.t)), x2: x(mark(m.t)), y1: 0, y2: H - P, class: 'perf-tuning' }, s('title', null, `Tuning applied, ${at(ctx, m.t)}`))));
    const line = pts.map(([t, v], i) => `${i ? 'L' : 'M'}${x(t)} ${y(v)}`).join('');
    svg.append(s('path', { d: `${line} V${H - P} H${x(t0)} Z`, class: 'perf-area' }),
      s('path', { d: line, class: 'perf-line' }),
      ...pts.map(([t, v]) => s('circle', { cx: x(t), cy: y(v), r: 3, class: 'perf-pt' }, s('title', null, `${at(ctx, t)}: ${u(v, unit)}`))));
    fig.append(svg);
    return fig;
  }
  // The lens (All, or one of the three kinds) and the charts it shows, with the legend of the tuning marks when one is
  // drawn.
  function charts(ctx, d, bar) {
    const box = ctx.h('div', 'perf-lens'), grid = ctx.h('div', 'metric-charts perf-charts');
    box.dataset.key = 'charts';
    const lens = bar(ctx, 'Lens', LENSES, S.lens, (id) => { S.lens = id; ctx.redraw(); });
    grid.append(...CHARTS.filter((c) => S.lens === 'all' || c[1] === S.lens).map((c) => chart(ctx, c, d)));
    const head = ctx.h('div', 'group-title', `Telemetry Charts (${grid.childElementCount} of ${CHARTS.length})`);
    head.append(lens);
    box.append(head, grid);
    if (grid.querySelector('.perf-tuning')) head.append(window.DASH_APP.use('metrics-spark').legend(ctx, [['dash dash-tuning', 'Tuning applied']]));
    return box;
  }
  const CMD = 200; // the characters of a process's command shown, as Work now's (dashboard.sh --work)
  // The busy work now (the reading's top: busy_work --json, lib/busy.sh), the heaviest first: a row of each card and
  // step, then of each process no card owns, with its CPU, RAM and disk I/O (a card's: the sums of its busy processes)
  // and a card's context and cache hit (its session's last request); — where the reading gives none.
  const ctxOf = (c) => (obj(c) && num(c.tokens) ? `${f(c.tokens / 1000)}k / ${u(c.cacheHitPct, '% hit')}` : NONE);
  function consumers(ctx, d) {
    const h = ctx.h, box = h('div', 'perf-top'), top = obj(d.top) ? d.top : null;
    box.dataset.key = 'top';
    box.append(h('h3', 'group-title', 'Top Consumers Now'));
    const list = (k) => (top && Array.isArray(top[k]) ? top[k].filter(obj) : []), groups = list('groups'), other = list('other');
    if (!top) { box.append(h('p', 'unknown', 'The machine could not list its processes.')); return box; }
    if (!groups.length && !other.length) { box.append(h('p', 'unknown', 'Nothing is busy.')); return box; }
    const t = h('table', 'metrics-table perf-top-table'), head = h('tr'), body = h('tbody');
    ['Card and step, or process', 'CPU %', 'RAM', 'Disk I/O', 'Context/Cache'].forEach((c, i) => { const th = h('th', i ? 'r' : null, c); th.scope = 'col'; head.append(th); });
    // A row: its name (nodes or texts) and its readings (a group or a process of the reading's top).
    const row = (name, x) => {
      const tr = h('tr'), th = h('th');
      th.scope = 'row';
      th.append(...name);
      tr.append(th, ...[u(x.cpu, '%'), u(x.ramMB, ' MB'), u(x.ioMBps, ' MB/s'), ctxOf(x.context)].map((v) => h('td', `r${v === NONE ? ' unknown' : ''}`, v)));
      body.append(tr);
    };
    const said = (v) => (typeof v === 'string' && v ? v : null);
    // A card as Work now names it: its issue, else its id; its project; its step, or left over when it is closed.
    groups.forEach((g) => row([`Card ${g.issue ? `#${g.issue}` : said(g.card) || '?'}${said(g.project) ? ` (${g.project})` : ''}, ${g.closed === true ? 'closed: left over' : `${said(g.step) || 'unknown'} step`}`], g));
    other.forEach((p) => {
      const cmd = String(p.command || '');
      row([h('code', 'why-code', cmd.length > CMD ? `${cmd.slice(0, CMD)}…` : cmd), ` (pid ${num(p.pid) ? p.pid : '?'})`], p);
    });
    const thead = h('thead');
    thead.append(head);
    t.append(thead, body);
    box.append(t, h('p', 'row-meta', 'CPU is the share of one core over the last second, and disk I/O is the MB read and written a second between the two I/O scans. Context is the tokens of a card session\'s last request, with the share read from the cache.'));
    return box;
  }
  // The tab: the machine (when the host file names a build machine), its range and Pause, then the reading's tiles,
  // its anomaly callouts, the wall-clock bar, the charts of the lens picked and the top consumers. el is the panel's element, which Live
  // checks is in view.
  // Each statistic can arrive on its own, including a last wait before a percentile exists.
  function waits(dispatch, format) {
    return ['start', 'push'].flatMap((action) => [
      [`Last ${action} wait`, dispatch?.[action]],
      [`95th percentile of ${action} waits`, dispatch?.[action + 'P95']],
    ]).filter(([, seconds]) => Number.isFinite(seconds)).map(([label, seconds]) => [label, format(seconds)]);
  }

  function view(ctx, el, { bar, button, readAge, targets, tune }, records) {
    Object.assign(S, { on: true, ctx, el });
    go();
    const h = ctx.h, box = h('div', 'perf'), head = h('div', 'perf-head');
    const ranges = bar(ctx, 'Time range', RANGES, S.range, pick);
    ranges.dataset.key = 'ranges';
    const p = button(ctx, S.paused ? 'Resume' : 'Pause', pause, S.range !== '5m');
    p.setAttribute('aria-pressed', String(S.paused));
    p.classList.add('perf-pause');
    // Shown while the last reading says the host file names a build machine (a reading of this machine that says
    // no more takes the tab back to the build machine: read), and, before any reading (S.avail null), when the build
    // machine gave no reading or this machine is picked: this machine's read runs apart from it (as Machine tuning's).
    if (S.avail === true || (S.avail === null && (S.error || S.target === 'local'))) {
      const m = bar(ctx, 'Machine', targets, S.target, (id) => pick(S.range, id));
      m.dataset.key = 'targets';
      head.append(m);
    }
    const name = RANGES.find(([id]) => id === S.range)[1];
    head.append(ranges, p);
    if (S.error) head.append(ctx.chip('Read failed', 'quiet'));
    else if (S.range === '5m' && !S.data && !S.paused) head.append(ctx.chip('Reading…', 'quiet'));
    else if (S.range === '5m') head.append(S.paused ? ctx.chip('Paused', 'quiet') : ctx.chip(`Live · ${EVERY / 1000} s poll`, 'ok'));
    else head.append(ctx.chip(`Window: ${name}`, 'quiet'));
    box.append(head);
    for (const record of records || []) {
      const figures = waits(record.dispatch, ctx.text.clockTook);
      if (!figures.length) continue;
      const section = h('div', 'perf-waits');
      section.dataset.key = `waits:${record.repo}`;
      section.append(h('h3', 'group-title', `Dispatch waits · ${record.repo}`));
      for (const [label, value] of figures) section.append(ctx.text.measure(label, value));
      box.append(section);
    }
    if (S.error) box.append(h('p', 'work-state', `The Board could not read the performance: ${S.error}`));
    if (!S.data) {
      if (!S.error) box.append(h('p', 'work-state', S.paused && S.range === '5m' ? `${name} is paused: Resume reads it.` : `Reading the performance (${name})…`));
      return box;
    }
    if (S.range !== '5m') head.append(readAge(ctx, S.data.time));
    const grid = h('div', 'figures metric-tiles perf-tiles');
    grid.dataset.key = 'perf-tiles';
    grid.append(...tiles(S.data).map((t) => tile(ctx, t)));
    box.append(grid, callouts(ctx, S.data, button, tune), breakdown(ctx, S.data, name), charts(ctx, S.data, bar), consumers(ctx, S.data));
    return box;
  }
  window.DASH_APP.part('health-perf', (shared) => ({ view: (ctx, el, records) => view(ctx, el, shared, records), leave, stop, wake, anomalies, waits, tiles }));
})();
