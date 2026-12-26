// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the effort menu of an OpenCode builder (#3066), on the Builder row
// of Rules, Card seats, and on the Fix and Test fix seats of the Presets editor. The snapshot gives the builder seat
// OpenCode's six efforts (modelSettings.builder.clis.opencode.efforts), and a fix seat takes the builder's. Also the
// Presets editor's Save its rules as a preset, whose rules it keeps, the Rules rows Auto-file self-heals batches and
// Batch card size, and
// Presets on this machine's row of another project after Change preset.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, settle, act, rulesP, panel, cases, cssAt, TA, T0, iso, startFrom, record, clone } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SIX = ['minimal', 'low', 'medium', 'high', 'xhigh', 'max'];
// 344 OpenCode models, as `opencode models` lists them on a build machine: 30 of them hold "deepseek-v4.1".
const MANY = Array.from({ length: 344 }, (_, i) => (i < 30 ? `openrouter/deepseek/deepseek-v4.1-${i}` : `prov${i % 7}/model-${i}`));
// The page at q, with a snapshot whose Presets file holds one preset, so the Presets panel draws its New preset button;
// models, when given, is the builder seat's OpenCode list; setup: the project is not set up yet, so the Setup box opens.
function snapOf(models = null, setup = false) {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [{ id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } }], skipped: [], here: null };
  if (models) {
    Object.values(d.panels).forEach((p) => {
      const b = p.data && p.data.modelSettings && p.data.modelSettings.builder;
      if (b) { b.clis.opencode.models = models; if (b.models) b.models.opencode = models; }
    });
  }
  // The Setup box's preset Solo names a Builder model of its own, which its Next sends unless the row is set.
  if (setup) { d.panels.rules.data.control.onboarded = null; d.panels.rules.data.presets.presets[0].set.model = { cli: 'claude', model: 'claude-sonnet-5-5', effort: null }; }
  return d;
}
function shown(q = '?tab=rules&group=models', models = null, width = undefined, setup = false) {
  const w = v2({ query: q, width });
  deliver(w, snapOf(models, setup));
  return w;
}
const { pick, type } = TA;
const texts = (sel) => [...sel.options].map((o) => o.textContent);

test('Release notes on Default must not show low effort for an Antigravity Flash builder', async () => {
  const d = snapOf(), { control, modelSettings: { builder } } = d.panels.rules.data;
  const model = 'gemini-3.1-flash';
  control.rules.relnotes = true;
  control.relnotes = null;
  control.model = { cli: 'antigravity', model };
  Object.assign(builder, { agent: 'antigravity', model, effort: null, effortFrom: 'seed' });
  builder.models.antigravity = [model];
  builder.clis.antigravity = { models: [model], efforts: [] };
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  const row = () => rulesP(w).querySelector('[data-rule="relnotes"]');
  assert.equal(texts(act(row(), 'relnotes-effort'))[0], 'Default effort');
  pick(act(row(), 'relnotes-cli'), 'opencode');
  await settle();
  const current = row().querySelector('.rules-in-force');
  assert.equal(current.hidden, false);
  assert.match(current.textContent, /Effort\s*not set/);
});

