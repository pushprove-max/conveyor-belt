// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the Build prompt row in Models & AI, Card seats (parts/rules-suite.js),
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
const HELP = 'Full gives each builder all card rules. Lean gives each builder the short rules. Only Claude Code also gets a short system prompt and just the tools Bash, Read, Edit and Write.';

// Bug it catches: the Rules tab has no Build prompt row, or it lacks its help text; it does not press the record's
// value lean; its Full sends no `control build-prompt full` (or a click on Lean, the value in force, sends one more),
// so the owner cannot switch builds back to the full prompt from the Board.
test('Build prompt row: shows the record value lean with its help text and Full sends control build-prompt full', async () => {
  const w = shown('lean');
  assert.ok(row(w), `no Build prompt row on the Rules tab: ${rulesP(w).textContent.slice(0, 300)}`);
  assert.match(row(w).textContent, /Build prompt/);
  const brief = row(w).querySelector('.rules-what');
  const more = row(w).querySelector('.rule-help .rule-explanation');
  assert.equal(brief.textContent + more.textContent, HELP);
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

// The rules of the rows the box (part) g of Models & AI draws, in order.
const boxRows = (w, g) => [...rulesP(w).querySelectorAll(`.rules-group[data-group="${g}"] .rules-row[data-rule]`)].map((x) => x.dataset.rule);
const SEATS = ['builder', 'build-prompt', 'fix-session', 'reviewer', 'judge'];

// Bug it catches (#3048): Build prompt and Fix session sit in the Reviews box, away from the Builder's row, so an
// owner who looks for a build rule beside the Builder does not find it.
test('Card seats box: draws Builder, Build prompt, Fix session, Reviewer and Judge in that order', () => {
  const seats = boxRows(shown('full'), 'seats');
  assert.deepEqual(seats.filter((k) => SEATS.includes(k)), SEATS, `the Card seats box rows: ${seats}`);
});

// Bug it catches (#3048): the Reviews box still draws the Fix session or Build prompt row after the move.
test('Reviews box: draws no Fix session row and no Build prompt row', () => {
  const w = shown('full'), reviews = boxRows(w, 'reviews');
  assert.ok(reviews.length > 0, 'no Reviews box rows drawn');
  assert.deepEqual(reviews.filter((k) => k === 'fix-session' || k === 'build-prompt'), [], `the Reviews box rows: ${reviews}`);
});

// Bug it catches (#3048): the Build prompt row moved into Card seats lost its action, so its Lean sends nothing.
test('Card seats box: Lean in the moved Build prompt row sends control build-prompt lean', async () => {
  const w = shown('full'), moved = rulesP(w).querySelector('.rules-group[data-group="seats"] .rules-row[data-rule="build-prompt"]');
  assert.ok(moved, 'no Build prompt row in the Card seats box');
  assert.deepEqual(await sent(w, () => act(moved, 'build-prompt-lean').click()),
    [['control', { action: 'build-prompt', args: ['lean'], repo: 'sample' }]]);
});
