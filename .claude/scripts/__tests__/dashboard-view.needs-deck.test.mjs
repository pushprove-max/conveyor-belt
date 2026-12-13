// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Run 3 Safe Recommended skips guarded and unsafe cards and hides the bar after sending', async () => {
  const d = full(), part = d.panels.needs, cards = part.data.cards.blocked;
  const w = live({ open: ['needs'] }, d);
  const bar = $(w, '.needs-deck-canvas .batch-bar');
  assert.ok(bar.hidden, 'no triage in the snapshot');
  const add = (issue, action, args, flags = {}) => cards.push({
    ...cards[0], issue, card: `c3-${issue}`, push: action === 'push-now',
    triage: { safe: true, recommended: { action, args }, ...flags },
  });
  add(14, 'shut', ['c3-14']);
  add(15, 'retry', [15], { guardrail: 'Security check' });
  add(16, 'comment-retry', [16, 'Tests failed']);
  add(17, 'retry', [17], { safe: false });
  add(18, 'push-now', []);
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  const run = $(w, '#btn-run-safe');
  assert.equal(bar.hidden, false);
  assert.equal(run.textContent, 'Run 3 Safe Recommended');
  run.click();
  await settle();
  assert.deepEqual(w.posts, [
    { url: 'control', body: { repo: 'sample', action: 'shut', args: ['c3-14'] } },
    { url: 'control', body: { repo: 'sample', action: 'comment-retry', args: ['16', 'Tests failed'] } },
    { url: 'control', body: { repo: 'sample', action: 'push-now', args: [] } },
  ]);
  assert.ok(bar.hidden);
});

test('Needs You keeps untriaged cards, separates push failures and refreshes the selected deck on a panel event', () => {
  const d = full(), part = d.panels.needs, data = part.data;
  const [card] = data.cards.blocked;
  data.cards.blocked.push({ ...card, card: 'c3-14', issue: 14 }, { ...card, card: 'c4-15', issue: 15, push: true });
  data.entries.stopped = [{ repo: 'sample', title: 'Stopped' }];
  data.autopilot = { on: true, handledToday: 4 };
  const w = live({ open: ['needs'] }, d);
  const deck = $(w, '.needs-deck-canvas');
  const tabs = () => Array.from(deck.querySelectorAll('.needs-subbar .tab'));
  const labels = ['All (6)', 'Blocked (2)', 'Questions (1)', 'Ops & Deps (2)', 'Held Intake (1)'];
  const blocked = ['blocked', 'blocked'], questions = ['decisions'], ops = ['pushes', 'stopped'], held = ['waiting'];
  const groups = [[...blocked, ...questions, ...ops, ...held], blocked, questions, ops, held];
  assert.deepEqual(tabs().map((b) => b.textContent), labels);
  labels.forEach((label, i) => {
    tabs()[i].click();
    assert.deepEqual(tabs().filter((b) => b.classList.contains('active')).map((b) => b.textContent), [label]);
    assert.equal(tabs()[i].getAttribute('aria-pressed'), 'true');
    const rows = deck.querySelectorAll('.group:not([hidden]):not([data-dock-off]) > .rows > li');
    assert.deepEqual(Array.from(rows, (r) => r.closest('.group').dataset.group).sort(), groups[i].sort(), label);
  });
  // A Rules click must reach the drawer listener and leave its trigger marked through a refresh.
  const pilot = $(w, '#btn-autopilot-drawer');
  assert.equal(pilot.textContent, 'Autopilot ON · 4 auto-handled · Rules');
  let trigger;
  w.addEventListener('open-drawer', (e) => { trigger = e.target; }, { once: true });
  pilot.click();
  assert.equal(trigger, pilot);
  assert.ok(pilot.classList.contains('active'));
  data.cards.blocked.shift();
  data.autopilot.handledToday++;
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: d.updatedAt });
  assert.equal(deck.querySelector('.needs-hero .dock-count').textContent, '5 open');
  assert.deepEqual(tabs().map((b) => b.textContent), ['All (5)', 'Blocked (1)', ...labels.slice(2)]);
  assert.ok(tabs()[4].classList.contains('active'));
  assert.equal(pilot.textContent, 'Autopilot ON · 5 auto-handled · Rules');
  assert.ok(pilot.classList.contains('active'));
});
