// SPDX-License-Identifier: Apache-2.0
// The Rules tab's one Presets panel (redesign B, #1885; parts/rules-presets.js): the line Preset in use, the list
// (Find, All / Built-in / Saved, Used by) and the preset picked (its diff, Apply, Edit). Each change is one `preset`
// action of POST control. Shared setup: dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { boot, deliver, next, settle, full, act, rulesP, panel, order, clone, iso, T0, CONTROL, STORE, css, cssAt, pickProject } from './dashboard-view.helpers.mjs';

// 8 built-in presets and 24 saved ones, the saved ones not in name order, as presets.json can hold them.
const SET = { cap: 3, guard: 90, rules: { push: false } };
const BUILT = Array.from({ length: 8 }, (_, i) => ({ id: `built-${i}`, name: `Built-in ${i + 1}`, from: null, version: 1, what: 'Comes with Conveyor.', builtin: true, set: { cap: i + 1 } }));
const NAMES = ['Night shift', 'Release week', 'Docs only', 'Bug bash', 'Cheap review', 'Two cards', 'Weekend', 'Demo day', 'Hotfix strict', 'P0 only', 'No push', 'PR flow strict',
  'Big batch', 'Slow and sure', 'Test heavy', 'Budget 20', 'Budget 50', 'Split off', 'Shadow split', 'Fast lane', 'Review twice', 'Friday freeze', 'Quiet hours', 'Full review'];
const SAVED = NAMES.map((name, i) => ({ id: `saved-${i}`, name, from: null, version: 1, builtin: false, set: SET,
  what: name === 'Docs only' ? 'Builds the documentation issues alone.' : 'A saved preset.' }));
// The Rules part: this project, sample (cap 2, Push on landing On, the weekly pause at 90), the machine's presets, and
// a second project, other-app, that has Night shift applied.
function data({ preset = null, unread = null, mine = SAVED } = {}) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap: 2, guard: 90, rules: { ...r.control.rules, push: true }, preset };
  r.presets = { file: 'presets.json', unread, presets: [...BUILT, ...mine], skipped: [], here: null };
  const other = { ...clone(r), repo: 'other-app', control: { ...clone(CONTROL), preset: { id: 'saved-0', version: 1, at: iso(T0), set: SET, was: null } } };
  Object.assign(r, { repos: ['sample', 'other-app'], others: { 'other-app': other } });
  d.panels.machine.data.repos = ['sample', 'other-app'];
  return d;
}
const pp = (w) => panel(w, 'rules-presets');
const rows = (w) => Array.from(pp(w).querySelectorAll('.pre-cards .pre-card[data-preset]'), (c) => c.querySelector('.pre-pick').textContent);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const open = (q = '') => { const w = boot({ query: `?tab=rules&project=sample${q}` }); return w; };

// Bug this guards: the presets were a row of cards, one a preset, with no way to find one of many; the list must hold
// every preset (built-ins in the snapshot's order, then yours by name), the choice Saved must keep only yours, and
// Find must match a name or a description in any case.
test('Presets: 32 presets draw 32 rows, Saved shows 24, and Find keeps the one that matches', () => {
  const w = open();
  deliver(w, data());
  assert.deepEqual(rows(w), [...BUILT.map((p) => p.name), ...NAMES.slice().sort((a, b) => a.localeCompare(b))], 'every preset: the built-ins first, then the saved ones by name');
  assert.equal(pp(w).querySelector('.pre-count').textContent, '32 of 32');
  assert.equal(act(pp(w), 'preset-show-saved').textContent, 'Saved (24)');
  act(pp(w), 'preset-show-saved').click();
  assert.equal(rows(w).length, 24, 'Saved (24) pressed: the 24 saved presets');
  assert.ok(!rows(w).some((n) => n.startsWith('Built-in')), 'no built-in with Saved pressed');
  const find = (q) => { const f = act(pp(w), 'preset-find'); f.value = q; f.dispatchEvent(new w.Event('input')); };
  find('quiet');
  assert.deepEqual(rows(w), ['Quiet hours'], 'Find "quiet": the one name with that word, in any case');
  assert.equal(pp(w).querySelector('.pre-count').textContent, '1 of 32');
  find('DOCUMENTATION');
  assert.deepEqual(rows(w), ['Docs only'], 'Find "DOCUMENTATION": the one description with that word');
  find('no such words');
  assert.match(pp(w).querySelector('.pre-cards').textContent, /No preset has these words/);
});

// Bug this guards: the preset in force was a word in a bar below the rules; the line Preset in use must name it, count
// the rules changed since it was applied, and Put back must send the putback of those rules as it did before.
test('Presets: Preset in use names the preset, counts 1 rule changed since, and Put back sends the putback', async () => {
  const w = open();
  // Night shift applied (cap 3, push off); the project put cap back to 2 since, and push is still off.
  const d = data({ preset: { id: 'saved-0', version: 1, at: iso(T0), set: SET, was: null } });
  d.panels.rules.data.control.rules.push = false;
  deliver(w, d);
  const bar = pp(w).querySelector('.pre-bar');
  assert.equal(bar.querySelector('.chip-info').textContent, 'Night shift', `the line names the preset in use: ${bar.textContent}`);
  assert.match(bar.textContent, /1 rule changed since it was applied\./);
  assert.deepEqual(await sent(w, () => act(bar, 'preset-putback').click()), [{ action: 'preset', args: ['putback', 'cap'], repo: 'sample' }]);
});

// Bug this guards (#2046 D1): the line Preset in use drew "Save current rules as a preset" and "Export current rules",
// not the approved mockup's texts; each button must read as the mockup does, and a screen reader must say the same
// words (the renamed buttons kept their old aria-labels, so the name read out differed from the one shown).
test('Presets: the line Preset in use reads "Save its rules as a preset" and "Export these rules"', () => {
  const w = open();
  deliver(w, data());
  const bar = pp(w).querySelector('.pre-bar');
  for (const [id, words] of [['preset-save-rules', 'Save its rules as a preset'], ['preset-export-rules', 'Export these rules']]) {
    const b = act(bar, id);
    assert.equal(b.textContent, words, `${id} shows: ${bar.textContent}`);
    assert.equal(b.getAttribute('aria-label'), words, `${id} is read out as it shows`);
  }
});

