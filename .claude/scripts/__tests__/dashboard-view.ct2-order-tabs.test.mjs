// SPDX-License-Identifier: Apache-2.0
// Two tabs of Control Tower v2's page (index.html), each with Held & Queued (the Board: Move up) and All Open Issues
// (Order first). Bug they catch: a tab never heard a control answer given in another tab, so until its next snapshot
// its pins stayed the old ones, and an Undo that sends a whole order (`control order 20`) passed its pin check there
// and erased the pin the other tab had just set. The page's other tabs now hear each control answer
// (parts/app-pins.js). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, bcard as onBoard, act, record, expand, cases, T0 } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Queue, Held & Queued (o: more of boot()'s options); each panel read in the view that shows it (shown()).
const page = (o = {}) => v2({ query: '?tab=overview&view=board', ...o });
const boardP = (w) => shown(w, 'board');
const bcard = (w, n) => { boardP(w); return onBoard(w, n); };
const listP = (w) => { shown(w, 'rules-issues'); return expand(w, 'rules-issues'); };  // All Open Issues, opened
const note = (w) => boardP(w).querySelector('.board-note').textContent;
const undoOf = (p) => p.querySelector('.board-note [data-act="undo"]');
// Last change here, on the Rules tab's Rules view.
const lastUndo = (w) => shown(w, 'rules').querySelector('.rules-last [data-act="undo"]');
const bodies = (w) => w.posts.splice(0).map((p) => p.body);
// #20, #21 and #22 queued and listed in All open issues; pins: the order in both panels' snapshot.
function pinsSnap(pins) {
  const d = full(T0), r = d.panels.rules.data;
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
// The browser's BroadcastChannel for the tabs of one test: a message goes, as a copy and later, to each other open
// channel of its name, never to the one that sent it.
function tabsChannel() {
  const open = new Set();
  return class Chan {
    constructor(name) { this.name = name; this.onmessage = null; open.add(this); }
    postMessage(data) {
      const copy = structuredClone(data);
      open.forEach((c) => { if (c !== this && c.name === this.name) setImmediate(() => { if (c.onmessage) c.onmessage({ data: copy }); }); });
    }
  };
}

// F2: with #20 pinned, tab A moves #21 up; tab B, opened on [21, 20], uses Order first for #22. Without the fix tab A's
// Undo still checked [21, 20] against [21, 20] and sent `control order 20`, which erased #22's pin. The Undo pinned
// only #21, so it stays on the line once tab B's answer is heard, and it only unpins #21: #22 keeps its pin.
test('v2 Queue: the Board\'s Undo in one tab, once Order first in another tab added a pin, only unpins its own', async () => {
  const Chan = tabsChannel(), a = page({ channel: Chan }), b = page({ channel: Chan });
  deliver(a, pinsSnap([20]));
  a.reply = record({ order: [21, 20] });
  act(bcard(a, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args: ['--was', '["20"]', '21', '20'], repo: 'sample' }], 'tab A: Move up of #21 with #20 pinned');
  deliver(b, pinsSnap([21, 20]));
  b.reply = record({ order: [22, 21, 20] });
  orderFirst(b, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(b), [{ action: 'order', args: ['--was', '["21","20"]', '22', '21', '20'], repo: 'sample' }], 'tab B: Order first of #22 over [21, 20]');
  assert.deepEqual(bodies(a), [], 'tab A sends nothing after tab B was answered order [22, 21, 20]');
  assert.ok(undoOf(boardP(a)), 'tab A: the Undo of the Move up of #21 stays once tab B was answered order [22, 21, 20]');
  a.reply = record({ order: [22, 20] });
  undoOf(boardP(a)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'unpin', args: ['21'], repo: 'sample' }], 'tab A: the Undo of the Move up of #21 after tab B was answered order [22, 21, 20]');
});

