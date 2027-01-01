// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Switching Needs You filters and opening Autopilot must not misroute controls or batch guarded cards', async () => {
  const d = full(), data = d.panels.needs.data;
  const [{ repo, since }] = data.cards.blocked;
  const ruling = { id: 'r-20261214-090000-s-abc123', source: 'standing', utc: d.updatedAt, answer: 'release #43' };
  data.autopilot = { on: true, handledToday: 1, standing: ['review-followup'], recentRulings: [ruling] };
  data.decisions = [];
  data.cards.waiting = [];
  data.cards.blocked = [13, 14].map((issue) => ({
    repo, since, issue, card: `c2-${issue}`, title: `Export report #${issue}`, reason: 'USD cap reached',
    triage: {
      diag: 'The card reached its dollar limit.', safe: false, guardrail: 'Budget cap raise',
      recommended: { label: 'Retry with $30', action: 'retry', args: [issue, '--usd', 30] },
    },
  }));
  data.cards.blocked.push({
    repo, since, issue: 15, card: 'c2-15', title: 'Fix export headers', onMain: true,
    triage: {
      diag: 'The change is already on main.', safe: true, alwaysRule: { kind: 'shut-on-main' },
      recommended: { label: 'Shut', action: 'shut', args: ['c2-15'] },
    },
  }, {
    repo, since, issue: 16, card: 'c2-16', title: 'Export totals', push: true, unpushed: [{ issue: 16 }],
    triage: {
      diag: 'Main has changes to push.', safe: true,
      recommended: { label: 'Push now', action: 'push-now', args: [] },
    },
  });
  data.cards.asks = [{
    repo, since, issue: 17, card: 'c3-17', question: 'Which format?', options: ['CSV', 'PDF'],
    triage: {
      diag: 'The card needs a design decision.', safe: false, guardrail: 'Product design',
      ruling: { answer: 'PDF' }, recommended: { label: 'Answer', action: 'answer', args: ['c3-17'] },
    },
  }];
  data.entries.shutDeps = [{ repo, issue: 18, title: 'Print reports', dependency: 12, direct: true, card: 'c1-12' }];
  data.cards.pipeline = [{
    repo, issue: 19, title: 'Check exports', cost: 'One check',
    triage: { diag: 'Check exports', guardrail: 'Pipeline', safe: false },
  }];

  const w = live({ open: ['needs'] }, d);
  const deck = $(w, '.needs-deck-canvas'), drawer = $(w, '.needs-autopilot-drawer');
  const button = (root, label) => [...root.querySelectorAll('button')].find((b) => b.textContent === label);
  function filter(label, ...groups) {
    button(w.document.querySelector('.needs-subbar'), label).click();
    const rows = deck.querySelectorAll('.group:not([hidden]):not([data-dock-off]) > .rows > li');
    assert.deepEqual(Array.from(rows, (r) => r.closest('.group').dataset.group).sort(), groups.sort(), label);
  }
  const post = (action, ...args) => ({ url: 'control', body: { repo, action, args } });
  async function send(control, ...expected) {
    control.click();
    await settle();
    assert.deepEqual(w.posts.splice(0), expected, control.textContent);
  }

  filter('Blocked (3)', 'blocked', 'blocked', 'blocked');
  await send(deck.querySelector('[data-group="blocked"] .save-rule'), post('standing', 'shut-on-main', 'on'));
  assert.equal(drawer.hidden, false);
  button(drawer, 'Close').click();
  assert.equal(drawer.hidden, true);

  // Saving a rule leaves this card actionable. The caps and question still need individual approval.
  filter('All (7)', 'blocked', 'blocked', 'blocked', 'asks', 'pushes', 'shutDeps', 'pipeline');
  await send(button(deck, 'Run 2 Safe Recommended'), post('shut', 'c2-15'), post('push-now'));
  assert.ok(deck.querySelector('.batch-bar').hidden);

  filter('Questions (1)', 'asks');
  await send(deck.querySelector('[data-group="asks"] .rec-btn'), post('decide', 'c3-17', '2', '--asked', since));
  filter('Blocked (3)', 'blocked', 'blocked', 'blocked');
  const [retry, custom] = deck.querySelectorAll('[data-group="blocked"] .fm-more');
  const raise = button(retry, 'Retry with $30');
  await send(raise);  // The first click only asks for a second one.
  await send(raise, post('retry', '13', '--usd', '30'));
  button(custom, 'Custom…').click();
  const field = custom.querySelector('.custom-wrap input');
  field.value = 'Limit the export to CSV';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  await send(button(custom, 'Run'), post('comment-retry', '14', 'Limit the export to CSV'));

  filter('Ops & Deps (2)', 'pushes', 'shutDeps');
  await send(button(deck, 'Remove dep #12 & release'), post('depends', '18', 'remove', '12'), post('release', '18'));
  filter('Held Intake (1)', 'pipeline');
  await send(button(deck, 'Release #19'), post('release', '19'));
  $(w, '#btn-autopilot-drawer').click();
  assert.equal(drawer.hidden, false);
  const undo = button(drawer, 'Undo');
  await send(undo, post('undo-auto', ruling.id));
  assert.equal(undo.textContent, '✓ Undone');
  assert.ok(undo.disabled);
});