// Bug this guards: the diff of a preset must list each rule whose value differs from the rules now, with both values,
// and no row for a rule the project already has at the preset's value (guard 90 here).
test('Presets: picking a preset draws one diff row a rule that differs, with now and the preset\'s value, and none for an equal rule', () => {
  const w = open();
  deliver(w, data());
  assert.match(pp(w).querySelector('.pre-detail').textContent, /No preset picked/);
  act(pp(w), 'preset-pick-saved-3').click();
  const det = pp(w).querySelector('.pre-detail');
  assert.equal(det.querySelector('.pre-title').textContent, 'Bug bash');
  const diff = Array.from(det.querySelectorAll('.pre-diff tbody tr[data-rule]'), (tr) => [tr.dataset.rule, tr.querySelector('.pre-now').textContent, tr.querySelector('.pre-after').textContent]);
  assert.deepEqual(diff, [['cap', '2', '3'], ['push', 'On', 'Off']], 'Cards at once 2 → 3 and Push on landing On → Off; the weekly pause is 90 in both');
  assert.match(det.textContent, /1 rule of the preset already has its value\./);
  assert.equal(pp(w).querySelector('.pre-card[data-preset="saved-3"]').dataset.on, 'true', 'the card picked is marked');
});

// Bug this guards (#2046 D4 as the owner decided on its second follow-up card: keep redesign B, and drop D4's names
// "Weekly pause" and "Issue order"): a preset that changes the weekly pause must show that row in the preset view by
// its redesign B name, "Pause at the weekly Claude limit", with the value now and the preset's value, and no other row.
// No Issue order row is drawn: a preset holds no order (lib/preset.sh PRESETTOP), and the order is set on Overview.
test('Presets: a preset that changes the weekly pause shows the row "Pause at the weekly Claude limit", 90% → 95%', () => {
  const w = open();
  deliver(w, data({ mine: [{ ...SAVED[0], set: { guard: 95 } }] }));
  act(pp(w), 'preset-pick-saved-0').click();
  const det = pp(w).querySelector('.pre-detail');
  const diff = Array.from(det.querySelectorAll('.pre-diff tbody tr[data-rule]'), (tr) => [tr.dataset.rule, tr.querySelector('.pre-rule').textContent, tr.querySelector('.pre-now').textContent, tr.querySelector('.pre-after').textContent]);
  assert.deepEqual(diff, [['guard', 'Pause at the weekly Claude limit', '90%', '95%']], `the preset view's rows: ${JSON.stringify(diff)}`);});

// Bug this guards: a row whose box was cleared was applied anyway; Apply must send the apply with --skip for it, to
// this project alone while Also apply to is not ticked.
test('Presets: with one row\'s box cleared, Apply sends preset apply with --skip for that rule', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  const box = act(pp(w), 'preset-row-push');
  box.checked = false; box.dispatchEvent(new w.Event('change'));
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 1 change to sample');
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-apply').click()), [{ action: 'preset', args: ['apply', 'saved-3', '--version', '1', '--skip', 'push'], repo: 'sample' }]);
});

// Bug this guards: which projects use a preset was a panel of its own; the list row and the preset picked must name
// the project on this machine that has it applied, and "no project" for one that none has.
test('Presets: a preset another project has applied shows that project under Used by', () => {
  const w = open();
  deliver(w, data());
  const used = (id) => pp(w).querySelector(`.pre-card[data-preset="${id}"] .pre-used`).textContent;
  assert.equal(used('saved-0'), 'other-app');
  assert.equal(used('saved-1'), 'no project');
  act(pp(w), 'preset-pick-saved-0').click();
  assert.equal(pp(w).querySelector('.pre-detail .pre-usedby').textContent, 'Used by other-app');
});

// Bug this guards (#1885): the presets were four panels under the rules (Presets, Preview, Edit preset, Presets on this
// machine) and a bar in the Rules panel; they are one panel, first on the tab, and the Rules panel has no preset bar,
// no index item Presets and no heading action Export these rules.
test('Presets: the Rules tab draws Presets before Rules, no old preset panel, and no preset bar in Rules', () => {
  const w = open();
  deliver(w, data());
  for (const id of ['rules-preview', 'rules-preset-edit', 'rules-preset-projects']) assert.equal(panel(w, id), null, `no panel ${id}`);
  const ids = order(w);
  assert.ok(ids.indexOf('machine-all') === 0 && ids.indexOf('rules-presets') === 1 && ids.indexOf('rules') === 2, `All projects, Presets, then Rules: ${ids.join(', ')}`);
  assert.equal(rulesP(w).querySelector('.pre-bar'), null, 'no preset bar in Rules');
  assert.equal(act(rulesP(w), 'rules-set-presets'), null, 'no index item Presets');
  assert.equal(act(rulesP(w), 'preset-export-rules'), null, 'no Export these rules');
});

