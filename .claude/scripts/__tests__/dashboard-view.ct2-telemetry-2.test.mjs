// SPDX-License-Identifier: Apache-2.0
// Telemetry's Performance view on Control Tower v2 (index.html) in jsdom (parts/health-perf.js): GET perf?range=<range>
// drawn as six tiles with sparklines, read again every 2.5 s on Live (5m) only while the view is open, the page
// visible and Pause off; the wall-clock bar, the charts under a lens, the top consumers and the callouts. The view
// ribbon is the tab bar (dashboard-view.ct2-telemetry.test.mjs). Shared setup: dashboard-view.helpers.mjs (its timers
// run only when a case says so: later, tick) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, deliver, full, settle, cases, later, seen, tick, css, cssRule, cssAt } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const EVERY = 2500; // health-perf.js EVERY: the wait between two Live reads
const point = (t, usr, ram, rd) => ({ t, n: 1, usr, sys: 2, iow: 1, fork: 40, ram, ramT: 32, rd, wr: 1 });
// A reading as `conveyor.sh perf --range <range> --json` gives it through dashboard.sh --perf (lib/perf.sh).
const PERF = (range, more = {}) => ({ target: 'host', localAvailable: false, host: 'devbox', command: 'conveyor.sh perf', time: '2026-12-02T06:00:00Z', os: 'Linux', lookSec: 1,
  range, since: '2026-12-02T05:55:00Z', cpu: { user: 30.5, sys: 4.5, iowait: 2 }, forksPerSec: 120, ramGB: { used: 12.3, total: 32 }, swapGB: { used: 0, total: 8 },
  tmpfsGB: { used: 1.5, total: 16 }, disk: { readMBps: 3, writeMBps: 7, freePct: 41 },
  ai: { claude: { sessions: 3, ttftSec: 1.25, outputTokPerSec: 55.5, retries: { 429: 2, 529: 0 }, cacheHitPct: 91.2, peakContextTokens: 120000, autoCompactions: 1 } },
  pipeline: { activeCards: 2, cardCap: 4, testSlots: { active: 1, max: 3 }, slotWaitSec: 4, hookMs: 35.5 },
  trend: { stepSec: 60, points: [point(60, 10, 11, 2), point(120, 20, 12, 5), point(180, 15, 12.5, 4)], tuning: [] }, series: { stepSec: 60, points: [] }, ...more });
const reply = (body) => ({ ok: true, status: 200, json: () => Promise.resolve(body) });
// The page at Telemetry's Health Status view, with the server's answers to GET perf by address.
function page(replies) {
  const w = v2({ query: '?tab=overview&view=health' });
  w.perfReplies = replies;
  deliver(w, full());
  return w;
}
const el = (w) => panel(w, 'health');
// The view ribbon's buttons (the tab bar of index.html's Health panel): Health Status, Performance, Machine Tuning.
const VIEW = { Status: 'health', Performance: 'perf', 'Machine tuning': 'tuning' };
const tabs = (w, label) => Array.from(el(w).querySelectorAll(`.metrics-tabs[aria-label="${label}"] .metrics-tab`));
const tab = (w, label, said) => (label === 'Health' ? $(w, `#sub-${VIEW[said]}`) : tabs(w, label).find((b) => b.textContent === said));
const asks = (w) => w.perfAsks || [];
const pause = (w) => el(w).querySelector('.perf-head .perf-pause');
const waits = (w, ms) => w.timeouts.filter((t) => t.ms === ms).length;
const LOOK = 1000; // the server's host sample (lookSec): the time a Live reply takes to come back
// A reply that comes back LOOK ms after it was asked for, on the page's clock.
const slow = (w, body) => ({ ok: true, status: 200, json: () => { w.clock += LOOK; return Promise.resolve(body); } });
const settled = async () => { await settle(); await settle(); await settle(); };
const click = async (b) => { b.click(); await settled(); };
// Runs every timer that waits, as their time would come; then the replies they asked for.
const due = async (w) => { later(w); await settled(); };
const tile = (w, key) => el(w).querySelector(`.perf-tile[data-tile="${key}"]`);
const lines = (t) => Array.from(t.querySelectorAll('.tile-sub')).map((x) => x.textContent);

