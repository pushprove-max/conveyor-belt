// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the Fix session row in Models & AI, Card seats (parts/rules-suite.js),
// drawn from the control record's fixSession, whose switch sends `control fix-session resume|fresh` to POST /control.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page at Rules, Models & AI, with a snapshot whose control record has fixSession fs (undefined: none, an older engine).
function shown(fs) {
  const d = full(), c = d.panels.rules.data.control;
  if (fs === undefined) delete c.fixSession; else c.fixSession = fs;
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  return w;
}
const row = (w) => rulesP(w).querySelector('.rules-row[data-rule="fix-session"]');
const pressed = (w) => ['resume', 'fresh'].filter((v) => act(row(w), `fix-session-${v}`).getAttribute('aria-pressed') === 'true');
// What fn posted, each [route, body].
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };

// Bug it catches: the Rules tab has no Fix session row, or it is not in the Card seats box under the Builder row (it
// went back to the Reviews box, #3048); it does not press the record's value; its Fresh sends no
// `control fix-session fresh` (or sends one more for the value in force), so the owner cannot start fix rounds fresh
// from the Board.
test('Fix session row: shows the record value in Card seats under the Builder and Fresh sends control fix-session fresh', async () => {
  const w = shown('resume');
  assert.ok(row(w), `no Fix session row on the Rules tab: ${rulesP(w).textContent.slice(0, 300)}`);
  const box = row(w).closest('.rules-group');
  assert.equal(box && box.dataset.group, 'seats', 'the row is not in the Card seats box');
  const seats = [...box.querySelectorAll('.rules-row[data-rule]')].map((x) => x.dataset.rule);
  assert.ok(seats.indexOf('builder') >= 0 && seats.indexOf('builder') < seats.indexOf('fix-session'),
    `the row is not under the Builder row: ${seats}`);
  assert.equal(rulesP(w).querySelector('.rules-group[data-group="reviews"] .rules-row[data-rule="fix-session"]'), null,
    'the Reviews box still draws a Fix session row');
  assert.deepEqual(pressed(w), ['resume'], 'the record value resume is not the pressed choice');
  assert.deepEqual(await sent(w, () => act(row(w), 'fix-session-resume').click()), [], 'a click on the value in force sent a change');
  assert.deepEqual(await sent(w, () => act(row(w), 'fix-session-fresh').click()),
    [['control', { action: 'fix-session', args: ['fresh'], repo: 'sample' }]]);
});

// Bug it catches: a record with no fixSession (an older engine, which refuses `control fix-session`) is sent the
// command when the switch is clicked.
test('Fix session row: a record without fixSession draws the switch disabled', async () => {
  const w = shown(undefined);
  assert.ok(row(w), 'no Fix session row for a record without fixSession');
  assert.ok(act(row(w), 'fix-session-fresh').disabled && act(row(w), 'fix-session-resume').disabled, 'the switch is not disabled');
  assert.match(row(w).textContent, /needs a newer Conveyor/);
});
