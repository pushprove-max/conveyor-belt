// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the Build prompt row in Models & AI, Reviews (parts/rules-suite.js),
// drawn from the control record's buildPrompt, whose switch sends `control build-prompt full|lean` to POST /control.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page at Rules, Models & AI, with a snapshot whose control record has buildPrompt bp (undefined: none, read as full).
function shown(bp) {
  const d = full(), c = d.panels.rules.data.control;
  if (bp === undefined) delete c.buildPrompt; else c.buildPrompt = bp;
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  return w;
}
const row = (w) => rulesP(w).querySelector('.rules-row[data-rule="build-prompt"]');
const pressed = (w) => ['full', 'lean'].filter((v) => act(row(w), `build-prompt-${v}`).getAttribute('aria-pressed') === 'true');
// What fn posted, each [route, body].
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };
const HELP = 'Lean: a build session gets a short system prompt, the short rules and the tools Bash, Read, Edit and Write only. Full: all card rules and tools.';

// Bug it catches: the Rules tab has no Build prompt row, or it lacks its help text; it does not press the record's
// value lean; its Full sends no `control build-prompt full` (or a click on Lean, the value in force, sends one more),
// so the owner cannot switch builds back to the full prompt from the Board.
test('Build prompt row: shows the record value lean with its help text and Full sends control build-prompt full', async () => {
  const w = shown('lean');
  assert.ok(row(w), `no Build prompt row on the Rules tab: ${rulesP(w).textContent.slice(0, 300)}`);
  assert.match(row(w).textContent, /Build prompt/);
  assert.ok(row(w).textContent.includes(HELP), `the row lacks its help text: ${row(w).textContent}`);
  assert.deepEqual(pressed(w), ['lean'], 'the record value lean is not the pressed choice');
  assert.deepEqual(await sent(w, () => act(row(w), 'build-prompt-lean').click()), [], 'a click on the value in force sent a change');
  assert.deepEqual(await sent(w, () => act(row(w), 'build-prompt-full').click()),
    [['control', { action: 'build-prompt', args: ['full'], repo: 'sample' }]]);
});

// Bug it catches: a record with no buildPrompt (the engine reads it as full) is drawn with no value pressed or with
// the switch disabled, or its Lean sends nothing, so the owner cannot turn the lean start on.
test('Build prompt row: a record without buildPrompt presses Full and Lean sends control build-prompt lean', async () => {
  const w = shown(undefined);
  assert.deepEqual(pressed(w), ['full'], 'a record without buildPrompt does not press Full');
  assert.ok(!act(row(w), 'build-prompt-lean').disabled, 'the switch is disabled for a record without buildPrompt');
  assert.deepEqual(await sent(w, () => act(row(w), 'build-prompt-lean').click()),
    [['control', { action: 'build-prompt', args: ['lean'], repo: 'sample' }]]);
});
