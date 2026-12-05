// SPDX-License-Identifier: Apache-2.0
// The two views of Control Tower v2's Queue (index.html) that set the pick order, Held & Queued (the Board: Move up,
// Move down, a drag) and All Open Issues (Order first), each send a whole `control order` built from the pins they
// show. Bug they catch: each kept only the record its own answer brought, so an order sent from one after the other's
// change, before the next snapshot, was built from the older pins and dropped the pin the other had just set. Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, full, bcard as onBoard, act, record, expand, dragTo, cases, clone, next, iso, T0, queueCards } from './dashboard-view.helpers.mjs';
import { v2, queue, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Each panel read in the view that shows it (shown()): the Board in Held & Queued, All Open Issues opened in its view.
const boardP = (w) => shown(w, 'board');
const bcard = (w, n) => { boardP(w); return onBoard(w, n); };
const listP = (w) => { shown(w, 'rules-issues'); return expand(w, 'rules-issues'); };
// No pins in either panel's snapshot (or pins); #20, #21 and #22 queued, and listed in All open issues.
function unpinned(pins = [], now = T0) {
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
const bodies = (w) => w.posts.splice(0).map((p) => p.body);
// #76 held by you as an issue someone outside the project opened: a hold Order first keeps (it releases only a plain
// one, issue 2089), so #76 stays held with its pin.
const heldOutside = (d) => { d.panels.rules.data.open.held.find((x) => x.issue === 76).reasons = [{ kind: 'you', outside: true }]; return d; };
// An answer that comes only when the test lets it: the change stays out until then.
const held = (rec) => { let go; const out = new Promise((r) => { go = r; }); return [{ ...rec, text: () => out.then(() => rec.text()) }, go]; };

test('v2 Queue: Order first after a Move up on the Board, before the next snapshot, keeps the pin the Move up set', async () => {
  const w = queue();
  deliver(w, unpinned());
  w.reply = record({ order: [21] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '21'], repo: 'sample' }], 'Move up of #21 with no pins');
  w.reply = record({ order: [22, 21] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21"]', '22', '21'], repo: 'sample' }], 'Order first of #22 after the Board answered order [21]: #21 keeps its pin');
});

test('v2 Queue: a Move up on the Board after Order first, before the next snapshot, keeps the pin Order first set', async () => {
  const w = queue();
  deliver(w, unpinned());
  w.reply = record({ order: [22] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '22'], repo: 'sample' }], 'Order first of #22 with no pins');
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22"]', '22', '21'], repo: 'sample' }], 'Move up of #21 after Rules answered order [22]: #22 stays first');
});

// Bug it catches: the Board kept only queued pins and pins above every open issue, so a move in the queue after
// Order first on held #76 (with #90 open, so #76 is not the newest) sent `control order 21` and dropped #76's pin.
test('v2 Queue: a Move up on the Board after Order first on a held issue keeps that pin', async () => {
  const w = queue();
  const d = heldOutside(unpinned());
  d.panels.rules.data.open.issues.push({ repo: 'sample', issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  d.panels.board.data.open = { issues: [20, 21, 22, 76, 90].map((issue) => ({ issue })) };
  deliver(w, d);
  w.reply = record({ order: [76] });
  orderFirst(w, 76);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '76'], repo: 'sample' }], 'Order first of held #76 with no pins');
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["76"]', '76', '21'], repo: 'sample' }], 'Move up of #21 after Rules answered order [76] with #76 held: #76 stays first');
});

// Bug it catches: the held issue moved was kept as a pin of its own as well, so a drag of pinned #76 onto #21 sent
// `control order 76 20 76`, and the host kept the first #76 and released it ahead of #20.
test('v2 Queue: a drag of a held issue pinned by Order first onto the queue puts it where it was dropped, once', async () => {
  const w = queue();
  const d = heldOutside(unpinned());
  d.panels.rules.data.open.issues.push({ repo: 'sample', issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  deliver(w, d);
  w.reply = record({ order: [76] });
  orderFirst(w, 76);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '76'], repo: 'sample' }], 'Order first of held #76 with no pins');
  w.reply = record({ order: [20, 76] });
  dragTo(w, bcard(w, 76), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(bodies(w)[0], { action: 'order', args: ['--was', '["76"]', '20', '76'], repo: 'sample' }, 'held #76 pinned by Order first, dragged onto #21 (queue 20, 21, 22): #76 goes after #20 only');
});

