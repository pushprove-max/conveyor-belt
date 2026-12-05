// SPDX-License-Identifier: Apache-2.0
// The Metrics panel on Control Tower v2's page (index.html), at Telemetry › Metrics & Projections.
// By running hour, against the owner's approved mockup (#1774, slice 3 of 4): given a record with metrics.rates,
// metrics.projection and toReset and the machine's limit projection, the panel draws the mockup's sections in its
// order, with its headings and the fixture's figures, for 24 hours and for 7 days (7 days open at first), with All
// numbers, the side-by-side table and the recent cards under them. An idle hour is a grey band in both trend charts
// and a grey cell in the grid, and a window with no running hour shows "—" with "no running hour yet".
// The Reviewers table: a row for each reviewer model and effort of the record's reviewerRates (the snapshot's,
// conveyor/lib/snapshot.sh reviewerrates()), with the figures as the part holds them.
// The tests use jsdom only (no browser). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, panel, deliver, full, cases, factText, countTiles } from './dashboard-view.helpers.mjs';
import { telemetryPage, shown } from './dashboard-view.ct2-helpers.mjs';
import { RATES } from '../../../hooks/fixtures/metrics-rates.mjs';

const test = cases(import.meta.url);
const HOUR = 3600000, DAYMS = 86400000;
// v2's page at Metrics & Projections with the data d; shown() throws when the view hides the Metrics panel.
function page(d) {
  const w = telemetryPage('metrics');
  deliver(w, d);
  shown(w, 'metrics');
  return w;
}

// One window of metrics.rates (conveyor/jq/metrics.jq rates()), its buckets n of `step` ms from `from`, the bucket
// numbers in `idle` with no running hour (null rates, as the snapshot gives them). The step times are those of 7 days
// times `f`, so each period's figures differ.
function windowOf({ n, step, from, idle, hours, runningHours, landed, usd, cph, uph, per, totals, byStep, prev, costly, after, f }) {
  const bk = (i, full) => (idle.includes(i) ? { runningHours: 0, cardsPerHour: null, usdPerHour: null, ...(full ? { perLandedUsd: null, cycleSec: null, firstReviewPass: null, blockRate: null } : {}) }
    : { runningHours: step / HOUR, cardsPerHour: cph, usdPerHour: uph, ...(full ? { perLandedUsd: per, cycleSec: totals.cycleSec.p50, firstReviewPass: totals.firstReviewPass, blockRate: totals.blockRate } : {}) });
  const st = (p50, p90) => ({ p50: p50 * f, p90: p90 * f });
  return {
    hours, runningHours, landed, usd, leftOut: 0, estimate: 0, cardsPerHour: cph, usdPerHour: uph, perLandedUsd: per, totals, byStep,
    stepSec: { slotWait: st(240, 780), build: st(960, 1920), review: st(420, 900), fix: st(540, 1680), tests: st(380, 960), landing: st(95, 420), toPush: st(210, 840), queue: st(7800, 9000) },
    landedAfter: after, costly, cardUsdLimit: 10,
    buckets: Array.from({ length: n }, (_, i) => ({ start: iso(from + i * step), ...bk(i, true) })),
    prev: { ...prev, buckets: Array.from({ length: n }, (_, i) => ({ start: iso(from - n * step + i * step), runningHours: step / HOUR, cardsPerHour: prev.cardsPerHour, usdPerHour: prev.usdPerHour })) },
  };
}
const modelsOf = (a, ta, b, tb) => ({ 'claude-opus-4-1': { usd: a, tokens: ta, estimate: 0, leftOut: 0, steps: ['build', 'fix'] }, 'gpt-5-codex': { usd: b, tokens: tb, estimate: 0, leftOut: 0, steps: ['review'] } });
const COSTLY = [{ card: 'c1-422', issue: 422, title: 'Orders: sort by date', state: 'landed', verdict: 'NO-GO', round: 3, reviews: 3, fixes: 2, rebuilds: 0, runs: 1, usdKnown: 8.91, notPriced: 0, estimate: 0 },
  { card: 'c1-417', issue: 417, title: 'Import: stream large files', state: 'landed', verdict: 'GO', round: 3, reviews: 1, fixes: 0, rebuilds: 1, runs: 1, usdKnown: 5, notPriced: 0, estimate: 0 }];
const D7 = () => windowOf({ n: 7, step: DAYMS, from: T0 - 6 * DAYMS, idle: [2], hours: 168, runningHours: 144, landed: 180, usd: 720, cph: 1.25, uph: 5, per: 4,
  totals: { cards: 200, landed: 180, blocked: 20, cycleSec: { p50: 2580, p90: 5820 }, firstReviewPass: 0.6, blockRate: 0.1, rebuildRate: 0.07, followupRate: 0.34, findingsPerCard: 2,
    blocks: { 'tests failed': 12, conflict: 8 }, perLanded: { usd: 4, byModel: modelsOf(3, 1.92e6, 1, 6.1e5) } },
  byStep: { build: { usd: 396, perLandedUsd: 2.2 }, review: { usd: 144, perLandedUsd: 0.8 }, judge: { usd: 36, perLandedUsd: 0.2 }, fix: { usd: 144, perLandedUsd: 0.8 } },
  prev: { hours: 168, runningHours: 150, landed: 150, usd: 600, leftOut: 0, estimate: 0, cardsPerHour: 1, usdPerHour: 4, perLandedUsd: 5,
    totals: { cycleSec: { p50: 2880, p90: 6000 }, firstReviewPass: 0.55, blockRate: 0.14, rebuildRate: 0.09, followupRate: 0.33, findingsPerCard: 2.3 },
    byStep: { build: { usd: 300, perLandedUsd: 2 }, review: { usd: 150, perLandedUsd: 1 }, judge: { usd: 30, perLandedUsd: 0.2 }, fix: { usd: 120, perLandedUsd: 1 } } },
  costly: COSTLY, after: { 1: 108, 2: 50, 3: 14, more: 8 }, f: 1 });
