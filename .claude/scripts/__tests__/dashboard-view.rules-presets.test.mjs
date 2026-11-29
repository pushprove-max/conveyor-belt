// SPDX-License-Identifier: Apache-2.0
// The Rules tab's presets (parts/rules-presets.js) and the rule Test step (parts/rules-suite.js): the preset bar, the
// marks on the rows a project changed since its preset, Presets, Preview with Also apply to, the editor, and Presets
// on this machine; each change is one `preset` action of POST control. Shared setup: dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { boot, deliver, settle, full, act, rulesP, ruled, panel, clone, iso, T0, CONTROL, pickProject } from './dashboard-view.helpers.mjs';

const SOLO = { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card at a time.', builtin: true,
  set: { cap: 1, pushCheck: true, rules: { teststep: 'solo', teststeponly: false, pushbatch: false } } };
const NIGHT = { id: 'night-shift', name: 'Night shift', from: 'overnight', version: 3, what: 'At night.', builtin: false, set: { cap: 4, start: 'held' } };
// The Rules part: this project's record (cap 2, the rules Solo sets at other values) with <preset> in force, the
// machine's presets, and a second project, other-app, that has Night shift in force with its cap changed since.
function data({ preset = null, cap = 2, solo = SOLO } = {}) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap, pushCheck: null, rules: { ...r.control.rules, teststep: 'on', teststeponly: false, pushbatch: true }, preset };
  r.presets = { file: 'presets.json', unread: null, presets: [solo, NIGHT], skipped: [], here: null };
  const other = { ...clone(r), repo: 'other-app', control: { ...clone(CONTROL), cap: 6, start: 'held', preset: { id: 'night-shift', version: 3, at: iso(T0), set: NIGHT.set, was: null } } };
  Object.assign(r, { repos: ['sample', 'other-app'], others: { 'other-app': other } });
  d.panels.machine.data.repos = ['sample', 'other-app'];
  return d;
}
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const pv = (w) => panel(w, 'rules-preview');
// The host's answer to an apply: the record it wrote, with the time of the apply (preset.at), which its Undo names.
const AT = '2026-11-28T19:19:01Z';
const wrote = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'solo', version: 1, at: AT, set: SOLO.set, was: {} } })) };

// Bug this guards: the preview did not show each rule the preset changes with its value now and after, a skipped row
// was applied anyway, Apply wrote more than one action for the project or had no Undo, or Also apply to did not give
// the other project its own write. Also (review): the Solo note promised a test before a push with that row cleared,
// and said no card runs a Test step, though a main-red fix card keeps its own; and Undo sent a bare `preset undo`,
// which undid an apply made since from a shell in place of this one.
test('Presets: the preview lists the changes, a cleared box is skipped, and Apply sends one apply a project with Undo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  assert.equal(pv(w).querySelector('.panel-title').textContent, 'Preview: Solo');
  const rows = Array.from(pv(w).querySelectorAll('tbody tr[data-rule]'), (tr) => [tr.dataset.rule, ...Array.from(tr.querySelectorAll('.chip'), (c) => c.textContent)]);
  assert.deepEqual(rows, [['cap', '2', '1'], ['teststep', 'On', 'Off with 1 card'], ['pushCheck', "Pack's setting", 'On'], ['pushbatch', 'On', 'Off']]);
  assert.deepEqual(Array.from(pv(w).querySelectorAll('.rules-stat .rules-big'), (x) => x.textContent), ['4', '1', String(41 - 5), '0'], 'change, same, not in it, skipped');
  const would = () => pv(w).querySelector('.rules-would').textContent, tick = (k, on) => { const b = act(pv(w), `preset-row-${k}`); b.checked = on; b.dispatchEvent(new w.Event('change')); };
  assert.match(would(), /the fix card of a red main keeps its own.*linked test files run on main before a push/);
  tick('pushCheck', false);
  assert.doesNotMatch(would(), /before a push/, 'Test before a push cleared: no test before a push is promised');
  tick('pushCheck', true);
  tick('pushbatch', false);
  assert.equal(act(pv(w), 'preset-apply').textContent, 'Apply 3 changes to sample');
  // Its record has none of the four rules Solo sets, and cap 6: five changes, four with Push after a combined test run
  // cleared, as its request skips that rule too.
  assert.match(act(pv(w), 'preset-also-other-app').textContent, /other-app · 4 changes/, 'the count of the other project leaves out the row cleared');
  act(pv(w), 'preset-also-other-app').click();
  const ARGS = ['apply', 'solo', '--version', '1', '--skip', 'pushbatch'];
  w.reply = wrote;
  assert.deepEqual(await sent(w, () => act(pv(w), 'preset-apply').click()), [
    { action: 'preset', args: ARGS, repo: 'other-app' }, { action: 'preset', args: ARGS, repo: 'sample' }], 'each at the version previewed');
  assert.deepEqual(await sent(w, () => act(pv(w).closest('.panel').querySelector('.rules-note'), 'undo').click()), [{ action: 'preset', args: ['undo', '--at', AT], repo: 'sample' }],
    "Undo puts this project's rules back in one action, of this apply alone (its time)");
});