// Bug this guards: a presets file that cannot be read left the list empty or unsaid; the warn line must say so and the
// built-in presets must still be listed. And a machine with no presets at all says "No presets yet." and keeps New preset.
test('Presets: with presets.unread set, the warn line is drawn and the built-in presets are listed', () => {
  const w = open();
  deliver(w, data({ unread: 'presets.json cannot be read: it is not a presets file, so only the built-in presets are listed', mine: [] }));
  assert.match(pp(w).querySelector('.pre-listbox .warn-note').textContent, /cannot be read.*only the built-in presets are listed/);
  assert.deepEqual(rows(w), BUILT.map((p) => p.name));
});
// Bug this guards: with no presets.json yet, the list showed an error line with the host path of the file. The plain
// line says nothing of what the list shows: with Saved picked, or a Find that matches none, the list shows no preset.
test('Presets: with no file of saved presets (unread null), a plain line says none is saved', () => {
  const w = open();
  deliver(w, data({ mine: [] }));
  const box = pp(w).querySelector('.pre-listbox');
  assert.equal(box.querySelector('.pre-none-saved').textContent, 'No saved presets yet.');
  assert.equal(box.querySelector('.warn-note'), null, 'no error line');
  assert.doesNotMatch(box.textContent, /presets\.json|cannot be read/, 'no file path and no error');
});
// Bug this guards: a snapshot kept from an engine before unread null (the Board is given the kept one first) still
// put its no-file line, with the host path, on the page.
test('Presets: the no-file line of a kept older snapshot shows as the plain line, with no path', () => {
  const w = open();
  deliver(w, data({ unread: 'presets.json cannot be read: there is no such file yet, so only the built-in presets are listed', mine: [] }));
  const box = pp(w).querySelector('.pre-listbox');
  assert.equal(box.querySelector('.pre-none-saved').textContent, 'No saved presets yet.');
  assert.doesNotMatch(box.textContent, /presets\.json|cannot be read/, 'no file path and no error');
});
test('Presets: with no presets, the list reads No presets yet. and New preset stays', () => {
  const w = open();
  const d = data();
  d.panels.rules.data.presets.presets = [];
  deliver(w, d);
  assert.equal(pp(w).querySelector('.pre-cards').textContent, 'No presets yet.');
  assert.ok(act(pp(w), 'preset-new'), 'New preset is drawn');
});

// Bug this guards: Edit opened the editor in a panel of its own, far from the list; it must open on the right side,
// draw each rule of the saved preset with its own control, and Save must send the preset with the value changed.
test('Presets: Edit on a saved preset draws each of its rules with a control, and Save sends the changed value', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  act(pp(w), 'preset-edit-saved-3').click();
  const det = () => pp(w).querySelector('.pre-detail');
  assert.equal(det().querySelector('.pre-title').textContent, 'Edit preset: Bug bash');
  for (const k of ['cap', 'guard', 'push']) {
    const row = det().querySelector(`.rules-row[data-rule="${k}"]`);
    assert.ok(row && !row.classList.contains('pre-row-off'), `${k} is in the preset`);
    assert.ok(row.querySelector('.rules-ctl .rules-seg, .rules-ctl .board-stepper,.rules-ctl select'), `${k} has its own control: ${row.innerHTML.slice(0, 200)}`);
  }
  act(det(), 'preset-set-push-On').click();
  const out = await sent(w, () => act(det(), 'preset-save').click());
  assert.equal(out.length, 1);
  const a = out[0].args;
  assert.deepEqual([out[0].action, ...a.slice(0, 2), ...a.slice(-4)], ['preset', 'save', 'Bug bash', '--id', 'saved-3', '--version', '1'], 'a new version of Bug bash, of the version 1 opened');
  assert.deepEqual(JSON.parse(a[a.indexOf('--set') + 1]), { cap: 3, guard: 90, rules: { push: true } }, 'Push on landing now On');
});

// Bug this guards (review): Also apply to stayed checked when another project was picked, so Apply there also wrote
// to the project where the box was checked, which the user never chose there.
test('Presets: Also apply to checked on one project writes no other project from another project\'s view', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  const also = () => act(pp(w), 'preset-also');
  also().checked = true; also().dispatchEvent(new w.Event('change'));
  pickProject(w, 'other-app');
  assert.equal(also().checked, false, 'the box checked on sample is not checked on other-app');
  const out = await sent(w, () => act(pp(w), 'preset-apply').click());
  assert.deepEqual(out.map((p) => p.repo), ['other-app'], `Apply on other-app writes other-app alone: ${JSON.stringify(out)}`);
});

// Bug this guards (review): each redraw (a preset picked, a box cleared, Close) made the list's scroll box again at
// its top, so a preset picked far down the list went out of view.
test('Presets: the list keeps its scroll place when a preset is picked, a box cleared, or Close pressed', () => {
  const w = open();
  deliver(w, data());
  const box = () => pp(w).querySelector('.pre-tscroll');
  box().scrollTop = 300;
  act(pp(w), 'preset-pick-saved-9').click();
  assert.equal(box().scrollTop, 300, 'after the pick');
  const push = act(pp(w), 'preset-row-push');
  push.checked = false; push.dispatchEvent(new w.Event('change'));
  assert.equal(box().scrollTop, 300, 'after a box cleared');
  act(pp(w), 'preset-close').click();
  assert.equal(box().scrollTop, 300, 'after Close');
});

// Bug this guards (review): after Apply the line above the list said only "Done.", not what was sent; it must name
// the change, with an Undo of it.
test('Presets: after Apply, the line above the list says what was sent, with Undo', async () => {
  const w = open();
  deliver(w, data());
  assert.equal(pp(w).querySelector('.rules-last'), null, 'no line before a change is sent from here');
  act(pp(w), 'preset-pick-saved-3').click();
  const AT = '2026-11-28T19:19:01Z';
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'saved-3', version: 1, at: AT, set: SET, was: {} } })) };
  await sent(w, () => act(pp(w), 'preset-apply').click());
  const line = pp(w).querySelector('.pre-listbox .rules-last');
  assert.match(line.querySelector('.rules-last-what').textContent, /^Last change here: applied Bug bash \(2 rules\)/);
  assert.deepEqual(await sent(w, () => act(line, 'preset-undo').click()), [{ action: 'preset', args: ['undo', '--at', AT], repo: 'sample' }]);
});

// Bug this guards (review): the box of a diff row was its own small target; a press on the label round it must set it.
test('Presets: a press on the label round a diff row\'s box clears the box', () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  pp(w).querySelector('tr[data-rule="push"] .pre-check .pre-hit').click();
  assert.equal(act(pp(w), 'preset-row-push').checked, false);
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 1 change to sample');
});