// Bug it catches: picking another project dropped the record the Board was answered with, so on coming back, before
// a new snapshot, it showed the snapshot's old pins and a Move up sent an order that dropped the pin Order first set.
// The second case: an answer that came while another project was shown was not kept for its project either.
function twoProjects(pins = [], now = T0) {
  const d = unpinned(pins, now), b = d.panels.board.data, r = d.panels.rules.data;
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop' } };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop' } };
  b.repos = r.repos = d.panels.machine.data.repos = ['sample', 'widgetshop'];
  return d;
}
test('v2 Queue: Order first, another project picked and back before the next snapshot: a Move up keeps the pin', async () => {
  const w = queue('&repo=sample&project=sample');
  deliver(w, twoProjects());
  w.reply = record({ order: [22] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '22'], repo: 'sample' }], 'Order first of #22 with no pins');
  showAt(w, 'widgetshop'); await settle();
  showAt(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22"]', '22', '21'], repo: 'sample' }], 'Move up of #21 in sample after widgetshop was picked and sample again: #22 stays first');
});
test('v2 Queue: Order first answered while another project is shown: back in its project, a Move up keeps the pin', async () => {
  const w = queue('&repo=sample&project=sample');
  deliver(w, twoProjects());
  const [rec, go] = held(record({ order: [22] }));
  w.reply = rec;
  orderFirst(w, 22);
  await settle();
  assert.equal(bodies(w).length, 1, 'Order first of #22 is out');
  showAt(w, 'widgetshop'); await settle();
  go();
  await settle(); await settle();
  showAt(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22"]', '22', '21'], repo: 'sample' }], 'Move up of #21 in sample after Order first was answered while widgetshop was shown: #22 stays first');
});
// Bug it catches: the Board's own answer that came while another project was shown was not kept for its project
// (keepFor(), panels/board.js send), so back in sample before the next snapshot a second Move up was built from the
// snapshot's pins and dropped the pin the first had set. The case above saves its pin through All open issues (hear).
test('v2 Queue: a Move up on the Board answered while another project is shown: back in its project, a Move up keeps the pin', async () => {
  const w = queue('&repo=sample&project=sample');
  deliver(w, twoProjects());
  const [rec, go] = held(record({ order: [21] }));
  w.reply = rec;
  act(bcard(w, 21), 'up').click();
  await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '21'], repo: 'sample' }], 'Move up of #21 with no pins is out');
  showAt(w, 'widgetshop'); await settle();
  go();
  await settle(); await settle();
  showAt(w, 'sample'); await settle();
  w.reply = record({ order: [21, 22] });
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21"]', '21', '22'], repo: 'sample' }], 'Move up of #22 in sample after the Board\'s Move up of #21 was answered while widgetshop was shown: #21 stays first');
});
// Bug it catches: a publish made while the other project was shown, after the answer, still carries sample's record
// read before it; dated by the page's time, it took back the pin, and back in sample a Move up sent `control order 21`.
test('v2 Queue: Order first, then a publish while another project is shown with the record read before it: a Move up keeps the pin', async () => {
  const w = queue('&repo=sample&project=sample');
  deliver(w, twoProjects());
  w.reply = record({ order: [22] }, T0);
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '22'], repo: 'sample' }], 'Order first of #22 with no pins');
  showAt(w, 'widgetshop'); await settle();
  const pub = twoProjects([], T0 + 60000), b = pub.panels.board.data, r = pub.panels.rules.data;
  b.readAt = r.readAt = iso(T0 - 3000);  // sample's record: read before the answer; the page: 40 s after it
  b.others.widgetshop.readAt = r.others.widgetshop.readAt = iso(T0 + 50000);
  next(w, pub);
  showAt(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22"]', '22', '21'], repo: 'sample' }], 'Move up of #21 in sample after a publish (page after the answer, sample read before it) came while widgetshop was shown: #22 stays first');
});
// Bug it catches: back in a project whose kept floor turns away the snapshot on screen (begun before the answer, read
// while the other project was shown), the Board kept the other project's record, so it still drew and sent to that one.
test('v2 Queue: back in a project, a snapshot older than its kept floor shows that project, and a Move up goes to it', async () => {
  const w = queue('&repo=sample&project=sample');
  deliver(w, twoProjects());
  w.reply = record({ order: [22] }, T0);
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '22'], repo: 'sample' }], 'Order first of #22 with no pins');
  // The live feed: begun after the answer, so it replaces it and sets the floor; its queue has the pinned #22 first.
  const live = twoProjects([22], T0 + 30000), q = live.panels.board.data.queue;
  q.unshift(...q.splice(q.findIndex((x) => x.issue === 22), 1));
  next(w, live);
  showAt(w, 'widgetshop'); await settle();
  next(w, twoProjects([], T0 + 15000));  // the periodic cycle: begun before the answer, published later
  showAt(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22"]', '22', '21'], repo: 'sample' }], 'Move up of #21 in sample after a snapshot begun before the answer came while widgetshop was shown: sent to sample, #22 first');
});

