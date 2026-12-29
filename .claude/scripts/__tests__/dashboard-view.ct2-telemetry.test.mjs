// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, deliver, frames, full, iso, next, panel, settle, STORE, T0 } from './dashboard-view.helpers.mjs';
import { live, telemetryPage, v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const reply = (data) => ({ ok: true, json: async () => data });

test('switching from Health to Performance moves dispatch figures without leaving a badge or duplicating the account', () => {
  const w = telemetryPage('health'), d = full(), h = d.panels.health.data;
  d.panels.machine.data.projects[0].guard = 95;
  h.records[0].dispatch = { start: 65, startP95: 847, push: 77, pushP95: 130 };
  h.limits.push({ ...h.limits[0], repo: 'second', uses: ['review'] });
  deliver(w, d);
  const p = panel(w, 'health').querySelector('.panel-body');
  assert.equal(p.dataset.faults, '0');
  assert.doesNotMatch(w.document.querySelector('#sub-health').textContent, /\d/);
  assert.doesNotMatch(p.textContent, /start wait|push wait/);
  const meters = p.querySelectorAll('.billing-pace .checks:has(.guard-tick)');
  assert.equal(meters.length, 1);
  assert.match(meters[0].textContent, /sample: build and fix.*second: reviews/);
  w.document.querySelector('#sub-perf').click();
  assert.match(p.querySelector('.perf-waits').textContent, /1 min 5 s.*14 min 7 s.*1 min 17 s.*2 min 10 s/);
  assert.equal(p.querySelector('.perf-waits .chip-warn'), null);
  w.document.querySelector('#sub-health').click();
  assert.equal(p.dataset.faults, '0');
});

test('a failed refresh of a fresh login cannot add a Health warning or hide a stale sibling login', () => {
  const w = telemetryPage('health'), d = full(), h = d.panels.health.data;
  const login = { machine: h.host.name, name: 'main', email: h.limits[0].email, usedPct: 40, error: 'rate limited (429)' };
  h.accounts = { list: [{ ...login, readAt: iso(T0 - 6 * 60000) }] };
  deliver(w, d);
  const p = panel(w, 'health');
  assert.doesNotMatch(w.document.querySelector('#sub-health').textContent, /\d/);
  assert.doesNotMatch(p.textContent, /Login error|main: Not read|rate limited/);
  const updated = structuredClone(d);
  updated.panels.health.data.accounts.list.push({ ...login, name: 'other', readAt: iso(T0 - 16 * 60000) });
  next(w, updated);
  assert.match(p.textContent, /other: Not read/);
  assert.doesNotMatch(p.textContent, /main: Not read/);
});

test('the shared Health panel does not keep the previous Telemetry heading when switching views', () => {
  const w = v2({ query: '?tab=overview&view=health' });
  deliver(w, full());
  const heading = () => panel(w, 'health').querySelector('.panel-title').textContent;
  assert.equal(heading(), 'Health Status');
  w.document.querySelector('#sub-tuning').click();
  assert.equal(heading(), 'Machine Tuning');
  w.document.querySelector('#sub-health').click();
  assert.equal(heading(), 'Health Status');
});

test('Projects opens the all-projects limits instead of one project’s rules', () => {
  const w = telemetryPage('projects', { list: ['machine'] });
  deliver(w, full());
  const p = panel(w, 'machine');
  assert.equal(p.querySelector('.panel-title').textContent, 'Projects & Foremen');
  p.querySelector('[data-act="open-limits"]').click();
  assert.equal(w.location.search, '?tab=rules&view=projects');
});

test('Metrics opens seven days first and a missing guard count never prints undefined', () => {
  const w = telemetryPage('metrics'), d = full(), r = d.panels.metrics.data.records[0];
  r.rates = { d7: {}, h24: {} };
  r.guardWindows = [{ resetsAt: iso(T0), holds: 0 }];
  deliver(w, d);
  const p = panel(w, 'metrics');
  assert.equal(p.querySelector('.metrics-period button').dataset.period, 'd7');
  assert.equal(p.querySelector('.metrics-scroll tbody td:nth-last-child(3)').textContent, '0');
  assert.equal(p.querySelector('.metrics-scroll tbody td:last-child').textContent, '—');
});

test('All numbers reports the real row count and the older slots chart respects a 24-hour clock', () => {
  const w = telemetryPage('metrics', { store: { [STORE]: JSON.stringify({ time: '24-hour' }) } });
  deliver(w, full());
  const p = panel(w, 'metrics'), rows = p.querySelectorAll('.metrics-all tbody tr');
  assert.equal(rows.length, 17);
  assert.ok(p.querySelector('.metrics-all summary').textContent.includes(`${rows.length} metrics`));
  assert.match(p.querySelector('[data-chart="slots"] svg').textContent, /00:00/);
});

test('Health keeps a quiet account reset visible and copies only the closed card stop command', async () => {
  const d = full(), w = telemetryPage('health'), copied = [];
  d.panels.health.data.accounts = { list: [{ name: 'Build', usedPct: 10, readAt: iso(T0), resetsAt: iso(T0 + 3600000) }] };
  w.workReply = reply({ groups: [{ project: 'sample', issue: 7, closed: true, stop: 'kill -TERM 42' }], other: [{ pid: 43 }] });
  w.navigator.clipboard = { writeText: async (s) => copied.push(s) };
  deliver(w, d);
  const p = panel(w, 'health');
  assert.match(p.querySelector('[data-key="pace"]').textContent, /Resets at .*\d+:\d\d/);
  const work = p.querySelector('.work-now');
  p.querySelector('.health-actions button:last-child').click();
  assert.ok(work.open);
  work.dispatchEvent(new w.Event('toggle'));
  await settle();
  assert.match(p.querySelector('.work-other').textContent, /No card owns.*43/);
  p.querySelector('.work-stop button').click();
  await settle();
  assert.deepEqual(copied, ['kill -TERM 42']);
});

test('Cost keeps unpriced steps beside landings and first-review GO beside spend', () => {
  const d = full(), w = telemetryPage('cost');
  Object.assign(d.panels.cost.data.cards, { firstGoCount: 2, firstGoOf: 3, unpricedSteps: 1, perLandedLeftOut: 1,
    unpriced: [{ repo: 'sample', issue: 7, card: 'c5-7', step: 'build', time: iso(T0) }] });
  deliver(w, d);
  const p = panel(w, 'cost');
  assert.match(p.querySelector('.figures [data-figure="firstGo"]').textContent, /67%/);
  assert.match(p.querySelector('.cost-summary').textContent, /Landed in the last 7 days.*Unpriced steps.*build/);
  assert.match(p.textContent, /Every session on board-01 today: \$12\.50/);
  // The tile made an omitted step sound like an omitted card.
  assert.match(p.querySelector('[data-figure="per"]').textContent, /4 landed · 1 unpriced step left out/);
  // Losing the card reading also dropped the list-price note for the remaining session dollars.
  Object.assign(d.panels.cost.data, { cards: null, cardsError: 'No card reading' });
  next(w, d);
  assert.match(p.textContent, /Limit week: \$80\.00.*Dollars at list prices/);
});

test('Performance swaps all six figures, chart titles, wall time and consumers without mixing hosts', async () => {
  const w = telemetryPage('perf', { list: ['health'] });
  const reading = (target, n) => reply({
    target, range: '5m', localAvailable: true, time: iso(T0),
    cpu: { user: n }, ramGB: { used: n }, disk: { readMBps: n },
    ai: { claude: { outputTokPerSec: n, ttftSec: n, cacheHitPct: n } },
    pipeline: { hookMs: n, slotWaitSec: n, wallSec: { tests: n } },
    trend: { points: [{ t: T0 / 1000, usr: n, ram: n, rd: n }] }, series: { points: [] },
    top: { groups: [{ issue: n, closed: true }] },
  });
  w.perfReplies = { 'perf?range=5m': reading('host', 17), 'perf?range=5m&target=local': reading('local', 42) };
  deliver(w, full());
  const p = panel(w, 'health');
  for (const n of [17, 42]) {
    if (n === 42) p.querySelector('[data-tab="local"]').click();
    await settle();
    const tiles = p.querySelectorAll('.perf-tile .num'), titles = p.querySelectorAll('.perf-chart circle title');
    assert.equal(tiles.length, 6);
    assert.equal(titles.length, 8);
    // The header can retain the other host's high even when the main figure changes.
    assert.equal(p.querySelector('[data-tile="cpu"] .ct-mono').textContent, `hi ${n}%`);
    for (const node of [...tiles, ...titles]) assert.ok(node.textContent.includes(String(n)), node.textContent);
    assert.ok(p.querySelector('.perf-wall .group-title').textContent.includes(`Total: ${n}`));
    assert.ok(p.querySelector('.perf-top').textContent.includes(`#${n}, closed: left over`));
  }
});

test('Machine Tuning keeps the copy count in the host bar and excludes unchecked items on each host', async () => {
  const w = telemetryPage('tuning', { list: ['health'] });
  const reading = (title) => reply({ command: 'conveyor.sh tuning', localAvailable: true,
    items: [{ id: 'cache', title, defaultChecked: true, found: 'cold', benefit: 'less work', risk: 'space' }],
    fine: [{ title, metric: '4 GB' }] });
  w.tuningReplies = { tuning: reading('Linux'), 'tuning?target=local': reading('macOS') };
  deliver(w, full());
  const p = panel(w, 'health');
  for (const title of ['Linux', 'macOS']) {
    if (title === 'macOS') p.querySelector('[data-tab="local"]').click();
    await settle();
    assert.equal(p.querySelector('.tuning-fine').textContent, `${title}: 4 GB`);
    assert.match(p.querySelector('.tuning-head .output-copy').textContent, /1 selected/);
    p.querySelector('.tuning-title input').click();
    assert.ok(p.querySelector('.tuning-head .output-copy').disabled);
    const lines = Array.from(p.querySelectorAll('.tuning-preview .text-row'), (line) => line.textContent);
    const excluded = lines.findIndex((line) => line.startsWith('Do not apply'));
    assert.ok(excluded > 0);
    assert.equal(lines[excluded + 1], `- ${title} (cache)`);
  }
});

test('Metrics keeps the deep tables on period changes and uses the chosen clock on both hourly charts', () => {
  const d = full(), rec = d.panels.metrics.data.records[0];
  rec.rates = { d7: { hours: 168, buckets: [{ start: '2026-01-01T00:00:00Z' }] },
    h24: { hours: 24 }, heat: [{ day: '2026-01-01', hour: 18, landed: 2 }] };
  rec.guardWindows = [{ resetsAt: iso(T0) }];
  rec.reviewerRates = [];
  const w = telemetryPage('metrics', { store: { [STORE]: JSON.stringify({ timezone: 'Europe/Paris', time: '12-hour' }) } });
  deliver(w, d);
  const p = panel(w, 'metrics');
  for (const period of ['d7', 'h24']) {
    if (period === 'h24') p.querySelector('[data-period="h24"]').click();
    assert.equal(p.querySelectorAll('.metric-tiles > .figure').length, 6);
    assert.equal(p.querySelectorAll('.forecast .figure').length, 4);
    for (const key of ['previous', 'models', 'projects', 'after', 'quality', 'heat', 'projection', 'costly']) {
      assert.ok(p.querySelector(`[data-chart="${key}"]`), key);
    }
    const charts = p.querySelectorAll('[data-chart="heat"] svg');
    assert.equal(charts.length, 2);
    for (const chart of charts) assert.match(chart.textContent, /7:00 PM/);
    assert.ok(p.querySelector('.metrics-all tbody'));
    assert.ok(p.querySelector('.metrics-reviewers'));
    assert.ok(p.querySelector('.card-detail'));
    assert.match(p.textContent, /Five-hour guard windows/);
  }
});

// Bug it catches (self-heals h5191a3a555ff): Health read the weekly guard from partData('machine') without listing
// 'machine' in reads, so a machine SSE panel event updating the weekly guard from 95% to 90% left the 7-day bar mark
// stuck at 95% until health changed.
test('Health redraws the weekly guard mark when a machine panel event changes the guard', () => {
  const d = full();
  d.panels.machine.data.projects[0].guard = 95;
  d.panels.health.data.records[0].guard = { at: 80, window: 'five_hour', fiveHourAt: 80 };
  const w = live({ query: '?tab=overview&view=health' }, d);
  frames(w);
  const ticks = () => Array.from(panel(w, 'health').querySelectorAll('.billing-pace .guard-tick'), (el) => el.style.left);
  assert.deepEqual(ticks(), ['95%']);
  const nextMachine = structuredClone(d.panels.machine);
  nextMachine.data.projects[0].guard = 90;
  w.sources[0].emit('panel', { id: 'machine', part: nextMachine, updatedAt: d.updatedAt });
  frames(w);
  assert.deepEqual(ticks(), ['90%']);
});
