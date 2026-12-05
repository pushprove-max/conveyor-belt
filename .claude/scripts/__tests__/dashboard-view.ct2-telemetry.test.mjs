// SPDX-License-Identifier: Apache-2.0
// Telemetry on Control Tower v2 (index.html) in jsdom: the Health Status, Performance and Machine Tuning views each show
// their tab of the Health panel (panels/health.js, parts/health-tuning.js, parts/health-perf.js) with the view ribbon
// as the tab bar, and the Telemetry badge counts Health's failing checks (parts/ct-shell.js). Metrics & Projections,
// Cost & Judge Replay and Projects & Foremen each show their panel open (panels/metrics.js, cost.js, machine.js), and
// the machine line names the all-projects daily dollar limit and its pause. Then Health Status's Flaky tests and Lint
// check rows, the Snapshot row, the Next steps of Dependency cycles, Usage limit, Weekly spend and Stuck cards, and Work
// now. Performance's own view is dashboard-view.ct2-telemetry-2.test.mjs's, Machine Tuning's is
// dashboard-view.ct2-telemetry-3.test.mjs's. The rule of which tab a
// view shows is tested with no page in dashboard-logic.ct2-shell.test.mjs. Shared setup: dashboard-view.helpers.mjs
// and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, panel, settle, later, advance, cases, EMPTY, CARD_METRICS, T0, iso, pending, tick, cssRule, tile, next, act, fail, clone, openEvery, TA, factText, P } from './dashboard-view.helpers.mjs';
import { v2, $, live, snap, dayLimited, flat } from './dashboard-view.ct2-helpers.mjs';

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
// The page at Telemetry's view (more: the rest of its address), with the server's answers to GET perf and GET tuning by address.
function page(view, data = full(), more = '') {
  const w = v2({ query: `?tab=overview&view=${view}${more}` });
  w.perfReplies = { 'perf?range=5m': reply(PERF('5m')), 'perf?range=1h': reply(PERF('1h')), 'perf?range=5m&target=local': reply(PERF('5m', { target: 'local' })) };
  w.tuningReplies = { 'tuning?target=local': reply(TUNING) };
  deliver(w, data);
  return w;
}
const el = (w) => panel(w, 'health');
const sub = async (w, k) => { $(w, `#sub-${k}`).click(); await settled(); };
const perfAsks = (w) => w.perfAsks || [];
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
  advance(w, 2499); await settled();
  assert.equal(perfAsks(w).length, 1, 'Live does not read again before 2.5 s');
  advance(w, 1); await settled();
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

// The page's read of alive.js answered as the Board's heartbeat writes it, with the live feed's last beat at `at` (ms).
// Defined in this file, as in dashboard-view.ct2-page-live.test.mjs: the bug check puts only the card's test files on
// main's code, where a new helper is missing.
const heard = (w, at) => {
  w.DASH_ALIVE = { at: iso(w.clock), view: null, snapshotAgeSec: 5, cycleStartedAt: null, lastCycleSec: null, stream: { heardAt: iso(at), host: 'buildhost' } };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
};
// Bug it catches: Health's Data row turns failing 90 s after the host's last beat only at Health's own tick, which
// app.js runs only on Health's tab, so with Tests open and the feed lost (no new snapshot, no new beat) the badge kept
// the count of before.
test('v2 Telemetry: the badge counts a Data row gone stale while Tests is open, with no new snapshot', async () => {
  const d = full();
  d.panels.health.data.stream = { live: true, heardAt: iso(Date.now()), since: null, error: null };
  const w = v2({ query: '?tab=tests', reducedMotion: true, feed: true });
  heard(w, w.clock);
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  snap(w, d); await settled();
  assert.equal($(w, '#nav-tests').getAttribute('aria-current'), 'page', 'the Board is open on Tests');
  assert.equal(badge(w), null, 'the feed is Live: no check fails');
  tick(w, 89000); await settled();
  assert.equal(badge(w), null, 'within 90 s of the last beat the Data row is Live');
  tick(w, 2000); await settled();
  assert.deepEqual(badge(w), ['1', 'bad'], 'the Data row is failing 91 s after the last beat');
});