test('v2 Queue: Order first waits while a change from the Board is out', async () => {
  const w = queue();
  deliver(w, unpinned());
  const [rec, go] = held(record({ order: [21] }));
  w.reply = rec;
  act(bcard(w, 21), 'up').click();
  await settle();
  assert.equal(bodies(w).length, 1, 'Move up of #21 is out');
  orderFirst(w, 22);
  await settle();
  assert.deepEqual(bodies(w), [], 'Order first of #22 while the Board\'s order [21] is out sends nothing');
  assert.match(listP(w).textContent, /Wait: the build machine did not answer the last change yet/);
  go();
  await settle(); await settle();
});

test('v2 Queue: a Move up on the Board waits while Order first is out', async () => {
  const w = queue();
  deliver(w, unpinned());
  const [rec, go] = held(record({ order: [22] }));
  w.reply = rec;
  orderFirst(w, 22);
  await settle();
  assert.equal(bodies(w).length, 1, 'Order first of #22 is out');
  act(bcard(w, 21), 'up').click();
  await settle();
  assert.deepEqual(bodies(w), [], 'Move up of #21 while Rules\' order [22] is out sends nothing');
  go();
  await settle(); await settle();
});

// Bug it catches: an Undo refused while the other panel's change was out put Wait on the line in its place, so the
// change could no longer be undone from there although nothing was undone. #20 is pinned; each Undo unpins only the
// issue its change pinned, and an unpin waits as an order does.
const undoOf = (p) => p.querySelector('.board-note [data-act="undo"]');
test('v2 Queue: the Board\'s Undo refused while Order first is out keeps its Undo, and after Order first lands it keeps #22\'s pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'Move up of #21 with #20 pinned');
  const [rec, go] = held(record({ order: [22, 21, 20] }));
  w.reply = rec;
  orderFirst(w, 22);
  await settle();
  assert.equal(bodies(w).length, 1, 'Order first of #22 is out');
  undoOf(boardP(w)).click();
  await settle();
  assert.deepEqual(bodies(w), [], 'Undo of the Move up while Order first is out sends nothing');
  assert.match(boardP(w).textContent, /Wait: the build machine did not answer/);
  assert.ok(undoOf(boardP(w)), 'the Board\'s line keeps Undo after the refused Undo of the Move up of #21');
  go();
  await settle(); await settle();
  // Bug it catches: once Order first landed, a second click on that Undo sent `order 20`, which replaced [22, 21, 20]
  // and erased the pin of #22 that Order first had just set.
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'the Board\'s Undo of the Move up of #21 after Order first of #22 answered order [22, 21, 20]');
});

test('v2 Queue: the Board\'s Undo stays when a change from All open issues moves no pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'Move up of #21 with #20 pinned');
  w.reply = record({ order: [21, 20] });
  const b = listP(w).querySelector('.rules-issue[data-issue="22"] [data-act="pick"]');
  b.checked = true; b.dispatchEvent(new w.Event('change'));
  act(listP(w), 'bulk-hold').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['hold'], 'Hold of #22 from All open issues');
  assert.ok(undoOf(boardP(w)), 'the Board keeps the Undo of the Move up of #21 after Hold of #22 answered the same order [21, 20]');
});

