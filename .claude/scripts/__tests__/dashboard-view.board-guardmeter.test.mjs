// SPDX-License-Identifier: Apache-2.0
// The Board against a control answer heard from another panel or tab (DASH_APP.control.answered, the path a Rules
// save and another tab's BroadcastChannel message take): when a card it holds came to Held (panels/board.js lanes),
// and which guard the bar's pause line and weekly meter name (parts/board-cards.js stateRecord). Shared setup:
// dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, CONTROL, full, iso, clone, next, inCol, cases } from './dashboard-view.helpers.mjs';
import { coreOf, v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000;

test('Quiet-hours pause chips and reasons must follow the chosen zone and clock instead of showing UTC', () => {
  const d = two(), state = 'paused by quiet hours (until 11:00 UTC)';
  d.panels.board.data.state = state;
  d.panels.machine.data.projects[0].state = state;
  const w = v2({ query: '?tab=overview&view=board' });
  next(w, d);
  const bar = () => shown(w, 'board-loop').querySelector('.board-state');
  assert.equal(bar().dataset.state, state);
  assert.equal(bar().textContent.match(/until 6:00 AM EST/g)?.length, 2);
  // The project scope menu used to show the engine's UTC text even when the bar showed local time.
  const scope = w.document.getElementById('pill-scope');
  scope.click();
  const row = () => w.document.querySelector('#scope-pop [data-project="sample"]');
  assert.match(row().textContent, /2\/3 · paused by quiet hours \(until 6:00 AM EST\)/);
  row().focus();
  const app = coreOf(w);
  app.change(() => { app.prefs.timezone = 'Asia/Tokyo'; app.prefs.time = '24-hour'; });
  assert.equal(w.document.activeElement, row());
  assert.match(row().textContent, /until 20:00 GMT\+9/);
  scope.click();
  assert.equal(bar().textContent.match(/until 20:00 GMT\+9/g)?.length, 2);
  const project = shown(w, 'machine').querySelector('.project[data-project="sample"]');
  assert.equal(project.textContent.match(/until 20:00 GMT\+9/g)?.length, 2);
});

// Bug it catches: an issue the page never drew (#99, queued two days ago while another project was shown), held by an
// answer from another tab that came then, moved into Held with no hold time: under Time in column it took its old
// queue time and went ahead of #76, held yesterday.
test('Board: an issue held from another tab while another project is shown sorts by its hold time', () => {
  const d = two(), b = d.panels.board.data;
  b.held[0].since = iso(T0 - DAY); b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=overview&view=board&project=sample&bsort=time' }); next(w, d);
  showAt(w, 'widgetshop');
  const d2 = clone(d);
  d2.panels.board.data.queue.push({ repo: 'sample', card: null, issue: 99, title: 'Queued while away', url: 'https://github.com/example/sample/issues/99', since: iso(T0 - 2 * DAY) });
  next(w, d2);
  w.DASH_APP.control.answered(null, 'sample', { ...clone(CONTROL), held: [76, 99] }, T0 + 600000, false);
  showAt(w, 'sample');
  // #23 (held by a rule, with no time) sorts last.
  assert.deepEqual(inCol(w, 'held'), [76, 99, 23]);
});

// Bug it catches: after a Rules save turned the 50% guard off, the bar's pause line still spoke of the snapshot's 50%
// guard (its state was read with it), while the weekly meter took the save's record and said "no automatic pause set".
test('Board: the pause line and the weekly meter name the same guard after a guard save', () => {
  const d = full(), b = d.panels.board.data;
  Object.assign(b, { state: 'paused by guard', control: { ...b.control, guard: 50 }, guard: { ...b.guard, at: 50, reading: 62 }, limit: { pct: 62, from: 'loop' } });
  const w = v2({ query: '?tab=overview&view=board' }); next(w, d);
  w.DASH_APP.control.answered(null, 'sample', { ...clone(CONTROL), guard: null }, T0 + 600000, false);
  const bar = shown(w, 'board-loop'), lim = bar.querySelector('[data-figure="limit"]');
  assert.match(bar.querySelector('.board-state').textContent, /50%/, 'the pause line names the snapshot\'s guard');
  assert.equal(lim.querySelector('.board-guard').style.left, '50%', 'the meter marks the same guard');
  assert.doesNotMatch(lim.textContent, /no automatic pause set/);
});

// Bug it catches (F3): Pause and stop announced "no automatic pause set" and hid the guard marker when Claude had no weekly reading.
test('Board: a configured Claude guard stays announced and marked when the weekly reading is unavailable', () => {
  const d = full(), b = d.panels.board.data;
  Object.assign(b, { state: 'running', control: { ...b.control, guard: 90 }, guard: { ...b.guard, at: 90, reading: null }, limit: { pct: null, from: 'loop' } });
  d.panels.machine.data.projects[0].guard = 90;
  d.panels.health.data.limits = [];
  d.panels.health.data.accounts = { list: [] };
  d.panels.health.data.limit = { usedPct: null, resetsAt: null, readAt: null };
  const w = v2({ query: '?tab=overview&view=board' }); next(w, d);
  const meter = shown(w, 'board-loop').querySelector('[data-figure="limit"] .board-meter');
  assert.match(meter.getAttribute('aria-label'), /weekly limit not read, Conveyor pauses when the weekly limit reaches 90 percent/);
  assert.doesNotMatch(meter.getAttribute('aria-label'), /no automatic pause set/);
  assert.equal(meter.querySelector('.board-guard').style.left, '90%');
});

// Bug it catches (E3): Pause and stop drew the weekly guard marker on the five-hour usage scale when weekly usage was unavailable.
test('Board: weekly guard marker is hidden on the five-hour scale but still announced', () => {
  const d = full(), b = d.panels.board.data;
  Object.assign(b, {
    state: 'running',
    control: { ...b.control, guard: 90 },
    guard: { ...b.guard, at: 90, reading: null, window: 'five_hour', fiveHourReading: 95, fiveHourResetsAt: '2026-12-29T23:00:00Z' },
    limit: { pct: null, from: 'loop' },
  });
  d.panels.machine.data.projects[0].guard = 90;
  d.panels.health.data.limits = [];
  d.panels.health.data.accounts = { list: [] };
  d.panels.health.data.limit = { usedPct: null, resetsAt: null, readAt: null };
  const w = v2({ query: '?tab=overview&view=board' }); next(w, d);
  const meter = shown(w, 'board-loop').querySelector('[data-figure="limit"] .board-meter');
  assert.match(meter.getAttribute('aria-label'), /95 percent of the Claude five-hour limit used, Conveyor pauses when the weekly limit reaches 90 percent/);
  assert.doesNotMatch(meter.getAttribute('aria-label'), /no automatic pause set/);
  assert.equal(meter.querySelector('.board-guard'), null, 'weekly guard marker must not sit on the five-hour scale');
  assert.ok(!meter.classList.contains('over'), 'five-hour usage must not trigger the weekly guard over state');
});