// Bug this guards (review): a layout kept by the old Board (Rules first, then the old preset panels) kept Presets
// under Rules. A layout that names an old preset panel puts Presets back before Rules.
const keptOrder = (ids) => ({ [STORE]: JSON.stringify({ tabs: { rules: { order: ids, sizes: {}, lengths: {}, collapsed: [], hidden: [] } } }) });
test('Presets: a layout kept by the old Board shows Presets before Rules', () => {
  const w = boot({ query: '?tab=rules&project=sample', store: keptOrder(['rules', 'rules-presets', 'rules-preview', 'rules-preset-edit', 'rules-preset-projects', 'machine', 'rules-prices']) });
  deliver(w, data());
  assert.deepEqual(order(w), ['machine-all', 'rules-presets', 'rules', 'machine', 'rules-prices']);
});
// The other side: a layout kept since, with Presets moved under Rules by the owner, is theirs.
test('Presets: a layout kept since, with Presets under Rules, keeps that order', () => {
  const w = boot({ query: '?tab=rules&project=sample', store: keptOrder(['machine', 'rules', 'rules-presets', 'rules-prices']) });
  deliver(w, data());
  assert.deepEqual(order(w), ['machine-all', 'machine', 'rules', 'rules-presets', 'rules-prices']);  // All projects: newer than the layout
});

// The phone tap targets and the sticky right side are stylesheet rules: jsdom has no layout, so the rules are read.
// Bug this guards (review): a diff row's box missed 44px on a phone. And (#2539) a card's pick button lost its 44px,
// or the preset picked scrolled out of view as the cards were browsed on a wide screen.
test('Presets: on a phone a card\'s pick and a diff row\'s box are 44px, and on a wide screen the preset picked is sticky', () => {
  const phone = css.slice(css.indexOf('/* Phone: one preset card a line'));
  const block = phone.slice(0, phone.indexOf('\n}\n'));
  assert.match(block, /\.btn\.pre-pick, [^{]*\{ min-height: 44px; \}/, 'the card\'s pick button is 44px');
  assert.match(block, /\.pre-diff \.pre-hit \{ min-width: 44px; min-height: 44px;/, 'the box\'s label is 44px');
  assert.match(css, /@media \(min-width: 1101px\) \{ \.pre-detail \{ position: sticky;/, 'the preset picked stays in view beside the cards');
});

// Bug this guards (review F1): Also apply to, checked on sample, came back checked after a visit to other-app, and
// stayed checked when a project joined the Board: its label named the new project, but Apply wrote only those named
// at the check.
test('Presets: Also apply to is cleared on a return to the project and when the other projects change', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  const also = () => act(pp(w), 'preset-also');
  also().checked = true; also().dispatchEvent(new w.Event('change'));
  pickProject(w, 'other-app');
  pickProject(w, 'sample');
  assert.equal(also().checked, false, 'checked on sample, then other-app, then sample: the box is not checked again');
  also().checked = true; also().dispatchEvent(new w.Event('change'));
  const d = data(), r = d.panels.rules.data;
  r.others['third-app'] = { ...clone(r.others['other-app']), repo: 'third-app' };
  r.repos.push('third-app'); d.panels.machine.data.repos.push('third-app');
  next(w, d);
  assert.equal(also().checked, false, 'a project joined after the check: the box is cleared, not checked with a new label');
  assert.match(also().getAttribute('aria-label'), /other-app, third-app$/);
  const out = await sent(w, () => act(pp(w), 'preset-apply').click());
  assert.deepEqual(out.map((p) => p.repo), ['sample'], `Apply with the box cleared writes sample alone: ${JSON.stringify(out)}`);
});

// Bug this guards (review F3): Undo from the line above the list wrote a new change that the panel did not know, so
// only "Done." was left; and a reload lost the line, as the panel kept what it sent in memory alone.
test('Presets: the line above the list names the Undo of a preset change, and a reload keeps the line', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'saved-3', version: 1, at: '2026-11-28T19:19:01Z', set: SET, was: {} } })) };
  await sent(w, () => act(pp(w), 'preset-apply').click());
  const what = () => pp(w).querySelector('.pre-listbox .rules-last .rules-last-what');
  const again = boot({ query: '?tab=rules&project=sample', store: Object.fromEntries(Object.keys(w.localStorage).map((k) => [k, w.localStorage.getItem(k)])) });
  deliver(again, data());
  const line = pp(again).querySelector('.pre-listbox .rules-last .rules-last-what');
  assert.match(line ? line.textContent : 'no line', /^Last change here: applied Bug bash \(2 rules\)/, 'after a reload the line still names the apply');
  await sent(w, () => act(pp(w).querySelector('.pre-listbox .rules-last'), 'preset-undo').click());
  assert.match(what() ? what().textContent : 'no line', /^Last change here: undid: applied Bug bash \(2 rules\)/, 'after Undo the line names what was undone');
});

// Bug this guards (review F4): a rule Apply keeps as it is showed only why, not the preset's value. The proof input:
// the built-in Solo applied, then the built-in Low spend picked, both as Conveyor ships them (conveyor/lib/presets.json).
test('Presets: a diff row Apply keeps shows the preset\'s value and why it is kept', () => {
  const shipped = JSON.parse(fs.readFileSync(new URL('../../../conveyor/lib/presets.json', import.meta.url), 'utf8')).presets.map((p) => ({ ...p, builtin: true }));
  const solo = shipped.find((p) => p.id === 'solo');
  const w = open();
  const d = data({ mine: shipped, preset: { id: 'solo', version: solo.version, at: iso(T0), set: solo.set, was: null } }), c = d.panels.rules.data.control;
  Object.assign(c, { cap: solo.set.cap, pushCheck: solo.set.pushCheck, rules: { ...c.rules, ...solo.set.rules } });
  deliver(w, d);
  act(pp(w), 'preset-pick-low-spend').click();
  const cell = pp(w).querySelector('tr[data-rule="teststeponly"] .pre-after');
  assert.equal(cell.querySelector('strong').textContent, 'On', `the preset's value is shown: ${cell.textContent}`);
  assert.match(cell.querySelector('.chip-warn').textContent, /^kept: refused/);
});