test('v2 Queue: the Undo of Order first refused while a Move up is out keeps its Undo, and after the Move up lands it keeps #21\'s pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [22, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'Order first of #22 with #20 pinned');
  const [rec, go] = held(record({ order: [22, 21, 20] }));
  w.reply = rec;
  act(bcard(w, 21), 'up').click();
  await settle();
  assert.equal(bodies(w).length, 1, 'Move up of #21 is out');
  undoOf(listP(w)).click();
  await settle();
  assert.deepEqual(bodies(w), [], 'Undo of Order first of #22 while the Move up is out sends nothing');
  assert.match(listP(w).textContent, /Wait: the build machine did not answer/);
  assert.ok(undoOf(listP(w)), 'All open issues keeps Undo after the refused Undo of Order first of #22');
  go();
  await settle(); await settle();
  // Bug it catches: a click on the Undo then sent `order 20`, which erased the pin of #21 the Move up had set.
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['22'], repo: 'sample' }], 'the Undo of Order first of #22 after the Move up of #21 answered order [22, 21, 20]');
});

// Bug it catches: Last change here on the Rules tab lost the Undo of Order first once the Board changed a pin, though
// that Undo unpins only #22 and keeps the pin the Move up set. It stays after a Hold and after a Move up.
const LAST = 'conveyor-board-rules-last';
// The Rules tab opened again with what w kept, given a snapshot whose pins are pins: the order as it now stands.
const lastUndo = (w, pins) => {
  const r = v2({ query: '?tab=rules&view=rules', store: { [LAST]: w.localStorage.getItem(LAST) } });
  deliver(r, unpinned(pins));
  return shown(r, 'rules').querySelector('.rules-top .rules-last [data-act="undo"]');
};
test('v2 Queue: Last change here keeps the Undo of Order first after a Hold and after a Move up on the Board moved a pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [22, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20"]', '22', '20'], repo: 'sample' }], 'Order first of #22 with #20 pinned');
  w.reply = record({ order: [22, 20], held: [21] });
  act(bcard(w, 21), 'hold').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['hold'], 'Hold of #21 on the Board');
  assert.ok(lastUndo(w, [22, 20]), 'Last change here keeps the Undo of Order first of #22 after Hold of #21 answered the same order [22, 20]');
  // Bug this part catches too: the Move up only reorders the pins there are (no pin added), and the answer is that
  // order; a Last change here that kept its Undo only when a pin was added would fail here.
  w.reply = record({ order: [20, 22], held: [21] });
  act(bcard(w, 20), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["22","20"]', '20', '22'], repo: 'sample' }], 'Move up of #20 on the Board over pins [22, 20]: a reorder, no pin added');
  assert.deepEqual(JSON.parse(w.localStorage.getItem(LAST)).sample.undo, [['order-back', ['["20"]', '["22"]']]], 'the kept last change keeps its Undo after the Board answered order [20, 22]');
  assert.ok(lastUndo(w, [20, 22]), 'Last change here shows the Undo of Order first of #22 after the Board answered order [20, 22]');
});

// Bug it catches (E3): a pin change from the other panel took off an Undo that sends no order (Queue, Hold), though
// that Undo drops no pin. Each panel keeps such an Undo.
test('v2 Queue: the Board keeps the Undo of a Hold after Order first moved a pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [20], held: [21] });
  act(bcard(w, 21), 'hold').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['hold'], 'Hold of #21 on the Board');
  w.reply = record({ order: [22, 20], held: [21] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Order first of #22');
  undoOf(boardP(w)).click();
  await settle();
  assert.deepEqual(bodies(w), [{ action: 'release', args: ['21'], repo: 'sample' }], 'the Board\'s Undo of Hold of #21 after Order first answered order [22, 20]');
});

test('v2 Queue: All open issues keeps the Undo of a Hold after a Move up on the Board moved a pin', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [20], held: [22] });
  const b = listP(w).querySelector('.rules-issue[data-issue="22"] [data-act="pick"]');
  b.checked = true; b.dispatchEvent(new w.Event('change'));
  act(listP(w), 'bulk-hold').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['hold'], 'Hold of #22 from All open issues');
  w.reply = record({ order: [21, 20], held: [22] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Move up of #21 on the Board');
  assert.ok(lastUndo(w, [21, 20]), 'Last change here keeps the Undo of Hold of #22 after the Board answered order [21, 20]');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['release'], 'Undo of Hold of #22 from All open issues after the Board answered order [21, 20]');
});

