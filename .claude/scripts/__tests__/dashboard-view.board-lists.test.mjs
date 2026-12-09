// SPDX-License-Identifier: Apache-2.0
// The Board's lists a user moves through (panels/board.js column, checkTile, cards; parts/board-push.js pickCount): a
// drag onto the Queue under a sort, the parents' rows on Umbrellas after a count was pressed, and the lanes of a check
// run. Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { cases, full, next, settle, bcard, column, inCol, dragTo, clone, OPEN, P, T0, iso } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: under a sort the Queue took a drag from the Queue as a drop (dragover's preventDefault, the column
// marked .over), though the drop then moved nothing, and the footer said a drop onto a queued card puts it first.
test('Board: under Number the Queue does not take a drag from the Queue as a drop', () => {
  const w = v2({ query: '?tab=overview&view=board&bsort=number' }); next(w, full());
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
  const w = v2({ query: '?tab=overview&view=board' }); next(w, d);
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
  const w = v2({ query: '?tab=overview&view=push' }); next(w, d);
  const run = () => shown(w, 'board-push').querySelector('.board-checkrun');
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 5);
  run().querySelector('[data-act="lanes-all"]').click();
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 12);
  assert.equal(run().querySelector('[data-act="lanes-all"]'), null, 'Show all stays when every lane shows');
});