// Bugs: the view drew no range or Pause; a tile left out a reading, drew no sparkline, or showed a reading the reply
// does not have as a number.
test('v2 Performance: ranges, Pause, and six tiles with sparklines', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m', { tmpfsGB: undefined, disk: { readMBps: 3 } })) });
  assert.deepEqual(asks(w), [], 'nothing is read before the owner opens the view');
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(asks(w), ['perf?range=5m'], 'opening the view reads Live (5m) once');
  assert.deepEqual(tabs(w, 'Time range').map((b) => [b.textContent, b.getAttribute('aria-selected')]),
    [['Live (5m)', 'true'], ['1 hour', 'false'], ['24 hours', 'false'], ['7 days', 'false']]);
  assert.equal(pause(w).textContent, 'Pause');
  assert.deepEqual(Array.from(el(w).querySelectorAll('.perf-tile')).map((t) => [t.dataset.tile, t.querySelector('.figure-label').textContent]),
    [['cpu', 'CPU & forks/s'], ['mem', 'Memory & Swap'], ['disk', 'Disk I/O'], ['ai', 'AI Provider Speed'], ['cache', 'Cache & Context'], ['slots', 'Hooks & Test Slots']]);
  assert.ok(Array.from(el(w).querySelectorAll('.perf-tile')).every((t) => t.querySelector('svg.spark')), 'each tile has an inline SVG sparkline');
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '35%');
  assert.deepEqual(lines(tile(w, 'cpu')), ['120 forks/s', '2% I/O wait']);
  assert.ok(tile(w, 'cpu').querySelector('svg.spark path.spark-line'), 'the CPU sparkline draws the trend points');
  // On Live the trend's points and then the reading got (35%): #2627, the host's lines drew the trend alone.
  assert.equal(tile(w, 'cpu').querySelector('svg.spark').getAttribute('aria-label'), 'CPU & forks/s: 12, 22, 17, 35');
  assert.deepEqual(lines(tile(w, 'mem')), ['Swap 0 / 8 GB'], 'with no tmpfs /tmp the tile shows swap');
  assert.deepEqual(lines(tile(w, 'disk')), ['3 MB/s read, — write', '— free'], 'a disk reading the reply leaves out shows as —, with no MB/s after it');
  assert.equal(tile(w, 'ai').querySelector('.num').textContent, '55.5 tok/s');
  assert.deepEqual(lines(tile(w, 'ai')), ['Claude: 55.5 tok/s, TTFT 1.3 s, retries 429: 2, 529: 0']);
  assert.deepEqual(lines(tile(w, 'cache')), ['Claude: 91.2% hit, peak 120000 tokens, 1 compactions']);
  assert.deepEqual(lines(tile(w, 'slots')), ['median hook time', 'Test slots 1 / 3', 'Slot wait 4 s']);
  // A second Live reading, of a new time (one of the same time is the server's kept copy again, not got twice): the
  // AI, cache and hook tiles draw the readings got, now two.
  w.perfReplies['perf?range=5m'] = reply(PERF('5m', { time: '2026-12-02T06:00:03Z', tmpfsGB: undefined, disk: { readMBps: 3 } }));
  await due(w);
  assert.equal(asks(w).length, 2);
  assert.deepEqual(Array.from(el(w).querySelectorAll('.perf-tile')).map((t) => [t.dataset.tile, Boolean(t.querySelector('svg.spark path.spark-line'))]),
    [['cpu', true], ['mem', true], ['disk', true], ['ai', true], ['cache', true], ['slots', true]], 'each tile draws a sparkline line, not an empty SVG');
});

// Bug: on 1 hour, 24 hours and 7 days, which are read once, the AI Provider Speed, Cache & Context and Hooks & Test
// Slots sparklines drew only the one reading got, so their SVGs stayed blank; they draw the reply's series.
test('v2 Performance: on 1 hour, 24 hours and 7 days the AI, cache and hook sparklines draw the series, read once', async () => {
  const sp = (t, tok, hit, ms) => ({ t, ai: { claude: { sessions: 1, outputTokPerSec: tok, cacheHitPct: hit } }, pipeline: { hookMs: ms } });
  const series = { stepSec: 60, points: [sp(60, 40, 80, 20), sp(120, 50, 85, 30), sp(180, 45, 90, 25)] };
  const w = page(Object.fromEntries(['5m', '1h', '24h', '7d'].map((r) => [`perf?range=${r}`, reply(PERF(r, { series }))])));
  await click(tab(w, 'Health', 'Performance'));
  for (const [r, said] of [['1h', '1 hour'], ['24h', '24 hours'], ['7d', '7 days']]) {
    await click(tab(w, 'Time range', said));
    assert.equal(asks(w).filter((a) => a === `perf?range=${r}`).length, 1, `${said} is read once`);
    for (const [key, vals] of [['ai', '40, 50, 45'], ['cache', '80, 85, 90'], ['slots', '20, 30, 25']]) {
      const svg = tile(w, key).querySelector('svg.spark');
      assert.ok(svg.querySelector('path.spark-line'), `${said}: the ${key} sparkline draws a line, not an empty SVG`);
      assert.match(svg.getAttribute('aria-label'), new RegExp(`: ${vals}$`), `${said}: the ${key} sparkline draws the series' readings`);
    }
  }
});

// Bug: the series sends a step for any reading, so with AI and cache readings in steps 1 and 3 and hook timings in
// steps 2 and 4, each sparkline got two numbers with a gap between them, lifted the pen at the gap and drew two moves
// and no line. A step with no reading of a tile's metric is left out of that tile's sparkline.
test('v2 Performance: on 1 hour, sparklines whose readings fall in alternating steps still draw a line', async () => {
  const ai = (t, tok, hit) => ({ t, ai: { claude: { sessions: 1, outputTokPerSec: tok, cacheHitPct: hit } }, pipeline: {} });
  const hook = (t, ms) => ({ t, ai: {}, pipeline: { hookMs: ms } });
  const series = { stepSec: 60, points: [ai(60, 40, 80), hook(120, 20), ai(180, 45, 90), hook(240, 30)] };
  const w = page({ 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('1h', { series })) });
  await click(tab(w, 'Health', 'Performance'));
  await click(tab(w, 'Time range', '1 hour'));
  for (const [key, vals] of [['ai', '40, 45'], ['cache', '80, 90'], ['slots', '20, 30']]) {
    const svg = tile(w, key).querySelector('svg.spark'), d = svg.querySelector('path.spark-line')?.getAttribute('d') || '';
    assert.match(d, /^M[\d.]+ [\d.]+L[\d.]+ [\d.]+$/, `the ${key} sparkline of readings ${vals} draws one segment, not two moves: d="${d}"`);
    assert.match(svg.getAttribute('aria-label'), new RegExp(`: ${vals}$`), `the ${key} sparkline names its readings ${vals}`);
  }
});