// Bug this guards: with Skip the Test step on, the built-in Full belt's preview counted Only the Test step runs tests
// On as a change Apply makes, while the engine keeps it (testskipkept, lib/preset.sh). The proof input: testskip on,
// then Full belt picked as Conveyor ships it.
test('Presets: with Skip the Test step on, Full belt keeps Only the Test step runs tests as it is', () => {
  const shipped = JSON.parse(fs.readFileSync(new URL('../../../conveyor/lib/presets.json', import.meta.url), 'utf8')).presets.map((p) => ({ ...p, builtin: true }));
  const w = open();
  const d = data({ mine: shipped }), c = d.panels.rules.data.control;
  Object.assign(c, { rules: { ...c.rules, testskip: true, teststeponly: false } });
  deliver(w, d);
  act(pp(w), 'preset-pick-full-belt').click();
  const cell = pp(w).querySelector('tr[data-rule="teststeponly"] .pre-after');
  assert.match(cell ? cell.querySelector('.chip-warn').textContent : 'no row', /^kept: refused, testskip=on with teststeponly=on is refused/, `the row is kept with why: ${cell && cell.textContent}`);
});

// Bug this guards (review F5): with the applied preset deleted from the list, Preset in use said None and gave no Put
// back, though `preset putback` needs only the project's control.preset.
test('Presets: a preset in force no longer in the list is named by its id, with Put back', async () => {
  const w = open();
  deliver(w, data({ preset: { id: 'gone-preset', version: 2, at: iso(T0), set: SET, was: null } }));
  const bar = pp(w).querySelector('.pre-bar');
  assert.equal(bar.querySelector('.chip-info').textContent, 'gone-preset', `the line names the preset by its id: ${bar.textContent}`);
  assert.match(bar.textContent, /no longer in the list/);
  // sample has cap 2 and Push on landing On; the preset applied cap 3 and push off.
  assert.deepEqual(await sent(w, () => act(bar, 'preset-putback').click()), [{ action: 'preset', args: ['putback', 'cap', 'push'], repo: 'sample' }]);
});

// Bug this guards (review F2): on a phone Used by was cut with an ellipsis at 40vw, and its cell had no title, so a
// second project's name could not be read. And (#2539) what a preset does was cut to one line. The cut is a
// stylesheet rule: jsdom has no layout, so the rules of both, and every rule that names them, are read.
test('Presets: Used by and what a preset does wrap and are not cut, and Used by names each project', () => {
  const rules = css.match(/[^{}]*\.pre-(used|sum)\b[^{}]*\{[^}]*\}/g) || [];
  assert.ok(rules.length >= 2, `the rules of .pre-used and .pre-sum are read: ${rules.join(' | ')}`);
  for (const rule of rules) assert.doesNotMatch(rule, /ellipsis|max-width|overflow: hidden|white-space: nowrap/, `not cut: ${rule}`);
  const w = open();
  const d = data();
  d.panels.rules.data.others['other-app'].control.preset.id = 'saved-3';
  d.panels.rules.data.control.preset = { id: 'saved-3', version: 1, at: iso(T0), set: SET, was: null };
  deliver(w, d);
  assert.equal(pp(w).querySelector('.pre-card[data-preset="saved-3"] .pre-used').title, 'Used by sample, other-app');
});

// Bug this guards (#2046): the Presets panel did not say which project of this machine uses which preset, nor let one
// be changed from there. Each project is listed with its preset (Custom rules when its control record names none), and
// Change preset sends the preset chosen to that project alone, as Apply does with no rule skipped.
test('Presets: Presets on this machine lists each project with its preset, and Change preset applies the one chosen', async () => {
  const w = open();
  deliver(w, data());
  const sec = () => pp(w).querySelector('.pre-machine');
  assert.equal(sec().querySelector('.rules-group-name').textContent, 'Presets on this machine');
  const shown = Array.from(sec().querySelectorAll('tbody tr'), (tr) => [tr.dataset.repo, tr.children[1].textContent]);
  assert.deepEqual(shown, [['sample', 'Custom rules'], ['other-app', 'Night shift']], `each project and its preset: ${sec().textContent}`);
  const sel = act(sec(), 'preset-to-other-app');
  assert.equal(sel.value, 'saved-0', 'the menu starts at the preset other-app uses');
  sel.value = 'saved-3'; sel.dispatchEvent(new w.Event('change'));
  assert.deepEqual(await sent(w, () => act(sec(), 'preset-change-other-app').click()),
    [{ action: 'preset', args: ['apply', 'saved-3', '--version', '1'], repo: 'other-app' }], 'Bug bash, chosen for other-app, is applied to other-app alone');
});

// A saved preset with more summary rules than a card shows (push is the 5th), one with none worth a chip, and a long
// description that the old list cut to one line.
const LONG = 'Holds new issues, runs four cards at once, lands each card on one pull request and keeps each card under twenty dollars.';
const HL = { id: 'hl', name: 'Highlights', from: null, version: 1, builtin: false, what: LONG, set: { cap: 4, start: 'held', landAs: 'pr', rules: { cardusd: 20, push: false } } };
const BARE = { id: 'bare', name: 'Bare', from: null, version: 1, builtin: false, what: 'Nothing to sum up.', set: { cap: null, rules: { cardusd: 0 } } };
const card = (w, id) => pp(w).querySelector(`.pre-card[data-preset="${id}"]`);
const chips = (el) => Array.from(el.querySelectorAll('.chip'), (c) => c.textContent);

