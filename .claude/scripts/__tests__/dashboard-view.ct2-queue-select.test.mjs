// SPDX-License-Identifier: Apache-2.0
// Select on Control Tower v2's Queue page (parts/board-select.js), in jsdom: a box on each row of Held and Queue, Select
// all of a group, the bar at the foot and its actions (Start now, Release hold, Hold, Depends on…), each sent for each
// selected row as the row's own button sends it. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { advance, deliver, next, settle, withOpen, newCopy, tick, column, bcard, act, note, P, cases, clone, css } from './dashboard-view.helpers.mjs';
import { queue, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const CARD = 'c20261109T100000-sample-0', QCARD = 'c20261109T110000-sample-0';
// A queued card with no GitHub issue (not held): the Queue's group of cards to build next lists it.
const queued = (card) => ({ card, title: `Card ${card}`, kind: 'Test fix', cardKind: 'test', priority: 'P2', created: '2026-11-01T00:00:00Z', held: false, waitsFor: [], rule: null });
const mine = (issue) => ({ repo: 'sample', issue, title: `Held ${issue}`, url: `${P}/${issue}`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }] });
// The open issues of withOpen(): #76 held by you, #40 and #41 held by the label backlog (one group), #42 skipped by a
// standing rule; #20, #21 and #22 queued. more: issues held by you added; a held follow-up card with no issue.
function snap(more = []) {
  const d = withOpen(), b = d.panels.board.data;
  b.open.held = b.open.held.concat(more.map(mine));
  b.control.held = [76, ...more];
  b.cards = [{ card: CARD, title: '[P2] f.sh:1 Held follow-up.', kind: 'Review follow-up of #17', cardKind: 'followup', priority: 'P2', created: '2026-11-09T10:00:00Z', held: true, waitsFor: [], rule: null }];
  return d;
}
const page = (d) => { const w = queue(); deliver(w, d); return w; };
const selectBtn = (w, col) => column(w, col).querySelector(`.board-head > [data-act="select-${col}"]`);
const box = (row) => row.querySelector('.sel-box');
const checked = (w) => Array.from(column(w, 'held').ownerDocument.querySelectorAll('.board [data-sel]'))
  .filter((r) => box(r).getAttribute('aria-checked') === 'true').map((r) => r.dataset.issue || r.dataset.card);
const selBar = (w) => column(w, 'held').ownerDocument.querySelector('.board-selbar');
const barBtn = (w, a) => selBar(w).querySelector(`[data-act="${a}"]`);
const groupOf = (w, n) => bcard(w, n).closest('details');
const controls = (w) => w.posts.splice(0).filter((p) => p.url === 'control').map((p) => [p.body.action, ...p.body.args]);

// The Board's priority filter (the view bar's select): '' for any priority.
const prio = (w, v) => { const s = w.document.querySelector('.board-viewbar [data-act="bprio"]'); s.value = v; s.dispatchEvent(new w.Event('change')); };
const ROWS = '.board-col li.bcard, .board-col li.row, .board-col li.board-pin';
const OWN = ['depends', 'now', 'release', 'hold', 'up', 'down', 'seats', 'seats-pick', 'unpin', 'pin-up', 'pin-down'].map((a) => `[data-act="${a}"]`).join(', ');