test('Release notes saves the project seat while off and reads both values back independently', async () => {
  const d = snapOf(), c = d.panels.rules.data.control;
  c.rules.relnotes = true;
  c.relnotes = null;
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  const row = () => rulesP(w).querySelector('[data-rule="relnotes"]');
  const field = (key) => act(row(), `relnotes-${key}`);
  assert.match(row().textContent, /Release notes/);
  assert.equal(field('on').getAttribute('aria-pressed'), 'true');
  assert.equal(field('cli').value, '');
  w.posts.splice(0);
  field('off').click();
  await settle();
  pick(field('cli'), 'opencode');
  await settle();
  // Save and its missing-model prompt must use the row label, without a possessive or the raw key.
  field('save').click();
  assert.match(w.document.body.textContent, /Pick a model for Release notes first\./);
  const model = 'openrouter/vendor/m-1';
  pick(field('model'), model);
  await settle();
  pick(field('effort'), 'high');
  await settle();
  field('save').click();
  await settle();
  assert.ok(w.document.body.textContent.includes(`Saved: Release notes now ${model} · high`));
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [
    { action: 'rules', args: ['relnotes=off'], repo: 'sample' },
    { action: 'relnotes', args: ['opencode', model, 'high'], repo: 'sample' },
  ]);
  const saved = snapOf(), record = saved.panels.rules.data.control;
  record.rules.relnotes = false;
  record.relnotes = { cli: 'opencode', model, effort: 'high' };
  next(w, saved);
  assert.equal(field('off').getAttribute('aria-pressed'), 'true');
  assert.equal(field('save').hidden, true);
  for (const [key, value] of Object.entries(record.relnotes)) assert.equal(field(key).value, value);
  field('on').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'rules', args: ['relnotes=on'], repo: 'sample' }]);
  // An omitted effort runs at low even on OpenCode, where the builder has no default effort.
  const seeded = snapOf();
  seeded.panels.rules.data.control.rules.relnotes = true;
  seeded.panels.rules.data.control.relnotes = { cli: 'opencode', model };
  next(w, seeded);
  assert.equal(texts(field('effort'))[0], 'Default effort (low)');
  pick(field('effort'), 'high');
  await settle();
  const current = row().querySelector('.rules-in-force');
  assert.equal(current.hidden, false);
  assert.match(current.textContent, /Effort\s*low/);
});

// Bug it catches: the Builder row's effort menu stays disabled, or lists no effort, with opencode picked (the Board of
// OpenCode 1.x, whose builder took none), so the owner cannot run an OpenCode builder at an effort; or Save drops the
// effort and sends `control model opencode <model>` alone.
test('Builder row: with opencode picked the effort menu is enabled, lists the six efforts and Default effort, and Save sends the effort', async () => {
  const w = shown(), row = () => rulesP(w).querySelector('.rules-row[data-rule="builder"]');
  pick(act(row(), 'builder-cli'), 'opencode');
  await settle();
  const eff = act(row(), 'builder-effort');
  assert.equal(eff.disabled, false, 'the effort menu of an OpenCode builder is disabled');
  assert.deepEqual(texts(eff), ['Default effort', ...SIX]);
  pick(act(row(), 'builder-model'), 'openrouter/vendor/m-1');
  await settle();
  pick(act(row(), 'builder-effort'), 'high');
  await settle();
  w.posts.splice(0);
  act(row(), 'builder-save').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.url, p.body]),
    [['control', { action: 'model', args: ['opencode', 'openrouter/vendor/m-1', 'high'], repo: 'sample' }]]);
});

