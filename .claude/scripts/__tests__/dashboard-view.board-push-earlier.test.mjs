// SPDX-License-Identifier: Apache-2.0
// Push & Checks' Earlier runs fold (parts/board-push.js earlierRuns, #3062 slice 3) sits under the FULL TEST SUITE
// line on a wide Board, on a flex line of its own, not beside the newest result.
// Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, cases, cssAt, full, iso, T0 } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// A line of fullTest.runs (suite-runs.jsonl), h hours old: a release's green run.
const line = (h, sha) => ({ time: iso(T0 - h * 3600000), started: iso(T0 - (h + 1) * 3600000), kind: 'release', version: '1.36.0', sha,
  state: 'passed', done: 1043, failed: 0, flaky: 0, sec: 3600, mode: 'parallel', atOnce: 4, machine: 'local' });

// Bug it catches: at 1440 px the fold sat beside the newest result, as .board-ctl lays its children out side by side
// (flex, wrap); it must fill a flex line of its own, under the result. jsdom lays nothing out, so the rule is read (cssAt).
test('Push & Checks: at 1440 px Earlier runs takes a whole line under the newest result, not beside it', () => {
  const d = full();
  d.panels.board.data.fullTest = { command: true, why: null, running: null, runs: [line(1, '5e0152403fec'), line(30, 'abc1234def01'), line(60, '05b377c7a9c1')] };
  const w = v2({ query: '?tab=overview&view=push', width: 1440 });
  deliver(w, d);
  const ctl = shown(w, 'board-push').querySelector('[data-push="full-test"]');
  const det = ctl.querySelector('[data-figure="earlier-runs"]');
  assert.ok(ctl.classList.contains('board-ctl'), ctl.className);
  assert.equal(ctl.querySelector('.board-push-last').nextElementSibling, det, 'the fold comes right after the result');
  assert.ok(det.classList.contains('board-push-earlier'), det.className);
  assert.match(cssAt(1440), /\.board-push-earlier \{[^}]*flex-basis: 100%;/, 'the fold fills a flex line of its own');
});