// Bugs it catches: Select that leaves a row with no box or with its own buttons (a press would start, hold or unpin
// it; a pinned card id was left out), Select that drops a row's own lines (Next in the queue, an umbrella's slices),
// Select all that checks the rows of another group or a row the filter hides, Done that keeps the selection or leaves
// the rows without their buttons, and a bar that is missing an action or its count.
test('Select: a box on each row of both lists, Select all of one group in view, the bar, and Done clears it', () => {
  const d = snap(), b = d.panels.board.data;
  b.cards.push(queued(QCARD));
  b.control = { ...b.control, order: [QCARD] };
  b.queue.find((x) => x.issue === 20).next = 1;
  b.open.held.find((x) => x.issue === 76).umbrella = [20, 21];
  const w = page(d);
  assert.equal(selectBtn(w, 'queue').textContent, 'Select', 'the Queue head has Select');
  selectBtn(w, 'held').click();
  assert.deepEqual([selectBtn(w, 'held').textContent, selectBtn(w, 'queue').textContent], ['Done', 'Done'], 'one press turns Select on for both lists');
  const rows = Array.from(w.document.querySelectorAll(ROWS));
  assert.ok(rows.length >= 8, 'rows of both lists');
  assert.ok(column(w, 'queue').querySelector(`.board-pin[data-card="${QCARD}"] .sel-box`), 'the pinned card id has a box');
  rows.forEach((r) => {
    assert.equal(box(r) && box(r).getAttribute('role'), 'checkbox', `a box on ${r.dataset.issue || r.dataset.card}`);
    assert.equal(r.querySelector(OWN), null, `no own button on ${r.dataset.issue || r.dataset.card}`);
  });
  assert.match(bcard(w, 20).textContent, /Next in the queue/, 'Select keeps the row\'s line Next in the queue');
  assert.ok(bcard(w, 76).querySelector('.board-slices'), 'Select keeps the umbrella\'s slices');
  bcard(w, 76).click();
  assert.deepEqual(checked(w), ['76'], 'a press on a row checks it');
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '1 selected');
  assert.deepEqual(Array.from(selBar(w).querySelectorAll('button'), (b) => b.textContent), ['Start now', 'Release hold', 'Hold', 'Depends on…', 'Close issue', 'Clear']);
  prio(w, 'P3');  // #41 (P1) of the label group, and #76 (P2), go out of view; #40 (P3) shows
  const all = act(groupOf(w, 40), 'select-all');
  assert.equal(all.textContent, 'Select all 1', 'the label group: its 1 issue in view');
  all.click();
  assert.equal(act(groupOf(w, 40), 'select-all').textContent, 'Clear these 1');
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '2 selected', '#76, out of view, stays checked');
  prio(w, '');
  assert.deepEqual(checked(w).sort(), ['40', '76'], 'Select all checked only its group\'s issue in view: not #41, which the filter hid');
  bcard(w, 76).click();
  assert.deepEqual(checked(w), ['40'], 'a second press clears the row');
  selectBtn(w, 'queue').click();
  assert.equal(w.document.querySelector('.board .sel-box'), null, 'Done: no box');
  assert.equal(selBar(w), null, 'Done: no bar');
  assert.ok(act(bcard(w, 76), 'depends') && act(bcard(w, 20), 'depends'), 'Done: the rows have their own buttons again');
  selectBtn(w, 'held').click();
  assert.deepEqual(checked(w), [], 'Done cleared the selection');
});

// Bug it catches: a row first drawn while Select was on kept its node after Done (rows()), with no drag and no arrow
// keys; and a row drawn before Select kept its arrow keys while Select was on.
test('Select: after Done, a row first drawn in Select mode has its arrow keys, and no row has them while Select is on', async () => {
  const w = page(snap());
  const left = (n) => bcard(w, n).dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
  selectBtn(w, 'held').click();
  const later = snap();
  later.panels.board.data.queue.push({ repo: 'sample', card: null, issue: 25, title: 'New one', url: `${P}/25`, priority: 'P2', followup: false, retried: false });
  next(w, later);
  w.posts.splice(0);
  left(20);
  await settle();
  assert.deepEqual(controls(w), [], 'ArrowLeft on #20 while Select is on holds nothing');
  selectBtn(w, 'held').click();
  assert.equal(bcard(w, 25).getAttribute('draggable'), 'true', '#25, first drawn in Select mode, can be dragged after Done');
  left(25);
  await settle();
  assert.deepEqual(controls(w), [['hold', '25']], 'ArrowLeft on #25 after Done holds it');
});