// Bugs: Live read on after the owner left the view, paused, or hid the page (a read already waiting ran all the same),
// or did not start again when they came back; Live waited 2.5 s after each reply, so with the 1 s host sample the
// reads were 3.5 s apart.
test('v2 Performance: Live reads every 2.5 s only while the view is open, the page visible and Pause off', async () => {
  const w = page({});
  w.perfReplies['perf?range=5m'] = slow(w, PERF('5m'));
  await click(tab(w, 'Health', 'Performance'));
  assert.equal(waits(w, EVERY - LOOK), 1, 'the next Live read starts EVERY ms after the one before started, not after its reply');
  await due(w);
  assert.equal(asks(w).length, 2, 'Live reads again when its time comes');
  await click(pause(w));
  assert.equal(pause(w).textContent, 'Resume');
  await due(w);
  assert.equal(asks(w).length, 2, 'Pause stops the read that waited');
  await click(pause(w));
  await due(w);
  assert.equal(asks(w).length, 3, 'Resume reads again');
  await click(tab(w, 'Health', 'Status'));
  await due(w);
  assert.equal(asks(w).length, 3, 'leaving the view stops the read that waited');
  await click(tab(w, 'Health', 'Performance'));
  await due(w);
  assert.equal(asks(w).length, 4, 'opening the view again reads again');
  seen(w, false);
  await due(w);
  assert.equal(asks(w).length, 4, 'a hidden page stops the read that waited');
  seen(w, true);
  await due(w);
  assert.equal(asks(w).length, 5, 'a page shown again reads again');
});

// Bugs: a Live reply that came back after the owner picked 1 hour was drawn as the 1 hour reading; 1 hour was read
// again after a good reading; the AI tiles took their figure from a CLI that ran fewer sessions, or left out the other
// CLI's line.
test('v2 Performance: a reply for a range no longer picked is dropped; the AI tiles lead with the CLI of the most sessions', async () => {
  const codex = { sessions: 5, ttftSec: 2, outputTokPerSec: 80, retries: { 429: 0, 529: 1 }, cacheHitPct: 60, peakContextTokens: 90000, autoCompactions: 0 };
  const w = page({ 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('1h', { cpu: { user: 70, sys: 5, iowait: 0 }, ai: { ...PERF('1h').ai, codex } })) });
  tab(w, 'Health', 'Performance').click(); // the Live read is still out
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(asks(w), ['perf?range=5m', 'perf?range=1h']);
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '75%', 'the 1 hour reading is drawn, not the Live one');
  assert.equal(tile(w, 'ai').querySelector('.num').textContent, '80 tok/s');
  assert.deepEqual(lines(tile(w, 'ai')), ['Claude: 55.5 tok/s, TTFT 1.3 s, retries 429: 2, 529: 0', 'Codex: 80 tok/s, TTFT 2 s, retries 429: 0, 529: 1']);
  assert.equal(tile(w, 'cache').querySelector('.num').textContent, '60% hit');
  await due(w);
  assert.equal(asks(w).length, 2, 'a good 1 hour reading is not read again');
});

// Bugs: picking Live (5m) again while paused read it all the same; Live picked while another range's read was out was
// read when that reply came back, after the page was hidden.
test('v2 Performance: Live picked while paused waits for Resume; a hidden page reads no Live picked before', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('1h')) });
  await click(tab(w, 'Health', 'Performance'));
  await click(pause(w));
  await click(tab(w, 'Time range', '1 hour'));
  await click(tab(w, 'Time range', 'Live (5m)'));
  assert.deepEqual(asks(w), ['perf?range=5m', 'perf?range=1h'], 'Live picked while paused is not read');
  assert.equal(pause(w).textContent, 'Resume');
  assert.equal(el(w).querySelector('.perf .work-state').textContent, 'Live (5m) is paused: Resume reads it.');
  await click(pause(w));
  assert.equal(asks(w).length, 3, 'Resume reads Live');
  tab(w, 'Time range', '1 hour').click(); // the 1 hour read is out
  tab(w, 'Time range', 'Live (5m)').click();
  seen(w, false);
  await settled();
  assert.equal(asks(w).length, 4, 'the page hidden before the 1 hour reply came back reads no Live');
  seen(w, true);
  await settled();
  assert.equal(asks(w).length, 5, 'the page shown again reads Live');
});

// Bugs: a range other than Live was read again and again; a reply of another range or shape was drawn as a reading;
// Live read on while the panel was off the page (another place of the rail), or did not start again when it came back.
test('v2 Performance: another range is read once; a reply that is no reading is said; the place in view gates Live', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('5m')) });
  await click(tab(w, 'Health', 'Performance'));
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(asks(w), ['perf?range=5m', 'perf?range=1h']);
  assert.match(el(w).querySelector('.perf .work-state').textContent, /not a performance reading/, 'a reading of another range is not drawn as 1 hour');
  assert.equal(el(w).querySelector('.perf-tile'), null);
  assert.equal(pause(w).disabled, true, 'Pause is for Live only');
  await due(w);
  assert.equal(asks(w).length, 2, '1 hour is not read again');
  await click(tab(w, 'Time range', 'Live (5m)'));
  assert.equal(asks(w).length, 3);
  $(w, '#nav-live').click();
  await due(w);
  assert.equal(asks(w).length, 3, 'a panel off the page does not read');
  $(w, '#nav-telemetry').click();
  await settled();
  tick(w, 1000); // the panel's tick: Live starts again when the panel is back in view
  await due(w);
  assert.equal(asks(w).length, 4, 'the panel back in view reads again');
});

const texts = (w, sel) => Array.from(el(w).querySelectorAll(sel)).map((x) => x.textContent);
const charts = (w) => Array.from(el(w).querySelectorAll('.perf-chart')).map((f) => f.dataset.chart);
const chart = (w, key) => el(w).querySelector(`.perf-chart[data-chart="${key}"]`);
const hovers = (f) => Array.from(f.querySelectorAll('circle.perf-pt > title')).map((t) => t.textContent);

