// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination, part 2 (issue 2790) on its page, in jsdom: Rules › Presets (the editor of all
// 62 preset fields in the seven groups, the settings a preset holds with no row), Rules › Setup Wizard (the checklist
// rail of Step 0 and the seven groups) and Rules › Model Prices (the :fast editor and Add model), each with the
// mockup's button labels. The behaviour of each part on its own: dashboard-view.ct2-rules-presets.test.mjs,
// dashboard-view.ct2-setup-studio.test.mjs and dashboard-view.ct2-rules-prices.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deliver, settle, full, act, panel, pricesP, clone, cases, css } from './dashboard-view.helpers.mjs';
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

// The In preset boxes of each group of the editor, by the group's data-set, in their order on the page.
const inBoxes = (el) => Array.from(el.querySelectorAll('[data-act^="preset-in-"]'), (x) => x.dataset.act.slice('preset-in-'.length));
const byGroup = (w) => Array.from(pp(w).querySelectorAll('.rules-group[data-set]'), (g) => [g.dataset.set, inBoxes(g)]);
// The 62 preset fields in the groups of the Rules view, as the Rules tab places their rows.
const EDITOR = [
  ['queue', ['P0', 'P1', 'P2', 'P3', 'followups', 'blockrun', 'never', 'depGuard', 'followupdepth', 'start', 'startCollaborator', 'flakyheld', 'split']],
  ['models', ['reviewsmax', 'reviewsmin', 'minorstop', 'model', 'tests', 'fix', 'testFix', 'reviewer', 'judge', 'judgeOn', 'judgeRare', 'judgeAlways', 'pick', 'account', 'reviewAccount', 'serena']],
  ['belt', ['cap', 'lanes', 'laneLend']],
  ['testing', ['lint', 'testskip', 'teststep', 'teststeponly', 'failfast', 'mutwhen', 'mutmin', 'suiteMode', 'suiteAtOnce', 'suiteMachine']],
  ['landing', ['visible', 'push', 'landAs', 'prMerge', 'pushCheck', 'pushbatch', 'pushbatchwhen', 'pushbatchtests']],
  ['spend', ['guard', 'cardusd', 'issueusd', 'dayusd']],
  ['automation', ['testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues', 'healsdays', 'docsweeps', 'harmbatch']]];

// Bugs it catches: Rules › Presets on v2 that shows another panel of the tab, and an editor that leaves out one of the
// 62 fields a preset can hold (the 18 settings #2553 added, the blockrun, fix, testFix and tests seats, the three review
// rules), draws one twice, or puts one in the wrong group of the Rules view, or in no group: the boxes are read inside
// each group, so Cards at once under Queue & intake and Blocked cards in a row under Belt & lanes fail. The Tests and
// fix seats, which have no row, stay with Builder, after the Reviews card that opens Models & AI.
test('v2 Rules › Presets: the editor has an In preset box for each of the 62 preset fields, each in its group', () => {
  const w = presets('?tab=rules&view=presets');
  assert.deepEqual(shown(w), ['panel-rules-presets'], 'Presets alone');
  act(pp(w), 'preset-new').click();
  const keys = inBoxes(pp(w));
  assert.equal(keys.length, 62, `62 fields: ${keys.join(' ')}`);
  assert.equal(new Set(keys).size, 62, 'each field once');
  assert.deepEqual(GROUPS, EDITOR.map(([g]) => g));
  assert.deepEqual(byGroup(w), EDITOR, 'each field in its own group, and none out of the groups');
});

// Bugs it catches (F5): the editor's groups with no way to close them and no count of the rules in the preset (the
// mockup's group heads); a count that does not follow an In preset box; a closed group that still draws its rows.
test('v2 Rules › Presets: each editor group says how many of its rules are in the preset, and closes and opens', () => {
  const w = presets('?tab=rules&view=presets&project=sample');
  act(pp(w), 'preset-pick-night-shift').click();
  act(pp(w), 'preset-edit-night-shift').click();
  const count = (g) => pp(w).querySelector(`.rules-group[data-set="${g}"] .rules-group-count`).textContent;
  assert.deepEqual(EDITOR.map(([g]) => count(g)), EDITOR.map(([g, ks]) => `${g === 'belt' ? 1 : 0} of ${ks.length} in preset`), 'Night shift holds Cards at once alone');
  const lend = act(pp(w), 'preset-in-laneLend');
  lend.checked = true; lend.dispatchEvent(new w.Event('change'));
  assert.equal(count('belt'), '2 of 3 in preset', 'the count follows the In preset box');
  const tog = () => act(pp(w), 'preset-group-belt');
  assert.equal(tog().getAttribute('aria-expanded'), 'true', 'a group opens with its rows');
  tog().click();
  assert.deepEqual([tog().getAttribute('aria-expanded'), byGroup(w).find(([g]) => g === 'belt')[1], count('belt')], ['false', [], '2 of 3 in preset'], 'closed: no rows, the count stays');
  tog().click();
  assert.deepEqual(byGroup(w).find(([g]) => g === 'belt')[1], ['cap', 'lanes', 'laneLend'], 'opened again');
});

