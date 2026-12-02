// SPDX-License-Identifier: Apache-2.0
// Cost shows firstGo, the share of the reviewed landings of the 7 days whose first review was GO: the measure of
// how often a card needs no fix round. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, panel, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

const line = (w) => panel(w, 'cost').querySelector('[data-figure="firstGo"]');

// Bug: the snapshot measured firstGo and the Board showed it nowhere.
test('Cost shows the first-review GO share and how many reviewed landings it is over', () => {
  const w = boot({ open: ['cost'] });  // collapsed, Cost is not drawn until it opens
  const data = full();
  Object.assign(data.panels.cost.data.cards, { firstGo: 0.667, firstGoOf: 3 });
  deliver(w, data);
  assert.ok(line(w), 'Cost has no firstGo line for firstGo 0.667 of 3');
  assert.equal(line(w).textContent, 'First review GO: 67% of 3 reviewed cards that landed in the last 7 days.');
});

// A host from before firstGo, or a week with no reviewed landing, gives no share: no line says 0%.
test('Cost shows no first-review line without a share', () => {
  const w = boot({ open: ['cost'] });
  const data = full();
  Object.assign(data.panels.cost.data.cards, { firstGo: null, firstGoOf: 0 });
  deliver(w, data);
  assert.equal(line(w), null, 'Cost drew a firstGo line for firstGo null of 0');
});
