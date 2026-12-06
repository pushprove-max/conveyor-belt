// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue, its view Held & Queued (the Board panel: panels/board.js, parts/board-filters.js and
// parts/board-cards.js) on index.html's page, in jsdom: a held issue whose card landed and that stays open for unmet
// Done-when items (the snapshot's landedOpen, pylib/snapshot/snapopen.py), and its count in the split of the open
// issues (parts/board-push.js). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { P, bcard, board, deliver, withOpen, OPEN, cases, factText, refresh } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const queue = () => v2({ query: '?tab=overview&view=board' });
const chips = (li) => Array.from(li.querySelectorAll('.chip[data-reason]'), (c) => c.textContent);
// #31: landed, open for 2 items, nothing else holds it. #33: a label's hold and a landed card open for 1 item: it
// waits for the owner to remove the label. #34: a landedOpen of another shape (a text) is read as none.
const landed = (n, over = {}) => ({ repo: 'sample', issue: n, title: `Landed ${n}`, url: `${P}/${n}`, priority: 'P2', labels: [], ...over });
const HELD = OPEN.held.concat([
  landed(31, { landedOpen: 2, reasons: [{ kind: 'card', step: 'landed', card: 'c31', open: 2 }] }),
  landed(33, { landedOpen: null, labels: ['backlog'], reasons: [{ kind: 'label', label: 'backlog' }, { kind: 'card', step: 'landed', card: 'c33', open: 1 }] }),
  landed(34, { landedOpen: '2', reasons: [{ kind: 'card', step: 'landed', card: 'c34' }] }),
]);

// Bug it catches: an issue whose card landed and that stays open for unmet items showed as "Card landed" in the group
// "Already has a card", or in a group of the issues that wait for the owner, so the owner could not tell shipped issues from
// those that truly wait for them. It is in a group of its own, last, under the words "landed, open for <n> item(s)".
test('Held: an issue landed and open for unmet items is in a group of its own, apart from the issues that wait for the owner', () => {
  const w = queue();
  deliver(w, withOpen({ held: HELD }));
  const group = (n) => bcard(w, n).closest('details').dataset.group;
  assert.equal(group(31), 'landedOpen');
  assert.match(bcard(w, 31).closest('details').querySelector('summary').textContent, /^Landed, open for unmet items1$/);
  assert.deepEqual(chips(bcard(w, 31)), ['Landed, open for 2 item(s)']);
  assert.equal(group(33), 'label:backlog', '#33 has a label hold: it stays with the issues that wait for the owner');
  assert.deepEqual(chips(bcard(w, 33)), ['Held by a label: backlog', 'Landed, open for 1 item(s)']);
  assert.equal(group(34), 'card', '#34, whose landedOpen is a text, is no landed, open issue');
  const groups = Array.from(shown(w, 'board').querySelectorAll('.board-col[data-col="held"] details.board-group'), (d) => d.dataset.group);
  assert.equal(groups.at(-1), 'landedOpen', `the group is drawn after the groups that wait for the owner: ${groups}`);
});

// Bug it catches: the split of the open issues had no count of the issues landed and open for unmet items (they were
// in "held by a label or skipped by a rule"), so the counts named one of them as a hold. With none, no such count shows.
test('Held & Queued: the split counts the issues landed and open for unmet items apart, and only when there are any', () => {
  const w = queue();
  const split = () => factText(board(w).querySelector('[data-figure="split"]'));
  deliver(w, withOpen({ count: 10, split: { ...OPEN.split, landedOpen: 1 }, held: HELD }));
  assert.equal(split(), '10 open3 queued1 held by you3 held by a label or skipped by a rule1 landed, open for unmet items2 on the belt');
  refresh(w);
  deliver(w, withOpen({ split: { ...OPEN.split, landedOpen: 0 } }));
  assert.equal(split(), '9 open3 queued1 held by you3 held by a label or skipped by a rule2 on the belt');
});