// The proof of five slow SSH clock readings: the live feed can date a fresh snapshot seconds early. This tab moved
// #22 up, answered at T0 (12:00:01) with the order [20, 22, 21]. A snapshot that already holds #33, pinned somewhere
// this tab never hears of, comes dated T0 - 1 s (12:00:00), before that answer, so the Board keeps the answer's order.
// Bug: the next queue move sent `control order 22 20 21`, and the host dropped #33. Now the move names the pins it was
// worked out from, and the host, which holds [20, 22, 21, 33], refuses it (conveyor/tests/cardorder.test.sh).
test('v2 Queue: a queue move over pins a snapshot dated early did not replace names them, and the host\'s refusal shows', async () => {
  const w = page();
  deliver(w, pinsSnap([21]));
  w.reply = record({ order: [20, 22, 21] }, T0);
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["21"]', '20', '22', '21'], repo: 'sample' }], 'Move up of #22 with #21 pinned');
  const early = pinsSnap([20, 22, 21, 33]), at = new Date(T0 - 1000).toISOString();
  early.panels.board.data.readAt = early.panels.rules.data.readAt = at;
  next(w, early);
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: control order: the pins changed since this order was worked out; nothing changed') };
  act(bcard(w, 22), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '["20","22","21"]', '22', '20', '21'], repo: 'sample' }],
    `Move up of #22 over the answer [20, 22, 21] at T0, after a snapshot of [20, 22, 21, 33] read at ${at}`);
  assert.match(note(w), /Not done: .*the pins changed since this order was worked out/, 'the refusal is on the line');
});

// F1: with #20 and #22 pinned, tab A uses Order first for #22; tab B, opened on [22, 20], moves #21 up. Without the fix
// tab A still held the pins [22, 20], so the Undo of Order first in its note and in Last change here worked out
// `control order 20 22` from them, which erased the pin #21 had just been given. Now it works it out from [21, 20, 22].
// (#22 was pinned before, so the Undo is a whole order; an Undo of a new pin only unpins it.)
async function pinnedInOtherTab() {
  const Chan = tabsChannel(), a = page({ channel: Chan }), b = page({ channel: Chan });
  deliver(a, pinsSnap([20, 22]));
  a.reply = record({ order: [22, 20] });
  orderFirst(a, 22);
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args: ['--was', '["20","22"]', '22', '20'], repo: 'sample' }], 'tab A: Order first of #22 with [20, 22] pinned');
  deliver(b, pinsSnap([22, 20]));
  b.reply = record({ order: [21, 20, 22] });
  act(bcard(b, 21), 'up').click();
  await settle(); await settle();
  assert.deepEqual(bodies(b), [{ action: 'order', args: ['--was', '["22","20"]', '21', '20', '22'], repo: 'sample' }], 'tab B: Move up of #21 over [22, 20]');
  a.reply = record({ order: [21, 20] });
  return a;
}
test('v2 Queue: the note Undo of Order first in one tab keeps the pin a Move up in another tab set', async () => {
  const a = await pinnedInOtherTab();
  undoOf(listP(a)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args: ['--was', '["21","20","22"]', '21', '20', '22'], repo: 'sample' }], 'tab A: the note Undo of Order first of #22 after tab B was answered order [21, 20, 22]');
});
test('v2 Rules: the Undo in Last change here in one tab keeps the pin a Move up in another tab set', async () => {
  const a = await pinnedInOtherTab();
  lastUndo(a).click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args: ['--was', '["21","20","22"]', '21', '20', '22'], repo: 'sample' }], 'tab A: the Undo of Order first of #22 in Last change here after tab B was answered order [21, 20, 22]');
});