const H24 = () => windowOf({ n: 24, step: HOUR, from: T0 - 23 * HOUR, idle: [5, 6], hours: 24, runningHours: 22, landed: 33, usd: 132, cph: 1.5, uph: 6, per: 4,
  totals: { cards: 36, landed: 33, blocked: 3, cycleSec: { p50: 2460, p90: 5340 }, firstReviewPass: 0.64, blockRate: 0.09, rebuildRate: 0.06, followupRate: 0.31, findingsPerCard: 1.8,
    blocks: { 'tests failed': 2, 'visible change': 1 }, perLanded: { usd: 4, byModel: modelsOf(3.2, 2.1e6, 0.8, 4.4e5) } },
  byStep: { build: { usd: 66, perLandedUsd: 2 }, review: { usd: 33, perLandedUsd: 1 }, judge: { usd: 6.6, perLandedUsd: 0.2 }, fix: { usd: 26.4, perLandedUsd: 0.8 } },
  prev: { hours: 24, runningHours: 24, landed: 28.8, usd: 144, leftOut: 0, estimate: 0, cardsPerHour: 1.2, usdPerHour: 6, perLandedUsd: 5,
    totals: { cycleSec: { p50: 2640, p90: 6000 }, firstReviewPass: 0.58, blockRate: 0.12, rebuildRate: 0.06, followupRate: 0.36, findingsPerCard: 2.1 },
    byStep: { build: { usd: 72, perLandedUsd: 2.5 }, review: { usd: 36, perLandedUsd: 1 }, judge: { usd: 7.2, perLandedUsd: 0.2 }, fix: { usd: 28.8, perLandedUsd: 1 } } },
  // 33 landed, 32 of them after a review: one closed as already fixed landed with none.
  costly: COSTLY.slice(0, 1), after: { 1: 20, 2: 9, 3: 3, more: 0 }, f: 0.5 });
// The 7 days by hour, '2026-11-03' to the fixture's today '2026-11-09' (T0 is noon in the helpers' zone): one idle hour
// (5 Nov, 3:00), the hours after noon of today not come yet, every other hour 1 card landed.
const HEAT = () => ['03', '04', '05', '06', '07', '08', '09'].flatMap((dd) => Array.from({ length: 24 }, (_, hour) => {
  const day = `2026-11-${dd}`;
  if (dd === '09' && hour > 12) return { day, hour, landed: null, running: null };
  if (dd === '05' && hour === 3) return { day, hour, landed: 0, running: false };
  return { day, hour, landed: 1, running: true };
}));

function data() {
  const d = full(), m = d.panels.metrics.data, r = m.records[0];
  r.rates = { h24: H24(), d7: D7(), heat: HEAT() };
  r.projection = { queued: 9, queueEmptyHours: 6, queueEmptyAt: iso(T0 + 6 * HOUR), dayUsd: 84.1, dayUsdAtMidnight: 156.1, yesterdayUsd: 139.6, limitPts24h: 7 };
  r.toReset = { cards: 114, usd: 456 };
  m.limitProjection = { ptsPerHour: 0.31, projectedPct: 85.6, hoursToReset: 76 };
  m.limitHistory = [{ at: iso(T0 - 90 * HOUR), pct: 0 }, { at: iso(T0 - HOUR), pct: 62 }];
  m.compare = { projects: [{ repo: 'sample', landed: 180, leadSec: 9000, usd: 720, usdLeftOut: 0, usdEstimate: 0 }], machine: { landed: 180, leadSec: 9000, usd: 720, usdLeftOut: 0, usdEstimate: 0 } };
  return d;
}

const body = (w) => panel(w, 'metrics').querySelector('.panel-body');
const text = (el) => (el ? el.textContent.replace(/\s+/g, ' ').trim() : null);
// Each child of el as words, its count tiles and measures read as said (factText): ['180 landed', 'Cost $720.00'].
const said = (el) => Array.from(el.children, (c) => factText(c).replace(/\s+/g, ' ').trim());
const headings = (w) => Array.from(body(w).querySelectorAll('figcaption.group-title, p.group-title'), text);
const tileOf = (w, k) => { const t = body(w).querySelector(`[data-tile="${k}"]`); return t && [text(t.querySelector('.num')), text(t.querySelector('.tile-sub')), text(t.querySelector('.delta'))]; };
const chartOf = (w, k) => body(w).querySelector(`[data-chart="${k}"]`);
const rowsOf = (w, k) => Array.from(chartOf(w, k).querySelectorAll('tbody tr'), (tr) => Array.from(tr.children, text));
const periodTab = (w, name) => Array.from(panel(w, 'metrics').querySelectorAll('.metrics-period .metrics-tab')).find((b) => b.textContent === name);

const SECTIONS = (bucket) => ['Previous period', `Cards landed, ${bucket}`, `Cost, ${bucket}`, 'Cost by step', 'Time in each step, per landed card', 'Per landed card, by model', 'By project',
  'Reviews to land', 'Quality and rework', 'Why cards were blocked', 'When cards land, last 7 days by hour (idle hours grey)', 'Slots in use today, by hour',
  'Projection, at the rate per running hour of the last 24 hours', 'Most costly cards in the period'];
// The parts that do not follow the period: the projection (at the 24 hours' rates), the grid and today's slots.
function samePerPeriod(w) {
  assert.deepEqual(['queue', 'midnight', 'limit', 'reset'].map((k) => tileOf(w, k)), [
    ['about 6 h 00 min', '9 queued issues at 1.50 cards a running hour', 'around 6:00 PM today'],
    ['about $156.10', '$84.10 now, at $6.00 a running hour', 'yesterday: $139.60'],
    ['about 86%', '62% now, +0.31 pts a running hour, reset in 3 d 4 h', 'stays under 90%'],
    ['about 114', 'at 1.50 cards a running hour for 76 hours', 'about $456.00 at list prices']]);
  assert.match(text(chartOf(w, 'projection')), /The projection counts every hour to come as a running hour\./);
  // 7 × 24 hours, less the 11 not come yet and the 1 idle: 156 hours with 1 landed.
  assert.equal(chartOf(w, 'heat').querySelectorAll('rect.fill-s1').length, 156);
  assert.equal(chartOf(w, 'heat').querySelectorAll('svg')[1].getAttribute('aria-label'), 'Mean slots in use by hour today, cap 4: 0:00 3, 5:00 0.5, 9:00 2');
}

