// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules › Lanes in jsdom (parts/rules-lanes.js): what each lane says it does now while the belt holds
// cards, from the Rules part's building (the cards counted against the cap) and lanesHeld (the lanes they hold). Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deliver, full, act, ruled } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › Lanes with the Rules part at <cap> cards at once, the record's lanes and laneLend, a ready Tests
// page card queued, and more(part) on it.
function shownWith(cap, lanes, lend, more) {
  const w = v2({ query: '?tab=rules&view=lanes' }), d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap, lanes, laneLend: lend };
  r.queue = r.queue.map((x) => ({ ...x, cardKind: 'issue' }));
  r.cards = [{ card: 'c20261101T000000-sample-0', title: 'Split the test file f.test.sh', kind: 'Tests page', cardKind: 'test', held: false, rule: null, waitsFor: [], pins: ['c20261101T000000-sample-0'] }];
  more(r);
  deliver(w, d);
  return w;
}
const row = (w) => ruled(w).querySelector('[data-rule="lanes"]');
// Each queued card's chip: where it would start.
const chips = (w) => Array.from(row(w).querySelectorAll('.lanes-q .chip'), (c) => c.textContent);

// Bug it catches: a card that lands keeps its lane (lanesHeld [2]) but the loop does not count it against the cap
// (building 0, offcap() in conveyor/lib/run.sh): the forecast took the held lane for a full belt, though the loop
// starts a card on Card 1.
test('Rules lanes: at 1 card at once with a card landing on Card 2, Card 1 starts the first queued card', () => {
  const w = shownWith(1, [], false, (r) => { r.lanesHeld = [2]; r.building = 0; });
  assert.doesNotMatch(row(w).querySelector('.lanes-one > .lanes-lane > .lanes-now').textContent, /the belt is full/);
  assert.equal(chips(w)[0], 'starts on Card 1', 'the landing card takes no slot');
});

// Bug it catches: with the belt over a lowered cap and only a test fix queued, which no lane runs, the free Card 1
// said it waited for a card on the belt to end, while the same preview kept the test fix in the queue for good.
test('Rules lanes: a free lane with nothing of its kinds queued does not wait on the full belt', () => {
  const w = shownWith(2, [['issue'], ['issue']], false, (r) => { r.queue = []; r.red = []; r.lanesHeld = [2, 3]; r.building = 2; });
  assert.match(act(row(w), 'lane-1').querySelector('.lanes-now').textContent, /nothing it runs is queued/);
  assert.deepEqual(chips(w), ['no lane runs it'], 'the test fix stays in the queue');
});
