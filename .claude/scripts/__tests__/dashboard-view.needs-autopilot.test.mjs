// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Autopilot dismisses both layers and refreshes an open drawer without keeping stale rulings', async () => {
  const d = full(), part = d.panels.needs, card = part.data.cards.blocked[0];
  card.triage = {
    safe: true, diag: 'Tests failed.', alwaysRule: { kind: 'first-test-retry' },
    recommended: { action: 'retry', args: [card.issue], label: 'Retry' },
  };
  const w = live({ open: ['needs'] }, d);
  const drawer = $(w, '.needs-autopilot-drawer'), bg = $(w, '#overlay-bg'), pilot = $(w, '#btn-autopilot-drawer');
  function visible(open) {
    assert.equal(drawer.hidden, !open);
    assert.equal(bg.hidden, !open);
    assert.equal(pilot.getAttribute('aria-expanded'), String(open));
  }
  visible(false);
  pilot.click();
  visible(true);
  const sections = () => [...drawer.querySelectorAll('section')];
  assert.equal(sections().length, 4);
  assert.equal(drawer.querySelector('.drow'), null);
  const close = drawer.querySelector('button');
  assert.equal(close.textContent, 'Close');
  close.click();
  visible(false);
  pilot.click();
  visible(true);
  key(w, 'Escape');
  visible(false);
  $(w, '.save-rule').click();
  await settle();
  visible(true);
  const update = () => w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  part.data.autopilot = { on: true, handledToday: 2, standing: ['first-test-retry', 'asked-fix'], reserved: ['Engine'],
    recentRulings: [{ source: 'standing', utc: d.updatedAt, answer: 'Retried #418' },
      { source: 'ask', question: 'Which route?', answer: 'Use `/new`' }] };
  update();
  visible(true);
  const [handled, rules, guards, memory] = sections();
  assert.match(handled.textContent, /Without Asking \(2\).*Retried #418/);
  const box = rules.querySelector('input:checked');
  assert.ok(box.disabled);
  assert.match(box.parentElement.textContent, /1st own-test/);
  // Extra enabled rules must show the Rules tab's name instead of a raw key.
  assert.equal(rules.querySelectorAll('input:checked')[1].parentElement.textContent, 'Requested fix');
  assert.match(guards.textContent, /Engine.*Locked/);
  assert.equal(guards.querySelector('input'), null);
  assert.match(memory.textContent, /Which route\?.*Use \/new/);
  delete part.data.autopilot;
  update();
  assert.equal(drawer.querySelector('.drow'), null);
  bg.click();
  visible(false);
});