// The figures of each section for one period: each differs between the two periods, so a section that draws the
// other period's window fails here.
const FIGURES = {
  d7: {
    tab: '7 days', sum: ['180 landed', 'Cost $720.00', 'Period last 7 days', 'Running 144 h of 168 h'], bucket: 'average per running hour, by day', bars: 6, avg: 'avg 1.25',
    usd: /average \$5\.00, previous 7 days \$4\.00/,
    tiles: [['1.25', '180 landed in 144 running hours', '▲ up 0.25 (25%) vs previous 7 days'],
      ['$5.00', '$720.00 in 144 running hours', '▲ up $1.00 (25%) vs previous 7 days'],
      ['$4.00', '$720.00 over 180 landed cards', '▼ down $1.00 (20%) vs previous 7 days'],
      ['43 min', '90th: 1 h 37 min', '▼ down 5 min (10%) vs previous 7 days'],
      ['60%', null, '▲ up 5 pts (9%) vs previous 7 days'],
      ['10%', '20 cards blocked', '▼ down 4 pts (29%) vs previous 7 days']],
    steps: [['Build', '$396.00', '55%', '$2.20', '▲ $0.20'], ['Review', '$144.00', '20%', '$0.80', '▼ $0.20'], ['Judge', '$36.00', '5%', '$0.20', '= same'], ['Fix', '$144.00', '20%', '$0.80', '▼ $0.20']],
    times: ['Slot wait4 min · 13 min', 'Build16 min · 32 min'], queue: /an issue waited 2 h 10 min in the queue \(median\)/,
    models: [['$3.00', '1.9M', '75%'], ['$1.00', '610k', '25%']], projects: [['sample', '1.25', '$5.00', '$4.00']],
    after: '60% of the landed cards landed after one review.', afterBars: ['108', '50', '14', '8'],
    quality: [['Passed first review', '60%', '▲ from 55%'], ['Rebuild rate', '7%', '▼ from 9%'], ['Follow-up rate', '34%', '▲ from 33%'], ['Findings per card', '2.0', '▼ from 2.3']],
    blocks: ['tests failed 12 (60%)', 'conflict 8 (40%)'],
    costly: [[['#422', 'Orders: sort by date', '$8.91'], ['changes asked', 'Round 3', '3 reviews', '2 fixes', 'Card limit 89% of $10.00']],
      [['#417', 'Import: stream large files', '$5.00'], ['passed', 'Round 3', '1 rebuild', 'Card limit 50% of $10.00']]],
  },
  h24: {
    tab: '24 hours', sum: ['33 landed', 'Cost $132.00', 'Period last 24 hours', 'Running 22 h of 24 h'], bucket: 'per running hour', bars: 22, avg: 'avg 1.50',
    usd: /average \$6\.00, previous 24 hours \$6\.00/,
    tiles: [['1.50', '33 landed in 22 running hours', '▲ up 0.30 (25%) vs previous 24 hours'],
      ['$6.00', '$132.00 in 22 running hours', '= same as previous 24 hours'],
      ['$4.00', '$132.00 over 33 landed cards', '▼ down $1.00 (20%) vs previous 24 hours'],
      ['41 min', '90th: 1 h 29 min', '▼ down 3 min (7%) vs previous 24 hours'],
      ['64%', null, '▲ up 6 pts (10%) vs previous 24 hours'],
      ['9%', '3 cards blocked', '▼ down 3 pts (25%) vs previous 24 hours']],
    steps: [['Build', '$66.00', '50%', '$2.00', '▼ $0.50'], ['Review', '$33.00', '25%', '$1.00', '= same'], ['Judge', '$6.60', '5%', '$0.20', '= same'], ['Fix', '$26.40', '20%', '$0.80', '▼ $0.20']],
    times: ['Slot wait2 min · 6 min', 'Build8 min · 16 min'], queue: /an issue waited 1 h 05 min in the queue \(median\)/,
    models: [['$3.20', '2.1M', '80%'], ['$0.80', '440k', '20%']], projects: [['sample', '1.50', '$6.00', '$4.00']],
    // 20 of the 33 landings: the one with no review counts in the whole.
    after: '60.6% of the landed cards landed after one review. 1 landed with no review.', afterBars: ['20', '9', '3', '0'],
    quality: [['Passed first review', '64%', '▲ from 58%'], ['Rebuild rate', '6%', '= same'], ['Follow-up rate', '31%', '▼ from 36%'], ['Findings per card', '1.8', '▼ from 2.1']],
    blocks: ['tests failed 2 (67%)', 'visible change 1 (33%)'],
    costly: [[['#422', 'Orders: sort by date', '$8.91'], ['changes asked', 'Round 3', '3 reviews', '2 fixes', 'Card limit 89% of $10.00']]],
  },
};
function figures(w, e) {
  assert.equal(periodTab(w, e.tab).getAttribute('aria-selected'), 'true', `${e.tab} is open`);
  // The period's figures as parts (#2957): each read as words, the landed a green tile, the running hours with a bar.
  const sum = panel(w, 'metrics').querySelector('.metrics-sum');
  assert.deepEqual(said(sum), e.sum);
  assert.ok(sum.querySelector('.fact-count').classList.contains('fact-ok') && sum.querySelector('.fact-share .fact-bar'), sum.outerHTML);
  assert.deepEqual(headings(w), SECTIONS(e.bucket));
  assert.deepEqual(['rate', 'burn', 'cost', 'cycle', 'go', 'block'].map((k) => tileOf(w, k)), e.tiles);
  assert.equal(chartOf(w, 'cards').querySelectorAll('g.bar rect.fill-s1').length, e.bars, 'a bar for each running bucket');
  assert.equal(Array.from(chartOf(w, 'cards').querySelectorAll('text'), text).find((t) => t.startsWith('avg')), e.avg, 'the average as the tile gives it');
  assert.match(chartOf(w, 'usd').querySelector('svg').getAttribute('aria-label'), e.usd);
  assert.deepEqual(rowsOf(w, 'steps'), e.steps);
  assert.equal(chartOf(w, 'steps').querySelectorAll('.segbar span').length, 4);
  assert.deepEqual(Array.from(chartOf(w, 'times').querySelectorAll('.hbar'), text).slice(0, 2), e.times);
  assert.match(text(chartOf(w, 'times')), e.queue);
  assert.deepEqual(rowsOf(w, 'models').map((r) => r.slice(1)), e.models);
  assert.deepEqual(rowsOf(w, 'projects'), e.projects);
  assert.equal(text(chartOf(w, 'after').querySelector('.foot')), e.after);
  // The count over each bar of Reviews to land (1, 2, 3, more): the foot uses only the first, so counts swapped
  // between the bars of 2 and 3 reviews satisfy the foot and fail here.
  assert.deepEqual(Array.from(chartOf(w, 'after').querySelectorAll('g.bar text.count'), text), e.afterBars, `${e.tab}: the count of each bar of Reviews to land`);
  assert.deepEqual(rowsOf(w, 'quality'), e.quality);
  assert.deepEqual(Array.from(chartOf(w, 'quality').querySelectorAll('.legend li'), text), e.blocks);
  const parts = (el) => Array.from(el.children, text);
  assert.deepEqual(Array.from(chartOf(w, 'costly').querySelectorAll('li.row'), (li) => [parts(li.querySelector('.row-main')), said(li.querySelector('.row-meta'))]), e.costly);
  samePerPeriod(w);
}

