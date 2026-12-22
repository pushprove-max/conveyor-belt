// SPDX-License-Identifier: Apache-2.0
// The Board's control answers that come while the page moves on (panels/board.js send, heard, keepFor, render): an
// answer for a project no longer shown, a Hold answer against a newer snapshot, and a chain of seat sends while another
// panel is clicked. Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and
// dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, iso, clone, next, settle, act, bcard, inCol, record, cases, panel, note, CONTROL } from './dashboard-view.helpers.mjs';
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

  // Queue #76 between #20's Hold and late Queue so either the old snapshot time or the Hold time puts #20 first.
  w.reply = record({ held: [20] }, T0 + 1000);
  act(bcard(w, 76), 'release').click(); await settle(); await settle();
  w.reply = new Promise((r) => { answer = r; });
  act(bcard(w, 20), 'release').click();
  showAt(w, 'widgetshop');
  answer(record({ held: [] }, T0 + 2000)); await settle(); await settle();
  showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'queue'), [76, 20, 21, 22], 'a late Queue keeps its move time back in the snapshot column');
});

// Bug it catches: Pause answered 504 while the panel showed its loading state (another project picked, its data not
// in yet: app-feed.js puts a skeleton in the panel body), so the failure had no line to go in; the next draw built an
// empty line in place of the failure kept for that panel.
test('Board: a Pause failure that comes while the panel is loading shows when the panel is drawn again', async () => {
  const d = full();
  const w = v2({ query: '?tab=overview&view=active&project=sample' }); next(w, d);
  const loop = shown(w, 'board-loop');
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(loop, 'pause').click(); await settle();
  loop.querySelector('.panel-body').replaceChildren(w.document.createElement('div'));  // the loading state's skeleton
  answer({ ok: false, status: 504, text: () => Promise.resolve('devbox did not finish in time; the change may or may not have been made') });
  await settle(); await settle();
  next(w, clone(d)); await settle();
  const line = loop.querySelector('.board-note');
  assert.ok(line, 'the Pause and stop panel has its line again');
  assert.match(line.textContent, /^Not done: .*did not finish in time/, line.textContent);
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
  const insp = () => shown(w, 'board').querySelector('.board-inspector[data-issue="20"]');
  act(insp(), 'seats-pick').click(); await settle(); await settle();
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(insp(), 'seats-apply').click();
  const done = { ok: true, status: 200, text: () => Promise.resolve('done') };
  w.reply = done;
  const other = shown(w, 'board-loop').querySelector('.board-note');
  other.dispatchEvent(new w.Event('click', { bubbles: true }));
  answer(done);
  for (let i = 0; i < 8; i++) await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 4, 'the pick and three seats were sent');
  assert.equal(other.textContent, '');
  shown(w, 'board');
  assert.match(note(w), /^Done\./);
});

// Bug it catches: a control record answered on Rules before the Board had a part (the Rules tab's snapshot holds the
// Rules part alone) was dropped by hear(), so the Board's first draw, from a snapshot read before the answer, showed
// the old mode.
test('Board: a control record answered before the Board first drew stands at its first draw', () => {
  const d = full(); delete d.panels.board;
  const w = v2({ query: '?tab=rules' }); next(w, d);
  w.DASH_APP.control.answered(null, 'sample', { ...CONTROL, mode: 'pause' }, T0 + 60000, false);
  const loop = shown(w, 'board-loop');
  next(w, full());
  assert.equal(loop.querySelector('.board-state').dataset.state, 'paused');
});

// Bug it catches: a first click in Push and tests took the arming from Health's Push now and stopped its timer, but
// did not draw Health again, so Health kept "Click again" (data-armed) after its arming had ended.
test('Health: a Push landed armed in Push and tests ends the arming Health\'s Push now shows', async () => {
  const d = full(), landed = [{ card: 'c5-7', issue: 7 }], fullTest = { command: true, why: null, running: null, last: null };
  Object.assign(d.panels.board.data, { unpushed: landed, fullTest });
  Object.assign(d.panels.health.data.records[0], { unpushed: landed, fullTest });
  const w = v2({ query: '?tab=overview&view=health' }); next(w, d);
  const healthNow = () => shown(w, 'health').querySelector('button[data-act="push-now"]');
  healthNow().click();
  assert.equal(healthNow().dataset.armed, '', 'Health armed by its first click');
  act(shown(w, 'board-push'), 'push-landed').click();
  await settle();
  assert.equal(healthNow().dataset.armed, undefined, 'Health still shows its arming');
  assert.equal(healthNow().textContent, 'Push now');
});

// Bug it catches: a refusal for sample that came after widgetshop was picked replaced widgetshop's Done line, and so
// its Undo: the line on screen was kept from a late Done alone, not from a late refusal or failure.
test('Board: a late refusal for another project keeps the Undo of the project on screen', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=overview&view=board&project=sample' }); next(w, d);
  let refuse;
  w.reply = { ok: false, status: 409, text: () => new Promise((r) => { refuse = () => r('the pins changed since this order was worked out'); }) };
  act(bcard(w, 20), 'hold').click(); await settle();
  showAt(w, 'widgetshop');
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const undo = () => panel(w, 'board').querySelector('.board-note [data-act="undo"]');
  assert.ok(undo(), `widgetshop's Done has its Undo: ${note(w)}`);
  refuse(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.repo]), [['hold', 'sample'], ['hold', 'widgetshop']]);
  assert.ok(undo(), `sample's late refusal left widgetshop's Undo: ${note(w)}`);
});

// Bug it catches (self-heals entry h4e7c568e1418): holding two issues via Select in sample, waiting for "Held 2 issues",
// and then switching to widgetshop left sample's untagged batch result above widgetshop's lists.
test('Board: switching projects after a completed batch does not leave the previous project\'s untagged result on screen', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=overview&view=board&project=sample' }); next(w, d);
  const p = panel(w, 'board');
  bcard(w, 20).querySelector('.sel-box').click();
  bcard(w, 21).querySelector('.sel-box').click();
  w.reply = record({ held: [76, 20, 21] });
  act(p, 'sel-hold').click();
  for (let i = 0; i < 6; i++) await settle();
  assert.match(note(w), /Held 2 issues/, `batch did not finish in sample: ${note(w)}`);
  showAt(w, 'widgetshop');
  assert.equal(note(w), '', `sample's untagged batch result stayed above widgetshop's lists: ${note(w)}`);
  showAt(w, 'sample');
  assert.match(note(w), /Held 2 issues/, `sample's batch result did not return on switch back: ${note(w)}`);
});