// Bug it catches (F6): a value control of a rule left out of the preset that puts the rule back in: the plus of Cards
// at once after In preset is cleared added it again, with no In preset click. The control is off until In preset.
test('v2 Rules › Presets: a rule left out of the preset has its value controls off, and a click keeps it out', async () => {
  const w = presets('?tab=rules&view=presets&project=sample');
  act(pp(w), 'preset-pick-night-shift').click();
  act(pp(w), 'preset-edit-night-shift').click();
  const box = act(pp(w), 'preset-in-cap');
  box.checked = false; box.dispatchEvent(new w.Event('change'));
  const up = act(pp(w), 'Cards at once-up');
  assert.equal(up.disabled, true, 'the plus is off');
  assert.equal(act(pp(w), 'preset-set-cap-Off').disabled, true, 'Off is off too');
  up.click();
  assert.equal(act(pp(w), 'preset-in-cap').checked, false, 'Cards at once stays out of the preset');
  w.posts.splice(0);
  act(pp(w), 'preset-save-copy').click();
  await settle(); await settle();
  const args = w.posts.splice(0).map((p) => p.body.args)[0];
  assert.deepEqual(JSON.parse(args[args.indexOf('--set') + 1]), { customHookTimeout: 30 }, 'the save holds no cap');
});

// Bug it catches (E3 of the review): Lanes cleared from the preset with a kind picked from the tray kept Card 1 in the
// key order as a button that said to give it Test fixes: the lane is a div, which the step that turns the row's
// controls off missed.
test('v2 Rules › Presets: Lanes left out of the preset drops the kind picked, so no lane stays a target', () => {
  const w = presets('?tab=rules&view=presets&project=sample');
  act(pp(w), 'preset-pick-night-shift').click();
  act(pp(w), 'preset-edit-night-shift').click();
  const row = () => pp(w).querySelector('.rules-row[data-rule="lanes"]'), tick = (on) => {
    const b = act(pp(w), 'preset-in-lanes');
    b.checked = on; b.dispatchEvent(new w.Event('change'));
  };
  const lane = () => { const l = act(row(), 'lane-1'); return [l.getAttribute('role'), l.tabIndex, l.getAttribute('aria-label')]; };
  tick(true);
  act(row(), 'lanes-kind-test').click();
  assert.deepEqual(lane(), ['button', 0, 'Card 1: give it Test fixes'], 'in the preset, Card 1 takes the kind picked');
  tick(false);
  assert.deepEqual(lane(), [null, -1, 'Card 1'], 'out of the preset, Card 1 is no button and out of the key order');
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
  assert.deepEqual(Array.from(box.querySelectorAll('.onboard-steps .onboard-step'), (b) => b.textContent), STEPS.map((s, i) => `${i + 1}. ${s}`));
  assert.match(box.querySelector('.onboard-count').textContent, /^0 of \d+ rules set$/);
});

