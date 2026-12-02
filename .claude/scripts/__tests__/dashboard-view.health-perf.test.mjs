// SPDX-License-Identifier: Apache-2.0
// The Health panel's Performance tab (parts/health-perf.js): GET perf?range=<range> drawn as six tiles with
// sparklines, read again every 2.5 s on Live (5m) only while the tab is open, the panel in view, the page visible and
// Pause off. Shared setup: dashboard-view.helpers.mjs (its timers run only when a case says so: later, tick).
import assert from 'node:assert/strict';
import { boot, panel, deliver, full, settle, cases, later, seen, tick } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const EVERY = 2500; // health-perf.js EVERY: the wait between two Live reads
const point = (t, usr, ram, rd) => ({ t, n: 1, usr, sys: 2, iow: 1, fork: 40, ram, ramT: 32, rd, wr: 1 });
// A reading as `conveyor.sh perf --range <range> --json` gives it through dashboard.sh --perf (lib/perf.sh).
const PERF = (range, more = {}) => ({ target: 'host', localAvailable: false, host: 'devbox', command: 'conveyor.sh perf', time: '2026-12-02T06:00:00Z', os: 'Linux', lookSec: 1,
  range, since: '2026-12-02T05:55:00Z', cpu: { user: 30.5, sys: 4.5, iowait: 2 }, forksPerSec: 120, ramGB: { used: 12.3, total: 32 }, swapGB: { used: 0, total: 8 },
  tmpfsGB: { used: 1.5, total: 16 }, disk: { readMBps: 3, writeMBps: 7, freePct: 41 },
  ai: { claude: { sessions: 3, ttftSec: 1.25, outputTokPerSec: 55.5, retries: { 429: 2, 529: 0 }, cacheHitPct: 91.2, peakContextTokens: 120000, autoCompactions: 1 } },
  pipeline: { activeCards: 2, cardCap: 4, testSlots: { active: 1, max: 3 }, slotWaitSec: 4, hookMs: 35.5 },
  trend: { stepSec: 60, points: [point(60, 10, 11, 2), point(120, 20, 12, 5), point(180, 15, 12.5, 4)], tuning: [] }, ...more });
const reply = (body) => ({ ok: true, status: 200, json: () => Promise.resolve(body) });
function page(replies) {
  const w = boot({ list: ['health'] });
  w.perfReplies = replies;
  deliver(w, full());
  return w;
}
const el = (w) => panel(w, 'health');
const tabs = (w, label) => Array.from(el(w).querySelectorAll(`.metrics-tabs[aria-label="${label}"] .metrics-tab`));
const tab = (w, label, said) => tabs(w, label).find((b) => b.textContent === said);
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