// Bug it catches: with a panel of Tests in error, the Data row is kept out of "checks fine" (ctx.faults()). When its
// Live went stale on a tick it went from fine to a warning outside the fold, and health.js tick() did not draw it
// again (it did that only in the fold or for a rank that rose), so the badge kept no count.
test('v2 Telemetry: the badge counts a Data row gone stale while Tests is open with a panel error', async () => {
  const d = full();
  d.panels.health.data.stream = { live: true, heardAt: iso(Date.now()), since: null, error: null };
  d.panels.tests = { error: 'buildhost did not answer: timed out', data: null };
  const w = v2({ query: '?tab=tests', reducedMotion: true, feed: true });
  heard(w, w.clock);
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  snap(w, d); await settled();
  let body = null;  // Health as drawn off its tab for the badge (ct-shell.js keepHealth): not on the page with Tests
  w.DASH_APP.core((app) => { body = app.panels.get('health').body; return {}; });
  const dataRow = body.querySelector('dt[data-check="Age of the data on this page"]');
  assert.deepEqual([$(w, '#nav-tests').getAttribute('aria-current'), !!dataRow, dataRow && !dataRow.closest('details.checks-fine'), badge(w)],
    ['page', true, true, null], 'on Tests, the Live Data row is pinned out of the fold by the panel error, and no check fails');
  tick(w, 91000); await settled();
  assert.deepEqual(badge(w), ['1', 'bad'], 'the pinned Data row is failing 91 s after the last beat');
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

// Bug it catches: with no Health reading, app.js ticked no Health (it ticks a panel only in its ready state), so a Live
// read that came due while Performance was collapsed was dropped, and its expand (no new Health part) left Live
// stopped for good.
test('v2 Telemetry: Live Performance reads again after its expand with no Health reading', async () => {
  const d = full();
  d.panels.health = { error: null, data: { ...EMPTY.health } };
  const w = page('perf', d);
  await settled();
  assert.deepEqual(perfAsks(w), ['perf?range=5m']);
  const fold = () => $(w, '#panel-health .tool.collapse').click();
  fold(); await settled();
  advance(w, 2500); await settled();
  assert.equal(perfAsks(w).length, 1, 'no read while Performance is collapsed');
  fold(); await settled();
  assert.equal(el(w).querySelector('.panel-body').hidden, false, 'Performance is open again');
  tick(w, 1000); advance(w, 0); await settled();
  assert.deepEqual(perfAsks(w), ['perf?range=5m', 'perf?range=5m'], 'Live reads again at the next tick after the expand');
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

const texts = (root, sel) => Array.from(root.querySelectorAll(sel), (x) => x.textContent.replace(/\s+/g, ' ').trim());
const opened = (w, id) => $(w, `#panel-${id}`).dataset.collapsed !== 'true';

// Bugs it catches: Metrics & Projections without the mockup's titles (M24403-24423: the Reviewers table titled with a
// sentence, All numbers with no head over its first column), or without a part of the live data: a tab of each
// project, the side-by-side table with the machine's row, or a recent card's 22 figures and its step timeline.
test('v2 Telemetry: Metrics & Projections shows its project tabs, Reviewers (30 days), All numbers, the side by side table and Recent cards', async () => {
  const d = full(), m = d.panels.metrics.data;
  // The snapshot gives both counts (metrics.py's fixes and testRuns), each its own number, so a dash or a swap fails.
  m.cards[0].metrics = { ...CARD_METRICS, fixes: 3, testRuns: 4 };
  m.records[0].reviewerRates = [{ key: 'claude-opus-5-5/high', model: 'claude-opus-5-5', effort: 'high', reviews: 2, findings: 6, accepted: 3, declined: 2, outside: 1, declinedPct: 33, byKind: { 'claim wrong': 2 } }];
  m.records.push({ ...m.records[0], repo: 'other' });
  m.compare = { projects: [{ repo: 'sample', landed: 7, leadSec: 5760, usd: 14 }, { repo: 'other', landed: 1, leadSec: null, usd: 2 }], machine: { landed: 8, leadSec: 5000, usd: 16 } };
  const w = page('metrics', d);
  await settled();
  const p = panel(w, 'metrics');
  assert.ok(opened(w, 'metrics'), 'the view opens its panel');
  assert.deepEqual(texts(p, '.metrics-tabs[aria-label="Conveyor"] .metrics-tab'), ['sample', 'other'], 'a tab for each project');
  const rev = p.querySelector('table.metrics-reviewers');
  assert.equal(rev.querySelector('caption').textContent, 'Reviewers (30 days)');
  assert.equal(rev.querySelectorAll('thead th').length, 8, 'the 8 columns of the mockup');
  const all = p.querySelector('details.metrics-all');
  assert.equal(all.querySelector('summary').textContent, 'All numbers');
  assert.deepEqual(texts(all, 'thead th'), ['Metric', 'Today', 'Last 7 days']);
  assert.deepEqual(Array.from(all.querySelectorAll('tbody tr'), (tr) => tr.children.length), Array(17).fill(3), '17 rows of 3 cells');
  const side = p.querySelector('table.metrics-compare');
  assert.equal(side.querySelector('caption').textContent, 'Last 7 days, side by side');
  assert.deepEqual(Array.from(side.querySelectorAll('tbody tr'), (tr) => tr.dataset.key), ['project:sample', 'project:other', 'machine'], 'the machine\'s row last');
  assert.equal(side.querySelector('tr[data-key="machine"] th').textContent, 'Build machine');
  assert.ok(texts(p, 'h3.group-title').includes('Recent cards'));
  const card = p.querySelector('table.recent-cards > tbody > tr');
  // Each figure a measure under its label or a count tile (#2957), read as words; a group of parts under one label
  // (Diff, Findings) is read a part at a time.
  const said = (el) => (el.classList.contains('fact-row') ? Array.from(el.children, (c) => factText(c).trim()).join(' ') : factText(el));
  const meta = Array.from(card.querySelectorAll('.row-meta > span'), said);
  assert.deepEqual(meta.slice(0, 22), ['Lead 1 h 36 min', 'Cycle 36 min', 'Queued 1 h 00 min', 'Waiting for room 1 min', 'Building 10 min',
    'In review 10 min', 'Fixing 10 min', 'In tests 5 min', 'Landing 1 min', 'Landed to pushed 4 min', 'Waiting on the owner —', 'Diff 2 files Added +30 Removed −4',
    'Weekly limit 2 pts', 'Tokens 3.0M', '2 reviews', '3 fixes', '4 test runs', 'Findings 2 P1 1 P2', '0 rebuilds', '0 retries', 'Depth 0',
    '0 follow-ups'], 'the 22 figures of the card, each in its place');
  assert.ok(card.querySelector('.row-meta > .fact-measure.unknown'), 'a figure not read (waiting on the owner) is dimmed');
  assert.equal(card.querySelectorAll('ol.timeline > li').length, CARD_METRICS.timeline.length, 'a step timeline line for each step');
});

// Bugs it catches: Cost & Judge Replay without a part of the live data: a Judge replay box for each project of
// replays[], each with the efforts of the model picked, the cards sorted by project five at a time, or the cost of
// every session in this limit week.
test('v2 Telemetry: Cost & Judge Replay shows a replay box for each project, its efforts by model, the cards by project five at a time and this limit week', async () => {
  const d = full(), c = d.panels.cost.data.cards;
  const judge = { choices: ['claude-opus-5-5', 'gpt-6.1-sol'], allowed: { claude: ['claude-opus-5-5'], codex: ['gpt-6.1-sol'] },
    clis: { claude: { efforts: ['low', 'medium', 'high'] }, codex: { efforts: ['minimal', 'high'] } } };
  c.replays = [{ repo: 'sample', last: null, judge }, { repo: 'other', last: null, judge }];
  // The other project's cards cost less than each sample card ($1.25 to $6.25), so the cost order alone puts them last.
  c.perCard.push(...['c7-1', 'c8-2', 'c9-3'].map((card, i) => ({ repo: 'other', card, issue: 90 + i, title: `Other ${i}`, url: 'https://example.com/other', todayUsd: 0, weekUsd: 0.25 * (i + 1), state: 'landed' })));
  const w = page('cost', d, '&psort=1');
  await settled();
  const p = panel(w, 'cost');
  assert.ok(opened(w, 'cost'), 'the view opens its panel, which starts collapsed');
  assert.deepEqual(Array.from(p.querySelectorAll('.replay'), (x) => x.dataset.repo), ['other', 'sample'], 'a replay box for each project, sorted by project');
  const box = p.querySelector('.replay[data-repo="sample"]');
  assert.deepEqual(texts(box, '[data-act="replay-effort"] option'), ['low', 'medium', 'high'], 'the efforts of the first model');
  const model = box.querySelector('[data-act="replay-model"]');
  model.value = 'gpt-6.1-sol'; model.dispatchEvent(new w.Event('change')); await settled();
  assert.deepEqual(texts(p.querySelector('.replay[data-repo="sample"]'), '[data-act="replay-effort"] option'), ['minimal', 'high'], 'the efforts of the model picked');
  // Each row by its title: by project (other first), the costliest first in each project; five, then Show more's two.
  const titles = () => texts(p, 'table.per-card > tbody > tr').map((t) => ['Other 2', 'Other 1', 'Other 0', 'Landed days ago', 'Broken build', 'Landed one', 'Rebuild the dashboard'].find((x) => t.includes(x)));
  assert.deepEqual(titles(), ['Other 2', 'Other 1', 'Other 0', 'Landed days ago', 'Broken build'], 'five cards at a time, sorted by project, other first');
  p.querySelector('.show-more[data-list="cost:per-card"] [data-act="list-more"]').click(); await settled();
  assert.deepEqual(titles(), ['Other 2', 'Other 1', 'Other 0', 'Landed days ago', 'Broken build', 'Landed one', 'Rebuild the dashboard'], 'Show more adds the next cards');
  assert.ok(p.textContent.includes(' this limit week.'), 'the sessions of this limit week');
});

const cellsOf = (tr) => Array.from(tr.children, (c) => c.textContent.replace(/\s+/g, ' ').trim());

// Bug it catches: Last 7 days, side by side with four columns (Project, Cards landed, time to land, Cost), so a
// project's blocked cards, its 1st-GO % and its run-hour figures, which the live feed carries
// (dashboard_panels.sh compare), did not show (the mockup's nine columns, M24245-24256).
test('v2 Telemetry: Metrics side by side shows Blocked, 1st-GO %, Per landed and the run-hour figures of each project and the machine', async () => {
  const d = full(), m = d.panels.metrics.data;
  // As the feed gives it for a project with seven days of measurements, and for one whose snapshot is from before the
  // blocked, 1st-GO and run-hour figures (none given, or null).
  m.compare = { projects: [{ repo: 'sample', landed: 7, blocked: 2, firstGo: 0.625, leadSec: 5760, usd: 14, usdLeftOut: 0, usdEstimate: 0, perLandedUsd: 2, runHours: 20, cardsPerRunH: 0.35, usdPerRunH: 0.7 },
    { repo: 'other', landed: 0, blocked: null, leadSec: null, usd: 0, usdLeftOut: 0, usdEstimate: 0, perLandedUsd: null, cardsPerRunH: null }],
  machine: { landed: 7, blocked: null, firstGo: 0.5, leadSec: 5760, usd: 14, usdLeftOut: 0, usdEstimate: 0, perLandedUsd: 2, runHours: null, cardsPerRunH: null, usdPerRunH: null } };
  const w = page('metrics', d);
  await settled();
  const side = panel(w, 'metrics').querySelector('table.metrics-compare');
  assert.deepEqual(texts(side, 'thead th'), ['Project', 'Landed', 'Blocked', '1st-GO %', 'Cost', 'Per landed', 'Run h', 'Cards / run h', 'Cost / run h', 'Issue opened to landed (median)']);
  const rows = Array.from(side.querySelectorAll('tbody tr'), cellsOf);
  assert.deepEqual(rows.map((r) => r.slice(1, 9)), [['7', '2', '62.5%', '$14.00', '$2.00', '20', '0.35', '$0.70'], ['0', '—', '—', '$0.00', '—', '—', '—', '—'],
    ['7', '—', '50%', '$14.00', '$2.00', '—', '—', '—']], `each row's figures, a figure not given a dash, never 0: ${JSON.stringify(rows)}`);
  // Bug it catches: the ten columns are wider than a 320 px phone, and a table with no box of its own that scrolls
  // across was cut at the panel's edge. jsdom lays nothing out, so the box's rule is read from ct-shell.css.
  assert.ok(side.parentElement.matches('.metrics-scroll'), `the table sits in its scroll box: ${side.parentElement.className}`);
  assert.equal(cssRule('.metrics-scroll')['overflow-x'], 'auto', 'the box scrolls across');
});

// Bug it catches: Recent cards as a list with no Builder or Lead / Run column, and a card of one run with no run time
// (it showed only for a card of more than one run), though the live snapshot gives runSec for every card (M24465-24493).
test('v2 Telemetry: Recent cards is a table with Builder and Lead / Run, the run time of a card of one run too', async () => {
  const d = full(), m = d.panels.metrics.data;
  m.cards[0].metrics = { ...CARD_METRICS, runs: 1, runSec: 2400, fixes: 1 };
  m.cards[1].metrics = { ...m.cards[1].metrics, runSec: 600 };
  const w = page('metrics', d);
  await settled();
  const t = panel(w, 'metrics').querySelector('table.recent-cards');
  assert.deepEqual(texts(t, 'thead th'), ['Card', 'Outcome', 'Builder', 'Spend', 'Lead / Run', 'Reviews / Fixes']);
  const row = t.querySelector('tbody tr[data-key="sample/c5-7"]');
  const cells = cellsOf(row);
  assert.deepEqual(cells.slice(1), ['landed', 'claude-sonnet-5-5 at medium', '$6.00', '1 h 36 min (40 min run)', '2 / 1'], `the card's cells: ${cells.join(' | ')}`);
  // The card with no build step and no lead time: dashes, and still its run time.
  assert.deepEqual(cellsOf(t.querySelector('tbody tr[data-key="sample/c0-9"]')).slice(2, 5), ['—', '$6.00', '— (10 min run)']);
  row.querySelector('summary').click(); await settled();
  assert.ok(row.querySelector('details.card-detail').open, 'the card opens to its figures and steps');
});

// Bug it catches: Cost's per-card rows as a list that named the runs only of a card of more than one run, though the
// live Cost feed gives runs for every card (dashboard_panels.sh perCard; M24608-24629).
test('v2 Telemetry: Cost per card is a table with a Runs column for every card', async () => {
  const d = full(), c = d.panels.cost.data.cards;
  c.perCard = [{ ...c.perCard[1], runs: 1 }, { ...c.perCard[2], runs: 2 }, { ...c.perCard[3] }];
  const w = page('cost', d);
  await settled();
  const t = panel(w, 'cost').querySelector('table.per-card');
  assert.deepEqual(texts(t, 'thead th'), ['Card', 'Status', 'Runs', 'Today', '7 days']);
  const rows = Array.from(t.querySelectorAll('tbody tr'), cellsOf);
  assert.deepEqual(rows.map((r) => r.slice(1)), [['Landed', '2', '$0.00', '$6.25'], ['Blocked', '—', '$0.75', '$3.50'], ['Landed', '1', '$2.50', '$2.50']],
    `the costliest first, each with its runs (a dash where the feed gave none): ${JSON.stringify(rows)}`);
});

// Bugs it catches: Projects & Foremen without a part of the live data: the Foremen of a project not filtered to, a
// last note or "never woken yet", what waits on a Foreman, the pause said, or the chip of the all-projects daily limit.
test('v2 Telemetry: Projects & Foremen filters the Foremen to the project shown, with their notes, waits, pause and limit chips', async () => {
  const d = full(), m = d.panels.machine.data;
  m.repos = ['sample', 'other', 'docs'];
  const idle = { needs: [], belt: [], queue: [], held: [], landedToday: 0, todayUsd: 0 };
  // other: paused with every project by the all-projects limit (its chip, as the mockup's M24861); docs: by its own
  // daily limit (the mockup's pausedSaid, M1850).
  m.projects.push({ ...m.projects[0], ...idle, repo: 'other', state: 'paused by all-projects daily limit' }, { ...m.projects[0], ...idle, repo: 'docs', state: 'paused by daily limit' });
  m.foremen[0].lastNoteAt = m.foremen[0].since;
  m.foremen.push({ projects: ['other'], group: false, held: false, since: null, lastWakeAt: null, lastNoteAt: null, waiting: [] });
  const w = page('projects', d);
  await settled();
  const p = panel(w, 'machine');
  assert.ok(opened(w, 'machine'), 'the view opens its panel');
  const other = p.querySelector('.project[data-project="other"]');
  assert.equal(other.querySelector('.chip').textContent, 'Paused by the all-projects daily limit');
  assert.match(p.querySelector('.project[data-project="docs"] .project-paused').textContent, /^Paused: today's spend .* daily limit\. Raise or turn off/, 'how to resume');
  const fm = (x) => p.querySelector(`.foreman[data-projects="${x}"]`);
  assert.ok(texts(fm('other'), '.chip').includes('Paused by the all-projects daily limit'), 'the Foreman of a limited project has its chip');
  assert.deepEqual(texts(fm('other'), '.row-meta > span').slice(-2), ['never woken yet', 'nothing waiting on it']);
  assert.ok(texts(fm('sample'), '.row-meta > span').some((t) => t.startsWith('last note ')), 'its last note');
  assert.deepEqual(texts(fm('sample'), '.foreman-waiting > li'), ['Conveyor: sample: blocked: #13'], 'what waits on it');
  const f = page('projects', d, '&project=sample');
  await settled();
  assert.deepEqual(Array.from(panel(f, 'machine').querySelectorAll('.foreman'), (x) => x.dataset.projects), ['sample'], 'filtered to one project, its Foreman only');
});

// ---- the all-projects daily dollar limit on Projects & Foremen's machine line and the Cost today tile ----
const LIMIT = 'paused by all-projects daily limit';
const machineHead = (w) => w.document.getElementById('machine-head');

// Bug it catches: the machine line with no word of the limit while it is on, or "of $<limit>" while it is off.
test('v2 Telemetry: the machine line, its folded phone line and the Cost today tile name the limit while it is on', () => {
  const w = page('projects', dayLimited('running'));
  assert.equal(flat(machineHead(w).querySelector('.machine-cost')), 'Cost today$412.30 of $800.00');
  assert.equal(machineHead(w).querySelector('.machine-cost').title, 'Today\'s cost of every project: $412.30 of the $800.00 all-projects limit');
  assert.match(flat(machineHead(w).querySelector('.machine-fold')), /Cost today\$412\.30 of \$800\.00/);
  assert.equal(flat(tile(w, 'today').querySelector('.stat-sub')), 'of $800.00');
  assert.notEqual(tile(w, 'today').dataset.tone, 'warn', 'running: not the warning colour');
  assert.equal(machineHead(w).querySelector('.machine-raise'), null, 'running: no link to raise the limit');
  const off = dayLimited('running');
  off.panels.machine.data.dayUsd = 0;
  const o = page('projects', off);
  assert.equal(flat(machineHead(o).querySelector('.machine-cost')), 'Cost today$412.30');
  assert.equal(machineHead(o).querySelector('.machine-cost').title, 'Today\'s cost of every project: $412.30');
  assert.match(flat(machineHead(o).querySelector('.machine-fold')), /Cost today\$412\.30Show$/);
  assert.equal(tile(o, 'today').querySelector('.stat-sub').hidden, true, 'off: no "of" on the tile');
});

// Bug it catches: a machine the limit paused shown as Running, with no way to the limit and no word of what waits,
// or its projects' rows with no word of why they pick nothing.
test('v2 Telemetry: paused by the all-projects daily limit: the chip, the link to All projects, the line, the tile and the projects\' chip', () => {
  const w = page('projects', dayLimited(LIMIT));
  const chip = 'Paused by the all-projects daily limit';
  // The head's chip is short, so its row keeps one line in Machine Pulse; its full words are the hover.
  assert.equal(flat(machineHead(w).querySelector('.chip')), 'Paused by limit');
  assert.equal(machineHead(w).querySelector('.chip').title, chip);
  const raise = machineHead(w).querySelector('.machine-raise');
  assert.equal(raise.textContent, 'Raise or turn off the limit');
  // Bug it catches: All projects shows in the Rules Projects view only, so a link with no view opened a view without it.
  assert.match(raise.getAttribute('href'), /tab=rules&view=projects#panel-machine-all$/);
  assert.equal(flat(machineHead(w).querySelector('.machine-paused')), 'Paused: today\'s spend of every project, $412.30, reached 90% of the $800.00 all-projects daily limit. The 3 cards running finish. No project starts a new card until midnight, or until you raise or turn off the limit on the Rules tab.');
  assert.equal(tile(w, 'today').dataset.tone, 'warn', 'the tile\'s "of $800.00" in the warning colour');
  const rows = panel(w, 'machine');
  assert.equal(flat(rows.querySelector('.project[data-project="sample"] .project-head .chip')), chip);
  assert.equal(flat(rows.querySelector('.project[data-project="widgetshop"] .project-head .chip')), 'Running', 'a project the limit did not pause keeps its own state');
  assert.ok(Array.from(rows.querySelectorAll('.foreman .chip'), flat).includes(chip), 'its Foreman\'s row has the chip too');
  raise.click();
  assert.equal($(w, '#nav-rules').getAttribute('aria-current'), 'page', 'the link opens Rules');
  assert.equal(w.document.activeElement, panel(w, 'machine-all'), 'and takes the focus to All projects');
  assert.deepEqual([new URL(w.location.href).searchParams.get('view'), panel(w, 'machine-all').hasAttribute('data-view-off')], ['projects', false], 'in the Projects view, where it shows');
});

// ---- Health Status's Flaky tests row: one line a test file with Fix failures, its cases under it with Keep this case
// off and their issue links, and a link to the Tests page with only its Flaky files shown. TA.snap(): the Tests part's
// files with the Tests model; fail(): one failed test step (dashboard-view.helpers.mjs). ----
const { MERGE, X, tp } = TA;
const RUNNER = 'conveyor/conveyor.test.sh';
// Two flaky cases of merge.test.sh (one with its issue) and one of x.test.mjs; merge.test.sh has a flaky failure on
// record from a card's test step (cards: 1), so the Tests page has a Fix failures preview for it; x.test.mjs's case
// came from a push only (cards: 0). edit(d) changes the snapshot before it is sent.
function flaky(edit = () => {}) {
  const d = TA.snap(), files = d.panels.tests.data.tests.files;
  files.find((x) => x.file === MERGE).failures = [fail(435, 3, 'flaky', ['mergeclean'])];
  d.panels.health.data.records[0].flaky = [
    { case: `${MERGE}: mergeclean`, count: 3, cards: 1, issue: 16, url: 'https://github.com/example/sample/issues/16', files: [MERGE] },
    { case: `${MERGE}: mergewait`, count: 1, cards: 0, issue: null, files: [MERGE] },
    { case: `${X}: one`, count: 2, cards: 0, issue: null, files: [X] }];
  edit(d);
  return page('health', d);
}
const flakyRow = (w) => el(w).querySelector('dt[data-check="Flaky tests"]').nextElementSibling;
// The row's Show output, opened as a reader does: its lines are built only once it opens (#2628).
const flakyOut = (w) => flakyRow(w).querySelector(':scope > details.output');
const flakyShown = (w) => { if (!flakyOut(w).open) openEvery(w, flakyOut(w)); return flakyRow(w); };
const fileLines = (w) => Array.from(flakyShown(w).querySelectorAll('details.output > ul.flaky-list > li'));
const fileLine = (w, file) => fileLines(w).find((li) => li.querySelector('.finding-text').textContent === file);
const caseLine = (w, name) => Array.from(flakyShown(w).querySelectorAll('ul.flaky-list ul.flaky-list > li')).find((li) => li.querySelector('.finding-text').textContent === name);
const address = (w) => new URL(w.location.href).searchParams;
const preview = (w, file) => { const more = TA.opened(w, file); return more && act(more, 'issue-title'); };

// Bug it guards: the row listed each case on a line of its own, with nothing to do from it but read; a file's cases
// were not together, and no line could ask for a fix or keep a case off. Fix failures shows only on a file with a
// card's failed step (cards): a file flaky only in a push's hook has no failure the Tests page can preview a fix for.
test('v2 Health flaky: one line a file with its cases, and the case with an issue links it', () => {
  const w = flaky(), lines = fileLines(w);
  assert.deepEqual(lines.map((li) => li.querySelector('.finding-text').textContent), [MERGE, X], 'one line a file, each named once');
  assert.deepEqual(lines.map((li) => li.querySelectorAll(':scope > ul > li').length), [2, 1], 'each file line holds its own cases');
  assert.deepEqual(lines.map((li) => !!act(li, 'flaky-fix')), [true, false], 'Fix failures on the file with a card\'s failure only');
  const link = caseLine(w, 'mergeclean').querySelector('.issue');
  assert.ok(link, 'the case with an issue shows its link');
  assert.match(link.getAttribute('href') || link.querySelector('a')?.getAttribute('href') || '', /\/issues\/16$/);
  assert.equal(caseLine(w, 'mergewait').querySelector('.issue'), null, 'a case with no issue shows none');
});

// Bug it guards: a runner's case (recorded under conveyor.test.sh) showed under the runner alone, though the snapshot
// names the case file that defines it (files), whose Tests row is the one with the case's failures.
test('v2 Health flaky: a runner\'s case shows under each file the snapshot names for it', () => {
  const w = flaky((d) => {
    d.panels.health.data.records[0].flaky = [{ case: `${RUNNER}: mergetogether`, count: 1, cards: 1, issue: null, files: [RUNNER, MERGE] }];
  });
  assert.deepEqual(fileLines(w).map((li) => li.querySelector('.finding-text').textContent), [RUNNER, MERGE]);
  for (const file of [RUNNER, MERGE]) {
    const li = fileLine(w, file);
    assert.deepEqual(Array.from(li.querySelectorAll(':scope > ul > li .finding-text'), (p) => p.textContent), ['mergetogether'], `${file} holds the case`);
    assert.ok(act(li, 'flaky-fix'), `${file} has Fix failures`);
  }
});

// Bug it guards: there was no way from Health to keep a flaky case off card test steps; the button must send the
// Tests page's flaky-off with that case, not the file or another case of it.
test('v2 Health flaky: Keep this case off posts flaky-off with that case', async () => {
  const w = flaky();
  act(caseLine(w, 'mergewait'), 'flaky-off').click();
  await settle();
  const sent = w.posts.splice(0);
  assert.equal(sent.length, 1, JSON.stringify(sent));
  assert.equal(sent[0].url, 'control');
  assert.equal(sent[0].body.action, 'flaky-off');
  assert.equal(sent[0].body.repo, 'sample');
  assert.equal(sent[0].body.args[0], `${MERGE}: mergewait`, `the case sent: ${JSON.stringify(sent[0].body)}`);
});

// Bug it guards: Fix failures must open the Tests page's own preview of that file (its row opened, the Fix failures
// draft in it), not a copy of the draft made on Health.
test('v2 Health flaky: Fix failures opens the Tests page preview of that file', () => {
  const w = flaky();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.equal(address(w).get('tab'), 'tests');
  const more = TA.opened(w, MERGE);
  assert.ok(more, 'the file\'s row is open on the Tests page');
  assert.equal(act(more, 'issue-title').value, `Fix the failures of the test file ${MERGE}`);
  assert.match(act(more, 'issue-body').value, /^Make this test file succeed reliably/);
  assert.equal(address(w).get('fixfails'), null, 'the ask is read once, then cleared from the address');
});

// Bug it guards: Health wrote the ask in Telemetry's address before it opened Tests, so Back, then Tests, read the ask
// again and replaced the draft the user had edited.
test('v2 Health flaky: Back after Fix failures, then Tests, keeps the edited draft', async () => {
  const w = flaky();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  const title = preview(w, MERGE);
  title.value = 'My own title';
  title.dispatchEvent(new w.Event('input', { bubbles: true }));
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  assert.equal(address(w).get('view'), 'health', 'Back returns to Health Status');
  assert.equal(address(w).get('fixfails'), null, `Health's address holds no ask: ${w.location.href}`);
  $(w, '#nav-tests').click();
  assert.equal(preview(w, MERGE)?.value, 'My own title', 'Tests keeps the edited draft');
});

// Bug it guards: back on a Tests page drawn before from the same part, the Board skipped the draw, and the ask in the
// address was never read: the click went to Tests and opened nothing.
test('v2 Health flaky: Fix failures opens the preview on a Tests page already drawn from the same part', () => {
  const w = flaky();
  $(w, '#nav-tests').click();
  assert.ok(tp(w).querySelector('.tests-row'), 'the Tests page is drawn');
  assert.equal(preview(w, MERGE) ?? null, null, 'no preview before the ask');
  $(w, '#nav-telemetry').click();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.ok(preview(w, MERGE), 'the Tests page opened the file\'s preview');
});

// Bug it guards: with Cards with no GitHub issue On, the ask in the address went to askIssue(), which posts test-issue
// and starts a card with no press: an address (a link, a reload) must never start a card.
test('v2 Health flaky: with Cards with no GitHub issue On, Fix failures opens the row and starts no card', async () => {
  const w = flaky((d) => { const t = d.panels.tests.data; t.control = { ...t.control, rules: { testissues: false } }; });
  act(fileLine(w, MERGE), 'flaky-fix').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'nothing is sent');
  const more = TA.opened(w, MERGE);
  assert.ok(more, 'the file\'s row is open on the Tests page');
  assert.equal(act(more, 'issue-title'), null, 'no preview opens');
  const row = Array.from(tp(w).querySelectorAll('.tests-row')).find((r) => r.dataset.file === MERGE);
  assert.ok(act(row, 'fix-failures') || act(more, 'fix-failures'), 'the row keeps its own Fix failures, the one press that starts the card');
});

// Bug it guards: with more than one project and Show at every project, the click named the project in ?repo= only,
// and Tests showed the project choice in place of the file's preview.
test('v2 Health flaky: Fix failures picks the record\'s project on a Board with two projects', () => {
  const w = flaky((d) => {
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
    const t = d.panels.tests.data;
    Object.assign(t, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(t), repo: 'widgetshop' } } });
  });
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.equal(address(w).get('project'), 'sample');
  assert.ok(preview(w, MERGE), 'the Tests page shows the file\'s preview, not the project choice');
});

// Bug it guards: the Tests page ignored ?filter=, so the row's link could not show the Flaky files only.
test('v2 Health flaky: the Tests link opens the Tests page with only Flaky files shown', () => {
  const w = flaky(), a = act(flakyRow(w), 'flaky-tests');
  assert.equal(a.textContent, 'Show the flaky files on the Tests page');
  assert.equal(new URL(a.href, w.location.href).searchParams.get('filter'), 'flaky');
  a.click();
  assert.equal(address(w).get('tab'), 'tests');
  const pressed = Array.from(tp(w).querySelectorAll('[data-act="filter"][aria-pressed="true"]'), (b) => b.dataset.filter);
  assert.deepEqual(pressed, ['flaky'], 'the Flaky filter is the one on');
  const rows = Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
  assert.ok(rows.length, 'some file shows');
  const want = TA.snap().panels.tests.data.tests.files.filter((f) => f.flaky > 0).map((f) => f.file);
  assert.deepEqual(rows.sort(), want.sort(), 'only the files with the Flaky status show');
});

// Bug it guards (#2628): the closed Show output built every file and case line at each draw, thousands of nodes no one
// saw that froze the page. Closed, it holds none; opened, its lines are built, and a refresh while it is open draws
// them from the new snapshot (a draw that left it empty would close the list on the reader).
test('v2 Health flaky: Show output builds its lines only once opened, and a refresh keeps them while open', () => {
  let d;
  const w = flaky((x) => { d = x; });
  assert.equal(flakyOut(w).open, false, 'Show output starts closed');
  assert.equal(flakyOut(w).querySelectorAll('li').length, 0, `closed, it holds no file or case line: ${flakyOut(w).textContent}`);
  assert.deepEqual(fileLines(w).map((li) => li.querySelector('.finding-text').textContent), [MERGE, X], 'opened, each file line is built');
  const more = clone(d);
  more.panels.health.data.records[0].flaky.pop();
  next(w, more);
  assert.equal(flakyOut(w).open, true, 'it stays open through the refresh');
  assert.deepEqual(Array.from(flakyOut(w).querySelectorAll(':scope > ul.flaky-list > li .finding-text'), (p) => p.textContent).filter((t) => t === MERGE || t === X), [MERGE],
    'the refresh draws the lines of the new snapshot in the open box');
});

// Bug: a card that landed with a lint command skipped (its tool missing) landed unchecked, and Health did not say so.
// The row counts them; a record with none shows no row.
test('v2 Health: the cards that landed with a skipped lint command are counted on a Lint check row', () => {
  const at = (n) => {
    const d = full();
    d.panels.health.data.records[0].unchecked = n;
    return el(page('health', d)).querySelector('dt[data-check="Lint check"]');
  };
  const row = at(2);
  assert.ok(row, 'two unchecked cards show the row');
  assert.equal(row.nextElementSibling.querySelector(':scope > .chip').textContent, '2 unchecked');
  assert.match(row.nextElementSibling.textContent, /2 cards landed with a lint command skipped for a missing tool/);
  assert.equal(at(0), null, 'no card landed unchecked: no row');
});

const SNAPSHOT = 'Snapshot (state record of Conveyor)';
const snapRow = (w) => el(w).querySelector(`dt[data-check="${SNAPSHOT}"]`);

// Bug it catches (#2609): every snapshot build failed for an hour, and the Board showed the last good snapshot, which
// said the belt was paused, with no reason. While the failure stands, the row says when the last snapshot was made
// and the error, as `foreman status` says it; once a build is kept again, the failure is gone and so is the row.
test('v2 Health: a snapshot that cannot be made says since when and its error, and the row goes once one is made', () => {
  const data = full(), r = data.panels.health.data.records[0];
  // Snapshot times are on the page clock (w.clock, T0 at the start), not the host clock: a host date after T0 made a
  // snapshot the page had not reached yet, so the test depended on the host date.
  r.snapshotAt = iso(T0 - 60000);
  r.snapshotFailed = { since: '2026-12-02T18:47:00Z', error: 'conveyor/lib/snapshot.sh: line 1348: /usr/bin/jq: Argument list too long' };
  const w = page('health', data);
  const dt = snapRow(w);
  assert.ok(dt, 'no Snapshot row while snapshotFailed is set');
  const said = dt.nextElementSibling.textContent;
  assert.match(said, /^Failing/, said);
  assert.ok(said.includes('the snapshot could not be made since 2026-12-02T18:47:00Z: conveyor/lib/snapshot.sh: line 1348: /usr/bin/jq: Argument list too long'), said);
  // The same page that shows the row gets the next data: a refresh must remove the row it drew.
  // The new snapshot is made at the page's current time, a minute after the page opened.
  w.clock = T0 + 60000;
  const fine = full();
  fine.panels.health.data.records[0].snapshotAt = iso(w.clock);
  fine.panels.health.data.records[0].snapshotFailed = null;
  next(w, fine);
  assert.equal(snapRow(w), null, 'the Snapshot row stays after data with snapshotFailed null and a new snapshot');
});

// Bug it catches: the live feed reads an unchanged project only every snapshotEvery seconds (300 with an empty belt),
// and each read dates the kept snapshot again (a same line). Health marked it Old a minute after each read, so a
// current snapshot showed as Old for most of the time between two reads. It stays quiet until its next read is late
// (snapshotEvery plus 30 s), and then shows Old on a tick with no new data.
test('v2 Health: a snapshot read again every 300 s shows Old only once its next read is late', () => {
  const data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = iso(T0 - 30000);
  r.snapshotEvery = 300;
  const w = page('health', data);
  tick(w, 270000);
  assert.equal(snapRow(w), null, 'a Snapshot row 300 s after a read with snapshotEvery 300: its next read is not late');
  tick(w, 31000);
  assert.ok(snapRow(w), 'no Snapshot row 331 s after a read with snapshotEvery 300: its next read is late');
  assert.match(snapRow(w).nextElementSibling.textContent, /^Old.*made.*5 min.*ago/);
});

// Bug it catches (#2950): the Old limit gave a build 30 s, so on a host whose builds take minutes the row showed on
// every look. With reads every 60 s and builds of p95 168 s (snapshotBuildP95), a snapshot 4 minutes old is not Old,
// and one 6 minutes old is, on a tick with no new data.
test('v2 Health: a snapshot read every 60 s on a host whose builds take p95 168 s is not Old at 4 minutes, and is at 6', () => {
  const data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = iso(T0 - 4 * 60000);
  r.snapshotEvery = 60;
  r.snapshotBuildP95 = 168;
  const w = page('health', data);
  assert.equal(snapRow(w), null, 'a Snapshot row 4 minutes after a read: the limit is 60 s + 1.5 x 168 s');
  tick(w, 2 * 60000);
  assert.ok(snapRow(w), 'no Snapshot row 6 minutes after a read: past 60 s + 1.5 x 168 s');
  assert.match(snapRow(w).nextElementSibling.textContent, /^Old.*made.*6 min.*ago/);
});

// Bug it catches: a snapshotEvery the page does not understand (here a string, not a number of seconds) put off the
// Old row for ever, or by its text. It keeps the one minute that a feed with no snapshotEvery has.
test('v2 Health: a snapshotEvery that is not a number keeps the one minute before Old', () => {
  const data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = iso(T0 - 90000);
  r.snapshotEvery = '300';
  assert.ok(snapRow(page('health', data)), 'no Snapshot row for a snapshot 90 s old with snapshotEvery "300"');
});

// A Health row gets a /control button in its Next step only when its data fixes the whole effect of the action
// (parts/health-steps.js): Dependency cycles, Usage limit and Weekly spend keep their steps as text.
const checkNext = (w, label) => el(w).querySelector(`dt[data-check="${label}"]`).nextElementSibling.querySelector('.check-next');

// Bug this guards: a Dependency cycles button sent `depends 60 remove 100101` for the cycle [60, 100101], though #60's
// line names #50 and only #50's follow-up #100101 waits on #60: the host refused and the cycle stayed. A cycle is a set
// of issues that reach each other through follow-ups too, so no cycle names the line to change: none gets a button,
// a cycle of two, of one (an issue that waits on itself) or of three alike.
test('v2 Health: a dependency cycle has no button that names a Depends on: line, and the row says to change it on GitHub', () => {
  const d = full();
  d.panels.health.data.records[0].cycles = [[60, 100101], [6], [50, 51, 52]];
  const nx = checkNext(page('health', d), 'Dependency cycles');
  assert.equal(nx.querySelector('button'), null);
  assert.match(nx.textContent, /take one issue off another's Depends on: line on GitHub\.$/);
});

// Bug this guards: Usage limit and Weekly spend had a button that sent `cap <the cap read, less one> keep`. `cap` takes
// a new cap, not "one lower", so with Health showing a cap of 4 and the Rules tab in another window setting it to 2, a
// click sent `cap 3 keep` and raised it. Both rows keep the step as text, a cap above 1 read or not.
test('v2 Health: Usage limit nearly used up and Weekly spend over pace send the owner to the Rules tab, with no cap button', () => {
  const d = full(), hd = d.panels.health.data;
  hd.limit = { usedPct: null, billing: 'api', reading: 'missing', api: { limitUsd: 1000, spentUsd: 600, goalUsd: 430, underUsd: -170, paceSec: 1, timeLeftSec: 259200, complete: true } };
  hd.limits[0].pct = 95;
  hd.records[0].builderCap = 4;
  hd.records[0].steered = true;
  const w = page('health', d);
  for (const label of ['Usage limit', 'Weekly spend']) {
    const nx = checkNext(w, label);
    assert.equal(nx.querySelector('button'), null, `${label} has no button`);
    assert.match(nx.textContent, /lower cards at once on the Rules tab to slow it\.$/, `${label} says where to lower the cap`);
  }
});

// Bug it guards (issue 1430): health lists a card at once when its engine (or its own process) is stopped by a signal,
// but the Stuck cards row said Conveyor stops the session and retries it by itself; nothing retries a stopped process,
// it needs a SIGCONT. Also: the command named the engine's pid alone, and left the stopped wrapper under it
// (engineStopped.pids, 4322) holding the card.
test('v2 Health: a card stuck because its engine is stopped by a signal says so and names the SIGCONT, not a retry', () => {
  const data = full();
  data.panels.health.data.records[0].engineStopped = { pid: 4321, since: '2026-11-09T16:55:00Z', pids: [4321, 4322, 4400] };
  data.panels.health.data.records[0].stuck = [
    { card: 'c1-12', issue: 12, step: 'build', since: '2026-11-09T16:50:00Z', stopped: { pid: 4321, of: 'engine', since: '2026-11-09T16:55:00Z', own: { pid: 4400, since: '2026-11-09T16:55:00Z', pids: [4400, 4401] } } },
    { card: 'c2-13', issue: 13, step: 'review', since: '2026-11-09T16:40:00Z' }];
  const said = checkNext(page('health', data), 'Stuck cards').textContent;
  assert.match(said, /#12: Conveyor's engine is stopped by a signal, and nothing retries it\. Send it SIGCONT: kill -CONT 4321 4322 4400 4401\./, said);
  assert.match(said, /tries it again by itself/, 'the card stuck for another reason keeps the retry sentence');
});

// Health Status's Work now (#197): what keeps the Conveyor host busy now, read from the page server (GET work) when
// the owner opens it.
const WORK = { host: 'devbox', groups: [
  { card: 'c20261117T000001-sample-5', issue: 5, project: 'sample', step: 'test', closed: false, cpu: 90, stop: null, processes: [{ pid: 300, cpu: 90, command: 'node --test a.test.js' }] },
  { card: 'c20261117T000002-sample-6', issue: 6, project: 'sample', step: null, closed: true, cpu: 80, stop: 'kill 400 401', processes: [{ pid: 400, cpu: 80, command: 'node leftover.js' }] },
  { card: 'c20261117T000003-sample-0', issue: 0, project: 'sample', step: 'build', closed: false, cpu: 5, stop: null, processes: [] }],
  other: [{ pid: 500, cpu: 60, command: 'firefox' }, { pid: 501, cpu: 20, command: 'node stray.js' }] };
const workNow = (w) => el(w).querySelector('details.work-now');

// Bugs: the Board could not show what slows the machine; the view read the host with every draw of the live feed; a
// leftover of a closed card was not told from a live card's work, nor given the command that stops it; work no card
// owns was left out; the view closed, or lost what it read, when the live feed drew the panel again.
test('v2 Health: Work now reads the host when opened, lists busy work by card and step, marks a closed card\'s leftovers with their stop command, and the work no card owns', async () => {
  const data = full();
  data.panels.health.data.records[0].repoUrl = 'https://github.com/example/sample-project';
  const w = page('health', data);
  w.workReply = { ok: true, status: 200, json: () => Promise.resolve(WORK) };
  assert.ok(workNow(w) && !workNow(w).open, 'Work now is there, closed');
  assert.equal(w.workAsks || 0, 0, 'nothing is read before the owner opens it');
  workNow(w).open = true;
  workNow(w).dispatchEvent(new w.Event('toggle'));
  await settled();
  assert.equal(w.workAsks, 1, 'opening it reads the host once');
  // Bug it catches (Board facts as parts): each card's head was the sentence "Card #5 (sample), test step: 90% of a
  // core". It is the card by its issue (a card with no issue by its id), its project, its step as a chip (a
  // closed card's left-over work as a warning chip) and its CPU as a measure.
  assert.deepEqual(Array.from(workNow(w).querySelectorAll('.work-head'), (p) => (p.children.length ? Array.from(p.children, (e) => [factText(e).trim(), e.className]) : p.textContent)), [
    [['#5', 'fact-id fact-issue'], ['(sample)', ''], ['test step', 'chip chip-info'], ['CPU 90% of a core', 'fact-measure']],
    [['#6', 'fact-id fact-issue'], ['(sample)', ''], ['closed: left over', 'chip chip-warn'], ['CPU 80% of a core', 'fact-measure']],
    [['c20261117T000003-sample-0', 'fact-id fact-card'], ['(sample)', ''], ['build step', 'chip chip-info'], ['CPU 5% of a core', 'fact-measure']],
    'No card owns']);
  // Bug it catches (Board facts as parts): the issue was a chip with no link. It links to the issue in its project's
  // repository (the Health record of that project); a card with no issue has none.
  assert.deepEqual(Array.from(workNow(w).querySelectorAll('.work-head > .fact-id'), (e) => e.href || null), [`${P}/5`, `${P}/6`, null]);
  const left = workNow(w).querySelector('.work-left');
  assert.equal(left.querySelector('.work-stop code').textContent, 'kill 400 401', 'the leftovers name the command that stops them');
  assert.deepEqual(Array.from(workNow(w).querySelectorAll('.work-other li'), (li) => li.textContent),
    ['60% of a core  500  firefox', '20% of a core  501  node stray.js']);
  const moved = full();
  moved.panels.health.data.host.error = 'ssh: connection timed out';
  const before = el(w).dataset.renders;
  next(w, moved); // the live feed draws the panel again
  assert.notEqual(el(w).dataset.renders, before, 'the panel was drawn again');
  assert.ok(workNow(w).open && workNow(w).querySelectorAll('.work-group').length === 4, 'a redraw keeps it open with what it read');
  assert.equal(w.workAsks, 1, 'a redraw does not read the host again');
  workNow(w).querySelector('button').click();
  await settled();
  assert.equal(w.workAsks, 2, 'Read again reads the host again');
  w.workReply = { ok: false, status: 502, text: () => Promise.resolve('dashboard: devbox gave no work reading') };
  workNow(w).querySelector('button').click();
  await settled();
  assert.equal(workNow(w).querySelector('.work-state').textContent, 'The Board could not read the work now: dashboard: devbox gave no work reading',
    'a failed reading says so, and shows no machine as idle');
  assert.equal(workNow(w).querySelectorAll('.work-group').length, 0);
});