// Bug it catches (E2): after an answer that came while another project was shown, back on the first project a click
// on the Undo sent `order 20` there, which erased the pin the other panel had set. It unpins only what it pinned.
test('v2 Queue: the Board\'s Undo after Order first lands while another project is shown keeps #22\'s pin', async () => {
  const w = queue();
  deliver(w, twoProjects([20]));
  showAt(w, 'sample');
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'Move up of #21 with #20 pinned');
  const [rec, go] = held(record({ order: [22, 21, 20] }));
  w.reply = rec;
  orderFirst(w, 22);
  await settle();
  undoOf(boardP(w)).click();
  await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'only Order first of #22 is sent: the Undo of the Move up waits');
  showAt(w, 'widgetshop');
  go();
  await settle(); await settle();
  showAt(w, 'sample');
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'the Board\'s Undo of the Move up of #21 after Order first of #22 answered order [22, 21, 20] for sample while widgetshop was shown');
});

test('v2 Queue: the Undo of Order first after a Move up lands while another project is shown keeps #21\'s pin', async () => {
  const w = queue();
  deliver(w, twoProjects([20]));
  showAt(w, 'sample');
  w.reply = record({ order: [22, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'Order first of #22 with #20 pinned');
  const [rec, go] = held(record({ order: [22, 21, 20] }));
  w.reply = rec;
  act(bcard(w, 21), 'up').click();
  await settle();
  undoOf(listP(w)).click();
  await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'only the Move up of #21 is sent: the Undo of Order first waits');
  showAt(w, 'widgetshop');
  go();
  await settle(); await settle();
  showAt(w, 'sample');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['22'], repo: 'sample' }], 'the Undo of Order first of #22 after the Move up of #21 answered order [22, 21, 20] for sample while widgetshop was shown');
});

// Bug it catches (E4): Last change here kept the Undo `order 20` of Order first when its record had no pins (one kept
// by an older Board) or when the pins moved in another browser tab, which this page hears of only by its snapshot. A
// click put back [20] and dropped the pins of #21 and #22.
test('v2 Rules: Last change here shows no Undo of an order kept with no pins', () => {
  const last = { sample: { what: 'Order first: #22', at: iso(T0), repo: 'sample', undo: [['order', ['20']]] } };
  const r = v2({ query: '?tab=rules&view=rules', store: { [LAST]: JSON.stringify(last) } });
  deliver(r, unpinned([22, 21, 20]));
  assert.equal(shown(r, 'rules').querySelector('.rules-top .rules-last [data-act="undo"]'), null, `Last change here with ${JSON.stringify(last.sample)} and the pins [22, 21, 20]`);
});

// Bug it catches: Last change here took off the Undo of Order first once a snapshot held other pins, though that Undo
// unpins only #22 and keeps the pin of #21 set in another browser tab.
test('v2 Queue: Last change here keeps the Undo of Order first once a snapshot holds other pins', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [22, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Order first of #22 with #20 pinned');
  assert.ok(lastUndo(w, [22, 20]), 'Last change here has the Undo of Order first of #22 while the pins are [22, 20]');
  assert.ok(lastUndo(w, [22, 21, 20]), 'Last change here keeps the Undo of Order first of #22 with a snapshot of the pins [22, 21, 20]');
});

// Bug it catches (E4): with the pins moved in another browser tab, a click on a note's Undo sent the old order and
// dropped the new pin. It unpins only what its change pinned.
test('v2 Queue: the Undo of Order first keeps the pin a snapshot shows set since', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [22, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Order first of #22 with #20 pinned');
  next(w, unpinned([22, 21, 20], T0 + 30000));  // begun after the answer: a Move up of #21 in another tab
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['22'], repo: 'sample' }], 'the Undo of Order first of #22 after a snapshot of the pins [22, 21, 20]');
});

test('v2 Queue: the Board\'s Undo of a Move up keeps the pin a snapshot shows set since', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Move up of #21 with #20 pinned');
  next(w, unpinned([22, 21, 20], T0 + 30000));  // begun after the answer: an Order first of #22 in another tab
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'the Board\'s Undo of the Move up of #21 after a snapshot of the pins [22, 21, 20]');
});