// Bug it catches: the panel kept its four 7-day tiles and charts and drew none of the mockup's sections, or drew them
// out of the mockup's order, with other headings, figures other than the snapshot's, or the 24 hours' figures under
// 7 days. 7 days is open at first; 24 hours redraws every section from h24. All numbers, the side-by-side table and
// the recent cards stay under the sections.
test('v2 metrics by running hour: the mockup\'s sections in order with the fixture\'s figures, 7 days then 24 hours', () => {
  const w = page(data());
  assert.equal(periodTab(w, '24 hours').getAttribute('aria-selected'), 'false', '7 days is open at first');
  figures(w, FIGURES.d7);
  const kids = Array.from(body(w).children), at = (sel) => kids.findIndex((k) => k.matches(sel));
  assert.ok(at('.metric-tiles') === 0 && at('.metric-tiles') < at('details.metrics-all') && at('details.metrics-all') < at('.metrics-scroll')
    && at('.metrics-scroll') < at('h3.group-title'), `the tiles first; All numbers, the side-by-side table and Recent cards under the sections: ${kids.map((k) => k.className || k.tagName).join(', ')}`);
  const tile = (k) => body(w).querySelector(`[data-tile="${k}"]`);
  assert.ok(tile('rate').classList.contains('lead') && tile('burn').classList.contains('lead'), 'the two rates are the lead tiles');
  assert.ok(tile('rate').querySelector('.delta').classList.contains('good') && tile('cost').querySelector('.delta').classList.contains('good')
    && tile('block').querySelector('.delta').classList.contains('good'), 'more cards, a cheaper card and fewer blocks are green');
  const burn = tile('burn').querySelector('.delta');
  assert.ok(!burn.classList.contains('good') && !burn.classList.contains('bad'), 'the change of cost per running hour has no colour');
  const costly = Array.from(chartOf(w, 'costly').querySelectorAll('li.row'));
  // Catches a card limit whose share is a bar apart from its measure (#2957): the bar is the measure's own.
  const bar = (li) => li.querySelector('.row-meta .fact-measure.fact-share .fact-fill');
  assert.ok(costly.every(bar) && !costly.some((li) => li.querySelector('.meter')), 'each card limit is a measure with its own bar');
  assert.ok(bar(costly[0]).classList.contains('hot') && !bar(costly[1]).classList.contains('hot'),
    'the bar turns to the warning colour at 80% of the card limit');
  assert.equal(bar(costly[0]).style.width, '89%', 'the bar shows the card\'s share of the limit');

  periodTab(w, '24 hours').click();
  figures(w, FIGURES.h24);
});