// Bugs it catches: the bar sending one action for all, another action than the row's own, or skipping an issue; a
// result line that does not name them; issues done that stay in the selection.
test('Select: Start now on three issues posts the row\'s own now for each, and the line names them', async () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  [76, 20, 21].forEach((n) => bcard(w, n).click());
  // Bug it catches: the sticky part was a box that held the bar alone, so the bar scrolled away with the lists' end.
  // jsdom has no layout: the check is which part the stylesheet makes sticky, and that its parent holds the lists.
  w.document.head.append(Object.assign(w.document.createElement('style'), { textContent: css }));
  const sticky = [selBar(w), selBar(w).parentElement].filter((e) => w.getComputedStyle(e).position === 'sticky');
  assert.equal(sticky.length, 1, 'one part of the bar is sticky');
  assert.ok(sticky[0].parentElement.querySelector('.board-col[data-col="queue"] .bcard'), 'the sticky part sits in the panel that holds the lists');
  w.posts.splice(0);
  barBtn(w, 'sel-now').click();
  await settle();
  assert.deepEqual(controls(w), [['now', '76'], ['now', '20'], ['now', '21']], 'one control now an issue, one after the other');
  assert.match(note(w), /Started 3 issues: #76, #20, #21\./);
  assert.equal(selBar(w), null, 'the issues done left the selection');
});

// Bug it catches: a batch sent each request to the project on screen, so a project picked while it was out had the
// rest of the batch's issue numbers held in it.
test('Select: a batch goes to the project of the press when another project is picked while it is out', async () => {
  const w = queue(), d = snap(), b = d.panels.board.data, r = d.panels.rules.data;
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop' } };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop' } };
  b.repos = r.repos = d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  showAt(w, 'sample');
  selectBtn(w, 'held').click();
  [20, 21].forEach((n) => bcard(w, n).click());
  w.posts.splice(0);
  let answer;
  w.reply = new Promise((res) => { answer = () => res({ ok: true, status: 200, text: () => Promise.resolve('sent to main') }); });
  barBtn(w, 'sel-hold').click();
  await settle();
  showAt(w, 'widgetshop');
  answer(); w.reply = null;
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).filter((p) => p.url === 'control').map((p) => [p.body.action, ...p.body.args, p.body.repo]),
    [['hold', '20', 'sample'], ['hold', '21', 'sample']], 'both holds go to sample, where Hold was pressed');
});