// Bug this guards (#2539): the list was a 5-column table that cut what a preset does to one line, so presets could not
// be compared at a glance. Each card must show its kind, Active when this project uses it, all of what it does, the
// first 4 summary chips of its rules (no chip for a value that says nothing: no card limit, a dollar limit Off), its
// changes and Used by; a press on the card picks it, and the right side shows its diff under the 7 groups' headings.
test('Presets: a card shows its kind, Active, the full description and 4 summary chips, and a press shows its grouped diff', () => {
  const w = open();
  deliver(w, data({ mine: [HL, BARE], preset: { id: 'hl', version: 1, at: iso(T0), set: HL.set, was: null } }));
  const hl = card(w, 'hl');
  assert.deepEqual(chips(hl.querySelector('.pre-chead')), ['Saved', 'Active'], `kind and Active: ${hl.textContent}`);
  assert.equal(hl.querySelector('.pre-sum').textContent, LONG, 'the whole description');
  assert.deepEqual(chips(hl.querySelector('.pre-hl')), ['4 cards', 'Start: Held', 'Target: PR', '$20/card'], 'the first 4 summary chips; Auto-push off is the 5th');
  // Bug this also guards (review F4): a wrong live count passed. Against sample (cap 2, start queue, push on, no landAs
  // and no cardusd) Highlights changes 5 rules (cap, start, landAs, cardusd, push); Built-in 1 changes cap alone.
  assert.equal(chips(hl.querySelector('.pre-cfoot'))[0], '5 changes', 'its changes against the rules now');
  assert.equal(chips(card(w, 'built-0').querySelector('.pre-cfoot'))[0], '1 change', 'one change, said in the singular');
  assert.equal(hl.querySelector('.pre-used').textContent, 'sample', 'Used by: this project');
  assert.deepEqual(chips(card(w, 'built-0').querySelector('.pre-chead')), ['Built-in'], 'a built-in not in use: no Active');
  assert.deepEqual(chips(card(w, 'built-0').querySelector('.pre-hl')), ['1 card'], 'one card, said in the singular');
  assert.deepEqual(chips(card(w, 'bare').querySelector('.pre-hl')), [], 'no card limit and a dollar limit Off give no chip');
  hl.querySelector('.pre-sum').click();
  const det = pp(w).querySelector('.pre-detail');
  assert.equal(det.dataset.preset, 'hl', 'a press on the card, not only on its name, picks it');
  assert.equal(card(w, 'hl').dataset.on, 'true');
  assert.deepEqual(Array.from(det.querySelectorAll('tbody tr.pre-group:not(.pre-part)'), (tr) => tr.textContent),
    ['Queue & intake', 'Belt & lanes', 'Landing & push', 'Spend & limits'], 'the diff under the Rules tab\'s groups, in their order');
});

// Bug this guards (#2539): with the list drawn as cards, a draw put Find or the Saved choice in as a new copy without
// the focus, so typing went nowhere and a keyboard user lost their place.
test('Presets: Find keeps its focus and caret and Saved keeps the focus as the cards are drawn again', () => {
  const w = open();
  deliver(w, data());
  const find = act(pp(w), 'preset-find');
  find.focus();
  find.value = 'night'; find.setSelectionRange(2, 4); find.dispatchEvent(new w.Event('input'));
  assert.deepEqual(rows(w), ['Night shift'], 'Find "night" leaves one card');
  const now = w.document.activeElement;
  assert.equal(now && now.dataset.act, 'preset-find', 'Find has the focus');
  assert.deepEqual([now.value, now.selectionStart, now.selectionEnd], ['night', 2, 4], 'with its caret where it was');
  act(pp(w), 'preset-show-built').focus();
  act(pp(w), 'preset-show-built').click();
  assert.equal(w.document.activeElement, act(pp(w), 'preset-show-built'), 'Built-in pressed keeps the focus on Built-in');
  assert.deepEqual(rows(w), [], 'no built-in has the word "night"');
  // Bug this also guards (review F5): only Built-in was pressed, so Saved could lose the focus unseen.
  act(pp(w), 'preset-show-saved').focus();
  act(pp(w), 'preset-show-saved').click();
  assert.equal(w.document.activeElement, act(pp(w), 'preset-show-saved'), 'Saved pressed keeps the focus on Saved');
  assert.deepEqual(rows(w), ['Night shift'], 'Saved with "night": the one saved preset with that word');
});

// Bug this guards (review F1): on a wide screen the sticky preset side stuck at --sp-3 from the top, under the sticky
// head (.top, top 0), so its top part slid behind the head. jsdom lays nothing out, so the styles a 1200px window
// uses (cssAt) are read off the pane: it sticks below the head's height (--head-h) and is no taller than what is left.
test('Presets: on a wide screen the preset side sticks below the sticky head and fits the window under it', () => {
  const w = open();
  deliver(w, data());
  const style = w.document.createElement('style'); style.textContent = cssAt(1200); w.document.head.append(style);
  act(pp(w), 'preset-pick-saved-3').click();
  act(pp(w), 'preset-edit-saved-3').click();
  // The head's height as the page sets it (--head-h, app-feed.js): 90px.
  w.document.documentElement.style.setProperty('--head-h', '90px');
  const s = w.getComputedStyle(pp(w).querySelector('.pre-detail')), head = w.getComputedStyle(w.document.querySelector('.top'));
  const given = `1200px window, --head-h 90px, ${pp(w).querySelector('.pre-detail .pre-title').textContent} in the editor`;
  assert.deepEqual([head.position, head.top], ['sticky', '0px'], `the head sticks at the top (${given})`);
  assert.equal(s.position, 'sticky', `the pane sticks (${given})`);
  assert.ok(parseFloat(s.top) > 90, `the pane sticks below the head, not under it (${given}): top ${s.top}`);
  assert.ok(parseFloat(s.top) + parseFloat(s.maxHeight) <= w.innerHeight,
    `the pane's height leaves out the head's, so its foot is in the ${w.innerHeight}px window (${given}): top ${s.top}, max-height ${s.maxHeight}`);
});

