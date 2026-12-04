// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination, part 2 (issue 2790) on its page, in jsdom: Rules › Presets (the editor of all
// 59 preset fields in the seven groups, the settings a preset holds with no row), Rules › Setup Wizard (the checklist
// rail of Step 0 and the seven groups) and Rules › Model Prices (the :fast editor and Add model), each with the
// mockup's button labels. The behaviour of each part on its own: dashboard-view.rules-presets.test.mjs,
// dashboard-view.setup-studio.test.mjs and dashboard-view.rules-prices.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deliver, settle, full, act, panel, pricesP, clone, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
// The Rules view's seven groups, in their order (SETS of rules-rows.js), as the editor and the setup's rail show them.
const GROUPS = ['queue', 'models', 'belt', 'testing', 'landing', 'spend', 'automation'];
const STEPS = ['Queue & intake', 'Models & AI', 'Belt & lanes', 'Testing & checks', 'Landing & push', 'Spend & limits', 'Automation & Foreman'];
// A preset of yours that holds customHookTimeout, a setting with no row on the Board.
const NIGHT = { id: 'night-shift', name: 'Night shift', from: null, version: 3, what: 'At night.', builtin: false, set: { cap: 4, customHookTimeout: 30 } };
const SOLO = { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card at a time.', builtin: true, set: { cap: 1 } };
// The panels of the Rules tab that the view shows (each other one has data-view-off).
const shown = (w) => Array.from(w.document.querySelectorAll('#grid > [id^="panel-"]')).filter((p) => !p.hasAttribute('data-view-off')).map((p) => p.id);
const pp = (w) => panel(w, 'rules-presets');
const type = (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('input')); };

function presets(query) {
  const w = v2({ query }), d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [clone(SOLO), clone(NIGHT)], skipped: [], here: null };
  deliver(w, d);
  return w;
}

// Bugs it catches: Rules › Presets on v2 that shows another panel of the tab, and an editor that leaves out one of the
// 59 fields a preset can hold (the 18 settings #2553 added, the blockrun, fix, testFix and tests seats), draws one twice,
// or puts them out of the seven groups of the Rules view.
test('v2 Rules › Presets: the editor has an In preset box for each of the 59 preset fields, in the seven groups', () => {
  const w = presets('?tab=rules&view=presets');
  assert.deepEqual(shown(w), ['panel-rules-presets'], 'Presets alone');
  act(pp(w), 'preset-new').click();
  const keys = Array.from(pp(w).querySelectorAll('[data-act^="preset-in-"]'), (x) => x.dataset.act.slice('preset-in-'.length));
  assert.equal(keys.length, 59, `59 fields: ${keys.join(' ')}`);
  assert.equal(new Set(keys).size, 59, 'each field once');
  for (const k of ['blockrun', 'fix', 'testFix', 'tests', 'healsdays', 'docsweeps', 'harmbatch']) assert.ok(keys.includes(k), `${k} has its row`);
  assert.deepEqual(Array.from(pp(w).querySelectorAll('.rules-group[data-set]'), (g) => g.dataset.set), GROUPS);
});

// Bugs it catches: a preset's setting with no row (customHookTimeout) not named in the editor, or dropped by a save of
// a copy; and the copy's button with a label that is not the mockup's (it said "Save as a new preset").
test('v2 Rules › Presets: Edit names the settings with no row, and Save as new preset keeps them', async () => {
  const w = presets('?tab=rules&view=presets&project=sample');
  act(pp(w), 'preset-pick-night-shift').click();
  act(pp(w), 'preset-edit-night-shift').click();
  const ed = pp(w).querySelector('.pre-detail');
  assert.equal(ed.querySelector('.pre-kept').textContent, 'Also in the preset, with no row here: customHookTimeout. A save keeps them as they are.');
  const copy = act(ed, 'preset-save-copy');
  assert.equal(copy.textContent, 'Save as new preset');
  w.posts.splice(0);
  copy.click();
  await settle(); await settle();
  const args = w.posts.splice(0).map((p) => p.body.args);
  assert.equal(args.length, 1, 'one save');
  assert.deepEqual(JSON.parse(args[0][args[0].indexOf('--set') + 1]), { cap: 4, customHookTimeout: 30 }, 'the hidden setting is in the save');
  assert.ok(!args[0].includes('--id'), 'a new preset, not version 4 of Night shift');
});