// Bugs: the wall-clock bar drew a part of no time, or a share or a time that is not the part's; a lens showed charts
// of another kind, or not all eight under All; a chart point had no hover text, or the value of another reading; a
// tuning change was not marked, or one out of the chart's time was; a consumer row named the wrong card or step, or a
// long command ran on with no cut; the table showed — for RAM, disk I/O and context though the reading gives them
// (busy_work --json: ramMB, ioMBps, a card's context), or a number for one it does not give; Live points read seconds
// apart had the same hover time.
test('v2 Performance: the wall-clock bar, eight charts under a lens with hover texts and tuning marks, and the top consumers', async () => {
  const top = { groups: [{ card: 'c1', issue: 12, project: 'demo', step: 'build', cpu: 150.5, ramMB: 812.4, ioMBps: 3.25, context: { tokens: 120500, cacheHitPct: 91.5 }, processes: [] },
    { card: 'c2', project: 'demo', step: 'test', closed: true, cpu: 5, ramMB: null, ioMBps: null, context: null }],
    other: [{ pid: 42, cpu: 20, ramMB: 64, ioMBps: 0, command: 'x'.repeat(250) }, { pid: 43, cpu: 1, command: 'sleep 9' }] };
  const wallSec = { aiWait: 600, tests: 300, hooksTools: 60, gitWorktree: 40, slotLockWait: 0 };
  const base = PERF('5m');
  const at = (time, hookMs) => PERF('5m', { time, top, pipeline: { ...base.pipeline, hookMs, wallSec },
    // The second mark is after the Live reading (2026), the newest point of the host's charts on Live.
    trend: { ...base.trend, tuning: [{ t: 120, tuning: '1' }, { t: 4102444800, tuning: '2' }, 'not a mark'] } });
  const w = page({ 'perf?range=5m': reply(at('2026-12-02T06:00:00Z', 35.5)) });
  await click(tab(w, 'Health', 'Performance'));
  assert.equal(el(w).querySelectorAll('.perf-wall .segbar > span').length, 4, 'a part of no time draws no segment');
  assert.deepEqual(texts(w, '.perf-wall .legend li'), ['AI wait 10 min (60%)', 'Tests 5 min (30%)', 'Hooks & tools 1 min (6%)', 'Git/worktree 40 s (4%)', 'Slot/lock wait 0 s (0%)']);
  assert.deepEqual(tabs(w, 'Lens').map((b) => b.textContent), ['All', 'AI & CLI', 'Conveyor Pipeline', 'Machine OS']);
  assert.deepEqual(charts(w), ['cpu', 'mem', 'disk', 'tok', 'ttft', 'hit', 'hook', 'slotwait']);
  assert.ok(chart(w, 'cpu').querySelector('svg.chart-svg path.perf-line'), 'the CPU chart is an inline SVG line');
  assert.deepEqual(hovers(chart(w, 'cpu')).map((t) => t.replace(/^.*: /, '')), ['12%', '22%', '17%', '35%'], 'each point has its reading as hover text: the trend\'s, then the Live reading');
  assert.deepEqual(Array.from(chart(w, 'cpu').querySelectorAll('.perf-tuning > title')).map((t) => t.textContent.split(',')[0]), ['Tuning applied'],
    'the tuning change in the chart\'s time is marked; the one after it and one that is no mark are not');
  assert.deepEqual(texts(w, '.perf-lens > .legend li'), ['Tuning applied']);
  // Bug: a chart of one reading drew no SVG, only a text, so it had no point to hover.
  assert.deepEqual(hovers(chart(w, 'hook')).map((t) => t.replace(/^.*: /, '')), ['35.5 ms'], 'the first Live reading is an SVG point with its hover text');
  w.perfReplies['perf?range=5m'] = reply(at('2026-12-02T06:00:03Z', 40));
  await due(w);
  assert.deepEqual(hovers(chart(w, 'hook')).map((t) => t.replace(/^.*: /, '')), ['35.5 ms', '40 ms'], 'the second Live reading adds a point');
  assert.match(hovers(chart(w, 'hook'))[1], /:03\b/, 'a Live hover time has its seconds, so readings 3 s apart differ');
  await click(tab(w, 'Lens', 'AI & CLI'));
  assert.deepEqual(charts(w), ['tok', 'ttft', 'hit']);
  await click(tab(w, 'Lens', 'Conveyor Pipeline'));
  assert.deepEqual(charts(w), ['hook', 'slotwait']);
  await click(tab(w, 'Lens', 'Machine OS'));
  assert.deepEqual(charts(w), ['cpu', 'mem', 'disk']);
  assert.deepEqual(texts(w, '.perf-top-table thead th'), ['Card and step, or process', 'CPU %', 'RAM', 'Disk I/O', 'Context/Cache']);
  const rows = Array.from(el(w).querySelectorAll('.perf-top-table tbody tr')).map((r) => Array.from(r.children).map((c) => c.textContent));
  assert.deepEqual(rows, [['Card #12 (demo), build step', '151%', '812 MB', '3.3 MB/s', '121k / 91.5% hit'], ['Card c2 (demo), closed: left over', '5%', '—', '—', '—'],
    [`${'x'.repeat(200)}… (pid 42)`, '20%', '64 MB', '0 MB/s', '—'], ['sleep 9 (pid 43)', '1%', '—', '—', '—']], 'a command over 200 characters is cut; one under is not');
  assert.ok(el(w).querySelector('.perf-top-table tbody th code.why-code'), 'a command is a code span');
});