// Bug it catches: the Fix seat or the Test fix seat of a preset keeps the effort menu disabled for opencode, though
// they run on the builder's CLI list and `control fix` and `control test-fix` take an OpenCode effort; or Save drops
// the effort picked from the preset it sends to control.
test('Presets editor: the Fix and Test fix seats with opencode picked list the six efforts and Default effort, enabled, and Save sends each effort', async () => {
  const w = shown('?tab=rules');
  const P = () => panel(w, 'rules-presets');
  act(P(), 'preset-new').click();
  await settle();
  for (const k of ['fix', 'testFix']) {
    const inP = act(P(), `preset-in-${k}`);
    assert.ok(inP, `no ${k} seat in the Presets editor`);
    if (!inP.checked) { inP.click(); await settle(); }
    pick(act(P(), `preset-seat-${k}-cli`), 'opencode');
    await settle();
    const eff = act(P(), `preset-seat-${k}-effort`);
    assert.equal(eff.disabled, false, `the ${k} seat's effort menu is disabled for opencode`);
    assert.deepEqual(texts(eff), ['Default effort', ...SIX], `the ${k} seat's efforts`);
    pick(act(P(), `preset-seat-${k}-model`), 'openrouter/vendor/m-1');
    await settle();
    pick(act(P(), `preset-seat-${k}-effort`), k === 'fix' ? 'high' : 'max');
    await settle();
  }
  w.posts.splice(0);
  act(P(), 'preset-save').click();
  await settle(); await settle();
  const sent = w.posts.find((p) => p.url === 'control' && p.body.action === 'preset' && p.body.args[0] === 'save');
  assert.ok(sent, 'Save sent no `preset save` to control');
  const set = JSON.parse(sent.body.args[sent.body.args.indexOf('--set') + 1]);
  assert.deepEqual([set.fix, set.testFix], [{ cli: 'opencode', model: 'openrouter/vendor/m-1', effort: 'high' },
    { cli: 'opencode', model: 'openrouter/vendor/m-1', effort: 'max' }], 'Save drops a seat\'s OpenCode effort');
});
// Bug it catches: Save its rules as a preset dropped rules.healbatch (Auto-file self-heals batches), as the editor's
// RULES had no row for it, though `preset save` (PRESETRULES, lib/preset.sh) keeps it.
test('Presets editor: Save its rules as a preset keeps the project\'s rules.healbatch', async () => {
  const d = snapOf(); d.panels.rules.data.control.rules = { ...d.panels.rules.data.control.rules, healbatch: true };
  const w = v2({ query: '?tab=rules' }); deliver(w, d);
  const P = () => panel(w, 'rules-presets');
  act(P(), 'preset-save-rules').click();
  await settle();
  // Bug it catches: with no Rules row of its own, the editor put the rule under the first part of Automation & Foreman
  // (Foreman acts without asking), not in Self-heals & maintenance beside Auto-file harm batches.
  const rows = [...P().querySelectorAll('.rules-row[data-rule], h6.rules-group-name')];
  const at = rows.findIndex((x) => x.dataset.rule === 'healbatch');
  assert.ok(at > 0, 'the editor drew no row for rules.healbatch');
  assert.equal(rows[at - 1].dataset.rule, 'harmbatch', 'Auto-file self-heals batches is not directly under Auto-file harm batches');
  assert.equal(rows.slice(0, at).filter((x) => x.tagName === 'H6').pop().textContent, 'Self-heals & maintenance');
  w.posts.splice(0);
  act(P(), 'preset-save').click();
  await settle(); await settle();
  const sent = w.posts.find((p) => p.url === 'control' && p.body.action === 'preset' && p.body.args[0] === 'save');
  assert.ok(sent, 'Save sent no `preset save` to control');
  assert.equal(JSON.parse(sent.body.args[sent.body.args.indexOf('--set') + 1]).rules.healbatch, true, 'the saved preset left out rules.healbatch');
});
// Bug it catches: the Rules tab had no row for rules.healbatch, so the rule Auto-file self-heals batches could be turned
// on only with the command; or the row sat away from Auto-file harm batches, sent another rule, or its Undo left it on.
test('Rules: On in Auto-file self-heals batches, under Auto-file harm batches, sends healbatch=on, and its Undo sends healbatch=off', async () => {
  const d = snapOf(); d.panels.rules.data.control.rules = { ...d.panels.rules.data.control.rules, harmbatch: false, healbatch: false };
  const w = v2({ query: '?tab=rules' }); deliver(w, d);
  const row = rulesP(w).querySelector('.rules-row[data-rule="healbatch"]');
  assert.ok(row, 'the Rules tab drew no row Auto-file self-heals batches');
  assert.equal(row.previousElementSibling && row.previousElementSibling.dataset.rule, 'harmbatch', 'the row is not directly under Auto-file harm batches');
  w.posts.splice(0);
  act(row, 'healbatch-on').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'rules', args: ['healbatch=on'], repo: 'sample' }], 'On did not send rules healbatch=on');
  act(rulesP(w).querySelector('.rules-note'), 'undo').click();
  await settle(); await settle();
  // The Undo goes with the change it undoes (undoes, undoRun in panels/rules.js), so the host keeps a save made since.
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'rules', args: ['healbatch=off'], repo: 'sample', undoes: [['rules', ['healbatch=on']]] }], 'Undo did not send rules healbatch=off with the change it undoes');
});
// Bug it catches: the Rules tab had no row Batch card size, so rules.batchsize could be set only with the command; or
// the row sat away from Auto-file harm batches, dropped a size set with the command, sent another value, its Undo did
// not send the size before, or the batch rows still said a fixed "up to 10" in place of the size in force.
test('Rules: 5 entries in Batch card size, above Auto-file harm batches, sends batchsize=5, and its Undo sends the size before', async () => {
  const d = snapOf(); d.panels.rules.data.control.rules = { ...d.panels.rules.data.control.rules, batchsize: 7, harmbatch: false, healbatch: false };
  const w = v2({ query: '?tab=rules' }); deliver(w, d);
  const row = rulesP(w).querySelector('.rules-row[data-rule="batchsize"]');
  assert.ok(row, 'the Rules tab drew no row Batch card size');
  assert.equal(row.nextElementSibling && row.nextElementSibling.dataset.rule, 'harmbatch', 'the row is not directly above Auto-file harm batches');
  assert.deepEqual([...row.querySelectorAll('[data-act^="batchsize-"]')].map((b) => b.textContent), ['1 entry', '3 entries', '5 entries', '7 entries', '10 entries']);
  for (const k of ['harmbatch', 'healbatch']) assert.match(rulesP(w).querySelector(`.rules-row[data-rule="${k}"]`).textContent, /up to 7 /, `${k} does not say the size in force`);
  w.posts.splice(0);
  act(row, 'batchsize-5').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'rules', args: ['batchsize=5'], repo: 'sample' }], '5 entries did not send rules batchsize=5');
  act(rulesP(w).querySelector('.rules-note'), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'rules', args: ['batchsize=7'], repo: 'sample', undoes: [['rules', ['batchsize=5']]] }], 'Undo did not send rules batchsize=7 with the change it undoes');
});
// Bug it catches: the preset marks counted healbatch under the row Auto-file harm batches, so after a preset with both
// rules Off and `rules healbatch=on`, the unchanged harm row showed "has Off" and its Put back changed healbatch.
test('Rules: a preset with both batch rules Off, then healbatch=on, marks only Auto-file self-heals batches as modified', async () => {
  const d = snapOf(), c = d.panels.rules.data.control;
  c.rules = { ...c.rules, harmbatch: false, healbatch: true };
  c.preset = { id: 'solo', version: 1, set: { rules: { harmbatch: false, healbatch: false } } };
  const w = v2({ query: '?tab=rules' }); deliver(w, d);
  const row = (k) => rulesP(w).querySelector(`.rules-row[data-rule="${k}"]`);
  assert.equal(row('harmbatch').dataset.drift, undefined, 'Auto-file harm batches is marked modified though only healbatch differs');
  assert.equal(row('harmbatch').querySelector('[data-act^="preset-putback"]'), null, 'Auto-file harm batches has a Put back');
  assert.equal(row('healbatch').dataset.drift, 'true', 'Auto-file self-heals batches is not marked modified');
  w.posts.splice(0);
  act(row('healbatch'), 'preset-putback-healbatch').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['putback', 'healbatch']], 'Put back did not put back healbatch alone');
});