// Bug this guards (review F1 of the follow-up): the Presets panel body had overflow-x: auto, which makes its
// overflow-y auto too, so the panel body, with no height limit, was the sticky pane's scroll container and the pane
// scrolled away with the page. jsdom lays nothing out, so each ancestor's overflow at 1200px is read: none may scroll.
test('Presets: on a wide screen the sticky preset side has the page as its scroll container, not the panel body', () => {
  const w = open();
  deliver(w, data());
  const style = w.document.createElement('style'); style.textContent = cssAt(1200); w.document.head.append(style);
  act(pp(w), 'preset-pick-built-0').click();
  act(pp(w), 'preset-duplicate-built-0').click();
  const pane = pp(w).querySelector('.pre-detail');
  const given = `1200px window, ${pane.querySelector('.pre-title').textContent} in the editor`;
  for (let el = pane.parentElement; el && el !== w.document.documentElement; el = el.parentElement) {
    const c = w.getComputedStyle(el), id = `${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}.${el.className}`;
    for (const o of [c.overflowX, c.overflowY]) assert.ok(['visible', 'clip', ''].includes(o), `${id} is a scroll container (overflow ${c.overflowX} ${c.overflowY}), so the pane sticks to it, not the window (${given})`);
  }
});

// Bug this guards (review F2): on a wide screen the preset side scrolls in its place, but a draw (a key typed in Find,
// a refresh) put in a new copy of it, so the editor or the diff jumped back to its top. The pane must stay the same
// node, with the scroll place it had. jsdom keeps no scroll place, so the pane's is set as its own value.
test('Presets: typing in Find and a refresh keep the scrolled editor and diff in their place', () => {
  const w = open();
  const d = data();
  deliver(w, d);
  act(pp(w), 'preset-pick-saved-3').click();
  const diff = pp(w).querySelector('.pre-detail');
  Object.defineProperty(diff, 'scrollTop', { configurable: true, writable: true, value: 120 });
  // A changed snapshot (cap 2 to 3, the preset's cap): the same one again is not drawn (app-feed.js skips a part it
  // drew), so a refresh that put in a new pane passed.
  assert.equal(act(diff, 'preset-apply').textContent, 'Apply 2 changes to sample', 'before the refresh: cap and push differ');
  const d3 = data();
  d3.panels.rules.data.control.cap = 3;
  next(w, d3);
  assert.equal(act(pp(w), 'preset-apply').textContent, 'Apply 1 change to sample', 'the diff is drawn from the snapshot with cap 3');
  assert.equal(pp(w).querySelector('.pre-detail'), diff, 'a refresh of the diff with no field in it: the pane is the same node');
  assert.equal(diff.scrollTop, 120, 'a refresh: the diff keeps its scroll place');
  act(pp(w), 'preset-edit-saved-3').click();
  const ed = pp(w).querySelector('.pre-detail');
  Object.defineProperty(ed, 'scrollTop', { configurable: true, writable: true, value: 300 });
  const find = act(pp(w), 'preset-find');
  find.focus(); find.value = 'night'; find.dispatchEvent(new w.Event('input'));
  assert.equal(pp(w).querySelector('.pre-detail'), ed, 'Find "night" typed with the editor scrolled: the editor is the same node');
  assert.equal(ed.scrollTop, 300, 'Find "night" typed: the editor keeps its scroll place');
  assert.equal(w.document.activeElement, act(pp(w), 'preset-find'), 'Find keeps its focus');
});

// Bug this guards (self-heals list): New preset kept the scrolled editor's pane node, as both drafts use the same
// unkeyed .pre-detail, so the new draft opened at the old editor's scroll place, not at its Name field. jsdom keeps no
// scroll place, so the pane's is set as its own value.
test('Presets: New preset after a scrolled editor opens at the top of the pane', () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  act(pp(w), 'preset-edit-saved-3').click();
  const ed = pp(w).querySelector('.pre-detail');
  Object.defineProperty(ed, 'scrollTop', { configurable: true, writable: true, value: 300 });
  act(pp(w), 'preset-new').click();
  const now = pp(w).querySelector('.pre-detail');
  assert.equal(now.querySelector('.pre-title').textContent, 'New preset: New preset', 'New preset opens its editor');
  assert.equal(now.scrollTop, 0, 'New preset clicked with the editor of saved-3 scrolled to 300: the new draft is at the top');
});

// Bug this guards (review F3): a description with a code span (`main`) showed its backticks on the card and on the
// side, as it was put in as plain text, not through the Board's shared text part.
test('Presets: a description with backticks shows a code span on the card and the side, with no backticks', () => {
  const w = open();
  const CODE = { id: 'code', name: 'Code', from: null, version: 1, builtin: false, what: 'Uses `main`.', set: { cap: 4 } };
  deliver(w, data({ mine: [CODE] }));
  const sum = card(w, 'code').querySelector('.pre-sum');
  assert.equal(sum.textContent, 'Uses main.', `the card of what "Uses \`main\`.": ${sum.innerHTML}`);
  assert.deepEqual(Array.from(sum.querySelectorAll('code'), (c) => c.textContent), ['main'], 'main is a code span on the card');
  act(pp(w), 'preset-pick-code').click();
  const what = pp(w).querySelector('.pre-detail .pre-what');
  assert.equal(what.textContent, 'Uses main.', `the side of what "Uses \`main\`.": ${what.innerHTML}`);
  assert.deepEqual(Array.from(what.querySelectorAll('code'), (c) => c.textContent), ['main'], 'main is a code span on the side');
});

