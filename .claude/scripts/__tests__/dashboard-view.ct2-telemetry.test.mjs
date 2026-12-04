// SPDX-License-Identifier: Apache-2.0
// Telemetry on Control Tower v2 (v2.html) in jsdom: the Health Status, Performance and Machine Tuning views each show
// their tab of the Health panel (panels/health.js, parts/health-tuning.js, parts/health-perf.js) with the view ribbon
// as the tab bar, and the Telemetry badge counts Health's failing checks (parts/ct-shell.js). The rule of which tab a
// view shows is tested with no page in dashboard-logic.ct2-shell.test.mjs. Shared setup: dashboard-view.helpers.mjs
// and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { deliver, full, panel, settle, later, cases, EMPTY } from './dashboard-view.helpers.mjs';
import { v2, $, live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const settled = async () => { for (let i = 0; i < 4; i += 1) await settle(); };
const reply = (body) => ({ ok: true, status: 200, json: () => Promise.resolve(body) });
// A reading as `conveyor.sh perf --range <range> --json` gives it (lib/perf.sh), with both CLIs and a busy CPU.
const PERF = (range, more = {}) => ({ target: 'host', localAvailable: true, host: 'devbox', command: 'conveyor.sh perf', time: '2026-12-02T06:00:00Z', os: 'Linux', lookSec: 1,
  range, since: '2026-12-02T05:55:00Z', cpu: { user: 90, sys: 5, iowait: 2 }, forksPerSec: 120, ramGB: { used: 12.3, total: 32 }, swapGB: { used: 0, total: 8 },
  tmpfsGB: { used: 1.5, total: 16 }, disk: { readMBps: 3, writeMBps: 7, freePct: 41 },
  ai: { claude: { sessions: 3, ttftSec: 1.25, outputTokPerSec: 55.5, retries: { 429: 0, 529: 0 }, cacheHitPct: 91.2, peakContextTokens: 120000, autoCompactions: 1 },
    codex: { sessions: 1, ttftSec: 2, outputTokPerSec: 40, retries: { 429: 0, 529: 0 }, cacheHitPct: 80, peakContextTokens: 90000, autoCompactions: 0 } },
  pipeline: { activeCards: 2, cardCap: 4, testSlots: { active: 1, max: 3 }, slotWaitSec: 4, hookMs: 35.5 },
  trend: { stepSec: 60, points: [], tuning: [] }, series: { stepSec: 60, points: [] }, top: { groups: [], other: [] }, ...more });
const TUNING = { target: 'local', localAvailable: true, host: 'devbox', os: 'macos', summary: '1 change can make this machine faster.', scannedMs: 900,
  command: 'bash conveyor/conveyor.sh tuning --json --target local', fine: [],
  items: [{ id: 'spotlight', group: 'macos', title: 'Spotlight indexes the worktrees', found: 'Found.', benefit: 'Benefit.', risk: 'Risk.', badges: [], defaultChecked: true, promptStep: 'Run `mdutil`.' }] };
// The page at Telemetry's view, with the server's answers to GET perf and GET tuning by address.
function page(view, data = full()) {
  const w = v2({ query: `?tab=overview&view=${view}` });
  w.perfReplies = { 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('1h')), 'perf?range=5m&target=local': reply(PERF('5m', { target: 'local' })) };
  w.tuningReplies = { 'tuning?target=local': reply(TUNING) };
  deliver(w, data);
  return w;
}
const el = (w) => panel(w, 'health');
const sub = async (w, k) => { $(w, `#sub-${k}`).click(); await settled(); };
const perfAsks = (w) => w.perfAsks || [];
// ms pass on the page's clock: only the timers set to run within ms run (later() runs each, whatever its time), so a
// read set further off stays queued.
function pass(w, ms) {
  w.clock += ms;
  const due = w.timeouts.filter((t) => t.ms <= ms);
  w.timeouts = w.timeouts.filter((t) => t.ms > ms);
  due.forEach((t) => t.fn());
}
// Health's data with the build host down: a failing check.
const down = () => { const d = full(); d.panels.health.data.host = { name: 'buildhost', reachable: false, error: 'ssh: connect to host buildhost port 22: Connection refused' }; return d; };
const tileLines = (w, key) => Array.from(el(w).querySelectorAll(`.perf-tile[data-tile="${key}"] .tile-sub`), (x) => x.textContent);
const healthBar = (w) => el(w).querySelector('.metrics-tabs[aria-label="Health"]');
const badge = (w) => { const b = $(w, '#nav-telemetry .nav-badge'); return b.hidden ? null : [b.textContent, b.classList.contains('bad') ? 'bad' : b.className]; };
// The checks Health shows as failing: each row of its list out of the "checks fine" fold with a fault or warning chip.
const failing = (w) => Array.from(el(w).querySelectorAll('.checks > dd'))
  .filter((dd) => !dd.closest('.checks-fine') && dd.querySelector(':scope > .chip-bad, :scope > .chip-warn')).length;

