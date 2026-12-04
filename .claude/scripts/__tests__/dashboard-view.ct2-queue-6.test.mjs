// SPDX-License-Identifier: Apache-2.0
// The Queue's tag on a queued row whose kind waits because every lane that takes it holds a card (the snapshot's
// queue.laneBusy, laneWait() in parts/board-cards.js), on Control Tower v2's page (v2.html) at Queue's view Held &
// Queued. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, deliver, next, full, column, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page on Queue, at Held & Queued, the view that shows the Queue column.
const heldQueued = () => v2({ query: '?tab=overview&view=board' });

const fu = (card, over = {}) => ({ card, title: `[P2] ${card}.sh:1 A finding.`, kind: 'Review follow-up of #17', cardKind: 'followup', priority: 'P2', created: '2026-12-03T22:00:00Z', held: false, waitsFor: [], rule: null, ...over });
const FIVE = ['c1-a', 'c1-b', 'c1-c', 'c1-d', 'c1-e'];
// The live case: Card 1 to Card 4 take follow-ups and each holds one, Card 5 to Card 8 do not, lending is off; 5
// follow-ups are queued and one more is held. The Queue's issues are of the kind issue.
function snapshot(laneBusy, now = T0) {
  const d = full(now), b = d.panels.board.data;
  b.cards = FIVE.map((c) => fu(c)).concat([fu('c1-h', { held: true })]);
  b.queue.forEach((x) => { x.cardKind = 'issue'; });
  if (laneBusy !== undefined) b.laneBusy = laneBusy;
  return d;
}
const LIVE = [{ kind: 'followup', count: 5, cards: FIVE, lanes: [1, 2, 3, 4] }];
const chips = (li) => Array.from(li.querySelectorAll('.chip'), (c) => c.textContent);
const waitTags = (w) => Array.from(column(w, 'queue').querySelectorAll('li'), (li) => [li.dataset.card || li.dataset.issue, chips(li).filter((t) => t.startsWith('Waits for'))])
  .filter(([, t]) => t.length);
const rowsOf = (w, group) => Array.from(column(w, 'queue').querySelectorAll(`details.queue-group[data-group="${group}"] li[data-card]`));

// Bug it catches: a queued follow-up whose lanes were all busy had no reason on the Queue, so the owner read free slots
// and a queue that did not start as a fault. Also: the held follow-up, or a queued issue of another kind, tagged too;
// and the tag kept after the lanes free up (laneBusy empty, or a snapshot without it).
test('lane busy: each queued follow-up row says it waits for Card 1 to Card 4, and no row does when the list is empty', () => {
  const w = heldQueued();
  deliver(w, snapshot(LIVE));
  const soon = rowsOf(w, 'followups-next');
  assert.deepEqual(soon.map((li) => [li.dataset.card, chips(li).includes('Waits for Card 1 to Card 4')]), FIVE.map((c) => [c, true]),
    `each of the 5 queued follow-ups is tagged, for laneBusy ${JSON.stringify(LIVE)}`);
  assert.deepEqual(waitTags(w).map(([k]) => k), FIVE, 'no tag on the held follow-up c1-h nor on the queued issues #20 to #22 (kind issue)');
  next(w, snapshot([], T0 + 15000));
  assert.deepEqual(waitTags(w), [], 'no row tagged with laneBusy []');
  next(w, snapshot(undefined, T0 + 30000));
  assert.deepEqual(waitTags(w), [], 'no row tagged from a snapshot without laneBusy');
});

// Bug it catches: lanes not in a row drawn as a range ("Card 1 to Card 3" for Cards 1 and 3), and an issue row in the
// Queue left untagged; an item of another shape (a lane not a number) drew a tag that names no lane.
test('lane busy: lanes not in a row show as a list on the queued issues, and an item of another shape shows none', () => {
  const w = heldQueued();
  deliver(w, snapshot([{ kind: 'issue', count: 3, cards: [20, 21, 22], lanes: [1, 3] }, { kind: 'followup', count: 5, cards: FIVE, lanes: ['1'] }]));
  assert.deepEqual(waitTags(w), [['20', ['Waits for Card 1, Card 3']], ['21', ['Waits for Card 1, Card 3']], ['22', ['Waits for Card 1, Card 3']]],
    'each queued issue says the two lanes as a list; the follow-ups, whose item names no lane number, say nothing');
  next(w, snapshot([{ kind: 'issue', count: 3, cards: [20, 21, 22], lanes: [2] }], T0 + 15000));
  assert.deepEqual(waitTags(w).map(([, t]) => t), [['Waits for Card 2'], ['Waits for Card 2'], ['Waits for Card 2']], 'one lane is named alone');
});