// Bugs it catches: Release hold sent for an issue that is not held (the host would refuse, or release a hold the owner
// did not mean), a skip the line does not say, a failed issue taken out of the selection, and a reason's code shown
// with its backticks.
test('Select: Release hold skips the issues not held, says why, and a failed issue stays selected', async () => {
  const w = page(snap([78]));
  selectBtn(w, 'held').click();
  [76, 78, 20, 40].forEach((n) => bcard(w, n).click());
  w.posts.splice(0);
  let calls = 0;
  Object.defineProperty(w, 'reply', { configurable: true, get: () => (calls++ === 1 ? { ok: false, status: 409, text: () => Promise.resolve('conveyor: #78 is busy: run `conveyor.sh retry 78`') } : undefined) });
  barBtn(w, 'sel-release').click();
  await settle();
  assert.deepEqual(controls(w), [['release', '76'], ['release', '78']], 'only the issues held by you');
  const line = note(w);
  assert.match(line, /Released 1 issue: #76\./);
  assert.match(line, /Skipped 2: not held \(#20\); not held by you \(#40\)\./);
  assert.match(line, /Not done for #78: .*#78 is busy/);
  assert.ok(!line.includes('`'), `no backtick in the line: ${line}`);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.board-selresult code'), (c) => c.textContent), ['conveyor.sh retry 78'], 'the reason\'s command is a code span');
  assert.deepEqual(checked(w).sort(), ['20', '40', '78'], '#76 done left; #78 failed and the skipped ones stay');
});

// Bugs it catches: a selection lost when the page draws again, one that keeps an issue no list has any more (the bar
// would act on it), one emptied while GitHub did not list the issues (no list is known then), and a batch then that
// sent nothing for the cards with no GitHub issue the Board still lists, and did not say why for the issue it skipped.
test('Select: the selection stays through a new snapshot, and an issue that left the lists leaves it', async () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  [76, 40, 20].forEach((n) => bcard(w, n).click());
  const later = snap();
  later.panels.board.data.open.held = later.panels.board.data.open.held.filter((x) => x.issue !== 40);
  next(w, later);
  assert.deepEqual(checked(w).sort(), ['20', '76'], '#40 left the lists and the selection');
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '2 selected');
  const unlisted = snap();
  unlisted.panels.board.data.queue = null;
  next(w, unlisted);
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '2 selected', 'no list of the queue: #20 stays selected');
  w.document.querySelector(`.board-col[data-col="held"] [data-card="${CARD}"]`).click();
  w.posts.splice(0);
  barBtn(w, 'sel-release').click();
  await settle();
  assert.deepEqual(controls(w), [['release', '76'], ['release', CARD]], 'the held issue and the held card are released');
  assert.match(note(w), /Skipped 1: GitHub did not list it \(#20\)\./);
});

// Bugs it catches: a follow-up card with no issue that cannot be selected, Hold, Start now or Release hold sent with
// no card id, and Depends on… sent for a card with no issue (the host writes a Depends on: line to an issue only).
test('Select: a card with no issue is held, started and released by its card id, and Depends on… skips it', async () => {
  const d = snap();
  d.panels.board.data.cards.push(queued(QCARD));
  const w = page(d), cardRow = (col, id) => w.document.querySelector(`.board-col[data-col="${col}"] [data-card="${id}"]`);
  selectBtn(w, 'held').click();
  cardRow('held', CARD).click();
  cardRow('queue', QCARD).click();
  bcard(w, 20).click();
  w.posts.splice(0);
  barBtn(w, 'sel-hold').click();
  await settle();
  assert.deepEqual(controls(w), [['hold', QCARD], ['hold', '20']], 'the queued card is held by its card id; the held card is skipped by Hold');
  assert.match(note(w), new RegExp(`Skipped 1: already held \\(${CARD}\\)`));
  assert.deepEqual(checked(w), [CARD, CARD], 'the skipped card stays selected (Held and Queue both list it); the queued card and #20, held, left');
  cardRow('queue', QCARD).click();
  barBtn(w, 'sel-now').click();
  await settle();
  assert.deepEqual(controls(w), [['now', CARD], ['now', QCARD]], 'Start now goes to each card by its card id');
  cardRow('held', CARD).click();
  barBtn(w, 'sel-release').click();
  await settle();
  assert.deepEqual(controls(w), [['release', CARD]], 'the card is released by its card id');
  w.document.querySelector(`.board-col[data-col="held"] [data-card="${CARD}"]`).click();
  bcard(w, 21).click();
  barBtn(w, 'sel-depends').click();
  const f = selBar(w).querySelector('[data-act="sel-dep-input"]');
  f.value = '7'; f.dispatchEvent(new w.Event('input'));
  barBtn(w, 'sel-dep-add').click();
  await settle();
  assert.deepEqual(controls(w), [['depends', '21', 'add', '7']], 'Depends on… for the issue only');
  assert.match(note(w), new RegExp(`Skipped 1: no GitHub issue \\(${CARD}\\)`));
});

// Bugs it catches: Close issue that closes on the first press, an armed state that never ends (a press much later
// closes issues the owner no longer meant), or that a press elsewhere does not end, an armed state lost when the bar
// is drawn again with new data, close-issue sent for a card with no GitHub issue, and a line that does not name the
// issues closed.
test('Select: Close issue needs a second press within 6 s, then closes each selected issue', async () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  [76, 20].forEach((n) => bcard(w, n).click());
  w.document.querySelector(`.board-col[data-col="held"] [data-card="${CARD}"]`).click();
  w.posts.splice(0);
  barBtn(w, 'sel-close').click();
  assert.equal(barBtn(w, 'sel-close').textContent, 'Click again to close 2 issues', 'the card with no issue is not counted');
  next(w, snap());
  assert.equal(barBtn(w, 'sel-close').getAttribute('aria-pressed'), 'true', 'a new snapshot keeps it armed');
  advance(w, 5999);
  assert.equal(barBtn(w, 'sel-close').getAttribute('aria-pressed'), 'true', 'still armed just before 6 s');
  advance(w, 1);
  assert.equal(barBtn(w, 'sel-close').textContent, 'Close issue', 'the armed state ends at 6 s');
  barBtn(w, 'sel-close').click();
  selBar(w).querySelector('.sel-count').click();
  assert.equal(barBtn(w, 'sel-close').textContent, 'Close issue', 'a press elsewhere ends the armed state');
  barBtn(w, 'sel-close').click();
  await settle();
  assert.deepEqual(controls(w), [], 'a first press sends nothing');
  barBtn(w, 'sel-close').click();
  await settle();
  assert.deepEqual(controls(w), [['close-issue', '76'], ['close-issue', '20']], 'the close route once for each selected issue');
  assert.match(note(w), /Closed 2 issues: #76, #20\./);
  assert.match(note(w), new RegExp(`Skipped 1: no GitHub issue \\(${CARD}\\)`));
});

// Bug it catches: Enter held down on Close issue repeats its keydown, and each repeat presses the button: the first
// arms it and a repeat confirmed it, so one key press closed issues. jsdom does not press a button on Enter: the check
// is that the repeat's press is cancelled, and that a new Enter is not.
test('Select: Close issue ignores a held Enter\'s repeats', async () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  bcard(w, 76).click();
  barBtn(w, 'sel-close').click();
  const enter = (repeat) => { const e = new w.KeyboardEvent('keydown', { key: 'Enter', repeat, bubbles: true, cancelable: true }); barBtn(w, 'sel-close').dispatchEvent(e); return e.defaultPrevented; };
  assert.equal(enter(true), true, 'a repeat of Enter does not press it');
  assert.equal(barBtn(w, 'sel-close').getAttribute('aria-pressed'), 'true', 'still armed after the repeat');
  assert.equal(enter(false), false, 'a new Enter presses it');
});

// Bug it catches: a Board shortcut (n, pressed twice, opens and closes the Action Dock) left Close issue armed, as only
// Enter and Space counted as a press: the next press on it closed issues instead of asking again.
test('Select: a shortcut key ends an armed Close issue', () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  bcard(w, 76).click();
  barBtn(w, 'sel-close').click();
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'n', bubbles: true, cancelable: true }));
  assert.equal(barBtn(w, 'sel-close').getAttribute('aria-pressed'), 'false');
});

