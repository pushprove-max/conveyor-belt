// SPDX-License-Identifier: Apache-2.0
// The Board's lists a user moves through (panels/board.js column, checkTile, cards; parts/board-push.js pickCount): a
// drag onto the Queue under a sort, the parents' rows on Umbrellas after a count was pressed, and the lanes of a check
// run. Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { cases, full, queueCards, next, settle, bcard, column, inCol, dragTo, clone, OPEN, P, T0, iso } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Board: Builds Next keeps pick order without repeating or counting held follow-ups', () => {
  const d = queueCards(full(), ['later', 'paused', 'first']), data = d.panels.board.data;
  data.control.order = ['paused', 'first'];
  data.cards[0].cardKind = data.cards[1].cardKind = 'followup';
  data.cards[1].held = true;
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  const queue = column(w, 'queue');
  assert.deepEqual(Array.from(queue.querySelectorAll('.queue-group [data-card]'), (el) => el.dataset.card), ['first', 'later']);
  assert.doesNotMatch(queue.textContent, /Held follow-up cards|paused/);
  assert.equal(queue.querySelector('.board-head > .chip').textContent, '2 follow-ups', 'the queued issue and the unheld follow-up card');
  assert.equal(column(w, 'held').querySelector('[data-card="paused"] .chip').textContent, 'Waiting for release');
});

// Drawing the row from the control record or filtering by the belt lost the split's reason.
test('Board: a split stays out of Held by you and has no release action', () => {
  const d = full(), open = clone(OPEN), row = open.held[0], cards = ['ca', 'cb'];
  row.reasons = [{ kind: 'split', cards, waiting: 2 }];
  row.sliceCards = cards.map((card) => ({ card, state: 'waiting' }));
  open.issues = [{ issue: row.issue, title: row.title, url: row.url, countIn: 'belt' }];
  open.split.you = 0;
  open.split.belt++;
  d.panels.board.data.open = open;
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  const card = bcard(w, row.issue);
  assert.match(card.textContent, /Split into parts: waits for 2 parts/);
  assert.doesNotMatch(card.textContent, /by you/i);
  assert.equal(card.querySelector('[data-act="release"]'), null);
  const board = shown(w, 'board');
  board.querySelector('[data-filter="count:belt"]').click();
  assert.match(board.querySelector('.board-count-belt').textContent, /Split into parts: waits for 2 parts/);
});

// Bug it catches: under a sort the Queue took a drag from the Queue as a drop (dragover's preventDefault, the column
// marked .over), though the drop then moved nothing, and the footer said a drop onto a queued card puts it first.
test('Board: under Number the Queue does not take a drag from the Queue as a drop', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&bsort=number' }); next(w, full());
  const q = column(w, 'queue');
  assert.equal(dragTo(w, bcard(w, 20), bcard(w, 22)), false, 'the dragover was taken as a drop');
  assert.equal(q.classList.contains('over'), false);
  assert.deepEqual(inCol(w, 'queue'), [20, 21, 22]);
  assert.match(shown(w, 'board').querySelector('.foot').textContent, /in Column order, onto a queued card/);
});

// Bug it catches: a count pressed on Held & Queued stayed set on Umbrellas, which draws the same panel, and hid every
// parent's row there.
test('Board: a count pressed on Held & Queued ends on Umbrellas, and the parents show', async () => {
  const d = full();
  d.panels.board.data.open = clone(OPEN);
  d.panels.board.data.open.umbrellas = [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  shown(w, 'board').querySelector('[data-filter="count:you"]').click();
  $(w, '#subribbon [data-sub="umbrellas"]').click();
  await settle();
  assert.equal(shown(w, 'board').querySelector('.board-parents').hidden, false, 'the parents stay hidden on Umbrellas');
});

// Bug it catches: a check run's lane list had Show more alone (5 lanes a click), so all 12 lanes took two clicks, not one.
test('Push & Checks: Show all shows every lane of a check run at once', () => {
  const d = full();
  const lanes = Array.from({ length: 12 }, (_, i) => ({ name: `lane${i + 1}`, state: 'passed', sec: 3 }));
  d.panels.board.data.checkRuns = [{ repo: 'sample', name: 'suite', sha: 'abc1234', started: iso(T0 - 60000), ended: iso(T0), done: 12, all: 12, counts: { passed: 12 }, lanes }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=push' }); next(w, d);
  const run = () => shown(w, 'board-push').querySelector('.board-checkrun');
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 5);
  run().querySelector('[data-act="lanes-all"]').click();
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 12);
  assert.equal(run().querySelector('[data-act="lanes-all"]'), null, 'Show all stays when every lane shows');
});

// Bug it catches: Select draws each card bare (board-cards.js waitingCard), and the bare card returned before
// changeView, so a held issue's open comparison (its text at your yes and its text now) left the row until Done.
test('Board: Select keeps a held issue\'s open comparison, with no button', () => {
  const d = full();
  d.panels.board.data.held[0].changed = { by: 'octocat', before: 'Split the stack', now: 'Split the PROD stack' };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  bcard(w, 76).querySelector('[data-act="show-change"]').click();
  assert.ok(bcard(w, 76).querySelector('.rules-change button'), 'Show the change opens the comparison, with Copy');
  column(w, 'held').querySelector('.board-sel').click();
  assert.ok(bcard(w, 76).querySelector('.rules-change'), 'Select keeps it open');
  assert.equal(bcard(w, 76).querySelector('[data-act="show-change"]'), null, 'and draws no button on the bare card');
  // Bug it catches: the comparison's Copy buttons came into Select, where a press on the row checks the issue.
  assert.equal(bcard(w, 76).querySelector('.rules-change button'), null, 'the bare comparison has no Copy button');
});