// Bugs it catches: each Telemetry view showed the Health panel on its own Status tab, so Performance and Machine Tuning
// showed the checks and not their views, under a second tab bar; Performance's live reads kept running after its view
// was left.
test('v2 Telemetry: Health Status, Performance and Machine Tuning each show their tab, and leaving Performance stops its reads', async () => {
  const w = page('health');
  assert.equal(healthBar(w), null, 'the view ribbon is the tab bar: the panel draws none of its own');
  assert.ok(el(w).querySelector('.checks-fine, .checks'), 'Health Status shows the checks');
  assert.equal(el(w).querySelector('.perf'), null);
  assert.deepEqual(perfAsks(w), [], 'nothing is read for a view not open');
  await sub(w, 'perf');
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'perf');
  assert.equal(el(w).querySelector('.checks'), null, 'Performance shows its view, not the checks');
  assert.deepEqual(perfAsks(w), ['perf?range=5m']);
  assert.deepEqual(tileLines(w, 'ai'), ['Claude: 55.5 tok/s, TTFT 1.3 s, retries 429: 0, 529: 0', 'Codex: 40 tok/s, TTFT 2 s, retries 429: 0, 529: 0'], 'a line for each CLI');
  assert.deepEqual(tileLines(w, 'mem'), ['/tmp 1.5 / 16 GB']);
  assert.equal(el(w).querySelector('.perf-pause').disabled, false, 'Pause works on Live');
  pass(w, 2499); await settled();
  assert.equal(perfAsks(w).length, 1, 'Live does not read again before 2.5 s');
  pass(w, 2500); await settled();
  assert.equal(perfAsks(w).length, 2, 'Live reads again 2.5 s after its last read while its view is open');
  await sub(w, 'tuning');
  assert.ok(el(w).querySelector('.tuning'), 'Machine Tuning shows its view');
  later(w); await settled();
  assert.equal(perfAsks(w).length, 2, 'no Live read after its view was left');
  await sub(w, 'health');
  assert.ok(el(w).querySelector('.checks-fine, .checks'));
  assert.equal(el(w).querySelector('.tuning'), null);
});

// Bugs it catches: Pause stayed a working button on a range read once (it pauses Live alone), a range read once kept
// reading as Live does, and the anomaly
// callout's Open Machine tuning set a tab the view then put back to Performance, or lost the machine read, so Machine
// Tuning read the build machine when the callout was of this machine.
test('v2 Telemetry: Pause is off on another range; the callout opens Machine Tuning on the machine read, with its summary, Copy and Preview prompt', async () => {
  const w = page('perf');
  el(w).querySelector('.metrics-tab[data-tab="1h"]').click(); await settled();
  assert.equal(el(w).querySelector('.perf-pause').disabled, true, 'Pause is Live\'s alone');
  const asked = perfAsks(w).length;
  assert.equal(perfAsks(w)[asked - 1], 'perf?range=1h', 'the range picked is read once');
  later(w); await settled();
  assert.equal(perfAsks(w).length, asked, 'no read again on a range other than Live');
  el(w).querySelector('.metrics-tab[data-tab="5m"]').click(); await settled();
  el(w).querySelector('.metrics-tabs[aria-label="Machine"] .metrics-tab[data-tab="local"]').click(); await settled();
  const callout = el(w).querySelector('.perf-callout[data-kind="host"]');
  assert.equal(callout.querySelector('.why-label').textContent, 'This machine is a bottleneck', 'anomalies show below the tiles');
  callout.querySelector('button').click(); await settled();
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'tuning');
  assert.equal(w.document.activeElement, $(w, '#sub-tuning'), 'the focus goes to the view picked');
  assert.deepEqual(w.tuningAsks, ['tuning?target=local'], 'the machine of the callout is read');
  assert.equal(el(w).querySelector('.tuning > p.row-meta').textContent, TUNING.summary);
  assert.equal(el(w).querySelector('.tuning-preview > summary').textContent, 'Preview prompt');
  assert.equal(el(w).querySelector('.tuning-preview').open, false, 'the prompt is folded');
  const copy = () => el(w).querySelector('.tuning .output-copy');
  assert.equal(copy().disabled, false);
  Array.from(el(w).querySelectorAll('.tuning-acts button')).find((b) => b.textContent === 'Clear').click(); await settled();
  assert.equal(copy().disabled, true, 'nothing to copy with no item checked');
});

