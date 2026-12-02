// SPDX-License-Identifier: Apache-2.0
// The Rules tab's presets (parts/rules-presets.js) and the rule Test step (parts/rules-suite.js): the preset picked in
// the Presets panel with Also apply to, the marks on the rows a project changed since its preset, and the editor; each
// change is one `preset` action of POST control. The list and the line Preset in use: dashboard-view.presets-b.test.mjs.
// Shared setup: dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { boot, deliver, next, settle,full, act, rulesP, ruled, panel, clone, iso, T0, CONTROL, pickProject, rulesByPart } from './dashboard-view.helpers.mjs';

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
// The Presets panel, and the preset picked in it (the right side).
const pp = (w) => panel(w, 'rules-presets');
const pick = (w, id) => act(pp(w), `preset-pick-${id}`).click();
const tick = (w, a, on) => { const b = act(pp(w), a); b.checked = on; b.dispatchEvent(new w.Event('change')); };
// The host's answer to an apply: the record it wrote, with the time of the apply (preset.at), which its Undo names.
const AT = '2026-11-28T19:19:01Z';
const wrote = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'solo', version: 1, at: AT, set: SOLO.set, was: {} } })) };

// Bug this guards: the preset picked did not show each rule the preset changes with its value now and after, a
// skipped row was applied anyway, Apply wrote more than one action for the project or had no Undo, or Also apply to
// did not give the other project its own write. Also (review): the Solo note promised a test before a push with that
// row cleared, and said no card runs a Test step, though a main-red fix card keeps its own; and Undo sent a bare
// `preset undo`, which undid an apply made since from a shell in place of this one.
test('Presets: the preset picked lists the changes, a cleared box is skipped, and Apply sends one apply a project with Undo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  pick(w, 'solo');
  const det = () => pp(w).querySelector('.pre-detail');
  assert.equal(det().querySelector('.pre-title').textContent, 'Solo');
  const rows = Array.from(det().querySelectorAll('tbody tr[data-rule]'), (tr) => [tr.dataset.rule, tr.querySelector('.pre-now').textContent, tr.querySelector('.pre-after').textContent]);
  // Bug (#2536): Skip Test step at 1 card at once showed On for teststep=on, the step that is not skipped.
  assert.deepEqual(rows, [['cap', '2', '1'], ['teststep', 'Off', 'On'], ['pushCheck', "Pack's setting", 'On'], ['pushbatch', 'On', 'Off']]);
  // Bug (#2535): Presets named its groups apart from the Rules tab's (Capacity and tests, Picking): each change is under
  // the Rules tab's group and the heading of its part.
  assert.deepEqual(Array.from(det().querySelectorAll('tbody tr.pre-group'), (tr) => [tr.textContent, tr.classList.contains('pre-part')]),
    [['Belt & lanes', false], ['Belt concurrency', true], ['Testing & checks', false], ['Card checks', true], ['Landing & push', false], ['Pre-push verification', true]]);
  assert.match(det().textContent, new RegExp(`1 rule of the preset already has its value\\. ${41 - 5} rules not in the preset stay as they are\\.`), 'same, and not in it');
  const would = () => det().querySelector('.rules-would').textContent;
  assert.match(would(), /the fix card of a red main keeps its own.*linked test files run on main before a push/);
  tick(w, 'preset-row-pushCheck', false);
  assert.doesNotMatch(would(), /before a push/, 'Test before a push cleared: no test before a push is promised');
  tick(w, 'preset-row-pushCheck', true);
  tick(w, 'preset-row-pushbatch', false);
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 3 changes to sample');
  assert.match(act(pp(w), 'preset-also').closest('label').textContent, /^Also apply to other-app$/);
  tick(w, 'preset-also', true);
  const ARGS = ['apply', 'solo', '--version', '1', '--skip', 'pushbatch'];
  w.reply = wrote;
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-apply').click()), [
    { action: 'preset', args: ARGS, repo: 'other-app' }, { action: 'preset', args: ARGS, repo: 'sample' }], 'each at the version picked');
  const note = pp(w).querySelector('.rules-note');
  assert.ok(note.closest('.pre-listbox'), 'the line that says what was sent is above the list');
  assert.deepEqual(await sent(w, () => act(note, 'undo').click()), [{ action: 'preset', args: ['undo', '--at', AT], repo: 'sample' }],
    "Undo puts this project's rules back in one action, of this apply alone (its time)");
});