// Bugs it catches: Rules › Setup Wizard on v2 that shows no setup for a project not set up (the view has no panel of
// its own: the setup's box is its page), or a rail without Step 0 or one of the seven groups.
test('v2 Rules › Setup Wizard: a project not set up shows the rail of Step 0 and the seven groups, and the rules set', async () => {
  const w = v2({ query: '?tab=rules&view=setup&project=sample' }), d = full();
  d.panels.rules.data.control = { ...clone(DEFAULTS), onboarded: null };
  deliver(w, d);
  await settle();
  const box = $(w, '#onboard');
  assert.equal(box.hidden, false, 'the setup shows');
  assert.deepEqual(shown(w), [], 'no panel of the tab over it');
  const rail = Array.from(box.querySelectorAll('.onboard-rail .onboard-steps li'), (li) => li.textContent);
  assert.match(rail[0], /^0\. Starting preset or project/);
  assert.deepEqual(rail.slice(1), STEPS.map((s, i) => `${i + 1}. ${s}`));
  assert.match(box.querySelector('.onboard-count').textContent, /^0 of \d+ rules set$/);
});

// The prices of claude-opus-5-5 (the builder's model in full()) and of its fast mode, both built in.
const row = (model, input, output, cacheRead) => ({ model, input, output, cacheRead, cacheWrite: input * 1.25 });
function prices() {
  const w = v2({ query: '?tab=rules&view=prices' }), d = full();
  d.panels.rules.data.prices = { builtIn: [row('claude-opus-5-5', 4, 20, 0.2), row('claude-opus-5-5:fast', 8, 40, 0.4)], overrides: {}, names: { 'claude-opus-5-5': 'Opus 5.5' }, seen: [] };
  deliver(w, d);
  return w;
}

// Bugs it catches: Rules › Model Prices on v2 that shows another panel, a :fast editor whose save button is not the
// mockup's Save :fast (it said Save, as the model's own price does) or that saves under the model's own ID.
test('v2 Rules › Model Prices: Edit :fast opens the four rates with Save :fast, which saves <model>:fast', async () => {
  const w = prices();
  assert.deepEqual(shown(w), ['panel-rules-prices'], 'Model Prices alone');
  const tile = () => pricesP(w).querySelector('.rules-price-seat[data-model="claude-opus-5-5"]');
  act(tile(), 'price-fast-edit').click();
  // Cache write is left empty when it is 1.25 × input, the price the engine charges with none.
  assert.deepEqual(['input', 'output', 'cacheRead', 'cacheWrite'].map((k) => act(tile(), `price-${k}`).value), ['8', '40', '0.4', '']);
  const save = act(tile(), 'price-save');
  assert.equal(save.textContent, 'Save :fast');
  type(act(tile(), 'price-input'), '9');
  w.posts.splice(0);
  save.click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.args || p.body.args), [['set', 'claude-opus-5-5:fast', '9', '40', '0.4']]);
});

// Bug it catches: the model's own price editor that says Save :fast, and Add model whose button is not the mockup's
// Save model (it said Save).
test('v2 Rules › Model Prices: the model\'s own price saves with Save, and Add model with Save model', () => {
  const w = prices();
  const tile = pricesP(w).querySelector('.rules-price-seat[data-model="claude-opus-5-5"]');
  act(tile, 'price-edit').click();
  assert.equal(act(pricesP(w).querySelector('.rules-price-seat[data-model="claude-opus-5-5"]'), 'price-save').textContent, 'Save');
  act(pricesP(w), 'price-add').click();
  assert.equal(act(pricesP(w).querySelector('.rules-price-addform'), 'price-add-save').textContent, 'Save model');
});
