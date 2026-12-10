// SPDX-License-Identifier: Apache-2.0
// The Declined panel collapsed on the clock: a line that leaves it drops its heading's count once, not each second.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, cases, full, deliver, next, clone, tick, later, iso, T0, TAB, P } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, KEEP = 7 * DAY;
const line = (id, time) => ({ repo: 'sample', id, time: iso(time), card: `c-${id}`, issue: 63, url: `${P}/63`, finding: `[P1] b.txt:2 finding ${id}`, by: 'judge', why: 'not now', built: null, dismissed: null });

// Bug it guards: a collapsed panel is not drawn (app-feed.js, defer), so the line that left kept its time as the next to
// leave, and every tick after it asked the collapsed panel to be drawn again, which counted its lines again, until it opened.
test('Collapsed: a line that leaves drops the count once, and the next ticks do not count the panel again', async () => {
  const w = v2({ tab: TAB('declined') }), d = full();
  // d0 leaves in 30 minutes, d1 in 4 days.
  d.panels.declined.data = { lines: [line('d0', T0 - KEEP + 1800000), line('d1', T0 - 3 * DAY)], rest: [] };
  deliver(w, d);
  await settle();
  const p = shown(w, 'declined');
  p.querySelector('.tool.collapse').click();
  later(w);  // the fold's timer hides the body: a panel collapsed so is not drawn (app-feed.js, folded)
  await settle();
  assert.equal(p.querySelector(':scope > .panel-body').hidden, true, 'the panel is collapsed');
  const count = p.querySelector('.panel-count');
  tick(w, 1800000);
  await settle();
  assert.equal(count.textContent, '1', 'the heading drops the line that left');
  // A redraw asked of the collapsed panel writes its count again: a mark put in its place shows whether one came.
  count.textContent = 'mark';
  tick(w, 1000);
  await settle();
  assert.equal(count.textContent, 'mark', 'a tick after the line left asks no redraw');
});

// Bug it catches: a part given to the collapsed panel (another project's, or a new snapshot) set its heading count
// but not its clock, which kept the old part's lines: once the old line left, no line was next to leave, so a line
// of the new part that left stayed in the heading's count until the next snapshot.
test('Collapsed: a line of a part given while collapsed drops the count when it leaves', async () => {
  const w = v2({ tab: TAB('declined') }), d = full();
  // Part A: a0 leaves in 30 minutes.
  d.panels.declined.data = { lines: [line('a0', T0 - KEEP + 1800000)], rest: [] };
  deliver(w, d);
  await settle();
  const p = shown(w, 'declined');
  p.querySelector('.tool.collapse').click();
  later(w);
  await settle();
  // Part B, given collapsed: b0 leaves in 60 minutes, b1 in 4 days.
  const b = clone(d);
  b.panels.declined.data = { lines: [line('b0', T0 - KEEP + 3600000), line('b1', T0 - 3 * DAY)], rest: [] };
  next(w, b);
  await settle();
  const count = p.querySelector('.panel-count');
  assert.equal(count.textContent, '2', 'the heading counts part B');
  tick(w, 1800000);
  await settle();
  assert.equal(count.textContent, '2', 'a0 of part A leaving changes nothing in part B');
  tick(w, 1800000);
  await settle();
  assert.equal(count.textContent, '1', 'the heading drops b0 when it leaves');
});