// Bugs: on a range read once (1 hour), the AI and pipeline charts and tile sparklines had one reading only, as they
// drew the readings the view got, not the reading's series (perf_series: one point for each step); a tuning change in
// the newest step was not marked, as the step's point is at its start; a reply with no series was drawn.
test('v2 Performance: on a range read once, the AI and pipeline charts draw the series, with the newest step\'s tuning mark', async () => {
  const ai = (tok) => ({ claude: { sessions: 1, outputTokPerSec: tok, ttftSec: 1, cacheHitPct: 80 } });
  const series = { stepSec: 60, points: [{ t: 60, ai: ai(40), pipeline: { hookMs: 20 } }, { t: 120, ai: {}, pipeline: { hookMs: 30, slotWaitSec: 2 } },
    { t: 180, ai: ai(50), pipeline: {} }, { t: 'x', ai: ai(99), pipeline: {} }, { t: 240, pipeline: {} }] };
  const base = PERF('1h');
  const w = page({ 'perf?range=1h': reply({ ...base, series, trend: { ...base.trend, tuning: [{ t: 130, tuning: '2' }, { t: 200, tuning: '3' }] } }) });
  await click(tab(w, 'Health', 'Performance'));
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(hovers(chart(w, 'tok')).map((t) => t.replace(/^.*: /, '')), ['40 tok/s', '50 tok/s'], 'the AI chart draws each step of the series; a step of no number t or no ai is left out');
  assert.deepEqual(hovers(chart(w, 'hook')).map((t) => t.replace(/^.*: /, '')), ['20 ms', '30 ms']);
  // Bug: a chart of one step's reading drew no SVG, so it had no hover text and no mark of the tuning in that step.
  assert.deepEqual(hovers(chart(w, 'slotwait')).map((t) => t.replace(/^.*: /, '')), ['2 s'], 'one step\'s reading is an SVG point with its hover text');
  assert.equal(chart(w, 'slotwait').querySelectorAll('.perf-tuning').length, 1, 'the tuning change at 130 s is marked in the one step, of 120 s; the one at 200 s is not');
  assert.equal(tile(w, 'ai').querySelectorAll('svg.spark path').length, 1, 'the AI tile\'s sparkline draws the series');
  assert.equal(chart(w, 'tok').querySelectorAll('.perf-tuning').length, 2, 'tuning changes at 130 s and at 200 s are marked in the steps of 120 s and of 180 s, the newest');
  assert.equal(chart(w, 'cpu').querySelectorAll('.perf-tuning').length, 2, 'and in the trend\'s chart too');
  w.perfReplies['perf?range=24h'] = reply({ ...PERF('24h'), series: undefined });
  await click(tab(w, 'Time range', '24 hours'));
  assert.match(el(w).querySelector('.perf .work-state').textContent, /not a performance reading/, 'a reply with no series is no reading');
});

// Bugs: a reading with no card time, no process list or no samples drew an empty bar, table or chart, or broke the view.
test('v2 Performance: a reading with no card time, no processes and no samples says so', async () => {
  // No samples: no trend point, and a Live reading with no CPU, memory or disk figure (a reading that has them draws
  // them: the Live charts case below).
  const w = page({ 'perf?range=5m': reply(PERF('5m', { trend: { stepSec: 60, points: [], tuning: [] }, cpu: undefined, ramGB: undefined, disk: undefined })) });
  await click(tab(w, 'Health', 'Performance'));
  assert.equal(el(w).querySelector('.perf-wall .unknown').textContent, 'No card step ran in this time range (Live (5m)).');
  assert.equal(el(w).querySelector('.perf-wall .segbar'), null);
  assert.equal(el(w).querySelector('.perf-top .unknown').textContent, 'The machine could not list its processes.');
  assert.equal(chart(w, 'cpu').querySelector('.unknown').textContent, 'No readings yet');
  assert.equal(el(w).querySelector('.perf-lens > .legend'), null, 'no tuning legend with no mark');
  const base = PERF('5m');
  w.perfReplies['perf?range=5m'] = reply(PERF('5m', { top: { groups: [], other: [] }, pipeline: { ...base.pipeline, wallSec: { aiWait: 0, tests: 0, hooksTools: 0, gitWorktree: 0, slotLockWait: 0 } } }));
  await due(w);
  assert.equal(el(w).querySelector('.perf-wall .unknown').textContent, 'No card step ran in this time range (Live (5m)).', 'all parts at 0 s draw no bar');
  assert.equal(el(w).querySelector('.perf-top .unknown').textContent, 'Nothing is busy.');
});

// Bug (#2627): on Live the CPU, Memory used and Disk I/O charts drew the ring's trend alone, so with no sample in it yet
// they said No readings yet under tiles that showed the Live CPU, memory and disk figures.
test('v2 Performance: Live draws the CPU, Memory used and Disk I/O charts from its readings when the trend has none', async () => {
  const live = (time, user, used, readMBps) => reply(PERF('5m', { time, cpu: { user, sys: 5 }, ramGB: { used, total: 32 }, disk: { readMBps, writeMBps: 1 }, trend: { stepSec: 60, points: [], tuning: [] } }));
  const w = page({ 'perf?range=5m': live('2026-12-02T06:00:00Z', 10, 12, 2) });
  await click(tab(w, 'Health', 'Performance'));
  w.perfReplies['perf?range=5m'] = live('2026-12-02T06:00:03Z', 20, 13, 4);
  await due(w);
  for (const [key, vals] of [['cpu', ['15%', '25%']], ['mem', ['12 GB', '13 GB']], ['disk', ['3 MB/s', '5 MB/s']]]) {
    assert.equal(chart(w, key).querySelector('.unknown'), null, `the ${key} chart says no No readings yet with two Live readings`);
    assert.deepEqual(hovers(chart(w, key)).map((t) => t.replace(/^.*: /, '')), vals, `the ${key} chart draws each Live reading`);
  }
  // Bug (#2627 review): a reading got more than Live's 5 minutes before the one drawn (the view left and opened again
  // later) stayed on the machine charts and sparklines, so they spanned more than Live. 06:05:02 drops 06:00:00.
  w.perfReplies['perf?range=5m'] = live('2026-12-02T06:05:02Z', 30, 14, 6);
  await due(w);
  for (const [key, vals] of [['cpu', ['25%', '35%']], ['mem', ['13 GB', '14 GB']], ['disk', ['5 MB/s', '7 MB/s']]]) {
    assert.deepEqual(hovers(chart(w, key)).map((t) => t.replace(/^.*: /, '')), vals, `the ${key} chart keeps only the Live readings of the last 5 minutes`);
  }
  assert.equal(tile(w, 'cpu').querySelector('svg.spark').getAttribute('aria-label'), 'CPU & forks/s: 25, 35', 'the CPU sparkline keeps only the last 5 minutes');
});

