// SPDX-License-Identifier: Apache-2.0
// The two Overview panels that set the pick order, Held and queued issues (the Board: Move up, Move down, a drag)
// and All open issues (Order first), each send a whole `control order` built from the pins they show. Bug they catch:
// each kept only the record its own answer brought, so an order sent from one after the other's change, before the
// next snapshot, was built from the older pins and dropped the pin the other had just set. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, settle, full, bcard, act, record, panel, dragTo, cases, clone, pickProject, next, T0 } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const listP = (w) => panel(w, 'rules-issues');
// No pins in either panel's snapshot (or pins); #20, #21 and #22 queued, and listed in All open issues.
function unpinned(pins = [], now = T0) {
  const d = full(now), r = d.panels.rules.data;
  d.panels.board.data.control.order = pins.slice();
  r.control.order = pins.slice();
  r.open.issues = [20, 21, 22].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: ['P2'], created: '2026-11-01T00:00:00Z' }));
  return d;
}
const orderFirst = (w, n) => {
  const b = listP(w).querySelector(`.rules-issue[data-issue="${n}"] [data-act="pick"]`);
  b.checked = true; b.dispatchEvent(new w.Event('change'));
  act(listP(w), 'bulk-order').click();
};
const bodies = (w) => w.posts.splice(0).map((p) => p.body);
// An answer that comes only when the test lets it: the change stays out until then.
const held = (rec) => { let go; const out = new Promise((r) => { go = r; }); return [{ ...rec, text: () => out.then(() => rec.text()) }, go]; };

test('Order first after a Move up on the Board, before the next snapshot, keeps the pin the Move up set', async () => {
  const w = boot();
  deliver(w, unpinned());
  w.reply = record({ order: [21] });
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['21'], repo: 'sample' }], 'Move up of #21 with no pins');
  w.reply = record({ order: [22, 21] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22', '21'], repo: 'sample' }], 'Order first of #22 after the Board answered order [21]: #21 keeps its pin');
});

test('a Move up on the Board after Order first, before the next snapshot, keeps the pin Order first set', async () => {
  const w = boot();
  deliver(w, unpinned());
  w.reply = record({ order: [22] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22'], repo: 'sample' }], 'Order first of #22 with no pins');
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22', '21'], repo: 'sample' }], 'Move up of #21 after Rules answered order [22]: #22 stays first');
});

// Bug it catches: the Board kept only queued pins and pins above every open issue, so a move in the queue after
// Order first on held #76 (with #90 open, so #76 is not the newest) sent `control order 21` and dropped #76's pin.
test('a Move up on the Board after Order first on a held issue keeps that pin', async () => {
  const w = boot();
  const d = unpinned();
  d.panels.rules.data.open.issues.push({ repo: 'sample', issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  d.panels.board.data.open = { issues: [20, 21, 22, 76, 90].map((issue) => ({ issue })) };
  deliver(w, d);
  w.reply = record({ order: [76] });
  orderFirst(w, 76);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['76'], repo: 'sample' }], 'Order first of held #76 with no pins');
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['76', '21'], repo: 'sample' }], 'Move up of #21 after Rules answered order [76] with #76 held: #76 stays first');
});

// Bug it catches: the held issue moved was kept as a pin of its own as well, so a drag of pinned #76 onto #21 sent
// `control order 76 20 76`, and the host kept the first #76 and released it ahead of #20.
test('a drag of a held issue pinned by Order first onto the queue puts it where it was dropped, once', async () => {
  const w = boot();
  const d = unpinned();
  d.panels.rules.data.open.issues.push({ repo: 'sample', issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  deliver(w, d);
  w.reply = record({ order: [76] });
  orderFirst(w, 76);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['76'], repo: 'sample' }], 'Order first of held #76 with no pins');
  w.reply = record({ order: [20, 76] });
  dragTo(w, bcard(w, 76), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(bodies(w)[0], { action: 'order', args: ['20', '76'], repo: 'sample' }, 'held #76 pinned by Order first, dragged onto #21 (queue 20, 21, 22): #76 goes after #20 only');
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
test('Order first, another project picked and back before the next snapshot: a Move up keeps the pin', async () => {
  const w = boot({ query: '?repo=sample&project=sample' });
  deliver(w, twoProjects());
  w.reply = record({ order: [22] });
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22'], repo: 'sample' }], 'Order first of #22 with no pins');
  pickProject(w, 'widgetshop'); await settle();
  pickProject(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22', '21'], repo: 'sample' }], 'Move up of #21 in sample after widgetshop was picked and sample again: #22 stays first');
});
test('Order first answered while another project is shown: back in its project, a Move up keeps the pin', async () => {
  const w = boot({ query: '?repo=sample&project=sample' });
  deliver(w, twoProjects());
  const [rec, go] = held(record({ order: [22] }));
  w.reply = rec;
  orderFirst(w, 22);
  await settle();
  assert.equal(bodies(w).length, 1, 'Order first of #22 is out');
  pickProject(w, 'widgetshop'); await settle();
  go();
  await settle(); await settle();
  pickProject(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22', '21'], repo: 'sample' }], 'Move up of #21 in sample after Order first was answered while widgetshop was shown: #22 stays first');
});
// Bug it catches: back in a project whose kept floor turns away the snapshot on screen (begun before the answer, read
// while the other project was shown), the Board kept the other project's record, so it still drew and sent to that one.
test('back in a project, a snapshot older than its kept floor shows that project, and a Move up goes to it', async () => {
  const w = boot({ query: '?repo=sample&project=sample' });
  deliver(w, twoProjects());
  w.reply = record({ order: [22] }, T0);
  orderFirst(w, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22'], repo: 'sample' }], 'Order first of #22 with no pins');
  // The live feed: begun after the answer, so it replaces it and sets the floor; its queue has the pinned #22 first.
  const live = twoProjects([22], T0 + 30000), q = live.panels.board.data.queue;
  q.unshift(...q.splice(q.findIndex((x) => x.issue === 22), 1));
  next(w, live);
  pickProject(w, 'widgetshop'); await settle();
  next(w, twoProjects([], T0 + 15000));  // the periodic cycle: begun before the answer, published later
  pickProject(w, 'sample'); await settle();
  act(bcard(w, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['22', '21'], repo: 'sample' }], 'Move up of #21 in sample after a snapshot begun before the answer came while widgetshop was shown: sent to sample, #22 first');
});

test('Order first waits while a change from the Board is out', async () => {
  const w = boot();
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

test('a Move up on the Board waits while Order first is out', async () => {
  const w = boot();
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
// change could no longer be undone from there although nothing was undone. #20 is pinned, so each Undo sends an order.
const undoOf = (p) => p.querySelector('.board-note [data-act="undo"]');
test('the Board\'s Undo refused while Order first is out keeps its Undo, and it sends the old order later', async () => {
  const w = boot();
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
  undoOf(panel(w, 'board')).click();
  await settle();
  assert.deepEqual(bodies(w), [], 'Undo of the Move up while Order first is out sends nothing');
  assert.match(panel(w, 'board').textContent, /Wait: the build machine did not answer/);
  assert.ok(undoOf(panel(w, 'board')), 'the Board\'s line keeps Undo after the refused Undo of the Move up of #21');
  go();
  await settle(); await settle();
  w.reply = record({ order: [22, 20] });
  undoOf(panel(w, 'board')).click();
  await settle(); await settle();
  assert.equal(bodies(w)[0].action, 'order', 'the kept Undo of the Move up of #21 sends an order once nothing is out');
});

test('the Undo of Order first refused while a Move up is out keeps its Undo', async () => {
  const w = boot();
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
});