// Bug this guards (review): a row cleared on one project's preview stays cleared on the next project's, and Also
// apply to counts it as skipped there, but Apply and Copy the command sent only the skips of rules that change in the
// project shown: Cards at once cleared on other-app (cap 6), then shown on sample (cap 1, the same as Solo's), was
// applied to other-app.
test('Presets: a row cleared on another project is skipped by Apply and the command for every project', async () => {
  const w = boot({ query: '?tab=rules&project=other-app' });
  deliver(w, data({ cap: 1 }));
  const box = act(pv(w), 'preset-row-cap'); box.checked = false; box.dispatchEvent(new w.Event('change'));
  pickProject(w, 'sample');
  assert.equal(pv(w).querySelector('tbody tr[data-rule="cap"]'), null, 'sample is at cap 1 already: no Cards at once row');
  assert.match(act(pv(w), 'preset-also-other-app').textContent, /other-app · 4 changes/, 'the count of other-app leaves out Cards at once');
  act(pv(w), 'preset-also-other-app').click();
  act(pv(w), 'preset-copy').click();
  assert.equal(pv(w).closest('.panel').querySelector('.rules-note').textContent,'The command: conveyor.sh preset apply solo --version 1 --skip cap', 'the command skips Cards at once');
  w.reply = wrote;
  const ARGS = ['apply', 'solo', '--version', '1', '--skip', 'cap'];
  assert.deepEqual(await sent(w, () => act(pv(w), 'preset-apply').click()), [
    { action: 'preset', args: ARGS, repo: 'other-app' }, { action: 'preset', args: ARGS, repo: 'sample' }], 'other-app gets no Cards at once change');
});

// Bug this guards (review): a project picked while the other projects' writes were out took this project's write,
// and the Board kept one last change for all projects, so the other project's apply had no Undo once this one's
// write came. Each project keeps its own last change, with its own Undo.
test('Presets: Also apply to writes the project of the press, and each project keeps its own Undo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  act(pv(w), 'preset-also-other-app').click();
  let release;
  w.reply = new Promise((res) => { release = () => res(wrote); });
  act(pv(w), 'preset-apply').click();
  await settle();
  pickProject(w, 'other-app');
  release(); w.reply = null;
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.args[0], p.body.repo]), [['apply', 'other-app'], ['apply', 'sample']], 'the last write is to sample, where Apply was pressed');
  const undoOf = () => act(rulesP(w).querySelector('.rules-last'), 'undo');
  assert.match(rulesP(w).querySelector('.rules-last-what').textContent, /applied Solo to other-app/, "other-app's own last change");
  assert.deepEqual(await sent(w, () => undoOf().click()), [{ action: 'preset', args: ['undo', '--at', AT], repo: 'other-app' }]);
  pickProject(w, 'sample');
  assert.match(rulesP(w).querySelector('.rules-last-what').textContent, /applied Solo \(/, "sample's own last change");
});

// Bug this guards (review): the preview offered a change the host refuses with the project's own rules (Low spend's
// teststeponly on over teststep solo), and its Apply was then refused whole. The row is marked kept, unticked, and
// left out of Apply's count.
test('Presets: a change the host refuses with the project\'s rules is marked kept in the preview', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data({ solo: { ...SOLO, set: { cap: 2, guard: 80, rules: { teststeponly: true } } } });
  d.panels.rules.data.control.rules.teststep = 'solo';
  deliver(w, d);
  const row = pv(w).querySelector('tr[data-rule="teststeponly"]');
  assert.equal(row.dataset.skip, 'true');
  assert.match(row.textContent, /kept: refused, teststep=solo with teststeponly=on is refused/);
  assert.equal(act(pv(w), 'preset-apply').textContent, 'Apply 1 change to sample', 'guard alone: cap is 2 already');
});