// Bug it catches (E5): a pin change from the other panel took off an Undo that only unpins (with no pins before the
// change), though an unpin keeps every other pin. Each panel keeps such an Undo.
test('v2 Queue: the Board keeps the Undo that unpins after Order first moved a pin', async () => {
  const w = queue();
  deliver(w, unpinned());
  w.reply = record({ order: [21] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  const sent = bodies(w), pinned = sent[0].args.slice(2);
  assert.deepEqual([sent[0].action, sent[0].args.slice(0, 2)], ['order', ['--was', '[]']], 'Move up of #21 with no pins');
  w.reply = record({ order: [22, ...pinned.map(Number)] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w).map((x) => x.action), ['order'], 'Order first of #22');
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: pinned, repo: 'sample' }], 'the Board\'s Undo of the Move up of #21 unpins only what it pinned');
});

// Bug it also catches: this Undo sent `control order 22`, a whole order built from this page's pins, which dropped a
// pin set in a second browser tab that no snapshot had shown here yet; `unpin 21` keeps it.
test('v2 Queue: All open issues and Last change here keep the Undo that unpins after a Move up moved a pin', async () => {
  const w = queue();
  deliver(w, unpinned());
  w.reply = record({ order: [21] });
  orderFirst(w, 21);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '21'], repo: 'sample' }], 'Order first of #21 with no pins');
  w.reply = record({ order: [21, 22] });
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21"]', '21', '22'], repo: 'sample' }], 'Move up of #22 on the Board after order [21]');
  assert.ok(lastUndo(w, [21, 22]), 'Last change here keeps the Undo of Order first of #21 after the Board answered order [21, 22]');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'the Undo of Order first of #21 over order [21, 22] unpins #21 only');
});

// Bug they catch: each panel's Undo sent the whole order saved before its change, so a pin the other panel set since
// was dropped: Undo of Order first of #21 sent `control order 20`, with the #22 the Board's Move up had pinned gone.
// The second also catches: the Board took that Undo off its line once Order first changed the pins, so it could not
// be clicked. #20 is pinned at the start; each Undo unpins only the issue its change pinned.
test('v2 Queue: Undo of Order first keeps the pin a Move up on the Board set since', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [21, 20] });
  orderFirst(w, 21);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20"]', '21', '20'], repo: 'sample' }], 'Order first of #21 with #20 pinned');
  w.reply = record({ order: [21, 22, 20] });
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21","20"]', '21', '22', '20'], repo: 'sample' }], 'Move up of #22 on the Board after order [21, 20]');
  undoOf(listP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'Undo of Order first of #21 over order [21, 22, 20]: #22 keeps its pin');
});

test('v2 Queue: the Board\'s Undo of a Move up keeps the pin Order first set since', async () => {
  const w = queue();
  deliver(w, unpinned([20]));
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20"]', '21', '20'], repo: 'sample' }], 'Move up of #21 with #20 pinned');
  w.reply = record({ order: [22, 21, 20] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21","20"]', '22', '21', '20'], repo: 'sample' }], 'Order first of #22 after order [21, 20]');
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'Undo of the Move up of #21 over order [22, 21, 20]: #22 keeps its pin');
});

// Two pinned card ids (no GitHub issue): the Board's Move down swaps them, and its Undo swaps them back.
test('v2 Queue: the Board\'s Undo of a pinned card id\'s Move down keeps the pin Order first set since', async () => {
  const [a, b] = ['c20261101T000000-sample-0', 'c20261101T000000-sample-1'];
  const w = queue();
  deliver(w, unpinned([a, b]));
  w.reply = record({ order: [b, a] });
  act(boardP(w).querySelector(`.board-pin[data-card="${a}"]`), 'pin-down').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify([a, b]), b, a], repo: 'sample' }], `Move down of ${a} in order [${a}, ${b}]`);
  w.reply = record({ order: [22, b, a] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify([b, a]), '22', b, a], repo: 'sample' }], `Order first of #22 after order [${b}, ${a}]`);
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', JSON.stringify(['22', b, a]), '22', a, b], repo: 'sample' }], `Undo of the Move down over order [22, ${b}, ${a}]: #22 keeps its pin`);
});