// The channel's reader takes only a message of the shape a tab sends ({repo, rec with its mode, at}): one with no
// mode, no project, a list for a record or an `at` that is no time moves no pin, and the Undo it would take off stays.
// #21 is pinned before its Move up, so its Undo is a whole order, worked out from the pins this tab heard of.
test('v2 Queue: a message from another tab in any other shape is not heard', async () => {
  const Chan = tabsChannel(), a = page({ channel: Chan }), other = new Chan('conveyor-board-control');
  deliver(a, pinsSnap([20, 21]));
  a.reply = record({ order: [21, 20] });
  act(bcard(a, 21), 'up').click();
  await settle(); await settle();
  bodies(a);
  const bad = [null, 'order 22 21 20', { repo: 'sample', rec: { order: [22, 21, 20] }, at: null }, { rec: { mode: 'auto', order: [22, 21, 20] }, at: null },
    { repo: '', rec: { mode: 'auto', order: [22, 21, 20] }, at: null }, { repo: 'sample', rec: [22, 21, 20], at: null },
    { repo: 'sample', rec: { mode: 'auto', order: [22, 21, 20] }, at: 'soon' }];
  for (const m of bad) {
    other.postMessage(m);
    await settle(); await settle();
    assert.ok(undoOf(boardP(a)), `tab A keeps the Undo of the Move up of #21 after the message ${JSON.stringify(m)}`);
  }
  undoOf(boardP(a)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args: ['--was', '["21","20"]', '20', '21'], repo: 'sample' }], 'tab A: the Undo of the Move up of #21 over [21, 20] after messages it does not read');
});

// The finding's proof: tab A at https://localhost:<port>/ and tab B at https://127.0.0.1:<port>/ are of two origins,
// so they share no BroadcastChannel (a channel class each). Bug it catches: tab A never heard tab B's answer, and its
// Undo sent `control order 20`, which the host saved over tab B's pin. Now the Undo names the pins it was worked out
// from, the host refuses it (`control order --was`, t_cardorderwas), and tab A says so. F2: the Board's Move up, tab B's
// Order first; F1: tab A's Order first and its note Undo, tab B's Move up. Tab A starts with the pins start, the pin it
// moves among them, so its Undo is a whole order (an Undo of a new pin only unpins it, which keeps every other pin).
const refused = { ok: false, status: 409, text: () => Promise.resolve('conveyor: control order: the pins changed since this order was worked out; nothing changed') };
async function otherAddress(f, start, mine, bPins, theirs, args, where) {
  const a = page({ channel: tabsChannel() }), b = page({ channel: tabsChannel() });
  deliver(a, pinsSnap(start));
  mine(a); await settle(); await settle();
  deliver(b, pinsSnap(bPins));
  theirs(b); await settle(); await settle();
  bodies(a); bodies(b);
  a.reply = refused;
  undoOf(where(a)).click();
  await settle(); await settle();
  assert.deepEqual(bodies(a), [{ action: 'order', args, repo: 'sample' }], `${f}: tab A's Undo after tab B, at another address, was answered order ${JSON.stringify(bPins)}`);
  assert.match(where(a).querySelector('.board-note, .rules-note').textContent, /Not done: .*the pins changed since this order was worked out/, `${f}: tab A says the host refused its Undo ${JSON.stringify(args)}`);
}
test('v2 Queue F2: the Board\'s Undo in a tab at another address names its pins, and says the refusal', () => otherAddress('F2', [20, 21],
  (a) => { a.reply = record({ order: [21, 20] }); act(bcard(a, 21), 'up').click(); }, [21, 20],
  (b) => { b.reply = record({ order: [22, 21, 20] }); orderFirst(b, 22); }, ['--was', '["21","20"]', '20', '21'], (a) => boardP(a)));
test('v2 Queue F1: the Undo of Order first in a tab at another address names its pins, and says the refusal', () => otherAddress('F1', [20, 22],
  (a) => { a.reply = record({ order: [22, 20] }); orderFirst(a, 22); }, [22, 20],
  (b) => { b.reply = record({ order: [21, 22, 20] }); act(bcard(b, 21), 'up').click(); }, ['--was', '["22","20"]', '20', '22'], (a) => listP(a)));