// Bug this guards (review): a row cleared on one project's view stays cleared on the next project's, but Apply and
// Copy the command sent only the skips of rules that change in the project shown: Cards at once cleared on other-app
// (cap 6), then shown on sample (cap 1, the same as Solo's), was applied to other-app.
test('Presets: a row cleared on another project is skipped by Apply and the command for every project', async () => {
  const w = boot({ query: '?tab=rules&project=other-app' });
  deliver(w, data({ cap: 1 }));
  pick(w, 'solo');
  tick(w, 'preset-row-cap', false);
  pickProject(w, 'sample');
  assert.equal(pp(w).querySelector('tbody tr[data-rule="cap"]'), null, 'sample is at cap 1 already: no Cards at once row');
  tick(w, 'preset-also', true);
  act(pp(w), 'preset-copy').click();
  assert.equal(pp(w).querySelector('.rules-note').textContent, 'The command: conveyor.sh preset apply solo --version 1 --skip cap', 'the command skips Cards at once');
  w.reply = wrote;
  const ARGS = ['apply', 'solo', '--version', '1', '--skip', 'cap'];
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-apply').click()), [
    { action: 'preset', args: ARGS, repo: 'other-app' }, { action: 'preset', args: ARGS, repo: 'sample' }], 'other-app gets no Cards at once change');
});

// Bug this guards (review): a project picked while the other projects' writes were out took this project's write,
// and the Board kept one last change for all projects, so the other project's apply had no Undo once this one's
// write came. Each project keeps its own last change, with its own Undo.
test('Presets: Also apply to writes the project of the press, and each project keeps its own Undo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  pick(w, 'solo');
  tick(w, 'preset-also', true);
  let release;
  w.reply = new Promise((res) => { release = () => res(wrote); });
  act(pp(w), 'preset-apply').click();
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

// Bug this guards (review): the view offered a change the host refuses with the project's own rules (Low spend's
// teststeponly on over teststep solo), and its Apply was then refused whole. The row is marked kept, unticked, and
// left out of Apply's count.
test('Presets: a change the host refuses with the project\'s rules is marked kept', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data({ solo: { ...SOLO, set: { cap: 2, guard: 80, rules: { teststeponly: true } } } });
  d.panels.rules.data.control.rules.teststep = 'solo';
  deliver(w, d);
  pick(w, 'solo');
  const row = pp(w).querySelector('tr[data-rule="teststeponly"]');
  assert.equal(row.dataset.skip, 'true');
  assert.match(row.textContent, /kept: refused, teststep=solo with teststeponly=on is refused/);
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 1 change to sample', 'guard alone: cap is 2 already');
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
  const bar = pp(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /Preset in useSolo/);
  assert.match(bar.textContent, /1 rule changed since it was applied/);
  assert.match(bar.textContent, /version 2 is ready/);
  const cap = ruled(w).querySelector('[data-rule="cap"]');
  assert.match(cap.textContent, /Solo has 1/);
  assert.match(ruled(w).querySelector('[data-rule="teststep"]').textContent, /Cards at once is above 1, so two cards can overlap/, 'the Test step row says why it runs');
  assert.equal(ruled(w).querySelector('[data-rule="pushbatch"] .chip-warn'), null, "version 2's Push after a combined test run is no change of this project");
  assert.deepEqual(await sent(w, () => act(cap, 'preset-putback-cap').click()), [{ action: 'preset', args: ['putback', 'cap'], repo: 'sample' }],
    'Put back of the applied values, never an apply of the newer version');
});