// A kept Undo of Order first this page cannot read (here, its pins are not a JSON list) sends nothing and says so.
test('v2 Rules: a kept Undo of Order first in a shape not read is refused, and nothing is sent', async () => {
  const bad = ['order-back', ['20', '["21"]']];
  const store = { 'conveyor-board-rules-last': JSON.stringify({ sample: { what: 'pinned first 1 issue', at: '2026-11-01T00:00:00Z', repo: 'sample', undo: [bad] } }) };
  const w = v2({ query: '?tab=rules&view=rules', store });
  deliver(w, unpinned([20]));
  act(shown(w, 'rules').querySelector('.rules-last'), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [], `kept Undo ${JSON.stringify(bad)} sends nothing`);
  assert.match(shown(w, 'rules').textContent, /Not done: this Undo cannot be read/, `kept Undo ${JSON.stringify(bad)} says why`);
});

// Bug it catches: an Undo of Order first kept by an older page is a whole order (['order', ['20']]); sent, it dropped
// each pin set since. It is kept with no Undo.
test('v2 Rules: a kept whole-order Undo of Order first from an older page has no Undo', () => {
  const old = [['order', ['20']]];
  const store = { 'conveyor-board-rules-last': JSON.stringify({ sample: { what: 'pinned first 1 issue', at: '2026-11-01T00:00:00Z', repo: 'sample', undo: old } }) };
  const w = v2({ query: '?tab=rules&view=rules', store });
  deliver(w, unpinned([21, 20]));
  const last = shown(w, 'rules').querySelector('.rules-last');
  assert.match(last.textContent, /Last change here: pinned first 1 issue/, `kept change with Undo ${JSON.stringify(old)} is shown`);
  assert.equal(act(last, 'undo'), null, `kept Undo ${JSON.stringify(old)} is not offered`);
});

// Bug it catches: Order first of an issue already first saved its issues as moved, so its Undo moved them down past
// the pins after them. An Order first that moves nothing has nothing to undo.
test('v2 Queue: Order first of the issue already first offers no Undo', async () => {
  const w = queue();
  deliver(w, unpinned([20, 21]));
  w.reply = record({ order: [20, 21] });
  orderFirst(w, 20);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20","21"]', '20', '21'], repo: 'sample' }], 'Order first of #20 with [20, 21] pinned');
  assert.equal(undoOf(listP(w)), null, 'Order first of #20 over order [20, 21] offers no Undo');
});

// Bug it catches: a held issue's pin (a held issue is in no queue) was lost by a drag, or by its Undo, which must
// unpin only the issues the drag pinned. #76 is held and pinned: the drag keeps its pin, and so does the Undo.
test('v2 Queue: the Board\'s drag and its Undo keep the held issue\'s pin', async () => {
  const w = queue();
  deliver(w, unpinned([76]));
  w.reply = record({ order: [76, 20, 22] });
  dragTo(w, bcard(w, 22), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(bodies(w).filter((b) => b.action === 'order'), [{ action: 'order', args: ['--was', '["76"]', '76', '20', '22'], repo: 'sample' }], 'drag of #22 onto #21 with held #76 pinned');
  w.reply = record({ order: [76] });
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['20', '22'], repo: 'sample' }], 'Undo of the drag over order [76, 20, 22]: #76 keeps its pin');
});

// Bug it catches: the Board's Undo, clicked after another project was picked, built the order from the pins of the
// project on screen and sent it to the project of the move: `control order 30` to sample, with #20 dropped. Then (F3)
// the refusal took the Undo off the line, so back in sample, as it says, there was none to click.
test('v2 Queue: the Board\'s Undo of a Move up kept after another project is picked sends nothing there, and works back in its project', async () => {
  const w = queue();
  const d = unpinned([20]), b = d.panels.board.data, r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  const ctl = { ...clone(b.control), order: [30] };
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(b), repo: 'widgetshop', control: ctl } } });
  Object.assign(r, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(r), repo: 'widgetshop', control: ctl } } });
  deliver(w, d);
  showAt(w, 'sample');
  w.reply = record({ order: [21, 20] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20"]', '21', '20'], repo: 'sample' }], 'Move up of #21 in sample with #20 pinned');
  showAt(w, 'widgetshop');
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [], 'Undo of the Move up in sample, with widgetshop (order [30]) on screen, sends nothing');
  assert.match(boardP(w).textContent, /Not done: that Undo is for sample; pick it to undo the change there\./);
  showAt(w, 'sample');
  undoOf(boardP(w)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'Undo of the Move up of #21, refused in widgetshop, then clicked back in sample');
});