// Bug (#2627): a range picked while Live's read was in flight left that read running; it held up the new range's
// read until it came back (the server took seconds a read). The read left is cancelled, and its late reply not drawn.
test('v2 Performance: a range picked cancels the read in flight and reads the new range at once', async () => {
  const w = page({ 'perf?range=1h': reply(PERF('1h', { cpu: { user: 50, sys: 1 } })) });
  const plain = w.fetch, held = [];
  // The Live read never answers on its own: it ends only when its signal is aborted.
  w.fetch = (url, opt) => (url !== 'perf?range=5m' ? plain(url, opt) : (plain(url, opt), new Promise((ok, no) => {
    held.push(opt.signal);
    opt.signal.addEventListener('abort', () => no(new w.DOMException('aborted', 'AbortError')));
  })));
  await click(tab(w, 'Health', 'Performance'));
  assert.equal(held.length, 1, 'Live is read once');
  assert.equal(held[0].aborted, false);
  await click(tab(w, 'Time range', '1 hour'));
  assert.equal(held[0].aborted, true, 'picking 1 hour cancels the Live read in flight');
  assert.deepEqual(asks(w), ['perf?range=5m', 'perf?range=1h'], '1 hour is read with no wait for the Live reply');
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '51%', 'the 1 hour reading is drawn');
  assert.equal(el(w).querySelector('.perf .work-state'), null, 'the cancelled read shows no error');
});

// Bugs: the machine switcher showed with no build machine named, or did not change the machine read: Live and another
// range still read the build machine, or a build machine's reply that came back late was drawn as this machine's.
test('v2 Performance: the machine switcher shows only when localAvailable is true and changes the machine read', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m')) });
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(tabs(w, 'Machine'), [], 'no switcher when the host file names no build machine');
  w.perfReplies = { 'perf?range=5m': reply(PERF('5m', { localAvailable: true })), 'perf?range=1h': reply(PERF('1h', { localAvailable: true })),
    'perf?range=5m&target=local': reply(PERF('5m', { target: 'local', localAvailable: true, host: 'this machine', cpu: { user: 1, sys: 1, iowait: 0 } })),
    'perf?range=1h&target=local': reply(PERF('1h', { target: 'local', localAvailable: true, host: 'this machine' })) };
  await due(w);
  assert.deepEqual(tabs(w, 'Machine').map((b) => [b.textContent, b.getAttribute('aria-selected')]), [['Build machine', 'true'], ['This machine', 'false']]);
  later(w); // the next Live read of the build machine is out when this machine is picked
  await click(tab(w, 'Machine', 'This machine'));
  assert.deepEqual(asks(w).slice(-2), ['perf?range=5m', 'perf?range=5m&target=local'], 'the late build machine reply is dropped and this machine is read at once');
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '2%', 'this machine\'s reading is drawn');
  await due(w);
  assert.equal(asks(w).at(-1), 'perf?range=5m&target=local', 'Live reads this machine');
  await click(tab(w, 'Time range', '1 hour'));
  assert.equal(asks(w).at(-1), 'perf?range=1h&target=local');
  await click(tab(w, 'Machine', 'Build machine'));
  assert.equal(asks(w).at(-1), 'perf?range=1h');
  // A reply that names the other machine is no reading of the one picked.
  w.perfReplies['perf?range=1h&target=local'] = reply(PERF('1h', { localAvailable: true }));
  await click(tab(w, 'Machine', 'This machine'));
  assert.match(el(w).querySelector('.perf .work-state').textContent, /not a performance reading/);
  assert.ok(tab(w, 'Machine', 'Build machine'), 'the switcher stays while this machine is picked, so the owner can go back');
  // Bug: a reading of this machine that said the host file names no build machine left the switcher shown, on a
  // target that can no longer be picked.
  await click(tab(w, 'Machine', 'Build machine'));
  w.perfReplies['perf?range=1h&target=local'] = reply(PERF('1h', { target: 'local', localAvailable: false }));
  w.perfReplies['perf?range=1h'] = reply(PERF('1h'));
  await click(tab(w, 'Machine', 'This machine'));
  assert.deepEqual(asks(w).slice(-2), ['perf?range=1h&target=local', 'perf?range=1h'], 'a reading with localAvailable false takes the view back to the build machine');
  assert.deepEqual(tabs(w, 'Machine'), [], 'and the switcher goes');
});

// Bug: with a build machine named and SSH down, the first read failed with no localAvailable, so the switcher stayed
// hidden and This machine, whose read needs no SSH, could not be picked.
test('v2 Performance: a failed first read of the build machine still offers This machine', async () => {
  const down = { ok: false, status: 502, text: () => Promise.resolve('dashboard: devbox gave no perf reading: ssh: connect to host devbox port 22: Connection refused') };
  const w = page({ 'perf?range=5m': down, 'perf?range=5m&target=local': reply(PERF('5m', { target: 'local', localAvailable: true, host: 'this machine', cpu: { user: 1, sys: 1, iowait: 0 } })) });
  await click(tab(w, 'Health', 'Performance'));
  assert.match(el(w).querySelector('.perf .work-state').textContent, /Connection refused/, 'the build machine gave no reading');
  assert.ok(tab(w, 'Machine', 'This machine'), `the switcher shows after the failed read: ${el(w).querySelector('.perf-head').textContent}`);
  await click(tab(w, 'Machine', 'This machine'));
  assert.equal(asks(w).at(-1), 'perf?range=5m&target=local', 'This machine is read');
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '2%', 'this machine\'s reading is drawn');
  assert.ok(tab(w, 'Machine', 'Build machine'), 'the switcher stays, so the owner can try the build machine again');
});

