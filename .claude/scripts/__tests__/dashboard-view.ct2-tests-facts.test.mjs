// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests destination (index.html): its detail lines drawn as Board facts as parts (the measures of
// parts/app-facts.js) in place of facts joined with " · ": the Suite speed box's latest full-suite run
// (parts/tests-suite.js runLine()) and a running test action in Recent actions (parts/tests-actions.js recent()).
// Shared setup: dashboard-view.helpers.mjs (TA.snap()) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, cases, iso, T0, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, rec, resultRow, ID1 } = TA;
// Each measure of a node: [its label, its value's text].
const measures = (el) => Array.from(el.querySelectorAll('.fact-measure'), (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').textContent]);

// Bug it catches: the latest full-suite run was one sentence, "Latest full-suite run: 8 min 8 s wall · 1500.5 CPU s ·
// 42 files · <time>", where a reader had to know the order of the facts to tell which was which. It is now the row's
// label over four labelled measures with the same values.
test('v2 Tests: the latest full-suite run is its label over the measures Wall time, CPU, Files and Ended with today\'s values', () => {
  // Noon UTC: the same day in each time zone the test may run in.
  const w = v2({ query: '?tab=tests&view=map' }), d = snap(), time = '2026-11-20T12:00:00Z';
  d.panels.tests.data.tests.suiteNow = { cores: 4, accelerators: {}, run: { time, cpu: 1500.5, wall: 488, files: 42 } };
  deliver(w, d);
  const run = tp(w).querySelector('.tests-speed .tests-speed-run'), got = measures(run);
  assert.equal(run.querySelector('.board-label').textContent, 'Latest full-suite run', run.outerHTML);
  assert.deepEqual(got.slice(0, 3), [['Wall time', '8 min 8 s'], ['CPU', '1500.5 s'], ['Files', '42']], run.outerHTML);
  assert.equal(got[3][0], 'Ended');
  // Its end as the Board says a time of another day (the page's clock is Nov 9): the Board's own when() of the run's
  // time, so a wrong hour, day, month or year fails (10/20/2026 for 11/20/2026), and 7:00 AM in the helpers' zone (TZ
  // America/New_York), so a when() that lost the time of day fails too. The date's form follows the host's locale.
  let app = null;
  w.DASH_APP.core((a) => { app = a; return {}; });
  assert.equal(got[3][1], app.when(time), `its end, with its date: ${got[3][1]}`);
  assert.match(got[3][1], /\b7:00\s?AM\b/, `its end, at its time of day: ${got[3][1]}`);
  assert.doesNotMatch(run.textContent, / · /, 'no fact is joined with a dot');
  assert.ok(run.querySelector('.fact-row'), 'the measures sit in a row that wraps (.fact-row)');
  // A run with no file count and no end time (a record that does not have them): no empty Files or Ended measure.
  d.panels.tests.data.tests.suiteNow.run = { cpu: 1500.5, wall: 488 };
  next(w, d);
  assert.deepEqual(measures(tp(w).querySelector('.tests-speed .tests-speed-run')), [['Wall time', '8 min 8 s'], ['CPU', '1500.5 s']]);
});

// Bug it catches: a running test action said "claude · claude-sonnet-5-5 · medium · Runs: 3:10 of 10:00", with no
// label on the CLI, the model or the effort, and no bar for the share of its time limit it used. Its bar must be the
// time's share (190 of 600 s: 32%), not the share of the minutes alone ("3" of "10": 30%).
test('v2 Tests: a running action shows CLI, Model and Effort as measures and Runs as a measure of its limit with a bar', () => {
  const w = v2({ query: '?tab=tests&view=history' });
  // Started 190 s before the page's clock (T0), with a limit of 600 s.
  deliver(w, snap({ acts: [rec({ start: iso(T0 - 190000), limit: 600 })] }));
  const line = resultRow(w, ID1), got = measures(line);
  assert.deepEqual(got, [['CLI', 'claude'], ['Model', 'claude-sonnet-5-5'], ['Effort', 'medium'], ['Runs', '3:10 of 10:00 ']], line.outerHTML);
  const fill = line.querySelectorAll('.fact-measure')[3].querySelector('.fact-bar > .fact-fill');
  assert.equal(fill.style.width, '32%', 'the bar is the time used of the limit');
  assert.doesNotMatch(line.textContent, / · /, 'no fact is joined with a dot');
});