const builderRow = (w) => rulesP(w).querySelector('.rules-row[data-rule="builder"]');
const hits = (el) => [...el.querySelectorAll('.rules-price-linebtn')].map((b) => b.dataset.model);
const savedArgs = async (w, el, act0) => {
  w.posts.splice(0);
  act(el(), act0).click();
  await settle(); await settle();
  return w.posts.filter((p) => p.url === 'control').map((p) => p.body);
};

// Bug it catches: a model menu of 344 OpenCode models with no search (the owner scrolled, gave up and typed a name
// with no provider, which OpenCode refuses); a find field that lists more than 12 rows or no "and N more" line, matches
// case or the start of the name only, or a click that sets the text typed and not the row's full name.
test('Builder row with 344 OpenCode models: a find field and no select; typing lists 12 matches and "and N more", and a click sets the full name', async () => {
  const w = shown(undefined, MANY);
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  assert.equal(builderRow(w).querySelector('.rules-model select[data-act="builder-model"]'), null, 'a select of 344 models is drawn');
  const find = act(builderRow(w), 'builder-model-find');
  assert.ok(find, 'no find field on the Builder row');
  assert.equal(find.placeholder, 'Find a opencode model');
  assert.ok(find.classList.contains('field') && find.classList.contains('rules-field'));
  type(find, 'DeepSeek-V4.1');
  const box = find.closest('.rules-model-find');
  assert.deepEqual(hits(box), MANY.slice(0, 12), 'the first 12 models that hold the text, case ignored');
  assert.equal(box.querySelector('.rules-model-more').textContent, 'and 18 more: type more');
  type(find, 'deepseek-v4.1-2');
  assert.deepEqual(hits(box), ['openrouter/deepseek/deepseek-v4.1-2', 'openrouter/deepseek/deepseek-v4.1-20', 'openrouter/deepseek/deepseek-v4.1-21',
    'openrouter/deepseek/deepseek-v4.1-22', 'openrouter/deepseek/deepseek-v4.1-23', 'openrouter/deepseek/deepseek-v4.1-24', 'openrouter/deepseek/deepseek-v4.1-25',
    'openrouter/deepseek/deepseek-v4.1-26', 'openrouter/deepseek/deepseek-v4.1-27', 'openrouter/deepseek/deepseek-v4.1-28', 'openrouter/deepseek/deepseek-v4.1-29'], 'a part of the name matches');
  assert.equal(box.querySelector('.rules-model-more').hidden, true, 'no "and N more" line with 11 matches');
  box.querySelector('.rules-price-linebtn[data-model="openrouter/deepseek/deepseek-v4.1-25"]').click();
  await settle();
  assert.equal(act(builderRow(w), 'builder-model-find').value, 'openrouter/deepseek/deepseek-v4.1-25', 'the picked model shows in the field');
  assert.deepEqual(await savedArgs(w, () => builderRow(w), 'builder-save'), [{ action: 'model', args: ['opencode', 'openrouter/deepseek/deepseek-v4.1-25'], repo: 'sample' }]);
});