// Bugs it catches (F3): a rail step that is plain text, with no button to show its group and no count of its rules
// set; a click there that sends a change; and Finish on the last step, reached from the rail, that sends onboarded
// with the rules of the steps passed over, never shown nor sent.
test('v2 Rules › Setup Wizard: a rail step shows its group with its count of rules set, and Finish waits for a step passed over', async () => {
  const w = v2({ query: '?tab=rules&view=setup&project=sample' }), d = full();
  d.panels.rules.data.control = { ...clone(DEFAULTS), onboarded: null };
  deliver(w, d);
  await settle();
  const box = $(w, '#onboard'), counts = () => Array.from(box.querySelectorAll('.onboard-steps .onboard-step-count'), (c) => c.textContent);
  const sizes = counts().map((c) => Number(/^0 of (\d+) set$/.exec(c)[1]));
  assert.equal(sizes.length, 7, `a count on each step: ${counts()}`);
  assert.equal(`0 of ${sizes.reduce((a, b) => a + b)} rules set`, box.querySelector('.onboard-count').textContent, 'the counts add up to the rules asked');
  const at = () => [box.querySelector('.onboard-body h3').textContent, box.querySelector('.onboard-steps [aria-current="step"]').textContent];
  w.posts.splice(0);
  act(box, 'onboard-step-4').click();
  assert.deepEqual(at(), ['Testing & checks', '4. Testing & checks'], 'the step clicked shows');
  act(box, 'onboard-step-7').click();
  assert.deepEqual([at(), w.posts.length], [['Automation & Foreman', '7. Automation & Foreman'], 0], 'the last step shows, and nothing is sent');
  const next = act(box, 'onboard-next');
  assert.equal(next.textContent, 'Next', 'no Finish while steps 1 to 6 are not set');
  next.click();
  await settle(); await settle();
  const sent = w.posts.splice(0).map((p) => p.body);
  assert.ok(sent.length > 0 && sent.every((p) => p.action !== 'onboarded'), `the last step's rules, no onboarded: ${JSON.stringify(sent.map((p) => p.action))}`);
  assert.deepEqual(at(), ['Queue & intake', '1. Queue & intake'], 'Next shows the first step passed over');
  assert.equal(counts()[6], `${sizes[6]} of ${sizes[6]} set`, 'the step sent counts each rule set');
});

// Bug it catches (E1 of the review): a rail click while a step's save was out changed the step that Next reads once
// the save returns. Next on Spend & limits, then a click on Automation & Foreman while it sent, made that the last
// step, so the setup sent onboarded with Automation's rules never shown nor sent. The rail is off while a save is out.
test('v2 Rules › Setup Wizard: the rail is off while a step saves, so the save never finishes the setup', async () => {
  const w = v2({ query: '?tab=rules&view=setup&project=sample' }), d = full();
  d.panels.rules.data.control = { ...clone(DEFAULTS), onboarded: null };
  deliver(w, d);
  await settle();
  const box = $(w, '#onboard'), next = () => act(box, 'onboard-next'), title = () => box.querySelector('.onboard-body h3').textContent;
  next().click();  // Step 0 to step 1
  for (let i = 0; i < 5; i += 1) { next().click(); await settle(); await settle(); }
  assert.equal(title(), 'Spend & limits', 'steps 1 to 5 confirmed');
  w.posts.splice(0);
  next().click();
  const seven = act(box, 'onboard-step-7');
  assert.equal(seven.disabled, true, 'Automation & Foreman is off while Spend & limits saves');
  seven.click();
  await settle(); await settle();
  const sent = w.posts.splice(0).map((p) => p.body.action);
  assert.ok(sent.length > 0 && !sent.includes('onboarded'), `Spend & limits' rules, no onboarded: ${JSON.stringify(sent)}`);
  assert.deepEqual([title(), next().textContent], ['Automation & Foreman', 'Finish'], 'the save shows the step after Spend & limits');
});

// Bug it catches (E2 of the review): the rail button's reset (color: inherit, font: inherit) came after the active
// step's rule, so the step shown had the weight and color of the others; or the active rule lost its weight. jsdom
// computes the cascade of ct-shell.css on the page, so the case reads each rail button's computed weight and color.
test('v2 Rules › Setup Wizard: the active step on the rail is bold and its color is not the others\'', async () => {
  const w = v2({ query: '?tab=rules&view=setup&project=sample' }), d = full();
  d.panels.rules.data.control = { ...clone(DEFAULTS), onboarded: null };
  const style = w.document.createElement('style'); style.textContent = css; w.document.head.append(style);
  deliver(w, d);
  await settle();
  act($(w, '#onboard'), 'onboard-step-1').click();  // from Step 0 (a list item, no button) to the first step's button
  await settle();
  const rail = Array.from($(w, '#onboard').querySelectorAll('.onboard-steps .onboard-step'), (b) => [b.getAttribute('aria-current'), w.getComputedStyle(b).fontWeight, w.getComputedStyle(b).color]);
  assert.deepEqual(rail.map(([at, weight]) => [at, weight]), [['step', '700'], ...Array(6).fill([null, '400'])], 'the step shown alone is bold');
  assert.ok(rail.slice(1).every(([, , color]) => color !== rail[0][2]), `the step shown has a color of its own: ${JSON.stringify(rail)}`);
});

