// SPDX-License-Identifier: Apache-2.0
// The Task page's step facts under the card's timeline (stepSaid in parts/bench-run.js), a function of data: a step
// record of the results as swe.sh keeps it. Loaded as the Board loads the part, with no page.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'bench-run.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { stepSaid } = parts['bench-run']({});
// As plain data of this realm: the part runs in its own context, whose objects deepEqual would not match.
const said = (s) => JSON.parse(JSON.stringify(stepSaid(s)));

// Bug it guards: a review's or a test's result shown in a colour that says the opposite (a NO-GO or a failed test in
// green), or a result word on a step that has none to give (a build's "ok").
test('stepSaid: a review\'s and a test\'s result with its tone; no result on another step', () => {
  assert.deepEqual(['GO', 'NO-GO', 'pass', 'fail', 'ok', 'skipped'].map((r) => said({ step: 'review', result: r }).result),
    [['GO', 'ok'], ['NO-GO', 'bad'], ['pass', 'ok'], ['fail', 'bad'], ['ok', 'ok'], ['skipped', 'quiet']]);
  assert.deepEqual(said({ step: 'test', result: 'fail' }).result, ['fail', 'bad']);
  assert.equal(said({ step: 'build', result: 'ok' }).result, null, 'a build has no result chip');
  assert.equal(said({ step: 'review', result: '' }).result, null, 'an empty result is not kept');
  assert.equal(said({ step: 'review' }).result, null, 'a missing result is not kept');
});

// Bug it guards: the tokens of one CLI alone (a build on codex read as 0 tokens), or a "0k tok" measure for a step
// that kept none; a model that is not text drawn as a name.
test('stepSaid: the tokens of both CLIs added, null when none are kept; the model only when it is text', () => {
  assert.deepEqual(said({ step: 'build', tokens: { claude: 20000, codex: 300000 }, model: 'claude-sonnet' }), { word: 'build', result: null, model: 'claude-sonnet', tokens: 320000 });
  assert.equal(said({ step: 'fix', tokens: { codex: 5000 } }).tokens, 5000, 'a missing CLI counts 0');
  assert.equal(said({ step: 'fix', tokens: { claude: 0, codex: 0 } }).tokens, null);
  assert.equal(said({ step: 'fix', tokens: null }).tokens, null);
  assert.equal(said({ step: 'fix', tokens: { claude: 'many' } }).tokens, null, 'a count that is not a number is not kept');
  assert.equal(said({ step: 'fix', model: '' }).model, null);
  assert.equal(said({ step: 'fix', model: 7 }).model, null);
});

// Bug it guards: the landed step named "landed" under a bar that says "land".
test('stepSaid: the landed step\'s word is land', () => {
  assert.equal(said({ step: 'landed' }).word, 'land');
  assert.equal(said({ step: 'rebase' }).word, 'rebase');
});