// Bug this guards (review): a seat the preset set read back from the record as {model, effort, cli} (ctlread merges
// the defaults first), while the preset holds {cli, model, effort}; the JSON text differs, so the line said the builder
// changed since, its row offered Put back, and the preset picked listed the equal seat as a change.
test('Presets: a seat equal to the preset in another key order is no change', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const seat = { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' };
  const p = { ...SOLO, set: { cap: 2, model: seat } };
  const d = data({ preset: { id: 'solo', version: 1, at: iso(T0), set: p.set, was: null }, solo: p });
  d.panels.rules.data.control.model = { model: 'gpt-6.1-sol', effort: 'high', cli: 'codex' };
  deliver(w, d);
  const bar = pp(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /sample has this preset's rules\./, `line for record seat ${JSON.stringify(d.panels.rules.data.control.model)} and preset seat ${JSON.stringify(seat)}`);
  assert.equal(ruled(w).querySelector('[data-act^="preset-putback-"]'), null, 'no Put back for an equal seat');
  pick(w, 'solo');
  assert.equal(pp(w).querySelector('.pre-detail tbody tr[data-rule]'), null, 'no change row');
  assert.match(pp(w).querySelector('.pre-detail').textContent, /2 rules of the preset already have its value/, 'cap and the builder already the same');
});

// Bug this guards (review): the editor could not set a value the Rules tab sets: Cards at once 3 (fixed choices in
// place of the stepper) or a combined run at a UTC time of day.
test('Presets: the editor steps Cards at once and takes a combined run at a UTC time', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  act(pp(w), 'preset-new').click();
  const ed = () => pp(w).querySelector('.pre-detail');
  // Bug (#2535): the editor's groups were its own five, with no part headings: each is a group of the Rules tab, in its
  // order, each rule under the heading of its part (the Tests seat, with no Rules row, under its group's first part).
  // Bug (#2535 review): the check read the headings only, so a rule drawn under another part's heading passed; it reads
  // the rules under each heading.
  assert.deepEqual(Array.from(ed().querySelectorAll('.rules-group[data-set]'), (g) => [g.dataset.set, g.querySelector('h5').textContent, rulesByPart(g, 'h6')]), [
    ['queue', 'Queue & intake', [['Issue filtering', ['P0', 'P1', 'P2', 'P3', 'followups', 'depGuard']], ['Where new issues start', ['start']], ['Large issue splitting', ['split']]]],
    ['models', 'Models & AI', [['Card seats', ['model', 'tests', 'reviewer', 'judge', 'judgeOn', 'judgeRare', 'judgeAlways']], ['Automatic model routing', ['pick']]]],
    ['belt', 'Belt & lanes', [['Belt concurrency', ['cap']]]],
    ['testing', 'Testing & checks', [['Card checks', ['lint', 'testskip', 'teststep', 'teststeponly', 'failfast']], ['Release test suite', ['suiteMode', 'suiteAtOnce']]]],
    ['landing', 'Landing & push', [['Approvals & publishing', ['visible', 'push', 'landAs', 'prMerge']], ['Pre-push verification', ['pushCheck', 'pushbatch', 'pushbatchwhen', 'pushbatchtests']]]],
    ['spend', 'Spend & limits', [['Usage guardrails', ['guard']], ['Dollar budgets', ['cardusd', 'issueusd']]]],
    ['automation', 'Automation & Foreman', [['Skip GitHub issues for', ['testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues']], ['Self-heals & maintenance', ['healsdays']]]]]);
  // Bug (#2536 follow-up): each row showed its rule key (`pick` under Auto-pick models by card group) in place of what
  // the rule does; a row from the Rules tab's ROWCOPY and a row with its own words both show the description, no key.
  const key = (k) => ed().querySelector(`.rules-row[data-rule="${k}"] .rules-key`);
  for (const [k, title, what] of [['pick', 'Auto-pick models by card group', /Let the Judge choose Builder, Reviewer and Judge models/],
    ['cap', 'Cards at once', /The most cards on the belt at one time/]]) {
    assert.equal(key(k).querySelector('.board-label').textContent, title, `the ${k} row's title`);
    assert.match(key(k).querySelector('.rules-what').textContent, what, `the ${k} row says what it does: ${key(k).textContent}`);
    assert.equal(key(k).querySelector('code'), null, `the ${k} row shows no rule key: ${key(k).innerHTML.slice(0, 200)}`);
  }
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

// Bug this guards (review): the editor's seat was a CLI list of every program, the one that cannot run that seat too,
// and a model and effort typed in, where the Rules row offers the build machine's own models and efforts. Also: Save
// stayed off after a blank name was mended, until another redraw.
test('Presets: the editor offers the seat the CLIs, models and efforts of the build machine, and Save follows the name', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data();
  d.panels.rules.data.modelSettings.builder.clis.antigravity = { models: ['agy-1'], efforts: [] };
  deliver(w, d);
  act(pp(w), 'preset-new').click();
  const ed = () => pp(w).querySelector('.pre-detail'), opts = (act1) => Array.from(act(ed(), act1).options, (o) => o.value);
  assert.deepEqual(opts('preset-seat-model-cli'), ['', 'claude', 'codex', 'opencode', 'antigravity'], 'the builder: every CLI installed for it');
  assert.deepEqual(opts('preset-seat-reviewer-cli'), ['', 'claude', 'codex', 'opencode'], 'the reviewer: the CLIs its own clis list, not the builder\'s');
  const choose = (a, v) => { act(ed(), a).value = v; act(ed(), a).dispatchEvent(new w.Event('change')); };
  choose('preset-seat-reviewer-cli', 'codex');
  assert.deepEqual(opts('preset-seat-reviewer-model'), ['', 'gpt-6.1-sol', 'gpt-6-astra', 'gpt-6.1-terra', '*other'], "Codex's own models, then Other…");
  assert.deepEqual(opts('preset-seat-reviewer-effort'), ['', 'minimal', 'low', 'medium', 'high', 'xhigh'], 'the efforts Codex takes');
  choose('preset-seat-reviewer-model', 'gpt-6-astra');
  choose('preset-seat-reviewer-effort', 'high');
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

// Bug this guards: the rule teststep had no row, or its choice sent a word the engine does not take. Also (#2536): the
// row's name says Skip, so teststep=on, the step that runs, must show Off, and On must be the choice that skips it.
test('Rules: Skip Test step at 1 card at once is in Testing & checks, Off for teststep=on, and On sends teststep=solo', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  const row = ruled(w).querySelector('[data-set="testing"] [data-rule="teststep"]');
  assert.equal(row.querySelector('.board-label').textContent, 'Skip Test step at 1 card at once');
  assert.equal(act(ruled(w), 'teststep-on').getAttribute('aria-pressed'), 'true');
  assert.equal(act(ruled(w), 'teststep-on').textContent, 'Off', 'teststep=on shows Off');
  assert.equal(act(ruled(w), 'teststep-solo').textContent, 'On', 'teststep=solo shows On');
  assert.deepEqual(await sent(w, () => act(ruled(w), 'teststep-solo').click()), [{ action: 'rules', args: ['teststep=solo'], repo: 'sample' }]);
});

// Bug this guards: Duplicate of a built-in saved over it, a rule cleared of In preset was saved in the set anyway,
// or the copy did not name its source.
test('Presets: Duplicate to edit opens the editor, and Save sends the rules in the preset as a new one', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  pick(w, 'solo');
  act(pp(w), 'preset-duplicate-solo').click();
  const ed = pp(w).querySelector('.pre-detail');
  assert.equal(ed.querySelector('.pre-title').textContent, 'New preset: Solo');
  const cb = act(ed, 'preset-in-cap');
  cb.checked = false; cb.dispatchEvent(new w.Event('change'));
  // Bug (#2536 review): relabeling the Test step choices moved the data-act words to other values. Each data-act keeps the
  // value it chose before (teststep-On: on, teststep-Off with 1 card: solo, testskip-On: true, testskip-Off: false), under
  // the new words (Skip Test step at 1 card at once: On is solo; Run the Test step: Off is testskip true).
  const words = (a) => [act(ed, a).textContent, act(ed, a).getAttribute('aria-pressed')];
  assert.deepEqual(words('preset-set-teststep-Off with 1 card'), ['On', 'true'], 'Solo keeps teststep=solo, under the data-act it had');
  assert.deepEqual(words('preset-set-teststep-On'), ['Off', 'false']);
  assert.deepEqual(['preset-set-testskip-On', 'preset-set-testskip-Off'].map((a) => act(ed, a).textContent), ['Off', 'On']);
  act(ed, 'preset-set-teststep-On').click();
  assert.equal(act(ed, 'preset-set-testskip-On').getAttribute('aria-label'), 'Run the Test step: Off');
  act(ed, 'preset-set-testskip-On').click();
  // F2 of the #1883 follow-up: "The file" was a raw JSON block (pre). Now the JSON is reachable only through Copy, and it
  // is the file at the press: a name typed since the last draw is in it.
  assert.equal(pp(w).querySelector('pre'), null, 'no raw JSON block in the Presets panel');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const name = act(ed, 'preset-name');
  name.value = 'Solo copy'; name.dispatchEvent(new w.Event('input'));
  Array.from(ed.querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(copied.map((t) => JSON.parse(t)), [{ conveyorPreset: 1, id: '(made from the name)', name: 'Solo copy', from: 'solo', version: 1,
    set: { pushCheck: true, rules: { teststep: 'on', teststeponly: false, testskip: true, pushbatch: false } } }], `Copy the file gives the preset file: ${copied.join(' | ')}`);
  name.value = 'Solo'; name.dispatchEvent(new w.Event('input'));
  const out = await sent(w, () => act(ed, 'preset-save').click());
  assert.equal(out.length, 1);
  const a = out[0].args;
  assert.deepEqual([out[0].action, out[0].repo, ...a.slice(0, 7)], ['preset', 'sample', 'save', 'Solo', '--what', 'One card at a time.', '--from', 'solo', '--set'], 'a new preset (no --id), from Solo');
  assert.equal(a.length, 8);
  assert.deepEqual(JSON.parse(a[7]), { pushCheck: true, rules: { teststep: 'on', teststeponly: false, testskip: true, pushbatch: false } }, 'the set has no cap, teststep on and testskip true');
});

// Bug this guards (E1 of the #1883 follow-up): on another tab the setup overlay gives the Rules parts its ctx, which they
// keep until the next snapshot; that ctx had no copyActs, so Duplicate on Rules before a new snapshot drew no editor.
test('Presets: Duplicate to edit after a switch from Tests to Rules, with no new snapshot, opens the editor with Copy the file', async () => {
  const w = boot({ query: '?tab=tests&project=sample' });
  deliver(w, data());
  w.document.getElementById('tab-rules').click();
  pick(w, 'solo');
  act(pp(w), 'preset-duplicate-solo').click();
  const ed = pp(w).querySelector('.pre-detail');
  assert.equal(ed.querySelector('.pre-title').textContent, 'New preset: Solo', 'Duplicate on Rules, from Tests, opens the editor');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const copy = Array.from(ed.querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file');
  assert.ok(copy, `Duplicate on Rules, from Tests: Copy the file shows: ${ed.textContent.slice(0, 200)}`);
  copy.click();
  await settle();
  assert.equal(copied.length, 1);
  assert.equal(JSON.parse(copied[0]).name, 'Solo');
});

// Bug this guards (#2046): the editor of a saved preset did not say how many rules were changed, its Save did not
// name the version it stores (or sent no --id, so a new preset in place of version 4), Discard changes sent a save, the
// line of its source, version and users was missing, or a built-in's editor offered a new version of the built-in.
// The host's side, version 3 kept beside version 4 in presets.json: t_presetversions (conveyor/tests/preset.test.sh).
test('Presets: Edit preset counts the rules changed, saves version 4 of version 3, and Discard changes saves nothing', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data();
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, from: 'solo' };
  deliver(w, d);
  const ed = () => pp(w).querySelector('.pre-detail'), edit = () => { pick(w, 'night-shift'); act(pp(w), 'preset-edit-night-shift').click(); };
  const count = () => ed().querySelector('.pre-changed').textContent;
  edit();
  assert.equal(ed().querySelector('.pre-title').textContent, 'Edit preset: Night shift');
  assert.equal(ed().querySelector('.pre-source').textContent, 'copy of Solo · version 3 · used by other-app');
  assert.equal(count(), 'No rules changed');
  act(ed(), 'Cards at once-up').click();
  assert.equal(count(), '1 rule changed', 'Cards at once 4 to 5');
  tick(w, 'preset-in-start', false);
  assert.equal(count(), '2 rules changed', 'and Your issues start in taken out of the preset');
  assert.equal(act(ed(), 'preset-save').textContent, 'Save as version 4');
  assert.deepEqual(await sent(w, () => act(ed(), 'preset-save').click()), [{ action: 'preset', repo: 'sample',
    args: ['save', 'Night shift', '--what', 'At night.', '--from', 'solo', '--set', '{"cap":5}', '--id', 'night-shift', '--version', '3'] }],
    // Bug --version 3 catches: with --id alone, a second tab still on version 3 saved after version 4 was stored as version 5.
    'a new version of night-shift, not a new preset, of the version 3 opened');
  edit();
  act(ed(), 'Cards at once-up').click();
  assert.deepEqual(await sent(w, () => act(ed(), 'preset-discard').click()), [], 'Discard changes sends nothing');
  assert.equal(pp(w).querySelector('.pre-changed'), null, 'the editor is closed');
  edit();
  assert.match(ed().querySelector('.pre-source').textContent, /version 3/, 'opened again, still version 3');
  assert.equal(count(), 'No rules changed', 'the change discarded is gone');
  act(ed(), 'preset-discard').click();
  pick(w, 'solo');
  act(pp(w), 'preset-duplicate-solo').click();
  assert.deepEqual([ed().querySelector('.pre-title').textContent, ed().querySelector('.pre-source').textContent, act(ed(), 'preset-save').textContent, ed().querySelector('.pre-changed')],
    ['New preset: Solo', 'not saved yet · copy of Solo', 'Save', null], 'a built-in opens as a new copy, with no version of its own to save');
});

// Bug this guards (the review's case): a preset saved by `conveyor.sh preset save` with lanes, accounts, the fix seats,
// the suite machine and rules.dayusd (a rule of another tab), edited on the Board with only its name changed, was saved
// or copied as a file with none of them: the editor kept only the rules it has a row for.
test('Presets: Edit preset keeps the settings it has no row for (lanes, accounts, fix seats, suite machine, dayusd) in its save and its file', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data();
  const set = { cap: 4, lanes: [['issue'], ['test']], laneLend: true, account: 'first', reviewAccount: 'second', fix: { cli: 'codex', model: 'gpt-6-astra', effort: 'high' },
    testFix: { model: 'gpt-6.1-sol' }, suiteMachine: { kind: 'ssh', host: 'suite.example.com' }, rules: { dayusd: 30, pushbatch: false } };
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, set };
  deliver(w, d);
  const ed = () => pp(w).querySelector('.pre-detail');
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  assert.match(ed().querySelector('.pre-kept').textContent, /no row here: lanes, laneLend, account, reviewAccount, fix, testFix, suiteMachine, dayusd\./, 'the editor names the settings it keeps');
  act(ed(), 'preset-name').value = 'Late shift';
  act(ed(), 'preset-name').dispatchEvent(new w.Event('input'));
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  Array.from(ed().querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(JSON.parse(copied[0]).set, set, `Copy the file holds every setting of the preset unchanged: ${copied[0]}`);
  assert.doesNotMatch(ed().textContent, /holds no account/, 'the file text no longer says it holds no account');
  const out = await sent(w, () => act(ed(), 'preset-save').click());
  assert.deepEqual(JSON.parse(out[0].args[out[0].args.indexOf('--set') + 1]), set,
    `the save of the renamed preset holds every setting it has no row for: ${JSON.stringify(out[0].args)}`);
});