// The prices of claude-opus-5-5 (the builder's model in full()) and of its fast mode, both built in; overrides: the pack's.
const row = (model, input, output, cacheRead) => ({ model, input, output, cacheRead, cacheWrite: input * 1.25 });
function prices(overrides = {}) {
  const w = v2({ query: '?tab=rules&view=prices' }), d = full();
  d.panels.rules.data.prices = { builtIn: [row('claude-opus-5-5', 4, 20, 0.2), row('claude-opus-5-5:fast', 8, 40, 0.4)], overrides, names: { 'claude-opus-5-5': 'Opus 5.5' }, seen: [] };
  deliver(w, d);
  return w;
}
// A button's name and the words on it: a voice control finds the button by those words, so its name starts with them.
const said = (b) => [b.textContent, b.getAttribute('aria-label')];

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
  // Bug (F1): its name was "Save claude-opus-5-5:fast", which does not hold the words Save :fast.
  assert.deepEqual(said(save), ['Save :fast', 'Save :fast price of claude-opus-5-5']);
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
  // Bug (F1): its name was "Save this model in the pack", which does not hold the words Save model.
  assert.deepEqual(said(act(pricesP(w).querySelector('.rules-price-addform'), 'price-add-save')), ['Save model', 'Save model in the pack']);
});

// Bug it catches (F4): with a :fast price of yours over a built-in one, the fast line showed Reset :fast in place of
// Remove :fast price, so the two never showed together, also with Edit :fast open.
test('v2 Rules › Model Prices: your :fast price over a built-in one has Reset :fast and Remove :fast price', async () => {
  const w = prices({ 'claude-opus-5-5:fast': { input: 9, output: 40, cacheRead: 0.4 } });
  const line = () => pricesP(w).querySelector('.rules-price-seat[data-model="claude-opus-5-5"] .rules-price-fastline');
  act(line(), 'price-fast-edit').click();
  assert.equal(act(line(), 'price-fast-reset').textContent, 'Reset :fast to built-in ($8 / $40 / $0.4 / $10)');
  const remove = act(line(), 'price-fast-remove');
  assert.deepEqual(said(remove), ['Remove :fast price', 'Remove :fast price of claude-opus-5-5']);
  w.posts.splice(0);
  remove.click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.args || p.body.args), [['clear', 'claude-opus-5-5:fast']]);
});

// Bug it catches: a seat on an alias priced as claude-opus-5-5:fast, with your :fast price over the built-in one, had
// Change this price open the editor alone (editRow), with Reset :fast but never Remove :fast price, which the model's
// own fast line offers beside it.
test('v2 Rules › Model Prices: Change this price on a seat on a fast mode you price has Reset :fast and Remove :fast price', async () => {
  const w = v2({ query: '?tab=rules&view=prices' }), d = full();
  d.panels.rules.data.prices = { builtIn: [row('claude-opus-5-5', 4, 20, 0.2), row('claude-opus-5-5:fast', 8, 40, 0.4)], names: { 'claude-opus-5-5': 'Opus 5.5' }, seen: [],
    overrides: { 'claude-opus-5-5:fast': { input: 9, output: 40, cacheRead: 0.4, aliases: ['gpt-daybreak-blue-latest'] } } };
  d.panels.rules.data.modelSettings.reviewer.model = 'gpt-daybreak-blue-latest';
  deliver(w, d);
  const seat = () => pricesP(w).querySelector('.rules-price-seat[data-seat="reviewer"]');
  assert.equal(seat().dataset.model, 'claude-opus-5-5:fast', 'the seat runs the fast mode');
  act(seat(), 'price-edit').click();
  assert.equal(act(seat(), 'price-fast-reset')?.textContent, 'Reset :fast to built-in ($8 / $40 / $0.4 / $10)');
  const remove = act(seat(), 'price-fast-remove');
  assert.ok(remove, `Remove :fast price beside the open price: ${seat().textContent}`);
  assert.deepEqual(said(remove), ['Remove :fast price', 'Remove :fast price of claude-opus-5-5']);
  w.posts.splice(0);
  remove.click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.args || p.body.args), [['clear', 'claude-opus-5-5:fast']]);
});