// Bug it catches (#2957): All numbers said "Cards ended: 12 (8 landed, 4 blocked)" and "Block rate 33.3%: 2 tests
// failed, 1 conflict" as strings, so the landed and blocked counts had no colour and the reader had to know their
// order. Each count is a count tile: the total plain, landed green, blocked red, a blocked 0 dim; the block rate a
// measure with a tile for each reason, or "none" with no reason. A share (the block rate, the cards at once of the
// most) is a measure with its bar: without the bar the reader must read the percent alone.
test('v2 metrics: All numbers shows Cards ended as count tiles, landed green and blocked red, and Block rate with a tile a reason', () => {
  const d = data(), r = d.panels.metrics.data.records[0];
  r.week = { ...r.week, cards: 12, landed: 8, blocked: 4, blockRate: 0.333, blocks: { 'tests failed': 2, conflict: 1 } };
  r.today = { ...r.week, cards: 3, landed: 3, blocked: 0, blockRate: 0, blocks: {} };
  const w = page(d);
  const row = (label) => Array.from(body(w).querySelectorAll('details.metrics-all tbody tr')).find((tr) => tr.querySelector('th').textContent === label);
  const [, today, week] = row('Cards ended').cells;
  assert.deepEqual(countTiles(week), ['12 cards ended', '8 landed', '4 blocked'], week.outerHTML);
  assert.deepEqual(Array.from(week.querySelectorAll('.fact-count'), (t) => t.className), ['fact-count', 'fact-count fact-ok', 'fact-count fact-bad'], 'landed green, blocked red');
  assert.equal(today.querySelectorAll('.fact-count')[2].className, 'fact-count fact-bad fact-zero', 'no card blocked today: the red tile is dim');
  const [, noBlocks, blocks] = row('Block rate').cells;
  const bar = (el) => el.querySelector('.fact-share .fact-fill') && el.querySelector('.fact-share .fact-fill').style.width;
  assert.deepEqual([factText(blocks.querySelector('.fact-measure')).trim(), bar(blocks), countTiles(blocks)], ['Block rate 33.3%', '33%', ['2 tests failed', '1 conflict']], blocks.outerHTML);
  assert.deepEqual([factText(noBlocks.querySelector('.fact-measure')).trim(), bar(noBlocks), countTiles(noBlocks), noBlocks.querySelector('.fact-row > :last-child').textContent],
    ['Block rate 0%', '0%', [], 'none'], 'no reason: the rate, an empty bar and "none"');
  const [, , atOnce] = row('Cards at once').cells;
  assert.deepEqual([factText(atOnce.querySelector('.fact-share')).trim(), bar(atOnce)], ['Of the most, on average 43.8%', '44%'], atOnce.outerHTML);
});

// Bug it catches (#2957 review): a card's and a step's findings were one measure "Findings 2 P1, 1 P2", and Per
// landed card put its steps left out inside the Cost and Tokens values "$4.50 (2 steps not priced, left out)": two
// facts in one value. Each is now a count tile of its own. Also: a failed test step's chip was yellow, where the
// Board's facts draw a failed state red, and a costly card with no verdict showed its state blocked grey.
test('v2 metrics: findings and the steps a figure leaves out are count tiles, and a failed step is red', () => {
  const d = data(), r = d.panels.metrics.data.records[0];
  r.rates.d7.costly = [{ ...COSTLY[0], verdict: null, state: 'blocked' }];
  r.week ={ ...r.week, perLanded: { usd: 4.5, tokens: 2250000, leftOut: 2, tokensLeftOut: 1, byModel: { 'claude-sonnet-5-5': { usd: 3, tokens: 1500000, leftOut: 1, tokensLeftOut: 0 } } } };
  const w = page(d);
  const row = (label) => Array.from(body(w).querySelectorAll('details.metrics-all tbody tr')).find((tr) => tr.querySelector('th').textContent === label);
  const values = (el) => Array.from(el.querySelectorAll('.fact-measure'), (m) => factText(m).trim());
  const [, , per] = row('Per landed card').cells, [, , byModel] = row('Per landed card, by model').cells;
  assert.deepEqual([values(per), countTiles(per)], [['Cost $4.50', 'Tokens 2.3M'], ['2 steps not priced, left out', '1 step with usage not read, left out']], per.outerHTML);
  assert.deepEqual([values(byModel), countTiles(byModel)], [['Cost $3.00', 'Tokens 1.5M'], ['1 step not priced, left out']], byModel.outerHTML);
  const card = Array.from(body(w).querySelectorAll('table.recent-cards > tbody > tr')).find((tr) => tr.textContent.includes('Landed one'));
  const findings = (el) => Array.from(el.querySelectorAll('.fact-row')).find((f) => f.querySelector(':scope > .stat-label') && f.querySelector(':scope > .stat-label').textContent === 'Findings');
  assert.deepEqual(countTiles(findings(card.querySelector('.row-meta'))), ['2 P1', '1 P2'], card.outerHTML);
  assert.deepEqual(countTiles(findings(card.querySelector('li[data-key="step:review"]'))), ['2 P1', '1 P2'], 'the review step');
  assert.equal(card.querySelector('li[data-key="step:test"] > .chip').className, 'chip chip-bad', 'a failed step is red');
  const costly = chartOf(w, 'costly').querySelector('li.row .row-meta > .chip');
  assert.deepEqual([costly.textContent, costly.className], ['blocked', 'chip chip-bad'], 'a blocked costly card is red');
});

// Bug it catches: the tiles' sparklines were read by no test, so a tile wrapper that drew none, or one with its class,
// preserveAspectRatio or aria-label lost, passed. Each of the six tiles has its sparkline, one value a bucket, in either period.
test('v2 metrics by running hour: each period tile has its sparkline, its class, its aspect and its label', () => {
  const w = page(data());
  const TILES = [['rate', 'spark s1', 'Cards per running hour'], ['burn', 'spark s2', 'Cost per running hour'], ['cost', 'spark s2', 'Cost per landed card'],
    ['cycle', 'spark', 'Cycle time'], ['go', 'spark', 'Passed first review'], ['block', 'spark', 'Block rate']];
  const sparks = (period, n) => TILES.forEach(([k, cls, label]) => {
    const svg = body(w).querySelector(`[data-tile="${k}"] svg`), what = `the ${period} tile ${k}`;
    assert.ok(svg, `${what} has a sparkline`);
    assert.equal(svg.getAttribute('class'), cls, `${what}: its class`);
    assert.equal(svg.getAttribute('preserveAspectRatio'), 'none', `${what}: preserveAspectRatio`);
    const aria = svg.getAttribute('aria-label') || '';
    assert.ok(aria.startsWith(`${label}, last ${period}: `), `${what}: its aria-label names it and the period: ${aria}`);
    assert.equal(aria.slice(`${label}, last ${period}: `.length).split(', ').length, n, `${what}: one value a bucket: ${aria}`);
  });
  sparks('7 days', 7);
  periodTab(w, '24 hours').click();
  sparks('24 hours', 24);
});