// Bug this guards: a project that changed a rule since its preset showed nothing, the row did not say what the preset
// has, Put back sent the whole preset (or another one), or a newer version of the preset went unsaid; or (review) a
// newer version's other value showed as a rule this project changed, and Put back wrote the newer version's value.
test('Presets: a rule changed since the preset is marked on its row, and Put back sends that rule alone', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  // Version 2 has pushbatch on, which this project, applied at version 1, does not have: no change of the project.
  const d = data({ preset: { id: 'solo', version: 1, at: iso(T0), set: SOLO.set, was: null }, solo: { ...SOLO, version: 2, set: { ...SOLO.set, rules: { ...SOLO.set.rules, pushbatch: true } } } });
  Object.assign(d.panels.rules.data.control, { cap: 3, pushCheck: true, rules: { ...d.panels.rules.data.control.rules, teststep: 'solo', pushbatch: false } });
  deliver(w, d);
  const bar = rulesP(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /In force: Solo/);
  assert.match(bar.textContent, /1 rule changed since/);
  assert.match(bar.textContent, /version 2 is ready/);
  const cap = ruled(w).querySelector('[data-rule="cap"]');
  assert.match(cap.textContent, /Solo has 1/);
  assert.match(ruled(w).querySelector('[data-rule="teststep"]').textContent, /Cards at once is above 1, so two cards can overlap/, 'the Test step row says why it runs');
  assert.equal(ruled(w).querySelector('[data-rule="pushbatch"] .chip-warn'), null, "version 2's Push after a combined test run is no change of this project");
  assert.deepEqual(await sent(w, () => act(cap, 'preset-putback-cap').click()), [{ action: 'preset', args: ['putback', 'cap'], repo: 'sample' }],
    'Put back of the applied values, never an apply of the newer version');
});

// Bug this guards (review): a seat the preset set read back from the record as {model, effort, cli} (ctlread merges
// the defaults first), while the preset holds {cli, model, effort}; the JSON text differs, so the bar said the builder
// changed since, its row offered Put back, and Preview listed the equal seat as a change.
test('Presets: a seat equal to the preset in another key order is no change', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const seat = { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' };
  const p = { ...SOLO, set: { cap: 2, model: seat } };
  const d = data({ preset: { id: 'solo', version: 1, at: iso(T0), set: p.set, was: null }, solo: p });
  d.panels.rules.data.control.model = { model: 'gpt-6.1-sol', effort: 'high', cli: 'codex' };
  deliver(w, d);
  const bar = rulesP(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /as the preset/, `bar for record seat ${JSON.stringify(d.panels.rules.data.control.model)} and preset seat ${JSON.stringify(seat)}`);
  assert.equal(ruled(w).querySelector('[data-act^="preset-putback-"]'), null, 'no Put back for an equal seat');
  assert.deepEqual(Array.from(pv(w).querySelectorAll('.rules-stat .rules-big'), (x) => x.textContent).slice(0, 2), ['0', '2'], 'Preview: no change, cap and the builder already the same');
});

// Bug this guards (review): the editor could not set a value the Rules tab sets: Cards at once 3 (fixed choices in
// place of the stepper) or a combined run at a UTC time of day.
test('Presets: the editor steps Cards at once and takes a combined run at a UTC time', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  act(panel(w, 'rules-presets'), 'preset-new').click();
  const ed = () => panel(w, 'rules-preset-edit');
  act(ed(), 'Cards at once-up').click();
  act(ed(), 'Cards at once-down').click();
  act(ed(), 'Cards at once-down').click();
  const t = act(ed(), 'preset-set-pushbatchwhen-at');
  t.value = '02:30'; t.dispatchEvent(new w.Event('change'));
  act(ed(), 'preset-name').value = 'Night';
  act(ed(), 'preset-name').dispatchEvent(new w.Event('input'));
  const out = await sent(w, () => act(ed(), 'preset-save').click());
  assert.deepEqual(JSON.parse(out[0].args[out[0].args.indexOf('--set') + 1]), { cap: 5, rules: { pushbatchwhen: '02:30' } }, 'cap stepped 6 to 7, then down to 5; the run at 02:30');
});

