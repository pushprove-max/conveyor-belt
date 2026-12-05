// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the presets at Rules › Presets (parts/rules-presets.js)
// and the rule Test step at Rules › Rules (parts/rules-suite.js): the preset picked in the Presets panel with Also
// apply to, the marks on the rows a project changed since its preset, and the editor; each change is one `preset`
// action of POST control. The list and the line Preset in use: dashboard-view.ct2-presets.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deliver, next, settle,full, act, rulesP, ruled, panel, clone, iso, T0, CONTROL, rulesByPart } from './dashboard-view.helpers.mjs';
import { v2, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › <view> (Presets by default), with <project> shown.
const page = (project, view = 'presets') => v2({ query: `?tab=rules&view=${view}&project=${project}` });
// The project <repo> shown, by the scope pill: v2 has no old Board's project select.
const pickProject = showAt;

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
  const w = page('sample');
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
  // 62 rules a preset can hold (#2553 added 18, #2873 the three review rules), 5 of them in Solo.
  assert.match(det().textContent, new RegExp(`1 rule of the preset already has its value\\. ${62 - 5} rules not in the preset stay as they are\\.`), 'same, and not in it');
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
  const w = page('other-app');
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
  const w = page('sample');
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
  shown(w, 'rules');  // the last change and its Undo, on the Rules panel at Rules › Rules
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
  const w = page('sample');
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
  const w = page('sample');
  // Version 2 has pushbatch on, which this project, applied at version 1, does not have: no change of the project.
  const d = data({ preset: { id: 'solo', version: 1, at: iso(T0), set: SOLO.set, was: null }, solo: { ...SOLO, version: 2, set: { ...SOLO.set, rules: { ...SOLO.set.rules, pushbatch: true } } } });
  Object.assign(d.panels.rules.data.control, { cap: 3, pushCheck: true, rules: { ...d.panels.rules.data.control.rules, teststep: 'solo', pushbatch: false } });
  deliver(w, d);
  const bar = pp(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /Preset in useSolo/);
  assert.match(bar.textContent, /1 rule changed since it was applied/);
  assert.match(bar.textContent, /version 2 is ready/);
  shown(w, 'rules');  // the rows' marks, on the Rules panel at Rules › Rules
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
  const w = page('sample');
  const seat = { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' };
  const p = { ...SOLO, set: { cap: 2, model: seat } };
  const d = data({ preset: { id: 'solo', version: 1, at: iso(T0), set: p.set, was: null }, solo: p });
  d.panels.rules.data.control.model = { model: 'gpt-6.1-sol', effort: 'high', cli: 'codex' };
  deliver(w, d);
  const bar = pp(w).querySelector('.pre-bar');
  assert.match(bar.textContent, /sample has this preset's rules\./, `line for record seat ${JSON.stringify(d.panels.rules.data.control.model)} and preset seat ${JSON.stringify(seat)}`);
  shown(w, 'rules');  // the rows' Put back, on the Rules panel at Rules › Rules
  assert.equal(ruled(w).querySelector('[data-act^="preset-putback-"]'), null, 'no Put back for an equal seat');
  shown(w, 'rules-presets');
  pick(w, 'solo');
  assert.equal(pp(w).querySelector('.pre-detail tbody tr[data-rule]'), null, 'no change row');
  assert.match(pp(w).querySelector('.pre-detail').textContent, /2 rules of the preset already have its value/, 'cap and the builder already the same');
});

// Bug this guards (review): the editor could not set a value the Rules tab sets: Cards at once 3 (fixed choices in
// place of the stepper) or a combined run at a UTC time of day.
test('Presets: the editor steps Cards at once and takes a combined run at a UTC time', async () => {
  const w = page('sample');
  deliver(w, data());
  act(pp(w), 'preset-new').click();
  const ed = () => pp(w).querySelector('.pre-detail');
  // Bug (#2535): the editor's groups were its own five, with no part headings: each is a group of the Rules tab, in its
  // order, each rule under the heading of its part (the Tests seat, with no Rules row, under its group's first part).
  // Bug (#2535 review): the check read the headings only, so a rule drawn under another part's heading passed; it reads
  // the rules under each heading. #2553: the 18 settings a preset holds since are each under their Rules tab row's part;
  // the fix seats and Blocked cards in a row, with no row, under their group's first part. The parts: the 16 cards (2789).
  assert.deepEqual(Array.from(ed().querySelectorAll('.rules-group[data-set]'), (g) => [g.dataset.set, g.querySelector('h5').textContent, rulesByPart(g, 'h6')]), [
    ['queue', 'Queue & intake', [['Issue filtering', ['P0', 'P1', 'P2', 'P3', 'followups', 'blockrun', 'never', 'depGuard', 'followupdepth']],
      ['Where new issues start', ['start', 'startCollaborator', 'flakyheld']], ['Large issue splitting', ['split']]]],
    ['models', 'Models & AI', [['Reviews', ['reviewsmax', 'reviewsmin', 'minorstop']], ['Card seats', ['model', 'tests', 'fix', 'testFix', 'reviewer', 'judge', 'judgeOn', 'judgeRare', 'judgeAlways']], ['Automatic model routing', ['pick']],
      ['Accounts & code search', ['account', 'reviewAccount', 'serena']]]],
    ['belt', 'Belt & lanes', [['Belt concurrency', ['cap', 'lanes', 'laneLend']]]],
    ['testing', 'Testing & checks', [['Card checks', ['lint', 'testskip', 'teststep', 'teststeponly', 'failfast']], ['Mutation testing', ['mutwhen', 'mutmin']],
      ['Release test suite', ['suiteMode', 'suiteAtOnce', 'suiteMachine']]]],
    ['landing', 'Landing & push', [['Approvals & publishing', ['visible', 'push', 'landAs', 'prMerge']], ['Pre-push verification', ['pushCheck', 'pushbatch', 'pushbatchwhen', 'pushbatchtests']]]],
    ['spend', 'Spend & limits', [['Usage & dollar guards', ['guard', 'cardusd', 'issueusd', 'dayusd']]]],
    ['automation', 'Automation & Foreman', [['Foreman acts without asking & Skip GitHub issues', ['testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues']],
      ['Self-heals & maintenance', ['healsdays', 'docsweeps', 'harmbatch']]]]]);
  // Bug (#2536 follow-up): each row showed its rule key (`pick` under Auto-pick models by card group) in place of what
  // the rule does; a row from the Rules tab's ROWCOPY and a row with its own words both show the description, no key.
  const key = (k) => ed().querySelector(`.rules-row[data-rule="${k}"] .rules-key`);
  for (const [k, title, what] of [['pick', 'Auto-pick models by card group', /Let the Judge choose Builder, Reviewer and Judge models/],
    ['cap', 'Cards at once', /The most cards on the belt at one time/]]) {
    assert.equal(key(k).querySelector('.board-label').textContent, title, `the ${k} row's title`);
    assert.match(key(k).querySelector('.rules-what').textContent, what, `the ${k} row says what it does: ${key(k).textContent}`);
    assert.equal(key(k).querySelector('code'), null, `the ${k} row shows no rule key: ${key(k).innerHTML.slice(0, 200)}`);
  }
  // A value control works once In preset is checked (F6 of the #2790 follow-up: a click no longer puts the rule in),
  // which starts Cards at once at the project's 2.
  tick(w, 'preset-in-cap', true); tick(w, 'preset-in-pushbatchwhen', true);
  act(ed(), 'Cards at once-up').click();
  act(ed(), 'Cards at once-up').click();
  act(ed(), 'Cards at once-down').click();
  const t = act(ed(), 'preset-set-pushbatchwhen-at');
  t.value = '02:30'; t.dispatchEvent(new w.Event('change'));
  act(ed(), 'preset-name').value = 'Night';
  act(ed(), 'preset-name').dispatchEvent(new w.Event('input'));
  const out = await sent(w, () => act(ed(), 'preset-save').click());
  assert.deepEqual(JSON.parse(out[0].args[out[0].args.indexOf('--set') + 1]), { cap: 3, rules: { pushbatchwhen: '02:30' } }, 'cap stepped 2 to 4, then down to 3; the run at 02:30');
});

// Bug this guards (review): the editor's seat was a CLI list of every program, the one that cannot run that seat too,
// and a model and effort typed in, where the Rules row offers the build machine's own models and efforts. Also: Save
// stayed off after a blank name was mended, until another redraw.
test('Presets: the editor offers the seat the CLIs, models and efforts of the build machine, and Save follows the name', async () => {
  const w = page('sample');
  const d = data();
  d.panels.rules.data.modelSettings.builder.clis.antigravity = { models: ['agy-1'], efforts: [] };
  deliver(w, d);
  act(pp(w), 'preset-new').click();
  const ed = () => pp(w).querySelector('.pre-detail'), opts = (act1) => Array.from(act(ed(), act1).options, (o) => o.value);
  assert.deepEqual(opts('preset-seat-model-cli'), ['', 'claude', 'codex', 'opencode', 'antigravity'], 'the builder: every CLI installed for it');
  assert.deepEqual(opts('preset-seat-reviewer-cli'), ['', 'claude', 'codex', 'opencode'], 'the reviewer: the CLIs its own clis list, not the builder\'s');
  const choose = (a, v) => { act(ed(), a).value = v; act(ed(), a).dispatchEvent(new w.Event('change')); };
  tick(w, 'preset-in-reviewer', true);  // F6 of the #2790 follow-up: the seat's menus are off until In preset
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
  const w = page('sample', 'rules');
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
  const w = page('sample');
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
  tick(w, 'preset-in-testskip', true);  // Solo holds no testskip: F6 of the #2790 follow-up, a click no longer puts it in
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
  // The file names what the preset is for too (bug: it had no `what`, so `preset import` of it lost the description).
  assert.deepEqual(copied.map((t) => JSON.parse(t)), [{ conveyorPreset: 1, id: '(made from the name)', name: 'Solo copy', what: 'One card at a time.', from: 'solo', version: 1,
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
  const w = v2({ query: '?tab=tests&view=explorer&project=sample' });
  deliver(w, data());
  shown(w, 'rules-presets');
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
  const w = page('sample');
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
// or copied as a file with none of them: the editor kept only the rules it had a row for. Each has a row now (#2553),
// so the case holds a suite machine the host takes (target and dir) and no longer looks for the line of kept settings.
test('Presets: Edit preset keeps the lanes, accounts, fix seats, suite machine and dayusd of a renamed preset in its save and its file', async () => {
  const w = page('sample');
  const d = data();
  const set = { cap: 4, lanes: [['issue'], ['test']], laneLend: true, account: 'first', reviewAccount: 'second', fix: { cli: 'codex', model: 'gpt-6-astra', effort: 'high' },
    testFix: { model: 'gpt-6.1-sol' }, suiteMachine: { kind: 'ssh', target: 'ci@suite.example.com', dir: '~/suite' }, rules: { dayusd: 30, pushbatch: false } };
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, set };
  deliver(w, d);
  const ed = () => pp(w).querySelector('.pre-detail');
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  act(ed(), 'preset-name').value = 'Late shift';
  act(ed(), 'preset-name').dispatchEvent(new w.Event('input'));
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  Array.from(ed().querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(JSON.parse(copied[0]).set, set, `Copy the file holds every setting of the preset unchanged: ${copied[0]}`);
  assert.doesNotMatch(ed().textContent, /holds no account/, 'the file text no longer says it holds no account');
  // The posts since the pick: the host's `preset diff` (the preset's suite machine is another), then the save.
  const out = (await sent(w, () => act(ed(), 'preset-save').click())).find((b) => b.args[0] === 'save');
  assert.deepEqual(JSON.parse(out.args[out.args.indexOf('--set') + 1]), set,
    `the save of the renamed preset holds every setting it had: ${JSON.stringify(out.args)}`);
});

// Bug this guards (review): the preview offered Apply for an account the host file does not list and for a fix or
// testFix seat whose CLI is not installed, which the host keeps as they are, and it did not say which lanes with kinds
// Apply drops when the preset has fewer lanes than the record.
test('Presets: the preview marks unlisted accounts and fix seats of a missing CLI as kept, and names the lanes Apply drops', async () => {
  const w = page('sample');
  const d = data(), r = d.panels.rules.data;
  r.accounts = ['first', 'second'];
  r.control.lanes = [['issue'], [], ['followup', 'test'], ['red']];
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
  // Bug (review F3): the kinds showed as their ids (followup, test), not the names the Rules tab gives them.
  assert.deepEqual(Array.from(row('lanes').querySelectorAll('.pre-after .chip'), (c) => c.textContent), ['removes Card 3: Review follow-ups, Test fixes', 'removes Card 4: Main-red fixes'],
    'each lane with kinds past the preset\'s one lane is named, its kinds by name; the empty Card 2 is not');
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 4 changes to sample', 'cap, lanes, reviewAccount and testFix: the kept ones are not counted');
  // A snapshot that does not list the host's accounts keeps no account: the host decides.
  delete r.accounts;
  next(w, d);
  assert.deepEqual([box('account').checked, box('account').disabled], [true, false], 'with no account list the account is applied');
});

// Bug this guards: a preset of yours could be deleted on one click, or the editor did not say which projects use it.
test('Presets: Delete of your preset asks first, and the editor names the projects that use it', async () => {
  const w = page('sample');
  deliver(w, data());
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  const ed = pp(w).querySelector('.pre-detail');
  assert.match(ed.textContent, /used by other-app/);
  assert.deepEqual(await sent(w, () => act(ed, 'preset-delete').click()), [], 'the first click only asks');
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-delete').click()), [{ action: 'preset', args: ['delete', 'night-shift'], repo: 'sample' }]);
});

// The 18 settings a preset holds since #2553 (lib/preset.sh's PRESETTOP and PRESETRULES), each at a value other than
// the record's below, and the Rules tab's row that sets each: [the row's rule, how the row names it: its own label
// (label), or the label of the one choice group in it whose choices' data-act starts with the given text]. fix,
// testFix and blockrun have no row on the Rules tab: their names are the docs', in the group of what they set.
const ALL18 = { id: 'all-18', name: 'All 18', from: null, version: 1, what: 'Every new setting.', builtin: true,
  set: { lanes: [['issue'], []], laneLend: true, suiteMachine: { kind: 'ssh', target: 'ci@example.com', dir: '~/suite' },
    fix: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' }, testFix: { cli: 'gemini', model: 'g-1', effort: null }, startCollaborator: 'queue',
    account: 'work', reviewAccount: 'gone', rules: { blockrun: 5, dayusd: 200, docsweeps: true, harmbatch: true, flakyheld: false, followupdepth: 2,
      mutwhen: 'test', mutmin: 70, never: ['area:docs'], serena: ['build', 'review'] } } };
const ROW18 = { lanes: ['lanes', 'label'], laneLend: ['lanes', 'lanes-lend-'], suiteMachine: ['suite', 'label'], startCollaborator: ['start-collaborator', 'label'],
  account: ['account', 'label'], reviewAccount: ['review-account', 'label'], dayusd: ['dayusd', 'label'], docsweeps: ['docsweeps', 'label'],
  harmbatch: ['harmbatch', 'label'], flakyheld: ['flakyheld', 'label'], followupdepth: ['followupdepth', 'label'], mutwhen: ['mutation', 'label'],
  mutmin: ['mutation', 'mutmin-'], never: ['never', 'label'], serena: ['serena', 'label'] };
const NOROW = { fix: ['Fix seat', 'models'], testFix: ['Test fix seat', 'models'], blockrun: ['Blocked cards in a row', 'queue'] };
// The Rules part with ALL18 in the list, and a record (3 cards at once, lane 3 for test fixes) whose rules have every
// row of ROW18 drawn on the Rules tab.
function data18() {
  const d = data({ cap: 3, solo: ALL18 }), r = d.panels.rules.data;
  r.accounts = ['work', 'home'];
  Object.assign(r.control, { lanes: [['issue'], [], ['test', 'red']], laneLend: false, startCollaborator: 'held',
    rules: { ...r.control.rules, mutwhen: 'build', mutmin: 80, dayusd: 0, docsweeps: false, harmbatch: false, flakyheld: true, followupdepth: 3, blockrun: 3, serena: [] } });
  return d;
}
// The Rules tab's name of the preset key k, the key and the name of its group (SETS) and the heading of its part
// (null for a key with no row), read from the Rules panel's own row.
function rulesTab(w, k) {
  const setOf = (g) => ruled(w).querySelector(`section.rules-set[data-set="${g}"] > .rules-set-name`).textContent;
  if (NOROW[k]) return [NOROW[k][0], NOROW[k][1], setOf(NOROW[k][1]), null];
  const [rule, how] = ROW18[k], row = ruled(w).querySelector(`.rules-row[data-rule="${rule}"]`);
  assert.ok(row, `the Rules tab draws the row ${rule} of ${k}`);
  // Else the label of the key's own choice group: only the one that holds its choices, never another group of the row
  // (the Lanes row's Start from, review: it let laneLend through under that name).
  const segs = how === 'label' ? [] : Array.from(row.querySelectorAll('.rules-seg[aria-label]')).filter((s) => s.querySelector(`[data-act^="${how}"]`));
  assert.ok(how === 'label' || segs.length === 1, `the Rules tab's row ${rule} has one choice group of ${k}`);
  const g = row.closest('section.rules-set').dataset.set;
  return [how === 'label' ? row.querySelector('.rules-key .board-label').textContent : segs[0].getAttribute('aria-label'), g, setOf(g),
    row.closest('section.rules-group').querySelector('.rules-group-name').textContent];
}
// The name shown is the Rules tab's: its row's label, or the label of the key's own choice group in it.
const sameName = (got, tabName, k, where) => assert.equal(got, tabName, `${where} names ${k} "${got}", the Rules tab "${tabName}"`);
const KEYS18 = Object.keys(ROW18).concat(Object.keys(NOROW));
// The editor; a field or menu of it (at: a row) set to v; and the set its Save sends (the host's diff, asked when a
// preset is picked, is not a save).
const edOf = (w) => pp(w).querySelector('.pre-detail');
const setIn = (w, a, v, at = edOf(w)) => { const x = act(at, a); x.value = v; x.dispatchEvent(new w.Event(x.tagName === 'SELECT' ? 'change' : 'input')); };
const saved = async (w) => { const out = (await sent(w, () => act(edOf(w), 'preset-save').click())).find((b) => b.args[0] === 'save'); return JSON.parse(out.args[out.args.indexOf('--set') + 1]); };
// How the editor's row of each key holds the Rules tab's own control, against the Rules tab's row (ROW18): words, the
// words of its choices are those of the tab's choices whose data-act starts with the text given; same, each data-act
// given is in both rows; kinds, its choices are the tab's (preset-set-<key>-<x> for the tab's <prefix><x>); options,
// its menu offers every option of the tab's menu of that data-act. A key with no row: the data-acts it must have.
const ACTS = (el, pre) => Array.from(el.querySelectorAll(`[data-act^="${pre}"]`));
const CTL18 = { lanes: ['same', 'lanes-shape-open', 'lanes-kind-test', 'lane-1', 'lane-3'], laneLend: ['words', 'lanes-lend-'], suiteMachine: ['kinds', 'suite-'],
  startCollaborator: ['words', 'start-collaborator-'], account: ['options', 'account'], reviewAccount: ['options', 'review-account'],
  dayusd: ['same', 'dayusd-0', 'dayusd-1000', 'usd-other-dayusd'], docsweeps: ['words', 'docsweeps-'], harmbatch: ['words', 'harmbatch-'],
  flakyheld: ['words', 'noissue-flaky-'], followupdepth: ['words', 'followupdepth-'], mutwhen: ['words', 'mutwhen-'], mutmin: ['words', 'mutmin-'],
  never: ['same', 'area-name', 'area-off'], serena: ['kinds', 'serena-'],
  fix: ['has', 'preset-seat-fix-cli', 'preset-seat-fix-model', 'preset-seat-fix-effort'], testFix: ['has', 'preset-seat-testFix-cli', 'preset-seat-testFix-model', 'preset-seat-testFix-effort'],
  blockrun: ['has', 'Blocked cards in a row-down', 'Blocked cards in a row-up'] };
// The editor's row ed of k has the control of the Rules panel's own row, read as the model to compare: v2 keeps the
// Rules panel drawn (hidden) while Rules › Presets, where the editor is, is the view in view.
function sameControl(w, k, ed) {
  const [how, ...a] = CTL18[k], tab = ROW18[k] ? ruled(w).querySelector(`.rules-row[data-rule="${ROW18[k][0]}"]`) : null, msg = `the editor's ${k} has the Rules tab's control (${how} ${a.join(' ')})`;
  const words = (xs) => xs.map((x) => x.textContent);
  if (how === 'words') assert.deepEqual(words(ACTS(ed, `preset-set-${k}-`)), words(ACTS(tab, a[0])), msg);
  else if (how === 'kinds') assert.deepEqual(ACTS(ed, `preset-set-${k}-`).filter((x) => x.tagName === 'BUTTON').map((x) => x.dataset.act.slice(`preset-set-${k}-`.length)), ACTS(tab, a[0]).map((x) => x.dataset.act.slice(a[0].length)), msg);
  else if (how === 'options') {
    const opts = (s) => Array.from(s.options).map((o) => o.value), mine = opts(act(ed, `preset-set-${k}`));
    opts(act(tab, a[0])).forEach((v) => assert.ok(mine.includes(v), `${msg}: option ${v}`));
  } else a.forEach((x) => { if (how === 'same') act(tab, x); act(ed, x); });
}

// The host's answer to `preset diff all-18` (only the suite machine's entry is read): Apply keeps it, as for a member.
const MEMBERKEPT = 'kept: only an admin changes where the release suite runs';
const hostDiff = (w, text) => { w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve(text) } }; };
// Bug this guards (#2553): the Presets panel had no row for 18 settings a preset holds, so the preview did not show
// what Apply changes in them; and Apply keeps a fix seat whose CLI is not installed and an account the host file does
// not list, and drops a lane with kinds past the preset's lanes, which the preview did not say. Also (review): the
// preview counted a suite machine change the host keeps (a member's apply, no devbox command, no such box): whether
// Apply writes it is the host's diff's to say.
test('Presets: the preview shows each of the 18 settings with the Rules tab\'s label in its group, what Apply keeps and the lanes it removes', async () => {
  const w = page('sample', 'rules');
  deliver(w, data18());
  const tab = Object.fromEntries(KEYS18.map((k) => [k, rulesTab(w, k)]));
  shown(w, 'rules-presets');
  hostDiff(w, JSON.stringify({ id: 'all-18', changes: [{ key: 'suiteMachine', kept: MEMBERKEPT }, { key: 'cap', kept: null }] }));
  const asked = await sent(w, () => pick(w, 'all-18'));
  assert.deepEqual(asked, [{ action: 'preset', args: ['diff', 'all-18'], repo: 'sample' }], 'the host is asked what Apply does with the suite machine');
  const det = pp(w).querySelector('.pre-detail');
  // The heading row over tr: its group's (part false) or its part's (part true).
  const head = (tr, part) => { let x = tr; while (x && !(x.matches('tr.pre-group') && x.matches('.pre-part') === part)) x = x.previousElementSibling; return x && x.textContent; };
  KEYS18.forEach((k) => {
    const tr = det.querySelector(`tbody tr[data-rule="${k}"]`);
    assert.ok(tr, `the preview has a row for ${k}`);
    sameName(tr.querySelector('.pre-rule').textContent, tab[k][0], k, 'the preview');
    assert.equal(head(tr, false), tab[k][2], `the preview shows ${k} in the Rules tab's group`);
    if (tab[k][3] !== null) assert.equal(head(tr, true), tab[k][3], `the preview shows ${k} under the Rules tab's part`);
  });
  const now = (k) => det.querySelector(`tbody tr[data-rule="${k}"] .pre-now`).textContent;
  assert.deepEqual(['lanes', 'serena', 'suiteMachine', 'never', 'reviewAccount'].map(now),
    ['Card 1: GitHub issues; Card 2: open; Card 3: Test fixes, Main-red fixes', 'Off', 'This machine', 'area:infra', 'Default'], 'each value now in the Rules tab\'s words: no Serena role is Off, no suite machine this machine');
  const after = (k) => det.querySelector(`tbody tr[data-rule="${k}"] .pre-after`).textContent;
  assert.equal(after('lanes'), 'Card 1: GitHub issues; Card 2: open removes Card 3: Test fixes, Main-red fixes', 'lane 3 has kinds and the preset has 2 lanes');
  assert.equal(after('suiteMachine'), `Linux box over ssh: ci@example.com in ~/suite ${MEMBERKEPT}`, 'the host\'s kept, said');
  assert.equal(act(det, 'preset-row-suiteMachine').checked, false, 'a change the host keeps is not ticked for Apply');
  assert.equal(after('serena'), 'Build, Review');
  assert.equal(after('testFix'), 'gemini g-1 kept: the CLI is not installed');
  assert.equal(after('reviewAccount'), 'gone kept: the host file lists no such account');
  assert.equal(after('account'), 'work', 'an account the host file lists is applied');
  assert.equal(after('fix'), 'codex gpt-6.1-sol high', 'a fix seat of an installed CLI is applied');
});

// Bug this guards (#2553): the editor had no row for the 18 settings, so a preset opened in it and saved lost them;
// and an ssh suite machine with no target the host takes was sent to a save the host refuses. Also (review): the
// editor's Lanes row had only the starting shapes, so no preset could put two kinds on Card 1; Never build had a text
// field in place of the Rules tab's labels, and the daily dollar limit no Other; an ssh box with its folder left empty
// was saved with no dir, refused by `preset save`; a fix seat that names a model alone showed Default model, its menu
// off; the check of each row's control passed any button; and a devbox was made up with the host's defaults, which
// only `control suite-machine` makes.
test('Presets: the editor shows each of the 18 settings with the Rules tab\'s label in its group and the Board\'s control, and saves them', async () => {
  const w = page('sample', 'rules');
  deliver(w, data18());
  const tab = Object.fromEntries(KEYS18.map((k) => [k, rulesTab(w, k)]));
  shown(w, 'rules-presets');
  pick(w, 'all-18');
  act(pp(w), 'preset-duplicate-all-18').click();
  const ed = () => pp(w).querySelector('.pre-detail'), row = (k) => ed().querySelector(`.rules-row[data-rule="${k}"]`);
  KEYS18.forEach((k) => {
    assert.ok(row(k), `the editor has a row for ${k}`);
    sameName(row(k).querySelector('.rules-key .board-label').textContent, tab[k][0], k, 'the editor');
    assert.equal(row(k).closest('section.rules-group').dataset.set, tab[k][1], `the editor shows ${k} in the Rules tab's group`);
    sameControl(w, k, row(k));
  });
  // The Rules tab's lanes: Test fixes from the tray, given to Card 1 after GitHub issues.
  act(row('lanes'), 'lanes-kind-test').click();
  act(row('lanes'), 'lane-1').click();
  act(ed(), 'preset-set-serena-fix').click();
  const pickIn = (a, v, at = ed()) => { const x = act(at, a); x.value = v; x.dispatchEvent(new w.Event(x.tagName === 'SELECT' ? 'change' : 'input')); };
  pickIn('preset-set-account', 'home');
  pickIn('area-name', 'ci', row('never'));
  act(row('never'), 'area-off').click();
  await settle();
  act(row('dayusd'), 'usd-other-dayusd').click();
  pickIn('usd-field-dayusd', '750', row('dayusd'));
  act(row('dayusd'), 'usd-set-dayusd').click();
  await settle();
  // The fix seat at Default: its model alone, one of the pack's.
  pickIn('preset-seat-fix-cli', '');
  pickIn('preset-seat-fix-model', 'claude-sonnet-5-5');
  assert.deepEqual([act(ed(), 'preset-seat-fix-model').disabled, act(ed(), 'preset-seat-fix-model').value], [false, 'claude-sonnet-5-5'], 'a fix seat of a model alone shows it, on');
  pickIn('preset-set-suiteMachine-target', 'not a target');
  assert.equal(act(ed(), 'preset-save').disabled, true, 'an ssh target the host refuses holds Save');
  assert.match(ed().querySelector('.pre-savehint').textContent, /ssh target of Release suite runs on/);
  pickIn('preset-set-suiteMachine-target', 'ops@example.com');
  pickIn('preset-set-suiteMachine-dir', '');
  assert.deepEqual([act(ed(), 'preset-save').disabled, ed().querySelector('.pre-savehint').textContent], [true, 'The folder of Release suite runs on is ~, a folder under ~/ or a full path.'],
    'a folder left empty holds Save: a preset names its folder');
  pickIn('preset-set-suiteMachine-dir', '~/suite2');
  assert.deepEqual(await saved(w), { ...ALL18.set, lanes: [['issue', 'test'], [], []], account: 'home', fix: { model: 'claude-sonnet-5-5' },
    suiteMachine: { kind: 'ssh', target: 'ops@example.com', dir: '~/suite2' }, rules: { ...ALL18.set.rules, serena: ['build', 'fix', 'review'], never: ['area:docs', 'area:ci'], dayusd: 750 } },
  'Card 1 runs GitHub issues and Test fixes; Serena in fix sessions too; area:ci never built; $750 a day; the fix seat a model alone; the ssh box as typed');
});

// Bug this guards (review): the editor's Namespace Devbox had no Size or Use menu, as the Rules tab has. A devbox
// comes from the project's own (its tag and idle stop are made by `control suite-machine`), with no set-up time.
test('Presets: the editor\'s Namespace Devbox has the Rules tab\'s Size and Use menus, on the project\'s devbox', async () => {
  const w = page('sample'), d = data18();
  d.panels.rules.data.control.suiteMachine = { kind: 'devbox', size: '4x8', tag: 'conveyor-suite-sample', idleStop: '15m', box: 'old-box', setupAt: iso(T0) };
  deliver(w, d);
  pick(w, 'all-18');
  act(pp(w), 'preset-duplicate-all-18').click();
  act(edOf(w), 'preset-set-suiteMachine-devbox').click();
  const row = () => edOf(w).querySelector('.rules-row[data-rule="suiteMachine"]');
  assert.deepEqual([act(row(), 'suite-size').value, act(row(), 'suite-box').value], ['4x8', 'old-box'], 'the project\'s devbox, its size and box');
  setIn(w,'suite-size', '8x16', row());
  setIn(w,'suite-box', '', row());
  assert.deepEqual((await saved(w)).suiteMachine, { kind: 'devbox', size: '8x16', tag: 'conveyor-suite-sample', idleStop: '15m' }, 'size 8x16, on a new box, with no set-up time');
});

// Bug this guards (review): lowering a preset's Cards at once hid its lanes past the new cap, but a save kept them,
// and Apply refuses a preset with more lanes than its cap.
test('Presets: a save keeps no lane past the editor\'s Cards at once', async () => {
  const w = page('sample');
  deliver(w, data18());
  pick(w, 'all-18');
  act(pp(w), 'preset-duplicate-all-18').click();
  const row = () => edOf(w).querySelector('.rules-row[data-rule="lanes"]');
  act(row(), 'lanes-kind-test').click();
  act(row(), 'lane-3').click();
  tick(w, 'preset-in-cap', true);
  act(edOf(w), 'Cards at once-down').click();
  assert.equal(row().querySelector('[data-act="lane-3"]'), null, 'two lanes shown');
  // No other lane edit before Save (Open lanes put a new two-lane draft, so a save that kept hidden lanes passed).
  const set = await saved(w);
  assert.deepEqual([set.cap, set.lanes], [2, [['issue'], []]], `Card 3 and its Test fixes are not saved: ${JSON.stringify(set.lanes)}`);
});

// Bug this guards (review): Discard changes left the draft's controls open in the next editor: an Other dollar limit
// typed and not set, and a kind picked from the Lanes tray.
test('Presets: Discard changes ends the draft of each control', () => {
  const w = page('sample');
  deliver(w, data18());
  pick(w, 'all-18');
  act(pp(w), 'preset-duplicate-all-18').click();
  const row = (k) => edOf(w).querySelector(`.rules-row[data-rule="${k}"]`);
  act(row('dayusd'), 'usd-other-dayusd').click();
  setIn(w,'usd-field-dayusd', '750', row('dayusd'));
  act(row('lanes'), 'lanes-kind-test').click();
  act(edOf(w), 'preset-discard').click();
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  assert.deepEqual([row('dayusd').querySelector('[data-act="usd-field-dayusd"]'), row('lanes').querySelector('.lanes-target')], [null, null],
    'no Other field, and no kind picked');
});

// Bug this guards (review F1): a save cut a preset's lanes to the editor's Cards at once even when the preset holds no
// cap: Many (four lanes, no cap) renamed on a project at cap 3 was saved, and copied as a file, without Card 4's lane.
test('Presets: a renamed preset with no cap keeps every lane in its save and its file', async () => {
  const w = page('sample'), d = data({ cap: 3 }), set = { lanes: [[], [], [], ['issue']] };
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, name: 'Many', set };
  deliver(w, d);
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  setIn(w, 'preset-name', 'Many lanes');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  Array.from(edOf(w).querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(JSON.parse(copied[0]).set, set, `Copy the file keeps Card 4's issue lane: ${copied[0]}`);
  assert.deepEqual(await saved(w), set, 'the save keeps Card 4\'s issue lane');
});

// Bug this guards (review follow-up of F1): one edit of a lane shown put only the lanes shown in the draft, so Many
// (four lanes, no cap) on a project at cap 3 lost Card 4's issue lane once Test fixes went on Card 1.
test('Presets: a lane edit in a preset with no cap keeps the lanes past the editor\'s Cards at once', async () => {
  const w = page('sample'), d = data({ cap: 3 });
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, name: 'Many', set: { lanes: [[], [], [], ['issue']] } };
  deliver(w, d);
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  const row = () => edOf(w).querySelector('.rules-row[data-rule="lanes"]');
  act(row(), 'lanes-kind-test').click();
  act(row(), 'lane-1').click();
  const want = [['test'], [], [], ['issue']], copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  Array.from(edOf(w).querySelectorAll('button.output-copy')).find((b) => b.textContent === 'Copy the file').click();
  await settle();
  assert.deepEqual(JSON.parse(copied[0]).set.lanes, want, `Copy the file keeps Card 4's issue lane after the Card 1 edit: ${copied[0]}`);
  assert.deepEqual((await saved(w)).lanes, want, 'the save keeps Card 4\'s issue lane after the Card 1 edit');
});

// Bug this guards (review E1): a lane edit in a preset with no Lanes and no cap copied the project's lanes past its
// cap into the preset, so Card 4's issue lane, hidden at cap 3, was saved, and Apply at cap 3 refused the preset.
test('Presets: a lane edit in a preset with no Lanes saves only the project\'s lanes shown', async () => {
  const w = page('sample'), d = data({ cap: 3 });
  d.panels.rules.data.control.lanes = [[], [], [], ['issue']];
  d.panels.rules.data.presets.presets[1] = { ...NIGHT, set: { start: 'held' } };
  deliver(w, d);
  pick(w, 'night-shift');
  act(pp(w), 'preset-edit-night-shift').click();
  const row = () => edOf(w).querySelector('.rules-row[data-rule="lanes"]');
  // F6 of the #2790 follow-up: Lanes is put in by its box, which takes the three lanes shown, not Card 4.
  tick(w, 'preset-in-lanes', true);
  act(row(), 'lanes-kind-test').click();
  act(row(), 'lane-1').click();
  assert.deepEqual((await saved(w)).lanes, [['test'], [], []], 'the save holds the three lanes shown, not Card 4 of the project');
});

// Bug this guards (review F2): while the Board asked the host what Apply does with the suite machine, or after that ask
// failed, the row showed unchecked and disabled, but Apply and Copy the command sent no --skip suiteMachine, so the host
// could write the ssh box. hostSkip(answer): the host's answer to `preset diff`, then the command and Apply's args.
async function hostSkip(answer) {
  const w = page('sample');
  deliver(w, data18());
  w.replies = { control: answer };
  await sent(w, () => pick(w, 'all-18'));
  assert.equal(act(pp(w), 'preset-row-suiteMachine').checked, false, 'the suite machine row is unchecked');
  act(pp(w), 'preset-copy').click();
  const cmd = pp(w).querySelector('.rules-note').textContent;
  return [cmd, (await sent(w, () => act(pp(w), 'preset-apply').click())).map((b) => b.args)];
}
const SKIPS = ['apply', 'all-18', '--version', '1', '--skip', 'suiteMachine'];
test('Presets: Apply and the command skip the suite machine while the host is asked what Apply does with it', async () => {
  assert.deepEqual(await hostSkip(new Promise(() => {})), [`The command: conveyor.sh preset ${SKIPS.join(' ')}`, [SKIPS]]);
});
test('Presets: Apply and the command skip the suite machine when the host did not say what Apply does with it', async () => {
  assert.deepEqual(await hostSkip({ ok: false, status: 500, text: () => Promise.resolve('no answer') }), [`The command: conveyor.sh preset ${SKIPS.join(' ')}`, [SKIPS]]);
});
// Bug this guards (review E1): the host's diff of this project said its suite machine is the preset's already, and
// Also apply to sent --skip suiteMachine to other-app too, so a project on This machine kept it. The host's diff is
// of this project's machine alone: each other project's apply decides for its own.
test('Presets: Also apply to skips the suite machine in this project alone when the host keeps it here', async () => {
  const w = page('sample');
  deliver(w, data18());
  hostDiff(w, JSON.stringify({ id: 'all-18', changes: [] }));
  await sent(w, () => pick(w, 'all-18'));
  assert.equal(act(pp(w), 'preset-row-suiteMachine').checked, false, 'the host has it so already here: the row is unchecked');
  tick(w, 'preset-also', true);
  w.replies = null; w.reply = wrote;
  assert.deepEqual((await sent(w, () => act(pp(w), 'preset-apply').click())).map((b) => [b.repo, b.args]),
    [['other-app', ['apply', 'all-18', '--version', '1']], ['sample', SKIPS]], 'other-app is given the suite machine; sample keeps its own');
});

// Bug this guards (review F5): on a project that runs its suite on This machine, the editor kept Namespace Devbox off
// unless the preset had one, so no preset could choose a devbox. It is a new box of the default size alone: `preset
// save` gives it the tag and idle stop (t_presetdevboxsize, conveyor/tests/preset.test.sh). As the finding's proof
// (review E3): New preset, whose draft holds no suite machine, on a project that runs its suite on This machine.
test('Presets: New preset picks Namespace Devbox on a project with no devbox, and saves its size alone', async () => {
  const w = page('sample');
  deliver(w, data18());
  act(pp(w), 'preset-new').click();
  assert.equal(edOf(w).querySelector('.rules-row[data-rule="suiteMachine"] [aria-pressed="true"]'), null, 'the draft holds no suite machine');
  tick(w, 'preset-in-suiteMachine', true);  // F6 of the #2790 follow-up: the machine's choices are off until In preset
  act(edOf(w), 'preset-set-suiteMachine-devbox').click();
  const row = () => edOf(w).querySelector('.rules-row[data-rule="suiteMachine"]');
  assert.deepEqual([act(row(), 'suite-size').value, act(row(), 'suite-box').value], ['4x8', ''], 'a new box of the default size');
  setIn(w, 'suite-size', '8x16', row());
  assert.deepEqual((await saved(w)).suiteMachine, { kind: 'devbox', size: '8x16' }, 'no tag or idle stop made up by the Board');
});