// Bug it catches: Enter in the find field does not pick its first row; a model OpenCode lists after the snapshot (not
// in the list yet) cannot be set from the find field, or is set with no "(not listed)" word, so the owner does not see
// that the list lacks it.
test('Builder row with 344 OpenCode models: Enter picks the first row; the text typed is saved as the model and said to be not listed', async () => {
  const w = shown(undefined, MANY);
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  type(act(builderRow(w), 'builder-model-find'), 'V4.1-29');
  act(builderRow(w), 'builder-model-find').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
  await settle();
  assert.equal(act(builderRow(w), 'builder-model-find').value, 'openrouter/deepseek/deepseek-v4.1-29', 'Enter did not pick the first row');
  const find = act(builderRow(w), 'builder-model-find');
  type(find, 'newprov/new-model');
  const note = find.closest('.rules-model-find').querySelector('.rules-model-note');
  assert.equal(note.hidden, false);
  assert.equal(note.textContent, 'newprov/new-model (not listed)');
  assert.deepEqual(await savedArgs(w, () => builderRow(w), 'builder-save'), [{ action: 'model', args: ['opencode', 'newprov/new-model'], repo: 'sample' }]);
});

// Bug it catches: a find field drawn for a short list (Claude's and Codex's 4 to 11 models), where a menu is quicker.
test('Builder row with 11 OpenCode models: the model menu stays a select', async () => {
  const w = shown(undefined, MANY.slice(20, 31));
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  const sel = act(builderRow(w), 'builder-model');
  assert.equal(sel.tagName, 'SELECT');
  assert.deepEqual([...sel.options].map((o) => o.value).slice(1, 12), MANY.slice(20, 31));
  assert.equal(act(builderRow(w), 'builder-model-find'), null);
});