const callouts = (w) => Array.from(el(w).querySelectorAll('.perf-callouts > .perf-callout'));
const said = (b) => Array.from(b.querySelectorAll('.why-line')).map((x) => x.textContent.trim());

// Bugs: an AI provider's 429/529 retries or slow first token were not told apart from the machine's own bottlenecks,
// or had a Machine tuning button that cannot help them; a callout was drawn for a reading with no anomaly, or for odd
// fields (no retries, a memory total of 0, a figure given as a string).
test('v2 Performance: an AI provider callout says the machine is not the cause and has no Machine tuning button', async () => {
  const codex = { sessions: 1, ttftSec: 12, outputTokPerSec: 9, retries: { 429: 0, 529: 3 } };
  const odd = { cpu: { user: '95', sys: 1, iowait: null }, ramGB: { used: 30, total: 0 }, disk: {}, ai: { claude: { sessions: 1, ttftSec: 1, retries: null } },
    pipeline: { ...PERF('1h').pipeline, hookMs: '900' } };
  const w = page({ 'perf?range=5m': reply(PERF('5m', { ai: { ...PERF('5m').ai, codex } })), 'perf?range=1h': reply(PERF('1h', odd)) });
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['api', 'fine'], 'retries and a slow first token are the AI provider\'s, not the machine\'s');
  assert.equal(callouts(w)[0].querySelector('.why-label').textContent, 'AI provider: not this machine');
  // Bug: the retries count tries (two retries of one request are 2), but the callout said "retried 2 requests".
  assert.deepEqual(said(callouts(w)[0]), ['Claude retried 2 times (429: 2, 529: 0): the AI provider limited the rate or was overloaded.',
    'Codex retried 3 times (429: 0, 529: 3): the AI provider limited the rate or was overloaded.', 'Codex waited 12 s for the first token: the AI provider is slow.',
    'Machine tuning does not change this.']);
  assert.equal(callouts(w)[0].querySelector('button'), null, 'Machine tuning cannot help the AI provider');
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['fine'], 'no bottleneck callout for a reading with no anomaly, or with odd fields');
});

// Bugs it catches: a reading with no bottleneck had no Open Machine tuning, which the mockup keeps in a healthy
// callout; a /tmp (tmpfs) 40% full or more was no bottleneck when the other readings were normal.
test('v2 Performance: a healthy reading keeps Open Machine tuning, and a /tmp 40% full is a bottleneck', async () => {
  const calm = { ai: { claude: { sessions: 1, ttftSec: 1, retries: { 429: 0, 529: 0 } } } };
  const w = page({ 'perf?range=5m': reply(PERF('5m', calm)), 'perf?range=1h': reply(PERF('1h', { ...calm, tmpfsGB: { used: 6.4, total: 16 } })) });
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['fine'], 'a /tmp 9% full is no bottleneck');
  assert.equal(callouts(w)[0].querySelector('.why-label').textContent, 'Host headroom looks clean');
  assert.deepEqual(said(callouts(w)[0]), ['CPU, I/O wait, memory, /tmp, disk and hook times are under their limits.']);
  const go = callouts(w)[0].querySelector('button');
  assert.equal(go && go.textContent, 'Open Machine tuning');
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['host']);
  assert.deepEqual(said(callouts(w)[0]), ['/tmp is 40% full (6.4 / 16 GB).']);
  await click(callouts(w)[0].querySelector('button'));
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'tuning', 'the button opens Machine tuning');
  assert.equal(tab(w, 'Health', 'Machine tuning').getAttribute('aria-selected'), 'true', 'the ribbon marks Machine tuning selected');
  assert.ok(el(w).querySelector('.tuning'), 'Machine tuning shows its view');
});

// Bug it catches: with no bottleneck, the callout said CPU, memory, /tmp, disk and hook times were all under their
// limits, also when the reading had none of one (macOS reads no /tmp) or had no host reading at all.
// Bug it catches (E2): macOS reads CPU use but no I/O wait (portable.sh p_hostlook), and the callout counted CPU as
// read when either was there, so it never named the missing I/O wait reading.
test('v2 Performance: a healthy callout names a missing reading as not read, not as under its limit', async () => {
  const calm = { ai: { claude: { sessions: 1, ttftSec: 1, retries: { 429: 0, 529: 0 } } } };
  const none = { ...calm, cpu: {}, ramGB: null, tmpfsGB: undefined, disk: {}, pipeline: { ...PERF('1h').pipeline, hookMs: null } };
  const mac = { ...calm, cpu: { user: 30.5, sys: 4.5 }, tmpfsGB: undefined };
  const w = page({ 'perf?range=5m': reply(PERF('5m', mac)), 'perf?range=1h': reply(PERF('1h', none)) });
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['fine']);
  assert.deepEqual(said(callouts(w)[0]), ['CPU, memory, disk and hook times are under their limits.', 'No reading of I/O wait or /tmp.'], 'macOS: no I/O wait, no /tmp');
  await click(tab(w, 'Time range', '1 hour'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['unread'], 'no host reading does not look clean');
  assert.equal(callouts(w)[0].querySelector('.why-label').textContent, 'No host reading');
  assert.deepEqual(said(callouts(w)[0]), ['No reading of CPU, I/O wait, memory, /tmp, disk or hook times.']);
  assert.ok(callouts(w)[0].querySelector('button'), 'Open Machine tuning stays');
});

