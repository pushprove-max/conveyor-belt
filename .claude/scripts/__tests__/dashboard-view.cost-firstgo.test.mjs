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
  Object.assign(data.panels.cost.data.cards, { firstGo: 0.667, firstGoCount: 2, firstGoOf: 3 });
  deliver(w, data);
  assert.ok(line(w), 'Cost has no firstGo line for 2 of 3');
  assert.equal(line(w).textContent, 'First review GO: 67% of 3 reviewed cards that landed in the last 7 days.');
});

// Bug: the Board rebuilt the GOs from the share to 3 places: 0.125 of 1004 is 125.5, so 125 of 1004 (62 of 502 and
// 63 of 502 in two projects, or one project's) said 13%, not 12%. The percent is of the whole count.
test('Cost shows the first-review GO percent of the whole count, not of the rounded share', () => {
  const w = boot({ open: ['cost'] });
  const data = full();
  Object.assign(data.panels.cost.data.cards, { firstGo: 0.125, firstGoCount: 125, firstGoOf: 1004 });
  deliver(w, data);
  assert.equal(line(w)?.textContent, 'First review GO: 12% of 1004 reviewed cards that landed in the last 7 days.', 'firstGo 0.125, 125 of 1004');
});

// Bug: 0.145 * 100 is below 14.5 in floating point, so 29 of 200 said 14%, not the 15% it rounds to.
test('Cost rounds the first-review GO percent of a half-way count up', () => {
  const w = boot({ open: ['cost'] });
  const data = full();
  Object.assign(data.panels.cost.data.cards, { firstGo: 0.145, firstGoCount: 29, firstGoOf: 200 });
  deliver(w, data);
  assert.equal(line(w)?.textContent, 'First review GO: 15% of 200 reviewed cards that landed in the last 7 days.', 'firstGo 0.145, 29 of 200');
});

// A host from before firstGo, or a week with no reviewed landing, gives no share: no line says 0%.
test('Cost shows no first-review line without a share', () => {
  const w = boot({ open: ['cost'] });
  const data = full();
  Object.assign(data.panels.cost.data.cards, { firstGo: null, firstGoCount: null, firstGoOf: 0 });
  deliver(w, data);
  assert.equal(line(w), null, 'Cost drew a firstGo line for firstGo null of 0');
});