// Bug this guards (review): Save the changes took this project's value of every rule of the preset, so a rule set in
// a newer version (cap 4) went back to the value applied (cap 2), though the project changed only Push on landing.
// Also (review): a seat reset to Default since (reviewer null) was left out, so the new version kept the old reviewer.
test('Presets: Save the changes keeps the newest version and adds only the rules this project changed', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const rv = { cli: 'codex', model: 'gpt-6-astra', effort: 'high' };
  const d = data({ preset: { id: 'night-shift', version: 1, at: iso(T0), set: { cap: 2, reviewer: rv, rules: { push: false } }, was: null } });
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, version: 2, set: { cap: 4, reviewer: rv, rules: { push: false } } };
  d.panels.rules.data.control.rules.push = true;
  d.panels.rules.data.control.reviewer = null;
  deliver(w, d);
  const out = await sent(w, () => act(rulesP(w).querySelector('.pre-bar'), 'preset-save-changes').click());
  assert.deepEqual(out[0].args.slice(0, 4), ['save', 'Night shift', '--id', 'night-shift']);
  assert.deepEqual(JSON.parse(out[0].args[5]), { cap: 4, reviewer: null, rules: { push: true } },
    "version 2's cap 4 with this project's push on and its reviewer reset to Default");
});

// Bug this guards (review): the editor's seat was a CLI list of every program, the one that cannot run that seat too,
// and a model and effort typed in, where the Rules row offers the build machine's own models and efforts. Also: Save
// stayed off after a blank name was mended, until another redraw.
test('Presets: the editor offers the seat the CLIs, models and efforts of the build machine, and Save follows the name', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data();
  d.panels.rules.data.modelSettings.builder.clis.antigravity = { models: ['agy-1'], efforts: [] };
  deliver(w, d);
  act(panel(w, 'rules-presets'), 'preset-new').click();
  const ed = () => panel(w, 'rules-preset-edit'), opts = (act1) => Array.from(act(ed(), act1).options, (o) => o.value);
  assert.deepEqual(opts('preset-seat-model-cli'), ['', 'claude', 'codex', 'opencode', 'antigravity'], 'the builder: every CLI installed for it');
  assert.deepEqual(opts('preset-seat-reviewer-cli'), ['', 'claude', 'codex', 'opencode'], 'the reviewer: the CLIs its own clis list, not the builder\'s');
  const pick = (a, v) => { act(ed(), a).value = v; act(ed(), a).dispatchEvent(new w.Event('change')); };
  pick('preset-seat-reviewer-cli', 'codex');
  assert.deepEqual(opts('preset-seat-reviewer-model'), ['', 'gpt-6.1-sol', 'gpt-6-astra', 'gpt-6.1-terra', '*other'], "Codex's own models, then Other…");
  assert.deepEqual(opts('preset-seat-reviewer-effort'), ['', 'minimal', 'low', 'medium', 'high', 'xhigh'], 'the efforts Codex takes');
  pick('preset-seat-reviewer-model', 'gpt-6-astra');
  pick('preset-seat-reviewer-effort', 'high');
  const name = (v) => { act(ed(), 'preset-name').value = v; act(ed(), 'preset-name').dispatchEvent(new w.Event('input')); };
  name('');
  const cb = act(ed(), 'preset-in-cap');
  cb.checked = true; cb.dispatchEvent(new w.Event('change'));
  assert.equal(act(ed(), 'preset-save').disabled, true, 'drawn again with no name: Save is off');
  name('Review');
  assert.equal(act(ed(), 'preset-save').disabled, false, 'a name typed in turns Save on with no redraw');
  const out = await sent(w, () => act(ed(), 'preset-save').click());
  assert.deepEqual(JSON.parse(out[0].args[out[0].args.indexOf('--set') + 1]).reviewer, { cli: 'codex', model: 'gpt-6-astra', effort: 'high' });
});

// Bug this guards: the rule Test step had no row, or its choice sent a word the engine does not take.
test('Rules: Test step is in Capacity, and Off with 1 card sends teststep=solo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  assert.ok(ruled(w).querySelector('[data-set="capacity"] [data-rule="teststep"]'));
  assert.equal(act(ruled(w), 'teststep-on').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(await sent(w, () => act(ruled(w), 'teststep-solo').click()), [{ action: 'rules', args: ['teststep=solo'], repo: 'sample' }]);
});

