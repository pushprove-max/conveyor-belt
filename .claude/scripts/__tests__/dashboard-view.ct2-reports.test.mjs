// SPDX-License-Identifier: Apache-2.0
// The report panels, as the Board user-experience audit asked (issue 413), on Control Tower v2's page (index.html) in
// jsdom: Metrics' trends carry their numbers (UX41), at Telemetry > Metrics & Projections. The old Board's phone
// default (UX26: Lanes, Cost and Metrics start as their headings on its Overview grid) is not on v2, where each report
// is its own view and the view opens it. No test lays the page out in a browser. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { iso, T0, P, CARD_METRICS, METRIC_TOTALS, panel, deliver, full, cases, factText, countTiles } from './dashboard-view.helpers.mjs';
import { v2, shown, telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Metrics & Projections with the data d; shown() throws when the view hides the Metrics panel.
function page(d) {
  const w = telemetryPage('metrics');
  deliver(w, d);
  shown(w, 'metrics');
  return w;
}

// ---- UX41: Metrics' trends with their numbers ----
const tileOf = (w, k) => panel(w, 'metrics').querySelector(`[data-tile="${k}"]`);
const chartOf = (w, k) => panel(w, 'metrics').querySelector(`[data-chart="${k}"]`);
const deltas = (w) => ['landed', 'cycle', 'go', 'cost'].map((k) => tileOf(w, k).querySelector('.delta'));

// Bug it catches: on a Conveyor with no earlier week one tile said "▲ up 326 vs previous 7 days" (the whole week counted
// as a rise) while the other three said "—". The 7 days before ended no card: every tile says there is no earlier
// week, uncoloured. A previous week not read at all is still "—".
test('v2 Metrics: with no earlier week, every tile says "no earlier week to compare", never a rise of the whole week', () => {
  const data = full(), r = data.panels.metrics.data.records[0];
  r.week = { ...r.week, landed: 326, cards: 330 };
  r.prev = { ...METRIC_TOTALS, cards: 0, landed: 0, blocked: 0, cycleSec: { p50: null, p90: null }, firstReviewPass: null, perLanded: null };
  const w = page(data);
  for (const d of deltas(w)) {
    assert.equal(d.textContent, 'no earlier week to compare');
    assert.ok(!d.classList.contains('good') && !d.classList.contains('bad'), 'neither better nor worse');
  }
  assert.doesNotMatch(panel(w, 'metrics').textContent, /up 326/);
  const unread = full();
  unread.panels.metrics.data.records[0].prev = null;
  const u = page(unread);
  assert.deepEqual(deltas(u).map((d) => d.textContent), Array(4).fill('— vs previous 7 days'), 'a week not read is a dash');
});

// Bug it catches: the bar chart of landed and blocked per day had day names but no counts, and the cycle-time chart had
// only its two ends. Each day's bar carries its landed count and, when any, "+" its blocked count, over the bar; each
// cycle-time bar its number of cards.
test('v2 Metrics: each bar carries its count, over the bar', () => {
  const data = full();
  data.panels.metrics.data.cards.push(...[1200, 3000].map((c, i) => ({ repo: 'sample', card: `c9-${40 + i}`, issue: 40 + i, title: `Quick ${i}`, url: `${P}/${40 + i}`, state: 'landed', at: iso(T0 - 9000000 - i * 60000),
    metrics: { ...CARD_METRICS, cycleSec: c } })));
  const w = page(data);
  const bars = Array.from(chartOf(w, 'days').querySelectorAll('g.bar'));
  // The days: 1 landed; none; 2 and 1 blocked; 1; 1; 1 blocked; 2 and 2 blocked.
  assert.deepEqual(bars.map((g) => g.querySelector('text.count').textContent), ['1', '0', '2 +1', '1', '1', '0 +1', '2 +2']);
  for (const g of bars) {
    const y = Number(g.querySelector('text.count').getAttribute('y')), tops = Array.from(g.querySelectorAll('rect:not(.hit)'), (r) => Number(r.getAttribute('y')));
    assert.ok(tops.every((t) => y < t) && y > 0, `the count sits over its bar, inside the chart: ${y} over ${tops}`);
  }
  assert.equal(bars[6].querySelector('text.count .fill-blocked').textContent, ' +2', 'the blocked count in the blocked colour');
  // The cycle times (20, 36 and 50 min): each drawn bar its count, and the counts are the bins' own.
  const cyc = Array.from(chartOf(w, 'cycle').querySelectorAll('g.bar')).filter((g) => g.querySelector('rect.fill-s1'));
  assert.deepEqual(cyc.map((g) => g.querySelector('text.count').textContent), ['1', '1', '1']);
  assert.deepEqual(cyc.map((g) => g.querySelector('title').textContent.replace(/^.*: (\d+) cards?$/, '$1')), ['1', '1', '1']);
});

// Bug it catches: a restarted card showed its last run's price only. Its metrics, as the snapshot gives them for a
// first run of $1.20 (retried) and a second of $0.80 (engine case metricsruns), show the issue's $2.00 and 3 reviews,
// its fixes and test runs over both runs, "2 runs" and the run's own $0.80 as "this run"; its cost row says it is 2 runs.
test('v2 Metrics: a restarted card shows the total of its runs, "2 runs" and "this run"; Cost & Judge Replay says 2 runs', () => {
  const data = full();
  const own = { usd: 0.8, tokens: 400000, unpriced: 0, buildSec: 200, reviewSec: 400, fixSec: null, testSec: null, rebuildSec: null, landSec: null, runSec: 600, reviews: 1, fixes: 0, testRuns: 1 };
  data.panels.metrics.data.cards.unshift({ repo: 'sample', card: 'c10', issue: 9, title: 'Restarted', url: `${P}/9`, state: 'on the belt', at: iso(T0),
    metrics: { ...CARD_METRICS, usd: 2, reviews: 3, fixes: 1, testRuns: 2, buildSec: 500, runs: 2, runSec: 1860, thisRun: own } });
  data.panels.cost.data.cards.perCard.unshift({ repo: 'sample', card: 'c10', issue: 9, title: 'Restarted', url: `${P}/9`, state: 'on the belt', runs: 2, todayUsd: 2, weekUsd: 2 });
  // Metrics and Cost on one page: Cost is read at Telemetry > Cost & Judge Replay, the view that shows (and opens) it.
  const w = v2({ list: ['metrics', 'cost'], query: '?tab=overview&view=metrics' });
  deliver(w, data);
  const row = Array.from(shown(w, 'metrics').querySelectorAll('details.card-detail')).find((d) => d.querySelector('summary').textContent.includes('Restarted'));
  assert.ok(row, 'the restarted card has its row');
  assert.equal(row.closest('tr').cells[3].textContent, '$2.00', 'its Spend');
  // Its facts as parts (#2957): a measure or a count tile each, read as words; "this run" a row of its own.
  const meta = row.querySelector('.row-meta'), parts = Array.from(meta.children, factText);
  // The fixes and test runs of every run, not the run's own (0 fixes, 1 test run) alone.
  for (const p of ['Lead 1 h 36 min', 'Building 8 min', '3 reviews', '1 fixes', '2 test runs', '2 runs', 'In all 31 min']) assert.ok(parts.includes(p), `${p} in ${JSON.stringify(parts)}`);
  const run = Array.from(Array.from(meta.querySelectorAll(':scope > .fact-row')).find((r) => r.firstChild.textContent === 'this run').children, factText);
  assert.deepEqual([run.slice(0, 4), run.slice(-3)], [['this run', 'Cost $0.80', 'Run 10 min', 'Building 3 min'], ['1 reviews', '0 fixes', '1 test runs']], JSON.stringify(run));
  const cost = Array.from(shown(w, 'cost').querySelectorAll('table.per-card tr.row')).find((tr) => tr.textContent.includes('Restarted'));
  assert.equal(cost && cost.cells[2].textContent, '2', 'the cost row says the card is 2 runs');
});

// Bug it catches: "Block reasons" ended in "other 24" and "the rest 29", two buckets that sound the same. The
// snapshot's own "other" and the reasons past the fourth are one "other", last; no "the rest" anywhere.
test('v2 Metrics: block reasons have one "other", never "the rest" beside it', () => {
  const legend = (blocks) => {
    const data = full();
    data.panels.metrics.data.records[0].week = { ...data.panels.metrics.data.records[0].week, blocked: 60, blocks };
    const w = page(data);
    return Array.from(chartOf(w, 'blocks').querySelectorAll('.legend li'), (li) => li.textContent);
  };
  assert.deepEqual(legend({ timeout: 9, 'visible change': 7, tests: 5, review: 4, setup: 3, other: 24 }), ['timeout 9', 'visible change 7', 'tests 5', 'review 4', 'other 27']);
  assert.deepEqual(legend({ a: 9, b: 8, c: 7, d: 6, e: 5, f: 4, g: 3 }), ['a 9', 'b 8', 'c 7', 'd 6', 'other 12']);
  assert.deepEqual(legend({ other: 4, a: 3, b: 2 }), ['a 3', 'b 2', 'other 4'], 'a few reasons: each its own, "other" last');
  assert.deepEqual(legend({ a: 3, b: 2, c: 1, d: 1, e: 1 }), ['a 3', 'b 2', 'c 1', 'd 1', 'e 1'], 'five reasons: no bucket');
});

// Bug it catches: a test failure's verdict (the card's, main's or flaky: issue 456) was recorded and never shown, so the
// owner could not see how many fix rounds a red main or a flaky case would have cost. All numbers has its row, and a
// record from before the verdicts says "—".
test('v2 Metrics: All numbers counts the test failures by verdict, with the time spent running them on main', () => {
  const data = full(), r = data.panels.metrics.data.records[0];
  r.week = { ...r.week, testFailures: { card: 3, main: 2, flaky: 4, mainSec: 150 } };
  const w = page(data);
  const row = Array.from(panel(w, 'metrics').querySelectorAll('details.metrics-all tr')).find((tr) => tr.querySelector('th').textContent === 'Test failures');
  assert.ok(row, 'All numbers has a Test failures row');
  const [today, week] = Array.from(row.querySelectorAll('td'));
  assert.equal(today.textContent, '—');
  // Each verdict a count tile, its colour by state (#2957): a failed count red (the card's and main's), flaky amber;
  // the time a measure. Catches a failure on main drawn amber, as flaky is.
  assert.deepEqual(countTiles(week), ['3 the card\'s (to fix)', '2 failing on main too (waited)', '4 flaky']);
  assert.deepEqual(Array.from(week.querySelectorAll('.fact-count'), (t) => t.className), ['fact-count fact-bad', 'fact-count fact-bad', 'fact-count fact-warn']);
  assert.match(factText(week.querySelector('.fact-measure')), /^Running them on main .+$/);
  assert.doesNotMatch(week.textContent, /—/);
});

// Bug it catches: "First-review GO 52%" used the reviewer's GO code (UX15). The tile, its sparkline and All numbers say
// "Passed first review".
test('v2 Metrics: the first-review figure is "Passed first review", not the GO code', () => {
  const w = page(full());
  const go = tileOf(w, 'go');
  assert.equal(go.querySelector('.figure-label').textContent, 'Passed first review');
  assert.match(go.querySelector('svg.spark').getAttribute('aria-label'), /^Passed first review, last 7 days/);
  const table = panel(w, 'metrics').querySelector('details.metrics-all');
  assert.ok(Array.from(table.querySelectorAll('th'), (th) => th.textContent).includes('Passed first review'));
  for (const el of [panel(w, 'metrics').querySelector('.metric-tiles'), table]) assert.doesNotMatch(el.textContent, /\bGO\b/);
});
