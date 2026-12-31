// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, cssAt, deliver, frames, full, iso, next, panel, read, settle, STORE, T0 } from './dashboard-view.helpers.mjs';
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

// Bug it catches (#4510): the same Claude account signed in on both machines showed two cards titled by login name,
// two accounts hid which email each card belonged to, and a failed login on one machine lost that machine's name.
test('Health merges one Claude email across machines, labels two emails, and names an expired machine', () => {
  const w = telemetryPage('health'), d = full(), h = d.panels.health.data;
  w.DASH_APP.update.setMe({ role: 'admin' });
  const email = h.limits[0].email;
  h.accounts = { list: [
    { machine: null, name: 'default', email, usedPct: 68, readAt: iso(T0 - 60000), resetsAt: iso(T0 + 3600000), cards: false, usedFor: ["this machine's Foreman"] },
    { machine: h.host.name, name: 'default', email, usedPct: 68, readAt: iso(T0 - 120000), resetsAt: iso(T0 + 3600000), cards: true, usedFor: ['cards of sample: build and fix'] },
  ] };
  h.limits = [];
  deliver(w, d);
  const p = panel(w, 'health'), paceCards = () => p.querySelectorAll('.billing-pace .checks');
  assert.equal(paceCards().length, 2, 'one merged Claude card plus Codex limit');
  assert.equal(paceCards()[0].querySelector('dt').textContent, 'Claude limit');
  assert.equal(paceCards()[0].querySelectorAll('.guard-meter').length, 1);
  assert.match(paceCards()[0].textContent, /Active/);
  assert.match(paceCards()[0].textContent, /this machine's Foreman.*cards of sample: build and fix/);
  assert.equal(paceCards()[1].querySelector('dt').textContent, 'Codex limit');

  const two = structuredClone(d);
  two.panels.health.data.accounts.list[1].email = 'other@example.com';
  next(w, two);
  const titles = Array.from(paceCards(), (c) => c.querySelector('dt').textContent);
  assert.deepEqual(titles, [`Claude limit (${email})`, 'Claude limit (other@example.com)', 'Codex limit']);

  const expired = structuredClone(d);
  expired.panels.health.data.accounts.list[1] = { machine: h.host.name, name: 'default', email, usedPct: 68, readAt: iso(T0 - 5 * 60000), error: 'HTTP 401 Unauthorized', cards: true, usedFor: ['cards of sample: build and fix'] };
  next(w, expired);
  const cards = p.querySelectorAll('.checks[data-key="dt:Claude limit"]');
  assert.equal(cards.length, 1, 'expired login stays on the single merged Claude card');
  assert.match(cards[0].textContent, new RegExp(`default on ${h.host.name}: Not read`));
  assert.match(cards[0].textContent, new RegExp(`sign in again on ${h.host.name}`));
});

// Bug it catches (#4510 E8): Health Status ordered Codex and Antigravity ahead of Claude, and missed Codex 5h/reset and Antigravity.
test('Health Status and Machine Pulse show Claude, Codex and Antigravity in order with matching rounded percents', () => {
  const w = telemetryPage('health'), d = full(), h = d.panels.health.data;
  d.panels.machine.data.projects[0].guard = 90;
  h.limits = [{ repo: 'sample', account: null, uses: ['build'], pct: 68, readAt: iso(T0 - 60000), email: 'noreply-a@example.com' }];
  h.limit.codex = { usedPct: 34, readAt: iso(T0 - 60000), resetsAt: iso(T0 + 86400000), fiveHour: { usedPct: 12, end: iso(T0 + 3600000) } };
  h.limit.antigravity = { readAt: iso(T0 - 60000), error: null, groups: [
    { name: 'Gemini Models', usedPct: 4.55, resetsAt: iso(T0 + 86400000), fiveHour: { usedPct: 6.08, end: iso(T0 + 3600000) } },
  ] };
  deliver(w, d);
  const p = panel(w, 'health'), pace = Array.from(p.querySelectorAll('.billing-pace .checks'), (c) => c.textContent);
  assert.equal(pace.length, 3);
  assert.match(pace[0], /^Claude limit.*7d: 68%/);
  assert.match(pace[1], /^Codex limit.*34% used.*7d: 34%.*5h: 12%.*Resets at/);
  assert.match(pace[2], /^Antigravity limit.*5% used.*Gemini Models.*7d: 5%.*5h: 6%.*Resets at/);
  w.document.querySelector('#pill-pulse').click();
  const pulse = w.document.querySelector('#pulse-more');
  assert.match(pulse.textContent, /Claude weekly limit used68% \/ guard 90%/);
  assert.match(pulse.textContent, /Codex weekly limit used34%/);
  assert.match(pulse.textContent, /Antigravity weekly limit used5%/);
  assert.equal(pulse.querySelectorAll('.ct-meter-mark').length, 1, 'guard mark stays on Claude only');
});

// Bug it catches (#4510 E6, E7): failed Antigravity refreshes hid the error and delayed Old reading, and 89.6% rounded to 90%
// turned the Claude guard red before Conveyor reached 90%.
test('failed Antigravity refreshes show Old reading and error immediately, and 89.6% stays below a 90% guard', () => {
  const w = v2({ query: '?tab=overview&view=active' }), d = full(), h = d.panels.health.data;
  d.panels.machine.data.projects[0].guard = 90;
  h.limits = [{ repo: 'sample', account: null, uses: ['build'], pct: 89.6, readAt: iso(T0 - 60000), email: 'noreply-a@example.com' }];
  h.limit.antigravity = { readAt: iso(T0 - 5 * 60000), error: 'timeout', groups: [
    { name: 'Gemini Models', usedPct: 4.55, resetsAt: iso(T0 + 86400000), fiveHour: null },
  ] };
  deliver(w, d);
  const agCtl = panel(w, 'board-loop').querySelector('[data-figure="limit-antigravity"]');
  assert.ok(agCtl);
  const agAge = agCtl.querySelector('.board-from');
  assert.ok(agAge && !agAge.hidden, 'control panel shows Old reading immediately on failed refresh');
  assert.match(agAge.textContent, /Old reading.*5 min ago.*timeout/);
  const clCtl = panel(w, 'board-loop').querySelector('[data-figure="limit"]');
  assert.equal(clCtl.querySelector('.board-value').textContent, '90%');
  assert.ok(!clCtl.querySelector('.board-meter').classList.contains('over'), '89.6% is below 90% guard');

  w.document.querySelector('#pill-pulse').click();
  const pulse = w.document.querySelector('#pulse-more');
  assert.match(pulse.textContent, /Old reading5 min ago.*Statustimeout/);
  assert.equal(pulse.querySelector('.ct-meter.bad'), null, 'Machine Pulse keeps 89.6% below 90% guard');

  const agTile = panel(w, 'belt').querySelector('.belt-usage[data-cli="antigravity"]');
  assert.match(agTile.querySelector('.belt-usage-head').textContent, /Old reading.*5 min ago/);
  assert.match(agTile.textContent, /timeout/);

  w.document.querySelector('#nav-telemetry').click();
  w.document.querySelector('#sub-health').click();
  const agCard = Array.from(panel(w, 'health').querySelectorAll('.checks')).find((c) => /Antigravity limit/.test(c.textContent));
  assert.match(agCard.textContent, /Old reading/);
  assert.match(agCard.textContent, /ago/);
  assert.match(agCard.textContent, /timeout/);

  // Bug it catches (#4510 E15): at 100% (status tone 'bad'), On the Belt dropped Old reading and reading age on timeout.
  const atLimit = structuredClone(d);
  atLimit.panels.health.data.limit.antigravity.groups[0].usedPct = 100;
  next(w, atLimit);
  w.document.querySelector('#nav-live').click();
  const fullHead = panel(w, 'belt').querySelector('.belt-usage[data-cli="antigravity"] .belt-usage-head').textContent;
  assert.match(fullHead, /Limit reached/);
  assert.match(fullHead, /Old reading.*5 min ago/);
});

// Bug it catches (#4510 E7): Health Status hid an Antigravity five-hour reading when the weekly window expired.
test('Health Status shows Antigravity five-hour usage when the weekly window has expired', () => {
  const w = telemetryPage('health'), d = full();
  d.panels.health.data.limit.antigravity = { readAt: iso(T0 - 60000), error: null, groups: [
    { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: { usedPct: 60, end: iso(T0 + 3600000) } },
  ] };
  deliver(w, d);
  const agCard = Array.from(panel(w, 'health').querySelectorAll('.checks')).find((c) => /Antigravity limit/.test(c.textContent));
  assert.ok(agCard);
  assert.match(agCard.textContent, /60% \(5h\)/);
  assert.match(agCard.textContent, /5h: 60%/);
  assert.doesNotMatch(agCard.textContent, /Not read/);
  // Bug it catches (#4510 E4): Pause and stop and Machine Pulse showed Not read when only Antigravity 5h was available.
  const ov = v2({ query: '?tab=overview&view=active' });
  deliver(ov, d);
  const agCtl = panel(ov, 'board-loop').querySelector('[data-figure="limit-antigravity"]');
  assert.match(agCtl.textContent, /60% \(5h\)/);
  assert.doesNotMatch(agCtl.textContent, /not read/i);
  ov.document.querySelector('#pill-pulse').click();
  assert.match(ov.document.querySelector('#pulse-more').textContent, /60% \(5h\)/);
  assert.doesNotMatch(ov.document.querySelector('#pulse-more').textContent, /Not read/);
});

// Bug it catches (#4510 E8): Pause and stop dropped stale-held and backoff messages on dated Claude meter rows.
test('Pause and stop preserves paused at the limit and waiting to read again on dated Claude readings', () => {
  for (const [state, phrase] of [['stale-held', /paused at the limit/], ['backoff', /waiting to read again/]]) {
    const w = v2({ query: '?tab=overview&view=active' }), d = full();
    d.panels.board.data.limit = { pct: 68, readAt: iso(T0 - 20 * 60000), state };
    d.panels.health.data.limits = [{ repo: 'sample', account: null, uses: ['build'], pct: 68, readAt: iso(T0 - 20 * 60000) }];
    deliver(w, d);
    const clCtl = panel(w, 'board-loop').querySelector('[data-figure="limit"]');
    assert.match(clCtl.textContent, phrase);
  }
});

// Bug it catches (#4510 E11): board-loop and health did not declare reads for the parts their quota views read,
// so live health/machine updates left displayed percentages stale.
test('control panel and Health redraw live when health or machine updates', () => {
  const w = v2({ query: '?tab=overview&view=active', feed: true }), d = full();
  d.panels.health.data.limit.codex = { usedPct: 34, readAt: iso(T0 - 60000), resetsAt: iso(T0 + 86400000) };
  w.sources[0].emit('snapshot', d);
  const cxBefore = panel(w, 'board-loop').querySelector('[data-figure="limit-codex"] .board-value').textContent;
  assert.equal(cxBefore, '34%');
  const nextHealth = structuredClone(d.panels.health);
  nextHealth.data.limit.codex.usedPct = 40;
  w.sources[0].emit('panel', { id: 'health', rev: 2, part: nextHealth });
  assert.equal(panel(w, 'board-loop').querySelector('[data-figure="limit-codex"] .board-value').textContent, '40%');

  w.document.querySelector('#nav-telemetry').click();
  w.document.querySelector('#sub-health').click();
  const hasAg = () => Array.from(panel(w, 'health').querySelectorAll('.checks')).some((c) => /Antigravity limit/.test(c.textContent));
  assert.equal(hasAg(), false);
  const nextMachine = structuredClone(d.panels.machine);
  nextMachine.data.projects.push({ repo: 'other', state: 'running', loop: true, mode: 'run', models: { reviewer: { cli: 'antigravity', model: 'gemini-4-helium' } } });
  w.sources[0].emit('panel', { id: 'machine', rev: 2, part: nextMachine });
  assert.equal(hasAg(), true);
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

// Bug it catches (#4580): the Telemetry badge showed red for warning-only checks and said "faults", and failed to
// update aria-label when the fault/warning split changed at the same total count.
test('Telemetry badge is amber for warnings only, red with a fault, hidden with none, and updates spoken counts', () => {
  const w = telemetryPage('health'), d = full();
  deliver(w, d);
  const btn = w.document.querySelector('#nav-telemetry'), badge = btn.querySelector('.nav-badge');
  assert.equal(badge.hidden, true);
  // 0 faults, 2 warnings: low disk and an unpushed card.
  const warnOnly = structuredClone(d);
  warnOnly.panels.health.data.records[0].diskFreeKb = 1024;
  warnOnly.panels.health.data.records[0].unpushed = [{ card: 'c1', since: iso(T0 - 60000) }];
  next(w, warnOnly);
  assert.equal(badge.hidden, false);
  assert.equal(badge.textContent, '2');
  assert.ok(badge.classList.contains('warn'));
  assert.ok(!badge.classList.contains('bad'));
  assert.equal(btn.getAttribute('aria-label'), 'Telemetry: 2 Health warnings');
  // 1 fault, 1 warning: host unreachable and low disk.
  const mixed = structuredClone(d);
  mixed.panels.health.data.host.reachable = false;
  mixed.panels.health.data.records[0].diskFreeKb = 1024;
  next(w, mixed);
  assert.equal(badge.textContent, '2');
  assert.ok(badge.classList.contains('bad'));
  assert.ok(!badge.classList.contains('warn'));
  assert.equal(btn.getAttribute('aria-label'), 'Telemetry: 1 Health fault, 1 warning');
  // 2 faults, 0 warnings (same total and tone): aria-label still updates.
  const twoFaults = structuredClone(d);
  twoFaults.panels.health.data.host.reachable = false;
  twoFaults.panels.health.data.records[0].loop = false;
  twoFaults.panels.health.data.records[0].state = 'running';
  next(w, twoFaults);
  assert.equal(badge.textContent, '2');
  assert.ok(badge.classList.contains('bad'));
  assert.equal(btn.getAttribute('aria-label'), 'Telemetry: 2 Health faults');
  // Clear all warnings and faults.
  next(w, d);
  assert.equal(badge.hidden, true);
});

// Bug it catches (#4580): Health Status showed "Usage limit: Not read" when limits was an empty list (no Claude seats),
// and hid "Not read" when real panels.py output gave d.limits = [] with limitsUnread: true on a shown record.
test('Health Status hides Usage limit Not read for empty limits list and shows it for limitsUnread, null, missing or limitError', () => {
  const w = telemetryPage('health'), d = full();
  const usageRow = () => panel(w, 'health').querySelector('dt[data-check="Usage limit"]')?.closest('.checks') || null;
  const empty = structuredClone(d);
  empty.panels.health.data.limits = [];
  empty.panels.health.data.limitError = null;
  deliver(w, empty);
  assert.equal(usageRow(), null);
  // Real panels.py shape: d.limits is [] whenever records is not null, and a record with null/missing limits sets limitsUnread.
  const unreadRec = structuredClone(d);
  unreadRec.panels.health.data.limits = [];
  unreadRec.panels.health.data.limitError = null;
  unreadRec.panels.health.data.records[0].limitsUnread = true;
  next(w, unreadRec);
  assert.match(usageRow().textContent, /Not read.*no reading/);
  // Null or missing d.limits still shows the row (for example when records is null).
  const unread = structuredClone(d);
  unread.panels.health.data.records = null;
  unread.panels.health.data.limits = null;
  unread.panels.health.data.limitError = null;
  next(w, unread);
  assert.match(usageRow().textContent, /Not read.*no reading/);
  const missing = structuredClone(d);
  missing.panels.health.data.records = null;
  delete missing.panels.health.data.limits;
  missing.panels.health.data.limitError = null;
  next(w, missing);
  assert.match(usageRow().textContent, /Not read.*no reading/);
  const err = structuredClone(d);
  err.panels.health.data.limits = [];
  err.panels.health.data.limitError = 'rate limited (429)';
  next(w, err);
  assert.match(usageRow().textContent, /Not read.*usage server asked for a pause/);
  // Multi-project: Show filtered to a project with limitsUnread: true shows "Not read" even when another project has a limit.
  const two = structuredClone(d);
  two.panels.machine.data.repos = ['sample', 'other'];
  two.panels.machine.data.projects.push({ ...two.panels.machine.data.projects[0], repo: 'other' });
  two.panels.health.data.records.push({ ...two.panels.health.data.records[0], repo: 'other', limitsUnread: true });
  two.panels.health.data.limitError = null;
  const wf = telemetryPage('health', { query: '?tab=overview&view=health&project=other' });
  deliver(wf, two);
  assert.match(panel(wf, 'health').querySelector('dt[data-check="Usage limit"]')?.closest('.checks')?.textContent || '', /Not read.*no reading/);
  const wOk = telemetryPage('health', { query: '?tab=overview&view=health&project=sample' });
  deliver(wOk, two);
  assert.equal(panel(wOk, 'health').querySelector('dt[data-check="Usage limit"]'), null);
});

// Bug it catches (#4693): on narrow screens .metrics-reviewers caption stayed display: table-caption while its table
// and tbody were display: block (shrinking to one letter wide), and .metrics-compare's last heading collapsed to
// "(MEDIAN)" width, stretching the head row above the visible headings.
test('Metrics Reviewers caption is block on narrow screens and panels, and side-by-side keeps its last heading wide', () => {
  const d = full(), rec = d.panels.metrics.data.records[0];
  rec.reviewerRates = [{ key: 'm1', model: 'm1', reviews: 2, findings: 1, accepted: 1, declined: 0, outside: 0, declinedPct: 0, byKind: {} }];
  d.panels.metrics.data.compare = {
    projects: [{ repo: 'sample', landed: 2, blocked: 0, firstGo: 1, usd: 1, perLandedUsd: 0.5, runHours: 1, cardsPerRunH: 2, usdPerRunH: 1, leadSec: 600 }],
    machine: { landed: 2, blocked: 0, firstGo: 1, usd: 1, perLandedUsd: 0.5, runHours: 1, cardsPerRunH: 2, usdPerRunH: 1, leadSec: 600 },
  };
  const w = telemetryPage('metrics');
  deliver(w, d);
  const p = panel(w, 'metrics');
  const revCaption = p.querySelector('.metrics-reviewers caption.group-title');
  const cmpTable = p.querySelector('.metrics-compare');
  const cmpLastTh = cmpTable.querySelector('thead th:last-child');
  assert.ok(revCaption && cmpLastTh);
  assert.ok(cmpTable.closest('.metrics-scroll'), '.metrics-compare stays inside .metrics-scroll');
  assert.equal(cmpLastTh.textContent, 'Issue opened to landed (median)');

  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [390, 676, 720]) {
    style.textContent = cssAt(width);
    assert.equal(w.getComputedStyle(revCaption).display, 'block', `Reviewers caption is block at ${width}px`);
    assert.equal(w.getComputedStyle(cmpLastTh).minWidth, '168px', `compare last heading keeps 14em min-width at ${width}px`);
    assert.equal(w.getComputedStyle(cmpTable.closest('.metrics-scroll')).overflowX, 'auto', `.metrics-scroll scrolls horizontally at ${width}px`);
  }
  style.textContent = cssAt(1280);
  assert.equal(w.getComputedStyle(revCaption).display, 'table-caption', 'Reviewers caption stays table-caption at 1280px');

  // jsdom ignores @container blocks when computing styles, so verify the container rule in ct-views.css directly.
  const viewsCss = read('ct-views.css').replace(/\/\*[\s\S]*?\*\//g, '');
  const idx = viewsCss.indexOf('@container panel-col (max-width: 700px)');
  assert.ok(idx >= 0, 'ct-views.css has @container panel-col (max-width: 700px)');
  const open = viewsCss.indexOf('{', idx);
  let depth = 1, end = open + 1;
  for (; depth > 0 && end < viewsCss.length; end++) { if (viewsCss[end] === '{') depth++; else if (viewsCss[end] === '}') depth--; }
  assert.match(viewsCss.slice(open + 1, end - 1), /\.metrics-reviewers\s+caption\.group-title\s*\{\s*display:\s*block;\s*\}/,
    'Reviewers caption is block at <=700px panel-col container');
});