// Bugs it catches: a model of the list typed in full showed no rows, so the other models that hold its name were hidden
// and Enter had no row to pick; and each row had one data-act, so a snapshot's redraw gave the focus on the second row
// to the first, and Enter then picked another model.
test('Builder row with 344 OpenCode models: a full name typed lists its rows, Enter picks it, and a redraw keeps the focus on its row', async () => {
  const w = shown(undefined, MANY);
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  type(act(builderRow(w), 'builder-model-find'), 'openrouter/deepseek/deepseek-v4.1-2');
  const box = () => act(builderRow(w), 'builder-model-find').closest('.rules-model-find');
  assert.deepEqual(hits(box()), ['openrouter/deepseek/deepseek-v4.1-2', ...MANY.slice(20, 30)], 'the full name typed hides its rows');
  box().querySelectorAll('.rules-price-linebtn')[1].focus();
  next(w, snapOf([...MANY, 'newprov/new-model']));  // a model more: the row is drawn again, not kept
  await settle();
  assert.equal(w.document.activeElement.dataset.model, 'openrouter/deepseek/deepseek-v4.1-20', 'the redraw moved the focus to another row');
  act(builderRow(w), 'builder-model-find').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
  await settle();
  assert.deepEqual(await savedArgs(w, () => builderRow(w), 'builder-save'), [{ action: 'model', args: ['opencode', 'openrouter/deepseek/deepseek-v4.1-2'], repo: 'sample' }]);
});

// Bug it catches: in the Setup box the find field's change, as the focus left it for a row pressed, saved the text
// typed and redrew the box, which took the row out before its click: `control model opencode deepseek-v4.1` was sent,
// which OpenCode refuses, and not the row's full name. The text typed is still saved when the focus leaves the field;
// and that save, the row's first, sets the row, so Next does not send the preset's model over it.
test('Setup, Builder row with 344 OpenCode models: leaving the field saves the text typed and Next keeps it; a click on a row saves its full name', async () => {
  const w = shown('?tab=rules', MANY, undefined, true), ob = () => w.document.getElementById('onboard');
  const row = () => ob().querySelector('.onboard-body .rules-row[data-rule="builder"]'), sent = () => w.posts.splice(0).filter((p) => p.url === 'control' && p.body.action === 'model').map((p) => p.body.args);
  startFrom(w, 'preset:solo');
  await settle();
  // The Builder row's find field, focused, with opencode picked on the setup's step 2.
  const opencode = async () => {
    act(ob(), 'onboard-step-2').click();
    await settle();
    if (act(row(), 'builder-cli').value !== 'opencode') pick(act(row(), 'builder-cli'), 'opencode');
    await settle(); await settle();
    w.posts.splice(0);
    const find = act(row(), 'builder-model-find');
    find.focus();
    return find;
  };
  const find = await opencode();
  type(find, 'newprov/new-model');
  find.blur();
  await settle(); await settle();
  // Set from the setup, the row sends the text alone: its own seat change leaves the preset's out of the lead (onbLead).
  assert.deepEqual(sent().at(-1), ['opencode', 'newprov/new-model'], 'leaving the field did not save the text typed last');
  act(ob(), 'onboard-next').click();
  await settle(); await settle();
  assert.deepEqual(sent(), [], 'Next sent a model over the one saved when the focus left the field');
  const again = await opencode();
  type(again, 'deepseek-v4.1');
  const hit = row().querySelector('.rules-price-linebtn[data-model="openrouter/deepseek/deepseek-v4.1-3"]');
  // A browser moves the focus at a press that is not stopped, and the field's change fires then; jsdom moves none.
  const press = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true });
  hit.dispatchEvent(press);
  if (!press.defaultPrevented) { again.dispatchEvent(new w.Event('change', { bubbles: true })); hit.focus(); }
  hit.click();
  await settle(); await settle();
  assert.deepEqual(sent(), [['opencode', 'openrouter/deepseek/deepseek-v4.1-3']], 'a click on a row did not save its full name alone');
});

