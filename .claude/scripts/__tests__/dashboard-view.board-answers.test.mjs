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
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, full());
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const d = full(T0 + 60000), b = d.panels.board.data;
  Object.assign(b, { state: 'paused', control: { ...b.control, mode: 'pause', held: [76, 20] } });
  next(w, d);
  assert.equal(shown(w, 'board-loop').querySelector('.board-state').dataset.state, 'paused');
});

// Bug it catches: a Pause click the engine did not save (the host's run of `control pause` ran out of time while a
// turn held the card records' lock) shows no reason on the Board, or loses it to the snapshots that came while it was
// out, so the owner thinks the belt is paused while it goes on picking.
test('Board: a Pause the host did not save shows the host\'s reason', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, full());
  const why = 'main did not finish in time; the change may or may not have been made';
  let answer;
  w.reply = { ok: false, status: 504, text: () => new Promise((r) => { answer = () => r(why); }) };
  act(shown(w, 'board-loop'), 'pause').click(); await settle();
  // The host's run waits for the turn's lock: the snapshots of the running loop come in while the click is out.
  next(w, full(T0 + 30000)); await settle();
  answer(); await settle(); await settle();
  next(w, full(T0 + 60000)); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.action), ['pause']);
  assert.match(shown(w, 'board-loop').textContent, /Not done: main did not finish in time; the change may or may not have been made/);
});

// Bug it catches: a switch to another project and back kept the Hold's answer but dropped when the card was held, so
// under Time in column the card held just now took its old queue time (two days) and went ahead of one held yesterday.
test('Board: after a switch away and back, a card held just now keeps its hold time', async () => {
  const d = two(), b = d.panels.board.data;
  b.queue[1].since = iso(T0 - DAY);
  b.queue[0].since = iso(T0 - 2 * DAY); b.held[0].since = iso(T0 - DAY);
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample&bsort=time' }); next(w, d);
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  // #23 (held by a rule, with no time) sorts last.
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'before the switch');
  showAt(w, 'widgetshop'); showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'after the switch back');

  // Back in its snapshot column, #20 used to regain its two-day-old queue time on a switch.
  w.reply = record({ held: [76] }, T0 + 1000);
  act(bcard(w, 20), 'release').click(); await settle(); await settle();
  assert.deepEqual(inCol(w, 'queue'), [21, 20, 22], 'just queued');
  showAt(w, 'widgetshop'); showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'queue'), [21, 20, 22], 'still behind yesterday’s issue after switching back');
});

// Bug it catches: a Pause for one project that timed out after the owner switched to another showed a bare `Not done`
// in the other project's Pause and stop panel, so nothing said the pause failed for the project it was sent to.
test('Board: a Pause that times out after a project switch names its own project', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample' }); next(w, d);
  // The host's timeout answer (dashboard_server_handler.py: HTTP 504 with its reason) comes after the switch.
  const why = 'main did not finish in time; the change may or may not have been made';
  let answer;
  w.reply = { ok: false, status: 504, text: () => new Promise((r) => { answer = () => r(why); }) };
  act(shown(w, 'board-loop'), 'pause').click(); await settle();
  showAt(w, 'widgetshop');
  answer(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.repo]), [['pause', 'sample']]);
  assert.match(shown(w, 'board-loop').textContent, new RegExp(`Not done for sample: ${why}`));
});

// Bug it catches: one busy flag for the whole Board, whatever the project: while a Hold was out for sample, a Hold in
// widgetshop was refused with Wait (its buttons off), though a change to one project does not touch the other's.
test('Board: a change out for one project does not hold an action in another', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample' }); next(w, d);
  w.reply = new Promise(() => {});  // sample's Hold stays out for the whole case
  act(bcard(w, 20), 'hold').click(); await settle();
  showAt(w, 'widgetshop');
  act(bcard(w, 20), 'hold').click(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.repo]), [['hold', 'sample'], ['hold', 'widgetshop']]);
});

// Self-heals entry h5e3f485c4a98. Bug it catches: clicking a Board pin action (Move up) while a Rules change is
// Sending showed "Wait: the build machine did not answer the last change yet.", and when Rules answered,
// board.js hear() redrew the Board without clearing the Wait message.
test('Board: Wait shown while a Rules change is Sending clears once Rules answers', async () => {
  const d = full();
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  w.DASH_APP.control.sending(1, 'sample');
  act(bcard(w, 21), 'up').click(); await settle();
  const note = () => shown(w, 'board').querySelector('.board-note');
  assert.match(note().textContent, /^Wait:/, 'Board shows Wait while Rules change is out');
  w.DASH_APP.control.answered(null, 'sample', { ...d.panels.board.data.control, order: [20] }, T0 + 1000, false);
  w.DASH_APP.control.sending(-1, 'sample');
  await settle();
  assert.doesNotMatch(note().textContent, /^Wait:/, 'Wait message must clear once Rules answers');
});

// Bug it catches: a Board change refused while a Rules change is Sending dropped the Undo from the previous Board
// change, or replaced its Done text with Wait after a repeated click instead of bringing the Done line and Undo back.
test('Board: Wait shown while a Rules change is Sending keeps the Undo from before and puts it back once Rules answers', async () => {
  const d = full();
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const note = () => shown(w, 'board').querySelector('.board-note');
  assert.match(note().textContent, /^Done\./, 'Hold Done line shown before Wait');
  assert.ok(note().querySelector('[data-act="undo"]'), 'Hold Done line has Undo');
  w.DASH_APP.control.sending(1, 'sample');
  act(bcard(w, 22), 'up').click(); await settle();
  assert.match(note().textContent, /^Wait: the build machine did not answer the last change yet\./, 'Board shows Wait while Rules change is out');
  assert.ok(note().querySelector('[data-act="undo"]'), 'Undo from before stays on the Wait line');
  // A second refused click while still waiting keeps the original Done text as `was`.
  act(bcard(w, 22), 'up').click(); await settle();
  w.DASH_APP.control.answered(null, 'sample', { ...d.panels.board.data.control, held: [76, 20], order: [22] }, T0 + 1000, false);
  w.DASH_APP.control.sending(-1, 'sample');
  await settle();
  assert.doesNotMatch(note().textContent, /^Wait:/, 'Wait message clears once Rules answers');
  assert.match(note().textContent, /^Done\./, 'Done text from before comes back after Wait clears');
  const undoBtn = note().querySelector('[data-act="undo"]');
  assert.ok(undoBtn, 'Undo button stays usable after Wait clears');
  w.reply = record({ held: [76] });
  undoBtn.click(); await settle(); await settle();
  assert.deepEqual(w.posts.at(-1).body, { action: 'release', args: ['20'], repo: 'sample' }, 'restored Undo still sends the opposite change');
});