// Bugs: a local bottleneck had no way to Machine tuning; its button opened Machine tuning on the other machine than
// the one the callout read, or left Live reading the Performance view.
test('v2 Performance: a local bottleneck callout opens Machine tuning on the machine read', async () => {
  const slow = { target: 'local', localAvailable: true, cpu: { user: 85, sys: 6, iowait: 25 }, ramGB: { used: 30, total: 32 }, disk: { readMBps: 1, writeMBps: 1, freePct: 5 },
    ai: { claude: { sessions: 1, ttftSec: 1, retries: { 429: 0, 529: 0 } } }, pipeline: { ...PERF('5m').pipeline, hookMs: 800 } };
  const w = page({ 'perf?range=5m': reply(PERF('5m', { ...slow, target: 'host' })), 'perf?range=5m&target=local': reply(PERF('5m', slow)) });
  await click(tab(w, 'Health', 'Performance'));
  // Bug: the callout of the build machine's reading said "This machine", the switcher's name for the Board's own one.
  const label = () => callouts(w)[0].querySelector('.why-label').textContent;
  assert.equal(label(), 'The build machine is a bottleneck', 'Build machine picked, with the host file naming one');
  await click(tab(w, 'Machine', 'This machine'));
  assert.equal(label(), 'This machine is a bottleneck', 'This machine picked');
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['host'], 'no AI provider callout with no retry and a fast first token');
  assert.deepEqual(said(callouts(w)[0]), ['The CPU is 91% busy.', 'The CPU waits for the disk 25% of the time.', 'Memory is 93.8% full (30 / 32 GB).',
    'The disk has only 5% free.', 'The median hook takes 800 ms.']);
  const go = callouts(w)[0].querySelector('button');
  assert.equal(go.textContent, 'Open Machine tuning');
  const n = asks(w).length;
  await click(go);
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'tuning', 'the button opens Machine tuning');
  assert.equal(tab(w, 'Health', 'Machine tuning').getAttribute('aria-selected'), 'true', 'the ribbon marks Machine tuning selected');
  // Bug: the redraw removed the focused button and the keyboard focus fell to the page body.
  assert.equal(w.document.activeElement, tab(w, 'Health', 'Machine tuning'), 'Machine tuning has the focus after the callout opens it');
  assert.deepEqual(w.tuningAsks, ['tuning?target=local'], 'Machine tuning reads the machine the callout read');
  await due(w);
  assert.equal(asks(w).length, n, 'Live stops when Machine tuning opens');
});

// Bug: a reading with both an AI provider retry and a full disk showed one callout only (the host check made an
// else-if of the AI provider one), so a disk warning was hidden while the AI provider retried.
test('v2 Performance: one reading with an AI provider retry and a full disk shows both callouts', async () => {
  const both = { disk: { readMBps: 1, writeMBps: 1, freePct: 5 }, ai: { claude: { sessions: 1, ttftSec: 1, retries: { 429: 2, 529: 0 } } } };
  const w = page({ 'perf?range=5m': reply(PERF('5m', both)) });
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(callouts(w).map((b) => b.dataset.kind), ['api', 'host'], 'both the AI provider and the host callout');
  assert.deepEqual(said(callouts(w)[1]), ['The disk has only 5% free.']);
});

// jsdom draws no layout or theme, so only the stylesheet can show that the new parts take each colour from the theme:
// each colour that draws them (a line's stroke, a point's fill, a segment's background) is in their rule, and is a
// theme variable that the light and the dark theme both set. Bug: a rule that lost its stroke or fill drew nothing.
test('v2 Performance: the bar, charts, marks and table take their colours from variables both themes set', () => {
  const block = (sel) => css.slice(css.indexOf(`${sel} {`)).split('}')[0];
  const light = block(':root'), dark = block(':root[data-theme="dark"]');
  const need = { '.perf-chart': ['--perf'], '.perf-chart[data-lens="ai"]': ['--perf'], '.perf-chart[data-lens="pipe"]': ['--perf'],
    '.chart-svg .perf-line': ['stroke'], '.chart-svg .perf-pt': ['fill', 'stroke'], '.chart-svg .perf-tuning': ['stroke'], '.legend .swatch.dash-tuning': ['border-top-color'],
    ...Object.fromEntries([1, 2, 3, 4, 5].map((i) => [`.fill-s${i}`, ['background']])) };
  for (const [sel, props] of Object.entries(need)) {
    const rule = cssRule(sel);
    props.forEach((k) => {
      const name = /^var\((--[\w-]+)\)$/.exec(rule[k] || '');
      assert.ok(name, `${sel} ${k}: '${rule[k]}' is a theme variable`);
      if (name[1] !== '--perf') assert.ok(light.includes(`${name[1]}:`) && dark.includes(`${name[1]}:`), `${sel} ${k}: ${name[1]} is set in both themes`);
    });
  }
});

// A stylesheet test: jsdom lays nothing out, so the width is set by the CSS the page gets (cssAt) and the computed grid
// is read. Bug it catches: the charts' grid was auto-fit at 240 px a column (class three), so a desktop window showed
// four or more charts across, not the mockup's two columns.
test('v2 Performance: the eight charts are two columns on a desktop window and one on a phone', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m')) });
  await click(tab(w, 'Health', 'Performance'));
  const grid = el(w).querySelector('.perf-charts'), st = w.document.createElement('style');
  w.document.head.append(st);
  const columns = (at) => { st.textContent = cssAt(at); return w.getComputedStyle(grid).gridTemplateColumns; };
  assert.equal(columns(1280), 'repeat(2, minmax(0px, 1fr))', '1280 px window');
  assert.equal(columns(390), 'minmax(0px, 1fr)', '390 px window');
});