// Bug it catches: Setup from a preset whose Builder is OpenCode `deepseek-v4.1-flash-1017` (no provider) sent that
// name ahead of the full name typed in its place (onbLead): OpenCode refuses it, and the typed model was never sent.
test('Setup, preset Builder with a providerless OpenCode model: leaving the find field sends only the full name typed', async () => {
  const d = snapOf(MANY.concat('openrouter/deepseek/deepseek-v4.1-flash-1017'), true);
  d.panels.rules.data.presets.presets[0].set.model = { cli: 'opencode', model: 'deepseek-v4.1-flash-1017', effort: null };
  const w = v2({ query: '?tab=rules' }), ob = () => w.document.getElementById('onboard');
  deliver(w, d);
  const row = () => ob().querySelector('.onboard-body .rules-row[data-rule="builder"]');
  startFrom(w, 'preset:solo');
  await settle();
  act(ob(), 'onboard-step-2').click();
  await settle(); await settle();
  w.posts.splice(0);
  const find = act(row(), 'builder-model-find');
  find.focus();
  type(find, 'openrouter/deepseek/deepseek-v4.1-flash-1017');
  find.blur();
  await settle(); await settle();
  const sent = w.posts.splice(0).filter((p) => p.url === 'control' && p.body.action === 'model').map((p) => p.body.args);
  assert.deepEqual(sent, [['opencode', 'openrouter/deepseek/deepseek-v4.1-flash-1017']], 'the preset\'s Builder model was sent ahead of the one typed');
});

// Bug it catches: on a 390px phone the find field and its rows keep a desktop width and run past the row, or are cut.
// jsdom lays nothing out, so the phone rule of the field's class is read from ct-board.css.
test('Builder row find field at 390px: its box has the full-width class, whose phone rule takes the full width', async () => {
  const w = shown(undefined, MANY, 390);
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  const box = act(builderRow(w), 'builder-model-find').parentElement;
  assert.ok(box.classList.contains('rules-model-find'), 'the find box has no .rules-model-find class');
  assert.ok(box.querySelector('ul.rules-price-lines'), 'the list is not in the find box');
  const full = (width) => cssAt(width).split('}').some((b) => { const [s, body = ''] = b.split('{'); return /\.rules-model-find(?![\w-])/.test(s) && body.includes('width: 100%'); });
  assert.equal(full(390), true, 'no full-width rule for .rules-model-find at 390px');
  assert.equal(full(1440), false, 'the full-width rule is the phone\'s only');
});

// Bug it catches: the Presets editor's seats keep a 344-option menu, or a row clicked there does not set the seat.
test('Presets editor: a Fix seat with 344 OpenCode models is a find field, and a click sets the seat\'s model', async () => {
  const w = shown('?tab=rules', MANY);
  const P = () => panel(w, 'rules-presets');
  act(P(), 'preset-new').click();
  await settle();
  if (!act(P(), 'preset-in-fix').checked) { act(P(), 'preset-in-fix').click(); await settle(); }
  pick(act(P(), 'preset-seat-fix-cli'), 'opencode');
  await settle();
  assert.equal(P().querySelector('select[data-act="preset-seat-fix-model"]'), null, 'a select of 344 models is drawn');
  type(act(P(), 'preset-seat-fix-model-find'), 'v4.1-7');
  P().querySelector('.rules-price-linebtn[data-model="openrouter/deepseek/deepseek-v4.1-7"]').click();
  await settle();
  const sent = (await savedArgs(w, P, 'preset-save')).find((b) => b.action === 'preset' && b.args[0] === 'save');
  assert.deepEqual(JSON.parse(sent.args[sent.args.indexOf('--set') + 1]).fix, { cli: 'opencode', model: 'openrouter/deepseek/deepseek-v4.1-7', effort: null });
});

// Bug it catches: Presets on this machine read another project's record from the snapshot alone, so after Change
// preset for widgetshop succeeded its row still named the old preset until a new snapshot came.
test('Presets on this machine: Change preset for another project shows the new preset at the answer, and a newer snapshot wins', async () => {
  const d = snapOf(), r = d.panels.rules.data;
  r.presets.presets.push({ id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } });
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', repos: undefined, others: undefined } };
  r.others.widgetshop.control.preset = { id: 'solo', version: 1, set: { cap: 1 }, at: '2026-11-09T16:00:00Z' };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = () => panel(w, 'rules-presets').querySelector('.pre-projects tr[data-repo="widgetshop"]');
  const cur = () => row().children[1].textContent;  // the Preset cell: the menu beside it names every preset
  assert.equal(cur(), 'Solo', 'widgetshop does not show its preset in force before the change');
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record({ cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } });
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  const sent = w.posts.find((p) => p.url === 'control' && p.body.action === 'preset' && p.body.args[0] === 'apply');
  assert.equal(sent && sent.body.repo, 'widgetshop', 'Change preset sent no apply to widgetshop');
  assert.equal(cur(), 'Bug bash', 'widgetshop\'s row still names the old preset after the host answered');
  // A snapshot read after the answer that holds another record for widgetshop (here: no preset) wins and shows.
  const d2 = clone(d);
  d2.updatedAt = iso(T0 + 60000);
  d2.panels.rules.data.others.widgetshop.control.preset = null;
  next(w, d2); await settle();
  assert.equal(cur(), 'Custom rules', 'a newer snapshot\'s record of widgetshop did not replace the answer\'s');
});