// Bug this guards (review): the preview offered Apply for an account the host file does not list and for a fix or
// testFix seat whose CLI is not installed, which the host keeps as they are, and it did not say which lanes with kinds
// Apply drops when the preset has fewer lanes than the record.
test('Presets: the preview marks unlisted accounts and fix seats of a missing CLI as kept, and names the lanes Apply drops', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = data(), r = d.panels.rules.data;
  r.accounts = ['first', 'second'];
  r.control.lanes = [['issue'], [], ['docs', 'test'], ['bug']];
  r.presets.presets[1] = { ...NIGHT, set: { cap: 4, lanes: [['issue']], account: 'ghost', reviewAccount: 'second',
    fix: { cli: 'antigravity', model: 'agy-1', effort: null }, testFix: { cli: 'codex', model: 'gpt-6-astra', effort: null } } };
  deliver(w, d);
  pick(w, 'night-shift');
  const row = (k) => pp(w).querySelector(`tr[data-rule="${k}"]`), box = (k) => act(pp(w), `preset-row-${k}`);
  for (const [k, why] of [['account', 'kept: the host file lists no such account'], ['fix', 'kept: the CLI is not installed']]) {
    assert.equal(row(k).dataset.skip, 'true', `${k} is kept`);
    assert.deepEqual([box(k).checked, box(k).disabled], [false, true], `${k}: its Apply box is unchecked and disabled`);
    assert.match(row(k).textContent, new RegExp(why), `${k} says why`);
  }
  for (const k of ['reviewAccount', 'testFix']) assert.deepEqual([box(k).checked, box(k).disabled], [true, false], `${k} (listed, installed) is applied`);
  assert.deepEqual(Array.from(row('lanes').querySelectorAll('.pre-after .chip'), (c) => c.textContent), ['removes Card 3: docs, test', 'removes Card 4: bug'],
    'each lane with kinds past the preset\'s one lane is named; the empty Card 2 is not');
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 4 changes to sample', 'cap, lanes, reviewAccount and testFix: the kept ones are not counted');
  // A snapshot that does not list the host's accounts keeps no account: the host decides.
  delete r.accounts;
  next(w, d);
  assert.deepEqual([box('account').checked, box('account').disabled], [true, false], 'with no account list the account is applied');
});

// Bug this guards: a preset of yours could be deleted on one click, or the editor did not say which projects use it.
test('Presets: Delete of your preset asks first, and the editor names the projects that use it', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  deliver(w, data());
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  const ed = pp(w).querySelector('.pre-detail');
  assert.match(ed.textContent, /used by other-app/);
  assert.deepEqual(await sent(w, () => act(ed, 'preset-delete').click()), [], 'the first click only asks');
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-delete').click()), [{ action: 'preset', args: ['delete', 'night-shift'], repo: 'sample' }]);
});