// Bug it catches: Most costly cards drew its rows as a .rows list, which the panel's length control counts as its own
// rows: with five recent cards and two costly ones, the panel cut itself at the costly cards and said "5 of 7".
test('v2 metrics by running hour: Most costly cards are not counted as rows of the panel\'s length', () => {
  const d = data(), m = d.panels.metrics.data;
  [11, 12, 13].forEach((n) => m.cards.push({ ...m.cards[0], card: `c6-${n}`, issue: n, title: `Landed ${n}` }));
  const w = page(d);
  assert.equal(chartOf(w, 'costly').querySelectorAll('li.row').length, 2, 'the fixture has two costly cards');
  assert.equal(body(w).classList.contains('scrolls'), false, 'five recent cards fit the default length of five');
  assert.equal(panel(w, 'metrics').querySelector('.panel-foot').hidden, true, 'no "5 of 7" foot');
  assert.equal(body(w).querySelectorAll('.recent-cards > tbody > tr').length, 5, 'the five recent cards are the rows');
});

// Bug it catches: the live Passed first review tile set only title, and the Board opens a tip on a tap only for
// data-tip, so a phone never saw the rule, in 7 days or 24 hours.
test('v2 metrics by running hour: a tap on the Passed first review tile label opens its tip, in either period', () => {
  const w = page(data());
  const tip = 'A first review counts as passed when the judge accepted none of its findings.';
  const open = () => { const b = w.document.getElementById('tip'); return b && !b.hidden ? b.textContent : null; };
  for (const p of ['7 days', '24 hours']) {
    periodTab(w, p).click();
    w.document.body.click();
    assert.equal(open(), null, `${p}: no tip open before the tap`);
    body(w).querySelector('[data-tile="go"] .figure-label').click();
    assert.equal(open(), tip, `${p}: a tap on the Passed first review tile label opens its tip`);
  }
});

// Bug it catches: with no Recent cards list (a snapshot with no measurements per card gives cards: null; or none
// landed: []), the panel's length control counted the sections as its rows and cut the panel after five of them.
function noRecentCards(cards) {
  const d = data();
  d.panels.metrics.data.cards = cards;
  const w = page(d);
  const p = panel(w, 'metrics'), what = `cards: ${JSON.stringify(cards)}`;
  assert.deepEqual(headings(w), SECTIONS('average per running hour, by day'), `${what}: every section is drawn`);
  assert.equal(body(w).querySelector('h3.group-title'), null, `${what}: no Recent cards list`);
  assert.equal(body(w).classList.contains('scrolls'), false, `${what}: the panel is not cut`);
  assert.equal(p.dataset.rows, '0', `${what}: the sections are not counted as rows`);
  assert.equal(p.querySelector('.panel-foot').hidden, true, `${what}: no "5 of N" foot`);
}
test('v2 metrics by running hour: with no measurements per card (cards: null) the sections are not rows of the panel\'s length', () => noRecentCards(null));
test('v2 metrics by running hour: with no recent cards (cards: []) the sections are not rows of the panel\'s length', () => noRecentCards([]));

// Bug it catches: an idle hour (no step ran, no card landed) drew as a bar or a point of 0, as if the loop had run and
// done nothing, or was left out of the grid; and a period with no running hour gave a rate of 0 or NaN in place of
// "—" with "no running hour yet".
test('v2 metrics by running hour: an idle hour is a grey band in both trend charts and a grey cell in the grid; no running hour is "—"', () => {
  const d = data(), r = d.panels.metrics.data.records[0];
  const w = page(d);
  const bands = (k) => Array.from(chartOf(w, k).querySelectorAll('rect.paused'), (b) => Number(b.getAttribute('x')));
  // 7 days: day 3 of 7 (index 2) idle; the band is the bucket's own column (40 + 2 × 468/7).
  for (const k of ['cards', 'usd']) assert.deepEqual(bands(k).map((x) => Math.round(x)), [174], `the idle day is the one grey band of ${k}`);
  assert.match(text(chartOf(w, 'cards').querySelector('g.idle title')), /idle, no step ran and no card landed/);
  const idle = Array.from(chartOf(w, 'heat').querySelectorAll('rect.paused'), text);
  assert.deepEqual(idle, ['Thu 3:00: idle, no step ran and no card landed'], 'the one idle hour of the 7 days is the one grey cell');
  assert.equal(chartOf(w, 'heat').querySelectorAll('rect.heat-later').length, 11, 'the 11 hours of today not come yet have a dashed outline');
  periodTab(w, '24 hours').click();
  for (const k of ['cards', 'usd']) assert.equal(bands(k).length, 2, `the two idle hours of the 24 are grey bands of ${k}`);

  // A record with no running hour in the 24 hours.
  r.rates.h24 = { ...r.rates.h24, runningHours: 0, landed: 0, usd: 0, cardsPerHour: null, usdPerHour: null, perLandedUsd: null,
    totals: { cards: 0, landed: 0, blocked: 0, cycleSec: { p50: null, p90: null }, firstReviewPass: null, blockRate: null },
    buckets: r.rates.h24.buckets.map((b) => ({ ...b, runningHours: 0, cardsPerHour: null, usdPerHour: null, perLandedUsd: null, cycleSec: null, firstReviewPass: null, blockRate: null })) };
  const u = page(d);
  Array.from(panel(u, 'metrics').querySelectorAll('.metrics-period .metrics-tab')).find((b) => b.textContent === '24 hours').click();
  for (const k of ['rate', 'burn', 'cost', 'cycle']) {
    const t = body(u).querySelector(`[data-tile="${k}"]`);
    assert.deepEqual([text(t.querySelector('.num')), text(t.querySelector('.tile-sub'))], ['—', 'no running hour yet'], `the ${k} tile with no running hour`);
  }
  assert.equal(chartOf(u, 'cards').querySelectorAll('rect.paused').length, 24, 'every hour of the 24 is a grey band');
  assert.equal(chartOf(u, 'cards').querySelectorAll('g.bar').length, 0, 'no bar is drawn for an idle hour');
});

