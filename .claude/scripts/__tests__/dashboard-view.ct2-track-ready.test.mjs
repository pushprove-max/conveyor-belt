// SPDX-License-Identifier: Apache-2.0
// On the Belt on Control Tower v2's page (index.html): a card between a passed review and its Test or Land step (its
// track's Land step ready, track.jq) draws its Land pill as "Land: getting ready", Build done, and the row's head names
// the review that passed before the step's pill. Bug it catches (#2958): such a card was drawn on Build, "Writing the
// brief", as if its review had sent it back to its build. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { panel, deliver, trackOf, full, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('a card checking that its change still fits main: Land: getting ready, Build done, and Review 2 passed before the step', () => {
  const w = v2(), data = full(), t = trackOf('+++.>.', 'checking that the change still fits main', { lastReview: { round: 2, verdict: 'GO' } });
  t.steps[4].ready = true;
  data.panels.belt.data.cards[0].track = t;
  deliver(w, data);
  const li = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const names = Array.from(li.querySelectorAll('ol.track6 .step-name'), (n) => n.textContent);
  assert.equal(names[4], 'Land: getting ready', `the steps: ${names}`);
  assert.equal(li.querySelector('ol.track6').children[0].dataset.state, 'done', 'Build is done, not running');
  const chips = Array.from(li.querySelectorAll('.row-main .chip'), (c) => c.textContent);
  const at = chips.indexOf('Review 2 passed');
  assert.ok(at >= 0, `the head's chips: ${chips}`);
  assert.equal(chips[at + 1], 'Checking that the change still fits main', `the step's pill comes right after the review's: ${chips}`);
  assert.ok(!li.textContent.includes('Writing the brief'), 'never named as writing the brief');
});