// Bug this guards (review F6): with no Lanes rule, a preset's lanes were put under Other rules in the diff, an eighth
// group, and the editor had no Lanes row. Narrow (conveyor/tests/preset.test.sh: lanes [["issue"]], cap 2) on a
// project with 3 lanes must show Lanes under Belt & lanes, no Other rules, and a Lanes row in the editor.
test('Presets: a preset\'s lanes are in the diff under Belt & lanes, not Other rules, and the editor has a Lanes row', () => {
  const w = open();
  const NARROW = { id: 'narrow', name: 'Narrow', from: null, version: 1, builtin: false, what: '', set: { lanes: [['issue']], cap: 2 } };
  const d = data({ mine: [NARROW] });
  Object.assign(d.panels.rules.data.control, { cap: 3, lanes: [['issue'], ['test'], ['red', 'hand']] });
  deliver(w, d);
  act(pp(w), 'preset-pick-narrow').click();
  const det = pp(w).querySelector('.pre-detail'), given = 'Narrow picked on cap 3, lanes [["issue"],["test"],["red","hand"]]';
  const heads = Array.from(det.querySelectorAll('tbody tr.pre-group:not(.pre-part)'), (tr) => tr.textContent);
  assert.deepEqual(heads, ['Belt & lanes'], `the diff's groups (${given}): ${heads}`);
  const belt = Array.from(det.querySelectorAll('tbody tr[data-rule]'), (tr) => tr.dataset.rule);
  assert.deepEqual(belt.slice().sort(), ['cap', 'lanes'], `the diff's rows under Belt & lanes (${given}): ${belt}`);
  act(det, 'preset-edit-narrow').click();
  const row = pp(w).querySelector('.pre-detail .rules-row[data-rule="lanes"]');
  assert.ok(row, `the editor of ${given} has a Lanes row`);
  assert.equal(act(row, 'preset-in-lanes').checked, true, `Lanes is in the preset in the editor (${given})`);
});

// Bug this guards (#2539): the cards' redraw must leave the reads the same: Export of a preset, Export these rules and
// Import each send one `preset` action of POST control, as before; Import opens its preset in the editor.
test('Presets: Export, Export these rules and Import send the same preset actions', async () => {
  const w = open();
  deliver(w, data());
  act(pp(w), 'preset-pick-saved-3').click();
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-export-saved-3').click()), [{ action: 'preset', args: ['export', 'saved-3'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(pp(w), 'preset-export-rules').click()), [{ action: 'preset', args: ['export'], repo: 'sample' }]);
  // Bug it catches: the Export notice (exportIt()) said the file "holds no account", while an exported file can name one.
  const notice = Array.from(w.document.querySelectorAll('.rules-note'), (n) => n.textContent).filter(Boolean).join(' | ');
  assert.match(notice, /^Exported the current rules as these-rules\.conveyor-preset\.json\. .*can name accounts/, `the Export notice warns of accounts: ${notice}`);
  assert.doesNotMatch(notice, /holds no account/, `the Export notice does not say the file holds no account: ${notice}`);
  const file = act(pp(w), 'preset-import-file'), TEXT = '{"conveyorPreset":1}';
  Object.defineProperty(file, 'files', { configurable: true, value: [{ text: () => Promise.resolve(TEXT) }] });
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ preset: { name: 'From a file', what: '', from: null, set: { cap: 5 } }, skipped: [] })) };
  assert.deepEqual(await sent(w, () => file.dispatchEvent(new w.Event('change'))), [{ action: 'preset', args: ['import', TEXT], repo: 'sample' }]);
  assert.equal(pp(w).querySelector('.pre-detail .pre-title').textContent, 'New preset: From a file', 'the import is in the editor');
});

// Bug this guards (#2606): a preset of yours could be deleted only from its editor, and a built-in, which the host
// never deletes, must offer no Delete on its card or its side.
test('Presets: a preset of yours shows Delete on its card and its side, a built-in on neither', () => {
  const w = open();
  deliver(w, data());
  const dels = (el) => Array.from(el.querySelectorAll('[data-act^="preset-delete"]'), (b) => [b.dataset.act, b.textContent]);
  assert.deepEqual(dels(card(w, 'saved-0')), [['preset-delete-card-saved-0', 'Delete']], 'Delete on the card of yours');
  assert.deepEqual(dels(card(w, 'built-0')), [], 'no Delete on a built-in card');
  act(pp(w), 'preset-pick-saved-0').click();
  assert.deepEqual(dels(pp(w).querySelector('.pre-detail')), [['preset-delete-side-saved-0', 'Delete']], 'Delete on the side of yours');
  act(pp(w), 'preset-pick-built-0').click();
  assert.equal(pp(w).querySelector('.pre-detail').dataset.preset, 'built-0');
  assert.deepEqual(dels(pp(w).querySelector('.pre-detail')), [], 'no Delete on the side of a built-in');
});

// Bug this guards (#2606): a press on the card's Delete bubbled to the card and picked it, one click deleted, the
// question did not say how many projects lose their preset, or the side still showed the deleted preset.
test('Presets: two clicks on a card\'s Delete send preset delete, pick nothing, name the projects that use it and close it', async () => {
  const w = open();
  deliver(w, data({ preset: { id: 'saved-0', version: 1, at: iso(T0), set: SET, was: null } }));
  const del = (id) => act(card(w, id), `preset-delete-card-${id}`), side = () => pp(w).querySelector('.pre-detail');
  act(pp(w), 'preset-pick-built-0').click();
  assert.deepEqual(await sent(w, () => del('saved-1').click()), [], 'the first click only asks');
  assert.equal(del('saved-1').textContent, 'Click again to delete Release week: no project uses it');
  assert.equal(side().dataset.preset, 'built-0', 'the first click picks no card');
  assert.deepEqual(await sent(w, () => del('saved-1').click()), [{ action: 'preset', args: ['delete', 'saved-1'], repo: 'sample' }]);
  assert.equal(side().dataset.preset, 'built-0', 'the second click picks no card');
  assert.match(pp(w).querySelector('.pre-listbox .rules-last-what').textContent, /^Last change here: deleted the preset Release week/);
  // Used here and on other-app: the question counts both, and the preset open closes once it is deleted.
  act(pp(w), 'preset-pick-saved-0').click();
  del('saved-0').click();
  assert.equal(del('saved-0').textContent, 'Click again to delete Night shift: 2 projects use it');
  assert.deepEqual(await sent(w, () => del('saved-0').click()), [{ action: 'preset', args: ['delete', 'saved-0'], repo: 'sample' }]);
  assert.equal(side().dataset.empty, 'true', 'the deleted preset is no longer open');
});