// Bug it catches: with two Conveyors, By project left out the one whose snapshot has no rates (or gave it the other's
// figures), the tab of that one kept the period switch of the other, and a weekly limit not read drew a chart of
// nothing or "NaN%".
test('v2 metrics by running hour: two projects, one with no rates, and a weekly limit not read', () => {
  const d = data(), m = d.panels.metrics.data;
  m.records.push({ ...m.records[0], repo: 'second', rates: null, projection: null, toReset: { cards: null, usd: null } });
  m.cards.forEach((c) => { c.repo = 'sample'; });
  m.limitHistory = [];
  m.records[0].toReset = { cards: null, usd: null };
  m.limitProjection = { ptsPerHour: null, projectedPct: null, hoursToReset: null };
  const w = page(d);
  assert.deepEqual(rowsOf(w, 'projects'), [['sample', '1.25', '$5.00', '$4.00'], ['second', '—', '—', '—']]);
  const limit = body(w).querySelector('[data-tile="limit"]');
  assert.deepEqual([text(limit.querySelector('.num')), text(limit.querySelector('.tile-sub'))], ['—', 'the weekly limit was not read']);
  // With cards landing at 1.50 an hour, the reset not read is what leaves Cards before the reset unknown.
  const reset = body(w).querySelector('[data-tile="reset"]');
  assert.deepEqual([text(reset.querySelector('.num')), text(reset.querySelector('.tile-sub'))], ['—', 'the weekly limit was not read']);
  assert.equal(chartOf(w, 'projection').querySelector('.limit-chart svg'), null, 'no limit chart with no reading');
  Array.from(body(w).querySelectorAll('.metrics-tab')).find((b) => b.dataset.repo === 'second').click();
  assert.equal(panel(w, 'metrics').querySelector('.metrics-period'), null, 'the project with no rates has no period switch');
  assert.ok(body(w).querySelector('[data-tile="landed"]') && !body(w).querySelector('[data-chart="steps"]'), 'and its older tiles');
});

// Bug it catches: a snapshot from an engine with no metrics.rates drew empty sections or a period switch with
// nothing under it; it keeps the panel's tiles and charts of the 7 days.
test('v2 metrics by running hour: a record with no rates has no sections and no period switch', () => {
  const w = page(full());
  assert.equal(panel(w, 'metrics').querySelector('.metrics-period'), null);
  assert.ok(body(w).querySelector('[data-tile="landed"]') && !body(w).querySelector('[data-chart="steps"]'), 'the older tiles, and none of the sections');
});

// The shared fixture of the Board, the /units pane and the Desktop view (hooks/fixtures/metrics-rates.mjs) in the first record.
function shared(edit = (r) => r) {
  const d = data();
  d.panels.metrics.data.records[0].rates = edit({ ...structuredClone(RATES), heat: [] });
  return page(d);
}
// Bug it catches (#2045): the panel gave each figure's change on the period before but not the figure itself, so the
// owner could not read what the 24 hours or the 7 days before had been; or it gave the other period's figures.
test('v2 metrics by running hour: Previous period gives each figure beside its figure of the period before, 4 and 2 landed', () => {
  const w = shared();
  periodTab(w, '24 hours').click();
  const heads = Array.from(chartOf(w, 'previous').querySelectorAll('thead th'), text);
  assert.deepEqual(heads, ['Figure', 'Last 24 hours', 'Previous 24 hours'], 'the head names the two periods');
  assert.deepEqual(rowsOf(w, 'previous'), [['Cards landed', '4', '2'], ['Running hours', '8', '6'], ['Cards per running hour', '0.50', '0.33'],
    ['Dollars', '$20.00', '$14.00'], ['Cost per running hour', '$2.50', '$2.33'], ['Cost per landed card', '$5.00', '$7.00'],
    ['Cycle time, median', '50 min', '1 h 10 min'], ['Cycle time, 90th percentile', '1 h 50 min', '2 h 20 min'],
    ['Passed first review', '75%', '50%'], ['Block rate', '20%', '33.3%']], 'the 24 hours of the shared fixture');
  periodTab(w, '7 days').click();
  assert.deepEqual(rowsOf(w, 'previous').slice(0, 2), [['Cards landed', '30', '24'], ['Running hours', '40', '36']], 'the 7 days of the shared fixture');
  // The parts the /units pane and the Desktop view give too, with the numbers their tests check for this fixture.
  periodTab(w, '24 hours').click();
  assert.deepEqual(rowsOf(w, 'steps').map((r) => r.slice(0, 4)), [['Build', '$12.00', '60%', '$3.00'], ['Review', '$4.00', '20%', '$1.00'],
    ['Judge', '$2.00', '10%', '$0.50'], ['Fix', '$2.00', '10%', '$0.50']]);
  assert.deepEqual(Array.from(chartOf(w, 'times').querySelectorAll('.hbar'), text).slice(0, 2), ['Slot wait2 min · 10 min', 'Build15 min · 30 min']);
  assert.deepEqual(rowsOf(w, 'models').map((r) => r.slice(1)), [['$4.00', '1.5M', '80%'], ['$1.00', '400k', '20%']]);
  assert.deepEqual(Array.from(chartOf(w, 'models').querySelectorAll('tbody th .tile-sub'), text), ['build, fix', 'review'], 'each model\'s steps');
  // Bug it catches: By model and By project with heads other than the mockup's (M24206, M24225).
  assert.deepEqual(Array.from(chartOf(w, 'models').querySelectorAll('thead th'), text), ['Model + steps', 'Dollars', 'Tokens', 'Share']);
  assert.deepEqual(Array.from(chartOf(w, 'projects').querySelectorAll('thead th'), text), ['Project', 'Cards / run h', 'Cost / run h', 'Per card']);
  assert.deepEqual(rowsOf(w, 'projects'), [['sample', '0.50', '$2.50', '$5.00']]);
});