// Bug this guards: Duplicate of a built-in saved over it, a rule cleared of In preset was saved in the set anyway,
// or the copy did not name its source.
test('Presets: Duplicate opens the editor, and Save sends the rules in the preset as a new one', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  act(panel(w, 'rules-presets'), 'preset-duplicate-solo').click();
  const ed = panel(w, 'rules-preset-edit');
  assert.equal(ed.querySelector('.panel-title').textContent, 'New preset: Solo');
  const cb = act(ed, 'preset-in-cap');
  cb.checked = false; cb.dispatchEvent(new w.Event('change'));
  act(ed, 'preset-set-teststep-On').click();
  // F2 of the #1883 follow-up: "The file" was a raw JSON block (pre). Now the JSON is reachable only through Copy, and it
  // is the file at the press: a name typed since the last draw is in it.
  assert.equal(ed.querySelector('pre'), null, 'no raw JSON block in Edit preset');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const name = act(ed, 'preset-name');
  name.value = 'Solo copy'; name.dispatchEvent(new w.Event('input'));
  Array.from(ed.querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(copied.map((t) => JSON.parse(t)), [{ conveyorPreset: 1, id: '(made from the name)', name: 'Solo copy', from: 'solo', version: 1,
    set: { pushCheck: true, rules: { teststep: 'on', teststeponly: false, pushbatch: false } } }], `Copy the file gives the preset file: ${copied.join(' | ')}`);
  name.value = 'Solo'; name.dispatchEvent(new w.Event('input'));
  const out = await sent(w, () => act(ed, 'preset-save').click());
  assert.equal(out.length, 1);
  const a = out[0].args;
  assert.deepEqual([out[0].action, out[0].repo, ...a.slice(0, 7)], ['preset', 'sample', 'save', 'Solo', '--what', 'One card at a time.', '--from', 'solo', '--set'], 'a new preset (no --id), from Solo');
  assert.equal(a.length, 8);
  assert.deepEqual(JSON.parse(a[7]), { pushCheck: true, rules: { teststep: 'on', teststeponly: false, pushbatch: false } }, 'the set has no cap and the Test step On');
});

// Bug this guards (E1 of the #1883 follow-up): on another tab the setup overlay gives the Rules parts its ctx, which they
// keep until the next snapshot; that ctx had no copyActs, so Duplicate on Rules before a new snapshot drew no editor.
test('Presets: Duplicate after a switch from Tests to Rules, with no new snapshot, opens the editor with Copy the file', async () => {
  const w = boot({ query: '?tab=tests&project=sample' });
  deliver(w, data());
  w.document.getElementById('tab-rules').click();
  act(panel(w, 'rules-presets'), 'preset-duplicate-solo').click();
  const ed = panel(w, 'rules-preset-edit');
  assert.equal(ed.querySelector('.panel-title').textContent, 'New preset: Solo', 'Duplicate on Rules, from Tests, opens the editor');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const copy = Array.from(ed.querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file');
  assert.ok(copy, `Duplicate on Rules, from Tests: Copy the file shows: ${ed.textContent.slice(0, 200)}`);
  copy.click();
  await settle();
  assert.equal(copied.length, 1);
  assert.equal(JSON.parse(copied[0]).name, 'Solo');
});

// Bug this guards: a preset of yours could be deleted on one click, or the projects that use a preset were not shown.
test('Presets: Delete of your preset asks first; Presets on this machine shows each project and its state', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  const rows = Array.from(panel(w, 'rules-preset-projects').querySelectorAll('tbody tr[data-repo]'), (tr) => [tr.dataset.repo, tr.children[1].textContent, tr.children[2].textContent]);
  assert.deepEqual(rows, [['sample', 'no preset', 'own rules'], ['other-app', 'Night shift', '1 rule changed']]);
  act(panel(w, 'rules-presets'), 'preset-edit-night-shift').click();
  const ed = panel(w, 'rules-preset-edit');
  assert.match(ed.textContent, /used by other-app/);
  assert.deepEqual(await sent(w, () => act(ed, 'preset-delete').click()), [], 'the first click only asks');
  assert.deepEqual(await sent(w, () => act(ed, 'preset-delete').click()), [{ action: 'preset', args: ['delete', 'night-shift'], repo: 'sample' }]);
});

// Bug this guards (review): Change preset on another project's row only added that project to Also apply to and left
// the preview on the project on screen, so Apply wrote that project and then the project on screen too, though the
// row named the other one alone. The row's press puts its project on screen: the preview and Apply are its own.
test("Presets: Change preset on another project's row previews and applies to that project alone", async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data();
  d.panels.rules.data.others['other-app'].control.cap = 4; // as Night shift: the row offers Change preset
  deliver(w, d);
  act(panel(w, 'rules-preset-projects'), 'preset-change-other-app').click();
  await settle();
  act(panel(w, 'rules-presets'), 'preset-preview-solo').click();
  assert.match(act(pv(w), 'preset-apply').textContent, /to other-app$/, 'the preview after the press on the other-app row targets other-app');
  w.reply = wrote;
  assert.deepEqual((await sent(w, () => act(pv(w), 'preset-apply').click())).map((b) => b.repo), ['other-app'],
    'Apply after Change preset on the other-app row (sample on screen before) writes other-app alone, not sample');
});