// Bugs it catches: the Telemetry badge never showed (it counted a Health attention() that the panel does not have),
// and a count of Health's faults put in the Overview count or Needs you would ask the owner for what is no card of theirs.
test('v2 Telemetry: the badge is red with Health\'s failing checks, and Needs you and the page title do not count them', async () => {
  const fine = page('health');
  const needs = $(fine, '#pill-needs').textContent, title = fine.document.title;
  assert.equal(badge(fine), null, 'no badge with no check failing');
  const w = page('health', down());
  const n = failing(w);
  assert.ok(n >= 1, 'the unreachable host is a failing check');
  assert.deepEqual(badge(w), [String(n), 'bad']);
  assert.equal($(w, '#nav-telemetry').getAttribute('aria-label'), `Telemetry: ${n} Health ${n === 1 ? 'fault' : 'faults'}`);
  assert.equal($(w, '#sub-health .sub-count').textContent, String(n), 'Health Status\'s figure is the same count');
  assert.equal($(w, '#pill-needs').textContent, needs, 'Needs you counts no Health fault');
  assert.equal(w.document.title, title, 'nor does the page title');
});

// Bugs it catches: the badge counted Health only as app.js drew it, which is only on its tab and only open, so a Board
// opened on Tests showed no badge with the host down, and the count stayed as it was when the host went down or came
// back while Tests was open or Health was collapsed.
test('v2 Telemetry: the badge follows each snapshot while Health is on another tab or collapsed', async () => {
  const w = live({ query: '?tab=tests', reducedMotion: true }, down());
  await settled();
  assert.equal($(w, '#nav-tests').getAttribute('aria-current'), 'page', 'the Board is open on Tests');
  const first = badge(w);  // Health is not on the page with Tests: its count is checked on Telemetry, below
  assert.ok(first && Number(first[0]) >= 1 && first[1] === 'bad', `opened on Tests, the badge is red with the host down (got ${first})`);
  snap(w, full()); await settled();
  assert.equal(badge(w), null, 'the host came back while Tests is open');
  $(w, '#nav-telemetry').click(); await settled();
  el(w).querySelector('.tool.collapse').click(); await settled();
  assert.equal(el(w).querySelector('.panel-body').hidden, true, 'Health is collapsed');
  snap(w, down()); await settled();
  assert.deepEqual(badge(w), first, 'the host went down while Health is collapsed');
  assert.equal(first[0], String(failing(w)), 'the count is of Health\'s failing checks');
});

// Bug it catches: Performance and Machine Tuning were drawn only with a Health reading, so with none (no host set up,
// no record, no usage limit) neither view showed or read its own data.
test('v2 Telemetry: Performance and Machine Tuning show and read their data with no Health reading', async () => {
  const d = full();
  d.panels.health = { error: null, data: { ...EMPTY.health } };
  const w = page('perf', d);
  await settled();
  assert.ok(el(w).querySelector('.perf'), 'Performance shows its view');
  assert.deepEqual(perfAsks(w), ['perf?range=5m']);
  await sub(w, 'tuning');
  assert.ok(el(w).querySelector('.tuning'), 'Machine Tuning shows its view');
  assert.deepEqual(w.tuningAsks, ['tuning'], 'Machine Tuning reads the build machine');
  await sub(w, 'health');
  assert.ok(el(w).textContent.includes('No health reading yet'), 'Health Status says it has no reading');
});

// Bug it catches: the same with a Health part that could not be read: Performance showed Health's error, not its view.
test('v2 Telemetry: Performance shows and reads its data when Health could not be read', async () => {
  const d = full();
  d.panels.health = { error: 'the health reading failed', data: null };
  const w = page('perf', d);
  await settled();
  assert.ok(el(w).querySelector('.perf'), 'Performance shows its view');
  assert.deepEqual(perfAsks(w), ['perf?range=5m']);
  await sub(w, 'health');
  assert.ok(el(w).textContent.includes('The Board could not read Health'), 'Health Status says it could not read');
});
