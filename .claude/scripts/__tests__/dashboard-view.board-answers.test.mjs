// SPDX-License-Identifier: Apache-2.0
// The Board's control answers against the snapshots after them (panels/board.js heard, render): which answer a newer
// snapshot replaces, and what a project switch keeps of one. Shared setup: dashboard-view.helpers.mjs (the snapshot,
// the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, iso, clone, next, settle, act, bcard, inCol, record, cases } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000;

// Bug it catches: an answer that did not change the mode (a Hold, with `mode: run`) was held for minutes against a
// newer snapshot of another mode, as a Pause answer is, so a pause made on the build machine showed as Running and the
// bar offered Pause until the hold ran out.
test('Board: a Hold answer gives way to a newer snapshot that says paused', async () => {
  const w = v2({ query: '?tab=overview&view=board' }); next(w, full());
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const d = full(T0 + 60000), b = d.panels.board.data;
  Object.assign(b, { state: 'paused', control: { ...b.control, mode: 'pause', held: [76, 20] } });
  next(w, d);
  assert.equal(shown(w, 'board-loop').querySelector('.board-state').dataset.state, 'paused');
});

// Bug it catches: a switch to another project and back kept the Hold's answer but dropped when the card was held, so
// under Time in column the card held just now took its old queue time (two days) and went ahead of one held yesterday.
test('Board: after a switch away and back, a card held just now keeps its hold time', async () => {
  const d = two(), b = d.panels.board.data;
  b.queue[0].since = iso(T0 - 2 * DAY); b.held[0].since = iso(T0 - DAY);
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=overview&view=board&project=sample&bsort=time' }); next(w, d);
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  // #23 (held by a rule, with no time) sorts last.
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'before the switch');
  showAt(w, 'widgetshop'); showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'after the switch back');
});
