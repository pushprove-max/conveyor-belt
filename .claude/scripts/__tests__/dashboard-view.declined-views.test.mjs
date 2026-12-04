// SPDX-License-Identifier: Apache-2.0
// The Declined panel's views (panels/declined.js): the panel's open lines, every line, one card's lines; the buttons
// between them and what "Dismiss all shown (n)" takes in each. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, settle, full, tick, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
// Two open lines (the collector's lines) and, in the rest, one dismissed and one 8 days old, never built or dismissed.
function data() {
  const d = full(), x = d.panels.declined.data;
  const line = (id, days, card, over = {}) => ({ repo: 'sample', id, time: iso(T0 - days * 86400000 - 60000), card, issue: 4, url: `${P}/4`,
    finding: `[P3] ${id}.txt:1 a word`, by: 'judge', why: 'taste', built: null, dismissed: null, ...over });
  x.lines = [line('d0000000000a1', 0, 'c2-4'), line('d0000000000a2', 1, 'c3-5')];
  x.rest = [line('d0000000000b1', 2, 'c2-4', { dismissed: { time: iso(T0 - 3600000), by: 'Board user owner' } }), line('d0000000000b2', 8, 'c2-4')];
  return d;
}
const button = (w, a) => panel(w, 'declined').querySelector(`button[data-act="${a}"]`);

// Bug it catches: the buttons between the views kept old words ("Show the panel's lines", "Show every line" with no
// count, "Back to the list"), not the names the mockup gives them: "Open ≤7d (n)", "Show every line (n)", "Show all cards".
test('Declined: the views are named Open ≤7d (n), Show every line (n) and Show all cards', () => {
  const w = boot({ query: '?declined=c2-4', open: ['declined'] });
  deliver(w, data());
  assert.equal(button(w, 'declined-all').textContent, 'Show every line (4)', 'one card\'s view: 2 lines + 2 in the rest');
  assert.equal(button(w, 'declined-list').textContent, 'Show all cards');
  button(w, 'declined-list').click();
  assert.equal(button(w, 'declined-all').textContent, 'Show every line (4)', 'the panel\'s view');
  assert.equal(button(w, 'declined-list'), null, 'the panel\'s view shows every card already');
  button(w, 'declined-all').click();
  assert.equal(button(w, 'declined-panel').textContent, 'Open ≤7d (2)', 'every line\'s view: the 2 open lines');
});

// Bug it catches: in Show every line, "Dismiss all shown" counted and sent a line more than 7 days old (Expired), which
// is not open: it is to send only the open lines shown.
test('Declined: Dismiss all shown in Show every line sends the open lines shown, not one more than 7 days old', async () => {
  const w = boot({ query: '?declined=all', open: ['declined'] });
  deliver(w, data());
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (2)', '2 open, 1 dismissed, 1 expired');
  button(w, 'dismiss-all').click();
  button(w, 'dismiss-all').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'dismiss', args: ['d0000000000a1', 'd0000000000a2'], repo: 'sample' } }]);
});

// Bug it catches: a line was old only once a snapshot put it in the rest, so a line in the snapshot's lines that turned
// 7 days old before the next snapshot stayed open: Dismiss all shown still sent it, and Open ≤7d still counted it.
test('Declined: a line that turns 7 days old after the snapshot leaves Dismiss all shown and Open ≤7d', async () => {
  const w = boot({ query: '?declined=all', open: ['declined'] });
  const d = data();
  d.panels.declined.data.lines[1].time = iso(T0 - 7 * 86400000 + 30000); // 30 s before it turns 7 days old
  deliver(w, d);
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (2)', 'both lines open at the snapshot');
  tick(w, 60000); // the clock passes its 7 days; no new snapshot
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (1)', 'the expired line is no longer open');
  assert.equal(button(w, 'declined-panel').textContent, 'Open ≤7d (1)', 'the expired line is not counted');
  button(w, 'dismiss-all').click();
  button(w, 'dismiss-all').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'dismiss', args: ['d0000000000a1'], repo: 'sample' } }]);
});
