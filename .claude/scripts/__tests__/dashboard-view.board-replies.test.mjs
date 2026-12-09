// SPDX-License-Identifier: Apache-2.0
// The Board's control answers that come while the page moves on (panels/board.js send, heard, keepFor, render): an
// answer for a project no longer shown, a Hold answer against a newer snapshot, and a chain of seat sends while another
// panel is clicked. Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and
// dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, iso, clone, next, settle, act, bcard, inCol, record, cases, panel, note } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000;

// Bug it catches: a Hold answered while another project was shown kept the answer for this project but not when the
// card moved, so after the switch back #20, held just now, took its queue time of two days under Time in column and
// went ahead of #76, held yesterday.
test('Board: a card moved by an answer that came while another project was shown keeps its move time', async () => {
  const d = two(), b = d.panels.board.data;
  b.queue[0].since = iso(T0 - 2 * DAY); b.held[0].since = iso(T0 - DAY);
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=overview&view=board&project=sample&bsort=time' }); next(w, d);
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(bcard(w, 20), 'hold').click();
  showAt(w, 'widgetshop');
  answer(record({ held: [76, 20] })); await settle(); await settle();
  showAt(w, 'sample');
  // #23 (held by a rule, with no time) sorts last.
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23]);
});

// Bug it catches: a Hold answer that carried `pause` (a pause made on the build machine before it) against a Running
// snapshot was held as a Pause answer is, so a resume made after it on the build machine showed as Paused, with Resume
// offered, until the hold ran out.
test('Board: a Hold answer that carries a pause gives way to a newer snapshot that says running', async () => {
  const w = v2({ query: '?tab=overview&view=board' }); next(w, full());
  w.reply = record({ mode: 'pause', held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  next(w, full(T0 + 60000));
  assert.equal(shown(w, 'board-loop').querySelector('.board-state').dataset.state, 'running');
});

// Bug it catches: Apply of Pick for me (and Save of a card's Settings) sends one seat after another, and each send took
// the panel clicked last as the one whose line says its answer: a click on another panel while the first seat was out
// sent the next seats' answers to that panel, and the line of the Board, where Apply was pressed, went blank.
test('Board: each seat that Apply sends answers in the Board, also after a click on another panel', async () => {
  const w = v2({ query: '?tab=overview&view=board' }); next(w, full());
  const seat = (model) => ({ model, why: 'it fits' });
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ builder: seat('m1'), reviewer: seat('m2'), judge: seat('m3') })) };
  act(bcard(w, 20), 'seats-pick').click(); await settle(); await settle();
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(bcard(w, 20), 'seats-apply').click();
  const done = { ok: true, status: 200, text: () => Promise.resolve('done') };
  w.reply = done;
  const other = panel(w, 'board-loop').querySelector('.board-note');
  other.dispatchEvent(new w.Event('click', { bubbles: true }));
  answer(done);
  for (let i = 0; i < 8; i++) await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 4, 'the pick and three seats were sent');
  assert.match(note(w), /^Done\./);
  assert.equal(other.textContent, '');
});
