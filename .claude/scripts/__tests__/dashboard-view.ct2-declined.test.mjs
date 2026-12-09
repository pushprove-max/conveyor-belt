// SPDX-License-Identifier: Apache-2.0
// The Declined panel on the clock: its counts follow a line that leaves the panel though no row of it is drawn, and a
// row drawn again in place by the clock still hides its buttons once its finding is filed. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, cases, full, deliver, tick, iso, T0, TAB, act, P } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, KEEP = 7 * DAY;
// An open line of the sample project, its time given.
const line = (id, time) => ({ repo: 'sample', id, time: iso(time), card: `c-${id}`, issue: 63, url: `${P}/63`, finding: `[P1] b.txt:2 finding ${id}`, by: 'judge', why: 'not now', built: null, dismissed: null });
async function opened(lines) {
  const w = v2({ tab: TAB('declined') }), d = full();
  d.panels.declined.data = { lines, rest: [] };
  deliver(w, d);
  await settle();
  return [w, shown(w, 'declined')];
}

// Bug it guards: the clock checked only the rows drawn, so a line beyond the first page that left the panel stayed in
// Open ≤7d (and the heading's and Dismiss all's counts) until the next snapshot.
test('Show every line: a line not drawn that leaves the panel leaves Open ≤7d on the clock', async () => {
  // Five rows a page, newest first: the sixth, the one that leaves in 30 minutes, is not drawn.
  const lines = [0, 1, 2, 3, 4].map((i) => line(`d${i}`, T0 - i * 3600000)).concat(line('d5', T0 - KEEP + 1800000));
  const [w, p] = await opened(lines);
  act(p, 'declined-all').click();
  await settle();
  assert.equal(act(p, 'declined-panel').textContent, 'Open ≤7d (6)');
  tick(w, 1800000);
  await settle();
  assert.equal(act(p, 'declined-panel').textContent, 'Open ≤7d (5)');
});

// Bug it guards: a row the clock drew again in place (its "Expires in" note came) kept its buttons, which took the new
// draw's handlers; on filing, those handlers hid the copies off the page, and the buttons on it stayed shown.
test('Build this finding: filed after the clock drew its row again, its buttons on the page are hidden', async () => {
  // The line comes within 2 days of leaving one minute from now: the clock draws its row again.
  const [w, p] = await opened([line('d0', T0 - 5 * DAY + 60000)]);
  const b = act(p, 'build');
  tick(w, 120000);
  await settle();
  assert.ok(p.querySelector('.rows > .row > .expires'), 'the row was drawn again with its note');
  assert.equal(act(p, 'build'), b, 'the button is the node it was');
  b.click(); b.click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body.action), ['build']);
  assert.equal(act(p, 'build').hidden, true, 'Build is hidden');
  assert.equal(act(p, 'dismiss').hidden, true, 'Dismiss is hidden');
});