// Bug it catches: Antigravity's 23-model list crossed the old 20-model cutoff and switched to modelFind instead of a select dropdown.
test('Builder row with 23 Antigravity models: renders a select dropdown and not modelFind', async () => {
  const agy = Array.from({ length: 23 }, (_, i) => `gemini-4-model-${i}`);
  const d = snapOf();
  Object.values(d.panels).forEach((p) => { const b = p.data && p.data.modelSettings && p.data.modelSettings.builder; if (b) b.clis.antigravity = { models: agy, efforts: ['low', 'medium', 'high'] }; });
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  pick(act(builderRow(w), 'builder-cli'), 'antigravity');
  await settle();
  const sel = act(builderRow(w), 'builder-model');
  assert.equal(sel.tagName, 'SELECT', 'a 23-model Antigravity list should render a select dropdown');
  assert.deepEqual([...sel.options].map((o) => o.value).slice(1, 24), agy);
  assert.equal(act(builderRow(w), 'builder-model-find'), null, 'modelFind must not render for 23 models');
});

// Bug it catches: modelFind pre-filled with the selected model hides all other models with no clear button, or clearing
// overwrites the seat draft with an empty string before the user picks or types a new model.
test('Builder row with 344 OpenCode models: clear button empties the filter and shows browsable rows without wiping the seat draft', async () => {
  const w = shown(undefined, MANY);
  pick(act(builderRow(w), 'builder-cli'), 'opencode');
  await settle();
  assert.equal(act(builderRow(w), 'builder-model-clear').hidden, true, 'clear button should be hidden when the input is empty');
  const find0 = act(builderRow(w), 'builder-model-find');
  type(find0, MANY[25]);
  find0.closest('.rules-model-find').querySelector(`.rules-price-linebtn[data-model="${MANY[25]}"]`).click();
  await settle();
  const find = act(builderRow(w), 'builder-model-find'), clear = act(builderRow(w), 'builder-model-clear');
  const box = find.closest('.rules-model-find');
  assert.equal(find.value, MANY[25]);
  assert.equal(clear.type, 'button');
  assert.equal(clear.getAttribute('aria-label'), 'Clear model filter');
  assert.equal(clear.hidden, false, 'clear button should show when the input has text');
  assert.deepEqual(hits(box), [MANY[25]], 'pre-filled exact match hides other models until cleared');
  const press = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true });
  clear.dispatchEvent(press);
  assert.equal(press.defaultPrevented, true, 'mousedown on clear must keep focus inside .rules-model-find');
  clear.focus();
  clear.click();
  assert.equal(find.value, '', 'clear button did not empty the search input');
  assert.equal(clear.hidden, true, 'clear button should hide after clearing');
  assert.equal(w.document.activeElement, find, 'focus should return to the find input after clearing');
  assert.deepEqual(hits(box), MANY.slice(0, 12), 'clearing should show the first 12 browsable models');
  assert.equal(box.querySelector('.rules-model-more').textContent, 'and 332 more: type more');
  assert.equal(box.querySelector('.rules-model-more').hidden, false);
  assert.equal(box.querySelector('.rules-model-note').hidden, true);
  assert.deepEqual(await savedArgs(w, () => builderRow(w), 'builder-save'),
    [{ action: 'model', args: ['opencode', MANY[25]], repo: 'sample' }], 'clearing to browse must not wipe the seat draft');
});
