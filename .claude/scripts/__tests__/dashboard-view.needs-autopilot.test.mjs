// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Undo sends the selected ruling once and marks only that row after success across a refresh', async () => {
  const d = full(), part = d.panels.needs;
  const first = { id: 'r-20261214-090000-s-abc123', source: 'standing', utc: d.updatedAt, answer: 'hold 42' };
  const second = { ...first, id: 'r-20261214-090001-s-abc124', answer: 'release #43' };
  part.data.autopilot = { on: true, handledToday: 2, recentRulings: [first, second] };
  const w = live({ open: ['needs'] }, d);
  $(w, '#btn-autopilot-drawer').click();
  const buttons = () => [...w.document.querySelectorAll('#needs-autopilot .drow button')];
  const labels = () => buttons().map((b) => b.textContent);
  assert.deepEqual(labels(), ['Undo', 'Undo']);
  buttons()[1].click();
  assert.ok(buttons()[1].disabled);
  assert.deepEqual(labels(), ['Undo', 'Undo']);
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  buttons()[1].click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'undo-auto', args: [second.id], repo: 'sample' } }]);
  assert.deepEqual(labels(), ['Undo', 'Undone']);
  assert.ok(buttons()[1].disabled);
  w.reply = { ok: false, status: 400, text: async () => 'Cannot undo this ruling' };
  buttons()[0].click();
  await settle();
  assert.equal(buttons()[0].disabled, false);
  assert.match(buttons()[0].parentElement.textContent, /Cannot undo this ruling/);
  // A panel refresh must keep the reason Undo is disabled when only the ruling write failed.
  w.reply = { ok: false, status: 500, text: async () => 'Released, ruling NOT logged' };
  buttons()[0].click();
  await settle();
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  assert.ok(buttons()[0].disabled);
  assert.equal(buttons()[0].parentElement.querySelector('[role="alert"]').textContent, 'Released, ruling NOT logged');
});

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