// Bug it catches: a right press on a link opens the browser's menu, which takes the button's release, so no click or
// auxclick reaches the page and Close issue stayed armed: the next press on it closed issues instead of asking again.
// The press alone (pointerdown) is sent, as the browser sends it before the menu opens.
test('Select: a right press elsewhere ends an armed Close issue, before any menu', () => {
  const w = page(snap());
  selectBtn(w, 'held').click();
  bcard(w, 76).click();
  barBtn(w, 'sel-close').click();
  bcard(w, 20).querySelector('a').dispatchEvent(new w.MouseEvent('pointerdown', { button: 2, bubbles: true, cancelable: true }));
  assert.equal(barBtn(w, 'sel-close').textContent, 'Close issue');
});

// Bug it catches: an armed Close issue that the page's busy() did not see, so a new version of the page files
// reloaded the page between the two presses and lost the selection.
test('Select: an armed Close issue holds the reload for a new version until it ends', async () => {
  const w = page(snap());
  await settle();  // the history read is answered: the armed button alone holds the reload
  selectBtn(w, 'held').click();
  bcard(w, 76).click();
  barBtn(w, 'sel-close').click();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'armed: no reload');
  advance(w, 6000);
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'the armed state ended: the page reloads');
});

// Bugs it catches: a selection past the limit (one press sending more than 50 actions), and no word of the limit.
test('Select: at most 50 issues in one selection, and the bar says so', () => {
  const extra = Array.from({ length: 51 }, (_, i) => 100 + i);
  const w = page(snap(extra));
  selectBtn(w, 'held').click();
  act(groupOf(w, 100), 'select-all').click();
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '50 selected', 'Select all stops at 50');
  assert.equal(selBar(w).querySelector('.sel-max').textContent, '50 is the most in one selection');
  const left = Array.from(groupOf(w, 100).querySelectorAll('[data-sel]')).find((r) => box(r).getAttribute('aria-checked') === 'false');
  left.click();
  assert.equal(selBar(w).querySelector('.sel-count').textContent, '50 selected', 'a press on one more row does nothing');
});
