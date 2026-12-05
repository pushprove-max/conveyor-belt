// SPDX-License-Identifier: Apache-2.0
// The Undo of a change to the pins, from Held & Queued (the Board) and All Open Issues (Order first), on Control Tower
// v2's page (index.html), when the other view or another project changed what is on screen since. Each works out what it
// sends when clicked, from the newest pins: dashboard-view.ct2-order-shared.test.mjs has the cases of an Undo that only
// unpins. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, bcard as onBoard, record, expand, cases, clone, T0, queueCards } from './dashboard-view.helpers.mjs';
import { queue as page, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page is v2's at Queue, Held & Queued; each panel read in the view that shows it (shown()).
const boardP = (w) => shown(w, 'board');
const bcard = (w, n) => { boardP(w); return onBoard(w, n); };
const listP = (w) => { shown(w, 'rules-issues'); return expand(w, 'rules-issues'); };  // All Open Issues, opened
const undoOf = (p) => p.querySelector('.board-note [data-act="undo"]');
const bodies = (w) => w.posts.splice(0).map((p) => p.body);
// The pins of both panels' snapshot; #20, #21 and #22 queued, and listed in All open issues.
function pinned(pins, now = T0) {
  const d = full(now), r = d.panels.rules.data;
  d.panels.board.data.control.order = pins.slice();
  r.control.order = pins.slice();
  r.open.issues = [20, 21, 22].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: ['P2'], created: '2026-11-01T00:00:00Z' }));
  return queueCards(d, pins);
}
const orderFirst = (w, n) => {
  const b = listP(w).querySelector(`.rules-issue[data-issue="${n}"] [data-act="pick"]`);
  b.checked = true; b.dispatchEvent(new w.Event('change'));
  act(listP(w), 'bulk-order').click();
};

// Bug it catches (F1): the Board took the Undo of a pinned card id's Unpin off its line once Order first changed the
// pins, so the card id could not be pinned again from there.
test('v2 Queue: the Board\'s Undo of a pinned card id\'s Unpin keeps the pin Order first set since', async () => {
  const [a, b] = ['c20261101T000000-sample-0', 'c20261101T000000-sample-1'];
  const w = page();
  deliver(w, pinned([a, b]));
  w.reply = record({ order: [b] });
  act(boardP(w).querySelector(`.board-pin[data-card="${a}"]`), 'unpin').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: [a], repo: 'sample' }], `Unpin of ${a} in order [${a}, ${b}]`);
  w.reply = record({ order: [22, b] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify([b]), '22', b], repo: 'sample' }], `Order first of #22 after order [${b}]`);
  // Bug it catches too: another tab pins #23, and this tab has not seen it yet. The Undo's whole order, worked out
  // from [22, B], dropped #23; it names those pins (--was), so the host refuses it (t_cardorderif) and the line says so.
  // Bug it catches too: the Undo sent --was and then --if, a form the host and the server refuse, so it never ran.
  const said = 'conveyor: control order: the pins changed since this order was worked out; nothing changed';
  w.reply = { ok: false, status: 400, text: () => Promise.resolve(said) };
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify(['22', b]), '22', a, b], repo: 'sample' }], `Undo of the Unpin of ${a} over order [22, ${b}]: #22 keeps its pin, and the host checks the pins`);
  const note = boardP(w).querySelector('.board-note').textContent;
  assert.ok(note.includes('Not done') && note.includes('the pins changed since'), `the host's refusal of order --was [22, ${b}] 22 ${a} ${b} is on the line: ${note}`);
  // Bug it catches too (E2): the refusal took the Undo off the line, so once #23 showed there was none to put A back.
  next(w, pinned([22, b, 23], T0 + 60000));
  w.reply = record({ order: [22, a, b, 23] }, T0 + 60000);
  assert.ok(undoOf(boardP(w)), `after the refusal of order --was [22, ${b}] 22 ${a} ${b}, the line keeps its Undo`);
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify(['22', b, '23']), '22', a, b, '23'], repo: 'sample' }],`Undo clicked again over order [22, ${b}, 23]: ${a} goes back and #23 keeps its pin`);
});

// Bug it catches (E2, in All open issues): the host's refusal of the Undo of Order first, as a pin set in another tab
// came since, took the Undo off the line, so once that pin showed there was none to click.
test('v2 Queue: the Undo of Order first the host refused as the pins changed can be clicked again', async () => {
  const w = page();
  deliver(w, pinned([20, 21]));
  w.reply = record({ order: [21, 20] });
  orderFirst(w, 21);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20","21"]', '21', '20'], repo: 'sample' }], 'Order first of #21 with [20, 21] pinned');
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: control order: the pins changed since this order was worked out; nothing changed') };
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21","20"]', '20', '21'], repo: 'sample' }], 'Undo of Order first of #21 over order [21, 20]');
  assert.match(listP(w).querySelector('.board-note').textContent, /Not done: .*the pins changed since/, 'the refusal of order --was ["21","20"] 20 21 is on the line');
  next(w, pinned([21, 20, 23], T0 + 60000));
  w.reply = record({ order: [20, 21, 23] }, T0 + 60000);
  assert.ok(undoOf(listP(w)), 'after the refusal of order --was ["21","20"] 20 21, the line keeps its Undo');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21","20","23"]', '20', '21', '23'], repo: 'sample' }],'Undo clicked again over order [21, 20, 23]: #21 goes back after #20, #23 keeps its pin');
});

// Bug it catches: Order first of #21, already pinned after #20, moves a pin that was there before, so its Undo must
// send a whole order; built from the pins saved before it, that order dropped the pin of #22 the Board set since.
test('v2 Queue: the Undo of Order first of a pinned issue puts it back and keeps the pin a Move up set since', async () => {
  const w = page();
  deliver(w, pinned([20, 21]));
  w.reply = record({ order: [21, 20] });
  orderFirst(w, 21);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20","21"]', '21', '20'], repo: 'sample' }], 'Order first of #21 with [20, 21] pinned');
  w.reply = record({ order: [21, 22, 20] });
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Move up of #22 on the Board after order [21, 20]');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21","22","20"]', '22', '20', '21'], repo: 'sample' }], 'Undo of Order first of #21 over order [21, 22, 20]: #21 goes back after #20, #22 keeps its pin');
});

// Bug it catches (F3, in All open issues): an Undo clicked while another project was shown said to pick its project
// and undo there, but took the Undo off the line, so back in that project there was none to click.
test('v2 Queue: the Undo of Order first refused in another project works back in its project', async () => {
  const w = page();
  const d = pinned([]), b = d.panels.board.data, r = d.panels.rules.data;
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop' } };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop' } };
  b.repos = r.repos = d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  showAt(w, 'sample');
  w.reply = record({ order: [21] });
  orderFirst(w, 21);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '21'], repo: 'sample' }], 'Order first of #21 in sample with no pins');
  showAt(w, 'widgetshop');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [], 'Undo of Order first of #21 in sample, clicked with widgetshop on screen, sends nothing');
  assert.match(listP(w).textContent, /Not done: that Undo is for sample; pick it to undo the change there\./, 'Undo of Order first of #21 clicked with widgetshop on screen');
  showAt(w, 'sample');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'Undo of Order first of #21, refused in widgetshop, then clicked back in sample');
});