// Bug it catches: Previous period gave the dollars of a period with a step not priced as if they were the whole cost,
// where the cost tile says the step was left out.
test('v2 metrics by running hour: Previous period says when a period\'s dollars leave a step out', () => {
  const w = shared((r) => ({ ...r, h24: { ...r.h24, prev: { ...r.h24.prev, leftOut: 1 } } }));
  periodTab(w, '24 hours').click();
  assert.deepEqual(rowsOf(w, 'previous').filter((r) => ['Dollars', 'Cost per landed card'].includes(r[0])),
    [['Dollars', '$20.00', '$14.00 (1 step not priced, left out)'], ['Cost per landed card', '$5.00', '$7.00 (1 step not priced, left out)']], 'h24 prev with leftOut: 1');
});

// Bug it catches (#2045): a period with no landed card drew Time in each step as "—" with "not enough cards yet", where
// the /units pane and the Desktop view say "none" for the median and the 90th percentile.
test('v2 metrics by running hour: a period with no landed card shows none for Median and 90th percentile', () => {
  const w = shared((r) => ({ ...r, h24: { ...r.h24, landed: 0 } }));
  periodTab(w, '24 hours').click();
  assert.equal(text(chartOf(w, 'times').querySelector('.metric-none')), 'Median: none · 90th percentile: none', 'h24 with landed: 0');
  assert.equal(chartOf(w, 'times').querySelectorAll('.hbar').length, 0, 'no step bars with no landed card');
});

// ---- the Reviewers table ----
const reviewers = (w) => panel(w, 'metrics').querySelector('table.metrics-reviewers');
// A cell of count tiles (Declined by kind, #2957) reads as its tiles' words joined: '2 claim wrong, 1 rare case'.
const reviewerRows = (w) => Array.from(reviewers(w).querySelectorAll('tbody tr'), (tr) => [tr.dataset.key,
  ...Array.from(tr.children, (c) => (c.querySelector('.fact-count') ? countTiles(c).join(', ') : text(c)))]);
function withRates(rates) {
  const d = full();
  d.panels.metrics.data.records[0].reviewerRates = rates;
  // The pack names one reviewer model, so its row shows that display name (modelName()); the other shows its ID.
  d.panels.rules.data.prices = { ...d.panels.rules.data.prices, overrides: { 'claude-opus-5-5': { name: 'Opus 5.5' } } };
  return d;
}
const TWO = [
  { key: 'claude-opus-5-5/high', model: 'claude-opus-5-5', effort: 'high', reviews: 2, findings: 6, accepted: 3, declined: 2, outside: 1, declinedPct: 33, byKind: { 'rare case': 1, 'claim wrong': 2 } },
  { key: 'gpt-5.5-codex/', model: 'gpt-5.5-codex', effort: null, reviews: 1, findings: 0, accepted: 0, declined: 0, outside: 0, declinedPct: null, byKind: {} },
];

// Bug it catches: the Board had no view of the judge's rulings by reviewer, so a reviewer whose findings the judge
// mostly declines could not be seen. Each reviewer model is a row with its figures, its declined share and its kinds
// (most first); a share with no finding shows "—", never 0%.
test('v2 metrics: the Reviewers table has a row for each reviewer model with the figures of reviewerRates', () => {
  const w = page(withRates(TWO));
  assert.ok(reviewers(w), `no Reviewers table in the Metrics panel for reviewerRates ${JSON.stringify(TWO)}`);
  // Bugs it catches: a title other than the mockup's, and a populated table that no longer says archived cards are
  // left out of its figures (reviewerrates() reads the live records only), so a user reads them as all-time counts.
  assert.equal(text(reviewers(w).querySelector('caption')), 'Reviewers (30 days)', `the Reviewers caption for reviewerRates ${JSON.stringify(TWO)}`);
  assert.equal(text(reviewers(w).querySelector('tfoot')), 'What the judge did with the findings of each reviewer. Archived cards are left out.',
    `the Reviewers footnote for reviewerRates ${JSON.stringify(TWO)}`);
  assert.deepEqual(Array.from(reviewers(w).querySelectorAll('thead th'), text),
    ['Reviewer', 'Reviews', 'Findings', 'Accepted', 'Declined', 'Outside', 'Declined share', 'Declined by kind']);
  const rows = reviewerRows(w);
  assert.equal(rows.length, 2, `two reviewer models give two rows: ${JSON.stringify(rows)}`);
  // Bug it catches: a row that showed another reviewer's name, or no effort, beside the right figures.
  assert.deepEqual(rows[0], ['reviewer:claude-opus-5-5/high', 'Opus 5.5 · high', '2', '6', '3', '2', '1', '33%', '2 claim wrong, 1 rare case'],
    `the first reviewer's row for ${JSON.stringify(TWO[0])}`);
  assert.deepEqual(rows[1], ['reviewer:gpt-5.5-codex/', 'gpt-5.5-codex', '1', '0', '0', '0', '0', '—', '—'],
    `the second reviewer's row (no effort, no display name) for ${JSON.stringify(TWO[1])}`);
  // The phone layout labels each figure from its column (the stylesheet's ::before reads data-label).
  assert.deepEqual(Array.from(reviewers(w).querySelector('tbody tr').querySelectorAll('td'), (td) => td.dataset.label),
    ['Reviews', 'Findings', 'Accepted', 'Declined', 'Outside', 'Declined share', 'Declined by kind']);
});

// Bug it catches: an empty list (no judged review in 30 days) drew an empty table that reads as a failure to load,
// and a snapshot without reviewerRates (null, an older engine) drew a table of nothing.
test('v2 metrics: the Reviewers table says when no review was judged, and is not drawn without reviewerRates', () => {
  const w = page(withRates([]));
  assert.deepEqual(reviewerRows(w), [['none', 'No review the judge ruled on in the last 30 days, archived cards left out.']], 'reviewerRates [] gives the one row that says so');
  const v = page(withRates(null));
  assert.equal(reviewers(v), null, 'reviewerRates null draws no Reviewers table');
});
