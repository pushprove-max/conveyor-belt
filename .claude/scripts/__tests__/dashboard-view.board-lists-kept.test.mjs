// SPDX-License-Identifier: Apache-2.0
// The Board's lists a user moves through, after a redraw or a press in place (panels/board.js checkTile, the parents'
// row, the Queue's footer). A file of its own: Conveyor locks dashboard-view.board-lists.test.mjs as this card's proved
// failing test. Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cases, full, next, settle, bcard, inCol, dragTo, clone, OPEN, P, T0, iso } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches (review E2): Show all kept the lane count of the draw that made its button, and the Board keeps that
// button in place, so after a 12-lane run gave way to a 15-lane run of the same project it showed 12 lanes only.
test('Push & Checks: Show all of a kept button shows every lane of the newer run', () => {
  const d = full(), mk = (n) => Array.from({ length: n }, (_, i) => ({ name: `lane${i + 1}`, state: 'passed', sec: 3 }));
  const runOf = (n) => [{ repo: 'sample', name: 'suite', sha: 'abc1234', started: iso(T0 - 60000), ended: iso(T0), done: n, all: n, counts: { passed: n }, lanes: mk(n) }];
  d.panels.board.data.checkRuns = runOf(12);
  const w = v2({ query: '?tab=overview&view=push' }); next(w, d);
  const run = () => shown(w, 'board-push').querySelector('.board-checkrun');
  const all = run().querySelector('[data-act="lanes-all"]');
  const d2 = clone(d); d2.panels.board.data.checkRuns = runOf(15); next(w, d2);
  assert.equal(run().querySelector('[data-act="lanes-all"]'), all, 'the button was drawn anew, so this case shows nothing');
  all.click();
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 15);
});

// Bug it catches (review E3): a count pressed on Umbrellas itself, which shows the same count tiles, hid every
// parent's row there, and the view did not change, so nothing ended the count.
test('Board: a count pressed on Umbrellas keeps the parents shown', async () => {
  const d = full();
  d.panels.board.data.open = clone(OPEN);
  d.panels.board.data.open.umbrellas = [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }];
  const w = v2({ query: '?tab=overview&view=board' }); next(w, d);
  $(w, '#subribbon [data-sub="umbrellas"]').click();
  await settle();
  const board = shown(w, 'board');
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:you"]').click();
  assert.match(board.querySelector('[data-filter="status-chip"]').textContent, /Status: Held by you/, 'the Status filter was not chosen, so this case shows nothing');
  assert.equal(board.querySelector('.board-parents').hidden, false, 'the parents hide on Umbrellas');
});

// Bug it catches (review E4): the guide said a drop onto a queued card puts the dragged card first, but the drop
// puts it just before the card it lands on.
test('Board: in Column order a drop onto a queued card puts it before that card, as the guide says', () => {
  const w = v2({ query: '?tab=overview&view=board' }); next(w, full());
  assert.deepEqual(inCol(w, 'queue'), [20, 21, 22]);
  dragTo(w, bcard(w, 22), bcard(w, 21));
  // The order sent pins #20 and then #22: #22 goes before #21, and #20 stays first.
  assert.deepEqual(w.posts.map((p) => p.body.args), [['--was', '[]', '20', '22']]);
  shown(w, 'board').querySelector('[data-act="why-held"]').click();
  assert.match(w.document.querySelector('#board-why-pop .foot').textContent, /onto a queued card to put it before that card/);
});