// Bugs: Health had no Performance tab, or put it out of order; the tab drew no range or Pause; a tile left out a
// reading, drew no sparkline, or showed a reading the reply does not have as a number.
test('Health Performance: Status | Performance | Machine tuning; ranges, Pause, and six tiles with sparklines', async () => {
  const w = page({ 'perf?range=5m': reply(PERF('5m', { tmpfsGB: undefined, disk: { readMBps: 3 } })) });
  assert.deepEqual(tabs(w, 'Health').map((b) => b.textContent), ['Status', 'Performance', 'Machine tuning']);
  assert.deepEqual(asks(w), [], 'nothing is read before the owner opens the tab');
  await click(tab(w, 'Health', 'Performance'));
  assert.deepEqual(asks(w), ['perf?range=5m'], 'opening the tab reads Live (5m) once');
  assert.deepEqual(tabs(w, 'Time range').map((b) => [b.textContent, b.getAttribute('aria-selected')]),
    [['Live (5m)', 'true'], ['1 hour', 'false'], ['24 hours', 'false'], ['7 days', 'false']]);
  assert.equal(pause(w).textContent, 'Pause');
  assert.deepEqual(Array.from(el(w).querySelectorAll('.perf-tile')).map((t) => [t.dataset.tile, t.querySelector('.figure-label').textContent]),
    [['cpu', 'CPU & forks/s'], ['mem', 'Memory & Swap'], ['disk', 'Disk I/O'], ['ai', 'AI Provider Speed'], ['cache', 'Cache & Context'], ['slots', 'Hooks & Test Slots']]);
  assert.ok(Array.from(el(w).querySelectorAll('.perf-tile')).every((t) => t.querySelector('svg.spark')), 'each tile has an inline SVG sparkline');
  assert.equal(tile(w, 'cpu').querySelector('.num').textContent, '35%');
  assert.deepEqual(lines(tile(w, 'cpu')), ['120 forks/s', '2% I/O wait']);
  assert.ok(tile(w, 'cpu').querySelector('svg.spark path.spark-line'), 'the CPU sparkline draws the trend points');
  assert.equal(tile(w, 'cpu').querySelector('svg.spark').getAttribute('aria-label'), 'CPU & forks/s: 12, 22, 17');
  assert.deepEqual(lines(tile(w, 'mem')), ['Swap 0 / 8 GB'], 'with no tmpfs /tmp the tile shows swap');
  assert.deepEqual(lines(tile(w, 'disk')), ['3 MB/s read, — write', '— free'], 'a disk reading the reply leaves out shows as —, with no unit');
  assert.equal(tile(w, 'ai').querySelector('.num').textContent, '55.5 tok/s');
  assert.deepEqual(lines(tile(w, 'ai')), ['Claude: 55.5 tok/s, TTFT 1.3 s, retries 429: 2, 529: 0']);
  assert.deepEqual(lines(tile(w, 'cache')), ['Claude: 91.2% hit, peak 120000 tokens, 1 compactions']);
  assert.deepEqual(lines(tile(w, 'slots')), ['median hook time', 'Test slots 1 / 3', 'Slot wait 4 s']);
  await due(w); // a second Live reading: the AI, cache and hook tiles draw the readings got, now two
  assert.equal(asks(w).length, 2);
  assert.deepEqual(Array.from(el(w).querySelectorAll('.perf-tile')).map((t) => [t.dataset.tile, Boolean(t.querySelector('svg.spark path.spark-line'))]),
    [['cpu', true], ['mem', true], ['disk', true], ['ai', true], ['cache', true], ['slots', true]], 'each tile draws a sparkline line, not an empty SVG');
});

// Bugs: Live read on after the owner left the tab, paused, or hid the page (a read already waiting ran all the same),
// or did not start again when they came back; Live waited 2.5 s after each reply, so with the 1 s host sample the
// reads were 3.5 s apart.
test('Health Performance: Live reads every 2.5 s only while the tab is open, the page visible and Pause off', async () => {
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
  assert.equal(asks(w).length, 3, 'leaving the tab stops the read that waited');
  await click(tab(w, 'Health', 'Performance'));
  await due(w);
  assert.equal(asks(w).length, 4, 'opening the tab again reads again');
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
test('Health Performance: a reply for a range no longer picked is dropped; the AI tiles lead with the CLI of the most sessions', async () => {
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
test('Health Performance: Live picked while paused waits for Resume; a hidden page reads no Live picked before', async () => {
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
// Live read on while the panel was off the page (another Board tab), or did not start again when it came back.
test('Health Performance: another range is read once; a reply that is no reading is said; the Board tab in view gates Live', async () => {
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
  w.document.getElementById('tab-tests').click();
  await due(w);
  assert.equal(asks(w).length, 3, 'a panel off the page does not read');
  w.document.getElementById('tab-overview').click();
  await settled();
  tick(w, 1000); // the panel's tick: Live starts again when the panel is back in view
  await due(w);
  assert.equal(asks(w).length, 4, 'the panel back in view reads again');
  // Bug: collapsed with motion on, the body stays shown while it fades, so the Live read already waiting ran.
  el(w).querySelector('.tool.collapse').click();
  assert.equal(el(w).dataset.collapsed, 'true');
  await due(w);
  assert.equal(asks(w).length, 4, 'a Live read that waits does nothing once the panel is collapsed');
  el(w).querySelector('.tool.collapse').click();
  await settled();
  tick(w, 1000);
  await due(w);
  assert.equal(asks(w).length, 5, 'the panel opened again reads Live again');});
